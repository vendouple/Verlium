from __future__ import annotations

import asyncio
import json
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

from fastapi.testclient import TestClient

from app import artifacts, capabilities, config, embeddings, images, jobs, main, schema, sources
from app.jobs import JobStore, register_handler
from app.store import ConflictError, NotebookStore, migrate_legacy_notebooks


def wait_for_status(store: JobStore, notebook_id: str, job_id: str, timeout: float = 3.0) -> dict:
    deadline = time.time() + timeout
    job = store.get(notebook_id, job_id)
    while time.time() < deadline and job["status"] not in jobs.TERMINAL_STATUSES:
        time.sleep(0.02)
        job = store.get(notebook_id, job_id)
    return job


class SchemaMigrationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.store = NotebookStore(Path(self.temp.name) / "notebooks")
        notebook = self.store.create({})
        self.nid = notebook["id"]
        self.sid = notebook["active_session_id"]

    def tearDown(self):
        self.temp.cleanup()

    def _save_legacy_session(self, **overrides):
        session = self.store.get_session(self.nid, self.sid)
        for key in ("schema_version", "transcription_runs", "active_transcription_id"):
            session.pop(key, None)
        session.update(overrides)
        session_path = self.store.notebook_dir(self.nid) / "sessions" / f"{self.sid}.json"
        session_path.write_text(json.dumps(session), encoding="utf-8")

    def test_legacy_session_migration_is_deterministic(self):
        self._save_legacy_session(transcript=[{"text": "legacy", "start": 0, "end": 1}])
        first = self.store.get_session(self.nid, self.sid)
        second = self.store.get_session(self.nid, self.sid)
        self.assertEqual(first["active_transcription_id"], second["active_transcription_id"])
        self.assertEqual(first["active_transcription_id"], f"migrated-{self.sid}")
        self.assertEqual(first["schema_version"], schema.SESSION_SCHEMA)
        self.assertEqual([run["id"] for run in first["transcription_runs"]],
                         [f"migrated-{self.sid}"])

    def test_declared_active_transcription_id_is_preserved(self):
        self._save_legacy_session(transcript=[{"text": "legacy", "start": 0, "end": 1}],
                                  active_transcription_id="run-keep")
        session = self.store.get_session(self.nid, self.sid)
        self.assertEqual(session["active_transcription_id"], "run-keep")
        self.assertIn("run-keep", [run["id"] for run in session["transcription_runs"]])

    def test_workspace_sanitizes_tabs_and_clamps_ratio(self):
        notebook = self.store.get_metadata(self.nid)
        chat_id = notebook["active_chat_id"]
        workspace = self.store.patch_workspace(self.nid, {
            "groups": [{"id": "left", "tabs": [
                {"id": "tab-a", "type": "chat", "resource_id": chat_id},
                {"id": "tab-a", "type": "chat", "resource_id": chat_id},
                {"id": "tab-b", "type": "artifact"},
                {"id": "tab-c", "type": "nonsense"}], "active_tab_id": "tab-a"}],
            "split_ratio": 4.5,
        })
        self.assertEqual([tab["id"] for tab in workspace["groups"][0]["tabs"]], ["tab-a"])
        self.assertLessEqual(workspace["split_ratio"], schema.WORKSPACE_SPLIT_MAX)
        self.assertGreaterEqual(workspace["split_ratio"], schema.WORKSPACE_SPLIT_MIN)

    def test_workspace_conflict_is_reported(self):
        revision = self.store.get_metadata(self.nid).get("revision", 0)
        self.store.patch_workspace(self.nid, {"split_ratio": 0.5})
        with self.assertRaises(ConflictError):
            self.store.patch_workspace(self.nid, {"split_ratio": 0.7},
                                       expected_revision=revision - 1 if revision else -1)

    def test_studio_state_is_validated_and_persisted(self):
        saved = self.store.patch_notebook(self.nid, {"studio_state": {
            "active_builder": "quiz", "saved_open": True,
            "drafts": {"quiz": {"instruction": "Limits"}, "unknown": {"bad": True}},
        }})
        self.assertEqual(saved["studio_state"]["active_builder"], "quiz")
        self.assertTrue(saved["studio_state"]["saved_open"])
        self.assertEqual(set(saved["studio_state"]["drafts"]), {"quiz"})

    def test_studio_state_drops_unknown_builder(self):
        saved = self.store.patch_notebook(self.nid, {
            "studio_state": {"active_builder": "not-an-app", "drafts": "invalid"}})
        self.assertEqual(saved["studio_state"], schema.default_studio_state())


class StorageRootMigrationTests(unittest.TestCase):
    def test_migrates_rewrites_paths_and_is_idempotent(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            legacy = root / "Transcripts"
            target = root / "Notebooks"
            store = NotebookStore(legacy)
            notebook = store.create({})
            notebook_id = notebook["id"]
            copied = store.notebook_dir(notebook_id) / "sources" / "notes.txt"
            copied.write_text("limits", encoding="utf-8")
            metadata = store.get_metadata(notebook_id)
            metadata["sources"] = [{"id": "source-1", "kind": "text", "title": "Notes",
                                    "path": str(copied), "enabled": True}]
            store.save_notebook(metadata)

            result = migrate_legacy_notebooks(legacy, target)
            self.assertEqual(result["migrated"], [notebook_id])
            migrated = NotebookStore(target).get_metadata(notebook_id)
            self.assertTrue(Path(migrated["sources"][0]["path"]).is_relative_to(target))
            self.assertTrue(Path(migrated["sources"][0]["path"]).exists())
            self.assertFalse((legacy / notebook_id).exists())
            self.assertTrue(list((legacy / ".migrated").glob(f"{notebook_id}-*")))
            self.assertEqual(migrate_legacy_notebooks(legacy, target)["migrated"], [])

    def test_conflicting_notebooks_are_preserved(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            legacy = root / "Transcripts"
            target = root / "Notebooks"
            old_store = NotebookStore(legacy)
            notebook = old_store.create({})
            notebook_id = notebook["id"]
            new_store = NotebookStore(target)
            target_dir = new_store.notebook_dir(notebook_id)
            target_dir.mkdir(parents=True)
            changed = old_store.get_metadata(notebook_id)
            changed["title"] = "Different canonical copy"
            (target_dir / "notebook.json").write_text(json.dumps(changed), encoding="utf-8")
            (target_dir / "sessions").mkdir()
            (target_dir / "chats").mkdir()
            for summary in changed["sessions"]:
                source = old_store.session_path(notebook_id, summary["id"])
                (target_dir / "sessions" / source.name).write_bytes(source.read_bytes())
            for summary in changed["chats"]:
                source = old_store.chat_path(notebook_id, summary["id"])
                (target_dir / "chats" / source.name).write_bytes(source.read_bytes())

            result = migrate_legacy_notebooks(legacy, target)
            self.assertEqual(result["conflicts"], [notebook_id])
            self.assertTrue((legacy / notebook_id / "notebook.json").exists())
            self.assertTrue((target / notebook_id / "notebook.json").exists())
            self.assertTrue((target / ".migration-report.json").exists())

    def test_stale_stage_is_replaced_and_invalid_source_is_preserved(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            legacy = root / "Transcripts"
            target = root / "Notebooks"
            store = NotebookStore(legacy)
            notebook = store.create({})
            notebook_id = notebook["id"]
            stage = target / f".migration-{notebook_id}"
            stage.mkdir(parents=True)
            (stage / "partial.txt").write_text("interrupted", encoding="utf-8")

            result = migrate_legacy_notebooks(legacy, target)
            self.assertEqual(result["migrated"], [notebook_id])
            self.assertFalse(stage.exists())

            broken = store.create({})
            broken_id = broken["id"]
            store.session_path(broken_id, broken["active_session_id"]).unlink()
            result = migrate_legacy_notebooks(legacy, target)
            self.assertEqual(result["errors"][0]["notebook_id"], broken_id)
            self.assertTrue((legacy / broken_id / "notebook.json").exists())
            self.assertFalse((target / broken_id).exists())

    def test_duplicate_rewrites_notebook_identity_and_absolute_paths(self):
        with tempfile.TemporaryDirectory() as directory:
            store = NotebookStore(Path(directory) / "Notebooks")
            original = store.create({})
            original_id = original["id"]
            source_path = store.notebook_dir(original_id) / "sources" / "notes.txt"
            source_path.write_text("derivatives", encoding="utf-8")
            metadata = store.get_metadata(original_id)
            metadata["title"] = "Calculus"
            metadata["sources"] = [{"id": "source-1", "kind": "text", "title": "Notes",
                                    "path": str(source_path), "enabled": True}]
            store.save_notebook(metadata)

            duplicate = store.duplicate(original_id)
            duplicate_id = duplicate["id"]
            self.assertNotEqual(duplicate_id, original_id)
            self.assertEqual(duplicate["title"], "Calculus copy")
            self.assertEqual(duplicate["active_session"]["notebook_id"], duplicate_id)
            copied_path = Path(duplicate["sources"][0]["path"])
            self.assertTrue(copied_path.is_relative_to(store.notebook_dir(duplicate_id)))
            self.assertEqual(copied_path.read_text(encoding="utf-8"), "derivatives")


class JobStoreTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name) / "notebooks"
        self.store = NotebookStore(self.root)
        self.jobs = JobStore(self.root)
        notebook = self.store.create({"embedding_enabled": False})
        self.nid = notebook["id"]
        self.sid = notebook["active_session_id"]

    def tearDown(self):
        for kind in ("phase0test", "phase0index"):
            jobs.HANDLERS.pop(kind, None)
        self.temp.cleanup()

    def test_registered_handler_runs_and_records_success(self):
        register_handler("phase0test", lambda nid, jid, job: self.jobs.update(
            nid, jid, status="succeeded", progress=100))
        job = self.jobs.create(self.nid, "phase0test", "target")
        finished = wait_for_status(self.jobs, self.nid, job["id"])
        self.assertEqual(finished["status"], "succeeded")
        self.assertEqual(finished["progress"], 100)

    def test_idempotency_key_reuses_job(self):
        first = self.jobs.create(self.nid, "phase0test", "target", idempotency_key="key-1", run=False)
        second = self.jobs.create(self.nid, "phase0test", "target", idempotency_key="key-1", run=False)
        self.assertEqual(first["id"], second["id"])
        self.assertEqual(len(self.jobs.list(self.nid)), 1)

    def test_reconcile_startup_interrupts_and_resumes_index_jobs(self):
        original = jobs.HANDLERS.get("index")
        register_handler("index", lambda nid, jid, job: self.jobs.update(
            nid, jid, status="succeeded"))
        try:
            job = self.jobs.create(self.nid, "index", "source:x", run=False)
            self.jobs.update(self.nid, job["id"], status="running")
            counts = self.jobs.reconcile_startup(self.store)
            self.assertEqual(counts["interrupted"], 1)
            self.assertEqual(counts["resumed"], 1)
            finished = wait_for_status(self.jobs, self.nid, job["id"])
            self.assertEqual(finished["status"], "succeeded")
            self.assertGreaterEqual(finished["attempt"], 2)
        finally:
            if original is not None:
                jobs.HANDLERS["index"] = original
            else:
                jobs.HANDLERS.pop("index", None)

    def test_reconcile_recovers_recording_session(self):
        session = self.store.get_session(self.nid, self.sid)
        session.update(status="recording", audio_file="audio/a.wav")
        self.store.save_session(session)
        notebook = self.store.get_metadata(self.nid)
        notebook["recording_session_id"] = self.sid
        self.store.save_notebook(notebook)
        self.assertEqual(self.jobs.reconcile_recording_sessions(self.store), 1)
        recovered = self.store.get_session(self.nid, self.sid)
        self.assertEqual(recovered["status"], "draft")
        self.assertTrue(recovered["recovery"]["audio_available"])
        self.assertEqual(self.store.get_metadata(self.nid)["recording_session_id"], "")


class EmbeddingConfigTests(unittest.TestCase):
    def test_malformed_url_is_reported_without_silent_rewrite(self):
        message = embeddings.settings_error({
            "embedding_enabled": True,
            "embedding_base_url": "ttps://gen.pollinations.ai/v1/embeddings",
            "embedding_model": "openai/text-embedding-3-small",
        })
        self.assertIn("ttps", message)
        self.assertIn("https://", message)
        self.assertNotEqual(message, "", "malformed URL must produce a specific error")

    def test_valid_url_and_model_are_accepted(self):
        self.assertEqual(embeddings.settings_error({
            "embedding_enabled": True,
            "embedding_base_url": "https://gen.pollinations.ai/v1/embeddings",
            "embedding_model": "openai/text-embedding-3-small",
        }), "")

    def test_disabled_embedding_ignores_unset_url(self):
        self.assertEqual(embeddings.settings_error({"embedding_enabled": False}), "")


class ImageSettingsTests(unittest.TestCase):
    def test_secret_never_returned_from_public_settings(self):
        with tempfile.TemporaryDirectory() as directory:
            settings = config.SettingsStore(Path(directory) / "settings.json")
            public = settings.update({
                "image_enabled": True,
                "image_base_url": "https://images.example/v1",
                "image_model": "some-image-model",
                "image_api_key": "super-secret-image-key",
            })
            self.assertNotIn("super-secret-image-key", json.dumps(public))
            self.assertTrue(public["image_api_key_set"])
            self.assertEqual(settings.effective({})["image_api_key"], "super-secret-image-key")


class ScopeAndTraceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.store = NotebookStore(Path(self.temp.name) / "notebooks")
        self.patches = [patch.object(sources, "notebook_store", self.store)]
        for item in self.patches:
            item.start()
        notebook = self.store.create({"embedding_enabled": False})
        self.nid = notebook["id"]
        self.sid = notebook["active_session_id"]

    def tearDown(self):
        for item in reversed(self.patches):
            item.stop()
        self.temp.cleanup()

    def test_explicit_empty_selection_returns_no_context(self):
        notebook = self.store.get_metadata(self.nid)
        context, citations, trace = sources.retrieve_context(
            notebook, None, "what is a derivative", source_ids=[], transcript_run_ids=[])
        self.assertEqual(context, "")
        self.assertEqual(citations, [])
        self.assertEqual(trace["candidates"], [])
        self.assertEqual(trace["excerpts"], [])

    def test_deleted_source_ids_are_reported_as_warnings(self):
        self.store.append_source(self.nid, {"id": "source-1", "title": "Notes", "enabled": True})
        sources.remove_source(self.nid, "source-1")
        notebook = self.store.get_metadata(self.nid)
        _, _, warnings = sources.resolve_scope(notebook, ["source-1"], None)
        self.assertTrue(any("source-1" in warning for warning in warnings),
                        f"expected deleted-source warning, got {warnings}")

    def test_search_test_without_embeddings_reports_disabled_mode(self):
        notebook = self.store.get_metadata(self.nid)
        result = sources.search_test(notebook, "derivative")
        self.assertEqual(result["mode"], "disabled")
        self.assertTrue(all(not item["embedded"] for item in result["candidates"]))


class PlatformEndpointTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name) / "notebooks"
        self.store = NotebookStore(self.root)
        self.settings = config.SettingsStore(Path(self.temp.name) / "settings.json")
        self.jobs = JobStore(self.root)
        self.capabilities = capabilities.CapabilityStore(Path(self.temp.name) / "capabilities.json")
        self.patches = [
            patch.object(main, "notebook_store", self.store),
            patch.object(main, "settings_store", self.settings),
            patch.object(main, "jobs_store", self.jobs),
            patch.object(main, "artifact_store", artifacts.artifact_store),
            patch.object(main, "capability_store", self.capabilities),
            patch.object(artifacts, "notebook_store", self.store),
            patch.object(sources, "notebook_store", self.store),
            patch.object(config, "settings_store", self.settings),
            patch.dict(jobs.HANDLERS, {"artifact": lambda *args: None,
                                       "image": lambda *args: None}),
        ]
        for item in self.patches:
            item.start()
        notebook = self.store.create(self.settings.public())
        self.nid = notebook["id"]
        self.sid = notebook["active_session_id"]
        self.cid = notebook["active_chat_id"]
        self.client = TestClient(main.app)

    def tearDown(self):
        self.client.close()
        for item in reversed(self.patches):
            item.stop()
        self.temp.cleanup()

    def test_workspace_roundtrip_and_stale_revision_conflict(self):
        response = self.client.get(f"/api/notebooks/{self.nid}/workspace")
        self.assertEqual(response.status_code, 200, response.text)
        revision = self.store.get_metadata(self.nid).get("revision", 0)
        payload = {"groups": [{"id": "left", "tabs": [
            {"id": "chat-tab", "type": "chat", "resource_id": self.cid}],
            "active_tab_id": "chat-tab"}], "split_ratio": 0.6,
                   "expected_revision": revision}
        response = self.client.patch(f"/api/notebooks/{self.nid}/workspace", json=payload)
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.json()["groups"][0]["active_tab_id"], "chat-tab")
        stale = {**payload, "split_ratio": 0.9}
        response = self.client.patch(f"/api/notebooks/{self.nid}/workspace", json=stale)
        self.assertEqual(response.status_code, 409, response.text)

    def test_temporary_chat_enter_and_exit(self):
        response = self.client.post(f"/api/notebooks/{self.nid}/chats/temporary/enter")
        self.assertEqual(response.status_code, 200, response.text)
        chats = self.store.get_metadata(self.nid)["chats"]
        self.assertNotIn(self.cid, [chat["id"] for chat in chats])
        response = self.client.post(f"/api/notebooks/{self.nid}/chats/temporary/exit")
        self.assertEqual(response.status_code, 200, response.text)

    def test_image_settings_roundtrip_redacts_secret(self):
        response = self.client.post("/api/settings/image", json={
            "image_enabled": True,
            "image_base_url": "https://images.example/v1",
            "image_model": "some-image-model",
            "image_api_key": "super-secret-image-key",
        })
        self.assertEqual(response.status_code, 200, response.text)
        self.assertNotIn("super-secret-image-key", response.text)
        self.assertTrue(response.json()["image_api_key_set"])

    def test_image_settings_can_be_scoped_to_notebook(self):
        response = self.client.post("/api/settings/image", json={
            "notebook_id": self.nid,
            "image_enabled": True,
            "image_base_url": "https://notebook-images.example/v1",
            "image_model": "notebook-image-model",
            "image_api_key": "notebook-image-secret",
        })
        self.assertEqual(response.status_code, 200, response.text)
        self.assertNotIn("notebook-image-secret", response.text)
        notebook = self.store.get_metadata(self.nid)
        self.assertEqual(notebook["config"]["image_model"], "notebook-image-model")
        self.assertEqual(main.effective_settings(notebook)["image_api_key"],
                         "notebook-image-secret")

    def test_infographic_request_captures_sources_and_options(self):
        response = self.client.post("/api/settings/image", json={
            "notebook_id": self.nid, "image_enabled": True,
            "image_base_url": "https://images.example/v1",
            "image_model": "image-model", "image_api_key": "secret",
        })
        self.assertEqual(response.status_code, 200, response.text)
        snapshot = {"source_ids": ["source-1"], "transcript_run_ids": [], "excerpts": [],
                    "content_hashes": {}, "captured_at": "now"}
        with patch.object(main, "capture_source_snapshot", return_value=snapshot) as capture:
            response = self.client.post(f"/api/notebooks/{self.nid}/images", json={
                "prompt": "Explain derivatives", "orientation": "portrait", "size": "1024x1536",
                "visual_style": "technical", "detail": "detailed",
                "source_ids": ["source-1"], "transcript_run_ids": [],
            })
        self.assertEqual(response.status_code, 200, response.text)
        capture.assert_called_once()
        self.assertEqual(capture.call_args.args[1], ["source-1"])
        family_id = response.json()["family"]["family_id"]
        family = artifacts.artifact_store.get_family(self.nid, family_id)
        self.assertEqual(family["options"]["size"], "1024x1536")
        revision = artifacts.artifact_store.list_revisions(self.nid, family_id)[0]
        self.assertEqual(revision["source_snapshot"]["source_ids"], ["source-1"])
        self.assertIn("technical", family["options"]["prompt"])

    def test_infographic_uses_shared_apps_model_to_prepare_image_prompt(self):
        notebook = self.store.get_metadata(self.nid)
        public = self.settings.update_notebook(self.nid, notebook.get("config", {}), {
            "apps_model": "provider/reasoner", "apps_reasoning_effort": "high",
            "image_enabled": True, "image_base_url": "https://images.example/v1",
            "image_model": "image-model", "image_api_key": "secret",
        })
        self.store.patch_notebook(self.nid, {"config": public})
        options = {"prompt": "Explain derivatives", "size": "1024x1024", "title": "Derivatives"}
        family = artifacts.artifact_store.create_family(
            self.nid, "image", options, {"excerpts": []}, title="Derivatives")
        revision = artifacts.artifact_store.create_revision(
            self.nid, family, {"excerpts": []}, options)
        job = self.jobs.create(self.nid, "image", family["family_id"], {
            "revision_id": revision["id"]}, run=False)
        rendered = {"bytes": b"png", "mime": "image/png", "width": 10, "height": 10,
                    "model": "image-model", "size": "1024x1024", "revised_prompt": ""}
        asset = {"id": "asset-id", "label": "Generated infographic"}
        with patch.object(artifacts.ai, "supported_reasoning_variant", return_value="high"), patch.object(
                artifacts.ai, "run_json", return_value={"prompt": "Prepared visual prompt"}) as prepare, patch.object(
                images, "request_image", return_value=rendered) as request, patch.object(
                images, "store_asset", return_value=asset), patch.object(jobs, "jobs_store", self.jobs):
            artifacts.run_image_job(self.nid, job["id"], job)
        self.assertEqual(prepare.call_args.args[3], "provider/reasoner")
        self.assertEqual(prepare.call_args.kwargs["variant"], "high")
        self.assertEqual(request.call_args.args[1], "Prepared visual prompt")
        saved = artifacts.artifact_store.get_revision(self.nid, family["family_id"], revision["id"])
        self.assertEqual(saved["model"], "provider/reasoner")
        self.assertEqual(saved["reasoning_effort"], "high")

    def test_artifact_create_list_and_patch(self):
        response = self.client.post(f"/api/notebooks/{self.nid}/artifacts", json={
            "kind": "study_guide", "options": {}, "title": "Derivatives guide",
            "instruction": "Focus on rules",
        })
        self.assertEqual(response.status_code, 200, response.text)
        family_id = response.json()["family"]["family_id"]
        self.assertEqual(response.json()["job"]["kind"], "artifact")
        listed = self.client.get(f"/api/notebooks/{self.nid}/artifacts").json()
        self.assertEqual([item["id"] for item in listed], [family_id])
        patched = self.client.patch(f"/api/notebooks/{self.nid}/artifacts/{family_id}",
                                    json={"title": "Renamed"})
        self.assertEqual(patched.json()["title"], "Renamed")
        self.assertFalse(patched.json()["title_is_auto"])
        self.assertEqual(self.client.delete(
            f"/api/notebooks/{self.nid}/artifacts/{family_id}").status_code, 200)

    def test_last_artifact_revision_is_not_deleted_on_rejection(self):
        family = artifacts.artifact_store.create_family(self.nid, "flashcards", {}, {}, title="Cards")
        revision = artifacts.artifact_store.create_revision(self.nid, family, {}, {})
        response = self.client.delete(
            f"/api/notebooks/{self.nid}/artifacts/{family['family_id']}/revisions/{revision['id']}")
        self.assertEqual(response.status_code, 400, response.text)
        self.assertTrue(artifacts.artifact_store.revision_path(
            self.nid, family["family_id"], revision["id"]).exists())

    def test_running_artifact_revision_must_be_cancelled_before_deletion(self):
        family = artifacts.artifact_store.create_family(self.nid, "flashcards", {}, {}, title="Cards")
        first = artifacts.artifact_store.create_revision(self.nid, family, {}, {})
        family = artifacts.artifact_store.get_family(self.nid, family["family_id"])
        second = artifacts.artifact_store.create_revision(self.nid, family, {}, {})
        job = self.jobs.create(self.nid, "artifact", family["family_id"], {
            "family_id": family["family_id"], "revision_id": second["id"]}, run=False)
        response = self.client.delete(
            f"/api/notebooks/{self.nid}/artifacts/{family['family_id']}/revisions/{second['id']}")
        self.assertEqual(response.status_code, 409, response.text)
        self.assertTrue(artifacts.artifact_store.revision_path(
            self.nid, family["family_id"], second["id"]).exists())
        self.assertTrue(artifacts.artifact_store.revision_path(
            self.nid, family["family_id"], first["id"]).exists())
        cancelled = self.client.post(f"/api/notebooks/{self.nid}/jobs/{job['id']}/cancel")
        self.assertEqual(cancelled.status_code, 200, cancelled.text)
        self.assertTrue(cancelled.json()["cancel_requested"])

    def test_artifact_handler_marks_job_succeeded(self):
        family = artifacts.artifact_store.create_family(
            self.nid, "study_guide", artifacts.normalize_options("study_guide", {}), {},
            title="Guide")
        revision = artifacts.artifact_store.create_revision(
            self.nid, family, {}, artifacts.normalize_options("study_guide", {}))
        job = self.jobs.create(self.nid, "artifact", family["family_id"], {
            "family_id": family["family_id"], "revision_id": revision["id"]}, run=False)
        payload = {"version": 1, "title": "Guide", "overview": "Overview",
                   "learning_objectives": [], "concept_map": {"summary": "", "concepts": []},
                   "core_concepts": [], "formula_sheet": [], "worked_examples": [],
                   "common_mistakes": [], "recall_checks": [], "mastery_checklist": [],
                   "next_actions": []}
        with patch.object(artifacts.ai, "run_json", return_value=payload), patch.object(
                jobs, "jobs_store", self.jobs):
            artifacts.run_artifact_job(self.nid, job["id"], job)
        self.assertEqual(self.jobs.get(self.nid, job["id"])["status"], "succeeded")

    def test_quiz_attempt_flow(self):
        family = artifacts.artifact_store.create_family(self.nid, "quiz", {}, {}, title="Quiz")
        revision = artifacts.artifact_store.create_revision(self.nid, family, {}, {})
        revision.update({"status": "ready", "content": {"questions": [
            {"id": "q1", "type": "multiple_choice", "prompt": "2 + 2?",
             "choices": [{"id": "a", "text": "4"}, {"id": "b", "text": "5"}],
             "correct_choices": ["a"]},
            {"id": "q2", "type": "short_answer", "prompt": "Explain the limit definition."},
        ]}})
        artifacts.artifact_store.save_revision(self.nid, revision)
        artifacts.artifact_store.publish_revision(self.nid, family["family_id"], revision["id"])
        base = (f"/api/notebooks/{self.nid}/artifacts/{family['family_id']}"
                f"/revisions/{revision['id']}")
        attempt = self.client.post(f"{base}/attempts").json()
        response = self.client.post(f"{base}/attempts/{attempt['id']}/submit", json={
            "answers": {"q1": {"choices": ["a"]}, "q2": {"text": "A limit."}}})
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.json()["deterministic_correct"], 1)
        self.assertEqual(response.json()["pending_marking"], 1)

    def test_quiz_model_choices_are_normalized_before_publish(self):
        content = artifacts.parse_content("quiz", {
            "version": 1,
            "difficulty": "medium",
            "questions": [
                {"type": "multiple_choice", "prompt": "2 + 2?",
                 "options": ["3", "4", "5", "6"], "correct_answer": 1},
                {"type": "short_answer", "prompt": "Explain a limit.",
                 "rubric": ["Describes nearby behavior"]},
            ],
        })
        content = artifacts.ensure_ids("quiz", content)
        self.assertEqual(content["questions"][0]["choices"][1],
                         {"id": "q1c2", "text": "4"})
        self.assertEqual(content["questions"][0]["correct_choices"], ["q1c2"])
        self.assertEqual(content["questions"][1]["choices"], [])

    def test_pptx_export_returns_powerpoint_bytes(self):
        family = artifacts.artifact_store.create_family(self.nid, "slide_deck", {}, {}, title="Deck")
        revision = artifacts.artifact_store.create_revision(self.nid, family, {}, {})
        revision.update({"status": "ready", "content": {"slides": [
            {"title": "Limits", "bullets": ["Approach from both sides"]},
        ]}})
        artifacts.artifact_store.save_revision(self.nid, revision)
        artifacts.artifact_store.publish_revision(self.nid, family["family_id"], revision["id"])
        response = self.client.get(
            f"/api/notebooks/{self.nid}/artifacts/{family['family_id']}"
            f"/revisions/{revision['id']}/export.pptx")
        self.assertEqual(response.status_code, 200, response.text)
        self.assertTrue(response.content.startswith(b"PK"))

    def test_asset_route_rejects_unknown_ids(self):
        self.assertEqual(self.client.get(
            f"/api/notebooks/{self.nid}/assets/not-a-real-id").status_code, 404)

    def test_vision_capability_merge_prefers_probe_and_keeps_it_on_error(self):
        models = [{"id": "vision-model", "image_known": True, "image": False}]
        merged = self.capabilities.merge_models(models)
        self.assertEqual(merged[0]["vision_input"], "unsupported")
        self.assertEqual(merged[0]["vision_source"], "declared")
        self.capabilities.record_probe("vision-model", "vision_input", "supported")
        merged = self.capabilities.merge_models(models)
        self.assertEqual(merged[0]["vision_input"], "supported")
        self.assertEqual(merged[0]["vision_source"], "probed")
        self.assertTrue(merged[0]["image"])
        self.capabilities.record_probe_error("vision-model", "vision_input", "timeout")
        merged = self.capabilities.merge_models(models)
        self.assertEqual(merged[0]["vision_input"], "supported")
        self.assertEqual(merged[0]["vision_probe_error"], "timeout")

    def test_luna_capability_evidence_uses_exact_model_identifier(self):
        model_id = "pollinations/gpt-5.6-luna"
        self.capabilities.record_probe(model_id, "vision_input", "supported")
        reloaded = capabilities.CapabilityStore(self.capabilities.path)
        merged = reloaded.merge_models([
            {"id": model_id, "image_known": False, "image": False},
            {"id": "pollinations/gpt-5.6-sol", "image_known": False, "image": False},
        ])
        self.assertEqual(merged[0]["vision_input"], "supported")
        self.assertEqual(merged[0]["vision_source"], "probed")
        self.assertEqual(merged[1]["vision_input"], "untested")


class TranscriptLifecycleTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name) / "notebooks"
        self.store = NotebookStore(self.root)
        self.settings = config.SettingsStore(Path(self.temp.name) / "settings.json")
        self.jobs = JobStore(self.root)

        class QuietIndexer:
            def start_session(self, *args, **kwargs):
                return None

        self.patches = [
            patch.object(main, "notebook_store", self.store),
            patch.object(main, "settings_store", self.settings),
            patch.object(main, "jobs_store", self.jobs),
            patch.object(main, "notebook_indexer", QuietIndexer()),
            patch.object(config, "settings_store", self.settings),
            patch.dict(jobs.HANDLERS, {"retranscription": lambda *args: None}),
        ]
        for item in self.patches:
            item.start()
        notebook = self.store.create(self.settings.public())
        self.nid = notebook["id"]
        self.sid = notebook["active_session_id"]
        self.client = TestClient(main.app)
        audio = self.store.notebook_dir(self.nid) / "audio" / "raw.wav"
        audio.parent.mkdir(parents=True, exist_ok=True)
        audio.write_bytes(b"RIFF0000WAVE")
        session = self.store.get_session(self.nid, self.sid)
        session.update({
            "status": "complete", "audio_file": "audio/raw.wav", "notes_markdown": "keep me",
            "raw_transcript": [{"id": "s0", "clock": "00:00", "speaker": "Speaker 1", "text": "Zero"}],
            "transcription_runs": [
                {"id": "run-old", "created_at": "2026-01-01T00:00:00Z", "model": "base", "kind": "live",
                 "segments": [{"id": "s1", "clock": "00:01", "speaker": "Speaker 1", "text": "First"}]},
                {"id": "run-new", "created_at": "2026-01-02T00:00:00Z", "model": "small",
                 "kind": "full-audio-retranscription",
                 "segments": [{"id": "s2", "clock": "00:02", "speaker": "Speaker 1", "text": "Second"}]},
            ],
        })
        session["active_transcription_id"] = "run-new"
        session["transcript"] = list(session["transcription_runs"][1]["segments"])
        self.store.save_session(session)

    def tearDown(self):
        for item in reversed(self.patches):
            item.stop()
        self.temp.cleanup()

    def test_list_and_promote_runs_keeps_history(self):
        listed = self.client.get(
            f"/api/notebooks/{self.nid}/sessions/{self.sid}/transcriptions")
        self.assertEqual(listed.status_code, 200, listed.text)
        runs = listed.json()
        self.assertEqual([run["id"] for run in runs], ["run-old", "run-new"])
        self.assertTrue(runs[1]["active"])
        promoted = self.client.post(
            f"/api/notebooks/{self.nid}/sessions/{self.sid}/transcriptions/run-old/promote")
        self.assertEqual(promoted.status_code, 200, promoted.text)
        notebook = promoted.json()
        self.assertEqual(notebook["active_transcription_id"], "run-old")
        self.assertEqual(notebook["transcript"][0]["text"], "First")
        self.assertEqual(len(notebook["transcription_runs"]), 2)

    def test_active_run_cannot_be_deleted_but_older_run_can(self):
        blocked = self.client.delete(
            f"/api/notebooks/{self.nid}/sessions/{self.sid}/transcriptions/run-new")
        self.assertEqual(blocked.status_code, 400)
        deleted = self.client.delete(
            f"/api/notebooks/{self.nid}/sessions/{self.sid}/transcriptions/run-old")
        self.assertEqual(deleted.status_code, 200, deleted.text)
        self.assertEqual([run["id"] for run in deleted.json()["transcription_runs"]], ["run-new"])

    def test_clarified_revision_conflict_and_stale_marking(self):
        endpoint = f"/api/notebooks/{self.nid}/sessions/{self.sid}/clarified"
        first = self.client.patch(endpoint, json={
            "segments": [{"clock": "00:02", "speaker": "Speaker 1", "text": "Cleaned second"}],
            "based_on_run_id": "run-new", "expected_revision": 0})
        self.assertEqual(first.status_code, 200, first.text)
        clarified = first.json()["clarified_transcript"]
        self.assertEqual(clarified["revision"], 1)
        self.assertFalse(clarified["stale"])
        conflict = self.client.patch(endpoint, json={"segments": [], "expected_revision": 0})
        self.assertEqual(conflict.status_code, 409)
        promoted = self.client.post(
            f"/api/notebooks/{self.nid}/sessions/{self.sid}/transcriptions/run-old/promote").json()
        self.assertTrue(promoted["clarified_transcript"]["stale"])
        self.assertEqual(promoted["clarified_transcript"]["segments"][0]["text"], "Cleaned second")

    def test_re_summarize_does_not_run_whisper(self):
        async def fake_notes(notebook_id, session_id, section="", live=False):
            return {"notes_markdown": "plain", "citations": [], "topic": "topic"}

        def explode(*args, **kwargs):
            raise AssertionError("re-summarize must not transcribe audio")

        with patch.object(main, "generate_notes", fake_notes), \
                patch.object(main.whisper_manager, "transcribe_file", explode):
            response = self.client.post(
                f"/api/notebooks/{self.nid}/sessions/{self.sid}/refresh", json={"final": True})
        self.assertEqual(response.status_code, 200, response.text)

    def test_retranscription_job_keeps_runs_and_notes(self):
        created = self.client.post(
            f"/api/notebooks/{self.nid}/sessions/{self.sid}/retranscriptions",
            json={"language": "en"})
        self.assertEqual(created.status_code, 200, created.text)
        job = created.json()["job"]
        self.assertEqual(job["kind"], "retranscription")
        self.assertEqual(job["target_id"], self.sid)

        def fake_transcribe(path, model, language, progress=None):
            if progress:
                progress(0.5)
            return ([{"id": "s3", "clock": "00:03", "speaker": "Speaker 1", "text": "Third"}], "en", 0.91)

        class FakeIndexer:
            def start_session(self, *args, **kwargs):
                return None

        with patch.object(main.whisper_manager, "transcribe_file", fake_transcribe), \
                patch.object(main, "notebook_indexer", FakeIndexer()), \
                patch.object(main, "generate_notes",
                             new=lambda *args, **kwargs: (_ for _ in ()).throw(
                                 AssertionError("re-transcribe must not summarize"))):
            main.run_retranscription_job(self.nid, job["id"], self.jobs.get(self.nid, job["id"]))
        session = self.store.get_session(self.nid, self.sid)
        run_ids = [run["id"] for run in session["transcription_runs"]]
        self.assertEqual(run_ids[:2], ["run-old", "run-new"])
        self.assertEqual(len(run_ids), 3)
        self.assertEqual(session["active_transcription_id"], run_ids[-1])
        self.assertEqual(session["transcript"], session["transcription_runs"][-1]["segments"])
        self.assertEqual(session["notes_markdown"], "keep me")

    def test_background_clarification_job_is_persisted_and_idempotent(self):
        async def fake_generate(nid, sid, instruction="", source_ids=None, progress=None, run_id=""):
            self.assertEqual(run_id, "run-new")
            if progress:
                progress(50, "Processing with model")
            await asyncio.sleep(0.15)
            return self.store.save_clarified_transcript(nid, sid, {
                "segments": [{"clock": "00:02", "speaker": "Speaker 1", "text": "Background result."}],
                "based_on_run_id": "run-new", "generator": "test-model"})

        with patch.object(main, "generate_clarified_transcript", fake_generate):
            first = self.client.post(
                f"/api/notebooks/{self.nid}/sessions/{self.sid}/clarified/generate",
                json={"instruction": "Clean this", "source_ids": [], "background": True})
            second = self.client.post(
                f"/api/notebooks/{self.nid}/sessions/{self.sid}/clarified/generate",
                json={"instruction": "Clean this", "source_ids": [], "background": True})
        self.assertEqual(first.status_code, 200, first.text)
        self.assertEqual(second.status_code, 200, second.text)
        first_job = first.json()["job"]
        self.assertEqual(first_job["kind"], "clarification")
        self.assertEqual(first_job["target_id"], self.sid)
        self.assertEqual(second.json()["job"]["id"], first_job["id"])
        finished = wait_for_status(self.jobs, self.nid, first_job["id"])
        self.assertEqual(finished["status"], "succeeded", finished)
        self.assertEqual(finished["progress"], 100)
        session = self.store.get_session(self.nid, self.sid)
        self.assertEqual(session["clarified_transcript"]["segments"][0]["text"], "Background result.")
        self.assertEqual(len(self.jobs.list(self.nid, kind="clarification")), 1)

    def test_duplicate_retranscription_request_reuses_active_job(self):
        first = self.client.post(
            f"/api/notebooks/{self.nid}/sessions/{self.sid}/retranscriptions",
            json={"language": "en"})
        second = self.client.post(
            f"/api/notebooks/{self.nid}/sessions/{self.sid}/retranscriptions",
            json={"language": "fr"})
        self.assertEqual(first.status_code, 200, first.text)
        self.assertEqual(second.status_code, 200, second.text)
        self.assertEqual(first.json()["job"]["id"], second.json()["job"]["id"])
        self.assertEqual(len(self.jobs.list(self.nid, kind="retranscription")), 1)

    def test_viewed_unchecked_transcript_can_be_deleted(self):
        unchecked = self.client.patch(
            f"/api/notebooks/{self.nid}/sessions/{self.sid}", json={"enabled_as_source": False})
        self.assertEqual(unchecked.status_code, 200, unchecked.text)
        summary = next(item for item in unchecked.json()["sessions"] if item["id"] == self.sid)
        self.assertFalse(summary["enabled_as_source"])
        deleted = self.client.delete(f"/api/notebooks/{self.nid}/sessions/{self.sid}")
        self.assertEqual(deleted.status_code, 200, deleted.text)
        self.assertEqual(deleted.json()["sessions"], [])
        self.assertEqual(deleted.json()["active_session_id"], "")


if __name__ == "__main__":
    unittest.main()
