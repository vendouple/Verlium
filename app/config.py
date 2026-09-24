from __future__ import annotations

import json
import os
from pathlib import Path
from threading import RLock
from typing import Any


def _path_from_env(name: str, fallback: Path, legacy_name: str = "") -> Path:
    """Allow tests/deployments to point storage at an isolated directory."""
    value = os.environ.get(name, "").strip() or (os.environ.get(legacy_name, "").strip()
                                                   if legacy_name else "")
    return Path(value).expanduser() if value else fallback


ROOT = Path(__file__).resolve().parents[1]
WORKSPACE = ROOT.parent
STATIC_DIR = ROOT / "static"
LEGACY_TRANSCRIPTS_DIR = ROOT / "Transcripts"
_legacy_override = (os.environ.get("VERLIUM_TRANSCRIPTS_DIR", "").strip()
                    or os.environ.get("VERITY_TRANSCRIPTS_DIR", "").strip())
NOTEBOOKS_DIR = _path_from_env(
    "VERLIUM_NOTEBOOKS_DIR",
    Path(_legacy_override).expanduser() if _legacy_override else ROOT / "Notebooks",
    "VERITY_NOTEBOOKS_DIR",
)
# Temporary import compatibility for local extensions using the old symbol.
TRANSCRIPTS_DIR = NOTEBOOKS_DIR
SETTINGS_PATH = _path_from_env("VERLIUM_SETTINGS_PATH", ROOT / "settings.local.json",
                               "VERITY_SETTINGS_PATH")

DEFAULTS: dict[str, Any] = {
    "index_model": "pollinations/deepseek/deepseek-v4.1-flash",
    "ask_model": "pollinations/deepseek/deepseek-v4.1-flash",
    "study_model": "pollinations/deepseek/deepseek-v4.1-flash",
    "apps_model": "pollinations/deepseek/deepseek-v4.1-flash",
    "apps_reasoning_effort": "",
    "whisper_model": "distil-large-v3",
    "transcription_engine": "local",
    "transcription_api_base_url": "",
    "transcription_api_model": "",
    "transcription_api_key": "",
    "transcription_prompt": "",
    "transcription_mode": "standard",
    "language": "auto",
    "summary_interval_seconds": 30,
    "embedding_enabled": False,
    "embedding_base_url": "https://api.openai.com/v1",
    "embedding_model": "text-embedding-3-small",
    "embedding_api_key": "",
    "image_enabled": False,
    "image_base_url": "",
    "image_model": "",
    "image_size": "1024x1024",
    "image_api_key": "",
    "last_notebook_id": "",
}

SECRET_FIELDS = {"embedding_api_key", "image_api_key", "transcription_api_key"}
PUBLIC_FIELDS = set(DEFAULTS) - SECRET_FIELDS
_NOTEBOOK_KEYS = "_notebook_embedding_api_keys"
_NOTEBOOK_IMAGE_KEYS = "_notebook_image_api_keys"
_NOTEBOOK_TRANSCRIPTION_KEYS = "_notebook_transcription_api_keys"


def migrate_settings(values: dict[str, Any], legacy_chunk_seconds: int = 20) -> dict[str, Any]:
    """Read shipped chunk-count settings without changing their elapsed-time meaning."""
    result = {key: value for key, value in values.items() if key in DEFAULTS}
    if "apps_model" not in result and result.get("study_model"):
        result["apps_model"] = result["study_model"]
    if "summary_interval_seconds" not in result and "summary_every" in values:
        try:
            result["summary_interval_seconds"] = max(
                1, int(values["summary_every"]) * int(values.get("chunk_seconds", legacy_chunk_seconds)))
        except (TypeError, ValueError, OverflowError):
            result["summary_interval_seconds"] = DEFAULTS["summary_interval_seconds"]
    return result


def public_settings(settings: dict[str, Any]) -> dict[str, Any]:
    values = {**DEFAULTS, **migrate_settings(settings)}
    return {**{key: values[key] for key in PUBLIC_FIELDS},
            "embedding_api_key_set": bool(values.get("embedding_api_key")),
            "image_api_key_set": bool(values.get("image_api_key")),
            "transcription_api_key_set": bool(values.get("transcription_api_key"))}


class SettingsStore:
    def __init__(self, path: Path = SETTINGS_PATH) -> None:
        self.path = path
        self._lock = RLock()
        self.path.parent.mkdir(parents=True, exist_ok=True)

    def _read(self) -> dict[str, Any]:
        try:
            saved = json.loads(self.path.read_text(encoding="utf-8"))
            return saved if isinstance(saved, dict) else {}
        except (OSError, json.JSONDecodeError):
            return {}

    def _write(self, settings: dict[str, Any]) -> None:
        temp = self.path.with_suffix(".tmp")
        temp.write_text(json.dumps(settings, indent=2), encoding="utf-8")
        temp.replace(self.path)

    def load(self) -> dict[str, Any]:
        with self._lock:
            return {**DEFAULTS, **migrate_settings(self._read())}

    def effective(self, notebook: dict[str, Any]) -> dict[str, Any]:
        with self._lock:
            saved = self._read()
            settings = {**DEFAULTS, **migrate_settings(saved)}
            config = notebook.get("config", {})
            overrides = migrate_settings(config, saved.get("chunk_seconds", 20))
            if ("summary_interval_seconds" not in config and "chunk_seconds" in config
                    and "summary_every" not in config and "summary_every" in saved):
                overrides.update(migrate_settings({"summary_every": saved["summary_every"],
                                                   "chunk_seconds": config["chunk_seconds"]}))
            settings.update(overrides)
            keys = saved.get(_NOTEBOOK_KEYS, {})
            if isinstance(keys, dict) and notebook.get("id") in keys:
                settings["embedding_api_key"] = keys[notebook["id"]]
            image_keys = saved.get(_NOTEBOOK_IMAGE_KEYS, {})
            if isinstance(image_keys, dict) and notebook.get("id") in image_keys:
                settings["image_api_key"] = image_keys[notebook["id"]]
            transcription_keys = saved.get(_NOTEBOOK_TRANSCRIPTION_KEYS, {})
            if isinstance(transcription_keys, dict) and notebook.get("id") in transcription_keys:
                settings["transcription_api_key"] = transcription_keys[notebook["id"]]
            return settings

    def public(self) -> dict[str, Any]:
        return public_settings(self.load())

    def update(self, values: dict[str, Any]) -> dict[str, Any]:
        with self._lock:
            saved = self._read()
            settings = self.load()
            for key in PUBLIC_FIELDS:
                if key in values:
                    settings[key] = values[key]
            if values.get("embedding_clear_api_key"):
                settings["embedding_api_key"] = ""
            elif (values.get("embedding_api_key") or "").strip():
                settings["embedding_api_key"] = values["embedding_api_key"].strip()
            if values.get("image_clear_api_key"):
                settings["image_api_key"] = ""
            elif (values.get("image_api_key") or "").strip():
                settings["image_api_key"] = values["image_api_key"].strip()
            if values.get("transcription_clear_api_key"):
                settings["transcription_api_key"] = ""
            elif (values.get("transcription_api_key") or "").strip():
                settings["transcription_api_key"] = values["transcription_api_key"].strip()
            if isinstance(saved.get(_NOTEBOOK_KEYS), dict):
                settings[_NOTEBOOK_KEYS] = saved[_NOTEBOOK_KEYS]
            if isinstance(saved.get(_NOTEBOOK_IMAGE_KEYS), dict):
                settings[_NOTEBOOK_IMAGE_KEYS] = saved[_NOTEBOOK_IMAGE_KEYS]
            if isinstance(saved.get(_NOTEBOOK_TRANSCRIPTION_KEYS), dict):
                settings[_NOTEBOOK_TRANSCRIPTION_KEYS] = saved[_NOTEBOOK_TRANSCRIPTION_KEYS]
            self._write(settings)
            return self.public()

    def update_notebook(self, notebook_id: str, current_config: dict[str, Any],
                        values: dict[str, Any]) -> dict[str, Any]:
        """Keep credentials outside notebook payloads, including explicit empty overrides."""
        with self._lock:
            saved = self._read()
            keys = dict(saved.get(_NOTEBOOK_KEYS) or {})
            image_keys = dict(saved.get(_NOTEBOOK_IMAGE_KEYS) or {})
            transcription_keys = dict(saved.get(_NOTEBOOK_TRANSCRIPTION_KEYS) or {})
            if values.get("embedding_clear_api_key"):
                keys[notebook_id] = ""
            elif (values.get("embedding_api_key") or "").strip():
                keys[notebook_id] = values["embedding_api_key"].strip()
            elif current_config.get("embedding_api_key"):
                keys.setdefault(notebook_id, current_config["embedding_api_key"])
            if values.get("image_clear_api_key"):
                image_keys[notebook_id] = ""
            elif (values.get("image_api_key") or "").strip():
                image_keys[notebook_id] = values["image_api_key"].strip()
            elif current_config.get("image_api_key"):
                image_keys.setdefault(notebook_id, current_config["image_api_key"])
            if values.get("transcription_clear_api_key"):
                transcription_keys[notebook_id] = ""
            elif (values.get("transcription_api_key") or "").strip():
                transcription_keys[notebook_id] = values["transcription_api_key"].strip()
            elif current_config.get("transcription_api_key"):
                transcription_keys.setdefault(notebook_id, current_config["transcription_api_key"])
            if (keys != saved.get(_NOTEBOOK_KEYS, {})
                    or image_keys != saved.get(_NOTEBOOK_IMAGE_KEYS, {})
                    or transcription_keys != saved.get(_NOTEBOOK_TRANSCRIPTION_KEYS, {})):
                saved[_NOTEBOOK_KEYS] = keys
                saved[_NOTEBOOK_IMAGE_KEYS] = image_keys
                saved[_NOTEBOOK_TRANSCRIPTION_KEYS] = transcription_keys
                self._write(saved)
            config = migrate_settings(current_config, saved.get("chunk_seconds", 20))
            config.pop("embedding_api_key", None)
            config.pop("image_api_key", None)
            config.pop("transcription_api_key", None)
            config.update({key: value for key, value in values.items() if key in PUBLIC_FIELDS})
            effective = self.effective({"id": notebook_id, "config": config})
            return public_settings(effective)


settings_store = SettingsStore()


def effective_settings(notebook: dict[str, Any]) -> dict[str, Any]:
    return settings_store.effective(notebook)
