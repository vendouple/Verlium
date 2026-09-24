from __future__ import annotations

import asyncio
import json
import re
from threading import Event
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any
from uuid import uuid4

from fastapi import FastAPI, File, HTTPException, Request, UploadFile, WebSocket
from fastapi.responses import FileResponse, PlainTextResponse, Response, StreamingResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field

from .ai import (ask_prompt, cited_markdown, notes_prompt, probe_vision, run_ai,
                 run_json, validate_citations)
from .artifact_schemas import ArtifactError, ensure_ids, parse_content
from .artifacts import (artifact_store, capture_source_snapshot, normalize_options,
                        register_jobs)
from .capabilities import capability_store
from .citations import evidence_for, find_citation
from .config import NOTEBOOKS_DIR, STATIC_DIR, effective_settings, settings_store
from .embeddings import EmbeddingError, test_embeddings
from .embeddings import settings_error as embedding_settings_error
from .images import (ImageError, generate_inline_image_asset, image_ready,
                      image_settings_error, test_image_settings)
from .indexer import notebook_indexer
from .jobs import jobs_store, register_handler
from .mcp import configured_mcps, opencode_available, opencode_models
from .slides import build_pptx
from .sources import (IMAGE_EXTENSIONS, add_path_source, add_uploaded_source, add_url_source,
                      context_for, remove_source, retrieve_context, search_test,
                      update_source)
from .store import ConflictError, migrate_legacy_notebooks, notebook_store, utc_now
from .transcriber import (WHISPER_MODELS, contextual_prompt, transcribe_saved_file,
                           transcription_mode_catalog, transcription_model_name,
                           transcription_settings_error, whisper_downloads, whisper_manager)


LIVE_SESSIONS: set[tuple[str, str]] = set()
NOTES_LOCKS: dict[tuple[str, str], asyncio.Lock] = {}


class NotebookPatch(BaseModel):
    title: str | None = None
    title_is_auto: bool | None = None
    enabled_mcps: list[str] | None = None
    web_search: bool | None = None
    citations_enabled: bool | None = None
    inline_chat_images_enabled: bool | None = None
    active_session_id: str | None = None
    active_chat_id: str | None = None
    emoji: str | None = None
    cover_asset_id: str | None = None
    studio_state: dict[str, Any] | None = None


class SessionPatch(BaseModel):
    title: str | None = None
    topic: str | None = None
    title_is_auto: bool | None = None
    enabled_as_source: bool | None = None


class EmbeddingSettingsBody(BaseModel):
    embedding_enabled: bool = False
    embedding_base_url: str = "https://api.openai.com/v1"
    embedding_model: str = "text-embedding-3-small"
    embedding_api_key: str = ""
    embedding_clear_api_key: bool = False


class EmbeddingTestBody(EmbeddingSettingsBody):
    notebook_id: str = ""


class SettingsBody(EmbeddingSettingsBody):
    index_model: str
    ask_model: str
    study_model: str
    apps_model: str
    apps_reasoning_effort: str = ""
    whisper_model: str
    transcription_engine: str = "local"
    transcription_api_base_url: str = ""
    transcription_api_model: str = ""
    transcription_api_key: str = ""
    transcription_clear_api_key: bool = False
    transcription_prompt: str = Field(default="", max_length=2000)
    transcription_mode: str = Field(default="standard", max_length=64)
    language: str = "auto"
    summary_interval_seconds: int = Field(default=30, ge=10, le=3600)


class SourceBody(BaseModel):
    kind: str
    path: str = ""
    url: str = ""
    title: str = ""


class SourcePatch(BaseModel):
    title: str | None = None
    enabled: bool | None = None


class AskBody(BaseModel):
    question: str = Field(min_length=1, max_length=4000)
    history: list[dict[str, Any]] = Field(default_factory=list)
    source_ids: list[str] | None = None
    transcript_run_ids: list[str] | None = None


class RefreshBody(BaseModel):
    section: str = ""
    final: bool = False


class RetranscribeBody(BaseModel):
    summarize: bool = False


class ModelQuery(BaseModel):
    model: str = ""


class ImageSettingsBody(BaseModel):
    notebook_id: str = ""
    image_enabled: bool = False
    image_base_url: str = ""
    image_model: str = ""
    image_size: str = "1024x1024"
    image_api_key: str = ""
    image_clear_api_key: bool = False


class WorkspacePatch(BaseModel):
    groups: list[dict[str, Any]] | None = None
    split_ratio: float | None = None
    sources_width: int | None = None
    studio_width: int | None = None
    sources_collapsed: bool | None = None
    studio_collapsed: bool | None = None
    expected_revision: int | None = None


class ChatPatch(BaseModel):
    title: str | None = None


class ClarifiedPatch(BaseModel):
    segments: list[dict[str, Any]] | None = None
    based_on_run_id: str | None = None
    expected_revision: int | None = None


class ClarifiedGenerateBody(BaseModel):
    instruction: str = ""
    source_ids: list[str] | None = None
    background: bool = False


class RetranscriptionBody(BaseModel):
    language: str = ""


class SearchTestBody(BaseModel):
    query: str = Field(min_length=1, max_length=4000)
    source_ids: list[str] | None = None
    transcript_run_ids: list[str] | None = None


class NotebookSummaryBody(BaseModel):
    source_ids: list[str] | None = None
    transcript_run_ids: list[str] | None = None
    instruction: str = ""


class CitationResolveBody(BaseModel):
    citations: list[dict[str, Any]] = Field(default_factory=list)


class ArtifactCreateBody(BaseModel):
    kind: str
    options: dict[str, Any] = Field(default_factory=dict)
    source_ids: list[str] | None = None
    transcript_run_ids: list[str] | None = None
    instruction: str = ""
    title: str = ""


class ArtifactPatch(BaseModel):
    title: str | None = None


class ArtifactRegenerateBody(BaseModel):
    options: dict[str, Any] | None = None
    instruction: str = ""
    source_ids: list[str] | None = None
    transcript_run_ids: list[str] | None = None


class ArtifactReviseBody(BaseModel):
    instruction: str = Field(min_length=1, max_length=4000)
    options: dict[str, Any] | None = None


class ArtifactStateBody(BaseModel):
    state: dict[str, Any] = Field(default_factory=dict)


class DraftPatchBody(BaseModel):
    content: dict[str, Any] = Field(default_factory=dict)
    options: dict[str, Any] | None = None


class AttemptCreateBody(BaseModel):
    revision_id: str = ""


class AttemptSubmitBody(BaseModel):
    answers: dict[str, Any] = Field(default_factory=dict)


class AttemptMarkBody(BaseModel):
    question_id: str
    correct: bool
    source: str = "self"


class ImageGenerateBody(BaseModel):
    prompt: str = Field(min_length=1, max_length=2000)
    size: str = ""
    title: str = ""
    parent_artifact_id: str = ""
    source_ids: list[str] | None = None
    transcript_run_ids: list[str] | None = None
    orientation: str = "landscape"
    visual_style: str = "auto"
    detail: str = "standard"


def require_not_live(notebook_id: str, session_id: str = "") -> None:
    if any(nid == notebook_id and (not session_id or sid == session_id)
           for nid, sid in LIVE_SESSIONS):
        raise HTTPException(409, "Stop recording and wait for the transcript to finish saving first")


def transcript_text(session: dict[str, Any]) -> str:
    return "\n".join(
        f"[{segment.get('clock', '')}] {segment.get('speaker', '')} {segment.get('text', '')}".strip()
        for segment in session.get("transcript", []))


def source_urls(notebook: dict[str, Any]) -> list[str]:
    return [source["url"] for source in notebook.get("sources", [])
            if source.get("enabled", True) and source.get("url")]


async def generate_notes(notebook_id: str, session_id: str,
                         section: str = "", live: bool = False) -> dict[str, Any]:
    lock = NOTES_LOCKS.setdefault((notebook_id, session_id), asyncio.Lock())
    async with lock:
        return await _generate_notes(notebook_id, session_id, section, live)


async def _generate_notes(notebook_id: str, session_id: str,
                          section: str, live: bool) -> dict[str, Any]:
    notebook = notebook_store.get_metadata(notebook_id)
    session = notebook_store.get_session(notebook_id, session_id)
    transcript = transcript_text(session)
    if not transcript.strip() and not any(item.get("enabled", True) for item in notebook.get("sources", [])) and not any(
            item.get("enabled_as_source", True) and item.get("segment_count", 0)
            for item in notebook.get("sessions", [])):
        raise ValueError("Add or select a source to summarize. Recording a lecture is optional.")
    settings = effective_settings(notebook)
    notebook_indexer.ensure_indexes(notebook, session, settings["index_model"])
    context, excerpts = await asyncio.to_thread(
        context_for, notebook, session, transcript or "Summarize the main ideas, key concepts, and examples in all selected sources", section)
    image_paths = [item["image_path"] for item in excerpts if item.get("image_path")]
    cancelled = Event()
    try:
        result = await asyncio.to_thread(
            run_ai,
            notes_prompt(transcript, context, notebook.get("web_search", False),
                         notebook.get("enabled_mcps", []), notebook.get("citations_enabled", True)),
            settings, notebook, image_paths, settings["study_model"], cancel_event=cancelled,
            output_field="notes_markdown")
    finally:
        cancelled.set()
    citations = []
    if notebook.get("citations_enabled", True):
        citations = validate_citations(
            result, excerpts, result.get("tool_provenance", []), source_urls(notebook))
    notes = cited_markdown(result.get("notes_markdown", ""), citations)
    notebook_store.save_generated_notes(notebook_id, session_id,
                                        {**result, "notes_markdown": notes, "citations": citations}, live,
                                        session.get("transcript", []))
    return notebook_store.get(notebook_id, session_id)


async def generate_notebook_summary(notebook_id: str,
                                    body: NotebookSummaryBody) -> dict[str, Any]:
    notebook = notebook_store.get_metadata(notebook_id)
    query = body.instruction.strip() or "Summarize this notebook's main ideas"
    snapshot = await asyncio.to_thread(capture_source_snapshot, notebook,
                                       body.source_ids, body.transcript_run_ids, query)
    excerpts = snapshot.get("excerpts", [])
    if not excerpts and not any(notebook.get("sources", [])) and not any(
            summary.get("segment_count", 0) for summary in notebook.get("sessions", [])):
        raise ValueError("Add or select a source to summarize. Recording a lecture is optional.")
    context = "\n\n".join(
        f"[{item['id']}] {item.get('source_title', '')}\n{item.get('text') or item.get('quote', '')}"
        for item in excerpts)
    settings = effective_settings(notebook)
    prompt = (
        "You are writing the standing Notebook Summary. Return JSON with keys "
        "notes_markdown, title, topic, citations. Base every claim only on the numbered "
        "excerpts below and cite them inline as [id]."
        + (f"\n\nNotebook title: {notebook.get('title', '')}" if notebook.get("title") else "")
        + f"\n\nExcerpts:\n{context}")
    result = await asyncio.to_thread(
        run_ai, prompt, settings, notebook, [], settings["study_model"],
        output_field="notes_markdown")
    citations = []
    if notebook.get("citations_enabled", True):
        citations = validate_citations(result, excerpts, result.get("tool_provenance", []),
                                       source_urls(notebook))
    result["notes_markdown"] = cited_markdown(result.get("notes_markdown", ""), citations)
    result["citations"] = citations
    return notebook_store.save_notebook_summary(notebook_id, result, snapshot)


async def generate_clarified_transcript(notebook_id: str, session_id: str,
                                         instruction: str = "",
                                         source_ids: list[str] | None = None,
                                         progress=None, run_id: str = "") -> dict[str, Any]:
    notebook = notebook_store.get_metadata(notebook_id)
    session = notebook_store.get_session(notebook_id, session_id)
    current_run_id = session.get("active_transcription_id", "")
    if run_id and current_run_id != run_id:
        raise RuntimeError("The transcript changed while processing; run Process transcript again.")
    run_id = run_id or current_run_id
    run = next((item for item in session.get("transcription_runs", [])
                if item.get("id") == run_id), None)
    segments = (run or {}).get("segments") or session.get("transcript", [])
    payload = json.dumps([{"index": index, "clock": segment.get("clock", ""),
                           "speaker": segment.get("speaker", ""),
                           "text": segment.get("text", "")}
                           for index, segment in enumerate(segments)], ensure_ascii=False)
    if progress:
        progress(10, "Preparing transcript")
    settings = effective_settings(notebook)
    context = ""
    if source_ids:
        if progress:
            progress(25, "Gathering reference context")
        context, _, _ = await asyncio.to_thread(
            retrieve_context, notebook, session,
            instruction.strip() or transcript_text(session)[:4000], "", 12,
            source_ids, [])
    prompt = (
        "You are processing a speech transcript. Return JSON with a 'segments' list containing "
        "one object per input segment in the same order, each with index, clock, speaker, and "
        "text. Correct likely recognition errors, punctuation, capitalization, speaker labels, "
        "and technical vocabulary while preserving the speaker's meaning. Reference excerpts may "
        "disambiguate names and terminology, but never add claims that were not spoken."
        + (f"\n\nEditor instruction: {instruction}" if instruction.strip() else "")
        + (f"\n\nReference excerpts:\n{context}" if context.strip() else "")
        + f"\n\nSegments:\n{payload}")
    if progress:
        progress(50, "Processing with model")
    result = await asyncio.to_thread(
        run_json, prompt, settings, notebook, model=settings["study_model"])
    produced = result.get("segments") if isinstance(result.get("segments"), list) else []
    cleaned: list[dict[str, Any]] = []
    for index, segment in enumerate(segments):
        edited = produced[index] if index < len(produced) and isinstance(produced[index], dict) else {}
        cleaned.append({"index": index,
                        "clock": str(edited.get("clock", segment.get("clock", ""))),
                        "speaker": str(edited.get("speaker", segment.get("speaker", ""))),
                        "text": str(edited.get("text", segment.get("text", "")))})
    if progress:
        progress(90, "Saving processed transcript")
    return notebook_store.save_clarified_transcript(notebook_id, session_id, {
        "segments": cleaned, "based_on_run_id": run_id,
        "generator": settings["study_model"]})


def run_clarification_job(notebook_id: str, job_id: str, job: dict[str, Any]) -> None:
    snapshot = job.get("input_snapshot") or {}
    session_id = str(job.get("target_id", ""))
    source_ids = snapshot.get("source_ids")
    if not isinstance(source_ids, list):
        source_ids = []
    instruction = str(snapshot.get("instruction", "") or "")

    def report(value: int, stage: str) -> None:
        jobs_store.update(notebook_id, job_id, progress=value, stage=stage)
        jobs_store.raise_if_cancel_requested(notebook_id, job_id)

    jobs_store.update(notebook_id, job_id, progress=5, stage="Preparing transcript")
    asyncio.run(generate_clarified_transcript(
        notebook_id, session_id, instruction, source_ids, progress=report,
        run_id=str(snapshot.get("run_id", "") or "")))
    jobs_store.raise_if_cancel_requested(notebook_id, job_id)
    jobs_store.update(notebook_id, job_id, status="succeeded", progress=100,
                      stage="Processed transcript ready", retryable=False)


def run_index_job(notebook_id: str, job_id: str, job: dict[str, Any]) -> None:
    target = job.get("target_id", "")
    kind, _, item_id = target.partition(":")
    notebook = notebook_store.get_metadata(notebook_id)
    model = effective_settings(notebook)["index_model"]
    if kind == "source":
        notebook_indexer.start_source(notebook_id, item_id, model)
    elif kind == "session":
        notebook_indexer.start_session(notebook_id, item_id, model)
    else:
        raise ValueError("Index target must be source:<id> or session:<id>")


def run_retranscription_job(notebook_id: str, job_id: str, job: dict[str, Any]) -> None:
    session_id = job.get("target_id", "")
    notebook = notebook_store.get_metadata(notebook_id)
    session = notebook_store.get_session(notebook_id, session_id)
    if not session.get("audio_file"):
        raise ValueError("This transcript has no saved raw audio")
    audio_path = notebook_store.notebook_dir(notebook_id) / session["audio_file"]
    if not audio_path.exists():
        raise KeyError("The saved raw audio file is missing")
    settings = effective_settings(notebook)
    language = str(job.get("input_snapshot", {}).get("language") or settings["language"])
    jobs_store.update(notebook_id, job_id, progress=15, stage="Transcribing saved audio")
    settings = {**settings, "language": language}
    last_progress = 15

    def report_progress(fraction: float) -> None:
        nonlocal last_progress
        value = 15 + int(65 * fraction)
        if value > last_progress:
            last_progress = value
            jobs_store.update(notebook_id, job_id, progress=value,
                              stage="Transcribing saved audio")

    segments, detected_language, language_probability = transcribe_saved_file(
        whisper_manager, str(audio_path), settings,
        contextual_prompt(settings, notebook, session), report_progress)
    if not segments:
        raise ValueError("The selected model did not detect speech")
    jobs_store.update(notebook_id, job_id, progress=80, stage="Saving transcript")
    notebook_store.add_transcription_run(notebook_id, session_id, {
        "model": transcription_model_name(settings), "kind": "full-audio-retranscription",
        "segments": segments, "requested_language": language,
        "detected_language": detected_language, "language_probability": language_probability})
    notebook_indexer.start_session(notebook_id, session_id, settings["index_model"])
    jobs_store.update(notebook_id, job_id, status="succeeded", progress=100,
                      stage="Re-transcription complete", retryable=False)


register_handler("index", run_index_job)
register_handler("retranscription", run_retranscription_job)
register_handler("clarification", run_clarification_job)
register_jobs()


def _reconcile_indexing_states() -> None:
    """A restart must not leave an index looking like it is still building."""
    for notebook in notebook_store.list():
        notebook_id = notebook["id"]
        for source in notebook.get("sources", []):
            if source.get("index_status") == "indexing":
                notebook_store.patch_source(notebook_id, source["id"], {
                    "index_status": "error", "index_stage": "Interrupted",
                    "index_error": "Interrupted by server restart. Reindex to continue."})
        for summary in notebook.get("sessions", []):
            if summary.get("index_status") == "indexing":
                notebook_store.patch_session(notebook_id, summary["id"], {
                    "index_status": "error",
                    "index_error": "Interrupted by server restart. Retry indexing to continue."})


@asynccontextmanager
async def lifespan(_: FastAPI):
    migrate_legacy_notebooks()
    NOTEBOOKS_DIR.mkdir(parents=True, exist_ok=True)
    notebook_store.recover_transactions()
    jobs_store.reconcile_startup(notebook_store)
    _reconcile_indexing_states()
    yield


app = FastAPI(title="Verlium Source Notebook", lifespan=lifespan)


@app.middleware("http")
async def no_store_frontend(request: Request, call_next):
    response = await call_next(request)
    path = request.url.path
    if path == "/" or path.startswith("/assets"):
        response.headers["Cache-Control"] = "no-store"
    return response


@app.get("/api/bootstrap")
def bootstrap() -> dict[str, Any]:
    return {
        "settings": settings_store.public(),
        "whisper_models": [{**model, **whisper_downloads.status(model["id"])}
                           for model in WHISPER_MODELS],
        "transcription_model_options": transcription_mode_catalog(),
        "mcps": configured_mcps(),
        "opencode_available": opencode_available(),
        "opencode_models": opencode_models(),
        "notebooks": notebook_store.list(),
    }


@app.post("/api/models")
def list_models(body: ModelQuery) -> list[dict[str, Any]]:
    return opencode_models()


@app.post("/api/models/test-image")
async def test_image_model(body: ModelQuery) -> dict[str, Any]:
    model = body.model or settings_store.load()["study_model"]
    try:
        return await asyncio.to_thread(probe_vision, model)
    except Exception as exc:  # noqa: BLE001
        raise HTTPException(400, str(exc)) from exc


@app.get("/api/whisper-models")
def whisper_models() -> list[dict[str, Any]]:
    return [{**model, **whisper_downloads.status(model["id"])} for model in WHISPER_MODELS]


@app.post("/api/whisper-models/{model_id}/download")
def download_whisper(model_id: str) -> dict[str, Any]:
    try:
        return whisper_downloads.start(model_id)
    except KeyError as exc:
        raise HTTPException(404, "Unknown Whisper model") from exc


@app.get("/api/settings")
def get_settings() -> dict[str, Any]:
    return settings_store.public()


@app.put("/api/settings")
def save_default_settings(body: SettingsBody) -> dict[str, Any]:
    values = body.model_dump()
    current = settings_store.load()
    merged = {**current, **values}
    if not body.transcription_api_key:
        values.pop("transcription_api_key", None)
        merged["transcription_api_key"] = current.get("transcription_api_key", "")
    if body.transcription_clear_api_key:
        merged["transcription_api_key"] = ""
    error = transcription_settings_error(merged)
    if error:
        raise HTTPException(400, error)
    return settings_store.update(values)


@app.post("/api/embeddings/test")
async def test_embedding_connection(body: EmbeddingTestBody) -> dict[str, Any]:
    try:
        notebook = notebook_store.get_metadata(body.notebook_id) if body.notebook_id else {}
        settings = effective_settings(notebook)
        values = body.model_dump(exclude={"notebook_id", "embedding_clear_api_key"})
        if not values.get("embedding_api_key"):
            values.pop("embedding_api_key", None)
        settings.update(values)
        if body.embedding_clear_api_key:
            settings["embedding_api_key"] = ""
        return await asyncio.to_thread(test_embeddings, settings)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc
    except (EmbeddingError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc


@app.get("/api/notebooks")
def list_notebooks(q: str = "") -> list[dict[str, Any]]:
    return notebook_store.list(q)


@app.post("/api/notebooks")
def create_notebook() -> dict[str, Any]:
    config = settings_store.public()
    result = notebook_store.create(config)
    notebook_id = result["id"]
    notebook = notebook_store.get_metadata(notebook_id)
    notebook["enabled_mcps"] = [item["name"] for item in configured_mcps()
                                if item["globally_enabled"] and not item["web_search"]]
    notebook_store.save_notebook(notebook)
    settings_store.update({"last_notebook_id": notebook_id})
    return notebook_store.get(notebook_id)


@app.post("/api/notebooks/{notebook_id}/open")
def open_notebook(notebook_id: str) -> dict[str, Any]:
    try:
        notebook_store.patch_notebook(notebook_id, {"last_opened_at": utc_now()})
        settings_store.update({"last_notebook_id": notebook_id})
        return notebook_store.get(notebook_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc


@app.post("/api/notebooks/{notebook_id}/duplicate")
def duplicate_notebook(notebook_id: str) -> dict[str, Any]:
    try:
        notebook = notebook_store.duplicate(notebook_id)
        settings_store.update({"last_notebook_id": notebook["id"]})
        return notebook
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc


def begin_source_index(notebook_id: str, source: dict[str, Any]) -> dict[str, Any]:
    notebook = notebook_store.get_metadata(notebook_id)
    model = effective_settings(notebook)["index_model"]
    notebook_indexer.start_source(notebook_id, source["id"], model)
    source["index_status"] = "indexing"
    source["index_progress"] = 5
    source["index_stage"] = "Preparing source"
    return source


@app.get("/api/notebooks/{notebook_id}")
def get_notebook(notebook_id: str, session_id: str = "") -> dict[str, Any]:
    try:
        return notebook_store.get(notebook_id, session_id or None)
    except KeyError as exc:
        raise HTTPException(404, "Notebook or transcript session not found") from exc


@app.patch("/api/notebooks/{notebook_id}")
def patch_notebook(notebook_id: str, body: NotebookPatch) -> dict[str, Any]:
    try:
        values = body.model_dump(exclude_none=True)
        if "title" in values:
            values["title_is_auto"] = False
        return notebook_store.patch_notebook(notebook_id, values)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc


@app.put("/api/notebooks/{notebook_id}/settings")
def save_notebook_settings(notebook_id: str, body: SettingsBody) -> dict[str, Any]:
    try:
        notebook = notebook_store.get_metadata(notebook_id)
        submitted = body.model_dump()
        current = effective_settings(notebook)
        merged = {**current, **submitted}
        if not body.transcription_api_key:
            merged["transcription_api_key"] = current.get("transcription_api_key", "")
        if body.transcription_clear_api_key:
            merged["transcription_api_key"] = ""
        error = transcription_settings_error(merged)
        if error:
            raise HTTPException(400, error)
        values = settings_store.update_notebook(
            notebook_id, notebook.get("config", {}), submitted)
        notebook_store.patch_notebook(notebook_id, {"config": values})
        return values
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc


@app.delete("/api/notebooks/{notebook_id}", status_code=204, response_class=Response)
def delete_notebook(notebook_id: str) -> Response:
    require_not_live(notebook_id)
    try:
        notebook_store.delete(notebook_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc
    return Response(status_code=204)


@app.post("/api/notebooks/{notebook_id}/sessions")
def create_session(notebook_id: str) -> dict[str, Any]:
    try:
        session = notebook_store.create_session(notebook_id)
        return notebook_store.get(notebook_id, session["id"])
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc


@app.patch("/api/notebooks/{notebook_id}/sessions/{session_id}")
def patch_session(notebook_id: str, session_id: str, body: SessionPatch) -> dict[str, Any]:
    try:
        values = body.model_dump(exclude_none=True)
        enabled = values.pop("enabled_as_source", None)
        if "title" in values:
            values["title_is_auto"] = False
        if values:
            notebook_store.patch_session(notebook_id, session_id, values)
        if enabled is not None:
            notebook_store.set_session_source(notebook_id, session_id, enabled)
        return notebook_store.get(notebook_id, session_id)
    except KeyError as exc:
        raise HTTPException(404, "Transcript session not found") from exc


@app.delete("/api/notebooks/{notebook_id}/sessions/{session_id}")
def delete_session(notebook_id: str, session_id: str) -> dict[str, Any]:
    require_not_live(notebook_id, session_id)
    try:
        return notebook_store.delete_session(notebook_id, session_id)
    except KeyError as exc:
        raise HTTPException(404, "Transcript session not found") from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@app.post("/api/notebooks/{notebook_id}/sessions/{session_id}/discard")
def discard_session(notebook_id: str, session_id: str) -> dict[str, Any]:
    require_not_live(notebook_id, session_id)
    try:
        return notebook_store.reset_session(notebook_id, session_id)
    except KeyError as exc:
        raise HTTPException(404, "Session not found") from exc


@app.post("/api/notebooks/{notebook_id}/sessions/{session_id}/finish")
async def finish_session(notebook_id: str, session_id: str) -> dict[str, Any]:
    require_not_live(notebook_id, session_id)
    try:
        session = notebook_store.get_session(notebook_id, session_id)
    except KeyError as exc:
        raise HTTPException(404, "Session not found") from exc
    if session.get("status") != "stopped":
        raise HTTPException(400, "Stop recording before finishing")
    if not session.get("transcript"):
        raise HTTPException(400, "There is no transcript to finish")
    with notebook_store._lock:
        current = notebook_store.get_session(notebook_id, session_id)
        require_not_live(notebook_id, session_id)
        if current.get("status") != "stopped" or current.get("transcript") != session.get("transcript"):
            raise HTTPException(409, "The recording changed while finishing. Reopen it and try again.")
        current["status"] = "complete"
        notebook_store.save_session(current)
    notebook = notebook_store.get_metadata(notebook_id)
    model = effective_settings(notebook)["index_model"]
    notebook_indexer.start_session(notebook_id, session_id, model)
    new_session = notebook_store.create_session(notebook_id)
    notebook_store.patch_notebook(notebook_id, {"active_session_id": session_id})
    return {"finished_session_id": session_id, "new_session_id": new_session["id"],
            "notebook": notebook_store.get(notebook_id, session_id)}


@app.post("/api/notebooks/{notebook_id}/sources")
def add_source(notebook_id: str, body: SourceBody) -> dict[str, Any]:
    try:
        if body.kind == "path":
            return begin_source_index(notebook_id, add_path_source(notebook_id, body.path))
        if body.kind == "url":
            return begin_source_index(notebook_id, add_url_source(notebook_id, body.url, body.title))
        raise HTTPException(400, "Source kind must be path or url")
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc
    except (FileNotFoundError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc


@app.post("/api/notebooks/{notebook_id}/sources/upload")
def upload_source(notebook_id: str, file: UploadFile = File(...)) -> dict[str, Any]:
    try:
        source = add_uploaded_source(notebook_id, file.filename or "source.pdf", file.file)
        return begin_source_index(notebook_id, source)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@app.patch("/api/notebooks/{notebook_id}/sources/{source_id}")
def patch_source(notebook_id: str, source_id: str, body: SourcePatch) -> dict[str, Any]:
    try:
        return update_source(notebook_id, source_id, body.model_dump(exclude_none=True))
    except KeyError as exc:
        raise HTTPException(404, "Source not found") from exc


@app.post("/api/notebooks/{notebook_id}/sources/{source_id}/index")
def reindex_source(notebook_id: str, source_id: str) -> dict[str, Any]:
    try:
        notebook = notebook_store.get_metadata(notebook_id)
        source = next(item for item in notebook.get("sources", []) if item["id"] == source_id)
        return begin_source_index(notebook_id, source)
    except (KeyError, StopIteration) as exc:
        raise HTTPException(404, "Source not found") from exc


@app.delete("/api/notebooks/{notebook_id}/sources/{source_id}", status_code=204,
            response_class=Response)
def delete_source(notebook_id: str, source_id: str) -> Response:
    try:
        remove_source(notebook_id, source_id)
    except KeyError as exc:
        raise HTTPException(404, "Source not found") from exc
    return Response(status_code=204)


IMAGE_MEDIA_TYPES = {
    ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".webp": "image/webp",
}


def _inline_source_response(path: Path, media_type: str) -> FileResponse:
    """Preview responses stay in the app: inline disposition, explicit MIME, no sniffing."""
    filename = path.name.replace('"', "")
    return FileResponse(path, media_type=media_type, headers={
        "Content-Disposition": f'inline; filename="{filename}"',
        "X-Content-Type-Options": "nosniff",
    })


@app.get("/api/notebooks/{notebook_id}/sources/{source_id}/content")
def source_content(notebook_id: str, source_id: str):
    try:
        notebook = notebook_store.get_metadata(notebook_id)
        source = next(item for item in notebook.get("sources", []) if item["id"] == source_id)
    except (KeyError, StopIteration) as exc:
        raise HTTPException(404, "Source not found") from exc
    if source["kind"] == "url":
        return {"url": source["url"]}
    path = Path(source["path"])
    if not path.exists():
        raise HTTPException(404, "Source file is missing")
    suffix = path.suffix.casefold()
    if source["kind"] == "pdf" or suffix == ".pdf":
        return _inline_source_response(path, "application/pdf")
    if source["kind"] == "image" or suffix in IMAGE_EXTENSIONS:
        return _inline_source_response(path, IMAGE_MEDIA_TYPES.get(suffix, "application/octet-stream"))
    return PlainTextResponse(path.read_text(encoding="utf-8", errors="replace"),
                             media_type="text/plain",
                             headers={"Content-Disposition": "inline",
                                      "X-Content-Type-Options": "nosniff"})


@app.get("/api/notebooks/{notebook_id}/sources/{source_id}/index")
def source_index(notebook_id: str, source_id: str) -> dict[str, Any]:
    try:
        notebook = notebook_store.get_metadata(notebook_id)
        source = next(item for item in notebook.get("sources", []) if item["id"] == source_id)
    except (KeyError, StopIteration) as exc:
        raise HTTPException(404, "Source not found") from exc
    index = notebook_indexer.load(notebook_id, "source", source_id)
    if not index:
        return {
            "status": source.get("index_status", "pending"),
            "stage": source.get("index_stage", "Waiting to index"),
            "progress": source.get("index_progress", 0),
            "error": source.get("index_error", ""),
            "title": source.get("title", "Source"),
        }
    return {
        "status": "ready", "stage": "Indexed", "progress": 100,
        "title": index.get("title", source.get("title", "Source")),
        "source_kind": index.get("source_kind", source.get("kind", "")),
        "summary": index.get("summary", ""), "topics": index.get("topics", []),
        "keywords": index.get("keywords", []), "model": index.get("model", ""),
        "created_at": index.get("created_at", ""),
        "chunk_count": len(index.get("chunks", [])),
        "embedding_status": index.get("embedding_status", "disabled"),
        "embedding_error": index.get("embedding_error", ""),
    }


@app.post("/api/notebooks/{notebook_id}/sessions/{session_id}/refresh")
async def refresh_notes(notebook_id: str, session_id: str,
                        body: RefreshBody) -> dict[str, Any]:
    try:
        return await generate_notes(notebook_id, session_id, body.section, live=not body.final)
    except KeyError as exc:
        raise HTTPException(404, "Notebook or transcript session not found") from exc
    except (RuntimeError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc


@app.post("/api/notebooks/{notebook_id}/sessions/{session_id}/retranscribe")
async def retranscribe(notebook_id: str, session_id: str,
                       body: RetranscribeBody) -> dict[str, Any]:
    require_not_live(notebook_id, session_id)
    try:
        notebook = notebook_store.get_metadata(notebook_id)
        session = notebook_store.get_session(notebook_id, session_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook or transcript session not found") from exc
    if not session.get("audio_file"):
        raise HTTPException(400, "This transcript has no saved raw audio")
    audio_path = notebook_store.notebook_dir(notebook_id) / session["audio_file"]
    if not audio_path.exists():
        raise HTTPException(404, "The saved raw audio file is missing")
    settings = effective_settings(notebook)
    model = settings["whisper_model"]
    try:
        segments, detected_language, language_probability = await asyncio.to_thread(
            transcribe_saved_file, whisper_manager, str(audio_path), settings,
            contextual_prompt(settings, notebook, session))
    except RuntimeError as exc:
        raise HTTPException(400, str(exc)) from exc
    if not segments:
        raise HTTPException(400, "The selected model did not detect speech")
    with notebook_store._lock:
        require_not_live(notebook_id, session_id)
        try:
            current = notebook_store.get_session(notebook_id, session_id)
        except KeyError as exc:
            raise HTTPException(409, "The recording was removed while re-transcribing") from exc
        if (current.get("audio_file") != session.get("audio_file")
                or current.get("active_transcription_id") != session.get("active_transcription_id")
                or current.get("transcript") != session.get("transcript")):
            raise HTTPException(409, "The recording changed while re-transcribing. Reopen it and try again.")
        run_id = str(uuid4())
        current.setdefault("transcription_runs", []).append({
            "id": run_id, "created_at": utc_now(),
            "model": (settings["transcription_api_model"]
                      if settings.get("transcription_engine") == "api" else model),
            "kind": "full-audio-retranscription", "segments": segments,
            "requested_language": settings["language"], "detected_language": detected_language,
            "language_probability": language_probability,
        })
        current.update(active_transcription_id=run_id, transcript=segments,
                       detected_language=detected_language, language_probability=language_probability,
                       status="stopped" if current.get("status") == "stopped" else "transcribed",
                       notes_markdown="", citations=[])
        notebook_store.save_session(current)
    notebook_indexer.start_session(notebook_id, session_id, settings["index_model"])
    if body.summarize:
        return await generate_notes(notebook_id, session_id, live=False)
    return notebook_store.get(notebook_id, session_id)


@app.get("/api/notebooks/{notebook_id}/sessions/{session_id}/index")
def session_index(notebook_id: str, session_id: str) -> dict[str, Any]:
    try:
        session = notebook_store.get_session(notebook_id, session_id)
    except KeyError as exc:
        raise HTTPException(404, "Session not found") from exc
    index = notebook_indexer.load(notebook_id, "session", session_id)
    if not index:
        return {"status": session.get("index_status", "pending"), "title": session.get("title", "Session"),
                "error": session.get("index_error", ""), "progress": 0, "stage": "Waiting to index"}
    return {"status": "ready", "stage": "Indexed", "progress": 100,
            "title": index.get("title", session.get("title", "Session")),
            "source_kind": "transcript", "summary": index.get("summary", ""),
            "topics": index.get("topics", []), "keywords": index.get("keywords", []),
             "model": index.get("model", ""), "created_at": index.get("created_at", ""),
             "chunk_count": len(index.get("chunks", [])),
             "embedding_status": index.get("embedding_status", "disabled"),
             "embedding_error": index.get("embedding_error", "")}


@app.get("/api/notebooks/{notebook_id}/chats/{chat_id}")
def get_chat(notebook_id: str, chat_id: str) -> dict[str, Any]:
    try:
        return notebook_store.get_chat(notebook_id, chat_id)
    except KeyError as exc:
        raise HTTPException(404, "Chat not found") from exc


@app.post("/api/notebooks/{notebook_id}/chats")
def create_chat(notebook_id: str) -> dict[str, Any]:
    try:
        notebook = notebook_store.get_metadata(notebook_id)
        chat = notebook_store.create_chat(notebook_id)
        if not notebook.get("chats"):
            session = notebook_store.get_session(notebook_id, notebook.get("active_session_id", ""))
            for old_turn in session.get("clarifications", []):
                notebook_store.append_chat_turn(notebook_id, chat["id"], {
                    "id": str(uuid4()), "created_at": session.get("updated_at", ""),
                    "question": old_turn.get("question", ""),
                    "answer_markdown": old_turn.get("answer_markdown", ""),
                    "citations": old_turn.get("citations", []), "model": "legacy",
                })
            chat = notebook_store.get_chat(notebook_id, chat["id"])
        notebook_store.patch_notebook(notebook_id, {"active_chat_id": chat["id"]})
        return chat
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc


@app.delete("/api/notebooks/{notebook_id}/chats/{chat_id}")
def delete_chat(notebook_id: str, chat_id: str) -> dict[str, Any]:
    try:
        return notebook_store.delete_chat(notebook_id, chat_id)
    except KeyError as exc:
        raise HTTPException(404, "Chat not found") from exc


def _conversation_text(turns: list[dict[str, Any]]) -> str:
    return "\n\n".join(f"User: {turn.get('question', '')}\nAssistant: {turn.get('answer_markdown', '')}"
                         for turn in turns[-8:])


@app.post("/api/notebooks/{notebook_id}/sessions/{session_id}/chats/{chat_id}/ask")
async def stream_ask(notebook_id: str, session_id: str, chat_id: str, body: AskBody):
    try:
        notebook = notebook_store.get_metadata(notebook_id)
        session = notebook_store.get_session(notebook_id, session_id)
        persistent = chat_id != "temporary"
        chat = notebook_store.get_chat(notebook_id, chat_id) if persistent else {"turns": body.history}
    except KeyError as exc:
        raise HTTPException(404, "Notebook, session, or chat not found") from exc

    async def events():
        queue: asyncio.Queue[dict[str, Any]] = asyncio.Queue()
        loop = asyncio.get_running_loop()
        cancelled = Event()

        def emit(payload: dict[str, Any]) -> None:
            if not cancelled.is_set():
                try:
                    loop.call_soon_threadsafe(queue.put_nowait, payload)
                except RuntimeError:
                    pass  # The client disconnected and its event loop has closed.

        def work() -> dict[str, Any]:
            emit({"type": "activity", "label": "Selecting relevant sources", "kind": "retrieval"})
            settings = effective_settings(notebook)
            inline_images = bool(notebook.get("inline_chat_images_enabled")
                                 and image_ready(settings))
            notebook_indexer.ensure_indexes(notebook, session, settings["index_model"])
            context, excerpts, trace = retrieve_context(
                notebook, session, body.question, source_ids=body.source_ids,
                transcript_run_ids=body.transcript_run_ids)
            emit({"type": "activity", "label": f"Using {len(excerpts)} source excerpts", "kind": "sources"})
            images = [item["image_path"] for item in excerpts if item.get("image_path")]

            def opencode_event(event: dict[str, Any]) -> None:
                if event.get("type") == "tool_use":
                    part = event.get("part", {})
                    name = part.get("tool") or part.get("name") or "OpenCode tool"
                    emit({"type": "activity", "label": f"Running {name}", "kind": "tool"})

            emit({"type": "activity", "label": "OpenCode is reasoning", "kind": "model"})
            result = run_ai(
                ask_prompt(body.question, "", "", context,
                           notebook.get("web_search", False), notebook.get("enabled_mcps", []),
                           notebook.get("citations_enabled", True), _conversation_text(chat.get("turns", [])),
                           inline_images),
                settings, notebook, images, settings["ask_model"], opencode_event, cancelled)
            citations = validate_citations(result, excerpts, result.get("tool_provenance", []),
                                            source_urls(notebook)) if notebook.get("citations_enabled", True) else []
            image_request = result.get("image_generation") if isinstance(result.get("image_generation"), dict) else None
            turn = {"id": str(uuid4()), "created_at": utc_now(),
                    "question": body.question, "answer_markdown": cited_markdown(result.get("answer_markdown", ""), citations),
                    "citations": citations, "model": settings["ask_model"],
                    "source_snapshot": {
                        "source_ids": trace.get("captured_source_ids", []),
                        "transcript_run_ids": trace.get("captured_transcript_run_ids", []),
                    }, "retrieval_mode": trace.get("mode", "")}
            if image_request and inline_images:
                orientation = str(image_request.get("orientation", "landscape"))
                if orientation not in {"landscape", "portrait", "square"}:
                    orientation = "landscape"
                size = {"landscape": "1536x1024", "portrait": "1024x1536",
                        "square": "1024x1024"}[orientation]
                visual_style = str(image_request.get("visual_style", "auto"))
                if visual_style not in {"auto", "editorial", "minimal", "technical", "playful",
                                      "photorealistic"}:
                    visual_style = "auto"
                detail = str(image_request.get("detail", "standard"))
                if detail not in {"concise", "standard", "detailed"}:
                    detail = "standard"
                kind = str(image_request.get("kind", "illustration"))
                if kind not in {"illustration", "diagram", "visualization", "graph", "chart"}:
                    kind = "illustration"
                prompt = str(image_request.get("prompt", "")).strip()[:1600]
                if prompt:
                    emit({"type": "activity", "label": f"Generating {kind}", "kind": "image"})
                    try:
                        turn["generated_image"] = generate_inline_image_asset(
                            notebook_id,
                            f"Create a high-quality {kind}. Composition: {orientation}. "
                            f"Visual style: {visual_style}. Detail: {detail}. {prompt}",
                            size=size, label=(str(image_request.get("title", "")).strip()[:120]
                                              or f"Generated {kind}"))
                    except ImageError as exc:
                        turn["image_generation_error"] = str(exc)
            if persistent and not cancelled.is_set():
                notebook_store.append_chat_turn(notebook_id, chat_id, turn)
            return turn

        task = asyncio.create_task(asyncio.to_thread(work))
        try:
            while not task.done() or not queue.empty():
                try:
                    item = await asyncio.wait_for(queue.get(), timeout=1)
                    yield json.dumps(item) + "\n"
                except asyncio.TimeoutError:
                    yield json.dumps({"type": "heartbeat"}) + "\n"
            turn = await task
            yield json.dumps({"type": "final", "turn": turn}) + "\n"
        except Exception as exc:  # noqa: BLE001
            yield json.dumps({"type": "error", "message": str(exc)}) + "\n"
        finally:
            cancelled.set()
            if not task.done():
                task.cancel()
            await asyncio.gather(task, return_exceptions=True)

    return StreamingResponse(events(), media_type="application/x-ndjson",
                             headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"})


@app.post("/api/notebooks/{notebook_id}/sessions/{session_id}/ask")
async def ask_session(notebook_id: str, session_id: str, body: AskBody) -> dict[str, Any]:
    try:
        notebook = notebook_store.get_metadata(notebook_id)
        session = notebook_store.get_session(notebook_id, session_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook or transcript session not found") from exc
    transcript = transcript_text(session)
    settings = effective_settings(notebook)
    notebook_indexer.ensure_indexes(notebook, session, settings["index_model"])
    context, excerpts = await asyncio.to_thread(
        context_for, notebook, session, body.question)
    image_paths = [item["image_path"] for item in excerpts if item.get("image_path")]
    try:
        result = await asyncio.to_thread(
            run_ai,
            ask_prompt(body.question, transcript, session.get("notes_markdown", ""), context,
                       notebook.get("web_search", False), notebook.get("enabled_mcps", []),
                       notebook.get("citations_enabled", True)),
            settings, notebook, image_paths, settings["ask_model"])
    except (RuntimeError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc
    citations = []
    if notebook.get("citations_enabled", True):
        citations = validate_citations(
            result, excerpts, result.get("tool_provenance", []), source_urls(notebook))
    item = {"question": body.question, "answer_markdown": cited_markdown(result.get("answer_markdown", ""), citations),
            "citations": citations}
    with notebook_store._lock:
        current = notebook_store.get_session(notebook_id, session_id)
        current.setdefault("clarifications", []).append(item)
        notebook_store.save_session(current)
    return item


@app.get("/api/notebooks/{notebook_id}/workspace")
def get_workspace(notebook_id: str) -> dict[str, Any]:
    try:
        return notebook_store.get_workspace(notebook_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc


@app.patch("/api/notebooks/{notebook_id}/workspace")
def patch_workspace(notebook_id: str, body: WorkspacePatch) -> dict[str, Any]:
    values = body.model_dump(exclude_none=True)
    expected = values.pop("expected_revision", None)
    try:
        return notebook_store.patch_workspace(notebook_id, values, expected)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc
    except ConflictError as exc:
        raise HTTPException(409, str(exc)) from exc


@app.post("/api/settings/image")
def save_image_settings(body: ImageSettingsBody) -> dict[str, Any]:
    values = body.model_dump(exclude={"notebook_id"})
    try:
        notebook = notebook_store.get_metadata(body.notebook_id) if body.notebook_id else None
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc
    current = effective_settings(notebook) if notebook else settings_store.load()
    merged = {**current, **values}
    if not body.image_api_key:
        values.pop("image_api_key", None)
        merged["image_api_key"] = current.get("image_api_key", "")
    if body.image_clear_api_key:
        merged["image_api_key"] = ""
    if values.get("image_enabled"):
        error = image_settings_error(merged)
        if error:
            raise HTTPException(400, error)
    if not notebook:
        return settings_store.update(values)
    result = settings_store.update_notebook(body.notebook_id, notebook.get("config", {}), values)
    notebook_store.patch_notebook(body.notebook_id, {"config": result})
    return result


@app.post("/api/settings/image/test")
async def test_image_settings_endpoint(body: ImageSettingsBody) -> dict[str, Any]:
    try:
        notebook = notebook_store.get_metadata(body.notebook_id) if body.notebook_id else None
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc
    current = effective_settings(notebook) if notebook else settings_store.load()
    merged = {**current, **body.model_dump(exclude={"notebook_id"})}
    if not body.image_api_key:
        merged["image_api_key"] = current.get("image_api_key", "")
    if body.image_clear_api_key:
        merged["image_api_key"] = ""
    merged["image_enabled"] = True  # An explicit test always attempts one request.
    try:
        return await asyncio.to_thread(test_image_settings, merged)
    except (ImageError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc


@app.post("/api/notebooks/{notebook_id}/probe-vision")
async def probe_notebook_vision(notebook_id: str, body: ModelQuery) -> dict[str, Any]:
    try:
        notebook = notebook_store.get_metadata(notebook_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc
    model = body.model or effective_settings(notebook)["study_model"]
    try:
        return await asyncio.to_thread(probe_vision, model)
    except Exception as exc:  # noqa: BLE001
        raise HTTPException(400, str(exc)) from exc


@app.get("/api/notebooks/{notebook_id}/capabilities")
def notebook_capabilities(notebook_id: str) -> dict[str, Any]:
    try:
        notebook_store.get_metadata(notebook_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc
    return {"models": capability_store.merge_models(opencode_models())}


@app.patch("/api/notebooks/{notebook_id}/chats/{chat_id}")
def patch_chat(notebook_id: str, chat_id: str, body: ChatPatch) -> dict[str, Any]:
    try:
        chat = notebook_store.get_chat(notebook_id, chat_id)
    except KeyError as exc:
        raise HTTPException(404, "Chat not found") from exc
    title = (body.title or "").strip()
    if title:
        chat["title"] = title[:120]
        chat["title_is_auto"] = False
        notebook_store.save_chat(chat)
        notebook_store.patch_notebook(notebook_id, {"active_chat_id": chat_id})
    return chat


@app.post("/api/notebooks/{notebook_id}/chats/temporary/enter")
def enter_temporary_chat(notebook_id: str) -> dict[str, Any]:
    try:
        return notebook_store.enter_temporary_chat(notebook_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc


@app.post("/api/notebooks/{notebook_id}/chats/temporary/exit")
def exit_temporary_chat(notebook_id: str) -> dict[str, Any]:
    try:
        return notebook_store.exit_temporary_chat(notebook_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc


@app.get("/api/notebooks/{notebook_id}/sessions/{session_id}")
def get_session_route(notebook_id: str, session_id: str) -> dict[str, Any]:
    try:
        return notebook_store.get(notebook_id, session_id)
    except KeyError as exc:
        raise HTTPException(404, "Transcript session not found") from exc


@app.patch("/api/notebooks/{notebook_id}/sessions/{session_id}/clarified")
def patch_clarified_transcript(notebook_id: str, session_id: str,
                               body: ClarifiedPatch) -> dict[str, Any]:
    try:
        clarified = notebook_store.save_clarified_transcript(
            notebook_id, session_id, body.model_dump(exclude_none=True), body.expected_revision)
    except KeyError as exc:
        raise HTTPException(404, "Transcript session not found") from exc
    except ConflictError as exc:
        raise HTTPException(409, str(exc)) from exc
    return {"clarified_transcript": clarified,
            "notebook": notebook_store.get(notebook_id, session_id)}


@app.post("/api/notebooks/{notebook_id}/sessions/{session_id}/clarified/generate")
async def clarify_transcript(notebook_id: str, session_id: str,
                             body: ClarifiedGenerateBody) -> dict[str, Any]:
    require_not_live(notebook_id, session_id)
    try:
        session = notebook_store.get_session(notebook_id, session_id)
        if body.background:
            job = jobs_store.create(
                notebook_id, "clarification", session_id,
                {"instruction": body.instruction, "source_ids": body.source_ids or [],
                 "run_id": session.get("active_transcription_id", "")},
                idempotency_key=f"clarification:{session_id}")
            job = jobs_store.get(notebook_id, job["id"])
            return {"job": job, "notebook": notebook_store.get(notebook_id, session_id)}
        clarified = await generate_clarified_transcript(notebook_id, session_id,
                                                         body.instruction, body.source_ids)
    except KeyError as exc:
        raise HTTPException(404, "Transcript session not found") from exc
    except (RuntimeError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc
    return {"clarified_transcript": clarified,
            "notebook": notebook_store.get(notebook_id, session_id)}


@app.get("/api/notebooks/{notebook_id}/sessions/{session_id}/transcriptions")
def list_transcriptions(notebook_id: str, session_id: str) -> list[dict[str, Any]]:
    try:
        session = notebook_store.get_session(notebook_id, session_id)
    except KeyError as exc:
        raise HTTPException(404, "Transcript session not found") from exc
    active = session.get("active_transcription_id", "")
    return [{"id": run.get("id", ""), "kind": run.get("kind", ""),
             "model": run.get("model", ""), "created_at": run.get("created_at", ""),
             "segment_count": len(run.get("segments") or []),
             "active": run.get("id", "") == active}
            for run in session.get("transcription_runs", [])]


@app.post("/api/notebooks/{notebook_id}/sessions/{session_id}/transcriptions/{run_id}/promote")
def promote_transcription(notebook_id: str, session_id: str, run_id: str) -> dict[str, Any]:
    require_not_live(notebook_id, session_id)
    try:
        notebook_store.promote_run(notebook_id, session_id, run_id)
    except KeyError as exc:
        raise HTTPException(404, "Transcription run not found") from exc
    notebook = notebook_store.get_metadata(notebook_id)
    notebook_indexer.start_session(notebook_id, session_id,
                                   effective_settings(notebook)["index_model"])
    return notebook_store.get(notebook_id, session_id)


@app.delete("/api/notebooks/{notebook_id}/sessions/{session_id}/transcriptions/{run_id}")
def delete_transcription(notebook_id: str, session_id: str, run_id: str) -> dict[str, Any]:
    require_not_live(notebook_id, session_id)
    try:
        notebook_store.delete_run(notebook_id, session_id, run_id)
    except KeyError as exc:
        raise HTTPException(404, "Transcription run not found") from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    return notebook_store.get(notebook_id, session_id)


@app.post("/api/notebooks/{notebook_id}/sessions/{session_id}/retranscriptions")
def create_retranscription(notebook_id: str, session_id: str,
                           body: RetranscriptionBody) -> dict[str, Any]:
    require_not_live(notebook_id, session_id)
    try:
        session = notebook_store.get_session(notebook_id, session_id)
    except KeyError as exc:
        raise HTTPException(404, "Transcript session not found") from exc
    if not session.get("audio_file"):
        raise HTTPException(400, "This transcript has no saved raw audio")
    job = jobs_store.create(notebook_id, "retranscription", session_id,
                            {"language": body.language, "audio_file": session["audio_file"]},
                            idempotency_key=f"retranscription:{session_id}")
    return {"job": job, "notebook": notebook_store.get(notebook_id, session_id)}


@app.get("/api/notebooks/{notebook_id}/retranscriptions")
def list_retranscriptions(notebook_id: str) -> list[dict[str, Any]]:
    try:
        notebook_store.get_metadata(notebook_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc
    return jobs_store.list(notebook_id, kind="retranscription")


@app.get("/api/notebooks/{notebook_id}/jobs")
def list_jobs(notebook_id: str, active_only: bool = False, kind: str = "",
              target_id: str = "") -> list[dict[str, Any]]:
    try:
        notebook_store.get_metadata(notebook_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc
    return jobs_store.list(notebook_id, active_only=active_only, kind=kind, target_id=target_id)


@app.post("/api/notebooks/{notebook_id}/jobs/{job_id}/retry")
def retry_job(notebook_id: str, job_id: str) -> dict[str, Any]:
    try:
        return jobs_store.retry(notebook_id, job_id)
    except KeyError as exc:
        raise HTTPException(404, "Job not found") from exc


@app.post("/api/notebooks/{notebook_id}/jobs/{job_id}/cancel")
def cancel_job(notebook_id: str, job_id: str) -> dict[str, Any]:
    try:
        return jobs_store.cancel(notebook_id, job_id)
    except KeyError as exc:
        raise HTTPException(404, "Job not found") from exc


@app.get("/api/notebooks/{notebook_id}/summary")
def get_notebook_summary(notebook_id: str) -> dict[str, Any]:
    try:
        notebook = notebook_store.get_metadata(notebook_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc
    return notebook.get("notebook_summary") or {}


@app.post("/api/notebooks/{notebook_id}/summary")
async def refresh_notebook_summary(notebook_id: str,
                                   body: NotebookSummaryBody) -> dict[str, Any]:
    try:
        summary = await generate_notebook_summary(notebook_id, body)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc
    except (RuntimeError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc
    return {"summary": summary, "notebook": notebook_store.get(notebook_id)}


@app.post("/api/notebooks/{notebook_id}/search/test")
async def search_diagnostics(notebook_id: str, body: SearchTestBody) -> dict[str, Any]:
    try:
        notebook = notebook_store.get_metadata(notebook_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc
    return await asyncio.to_thread(search_test, notebook, body.query,
                                   body.source_ids, body.transcript_run_ids)


@app.post("/api/notebooks/{notebook_id}/retrieve")
async def retrieve_diagnostics(notebook_id: str, body: SearchTestBody) -> dict[str, Any]:
    try:
        notebook = notebook_store.get_metadata(notebook_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc

    def run() -> dict[str, Any]:
        context, excerpts, trace = retrieve_context(
            notebook, None, body.query, "", total_limit=12,
            source_ids=body.source_ids, transcript_run_ids=body.transcript_run_ids)
        return {"context": context, "excerpts": excerpts, "trace": trace}

    return await asyncio.to_thread(run)


@app.post("/api/notebooks/{notebook_id}/citations/resolve")
def resolve_citations_route(notebook_id: str, body: CitationResolveBody) -> dict[str, Any]:
    try:
        notebook = notebook_store.get_metadata(notebook_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc
    return {"citations": [evidence_for(notebook, citation) for citation in body.citations]}


@app.get("/api/notebooks/{notebook_id}/citations/{citation_id}")
def citation_evidence(notebook_id: str, citation_id: str) -> dict[str, Any]:
    try:
        notebook = notebook_store.get_metadata(notebook_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc
    return evidence_for(notebook, find_citation(notebook, citation_id))


@app.get("/api/notebooks/{notebook_id}/sources/{source_id}/download")
def download_source(notebook_id: str, source_id: str):
    try:
        notebook = notebook_store.get_metadata(notebook_id)
        source = next(item for item in notebook.get("sources", []) if item["id"] == source_id)
    except (KeyError, StopIteration) as exc:
        raise HTTPException(404, "Source not found") from exc
    if source["kind"] == "url":
        return {"url": source["url"]}
    path = Path(source["path"])
    if not path.exists():
        raise HTTPException(404, "Source file is missing")
    return FileResponse(path, filename=path.name,
                        headers={"X-Content-Type-Options": "nosniff"})


ARTIFACT_KINDS = {"study_guide", "quiz", "flashcards", "slide_deck", "image"}


def _get_notebook(notebook_id: str) -> dict[str, Any]:
    try:
        return notebook_store.get_metadata(notebook_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc


def _get_family(notebook_id: str, family_id: str) -> dict[str, Any]:
    try:
        return artifact_store.get_family(notebook_id, family_id)
    except KeyError as exc:
        raise HTTPException(404, "Artifact not found") from exc


@app.get("/api/notebooks/{notebook_id}/artifacts")
def list_artifacts(notebook_id: str, kind: str = "") -> list[dict[str, Any]]:
    _get_notebook(notebook_id)
    return artifact_store.list(notebook_id, kind)


@app.post("/api/notebooks/{notebook_id}/artifacts")
def create_artifact(notebook_id: str, body: ArtifactCreateBody) -> dict[str, Any]:
    notebook = _get_notebook(notebook_id)
    if body.kind not in ARTIFACT_KINDS:
        raise HTTPException(400, "Unknown artifact type")
    try:
        options = normalize_options(body.kind, body.options)
    except (ArtifactError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc
    query = body.instruction.strip() or f"Generate a {body.kind.replace('_', ' ')} from these sources"
    snapshot = capture_source_snapshot(notebook, body.source_ids, body.transcript_run_ids, query)
    family = artifact_store.create_family(notebook_id, body.kind, options, snapshot,
                                          title=body.title, instruction=body.instruction)
    revision = artifact_store.create_revision(notebook_id, family, snapshot, options,
                                              instruction=body.instruction)
    job = jobs_store.create(notebook_id, "artifact", family["family_id"], {
        "family_id": family["family_id"], "revision_id": revision["id"],
        "options": options, "instruction": body.instruction}, run=False)
    family = artifact_store.get_family(notebook_id, family["family_id"])
    family["latest_job_id"] = job["id"]
    artifact_store.save_family(notebook_id, family)
    job = jobs_store.start(notebook_id, job["id"])
    return {"family": artifact_store.get_family(notebook_id, family["family_id"]), "job": job}


@app.get("/api/notebooks/{notebook_id}/artifacts/{family_id}")
def get_artifact(notebook_id: str, family_id: str) -> dict[str, Any]:
    family = _get_family(notebook_id, family_id)
    return {"family": family,
            "revisions": artifact_store.list_revisions(notebook_id, family_id),
            "draft": artifact_store.get_draft(notebook_id, family_id)}


@app.patch("/api/notebooks/{notebook_id}/artifacts/{family_id}")
def patch_artifact(notebook_id: str, family_id: str, body: ArtifactPatch) -> dict[str, Any]:
    family = _get_family(notebook_id, family_id)
    title = (body.title or "").strip()
    if title:
        family["title"] = title[:120]
        family["title_is_auto"] = False
        artifact_store.save_family(notebook_id, family)
    return family


@app.delete("/api/notebooks/{notebook_id}/artifacts/{family_id}")
def delete_artifact(notebook_id: str, family_id: str) -> dict[str, Any]:
    _get_family(notebook_id, family_id)
    artifact_store.delete_family(notebook_id, family_id)
    return {"notebook": notebook_store.get(notebook_id)}


@app.post("/api/notebooks/{notebook_id}/artifacts/{family_id}/duplicate")
def duplicate_artifact(notebook_id: str, family_id: str) -> dict[str, Any]:
    _get_family(notebook_id, family_id)
    return {"family": artifact_store.duplicate_family(notebook_id, family_id)}


@app.get("/api/notebooks/{notebook_id}/artifacts/{family_id}/revisions")
def list_artifact_revisions(notebook_id: str, family_id: str) -> list[dict[str, Any]]:
    _get_family(notebook_id, family_id)
    return artifact_store.list_revisions(notebook_id, family_id)


@app.get("/api/notebooks/{notebook_id}/artifacts/{family_id}/revisions/{revision_id}")
def get_artifact_revision(notebook_id: str, family_id: str, revision_id: str) -> dict[str, Any]:
    _get_family(notebook_id, family_id)
    try:
        return artifact_store.get_revision(notebook_id, family_id, revision_id)
    except KeyError as exc:
        raise HTTPException(404, "Revision not found") from exc


@app.delete("/api/notebooks/{notebook_id}/artifacts/{family_id}/revisions/{revision_id}")
def delete_artifact_revision(notebook_id: str, family_id: str,
                             revision_id: str) -> dict[str, Any]:
    _get_family(notebook_id, family_id)
    active = next((job for job in jobs_store.list(notebook_id, target_id=family_id)
                   if job.get("status") not in {"succeeded", "failed", "interrupted", "cancelled"}
                   and (job.get("input_snapshot") or {}).get("revision_id") == revision_id), None)
    if active:
        raise HTTPException(409, "Cancel this revision's generation before deleting it")
    try:
        return artifact_store.delete_revision(notebook_id, family_id, revision_id)
    except KeyError as exc:
        raise HTTPException(404, "Revision not found") from exc
    except (ArtifactError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc


def _artifact_options(family: dict[str, Any], options: dict[str, Any] | None) -> dict[str, Any]:
    try:
        return normalize_options(family["type"], options if options is not None
                                 else family.get("options"))
    except (ArtifactError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc


def _start_artifact_job(notebook_id: str, family: dict[str, Any],
                        revision: dict[str, Any], options: dict[str, Any],
                        instruction: str) -> dict[str, Any]:
    job = jobs_store.create(notebook_id, "artifact", family["family_id"], {
        "family_id": family["family_id"], "revision_id": revision["id"],
        "options": options, "instruction": instruction}, run=False)
    family = artifact_store.get_family(notebook_id, family["family_id"])
    family["latest_job_id"] = job["id"]
    artifact_store.save_family(notebook_id, family)
    return jobs_store.start(notebook_id, job["id"])


@app.post("/api/notebooks/{notebook_id}/artifacts/{family_id}/regenerate")
def regenerate_artifact(notebook_id: str, family_id: str,
                        body: ArtifactRegenerateBody) -> dict[str, Any]:
    family = _get_family(notebook_id, family_id)
    notebook = _get_notebook(notebook_id)
    options = _artifact_options(family, body.options)
    query = body.instruction.strip() or f"Regenerate this {family['type'].replace('_', ' ')}"
    snapshot = capture_source_snapshot(notebook, body.source_ids, body.transcript_run_ids, query)
    revision = artifact_store.create_revision(
        notebook_id, family, snapshot, options,
        parent_revision_id=family.get("current_revision_id", ""), instruction=body.instruction)
    job = _start_artifact_job(notebook_id, family, revision, options, body.instruction)
    return {"family": artifact_store.get_family(notebook_id, family_id), "job": job}


@app.post("/api/notebooks/{notebook_id}/artifacts/{family_id}/revisions/{revision_id}/revise")
def revise_artifact(notebook_id: str, family_id: str, revision_id: str,
                    body: ArtifactReviseBody) -> dict[str, Any]:
    family = _get_family(notebook_id, family_id)
    notebook = _get_notebook(notebook_id)
    try:
        base = artifact_store.get_revision(notebook_id, family_id, revision_id)
    except KeyError as exc:
        raise HTTPException(404, "Revision not found") from exc
    options = _artifact_options(family, body.options)
    snapshot = base.get("source_snapshot") or capture_source_snapshot(
        notebook, None, None, body.instruction)
    revision = artifact_store.create_revision(
        notebook_id, family, snapshot, options, parent_revision_id=revision_id,
        instruction=body.instruction)
    job = _start_artifact_job(notebook_id, family, revision, options, body.instruction)
    return {"family": artifact_store.get_family(notebook_id, family_id), "job": job}


@app.get("/api/notebooks/{notebook_id}/artifacts/{family_id}/draft")
def get_artifact_draft(notebook_id: str, family_id: str) -> dict[str, Any]:
    _get_family(notebook_id, family_id)
    draft = artifact_store.get_draft(notebook_id, family_id)
    if not draft:
        raise HTTPException(404, "No draft")
    return draft


@app.put("/api/notebooks/{notebook_id}/artifacts/{family_id}/draft")
def put_artifact_draft(notebook_id: str, family_id: str,
                       body: DraftPatchBody) -> dict[str, Any]:
    family = _get_family(notebook_id, family_id)
    try:
        content = parse_content(family["type"], body.content)
    except ArtifactError as exc:
        raise HTTPException(400, str(exc)) from exc
    return artifact_store.save_draft(notebook_id, family_id, content,
                                     body.options or family.get("options"))


@app.post("/api/notebooks/{notebook_id}/artifacts/{family_id}/draft/publish")
def publish_artifact_draft(notebook_id: str, family_id: str) -> dict[str, Any]:
    _get_family(notebook_id, family_id)
    try:
        result = artifact_store.publish_draft(notebook_id, family_id)
    except (ArtifactError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc
    return {"revision": result["revision"], "family": result["family"]}


@app.get("/api/notebooks/{notebook_id}/artifacts/{family_id}/revisions/{revision_id}/state")
def get_artifact_state(notebook_id: str, family_id: str, revision_id: str) -> dict[str, Any]:
    _get_family(notebook_id, family_id)
    try:
        return artifact_store.get_state(notebook_id, family_id, revision_id)
    except KeyError as exc:
        raise HTTPException(404, "Revision not found") from exc


@app.put("/api/notebooks/{notebook_id}/artifacts/{family_id}/revisions/{revision_id}/state")
def put_artifact_state(notebook_id: str, family_id: str, revision_id: str,
                       body: ArtifactStateBody) -> dict[str, Any]:
    _get_family(notebook_id, family_id)
    try:
        return artifact_store.save_state(notebook_id, family_id, revision_id, body.state)
    except KeyError as exc:
        raise HTTPException(404, "Revision not found") from exc


@app.post("/api/notebooks/{notebook_id}/artifacts/{family_id}/revisions/{revision_id}/attempts")
def create_artifact_attempt(notebook_id: str, family_id: str, revision_id: str) -> dict[str, Any]:
    _get_family(notebook_id, family_id)
    try:
        return artifact_store.create_attempt(notebook_id, family_id, revision_id)
    except KeyError as exc:
        raise HTTPException(404, "Revision not found") from exc
    except (ArtifactError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc


@app.post("/api/notebooks/{notebook_id}/artifacts/{family_id}/revisions/{revision_id}"
          "/attempts/{attempt_id}/submit")
def submit_artifact_attempt(notebook_id: str, family_id: str, revision_id: str,
                            attempt_id: str, body: AttemptSubmitBody) -> dict[str, Any]:
    _get_family(notebook_id, family_id)
    try:
        return artifact_store.submit_attempt(notebook_id, family_id, revision_id,
                                             attempt_id, body.answers)
    except KeyError as exc:
        raise HTTPException(404, "Attempt not found") from exc
    except (ArtifactError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc


@app.post("/api/notebooks/{notebook_id}/artifacts/{family_id}/revisions/{revision_id}"
          "/attempts/{attempt_id}/mark")
def mark_artifact_attempt(notebook_id: str, family_id: str, revision_id: str,
                          attempt_id: str, body: AttemptMarkBody) -> dict[str, Any]:
    _get_family(notebook_id, family_id)
    try:
        return artifact_store.mark_attempt_question(
            notebook_id, family_id, revision_id, attempt_id, body.question_id,
            body.correct, body.source)
    except KeyError as exc:
        raise HTTPException(404, "Attempt not found") from exc
    except (ArtifactError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc


@app.get("/api/notebooks/{notebook_id}/artifacts/{family_id}/revisions/{revision_id}/export.pptx")
def export_artifact_pptx(notebook_id: str, family_id: str, revision_id: str) -> Response:
    family = _get_family(notebook_id, family_id)
    if family.get("type") != "slide_deck":
        raise HTTPException(400, "Only slide decks export to PPTX")
    try:
        revision = artifact_store.get_revision(notebook_id, family_id, revision_id)
    except KeyError as exc:
        raise HTTPException(404, "Revision not found") from exc
    deck = revision.get("content") or {}
    assets_dir = notebook_store.notebook_dir(notebook_id) / "assets"
    asset_paths: dict[str, str] = {}
    for slide in deck.get("slides", []):
        asset_id = str(slide.get("image_asset_id") or "")
        if not asset_id:
            continue
        matches = list(assets_dir.glob(f"{asset_id[:8]}-{asset_id}.*"))
        if matches:
            asset_paths[asset_id] = str(matches[0])
    try:
        data = build_pptx(deck, revision.get("citations", []), asset_paths)
    except ArtifactError as exc:
        raise HTTPException(400, str(exc)) from exc
    filename = f"{family.get('title', 'slides')}.pptx".replace('"', "")
    return Response(data,
                    media_type="application/vnd.openxmlformats-officedocument.presentationml.presentation",
                    headers={"Content-Disposition": f'attachment; filename="{filename}"'})


@app.post("/api/notebooks/{notebook_id}/images")
def generate_image(notebook_id: str, body: ImageGenerateBody) -> dict[str, Any]:
    notebook = _get_notebook(notebook_id)
    settings = effective_settings(notebook)
    if not image_ready(settings):
        raise HTTPException(400, image_settings_error(settings)
                            or "Configure image generation first")
    orientation = body.orientation if body.orientation in {"landscape", "portrait", "square"} else "landscape"
    visual_style = body.visual_style if body.visual_style in {
        "auto", "editorial", "minimal", "technical", "playful", "photorealistic"} else "auto"
    detail = body.detail if body.detail in {"concise", "standard", "detailed"} else "standard"
    snapshot = capture_source_snapshot(notebook, body.source_ids, body.transcript_run_ids,
                                       body.prompt)
    source_context = "\n\n".join(str(item.get("text", ""))[:1200]
                                   for item in snapshot.get("excerpts", [])[:8])
    prompt = (f"Create an educational infographic in a {orientation} composition. "
              f"Visual style: {visual_style}. Level of detail: {detail}. "
              f"User description: {body.prompt}")
    if source_context:
        prompt += ("\nUse the following source material for factual content, but do not print "
                   f"citation IDs in the visual:\n{source_context}")
    orientation_size = {"landscape": "1536x1024", "portrait": "1024x1536",
                        "square": "1024x1024"}[orientation]
    options = {"prompt": prompt, "description": body.prompt,
                "size": body.size or orientation_size,
                "title": body.title, "parent_artifact_id": body.parent_artifact_id,
                "orientation": orientation, "visual_style": visual_style, "detail": detail}
    family = artifact_store.create_family(notebook_id, "image", options, snapshot,
                                          title=body.title or body.prompt[:60])
    revision = artifact_store.create_revision(notebook_id, family, snapshot, options)
    job = jobs_store.create(notebook_id, "image", family["family_id"], {
        "family_id": family["family_id"], "revision_id": revision["id"],
        "options": options}, run=False)
    family = artifact_store.get_family(notebook_id, family["family_id"])
    family["latest_job_id"] = job["id"]
    artifact_store.save_family(notebook_id, family)
    job = jobs_store.start(notebook_id, job["id"])
    return {"family": artifact_store.get_family(notebook_id, family["family_id"]), "job": job}


@app.get("/api/notebooks/{notebook_id}/assets/{asset_id}")
def get_asset(notebook_id: str, asset_id: str):
    try:
        notebook_dir = notebook_store.notebook_dir(notebook_id)
    except KeyError as exc:
        raise HTTPException(404, "Notebook not found") from exc
    if not re.fullmatch(r"[a-f0-9-]{36}", asset_id):
        raise HTTPException(404, "Asset not found")
    matches = list((notebook_dir / "assets").glob(f"{asset_id[:8]}-{asset_id}.*"))
    if not matches:
        raise HTTPException(404, "Asset not found")
    return FileResponse(matches[0], headers={"X-Content-Type-Options": "nosniff"})


@app.websocket("/ws/live/{notebook_id}/{session_id}")
async def live_socket(websocket: WebSocket, notebook_id: str, session_id: str) -> None:
    from .live import run_live_socket

    await run_live_socket(
        websocket, notebook_id, session_id, store=notebook_store, manager=whisper_manager,
        settings_for=effective_settings, live_sessions=LIVE_SESSIONS)


app.mount("/assets", StaticFiles(directory=STATIC_DIR), name="assets")


@app.get("/{path:path}")
def frontend(path: str = ""):
    candidate = (STATIC_DIR / path).resolve()
    if not candidate.is_relative_to(STATIC_DIR.resolve()):
        raise HTTPException(404, "Not found")
    return FileResponse(candidate if path and candidate.is_file() else STATIC_DIR / "index.html")
