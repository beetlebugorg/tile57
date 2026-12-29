// The tests of chart-store.mjs, with an engine of a few lines in place of the
// worker: node bindings/js/demo/chart-store-test.mjs
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
globalThis.innerWidth = 800; globalThis.innerHeight = 600;
const { ChartStore } = await import("./chart-store.mjs");
const { cam, panBy, pinchAt, turnNorth } = await import("./camera.mjs");
const { lacking, countLine, lacksLine } = await import("./report.mjs");

const good = { looked: true, complete: true, cancelled: false, missingRecords: 0, unused: [] };
const lacks = (cancelled) => lacking({ complete: true, charts: [{ name: "US5X", source: { ...good, cancelled } }], lost: [] });

/** A store with charts of one degree at the longitudes of `charts`:
 * {name: [longitude of the west side, withdrawn]}. */
async function storeOf(charts, options) {
  const open = new Map();
  let last = 0;
  const engine = {
    failures: 0,
    why: "the set does not open",
    async rpc(op, args) {
      if (op === "openChartBytes") { open.set(++last, args.bytes[0] === 1); return { handle: last }; }
      if (op === "composeOpen") {
        if (engine.failures > 0) { engine.failures--; throw new Error(engine.why); }
        assert.ok(args.handles.every((h) => open.has(h)), "a closed chart in a set");
        if (args.handles.every((h) => open.get(h))) throw new Error("each chart is cancelled");
        return ++last;
      }
      if (op === "closeChart") open.delete(args.handle);
      return undefined;
    },
  };
  const store = new ChartStore((op, args) => engine.rpc(op, args), options);
  for (const [name, [west, withdrawn]] of Object.entries(charts))
    await store.register(name, new Uint8Array([withdrawn ? 1 : 0]),
      { hasBounds: true, west, east: west + 1, south: 0, north: 1, nativeScale: 80000, lacks: lacks(withdrawn) });
  return { store, engine };
}
const look = (store, lon, zoom) => { Object.assign(cam, { lon, lat: 0.5, zoom, rot: 0 }); return store.ensureView(); };

// Out, in on a place with only withdrawn charts, and out again: the charts
// of the wide view come back.
{
  const { store } = await storeOf({ A: [0, false], B: [1, false], C: [20, true], D: [20, true] });
  const wide = await look(store, 1, 8);
  assert.ok(wide.compose, "the wide view has a set");
  assert.deepEqual(await look(store, 20.5, 11), { compose: 0, chart: 0 });
  assert.deepEqual(store.chartsInView().map((c) => c.name), ["C", "D"]);
  assert.ok((await look(store, 1, 8)).compose, "the charts of the wide view come back");
}
// An error while the set opens: the next look at the same view tries again.
{
  const { store, engine } = await storeOf({ A: [0, false], B: [1, false], E: [10, false] });
  assert.ok((await look(store, 1, 9)).compose);
  engine.failures = 1;
  await assert.rejects(look(store, 5, 6), /the set does not open/);
  assert.ok((await look(store, 1, 9)).compose, "the view of before has its set again");
  engine.failures = 1;
  await assert.rejects(look(store, 5, 6), /the set does not open/);
  assert.ok((await look(store, 5, 6)).compose, "the view that failed has its set");
}
// A withdrawn chart takes no place from a good one. Alone it is drawn, with
// the marks of the engine.
{
  const { store } = await storeOf({ C: [0, true], A: [0, false], B: [0, false] }, { maxOpen: 2 });
  await look(store, 0.5, 9);
  assert.deepEqual(store.selectCharts().map((c) => c.name), ["A", "B"]);
  const one = await storeOf({ C: [0, true] });
  assert.ok((await look(one.store, 0.5, 9)).chart);
}
// No gray where the library has a chart. The list has the name, the scale and
// the bounds of each chart of NOAA's package 02Region_ENCs.zip, as of
// 28 December 2026: south of 42 N it has no overview chart, so a wide view
// needs many detailed charts.
{
  const list = JSON.parse(readFileSync(new URL("./chart-store-test-charts.json", import.meta.url)));
  const store = new ChartStore(() => {});
  store.catalog = list.map(([name, nativeScale, west, south, east, north]) =>
    ({ name, info: { hasBounds: true, west, south, east, north, nativeScale, lacks: "" } }));
  // Inside the bounds by `dx` and `dy`: a strip of a few pixels is no gap here.
  const holds = ({ info: b }, lon, lat, dx = 0, dy = 0) =>
    b.west + dx < lon && lon < b.east - dx && b.south + dy < lat && lat < b.north - dy;
  let views = 0;
  const check = (lon, lat, zoom, w, h) => {
    Object.assign(globalThis, { innerWidth: w, innerHeight: h });
    Object.assign(cam, { lon, lat, zoom, rot: 0 });
    const drawn = store.selectCharts(), vb = store.viewBounds(1); // the screen
    const dx = (vb.east - vb.west) / 512, dy = (vb.north - vb.south) / 512;
    assert.ok(drawn.length <= store.maxOpen);
    for (let i = 0.5; i < 40; i++) for (let j = 0.5; j < 40; j++) {
      const x = vb.west + ((vb.east - vb.west) * i) / 40, y = vb.south + ((vb.north - vb.south) * j) / 40;
      if (!drawn.some((c) => holds(c, x, y)))
        assert.ok(!store.catalog.some((c) => holds(c, x, y, dx, dy)), `gray at ${y}, ${x} in the view ${lat}, ${lon}, zoom ${zoom}`);
    }
    views++;
  };
  check(-70.41, 41.67, 9.9, 1212, 563); // the whole of Cape Cod
  for (const [w, h] of [[1212, 563], [2560, 1300], [390, 700]])
    for (let zoom = 6; zoom <= 12; zoom++)
      for (let k = 0; k < store.catalog.length; k += 40) {
        const b = store.catalog[k].info;
        check((b.west + b.east) / 2, (b.south + b.north) / 2, zoom, w, h);
      }
  assert.ok(views > 200);
  Object.assign(globalThis, { innerWidth: 800, innerHeight: 600 });
}
// What the screen lacks, in words.
{
  const { store } = await storeOf({ A: [0, false], B: [1, false], C: [2, true] });
  const at = (lon, zoom) => { Object.assign(cam, { lon, lat: 0.5, zoom, rot: 0 }); return store.viewLacks(); };
  assert.deepEqual(at(0.5, 11), { gray: false, withdrawn: [], broken: [], left: 0 });
  assert.equal(lacksLine(at(0.5, 11)), "");
  assert.deepEqual(at(2.5, 11), { gray: true, withdrawn: ["C"], broken: [], left: 0 });
  assert.match(lacksLine(at(2.5, 11)), /no chart where.*An old chart here is withdrawn\. Look for a new one\.$/);
  assert.deepEqual(at(5, 11), { gray: true, withdrawn: [], broken: [], left: 0 });
  store.room = 1;
  assert.equal(at(1, 9).left, 1);
  assert.match(lacksLine(at(1, 9)), /Zoom in to see 1 more chart\./);
  assert.equal(countLine(store.catalog), "2 charts in the library, and 1 withdrawn");
}
// A chart that does not open: the others are drawn, and the page names it.
{
  const { store, engine } = await storeOf({ A: [0, false], B: [1, false], D: [2, false] });
  store.sessionStore.delete("B");
  const { compose } = await look(store, 1.5, 9);
  assert.ok(compose, "the other two charts are drawn");
  assert.deepEqual(store.viewLacks().broken, ["B"]);
  assert.match(lacksLine(store.viewLacks()), /B did not open/);
  await store.register("E", new Uint8Array([0]), { ...store.catalog[0].info, west: 3, east: 4 });
  const rpc = store.rpc;
  store.rpc = async (op, args) => { if (op === "openChartBytes") throw new Error("out of wasm memory"); return rpc(op, args); };
  await assert.rejects(look(store, 3.5, 11), /out of wasm memory/);
  store.rpc = rpc;
  assert.ok(!store.broken.has("E"), "a full memory is not the fault of the chart");
  assert.ok((await look(store, 3.5, 11)).chart);
}
// The memory is full: the view has the charts that fit, and the page says that
// there are more. The next view tries no larger set again.
{
  const wide = Object.fromEntries([...Array(20)].map((_, i) => [`C${i}`, [i % 4, false]]));
  const { store, engine } = await storeOf(wide);
  let open = 0;
  const rpc = store.rpc;
  store.rpc = async (op, args) => {
    if (op === "openChartBytes" && open >= 12) throw new Error("out of wasm memory");
    const got = await rpc(op, args);
    if (op === "openChartBytes") open++;
    if (op === "closeChart") open--;
    return got;
  };
  assert.ok((await look(store, 2, 8)).compose, "the charts that fit are drawn");
  assert.equal(store.openMap.size, 6);
  assert.equal(store.viewLacks().left, 14);
  for (const x of [0.5, 1.5, 2.5, 3.5]) {
    const drawn = store.selectCharts().map((c) => c.info);
    assert.ok(drawn.some((b) => b.west < x && x < b.east), `gray at ${x}`);
  }
  assert.equal(store.broken.size, 0);
  // A set that finds no memory goes the same way.
  Object.assign(engine, { failures: 1, why: "out of wasm memory" });
  store.composeKey = null;
  assert.ok((await look(store, 2, 8)).compose);
  assert.equal(store.openMap.size, 3);
}
// The engine stops at each chart: the page gives the error, and no chart is at
// fault. One chart that stops it is left out.
{
  const { store } = await storeOf({ A: [0, false], B: [1, false], D: [2, false], E: [3, false] });
  const rpc = store.rpc;
  store.rpc = async (op, args) => {
    if (op === "openChartBytes") throw new Error("unreachable");
    return rpc(op, args);
  };
  await assert.rejects(look(store, 2, 8), /unreachable/);
  assert.equal(store.broken.size, 0);
  store.rpc = async (op, args) => {
    if (op === "openChartBytes" && store.openMap.size === 1 && !store.broken.size) throw new Error("unreachable");
    return rpc(op, args);
  };
  assert.ok((await look(store, 2, 8)).compose);
  assert.equal(store.broken.size, 1);
}
// The old charts close before the new ones open.
{
  const { store } = await storeOf({ A: [0, false], B: [0, false], C: [20, false], D: [20, false] }, { maxOpen: 2 });
  let open = 0, most = 0;
  const rpc = store.rpc;
  store.rpc = (op, args) => {
    if (op === "openChartBytes") most = Math.max(most, ++open);
    if (op === "closeChart") open--;
    return rpc(op, args);
  };
  await look(store, 0.5, 9); await look(store, 20.5, 9); await look(store, 0.5, 9);
  assert.equal(most, 2);
}

// The way to north: with 60 pictures a second, from each side the short way
{
  const turn = (rot, ms = 420, meanwhile = () => {}) => {
    const seen = [], frames = [];
    let ends = 0, now = 0;
    cam.rot = rot;
    turnNorth(ms, () => seen.push(cam.rot), () => ends++, (f) => frames.push(f));
    while (frames.length) { frames.shift()(now += 1000 / 60); meanwhile(seen.length); }
    return { seen, ends };
  };
  for (const [rot, first] of [[1, 1], [-2, -2], [2 * Math.PI - 0.5, -0.5], [7, 7 - 2 * Math.PI]]) {
    const { seen, ends } = turn(rot);
    assert.ok(Math.abs(seen[0] - first) < 1e-9);
    assert.ok(seen.length > 20 && seen.length < 30, `${seen.length} pictures`);
    for (let i = 1; i < seen.length; i++) assert.ok(Math.abs(seen[i]) < Math.abs(seen[i - 1]));
    assert.equal(cam.rot, 0);
    assert.equal(ends, 1);
  }
  assert.deepEqual(turn(1, 0), { seen: [0], ends: 1 }); // a person who wants less motion
  assert.deepEqual(turn(0), { seen: [0], ends: 1 });
  // A pan goes on with the turn. A turn by hand ends it, and stays.
  assert.equal(turn(1, 420, () => panBy(3, 0)).ends, 1);
  // Two fingers that go down side by side, with the rounding error of the angle between them
  assert.equal(turn(Math.PI / 4, 420, (n) => { if (n === 2) pinchAt(400, 308, 0, 1.2e-16 + 1e-16); }).ends, 1);
  assert.equal(cam.rot, 0);
  assert.equal(turn(1, 420, (n) => { if (n === 5) cam.rot = 0.7; }).ends, 0);
  assert.equal(cam.rot, 0.7);
  cam.rot = 0;
}
console.log("chart-store-test: ok");
