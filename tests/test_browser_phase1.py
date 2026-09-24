from __future__ import annotations

import json
import os
import socket
import tempfile
import threading
import time
import unittest
import urllib.request
from pathlib import Path
from unittest.mock import patch

_BROWSER_DATA_DIR = tempfile.TemporaryDirectory(prefix="verlium-browser-data-")
os.environ.setdefault("VERLIUM_NOTEBOOKS_DIR", str(Path(_BROWSER_DATA_DIR.name) / "Notebooks"))
os.environ.setdefault("VERLIUM_SETTINGS_PATH", str(Path(_BROWSER_DATA_DIR.name) / "settings.local.json"))

try:
    import uvicorn
    from playwright.sync_api import Error as PlaywrightError
    from playwright.sync_api import sync_playwright
except ImportError as exc:  # pragma: no cover - optional dev dependency
    uvicorn = None
    sync_playwright = None
    PLAYWRIGHT_IMPORT_ERROR = str(exc)
else:
    PLAYWRIGHT_IMPORT_ERROR = ""

from app import config as app_config

# Discovery can import another app module before this test, so environment variables alone
# are not enough to guarantee that browser writes stay in the disposable test directory.
app_config.NOTEBOOKS_DIR = Path(os.environ["VERLIUM_NOTEBOOKS_DIR"])
app_config.SETTINGS_PATH = Path(os.environ["VERLIUM_SETTINGS_PATH"])
app_config.settings_store = app_config.SettingsStore(app_config.SETTINGS_PATH)

from app import main as app_main
from app import artifacts as artifact_service


def free_port() -> int:
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def request(method: str, url: str, payload: dict | None = None) -> tuple[int, bytes]:
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    req = urllib.request.Request(url, data=data, method=method,
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=15) as response:
            return response.status, response.read()
    except urllib.error.HTTPError as error:
        return error.code, error.read()


class BrowserHarness:
    """Uvicorn in a background thread plus one Playwright browser for the class."""

    def __init__(self) -> None:
        self.port = free_port()
        self.base = f"http://127.0.0.1:{self.port}"
        config = uvicorn.Config(app_main.app, host="127.0.0.1", port=self.port,
                                log_level="warning")
        self.server = uvicorn.Server(config)
        self.thread = threading.Thread(target=self.server.run, daemon=True,
                                       name="browser-test-server")
        self.thread.start()
        deadline = time.time() + 20
        while time.time() < deadline and not self.server.started:
            time.sleep(0.05)
        if not self.server.started:
            raise RuntimeError("Test server did not start")
        self.playwright = sync_playwright().start()
        self.browser = self.playwright.chromium.launch()

    def stop(self) -> None:
        self.browser.close()
        self.playwright.stop()
        self.server.should_exit = True
        self.thread.join(timeout=10)

    def new_notebook(self) -> str:
        status, body = request("POST", f"{self.base}/api/notebooks", {})
        if status != 200:
            raise RuntimeError(f"Could not create notebook: {status} {body[:200]!r}")
        return json.loads(body)["id"]

    def delete_notebook(self, notebook_id: str) -> None:
        request("DELETE", f"{self.base}/api/notebooks/{notebook_id}")

    def workspace_of(self, notebook_id: str) -> dict:
        status, body = request("GET", f"{self.base}/api/notebooks/{notebook_id}/workspace")
        if status != 200:
            raise RuntimeError(f"Could not read workspace: {status}")
        return json.loads(body)


@unittest.skipIf(sync_playwright is None, f"playwright unavailable: {PLAYWRIGHT_IMPORT_ERROR}")
class Phase1BrowserTests(unittest.TestCase):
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
        page = context.new_page()
        return page

    def wait_for_app(self, page) -> None:
        page.goto(self.harness.base)
        page.wait_for_selector(".app-shell", timeout=15000)
        page.wait_for_function(
            "document.querySelector('#backendStatus span').textContent !== 'Checking OpenCode'",
            timeout=15000)
        page.wait_for_selector("#notebookDrawerButton", state="attached", timeout=15000)

    def wait_workspace(self, notebook_id: str, predicate, timeout: float = 10) -> dict:
        deadline = time.time() + timeout
        latest: dict = {}
        while time.time() < deadline:
            latest = self.harness.workspace_of(notebook_id)
            if predicate(latest):
                return latest
            time.sleep(0.2)
        self.fail(f"workspace condition not met within {timeout}s: {latest}")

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

    def test_01_theme_defaults_to_system_and_explicit_choice_persists(self):
        page = self.new_page(color_scheme="dark", viewport={"width": 1280, "height": 800})
        self.wait_for_app(page)
        self.assertEqual(page.title(), "Verlium Source Notebook")
        self.assertEqual(page.locator(".topbar .brand b").inner_text(), "Verlium")
        self.assertEqual(page.evaluate("document.documentElement.dataset.theme"), "dark")
        self.assertEqual(page.evaluate("document.documentElement.dataset.themePreference"), "system")
        page.click("#themeButton")
        page.get_by_role("menuitem", name="Light", exact=True).click()
        self.assertEqual(page.evaluate("document.documentElement.dataset.theme"), "light")
        page.reload()
        page.wait_for_selector(".app-shell")
        self.assertEqual(page.evaluate("document.documentElement.dataset.theme"), "light")
        self.assertEqual(page.evaluate("localStorage.getItem('verlium.theme')"), "light")
        self.assertEqual(page.evaluate("document.documentElement.dataset.themePreference"), "light")

    def test_02_workspace_tabs_and_split_survive_reload(self):
        notebook_id = self.harness.new_notebook()
        self.addCleanup(self.harness.delete_notebook, notebook_id)
        page = self.new_page(viewport={"width": 1360, "height": 900})
        self.wait_for_app(page)
        self.select_notebook(page, notebook_id)
        page.click("#addTabButton")
        page.get_by_role("menuitem", name="Summary", exact=True).click()
        page.wait_for_function("document.querySelectorAll('.workspace-tab').length === 2")
        self.wait_workspace(notebook_id, lambda w: sum(len(group["tabs"]) for group in w["groups"]) == 2)
        page.locator('[data-tab-id="chat"]').focus()
        page.keyboard.press("Shift+F10")
        page.get_by_role("menuitem", name="Move to new group right", exact=True).click()
        page.wait_for_function("!document.querySelector('#secondaryPane').classList.contains('hidden')")
        workspace = self.wait_workspace(notebook_id, lambda w: len(w["groups"]) == 2)
        self.assertEqual(workspace["groups"][1]["active_tab_id"], "chat")
        page.reload()
        page.wait_for_selector(".workspace-tab")
        self.assertEqual(page.locator(".workspace-tab").count(), 2)
        self.assertEqual(page.locator(".pane-collapse").count(), 0)
        self.assertEqual(len(self.harness.workspace_of(notebook_id)["groups"]), 2)

    def test_03_source_row_keyboard_menu_preview_and_download(self):
        notebook_id = self.harness.new_notebook()
        self.addCleanup(self.harness.delete_notebook, notebook_id)
        with tempfile.TemporaryDirectory() as directory:
            notes = Path(directory) / "browser_notes.md"
            notes.write_text("# Browser notes\n\nLimit laws for browser testing.\n", encoding="utf-8")
            status, _ = request("POST", f"{self.harness.base}/api/notebooks/{notebook_id}/sources",
                                {"kind": "path", "path": str(notes), "title": "Browser notes"})
            self.assertEqual(status, 200)
            page = self.new_page(viewport={"width": 1360, "height": 900})
            self.wait_for_app(page)
            self.select_notebook(page, notebook_id)
            row = page.locator(".source-main[data-open-source]").first
            row.wait_for(timeout=10000)
            row.focus()
            page.keyboard.press("Shift+F10")
            page.get_by_role("menuitem", name="Preview", exact=True).wait_for(timeout=5000)
            page.get_by_role("menuitem", name="Preview", exact=True).click()
            page.wait_for_function("document.querySelector('#previewDialog').open === true")
            page.wait_for_function(
                "document.querySelector('#textViewer').innerText.includes('Limit laws')",
                timeout=10000)
            page.evaluate("document.querySelector('#closePreview').click()")
            source_id = page.locator(".source-main[data-open-source]").first.get_attribute("data-open-source")
            status, body = request(
                "GET", f"{self.harness.base}/api/notebooks/{notebook_id}/sources/{source_id}/download")
            self.assertEqual(status, 200)
            self.assertIn(b"Limit laws", body)

    def test_04_mobile_navigation_switches_panels(self):
        page = self.new_page(viewport={"width": 390, "height": 780})
        self.wait_for_app(page)
        page.locator('[data-mobile-panel="sources"]').click()
        page.wait_for_function("document.querySelector('[data-panel=sources]').classList.contains('active')")
        page.locator('[data-mobile-panel="studio"]').click()
        page.wait_for_function("document.querySelector('[data-panel=studio]').classList.contains('active')")
        page.locator('[data-mobile-panel="work"]').click()
        page.wait_for_function("document.querySelector('[data-panel=work]').classList.contains('active')")

    def test_05_dark_theme_key_surfaces_meet_contrast(self):
        context = self.harness.browser.new_context(viewport={"width": 1280, "height": 800})
        self.addCleanup(context.close)
        context.add_init_script("localStorage.setItem('verlium.theme','dark')")
        page = context.new_page()
        self.wait_for_app(page)
        self.assertEqual(page.evaluate("document.documentElement.dataset.theme"), "dark")
        report = page.evaluate("""() => {
          const lum = c => { const m = c.match(/\\d+/g) || ['0','0','0']; const [r,g,b] =
            m.slice(0,3).map(Number).map(v => { v/=255; return v <= .03928 ? v/12.92 : Math.pow((v+.055)/1.055,2.4) });
            return .2126*r+.7152*g+.0722*b }
          const ratio = (a,b) => { const xs = [lum(a), lum(b)].sort((m,n)=>n-m); return (xs[0]+.05)/(xs[1]+.05) }
          const style = el => el ? getComputedStyle(el) : null
          const out = []
          const push = (name, el, bgEl) => { if (!el) return; const s = style(el);
            const bg = bgEl ? style(bgEl).backgroundColor : s.backgroundColor;
            out.push({name, ratio: ratio(s.color, bg)}) }
          push('body', document.body, document.body)
          push('primary', document.querySelector('.primary-button'))
          push('active tab', document.querySelector('.workspace-tab.active'))
          push('source badge', document.querySelector('.source-kind'))
          return out
        }""")
        for entry in report:
            self.assertGreaterEqual(round(entry["ratio"], 2), 4.5, entry)

    def test_06_library_is_full_page_and_restores_navigation(self):
        notebook_id = self.harness.new_notebook()
        self.addCleanup(self.harness.delete_notebook, notebook_id)
        page = self.new_page(viewport={"width": 1360, "height": 900})
        self.wait_for_app(page)
        page.click("#notebookDrawerButton")
        page.wait_for_selector("#libraryDrawer", state="visible")
        self.assertTrue(page.url.endswith("/notebooks"))
        box = page.locator("#libraryDrawer").bounding_box()
        self.assertGreaterEqual(box["width"], 1300)
        page.locator(f'[data-open-notebook="{notebook_id}"]').click()
        page.wait_for_function(
            "document.querySelector('#libraryDrawer').classList.contains('hidden')")
        self.assertTrue(page.url.endswith(f"/notebooks/{notebook_id}"))
        page.go_back()
        page.wait_for_selector("#libraryDrawer", state="visible")
        self.assertTrue(page.url.endswith("/notebooks"))

    def test_07_delete_uses_accessible_application_dialog(self):
        notebook_id = self.harness.new_notebook()
        self.addCleanup(self.harness.delete_notebook, notebook_id)
        page = self.new_page(viewport={"width": 1360, "height": 900})
        self.wait_for_app(page)
        self.select_notebook(page, notebook_id)
        page.click("#notebookDrawerButton")
        page.locator(f'[data-delete-notebook="{notebook_id}"]').click()
        dialog = page.locator("#actionDialog")
        self.assertTrue(dialog.evaluate("element => element.open"))
        self.assertEqual(page.locator("#actionDialogTitle").inner_text(), "Delete notebook?")
        self.assertEqual(page.evaluate("document.activeElement.id"), "actionDialogConfirm")
        page.keyboard.press("Escape")
        self.assertFalse(dialog.evaluate("element => element.open"))

    def test_08_apps_builder_generates_and_reopens_saved_material(self):
        notebook_id = self.harness.new_notebook()
        self.addCleanup(self.harness.delete_notebook, notebook_id)
        page = self.new_page(viewport={"width": 1360, "height": 900})
        self.wait_for_app(page)
        self.select_notebook(page, notebook_id)
        self.assertEqual(page.locator("#studioPanel h2").inner_text(), "Apps")
        self.assertEqual(page.locator("#studioAddSourceButton").count(), 0)
        self.assertIn("More apps coming soon", page.locator(".coming-app-card").inner_text())
        page.locator('[data-artifact-kind="study_guide"]').click()
        self.assertTrue(page.locator("#builderDialog").evaluate("element => element.open"))
        dialog_box = page.locator("#builderDialog").bounding_box()
        self.assertGreater(dialog_box["width"], 900)
        page.locator('#artifactBuilderForm textarea[name="instruction"]').fill("Explain limits clearly")
        payload = {
            "version": 1, "title": "Limits guide", "overview": "A focused review.",
            "learning_objectives": ["Evaluate basic limits"],
            "concept_map": {"summary": "Limits describe approach.", "concepts": []},
            "core_concepts": [{"title": "Approach", "body": "A limit describes nearby behavior.", "citations": []}],
            "formula_sheet": [], "worked_examples": [], "common_mistakes": [],
            "recall_checks": [], "mastery_checklist": ["Explain a limit"], "next_actions": [],
        }
        with patch.object(artifact_service.ai, "run_json", return_value=payload):
            page.locator("#artifactBuilderForm [data-generate-artifact]").click()
            page.wait_for_function(
                "document.querySelectorAll('.saved-material').length === 1",
                timeout=10000)
            page.wait_for_function(
                "['ready','failed','interrupted','cancelled'].some(status => document.querySelector('.saved-material small').textContent.includes(status))",
                timeout=10000)
        page.locator("#savedMaterials summary").click()
        self.assertIn("ready", page.locator(".saved-material").inner_text())
        page.locator(".saved-material-open").click()
        page.wait_for_selector(".artifact-view .study-guide", timeout=10000)
        self.assertIn("Limits guide", page.locator(".artifact-view").inner_text())
        self.assertEqual(page.locator('[data-tab-id^="artifact:"]').count(), 1)

    def test_09_infographic_builder_and_shared_generation_settings(self):
        notebook_id = self.harness.new_notebook()
        self.addCleanup(self.harness.delete_notebook, notebook_id)
        page = self.new_page(viewport={"width": 1360, "height": 900})
        self.wait_for_app(page)
        self.select_notebook(page, notebook_id)
        page.locator('[data-artifact-kind="image"]').click()
        page.locator("#builderDialog").wait_for(state="visible")
        self.assertEqual(page.locator('[name="orientation"]').input_value(), "landscape")
        self.assertEqual(page.locator('[name="visual_style"]').input_value(), "auto")
        self.assertEqual(page.locator('[name="detail"]').input_value(), "standard")
        self.assertEqual(page.locator('#artifactBuilderForm [name="image_base_url"]').count(), 0)
        self.assertEqual(page.locator("#builderSourceList").count(), 1)
        page.locator("#builderDialog .builder-close").click()
        self.assertEqual(page.locator("#appsModel").count(), 1)
        self.assertEqual(page.locator("#inlineChatImagesToggle").count(), 1)
        self.assertEqual(page.locator("#imageBaseUrl").count(), 1)
        image_settings = page.locator(".image-settings-section")
        semantic_search = page.locator(".embedding-section")
        self.assertGreater(image_settings.evaluate("el => [...el.parentElement.children].indexOf(el)"),
                           semantic_search.evaluate("el => [...el.parentElement.children].indexOf(el)"))

    def test_10_whisper_selector_shows_downloaded_model(self):
        notebook_id = self.harness.new_notebook()
        self.addCleanup(self.harness.delete_notebook, notebook_id)
        page = self.new_page(viewport={"width": 1360, "height": 900})
        self.wait_for_app(page)
        self.select_notebook(page, notebook_id)
        page.click("#addTabButton")
        page.get_by_role("menuitem", name="Transcript", exact=True).click()
        page.wait_for_selector("#transcriptionSettingsForm", state="visible")
        page.locator("#whisperSelect").wait_for(state="visible")
        downloaded = page.locator('#whisperSelect option:checked').inner_text()
        self.assertIn("Downloaded", downloaded)
        self.assertIn("Downloaded and ready", page.locator("#whisperState").inner_text())

    def test_10b_api_transcription_settings_are_redacted_and_persist(self):
        notebook_id = self.harness.new_notebook()
        self.addCleanup(self.harness.delete_notebook, notebook_id)
        page = self.new_page(viewport={"width": 1360, "height": 900})
        self.wait_for_app(page)
        self.select_notebook(page, notebook_id)
        page.click("#studioRecordButton")
        page.select_option("#transcriptionEngine", "api")
        page.wait_for_selector("#apiTranscriptionFields", state="visible")
        page.fill("#transcriptionApiBaseUrl", "https://example.com/v1")
        page.fill("#transcriptionApiModel", "my-custom-model")
        page.fill("#transcriptionApiKey", "browser-transcription-secret")
        page.fill("#transcriptionPrompt", "epsilon delta and L'Hopital")
        with page.expect_response(lambda response: response.url.endswith(
                f"/api/notebooks/{notebook_id}/settings") and response.request.method == "PUT") as saved:
            page.locator('#transcriptionSettingsForm button[type="submit"]').click()
        self.assertEqual(saved.value.status, 200)
        self.assertNotIn("browser-transcription-secret", saved.value.text())
        page.reload()
        page.wait_for_selector("#transcriptionSettingsForm", state="visible", timeout=15000)
        self.assertEqual(page.locator("#transcriptionEngine").input_value(), "api")
        self.assertEqual(page.locator("#transcriptionApiModel").input_value(), "my-custom-model")
        self.assertEqual(page.locator("#transcriptionApiBaseUrl").input_value(), "https://example.com/v1")
        self.assertEqual(page.locator("#transcriptionApiKey").input_value(), "")
        self.assertIn("Saved API key is set", page.locator("#transcriptionKeyStatus").inner_text())
        status, body = request("GET", f"{self.harness.base}/api/notebooks/{notebook_id}")
        self.assertEqual(status, 200)
        self.assertNotIn(b"browser-transcription-secret", body)

    def test_11_saved_material_has_mouse_and_keyboard_action_menus(self):
        notebook_id = self.harness.new_notebook()
        self.addCleanup(self.harness.delete_notebook, notebook_id)
        family = artifact_service.artifact_store.create_family(
            notebook_id, "quiz", {}, {}, title="Menu quiz")
        revision = artifact_service.artifact_store.create_revision(
            notebook_id, family, {}, {})
        revision.update({"status": "ready", "content": {"version": 1,
                         "difficulty": "medium", "questions": []}})
        artifact_service.artifact_store.save_revision(notebook_id, revision)
        artifact_service.artifact_store.publish_revision(
            notebook_id, family["family_id"], revision["id"])
        page = self.new_page(viewport={"width": 1360, "height": 900})
        self.wait_for_app(page)
        self.select_notebook(page, notebook_id)
        page.locator("#savedMaterials summary").click()
        card = page.locator(".saved-material").first
        opener = card.locator(".saved-material-open")
        opener.focus()
        page.keyboard.press("Shift+F10")
        page.get_by_role("menuitem", name="Open", exact=True).wait_for(timeout=5000)
        page.keyboard.press("Escape")
        card.click(button="right")
        page.get_by_role("menuitem", name="Delete material", exact=True).wait_for(timeout=5000)
        card_box = card.bounding_box()
        actions_box = card.locator(".saved-material-actions").bounding_box()
        self.assertLessEqual(actions_box["x"] + actions_box["width"],
                             card_box["x"] + card_box["width"] + 1)


if __name__ == "__main__":
    unittest.main()
