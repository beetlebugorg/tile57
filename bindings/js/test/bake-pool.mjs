// The tests of bake-pool.mjs, with workers of a few lines in place of the
// engine: node bindings/js/test/bake-pool.mjs
import assert from "node:assert/strict";
const { BakePool, withEngine } = await import("../bake-pool.mjs");

const MB = 1024 * 1024;
let workers = [];
let starts = true; // false: the engine's file does not load
globalThis.Worker = class {
  constructor() { this.alive = true; this.bytes = 40 * MB; this.files = new Set(); this.onError = []; workers.push(this); }
  addEventListener(type, f) { if (type === "error") this.onError.push(f); }
  terminate() { this.alive = false; }
  postMessage({ id, op, args }) {
    setTimeout(() => {
      if (!this.alive) return;
      if (!starts) return this.onError.forEach((f) => f({ message: "no such file" }));
      const say = (result) => this.onmessage({ data: { id, ok: true, result } });
      if (op === "addFile") this.files.add(args.path);
      if (op === "remove") this.files.clear();
      if (op === "memory") return say(this.bytes);
      if (op !== "bakeCell") return say(undefined);
      if (args.path.includes("BAD")) return this.onmessage({ data: { id, ok: false, error: "unreachable" } });
      if (args.path.includes("BIG")) this.bytes = 700 * MB;
      say({ archive: args.path });
    });
  }
};
const file = (name) => [{ name: `${name}.000`, bytes: new Uint8Array(1) }];
const alive = () => workers.filter((w) => w.alive);

// A small chart leaves the engine as it is, and none of its files. After a big
// one, a new engine gives the memory back.
{
  const pool = new BakePool("w", "e", 1);
  assert.ok((await pool.bake("A", file("A"))).archive);
  assert.equal(workers.length, 1);
  assert.equal(workers[0].files.size, 0);
  assert.ok((await pool.bake("BIG", file("BIG"))).archive);
  assert.equal(workers.length, 2, "a new engine after the big chart");
  assert.deepEqual(alive().map((w) => w.bytes / MB), [40]);
  // The engine stopped at a chart: the next one has a new engine.
  await assert.rejects(pool.bake("BAD", file("BAD")), /unreachable/);
  assert.equal(workers.length, 3);
  assert.ok((await pool.bake("B", file("B"))).archive);
  pool.close();
  assert.equal(alive().length, 0);
}
// A pool that closes during a bake starts no engine after it.
{
  workers = [];
  const pool = new BakePool("w", "e", 2);
  const bake = pool.bake("BIG", file("BIG"));
  await new Promise((r) => setTimeout(r));
  pool.close();
  await Promise.race([bake.catch(() => {}), new Promise((r) => setTimeout(r, 50))]);
  assert.deepEqual([workers.length, alive().length], [2, 0]);
}
// The engine of one piece of work ends with it, also after an error.
{
  workers = [];
  assert.equal(await withEngine("w", "e", async (ask) => { await ask("x"); return 7; }), 7);
  await assert.rejects(withEngine("w", "e", async () => { throw new Error("no"); }), /no/);
  assert.deepEqual([workers.length, alive().length], [2, 0]);
  starts = false;
  await assert.rejects(withEngine("w", "e", async () => 1), /engine worker failed: no such file/);
  assert.equal(alive().length, 0);
}
console.log("bake-pool: ok");
