// The engine, off the main thread. Every tile57 call is synchronous wasm and
// a bake can hold the CPU for seconds - run here, the page stays live and a
// loader can actually animate. The page talks RPC: {id, op, args} in,
// {id, ok, result} | {id, ok: false, error} out, with large byte buffers
// transferred rather than copied.
//
// One op is one engine call. The page orchestrates multi-cell work (bake this
// cell, then that one) so progress falls out of the message flow itself.

import { MemFS, WasiShim } from "./wasi-shim.mjs";
import { Tile57 } from "./tile57.mjs";

let t = null;
const fsys = new MemFS("/enc");

// S-52 NODATA03, the pattern of a place with no chart: the sheet, its cell, and
// the size of the cell on the screen. The sheet has a pixel ratio of its own.
function noDataCell(pixelRatio, scheme) {
  const { json, png } = t.bakeSpritePatterns(pixelRatio, scheme);
  const cell = JSON.parse(typeof json === "string" ? json : new TextDecoder().decode(json)).NODATA03;
  if (!cell) return null;
  const { x, y, width, height } = cell, size = (px) => Math.max(1, Math.round(px / cell.pixelRatio * pixelRatio));
  return { png, x, y, width, height, drawWidth: size(width), drawHeight: size(height) };
}

const ops = {
  async init({ wasmUrl }) {
    const mod = await WebAssembly.compileStreaming(fetch(wasmUrl));
    const wasi = new WasiShim(fsys);
    const inst = await WebAssembly.instantiate(mod, wasi.imports());
    wasi.start(inst);
    t = new Tile57(inst.exports);
    t.warmup();
    return { version: t.version() };
  },

  // Everything the WebGPU renderer needs, baked once per scheme: the ABI
  // layout, the four atlas PNGs at the page's pixel ratio, and the
  // colortables the halo and clear colours come from. Symbols carry their
  // OWN colours, so a scheme change re-bakes the sprite atlas; the SDF glyph
  // atlases are colourless and scheme-independent.
  gpuAssets({ pixelRatio, scheme = 0 }) {
    const noData = noDataCell(pixelRatio, scheme);
    const r = {
      layout: t.abiGpuLayout(),
      spritePng: t.bakeSpriteMln(pixelRatio, scheme).png,
      glyphPng: t.bakeGlyphSdf(0).png,
      glyphBoldPng: t.bakeGlyphSdf(1).png,
      glyphItalicPng: t.bakeGlyphSdf(2).png,
      colortables: t.colortablesDefault(),
      scheme: ["day", "dusk", "night"][scheme],
      noData,
    };
    return [r, [...(noData ? [noData.png.buffer] : []), r.spritePng.buffer, r.glyphPng.buffer, r.glyphBoldPng.buffer, r.glyphItalicPng.buffer]];
  },

  // The sprite atlas alone, for a scheme change on a standing renderer.
  spriteAtlas({ pixelRatio, scheme = 0 }) {
    const png = t.bakeSpriteMln(pixelRatio, scheme).png;
    return [png, [png.buffer]];
  },

  // The pattern of the ground with no chart, for a scheme change too.
  noDataCell({ pixelRatio, scheme = 0 }) {
    const cell = noDataCell(pixelRatio, scheme);
    return [cell, cell ? [cell.png.buffer] : []];
  },

  // The engine's canonical default mariner settings.
  marinerDefaults() { return t.marinerDefaults(); },

  // The cursor pick + the decoded report for each feature, in one round trip.
  pick({ compose, chart, lon, lat, zoom, mariner }) {
    return t.pick({ compose, chart, lon, lat, zoom, mariner }).map((f) => ({
      ...f,
      report: (() => {
        try { return t.s57Report(f.cls, f.chart, f.s57); } catch { return null; }
      })(),
    }));
  },

  // The report of one feature, for a page that changes the attributes first, such as to
  // the unit of its depths.
  report({ cls, chart, s57 }) { return t.s57Report(cls, chart, s57); },

  // The S-52 colour tables ({day, dusk, night} token maps) - the page themes
  // its own chrome from them, so the UI colours are the spec's, not ours.
  palette() { return JSON.parse(t.colortablesDefault()); },

  // The symbology of the portrayal catalogue: the list of every item, and
  // one item as a PNG (transferred). Null when the catalogue has no such item.
  symbologyList() { return t.symbologyList(); },
  symbologyPng({ kind, id, params }) {
    const png = t.symbologyPng(kind, id, params);
    return png ? [png, [png.buffer]] : null;
  },

  addFile({ path, bytes }) { fsys.add(path, bytes); },

  // Drop a file or subtree from the tree - a zip or a cell's extracted files
  // free as soon as their bake is done, so a big batch stays flat in memory.
  remove({ path }) {
    fsys.remove(path.startsWith(fsys.root + "/") ? path.slice(fsys.root.length + 1) : path);
  },

  // Read one file back out of the tree (transferred) - how the page shuttles
  // zip-extracted cell files from this worker to a bake-pool worker.
  readFile({ path }) {
    const rel = path.startsWith(fsys.root + "/") ? path.slice(fsys.root.length + 1) : path;
    const data = fsys.read(rel);
    if (!data) throw new Error(`${path}: not found`);
    const bytes = data.slice();
    return [bytes, [bytes.buffer]];
  },

  zipList({ path }) { return t.zipList(path); },
  zipExtract({ path, names, outPaths }) {
    // zip_extract writes to the CALLER's paths and creates no directories.
    for (const p of outPaths) {
      const rel = p.startsWith(fsys.root + "/") ? p.slice(fsys.root.length + 1) : p;
      fsys.mkdirs(rel.replace(/\/[^/]*$/, ""));
    }
    return t.zipExtract(path, names, outPaths);
  },

  // The bytes of linear memory. They only grow, so a big chart leaves them big.
  memory() { return t.e.memory.buffer.byteLength; },

  // Bake one cell and describe it: the info (bounds, scale, zooms) rides
  // along so the page can catalog the chart without opening the archive. The
  // report says which updates are not in it.
  bakeCell({ path }) {
    const arc = t.bakeChartBytes(path);
    if (!arc) return null;
    const handle = t.chartOpenBytes(arc);
    const info = t.chartGetInfo(handle);
    const report = t.chartReport(handle);
    t.chartClose(handle);
    return [{ archive: arc, info, report }, [arc.buffer]];
  },

  openChartBytes({ bytes }) {
    const handle = t.chartOpenBytes(bytes);
    return { handle, info: t.chartGetInfo(handle), report: t.chartReport(handle) };
  },
  closeChart({ handle }) { t.chartClose(handle); },
  composeOpen({ handles }) { return t.composeOpen(handles); },
  composeClose({ handle }) { t.composeClose(handle); },

  // w and h are device pixels; pixelRatio sizes the words and symbols for them.
  png({ compose, chart, lon, lat, zoom, w, h, mariner, pixelRatio = 1 }) {
    const png = compose
      ? t.composePng(compose, lon, lat, zoom, w, h, mariner, pixelRatio)
      : t.chartPng(chart, lon, lat, zoom, w, h, mariner, pixelRatio);
    return [png, [png.buffer]];
  },

  // Build a scene, batch it, and hand the page plain draw-ready data: the
  // three buffers and the pattern cells COPIED out of wasm memory (and
  // transferred), the draw list as objects.
  gpuScene({ compose, chart, lon, lat, zoom, w, h, pixelRatio, atlasHave, halo, mariner }) {
    const scene = compose
      ? t.composeGpuScene(compose, lon, lat, zoom, w, h, pixelRatio, mariner)
      : t.chartGpuScene(chart, lon, lat, zoom, w, h, pixelRatio, mariner);
    const r = {
      vertex: scene.vertexBytes().slice(),
      index: scene.indexBytes().slice(),
      quad: scene.quadBytes().slice(),
      patterns: scene.patternList().map(({ w, h, rgba }) => ({ w, h, rgba: rgba.slice() })),
      draws: t.gpuBatch(scene, { atlasHave, halo }),
    };
    scene.free();
    const transfer = [r.vertex.buffer, r.index.buffer, r.quad.buffer, ...r.patterns.map((p) => p.rgba.buffer)];
    return [r, transfer];
  },
};

onmessage = async (e) => {
  const { id, op, args } = e.data;
  try {
    let result = await ops[op](args ?? {});
    let transfer = [];
    if (Array.isArray(result) && result.length === 2 && Array.isArray(result[1])) {
      [result, transfer] = result;
    }
    postMessage({ id, ok: true, result }, transfer);
  } catch (err) {
    postMessage({ id, ok: false, error: String(err?.message ?? err) });
  }
};
