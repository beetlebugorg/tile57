# Use the bindings

You write Go, JavaScript, or Tcl, and you want a chart in your program. This page gets you there: you build the engine one time, run a small program, and have a picture of the harbor of Annapolis. You need no C.

| Binding | Folder | How it reaches the engine |
|---|---|---|
| Go | `bindings/go` | cgo, with the static library `libtile57.a`. |
| JavaScript | `bindings/js` | The full engine as WebAssembly (`tile57-engine.wasm`), in a browser or in Node.js. |
| Tcl | `bindings/tcl` | The commands `tile57::` for the [ztcl](https://beetlebug.org/ztcl/) interpreter, in Zig. |

Each binding has the same model as the C API: bake, open, compose, render, and pick. No binding is in a package registry, so each one starts from a checkout of tile57.

## Get tile57 and a chart

You need Git and Zig 0.17.1 ([Installation](../installation.md#build-from-source)). Go to an empty folder, and get the source:

```sh
git clone https://github.com/beetlebugorg/tile57.git
git -C tile57 submodule update --init --recursive
```

The second command gets the portrayal catalogue, which the build needs. A chart is in the checkout already: `tile57/bindings/go/testdata/US5MD1MC.000`, the harbor of Annapolis at 1:12,000, from NOAA.

Stay in this folder. Each command below starts here, and finds the checkout in `tile57/`. Go to the part for your language.

The three programs do the same. They print the name and the scale of the chart, draw it by day and by night, and ask what is at a buoy. Each one writes `day.png` and `night.png`, and the pictures of the three have the same bytes. The pictures have no soundings: [the last section](#see-the-depths-and-compare-with-the-command-line) turns them on.

## Go

You also need Go 1.23 or later, and a C compiler for cgo, such as `gcc` or `clang`.

### Build the library

```sh
(cd tile57 && zig build lib)
```

It took 3 minutes and 7 seconds on a machine with 4 cores (Xeon, 2.1 GHz, 2026-12-25), and a build with no change ends at once. The library is `tile57/zig-out/lib/libtile57.a` (`tile57.lib` on Windows). `zig build` with no `lib` also builds the `tile57` program, and took 7 minutes there.

### Draw the chart

A program of your own is a Go module with a `replace` line that names the checkout. The package has no release tag, and cgo finds the library by its place in the checkout. Make a module with the example [`first-chart`](https://github.com/beetlebugorg/tile57/blob/main/bindings/go/examples/first-chart/main.go) as its program:

```sh
mkdir chartdemo
cp tile57/bindings/go/examples/first-chart/main.go chartdemo/
cd chartdemo
go mod init example.com/chartdemo
go mod edit -require github.com/beetlebugorg/tile57/bindings/go@v0.0.0 \
    -replace github.com/beetlebugorg/tile57/bindings/go=../tile57/bindings/go
```

```console
$ go run . ../tile57/bindings/go/testdata/US5MD1MC.000 2>/dev/null
US5MD1MC 1:12000
wrote day.png
wrote night.png
BOYLAT {"BOYSHP":"2","CATLAM":"1","COLOUR":"4","OBJNAM":"Lake Ogleton Buoy 7","SORDAT":"20030527","SORIND":"US,US,reprt,5thCGD,LNM 21/03","STATUS":"8","SCAMIN":"29999"}
```

The engine writes progress lines to standard error, and `2>/dev/null` hides them. Remove it when something goes wrong: the reason is there too.

The main steps of the program:

```go
archive, err := tile57.BakeChart(path)    // the source chart to an archive
chart, err := tile57.OpenBytes(archive)   // open the archive
defer chart.Close()                       // give the memory back

m := tile57.MarinerDefaults()
m.Scheme = tile57.SchemeNight
png, err := chart.PNG(-76.48, 38.974, 15, 800, 600, m)

found, err := chart.Query(-76.4725278, 38.9471111, 16, nil)
```

`Open` and `OpenBytes` take a baked archive. A source chart (`.000`) is an error there, and the text says to bake it first.

### Compose a folder of charts

`BakeTree` bakes each chart of a folder, and `OpenComposeTree` opens the result as one map. Put a chart in a folder `enc/`:

```sh
mkdir -p enc/US5MD1MC
cp ../tile57/bindings/go/testdata/US5MD1MC.000 enc/US5MD1MC/
```

This program is another `main.go`:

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

```console
$ go run . 2>/dev/null
0.0.0-dev
US5MD1MC 12000
baked 1 charts
tile 14/4711/6263: 122179 bytes, owned true
wrote view.png
```

The size of the tile changes a little with each version of tile57.

The package has these groups of functions:

| Group | Functions |
|---|---|
| Bake | `BakeChart`, `BakeTree`, `BakeAssets` |
| Open | `Open`, `OpenBytes`, `OpenCompose`, `OpenComposeTree`, `OpenComposeCharts` |
| Tiles | `(*Source).Info`, `(*ComposeSource).Tile`, `(*ComposeSource).Meta` |
| Render | `PNG`, `Surface`, `TileSurface`, `Query` on `*Source` and `*ComposeSource` |
| Style | `Style`, `StyleTemplate`, `BuildStyle`, `StyleDiff`, `MarinerDefaults` |
| Inspect | `Charts`, `Features`, `CatalogEntries`, `PMTilesMetadata` |

A `*ComposeSource` has a lock, so many goroutines can call it. The calls of one compositor run one at a time.

## JavaScript

The JavaScript binding runs the full engine as WebAssembly, with a WASI host in JavaScript and a file tree in memory. The same module runs in a browser and in Node.js. The [live demo](https://beetlebug.org/tile57/demo/) uses it.

You also need Node.js. We ran this page with Node.js 22.

### Build the engine

```sh
(cd tile57 && zig build wasm-engine -Doptimize=small)
```

This took one minute on a machine with 4 cores (Xeon, 2.1 GHz, 2026-12-25). The build writes `tile57/zig-out/bin/tile57-engine.wasm`.

### Draw the chart

Run the example [`first-chart.mjs`](https://github.com/beetlebugorg/tile57/blob/main/bindings/js/examples/first-chart.mjs):

```console
$ node tile57/bindings/js/examples/first-chart.mjs tile57/bindings/go/testdata/US5MD1MC.000 2>/dev/null
US5MD1MC 1:12000
wrote day.png
wrote night.png
BOYLAT {"BOYSHP":"2","CATLAM":"1","COLOUR":"4","OBJNAM":"Lake Ogleton Buoy 7","SORDAT":"20030527","SORIND":"US,US,reprt,5thCGD,LNM 21/03","STATUS":"8","SCAMIN":"29999"}
```

A program of your own, `mine.mjs` in the same folder, imports the binding from the checkout. The package is not on npm:

```js
import { readFileSync, writeFileSync } from "node:fs";
import { createEngine } from "./tile57/bindings/js/index.mjs";

const { engine, fs } = await createEngine("tile57/zig-out/bin/tile57-engine.wasm");

// The engine sees no file of the disk. Its file tree is in memory, below /enc.
fs.add("US5MD1MC.000", readFileSync("tile57/bindings/go/testdata/US5MD1MC.000"));
const archive = engine.bakeChartBytes("/enc/US5MD1MC.000");
const chart = engine.chartOpenBytes(archive);

const m = engine.marinerDefaults();
m.scheme = "dusk";
writeFileSync("dusk.png", engine.chartPng(chart, -76.48, 38.974, 15, 800, 600, m));
engine.chartClose(chart);
```

A chart is a number here, and not an object. A call with a chart after its `chartClose` is an error.

The class `Tile57` (`bindings/js/tile57.mjs`) has the methods. It does not have each call of the C API: there is no PDF and no list of the features of a source chart, for example. The other modules of the package are for a browser application:

| Module | Description |
|---|---|
| `engine-worker.mjs` | The engine in a Web Worker, so that a long bake does not stop the page. |
| `bake-pool.mjs` | Bakes of many charts across a pool of workers. |
| `chart-library.mjs` | Keeps the baked archives in the private file system of the browser (OPFS). |
| `gpu-renderer.mjs` | Draws the GPU scenes of the engine with WebGPU. |
| `style.js` | A small module that makes MapLibre styles from the mariner settings, for a page that draws with MapLibre. |

## Tcl

The Tcl binding is Zig code for the ztcl interpreter, so `tclsh` cannot load it. A program must have the interpreter and the binding in it, and no program of tile57 runs a script of your own with `tile57::` yet. So the example has a small one, `tile57-tcl`, which you build one time. After that, you write only Tcl.

### Build the program

```sh
(cd tile57/bindings/tcl/examples/first-chart && zig build)
```

This took 54 seconds on a machine with 4 cores (Xeon, 2.1 GHz, 2026-12-25). The first build also gets ztcl. It is a Debug build, which is quick to make and slow to run: the script below took 5 seconds. Add `--release=safe` to the build for a program that you use often.

Zig gets the source of ztcl from GitHub with its own Git client. Behind a proxy that client can fail with "unable to discover remote git server capabilities": build it one time on a network with no proxy.

### Draw the chart

Run the example [`first-chart.tcl`](https://github.com/beetlebugorg/tile57/blob/main/bindings/tcl/examples/first-chart/first-chart.tcl):

```console
$ cp tile57/bindings/tcl/examples/first-chart/first-chart.tcl .
$ tile57/bindings/tcl/examples/first-chart/zig-out/bin/tile57-tcl first-chart.tcl tile57/bindings/go/testdata/US5MD1MC.000 2>/dev/null
US5MD1MC 1:12000
wrote day.png
wrote night.png
BOYLAT BOYSHP 2 CATLAM 1 COLOUR 4 OBJNAM {Lake Ogleton Buoy 7} SCAMIN 29999 SORDAT 20030527 SORIND {US,US,reprt,5thCGD,LNM 21/03} STATUS 8
```

The main steps of the script:

```tcl
set chart [tile57::chart open -bytes [tile57::bake chart $path]]
set png [$chart png -at {-76.48 38.974} -zoom 15 -size {800 600} -mariner {scheme night}]
set found [$chart query -at {-76.4725278 38.9471111} -zoom 16]
$chart close
```

A chart is a command. `tile57::chart open PATH` also opens a source chart (`.000`) with no bake, and then the chart has the methods of its features, such as `$chart features BOYLAT`. Its picture differs from the picture of the archive in small details. The top of `bindings/tcl/src/tile57.tcl` lists each command, and [Zig API](../zig-api.md) is the page for a program in Zig.

An error has the code `{TILE57 KIND}`, so a script can `try ... trap {TILE57 OPEN}`.

## See the depths, and compare with the command line

Your picture has no soundings. They are in the display category Other, which is off in the defaults of each binding. The `tile57` program has it on. Turn on the soundings alone:

| Binding | Setting |
|---|---|
| Go | `m.Soundings = tile57.SoundingsShow` |
| JavaScript | `m.soundings = "on"` |
| Tcl | `-mariner {show_soundings 1}` |

To get the picture of the bindings from the command line, bake first, and turn Other off:

```sh
tile57 bake US5MD1MC.000 -o out
tile57 png out --view -76.48,38.974,15 --size 800x600 --no-other -o day.png
```

This file has the same bytes as the `day.png` of the bindings. With the source chart in place of `out`, the command draws the chart with no bake, and some edges and symbols differ by a pixel.

[Portrayal and display settings](../concepts/portrayal.md) explains the categories, and [Serve tiles to a web map](web-map.md) uses the Go binding in an HTTP server. [WebAssembly](../wasm.md) gives the details of the host.
