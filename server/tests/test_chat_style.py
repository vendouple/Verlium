"""Phase 2: answer style prompt, the check_maths tool and its sandbox, tool calls in the provider stream."""
import asyncio
import json

import httpx
import pytest

from verlium import mathcheck, rag
from verlium.style_check import lint_answer


def test_prompt_has_style_maths_and_kit():
    p = rag.system_prompt({})
    for needle in ("one idea per line", "\\boxed", "```matrix", "```compare", "```flow", "V.slider", "V.play"):
        assert needle in p
    assert "```widget" in p and "V.plot" in p
    # visuals off drops the visual and kit docs but keeps the writing style
    off = rag.system_prompt({"visuals": False})
    assert "V.slider" not in off and "one idea per line" in off


def test_prompt_examples_follow_the_style():
    assert lint_answer(rag.MATHS[rag.MATHS.index("### Step 2"):]) == []


def test_lint_flags_bad_habits():
    bad = "- Solve $2x = 4 \\Rightarrow x = 2$\n\n$$a = b = c = d = e$$\n\n$$x \\Rightarrow y \\Rightarrow z$$"
    problems = " | ".join(lint_answer(bad))
    assert "bullet" in problems and "chained" in problems and "boxed" in problems and "one display line" in problems
    good = "So\n\n$$\\boxed{x = 2}$$\n\n```widget\n- $a=b$\n```"
    assert lint_answer(good) == []


@pytest.mark.parametrize("expr", ["__import__('os')", "x.__class__", "().__class__", "open('f')", "lambda x: x",
                                  "x; y", "\"a\"", "a" * 500, "1e5.real", "import", "x_y_z", "abcdefghij"])
def test_check_rejects_code(expr):
    with pytest.raises(mathcheck.Rejected):
        mathcheck.check_expr(expr)


def test_python_names_are_just_symbols():
    # Short names that pass the check reach SymPy as plain symbols, never as Python builtins.
    text, _ = asyncio.run(mathcheck.run_checks({"checks": [{"op": "simplify", "expr": "eval(1) + globals"}]}))
    assert text.endswith("→ eval + globals")


@pytest.mark.parametrize("expr", ["2x_1 + x_2 = 9", "sqrt(3)/2", "sin(theta)^2 + cos(theta)^2", "3.5*t^2",
                                  "x**2 - 4 >= 0", "5!", "pi*r^2", "Rational(5, 3)"])
def test_check_accepts_maths(expr):
    assert mathcheck.check_expr(expr) == expr


def test_run_checks_end_to_end():
    text, step = asyncio.run(mathcheck.run_checks(json.dumps({"checks": [
        {"op": "solve", "equations": ["2x_1 + x_2 + x_3 = 9", "3x_2 + x_3 = 7", "2x_3 = 4"],
         "vars": ["x_1", "x_2", "x_3"]},
        {"op": "equal", "lhs": "(x+1)^2", "rhs": "x^2 + 2x + 1"},
        {"op": "equal", "lhs": "sin(x)^2", "rhs": "1 - cos(x)"},
        {"op": "lu", "matrix": [["2", "3", "4"], ["6", "10", "17"], ["8", "17", "35"]]},
    ]})))
    lines = text.splitlines()
    assert "x_1: 8/3" in lines[0] and "x_2: 5/3" in lines[0]
    assert lines[1].endswith("→ equal") and "NOT equal" in lines[2]
    assert "[4, 5, 1]" in text and "[0, 0, -6]" in text
    assert step["type"] == "check" and "1 to fix" in step["detail"]


def test_run_checks_rejects_without_running():
    text, step = asyncio.run(mathcheck.run_checks({"checks": [{"op": "simplify", "expr": "__import__('os')"}]}))
    assert text.startswith("Rejected") and step["label"] == "Maths check skipped"


def test_stream_collects_tool_calls():
    from verlium.providers import OpenAICompat, Provider
    sent = {}

    def handler(req):
        sent.update(json.loads(req.content))
        evts = [
            {"choices": [{"delta": {"content": "Let me check."}}]},
            {"choices": [{"delta": {"tool_calls": [{"index": 0, "id": "c1", "function": {"name": "check_maths", "arguments": '{"che'}}]}}]},
            {"choices": [{"delta": {"tool_calls": [{"index": 0, "function": {"arguments": 'cks": []}'}}]}}]},
        ]
        body = "".join(f"data: {json.dumps(e)}\n\n" for e in evts) + "data: [DONE]\n\n"
        return httpx.Response(200, text=body, headers={"content-type": "text/event-stream"})

    c = OpenAICompat(Provider("p", "mock", "http://mock/v1", "openai", "k", {}))
    c._client = lambda *a, **k: httpx.AsyncClient(transport=httpx.MockTransport(handler))

    async def collect():
        return [x async for x in c.chat_stream("m", [{"role": "user", "content": "hi"}], tools=[mathcheck.TOOL])]

    out = asyncio.run(collect())
    assert sent["tools"][0]["function"]["name"] == "check_maths"
    assert out[0] == ("text", "Let me check.")
    assert out[-1] == ("tool_calls", [{"id": "c1", "name": "check_maths", "arguments": '{"checks": []}'}])
