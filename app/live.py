from __future__ import annotations

import asyncio
import json
import wave
from pathlib import Path
from typing import Any
from uuid import uuid4

from fastapi import WebSocket, WebSocketDisconnect

from .store import utc_now
from .transcriber import (contextual_prompt, prepare_transcription, transcribe_pcm,
                          transcription_model_name)


SAMPLE_RATE = 16000
CHUNK_SECONDS = 20
TRANSCRIPTION_TIMEOUT = 180
SEND_TIMEOUT = 10
_DRAIN_TASKS: set[asyncio.Task] = set()


async def run_live_socket(websocket: WebSocket, notebook_id: str, session_id: str, *,
                          store, manager, settings_for,
                          live_sessions: set[tuple[str, str]]) -> None:
    """Keep capture and inference independent; queue disk ranges, not audio."""
    await websocket.accept()
    key = (notebook_id, session_id)

    async def reject(message: str) -> None:
        try:
            await websocket.send_json({"type": "error", "fatal": True, "message": message})
            await websocket.close(code=1008)
        except (RuntimeError, WebSocketDisconnect, OSError):
            pass

    try:
        notebook = store.get_metadata(notebook_id)
        session = store.get_session(notebook_id, session_id)
    except KeyError:
        await reject("Notebook or transcript not found")
        return
    if key in live_sessions:
        await reject("This recording is already active or finishing")
        return
    if (session.get("status") not in {"draft", "recording", "paused"}
            or session.get("audio_file") or session.get("transcript")
            or session.get("raw_transcript") or session.get("duration_seconds", 0)):
        await reject("This session already contains a recording. Finish or discard it before recording again.")
        return

    live_sessions.add(key)
    audio_file = None
    wav = None
    preflight = None
    preflight_receive = None
    try:
        settings = settings_for(notebook)
        requested_language = settings.get("language", "auto")
        # Do not tell the microphone to start until the selected engine is ready.
        preflight = asyncio.create_task(asyncio.wait_for(
            asyncio.to_thread(prepare_transcription, manager, settings), timeout=TRANSCRIPTION_TIMEOUT))
        preflight_receive = asyncio.create_task(websocket.receive())
        await asyncio.wait({preflight, preflight_receive}, return_when=asyncio.FIRST_COMPLETED)
        if preflight_receive.done():
            message = preflight_receive.result()
            if message["type"] != "websocket.disconnect":
                await reject("Recording canceled before the model was ready. Wait for Ready before sending audio.")
            live_sessions.discard(key)
            return
        await preflight
        run_id = str(uuid4())
        relative = Path("audio") / f"{session_id}-{run_id}.wav"
        audio_path = store.notebook_dir(notebook_id) / relative
        audio_path.parent.mkdir(parents=True, exist_ok=True)
        audio_file = audio_path.open("xb")
        wav = wave.open(audio_file, "wb")
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(SAMPLE_RATE)
        wav.writeframes(b"")
        audio_file.flush()
        data_offset = audio_file.tell()
        with store._lock:
            session = store.get_session(notebook_id, session_id)
            session.update(status="recording", audio_file=str(relative), transcription_errors=[])
            store.save_session(session)
    except (Exception, asyncio.CancelledError) as exc:
        if wav is not None:
            try:
                wav.close()
            except OSError:
                pass
        if audio_file is not None:
            audio_file.close()
        live_sessions.discard(key)
        if not isinstance(exc, asyncio.CancelledError):
            await reject(f"Cannot start recording: {exc}")
        return
    finally:
        for task in (preflight, preflight_receive):
            if task is not None:
                task.cancel()
        try:
            await asyncio.gather(*(task for task in (preflight, preflight_receive) if task is not None),
                                 return_exceptions=True)
        except asyncio.CancelledError:
            pass

    received = 0
    scheduled = 0
    processed = 0
    failed = 0
    paused = False
    connected = True
    last_text = ""
    detected_language = requested_language
    needed = SAMPLE_RATE * 2 * CHUNK_SECONDS
    chunks: asyncio.Queue[tuple[int, int] | None] = asyncio.Queue()
    outgoing: asyncio.Queue[dict[str, Any] | None] = asyncio.Queue()

    def progress() -> dict[str, Any]:
        return {"received_seconds": received / (SAMPLE_RATE * 2),
                "processed_seconds": processed / (SAMPLE_RATE * 2),
                "queued_seconds": max(0, received - processed) / (SAMPLE_RATE * 2),
                "pending_chunks": max(0, (scheduled - processed + needed - 1) // needed),
                "failed_chunks": failed}

    def emit(kind: str, **values) -> None:
        if connected:
            outgoing.put_nowait({"type": kind, **values})

    def patch_session(**values) -> dict[str, Any]:
        with store._lock:
            current = store.get_session(notebook_id, session_id)
            current.update(values)
            store.save_session(current)
            return current

    async def send_events() -> None:
        nonlocal connected
        try:
            while True:
                message = await outgoing.get()
                if message is None:
                    return
                await asyncio.wait_for(websocket.send_json(message), timeout=SEND_TIMEOUT)
        except (RuntimeError, WebSocketDisconnect, OSError, asyncio.TimeoutError):
            connected = False

    def read_chunk(start: int, length: int) -> bytes:
        # The header may grow while recording, but flushed PCM byte ranges are immutable.
        with audio_path.open("rb") as source:
            source.seek(data_offset + start)
            data = source.read(length)
        if len(data) != length:
            raise OSError("Saved audio is incomplete")
        return data

    async def transcribe_chunks() -> None:
        nonlocal processed, failed, last_text, detected_language
        timed_out = False
        while True:
            item = await chunks.get()
            if item is None:
                return
            start, length = item
            offset = start / (SAMPLE_RATE * 2)
            end = (start + length) / (SAMPLE_RATE * 2)
            emit("processing", active=True, **progress())
            try:
                if timed_out:
                    raise RuntimeError("Live transcription timed out; re-transcribe the saved audio after stopping")
                pcm = await asyncio.to_thread(read_chunk, start, length)
                segments, language, probability = await asyncio.wait_for(
                    asyncio.to_thread(transcribe_pcm, manager, pcm,
                                      {**settings, "language": detected_language},
                                      contextual_prompt(settings, notebook, session, last_text)),
                    timeout=TRANSCRIPTION_TIMEOUT)
                with store._lock:
                    current = store.get_session(notebook_id, session_id)
                    if language:
                        current.update(detected_language=language, language_probability=probability)
                        if requested_language in ("", "auto"):
                            detected_language = language
                    added = []
                    for segment in segments:
                        text = segment.get("text", "").strip()
                        if not text:
                            continue
                        absolute = max(offset, min(end, offset + float(segment["start"])))
                        item_end = max(absolute, min(end, offset + float(segment["end"])))
                        row = {"id": f"seg-{len(current['transcript']) + 1}",
                               "start": absolute, "end": item_end,
                               "clock": f"{int(absolute // 60):02d}:{int(absolute % 60):02d}",
                               "speaker": str(segment.get("speaker") or "Speaker 1"), "text": text}
                        current["transcript"].append(row)
                        current.setdefault("raw_transcript", []).append(dict(row))
                        added.append(row)
                        last_text = (last_text + " " + text)[-500:]
                    # Never restore a captured status/notes object after an awaited model call.
                    store.save_session(current)
                for row in added:
                    emit("transcript", segment=row)
                if not added:
                    emit("no_speech", start=offset, end=end, **progress())
            except Exception as exc:
                failed += 1
                if isinstance(exc, asyncio.TimeoutError):
                    timed_out = True
                    detail = "Live transcription timed out"
                else:
                    detail = str(exc)
                warning = f"{detail}. Audio {offset:.1f}-{end:.1f}s is saved; re-transcribe it after stopping."
                with store._lock:
                    current = store.get_session(notebook_id, session_id)
                    current.setdefault("transcription_errors", []).append(
                        {"start": offset, "end": end, "message": detail})
                    store.save_session(current)
                emit("error", fatal=False, message=warning, start=offset, end=end)
            finally:
                processed = start + length
                emit("processing", active=False, **progress())

    async def receive_audio() -> str:
        nonlocal received, scheduled, paused, connected
        last_progress = -1
        while True:
            message = await websocket.receive()
            if message["type"] == "websocket.disconnect":
                connected = False
                return "disconnect"
            data = message.get("bytes")
            if data is not None:
                if not data:
                    continue
                if len(data) % 2:
                    emit("error", fatal=False, message="Audio must be 16-bit mono PCM; incomplete sample rejected")
                    continue
                if paused:
                    emit("warning", fatal=False, message="Audio received while paused was ignored")
                    continue
                # Patch the WAV header and flush every frame, not only at Stop. Memory stays bounded.
                wav.writeframes(data)
                audio_file.flush()
                received += len(data)
                while received - scheduled >= needed:
                    chunks.put_nowait((scheduled, needed))
                    scheduled += needed
                seconds = int(received / (SAMPLE_RATE * 2))
                if seconds != last_progress:
                    patch_session(duration_seconds=received / (SAMPLE_RATE * 2))
                    last_progress = seconds
                    emit("progress", **progress())
            elif message.get("text"):
                try:
                    control = json.loads(message["text"])
                    kind = control.get("type") if isinstance(control, dict) else None
                except (ValueError, TypeError):
                    kind = None
                if kind == "pause":
                    if not paused:
                        paused = True
                    patch_session(status="paused")
                    emit("paused", **progress())
                elif kind == "resume":
                    if paused:
                        paused = False
                    patch_session(status="recording")
                    emit("resumed", **progress())
                elif kind == "stop":
                    return "stop"
                else:
                    emit("warning", fatal=False, message="Unknown recording command")

    sender = asyncio.create_task(send_events())
    worker = asyncio.create_task(transcribe_chunks())
    receiver = asyncio.create_task(receive_audio())
    emit("ready", notebook_id=notebook_id, session_id=session_id,
         sample_rate=SAMPLE_RATE, duration_seconds=0)

    async def finish() -> None:
        try:
            await worker
            with store._lock:
                current = store.get_session(notebook_id, session_id)
                current.update(status="stopped" if received else "draft",
                               duration_seconds=received / (SAMPLE_RATE * 2))
                if received:
                    current.setdefault("transcription_runs", []).append({
                        "id": run_id, "created_at": utc_now(),
                        "model": transcription_model_name(settings),
                        "kind": "live-first-pass", "requested_language": requested_language,
                        "detected_language": current.get("detected_language", ""),
                        "language_probability": current.get("language_probability", 0.0),
                        "segments": list(current.get("raw_transcript", [])),
                    })
                    current["active_transcription_id"] = run_id
                else:
                    current["audio_file"] = ""
                    audio_path.unlink(missing_ok=True)
                store.save_session(current)
            emit("stopped", notebook=store.get(notebook_id, session_id), **progress())
        except Exception as exc:
            emit("error", fatal=True, message=f"Could not finish processing; raw audio remains at {relative}: {exc}")
        finally:
            live_sessions.discard(key)
            outgoing.put_nowait(None)
            try:
                await asyncio.wait_for(sender, timeout=SEND_TIMEOUT)
            except (asyncio.TimeoutError, asyncio.CancelledError):
                pass
            if connected:
                try:
                    await websocket.close()
                except (RuntimeError, WebSocketDisconnect, OSError):
                    pass

    async def watch_disconnect() -> None:
        nonlocal connected
        try:
            while True:
                message = await websocket.receive()
                if message["type"] == "websocket.disconnect":
                    break
        except (RuntimeError, WebSocketDisconnect, OSError):
            pass
        connected = False

    try:
        await asyncio.wait({receiver, sender, worker}, return_when=asyncio.FIRST_COMPLETED)
        if receiver.done():
            receiver.result()
        elif worker.done():
            worker.result()
        else:
            connected = False
    except asyncio.CancelledError:
        connected = False
    except Exception as exc:
        emit("error", fatal=True, message=f"Recording interrupted; received audio is being saved: {exc}")
    finally:
        receiver.cancel()
        # Include every complete sample, even a sub-second recording or a silent final tail.
        if received > scheduled:
            chunks.put_nowait((scheduled, received - scheduled))
            scheduled = received
        chunks.put_nowait(None)
        try:
            wav.close()
        except OSError as exc:
            emit("error", fatal=True, message=f"Could not finalize the raw audio header: {exc}")
        finally:
            try:
                audio_file.close()
            except OSError as exc:
                emit("error", fatal=True, message=f"Could not close the raw audio file: {exc}")
        try:
            patch_session(status="stopping", duration_seconds=received / (SAMPLE_RATE * 2))
        except Exception as exc:
            emit("error", fatal=True, message=f"Could not save recording state: {exc}")
        emit("stopping", **progress())
        # No awaits before this ownership transfer: ASGI may cancel the request at
        # disconnect, but the audio must still close and its final tail must be queued.
        drain = asyncio.create_task(finish())
        _DRAIN_TASKS.add(drain)
        drain.add_done_callback(_DRAIN_TASKS.discard)
    try:
        await asyncio.gather(receiver, return_exceptions=True)
    except asyncio.CancelledError:
        connected = False
    if connected:
        watcher = asyncio.create_task(watch_disconnect())
        try:
            await asyncio.wait({drain, watcher, sender}, return_when=asyncio.FIRST_COMPLETED)
            if connected:
                await drain
        finally:
            watcher.cancel()
            await asyncio.gather(watcher, return_exceptions=True)
    if not connected:
        sender.cancel()
    # A disconnected request must not wait for Whisper. The retained drain owns persistence
    # and the live-session guard until the queued audio has been processed.
