from __future__ import annotations

import hashlib
import json
import math
import re
from http.client import HTTPException
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit, urlunsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


MAX_TEXT_BYTES = 6000
MAX_BATCH_ITEMS = 16
MAX_BATCH_BYTES = 64000
TIMEOUT_SECONDS = 20
SUMMARY_ID = "__summary__"


class EmbeddingError(RuntimeError):
    """Safe to display: never includes provider response bodies or credentials."""


class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def normalize_endpoint(url: str) -> str:
    """Resolve a base or full embeddings URL to exactly one request endpoint.

    ``https://host/v1`` and ``https://host/v1/embeddings`` both resolve to
    ``https://host/v1/embeddings``; ``/embeddings/embeddings`` is never built.
    """
    raw = str(url or "").strip()
    if not raw:
        raise EmbeddingError("Set the embedding base URL, for example https://api.openai.com/v1.")
    if re.match(r"^ttps?://", raw, re.IGNORECASE):
        # The shipped notebook saved a truncated scheme; name it instead of guessing.
        raise EmbeddingError(
            "The embedding base URL begins with 'ttps://'. Correct it to 'https://' in Semantic search settings.")
    try:
        parts = urlsplit(raw)
        if (parts.scheme not in {"http", "https"} or not parts.hostname
                or parts.username is not None or parts.password is not None
                or parts.query or parts.fragment or parts.port == 0):
            raise ValueError
        path = parts.path.rstrip("/")
        if not path.casefold().endswith("/embeddings"):
            path += "/embeddings"
        return urlunsplit((parts.scheme.lower(), parts.netloc.lower(), path, "", ""))
    except ValueError:
        raise EmbeddingError(
            "Use an HTTP(S) embedding base URL without credentials, query, or fragment.") from None


def endpoint_url(settings: dict[str, Any]) -> str:
    return normalize_endpoint(str(settings.get("embedding_base_url", "")))


def settings_error(settings: dict[str, Any]) -> str:
    """Field-level validation error for the settings form ('' when valid)."""
    if not settings.get("embedding_enabled"):
        return ""
    try:
        normalize_endpoint(str(settings.get("embedding_base_url", "")))
    except EmbeddingError as exc:
        return str(exc)
    if not str(settings.get("embedding_model", "")).strip():
        return "Set the embedding model, for example text-embedding-3-small."
    return ""


def _endpoint(settings: dict[str, Any]) -> str:
    return normalize_endpoint(str(settings.get("embedding_base_url", "")))


def fingerprint(settings: dict[str, Any]) -> str:
    identity = _endpoint(settings) + "\n" + str(settings.get("embedding_model", "")).strip()
    return hashlib.sha256(identity.encode("utf-8")).hexdigest()


def ready(settings: dict[str, Any]) -> bool:
    return bool(settings.get("embedding_enabled") and settings.get("embedding_api_key")
                and settings.get("embedding_model") and settings.get("embedding_base_url"))


def bounded_text(text: str) -> str:
    return text.encode("utf-8")[:MAX_TEXT_BYTES].decode("utf-8", errors="ignore")


def normalize_vector(value: Any) -> list[float]:
    if (not isinstance(value, list) or not value or len(value) > 8192
            or any(type(item) not in (int, float) for item in value)):
        raise EmbeddingError("Embedding service returned an invalid vector.")
    try:
        vector = [float(item) for item in value]
        norm = math.hypot(*vector)
        if not math.isfinite(norm) or norm == 0 or not all(math.isfinite(item) for item in vector):
            raise ValueError
        return [item / norm for item in vector]
    except (ValueError, OverflowError):
        raise EmbeddingError("Embedding service returned an invalid vector.") from None


def embed_texts(settings: dict[str, Any], texts: list[str]) -> list[list[float]]:
    if not ready(settings):
        raise EmbeddingError("Enable embeddings and configure a base URL, model, and API key first.")
    endpoint = _endpoint(settings)
    api_key = str(settings["embedding_api_key"]).strip()
    if any(ord(char) < 32 or ord(char) > 126 for char in api_key):
        raise EmbeddingError("The embedding API key contains invalid characters.")
    inputs = [bounded_text(text) for text in texts]
    vectors: list[list[float]] = []
    dimension = 0
    offset = 0
    while offset < len(inputs):
        batch: list[str] = []
        size = 0
        for text in inputs[offset:offset + MAX_BATCH_ITEMS]:
            length = len(text.encode("utf-8"))
            if batch and size + length > MAX_BATCH_BYTES:
                break
            batch.append(text)
            size += length
        payload = json.dumps({"model": settings["embedding_model"], "input": batch,
                              "encoding_format": "float"}).encode("utf-8")
        request = Request(endpoint, data=payload, method="POST", headers={
            "Authorization": f"Bearer {api_key}", "Content-Type": "application/json"})
        try:
            with build_opener(_NoRedirect()).open(request, timeout=TIMEOUT_SECONDS) as response:
                raw = response.read(16 * 1024 * 1024 + 1)
                if len(raw) > 16 * 1024 * 1024:
                    raise EmbeddingError("Embedding service returned an oversized response.")
                data = json.loads(raw)
        except HTTPError as exc:
            raise EmbeddingError(f"Embedding service returned HTTP {exc.code}.") from None
        except (URLError, OSError, TimeoutError, ValueError, HTTPException):
            raise EmbeddingError("Embedding request failed. Check the endpoint, credentials, and connection.") from None
        if not isinstance(data, dict) or not isinstance(data.get("data"), list):
            raise EmbeddingError("Embedding service returned an invalid response.")
        rows = data["data"]
        ordered: dict[int, list[float]] = {}
        for row in rows:
            if (not isinstance(row, dict) or type(row.get("index")) is not int
                    or row["index"] not in range(len(batch)) or row["index"] in ordered):
                raise EmbeddingError("Embedding service returned invalid input indexes.")
            vector = normalize_vector(row.get("embedding"))
            dimension = dimension or len(vector)
            if len(vector) != dimension:
                raise EmbeddingError("Embedding service returned inconsistent vector dimensions.")
            ordered[row["index"]] = vector
        if len(ordered) != len(batch):
            raise EmbeddingError("Embedding service did not return every requested vector.")
        vectors.extend(ordered[index] for index in range(len(batch)))
        offset += len(batch)
    return vectors


def test_embeddings(settings: dict[str, Any]) -> dict[str, Any]:
    """Explicit connection test sends only this fixed sentence, never notebook text."""
    vectors = embed_texts({**settings, "embedding_enabled": True}, ["Embedding connection test."])
    return {"ok": True, "model": settings["embedding_model"], "dimensions": len(vectors[0]),
            "message": "Embedding connection succeeded."}


def index_texts(index: dict[str, Any]) -> dict[str, str]:
    summary = "\n".join(str(index.get(key, "")) for key in ("title", "summary"))
    summary += "\n" + " ".join(index.get("topics", []) + index.get("keywords", []))
    return {SUMMARY_ID: bounded_text(summary),
            **{chunk["id"]: bounded_text(chunk.get("text", "")) for chunk in index.get("chunks", [])
               if chunk.get("text", "").strip()}}


def cache_matches(index: dict[str, Any], settings: dict[str, Any]) -> bool:
    try:
        cache = index.get("embedding", {})
        if cache.get("fingerprint") != fingerprint(settings):
            return False
        for key, text in index_texts(index).items():
            entry = cache.get("vectors", {}).get(key, {})
            if (entry.get("hash") != hashlib.sha256(text.encode("utf-8")).hexdigest()
                    or len(normalize_vector(entry.get("vector"))) != cache.get("dimension")):
                return False
        return True
    except (EmbeddingError, AttributeError, TypeError):
        return False


def embed_index(index: dict[str, Any], settings: dict[str, Any],
                previous: dict[str, Any] | None = None) -> None:
    index["embedding_status"] = "disabled" if not settings.get("embedding_enabled") else "unconfigured"
    if not ready(settings):
        return
    try:
        identity = fingerprint(settings)
        index["embedding_attempt"] = identity
        old = (previous or index).get("embedding", {})
        old_vectors = old.get("vectors", {}) if old.get("fingerprint") == identity else {}
        entries: dict[str, Any] = {}
        pending: dict[str, str] = {}
        dimension = 0
        for key, text in index_texts(index).items():
            digest = hashlib.sha256(text.encode("utf-8")).hexdigest()
            cached = old_vectors.get(key, {})
            entries[key] = {"hash": digest}
            if cached.get("hash") == digest:
                try:
                    vector = normalize_vector(cached.get("vector"))
                    if dimension and dimension != len(vector):
                        raise EmbeddingError("Cached embedding dimensions differ.")
                    dimension = len(vector)
                    entries[key]["vector"] = vector
                    continue
                except EmbeddingError:
                    pass
            pending[key] = text
        if pending:
            vectors = embed_texts(settings, list(pending.values()))
            for key, vector in zip(pending, vectors):
                if dimension and dimension != len(vector):
                    raise EmbeddingError("Embedding dimensions changed; rebuild the source index.")
                dimension = len(vector)
                entries[key]["vector"] = vector
        index["embedding"] = {"fingerprint": identity, "dimension": dimension, "vectors": entries}
        index["embedding_status"] = "ready"
        index.pop("embedding_error", None)
    except EmbeddingError as exc:
        index.pop("embedding", None)
        index["embedding_status"] = "error"
        index["embedding_error"] = str(exc)


def query_embedding(settings: dict[str, Any], query: str) -> dict[str, Any] | None:
    if not ready(settings) or not query.strip():
        return None
    try:
        return {"fingerprint": fingerprint(settings), "vector": embed_texts(settings, [query])[0]}
    except EmbeddingError:
        return None


def query_embedding_trace(settings: dict[str, Any], query: str) -> tuple[dict[str, Any] | None, str]:
    """Return the query vector and, when it failed, a visible fallback reason."""
    if not settings.get("embedding_enabled"):
        return None, ""
    if not ready(settings):
        return None, "Embeddings are enabled but the endpoint, model, or API key is incomplete."
    if not query.strip():
        return None, "The query was empty, so no embedding request was sent."
    try:
        vector = embed_texts(settings, [query])[0]
        return {"fingerprint": fingerprint(settings), "vector": vector,
                "dimensions": len(vector)}, ""
    except EmbeddingError as exc:
        return None, str(exc)


def similarity(index: dict[str, Any], key: str, query: dict[str, Any] | None) -> float:
    if not query:
        return 0.0
    cache = index.get("embedding", {})
    if cache.get("fingerprint") != query["fingerprint"]:
        return 0.0
    try:
        vector = normalize_vector(cache.get("vectors", {}).get(key, {}).get("vector"))
        other = query["vector"]
        if len(vector) != len(other):
            return 0.0
        return max(0.0, min(1.0, math.fsum(left * right for left, right in zip(vector, other))))
    except (EmbeddingError, AttributeError, TypeError):
        return 0.0
