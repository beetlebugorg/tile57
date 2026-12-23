# tile57 for JavaScript

This package is the full [tile57](https://beetlebug.org/tile57/) engine as WebAssembly, for the browser and Node.js. It bakes S-57 and S-101 charts, makes map tiles, and draws PNG pictures and WebGPU scenes, with no server and no native code. The [live demo](https://beetlebug.org/tile57/demo/) is a chartplotter made of these modules, and [`demo.html`](demo.html) is its source.

> [!WARNING]
> tile57 is not a certified navigation product. Do not use it to navigate.

## Start

The package is not on npm. Build the engine in a checkout, with Zig 0.17.1:

```sh
git clone https://github.com/beetlebugorg/tile57.git
cd tile57
zig build wasm-engine -Doptimize=small
```

In an empty folder, get the engine and a sample chart:

```sh
cp /path/to/tile57/zig-out/bin/tile57-engine.wasm .
curl -fsSLO https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000
```

`chart.mjs`:

```js
import { readFileSync, writeFileSync } from "node:fs";
import { createEngine } from "/path/to/tile57/bindings/js/index.mjs";

const { engine, fs } = await createEngine("tile57-engine.wasm");

// The engine reads files from its own file tree, below /enc.
fs.add("US5MD1MC/US5MD1MC.000", readFileSync("US5MD1MC.000"));
const chart = engine.chartOpenBytes(engine.bakeChartBytes("/enc/US5MD1MC/US5MD1MC.000"));

// The harbor of Annapolis: longitude, latitude, zoom, width, height.
writeFileSync("chart.png", engine.chartPng(chart, -76.48, 38.974, 15, 800, 600));
engine.chartClose(chart);
```

```sh
node chart.mjs
```

The program writes `chart.png`. [WebAssembly](https://beetlebug.org/tile57/wasm/) has the same program as a web page, and the contract between the module and its host. [Use the bindings](https://beetlebug.org/tile57/guides/bindings/#javascript) explains the calls.

## The modules

| Module | Description |
|---|---|
| `index.mjs` | `createEngine`, and the exports of the other modules. |
| `tile57.mjs` | The class `Tile57`, with one method for each call of the C API. |
| `wasi-shim.mjs` | The host of the module: WASI with a file tree in memory. |
| `engine-worker.mjs`, `worker-rpc.mjs` | The engine in a Web Worker. |
| `bake-pool.mjs` | Bakes of many charts in a pool of workers. |
| `chart-library.mjs` | Keeps the archives in the browser (OPFS). |
| `gpu-renderer.mjs` | Draws the GPU scenes of the engine with WebGPU. |
| `style.js` | The style engine alone. |

## The style engine alone

A page that draws tiles with MapLibre needs only the style. `style.js` makes it from the display settings. Its module `style-engine.wasm` is small, and it is in the repository.

`style-demo.mjs`:

```js
import { loadStyleEngine } from "/path/to/tile57/bindings/js/style.js";

const styles = await loadStyleEngine();
const style = styles.generateStyle({ scheme: "dusk", safety_contour: 5 });
console.log(style.version, style.layers.length > 100);
```

```console
$ node style-demo.mjs
8 true
```

[`style.d.ts`](style.d.ts) has each setting. The style has no address of your tiles. Set `style.sources.chart`, `style.sprite`, and `style.glyphs` before you give it to the map.

## Tests

In the checkout, after the build of the engine:

```sh
cd /path/to/tile57
node bindings/js/engine-smoke.mjs bindings/go/testdata US5MD1MC.000
```

## License

MIT, as the [repository](https://github.com/beetlebugorg/tile57/blob/main/LICENSE). The engine has the S-101 Portrayal Catalogue in it, with the copyright of the IHO.
