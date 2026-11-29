"""Answer-quality evals: ask the chat model the fixed cases with a given system prompt, score the answers and
compare them with saved ChatGPT answers (docs/RESPONSE_QUALITY_PLAN.md, step 2).

    VERLIUM_EVAL_KEY=sk_... .venv/bin/python scripts/eval_answers.py --variant current --runs 2
    VERLIUM_EVAL_KEY=sk_... .venv/bin/python scripts/eval_answers.py --variant prompt_before_teaching --judge

Cases are in evals/cases.json (generic) and evals/refs/cases.json (from the user's own chats). The ChatGPT
reference chats and photos live in evals/refs/ too, git-ignored because they are the user's own; rebuild them from
share links with scripts/decode_chatgpt_share.py. Answers and scores go to
evals/out/<run>/ (git-ignored); a short summary table is printed and saved next to them.

The prompt comes from the server's own code (`rag.build_messages`), so what is measured is what ships. Calls go
straight to an OpenAI-compatible endpoint with the same defaults as routers/chat.py (effort high), without tools.
"""
from __future__ import annotations

import argparse
import asyncio
import base64
import io
import json
import os
import random
import re
import statistics
import sys
import time
from collections import Counter
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from verlium import rag  # noqa: E402

EVALS = ROOT / "evals"
BASE = os.environ.get("VERLIUM_EVAL_BASE", "https://gen.pollinations.ai/v1")
MODEL = os.environ.get("VERLIUM_EVAL_MODEL", "openai/gpt-6.2-sol")
# A judge from another model family: a model tends to prefer answers in its own style.
JUDGE = os.environ.get("VERLIUM_EVAL_JUDGE", "anthropic/claude-sonnet-5.5")


# ---- reference chats ---------------------------------------------------------------------------------------

def ref_turns(chat: str) -> list[dict]:
    """[{role, content}] from a decoded share (scripts/decode_chatgpt_share.py): user turns and the assistant's
    visible text, consecutive assistant parts joined."""
    text = (EVALS / "refs" / f"{chat}.md").read_text(encoding="utf-8")
    turns: list[dict] = []
    for block in re.split(r"\n===== ", text)[1:]:
        head, _, body = block.partition(" =====\n")
        role, kind = head.split(" ")[0], head.split("[")[1].split("]")[0]
        if role == "user":
            images = len(re.findall(r"\[image_asset_pointer:", body))
            body = re.sub(r"\[image_asset_pointer:[^\]]*\]\n?", "", body).strip()
            if images:
                body = f"[Attached: photo]\n{body}"
            turns.append({"role": "user", "content": body})
        elif role == "assistant" and kind == "text":
            if turns and turns[-1]["role"] == "assistant":
                turns[-1]["content"] += "\n\n" + body.strip()
            else:
                turns.append({"role": "assistant", "content": body.strip()})
    return turns


# ---- making answers comparable -----------------------------------------------------------------------------

VERLIUM_VISUAL = re.compile(r"```(widget|matrix|compare|flow|chart|card)[^\n]*\n(.*?)(?:```|\Z)", re.S)
CHATGPT_VISUAL = re.compile(r"^<(grid|card|box)\b.*?^</\1>", re.S | re.M)


def _chatgpt_visual(block: str) -> str:
    """A ChatGPT card/grid as the text a reader sees in it: headings, captions, maths and labels, no drawing code."""
    b = re.sub(r"<svg\b.*?</svg>", " [diagram] ", block, flags=re.S)
    b = re.sub(r'<math block value="(.*?)"\s*/>', lambda m: "$$" + m.group(1).replace("\\\\", "\\") + "$$", b, flags=re.S)
    b = re.sub(r"\{#each.*?\{/each\}", " ", b, flags=re.S)
    b = re.sub(r"<[^>]+>", " ", b)
    lines = [ln.strip() for ln in b.splitlines() if ln.strip() and not ln.strip().startswith("{")]
    return "[visual: " + " / ".join(lines)[:1200] + "]"


def _verlium_visual(kind: str, body: str) -> str:
    """A Verlium visual block as the text a reader sees: title, captions, cells or steps, widget labels."""
    if kind == "card":
        return "[visual (card): " + re.sub(r"\s*\n\s*", " / ", body.strip())[:1200] + "]"
    if kind == "widget":
        title = re.search(r"<h3>(.*?)</h3>", body, re.S)
        labels = re.findall(r"label:\s*['\"]([^'\"]+)", body) + re.findall(r"V\.note\([^,]*,\s*['\"`]([^'\"`]+)", body)
        return f"[interactive widget: {title.group(1) if title else ''}" + (f" — {'; '.join(labels[:8])}" if labels else "") + "]"
    try:
        d = json.loads(body)
    except json.JSONDecodeError:
        return f"[visual ({kind})]"
    bits = [str(d.get(k)) for k in ("title", "label") if d.get(k)]
    if kind == "matrix" and d.get("rows"):
        bits.append("$$\\begin{bmatrix}" + " \\\\ ".join(" & ".join(map(str, r)) for r in d["rows"]) + "\\end{bmatrix}$$")
    for it in d.get("items") or d.get("steps") or []:
        bits.append(" ".join(str(it.get(k)) for k in ("title", "text", "tex", "caption") if it.get(k)))
    for k in ("caption",):
        if d.get(k):
            bits.append(str(d[k]))
    return f"[visual ({kind}): " + " / ".join(bits)[:1200] + "]"


def normalise(text: str) -> str:
    """Visuals become the text a reader sees in them, so judges compare the teaching, not the markup."""
    text = VERLIUM_VISUAL.sub(lambda m: _verlium_visual(m.group(1), m.group(2)), text)
    text = CHATGPT_VISUAL.sub(lambda m: _chatgpt_visual(m.group(0)), text)
    return re.sub(r"\n{3,}", "\n\n", text).strip()


# ---- deterministic metrics ---------------------------------------------------------------------------------

EXPLAIN_MARKERS = re.compile(
    r"\b(because|so that|this means|which means|that is why|that's why|the reason|in other words|notice|"
    r"remember|why|since|this is called|you already know|think of|the idea is|the key)\b", re.I)
MATH_RE = re.compile(r"\$\$.*?\$\$|\\\[.*?\\\]|\$[^$\n]+\$|\\\(.*?\\\)", re.S)
DISPLAY_RE = re.compile(r"\$\$.*?\$\$|\\\[.*?\\\]", re.S)


def metrics(answer: str) -> dict:
    norm = normalise(answer)
    visuals = len(re.findall(r"\[(?:visual|interactive widget)\b", norm))
    display = len(DISPLAY_RE.findall(norm))
    prose = MATH_RE.sub(" ", re.sub(r"\[(?:visual|interactive widget)\b[^\]]*\]", " ", norm))
    prose = re.sub(r"```.*?```", " ", prose, flags=re.S)
    words = len(re.findall(r"[A-Za-z][A-Za-z'’-]*", prose))
    sentences = max(1, len(re.findall(r"[.!?](\s|$)", prose)))
    return {
        "prose_words": words,
        "display_eqs": display,
        "words_per_eq": round(words / display, 1) if display else None,
        "explain_per_100w": round(100 * len(EXPLAIN_MARKERS.findall(prose)) / max(words, 1), 2),
        "words_per_sentence": round(words / sentences, 1),
        "visuals": visuals,
        "headings": len(re.findall(r"^#{1,4} ", norm, re.M)),
        "questions": len(set(re.findall(r"^#{1,4} (?:.*?(?:Question|Exercise|Problem) )?(\d+)\b", norm, re.M))),
    }


def correctness(answer: str, expected: dict[str, list[str]]) -> dict:
    """For each question: do the expected values of x all appear (as a multiset) near the end of its section?
    A section runs from its "Question N" heading to the next heading of the same or a higher level."""
    heads = list(re.finditer(r"^(#{1,4}) (.*)$", answer, re.M))
    by_q: dict[str, str] = {}
    for i, h in enumerate(heads):
        m = re.match(r"(?:.*?(?:Question|Exercise|Problem) )?(\d+)\b", h.group(2))
        if not m:
            continue
        level = len(h.group(1))
        end = next((n.start() for n in heads[i + 1:] if len(n.group(1)) <= level), len(answer))
        by_q[m.group(1)] = by_q.get(m.group(1), "") + answer[h.end():end]
    ok = {}
    for q, xs in expected.items():
        sec = by_q.get(q, "")
        marks = [m.start() for m in re.finditer(r"Final answer|\*\*Answer", sec)]
        tail = (sec[marks[-1]:marks[-1] + 700] if marks else sec[-900:]).replace("−", "-").replace("\\frac{1}{2}", "0.5")
        found = Counter(n.lstrip("+") for n in re.findall(r"(?<![\w.])[-+]?\d+(?:\.\d+)?", tail))
        ok[q] = bool(tail) and all(found[k] >= v for k, v in Counter(xs).items())
    return {"correct": sum(ok.values()), "of": len(ok), "missing_or_wrong": [q for q, v in ok.items() if not v]}


# ---- model calls -------------------------------------------------------------------------------------------

async def chat(client: httpx.AsyncClient, messages: list[dict], model: str = "", **params) -> dict:
    # A fresh seed per call: the gateway caches identical requests, which would make repeat runs copies.
    body = {"model": model or MODEL, "messages": messages, "stream": True, "stream_options": {"include_usage": True},
            "seed": random.randint(1, 2**31 - 1), **{k: v for k, v in params.items() if v is not None}}
    t0, parts, usage, finish = time.time(), [], {}, None
    for attempt in range(4):
        try:
            async with client.stream("POST", f"{BASE}/chat/completions", json=body) as r:
                if r.status_code >= 400:
                    err = (await r.aread())[:300]
                    if r.status_code in (429, 500, 502, 503, 504) and attempt < 3:
                        await asyncio.sleep(10 * (attempt + 1))
                        continue
                    raise RuntimeError(f"HTTP {r.status_code}: {err!r}")
                async for line in r.aiter_lines():
                    if not line.startswith("data:"):
                        continue
                    p = line[5:].strip()
                    if p == "[DONE]":
                        break
                    e = json.loads(p)
                    usage = e.get("usage") or usage
                    for ch in e.get("choices") or []:
                        if (ch.get("delta") or {}).get("content"):
                            parts.append(ch["delta"]["content"])
                        finish = ch.get("finish_reason") or finish
            break
        except (httpx.TransportError, json.JSONDecodeError):
            if attempt == 3:
                raise
            parts = []
            await asyncio.sleep(10 * (attempt + 1))
    return {"text": "".join(parts), "seconds": round(time.time() - t0), "finish": finish,
            "output_tokens": usage.get("completion_tokens"),
            "reasoning_tokens": (usage.get("completion_tokens_details") or {}).get("reasoning_tokens"),
            "prompt_tokens": usage.get("prompt_tokens")}


def system_for(variant: str) -> str:
    if variant == "current":
        return rag.system_prompt({})
    return (EVALS / f"{variant}.txt").read_text(encoding="utf-8")


def image_uri(name: str) -> str:
    """The same preparation as attachments.py: long side 2048 px, JPEG quality 92."""
    from PIL import Image
    img = Image.open(EVALS / "refs" / "images" / name).convert("RGB")
    img.thumbnail((2048, 2048))
    buf = io.BytesIO()
    img.save(buf, "JPEG", quality=92)
    return "data:image/jpeg;base64," + base64.b64encode(buf.getvalue()).decode()


def build(case: dict, variant: str) -> list[dict]:
    history = []
    if case.get("history"):
        # routers/chat.py sends the last 12 messages of a chat
        history = ref_turns(case["history"]["chat"])[: case["history"]["turns"]][-12:]
    elif case.get("history_inline"):
        history = case["history_inline"]
    images = case.get("images") or []
    attachment = case.get("attachment", "")
    if images:  # the header attachments.build_input writes for a model that can see
        attachment = ("The user attached these (in order). They show what the user is asking about; work from them "
                      "directly and don't cite them:\n" + "\n".join(f"- Image “{n}”" for n in images))
    question = case["question"] or "(The user sent this photo without a message.)"  # as routers/chat.py
    msgs = rag.build_messages(None, None, history, question, [], images=[image_uri(n) for n in images],
                              attachment_text=attachment)
    msgs[0]["content"] = system_for(variant)
    return msgs


JUDGE_PROMPT = """You are an experienced teacher judging two answers a study app gave a student. Each visual was
replaced by a [visual …] label with the text a reader sees in it. A card (a titled box of text and maths, such as
"Given" or "Final answer") is read like the text around it. A diagram or interactive widget counts only as support:
the teaching around it must stand without it.

The student's request (with earlier chat, if any):
<<<
{request}
>>>

Answer A:
<<<
{a}
>>>

Answer B:
<<<
{b}
>>>
{expect}
For each answer decide yes/no:
- complete: does everything the student asked (every question, every part)
- explains_why: says why each step or idea is done, not only what is done
- defines_terms: defines symbols and new terms when they first appear
- builds_on_prior: starts from what the student already knows and links the new idea to it
- stands_alone: the text teaches fully even without the visuals
- right_length: the length fits the request (a quick follow-up stays focused; a big task gets full detail)

Then: which answer would teach THIS student better, so that they could do similar work on their own? Picture a
student who is meeting the idea for the first time or is confused: do they get every step, the reason for it, and
the calculation shown, or are they left to fill gaps? Length alone is not better (padding, repetition and
off-topic material count against an answer), but a compressed answer that skips explanation is worse than a
longer one that teaches.

Reply with JSON only:
{{"A": {{"complete": true, "explains_why": true, "defines_terms": true, "builds_on_prior": true, "stands_alone": true,
"right_length": true}}, "B": {{...same keys...}}, "better": "A" | "B" | "tie", "why": "one sentence"}}"""


def _judge_msg(prompt: str, images: list[str]) -> list[dict]:
    if not images:
        return [{"role": "user", "content": prompt}]
    return [{"role": "user", "content": [{"type": "text", "text": prompt + "\n\nThe student's photo(s) are attached."},
                                         *({"type": "image_url", "image_url": {"url": u}} for u in images)]}]


def _expect(note: str) -> str:
    return f"\nWhat a good answer does here (from the teacher who set this case): {note}\n" if note else ""


async def judge(client: httpx.AsyncClient, request: str, ours: str, ref: str, images: list[str],
                expect: str = "") -> dict:
    """Pairwise in both orders; a win counts only when both orders agree."""
    out = {}
    for order in ("ours_first", "ref_first"):
        a, b = (ours, ref) if order == "ours_first" else (ref, ours)
        r = await chat(client, _judge_msg(JUDGE_PROMPT.format(
            request=request[-6000:], a=normalise(a)[:60000], b=normalise(b)[:60000], expect=_expect(expect)), images),
            model=JUDGE)
        m = re.search(r"\{.*\}", r["text"], re.S)
        try:
            v = json.loads(m.group(0)) if m else {}
        except json.JSONDecodeError:
            v = {}
        winner = {"A": "ours" if order == "ours_first" else "ref",
                  "B": "ref" if order == "ours_first" else "ours"}.get(v.get("better"), "tie")
        out[order] = {"winner": winner, "why": v.get("why"),
                      "ours": v.get("A" if order == "ours_first" else "B"),
                      "ref": v.get("B" if order == "ours_first" else "A")}
    w = {o["winner"] for o in out.values()}
    out["verdict"] = w.pop() if len(w) == 1 else "split"
    return out


async def judge_alone(client: httpx.AsyncClient, request: str, ours: str, images: list[str], expect: str = "") -> dict:
    """Rubric only (cases without a ChatGPT answer): judge against an empty B and keep A's marks."""
    r = await chat(client, _judge_msg(JUDGE_PROMPT.format(
        request=request[-6000:], a=normalise(ours)[:60000], b="(no second answer)", expect=_expect(expect)), images),
        model=JUDGE)
    m = re.search(r"\{.*\}", r["text"], re.S)
    try:
        return {"ours": json.loads(m.group(0)).get("A") if m else None}
    except json.JSONDecodeError:
        return {"ours": None}


# ---- main --------------------------------------------------------------------------------------------------

async def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--variant", default="current", help="'current' (rag.py) or a prompt file in evals/, e.g. prompt_before_teaching")
    ap.add_argument("--runs", type=int, default=1)
    ap.add_argument("--cases", default="", help="comma-separated case ids (default: all)")
    ap.add_argument("--judge", action="store_true")
    ap.add_argument("--effort", default="high")
    ap.add_argument("--name", default="")
    ap.add_argument("--parallel", type=int, default=4)
    ap.add_argument("--rejudge", default="", help="judge the saved answers of this run again (no new answers)")
    args = ap.parse_args()

    key = os.environ.get("VERLIUM_EVAL_KEY")
    if not key:
        sys.exit("Set VERLIUM_EVAL_KEY to the provider API key.")
    # evals/cases.json: generic cases (committed). evals/refs/cases.json: cases built from the user's own chats
    # (git-ignored with the chats themselves); they run first when present.
    local = EVALS / "refs" / "cases.json"
    cases = (json.loads(local.read_text(encoding="utf-8")) if local.exists() else []) + \
        json.loads((EVALS / "cases.json").read_text(encoding="utf-8"))
    if args.cases:
        want = set(args.cases.split(","))
        cases = [c for c in cases if c["id"] in want]
    cases = [c for c in cases if not c.get("needs_image") or c.get("attachment")]
    run = args.name or time.strftime("%Y%m%d-%H%M") + f"-{args.variant}"
    if args.rejudge:
        args.judge = True
    out = EVALS / "out" / run
    out.mkdir(parents=True, exist_ok=True)
    (out / "system_prompt.txt").write_text(system_for(args.variant), encoding="utf-8")

    sem = asyncio.Semaphore(args.parallel)
    results: list[dict] = []
    async with httpx.AsyncClient(timeout=httpx.Timeout(900, connect=30),
                                 headers={"Authorization": f"Bearer {key}"}) as client:

        old = {}
        if args.rejudge:
            prev = json.loads((EVALS / "out" / args.rejudge / "results.json").read_text(encoding="utf-8"))["results"]
            old = {(r["case"], r["run"]): r for r in prev}

        async def one(case: dict, i: int) -> None:
            async with sem:
                msgs = build(case, args.variant)
                if args.rejudge:
                    if (case["id"], i) not in old:
                        return
                    text = (EVALS / "out" / args.rejudge / f"{case['id']}-{i}.md").read_text(encoding="utf-8")
                    r = {**{k: old[(case["id"], i)].get(k) for k in ("seconds", "finish", "output_tokens",
                                                                    "reasoning_tokens", "prompt_tokens")}, "text": text}
                else:
                    r = await chat(client, msgs, reasoning_effort=args.effort, verbosity="high")
                (out / f"{case['id']}-{i}.md").write_text(r["text"], encoding="utf-8")
                row = {"case": case["id"], "run": i, **{k: r[k] for k in ("seconds", "finish", "output_tokens",
                                                                          "reasoning_tokens", "prompt_tokens")},
                       **metrics(r["text"])}
                if case.get("expected"):
                    row.update(correctness(r["text"], case["expected"]))
                if args.judge:
                    def text_of(c):
                        return c if isinstance(c, str) else " ".join(p.get("text", "") for p in c if p.get("type") == "text")
                    request = "\n\n".join(f"{m['role'].upper()}: {text_of(m['content'])}" for m in msgs[1:])
                    imgs = [image_uri(n) for n in case.get("images") or []]
                    if case.get("ref"):
                        ref = ref_turns(case["ref"]["chat"])[case["ref"]["turn"]]["content"]
                        row["judge"] = await judge(client, request, r["text"], ref, imgs, case.get("expect", ""))
                    else:
                        row["judge"] = await judge_alone(client, request, r["text"], imgs, case.get("expect", ""))
                results.append(row)
                print(f"  {case['id']}#{i}: {row['prose_words']} words, {row['seconds']} s, finish={row['finish']}"
                      + (f", judge={row['judge'].get('verdict', '-')}" if args.judge else ""), flush=True)

        await asyncio.gather(*(one(c, i) for c in cases for i in range(args.runs)))

    refs = {}
    for c in cases:
        if c.get("ref"):
            refs[c["id"]] = metrics(ref_turns(c["ref"]["chat"])[c["ref"]["turn"]]["content"])
    (out / "results.json").write_text(json.dumps({"results": results, "chatgpt": refs}, indent=1), encoding="utf-8")
    summary = summarise(results, refs, cases, args)
    (out / "summary.md").write_text(summary, encoding="utf-8")
    print("\n" + summary)
    print(f"\nSaved to {out}")


def summarise(results: list[dict], refs: dict, cases: list[dict], args) -> str:
    lines = [f"Variant `{args.variant}` · {MODEL} · effort {args.effort} · {args.runs} run(s) per case · judge {JUDGE}\n",
             "| Case | Words (ChatGPT) | Words/eq (ChatGPT) | Explain/100w (ChatGPT) | Visuals (ChatGPT) | Correct | "
             "Rubric yes | vs ChatGPT |",
             "| --- | --- | --- | --- | --- | --- | --- | --- |"]
    keys = ("complete", "explains_why", "defines_terms", "builds_on_prior", "stands_alone", "right_length")
    for c in cases:
        rows = [r for r in results if r["case"] == c["id"]]
        if not rows:
            continue
        ref = refs.get(c["id"], {})

        def avg(k):
            vals = [r[k] for r in rows if r.get(k) is not None]
            return round(statistics.mean(vals), 1) if vals else None

        corr = ", ".join(f"{r['correct']}/{r['of']}" for r in rows if "correct" in r) or "–"
        marks, verdicts = [], []
        for r in rows:
            j = r.get("judge") or {}
            for o in ("ours_first", "ref_first"):
                if (j.get(o) or {}).get("ours"):
                    marks += [bool(j[o]["ours"].get(k)) for k in keys]
            if (j.get("ours") or None):
                marks += [bool(j["ours"].get(k)) for k in keys]
            if j.get("verdict"):
                verdicts.append(j["verdict"])
        rubric = f"{sum(marks)}/{len(marks)}" if marks else "–"
        vs = " ".join(verdicts) or "–"
        lines.append(f"| {c['id']} | {avg('prose_words')} ({ref.get('prose_words', '–')}) | {avg('words_per_eq')} "
                     f"({ref.get('words_per_eq', '–')}) | {avg('explain_per_100w')} ({ref.get('explain_per_100w', '–')}) "
                     f"| {avg('visuals')} ({ref.get('visuals', '–')}) | {corr} | {rubric} | {vs} |")
    cut = [f"{r['case']}#{r['run']}" for r in results if r.get("finish") not in ("stop", None)]
    if cut:
        lines.append(f"\nNot finished normally: {', '.join(cut)}")
    return "\n".join(lines)


if __name__ == "__main__":
    asyncio.run(main())
