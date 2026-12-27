// The tests of the handles of tile57.mjs: node bindings/js/test/closed-handle.mjs
//
// The exports here are a stand-in for the wasm module, so the test needs no
// build. It counts the calls that reach the engine.
import assert from "node:assert/strict";
import { Tile57 } from "../tile57.mjs";

const memory = new WebAssembly.Memory({ initial: 1 });
const calls = [];
let top = 1024;
/** An open that gives the handle `handle` in its out-parameter. */
const opens = (name, out, handle) => (...args) => {
  calls.push(name);
  new DataView(memory.buffer).setUint32(args[out], handle, true);
  return 0;
};
const known = {
  memory,
  tile57_wasm_alloc: (n) => { const p = top; top += (n + 7) & ~7; return p; },
  tile57_wasm_free: () => {},
  tile57_free: () => {},
  tile57_chart_open_source: opens("chart_open_source", 1, 4000),
  tile57_chart_open_bytes: opens("chart_open_bytes", 2, 5000),
  tile57_compose_open: opens("compose_open", 3, 6000),
};
const engine = new Tile57(new Proxy(known, {
  get: (all, name) => all[name] ?? (() => { calls.push(name.replace("tile57_", "")); return 0; }),
}));
const reached = (f) => { calls.length = 0; f(); return [...calls]; };

const source = engine.chartOpenSource("/charts/test.000");
assert.equal(source, 4000);
assert.deepEqual(reached(() => engine.chartPng(source, 0, 0, 1, 8, 8)), ["chart_png"]);
assert.deepEqual(reached(() => { engine.chartClose(source); engine.chartClose(source); }), ["chart_close"]);
assert.throws(() => engine.chartReport(source), /chart is closed/);
assert.throws(() => engine.chartOpenSource("/charts/test.000\0junk"), /invalid path/);
assert.throws(() => new Tile57({ ...known, tile57_chart_open_source: undefined }).chartOpenSource("x"), /no source view/);
assert.throws(() => new Tile57(known).chartOpenCachedSource("x"), /no source cache/);
let cachedStatus = 1;
const stored = Uint8Array.of(0, 255, 13);
let copies = 0;
const cached = new Tile57({
  ...known,
  tile57_chart_open_cached_source: (path, data, n, out, flag) => {
    assert.equal(flag, cached.outFlag);
    if (n) assert.deepEqual(new Uint8Array(memory.buffer, data, n), stored);
    else assert.equal(data, 0);
    const dv = new DataView(memory.buffer);
    dv.setUint32(out, 4500, true);
    dv.setUint32(flag, cachedStatus, true);
    return 0;
  },
  tile57_chart_source_cache: (handle, out, len) => {
    assert.equal(handle, 4500);
    const dv = new DataView(memory.buffer);
    dv.setUint32(out, 512, true);
    dv.setUint32(len, stored.length, true);
    new Uint8Array(memory.buffer, 512, stored.length).set(stored);
    return 0;
  },
  tile57_free: (p) => {
    copies++;
    new Uint8Array(memory.buffer, p, stored.length).fill(0);
  },
  tile57_chart_close: () => {},
});
assert.throws(() => cached.chartOpenCachedSource("a\0b"), /invalid path/);
assert.throws(() => cached.chartOpenCachedSource("x", [1]), /expected Uint8Array/);
assert.deepEqual(cached.chartOpenCachedSource("x"), { chart: 4500, cacheStatus: "miss" });
const copy = cached.chartSourceCache(4500);
assert.deepEqual(copy, stored);
assert.equal(copies, 1);
cached.chartClose(4500);
assert.throws(() => cached.chartSourceCache(4500), /the chart is closed/);
for (const [code, name] of [[2, "hit"], [3, "stale"], [4, "invalid"], [0, "disabled"]]) {
  cachedStatus = code;
  assert.deepEqual(cached.chartOpenCachedSource("x", copy), { chart: 4500, cacheStatus: name });
  cached.chartClose(4500);
}

let freed = 0;
const broken = new Tile57({ ...known, tile57_wasm_free: () => freed++,
  tile57_chart_open_cached_source: () => 3, tile57_chart_open_source: () => 3, tile57_chart_open_bytes: () => 3 });
assert.throws(() => broken.chartOpenSource("x"), /status 3/);
assert.throws(() => broken.chartOpenBytes(new Uint8Array(4)), /status 3/);
assert.throws(() => broken.chartOpenCachedSource("x", copy), /status 3/);
assert.equal(freed, 4);
assert.equal(broken.charts.size, 0);

const chart = engine.chartOpenBytes(new Uint8Array(4));
const compose = engine.composeOpen([chart]);
const uses = {
  chart: [
    () => engine.chartPng(chart, 0, 0, 1, 8, 8),
    () => engine.chartTile(chart, 0, 0, 0),
    () => engine.chartGetInfo(chart),
    () => engine.chartReport(chart),
    () => engine.chartGpuScene(chart, 0, 0, 1, 8, 8, 1),
    () => engine.pick({ chart, lon: 0, lat: 0, zoom: 1 }),
    () => engine.composeOpen([chart]),
  ],
  compositor: [
    () => engine.composePng(compose, 0, 0, 1, 8, 8),
    () => engine.composeTile(compose, 0, 0, 0),
    () => engine.composeSetPxPerTile(compose, 512),
    () => engine.composeGpuScene(compose, 0, 0, 1, 8, 8, 1),
    () => engine.pick({ compose, lon: 0, lat: 0, zoom: 1 }),
  ],
};

// The control: an open handle reaches the engine.
assert.deepEqual(reached(uses.chart[0]), ["chart_png"]);
assert.deepEqual(reached(uses.compositor[0]), ["compose_png"]);

// A chart that a compositor has open stays open.
assert.deepEqual(reached(() => assert.throws(() => engine.chartClose(chart), /close the compositor first/)), []);
assert.deepEqual(reached(uses.compositor[0]), ["compose_png"]);

// The first close reaches the engine, and the second one does nothing.
assert.deepEqual(reached(() => { engine.composeClose(compose); engine.composeClose(compose); }), ["compose_close"]);
assert.deepEqual(reached(() => { engine.chartClose(chart); engine.chartClose(chart); }), ["chart_close"]);

// A closed handle gives an error with its reason, and never reaches the engine.
for (const [what, list] of Object.entries(uses))
  for (const use of list)
    assert.deepEqual(reached(() => assert.throws(use, new RegExp(`the ${what} is closed`))), [], String(use));
// A retained view owns its pixels even after every input has closed.
const box = { lon: -123, lat: 48.5, zoom: 11, width: 224, height: 160 };
let closed = 0, buffers = 0;
const f = new Tile57({
  ...known,
  tile57_chart_close: () => {},
  tile57_compose_close: () => {},
  tile57_chart_frame: (list, n, x, y, zoom, w, h, settings, out) => {
    const d = new DataView(memory.buffer);
    assert.deepEqual([x, y, zoom, w, h], [box.lon, box.lat, box.zoom, box.width, box.height]);
    assert.equal(n, 1);
    assert.equal(d.getUint32(list, true), 4000);
    d.setUint32(out, 8100, true);
    return 0;
  },
  tile57_compose_frame: (compose, x, y, zoom, w, h, settings, out) => {
    assert.deepEqual([compose, x, y, zoom, w, h], [6000, box.lon, box.lat, box.zoom, box.width, box.height]);
    new DataView(memory.buffer).setUint32(out, 8200, true);
    return 0;
  },
  tile57_frame_rgba: (frame, x, y, w, h, ptr, len, draws) => {
    assert.equal(frame, 8100);
    assert.deepEqual([x, y, w, h], [223, 159, 1, 1]);
    const d = new DataView(memory.buffer);
    d.setUint32(ptr, 512, true);
    d.setUint32(len, 4, true);
    d.setUint32(draws, 1179, true);
    new Uint8Array(memory.buffer, 512, 4).set([1, 2, 3, 255]);
    return 0;
  },
  tile57_free: (p) => { buffers++; new Uint8Array(memory.buffer, p, 4).fill(0); },
  tile57_frame_close: () => closed++,
});
const live = f.chartOpenSource("x");
const archive = f.chartOpenBytes(new Uint8Array(8));
const group = f.composeOpen([archive]);
assert.throws(() => f.frameOpen(box), /pass charts/);
assert.throws(() => f.frameOpen({ ...box, charts: [live], compose: group }), /pass charts/);
assert.throws(() => f.frameOpen({ ...box, width: -1, charts: [live] }), /invalid view/);
assert.throws(() => f.frameOpen({ ...box, charts: [999] }), /chart is closed/);
const frame = f.frameOpen({ ...box, charts: [live] });
const stack = f.frameOpen({ ...box, compose: group });
f.composeClose(group);
f.chartClose(archive);
f.chartClose(live);
for (const r of [[0,0,0,1], [1,1,224,160], [0,0,1,0.5], [-1,0,1,1], [NaN,0,1,1]])
  assert.throws(() => f.frameRgba(frame, ...r), /invalid rectangle/);
assert.deepEqual(f.frameRgba(frame, 223, 159, 1, 1), { rgba: Uint8Array.of(1,2,3,255), draws: 1179 });
assert.equal(buffers, 1);
f.frameClose(stack);
f.frameClose(frame);
f.frameClose(frame);
assert.equal(closed, 2);
assert.throws(() => f.frameRgba(frame, 0, 0, 1, 1), /frame is closed/);
assert.throws(() => new Tile57(known).frameOpen(box), /no retained views/);

console.log("closed-handle: ok");
