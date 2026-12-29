// The tests of report.mjs: node bindings/js/demo/report-test.mjs
import assert from "node:assert/strict";
import { lacking, lackingCharts, lacksLine, lacksParts, shortList } from "./report.mjs";

const report = (source, complete = source?.complete) => ({ complete, charts: [{ name: "US5X", source }], lost: [] });
const good = { looked: true, complete: true, cancelled: false, missingRecords: 0, unused: [] };

assert.equal(lacking(report(good)), "");
// An earlier update in a re-issued base is no fault.
assert.equal(lacking(report({ ...good, unused: [{ file: "US5X.001", reason: "in_base", text: "in the base" }] })), "");
assert.equal(lacking(report({ ...good, complete: false, unused: [
  { file: "US5X.001", reason: "in_base", text: "in the base" },
  { file: "US5X.002", reason: "missing", text: "the update is missing" }] })), "US5X.002: the update is missing");
assert.equal(lacking(report({ ...good, cancelled: true })), "the producer withdrew the chart");
assert.equal(lacking(report({ ...good, complete: false, missingRecords: 3 })), "the file is cut: 3 records are missing");
// No path is silent: an old archive, no search for updates, and a report
// that is not complete for a reason that this code does not know.
for (const r of [undefined, null, { complete: false, charts: [], lost: [] }, report(null, false)])
  assert.equal(lacking(r), "the archive does not say which updates are in it");
assert.equal(lacking(report({ ...good, looked: false, complete: false })), "nothing looked for its updates");
assert.equal(lacking(report({ ...good, complete: false })), "the chart is not complete");
assert.equal(lacking(report(good, false)), "the chart is not complete");

assert.deepEqual(lackingCharts([
  { name: "A", info: { lacks: "" } }, { name: "B", info: { lacks: "x" } }, { name: "C", info: {} }]),
["B: x", "C: the archive does not say which updates are in it"]);
assert.equal(shortList(["a", "b", "c"]), "a; b (+1 more)");
assert.equal(shortList(["a"]), "a");

// A withdrawn chart often has a new one with another name: the page says where
// to look, with a link when all of them are NOAA's.
const gone = (...withdrawn) => ({ gray: false, withdrawn, broken: [], left: 0 });
assert.deepEqual(lacksParts(gone("US2EC03M")), ["An old chart here is withdrawn.", { noaa: "Look for a new one at NOAA." }]);
assert.equal(lacksLine(gone("US2EC03M", "US4CN22M")), "2 old charts here are withdrawn. Look for new ones at NOAA.");
assert.deepEqual(lacksParts(gone("US2EC03M", "GB4X0000")), ["2 old charts here are withdrawn.", "Look for new ones."]);
assert.deepEqual(lacksParts(gone()), []);
console.log("report-test: ok");
