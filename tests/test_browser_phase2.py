from __future__ import annotations

import asyncio
import json
import time
import unittest
from unittest.mock import patch

try:
    from tests.test_browser_phase1 import BrowserHarness, request
except ImportError:  # unittest discovery imports test modules top-level
    from test_browser_phase1 import BrowserHarness, request

from app import main as app_main

try:
    from playwright.sync_api import Error as PlaywrightError
    from playwright.sync_api import sync_playwright
except ImportError:  # pragma: no cover - optional dev dependency
    sync_playwright = None


def seed_transcript(notebook_id: str, *, enabled_as_source: bool = True) -> str:
    store = app_main.notebook_store
    notebook = store.get_metadata(notebook_id)
    session_id = notebook["active_session_id"]
    notebook["recording_session_id"] = ""
    store.save_notebook(notebook)
    session = store.get_session(notebook_id, session_id)
    session.update({
        "title": "Seeded lecture",
        "status": "complete",
        "duration_seconds": 125,
        "transcript": [{"id": "seg-1", "clock": "00:01", "speaker": "Speaker 1",
                        "text": "Limit laws in class."}],
        "raw_transcript": [{"id": "raw-1", "clock": "00:01", "speaker": "Speaker 1",
                            "text": "limit laws in class"}],
        "transcription_runs": [
            {"id": "run-old", "created_at": "2026-09-20T10:00:00Z", "model": "whisper-base",
             "kind": "live",
             "segments": [{"id": "seg-1", "clock": "00:01", "speaker": "Speaker 1",
                           "text": "Limit laws in class."}]},
            {"id": "run-new", "created_at": "2026-09-21T10:00:00Z", "model": "whisper-small",
             "kind": "full-audio-retranscription",
             "segments": [{"id": "seg-2", "clock": "00:02", "speaker": "Speaker 1",
                           "text": "Second working run."}]},
        ],
    })
    session["active_transcription_id"] = "run-new"
    session["transcript"] = list(session["transcription_runs"][1]["segments"])
    store.save_session(session)
    store.set_session_source(notebook_id, session_id, enabled_as_source)
    return session_id


@unittest.skipIf(sync_playwright is None, "playwright unavailable")
class Phase2BrowserTests(unittest.TestCase):
    harness: BrowserHarness

    @classmethod
    def setUpClass(cls) -> None:
        try:
            cls.harness = BrowserHarness()
        except (RuntimeError, PlaywrightError) as exc:
            raise unittest.SkipTest(f"Browser test stack unavailable: {exc}")

    @classmethod
    def tearDownClass(cls) -> None:
        cls.harness.stop()

    def new_page(self, **context_options):
        context = self.harness.browser.new_context(**context_options)
        self.addCleanup(context.close)
        return context.new_page()

    def wait_for_app(self, page) -> None:
        page.goto(self.harness.base)
        page.wait_for_selector(".app-shell", timeout=15000)
        page.wait_for_function(
            "document.querySelector('#backendStatus span').textContent !== 'Checking OpenCode'",
            timeout=15000)

    def select_notebook(self, page, notebook_id: str) -> None:
        page.click("#notebookDrawerButton")
        item = page.locator(f'[data-open-notebook="{notebook_id}"]')
        item.wait_for(state="visible", timeout=10000)
        item.click()
        page.wait_for_function(
            "document.querySelector('#libraryDrawer').classList.contains('hidden')",
            timeout=10000)
        page.wait_for_function(
            "document.querySelectorAll('.workspace-tab').length >= 1", timeout=10000)

    def open_session(self, page, notebook_id: str, session_id: str) -> None:
        self.select_notebook(page, notebook_id)
        page.locator(f'.source-main[data-open-session="{session_id}"]').click()
        page.wait_for_selector("#transcriptView .transcript-card.active", timeout=10000)

    def poll(self, probe, *, message: str, timeout: float = 20):
        deadline = time.time() + timeout
        latest = None
        while time.time() < deadline:
            latest = probe()
            if latest:
                return latest
            time.sleep(0.2)
        self.fail(f"Timed out waiting for {message}; last value: {latest!r}")

    def session_of(self, notebook_id: str, session_id: str) -> dict:
        status, body = request(
            "GET", f"{self.harness.base}/api/notebooks/{notebook_id}/sessions/{session_id}")
        return json.loads(body) if status == 200 else {}

    def test_01_three_stage_transcript_and_unchecked_delete(self):
        notebook_id = self.harness.new_notebook()
        self.addCleanup(self.harness.delete_notebook, notebook_id)
        session_id = seed_transcript(notebook_id, enabled_as_source=False)
        page = self.new_page(viewport={"width": 1440, "height": 950})
        self.wait_for_app(page)
        self.open_session(page, notebook_id, session_id)
        self.assertEqual(page.locator("#transcriptView .transcript-card").count(), 1)
        page.wait_for_function(
            "document.querySelector('#transcriptStream').innerText.includes('Second working run.')")
        self.assertEqual(page.locator("[data-transcript-tab]").all_inner_texts(),
                         ["Raw Transcript", "Processed", "Summary"])
        self.assertEqual(page.locator('[data-transcript-tab="runs"]').count(), 0)
        checkbox = page.locator(
            f'.source-item[data-session-id="{session_id}"] .session-source-check')
        self.assertFalse(checkbox.is_disabled(), "viewed transcript checkbox must stay interactive")
        self.assertFalse(checkbox.is_checked(), "viewed but unchecked transcript must not force-check")
        row = page.locator(f'#transcriptList [data-open-transcript="{session_id}"]')
        row.scroll_into_view_if_needed()
        row.click(button="right")
        delete_item = page.get_by_role("menuitem", name="Delete transcript", exact=True)
        delete_item.wait_for(timeout=5000)
        self.assertFalse(delete_item.is_disabled(),
                         "a viewed, non-recording transcript must be deletable")
        delete_item.dispatch_event("click")
        page.get_by_role("button", name="Delete transcript", exact=True).click()

        def session_gone():
            status, _ = request(
                "GET", f"{self.harness.base}/api/notebooks/{notebook_id}/sessions/{session_id}")
            return status == 404

        self.poll(session_gone, message="session deletion")
        page.wait_for_function(
            "document.querySelectorAll('#transcriptList .transcript-card').length === 0",
            timeout=10000)

    def test_02_summary_and_retranscribe_stay_separate(self):
        notebook_id = self.harness.new_notebook()
        self.addCleanup(self.harness.delete_notebook, notebook_id)
        session_id = seed_transcript(notebook_id)
        store = app_main.notebook_store
        audio = store.notebook_dir(notebook_id) / "audio"
        audio.mkdir(parents=True, exist_ok=True)
        (audio / "raw.wav").write_bytes(b"RIFF0000WAVE")
        session = store.get_session(notebook_id, session_id)
        session["audio_file"] = "audio/raw.wav"
        store.save_session(session)

        notes_calls: list[tuple[str, bool]] = []

        async def fake_notes(nid, sid, section="", live=False):
            notes_calls.append((section, live))
            return store.get(nid, sid)

        def explode(*args, **kwargs):
            raise AssertionError("summary generation must not transcribe audio")

        page = self.new_page(viewport={"width": 1440, "height": 950})
        self.wait_for_app(page)
        with patch.object(app_main, "generate_notes", fake_notes), \
                patch.object(app_main.whisper_manager, "transcribe_file", explode):
            self.open_session(page, notebook_id, session_id)
            with page.expect_response(lambda response: "/refresh" in response.url) as refresh:
                page.click('[data-transcript-tab="summary"]')
                page.click("#generateSessionSummaryButton")
            self.assertEqual(refresh.value.status, 200)
            self.poll(lambda: bool(notes_calls), message="summary request")

        def fake_transcribe(path, model, language, progress=None):
            if progress:
                progress(0.5)
            return ([{"id": "seg-3", "clock": "00:03", "speaker": "Speaker 1",
                      "text": "Third run from saved audio."}], "en", 0.92)

        class QuietIndexer:
            def start_session(self, *args, **kwargs):
                return None

        with patch.object(app_main.whisper_manager, "transcribe_file", fake_transcribe), \
                patch.object(app_main, "notebook_indexer", QuietIndexer()):
            with page.expect_response(
                    lambda response: "/retranscriptions" in response.url
                    and response.request.method == "POST"):
                page.click("#retranscribeRunButton")
            self.poll(lambda: len(self.session_of(notebook_id, session_id).get(
                "transcription_runs", [])) == 3, message="third transcription run")

        jobs = json.loads(request(
            "GET", f"{self.harness.base}/api/notebooks/{notebook_id}/retranscriptions")[1])
        self.assertEqual(jobs[0]["status"], "succeeded")
        self.assertEqual(jobs[0]["progress"], 100)
        self.assertEqual(len(self.session_of(notebook_id, session_id)["transcription_runs"]), 3)

    def test_03_clarified_generate_edit_and_persist(self):
        notebook_id = self.harness.new_notebook()
        self.addCleanup(self.harness.delete_notebook, notebook_id)
        session_id = seed_transcript(notebook_id)
        store = app_main.notebook_store

        async def fake_generate(nid, sid, instruction="", source_ids=None, progress=None, run_id=""):
            self.assertEqual(source_ids, [])
            if progress:
                progress(50, "Processing with model")
            await asyncio.sleep(0.4)
            return store.save_clarified_transcript(nid, sid, {
                "segments": [{"clock": "00:02", "speaker": "Speaker 1",
                              "text": "Clarified clean text."}],
                "based_on_run_id": "run-new", "generator": "test-model"})

        page = self.new_page(viewport={"width": 1440, "height": 950})
        self.wait_for_app(page)
        with patch.object(app_main, "generate_clarified_transcript", fake_generate):
            self.open_session(page, notebook_id, session_id)
            page.click('[data-transcript-tab="processed"]')
            page.click("#processScope")
            page.click("#scopeClearAll")
            page.click('#scopeDialogForm button[value="default"]')
            page.click("#processTranscriptButton")
            progress = page.locator("#clarifiedProgress")
            progress.wait_for(state="visible", timeout=5000)
            self.assertIn("model is working", progress.inner_text().lower())
            self.assertFalse(page.locator("#processTranscriptButton").is_enabled())
            textarea = page.locator("#clarifiedEditor .clarify-text").first
            textarea.wait_for(state="visible", timeout=10000)
            self.assertEqual(textarea.input_value(), "Clarified clean text.")
            self.assertFalse(progress.is_visible())
            textarea.fill("Edited clarified line.")
            self.assertTrue(page.locator("#saveClarifiedButton").is_enabled())
            page.click("#saveClarifiedButton")
            self.poll(lambda: [segment.get("text") for segment in
                               self.session_of(notebook_id, session_id).get(
                                   "clarified_transcript", {}).get("segments", [])]
                      == ["Edited clarified line."], message="clarified save")

        page.reload()
        self.wait_for_app(page)
        page.wait_for_selector('#transcriptView:not(.hidden) [data-transcript-tab="processed"]',
                               state="visible", timeout=15000)
        page.click('[data-transcript-tab="processed"]')
        textarea = page.locator("#clarifiedEditor .clarify-text").first
        textarea.wait_for(state="visible", timeout=15000)
        self.assertEqual(textarea.input_value(), "Edited clarified line.")

    def test_03b_background_clarification_survives_reload(self):
        notebook_id = self.harness.new_notebook()
        self.addCleanup(self.harness.delete_notebook, notebook_id)
        session_id = seed_transcript(notebook_id)
        store = app_main.notebook_store

        async def fake_generate(nid, sid, instruction="", source_ids=None, progress=None, run_id=""):
            if progress:
                progress(50, "Processing with model")
            await asyncio.sleep(3)
            return store.save_clarified_transcript(nid, sid, {
                "segments": [{"clock": "00:02", "speaker": "Speaker 1",
                              "text": "Background clarified text."}],
                "based_on_run_id": "run-new", "generator": "test-model"})

        page = self.new_page(viewport={"width": 1440, "height": 950})
        self.wait_for_app(page)
        with patch.object(app_main, "generate_clarified_transcript", fake_generate):
            self.open_session(page, notebook_id, session_id)
            page.click('[data-transcript-tab="processed"]')
            with page.expect_response(lambda response: "/clarified/generate" in response.url
                                      and response.request.method == "POST"):
                page.click("#processTranscriptButton")
            progress = page.locator("#clarifiedProgress")
            progress.wait_for(state="visible", timeout=5000)
            page.reload()
            self.wait_for_app(page)
            progress.wait_for(state="visible", timeout=10000)
            self.assertIn("Processing", progress.inner_text())
            textarea = page.locator("#clarifiedEditor .clarify-text").first
            textarea.wait_for(state="visible", timeout=15000)
            self.assertEqual(textarea.input_value(), "Background clarified text.")
            self.assertFalse(progress.is_visible())

    def test_04_background_refresh_preserves_transcript_scroll(self):
        notebook_id = self.harness.new_notebook()
        self.addCleanup(self.harness.delete_notebook, notebook_id)
        session_id = seed_transcript(notebook_id)
        store = app_main.notebook_store
        session = store.get_session(notebook_id, session_id)
        session["index_status"] = "indexing"
        session["transcript"] = [
            {"id": f"seg-{index}", "clock": f"00:{index:02d}",
             "speaker": "Speaker 1", "text": f"Transcript line {index}."}
            for index in range(60)
        ]
        session["raw_transcript"] = list(session["transcript"])
        store.save_session(session)

        page = self.new_page(viewport={"width": 1100, "height": 600})
        self.wait_for_app(page)
        self.open_session(page, notebook_id, session_id)
        page.evaluate("""() => {
            const workspace = document.querySelector('.transcript-workspace');
            const transcript = document.querySelector('[data-transcript-content="raw"]');
            workspace.scrollTop = 260;
            transcript.scrollTop = 180;
        }""")
        page.locator(f'#transcriptList [data-open-transcript="{session_id}"]').click(
            button="right")
        menu_item = page.get_by_role("menuitem", name="Delete transcript", exact=True)
        menu_item.wait_for(timeout=5000)
        positions = page.evaluate("""() => ({
            workspace: document.querySelector('.transcript-workspace').scrollTop,
            transcript: document.querySelector('[data-transcript-content="raw"]').scrollTop,
        })""")
        self.assertGreater(positions["workspace"], 0)
        self.assertGreater(positions["transcript"], 0)
        page.wait_for_timeout(2400)
        refreshed = page.evaluate("""() => ({
            workspace: document.querySelector('.transcript-workspace').scrollTop,
            transcript: document.querySelector('[data-transcript-content="raw"]').scrollTop,
        })""")
        self.assertEqual(refreshed, positions)
        self.assertTrue(menu_item.is_visible(),
                        "background refresh must not close the transcript context menu")

        page.keyboard.press("Escape")
        page.click('[data-transcript-tab="processed"]')
        store.save_clarified_transcript(notebook_id, session_id, {
            "segments": [{"clock": "00:01", "speaker": "Speaker 1",
                          "text": "Editable processed line."}],
            "based_on_run_id": "run-new", "generator": "test-model"})
        page.wait_for_timeout(2100)
        editor = page.locator("#clarifiedEditor .clarify-text").first
        editor.fill("Unsaved processed line.")
        editor.focus()
        page.wait_for_timeout(2100)
        self.assertEqual(editor.input_value(), "Unsaved processed line.")
        self.assertTrue(editor.evaluate("element => element === document.activeElement"),
                        "background refresh must preserve editor focus")

    def test_05_background_refresh_preserves_source_menu_and_chat_focus(self):
        notebook_id = self.harness.new_notebook()
        self.addCleanup(self.harness.delete_notebook, notebook_id)
        session_id = seed_transcript(notebook_id)
        store = app_main.notebook_store
        session = store.get_session(notebook_id, session_id)
        session["index_status"] = "indexing"
        store.save_session(session)

        page = self.new_page(viewport={"width": 1360, "height": 800})
        self.wait_for_app(page)
        self.open_session(page, notebook_id, session_id)
        page.evaluate("window.sourceNode = document.querySelector('.source-item[data-session-id]')")
        page.locator(f'.source-item[data-session-id="{session_id}"]').click(button="right")
        menu_item = page.get_by_role("menuitem", name="Delete transcript", exact=True)
        menu_item.wait_for(timeout=5000)
        session = store.get_session(notebook_id, session_id)
        session["index_status"] = "ready"
        store.save_session(session)
        page.wait_for_timeout(2300)
        self.assertTrue(menu_item.is_visible())
        self.assertTrue(page.evaluate("window.sourceNode === document.querySelector('.source-item[data-session-id]')"))
        self.assertIn("Indexed", page.locator(f'.source-item[data-session-id="{session_id}"]').inner_text())

        page.keyboard.press("Escape")
        page.locator('[data-tab-id="chat"]').click()
        composer = page.locator("#questionInput")
        composer.fill("Keep my current draft")
        composer.focus()
        page.wait_for_timeout(2300)
        self.assertEqual(composer.input_value(), "Keep my current draft")
        self.assertTrue(composer.evaluate("element => element === document.activeElement"))


if __name__ == "__main__":
    unittest.main()
