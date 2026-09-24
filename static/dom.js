export const $ = (selector, root = document) => root.querySelector(selector);
export const $$ = (selector, root = document) => [...root.querySelectorAll(selector)];

export function escapeHtml(value = "") {
  return String(value).replace(/[&<>'"]/g, char => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", "'": "&#39;", '"': "&quot;",
  })[char]);
}

export function inlineMarkdown(value) {
  return escapeHtml(value)
    .replace(/\*\*(.+?)\*\*/g, "<strong>$1</strong>")
    .replace(/`(.+?)`/g, "<code>$1</code>")
    .replace(/\[((?:SRC|LECT|IMG)-[^\]]+)\]/g, '<button class="citation-link" data-citation="$1">$1</button>')
    .replace(/\[(https?:\/\/[^\]]+)\]/g, '<button class="citation-link web-citation" data-citation="$1">web ↗</button>');
}

export function markdown(value = "") {
  const html = [];
  let inList = false;
  for (const line of String(value).split(/\r?\n/)) {
    const heading = line.match(/^(#{1,3})\s+(.+)$/);
    const item = line.match(/^\s*[-*]\s+(.+)$/);
    if (heading) {
      if (inList) { html.push("</ul>"); inList = false; }
      const level = Math.min(3, heading[1].length + 1);
      html.push(`<h${level}>${inlineMarkdown(heading[2])}</h${level}>`);
    } else if (item) {
      if (!inList) { html.push("<ul>"); inList = true; }
      html.push(`<li>${inlineMarkdown(item[1])}</li>`);
    } else if (line.trim()) {
      if (inList) { html.push("</ul>"); inList = false; }
      html.push(`<p>${inlineMarkdown(line)}</p>`);
    }
  }
  if (inList) html.push("</ul>");
  return html.join("");
}

export function formatDate(value) {
  return value ? new Intl.DateTimeFormat(undefined, { month: "short", day: "numeric", year: "numeric" }).format(new Date(value)) : "";
}

export function formatDuration(seconds = 0) {
  return `${Math.floor(seconds / 60).toString().padStart(2, "0")}:${Math.floor(seconds % 60).toString().padStart(2, "0")}`;
}

export function formatBytes(bytes = 0) {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
}

export function toast(message, kind = "info") {
  const node = document.createElement("div");
  node.className = `toast ${kind}`;
  node.textContent = message;
  $("#toastRegion").append(node);
  setTimeout(() => node.remove(), 4800);
}

let actionDialogResolve = null;

function finishActionDialog(value) {
  const dialog = $("#actionDialog");
  if (!dialog || !actionDialogResolve) return;
  const resolve = actionDialogResolve;
  actionDialogResolve = null;
  if (dialog.open) dialog.close();
  resolve(value);
}

export function openActionDialog(options = {}) {
  const dialog = $("#actionDialog");
  if (!dialog) return Promise.resolve(options.prompt ? null : false);
  if (actionDialogResolve) finishActionDialog(null);
  const priorFocus = document.activeElement;
  const form = $("#actionDialogForm");
  const input = $("#actionDialogInput");
  const field = $("#actionDialogField");
  const error = $("#actionDialogError");
  const confirm = $("#actionDialogConfirm");
  $("#actionDialogEyebrow").textContent = options.eyebrow || (options.danger ? "Please confirm" : "Verlium");
  $("#actionDialogTitle").textContent = options.title || "Continue?";
  $("#actionDialogMessage").textContent = options.message || "";
  $("#actionDialogLabel").textContent = options.label || "Name";
  $("#actionDialogCancel").textContent = options.cancelLabel || "Cancel";
  confirm.textContent = options.confirmLabel || "Continue";
  confirm.className = options.danger ? "danger-button" : "primary-button";
  field.classList.toggle("hidden", !options.prompt);
  input.value = options.value || "";
  input.placeholder = options.placeholder || "";
  input.required = Boolean(options.required);
  error.textContent = "";
  input.removeAttribute("aria-invalid");
  const cleanup = () => {
    form.removeEventListener("submit", submit);
    dialog.removeEventListener("cancel", cancel);
    dialog.removeEventListener("keydown", trapFocus);
    dialog.querySelectorAll("[data-action-dialog-cancel]").forEach(button => button.removeEventListener("click", cancel));
    if (priorFocus instanceof HTMLElement && document.contains(priorFocus)) priorFocus.focus();
  };
  const settle = value => {
    const resolve = actionDialogResolve;
    if (!resolve) return;
    actionDialogResolve = null;
    if (dialog.open) dialog.close();
    cleanup();
    resolve(value);
  };
  const cancel = event => { event?.preventDefault(); settle(options.prompt ? null : false); };
  const submit = event => {
    event.preventDefault();
    if (!options.prompt) { settle(true); return; }
    const value = input.value.trim();
    if (options.required && !value) {
      error.textContent = options.validationMessage || "Enter a value to continue.";
      input.setAttribute("aria-invalid", "true");
      input.focus();
      return;
    }
    settle(value);
  };
  const trapFocus = event => {
    if (event.key !== "Tab") return;
    const focusable = $$('button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])', dialog)
      .filter(element => !element.closest(".hidden"));
    if (!focusable.length) return;
    const first = focusable[0];
    const last = focusable[focusable.length - 1];
    if (event.shiftKey && document.activeElement === first) { event.preventDefault(); last.focus(); }
    else if (!event.shiftKey && document.activeElement === last) { event.preventDefault(); first.focus(); }
  };
  form.addEventListener("submit", submit);
  dialog.addEventListener("cancel", cancel);
  dialog.addEventListener("keydown", trapFocus);
  dialog.querySelectorAll("[data-action-dialog-cancel]").forEach(button => button.addEventListener("click", cancel));
  dialog.showModal();
  (options.prompt ? input : confirm).focus();
  requestAnimationFrame(() => (options.prompt ? input : confirm).focus());
  return new Promise(resolve => { actionDialogResolve = resolve; });
}

export function confirmDialog(message, options = {}) {
  return openActionDialog({ ...options, message, prompt: false });
}

export function promptDialog(title, options = {}) {
  return openActionDialog({ ...options, title, prompt: true, required: options.required !== false });
}

let openMenu = null;
let menuCleanup = null;
let menuReturnFocus = null;
let menuAnchor = null;

function clampMenuPosition(menu, x, y) {
  const margin = 8;
  const width = menu.offsetWidth || 220;
  const height = menu.offsetHeight || 160;
  const left = Math.max(margin, Math.min(x, innerWidth - width - margin));
  const top = Math.max(margin, Math.min(y, innerHeight - height - margin));
  menu.style.left = `${Math.round(left)}px`;
  menu.style.top = `${Math.round(top)}px`;
}

export function openPopupMenu(menu, items, options = {}) {
  closePopupMenu();
  if (!menu || !items.length) return;
  menu.setAttribute("aria-label", options.label || "Actions");
  menu.innerHTML = items.map((item, index) => item.separator
    ? '<div class="popup-separator" role="separator"></div>'
    : `<button type="button" role="menuitem" data-menu-index="${index}" ${item.disabled ? "disabled" : ""} class="${item.danger ? "danger" : ""}"><span>${escapeHtml(item.label)}</span>${item.checked ? '<b aria-hidden="true">✓</b>' : ""}</button>`).join("");
  menu.classList.remove("hidden");
  const anchor = options.anchor;
  menuAnchor = anchor || null;
  menuAnchor?.setAttribute("aria-expanded", "true");
  if (options.x != null && options.y != null) {
    clampMenuPosition(menu, options.x, options.y);
  } else if (anchor) {
    const rect = anchor.getBoundingClientRect();
    clampMenuPosition(menu, rect.left, rect.bottom + 4);
  } else {
    clampMenuPosition(menu, 12, 80);
  }
  menuReturnFocus = options.returnFocus || document.activeElement;
  const buttons = $$('[role="menuitem"]:not([disabled])', menu);
  const click = event => {
    const button = event.target.closest("[data-menu-index]");
    if (!button || button.disabled) return;
    const item = items[Number(button.dataset.menuIndex)];
    closePopupMenu(false);
    item?.action?.();
  };
  const keydown = event => {
    if (event.key === "Escape") { event.preventDefault(); closePopupMenu(); return; }
    if (event.key === "Tab") { closePopupMenu(false); return; }
    if (!["ArrowDown", "ArrowUp", "Home", "End", "Enter", " "].includes(event.key)) return;
    const active = document.activeElement;
    if (event.key === "Enter" || event.key === " ") {
      if (active && active.matches('[role="menuitem"]')) { event.preventDefault(); active.click(); }
      return;
    }
    if (!buttons.length) return;
    event.preventDefault();
    const index = buttons.indexOf(active);
    const next = event.key === "Home" ? 0
      : event.key === "End" ? buttons.length - 1
      : event.key === "ArrowDown" ? (index + 1) % buttons.length
      : (index <= 0 ? buttons.length - 1 : index - 1);
    buttons[next].focus();
  };
  const outside = event => { if (!menu.contains(event.target)) closePopupMenu(false); };
  const close = () => closePopupMenu(false);
  menu.addEventListener("click", click);
  document.addEventListener("keydown", keydown, true);
  document.addEventListener("pointerdown", outside, true);
  window.addEventListener("resize", close);
  if (options.closeOnScroll !== false) window.addEventListener("scroll", close, true);
  menuCleanup = () => {
    menu.removeEventListener("click", click);
    document.removeEventListener("keydown", keydown, true);
    document.removeEventListener("pointerdown", outside, true);
    window.removeEventListener("resize", close);
    if (options.closeOnScroll !== false) window.removeEventListener("scroll", close, true);
    menuCleanup = null;
    openMenu = null;
  };
  openMenu = menu;
  const first = buttons[0] || $('[role="menuitem"]', menu);
  first?.focus();
}

export function closePopupMenu(restoreFocus = true) {
  if (!openMenu) return;
  const menu = openMenu;
  const focusTarget = menuReturnFocus;
  menuCleanup?.();
  menu.classList.add("hidden");
  menu.innerHTML = "";
  menuAnchor?.setAttribute("aria-expanded", "false");
  menuAnchor = null;
  if (restoreFocus && focusTarget && document.contains(focusTarget)
      && (menu.contains(document.activeElement) || document.activeElement === document.body)) {
    focusTarget.focus();
  }
}

export function popupMenuOpen() {
  return Boolean(openMenu && !openMenu.classList.contains("hidden"));
}
