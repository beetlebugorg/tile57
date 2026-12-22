// The symbol catalogue: every symbol, line style, area fill pattern, and
// colour token of the S-101 portrayal catalogue, drawn by the tile57 engine
// in a worker. The page draws nothing itself: each picture is a PNG from
// tile57_symbology_png, the code path of `tile57 sheet`.

import { makeRpc } from "../worker-rpc.mjs";

const q = new URLSearchParams(location.search);
const workerUrl = new URL("../engine-worker.mjs", import.meta.url);
const wasmUrl = new URL(q.get("wasm") || "../tile57-engine.wasm", import.meta.url).href;
const rpc = makeRpc(new Worker(workerUrl, { type: "module" }));

const $ = (id) => document.getElementById(id);
const listEl = $("list");
const detailEl = $("detail");
const statusEl = $("status");
const DPR = Math.min(Math.max(window.devicePixelRatio || 1, 1), 3);

const state = {
  tab: "symbols",
  palette: "day",
  query: "",
  ground: "default",
  selected: { symbols: null, linestyles: null, patterns: null, colors: null },
  params: {
    symbols: { scale: 4, rotation: 0, pixelRatio: DPR, pivot: true, bbox: false },
    linestyles: { length: 300, angle: 0, curve: 0, scale: 1.5, pixelRatio: DPR },
    patterns: { size: 300, scale: 1.5, phaseX: 0, phaseY: 0, pixelRatio: DPR },
  },
};
const KIND = { symbols: "symbol", linestyles: "linestyle", patterns: "pattern" };
let cat = null;

// ---- the ground --------------------------------------------------------------

// The context view draws an item over the area colour of the place where it
// is used. ground.json maps an item ID to one of the tokens below, with the
// source of the choice: "cases" (the area under a real chart case) or
// "rules" (the object classes that use the item in the S-101 rules).
const GROUND_TOKENS = {
  LANDA: "land", DEPIT: "intertidal", DEPVS: "very shallow water", DEPMS: "medium shallow water",
  DEPMD: "medium deep water", DEPDW: "deep water",
};
const GROUND_PICKS = [["land", "LANDA"], ["intertidal", "DEPIT"], ["shallow", "DEPMS"], ["deep", "DEPDW"]];
// With no entry for an item, the view shows it over deep water.
const GROUND_FALLBACK = "DEPDW";
let grounds = {};

async function loadGrounds() {
  try {
    const r = await fetch(new URL("../ground.json", import.meta.url));
    if (!r.ok) return;
    const j = await r.json();
    const items = j.items ?? j;
    for (const [id, v] of Object.entries(items)) {
      const token = typeof v === "string" ? v : v?.ground;
      if (token in GROUND_TOKENS) grounds[id] = { token, source: v?.source ?? "" };
    }
  } catch { /* no table: every item uses the fallback */ }
}

// ---- the real chart cases --------------------------------------------------

// cases/index.json lists up to 5 places on real NOAA charts for each item,
// each with a small archive that holds the tiles of the view. The docs
// build makes it with scripts/catalogue-cases.sh. cases-manifest.json gives
// the reason of each item with no case.
const VARIANT_MARINER = {
  base: {},
  plain: { boundaryStyle: "plain" },
  simplified: { simplifiedPoints: true },
  lights: { showFullSectorLines: true },
};
const REASONS = {
  variant: "No chart of the set draws this item. A sibling item with the same name and other digits has a case: this item is a variant of it for another setting or attribute.",
  absent: "No NOAA chart of the set has a feature that draws this item.",
  "display-drawn": "The chart display draws this item itself (for example a scale bar, a cursor, or an update mark), not a feature of a chart.",
};
const KIND_LETTER = { symbol: "s", linestyle: "l", pattern: "p" };
let cases = null; // "symbol:ID" -> {in, cases}
let uncovered = {}; // "symbol:ID" -> reason
const caseIndex = {}; // "symbol:ID" -> the shown case

async function loadCases() {
  try {
    const r = await fetch(new URL("../cases/index.json", import.meta.url));
    if (r.ok) {
      cases = {};
      for (const it of await r.json()) cases[`${it.kind}:${it.id}`] = it;
    }
  } catch { cases = null; }
  try {
    const r = await fetch(new URL("../cases-manifest.json", import.meta.url));
    if (r.ok) {
      const letters = { s: "symbol", l: "linestyle", p: "pattern" };
      for (const u of (await r.json()).uncovered ?? []) uncovered[`${letters[u.kind]}:${u.id}`] = u.reason;
    }
  } catch { /* no reasons */ }
}

// The open archives of the cases, by file name. A few stay open.
const archives = new Map();
async function archiveHandle(name) {
  if (archives.has(name)) {
    const h = archives.get(name);
    archives.delete(name);
    archives.set(name, h);
    return h;
  }
  const p = (async () => {
    const r = await fetch(new URL(`../cases/${name}`, import.meta.url));
    if (!r.ok) throw new Error(`${name}: ${r.status}`);
    const bytes = new Uint8Array(await r.arrayBuffer());
    return (await rpc("openChartBytes", { bytes }, [bytes.buffer])).handle;
  })();
  archives.set(name, p);
  p.catch(() => archives.delete(name));
  while (archives.size > 6) {
    const [old, hp] = archives.entries().next().value;
    archives.delete(old);
    hp.then((handle) => rpc("closeChart", { handle }), () => {});
  }
  return p;
}

const caseCache = new Map();
function casePng(c, palette) {
  // A case near the edge of its chart has the center of its view. The
  // engine draws a tile 256 px wide, and the archive has the tiles of a
  // view of 512 x 384 px at 512 px for each tile: one zoom more.
  const [lon, lat] = c.view ?? [c.lon, c.lat];
  const key = JSON.stringify([c.archive, lon, lat, c.zoom, c.variant, palette]);
  if (caseCache.has(key)) return caseCache.get(key);
  const p = (async () => {
    const chart = await archiveHandle(c.archive);
    const mariner = { scheme: palette, ...(VARIANT_MARINER[c.variant] ?? {}) };
    const bytes = await rpc("png", { chart, lon, lat, zoom: c.zoom + 1, w: 512, h: 384, mariner });
    return URL.createObjectURL(new Blob([bytes], { type: "image/png" }));
  })();
  caseCache.set(key, p);
  p.catch(() => caseCache.delete(key));
  return p;
}

function renderCase(tab, id) {
  const box = detailEl.querySelector(".case");
  if (!box) return;
  const key = `${KIND[tab]}:${id}`;
  if (cases === null) {
    box.innerHTML = `<p class="desc">No real chart case in this build.</p>`;
    return;
  }
  const entry = cases[key];
  if (!entry || !entry.cases?.length) {
    const reason = REASONS[uncovered[key]] ?? "No chart of the set draws this item.";
    box.innerHTML = `<p class="desc">${escapeHtml(reason)}</p>`;
    return;
  }
  const n = entry.cases.length;
  const i = Math.min(caseIndex[key] ?? 0, n - 1);
  const c = entry.cases[i];
  const inside = entry.in ? `<p class="desc">Shown inside ${escapeHtml(entry.in)}.</p>` : "";
  box.innerHTML = `${inside}
    <img class="case-view" alt="${escapeHtml(id)} on ${escapeHtml(c.chart)}" width="512" height="384">
    <div class="case-bar">
      <button type="button" data-step="-1" ${n < 2 ? "disabled" : ""} aria-label="Previous case">‹</button>
      <span>${i + 1} of ${n}</span>
      <button type="button" data-step="1" ${n < 2 ? "disabled" : ""} aria-label="Next case">›</button>
      <span class="src">${escapeHtml(c.source)}${c.variant !== "base" ? ` (${escapeHtml(c.variant)})` : ""}</span>
    </div>`;
  for (const b of box.querySelectorAll("button[data-step]")) {
    b.addEventListener("click", () => { caseIndex[key] = (i + Number(b.dataset.step) + n) % n; renderCase(tab, id); });
  }
  const img = box.querySelector("img");
  const palette = state.palette;
  casePng(c, palette).then((url) => {
    if (img.isConnected && state.palette === palette) img.src = url;
  }, (e) => {
    if (img.isConnected) box.insertAdjacentHTML("beforeend", `<p class="desc">The case did not load: ${escapeHtml(e.message)}</p>`);
  });
}

// The ground of the context view: the picker, or the default of the item.
function groundFor(id) {
  if (state.ground !== "default") return { token: state.ground, source: "picked" };
  return grounds[id] ?? { token: GROUND_FALLBACK, source: "" };
}

// ---- the engine queue ------------------------------------------------------

// One worker, one call at a time. The detail view goes first, so the large
// picture does not wait behind a page of thumbnails.
const cache = new Map();
const queue = [];
let busy = false;

function png(kind, id, params, { urgent = false } = {}) {
  const key = JSON.stringify([kind, id, params]);
  if (cache.has(key)) return cache.get(key);
  const p = new Promise((resolve, reject) => {
    const job = { kind, id, params, resolve, reject };
    if (urgent) queue.unshift(job); else queue.push(job);
    pump();
  }).then((bytes) => (bytes ? URL.createObjectURL(new Blob([bytes], { type: "image/png" })) : null));
  cache.set(key, p);
  p.catch(() => cache.delete(key));
  return p;
}

async function pump() {
  if (busy) return;
  busy = true;
  while (queue.length) {
    const j = queue.shift();
    try { j.resolve(await rpc("symbologyPng", { kind: j.kind, id: j.id, params: j.params })); }
    catch (e) { j.reject(e); }
  }
  busy = false;
}

// ---- thumbnails ------------------------------------------------------------

// The size of a symbol about its pivot, in mm: the drawing and the pivot.
function symbolSpanMm(s) {
  const [x0, y0, x1, y1] = s.bounds;
  return Math.max(Math.max(x1, 0) - Math.min(x0, 0), Math.max(y1, 0) - Math.min(y0, 0), 0.5);
}

function thumbParams(tab, item) {
  const base = { scheme: state.palette, pixelRatio: DPR };
  if (tab === "symbols") {
    const fit = 60 / (symbolSpanMm(item) * cat.px_per_mm);
    return { ...base, width: 72, height: 72, scale: Math.min(2, fit) };
  }
  if (tab === "patterns") return { ...base, width: 72, height: 72, scale: 1 };
  return { ...base, width: 240, height: 32, scale: 1 };
}

const seen = new IntersectionObserver((entries) => {
  for (const e of entries) {
    if (!e.isIntersecting) continue;
    seen.unobserve(e.target);
    const img = e.target;
    const { tab, id } = img.dataset;
    const item = cat[tab].find((x) => x.id === id);
    png(KIND[tab], id, thumbParams(tab, item)).then((url) => { if (url) img.src = url; }, () => {});
  }
}, { root: listEl, rootMargin: "200px" });

// ---- the list --------------------------------------------------------------

function matches(item) {
  if (!state.query) return true;
  const t = state.query.toLowerCase();
  return (item.id || item.token).toLowerCase().includes(t) || (item.desc || "").toLowerCase().includes(t);
}

function renderList() {
  seen.disconnect();
  listEl.replaceChildren();
  if (state.tab === "colors") return renderColors();
  const tab = state.tab;
  const items = cat[tab].filter(matches);
  listEl.className = tab === "linestyles" ? "rows" : "grid";
  if (!items.length) {
    listEl.innerHTML = `<p class="empty">No item matches “${escapeHtml(state.query)}”.</p>`;
    return;
  }
  const frag = document.createDocumentFragment();
  for (const item of items) {
    const el = document.createElement("div");
    el.className = tab === "linestyles" ? "item row" : "item";
    el.setAttribute("role", "option");
    el.setAttribute("aria-selected", String(state.selected[tab] === item.id));
    el.dataset.id = item.id;
    const img = document.createElement("img");
    img.alt = item.id;
    img.dataset.tab = tab;
    img.dataset.id = item.id;
    const text = document.createElement("div");
    text.innerHTML = `<div class="id">${escapeHtml(item.id)}</div><div class="desc">${escapeHtml(item.desc)}</div>`;
    el.append(img, text);
    el.addEventListener("click", () => select(item.id));
    frag.append(el);
    seen.observe(img);
  }
  listEl.append(frag);
  listEl.querySelector('.item[aria-selected="true"]')?.scrollIntoView({ block: "center" });
}

function renderColors() {
  listEl.className = "";
  const rows = cat.colors[state.palette].filter(matches);
  if (!rows.length) {
    listEl.innerHTML = `<p class="empty">No colour matches “${escapeHtml(state.query)}”.</p>`;
    detailEl.replaceChildren();
    return;
  }
  const tbody = rows.map((c) => `<tr>
      <td class="swatch"><span style="background:${c.hex}"></span></td>
      <td class="mono"><b>${escapeHtml(c.token)}</b></td>
      <td>${escapeHtml(c.desc)}</td>
      <td class="mono">${c.hex}</td>
      <td class="mono">${c.rgb.join(", ")}</td></tr>`).join("");
  listEl.innerHTML = `<table class="colors">
    <thead><tr><th>Swatch</th><th>Token</th><th>Description</th><th>Hex</th><th>RGB</th></tr></thead>
    <tbody>${tbody}</tbody></table>`;
  detailEl.innerHTML = `<h2>Colours: ${state.palette}</h2>
    <p class="desc">The ${rows.length} colour tokens of the ${state.palette} palette of the S-52 colour profile. Each symbol, line style, and pattern takes its colours from these tokens.</p>`;
}

// ---- the detail view -------------------------------------------------------

const CONTROLS = {
  symbols: [
    ["scale", "Scale", 0.25, 8, 0.25, "×"],
    ["rotation", "Rotation", 0, 359, 1, "°"],
    ["pixelRatio", "Pixel ratio", 1, 4, 1, "×"],
    ["pivot", "Show the pivot point"],
    ["bbox", "Show the extent of the drawing"],
  ],
  linestyles: [
    ["length", "Length", 80, 600, 10, "px"],
    ["angle", "Angle", 0, 359, 1, "°"],
    ["curve", "Curvature", -1, 1, 0.05, ""],
    ["scale", "Scale", 0.25, 6, 0.25, "×"],
    ["pixelRatio", "Pixel ratio", 1, 4, 1, "×"],
  ],
  patterns: [
    ["size", "Box size", 64, 600, 8, "px"],
    ["scale", "Scale", 0.25, 6, 0.25, "×"],
    ["phaseX", "Phase x", 0, 100, 1, "px"],
    ["phaseY", "Phase y", 0, 100, 1, "px"],
    ["pixelRatio", "Pixel ratio", 1, 4, 1, "×"],
  ],
};

function viewParams(tab) {
  const p = state.params[tab];
  const base = { scheme: state.palette, pixelRatio: p.pixelRatio, scale: p.scale };
  if (tab === "symbols") {
    // Big enough for the drawing at this scale, rotated in any direction.
    const side = Math.ceil(Math.min(1024, Math.max(320, 2.2 * symbolSpanMm(cat.symbols.find((s) => s.id === state.selected.symbols)) * cat.px_per_mm * p.scale)));
    return { ...base, width: side, height: side, rotation: p.rotation, pivot: p.pivot, bbox: p.bbox };
  }
  if (tab === "linestyles") return { ...base, width: p.length + 24, height: 200, angle: p.angle, curve: p.curve };
  return { ...base, width: p.size, height: p.size, phaseX: p.phaseX, phaseY: p.phaseY };
}

function renderDetail() {
  const tab = state.tab;
  if (tab === "colors") return;
  const id = state.selected[tab];
  const item = id && cat[tab].find((x) => x.id === id);
  if (!item) {
    detailEl.innerHTML = `<p class="empty">Choose an item in the list.</p>`;
    return;
  }
  const extra = tab === "symbols"
    ? `<p class="desc">Extent about the pivot: ${item.bounds.map((v) => v.toFixed(2)).join(", ")} mm</p>` : "";
  const g = grounds[item.id];
  const defLabel = g
    ? `Default: ${GROUND_TOKENS[g.token]} (${g.source === "cases" ? "from a real chart" : "from the rules"})`
    : `Default: ${GROUND_TOKENS[GROUND_FALLBACK]} (no entry)`;
  const opts = [["default", defLabel], ...GROUND_PICKS.map(([label, token]) => [token, `${label[0].toUpperCase()}${label.slice(1)} (${token})`])]
    .map(([v, l]) => `<option value="${v}" ${state.ground === v ? "selected" : ""}>${escapeHtml(l)}</option>`).join("");
  detailEl.innerHTML = `<h2>${escapeHtml(item.id)}</h2><p class="desc">${escapeHtml(item.desc)}</p>${extra}
    <img class="view" alt="${escapeHtml(item.id)}"><form></form>
    <h3>On its ground</h3>
    <label class="ground">Ground <select>${opts}</select></label>
    <img class="context" alt="${escapeHtml(item.id)} on its ground">
    <p class="desc ground-note"></p>
    <h3>On a real chart</h3>
    <div class="case"></div>`;
  renderCase(tab, item.id);
  detailEl.querySelector("label.ground select").addEventListener("change", (e) => { state.ground = e.target.value; drawView(); });
  const form = detailEl.querySelector("form");
  const p = state.params[tab];
  for (const [key, label, min, max, step, unit] of CONTROLS[tab]) {
    if (min === undefined) {
      const l = document.createElement("label");
      l.className = "check";
      l.innerHTML = `<input type="checkbox" ${p[key] ? "checked" : ""}> ${label}`;
      l.querySelector("input").addEventListener("change", (e) => { p[key] = e.target.checked; drawView(); });
      form.append(l);
      continue;
    }
    const l = document.createElement("label");
    l.textContent = label;
    const input = Object.assign(document.createElement("input"), { type: "range", min, max, step, value: p[key] });
    const out = document.createElement("output");
    out.textContent = fmt(p[key], unit);
    input.addEventListener("input", () => { p[key] = Number(input.value); out.textContent = fmt(p[key], unit); drawView(); });
    form.append(l, input, out);
  }
  drawView();
}

let viewSeq = 0;
let viewTimer = 0;
function drawView() {
  clearTimeout(viewTimer);
  viewTimer = setTimeout(async () => {
    const tab = state.tab;
    const id = state.selected[tab];
    const img = detailEl.querySelector("img.view");
    if (!id || !img) return;
    const seq = ++viewSeq;
    const params = viewParams(tab);
    try {
      const url = await png(KIND[tab], id, params, { urgent: true });
      if (seq !== viewSeq) return;
      img.src = url || "";
      img.style.maxWidth = `${params.width}px`;
      await drawContext(tab, id, params, seq);
    } catch (e) {
      statusEl.textContent = e.message;
    }
  }, 60);
}

// The item at the settings of the main view, in a small box over its ground.
async function drawContext(tab, id, params, seq) {
  const img = detailEl.querySelector("img.context");
  const note = detailEl.querySelector(".ground-note");
  if (!img) return;
  const g = groundFor(id);
  const side = 220;
  const cp = { ...params, ground: g.token };
  if (tab === "linestyles") Object.assign(cp, { width: side + 120, height: side * 0.6 });
  else Object.assign(cp, { width: side, height: side * (tab === "patterns" ? 1 : 0.8) });
  const url = await png(KIND[tab], id, cp, { urgent: true });
  if (seq !== viewSeq) return;
  img.src = url || "";
  img.style.maxWidth = `${cp.width}px`;
  note.textContent = `${g.token}: ${GROUND_TOKENS[g.token]}, in the ${state.palette} palette.`;
}

function select(id) {
  state.selected[state.tab] = id;
  for (const el of listEl.querySelectorAll(".item")) el.setAttribute("aria-selected", String(el.dataset.id === id));
  renderDetail();
}

// ---- wiring ----------------------------------------------------------------

function setTab(tab) {
  state.tab = tab;
  for (const b of document.querySelectorAll("#tabs button")) b.setAttribute("aria-selected", String(b.dataset.tab === tab));
  if (tab !== "colors" && !state.selected[tab]) state.selected[tab] = cat[tab][0]?.id ?? null;
  renderList();
  renderDetail();
}

function fmt(v, unit) {
  return `${Number.isInteger(v) ? v : v.toFixed(2)}${unit}`;
}

function escapeHtml(s) {
  return String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
}

function readHash() {
  // #symbols/BOYCAN11, #colors?palette=night
  const [path, query] = location.hash.slice(1).split("?");
  const [tab, id] = path.split("/");
  const hp = new URLSearchParams(query || "");
  if (["day", "dusk", "night"].includes(hp.get("palette"))) state.palette = hp.get("palette");
  if (tab in state.selected) {
    state.tab = tab;
    if (id) {
      // A bad escape in the hash keeps the raw text, so the app still starts.
      try { state.selected[tab] = decodeURIComponent(id); } catch { state.selected[tab] = id; }
    }
  }
}

async function main() {
  readHash();
  $("palette").value = state.palette;
  document.body.className = state.palette;
  const [{ version }] = await Promise.all([rpc("init", { wasmUrl }), loadGrounds(), loadCases()]);
  cat = await rpc("symbologyList");
  statusEl.textContent = `tile57 ${version}: ${cat.symbols.length} symbols, ${cat.linestyles.length} line styles, ${cat.patterns.length} patterns, ${cat.colors.day.length} colours`;
  for (const b of document.querySelectorAll("#tabs button")) b.addEventListener("click", () => setTab(b.dataset.tab));
  $("search").addEventListener("input", (e) => { state.query = e.target.value.trim(); renderList(); });
  $("palette").addEventListener("change", (e) => {
    state.palette = e.target.value;
    document.body.className = state.palette;
    renderList();
    renderDetail();
  });
  setTab(state.tab);
}

main().catch((e) => { statusEl.textContent = `The engine did not start: ${e.message}`; });
