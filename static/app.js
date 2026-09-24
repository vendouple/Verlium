import { $, $$, escapeHtml, markdown, formatDate, formatDuration, formatBytes, toast, confirmDialog, promptDialog, openPopupMenu } from "./dom.js";
import { api, jsonPatch, jsonPost } from "./api.js";
import { state, currentContext, isCurrent } from "./state.js";
import { adoptWorkspace, flushWorkspace, initWorkspace, renderWorkspace, activateTabByType, addTab } from "./workspace.js";
import { initPanels, togglePanel, expandPanel, isCollapsed } from "./panels.js";
import { initSourcesUi, renderSourceRows, sourceSessionsFor, previewSource } from "./sources-ui.js";
import { initTheme } from "./theme.js";
import { artifactView, clearArtifactViews, initArtifactsUi, openArtifact, renderApps } from "./artifacts-ui.js";

const transcriptionModeFallback = {
  "assemblyai/universal-3.5-pro": [
    { value: "standard", label: "Standard transcription", description: "No optional prompt or speaker labels." },
    { value: "prompting", label: "Prompting", description: "Use the vocabulary prompt to guide recognition." },
    { value: "diarization", label: "Speaker diarization", description: "Label each speaker in the transcript." },
    { value: "prompting_diarization", label: "Prompting and speaker diarization", description: "Use the vocabulary prompt and label each speaker." },
  ],
  "assemblyai/universal-2": [
    { value: "standard", label: "Standard transcription", description: "No optional prompt or speaker labels." },
    { value: "diarization", label: "Speaker diarization", description: "Label each speaker in the transcript." },
  ],
};

let clarifiedProgress = null;
let clarifiedProgressTimer = null;

function showPanel(name) {
  if (innerWidth > 920 && name !== "work" && isCollapsed(name)) expandPanel(name);
  $$(".mobile-panel").forEach(panel => panel.classList.toggle("active", panel.dataset.panel === name));
  $$('[data-mobile-panel]').forEach(button => button.classList.toggle("active", button.dataset.mobilePanel === name));
  $$('[data-mobile-panel]').forEach(button => button.setAttribute("aria-current", button.dataset.mobilePanel === name ? "page" : "false"));
}

function rememberDraft() {
  const context = currentContext();
  if (context) state.drafts.set(context.key, $("#questionInput").value);
}

function restoreDraft() {
  const context = currentContext();
  $("#questionInput").value = context ? state.drafts.get(context.key) || "" : "";
}

function applyNotebook(notebook, context) {
  if (!isCurrent(context)) return false;
  const preserveTranscriptScroll = state.notebook?.id === notebook.id
    && state.notebook?.active_session_id === notebook.active_session_id;
  // Background snapshots may predate chat selection. Keep the live chat identity.
  if (state.notebook.active_chat) {
    notebook.active_chat_id = state.notebook.active_chat_id;
    notebook.active_chat = state.notebook.active_chat;
  }
  state.notebook = notebook;
  adoptWorkspace(notebook);
  renderAll({ preserveTranscriptScroll });
  return true;
}

function setWorkTab(name) {
  if (name === "ask") activateTabByType("chat");
  else if (name === "guide") activateTabByType("notebook_summary");
}

function renderWave(level = 0) {
  const wave = $("#waveform");
  if (!wave.children.length) for (let i = 0; i < 36; i += 1) wave.append(document.createElement("i"));
  [...wave.children].forEach((bar, index) => {
    const idle = Math.sin(index * .75) * 3 + 7;
    const height = state.recording ? Math.random() * 13 + level * 85 : idle;
    bar.style.height = `${Math.max(3, height)}px`;
    bar.style.background = state.recording ? "#e66d4f" : "#a9b2ac";
  });
}

async function bootstrap() {
  const data = await api("/api/bootstrap");
  state.defaults = data.settings;
  state.openCodeModels = data.opencode_models || [];
  state.whisperModels = data.whisper_models || [];
  state.transcriptionModelOptions = { ...transcriptionModeFallback, ...(data.transcription_model_options || {}) };
  state.mcps = data.mcps || [];
  state.notebooks = data.notebooks || [];
  $("#backendStatus").classList.toggle("online", data.opencode_available);
  $("#backendStatus span").textContent = data.opencode_available ? "OpenCode ready" : "OpenCode unavailable";
  renderLibrary();
  renderSettings();
  renderWave();
  setWorkTab("ask");
  await refreshWhisperModels();
  const route = currentRoute();
  const requestedId = route.notebookId;
  const savedId = data.settings?.last_notebook_id;
  const initialId = [requestedId, savedId, state.notebooks[0]?.id]
    .find(id => id && state.notebooks.some(item => item.id === id));
  if (initialId) await loadNotebook(initialId, "", { recordOpen: true });
  else renderEmpty();
  if (route.library) openLibrary({ historyMode: "none" });
}

function renderEmpty() {
  rememberDraft();
  state.navigationVersion += 1;
  state.loadVersion += 1;
  adoptWorkspace(null);
  state.notebook = null;
  state.temporaryChat = null;
  state.clarificationJobs.clear();
  $("#emptyState").classList.remove("hidden");
  $("#notebookView").classList.add("hidden");
  $("#notebookTitle").value = "No notebook selected";
  renderSources();
  renderNotes();
  renderMcps();
  renderSettings();
  renderQuestions();
  renderRecording();
  renderClarifiedProgress();
  renderProcessButton();
  renderApps();
  renderWorkspace();
}

async function createNotebook() {
  rememberDraft();
  clearTimeout(state.indexTimer);
  flushWorkspace();
  const version = ++state.navigationVersion;
  state.loadVersion += 1;
  const notebook = await api("/api/notebooks", { method: "POST" });
  state.notebooks = await api("/api/notebooks");
  if (version !== state.navigationVersion) return;
  clearArtifactViews();
  state.notebook = notebook;
  restoreTemporaryChat(notebook.id);
  adoptWorkspace(notebook);
  closeLibrary({ historyMode: "none" });
  setRoute(`/notebooks/${notebook.id}`);
  renderAll({ preserveTranscriptScroll: false });
  restoreDraft();
  if (innerWidth < 921) showPanel("work");
}

function restoreTemporaryChat(notebookId) {
  if (state.temporaryActive.get(notebookId)) {
    if (!state.temporaryChats.has(notebookId)) {
      state.temporaryChats.set(notebookId, { id: "temporary", title: "Temporary chat", turns: [] });
    }
    state.temporaryChat = state.temporaryChats.get(notebookId);
  } else {
    state.temporaryChat = null;
  }
}

async function loadNotebook(id, sessionId = "", { refresh = false, recordOpen = false } = {}) {
  const original = currentContext();
  const version = ++state.loadVersion;
  const chatVersion = state.chatVersion;
  if (!refresh) { rememberDraft(); clearTimeout(state.indexTimer); state.navigationVersion += 1; flushWorkspace(); }
  const changedNotebook = state.notebook?.id !== id;
  const notebook = await api(recordOpen && !sessionId
    ? `/api/notebooks/${id}/open`
    : `/api/notebooks/${id}${sessionId ? `?session_id=${sessionId}` : ""}`,
  recordOpen && !sessionId ? { method: "POST" } : {});
  if (version !== state.loadVersion || (refresh && !isCurrent(original))) return;
  notebook.chats ||= [];
  if (!notebook.active_chat) {
    const chat = notebook.chats.length
      ? await api(`/api/notebooks/${id}/chats/${notebook.chats[0].id}`)
      : await api(`/api/notebooks/${id}/chats`, { method: "POST" });
    notebook.active_chat_id = chat.id;
    notebook.active_chat = chat;
    if (!notebook.chats.some(item => item.id === chat.id)) notebook.chats.push({ ...chat, message_count: (chat.turns || []).length * 2 });
  }
  if (version !== state.loadVersion || (refresh && !isCurrent(original))) return;
  const changedSession = state.notebook?.active_session_id !== notebook.active_session_id;
  const previousClarificationJobs = new Map(state.clarificationJobs);
  if (!changedNotebook && (refresh || chatVersion !== state.chatVersion) && state.notebook.active_chat) {
    notebook.active_chat_id = state.notebook.active_chat_id;
    notebook.active_chat = state.notebook.active_chat;
  }
  if (changedNotebook) clearArtifactViews();
  const preserveTranscriptScroll = refresh && state.notebook?.id === notebook.id
    && state.notebook?.active_session_id === notebook.active_session_id;
  state.notebook = notebook;
  if (changedNotebook || changedSession) {
    state.clarifiedDirty = false;
    state.clarifiedRevision = null;
    state.processSourceIds = null;
  }
  if (changedNotebook) {
    restoreTemporaryChat(notebook.id);
    state.chatScope = null;
  }
  state.retranscriptionJobs.clear();
  state.clarificationJobs.clear();
  for (const job of notebook.jobs_active || []) {
    if (job.kind === "retranscription" && job.target_id) state.retranscriptionJobs.set(job.target_id, job);
    if (job.kind === "clarification" && job.target_id) state.clarificationJobs.set(job.target_id, job);
  }
  adoptWorkspace(notebook);
  if (changedNotebook || !notebook.sources?.some(source => source.id === state.activeSourceId)) state.activeSourceId = null;
  renderAll({ preserveTranscriptScroll });
  for (const previous of previousClarificationJobs.values()) {
    const finished = (notebook.jobs || []).find(job => job.id === previous.id);
    if (!finished || !["succeeded", "failed", "interrupted", "cancelled"].includes(finished.status)
        || state.clarificationJobs.has(previous.target_id)) continue;
    if (!isCurrent({ notebookId: notebook.id, sessionId: previous.target_id })) continue;
    if (finished.status === "succeeded") {
      state.clarifiedDirty = false;
      renderClarifiedEditor();
      activateTranscriptPane("processed");
      toast("Processed transcript finished");
    } else {
      toast(finished.error || "Transcript processing did not finish", "error");
    }
  }
  if (!refresh) restoreDraft();
}

function transcriptScrollSnapshot() {
  return [".transcript-workspace", ".transcript-pane", ".transcript-list"].flatMap(selector =>
    $$(selector, $("#transcriptView")).map(element => ({ element, top: element.scrollTop, left: element.scrollLeft })));
}

function renderAll({ preserveTranscriptScroll = true } = {}) {
  const scrollSnapshot = preserveTranscriptScroll ? transcriptScrollSnapshot() : [];
  $("#emptyState").classList.toggle("hidden", Boolean(state.notebook));
  $("#notebookView").classList.toggle("hidden", !state.notebook);
  renderNotebook();
  renderSources();
  renderMcps();
  renderNotes();
  renderLibrary();
  renderSettings();
  renderRecording();
  renderApps();
  renderWorkspace();
  scrollSnapshot.forEach(({ element, top, left }) => {
    element.scrollTop = top;
    element.scrollLeft = left;
  });
  scheduleIndexPoll();
}

function transcriptRows(segments = [], focusedIds = new Set()) {
  return segments.map(segment => `<div class="transcript-row${focusedIds.has(segment.id) ? " cited" : ""}" data-segment-id="${escapeHtml(segment.id || "")}"><time>${escapeHtml(segment.clock)}</time><span class="speaker-label">${escapeHtml(segment.speaker || "Speaker 1")}</span><p>${escapeHtml(segment.text)}</p></div>`).join("");
}

function renderTranscriptRows(stream, segments = [], focusedIds = new Set()) {
  if (!stream) return;
  const selection = window.getSelection?.();
  if (selection && !selection.isCollapsed
      && (stream.contains(selection.anchorNode) || stream.contains(selection.focusNode))) return;
  const markup = transcriptRows(segments, focusedIds);
  if (stream.innerHTML !== markup) stream.innerHTML = markup;
}

function transcriptStatusLabel(session) {
  const labels = { draft: "Draft", stopped: "Stopped · finish required", complete: "Complete",
    transcribed: "Transcribed", recording: "Recording", paused: "Paused" };
  const status = session.status || "draft";
  return labels[status] || status.replace(/^./, letter => letter.toUpperCase());
}

function renderTranscriptLibrary() {
  const list = $("#transcriptList");
  if (!list || !state.notebook) return;
  const query = (state.transcriptSearch || "").trim().toLowerCase();
  const sessions = state.notebook.sessions || [];
  const filtered = sessions.filter(session => !query
    || session.title.toLowerCase().includes(query)
    || (session.topic || "").toLowerCase().includes(query));
  if (!filtered.length) {
    list.innerHTML = `<p class="transcript-empty">${sessions.length ? "No transcripts match this search." : "No transcripts yet. Start a recording to create the first one."}</p>`;
    return;
  }
  const markup = filtered.map(session => {
    const active = session.id === state.notebook.active_session_id;
    const recording = session.id === state.notebook.recording_session_id;
    const clarified = session.has_clarified ? (session.clarified_stale ? " · clarified stale" : " · clarified") : "";
    return `<button type="button" class="transcript-card${active ? " active" : ""}" data-open-transcript="${escapeHtml(session.id)}" aria-pressed="${active}" title="Open transcript · right-click or Shift+F10 for actions">
      <span class="transcript-card-top"><strong>${escapeHtml(session.title)}</strong>${recording ? '<span class="live-dot" aria-label="Recording in progress"></span>' : ""}</span>
      <span class="transcript-card-meta">${escapeHtml(transcriptStatusLabel(session))} · ${formatDuration(session.duration_seconds)} · ${session.segment_count} segments${clarified}</span>
      <span class="transcript-card-meta">${escapeHtml(formatDate(session.updated_at || session.created_at))}${session.enabled_as_source ? " · used as source" : " · not a source"}</span>
    </button>`;
  }).join("");
  if (list.innerHTML === markup) return;
  const template = document.createElement("div");
  template.innerHTML = markup;
  const existing = new Map([...list.children].map(card => [card.dataset.openTranscript, card]));
  for (const [index, next] of [...template.children].entries()) {
    const card = existing.get(next.dataset.openTranscript);
    if (!card) { list.insertBefore(next, list.children[index] || null); continue; }
    existing.delete(next.dataset.openTranscript);
    if (card.className !== next.className) card.className = next.className;
    card.setAttribute("aria-pressed", next.getAttribute("aria-pressed"));
    const currentTop = card.querySelector(".transcript-card-top");
    const updatedTop = next.querySelector(".transcript-card-top");
    if (currentTop.innerHTML !== updatedTop.innerHTML) currentTop.innerHTML = updatedTop.innerHTML;
    const currentMeta = card.querySelectorAll(".transcript-card-meta");
    const updatedMeta = next.querySelectorAll(".transcript-card-meta");
    for (let index = 0; index < updatedMeta.length; index += 1) {
      if (currentMeta[index]?.innerHTML !== updatedMeta[index].innerHTML) currentMeta[index].innerHTML = updatedMeta[index].innerHTML;
    }
    if (card !== list.children[index]) list.insertBefore(card, list.children[index] || null);
  }
  for (const card of existing.values()) card.remove();
}

function transcriptMenuItems(session) {
  const recording = state.capture?.sessionId === session.id
    || ["recording", "paused", "stopping", "draining", "finishing"].includes(session.status);
  return [
    { label: "Open transcript", action: () => selectTranscript(session.id) },
    { label: "Rename", action: () => renameSession(session.id, session.title) },
    { separator: true },
    { label: "Delete transcript", danger: true, disabled: recording, action: () => removeSession(session.id) },
  ];
}

function openTranscriptMenu(card, options = {}) {
  const session = state.notebook?.sessions?.find(item => item.id === card?.dataset.openTranscript);
  if (!session) return;
  openPopupMenu($("#popupMenu"), transcriptMenuItems(session), {
    ...options, closeOnScroll: false, returnFocus: card,
    label: `Transcript actions for ${session.title}`,
  });
}

function renderClarifiedEditor() {
  const editor = $("#clarifiedEditor");
  if (!editor || !state.notebook || state.clarifiedDirty || editor.contains(document.activeElement)) return;
  const clarified = state.notebook.clarified_transcript || {};
  state.clarifiedRevision = Number.isInteger(clarified.revision) ? clarified.revision : null;
  const notice = $("#clarifiedNotice");
  if (notice) {
    const stale = Boolean(clarified.stale);
    notice.classList.toggle("warning", stale);
    notice.textContent = stale
      ? "This processed version was built from a different transcription run. Process it again to use the current run."
      : "Edits are saved to this notebook. The raw transcript stays immutable.";
  }
  const segments = Array.isArray(clarified.segments) ? clarified.segments : [];
  if (!segments.length) {
    editor.innerHTML = '<p class="transcript-empty">No processed transcript yet. Process the raw transcript to create one.</p>';
  } else {
    editor.innerHTML = segments.map((segment, index) => `<div class="clarify-row" data-clarify-index="${index}">
      <span class="clarify-clock">${escapeHtml(segment.clock || "")}</span>
      <input class="clarify-speaker" data-clarify-field="speaker" value="${escapeHtml(segment.speaker || "")}" aria-label="Speaker for segment ${index + 1}">
      <textarea class="clarify-text" data-clarify-field="text" rows="2" aria-label="Text for segment ${index + 1}">${escapeHtml(segment.text || "")}</textarea>
    </div>`).join("");
  }
  $("#saveClarifiedButton").disabled = !state.clarifiedDirty;
}

function activeClarificationJob() {
  const sessionId = state.notebook?.active_session_id;
  return sessionId ? state.clarificationJobs.get(sessionId) || null : null;
}

function clarificationContextMatches(context) {
  const current = currentContext();
  const job = activeClarificationJob();
  return Boolean(context && current && job
    && !["succeeded", "failed", "interrupted", "cancelled"].includes(job.status)
    && context.notebookId === current.notebookId
    && context.sessionId === current.sessionId
    && job.target_id === current.sessionId);
}

function syncClarifiedProgress() {
  const job = activeClarificationJob();
  if (!job || ["succeeded", "failed", "interrupted", "cancelled"].includes(job.status)) {
    if (clarifiedProgress) {
      clearInterval(clarifiedProgressTimer);
      clarifiedProgressTimer = null;
      clarifiedProgress = null;
    }
    return;
  }
  if (clarifiedProgress?.jobId === job.id) return;
  clearInterval(clarifiedProgressTimer);
  const createdAt = Date.parse(job.created_at || "");
  clarifiedProgress = {
    notebookId: state.notebook.id,
    sessionId: job.target_id,
    jobId: job.id,
    startedAt: Number.isFinite(createdAt) ? createdAt : Date.now(),
  };
  clarifiedProgressTimer = setInterval(renderClarifiedProgress, 1000);
}

function renderClarifiedProgress() {
  const progress = $("#clarifiedProgress");
  if (!progress) return;
  syncClarifiedProgress();
  const active = clarificationContextMatches(currentContext());
  progress.classList.toggle("hidden", !active);
  if (!active) {
    progress.removeAttribute("aria-busy");
    return;
  }
  progress.setAttribute("aria-busy", "true");
  const job = activeClarificationJob();
  const value = Math.max(0, Math.min(100, Number(job?.progress || 0)));
  const elapsed = Math.max(0, Math.floor((Date.now() - clarifiedProgress.startedAt) / 1000));
  const elapsedNode = $("#clarifiedProgressElapsed");
  if (elapsedNode) elapsedNode.textContent = `${Math.round(value)}% · ${elapsed}s`;
  const bar = progress.querySelector(".clarified-progress-track i");
  if (bar) {
    bar.classList.toggle("determinate", value > 0);
    bar.style.width = value > 0 ? `${Math.max(4, value)}%` : "";
  }
  const title = $("#clarifiedProgressTitle");
  if (title) title.textContent = job?.stage || "Processing transcript…";
  const detail = $("#clarifiedProgressDetail");
  if (detail) detail.textContent = elapsed >= 15
    ? "Still working in the background. Large transcripts can take a little while."
    : "The model is working in the background; you can keep using the notebook.";
}

function renderProcessButton() {
  const button = $("#processTranscriptButton");
  if (!button) return;
  syncClarifiedProgress();
  const active = clarificationContextMatches(currentContext());
  button.disabled = active;
  button.textContent = active ? "Processing…" : "✦ Process transcript";
  if (active) button.setAttribute("aria-busy", "true");
  else button.removeAttribute("aria-busy");
}

function startClarifiedProgress(context, job = null) {
  const provisional = job || {
    id: `pending-${Date.now()}`,
    target_id: context.sessionId,
    status: "running",
    progress: 0,
    stage: "Submitting request",
    created_at: new Date().toISOString(),
  };
  state.clarificationJobs.set(context.sessionId, provisional);
  clearInterval(clarifiedProgressTimer);
  clarifiedProgress = {
    notebookId: context.notebookId,
    sessionId: context.sessionId,
    jobId: provisional.id,
    startedAt: Date.parse(provisional.created_at) || Date.now(),
  };
  renderClarifiedProgress();
  clarifiedProgressTimer = setInterval(renderClarifiedProgress, 1000);
}

function stopClarifiedProgress(context, jobId = "") {
  if (!clarifiedProgress) {
    if (context) {
      const activeJob = state.clarificationJobs.get(context.sessionId);
      if (!jobId || activeJob?.id === jobId) state.clarificationJobs.delete(context.sessionId);
    }
    renderClarifiedProgress();
    renderProcessButton();
    return;
  }
  if (context && (context.notebookId !== clarifiedProgress.notebookId
      || context.sessionId !== clarifiedProgress.sessionId)) return;
  if (jobId && clarifiedProgress.jobId !== jobId) return;
  clearInterval(clarifiedProgressTimer);
  clarifiedProgressTimer = null;
  clarifiedProgress = null;
  if (context) state.clarificationJobs.delete(context.sessionId);
  renderClarifiedProgress();
  renderProcessButton();
}

function renderTranscriptDetail() {
  if (!state.notebook) return;
  renderClarifiedEditor();
  renderProcessScopeButton();
  renderClarifiedProgress();
  renderProcessButton();
  const summary = state.notebook.notes_markdown || "";
  $("#sessionSummaryPlaceholder")?.classList.toggle("hidden", Boolean(summary));
  if ($("#sessionSummaryContent")) $("#sessionSummaryContent").innerHTML = markdown(summary);
  renderRetranscriptionButton();
}

function renderRetranscriptionButton() {
  const button = $("#retranscribeRunButton");
  if (!button) return;
  const job = state.retranscriptionJobs.get(state.notebook?.active_session_id);
  button.disabled = Boolean(job);
  button.textContent = job ? `${job.stage || "Re-transcribing"} · ${Number(job.progress || 0)}%` : "↻ Re-transcribe";
}

function effectiveProcessSourceIds() {
  if (Array.isArray(state.processSourceIds)) return state.processSourceIds;
  return (state.notebook?.sources || []).filter(source => source.enabled).map(source => source.id);
}

function renderProcessScopeButton() {
  const button = $("#processScope");
  if (!button) return;
  const count = effectiveProcessSourceIds().length;
  button.textContent = `${count} reference source${count === 1 ? "" : "s"}`;
}

function collectClarifiedSegments() {
  return $$("#clarifiedEditor .clarify-row").map(row => ({
    clock: row.querySelector(".clarify-clock")?.textContent || "",
    speaker: row.querySelector('[data-clarify-field="speaker"]')?.value || "",
    text: row.querySelector('[data-clarify-field="text"]')?.value || "",
  })).filter(segment => segment.text || segment.speaker);
}

function activateTranscriptPane(name) {
  name = ({ transcript: "raw", clarified: "processed" })[name] || name;
  $$('[data-transcript-tab]').forEach(item => {
    const active = item.dataset.transcriptTab === name;
    item.classList.toggle("active", active);
    item.setAttribute("aria-selected", String(active));
    item.tabIndex = active ? 0 : -1;
  });
  $$('[data-transcript-content]').forEach(view => {
    const active = view.dataset.transcriptContent === name;
    view.classList.toggle("active", active);
    view.hidden = !active;
  });
}

function openTranscriptTab() {
  if (!state.workspace) return;
  if (!state.workspace.groups.some(group => group.tabs.some(tab => tab.type === "transcript"))) addTab("transcript");
  activateTabByType("transcript");
  if (innerWidth <= 920) showPanel("work");
}

async function selectTranscript(sessionId) {
  if (!state.notebook) return;
  if (state.notebook.active_session_id !== sessionId) await activateSession(sessionId);
  openTranscriptTab();
}

async function newRecording() {
  if (!state.notebook) await createNotebook();
  if (!state.notebook) return;
  openTranscriptTab();
  if (state.capture) { toast("A recording is already in progress"); return; }
  await startRecording();
}

async function saveClarified() {
  if (!state.notebook?.active_session_id) return toast("Record or select a transcript first", "warning");
  const context = currentContext();
  const body = { segments: collectClarifiedSegments() };
  if (state.clarifiedRevision !== null) body.expected_revision = state.clarifiedRevision;
  try {
    const result = await api(`/api/notebooks/${context.notebookId}/sessions/${context.sessionId}/clarified`, jsonPatch(body));
    state.clarifiedDirty = false;
    if (isCurrent(context)) applyNotebook(result.notebook, context);
    toast("Processed transcript saved");
  } catch (error) { toast(error.message, "error"); }
}

async function generateClarified() {
  if (!state.notebook?.active_session_id) return toast("Record or select a transcript first", "warning");
  const context = currentContext();
  const sessionId = context.sessionId;
  const activeJob = state.clarificationJobs.get(sessionId);
  if (activeJob && !["succeeded", "failed", "interrupted", "cancelled"].includes(activeJob.status)) {
    renderClarifiedProgress();
    renderProcessButton();
    return;
  }
  const button = $("#processTranscriptButton");
  startClarifiedProgress(context);
  const requestJobId = clarifiedProgress?.jobId || "";
  let backgroundAccepted = false;
  button.disabled = true;
  button.textContent = "Processing…";
  button.setAttribute("aria-busy", "true");
  try {
    const result = await api(`/api/notebooks/${context.notebookId}/sessions/${sessionId}/clarified/generate`, jsonPost({
      instruction: $("#clarifyInstruction").value.trim(),
      source_ids: effectiveProcessSourceIds(),
      background: true,
    }));
    if (result.job) {
      backgroundAccepted = true;
      const persistedJob = (result.notebook?.jobs || []).find(job => job.id === result.job.id) || result.job;
      if (["succeeded", "failed", "interrupted", "cancelled"].includes(persistedJob.status)) {
        stopClarifiedProgress(context);
        if (persistedJob.status === "succeeded") {
          state.clarifiedDirty = false;
          if (isCurrent(context) && result.notebook) applyNotebook(result.notebook, context);
          renderClarifiedEditor();
          activateTranscriptPane("processed");
          toast("Processed transcript finished");
        } else {
          toast(persistedJob.error || "Transcript processing did not finish", "error");
        }
      } else {
        state.clarificationJobs.set(sessionId, persistedJob);
        startClarifiedProgress(context, persistedJob);
        if (isCurrent(context) && result.notebook) applyNotebook(result.notebook, context);
        renderTranscriptDetail();
        scheduleIndexPoll();
        toast("Transcript processing started in the background");
      }
    } else {
      state.clarifiedDirty = false;
      if (isCurrent(context)) {
        applyNotebook(result.notebook, context);
        activateTranscriptPane("processed");
      }
      toast("Processed transcript generated");
    }
  } catch (error) { toast(error.message, "error"); }
  finally {
    if (!backgroundAccepted) stopClarifiedProgress(context, requestJobId);
  }
}

async function resummarizeSession(sessionId) {
  if (!state.notebook) return;
  if (state.capture && state.capture.sessionId === sessionId) return toast("Wait until this recording has stopped and saved", "warning");
  const button = $("#generateSessionSummaryButton");
  button.disabled = true;
  button.textContent = "Generating...";
  try {
    await activateSession(sessionId);
    await refreshSessionNotes(true);
    activateTranscriptPane("summary");
  } finally {
    button.disabled = false;
    button.textContent = "✦ Generate summary";
  }
}

async function retranscribeRun(sessionId) {
  if (!state.notebook) return;
  if (state.capture && state.capture.sessionId === sessionId) return toast("Wait until this recording has stopped and saved", "warning");
  const context = currentContext();
  const session = state.notebook.sessions.find(item => item.id === sessionId);
  if (!session?.audio_file) return toast("This transcript has no saved audio", "warning");
  const activeJob = state.retranscriptionJobs.get(sessionId);
  if (activeJob) return toast(`Re-transcription is already ${activeJob.status || "running"}.`, "warning");
  try {
    await saveSettings({ quiet: true });
    const result = await api(`/api/notebooks/${context.notebookId}/sessions/${sessionId}/retranscriptions`, jsonPost({ language: $("#languageInput").value || "auto" }));
    if (result.job) state.retranscriptionJobs.set(sessionId, result.job);
    renderSources();
    renderRetranscriptionButton();
    toast("Re-transcription started. Previous runs are preserved.");
    watchRetranscription(context, sessionId, result.job?.id || "");
  } catch (error) { toast(error.message, "error"); }
}

async function watchRetranscription(context, sessionId, jobId) {
  for (let attempt = 0; attempt < 600; attempt += 1) {
    await new Promise(resolve => setTimeout(resolve, 2000));
    if (state.notebook?.id !== context.notebookId) return;
    let jobs;
    try { jobs = await api(`/api/notebooks/${context.notebookId}/retranscriptions`); } catch (_) { continue; }
    const job = jobs.find(item => item.id === jobId) || jobs[jobs.length - 1];
    if (!job) continue;
    state.retranscriptionJobs.set(sessionId, job);
    renderSources();
    renderRetranscriptionButton();
    if (job.status === "succeeded") {
      if (state.notebook?.id === context.notebookId) {
        await loadNotebook(context.notebookId, state.notebook.active_session_id, { refresh: true });
        state.retranscriptionJobs.delete(sessionId);
        renderSources();
        renderRetranscriptionButton();
        toast("Re-transcription finished. The previous runs remain saved in history.");
      }
      return;
    }
    if (["failed", "interrupted", "cancelled"].includes(job.status)) {
      state.retranscriptionJobs.delete(sessionId);
      renderSources();
      renderRetranscriptionButton();
      toast(job.error || "Re-transcription did not finish. Check the model and try again.", "error");
      return;
    }
  }
}

function renderNotebook() {
  if (!state.notebook) return;
  const notebook = state.notebook;
  if (document.activeElement !== $("#notebookTitle")) $("#notebookTitle").value = notebook.title;
  if (document.activeElement !== $("#lectureTitle")) $("#lectureTitle").value = notebook.session_title || "Untitled session";
  $("#lectureDate").textContent = formatDate(notebook.active_session?.created_at || notebook.created_at);
  $("#lectureDuration").textContent = formatDuration(notebook.duration_seconds);
  $("#transcriptIntro").classList.toggle("hidden", (notebook.transcript || []).length > 0);
  renderTranscriptRows($("#transcriptStream"), notebook.transcript?.length
    ? notebook.transcript : notebook.active_session?.raw_transcript || []);
  renderTranscriptLibrary();
  renderTranscriptDetail();
  const status = notebook.status || "draft";
  const language = notebook.active_session?.detected_language;
  $("#recordStatus").textContent = (status === "stopped" ? "Stopped · finish required" : status.replace(/^./, letter => letter.toUpperCase())) + (language ? ` · ${language.toUpperCase()} detected` : "");
  $("#finishBanner").classList.toggle("hidden", status !== "stopped" || Boolean(state.capture));
  renderQuestions();
}

function renderSources() {
  const sources = state.notebook?.sources || [];
  const sourceSessions = state.notebook ? sourceSessionsFor(state.notebook) : [];
  const enabled = sources.filter(source => source.enabled).length + sourceSessions.filter(session => session.enabled_as_source).length;
  const total = sources.length + sourceSessions.length;
  $("#sourceTotal").textContent = sources.length + sourceSessions.length;
  $("#sourceCount").textContent = `${enabled} of ${total} selected`;
  $("#sourceSelectionAction").textContent = total && enabled === total ? "Deselect all sources" : "Select all sources";
  $("#allSourcesButton").classList.toggle("active", Boolean(total) && enabled === total);
  const scope = effectiveChatScope();
  const scoped = scope.source_ids.length + scope.transcript_run_ids.length;
  $("#askScope").textContent = `${scoped} source${scoped === 1 ? "" : "s"} for this question`;
  $("#webSearchToggle").checked = Boolean(state.notebook?.web_search);
  $("#citationsToggle").checked = state.notebook?.citations_enabled !== false;
  $("#inlineChatImagesToggle").checked = Boolean(state.notebook?.inline_chat_images_enabled);
  document.documentElement.classList.toggle("citations-hidden", state.notebook?.citations_enabled === false);
  renderSourceRows();
}

function renderMcps() {
  const enabled = new Set(state.notebook?.enabled_mcps || []);
  $("#mcpCount").textContent = `${enabled.size} enabled`;
  const markup = state.mcps.map(mcp => `<label class="mcp-item"><input type="checkbox" data-mcp="${escapeHtml(mcp.name)}" ${enabled.has(mcp.name) ? "checked" : ""} ${!mcp.globally_enabled ? "disabled" : ""}><span>${escapeHtml(mcp.name)}</span><em>${mcp.globally_enabled ? escapeHtml(mcp.kind) : "disabled globally"}</em></label>`).join("");
  if ($("#mcpList").innerHTML !== markup) $("#mcpList").innerHTML = markup;
}

function renderNotes() {
  const summary = state.notebook?.notebook_summary || {};
  const notes = summary.notes_markdown || state.notebook?.notes_markdown || state.notebook?.legacy_notes_markdown || "";
  $("#notesPlaceholder").classList.toggle("hidden", Boolean(notes));
  $("#notesContent").innerHTML = markdown(notes);
  const citations = summary.citations?.length ? summary.citations : (state.notebook?.citations || []);
  $("#citationCount").textContent = citations.length;
  $("#citationsBlock").classList.toggle("hidden", !citations.length);
  $("#citationList").innerHTML = citations.map(citation => `<article class="citation-card" data-citation="${escapeHtml(citation.id)}"><strong>${escapeHtml(citation.label)}</strong><small>${citation.url ? "Web source" : escapeHtml(citation.id)}</small>${citation.quote ? `<p>${escapeHtml(citation.quote)}</p>` : ""}</article>`).join("");
}

function renderQuestions() {
  const chat = state.temporaryChat || state.notebook?.active_chat || { turns: [] };
  const context = currentContext();
  const turns = [...(chat.turns || [])];
  // A poll can carry a snapshot from before the streamed final turn was saved.
  for (const turn of state.completedTurns.get(`${context?.notebookId}:${context?.chatId}`) || []) {
    if (!turns.some(item => item.id === turn.id)) turns.push(turn);
  }
  $("#questionCount").textContent = turns.length;
  $("#activeChatTitle").textContent = chat.title || "New chat";
  const temporaryButton = $("#temporaryChatButton");
  temporaryButton?.setAttribute("aria-pressed", String(Boolean(state.temporaryChat)));
  temporaryButton?.classList.toggle("active", Boolean(state.temporaryChat));
  const chatMarkup = `<button class="chat-item ${state.temporaryChat ? "active" : ""}" data-open-temporary><strong>Temporary chat</strong><small>Not saved</small></button>` + (state.notebook?.chats || []).map(item => `<div class="chat-row"><button class="chat-item ${!state.temporaryChat && state.notebook.active_chat_id === item.id ? "active" : ""}" data-open-chat="${item.id}"><strong>${escapeHtml(item.title)}</strong><small>${item.message_count || 0} messages</small></button><button data-delete-chat="${item.id}" aria-label="Delete chat">×</button></div>`).join("");
  if ($("#chatList").innerHTML !== chatMarkup) $("#chatList").innerHTML = chatMarkup;
  const request = context && state.askRequests.get(context.key);
  const pending = request ? `<div class="question-turn pending-turn"><div class="question">${escapeHtml(request.question)}</div>${request.status === "error" ? `<div class="ask-error" role="alert"><p>${escapeHtml(request.error)}</p><button data-retry-question>Retry question</button></div>` : `<div class="ask-activity" role="status"><span class="activity-spinner"></span><div>${request.activities.slice(-5).map(item => `<small>${escapeHtml(item)}</small>`).join("")}</div></div>`}</div>` : "";
  const thread = $("#questionThread");
  const nearBottom = thread.scrollHeight - thread.scrollTop - thread.clientHeight < 90;
  const scrollTop = thread.scrollTop;
  const threadMarkup = (!turns.length && !pending ? '<div class="ask-intro"><span class="intro-mark" aria-hidden="true">V</span><h3>What would you like to explore?</h3><p>Ask questions, connect ideas, make a study plan, or request a generated visual. Answers draw on your selected sources, with evidence you can check.</p><div class="suggested-questions"><button data-prompt="What are the key ideas in my selected sources?">Find the key ideas</button><button data-prompt="Create a useful visual that explains the key relationships in my selected sources.">Create a visual</button></div></div>' : "") + turns.map(turn => `<div class="question-turn"><div class="question">${escapeHtml(turn.question)}</div><div class="answer markdown">${markdown(turn.answer_markdown)}</div>${turn.generated_image?.id ? `<figure class="chat-generated-image"><img src="/api/notebooks/${state.notebook.id}/assets/${escapeHtml(turn.generated_image.id)}" alt="${escapeHtml(turn.generated_image.label || "Generated visual")}"><figcaption>${escapeHtml(turn.generated_image.label || "Generated visual")}</figcaption></figure>` : turn.image_generation_error ? `<div class="infographic-notice">${escapeHtml(turn.image_generation_error)} <button data-open-image-settings>Open Image generation</button></div>` : ""}</div>`).join("") + pending;
  const selection = window.getSelection?.();
  const selectingText = selection && !selection.isCollapsed && (thread.contains(selection.anchorNode) || thread.contains(selection.focusNode));
  if (thread.innerHTML !== threadMarkup && !selectingText) thread.innerHTML = threadMarkup;
  thread.scrollTop = nearBottom ? thread.scrollHeight : scrollTop;
  $("#askForm button[type=submit]").disabled = !state.notebook || [...state.askRequests.values()].some(item => item.status === "pending" && item.notebookId === context?.notebookId && item.chatId === context?.chatId);
}

function renderLibrary(filter = "") {
  state.libraryQuery = filter;
  const query = filter.toLowerCase();
  const notebooks = state.notebooks.filter(item => !query || `${item.title} ${item.topic}`.toLowerCase().includes(query));
  $("#lectureList").innerHTML = notebooks.length ? notebooks.map(item => `<article class="lecture-card ${state.notebook?.id === item.id ? "active" : ""}" data-notebook-id="${item.id}">
    <button class="lecture-open" data-open-notebook="${item.id}">
      <span class="lecture-cover" aria-hidden="true">${escapeHtml(item.emoji || "V")}</span>
      <span class="lecture-copy"><strong>${escapeHtml(item.title)}</strong><p>${escapeHtml(item.topic || "Ready for sources, transcripts, and notes")}</p><small>${formatDate(item.last_opened_at || item.updated_at)} · ${item.session_count} transcripts · ${item.source_count} sources · ${item.artifact_count || 0} materials</small></span>
    </button>
    <div class="lecture-actions"><button data-duplicate-notebook="${item.id}" title="Duplicate notebook" aria-label="Duplicate ${escapeHtml(item.title)}">Duplicate</button><button class="lecture-delete" data-delete-notebook="${item.id}" title="Delete notebook" aria-label="Delete ${escapeHtml(item.title)}">Delete</button></div>
  </article>`).join("") : `<div class="library-empty"><span aria-hidden="true">⌕</span><h2>${state.notebooks.length ? "No matching notebooks" : "Your first notebook starts here"}</h2><p>${state.notebooks.length ? "Try a title or transcript topic." : "Create a notebook to collect sources, record lectures, and make study materials."}</p></div>`;
}

function currentSettings() {
  return { ...state.defaults, ...(state.notebook?.config || {}) };
}

function ensureOption(select, value) {
  if (value && ![...select.options].some(option => option.value === value)) select.add(new Option(value, value));
}

function modelSelectOptions() {
  return state.openCodeModels.map(model => `<option value="${escapeHtml(model.id)}">${escapeHtml(model.name)} · ${escapeHtml(model.provider)}</option>`).join("");
}

function renderModelMeta(field) {
  const select = $(`[name="${field}"]`);
  const model = state.openCodeModels.find(item => item.id === select.value);
  const target = $(`[data-model-meta="${field}"]`);
  if (!model) { target.innerHTML = '<span>Metadata unavailable</span>'; return; }
  const context = model.context ? `${new Intl.NumberFormat().format(model.context)} context` : "Context unknown";
  const image = model.image ? "Image input" : model.image_known ? "No image input" : "Image unknown";
  target.innerHTML = `<span>${escapeHtml(context)}</span><span class="${model.image ? "yes" : "no"}">${image}</span><span class="${model.reasoning ? "yes" : ""}">${model.reasoning ? "Reasoning" : "Standard"}</span>`;
}

function renderSettings() {
  if (!state.defaults) return;
  const owner = state.notebook?.id || "defaults";
  const changed = state.settingsOwner !== owner;
  if (!changed && (state.settingsDirty || document.activeElement?.closest(
    "#openCodeSettingsForm, #transcriptionSettingsForm, #embeddingSettingsForm, #imageSettingsForm"))) return;
  if (changed) {
    $("#embeddingApiKey").value = "";
    $("#embeddingClearKey").checked = false;
    $("#embeddingTestResult").textContent = "";
    $("#imageApiKey").value = "";
    $("#imageClearKey").checked = false;
    $("#imageTestResult").textContent = "";
    $("#transcriptionApiKey").value = "";
    $("#transcriptionClearKey").checked = false;
    state.settingsDirty = false;
  }
  state.settingsOwner = owner;
  const settings = currentSettings();
  const options = modelSelectOptions();
  const fields = { index_model: "#indexModel", ask_model: "#askModel", study_model: "#studyModel", apps_model: "#appsModel" };
  Object.entries(fields).forEach(([field, selector]) => {
    const select = $(selector);
    select.innerHTML = options;
    ensureOption(select, settings[field]);
    select.value = settings[field];
    renderModelMeta(field);
  });
  renderAppsReasoning(settings);
  const whisper = $("#whisperSelect");
  const configuredWhisper = settings.whisper_model;
  const configuredModel = state.whisperModels.find(model => model.id === configuredWhisper);
  const selectedWhisper = whisper.value || (configuredModel?.status === "ready" ? configuredWhisper : state.whisperModels.find(model => model.status === "ready")?.id) || configuredWhisper;
  whisper.innerHTML = whisperSelectOptions();
  ensureOption(whisper, selectedWhisper);
  whisper.value = selectedWhisper;
  $("#transcriptionEngine").value = settings.transcription_engine || "local";
  $("#transcriptionApiModel").value = settings.transcription_api_model || "";
  $("#transcriptionMode").value = settings.transcription_mode || "standard";
  $("#transcriptionApiBaseUrl").value = settings.transcription_api_base_url || "";
  $("#transcriptionPrompt").value = settings.transcription_prompt || "";
  $("#transcriptionKeyStatus").textContent = settings.transcription_api_key_set ? "Saved API key is set (never displayed)" : "No saved API key";
  ensureOption($("#languageInput"), settings.language);
  $("#languageInput").value = settings.language || "auto";
  $("#embeddingEnabled").checked = Boolean(settings.embedding_enabled);
  $("#embeddingBaseUrl").value = settings.embedding_base_url || "https://api.openai.com/v1";
  $("#embeddingModel").value = settings.embedding_model || "text-embedding-3-small";
  $("#embeddingKeyStatus").textContent = settings.embedding_api_key_set ? "Saved API key is set (never displayed)" : "No saved API key";
  $("#imageEnabled").checked = Boolean(settings.image_enabled);
  $("#imageBaseUrl").value = settings.image_base_url || "";
  $("#imageModel").value = settings.image_model || "";
  $("#imageKeyStatus").textContent = settings.image_api_key_set ? "Saved API key is set (never displayed)" : "No saved API key";
  $("#imageSettingsStatus").textContent = settings.image_enabled && settings.image_api_key_set ? "Configured" : "Setup needed";
  renderTranscriptionEngine();
  renderTranscriptionMode(settings);
  renderWhisperGuide();
}

function transcriptionOptionsForModel(model) {
  const catalog = Object.prototype.hasOwnProperty.call(state.transcriptionModelOptions, model)
    ? state.transcriptionModelOptions[model] : transcriptionModeFallback[model];
  return Array.isArray(catalog) ? catalog : [];
}

function renderTranscriptionMode(settings = currentSettings()) {
  const model = $("#transcriptionApiModel").value.trim();
  const options = transcriptionOptionsForModel(model);
  const select = $("#transcriptionMode");
  const configured = select.value || settings.transcription_mode || "standard";
  select.innerHTML = options.map(option => `<option value="${escapeHtml(option.value)}">${escapeHtml(option.label)}</option>`).join("");
  select.value = options.some(option => option.value === configured) ? configured : "standard";
  const hasOptions = options.length > 0;
  const selected = options.find(option => option.value === select.value);
  const prompting = ["prompting", "prompting_diarization"].includes(select.value);
  $("#transcriptionModeField").classList.toggle("hidden", !hasOptions);
  $("#transcriptionModeNote").textContent = hasOptions ? selected?.description || "" : "";
  $("#transcriptionPromptField").classList.toggle("hidden", hasOptions && !prompting);
  $("#transcriptionPrompt").disabled = hasOptions && !prompting;
}

function renderTranscriptionEngine() {
  const apiEngine = $("#transcriptionEngine").value === "api";
  $("#localTranscriptionFields").classList.toggle("hidden", apiEngine);
  $("#apiTranscriptionFields").classList.toggle("hidden", !apiEngine);
  $("#transcriptionPrivacyNote").textContent = apiEngine
    ? "Audio is sent to the configured provider. The API key stays on this server. Summaries are generated only when requested."
    : "Local Whisper keeps audio on this computer. Summaries are generated only when requested.";
}

function renderAppsReasoning(settings = currentSettings()) {
  const model = state.openCodeModels.find(item => item.id === $("#appsModel").value);
  const variants = model?.reasoning_variants || [];
  const control = $("#appsReasoningControl");
  control.classList.toggle("hidden", !variants.length);
  const select = $("#appsReasoningEffort");
  select.innerHTML = '<option value="">Provider default</option>' + variants.map(value => `<option value="${escapeHtml(value)}">${escapeHtml(value.replace(/^./, letter => letter.toUpperCase()))}</option>`).join("");
  select.value = variants.includes(settings.apps_reasoning_effort) ? settings.apps_reasoning_effort : "";
}

function whisperSelectOptions() {
  return state.whisperModels.map(model => `<option value="${escapeHtml(model.id)}">${escapeHtml(model.name)} · ${escapeHtml(model.speed)} · ${model.status === "ready" ? "Downloaded" : model.status === "downloading" ? "Downloading" : "Not downloaded"}</option>`).join("");
}

function renderWhisperGuide() {
  const model = state.whisperModels.find(item => item.id === $("#whisperSelect").value);
  if (!model) { $("#modelGuide").innerHTML = ""; $("#whisperState").innerHTML = ""; return; }
  $("#modelGuide").innerHTML = `<header><strong>${escapeHtml(model.name)}</strong><b>${escapeHtml(model.speed)} · ${escapeHtml(model.accuracy)}</b></header><p><b>Best for:</b> ${escapeHtml(model.best_for)}</p><p>${escapeHtml(model.upside)}</p>`;
  const status = model.status || "missing";
  if (status === "ready") {
    $("#whisperState").innerHTML = '<span>Downloaded and ready</span><span>✓</span>';
  } else if (status === "downloading") {
    $("#whisperState").innerHTML = `<span>Downloading ${model.progress || 0}%</span><span class="download-progress"><i style="width:${model.progress || 0}%"></i></span><button class="download-button" type="button" disabled>Downloading</button>`;
  } else {
    $("#whisperState").innerHTML = `<span>${status === "error" ? escapeHtml(model.error || "Download failed") : "Not downloaded"}</span><button class="download-button" type="button" data-download-model="${escapeHtml(model.id)}"><span class="download-icon">⇩</span> Download</button>`;
  }
}

async function refreshWhisperModels() {
  try {
    state.whisperModels = await api("/api/whisper-models");
    const configured = currentSettings().whisper_model;
    const configuredModel = state.whisperModels.find(model => model.id === configured);
    const selected = $("#whisperSelect").value || (configuredModel?.status === "ready" ? configured : state.whisperModels.find(model => model.status === "ready")?.id) || configured;
    $("#whisperSelect").innerHTML = whisperSelectOptions();
    ensureOption($("#whisperSelect"), selected);
    $("#whisperSelect").value = selected;
    renderWhisperGuide();
    const downloading = state.whisperModels.some(model => model.status === "downloading");
    clearTimeout(state.whisperTimer);
    if (downloading) state.whisperTimer = setTimeout(refreshWhisperModels, 1000);
  } catch (error) { toast(error.message, "error"); }
}

function settingsFromControls() {
  return {
    index_model: $("#indexModel").value,
    ask_model: $("#askModel").value,
    study_model: $("#studyModel").value,
    apps_model: $("#appsModel").value,
    apps_reasoning_effort: $("#appsReasoningEffort").value,
    whisper_model: $("#whisperSelect").value,
    transcription_engine: $("#transcriptionEngine").value,
    transcription_api_base_url: $("#transcriptionApiBaseUrl").value.trim(),
    transcription_api_model: $("#transcriptionApiModel").value.trim(),
    transcription_api_key: $("#transcriptionApiKey").value,
    transcription_clear_api_key: $("#transcriptionClearKey").checked,
    transcription_prompt: $("#transcriptionPrompt").value.trim(),
    transcription_mode: $("#transcriptionMode").value || "standard",
    language: $("#languageInput").value.trim(),
    ...embeddingFromControls(),
  };
}

function imageFromControls() {
  return {
    notebook_id: state.notebook?.id || "",
    image_enabled: $("#imageEnabled").checked,
    image_base_url: $("#imageBaseUrl").value.trim(),
    image_model: $("#imageModel").value.trim(),
    image_api_key: $("#imageApiKey").value,
    image_clear_api_key: $("#imageClearKey").checked,
  };
}

async function saveImageSettings(test = false) {
  const owner = state.notebook?.id || "";
  const revision = state.settingsRevision;
  const button = $(test ? "#testImageButton" : '#imageSettingsForm button[type="submit"]');
  button.disabled = true;
  $("#imageTestResult").textContent = test ? "Testing image provider..." : "Saving...";
  try {
    const result = await api(test ? "/api/settings/image/test" : "/api/settings/image", jsonPost(imageFromControls()));
    if (test) {
      $("#imageTestResult").textContent = result.message || `Connected: ${result.model}`;
    } else {
      if (state.notebook?.id === owner) state.notebook.config = result;
      else state.defaults = { ...state.defaults, ...result };
      $("#imageTestResult").textContent = "Saved";
      if (revision === state.settingsRevision) {
        $("#imageApiKey").value = "";
        $("#imageClearKey").checked = false;
        state.settingsDirty = false;
        renderSettings();
      }
      renderApps();
      toast("Image generation settings saved");
    }
  } catch (error) { $("#imageTestResult").textContent = error.message; toast(error.message, "error"); }
  finally { button.disabled = false; }
}

function embeddingFromControls() {
  return {
    embedding_enabled: $("#embeddingEnabled").checked,
    embedding_base_url: $("#embeddingBaseUrl").value.trim(),
    embedding_model: $("#embeddingModel").value.trim(),
    embedding_api_key: $("#embeddingApiKey").value,
    embedding_clear_api_key: $("#embeddingClearKey").checked,
  };
}

async function saveSettings({ quiet = false } = {}) {
  const body = settingsFromControls();
  const revision = state.settingsRevision;
  if (body.transcription_engine === "local" && body.whisper_model.endsWith(".en") && !["auto", "en", ""].includes(body.language)) {
    throw new Error("Choose an English language setting or a multilingual Whisper model");
  }
  const notebookId = state.notebook?.id;
  const path = notebookId ? `/api/notebooks/${notebookId}/settings` : "/api/settings";
  const saved = await api(path, { method: "PUT", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
  if (state.notebook?.id === notebookId) {
    if (notebookId) state.notebook.config = saved;
    else state.defaults = saved;
    if (revision === state.settingsRevision) {
      $("#embeddingApiKey").value = "";
      $("#embeddingClearKey").checked = false;
      $("#transcriptionApiKey").value = "";
      $("#transcriptionClearKey").checked = false;
      state.settingsDirty = false;
    }
    renderSettings();
  }
  if (!quiet) toast(notebookId ? "Notebook settings saved" : "Default settings saved");
  return saved;
}

function currentRoute() {
  const match = location.pathname.match(/^\/notebooks\/([a-f0-9-]{36})\/?$/i);
  return { library: /^\/notebooks\/?$/i.test(location.pathname), notebookId: match?.[1] || "" };
}

function setRoute(path, { replace = false } = {}) {
  if (location.pathname === path) return;
  history[replace ? "replaceState" : "pushState"]({}, "", path);
}

function openLibrary({ historyMode = "push" } = {}) {
  $("#libraryDrawer").classList.remove("hidden");
  $("#drawerScrim").classList.add("hidden");
  renderLibrary($("#librarySearch").value || state.libraryQuery);
  if (historyMode !== "none") setRoute("/notebooks", { replace: historyMode === "replace" });
  setTimeout(() => $("#librarySearch").focus(), 0);
}

function closeLibrary({ historyMode = "push" } = {}) {
  $("#libraryDrawer").classList.add("hidden");
  $("#drawerScrim").classList.add("hidden");
  if (historyMode !== "none") setRoute(state.notebook ? `/notebooks/${state.notebook.id}` : "/",
    { replace: historyMode === "replace" });
  $("#notebookDrawerButton")?.focus();
}

async function openNotebookFromLibrary(id, { historyMode = "push" } = {}) {
  await loadNotebook(id, "", { recordOpen: true });
  closeLibrary({ historyMode: "none" });
  if (historyMode !== "none") setRoute(`/notebooks/${id}`, { replace: historyMode === "replace" });
  if (innerWidth < 921) showPanel("work");
}

async function duplicateNotebook(id) {
  const notebook = await api(`/api/notebooks/${id}/duplicate`, { method: "POST" });
  state.notebooks = await api("/api/notebooks");
  renderLibrary(state.libraryQuery);
  await openNotebookFromLibrary(notebook.id);
  toast("Notebook duplicated");
}

async function patchNotebook(values) {
  if (!state.notebook) return;
  const context = currentContext();
  const notebook = await api(`/api/notebooks/${context.notebookId}`, { method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify(values) });
  applyNotebook(notebook, context);
}

async function patchSession(values) {
  if (!state.notebook?.active_session_id) return;
  const context = currentContext();
  const notebook = await api(`/api/notebooks/${context.notebookId}/sessions/${context.sessionId}`, { method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify(values) });
  applyNotebook(notebook, context);
}

async function createSession() {
  if (!state.notebook) return createNotebook();
  if (state.capture) return toast("Stop recording and wait for save confirmation before creating a transcript", "warning");
  if (state.notebook.status === "stopped") return toast("Finish the stopped transcript before creating a new recording", "warning");
  const context = currentContext();
  const notebook = await api(`/api/notebooks/${context.notebookId}/sessions`, { method: "POST" });
  state.notebooks = await api("/api/notebooks");
  if (!applyNotebook(notebook, context)) return;
  if (innerWidth < 921) showPanel("studio");
}

async function addSource(event) {
  event.preventDefault();
  if (event.submitter?.value === "cancel") { $("#sourceModal").close(); return; }
  if (!state.notebook) return toast("Create a notebook first", "warning");
  const context = currentContext();
  const files = [...state.pendingFiles];
  const sourceType = state.sourceType;
  const sourceBody = sourceType === "path" ? { kind: "path", path: $("#sourcePath").value } : { kind: "url", url: $("#sourceUrl").value, title: $("#sourceUrlTitle").value };
  const form = event.currentTarget;
  try {
    await saveSettings({ quiet: true });
    if (sourceType === "upload") {
      if (!files.length) throw new Error("Choose a file first");
      for (const file of files) {
        const body = new FormData();
        body.append("file", file);
        const source = await api(`/api/notebooks/${context.notebookId}/sources/upload`, { method: "POST", body });
        if (state.notebook?.id === context.notebookId) { state.notebook.sources.push(source); renderSources(); }
      }
    } else {
      await api(`/api/notebooks/${context.notebookId}/sources`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(sourceBody) });
    }
    $("#sourceModal").close();
    form.reset();
    state.pendingFiles = [];
    renderPendingFiles();
    if (isCurrent(context)) await loadNotebook(context.notebookId, context.sessionId, { refresh: true });
    toast("Source added; indexing has started");
  } catch (error) { toast(error.message, "error"); }
}

function fileKey(file) { return `${file.name}:${file.size}:${file.lastModified}`; }

function addPendingFiles(files) {
  const known = new Set(state.pendingFiles.map(fileKey));
  for (const file of files) {
    if (!known.has(fileKey(file))) { state.pendingFiles.push(file); known.add(fileKey(file)); }
  }
  renderPendingFiles();
}

function renderPendingFiles() {
  $("#pendingFiles").innerHTML = state.pendingFiles.map((file, index) => {
    const preview = file.type.startsWith("image/")
      ? `<img src="${URL.createObjectURL(file)}" alt="">`
      : escapeHtml((file.name.split(".").pop() || "file").slice(0, 4));
    return `<div class="pending-file"><span class="pending-file-preview">${preview}</span><span><strong>${escapeHtml(file.name)}</strong><small>Ready to upload · ${formatBytes(file.size)}</small></span><button type="button" data-remove-pending="${index}" aria-label="Remove pending file">×</button></div>`;
  }).join("");
}

async function renameSource(sourceId, currentTitle) {
  const context = currentContext();
  const title = await promptDialog("Rename source", { label: "Source name", value: currentTitle,
    confirmLabel: "Rename", validationMessage: "Enter a source name." });
  if (!title || title === currentTitle) return;
  await api(`/api/notebooks/${context.notebookId}/sources/${sourceId}`, { method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ title }) });
  if (isCurrent(context)) await loadNotebook(context.notebookId, context.sessionId, { refresh: true });
}

async function renameSession(sessionId, currentTitle) {
  const context = currentContext();
  const title = await promptDialog("Rename transcript", { label: "Transcript name", value: currentTitle,
    confirmLabel: "Rename", validationMessage: "Enter a transcript name." });
  if (!title || title === currentTitle) return;
  await api(`/api/notebooks/${context.notebookId}/sessions/${sessionId}`, { method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ title }) });
  if (isCurrent(context)) await loadNotebook(context.notebookId, context.sessionId, { refresh: true });
}

async function activateSession(sessionId) {
  if (!state.notebook) return;
  const notebookId = state.notebook.id;
  const version = state.navigationVersion;
  await api(`/api/notebooks/${notebookId}`, { method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ active_session_id: sessionId }) });
  if (version !== state.navigationVersion || state.notebook?.id !== notebookId) return;
  await loadNotebook(notebookId, sessionId);
}

async function openCitation(id) {
  if (state.notebook?.citations_enabled === false) return;
  const context = currentContext();
  const chatCitations = [...((state.temporaryChat || state.notebook?.active_chat)?.turns || []), ...(state.completedTurns.get(`${context?.notebookId}:${context?.chatId}`) || [])].flatMap(item => item.citations || []);
  const summaryCitations = state.notebook?.notebook_summary?.citations || [];
  const artifactCitations = [...state.artifactDetails.values()].flatMap(detail => detail.revisions || []).flatMap(revision => revision.citations || []);
  const all = [...summaryCitations, ...(state.notebook?.citations || []), ...chatCitations, ...artifactCitations];
  const citation = all.find(item => item.id === id);
  if (!citation || !state.notebook) return;
  try {
    const result = await api(`/api/notebooks/${state.notebook.id}/citations/resolve`, jsonPost({ citations: [citation] }));
    showEvidence(result.citations[0]);
  } catch (error) { toast(error.message, "error"); }
}

function evidenceLocation(evidence) {
  if (evidence.open?.type === "pdf") return [evidence.open.section,
    evidence.open.printed_page ? `Printed page ${evidence.open.printed_page}` : "",
    evidence.open.pdf_page ? `PDF page ${evidence.open.pdf_page}` : ""].filter(Boolean).join(" · ");
  if (evidence.open?.type === "transcript") return [evidence.session_title, evidence.timestamp].filter(Boolean).join(" · ");
  return evidence.source_title || evidence.label || "Source";
}

function showEvidence(evidence) {
  state.evidence = evidence;
  $("#evidenceTitle").textContent = evidence.source_title || evidence.session_title || evidence.label || "Evidence";
  $("#evidenceBody").innerHTML = evidence.deleted
    ? `<div class="evidence-deleted"><strong>Source deleted</strong><p>This citation is retained for history, but its source is no longer available.</p></div>`
    : `<div class="evidence-location">${escapeHtml(evidenceLocation(evidence))}</div><blockquote>${escapeHtml(evidence.quote || (evidence.segments || []).map(item => item.text).join(" ") || "No exact quote was stored for this citation.")}</blockquote>`;
  $("#openEvidenceSource").disabled = !evidence.available || evidence.open?.type === "deleted";
  $("#openEvidenceSource").textContent = evidence.open?.type === "transcript" ? "Open at timestamp"
    : evidence.open?.type === "url" ? "Open website" : evidence.open?.type === "pdf" ? "Open at page" : "Open source";
  $("#evidenceDialog").showModal();
}

async function followEvidence() {
  const evidence = state.evidence;
  if (!evidence?.available) return;
  $("#evidenceDialog").close();
  if (evidence.open?.type === "url") window.open(evidence.open.url, "_blank", "noopener");
  else if (["source", "pdf", "image"].includes(evidence.open?.type)) {
    await previewSource(evidence.open.source_id, { pdfPage: evidence.open.pdf_page });
  } else if (evidence.open?.type === "transcript") {
    await loadNotebook(state.notebook.id, evidence.open.session_id);
    openTranscriptTab();
    const runId = evidence.open.run_id;
    const run = (state.notebook.transcription_runs || []).find(item => item.id === runId);
    const segments = run?.segments || state.notebook.transcript || [];
    const focusedIds = new Set(evidence.open.segment_ids || []);
    if (!focusedIds.size && evidence.open.start_seconds != null) {
      const start = Number(evidence.open.start_seconds);
      const match = segments.find(item => Number(item.start || 0) <= start && start < Number(item.end || start + 0.001));
      if (match?.id) focusedIds.add(match.id);
    }
    renderTranscriptRows($("#transcriptStream"), segments, focusedIds);
    const intro = $("#transcriptIntro");
    intro.classList.remove("hidden");
    intro.innerHTML = `<strong>Viewing cited transcription run</strong><p>${escapeHtml(run?.model || "Saved transcript")} · this does not change the working transcript.</p>`;
    activateTranscriptPane("transcript");
    const target = $("#transcriptStream .cited");
    target?.scrollIntoView({ block: "center" });
  }
}

function defaultChatScope() {
  const notebook = state.notebook;
  return {
    source_ids: (notebook?.sources || []).filter(item => item.enabled).map(item => item.id),
    transcript_run_ids: sourceSessionsFor(notebook).filter(item => item.enabled_as_source)
      .map(item => `${item.id}#${item.active_transcription_id || ""}`),
  };
}

function effectiveChatScope() { return state.chatScope || defaultChatScope(); }

async function renderScopePicker(purpose = state.scopePurpose) {
  const processing = purpose === "process";
  const selected = processing
    ? { source_ids: effectiveProcessSourceIds(), transcript_run_ids: [] }
    : effectiveChatScope();
  const sourceIds = new Set(selected.source_ids);
  const runIds = new Set(selected.transcript_run_ids);
  const sources = (state.notebook?.sources || []).map(source => ({
    type: "source", id: source.id, title: source.title, detail: source.index_status || "pending",
    disabled: source.index_status !== "ready", checked: sourceIds.has(source.id),
  }));
  const notebookId = state.notebook.id;
  const dialog = $("#scopeDialog");
  const runLists = processing ? [] : await Promise.all(sourceSessionsFor(state.notebook).map(async session => {
    try {
      const runs = await api(`/api/notebooks/${notebookId}/sessions/${session.id}/transcriptions`);
      return runs.map(run => ({
        type: "transcript", id: `${session.id}#${run.id}`, title: session.title,
        detail: `${run.active ? "Working run" : "Saved run"} · ${run.model || run.kind || formatDate(run.created_at)}`,
        disabled: false, checked: runIds.has(`${session.id}#${run.id}`),
      }));
    } catch (_) {
      const id = `${session.id}#${session.active_transcription_id || ""}`;
      return [{ type: "transcript", id, title: session.title, detail: "Working run",
        disabled: false, checked: runIds.has(id) }];
    }
  }));
  if (state.notebook?.id !== notebookId || !dialog.open || state.scopePurpose !== purpose) return;
  const transcripts = runLists.flat();
  $("#scopePicker").innerHTML = [...sources, ...transcripts].map(item => `<label class="scope-option${item.disabled ? " disabled" : ""}"><input type="checkbox" data-scope-type="${item.type}" value="${escapeHtml(item.id)}" ${item.checked ? "checked" : ""} ${item.disabled ? "disabled" : ""}><span><strong>${escapeHtml(item.title)}</strong><small>${escapeHtml(item.type === "transcript" ? `Transcript · ${item.detail}` : `Source · ${item.detail}`)}</small></span></label>`).join("") || '<p class="transcript-empty">No sources or completed transcripts are available.</p>';
}

function readScopePicker() {
  return {
    source_ids: $$('#scopePicker [data-scope-type="source"]:checked').map(input => input.value),
    transcript_run_ids: $$('#scopePicker [data-scope-type="transcript"]:checked').map(input => input.value),
  };
}

function scheduleIndexPoll() {
  clearTimeout(state.indexTimer);
  const pending = state.notebook && ([...state.notebook.sources, ...(state.notebook.sessions || [])].some(item => item.index_status === "indexing")
    || (state.notebook.jobs_active || []).some(item => ["retranscription", "clarification"].includes(item.kind))
    || (!state.capture && ["recording", "paused", "stopping"].includes(state.notebook.status)));
  if (!pending) return;
  const notebookId = state.notebook.id;
  const sessionId = state.notebook.active_session_id;
  state.indexTimer = setTimeout(async () => {
    if (state.notebook?.id !== notebookId || state.notebook.active_session_id !== sessionId) return;
    try { await loadNotebook(notebookId, sessionId, { refresh: true }); } catch (_) { scheduleIndexPoll(); }
  }, 1800);
}

function downsample(samples, inputRate, outputRate = 16000, resampler = { sum: 0, weight: 0 }) {
  if (inputRate === outputRate) return samples;
  const ratio = inputRate / outputRate;
  const result = new Float32Array(Math.ceil((samples.length + resampler.weight) / ratio));
  let count = 0;
  // Keep partial sample windows across worklet messages; per-buffer rounding drifts the audio clock.
  for (const sample of samples) {
    let remaining = 1;
    while (remaining > 1e-10) {
      const weight = Math.min(remaining, ratio - resampler.weight);
      resampler.sum += sample * weight;
      resampler.weight += weight;
      remaining -= weight;
      if (resampler.weight >= ratio - 1e-10) {
        result[count++] = resampler.sum / ratio;
        resampler.sum = 0;
        resampler.weight = 0;
      }
    }
  }
  return result.subarray(0, count);
}

function toPCM16(samples) {
  const pcm = new Int16Array(samples.length);
  samples.forEach((sample, index) => {
    const value = Math.max(-1, Math.min(1, sample));
    pcm[index] = value < 0 ? value * 32768 : value * 32767;
  });
  return pcm.buffer;
}

async function startRecording() {
  if (state.capture) {
    if (state.recording) return togglePause();
    return toast("A recording is still preparing or saving. Please wait.", "warning");
  }
  if (!state.notebook) await createNotebook();
  if (!state.notebook || state.capture) return;
  const recordingSession = state.notebook.sessions.find(session => session.id === state.notebook.recording_session_id);
  if (recordingSession?.status === "stopped" || state.notebook.status === "stopped") {
    if (recordingSession && !isCurrent({ notebookId: state.notebook.id, sessionId: recordingSession.id })) await activateSession(recordingSession.id);
    $("#confirmRecordingDialog").showModal();
    return;
  }
  const localEngine = $("#transcriptionEngine").value === "local";
  const capture = { ...currentContext(), phase: "starting", ready: false, resampler: { sum: 0, weight: 0 }, label: state.notebook.session_title || "Recording", notice: localEngine ? "Preparing microphone and local model..." : "Preparing microphone and transcription API...", warning: false };
  const targetSessionId = state.notebook.recording_session_id;
  const selectedModel = localEngine ? state.whisperModels.find(model => model.id === $("#whisperSelect").value) : null;
  state.capture = capture;
  renderRecording();
  try {
    await saveSettings({ quiet: true });
    if (localEngine && selectedModel && selectedModel.status !== "ready") throw new Error("Download the selected Whisper model before recording");
    if (state.capture !== capture) return;
    if (!targetSessionId) {
      const notebook = await api(`/api/notebooks/${capture.notebookId}/sessions`, { method: "POST" });
      applyNotebook(notebook, capture);
      capture.sessionId = notebook.active_session_id;
      capture.label = notebook.session_title || "Recording";
    } else if (capture.sessionId !== targetSessionId) {
      const notebook = await api(`/api/notebooks/${capture.notebookId}?session_id=${targetSessionId}`);
      applyNotebook(notebook, capture);
      capture.sessionId = targetSessionId;
      capture.label = notebook.session_title || "Recording";
    }
    if (state.capture !== capture) return;
    if (!navigator.mediaDevices?.getUserMedia) throw new Error("Microphone recording requires localhost or HTTPS and microphone access");
    const stream = await navigator.mediaDevices.getUserMedia({ audio: { channelCount: 1, echoCancellation: true, noiseSuppression: true } });
    if (state.capture !== capture) { stream.getTracks().forEach(track => track.stop()); return; }
    capture.stream = stream;
    let audioContext;
    try { audioContext = new AudioContext({ sampleRate: 16000 }); }
    catch (error) {
      if (error.name !== "NotSupportedError") throw error;
      audioContext = new AudioContext();
    }
    capture.audioContext = audioContext;
    await audioContext.resume();
    await audioContext.audioWorklet.addModule("/assets/pcm-worklet.js");
    if (state.capture !== capture) return;
    const source = audioContext.createMediaStreamSource(stream);
    const worklet = new AudioWorkletNode(audioContext, "pcm-processor");
    capture.worklet = worklet;
    const sink = audioContext.createGain();
    sink.gain.value = 0;
    source.connect(worklet); worklet.connect(sink); sink.connect(audioContext.destination);
    const protocol = location.protocol === "https:" ? "wss" : "ws";
    const socket = new WebSocket(`${protocol}://${location.host}/ws/live/${capture.notebookId}/${capture.sessionId}`);
    capture.socket = socket;
    state.socket = socket;
    worklet.port.onmessage = event => {
      if (state.capture !== capture || !capture.ready || capture.phase !== "recording" || state.paused || socket.readyState !== WebSocket.OPEN) return;
      renderWave(event.data.rms);
      if (socket.bufferedAmount > 16000000) {
        capture.notice = "Connection cannot keep up. Recording stopped; some microphone audio may not have reached the server.";
        capture.warning = true;
        stopRecording();
        return;
      }
      const samples = downsample(event.data.samples, audioContext.sampleRate, 16000, capture.resampler);
      if (samples.length) socket.send(toPCM16(samples));
    };
    for (const track of stream.getAudioTracks()) track.onended = () => {
      if (state.capture === capture && capture.phase === "recording") {
        capture.notice = "Microphone disconnected. Saving audio received so far.";
        capture.warning = true;
        stopRecording();
      }
    };
    await new Promise((resolve, reject) => {
      capture.rejectReady = reject;
      capture.readyTimer = setTimeout(() => reject(new Error("The transcription engine did not become ready. Check its settings and try again.")), 120000);
      socket.onmessage = event => {
        const ready = handleSocket(event, capture);
        if (ready) { clearTimeout(capture.readyTimer); resolve(); }
      };
      socket.onerror = () => {
        if (!capture.ready) reject(new Error("Live connection failed. Check that the local server is running."));
        else if (state.capture === capture) failCapture(capture, "Live connection failed. Audio received by the server will be recovered; saving is not yet confirmed.");
      };
      socket.onclose = () => {
        if (state.capture !== capture) return;
        if (!capture.ready) reject(new Error("The live connection closed before recording was ready"));
        else failCapture(capture, "Connection lost before save confirmation. The server may still be recovering received audio. Reopen this transcript to check it.");
      };
    });
    if (state.capture !== capture || capture.phase !== "starting") return;
    capture.phase = "recording";
    capture.notice = "Listening. The first transcript appears after a short passage.";
    state.recording = true;
    state.paused = false;
    state.pausedDuration = 0;
    state.pausedStartedAt = 0;
    state.recordingStartedAt = Date.now();
    renderRecording();
    state.timer = setInterval(() => {
      const currentPause = state.paused ? Date.now() - state.pausedStartedAt : 0;
      const clock = formatDuration((Date.now() - state.recordingStartedAt - state.pausedDuration - currentPause) / 1000);
      $("#liveTimer").textContent = clock;
      if ($("#pillTimer")) $("#pillTimer").textContent = clock;
    }, 500);
  } catch (error) { if (state.capture === capture) failCapture(capture, error.message); }
}

function releaseAudio(capture) {
  if (capture.worklet) {
    capture.worklet.port.onmessage = null;
    capture.worklet.disconnect();
    capture.worklet = null;
  }
  capture.stream?.getTracks().forEach(track => { track.onended = null; track.stop(); });
  capture.stream = null;
  if (capture.audioContext && capture.audioContext.state !== "closed") capture.audioContext.close().catch(() => {});
  capture.audioContext = null;
  clearInterval(state.timer);
  state.recording = false;
  state.paused = false;
  renderWave();
}

function endCapture(capture) {
  if (state.capture !== capture) return;
  releaseAudio(capture);
  clearTimeout(capture.readyTimer);
  clearTimeout(capture.stopTimer);
  state.capture = null;
  state.socket = null;
  state.stopping = false;
  capture.socket?.close();
  renderRecording();
}

function failCapture(capture, message) {
  if (state.capture !== capture) return;
  const visible = isCurrent(capture);
  capture.rejectReady?.(new Error(message));
  endCapture(capture);
  if (visible) {
    $("#recordingNotice").textContent = message;
    $("#recordingNotice").classList.remove("hidden");
    $("#recordingNotice").classList.add("warning");
    loadNotebook(capture.notebookId, capture.sessionId, { refresh: true }).catch(() => {});
  }
  toast(message, "error");
}

function renderRecording() {
  const capture = state.capture;
  const active = Boolean(capture);
  const recovering = !active && ["recording", "paused", "stopping"].includes(state.notebook?.status);
  $("#recordButton").disabled = Boolean((capture && capture.phase !== "recording") || recovering);
  $("#recordButton").classList.toggle("recording", state.recording);
  $("#recordButton span").textContent = recovering ? "Waiting for server recovery..." : capture?.phase === "starting" ? "Preparing recording..." : state.stopping ? "Waiting for save confirmation..." : state.recording ? (state.paused ? "Resume recording" : "Pause recording") : "Start recording";
  $("#recordingBanner").classList.toggle("hidden", !active);
  $("#pauseRecordingButton").disabled = !state.recording;
  $("#pauseRecordingButton").textContent = state.paused ? "Resume" : "Pause";
  $("#stopRecordingButton").disabled = state.stopping;
  $("#finishBanner").classList.toggle("hidden", active || state.notebook?.status !== "stopped");
  $("#captureTargetButton").classList.toggle("hidden", !active);
  $("#captureTargetButton").textContent = state.stopping ? "Saving recording" : capture?.phase === "starting" ? "Preparing mic" : state.paused ? "Recording paused" : "Recording live";
  $("#recordingTarget").classList.toggle("hidden", !active || isCurrent(capture));
  const pill = $("#recordingPill");
  if (pill) {
    pill.classList.toggle("hidden", !active);
    if (active && $("#pillTimer")) $("#pillTimer").textContent = $("#liveTimer").textContent || "00:00";
  }
  if (active) {
    $("#recordingTarget").textContent = `Controls are for: ${capture.label}. Use the recording pill to return.`;
    $("#processingLabel").textContent = state.stopping ? "Saving received audio" : capture.phase === "starting" ? "Loading local model" : state.paused ? "Paused" : capture.processing ? "Transcribing" : "Listening";
    $("#recordingNotice").textContent = capture.notice || "";
    $("#recordingNotice").classList.toggle("hidden", !capture.notice);
    $("#recordingNotice").classList.toggle("warning", Boolean(capture.warning));
  }
}

function stopRecording() {
  const capture = state.capture;
  if (!capture || state.stopping) return;
  if (capture.phase === "starting") {
    capture.rejectReady?.(new Error("Recording preparation cancelled"));
    endCapture(capture);
    toast("Recording preparation cancelled");
    return;
  }
  capture.phase = "stopping";
  state.stopping = true;
  releaseAudio(capture);
  if (capture.socket?.readyState !== WebSocket.OPEN) return failCapture(capture, "The connection is closed. Saving is not confirmed; check the transcript before starting again.");
  capture.socket.send(JSON.stringify({ type: "stop" }));
  capture.stopTimer = setTimeout(() => {
    if (state.capture !== capture) return;
    capture.notice = "Still waiting for the server to finish queued passages. Keep this page open; recording has stopped.";
    capture.warning = true;
    renderRecording();
  }, 45000);
  renderRecording();
}

async function togglePause() {
  const capture = state.capture;
  if (!state.recording || capture?.socket?.readyState !== WebSocket.OPEN) return;
  state.paused = !state.paused;
  if (state.paused) state.pausedStartedAt = Date.now();
  else state.pausedDuration += Date.now() - state.pausedStartedAt;
  if (!state.paused) {
    try { await capture.audioContext?.resume(); } catch (error) { failCapture(capture, error.message); return; }
  }
  if (state.capture !== capture || capture.socket.readyState !== WebSocket.OPEN || !state.recording) return;
  capture.socket.send(JSON.stringify({ type: state.paused ? "pause" : "resume" }));
  renderRecording();
}

async function finishRecording() {
  if (state.capture || !state.notebook) return toast("Stop the recording and wait for save confirmation first", "warning");
  const context = currentContext();
  $("#finishRecordingButton").disabled = true;
  $("#finishRecordingButton").textContent = "Finishing...";
  try {
    const result = await api(`/api/notebooks/${context.notebookId}/sessions/${context.sessionId}/finish`, { method: "POST" });
    state.notebooks = await api("/api/notebooks");
    applyNotebook(result.notebook, context);
    toast("Transcript finished and added to Sources. A new recording draft is ready; summarize it from its menu when needed.");
  } catch (error) { toast(error.message, "error"); }
  finally { $("#finishRecordingButton").disabled = false; $("#finishRecordingButton").textContent = "Finish transcript"; }
}

function handleSocket(event, capture = state.capture) {
  if (!capture || state.capture !== capture) return false;
  let message;
  try { message = JSON.parse(event.data); } catch (_) { failCapture(capture, "The live server returned an invalid message. Saving is not confirmed."); return false; }
  if (message.type === "ready") {
    if ((message.notebook_id && message.notebook_id !== capture.notebookId) || (message.session_id && message.session_id !== capture.sessionId)) {
      failCapture(capture, "The server opened a different recording target. Recording was cancelled.");
      return false;
    }
    capture.ready = true;
    return true;
  }
  if (message.type === "transcript") {
    if (isCurrent(capture) && message.segment) {
      state.notebook.transcript ||= [];
      const segment = message.segment;
      if (!state.notebook.transcript.some(item => segment.id ? item.id === segment.id : item.start === segment.start && item.end === segment.end && item.text === segment.text)) state.notebook.transcript.push(segment);
      state.notebook.duration_seconds = Math.max(state.notebook.duration_seconds || 0, segment.end || 0);
      renderNotebook();
      const pane = $('[data-transcript-content="raw"]');
      pane.scrollTo({ top: pane.scrollHeight, behavior: "smooth" });
    }
    capture.notice = "Speech transcribed. Listening for the next passage.";
    capture.noSpeech = "";
    capture.warning = false;
  }
  if (["processing", "progress", "no_speech"].includes(message.type)) {
    if (message.type === "processing") capture.processing = message.active;
    if (message.type === "no_speech") {
      capture.noSpeech = `No speech detected from ${formatDuration(message.start)} to ${formatDuration(message.end)}. Check your microphone if you were speaking.`;
      capture.warning = true;
    }
    if (message.received_seconds != null) {
      const queued = Number(message.queued_seconds || 0);
      capture.notice = `${formatDuration(message.received_seconds)} received · ${formatDuration(message.processed_seconds || 0)} processed${queued > 0 ? ` · ${formatDuration(queued)} queued` : ""}`;
      if (queued >= 40) { capture.notice += ". Transcription is behind; audio continues to be received."; capture.warning = true; }
      if (capture.noSpeech) capture.notice += `\n${capture.noSpeech}`;
    } else if (capture.noSpeech) capture.notice = capture.noSpeech;
  }
  if (message.type === "notes_status" && isCurrent(capture)) $("#saveStatus").textContent = message.active ? "Cross-checking sources" : "Saved locally";
  if (["notes", "final", "stopped"].includes(message.type) && message.notebook) {
    applyNotebook(message.notebook, capture);
    if (message.type === "stopped") {
      const visible = isCurrent(capture);
      const empty = message.notebook.status === "draft";
      endCapture(capture);
      if (visible) {
        $("#recordingNotice").textContent = empty ? "Recording stopped. No audio was received; the draft is ready for a new recording." : "Server confirmed: received audio is saved. Finish the transcript to add it to Sources.";
        $("#recordingNotice").classList.remove("hidden", "warning");
      }
      toast(empty ? "Recording stopped. No audio was received." : `${capture.label || "Recording"} saved. Finish the transcript to add it to Sources.`);
    }
  }
  if (message.type === "stopping") {
    capture.phase = "stopping";
    state.stopping = true;
    releaseAudio(capture);
  }
  if (["warning", "error"].includes(message.type)) {
    if (message.fatal) { failCapture(capture, message.message || "Recording failed. Saving is not confirmed."); return false; }
    capture.notice = message.message || "A passage could not be processed. Saved audio can be re-transcribed.";
    capture.warning = true;
    toast(capture.notice, message.type);
  }
  renderRecording();
  return false;
}

function notebookHasMaterial(notebook) {
  return Boolean(notebook.transcript?.length)
    || notebook.sources.some(source => source.enabled)
    || notebook.sessions.some(session => session.enabled_as_source && session.segment_count);
}

async function refreshNotebookSummary() {
  if (!state.notebook) return toast("Create a notebook first", "warning");
  if (!notebookHasMaterial(state.notebook)) return toast("Select a source or record some speech first", "warning");
  const context = currentContext();
  $("#saveStatus").textContent = "Building notebook summary";
  try {
    await saveSettings({ quiet: true });
    const result = await api(`/api/notebooks/${context.notebookId}/summary`, jsonPost({}));
    state.notebooks = await api("/api/notebooks");
    if (result.notebook) applyNotebook(result.notebook, context);
    else if (state.notebook?.id === context.notebookId) { state.notebook.notebook_summary = result.summary; renderAll(); }
    toast("Notebook summary refreshed");
  } catch (error) { toast(error.message, "error"); }
  finally { if (isCurrent(context)) $("#saveStatus").textContent = "Saved locally"; }
}

async function refreshSessionNotes(final = false) {
  if (!state.notebook) return toast("Create a notebook first", "warning");
  if (!notebookHasMaterial(state.notebook)) return toast("Select a source or record some speech first", "warning");
  const context = currentContext();
  $("#saveStatus").textContent = "Cross-checking sources";
  try {
    await saveSettings({ quiet: true });
    const notebook = await api(`/api/notebooks/${context.notebookId}/sessions/${context.sessionId}/refresh`, jsonPost({ final }));
    state.notebooks = await api("/api/notebooks");
    applyNotebook(notebook, context);
    toast("Summary refreshed");
  } catch (error) { toast(error.message, "error"); }
  finally { if (isCurrent(context)) $("#saveStatus").textContent = "Saved locally"; }
}

async function selectChat(chatId) {
  if (!state.notebook) return;
  if (!await leaveTemporary()) return;
  rememberDraft();
  const context = currentContext();
  const version = ++state.chatVersion;
  const chat = await api(`/api/notebooks/${context.notebookId}/chats/${chatId}`);
  if (!isCurrent(context) || version !== state.chatVersion) return;
  state.temporaryChat = null;
  state.notebook.active_chat_id = chatId;
  state.notebook.active_chat = chat;
  $("#chatHistory").open = false;
  renderQuestions();
  restoreDraft();
  await api(`/api/notebooks/${context.notebookId}`, { method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ active_chat_id: chatId }) });
}

async function createChat() {
  if (!state.notebook) return;
  if (!await leaveTemporary()) return;
  rememberDraft();
  const context = currentContext();
  const version = ++state.chatVersion;
  const chat = await api(`/api/notebooks/${context.notebookId}/chats`, { method: "POST" });
  if (!isCurrent(context) || version !== state.chatVersion) return;
  state.temporaryChat = null;
  state.notebook.active_chat_id = chat.id;
  state.notebook.active_chat = chat;
  state.notebook.chats ||= [];
  state.notebook.chats.push({ id: chat.id, title: chat.title, created_at: chat.created_at, updated_at: chat.updated_at, message_count: 0 });
  $("#chatHistory").open = false;
  renderQuestions();
  restoreDraft();
}

function abandonTemporary(notebookId) {
  state.temporaryActive.delete(notebookId);
  state.temporaryChats.delete(notebookId);
  state.temporaryChat = null;
  state.completedTurns.delete(`${notebookId}:temporary`);
  for (const [key, request] of state.askRequests) {
    if (request.notebookId === notebookId && request.chatId === "temporary") {
      request.controller.abort();
      state.askRequests.delete(key);
    }
  }
}

async function leaveTemporary() {
  if (!state.temporaryChat) return true;
  const turns = state.temporaryChat.turns || [];
  if (turns.length && !await confirmDialog("This temporary conversation is not saved.", {
    title: "Leave temporary chat?", confirmLabel: "Leave chat", danger: true,
  })) return false;
  if (state.notebook) abandonTemporary(state.notebook.id);
  return true;
}

async function enterTemporary() {
  const notebook = state.notebook;
  if (!notebook) return toast("Create a notebook first", "warning");
  if (state.temporaryChat) return;
  const context = currentContext();
  const busy = [...state.askRequests.values()].some(item => item.status === "pending" && item.notebookId === notebook.id && item.chatId === context?.chatId);
  if (busy) return toast("Wait for the current answer before opening a temporary chat", "warning");
  rememberDraft();
  const version = ++state.chatVersion;
  try {
    const result = await api(`/api/notebooks/${notebook.id}/chats/temporary/enter`, { method: "POST" });
    if (state.notebook?.id !== notebook.id || version !== state.chatVersion) return;
    if (!state.temporaryChats.has(notebook.id)) state.temporaryChats.set(notebook.id, { id: "temporary", title: "Temporary chat", turns: [] });
    state.temporaryActive.set(notebook.id, true);
    state.temporaryChat = state.temporaryChats.get(notebook.id);
    if (result.notebook) applyNotebook(result.notebook, context);
    $("#chatHistory").open = false;
    renderQuestions();
    restoreDraft();
    toast("Temporary chat. Messages are not saved.");
  } catch (error) { toast(error.message, "error"); }
}

async function exitTemporary() {
  const notebook = state.notebook;
  if (!notebook || !state.temporaryChat) return;
  const turns = state.temporaryChat.turns || [];
  if (turns.length && !await confirmDialog("This temporary conversation is not saved.", {
    title: "Start a saved chat?", confirmLabel: "Start saved chat", danger: true,
  })) return;
  rememberDraft();
  const version = ++state.chatVersion;
  abandonTemporary(notebook.id);
  try {
    await api(`/api/notebooks/${notebook.id}/chats/temporary/exit`, { method: "POST" });
    if (state.notebook?.id !== notebook.id || version !== state.chatVersion) return;
    await loadNotebook(notebook.id, notebook.active_session_id);
    restoreDraft();
  } catch (error) { toast(error.message, "error"); }
}

function toggleTemporary() {
  if (!state.notebook) return toast("Create a notebook first", "warning");
  if (state.temporaryChat) exitTemporary();
  else enterTemporary();
}

async function askQuestion(question) {
  question = question.trim();
  if (!question || !state.notebook) return;
  let context = currentContext();
  if (!context.chatId) {
    await createChat();
    if (!isCurrent(context)) return;
    context = currentContext();
    if (!context.chatId) return;
  }
  if ([...state.askRequests.values()].some(item => item.status === "pending" && item.notebookId === context.notebookId && item.chatId === context.chatId)) return;
  const temporary = state.temporaryChat;
  const scope = effectiveChatScope();
  const request = { ...context, question, status: "pending", activities: ["Preparing request"], controller: new AbortController() };
  state.askRequests.set(context.key, request);
  if ($("#questionInput").value.trim() === question) {
    $("#questionInput").value = "";
    state.drafts.set(context.key, "");
  }
  renderQuestions();
  let reader;
  let finalTurn;
  let timeout;
  const resetTimeout = () => {
    clearTimeout(timeout);
    timeout = setTimeout(() => request.controller.abort(), 180000);
  };
  const consume = line => {
    if (!line.trim()) return;
    let event;
    try { event = JSON.parse(line); } catch (_) { throw new Error("The answer stream was invalid. Your question is available to retry."); }
    if (event.type === "activity") {
      request.activities.push(String(event.label || "Working with your sources"));
      if (isCurrent(context, true)) renderQuestions();
    } else if (event.type === "final") {
      if (!event.turn?.id || typeof event.turn.answer_markdown !== "string" || !event.turn.answer_markdown.trim()) throw new Error("The answer was incomplete. Please retry.");
      finalTurn = event.turn;
    } else if (event.type === "error") throw new Error(event.message || "The answer could not be generated");
  };
  try {
    await saveSettings({ quiet: true });
    resetTimeout();
    const response = await fetch(`/api/notebooks/${context.notebookId}/sessions/${context.sessionId}/chats/${context.chatId}/ask`, {
      method: "POST", headers: { "Content-Type": "application/json" }, signal: request.controller.signal,
      body: JSON.stringify({ question, history: temporary?.turns || [], ...scope }),
    });
    if (!response.ok) {
      let detail = response.statusText || `Request failed (${response.status})`;
      try { detail = (await response.json()).detail || detail; } catch (_) { /* no JSON body */ }
      throw new Error(detail);
    }
    if (!response.body) throw new Error("The server returned no answer stream");
    reader = response.body.getReader();
    const decoder = new TextDecoder();
    let buffer = "";
    while (!finalTurn) {
      const { value, done } = await reader.read();
      resetTimeout();
      buffer += decoder.decode(value || new Uint8Array(), { stream: !done });
      const lines = buffer.split("\n");
      buffer = lines.pop() || "";
      for (const line of lines) { consume(line); if (finalTurn) break; }
      if (done) { if (!finalTurn) consume(buffer); break; }
    }
    if (!finalTurn) throw new Error("The connection ended before an answer arrived. Please retry your question.");
    const cacheKey = `${context.notebookId}:${context.chatId}`;
    const cached = state.completedTurns.get(cacheKey) || [];
    if (!cached.some(turn => turn.id === finalTurn.id)) cached.push(finalTurn);
    state.completedTurns.set(cacheKey, cached);
    // Resolve the current model, never the stale object held before polling/navigation.
    const targetChat = temporary || (state.notebook?.id === context.notebookId && state.notebook.active_chat?.id === context.chatId ? state.notebook.active_chat : null);
    if (targetChat) {
      targetChat.turns ||= [];
      if (!targetChat.turns.some(turn => turn.id === finalTurn.id)) targetChat.turns.push(finalTurn);
      if (targetChat.turns.length === 1 && !temporary) targetChat.title = question.slice(0, 52);
    }
    if (state.notebook?.id === context.notebookId && !temporary) {
      const summary = state.notebook.chats.find(item => item.id === context.chatId);
      if (summary) { summary.message_count = Math.max(summary.message_count || 0, (targetChat?.turns.length || cached.length) * 2); if (summary.message_count === 2) summary.title = question.slice(0, 52); }
    }
    if (state.askRequests.get(context.key) === request) state.askRequests.delete(context.key);
  } catch (error) {
    request.status = "error";
    request.error = error.name === "AbortError" ? "The request timed out or was cancelled. Your question is available to retry." : error.message;
    if (!state.drafts.get(context.key)) state.drafts.set(context.key, question);
    if (isCurrent(context, true) && !$("#questionInput").value.trim()) restoreDraft();
  } finally {
    clearTimeout(timeout);
    if (reader) { try { await reader.cancel(); } catch (_) { /* connection already closed */ } reader.releaseLock(); }
    renderQuestions();
  }
}

async function deleteNotebook(id) {
  if (state.capture?.notebookId === id) return toast("Stop and save this notebook's recording before deleting it", "warning");
  if (!await confirmDialog("Its sources, transcripts, chats, artifacts, and audio will be permanently removed.", {
    title: "Delete notebook?", confirmLabel: "Delete notebook", danger: true,
  })) return;
  await api(`/api/notebooks/${id}`, { method: "DELETE" });
  state.notebooks = await api("/api/notebooks");
  for (const [key, request] of state.askRequests) if (request.notebookId === id) { request.controller.abort(); state.askRequests.delete(key); }
  state.temporaryActive.delete(id);
  state.temporaryChats.delete(id);
  if (state.notebook?.id === id) state.temporaryChat = null;
  for (const key of state.completedTurns.keys()) if (key.startsWith(`${id}:`)) state.completedTurns.delete(key);
  if (state.notebook?.id === id) {
    if (state.notebooks.length) await openNotebookFromLibrary(state.notebooks[0].id, { historyMode: "replace" });
    else { renderEmpty(); openLibrary({ historyMode: "replace" }); }
  }
  renderLibrary($("#librarySearch").value);
}

function bindEvents() {
  ["#emptyNewButton", "#drawerNewButton"].forEach(selector => $(selector).addEventListener("click", createNotebook));
  ["#brandButton", "#notebookDrawerButton"].forEach(selector => $(selector).addEventListener("click", () => openLibrary()));
  $("#libraryBrandButton").onclick = () => closeLibrary();
  $("#closeLibrary").onclick = () => closeLibrary();
  $("#drawerScrim").onclick = () => closeLibrary();
  $("#librarySearch").oninput = event => renderLibrary(event.target.value);
  $("#lectureList").onclick = async event => {
    const remove = event.target.closest("[data-delete-notebook]");
    if (remove) { await deleteNotebook(remove.dataset.deleteNotebook); return; }
    const duplicate = event.target.closest("[data-duplicate-notebook]");
    if (duplicate) { await duplicateNotebook(duplicate.dataset.duplicateNotebook); return; }
    const open = event.target.closest("[data-open-notebook]");
    if (open) await openNotebookFromLibrary(open.dataset.openNotebook);
  };
  $$('[data-mobile-panel]').forEach(button => button.onclick = () => showPanel(button.dataset.mobilePanel));
  $$('[data-collapse-panel]').forEach(button => button.onclick = () => {
    if (innerWidth <= 920) showPanel("work");
    else togglePanel(button.dataset.collapsePanel);
  });
  $$('[data-transcript-tab]').forEach(button => button.onclick = () => activateTranscriptPane(button.dataset.transcriptTab));
  $("#transcriptSearchInput").oninput = event => { state.transcriptSearch = event.target.value; renderTranscriptLibrary(); };
  $("#transcriptList").onclick = event => {
    const card = event.target.closest("[data-open-transcript]");
    if (card) selectTranscript(card.dataset.openTranscript);
  };
  $("#transcriptList").oncontextmenu = event => {
    const card = event.target.closest("[data-open-transcript]");
    if (!card) return;
    event.preventDefault();
    openTranscriptMenu(card, { x: event.clientX, y: event.clientY });
  };
  $("#transcriptList").onkeydown = event => {
    const card = event.target.closest("[data-open-transcript]");
    if (!card || (event.key !== "ContextMenu" && !(event.shiftKey && event.key === "F10"))) return;
    event.preventDefault();
    openTranscriptMenu(card, { anchor: card });
  };
  $("#transcriptNewRecordingButton").onclick = newRecording;
  $("#processTranscriptButton").onclick = generateClarified;
  $("#generateSessionSummaryButton").onclick = () => state.notebook?.active_session_id && resummarizeSession(state.notebook.active_session_id);
  $("#retranscribeRunButton").onclick = () => state.notebook?.active_session_id && retranscribeRun(state.notebook.active_session_id);
  $("#clarifiedEditor").oninput = () => { state.clarifiedDirty = true; $("#saveClarifiedButton").disabled = false; };
  $("#saveClarifiedButton").onclick = saveClarified;
  $("#processScope").onclick = async () => {
    state.scopePurpose = "process";
    $("#scopeDialogKicker").textContent = "Processing context";
    $("#scopeDialogTitle").textContent = "Choose reference sources";
    $("#scopeDialogDescription").textContent = "Select documents that should guide terminology and resolve ambiguous passages in the processed transcript.";
    $("#scopePicker").innerHTML = '<p class="transcript-empty">Loading sources...</p>';
    $("#scopeDialog").showModal();
    await renderScopePicker("process");
  };
  $("#recordingPill").onclick = openTranscriptTab;

  $("#notebookTitle").onchange = event => patchNotebook({ title: event.target.value.trim() || "Untitled notebook" }).then(async () => { state.notebooks = await api("/api/notebooks"); renderLibrary(); });
  $("#lectureTitle").onchange = event => patchSession({ title: event.target.value.trim() || "Untitled session" });
  $("#autoTitleButton").onclick = () => toast("Generate a summary to create an automatic transcript title.", "info");

  $("#addSourceButton").onclick = () => state.notebook ? $("#sourceModal").showModal() : toast("Create a notebook first", "warning");
  $$('[data-source-type]').forEach(button => button.onclick = () => {
    state.sourceType = button.dataset.sourceType;
    $$('[data-source-type]').forEach(item => item.classList.toggle("active", item === button));
    $$('[data-source-content]').forEach(item => item.classList.toggle("active", item.dataset.sourceContent === state.sourceType));
  });
  $("#sourceForm").onsubmit = addSource;
  const dropZone = $("#dropZone");
  ["dragenter", "dragover"].forEach(name => dropZone.addEventListener(name, event => { event.preventDefault(); dropZone.classList.add("dragging"); }));
  ["dragleave", "drop"].forEach(name => dropZone.addEventListener(name, event => { event.preventDefault(); dropZone.classList.remove("dragging"); }));
  dropZone.addEventListener("drop", event => { if (event.dataTransfer.files.length) addPendingFiles(event.dataTransfer.files); });
  $("#sourceFile").onchange = event => addPendingFiles(event.target.files);
  $("#pendingFiles").onclick = event => {
    const remove = event.target.closest("[data-remove-pending]");
    if (!remove) return;
    state.pendingFiles.splice(Number(remove.dataset.removePending), 1);
    renderPendingFiles();
  };
  $("#allSourcesButton").onclick = async () => {
    if (!state.notebook) return;
    const context = currentContext();
    const sessions = sourceSessionsFor(state.notebook);
    const items = [...state.notebook.sources.map(item => item.enabled), ...sessions.map(item => item.enabled_as_source)];
    if (!items.length) return;
    const enable = items.some(value => !value);
    // These patches update one notebook file, so keep them ordered to avoid lost writes.
    for (const source of [...state.notebook.sources]) {
      await api(`/api/notebooks/${context.notebookId}/sources/${source.id}`, { method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ enabled: enable }) });
    }
    for (const session of sessions) {
      await api(`/api/notebooks/${context.notebookId}/sessions/${session.id}`, { method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ enabled_as_source: enable }) });
    }
    if (isCurrent(context)) await loadNotebook(context.notebookId, context.sessionId, { refresh: true });
  };
  $("#closePreview").onclick = () => $("#previewDialog").close();
  $("#closeIndex").onclick = () => $("#indexDialog").close();
  $("#closeEvidence").onclick = () => $("#evidenceDialog").close();
  $("#openEvidenceSource").onclick = followEvidence;
  $("#askScope").onclick = async () => {
    state.scopePurpose = "chat";
    $("#scopeDialogKicker").textContent = "Question context";
    $("#scopeDialogTitle").textContent = "Choose sources";
    $("#scopeDialogDescription").textContent = "Select the exact documents and transcript runs used by the next question. Viewing a transcript does not select it.";
    $("#scopePicker").innerHTML = '<p class="transcript-empty">Loading transcript runs...</p>';
    $("#scopeDialog").showModal();
    await renderScopePicker("chat");
  };
  $("#scopeSelectAll").onclick = () => $$('#scopePicker input:not([disabled])').forEach(input => { input.checked = true; });
  $("#scopeClearAll").onclick = () => $$('#scopePicker input:not([disabled])').forEach(input => { input.checked = false; });
  $("#scopeDialogForm").onsubmit = event => {
    if (event.submitter?.value === "cancel") return;
    const scope = readScopePicker();
    if (state.scopePurpose === "process") {
      state.processSourceIds = scope.source_ids;
      renderProcessScopeButton();
    } else {
      state.chatScope = scope;
      renderSources();
    }
  };
  $("#newChatButton").onclick = createChat;
  $("#temporaryChatButton").onclick = toggleTemporary;
  $("#chatList").onclick = async event => {
    const temporary = event.target.closest("[data-open-temporary]");
    if (temporary) { if (!state.temporaryChat) enterTemporary(); return; }
    const remove = event.target.closest("[data-delete-chat]");
    if (remove) {
      const context = currentContext();
      const chatId = remove.dataset.deleteChat;
      if ([...state.askRequests.values()].some(item => item.notebookId === context.notebookId && item.chatId === chatId && item.status === "pending")) return toast("Wait for this chat's answer before deleting it", "warning");
      if (!await confirmDialog("Its conversation history will be permanently removed.", {
        title: "Delete saved chat?", confirmLabel: "Delete chat", danger: true,
      })) return;
      await api(`/api/notebooks/${context.notebookId}/chats/${chatId}`, { method: "DELETE" });
      state.completedTurns.delete(`${context.notebookId}:${chatId}`);
      if (isCurrent(context)) await loadNotebook(context.notebookId, context.sessionId);
      return;
    }
    const open = event.target.closest("[data-open-chat]");
    if (open) await selectChat(open.dataset.openChat);
  };

  $("#webSearchToggle").onchange = event => patchNotebook({ web_search: event.target.checked });
  $("#citationsToggle").onchange = async event => {
    await patchNotebook({ citations_enabled: event.target.checked });
    if (!event.target.checked && $("#evidenceDialog").open) $("#evidenceDialog").close();
    for (const view of state.artifactViews.values()) view.classList.toggle("citations-hidden", !event.target.checked);
  };
  $("#inlineChatImagesToggle").onchange = event => patchNotebook({ inline_chat_images_enabled: event.target.checked });
  $("#mcpList").onchange = () => patchNotebook({ enabled_mcps: $$('[data-mcp]:checked').map(input => input.dataset.mcp) });
  ["index_model", "ask_model", "study_model", "apps_model"].forEach(field => $(`[name="${field}"]`).onchange = () => {
    renderModelMeta(field);
    if (field === "apps_model") renderAppsReasoning({ ...currentSettings(), apps_reasoning_effort: "" });
  });
  $("#openCodeSettingsForm").onsubmit = async event => { event.preventDefault(); try { await saveSettings(); } catch (error) { toast(error.message, "error"); } };
  $("#transcriptionSettingsForm").onsubmit = async event => { event.preventDefault(); try { await saveSettings(); } catch (error) { toast(error.message, "error"); } };
  $("#embeddingSettingsForm").onsubmit = async event => { event.preventDefault(); try { await saveSettings(); } catch (error) { toast(error.message, "error"); } };
  $("#imageSettingsForm").onsubmit = async event => { event.preventDefault(); await saveImageSettings(); };
  ["#openCodeSettingsForm", "#transcriptionSettingsForm", "#embeddingSettingsForm", "#imageSettingsForm"].forEach(selector => {
    $(selector).addEventListener("input", event => {
      state.settingsDirty = true;
      state.settingsRevision += 1;
      if (event.target === $("#transcriptionEngine")) renderTranscriptionEngine();
      if (["#transcriptionApiModel", "#transcriptionMode"].includes(`#${event.target.id}`)) renderTranscriptionMode();
    });
    $(selector).addEventListener("change", event => {
      state.settingsDirty = true;
      state.settingsRevision += 1;
      if (event.target === $("#transcriptionEngine")) renderTranscriptionEngine();
      if (["#transcriptionApiModel", "#transcriptionMode"].includes(`#${event.target.id}`)) renderTranscriptionMode();
    });
  });
  $("#testEmbeddingButton").onclick = async () => {
    const button = $("#testEmbeddingButton");
    const owner = state.notebook?.id;
    button.disabled = true;
    $("#embeddingTestResult").textContent = "Testing endpoint with a short sample...";
    try {
      const result = await api("/api/embeddings/test", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ ...embeddingFromControls(), ...(owner ? { notebook_id: owner } : {}) }) });
      if (state.notebook?.id === owner) $("#embeddingTestResult").textContent = result.message || (result.ok ? `Connected: ${result.model}, ${result.dimensions} dimensions` : "Connection test failed");
    } catch (error) { if (state.notebook?.id === owner) $("#embeddingTestResult").textContent = error.message; }
    finally { button.disabled = false; }
  };
  $("#testImageButton").onclick = () => saveImageSettings(true);
  $$('[data-test-model]').forEach(button => button.onclick = async () => {
    const select = $(`[name="${button.dataset.testModel}"]`);
    button.disabled = true; button.textContent = "Testing image input...";
    try {
      await saveSettings({ quiet: true });
      const result = await api("/api/models/test-image", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ model: select.value }) });
      toast(result.image_supported ? `${select.value} accepted the image test` : `${select.value} did not confirm image support`, result.image_supported ? "info" : "warning");
    } catch (error) { toast(error.message, "error"); }
    finally { button.disabled = false; button.textContent = "Test image input"; }
  });
  $("#whisperSelect").onchange = renderWhisperGuide;
  $("#whisperState").onclick = async event => {
    const button = event.target.closest("[data-download-model]");
    if (!button) return;
    try { await api(`/api/whisper-models/${encodeURIComponent(button.dataset.downloadModel)}/download`, { method: "POST" }); await refreshWhisperModels(); toast("Whisper model download started"); } catch (error) { toast(error.message, "error"); }
  };

  $("#recordButton").onclick = startRecording;
  $("#stopRecordingButton").onclick = () => stopRecording();
  $("#pauseRecordingButton").onclick = togglePause;
  $("#finishRecordingButton").onclick = finishRecording;
  $("#captureTargetButton").onclick = async () => {
    const capture = state.capture;
    if (!capture) return;
    await loadNotebook(capture.notebookId, capture.sessionId);
    openTranscriptTab();
  };
  window.addEventListener("beforeunload", event => {
    if (state.capture || state.temporaryChat?.turns?.length) { event.preventDefault(); event.returnValue = ""; }
  });
  window.addEventListener("popstate", async () => {
    const route = currentRoute();
    if (route.library) { openLibrary({ historyMode: "none" }); return; }
    if (route.notebookId && route.notebookId !== state.notebook?.id) {
      try { await openNotebookFromLibrary(route.notebookId, { historyMode: "none" }); }
      catch (_) { openLibrary({ historyMode: "replace" }); }
      return;
    }
    closeLibrary({ historyMode: "none" });
  });
  $("#replaceRecordingButton").onclick = async event => {
    event.preventDefault();
    if (!state.notebook || state.capture) return;
    const context = currentContext();
    $("#confirmRecordingDialog").close();
    const notebook = await api(`/api/notebooks/${context.notebookId}/sessions/${context.sessionId}/discard`, { method: "POST" });
    if (!applyNotebook(notebook, context)) return;
    await startRecording();
  };
  $("#refreshNotesButton").onclick = () => refreshNotebookSummary();
  $("#studioRecordButton").onclick = newRecording;
  $("#railAddSourceButton").onclick = () => state.notebook ? $("#sourceModal").showModal() : toast("Create a notebook first", "warning");
  $("#railTranscriptButton").onclick = openTranscriptTab;
  $("#questionThread").onclick = event => {
    if (event.target.closest("[data-open-image-settings]")) { $(".image-settings-section").open = true; showPanel("sources"); $("#imageBaseUrl").focus(); return; }
    const prompt = event.target.closest("[data-prompt]");
    if (prompt) askQuestion(prompt.dataset.prompt);
    if (event.target.closest("[data-retry-question]")) {
      const request = state.askRequests.get(currentContext()?.key);
      if (request?.status === "error") askQuestion(request.question);
    }
  };
  $("#askForm").onsubmit = async event => {
    event.preventDefault();
    const question = $("#questionInput").value.trim();
    if (!question || !state.notebook) return;
    await askQuestion(question);
  };
  $("#questionInput").oninput = rememberDraft;
  $("#questionInput").onkeydown = event => {
    if (event.key === "Enter" && !event.shiftKey && !event.isComposing) { event.preventDefault(); $("#askForm").requestSubmit(); }
  };
  document.addEventListener("click", event => {
    const citation = event.target.closest("[data-citation]");
    if (citation) openCitation(citation.dataset.citation);
  });
}

async function removeSource(sourceId) {
  if (!state.notebook) return;
  const context = currentContext();
  if (!await confirmDialog("The indexed source and its notebook copy will be permanently removed.", {
    title: "Delete source?", confirmLabel: "Delete source", danger: true,
  })) return;
  await api(`/api/notebooks/${context.notebookId}/sources/${sourceId}`, { method: "DELETE" });
  if (isCurrent(context)) await loadNotebook(context.notebookId, context.sessionId, { refresh: true });
}

async function removeSession(sessionId) {
  if (!state.notebook) return;
  const context = currentContext();
  if (state.capture?.notebookId === context.notebookId && state.capture.sessionId === sessionId) return toast("Wait until this recording has stopped and saved", "warning");
  if (!await confirmDialog("The transcript, its transcription runs, and saved audio will be permanently removed.", {
    title: "Delete transcript?", confirmLabel: "Delete transcript", danger: true,
  })) return;
  const notebook = await api(`/api/notebooks/${context.notebookId}/sessions/${sessionId}`, { method: "DELETE" });
  applyNotebook(notebook, context);
}

async function reindexSource(sourceId) {
  if (!state.notebook) return;
  const context = currentContext();
  try {
    await saveSettings({ quiet: true });
    await api(`/api/notebooks/${context.notebookId}/sources/${sourceId}/index`, { method: "POST" });
    if (isCurrent(context)) await loadNotebook(context.notebookId, context.sessionId, { refresh: true });
    toast("Source re-indexing started");
  } catch (error) { toast(error.message, "error"); }
}

async function askAboutSession(sessionId) {
  await activateSession(sessionId);
  activateTabByType("chat");
  showPanel("work");
  $("#questionInput").focus();
}

async function processSession(sessionId) {
  await selectTranscript(sessionId);
  activateTranscriptPane("processed");
  await generateClarified();
}

initWorkspace({ views: { chat: $("#chatView"), notebook_summary: $("#summaryView"), transcript: $("#transcriptView"), artifact: artifactView } });
initTheme();
initPanels();
initArtifactsUi({ reload: async () => {
  const context = currentContext();
  if (context) await loadNotebook(context.notebookId, context.sessionId, { refresh: true });
} });
initSourcesUi({
  context: currentContext,
  isCurrent,
  reload: async context => { if (state.notebook?.id === context.notebookId) await loadNotebook(context.notebookId, context.sessionId, { refresh: true }); },
  openSession: async sessionId => { await selectTranscript(sessionId); },
  renameSource,
  renameSession,
  removeSource,
  removeSession,
  reindexSource,
  askAboutSession,
  processSession,
  retranscribeSession: retranscribeRun,
  refreshIconState: () => renderSources(),
});
bindEvents();
bootstrap().catch(error => toast(error.message, "error"));
