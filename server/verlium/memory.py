"""Personalisation: long-term memories about the user, plus a recap of the previous chat thread.

Both are produced in the background when the user starts a new chat (job "summarize_thread"),
so answering never waits on them. Incognito chats are never stored or summarised.
"""
from __future__ import annotations

import array
import asyncio
import logging
from typing import Any

from . import db
from .providers import get_role

log = logging.getLogger("verlium.memory")
MAX_MEMORIES_IN_PROMPT = 40  # without embeddings: the most recent ones
ALL_MEMORIES_UNDER = 16  # this few: send them all, no search needed
RELEVANT_MEMORIES = 12  # with embeddings: the closest ones to the question...
RECENT_MEMORIES = 4  # ...plus the newest few, which often matter whatever the topic
BACKFILL_BATCH = 64


async def get_setting(key: str, default: Any = None) -> Any:
    row = await db.fetch_one("SELECT value FROM app_settings WHERE key = :k", {"k": key})
    return default if row is None or row["value"] is None else row["value"].get("v", default)


async def set_setting(key: str, value: Any) -> None:
    await db.execute(
        "MERGE INTO app_settings t USING (SELECT :k key FROM dual) s ON (t.key = s.key) "
        "WHEN MATCHED THEN UPDATE SET value = :v WHEN NOT MATCHED THEN INSERT (key, value) VALUES (:k, :v)",
        {"k": key, "v": {"v": value}})


async def personalisation_enabled() -> bool:
    return bool(await get_setting("personalise", True))


async def embed_missing(cfg) -> int:
    """Embeds memories saved before embeddings existed, or with another model. A batch per call, so a big
    backlog spreads over a few chats instead of stalling one."""
    rows = await db.fetch_all(
        "SELECT id, content FROM memories WHERE deleted = 0 AND (embedding IS NULL OR NVL(embed_model, '-') <> :em) "
        "FETCH FIRST :n ROWS ONLY", {"em": cfg.model_id, "n": BACKFILL_BATCH})
    if not rows:
        return 0
    vecs = await cfg.client().embed(cfg.model_id, [r["content"] for r in rows], cfg.params.get("dimensions"))
    await db.execute_many("UPDATE memories SET embedding = :v, embed_model = :em WHERE id = :id",
                          [{"id": r["id"], "v": array.array("f", v), "em": cfg.model_id} for r, v in zip(rows, vecs)])
    return len(rows)


async def pick_memories(query: str | None) -> list[str]:
    """The memories worth putting in the prompt. Few: all of them. Many: the ones closest in meaning to the
    question (vector search) plus the newest few. No embeddings model: the most recent ones."""
    count = (await db.fetch_one("SELECT COUNT(*) n FROM memories WHERE deleted = 0"))["n"]
    recent_sql = "SELECT content FROM memories WHERE deleted = 0 ORDER BY created_at DESC FETCH FIRST :n ROWS ONLY"
    if count <= ALL_MEMORIES_UNDER or not (query or "").strip():
        return [r["content"] for r in await db.fetch_all(recent_sql, {"n": MAX_MEMORIES_IN_PROMPT})]
    emb = await get_role("embeddings")
    if emb:
        try:
            await embed_missing(emb)
            qv = (await emb.client().embed(emb.model_id, [query[:2000]], emb.params.get("dimensions")))[0]
            close = await db.fetch_all(
                "SELECT content FROM memories WHERE deleted = 0 AND embed_model = :em AND embedding IS NOT NULL "
                "ORDER BY VECTOR_DISTANCE(embedding, :qv, COSINE) FETCH FIRST :n ROWS ONLY",
                {"em": emb.model_id, "qv": array.array("f", qv), "n": RELEVANT_MEMORIES})
            newest = await db.fetch_all(recent_sql, {"n": RECENT_MEMORIES})
            return list(dict.fromkeys([r["content"] for r in close] + [r["content"] for r in newest]))
        except Exception as e:  # embeddings down: recency still personalises
            log.warning("memory search failed, using recent memories: %s", e)
    return [r["content"] for r in await db.fetch_all(recent_sql, {"n": MAX_MEMORIES_IN_PROMPT})]


async def context_block(notebook_id: str, thread_id: str | None, query: str | None = None) -> tuple[str, int, bool]:
    """Text appended to the system prompt; returns (text, memory_count, used_recap)."""
    if not await personalisation_enabled():
        return "", 0, False
    mems = await pick_memories(query)
    recap = await db.fetch_one(
        "SELECT title, summary FROM chat_threads WHERE notebook_id = :nb AND deleted = 0 AND summary IS NOT NULL "
        "AND id <> NVL(:tid, '-') ORDER BY updated_at DESC FETCH FIRST 1 ROWS ONLY",
        {"nb": notebook_id, "tid": thread_id})
    parts = []
    if mems:
        parts.append("What you know about this user from earlier chats (use it to tailor tone, depth and "
                     "examples; never mention it unless asked):\n" + "\n".join(f"- {m}" for m in mems))
    if recap:
        parts.append(f"Recap of the user's previous chat in this notebook (\"{recap['title']}\"): {recap['summary']}")
    return "\n\n".join(parts), len(mems), bool(recap)


async def summarize_thread(thread_id: str) -> dict:
    cfg = await get_role("chat")
    th = await db.fetch_one("SELECT id, title, summary FROM chat_threads WHERE id = :id AND deleted = 0",
                            {"id": thread_id})
    if not cfg or not th:
        return {}
    msgs = await db.fetch_all("SELECT role, content FROM chat_messages WHERE thread_id = :id AND deleted = 0 "
                              "ORDER BY created_at", {"id": thread_id})
    if len(msgs) < 2:
        return {}
    transcript = "\n".join(f"{m['role'].upper()}: {(m['content'] or '')[:1500]}" for m in msgs)[-24000:]
    existing = [m["content"] for m in await db.fetch_all(
        "SELECT content FROM memories WHERE deleted = 0 ORDER BY created_at DESC FETCH FIRST 100 ROWS ONLY")]
    data = await cfg.client().chat_json(cfg.model_id, (
        "Summarise this chat between a student and their tutor. Reply with JSON only:\n"
        '{"title": "3-6 word title", "summary": "2-3 sentences: what the user wanted and where it ended", '
        '"memories": ["new durable facts about the USER (goals, courses, background, level). A preference about '
        "answers (length, style, language) only when the user said it in their own words; never infer one from "
        "how the answers happened to look. Not facts about the documents. Max 3. Skip anything already known."
        '"]}\n\n'
        f"Already known about the user:\n{chr(10).join('- ' + e for e in existing) or '(nothing)'}\n\n"
        f"CHAT:\n{transcript}"), temperature=0.2)
    await db.execute("UPDATE chat_threads SET summary = :s, title = CASE WHEN title = 'New chat' THEN :t ELSE title END "
                     "WHERE id = :id", {"id": thread_id, "s": data.get("summary"), "t": (data.get("title") or th["title"])[:500]})
    added = 0
    emb = await get_role("embeddings")
    if await personalisation_enabled():
        for fact in (data.get("memories") or [])[:3]:
            if isinstance(fact, str) and fact.strip() and fact.strip() not in existing:
                await db.execute("INSERT INTO memories (id, content, source_thread_id) VALUES (:id, :c, :t)",
                                 {"id": db.new_id(), "c": fact.strip()[:1000], "t": thread_id})
                added += 1
        if added and emb:
            try:
                await embed_missing(emb)
            except Exception as e:  # picked up again on the next chat
                log.warning("embedding new memories failed: %s", e)
    return {"summary": bool(data.get("summary")), "memories_added": added}


# ---- personalisation profile (1.3.0) ------------------------------------------------
# A short summary of what the memories say about the user, shown on the memory screen and under the
# "Personalised" step of an answer. Cached in app_settings and rebuilt when the memories change.
_profile_task: asyncio.Task | None = None


async def _profile_key() -> str:
    r = await db.fetch_one("SELECT COUNT(*) n, MAX(created_at) latest FROM memories WHERE deleted = 0")
    return f"{r['n']}:{r['latest']}"


async def profile_summary(force: bool = False) -> str | None:
    """The profile text, rebuilt now if the memories changed since it was written."""
    key = await _profile_key()
    cached = await get_setting("profile") or {}
    if not force and cached.get("key") == key:
        return cached.get("text")
    mems = [r["content"] for r in await db.fetch_all(
        "SELECT content FROM memories WHERE deleted = 0 ORDER BY created_at DESC FETCH FIRST 120 ROWS ONLY")]
    if not mems:
        await set_setting("profile", {"key": key, "text": None})
        return None
    cfg = await get_role("vision")  # cheap model; falls back to chat
    if not cfg:
        return cached.get("text")
    try:
        data = await cfg.client().chat_json(cfg.model_id, (
            "These are things a tutoring app remembers about its user. Write a short profile, addressed to the "
            "user, of what personalisation uses: who they are, what they study, and how they like answers. "
            'Reply with JSON only: {"profile": "2-3 short sentences, starting with \\"You\\""}\n\n'
            + "\n".join(f"- {m}" for m in mems)), temperature=0.2)
    except Exception as e:
        log.warning("profile summary failed: %s", e)
        return cached.get("text")
    text = (data.get("profile") if isinstance(data, dict) else None) or None
    await set_setting("profile", {"key": key, "text": text})
    return text


async def cached_profile() -> str | None:
    """Never waits on the model: returns the last profile and rebuilds it in the background when stale."""
    global _profile_task
    cached = await get_setting("profile") or {}
    if cached.get("key") != await _profile_key() and (_profile_task is None or _profile_task.done()):
        _profile_task = asyncio.create_task(profile_summary())
    return cached.get("text")
