// The pattern of a place with no chart: node bindings/js/test/no-data.mjs
// It moves with the chart in a pan, and stays where it is in a zoom.
import assert from "node:assert/strict";
import { GpuRenderer, lonLatToWorld, worldToLonLat } from "../gpu-renderer.mjs";

const W = 1200, H = 800, CELL = 64, scale = (z) => 256 * 2 ** z;
function renderer() {
  const r = new GpuRenderer();
  r.noData = { width: CELL, height: CELL };
  r.device = { queue: { writeBuffer: (b, at, f) => { r.phase = [f[28], f[29]]; } } };
  const pass = { setPipeline() {}, setBindGroup() {}, draw: (n) => assert.equal(n, 3) };
  r.at = (lon, lat, zoom, rot = 0) => { r.drawGround(pass, { lon, lat, zoom, rot }, scale(zoom), W, H); return r.phase; };
  return r;
}
// The way from phase A to phase B, at most half a cell on each axis
const step = (a, b) => a.map((v, i) => { const d = (((b[i] - v) % CELL) + CELL) % CELL; return d > CELL / 2 ? d - CELL : d; });
const near = (got, want, why) => got.forEach((v, i) => assert.ok(Math.abs(v - want[i]) < 0.01, `${why}: ${got}, not ${want}`));

const r = renderer(), [x, y] = lonLatToWorld(-70.41, 41.67);
const first = r.at(-70.41, 41.67, 10);
// 10 px to the east and 6 px to the south: the ground moves 10 px left and 6 px up
let [lon, lat] = worldToLonLat(x + 10 / scale(10), y + 6 / scale(10));
const panned = r.at(lon, lat, 10);
near(step(first, panned), [-10, -6], "a pan");
near(step(panned, r.at(lon, lat, 10.01)), [0, 0], "a zoom");
near(step(panned, r.at(lon, lat, 12)), [0, 0], "a far zoom");

// A turned view turns the way of the pan too.
const t = renderer(), before = t.at(-70.41, 41.67, 10, Math.PI / 2);
[lon, lat] = worldToLonLat(x + 10 / scale(10), y);
near(step(before, t.at(lon, lat, 10, Math.PI / 2)), [0, -10], "a pan of a turned view");

// Over the 180th meridian the pattern makes no jump.
const d = renderer(), west = d.at(179.9999, 0, 10);
near(step(west, d.at(-179.9999, 0, 10)), [-0.0002 / 360 * scale(10), 0], "the 180th meridian");
console.log("no-data: ok");
