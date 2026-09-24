import { $, escapeHtml, formatDate, formatDuration, toast, openPopupMenu } from "./dom.js";
import { api, jsonPatch } from "./api.js";
import { state } from "./state.js";

const FULL_BADGES = ["PDF", "TXT", "MD", "JPG", "JPEG", "PNG", "WEBP"];
const BADGE_CLASSES = { PDF: "pdf", TXT: "text", MD: "markdown", JPG: "image", JPEG: "image",
  PNG: "image", WEBP: "image", IMG: "image", URL: "url", FILE: "file" };

let actions = {};
let suppressClickUntil = 0;

export function initSourcesUi(injected) {
  actions = injected || {};
  const list = $("#sourceList");
  if (!list) return;
  list.addEventListener("click", onClick);
  list.addEventListener("contextmenu", onContextMenu);
  list.addEventListener("keydown", onKeyDown);
  bindLongPress(list);
}

export function sourceBadge(source) {
  const display = String(source.display_type || "").trim().toUpperCase();
  if (display) return display;
  const extension = String(source.extension || "").trim().toUpperCase();
  if (extension) return extension;
  const name = String(source.original_path || source.path || source.title || "").split(/[\\/]/).pop() || "";
  const derived = name.includes(".") ? name.split(".").pop().toUpperCase() : "";
  if (FULL_BADGES.includes(derived)) return derived;
  return { pdf: "PDF", image: "IMG", text: "TXT", url: "URL" }[source.kind] || "FILE";
}

export function sourceSessionsFor(notebook = state.notebook) {
  const sessions = notebook?.sessions || [];
  return sessions.filter(session => session.id !== notebook?.recording_session_id
    && ["complete", "transcribed"].includes(session.status));
}

function indexLabel(status = "pending") {
  return ({ ready: "Indexed", indexing: "Indexing", error: "Index failed", pending: "Pending index" })[status] || status;
}

function sourceRow(source) {
  const status = source.index_status || "pending";
  const badge = sourceBadge(source);
  const progress = Number(source.index_progress ?? (status === "ready" ? 100 : 0));
  const stage = source.index_stage || indexLabel(status);
  return `<div class="source-item ${state.activeSourceId === source.id ? "active" : ""}" data-source-id="${source.id}">
    <span class="source-kind ${BADGE_CLASSES[badge] || "file"}" aria-hidden="true">${escapeHtml(badge)}</span>
    <button class="source-main" data-open-source="${source.id}" title="Preview ${escapeHtml(source.title)} · right-click or Shift+F10 for actions"><strong>${escapeHtml(source.title)}</strong><span class="source-status" title="${escapeHtml(source.index_error || "")}"><i class="status-dot ${escapeHtml(status)}"></i>${escapeHtml(indexLabel(status))}</span></button>
    <input class="source-check" type="checkbox" ${source.enabled ? "checked" : ""} aria-label="Use ${escapeHtml(source.title)} as a source">
    ${status === "indexing" ? `<div class="source-index-progress"><span><i style="width:${progress}%"></i></span><small>${escapeHtml(stage)} · ${progress}%</small></div>` : ""}
    ${status === "error" ? `<div class="source-index-error">${escapeHtml(source.index_error || "Could not build this index. Use Re-index to try again.")}</div>` : ""}
  </div>`;
}

function sessionRow(session) {
  const active = session.id === state.notebook?.active_session_id;
  const job = state.retranscriptionJobs.get(session.id)
    || (state.notebook?.jobs_active || []).find(item => item.kind === "retranscription" && item.target_id === session.id);
  const progress = Math.max(0, Math.min(100, Number(job?.progress || 0)));
  const stage = job?.stage || (job?.status === "queued" ? "Waiting to re-transcribe" : "Re-transcribing");
  return `<div class="source-item transcript-source ${active ? "active" : ""}" data-session-id="${session.id}">
    <span class="source-kind transcript" aria-hidden="true">TXT</span>
    <button class="source-main" data-open-session="${session.id}" title="Open transcript · right-click or Shift+F10 for actions"><strong>${escapeHtml(session.title)}</strong><span class="source-status"><i class="status-dot ${escapeHtml(session.index_status || "pending")}"></i>${formatDuration(session.duration_seconds)} · ${session.segment_count} segments · ${indexLabel(session.index_status)}</span></button>
    <input class="source-check session-source-check" type="checkbox" ${session.enabled_as_source ? "checked" : ""} aria-label="Use ${escapeHtml(session.title)} as a source">
    ${job ? `<div class="source-index-progress retranscription-progress"><span><i style="width:${progress}%"></i></span><small>${escapeHtml(stage)} · ${progress}%</small></div>` : ""}
  </div>`;
}

export function renderSourceRows() {
  const list = $("#sourceList");
  if (!list) return;
  const notebook = state.notebook;
  if (!notebook) { list.innerHTML = ""; return; }
  const sessions = sourceSessionsFor(notebook);
  const markup = [...sessions.map(sessionRow), ...(notebook.sources || []).map(sourceRow)].join("");
  if (list.innerHTML === markup) return;
  const template = document.createElement("div");
  template.innerHTML = markup;
  const existing = new Map([...list.children].map(row => [row.dataset.sessionId || row.dataset.sourceId, row]));
  for (const [index, next] of [...template.children].entries()) {
    const id = next.dataset.sessionId || next.dataset.sourceId;
    const row = existing.get(id);
    if (!row) { list.insertBefore(next, list.children[index] || null); continue; }
    existing.delete(id);
    if (row.className !== next.className) row.className = next.className;
    const currentMain = row.querySelector(".source-main");
    const nextMain = next.querySelector(".source-main");
    if (currentMain && nextMain) {
      currentMain.title = nextMain.title;
      currentMain.querySelector("strong").textContent = nextMain.querySelector("strong").textContent;
      const currentStatus = currentMain.querySelector(".source-status");
      const nextStatus = nextMain.querySelector(".source-status");
      if (currentStatus.outerHTML !== nextStatus.outerHTML) currentStatus.replaceWith(nextStatus);
    }
    const currentCheck = row.querySelector(".source-check");
    const nextCheck = next.querySelector(".source-check");
    if (currentCheck && nextCheck) {
      if (document.activeElement !== currentCheck) currentCheck.checked = nextCheck.checked;
      currentCheck.setAttribute("aria-label", nextCheck.getAttribute("aria-label"));
    }
    for (const selector of [".source-index-progress", ".source-index-error"]) {
      const current = row.querySelector(selector);
      const updated = next.querySelector(selector);
      if (current && updated) {
        if (current.innerHTML !== updated.innerHTML) current.innerHTML = updated.innerHTML;
      } else if (current) current.remove();
      else if (updated) row.append(updated);
    }
    if (row !== list.children[index]) list.insertBefore(row, list.children[index] || null);
  }
  for (const row of existing.values()) row.remove();
}

function rowFor(target) {
  return target.closest?.("[data-source-id], [data-session-id]") || null;
}

async function onClick(event) {
  if (event.target.closest("#popupMenu")) return;
  if (Date.now() < suppressClickUntil) {
    event.preventDefault();
    event.stopPropagation();
    return;
  }
  const row = rowFor(event.target);
  if (!row) return;
  const context = actions.context?.();
  if (!context) return;
  const checkbox = event.target.closest(".source-check");
  if (checkbox) {
    if (row.dataset.sessionId) {
      await api(`/api/notebooks/${context.notebookId}/sessions/${row.dataset.sessionId}`, jsonPatch({ enabled_as_source: checkbox.checked }));
    } else {
      await api(`/api/notebooks/${context.notebookId}/sources/${row.dataset.sourceId}`, jsonPatch({ enabled: checkbox.checked }));
    }
    if (actions.isCurrent?.(context)) await actions.reload?.(context);
    return;
  }
  if (event.target.closest("[data-open-source]")) {
    await previewSource(row.dataset.sourceId);
    return;
  }
  if (event.target.closest("[data-open-session]")) {
    await actions.openSession?.(row.dataset.sessionId);
  }
}

function onContextMenu(event) {
  const row = rowFor(event.target);
  if (!row) return;
  event.preventDefault();
  openRowMenu(row, { x: event.clientX, y: event.clientY, anchor: row });
}

function onKeyDown(event) {
  const row = rowFor(event.target);
  if (!row) return;
  if (event.key === "ContextMenu" || (event.shiftKey && event.key === "F10")) {
    event.preventDefault();
    openRowMenu(row, { anchor: row.querySelector(".source-main") || row });
  }
}

function bindLongPress(list) {
  let timer = null;
  let point = null;
  const clear = () => { clearTimeout(timer); timer = null; };
  list.addEventListener("pointerdown", event => {
    if (!["touch", "pen"].includes(event.pointerType)) return;
    const row = rowFor(event.target);
    if (!row) return;
    point = { x: event.clientX, y: event.clientY };
    timer = setTimeout(() => {
      timer = null;
      suppressClickUntil = Date.now() + 900;
      openRowMenu(row, { x: point.x, y: point.y });
      navigator.vibrate?.(10);
    }, 520);
  });
  ["pointerup", "pointermove", "pointercancel", "pointerleave"].forEach(name => list.addEventListener(name, clear));
}

function openRowMenu(row, options = {}) {
  const returnFocus = row.querySelector(".source-main") || row;
  openPopupMenu($("#popupMenu"), menuItemsFor(row), {
    ...options, closeOnScroll: false, returnFocus, label: "Source actions",
  });
}

function menuItemsFor(row) {
  const notebook = state.notebook;
  if (!notebook) return [];
  if (row.dataset.sessionId) {
    const session = notebook.sessions?.find(item => item.id === row.dataset.sessionId);
    if (!session) return [];
    const recording = state.capture?.sessionId === session.id
      || ["recording", "paused", "stopping", "draining", "finishing"].includes(session.status);
    const retranscribing = state.retranscriptionJobs.has(session.id);
    return [
      { label: "Open transcript", action: () => actions.openSession?.(session.id) },
      { label: "Rename", action: () => actions.renameSession?.(session.id, session.title) },
      { separator: true },
      { label: "Ask about transcript", action: () => actions.askAboutSession?.(session.id) },
      { label: "Process transcript", action: () => actions.processSession?.(session.id) },
      { label: retranscribing ? "Re-transcription in progress" : "Re-transcribe (keeps prior runs)",
        disabled: retranscribing, action: () => actions.retranscribeSession?.(session.id) },
      { label: "View index result", action: () => openSessionIndex(session.id) },
      { separator: true },
      { label: "Delete transcript", danger: true, disabled: recording, action: () => actions.removeSession?.(session.id) },
    ];
  }
  const source = notebook.sources?.find(item => item.id === row.dataset.sourceId);
  if (!source) return [];
  const items = [{ label: "Preview", action: () => previewSource(source.id) }];
  if (source.kind === "url") items.push({ label: "Open website", action: () => window.open(source.url, "_blank", "noopener") });
  else items.push({ label: "Download", action: () => downloadSource(source) });
  items.push(
    { separator: true },
    { label: "Rename", action: () => actions.renameSource?.(source.id, source.title) },
    { label: "View index result", action: () => openIndexResult(source.id) },
    { label: "Re-index", action: () => actions.reindexSource?.(source.id) },
    { separator: true },
    { label: "Delete source", danger: true, action: () => actions.removeSource?.(source.id) },
  );
  return items;
}

function viewerKind(source) {
  const badge = sourceBadge(source);
  if (badge === "PDF") return "pdf";
  if (["PNG", "JPG", "JPEG", "WEBP", "IMG", "GIF"].includes(badge)) return "image";
  return "text";
}

export async function previewSource(sourceId, options = {}) {
  const notebook = state.notebook;
  const source = notebook?.sources?.find(item => item.id === sourceId);
  if (!source) return;
  if (source.kind === "url") {
    window.open(source.url, "_blank", "noopener");
    return;
  }
  state.activeSourceId = sourceId;
  actions.refreshIconState?.();
  $("#previewTitle").textContent = source.title;
  $("#previewEmpty").classList.remove("hidden");
  $("#pdfViewer").classList.add("hidden");
  $("#imageViewer").classList.add("hidden");
  $("#textViewer").classList.add("hidden");
  const url = `/api/notebooks/${notebook.id}/sources/${source.id}/content`;
  $("#previewDialog").showModal();
  try {
    const viewer = viewerKind(source);
    if (viewer === "pdf") {
      $("#pdfViewer").src = options.pdfPage ? `${url}#page=${encodeURIComponent(String(options.pdfPage))}` : url;
      $("#pdfViewer").classList.remove("hidden");
    } else if (viewer === "image") {
      $("#imageViewer").src = url;
      $("#imageViewer").classList.remove("hidden");
    } else {
      $("#textViewer").textContent = await api(url);
      $("#textViewer").classList.remove("hidden");
    }
    $("#previewEmpty").classList.add("hidden");
  } catch (error) {
    $("#previewEmpty").textContent = error.message;
  }
}

export function downloadSource(source) {
  if (!state.notebook || source.kind === "url") return;
  const link = document.createElement("a");
  link.href = `/api/notebooks/${state.notebook.id}/sources/${source.id}/download`;
  link.download = source.title || "source";
  link.rel = "noopener";
  document.body.append(link);
  link.click();
  link.remove();
}

async function openIndexResult(sourceId) {
  const source = state.notebook?.sources?.find(item => item.id === sourceId);
  if (!source) return;
  $("#indexTitle").textContent = source.title;
  $("#indexResult").innerHTML = '<div class="index-waiting"><strong>Loading index</strong>Reading the saved retrieval result...</div>';
  $("#indexDialog").showModal();
  try {
    const result = await api(`/api/notebooks/${state.notebook.id}/sources/${sourceId}/index`);
    if (result.status !== "ready") {
      const detail = result.status === "error" ? result.error || "Indexing failed." : `${result.stage || "Indexing"} · ${result.progress || 0}%`;
      $("#indexResult").innerHTML = `<div class="index-waiting"><strong>${result.status === "error" ? "Index failed" : "Index not ready"}</strong>${escapeHtml(detail)}</div>`;
      return;
    }
    renderIndexResult(result, result.source_kind || "source");
  } catch (error) {
    $("#indexResult").innerHTML = `<div class="index-waiting"><strong>Could not read index</strong>${escapeHtml(error.message)}</div>`;
  }
}

async function openSessionIndex(sessionId) {
  const session = state.notebook?.sessions?.find(item => item.id === sessionId);
  if (!session) return;
  $("#indexTitle").textContent = session.title;
  $("#indexResult").innerHTML = '<div class="index-waiting"><strong>Loading index</strong>Reading the saved retrieval result...</div>';
  $("#indexDialog").showModal();
  try {
    const result = await api(`/api/notebooks/${state.notebook.id}/sessions/${sessionId}/index`);
    if (result.status !== "ready") {
      $("#indexResult").innerHTML = `<div class="index-waiting"><strong>Index not ready</strong>${escapeHtml(result.error || result.stage || "Waiting to index")}</div>`;
      return;
    }
    renderIndexResult(result, "transcript");
  } catch (error) {
    $("#indexResult").innerHTML = `<div class="index-waiting"><strong>Could not read index</strong>${escapeHtml(error.message)}</div>`;
  }
}

function renderIndexResult(result, kind) {
  const topics = (result.topics || []).map(item => `<span>${escapeHtml(item)}</span>`).join("");
  const keywords = (result.keywords || []).map(item => `<span>${escapeHtml(item)}</span>`).join("");
  const unit = kind === "transcript" ? "indexed segments" : "indexed chunks/pages";
  $("#indexResult").innerHTML = `<div class="index-meta"><span>${escapeHtml(kind)}</span><span>${result.chunk_count} ${unit}</span><span>${escapeHtml(result.model || "Unknown model")}</span><span>${escapeHtml(formatDate(result.created_at))}</span></div><div class="index-summary">${escapeHtml(result.summary || "No summary was returned.")}</div><h3>Topics</h3><div class="index-tags">${topics || "No topics returned."}</div><h3>Search keywords</h3><div class="index-tags keywords">${keywords || "No keywords returned."}</div>`;
}
