// A browser can take the GPU away from a page: the driver starts again, the
// memory is short, or a phone keeps the page in the background. Each picture
// after that is blank. So the renderer is made again on the same canvas.

const TRIES = 3, WITHIN = 60000;

/** Resolves when the page is on the screen: a hidden page may get no GPU. */
const shown = () => new Promise((done) => {
  if (!document.hidden) return done();
  document.addEventListener("visibilitychange", function look() {
    if (document.hidden) return;
    document.removeEventListener("visibilitychange", look);
    done();
  });
});

/** Watches the device of `renderer`. After a loss `create()` makes a new one
 * for `onNew(renderer)`. When that fails, or the GPU goes more than TRIES
 * times in a minute, `onGone(why)` is called and the watch ends. */
export function keepGpu(renderer, { create, onNew, onGone, whenShown = shown, now = () => performance.now() }) {
  const losses = [];
  const watch = async (r) => {
    const { message } = await r.device.lost;
    console.warn("GPU lost:", message);
    await whenShown();
    losses.push(now());
    if (losses.filter((t) => now() - t < WITHIN).length > TRIES) return onGone("the browser takes the GPU away again and again");
    let next;
    try {
      next = await create();
    } catch (e) {
      return onGone(e.message);
    }
    onNew(next);
    return watch(next);
  };
  return watch(renderer);
}
