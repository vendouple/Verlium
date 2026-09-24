from __future__ import annotations

import json
import hashlib
import os
import re
import shutil
import time
from datetime import datetime, timezone
from pathlib import Path
from threading import RLock
from typing import Any
from uuid import uuid4

from .config import LEGACY_TRANSCRIPTS_DIR, NOTEBOOKS_DIR
from .schema import (CHAT_SCHEMA, NOTEBOOK_SCHEMA, SESSION_SCHEMA, SchemaError,
                     default_studio_state, default_workspace, empty_clarified, empty_notebook_summary, migrate_chat,
                     migrate_notebook, migrate_notebook_summary, migrate_session,
                     new_id, validate_session_integrity, validate_studio_state, validate_workspace)


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat()


def _valid_id(value: str) -> bool:
    return bool(re.fullmatch(r"[a-f0-9-]{36}", value))


class ConflictError(RuntimeError):
    """A compare-and-swap writer lost the race; retry from current state."""


_MIGRATION_LOCK = RLock()


def _replace_path_values(value: Any, old: str, new: str) -> Any:
    if isinstance(value, dict):
        return {key: _replace_path_values(item, old, new) for key, item in value.items()}
    if isinstance(value, list):
        return [_replace_path_values(item, old, new) for item in value]
    if isinstance(value, str):
        replaced = value.replace(old, new)
        return replaced.replace(old.replace("\\", "/"), new.replace("\\", "/"))
    return value


def _write_json(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_text(json.dumps(value, indent=2, ensure_ascii=False), encoding="utf-8")
    os.replace(temporary, path)


def _rewrite_json_paths(directory: Path, old_root: Path, new_root: Path) -> None:
    old = str(old_root.resolve())
    new = str(new_root.resolve())
    for path in directory.rglob("*.json"):
        try:
            value = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            continue
        rewritten = _replace_path_values(value, old, new)
        if rewritten != value:
            _write_json(path, rewritten)


def _validate_notebook_tree(directory: Path, notebook_id: str,
                            final_directory: Path | None = None) -> None:
    notebook = migrate_notebook(json.loads((directory / "notebook.json").read_text(encoding="utf-8")))
    if notebook.get("id") != notebook_id:
        raise SchemaError("Notebook directory and metadata IDs do not match")
    for summary in notebook.get("sessions", []):
        session = migrate_session(json.loads(
            (directory / "sessions" / f"{summary['id']}.json").read_text(encoding="utf-8")))
        validate_session_integrity(session)
        audio = session.get("audio_file", "")
        if audio and not Path(audio).is_absolute() and not (directory / audio).exists():
            raise SchemaError(f"Referenced audio is missing for session {summary['id']}")
    for summary in notebook.get("chats", []):
        migrate_chat(json.loads(
            (directory / "chats" / f"{summary['id']}.json").read_text(encoding="utf-8")))
    for source in notebook.get("sources", []):
        raw_path = str(source.get("path", "") or "")
        if not raw_path:
            continue
        source_path = Path(raw_path)
        if source_path.is_absolute() and final_directory:
            try:
                relative = source_path.resolve().relative_to(final_directory.resolve())
            except ValueError:
                continue
            source_path = directory / relative
        elif not source_path.is_absolute():
            source_path = directory / source_path
        if not source_path.exists():
            raise SchemaError(
                f"Referenced source file is missing: {source.get('title', source.get('id', 'source'))}")


def _tree_digest(directory: Path, rewrite_from: Path | None = None,
                 rewrite_to: Path | None = None) -> str:
    digest = hashlib.sha256()
    for path in sorted(item for item in directory.rglob("*") if item.is_file()
                       and not item.name.startswith(".migration")):
        digest.update(path.relative_to(directory).as_posix().encode("utf-8"))
        data = path.read_bytes()
        if path.suffix.casefold() == ".json":
            try:
                value = json.loads(data.decode("utf-8"))
                if rewrite_from and rewrite_to:
                    value = _replace_path_values(value, str(rewrite_from.resolve()),
                                                 str(rewrite_to.resolve()))
                data = json.dumps(value, sort_keys=True, ensure_ascii=False).encode("utf-8")
            except (UnicodeDecodeError, json.JSONDecodeError):
                pass
        digest.update(data)
    return digest.hexdigest()


def migrate_legacy_notebooks(legacy_root: Path = LEGACY_TRANSCRIPTS_DIR,
                             target_root: Path = NOTEBOOKS_DIR) -> dict[str, Any]:
    """Copy, validate, atomically promote, and archive legacy notebook trees."""
    legacy_root = legacy_root.resolve()
    target_root = target_root.resolve()
    result: dict[str, Any] = {
        "migrated": [], "already_present": [], "conflicts": [], "errors": [],
    }
    if legacy_root == target_root or not legacy_root.exists():
        target_root.mkdir(parents=True, exist_ok=True)
        return result
    with _MIGRATION_LOCK:
        target_root.mkdir(parents=True, exist_ok=True)
        journal_path = target_root / ".migration-journal.json"
        archive_root = legacy_root / ".migrated"
        candidates = [path for path in legacy_root.iterdir()
                      if path.is_dir() and _valid_id(path.name) and (path / "notebook.json").is_file()]
        for source in candidates:
            notebook_id = source.name
            target = target_root / notebook_id
            stage = target_root / f".migration-{notebook_id}"
            record = {"notebook_id": notebook_id, "source": str(source),
                      "target": str(target), "status": "preparing", "updated_at": utc_now()}
            _write_json(journal_path, record)
            if target.exists():
                try:
                    _validate_notebook_tree(target, notebook_id, target)
                    same = _tree_digest(source, source, target) == _tree_digest(target)
                except (OSError, json.JSONDecodeError, SchemaError, KeyError):
                    same = False
                if not same:
                    record.update(status="conflict", reason="Both roots contain different notebook data")
                    _write_json(journal_path, record)
                    result["conflicts"].append(notebook_id)
                    continue
                result["already_present"].append(notebook_id)
            else:
                try:
                    if stage.exists():
                        shutil.rmtree(stage)
                    _validate_notebook_tree(source, notebook_id, source)
                    shutil.copytree(source, stage, copy_function=shutil.copy2)
                    _rewrite_json_paths(stage, source, target)
                    _validate_notebook_tree(stage, notebook_id, target)
                    record.update(status="promoting")
                    _write_json(journal_path, record)
                    os.replace(stage, target)
                    _validate_notebook_tree(target, notebook_id, target)
                    _write_json(target / ".migration.json", {
                        "source": str(source), "migrated_at": utc_now(), "status": "validated"})
                    result["migrated"].append(notebook_id)
                except (OSError, json.JSONDecodeError, SchemaError, KeyError) as exc:
                    if stage.exists() and not target.exists():
                        shutil.rmtree(stage, ignore_errors=True)
                    record.update(status="error", reason=str(exc), updated_at=utc_now())
                    _write_json(journal_path, record)
                    result["errors"].append({"notebook_id": notebook_id, "reason": str(exc)})
                    continue
            archive_root.mkdir(parents=True, exist_ok=True)
            stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%f")
            archive = archive_root / f"{notebook_id}-{stamp}"
            record.update(status="archiving", archive=str(archive))
            _write_json(journal_path, record)
            shutil.move(str(source), str(archive))
            record.update(status="complete", updated_at=utc_now())
            _write_json(journal_path, record)
        journal_path.unlink(missing_ok=True)
        report_path = target_root / ".migration-report.json"
        if result["conflicts"] or result["errors"]:
            _write_json(report_path, {**result, "updated_at": utc_now()})
        else:
            report_path.unlink(missing_ok=True)
    return result


class NotebookStore:
    """Notebook-first persistence with separately stored transcript sessions."""

    def __init__(self, directory: Path = NOTEBOOKS_DIR) -> None:
        self.directory = directory
        self.directory.mkdir(parents=True, exist_ok=True)
        self._lock = RLock()

    def notebook_dir(self, notebook_id: str) -> Path:
        if not _valid_id(notebook_id):
            raise KeyError(notebook_id)
        return self.directory / notebook_id

    def notebook_path(self, notebook_id: str) -> Path:
        return self.notebook_dir(notebook_id) / "notebook.json"

    def session_path(self, notebook_id: str, session_id: str) -> Path:
        if not _valid_id(session_id):
            raise KeyError(session_id)
        return self.notebook_dir(notebook_id) / "sessions" / f"{session_id}.json"

    def chat_path(self, notebook_id: str, chat_id: str) -> Path:
        if not _valid_id(chat_id):
            raise KeyError(chat_id)
        return self.notebook_dir(notebook_id) / "chats" / f"{chat_id}.json"

    def backup_path(self, notebook_id: str, name: str) -> Path:
        directory = self.notebook_dir(notebook_id) / "backups"
        directory.mkdir(parents=True, exist_ok=True)
        stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%f")
        return directory / f"{name}-{stamp}.json"

    # -- persistence primitives -----------------------------------------
    @staticmethod
    def _atomic_write(path: Path, text: str) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        temp = path.with_suffix(path.suffix + ".tmp")
        temp.write_text(text, encoding="utf-8")
        os.replace(temp, path)

    @staticmethod
    def _unlink(path: Path) -> None:
        """Retry brief Windows sharing violations from readers releasing a file."""
        for attempt in range(5):
            try:
                path.unlink(missing_ok=True)
                return
            except PermissionError:
                if attempt == 4:
                    raise
                time.sleep(0.02 * (attempt + 1))

    def _backup_and_persist_migration(self, notebook_id: str, path: Path,
                                      raw: dict[str, Any], migrated: dict[str, Any],
                                      name: str) -> None:
        """Back up the original and persist a validated migration in one step."""
        self._atomic_write(self.backup_path(notebook_id, name),
                           json.dumps(raw, indent=2, ensure_ascii=False))
        self._atomic_write(path, json.dumps(migrated, indent=2, ensure_ascii=False))

    def recover_transactions(self) -> int:
        """Roll forward or back every incomplete multi-file transaction."""
        recovered = 0
        for directory in self.directory.glob("*/.transactions"):
            for journal in directory.glob("*.json"):
                try:
                    record = json.loads(journal.read_text(encoding="utf-8"))
                except (OSError, json.JSONDecodeError):
                    journal.unlink(missing_ok=True)
                    continue
                base = journal.parent.parent
                steps = record.get("steps", [])
                for step in steps:
                    target = base / step.get("target", "")
                    staged = base / step.get("staged", "")
                    if record.get("status") == "committing":
                        if staged.exists() and not target.exists():
                            target.parent.mkdir(parents=True, exist_ok=True)
                            os.replace(staged, target)
                    staged.unlink(missing_ok=True)
                journal.unlink(missing_ok=True)
                recovered += 1
        return recovered

    def _begin_transaction(self, notebook_id: str, description: str) -> "NotebookTransaction":
        return NotebookTransaction(self, notebook_id, description)

    # -- creation -------------------------------------------------------
    def create(self, config: dict[str, Any]) -> dict[str, Any]:
        notebook_id = str(uuid4())
        directory = self.notebook_dir(notebook_id)
        for name in ("sessions", "sources", "audio", "indexes", "chats", "artifacts", "jobs"):
            (directory / name).mkdir(parents=True, exist_ok=True)
        now = utc_now()
        notebook: dict[str, Any] = {
            "id": notebook_id,
            "title": "Untitled notebook",
            "title_is_auto": True,
            "created_at": now,
            "updated_at": now,
            "revision": 0,
            "schema_version": NOTEBOOK_SCHEMA,
            "sources": [],
            "sessions": [],
            "active_session_id": "",
            "recording_session_id": "",
            "chats": [],
            "active_chat_id": "",
            "enabled_mcps": [],
            "web_search": False,
            "citations_enabled": True,
            "inline_chat_images_enabled": False,
            "config": dict(config),
            "artifacts": [],
            "jobs": [],
            "notebook_summary": empty_notebook_summary(),
            "legacy_notes_markdown": "",
            "emoji": "",
            "cover_asset_id": "",
            "studio_state": default_studio_state(),
            "last_opened_at": now,
            "workspace": default_workspace(),
        }
        self.save_notebook(notebook)
        session = self.create_session(notebook_id)
        self.create_chat(notebook_id)
        return self.get(notebook_id, session["id"])

    def create_session(self, notebook_id: str, title: str = "") -> dict[str, Any]:
        with self._lock:
            notebook = self.get_metadata(notebook_id)
            session_id = str(uuid4())
            now = utc_now()
            default_title = "New Recording"
            existing_titles = {
                str(item.get("title", "")).strip().casefold()
                for item in notebook.get("sessions", [])
            }
            suffix = 1
            while default_title.casefold() in existing_titles:
                default_title = f"New Recording {suffix}"
                suffix += 1
            session: dict[str, Any] = {
                "id": session_id,
                "notebook_id": notebook_id,
                "schema_version": SESSION_SCHEMA,
                "title": title or default_title,
                "title_is_auto": not bool(title),
                "topic": "",
                "created_at": now,
                "updated_at": now,
                "status": "draft",
                "duration_seconds": 0.0,
                "transcript": [],
                "raw_transcript": [],
                "transcription_runs": [],
                "active_transcription_id": "",
                "clarified_transcript": empty_clarified(),
                "notes_markdown": "",
                "notes_source_snapshot": {},
                "clarifications": [],
                "citations": [],
                "audio_file": "",
                "index_status": "pending",
                "index_error": "",
            }
            self.save_session(session)
            notebook = self.get_metadata(notebook_id)
            notebook["sessions"].append(self._session_summary(session, enabled_as_source=True))
            notebook["active_session_id"] = session_id
            notebook["recording_session_id"] = session_id
            self.save_notebook(notebook)
            return session

    # -- notebook -------------------------------------------------------
    def get_metadata(self, notebook_id: str) -> dict[str, Any]:
        path = self.notebook_path(notebook_id)
        if not path.exists():
            raise KeyError(notebook_id)
        raw = json.loads(path.read_text(encoding="utf-8"))
        migrated = migrate_notebook(raw)
        needs_persist = (migrated.get("schema_version") != raw.get("schema_version")
                         or "workspace" not in raw or "notebook_summary" not in raw
                         or "revision" not in raw)
        if needs_persist:
            with self._lock:
                self._backup_and_persist_migration(notebook_id, path, raw, migrated, "notebook")
        return migrated

    def get(self, notebook_id: str, session_id: str | None = None) -> dict[str, Any]:
        notebook = self.get_metadata(notebook_id)
        active_id = session_id or notebook.get("active_session_id")
        session = self.get_session(notebook_id, active_id) if active_id else None
        # Flatten active-session content for a small, convenient browser payload.
        result = dict(notebook)
        result["active_session_id"] = active_id or ""
        result["active_session"] = session
        if session:
            for key in ("transcript", "notes_markdown", "clarifications", "citations",
                        "duration_seconds", "status", "topic", "index_status",
                        "clarified_transcript", "transcription_runs",
                        "active_transcription_id", "legacy_edited_transcript",
                        "notes_source_snapshot", "recovery"):
                if key in session:
                    result[key] = session.get(key)
            result["session_title"] = session.get("title", "Untitled transcript")
        active_chat_id = notebook.get("active_chat_id", "")
        try:
            result["active_chat"] = self.get_chat(notebook_id, active_chat_id) if active_chat_id else None
        except KeyError:
            result["active_chat"] = None
        result["jobs_active"] = [item for item in notebook.get("jobs", [])
                                 if item.get("status") not in {"succeeded", "failed",
                                                               "interrupted", "cancelled"}]
        return result

    def save_notebook(self, notebook: dict[str, Any],
                      expected_revision: int | None = None) -> dict[str, Any]:
        with self._lock:
            if expected_revision is not None:
                current = self.get_metadata(notebook["id"])
                if current.get("revision", 0) != expected_revision:
                    raise ConflictError("The notebook changed since it was loaded. Reload and retry.")
            notebook["updated_at"] = utc_now()
            notebook["revision"] = int(notebook.get("revision", 0)) + 1
            notebook["schema_version"] = NOTEBOOK_SCHEMA
            path = self.notebook_path(notebook["id"])
            path.parent.mkdir(parents=True, exist_ok=True)
            self._atomic_write(path, json.dumps(notebook, indent=2, ensure_ascii=False))
            return notebook

    def revision(self, notebook_id: str) -> int:
        return int(self.get_metadata(notebook_id).get("revision", 0))

    def patch_notebook(self, notebook_id: str, values: dict[str, Any],
                       expected_revision: int | None = None) -> dict[str, Any]:
        allowed = {"title", "title_is_auto", "enabled_mcps", "web_search",
                   "citations_enabled", "inline_chat_images_enabled", "active_session_id",
                   "recording_session_id", "active_chat_id", "config", "workspace",
                   "emoji", "cover_asset_id", "last_opened_at", "studio_state"}
        with self._lock:
            notebook = self.get_metadata(notebook_id)
            if expected_revision is not None and notebook.get("revision", 0) != expected_revision:
                raise ConflictError("The notebook changed since it was loaded. Reload and retry.")
            for key in allowed:
                if key in values:
                    notebook[key] = (validate_studio_state(values[key])
                                     if key == "studio_state" else values[key])
            if values.get("active_chat_id"):
                self.get_chat(notebook_id, values["active_chat_id"])
            if values.get("active_session_id"):
                self.get_session(notebook_id, values["active_session_id"])
            self.save_notebook(notebook)
            return self.get(notebook_id)

    # -- workspace ------------------------------------------------------
    def get_workspace(self, notebook_id: str) -> dict[str, Any]:
        notebook = self.get_metadata(notebook_id)
        return dict(notebook.get("workspace") or {})

    def patch_workspace(self, notebook_id: str, values: dict[str, Any],
                        expected_revision: int | None = None) -> dict[str, Any]:
        with self._lock:
            notebook = self.get_metadata(notebook_id)
            if expected_revision is not None and notebook.get("revision", 0) != expected_revision:
                raise ConflictError("The notebook changed since it was loaded. Reload and retry.")
            current = dict(notebook.get("workspace") or {})
            current.update({key: value for key, value in (values or {}).items()})
            workspace = validate_workspace(current)
            workspace = self.sanitize_workspace(notebook, workspace)
            notebook["workspace"] = workspace
            self.save_notebook(notebook)
            return workspace

    def sanitize_workspace(self, notebook: dict[str, Any],
                           workspace: dict[str, Any] | None = None) -> dict[str, Any]:
        """Drop tab references whose canonical resource no longer exists."""
        workspace = dict(workspace or notebook.get("workspace") or {})
        source_ids = {item["id"] for item in notebook.get("sources", [])}
        session_ids = {item["id"] for item in notebook.get("sessions", [])}
        chat_ids = {item["id"] for item in notebook.get("chats", [])}
        artifact_ids = {item["id"] for item in notebook.get("artifacts", [])}
        groups = []
        for group in workspace.get("groups", []):
            tabs = []
            for tab in group.get("tabs", []):
                tab_type = tab.get("type")
                resource = tab.get("resource_id", "")
                if tab_type == "artifact" and resource not in artifact_ids:
                    continue
                if tab_type == "chat" and resource and resource not in chat_ids:
                    continue
                tabs.append(tab)
            if not tabs:
                continue
            active = group.get("active_tab_id")
            if active not in {tab["id"] for tab in tabs}:
                active = tabs[0]["id"]
            groups.append({"id": "left" if not groups else "right", "tabs": tabs,
                           "active_tab_id": active})
        if not groups:
            groups = default_workspace()["groups"]
        workspace["groups"] = groups[:2]
        return workspace

    def _set_workspace(self, notebook: dict[str, Any]) -> None:
        notebook["workspace"] = self.sanitize_workspace(
            notebook, validate_workspace(notebook.get("workspace") or {}))

    # -- chats ----------------------------------------------------------
    def create_chat(self, notebook_id: str, title: str = "New chat") -> dict[str, Any]:
        with self._lock:
            notebook = self.get_metadata(notebook_id)
            chat_id = str(uuid4())
            now = utc_now()
            chat = {"id": chat_id, "notebook_id": notebook_id, "title": title,
                    "created_at": now, "updated_at": now, "turns": [],
                    "schema_version": CHAT_SCHEMA}
            self.save_chat(chat)
            notebook = self.get_metadata(notebook_id)
            notebook.setdefault("chats", []).append(self._chat_summary(chat))
            notebook["active_chat_id"] = chat_id
            self.save_notebook(notebook)
            return chat

    def get_chat(self, notebook_id: str, chat_id: str) -> dict[str, Any]:
        path = self.chat_path(notebook_id, chat_id)
        if not path.exists():
            raise KeyError(chat_id)
        raw = json.loads(path.read_text(encoding="utf-8"))
        migrated = migrate_chat(raw)
        if migrated.get("schema_version") != raw.get("schema_version"):
            self._backup_and_persist_migration(notebook_id, path, raw, migrated, f"chat-{chat_id}")
        return migrated

    def save_chat(self, chat: dict[str, Any]) -> dict[str, Any]:
        with self._lock:
            chat["updated_at"] = utc_now()
            chat["schema_version"] = CHAT_SCHEMA
            path = self.chat_path(chat["notebook_id"], chat["id"])
            path.parent.mkdir(parents=True, exist_ok=True)
            self._atomic_write(path, json.dumps(chat, indent=2, ensure_ascii=False))
            notebook_path = self.notebook_path(chat["notebook_id"])
            if notebook_path.exists():
                notebook = self.get_metadata(chat["notebook_id"])
                for summary in notebook.get("chats", []):
                    if summary["id"] == chat["id"]:
                        summary.update(self._chat_summary(chat))
                        self.save_notebook(notebook)
                        break
            return chat

    def append_chat_turn(self, notebook_id: str, chat_id: str,
                         turn: dict[str, Any]) -> dict[str, Any]:
        with self._lock:
            chat = self.get_chat(notebook_id, chat_id)
            chat.setdefault("turns", []).append(turn)
            if len(chat["turns"]) == 1 and chat.get("title") == "New chat":
                chat["title"] = str(turn.get("question", "New chat"))[:52]
            self.save_chat(chat)
            return chat

    def delete_chat(self, notebook_id: str, chat_id: str) -> dict[str, Any]:
        with self._lock:
            notebook = self.get_metadata(notebook_id)
            self.chat_path(notebook_id, chat_id).unlink(missing_ok=True)
            notebook["chats"] = [item for item in notebook.get("chats", [])
                                 if item["id"] != chat_id]
            if notebook.get("active_chat_id") == chat_id:
                notebook["active_chat_id"] = notebook["chats"][-1]["id"] if notebook["chats"] else ""
            self._set_workspace(notebook)
            self.save_notebook(notebook)
            return notebook

    def ensure_active_chat(self, notebook_id: str) -> dict[str, Any]:
        notebook = self.get_metadata(notebook_id)
        active_id = notebook.get("active_chat_id", "")
        if active_id:
            try:
                return self.get_chat(notebook_id, active_id)
            except KeyError:
                pass
        return self.create_chat(notebook_id)

    def suitable_empty_chat(self, notebook_id: str) -> dict[str, Any] | None:
        """An active chat with no persisted turns and a clean outbox."""
        notebook = self.get_metadata(notebook_id)
        active_id = notebook.get("active_chat_id", "")
        if not active_id:
            return None
        try:
            chat = self.get_chat(notebook_id, active_id)
        except KeyError:
            return None
        return chat if not chat.get("turns") and not chat.get("draft") else None

    def enter_temporary_chat(self, notebook_id: str) -> dict[str, Any]:
        """Atomically delete only a suitable empty active chat, then report mode."""
        with self._lock:
            empty = self.suitable_empty_chat(notebook_id)
            removed_id = ""
            if empty:
                removed_id = empty["id"]
                self.delete_chat(notebook_id, removed_id)
            return {"temporary": True, "removed_empty_chat_id": removed_id,
                    "notebook": self.get(notebook_id)}

    def exit_temporary_chat(self, notebook_id: str) -> dict[str, Any]:
        """Reuse one suitable empty chat, or create exactly one saved chat."""
        with self._lock:
            empty = self.suitable_empty_chat(notebook_id)
            if empty:
                chat = empty
            else:
                chat = self.create_chat(notebook_id)
            notebook = self.get_metadata(notebook_id)
            notebook["active_chat_id"] = chat["id"]
            self.save_notebook(notebook)
            return {"temporary": False, "chat_id": chat["id"], "notebook": self.get(notebook_id)}

    # -- sessions -------------------------------------------------------
    def get_session(self, notebook_id: str, session_id: str) -> dict[str, Any]:
        path = self.session_path(notebook_id, session_id)
        if not path.exists():
            raise KeyError(session_id)
        raw = json.loads(path.read_text(encoding="utf-8"))
        migrated = migrate_session(raw)
        validate_session_integrity(migrated)
        if (migrated.get("schema_version") != raw.get("schema_version")
                or "clarified_transcript" not in raw):
            with self._lock:
                self._backup_and_persist_migration(
                    notebook_id, path, raw, migrated, f"session-{session_id}")
        return migrated

    def save_session(self, session: dict[str, Any]) -> dict[str, Any]:
        with self._lock:
            session["updated_at"] = utc_now()
            session["schema_version"] = SESSION_SCHEMA
            path = self.session_path(session["notebook_id"], session["id"])
            path.parent.mkdir(parents=True, exist_ok=True)
            self._atomic_write(path, json.dumps(session, indent=2, ensure_ascii=False))
            if self.notebook_path(session["notebook_id"]).exists():
                notebook = self.get_metadata(session["notebook_id"])
                for summary in notebook.get("sessions", []):
                    if summary["id"] == session["id"]:
                        enabled = summary.get("enabled_as_source", True)
                        summary.update(self._session_summary(session, enabled))
                        break
                self.save_notebook(notebook)
            return session

    def add_transcription_run(self, notebook_id: str, session_id: str, run: dict[str, Any],
                              promote: bool = True) -> dict[str, Any]:
        with self._lock:
            session = self.get_session(notebook_id, session_id)
            run = {**run, "id": run.get("id") or new_id()}
            run.setdefault("created_at", utc_now())
            session.setdefault("transcription_runs", []).append(run)
            if promote:
                session["active_transcription_id"] = run["id"]
                session["transcript"] = list(run.get("segments", []))
                session["clarified_transcript"] = self._clarified_for_run(session, run)
            self.save_session(session)
            return session

    @staticmethod
    def _clarified_for_run(session: dict[str, Any], run: dict[str, Any]) -> dict[str, Any]:
        clarified = dict(session.get("clarified_transcript") or empty_clarified())
        if clarified.get("based_on_run_id") and clarified.get("based_on_run_id") != run.get("id"):
            clarified["stale"] = True
        return clarified

    def promote_run(self, notebook_id: str, session_id: str, run_id: str) -> dict[str, Any]:
        with self._lock:
            session = self.get_session(notebook_id, session_id)
            run = next((item for item in session.get("transcription_runs", [])
                        if item.get("id") == run_id), None)
            if run is None:
                raise KeyError(run_id)
            session["active_transcription_id"] = run_id
            session["transcript"] = list(run.get("segments", []))
            session["clarified_transcript"] = self._clarified_for_run(session, run)
            self.save_session(session)
            return session

    def delete_run(self, notebook_id: str, session_id: str, run_id: str) -> dict[str, Any]:
        with self._lock:
            session = self.get_session(notebook_id, session_id)
            runs = [run for run in session.get("transcription_runs", []) if run.get("id") != run_id]
            if len(runs) == len(session.get("transcription_runs", [])):
                raise KeyError(run_id)
            if session.get("active_transcription_id") == run_id:
                raise ValueError("Promote another transcription run before deleting this one")
            session["transcription_runs"] = runs
            self.save_session(session)
            return session

    def save_clarified_transcript(self, notebook_id: str, session_id: str,
                                  data: dict[str, Any],
                                  expected_revision: int | None = None) -> dict[str, Any]:
        with self._lock:
            session = self.get_session(notebook_id, session_id)
            current = dict(session.get("clarified_transcript") or empty_clarified())
            if expected_revision is not None and current.get("revision", 0) != expected_revision:
                raise ConflictError("The clarified transcript changed since it was loaded. Reload and retry.")
            segments = data.get("segments")
            if segments is not None and not isinstance(segments, list):
                raise SchemaError("Clarified transcript segments must be a list")
            current.update({key: data[key] for key in
                            ("segments", "based_on_run_id", "generator") if key in data})
            current["revision"] = int(current.get("revision", 0)) + 1
            current["updated_at"] = utc_now()
            current["stale"] = bool(current.get("based_on_run_id")
                                    and current["based_on_run_id"] != session.get("active_transcription_id"))
            session["clarified_transcript"] = current
            self.save_session(session)
            return current

    def patch_session(self, notebook_id: str, session_id: str,
                      values: dict[str, Any]) -> dict[str, Any]:
        allowed = {"title", "title_is_auto", "topic", "status", "duration_seconds",
                   "transcript", "raw_transcript", "audio_file", "index_status",
                   "index_error", "detected_language", "language_probability",
                   "recovery", "recording_session_id"}
        with self._lock:
            session = self.get_session(notebook_id, session_id)
            for key in allowed:
                if key in values:
                    session[key] = values[key]
            self.save_session(session)
            return self.get(notebook_id, session_id)

    def reset_session(self, notebook_id: str, session_id: str) -> dict[str, Any]:
        with self._lock:
            session = self.get_session(notebook_id, session_id)
            if session.get("audio_file"):
                (self.notebook_dir(notebook_id) / session["audio_file"]).unlink(missing_ok=True)
            session.update({
                "status": "draft", "duration_seconds": 0.0, "transcript": [],
                "raw_transcript": [], "transcription_runs": [], "active_transcription_id": "",
                "clarified_transcript": empty_clarified(),
                "notes_markdown": "", "notes_source_snapshot": {}, "citations": [],
                "audio_file": "", "index_status": "pending", "index_error": "",
                "detected_language": "", "language_probability": 0.0,
            })
            session.pop("recovery", None)
            self.save_session(session)
            (self.notebook_dir(notebook_id) / "indexes" / f"session-{session_id}.json").unlink(
                missing_ok=True)
            return self.get(notebook_id, session_id)

    def set_session_source(self, notebook_id: str, session_id: str, enabled: bool) -> dict[str, Any]:
        with self._lock:
            notebook = self.get_metadata(notebook_id)
            for summary in notebook.get("sessions", []):
                if summary["id"] == session_id:
                    summary["enabled_as_source"] = enabled
                    self.save_notebook(notebook)
                    return self.get(notebook_id)
        raise KeyError(session_id)

    def set_source_enabled(self, notebook_id: str, source_id: str, enabled: bool) -> dict[str, Any]:
        with self._lock:
            notebook = self.get_metadata(notebook_id)
            for source in notebook.get("sources", []):
                if source["id"] == source_id:
                    source["enabled"] = bool(enabled)
                    self.save_notebook(notebook)
                    return self.get(notebook_id)
        raise KeyError(source_id)

    def delete_session(self, notebook_id: str, session_id: str) -> dict[str, Any]:
        with self._lock:
            notebook = self.get_metadata(notebook_id)
            session = self.get_session(notebook_id, session_id)
            self.write_tombstone(notebook_id, "session", session_id,
                                 {"title": session.get("title", ""), "kind": "transcript"})
            if session.get("audio_file"):
                (self.notebook_dir(notebook_id) / session["audio_file"]).unlink(missing_ok=True)
            self._unlink(self.session_path(notebook_id, session_id))
            self._unlink(self.notebook_dir(notebook_id) / "indexes" / f"session-{session_id}.json")
            notebook["sessions"] = [item for item in notebook["sessions"] if item["id"] != session_id]
            if notebook["active_session_id"] == session_id:
                notebook["active_session_id"] = notebook["sessions"][-1]["id"] if notebook["sessions"] else ""
            if notebook.get("recording_session_id") == session_id:
                notebook["recording_session_id"] = ""
            self._set_workspace(notebook)
            self.save_notebook(notebook)
            return self.get(notebook_id)

    # -- generated notes -------------------------------------------------
    def save_generated_notes(self, notebook_id: str, session_id: str,
                             result: dict[str, Any], live: bool,
                             original_transcript: list[dict[str, Any]] | None = None,
                             run_id: str = "",
                             source_snapshot: dict[str, Any] | None = None) -> None:
        # A model call may span many audio chunks; never save its stale transcript snapshot.
        with self._lock:
            session = self.get_session(notebook_id, session_id)
            if original_transcript is not None and session.get("transcript", [])[:len(original_transcript)] != original_transcript:
                raise RuntimeError("The transcript changed while summarizing. Refresh the summary again.")
            session.update({"notes_markdown": result["notes_markdown"],
                            "citations": result.get("citations", []),
                            "topic": result.get("topic", session.get("topic", ""))})
            snapshot = dict(source_snapshot or {})
            snapshot.setdefault("transcription_run_id", run_id or session.get("active_transcription_id", ""))
            snapshot.setdefault("captured_at", utc_now())
            snapshot.setdefault("source_ids", [])
            session["notes_source_snapshot"] = snapshot
            if session.get("title_is_auto", True) and result.get("title"):
                session["title"] = str(result["title"])[:100]
            if not live and session.get("transcript") and session.get("status") not in {"recording", "paused", "stopping", "stopped"}:
                session["status"] = "complete"
            self.save_session(session)
            notebook = self.get_metadata(notebook_id)
            if notebook.get("title_is_auto", True) and result.get("title"):
                notebook["title"] = str(result["title"])[:100]
                self.save_notebook(notebook)

    def save_notebook_summary(self, notebook_id: str, result: dict[str, Any],
                              source_snapshot: dict[str, Any]) -> dict[str, Any]:
        with self._lock:
            notebook = self.get_metadata(notebook_id)
            summary = migrate_notebook_summary(notebook.get("notebook_summary") or {})
            summary.update({
                "notes_markdown": result.get("notes_markdown", ""),
                "citations": result.get("citations", []),
                "topic": result.get("topic", summary.get("topic", "")),
                "title": result.get("title", summary.get("title", "")),
                "model": result.get("model", summary.get("model", "")),
                "source_snapshot": source_snapshot,
                "created_at": summary.get("created_at") or utc_now(),
                "updated_at": utc_now(),
            })
            notebook["notebook_summary"] = summary
            if notebook.get("title_is_auto", True) and result.get("title"):
                notebook["title"] = str(result["title"])[:100]
            self.save_notebook(notebook)
            return summary

    # -- sources ---------------------------------------------------------
    def append_source(self, notebook_id: str, source: dict[str, Any]) -> dict[str, Any]:
        with self._lock:
            notebook = self.get_metadata(notebook_id)
            notebook.setdefault("sources", []).append(source)
            self.save_notebook(notebook)
        return source

    def patch_source(self, notebook_id: str, source_id: str,
                     values: dict[str, Any]) -> dict[str, Any]:
        with self._lock:
            notebook = self.get_metadata(notebook_id)
            for source in notebook.get("sources", []):
                if source["id"] == source_id:
                    source.update(values)
                    self.save_notebook(notebook)
                    return source
        raise KeyError(source_id)

    def write_tombstone(self, notebook_id: str, kind: str, item_id: str,
                        extra: dict[str, Any] | None = None) -> dict[str, Any]:
        directory = self.notebook_dir(notebook_id) / "tombstones"
        directory.mkdir(parents=True, exist_ok=True)
        record = {"id": item_id, "kind": kind, "deleted_at": utc_now(), **(extra or {})}
        self._atomic_write(directory / f"{kind}-{item_id}.json",
                           json.dumps(record, indent=2, ensure_ascii=False))
        return record

    def tombstones(self, notebook_id: str) -> list[dict[str, Any]]:
        directory = self.notebook_dir(notebook_id) / "tombstones"
        if not directory.exists():
            return []
        records = []
        for path in directory.glob("*.json"):
            try:
                records.append(json.loads(path.read_text(encoding="utf-8")))
            except (OSError, json.JSONDecodeError):
                continue
        return records

    def resolve_deleted(self, notebook_id: str, kind: str, item_id: str) -> dict[str, Any] | None:
        return next((record for record in self.tombstones(notebook_id)
                     if record.get("kind") == kind and record.get("id") == item_id), None)

    def list(self, query: str = "") -> list[dict[str, Any]]:
        query = query.casefold().strip()
        items = []
        for path in self.directory.glob("*/notebook.json"):
            try:
                notebook = migrate_notebook(json.loads(path.read_text(encoding="utf-8")))
            except (OSError, json.JSONDecodeError, SchemaError):
                continue
            searchable = [notebook.get("title", "")]
            searchable.extend(item.get("title", "") + " " + item.get("topic", "")
                              for item in notebook.get("sessions", []))
            if query and query not in " ".join(searchable).casefold():
                continue
            items.append({
                "id": notebook["id"],
                "title": notebook.get("title", "Untitled notebook"),
                "created_at": notebook.get("created_at", ""),
                "updated_at": notebook.get("updated_at", ""),
                "source_count": len(notebook.get("sources", [])),
                "session_count": len(notebook.get("sessions", [])),
                "active_session_id": notebook.get("active_session_id", ""),
                "recording_session_id": notebook.get("recording_session_id", ""),
                "chat_count": len(notebook.get("chats", [])),
                "artifact_count": len(notebook.get("artifacts", [])),
                "emoji": notebook.get("emoji", ""),
                "cover_asset_id": notebook.get("cover_asset_id", ""),
                "last_opened_at": notebook.get("last_opened_at", notebook.get("updated_at", "")),
                "topic": next((item.get("topic", "") for item in reversed(notebook.get("sessions", []))
                               if item.get("topic")), ""),
            })
        return sorted(items, key=lambda item: item["updated_at"], reverse=True)

    def delete(self, notebook_id: str) -> None:
        with self._lock:
            directory = self.notebook_dir(notebook_id)
            if not directory.exists():
                raise KeyError(notebook_id)
            shutil.rmtree(directory)

    def duplicate(self, notebook_id: str) -> dict[str, Any]:
        """Duplicate user-owned content without carrying active jobs."""
        with self._lock:
            source = self.notebook_dir(notebook_id)
            if not (source / "notebook.json").exists():
                raise KeyError(notebook_id)
            duplicate_id = str(uuid4())
            target = self.notebook_dir(duplicate_id)
            stage = self.directory / f".duplicate-{duplicate_id}"
            shutil.copytree(source, stage)
            jobs = stage / "jobs"
            jobs.mkdir(parents=True, exist_ok=True)
            for job in jobs.glob("*.json"):
                job.unlink()
            _rewrite_json_paths(stage, source, target)
            for path in stage.rglob("*.json"):
                try:
                    value = json.loads(path.read_text(encoding="utf-8"))
                except (OSError, json.JSONDecodeError):
                    continue
                if isinstance(value, dict) and value.get("notebook_id") == notebook_id:
                    value["notebook_id"] = duplicate_id
                if path.name == "notebook.json":
                    value["id"] = duplicate_id
                    value["title"] = f"{value.get('title', 'Untitled notebook')} copy"[:120]
                    value["title_is_auto"] = False
                    value["jobs"] = []
                    value["created_at"] = value["updated_at"] = value["last_opened_at"] = utc_now()
                _write_json(path, value)
            _validate_notebook_tree(stage, duplicate_id, target)
            os.replace(stage, target)
            _validate_notebook_tree(target, duplicate_id, target)
            return self.get(duplicate_id)

    @staticmethod
    def _session_summary(session: dict[str, Any], enabled_as_source: bool) -> dict[str, Any]:
        clarified = session.get("clarified_transcript") or {}
        return {
            "id": session["id"],
            "title": session.get("title", "Untitled transcript"),
            "topic": session.get("topic", ""),
            "created_at": session.get("created_at", ""),
            "updated_at": session.get("updated_at", ""),
            "status": session.get("status", "draft"),
            "duration_seconds": session.get("duration_seconds", 0),
            "segment_count": len(session.get("transcript", [])),
            "enabled_as_source": enabled_as_source,
            "index_status": session.get("index_status", "pending"),
            "audio_file": session.get("audio_file", ""),
            "detected_language": session.get("detected_language", ""),
            "active_transcription_id": session.get("active_transcription_id", ""),
            "run_count": len(session.get("transcription_runs", [])),
            "has_clarified": bool(clarified.get("segments")),
            "clarified_stale": bool(clarified.get("stale")),
            "recovery": bool(session.get("recovery")),
        }

    @staticmethod
    def _chat_summary(chat: dict[str, Any]) -> dict[str, Any]:
        return {"id": chat["id"], "title": chat.get("title", "New chat"),
                "created_at": chat.get("created_at", ""),
                "updated_at": chat.get("updated_at", ""),
                "message_count": len(chat.get("turns", [])) * 2}


class NotebookTransaction:
    """Multi-file mutation with a recovery journal.

    Steps are staged next to their targets, the journal records them, and only
    then are the files replaced in order.  The journal is cleared after the
    final notebook summary/reference write commits.
    """

    def __init__(self, store: NotebookStore, notebook_id: str, description: str) -> None:
        self.store = store
        self.notebook_id = notebook_id
        self.id = new_id()
        base = store.notebook_dir(notebook_id)
        self.base = base
        self.directory = base / ".transactions"
        self.directory.mkdir(parents=True, exist_ok=True)
        self.path = self.directory / f"{self.id}.json"
        self.record: dict[str, Any] = {"id": self.id, "description": description,
                                       "created_at": utc_now(), "status": "staged",
                                       "steps": []}
        self._write_journal()

    def _write_journal(self) -> None:
        self.store._atomic_write(self.path, json.dumps(self.record, indent=2, ensure_ascii=False))

    def stage(self, target: Path, text: str) -> None:
        target = target.resolve()
        relative = target.relative_to(self.base.resolve()).as_posix()
        staged = target.with_suffix(target.suffix + f".staged-{self.id[:8]}")
        staged.parent.mkdir(parents=True, exist_ok=True)
        staged.write_text(text, encoding="utf-8")
        self.record["steps"].append({"target": relative, "staged": staged.name})
        self._write_journal()

    def commit(self) -> None:
        base = self.base.resolve()
        self.record["status"] = "committing"
        self._write_journal()
        for step in self.record["steps"]:
            target = base / step["target"]
            staged = base / step["staged"]
            if staged.exists():
                os.replace(staged, target)
        self.path.unlink(missing_ok=True)

    def rollback(self) -> None:
        base = self.base.resolve()
        for step in self.record["steps"]:
            (base / step["staged"]).unlink(missing_ok=True)
        self.path.unlink(missing_ok=True)

    def __enter__(self) -> "NotebookTransaction":
        return self

    def __exit__(self, exc_type, exc, tb) -> bool:
        if exc_type is not None:
            self.rollback()
        return False


notebook_store = NotebookStore()
