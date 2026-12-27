from __future__ import annotations

import json
import logging
import re
import time

from fastapi import APIRouter, Header, HTTPException, UploadFile
from fastapi.responses import FileResponse, StreamingResponse
from pydantic import BaseModel

from .. import conversation, attachments, blobs, chat_actions, compat, db, mathcheck, memory, planner, rag, turns, worker
from ..providers import ProviderError, require_role
from .notebooks import get_or_404

router = APIRouter(tags=["chat"])

MSG_COLS = ("id, notebook_id, thread_id, role, content, citations, thinking, steps, attachments, summary, actions, "
            "created_at")
THREAD_COLS = "id, notebook_id, title, summary, created_at, updated_at"
# Optional request parameters a chat model's provider rejected, per model id: they're left out from then on.
REJECTED: dict[str, set[str]] = {}
OPTIONAL = ("tools", "stream_options", "verbosity", "reasoning_effort")  # left out one at a time, in this order
log = logging.getLogger("verlium.chat")


def _drop(error: str, sent: dict) -> tuple[str, bool] | None:
    """Which optional parameter to leave out after a rejected request: the one the error names, else the next one
    in OPTIONAL order. (name, named_in_error), or None when there is nothing left to try."""
    low = error.lower()
    for k in OPTIONAL:
        if k in sent and (k in low or (k == "stream_options" and "include_usage" in low)
                          or (k == "tools" and ("tool" in low or "function" in low))):
            return k, True
    return next(((k, False) for k in OPTIONAL if k in sent), None)


def answered_step(model: str, sent: dict, used: dict, finish: str | None, rejected: set[str]) -> dict:
    """The last line of an answer's steps: which model answered, with which settings, how many tokens it wrote,
    and whether it was cut off. Makes "why is this answer short?" answerable from the app."""
    bits = [model.split("/")[-1]]
    if "reasoning_effort" in sent:
        bits.append(f"effort {sent['reasoning_effort']}")
    if used.get("output"):
        bits.append(f"{used['output']:,} tokens" + (f" ({used['reasoning']:,} thinking)" if used.get("reasoning") else ""))
    if rejected:
        bits.append("provider doesn't take: " + ", ".join(sorted(rejected)))
    cut = finish == "length"
    return {"type": "model", "label": "Answer cut off" if cut else "Answered",
            "detail": " · ".join(bits) + (" · hit the output limit" if cut else "")}



class HistoryItem(BaseModel):
    role: str
    content: str


class AskIn(BaseModel):
    id: str | None = None                 # client id for the user message
    question: str
    model: str | None = None
    thread_id: str | None = None          # None = start a new thread (ignored when incognito)
    incognito: bool = False               # nothing is stored; the client sends its own history
    history: list[HistoryItem] = []       # incognito only
    source_ids: list[str] | None = None   # default: the notebook's selected sources
    reasoning_effort: str | None = None   # none | low | medium | high | xhigh | max (models that support it)
    attachment_ids: list[str] = []        # images / videos uploaded via POST /notebooks/{nid}/attachments
    replace_from: str | None = None       # editing: this user message and everything after it is dropped first
    aside: bool = False                   # "ask about this" side chat: incognito, no turn summary
    now: str | None = None                # the app's local time with offset (2.0.0): dates for planner suggestions


class ActionPatch(BaseModel):
    status: str                           # accepted | dismissed
    output_id: str | None = None          # the Studio output the app created for an accepted suggestion
    item_ids: list[str] | None = None     # the planner items it added


class ThreadPatch(BaseModel):
    title: str


class BranchIn(BaseModel):
    message_id: str                       # user message to branch at; its answer is copied too


def sse(event: str, data) -> str:
    return f"event: {event}\ndata: {json.dumps(data, default=str)}\n\n"


# ---- threads ----------------------------------------------------------------------

async def _adopt_orphans(nid: str) -> None:
    """Messages from before threads existed are moved into one 'Earlier chat' thread."""
    if await db.fetch_one("SELECT 1 x FROM chat_messages WHERE notebook_id=:nb AND thread_id IS NULL AND deleted=0 "
                          f"AND {db.IN_ACTIVE_NOTEBOOK} FETCH FIRST 1 ROWS ONLY", {"nb": nid}):
        tid = db.new_id()
        await db.execute("INSERT INTO chat_threads (id, notebook_id, title) VALUES (:id, :nb, 'Earlier chat')",
                         {"id": tid, "nb": nid})
        await db.execute("UPDATE chat_messages SET thread_id=:t WHERE notebook_id=:nb AND thread_id IS NULL",
                         {"t": tid, "nb": nid})


@router.get("/notebooks/{nid}/threads")
async def list_threads(nid: str):
    await _adopt_orphans(nid)
    return await db.fetch_all(
        f"SELECT {', '.join('t.' + c.strip() for c in THREAD_COLS.split(','))}, "
        "(SELECT COUNT(*) FROM chat_messages m WHERE m.thread_id = t.id AND m.deleted = 0) message_count "
        "FROM chat_threads t WHERE t.notebook_id=:nb AND t.deleted=0 "
        f"AND {db.IN_ACTIVE_NOTEBOOK} ORDER BY t.updated_at DESC", {"nb": nid})


async def _summarize_previous(nid: str, except_id: str | None = None) -> None:
    """When a new chat starts, recap the most recent finished thread in the background."""
    prev = await db.fetch_one(
        "SELECT t.id FROM chat_threads t WHERE t.notebook_id=:nb AND t.deleted=0 AND t.summary IS NULL "
        "AND t.id <> NVL(:ex, '-') AND EXISTS (SELECT 1 FROM chat_messages m WHERE m.thread_id=t.id AND m.role='assistant') "
        "ORDER BY t.updated_at DESC FETCH FIRST 1 ROWS ONLY", {"nb": nid, "ex": except_id})
    if prev:
        await worker.enqueue("summarize_thread", nid, prev["id"])


@router.post("/notebooks/{nid}/threads")
async def create_thread(nid: str):
    await get_or_404(nid)
    tid = db.new_id()
    await db.execute("INSERT INTO chat_threads (id, notebook_id) VALUES (:id, :nb)", {"id": tid, "nb": nid})
    await _summarize_previous(nid, tid)
    return await db.fetch_one(f"SELECT {THREAD_COLS}, 0 message_count FROM chat_threads WHERE id=:id", {"id": tid})


@router.patch("/threads/{tid}")
async def rename_thread(tid: str, body: ThreadPatch):
    if not await db.execute(f"UPDATE chat_threads SET title=:t WHERE id=:id AND deleted=0 AND {db.IN_ACTIVE_NOTEBOOK}",
                            {"t": body.title[:500], "id": tid}):
        raise HTTPException(404, "Thread not found")
    return {"ok": True}


async def _delete_history(target: str, *, whole_notebook: bool):
    # Take the same locks in the same order as a discussion save. A device
    # retrying an offline POST must not leave a child behind a deleted answer.
    message, record, thread = (("notebook_id",) * 3 if whole_notebook else ("thread_id", "parent_id", "id"))
    params = {"id": target}
    async with db.pool().acquire() as conn:
        with conn.cursor() as cur:
            await cur.execute(f"UPDATE chat_messages SET deleted=1 WHERE {message}=:id AND deleted=0", params)
            await cur.execute(f"DELETE FROM study_records WHERE {record}=:id AND kind IN ('subchat','bookmark')", params)
            await cur.execute(f"UPDATE chat_threads SET deleted=1 WHERE {thread}=:id AND deleted=0", params)
        await conn.commit()


@router.delete("/threads/{tid}")
async def delete_thread(tid: str):
    if not await db.fetch_one(f"SELECT id FROM chat_threads WHERE id=:id AND {db.IN_ACTIVE_NOTEBOOK}", {"id": tid}):
        raise HTTPException(404, "Thread not found")
    await _delete_history(tid, whole_notebook=False)
    return {"ok": True}


@router.get("/threads/{tid}/messages")
async def thread_messages(tid: str, x_verlium_app: str = Header(default="")):
    rows = await db.fetch_all(f"SELECT {MSG_COLS} FROM chat_messages WHERE thread_id=:id AND deleted=0 "
                              f"AND {db.IN_ACTIVE_NOTEBOOK} ORDER BY created_at", {"id": tid})
    if not compat.app_at_least(x_verlium_app, "3.0.0"):
        for row in rows:
            row["actions"] = [a for a in row.get("actions") or [] if a.get("kind") != "save"]
    return rows


@router.post("/threads/{tid}/branch")
async def branch_thread(tid: str, body: BranchIn):
    """Copy the chat up to and including this user message's answer into a new thread."""
    src = await db.fetch_one(f"SELECT {THREAD_COLS} FROM chat_threads WHERE id=:id AND deleted=0 "
                             f"AND {db.IN_ACTIVE_NOTEBOOK}", {"id": tid})
    msgs = await thread_messages(tid, "3.0.0")
    at = next((i for i, m in enumerate(msgs) if m["id"] == body.message_id), None)
    if not src or at is None:
        raise HTTPException(404, "Message not found")
    end = at + 1 if at + 1 < len(msgs) and msgs[at + 1]["role"] == "assistant" else at
    new = db.new_id()
    await db.execute("INSERT INTO chat_threads (id, notebook_id, title) VALUES (:id, :nb, :t)",
                     {"id": new, "nb": src["notebook_id"], "t": f"{src['title'][:480]} (branch)"})
    for m in msgs[:end + 1]:  # one by one: JSON columns are NULL on some rows, which a batch bind can't mix
        await db.execute(
            "INSERT INTO chat_messages (id, notebook_id, thread_id, role, content, citations, thinking, steps, "
            "attachments, summary, actions, created_at) VALUES (:id, :nb, :t, :r, :c, :cit, :th, :st, :a, :su, :ac, :ca)",
            {"id": db.new_id(), "nb": m["notebook_id"], "t": new, "r": m["role"], "c": m["content"],
             "cit": m["citations"], "th": m["thinking"], "st": m["steps"], "a": m["attachments"],
             "su": m["summary"], "ac": m.get("actions"), "ca": m["created_at"]})
    return await db.fetch_one(f"SELECT {THREAD_COLS}, :n message_count FROM chat_threads WHERE id=:id",
                              {"id": new, "n": end + 1})


@router.delete("/notebooks/{nid}/chat")
async def clear_history(nid: str):
    await get_or_404(nid)
    await _delete_history(nid, whole_notebook=True)
    return {"ok": True}


# ---- ask --------------------------------------------------------------------------

@router.post("/notebooks/{nid}/chat")
async def ask(nid: str, body: AskIn, x_verlium_app: str = Header(default="")):
    """SSE stream: start → step* → (thinking | delta)* → done (final renumbered message) | error."""
    nb = await get_or_404(nid)
    if not body.question.strip() and not body.attachment_ids:
        raise HTTPException(400, "Question is empty")
    atts = await attachments.load(nid, body.attachment_ids)
    # A photo sent on its own usually means "help me with this", not "describe it": asking "What's in this image?"
    # made the model describe a workbook page instead of doing it (1.4.0 answer evals).
    question = body.question.strip() or ("(The user sent this video without a message.)"
                                         if atts and atts[0]["kind"] == "video"
                                         else "(The user sent this photo without a message.)")
    try:
        cfg = await require_role("chat")
    except ProviderError as e:
        raise HTTPException(400, str(e))

    if body.model and body.model.strip():
        cfg.model_id = body.model.strip()[:250]
    if body.source_ids is None:
        sids = [r["id"] for r in await db.fetch_all(
            "SELECT id FROM sources WHERE notebook_id=:id AND deleted=0 AND selected=1 AND status='ready'", {"id": nid})]
    else:
        sids = body.source_ids

    thread_id = None
    if body.incognito:
        hist = [h.model_dump() for h in body.history[-96:]]
    else:
        thread_id = body.thread_id
        existing = thread_id and await db.fetch_one("SELECT notebook_id,deleted FROM chat_threads WHERE id=:id",
                                                    {"id": thread_id})
        if existing and (existing["notebook_id"] != nid or existing["deleted"]):
            raise HTTPException(409, "Thread was deleted or belongs to another notebook")
        if not existing:
            thread_id = thread_id or db.new_id()
            await db.execute("INSERT INTO chat_threads (id, notebook_id, title) VALUES (:id, :nb, :t)",
                             {"id": thread_id, "nb": nid, "t": question[:80]})
            await _summarize_previous(nid, thread_id)
        else:
            await db.execute("UPDATE chat_threads SET title = CASE WHEN title='New chat' THEN :t ELSE title END "
                             "WHERE id=:id", {"id": thread_id, "t": question[:80]})
            if body.replace_from:
                await db.execute(
                    "UPDATE chat_messages SET deleted=1 WHERE thread_id=:t AND deleted=0 AND created_at >= "
                    "(SELECT created_at FROM chat_messages WHERE id=:m AND thread_id=:t)",
                    {"t": thread_id, "m": body.replace_from})
                await db.execute("DELETE FROM study_records r WHERE parent_id=:t AND kind IN ('bookmark','subchat') "
                                 "AND NOT EXISTS (SELECT 1 FROM chat_messages m WHERE m.thread_id=:t AND m.deleted=0 "
                                 "AND m.id=JSON_VALUE(r.payload, '$.answer_id'))", {"t": thread_id})
        hist = await db.fetch_all(
            "SELECT role,content,attachments FROM (SELECT role,content,attachments,created_at, "
            "ROW_NUMBER() OVER (ORDER BY created_at DESC) recent_rank, ROW_NUMBER() OVER (ORDER BY created_at) first_rank "
            "FROM chat_messages WHERE thread_id=:id AND deleted=0) WHERE recent_rank<=96 OR first_rank=1 ORDER BY created_at",
            {"id": thread_id})
        # A numbered follow-up often points back to the worksheet in a previous photo.
        if not atts and re.search(r"\b(?:number|num|question|problem|part|exercise|q)\s*#?\s*\d+|#\d+", question, re.I):
            previous = next(([a["id"] for a in h["attachments"] if a.get("kind") == "image"]
                             for h in reversed(hist) if h.get("attachments") and h["role"] == "user"
                             and any(a.get("kind") == "image" for a in h["attachments"])), [])
            if previous:
                atts = await attachments.load(nid, previous)
        for h in hist:
            if h.get("attachments"):
                names = ", ".join(a.get("name") or a.get("kind") for a in h["attachments"])
                h["content"] = f"[Attached: {names}]\n{h['content'] or ''}"

    personal, n_mem, recap = ("", 0, False) if body.incognito else await memory.context_block(nid, thread_id, question)
    history_budget = max(2000, min(150000, int(rag.budgets(cfg, len(question) + len(personal)) * .65)))
    hist = conversation.history_for(hist, question, history_budget)
    hist_chars = len(question) + sum(len(h["content"] or "") for h in hist) + len(personal)
    t0 = time.perf_counter()
    found: dict = {}
    chunks = await rag.retrieve(nid, conversation.retrieval_query(hist, question), sids, rag.budgets(cfg, hist_chars), found)
    search_ms = round((time.perf_counter() - t0) * 1000)

    n_src = len({c.source_id for c in chunks})
    steps = [{"type": "search", "label": "Searched your sources",
              "detail": f"Read {len(chunks)} passage{'s' if len(chunks) != 1 else ''} from {n_src} "
                        f"source{'s' if n_src != 1 else ''} ({search_ms} ms)"}]
    if found.get("embed_model"):  # meaning search ran (sources too big to send whole)
        steps.append({"type": "embed", "label": "Matched by meaning",
                      "detail": f"{found['by_meaning']} close passages · {found['embed_model']}"})
    if n_mem or recap:
        profile = await memory.cached_profile() if n_mem else None
        steps.append({"type": "memory", "label": "Personalised",
                      "detail": ", ".join(filter(None, [f"{n_mem} memories" if n_mem else "",
                                                       "recap of your last chat" if recap else ""])),
                      **({"note": profile} if profile else {})})

    user_id = body.id or db.new_id()
    if not body.incognito:
        await db.execute("INSERT INTO chat_messages (id, notebook_id, thread_id, role, content, attachments) "
                         "VALUES (:id, :nb, :t, 'user', :c, :a)",
                         {"id": user_id, "nb": nid, "t": thread_id, "c": body.question,
                          "a": [attachments.public(a) for a in atts] or None})

    # ChatGPT's Thinking answers run at about API "high" effort and a fairly verbose setting, and no output cap:
    # long exercise sets need room. A gateway that rejects one of the optional parameters gets a retry without
    # that one (see _drop), and it stays dropped for that model.
    effort = body.reasoning_effort or cfg.params.get("reasoning_effort") or "high"
    verbosity = cfg.params.get("verbosity") or "high"
    rejected = REJECTED.setdefault(cfg.model_id, set())
    cards = compat.app_at_least(x_verlium_app, "1.4.0")  # older apps would show ```card blocks as code
    # Chat actions (2.0.0): Studio and planner suggestions, shown as cards. Older apps can't show the cards, side
    # chats stay plain answers, and Settings → Chat tools can turn either off.
    tool_settings = await chat_actions.get_settings()
    action_tools = [] if body.aside or not compat.app_at_least(x_verlium_app, "2.0.0") else \
        chat_actions.tools_for(tool_settings, bool(sids))
    if not body.aside and compat.app_at_least(x_verlium_app, "3.0.0"):
        action_tools.append(chat_actions.SAVE_TOOL)
    extra_system = "\n\n".join(filter(None, [
        await chat_actions.planner_context(body.now, nid) if any(
            t["function"]["name"] == "suggest_tasks" for t in action_tools) else "",
        chat_actions.tools_prompt(action_tools)]))
    actions: list[dict] = []

    async def stream():
        yield sse("start", {"user_message_id": user_id, "thread_id": thread_id, "incognito": body.incognito})
        for s in steps:
            yield sse("step", s)
        text_parts: list[str] = []
        think_parts: list[str] = []
        images: list[str] = []
        att_text = ""
        try:
            if atts:
                images, att_text, att_steps = await attachments.build_input(cfg, atts)
                for st in att_steps:
                    steps.append(st)
                    yield sse("step", st)
        except Exception as e:
            yield sse("error", {"message": (str(e) or type(e).__name__)[:500]})
            return
        # The model may call check_maths (mathcheck.TOOL) before answering: run the checks, give it the results
        # and let it continue, up to MAX_TOOL_ROUNDS times.
        use_tools = cfg.params.get("tools") is not False and cfg.model_id not in mathcheck.NO_TOOLS
        extra: list[dict] = []
        rounds, retried_images = 0, False
        continuations = 0
        tried: list[tuple[str, bool]] = []  # optional parameters left out after a rejection (name, named in the error)
        used = {"output": 0, "reasoning": 0, "prompt": 0}
        stats: dict = {}
        sent: dict = {}
        while True:
            messages = rag.build_messages(cfg, nb["chat_config"], hist, question, chunks, personal,
                                          images=images, attachment_text=att_text, cards=cards) + extra
            if extra_system and use_tools:
                messages[0] = {**messages[0], "content": messages[0]["content"] + "\n\n" + extra_system}
            round_start, calls = len(text_parts), None
            left_out = rejected | {name for name, _ in tried}
            sent = {k: v for k, v in {"reasoning_effort": effort, "verbosity": verbosity,
                                      "stream_options": {"include_usage": True},
                                      "tools": [mathcheck.TOOL, *action_tools] if use_tools else None}.items()
                    if v is not None and k not in left_out}
            stats = {}
            try:
                async for kind, chunk in cfg.client().chat_stream(
                        cfg.model_id, messages, stats=stats, temperature=cfg.params.get("temperature"), **sent):
                    if kind == "tool_calls":
                        calls = chunk
                    elif kind == "thinking":
                        think_parts.append(chunk)
                        yield sse("thinking", {"text": chunk})
                    else:
                        text_parts.append(chunk)
                        yield sse("delta", {"text": chunk})
            except Exception as e:  # provider/network error mid-stream
                rejected_request = (not text_parts and not extra and isinstance(e, ProviderError)
                                    and e.status in (400, 404, 422))
                about_images = images and re.search(r"image|vision|modal", str(e), re.I)
                drop = _drop(str(e), sent) if rejected_request and not about_images else None
                if drop:
                    tried.append(drop)
                    log.info("%s rejected a request (%s); retrying without %s", cfg.model_id, str(e)[:200], drop[0])
                    continue
                # A text-only model rejecting the images: let the Vision model describe them, then ask again.
                if not retried_images and images and not text_parts and isinstance(e, ProviderError) and e.status == 400:
                    retried_images = True
                    try:
                        images, att_text, att_steps = await attachments.build_input(cfg, atts, force_describe=True)
                    except Exception as e2:
                        yield sse("error", {"message": (str(e2) or type(e2).__name__)[:500]})
                        return
                    for st in att_steps[-1:]:
                        steps.append(st)
                        yield sse("step", st)
                    continue
                yield sse("error", {"message": (str(e) or type(e).__name__)[:500]})
                return
            u = stats.get("usage") or {}
            used["output"] += u.get("completion_tokens") or 0
            used["reasoning"] += (u.get("completion_tokens_details") or {}).get("reasoning_tokens") or 0
            used["prompt"] += u.get("prompt_tokens") or 0
            if not calls:
                fragment = "".join(text_parts[round_start:])
                if stats.get("finish_reason") == "length" and fragment.strip() and continuations < 2:
                    continuations += 1
                    use_tools = False
                    extra.extend([{"role": "assistant", "content": fragment},
                                  {"role": "user", "content": conversation.RESUME}])
                    yield sse("step", {"type": "model", "label": "Continuing answer", "detail": "Output limit reached"})
                    continue
                break
            if rounds >= mathcheck.MAX_TOOL_ROUNDS:
                use_tools = False  # enough checking: make it answer
                continue
            rounds += 1
            # Text written before a tool call ("Let me check…") isn't part of the answer.
            said = "".join(text_parts[round_start:])
            del text_parts[round_start:]
            yield sse("replace", {"text": "".join(text_parts)})
            calls = [{**c, "id": c["id"] or f"call_{rounds}_{i}"} for i, c in enumerate(calls)]
            extra.append({"role": "assistant", "content": said or None, "tool_calls": [
                {"id": c["id"], "type": "function", "function": {"name": c["name"], "arguments": c["arguments"] or "{}"}}
                for c in calls]})
            for c in calls:
                if c["name"] == "check_maths":
                    result, st = await mathcheck.run_checks(c["arguments"])
                    steps.append(st)
                    yield sse("step", st)
                elif c["name"] in chat_actions.NAMES:
                    action, result = await _run_action(nid, c, actions, tool_settings, body.now, sids)
                    if action:
                        actions.append(action)
                        yield sse("action", action)
                else:
                    result = f"Unknown tool {c['name']!r}."
                extra.append({"role": "tool", "tool_call_id": c["id"], "content": result})
        # The request worked: remember what the provider wouldn't take (named in its error, or the last thing
        # left out before it worked), so later answers don't pay for the failed attempts.
        for i, (name, named) in enumerate(tried):
            if named or i == len(tried) - 1:
                rejected.add(name)
                if name == "tools":
                    mathcheck.NO_TOOLS.add(cfg.model_id)
        steps.append(answered_step(cfg.model_id, sent, used, stats.get("finish_reason"), rejected))
        yield sse("step", steps[-1])
        log.info("answer %s: model=%s sent=%s used=%s finish=%s rejected=%s system_prompt_chars=%d history=%d",
                 user_id, cfg.model_id, {k: v for k, v in sent.items() if k != "tools"} | {"tools": "tools" in sent},
                 used, stats.get("finish_reason"), sorted(rejected), len(messages[0]["content"]), len(hist))
        text, cites = rag.finalize_citations("".join(text_parts).strip(), chunks)
        thinking = "".join(think_parts).strip() or None
        mid = db.new_id()
        if not body.incognito:
            steps[-1].update(model=cfg.model_id, usage=used)
            await db.execute(
                "INSERT INTO chat_messages (id, notebook_id, thread_id, role, content, citations, thinking, steps, "
                "actions) VALUES (:id, :nb, :t, 'assistant', :c, :cit, :th, :st, :ac)",
                {"id": mid, "nb": nid, "t": thread_id, "c": text, "cit": cites, "th": thinking, "st": steps,
                 "ac": actions or None})
            await db.execute("UPDATE chat_threads SET summary = NULL WHERE id=:id", {"id": thread_id})
        yield sse("done", {"id": mid, "thread_id": thread_id, "content": text, "citations": cites,
                           "thinking": thinking, "steps": steps, "actions": actions})
        # After the answer: a short title for the request and a line on the answer (chat header, prompt rail).
        if body.aside or not text:
            return
        turn = await turns.summarize_turn(body.question, text, [a.get("name") or a["kind"] for a in atts])
        if not turn:
            return
        title = None
        if not body.incognito:
            await db.execute("UPDATE chat_messages SET summary=:s WHERE id=:id", {"s": turn["title"], "id": user_id})
            await db.execute("UPDATE chat_messages SET summary=:s WHERE id=:id", {"s": turn["summary"], "id": mid})
            row = await db.fetch_one("SELECT title FROM chat_threads WHERE id=:id", {"id": thread_id})
            if row and row["title"] in (question[:80], body.question[:80], "New chat"):  # still the raw prompt
                title = turn["title"]
                await db.execute("UPDATE chat_threads SET title=:t WHERE id=:id", {"t": title, "id": thread_id})
        yield sse("turn", {"user_message_id": user_id, "id": mid, "title": turn["title"],
                           "summary": turn["summary"], "thread_title": title})

    return StreamingResponse(stream(), media_type="text/event-stream",
                             headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"})


async def _run_action(nid: str, call: dict, done: list[dict], settings: dict, now: str | None,
                      sids: list[str]) -> tuple[dict | None, str]:
    """One suggest_studio / suggest_tasks call -> (the action for the app, the tool result for the model)."""
    name = call["name"]
    kind = name.removeprefix("suggest_")
    if any(a["kind"] == kind for a in done):
        return None, f"You already called {name} in this answer; answer without calling it again."
    args = chat_actions._args(call["arguments"])
    if kind == "save":
        action = chat_actions.save_action(args)
    elif kind == "studio":
        action = chat_actions.studio_action(args, settings)  # always a suggestion: made only when the user taps Create
    else:
        action = chat_actions.tasks_action(args, now, await planner._courses(), nid)
    return action, chat_actions.tool_result(action, name)


@router.patch("/messages/{mid}/actions/{aid}")
async def update_action(mid: str, aid: str, body: ActionPatch):
    """The user accepted or dismissed a chat action card."""
    if body.status not in ("accepted", "dismissed"):
        raise HTTPException(400, "status must be accepted or dismissed")
    row = await db.fetch_one(f"SELECT actions FROM chat_messages WHERE id=:id AND deleted=0 AND {db.IN_ACTIVE_NOTEBOOK}",
                             {"id": mid})
    acts = (row or {}).get("actions") or []
    hit = next((a for a in acts if a.get("id") == aid), None)
    if not row or not hit:
        raise HTTPException(404, "Action not found")
    hit["status"] = body.status
    if body.output_id:
        hit["output_id"] = body.output_id
    if body.item_ids is not None:
        hit["item_ids"] = body.item_ids
    await db.execute("UPDATE chat_messages SET actions=:a WHERE id=:id", {"a": acts, "id": mid})
    return hit


@router.get("/notebooks/{nid}/suggestions")
async def suggestions(nid: str):
    """Three suggested questions shown under the notebook summary."""
    nb = await get_or_404(nid)
    if not nb["summary"]:
        return []
    cfg = await require_role("chat")
    try:
        data = await cfg.client().chat_json(cfg.model_id, (
            "Suggest 3 short, specific questions a curious reader would ask about these sources. "
            'Reply with JSON only: {"questions": ["...", "...", "..."]}\n\n' + nb["summary"]), temperature=0.7)
    except (ProviderError, ValueError):
        return []
    return (data.get("questions") if isinstance(data, dict) else data or [])[:3]


# ---- attachments ------------------------------------------------------------------

@router.post("/notebooks/{nid}/attachments")
async def upload_attachment(nid: str, file: UploadFile):
    await get_or_404(nid)
    data = await file.read()
    try:
        return await attachments.save_upload(nid, data, file.filename or "upload", file.content_type)
    except ValueError as e:
        raise HTTPException(400, str(e))


async def _attachment(aid: str) -> dict:
    row = await db.fetch_one(f"SELECT * FROM chat_attachments WHERE id=:id AND deleted=0 AND {db.IN_ACTIVE_NOTEBOOK}",
                             {"id": aid})
    if not row:
        raise HTTPException(404, "Attachment not found")
    return row


@router.get("/attachments/{aid}/media")
async def attachment_media(aid: str):
    """Original file, with Range support for video seeking. Players pass ?token=."""
    a = await _attachment(aid)
    return FileResponse(blobs.path_for(a["blob_key"]), media_type=a["mime"], filename=a["name"],
                        content_disposition_type="inline")


@router.get("/attachments/{aid}/thumb")
async def attachment_thumb(aid: str):
    a = await _attachment(aid)
    return FileResponse(blobs.path_for(a["thumb_key"] or a["blob_key"]), media_type="image/jpeg")
