# Answers that explain like ChatGPT

Status (2026-11-29): **steps 1, 2, 3 and 5 done, in 1.4.0** (server, plus the Configure chat dialog). Step 4 (the
widget kit out of the prompt) is deferred: measured, it doesn't affect the teaching (see below). The original
plan follows the results.

## Results

22 cases, each answered twice with GPT 6.2 Sol (effort high) through Pollinations. 18 come from the user's own
ChatGPT chats (LU factorisation, row reduction, a calculus course from tangent lines to optimisation, Chinese
workbook pages, a linear algebra report), with ChatGPT's answer as the reference. 4 have no reference (physics,
chemistry, literature, essay planning). The judge is `claude-sonnet-5.5`, from another model family: with
GPT 6.2 Sol judging its own answers, it preferred them almost every time. Each pair is judged in both orders, and
a win counts only when both orders agree. Visuals are shown to the judge as the text inside them.

| | Before | After |
| --- | --- | --- |
| Wins against ChatGPT's answer (ours–ChatGPT) | 13–16 | **29–0** (7 split) |
| Rubric items met (complete, explains why, defines terms, builds on prior, stands alone, right length) | 85 % | 98 % |
| LU page 1–10 answers correct | 10/10 | 10/10 |
| Words per sentence, LU page (ChatGPT 17.8) | 30 | 17 |
| "Just give me what to write" follow-up, words (ChatGPT 221) | 218 | 296 |

Per case, from `scripts/compare_runs.py`:

| Case | Words: before → after (ChatGPT) | Visuals: before → after (ChatGPT) | Wins (ours–ChatGPT): before → after |
| --- | --- | --- | --- |
| LU page, "explain and do 1–10, revise" | 1230 → 1430 (1748) | 3 → 2 (9) | 0–0, 2 split → 2–0 |
| LU page, "new concepts in detail" | 1160 → 1152 (1011) | 3 → 2 (7) | 2–0 → 2–0 |
| LU follow-up: "why calculate m21 first?" | 92 → 208 (290) | 0 → 1 (1) | 0–1 → 2–0 |
| Row reduction follow-up: "number 13" | 194 → 277 (175) | 0 → 1 (1) | 0–2 → 1–0 |
| Calculus: "refresh my memory from high school" | 430 → 894 (1041) | 1 → 2 (8) | 0–2 → 1–0 |
| Calculus: trig identities and velocity (68, 88) | 354 → 738 (880) | 1 → 2 (7) | 0–2 → 2–0 |
| Calculus: extrema, l'Hôpital, MVT | 620 → 1212 (1598) | 1 → 3 (11) | 0–2 → 2–0 |
| Calculus: optimisation (51, 52) | 384 → 694 (810) | 1 → 2 (4) | 0–2 → 1–0 |
| Calculus: position from velocity (73, 74, 80) after "just what to write" | 218 → 296 (221) | 0 → 0 (0) | 2–0 → 2–0 |
| Calculus: "just give me what to write" | 166 → 174 (110) | 0 → 0 (0) | 2–0 → 2–0 |
| Calculus: method cheat sheet | 626 → 820 (1675) | 0 → 1 (2) | 1–0 → 2–0 |
| Chinese workbook, photo only | 118 → 554 (118) | 0 → 1 (0) | 0–2 → 2–0 |
| Chinese workbook, "translation and pinyin too" | 867 → 698 (413) | 0 → 0 (0) | 1–0 → 2–0 |
| Chinese substitution, "what to do here" | 428 → 554 (198) | 0 → 0 (1) | 2–0 → 1–0 |
| Chinese substitution, rest of question 3 | 177 → 112 (184) | 0 → 0 (0) | 0–2 → 1–0 |
| Report topic | 226 → 554 (481) | 0 → 1 (2) | 1–1 → 2–0 |
| Report: "what are some others" | 247 → 362 (383) | 0 → 0 (0) | 2–0 → 2–0 |

Word counts are English prose words outside maths and visuals, so Chinese answers count only pinyin and English.

What the measurements showed, besides the prompt:
- **The API settings can't close the gap.** Pollinations accepts `verbosity` on Chat Completions but ignores it
  (low and high gave the same ~180-word answer); through the Responses API it works but moves length only
  ~20 % (259 → 367 tokens). Effort only changes hidden reasoning. The raw model writes ~180 words for "what is
  a derivative?". The prompt has to carry the teaching.
- **A photo with no message was sent as "What's in this image?"**, so Verlium described workbook pages instead
  of doing them. It is now sent as "(The user sent this photo without a message.)".
- **Removing every visual instruction doesn't lengthen the teaching** (LU 1446 vs 1419 words, Q13 251 vs 278);
  the visuals just disappear. So the widget kit doesn't crowd out explanation, and step 4 is only about
  prompt size.
- Pollinations caches identical requests (`x-cache`), so the eval sends a random `seed` per call.

Still short of ChatGPT:
- **Visuals:** 2–3 per long answer against ChatGPT's 7–11 (it uses many small cards: a formula with a caption, a
  rule table, a pattern of zeros). A light "card" block, cheaper than a widget, is the likely next step.
- **Prompt size:** 13.7k characters (12.3k before). The teaching part is 6.5k; the widget reference is 6.6k. Step 4
  (a widget spec in the answer, built by a second call) would bring it to ~7k.

How to run it: `server/scripts/eval_answers.py` (cases in `server/evals/cases.json`, plus
`server/evals/refs/cases.json` and the ChatGPT chats, which are git-ignored because they are the user's own),
`server/scripts/compare_runs.py` for before/after, `server/scripts/decode_chatgpt_share.py` to turn a share
link into a reference.

---

# The plan (as approved)

## The problem

Same photo, same request ("Explain and do 1–10 for the new concepts from high school and revise"), same model
(GPT 6.2 Sol, high effort). ChatGPT and Verlium now produce the **same structure**: revision sections, new
concepts, visuals, then `Question 1 → Given → Step 1: Solve Ly = b → ordinary equations → Check`. The 1.2/1.3
work fixed the shape.

The difference is **how much each part explains**. ChatGPT teaches. Verlium writes a compressed version of the
same lesson:

| ChatGPT (revision section) | Verlium (same section) |
| --- | --- |
| "Suppose you have three equations:" → the system → "You would naturally start from the bottom equation." → each equation solved on its own line → "This is called **back substitution**. You already know the underlying concept from high school." | "The high-school skill you're revising is elimination: combine equations to remove an unknown, then substitute back. The new idea in Section 2.5, LU factorisation, is to save the elimination steps in one matrix…" (two ideas per sentence, then a short example) |
| "Or simply: $Ax=b$. Where: $A$ is the coefficient matrix, $x$ contains the unknown variables, $b$ contains the constants…" (defines every symbol) | "If $A = LU$ then $Ax = L(Ux) = b$. Give the inside expression $Ux$ a temporary name $y$." (one dense line) |
| "The difference is simply which equation you start solving first." / "This is the most important concept for this entire exercise." (says why it matters) | A widget card ("Elimination multipliers") and a **Key idea** line in place of the explanation |

Concrete example first, then the name for it. Every symbol defined. Each step says why. The new idea tied back
to what the student already knows. Verlium skips all of these.

## Why it happens (from the code)

The 1.4.0 chat prompt (`server/verlium/rag.py`, `system_prompt()`) is 12,331 characters (~3,100 tokens):

| Block | Chars | Share | What it does |
| --- | --- | --- | --- |
| WIDGET_KIT | 3,780 | 30 % | JavaScript API reference for widgets |
| VISUALS | 2,775 | 22 % | JSON formats for matrix/compare/flow/chart |
| ROUTING | 2,088 | 16 % | Solve/Explain/Quick/Overview, subjects |
| MATHS | 1,118 | 9 % | LaTeX rules and one worked example |
| STYLE | 998 | 8 % | writing rules |
| WORKED | 805 | 6 % | Question/Given/Step layout |
| SOURCES | 554 | 4 % | citations |
| IDENTITY | 213 | 2 % | "warm, patient tutor" |

Five causes, roughly in order of how much they matter. The order is still a guess (see step 1).

1. **The prompt tells the model to be brief, over and over.** ROUTING + STYLE + WORKED contain "short" 8×, "few"
   4×, "small" 2×, "one or two plain sentences", "one-line", and against all that one "There is no length
   limit". The revision instruction literally reads *"each a few short paragraphs with a small worked example"*,
   which is the thin revision section in the screenshot. GPT 6.x follows instructions literally, so these
   words win.
2. **It describes a format, not a way of teaching.** Almost all of the prompt says what the answer should *look like*
   (headings, boxes, JSON). One sentence says *how to teach* ("explain clearly and completely"). The rigid
   Explain template ("one or two sentences → visual → short headings → one small example → **Key idea:**")
   produces exactly the compressed "Key idea" answer. ChatGPT's harness does the opposite: it sets a disposition
   ("Supportive thoroughness: patiently explain complex topics clearly and comprehensively", "Adaptive
   teaching", higher oververbosity) and leaves the shape to the model
   (`research_notes/Matching ChatGPT answer content/chatgpt_product_layer.md`).
3. **Visuals replace explanation.** 52 % of the prompt is visuals, and it asks for one in "almost every" Explain
   answer. Nothing says the text must still stand on its own outside Solve. ChatGPT's own widget rule is the
   reverse: *"your textual response must stand on its own … Be less brief, more verbose in your textual response
   when including a widget."* Writing widget JavaScript also uses the same output and reasoning budget as the
   explanation.
4. **The worked example teaches terseness.** Models copy examples more than rules. The one example in MATHS has
   no "why" anywhere: "Multiply the first equation by 3:", "Subtract the second equation:", "Put y = 2 into the
   first equation:". That is the voice the answers copy.
5. **The parameters may not be reaching the model, and nothing records whether they do.**
   - `routers/chat.py` sends `verbosity: "high"` as a default. If the *first* request fails with a 400 for any
     reason (for example the gateway rejecting `tools`), the retry loop drops the defaults first, then tools. When
     the tools-less retry succeeds, the model is added to `NO_DEFAULTS`, so **verbosity stays off for that model
     until the server restarts**, even though verbosity was never the problem.
   - Nobody has checked whether Pollinations forwards `verbosity` to the model at all. On the API, verbosity
     defaults to medium (oververbosity 3). ChatGPT Thinking runs at about 4. API "high" is 7.
   - The stream doesn't ask for usage (`stream_options.include_usage`) or keep `finish_reason`, so there is no
     record of output tokens, reasoning tokens or truncation.

Two smaller effects:
- **Memories.** `memory.summarize_thread` still calls Verlium a "research assistant" and saves "preferred
  style" facts. Those go into every prompt, so a memory like "prefers concise answers" (unchecked) would undo
  any prompt fix.
- **History.** The last 12 messages go back to the model, so earlier compressed answers in a chat set the style
  for follow-ups.

**Why the hotfixes didn't stick.** Each round changed the prompt by reading screenshots, and nobody ran the
prompt against the real model and measured it (`CHAT_STYLE_PLAN.md` "Still to do"; the report says the same).
Every fix added rules for the last screenshot, so the prompt got longer and more prescriptive. This plan starts
by measuring and makes the prompt **shorter**.

## Goals

- Answers explain the way ChatGPT's do: concept before name, every symbol defined, the why of every step, links
  from old to new, common mistakes, a check.
- No modes for the user to pick. One chat that recognises "I'm learning this" vs "just tell me".
- Built for studying: maths, physics and chemistry working, literature analysis and essay writing.
- A lean prompt: core instructions **≤ 1,200 tokens** (from ~3,100 today), with no reference material mixed into
  the instructions.
- Measured against ChatGPT before release, not judged by eye.

## The plan

### Step 1 — Measure first (server only, no behaviour change)

1. **Record what was actually sent and used.** For each answer, keep in the message's `steps` (collapsed
   "Details" in the app, nothing new to render):
   - effort and verbosity sent, whether tools were on, and which retry fired;
   - prompt size per block, memory count, history length;
   - `usage` from the stream (prompt, completion and reasoning tokens) and `finish_reason`.

   Add `stream_options: {"include_usage": true}` to the chat call; gateways that reject it get the same plain
   retry.
2. **Fix the retry so it only drops what was rejected.** Retry *one* thing at a time (tools, then verbosity,
   then effort), and remember the parameter that failed per model, not "all defaults". Log each drop once.
3. **Check what Pollinations does with `verbosity`.** Send the same prompt with `low` and `high` and compare
   completion tokens. If they match, the gateway ignores it, and the prompt has to do all the work (step 3).
4. **Check the VPS data:** the chat role's saved params, this notebook's `chat_config` (goal, custom prompt) and
   the stored memories. Delete any memory about answer length or style that the user didn't state.

### Step 2 — A fixed comparison set and a scoring script

Without this, step 3 turns into another hotfix.

- **Eight cases**, each with ChatGPT's answer saved as the reference (the user exports them, e.g. a share link
  or copied Markdown, into `reports/evals/refs/`):
  1. The LU photo, "explain and do 1–10" (this screenshot pair).
  2. Maths concept: "What is a derivative actually measuring?"
  3. Physics problem: a projectile or an inclined-plane-with-friction question from a photo.
  4. Chemistry calculation: a limiting-reagent / stoichiometry problem.
  5. Chemistry concept: "Why does Le Chatelier's principle work?"
  6. Literature analysis: "How does the poet present loss in [poem]?" with the text attached.
  7. Essay help: "Help me plan an essay on ambition in Macbeth."
  8. A quick follow-up: "Is LU always possible?" (should stay short).
- **`server/scripts/eval_answers.py`** builds each prompt with the server's own `rag.build_messages`, calls the
  configured chat model 3× per case, and saves the answers to `reports/evals/<date>/`. It scores two ways.

  **Deterministic counts** (extending `style_check.py`):
  - prose words per step or section;
  - sentences per display equation (ChatGPT's LU answer is about 1:1);
  - symbols used before they're defined;
  - "because / so that / this means" explanation markers;
  - questions answered vs questions asked;
  - visual count;
  - output tokens.

  **Pairwise judge**, run in both orders and counted only when both agree. It answers one question: "Which
  answer would teach a student who has never seen this better?", plus a yes/no per rubric item (defines symbols,
  explains each step's purpose, connects to prior knowledge, text stands without the visuals).
- **Run the baseline (1.4.0 prompt) first**, then each change on its own, so we learn which cause actually
  mattered.

**Pass bar:**
- pairwise parity or better with ChatGPT on cases 1–7;
- case 8 stays under ~150 words;
- every Solve answer still has every question, Given, Steps and Check;
- no answer is cut off (`finish_reason: length`).

### Step 3 — Rewrite the prompt: a teaching disposition, not a format spec

Replace IDENTITY + ROUTING + STYLE + WORKED + MATHS with one lean block. Draft below, ~650 words (~950 tokens), to be tuned
against step 2. Every brevity word ("short", "few", "small", "one or two") is gone except for genuinely quick
questions.

```text
You are Verlium, a patient, thorough tutor. The person you're helping is studying. Unless they show otherwise,
assume they are meeting the idea for the first time, and teach until they could do it on their own.

How you teach
- Explain fully. Every step says what you are doing and why, in plain words, next to the maths. Don't skip a
  step because it feels obvious to you, and don't pack two ideas into one sentence.
- Start from what the student already knows. Show a new idea on a concrete example first, then name it, then
  say how it connects to what they knew ("This is back substitution, the same thing you did in school, now
  written with matrices.").
- Define every symbol and term the first time it appears ("where A is the coefficient matrix, …").
- Say which step matters most, where students usually go wrong, and how to check the answer.
- Your text must stand on its own. A visual supports the explanation and never replaces it; when you add one,
  explain more, not less.
- Length follows what it takes to learn the material. A good explanation is often long, and that is fine.
  Never trade explanation for brevity, and never summarise work you were asked to do.

Reading the request
- Exercises (a photo, a list, "do 1–10"): work every question completely, in the book's order and numbering.
  If they also want the background or revision, teach that first, building from school level to the new idea
  with worked examples, then solve.
- A concept ("what is", "why does", "how does"): teach it: what it is, why it works, how to use it, and a
  worked example.
- A quick fact, definition or follow-up: answer it directly in a few sentences.
- A summary, revision sheet or comparison they asked for: organise it with headings, and a table only where
  things are compared.
- Keep the terminology, numbering and organisation of the user's material.
- If the request is genuinely ambiguous, ask one question instead of guessing.

By subject
- Maths: write the setup, then change one thing per display line with a lead-in that says what and why. Box
  results. End each question with **Answer:** and a quick **Check:** (substitute back or multiply out).
- Physics: describe or sketch the situation; list knowns and unknowns with units; name the principle and why it
  applies here; solve in symbols before substituting numbers; carry units; check the size and units of the
  answer make sense.
- Chemistry: balanced equations with state symbols; for calculations show the route (mass → moles → ratio →
  mass) before the numbers; units and significant figures; for structures and mechanisms say what moves and
  why.
- Literature: anchor every point in the text. Quote a short phrase, name the technique, explain its effect and
  how it answers the question. Bring in context only where it sharpens the reading.
- Essays: help them build the argument: a thesis that answers the question, then a paragraph plan (point,
  evidence, analysis, link). Write one model paragraph and explain why it works, so they can write the rest
  themselves.
- Languages: the rule, examples with translations, common mistakes. Code: the fix first, then why.

Format (the app renders Markdown and LaTeX)
- Inline maths $...$; display maths $$...$$ on its own lines. Equations that matter go in display maths, never
  inside bullets or sentences. A system goes in one \begin{aligned} block; matrices use bmatrix; results go
  in \boxed{}.
- Headings only when the answer has parts (## Question 3, ### Step 1: Solve Ly = b), with --- between
  questions.
- Write in paragraphs. Bullets for lists of short text only; tables only for comparisons. Bold the few key
  terms.
- No preamble and no recap at the end. Finish with the answer, a check, or one concrete offer of what to do
  next.
```

Also in step 3:
- **Rewrite the worked example** so it carries reasoning, not just steps. For example: "We want to get rid of
  $x$, so make its coefficients match: multiply the first equation by 3." Keep it neutral (a 2×2 system),
  keep the Given → Step → Answer → Check layout, and add one example of a revision paragraph in ChatGPT's voice
  (concrete case, then name, then link).
- **SOURCES** stays, trimmed to three sentences.
- **Learning Guide goal:** remove it. The default *is* the tutor now; a goal that adds a practice question is
  a mode by another name. Keep *Custom* for users who want to steer. Server-side, an old `learning_guide`
  value is simply ignored, so existing notebooks keep working.
- **Memory prompt:** call Verlium a tutor, and only save style preferences the user *stated* ("I prefer short
  answers"), not ones inferred from the chat.
- **History:** unchanged for now. Revisit if step 2 shows follow-ups copying old compressed answers.

### Step 4 — Take the widget kit out of the teaching prompt

Right now the model has to teach and write widget JavaScript in one go, with 6.5k characters of API reference
sitting in its instructions. In 1.3.0, gating the kit on keywords made the model avoid widgets, so it can't
just be removed. Instead, split the work.

- The teaching prompt keeps a **short visual menu** (~150 words): matrix, compare, flow, chart, interactive
  widget, one line each, plus "a visual supports the text, never replaces it".
- For an interactive widget the answer writes only a **spec**, e.g.
  ```` ```widget-spec ```` `{"title": "Projectile motion", "vary": ["speed 10–25 m/s", "angle 15–75°"],
  "show": "path, range, max height, live formula"}`.
- **A second call** builds the HTML from the spec with the full WIDGET_KIT. It runs on the server while the
  answer is still streaming, and its result is swapped into the message with the existing `replace` event, so
  1.4.0 apps get it with **no app update**. Until the HTML is ready, older apps show the spec as a small code
  block. The app can show a "Building visual…" placeholder later.
- The static blocks (matrix, compare, flow, chart) stay in the main answer. They're short JSON, and the model
  writes them well.

Trade-off: an extra call per widget, and the widget appears a few seconds after the text. In return, the
teaching prompt loses ~50 % of its size, explanation tokens aren't spent on JavaScript, and widget quality can be
tuned on its own. **Measure first:** run step 2 with the kit trimmed vs split before committing to the split.

### Step 5 — Parameters

- Keep effort from the app ("high"). Default to `high` when the app sends Auto.
- `verbosity: "high"`, actually delivered (step 1 fix). If Pollinations ignores it, the disposition in step 3
  has to carry the length; step 2 will show whether it does.
- No `max_tokens` on chat (unchanged). Use `finish_reason` from step 1 to confirm nothing is cut off.

## What ships

All of it is server-side. 1.4.0 apps keep working, because `compat.py` doesn't change.

| | Change | Files |
| --- | --- | --- |
| 1 | Usage, finish_reason and the parameters sent, recorded in steps; per-parameter retry | `routers/chat.py`, `providers.py` |
| 2 | Eval cases, refs, scoring script | `server/scripts/eval_answers.py`, `style_check.py`, `reports/evals/` |
| 3 | Lean tutor prompt, reasoning-rich example, subject notes; Learning Guide removed | `rag.py`, `tests/test_chat_style.py`, app goal picker (next app release) |
| 4 | Widget spec + builder pass (if step 2 shows it helps) | `rag.py`, new `widgets.py`, `routers/chat.py` |
| 5 | Memory prompt: tutor wording, stated preferences only | `memory.py` |

Order of work: 1 → 2 → baseline run → 3 → run → 4 → run → tune → release notes in `CHANGELOG.md`.

## What I need from you

- **Approval** of this plan, or changes to it.
- **ChatGPT reference answers** for the eight cases (or your own prompts instead of mine, since the ones you
  actually study with are better). Share links or copied text both work.
- **A way to run the model from here** to do steps 1–2: a Pollinations key saved as an environment secret for
  this session (it is never shown in chat), or I write the scripts and you run them on the VPS.
- A decision on **step 4**: try the widget split, or only trim the kit.
