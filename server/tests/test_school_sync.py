"""Exercise school and calendar sync at fixed dates with synthetic credentials."""
import logging
from datetime import datetime, timezone
from unittest.mock import AsyncMock

import httpx
import pytest
from cryptography.fernet import Fernet
from fastapi import HTTPException

from verlium import db, planner, school, security
from verlium.config import get_settings
from verlium.main import app
from verlium.routers import planner as routes


class BeijingMorning(datetime):
    @classmethod
    def now(cls, tz=None):
        # 01:15 on New Year's Day in China, still December in UTC.
        instant = cls(2026, 12, 31, 17, 15, tzinfo=timezone.utc)
        return instant.astimezone(tz) if tz else instant.replace(tzinfo=None)


def mock_school(monkeypatch, service, handle):
    client = httpx.AsyncClient
    feed = {"id": "feed", "url": "school:" + service, "kind": "class", "notebook_id": "n", "auth_enc": "encrypted"}

    async def lookup(sql, params):
        assert params["id"] == "feed"
        return feed

    monkeypatch.setattr(school, "datetime", BeijingMorning)
    monkeypatch.setattr(db, "fetch_one", lookup)
    monkeypatch.setattr(security, "decrypt", lambda _: '{"account":"example","token":"synthetic"}')
    monkeypatch.setattr(httpx, "AsyncClient", lambda **kw: client(transport=httpx.MockTransport(handle), **kw))
    return feed


async def test_seven_days_start_at_beijing_midnight(monkeypatch):
    days = []

    def handle(request):
        assert request.url.scheme == "https" and request.url.host == "aita.yanhekt.cn"
        assert request.headers["Authorization"] == "Bearer synthetic"
        days.append(request.url.params["day"])
        return httpx.Response(200, json={"code": 0, "data": {"list": [
            {"courseName": "History", "startTime": "08:30", "endTime": "09:25"}
        ]}})

    feed = mock_school(monkeypatch, "yanhe", handle)
    events, start, end = await school.read(feed, datetime.min, datetime.max)
    assert days == [f"2027-01-0{n}" for n in range(1, 8)]
    assert start == datetime(2026, 12, 31, 16) and end == datetime(2027, 1, 7, 16)
    assert events[0]["due_at"] == datetime(2027, 1, 1, 0, 30)
    assert events[-1]["end_at"] == datetime(2027, 1, 7, 1, 25)


@pytest.mark.parametrize("bad", [
    {"code": 401, "data": []}, {"success": False, "data": {"list": []}}, {"error": "expired", "data": []},
])
async def test_failed_200_response_does_not_cancel_previous_classes(monkeypatch, bad):
    def handle(request):
        # The third fetch fails after two legitimate days without classes.
        data = bad if request.url.params["day"] == "2027-01-03" else {"code": 200, "data": []}
        return httpx.Response(200, json=data)

    mock_school(monkeypatch, "yanhe", handle)
    execute, fetch = AsyncMock(), AsyncMock(return_value=[])
    monkeypatch.setattr(db, "execute", execute)
    monkeypatch.setattr(db, "fetch_all", fetch)
    with pytest.raises(ValueError, match="Calendar sync failed"):
        await planner.sync_feed("feed")
    fetch.assert_not_awaited()
    execute.assert_awaited_once()
    sql, params = execute.await_args.args
    assert "UPDATE calendar_feeds SET last_error" in sql and "synthetic" not in params["e"]


async def test_dingtalk_multistatus_and_ics_times(monkeypatch):
    def handle(request):
        assert request.method == "REPORT"
        assert request.url == "https://calendar.dingtalk.com/dav/example/primary/"
        assert request.headers["depth"] == "1"
        assert b'20270101T000000Z' in request.content
        return httpx.Response(207, text="""<d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
<d:response><d:propstat><d:prop><c:calendar-data>BEGIN:VCALENDAR
VERSION:2.0
BEGIN:VEVENT
UID:ev
DTSTART;TZID=Asia/Shanghai:20270102T090000
DTEND;TZID=Asia/Shanghai:20270102T094500
SUMMARY:Morning seminar
END:VEVENT
END:VCALENDAR
</c:calendar-data></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
</d:multistatus>""")

    feed = mock_school(monkeypatch, "dingtalk", handle)
    events, _, _ = await school.read(feed, datetime(2027, 1, 1), datetime(2027, 2, 1))
    event, = events
    assert event["title"] == "Morning seminar" and event["due_at"] == datetime(2027, 1, 2, 1)


def test_uvicorn_access_log_keeps_path_and_drops_query_parameters():
    # Match the argument order used by Uvicorn's h11 and httptools protocols.
    logger = logging.getLogger("uvicorn.access")
    record = logger.makeRecord(logger.name, logging.INFO, "", 0, '%s - "%s %s HTTP/%s" %d',
                               ("127.0.0.1", "GET", "/api/sources/s/file?app=3.0&token=synthetic", "1.1", 200), None)
    assert app.title == "Verlium" and logger.filter(record)
    assert record.getMessage() == '127.0.0.1 - "GET /api/sources/s/file HTTP/1.1" 200'


async def test_calendar_link_is_encrypted_and_only_sent_to_the_calendar(monkeypatch):
    monkeypatch.setattr(get_settings(), "secret_key", Fernet.generate_key().decode())
    link = "webcal://calendar.test/private-id?token=synthetic"
    sent = []
    saved = {}

    def calendar(request):
        sent.append(str(request.url))
        return httpx.Response(200, text="BEGIN:VCALENDAR\r\nVERSION:2.0\r\nEND:VCALENDAR\r\n")

    async def execute(sql, params):
        if sql.startswith("INSERT INTO calendar_feeds"):
            saved.update(id=params["id"], name=params["n"], url=params["u"], auth_enc=params["auth"])

    async def fetch(sql, params):
        assert params["id"] == saved["id"]
        return {key: value for key, value in saved.items() if key in sql.split(" FROM ")[0]}

    client = httpx.AsyncClient
    monkeypatch.setattr(httpx, "AsyncClient", lambda **kw: client(transport=httpx.MockTransport(calendar), **kw))
    monkeypatch.setattr(db, "execute", execute)
    monkeypatch.setattr(db, "fetch_one", fetch)
    monkeypatch.setattr(db, "fetch_all", AsyncMock(return_value=[]))
    out = await routes.add_feed(routes.FeedIn(name="Calendar", url=link))
    assert out["sync"]["events"] == 0
    assert "url" not in out and "auth_enc" not in out and "synthetic" not in str(saved)
    assert sent == ["https://calendar.test/private-id?token=synthetic"]
    assert security.decrypt(saved["auth_enc"]) == sent[0]
    # A wrong key must not lead to an empty successful sync or a request for a placeholder.
    monkeypatch.setattr(get_settings(), "secret_key", Fernet.generate_key().decode())
    with pytest.raises(ValueError, match="Calendar sync failed"):
        await planner.sync_feed(out["id"])
    assert len(sent) == 1


async def test_calendar_link_is_never_saved_in_plaintext_if_the_server_key_is_missing(monkeypatch):
    monkeypatch.setattr(get_settings(), "secret_key", "")
    execute = AsyncMock()
    monkeypatch.setattr(db, "execute", execute)
    with pytest.raises(HTTPException) as error:
        await routes.add_feed(routes.FeedIn(name="Seminars", url="https://calendar.test/private-id"))
    assert error.value.status_code == 503 and "private-id" not in error.value.detail
    execute.assert_not_awaited()


def test_legacy_calendar_error_does_not_disclose_an_access_url():
    result = routes._feed_out({"name": "Old calendar", "last_error": "403 https://calendar.test/?token=synthetic"})
    assert "synthetic" not in str(result) and result["last_error"]
