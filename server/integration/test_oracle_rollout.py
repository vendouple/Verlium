"""Opt-in 2.1 → 3.0 rehearsal on a disposable Oracle Free container.

Only VERLIUM_CI in an empty local FREEPDB1 is accepted. This never bootstraps
users or starts the production lifespan, timers, external models or webhooks.
"""
import asyncio
import os
import secrets
from pathlib import Path

import httpx
import oracledb
import pymupdf
import pytest
from cryptography.fernet import Fernet
from fastapi import HTTPException

from verlium import db, ingest, migrate, rag, security, worker
from verlium.config import get_settings
from verlium.main import app
from verlium.routers import study


def upgrade():
    statements = migrate.statements(Path(migrate.__file__).with_name("schema.sql").read_text(encoding="utf-8"))
    # Verlium 2.1.0 ends immediately before the first study_records statement.
    first_new = next(i for i, sql in enumerate(statements) if sql.startswith("CREATE TABLE study_records "))
    with oracledb.connect(**db.connect_params()) as conn, conn.cursor() as cur:
        cur.execute("SELECT USER, SYS_CONTEXT('USERENV', 'CON_NAME'), (SELECT COUNT(*) FROM user_tables) FROM dual")
        if cur.fetchone() != ("VERLIUM_CI", "FREEPDB1", 0):
            pytest.fail("Use an empty disposable VERLIUM_CI schema in FREEPDB1")
        migrate.run(conn, statements[:first_new])
        cur.execute("INSERT INTO notebooks (id, title) VALUES ('legacy', 'Existing notebook')")
        cur.execute("""INSERT INTO calendar_feeds (id, name, url, last_error)
                       VALUES ('old-feed','Legacy','https://calendar.test/old-token','Failed at /old-token')""")
        conn.commit()
        migrate.run(conn, statements)
        migrate.run(conn, statements)
        cur.execute("""SELECT COUNT(*) FROM user_tab_columns
                       WHERE (table_name, column_name) IN (('NOTEBOOKS','TRASHED_AT'), ('CALENDAR_FEEDS','AUTH_ENC'),
                                                          ('STUDY_RECORDS','PAYLOAD'))""")
        assert cur.fetchone() == (3,)


@pytest.mark.skipif(not os.getenv("VERLIUM_TEST_ORACLE_PORT"), reason="Requires a disposable Oracle Free container")
async def test_oracle_rollout(monkeypatch, tmp_path):
    port = int(os.environ["VERLIUM_TEST_ORACLE_PORT"])
    settings = get_settings()
    assert db._pool is None
    for key, value in dict(db_dsn=f"127.0.0.1:{port}/FREEPDB1", db_user="VERLIUM_CI",
                           db_password=os.environ["VERLIUM_TEST_ORACLE_PASSWORD"], db_wallet_dir="",
                           data_dir=tmp_path, ntfy_url="", api_token=secrets.token_urlsafe(),
                           secret_key=Fernet.generate_key().decode()).items():
        monkeypatch.setattr(settings, key, value)
    upgrade()
    await db.open_pool()
    try:
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            health = (await client.get("/health")).raise_for_status().json()
            assert health["ok"] and health["service"] == "verlium"
            assert (await client.get("/api/study/lessons")).status_code == 401
            client.headers.update({"Authorization": f"Bearer {settings.api_token}", "X-Verlium-App": "3.0.0"})

            async def api(method, path, status=200, *, raw=False, **kwargs):
                response = await client.request(method, "/api" + path, **kwargs)
                assert response.status_code == status, f"{method} {path}: {response.text[:1000]}"
                return response if raw else response.json()

            await check_notebook(api)
            await check_pdf(api)
            await check_reminders(api)
            await check_calendars(api, monkeypatch)
    finally:
        await db.close_pool()


async def check_notebook(api):
    old = {"X-Verlium-App": "2.1.0"}
    assert (await api("GET", "/notebooks/legacy", headers=old))["title"] == "Existing notebook"
    nid = (await api("POST", "/notebooks", json={"title": "Geography"}))["id"]
    notebook = f"/notebooks/{nid}"
    tid = (await api("POST", notebook + "/threads", headers=old))["id"]
    aid = db.new_id()
    await db.execute("""INSERT INTO chat_messages (id, thread_id, notebook_id, role, content, actions)
                        VALUES (:i, :t, :n, 'assistant', 'Rivers erode rock.', :a)""",
                     {"i": aid, "t": tid, "n": nid, "a": [{"kind": "save"}]})
    messages = f"/threads/{tid}/messages"
    assert (await api("GET", messages, headers=old))[0]["actions"] == []
    assert (await api("GET", messages))[0]["actions"] == [{"kind": "save"}]

    source = await api("POST", notebook + "/sources/text", json={"text": "Glaciation left a moraine. " * 200})
    await ingest.ingest_source(source["id"])
    assert (await api("GET", notebook + "/sources"))[0]["status"] == "ready"
    assert (await api("GET", "/study/search?q=moraine"))[0]["id"] == source["id"]

    lesson, aside = db.new_id(), db.new_id()
    review = dict(id=db.new_id(), notebook_id=nid, kind="attempt",
                  payload=dict(topic="Geography", question="What remains?", answer="A moraine.",
                               correct=False, percent=60, at="2026-01-01T00:00:00Z"))
    discussion = dict(id=aside, notebook_id=nid, parent_id=tid, kind="subchat",
                      payload=dict(id=aside, thread_id=tid, answer_id=aid, messages=[
                          dict(id="q", role="user", content="Why?", summary="erode rock"),
                          dict(id="a", role="assistant", content="Abrasion.")]))
    for row in (review, review,
                dict(id=lesson, notebook_id=nid, kind="lesson", payload={"title": "Rivers", "chat": []}),
                dict(id=db.new_id(), notebook_id=nid, parent_id=f"{lesson}:0", kind="followup",
                     payload={"quote": "rock", "passage": "Rivers erode rock.", "turns": []})):
        assert (await api("POST", "/study/records", json=row))["id"] == row["id"]

    async def records(kind, course=nid):
        return await api("GET", "/study/records", params={"notebook_id": course, "kind": kind})

    assert len(await records("attempt")) == 1
    # Simultaneous first writes must work before there is a discussion row to lock.
    await asyncio.gather(*(api("POST", "/study/records", json=discussion) for _ in range(2)))
    assert (await records("subchat"))[0]["payload"] == discussion["payload"]

    # Two devices resume the same transcript. No exchange may be overwritten or
    # counted twice, regardless of which request gets the row lock first.
    def continued(device):
        payload = discussion["payload"]
        messages = [*payload["messages"], dict(id=device + "-q", role="user", content="Another example?"),
                    dict(id=device + "-a", role="assistant", content="A canyon.")]
        return {**discussion, "payload": {**payload, "messages": messages}}

    await asyncio.gather(*(api("POST", "/study/records", json=continued(device))
                           for device in ("phone", "desktop")))
    await api("POST", "/study/records", json=continued("phone"))
    await api("POST", "/study/records", json=discussion)
    merged, = await records("subchat")
    ids = [m["id"] for m in merged["payload"]["messages"]]
    assert ids[:2] == ["q", "a"] and ids[2:] in (["phone-q", "phone-a", "desktop-q", "desktop-a"],
                                                ["desktop-q", "desktop-a", "phone-q", "phone-a"])
    assert (await api("GET", "/study/lessons?latest=true"))[0]["title"] == "Rivers"
    snapshot = await api("GET", f"/study/snapshot/{nid}")
    malformed = dict(id=db.new_id(), kind="session", payload={
        "questions": [{"question": "Why?"}], "answers": ["Abrasion."], "grades": []})
    await api("POST", "/study/import", status=422, json={**snapshot, "study_records": [malformed]})
    await api("POST", "/study/records", status=422, json={**malformed, "notebook_id": nid})
    assert not await records("session")
    citation = dict(n=2, source_id=source["id"], chunk_id="chunk", char_start=0, char_end=10, quote="Glaciation")
    snapshot["notes"].append(dict(id=db.new_id(), content="Two passages [1] and [2]",
                                  citations=[{**citation, "n": 1, "source_id": db.new_id()}, citation]))
    copy = (await api("POST", "/study/import", json=snapshot))["id"]
    assert copy != nid
    restored_lesson, = await records("lesson", copy)
    assert (await records("followup", copy))[0]["parent_id"] == restored_lesson["id"] + ":0"
    restored, = await records("subchat", copy)
    assert [m["id"] for m in restored["payload"]["messages"]] == ids
    assert restored["payload"]["id"] == restored["id"] != aside
    assert restored["parent_id"] == restored["payload"]["thread_id"] != tid
    assert restored["payload"]["answer_id"] == (await api("GET", f"/threads/{restored['parent_id']}/messages"))[0]["id"]
    job, = await db.fetch_all("SELECT ref_id FROM jobs WHERE kind='ingest' AND notebook_id=:n", {"n": copy})
    assert job["ref_id"] != source["id"]
    restored_note, = await api("GET", f"/notebooks/{copy}/notes")
    assert restored_note["citations"] == [{**citation, "source_id": job["ref_id"]}]
    await ingest.ingest_source(job["ref_id"])
    assert {r["notebook_id"] for r in await api("GET", "/study/search?q=moraine")} == {nid, copy}

    # Old client IDs, including a source ID from the copy, must never cross notebooks.
    sid = source["id"]
    selected = [sid, job["ref_id"]]
    paper = study.Tutor(mode="paper", course=nid, source=sid, question="Read this worksheet.")
    assert "moraine" in await study.material(paper)
    for budget in (60000, 100):
        assert {c.source_id for c in await rag.retrieve(nid, "", selected, budget)} == {sid}
    note = await api("POST", notebook + "/notes", json={"content": "Striations"})
    removed = await api("POST", notebook + "/notes", json={"content": "Discard this"})
    await api("DELETE", "/notes/" + removed["id"])
    oid = db.new_id()
    await db.execute("INSERT INTO studio_outputs (id, notebook_id, type, status, title, content) "
                     "VALUES (:i,:nb,'quiz','ready','Ice',:data)",
                     {"i": oid, "nb": nid, "data": {"questions": ["What is a glacier?"]}})
    await api("POST", f"/notebooks/{copy}/sources/text", status=409, json={"id": sid, "text": "Unrelated"})
    await api("POST", f"/notebooks/{copy}/notes", status=409, json={"id": note["id"]})

    await api("DELETE", notebook)
    assert not await records("attempt") and (await api("GET", "/study/trash"))[0]["id"] == nid
    for part in ("sources", "threads", "notes", "studio"):
        assert await api("GET", f"{notebook}/{part}", headers=old) == []
    assert await api("GET", messages, headers=old) == []
    for path in (f"/sources/{sid}", f"/studio/{oid}", f"/threads/{tid}", "/notes/" + note["id"],
                 f"/study/records/{aside}", notebook + "/chat"):
        await api("DELETE", path, status=404)
    for path in (f"/sources/{sid}?content=true", f"/studio/{oid}", f"/study/snapshot/{nid}"):
        await api("GET", path, status=404)
    await api("PATCH", "/notes/" + note["id"], json={"content": "Stale change"}, status=404)
    await api("PATCH", f"/threads/{tid}", json={"title": "Stale name"}, status=404)
    assert not await rag.retrieve(nid, "", selected, 60000)
    with pytest.raises(HTTPException) as unavailable:
        await study.material(paper)
    assert unavailable.value.status_code == 400
    await api("GET", f"/study/lessons/{lesson}", status=404)
    # Ingestion was run directly above, so both notebooks still have an enqueue record.
    assert (await worker._claim())["notebook_id"] == copy
    assert await worker._claim() is None
    await api("POST", f"/study/restore/{nid}")
    assert (await worker._claim())["notebook_id"] == nid
    assert [n["content"] for n in await api("GET", notebook + "/notes")] == ["Striations"]
    assert (await api("GET", f"/studio/{oid}"))["title"] == "Ice"
    assert (await api("GET", messages))[0]["id"] == aid
    assert (await api("GET", f"/sources/{sid}"))["status"] == "ready"
    assert "moraine" in await study.material(paper)
    assert {c.source_id for c in await rag.retrieve(nid, "", selected, 60000)} == {sid}
    assert (await records("attempt"))[0]["payload"]["percent"] == 60
    await api("DELETE", f"/study/records/{aside}")
    await api("POST", "/study/records", status=409, json=discussion)
    assert not await records("subchat") and len(await records("subchat", copy)) == 1

    bookmark = dict(id=db.new_id(), kind="bookmark", notebook_id=nid, parent_id=tid,
                    payload={"answer_id": aid, "title": "Erosion"})
    await api("POST", "/study/records", json=bookmark)
    await api("DELETE", f"/threads/{restored['parent_id']}")
    assert not await records("subchat", copy) and len(await records("bookmark")) == 1
    await api("POST", "/study/records", status=409, json={k: restored[k] for k in discussion})
    await api("DELETE", notebook + "/chat")
    assert not await records("bookmark") and await api("GET", messages) == []
    await api("POST", "/study/records", status=409, json=bookmark)
    assert len(await records("attempt")) == 1


async def check_pdf(api):
    with pymupdf.open() as doc:
        doc.new_page()
        page = doc.new_page(width=300, height=450)
        page.set_rotation(90)
        original = doc.tobytes()
    source = await api("POST", "/notebooks/legacy/sources/upload",
                       files={"file": ("map.pdf", original, "application/pdf")})
    sid = source["id"]
    path = f"/study/pdf/{sid}"
    before = await api("GET", path + "?page=2", raw=True)
    assert before.headers["x-page-count"] == "2" and before.headers["cache-control"] == "no-store"
    assert before.headers["content-type"] == "image/png" and before.content.startswith(b"\x89PNG")
    mark = dict(id=db.new_id(), kind="annotation", notebook_id="legacy", parent_id=sid,
                payload={"title": "Map", "page": 2, "rect": [.18, .30, .68, .38], "content": "Moraine"})
    for _ in range(2):
        await api("POST", "/study/records", json=mark)
    after = await api("GET", path + "?page=2", raw=True)
    assert before.content != after.content
    await api("GET", path + "?page=3", status=422)
    exported = await api("GET", path, raw=True)
    assert exported.headers["content-type"] == "application/pdf"
    with pymupdf.open(stream=exported.content, filetype="pdf") as copy:
        assert copy[0].first_annot is None
        page = copy[1]
        highlight, = page.annots()
        assert highlight.info["content"] == "Moraine"
    assert (await api("GET", f"/sources/{sid}/file", raw=True)).content == original
    await api("DELETE", "/study/records/" + mark["id"])
    assert (await api("GET", path + "?page=2", raw=True)).content == before.content


async def check_reminders(api):
    item = await api("POST", "/planner/items", json={"title": "Review", "remind_at": "2020-01-01T08:00:00Z"})
    await api("POST", "/planner/items", json={"title": "Later", "remind_at": "2099-01-01T08:00:00Z"})
    assert [r["id"] for r in await api("GET", "/planner/reminders")] == [item["id"]]
    await api("POST", f"/planner/items/{item['id']}/reminded")
    assert not await api("GET", "/planner/reminders")


async def check_calendars(api, monkeypatch):
    requests = []

    def calendar(request):
        requests.append(str(request.url))
        return httpx.Response(200, text="BEGIN:VCALENDAR\r\nVERSION:2.0\r\nEND:VCALENDAR\r\n")

    # The ASGI client was created earlier. All downstream HTTP stays in memory.
    client = httpx.AsyncClient
    monkeypatch.setattr(httpx, "AsyncClient", lambda **kw: client(transport=httpx.MockTransport(calendar), **kw))
    path = "/planner/feeds"
    old, = await api("GET", path, headers={"X-Verlium-App": "2.1.0"})
    assert "old-token" not in str(old) and old["name"] == "Legacy"
    assert (await api("POST", path + "/old-feed/sync"))["events"] == 0
    link = "https://calendar.test/private.ics?access=new-token"
    saved = await api("POST", path, json={"name": "Seminars", "url": link})
    assert saved["sync"]["events"] == 0 and "new-token" not in str(saved)
    assert requests == ["https://calendar.test/old-token", link]
    assert "token" not in str(await api("GET", path))
    row = await db.fetch_one("SELECT url,auth_enc FROM calendar_feeds WHERE id=:i", {"i": saved["id"]})
    assert "new-token" not in str(row) and security.decrypt(row["auth_enc"]) == link
    for fid in ("old-feed", saved["id"]):
        await api("DELETE", f"{path}/{fid}")
        row = await db.fetch_one("SELECT url,auth_enc,last_error FROM calendar_feeds WHERE id=:i", {"i": fid})
        assert "token" not in str(row) and row["auth_enc"] is None and row["last_error"] is None
