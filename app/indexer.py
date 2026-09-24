from __future__ import annotations

import hashlib
import json
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path
from threading import RLock, Thread
from typing import Any

from .ai import build_index_metadata
from .book import book_index, tokens
from .config import effective_settings
from .embeddings import (SUMMARY_ID, EmbeddingError, cache_matches, embed_index,
                         fingerprint, ready, similarity)
from .store import notebook_store


def now() -> str:
    return datetime.now(timezone.utc).isoformat()


def _compact_terms(text: str, limit: int = 40) -> list[str]:
    return [word for word, _ in Counter(tokens(text)).most_common(limit)]


def _sample(chunks: list[dict[str, Any]], budget: int = 45000) -> str:
    if not chunks:
        return ""
    allowance = max(600, budget // len(chunks))
    pieces = []
    for chunk in chunks:
        label = f"Page {chunk['pdf_page']}" if chunk.get("pdf_page") else chunk["id"]
        pieces.append(f"[{label}]\n{chunk.get('text', '')[:allowance]}")
    return "\n\n".join(pieces)[:budget]


class _StaleSessionIndex(RuntimeError):
    pass


class NotebookIndexer:
    def __init__(self) -> None:
        self._running: set[tuple[str, str, str]] = set()
        self._pending_sessions: dict[tuple[str, str, str], str] = {}
        self._lock = RLock()

    @staticmethod
    def _index_path(notebook_id: str, kind: str, item_id: str) -> Path:
        directory = notebook_store.notebook_dir(notebook_id) / "indexes"
        directory.mkdir(parents=True, exist_ok=True)
        return directory / f"{kind}-{item_id}.json"

    @staticmethod
    def _source_chunks(source: dict[str, Any]) -> list[dict[str, Any]]:
        if source["kind"] == "pdf":
            pages = book_index.load(source["path"])
            return [{
                "id": (f"SRC-{source['id'][:8]}-P{page['pdf_page']}"
                       + (f"-C{offset // 5000 + 1}" if offset else "")),
                "pdf_page": page["pdf_page"], "printed_page": page.get("printed_page", ""),
                "section": page.get("section", ""), "text": page["text"][offset:offset + 5000],
                "terms": _compact_terms(page["text"][offset:offset + 5000]),
            } for page in pages if page.get("text") for offset in range(0, len(page["text"]), 5000)]
        if source["kind"] == "text":
            text = Path(source["path"]).read_text(encoding="utf-8", errors="replace")
            return [{
                "id": f"SRC-{source['id'][:8]}-T{index}", "pdf_page": None,
                "printed_page": "", "section": "", "text": chunk,
                "terms": _compact_terms(chunk),
            } for index, chunk in enumerate(
                (text[offset:offset + 5000] for offset in range(0, len(text), 5000)), 1)]
        return []

    @staticmethod
    def _session_chunks(session: dict[str, Any]) -> list[dict[str, Any]]:
        segments = session.get("transcript", [])
        chunks = []
        for index in range(0, len(segments), 10):
            text = "\n".join(
                f"[{item.get('clock', '')}] {item.get('text', '')}" for item in segments[index:index + 10])
            if text.strip():
                chunks.append({
                    "id": f"LECT-{session['id'][:8]}-S{index // 10 + 1}",
                    "pdf_page": None, "printed_page": "", "section": "Previous session transcript",
                    "text": text, "terms": _compact_terms(text),
                })
        return chunks

    @staticmethod
    def _session_fingerprint(session: dict[str, Any]) -> str:
        content = json.dumps([session.get("active_transcription_id", ""), session.get("transcript", [])],
                             sort_keys=True, ensure_ascii=False, separators=(",", ":"))
        return hashlib.sha256(content.encode("utf-8")).hexdigest()

    def load(self, notebook_id: str, kind: str, item_id: str) -> dict[str, Any] | None:
        path = self._index_path(notebook_id, kind, item_id)
        if not path.exists():
            return None
        try:
            index = json.loads(path.read_text(encoding="utf-8"))
            if not isinstance(index, dict) or not isinstance(index.get("chunks"), list):
                return None
            if (kind == "source" and index.get("source_kind") == "pdf"
                    and index.get("version", 0) < 3 and not index["chunks"]):
                return None
            if kind == "session":
                session = notebook_store.get_session(notebook_id, item_id)
                if index.get("transcript_fingerprint") != self._session_fingerprint(session):
                    return None
            return index
        except (KeyError, OSError, json.JSONDecodeError):
            return None

    def start_source(self, notebook_id: str, source_id: str, model: str) -> None:
        key = (notebook_id, "source", source_id)
        with self._lock:
            if key in self._running:
                return
            self._running.add(key)
        self._set_source_status(notebook_id, source_id, "indexing", progress=5,
                                stage="Preparing source")
        Thread(target=self._index_source, args=(notebook_id, source_id, model), daemon=True).start()

    def start_session(self, notebook_id: str, session_id: str, model: str) -> None:
        key = (notebook_id, "session", session_id)
        with self._lock:
            if key in self._running:
                self._pending_sessions[key] = model
                return
            self._running.add(key)
        try:
            self._set_session_status(notebook_id, session_id, "indexing")
            Thread(target=self._index_session, args=(notebook_id, session_id, model), daemon=True).start()
        except Exception:
            with self._lock:
                self._running.discard(key)
                self._pending_sessions.pop(key, None)
            raise

    def _finish(self, key: tuple[str, str, str]) -> None:
        with self._lock:
            self._running.discard(key)
            model = self._pending_sessions.pop(key, None)
        if model is not None:
            try:
                index = self.load(key[0], key[1], key[2])
                if not index or index.get("model") != model:
                    self.start_session(key[0], key[2], model)
            except KeyError:
                pass  # A queued rebuild is unnecessary after session deletion.

    @staticmethod
    def _set_source_status(notebook_id: str, source_id: str, status: str,
                           error: str = "", progress: int | None = None,
                           stage: str = "") -> None:
        values: dict[str, Any] = {"index_status": status, "index_error": error}
        if progress is not None:
            values["index_progress"] = progress
        if stage:
            values["index_stage"] = stage
        notebook_store.patch_source(notebook_id, source_id, values)

    @staticmethod
    def _set_session_status(notebook_id: str, session_id: str, status: str,
                            error: str = "", transcript_fingerprint: str = "") -> bool:
        with notebook_store._lock:
            session = notebook_store.get_session(notebook_id, session_id)
            if (transcript_fingerprint
                    and transcript_fingerprint != NotebookIndexer._session_fingerprint(session)):
                return False
            session["index_status"] = status
            session["index_error"] = error
            notebook_store.save_session(session)
            return True

    def _index_source(self, notebook_id: str, source_id: str, model: str) -> None:
        key = (notebook_id, "source", source_id)
        try:
            notebook = notebook_store.get_metadata(notebook_id)
            source = next(item for item in notebook["sources"] if item["id"] == source_id)
            self._set_source_status(notebook_id, source_id, "indexing", progress=20,
                                    stage="Extracting content")
            chunks = self._source_chunks(source)
            image_paths = [source["path"]] if source["kind"] == "image" else []
            content = _sample(chunks)
            if source["kind"] == "url":
                content = f"Index this URL by inspecting it: {source['url']}"
            self._set_source_status(notebook_id, source_id, "indexing", progress=55,
                                    stage="Building AI index")
            if source["kind"] == "pdf" and not chunks:
                metadata = {"summary": "No readable text was found in this PDF after native extraction and OCR.",
                            "topics": [], "keywords": []}
            else:
                metadata = build_index_metadata(
                    source["title"], source["kind"], content, model, image_paths,
                    source.get("url", ""), notebook.get("enabled_mcps", []))
            index = {
                "version": 3, "kind": "source", "item_id": source_id,
                "title": source["title"], "source_kind": source["kind"], "model": model,
                "created_at": now(), "summary": metadata.get("summary", ""),
                "topics": metadata.get("topics", []), "keywords": metadata.get("keywords", []),
                "chunks": chunks,
            }
            settings = effective_settings(notebook_store.get_metadata(notebook_id))
            embed_index(index, settings, self.load(notebook_id, "source", source_id))
            self._save(notebook_id, "source", source_id, index)
            self._set_source_status(notebook_id, source_id, "ready", progress=100,
                                    stage="Indexed")
        except Exception as exc:  # noqa: BLE001
            try:
                self._set_source_status(notebook_id, source_id, "error", str(exc)[:500],
                                        progress=100, stage="Index failed")
            except KeyError:
                pass  # The source or notebook was deleted while indexing.
        finally:
            with self._lock:
                self._running.discard(key)

    def _index_session(self, notebook_id: str, session_id: str, model: str) -> None:
        key = (notebook_id, "session", session_id)
        transcript_fingerprint = ""
        try:
            session = notebook_store.get_session(notebook_id, session_id)
            transcript_fingerprint = self._session_fingerprint(session)
            chunks = self._session_chunks(session)
            metadata = build_index_metadata(
                session["title"], "transcript", _sample(chunks), model)
            index = {
                "version": 3, "kind": "session", "item_id": session_id,
                "transcript_fingerprint": transcript_fingerprint,
                "title": session["title"], "source_kind": "transcript", "model": model,
                "created_at": now(), "summary": metadata.get("summary", ""),
                "topics": metadata.get("topics", []), "keywords": metadata.get("keywords", []),
                "chunks": chunks,
            }
            current = notebook_store.get_session(notebook_id, session_id)
            if transcript_fingerprint != self._session_fingerprint(current):
                raise _StaleSessionIndex
            settings = effective_settings(notebook_store.get_metadata(notebook_id))
            embed_index(index, settings, self.load(notebook_id, "session", session_id))
            with notebook_store._lock:
                self._save(notebook_id, "session", session_id, index)
                self._set_session_status(notebook_id, session_id, "ready")
        except _StaleSessionIndex:
            with self._lock:
                self._pending_sessions.setdefault(key, model)
        except Exception as exc:  # noqa: BLE001
            try:
                if not self._set_session_status(notebook_id, session_id, "error", str(exc)[:500],
                                                transcript_fingerprint):
                    with self._lock:
                        self._pending_sessions.setdefault(key, model)
            except KeyError:
                pass  # The session or notebook was deleted while indexing.
        finally:
            self._finish(key)

    def search(self, notebook_id: str, kind: str, item_id: str,
               query: str, limit: int = 3,
               query_vector: dict[str, Any] | None = None) -> list[dict[str, Any]]:
        return [item["chunk"] for item in
                self.search_scored(notebook_id, kind, item_id, query, limit, query_vector)]

    def search_scored(self, notebook_id: str, kind: str, item_id: str,
                      query: str, limit: int = 3,
                      query_vector: dict[str, Any] | None = None) -> list[dict[str, Any]]:
        """Ranked chunks with their lexical and semantic component scores."""
        index = self.load(notebook_id, kind, item_id)
        if not index:
            return []
        query_terms = Counter(tokens(query))
        total = max(1, sum(query_terms.values()))
        scored = []
        lexical_match = False
        for chunk in index.get("chunks", []):
            terms = set(chunk.get("terms", []))
            overlap = sum(count for word, count in query_terms.items() if word in terms)
            lexical_match = lexical_match or overlap > 0
            lexical = overlap / total
            semantic = similarity(index, chunk["id"], query_vector)
            score = lexical + semantic
            if score:
                scored.append({"chunk": chunk, "lexical": lexical, "semantic": semantic,
                               "score": score})
        scored.sort(key=lambda item: item["score"], reverse=True)
        result = scored[:limit]
        if not lexical_match and index.get("summary") and limit > 0:
            prefix = "LECT" if kind == "session" else "SRC"
            summary_chunk = {"id": f"{prefix}-{item_id[:8]}-SUMMARY", "pdf_page": None,
                             "printed_page": "", "section": "AI-generated source summary",
                             "text": index["summary"], "terms": [], "is_summary": True}
            summary_score = similarity(index, SUMMARY_ID, query_vector)
            result.insert(0, {"chunk": summary_chunk, "lexical": 0.0,
                              "semantic": summary_score, "score": summary_score,
                              "is_summary": True})
        return result[:max(0, limit)]

    def rank_items(self, notebook_id: str, items: list[tuple[str, str]],
                   query: str, limit: int = 5,
                   query_vector: dict[str, Any] | None = None) -> set[tuple[str, str]]:
        query_terms = Counter(tokens(query))
        scored = []
        for kind, item_id in items:
            index = self.load(notebook_id, kind, item_id)
            if not index:
                scored.append((0, (kind, item_id)))
                continue
            haystack = index.get("title", "") + " " + " ".join(index.get("topics", []) + index.get("keywords", []))
            haystack += " " + index.get("summary", "")
            haystack += " " + " ".join(
                term for chunk in index.get("chunks", []) for term in chunk.get("terms", []))
            counts = Counter(tokens(haystack))
            score = sum(min(count, counts.get(word, 0)) for word, count in query_terms.items())
            score /= max(1, sum(query_terms.values()))
            score += max([similarity(index, SUMMARY_ID, query_vector)] + [
                similarity(index, chunk["id"], query_vector) for chunk in index.get("chunks", [])])
            scored.append((score, (kind, item_id)))
        scored.sort(key=lambda pair: pair[0], reverse=True)
        positives = [item for score, item in scored if score > 0]
        return set((positives or [item for _, item in scored])[:limit])

    def _save(self, notebook_id: str, kind: str, item_id: str, index: dict[str, Any]) -> None:
        with notebook_store._lock:
            notebook = notebook_store.get_metadata(notebook_id)
            items = notebook.get("sources" if kind == "source" else "sessions", [])
            if not any(item["id"] == item_id for item in items):
                raise KeyError(item_id)
            if kind == "session":
                session = notebook_store.get_session(notebook_id, item_id)
                if index.get("transcript_fingerprint") != self._session_fingerprint(session):
                    raise _StaleSessionIndex
            path = self._index_path(notebook_id, kind, item_id)
            temp = path.with_suffix(".tmp")
            temp.write_text(json.dumps(index, ensure_ascii=False), encoding="utf-8")
            temp.replace(path)

    def _refresh_embeddings(self, notebook_id: str, kind: str, item_id: str) -> None:
        try:
            index = self.load(notebook_id, kind, item_id)
            if index:
                settings = effective_settings(notebook_store.get_metadata(notebook_id))
                embed_index(index, settings)
                self._save(notebook_id, kind, item_id, index)
        except _StaleSessionIndex:
            with self._lock:
                self._pending_sessions.setdefault((notebook_id, kind, item_id), settings["index_model"])
        except (KeyError, OSError):
            pass  # Notebook/source was removed during background indexing.
        finally:
            self._finish((notebook_id, kind, item_id))

    def ensure_indexes(self, notebook: dict[str, Any], active_session: dict[str, Any] | None,
                       model: str, source_ids: set[str] | None = None,
                       session_ids: set[str] | None = None) -> None:
        """Kick off missing/stale indexes for the scoped source and transcript set.

        ``source_ids`` / ``session_ids`` of ``None`` mean "every enabled item".
        The viewed transcript participates whenever it is explicitly enabled as
        a source, including while it is open.
        """
        items = []
        for source in notebook.get("sources", []):
            if source_ids is None:
                if source.get("enabled", True):
                    items.append(("source", source["id"]))
            elif source["id"] in source_ids:
                items.append(("source", source["id"]))
        active_id = (active_session or {}).get("id", "")
        for summary in notebook.get("sessions", []):
            if session_ids is None:
                if summary.get("enabled_as_source", True) and summary.get("segment_count", 0):
                    items.append(("session", summary["id"]))
            elif summary["id"] in session_ids:
                items.append(("session", summary["id"]))
        settings = effective_settings(notebook)
        for kind, item_id in items:
            index = self.load(notebook["id"], kind, item_id)
            if not index:
                start = self.start_source if kind == "source" else self.start_session
                start(notebook["id"], item_id, model)
            elif ready(settings) and not cache_matches(index, settings):
                try:
                    if (index.get("embedding_status") == "error"
                            and index.get("embedding_attempt") == fingerprint(settings)):
                        continue  # Explicit reindex retries failures without charging on every question.
                except EmbeddingError:
                    continue
                key = (notebook["id"], kind, item_id)
                with self._lock:
                    if key in self._running:
                        continue
                    self._running.add(key)
                Thread(target=self._refresh_embeddings, args=key, daemon=True).start()

    def retry_embeddings(self, notebook_id: str) -> list[dict[str, Any]]:
        """Re-attempt embedding builds for failed or stale indexes (never suppressed)."""
        notebook = notebook_store.get_metadata(notebook_id)
        settings = effective_settings(notebook)
        targets: list[dict[str, Any]] = []
        if not ready(settings):
            return targets
        candidates = [("source", source["id"]) for source in notebook.get("sources", [])
                      if source.get("enabled", True)]
        candidates += [("session", summary["id"]) for summary in notebook.get("sessions", [])
                       if summary.get("segment_count", 0)]
        for kind, item_id in candidates:
            index = self.load(notebook_id, kind, item_id)
            if not index:
                continue
            try:
                current = cache_matches(index, settings)
            except EmbeddingError:
                current = False
            if current:
                continue
            key = (notebook_id, kind, item_id)
            with self._lock:
                if key in self._running:
                    continue
                self._running.add(key)
            Thread(target=self._refresh_embeddings, args=key, daemon=True).start()
            targets.append({"kind": kind, "id": item_id,
                            "status": index.get("embedding_status", "unconfigured"),
                            "error": index.get("embedding_error", "")})
        return targets


notebook_indexer = NotebookIndexer()
