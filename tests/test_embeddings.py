from __future__ import annotations

import io
import json
import math
import tempfile
import unittest
from copy import deepcopy
from pathlib import Path
from threading import Event, Thread
from unittest.mock import MagicMock, patch
from urllib.error import HTTPError, URLError
from uuid import uuid4

from app import config, embeddings, indexer, sources
from app.config import DEFAULTS, SettingsStore, migrate_settings, public_settings
from app.embeddings import EmbeddingError
from app.indexer import NotebookIndexer
from app.store import NotebookStore


SETTINGS = {**DEFAULTS, "embedding_enabled": True, "embedding_api_key": "private-test-key"}


def sample_index(item_id="source-id", kind="source"):
    return {"title": "Calculus", "summary": "Motion is described by derivatives.",
            "topics": ["rates"], "keywords": ["velocity"], "kind": kind, "item_id": item_id,
            "chunks": [{"id": "SRC-test-T7", "text": "A car's speed varies.",
                        "terms": ["speed", "varies"], "pdf_page": None, "section": ""},
                       {"id": "SRC-test-T8", "text": "Integrals calculate area.",
                        "terms": ["integrals", "area"], "pdf_page": None, "section": ""}]}


class SettingsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.store = SettingsStore(Path(self.temp.name) / "settings.json")

    def test_defaults_are_opt_in_and_new_interval_is_seconds(self):
        public = self.store.public()
        self.assertFalse(public["embedding_enabled"])
        self.assertEqual(public["summary_interval_seconds"], 30)
        self.assertNotIn("chunk_seconds", public)
        self.assertNotIn("summary_every", public)
        self.assertNotIn("embedding_api_key", public)

    def test_legacy_settings_migrate_and_public_is_private(self):
        self.store.path.write_text(json.dumps({"summary_every": 5, "chunk_seconds": 20}), encoding="utf-8")
        self.assertEqual(self.store.load()["summary_interval_seconds"], 100)
        self.assertEqual(migrate_settings({"summary_every": 2, "chunk_seconds": 15})[
            "summary_interval_seconds"], 30)
        self.assertEqual(migrate_settings({"summary_every": 9, "summary_interval_seconds": 45})[
            "summary_interval_seconds"], 45)
        self.assertEqual(migrate_settings({"summary_every": "bad"})["summary_interval_seconds"], 30)

    def test_effective_notebook_migrates_old_overrides(self):
        self.store.path.write_text(json.dumps({"summary_every": 5, "chunk_seconds": 30}), encoding="utf-8")
        effective = self.store.effective({"id": "one", "config": {"summary_every": 3}})
        self.assertEqual(effective["summary_interval_seconds"], 90)
        effective = self.store.effective({"id": "one", "config": {"chunk_seconds": 10}})
        self.assertEqual(effective["summary_interval_seconds"], 50)
        effective = self.store.effective({"id": "one", "config": {"summary_every": 2, "chunk_seconds": 5}})
        self.assertEqual(effective["summary_interval_seconds"], 10)

    def test_global_key_preserve_replace_clear(self):
        result = self.store.update({"embedding_api_key": " private-secret "})
        self.assertTrue(result["embedding_api_key_set"])
        self.assertNotIn("private-secret", json.dumps(result))
        self.store.update({"embedding_api_key": ""})
        self.assertEqual(self.store.load()["embedding_api_key"], "private-secret")
        self.store.update({"embedding_api_key": "replacement"})
        self.assertEqual(self.store.load()["embedding_api_key"], "replacement")
        result = self.store.update({"embedding_clear_api_key": True, "embedding_api_key": "ignored"})
        self.assertFalse(result["embedding_api_key_set"])
        self.assertNotIn("embedding_clear_api_key", self.store.load())

    def test_transcription_key_is_private_and_notebook_scoped(self):
        result = self.store.update({"transcription_api_key": "global-transcription-secret"})
        self.assertTrue(result["transcription_api_key_set"])
        self.assertNotIn("global-transcription-secret", json.dumps(result))
        notebook = self.store.update_notebook(
            "one", {}, {"transcription_engine": "api",
                        "transcription_api_key": "notebook-transcription-secret"})
        self.assertNotIn("transcription_api_key", notebook)
        self.assertNotIn("notebook-transcription-secret", json.dumps(notebook))
        self.assertEqual(self.store.effective({"id": "one", "config": notebook})[
            "transcription_api_key"], "notebook-transcription-secret")
        cleared = self.store.update_notebook(
            "one", notebook, {"transcription_clear_api_key": True})
        self.assertFalse(cleared["transcription_api_key_set"])

    def test_notebook_keys_are_private_isolated_and_preserved(self):
        self.store.update({"embedding_api_key": "global-secret"})
        notebook_config = self.store.update_notebook("one", {}, {"embedding_api_key": "one-secret"})
        self.assertNotIn("one-secret", json.dumps(notebook_config))
        self.assertNotIn("embedding_api_key", notebook_config)
        self.assertTrue(notebook_config["embedding_api_key_set"])
        self.assertEqual(self.store.effective({"id": "one", "config": notebook_config})[
            "embedding_api_key"], "one-secret")
        self.assertEqual(self.store.effective({"id": "two"})["embedding_api_key"], "global-secret")
        notebook_config = self.store.update_notebook("one", notebook_config, {"embedding_api_key": ""})
        self.assertTrue(notebook_config["embedding_api_key_set"])
        self.store.update({"language": "en"})
        self.assertEqual(self.store.effective({"id": "one"})["embedding_api_key"], "one-secret")
        notebook_config = self.store.update_notebook("one", notebook_config, {"embedding_clear_api_key": True})
        self.assertFalse(notebook_config["embedding_api_key_set"])
        self.assertEqual(self.store.effective({"id": "one"})["embedding_api_key"], "")

    def test_notebook_update_migrates_interval_and_returns_no_controls(self):
        result = self.store.update_notebook("one", {"summary_every": 2, "chunk_seconds": 25},
                                            {"embedding_api_key_set": True, "embedding_clear_api_key": False})
        self.assertEqual(result["summary_interval_seconds"], 50)
        self.assertNotIn("chunk_seconds", result)
        self.assertNotIn("embedding_clear_api_key", result)
        self.assertFalse(result["embedding_api_key_set"])
        self.assertNotIn("secret", json.dumps(public_settings({"embedding_api_key": "secret"})))


class EmbeddingClientTests(unittest.TestCase):
    def response(self, data):
        response = MagicMock()
        response.__enter__.return_value.read.return_value = json.dumps(data).encode("utf-8")
        return response

    def test_disabled_and_missing_key_do_not_send(self):
        with patch.object(embeddings, "build_opener") as opener:
            for settings in ({**SETTINGS, "embedding_enabled": False}, {**SETTINGS, "embedding_api_key": ""}):
                with self.subTest(settings=settings), self.assertRaises(EmbeddingError):
                    embeddings.embed_texts(settings, ["private notebook text"])
                self.assertIsNone(embeddings.query_embedding(settings, "question"))
            opener.assert_not_called()

    def test_http_batch_limits_normalization_and_order(self):
        requests = []

        def send(request, timeout):
            requests.append(request)
            body = json.loads(request.data)
            self.assertEqual(timeout, 20)
            self.assertEqual(request.full_url, "https://api.openai.com/v1/embeddings")
            self.assertEqual(request.get_header("Authorization"), "Bearer private-test-key")
            self.assertLessEqual(len(body["input"]), embeddings.MAX_BATCH_ITEMS)
            self.assertLessEqual(sum(len(text.encode("utf-8")) for text in body["input"]),
                                 embeddings.MAX_BATCH_BYTES)
            self.assertTrue(all(len(text.encode("utf-8")) <= embeddings.MAX_TEXT_BYTES for text in body["input"]))
            rows = [{"index": index, "embedding": [3, 4]} for index in range(len(body["input"]))]
            return self.response({"data": rows[::-1]})

        with patch.object(embeddings, "build_opener") as opener:
            opener.return_value.open.side_effect = send
            result = embeddings.embed_texts(SETTINGS, ["x" * 10000] * 35)
        self.assertEqual(len(requests), 4)
        self.assertEqual(result, [[0.6, 0.8]] * 35)
        self.assertLessEqual(len(embeddings.bounded_text("\u03b1" * 10000).encode("utf-8")), 6000)

    def test_full_embeddings_endpoint_is_not_duplicated(self):
        requests = []

        def send(request, timeout):
            requests.append(request.full_url)
            return self.response({"data": [{"index": 0, "embedding": [1, 0]}]})

        with patch.object(embeddings, "build_opener") as opener:
            opener.return_value.open.side_effect = send
            embeddings.embed_texts({
                **SETTINGS,
                "embedding_base_url": "https://gen.pollinations.ai/v1/embeddings",
            }, ["test"])
        self.assertEqual(requests, ["https://gen.pollinations.ai/v1/embeddings"])

    def test_response_order_is_by_input_index(self):
        with patch.object(embeddings, "build_opener") as opener:
            opener.return_value.open.return_value = self.response({"data": [
                {"index": 1, "embedding": [0, 2]}, {"index": 0, "embedding": [7, 0]}]})
            self.assertEqual(embeddings.embed_texts(SETTINGS, ["one", "two"]), [[1, 0], [0, 1]])

    def test_invalid_vectors_rejected(self):
        for vector in (None, [], [0, 0], [math.nan, 1], [math.inf], ["1"], [True], [10 ** 400]):
            with self.subTest(vector=vector), self.assertRaises(EmbeddingError):
                embeddings.normalize_vector(vector)

    def test_invalid_response_shapes_rejected(self):
        for data in ([], {}, {"data": []}, {"data": [None]},
                     {"data": [{"index": 2, "embedding": [1]}]},
                     {"data": [{"index": 0, "embedding": [1]}, {"index": 0, "embedding": [1]}]}):
            with self.subTest(data=data), patch.object(embeddings, "build_opener") as opener:
                opener.return_value.open.return_value = self.response(data)
                with self.assertRaises(EmbeddingError):
                    embeddings.embed_texts(SETTINGS, ["text"])

    def test_dimensions_must_match_across_response(self):
        with patch.object(embeddings, "build_opener") as opener:
            opener.return_value.open.return_value = self.response({"data": [
                {"index": 0, "embedding": [1]}, {"index": 1, "embedding": [1, 0]}]})
            with self.assertRaisesRegex(EmbeddingError, "dimensions"):
                embeddings.embed_texts(SETTINGS, ["one", "two"])

    def test_provider_failures_never_include_secret_body_or_url(self):
        for error in (HTTPError("https://host/private-test-key", 401, "private-test-key", {},
                                io.BytesIO(b"private-test-key")), URLError("private-test-key"),
                      TimeoutError("private-test-key")):
            with patch.object(embeddings, "build_opener") as opener:
                opener.return_value.open.side_effect = error
                with self.assertRaises(EmbeddingError) as caught:
                    embeddings.embed_texts(SETTINGS, ["text"])
                self.assertNotIn("private-test-key", str(caught.exception))

    def test_unsafe_urls_fail_without_echoing_credentials(self):
        for url in ("ftp://example.com", "https://user:secret@example.com/v1", "https://host/v1?key=secret",
                    "https://host/v1#secret", "https://host:bad/v1", ""):
            with self.subTest(url=url), patch.object(embeddings, "build_opener") as opener:
                with self.assertRaises(EmbeddingError) as caught:
                    embeddings.embed_texts({**SETTINGS, "embedding_base_url": url}, ["text"])
                self.assertNotIn("secret", str(caught.exception))
                opener.assert_not_called()

    def test_redirects_cannot_forward_authorization(self):
        self.assertIsNone(embeddings._NoRedirect().redirect_request(None, None, 302, "", {}, "https://other"))

    def test_fingerprint_tracks_endpoint_model_not_key(self):
        original = embeddings.fingerprint(SETTINGS)
        self.assertEqual(original, embeddings.fingerprint({**SETTINGS, "embedding_api_key": "changed"}))
        self.assertEqual(original, embeddings.fingerprint({**SETTINGS, "embedding_base_url": "https://api.openai.com/v1/"}))
        self.assertNotEqual(original, embeddings.fingerprint({**SETTINGS, "embedding_model": "different"}))
        self.assertNotEqual(original, embeddings.fingerprint({**SETTINGS, "embedding_base_url": "https://other/v1"}))

    def test_explicit_connection_test_only_sends_fixed_text(self):
        with patch.object(embeddings, "embed_texts", return_value=[[1, 0]]) as embed:
            result = embeddings.test_embeddings({**SETTINGS, "embedding_enabled": False})
        self.assertTrue(result["ok"])
        self.assertEqual(result["dimensions"], 2)
        self.assertEqual(embed.call_args.args[1], ["Embedding connection test."])
        self.assertNotIn("private-test-key", json.dumps(result))


class EmbeddingCacheTests(unittest.TestCase):
    def test_persisted_cache_reused_for_summary_and_chunks(self):
        index = sample_index()
        with patch.object(embeddings, "embed_texts", return_value=[[1, 0]] * 3) as embed:
            embeddings.embed_index(index, SETTINGS)
            self.assertEqual(len(embed.call_args.args[1]), 3)
            reloaded = json.loads(json.dumps(index))
            embeddings.embed_index(reloaded, SETTINGS)
            self.assertEqual(embed.call_count, 1)
        self.assertTrue(embeddings.cache_matches(index, SETTINGS))
        self.assertNotIn("private-test-key", json.dumps(index))
        self.assertNotIn("api.openai.com", json.dumps(index))

    def test_changed_text_reembeds_only_changed_chunk(self):
        index = sample_index()
        with patch.object(embeddings, "embed_texts", return_value=[[1, 0]] * 3):
            embeddings.embed_index(index, SETTINGS)
        changed = deepcopy(index)
        changed["chunks"][0]["text"] = "Changed source text."
        with patch.object(embeddings, "embed_texts", return_value=[[0, 1]]) as embed:
            embeddings.embed_index(changed, SETTINGS, index)
        self.assertEqual(embed.call_args.args[1], ["Changed source text."])
        self.assertTrue(embeddings.cache_matches(changed, SETTINGS))

    def test_model_change_reembeds_all_content(self):
        index = sample_index()
        with patch.object(embeddings, "embed_texts", return_value=[[1, 0]] * 3) as embed:
            embeddings.embed_index(index, SETTINGS)
            self.assertFalse(embeddings.cache_matches(index, {**SETTINGS, "embedding_model": "new-model"}))
            embeddings.embed_index(index, {**SETTINGS, "embedding_model": "new-model"})
            self.assertEqual(embed.call_count, 2)

    def test_failure_and_disabled_keep_lexical_text(self):
        index = sample_index()
        original = deepcopy(index["chunks"])
        with patch.object(embeddings, "embed_texts", side_effect=EmbeddingError("Connection failed")):
            embeddings.embed_index(index, SETTINGS)
        self.assertEqual(index["embedding_status"], "error")
        self.assertNotIn("embedding", index)
        self.assertEqual(index["chunks"], original)
        with patch.object(embeddings, "embed_texts") as embed:
            embeddings.embed_index(index, {**SETTINGS, "embedding_enabled": False})
            embed.assert_not_called()


class RetrievalTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.store = NotebookStore(Path(self.temp.name) / "notebooks")
        self.settings = SettingsStore(Path(self.temp.name) / "settings.json")
        self.indexer = NotebookIndexer()
        for target, name, value in ((config, "settings_store", self.settings),
                                    (indexer, "notebook_store", self.store),
                                    (sources, "notebook_store", self.store),
                                    (indexer, "notebook_indexer", self.indexer)):
            patcher = patch.object(target, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.notebook = self.store.create({})
        self.nid = self.notebook["id"]
        self.active = self.notebook["active_session"]

    def save_source(self, data=None, kind="text"):
        source = {"id": str(uuid4()), "title": "Calculus", "kind": kind, "enabled": True,
                  "path": str(Path(self.temp.name) / "source.txt")}
        self.store.append_source(self.nid, source)
        index = data or sample_index(source["id"])
        self.indexer._save(self.nid, "source", source["id"], index)
        return source, index

    def test_semantic_paraphrase_retrieval_and_summary(self):
        source, index = self.save_source()
        with patch.object(embeddings, "embed_texts", return_value=[[1, 0], [1, 0], [0, 1]]):
            embeddings.embed_index(index, SETTINGS)
        self.indexer._save(self.nid, "source", source["id"], index)
        query = {"fingerprint": embeddings.fingerprint(SETTINGS), "vector": [1, 0]}
        result = self.indexer.search(self.nid, "source", source["id"], "instantaneous velocity", 3, query)
        self.assertTrue(result[0]["is_summary"])
        self.assertEqual(result[1]["id"], "SRC-test-T7")

    def test_mismatch_or_dimension_failure_falls_back_to_lexical(self):
        source, index = self.save_source()
        with patch.object(embeddings, "embed_texts", return_value=[[1, 0]] * 3):
            embeddings.embed_index(index, SETTINGS)
        self.indexer._save(self.nid, "source", source["id"], index)
        for query in (None, {"fingerprint": "wrong-model", "vector": [1, 0]},
                      {"fingerprint": embeddings.fingerprint(SETTINGS), "vector": [1, 0, 0]}):
            result = self.indexer.search(self.nid, "source", source["id"], "integrals", 1, query)
            self.assertEqual(result[0]["id"], "SRC-test-T8")

    def test_context_embeds_query_once_for_multiple_sources(self):
        self.settings.update(SETTINGS)
        for _ in range(6):
            source, index = self.save_source()
            with patch.object(embeddings, "embed_texts", return_value=[[1, 0]] * 3):
                embeddings.embed_index(index, SETTINGS)
            self.indexer._save(self.nid, "source", source["id"], index)
        with patch.object(embeddings, "embed_texts", return_value=[[1, 0]]) as embed:
            context, excerpts = sources.context_for(self.store.get_metadata(self.nid), self.active, "velocity")
        embed.assert_called_once()
        self.assertEqual(embed.call_args.args[1], ["velocity"])
        self.assertTrue(context)
        self.assertEqual(len({item["source_id"] for item in excerpts}), 5)

    def test_disabled_missing_mismatched_indexes_never_send_query(self):
        self.save_source()
        with patch.object(embeddings, "embed_texts") as embed:
            sources.context_for(self.store.get_metadata(self.nid), self.active, "integrals")
            self.settings.update(SETTINGS)
            sources.context_for(self.store.get_metadata(self.nid), self.active, "integrals")
            embed.assert_not_called()

    def test_query_service_failure_keeps_source_context(self):
        self.settings.update(SETTINGS)
        source, index = self.save_source()
        with patch.object(embeddings, "embed_texts", return_value=[[1, 0]] * 3):
            embeddings.embed_index(index, SETTINGS)
        self.indexer._save(self.nid, "source", source["id"], index)
        with patch.object(embeddings, "embed_texts", side_effect=EmbeddingError("Service failed")):
            context, excerpts = sources.context_for(self.store.get_metadata(self.nid), self.active, "integrals")
        self.assertIn("Integrals calculate area", context)
        self.assertEqual(excerpts[0]["id"], "SRC-test-T8")

    def test_broad_question_returns_summary_without_keyword_match(self):
        self.save_source()
        context, excerpts = sources.context_for(self.store.get_metadata(self.nid), self.active,
                                                "What is this about?")
        self.assertIn("Motion is described by derivatives", context)
        self.assertTrue(excerpts[0]["is_summary"])

    def test_rank_items_includes_semantic_signal(self):
        other = sample_index()
        other.update({"summary": "Nothing here", "title": "Other", "topics": [], "keywords": []})
        a, _ = self.save_source(other)
        b, b_index = self.save_source()
        with patch.object(embeddings, "embed_texts", return_value=[[1, 0]] * 3):
            embeddings.embed_index(b_index, SETTINGS)
        self.indexer._save(self.nid, "source", b["id"], b_index)
        query = {"fingerprint": embeddings.fingerprint(SETTINGS), "vector": [1, 0]}
        result = self.indexer.rank_items(self.nid, [("source", a["id"]), ("source", b["id"])],
                                         "acceleration", 1, query)
        self.assertEqual(result, {("source", b["id"])})

    def test_raw_text_fallback_preserves_chunk_position(self):
        path = Path(self.temp.name) / "source.txt"
        path.write_text("a" * 5000 + "quaternion", encoding="utf-8")
        source = {"id": str(uuid4()), "kind": "text", "path": str(path), "title": "Notes"}
        self.store.append_source(self.nid, source)
        context, excerpts = sources.context_for(self.store.get_metadata(self.nid), self.active, "quaternion")
        self.assertEqual(excerpts[0]["id"], f"SRC-{source['id'][:8]}-T2")
        self.assertEqual(excerpts[0]["text"], "quaternion")

    def test_indexed_session_ids_preserved(self):
        previous = self.store.create_session(self.nid)
        session_index = sample_index(previous["id"], "session")
        session_index["chunks"][1]["id"] = f"LECT-{previous['id'][:8]}-S9"
        session_index["transcript_fingerprint"] = self.indexer._session_fingerprint(previous)
        self.indexer._save(self.nid, "session", previous["id"], session_index)
        context, excerpts = sources.context_for(self.store.get_metadata(self.nid), self.active, "integrals")
        self.assertEqual(excerpts[0]["id"], f"LECT-{previous['id'][:8]}-S9")

    def test_active_transcript_has_stable_citation_ids_without_saved_index(self):
        self.active["transcript"] = [{"text": "Background", "clock": "00:00"} for _ in range(10)]
        self.active["transcript"].append({"text": "Literary symbolism", "clock": "01:00"})
        context, excerpts = sources.context_for(self.store.get_metadata(self.nid), self.active, "symbolism")
        self.assertEqual(excerpts[0]["id"], f"LECT-{self.active['id'][:8]}-S2")
        self.assertEqual(excerpts[0]["section"], "Current session transcript")
        self.assertIn("[01:00] Literary symbolism", context)

    def test_retranscription_race_discards_stale_job_and_coalesces_latest_rebuild(self):
        for stage in ("metadata", "embeddings"):
            with self.subTest(stage=stage):
                previous = self.store.create_session(self.nid)
                previous.update({"active_transcription_id": "old-run",
                                 "transcript": [{"text": "Old recognition", "clock": "00:00"}]})
                self.store.save_session(previous)
                scheduled = []

                def thread(*, target, args, daemon):
                    worker = MagicMock()
                    worker.start.side_effect = lambda: scheduled.append((target, args))
                    return worker

                def replace_transcript():
                    latest = self.store.get_session(self.nid, previous["id"])
                    latest.update({"active_transcription_id": "new-run",
                                   "transcript": [{"text": "Correct recognition", "clock": "00:00"}]})
                    self.store.save_session(latest)
                    self.indexer.start_session(self.nid, previous["id"], "intermediate-model")
                    self.indexer.start_session(self.nid, previous["id"], "latest-model")

                def metadata(title, kind, text, model):
                    if model == "old-model" and stage == "metadata":
                        replace_transcript()
                    return {"summary": text}

                def embed(data, *args):
                    if data["model"] == "old-model" and stage == "embeddings":
                        replace_transcript()

                with patch.object(indexer, "Thread", side_effect=thread), patch.object(
                        indexer, "build_index_metadata", side_effect=metadata), patch.object(
                        indexer, "embed_index", side_effect=embed):
                    self.indexer.start_session(self.nid, previous["id"], "old-model")
                    target, args = scheduled.pop(0)
                    target(*args)
                    self.assertIsNone(self.indexer.load(self.nid, "session", previous["id"]))
                    self.assertEqual(len(scheduled), 1)
                    self.assertEqual(scheduled[0][1][-1], "latest-model")
                    self.assertEqual(self.store.get_session(self.nid, previous["id"])["index_status"], "indexing")
                    target, args = scheduled.pop(0)
                    target(*args)
                saved = self.indexer.load(self.nid, "session", previous["id"])
                self.assertIn("Correct recognition", saved["chunks"][0]["text"])
                self.assertNotIn("Old recognition", json.dumps(saved))
                self.assertEqual(self.store.get_session(self.nid, previous["id"])["index_status"], "ready")
                self.assertFalse(scheduled)
                self.assertFalse(self.indexer._pending_sessions)
                self.assertFalse(self.indexer._running)

    def test_threaded_retranscription_while_metadata_is_blocked(self):
        previous = self.store.create_session(self.nid)
        previous["transcript"] = [{"text": "Old recognition", "clock": "00:00"}]
        self.store.save_session(previous)
        entered = Event()
        release = Event()
        workers = []

        def thread(**kwargs):
            worker = Thread(**kwargs)
            workers.append(worker)
            return worker

        def metadata(title, kind, text, model):
            if model == "old-model":
                entered.set()
                if not release.wait(5):
                    raise RuntimeError("Test did not release metadata worker")
            return {"summary": text}

        with patch.object(indexer, "Thread", side_effect=thread), patch.object(
                indexer, "build_index_metadata", side_effect=metadata), patch.object(
                self.indexer, "_save", wraps=self.indexer._save) as save:
            try:
                self.indexer.start_session(self.nid, previous["id"], "old-model")
                self.assertTrue(entered.wait(5))
                latest = self.store.get_session(self.nid, previous["id"])
                latest.update({"active_transcription_id": "replacement-run",
                               "transcript": [{"text": "Correct recognition", "clock": "00:00"}]})
                self.store.save_session(latest)
                self.indexer.start_session(self.nid, previous["id"], "new-model")
                self.indexer.start_session(self.nid, previous["id"], "new-model")
            finally:
                release.set()
                for worker in workers:
                    worker.join(5)
            self.assertTrue(all(not worker.is_alive() for worker in workers))
            self.assertEqual(len(workers), 2)
            save.assert_called_once()
        saved = self.indexer.load(self.nid, "session", previous["id"])
        self.assertEqual(saved["transcript_fingerprint"], self.indexer._session_fingerprint(latest))
        self.assertIn("Correct recognition", saved["summary"])
        self.assertNotIn("Old recognition", json.dumps(saved))

    def test_stale_or_unversioned_session_index_falls_back_and_rebuilds(self):
        previous = self.store.create_session(self.nid)
        previous["transcript"] = [{"text": "Old recognition", "clock": "00:00"}]
        self.store.save_session(previous)
        with patch.object(indexer, "build_index_metadata", return_value={"summary": "Old summary"}):
            self.indexer._index_session(self.nid, previous["id"], "test-model")
        saved = self.indexer.load(self.nid, "session", previous["id"])
        for mutate in ("content", "run", "unversioned"):
            with self.subTest(mutate=mutate):
                latest = deepcopy(previous)
                data = deepcopy(saved)
                if mutate == "content":
                    latest["transcript"] = [{"text": "Correct recognition", "clock": "00:00"}]
                elif mutate == "run":
                    latest["active_transcription_id"] = "different-run"
                else:
                    data.pop("transcript_fingerprint")
                self.store.save_session(latest)
                self.indexer._index_path(self.nid, "session", previous["id"]).write_text(
                    json.dumps(data), encoding="utf-8")
                self.assertIsNone(self.indexer.load(self.nid, "session", previous["id"]))
                context, excerpts = sources.context_for(self.store.get_metadata(self.nid), self.active, "recognition")
                self.assertNotIn("Old summary", context)
                self.assertIn(latest["transcript"][0]["text"], context)
                with patch.object(self.indexer, "start_session") as start:
                    self.indexer.ensure_indexes(self.store.get_metadata(self.nid), self.active, "test-model")
                    start.assert_called_once_with(self.nid, previous["id"], "test-model")

    def test_embedding_backfill_cannot_save_old_transcript_or_drop_rebuild(self):
        previous = self.store.create_session(self.nid)
        previous["transcript"] = [{"text": "Old recognition", "clock": "00:00"}]
        self.store.save_session(previous)
        with patch.object(indexer, "build_index_metadata", return_value={"summary": "Old summary"}):
            self.indexer._index_session(self.nid, previous["id"], "test-model")
        key = (self.nid, "session", previous["id"])
        self.indexer._running.add(key)

        def replace_transcript(*args):
            latest = self.store.get_session(self.nid, previous["id"])
            latest["transcript"] = [{"text": "New recognition", "clock": "00:00"}]
            self.store.save_session(latest)
            self.indexer.start_session(self.nid, previous["id"], "new-model")

        with patch.object(indexer, "embed_index", side_effect=replace_transcript), patch.object(
                indexer, "Thread") as thread:
            self.indexer._refresh_embeddings(*key)
        self.assertIsNone(self.indexer.load(*key))
        self.assertEqual(thread.call_count, 1)
        self.assertEqual(thread.call_args.kwargs["args"], (self.nid, previous["id"], "new-model"))

    def test_save_rejects_stale_transcript_atomically(self):
        previous = self.store.create_session(self.nid)
        data = sample_index(previous["id"], "session")
        data["transcript_fingerprint"] = self.indexer._session_fingerprint(previous)
        previous["transcript"] = [{"text": "Changed transcript"}]
        self.store.save_session(previous)
        with self.assertRaises(indexer._StaleSessionIndex):
            self.indexer._save(self.nid, "session", previous["id"], data)
        self.assertIsNone(self.indexer.load(self.nid, "session", previous["id"]))

    def test_pending_same_version_request_does_not_rebuild_successful_index(self):
        previous = self.store.create_session(self.nid)
        previous["transcript"] = [{"text": "Recognition", "clock": "00:00"}]
        self.store.save_session(previous)
        key = (self.nid, "session", previous["id"])
        self.indexer._running.add(key)
        self.indexer.start_session(self.nid, previous["id"], "test-model")
        with patch.object(indexer, "build_index_metadata", return_value={"summary": "Summary"}), patch.object(
                indexer, "Thread") as thread:
            self.indexer._index_session(self.nid, previous["id"], "test-model")
        thread.assert_not_called()
        self.assertFalse(self.indexer._pending_sessions)
        self.assertFalse(self.indexer._running)

    def test_source_update_uses_atomic_store_patch(self):
        source, _ = self.save_source()
        with patch.object(self.store, "patch_source", wraps=self.store.patch_source) as update:
            result = sources.update_source(self.nid, source["id"], {"title": " New title ", "enabled": False})
        update.assert_called_once_with(self.nid, source["id"], {"title": "New title", "enabled": False})
        self.assertEqual(result["title"], "New title")

    def test_source_removal_and_session_status_read_under_lock(self):
        source, _ = self.save_source()
        original_get = self.store.get_metadata
        original_session = self.store.get_session

        def metadata(*args):
            self.assertTrue(self.store._lock._is_owned())
            return original_get(*args)

        def session(*args):
            self.assertTrue(self.store._lock._is_owned())
            return original_session(*args)

        with patch.object(self.store, "get_metadata", side_effect=metadata):
            sources.remove_source(self.nid, source["id"])
        with patch.object(self.store, "get_session", side_effect=session):
            self.indexer._set_session_status(self.nid, self.active["id"], "ready")
        self.assertEqual(self.store.get_metadata(self.nid)["sources"], [])

    def test_background_index_cannot_recreate_removed_source(self):
        source, data = self.save_source()
        sources.remove_source(self.nid, source["id"])
        with self.assertRaises(KeyError):
            self.indexer._save(self.nid, "source", source["id"], data)

    def test_raw_session_fallback_uses_same_chunking_ids_as_index(self):
        previous = self.store.create_session(self.nid)
        previous["transcript"] = [{"text": "noise", "clock": "00:00"} for _ in range(10)]
        previous["transcript"].append({"text": "quaternion", "clock": "01:00"})
        self.store.save_session(previous)
        context, excerpts = sources.context_for(self.store.get_metadata(self.nid), self.active, "quaternion")
        self.assertEqual(excerpts[0]["id"], f"LECT-{previous['id'][:8]}-S2")
        self.assertIn("[01:00] quaternion", context)

    def test_pdf_long_pages_preserve_all_text_without_ocr(self):
        text = "A" * 7000 + " important ending"
        with patch.object(indexer.book_index, "load", return_value=[{"pdf_page": 2, "text": text}]):
            chunks = self.indexer._source_chunks({"id": "12345678-long", "kind": "pdf", "path": "fake.pdf"})
        self.assertEqual("".join(chunk["text"] for chunk in chunks), text)
        self.assertEqual([chunk["id"] for chunk in chunks], ["SRC-12345678-P2", "SRC-12345678-P2-C2"])

    def test_index_source_persists_embeddings_without_key(self):
        self.settings.update(SETTINGS)
        path = Path(self.temp.name) / "source.txt"
        path.write_text("Derivatives describe motion.", encoding="utf-8")
        source = {"id": str(uuid4()), "title": "Calculus", "kind": "text", "path": str(path)}
        self.store.append_source(self.nid, source)
        with patch.object(indexer, "build_index_metadata", return_value={"summary": "Motion."}), patch.object(
                embeddings, "embed_texts", return_value=[[1, 0], [1, 0]]):
            self.indexer._index_source(self.nid, source["id"], "test-model")
        saved = self.indexer.load(self.nid, "source", source["id"])
        self.assertEqual(saved["embedding_status"], "ready")
        self.assertNotIn("private-test-key", json.dumps(saved))
        self.assertEqual(self.store.get_metadata(self.nid)["sources"][0]["index_status"], "ready")

    def test_pdf_empty_after_ocr_gets_accurate_summary(self):
        source = {"id": str(uuid4()), "title": "Scanned", "kind": "pdf", "path": "fake.pdf"}
        self.store.append_source(self.nid, source)
        with patch.object(indexer.book_index, "load", return_value=[]), patch.object(
                indexer, "build_index_metadata") as build:
            self.indexer._index_source(self.nid, source["id"], "test-model")
        build.assert_not_called()
        saved = self.indexer.load(self.nid, "source", source["id"])
        self.assertIn("after native extraction and OCR", saved["summary"])

    def test_old_empty_pdf_index_is_rebuilt_for_ocr(self):
        source = {"id": str(uuid4()), "title": "Scanned", "kind": "pdf", "path": "fake.pdf"}
        self.store.append_source(self.nid, source)
        old_index = {"version": 2, "kind": "source", "source_kind": "pdf",
                     "item_id": source["id"], "chunks": [], "summary": "OCR was not run."}
        self.indexer._save(self.nid, "source", source["id"], old_index)
        self.assertIsNone(self.indexer.load(self.nid, "source", source["id"]))

    def test_image_context_includes_indexed_description(self):
        self.save_source(kind="image")
        context, excerpts = sources.context_for(self.store.get_metadata(self.nid), self.active, "Explain this")
        self.assertIn("AI-generated description", context)
        self.assertTrue(excerpts[0]["image_description_available"])
        self.assertIn("image_path", excerpts[0])

    def test_enabled_settings_backfill_existing_index_without_ai_reindex(self):
        self.settings.update(SETTINGS)
        self.save_source()
        with patch.object(indexer, "Thread") as thread:
            self.indexer.ensure_indexes(self.store.get_metadata(self.nid), self.active, "test-model")
        self.assertEqual(thread.call_args.kwargs["target"], self.indexer._refresh_embeddings)

    def test_repeated_failed_backfill_requires_explicit_reindex(self):
        self.settings.update(SETTINGS)
        source, index = self.save_source()
        with patch.object(embeddings, "embed_texts", side_effect=EmbeddingError("Failed")):
            embeddings.embed_index(index, SETTINGS)
        self.indexer._save(self.nid, "source", source["id"], index)
        with patch.object(indexer, "Thread") as thread:
            self.indexer.ensure_indexes(self.store.get_metadata(self.nid), self.active, "test-model")
            thread.assert_not_called()


if __name__ == "__main__":
    unittest.main()
