# WebAssembly

The full engine runs in a browser: a page can bake charts, make tiles, and draw them, with no server and no upload. The [live demo](https://beetlebug.org/tile57/demo/) is a chartplotter that works in this way. This page starts with the smallest page that draws a chart, and then explains the parts.

For a program in Node.js, read [Use the bindings](guides/bindings.md#javascript).

## Build the engine

The engine is one file, `tile57-engine.wasm`. Build it in a checkout, with Zig 0.17.1:

```sh
git clone https://github.com/beetlebugorg/tile57.git
cd tile57
zig build wasm-engine -Doptimize=small
```

The build can take some minutes. It writes `zig-out/bin/tile57-engine.wasm`, about 6.6 MB. A build with no `-Doptimize=small` is more than three times larger and not faster in the demo.

## The smallest page

In an empty folder, copy the engine and its modules from the checkout, and download the sample chart:

```sh
cp /path/to/tile57/bindings/js/*.mjs .
cp /path/to/tile57/zig-out/bin/tile57-engine.wasm .
curl -fsSLO https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000
```

`index.html`:

```html
<!doctype html>
<meta charset="utf-8">
<title>tile57 in a page</title>
<p id="status">Loading the engine...</p>
<img id="view" width="800" height="600" alt="">
<script type="module">
  import { createEngine } from "./index.mjs";

  const status = document.getElementById("status");
  const { engine, fs } = await createEngine("tile57-engine.wasm");

  // Any .000 file: from a fetch, a file input, or a drop on the page.
  const reply = await fetch("US5MD1MC.000");
  fs.add("US5MD1MC/US5MD1MC.000", new Uint8Array(await reply.arrayBuffer()));

  const archive = engine.bakeChartBytes("/enc/US5MD1MC/US5MD1MC.000");
  const chart = engine.chartOpenBytes(archive);
  const png = engine.chartPng(chart, -76.48, 38.974, 15, 800, 600);

  document.getElementById("view").src =
    URL.createObjectURL(new Blob([png], { type: "image/png" }));
  status.textContent = `tile57 ${engine.version()}: ${archive.length} bytes of archive`;
</script>
```

A page that you open as a file cannot load modules, so start a server:

```sh
python3 -m http.server 8000
```

Open `http://localhost:8000/`:

![The page: one line of text and the harbor of Annapolis](img/wasm-page.webp)

- `createEngine` loads the module and gives the engine and `fs`, a file tree in memory. `fs.add("US5MD1MC/US5MD1MC.000", bytes)` puts a file below `/enc`. Add the update files `.001` and after in the same folder.
- `bakeChartBytes` gives the archive of the chart. To keep it, write it to the storage of the browser: a page that starts from an archive does not bake.
- `chartPng` has the arguments longitude, latitude, zoom, width, height, and the optional display settings of `engine.marinerDefaults()`.

The bake runs for some seconds, and the page does not react during that time. A real page runs the engine in a worker: `engine-worker.mjs` does this, and [the demo](#the-browser-demo) uses it.

## When it does not work

| Fault | Fix |
|---|---|
| `Incorrect response MIME type. Expected 'application/wasm'` | The server sends `.wasm` files with another type. Set the type, or give the bytes: `createEngine(new Uint8Array(await (await fetch(url)).arrayBuffer()))`. |
| `CompileError` when the module loads | The browser does not have the exception handling of WebAssembly. Use a current version. |
| `Failed to fetch dynamically imported module`, or an error with `file://` | The page was opened as a file. Use the server. |
| `bake_chart_bytes: status ...` | The file is not a chart, or its path is not below `/enc`. The console has the reason. |

## The host contract

- **Target.** The target is `wasm32-wasi`. The module imports only functions of `wasi_snapshot_preview1`. In Node.js, the module `node:wasi` gives them. In a browser, `bindings/js/wasi-shim.mjs` gives them: a shim with no dependencies and a file tree in memory for the source charts.
- **Reactor model.** The module has no `_start`. Call the export `_initialize` one time after the instantiation, then call the exports `tile57_*`.
- **Exception handling.** Lua and libtess2 keep their error paths of `setjmp` and `longjmp` through the exception handling instructions of wasm. The engine that runs the module must implement the proposal for exception handling. The current browsers and Node.js do.
- **Input buffers.** Two exports of the wasm build move bytes into the module. `tile57_wasm_alloc(len)` gives an offset in linear memory. The host writes the input bytes there, and gives the offset to a call `tile57_*`. `tile57_wasm_free(ptr)` frees it. The outputs of the engine use `tile57_free`, as on other hosts.

## Differences from a native host

- The engine has one thread. A call with a `workers` count runs in series.
- An open by path copies the file into linear memory, because wasm has no mmap. A browser host with a large chart library opens the archives with `tile57_chart_open_bytes`, and controls the memory itself.
- SQLite (raster charts) builds for one thread (`SQLITE_THREADSAFE=0`).

## The JavaScript package

[`bindings/js`](https://github.com/beetlebugorg/tile57/tree/main/bindings/js) has the modules. `tile57.mjs` has one method for each call of the C API, so the [API reference](https://beetlebug.org/tile57/reference/c-bake/) also describes the JavaScript calls. The [README](https://github.com/beetlebugorg/tile57/blob/main/bindings/js/README.md) lists the modules. The package is not on npm: copy the modules or use a path.

## WebGPU

`bindings/js/gpu-renderer.mjs` renders the GPU scenes of the engine (`tile57_*_gpu_scene`) with WebGPU. Its WGSL is a port of the reference shaders in `shaders/`, with the same layouts of vertices, quads, and uniforms. Keep the two the same. The engine groups the ranges (`tile57_gpu_batch`), and the renderer uploads the buffers one time for each scene. A pan or a zoom draws again from the uniforms alone, so the view stays live between two builds of the scene.

## The browser demo

`bindings/js/demo.html` is a full chartplotter in one page. The docs show it as the live demo: the docs workflow builds the engine and copies the app, and the plugin `docs/fm/tile57.tcl` puts it in a frame. Drop S-57 charts on it: `.000` files with their update files, or a `.zip` of an exchange set from the [ENC downloads of NOAA](https://charts.noaa.gov/ENCs/ENCs.shtml). The charts stay in the page. The bake and the render run in the browser.

| Action | Control |
|---|---|
| Pan | Drag. A fast release continues the motion. |
| Zoom | The mouse wheel, `+` and `-`, or a double click to zoom in. |
| Rotate | Shift and drag, or turn two fingers. The compass sets north up again. |
| Pan with keys | The arrow keys. |

The demo builds scenes larger than the viewport (`?margin=K`). A pan, a zoom, or a turn shows chart from the current scene while a sharper scene loads. The demo renders with WebGPU where the browser has it, and uses PNG views where it does not. `?png=1` forces the PNG views, and the HUD gives the reason for the change. WebGPU needs a secure context: `https://`, or `localhost` for a local server.

The demo runs the engine in a Web Worker (`engine-worker.mjs`). A bake uses the CPU for seconds, and the worker keeps the map and the loader live. The page sends one call of the engine in each RPC message. It lists a dropped zip file, then extracts and bakes the charts one at a time, so the loader shows the progress of each chart.

A batch bakes in parallel. One wasm instance has one thread, so the page starts a small pool of more engine workers (`bake-pool.mjs`). The size of the pool comes from the cores of the machine, and `?workers=N` sets it. The main engine worker keeps the charts, the compositor, and the render. A worker of the pool only turns the bytes of a chart into the bytes of an archive, and closes at the end of the batch.

The baked archives stay in the browser. Each chart goes into the origin private file system when its bake ends (`chart-library.mjs`, with a file of metadata). A new load of the page lists the library and does not bake again. The trash control clears the library. The engine keeps in memory only the charts of the current view. Each new scene selects the charts whose bounds touch the view at a correct compilation scale, opens them from the library, and composes them. The engine closes the charts that it used least recently when their count is more than a small limit (`?open=N`, default 64).

To serve the demo from a build, put the page, the `.mjs` modules, and the engine in one folder:

```sh
zig build wasm-engine
mkdir demo && cd demo
ln -s ../bindings/js/{demo.html,demo,tile57.mjs,wasi-shim.mjs,gpu-renderer.mjs,engine-worker.mjs,worker-rpc.mjs,bake-pool.mjs,chart-library.mjs} .
ln -s ../zig-out/bin/tile57-engine.wasm .
python3 -m http.server 8080
```

Then open `http://localhost:8080/demo.html`, and drop charts on it.

## The style module

`zig build wasm` builds a separate style engine that is much smaller (`style-engine.wasm`). It has only `tile57_style_build`, which turns the S-52 mariner settings into a MapLibre `style.json`, and no WASI dependency. A web client that renders baked tiles itself needs only this module.
