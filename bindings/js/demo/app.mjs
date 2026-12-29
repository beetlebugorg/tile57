// The demo app: boot the engine worker, wire the chrome, and run the render
// loop. Everything stateful lives in the focused modules - camera.mjs (the
// view), chart-store.mjs (charts on disk / resident in the engine),
// import.mjs (drops -> bakes), mariner.mjs (S-52 settings), pick-*.mjs (the
// cursor pick) - this file is the wiring between them and the DOM.

import { GpuRenderer } from "../gpu-renderer.mjs";
import { makeRpc } from "../worker-rpc.mjs";
import { withEngine } from "../bake-pool.mjs";
import { STYLE, CHROME, SMALL_SCREEN, NOAA_ENC_URL } from "./view.mjs";
import { PICK_STYLE, PICK_CHROME, PickReport } from "./pick-report.mjs";
import {
  cam, viewW, viewH, screenToWorld, worldToScreen, worldToLonLat, lonLatToWorld,
  scaleDenom, turnNorth, zoomAt, fitTo, restoreView, saveView,
} from "./camera.mjs";
import { wireGestures } from "./gestures.mjs";
import { keepGpu } from "./keep-gpu.mjs";
import { ChartStore } from "./chart-store.mjs";
import { ChartImporter } from "./import.mjs";
import { countLine, isWithdrawn, lackingCharts, lacksParts, shortList } from "./report.mjs";
import { loadStored, saveStored, SCHEMES } from "./mariner.mjs";
import { renderSettings } from "./settings-panel.mjs";
import { askAgreement, AGREEMENT_STYLE, AGREEMENT_CHROME } from "./agreement.mjs";
import { findSample, fetchSample } from "./sample.mjs";

const q = new URLSearchParams(location.search);

// ---- chrome ---------------------------------------------------------------
const root = document.getElementById("root");
root.innerHTML = `<style>${STYLE}${PICK_STYLE}${AGREEMENT_STYLE}</style>${CHROME}${PICK_CHROME}${AGREEMENT_CHROME}`;
const $ = (id) => root.querySelector(`#${id}`);
const canvas = $("map"), img = $("mapimg");
const small = matchMedia(SMALL_SCREEN);

function toast(msg, error = false) {
  const el = document.createElement("div");
  el.className = `toast${error ? " error" : ""}`;
  el.textContent = msg;
  $("toasts").append(el);
  setTimeout(() => { el.classList.add("out"); setTimeout(() => el.remove(), 350); }, 5000);
}
const sub = (msg, bad = false) => {
  $("db-sub").textContent = msg;
  $("db-sub").classList.toggle("bad", bad);
};
const splash = (label) => { $("splash-label").textContent = label; };
const splashDone = () => { // also after the splash is gone
  const el = $("splash");
  if (!el) return;
  el.classList.add("hide");
  setTimeout(() => el.remove(), 500);
};
setTimeout(splashDone, 30000); // never trap the user behind the splash

// ---- the engine, in its worker --------------------------------------------
const workerUrl = new URL("./engine-worker.mjs", location.href);
const wasmUrl = new URL(q.get("wasm") || "./tile57-engine.wasm", location.href).href;
const worker = new Worker(workerUrl, { type: "module" });
const rpc = makeRpc(worker);
worker.onerror = (e) => { console.error(e); toast(`engine worker failed: ${e.message ?? "see console"}`, true); };

const dpr = Math.min(devicePixelRatio || 1, 2);
const SCENE_MARGIN = Math.min(3, Math.max(1, parseFloat(q.get("margin")) || 1.6));
const store = new ChartStore(rpc, {
  margin: SCENE_MARGIN,
  maxOpen: Math.min(256, Math.max(4, parseInt(q.get("open")) || 128)),
});
const importer = new ChartImporter(rpc, store, {
  workerUrl, wasmUrl,
  // A phone closes a page that takes too much memory, so it bakes one chart at a time.
  workers: Math.min(8, Math.max(1, parseInt(q.get("workers")) || (small.matches ? 1 : Math.min(4, (navigator.hardwareConcurrency || 2) - 1)))),
});
// The pictures of the symbols and letters come from an engine that ends after
// them, or from the page's own when no second one starts.
// One at a time, so the last choice of colors is also the last to arrive.
let lastPictures = Promise.resolve();
const pictures = (work) => lastPictures = lastPictures.catch(() => {})
  .then(() => withEngine(workerUrl, wasmUrl, work))
  .catch((e) => {
    console.warn("pictures of the symbols:", e);
    return work(rpc);
  });

const initPromise = rpc("init", { wasmUrl }); // engine downloads while we set up
await store.openLibrary();

let version = "";
try {
  ({ version } = await initPromise);
} catch (e) {
  console.error(e);
  splash(`The engine failed to start: ${e.message}`);
  throw e;
}

// ---- mariner settings + renderer ------------------------------------------
let mariner = loadStored(await rpc("marinerDefaults"));
const schemeIdx = () => Math.max(0, SCHEMES.indexOf(mariner.scheme));
const applySchemeChrome = () => {
  if (mariner.scheme === "day") delete root.dataset.scheme;
  else root.dataset.scheme = mariner.scheme;
};
applySchemeChrome();

let gpu = null, gpuWhy = "";
const createGpu = async () =>
  GpuRenderer.create(canvas, dpr, await pictures((ask) => ask("gpuAssets", { pixelRatio: dpr, scheme: schemeIdx() })));
if (q.get("png")) gpuWhy = "?png=1";
else if (!isSecureContext) gpuWhy = "insecure context - WebGPU needs https or localhost";
else if (!GpuRenderer.supported()) gpuWhy = "navigator.gpu is not exposed";
else {
  try {
    splash("Baking symbol and glyph atlases…");
    gpu = await createGpu();
  } catch (e) {
    console.error(e);
    gpuWhy = e.message;
  }
}
const surface = gpu ? canvas : img;
if (!gpu) {
  canvas.style.display = "none";
  img.style.display = "block";
  if (gpuWhy !== "?png=1") toast(`PNG fallback: ${gpuWhy}`, false);
}
const showEngine = () => {
  for (const el of root.querySelectorAll(".engine")) el.textContent = `tile57 ${version} · ${gpu ? "WebGPU" : "PNG"}`;
};
showEngine();

function sizeCanvas() {
  canvas.width = Math.max(1, Math.round(viewW() * dpr));
  canvas.height = Math.max(1, Math.round(viewH() * dpr));
}
sizeCanvas();

// ---- the render loop ------------------------------------------------------
let sceneCam = null, lastSet = { compose: 0, chart: 0 };
let rebuildTimer = 0, rebuilding = false, rebuildAgain = false, lastLive = 0;

if (gpu) keepGpu(gpu, {
  create: createGpu,
  onNew: (r) => { gpu = r; scheduleRebuild(0); },
  onGone: (why) => {
    gpu = null;
    // The picture goes over the canvas, which still gets the gestures.
    img.style.display = "block";
    img.style.pointerEvents = "none";
    showEngine();
    toast(`PNG fallback: ${why}`, false);
    scheduleRebuild(0);
  },
});

function renderDims() {
  const w = Math.round(viewW() * dpr), h = Math.round(viewH() * dpr);
  const c = Math.abs(Math.cos(cam.rot)), sn = Math.abs(Math.sin(cam.rot));
  return [
    Math.min(4096, Math.round((w * c + h * sn) * SCENE_MARGIN)),
    Math.min(4096, Math.round((w * sn + h * c) * SCENE_MARGIN)),
  ];
}
function pngPlace() {
  if (!sceneCam) return;
  const [px, py] = worldToScreen(...lonLatToWorld(sceneCam.lon, sceneCam.lat));
  const k = 2 ** (cam.zoom - sceneCam.zoom);
  img.style.transform = `translate(${px - viewW() / 2}px, ${py - viewH() / 2}px) rotate(${cam.rot}rad) scale(${k})`;
}
let rafPending = false;
function redraw() {
  hud();
  if (!gpu || !store.catalog.length || rafPending) return;
  rafPending = true;
  requestAnimationFrame(() => { rafPending = false; gpu?.draw(cam); });
}
function afterCamera() {
  hud();
  if (gpu) { redraw(); liveRebuild(); }
  else pngPlace();
}
function liveRebuild() {
  if (!gpu || rebuilding) return;
  const now = performance.now();
  if (now - lastLive < 250) return;
  lastLive = now;
  rebuild();
}
function scheduleRebuild(ms = 250) {
  clearTimeout(rebuildTimer);
  rebuildTimer = setTimeout(rebuild, ms);
}
async function rebuild() {
  if (!store.catalog.length) return;
  if (rebuilding) { rebuildAgain = true; return; }
  rebuilding = true;
  const t0 = performance.now();
  const [w, h] = renderDims();
  let set = null;
  try {
    set = await store.ensureView();
    lastSet = set;
    if (!set.compose && !set.chart) {
      if (gpu) { gpu.disposeScene(); gpu.draw(cam); } else img.removeAttribute("src");
      sceneCam = { ...cam };
    } else {
      const view = { compose: set.compose, chart: set.chart, lon: cam.lon, lat: cam.lat, zoom: cam.zoom, w, h, mariner };
      if (gpu) {
        const scene = await rpc("gpuScene", { ...view, pixelRatio: dpr, atlasHave: gpu.atlasHave, halo: gpu.halo });
        gpu?.setScene(scene); // null when the GPU went while the engine worked
        gpu?.draw(cam);
      } else {
        const png = await rpc("png", { ...view, pixelRatio: dpr });
        if (img.dataset.url) URL.revokeObjectURL(img.dataset.url);
        img.dataset.url = URL.createObjectURL(new Blob([png], { type: "image/png" }));
        img.src = img.dataset.url;
        img.style.width = `${w / dpr}px`;
        img.style.height = `${h / dpr}px`;
        img.style.left = `${(viewW() - w / dpr) / 2}px`;
        img.style.top = `${(viewH() - h / dpr) / 2}px`;
      }
      sceneCam = { ...cam };
      if (!gpu) pngPlace();
      saveView();
    }
    if ($("db-sub").classList.contains("bad")) sub(""); // an earlier fault is past
    showLacks(store.viewLacks());
  } catch (e) {
    console.error(e);
    if (/memory/i.test(e.message) && set?.compose && store.takeLess()) rebuildAgain = true; // with fewer charts
    else sub(`render failed: ${e.message}`, true);
    lastSet = { compose: store.compose, chart: 0 }; // a tap asks no closed set
  }
  rebuilding = false;
  splashDone();
  if (rebuildAgain) { rebuildAgain = false; scheduleRebuild(0); }
  hud();
}

// ---- the data card --------------------------------------------------------
function showLacks(lacks) {
  $("db-lacks").replaceChildren(...lacksParts(lacks).flatMap((part) => {
    if (typeof part === "string") return [part, " "];
    const a = document.createElement("a");
    Object.assign(a, { href: NOAA_ENC_URL, target: "_blank", rel: "noopener", textContent: part.noaa });
    return [a, " "];
  }));
}
let cursorLL = null;
// 38.974 as 38°58.4′N, which is short enough for a phone
const degMin = (v, plus, minus) => {
  const m = Math.round(Math.abs(v) * 600);
  return `${Math.floor(m / 600)}°${((m % 600) / 10).toFixed(1).padStart(4, "0")}′${v < 0 ? minus : plus}`;
};
function hud() {
  const on = store.catalog.length > 0;
  $("databox").hidden = !on;
  $("welcome").hidden = on;
  if (!on) return;
  $("hud-scale").textContent = `1:${Math.round(scaleDenom(cam.zoom, cam.lat)).toLocaleString()}`;
  $("hud-z").textContent = `z${cam.zoom.toFixed(1)}`;
  // A small screen has no cursor: a finger leaves none, so it is the middle of the view.
  const [lon, lat] = (!small.matches && cursorLL) || [cam.lon, cam.lat];
  $("hud-coord").textContent = small.matches ? `${degMin(lat, "N", "S")} ${degMin(lon, "E", "W")}` : `${lat.toFixed(4)}, ${lon.toFixed(4)}`;
  const hdg = Math.round((((-cam.rot * 180) / Math.PI) % 360 + 360) % 360);
  $("hud-hdg").textContent = hdg ? ` ↑${String(hdg).padStart(3, "0")}°` : "";
  $("needle").style.transform = `rotate(${cam.rot}rad)`;
}
function progress(done, total, label) {
  const box = $("db-prog");
  if (total === -1) { box.hidden = true; return; }
  box.hidden = false;
  $("databox").hidden = false;
  $("welcome").hidden = true;
  $("db-prog-title").textContent = "Importing charts";
  $("db-prog-action").textContent = label ?? "";
  $("db-prog-count").textContent = total ? `${done} of ${total}` : "";
  const fill = $("db-prog-fill");
  fill.classList.toggle("indet", !total);
  if (total) fill.style.width = `${Math.round((done / total) * 100)}%`;
}

// ---- importing ------------------------------------------------------------
let importing = 0;
async function importFiles(files, { view = null, keep = true } = {}) {
  importing++;
  try { return await importCharts(files, view, keep); } finally { importing--; hud(); }
}
async function importCharts(files, view, keep) {
  const { added, failed, warned, skipped } = await importer.loadFiles(files, {
    progress,
    onChart: () => hud(),
    keep,
  });
  progress(0, -1);
  if (failed.length) toast(shortList(failed), true);
  if (warned.length) toast(shortList(warned), true);
  if (skipped) sub(`${skipped} chart${skipped > 1 ? "s" : ""} already in the library`);
  if (!added.length) { hud(); return { added, skipped }; }
  if (view) Object.assign(cam, view, { rot: 0 });
  else fitTo(added);
  sub(countLine(store.catalog));
  await rebuild();
  return { added, skipped };
}
// A person who brings charts has answered the question about the sample.
const openOwn = (files) => { if ($("agreement").open) $("agreement").close(); return importFiles(files); };
window.tile57Drops.handler = openOwn;
// The charts of the page with what their files report, for a check of the page.
window.tile57Drops.charts = () => store.catalog;
if (window.tile57Drops.pending.length) importFiles(window.tile57Drops.pending.splice(0));
addEventListener("t57-dragover", () => root.classList.add("droptarget"));
addEventListener("t57-dragleave", () => root.classList.remove("droptarget"));

// Where the bundled sample begins: ?at=LATITUDE,LONGITUDE,ZOOM. With no such place, or a
// wrong one, all its charts are in the view.
const start = (() => {
  const [lat, lon, zoom] = (q.get("at") || "").split(",").map((t) => (t.trim() === "" ? NaN : Number(t)));
  return Math.abs(lat) < 85 && Math.abs(lon) <= 180 && zoom >= 0 && zoom <= 20 ? { lat, lon, zoom } : null;
})();

// The sample harbor: the page asks for NOAA's agreement, and then the charts are there.
let sample = null;
async function openSample() {
  if (!sample || !(await askAgreement(root, sample.agreement, sample.day))) return;
  try {
    // The page offers the sample of the day on each visit, so none is saved: a
    // saved chart would stay after its producer withdrew it.
    progress(0, 0, "Loading the sample charts");
    const { added, skipped } = await importFiles(await fetchSample(), { view: start, keep: false });
    // Only the charts of the sample are of that day. One that a person had before stays.
    if (sample.day) sub(`${added.length} chart${added.length === 1 ? "" : "s"}, as NOAA had them on ${sample.day}` + (skipped ? `, and ${skipped} of your own that you had before` : ""));
  } catch (e) {
    console.error(e);
    progress(0, -1);
    hud();
    toast(e.message, true);
  }
}
$("sample").addEventListener("click", openSample);

// A phone and a tablet can drop nothing on a page, so they pick a file.
const picker = $("picker");
for (const b of root.querySelectorAll(".open-chart")) b.addEventListener("click", () => picker.click());
picker.addEventListener("change", () => {
  const files = [...picker.files];
  picker.value = ""; // the same file can come again
  drawer.classList.remove("open");
  if (files.length) openOwn(files);
});

// ---- gestures + controls --------------------------------------------------
wireGestures(surface, root, {
  enabled: () => store.catalog.length > 0,
  onMove: (mx, my) => {
    cursorLL = worldToLonLat(...screenToWorld(mx, my));
    hud();
  },
  onChange: afterCamera,
  onSettle: (ms) => scheduleRebuild(gpu ? Math.max(ms, 200) : Math.max(ms, 300)),
  onTap: async (mx, my) => {
    if (!lastSet.compose && !lastSet.chart) return;
    const [lon, lat] = worldToLonLat(...screenToWorld(mx, my));
    try {
      const features = await rpc("pick", { compose: lastSet.compose, chart: lastSet.chart, lon, lat, zoom: cam.zoom });
      if (!pick.show(features)) sub("nothing charted here");
    } catch (e) {
      console.error(e);
      sub(`pick failed: ${e.message}`, true);
    }
  },
});
const pick = new PickReport(root, { getAux: (chart, name) => store.getAux(chart, name) });

$("zi").addEventListener("click", () => { zoomAt(viewW() / 2, viewH() / 2, 1); afterCamera(); scheduleRebuild(0); });
$("zo").addEventListener("click", () => { zoomAt(viewW() / 2, viewH() / 2, -1); afterCamera(); scheduleRebuild(0); });
$("north").addEventListener("click", () =>
  turnNorth(matchMedia("(prefers-reduced-motion: reduce)").matches ? 0 : 420, afterCamera, () => scheduleRebuild(0)));
$("fs").addEventListener("click", () =>
  document.fullscreenElement ? document.exitFullscreen() : document.documentElement.requestFullscreen());
addEventListener("resize", () => { sizeCanvas(); if (gpu) redraw(); scheduleRebuild(200); });

async function clearLibrary() {
  if (!confirm("Clear the chart library and reload the page?")) return;
  await store.clear();
  location.reload();
}
$("lib").addEventListener("click", clearLibrary);
$("remove").addEventListener("click", clearLibrary);

// ---- scheme + settings ----------------------------------------------------
async function applyMariner(patch) {
  const schemeChanged = patch.scheme && patch.scheme !== mariner.scheme;
  mariner = { ...mariner, ...patch };
  saveStored(mariner);
  if (schemeChanged) {
    applySchemeChrome();
    if (gpu) {
      try {
        // Await the swap: the rebuild below reads gpu.halo for the SDF text
        // pass and the clear colour, and an un-awaited swap left them one
        // scheme behind until the next camera move rebuilt again.
        const { scheme } = mariner, look = { pixelRatio: dpr, scheme: schemeIdx() };
        const [sprites, noData] = await pictures(async (ask) => [await ask("spriteAtlas", look), await ask("noDataCell", look)]);
        await gpu.setScheme(scheme, sprites, noData);
      } catch (e) {
        console.warn("scheme atlas:", e);
      }
    }
  }
  scheduleRebuild(0);
}
$("scheme").addEventListener("click", () =>
  applyMariner({ scheme: SCHEMES[(schemeIdx() + 1) % SCHEMES.length] }));

const drawer = $("drawer");
const renderPanel = () => {
  renderSettings($("settings-body"), mariner, (key, value) => {
    applyMariner({ [key]: value });
    renderPanel(); // groups are unit-aware; re-render keeps rows current
  });
  for (const b of $("light").children) {
    b.classList.toggle("sel", b.value === mariner.scheme);
    b.setAttribute("aria-pressed", b.value === mariner.scheme);
  }
  $("remove").hidden = !store.catalog.some((c) => !c.visit); // the sample is not saved
};
$("light").addEventListener("click", (e) => {
  if (!e.target.value) return;
  applyMariner({ scheme: e.target.value });
  renderPanel();
});
$("settings").addEventListener("click", () => {
  drawer.classList.toggle("open");
  if (drawer.classList.contains("open")) renderPanel();
});
$("drawer-close").addEventListener("click", () => drawer.classList.remove("open"));

// Esc closes the topmost surface: settings first, then the pick report.
addEventListener("keydown", (e) => {
  if (e.key !== "Escape") return;
  if (drawer.classList.contains("open")) drawer.classList.remove("open");
  else if (pick.open) pick.hide();
});

// ---- land on the library --------------------------------------------------
splash("Opening the chart library…");
await store.loadSaved((n, total) => splash(`Indexing the library - ${n} of ${total}…`));
hud();
if (store.catalog.length) {
  if (!restoreView()) fitTo(store.catalog);
  sub(countLine(store.catalog));
  await rebuild();
  // The line about the view names the withdrawn charts.
  const lacks = lackingCharts(store.catalog.filter((c) => !isWithdrawn(c.info)));
  if (lacks.length) toast(shortList(lacks), true);
} else {
  sample = await findSample();
  $("sample").hidden = !sample;
  splashDone();
  if (sample && !store.catalog.length && !importing) openSample();
}
