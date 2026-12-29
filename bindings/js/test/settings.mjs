// The test of the settings that tile57.mjs takes: node bindings/js/test/settings.mjs
//
// The exports of the engine are a stand-in here, so the test needs no build. It
// reads the settings that reach the engine.
import assert from "node:assert/strict";
import { Tile57 } from "../tile57.mjs";

const memory = new WebAssembly.Memory({ initial: 1 });
let top = 1024;
let sent = null;
const view = () => new DataView(memory.buffer);
const word = (p, at = 0) => view().getUint32(p + at, true);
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
// Settings with no scheme keep the one of the engine, and undefined is none.
assert.equal(word(engine.encodeMariner({ safetyContour: 5, scheme: undefined })), 0);
assert.equal(view().getFloat64(engine.encodeMariner({ safetyContour: 5 }) + 16, true), 5);
for (const [unit, n] of [["m", 0], ["ft", 1]]) assert.equal(word(engine.encodeMariner({ depthUnit: unit }), 44), n, unit);
// The settings that the engine gives go back as they are.
assert.deepEqual(Object.keys(Tile57.MARINER).sort(), Object.keys(engine.marinerDefaults()).sort());
engine.encodeMariner(engine.marinerDefaults());
for (const dateView of ["", "today", "20261225", "20240229", "20000229"])
  assert.equal(engine.decodeMariner(engine.encodeMariner({ dateView })).dateView, dateView);

// What the engine does not take is an error, before it takes any memory.
const before = top;
for (const [settings, error] of [
  [{ scheme: "nigth" }, /bad scheme "nigth": must be day, dusk, night/],
  [{ depthUnit: "feet" }, /bad depthUnit "feet": must be m, ft/],
  [{ detailLevel: "all" }, /bad detailLevel "all"/],
  [{ boundaryStyle: "plan" }, /bad boundaryStyle "plan"/],
  [{ soundings: true }, /bad soundings true: must be auto, on, off/],
  [{ safetyContour: "20" }, /bad safetyContour "20": must be a number/],
  [{ safetyContour: NaN }, /bad safetyContour NaN: must be a number/],
  [{ safety_contour: 20 }, /no setting "safety_contour": the settings are scheme, /],
  [{ textNames: "false" }, /bad textNames "false": must be a boolean/],
  [{ dateView: "2026-12-25" }, /bad dateView "2026-12-25": must be a day of the calendar as YYYYMMDD, today, or empty/],
  [{ dateView: "202612259" }, /bad dateView "202612259"/],
  [{ dateView: 20261225 }, /bad dateView 20261225/],
  ...["20260229", "19000229", "20261301", "20260431", "20261200", "00000000"].map((dateView) => [{ dateView }, /bad dateView/]),
  [{ constructor: 1 }, /no setting "constructor"/],
]) assert.throws(() => engine.encodeMariner(settings), error);
assert.throws(() => engine.symbologyPng("symbol", "BOYCAN01", { scheme: "nigth" }), /bad scheme "nigth"/);
assert.equal(top, before);

// The density of the screen goes to device_scale, byte 128 of tile57_mariner, and the
// settings stay as they are. With neither, the engine uses its defaults.
let sentPng = null;
known.tile57_chart_png = (chart, lon, lat, zoom, w, h, m) => { sentPng = m; return 0; };
known.tile57_compose_png = (compose, lon, lat, zoom, w, h, m) => { sentPng = m; return 0; };
engine.charts.add(7);
engine.composes.set(8, []);
const density = () => view().getFloat64(sentPng + 128, true);
engine.chartPng(7, 0, 0, 1, 8, 8);
assert.equal(sentPng, 0);
engine.chartPng(7, 0, 0, 1, 8, 8, undefined, 2);
assert.equal(density(), 2);
engine.composePng(8, 0, 0, 1, 8, 8, { safetyContour: 5 }, 1.5);
assert.deepEqual([density(), view().getFloat64(sentPng + 16, true)], [1.5, 5]);
engine.chartPng(7, 0, 0, 1, 8, 8, { safetyContour: 5 });
assert.equal(density(), 1);
for (const bad of [0, -1, 17, NaN, "2"])
  assert.throws(() => engine.chartPng(7, 0, 0, 1, 8, 8, undefined, bad), /bad pixelRatio/);

console.log("settings: ok");
