from __future__ import annotations

import re
import shutil
from datetime import datetime, timezone
from pathlib import Path
from typing import Any
from uuid import uuid4

from .book import book_index, tokens
from .config import effective_settings
from .embeddings import (EmbeddingError, fingerprint, query_embedding_trace, ready)
from .store import notebook_store


ALLOWED_EXTENSIONS = {".pdf", ".txt", ".md", ".png", ".jpg", ".jpeg", ".webp"}
IMAGE_EXTENSIONS = {".png", ".jpg", ".jpeg", ".webp"}


def now() -> str:
    return datetime.now(timezone.utc).isoformat()


def display_type(source: dict[str, Any]) -> str:
    """Normalized original extension for full-extension source badges."""
    if source.get("kind") == "url":
        return "URL"
    path = str(source.get("path") or source.get("original_path") or "")
    suffix = Path(path).suffix.lstrip(".").upper()
    if suffix in {"JPG", "JPEG", "PNG", "WEBP"}:
        return suffix
    if suffix in {"PDF", "TXT", "MD"}:
        return suffix
    return {"pdf": "PDF", "image": "IMG", "text": "TXT"}.get(source.get("kind", ""), "FILE")


def _copy_source(notebook_id: str, original: Path, source_id: str) -> Path:
    safe_name = re.sub(r"[^a-zA-Z0-9._-]+", "-", original.name).strip("-")
    destination = notebook_store.notebook_dir(notebook_id) / "sources" / f"{source_id[:8]}-{safe_name}"
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(original, destination)
    return destination


def _add_copied_source(notebook_id: str, path: Path) -> dict[str, Any]:
    if path.suffix.casefold() not in ALLOWED_EXTENSIONS:
        raise ValueError("Only PDF, TXT, Markdown, PNG, JPG, and WebP sources are supported")
    source_id = str(uuid4())
    destination = _copy_source(notebook_id, path, source_id)
    source = {
        "id": source_id,
        "kind": ("pdf" if path.suffix.casefold() == ".pdf" else
                 "image" if path.suffix.casefold() in IMAGE_EXTENSIONS else "text"),
        "title": path.stem,
        "path": str(destination),
        "original_path": str(path),
        "url": "",
        "extension": path.suffix.lstrip(".").upper(),
        "display_type": display_type({"kind": "pdf" if path.suffix.casefold() == ".pdf" else
                                      "image" if path.suffix.casefold() in IMAGE_EXTENSIONS else "text",
                                      "path": str(path)}),
        "enabled": True,
        "index_status": "pending",
        "index_error": "",
        "index_progress": 0,
        "index_stage": "Queued",
        "added_at": now(),
    }
    return notebook_store.append_source(notebook_id, source)


def add_path_source(notebook_id: str, path_value: str) -> dict[str, Any]:
    path = Path(path_value).expanduser().resolve()
    if not path.exists() or not path.is_file():
        raise FileNotFoundError(path)
    return _add_copied_source(notebook_id, path)


def add_uploaded_source(notebook_id: str, filename: str, stream) -> dict[str, Any]:
    suffix = Path(filename).suffix.casefold()
    if suffix not in ALLOWED_EXTENSIONS:
        raise ValueError("Only PDF, TXT, Markdown, PNG, JPG, and WebP sources are supported")
    source_id = str(uuid4())
    safe_name = re.sub(r"[^a-zA-Z0-9._-]+", "-", Path(filename).name).strip("-")
    destination = notebook_store.notebook_dir(notebook_id) / "sources" / f"{source_id[:8]}-{safe_name}"
    with destination.open("wb") as target:
        shutil.copyfileobj(stream, target)
    source = {
        "id": source_id,
        "kind": "pdf" if suffix == ".pdf" else "image" if suffix in IMAGE_EXTENSIONS else "text",
        "title": Path(filename).stem,
        "path": str(destination),
        "original_path": "",
        "url": "",
        "extension": suffix.lstrip(".").upper(),
        "enabled": True,
        "index_status": "pending",
        "index_error": "",
        "index_progress": 0,
        "index_stage": "Queued",
        "added_at": now(),
    }
    source["display_type"] = display_type(source)
    return notebook_store.append_source(notebook_id, source)


def add_url_source(notebook_id: str, url: str, title: str = "") -> dict[str, Any]:
    if not re.match(r"^https?://", url, re.IGNORECASE):
        raise ValueError("URL must begin with http:// or https://")
    source = {
        "id": str(uuid4()), "kind": "url",
        "title": title.strip() or re.sub(r"^https?://", "", url).split("/")[0],
        "path": "", "original_path": "", "url": url,
        "extension": "", "display_type": "URL",
        "enabled": True, "added_at": now(), "index_status": "pending", "index_error": "",
        "index_progress": 0, "index_stage": "Queued",
    }
    return notebook_store.append_source(notebook_id, source)


def update_source(notebook_id: str, source_id: str, values: dict[str, Any]) -> dict[str, Any]:
    updates: dict[str, Any] = {}
    if "enabled" in values:
        updates["enabled"] = bool(values["enabled"])
    if values.get("title"):
        updates["title"] = str(values["title"]).strip()
    return notebook_store.patch_source(notebook_id, source_id, updates)


def remove_source(notebook_id: str, source_id: str) -> None:
    with notebook_store._lock:
        notebook = notebook_store.get_metadata(notebook_id)
        source = next((item for item in notebook.get("sources", []) if item["id"] == source_id), None)
        if not source:
            raise KeyError(source_id)
        # Tombstone first: citations that depended on this source resolve to a safe state.
        notebook_store.write_tombstone(notebook_id, "source", source_id,
                                       {"title": source.get("title", ""),
                                        "kind": source.get("kind", "")})
        if source.get("path"):
            Path(source["path"]).unlink(missing_ok=True)
        index = notebook_store.notebook_dir(notebook_id) / "indexes" / f"source-{source_id}.json"
        index.unlink(missing_ok=True)
        notebook["sources"] = [item for item in notebook.get("sources", []) if item["id"] != source_id]
        notebook_store._set_workspace(notebook)
        notebook_store.save_notebook(notebook)


def _parse_run_scope(token: str) -> tuple[str, str]:
    """Accept ``run-id``, ``session-id``, or ``session:<id>#<run-id>``."""
    value = str(token or "").strip()
    if value.startswith("session:"):
        value = value[len("session:"):]
    session_id, _, run_id = value.partition("#")
    return session_id.strip(), run_id.strip()


def resolve_scope(notebook: dict[str, Any], source_ids: list[str] | None,
                  transcript_run_ids: list[str] | None,
                  live_session_id: str = "") -> tuple[list[dict[str, Any]], list[dict[str, Any]], list[str]]:
    """Resolve an explicit capture scope to source records and session run scopes.

    ``None`` means the notebook's current enabled selection.  An explicit empty
    list means "no sources", which is how instruction-only generation is sent.
    Viewing a transcript never adds it implicitly.
    """
    warnings: list[str] = []
    sources = notebook.get("sources", [])
    if source_ids is None:
        selected_sources = [source for source in sources if source.get("enabled", True)]
    else:
        wanted = {str(item) for item in source_ids}
        selected_sources = [source for source in sources if source["id"] in wanted]
        missing = wanted - {source["id"] for source in sources}
        for item in missing:
            tomb = notebook_store.resolve_deleted(notebook["id"], "source", item)
            warnings.append(f"Selected source {item[:8]} was deleted"
                            + (f" ({tomb.get('title')})" if tomb else "") + ".")
    summaries = notebook.get("sessions", [])
    by_id = {summary["id"]: summary for summary in summaries}
    scopes: list[dict[str, Any]] = []
    if transcript_run_ids is None:
        for summary in summaries:
            if live_session_id and summary["id"] == live_session_id:
                scopes.append({"session_id": summary["id"], "run_id": "", "live": True,
                               "title": summary.get("title", "Live recording")})
                continue
            if summary.get("enabled_as_source", True):
                scopes.append({"session_id": summary["id"], "run_id": "", "live": False,
                               "title": summary.get("title", "Transcript")})
    else:
        seen: set[tuple[str, str]] = set()
        for token in transcript_run_ids:
            session_id, run_id = _parse_run_scope(token)
            if session_id == live_session_id and live_session_id:
                key = (session_id, "live")
                if key not in seen:
                    seen.add(key)
                    scopes.append({"session_id": session_id, "run_id": "", "live": True,
                                   "title": "Live recording"})
                continue
            if session_id not in by_id:
                tomb = notebook_store.resolve_deleted(notebook["id"], "session", session_id)
                warnings.append(f"Selected transcript {session_id[:8]} was deleted"
                                + (f" ({tomb.get('title')})" if tomb else "") + ".")
                continue
            key = (session_id, run_id)
            if key in seen:
                continue
            seen.add(key)
            scopes.append({"session_id": session_id, "run_id": run_id, "live": False,
                           "title": by_id[session_id].get("title", "Transcript")})
    return selected_sources, scopes, warnings


def _session_for_scope(notebook: dict[str, Any], scope: dict[str, Any],
                       active_session: dict[str, Any] | None) -> tuple[dict[str, Any], dict[str, Any]] | None:
    session_id = scope["session_id"]
    try:
        session = notebook_store.get_session(notebook["id"], session_id)
    except KeyError:
        if active_session and active_session.get("id") == session_id:
            session = active_session
        else:
            return None
    run_id = scope.get("run_id", "")
    if run_id and run_id != session.get("active_transcription_id"):
        run = next((item for item in session.get("transcription_runs", [])
                    if item.get("id") == run_id), None)
        if run is None:
            return None
        return session, run
    if active_session and active_session.get("id") == session_id:
        session = active_session
    return session, {}


def _chunk_excerpt(chunk: dict[str, Any], source_id: str, source_title: str,
                   run_id: str = "", session_id: str = "") -> dict[str, Any]:
    excerpt = {**chunk, "source_id": source_id, "source_title": source_title,
               "quote": chunk.get("quote", str(chunk.get("text", ""))[:1800])}
    if session_id:
        excerpt["session_id"] = session_id
        excerpt["transcription_run_id"] = run_id or ""
    return excerpt


def retrieve_context(notebook: dict[str, Any], active_session: dict[str, Any] | None,
                     query: str, section: str = "", total_limit: int = 12,
                     source_ids: list[str] | None = None,
                     transcript_run_ids: list[str] | None = None,
                     live_session_id: str = "") -> tuple[str, list[dict[str, Any]], dict[str, Any]]:
    """The single production retrieval path used by Chat, summaries, and generators.

    Returns the prompt context, ranked excerpts, and a structured trace that
    reports whether semantic vectors were used and why anything fell back.
    """
    from .indexer import notebook_indexer

    settings = effective_settings(notebook)
    embedded = bool(settings.get("embedding_enabled"))
    configured = ready(settings)
    sources, scopes, warnings = resolve_scope(notebook, source_ids, transcript_run_ids,
                                              live_session_id)
    trace: dict[str, Any] = {
        "mode": "disabled" if not embedded else ("unconfigured" if not configured else "lexical"),
        "query_vector": {"requested": False, "ok": False, "dimensions": 0, "error": ""},
        "candidates": [],
        "excerpts": [],
        "fallback_reason": "",
        "warnings": warnings,
        "source_count": len(sources),
        "transcript_scope_count": len(scopes),
        "captured_source_ids": [source["id"] for source in sources],
        "captured_transcript_run_ids": [
            f"{scope['session_id']}#{scope['run_id']}" for scope in scopes],
    }
    if total_limit <= 0:
        trace["mode"] = "disabled" if not embedded else trace["mode"]
        return "", [], trace

    readiness: dict[tuple[str, str], dict[str, Any]] = {}
    candidates: list[tuple[str, str]] = []
    scoped_sessions: list[dict[str, Any]] = []
    seen_candidates: set[tuple[str, str]] = set()

    def add_candidate(key: tuple[str, str]) -> None:
        if key not in seen_candidates:
            seen_candidates.add(key)
            candidates.append(key)

    for source in sources:
        index = notebook_indexer.load(notebook["id"], "source", source["id"])
        readiness[("source", source["id"])] = {
            "kind": "source", "id": source["id"], "title": source.get("title", "Source"),
            "readiness": source.get("index_status", "pending"),
            "embedded": bool((index or {}).get("embedding_status") == "ready"),
            "selected": False, "lexical_score": 0.0, "semantic_score": 0.0,
        }
        add_candidate(("source", source["id"]))
    for scope in scopes:
        pair = _session_for_scope(notebook, scope, active_session)
        if pair is None:
            continue
        session, run = pair
        run_id = scope.get("run_id", "") or session.get("active_transcription_id", "")
        index = None if run else notebook_indexer.load(notebook["id"], "session", session["id"])
        readiness[("session", f"{scope['session_id']}#{run_id}")] = {
            "kind": "session", "id": scope["session_id"], "run_id": run_id,
            "title": session.get("title", "Transcript"),
            "readiness": session.get("index_status", "pending"),
            "embedded": bool((index or {}).get("embedding_status") == "ready"),
            "selected": False, "lexical_score": 0.0, "semantic_score": 0.0,
        }
        add_candidate(("session", session["id"]))
        scoped_sessions.append(scope)

    query_vector = None
    if configured and query.strip():
        if any(readiness[key].get("embedded") for key in readiness):
            trace["query_vector"]["requested"] = True
            query_vector, vector_error = query_embedding_trace(settings, query)
            trace["query_vector"]["ok"] = query_vector is not None
            trace["query_vector"]["dimensions"] = (query_vector or {}).get("dimensions", 0)
            trace["query_vector"]["error"] = vector_error
            if vector_error:
                trace["mode"] = "fallback"
                trace["fallback_reason"] = vector_error
            else:
                trace["mode"] = "hybrid"

    selected: set[tuple[str, str]] = set()
    if source_ids is not None or transcript_run_ids is not None:
        # An explicit capture scope is always honored in full.
        if source_ids is not None:
            selected.update(("source", source["id"]) for source in sources)
        if transcript_run_ids is not None:
            selected.update(("session", scope["session_id"]) for scope in scoped_sessions)
    elif candidates:
        if len(candidates) > 5:
            selected = notebook_indexer.rank_items(notebook["id"], candidates, query,
                                                   query_vector=query_vector)
        else:
            selected = set(candidates)
    for item in readiness.values():
        item["selected"] = (item["kind"], item["id"]) in selected
        trace["candidates"].append(item)

    def per_item(selected_count: int) -> int:
        return max(2, total_limit // max(1, selected_count or 1))

    query_words = set(tokens(query))
    groups: list[list[dict[str, Any]]] = []
    url_lines: list[str] = []

    # The viewed transcript participates only through an explicit scope, and a
    # captured non-active run is read from its immutable segments, not the index.
    active_excerpts: list[dict[str, Any]] = []
    for scope in scoped_sessions:
        pair = _session_for_scope(notebook, scope, active_session)
        if pair is None:
            continue
        session, run = pair
        run_id = scope.get("run_id", "") or session.get("active_transcription_id", "")
        key = ("session", session["id"])
        is_active = bool(active_session and not run and session["id"] == active_session.get("id"))
        if not run and not is_active and not scope.get("live") and key not in selected:
            continue
        index = None if run else notebook_indexer.load(notebook["id"], "session", session["id"])
        if run:
            base = {**session, "transcript": list(run.get("segments", []))}
            chunks = notebook_indexer._session_chunks(base)
            chunks = sorted(chunks, key=lambda chunk: len(query_words & set(tokens(chunk["text"]))),
                            reverse=True)[:per_item(len(selected) or 1)]
        elif key in selected and index:
            scored = notebook_indexer.search_scored(
                notebook["id"], "session", session["id"], query, per_item(len(selected)),
                query_vector)
            chunks = [item["chunk"] for item in scored]
        else:
            chunks = notebook_indexer._session_chunks(session)
            chunks = sorted(chunks, key=lambda chunk: len(query_words & set(tokens(chunk["text"]))),
                            reverse=True)[:per_item(len(selected) or 1)]
        for chunk in chunks:
            excerpt = _chunk_excerpt(chunk, session["id"],
                                     session.get("title", "Transcript"),
                                     run_id=run_id, session_id=session["id"])
            if scope.get("live"):
                excerpt["section"] = "Live recording"
                excerpt["live_scope"] = True
            elif is_active:
                excerpt["section"] = "Current session transcript"
            if chunk.get("is_summary"):
                excerpt["is_summary"] = True
            active_excerpts.append(excerpt)
    if active_excerpts:
        groups.append(active_excerpts)

    for source in sources:
        if ("source", source["id"]) not in selected:
            continue
        index = notebook_indexer.load(notebook["id"], "source", source["id"])
        chunks: list[dict[str, Any]] = []
        if index:
            scored = notebook_indexer.search_scored(notebook["id"], "source", source["id"],
                                                    query, per_item(len(selected)),
                                                    query_vector)
            chunks = [item["chunk"] for item in scored]
        if source["kind"] == "pdf":
            if section:
                chunks = [chunk for chunk in chunks if not chunk.get("section")
                          or chunk["section"] == section or chunk.get("is_summary")]
            if not chunks:
                chunks = book_index.search(source["path"], query, source["id"],
                                           source["title"], section, per_item(len(selected) or 1))
        elif source["kind"] == "text" and not chunks:
            chunks = (index or {}).get("chunks") or notebook_indexer._source_chunks(source)
            chunks = sorted(chunks, key=lambda chunk: len(query_words & set(tokens(chunk["text"]))),
                            reverse=True)[:per_item(len(selected) or 1)]
        elif source["kind"] == "image":
            description = (index or {}).get("summary", "")
            chunks = [{
                "id": f"IMG-{source['id'][:8]}", "pdf_page": None, "printed_page": "",
                "section": "Indexed image description" if description else "Image source",
                "quote": description[:1800] if description else "Image source; direct inspection required.",
                "text": ("AI-generated description of the image (not a verbatim transcription):\n" + description
                         if description else "Image source has no indexed description. Inspect the image before citing."),
                "image_path": source["path"],
                "image_description_available": bool(description),
            }]
        elif source["kind"] == "url":
            url_lines.append(f"- {source['title']}: {source['url']}")
        if chunks:
            groups.append([_chunk_excerpt(chunk, source["id"], source["title"]) for chunk in chunks])

    # Round-robin keeps later sources and prior sessions represented within the budget.
    excerpts = [group[position] for position in range(max(map(len, groups), default=0))
                for group in groups if position < len(group)][:total_limit]
    blocks = []
    for excerpt in excerpts:
        if excerpt.get("pdf_page"):
            location = f"PDF page {excerpt['pdf_page']}"
        else:
            location = excerpt.get("section") or "text excerpt"
        if excerpt.get("printed_page"):
            location += f", printed page {excerpt['printed_page']}"
        if excerpt.get("pdf_page") and excerpt.get("section"):
            location += f", section {excerpt['section']}"
        blocks.append(f"[{excerpt['id']}] {excerpt['source_title']} ({location})\n{excerpt['text']}")
    if url_lines:
        blocks.append("URL SOURCES (inspect with an enabled web/MCP tool before citing):\n" + "\n".join(url_lines))
    trace["excerpts"] = [{"id": item["id"], "source_id": item.get("source_id", ""),
                          "session_id": item.get("session_id", ""),
                          "transcription_run_id": item.get("transcription_run_id", ""),
                          "is_summary": bool(item.get("is_summary"))} for item in excerpts]
    if not excerpts:
        pending = any(item.get("readiness") in {"indexing", "pending", "queued"}
                      for item in trace["candidates"])
        if pending and trace["mode"] in {"lexical", "hybrid"}:
            trace["mode"] = "indexing"
    return "\n\n---\n\n".join(blocks), excerpts, trace


def context_for(notebook: dict[str, Any], active_session: dict[str, Any] | None, query: str,
                section: str = "", total_limit: int = 12,
                source_ids: list[str] | None = None,
                transcript_run_ids: list[str] | None = None,
                live_session_id: str = "") -> tuple[str, list[dict[str, Any]]]:
    """Backwards-compatible wrapper over retrieve_context."""
    context, excerpts, _ = retrieve_context(notebook, active_session, query, section,
                                            total_limit, source_ids, transcript_run_ids,
                                            live_session_id)
    return context, excerpts


def search_test(notebook: dict[str, Any], query: str,
                source_ids: list[str] | None = None,
                transcript_run_ids: list[str] | None = None) -> dict[str, Any]:
    """Run the exact production retrieval path for diagnostics."""
    context, excerpts, trace = retrieve_context(notebook, None, query, "",
                                                total_limit=12, source_ids=source_ids,
                                                transcript_run_ids=transcript_run_ids)
    return {
        "query": query,
        "mode": trace["mode"],
        "fallback_reason": trace["fallback_reason"],
        "query_vector": trace["query_vector"],
        "candidates": trace["candidates"],
        "excerpts": [{**item, "text": item.get("text", "")[:600]} for item in excerpts],
        "context_preview": context[:4000],
        "warnings": trace["warnings"],
    }
