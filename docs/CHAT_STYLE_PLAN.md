# Chat style plan: answers that read like ChatGPT's

This is phase 2 of the redesign, after the planner (see `HANDOFF.md`). The goal is a chat that works as a
learning assistant. The app itself keeps its Google look (Google Sans Flex, Material colours, the
NotebookLM layout). Only the inside of a chat answer follows ChatGPT's layout and pacing.

The user finds ChatGPT's answers much easier to learn from than Gemini's or Claude's. The evidence is the
same LU-factorisation homework asked of all three, plus ChatGPT answers on projectile motion and a Chinese
measure-word exercise. Reference screenshots are in `docs/ui/chat-style-refs/`.

## What makes ChatGPT's answers easy to read

Measured in the LU answer: **272 display equations, 186 short paragraphs and only 3 bullet lists.** Almost
every line is either one short sentence or one equation, alternating.

- **One step per line.** A short lead-in on its own line ("Multiplying gives", "Substitute into the second
  equation:", "Therefore,"), then one centred equation. Each change to the equation gets its own display
  line. Never a chain of ⟹ on one line, never maths inside bullets.
- **Setup first, then algebra.** Write the matrix form, then "Multiplying gives" the equations. A system
  shown together is one block aligned on "=". A diagram comes at the step it explains, before the formulas.
- **Boxes mark what matters.** Every solved intermediate result, the final answer and any derived key
  formula are in `\boxed{}`.
- **Quiet hierarchy.** `## Exercise 1`, then `### Step 1: Forward substitution`, then a one-line "Solve
  Ly = b.". A divider (`---`) between questions. Headings are only slightly larger than body text; weight
  and space above do the work.
- **Bullets only for short text.** Summaries go in tables (e.g. "Questions | What you need to do",
  "Recommended revision order", a vocab table).
- **Languages use the same pacing.** Each item: a bold label with the hanzi, an italic pinyin line, and a
  plain English line, each on its own line, with a gap between items and a summary table at the end.
- **How it talks.** Plain short sentences, no filler. If the request is ambiguous it asks one short
  question ("Which exercise, 1–12?"). It ends with one concrete offer of what to do next.
- **Revision framing only on request.** "High-school revision" and "New concept" sections appeared because
  the user asked for them. They are not part of the default style.
- **It checks its maths.** In the LU chat it ran Python on all 10 answers before writing.

Gemini put the working in nested bullets with long ⟹ chains that wrap mid-equation, had no visuals and
barely visible headings. Claude was correct but compressed into short bullet lists with no overview,
visuals or step labels: an answer key, not a lesson.

## Measured layout (ChatGPT, desktop, dark)

| | ChatGPT | Verlium today |
| --- | --- | --- |
| Text column | 768 px | 760 px (same) |
| Body | 16 px / 26 px line height | 17 / 24 |
| Paragraph gap | 8 px | 8 px |
| H1 / H2 / H3 | 20 / 18 / 16 px, weight 600; H2 16 px above, H3 24 px above | 24 / 21 / 18 px, little space above |
| Display maths | ~1.21× body (19.4 px), 16 px above and below | ~1.4×, 14 px |
| Inline maths | ~1.06× body | 1.05× |
| Tables | no vertical or outer borders; 14 px text; header weight 600; cell padding 8 px 8 px 8 px 0; rows split by a 5 % white hairline | full grid |
| Cards | background one step lighter than the page (#212121 on #0e0e0e), 16 px radius, hairline border (white 15 %), 16 px padding | none |
| Line breaks | a single newline is kept | joined into one line |

## Visuals

ChatGPT builds answers from a small set of pieces: card (Box), side-by-side Grid, Label, Divider, Math,
Table and a radio quiz. Seen in the LU answer:

1. Compare cards: lower vs upper triangular matrix, cells tinted (green for L, blue for U), zeros grey,
   caption underneath.
2. Direction cards: forward vs back substitution with a coloured arrow and the solve order (y₁ → y₂ → y₃).
3. Flow diagram: boxes joined by ↓ from the original problem to the final answer.
4. Legend card: which cells of L are multipliers and which are the 1s on the diagonal.
5. Annotated matrix: pivot in green, entries to eliminate in red, labelled with brackets.
6. Pivot map: "P" and "×" grids for columns 1 → 2 → 3.
7. Step-through "Building L and U": both matrices, "Step 1 of 4", Previous / Next, progress bar; each step
   changes cells and shows the row operation and one sentence.
8. Quiz: five multiple-choice questions, "0/5 answered", reset.
9. Projectile answer: an SVG diagram (velocity vector, θ, v cos θ and v sin θ in the same blue as the text
   labels, the dashed trajectory) at Step 1.

ChatGPT also has ready-made interactive modules for 70+ maths and science topics (released March 2026):
sliders update the solved values and the drawing live, and the formula is shown with the current values
filled in (e.g. the lens equation with "v ≈ 28, m ≈ −1").

## The plan

### A. How the model writes (`server/verlium/rag.py`)

- Replace the maths rule at `VISUALS` (it currently asks for one `aligned` block with all steps, the
  opposite of this style) with the rules above.
- Add three short worked examples (an equation solve, a derivation, a Chinese exercise). Models copy
  examples more reliably than rules, especially smaller ones.
- Add: ask one short question when the request is ambiguous; end with one concrete next-step offer;
  revision sections only when asked.

### B. How the app lays out text (`app/lib/widgets/markdown.dart`, `rich_content.dart`)

- Match the measured table: body 16/26, heading sizes and space above, display maths size and gaps,
  borderless tables with row hairlines, a faint `---` divider with room around it, kept single line breaks.
- Keep Google Sans Flex and the theme colours.

### C. Visuals in one card style

- **Static, drawn natively** (fast, no webview, works on Android with many visuals per answer): `compare`
  cards, `matrix` (tinted cells, brackets, side arrow, legend, caption), `flow`, and SVG diagrams.
- **Interactive** stays in the `widget` webview, with a built-in kit so every widget shares the card look
  and the model writes less code: card header (title, plus status such as "Step 1 of 4" or "0/5
  answered"), slider rows with live values, Previous / Next with a progress bar, quiz with reset,
  play/pause for simulations, and plot helpers for axes, curves and vectors.
- **Sliders whenever a number changes the picture**: speed and angle redraw the projectile path and
  update range and maximum height; a draggable point moves a tangent; an n slider changes a Riemann sum.
  Show the formula with live values substituted.
- Load webviews only when scrolled into view.
- To collect more references, ask ChatGPT for simulations (the user allows using their ChatGPT in Edge in
  a new chat for this).

### D. Check the maths before answering

A small sandboxed Python (sympy) tool on the server that the model can call. Needs tool calling (plan
step 2, chat actions). Keep tight memory and time limits on the 1 GB VPS.

### E. Compare against ChatGPT

- Golden tests for the three reference answers (LU, projectile, Chinese).
- Ask Verlium the same three questions and compare side by side with the screenshots.
- A small output check that flags maths in bullets, ⟹ chains and a missing boxed final answer.

## Status (2026-11-29)

| Step | State |
| --- | --- |
| A. Prompt | Done: `STYLE`, `MATHS` (with a pacing example), `VISUALS` and `WIDGET_KIT` in `server/verlium/rag.py` |
| B. Text layout | Done: `markdown.dart` and `rich_content.dart` follow the measured table: 16/26 body, 20/18/16 headings, display maths 1.21× with room around it, borderless tables, `---` dividers, single line breaks kept |
| C. Static visuals | Done, drawn natively in `app/lib/widgets/answer_visuals.dart`: ```` ```matrix ```` (tinted cells, brackets, row notes, legend), ```` ```compare ```` (equal-height cards side by side, stacked on phones), ```` ```flow ```` |
| C. Interactive kit | Done: `app/lib/widgets/widget_kit.dart` gives widgets `V.plot`, `V.slider`, `V.choice`, `V.stats`, `V.formula`, `V.caption`, `V.legend`, `V.play` (real-time loop with a hold at the end, like ChatGPT's projectile), `V.stepper`, `V.quiz`. Styled from `docs/ui/chat-style-refs/INTERACTIVE_NOTES.md`. Webviews load only when scrolled near the screen; the card header shows the widget's status ("Step 2 of 4", "1/5 answered") |
| D. Maths check | Done: `server/verlium/mathcheck.py`, a `check_maths` tool (SymPy) the chat model can call up to 3 times per answer. Expressions are validated, every name becomes a symbol or an allowed function, and it runs in a separate process with CPU, memory and time limits. Models that reject tools are retried without them. Shown in the answer's steps as "Checked the maths" |
| E. Comparison | Partly: `server/verlium/style_check.py` flags maths in bullets, chained steps and a missing boxed answer; `app/test/chat_style_test.dart` lays out a sample LU answer at desktop and phone widths and, with `VERLIUM_SHOTS=1 flutter test test/chat_style_test.dart --update-goldens`, saves screenshots to `app/test/shots/` (not committed) |

### Content pass (1.2.0)

Real use showed the styling matched but the content didn't: the same model gave a study-guide overview
(summary, "Idea | What to remember" table, flowchart, "(Attachment 1)" citations) where ChatGPT worked
each question ("Question 1 → Given: → Step 1: Solve Ly = b → ordinary equations"). The causes and the plan
are in `reports/Matching ChatGPT answer content.md`. Changes:

- The prompt now makes Verlium a tutor that silently picks the answer shape: Solve, Explain, Quick or
  Overview, and matches the subject (maths, essays, languages, code, concepts). There is no study mode;
  Learning Guide only adds a practice question at the end.
- A `WORKED` block and one neutral worked example (a 2×2 system) set the Question / Given / Steps /
  Answer / Check layout. The LU examples the model used to copy are gone.
- Citations only for excerpts actually used; attached photos are never cited. The question comes before
  the excerpts. Tables only for comparisons.
- The widget kit is only sent when the question asks for something interactive or visual.
- Response length is removed. Chat calls send no `max_tokens`, and default to `reasoning_effort` and
  `verbosity` "high" (dropped automatically for models or gateways that reject them).
- Images go to the model at 2048 px, quality 92. Table columns flex so cells wrap.

### Still to do

- Ask Verlium the LU, projectile and Chinese questions once the server is on the VPS, compare with the
  screenshots in `docs/ui/chat-style-refs/`, and tune the prompt (smaller models may need fewer rules).
  Run the A/B check in the report against ChatGPT, including a non-maths question.
- Check on the VPS: the chat role's saved params, this notebook's `chat_config`, and stored memories,
  which go into every prompt and may still carry the old style.
- Check which configured chat models accept tools; `NO_TOOLS` remembers the ones that don't until restart.
- A light-theme pass of ChatGPT's interactive blocks and a short video of the projectile animation would
  help refine the kit.


### 1.3.0

- The widget kit is always in the prompt. Gating it on keywords made the model treat visuals as "only when
  necessary" (visible in its reasoning). `VISUALS` now asks for a visual whenever an idea has a shape, a process,
  a comparison or a quantity that can vary, and prefers an interactive widget when anything can vary.
- The Explain shape follows the observed ChatGPT order (`docs/ui/chat-style-refs/INTERACTIVE_NOTES.md`): direct
  answer, the visual, then how and why it works, boxed key formula, one example, a **Key idea** line.
- Still to check against ChatGPT on the VPS: the same Explain prompts side by side, and whether widgets now
  appear too often in Solve answers.
