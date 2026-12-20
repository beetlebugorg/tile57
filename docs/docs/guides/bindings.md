# Use the bindings

The repository has two bindings over the C API, in `bindings/`:

| Binding | Folder | How it reaches the engine |
|---|---|---|
| Go | `bindings/go` | cgo, with the static library `libtile57.a`. |
| JavaScript | `bindings/js` | The full engine as WebAssembly (`tile57-engine.wasm`), in a browser or in Node.js. |

Each binding has the same model as the C API: bake, open, compose, render, and pick. The folders `bindings/shared` and `bindings/parity` have Zig code that the bindings share and a test that compares them.

## Go

The Go binding calls the C API through cgo. It has no dependency outside the standard library of Go.

### 1. Build the library

The package links `zig-out/lib/libtile57.a` of the checkout, so build it first. In a checkout of tile57:

```sh
git submodule update --init --recursive
zig build
```

### 2. Make a module

The package has no release tag. Point a `replace` line at the checkout:

```sh
mkdir chartdemo && cd chartdemo
go mod init example.com/chartdemo
go mod edit -require github.com/beetlebugorg/tile57/bindings/go@v0.0.0 \
    -replace github.com/beetlebugorg/tile57/bindings/go=/path/to/tile57/bindings/go
mkdir -p enc/US5MD1MC
cp /path/to/tile57/bindings/go/testdata/US5MD1MC.000 enc/US5MD1MC/
```

### 3. Write the program

`main.go`:

```go
package main

import (
	"fmt"
	"log"
	"os"

	tile57 "github.com/beetlebugorg/tile57/bindings/go"
)

func main() {
	fmt.Println(tile57.Version())

	charts, err := tile57.Charts("enc/US5MD1MC/US5MD1MC.000")
	if err != nil {
		log.Fatal(err)
	}
	fmt.Println(charts[0].Name, charts[0].Scale)

	n, err := tile57.BakeTree("enc", "baked", 2, nil)
	if err != nil {
		log.Fatal(err)
	}
	fmt.Println("baked", n, "charts")

	c, err := tile57.OpenComposeTree("baked")
	if err != nil {
		log.Fatal(err)
	}
	defer c.Close()

	tile, owned, err := c.Tile(14, 4711, 6263)
	if err != nil {
		log.Fatal(err)
	}
	fmt.Println("tile 14/4711/6263:", len(tile), "bytes, owned", owned)

	png, err := c.PNG(-76.48, 38.974, 15, 800, 600, tile57.MarinerDefaults())
	if err != nil {
		log.Fatal(err)
	}
	if err := os.WriteFile("view.png", png, 0o644); err != nil {
		log.Fatal(err)
	}
	fmt.Println("wrote view.png")
}
```

### 4. Run it

```console
$ go run . 2>/dev/null
0.0.0-dev
US5MD1MC 12000
baked 1 charts
tile 14/4711/6263: 102137 bytes, owned true
wrote view.png
```

The engine writes progress lines to standard error. The `2>/dev/null` hides them.

The package has these groups of functions:

| Group | Functions |
|---|---|
| Bake | `BakeChart`, `BakeTree`, `BakeAssets` |
| Open | `Open`, `OpenBytes`, `OpenCompose`, `OpenComposeTree`, `OpenComposeCharts` |
| Tiles | `(*Source).Info`, `(*ComposeSource).Tile`, `(*ComposeSource).Meta` |
| Render | `PNG`, `Surface`, `TileSurface`, `Query` on `*Source` and `*ComposeSource` |
| Style | `Style`, `StyleTemplate`, `BuildStyle`, `StyleDiff`, `MarinerDefaults` |
| Inspect | `Charts`, `Features`, `CatalogEntries`, `PMTilesMetadata` |

A `*ComposeSource` has a lock, so many goroutines can call it. The calls of one compositor run one at a time. [Serve tiles to a web map](web-map.md) uses the Go binding in an HTTP server.

## JavaScript

The JavaScript binding runs the full engine as WebAssembly, with a WASI host in JavaScript and a file tree in memory. The same module runs in a browser and in Node.js. The [live demo](https://beetlebug.org/tile57/demo/) uses it.

### 1. Build the engine

```sh
zig build wasm-engine -Doptimize=ReleaseSmall
```

The build writes `zig-out/bin/tile57-engine.wasm`.

### 2. Write the program

`bake.mjs`, for Node.js:

```js
import { readFileSync, writeFileSync } from "node:fs";
import { createEngine } from "/path/to/tile57/bindings/js/index.mjs";

const { engine, fs } = await createEngine(readFileSync("tile57-engine.wasm"));
console.log("tile57", engine.version());

// Put the chart in the in-memory file tree of the engine, under /enc.
fs.add("US5MD1MC/US5MD1MC.000", readFileSync("US5MD1MC.000"));

// Bake it to archive bytes, then open the archive.
const archive = engine.bakeChartBytes("/enc/US5MD1MC/US5MD1MC.000");
console.log("archive:", archive.length, "bytes");
const chart = engine.chartOpenBytes(archive);

// One view as a PNG, at dusk.
const m = engine.marinerDefaults();
m.scheme = "dusk";
const png = engine.chartPng(chart, -76.48, 38.974, 15, 800, 600, m);
writeFileSync("dusk.png", png);
console.log("dusk.png:", png.length, "bytes");

// The features under a point: the buoy Lake Ogleton Buoy 7.
for (const f of engine.pick({ chart, lon: -76.4725278, lat: 38.9471111, zoom: 16 })) {
  if (f.cls === "BOYLAT") console.log(f.cls, f.s57.OBJNAM);
}
engine.chartClose(chart);
```

### 3. Run it

```console
$ cp /path/to/tile57/zig-out/bin/tile57-engine.wasm .
$ node bake.mjs 2>/dev/null
tile57 0.0.0-dev
archive: 1407491 bytes
dusk.png: 169624 bytes
BOYLAT Lake Ogleton Buoy 7
```

The class `Tile57` (`bindings/js/tile57.mjs`) has one method for each call of the C API. The other modules of the package are for a browser application:

| Module | Description |
|---|---|
| `engine-worker.mjs` | The engine in a Web Worker, so that a long bake does not stop the page. |
| `bake-pool.mjs` | Bakes of many charts across a pool of workers. |
| `chart-library.mjs` | Keeps the baked archives in the private file system of the browser (OPFS). |
| `gpu-renderer.mjs` | Draws the GPU scenes of the engine with WebGPU. |
| `style.js` | A small module that makes MapLibre styles from the mariner settings, for a page that draws with MapLibre. |

[WebAssembly](../wasm.md) gives the details of the host.
