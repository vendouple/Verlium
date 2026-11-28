"""Planner date handling, model-proposal cleanup and ICS parsing. No database or network."""
from datetime import datetime
from pathlib import Path

from verlium.migrate import statements
from verlium.planner import fmt_when, local_to_api, normalize_proposal, offset_of, parse_ics, parse_when


def test_parse_when_all_day_and_times():
    assert parse_when("2026-12-01") == (datetime(2026, 12, 1), True)
    assert parse_when("2026-12-01T15:30:00Z") == (datetime(2026, 12, 1, 15, 30), False)
    assert parse_when("2026-12-01T23:30:00+08:00") == (datetime(2026, 12, 1, 15, 30), False)
    assert parse_when("2026-12-01T10:00:00") == (datetime(2026, 12, 1, 10, 0), False)  # no offset = UTC
    assert parse_when(None) == (None, False) and parse_when("") == (None, False)


def test_fmt_when_round_trip():
    assert fmt_when(datetime(2026, 12, 1), True) == "2026-12-01"
    assert fmt_when(datetime(2026, 12, 1, 15, 30, 12, 999), False) == "2026-12-01T15:30:12Z"
    for v in ("2026-12-01", "2026-12-01T15:30:00Z"):
        assert fmt_when(*parse_when(v)) == v


def test_offset_of():
    local, off = offset_of("2026-11-28T14:03:00+08:00")
    assert local == datetime(2026, 11, 28, 14, 3) and off == 480
    assert offset_of("garbage")[1] == 0


def test_local_to_api():
    assert local_to_api("2026-12-01", None, 480) == ("2026-12-01", True)
    assert local_to_api("2026-12-01", "23:59", 480) == ("2026-12-01T15:59:00Z", False)
    assert local_to_api("2026-12-01", "07:30", 480) == ("2026-11-30T23:30:00Z", False)  # crosses midnight
    assert local_to_api("2026-12-01", "25:00", 480) == ("2026-12-01", True)  # bad time -> all-day
    assert local_to_api(None, "10:00", 480) == (None, False)
    assert local_to_api("not a date", None, 0) == (None, False)


def test_normalize_proposal():
    courses = {"nb1": "Calculus", "nb2": "Linear Algebra"}
    p = normalize_proposal({"title": " Lab report 3 ", "kind": "Assignment", "course": "linear algebra",
                            "date": "2026-12-05", "time": "23:59", "priority": 7, "effort_minutes": "90",
                            "weight": "20%", "notes": "Submit on Lexue"}, 480, courses)
    assert p["title"] == "Lab report 3" and p["kind"] == "assignment" and p["notebook_id"] == "nb2"
    assert p["due_at"] == "2026-12-05T15:59:00Z" and p["all_day"] is False
    assert p["priority"] == 3 and p["effort_min"] == 90 and p["weight"] == "20%"

    holiday = normalize_proposal({"title": "Winter break", "kind": "holiday", "date": "2027-01-10",
                                  "end_date": "2027-02-20"}, 480, courses)
    assert holiday["all_day"] and holiday["due_at"] == "2027-01-10" and holiday["end_at"] == "2027-02-20"

    odd = normalize_proposal({"title": "Thing", "kind": "party", "course_id": "nb9", "date": "2026-12-01",
                              "time": "10:00", "end_time": "09:00"}, 0, courses)
    assert odd["kind"] == "task" and odd["notebook_id"] is None and odd["end_at"] is None
    assert normalize_proposal({"title": "  "}, 0, courses) is None
    assert normalize_proposal("nope", 0, courses) is None


ICS = b"""BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//test//EN
X-WR-TIMEZONE:Asia/Shanghai
BEGIN:VEVENT
UID:lecture-1
SUMMARY:Calculus lecture
DTSTART:20261201T080000
DTEND:20261201T093500
RRULE:FREQ=WEEKLY;COUNT=3
LOCATION:Room 101
END:VEVENT
BEGIN:VEVENT
UID:holiday-1
SUMMARY:New Year
DTSTART;VALUE=DATE:20270101
DTEND;VALUE=DATE:20270104
END:VEVENT
BEGIN:VEVENT
UID:old
SUMMARY:Long gone
DTSTART:20250101T080000Z
END:VEVENT
END:VCALENDAR
"""


def test_parse_ics_expands_recurrence_and_all_day():
    events = parse_ics(ICS, datetime(2026, 11, 1), datetime(2027, 6, 1))
    lectures = [e for e in events if e["title"] == "Calculus lecture"]
    assert len(lectures) == 3
    first = min(lectures, key=lambda e: e["due_at"])
    assert first["due_at"] == datetime(2026, 12, 1, 0, 0)  # 08:00 Shanghai = 00:00 UTC
    assert first["end_at"] == datetime(2026, 12, 1, 1, 35) and not first["all_day"]
    assert "Room 101" in first["notes"]
    assert len({e["external_uid"] for e in lectures}) == 3  # one uid per occurrence

    (holiday,) = [e for e in events if e["title"] == "New Year"]
    assert holiday["all_day"] and holiday["due_at"] == datetime(2027, 1, 1)
    assert holiday["end_at"] == datetime(2027, 1, 3)  # exclusive DTEND -> last day
    assert not [e for e in events if e["title"] == "Long gone"]


def test_schema_has_planner_tables():
    schema = (Path(__file__).parents[1] / "verlium" / "schema.sql").read_text(encoding="utf-8")
    sql = " ".join(statements(schema)).lower()
    assert "create table planner_items" in sql and "create table calendar_feeds" in sql


def test_system_update_helpers_run_outside_the_vps():
    from verlium.routers import system

    commit = system.current_commit()
    assert commit is None or len(commit) == 40
    ok, note = system.updatable()
    assert ok is False and note  # no systemd path unit on a dev machine
