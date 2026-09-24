import { $, $$, escapeHtml, toast, openPopupMenu } from "./dom.js";
import { api } from "./api.js";
import { state } from "./state.js";

export const PANEL_LIMITS = { sources: [220, 420], studio: [240, 460], split: [0.2, 0.8] };

const DEFAULT_WORKSPACE = {
  groups: [{ id: "left", tabs: [{ id: "chat", type: "chat" }], active_tab_id: "chat" }],
  split_ratio: 0.55,
  sources_width: 280,
  studio_width: 320,
  sources_collapsed: false,
  studio_collapsed: false,
};

const TAB_CATALOG = [
  { type: "chat", id: "chat", label: "Chat", kicker: "Think with your sources" },
  { type: "notebook_summary", id: "notebook-summary", label: "Summary", kicker: "The big picture" },
  { type: "transcript", id: "transcript", label: "Transcript", kicker: "Read the saved transcript" },
];

const EXTRA_LABELS = { transcript: "Transcript", artifact: "Material", study_guide: "Study guide",
  quiz: "Quiz", flashcards: "Flashcards", slide_deck: "Slide deck", slides: "Slides", images: "Infographics" };

let views = {};
const renderListeners = [];
let dragTabId = "";
let dragGroupId = "";

export function onWorkspaceRender(listener) { renderListeners.push(listener); }
export function workspaceViews(map) { views = map || {}; }

export function tabLabel(tab) {
  if (tab?.type === "artifact") {
    return state.notebook?.artifacts?.find(item => item.id === tab.resource_id)?.title || "Material";
  }
  const catalog = TAB_CATALOG.find(item => item.type === tab?.type);
  if (catalog) return catalog.label;
  return EXTRA_LABELS[tab?.type] || "View";
}

export function tabKicker(tab) {
  if (tab?.type === "artifact") {
    const artifact = state.notebook?.artifacts?.find(item => item.id === tab.resource_id);
    return artifact ? `${EXTRA_LABELS[artifact.type] || "Material"} · saved in Studio` : "Saved material";
  }
  const catalog = TAB_CATALOG.find(item => item.type === tab?.type);
  if (catalog) return catalog.kicker;
  if (tab?.type === "transcript") return "Read the saved transcript";
  return "An open view";
}

function clampNumber(value, low, high, fallback) {
  const number = Number(value);
  if (!Number.isFinite(number)) return fallback;
  return Math.max(low, Math.min(high, number));
}

function normalizeTab(item, seen) {
  if (!item || typeof item !== "object") return null;
  const id = String(item.id || "").trim().slice(0, 120);
  const type = String(item.type || "").trim();
  if (!id || !type || seen.has(id) || (type === "artifact" && !item.resource_id)) return null;
  const tab = { id, type };
  if (item.resource_id) tab.resource_id = String(item.resource_id).trim().slice(0, 120);
  seen.add(id);
  return tab;
}

export function normalizeWorkspace(raw) {
  const source = raw && typeof raw === "object" ? raw : {};
  const workspace = { ...DEFAULT_WORKSPACE, ...source };
  const seen = new Set();
  let groups = [];
  if (Array.isArray(source.groups)) {
    for (const sourceGroup of source.groups.slice(0, 2)) {
      const tabs = (Array.isArray(sourceGroup?.tabs) ? sourceGroup.tabs : [])
        .map(item => normalizeTab(item, seen)).filter(Boolean);
      if (!tabs.length) continue;
      const ids = new Set(tabs.map(tab => tab.id));
      const active = ids.has(sourceGroup.active_tab_id) ? sourceGroup.active_tab_id : tabs[0].id;
      groups.push({ id: groups.length ? "right" : "left", tabs, active_tab_id: active });
    }
  } else if (Array.isArray(source.tabs)) {
    const tabs = source.tabs.map(item => normalizeTab(item, seen)).filter(Boolean);
    if (tabs.length) {
      const primary = tabs.some(tab => tab.id === source.primary_tab_id) ? source.primary_tab_id : tabs[0].id;
      const secondary = source.split && tabs.some(tab => tab.id === source.secondary_tab_id)
        && source.secondary_tab_id !== primary ? source.secondary_tab_id : "";
      if (secondary) {
        groups = [{ id: "left", tabs: tabs.filter(tab => tab.id !== secondary), active_tab_id: primary },
          { id: "right", tabs: tabs.filter(tab => tab.id === secondary), active_tab_id: secondary }];
      } else groups = [{ id: "left", tabs, active_tab_id: primary }];
    }
  }
  if (!groups.length) groups = structuredClone(DEFAULT_WORKSPACE.groups);
  workspace.groups = groups;
  delete workspace.tabs;
  delete workspace.primary_tab_id;
  delete workspace.secondary_tab_id;
  delete workspace.split;
  delete workspace.primary_collapsed;
  delete workspace.secondary_collapsed;
  workspace.split_ratio = Number(clampNumber(workspace.split_ratio, PANEL_LIMITS.split[0],
    PANEL_LIMITS.split[1], 0.55).toFixed(4));
  workspace.sources_width = Math.round(clampNumber(workspace.sources_width,
    PANEL_LIMITS.sources[0], PANEL_LIMITS.sources[1], 280));
  workspace.studio_width = Math.round(clampNumber(workspace.studio_width,
    PANEL_LIMITS.studio[0], PANEL_LIMITS.studio[1], 320));
  workspace.sources_collapsed = Boolean(workspace.sources_collapsed);
  workspace.studio_collapsed = Boolean(workspace.studio_collapsed);
  return workspace;
}

export function adoptWorkspace(notebook) {
  if (!notebook) {
    state.workspace = null;
    state.workspaceNotebookId = "";
    state.workspaceRevision = null;
    state.workspaceDirty = false;
    state.workspaceSaveTarget = null;
    clearTimeout(state.workspaceSaveTimer);
    state.mobileWorkspaceTabId = "";
    return;
  }
  const changed = state.workspaceNotebookId !== notebook.id;
  if (changed || !state.workspaceDirty) {
    state.workspace = normalizeWorkspace(notebook.workspace);
    state.workspaceNotebookId = notebook.id;
    state.workspaceRevision = Number.isInteger(notebook.revision) ? notebook.revision : null;
    state.workspaceDirty = false;
    state.workspaceSaveTarget = null;
    clearTimeout(state.workspaceSaveTimer);
    if (changed) state.mobileWorkspaceTabId = "";
  }
}

function allTabs(workspace = state.workspace) {
  return workspace?.groups.flatMap(group => group.tabs) || [];
}

export function findTab(tabId) { return allTabs().find(tab => tab.id === tabId) || null; }

function findGroupForTab(workspace, tabId) {
  return workspace?.groups.find(group => group.tabs.some(tab => tab.id === tabId)) || null;
}

function activeTab(group) { return group?.tabs.find(tab => tab.id === group.active_tab_id) || group?.tabs[0] || null; }

function isMobile() { return matchMedia("(max-width: 920px)").matches; }

export function renderWorkspace() {
  const workspace = state.workspace;
  if (!state.notebook || !workspace) {
    $("#workspaceTabList")?.replaceChildren();
    $("#secondaryWorkspaceTabList")?.replaceChildren();
    if ($("#workspaceTabList")) $("#workspaceTabList")._renderedMarkup = null;
    if ($("#secondaryWorkspaceTabList")) $("#secondaryWorkspaceTabList")._renderedMarkup = null;
    $("#secondaryPane")?.classList.add("hidden");
    $("#paneDivider")?.classList.add("hidden");
    return;
  }
  applyShellState(workspace);
  renderGroups(workspace);
  const primary = isMobile() && state.mobileWorkspaceTabId
    ? findTab(state.mobileWorkspaceTabId) || activeTab(workspace.groups[0])
    : activeTab(workspace.groups[0]);
  if (primary) {
    $("#workspaceTitle").textContent = tabLabel(primary);
    $("#workspaceKicker").textContent = tabKicker(primary);
  }
  for (const listener of renderListeners) listener(workspace);
}

function applyShellState(workspace) {
  const shell = $(".app-shell");
  if (!shell) return;
  shell.classList.toggle("sources-collapsed", workspace.sources_collapsed);
  shell.classList.toggle("studio-collapsed", workspace.studio_collapsed);
  shell.style.setProperty("--sources-width", workspace.sources_collapsed ? "48px" : `${workspace.sources_width}px`);
  shell.style.setProperty("--studio-width", workspace.studio_collapsed ? "48px" : `${workspace.studio_width}px`);
  shell.style.setProperty("--split-ratio", String(workspace.split_ratio));
}

function tabMarkup(tab, group, active) {
  return `<div class="workspace-tab${active ? " active" : ""}" role="tab" tabindex="${active ? 0 : -1}" aria-selected="${active}" draggable="true" data-tab-id="${escapeHtml(tab.id)}" data-group-id="${escapeHtml(group.id)}"><span class="tab-label">${escapeHtml(tabLabel(tab))}</span><button type="button" class="tab-close" data-close-tab="${escapeHtml(tab.id)}" aria-label="Close ${escapeHtml(tabLabel(tab))}" ${allTabs().length < 2 ? "disabled" : ""}>×</button></div>`;
}

function renderTabStrip(group, list) {
  if (!list) return;
  list.dataset.groupId = group?.id || "";
  const markup = (group?.tabs || []).map(tab => tabMarkup(tab, group, tab.id === group.active_tab_id)).join("");
  if (list._renderedMarkup !== markup) {
    list.innerHTML = markup;
    list._renderedMarkup = markup;
  }
}

function mountTab(tab, container) {
  if (!container) return;
  const registered = tab ? views[tab.type] : null;
  const view = typeof registered === "function" ? registered(tab) : registered;
  if (view) {
    if (container.firstElementChild === view && container.childElementCount === 1) return;
    const mounted = container.firstElementChild;
    if (mounted?.classList.contains("pane-view")) $("#viewPool")?.append(mounted);
    container.replaceChildren(view);
    return;
  }
  const mounted = container.firstElementChild;
  if (mounted?.classList.contains("pane-view")) $("#viewPool")?.append(mounted);
  const label = tab ? tabLabel(tab) : "No tab";
  const placeholder = document.createElement("div");
  placeholder.className = "pane-placeholder";
  placeholder.innerHTML = `<span aria-hidden="true">✦</span><h3>${escapeHtml(label)}</h3><p>${tab ? "This view is not available in this version yet." : "Choose a tab to show here."}</p>`;
  container.replaceChildren(placeholder);
}

function renderGroups(workspace) {
  const mobile = isMobile();
  const left = workspace.groups[0];
  const right = workspace.groups[1];
  const split = Boolean(right && !mobile);
  $("#workspacePanes").classList.toggle("split", split);
  if (mobile) {
    const mobileActive = findTab(state.mobileWorkspaceTabId)?.id || left.active_tab_id;
    const flatGroup = { id: "left", tabs: allTabs(workspace), active_tab_id: mobileActive };
    renderTabStrip(flatGroup, $("#workspaceTabList"));
  } else renderTabStrip(left, $("#workspaceTabList"));
  renderTabStrip(right, $("#secondaryWorkspaceTabList"));
  mountTab(mobile ? findTab(state.mobileWorkspaceTabId) || activeTab(left) : activeTab(left), $("#primaryPaneContent"));
  $("#secondaryPane").classList.toggle("hidden", !split);
  $("#paneDivider").classList.toggle("hidden", !split);
  if (split) mountTab(activeTab(right), $("#secondaryPaneContent"));
  else {
    const secondary = $("#secondaryPaneContent");
    const mounted = secondary?.firstElementChild;
    if (mounted?.classList.contains("pane-view")) $("#viewPool")?.append(mounted);
    secondary?.replaceChildren();
  }
  $("#paneDivider").setAttribute("aria-valuenow", String(Math.round(workspace.split_ratio * 100)));
}

export function activateTab(tabId) {
  const workspace = state.workspace;
  const group = findGroupForTab(workspace, tabId);
  if (!group) return;
  if (isMobile()) {
    state.mobileWorkspaceTabId = tabId;
    if (group.active_tab_id !== tabId) mutateWorkspace(ws => { findGroupForTab(ws, tabId).active_tab_id = tabId; }, { immediate: true });
    else renderWorkspace();
    return;
  }
  if (group.active_tab_id === tabId) return;
  mutateWorkspace(ws => { findGroupForTab(ws, tabId).active_tab_id = tabId; }, { immediate: true });
}

export function activateTabByType(type) {
  const tab = allTabs().find(item => item.type === type);
  if (tab) activateTab(tab.id);
}

export function addTab(type) {
  const catalog = TAB_CATALOG.find(item => item.type === type);
  if (!catalog || !state.workspace) return;
  const existing = allTabs().find(item => item.type === type);
  if (existing) { activateTab(existing.id); return; }
  mutateWorkspace(ws => {
    ws.groups[0].tabs.push({ id: catalog.id, type: catalog.type });
    ws.groups[0].active_tab_id = catalog.id;
  }, { immediate: true });
}

export function addResourceTab(resourceId) {
  if (!state.workspace || !resourceId) return;
  const id = `artifact:${resourceId}`;
  const existing = findTab(id);
  if (existing) { activateTab(existing.id); return; }
  mutateWorkspace(workspace => {
    workspace.groups[0].tabs.push({ id, type: "artifact", resource_id: resourceId });
    workspace.groups[0].active_tab_id = id;
  }, { immediate: true });
}

export function removeResourceTab(resourceId) {
  const tabId = `artifact:${resourceId}`;
  if (!state.workspace || !findTab(tabId)) return;
  mutateWorkspace(workspace => {
    const group = findGroupForTab(workspace, tabId);
    const index = group.tabs.findIndex(tab => tab.id === tabId);
    group.tabs.splice(index, 1);
    if (group.active_tab_id === tabId) group.active_tab_id = group.tabs[Math.min(index, group.tabs.length - 1)]?.id || "";
    workspace.groups = workspace.groups.filter(item => item.tabs.length);
    if (!workspace.groups.length) workspace.groups = structuredClone(DEFAULT_WORKSPACE.groups);
    workspace.groups.forEach((item, groupIndex) => { item.id = groupIndex ? "right" : "left"; });
  }, { immediate: true });
}

export function closeTab(tabId) {
  if (!state.workspace || allTabs().length < 2) return toast("Keep at least one tab open", "warning");
  mutateWorkspace(ws => {
    const group = findGroupForTab(ws, tabId);
    const index = group?.tabs.findIndex(tab => tab.id === tabId) ?? -1;
    if (!group || index < 0) return;
    group.tabs.splice(index, 1);
    if (group.active_tab_id === tabId) group.active_tab_id = group.tabs[Math.min(index, group.tabs.length - 1)]?.id || "";
    ws.groups = ws.groups.filter(item => item.tabs.length);
    ws.groups.forEach((item, groupIndex) => { item.id = groupIndex ? "right" : "left"; });
  }, { immediate: true });
}

function moveTabToGroup(tabId, side) {
  if (isMobile()) return;
  mutateWorkspace(ws => {
    const origin = findGroupForTab(ws, tabId);
    if (!origin) return;
    const index = origin.tabs.findIndex(tab => tab.id === tabId);
    const [tab] = origin.tabs.splice(index, 1);
    if (origin.active_tab_id === tabId) origin.active_tab_id = origin.tabs[Math.min(index, origin.tabs.length - 1)]?.id || "";
    let target = ws.groups.find(group => group.id === side);
    if (!target) {
      target = { id: side, tabs: [], active_tab_id: "" };
      ws.groups.push(target);
    }
    target.tabs.push(tab);
    target.active_tab_id = tab.id;
    ws.groups = ws.groups.filter(group => group.tabs.length);
    if (side === "left") ws.groups.sort(group => group === target ? -1 : 1);
    else ws.groups.sort(group => group === target ? 1 : -1);
    ws.groups.forEach((group, groupIndex) => { group.id = groupIndex ? "right" : "left"; });
  }, { immediate: true });
}

function moveTabWithin(tabId, delta) {
  mutateWorkspace(ws => {
    const group = findGroupForTab(ws, tabId);
    if (!group) return;
    const index = group.tabs.findIndex(tab => tab.id === tabId);
    const target = index + delta;
    if (target < 0 || target >= group.tabs.length) return;
    const [tab] = group.tabs.splice(index, 1);
    group.tabs.splice(target, 0, tab);
  }, { immediate: true });
}

function reorderTabRelative(tabId, targetGroupId, overId, before) {
  mutateWorkspace(ws => {
    const origin = findGroupForTab(ws, tabId);
    const target = ws.groups.find(group => group.id === targetGroupId);
    if (!origin || !target) return;
    const from = origin.tabs.findIndex(tab => tab.id === tabId);
    const [tab] = origin.tabs.splice(from, 1);
    if (origin.active_tab_id === tabId) origin.active_tab_id = origin.tabs[Math.min(from, origin.tabs.length - 1)]?.id || "";
    let index = target.tabs.findIndex(item => item.id === overId);
    if (index < 0) index = target.tabs.length;
    else if (!before) index += 1;
    target.tabs.splice(index, 0, tab);
    target.active_tab_id = tab.id;
    ws.groups = ws.groups.filter(group => group.tabs.length);
    ws.groups.forEach((group, groupIndex) => { group.id = groupIndex ? "right" : "left"; });
  }, { immediate: true });
}

function tabMenuItems(tab) {
  const workspace = state.workspace;
  const group = findGroupForTab(workspace, tab?.id);
  if (!workspace || !tab || !group) return [];
  const index = group.tabs.findIndex(item => item.id === tab.id);
  const other = workspace.groups.find(item => item !== group);
  const items = [
    { label: "Show tab", disabled: group.active_tab_id === tab.id, action: () => activateTab(tab.id) },
    { separator: true },
    { label: "Move tab left", disabled: index <= 0, action: () => moveTabWithin(tab.id, -1) },
    { label: "Move tab right", disabled: index >= group.tabs.length - 1, action: () => moveTabWithin(tab.id, 1) },
  ];
  if (!isMobile()) items.push({ label: other ? "Move to other group" : group.id === "left" ? "Move to new group right" : "Move to new group left",
    action: () => moveTabToGroup(tab.id, other?.id || (group.id === "left" ? "right" : "left")) });
  items.push({ separator: true },
    { label: "Close tab", danger: true, disabled: allTabs(workspace).length < 2, action: () => closeTab(tab.id) });
  return items;
}

function addMenuItems() {
  return TAB_CATALOG.map(catalog => {
    const existing = allTabs().find(tab => tab.type === catalog.type);
    return { label: existing ? `${catalog.label} · open` : catalog.label, checked: Boolean(existing),
      action: () => addTab(catalog.type) };
  });
}

function workspaceSnapshot() { return JSON.parse(JSON.stringify(state.workspace)); }

function scheduleWorkspaceSave() {
  if (!state.notebook || !state.workspace) return;
  state.workspaceSaveTarget = { notebookId: state.notebook.id, snapshot: workspaceSnapshot() };
  clearTimeout(state.workspaceSaveTimer);
  state.workspaceSaveTimer = setTimeout(pumpWorkspaceSave, 350);
}

export function flushWorkspace() {
  if (state.workspaceSaveTarget) { clearTimeout(state.workspaceSaveTimer); pumpWorkspaceSave(); }
}

async function pumpWorkspaceSave() {
  if (state.workspaceSaving) return;
  const target = state.workspaceSaveTarget;
  if (!target) return;
  state.workspaceSaveTarget = null;
  state.workspaceSaving = true;
  try { await sendWorkspaceSave(target, 1); }
  finally {
    state.workspaceSaving = false;
    if (state.workspaceSaveTarget) pumpWorkspaceSave();
  }
}

async function sendWorkspaceSave(target, retriesLeft) {
  const body = { ...target.snapshot };
  const expected = state.workspaceRevision;
  if (Number.isInteger(expected)) body.expected_revision = expected;
  try {
    await api(`/api/notebooks/${target.notebookId}/workspace`, {
      method: "PATCH", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body),
    });
    state.workspaceRevision = Number.isInteger(expected) ? expected + 1 : null;
    if (state.workspaceNotebookId === target.notebookId && JSON.stringify(state.workspace) === JSON.stringify(target.snapshot)) state.workspaceDirty = false;
  } catch (error) {
    if (error.status === 409 && retriesLeft > 0) {
      const notebook = await api(`/api/notebooks/${target.notebookId}`);
      if (state.workspaceNotebookId === target.notebookId) state.workspaceRevision = Number.isInteger(notebook.revision) ? notebook.revision : null;
      return sendWorkspaceSave(target, retriesLeft - 1);
    }
    if (error.status !== 404) toast(error.message, "error");
  }
}

export function mutateWorkspace(mutator, { immediate = false } = {}) {
  if (!state.workspace || !state.notebook) return;
  mutator(state.workspace);
  state.workspace = normalizeWorkspace(state.workspace);
  state.workspaceDirty = true;
  state.workspaceNotebookId = state.notebook.id;
  renderWorkspace();
  scheduleWorkspaceSave();
  if (immediate) flushWorkspace();
}

function cleanupDrag() {
  $$(".workspace-tab").forEach(item => item.classList.remove("dragging", "drag-over-before", "drag-over-after"));
  $("#workspaceDropOverlay")?.classList.add("hidden");
  $$('[data-drop-side]').forEach(zone => zone.classList.remove("active"));
}

function bindTabList(list) {
  if (!list) return;
  list.addEventListener("click", event => {
    const close = event.target.closest("[data-close-tab]");
    if (close) { event.stopPropagation(); closeTab(close.dataset.closeTab); return; }
    const tab = event.target.closest("[data-tab-id]");
    if (tab) activateTab(tab.dataset.tabId);
  });
  list.addEventListener("keydown", event => {
    const tab = event.target.closest("[data-tab-id]");
    if (!tab) return;
    const tabId = tab.dataset.tabId;
    const tabs = $$("[data-tab-id]", list);
    const index = tabs.indexOf(tab);
    if (event.key === "ContextMenu" || (event.shiftKey && event.key === "F10")) {
      event.preventDefault();
      openPopupMenu($("#popupMenu"), tabMenuItems(findTab(tabId)), { anchor: tab, label: `Tab actions for ${tabLabel(findTab(tabId))}` });
    } else if (event.key === "Enter" || event.key === " ") { event.preventDefault(); activateTab(tabId); }
    else if (event.key === "Delete" || event.key === "Backspace") { event.preventDefault(); closeTab(tabId); }
    else if (event.key === "ArrowRight" || event.key === "ArrowLeft") {
      event.preventDefault();
      if (event.ctrlKey) moveTabWithin(tabId, event.key === "ArrowRight" ? 1 : -1);
      else tabs[(index + (event.key === "ArrowRight" ? 1 : tabs.length - 1)) % tabs.length]?.focus();
    } else if (event.key === "Home" || event.key === "End") {
      event.preventDefault();
      (event.key === "Home" ? tabs[0] : tabs[tabs.length - 1])?.focus();
    }
  });
  list.addEventListener("contextmenu", event => {
    const tab = event.target.closest("[data-tab-id]");
    if (!tab) return;
    event.preventDefault();
    openPopupMenu($("#popupMenu"), tabMenuItems(findTab(tab.dataset.tabId)), { x: event.clientX, y: event.clientY, anchor: tab, label: "Tab actions" });
  });
  list.addEventListener("dragstart", event => {
    const tab = event.target.closest("[data-tab-id]");
    if (!tab || isMobile()) return;
    dragTabId = tab.dataset.tabId;
    dragGroupId = tab.dataset.groupId;
    event.dataTransfer.effectAllowed = "move";
    event.dataTransfer.setData("text/plain", dragTabId);
    tab.classList.add("dragging");
    $("#workspaceDropOverlay")?.classList.remove("hidden");
  });
  list.addEventListener("dragover", event => {
    if (!dragTabId || isMobile()) return;
    event.preventDefault();
    $$(".workspace-tab", list).forEach(item => item.classList.remove("drag-over-before", "drag-over-after"));
    const over = event.target.closest("[data-tab-id]");
    if (!over || over.dataset.tabId === dragTabId) return;
    const rect = over.getBoundingClientRect();
    over.classList.add(event.clientX < rect.left + rect.width / 2 ? "drag-over-before" : "drag-over-after");
  });
  list.addEventListener("drop", event => {
    if (!dragTabId || isMobile()) return;
    event.preventDefault();
    const over = event.target.closest("[data-tab-id]");
    if (over) {
      const rect = over.getBoundingClientRect();
      reorderTabRelative(dragTabId, list.dataset.groupId, over.dataset.tabId,
        event.clientX < rect.left + rect.width / 2);
    } else moveTabToGroup(dragTabId, list.dataset.groupId);
    dragTabId = dragGroupId = "";
    cleanupDrag();
  });
  list.addEventListener("dragend", () => { dragTabId = dragGroupId = ""; cleanupDrag(); });
}

function bindDropOverlay() {
  const overlay = $("#workspaceDropOverlay");
  if (!overlay) return;
  overlay.addEventListener("dragover", event => {
    if (!dragTabId || isMobile()) return;
    event.preventDefault();
    const side = event.target.closest("[data-drop-side]");
    $$('[data-drop-side]', overlay).forEach(zone => zone.classList.toggle("active", zone === side));
  });
  overlay.addEventListener("drop", event => {
    const side = event.target.closest("[data-drop-side]")?.dataset.dropSide;
    if (!dragTabId || !side || isMobile()) return;
    event.preventDefault();
    moveTabToGroup(dragTabId, side);
    dragTabId = dragGroupId = "";
    cleanupDrag();
  });
}

export function initWorkspace(options = {}) {
  views = options.views || views;
  bindTabList($("#workspaceTabList"));
  bindTabList($("#secondaryWorkspaceTabList"));
  bindDropOverlay();
  $("#addTabButton")?.addEventListener("click", event => {
    const button = event.currentTarget;
    button.setAttribute("aria-expanded", "true");
    openPopupMenu($("#popupMenu"), addMenuItems(), { anchor: button, label: "Add tab" });
  });
  bindDivider();
  window.addEventListener("resize", renderWorkspace);
}

function bindDivider() {
  const divider = $("#paneDivider");
  const panes = $("#workspacePanes");
  if (!divider || !panes) return;
  let dragging = false;
  const setRatio = (ratio, persist) => {
    const value = clampNumber(ratio, PANEL_LIMITS.split[0], PANEL_LIMITS.split[1], 0.55);
    panes.style.setProperty("--split-ratio", String(value));
    divider.setAttribute("aria-valuenow", String(Math.round(value * 100)));
    if (persist) mutateWorkspace(ws => { ws.split_ratio = Number(value.toFixed(4)); });
    else if (state.workspace) state.workspace.split_ratio = Number(value.toFixed(4));
  };
  const ratioFromEvent = event => {
    const rect = panes.getBoundingClientRect();
    return (event.clientX - rect.left) / Math.max(1, rect.width);
  };
  divider.addEventListener("pointerdown", event => {
    if ((state.workspace?.groups.length || 0) < 2) return;
    dragging = true;
    divider.setPointerCapture(event.pointerId);
    event.preventDefault();
  });
  divider.addEventListener("pointermove", event => { if (dragging) setRatio(ratioFromEvent(event), false); });
  divider.addEventListener("pointerup", event => {
    if (!dragging) return;
    dragging = false;
    setRatio(ratioFromEvent(event), true);
  });
  divider.addEventListener("pointercancel", () => { dragging = false; });
  divider.addEventListener("keydown", event => {
    const current = state.workspace?.split_ratio ?? 0.55;
    const step = event.shiftKey ? 0.05 : 0.02;
    if (event.key === "ArrowLeft" || event.key === "ArrowRight") {
      event.preventDefault();
      setRatio(current + (event.key === "ArrowRight" ? step : -step), true);
    } else if (event.key === "Home") { event.preventDefault(); setRatio(PANEL_LIMITS.split[0], true); }
    else if (event.key === "End") { event.preventDefault(); setRatio(PANEL_LIMITS.split[1], true); }
  });
}
