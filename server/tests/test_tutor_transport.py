"""Study from the HTTP endpoint through the real provider adapter, using an in-process model."""
import json
from unittest.mock import AsyncMock

import httpx
import pytest

from verlium import conversation, db, providers
from verlium.config import get_settings
from verlium.main import app


def chunk(text="", finish=None, **delta):
    choice = {"delta": {"content": text, **delta}, "finish_reason": finish}
    return "data: " + json.dumps({"choices": [choice]}) + "\n\n"


DONE = "data: [DONE]\n\n"


@pytest.fixture
async def model(monkeypatch):
    requests, responses = [], []

    def answer(request):
        assert request.url == "https://model.test/v1/chat/completions"
        assert request.headers["Authorization"] == "Bearer provider-test"
        requests.append(json.loads(request.content))
        body = responses.pop(0)
        if isinstance(body, httpx.Response):
            return body
        return httpx.Response(200, text=body, headers={"Content-Type": "text/event-stream"})

    provider = providers.Provider("demo", "demo", "https://model.test/v1", api_key="provider-test")
    config = providers.RoleConfig("chat", provider, "demo-model", {})
    monkeypatch.setattr(providers, "get_role", AsyncMock(return_value=config))
    monkeypatch.setattr(providers.OpenAICompat, "_client",
                        lambda self: httpx.AsyncClient(transport=httpx.MockTransport(answer)))
    monkeypatch.setattr(db, "fetch_all", AsyncMock(return_value=[]))
    monkeypatch.setattr(get_settings(), "api_token", "client-test")
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://app.test/api/",
                                 headers={"Authorization": "Bearer client-test"}) as client:
        yield client, requests, responses
    assert not responses


async def events(client, **params):
    response = await client.post("study/tutor", json={"mode": "ask", "stream": True, **params})
    assert response.status_code == 200 and response.headers["content-type"].startswith("text/event-stream")
    parsed = []
    for block in response.text.strip().split("\n\n"):
        event, data = block.splitlines()
        parsed.append((event.removeprefix("event: "), json.loads(data.removeprefix("data: "))))
    return parsed


async def test_short_followup_preserves_example_and_only_continues_visible_answer(model):
    client, requests, responses = model
    responses.extend([
        chunk("<thi", reasoning_content="private") + chunk("nk>hidden</th") + chunk("ink>Because ")
        + chunk("the ship", finish="length") + DONE,
        chunk(" has to pay the tariff.", finish="stop"),
    ])
    history = [{"role": "user", "content": "Use a ship in Liverpool as the example."},
               {"role": "assistant", "content": "The cargo included grain."}]
    for i in range(47):
        history.extend([{"role": "user", "content": f"Port {i}?"}, {"role": "assistant", "content": "cost " * 400}])
    history[-1]["content"] = "The cost rose."
    stream = await events(client, question="Why?", history=history, focus="Selected part: imported grain")
    assert [name for name, _ in stream] == ["start", "delta", "delta", "delta", "done"]
    assert "".join(row["text"] for name, row in stream if name == "delta") == "Because the ship has to pay the tariff."
    assert stream[-1][1]["truncated"] is False
    assert len(requests) == 2 and all(r["model"] == "demo-model" and r["stream"] for r in requests)
    prompt = requests[0]["messages"]
    assert prompt[1] == history[0] and prompt[-2] == history[-1]
    assert prompt[-1]["content"].startswith("Why?") and "imported grain" in prompt[-1]["content"]
    assert requests[1]["messages"] == [*prompt, {"role": "assistant", "content": "Because the ship"},
                                      {"role": "user", "content": conversation.RESUME}]


@pytest.mark.parametrize("ending", ["", 'data: {"error":{"message":"private detail"}}\n\n' + DONE,
                                    chunk(finish="error") + DONE], ids=["eof", "error", "finish-error"])
async def test_interrupted_provider_preserves_partial_text_and_signals_error(model, ending):
    client, requests, responses = model
    responses.append(chunk("The first step is") + ending)
    stream = await events(client, question="Explain it.")
    assert stream[1] == ("delta", {"text": "The first step is"})
    assert [name for name, _ in stream] == ["start", "delta", "error"]
    assert "private detail" not in str(stream)
    assert len(requests) == 1


async def test_incomplete_tool_call_is_never_issued(model):
    _, requests, responses = model
    responses.append(chunk(tool_calls=[{"index": 0, "function": {"name": "check_maths", "arguments": "{"}}]))
    cfg = await providers.get_role("chat")
    with pytest.raises(providers.ProviderError, match="ended before"):
        async for event in cfg.client().chat_stream(cfg.model_id, []):
            pytest.fail(f"Unexpected event from an incomplete call: {event}")
    assert len(requests) == 1


async def test_empty_continuation_does_not_mark_partial_answer_complete(model):
    client, requests, responses = model
    responses.extend([chunk("The price", finish="length") + DONE, chunk(finish="stop") + DONE])
    stream = await events(client, question="Explain it.")
    assert len(requests) == 2
    assert stream[-1][0] == "error" and stream[1][1]["text"] == "The price"


async def test_manual_continuation_accepts_done_without_finish_reason(model):
    client, requests, responses = model
    responses.append(chunk(" rose.") + DONE)
    history = [{"role": "user", "content": "What changed?"}, {"role": "assistant", "content": "The price"}]
    stream = await events(client, mode="continue", question="Continue where you left off.", history=history)
    assert stream[1] == ("delta", {"text": " rose."})
    assert stream[-1][0] == "done" and stream[-1][1]["truncated"] is False
    assert requests[0]["messages"][1:3] == history


async def test_worksheet_keeps_original_labels_with_plain_json_fallback(model):
    client, requests, responses = model
    paper = {"questions": [{"label": "4(c)(ii)", "question": "Explain the change.", "topic": "Imports"}]}
    content = "```json\n" + json.dumps(paper) + "\n```"
    responses.extend([httpx.Response(400, json={"error": {"message": "response_format unsupported"}}),
                      httpx.Response(200, json={"choices": [{"message": {"content": content}}]})])
    response = await client.post("study/tutor", json={"mode": "paper", "question": "4(c)(ii) Explain the change."})
    assert response.status_code == 200 and response.json() == paper
    assert requests[0]["response_format"] == {"type": "json_object"} and "response_format" not in requests[1]
    assert requests[0]["messages"] == requests[1]["messages"]
