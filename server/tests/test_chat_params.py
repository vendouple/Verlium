"""Chat request parameters, usage capture and the 'Answered' step."""
import asyncio
import json

import httpx

from verlium.routers import chat


def test_drop_prefers_the_parameter_the_error_names():
    sent = {"reasoning_effort": "high", "verbosity": "high", "stream_options": {}, "tools": [{}]}
    assert chat._drop("400 from provider: Unrecognized request argument supplied: verbosity", sent) == ("verbosity", True)
    assert chat._drop("400: stream_options.include_usage is not supported", sent) == ("stream_options", True)
    assert chat._drop("400: this model does not support function calling", sent) == ("tools", True)
    # nothing named: leave out the next one in order, and say it was a guess
    assert chat._drop("400: bad request", sent) == ("tools", False)
    assert chat._drop("400: bad request", {"reasoning_effort": "high"}) == ("reasoning_effort", False)
    assert chat._drop("400: bad request", {}) is None


def test_answered_step_says_what_answered_and_if_it_was_cut_off():
    s = chat.answered_step("openai/gpt-6.2-sol", {"reasoning_effort": "high"},
                           {"output": 4210, "reasoning": 1020, "prompt": 900}, "stop", set())
    assert s == {"type": "model", "label": "Answered", "detail": "gpt-6.2-sol · effort high · 4,210 tokens (1,020 thinking)"}
    cut = chat.answered_step("m", {}, {"output": 16000, "reasoning": 0}, "length", {"verbosity"})
    assert cut["label"] == "Answer cut off" and "hit the output limit" in cut["detail"]
    assert "provider doesn't take: verbosity" in cut["detail"]


def test_stream_reports_usage_and_finish_reason():
    from verlium.providers import OpenAICompat, Provider
    sent = {}

    def handler(req):
        sent.update(json.loads(req.content))
        evts = [{"choices": [{"delta": {"content": "Hi"}}]},
                {"choices": [{"delta": {}, "finish_reason": "stop"}]},
                {"choices": [], "usage": {"completion_tokens": 12, "completion_tokens_details": {"reasoning_tokens": 5}}}]
        body = "".join(f"data: {json.dumps(e)}\n\n" for e in evts) + "data: [DONE]\n\n"
        return httpx.Response(200, text=body, headers={"content-type": "text/event-stream"})

    c = OpenAICompat(Provider("p", "mock", "http://mock/v1", "openai", "k", {}))
    c._client = lambda *a, **k: httpx.AsyncClient(transport=httpx.MockTransport(handler))
    stats: dict = {}

    async def collect():
        return [x async for x in c.chat_stream("m", [{"role": "user", "content": "hi"}], stats=stats,
                                               stream_options={"include_usage": True})]

    assert asyncio.run(collect()) == [("text", "Hi")]
    assert sent["stream_options"] == {"include_usage": True}
    assert stats == {"finish_reason": "stop",
                     "usage": {"completion_tokens": 12, "completion_tokens_details": {"reasoning_tokens": 5}}}
