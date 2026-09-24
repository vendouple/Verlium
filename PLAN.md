# Plan: Process-transcript reliability, rich chat markdown/LaTeX, sidebar processing UI, API diagnosis, **new Transcribe app (audio/video upload)**

## Context / root-cause findings (investigation complete)

1. **`File not found: p` — FIXED** at `app/main.py:375` (positional `[]` was passed as `model`). Regression test in `tests/test_notebook.py:240` passes. Server needs restart to pick up the fix if not already reloaded.
2. **New failure: “The model returned an invalid response format”** — full-transcript clarification prompt (~39k chars / 466 segs) is echoed to the model; study model `pollinations/deepseek/deepseek-v4.1-flash` has **16k output tokens** → truncated JSON → `_json_from_text` fails → `app/ai.py:294`. Observed failures: jobs `118290be`, `e95015d8` (invalid format), `b9cd30fb` (no answer), all targeting session `7b5277ba…`.
3. **API endpoints are healthy** — probed `/api/bootstrap`, notebooks, settings, jobs, assets all HTTP 200; OpenCode available; trivial JSON prompt works. User-visible “API broken” symptom is really (a) clarification truncation, (b) retranscription **HTTP 401** on notebook using AssemblyAI/transcription API key (provider rejected key — config issue, surface clearer error), (c) old `File not found: p` now fixed. Dual python processes are normal Windows venv launcher behavior.
4. **Chat rendering** — `markdown()`/`inlineMarkdown()` in `static/dom.js` only support h1–h3, `-` bullets, bold, inline code, citation chips. No tables, fenced code, ordered lists, links, italics, blockquotes, or LaTeX. Answers at `static/app.js:764`, notes `:737`, session summary `:482`, study-guide bodies `artifacts-ui.js:428`.
5. **Sidebar processing indicator** — Sources panel `sessionRow` (`static/sources-ui.js:57`) only shows **retranscription** progress, not clarification. Transcript library cards (`renderTranscriptLibrary` `static/app.js:264`) show no processing state. Main progress banner `#clarifiedProgress` only visible for the **active** session (`clarificationContextMatches`).
6. **New scope: Transcribe app** — user wants a **separate Studio app** (not the existing “Record a lecture” flow) to upload existing audio/video files and transcribe them. Real-world use: classroom lecture from the back of the room — echoey, ambient classmate noise, distant mic. Must include **audio post-processing** before transcription so Whisper/API pick up speech clearly. Also optional import of pre-existing transcript files (.txt/.srt/.vtt). “Download past lectures” = user downloads file themselves and uploads it here (no yt-dlp/URL downloader in v1).

### Existing app-building pattern (for the new Transcribe app)

- Studio launcher grid: `static/index.html:163-166` — “Capture & explore” group with `#studioRecordButton`; new card `data-app-kind="transcribe"` fits beside it.
- Launcher click: `static/artifacts-ui.js:584` handles `[data-artifact-kind]`; Transcribe is **not** an artifact family — wire a dedicated open path (modal or workspace panel) like a lightweight builder, or reuse `#builderDialog` with a custom kind that skips artifact generation.
- Saved materials / artifact machinery (`app/artifacts.py`, `artifact_schemas.py`) does not fit upload→transcribe; use the **jobs** framework instead (`app/jobs.py`, `RESUMABLE_KINDS`, progress polling via `scheduleIndexPoll` / `GET .../jobs`).
- Reuse: `transcribe_saved_file()` (`app/transcriber.py:301`), `add_transcription_run(promote=True)` (`app/store.py:648`), multipart upload pattern (`app/main.py:773-781`, `python-multipart` already present), PyAV (via faster-whisper) for video→audio demux — no ffmpeg binary required.

---

## Workstreams

### A. Fix clarification invalid-format (batched processing) — backend

**Files:** `app/main.py` (`generate_clarified_transcript`), tests.

**Approach:** process segments in **batches** so each `run_json` output stays well under the model’s 16k-token cap; merge results; report per-batch progress; one retry per batch on invalid format.

1. In `generate_clarified_transcript` (keep signature/return shape):
   - Build segment list as today; compute batches by **char budget** (e.g. max ~6–8k chars of payload JSON per batch, cap ~50–60 segments; enforce at least 1 segment). Empty transcript → short-circuit save/return without model call.
   - Prompt per batch: same rules, but “Segments (batch i of n, global indices …)” and require echoing `index` correctly; include instruction/context once (context can be included on first batch only or all batches — prefer all batches so terminology is available; keep context ≤ existing 4000-char retrieve path).
   - Progress: `10` prepare → `25` gather context (if any) → `10 + int(80 * done/n)` per batch with stage `Processing with model` / `Processing batch i/n` → `90` save → return.
   - For each batch: `await asyncio.to_thread(run_json, batch_prompt, settings, notebook, model=settings["study_model"])`; on `RuntimeError` matching invalid/empty, **retry once**; then re-raise with clearer message including batch number.
   - Merge produced segments by `index` into `cleaned` (preserve existing fallback-to-original logic; remap batch-local vs global indices carefully — prefer sending **global** indices in each batch so merge is identity).
   - Honor `progress` cancel callbacks already used by `run_clarification_job` (`jobs_store.raise_if_cancel_requested` via `report`).
2. Optional hardening (small, same PR): in `app/ai.py` `_json_from_text`, if JSON parse fails mid-string, attempt **truncated-JSON repair** (close open strings/brackets) only for the segments-array shape — keep conservative; batching is the primary fix. Skip if it risks false positives; prefer relying on batching + retry.
3. Non-background endpoint path (`clarified/generate` without `background`) benefits automatically.

**Tests** (`tests/test_notebook.py` and/or `tests/test_platform.py`):
- Patch `run_json` to assert **multiple calls** for a multi-batch payload; assert merge preserves all segment texts/indices; assert progress monotonic.
- Single small batch still one call; existing model-kwarg regression test still passes.
- Batch retry: first call raises invalid-format, second succeeds → overall success.
- Empty segments: no model call, still returns saved structure or clean error.
- Browser tests `test_03`/`test_03b` still pass (they patch `generate_clarified_transcript` wholesale).

### B. Chat markdown upgrade — frontend

**Files:** `static/dom.js`, `static/styles.css`.

1. Upgrade `inlineMarkdown` (escape first, then transforms):
   - Keep existing bold, `code`, citation `[SRC-…]`/`[LECT-…]`/`[IMG-…]`, bare URL chip.
   - Add: italics `*…*`/`_…_`, strikethrough `~~…~~`, links `[label](https://…)` (only http/https; `rel="noopener noreferrer" target="_blank"`), keep citation buttons precedence over generic links.
2. Upgrade `markdown` line/block parser (state machine, still XSS-safe — escape before HTML):
   - **Fenced code blocks** ` ```lang ` … ` ``` ` → `<pre class="md-pre"><code class="language-lang">escaped</code></pre>` (no inner markdown).
   - **GFM tables**: header row + separator `|---|` → `<table class="md-table">` with `<thead>/<tbody>`; cells via `inlineMarkdown`.
   - **Ordered lists** `1. ` → `<ol>`; keep existing `ul` for `-`/`*` (close lists on type change).
   - **Blockquotes** `> ` → `<blockquote>`.
   - Horizontal rule `---` → `<hr>`.
   - Headings: keep current h1–h4 mapping (or extend `####`); ensure list/code states close correctly.
   - Blank lines separate paragraphs; do not wrap table/code/heading lines in `<p>`.
3. **CSS** in `styles.css` under `.markdown` (and dark theme via existing vars):
   - `.md-table` (borders, th bg, padding, horizontal scroll wrapper if needed), `pre.md-pre` / `code` block (mono, overflow-x, paper-deep bg, radius), `ol` margins, `blockquote` left border, `hr`, link color `var(--forest)`.
4. Apply everywhere `markdown()` already used (chat answers, notes, session summary, study-guide section bodies) — no call-site changes required beyond optional math pass (C).

### C. LaTeX rendering — KaTeX

**Files:** `static/vendor/katex/*` (new), `static/index.html`, `static/app.js`, `static/styles.css`.

1. **Vendor KaTeX locally** (app is local-first; do not CDN): download `katex.min.js`, `katex.min.css`, `katex.min.js` auto-render extension (`contrib/auto-render.min.js`), and required font files (`fonts/*.woff2`) into `static/vendor/katex/`. Serve via existing `/assets` mount (`app.mount("/assets", StaticFiles(directory=STATIC_DIR))` — vendor path = `/assets/vendor/katex/...`). Fallback: if fonts omitted, KaTeX still works with fallback metrics — include at least main woff2 fonts.
2. `index.html`: `<link rel="stylesheet" href="/assets/vendor/katex/katex.min.css">` in `<head>`; scripts **before** `app.js` module (or defer module-friendly): `katex.min.js` + `auto-render.min.js` as classic scripts (not modules) before the module script, or lazy-load on first math render.
3. Add `renderMath(root)` in `dom.js` or small `static/math.js`:
   - If `window.katex?.renderMathInElement` available, call with delimiters: `$$…$$`, `\(…\)`, `\[…\]`, `$…$` (inline; careful to disable `$` if too noisy — enable both; `ignoredClasses` for inputs/buttons).
   - Export and call after injecting chat/notes/summary/artifact HTML: in `renderQuestions` after thread innerHTML, `renderNotes` after `#notesContent`, `renderClarified` summary, `artifacts-ui` body render. Guard `typeof renderMathInElement === "function"`.
4. CSS: `.katex { font-size: 1.05em; }` and ensure overflow-safe in `.markdown`.

### D. Sidebar + library processing indicators

**Files:** `static/sources-ui.js`, `static/app.js`, `static/styles.css`.

1. **Sources panel `sessionRow`:**
   - Resolve job as today for retranscription, **or** clarification job: `state.clarificationJobs.get(session.id)` || `jobs_active.find(kind==="clarification" && target_id===session.id)`.
   - Show progress bar (reuse `.source-index-progress` + modifier class `.clarification-progress`) with stage text (`Processing transcript · 42%` or job.stage).
   - Status dot: if clarification/retranscription active, show active style (optional `status-dot indexing`).
2. **Transcript library cards** (`renderTranscriptLibrary`):
   - When session has active clarification (or retranscription) job: append meta line or badge `Processing… N%` (e.g. `<span class="transcript-card-progress">`) using job.progress/stage; ensure the existing incremental DOM update compares the new markup node (card already diffs top + two meta rows — include progress span inside `.transcript-card-top` or add third meta row carefully in the diff logic).
3. Polling already runs via `scheduleIndexPoll` while clarification jobs active (`app.js:1290`) → `loadNotebook` refresh → re-renders both lists; verify `renderSourceRows`/`renderTranscriptLibrary` run on refresh (they do via `renderAll` → `renderNotebook`/`renderSources`).
4. CSS: small progress under card / reuse bar styles; dark-mode friendly.

### E. API-endpoint diagnosis + remaining UI polish

**No backend “endpoint down” fix required** — endpoints verified healthy. In-scope residual UI fixes:

1. **Clearer failure surface for Process transcript:** on job failure, toast already shows error; also ensure `#clarifiedProgress` hides and Process button re-enables (verify failure path in `loadNotebook` completion handler ~209–220; fix if failed jobs leave UI stuck).
2. **Transcription HTTP 401:** when retranscription job fails with 401, job stage/error should say provider rejected credentials → point user at Transcription settings key (check `run_retranscription_job` / transcriber error mapping; improve message if currently raw “HTTP 401”).
3. **Disable Process on empty transcript:** `generateClarified` / button render: disable `#processTranscriptButton` when active session has 0 segments (status stopped/draft empty).
4. Quick audit of chat empty/error states and processed-tab empty copy — only fix if trivial while in those functions.

### F. New Studio app: **Transcribe** (upload audio/video → cleaned transcript)

**Goal:** separate app card under Capture & explore. User picks local audio/video (or transcript file), app runs **classroom noise post-processing**, then the configured transcription engine (local Whisper or API), and creates a normal notebook session with a transcription run — usable as a source, Processable, chat-citable — without touching the Record a lecture mic/WebSocket path.

#### F1. UI entry point

**Files:** `static/index.html`, `static/artifacts-ui.js` (or `static/app.js`), `static/styles.css`.

1. Replace/augment the “More apps coming soon” card with:
   ```html
   <button data-app-kind="transcribe"><span class="study-app-icon">⇪</span>
     <strong>Transcribe</strong><small>Upload audio or video · clean &amp; convert</small></button>
   ```
   in the Capture & explore group (`index.html:165`).
2. Open a dedicated dialog `#transcribeDialog` (clone source-modal patterns: tabs/drop-zone) **or** a custom pane in `#builderDialog` driven by `data-app-kind="transcribe"` (do not register as artifact kind).
3. Dialog contents:
   - Drop-zone / file input: `accept=".wav,.mp3,.m4a,.flac,.ogg,.aac,.webm,.mp4,.mov,.mkv"` (+ optional second tab `accept=".txt,.md,.srt,.vtt"` for transcript import).
   - **Audio cleanup** toggle group (default ON for classroom):
     - `Enhance speech for transcription` master toggle (default on).
     - Optional sub-toggles if kept simple: Noise reduction, Echo/reverb reduction, Voice level (normalization/AGC).
   - Optional title field (defaults to filename).
   - Vocab/instruction field → pass as transcription `prompt` (reuse `contextual_prompt` inputs).
   - Capability note: engine = Local Whisper vs API from settings; show API >25 MB WAV limitation when relevant.
   - Submit → `POST /api/notebooks/{id}/transcribe-upload` (multipart: `file`, `enhance`, `title`, `prompt`).
   - Progress bar in dialog + job listed in Sources sidebar while running (reuse `.source-index-progress`).
4. On success: toast + open the new session’s Raw transcript tab; session appears in Transcript library and Sources list.
5. Wire click in `artifacts-ui.js` (or `app.js` init) next to `data-artifact-kind` handler (`artifacts-ui.js:584`); CSS reuses `.modal-card`, `.drop-zone`, `.transcription-app` styles.

#### F2. Backend pipeline

**Files:** `app/main.py`, `app/media.py` (new), `app/transcriber.py`, `app/schema.py`, `app/jobs.py`, `app/store.py`, `requirements.txt`.

1. **New module `app/media.py` — classroom post-processing:**
   - Decode any input (audio **or video**) to mono float32 PCM via **PyAV** (`av.open` — already installed; video: pick audio stream, ignore video). Fallback: local path passed straight to faster-whisper if already decodable.
   - **Pipeline (tunable constants, default for back-of-class recording):**
     1. Resample → 16 kHz mono (Whisper-native).
     2. **High-pass ~80–100 Hz** (rumble/HVAC).
     3. **Spectral noise reduction** — noise profile from quiet frames (percentile) + spectral gate or simple STFT magnitude subtraction using `numpy` only (no heavy new DSP dep; optional `scipy` only if already acceptable — prefer numpy-only).
     4. **Echo/reverb reduction** — lightweight approach: mild spectral subtraction of late energy + optional simple delay-line comb/adaptive notch for strong room modes; full dereverb is out of scope — aim for “clear enough for ASR,” not studio quality. Expose as strength: `light | standard` (default standard).
     5. **Normalize** — peak/RMS loudness normalize to target (~ -20 dBFS RMS / -1 dBFS peak) so distant mic speech is audible to the model.
     6. Optional **band-pass 80–8000 Hz** for speech.
   - Write cleaned intermediate to `Notebooks/{nb}/audio/{sid}-{run}-clean.wav` (16 kHz mono 16-bit) via `soundfile` or `wave`.
   - Progress callback stages: `Decoding` → `Cleaning audio` → `Transcribing` → `Saving`.
2. **New job kind `"transcribe"`** in `RESUMABLE_KINDS` + `register_handler("transcribe", ...)`:
   - Snapshot: original filename, enhance flag, title, prompt, target session id.
   - Stages/progress mirroring retranscription (`main.py:426-461`).
   - After successful `transcribe_saved_file` (on **cleaned** file if enhance, else original): build segments via `_stored_segments`, `add_transcription_run(..., promote=True, kind=...)`.
3. **Schema:** extend `RUN_KINDS` in `app/schema.py:32` with `"upload"` (and `"file-import"` if F3 included) so runs aren’t coerced to `live-first-pass`.
4. **Session lifecycle:**
   - `POST .../transcribe-upload`: create session (`create_session`), clear `recording_session_id` if set (or don’t set it), store original under `audio/original/...`, enqueue `transcribe` job, return job + session id.
   - Status: `transcribed` (or `stopped` with transcript so Finish/Process paths work) + `audio_file` = cleaned or original path so **Re-transcribe** still works.
   - Start `notebook_indexer.start_session` after promote (same as `main.py:1336`).
   - Title: provided title or filename stem; `title_is_auto` accordingly.
5. **Validation / limits:**
   - Extension allow-list: audio + video listed above; transcript tab: `.txt .md .srt .vtt`.
   - Size caps: e.g. upload **500 MB** hard cap (stream to disk); API-engine path still subject to 25 MB unless cleaned file is WAV (post-process always produces WAV → if cleaned size >25 MB API, chunk via existing `transcribe_saved_file` WAV branch).
   - Content sniff: PyAV open must succeed; clear error if corrupt/unsupported.
   - Video without audio stream → 400.
6. **Capabilities endpoint (small):** extend `GET /api/notebooks/{id}/capabilities` or bootstrap with `media: {pyav: true}` so UI can show “Video supported” without probing ffmpeg (PyAV always present with faster-whisper).
7. **Dependencies:** no new required deps (numpy, soundfile, PyAV via faster-whisper already present). **Do not** add yt-dlp/ffmpeg CLI for v1. If user later wants URL/YouTube download, that’s a follow-up.

#### F3. Optional: import existing transcript file (same dialog, second tab)

- `POST .../sessions/import-transcript` multipart: parse `.txt/.md` (paragraph → segment) and `.srt/.vtt` (cue → clock/start/end).
- `add_transcription_run(kind="file-import", promote=True)`; `audio_file=""`; status `transcribed`; disable Re-transcribe when no audio (already 400s).
- No post-processing needed; still creates a normal session for Process/chat/sources.

#### F4. Tests

- Unit: `media.enhance_audio` on synthetic noisy sine+speech-like WAV → still readable WAV, same sample rate, length ~unchanged; noise floor reduced (RMS of quiet region).
- Unit: upload route with tiny WAV → job created, run kind `"upload"`, session status/transcript set (mock `transcribe_saved_file`).
- Unit: video path — craft minimal mp4 via PyAV in test **or** mock decode if fixture too heavy; missing audio stream → 400.
- Unit: bad extension / oversized file → 400.
- Existing browser tests unaffected (new dialog is additive).

---

## Explicit non-goals
- No changes to `settings.local.json` secrets; no transcription key rotation (user action).
- No full markdown-it/marked dependency — hand-rolled parser stays (matches existing XSS approach).
- No syntax-highlighting library unless trivial; plain `pre code` is enough.
- **No yt-dlp / URL / YouTube downloader** in this pass — user downloads past lectures themselves and uploads them into Transcribe.
- **No changes to Record a lecture** mic/WebSocket/live pipeline beyond keeping it working; Transcribe is a parallel path.
- No studio-quality dereverb / AI source-separation model (numpy-level DSP only; optional future follow-up).
- No git commit unless asked.

## Verification
1. `.\.venv\Scripts\python.exe -m unittest discover -s tests -v` — all existing + new tests green.
2. `node --check static/app.js` and `node --check static/dom.js` (and `sources-ui.js`, `artifacts-ui.js` if touched).
3. `.\.venv\Scripts\python.exe -m compileall -q app tests`.
4. Manual/Playwright: restart `start.bat` server → Process a medium transcript end-to-end → processed tab fills; sidebar shows progress; chat answer with table + `$$…$$` + fenced code renders; reload mid-job keeps badge; failed transcription shows friendly error.
5. **Transcribe app:** Apps → Transcribe → upload a short noisy WAV and a short MP4 → job progress in dialog/Sources → session opens with segments → Re-transcribe and Process transcript still work; transcript-import tab loads `.srt` if included.
6. Confirm `settings.local.json` untouched by tests.

## Implementation order
1. A (clarification batching + tests) — highest user pain.
2. D (sidebar/library badges) — small, immediate visibility.
3. B (markdown) → C (KaTeX vendor + render hooks).
4. E (UI polish / error copy).
5. **F (Transcribe app):** F2 backend media + job → F1 dialog/launcher card → F3 transcript import (optional same PR) → F4 tests.
6. Full verification + restart instructions for user.
