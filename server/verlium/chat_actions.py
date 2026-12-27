"""Chat actions (2.0.0): tools the chat model can call to offer Studio outputs and planner items.

Two tools, both governed by Settings → Chat tools (app_settings key "chat_tools"):

- suggest_studio: a quiz, flashcards, report (also the way to get a PDF: a report exports to PDF), infographic,
  mind map, slide deck, data table, audio or video overview made from the notebook's sources. Mode "auto": the
  model may suggest one, whether the user asked for it or it would help; it is always a card the user accepts
  (Create) or dismisses, and nothing is made until they accept. Mode "off": the tool isn't sent, so the chat
  never suggests Studio outputs.
- suggest_tasks: to-dos, deadlines, exams and reminders the model noticed in the conversation ("the lab report is
  due Friday"). Never saved on their own: the app shows them as a card with Add / Dismiss, the way capture
  proposals work. "on" or "off".

Each call becomes an action stored on the assistant message (chat_messages.actions) and streamed as an SSE
`action` event. The app changes an action's status (accepted / dismissed) with PATCH /messages/{mid}/actions/{aid}.
"""
from __future__ import annotations

import json
import uuid
from datetime import datetime, timedelta, timezone
from typing import Any

from . import db, memory, planner

STUDIO_TYPES = ("quiz", "flashcards", "report", "infographic", "mindmap", "slides", "table", "audio", "video")
STUDIO_MODES = ("auto", "off")
DEFAULTS = {"studio": "auto", "planner": "on"}
MAX_TASKS = 12

STUDIO_TOOL = {
    "type": "function",
    "function": {
        "name": "suggest_studio",
        "description": (
            "Suggest a Studio output from the notebook's sources: a quiz, flashcards, a report "
            "(briefing, study guide, FAQ, timeline or custom; this is also how the user gets a PDF or document, since "
            "reports export to PDF), an infographic, a mind map, a slide deck, a data table, or an audio/video "
            "overview. The user sees a card and makes it with one tap; nothing is created until they do. Call it when "
            "they ask for one of these (\"make me a quiz\", \"turn this into a PDF\"; set requested=true), or "
            "when it would clearly help (revising for a test, a long topic worth a summary). Call it at most once "
            "per answer, then keep answering normally."),
        "parameters": {
            "type": "object",
            "properties": {
                "type": {"type": "string", "enum": list(STUDIO_TYPES)},
                "title": {"type": "string", "description": "Short card title, e.g. \"Quiz on eigenvalues\""},
                "focus": {"type": "string", "description": "What it should cover, in one or two sentences"},
                "template": {"type": "string", "enum": ["briefing", "study_guide", "faq", "timeline", "blog", "custom"],
                             "description": "report only"},
                "reason": {"type": "string", "description": "One line shown to the user: why this helps"},
                "requested": {"type": "boolean", "description": "true when the user explicitly asked for it"},
            },
            "required": ["type", "focus", "requested"],
        },
    },
}

TASKS_TOOL = {
    "type": "function",
    "function": {
        "name": "suggest_tasks",
        "description": (
            "Offer to add to-dos to the user's planner, or set a reminder, when the conversation mentions work they "
            "have to do: a deadline, an assignment, an exam, something to revise or to finish (\"I have to hand "
            "this in on Friday\", \"remind me to review chapter 3\"). The user sees a card and chooses what to add; "
            "nothing is saved until they do. Skip anything already in their planner (listed in the system prompt). "
            "Call it at most once per answer."),
        "parameters": {
            "type": "object",
            "properties": {
                "reason": {"type": "string", "description": "One line shown on the card"},
                "items": {
                    "type": "array",
                    "items": {
                        "type": "object",
                        "properties": {
                            "title": {"type": "string", "description": "Short imperative title"},
                            "kind": {"type": "string", "enum": list(planner.KINDS)},
                            "date": {"type": "string", "description": "YYYY-MM-DD local, or null"},
                            "time": {"type": "string", "description": "HH:MM 24h local, or null"},
                            "remind_date": {"type": "string", "description": "YYYY-MM-DD local: when to remind"},
                            "remind_time": {"type": "string", "description": "HH:MM local reminder time"},
                            "notes": {"type": "string"},
                            "priority": {"type": "integer", "minimum": 0, "maximum": 3},
                            "effort_minutes": {"type": "integer"},
                        },
                        "required": ["title"],
                    },
                },
            },
            "required": ["items"],
        },
    },
}

SAVE_TOOL = {"type": "function", "function": {
    "name": "suggest_save",
    "description": "Only when explicitly asked to save a note or add source material, propose the complete text "
                   "or a URL provided by the user. The student reviews and approves it before saving.",
    "parameters": {"type": "object", "properties": {
        "type": {"type": "string", "enum": ["note", "text", "link"]},
        "title": {"type": "string"}, "content": {"type": "string"}},
        "required": ["type", "title", "content"]}}}

NAMES = {"suggest_studio", "suggest_tasks", "suggest_save"}


def save_action(args: dict) -> dict | None:
    kind, content = args.get("type"), args.get("content")
    if kind not in ("note", "text", "link") or not isinstance(content, str) or not content.strip():
        return None
    if kind == "link" and not content.strip().startswith(("https://", "http://")):
        return None
    return {"id": str(uuid.uuid4()), "kind": "save", "type": kind, "status": "proposed",
            "title": _text(args.get("title"), 150) or "From chat", "focus": content.strip()[:50000]}


# ---- settings -----------------------------------------------------------------------------------------------

def clean_settings(raw: Any) -> dict[str, str]:
    raw = raw if isinstance(raw, dict) else {}
    studio = raw.get("studio") if raw.get("studio") in STUDIO_MODES else DEFAULTS["studio"]
    plan = raw.get("planner") if raw.get("planner") in ("on", "off") else DEFAULTS["planner"]
    return {"studio": studio, "planner": plan}


async def get_settings() -> dict[str, str]:
    return clean_settings(await memory.get_setting("chat_tools", DEFAULTS))


async def set_settings(value: dict) -> dict[str, str]:
    clean = clean_settings({**await get_settings(), **(value or {})})
    await memory.set_setting("chat_tools", clean)
    return clean


def tools_for(settings: dict[str, str], has_sources: bool) -> list[dict]:
    out = []
    if settings.get("studio") == "auto" and has_sources:
        out.append(STUDIO_TOOL)
    if settings.get("planner") == "on":
        out.append(TASKS_TOOL)
    return out


# ---- context ------------------------------------------------------------------------------------------------

async def planner_context(now: str | None, notebook_id: str) -> str:
    """For the system prompt: the date, and the user's open planner items in the next few weeks, so the model can
    remind them of what's due and doesn't offer duplicates."""
    local_now, off = planner.offset_of(now)
    utc_now = datetime.now(timezone.utc).replace(tzinfo=None)
    rows = await db.fetch_all(
        f"SELECT {planner.ITEM_COLS} FROM planner_items WHERE deleted = 0 AND status = 'open' AND parent_id IS NULL "
        "AND (due_at IS NULL OR due_at BETWEEN :a AND :b) "
        "ORDER BY due_at NULLS LAST, priority DESC FETCH FIRST 15 ROWS ONLY",
        {"a": utc_now - timedelta(days=2), "b": utc_now + timedelta(days=28)})
    sign = "+" if off >= 0 else "-"
    lines = [f"Now: {local_now:%A %Y-%m-%d %H:%M} (UTC{sign}{abs(off) // 60:02d}:{abs(off) % 60:02d})."]
    if rows:
        lines.append("The user's open planner items (mention one only when it is relevant, e.g. it's due soon and "
                     "related to the question):")
        for r in rows:
            due = r.get("due_at")
            when = "no date"
            if due is not None:
                local = due + timedelta(minutes=off)
                when = f"{local:%a %Y-%m-%d}" if r.get("all_day") else f"{local:%a %Y-%m-%d %H:%M}"
            here = " (this course)" if r.get("notebook_id") == notebook_id else ""
            lines.append(f"- {r['title']} [{r['kind']}, {when}]{here}")
    else:
        lines.append("The user's planner has no open items in the next four weeks.")
    return "\n".join(lines)


TOOLS_PROMPT = """Chat tools: you can call {names}. Use them only when they clearly help; a normal question gets a normal answer and no tool call. When you call one, the app shows a card for it, so in your text just mention it in one short sentence ("Tap Create on the card to make the quiz in Studio" or "I've suggested adding the deadline to your planner") and don't repeat its contents."""


def tools_prompt(tools: list[dict]) -> str:
    if not tools:
        return ""
    return TOOLS_PROMPT.format(names=" and ".join(t["function"]["name"] for t in tools))


# ---- handling a call ----------------------------------------------------------------------------------------

def _args(raw: str | None) -> dict:
    try:
        a = json.loads(raw or "{}")
    except json.JSONDecodeError:
        return {}
    return a if isinstance(a, dict) else {}


def _text(v: Any, limit: int) -> str:
    return " ".join(str(v or "").split())[:limit]


def studio_action(args: dict, settings: dict[str, str]) -> dict | None:
    kind = args.get("type")
    if kind not in STUDIO_TYPES or settings.get("studio") != "auto":
        return None
    from .studio import TYPE_LABEL

    focus = _text(args.get("focus"), 2000)
    options: dict[str, Any] = {}
    if kind == "report":
        options["template"] = args.get("template") if args.get("template") in (
            "briefing", "study_guide", "faq", "timeline", "blog", "custom") else "custom"
    return {
        "id": str(uuid.uuid4()), "kind": "studio", "type": kind,
        "title": _text(args.get("title"), 120) or TYPE_LABEL.get(kind, kind),
        "focus": focus, "options": options, "reason": _text(args.get("reason"), 300),
        "requested": bool(args.get("requested")), "status": "proposed",
    }


def tasks_action(args: dict, now: str | None, courses: dict[str, str], notebook_id: str) -> dict | None:
    _, off = planner.offset_of(now)
    items = []
    for raw in (args.get("items") or [])[:MAX_TASKS]:
        item = planner.normalize_proposal(raw, off, courses)
        if not item:
            continue
        item["notebook_id"] = item["notebook_id"] or notebook_id
        remind_day = raw.get("remind_date") or (raw.get("date") if raw.get("remind_time") else None)
        remind, _ = planner.local_to_api(remind_day, raw.get("remind_time") or "09:00", off)
        item["remind_at"] = remind
        item["origin"] = "chat"
        items.append(item)
    if not items:
        return None
    return {"id": str(uuid.uuid4()), "kind": "tasks", "items": items, "reason": _text(args.get("reason"), 300),
            "status": "proposed"}


def tool_result(action: dict | None, name: str) -> str:
    if action is None:
        return f"{name} isn't available for that request; answer without it."
    if action["kind"] == "save":
        return "Offered for review. It will be saved only if the student confirms."
    if action["kind"] == "studio":
        return ("Shown to the user as a card with Create / Not now; it is made only if they tap Create. Mention it "
                "in one sentence at most and don't say it has been made.")
    return (f"Shown to the user as a card with {len(action['items'])} item(s) they can add to their planner. "
            "Don't list them again; mention it in one sentence.")
