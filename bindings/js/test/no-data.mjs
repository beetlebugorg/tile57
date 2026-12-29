// The pattern of a place with no chart: node bindings/js/test/no-data.mjs
// It has the colors of the scheme from the first picture on, moves with the
// chart in a pan, and stays where it is in a zoom.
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
// The color of the ground, in the first picture of a scheme and after a change:
// a night view with a ground of the day dazzles.
{
  const TABLES = { DAY: "#93AEBB", DUSK: "#3E4C52", NIGHT: "#0A0F11" };
  const colortables = JSON.stringify({ tables: Object.fromEntries(Object.entries(TABLES).map(([k, NODTA]) => [k, { NODTA }])) });
  // A device that answers each call, and keeps the color of the last picture.
  let clear = null, drawn = null;
  const any = new Proxy(function () {}, {
    get: (_, name) => name === "then" ? undefined
      : name === "beginRenderPass" ? (d) => { clear = d.colorAttachments[0].clearValue; return any; }
      : name === "createTexture" ? () => ({ width: 26, height: 38, createView: any, destroy: any }) : any,
    apply: () => any,
  });
  globalThis.createImageBitmap = async (blob, ...crop) => { if (crop.length) drawn = await blob.text(); return { width: 26, height: 38, close() {} }; };
  for (const name of ["GPUShaderStage", "GPUBufferUsage", "GPUTextureUsage"]) globalThis[name] ??= {};
  Object.defineProperty(globalThis, "navigator", { configurable: true, value: { gpu: any } });
  const canvas = { width: 100, height: 100, getContext: () => any };
  const cell = (scheme) => ({ png: new TextEncoder().encode(scheme), x: 0, y: 0, width: 56, height: 80, drawWidth: 26, drawHeight: 38 });
  const png = new Uint8Array(1), assets = { layout: { vertex: 32, quad: 44, range: 24, uniforms: 128 }, spritePng: png, glyphPng: png, glyphBoldPng: png, glyphItalicPng: png, colortables };
  const cam = { lon: 0, lat: 0, zoom: 3, rot: 0 };
  const is = (scheme, when) => {
    const want = [1, 3, 5].map((i) => parseInt(TABLES[scheme.toUpperCase()].slice(i, i + 2), 16) / 255);
    const got = Array.isArray(clear) ? clear : [clear.r, clear.g, clear.b];
    assert.deepEqual(got.slice(0, 3), want, `${scheme}, ${when}`);
    assert.equal(drawn, scheme, `the pattern of ${scheme}, ${when}`);
  };
  for (const scheme of ["day", "dusk", "night"]) {
    const r = await GpuRenderer.create(canvas, 1, { ...assets, scheme, noData: cell(scheme) });
    r.draw(cam);
    is(scheme, "the first picture");
    for (const next of ["day", "dusk", "night"]) {
      await r.setScheme(next, png, cell(next));
      r.draw(cam);
      is(next, "after a change");
    }
  }
}
console.log("no-data: ok");
