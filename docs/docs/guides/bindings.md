# Use the bindings

A Go or JavaScript program can use the full engine: bake charts, make map tiles, draw pictures, and find the features under a point. This page has one full program for each language, which draws the harbor of Annapolis:

![The harbor of Annapolis, drawn from the sample chart](../img/gen/annapolis-day.png)

| Binding | How it works | Use it for |
|---|---|---|
| [Go](#go) | cgo, with the static library `libtile57.a` | Servers and tools. |
| [JavaScript](#javascript) | The engine as WebAssembly | A browser, or Node.js with no native code. |

Both are in the repository of tile57, and neither is a published package. You build the engine one time in a checkout, and your program points to the checkout. The functions have the names of the C API, so the [API reference](https://beetlebug.org/tile57/reference/c-bake/) describes them too.

## Get the checkout

You need Git and Zig 0.17.1 ([Build from source](../installation.md#build-from-source)):

```sh
git clone https://github.com/beetlebugorg/tile57.git
```

In the commands below, `/path/to/tile57` is the full path of this folder. `pwd` prints it.

## Go

You need Go 1.22 or later and a C compiler, because cgo links the library.

### Build the library

In the checkout:

```sh
cd /path/to/tile57
zig build
```

The build writes `zig-out/lib/libtile57.a` (`tile57.lib` on Windows). The binding finds it in the checkout.

### Make a module

In an empty folder:

```sh
mkdir -p chartdemo/enc/US5MD1MC
cd chartdemo/enc/US5MD1MC
curl -fsSLO https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000
cd ../..
go mod init example.com/chartdemo
go mod edit -require github.com/beetlebugorg/tile57/bindings/go@v0.0.0 \
    -replace github.com/beetlebugorg/tile57/bindings/go=/path/to/tile57/bindings/go
```

The `replace` line gives the folder of the binding. Go cannot download the binding, because the library is not in the repository.

### Write the program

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
	fmt.Println("view.png:", len(png), "bytes")
}
```

### Run it

```console
$ go run . 2>/dev/null
0.0.0-dev
US5MD1MC 12000
baked 1 charts
tile 14/4711/6263: 114625 bytes, owned true
view.png: 299605 bytes
```

The engine writes progress lines to standard error, and `2>/dev/null` hides them. When a call fails, leave it out.

- `BakeTree` has the input folder, the output folder, the count of threads, and a progress function, which can be nil. A second run bakes only the charts that changed.
- `Tile` gives the tile and `owned`. An empty tile with `owned` false is a place where no chart is.
- `PNG` has the longitude, the latitude, the zoom, the width, the height, and the display settings.

### The functions

| Group | Functions |
|---|---|
| Bake | `BakeChart`, `BakeTree`, `BakeAssets` |
| Open | `Open`, `OpenBytes`, `OpenCompose`, `OpenComposeTree`, `OpenComposeCharts` |
| Tiles | `(*Source).Info`, `(*ComposeSource).Tile`, `(*ComposeSource).Meta` |
| Render | `PNG`, `Surface`, `TileSurface`, `Query` on `*Source` and `*ComposeSource` |
| Style | `Style`, `StyleTemplate`, `BuildStyle`, `StyleDiff`, `MarinerDefaults` |
| Inspect | `Charts`, `Features`, `CatalogEntries`, `PMTilesMetadata` |

A `*Source` and a `*ComposeSource` have a lock, so many goroutines can call one handle. Its calls run one at a time. Call `Close` when you are done. [Serve tiles to a web map](web-map.md) uses the binding in an HTTP server.

## JavaScript

### Build the engine

In the checkout:

```sh
cd /path/to/tile57
zig build wasm-engine -Doptimize=small
```

The build writes `zig-out/bin/tile57-engine.wasm`, about 6.6 MB. It can take some minutes.

### Write the program

This program is for Node.js 22 or later. [WebAssembly](../wasm.md) has the same program as a web page.

`bake.mjs`:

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

### Run it

In the folder of `bake.mjs`:

```console
$ cp /path/to/tile57/zig-out/bin/tile57-engine.wasm .
$ curl -fsSLO https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000
$ node bake.mjs 2>/dev/null
tile57 0.0.0-dev
archive: 1567720 bytes
dusk.png: 172169 bytes
BOYLAT Lake Ogleton Buoy 7
```

- The engine cannot see the files of the disk. `fs.add` copies a file into its own file tree, below `/enc`.
- A chart, an archive, and a compositor are numbers. JavaScript does not free them: call `chartClose` and `composeClose`.
- `pick` gives the features under a point. `cls` is the S-57 class, and `s57` has the attributes.

### The modules

| Module | Description |
|---|---|
| `engine-worker.mjs` | The engine in a Web Worker, so that a long bake does not stop the page. |
| `bake-pool.mjs` | Bakes of many charts across a pool of workers. |
| `chart-library.mjs` | Keeps the baked archives in the private file system of the browser (OPFS). |
| `gpu-renderer.mjs` | Draws the GPU scenes of the engine with WebGPU. |
| `style.js` | A small module that makes MapLibre styles from the mariner settings, for a page that draws with MapLibre. |

## When it does not work

| Fault | Fix |
|---|---|
| Go: `cannot find -ltile57`, or `libtile57.a: No such file` | Run `zig build` in the checkout. |
| Go: `build constraints exclude all Go files`, or `undefined: tile57.Version` | cgo is off. Install a C compiler, and set `CGO_ENABLED=1`. |
| Go: `module github.com/beetlebugorg/tile57/bindings/go: ... not found` | The `replace` line is missing, or its path is wrong. It ends in `/bindings/go`. |
| Node.js: `Cannot find module '/path/to/tile57/...'` | Write the path of your checkout in the `import` line. |
| Node.js: `ENOENT: no such file or directory, open 'tile57-engine.wasm'` | Copy the engine to the folder where you run `node`. |
