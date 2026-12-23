// Copyright (c) 2026 Jeremy Collins. SPDX-License-Identifier: MIT
// The button of the color theme: the key and the values of the site kit.
const root = document.documentElement, NEXT = { auto: "light", light: "dark", dark: "auto" }, NAME = { auto: "Auto", light: "Light", dark: "Dark" };
const button = document.querySelector(".theme");
const label = () => { button.textContent = `Theme: ${NAME[root.dataset.theme || "auto"]}`; };
button.addEventListener("click", () => {
  const t = NEXT[root.dataset.theme || "auto"];
  if (t === "auto") delete root.dataset.theme; else root.dataset.theme = t;
  try { t === "auto" ? localStorage.removeItem("beetlebug-theme") : localStorage.setItem("beetlebug-theme", t); } catch { /* no storage */ }
  label();
});
label();
button.hidden = false;
