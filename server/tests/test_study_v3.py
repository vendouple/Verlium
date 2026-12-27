"""No live credentials, database, school account or paid model required."""
import io
from datetime import datetime, timedelta
from types import SimpleNamespace
from unittest.mock import AsyncMock, MagicMock
from xml.etree.ElementTree import fromstring
from zipfile import ZipFile

import pymupdf
import pytest
from fastapi import HTTPException

from verlium import chat_actions, companion, conversation, db, export, providers, rag, school
from verlium.routers import study


def test_conversation_priority_and_budget():
    history = [{"role": "user", "content": "Use Indonesian in this conversation."},
               {"role": "assistant", "content": "The central motif is the lighthouse."}]
    history += [{"role": "user", "content": "blah " * 200} for _ in range(40)]
    history.append({"role": "user", "content": "Now explain the final paragraph."})
    history.append({"role": "assistant", "content": "A different passage."})
    result = conversation.history_for(history, "Why a lighthouse?", 1400)
    assert result[:2] == history[:2] and result[-2:] == history[-2:]
    assert sum(len(r["content"]) for r in result) <= 1400
    assert conversation.history_for([{"role": "system", "content": "bad"}], "why", 100) == []
    assert "final paragraph" in conversation.retrieval_query(result, "why?")


@pytest.mark.parametrize("question", ["How does a compiler treat this?", "Explain this poem", "What is entropy?"])
async def test_common_voice_and_role_history(monkeypatch, question):
    model = SimpleNamespace(chat=AsyncMock(return_value={"content": "response"}))
    cfg = SimpleNamespace(model_id="demo", params={}, client=lambda: model)
    monkeypatch.setattr(providers, "get_role", AsyncMock(return_value=cfg))
    monkeypatch.setattr(study, "material", AsyncMock(return_value=""))
    history = [{"role": "user", "content": "Give one example"}, {"role": "assistant", "content": "Example"}]
    await study.tutor(study.Tutor(mode="ask", question=question, history=history))
    messages = model.chat.call_args.args[1]
    assert messages[1:3] == history
    assert messages[-1]["content"].startswith(question)
    assert conversation.VOICE in messages[0]["content"] and conversation.VOICE in rag.system_prompt(None)
    assert "Riemann" not in messages[0]["content"]


@pytest.mark.parametrize("score,expected", [(-1, 0), (67, 67), (125, 100)])
def test_grading_bounds(score, expected):
    assert study.grade_result({"percent": score, "feedback": "Review the evidence."})["percent"] == expected
    with pytest.raises(HTTPException):
        study.grade_result({"percent": "oops", "feedback": "bad"})


async def test_paper_uses_only_pasted_material(monkeypatch):
    model = SimpleNamespace(chat_json=AsyncMock(return_value={"questions": [{"label": "4(c)", "question": "Why?"}]}))
    cfg = SimpleNamespace(model_id="demo", params={}, client=lambda: model)
    monkeypatch.setattr(providers, "get_role", AsyncMock(return_value=cfg))
    monkeypatch.setattr(study, "material", AsyncMock(side_effect=AssertionError("No other courses")))
    out = await study.tutor(study.Tutor(mode="paper", question="4(c) Why?"))
    assert out["questions"][0]["label"] == "4(c)"


async def test_records_reject_private_and_invalid_data(monkeypatch):
    execute = AsyncMock(return_value=1)
    monkeypatch.setattr(db, "execute", execute)
    for record in [
        study.Record(id="s", kind="subchat", payload={"answer_id": "a"}),
        study.Record(id="companion", kind="settings", payload={"cap": -1}),
        study.Record(id="m", kind="attempt", payload={"percent": 101}),
    ]:
        with pytest.raises(HTTPException):
            await study.save_record(record)
    execute.assert_not_awaited()
    row = study.Record(id="companion", kind="settings", payload={"start": 21, "end": 6, "offset": 480})
    assert await study.save_record(row) == {"id": "companion"}


async def test_subchat_must_match_a_saved_answer_in_the_same_thread(monkeypatch):
    monkeypatch.setattr(study, "get_or_404", AsyncMock())
    pool = MagicMock()
    conn = MagicMock(commit=AsyncMock())
    pool.acquire.return_value.__aenter__.return_value = conn
    cur = conn.cursor.return_value.__enter__.return_value
    cur.execute = AsyncMock()
    cur.fetchone = AsyncMock(side_effect=[("answer",), None, None])
    cur.rowcount = 1
    monkeypatch.setattr(db, "pool", lambda: pool)
    record = study.Record(id="side", kind="subchat", notebook_id="nb", parent_id="thread",
                          payload={"id": "side", "thread_id": "thread", "answer_id": "answer"})
    for fields in [{"id": "other"}, {"thread_id": None}, {"thread_id": "wrong"}, {"answer_id": []}]:
        with pytest.raises(HTTPException) as exc:
            await study.save_record(record.model_copy(update={"payload": {**record.payload, **fields}}))
        assert exc.value.status_code == 422
    cur.execute.assert_not_awaited()
    assert await study.save_record(record) == {"id": "side"}
    sql, params = cur.execute.await_args_list[0].args
    assert "FOR UPDATE" in sql and "role='assistant'" in sql
    assert params == {"t": "thread", "nb": "nb", "a": "answer"}
    with pytest.raises(HTTPException) as exc:
        await study.save_record(record)
    assert exc.value.status_code == 409
    conn.commit.assert_awaited_once()


def test_discussion_merges_sibling_exchanges_and_replays_without_losing_quotes():
    original = dict(id="a", role="assistant", content="Much less.", summary="The original example")
    saved = {"answer_id": "parent", "messages": [original, dict(id="b", role="user", content="How much?")]}
    incoming = {"answer_id": "parent", "draft": "Unsent", "messages": [
        {**original, "summary": None}, dict(id="c", role="user", content="And before?"),
        dict(id="d", role="assistant", content="About half."),
    ]}
    merged = study._merge_discussion(saved, incoming)
    assert "draft" not in study._merge_discussion({}, incoming)
    assert [m["id"] for m in merged["messages"]] == ["a", "b", "c", "d"]
    assert merged["messages"][0] == original
    assert study._merge_discussion(merged, incoming) == merged
    assert study._merge_discussion(merged, saved) == merged
    with pytest.raises(HTTPException) as exc:
        study._merge_discussion(saved, {**incoming, "answer_id": "different"})
    assert exc.value.status_code == 409
    with pytest.raises(HTTPException) as exc:
        study._merge_discussion(saved, {**incoming, "messages": [{"id": "broken"}]})
    assert exc.value.status_code == 422


def test_quiet_window_and_schedule_avoid_collisions():
    now = datetime(2026, 12, 1, 9)
    prefs = {"start": 22, "end": 7, "offset": 480}
    assert companion.quiet(prefs, now.replace(hour=15))
    assert not companion.quiet(prefs, now)
    assert not companion.quiet({"start": 0, "end": 0}, now)
    busy = [(now, now+timedelta(minutes=80))]
    assert companion.slot(now, 45, busy, now+timedelta(hours=4), 0) == now+timedelta(minutes=90)
    assert companion.slot(now, 45, busy, now+timedelta(hours=2), 0) is None


def test_school_times_and_incomplete_responses():
    data = {"data": {"list": [{"courseName": "中文", "startTime": "09:30", "endTime": "10:15"}]}}
    event, = school.yanhe_events(data, "2026-11-02")
    assert event["due_at"] == datetime(2026, 11, 2, 1, 30)
    assert event["title"] == "中文"
    with pytest.raises(ValueError):
        school.yanhe_events({"error": "unauthorized"}, "2026-11-02")


def test_save_suggestions_require_review():
    assert chat_actions.save_action({"type": "link", "content": "file:///a"}) is None
    action = chat_actions.save_action({"type": "note", "content": "Key terms\nExamples"})
    assert action["status"] == "proposed"
    assert "confirms" in chat_actions.tool_result(action, "suggest_save")


def test_export_round_trip():
    text = "Before A & B <C> 中文\n" + "Second line\n"*120 + "Last line"
    with ZipFile(io.BytesIO(export.word(text))) as doc:
        root = fromstring(doc.read("word/document.xml"))
        assert "Before A & B <C> 中文" in "".join(root.itertext())
    with pymupdf.open(stream=export.pdf(text), filetype="pdf") as doc:
        assert len(doc) > 1
        assert "Last line" in doc[-1].get_text()


@pytest.mark.parametrize("subject,quote", [
    ("History", "The treaty lifted the tariff."),
    ("Chemistry", "The equilibrium shifts to the left."),
    ("Writing", "Use a more specific verb."),
    ("Programming", "The loop stops before the last index."),
])
async def test_stream_keeps_focus_when_answer_is_long(monkeypatch, subject, quote):
    calls = []

    async def chat_stream(model, messages, stats):
        calls.append(messages)
        yield "thinking", "private reasoning"
        yield "text", "First" if len(calls) == 1 else " then next"
        stats["finish_reason"] = "length" if len(calls) == 1 else "stop"

    cfg = SimpleNamespace(model_id="demo", params={}, client=lambda: SimpleNamespace(chat_stream=chat_stream))
    monkeypatch.setattr(providers, "get_role", AsyncMock(return_value=cfg))
    monkeypatch.setattr(study, "material", AsyncMock(return_value=subject))
    response = await study.tutor(study.Tutor(mode="ask", stream=True, focus=quote, question="Why this part?",
                                history=[{"role": "user", "content": "Teach this one step at a time."}]))
    body = "".join([s async for s in response.body_iterator])
    assert body.count("event: delta") == 2 and "event: done" in body
    assert "private reasoning" not in body
    assert len(calls) == 2 and quote in calls[0][-1]["content"] and subject in calls[0][-1]["content"]
    assert calls[1][-1]["content"] == conversation.RESUME and calls[1][-2]["content"] == "First"
    assert calls[1][1]["role"] == "user"


async def test_repeated_length_limit_is_bounded():
    async def chat_stream(model, messages, stats):
        yield "text", "Partial response"
        stats["finish_reason"] = "length"

    cfg = SimpleNamespace(client=lambda: SimpleNamespace(chat_stream=chat_stream))
    result = "".join([e async for e in study.tutor_events(cfg, "test", [], [])])
    assert result.count("event: delta") == 3 and '"truncated": true' in result


@pytest.mark.parametrize("rotation", [0, 90, 180, 270])
@pytest.mark.parametrize("cropped", [False, True])
def test_pdf_annotations_are_portable_and_non_destructive(rotation, cropped):
    with pymupdf.open() as original:
        page = original.new_page(width=300, height=450)
        if cropped:
            page.set_cropbox(pymupdf.Rect(25, 35, 220, 380))
        page.set_rotation(rotation)
        data = original.tobytes()
    # Same normalized drag as the Flutter Library interaction test.
    marks = [{"page": 1, "rect": [.18, .30, .68, .38], "content": "Check the diagram"},
             {"page": 1, "rect": [-1, 0, 1, 0], "content": "bad region"}]
    preview, count = export.annotated_pdf(data, marks, 1)
    assert count == 1 and preview.startswith(b"\x89PNG")
    copy, _ = export.annotated_pdf(data, marks)
    with pymupdf.open(stream=copy, filetype="pdf") as doc:
        page = doc[0]
        highlights = list(page.annots())
        assert len(highlights) == 1 and highlights[0].info["content"] == "Check the diagram"
        # A highlight is stored as a quadrilateral. Its rendered bounding box
        # can include extra space around the text, especially on rotated pages.
        vertices = [pymupdf.Point(v) * page.rotation_matrix for v in highlights[0].vertices]
        assert len(vertices) == 4
        for x in (.18, .68):
            for y in (.30, .38):
                assert any((v.x / page.rect.width, v.y / page.rect.height) == pytest.approx((x, y), abs=1e-5)
                           for v in vertices)
    with pymupdf.open(stream=data, filetype="pdf") as doc:
        assert doc[0].first_annot is None


@pytest.mark.parametrize("url", ["https://lexue.bit.edu.cn.evil.example/webservice/pluginfile.php/2",
                                 "https://other.invalid/file", "http://lexue.bit.edu.cn/webservice/pluginfile.php/2",
                                 "https://lexue.bit.edu.cn/login/index.php"])
def test_moodle_only_accepts_authorized_file_origin(url):
    assert school.resource({"fileurl": url, "filename": "paper.pdf"}) is None


async def test_moodle_preview_and_selection(monkeypatch):
    from httpx import AsyncClient, MockTransport, Response
    def handle(request):
        if request.method == "GET":
            assert request.url.host == "lexue.bit.edu.cn"
            return Response(200, content=b"%PDF-original")
        assert request.url.path.endswith("rest/server.php")
        if b"mod_assign_get_assignments" in request.content:
            return Response(200, json={"courses": [{"id": 6, "assignments": [
                {"name": "Problem 3(b)", "cmid": 11, "duedate": 1800400000}]}]})
        return Response(200, json=[{"modules": [{"contents": [
            {"filename": "paper.pdf", "fileurl": "https://lexue.bit.edu.cn/webservice/pluginfile.php/6?skip=1"},
            {"filename": "ignored.jpg", "fileurl": "https://lexue.bit.edu.cn/webservice/pluginfile.php/7"}
        ]}]}])

    async with AsyncClient(transport=MockTransport(handle)) as client:
        files = await school.moodle_files(client, "sample", 6)
        assert len(files) == 1
        file = next(iter(files.values()))
        assert "?" not in file["url"]
        assert await school.moodle_download(client, "sample", file) == b"%PDF-original"
        tasks = await school.moodle_assignments(client, "sample", 6)
        assert tasks[0]["title"] == "Problem 3(b)" and tasks[0]["due_at"].endswith("+00:00")
