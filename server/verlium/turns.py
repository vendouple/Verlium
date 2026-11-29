"""Turn summaries (1.3.0): after each answer, a short title for what was asked and a line on what was answered.

The title replaces the raw prompt in the chat header and the prompt rail; the summary shows in the rail's hover
card. Both come from the cheap model (the Vision role, which falls back to the chat model when it isn't set).
"""
from __future__ import annotations

import logging
import re

from .providers import get_role

log = logging.getLogger("verlium.turns")

PROMPT = (
    "A student asked a tutor something and got an answer. Reply with JSON only:\n"
    '{"title": "what the student asked for, 3-8 words, no full stop, e.g. \\"Solve LU questions 1-10\\"", '
    '"summary": "one or two short sentences on what the answer covered and concluded"}\n'
    "Write in the language of the question.\n\nQUESTION:\n{q}\n\nANSWER (may be cut short):\n{a}"
)

# Fenced visuals and widgets are long and say nothing a summary needs.
_FENCE = re.compile(r"```.*?(?:```|\Z)", re.S)


def _clean(s: object, limit: int, title: bool = False) -> str:
    text = " ".join(str(s or "").split())
    if title:
        text = text.strip('"\'').rstrip(".")
    return text[:limit]


async def summarize_turn(question: str, answer: str, attachments: list[str] | None = None) -> dict | None:
    cfg = await get_role("vision")
    if not cfg or not (question.strip() or answer.strip()):
        return None
    q = question.strip() or "(no text)"
    if attachments:
        q += f"\n[Attached: {', '.join(attachments)}]"
    a = _FENCE.sub("[visual]", answer)
    a = a[:2500] + ("\n…\n" + a[-1500:] if len(a) > 4000 else a[2500:4000])
    try:
        data = await cfg.client().chat_json(cfg.model_id, PROMPT.replace("{q}", q[:3000]).replace("{a}", a),
                                            temperature=0.2)
    except Exception as e:  # a missing summary only means the raw prompt is shown
        log.warning("turn summary failed: %s", e)
        return None
    if not isinstance(data, dict) or not data.get("title"):
        return None
    return {"title": _clean(data.get("title"), 80, title=True), "summary": _clean(data.get("summary"), 400)}
