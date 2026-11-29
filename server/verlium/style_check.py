"""Flags the habits that make an answer hard to learn from (docs/CHAT_STYLE_PLAN.md §E).

Used by tests on reference answers and the prompt's own examples; cheap enough to run on real answers later.
"""
from __future__ import annotations

import re

FENCE = re.compile(r"```.*?```", re.S)
BULLET = re.compile(r"^\s*(?:[-*+]|\d+[.)])\s+(.*)$")
IMPLIES = re.compile(r"\\(?:Rightarrow|implies|Longrightarrow)|⟹|⇒")


def lint_answer(text: str) -> list[str]:
    """Problems found, as short sentences; an empty list means the answer follows the style."""
    body = FENCE.sub("", text)
    problems: list[str] = []
    for line in body.splitlines():
        m = BULLET.match(line)
        if m and ("$$" in m.group(1) or re.search(r"\$[^$]*[=<>][^$]*\$", m.group(1))):
            problems.append(f"Maths inside a bullet: {line.strip()[:80]}")
        if len(IMPLIES.findall(line)) >= 2:
            problems.append(f"Several steps chained on one line: {line.strip()[:80]}")
    has_maths = "$$" in body or "\\[" in body
    if has_maths and "\\boxed" not in body:
        problems.append("Worked maths without a \\boxed{} result.")
    for block in re.findall(r"\$\$(.*?)\$\$", body, re.S):
        if block.count("=") >= 4 and "aligned" not in block and "\\\\" not in block:
            problems.append(f"Several steps in one display line: {block.strip()[:80]}")
    return problems
