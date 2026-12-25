// The test of the scheme names of tile57.mjs: node bindings/js/test/scheme-name.mjs
//
// The exports here are a stand-in for the wasm module, so the test needs no
// build. It reads the settings that reach the engine.
import assert from "node:assert/strict";
import { Tile57 } from "../tile57.mjs";

const memory = new WebAssembly.Memory({ initial: 1 });
let top = 1024;
let sent = null;
const word = (p) => new DataView(memory.buffer).getUint32(p, true);
const known = {
  memory,
  tile57_wasm_alloc: (n) => { const p = top; top += (n + 7) & ~7; return p; },
  tile57_symbology_png: (kind, id, params) => { sent = word(params); return 0; },
};
const engine = new Tile57(new Proxy(known, { get: (all, name) => all[name] ?? (() => 0) }));

for (const [n, scheme] of ["day", "dusk", "night"].entries()) {
  assert.equal(word(engine.encodeMariner({ scheme })), n, scheme);
  engine.symbologyPng("symbol", "BOYCAN01", { scheme });
  assert.equal(sent, n, scheme);
}
// Settings with no scheme keep the one of the engine.
assert.equal(word(engine.encodeMariner({ safetyContour: 5 })), 0);

// A wrong name is an error with the right ones, and never a picture for the day.
const error = /bad scheme "nigth": must be day, dusk, night/;
assert.throws(() => engine.encodeMariner({ scheme: "nigth" }), error);
assert.throws(() => engine.symbologyPng("symbol", "BOYCAN01", { scheme: "nigth" }), error);
console.log("scheme-name: ok");
