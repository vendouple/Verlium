"""Planner: tasks, deadlines, exams and calendar events across all courses.

Items come from three places: typed in by hand, extracted by the chat model from something the user
pastes or uploads (the capture inbox), or imported from an ICS calendar feed. Extraction never saves
anything on its own: it returns proposals that the user confirms in the app.

Times are stored as naive UTC. In the API an all-day item's date is a plain "YYYY-MM-DD" and every
other time is an ISO string ending in "Z".
"""
from __future__ import annotations

import asyncio
import base64
import logging
import re
from datetime import date, datetime, time, timedelta, timezone
from typing import Any
from zoneinfo import ZoneInfo

import httpx

from . import db, security
from .providers import ConfigError, RoleConfig, get_role, require_role

log = logging.getLogger("verlium.planner")

KINDS = ("task", "assignment", "exam", "event", "class", "holiday", "term")
ITEM_COLS = ("id, notebook_id, parent_id, kind, title, notes, due_at, end_at, all_day, status, done_at, priority, "
             "effort_min, weight, origin, feed_id, remind_at, reminded_at, created_at, updated_at")
FEED_COLS = "id, name, notebook_id, kind, last_synced, last_error, item_count, created_at"
PRIVATE_CALENDAR = "calendar:ics"
MAX_CAPTURE_CHARS = 60_000
FEED_PAST_DAYS = 30
FEED_FUTURE_DAYS = 365
FEED_SYNC_HOURS = 6


# ---- dates -------------------------------------------------------------------------------------------------

def parse_when(value: Any) -> tuple[datetime | None, bool]:
    """API value -> (naive UTC datetime, all_day). "YYYY-MM-DD" is an all-day date; a datetime without an
    offset is taken as UTC."""
    if value is None or value == "":
        return None, False
    s = str(value).strip()
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}", s):
        return datetime.combine(date.fromisoformat(s), time()), True
    dt = datetime.fromisoformat(s.replace("Z", "+00:00"))
    if dt.tzinfo is not None:
        dt = dt.astimezone(timezone.utc).replace(tzinfo=None)
    return dt.replace(microsecond=0), False


def fmt_when(dt: datetime | None, all_day: bool) -> str | None:
    if dt is None:
        return None
    if dt.tzinfo is not None:
        dt = dt.astimezone(timezone.utc).replace(tzinfo=None)
    return dt.date().isoformat() if all_day else dt.replace(microsecond=0).isoformat() + "Z"


def offset_of(now: str | None) -> tuple[datetime, int]:
    """The client's local time and its UTC offset in minutes, from an ISO string like 2026-11-28T14:03:00+08:00."""
    if now:
        try:
            dt = datetime.fromisoformat(now.replace("Z", "+00:00"))
            if dt.tzinfo is not None:
                off = int(dt.utcoffset().total_seconds() // 60)
                return dt.replace(tzinfo=None), off
            return dt, 0
        except ValueError:
            pass
    return datetime.now(timezone.utc).replace(tzinfo=None), 0


def local_to_api(day: Any, clock: Any, offset_min: int) -> tuple[str | None, bool]:
    """A local date ("2026-12-01") and optional local time ("23:59") -> API value. No time = all-day."""
    if not day:
        return None, False
    try:
        d = date.fromisoformat(str(day).strip()[:10])
    except ValueError:
        return None, False
    t = None
    if clock:
        m = re.match(r"^\s*(\d{1,2}):(\d{2})", str(clock))
        if m and int(m.group(1)) < 24 and int(m.group(2)) < 60:
            t = time(int(m.group(1)), int(m.group(2)))
    if t is None:
        return d.isoformat(), True
    utc = datetime.combine(d, t) - timedelta(minutes=offset_min)
    return utc.isoformat() + "Z", False


def row_out(row: dict[str, Any]) -> dict[str, Any]:
    all_day = bool(row.get("all_day"))
    out = dict(row)
    out["all_day"] = all_day
    out["due_at"] = fmt_when(row.get("due_at"), all_day)
    out["end_at"] = fmt_when(row.get("end_at"), all_day)
    out["done_at"] = fmt_when(row.get("done_at"), False)
    out["remind_at"] = fmt_when(row.get("remind_at"), False)
    out["reminded_at"] = fmt_when(row.get("reminded_at"), False)
    return out


# ---- proposals from the model ------------------------------------------------------------------------------

def _int(v: Any, lo: int, hi: int) -> int | None:
    try:
        n = int(round(float(v)))
    except (TypeError, ValueError):
        return None
    return max(lo, min(hi, n))


def normalize_proposal(raw: Any, offset_min: int, courses: dict[str, str],
                       default_kind: str = "task") -> dict[str, Any] | None:
    """One item the model proposed -> an API-shaped item, or None when it has no usable title."""
    if not isinstance(raw, dict):
        return None
    title = str(raw.get("title") or "").strip()
    if not title:
        return None
    kind = str(raw.get("kind") or default_kind).strip().lower()
    if kind not in KINDS:
        kind = default_kind
    course = raw.get("course_id") or raw.get("course")
    nb = None
    if course:
        course = str(course).strip()
        nb = course if course in courses else next(
            (cid for cid, t in courses.items() if t.strip().lower() == course.lower()), None)
    due, all_day = local_to_api(raw.get("date"), raw.get("time"), offset_min)
    end, _ = local_to_api(raw.get("end_date") or (raw.get("date") if raw.get("end_time") else None),
                          None if all_day else raw.get("end_time"), offset_min)
    if end and due and (end <= due or (all_day and end == due)):
        end = None
    return {
        "title": title[:1000],
        "kind": kind,
        "notebook_id": nb,
        "due_at": due,
        "end_at": end,
        "all_day": all_day,
        "priority": _int(raw.get("priority"), 0, 3) or 0,
        "effort_min": _int(raw.get("effort_minutes"), 5, 100 * 60),
        "weight": (str(raw["weight"]).strip()[:100] or None) if raw.get("weight") else None,
        "notes": (str(raw["notes"]).strip() or None) if raw.get("notes") else None,
    }


ITEM_SCHEMA = (
    '{"items": [{"title": "short imperative title, e.g. \\"Submit lab report 3\\"", '
    '"kind": "task | assignment | exam | event | class | holiday | term", '
    '"course_id": "id from the course list, or null", '
    '"date": "YYYY-MM-DD (due date, exam date or start date) or null", '
    '"time": "HH:MM 24h local, or null when no time is given", '
    '"end_date": "YYYY-MM-DD for multi-day holidays/terms, else null", "end_time": "HH:MM or null", '
    '"priority": "0-3 (3 = graded/urgent)", "effort_minutes": "realistic estimate of work, or null", '
    '"weight": "grade weighting as written, e.g. \\"20%\\", or null", '
    '"notes": "requirements, submission place, format, anything useful in 1-3 lines, or null"}]}')


def _context(local_now: datetime, offset_min: int, courses: dict[str, str]) -> str:
    sign = "+" if offset_min >= 0 else "-"
    tz = f"UTC{sign}{abs(offset_min) // 60:02d}:{abs(offset_min) % 60:02d}"
    course_list = "\n".join(f"- {cid}: {t}" for cid, t in courses.items()) or "(no courses yet)"
    return (f"Now: {local_now:%A %Y-%m-%d %H:%M} ({tz}).\n"
            f"Courses (id: title):\n{course_list}")


CAPTURE_SYSTEM = (
    "You turn school material (assignment briefs, announcements, syllabi, timetables, academic calendars, chat "
    "messages, screenshots) into planner items for a university student. Extract every deadline, exam, test, "
    "class, event, holiday and term date. Resolve relative dates (\"next Friday\", \"week 5\") against the current "
    "date and any term dates in the material; skip an item rather than invent a date that isn't implied. Use "
    "kind=assignment for graded work to hand in, exam for exams/tests/quizzes, holiday for days off, term for "
    "term/semester start and end, class for scheduled lessons, event for anything else with a time, task for "
    "to-dos without a fixed event. Pick the course from the list when the material clearly belongs to one. "
    "Write titles and notes in the language of the material. Reply with JSON only.")


async def _courses() -> dict[str, str]:
    rows = await db.fetch_all("SELECT id, title FROM notebooks WHERE deleted = 0 ORDER BY updated_at DESC")
    return {r["id"]: r["title"] for r in rows}


async def _read_image(cfg: RoleConfig, jpeg: bytes, *, worksheet: bool = False) -> str:
    """Transcribe an image's text with a model that can see it (the chat model, else the Vision model)."""
    from .attachments import sees_images

    seer = cfg
    if await sees_images(cfg) is False:
        vision = await get_role("vision", fallback_to_chat=False)
        if not vision:
            raise ConfigError(f"{cfg.model_id} can't read images. Set a Vision model in Settings → Models.")
        seer = vision
    uri = "data:image/jpeg;base64," + base64.b64encode(jpeg).decode()
    r = await seer.client().chat(seer.model_id, [{"role": "user", "content": [
        {"type": "text", "text": ("Transcribe a problem sheet. Preserve question labels, mathematical expressions in LaTeX, "
                                 "subparts and instructions. Describe diagrams including axes and readable values. "
                                 "Flag uncertain readings. Do not solve." if worksheet else
                                 "Transcribe every piece of text in this image verbatim, keeping its layout as far as "
                                 "plain text allows (tables as rows). Include all dates, times, course names and "
                                 "deadlines. Output only the transcription.")},
        {"type": "image_url", "image_url": {"url": uri}}]}], max_tokens=seer.params.get("max_tokens") or 4000)
    return r["content"].strip()


async def material_text(text: str | None, file: tuple[str, str | None, bytes] | None) -> str:
    """Plain text from pasted text plus an optional uploaded file (PDF, image or text)."""
    from .attachments import _process_image, classify
    from .extract import from_pdf, from_text

    parts = [text.strip()] if text and text.strip() else []
    if file:
        name, mime, data = file
        kind = classify(name, mime)
        if kind and kind[0] == "image":
            cfg = await require_role("chat")
            img = await asyncio.to_thread(_process_image, data)
            parts.append(f"[Image: {name}]\n" + await _read_image(cfg, img["model"]))
        elif (mime or "").endswith("pdf") or name.lower().endswith(".pdf"):
            parts.append(f"[PDF: {name}]\n" + (await asyncio.to_thread(from_pdf, data)).text)
        else:
            parts.append(f"[File: {name}]\n" + from_text(data).text)
    out = "\n\n".join(p for p in parts if p).strip()
    if not out:
        raise ValueError("Nothing to read: paste some text or attach a file")
    return out[:MAX_CAPTURE_CHARS]


async def extract_items(material: str, now: str | None) -> list[dict[str, Any]]:
    cfg = await require_role("chat")
    local_now, off = offset_of(now)
    courses = await _courses()
    data = await cfg.client().chat_json(
        cfg.model_id,
        f"{_context(local_now, off, courses)}\n\nReply with JSON in this shape:\n{ITEM_SCHEMA}\n\n"
        f"If there is nothing to add, reply {{\"items\": []}}.\n\nMATERIAL:\n{material}",
        system=CAPTURE_SYSTEM, temperature=0.1)
    raw = data.get("items") if isinstance(data, dict) else data
    items = [normalize_proposal(r, off, courses) for r in (raw or [])]
    return [i for i in items if i]


PLAN_SYSTEM = (
    "You break a student's deadline into a short schedule of concrete work sessions. Spread the work between "
    "today and the deadline, leave a buffer before it, and keep each session to 25-120 minutes. For an exam, "
    "plan spaced revision (topics first, then practice questions and past papers, a light review the day before). "
    "For an assignment, go from understanding the brief to drafting to checking and submitting. Reply with JSON only.")


async def plan_item(item: dict[str, Any], now: str | None) -> list[dict[str, Any]]:
    """Proposed subtasks for an item (not saved)."""
    cfg = await require_role("chat")
    local_now, off = offset_of(now)
    courses = await _courses()
    due, all_day = parse_when(item.get("due_at"))
    due_local = None if due is None else (due if all_day else due + timedelta(minutes=off))
    when = ("no fixed date" if due_local is None else
            f"{due_local:%A %Y-%m-%d}" + ("" if all_day else f" {due_local:%H:%M}"))
    existing = await db.fetch_all("SELECT title FROM planner_items WHERE parent_id = :id AND deleted = 0",
                                  {"id": item["id"]})
    prompt = (f"{_context(local_now, off, courses)}\n\n"
              f"Item: {item['title']} (kind: {item['kind']}; due: {when}"
              + (f"; estimated effort: {item['effort_min']} min" if item.get("effort_min") else "")
              + (f"; weight: {item['weight']}" if item.get("weight") else "") + ")\n"
              + (f"Notes: {item['notes']}\n" if item.get("notes") else "")
              + (f"Steps that already exist (don't repeat them): {', '.join(e['title'] for e in existing)}\n"
                 if existing else "")
              + "\nReply with JSON: {\"items\": [{\"title\": \"...\", \"date\": \"YYYY-MM-DD\", \"time\": null, "
                "\"effort_minutes\": 60, \"notes\": null}]} with 2-8 steps, dated from today up to the deadline.")
    data = await cfg.client().chat_json(cfg.model_id, prompt, system=PLAN_SYSTEM, temperature=0.2)
    raw = data.get("items") if isinstance(data, dict) else data
    out = []
    today = local_now.date().isoformat()
    for r in raw or []:
        p = normalize_proposal(r, off, courses, default_kind="task")
        if not p:
            continue
        p["kind"] = "task"
        p["notebook_id"] = item.get("notebook_id")
        p["priority"] = item.get("priority") or 0
        if p["due_at"] and p["due_at"][:10] < today:  # never schedule in the past
            p["due_at"], p["all_day"] = today, True
        if due is not None and p["due_at"]:
            step, _ = parse_when(p["due_at"])
            if step and step > due:
                continue
        out.append(p)
    return out


# ---- calendar feeds (ICS) ----------------------------------------------------------------------------------

def feed_url(url: str) -> str:
    url = url.strip()
    if url.lower().startswith("webcal://"):
        url = "https://" + url[len("webcal://"):]
    if not re.match(r"^https?://", url, re.I):
        raise ValueError("Calendar link must start with https://, http:// or webcal://")
    return url


def parse_ics(data: bytes, start: datetime, end: datetime) -> list[dict[str, Any]]:
    """Events in [start, end) (naive UTC) with recurrences expanded. Floating times use the calendar's
    X-WR-TIMEZONE, else UTC."""
    import icalendar
    import recurring_ical_events

    cal = icalendar.Calendar.from_ical(data)
    tz: Any = timezone.utc
    if cal.get("X-WR-TIMEZONE"):
        try:
            tz = ZoneInfo(str(cal.get("X-WR-TIMEZONE")))
        except Exception:
            pass

    def utc(v: Any) -> tuple[datetime, bool]:
        if isinstance(v, datetime):
            if v.tzinfo is None:
                v = v.replace(tzinfo=tz)
            return v.astimezone(timezone.utc).replace(tzinfo=None), False
        return datetime.combine(v, time()), True

    out = []
    for ev in recurring_ical_events.of(cal).between(start, end):
        if "DTSTART" not in ev:
            continue
        s, all_day = utc(ev.decoded("DTSTART"))
        e = None
        if "DTEND" in ev:
            e, _ = utc(ev.decoded("DTEND"))
            if all_day:
                e -= timedelta(days=1)  # DTEND of an all-day event is exclusive
        elif "DURATION" in ev:
            e = s + ev.decoded("DURATION")
        if e is not None and e <= s:
            e = None
        uid = str(ev.get("UID") or f"{ev.get('SUMMARY')}")
        desc = str(ev.get("DESCRIPTION") or "").strip()
        loc = str(ev.get("LOCATION") or "").strip()
        out.append({
            "external_uid": f"{uid}@{s.isoformat()}"[:1000],
            "title": (str(ev.get("SUMMARY") or "").strip() or "(untitled event)")[:1000],
            "due_at": s, "end_at": e, "all_day": all_day,
            "notes": "\n".join(x for x in (loc and f"Location: {loc}", desc[:2000]) if x) or None,
        })
    return out


async def sync_feed(feed_id: str) -> dict[str, Any]:
    feed = await db.fetch_one(f"SELECT {FEED_COLS}, url, auth_enc FROM calendar_feeds WHERE id = :id AND deleted = 0",
                              {"id": feed_id})
    if not feed:
        raise ValueError("Calendar feed not found")
    now = datetime.now(timezone.utc).replace(tzinfo=None)
    start, end = now - timedelta(days=FEED_PAST_DAYS), now + timedelta(days=FEED_FUTURE_DAYS)
    try:
        if feed["url"].startswith("school:"):
            from . import school
            events, start, end = await school.read(feed, start, end)
        else:
            # 2.x saved raw calendar URLs. Continue to read those after an upgrade.
            url = security.decrypt(feed["auth_enc"]) if feed["url"] == PRIVATE_CALENDAR else feed["url"]
            async with httpx.AsyncClient(timeout=30, follow_redirects=True,
                                         headers={"User-Agent": "Verlium calendar sync"}) as c:
                r = await c.get(feed_url(url))
                r.raise_for_status()
            events = await asyncio.to_thread(parse_ics, r.content, start, end)
    except Exception as e:
        msg = "Calendar sync failed. Check access and the connection settings (" + type(e).__name__ + ")."
        await db.execute("UPDATE calendar_feeds SET last_error = :e, last_synced = :t WHERE id = :id",
                         {"id": feed_id, "e": msg, "t": now})
        raise ValueError(f"Could not read calendar: {msg}") from e

    existing = {r["external_uid"]: r for r in await db.fetch_all(
        "SELECT id, external_uid, title, due_at, end_at, all_day, notes FROM planner_items "
        "WHERE feed_id = :f AND deleted = 0", {"f": feed_id})}
    seen, added, changed = set(), 0, 0
    for ev in events:
        uid = ev["external_uid"]
        seen.add(uid)
        params = {"t": ev["title"], "d": ev["due_at"], "e": ev["end_at"], "a": int(ev["all_day"]), "n": ev["notes"]}
        old = existing.get(uid)
        if old is None:
            await db.execute(
                "INSERT INTO planner_items (id, notebook_id, kind, title, notes, due_at, end_at, all_day, origin, "
                "feed_id, external_uid) VALUES (:id, :nb, :k, :t, :n, :d, :e, :a, 'feed', :f, :u)",
                {**params, "id": db.new_id(), "nb": feed["notebook_id"], "k": feed["kind"], "f": feed_id, "u": uid})
            added += 1
        elif (old["title"], old["due_at"], old["end_at"], int(old["all_day"]), old["notes"]) != \
                (ev["title"], ev["due_at"], ev["end_at"], int(ev["all_day"]), ev["notes"]):
            await db.execute("UPDATE planner_items SET title = :t, due_at = :d, end_at = :e, all_day = :a, notes = :n "
                             "WHERE id = :id", {**params, "id": old["id"]})
            changed += 1
    # Events that vanished from the feed inside the synced window were cancelled or moved.
    gone = [r["id"] for uid, r in existing.items()
            if uid not in seen and r["due_at"] is not None and start <= r["due_at"] < end]
    for item_id in gone:
        await db.execute("UPDATE planner_items SET deleted = 1 WHERE id = :id", {"id": item_id})
    await db.execute("UPDATE calendar_feeds SET last_synced = :t, last_error = NULL, item_count = :n WHERE id = :id",
                     {"id": feed_id, "t": now, "n": len(events)})
    return {"events": len(events), "added": added, "changed": changed, "removed": len(gone)}


async def feed_loop() -> None:
    """Re-sync every calendar feed every few hours while the server runs."""
    await asyncio.sleep(60)
    while True:
        try:
            feeds = await db.fetch_all("SELECT id FROM calendar_feeds WHERE deleted = 0 AND "
                                       "(last_synced IS NULL OR last_synced < :t)",
                                       {"t": datetime.now(timezone.utc).replace(tzinfo=None)
                                        - timedelta(hours=FEED_SYNC_HOURS)})
            for f in feeds:
                try:
                    await sync_feed(f["id"])
                except Exception as e:
                    log.warning("calendar feed %s failed: %s", f["id"], e)
        except Exception:
            log.exception("calendar feed loop")
        await asyncio.sleep(30 * 60)


# ---- reminders (2.0.0) -------------------------------------------------------------------------------------

REMIND_EVERY_S = 60


async def due_reminders(limit: int = 20) -> list[dict[str, Any]]:
    """Open items whose reminder time has passed and that haven't been reminded yet."""
    from . import companion
    limit = await companion.available(limit)
    if limit <= 0:
        return []
    rows = await db.fetch_all(
        f"SELECT {ITEM_COLS} FROM planner_items WHERE deleted = 0 AND status = 'open' AND reminded_at IS NULL "
        "AND remind_at IS NOT NULL AND remind_at <= :now ORDER BY remind_at FETCH FIRST :n ROWS ONLY",
        {"now": datetime.now(timezone.utc).replace(tzinfo=None), "n": limit})
    return [row_out(r) for r in rows]


async def mark_reminded(item_id: str) -> None:
    await db.execute("UPDATE planner_items SET reminded_at = :t WHERE id = :id",
                     {"t": datetime.now(timezone.utc).replace(tzinfo=None), "id": item_id})


async def _push(url: str, item: dict[str, Any]) -> bool:
    """One ntfy notification (https://docs.ntfy.sh/publish/). The topic URL comes from VERLIUM_NTFY_URL."""
    body = item["title"]
    if item.get("due_at"):
        body += f" (due {item['due_at']})"
    try:
        async with httpx.AsyncClient(timeout=15) as client:
            r = await client.post(url, content=body.encode(), headers={"Title": "Verlium reminder", "Tags": "bell"})
        return r.status_code < 300
    except httpx.HTTPError as e:
        log.warning("reminder push failed: %s", e)
        return False


async def reminder_loop() -> None:
    """Every minute: push due reminders through ntfy when it's set up. Without ntfy the app shows them (GET
    /planner/reminders) and marks them seen, so the server never drops one the user hasn't been shown."""
    from .config import get_settings

    await asyncio.sleep(30)
    while True:
        try:
            from . import companion
            await companion.tick(await companion.settings(), datetime.now(timezone.utc).replace(tzinfo=None))
            url = getattr(get_settings(), "ntfy_url", "") or ""
            if url:
                for item in await due_reminders():
                    if await _push(url, item):
                        await mark_reminded(item["id"])
        except Exception:
            log.exception("reminder loop")
        await asyncio.sleep(REMIND_EVERY_S)
