"""OpenAI-compatible image-output settings, client, and generated assets.

Image output is configured separately from embeddings and from the OpenCode
text/vision models.  Generated images are notebook assets: labelled as
generated illustrations, never presented as source evidence.
"""

from __future__ import annotations

import base64
import ipaddress
import json
import re
import socket
from http.client import HTTPException
from pathlib import Path
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit, urlunsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

from .config import ROOT
from .schema import new_id
from .store import notebook_store, utc_now

TIMEOUT_SECONDS = 150
MAX_BYTES = 12 * 1024 * 1024
IMAGE_MIMES = {"image/png": ".png", "image/jpeg": ".jpg", "image/webp": ".webp"}


class ImageError(RuntimeError):
    """Safe to display: never includes provider bodies or credentials."""


class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def image_endpoint(settings: dict[str, Any]) -> str:
    raw = str(settings.get("image_base_url", "")).strip()
    if not raw:
        raise ImageError("Set the image base URL, for example https://api.openai.com/v1.")
    if re.match(r"^ttps?://", raw, re.IGNORECASE):
        raise ImageError("The image base URL begins with 'ttps://'. Correct it to 'https://'.")
    try:
        parts = urlsplit(raw)
        if (parts.scheme not in {"http", "https"} or not parts.hostname
                or parts.username is not None or parts.password is not None
                or parts.query or parts.fragment):
            raise ValueError
        path = parts.path.rstrip("/")
        if not path.casefold().endswith("/images/generations"):
            path += "/images/generations"
        return urlunsplit((parts.scheme.lower(), parts.netloc.lower(), path, "", ""))
    except ValueError:
        raise ImageError("Use an HTTP(S) image base URL without credentials, query, or fragment.") from None


def image_ready(settings: dict[str, Any]) -> bool:
    return bool(settings.get("image_enabled") and settings.get("image_model")
                and settings.get("image_base_url") and settings.get("image_api_key"))


def image_settings_error(settings: dict[str, Any]) -> str:
    if not settings.get("image_enabled"):
        return ""
    if not str(settings.get("image_model", "")).strip():
        return "Set the image model name."
    try:
        image_endpoint(settings)
    except ImageError as exc:
        return str(exc)
    return ""


def _safe_url(url: str) -> bool:
    """Block private, loopback, link-local, and reserved network targets."""
    try:
        parts = urlsplit(url)
    except ValueError:
        return False
    if parts.scheme not in {"http", "https"} or not parts.hostname:
        return False
    try:
        infos = socket.getaddrinfo(parts.hostname, parts.port or (443 if parts.scheme == "https" else 80))
    except socket.gaierror:
        return False
    for info in infos:
        address = info[4][0]
        try:
            ip = ipaddress.ip_address(address)
        except ValueError:
            return False
        if (ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_reserved
                or ip.is_multicast or ip.is_unspecified):
            return False
    return True


def _dimensions(data: bytes, mime: str) -> tuple[int, int]:
    try:
        if mime == "image/png" and data[:8] == b"\x89PNG\r\n\x1a\n":
            width = int.from_bytes(data[16:20], "big")
            height = int.from_bytes(data[20:24], "big")
            return width, height
        if mime == "image/jpeg" and data[:2] == b"\xff\xd8":
            index = 2
            while index + 9 < len(data):
                if data[index] != 0xFF:
                    index += 1
                    continue
                marker = data[index + 1]
                if marker in {0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7,
                              0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF}:
                    height = int.from_bytes(data[index + 5:index + 7], "big")
                    width = int.from_bytes(data[index + 7:index + 9], "big")
                    return width, height
                if marker in {0xD8, 0xD9} or 0xD0 <= marker <= 0xD7:
                    index += 2
                    continue
                length = int.from_bytes(data[index + 2:index + 4], "big")
                index += 2 + max(2, length)
            return 0, 0
        if mime == "image/webp" and data[:4] == b"RIFF" and data[8:12] == b"WEBP":
            chunk = data[12:16]
            if chunk == b"VP8X" and len(data) >= 30:
                width = int.from_bytes(data[24:27], "little") + 1
                height = int.from_bytes(data[27:30], "little") + 1
                return width, height
            return 0, 0
    except (IndexError, ValueError):
        return 0, 0
    return 0, 0


def _detect_mime(data: bytes) -> str:
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return "image/png"
    if data[:2] == b"\xff\xd8":
        return "image/jpeg"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    return ""


def request_image(settings: dict[str, Any], prompt: str, size: str = "") -> dict[str, Any]:
    """Generate one validated image; returns bytes plus provenance metadata."""
    if not image_ready(settings):
        raise ImageError("Enable image generation and configure a base URL, model, and API key.")
    endpoint = image_endpoint(settings)
    api_key = str(settings["image_api_key"]).strip()
    if any(ord(char) < 32 or ord(char) > 126 for char in api_key):
        raise ImageError("The image API key contains invalid characters.")
    payload = {"model": settings["image_model"], "prompt": prompt[:2000], "n": 1,
               "response_format": "b64_json"}
    if size:
        payload["size"] = size
    request = Request(endpoint, data=json.dumps(payload).encode("utf-8"), method="POST",
                      headers={"Authorization": f"Bearer {api_key}",
                               "Content-Type": "application/json"})
    try:
        with build_opener(_NoRedirect()).open(request, timeout=TIMEOUT_SECONDS) as response:
            raw = response.read(MAX_BYTES + 1)
            if len(raw) > MAX_BYTES:
                raise ImageError("The image provider returned an oversized response.")
        data = json.loads(raw)
    except HTTPError as exc:
        raise ImageError(f"The image provider returned HTTP {exc.code}.") from None
    except (URLError, OSError, TimeoutError, ValueError, HTTPException):
        raise ImageError("The image request failed. Check the endpoint, credentials, and connection.") from None
    rows = data.get("data") if isinstance(data, dict) else None
    if not isinstance(rows, list) or not rows or not isinstance(rows[0], dict):
        raise ImageError("The image provider returned an invalid response.")
    row = rows[0]
    encoded = row.get("b64_json")
    if encoded:
        try:
            content = base64.b64decode(str(encoded), validate=True)
        except (ValueError, TypeError):
            raise ImageError("The image provider returned invalid image data.") from None
    elif row.get("url"):
        url = str(row["url"])
        if not _safe_url(url):
            raise ImageError("The image provider returned a URL that is not a public HTTPS target.")
        download = Request(url, headers={"Accept": "image/*"})
        try:
            with build_opener(_NoRedirect()).open(download, timeout=TIMEOUT_SECONDS) as response:
                content = response.read(MAX_BYTES + 1)
        except (HTTPError, URLError, OSError, TimeoutError, HTTPException):
            raise ImageError("The generated image could not be downloaded.") from None
        if len(content) > MAX_BYTES:
            raise ImageError("The generated image exceeded the size limit.")
    else:
        raise ImageError("The image provider did not return image data.")
    if not content:
        raise ImageError("The image provider returned an empty image.")
    mime = _detect_mime(content)
    if mime not in IMAGE_MIMES:
        raise ImageError("The image provider returned an unsupported image format.")
    width, height = _dimensions(content, mime)
    if width <= 0 or height <= 0 or width > 8192 or height > 8192:
        raise ImageError("The generated image dimensions are invalid.")
    return {"bytes": content, "mime": mime, "width": width, "height": height,
            "model": settings["image_model"], "size": size or f"{width}x{height}",
            "revised_prompt": str(row.get("revised_prompt", "") or "")[:1000]}


def store_asset(notebook_id: str, image: dict[str, Any],
                label: str = "Generated infographic") -> dict[str, Any]:
    asset_id = new_id()
    suffix = IMAGE_MIMES[image["mime"]]
    relative = Path("assets") / f"{asset_id[:8]}-{asset_id}{suffix}"
    destination = notebook_store.notebook_dir(notebook_id) / relative
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_bytes(image["bytes"])
    return {"id": asset_id, "asset_path": str(relative).replace("\\", "/"),
            "mime": image["mime"], "width": image["width"], "height": image["height"],
            "bytes": len(image["bytes"]), "model": image["model"], "size": image["size"],
            "created_at": utc_now(), "label": label[:120] or "Generated visual"}


def generate_inline_image_asset(notebook_id: str, prompt: str, size: str = "",
                                label: str = "Generated visual") -> dict[str, Any]:
    """Generate a durable chat asset without creating a material or revision."""
    from .config import effective_settings

    settings = effective_settings(notebook_store.get_metadata(notebook_id))
    image = request_image(settings, prompt, size)
    asset = store_asset(notebook_id, image, label)
    return {**asset, "prompt": prompt,
            "revised_prompt": image.get("revised_prompt", "")}


def generate_image_asset(notebook_id: str, prompt: str, size: str = "",
                          parent_artifact_id: str = "",
                          title: str = "",
                          source_snapshot: dict[str, Any] | None = None,
                          label: str = "Generated visual") -> dict[str, Any]:
    """Manual or requested visual: a tracked generated-image artifact family."""
    from .artifacts import artifact_store
    from .config import effective_settings

    notebook = notebook_store.get_metadata(notebook_id)
    settings = effective_settings(notebook)
    image = request_image(settings, prompt, size)
    asset = store_asset(notebook_id, image, label)
    snapshot = source_snapshot or {
        "source_ids": [], "transcript_run_ids": [], "excerpts": [],
        "content_hashes": {}, "captured_at": utc_now(),
    }
    family = artifact_store.create_family(
        notebook_id, "image",
        {"prompt": prompt, "size": image["size"], "parent_artifact_id": parent_artifact_id},
        snapshot,
        title=title or str(prompt)[:60] or "Generated infographic")
    revision = artifact_store.create_revision(notebook_id, family, snapshot, family["options"])
    revision.update({
        "status": "ready",
        "content": {**asset, "prompt": prompt, "parent_artifact_id": parent_artifact_id,
                    "revised_prompt": image.get("revised_prompt", "")},
        "title": family["title"],
    })
    artifact_store.save_revision(notebook_id, revision)
    artifact_store.publish_revision(notebook_id, family["family_id"], revision["id"])
    return {**asset, "family_id": family["family_id"], "revision_id": revision["id"]}


def test_image_settings(settings: dict[str, Any]) -> dict[str, Any]:
    probe = {**settings, "image_enabled": True}
    image = request_image(probe, "A single flat red square on a white background.", "256x256")
    return {"ok": True, "model": image["model"], "mime": image["mime"],
            "width": image["width"], "height": image["height"],
            "message": "Image provider connection succeeded."}
