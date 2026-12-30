# WebAssembly

The [live demo](https://beetlebug.org/tile57/demo/) is the browser demo of this page. Drop a NOAA ENC zip file on it: the page bakes and renders the charts.

The full engine builds to one wasm module:

```sh
zig build wasm-engine
```

The build writes `zig-out/bin/tile57-engine.wasm`. The module has the full [C API](c-api.md): bake, chart, compose, style, and raster. It also has the S-101 portrayal rules and catalogue, and the label fonts. A JavaScript host can bake charts and get tiles in the client, with no server. For your first picture with Node.js, begin with [Use the bindings](guides/bindings.md#javascript).

## The host contract

- **Target.** The target is `wasm32-wasi`. The module imports only functions of `wasi_snapshot_preview1`. In Node.js, the module `node:wasi` gives them. In a browser, `bindings/js/wasi-shim.mjs` gives them: a shim with no dependencies and a file tree in memory for the source charts.
- **Reactor model.** The module has no `_start`. Call the export `_initialize` one time after the instantiation, then call the exports `tile57_*`.
- **Exception handling.** libtess2, and Lua in a build that has it, keep their error paths of `setjmp` and `longjmp` through the exception handling instructions of wasm. The engine that runs the module must implement the proposal for exception handling. The current browsers and Node.js do.
- **Input buffers.** Two exports of the wasm build move bytes into the module. `tile57_wasm_alloc(len)` gives an offset in linear memory. The host writes the input bytes there, and gives the offset to a call `tile57_*`. `tile57_wasm_free(ptr)` frees it. The outputs of the engine use `tile57_free`, as on other hosts.

## Differences from a native host

- The engine has one thread. A call with a `workers` count runs in series.
- An open by path copies the file into linear memory, because wasm has no mmap. A browser host with a large chart library opens the archives with `tile57_chart_open_bytes`, and controls the memory itself.
- SQLite (raster charts) builds for one thread (`SQLITE_THREADSAFE=0`).

## The JavaScript package

`bindings/js` is the JavaScript package of the engine, with the name `tile57`. Its main export is the full engine:

- `tile57.mjs` wraps the exports that a browser host needs: the allocation in linear memory, the C strings, the output parameters, and the decode of `tile57_error`.
- `createEngine` in `index.mjs` starts an engine in a browser or in Node.js.
- The modules of the worker, the bake pool, the GPU renderer, and the chart library are the parts of the demo.
- The subpath `tile57/style` has the engine of the style only.

## Smoke test

`bindings/js/engine-smoke.mjs` runs the real pipeline under the WASI host of Node.js. It bakes S-57 charts, opens the archives from bytes, composes them, gets a vector tile, and renders a PNG view:

```sh
zig build wasm-engine
node bindings/js/engine-smoke.mjs ENC_ROOT US5BDRAB/US5BDRAB.000 US5BDRBB/US5BDRBB.000 --png out.png
```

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

A page that shows the demo can name the place where its sample charts begin: `?at=LATITUDE,LONGITUDE,ZOOM`, such as `?at=38.970,-76.470,13` for Annapolis. Without it, all sample charts are in the view. The sample charts are there for one visit and are not saved, so the next visit has the ones that the page offers then. Charts that you drop in stay in your browser. Before the demo loads the sample charts, it shows NOAA's user agreement and waits for "I agree", once on each device. Charts of your own ask nothing. The text is `USERAGREEMENT.TXT` from the package of the charts. Put it beside `sample.zip`: without it the demo offers no sample.

On a phone the chart has the whole screen. Two fingers zoom, and one button opens the settings: there are also the colors for the night and **Open a chart** for a file from the phone. The settings and the report of an object come up from below, so the chart stays in sight.

The demo runs the engine in a Web Worker (`engine-worker.mjs`). A bake uses the CPU for seconds, and the worker keeps the map and the loader live. The page sends one call of the engine in each RPC message. It lists a dropped zip file, then extracts and bakes the charts one at a time, so the loader shows the progress of each chart.

A batch bakes in parallel. One wasm instance has one thread, so the page starts a small pool of more engine workers (`bake-pool.mjs`). The size of the pool comes from the cores of the machine, and `?workers=N` sets it. A phone has one, because it closes a page that takes too much memory. The main engine worker keeps the charts, the compositor, and the render. A worker of the pool only turns the bytes of a chart into the bytes of an archive, and closes at the end of the batch. The memory of an engine never shrinks, so a worker that a big chart has filled makes place for a new one. The pictures of the symbols and letters come from a worker of their own for the same reason.

The baked archives stay in the browser. Each chart goes into the origin private file system when its bake ends (`chart-library.mjs`, with a file of metadata). A new load of the page lists the library and does not bake again. The trash control clears the library. The engine keeps in memory only the charts of the current view. Each new scene selects the charts whose bounds touch the view at a correct compilation scale, opens them from the library, and composes them. The engine closes the charts that it used least recently when their count is more than a small limit (`?open=N`, default 128). When a view needs more charts than that, the demo first opens the charts that fill the screen, and then the ones with more detail. When the memory is full, it takes half as many. A place with no chart has the pattern of S-52 for it, and the readout has a line with the reason.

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
