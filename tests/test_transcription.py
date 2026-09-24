import asyncio
import io
import json
import tempfile
import threading
import time
import unittest
import wave
from contextlib import ExitStack
from pathlib import Path
from unittest.mock import MagicMock, Mock, patch

from fastapi.testclient import TestClient

from app import live, main
from app.store import NotebookStore
from app import transcriber
from app.transcriber import TranscriptionError, WhisperDownloads, WhisperManager


class LiveTranscriptionTests(unittest.TestCase):
    def setUp(self):
        self.stack = ExitStack()
        self.addCleanup(self.stack.close)
        directory = self.stack.enter_context(tempfile.TemporaryDirectory())
        self.store = NotebookStore(Path(directory))
        self.settings = {"whisper_model": "tiny.en", "language": "auto",
                         "summary_interval_seconds": 30, "chunk_seconds": 5}
        notebook = self.store.create(self.settings)
        self.notebook_id = notebook["id"]
        self.session_id = notebook["active_session_id"]
        self.url = f"/ws/live/{self.notebook_id}/{self.session_id}"
        self.manager = Mock()
        self.manager.transcribe.return_value = (
            [{"start": 0, "end": .25, "text": "test passage"}], "en", .99)
        self.live_sessions = set()

        async def notes(*args, **kwargs):
            return self.store.get(self.notebook_id, self.session_id)

        self.stack.enter_context(patch.object(main, "notebook_store", self.store))
        self.stack.enter_context(patch.object(main, "whisper_manager", self.manager))
        self.stack.enter_context(patch.object(main, "effective_settings", lambda _: dict(self.settings)))
        self.stack.enter_context(patch.object(main, "generate_notes", notes))
        self.stack.enter_context(patch.object(main, "LIVE_SESSIONS", self.live_sessions))
        self.client = self.stack.enter_context(TestClient(main.app))

    def receive(self, socket, kind, predicate=lambda _: True):
        async def next_message():
            return await asyncio.wait_for(socket._send_rx.receive(), timeout=4)

        for _ in range(1000):
            message = socket.portal.call(next_message)
            socket._raise_on_close(message)
            event = json.loads(message["text"])
            if event["type"] == kind and predicate(event):
                return event
        self.fail(f"No {kind} event")

    def session(self):
        return self.store.get_session(self.notebook_id, self.session_id)

    def audio(self):
        path = self.store.notebook_dir(self.notebook_id) / self.session()["audio_file"]
        with wave.open(str(path), "rb") as source:
            self.assertEqual(source.getframerate(), 16000)
            return source.readframes(source.getnframes())

    def wait_until(self, predicate):
        deadline = time.monotonic() + 4
        while time.monotonic() < deadline:
            if predicate():
                return
            time.sleep(.01)
        self.fail("Background recording did not finish")

    def test_early_stop_preserves_and_transcribes_less_than_two_seconds(self):
        pcm = b"\x01\x00" * 8000
        with self.client.websocket_connect(self.url) as socket:
            self.receive(socket, "ready")
            socket.send_bytes(pcm)
            self.receive(socket, "progress")
            self.assertEqual(self.audio(), pcm)
            socket.send_json({"type": "stop"})
            stopped = self.receive(socket, "stopped")
        self.assertEqual(stopped["received_seconds"], .5)
        self.assertEqual(stopped["notebook"]["duration_seconds"], .5)
        self.assertEqual(self.audio(), pcm)
        self.assertEqual(self.manager.transcribe.call_args.args[0], pcm)
        self.assertEqual(self.session()["status"], "stopped")

    def test_auto_twenty_second_chunks_keep_silence_offsets_and_final_tail(self):
        self.manager.transcribe.side_effect = [
            ([], "en", 1),
            ([{"start": 2, "end": 3, "text": "after silence"}], "en", .9),
            ([{"start": .1, "end": .2, "text": "tail"}], "en", .9),
        ]
        pcm = b"\x01\x00" * (16000 * 40 + 8000)
        with self.client.websocket_connect(self.url) as socket:
            self.receive(socket, "ready")
            socket.send_bytes(pcm)
            self.receive(socket, "no_speech")
            socket.send_json({"type": "stop"})
            self.receive(socket, "stopped")
        self.assertEqual([len(call.args[0]) for call in self.manager.transcribe.call_args_list],
                         [640000, 640000, 16000])
        self.assertEqual([row["start"] for row in self.session()["transcript"]], [22, 40.1])
        self.assertEqual(self.session()["duration_seconds"], 40.5)
        self.assertEqual(self.audio(), pcm)

    def test_whisper_failure_is_visible_and_next_chunk_recovers(self):
        self.manager.transcribe.side_effect = [
            RuntimeError("Whisper failed"),
            ([{"start": 1, "end": 2, "text": "recovered"}], "en", .9),
        ]
        pcm = b"\x01\x00" * (16000 * 40)
        with self.client.websocket_connect(self.url) as socket:
            self.receive(socket, "ready")
            socket.send_bytes(pcm)
            error = self.receive(socket, "error")
            self.assertFalse(error["fatal"])
            socket.send_json({"type": "stop"})
            self.receive(socket, "stopped")
        self.assertEqual(self.session()["transcript"][0]["start"], 21)
        self.assertEqual(len(self.session()["transcription_errors"]), 1)
        self.assertEqual(self.audio(), pcm)

    def test_slow_whisper_does_not_block_ingest_pause_or_resume(self):
        started = threading.Event()
        release = threading.Event()

        def slow(*args):
            started.set()
            self.assertTrue(release.wait(4))
            return [{"start": 0, "end": 1, "text": "late result"}], "en", 1

        self.manager.transcribe.side_effect = slow
        first = b"\x01\x00" * (16000 * 20)
        second = b"\x02\x00" * 16000
        try:
            with self.client.websocket_connect(self.url) as socket:
                self.receive(socket, "ready")
                socket.send_bytes(first)
                self.assertTrue(started.wait(4))
                socket.send_bytes(second)
                progress = self.receive(socket, "progress", lambda e: e["received_seconds"] == 21)
                self.assertEqual(progress["queued_seconds"], 21)
                self.assertEqual(self.audio(), first + second)
                socket.send_json({"type": "pause"})
                self.receive(socket, "paused")
                self.assertEqual(self.session()["status"], "paused")
                release.set()
                self.receive(socket, "transcript")
                self.assertEqual(self.session()["status"], "paused")
                socket.send_bytes(second)
                self.receive(socket, "warning")
                socket.send_json({"type": "resume"})
                self.receive(socket, "resumed")
                socket.send_bytes(second)
                socket.send_json({"type": "stop"})
                self.receive(socket, "stopped")
        finally:
            release.set()
        self.assertEqual(self.audio(), first + second + second)
        self.assertEqual(self.session()["duration_seconds"], 22)

    def test_disconnect_returns_without_waiting_for_inference_and_drains_tail(self):
        started = threading.Event()
        release = threading.Event()

        def slow(*args):
            started.set()
            release.wait(4)
            return [{"start": 0, "end": .1, "text": "saved after disconnect"}], "en", 1

        self.manager.transcribe.side_effect = slow
        pcm = b"\x01\x00" * 8000
        try:
            start = time.monotonic()
            with self.client.websocket_connect(self.url) as socket:
                self.receive(socket, "ready")
                socket.send_bytes(pcm)
                self.receive(socket, "progress")
            self.assertLess(time.monotonic() - start, 2)
            self.assertTrue(started.wait(2))
            self.assertEqual(self.audio(), pcm)
            self.assertIn((self.notebook_id, self.session_id), self.live_sessions)
            release.set()
            self.wait_until(lambda: not self.live_sessions)
            self.assertEqual(self.session()["status"], "stopped")
            self.assertEqual(len(self.session()["transcript"]), 1)
        finally:
            release.set()

    def test_live_recording_never_generates_summary_implicitly(self):
        with patch.object(main, "generate_notes") as notes:
            with self.client.websocket_connect(self.url) as socket:
                self.receive(socket, "ready")
                socket.send_bytes(b"\x01\x00" * (16000 * 20))
                self.receive(socket, "transcript")
                socket.send_json({"type": "stop"})
                self.receive(socket, "stopped")
        notes.assert_not_called()
        self.assertEqual(self.session()["notes_markdown"], "")

    def test_missing_model_fails_before_creating_audio_or_recording_state(self):
        self.manager.get.side_effect = RuntimeError("Download model first")
        with self.client.websocket_connect(self.url) as socket:
            error = self.receive(socket, "error")
        self.assertTrue(error["fatal"])
        self.assertIn("Download model", error["message"])
        self.assertEqual(self.session()["status"], "draft")
        self.assertFalse(self.session()["audio_file"])
        self.assertFalse(self.live_sessions)

    def test_disconnect_during_preflight_does_not_reserve_the_session(self):
        started = threading.Event()
        release = threading.Event()

        def slow_load(*args):
            started.set()
            release.wait(4)

        self.manager.get.side_effect = slow_load
        try:
            with self.client.websocket_connect(self.url):
                self.assertTrue(started.wait(4))
            self.wait_until(lambda: not self.live_sessions)
            self.assertEqual(self.session()["status"], "draft")
            self.assertFalse(self.session()["audio_file"])
        finally:
            release.set()

    def test_inference_timeout_keeps_audio_and_stop_completes(self):
        release = threading.Event()

        def stuck(*args):
            release.wait(4)
            return [], "", 0

        self.manager.transcribe.side_effect = stuck
        try:
            with patch.object(live, "TRANSCRIPTION_TIMEOUT", .1):
                with self.client.websocket_connect(self.url) as socket:
                    self.receive(socket, "ready")
                    socket.send_bytes(b"\x01\x00" * (16000 * 40))
                    self.receive(socket, "error")
                    socket.send_json({"type": "stop"})
                    stopped = self.receive(socket, "stopped")
            self.assertEqual(stopped["failed_chunks"], 2)
            self.assertEqual(len(self.audio()), 16000 * 40 * 2)
            self.assertEqual(self.manager.transcribe.call_count, 1)
        finally:
            release.set()

    def test_audio_over_one_hour_uses_incremental_ranges(self):
        self.manager.transcribe.return_value = [], "en", 1
        block = b"\x01\x00" * (16000 * 20)
        with self.client.websocket_connect(self.url) as socket:
            self.receive(socket, "ready")
            for _ in range(181):
                socket.send_bytes(block)
            socket.send_json({"type": "stop"})
            stopped = self.receive(socket, "stopped")
        self.assertEqual(stopped["received_seconds"], 3620)
        self.assertEqual(stopped["processed_seconds"], 3620)
        self.assertEqual(self.manager.transcribe.call_count, 181)
        path = self.store.notebook_dir(self.notebook_id) / self.session()["audio_file"]
        with wave.open(str(path), "rb") as audio:
            self.assertEqual(audio.getnframes(), 3620 * 16000)
        self.assertEqual(self.session()["duration_seconds"], 3620)

    def test_existing_recording_cannot_be_overwritten(self):
        path = self.store.notebook_dir(self.notebook_id) / "audio" / "existing.wav"
        path.write_bytes(b"preserve this recording")
        session = self.session()
        session.update(status="paused", audio_file="audio/existing.wav")
        self.store.save_session(session)
        with self.client.websocket_connect(self.url) as socket:
            error = self.receive(socket, "error")
        self.assertTrue(error["fatal"])
        self.assertEqual(path.read_bytes(), b"preserve this recording")
        self.manager.get.assert_not_called()

    def test_empty_stop_remains_a_reusable_draft(self):
        with self.client.websocket_connect(self.url) as socket:
            self.receive(socket, "ready")
            socket.send_json({"type": "stop"})
            stopped = self.receive(socket, "stopped")
        self.assertEqual(stopped["notebook"]["status"], "draft")
        self.assertEqual(self.session()["audio_file"], "")
        self.manager.transcribe.assert_not_called()

    def test_invalid_command_and_odd_pcm_are_visible_without_closing_recording(self):
        with self.client.websocket_connect(self.url) as socket:
            self.receive(socket, "ready")
            socket.send_text("not json")
            self.receive(socket, "warning")
            socket.send_bytes(b"\x01")
            error = self.receive(socket, "error")
            self.assertFalse(error["fatal"])
            socket.send_bytes(b"\x01\x00" * 8000)
            socket.send_json({"type": "stop"})
            stopped = self.receive(socket, "stopped")
        self.assertEqual(stopped["received_seconds"], .5)

    def test_audio_write_error_stops_capture_and_preserves_previous_frames(self):
        with self.client.websocket_connect(self.url) as socket:
            self.receive(socket, "ready")
            pcm = b"\x01\x00" * 8000
            socket.send_bytes(pcm)
            self.receive(socket, "progress")
            with patch.object(wave.Wave_write, "writeframes", side_effect=OSError("Disk full")):
                socket.send_bytes(pcm)
                error = self.receive(socket, "error")
                self.assertTrue(error["fatal"])
                self.assertIn("Disk full", error["message"])
                self.receive(socket, "stopped")
        self.assertEqual(self.audio(), pcm)
        self.assertFalse(self.live_sessions)


class WhisperCacheTests(unittest.TestCase):
    def test_partial_hub_metadata_loads_complete_runtime_files_with_native_mel_size(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            snapshot = root / "snapshots" / "cached-revision"
            snapshot.mkdir(parents=True)
            for filename in ("config.json", "model.bin", "tokenizer.json", "vocabulary.json"):
                (snapshot / filename).write_bytes(b"cached runtime file")
            downloads = WhisperDownloads()
            model = Mock()
            model.model.n_mels = 128
            model.feat_kwargs = {}
            with (patch("huggingface_hub.snapshot_download", side_effect=RuntimeError("IncompleteSnapshotError")),
                  patch.object(downloads, "_repo_dir", return_value=root),
                  patch("app.transcriber.whisper_downloads", downloads),
                  patch("faster_whisper.WhisperModel", return_value=model) as constructor):
                self.assertTrue(downloads.is_downloaded("distil-large-v3"))
                manager = WhisperManager()
                self.assertIs(manager.get("distil-large-v3"), model)
                constructor.assert_called_once_with(str(snapshot), device="cpu", compute_type="int8",
                                                    local_files_only=True)
                self.assertEqual(model.feature_extractor.mel_filters.shape[0], 128)
                self.assertIs(manager.get("distil-large-v3"), model)
                constructor.assert_called_once()

    def test_cache_without_vocabulary_is_not_downloaded(self):
        with tempfile.TemporaryDirectory() as directory:
            snapshot = Path(directory) / "snapshots" / "revision"
            snapshot.mkdir(parents=True)
            for filename in ("config.json", "model.bin", "tokenizer.json"):
                (snapshot / filename).write_bytes(b"cached runtime file")
            downloads = WhisperDownloads()
            with (patch("huggingface_hub.snapshot_download", return_value=str(snapshot)),
                  patch.object(downloads, "_repo_dir", return_value=Path(directory))):
                self.assertFalse(downloads.is_downloaded("tiny.en"))


class ApiTranscriptionTests(unittest.TestCase):
    def settings(self, **values):
        return {"transcription_engine": "api", "transcription_api_base_url": "https://example.com/v1",
                "transcription_api_model": "my-transcriber", "transcription_api_key": "private-key",
                "language": "en", **values}

    def wav(self, seconds: float = .25) -> bytes:
        output = io.BytesIO()
        with wave.open(output, "wb") as target:
            target.setnchannels(1)
            target.setsampwidth(2)
            target.setframerate(16000)
            target.writeframes(b"\x00\x00" * int(16000 * seconds))
        return output.getvalue()

    def response(self, data):
        response = MagicMock()
        response.__enter__.return_value.read.return_value = json.dumps(data).encode("utf-8")
        return response

    def test_request_uses_bearer_multipart_and_normalizes_segments(self):
        sent = []

        def open_request(request, timeout):
            sent.append(request)
            self.assertEqual(timeout, transcriber.TRANSCRIPTION_TIMEOUT)
            return self.response({"text": "A limit exists.", "language": "en", "segments": [
                {"start": 0.1, "end": 0.2, "text": "A limit exists."}]})

        with patch.object(transcriber, "build_opener") as opener:
            opener.return_value.open.side_effect = open_request
            rows, language, probability = transcriber.transcribe_pcm(
                Mock(), b"\x00\x00" * 4000, self.settings(), "epsilon delta")
        request = sent[0]
        self.assertEqual(request.full_url, "https://example.com/v1/audio/transcriptions")
        self.assertEqual(request.get_header("Authorization"), "Bearer private-key")
        self.assertIn(b'name="model"', request.data)
        self.assertIn(b"my-transcriber", request.data)
        self.assertIn(b'name="response_format"\r\n\r\njson', request.data)
        self.assertIn(b'name="prompt"', request.data)
        self.assertIn(b"epsilon delta", request.data)
        self.assertIn(b'name="file"', request.data)
        self.assertEqual(rows[0]["text"], "A limit exists.")
        self.assertEqual(language, "en")
        self.assertEqual(probability, 0)

    def test_saved_api_transcript_gets_stable_storage_fields(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "lecture.wav"
            path.write_bytes(self.wav())
            with patch.object(transcriber, "_request_transcription", return_value=(
                    [{"start": 1.2, "end": 2.5, "text": "Derivative."}], "en", .9)) as request:
                rows, language, probability = transcriber.transcribe_saved_file(
                    Mock(), str(path), self.settings(), "calculus")
        self.assertEqual(rows, [{"id": "seg-1", "start": 1.2, "end": 2.5,
                                 "clock": "00:01", "speaker": "Speaker 1", "text": "Derivative."}])
        self.assertEqual((language, probability), ("en", .9))
        self.assertEqual(request.call_args.args[-1], "calculus")

    def test_any_model_requests_json_and_uses_provider_duration(self):
        with patch.object(transcriber, "build_opener") as opener:
            opener.return_value.open.return_value = self.response(
                {"text": "Whole response.", "usage": {"seconds": 3.5}})
            rows, _, _ = transcriber._request_transcription(
                self.wav(), "lecture.wav",
                self.settings(transcription_api_model="another-model"), "auto")
        self.assertIn(b'name="response_format"\r\n\r\njson', opener.return_value.open.call_args.args[0].data)
        self.assertIn(b"another-model", opener.return_value.open.call_args.args[0].data)
        self.assertEqual(rows, [{"start": 0.0, "end": 3.5, "text": "Whole response."}])

    def test_assemblyai_options_map_to_pollinations_fields(self):
        sent = []

        def open_request(request, timeout):
            sent.append(request)
            return self.response({"text": "A limit exists.", "segments": [
                {"start": 0.1, "end": 0.2, "speaker": "A", "text": "A limit exists."}]})

        cases = [
            ("assemblyai/universal-3.5-pro", "standard", "json", False),
            ("assemblyai/universal-3.5-pro", "prompting", "json", True),
            ("assemblyai/universal-3.5-pro", "diarization", "diarized_json", False),
            ("assemblyai/universal-3.5-pro", "prompting_diarization", "diarized_json", True),
            ("assemblyai/universal-2", "standard", "json", False),
            ("assemblyai/universal-2", "diarization", "diarized_json", False),
        ]
        with patch.object(transcriber, "build_opener") as opener:
            opener.return_value.open.side_effect = open_request
            for model, mode, response_format, has_prompt in cases:
                transcriber._request_transcription(
                    self.wav(), "lecture.wav",
                    self.settings(transcription_api_model=model, transcription_mode=mode,
                                  transcription_prompt="epsilon"), "en", "epsilon")
                data = sent[-1].data
                self.assertIn(f'name="response_format"\r\n\r\n{response_format}'.encode(), data)
                self.assertEqual(b'name="prompt"' in data, has_prompt)

    def test_invalid_model_option_is_rejected(self):
        self.assertIn("supported transcription option", transcriber.transcription_settings_error(
            self.settings(transcription_api_model="assemblyai/universal-2", transcription_mode="prompting")))
        self.assertEqual(transcriber.transcription_settings_error(
            self.settings(transcription_api_model="assemblyai/universal-2", transcription_mode="diarization")), "")

    def test_custom_endpoint_and_optional_key(self):
        settings = self.settings(transcription_api_base_url="http://localhost:8123/v1/audio/transcriptions",
                                 transcription_api_key="", transcription_api_model="local-stt")
        self.assertEqual(transcriber.transcription_endpoint(settings), settings["transcription_api_base_url"])
        self.assertEqual(transcriber.transcription_settings_error(settings), "")
        with patch.object(transcriber, "build_opener") as opener:
            opener.return_value.open.return_value = self.response({"text": "Local response"})
            rows, _, _ = transcriber._request_transcription(self.wav(), "lecture.wav", settings, "auto")
        request = opener.return_value.open.call_args.args[0]
        self.assertIsNone(request.get_header("Authorization"))
        self.assertIn(b"local-stt", request.data)
        self.assertEqual(rows[0]["text"], "Local response")

    def test_upload_keeps_audio_media_type_for_saved_files(self):
        with patch.object(transcriber, "build_opener") as opener:
            opener.return_value.open.return_value = self.response({"text": "Lecture"})
            transcriber._request_transcription(b"audio", "lecture.mp3", self.settings(), "auto")
        self.assertIn(b"Content-Type: audio/mpeg", opener.return_value.open.call_args.args[0].data)

    def test_long_saved_audio_reports_progress_and_offsets(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "lecture.wav"
            path.write_bytes(self.wav(40))
            fractions = []
            with patch.object(transcriber, "MAX_AUDIO_BYTES", 1024 * 1024 + 60000), patch.object(
                    transcriber, "_request_transcription",
                    return_value=([{"start": .1, "end": .5, "text": "Part"}], "en", .8)) as request:
                segments, _, _ = transcriber.transcribe_saved_file(
                    Mock(), str(path), self.settings(), progress=fractions.append)
        self.assertGreater(request.call_count, 1)
        self.assertEqual(len(segments), request.call_count)
        self.assertGreater(segments[1]["start"], segments[0]["start"])
        self.assertEqual(fractions[-1], 1.0)
        self.assertEqual(fractions, sorted(fractions))

    def test_response_normalization_preserves_speakers_and_tolerates_bad_numbers(self):
        rows, language, probability = transcriber._normalize_response({
            "language": "en_us", "language_probability": "bad", "segments": [
                {"start": "bad", "end": 2, "speaker": "speaker_0", "text": "Hello"},
            ]}, 4)
        self.assertEqual(rows, [{"start": 0.0, "end": 2.0,
                                 "speaker": "speaker_0", "text": "Hello"}])
        self.assertEqual((language, probability), ("en_us", 0.0))

    def test_word_fallback_supports_word_field_and_spacing(self):
        rows, _, _ = transcriber._normalize_response({
            "words": [{"word": "Hello", "start": 0, "end": .4},
                      {"word": " world", "start": .4, "end": .8}],
        }, 1)
        self.assertEqual(rows[0], {"start": 0.0, "end": .8,
                                   "speaker": "", "text": "Hello world"})

    def test_invalid_url_and_provider_failure_never_echo_secret(self):
        with patch.object(transcriber, "build_opener") as opener:
            opener.return_value.open.side_effect = OSError("private-key leaked upstream")
            with self.assertRaises(TranscriptionError) as raised:
                transcriber.transcribe_pcm(Mock(), b"\x00\x00", self.settings())
        self.assertNotIn("private-key", str(raised.exception))
        with self.assertRaisesRegex(TranscriptionError, "without credentials"):
            transcriber.transcription_endpoint(self.settings(
                transcription_api_base_url="https://user:secret@example.com/v1"))


if __name__ == "__main__":
    unittest.main()
