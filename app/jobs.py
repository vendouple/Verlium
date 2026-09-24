"""Durable, persisted background jobs.

Job records live at ``Notebooks/<notebook>/jobs/<job-id>.json``.  Notebook
metadata carries a small summary list for Studio's active-job count.  Targets
(transcription runs, artifact revisions) and their captured input snapshots are
created before a job is enqueued, so accepted work can finish even if the
canonical source is later deleted.
"""

from __future__ import annotations

import hashlib
import json
import threading
from pathlib import Path
from typing import Any, Callable
from uuid import uuid4

from .config import NOTEBOOKS_DIR
from .schema import JOB_SCHEMA, migrate_job
from .store import utc_now

TERMINAL_STATUSES = {"succeeded", "failed", "interrupted", "cancelled"}
RESUMABLE_KINDS = {"index", "retranscription", "clarification", "artifact", "image", "pptx_export"}

HANDLERS: dict[str, Callable[[str, str, dict[str, Any]], None]] = {}


class JobCancelled(RuntimeError):
    pass


def register_handler(kind: str, handler: Callable[[str, str, dict[str, Any]], None]) -> None:
    HANDLERS[kind] = handler


def input_hash(snapshot: dict[str, Any]) -> str:
    payload = json.dumps(snapshot, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()


class JobStore:
    def __init__(self, directory: Path = NOTEBOOKS_DIR) -> None:
        self.directory = directory
        self.directory.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self._threads: dict[tuple[str, str], threading.Thread] = {}

    # -- storage ---------------------------------------------------------
    def _notebook_dir(self, notebook_id: str) -> Path:
        return self.directory / notebook_id

    def _jobs_dir(self, notebook_id: str) -> Path:
        return self._notebook_dir(notebook_id) / "jobs"

    def path(self, notebook_id: str, job_id: str) -> Path:
        return self._jobs_dir(notebook_id) / f"{job_id}.json"

    def get(self, notebook_id: str, job_id: str) -> dict[str, Any]:
        with self._lock:
            path = self.path(notebook_id, job_id)
            if not path.exists():
                raise KeyError(job_id)
            return migrate_job(json.loads(path.read_text(encoding="utf-8")))

    def list(self, notebook_id: str, active_only: bool = False,
             target_id: str = "", kind: str = "") -> list[dict[str, Any]]:
        with self._lock:
            directory = self._jobs_dir(notebook_id)
            if not directory.exists():
                return []
            items: list[dict[str, Any]] = []
            for path in directory.glob("*.json"):
                try:
                    job = migrate_job(json.loads(path.read_text(encoding="utf-8")))
                except (OSError, json.JSONDecodeError, RuntimeError):
                    continue
                if target_id and job.get("target_id") != target_id:
                    continue
                if kind and job.get("kind") != kind:
                    continue
                if active_only and job.get("status") in TERMINAL_STATUSES:
                    continue
                items.append(job)
            return sorted(items, key=lambda item: item.get("created_at", ""), reverse=True)

    def _write(self, notebook_id: str, job: dict[str, Any]) -> dict[str, Any]:
        with self._lock:
            job["schema_version"] = JOB_SCHEMA
            job["updated_at"] = utc_now()
            path = self.path(notebook_id, job["id"])
            path.parent.mkdir(parents=True, exist_ok=True)
            temp = path.with_suffix(".tmp")
            temp.write_text(json.dumps(job, indent=2, ensure_ascii=False), encoding="utf-8")
            temp.replace(path)
            self._sync_summary(notebook_id, job)
            return job

    def _sync_summary(self, notebook_id: str, job: dict[str, Any]) -> None:
        from .store import notebook_store

        try:
            notebook = notebook_store.get_metadata(notebook_id)
        except KeyError:
            return
        summaries = [item for item in notebook.get("jobs", []) if item.get("id") != job["id"]]
        summaries.append({key: job.get(key, "") for key in
                           ("id", "kind", "target_id", "status", "progress", "error",
                            "stage", "created_at", "updated_at", "retryable")})
        notebook["jobs"] = summaries[-200:]
        notebook_store.save_notebook(notebook)

    # -- lifecycle -------------------------------------------------------
    def create(self, notebook_id: str, kind: str, target_id: str = "",
               input_snapshot: dict[str, Any] | None = None,
               idempotency_key: str = "", run: bool = True,
               attempts: int = 1) -> dict[str, Any]:
        with self._lock:
            if idempotency_key:
                for existing in self.list(notebook_id, kind=kind):
                    if (existing.get("idempotency_key") == idempotency_key
                            and existing.get("status") not in TERMINAL_STATUSES):
                        return existing
            now = utc_now()
            snapshot = input_snapshot or {}
            job = {
                "id": str(uuid4()),
                "notebook_id": notebook_id,
                "kind": kind,
                "target_id": target_id,
                "status": "queued",
                "attempt": attempts,
                "progress": 0,
                "input_snapshot": snapshot,
                "input_hash": input_hash(snapshot),
                "idempotency_key": idempotency_key,
                "lease_updated_at": now,
                "created_at": now,
                "updated_at": now,
                "error": "",
                "retryable": True,
                "schema_version": JOB_SCHEMA,
            }
            self._write(notebook_id, job)
        if run:
            self.start(notebook_id, job["id"])
        return job

    def update(self, notebook_id: str, job_id: str, **values: Any) -> dict[str, Any]:
        with self._lock:
            job = self.get(notebook_id, job_id)
            job.update(values)
            job["lease_updated_at"] = utc_now()
            if job.get("status") in TERMINAL_STATUSES:
                job["retryable"] = bool(values.get("retryable", job.get("retryable", True)))
            return self._write(notebook_id, job)

    def start(self, notebook_id: str, job_id: str) -> dict[str, Any]:
        job = self.get(notebook_id, job_id)
        handler = HANDLERS.get(job["kind"])
        if handler is None:
            return self.update(notebook_id, job_id, status="failed",
                               error=f"No handler registered for job kind '{job['kind']}'")
        key = (notebook_id, job_id)
        with self._lock:
            existing = self._threads.get(key)
            if existing and existing.is_alive():
                return job
            self.update(notebook_id, job_id, status="running", progress=max(1, job.get("progress", 0)),
                        error="", cancel_requested=False)
            thread = threading.Thread(target=self._run, args=(notebook_id, job_id, handler),
                                      daemon=True, name=f"job-{job['kind']}-{job_id[:8]}")
            self._threads[key] = thread
            thread.start()
        return self.get(notebook_id, job_id)

    def _run(self, notebook_id: str, job_id: str,
             handler: Callable[[str, str, dict[str, Any]], None]) -> None:
        try:
            handler(notebook_id, job_id, self.get(notebook_id, job_id))
        except JobCancelled:
            self.update(notebook_id, job_id, status="cancelled",
                        error="Cancelled before completion.")
        except KeyError:
            self.update(notebook_id, job_id, status="failed",
                        error="The target was deleted before the job finished.")
        except Exception as exc:  # noqa: BLE001
            self.update(notebook_id, job_id, status="failed", error=str(exc)[:2000])
        finally:
            with self._lock:
                self._threads.pop((notebook_id, job_id), None)

    def cancel(self, notebook_id: str, job_id: str) -> dict[str, Any]:
        job = self.get(notebook_id, job_id)
        if job.get("status") in TERMINAL_STATUSES:
            return job
        return self.update(notebook_id, job_id, status="cancelling",
                           cancel_requested=True,
                           error="Cancellation requested; the current provider stage may finish.")

    def raise_if_cancel_requested(self, notebook_id: str, job_id: str) -> None:
        if self.get(notebook_id, job_id).get("cancel_requested"):
            raise JobCancelled()

    def retry(self, notebook_id: str, job_id: str, attempts: int | None = None) -> dict[str, Any]:
        job = self.get(notebook_id, job_id)
        if job.get("status") not in {"failed", "interrupted", "cancelled"}:
            return job
        with self._lock:
            job = self.update(notebook_id, job_id, status="queued", progress=0, error="",
                              attempt=(attempts if attempts is not None else job.get("attempt", 1) + 1),
                              retryable=True)
        return self.start(notebook_id, job_id)

    # -- startup reconciliation -----------------------------------------
    def reconcile_startup(self, store) -> dict[str, int]:
        """Mark nonterminal jobs interrupted and resume explicitly resumable work."""
        counts = {"interrupted": 0, "resumed": 0, "recordings": 0}
        for notebook_path in self.directory.glob("*/notebook.json"):
            notebook_id = notebook_path.parent.name
            for job in self.list(notebook_id):
                if job.get("status") in TERMINAL_STATUSES:
                    continue
                if job.get("status") == "cancelling":
                    self.update(notebook_id, job["id"], status="cancelled",
                                error="Cancelled by server restart.")
                    counts["interrupted"] += 1
                    continue
                self.update(notebook_id, job["id"], status="interrupted",
                            error="Interrupted by server restart. Retry to continue.")
                counts["interrupted"] += 1
                if job.get("kind") in RESUMABLE_KINDS and job.get("kind") in HANDLERS:
                    try:
                        self.retry(notebook_id, job["id"])
                        counts["resumed"] += 1
                    except (KeyError, RuntimeError):
                        pass
        counts["recordings"] = self.reconcile_recording_sessions(store)
        return counts

    def reconcile_recording_sessions(self, store) -> int:
        """Never leave a session stuck in a live recording state after restart."""
        recovered = 0
        for notebook_path in self.directory.glob("*/notebook.json"):
            notebook_id = notebook_path.parent.name
            try:
                notebook = store.get_metadata(notebook_id)
            except (KeyError, RuntimeError):
                continue
            changed = False
            for summary in notebook.get("sessions", []):
                session_id = summary.get("id", "")
                try:
                    session = store.get_session(notebook_id, session_id)
                except (KeyError, RuntimeError):
                    continue
                if session.get("status") not in {"recording", "paused", "stopping"}:
                    continue
                has_audio = bool(session.get("audio_file"))
                session["status"] = "transcribed" if has_audio and session.get("transcript") else "draft"
                session["recovery"] = {
                    "reason": "The server restarted during recording. Saved audio is preserved.",
                    "recovered_at": utc_now(),
                    "audio_available": has_audio,
                    "actions": ["retranscribe", "discard"] if has_audio else ["discard"],
                }
                store.save_session(session)
                recovered += 1
                changed = True
            if changed:
                notebook = store.get_metadata(notebook_id)
                recording_id = notebook.get("recording_session_id", "")
                try:
                    recording = store.get_session(notebook_id, recording_id) if recording_id else None
                except KeyError:
                    recording = None
                if not recording or recording.get("recovery"):
                    notebook["recording_session_id"] = ""
                    store.save_notebook(notebook)
        return recovered


jobs_store = JobStore()
