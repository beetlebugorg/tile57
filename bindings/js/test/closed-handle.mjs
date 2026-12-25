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
  tile57_chart_open_bytes: opens("chart_open_bytes", 2, 5000),
  tile57_compose_open: opens("compose_open", 3, 6000),
};
const engine = new Tile57(new Proxy(known, {
  get: (all, name) => all[name] ?? (() => { calls.push(name.replace("tile57_", "")); return 0; }),
}));
const reached = (f) => { calls.length = 0; f(); return [...calls]; };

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
console.log("closed-handle: ok");
