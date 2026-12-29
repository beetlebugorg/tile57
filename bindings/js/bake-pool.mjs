// A pool of engine workers for parallel cell bakes. One wasm instance is
// single-threaded, so parallel baking means N instances - each pool slot runs
// its own engine-worker.mjs with its own engine and file tree. A cell bake is
// pure (cell bytes in, archive bytes out), so the slots share nothing; chart
// handles, the compositor, and rendering stay on the page's PRIMARY engine
// worker.
//
// The pool is sized for a batch and closed after it: the linear memory of an
// engine never shrinks, and one big chart can take it to hundreds of
// megabytes. A new engine takes a few hundred ms, so a slot that has grown past
// SLOT_BYTES, or that stopped in an error, gets a new one.
//
// usage:
//   const pool = new BakePool(workerUrl, wasmUrl, 4);
//   const archive = await pool.bake("US5BDRAB", files); // {name, bytes}[]
//   pool.close();

import { makeRpc } from "./worker-rpc.mjs";

const SLOT_BYTES = 256 * 1024 * 1024;

/** Run `work(rpc)` on an engine of its own that is gone after it. The big
 * pictures of the symbols need this: made in the page's own engine, they leave
 * hundreds of megabytes there that no chart uses. */
export async function withEngine(workerUrl, wasmUrl, work) {
  const w = new Worker(workerUrl, { type: "module" });
  try {
    const rpc = makeRpc(w);
    await rpc("init", { wasmUrl });
    return await work(rpc);
  } finally {
    w.terminate();
  }
}

export class BakePool {
  constructor(workerUrl, wasmUrl, size) {
    this.urls = [workerUrl, wasmUrl];
    this.slots = [];
    this.idle = [];
    this.waiters = [];
    for (let i = 0; i < size; i++) {
      const slot = this.start({});
      this.slots.push(slot);
      this.idle.push(slot);
    }
  }

  /** Put a new engine into `slot`. */
  start(slot) {
    const [workerUrl, wasmUrl] = this.urls;
    slot.w?.terminate();
    slot.w = new Worker(workerUrl, { type: "module" });
    slot.rpc = makeRpc(slot.w);
    // init in flight now; the first bake on the slot awaits it.
    slot.ready = slot.rpc("init", { wasmUrl });
    slot.ready.catch(() => {}); // the bake that waits for it gets the error
    return slot;
  }

  acquire() {
    if (this.idle.length) return Promise.resolve(this.idle.pop());
    return new Promise((r) => this.waiters.push(r));
  }
  release(slot) {
    const waiter = this.waiters.shift();
    if (waiter) waiter(slot);
    else this.idle.push(slot);
  }

  /** Bake one cell on the next free slot: `files` are the cell's .000 plus
   * its update and text files ({name, bytes}; the bytes transfer out). Returns
   * the archive bytes, or null when the cell produced nothing. */
  async bake(stem, files) {
    const slot = await this.acquire();
    let bytes = Infinity; // after an error
    try {
      await slot.ready;
      for (const f of files)
        await slot.rpc("addFile", { path: `drops/${stem}/${f.name}`, bytes: f.bytes }, [f.bytes.buffer]);
      const res = await slot.rpc("bakeCell", { path: `/enc/drops/${stem}/${stem}.000` });
      await slot.rpc("remove", { path: `drops/${stem}` });
      bytes = await slot.rpc("memory");
      return res;
    } finally {
      if (bytes > SLOT_BYTES && this.slots.length) this.start(slot);
      this.release(slot);
    }
  }

  close() {
    for (const s of this.slots) s.w.terminate();
    this.slots = [];
    this.idle = [];
  }
}
