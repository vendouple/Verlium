# Verlium chat answer pipeline audit: why answers diverge from ChatGPT's

Scope: the server and app code on branch `dev` (working tree as of 2026-11-29), plus the screenshots the user
supplied (1.png and 8.png are Verlium; 2.png to 7.png are ChatGPT). Every source below is a local file, cited
as `path:line`. Line numbers refer to the current working tree.

## 1. Where the prompt is built, what it says, and how long it is

### Takeaway
The whole prompt is built on the server, in `server/verlium/rag.py`. The app sends only the question, the
attachment ids, the selected sources and the effort level. The system prompt opens as a NotebookLM-style
"research assistant" that must ground and cite every fact. After that come four blocks: STYLE, MATHS,
VISUALS and WIDGET_KIT. They total about 9.0k characters (about 2.4k tokens). Of that, 5.9k characters
(about 66%) describe visuals and the widget kit, and only 1.0k is the maths-working rules. The prompt's
examples are themselves LU-factorisation content.

### Cited Findings
- **Assembly order** of `system_prompt()`: identity line, then the citation rule, then the no-answer rule,
  then `STYLE`, `MATHS`, `VISUALS`+`WIDGET_KIT` (unless `visuals` is false), then the goal text, then the
  `LENGTHS` text, then `personal` (memories and recap) — [rag.py:203-219](server/verlium/rag.py)
- **Identity and citation rule, verbatim:** "You are Verlium, a research assistant that answers questions
  about the user's sources." / "Ground every factual statement in the numbered source excerpts provided.
  Cite them inline with square-bracket numbers right after the claim, e.g. [3] or [2][5]. Never invent
  citation numbers." / "If the sources do not contain the answer, say so plainly, then you may add general
  knowledge clearly labelled as not from the sources." — [rag.py:208-212](server/verlium/rag.py)
- **STYLE, verbatim, the lines that matter here:**
  - "Pace: one idea per line. Short plain sentences, no filler or preamble."
  - "Structure longer answers with `## ` for each question or part and `### Step 1: …` for steps, each
    followed by a one-line goal ("Solve Ly = b.")."
  - "Bullets only for short text items. Never put equations or working inside bullets. **Summaries,
    comparisons and vocab go in a Markdown table.**"
  - "With a visual: heading, one or two sentences on what to do with it, the visual, then the explanation
    (key result boxed), **a small table of values to try**, and a bold takeaway line such as **Key
    concept:**…"
  - "End with either that takeaway or one short concrete offer…"
  - "Only add "revision" or "new concept" sections when the user asks for them."
  - [rag.py:121-128](server/verlium/rag.py)
- **MATHS, verbatim:**
  - "Every equation that matters is display maths…"
  - "One step per display block…"
  - "Put each solved intermediate value, every final answer and any key formula in \boxed{...}."
  - "Set up first, then algebra: write the matrix or formula form, then "Multiplying gives" the
    equations."
  - "Double-check arithmetic before writing; when the check_maths tool is available, use it for anything
    non-trivial."
  - It ends with a worked example headed `### Step 2: Back substitution` / "Solve Ux = y, starting from the
    bottom row." with `\boxed{x_3 = 2}` and `\boxed{x_2 = \tfrac{5}{3}}`.
  - [rag.py:130-152](server/verlium/rag.py)
- **VISUALS, verbatim:**
  - "Use them when they help understanding (**maths**, data, **processes**, "show me", …)."
  - The examples are LU-specific: a matrix titled "Lower triangular (L)", a compare card titled "Forward
    substitution", and a flow running "Original problem Ax = b → Factor A = LU → Answer x".
  - Widgets: "Use it whenever a number changes the picture…"
  - [rag.py:156-161](server/verlium/rag.py)
- **WIDGET_KIT** (V.plot, V.slider, V.stepper, V.quiz and others, plus a full projectile example) takes
  3,777 characters — [rag.py:163-199](server/verlium/rag.py)
- **Measured block sizes** (from the source constants, with a Python script):

  | Block | Characters |
  | --- | --- |
  | STYLE | 1,390 |
  | MATHS | 1,023 |
  | VISUALS | 2,169 |
  | WIDGET_KIT | 3,777 |
  | Whole system prompt, learning-guide goal | 8,967 (about 2.4k tokens) |

  `personal` (memories and recap) adds more — [rag.py](server/verlium/rag.py)
- **Goals.**
  - `default` has no instruction. It maps to the UI blurb "Best for general purpose research and
    brainstorming tasks.", which is injected verbatim as prompt text.
  - `learning_guide` says: "help the user understand the material step by step, ask a follow-up question
    to check understanding, and encourage critical thinking **rather than just giving answers**."
  - [rag.py:112-117](server/verlium/rag.py)
- **Length:** `LENGTHS = {"default": "", "longer": "Give detailed, thorough answers.", "shorter": "Keep
  answers short and concise."}` — [rag.py:118](server/verlium/rag.py)
- **Personalisation appended to the system prompt.** It holds up to 40 memories ("What you know about this
  user from earlier chats (use it to tailor tone, depth and examples…)") and a recap of the previous chat
  thread — [memory.py:76-91](server/verlium/memory.py), [chat.py:188](server/verlium/routers/chat.py)
- **User turn layout:** `"SOURCE EXCERPTS:\n[1] (source: …, page …)\n…"`, then the attachment text, then
  `"QUESTION:\n{question}"`, with the images appended as `image_url` parts — [rag.py:225-237](server/verlium/rag.py)
- **History:** the last 12 messages of the thread, with citations stripped. Attachments are shown as
  `[Attached: name]` — [chat.py:179-186](server/verlium/routers/chat.py), [rag.py:229](server/verlium/rag.py)
- **App side:** there is no prompt text in the app. The Configure Chat dialog only saves `{goal, length,
  custom_prompt}` to `chat_config` — [configure_chat_dialog.dart:83-87](app/lib/widgets/configure_chat_dialog.dart),
  [notebook_store.dart:168](app/lib/state/notebook_store.dart)

### Inferences
- The opening identity ("research assistant… about the user's sources") and "Ground every factual
  statement… Cite" frame the task as source-grounded Q&A, not tutoring. That is the most likely cause of the
  summary-first "These are Section 2.5… exercises (1) (Attachment 1)" opening and the citation chips.
- Every visual example in VISUALS is about LU factorisation: triangular L, forward substitution, Ax=b → A=LU
  → x. For this exact question the model is effectively handed a template. Screenshot 1's flow widget
  (Ax=b → forward substitution Ly=b → back substitution Ux=y) is a near copy of the `flow` example.
- The MATHS pacing example is also LU ("Step 2: Back substitution… starting from the bottom row", boxed
  each x). Screenshot 8 copies it almost word for word: "Step 2: Back substitution", "Start at the
  bottom", then a boxed x₃, x₂ and x₁. The model is imitating the example's terse three-line rhythm, not
  ChatGPT's fuller "Given: L, U, b" → "Step 1: Solve Ly = b" with the full matrix equation → "Convert the
  matrix into ordinary equations" pattern (screenshot 2).
- "Summaries, comparisons and vocab go in a Markdown table" directly produces the "Idea | What to remember"
  table. In ChatGPT (screenshots 5 and 6) the revision items are numbered `##` sections with prose, display
  maths and `Where:` bullets.
- About two-thirds of the system prompt is about visuals. That weighting pushes the model towards widgets,
  flows and tables over plain worked maths.

### Gaps
- The user's exact prompt text wasn't available. STYLE says to add revision and new-concept sections only on
  request. Both answers have them, so the prompt probably asked for them, but this is unconfirmed.
- The stored memories and recap for this notebook live in Oracle on the VPS and weren't read. Whatever they
  contain is appended to the prompt and could steer the style.
- The size of the source excerpts in the user turn is unknown (see section 3).

## 2. Which API is called, and with what parameters

### Takeaway
Every chat call is OpenAI **Chat Completions** (`POST {base}/chat/completions`, streamed) through a
configurable OpenAI-compatible gateway, Pollinations in the docs. It never calls the Responses API, so
there is no `verbosity`, no `text.format`, no `max_output_tokens` and no "Formatting re-enabled" line. Only
these parameters are forwarded: `temperature`, `top_p`, `max_tokens`, `response_format`, `reasoning_effort`,
`seed`, `tools` and `tool_choice`. The `check_maths` tool is always attached when the model accepts tools.
Images are downscaled to 1568 px JPEG and sent with no `detail` field.

### Cited Findings
- `_chat_body` builds `{"model", "messages", "stream"}` plus any non-None value of "temperature", "top_p",
  "max_tokens", "response_format", "reasoning_effort", "seed", "tools" or "tool_choice" —
  [providers.py:210-217](server/verlium/providers.py)
- Streaming posts to `f"{self.base}/chat/completions"` — [providers.py:246-254](server/verlium/providers.py).
  The module docstring says "Model gateway: OpenAI-compatible client for every model role." —
  [providers.py:1-5](server/verlium/providers.py)
- The provider is Pollinations: "First provider | Custom base URL; testing with Pollinations
  (`https://gen.pollinations.ai/v1`…)" — [docs/RESEARCH.md:188](docs/RESEARCH.md), [README.md:19](README.md)
- The ask call passes `temperature=cfg.params.get("temperature")`, `max_tokens=cfg.params.get("max_tokens")`,
  `reasoning_effort=effort` and `tools=[mathcheck.TOOL] if use_tools else None` —
  [chat.py:239-242](server/verlium/routers/chat.py)
- Effort is `body.reasoning_effort or cfg.params.get("reasoning_effort")`. When the app is on "Auto" it
  sends `null`, so nothing is sent unless the role params set it, and the gateway's or model's default
  applies — [chat.py:210](server/verlium/routers/chat.py), [notebook_store.dart:51](app/lib/state/notebook_store.dart),
  [chat_panel.dart:920-921](app/lib/widgets/chat_panel.dart)
- Role params are set by hand in Settings → Models: `context_window`, `max_tokens` (hint 4096),
  `temperature` (hint 1) and `reasoning_effort` — [models_screen.dart:361-382](app/lib/screens/models_screen.dart)
- The retrieval budget assumes `max_tokens or 4096` output and `context_window or 32000` —
  [rag.py:287-291](server/verlium/rag.py)
- **Images:**
  - Stored as a downscaled copy: `MODEL_PX = 1568   # long side sent to models`, JPEG quality 85 —
    [attachments.py:27](server/verlium/attachments.py), [attachments.py:46-63](server/verlium/attachments.py)
  - Sent as `{"type": "image_url", "image_url": {"url": u}}` with no `detail` field —
    [rag.py:232-234](server/verlium/rag.py)
- **Fallback when the chat model can't see:**
  - If the model's `/models` entry doesn't list the image modality, or the gateway returns a 400, the image
    goes to the Vision model. Its description is injected as text ("ATTACHMENTS (described by a vision
    model…)").
  - [attachments.py:129-145](server/verlium/attachments.py), [attachments.py:218-240](server/verlium/attachments.py),
    [chat.py:257-268](server/verlium/routers/chat.py)
- **Markdown is never disabled.** A search for "verbosity", "Formatting re-enabled" and "detail" found no
  such settings in `server/verlium` (Grep over `server/verlium/*.py`).

### Inferences
- ChatGPT's "think" mode runs with ChatGPT's own system prompt, its reasoning setting and the full-resolution
  image. Verlium on "Auto" sends no `reasoning_effort`, and what the gateway defaults to for "GPT 6.2 Sol"
  is unknown. A low or none default would give shallower, more template-driven answers.
- If the chat role has `max_tokens` set to around 4096, a 10-question worked solution can't fit. For
  reasoning models, reasoning tokens usually count against that cap too. Answers would then be cut off, or
  the model would plan a compact overview.
- 1568 px is probably enough to read a textbook page. Still, a JPEG at quality 85 of dense matrices is
  lossier than what ChatGPT receives.

### Gaps
- The actual `model_roles.params` for the chat role (max_tokens, temperature, reasoning_effort,
  context_window) are in the VPS database and weren't read.
- Whether Pollinations maps `max_tokens` to `max_completion_tokens`, or passes `reasoning_effort` through
  for this model, isn't documented in the repo.
- Whether the "Looked at your image" step or the "Described with vision model" step fired for this chat is
  unknown (it is stored in the message's `steps`).

## 3. Attachment and source text injection: where "(Attachment 1)" and the citation chips come from

### Takeaway
Both come from how the user turn is built. Source chunks arrive as numbered `[n]` excerpts, so the model
cites them, and they render as chips (1) and (5). The image is announced as "ATTACHED VISUALS (in order):
- Attachment 1: Image "…"", so the model, already told to ground every claim, cites the image as
"(Attachment 1, Exercise 1)". There is no OCR of chat images when the chat model can see. OCR applies to
scanned PDF *sources*.

### Cited Findings
- Attachment label text: `labels = "\n".join(f"- Attachment {i + 1}: {lbl}" …)` and then
  `f"ATTACHED VISUALS (in order):\n{labels}"` — [attachments.py:218-220](server/verlium/attachments.py)
- The user turn puts `SOURCE EXCERPTS` first, then the attachment text, then `QUESTION` last —
  [rag.py:230-231](server/verlium/rag.py)
- **Retrieval:**
  - When the selected sources fit the budget, the **whole sources** are sent ("everything fits: give the
    model the whole sources").
  - Otherwise up to 40 vector hits and 40 Oracle Text hits are fused, and the question text is used as the
    query.
  - [rag.py:48-98](server/verlium/rag.py)
- The budget is `(context_window − max_tokens − 1500) × 3.5` characters, minus the history. With a 128k
  window that is about 430k characters of source text — [rag.py:287-291](server/verlium/rag.py)
- `finalize_citations` renumbers `[n]` to 1..k and builds the chip table — [rag.py:265-284](server/verlium/rag.py)
- The notebook's selected, ready sources are used by default — [chat.py:154-158](server/verlium/routers/chat.py)
- Screenshot 1 shows chips (1) and (5) and the literal text "(Attachment 1)". Screenshot 8 shows
  "(Attachment 1, Exercise 1)" in plain text.

### Inferences
- The chips (1) and (5) mean the notebook had selected sources, probably the textbook. Their chunks are
  placed *above* the question. The prompt also says to ground every statement in them. That makes the model
  read and summarise the material ("These are Section 2.5: LU-Factorization exercises… (1)") before
  answering. ChatGPT has no such context, so it goes straight to "Question 1 → Given:".
- "(Attachment 1)" isn't a rendered citation. It is plain text the model wrote, imitating citations for the
  image because the image isn't a numbered excerpt it is allowed to cite.

### Gaps
- Which sources were selected, and how many characters were injected, isn't recorded in the screenshots. The
  "Searched your sources" step detail would show the count.

## 4. Multi-pass processing: planner, verifier, maths checks, rewriting

### Takeaway
There is no planner, verifier or rewriting pass over the answer. The only loop is the `check_maths` tool:
up to 3 rounds, and any text written before a tool call is discarded. Post-processing only renumbers
citations. The thread summary and memories are made later, in the background, and only affect *later*
chats through `personal`.

### Cited Findings
- The tool loop: "The model may call check_maths … up to MAX_TOOL_ROUNDS times." Text before a tool call is
  dropped ("Text written before a tool call ("Let me check…") isn't part of the answer.") and a `replace` SSE
  event is sent — [chat.py:229-292](server/verlium/routers/chat.py). `MAX_TOOL_ROUNDS = 3` —
  [mathcheck.py:198](server/verlium/mathcheck.py)
- The tool is described as "Verify maths with SymPy before writing the answer…" —
  [mathcheck.py:17-56](server/verlium/mathcheck.py)
- The final text is only `rag.finalize_citations(...)`. There is no other transform —
  [chat.py:293](server/verlium/routers/chat.py)
- `style_check.lint_answer` is used only by tests ("Used by tests on reference answers…"). It isn't run on
  live answers — [style_check.py:1-4](server/verlium/style_check.py), [test_chat_style.py:22-31](server/tests/test_chat_style.py)
- The background summary turns each chat into "memories" ("preferred style, level of expertise") that are
  fed back into later prompts — [memory.py:94-129](server/verlium/memory.py)

### Inferences
- Nothing in the code flattens a step-by-step answer after it is generated. The overview shape is written by
  the model on its first pass, from the prompt.
- Once the 3 tool rounds are used up, the model is told nothing; tools are just removed. No length or
  format effect is expected from this.

### Gaps
- None found in the code.

## 5. The "response length" setting: every place to change to remove it

### Takeaway
The setting is stored as `chat_config.length` on the notebook. It exists in one app dialog, one server
constant and its use, one API field description and the specs. The output cap that actually limits length
is the separate per-role `max_tokens` param.

### Cited Findings
- **App UI:**
  - The comment "+ response length" — [configure_chat_dialog.dart:9](app/lib/widgets/configure_chat_dialog.dart)
  - State `late String _length = cfg['length'] ?? 'default';` — [configure_chat_dialog.dart:21](app/lib/widgets/configure_chat_dialog.dart)
  - Heading "Choose your response length" and the Default/Longer/Shorter segment —
    [configure_chat_dialog.dart:73-77](app/lib/widgets/configure_chat_dialog.dart)
  - Saved as `'length': _length` — [configure_chat_dialog.dart:85](app/lib/widgets/configure_chat_dialog.dart)
- **App state and API:** `setChatConfig` PATCHes `chat_config`, which is generic and needs no change —
  [notebook_store.dart:168](app/lib/state/notebook_store.dart). `chatConfig` is a free-form map —
  [models.dart:8,19](app/lib/api/models.dart)
- **Server prompt:** `LENGTHS` — [rag.py:118](server/verlium/rag.py). Used as
  `LENGTHS.get(cc.get("length", "default"), "")` — [rag.py:217](server/verlium/rag.py)
- **Server API doc:** `description="{goal, custom_prompt, length}"` —
  [routers/notebooks.py:26](server/verlium/routers/notebooks.py)
- **Specs:** "Response length: `Default | Longer | Shorter`." — [docs/ui/UI-SPEC.md:233](docs/ui/UI-SPEC.md).
  "Length: Default, Shorter, or Longer." — [docs/RESEARCH.md:21](docs/RESEARCH.md)
- **Data:** existing notebooks may already store `chat_config.length = "shorter"`. Once rag.py:217 is
  removed it is ignored. Optionally strip it with a migration or on PATCH.
- **Unrelated "length" settings that should stay:** Studio audio and slide length —
  [studio_dialogs.dart:81,110-114,214](app/lib/widgets/studio_dialogs.dart), [studio.py:171](server/verlium/studio.py),
  [studio_visual.py:86](server/verlium/studio_visual.py)
- **Related hard cap:** the chat role's `max_tokens` (Settings → Models, hint 4096) is sent on every chat
  call — [models_screen.dart:381](app/lib/screens/models_screen.dart), [chat.py:241](server/verlium/routers/chat.py).
  It also sizes the retrieval budget — [rag.py:289](server/verlium/rag.py)

### Inferences
- "As long as the prompt needs" also means not sending a small `max_tokens` on chat. Either leave it unset
  for chat or ignore it there, while keeping it for the budget estimate. Otherwise long worked solutions
  stay capped whatever the prompt says.
- If the user ever picked "Shorter" on this notebook, the prompt carries "Keep answers short and concise.",
  which would push towards the overview form. The notebook's stored chat_config wasn't checked.

### Gaps
- The stored `chat_config` of the notebook used in the screenshots is unknown.

## 6. Instructions that push towards summaries, conciseness, citations, tables or widgets

### Takeaway
At least nine prompt lines and one rendering choice push away from ChatGPT's tutor-style worked solution.
The strongest are the research-assistant identity with its cite-everything rule, "Summaries… go in a
Markdown table", the LU-themed visual and maths examples, and the widget-heavy prompt mass.

### Cited Findings
1. "a research assistant that answers questions about the user's sources" — [rag.py:208](server/verlium/rag.py).
   This frames the task as Q&A about documents.
2. "Ground every factual statement… Cite them inline…" — [rag.py:209-210](server/verlium/rag.py). It
   causes chips and "(Attachment 1)".
3. "Pace: one idea per line. Short plain sentences, no filler or preamble." — [rag.py:122](server/verlium/rag.py).
   It encourages terseness.
4. "Summaries, comparisons and vocab go in a Markdown table." — [rag.py:124](server/verlium/rag.py). It
   produces the "Idea | What to remember" table.
5. "With a visual: … a small table of values to try, and a bold takeaway line" — [rag.py:125](server/verlium/rag.py).
   This is a template that adds tables around every visual.
6. "Use them when they help understanding (maths, data, processes…)" with LU-themed `matrix`, `compare` and
   `flow` examples — [rag.py:156-159](server/verlium/rag.py). It produces the flowchart.
7. The MATHS example `### Step 2: Back substitution` with all values boxed — [rag.py:138-152](server/verlium/rag.py).
   Screenshot 8 copies it. It has no "Given:" block and no full matrix equation for each step.
8. Learning guide: "ask a follow-up question… rather than just giving answers" — [rag.py:114-116](server/verlium/rag.py).
   It discourages complete solutions of all ten questions.
9. `LENGTHS["shorter"]` = "Keep answers short and concise." when selected — [rag.py:118](server/verlium/rag.py)
10. A 3.8k-character widget kit with a projectile example — [rag.py:163-199](server/verlium/rag.py)
11. **Rendering, not prompt:** tables use `tableColumnWidth: const IntrinsicColumnWidth()`, so cells size to
    their full text and never wrap. That explains the overflowing "What to remember" column and the
    horizontal scrollbar in screenshot 1 — [markdown.dart:71-79](app/lib/widgets/markdown.dart)
- The design doc itself took "Summaries go in tables" from one ChatGPT reference
  (`01-section-overview-table.png`) and generalised it into a rule — [CHAT_STYLE_PLAN.md:26-27](docs/CHAT_STYLE_PLAN.md)
- **Commit 348aeb5** says: "Prompt (rag.py): one idea per line, one maths step per display block, boxed
  results, quiet headings, **tables for summaries**, the answer shape around visuals, and docs for the new
  visual blocks and widget kit" — `git show 348aeb5`
- The plan says the prompt was never tried against a real model: "Ask Verlium the LU, projectile and Chinese
  questions once the server is on the VPS, compare with the screenshots… and tune the prompt" —
  [CHAT_STYLE_PLAN.md:131-133](docs/CHAT_STYLE_PLAN.md); "Not yet tried against a real model" —
  [HANDOFF.md:148](docs/HANDOFF.md)
- The plan's own item "Add three short worked examples (an equation solve, a derivation, a Chinese
  exercise)" was implemented as only one partial fragment (the Step 2 back-substitution snippet) —
  [CHAT_STYLE_PLAN.md:82-83](docs/CHAT_STYLE_PLAN.md) vs [rag.py:138-152](server/verlium/rag.py)

### Inferences
- **What ChatGPT does that the prompt never asks for:**
  - Number the questions ("Question 1"; "Part 4 — Questions 5–10").
  - Restate the given data as display matrices ("Given: L =…, U =…, b =…").
  - Write the full matrix equation for each step.
  - "Convert the matrix into ordinary equations" before solving line by line.
  - Explain revision topics with a worked example each in prose, not a table.
  - Work *every* question in full.

  Adding these as explicit rules, with a fuller "Question 1" example, and removing the LU-specific
  examples so the model isn't copying a template, would most likely close the gap.
- **Ranked likely causes of divergence:**
  1. Research-assistant identity plus cite-every-claim, with source excerpts placed before the question.
  2. The tables-for-summaries and visual-answer-template rules.
  3. LU-specific examples that the model copies.
  4. Widget and kit prompt mass.
  5. The terse pacing example.
  6. The learning-guide "rather than just giving answers" text.
  7. Possible low or unset reasoning effort and a `max_tokens` cap.
  8. Stored memories and recap of unknown content.

### Gaps
- No side-by-side run with the same model and a stripped-down prompt has been done, so the ranking above is
  inferred from the prompt text and the screenshots, not measured.
- ChatGPT's own system prompt and formatting instructions aren't visible, so the comparison relies on its
  output only.
