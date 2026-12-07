// SPDX-License-Identifier: BSD-2-Clause
// The color theme of the site: Auto, Light, or Dark.
//
// A short script in the head of each page (tools/build-docs.py) reads the
// choice from localStorage and sets data-theme on <html> before the first
// paint. Auto removes the attribute, so the media query of the system
// scheme applies. This script adds the button in the header that cycles
// the three values and saves the choice. The ztcl and ztk sites use the
// same key, so one choice applies to both.
//
// A <picture> chooses its dark source with a media query on the system
// scheme. With a forced theme, this script sets the media of each such
// source to "all" or "not all", and puts the first value back for Auto.
// It also does this for each source that a script adds later. Other
// scripts (the live examples, the shell) listen for the event
// "themechange" on document.
const KEY = "beetlebug-theme";
const root = document.documentElement;
const NEXT = { auto: "light", light: "dark", dark: "auto" };
const NAME = { auto: "Auto", light: "Light", dark: "Dark" };
// The icon of each value: a half circle, an empty circle, a full circle.
const ICON = { auto: "\u25D0", light: "\u25CB", dark: "\u25CF" };
const current = () => root.dataset.theme || "auto";

function sources(list) {
  const theme = root.dataset.theme;
  for (const s of list) {
    if (s.dataset.media == null) s.dataset.media = s.media;
    const first = s.dataset.media;
    if (!theme) s.media = first;
    else s.media = /prefers-color-scheme:\s*dark/.test(first) === (theme === "dark") ? "all" : "not all";
  }
}
// A source keeps its first media in data-media.
const selector = 'source[media*="prefers-color-scheme"], source[data-media]';
const allSources = () => sources(document.querySelectorAll(selector));

let button = null;
function label() {
  if (!button) return;
  const t = current();
  button.innerHTML = `<span class="tt-icon" aria-hidden="true">${ICON[t]}</span><span class="tt-text">${NAME[t]}</span>`;
  button.setAttribute("aria-label", `Color theme: ${NAME[t]}. Change to ${NAME[NEXT[t]]}`);
  button.title = `Color theme: ${NAME[t]}`;
}

function set(theme) {
  if (theme === "auto") delete root.dataset.theme;
  else root.dataset.theme = theme;
  try {
    if (theme === "auto") localStorage.removeItem(KEY);
    else localStorage.setItem(KEY, theme);
  } catch { /* no storage: the choice applies to this page only */ }
  allSources();
  label();
  document.dispatchEvent(new CustomEvent("themechange", { detail: theme }));
}

function start() {
  allSources();
  new MutationObserver((records) => {
    for (const r of records) for (const n of r.addedNodes) {
      if (n.nodeType !== 1) continue;
      if (n.matches(selector)) sources([n]);
      else sources(n.querySelectorAll(selector));
    }
  }).observe(document.body, { childList: true, subtree: true });
  const bar = document.querySelector("header.top .wrap");
  if (!bar) return;
  button = document.createElement("button");
  button.type = "button";
  button.className = "theme-toggle";
  button.addEventListener("click", () => set(NEXT[current()]));
  bar.appendChild(button);
  label();
}

if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start, { once: true });
else start();

// The project switcher in the header closes on an outside click and on Escape.
const openMenu = () => document.querySelector("details.bb-switch[open]");
document.addEventListener("click", (e) => {
  const d = openMenu();
  if (d && !d.contains(e.target)) d.removeAttribute("open");
});
document.addEventListener("keydown", (e) => {
  const d = openMenu();
  if (e.key !== "Escape" || !d) return;
  d.removeAttribute("open");
  d.querySelector("summary").focus();
});
