// The tests of chart-store.mjs, with an engine of a few lines in place of the
// worker: node bindings/js/demo/chart-store-test.mjs
import assert from "node:assert/strict";
globalThis.innerWidth = 800; globalThis.innerHeight = 600;
const { ChartStore } = await import("./chart-store.mjs");
const { cam } = await import("./camera.mjs");
const { lacking } = await import("./report.mjs");

const good = { looked: true, complete: true, cancelled: false, missingRecords: 0, unused: [] };
const lacks = (cancelled) => lacking({ complete: true, charts: [{ name: "US5X", source: { ...good, cancelled } }], lost: [] });

/** A store with charts of one degree at the longitudes of `charts`:
 * {name: [longitude of the west side, withdrawn]}. */
async function storeOf(charts, options) {
  const open = new Map();
  let last = 0;
  const engine = {
    failures: 0,
    async rpc(op, args) {
      if (op === "openChartBytes") { open.set(++last, args.bytes[0] === 1); return { handle: last }; }
      if (op === "composeOpen") {
        if (engine.failures > 0) { engine.failures--; throw new Error("out of wasm memory"); }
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
  await assert.rejects(look(store, 5, 6), /out of wasm memory/);
  assert.ok((await look(store, 1, 9)).compose, "the view of before has its set again");
  engine.failures = 1;
  await assert.rejects(look(store, 5, 6), /out of wasm memory/);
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
console.log("chart-store-test: ok");
