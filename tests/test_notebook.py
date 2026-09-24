from __future__ import annotations

import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

from fastapi.testclient import TestClient

from app import ai, config, main
from app.store import NotebookStore


class NotebookPromptTests(unittest.TestCase):
    def test_general_chat_without_recording(self):
        prompt = ai.ask_prompt("Help me compare these ideas", "", "", "", False, [])
        self.assertIn("A lecture transcript is optional", prompt)
        self.assertNotIn("Answer a question about this recorded session", prompt)
        self.assertIn("general knowledge do not need citations", prompt)
        self.assertNotIn("image-generation tool", prompt)

    def test_inline_image_tool_is_only_advertised_when_enabled(self):
        prompt = ai.ask_prompt("Draw a graph", "", "", "", False, [],
                               inline_images_enabled=True)
        self.assertIn("image-generation tool", prompt)
        self.assertIn("does not create a saved Infographic material", prompt)

    def test_reasoning_variant_must_be_declared_by_model(self):
        with patch.object(ai, "opencode_models", return_value=[{
                "id": "provider/model", "reasoning_variants": ["low", "high"]}]):
            self.assertEqual(ai.supported_reasoning_variant("provider/model", "high"), "high")
            self.assertEqual(ai.supported_reasoning_variant("provider/model", "max"), "")

    def test_plain_markdown_answer_is_usable(self):
        with patch.object(ai, "_run_opencode", return_value=("A derivative is a rate of change.", [])):
            result = ai.run_ai(ai.ask_prompt("Help", "", "", "", False, []),
                               {"study_model": "test"}, {})
        self.assertEqual(result["answer_markdown"], "A derivative is a rate of change.")

    def test_source_text_cannot_change_required_output_schema(self):
        with patch.object(ai, "_run_opencode", return_value=('{"answer_markdown":"Explanation"}', [])):
            result = ai.run_ai('Explain the key "notes_markdown"', {"study_model": "test"}, {})
        self.assertEqual(result["answer_markdown"], "Explanation")
        with patch.object(ai, "_run_opencode", return_value=('{"notes_markdown":"Summary"}', [])):
            result = ai.run_ai('Summarize "answer_markdown"', {"study_model": "test"}, {}, output_field="notes_markdown")
        self.assertEqual(result["notes_markdown"], "Summary")

    def test_bad_json_shapes_report_useful_errors(self):
        for output in ('{"answer_markdown":[]}', '{"answer_markdown":""}', '[]', '{"bad":true}'):
            with self.subTest(output=output), patch.object(ai, "_run_opencode", return_value=(output, [])):
                with self.assertRaises(RuntimeError):
                    ai.run_ai(ai.ask_prompt("Help", "", "", "", False, []),
                              {"study_model": "test"}, {})

    def test_citation_validation_ignores_malformed_and_uninspected_urls(self):
        data = {"answer_markdown": "Hello [SRC-test-T1]", "citations": [None, "oops", {"id": "https://example.com"}]}
        result = ai.validate_citations(data, [{"id": "SRC-test-T1", "source_title": "Notes"}], [], ["https://example.com"])
        self.assertEqual([item["id"] for item in result], ["SRC-test-T1"])

    def test_invalid_inline_citations_are_not_exposed_as_evidence(self):
        text = "A fact [SRC-real-T1] [LECT-UNAVAILABLE] [https://uninspected.example]"
        cleaned = ai.cited_markdown(text, [{"id": "SRC-real-T1"}])
        self.assertIn("[SRC-real-T1]", cleaned)
        self.assertNotIn("UNAVAILABLE", cleaned)
        self.assertNotIn("uninspected.example", cleaned)

    def test_citation_url_must_itself_have_been_inspected(self):
        result = ai.validate_citations({"citations": [{"id": "https://inspected.example/", "url": "https://uninspected.example/"}]},
                                       [], ["https://inspected.example/"], [])
        self.assertEqual(result[0]["url"], "https://inspected.example/")

    def test_text_model_skips_image_attachment(self):
        with patch.object(ai, "opencode_models", return_value=[{"id": "test", "image_known": True, "image": False}]), patch.object(
                ai, "_run_opencode", return_value=('{"answer_markdown":"Hello"}', [])) as run:
            ai.run_ai(ai.ask_prompt("Help", "", "", "", False, []),
                      {"study_model": "test"}, {}, ["image.png"])
        self.assertEqual(run.call_args.args[4], [])
        self.assertIn("cannot view images", run.call_args.args[0])

    def test_provider_error_event_does_not_become_empty_json(self):
        process = MagicMock()
        process.stdout = io.StringIO(json.dumps({"type": "error", "error": {"data": {"message": "Provider unavailable"}}}) + "\n")
        process.wait.return_value = 0
        process.poll.return_value = 0
        with tempfile.TemporaryDirectory() as directory, patch.object(ai, "ROOT", Path(directory)), patch.object(
                ai.subprocess, "Popen", return_value=process):
            with self.assertRaisesRegex(RuntimeError, "Provider unavailable"):
                ai._run_opencode("Question", "test", [], False)
            self.assertFalse(list((Path(directory) / ".cache").glob("prompt-*.md")))

    def test_opencode_receives_supported_reasoning_variant(self):
        process = MagicMock()
        process.stdout = io.StringIO(json.dumps({
            "type": "text", "part": {"text": '{"answer_markdown":"Ready"}'}}) + "\n")
        process.wait.return_value = 0
        process.poll.return_value = 0
        with tempfile.TemporaryDirectory() as directory, patch.object(
                ai, "ROOT", Path(directory)), patch.object(
                ai.subprocess, "Popen", return_value=process) as popen:
            ai._run_opencode("Question", "provider/model", [], False, variant="high")
        command = popen.call_args.args[0]
        self.assertEqual(command[command.index("--variant") + 1], "high")


class NotebookEndpointTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.store = NotebookStore(Path(self.temp.name) / "notebooks")
        self.settings = config.SettingsStore(Path(self.temp.name) / "settings.json")
        self.patches = [patch.object(main, "notebook_store", self.store),
                        patch.object(main, "settings_store", self.settings),
                        patch.object(config, "settings_store", self.settings),
                        patch.object(main.notebook_indexer, "ensure_indexes"),
                        patch.object(main, "context_for", return_value=("", []))]
        for item in self.patches:
            item.start()
        self.notebook = self.store.create(self.settings.public())
        self.nid = self.notebook["id"]
        self.sid = self.notebook["active_session_id"]
        self.cid = self.notebook["active_chat_id"]
        self.path = f"/api/notebooks/{self.nid}/sessions/{self.sid}/chats/{self.cid}/ask"
        self.client = TestClient(main.app)

    def tearDown(self):
        self.client.close()
        main.NOTES_LOCKS.clear()
        for item in reversed(self.patches):
            item.stop()
        self.temp.cleanup()

    def test_chat_failure_then_success_keeps_application_alive(self):
        with patch.object(main, "run_ai", side_effect=RuntimeError("Provider failed")):
            response = self.client.post(self.path, json={"question": "Hi"})
        events = [json.loads(line) for line in response.text.splitlines()]
        self.assertEqual(response.status_code, 200)
        self.assertEqual(events[-1], {"type": "error", "message": "Provider failed"})
        with patch.object(main, "run_ai", return_value={"answer_markdown": "Hello!", "citations": []}):
            response = self.client.post(self.path, json={"question": "Hi"})
        events = [json.loads(line) for line in response.text.splitlines()]
        self.assertEqual(events[-1]["type"], "final")
        self.assertEqual(self.store.get_chat(self.nid, self.cid)["turns"][0]["answer_markdown"], "Hello!")

    def test_temporary_chat_not_persisted(self):
        with patch.object(main, "run_ai", return_value={"answer_markdown": "Hello"}):
            response = self.client.post(self.path.replace(self.cid, "temporary"), json={"question": "Hi"})
        self.assertEqual(json.loads(response.text.splitlines()[-1])["type"], "final")
        self.assertEqual(self.store.get_chat(self.nid, self.cid)["turns"], [])

    def test_chat_honors_and_records_explicit_empty_scope(self):
        trace = {"captured_source_ids": [], "captured_transcript_run_ids": [], "mode": "disabled"}
        with patch.object(main, "retrieve_context", return_value=("", [], trace)) as retrieve, patch.object(
                main, "run_ai", return_value={"answer_markdown": "General answer"}):
            response = self.client.post(self.path, json={
                "question": "Answer without notebook context",
                "source_ids": [], "transcript_run_ids": [],
            })
        event = json.loads(response.text.splitlines()[-1])
        self.assertEqual(event["type"], "final")
        self.assertEqual(retrieve.call_args.kwargs["source_ids"], [])
        self.assertEqual(retrieve.call_args.kwargs["transcript_run_ids"], [])
        turn = self.store.get_chat(self.nid, self.cid)["turns"][0]
        self.assertEqual(turn["source_snapshot"], {"source_ids": [], "transcript_run_ids": []})

    def test_chat_can_call_inline_image_generation(self):
        trace = {"captured_source_ids": [], "captured_transcript_run_ids": [], "mode": "disabled"}
        response = self.client.post("/api/settings/image", json={
            "notebook_id": self.nid, "image_enabled": True,
            "image_base_url": "https://images.example/v1",
            "image_model": "image-model", "image_api_key": "secret",
        })
        self.assertEqual(response.status_code, 200, response.text)
        self.client.patch(f"/api/notebooks/{self.nid}", json={
            "inline_chat_images_enabled": True})
        result = {"answer_markdown": "I created a visual summary.", "citations": [],
                  "image_generation": {"prompt": "Plot and explain the limit laws", "title": "Limit laws",
                                       "kind": "graph", "orientation": "portrait",
                                       "visual_style": "technical", "detail": "detailed"}}
        asset = {"id": "asset-id", "label": "Limit laws"}
        with patch.object(main, "retrieve_context", return_value=("", [], trace)), patch.object(
                main, "run_ai", return_value=result), patch.object(
                main, "generate_inline_image_asset", return_value=asset) as generate:
            response = self.client.post(self.path, json={"question": "Make an infographic"})
        event = json.loads(response.text.splitlines()[-1])
        self.assertEqual(event["turn"]["generated_image"], asset)
        self.assertEqual(generate.call_args.kwargs["size"], "1024x1536")
        self.assertIn("graph", generate.call_args.args[1])
        self.assertIn("technical", generate.call_args.args[1])
        self.assertEqual(self.store.get_metadata(self.nid)["artifacts"], [])

    def test_disabled_inline_images_are_not_generated(self):
        trace = {"captured_source_ids": [], "captured_transcript_run_ids": [], "mode": "disabled"}
        result = {"answer_markdown": "Text only", "citations": [],
                  "image_generation": {"prompt": "Draw this", "kind": "graph"}}
        with patch.object(main, "retrieve_context", return_value=("", [], trace)), patch.object(
                main, "run_ai", return_value=result) as run, patch.object(
                main, "generate_inline_image_asset") as generate:
            response = self.client.post(self.path, json={"question": "Draw a graph"})
        event = json.loads(response.text.splitlines()[-1])
        self.assertNotIn("generated_image", event["turn"])
        self.assertNotIn("image-generation tool", run.call_args.args[0])
        generate.assert_not_called()

    def test_active_chat_patch_is_persisted(self):
        other = self.store.create_chat(self.nid)
        response = self.client.patch(f"/api/notebooks/{self.nid}", json={"active_chat_id": self.cid})
        self.assertEqual(response.json()["active_chat_id"], self.cid)
        self.assertNotEqual(response.json()["active_chat_id"], other["id"])

    def test_new_recording_titles_are_unique(self):
        self.assertEqual(self.store.get_session(self.nid, self.sid)["title"], "New Recording")
        second = self.store.create_session(self.nid)
        third = self.store.create_session(self.nid)
        self.assertEqual(second["title"], "New Recording 1")
        self.assertEqual(third["title"], "New Recording 2")

    def test_frontend_cannot_read_outside_static_directory(self):
        response = self.client.get("/..%5Csettings.local.json")
        self.assertEqual(response.status_code, 404)

    def test_source_only_summary_preserves_new_transcript_chunks(self):
        self.store.append_source(self.nid, {"id": "source", "enabled": True})

        def generate(*args, **kwargs):
            session = self.store.get_session(self.nid, self.sid)
            session["transcript"].append({"text": "New speech", "start": 20, "end": 21})
            session["status"] = "recording"
            self.store.save_session(session)
            return {"notes_markdown": "## Overview\nA useful summary.", "title": "Study notes", "topic": "Learning"}

        with patch.object(main, "run_ai", side_effect=generate):
            response = self.client.post(f"/api/notebooks/{self.nid}/sessions/{self.sid}/refresh", json={})
        self.assertEqual(response.status_code, 200, response.text)
        saved = self.store.get_session(self.nid, self.sid)
        self.assertEqual(saved["transcript"][0]["text"], "New speech")
        self.assertEqual(saved["status"], "recording")
        self.assertIn("useful summary", saved["notes_markdown"])

    def test_clarification_passes_model_without_treating_it_as_image_paths(self):
        segments = [{"clock": "00:00", "speaker": "Speaker 1", "text": "Raw text"}]
        session = self.store.get_session(self.nid, self.sid)
        session.update(status="stopped", transcript=segments,
                       active_transcription_id="run-test",
                       transcription_runs=[{"id": "run-test", "segments": segments}])
        self.store.save_session(session)
        model = main.effective_settings(self.store.get_metadata(self.nid))["study_model"]
        with patch.object(main, "run_json", return_value={"segments": segments}) as run:
            response = self.client.post(
                f"/api/notebooks/{self.nid}/sessions/{self.sid}/clarified/generate",
                json={"source_ids": []})
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(run.call_args.kwargs["model"], model)
        self.assertNotIn("image_paths", run.call_args.kwargs)
        self.assertEqual(len(run.call_args.args), 3)

    def test_settings_never_return_secret(self):
        values = {**self.settings.public(), "embedding_api_key": "super-secret-key",
                   "embedding_enabled": True, "transcription_engine": "api",
                   "transcription_api_base_url": "https://example.com/v1",
                   "transcription_api_model": "my-transcriber",
                   "transcription_api_key": "transcription-secret"}
        response = self.client.put(f"/api/notebooks/{self.nid}/settings", json=values)
        self.assertEqual(response.status_code, 200, response.text)
        self.assertNotIn("super-secret-key", response.text)
        self.assertTrue(response.json()["embedding_api_key_set"])
        self.assertNotIn("super-secret-key", self.client.get(f"/api/notebooks/{self.nid}").text)
        self.assertNotIn("transcription-secret", response.text)
        self.assertNotIn("transcription-secret", self.client.get(f"/api/notebooks/{self.nid}").text)
        self.assertTrue(response.json()["transcription_api_key_set"])
        self.assertEqual(self.settings.effective(self.store.get_metadata(self.nid))["embedding_api_key"], "super-secret-key")

    def test_embedding_connection_uses_saved_notebook_key(self):
        values = {**self.settings.public(), "embedding_api_key": "stored-key"}
        self.client.put(f"/api/notebooks/{self.nid}/settings", json=values)
        with patch.object(main, "test_embeddings", return_value={"ok": True}) as test:
            response = self.client.post("/api/embeddings/test", json={"notebook_id": self.nid})
        self.assertEqual(response.status_code, 200)
        self.assertEqual(test.call_args.args[0]["embedding_api_key"], "stored-key")

    def test_cannot_discard_live_recording(self):
        main.LIVE_SESSIONS.add((self.nid, self.sid))
        try:
            response = self.client.post(f"/api/notebooks/{self.nid}/sessions/{self.sid}/discard")
            self.assertEqual(response.status_code, 409)
        finally:
            main.LIVE_SESSIONS.discard((self.nid, self.sid))

    def test_finish_keeps_result_visible_and_new_draft_available(self):
        session = self.store.get_session(self.nid, self.sid)
        session.update(status="stopped", transcript=[{"text": "Lecture", "start": 0, "end": 1}])
        self.store.save_session(session)
        with patch.object(main, "run_ai", return_value={"notes_markdown": "Summary"}), patch.object(
                main.notebook_indexer, "start_session"):
            response = self.client.post(f"/api/notebooks/{self.nid}/sessions/{self.sid}/finish")
        self.assertEqual(response.status_code, 200, response.text)
        payload = response.json()
        self.assertEqual(payload["notebook"]["active_session_id"], self.sid)
        self.assertEqual(payload["notebook"]["transcript"][0]["text"], "Lecture")
        self.assertNotEqual(payload["notebook"]["recording_session_id"], self.sid)

    def test_finish_does_not_generate_summary_implicitly(self):
        session = self.store.get_session(self.nid, self.sid)
        session.update(status="stopped", transcript=[{"text": "Lecture", "start": 0, "end": 1}])
        self.store.save_session(session)
        with patch.object(main, "generate_notes") as generate, patch.object(
                main.notebook_indexer, "start_session"):
            response = self.client.post(f"/api/notebooks/{self.nid}/sessions/{self.sid}/finish")
        self.assertEqual(response.status_code, 200, response.text)
        generate.assert_not_called()
        self.assertEqual(response.json()["notebook"]["notes_markdown"], "")

    def test_retranscription_cannot_restore_a_discarded_recording(self):
        audio = self.store.notebook_dir(self.nid) / "audio" / "test.wav"
        audio.touch()
        session = self.store.get_session(self.nid, self.sid)
        session.update(audio_file="audio/test.wav", status="stopped")
        self.store.save_session(session)

        def transcribe(*args):
            self.store.reset_session(self.nid, self.sid)
            return [{"text": "Obsolete", "start": 0, "end": 1}], "en", 1

        with patch.object(main.whisper_manager, "transcribe_file", side_effect=transcribe):
            response = self.client.post(f"/api/notebooks/{self.nid}/sessions/{self.sid}/retranscribe", json={})
        self.assertEqual(response.status_code, 409)
        self.assertEqual(self.store.get_session(self.nid, self.sid)["transcript"], [])

    def test_retranscribe_stopped_take_can_still_be_finished(self):
        audio = self.store.notebook_dir(self.nid) / "audio" / "test.wav"
        audio.touch()
        session = self.store.get_session(self.nid, self.sid)
        session.update(audio_file="audio/test.wav", status="stopped")
        self.store.save_session(session)
        with patch.object(main.whisper_manager, "transcribe_file", return_value=([{"text": "Speech", "start": 0, "end": 1}], "en", 1)), patch.object(
                main, "run_ai", return_value={"notes_markdown": "Summary"}), patch.object(main.notebook_indexer, "start_session"):
            response = self.client.post(f"/api/notebooks/{self.nid}/sessions/{self.sid}/retranscribe", json={"summarize": True})
            self.assertEqual(response.status_code, 200, response.text)
            self.assertEqual(response.json()["status"], "stopped")
            response = self.client.post(f"/api/notebooks/{self.nid}/sessions/{self.sid}/finish")
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.json()["notebook"]["status"], "complete")
        self.assertNotEqual(response.json()["new_session_id"], self.sid)

    def test_summary_cannot_replace_notes_after_transcript_changed(self):
        session = self.store.get_session(self.nid, self.sid)
        session["transcript"] = [{"text": "corrected"}]
        self.store.save_session(session)
        with self.assertRaisesRegex(RuntimeError, "transcript changed"):
            self.store.save_generated_notes(self.nid, self.sid, {"notes_markdown": "stale"}, True,
                                             [{"text": "old"}])


if __name__ == "__main__":
    unittest.main()
