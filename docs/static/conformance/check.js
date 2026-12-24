// Copyright (c) 2026 Jeremy Collins. SPDX-License-Identifier: MIT
//
// The page of a check: "Back to the list" goes to the list that the reader
// comes from, with its filters. With no script, it goes to the rule.
const from = document.referrer && new URL(document.referrer);
if (from && from.origin === location.origin && from.pathname.endsWith("/checks.html")) {
  document.querySelector(".back").addEventListener("click", (e) => {
    if (e.button || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    e.preventDefault();
    history.back();
  });
}
// On a phone, a wide picture starts at the thing that is wrong.
const tag = document.querySelector(".map.wide .tag");
if (tag) {
  const map = tag.closest(".map");
  map.scrollLeft = tag.offsetLeft - map.clientWidth / 2;
}
