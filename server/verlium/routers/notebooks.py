from __future__ import annotations

import asyncio
import io
from typing import Any

from fastapi import APIRouter, HTTPException, Response, UploadFile
from pydantic import BaseModel, Field

from .. import db

router = APIRouter(prefix="/notebooks", tags=["notebooks"])

NB_COLS = "id, title, emoji, summary, chat_config, created_at, updated_at, NVL(icon_rev, 0) icon_rev"


class NotebookIn(BaseModel):
    id: str | None = None  # client-generated UUID (offline create)
    title: str | None = None
    emoji: str | None = None


class NotebookPatch(BaseModel):
    title: str | None = None
    emoji: str | None = None
    chat_config: dict[str, Any] | None = Field(default=None, description="{goal, custom_prompt, visuals}")


async def get_or_404(nid: str) -> dict:
    nb = await db.fetch_one(f"SELECT {NB_COLS} FROM notebooks WHERE id=:id AND deleted=0", {"id": nid})
    if not nb:
        raise HTTPException(404, "Notebook not found")
    return nb


@router.get("")
async def list_notebooks():
    return await db.fetch_all(
        f"SELECT {NB_COLS.replace('NVL(icon_rev', 'NVL(n.icon_rev')}, "
        "(SELECT COUNT(*) FROM sources s WHERE s.notebook_id = n.id AND s.deleted = 0) source_count "
        "FROM notebooks n WHERE n.deleted = 0 ORDER BY n.updated_at DESC")


@router.post("")
async def create_notebook(body: NotebookIn):
    nid = body.id or db.new_id()
    await db.execute("INSERT INTO notebooks (id, title, emoji) VALUES (:id, :t, :e)",
                     {"id": nid, "t": body.title or "Untitled notebook", "e": body.emoji})
    return await get_or_404(nid)


@router.get("/{nid}")
async def get_notebook(nid: str):
    return await get_or_404(nid)


@router.patch("/{nid}")
async def update_notebook(nid: str, body: NotebookPatch):
    await get_or_404(nid)
    fields = body.model_dump(exclude_none=True)
    if len(fields.get("emoji", "").encode()) > 16:
        raise HTTPException(400, "Pick a single emoji")
    if fields:
        if "chat_config" in fields:
            fields["chat_config"].pop("length", None)  # retired: answers are as long as the question needs
        if "chat_config" in fields and fields["chat_config"].get("custom_prompt"):
            fields["chat_config"]["custom_prompt"] = fields["chat_config"]["custom_prompt"][:10000]
        sets = ", ".join(f"{k} = :{k}" for k in fields)
        await db.execute(f"UPDATE notebooks SET {sets} WHERE id = :id", {**fields, "id": nid})
    return await get_or_404(nid)


@router.delete("/{nid}")
async def delete_notebook(nid: str):
    await get_or_404(nid)
    for table in ("sources", "notes", "chat_messages"):
        await db.execute(f"UPDATE {table} SET deleted = 1 WHERE notebook_id = :id", {"id": nid})
    await db.execute("DELETE FROM chunks WHERE notebook_id = :id", {"id": nid})
    await db.execute("UPDATE notebooks SET deleted = 1 WHERE id = :id", {"id": nid})
    return {"ok": True}


ICON_MAX_UPLOAD = 15 * 1024 * 1024
ICON_MAX_BYTES = 30_000  # stays a plain RAW bind, well inside one database round trip


def icon_bytes(data: bytes) -> bytes:
    """Centre-crop to a square and shrink to a small WEBP for the notebook icon."""
    from PIL import Image, ImageOps

    with Image.open(io.BytesIO(data)) as im:
        im = ImageOps.exif_transpose(im).convert("RGBA")
        side = min(im.size)
        left, top = (im.width - side) // 2, (im.height - side) // 2
        im = im.crop((left, top, left + side, top + side))
        for size, quality in ((256, 82), (192, 75), (128, 70)):
            buf = io.BytesIO()
            im.resize((size, size), Image.LANCZOS).save(buf, "WEBP", quality=quality)
            if buf.tell() <= ICON_MAX_BYTES:
                break
        return buf.getvalue()


@router.put("/{nid}/icon")
async def set_icon(nid: str, file: UploadFile):
    await get_or_404(nid)
    data = await file.read(ICON_MAX_UPLOAD + 1)
    if len(data) > ICON_MAX_UPLOAD:
        raise HTTPException(413, "That image is too large (15 MB max)")
    try:
        img = await asyncio.to_thread(icon_bytes, data)
    except Exception:
        raise HTTPException(400, "That file isn't an image Verlium can read")
    await db.execute("UPDATE notebooks SET icon_image = :b, icon_rev = NVL(icon_rev, 0) + 1 WHERE id = :id",
                     {"b": img, "id": nid})
    return await get_or_404(nid)


@router.delete("/{nid}/icon")
async def clear_icon(nid: str):
    await get_or_404(nid)
    await db.execute("UPDATE notebooks SET icon_image = NULL, icon_rev = 0 WHERE id = :id", {"id": nid})
    return await get_or_404(nid)


@router.get("/{nid}/icon")
async def get_icon(nid: str):
    row = await db.fetch_one("SELECT icon_image FROM notebooks WHERE id = :id AND deleted = 0", {"id": nid})
    if not row or not row["icon_image"]:
        raise HTTPException(404, "No icon")
    # The app asks for ?v=<icon_rev>, so a new upload is a new URL and this one never changes.
    return Response(row["icon_image"], media_type="image/webp",
                    headers={"Cache-Control": "private, max-age=31536000, immutable"})
