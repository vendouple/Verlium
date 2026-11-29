# Prompt and pipeline techniques for worked STEM solutions, and how to test an app against a reference assistant

## Q1. Which instructions reliably produce worked-solution structure (per-problem sections, Given / Steps / Answer / Check) without over-constraining?

### Takeaway
The vendor guides agree on four points. Say plainly what the answer should contain. Give a short example of the shape you want. Explain why you want it. Phrase rules as what to do, not what to avoid. Education research backs fully worked, correct examples: across 55 studies the average effect on maths performance was g = 0.48. So "solve each question fully, step by step" is a sound teaching default, and the app does not need to hold back the answer.

### Cited Findings
- Anthropic says examples are "one of the most reliable ways" to steer format, tone and structure, and that a few good examples improve accuracy and consistency. — [Claude prompting best practices](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/claude-prompting-best-practices)
- Anthropic recommends saying what to do rather than what not to do. Its example replaces "Do not use markdown" with "Your response should be composed of smoothly flowing prose paragraphs." — [Claude prompting best practices](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/claude-prompting-best-practices)
- Anthropic says to request extra work explicitly rather than relying on the model to infer it from a vague prompt. It also says that explaining why a behaviour matters helps the model target its answer. — [Claude prompting best practices](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/claude-prompting-best-practices)
- Anthropic: the formatting style of the prompt can carry over into the response, so matching the prompt's style to the output you want helps. Removing markdown from a prompt reduces markdown in the output. — [Claude prompting best practices](https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/claude-prompting-best-practices)
- OpenAI GPT-5 guide: in the API, GPT-5 does not use Markdown by default, but a prompt line such as "Use Markdown only where semantically correct… Use \( and \) for inline math, \[ and \] for block math" reliably produces structured Markdown. — [GPT-5 prompting guide](https://developers.openai.com/cookbook/examples/gpt-5/gpt-5_prompting_guide)
- OpenAI GPT-5.2 guide: shape and length are controlled with an `<output_verbosity_spec>` block that sets a length per type of request, for example ≤2 sentences for yes/no questions and an overview plus a few bullets for complex tasks. — [GPT-5.2 prompting guide](https://developers.openai.com/cookbook/examples/gpt-5/gpt-5-2_prompting_guide)
- OpenAI's current latest-model guide (GPT-6.2 Astra) says the model is "more concise and direct by default" and advises revisiting instructions like "be concise" when migrating. It also says the final answer must be self-contained and written anew for the reader, using the user's and the sources' terminology. — [Using GPT-6.2](https://developers.openai.com/api/docs/guides/latest-model)
- Meta-analysis (Barbieri et al., 2023): worked examples have a medium effect on maths performance (g = 0.48; 43 articles, 55 studies, 181 effect sizes). Correct-only examples beat incorrect or mixed examples (β = 0.26, p = .03). — [Barbieri et al. 2023 PDF](https://www.danamillercotto.com/uploads/4/7/7/2/47725475/barbieri_et_al__2023__we_meta-analysis.pdf); [ERIC record](https://eric.ed.gov/?id=EJ1364058)
- In the same meta-analysis, adding self-explanation prompts lowered the effect compared with worked examples alone (β = −0.24, p = .04). The benefit of faded examples did not appear to depend on prior knowledge. Results on prior knowledge were mixed: three studies favoured high-prior-knowledge learners, five favoured low-prior-knowledge learners, and four found no difference. — [Barbieri et al. 2023 PDF](https://www.danamillercotto.com/uploads/4/7/7/2/47725475/barbieri_et_al__2023__we_meta-analysis.pdf)
- ChatGPT's reported (leaked, unofficial) Study Mode prompt is short, about 400 words: five numbered principles plus a tone section. It tells the model not to solve homework in the first reply and to "be brief". That is the opposite of the reference behaviour the developer wants, so the target is ChatGPT's default mode, not Study Mode. Hacker News commenters report that OpenAI removed Study Mode around April 2026. — [Study mode prompt (TheBigPromptLibrary)](https://raw.githubusercontent.com/0xeb/TheBigPromptLibrary/refs/heads/main/SystemPrompts/OpenAI/chatgpt_study_mode_07292025.md); [HN thread](https://news.ycombinator.com/item?id=47739305)
- Khan Academy's published method for prompting Khanmigo has seven steps: the ideal tutor relationship, learning-science literature, integrating the content library, prompt crafting, testing with diverse personas, safety, and iterating on user feedback. The post gives no concrete wording for math formats. — [Khan Academy blog](https://blog.khanacademy.org/khan-academys-7-step-approach-to-prompt-engineering-for-khanmigo/)

### Inferences
- Example instruction wording, written as "do this" with the reason stated:
  ```
  <worked_solutions>
  When the user shares exercises to solve (a photo, a list, "do 1–10"), the student needs to see every
  question worked so they can check their own work line by line. So:
  - Give each question its own heading: "### Question N" (use the book's numbering).
  - Start with **Given:**, copying the matrices / values from the page in display math.
  - Then numbered steps ("**Step 1: Solve Ly = b**"). In each step, say what you are doing and why,
    write it out as ordinary equations, and solve them one line at a time. No skipped algebra.
  - End with **Answer:** in display math, then a one-line **Check:** (substitute back / multiply out).
  - After all the questions, add short numbered revision sections. Start from what a high-school student
    already knows, with one small worked example each.
  Answer length follows the work: ten questions means ten full solutions.
  </worked_solutions>
  ```
- Put one short example of the target layout in the prompt: a single fully worked LU question. It is likely to fix the format better than adding more rules. Keep the example to one question, so the prompt stays short and the model sees one fixed pattern to copy.
- The meta-analysis result on self-explanation prompts suggests not ending every step with "Can you explain why?" questions. Fully worked, correct solutions are the evidence-backed default for exercise sets.
- If the app's system prompt is written as tables and headings, the model may answer in tables and headings (Anthropic's style-mirroring point). Writing the worked-solution section as prose with one example should pull the output toward the ChatGPT layout.

### Gaps
- No official public source describes ChatGPT's default-mode formatting prompt for maths. The per-question "Given → Step" layout is observed behaviour and cannot be traced to a published instruction.
- No 2024–2026 controlled study compares LLM output templates (Given/Find/Steps/Answer/Check vs. free form) on learning outcomes.

## Q2. Do citation rules, visual "kits", bottom-line-first rules and length limits in a long system prompt push the model toward overview answers?

### Takeaway
Yes. Benchmarks show that instruction following gets worse as instructions pile up, and that models favour the earliest instructions. OpenAI warns that contradictions waste GPT-5's reasoning. Khan Academy reported that very long prompts led the model to ignore parts at random. A prompt dominated by summary-first, table, flowchart and citation rules, with no worked-solution rule, will plausibly produce exactly the study-guide answer the developer sees.

### Cited Findings
- IFScale (Jaroslawicz et al., Distyl AI): instruction following degrades as instruction density rises from 10 to 500. The best model reached only 68% accuracy at 500 instructions. Reasoning models such as o3 and Gemini 2.5 Pro stay near-perfect up to about 150 or more instructions and then fall off. Models favour earlier instructions, with the bias peaking around 150–200 instructions. Failures are mostly omissions, meaning a rule is simply dropped. — [IFScale (OpenReview PDF)](https://openreview.net/pdf/0dc36c02c76de4dc2088488ca988ad79a27c6055.pdf); [HF paper page](https://huggingface.co/papers/2507.11538)
- Instruction Stacking Collapse (arXiv 2608.02639, 2026): the follow rate falls from about 0.96 with one instruction to 0.604 (Claude Sonnet 4.6), 0.433 (Gemini 2.5 Flash) and 0.201 (GPT-5-mini) with twenty stacked instructions. A "prompt compiler" that rewrites the stacked prompt in one LLM call recovers up to +11 points for weaker models and leaves stronger models largely unchanged. — [arXiv 2608.02639](https://arxiv.org/html/2608.02639v1)
- A counterpoint from Arize (2026) argues that instruction following improved by roughly an order of magnitude in one year, so older "150–200 instruction" limits may overstate the problem for frontier models. — [Arize blog](https://arize.com/blog/llm-instruction-following-benchmark-2026/)
- OpenAI: prompts with contradictory or vague instructions "can be more damaging to GPT-5 than to other models", because it spends reasoning tokens trying to reconcile them. — [GPT-5 prompting guide](https://developers.openai.com/cookbook/examples/gpt-5/gpt-5_prompting_guide)
- From Khanmigo development, as reported in Rick Hess's interview write-up: "when prompts get to be too long, the model starts randomly ignoring different parts of the instructions." — [Medium, Rick Hess](https://rickhess99.medium.com/can-an-ai-powered-tutor-produce-meaningful-results-b67d7376cb51)
- SysBench is a benchmark for how well models follow system messages, including multi-turn stability and handling of conflicting constraints. — [SysBench arXiv 2408.10943](https://arxiv.org/html/2408.10943v1)
- OpenAI recommends using GPT-5 to improve its own prompt: ask what to add to elicit a behaviour or what to remove to stop an unwanted one. — [GPT-5 prompting guide](https://developers.openai.com/cookbook/examples/gpt-5/gpt-5_prompting_guide)

### Inferences
- Rules like "lead with the bottom line", "cite attachments" and "use the visual kit" each pull toward a summary, and they add up. A worked-solution request is long by nature, so a "be concise" or response-length setting conflicts with it, which is the kind of contradiction OpenAI warns about. Dropping the length setting fits OpenAI's advice that newer models are already concise, and fits its per-request length guidance ("answer length follows the task").
- Because models favour early instructions, put the request-type routing and the worked-solution rule near the top of the prompt, and make the visual kit and citation rules conditional, for example: "only when the user asks for an overview or when a diagram helps a specific step".
- Practical step: list every rule in the current system prompt, delete the ones that conflict, and only load a mode block (worked solutions, concept explainer, quick answer) when the request needs it.

### Gaps
- No study isolates the effect of citation rules or visual-kit blocks on summary-style answers. The causal link here is inferred from general instruction-density and contradiction findings.

## Q3. How can the app tell "solve these exercises" from "explain a concept" or "quick question", and switch answer templates?

### Takeaway
OpenAI's own guidance supports giving different lengths and shapes to different request types inside one prompt, and running distinct tasks as separate turns. I found no public write-up of how ChatGPT routes homework internally. The practical design is a small classifier step, or a routing block at the top of the prompt, that selects one of a few short mode templates.

### Cited Findings
- GPT-5.2's verbosity spec defines different shapes for "simple yes/no" requests and "complex multi-step" requests within one block, which is in effect routing inside the prompt. — [GPT-5.2 prompting guide](https://developers.openai.com/cookbook/examples/gpt-5/gpt-5-2_prompting_guide)
- GPT-5 can override the global verbosity default with natural-language instructions for specific contexts. Cursor's example: low verbosity overall, high verbosity for code tools. — [GPT-5 prompting guide](https://developers.openai.com/cookbook/examples/gpt-5/gpt-5_prompting_guide)
- OpenAI saw peak performance when distinct, separable tasks were split across agent turns, one task per turn. — [GPT-5 prompting guide](https://developers.openai.com/cookbook/examples/gpt-5/gpt-5_prompting_guide)
- The verbosity API parameter maps "high" to cases like teaching. OpenAI suggests keeping prompts stable and changing the parameter rather than rewriting the prompt. — [GPT-5 New Params and Tools](https://developers.openai.com/cookbook/examples/gpt-5/gpt-5_new_params_and_tools)
- Instruction Stacking Collapse supports keeping each active instruction set small, since follow rates collapse as instructions are stacked. — [arXiv 2608.02639](https://arxiv.org/html/2608.02639v1)

### Inferences
- Suggested routing block at the top of the prompt:
  ```
  First decide what the user wants:
  - SOLVE: they shared exercises or a problem to do (photo of questions, "solve", "do 1–10", numbered tasks)
    → use <worked_solutions>.
  - EXPLAIN: they ask what something is or how it works → short explanation, small example, optional visual.
  - QUICK: a factual or yes/no question → a direct answer in a few sentences.
  - OVERVIEW: they ask for a summary or revision sheet of a chapter → summary, "what to remember" table,
    and the visual kit.
  ```
- Alternatively, run a cheap classifier call before the main call. It returns the mode, and the server injects only that mode's template. It can also set the verbosity parameter (high for SOLVE).
- A photo showing "Exercises 1–10" should default to SOLVE, not OVERVIEW. The study-guide answer the developer sees suggests the current prompt sends photos down the overview path by default.

### Gaps
- No public documentation describes how ChatGPT, Gemini or Khanmigo classify homework intents internally.

## Q4. How should the app handle images with many questions: transcribe first, solve all or ask, reasoning effort, and native vision vs injected OCR?

### Takeaway
OpenAI recommends higher reasoning effort for complex multi-step tasks and medium as the starting point. For an exercise page, transcribing each problem's given values first, then solving every question, matches the reference "Given:" layout. Injecting OCR text labelled as an "attachment" probably triggers the app's citation and grounding rules. This is an inference; I found no direct study of it.

### Cited Findings
- OpenAI: the `reasoning_effort` default is medium; "for complex, multi-step tasks, we recommend higher reasoning." — [GPT-5 prompting guide](https://developers.openai.com/cookbook/examples/gpt-5/gpt-5_prompting_guide)
- OpenAI's current model guide says to start with medium effort for new integrations. It also says to ask the model to check that it has finished the requested work, and that higher effort helps it persist through those final checks. — [Using GPT-6.2](https://developers.openai.com/api/docs/guides/latest-model)
- GPT-5.2 is described as improving multimodal understanding. — [GPT-5.2 prompting guide](https://developers.openai.com/cookbook/examples/gpt-5/gpt-5-2_prompting_guide)
- The GPT-5 persistence pattern tells the model to keep going until the request is fully resolved and to state its assumptions rather than ask for confirmation. This supports solving all ten questions rather than asking which ones. — [GPT-5 prompting guide](https://developers.openai.com/cookbook/examples/gpt-5/gpt-5_prompting_guide)
- OpenAI's image-evals cookbook uses a vision model to list all visible text exactly, then checks it against required strings. The same transcribe-and-check pattern can verify that "Given" values were read correctly. — [Image Evals cookbook](https://developers.openai.com/cookbook/examples/multimodal/image_evals)

### Inferences
- Pipeline option A, a single call: send the image directly to the flagship model with this instruction: "First, for every question on the page, copy the given matrices and vectors exactly into a Given block; then solve each." This puts transcription into the answer itself, as the reference does.
- Pipeline option B, two stages: (1) a vision call returns a structured list of problems (number, given values) as JSON; (2) the solve call receives that list plus the image. Stage 1 output can be checked against the image, and arithmetic can be checked later (see Q5).
- If OCR text is injected, label it as the user's problem text, not as a cited source ("The user's photo contains these exercises: …"). Also exempt it from citation rules. Otherwise the model treats it as reference material and cites and summarises it. This is inferred from the citation-bias issue the developer reports. It also fits the project's own rule that OCR runs only on the cheap Vision model for scanned PDFs; chat photos can go straight to the flagship model's vision.
- Default to solving every question when there are about 10 or fewer. For very long pages, solve them all but offer to go deeper on any one question at the end, rather than stopping to ask first.

### Gaps
- No 2024–2026 source directly compares native vision with injected OCR on the structure of answers to maths photos. No source gives a recommended `detail` setting for textbook-page images; the fetched pages did not cover it.

## Q5. How can the app check the arithmetic in linear-algebra steps with code or sympy?

### Takeaway
LLMs make subtle single-step arithmetic errors. Checking steps with a program is the standard remedy. For LU exercises the checks are mechanical: multiply L·U and compare with A, then substitute y and x back. These are cheap to run with sympy on the server or with the model's code tool.

### Cited Findings
- A 2026 survey of AI for mathematical reasoning notes that most LLM errors are "subtle single-step" ones and covers neuro-symbolic and verified approaches. — [arXiv 2606.08728](https://arxiv.org/html/2606.08728v4)
- Research on code-assisted LLMs for maths studies whether their intermediate reasoning is sound, not just their final answers. — [Al-Khalili et al., GEM 2025](https://aclanthology.org/anthology-files/pdf/gem/2025.gem-1.64.pdf)
- Code2Math (2026) uses code-driven exploration and verification in a multi-agent framework for maths problems. — [arXiv 2603.03202](https://arxiv.org/html/2603.03202v4)
- OpenAI's eval-driven design cookbook combines exact-match `string_check` graders with model graders. Deterministic checks work alongside LLM checks. — [Eval Driven System Design](https://developers.openai.com/cookbook/examples/partners/eval_driven_system_design/receipt_inspection)

### Inferences
- Server-side check for LU-type answers: have the model also emit a hidden JSON block per question, `{q, A, b, L, U, y, x}`. Then run sympy: `L*U == A`, `L*y == b`, `U*x == y`. On failure, re-prompt that question once with the exact mismatch. This fits the project's existing "maths checks" work (commit 348aeb5).
- Alternatively, enable the Code Interpreter tool and tell the model: "After solving each question, verify with Python (sympy) before writing the Answer; show only the result of the check as the **Check:** line."

### Gaps
- I found no benchmark that measures how much sympy verification improves correctness specifically on textbook linear-algebra exercises.

## Q6. How should an A/B harness compare the reference assistant with the app, and what are the LLM-as-judge pitfalls?

### Takeaway
Use a fixed set of photo prompts and capture the reference (ChatGPT) and app outputs. Score them with deterministic structural checks plus an LLM judge that answers pass/fail or pairwise questions against a rubric. Run pairwise comparisons in both orders, because judges have position bias and favour verbose or superficially polished answers.

### Cited Findings
- OpenAI's evaluation guide recommends "pairwise comparison or pass/fail for more reliability" when using LLM judges, and recommends combining evaluator types. — [OpenAI Evaluation best practices](https://developers.openai.com/api/docs/guides/evaluation-best-practices)
- Pairwise judging suffers from position bias, which is usually handled by judging twice, once in each order. Pairwise comparisons are also more biased toward superficial traits such as verbosity and tone. GPT-4o tended to favour responses shown first. — [arXiv 2503.03064](https://arxiv.org/html/2503.03064v2)
- A framework for quantifying LLM-judge biases, including intransitive (cyclic) pairwise preferences. — [Dubois et al. 2026, PMLR](https://raw.githubusercontent.com/mlresearch/v306/main/assets/dubois26a/dubois26a.pdf)
- OpenAI's image-evals cookbook defines rubric judges with a strict JSON schema of booleans and numeric scores, for example `instruction_following: boolean` and `layout_hierarchy: number`, with a reason field. It keeps both the judge's score and an exact-match check. — [Image Evals cookbook](https://developers.openai.com/cookbook/examples/multimodal/image_evals)
- OpenAI's DPO cookbook uses a 0–4 `score_model` grader with a pass threshold inside the Evals API. — [SFT vs DPO cookbook](https://developers.openai.com/cookbook/examples/fine_tuning_direct_preference_optimization_guide)

### Inferences
- Deterministic structural checks (regex or markdown parsing):
  - number of "Question N" headings equals the number of questions on the page;
  - each question section contains "Given" and at least two "Step" lines;
  - display math is present (`\[`, `$$`) in each section;
  - no attachment citation markers or "[source]" tokens in SOLVE mode;
  - no "Idea | What to remember" table in SOLVE mode unless it comes after the solutions;
  - the sympy check passes for every Answer.
- LLM judge, one boolean question per call, e.g. "Does every step show the equations being solved, line by line, with no skipped algebra? yes/no + reason". Also run a pairwise "Which response better matches the reference layout?" in both A/B orders. Count the result only when both orders agree, and treat disagreement as a tie.
- Give the judge the reference output as an anchor rather than asking which answer is "better" in the abstract. Penalise length only when it does not cover more questions, to offset verbosity bias.
- Freeze the inputs (the same image bytes, the same model snapshot and reasoning effort) and run each case 3 or more times, because outputs vary. Report per-rubric pass rates rather than one aggregate score.

### Gaps
- There is no public benchmark of judge reliability specifically for maths worked-solution formatting. Agreement between the judge and a human should be checked on a small labelled set (about 20–30 cases).
