"""Schema versions and deterministic read migrations.

Every persisted object carries an integer ``schema_version``.  Reading a legacy
object migrates it in memory; the store persists the migrated object (with a
timestamped backup of the original) the first time it writes it back.  Legacy
content that cannot be interpreted exactly is preserved verbatim and labelled,
never guessed at.
"""

from __future__ import annotations

from typing import Any
from uuid import uuid4

NOTEBOOK_SCHEMA = 5
SESSION_SCHEMA = 2
CHAT_SCHEMA = 2
JOB_SCHEMA = 1
ARTIFACT_SCHEMA = 1
REVISION_SCHEMA = 1
PROGRESS_SCHEMA = 1

WORKSPACE_SOURCES_MIN, WORKSPACE_SOURCES_MAX = 220, 420
WORKSPACE_STUDIO_MIN, WORKSPACE_STUDIO_MAX = 240, 460
WORKSPACE_SPLIT_MIN, WORKSPACE_SPLIT_MAX = 0.2, 0.8

TAB_TYPES = {
    "chat", "notebook_summary", "transcript", "artifact", "slides", "images",
    "study_guide", "quiz", "flashcards",
}
ARTIFACT_TYPES = {"study_guide", "quiz", "flashcards", "slide_deck", "image"}
RUN_KINDS = {"live-first-pass", "full-audio-retranscription", "migrated-legacy-run"}


class SchemaError(RuntimeError):
    """Raised when a persisted object cannot be migrated safely."""


def new_id() -> str:
    return str(uuid4())


def clamp(value: Any, low: float, high: float, fallback: float) -> float:
    try:
        number = float(value)
    except (TypeError, ValueError):
        return fallback
    if number != number or number in (float("inf"), float("-inf")):
        return fallback
    return max(low, min(high, number))


def default_workspace() -> dict[str, Any]:
    return {
        "groups": [{"id": "left", "tabs": [{"id": "chat", "type": "chat"}],
                    "active_tab_id": "chat"}],
        "split_ratio": 0.55,
        "sources_width": 280,
        "studio_width": 320,
        "sources_collapsed": False,
        "studio_collapsed": False,
    }


def default_studio_state() -> dict[str, Any]:
    return {"active_builder": "", "saved_open": False, "drafts": {}}


def validate_studio_state(values: dict[str, Any] | None) -> dict[str, Any]:
    source = values if isinstance(values, dict) else {}
    active = str(source.get("active_builder", ""))
    kinds = {"study_guide", "quiz", "flashcards", "slide_deck", "image"}
    if active not in kinds | {""}:
        active = ""
    drafts = source.get("drafts") if isinstance(source.get("drafts"), dict) else {}
    drafts = {kind: draft for kind, draft in drafts.items()
              if kind in kinds and isinstance(draft, dict)}
    return {"active_builder": active, "saved_open": bool(source.get("saved_open")),
            "drafts": drafts}


def validate_workspace(values: dict[str, Any]) -> dict[str, Any]:
    """Server-validated/clamped layout preferences.  Bad references are dropped.

    References to deleted resources are not accepted here; callers sanitize the
    canonical collection first (see NotebookStore.sanitize_workspace).
    """
    if not isinstance(values, dict):
        raise SchemaError("Workspace state must be an object")
    workspace = default_workspace()
    seen: set[str] = set()

    def valid_tabs(raw_tabs: Any) -> list[dict[str, Any]]:
        tabs: list[dict[str, Any]] = []
        if not isinstance(raw_tabs, list):
            return tabs
        for item in raw_tabs:
            if not isinstance(item, dict):
                raise SchemaError("Each workspace tab must be an object")
            tab_id = str(item.get("id", "")).strip()
            tab_type = str(item.get("type", "")).strip()
            if not tab_id or tab_id in seen or tab_type not in TAB_TYPES:
                # Unknown/duplicate tab entries are dropped rather than corrupting state.
                continue
            resource_id = str(item.get("resource_id", "") or "").strip()
            if tab_type == "artifact" and not resource_id:
                continue
            tab = {"id": tab_id[:120], "type": tab_type}
            if resource_id:
                tab["resource_id"] = resource_id[:120]
            tabs.append(tab)
            seen.add(tab_id)
        return tabs

    groups: list[dict[str, Any]] = []
    raw_groups = values.get("groups")
    if isinstance(raw_groups, list):
        for index, raw_group in enumerate(raw_groups[:2]):
            if not isinstance(raw_group, dict):
                raise SchemaError("Each workspace group must be an object")
            tabs = valid_tabs(raw_group.get("tabs"))
            if not tabs:
                continue
            active = str(raw_group.get("active_tab_id", "") or "").strip()
            if active not in {tab["id"] for tab in tabs}:
                active = tabs[0]["id"]
            groups.append({"id": "left" if not groups else "right", "tabs": tabs,
                           "active_tab_id": active})
    elif isinstance(values.get("tabs"), list):
        # Schema <=3 stored one tab list plus a selected secondary tab.
        tabs = valid_tabs(values.get("tabs"))
        if tabs:
            primary = str(values.get("primary_tab_id", "") or "").strip()
            if primary not in {tab["id"] for tab in tabs}:
                primary = tabs[0]["id"]
            secondary = str(values.get("secondary_tab_id", "") or "").strip()
            if bool(values.get("split")) and secondary in {tab["id"] for tab in tabs} and secondary != primary:
                right = next(tab for tab in tabs if tab["id"] == secondary)
                left = [tab for tab in tabs if tab["id"] != secondary]
                groups = [{"id": "left", "tabs": left, "active_tab_id": primary},
                          {"id": "right", "tabs": [right], "active_tab_id": secondary}]
            else:
                groups = [{"id": "left", "tabs": tabs, "active_tab_id": primary}]
    if not groups:
        groups = default_workspace()["groups"]
    workspace.update({
        "groups": groups,
        "split_ratio": round(clamp(values.get("split_ratio"), WORKSPACE_SPLIT_MIN,
                                    WORKSPACE_SPLIT_MAX, 0.55), 4),
        "sources_width": int(clamp(values.get("sources_width"), WORKSPACE_SOURCES_MIN,
                                   WORKSPACE_SOURCES_MAX, 280)),
        "studio_width": int(clamp(values.get("studio_width"), WORKSPACE_STUDIO_MIN,
                                  WORKSPACE_STUDIO_MAX, 320)),
        "sources_collapsed": bool(values.get("sources_collapsed")),
        "studio_collapsed": bool(values.get("studio_collapsed")),
    })
    return workspace


def _version(value: dict[str, Any]) -> int:
    raw = value.get("schema_version", 0)
    return raw if isinstance(raw, int) and raw >= 0 else 0


def migrate_notebook(notebook: dict[str, Any]) -> dict[str, Any]:
    """Migrate a notebook metadata object to the current schema, in memory."""
    if not isinstance(notebook, dict) or not notebook.get("id"):
        raise SchemaError("Notebook metadata is not a valid object")
    version = _version(notebook)
    if version > NOTEBOOK_SCHEMA:
        raise SchemaError("This notebook was written by a newer application version")
    migrated = dict(notebook)
    migrated.setdefault("chats", [])
    migrated.setdefault("active_chat_id", "")
    migrated.setdefault("enabled_mcps", [])
    migrated.setdefault("web_search", False)
    migrated.setdefault("citations_enabled", True)
    migrated.setdefault("inline_chat_images_enabled", False)
    migrated.setdefault("config", {})
    migrated.setdefault("sources", [])
    migrated.setdefault("sessions", [])
    migrated.setdefault("artifacts", [])
    migrated.setdefault("jobs", [])
    migrated.setdefault("emoji", "")
    migrated.setdefault("cover_asset_id", "")
    migrated["studio_state"] = validate_studio_state(migrated.get("studio_state"))
    migrated.setdefault("last_opened_at", migrated.get("updated_at", ""))
    revision = migrated.get("revision")
    migrated["revision"] = revision if isinstance(revision, int) and revision >= 0 else 0
    if not isinstance(migrated.get("workspace"), dict):
        migrated["workspace"] = default_workspace()
    else:
        migrated["workspace"] = validate_workspace(migrated["workspace"])
    summary = migrated.get("notebook_summary")
    if not isinstance(summary, dict):
        migrated["notebook_summary"] = empty_notebook_summary()
    else:
        migrated["notebook_summary"] = migrate_notebook_summary(summary)
    if "recording_session_id" not in migrated:
        migrated["recording_session_id"] = next(
            (item["id"] for item in reversed(migrated.get("sessions", []))
             if item.get("status") in {"draft", "recording", "paused", "stopped", "stopping"}), "")
    migrated.setdefault("legacy_notes_markdown", "")
    migrated["schema_version"] = NOTEBOOK_SCHEMA
    return migrated


def empty_notebook_summary() -> dict[str, Any]:
    return {
        "notes_markdown": "",
        "citations": [],
        "topic": "",
        "title": "",
        "model": "",
        "source_snapshot": {"source_ids": [], "transcript_run_ids": [], "captured_at": "", "excerpts": []},
        "created_at": "",
        "updated_at": "",
    }


def migrate_notebook_summary(summary: dict[str, Any]) -> dict[str, Any]:
    result = empty_notebook_summary()
    result.update({key: summary.get(key, result[key]) for key in result})
    snapshot = result.get("source_snapshot")
    if not isinstance(snapshot, dict):
        snapshot = {}
    result["source_snapshot"] = {
        "source_ids": [str(item) for item in snapshot.get("source_ids", []) if item],
        "transcript_run_ids": [str(item) for item in snapshot.get("transcript_run_ids", []) if item],
        "captured_at": str(snapshot.get("captured_at", "") or ""),
        "excerpts": snapshot.get("excerpts", []) if isinstance(snapshot.get("excerpts"), list) else [],
    }
    if not isinstance(result.get("notes_markdown"), str):
        result["notes_markdown"] = ""
    if not isinstance(result.get("citations"), list):
        result["citations"] = []
    return result


def migrate_chat(chat: dict[str, Any]) -> dict[str, Any]:
    if not isinstance(chat, dict) or not chat.get("id"):
        raise SchemaError("Chat is not a valid object")
    if _version(chat) > CHAT_SCHEMA:
        raise SchemaError("This chat was written by a newer application version")
    migrated = dict(chat)
    migrated.setdefault("turns", [])
    migrated.setdefault("title", "New chat")
    migrated["schema_version"] = CHAT_SCHEMA
    return migrated


def empty_clarified() -> dict[str, Any]:
    return {
        "version": 1,
        "segments": [],
        "based_on_run_id": "",
        "based_on_run_fingerprint": "",
        "revision": 0,
        "updated_at": "",
        "generator": "",
        "stale": False,
    }


def run_fingerprint(run: dict[str, Any]) -> str:
    """Stable identity of a transcription run's segment content."""
    import hashlib
    import json
    payload = json.dumps({"id": run.get("id", ""), "segments": run.get("segments", [])},
                         sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()


def migrate_session(session: dict[str, Any]) -> dict[str, Any]:
    """Migrate a session to the immutable-run model without losing legacy text."""
    if not isinstance(session, dict) or not session.get("id"):
        raise SchemaError("Session is not a valid object")
    if _version(session) > SESSION_SCHEMA:
        raise SchemaError("This transcript was written by a newer application version")
    migrated = dict(session)
    migrated.setdefault("notebook_id", "")
    migrated.setdefault("raw_transcript", list(migrated.get("transcript", [])))
    migrated.setdefault("transcription_runs", [])
    migrated.setdefault("active_transcription_id", "")
    migrated.setdefault("notes_markdown", "")
    migrated.setdefault("citations", [])
    migrated.setdefault("clarifications", [])
    migrated.setdefault("audio_file", "")
    migrated.setdefault("index_status", "pending")
    migrated.setdefault("index_error", "")
    migrated.setdefault("status", "draft")
    runs = [run for run in migrated["transcription_runs"] if isinstance(run, dict) and run.get("id")]
    for run in runs:
        run.setdefault("kind", "live-first-pass")
        run.setdefault("created_at", migrated.get("created_at", ""))
        run.setdefault("segments", [])
        run["kind"] = run["kind"] if run["kind"] in RUN_KINDS else "live-first-pass"
        if not run.get("segments") and not migrated.get("transcript"):
            run["segments"] = []
    by_id = {run["id"]: run for run in runs}
    selected = migrated["active_transcription_id"] if migrated["active_transcription_id"] in by_id else ""
    transcript = migrated.get("transcript") or []
    if not selected and transcript:
        # No complete run: build a migration run from raw_transcript or transcript.
        segments = list(migrated.get("raw_transcript") or transcript)
        run = {
            # A declared run id is kept verbatim so a transcript's identity never
            # silently changes; legacy sessions without one get a stable derived id.
            "id": migrated["active_transcription_id"] or f"migrated-{session['id']}",
            "created_at": migrated.get("created_at", ""),
            "model": "migrated",
            "kind": "migrated-legacy-run",
            "requested_language": migrated.get("detected_language", "") or "",
            "detected_language": migrated.get("detected_language", "") or "",
            "language_probability": migrated.get("language_probability", 0.0) or 0.0,
            "segments": segments,
        }
        runs.append(run)
        by_id[run["id"]] = run
        selected = run["id"]
    migrated["transcription_runs"] = runs
    migrated["active_transcription_id"] = selected
    legacy_edited = migrated.get("legacy_edited_transcript")
    if not isinstance(legacy_edited, dict):
        selected_run = by_id.get(selected)
        selected_segments = (selected_run or {}).get("segments") or []
        if transcript and selected_segments and transcript != selected_segments:
            # Preserve the legacy edited layer verbatim; do not classify it.
            migrated["legacy_edited_transcript"] = {
                "label": "Legacy edited transcript",
                "preserved_at": migrated.get("updated_at", ""),
                "based_on_run_id": selected,
                "segments": list(transcript),
            }
    clarified = migrated.get("clarified_transcript")
    if not isinstance(clarified, dict):
        clarified = empty_clarified()
        if isinstance(migrated.get("legacy_edited_transcript"), dict):
            clarified["based_on_run_id"] = migrated["legacy_edited_transcript"].get("based_on_run_id", "")
    else:
        base = empty_clarified()
        base.update({key: clarified.get(key, base[key]) for key in base})
        clarified = base
        if not isinstance(clarified.get("segments"), list):
            clarified["segments"] = []
        clarified["revision"] = clarified["revision"] if isinstance(clarified["revision"], int) else 0
    migrated["clarified_transcript"] = clarified
    migrated["schema_version"] = SESSION_SCHEMA
    return migrated


def validate_session_integrity(session: dict[str, Any]) -> None:
    """Post-migration validation: the selected run must exist when one is set."""
    selected = session.get("active_transcription_id", "")
    run_ids = {run.get("id") for run in session.get("transcription_runs", []) if isinstance(run, dict)}
    if selected and selected not in run_ids:
        raise SchemaError("Selected transcription run is missing from the session")


def migrate_job(job: dict[str, Any]) -> dict[str, Any]:
    if not isinstance(job, dict) or not job.get("id"):
        raise SchemaError("Job is not a valid object")
    if _version(job) > JOB_SCHEMA:
        raise SchemaError("This job was written by a newer application version")
    migrated = dict(job)
    migrated.setdefault("notebook_id", "")
    migrated.setdefault("kind", "artifact")
    migrated.setdefault("target_id", "")
    migrated.setdefault("status", "interrupted")
    migrated.setdefault("attempt", 1)
    migrated.setdefault("progress", 0)
    migrated.setdefault("input_snapshot", {})
    migrated.setdefault("input_hash", "")
    migrated.setdefault("idempotency_key", "")
    migrated.setdefault("lease_updated_at", "")
    migrated.setdefault("error", "")
    migrated.setdefault("retryable", True)
    if migrated["status"] not in {"queued", "running", "cancelling", "cancelled",
                                  "succeeded", "failed", "interrupted"}:
        migrated["status"] = "interrupted"
    migrated["schema_version"] = JOB_SCHEMA
    return migrated
