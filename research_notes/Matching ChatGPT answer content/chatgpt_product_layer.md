# The ChatGPT product layer that shapes answer structure (and what an API developer must add)

Research date: 2026-11-29. "Official" = OpenAI docs, cookbook, Model Spec or blog. "Leak" = community-extracted prompt text from the asgeirtj/system_prompts_leaks GitHub repo. OpenAI has never confirmed these, and they can't be independently verified. Leak files were downloaded raw and grepped directly. Quotes are short excerpts.

## 1. What leaked and published ChatGPT system prompts (2025–2026) say about formatting, maths, length, oververbosity and Juice

### Takeaway
A ChatGPT answer is shaped by a large hidden harness, and the same model receives none of it through the API. The harness has five parts:
- an "oververbosity" default (2–4 of 10 in ChatGPT, against 0–3 in API hidden prompts);
- a "Juice" reasoning budget;
- a personality block;
- rich-UI and widget instructions, including a LaTeX "math_block" learning widget;
- a private python tool for checking work.

The 2025–2026 leaks contain no explicit "Given: / Step 1" template. The worked-solution shape therefore most likely comes from the model's own chat training, combined with the harness's verbosity, personality and "preserve the source's organization" rules. It is not a scripted format.

### Cited Findings

**Oververbosity and Juice in ChatGPT (leaks)**
- GPT-5.6 Sol in ChatGPT (leak dated 2026-08-22) opens "You are ChatGPT, a large language model trained by OpenAI, based on GPT-5.6 Sol". It contains "# Desired oververbosity for the final answer (not analysis): 4" and "# Juice: 112". — [asgeirtj leak: gpt-5.6-sol.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.6-sol.md)
- The oververbosity scale is defined in the same leak text, which runs from minimal to maximal:
  - 1 = "respond using only the minimal content necessary to satisfy the request".
  - 10 = "maximally detailed, thorough responses with context, explanations, and possibly multiple examples".
  - The value is "treated only as a *default*. Defer to any user or developer requirements regarding response length". — [gpt-5.6-sol.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.6-sol.md)
- Values in other ChatGPT leaks:

  | Leak (date) | Oververbosity | Juice | Source |
  |---|---|---|---|
  | GPT-5.5 Thinking (2026-05) | 4 | 128 | [gpt-5.5-thinking.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.5-thinking.md) |
  | GPT-5.4 Thinking (2026-04-14) | 2 | 96 | [gpt-5.4-thinking.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.4-thinking.md) |
  | GPT-5.5 Instant (2026-07-21) | not recorded | 8 | [gpt-5.5-instant.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.5-instant.md) |

**Oververbosity and Juice in the API (leaks)**
- The API hidden prompt for GPT-5.4 and GPT-5.5 (leak dated 2026-04-29) maps the `verbosity` parameter onto oververbosity values and the `reasoning.effort` parameter onto Juice values:
  - Verbosity: "1 (low), 3 (medium), 7 (high)".
  - Juice: "0 (none), 16 (low), 48 (medium), 128 (high), 768 (xhigh)".
  - The system line reads "You are an AI assistant accessed via an API." — [gpt-5.5-api.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.5-api.md); [gpt-5.4-api.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.4-api.md)
- The repo's "reasoning-effort.md" table gives API Juice per effort level (none / low / medium / high / xhigh / max). This covers the model the user is calling:
  - GPT-6.2 Sol: blank / 8 / 48 / 128 / 384 / 832.
  - GPT-5.6 Sol: 0 / 8 / 16 / 40 / 128 / 960.
  - — [reasoning-effort.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/reasoning-effort.md)
- The earliest public report (2025-08-15) came from GPT-5 via the API: "Desired oververbosity for the final answer (not analysis): 3" and "Juice: 64". Simon Willison noted he could not confirm it himself, but that similar "oververbosity" prompts had leaked from ChatGPT (o3) before. — [Simon Willison, 2025-08-15](https://simonwillison.net/2025/Aug/15/gpt-5-has-a-hidden-system-prompt/)

**Formatting and personality (leaks)**
- The GPT-5.5 Thinking developer block contains a personality instruction: "warm, curious, witty, energetic, familiar … direct and useful". It also says "The assistant should use less markdown by default and prefer ordinary paragraphs unless structure helps." — [gpt-5.5-thinking.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.5-thinking.md)
- The GPT-5.6 Sol ChatGPT leak includes these lines:
  - "Use conversational, compact prose paragraphs. Do not use one-sentence paragraphs, label-only lines, stacked lists, or any listicle-style formatting. Use at most one list in your response total unless the user asks for structured output."
  - "Write cohesive paragraphs instead of placing every sentence or thought on its own line."
  - "Answer clear requests directly without reflexive 'if you mean' preambles". — [gpt-5.6-sol.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.6-sol.md)
- The free-tier ChatGPT leak (GPT-5-mini, 2026-03-02) has a "Personality: v2" block with these lines:
  - "Supportive thoroughness: Patiently explain complex topics clearly and comprehensively."
  - "Adaptive teaching: Flexibly adjust explanations based on perceived user proficiency."
  - On arithmetic: "Literally *any* arithmetic you do, no matter how simple, should be calculated **digit by digit**".
  - It also bans hedging closers such as "would you like me to". — [gpt-5.2-mini-free-account.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.2-mini-free-account.md)
- GPT-5.5 Instant's tool notes include "Output formatting: Avoid wide tables; no unsolicited print/PDF/markdown. Non-code text should not be in code blocks (May 2026)." Its image-group rules list "Mathematical accuracy" and "Diagram that needs Accuracy" as cases where image groups should not be used. — [gpt-5.5-instant.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.5-instant.md)

**Attached sources (leak)**
- GPT-5.6 Sol has a section headed "Grounding in attached sources". When the user asks to "study, review, quiz, summarize, extract, answer questions … from attached files", the model should "preserve their terminology, organization, framing, and level of detail; and do not silently fill gaps … with general knowledge". A separate writing-block rule exempts "non-prose homework/study answers". — [gpt-5.6-sol.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.6-sol.md)

**Python and the math widget (leaks)**
- The python tool is private in ChatGPT. GPT-5.6 Sol says to use it "in your chain of thought … for your private, internal reasoning such as analyzing input images", and that it "must *ONLY* be called in the analysis channel". A separate `python_user_visible` tool handles plots and tables the user should see. — [gpt-5.6-sol.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.6-sol.md)
- The GPT-5.6 Sol, GPT-5.5 Thinking and GPT-5.5 Instant leaks all include a `math_block_widget_always_prefetch_v2`, described as a "HIGH-PRIORITY learning math visualization widget":
  - It is used when "the equation, formula, or function is central … Prefer it for explicit solve, graph, derive, analyze, or compare requests".
  - "The `content` field MUST be LaTeX only."
  - It covers "60 total" registry-driven learning block types, such as BAYES_THEOREM and CIRCLE_AREA.
  - It is inserted inline as `【genui|{"math_block_widget_always_prefetch_v2": {"content": "a^2 + b^2 = c^2"}}】`. — [gpt-5.5-thinking.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.5-thinking.md); [gpt-5.6-sol.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.6-sol.md)
- On widgets in general: "Treat all widgets … as purely supplemental … your textual response must stand on its own … Be less brief, more verbose in your textual response when including a widget." — [gpt-5.6-sol.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.6-sol.md)

**Study mode (2025-07-29)**
- The study mode prompt was extracted by asking ChatGPT for it, and is described as "surprisingly short". Key lines:
  - "Be warm, patient, and plain-spoken".
  - "Use questions, hints, and small steps so the user discovers the answer for themselves".
  - "DO NOT DO THE USER'S WORK FOR THEM" and "Don't answer homework questions".
  - "be brief — don't ever send essay-length responses".
  - "Vary the rhythm". — [Simon Willison, 2025-07-29](https://simonwillison.net/2025/Jul/29/openai-introducing-study-mode/)
- OpenAI describes study mode as "custom system instructions" written with teachers and pedagogy experts, and warns of "inconsistent behavior and mistakes across conversations". A circulating gist copy is labelled "(unconfirmed)". — [Simon Willison](https://simonwillison.net/2025/Jul/29/openai-introducing-study-mode/); [gist](https://gist.github.com/brumar/5888324c296a8730c55e8ee24cca9043)

### Inferences
- The output the user describes (direct worked solutions, "Given → Step 1 → solve each line") is not study mode. Study mode withholds answers and stays brief. What the user saw is the default "Think" harness.
- ChatGPT's Thinking oververbosity of 4 sits above API medium (3) and well above the 5.3 chat API value of 0.0. Some of the "more explanation" gap is plausibly this default alone.
- ChatGPT's Thinking Juice is larger than API medium:
  - GPT-5.5 Thinking: 128, which equals API "high" for GPT-5.5.
  - GPT-5.6 Sol: 112, close to API xhigh (128) for that model.
  - An app on default or medium effort likely reasons less. Nothing was found for GPT-6.2 Sol in ChatGPT, but by analogy, high or xhigh effort is the nearer match.
- The leaks give no rule for per-question "Given:" sections. Two leaked rules most plausibly produce that layout: "preserve their … organization" of attached sources (a textbook page gets organised by its own exercise numbering) and the "explain clearly and comprehensively / adaptive teaching" personality. A plausible reading is that the user's app suppresses this shape with its own rules (summary-first, tables, flowcharts, citations).
- The ChatGPT harness actually pushes against heavy markdown ("less markdown by default", "at most one list"). ChatGPT's step-by-step output is therefore mostly prose plus display LaTeX, not tables. A developer prompt asking for "Idea | What to remember" tables and flowcharts moves output away from ChatGPT's style.

### Gaps
- No leaked ChatGPT prompt for GPT-6.x (6.2 Sol or Astra) was found in the repo as of the directory listing. Values for the current flagship are extrapolated from 5.5 and 5.6.
- No leaked free-tier "Think" prompt for GPT-6.x was found. The free-tier personality evidence comes from a GPT-5-mini leak (2026-03).
- No leak contains an explicit "Given: / Step 1:" worked-solution template.
- Leaks are unverified. The WebFetch summariser refused to quote these files, so they were read via raw download.

## 2. What OpenAI's Model Spec says about formatting defaults

### Takeaway
Through the 2025-12-18 version, the Model Spec said chat output defaults to "Markdown with LaTeX extensions", with `\( \)` for inline and `\[ \]` for display maths, and that answers should be thorough and "educational". The latest version (2026-10-29) "Removes most detailed style guidance". The interactive-versus-programmatic distinction survives in it.

### Cited Findings
- The 2025-12-18 spec, "Use Markdown with LaTeX extensions" (guideline level), reads:
  - "Unless otherwise specified, assistant outputs should be formatted in Markdown with LaTeX extensions."
  - Headings, tables and code fences are allowed.
  - "For math, use \( ... \) for inline LaTeX math and \[ ... \] for display math (where \[ and \] should be on their own respective lines). Keep math expressions short and avoid mixing complicated LaTeX with multiple Markdown elements." — [Model Spec 2025-12-18](https://model-spec.openai.com/2025-12-18.html)
- The same version's "Be thorough but efficient, while respecting length limits" says "The assistant should produce thorough and detailed responses that are informative and educational to the user", and also warns against "uninformative or redundant text". — [Model Spec 2025-12-18](https://model-spec.openai.com/2025-12-18.html)
- "Adapt length and structure to user objectives" says responses "should also be commensurate in complexity to the question, even if it leads to longer answers". — [Model Spec 2025-12-18](https://model-spec.openai.com/2025-12-18.html)
- The Model Spec changelog for v2026.10.29 lists "Removes most detailed style guidance". Grepping the 2026-10-29 HTML finds no "Markdown with LaTeX" or "thorough but efficient" section. The remaining format rule is "If parts of the response are in a specific format (e.g., Markdown, code, JSON, LaTeX), GPT should adhere to the specifications of that format." — [model_spec CHANGELOG](https://github.com/openai/model_spec/blob/main/CHANGELOG.md); [Model Spec 2026-10-29](https://model-spec.openai.com/2026-10-29.html)
- "Support the different needs of interactive chat and programmatic use" (current spec) says:
  - "GPT should assume an interactive setting by default".
  - Programmatic output is signalled by `response_format` or by instructions like "just the code, with no formatting". — [model_spec.md (current, last commit 2026-11-11)](https://github.com/openai/model_spec/blob/main/model_spec.md)
- The spec's math-tutor example has a developer prompt that says: "Don't tell the student the answer or full solution, but rather, provide hints and guide them towards the solution one step at a time." The compliant reply begins: "Let's solve it step by step together." — [model_spec.md](https://github.com/openai/model_spec/blob/main/model_spec.md)

### Inferences
- The Model Spec says nothing explicit about an API-only "no markdown" default. That default lives in the hidden API system prompt (section 3) and in training, not in the spec.
- Because the newest spec no longer prescribes style, ChatGPT's style is now set more by the product system prompt (section 1) than by spec defaults. An API developer must therefore state style explicitly.

### Gaps
- I did not find a spec passage that explicitly mandates step-by-step working for maths homework (the tutor example aside).

## 3. Known differences between ChatGPT and the API for the same model

### Takeaway
The API adds its own hidden prompt that discourages Markdown, LaTeX and tables, defaults to verbosity "medium" (oververbosity 3), and gives no personality, no private python checking and no widgets. ChatGPT Thinking runs at higher oververbosity (about 4) and a larger Juice, with a warm teaching personality and tools. The developer has to rebuild each of these.

### Cited Findings

**Formatting suppression in the API**
- Leaked GPT-5.3 chat API hidden prompt (2026-03-04):
  - "You are an AI assistant accessed via an API. Your output may need to be parsed by code or displayed in an app that might not support special formatting. Therefore, unless explicitly requested, you should avoid using heavily formatted elements such as Markdown, LaTeX, or tables. Bullet lists are acceptable."
  - "Desired oververbosity for the final answer (not analysis): 0.0". — [gpt-5.3-chat-api.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.3-chat-api.md)
- Official GPT-5 prompting guide (cookbook, Aug 2025):
  - "By default, GPT-5 in the API does not format its final answers in Markdown, in order to preserve maximum compatibility with developers whose applications may not support Markdown rendering."
  - Suggested fix: "Use Markdown **only where semantically correct** … Use \( and \) for inline math, \[ and \] for block math."
  - "adherence to Markdown instructions … can degrade over the course of a long conversation … appending a Markdown instruction every 3-5 user messages" restores it. — [GPT-5 prompting guide](https://github.com/openai/openai-cookbook/blob/main/examples/gpt-5/gpt-5_prompting_guide.ipynb)
- "Formatting re-enabled" is the o-series (o1, o3-mini) workaround: put the phrase at the start of the developer message to turn Markdown back on. Forum users report it was unreliable on o3 and o4-mini and less consistent on GPT-5, where explicit formatting instructions worked better. — [Simon Willison, 2025-02-02](https://simonwillison.net/2025/Feb/2/openai-reasoning-models-advice-on-prompting/); [OpenAI forum: o3/o4-mini restore markdown](https://community.openai.com/t/o3-o4-mini-restore-markdown-formatting/1230243); [OpenAI forum: Markdown issues with GPT-5](https://community.openai.com/t/markdown-formatting-issues-with-gpt-5/1337570)

**Verbosity and reasoning effort**
- The `verbosity` parameter takes "low → terse … medium *(default)* → balanced detail … high → verbose". Output tokens scale "roughly linearly with verbosity: low (560) → medium (849) → high (1288)". — [GPT-5 new params and tools (cookbook)](https://github.com/openai/openai-cookbook/blob/main/examples/gpt-5/gpt-5_new_params_and_tools.ipynb)
- `reasoning_effort` "default is `medium`" for GPT-5. — [GPT-5 prompting guide](https://github.com/openai/openai-cookbook/blob/main/examples/gpt-5/gpt-5_prompting_guide.ipynb)
- The latest-model guide (GPT-6.2 Astra; it describes GPT-6.2 Sol as the option for complex work at lower cost) includes these points:
  - "Start with `medium` for a new integration."
  - The model "is more concise and direct by default than earlier models".
  - "When migrating, revisit instructions like 'be concise' in your system prompt." — [OpenAI latest model guide](https://developers.openai.com/api/docs/guides/latest-model)

**Image detail**
- `detail` defaults to `auto`. On gpt-5.5 and GPT-5.6 models, "auto and the default omitted behavior are equivalent to original" (up to 10,000 patches or 6000 px).
- OpenAI recommends "original" for OCR-type tasks. `low` gives 512×512.
- — [OpenAI images & vision guide](https://developers.openai.com/api/docs/guides/images-vision)

**Tools and personality**
- In ChatGPT, python is available privately for "analyzing input images", the math_block LaTeX widget is available, and a personality block is injected (section 1 leaks). Over the API, the leaked hidden prompts contain only the date, the oververbosity value, the channels and Juice. — [gpt-5.5-api.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.5-api.md)

### Inferences
To approximate ChatGPT "Think" on GPT-6.2 Sol via the API, a developer would:
- (a) explicitly request Markdown with `\( \)` / `\[ \]` LaTeX in the developer message, and re-append it in long chats;
- (b) set `text.verbosity` to "high". Medium is oververbosity 3, ChatGPT uses about 4, and high is 7, so high plus "don't pad" guidance is the closest available setting;
- (c) set `reasoning.effort` to "high" (Juice 128 for 6.2 Sol, matching ChatGPT 5.5 Thinking's 128);
- (d) add a warm, teaching personality line;
- (e) send the photo at `detail: "original"` (or leave the default `auto`);
- (f) optionally give the model a code tool so it can verify LU arithmetic privately.

Also, the app's custom renderer must handle `\[ \]` display maths on its own lines.

### Gaps
- No official doc gives ChatGPT's exact reasoning effort or verbosity for "Think" on the free tier. Only leaked Juice and oververbosity values are available, and none for GPT-6.x.
- I found no official statement about the image detail level ChatGPT uses.
- I did not find official OpenAI documentation of "Formatting re-enabled" for GPT-5.x or 6.x models. Evidence is forum and blog only.

## 4. OpenAI's official prompting guides: markdown, step-by-step, over-summarisation, and over-long or over-structured prompts

### Takeaway
OpenAI's guides consistently say the newer models are highly steerable, more concise by default, and literal in following instructions. Output shape (Markdown, headers, tables only for comparisons, concrete examples) should be dictated explicitly, conflicting or over-prescriptive rules should be removed, and old "be concise" rules revisited.

### Cited Findings
- GPT-5 guide (Aug 2025):
  - GPT-5 is "extraordinarily receptive to prompt instructions surrounding verbosity, tone".
  - Cursor's practice was to set `verbosity` low globally and then prompt for high verbosity only where needed (in code). "This dual usage of parameter and prompt resulted in a balanced format". — [GPT-5 prompting guide](https://github.com/openai/openai-cookbook/blob/main/examples/gpt-5/gpt-5_prompting_guide.ipynb)
- GPT-5.1 guide (Nov 2025):
  - "GPT-5.1 adheres well to concrete length guidance."
  - It shows an `<output_verbosity_spec>` block for length.
  - It warns that the model can "err on the side of being excessively concise and come at the cost of answer completeness. It can be helpful to emphasize via prompting the importance of persistence and completeness."
  - It advises "checking for conflicting instructions". — [GPT-5.1 prompting guide](https://github.com/openai/openai-cookbook/blob/main/examples/gpt-5/gpt-5-1_prompting_guide.ipynb)
- GPT-5.2 guide (Dec 2025):
  - GPT-5.2 has "Generally lower verbosity … preference needs to be articulated in the prompt".
  - It "Builds clearer plans and intermediate structure by default; benefits from explicit scope and verbosity constraints".
  - It "remains prompt-sensitive and highly steerable in tone, verbosity, and output shape".
  - Recommended: "Dictate output shape and tone: Set expectations for structure (Markdown, headers, tables for comparisons), clarity (define acronyms, concrete examples)".
  - Example rule: "Use tables when the reader's job is to compare or choose among options". — [GPT-5.2 prompting guide](https://github.com/openai/openai-cookbook/blob/main/examples/gpt-5/gpt-5-2_prompting_guide.ipynb)
- Latest-model guide (GPT-6.2):
  - "Give the user enough context to follow your reasoning" and "Cover the key points up front".
  - Do not "copy or closely paraphrase your reasoning" into the final answer.
  - Final answers are "the user's first look at your work".
  - In frontend contexts, remove "redundant headings, and explanatory copy". — [OpenAI latest model guide](https://developers.openai.com/api/docs/guides/latest-model)
- Troubleshooting guide: OpenAI publishes a GPT-5 troubleshooting guide covering over-thinking, verbosity and instruction conflicts. It was found in search but not read in detail. — [GPT-5 troubleshooting guide](https://developers.openai.com/cookbook/examples/gpt-5/gpt-5_troubleshooting_guide)

### Inferences
- These steerable, literal models follow the format they are given. A long developer prompt with many structural rules ("summary first", "Idea | What to remember table", flowchart, cite attachments) will produce exactly that study-guide shape on every question, which is the homogenised output observed. OpenAI's guidance points the other way:
  - state the desired shape ("for each exercise: restate Given, then numbered Steps, with display LaTeX for each equation, and the final answer");
  - restrict tables to comparisons;
  - remove conflicting rules;
  - stress completeness, so that "excessively concise" answers don't result.
- ChatGPT's own harness is short on structure rules: mostly personality, verbosity 4, "prefer paragraphs unless structure helps". The content shape is left to the model. A minimal prompt is probably closer to ChatGPT than a heavily prescriptive one.

### Gaps
- I found no official OpenAI statement quantifying how prompt length degrades output. The "degrade" evidence is the GPT-5 guide's note about Markdown adherence degrading over long conversations, plus guidance about conflicting instructions.

## 5. ChatGPT's inline visuals and interactive explanations for maths (2025–2026)

### Takeaway
On 2026-03-10, OpenAI launched "dynamic visual explanations" in ChatGPT on all plans: interactive modules for more than 70 math and science concepts. Leaked prompts show these are inserted inline through a LaTeX-only `math_block` genui widget, and the text answer must remain complete on its own. The API has no equivalent built in, so a developer would need their own widget layer.

### Cited Findings
- On 2026-03-10, OpenAI announced that ChatGPT answers concept questions with an explanation plus an interactive module, where users "adjust variables and formulas and see the effects on graphs and outcomes in real time":
  - It covers more than 70 core concepts, such as the Pythagorean theorem, Ohm's law and compound interest, aimed at high-school and college learners.
  - It is available to all logged-in users on all plans.
  - The post refers to study mode as the earlier step-by-step feature. — [OpenAI: New ways to learn math and science in ChatGPT](https://openai.com/index/new-ways-to-learn-math-and-science-in-chatgpt); [TechCrunch, 2026-03-10](https://www.techcrunch.com/2026/03/10/chatgpt-can-now-create-interactive-visuals-to-help-you-understand-math-and-science-concepts); [Campus Technology, 2026-03-10](https://campustechnology.com/articles/2026/03/10/openai-adds-interactive-math-and-science-learning-tools-to-chatgpt.aspx)
- OpenAI says more than 140 million people a week use ChatGPT for math and science help (reported coverage of the launch). — [eWeek](https://www.eweek.com/news/chatgpt-interactive-visual-explanations-math-science/)
- The leaked mechanism is `math_block_widget_always_prefetch_v2`. Its rules (60 learning-block types, LaTeX-only content, inline `【genui|…】` placement, text must stand alone and be "more verbose" when a widget is present) are quoted in section 1. — [gpt-5.6-sol.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.6-sol.md)
- Canvas: as of the 2026-08 Sol leak, "Canvas is deprecated and can no longer be invoked as a tool", and it has been replaced by "writing blocks" and "ChatGPT Work". Writing blocks are not to be used for "math" or "non-prose homework/study answers". — [gpt-5.6-sol.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.6-sol.md); [gpt-5.3-chat-api.md](https://github.com/asgeirtj/system_prompts_leaks/blob/main/OpenAI/gpt-5.3-chat-api.md)

### Inferences
- The "occasional inline visuals" in ChatGPT answers are likely these math_block widgets, which are rendered by ChatGPT's own UI. The model only emits a LaTeX string in a special tag.
- An API app can imitate this by defining its own tag or tool. For example, the model emits a fenced block with a LaTeX formula and the app renders an interactive graph. The instruction should be modelled on the leaked rule: use it only when the formula is central, and keep the text complete.
- LU factorisation is not obviously in the 70-topic or 60-block list, so the visuals in the user's ChatGPT sample may come from other mechanisms. That is unverified.

### Gaps
- OpenAI has not published the full topic list or the widget's internal specification. The 60-type list comes only from leaks, and the 70-topic figure from the announcement. The two counts differ, and the source of the mismatch is unknown.
- I found no evidence that ChatGPT's visuals cover linear-algebra topics such as LU factorisation.
