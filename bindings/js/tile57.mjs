// A thin JS wrapper over the tile57-engine.wasm exports. It mirrors the C API
// one-to-one (see include/tile57.h for semantics) and only handles the
// boundary work: linear-memory allocation, C strings, out-parameters, and the
// tile57_error decode. Browser and node both run it; pair it with any WASI
// preview1 host (node:wasi, or wasi-shim.mjs in a browser).
//
// usage:
//   const engine = new Tile57(instance.exports);  // after _initialize ran
//   engine.warmup();
//   const archive = engine.bakeChartBytes("/enc/US5BDRAB/US5BDRAB.000");
//   const chart = engine.chartOpenBytes(archive);
//   const png = engine.chartPng(chart, lon, lat, zoom, 800, 600);

export class Tile57 {
  constructor(exports) {
    this.e = exports;
    // One scratch block: three 4-byte out-slots, the error
    // struct (status i32 + 256-byte message).
    this.scratch = this.walloc(16 + 260);
    this.outPtr = this.scratch;
    this.outLen = this.scratch + 4;
    this.outFlag = this.scratch + 8;
    this.errPtr = this.scratch + 16;
    // The open handles. A handle is an address of the engine, and the engine
    // cannot tell a closed one, so each call looks here first.
    this.charts = new Set();
    // Each open compositor with its charts, which it only borrows.
    this.composes = new Map();
    this.frames = new Map();
  }

  /** The chart handle, or an error when the chart is not open. */
  openChart(name, chart) {
    if (!this.charts.has(chart)) throw new Error(`${name}: the chart is closed or was never open: open it with chartOpenBytes or chartOpenSource`);
    return chart;
  }
  /** The compositor handle, or an error when it is not open. */
  openCompose(name, compose) {
    if (!this.composes.has(compose)) throw new Error(`${name}: the compositor is closed or was never open: open it with composeOpen`);
    return compose;
  }

  // memory.buffer detaches on growth - always re-view.
  bytes() { return new Uint8Array(this.e.memory.buffer); }
  view() { return new DataView(this.e.memory.buffer); }

  cstr(ptr) {
    const m = this.bytes();
    let end = ptr;
    while (m[end] !== 0) end++;
    return new TextDecoder().decode(m.subarray(ptr, end));
  }
  /** Allocate `len` bytes of linear memory. The mask matters: wasm i32
   * return values arrive SIGNED, so past 2 GiB of memory every pointer
   * looks negative without it. */
  walloc(len) {
    const p = this.e.tile57_wasm_alloc(len) >>> 0;
    if (!p) throw new Error("out of wasm memory");
    return p;
  }
  /** Copy `bytes` into linear memory. Release with `wasmFree`. */
  alloc(bytes) {
    const p = this.walloc(bytes.length);
    this.bytes().set(bytes, p);
    return p;
  }
  allocCString(s) {
    const b = new TextEncoder().encode(s + "\0");
    return this.alloc(b);
  }
  wasmFree(ptr) { this.e.tile57_wasm_free(ptr); }

  check(name, status) {
    if (status !== 0) throw new Error(`${name}: status ${status}: ${this.cstr(this.errPtr + 4)}`);
  }
  /** Copy an engine output buffer out of linear memory and tile57_free it. */
  takeOut() {
    const d = this.view();
    const ptr = d.getUint32(this.outPtr, true);
    const len = d.getUint32(this.outLen, true);
    if (!ptr) return null;
    const copy = this.bytes().slice(ptr, ptr + len);
    this.e.tile57_free(ptr);
    return copy;
  }

  version() { return this.cstr(this.e.tile57_version() >>> 0); }
  warmup() { this.e.tile57_warmup(); }

  // ---- mariner settings (tile57_mariner, 144 B on wasm32) -----------------
  // Offsets mirror include/tile57.h field by field; marinerDefaults() decodes
  // the struct the ENGINE fills, so a layout skew shows up immediately as
  // absurd defaults (the node test asserts the canonical values).
  //
  // The JS shape folds the three display_* booleans into one cumulative
  // `detailLevel` (base | standard | other) and the soundings tri-state into
  // auto | on | off. Viewing groups, size scales, and the host debug valves
  // stay at the engine defaults.


  static SCHEMES = ["day", "dusk", "night"];
  /** True for "", "today", and a day of the calendar as YYYYMMDD. */
  static isViewingDate(text) {
    if (text === "" || text === "today") return true;
    const part = typeof text === "string" && /^(\d{4})(\d\d)(\d\d)$/.exec(text);
    if (!part) return false;
    const day = new Date(0);
    day.setUTCFullYear(part[1], part[2] - 1, part[3]);
    return day.getUTCMonth() === part[2] - 1 && day.getUTCDate() === Number(part[3]);
  }

  /** The settings that a chart takes, and the values of each one. */
  static MARINER = {
    scheme: Tile57.SCHEMES,
    shallowContour: "number", safetyContour: "number", deepContour: "number", safetyDepth: "number",
    fourShadeWater: "boolean", depthUnit: ["m", "ft"], detailLevel: ["base", "standard", "other"],
    dataQuality: "boolean", showInformCallouts: "boolean", showMetaBounds: "boolean",
    showIsolatedDangersShallow: "boolean", boundaryStyle: ["symbolized", "plain"],
    simplifiedPoints: "boolean", showFullSectorLines: "boolean", textNames: "boolean",
    showLightDescriptions: "boolean", textOther: "boolean", dateDependent: "boolean",
    highlightDateDependent: "boolean", dateView: Tile57.isViewingDate, officialText: "boolean",
    showOverscale: "boolean", soundings: ["auto", "on", "off"], shallowPattern: "boolean",
  };

  /** Throws when `settings` has a name or a value that MARINER does not have. In
   * silence it would be the default: with a safety contour that is no number, the
   * chart would show shallow water as safe. */
  static checkMariner(settings) {
    for (const [name, value] of Object.entries(settings)) {
      if (value === undefined) continue;
      const rule = Object.hasOwn(Tile57.MARINER, name) ? Tile57.MARINER[name] : null;
      if (!rule) throw new Error(`no setting "${name}": the settings are ${Object.keys(Tile57.MARINER).join(", ")}`);
      const good = Array.isArray(rule) ? rule.includes(value) : typeof rule === "function" ? rule(value) : rule === "number" ? Number.isFinite(value) : typeof value === rule;
      const said = typeof value === "string" ? `"${value}"` : String(value);
      if (!good) throw new Error(`bad ${name} ${said}: must be ${Array.isArray(rule) ? rule.join(", ") : typeof rule === "function" ? "a day of the calendar as YYYYMMDD, today, or empty" : `a ${rule}`}`);
    }
  }

  decodeMariner(p) {
    const d = this.view(), m = this.bytes();
    let dateView = "";
    for (let i = 0; i < 8; i++) {
      const b = m[p + 67 + i];
      if (!b) break;
      dateView += String.fromCharCode(b);
    }
    return {
      scheme: Tile57.SCHEMES[d.getUint32(p, true)] ?? "day",
      shallowContour: d.getFloat64(p + 8, true),
      safetyContour: d.getFloat64(p + 16, true),
      deepContour: d.getFloat64(p + 24, true),
      safetyDepth: d.getFloat64(p + 32, true),
      fourShadeWater: !!m[p + 40],
      depthUnit: d.getUint32(p + 44, true) === 1 ? "ft" : "m",
      detailLevel: m[p + 50] ? "other" : m[p + 49] ? "standard" : "base",
      dataQuality: !!m[p + 51],
      showInformCallouts: !!m[p + 52],
      showMetaBounds: !!m[p + 53],
      showIsolatedDangersShallow: !!m[p + 54],
      boundaryStyle: d.getUint32(p + 56, true) === 1 ? "plain" : "symbolized",
      simplifiedPoints: !!m[p + 60],
      showFullSectorLines: !!m[p + 61],
      textNames: !!m[p + 62],
      showLightDescriptions: !!m[p + 63],
      textOther: !!m[p + 64],
      dateDependent: !!m[p + 65],
      highlightDateDependent: !!m[p + 66],
      dateView,
      officialText: !!m[p + 141],
      showOverscale: !!m[p + 97],
      soundings: ["auto", "on", "off"][m[p + 120]] ?? "auto",
      shallowPattern: !!m[p + 142],
    };
  }

  /** The engine's canonical default mariner settings, as a JS object. */
  marinerDefaults() {
    const p = this.walloc(144);
    this.bytes().fill(0, p, p + 144);
    this.e.tile57_mariner_defaults(p);
    const out = this.decodeMariner(p);
    this.wasmFree(p);
    return out;
  }

  /** The settings of one picture, with the density of the screen as device_scale
   * (tile57_mariner.device_scale, at byte 128): a field of the display, and no
   * setting of the mariner. A picture of width x height device pixels that the page
   * shows at 1/pixelRatio then has words and symbols of their true size. Gives 0,
   * the defaults of the engine, for neither settings nor a density. */
  encodeView(s, pixelRatio = 1) {
    if (typeof pixelRatio !== "number" || !(pixelRatio > 0 && pixelRatio <= 16)) throw new Error(`bad pixelRatio ${pixelRatio}: above 0, at most 16`);
    if (!s && pixelRatio === 1) return 0;
    const p = this.encodeMariner(s ?? {});
    this.view().setFloat64(p + 128, pixelRatio, true);
    return p;
  }

  /** Encode settings over the engine defaults into a tile57_mariner in
   * linear memory. Release with wasmFree. Null/undefined settings -> 0
   * (the calls treat NULL as canonical defaults). */
  encodeMariner(s) {
    if (!s) return 0;
    Tile57.checkMariner(s);
    const p = this.walloc(144);
    this.bytes().fill(0, p, p + 144);
    this.e.tile57_mariner_defaults(p);
    const d = this.view(), m = this.bytes();
    const has = (k) => s[k] !== undefined;
    if (has("scheme")) d.setUint32(p, Tile57.SCHEMES.indexOf(s.scheme), true);
    if (has("shallowContour")) d.setFloat64(p + 8, s.shallowContour, true);
    if (has("safetyContour")) d.setFloat64(p + 16, s.safetyContour, true);
    if (has("deepContour")) d.setFloat64(p + 24, s.deepContour, true);
    if (has("safetyDepth")) d.setFloat64(p + 32, s.safetyDepth, true);
    if (has("fourShadeWater")) m[p + 40] = s.fourShadeWater ? 1 : 0;
    if (has("depthUnit")) d.setUint32(p + 44, s.depthUnit === "ft" ? 1 : 0, true);
    if (has("detailLevel")) {
      m[p + 48] = 1; // display_base is the permanent minimum
      m[p + 49] = s.detailLevel !== "base" ? 1 : 0;
      m[p + 50] = s.detailLevel === "other" ? 1 : 0;
    }
    if (has("dataQuality")) m[p + 51] = s.dataQuality ? 1 : 0;
    if (has("showInformCallouts")) m[p + 52] = s.showInformCallouts ? 1 : 0;
    if (has("showMetaBounds")) m[p + 53] = s.showMetaBounds ? 1 : 0;
    if (has("showIsolatedDangersShallow")) m[p + 54] = s.showIsolatedDangersShallow ? 1 : 0;
    if (has("boundaryStyle")) d.setUint32(p + 56, s.boundaryStyle === "plain" ? 1 : 0, true);
    if (has("simplifiedPoints")) m[p + 60] = s.simplifiedPoints ? 1 : 0;
    if (has("showFullSectorLines")) m[p + 61] = s.showFullSectorLines ? 1 : 0;
    if (has("textNames")) m[p + 62] = s.textNames ? 1 : 0;
    if (has("showLightDescriptions")) m[p + 63] = s.showLightDescriptions ? 1 : 0;
    if (has("textOther")) m[p + 64] = s.textOther ? 1 : 0;
    if (has("dateDependent")) m[p + 65] = s.dateDependent ? 1 : 0;
    if (has("highlightDateDependent")) m[p + 66] = s.highlightDateDependent ? 1 : 0;
    if (has("dateView")) {
      m.fill(0, p + 67, p + 76);
      const v = s.dateView;
      for (let i = 0; i < v.length; i++) m[p + 67 + i] = v.charCodeAt(i);
    }
    if (has("showOverscale")) m[p + 97] = s.showOverscale ? 1 : 0;
    if (has("officialText")) m[p + 141] = s.officialText ? 1 : 0;
    if (has("shallowPattern")) m[p + 142] = s.shallowPattern ? 1 : 0;
    if (has("soundings")) m[p + 120] = { auto: 0, on: 1, off: 2 }[s.soundings];
    return p;
  }

  /** Bake one S-57 cell (a path in the WASI file tree) to archive bytes. */
  bakeChartBytes(cellPath) {
    const p = this.allocCString(cellPath);
    this.check("bake_chart_bytes", this.e.tile57_bake_chart_bytes(p, this.outPtr, this.outLen, this.errPtr));
    this.wasmFree(p);
    return this.takeOut();
  }

  /** Bake every chart in an exchange-set zip to <outDir>/<CELL>/<CELL>.pmtiles
   * in the WASI file tree (updates applied from the archive). Returns how many
   * charts were baked. One call for the whole set - a host that wants per-cell
   * progress lists the zip, extracts each cell, and bakes it itself. */
  bakeZip(zipPath, outDir) {
    const zp = this.allocCString(zipPath);
    const op = this.allocCString(outDir);
    this.check("bake_zip", this.e.tile57_bake_zip(zp, op, 1, 0, 0, this.outPtr, this.errPtr));
    this.wasmFree(zp);
    this.wasmFree(op);
    return this.view().getUint32(this.outPtr, true);
  }

  /** List a zip's entries: [{name, size, packed}, ...] in central-directory
   * order. */
  zipList(zipPath) {
    const zp = this.allocCString(zipPath);
    this.check("zip_list", this.e.tile57_zip_list(zp, this.outPtr, this.outLen, this.errPtr));
    this.wasmFree(zp);
    return JSON.parse(new TextDecoder().decode(this.takeOut()));
  }

  /** Extract named zip entries to paths in the WASI file tree. `names[i]`
   * lands at `outPaths[i]`. Returns how many were written. */
  zipExtract(zipPath, names, outPaths) {
    const zp = this.allocCString(zipPath);
    const strs = names.concat(outPaths).map((s) => this.allocCString(s));
    const list = this.walloc(4 * strs.length);
    const d = this.view();
    strs.forEach((p, i) => d.setUint32(list + 4 * i, p, true));
    this.check("zip_extract", this.e.tile57_zip_extract(zp, list, list + 4 * names.length, names.length, 0, 0, this.outPtr, this.errPtr));
    const done = this.view().getUint32(this.outPtr, true);
    for (const p of strs) this.wasmFree(p);
    this.wasmFree(list);
    this.wasmFree(zp);
    return done;
  }

  /** Open a base ENC and the updates beside it in the WASI file tree.
   * Each view applies its own settings to the source data. */
  chartOpenSource(path) {
    if (typeof this.e.tile57_chart_open_source !== "function")
      throw new Error("chart_open_source: this engine has no source view");
    if (typeof path !== "string" || !path || path.includes("\0"))
      throw new TypeError("chart_open_source: invalid path");
    const p = this.allocCString(path);
    try {
      this.check("chart_open_source", this.e.tile57_chart_open_source(p, this.outPtr, this.errPtr));
      const chart = this.view().getUint32(this.outPtr, true);
      if (!chart) throw new Error("chart_open_source: missing chart handle");
      this.charts.add(chart);
      return chart;
    } finally {
      this.wasmFree(p);
    }
  }

  /** Open a source with an optional private byte cache. The files of the
   * base and its updates must still be present. The result has a chart
   * handle and a cacheStatus of disabled, miss, hit, stale or invalid. */
  chartOpenCachedSource(path, cache = new Uint8Array()) {
    if (typeof this.e.tile57_chart_open_cached_source !== "function")
      throw new Error("chart_open_cached_source: this engine has no source cache");
    if (typeof path !== "string" || !path || path.includes("\0"))
      throw new TypeError("chart_open_cached_source: invalid path");
    if (!(cache instanceof Uint8Array))
      throw new TypeError("chart_open_cached_source: expected Uint8Array");
    const p = this.allocCString(path);
    let data = 0;
    try {
      if (cache.length) data = this.alloc(cache);
      this.check("chart_open_cached_source", this.e.tile57_chart_open_cached_source(
        p, data, cache.length, this.outPtr, this.outFlag, this.errPtr));
      const chart = this.view().getUint32(this.outPtr, true);
      if (!chart) throw new Error("chart_open_cached_source: missing chart handle");
      this.charts.add(chart);
      const statuses = ["disabled", "miss", "hit", "stale", "invalid"];
      return { chart, cacheStatus: statuses[this.view().getUint32(this.outFlag, true)] };
    } finally {
      if (data) this.wasmFree(data);
      this.wasmFree(p);
    }
  }
  /** Copy the bytes of a checked source for a later chartOpenCachedSource. */
  chartSourceCache(chart) {
    this.openChart("chart_source_cache", chart);
    if (typeof this.e.tile57_chart_source_cache !== "function")
      throw new Error("chart_source_cache: this engine has no source cache");
    this.check("chart_source_cache", this.e.tile57_chart_source_cache(chart, this.outPtr, this.outLen, this.errPtr));
    return this.takeOut();
  }

  /** Open a baked archive from bytes; returns the chart handle. */
  chartOpenBytes(archive) {
    const p = this.alloc(archive);
    try {
      this.check("chart_open_bytes", this.e.tile57_chart_open_bytes(p, archive.length, this.outPtr, this.errPtr));
      const chart = this.view().getUint32(this.outPtr, true);
      if (!chart) throw new Error("chart_open_bytes: missing chart handle");
      this.charts.add(chart);
      return chart;
    } finally {
      this.wasmFree(p);
    }
  }
  /** What is in an open chart: {complete, charts: [{name, source}], lost}. The
   * source object has the update that the chart is at, and `unused`, each update
   * that is not in it with the reason (tile57_chart_report). */
  chartReport(chart) {
    this.openChart("chart_report", chart);
    this.check("chart_report", this.e.tile57_chart_report(chart, this.outPtr, this.outLen, this.errPtr));
    return JSON.parse(new TextDecoder().decode(this.takeOut()));
  }
  /** The same for the source charts at a path in the WASI file tree
   * (tile57_enc_report). */
  encReport(path) {
    const p = this.allocCString(path);
    this.check("enc_report", this.e.tile57_enc_report(p, this.outPtr, this.outLen, this.errPtr));
    this.wasmFree(p);
    return JSON.parse(new TextDecoder().decode(this.takeOut()));
  }

  /** Close a chart. A second close does nothing. A chart of an open compositor
   * is an error, as the compositor still reads it. */
  chartClose(chart) {
    for (const charts of this.composes.values())
      if (charts.has(chart)) throw new Error("chart_close: a compositor has the chart open: close the compositor first");
    if (this.charts.delete(chart)) this.e.tile57_chart_close(chart);
  }

  /** Decode tile57_info for a chart. */
  chartGetInfo(chart) {
    this.openChart("chart_get_info", chart);
    const info = this.walloc(96);
    this.e.tile57_chart_get_info(chart, info);
    const d = this.view();
    const out = {
      minZoom: d.getUint8(info), maxZoom: d.getUint8(info + 1),
      bands: d.getUint32(info + 4, true),
      hasBounds: !!d.getUint8(info + 8),
      west: d.getFloat64(info + 16, true), south: d.getFloat64(info + 24, true),
      east: d.getFloat64(info + 32, true), north: d.getFloat64(info + 40, true),
      hasAnchor: !!d.getUint8(info + 48),
      anchorLat: d.getFloat64(info + 56, true), anchorLon: d.getFloat64(info + 64, true),
      anchorZoom: d.getFloat64(info + 72, true),
      tileType: d.getUint8(info + 80),
      nativeScale: d.getInt32(info + 84, true),
      isRaster: !!d.getUint8(info + 88),
    };
    this.wasmFree(info);
    return out;
  }

  /** One vector tile from an open chart, or null where the archive has none. */
  chartTile(chart, z, x, y) {
    this.openChart("chart_tile", chart);
    this.check("chart_tile", this.e.tile57_chart_tile(chart, z, x, y, this.outPtr, this.outLen, this.errPtr));
    return this.takeOut();
  }
  /** A PNG view render from an open chart. `mariner` (optional) is the JS
   * settings object of encodeMariner; absent -> canonical defaults.
   * `pixelRatio` is the density of the screen: a page that shows the picture at
   * 1/pixelRatio of its size passes it, so the words keep their size. */
  chartPng(chart, lon, lat, zoom, width, height, mariner, pixelRatio = 1) {
    this.openChart("chart_png", chart);
    const mp = this.encodeView(mariner, pixelRatio);
    this.check("chart_png", this.e.tile57_chart_png(chart, lon, lat, zoom, width, height, mp, this.outPtr, this.outLen, this.errPtr));
    if (mp) this.wasmFree(mp);
    return this.takeOut();
  }

  /** Capture a complete picture for patch redraws. Pass charts (one chart or
   * several live sources), or an archive compositor. Open a new frame when
   * the camera, settings or chart data change. A frame owns its picture. */
  frameOpen({ charts = [], compose = 0, lon, lat, zoom, width, height, mariner }) {
    if (typeof this.e.tile57_chart_frame !== "function")
      throw new Error("frame_open: this engine has no retained views");
    if (!Array.isArray(charts) || (charts.length !== 0) === Boolean(compose))
      throw new TypeError("frame_open: pass charts or a compositor");
    if (compose) this.openCompose("frame_open", compose);
    for (const c of charts) this.openChart("frame_open", c);
    if (![lon, lat, zoom].every(Number.isFinite) ||
        ![width, height].every(n => Number.isInteger(n) && n > 0 && n <= 16384))
      throw new RangeError("frame_open: invalid view");
    let list = 0, mp = 0;
    try {
      if (charts.length) {
        list = this.walloc(charts.length * 4);
        const d = this.view();
        charts.forEach((c, i) => d.setUint32(list + 4 * i, c, true));
      }
      mp = this.encodeMariner(mariner);
      this.check("frame_open", compose
        ? this.e.tile57_compose_frame(compose, lon, lat, zoom, width, height, mp, this.outPtr, this.errPtr)
        : this.e.tile57_chart_frame(list, charts.length, lon, lat, zoom, width, height, mp, this.outPtr, this.errPtr));
      const frame = this.view().getUint32(this.outPtr, true);
      if (!frame) throw new Error("frame_open: missing frame handle");
      this.frames.set(frame, { width, height });
      return frame;
    } finally {
      if (mp) this.wasmFree(mp);
      if (list) this.wasmFree(list);
    }
  }

  /** Repaint a rectangle in pixels from the top left. rgba is an owned
   * Uint8Array. draws counts the operations submitted for this patch. */
  frameRgba(frame, x, y, w, h) {
    const dim = this.frames.get(frame);
    if (!dim) throw new Error("frame_rgba: the frame is closed or was never open");
    if (![x, y, w, h].every(Number.isSafeInteger) || x < 0 || y < 0 ||
        w <= 0 || h <= 0 || x + w > dim.width || y + h > dim.height)
      throw new RangeError("frame_rgba: invalid rectangle");
    this.check("frame_rgba", this.e.tile57_frame_rgba(
      frame, x, y, w, h, this.outPtr, this.outLen, this.outFlag, this.errPtr));
    const draws = this.view().getUint32(this.outFlag, true);
    const rgba = this.takeOut();
    if (!rgba || rgba.length !== w * h * 4) throw new Error("frame_rgba: invalid data length");
    return { rgba, draws };
  }

  /** Release a retained view. A second close does nothing. */
  frameClose(frame) {
    if (this.frames.delete(frame)) this.e.tile57_frame_close(frame);
  }

  // ---- draw-ready GPU scenes (see the tile57.h GPU section) ---------------

  /** {vertex, quad, range, uniforms} struct sizes the engine compiled with.
   * Compare against the constants the renderer assumes. */
  abiGpuLayout() {
    const v = this.e.tile57_abi_gpu_layout();
    return { vertex: v & 0xff, quad: (v >>> 8) & 0xff, range: (v >>> 16) & 0xff, uniforms: (v >>> 24) & 0xff };
  }

  // Decode a tile57_gpu_scene struct into wasm-memory views. The views BORROW
  // linear memory: use them before free(), and re-take them after any call
  // that can grow the memory.
  sceneView(sp) {
    const d = this.view();
    const s = {
      vertices: d.getUint32(sp, true), vertexCount: d.getUint32(sp + 4, true),
      indices: d.getUint32(sp + 8, true), indexCount: d.getUint32(sp + 12, true),
      quads: d.getUint32(sp + 16, true), quadCount: d.getUint32(sp + 20, true),
      ranges: d.getUint32(sp + 24, true), rangeCount: d.getUint32(sp + 28, true),
      patterns: d.getUint32(sp + 32, true), patternCount: d.getUint32(sp + 36, true),
    };
    const self = this;
    return {
      ...s,
      vertexBytes: () => self.bytes().subarray(s.vertices, s.vertices + s.vertexCount * 32),
      indexBytes: () => self.bytes().subarray(s.indices, s.indices + s.indexCount * 4),
      quadBytes: () => self.bytes().subarray(s.quads, s.quads + s.quadCount * 44),
      patternList: () => {
        const dv = self.view(), out = [];
        for (let i = 0; i < s.patternCount; i++) {
          const p = s.patterns + 16 * i;
          const w = dv.getUint32(p, true), h = dv.getUint32(p + 4, true);
          const rgba = dv.getUint32(p + 8, true), len = dv.getUint32(p + 12, true);
          out.push({ w, h, rgba: self.bytes().subarray(rgba, rgba + len) });
        }
        return out;
      },
      free: () => { self.e.tile57_gpu_scene_free(sp); self.wasmFree(sp); },
    };
  }

  /** Portray a chart view into draw-ready GPU buffers. Call .free() on the
   * result once uploaded. `mariner` as chartPng. */
  chartGpuScene(chart, lon, lat, zoom, width, height, pixelRatio, mariner) {
    this.openChart("chart_gpu_scene", chart);
    const mp = this.encodeMariner(mariner);
    const sp = this.walloc(44);
    this.check("chart_gpu_scene", this.e.tile57_chart_gpu_scene(chart, lon, lat, zoom, width, height, mp, pixelRatio, sp, this.errPtr));
    if (mp) this.wasmFree(mp);
    return this.sceneView(sp);
  }
  /** The composed twin of chartGpuScene. */
  composeGpuScene(compose, lon, lat, zoom, width, height, pixelRatio, mariner) {
    this.openCompose("compose_gpu_scene", compose);
    const mp = this.encodeMariner(mariner);
    const sp = this.walloc(44);
    this.check("compose_gpu_scene", this.e.tile57_compose_gpu_scene(compose, lon, lat, zoom, width, height, mp, pixelRatio, sp, this.errPtr));
    if (mp) this.wasmFree(mp);
    return this.sceneView(sp);
  }

  /** Batch a scene's ranges into draw calls (tile57_gpu_batch). `atlasHave`
   * is a bitmask over the tile57_gpu_atlas ids the host uploaded; `halo` is
   * the palette background RGBA (0..1) for SDF label halos. */
  gpuBatch(scene, { textOn = true, soundOn = true, excludeOpaque = false, atlasHave = 0, halo = [1, 1, 1, 1] } = {}) {
    const op = this.walloc(20);
    {
      const d = this.view();
      d.setUint8(op, textOn ? 1 : 0);
      d.setUint8(op + 1, soundOn ? 1 : 0);
      d.setUint8(op + 2, excludeOpaque ? 1 : 0);
      d.setUint8(op + 3, atlasHave);
      for (let i = 0; i < 4; i++) d.setFloat32(op + 4 + 4 * i, halo[i], true);
    }
    const cap = scene.rangeCount;
    const dp = this.walloc(Math.max(1, cap * 36));
    const n = this.e.tile57_gpu_batch(scene.ranges, scene.rangeCount, op, dp, cap);
    if (n > cap) throw new Error("gpu_batch: draw buffer too small");
    const d = this.view(), draws = [];
    for (let i = 0; i < n; i++) {
      const p = dp + 36 * i;
      draws.push({
        first: d.getUint32(p, true), count: d.getUint32(p + 4, true),
        prim: d.getUint8(p + 8), pipeline: d.getUint8(p + 9), atlas: d.getUint8(p + 10),
        pattern: d.getUint32(p + 12, true), catMaskOr: d.getUint32(p + 16, true),
        color: [0, 1, 2, 3].map((j) => d.getFloat32(p + 20 + 4 * j, true)),
      });
    }
    this.wasmFree(op);
    this.wasmFree(dp);
    return draws;
  }

  // Read a tile57_assets struct field pair; copy out of linear memory.
  assetField(ap, off) {
    const d = this.view();
    const ptr = d.getUint32(ap + off, true), len = d.getUint32(ap + off + 4, true);
    return ptr ? this.bytes().slice(ptr, ptr + len) : null;
  }

  /** The MapLibre-style symbol atlas {json, png} for a scheme (0 day, 1 dusk,
   * 2 night), rasterized at pixelRatio. Pass the SAME pixelRatio to the
   * gpu-scene calls, or the UVs will not index the texture. */
  bakeSpriteMln(pixelRatio, scheme = 0) {
    const ap = this.walloc(48);
    this.check("bake_sprite_mln", this.e.tile57_bake_sprite_mln(0, pixelRatio, scheme, ap, this.errPtr));
    const out = { json: this.assetField(ap, 16), png: this.assetField(ap, 24) };
    this.e.tile57_assets_free(ap);
    this.wasmFree(ap);
    return out;
  }

  /** The pattern sheet of the MapLibre sprite {json, png} for a scheme: the
   * area fills by bare S-101 ID, for the sheet "pat" of the style's sprite
   * array. */
  bakeSpritePatterns(pixelRatio, scheme = 0) {
    const ap = this.walloc(48);
    this.check("bake_sprite_patterns", this.e.tile57_bake_sprite_patterns(0, pixelRatio, scheme, ap, this.errPtr));
    const out = { json: this.assetField(ap, 32), png: this.assetField(ap, 40) };
    this.e.tile57_assets_free(ap);
    this.wasmFree(ap);
    return out;
  }

  /** The SDF label-glyph atlas {json, png} for a face: 0 regular, 1 bold,
   * 2 italic. The png is the RGBA signed-distance field the SDF pipeline
   * samples. */
  bakeGlyphSdf(face = 0) {
    const ap = this.walloc(48);
    this.check("bake_glyph_sdf", this.e.tile57_bake_glyph_sdf_face(ap, face, this.errPtr));
    const out = { json: this.assetField(ap, 16), png: this.assetField(ap, 24) };
    this.e.tile57_assets_free(ap);
    this.wasmFree(ap);
    return out;
  }

  /** The embedded S-52 colortables JSON (all three palettes). */
  colortablesDefault() {
    this.check("colortables_default", this.e.tile57_colortables_default(this.outPtr, this.outLen, this.errPtr));
    return new TextDecoder().decode(this.takeOut());
  }

  // ---- symbology (tile57_symbology_params, 80 B on wasm32) ---------------

  static SYMBOLOGY_KINDS = ["symbol", "linestyle", "pattern"];

  /** Every item of the portrayal catalogue: {symbols, linestyles,
   * patterns, colors}. See tile57_symbology_list. */
  symbologyList() {
    this.check("symbology_list", this.e.tile57_symbology_list(this.outPtr, this.outLen, this.errPtr));
    return JSON.parse(new TextDecoder().decode(this.takeOut()));
  }

  /** The PNG of one catalogue item, or null when the catalogue has no such
   * item. `kind` is "symbol", "linestyle", or "pattern". `p` holds any of:
   * scheme ("day" | "dusk" | "night"), width, height, pixelRatio, scale,
   * rotation, pivot, bbox, curve, angle, phaseX, phaseY, ground (a colour
   * token). The rest keep the engine defaults. */
  symbologyPng(kind, id, p = {}) {
    const k = Tile57.SYMBOLOGY_KINDS.indexOf(kind);
    if (k < 0) throw new Error(`symbologyPng: unknown kind ${kind}`);
    const scheme = p.scheme ?? "day";
    Tile57.checkMariner({ scheme });
    const pp = this.walloc(80);
    const idp = this.allocCString(id);
    const gp = p.ground ? this.allocCString(p.ground) : 0;
    try {
      this.bytes().fill(0, pp, pp + 80);
      this.e.tile57_symbology_params_defaults(pp);
      const d = this.view(), m = this.bytes();
      const has = (key) => p[key] !== undefined && p[key] !== null;
      d.setUint32(pp, Tile57.SCHEMES.indexOf(scheme), true);
      if (has("width")) d.setUint32(pp + 4, p.width, true);
      if (has("height")) d.setUint32(pp + 8, p.height, true);
      if (has("pivot")) m[pp + 12] = p.pivot ? 1 : 0;
      if (has("bbox")) m[pp + 13] = p.bbox ? 1 : 0;
      if (has("pixelRatio")) d.setFloat64(pp + 16, p.pixelRatio, true);
      if (has("scale")) d.setFloat64(pp + 24, p.scale, true);
      if (has("rotation")) d.setFloat64(pp + 32, p.rotation, true);
      if (has("curve")) d.setFloat64(pp + 40, p.curve, true);
      if (has("angle")) d.setFloat64(pp + 48, p.angle, true);
      if (has("phaseX")) d.setFloat64(pp + 56, p.phaseX, true);
      if (has("phaseY")) d.setFloat64(pp + 64, p.phaseY, true);
      d.setUint32(pp + 72, gp, true);
      this.check("symbology_png", this.e.tile57_symbology_png(k, idp, pp, this.outPtr, this.outLen, this.errPtr));
      return this.takeOut();
    } finally {
      this.wasmFree(pp);
      this.wasmFree(idp);
      if (gp) this.wasmFree(gp);
    }
  }

  /** The cursor pick at (lon, lat): the features under the point, as
   * [{cls, s57, chart}] - s57 is the attribute object. Pass a compose handle
   * OR a chart handle (compose wins when both). `zoom` is the view's zoom, so
   * the pick reads what is actually displayed. `mariner` is as for chartPng: the
   * pick then gives only what a view with these settings shows. Absent -> each
   * object at the scale. */
  pick({ compose = 0, chart = 0, lon, lat, zoom, mariner }) {
    if (compose) this.openCompose("pick", compose);
    else this.openChart("pick", chart);
    const mp = mariner ? this.encodeMariner(mariner) : 0;
    const st = this.e.tile57_wasm_query(compose, chart, lon, lat, zoom, mp, this.outPtr, this.outLen);
    if (mp) this.wasmFree(mp);
    if (st !== 0) throw new Error(`wasm_query: status ${st}`);
    const d = this.view();
    const ptr = d.getUint32(this.outPtr, true), len = d.getUint32(this.outLen, true);
    if (!ptr) return [];
    const text = new TextDecoder().decode(this.bytes().subarray(ptr, ptr + len));
    this.wasmFree(ptr);
    return JSON.parse(text);
  }

  /** The decoded pick report for one queried feature: {title, subtitle, chip,
   * notes, rows, footnote, empty?} plus the raw payload under `s57`. */
  s57Report(cls, cell, attrs) {
    const clsB = new TextEncoder().encode(cls);
    const cellB = new TextEncoder().encode(cell);
    const attrsB = new TextEncoder().encode(typeof attrs === "string" ? attrs : JSON.stringify(attrs ?? {}));
    const p = this.alloc(new Uint8Array([...clsB, ...cellB, ...attrsB]));
    this.check("s57_report", this.e.tile57_s57_report(
      p, clsB.length, p + clsB.length, cellB.length, p + clsB.length + cellB.length, attrsB.length,
      this.outPtr, this.outLen, this.errPtr));
    this.wasmFree(p);
    const out = this.takeOut();
    return out ? JSON.parse(new TextDecoder().decode(out)) : null;
  }

  /** Compose open charts (BORROWED: close the compositor before them). */
  composeOpen(charts) {
    for (const c of charts) this.openChart("compose_open", c);
    const list = this.walloc(4 * charts.length);
    const d = this.view();
    charts.forEach((c, i) => d.setUint32(list + 4 * i, c, true));
    this.check("compose_open", this.e.tile57_compose_open(list, charts.length, 0, this.outPtr, this.errPtr));
    this.wasmFree(list);
    const compose = this.view().getUint32(this.outPtr, true);
    this.composes.set(compose, new Set(charts));
    return compose;
  }
  /** Close a compositor. A second close does nothing. */
  composeClose(compose) {
    if (this.composes.delete(compose)) this.e.tile57_compose_close(compose);
  }

  /** How wide the map draws a tile: 256 (the default), or 512 for a MapLibre
   * source with its default tileSize. composeTile puts the symbols along a line
   * at the right distance for that width. */
  composeSetPxPerTile(compose, px) {
    this.openCompose("compose_set_px_per_tile", compose);
    this.e.tile57_compose_set_px_per_tile(compose, px);
  }

  /** One composed vector tile, or null where no chart owns ground. */
  composeTile(compose, z, x, y) {
    this.openCompose("compose_tile", compose);
    this.check("compose_tile", this.e.tile57_compose_tile(compose, z, x, y, this.outPtr, this.outLen, this.outFlag, this.errPtr));
    return this.takeOut();
  }
  /** A PNG view render from the composite. `mariner` as chartPng. */
  composePng(compose, lon, lat, zoom, width, height, mariner, pixelRatio = 1) {
    this.openCompose("compose_png", compose);
    const mp = this.encodeView(mariner, pixelRatio);
    this.check("compose_png", this.e.tile57_compose_png(compose, lon, lat, zoom, width, height, mp, this.outPtr, this.outLen, this.errPtr));
    if (mp) this.wasmFree(mp);
    return this.takeOut();
  }
}
