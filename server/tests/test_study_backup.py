"""Exercise the portable archive via FastAPI without external services."""
from collections import defaultdict
from contextlib import asynccontextmanager, contextmanager
from copy import deepcopy
from unittest.mock import AsyncMock

import httpx
import pytest
from fastapi import HTTPException

from verlium import db
from verlium.config import get_settings
from verlium.main import app
from verlium.routers import study


class Inserts:
    """Capture the columns and bound values of the import's single transaction."""

    def __init__(self):
        self.tables = defaultdict(list)
        self.commit = AsyncMock()

    @asynccontextmanager
    async def acquire(self):
        yield self

    @contextmanager
    def cursor(self):
        yield self

    def setinputsizes(self, **sizes):
        pass

    async def execute(self, sql, binds):
        table = sql.split()[2]
        fields = sql.split("(", 1)[1].split(")", 1)[0].split(", ")
        self.tables[table].append(dict(zip(fields, binds.values(), strict=True)))


async def test_notebook_round_trip(monkeypatch):
    secret_url = "https://files.example.test/handout?token=private"
    citation = dict(n=2, source_id="src", chunk_id="chunk", char_start=0, char_end=4, quote="Full")
    # A source can be deleted after an answer was saved. Its ID must never
    # make the restored notebook open a source from the original one.
    citations = [{**citation, "n": 1, "source_id": "removed"}, citation, {**citation, "n": 3, "source_id": "file"}]
    records = [
        dict(kind="tags", id="tags:src", parent_id="src", payload={"text": "Essay"}),
        dict(kind="annotation", id="ann", parent_id="src", payload={"rect": [0, 0, 1, 1], "text": "Highlight"}),
        dict(kind="lesson", id="lesson", payload={"title": "lesson", "chat": [{"q": "src", "content": "note"}]}),
        dict(kind="session", id="practice", payload={"questions": [{"question": "Which?"}],
             "grades": [{"percent": 100, "feedback": "Yes."}], "answers": ["src"]}),
        dict(kind="attempt", id="try", parent_id="practice",
             payload=dict(question="Which?", answer="src", correct=True, percent=100, topic="A", at="2026-02-05T00:00:00Z")),
        dict(kind="bookmark", id="mark", parent_id="thread", payload={"answer_id": "reply", "title": "src"}),
        dict(kind="subchat", id="aside", parent_id="thread",
             payload=dict(id="aside", answer_id="reply", thread_id="thread", answer="src", draft="private",
                          context=[dict(role="assistant", content="src", attachments=["private"])],
                          messages=[dict(id="question", role="user", content="Why?", summary="src",
                                         citations=citations, attachments=[{"id": "private"}])])),
        dict(kind="subchat", id="orphan", parent_id="thread", payload={"answer_id": "gone"}),
    ]
    anchors = ["lesson:2", "practice:hint:3:1", "answer:try", "review:try", "history:try"]
    records.extend(dict(kind="followup", id=f"f{i}", parent_id=anchor, payload={"quote": anchor, "turns": []})
                   for i, anchor in enumerate(anchors))
    original = {
        "sources": [dict(id="src", kind="url", title=secret_url, url=secret_url, content="Full text"),
                    dict(id="file", kind="pdf", title="An unprocessed file", content=None)],
        "notes": [dict(id="note", kind="saved_response", content="[Read](verlium:note/note2)",
                       citations=citations), dict(id="note2", content="Details")],
        "chat_threads": [dict(id="thread", title="Discussion")],
        "chat_messages": [dict(id="reply", thread_id="thread", role="assistant", content="src", citations=citations),
                          dict(id="old", thread_id=None, role="user", content="Before threads")],
        "studio_outputs": [dict(id="quiz", type="quiz", content={"questions": ["src"]})],
        "study_records": records,
    }

    async def fetch(sql, params):
        assert params == {"nb": "original"} and "deleted=0" in sql
        return deepcopy(original[sql.split(" FROM ")[1].split()[0]])

    inserts = Inserts()
    monkeypatch.setattr(db, "fetch_all", fetch)
    monkeypatch.setattr(db, "pool", lambda: inserts)
    notebook = dict(id="original", title="Course", emoji="📚")
    monkeypatch.setattr(study, "get_or_404", AsyncMock(return_value=notebook))
    monkeypatch.setattr(get_settings(), "api_token", "backup-test")
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test/api/",
                                 headers={"Authorization": "Bearer backup-test"}) as client:
        backup = await client.get("study/snapshot/original")
        assert backup.status_code == 200 and "private" not in backup.text
        # Also strip attachment metadata when restoring snapshots exported by an older client.
        archive = backup.json()
        archive["study_records"] = records
        response = await client.post("study/import", json=archive)
        assert response.status_code == 200, response.text
        new = response.json()["id"]

    inserts.commit.assert_awaited_once()
    tables = inserts.tables
    assert new != "original" and tables["notebooks"] == [dict(id=new, title="Course (restored)", emoji="📚")]
    assert all(row["notebook_id"] == new for table, rows in tables.items() if table != "notebooks" for row in rows)
    source, = tables["sources"]
    assert source["kind"] == "paste" and "url" not in source and source["content"] == "Full text"
    assert source["id"] != "src" and tables["jobs"][0]["ref_id"] == source["id"]
    note, other = tables["notes"]
    assert note["content"] == f"[Read](verlium:note/{other['id']})" and note["kind"] == "saved_response"
    assert note["citations"] == [{**citation, "source_id": source["id"]}]
    assert tables["studio_outputs"][0]["content"]["questions"] == ["src"]
    reply, old = tables["chat_messages"]
    assert reply["citations"] == note["citations"]
    assert old["thread_id"] is None and reply["thread_id"] == tables["chat_threads"][0]["id"]
    rows = tables["study_records"]
    by_kind = {r["kind"]: r for r in rows}
    tags = by_kind["tags"]
    assert tags["id"] == "tags:" + source["id"] and tags["parent_id"] == source["id"]
    assert by_kind["annotation"]["payload"] == {"text": "Highlight"}
    assert by_kind["bookmark"]["payload"]["answer_id"] == reply["id"]
    aside, = [row for row in rows if row["kind"] == "subchat"]
    data = aside["payload"]
    assert data["answer_id"] == reply["id"] and data["thread_id"] == aside["parent_id"] == reply["thread_id"]
    assert data["id"] == aside["id"] != "aside" and "private" not in str(data)
    assert data["messages"][0]["summary"] == "src" and data["context"][0]["content"] == "src"
    assert data["messages"][0]["citations"] == note["citations"]
    lesson, session, attempt = [by_kind[k]["id"] for k in ("lesson", "session", "attempt")]
    assert by_kind["attempt"]["parent_id"] == session and by_kind["attempt"]["payload"]["answer"] == "src"
    expected = [f"{lesson}:2", f"{session}:hint:3:1", f"answer:{attempt}", f"review:{attempt}", f"history:{attempt}"]
    followups = {r["payload"]["quote"]: r["parent_id"] for r in rows if r["kind"] == "followup"}
    assert followups == dict(zip(anchors, expected))
    assert all(r["payload"]["passage"] == r["payload"]["quote"] for r in rows if r["kind"] == "followup")


@pytest.mark.parametrize("broken", [
    {"sources": [{}]}, {"notes": [{"id": "n", "content": []}]},
    {"notes": [{"id": "n"}], "chat_threads": [{"id": "n"}]},
    {"chat_messages": [{"id": "a", "thread_id": []}]},
    {"study_records": [{"id": "a", "kind": "lesson", "payload": []}]},
    {"study_records": [{"id": "a", "kind": "attempt", "payload": {}}]},
    {"study_records": [{"id": "a", "kind": "lesson", "payload": {"chat": [{"q": "Missing answer"}]}}]},
    {"study_records": [{"id": "a", "kind": "session", "payload": {
        "questions": [{"question": "Why?"}], "answers": ["Because"], "grades": []}}]},
    {"study_records": [{"id": "a", "kind": "followup", "payload": {"quote": "hi", "turns": [None]}}]},
    {"studio_outputs": [{"id": "a", "type": "quiz", "content": ["Not a quiz"]}]},
    {"chat_messages": [{"id": "a", "role": "assistant", "citations": "Invalid"}]},
    {"notes": [{"id": "a", "citations": [{"source_id": "s", "n": "not a number"}]}]},
    {"study_records": [{"id": "a", "kind": "subchat", "payload": {"messages": [
        {"id": "q", "role": "user", "content": "Why?", "citations": [None]}]}}]},
])
async def test_bad_backup_fails_before_inserting(broken):
    with pytest.raises(HTTPException) as exc:
        await study.import_snapshot(study.Archive(format="verlium-3", notebook={}, **broken))
    assert exc.value.status_code == 422
