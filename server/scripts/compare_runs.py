"""One before/after table from several eval runs (scripts/eval_answers.py).

    .venv/bin/python scripts/compare_runs.py --before baseline-v2judge,calc-baseline --after teaching-v2,calc3-v2
"""
from __future__ import annotations

import argparse
import json
import statistics
from pathlib import Path

OUT = Path(__file__).resolve().parents[1] / "evals" / "out"
KEYS = ("complete", "explains_why", "defines_terms", "builds_on_prior", "stands_alone", "right_length")


def load(runs: str) -> tuple[dict[str, list[dict]], dict[str, dict]]:
    """Results per case from comma-separated runs; a case in a later run replaces it from earlier ones (a re-run of
    some cases after a fix)."""
    by_case: dict[str, list[dict]] = {}
    refs: dict[str, dict] = {}
    for run in filter(None, runs.split(",")):
        d = json.loads((OUT / run / "results.json").read_text(encoding="utf-8"))
        refs.update(d.get("chatgpt") or {})
        this: dict[str, list[dict]] = {}
        for r in d["results"]:
            this.setdefault(r["case"], []).append(r)
        by_case.update(this)
    return by_case, refs


def avg(rows: list[dict], k: str):
    vals = [r[k] for r in rows if r.get(k) is not None]
    return round(statistics.mean(vals)) if vals else "–"


def verdicts(rows: list[dict]) -> str:
    v = [((r.get("judge") or {}).get("verdict")) for r in rows]
    v = [x for x in v if x]
    if not v:
        return "–"
    return f"{v.count('ours')}–{v.count('ref')}" + (f" ({v.count('split')} split)" if v.count("split") else "")


def rubric(rows: list[dict]) -> str:
    marks = []
    for r in rows:
        j = r.get("judge") or {}
        for src in ((j.get("ours_first") or {}).get("ours"), (j.get("ref_first") or {}).get("ours"), j.get("ours")):
            if src:
                marks += [bool(src.get(k)) for k in KEYS]
    return f"{round(100 * sum(marks) / len(marks))}%" if marks else "–"


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--before", required=True)
    ap.add_argument("--after", required=True)
    a = ap.parse_args()
    before, refs = load(a.before)
    after, refs2 = load(a.after)
    refs.update(refs2)
    print("| Case | Words: before → after (ChatGPT) | Words/sentence: before → after (ChatGPT) | Visuals: before → after (ChatGPT) "
          "| Rubric: before → after | Wins vs ChatGPT (ours–ChatGPT): before → after |")
    print("| --- | --- | --- | --- | --- | --- |")
    tot = {"b": [0, 0], "a": [0, 0]}
    for case in after:
        b, n, ref = before.get(case, []), after[case], refs.get(case, {})
        for key, rows in (("b", b), ("a", n)):
            v = [((r.get("judge") or {}).get("verdict")) for r in rows]
            tot[key][0] += v.count("ours")
            tot[key][1] += v.count("ref")
        print(f"| {case} | {avg(b, 'prose_words')} → {avg(n, 'prose_words')} ({ref.get('prose_words', '–')}) "
              f"| {avg(b, 'words_per_sentence')} → {avg(n, 'words_per_sentence')} ({ref.get('words_per_sentence', '–')}) "
              f"| {avg(b, 'visuals')} → {avg(n, 'visuals')} ({ref.get('visuals', '–')}) "
              f"| {rubric(b)} → {rubric(n)} | {verdicts(b)} → {verdicts(n)} |")
    print(f"\nWins vs ChatGPT where both judge orders agree (ours–ChatGPT): before {tot['b'][0]}–{tot['b'][1]}, "
          f"after {tot['a'][0]}–{tot['a'][1]}")


if __name__ == "__main__":
    main()
