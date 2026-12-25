# Getting started

You draw a chart, ask it a question, and bake it into tiles for your map or your app. Each step takes some seconds. First [install tile57](installation.md).

## Get a chart

Make an empty folder, and get the sample chart into it. It is the harbor of Annapolis at 1:12,000, from NOAA:

```sh have=bindings/go/testdata/US5MD1MC.000
mkdir annapolis && cd annapolis
curl -LO https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000
```

Run all commands of this page in this folder. Your own S-57 or S-101 chart works the same way, as tile57 finds the format from the file.

## Draw the chart

```sh run
tile57 png US5MD1MC.000 --view -76.48,38.974,15 --size 1600x1200 -o chart.png
tile57 pdf US5MD1MC.000 --view -76.48,38.974,15 --size 1600x1200 -o chart.pdf
```

`--view` is the longitude, the latitude, and the zoom of the middle. The PDF has sharp lines at each size, for paper.

## Ask the chart a question

A chart is data, so it can answer. This command gives each light of the harbor, with its position, its color, and its period, as GeoJSON:

```sh run
tile57 features US5MD1MC.000 LIGHTS
```

`LIGHTS` is the name of the class in S-57. `BOYLAT` is a buoy at the side of a channel, and `WRECKS` is a wreck.

This one shows how a light becomes a symbol: what the file says, what the rules of the IHO answer, and what tile57 draws:

```sh run
tile57 explore US5MD1MC.000 --class LIGHTS
```

An app asks what is at a position with `tile57_compose_query`, for a click on the map. See the [C API](c-api.md).

## Bake a chart

A bake prepares the chart one time, so that each tile after it comes in milliseconds. Bake the chart to the folder `out`:

```console run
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

## Get a tile and a style

Get one tile of the baked charts:

```console run
$ tile57 compose-tile out 14 4711 6263 -o tile.mlt
...
served z14/4711/6263: 122385 bytes (raw MLT, owned=true) in 7.404 ms
```

Write the portrayal assets and a MapLibre style. The commands use the catalogue in the program:

```sh run
tile57 assets -o assets          # color tables, line styles, sprite, patterns
tile57 sprite-mln -o assets      # the MapLibre sprite sheet
tile57 style --scheme day -o style.json
```

Draw all charts of `out` as one picture:

```sh run
tile57 png out --view -76.48,38.974,15 --size 1600x1200 -o library.png
```

Look at the chart in the terminal. `--tui` opens a view that you pan and zoom with the keys:

```sh
tile57 ascii out/US5MD1MC/US5MD1MC.pmtiles --view -76.48,38.974,14 --ansi --tui
```

Look into the chart and the archive:

```sh run
tile57 cells US5MD1MC.000                    # name, scale, edition, bounds
tile57 cell US5MD1MC.000                     # a summary of an S-57 chart
tile57 inspect out/US5MD1MC/US5MD1MC.pmtiles # zoom range and tile counts
tile57 version
```

[The CLI](cli.md) lists the commands, and the [reference](https://beetlebug.org/tile57/reference/) gives each option.

> [!NOTE]
> A bake encodes [MapLibre Tiles](https://github.com/maplibre/maplibre-tile-spec) (MLT) by default. MapLibre GL JS 5.12 and later decodes MLT. `tile57_style_template` sets the option `encoding` of the source from its `tile_encoding` argument. `tile57 style` does not set it: add `"encoding": "mlt"` to the source of its output ([Serve tiles to a web map](guides/web-map.md)). The engine can also encode Mapbox Vector Tiles for a client with no MLT decoder.

The tiles have S-52 color tokens, not RGB values. The portrayal assets resolve the tokens, so one set of tiles renders in each palette.

## Get a tile from C

The header `tile57.h` and the library `libtile57.a` are in the archive of the release. This program opens the folder of the bake, and gets one tile. Save it as `tile.c`:

```c title="tile.c"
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

Build it, with `TILE57` as the folder of the unpacked archive, and run it beside `out`:

```sh run
cc tile.c -I$TILE57/include $TILE57/lib/libtile57.a -lm -lpthread -o tile
./tile
```

It prints a size, such as `122179 bytes of MLT`. That is not the size of the tile of `compose-tile`: the library places the symbols along each complex line, and the command gives the tile as it is stored. With the `.deb`, both files are where the compiler looks already: `cc tile.c -ltile57 -lm -lpthread -o tile`.

`tile57_compose_tree` opens each archive below the folder, and the compositor owns them. To open the charts one at a time, use `tile57_chart_open` on each archive and `tile57_compose_open` on the charts. That compositor borrows the charts, so close it before the charts.

The chart and the compositor give the same outputs. `tile57_chart_png` renders one chart alone, and `tile57_compose_png` renders the composed set. `tile57_chart_tile` gives the stored tiles of one chart with no change, for a host that has its own compositor. The functions `tile57_enc_*` read raw S-57 data with no handle: the list of charts, and the features. [C API](c-api.md) gives the full API.

## Get a tile from Zig

Add tile57 to your project ([Installation](installation.md#use-the-zig-package)). This program gets the same tile, and writes a picture of the harbor. Run it beside `out`:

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
    if (result.tile) |bytes| {
        defer gpa.free(bytes);
        std.debug.print("{d} bytes of MLT\n", .{bytes.len});
    }

    // One composed view as a PNG, with the S-52 display defaults.
    var settings = tile57.render.resolve.Settings{};
    const png = try tile57.compose.renderView(src, -76.48, 38.974, 13.5, 1600, 1200, .day, &settings, .png, null);
    defer tile57.freeBytes(png);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = "zig.png", .data = png });
}
```

`ComposeSource.openFiles` maps each archive into memory. The same package has the bake (`tile57.bake`), the raw S-57 readers (`Chart.openPath`, then `chartsJson` and `featuresJson`), and the style builders. [Zig API](zig-api.md) gives the full API.

## An ENC_ROOT and its updates

An ENC_ROOT is a folder of many charts. Each chart can have sequential updates: `.001`, `.002`, and after. `Chart.openPath` (Zig) and `tile57_enc_charts` (C) read a full ENC_ROOT in one call, and apply the updates of each chart. When an update is missing or does not apply, the chart stays at the update before it. `Chart.report` and `tile57_enc_report` name each such update, and `tile57_chart_report` does so for a baked archive. `tile57 bake` and `tile57_bake_tree` turn it into the archives that the compositor reads.

[Architecture](architecture.md) explains the parts of the engine.
