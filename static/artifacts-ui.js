import { $, $$, escapeHtml, formatDate, markdown, toast, confirmDialog, promptDialog, openPopupMenu, popupMenuOpen } from "./dom.js";
import { api, jsonPatch, jsonPost } from "./api.js";
import { state } from "./state.js";
import { addResourceTab, removeResourceTab } from "./workspace.js";

const LABELS = { study_guide: "Study guide", quiz: "Practice quiz", flashcards: "Flashcards",
  slide_deck: "Slide deck", image: "Infographic" };
const TERMINAL = new Set(["succeeded", "failed", "interrupted", "cancelled"]);
const defaults = {
  study_guide: { goal: "learn", depth: "standard", visuals: false, visual_count: 2 },
  quiz: { difficulty: "medium", count: "standard", question_types: ["multiple_choice", "short_answer"] },
  flashcards: { difficulty: "medium", count: "standard", visuals: false },
  slide_deck: { language: "auto", length: "default", theme: "chalk", visuals: false, visual_count: 2 },
  image: { orientation: "landscape", visual_style: "auto", detail: "standard" },
};
const suggestions = {
  study_guide: [["Exam review", "Build an exam-focused guide that connects the main definitions, formulas, worked examples, and common mistakes."], ["Teach from basics", "Explain the topic from first principles, then build toward the most difficult ideas in the selected sources."]],
  quiz: [["Check understanding", "Test conceptual understanding and application, with a balanced progression from direct recall to transfer."], ["Find weak spots", "Create diagnostic questions around likely misconceptions and explain each answer after submission."]],
  flashcards: [["Key ideas", "Put a precise concept or question on the front and a concise answer with explanation on the back."], ["Applications", "Place a real-world application on the front and the corresponding principle or formula on the back."]],
  slide_deck: [["Teach the topic", "Create a clear teaching deck with one central idea per slide, concise examples, and useful speaker notes."], ["Present a review", "Create a compact review deck that emphasizes relationships, formulas, and common mistakes."]],
  image: [["Concept map", "Turn the selected ideas into a clear educational infographic with a strong visual hierarchy."], ["Process explainer", "Show the key steps, relationships, and labels as a concise visual explainer."]],
};

let callbacks = {};
let builderKey = "";
let studioSaveTimer = 0;

function studio() {
  if (!state.notebook.studio_state) state.notebook.studio_state = { active_builder: "", saved_open: false, drafts: {} };
  state.notebook.studio_state.drafts ||= {};
  return state.notebook.studio_state;
}

function config() { return { ...(state.defaults || {}), ...(state.notebook?.config || {}) }; }

function scheduleStudioSave() {
  clearTimeout(studioSaveTimer);
  const notebookId = state.notebook?.id;
  const snapshot = structuredClone(studio());
  studioSaveTimer = setTimeout(async () => {
    if (!notebookId) return;
    try {
      const notebook = await api(`/api/notebooks/${notebookId}`, jsonPatch({ studio_state: snapshot }));
      if (state.notebook?.id === notebookId) state.notebook.studio_state = notebook.studio_state;
    } catch (error) { toast(`Apps state was not saved: ${error.message}`, "error"); }
  }, 450);
}

function activeJobs() {
  return (state.notebook?.jobs || []).filter(job => !TERMINAL.has(job.status));
}

export function renderApps() {
  if (!state.notebook) {
    closeBuilderDialog();
    if ($("#savedMaterialList")) $("#savedMaterialList").innerHTML = "";
    return;
  }
  const materials = [...(state.notebook.artifacts || [])].sort((a, b) =>
    String(b.updated_at || "").localeCompare(String(a.updated_at || "")));
  const allJobs = state.notebook?.jobs || [];
  const jobs = activeJobs();
  $("#savedMaterialsCount").textContent = jobs.length ? `${materials.length} · ${jobs.length} active` : String(materials.length);
  const savedMaterials = $("#savedMaterials");
  if (savedMaterials.open !== Boolean(studio().saved_open)) savedMaterials.open = Boolean(studio().saved_open);
  const list = $("#savedMaterialList");
  const markup = materials.length ? materials.map(item => {
    const job = allJobs.find(candidate => candidate.id === item.latest_job_id)
      || jobs.find(candidate => candidate.target_id === item.id);
    const rawStatus = job?.status || item.status || "pending";
    const status = rawStatus === "succeeded" ? "ready" : rawStatus;
    const progress = job && !TERMINAL.has(job.status) ? `<span class="material-progress"><i style="width:${Number(job.progress || 0)}%"></i></span>` : "";
    const jobAction = job && !TERMINAL.has(job.status)
      ? `<button class="material-job-action" data-cancel-artifact-job="${escapeHtml(job.id)}" data-family-id="${escapeHtml(item.id)}">Cancel</button>`
      : job && ["failed", "interrupted", "cancelled"].includes(job.status)
        ? `<button class="material-job-action" data-retry-artifact-job="${escapeHtml(job.id)}" data-family-id="${escapeHtml(item.id)}" data-family-type="${escapeHtml(item.type)}">Retry</button>` : "";
    const title = item.title || LABELS[item.type] || "Material";
    return `<article class="saved-material" data-family-id="${escapeHtml(item.id)}"><button class="saved-material-open" data-open-artifact="${escapeHtml(item.id)}" title="Open ${escapeHtml(title)} · right-click or Shift+F10 for actions"><span class="material-kind">${escapeHtml((LABELS[item.type] || "Material").slice(0, 2).toUpperCase())}</span><span><strong>${escapeHtml(title)}</strong><small>${escapeHtml(LABELS[item.type] || item.type)} · ${escapeHtml(status)} · ${Number(item.revision_count || 0)} revision${item.revision_count === 1 ? "" : "s"}</small>${progress}</span></button><span class="saved-material-actions">${jobAction}<button class="material-menu" data-artifact-menu="${escapeHtml(item.id)}" aria-label="Actions for ${escapeHtml(title)}">•••</button></span></article>`;
  }).join("") : '<p class="saved-empty">Generated guides, quizzes, cards, decks, and infographics will stay here.</p>';
  if (list.innerHTML !== markup && !popupMenuOpen() && !list.contains(document.activeElement)) list.innerHTML = markup;
  const kind = studio().active_builder;
  if (!kind) { closeBuilderDialog(); builderKey = ""; return; }
  const dialog = $("#builderDialog");
  if (!dialog.open) dialog.showModal();
  const key = `${state.notebook.id}:${kind}`;
  if (builderKey !== key) { builderKey = key; renderBuilder(kind); }
}

function optionSelect(name, label, values, selected) {
  return `<label class="builder-field"><span>${label}</span><select name="${name}">${values.map(([value, text]) => `<option value="${value}" ${value === selected ? "selected" : ""}>${text}</option>`).join("")}</select></label>`;
}

function optionFields(kind, draft) {
  const options = { ...defaults[kind], ...(draft.options || {}) };
  if (kind === "study_guide") return `${optionSelect("goal", "Goal", [["learn", "Learn the topic"], ["catch_up", "Catch up"], ["assessment", "Prepare for an assessment"]], options.goal)}${optionSelect("depth", "Depth", [["quick", "Quick"], ["standard", "Standard"], ["deep", "Deep"]], options.depth)}${visualToggle(options)}`;
  if (kind === "flashcards") return `${optionSelect("count", "Number of cards", [["fewer", "Fewer · 8"], ["standard", "Standard · 16"], ["more", "More · 28"]], options.count)}${optionSelect("difficulty", "Difficulty", [["easy", "Easy"], ["medium", "Medium"], ["hard", "Hard"]], options.difficulty)}${visualToggle(options)}`;
  if (kind === "quiz") return `${optionSelect("count", "Questions", [["fewer", "Fewer · 5"], ["standard", "Standard · 10"], ["more", "More · 20"]], options.count)}${optionSelect("difficulty", "Difficulty", [["easy", "Easy"], ["medium", "Medium"], ["hard", "Hard"]], options.difficulty)}<fieldset class="builder-types"><legend>Question types</legend>${[["multiple_choice", "Multiple choice"], ["multiple_select", "Multiple select"], ["fill_blank", "Fill in the blank"], ["short_answer", "Short answer"], ["essay", "Essay / Show your work"]].map(([value, text]) => `<label><input type="checkbox" name="question_types" value="${value}" ${(options.question_types || []).includes(value) ? "checked" : ""}>${text}</label>`).join("")}</fieldset>`;
  if (kind === "slide_deck") return `${optionSelect("length", "Length", [["short", "Short"], ["default", "Default"]], options.length)}${optionSelect("language", "Language", [["auto", "Notebook language"], ["en", "English"], ["es", "Spanish"], ["fr", "French"], ["de", "German"]], options.language)}${optionSelect("theme", "Theme", [["chalk", "Chalk"], ["paper", "Paper"], ["midnight", "Midnight"]], options.theme)}${visualToggle(options)}`;
  return `${optionSelect("orientation", "Format", [["landscape", "Landscape"], ["portrait", "Portrait"], ["square", "Square"]], options.orientation)}${optionSelect("visual_style", "Visual style", [["auto", "Auto select"], ["editorial", "Editorial"], ["minimal", "Minimal"], ["technical", "Technical diagram"], ["playful", "Playful"], ["photorealistic", "Photorealistic"]], options.visual_style)}${optionSelect("detail", "Level of detail", [["concise", "Concise"], ["standard", "Standard"], ["detailed", "Detailed"]], options.detail)}`;
}

function visualToggle(options) {
  const available = Boolean(config().image_enabled && config().image_api_key_set);
  return `<label class="builder-check"><input type="checkbox" name="visuals" ${options.visuals ? "checked" : ""} ${available ? "" : "disabled"}><span>Generate up to 2 supporting visuals<small>${available ? "Adds provider time and cost" : "Configure Image generation below Semantic search"}</small></span></label>`;
}

function renderBuilder(kind) {
  const draft = { ...(studio().drafts[kind] || {}) };
  draft.options = { ...defaults[kind], ...(draft.options || {}) };
  const isImage = kind === "image";
  const suggestionCards = suggestions[kind].map(([label, instruction]) => `<button type="button" data-builder-suggestion="${escapeHtml(instruction)}"><strong>${escapeHtml(label)}</strong><small>${escapeHtml(instruction)}</small></button>`).join("");
  $("#studioBuilder").dataset.kind = kind;
  $("#studioBuilder").innerHTML = `<form class="builder-form" id="artifactBuilderForm"><header><div><span class="eyebrow">New material</span><h3 id="builderDialogTitle">${escapeHtml(LABELS[kind])}</h3><p>Configure the output, describe what you need, and choose the exact notebook sources to use.</p></div><button type="button" class="builder-close" aria-label="Close builder">×</button></header><div class="builder-layout"><section class="builder-main"><label class="builder-field"><span>Title <small>optional</small></span><input name="title" value="${escapeHtml(draft.title || "")}" placeholder="${escapeHtml(LABELS[kind])}"></label><div class="builder-option-grid">${optionFields(kind, draft)}</div><section class="builder-suggestions"><strong>Starting points</strong><div>${suggestionCards}</div></section><label class="builder-field builder-description"><span>${isImage ? "Describe the infographic" : kind === "slide_deck" ? "Deck description" : "Topic / instructions"}</span><textarea name="instruction" rows="7" placeholder="Describe what this should focus on...">${escapeHtml(draft.instruction || "")}</textarea></label></section><aside class="builder-context"><section class="builder-sources"><header><strong>Sources for this material</strong><span><button type="button" data-builder-select-all>Select ready</button><button type="button" data-builder-clear>Clear</button></span></header><input type="search" data-builder-search placeholder="Filter documents and transcripts" aria-label="Filter generation sources"><div class="builder-source-list" id="builderSourceList"></div></section></aside></div><footer class="builder-footer"><div><p class="builder-grounding" id="builderGrounding"></p><p class="builder-status" id="builderStatus" role="status"></p></div><button class="primary-button" type="submit" data-generate-artifact>${draft.family_id ? "Generate new revision" : `Generate ${LABELS[kind].toLowerCase()}`}</button></footer></form>`;
  bindBuilder(kind);
  loadBuilderSources(kind, draft);
}

function bindBuilder(kind) {
  const form = $("#artifactBuilderForm");
  form.oninput = () => { studio().drafts[kind] = readBuilder(kind); scheduleStudioSave(); updateBuilderGrounding(); };
  form.onsubmit = event => { event.preventDefault(); generateArtifact(kind); };
  $(".builder-close", form).onclick = () => { studio().active_builder = ""; scheduleStudioSave(); renderApps(); };
  $("[data-builder-select-all]", form)?.addEventListener("click", () => { $$("#builderSourceList input:not(:disabled)").forEach(input => { input.checked = true; }); form.oninput(); });
  $("[data-builder-clear]", form)?.addEventListener("click", () => { $$("#builderSourceList input:not(:disabled)").forEach(input => { input.checked = false; }); form.oninput(); });
  $("[data-builder-search]", form)?.addEventListener("input", event => { const query = event.target.value.trim().toLowerCase(); $$("#builderSourceList label").forEach(row => row.classList.toggle("hidden", !row.textContent.toLowerCase().includes(query))); });
  $$('[data-builder-suggestion]', form).forEach(button => button.addEventListener("click", () => { form.elements.instruction.value = button.dataset.builderSuggestion; form.oninput(); form.elements.instruction.focus(); }));
}

async function loadBuilderSources(kind, draft) {
  const notebook = state.notebook;
  const explicit = Array.isArray(draft.source_ids) || Array.isArray(draft.transcript_run_ids);
  const sourceIds = new Set(explicit ? draft.source_ids || [] : notebook.sources.filter(item => item.enabled && item.index_status === "ready").map(item => item.id));
  const runIds = new Set(explicit ? draft.transcript_run_ids || [] : notebook.sessions.filter(item => item.enabled_as_source && ["complete", "transcribed"].includes(item.status)).map(item => `${item.id}#${item.active_transcription_id || ""}`));
  const rows = notebook.sources.map(source => ({ type: "source", id: source.id, title: source.title,
    detail: source.index_status || "pending", disabled: source.index_status !== "ready", checked: sourceIds.has(source.id) }));
  const runLists = await Promise.all(notebook.sessions.filter(item => ["complete", "transcribed"].includes(item.status)).map(async session => {
    try {
      const runs = await api(`/api/notebooks/${notebook.id}/sessions/${session.id}/transcriptions`);
      return runs.map(run => ({ type: "transcript", id: `${session.id}#${run.id}`, title: session.title,
        detail: `${run.active ? "Working run" : "Saved run"} · ${run.model || run.kind}`, disabled: false,
        checked: runIds.has(`${session.id}#${run.id}`) }));
    } catch (_) { return []; }
  }));
  rows.push(...runLists.flat());
  if (state.notebook?.id !== notebook.id || $("#studioBuilder")?.dataset.kind !== kind) return;
  $("#builderSourceList").innerHTML = rows.map(item => `<label class="builder-source${item.disabled ? " disabled" : ""}"><input type="checkbox" data-builder-source="${item.type}" value="${escapeHtml(item.id)}" ${item.checked ? "checked" : ""} ${item.disabled ? "disabled" : ""}><span><strong>${escapeHtml(item.title)}</strong><small>${item.type === "transcript" ? "Transcript" : "Source"} · ${escapeHtml(item.detail)}</small></span></label>`).join("") || '<p class="saved-empty">No ready sources yet. Instruction-only generation is available.</p>';
  updateBuilderGrounding();
}

function readBuilder(kind) {
  const form = $("#artifactBuilderForm");
  const previous = studio().drafts[kind] || {};
  const data = new FormData(form);
  const options = { ...defaults[kind] };
  for (const key of Object.keys(options)) {
    if (typeof options[key] === "boolean") options[key] = Boolean(form.elements[key]?.checked);
    else if (key !== "question_types" && form.elements[key]) options[key] = data.get(key);
  }
  if (kind === "quiz") options.question_types = data.getAll("question_types");
  if (options.visuals) options.visual_count = 2;
  return { ...previous, title: String(data.get("title") || ""), instruction: String(data.get("instruction") || ""), options,
    source_ids: $$('#builderSourceList [data-builder-source="source"]:checked').map(input => input.value),
    transcript_run_ids: $$('#builderSourceList [data-builder-source="transcript"]:checked').map(input => input.value) };
}

function updateBuilderGrounding() {
  const node = $("#builderGrounding");
  if (!node) return;
  const count = $$("#builderSourceList input:checked").length;
  const kind = $("#studioBuilder")?.dataset.kind;
  node.textContent = count ? `${count} selected source${count === 1 ? "" : "s"} will be captured for this revision.` : kind === "image" ? "No sources selected · the infographic will use only your description." : "No notebook sources · generation cannot claim source grounding.";
}

async function generateArtifact(kind) {
  const form = $("#artifactBuilderForm");
  const button = $("[data-generate-artifact]", form);
  const draft = readBuilder(kind);
  studio().drafts[kind] = draft;
  scheduleStudioSave();
  if (kind === "quiz" && !draft.options.question_types.length) return toast("Select at least one question type", "warning");
  if (!draft.instruction.trim()) return toast(kind === "image" ? "Describe the infographic to generate" : "Add a topic or instruction", "warning");
  button.disabled = true;
  $("#builderStatus").textContent = "Accepting generation request...";
  try {
    let result;
    if (kind === "image") result = await api(`/api/notebooks/${state.notebook.id}/images`, jsonPost({ prompt: draft.instruction, size: infographicSize(draft.options.orientation), title: draft.title, source_ids: draft.source_ids, transcript_run_ids: draft.transcript_run_ids, visual_style: draft.options.visual_style, detail: draft.options.detail, orientation: draft.options.orientation }));
    else if (draft.family_id) result = await api(`/api/notebooks/${state.notebook.id}/artifacts/${draft.family_id}/regenerate`, jsonPost({ options: draft.options, source_ids: draft.source_ids, transcript_run_ids: draft.transcript_run_ids, instruction: draft.instruction }));
    else result = await api(`/api/notebooks/${state.notebook.id}/artifacts`, jsonPost({ kind, options: draft.options, source_ids: draft.source_ids, transcript_run_ids: draft.transcript_run_ids, instruction: draft.instruction, title: draft.title }));
    const familyId = result.family.family_id;
    studio().drafts[kind] = { ...draft, family_id: "" };
    $("#builderStatus").innerHTML = `Generation queued. <button type="button" data-open-artifact="${familyId}">Open result</button>`;
    await callbacks.reload?.();
    studio().active_builder = "";
    scheduleStudioSave();
    renderApps();
    pollJob(familyId, result.job.id, kind);
  } catch (error) { $("#builderStatus").textContent = error.message; toast(error.message, "error"); }
  finally { button.disabled = false; }
}

function pollJob(familyId, jobId, kind) {
  if (state.artifactPollers.has(jobId)) return;
  const notebookId = state.notebook.id;
  const timer = setInterval(async () => {
    try {
      const jobs = await api(`/api/notebooks/${notebookId}/jobs?target_id=${familyId}`);
      const job = jobs.find(item => item.id === jobId);
      if (!job) return;
      if ($("#studioBuilder")?.dataset.kind === kind) $("#builderStatus").innerHTML = `${escapeHtml(job.stage || job.status)} · ${Number(job.progress || 0)}% <button type="button" data-open-artifact="${familyId}">Open result</button>`;
      if (!TERMINAL.has(job.status)) return;
      clearInterval(timer); state.artifactPollers.delete(jobId);
      await callbacks.reload?.();
      toast(job.status === "succeeded" ? `${LABELS[kind]} is ready` : `${LABELS[kind]}: ${job.error || job.status}`, job.status === "succeeded" ? "info" : "error");
      const view = state.artifactViews.get(familyId);
      if (view) loadArtifact(familyId, view, true);
    } catch (_) { /* polling resumes */ }
  }, 1200);
  state.artifactPollers.set(jobId, timer);
}

export function openBuilder(kind, family = null) {
  if (!state.notebook || !LABELS[kind]) return;
  studio().active_builder = kind;
  if (family) studio().drafts[kind] = { options: { ...defaults[kind], ...(family.options || {}) }, title: family.title || "", instruction: family.instruction || "", family_id: family.family_id };
  builderKey = "";
  scheduleStudioSave();
  renderApps();
}

function closeBuilderDialog() {
  const dialog = $("#builderDialog");
  if (dialog?.open) dialog.close();
}

function infographicSize(orientation) {
  return { landscape: "1536x1024", portrait: "1024x1536", square: "1024x1024" }[orientation] || "1536x1024";
}

function materialMenu(familyId, options = {}) {
  const summary = state.notebook.artifacts.find(item => item.id === familyId);
  if (!summary) return;
  openPopupMenu($("#popupMenu"), [
    { label: "Open", action: () => openArtifact(familyId) },
    { label: "Edit", disabled: summary.type === "image" || summary.status !== "ready", action: () => openArtifactEditor(familyId) },
    { label: "Rename", action: () => renameArtifact(summary) },
    { label: "Regenerate", disabled: summary.type === "image", action: () => loadFamilyBuilder(familyId) },
    { label: "Ask AI to revise", disabled: summary.type === "image" || summary.status !== "ready", action: () => reviseArtifact(summary) },
    { label: "Duplicate", disabled: summary.status !== "ready", action: () => duplicateArtifact(familyId) },
    { label: "Retry generation", disabled: !summary.latest_job_id || !["failed", "interrupted", "cancelled"].includes(summary.status), action: () => retryArtifact(summary) },
    { separator: true },
    { label: "Delete material", danger: true, action: () => deleteArtifact(summary) },
  ], { ...options, label: `Actions for ${summary.title}` });
}

function savedMaterialCard(target) {
  return target.closest?.(".saved-material[data-family-id]") || null;
}

function openSavedMaterialMenu(card, options = {}) {
  const returnFocus = card.querySelector(".saved-material-open") || card;
  materialMenu(card.dataset.familyId, { ...options, returnFocus });
}

async function renameArtifact(summary) {
  const title = await promptDialog("Rename material", { label: "Material name", value: summary.title, confirmLabel: "Rename", validationMessage: "Enter a name." });
  if (!title || title === summary.title) return;
  await api(`/api/notebooks/${state.notebook.id}/artifacts/${summary.id}`, jsonPatch({ title }));
  await callbacks.reload?.();
}

async function loadFamilyBuilder(familyId) {
  const detail = await api(`/api/notebooks/${state.notebook.id}/artifacts/${familyId}`);
  openBuilder(detail.family.type, detail.family);
}

async function openArtifactEditor(familyId) {
  openArtifact(familyId);
  const view = state.artifactViews.get(familyId);
  if (!view) return;
  await loadArtifact(familyId, view, true);
  const detail = state.artifactDetails.get(familyId);
  if (!detail?.revision || detail.revision.status !== "ready") return;
  view.dataset.editing = "true";
  view._editContent = structuredClone(detail.draft?.content || detail.revision.content);
  renderArtifact(view, detail);
}

async function reviseArtifact(summary) {
  const instruction = await promptDialog("Ask AI to revise", { label: "Revision instruction", placeholder: "Explain what should change", confirmLabel: "Create revision", validationMessage: "Describe the revision." });
  if (!instruction) return;
  const result = await api(`/api/notebooks/${state.notebook.id}/artifacts/${summary.id}/revisions/${summary.current_revision_id}/revise`, jsonPost({ instruction }));
  await callbacks.reload?.(); pollJob(summary.id, result.job.id, summary.type); openArtifact(summary.id);
}

async function duplicateArtifact(familyId) {
  const result = await api(`/api/notebooks/${state.notebook.id}/artifacts/${familyId}/duplicate`, { method: "POST" });
  await callbacks.reload?.(); openArtifact(result.family.family_id);
}

async function retryArtifact(summary) {
  const job = await api(`/api/notebooks/${state.notebook.id}/jobs/${summary.latest_job_id}/retry`, { method: "POST" });
  pollJob(summary.id, job.id, summary.type); await callbacks.reload?.();
}

async function cancelArtifactJob(jobId) {
  const job = await api(`/api/notebooks/${state.notebook.id}/jobs/${jobId}/cancel`, { method: "POST" });
  await callbacks.reload?.();
  toast(job.status === "cancelling" ? "Cancellation requested" : `Generation is ${job.status}`);
}

async function retryArtifactJob(jobId, familyId, kind) {
  const job = await api(`/api/notebooks/${state.notebook.id}/jobs/${jobId}/retry`, { method: "POST" });
  pollJob(familyId, job.id, kind);
  await callbacks.reload?.();
}

async function deleteRevision(view, detail) {
  const revision = detail.revision;
  if (detail.revisions.length <= 1) return toast("Delete the material to remove its last revision", "warning");
  if (!await confirmDialog(`Revision from ${formatDate(revision.created_at)} and its saved progress will be permanently removed.`, { title: "Delete revision?", confirmLabel: "Delete revision", danger: true })) return;
  await api(`/api/notebooks/${state.notebook.id}/artifacts/${detail.family.family_id}/revisions/${revision.id}`, { method: "DELETE" });
  delete view.dataset.revisionId;
  state.artifactDetails.delete(detail.family.family_id);
  await callbacks.reload?.();
  await loadArtifact(detail.family.family_id, view, true);
}

async function deleteArtifact(summary) {
  if (!await confirmDialog(`All revisions and saved study progress for “${summary.title}” will be permanently removed.`, { title: "Delete saved material?", confirmLabel: "Delete material", danger: true })) return;
  await api(`/api/notebooks/${state.notebook.id}/artifacts/${summary.id}`, { method: "DELETE" });
  removeResourceTab(summary.id);
  const view = state.artifactViews.get(summary.id);
  clearInterval(view?._presenterTimer);
  view?.remove(); state.artifactViews.delete(summary.id); state.artifactDetails.delete(summary.id);
  await callbacks.reload?.();
}

export function openArtifact(familyId) { addResourceTab(familyId); }

export function artifactView(tab) {
  let view = state.artifactViews.get(tab.resource_id);
  if (!view) {
    view = document.createElement("section");
    view.className = "pane-view artifact-view";
    view.dataset.familyId = tab.resource_id;
    view.innerHTML = '<div class="artifact-loading"><span class="activity-spinner"></span>Loading saved material...</div>';
    view.addEventListener("click", artifactClick);
    view.addEventListener("change", artifactChange);
    view.addEventListener("input", artifactInput);
    state.artifactViews.set(tab.resource_id, view);
  }
  loadArtifact(tab.resource_id, view);
  return view;
}

export function clearArtifactViews() {
  for (const timer of state.artifactPollers.values()) clearInterval(timer);
  state.artifactPollers.clear(); state.artifactDetails.clear();
  for (const view of state.artifactViews.values()) { clearInterval(view._presenterTimer); view.remove(); }
  state.artifactViews.clear(); builderKey = "";
}

async function loadArtifact(familyId, view, force = false) {
  if (view.dataset.loading === "true") {
    try { await view._loadingPromise; } catch (_) { /* the first loader renders the error */ }
    return;
  }
  if (!force && state.artifactDetails.has(familyId)) {
    if (state.artifactDetails.has(familyId)) renderArtifact(view, state.artifactDetails.get(familyId));
    return;
  }
  view.dataset.loading = "true";
  view._loadingPromise = (async () => {
    const detail = await api(`/api/notebooks/${state.notebook.id}/artifacts/${familyId}`);
    const revision = detail.revisions.find(item => item.id === (view.dataset.revisionId || detail.family.current_revision_id)) || detail.revisions[0] || null;
    let progress = {};
    if (revision?.status === "ready") {
      try { progress = await api(`/api/notebooks/${state.notebook.id}/artifacts/${familyId}/revisions/${revision.id}/state`); } catch (_) { /* optional state */ }
    }
    const payload = { ...detail, revision, progress };
    state.artifactDetails.set(familyId, payload);
    renderArtifact(view, payload);
  })();
  try { await view._loadingPromise; }
  catch (error) { view.innerHTML = `<div class="artifact-loading error">${escapeHtml(error.message)}</div>`; }
  finally { view.dataset.loading = "false"; view._loadingPromise = null; }
}

function renderArtifact(view, detail) {
  const { family, revision } = detail;
  if (!revision || revision.status !== "ready") {
    const job = (state.notebook.jobs || []).find(item => item.id === family.latest_job_id);
    const jobAction = job && !TERMINAL.has(job.status) ? `<button class="secondary-button" data-cancel-artifact-job="${escapeHtml(job.id)}">Cancel</button>`
      : job && ["failed", "interrupted", "cancelled"].includes(job.status) ? `<button class="primary-button" data-retry-artifact-job="${escapeHtml(job.id)}" data-family-type="${escapeHtml(family.type)}">Retry</button>` : "";
    view.innerHTML = `<header class="artifact-toolbar"><div><span class="eyebrow">${escapeHtml(LABELS[family.type])}</span><h2>${escapeHtml(family.title)}</h2></div><div>${jobAction}<button class="ghost-button" data-artifact-actions>Actions</button></div></header><div class="artifact-loading"><span class="activity-spinner"></span><strong>${escapeHtml(revision?.status || family.status || "pending")}</strong><p>${escapeHtml(revision?.error || family.error || "Generation is in progress. You can close this tab and return later.")}</p></div>`;
    return;
  }
  const revisions = detail.revisions.map(item => `<button data-revision-id="${item.id}" class="${item.id === revision.id ? "active" : ""}">${escapeHtml(formatDate(item.created_at))}<small>${escapeHtml(item.status)}</small></button>`).join("");
  view.classList.toggle("citations-hidden", state.notebook?.citations_enabled === false);
  view.innerHTML = `<header class="artifact-toolbar"><div><span class="eyebrow">${escapeHtml(LABELS[family.type])}</span><h2>${escapeHtml(family.title)}</h2><small>${revision.source_snapshot?.source_ids?.length || 0} documents · ${revision.source_snapshot?.transcript_run_ids?.length || 0} transcript runs · ${escapeHtml(revision.model || "saved locally")}</small></div><div><button class="secondary-button" data-edit-artifact ${family.type === "image" ? "disabled" : ""}>Edit</button>${family.type === "slide_deck" ? '<button class="secondary-button" data-present-slides>Present</button><button class="primary-button" data-export-pptx>Export .pptx</button>' : ""}<button class="ghost-button" data-delete-revision ${detail.revisions.length <= 1 ? "disabled" : ""}>Delete revision</button><button class="ghost-button" data-artifact-actions>Actions</button></div></header><div class="artifact-layout"><aside class="artifact-revisions"><strong>Revisions</strong>${revisions}${sourceSnapshotMarkup(revision.source_snapshot || {})}</aside><main class="artifact-content">${renderContent(family.type, revision.content || {}, detail, view)}</main></div>`;
}

function citationButtons(ids = []) { return ids.map(id => `<button class="citation-link" data-citation="${escapeHtml(id)}">${escapeHtml(id)}</button>`).join(" "); }

function sourceSnapshotMarkup(snapshot) {
  const documentNames = (snapshot.source_ids || []).map(id => state.notebook.sources.find(item => item.id === id)?.title || `Deleted source · ${id}`);
  const transcriptNames = (snapshot.transcript_run_ids || []).map(value => {
    const [sessionId, runId] = value.split("#");
    const title = state.notebook.sessions.find(item => item.id === sessionId)?.title || "Deleted transcript";
    return `${title} · run ${runId.slice(0, 8)}`;
  });
  const rows = [...documentNames.map(name => ["Document", name]), ...transcriptNames.map(name => ["Transcript", name])];
  return `<details><summary>Captured sources</summary>${rows.length ? rows.map(([kind, name]) => `<p><small>${kind}</small>${escapeHtml(name)}</p>`).join("") : "<p>No notebook sources</p>"}</details>`;
}

function renderContent(kind, content, detail, view) {
  if (kind === "slide_deck" && view._presenting) return renderPresenter(view, content);
  if (view.dataset.editing === "true") return renderEditor(kind, view._editContent || structuredClone(content));
  if (kind === "study_guide") return renderGuide(content, detail.progress || {});
  if (kind === "flashcards") return renderCards(content, detail.progress || {}, view);
  if (kind === "quiz") return renderQuiz(content, view);
  if (kind === "slide_deck") return renderSlides(content);
  if (kind === "image") return `<article class="generated-image"><img src="/api/notebooks/${state.notebook.id}/assets/${escapeHtml(content.id || "")}" alt="${escapeHtml(content.label || "Generated infographic")}"><h3>${escapeHtml(content.label || "Generated infographic")}</h3><p>${escapeHtml(content.prompt || "")}</p><small>${escapeHtml(content.model || "")} · ${escapeHtml(content.size || "")}</small></article>`;
  return '<p class="saved-empty">This material has no displayable content.</p>';
}

function renderGuide(content, progress) {
  const sections = (content.core_concepts || []).map(section => `<section class="guide-section"><header><h3>${escapeHtml(section.title)}</h3><select data-guide-section="${escapeHtml(section.id)}"><option value="not_started">Not started</option><option value="reviewing" ${progress.sections?.[section.id] === "reviewing" ? "selected" : ""}>Reviewing</option><option value="confident" ${progress.sections?.[section.id] === "confident" ? "selected" : ""}>Confident</option></select></header><div class="markdown">${markdown(section.body)}</div><p>${citationButtons(section.citations)}</p></section>`).join("");
  return `<article class="study-guide"><h1>${escapeHtml(content.title || "Study guide")}</h1><p class="artifact-lead">${escapeHtml(content.overview || "")}</p><section><h2>Learning objectives</h2><ul>${(content.learning_objectives || []).map(item => `<li>${escapeHtml(item)}</li>`).join("")}</ul></section>${sections}<section><h2>Formula sheet</h2>${(content.formula_sheet || []).map(item => `<div class="formula"><strong>${escapeHtml(item.name)}</strong><code>${escapeHtml(item.expression)}</code><p>${escapeHtml(item.notes)}</p></div>`).join("")}</section><section><h2>Worked examples</h2>${(content.worked_examples || []).map(item => `<article class="worked-example"><h3>${escapeHtml(item.title)}</h3><p>${escapeHtml(item.problem)}</p><ol>${(item.steps || []).map(step => `<li>${escapeHtml(step.explanation)} ${step.expression ? `<code>${escapeHtml(step.expression)}</code>` : ""}</li>`).join("")}</ol><strong>${escapeHtml(item.result)}</strong><p>${citationButtons(item.citations)}</p></article>`).join("")}</section><section><h2>Common mistakes</h2>${(content.common_mistakes || []).map(item => `<p><strong>${escapeHtml(item.mistake)}</strong><br>${escapeHtml(item.correction)}</p>`).join("")}</section><section><h2>Recall checks</h2>${(content.recall_checks || []).map(item => `<article class="recall-check"><strong>${escapeHtml(item.question)}</strong><textarea rows="2" data-guide-recall="${escapeHtml(item.id)}" placeholder="Write your answer before checking...">${escapeHtml(progress.recall?.[item.id] || "")}</textarea><details><summary>Check answer</summary><p>${escapeHtml(item.answer)}</p><p>${citationButtons(item.citations)}</p></details></article>`).join("")}</section><section><h2>Mastery checklist</h2>${(content.mastery_checklist || []).map((item, index) => `<label class="mastery-check"><input type="checkbox" data-guide-mastery="${index}" ${progress.mastery?.[index] ? "checked" : ""}>${escapeHtml(item)}</label>`).join("")}</section></article>`;
}

function cardOrder(view, cards) { view._cardOrder ||= cards.map((_, index) => index); return view._cardOrder; }
function renderCards(content, progress, view) {
  const cards = content.cards || []; const order = cardOrder(view, cards); view._cardIndex = Math.min(view._cardIndex || 0, Math.max(0, order.length - 1));
  const card = cards[order[view._cardIndex]] || {};
  return `<section class="flashcard-study"><header><span>Card ${cards.length ? view._cardIndex + 1 : 0} of ${cards.length}</span><button data-card-shuffle>Shuffle</button></header><button class="flashcard ${view._cardFlipped ? "flipped" : ""}" data-card-flip><span class="card-face"><small>${view._cardFlipped ? "Answer" : "Question"}</small><strong>${escapeHtml(view._cardFlipped ? card.back : card.front)}</strong>${view._cardFlipped ? `<p>${escapeHtml(card.explanation || "")}</p><div>${citationButtons(card.citations)}</div>` : '<em>Tap to reveal</em>'}</span></button><div class="card-controls"><button data-card-prev>Previous</button><button data-card-learning class="${progress.cards?.[card.id] === "learning" ? "active" : ""}">Learning</button><button data-card-mastered class="${progress.cards?.[card.id] === "mastered" ? "active" : ""}">Mastered</button><button data-card-next>Next</button></div></section>`;
}

function renderQuiz(content, view) {
  const quiz = view._quiz;
  if (!quiz) return `<section class="quiz-start"><span>?</span><h1>Ready to practice?</h1><p>${(content.questions || []).length} questions · ${escapeHtml(content.difficulty || "medium")} difficulty. Answers and evidence stay hidden until submission.</p><button class="primary-button" data-start-quiz>Start attempt</button></section>`;
  const questions = content.questions || []; const question = questions[quiz.index] || {};
  if (quiz.result) {
    const byId = Object.fromEntries((quiz.result.results || []).map(item => [item.question_id, item]));
    return `<section class="quiz-review"><header><h1>Attempt review</h1><strong>${quiz.result.deterministic_correct} / ${quiz.result.deterministic_total} automatically scored</strong><p>${quiz.result.pending_marking || 0} written answer${quiz.result.pending_marking === 1 ? "" : "s"} need self-marking.</p><button class="secondary-button" data-start-quiz>Retake</button></header>${questions.map(item => { const result = byId[item.id]; const pending = result?.pending; const answer = quiz.result.answers?.[item.id]?.text; return `<article><h3>${escapeHtml(item.prompt)}</h3>${answer ? `<blockquote>${escapeHtml(answer)}</blockquote>` : ""}<p class="quiz-result ${result?.correct === true ? "correct" : result?.correct === false ? "incorrect" : "pending"}">${result?.correct === true ? "Correct" : result?.correct === false ? "Needs review" : "Pending marking"}</p>${pending ? `<div class="quiz-self-mark"><span>Compare your answer with the rubric, then mark it:</span><button data-self-mark-question="${escapeHtml(item.id)}" data-correct="true">Correct</button><button data-self-mark-question="${escapeHtml(item.id)}" data-correct="false">Needs review</button></div>` : ""}${(item.rubric || []).length ? `<details><summary>Rubric</summary><ul>${item.rubric.map(point => `<li>${escapeHtml(point)}</li>`).join("")}</ul></details>` : ""}<p>${escapeHtml(item.explanation || "")}</p><div>${citationButtons(item.citations)}</div></article>`; }).join("")}</section>`;
  }
  const answer = quiz.answers[question.id] || {};
  const choices = (question.choices || []).map(choice => `<label class="quiz-choice"><input type="${question.type === "multiple_select" ? "checkbox" : "radio"}" name="quiz-choice" value="${escapeHtml(choice.id)}" ${(answer.choices || []).includes(choice.id) ? "checked" : ""}>${escapeHtml(choice.text)}</label>`).join("");
  return `<section class="quiz-attempt"><header><span>Question ${quiz.index + 1} of ${questions.length}</span><progress max="${questions.length}" value="${quiz.index + 1}"></progress></header><article><small>${escapeHtml(question.type?.replaceAll("_", " ") || "question")}</small><h2>${escapeHtml(question.prompt || "")}</h2>${choices || `<textarea data-quiz-text rows="6" placeholder="Write your answer...">${escapeHtml(answer.text || "")}</textarea>`}</article><footer><button data-quiz-prev ${quiz.index === 0 ? "disabled" : ""}>Back</button>${quiz.index === questions.length - 1 ? '<button class="primary-button" data-submit-quiz>Submit attempt</button>' : '<button class="primary-button" data-quiz-next>Next</button>'}</footer></section>`;
}

function renderSlides(content) {
  return `<section class="slide-deck"><header><h1>${escapeHtml(content.title || "Slide deck")}</h1><span>${(content.slides || []).length} slides · ${escapeHtml(content.theme || "chalk")}</span></header>${(content.slides || []).map((slide, index) => `<article class="slide-card"><span>${index + 1}</span><div><h2>${escapeHtml(slide.title)}</h2>${(slide.body || []).map(block => block.type === "bullets" ? `<ul>${(block.items || []).map(item => `<li>${escapeHtml(item)}</li>`).join("")}</ul>` : `<p>${escapeHtml(block.text || "")}</p>`).join("")}<details><summary>Speaker notes</summary><p>${escapeHtml(slide.notes || "")}</p></details><p>${citationButtons(slide.citations)}</p></div></article>`).join("")}</section>`;
}

function renderPresenter(view, content) {
  const slides = content.slides || [];
  view._presenterIndex = Math.min(view._presenterIndex || 0, Math.max(0, slides.length - 1));
  const slide = slides[view._presenterIndex] || {};
  const next = slides[view._presenterIndex + 1];
  const body = (slide.body || []).map(block => block.type === "bullets" ? `<ul>${(block.items || []).map(item => `<li>${escapeHtml(item)}</li>`).join("")}</ul>` : `<p>${escapeHtml(block.text || "")}</p>`).join("");
  return `<section class="presenter-view"><header><span>Slide ${view._presenterIndex + 1} of ${slides.length}</span><strong data-presenter-timer>00:00</strong><button data-presenter-fullscreen>Fullscreen</button><button data-presenter-exit>Exit</button></header><main><article><h1>${escapeHtml(slide.title || "")}</h1>${body}</article><aside><strong>Speaker notes</strong><p>${escapeHtml(slide.notes || "")}</p>${next ? `<small>Next</small><h3>${escapeHtml(next.title || "")}</h3>` : "<small>End of deck</small>"}</aside></main><footer><button data-presenter-prev ${view._presenterIndex === 0 ? "disabled" : ""}>Previous</button><button data-presenter-next ${view._presenterIndex >= slides.length - 1 ? "disabled" : ""}>Next</button></footer></section>`;
}

function updatePresenterTimer(view) {
  const timer = $("[data-presenter-timer]", view);
  if (!timer || !view._presenterStarted) return;
  const elapsed = Math.floor((Date.now() - view._presenterStarted) / 1000);
  timer.textContent = `${Math.floor(elapsed / 60).toString().padStart(2, "0")}:${(elapsed % 60).toString().padStart(2, "0")}`;
}

function startPresenter(view, detail) {
  view._presenting = true;
  view._presenterIndex = 0;
  view._presenterStarted = Date.now();
  clearInterval(view._presenterTimer);
  view._presenterTimer = setInterval(() => updatePresenterTimer(view), 1000);
  renderArtifact(view, detail);
  updatePresenterTimer(view);
  $("[data-presenter-next]", view)?.focus();
}

function stopPresenter(view, detail) {
  clearInterval(view._presenterTimer);
  view._presenterTimer = null;
  view._presenting = false;
  renderArtifact(view, detail);
}

function renderEditor(kind, content) {
  const fields = [];
  const input = (path, label, value, rows = 1) => fields.push(`<label class="artifact-edit-field"><span>${label}</span>${rows > 1 ? `<textarea rows="${rows}" data-edit-path="${path}">${escapeHtml(value || "")}</textarea>` : `<input data-edit-path="${path}" value="${escapeHtml(value || "")}">`}</label>`);
  if (kind === "study_guide") { input("title", "Guide title", content.title); input("overview", "Overview", content.overview, 5); (content.core_concepts || []).forEach((item, i) => { input(`core_concepts.${i}.title`, `Section ${i + 1} title`, item.title); input(`core_concepts.${i}.body`, "Section content", item.body, 7); }); }
  if (kind === "flashcards") (content.cards || []).forEach((item, i) => { input(`cards.${i}.front`, `Card ${i + 1} front`, item.front, 3); input(`cards.${i}.back`, "Back", item.back, 4); input(`cards.${i}.explanation`, "Explanation", item.explanation, 3); });
  if (kind === "quiz") (content.questions || []).forEach((item, i) => { input(`questions.${i}.prompt`, `Question ${i + 1}`, item.prompt, 4); (item.choices || []).forEach((choice, j) => input(`questions.${i}.choices.${j}.text`, `Choice ${j + 1}`, choice.text)); input(`questions.${i}.explanation`, "Explanation", item.explanation, 3); });
  if (kind === "slide_deck") { input("title", "Deck title", content.title); (content.slides || []).forEach((slide, i) => { fields.push(`<div class="slide-edit-actions"><strong>Slide ${i + 1}</strong><button type="button" data-slide-move="up" data-slide-index="${i}">↑</button><button type="button" data-slide-move="down" data-slide-index="${i}">↓</button><button type="button" data-slide-duplicate data-slide-index="${i}">Duplicate</button><button type="button" data-slide-delete data-slide-index="${i}">Delete</button></div>`); input(`slides.${i}.title`, "Slide title", slide.title); (slide.body || []).forEach((block, j) => input(`slides.${i}.body.${j}.${block.type === "bullets" ? "items" : "text"}`, block.type === "bullets" ? "Bullets · one per line" : "Text", block.type === "bullets" ? (block.items || []).join("\n") : block.text, 5)); input(`slides.${i}.notes`, "Speaker notes", slide.notes, 4); }); fields.push('<button type="button" class="secondary-button" data-slide-add>+ Add slide</button>'); }
  return `<form class="artifact-editor"><header><div><h2>Edit ${escapeHtml(LABELS[kind])}</h2><p>Publishing creates a new immutable revision.</p></div><span id="artifactDraftStatus"></span></header>${fields.join("")}<footer><button type="button" class="ghost-button" data-cancel-artifact-edit>Cancel</button><button type="button" class="primary-button" data-publish-artifact-edit>Save new revision</button></footer></form>`;
}

function setPath(object, path, value) {
  const parts = path.split("."); let target = object;
  parts.slice(0, -1).forEach(part => { target = target[Number.isInteger(Number(part)) ? Number(part) : part]; });
  const key = parts.at(-1); const current = target[key]; target[key] = Array.isArray(current) ? value.split(/\r?\n/).filter(Boolean) : value;
}

async function saveProgress(view, detail) {
  const revision = detail.revision;
  await api(`/api/notebooks/${state.notebook.id}/artifacts/${detail.family.family_id}/revisions/${revision.id}/state`, { method: "PUT", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ state: detail.progress }) });
}

async function artifactClick(event) {
  const view = event.currentTarget; const familyId = view.dataset.familyId; const detail = state.artifactDetails.get(familyId); if (!detail) return;
  const revision = detail.revision;
  if (event.target.closest("[data-artifact-actions]")) {
    const button = event.target.closest("[data-artifact-actions]");
    return materialMenu(familyId, { anchor: button, returnFocus: button });
  }
  const revisionButton = event.target.closest("[data-revision-id]"); if (revisionButton) { view.dataset.revisionId = revisionButton.dataset.revisionId; state.artifactDetails.delete(familyId); loadArtifact(familyId, view, true); return; }
  if (event.target.closest("[data-edit-artifact]")) { view.dataset.editing = "true"; view._editContent = structuredClone(detail.draft?.content || revision.content); renderArtifact(view, detail); return; }
  if (event.target.closest("[data-cancel-artifact-edit]")) { view.dataset.editing = "false"; view._editContent = null; renderArtifact(view, detail); return; }
  if (event.target.closest("[data-publish-artifact-edit]")) { await publishEdit(view, detail); return; }
  if (event.target.closest("[data-delete-revision]")) { await deleteRevision(view, detail); return; }
  if (event.target.closest("[data-present-slides]")) { startPresenter(view, detail); return; }
  if (event.target.closest("[data-presenter-exit]")) { stopPresenter(view, detail); return; }
  if (event.target.closest("[data-presenter-fullscreen]")) { try { await view.requestFullscreen(); } catch (_) { toast("Fullscreen is unavailable", "warning"); } return; }
  if (event.target.closest("[data-presenter-prev]")) { view._presenterIndex -= 1; renderArtifact(view, detail); updatePresenterTimer(view); return; }
  if (event.target.closest("[data-presenter-next]")) { view._presenterIndex += 1; renderArtifact(view, detail); updatePresenterTimer(view); return; }
  const cancelJob = event.target.closest("[data-cancel-artifact-job]"); if (cancelJob) { await cancelArtifactJob(cancelJob.dataset.cancelArtifactJob); return; }
  const retryJob = event.target.closest("[data-retry-artifact-job]"); if (retryJob) { await retryArtifactJob(retryJob.dataset.retryArtifactJob, familyId, retryJob.dataset.familyType || detail.family.type); return; }
  if (event.target.closest("[data-export-pptx]")) { location.href = `/api/notebooks/${state.notebook.id}/artifacts/${familyId}/revisions/${revision.id}/export.pptx`; return; }
  if (event.target.closest("[data-card-flip]")) { view._cardFlipped = !view._cardFlipped; renderArtifact(view, detail); return; }
  if (event.target.closest("[data-card-prev]")) { view._cardIndex = Math.max(0, (view._cardIndex || 0) - 1); view._cardFlipped = false; renderArtifact(view, detail); return; }
  if (event.target.closest("[data-card-next]")) { view._cardIndex = Math.min((revision.content.cards || []).length - 1, (view._cardIndex || 0) + 1); view._cardFlipped = false; renderArtifact(view, detail); return; }
  if (event.target.closest("[data-card-shuffle]")) { view._cardOrder = [...cardOrder(view, revision.content.cards || [])].sort(() => Math.random() - .5); view._cardIndex = 0; view._cardFlipped = false; renderArtifact(view, detail); return; }
  const mastery = event.target.closest("[data-card-learning],[data-card-mastered]"); if (mastery) { const cards = revision.content.cards || []; const card = cards[cardOrder(view, cards)[view._cardIndex || 0]]; detail.progress.cards ||= {}; detail.progress.cards[card.id] = mastery.hasAttribute("data-card-mastered") ? "mastered" : "learning"; await saveProgress(view, detail); renderArtifact(view, detail); return; }
  if (event.target.closest("[data-start-quiz]")) { const attempt = await api(`/api/notebooks/${state.notebook.id}/artifacts/${familyId}/revisions/${revision.id}/attempts`, { method: "POST" }); view._quiz = { attempt, index: 0, answers: {} }; renderArtifact(view, detail); return; }
  if (event.target.closest("[data-quiz-prev]")) { view._quiz.index -= 1; renderArtifact(view, detail); return; }
  if (event.target.closest("[data-quiz-next]")) { view._quiz.index += 1; renderArtifact(view, detail); return; }
  if (event.target.closest("[data-submit-quiz]")) { view._quiz.result = await api(`/api/notebooks/${state.notebook.id}/artifacts/${familyId}/revisions/${revision.id}/attempts/${view._quiz.attempt.id}/submit`, jsonPost({ answers: view._quiz.answers })); renderArtifact(view, detail); return; }
  const selfMark = event.target.closest("[data-self-mark-question]"); if (selfMark) { view._quiz.result = await api(`/api/notebooks/${state.notebook.id}/artifacts/${familyId}/revisions/${revision.id}/attempts/${view._quiz.attempt.id}/mark`, jsonPost({ question_id: selfMark.dataset.selfMarkQuestion, correct: selfMark.dataset.correct === "true", source: "self" })); renderArtifact(view, detail); return; }
  const slideAdd = event.target.closest("[data-slide-add]"); if (slideAdd) { view._editContent.slides.push({ id: "", title: "New slide", body: [{ type: "bullets", items: [] }], layout: "bullets", notes: "", citations: [] }); renderArtifact(view, detail); return; }
  const slideDelete = event.target.closest("[data-slide-delete]"); if (slideDelete) { view._editContent.slides.splice(Number(slideDelete.dataset.slideIndex), 1); renderArtifact(view, detail); return; }
  const slideDuplicate = event.target.closest("[data-slide-duplicate]"); if (slideDuplicate) { const index = Number(slideDuplicate.dataset.slideIndex); view._editContent.slides.splice(index + 1, 0, structuredClone(view._editContent.slides[index])); renderArtifact(view, detail); return; }
  const move = event.target.closest("[data-slide-move]"); if (move) { const from = Number(move.dataset.slideIndex); const to = from + (move.dataset.slideMove === "up" ? -1 : 1); if (to >= 0 && to < view._editContent.slides.length) { const [slide] = view._editContent.slides.splice(from, 1); view._editContent.slides.splice(to, 0, slide); renderArtifact(view, detail); } }
}

async function artifactChange(event) {
  const view = event.currentTarget; const detail = state.artifactDetails.get(view.dataset.familyId); if (!detail) return;
  if (event.target.matches("[data-guide-section]")) { detail.progress.sections ||= {}; detail.progress.sections[event.target.dataset.guideSection] = event.target.value; await saveProgress(view, detail); }
  if (event.target.matches("[data-guide-mastery]")) { detail.progress.mastery ||= {}; detail.progress.mastery[event.target.dataset.guideMastery] = event.target.checked; await saveProgress(view, detail); }
  if (event.target.matches('[name="quiz-choice"]')) { const question = detail.revision.content.questions[view._quiz.index]; const checked = $$('[name="quiz-choice"]:checked', view).map(input => input.value); view._quiz.answers[question.id] = { choices: checked }; }
}

let draftTimer = 0;
function artifactInput(event) {
  const view = event.currentTarget; const detail = state.artifactDetails.get(view.dataset.familyId); if (!detail) return;
  if (event.target.matches("[data-quiz-text]")) { const question = detail.revision.content.questions[view._quiz.index]; view._quiz.answers[question.id] = { text: event.target.value }; return; }
  if (event.target.matches("[data-guide-recall]")) { detail.progress.recall ||= {}; detail.progress.recall[event.target.dataset.guideRecall] = event.target.value; clearTimeout(view._progressTimer); view._progressTimer = setTimeout(() => saveProgress(view, detail).catch(error => toast(error.message, "error")), 500); return; }
  if (!event.target.matches("[data-edit-path]")) return;
  setPath(view._editContent, event.target.dataset.editPath, event.target.value);
  if (detail.family.type !== "slide_deck") return;
  clearTimeout(draftTimer); $("#artifactDraftStatus", view).textContent = "Saving...";
  draftTimer = setTimeout(async () => { try { await saveDraft(view, detail); $("#artifactDraftStatus", view).textContent = "Draft saved"; } catch (_) { $("#artifactDraftStatus", view).textContent = "Save error"; } }, 650);
}

async function saveDraft(view, detail) {
  return api(`/api/notebooks/${state.notebook.id}/artifacts/${detail.family.family_id}/draft`, { method: "PUT", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ content: view._editContent, options: detail.family.options }) });
}

async function publishEdit(view, detail) {
  const button = $("[data-publish-artifact-edit]", view); button.disabled = true;
  try {
    await saveDraft(view, detail);
    await api(`/api/notebooks/${state.notebook.id}/artifacts/${detail.family.family_id}/draft/publish`, { method: "POST" });
    view.dataset.editing = "false"; view._editContent = null; state.artifactDetails.delete(detail.family.family_id);
    await callbacks.reload?.(); await loadArtifact(detail.family.family_id, view, true); toast("New revision published");
  } catch (error) { toast(error.message, "error"); button.disabled = false; }
}

export function initArtifactsUi(options = {}) {
  callbacks = options;
  const panel = $("#studioPanel");
  panel.addEventListener("click", event => {
    const launcher = event.target.closest("[data-artifact-kind]"); if (launcher) { openBuilder(launcher.dataset.artifactKind); return; }
    const open = event.target.closest("[data-open-artifact]"); if (open) { openArtifact(open.dataset.openArtifact); return; }
    const menu = event.target.closest("[data-artifact-menu]"); if (menu) materialMenu(menu.dataset.artifactMenu, { anchor: menu, returnFocus: menu });
    const cancel = event.target.closest("[data-cancel-artifact-job]"); if (cancel) cancelArtifactJob(cancel.dataset.cancelArtifactJob);
    const retry = event.target.closest("[data-retry-artifact-job]"); if (retry) retryArtifactJob(retry.dataset.retryArtifactJob, retry.dataset.familyId, retry.dataset.familyType);
  });
  panel.addEventListener("contextmenu", event => {
    const card = savedMaterialCard(event.target);
    if (!card) return;
    event.preventDefault();
    openSavedMaterialMenu(card, { x: event.clientX, y: event.clientY });
  });
  panel.addEventListener("keydown", event => {
    const card = savedMaterialCard(event.target);
    if (!card || (event.key !== "ContextMenu" && !(event.shiftKey && event.key === "F10"))) return;
    event.preventDefault();
    openSavedMaterialMenu(card, { anchor: card.querySelector(".saved-material-open") || card });
  });
  $("#savedMaterials").addEventListener("toggle", event => { if (!state.notebook) return; studio().saved_open = event.currentTarget.open; scheduleStudioSave(); });
  $("#builderDialog").addEventListener("cancel", event => { event.preventDefault(); studio().active_builder = ""; scheduleStudioSave(); renderApps(); });
  $("#builderDialog").addEventListener("click", event => { if (event.target === event.currentTarget) { studio().active_builder = ""; scheduleStudioSave(); renderApps(); } });
}
