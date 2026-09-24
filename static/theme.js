import { $, openPopupMenu } from "./dom.js";

const STORAGE_KEY = "verlium.theme";
const LEGACY_STORAGE_KEY = "verity.theme";
const PREFERENCES = ["system", "light", "dark"];
const THEME_COLORS = { light: "#f5f6f8", dark: "#12151b" };
const media = matchMedia("(prefers-color-scheme: dark)");

export function themePreference() {
  try {
    const saved = localStorage.getItem(STORAGE_KEY) || localStorage.getItem(LEGACY_STORAGE_KEY);
    if (!localStorage.getItem(STORAGE_KEY) && saved) {
      localStorage.setItem(STORAGE_KEY, saved);
      localStorage.removeItem(LEGACY_STORAGE_KEY);
    }
    return PREFERENCES.includes(saved) ? saved : "system";
  } catch {
    return "system";
  }
}

function resolve(preference) {
  if (preference === "system") return media.matches ? "dark" : "light";
  return preference;
}

function apply(preference) {
  const resolved = resolve(preference);
  const root = document.documentElement;
  root.dataset.theme = resolved;
  root.dataset.themePreference = preference;
  const meta = $("#themeColorMeta");
  if (meta) meta.setAttribute("content", THEME_COLORS[resolved] || THEME_COLORS.light);
}

export function setThemePreference(preference) {
  const value = PREFERENCES.includes(preference) ? preference : "system";
  try { localStorage.setItem(STORAGE_KEY, value); } catch { /* storage unavailable */ }
  apply(value);
  syncButton(value);
  bindSystemListener(value);
}

function systemChange() {
  apply("system");
  syncButton("system");
}

let listening = false;
function bindSystemListener(preference) {
  if (preference === "system" && !listening) {
    media.addEventListener("change", systemChange);
    listening = true;
  } else if (preference !== "system" && listening) {
    media.removeEventListener("change", systemChange);
    listening = false;
  }
}

function syncButton(preference) {
  const button = $("#themeButton");
  if (!button) return;
  const label = preference === "system"
    ? `Theme: system (${resolve("system")})`
    : `Theme: ${preference}`;
  button.setAttribute("aria-label", label);
  button.title = label;
}

function openThemeMenu() {
  const preference = themePreference();
  const items = PREFERENCES.map(choice => ({
    label: choice === "system" ? "System" : choice[0].toUpperCase() + choice.slice(1),
    checked: preference === choice,
    action: () => setThemePreference(choice),
  }));
  openPopupMenu($("#popupMenu"), items, { anchor: $("#themeButton"), label: "Theme" });
}

export function initTheme() {
  setThemePreference(themePreference());
  $("#themeButton")?.addEventListener("click", openThemeMenu);
}

if (typeof window !== "undefined") {
  window.__verliumSetTheme = setThemePreference;
}
