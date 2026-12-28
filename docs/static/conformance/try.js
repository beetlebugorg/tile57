// Copyright (c) 2026 Jeremy Collins. SPDX-License-Identifier: MIT
// The small chart of the page "How we test". The rule: a danger above the
// safety contour gets the symbol when the deepest water below it is at least
// as deep as the contour.
const $ = (id) => document.getElementById(id);
const DANGER = 2, WEST = 5, EAST = 20;
const show = () => {
  const need = Number($("contour").value);
  const sign = DANGER <= need && Math.max(WEST, EAST) >= need;
  $("metres").value = need;
  $("west").setAttribute("class", WEST >= need ? "safe" : "shallow");
  $("east").setAttribute("class", EAST >= need ? "safe" : "shallow");
  $("sign").style.display = sign ? "" : "none";
  const side = WEST >= need ? "All of this water is deep enough" : `The water on the right is ${EAST} m deep`;
  $("answer").innerHTML = sign
    ? `<b>The symbol must be there.</b> ${side}, so your ship can come close.`
    : `<b>No symbol for your ship.</b> None of this water is deep enough, so all of it is marked as unsafe already.`;
};
$("contour").addEventListener("input", show);
show();
