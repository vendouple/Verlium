from __future__ import annotations

import io
import json
import math
import mimetypes
import re
import wave
from http.client import HTTPException
from threading import RLock
from threading import Event, Thread
from pathlib import Path
import os
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit, urlunsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener
from uuid import uuid4


TRANSCRIPTION_TIMEOUT = 180
MAX_AUDIO_BYTES = 25 * 1024 * 1024
REMOTE_CHUNK_SECONDS = 600
MAX_RESPONSE_BYTES = 16 * 1024 * 1024

TRANSCRIPTION_MODE_OPTIONS: dict[str, list[dict[str, Any]]] = {
    "assemblyai/universal-3.5-pro": [
        {"value": "standard", "label": "Standard transcription", "description": "No optional prompt or speaker labels.", "prompt": False, "diarization": False},
        {"value": "prompting", "label": "Prompting", "description": "Use the vocabulary prompt to guide recognition.", "prompt": True, "diarization": False},
        {"value": "diarization", "label": "Speaker diarization", "description": "Label each speaker in the transcript.", "prompt": False, "diarization": True},
        {"value": "prompting_diarization", "label": "Prompting and speaker diarization", "description": "Use the vocabulary prompt and label each speaker.", "prompt": True, "diarization": True},
    ],
    "assemblyai/universal-2": [
        {"value": "standard", "label": "Standard transcription", "description": "No optional prompt or speaker labels.", "prompt": False, "diarization": False},
        {"value": "diarization", "label": "Speaker diarization", "description": "Label each speaker in the transcript.", "prompt": False, "diarization": True},
    ],
}


class TranscriptionError(RuntimeError):
    """A provider-safe error that never contains credentials or response bodies."""


class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def transcription_endpoint(settings: dict[str, Any]) -> str:
    raw = str(settings.get("transcription_api_base_url", "")).strip()
    if not raw:
        raise TranscriptionError("Set the transcription API base URL.")
    if re.match(r"^ttps?://", raw, re.IGNORECASE):
        raise TranscriptionError("The transcription API URL must begin with 'https://' or 'http://'.")
    try:
        parts = urlsplit(raw)
        if (parts.scheme not in {"http", "https"} or not parts.hostname
                or parts.username is not None or parts.password is not None
                or parts.query or parts.fragment):
            raise ValueError
        path = parts.path.rstrip("/")
        if not path.casefold().endswith("/audio/transcriptions"):
            path += "/audio/transcriptions"
        return urlunsplit((parts.scheme.lower(), parts.netloc.lower(), path, "", ""))
    except ValueError:
        raise TranscriptionError(
            "Use an HTTP(S) transcription API URL without credentials, query, or fragment.") from None


def transcription_settings_error(settings: dict[str, Any]) -> str:
    if settings.get("transcription_engine", "local") == "local":
        return ""
    if settings.get("transcription_engine") != "api":
        return "Choose either local Whisper or API transcription."
    try:
        transcription_endpoint(settings)
    except TranscriptionError as exc:
        return str(exc)
    if not str(settings.get("transcription_api_model", "")).strip():
        return "Set a transcription API model."
    model = transcription_model_name(settings)
    options = _transcription_mode_options(model)
    if options:
        mode = str(settings.get("transcription_mode", "standard") or "standard").strip() or "standard"
        if not any(option["value"] == mode for option in options):
            return f"Choose a supported transcription option for {model}."
    return ""


def transcription_model_name(settings: dict[str, Any]) -> str:
    if settings.get("transcription_engine", "local") == "api":
        return str(settings.get("transcription_api_model", "")).strip()
    return str(settings.get("whisper_model", "")).strip()


def transcription_mode_catalog() -> dict[str, list[dict[str, str]]]:
    return {
        model: [{key: str(option[key]) for key in ("value", "label", "description")}
               for option in options]
        for model, options in TRANSCRIPTION_MODE_OPTIONS.items()
    }


def _transcription_mode_options(model: str) -> list[dict[str, Any]]:
    return TRANSCRIPTION_MODE_OPTIONS.get(str(model).strip(), [])


def transcription_mode_name(settings: dict[str, Any]) -> str:
    value = str(settings.get("transcription_mode", "standard") or "standard").strip() or "standard"
    options = _transcription_mode_options(transcription_model_name(settings))
    if not options:
        return value
    return value if any(option["value"] == value for option in options) else "standard"


def transcription_request_options(settings: dict[str, Any]) -> dict[str, Any]:
    options = _transcription_mode_options(transcription_model_name(settings))
    if not options:
        return {"response_format": "json", "prompt": True}
    selected = next(option for option in options if option["value"] == transcription_mode_name(settings))
    return {"response_format": "diarized_json" if selected["diarization"] else "json",
            "prompt": bool(selected["prompt"])}


def contextual_prompt(settings: dict[str, Any], notebook: dict[str, Any] | None = None,
                      session: dict[str, Any] | None = None, previous_text: str = "") -> str:
    parts = [str(settings.get("transcription_prompt", "")).strip()]
    if notebook and notebook.get("title"):
        parts.append(f"Notebook: {notebook['title']}")
    if session and session.get("title"):
        parts.append(f"Recording: {session['title']}")
    titles = [str(item.get("title", "")).strip() for item in (notebook or {}).get("sources", [])
              if item.get("enabled", True) and item.get("title")]
    if titles:
        parts.append("Reference titles and likely vocabulary: " + ", ".join(titles[:20]))
    if previous_text.strip():
        parts.append("Recent transcript: " + previous_text[-500:])
    return "\n".join(part for part in parts if part)[-2000:]


def prepare_transcription(manager, settings: dict[str, Any]) -> None:
    error = transcription_settings_error(settings)
    if error:
        raise TranscriptionError(error)
    if settings.get("transcription_engine", "local") == "local":
        manager.get(settings["whisper_model"])


def _multipart(fields: dict[str, str], audio: bytes, filename: str) -> tuple[bytes, str]:
    boundary = f"----verlium-{uuid4().hex}"
    chunks: list[bytes] = []
    for name, value in fields.items():
        chunks.extend([
            f"--{boundary}\r\n".encode(),
            f'Content-Disposition: form-data; name="{name}"\r\n\r\n'.encode(),
            str(value).encode("utf-8"), b"\r\n",
        ])
    safe_name = re.sub(r"[^A-Za-z0-9._-]", "_", Path(filename).name) or "audio.wav"
    chunks.extend([
        f"--{boundary}\r\n".encode(),
        f'Content-Disposition: form-data; name="file"; filename="{safe_name}"\r\n'.encode(),
        f"Content-Type: {mimetypes.guess_type(safe_name)[0] or 'application/octet-stream'}\r\n\r\n".encode(),
        audio, b"\r\n",
        f"--{boundary}--\r\n".encode(),
    ])
    return b"".join(chunks), boundary


def _duration(audio: bytes) -> float:
    try:
        with wave.open(io.BytesIO(audio), "rb") as source:
            return source.getnframes() / max(1, source.getframerate())
    except (EOFError, wave.Error):
        return 0.0


def _number(value: Any, fallback: float = 0.0) -> float:
    try:
        number = float(value)
        return number if math.isfinite(number) and number >= 0 else fallback
    except (TypeError, ValueError, OverflowError):
        return fallback


def _word_text(item: dict[str, Any]) -> str:
    return str(item.get("text") if item.get("text") is not None else item.get("word", ""))


def _normalize_response(data: Any, duration: float) -> tuple[list[dict[str, Any]], str, float]:
    if isinstance(data, str):
        text, rows, language, probability = data.strip(), [], "", 0.0
    elif isinstance(data, dict):
        if not isinstance(data.get("text", ""), str):
            raise TranscriptionError("The transcription provider returned an invalid transcript.")
        text = data.get("text", "").strip()
        rows = data.get("segments") if isinstance(data.get("segments"), list) else []
        language = str(data.get("language") or data.get("language_code") or "")
        probability = _number(data.get("language_probability") or data.get("language_confidence"))
        response_duration = _number(data.get("duration"))
        usage = data.get("usage")
        if not response_duration and isinstance(usage, dict):
            response_duration = _number(usage.get("seconds"))
        duration = response_duration or duration
        if not rows and isinstance(data.get("utterances"), list) and data["utterances"]:
            rows = data["utterances"]
        if not rows and isinstance(data.get("words"), list):
            words = [item for item in data["words"]
                      if isinstance(item, dict) and _word_text(item)]
            if words:
                if any(item.get("speaker") for item in words):
                    rows = []
                    for word in words:
                        speaker = str(word.get("speaker") or "").strip()
                        if rows and rows[-1]["speaker"] == speaker:
                            rows[-1]["text"] += _word_text(word)
                            rows[-1]["end"] = word.get("end", duration)
                        else:
                            rows.append({"start": word.get("start", 0),
                                         "end": word.get("end", duration),
                                         "speaker": speaker, "text": _word_text(word)})
                else:
                    rows = [{"start": words[0].get("start", 0), "end": words[-1].get("end", duration),
                             "text": text or "".join(_word_text(item) for item in words)}]
    else:
        raise TranscriptionError("The transcription provider returned an invalid response.")
    segments = []
    for row in rows:
        if not isinstance(row, dict) or not str(row.get("text", "")).strip():
            continue
        start = _number(row.get("start"))
        end = _number(row.get("end"), duration)
        segments.append({"start": start, "end": max(start, end),
                         "speaker": str(row.get("speaker") or "").strip(),
                         "text": str(row["text"]).strip()})
    if not segments and text:
        segments = [{"start": 0.0, "end": duration, "text": text}]
    if not segments and isinstance(data, dict) and not any(
            key in data for key in ("text", "segments", "words", "utterances")):
        raise TranscriptionError("The transcription provider returned no usable transcript.")
    return segments, language, probability


def _request_transcription(audio: bytes, filename: str, settings: dict[str, Any],
                           language: str, prompt: str = "") -> tuple[list[dict[str, Any]], str, float]:
    if len(audio) > MAX_AUDIO_BYTES:
        raise TranscriptionError("The transcription audio chunk exceeds the provider's 25 MB limit.")
    api_key = str(settings.get("transcription_api_key", "")).strip()
    if any(ord(char) < 32 or ord(char) > 126 for char in api_key):
        raise TranscriptionError("The transcription API key contains invalid characters.")
    model = transcription_model_name(settings)
    request_options = transcription_request_options(settings)
    fields = {"model": model, "response_format": request_options["response_format"]}
    if language not in {"", "auto"}:
        fields["language"] = language
    if request_options["prompt"] and prompt.strip():
        fields["prompt"] = prompt[-2000:]
    body, boundary = _multipart(fields, audio, filename)
    headers = {"Content-Type": f"multipart/form-data; boundary={boundary}"}
    if api_key:
        headers["Authorization"] = f"Bearer {api_key}"
    request = Request(transcription_endpoint(settings), data=body, method="POST", headers=headers)
    try:
        with build_opener(_NoRedirect()).open(request, timeout=TRANSCRIPTION_TIMEOUT) as response:
            raw = response.read(MAX_RESPONSE_BYTES + 1)
            if len(raw) > MAX_RESPONSE_BYTES:
                raise TranscriptionError("The transcription provider returned an oversized response.")
        data = json.loads(raw)
    except HTTPError as exc:
        raise TranscriptionError(f"The transcription provider returned HTTP {exc.code}.") from None
    except (URLError, OSError, TimeoutError, ValueError, HTTPException):
        raise TranscriptionError(
            "The transcription request failed. Check the endpoint, credentials, and connection.") from None
    return _normalize_response(data, _duration(audio))


def transcribe_pcm(manager, pcm: bytes, settings: dict[str, Any], prompt: str = ""):
    if settings.get("transcription_engine", "local") == "local":
        return manager.transcribe(pcm, settings["whisper_model"], settings.get("language", "auto"), prompt)
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as target:
        target.setnchannels(1)
        target.setsampwidth(2)
        target.setframerate(16000)
        target.writeframes(pcm)
    return _request_transcription(buffer.getvalue(), "live-chunk.wav", settings,
                                  settings.get("language", "auto"), prompt)


def _stored_segments(rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
    result = []
    for index, segment in enumerate(rows, 1):
        start = float(segment.get("start") or 0)
        result.append({"id": f"seg-{index}", "start": start,
                       "end": float(segment.get("end") or start),
                       "clock": f"{int(start // 60):02d}:{int(start % 60):02d}",
                       "speaker": str(segment.get("speaker") or "Speaker 1"),
                       "text": str(segment.get("text") or "").strip()})
    return [row for row in result if row["text"]]


def transcribe_saved_file(manager, path: str, settings: dict[str, Any], prompt: str = "",
                          progress=None):
    if settings.get("transcription_engine", "local") == "local":
        if progress:
            return manager.transcribe_file(path, settings["whisper_model"],
                                           settings.get("language", "auto"), progress=progress)
        return manager.transcribe_file(path, settings["whisper_model"], settings.get("language", "auto"))
    prepare_transcription(manager, settings)
    audio_path = Path(path)
    if audio_path.stat().st_size <= MAX_AUDIO_BYTES:
        rows, language, probability = _request_transcription(
            audio_path.read_bytes(), audio_path.name, settings, settings.get("language", "auto"), prompt)
        if progress:
            progress(1.0)
        return _stored_segments(rows), language, probability
    try:
        with wave.open(str(audio_path), "rb") as source:
            rate = source.getframerate()
            frames_per_chunk = max(1, min(rate * REMOTE_CHUNK_SECONDS,
                (MAX_AUDIO_BYTES - 1024 * 1024) // max(1, source.getnchannels() * source.getsampwidth())))
            rows: list[dict[str, Any]] = []
            languages: list[str] = []
            probabilities: list[float] = []
            offset = 0.0
            total_frames = source.getnframes()
            while True:
                pcm = source.readframes(frames_per_chunk)
                if not pcm:
                    break
                buffer = io.BytesIO()
                with wave.open(buffer, "wb") as chunk:
                    chunk.setparams((source.getnchannels(), source.getsampwidth(), rate,
                                     0, "NONE", "not compressed"))
                    chunk.writeframes(pcm)
                chunk_rows, language, probability = _request_transcription(
                    buffer.getvalue(), "recording.wav", settings,
                    settings.get("language", "auto"), prompt)
                rows.extend({**row, "start": float(row.get("start") or 0) + offset,
                             "end": float(row.get("end") or 0) + offset} for row in chunk_rows)
                if language:
                    languages.append(language)
                if probability:
                    probabilities.append(probability)
                offset += len(pcm) / max(1, rate * source.getnchannels() * source.getsampwidth())
                if progress:
                    progress(min(1.0, source.tell() / max(1, total_frames)))
    except (EOFError, wave.Error) as exc:
        raise TranscriptionError(
            "Saved audio over 25 MB must be a readable WAV file for API transcription.") from exc
    return (_stored_segments(rows), languages[0] if languages else "",
            sum(probabilities) / len(probabilities) if probabilities else 0.0)


WHISPER_MODELS: list[dict[str, Any]] = [
    {
        "id": "tiny.en",
        "name": "Tiny English",
        "speed": "Fastest",
        "accuracy": "Basic",
        "best_for": "Older CPUs and rough searchable notes",
        "upside": "Starts quickly and easily stays ahead of live audio.",
        "downside": "Most likely to miss accents, technical terms, and specialized expressions.",
    },
    {
        "id": "base.en",
        "name": "Base English",
        "speed": "Very fast",
        "accuracy": "Fair",
        "best_for": "Low-latency drafts",
        "upside": "A useful speed upgrade over Tiny with modest memory use.",
        "downside": "Still unreliable for dense technical language and distant microphones.",
    },
    {
        "id": "small.en",
        "name": "Small English",
        "speed": "Fast",
        "accuracy": "Good",
        "best_for": "CPU live mode when Distil falls behind",
        "upside": "Usually real-time on modern laptop CPUs with solid general English.",
        "downside": "Less robust to strong accents and specialized vocabulary than larger models.",
    },
    {
        "id": "distil-large-v3",
        "name": "Distil Large v3",
        "speed": "Balanced",
        "accuracy": "Very good",
        "best_for": "Recommended live transcription mode",
        "upside": "Near-large-model quality at substantially better live throughput.",
        "downside": "English focused, uses more memory, and may lag on battery-saving CPU modes.",
        "recommended": True,
    },
    {
        "id": "medium.en",
        "name": "Medium English",
        "speed": "Slow",
        "accuracy": "Very good",
        "best_for": "Offline or post-session retranscription",
        "upside": "Strong detail retention and fewer technical-word substitutions.",
        "downside": "May not keep up live on CPU and gives little benefit over Distil for its cost.",
    },
    {
        "id": "small",
        "name": "Small Multilingual",
        "speed": "Fast",
        "accuracy": "Good",
        "best_for": "Multilingual live transcription",
        "upside": "Supports automatic language detection with moderate CPU use.",
        "downside": "Less accurate than Large v3 for accents and technical speech.",
    },
    {
        "id": "medium",
        "name": "Medium Multilingual",
        "speed": "Slow",
        "accuracy": "Very good",
        "best_for": "Higher-quality multilingual retranscription",
        "upside": "Strong multilingual accuracy without the full Large v3 footprint.",
        "downside": "May not keep up with live audio on CPU.",
    },
    {
        "id": "large-v3",
        "name": "Large v3",
        "speed": "Slowest",
        "accuracy": "Best",
        "best_for": "Strong accents, multilingual speech, and final archival passes",
        "upside": "Best available Whisper accuracy and strongest accent resilience.",
        "downside": "Large download, high memory use, and likely behind real time without acceleration.",
    },
]


class WhisperManager:
    def __init__(self) -> None:
        self._models: dict[str, Any] = {}
        self._lock = RLock()

    def get(self, model_name: str):
        with self._lock:
            if model_name not in self._models:
                try:
                    from faster_whisper import WhisperModel
                except ImportError as exc:
                    raise RuntimeError("Install faster-whisper: pip install faster-whisper") from exc
                try:
                    model_path = whisper_downloads.local_path(model_name)
                    if model_path is None:
                        raise FileNotFoundError("Required Whisper runtime files are missing")
                    model = WhisperModel(
                        str(model_path), device="cpu", compute_type="int8", local_files_only=True)
                    # Older downloads omitted this optional metadata. Large v3 requires
                    # 128 mel bands, not faster-whisper's default 80; read the native model.
                    if not (model_path / "preprocessor_config.json").is_file():
                        from faster_whisper.feature_extractor import FeatureExtractor
                        model.feat_kwargs["feature_size"] = model.model.n_mels
                        model.feature_extractor = FeatureExtractor(**model.feat_kwargs)
                    self._models[model_name] = model
                except Exception as exc:
                    raise RuntimeError(
                        f"Cannot load {model_name}. Download or repair this Whisper model: {exc}") from exc
            return self._models[model_name]

    def transcribe(self, pcm: bytes, model_name: str, language: str,
                   initial_prompt: str = "") -> tuple[list[dict[str, Any]], str, float]:
        try:
            import numpy as np
        except ImportError as exc:
            raise RuntimeError("Install NumPy: pip install numpy") from exc
        if not pcm:
            return [], "", 0.0
        audio = np.frombuffer(pcm, dtype="<i2").astype("float32") / 32768.0
        model = self.get(model_name)
        segments, info = model.transcribe(
            audio,
            language=None if language in ("", "auto") else language,
            vad_filter=True,
            beam_size=1,
            condition_on_previous_text=False,
            initial_prompt=initial_prompt[-300:] or None,
        )
        result = [{"start": float(segment.start), "end": float(segment.end),
                   "text": segment.text.strip()}
                  for segment in segments if segment.text.strip()]
        return result, str(getattr(info, "language", "") or ""), float(
            getattr(info, "language_probability", 0.0) or 0.0)

    def transcribe_file(self, path: str, model_name: str,
                        language: str, progress=None) -> tuple[list[dict[str, Any]], str, float]:
        model = self.get(model_name)
        segments, info = model.transcribe(
            path, language=None if language in ("", "auto") else language, vad_filter=True, beam_size=5,
            condition_on_previous_text=True)
        result = []
        for index, segment in enumerate(segments, 1):
            text = segment.text.strip()
            if not text:
                continue
            start = float(segment.start)
            result.append({
                "id": f"seg-{index}", "start": start, "end": float(segment.end),
                "clock": f"{int(start // 60):02d}:{int(start % 60):02d}",
                "speaker": "Speaker 1", "text": text,
            })
            if progress:
                progress(min(1.0, float(segment.end) / max(1.0, float(getattr(info, "duration", 0) or 0))))
        if progress:
            progress(1.0)
        return result, str(getattr(info, "language", "") or ""), float(
            getattr(info, "language_probability", 0.0) or 0.0)


whisper_manager = WhisperManager()


class WhisperDownloads:
    def __init__(self) -> None:
        self.jobs: dict[str, dict[str, Any]] = {}
        self.lock = RLock()

    @staticmethod
    def _repo(model_name: str) -> str:
        from faster_whisper.utils import _MODELS
        if model_name not in _MODELS:
            raise KeyError(model_name)
        return _MODELS[model_name]

    @staticmethod
    def _repo_dir(repo: str) -> Path:
        from huggingface_hub.constants import HF_HUB_CACHE
        root = Path(os.environ.get("HF_HUB_CACHE", HF_HUB_CACHE))
        return root / ("models--" + repo.replace("/", "--"))

    def local_path(self, model_name: str) -> Path | None:
        from huggingface_hub import snapshot_download
        repo = self._repo(model_name)
        required = ("config.json", "model.bin", "tokenizer.json")
        candidates = []
        try:
            candidates.append(Path(snapshot_download(
                repo, local_files_only=True, allow_patterns=[*required, "vocabulary.*"])))
        except Exception:
            pass
        snapshots = self._repo_dir(repo) / "snapshots"
        if snapshots.exists():
            candidates.extend(sorted((path for path in snapshots.iterdir() if path.is_dir()),
                                     key=lambda path: path.stat().st_mtime, reverse=True))
        for directory in candidates:
            if (all((directory / name).is_file() and (directory / name).stat().st_size
                    for name in required)
                    and any(path.is_file() and path.stat().st_size
                            for path in directory.glob("vocabulary.*"))):
                return directory
        return None

    def is_downloaded(self, model_name: str) -> bool:
        return self.local_path(model_name) is not None

    @staticmethod
    def _size(path: Path) -> int:
        if not path.exists():
            return 0
        return sum(file.stat().st_size for file in path.rglob("*") if file.is_file())

    def status(self, model_name: str) -> dict[str, Any]:
        with self.lock:
            job = dict(self.jobs.get(model_name, {}))
        if not job:
            downloaded = self.is_downloaded(model_name)
            return {"status": "ready" if downloaded else "missing", "progress": 100 if downloaded else 0,
                    "downloaded_bytes": 0, "total_bytes": 0, "error": ""}
        return job

    def start(self, model_name: str) -> dict[str, Any]:
        self._repo(model_name)
        with self.lock:
            current = self.jobs.get(model_name)
            if current and current["status"] == "downloading":
                return dict(current)
            self.jobs[model_name] = {"status": "downloading", "progress": 1,
                                     "downloaded_bytes": 0, "total_bytes": 0, "error": ""}
        Thread(target=self._download, args=(model_name,), daemon=True).start()
        return self.status(model_name)

    def _download(self, model_name: str) -> None:
        from huggingface_hub import snapshot_download
        repo = self._repo(model_name)
        directory = self._repo_dir(repo)
        complete = Event()

        def monitor(total: int) -> None:
            while not complete.wait(.5):
                downloaded = self._size(directory / "blobs")
                progress = min(95, int(downloaded * 100 / total)) if total else 5
                with self.lock:
                    self.jobs[model_name].update(
                        progress=progress, downloaded_bytes=downloaded, total_bytes=total)

        try:
            dry_run = snapshot_download(repo, dry_run=True)
            total = sum(item.file_size for item in dry_run)
            Thread(target=monitor, args=(total,), daemon=True).start()
            snapshot_download(repo)
            complete.set()
            with self.lock:
                self.jobs[model_name].update(status="ready", progress=100,
                                             downloaded_bytes=total, total_bytes=total)
        except Exception as exc:  # noqa: BLE001
            complete.set()
            with self.lock:
                self.jobs[model_name].update(status="error", error=str(exc))


whisper_downloads = WhisperDownloads()
