# Verlium Source Notebook

A general-purpose notebook for documents, research, learning, and everyday questions.
Use it for any subject. Recording a lecture is optional, not a prerequisite for chat or summaries.
The Sources / Chat / Apps layout draws on NotebookLM's source-grounded notebook workflow.
Apps can create saved study guides, quizzes, flashcards, slide decks, and source-grounded infographics.
Ask can also call inline image generation for useful illustrations, diagrams, visualizations, graphs,
or charts when both the notebook's inline Chat toggle and configured Image API are enabled. These
supporting images stay in chat history and do not appear in saved materials.

## Run

On Windows, launch `start.bat`, or run:

```powershell
.\.venv\Scripts\python.exe run.py
```

The app opens at `http://127.0.0.1:8765`. Restart the Python server after backend updates.
AI answers and source summaries use your configured OpenCode models and research tools.

## Notebook Workflow

- Add PDFs, text/Markdown, images, local files, or websites in Sources.
- Select the sources to use. Ask questions, compare ideas, or summarize them in Chat.
- Source-based answers include evidence links. General questions can be answered without sources, with outside knowledge distinguished from source evidence.
- Sources and Apps can collapse independently to make more room for Chat. On mobile, use the bottom navigation.
- Study guides, practice quizzes, flashcards, slide decks, and infographics are saved as revisioned materials that reopen in workspace tabs.
- The shared Apps model and supported reasoning effort apply to every Apps generator. The separate image model renders pixels for Infographic and inline Chat visuals.
- Summary works with selected documents even if you have never recorded audio.

## Recording

Choose a transcription engine in the Transcript settings. Local Whisper is the private,
offline default. You can instead configure the Pollinations transcription API; its key is
stored server-side in `settings.local.json` and is never returned to the browser. Scribe v2
is the default high-accuracy API choice, Universal-3.5 Pro is suited to code-switching, and
GPT Transcribe accepts vocabulary and context prompts. Remote transcription sends audio to
the configured provider and may incur its normal API costs.

Start recording, allow microphone access, and speak. Recording continues until you stop it,
including hour-long sessions.

Audio is split automatically into 20-second processing blocks. That is an internal inference
batch size, **not a recording limit**. Text appears after a block is processed. When you stop,
the remaining audio is also transcribed, even for a short test. Silent passages show a no-speech
message instead of an empty unexplained result. Processing may lag on a slow CPU.

Transcript summaries are never generated automatically. Open the Summary stage and choose
Generate summary when you want one.

Stop waits for queued speech to finish processing. Finish adds the result to Sources while
keeping the finished transcript visible and preparing a separate draft for the next recording.
Raw audio is saved incrementally under the notebook storage directory. If recognition fails, it can be
re-transcribed later. Keep the server running while queued work finishes.

## Semantic Search

Semantic search is optional. In Sources > Semantic search, enter an OpenAI-compatible base URL
(for example `https://api.openai.com/v1`), embedding model (for example
`text-embedding-3-small`), and API key. Test the connection, enable it, and save settings.

Enabling embeddings sends indexed source text and search questions to that provider and may
incur its normal API costs. Local files remain local, but remote AI is not offline processing.
The API key is stored in `settings.local.json`, not returned to the browser or written into
source indexes. Protect that local file; it is not encrypted. A blank key field keeps the
saved key; the clear-key action removes it for the selected notebook.

Embeddings augment summary/keyword retrieval. Existing indexes are enriched in the background
on subsequent use; changing the endpoint or model rebuilds incompatible vectors. If embeddings
are off, unconfigured, or fail, ordinary indexed search still works. Re-index a source to retry
a failed embedding build. Connection tests send a fixed test sentence, not your documents.

PDFs use their existing text layer. Pages without usable text use the bundled local OCR
runtime. Image sources require an image-capable indexing model; a text-only
chat model can use an available indexed image description but cannot inspect pixels.

## Verification

```powershell
.\.venv\Scripts\python.exe -m unittest discover -s tests -v
node --check static/app.js
```

Automated tests use temporary notebooks and mocked remote providers. Actual microphone
permissions, background browser throttling, hardware speed, and a full real-time hour-long
recording should also be checked on the machine used for lectures.

The update was checked with 86 backend tests, 11 focused frontend checks, desktop/mobile
browser interaction, real model chat and source-only summaries, and the installed Whisper
model over a synthetic 26.57-second WebSocket recording. The one-hour audio regression
uses mocked inference; it is not a one-hour real-time microphone test. A live embedding
provider still requires your own endpoint/model/key configuration.
