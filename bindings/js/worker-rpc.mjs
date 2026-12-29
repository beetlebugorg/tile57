// Promise RPC over a Worker running engine-worker.mjs: {id, op, args} out,
// {id, ok, result | error} back. One shared helper so the page's primary
// engine and the bake pool speak the same protocol. A worker that does not
// start, or that dies, fails each call that waits for it.
export function makeRpc(worker) {
  const inflight = new Map();
  let nextId = 0;
  worker.onmessage = (e) => {
    const { id, ok, result, error } = e.data;
    const p = inflight.get(id);
    inflight.delete(id);
    if (ok) p.resolve(result);
    else p.reject(new Error(error));
  };
  worker.addEventListener?.("error", (e) => {
    for (const p of inflight.values()) p.reject(new Error(`engine worker failed: ${e.message ?? "it did not start"}`));
    inflight.clear();
  });
  return (op, args, transfer = []) =>
    new Promise((resolve, reject) => {
      const id = nextId++;
      inflight.set(id, { resolve, reject });
      worker.postMessage({ id, op, args }, transfer);
    });
}
