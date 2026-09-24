"""One citation resolver and evidence payload for every feature."""

from __future__ import annotations

from typing import Any

from .store import notebook_store


def _transcript_evidence(notebook: dict[str, Any], citation: dict[str, Any]) -> dict[str, Any]:
    session_id = str(citation.get("session_id") or citation.get("source_id") or "")
    try:
        session = notebook_store.get_session(notebook["id"], session_id)
    except (KeyError, OSError):
        return _deleted(notebook, citation, "transcript")
    run_id = str(citation.get("transcription_run_id") or session.get("active_transcription_id", ""))
    run = next((item for item in session.get("transcription_runs", [])
                if item.get("id") == run_id), None)
    segments = (run or {}).get("segments") or session.get("transcript", [])
    start = citation.get("start_seconds")
    matched = []
    for segment in segments:
        if citation.get("segment_ids") and segment.get("id") in citation["segment_ids"]:
            matched.append(segment)
            continue
        if start is not None:
            try:
                if float(segment.get("start", 0)) <= float(start) < max(
                        float(segment.get("end", 0)), float(start) + 0.001):
                    matched.append(segment)
            except (TypeError, ValueError):
                continue
    if not matched and segments:
        matched = segments[:1]
    clock = matched[0].get("clock", "") if matched else ""
    return {
        **citation,
        "available": True,
        "deleted": False,
        "session_id": session_id,
        "transcription_run_id": run_id,
        "session_title": session.get("title", "Transcript"),
        "run_available": run is not None,
        "run_language": (run or {}).get("detected_language", ""),
        "segments": matched[:6],
        "timestamp": clock or (f"{int(float(start) // 60):02d}:{int(float(start) % 60):02d}"
                               if start is not None else ""),
        "open": {"type": "transcript", "session_id": session_id, "run_id": run_id,
                 "start_seconds": start if start is not None else None,
                 "segment_ids": [item.get("id", "") for item in matched[:6]]},
    }


def _deleted(notebook: dict[str, Any], citation: dict[str, Any], kind: str) -> dict[str, Any]:
    record = notebook_store.resolve_deleted(notebook["id"], kind, citation.get("source_id", "")
                                            or citation.get("session_id", ""))
    return {
        **citation,
        "available": False,
        "deleted": True,
        "deleted_at": (record or {}).get("deleted_at", ""),
        "deleted_title": (record or {}).get("extra", {}).get("title", "") or (record or {}).get("title", ""),
        "label": (citation.get("label") or "Source") + " (source deleted)",
        "open": {"type": "deleted"},
    }


def evidence_for(notebook: dict[str, Any], citation: dict[str, Any]) -> dict[str, Any]:
    """Resolve a stored citation into evidence-drawer data using canonical records."""
    if not isinstance(citation, dict) or not citation.get("id"):
        raise KeyError("Unknown citation")
    url = str(citation.get("url", "") or "")
    if url or str(citation.get("id", "")).startswith("http"):
        target = url or str(citation["id"])
        return {**citation, "kind": "url", "available": True, "deleted": False,
                "label": citation.get("label") or target,
                "open": {"type": "url", "url": target}}
    source_id = str(citation.get("source_id", "") or "")
    session_id = str(citation.get("session_id", "") or "")
    if session_id or citation.get("kind") == "transcript":
        return _transcript_evidence(notebook, citation)
    sources = notebook.get("sources", [])
    source = next((item for item in sources if item["id"] == source_id), None)
    if source is None:
        return _deleted(notebook, citation, "source")
    open_action: dict[str, Any] = {"type": "source", "source_id": source_id}
    if source.get("kind") == "pdf":
        page = citation.get("pdf_page")
        open_action = {"type": "pdf", "source_id": source_id,
                       "pdf_page": int(page) if page else None,
                       "printed_page": citation.get("printed_page", ""),
                       "section": citation.get("section", "")}
    elif source.get("kind") == "image":
        open_action = {"type": "image", "source_id": source_id}
    elif source.get("kind") == "url":
        open_action = {"type": "url", "url": source.get("url", "")}
    return {
        **citation,
        "available": True,
        "deleted": False,
        "source_title": source.get("title", "Source"),
        "source_kind": source.get("kind", ""),
        "display_type": source.get("display_type", ""),
        "open": open_action,
    }


def find_citation(notebook: dict[str, Any], citation_id: str,
                  extra_collections: list[list[dict[str, Any]]] | None = None) -> dict[str, Any]:
    collections = [notebook.get("citations", [])]
    collections.extend((notebook.get("notebook_summary") or {}).get("citations", []) if isinstance(
        (notebook.get("notebook_summary") or {}).get("citations"), list) else [])
    collections.extend(extra_collections or [])
    for collection in collections:
        for citation in collection or []:
            if isinstance(citation, dict) and citation.get("id") == citation_id:
                return citation
    return {"id": citation_id}
