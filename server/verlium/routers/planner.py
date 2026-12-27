"""Planner API: tasks, deadlines, exams and events across all courses, plus calendar feeds.

Capture and "plan this" return proposals only; the app saves the ones the user keeps with POST /items/bulk.
"""
from __future__ import annotations

from datetime import datetime, timezone
from pathlib import PurePath
from typing import Any

from fastapi import APIRouter, Form, HTTPException, Query, UploadFile
from pydantic import BaseModel

from .. import db, planner, security
from ..providers import ProviderError

router = APIRouter(prefix="/planner", tags=["planner"])

MAX_CAPTURE_FILE = 50 * 1024 * 1024
EDITABLE = ("notebook_id", "parent_id", "kind", "title", "notes", "due_at", "end_at", "all_day", "status",
            "priority", "effort_min", "weight", "remind_at")


class ItemIn(BaseModel):
    id: str | None = None
    notebook_id: str | None = None
    parent_id: str | None = None
    kind: str = "task"
    title: str
    notes: str | None = None
    due_at: str | None = None  # "YYYY-MM-DD" (all-day) or ISO datetime; offset-less datetimes are UTC
    end_at: str | None = None
    all_day: bool | None = None  # derived from due_at when omitted
    status: str = "open"
    priority: int = 0
    effort_min: int | None = None
    weight: str | None = None
    remind_at: str | None = None  # ISO datetime; offset-less is UTC
    origin: str = "manual"


class ItemPatch(BaseModel):
    notebook_id: str | None = None
    parent_id: str | None = None
    kind: str | None = None
    title: str | None = None
    notes: str | None = None
    due_at: str | None = None
    end_at: str | None = None
    all_day: bool | None = None
    status: str | None = None
    priority: int | None = None
    effort_min: int | None = None
    weight: str | None = None
    remind_at: str | None = None


class BulkIn(BaseModel):
    items: list[ItemIn]


class NowIn(BaseModel):
    now: str | None = None  # client local time with offset, e.g. 2026-11-28T14:03:00+08:00


class FeedIn(BaseModel):
    name: str
    url: str
    notebook_id: str | None = None
    kind: str = "event"


def _when(value: str | None, field: str) -> tuple[datetime | None, bool]:
    try:
        return planner.parse_when(value)
    except ValueError:
        raise HTTPException(400, f"{field} must be YYYY-MM-DD or an ISO date-time")


def _check(kind: str | None, status: str | None, title: str | None) -> None:
    if kind is not None and kind not in planner.KINDS:
        raise HTTPException(400, f"kind must be one of: {', '.join(planner.KINDS)}")
    if status is not None and status not in ("open", "done"):
        raise HTTPException(400, "status must be open or done")
    if title is not None and not title.strip():
        raise HTTPException(400, "title is empty")


def _item_params(body: ItemIn) -> dict[str, Any]:
    _check(body.kind, body.status, body.title)
    due, due_all_day = _when(body.due_at, "due_at")
    end, _ = _when(body.end_at, "end_at")
    all_day = due_all_day if body.all_day is None else body.all_day
    if end is not None and due is not None and end < due:
        end = None
    remind, _ = _when(body.remind_at, "remind_at")
    now = datetime.now(timezone.utc).replace(tzinfo=None)
    return {
        "id": body.id or db.new_id(), "nb": body.notebook_id, "p": body.parent_id, "k": body.kind,
        "t": body.title.strip()[:1000], "n": body.notes, "d": due, "e": end, "a": int(all_day),
        "s": body.status, "da": now if body.status == "done" else None,
        "pr": max(0, min(3, body.priority)), "ef": body.effort_min, "w": (body.weight or None) and body.weight[:100],
        "o": body.origin if body.origin in ("manual", "capture", "plan", "feed", "chat") else "manual",
        "r": remind,
    }


INSERT = ("INSERT INTO planner_items (id, notebook_id, parent_id, kind, title, notes, due_at, end_at, all_day, "
          "status, done_at, priority, effort_min, weight, origin, remind_at) "
          "VALUES (:id, :nb, :p, :k, :t, :n, :d, :e, :a, :s, :da, :pr, :ef, :w, :o, :r)")


async def _get(item_id: str) -> dict[str, Any]:
    row = await db.fetch_one(f"SELECT {planner.ITEM_COLS} FROM planner_items WHERE id = :id AND deleted = 0",
                             {"id": item_id})
    if not row:
        raise HTTPException(404, "Planner item not found")
    return row


# ---- items -------------------------------------------------------------------------------------------------

@router.get("/items")
async def list_items(from_: str | None = Query(default=None, alias="from"), to: str | None = None,
                     notebook_id: str | None = None, include_done: bool = True, parent_id: str | None = None):
    """Items whose date (or end date) falls in [from, to). Undated items are included unless a range is set."""
    where, params = ["deleted = 0"], {}
    if from_ or to:
        start, _ = _when(from_, "from") if from_ else (None, False)
        end, _ = _when(to, "to") if to else (None, False)
        if start is not None:
            where.append("NVL(end_at, due_at) >= :start")
            params["start"] = start
        if end is not None:
            where.append("due_at < :end")
            params["end"] = end
    if notebook_id:
        where.append("notebook_id = :nb")
        params["nb"] = notebook_id
    if parent_id:
        where.append("parent_id = :p")
        params["p"] = parent_id
    if not include_done:
        where.append("status = 'open'")
    rows = await db.fetch_all(f"SELECT {planner.ITEM_COLS} FROM planner_items WHERE {' AND '.join(where)} "
                              "ORDER BY due_at NULLS LAST, priority DESC, created_at", params)
    return [planner.row_out(r) for r in rows]


@router.post("/items")
async def create_item(body: ItemIn):
    p = _item_params(body)
    if not await db.fetch_one("SELECT id FROM planner_items WHERE id = :id", {"id": p["id"]}):
        await db.execute(INSERT, p)
    return planner.row_out(await _get(p["id"]))


@router.post("/items/bulk")
async def create_items(body: BulkIn):
    """Save confirmed proposals (capture inbox, "plan this") in one call."""
    rows = [_item_params(i) for i in body.items[:500]]
    for p in rows:
        if not await db.fetch_one("SELECT id FROM planner_items WHERE id = :id", {"id": p["id"]}):
            await db.execute(INSERT, p)
    if not rows:
        return []
    ids = {f"i{n}": p["id"] for n, p in enumerate(rows)}
    got = await db.fetch_all(f"SELECT {planner.ITEM_COLS} FROM planner_items WHERE id IN "
                             f"({', '.join(':' + k for k in ids)})", ids)
    return [planner.row_out(r) for r in got]


@router.patch("/items/{item_id}")
async def update_item(item_id: str, body: ItemPatch):
    old = await _get(item_id)
    fields = body.model_dump(exclude_unset=True)
    _check(fields.get("kind"), fields.get("status"), fields.get("title"))
    sets: dict[str, Any] = {}
    for k, v in fields.items():
        if k not in EDITABLE:
            continue
        if k == "remind_at":
            sets[k], _ = _when(v, k)
            if sets[k] != old.get("remind_at"):
                sets["reminded_at"] = None  # a new reminder time fires again
        elif k in ("due_at", "end_at"):
            dt, all_day = _when(v, k)
            sets[k] = dt
            if k == "due_at" and "all_day" not in fields:
                sets["all_day"] = int(all_day)
        elif k == "all_day":
            sets[k] = int(bool(v))
        elif k == "title":
            sets[k] = v.strip()[:1000]
        elif k == "priority":
            sets[k] = max(0, min(3, int(v or 0)))
        else:
            sets[k] = v
    if "status" in sets:
        if sets["status"] == "done" and old["status"] != "done":
            sets["done_at"] = datetime.now(timezone.utc).replace(tzinfo=None)
        elif sets["status"] == "open":
            sets["done_at"] = None
    if sets.get("parent_id") == item_id:
        raise HTTPException(400, "An item can't be its own parent")
    if sets:
        await db.execute(f"UPDATE planner_items SET {', '.join(f'{k} = :{k}' for k in sets)} WHERE id = :id",
                         {**sets, "id": item_id})
    return planner.row_out(await _get(item_id))


@router.get("/reminders")
async def reminders():
    """Reminders that are due and haven't gone out (no ntfy, or the push failed). The app shows them."""
    return await planner.due_reminders()


@router.post("/items/{item_id}/reminded")
async def reminded(item_id: str):
    await _get(item_id)
    await planner.mark_reminded(item_id)
    return {"ok": True}


@router.delete("/items/{item_id}")
async def delete_item(item_id: str):
    """Soft-deletes the item and its subtasks."""
    await db.execute("UPDATE planner_items SET deleted = 1 WHERE id = :id OR parent_id = :id", {"id": item_id})
    return {"ok": True}


# ---- AI: capture inbox and "plan this" ---------------------------------------------------------------------

@router.post("/capture")
async def capture(text: str | None = Form(default=None), now: str | None = Form(default=None),
                  file: UploadFile | None = None):
    """Pasted text and/or one file (PDF, image, text) -> proposed items. Nothing is saved."""
    upload = None
    if file is not None:
        data = await file.read()
        if len(data) > MAX_CAPTURE_FILE:
            raise HTTPException(413, "File is larger than 50 MB")
        upload = (PurePath(file.filename or "upload").name, file.content_type, data)
    try:
        material = await planner.material_text(text, upload)
        items = await planner.extract_items(material, now)
    except ValueError as e:
        raise HTTPException(400, str(e))
    except ProviderError as e:
        raise HTTPException(502, str(e))
    return {"items": items}


@router.post("/items/{item_id}/plan")
async def plan(item_id: str, body: NowIn):
    """Proposed subtasks spread over the days before the deadline. Nothing is saved."""
    item = planner.row_out(await _get(item_id))
    try:
        items = await planner.plan_item(item, body.now)
    except ProviderError as e:
        raise HTTPException(502, str(e))
    for i in items:
        i["parent_id"] = item_id
    return {"items": items}


# ---- calendar feeds ----------------------------------------------------------------------------------------

def _feed_out(row: dict[str, Any]) -> dict[str, Any]:
    out = dict(row)
    # HTTP errors stored by 2.x sometimes included the entire subscription URL.
    if out.get("last_error") and not out["last_error"].startswith("Calendar sync failed. Check access"):
        out["last_error"] = "Calendar sync failed. Check access and the connection settings."
    out["last_synced"] = planner.fmt_when(row.get("last_synced"), False)
    return out


@router.get("/feeds")
async def list_feeds():
    rows = await db.fetch_all(f"SELECT {planner.FEED_COLS} FROM calendar_feeds WHERE deleted = 0 ORDER BY created_at")
    return [_feed_out(r) for r in rows]


@router.post("/feeds")
async def add_feed(body: FeedIn):
    try:
        url = planner.feed_url(body.url)
    except ValueError as e:
        raise HTTPException(400, str(e))
    if body.kind not in planner.KINDS:
        raise HTTPException(400, f"kind must be one of: {', '.join(planner.KINDS)}")
    feed_id = db.new_id()
    # Both path components and query parameters can grant access to a private calendar.
    try:
        secret = security.encrypt(url)
    except (RuntimeError, ValueError) as e:
        raise HTTPException(503, "Configure VERLIUM_SECRET_KEY before saving a calendar link.") from e
    await db.execute("INSERT INTO calendar_feeds (id, name, url, notebook_id, kind, auth_enc) "
                     "VALUES (:id, :n, :u, :nb, :k, :auth)",
                     {"id": feed_id, "n": (body.name.strip() or "Calendar")[:500], "u": planner.PRIVATE_CALENDAR,
                      "nb": body.notebook_id, "k": body.kind, "auth": secret})
    result: dict[str, Any] = {}
    try:
        result = await planner.sync_feed(feed_id)
    except ValueError as e:
        result = {"error": str(e)}
    row = await db.fetch_one(f"SELECT {planner.FEED_COLS} FROM calendar_feeds WHERE id = :id", {"id": feed_id})
    return {**_feed_out(row), "sync": result}


@router.post("/feeds/{feed_id}/sync")
async def sync(feed_id: str):
    try:
        return await planner.sync_feed(feed_id)
    except ValueError as e:
        raise HTTPException(400, str(e))


@router.delete("/feeds/{feed_id}")
async def delete_feed(feed_id: str, keep_items: bool = False):
    await db.execute("UPDATE calendar_feeds SET deleted=1, auth_enc=NULL, url='removed', last_error=NULL WHERE id=:id",
                     {"id": feed_id})
    if not keep_items:
        await db.execute("UPDATE planner_items SET deleted = 1 WHERE feed_id = :id", {"id": feed_id})
    return {"ok": True}
