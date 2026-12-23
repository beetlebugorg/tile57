// The page side of the symbology view: it starts the app on an element, and
// joins the theme, the route, the preferences, and the data files of the app
// to the page.
//
//   const view = await mountSymbology(element, options);
//   view.app        the app of ztk.js (eval, picture, widgets, ...)
//   view.destroy()  ends the app and its listeners
//
// The options:
//   data    the URL of the folder of ground.json and cases-manifest.json
//           (default data/ here)
//   cases   the URL of the folder of index.json and the case archives
//           (default cases/ here); with no index.json, the view has no cases
//   ztk     more options of ztk.mount, such as wasm, fonts, and renderer
//   module  the response of ztk.wasm, or a promise of it, when the page
//           started that download itself (default: a fetch of ./ztk.wasm)
//   moduleBytes  the size of ztk.wasm with no compression, for progress
//   progress  called as progress(STEP, PART) during the start. STEP is
//           download, start, or app. PART is the received part of
//           ztk.wasm, 0 to 1, or null when the size is not known.
//
// An error of a download has the property download: true.
//
// In a frame of a page of the same origin, such as the docs site, the theme
// and the hash are those of the parent page.

import { mount } from "./ztk.js";

const THEME_KEY = "beetlebug-theme"; // the key of the theme button of the docs site
const PREFS_KEY = "tile57-symbology";
const DATA_FILES = ["ground.json", "cases-manifest.json", "US5MD1MC.000"]; // the other files are in the cases folder

/** The window whose theme and hash the view follows. */
function pageWindow() {
  try {
    if (window.parent !== window && window.parent.location.origin === location.origin
      && window.parent.document) return window.parent;
  } catch { /* another origin */ }
  return window;
}

const stored = (key) => { try { return localStorage.getItem(key); } catch { return null; } };

/** "light" or "dark": data-theme of the page, else the stored choice, else
 * the system. */
export function resolveTheme(page = pageWindow()) {
  const known = (v) => (v === "light" || v === "dark" ? v : null);
  return known(page.document.documentElement.dataset.theme) ?? known(stored(THEME_KEY))
    ?? (matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light");
}

/** A Tcl word: a backslash before each character that Tcl reads. */
const word = (s) => (s === "" ? "{}" : String(s).replace(/[\\[\]{}$";#\s]/g, (c) => (c === "\n" ? "\\n" : "\\" + c)));

/** Compiles ztk.wasm while it comes, and gives each received part to
 * `progress`. The body has the bytes after the browser unpacks them, so
 * Content-Length is the total only for a file with no Content-Encoding. */
async function compileModule(response, bytes, progress) {
  const broken = (e) => { throw Object.assign(new Error(`ztk.wasm: ${e.message}`), { download: true }); };
  const res = await Promise.resolve(response).catch(broken);
  if (!res.ok) broken(new Error(`HTTP ${res.status}`));
  const total = bytes || (res.headers.get("content-encoding") ? 0 : Number(res.headers.get("content-length")) || 0);
  let got = 0, stopped = null;
  const reader = res.body.getReader();
  const body = new ReadableStream({
    async pull(control) {
      try {
        const { done, value } = await reader.read();
        if (done) return control.close();
        got += value.length;
        // A total that is too small (another build of the module) stops
        // below the end.
        progress("download", total ? got <= total ? got / total : 0.99 : null);
        control.enqueue(value);
      } catch (e) {
        stopped = e;
        control.error(e);
      }
    },
  });
  try {
    const whole = new Response(body, { headers: { "content-type": "application/wasm" } });
    return await (WebAssembly.compileStreaming ? WebAssembly.compileStreaming(whole) : WebAssembly.compile(await whole.arrayBuffer()));
  } catch (e) {
    if (stopped) broken(stopped);
    throw e;
  }
}

export async function mountSymbology(el, options = {}) {
  const page = pageWindow();
  const life = new AbortController();
  const { signal } = life;
  const folder = (url, base) => new URL(url.endsWith("/") ? url : url + "/", base);
  const data = folder(options.data ?? "data/", options.data ? location.href : import.meta.url);
  const cases = folder(options.cases ?? "cases/", options.cases ? location.href : import.meta.url);
  let app = null;

  // ---- the messages of the app (tools/symbology/web.zig) ----
  // A step of the app can set the route many times: the last one counts.
  let route = null;
  const showRoute = () => {
    const text = route;
    route = null;
    const old = page.location.hash;
    if (text === null || signal.aborted || text === old || (text === "#symbols" && old === "")) return;
    // Another item is a new step of the history. A change of a setting is not.
    // A pan or a zoom of the Inspector is one too.
    const path = (t) => t.split("?")[0].replace(/^(#inspector\/[^@]*)@.*/, "$1");
    page.history[path(text) === path(old) || old === "" ? "replaceState" : "pushState"](null, "", text);
  };
  const messages = {
    prefs: (json) => { try { localStorage.setItem(PREFS_KEY, json); } catch { /* no storage: no save */ } },
    route: (text) => {
      if (route === null) setTimeout(showRoute, 0);
      route = text.startsWith("#") ? text : "#" + text;
    },
    theme: (name) => {
      const root = page.document.documentElement;
      try {
        if (name === "system") localStorage.removeItem(THEME_KEY);
        else localStorage.setItem(THEME_KEY, name);
      } catch { /* no storage: the choice lasts as long as the page */ }
      if (name === "system") delete root.dataset.theme;
      else root.dataset.theme = name;
    },
    open: (url) => { window.open(url, "_blank", "noopener"); },
    need: (rel) => { load(rel); },
    pick: () => {
      const input = document.createElement("input");
      input.type = "file";
      input.accept = ".000,.pmtiles";
      input.addEventListener("change", async () => {
        const file = input.files[0];
        if (!file) return;
        const name = `picked/${file.name}`;
        call("symbology_file", name, new Uint8Array(await file.arrayBuffer()));
        run(`symbology::web::picked ${word(name)}`);
        call("symbology_missing", name); // frees the copy
      });
      input.click();
    },
  };
  const log = options.ztk?.log ?? ((t) => { if (t.trim()) console.log(t.replace(/\n$/, "")); });
  const print = (text) => {
    if (!text.startsWith("\x01")) return log(text);
    const at = text.indexOf(" ");
    messages[text.slice(1, at)]?.(text.slice(at + 1));
  };

  // ---- the data files ----
  const call = (name, ...parts) => {
    const ex = app.exports;
    const enc = new TextEncoder();
    const blocks = parts.map((p) => (typeof p === "string" ? enc.encode(p) : p)).map((b) => {
      const at = ex.ztk_alloc(Math.max(b.length, 1));
      if (!at) throw new Error("out of memory");
      new Uint8Array(ex.memory.buffer, at, b.length).set(b);
      return [at, b.length];
    });
    try { return ex[name](...blocks.flat()); } finally { for (const [at, n] of blocks) ex.ztk_free(at, Math.max(n, 1)); }
  };
  // The files of the start come at the same time as the module.
  const source = (rel) => new URL(rel, DATA_FILES.includes(rel) ? data : cases);
  const early = new Map(["ground.json", "index.json"].map((rel) => {
    const file = fetch(source(rel), { signal });
    file.catch(() => {});
    return [rel, file];
  }));
  const loading = new Map();
  /** Fetches a data file and gives it to the app. False: there is no such file. */
  const load = (rel) => {
    if (!loading.has(rel)) loading.set(rel, (async () => {
      let bytes = null;
      try {
        const r = await (early.get(rel) ?? fetch(source(rel), { signal }));
        early.delete(rel);
        if (r.ok) bytes = new Uint8Array(await r.arrayBuffer());
      } catch (e) { if (!signal.aborted) log(`${rel}: ${e.message}`); }
      loading.delete(rel);
      if (signal.aborted) return false;
      if (bytes) call("symbology_file", rel, bytes);
      else call("symbology_missing", rel);
      // Before the start, no command of the app is there and no read waits.
      if (app.started) run(`symbology::web::arrived ${word(rel)}`);
      return bytes !== null;
    })());
    return loading.get(rel);
  };
  const run = (script) => {
    const r = app.eval(script);
    if (!r.ok) log(`symbology: ${r.result}`);
    return r.result;
  };

  const progress = options.progress ?? (() => {});
  const ztk = { ...options.ztk };
  if (!ztk.module && !ztk.wasm) {
    ztk.module = await compileModule(options.module ?? fetch(new URL("./ztk.wasm", import.meta.url), { signal }), options.moduleBytes, progress);
  }
  progress("start", 1);
  app = await mount(el, { size: "fill", ...ztk, theme: resolveTheme(page), log: print });
  const destroy = () => { life.abort(); app.destroy(); };
  try {
    const density = () => app.exports.symbology_density(window.devicePixelRatio || 1);
    density();
    window.addEventListener("resize", density, { signal });
    const prefs = stored(PREFS_KEY);
    if (prefs) call("symbology_prefs", prefs);
    await Promise.all([load("ground.json"), load("index.json")]);
    progress("app", 1);
    // The start of the app runs in one piece. The step shows first.
    await new Promise((r) => { requestAnimationFrame(() => setTimeout(r, 0)); setTimeout(r, 100); });
    const start = await app.evalAsync(`app::route ${word(page.location.hash)}\napp::source main.tcl\napp::source web.tcl\nset symbology::web::address ${word(page.location.href.split("#")[0])}`);
    if (!start.ok) throw new Error(start.result);
    app.started = true;
  } catch (e) {
    destroy();
    throw e;
  }

  // ---- the theme ----
  const theme = () => {
    const scheme = resolveTheme(page);
    document.documentElement.style.colorScheme = scheme;
    app.setTheme(scheme);
    run("symbology::web::scheme");
  };
  const watch = new MutationObserver(theme);
  watch.observe(page.document.documentElement, { attributes: true, attributeFilter: ["data-theme"] });
  signal.addEventListener("abort", () => watch.disconnect());
  matchMedia("(prefers-color-scheme: dark)").addEventListener("change", theme, { signal });
  window.addEventListener("storage", (e) => { if (e.key === THEME_KEY || e.key === null) theme(); }, { signal });
  theme();

  // ---- a pinch of two fingers ----
  // ztk takes the first finger of a touch screen as the pointer, and sends
  // no event for a second one. The two fingers give the pinch events that a
  // trackpad gives (<<PinchBegan>>, <<PinchMoved>>, <<PinchEnded>>).
  const fingers = new Map();
  let apart = 0, pinch = 1;
  const gap = () => { const [a, b] = [...fingers.values()]; return Math.max(1, Math.hypot(a[0] - b[0], a[1] - b[1])); };
  const touch = (type, act) => el.addEventListener(type, (e) => { if (e.pointerType === "touch") act(e); }, { capture: true, signal });
  touch("pointerdown", (e) => {
    fingers.set(e.pointerId, [e.clientX, e.clientY]);
    if (fingers.size !== 2) return;
    apart = gap();
    pinch = 1;
    app.exports.ztk_pinch?.(0, 1);
  });
  touch("pointermove", (e) => {
    if (!fingers.has(e.pointerId)) return;
    fingers.set(e.pointerId, [e.clientX, e.clientY]);
    if (!apart || fingers.size < 2) return;
    pinch = gap() / apart;
    app.exports.ztk_pinch?.(1, pinch);
  });
  for (const type of ["pointerup", "pointercancel"]) touch(type, (e) => {
    fingers.delete(e.pointerId);
    if (!apart || fingers.size > 1) return;
    apart = 0;
    app.exports.ztk_pinch?.(2, pinch);
  });

  // ---- the hash ----
  const go = () => { app.evalAsync(`symbology::web::go ${word(page.location.hash)}`); };
  page.addEventListener("popstate", go, { signal });

  return { app, destroy };
}
