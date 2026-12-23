# tile57 — Go binding

The canonical Go (cgo) binding to **libtile57**, the native Zig chart engine in this
repo. It lives next to the engine (`bindings/go`, alongside `bindings/js`) so it
tracks the C ABI in [`include/tile57.h`](../../include/tile57.h) as that ABI evolves —
a host imports it and works in **Go only**, never touching cgo, the header, or the
Zig build.

## Requirements

- `CGO_ENABLED=1` and a C toolchain.
- The static library built once from the repo root:

  ```sh
  zig build            # produces zig-out/lib/libtile57.a (tile57.lib on Windows)
  ```

  The cgo directives in `tile57.go` link the library and include
  `../../include` relative to this package, so the library must exist before you
  `go build`/`go test` here.

## Use it from another module

Because the cgo paths are relative to this package's source, an importing module
points at a **local checkout** with a `replace` directive (cgo can't link a path
inside the module cache):

```go
// go.mod
require github.com/beetlebugorg/tile57/bindings/go v0.0.0
replace github.com/beetlebugorg/tile57/bindings/go => /path/to/chartplotter-native/bindings/go
```

```go
import tile57 "github.com/beetlebugorg/tile57/bindings/go"

// Bake an ENC_ROOT: each cell becomes its own PMTiles under <out>/tiles/, plus
// an ownership partition at <out>/partition.tpart.
n, err := tile57.BakeTree("/enc/ENC_ROOT", "/out", 4, nil)

// Open the compositor over the baked archives + partition, and serve tiles.
src, _ := tile57.OpenCompose([]string{"/out/tiles/US5MD1MC.pmtiles"}, "/out/partition.tpart")
defer src.Close()
body, owned, _ := src.Tile(13, 2359, 3139) // owned=false, body=nil => open ocean

// Or open one baked archive as a chart (bounds, scale, coverage, SCAMIN).
chart, _ := tile57.Open("/out/tiles/US5MD1MC.pmtiles")
defer chart.Close()
info := chart.Info()     // zoom range, bounds, embedded 1:N scale
scamin := chart.Scamin() // []uint32, ascending

// Raw S-57 reading is handle-free (cell inventory, feature extraction).
charts, _ := tile57.Charts("/enc/ENC_ROOT")
water, _ := tile57.Features("/enc/ENC_ROOT/US5MD1MC/US5MD1MC.000", "DEPARE", "DRGARE")

// Is each update in the charts? Source.Report says it for a baked archive.
report, _ := tile57.SourceReports("/enc/ENC_ROOT")
```

## Surface

- **Charts (a baked archive: metadata + query)** — `Open` (path, mmap'd),
  `OpenBytes`; `Source.Info`, `Meta`, `Scamin`, `Coverage`, `Close`.
- **S-57 source readers (handle-free)** — `Charts` (per-chart metadata of a .000 or
  ENC_ROOT), `Features` / `FeaturesReport` / `FeaturesBytes` (GeoJSON extraction), `CatalogEntries`
  (CATALOG.031 decode).
- **Bake** — `BakeChart` (one chart → PMTiles bytes), `BakeTree` (an ENC_ROOT → per-chart
  archives), `BakeAssets` (portrayal assets in memory).
- **Compose** — `OpenCompose` (paths; owns its charts) / `OpenComposeCharts`
  (borrows yours); `ComposeSource.Serve` (a tile, with an ownership flag), `Meta`,
  `SavePartition`, `Close`.
- **Style** — `ColortablesDefault`, `Style`, `BuildStyle`, `StyleDiff`,
  `MarinerDefaults`.

`libtile57` is not internally synchronized; every `Source` method is mutex-guarded,
so a `Source` is safe for concurrent use.

## Tests

```sh
zig build && go test ./...
```

The tests are self-contained: they use the S-101 PortrayalCatalogue vendored at
`../../vendor/` and a small ENC cell in `testdata/`.
