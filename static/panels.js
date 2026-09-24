import { $, $$ } from "./dom.js";
import { state } from "./state.js";
import { PANEL_LIMITS, mutateWorkspace, onWorkspaceRender } from "./workspace.js";

const WORKSPACE_MIN = 320;
const SHELL_PADDING = 32;
const SHELL_GAPS = 24;

const PANELS = {
  sources: { cssVar: "--sources-width", field: "sources_width", collapsed: "sources_collapsed", resizer: "#sourcesResizer" },
  studio: { cssVar: "--studio-width", field: "studio_width", collapsed: "studio_collapsed", resizer: "#studioResizer" },
};

function available() {
  return innerWidth - SHELL_PADDING - SHELL_GAPS;
}

function storedWidth(name) {
  const workspace = state.workspace;
  const value = name === "sources" ? workspace?.sources_width : workspace?.studio_width;
  const [min, max] = PANEL_LIMITS[name];
  return Math.round(Math.max(min, Math.min(max, Number(value) || (name === "sources" ? 280 : 320))));
}

function effectiveWidths() {
  let sources = storedWidth("sources");
  let studio = storedWidth("studio");
  const room = Math.max(0, available() - WORKSPACE_MIN);
  if (sources + studio > room && room >= PANEL_LIMITS.sources[0] + PANEL_LIMITS.studio[0]) {
    let excess = sources + studio - room;
    const sSlack = sources - PANEL_LIMITS.sources[0];
    const tSlack = studio - PANEL_LIMITS.studio[0];
    const total = sSlack + tSlack;
    if (total > 0) {
      const sCut = Math.min(sSlack, Math.floor(excess * sSlack / total));
      const tCut = Math.min(tSlack, excess - sCut);
      sources -= sCut;
      studio -= tCut;
      excess -= sCut + tCut;
      if (excess > 0) {
        const sMore = Math.min(sources - PANEL_LIMITS.sources[0], excess);
        sources -= sMore;
        const tMore = Math.min(studio - PANEL_LIMITS.studio[0], excess - sMore);
        studio -= tMore;
      }
    }
  }
  return { sources, studio };
}

export function clampPanelWidth(name, raw) {
  const [min, max] = PANEL_LIMITS[name];
  const other = name === "sources" ? effectiveWidths().studio : effectiveWidths().sources;
  const otherMin = name === "sources" ? PANEL_LIMITS.studio[0] : PANEL_LIMITS.sources[0];
  const room = Math.max(min, available() - WORKSPACE_MIN - Math.max(other, otherMin));
  const value = Number(raw);
  if (!Number.isFinite(value)) return min;
  return Math.round(Math.max(min, Math.min(max, Math.min(value, room))));
}

export function isCollapsed(name) {
  const workspace = state.workspace;
  if (!workspace) return false;
  return name === "sources" ? workspace.sources_collapsed : workspace.studio_collapsed;
}

export function togglePanel(name) {
  if (innerWidth <= 920) return;
  mutateWorkspace(workspace => {
    workspace[PANELS[name].collapsed] = !workspace[PANELS[name].collapsed];
  });
}

export function expandPanel(name) {
  mutateWorkspace(workspace => {
    workspace[PANELS[name].collapsed] = false;
  });
}

export function applyPanelLayout() {
  const shell = $(".app-shell");
  if (!shell) return;
  if (!state.workspace || innerWidth <= 920) {
    shell.style.removeProperty("--sources-width");
    shell.style.removeProperty("--studio-width");
  } else {
    const widths = effectiveWidths();
    shell.style.setProperty("--sources-width", `${isCollapsed("sources") ? 48 : widths.sources}px`);
    shell.style.setProperty("--studio-width", `${isCollapsed("studio") ? 48 : widths.studio}px`);
  }
  refreshPanelControls();
}

function refreshPanelControls() {
  $$("[data-collapse-panel]").forEach(button => {
    const name = button.dataset.collapsePanel;
    if (innerWidth <= 920) {
      button.setAttribute("aria-label", "Return to Chat");
      button.title = "Return to Chat";
      button.setAttribute("aria-expanded", "true");
      button.innerHTML = "&#x00D7;";
      return;
    }
    const collapsed = isCollapsed(name);
    const label = `${collapsed ? "Expand" : "Collapse"} ${name === "sources" ? "Sources" : "Studio"}`;
    button.setAttribute("aria-label", label);
    button.title = label;
    button.setAttribute("aria-expanded", String(!collapsed));
    if (name === "sources") button.innerHTML = collapsed ? "&#x203A;" : "&#x2039;";
    else button.innerHTML = collapsed ? "&#x2039;" : "&#x203A;";
  });
  const workspace = state.workspace;
  [["sources", "#sourcesResizer"], ["studio", "#studioResizer"]].forEach(([name, selector]) => {
    const resizer = $(selector);
    if (!resizer) return;
    const value = name === "sources" ? workspace?.sources_width : workspace?.studio_width;
    if (Number.isFinite(Number(value))) {
      resizer.setAttribute("aria-valuenow", String(value));
      resizer.setAttribute("aria-valuetext", `${value} pixels`);
    }
  });
}

function bindResizer(name) {
  const resizer = $(PANELS[name].resizer);
  if (!resizer) return;
  let drag = null;
  const current = () => storedWidth(name);
  const apply = value => {
    $(".app-shell")?.style.setProperty(PANELS[name].cssVar, `${value}px`);
    resizer.setAttribute("aria-valuenow", String(value));
    resizer.setAttribute("aria-valuetext", `${value} pixels`);
  };
  resizer.addEventListener("pointerdown", event => {
    if (!state.workspace || !state.notebook) return;
    drag = { startX: event.clientX, start: current(), value: current() };
    resizer.setPointerCapture(event.pointerId);
    document.body.classList.add("resizing-panels");
    event.preventDefault();
  });
  resizer.addEventListener("pointermove", event => {
    if (!drag) return;
    const delta = event.clientX - drag.startX;
    const raw = name === "sources" ? drag.start + delta : drag.start - delta;
    drag.value = clampPanelWidth(name, raw);
    apply(drag.value);
  });
  const finish = () => {
    if (!drag) return;
    const value = drag.value;
    drag = null;
    document.body.classList.remove("resizing-panels");
    if (value !== current()) mutateWorkspace(workspace => { workspace[PANELS[name].field] = value; });
    else apply(value);
  };
  resizer.addEventListener("pointerup", finish);
  resizer.addEventListener("pointercancel", () => {
    drag = null;
    document.body.classList.remove("resizing-panels");
  });
  resizer.addEventListener("keydown", event => {
    if (!state.workspace) return;
    const step = event.shiftKey ? 40 : 12;
    const base = current();
    let value = null;
    if (event.key === "ArrowRight") value = clampPanelWidth(name, name === "sources" ? base + step : base - step);
    else if (event.key === "ArrowLeft") value = clampPanelWidth(name, name === "sources" ? base - step : base + step);
    else if (event.key === "Home") value = clampPanelWidth(name, PANEL_LIMITS[name][0]);
    else if (event.key === "End") value = clampPanelWidth(name, PANEL_LIMITS[name][1]);
    if (value == null) return;
    event.preventDefault();
    mutateWorkspace(workspace => { workspace[PANELS[name].field] = value; });
  });
}

export function initPanels() {
  bindResizer("sources");
  bindResizer("studio");
  $$('[data-rail-expand]').forEach(button => button.addEventListener("click", () => expandPanel(button.dataset.railExpand)));
  onWorkspaceRender(applyPanelLayout);
  window.addEventListener("resize", applyPanelLayout);
  applyPanelLayout();
}
