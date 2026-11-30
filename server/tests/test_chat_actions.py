"""Chat actions (2.0.0): tool settings, Studio and planner suggestions from tool calls. No database or network."""
import json

from verlium import chat_actions as ca
from verlium.routers.chat import ActionPatch, AskIn


def test_settings_defaults_and_cleaning():
    assert ca.clean_settings(None) == {"studio": "auto", "planner": "on"}
    assert ca.clean_settings({"studio": "off", "planner": "off"}) == {"studio": "off", "planner": "off"}
    assert ca.clean_settings({"studio": "always", "planner": 1}) == {"studio": "auto", "planner": "on"}


def test_tools_follow_settings():
    names = lambda tools: [t["function"]["name"] for t in tools]
    assert names(ca.tools_for({"studio": "auto", "planner": "on"}, True)) == ["suggest_studio", "suggest_tasks"]
    assert names(ca.tools_for({"studio": "off", "planner": "on"}, True)) == ["suggest_tasks"]
    # Studio needs sources to work from
    assert names(ca.tools_for({"studio": "auto", "planner": "off"}, False)) == []
    assert ca.tools_prompt([]) == ""
    assert "suggest_studio" in ca.tools_prompt([ca.STUDIO_TOOL])


def test_studio_action():
    a = ca.studio_action({"type": "quiz", "focus": "  eigenvalues\n and vectors ", "requested": True,
                          "reason": "for Friday's test"}, {"studio": "auto"})
    assert a["kind"] == "studio" and a["type"] == "quiz" and a["status"] == "proposed" and a["requested"]
    assert a["focus"] == "eigenvalues and vectors" and a["title"] == "Quiz"
    r = ca.studio_action({"type": "report", "focus": "x", "template": "nope", "requested": False}, {"studio": "auto"})
    assert r["options"] == {"template": "custom"}
    assert ca.studio_action({"type": "pdf", "focus": "x"}, {"studio": "auto"}) is None
    assert ca.studio_action({"type": "quiz", "focus": "x"}, {"studio": "off"}) is None


def test_tasks_action_dates_and_reminders():
    a = ca.tasks_action({"reason": "due Friday", "items": [
        {"title": "Hand in lab report 3", "kind": "assignment", "date": "2026-12-04", "time": "23:59",
         "remind_date": "2026-12-03", "remind_time": "20:00"},
        {"title": "Review chapter 3", "date": "2026-12-02"},
        {"title": "  "},
    ]}, "2026-11-30T10:00:00+08:00", {"nb1": "Calculus"}, "nb1")
    first, second = a["items"]
    assert len(a["items"]) == 2 and a["status"] == "proposed" and a["kind"] == "tasks"
    assert first["due_at"] == "2026-12-04T15:59:00Z" and first["remind_at"] == "2026-12-03T12:00:00Z"
    assert first["notebook_id"] == "nb1" and first["origin"] == "chat"
    assert second["due_at"] == "2026-12-02" and second["remind_at"] is None
    assert ca.tasks_action({"items": []}, None, {}, "nb1") is None


def test_tool_results_and_args():
    assert ca._args("not json") == {} and ca._args(json.dumps({"a": 1})) == {"a": 1}
    assert "isn't available" in ca.tool_result(None, "suggest_studio")
    shown = ca.tool_result({"kind": "studio", "type": "quiz"}, "suggest_studio")
    assert "Create" in shown and "only if they tap" in shown
    assert "2 item" in ca.tool_result({"kind": "tasks", "items": [{}, {}]}, "suggest_tasks")


def test_request_models():
    assert AskIn(question="hi", now="2026-11-30T10:00:00+08:00").now.endswith("+08:00")
    assert ActionPatch(status="accepted", output_id="o1").item_ids is None


def test_finder_conversation_and_request():
    from verlium.finder import _conversation
    from verlium.routers.sources import DiscoverIn

    c = _conversation([{"role": "user", "content": "linear algebra"}, {"role": "assistant", "content": "Found 5"}])
    assert c == "Student: linear algebra\nYou: Found 5"
    assert _conversation(None) == ""
    d = DiscoverIn(query="only videos", history=[{"role": "user", "content": "x"}], exclude=["https://a"])
    assert d.exclude == ["https://a"] and DiscoverIn(query="x").history == []
