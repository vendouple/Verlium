"""Phase 2: answer style prompt, the check_maths tool and its sandbox, tool calls in the provider stream."""
import asyncio
import json

import httpx
import pytest

from verlium import mathcheck, rag
from verlium.style_check import lint_answer


def test_prompt_teaches_rather_than_formats():
    p = rag.system_prompt({})
    # a thorough tutor (1.4.0): how to teach comes first, not a format spec or a citing research assistant
    assert p.startswith("You are Verlium, a patient, thorough tutor")
    assert "research assistant" not in p and "Ground every factual statement" not in p
    for needle in ("How you teach", "Reading the request", "By subject", "say what you're aiming for",
                   "Define every symbol", "never replaces the explanation", "keep doing that until they say otherwise", "A photo with no message", "Physics:", "Chemistry:",
                   "Literature:", "Essays:", "## Question 3", "**Given:**", "**Answer:**", "**Check:**",
                   "never cite them", "\\boxed"):
        assert needle in p, needle
    # nothing asks for brevity in how to teach, and nothing caps length
    teaching = rag.TEACHING + rag.FORMAT
    for brief in ("Key idea", "one small example", "a few short paragraphs", "one or two plain sentences",
                  "concise", "brief"):
        assert brief not in teaching, brief
    assert not hasattr(rag, "LENGTHS") and rag.system_prompt({"length": "shorter"}) == p
    # the prompt's examples aren't the LU material users ask about, so the model can't just copy them
    for lu in ("Lower triangular", "A = LU", "Forward substitution", "Back substitution\nSolve Ux"):
        assert lu not in p


def test_widget_kit_always_offered():
    plain = rag.system_prompt({}, question="Explain how a lens forms an image")
    assert "```matrix" in plain and "V.slider" in plain and "only when necessary" not in plain
    asked = rag.system_prompt({}, question="Make an interactive graph of projectile motion")
    assert "V.slider" in asked and "V.play" in asked and "V.plot" in asked
    off = rag.system_prompt({"visuals": False}, question="interactive graph")
    assert "V.slider" not in off and "```matrix" not in off and "**Given:**" in off


def test_no_modes_only_custom_instructions():
    p = rag.system_prompt({})
    assert rag.system_prompt({"goal": "learning_guide"}) == p  # old notebooks keep working, without a mode
    custom = rag.system_prompt({"goal": "custom", "custom_prompt": "Answer in Indonesian."})
    assert custom.endswith("The user's instructions for this notebook:\nAnswer in Indonesian.")
    assert rag.system_prompt({"goal": "default", "custom_prompt": "ignored"}) == p


def test_question_comes_before_excerpts():
    chunk = rag.Chunk("c1", "s1", "Textbook", "LU text", 0, 7, 3, 0)
    msgs = rag.build_messages(None, None, [], "Solve 1-10", [chunk], attachment_text="The user attached these")
    text = msgs[-1]["content"]
    assert text.index("Solve 1-10") < text.index("The user attached") < text.index("REFERENCE EXCERPTS")
    assert "[1] (source: Textbook, page 3)" in text
    none = rag.build_messages(None, None, [], "Hi", [])[-1]["content"]
    assert none == "Hi"


def test_prompt_examples_follow_the_style():
    assert lint_answer(rag.FORMAT[rag.FORMAT.index("## Question 3"):]) == []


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
