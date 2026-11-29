"""check_maths: a tool the chat model can call to verify its working before it writes (docs/CHAT_STYLE_PLAN.md §D).

The model's text can be steered by source documents, so its expressions are untrusted. They never reach Python
as code: each string must pass a strict character and name check, every name is mapped to either an allowed
SymPy function or a plain Symbol, and the work runs in a separate `python -I` process with CPU, memory and
wall-clock limits (a 1 GB server can't afford a runaway 9^9^9^9).
"""
from __future__ import annotations

import asyncio
import json
import keyword
import re
import sys
from typing import Any

TOOL = {
    "type": "function",
    "function": {
        "name": "check_maths",
        "description": (
            "Verify maths with SymPy before writing the answer: simplify, compare two expressions, solve "
            "equations, evaluate numerically, differentiate, integrate, and matrix operations (det, inverse, "
            "multiply, lu, rref). Use ^ or ** for powers and * for products; sqrt, sin, cos, tan, log, ln, exp, "
            "pi, E, I and oo are available. Up to 20 checks per call."),
        "parameters": {
            "type": "object",
            "properties": {
                "checks": {
                    "type": "array",
                    "items": {
                        "type": "object",
                        "properties": {
                            "op": {"type": "string", "enum": ["simplify", "equal", "solve", "evaluate", "diff",
                                                              "integrate", "limit", "det", "inverse", "multiply",
                                                              "lu", "rref"]},
                            "expr": {"type": "string", "description": "simplify / evaluate / diff / integrate / limit"},
                            "lhs": {"type": "string", "description": "equal: left side"},
                            "rhs": {"type": "string", "description": "equal: right side"},
                            "equations": {"type": "array", "items": {"type": "string"},
                                          "description": "solve: e.g. [\"2*x + y = 9\", \"3*y = 7\"]"},
                            "vars": {"type": "array", "items": {"type": "string"}},
                            "var": {"type": "string", "description": "diff / integrate / limit variable"},
                            "lower": {"type": "string"}, "upper": {"type": "string"},
                            "to": {"type": "string", "description": "limit: the point x tends to"},
                            "matrix": {"type": "array", "items": {"type": "array", "items": {"type": "string"}}},
                            "matrix2": {"type": "array", "items": {"type": "array", "items": {"type": "string"}}},
                        },
                        "required": ["op"],
                    },
                },
            },
            "required": ["checks"],
        },
    },
}

FUNCS = {"sqrt", "sin", "cos", "tan", "cot", "sec", "csc", "asin", "acos", "atan", "atan2", "sinh", "cosh", "tanh",
         "log", "ln", "exp", "abs", "Abs", "floor", "ceiling", "factorial", "binomial", "pi", "E", "I", "oo",
         "Rational", "gcd", "lcm", "re", "im", "conjugate", "sign", "Min", "Max", "root", "cbrt"}
ALLOWED = re.compile(r"^[0-9A-Za-z_\s+\-*/^().,=<>!]*$")
NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
SYMBOL = re.compile(r"^[A-Za-z]{1,8}(_[A-Za-z0-9]{1,3})?$")
MAX_LEN = 400


class Rejected(ValueError):
    pass


def check_expr(s: Any) -> str:
    """Raise Rejected unless `s` is plain maths: digits, operators, brackets, and allowed or simple names."""
    if not isinstance(s, str) or not s.strip():
        raise Rejected("empty expression")
    if len(s) > MAX_LEN:
        raise Rejected("expression too long")
    if not ALLOWED.match(s):
        raise Rejected(f"unsupported character in {s!r}")
    if "__" in s or re.search(r"[A-Za-z_]\s*\.", s) or re.search(r"\.\s*[A-Za-z_]", s):
        raise Rejected(f"attribute access isn't allowed: {s!r}")
    for name in NAME.findall(s):
        if keyword.iskeyword(name) or (name not in FUNCS and not SYMBOL.match(name)):
            raise Rejected(f"unknown name {name!r}")
    return s


def validate(checks: Any) -> list[dict]:
    if not isinstance(checks, list) or not checks:
        raise Rejected("checks must be a non-empty list")
    out = []
    for c in checks[:20]:
        if not isinstance(c, dict):
            raise Rejected("each check must be an object")
        clean: dict[str, Any] = {"op": str(c.get("op", ""))}
        for k in ("expr", "lhs", "rhs", "var", "lower", "upper", "to"):
            if c.get(k) not in (None, ""):
                clean[k] = check_expr(str(c[k]))
        for k in ("equations", "vars"):
            if c.get(k):
                clean[k] = [check_expr(str(x)) for x in list(c[k])[:12]]
        for k in ("matrix", "matrix2"):
            if c.get(k):
                rows = [list(r)[:10] for r in list(c[k])[:10]]
                clean[k] = [[check_expr(str(x)) for x in r] for r in rows]
        out.append(clean)
    return out


# Runs in the child process. Input: JSON list of validated checks on stdin. Output: JSON list of results.
CHILD = r'''
import json, sys
try:
    import resource
    resource.setrlimit(resource.RLIMIT_AS, (768 << 20, 768 << 20))
    resource.setrlimit(resource.RLIMIT_CPU, (8, 8))
except Exception:
    pass
import sympy as sp
from sympy.parsing.sympy_parser import (parse_expr, standard_transformations,
    implicit_multiplication_application, convert_xor)
T = standard_transformations + (implicit_multiplication_application, convert_xor)
F = {"sqrt": sp.sqrt, "sin": sp.sin, "cos": sp.cos, "tan": sp.tan, "cot": sp.cot, "sec": sp.sec, "csc": sp.csc,
     "asin": sp.asin, "acos": sp.acos, "atan": sp.atan, "atan2": sp.atan2, "sinh": sp.sinh, "cosh": sp.cosh,
     "tanh": sp.tanh, "log": sp.log, "ln": sp.log, "exp": sp.exp, "abs": sp.Abs, "Abs": sp.Abs, "floor": sp.floor,
     "ceiling": sp.ceiling, "factorial": sp.factorial, "binomial": sp.binomial, "pi": sp.pi, "E": sp.E, "I": sp.I,
     "oo": sp.oo, "Rational": sp.Rational, "gcd": sp.gcd, "lcm": sp.lcm, "re": sp.re, "im": sp.im,
     "conjugate": sp.conjugate, "sign": sp.sign, "Min": sp.Min, "Max": sp.Max, "root": sp.root, "cbrt": sp.cbrt}
import re
G = {"Integer": sp.Integer, "Float": sp.Float, "Rational": sp.Rational, "Symbol": sp.Symbol, "factorial": sp.factorial,
     "__builtins__": {}}

def P(s):
    names = {n: F.get(n) or sp.Symbol(n) for n in re.findall(r"[A-Za-z_][A-Za-z0-9_]*", s)}
    return parse_expr(s, local_dict=names, global_dict=G, transformations=T, evaluate=True)

def eq(s):
    if "=" in s and not any(o in s for o in ("==", "<=", ">=", "!=")):
        l, r = s.split("=", 1)
        return sp.Eq(P(l), P(r))
    return P(s)

def M(rows):
    return sp.Matrix([[P(x) for x in r] for r in rows])

def show(x):
    return sp.sstr(x)

def run(c):
    op = c["op"]
    if op == "simplify":
        return show(sp.simplify(P(c["expr"])))
    if op == "equal":
        d = sp.simplify(P(c["lhs"]) - P(c["rhs"]))
        if d == 0:
            return "equal"
        n = sp.N(d)
        return "equal (numerically)" if n.is_number and abs(complex(n)) < 1e-9 else "NOT equal; lhs - rhs = " + show(d)
    if op == "solve":
        es = [eq(e) for e in c["equations"]]
        vs = [sp.Symbol(v) for v in c.get("vars", [])] or None
        return show(sp.solve(es, vs, dict=True) if vs else sp.solve(es, dict=True))
    if op == "evaluate":
        x = P(c["expr"])
        return show(sp.nsimplify(x) if x.is_number and x.is_rational else x) + " ≈ " + show(sp.N(x, 10))
    v = sp.Symbol(c.get("var", "x"))
    if op == "diff":
        return show(sp.simplify(sp.diff(P(c["expr"]), v)))
    if op == "integrate":
        if "lower" in c and "upper" in c:
            r = sp.integrate(P(c["expr"]), (v, P(c["lower"]), P(c["upper"])))
            return show(sp.simplify(r)) + " ≈ " + show(sp.N(r, 10))
        return show(sp.simplify(sp.integrate(P(c["expr"]), v))) + " + C"
    if op == "limit":
        return show(sp.limit(P(c["expr"]), v, P(c.get("to", "0"))))
    A = M(c["matrix"])
    if op == "det":
        return show(sp.simplify(A.det()))
    if op == "inverse":
        return show(A.inv())
    if op == "multiply":
        return show(A * M(c["matrix2"]))
    if op == "lu":
        L, U, perm = A.LUdecomposition()
        return "L = " + show(L) + "; U = " + show(U) + ("; row swaps " + show(perm) if perm else "")
    if op == "rref":
        return show(A.rref()[0])
    return "unknown op"

out = []
for c in json.loads(sys.stdin.read()):
    try:
        out.append(run(c))
    except Exception as e:
        out.append("error: " + (str(e) or type(e).__name__)[:200])
print(json.dumps(out))
'''

MAX_TOOL_ROUNDS = 3
NO_TOOLS: set[str] = set()  # model ids whose provider rejected a request with tools (retried without)
_lock = asyncio.Semaphore(1)  # one check process at a time on a small server
TIMEOUT = 15


def _describe(c: dict) -> str:
    op = c["op"]
    if op == "equal":
        return f"{c.get('lhs')} = {c.get('rhs')}?"
    if op == "solve":
        return "solve " + ", ".join(c.get("equations", []))
    if op in ("det", "inverse", "lu", "rref", "multiply"):
        return f"{op} of matrix {c.get('matrix')}"
    return f"{op} {c.get('expr', '')}".strip()


async def run_checks(raw: Any) -> tuple[str, dict]:
    """Returns (text for the model, step for the app)."""
    try:
        args = json.loads(raw) if isinstance(raw, str) else raw
        checks = validate((args or {}).get("checks"))
    except (Rejected, json.JSONDecodeError, AttributeError) as e:
        return f"Rejected: {e}", {"type": "check", "label": "Maths check skipped", "detail": str(e)[:200]}
    async with _lock:
        proc = await asyncio.create_subprocess_exec(
            sys.executable, "-I", "-c", CHILD, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE)
        try:
            out, err = await asyncio.wait_for(proc.communicate(json.dumps(checks).encode()), TIMEOUT)
        except asyncio.TimeoutError:
            proc.kill()
            await proc.wait()
            return ("Timed out: the checks took too long. Check smaller pieces.",
                    {"type": "check", "label": "Maths check timed out", "detail": f"{len(checks)} checks"})
    try:
        results = json.loads(out.decode() or "null")
        assert isinstance(results, list)
    except Exception:
        tail = err.decode(errors="replace").strip().splitlines()[-1:] or ["no output"]
        return f"Check failed: {tail[0][:200]}", {"type": "check", "label": "Maths check failed", "detail": tail[0][:200]}
    lines = [f"{i + 1}. {_describe(c)} → {r}" for i, (c, r) in enumerate(zip(checks, results))]
    bad = sum(1 for r in results if str(r).startswith(("NOT", "error")))
    detail = f"{len(checks)} check{'s' if len(checks) != 1 else ''}" + (f", {bad} to fix" if bad else ", all fine")
    return "\n".join(lines), {"type": "check", "label": "Checked the maths", "detail": detail}
