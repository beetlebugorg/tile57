// The tests of keep-gpu.mjs, with devices that go when the test says so:
// node bindings/js/demo/keep-gpu-test.mjs
import assert from "node:assert/strict";
import { keepGpu } from "./keep-gpu.mjs";

console.warn = () => {};
const renderer = () => {
  const r = { device: {} };
  r.device.lost = new Promise((done) => { r.lose = () => done({ message: "test" }); });
  return r;
};
const soon = () => new Promise((done) => setTimeout(done, 0));

/** Loses the GPU at each of `times` and gives what the page was told. */
async function run(times, create = async () => renderer()) {
  let last = renderer(), clock = 0;
  const told = [];
  keepGpu(last, {
    create, whenShown: async () => {}, now: () => clock,
    onNew: (r) => { assert.notEqual(r, last); last = r; told.push("new"); },
    onGone: (why) => told.push(why),
  });
  for (const t of times) { clock = t; last.lose(); await soon(); }
  return told;
}

// Each loss gives a new renderer, also the second and the third.
assert.deepEqual(await run([0, 1000, 2000]), ["new", "new", "new"]);
// Four in a minute: the page draws without the GPU from then on.
assert.deepEqual(await run([0, 1000, 2000, 3000]), ["new", "new", "new", "the browser takes the GPU away again and again"]);
// Four in a day are no reason for that.
assert.deepEqual(await run([0, 1e7, 2e7, 3e7]), ["new", "new", "new", "new"]);
// No GPU any more.
assert.deepEqual(await run([0], async () => { throw new Error("WebGPU: no adapter"); }), ["WebGPU: no adapter"]);
// A hidden page waits until it is on the screen.
{
  const r = renderer();
  let show, made = 0;
  keepGpu(r, { create: async () => { made++; return renderer(); }, onNew() {}, onGone() {}, whenShown: () => new Promise((done) => { show = done; }) });
  r.lose(); await soon();
  assert.equal(made, 0);
  show(); await soon();
  assert.equal(made, 1);
}
console.log("keep-gpu-test: ok");
