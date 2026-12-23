# Getting started

This page bakes a chart with the `tile57` program. Then it gets a composed tile from the CLI, from C, and from Zig. Do the steps of [Installation](installation.md) first.

The examples use the sample chart of the repository, `bindings/go/testdata/US5MD1MC.000`: the harbor of Annapolis at 1:12,000, from NOAA. Copy it to an empty folder, and run the commands in that folder. A native S-101 chart or an S-57 chart works the same way: the engine finds the format from the file.

## Bake a chart

Bake the chart to the folder `out`:

```console
$ tile57 bake US5MD1MC.000 -o out
...
live structure -> out/
  1 per-chart directory(s) + partition.tpart (serve z 0..16)
```

The bake writes one archive for each chart, and the ownership partition:

```text
out/
  US5MD1MC/US5MD1MC.pmtiles        the archive of the chart, at its compilation scale
  US5MD1MC/US5MD1MC.pmtiles.sha    the hash of the archive
  partition.tpart                  the ownership partition: the chart of each part of the ground
```

The metadata of each archive has the M_COVR coverage of its chart. There is no merged archive: the compositor makes each `(z, x, y)` tile from the charts that overlap, on demand. A new bake of one chart does not write the full ENC_ROOT again. To bake a full ENC_ROOT, give its folder in place of the chart.

## Use the CLI

Get one composed tile:

```console
$ tile57 compose-tile out 14 4711 6263 -o tile.mlt
...
served z14/4711/6263: 101882 bytes (raw MLT, owned=true) in 7.404 ms
```

Write the portrayal assets and a MapLibre style. The commands use the catalogue in the program:

```sh
tile57 assets -o assets          # color tables, line styles, sprite, patterns
tile57 sprite-mln -o assets      # the MapLibre sprite sheet
tile57 style --scheme day -o style.json
```

Render the chart, with no browser and no GPU:

```sh
tile57 png US5MD1MC.000 --view -76.48,38.974,15 --size 1600x1200 -o chart.png
tile57 pdf US5MD1MC.000 --view -76.48,38.974,15 --size 1600x1200 -o chart.pdf
tile57 png out --view -76.48,38.974,15 --size 1600x1200 -o library.png
```

The last command renders the composed view of all archives in `out`.

Inspect the chart and the archive:

```sh
tile57 cells US5MD1MC.000                    # name, scale, edition, bounds
tile57 cell US5MD1MC.000                     # a summary of an S-57 chart
tile57 inspect out/US5MD1MC/US5MD1MC.pmtiles # zoom range and tile counts
tile57 version
```

Show the chart in the terminal. `--tui` opens a view that you can pan and zoom with the keys:

```sh
tile57 ascii out/US5MD1MC/US5MD1MC.pmtiles --view -76.48,38.974,14 --ansi --tui
```

[The CLI](cli.md) lists the commands, and the [reference](https://beetlebug.org/tile57/reference/) gives each option.

> [!NOTE]
> A bake encodes [MapLibre Tiles](https://github.com/maplibre/maplibre-tile-spec) (MLT) by default. MapLibre GL JS 5.12 and later decodes MLT. `tile57_style_template` sets the option `encoding` of the source from its `tile_encoding` argument. `tile57 style` does not set it: add `"encoding": "mlt"` to the source of its output ([Serve tiles to a web map](guides/web-map.md)). The engine can also encode Mapbox Vector Tiles for a client with no MLT decoder.

The tiles have S-52 color tokens, not RGB values. The portrayal assets resolve the tokens, so one set of tiles renders in each palette.

## Get a tile from C

The C API is in [`include/tile57.h`](https://github.com/beetlebugorg/tile57/blob/main/include/tile57.h). Link the program with `libtile57.a`. This program opens the output folder of the bake as a compositor, and gets one tile:

```c
#include <stdio.h>
#include "tile57.h"

int main(void) {
    tile57_error err;
    tile57_compose *c = NULL;
    if (tile57_compose_tree("out", &c, NULL, &err) != TILE57_OK) {
        fprintf(stderr, "%s\n", err.message);
        return 1;
    }
    uint8_t *tile = NULL;
    size_t len = 0;
    bool owned = false;
    if (tile57_compose_tile(c, 14, 4711, 6263, &tile, &len, &owned, &err) != TILE57_OK) {
        fprintf(stderr, "%s\n", err.message);
    } else if (tile != NULL) {
        printf("%zu bytes of MLT\n", len);
        tile57_free(tile);
    } else if (owned) {
        printf("a chart owns this ground, and has no data here\n");
    } else {
        printf("no chart owns this ground\n");
    }
    tile57_compose_close(c);
    return 0;
}
```

`tile57_compose_tree` opens each archive below the folder, and the compositor owns them. To open the charts one at a time, use `tile57_chart_open` on each archive and `tile57_compose_open` on the charts. That compositor borrows the charts, so close it before the charts.

The chart and the compositor give the same outputs. `tile57_chart_png` renders one chart alone, and `tile57_compose_png` renders the composed set. `tile57_chart_tile` gives the stored tiles of one chart with no change, for a host that has its own compositor. The functions `tile57_enc_*` read raw S-57 data with no handle: the list of charts, and the features. [C API](c-api.md) gives the full API.

## Get a tile from Zig

Add tile57 as a dependency ([Installation](installation.md#use-the-zig-package)), and import the module `tile57`:

```zig
const std = @import("std");
const tile57 = @import("tile57");

pub fn main() !void {
    // tile57 needs an allocator and a std.Io. The C ABI uses std.heap.c_allocator.
    const gpa = std.heap.c_allocator;
    var threaded: std.Io.Threaded = .init(gpa, .{});
    defer threaded.deinit();
    const io = threaded.io();

    // A compositor over the archives, and one composed tile.
    const paths = [_][]const u8{"out/US5MD1MC/US5MD1MC.pmtiles"};
    var src = (try tile57.compose.ComposeSource.openFiles(io, gpa, &paths, "out/partition.tpart")).?;
    defer src.deinit();
    const result = try src.tile(gpa, 14, 4711, 6263);
    _ = result;

    // One composed view as a PNG, with the S-52 display defaults.
    var settings = tile57.render.resolve.Settings{};
    const png = try tile57.compose.renderView(src, -76.48, 38.974, 13.5, 1600, 1200, .day, &settings, .png, null);
    defer tile57.freeBytes(png);
}
```

`ComposeSource.openFiles` maps each archive into memory. The same package has the bake (`tile57.bake`), the raw S-57 readers (`Chart.openPath`, then `chartsJson` and `featuresJson`), and the style builders. [Zig API](zig-api.md) gives the full API.

## An ENC_ROOT and its updates

An ENC_ROOT is a folder of many charts. Each chart can have sequential updates: `.001`, `.002`, and after. `Chart.openPath` (Zig) and `tile57_enc_charts` (C) read a full ENC_ROOT in one call, and apply the updates of each chart. When an update is missing or does not apply, the chart stays at the update before it. `Chart.report` and `tile57_enc_report` name each such update, and `tile57_chart_report` does so for a baked archive. `tile57 bake` and `tile57_bake_tree` turn it into the archives that the compositor reads.

[Architecture](architecture.md) explains the parts of the engine.
