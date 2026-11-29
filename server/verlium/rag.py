"""Grounded chat: retrieval (full-context or hybrid vector + Oracle Text), prompt, citations."""
from __future__ import annotations

import array
import re
from dataclasses import dataclass
from typing import Any

from . import db
from .providers import RoleConfig, get_role

CHARS_PER_TOKEN = 3.5
STOP = set("the and for are but not you all any can had her was one our out has have this that with from they "
           "what when where which who why how does did into about would could should their there them then than".split())


@dataclass
class Chunk:
    id: str
    source_id: str
    source_title: str
    text: str
    char_start: int
    char_end: int
    page: int | None
    seq: int


def _bind_list(prefix: str, values: list[str]) -> tuple[str, dict]:
    names = {f"{prefix}{i}": v for i, v in enumerate(values)}
    return ",".join(f":{k}" for k in names) or "NULL", names


CHUNK_COLS = ("c.id, c.source_id, s.title source_title, c.text, c.char_start, c.char_end, c.page, c.seq "
              "FROM chunks c JOIN sources s ON s.id = c.source_id")


def _chunk(r: dict) -> Chunk:
    return Chunk(r["id"], r["source_id"], r["source_title"] or "Source", r["text"], r["char_start"], r["char_end"],
                 r["page"], r["seq"])


def text_query(q: str) -> str | None:
    words = [w.lower() for w in re.findall(r"[A-Za-z0-9]{3,}", q) if w.lower() not in STOP][:20]
    return " ACCUM ".join("{" + w + "}" for w in dict.fromkeys(words)) or None


async def retrieve(notebook_id: str, query: str, source_ids: list[str], budget_chars: int) -> list[Chunk]:
    if not source_ids:
        return []
    in_sql, binds = _bind_list("s", source_ids)
    base = {"nb": notebook_id, **binds}
    total = await db.fetch_one(
        f"SELECT NVL(SUM(char_count), 0) n FROM sources WHERE id IN ({in_sql}) AND status='ready'", binds)

    if total and total["n"] <= budget_chars:  # everything fits: give the model the whole sources
        rows = await db.fetch_all(f"SELECT {CHUNK_COLS} WHERE c.source_id IN ({in_sql}) "
                                  "ORDER BY s.created_at, c.seq", binds)
        return _dedupe_overlap([_chunk(r) for r in rows])

    ranked: dict[str, float] = {}
    rows_by_id: dict[str, dict] = {}
    k = 60

    emb = await get_role("embeddings")
    if emb:
        qv = (await emb.client().embed(emb.model_id, [query], emb.params.get("dimensions")))[0]
        rows = await db.fetch_all(
            f"SELECT {CHUNK_COLS} WHERE c.notebook_id = :nb AND c.source_id IN ({in_sql}) AND c.embed_model = :em "
            "ORDER BY VECTOR_DISTANCE(c.embedding, :qv, COSINE) FETCH FIRST 40 ROWS ONLY",
            {**base, "em": emb.model_id, "qv": array.array("f", qv)})
        for rank, r in enumerate(rows):
            ranked[r["id"]] = ranked.get(r["id"], 0) + 1 / (k + rank)
            rows_by_id[r["id"]] = r

    tq = text_query(query)
    if tq:
        rows = await db.fetch_all(
            f"SELECT {CHUNK_COLS} WHERE c.notebook_id = :nb AND c.source_id IN ({in_sql}) "
            "AND CONTAINS(c.text, :tq, 1) > 0 ORDER BY SCORE(1) DESC FETCH FIRST 40 ROWS ONLY", {**base, "tq": tq})
        for rank, r in enumerate(rows):
            ranked[r["id"]] = ranked.get(r["id"], 0) + 1 / (k + rank)
            rows_by_id[r["id"]] = r

    if not ranked:  # nothing matched: fall back to the beginning of each source
        rows = await db.fetch_all(f"SELECT {CHUNK_COLS} WHERE c.source_id IN ({in_sql}) AND c.seq < 3 "
                                  "ORDER BY s.created_at, c.seq", binds)
        return [_chunk(r) for r in rows]

    picked, used = [], 0
    for cid in sorted(ranked, key=ranked.get, reverse=True):
        r = rows_by_id[cid]
        if used + len(r["text"]) > budget_chars:
            continue
        picked.append(_chunk(r))
        used += len(r["text"])
    picked.sort(key=lambda c: (c.source_id, c.seq))
    return picked


def _dedupe_overlap(chunks: list[Chunk]) -> list[Chunk]:
    """In full-context mode, trim the overlap between consecutive chunks to save tokens."""
    out: list[Chunk] = []
    for c in chunks:
        if out and out[-1].source_id == c.source_id and c.char_start < out[-1].char_end:
            cut = out[-1].char_end - c.char_start
            c = Chunk(c.id, c.source_id, c.source_title, c.text[cut:], out[-1].char_end, c.char_end, c.page, c.seq)
        out.append(c)
    return out


GOALS = {
    "default": "Best for general purpose research and brainstorming tasks.",
    "learning_guide": ("Act as a learning guide: help the user understand the material step by step, ask a "
                       "follow-up question to check understanding, and encourage critical thinking rather than "
                       "just giving answers."),
}
LENGTHS = {"default": "", "longer": "Give detailed, thorough answers.", "shorter": "Keep answers short and concise."}

# How answers are written: ChatGPT's layout, which the user finds easiest to learn from (docs/CHAT_STYLE_PLAN.md).
STYLE = r"""How to write answers — the reader is a student, so make every answer easy to follow:
- Pace: one idea per line. Short plain sentences, no filler or preamble. A lead-in on its own line ("Multiplying gives", "Substitute into the second equation:", "Therefore,"), then the result on the next line.
- Structure longer answers with `## ` for each question or part and `### Step 1: …` for steps, each followed by a one-line goal ("Solve Ly = b."). Put a line with only `---` between separate questions. Short answers need no headings.
- Bullets only for short text items. Never put equations or working inside bullets. Summaries, comparisons and vocab go in a Markdown table.
- With a visual: heading, one or two sentences on what to do with it, the visual, then the explanation (key result boxed), a small table of values to try, and a bold takeaway line such as **Key concept:**, **Common mistake:** or **Assumptions:**.
- End with either that takeaway or one short concrete offer of what to do next (e.g. "Want me to do Exercise 3 the same way?"). If the request is ambiguous, ask one short question instead of guessing.
- Only add "revision" or "new concept" sections when the user asks for them.
- Languages: for each item put a bold label with the word (e.g. **1. 一本书**), then an italic pinyin/romanisation line, then a plain English line, each on its own line; finish with a summary table."""

MATHS = r"""Maths (the app renders LaTeX):
- Inline maths with $...$; display maths with $$...$$ on its own lines. Every equation that matters is display maths, centred on its own, never inside a sentence or a bullet.
- One step per display block: each change to an equation gets its own $$...$$ with a short text lead-in before it. Don't chain several steps with \Rightarrow on one line.
- A system of equations shown together goes in one block: \begin{aligned} 2x+y &= 9 \\ 3y &= 7 \end{aligned}.
- Put each solved intermediate value, every final answer and any key formula in \boxed{...}.
- Set up first, then algebra: write the matrix or formula form, then "Multiplying gives" the equations.
- Double-check arithmetic before writing; when the check_maths tool is available, use it for anything non-trivial.

Example of the pacing:
### Step 2: Back substitution
Solve Ux = y, starting from the bottom row.

$$2x_3 = 4$$

So

$$\boxed{x_3 = 2}$$

Substitute into the second equation:

$$3x_2 + 2 = 7$$

$$\boxed{x_2 = \tfrac{5}{3}}$$"""

# Rendered by the app: native diagrams and charts, and sandboxed interactive HTML widgets with a built-in kit
# (app/lib/widgets/widget_kit.dart; keep WIDGET_KIT in step with it).
VISUALS = r"""Visuals render inline. Use them when they help understanding (maths, data, processes, "show me", "graph", "visualise", anything a picture or a slider explains better). Place each at the step it explains, with a sentence before it. Never wrap these blocks in other fences.
- Matrix (```matrix, JSON): {"title": "Lower triangular (L)", "rows": [[2,0,0],[3,1,0],[4,5,2]], "highlight": "lower", "color": "green", "label": "L =", "caption": "All entries above the diagonal are zero."}. highlight: lower|upper|strict_lower|strict_upper|diagonal|all, or "colors": a grid of green|blue|red|amber|grey|"" per cell (pivot green, entries to eliminate red). Optional "row_notes": ["", "R_2 - 3R_1", ""] and "legend": [{"color": "green", "label": "multipliers"}]. Cells may be TeX like "\\frac{5}{3}".
- Compare (```compare, JSON): 2–3 cards side by side: {"items": [{"title": "Forward substitution", "sequence": ["y_1","y_2","y_3"], "color": "green", "caption": "Top to bottom"}, {"title": "…", "matrix": {"rows": [[…]], "highlight": "upper"}, "color": "blue"}, {"title": "…", "tex": "Ux = y"}, {"title": "…", "text": "…"}]}.
- Flow (```flow, JSON): {"steps": [{"title": "Original problem", "tex": "Ax = b"}, {"title": "Factor", "tex": "A = LU", "color": "blue"}, {"title": "Answer", "tex": "x", "color": "green"}], "caption": "…"}: boxes joined by arrows, top to bottom.
- Chart (```chart, JSON): {"type": "line|area|scatter|bar|pie", "title": "...", "x_label": "...", "y_label": "...", "series": [{"name": "...", "data": [[x, y], ...]} | {"name": "f(x)=x^2", "fn": "x^2", "domain": [-3, 3]} | {"name": "Sales", "data": [3, 5, 2]}], "labels": [...], "x_range": [a, b], "y_range": [c, d]}. fn supports + - * / ^ sin cos tan sqrt abs ln log exp pi e.
- Interactive widget (```widget): one self-contained HTML fragment (no external files or network). Use it whenever a number changes the picture: sliders for the inputs, the drawing redrawn live, the results and the formula with current values substituted, and motion animated (a projectile's dot travelling along its path). Start with <h3>Title</h3> (it becomes the card header). Build it with the kit below instead of your own UI."""

WIDGET_KIT = r"""Widget kit (global `V`; pass null as parent to append to the widget, in this order: plot, sliders, results, formula):
- V.plot(parent, {x: [x0, x1], y: [y0, y1], xLabel, yLabel, height, xStep, xTicks: v => label}) → P: P.clear() wipes and redraws the axes; P.fn(f, {color, dash, fill, from, to}); P.path([[x, y], …], opts); P.line(x1, y1, x2, y2, {color, dash}); P.arrow(x1, y1, x2, y2, {color, label}); P.dot(x, y, {color, r, label, onDrag: (x, y) => …}); P.rect(x, y, w, h, {color}); P.text(x, y, "s", {color}). Keep the axes fixed while sliders move. Colours: blue (main curve), orange, teal, purple, red, green, amber, muted.
- V.slider(parent, {label, min, max, step, value, unit, ends: ["1 rectangle", "100 rectangles"], onInput}) → {value, set(v)}.
- V.choice(parent, {label, options: ["Left", "Midpoint", "Right"], value, onChange}) → segmented control.
- V.stats(parent, [{id, label, color}]) → {set(id, number, unit, digits)}: result tiles; colour the key one to match its curve.
- V.formula(parent) → {set(html) or set([{caption, html}, …])}: inset panel with the formula and current values substituted, live numbers in <b>. V.caption(parent) → {set(text)}: one line like "Rises 8.3 m · travels 33.1 m · airborne 2.6 s".
- V.legend(parent, [{color, label, shape: "line" | "dot" | ""}]).
- Maths anywhere in the widget (formula panels, captions, notes, labels set from JS) can be TeX in \( … \) or \[ … \]; it renders, and renders again every time you change the text, so write updates as TeX too. In JS strings double every backslash: f.set(`\\(f(${x}) = \\htmlClass{v-num}{${V.fmt(y, 4)}}\\)`). \htmlClass{v-num}{…} highlights a live number inside TeX; outside TeX use <b>. Don't use TeX inside P.text or SVG.
- V.play(P, {duration: () => seconds, onFrame: t => …}) → real-time animation that starts on its own, loops with a short hold at the end and puts Pause/Play on the plot; t runs 0→1; call .restart() when an input changes.
- V.stepper(parent, [{title, text}, …], (i, step, el) => …) → Previous / Reset / Next with "Step i of n" and a progress bar.
- V.quiz(parent, [{q, options: […], answer: index, explain}]) → multiple choice with "k/n answered" and reset.
- V.note(parent, "what to try"), V.fmt(x, digits), V.el(tag, attrs, ...children).
Example:
```widget
<h3>Projectile motion</h3>
<script>
const g = 9.8, P = V.plot(null, {x: [0, 70], y: [0, 30], xLabel: 'Horizontal distance (m)', yLabel: 'Height (m)'});
const v = V.slider(null, {label: 'Initial speed', min: 10, max: 25, value: 18, unit: 'm/s', onInput: () => anim.restart()});
const a = V.slider(null, {label: 'Launch angle', min: 15, max: 75, value: 45, unit: '°', onInput: () => anim.restart()});
const S = V.stats(null, [{id: 'R', label: 'Range', color: 'blue'}, {id: 'H', label: 'Max height'}, {id: 'T', label: 'Flight time'}]);
const F = V.formula(null);
const flight = () => 2 * v.value * Math.sin(a.value * Math.PI / 180) / g;
const anim = V.play(P, {duration: flight, onFrame: draw});
function draw(k) {
  const th = a.value * Math.PI / 180, vx = v.value * Math.cos(th), vy = v.value * Math.sin(th), T = flight();
  const at = t => [vx * t, vy * t - g * t * t / 2];
  P.clear();
  P.fn(x => x * Math.tan(th) - g * x * x / (2 * vx * vx), {from: 0, to: vx * T});
  for (let i = 0; i <= 8; i++) P.dot(...at(T * i / 8), {r: i % 8 ? 2.8 : 4});
  P.line(vx * T / 2, 0, vx * T / 2, vy * vy / (2 * g), {dash: true});
  P.arrow(0, 0, vx / 2, vy / 2, {color: 'red', label: 'v₀'});
  P.dot(...at(k * T), {r: 6, color: 'orange'});
  S.set('R', vx * T, 'm', 1); S.set('H', vy * vy / (2 * g), 'm', 1); S.set('T', T, 's', 2);
  F.set([{caption: 'Range', html: `R = v₀² sin 2θ / g = <b>${V.fmt(v.value, 0)}</b>² · sin <b>${V.fmt(2 * a.value, 0)}°</b> / 9.8 = <b>${V.fmt(vx * T, 1)} m</b>`}]);
}
</script>
```"""



def system_prompt(chat_config: dict[str, Any] | None, personal: str = "") -> str:
    cc = chat_config or {}
    goal = cc.get("goal", "default")
    goal_text = cc.get("custom_prompt", "")[:10000] if goal == "custom" else GOALS.get(goal, "")
    return "\n".join(filter(None, [
        "You are Verlium, a research assistant that answers questions about the user's sources.",
        "Ground every factual statement in the numbered source excerpts provided. Cite them inline with "
        "square-bracket numbers right after the claim, e.g. [3] or [2][5]. Never invent citation numbers.",
        "If the sources do not contain the answer, say so plainly, then you may add general knowledge clearly "
        "labelled as not from the sources.",
        STYLE,
        MATHS,
        f"{VISUALS}\n{WIDGET_KIT}" if cc.get("visuals", True) else "",
        goal_text,
        LENGTHS.get(cc.get("length", "default"), ""),
        personal,
    ]))


def build_messages(cfg: RoleConfig, chat_config: dict | None, history: list[dict], question: str,
                   chunks: list[Chunk], personal: str = "", images: list[str] | None = None,
                   attachment_text: str = "") -> list[dict]:
    excerpts = "\n\n".join(
        f"[{i}] (source: {c.source_title}{f', page {c.page}' if c.page else ''})\n{c.text.strip()}"
        for i, c in enumerate(chunks, start=1))
    msgs = [{"role": "system", "content": system_prompt(chat_config, personal)}]
    msgs += [{"role": h["role"], "content": strip_citations(h["content"] or "")} for h in history]
    text = (f"SOURCE EXCERPTS:\n{excerpts or '(no sources selected)'}\n\n"
            + (f"{attachment_text}\n\n" if attachment_text else "") + f"QUESTION:\n{question}")
    if images:  # OpenAI-style multimodal content
        msgs.append({"role": "user", "content": [{"type": "text", "text": text},
                                                 *({"type": "image_url", "image_url": {"url": u}} for u in images)]})
    else:
        msgs.append({"role": "user", "content": text})
    return msgs


# Fenced blocks (charts, widgets, code), inline code and LaTeX are never touched by citation handling,
# so JSON arrays like [1,2,3] and intervals like $[0,1]$ survive.
PROTECTED_RE = re.compile(r"```.*?(?:```|\Z)|`[^`\n]*`|\$\$.*?\$\$|\\\[.*?\\\]|\\\(.*?\\\)|\$[^$\n]+\$", re.S)


def sub_outside_code(pattern: re.Pattern, repl, text: str) -> str:
    out, pos = [], 0
    for m in PROTECTED_RE.finditer(text):
        out.append(pattern.sub(repl, text[pos:m.start()]))
        out.append(m.group(0))
        pos = m.end()
    out.append(pattern.sub(repl, text[pos:]))
    return "".join(out)


_STRIP_RE = re.compile(r"\s?\[\d+(?:\s*[,–-]\s*\d+)*\]")


def strip_citations(text: str) -> str:
    return sub_outside_code(_STRIP_RE, "", text)


CITE_RE = re.compile(r"\[(\d+(?:\s*,\s*\d+)*)\]")


def finalize_citations(text: str, chunks: list[Chunk]) -> tuple[str, list[dict]]:
    """Renumber citations 1..k in order of first appearance and return the citation table."""
    mapping: dict[int, int] = {}
    cites: list[dict] = []

    def repl(m: re.Match) -> str:
        out = []
        for n in (int(x) for x in re.split(r"\s*,\s*", m.group(1))):
            if not 1 <= n <= len(chunks):
                continue
            if n not in mapping:
                mapping[n] = len(mapping) + 1
                c = chunks[n - 1]
                cites.append({"n": mapping[n], "chunk_id": c.id, "source_id": c.source_id,
                              "source_title": c.source_title, "char_start": c.char_start, "char_end": c.char_end,
                              "page": c.page, "quote": c.text.strip()[:600]})
            out.append(f"[{mapping[n]}]")
        return "".join(out)

    return sub_outside_code(CITE_RE, repl, text), cites


def budgets(cfg: RoleConfig, history_chars: int) -> int:
    ctx_tokens = int(cfg.params.get("context_window") or 32000)
    out_tokens = int(cfg.params.get("max_tokens") or 4096)
    usable = max(ctx_tokens - out_tokens - 1500, 2000)  # 1500 ≈ system prompt + question
    return max(int(usable * CHARS_PER_TOKEN) - history_chars, 4000)
