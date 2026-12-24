# Getting started

Here you make a chart ready for a map, look at it, and get one tile from it: first with the `tile57` program, then from C and from Zig. You need tile57 on your computer, and [Installation](installation.md) shows how to get it.

You work with one real chart, the harbor of Annapolis from NOAA. This gets it into the folder where you are:

```sh
curl -LO https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000
```

Your own chart works the same way. tile57 finds out from the file if it is an S-57 or an S-101 chart.

## Look at the chart first

Before you build anything, see what you have:

```sh
tile57 png US5MD1MC.000 --view -76.48,38.974,15 --size 1600x1200 -o chart.png
```

`--view` is the longitude, the latitude, and the zoom of the middle of the picture. Open `chart.png`, and you see the docks of the town and the buoys in front of them. The program draws it alone, with no browser and no GPU. With `pdf` in place of `png`, you get a page to print, with sharp lines at each size.

## Bake the chart one time

A chart file has the data of the chart, and says little about how it looks. The rules for that need time, too much for a map that moves under your finger. So tile57 reads the file one time, applies the rules of how a chart looks, and saves the result as tiles. We call this a bake:

```console
$ tile57 bake US5MD1MC.000 -o out
...
live structure -> out/
  1 per-chart directory(s) + partition.tpart (serve z 0..16)
```

Three files are in the folder `out` now:

```text
out/
  US5MD1MC/US5MD1MC.pmtiles        the archive: all tiles of this chart
  US5MD1MC/US5MD1MC.pmtiles.sha    the hash of the archive
  partition.tpart                  which chart has which part of the ground
```

The last file is for charts that overlap, such as a harbor in detail and the coast around it.

You can look at the archive in the terminal. The arrow keys move the chart, `+` and `-` zoom, and `q` ends it:

```sh
tile57 ascii out/US5MD1MC/US5MD1MC.pmtiles --view -76.48,38.974,14 --ansi --tui
```

> [!NOTE]
> Each chart keeps its own archive, and there is no big file with all of them. When an office publishes a new edition of one chart, you bake that one chart again, and the others stay as they are.

## Get a tile

A map on a screen is made of square tiles, and it asks for them by zoom, column, and row. This is the tile of the harbor at zoom 14:

```console
$ tile57 compose-tile out 14 4711 6263 -o tile.mlt
...
served z14/4711/6263: 116363 bytes (raw MLT, owned=true) in 8.364 ms
```

tile57 makes this tile when you ask for it, from all charts in `out` that touch it. `owned=true` says that a chart has this place. The format is [MapLibre Tiles](https://github.com/maplibre/maplibre-tile-spec) (MLT), which MapLibre GL JS reads from version 5.12 on.

`tile57 png` takes the folder too, and draws all charts in it as one map:

```sh
tile57 png out --view -76.48,38.974,15 --size 1600x1200 -o library.png
```

## Give the tiles their colors

A color in a tile is only a name, such as the name of shallow water. The real colors come from a table, so one bake is enough for day, dusk, and night. The colors, the symbols, and the style for MapLibre are files of their own:

```sh
tile57 assets -o assets          # color tables, line styles, symbols, patterns
tile57 sprite-mln -o assets      # the symbols as MapLibre wants them
tile57 style --scheme day -o style.json
```

[Serve tiles to a web map](guides/web-map.md) puts all of this on a page. One thing to know before you do it by hand: `tile57 style` does not write `"encoding": "mlt"` into the source of the style. You add it, or the map stays empty.

## Bake all your charts

Offices give out their charts as an ENC_ROOT, a folder with many charts. Give that folder to `tile57 bake` in place of the one file:

```sh
tile57 bake ENC_ROOT -o out
```

Beside a chart `.000` you often find files with the endings `.001`, `.002`, and so on. They are its updates: a buoy that moved, or a new wreck. tile57 applies them by itself, in their order. When one is missing, the chart stays at the update before it, and `tile57_enc_report` names the one that did not go in. An old chart looks just like a new one, so show this to the person who uses your map.

To see what is in a chart or an archive, ask it:

```sh
tile57 cells US5MD1MC.000                    # name, scale, edition, bounds
tile57 cell US5MD1MC.000                     # what is in the chart, and how much of it
tile57 inspect out/US5MD1MC/US5MD1MC.pmtiles # the zooms, and the number of tiles
```

[The CLI](cli.md) lists all commands, and the [reference](https://beetlebug.org/tile57/reference/) gives each option.

## Get the tile from C

Your app does not need to start a program for each tile. The library is one header, [`tile57.h`](https://github.com/beetlebugorg/tile57/blob/main/include/tile57.h), and one file to link, `libtile57.a`. This program opens your folder `out` and gets the tile from above:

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

It prints `111645 bytes of MLT`, a little less than the command line. The C function makes the tile ready for a map style: a line with small symbols on it, such as the border of an anchorage, becomes plain lines and points, because a style cannot place these symbols itself.

A tile can be empty for two reasons, and the difference is important on a chart. `owned` tells you which one it is: a chart covers this place and has nothing to draw there, or no chart covers it.

`tile57_compose_tree` opens each archive in the folder and closes them again for you. If you want to open the charts yourself, use `tile57_chart_open` and `tile57_compose_open`. The compositor then only borrows your charts, so close it before you close them.

[C API](c-api.md) has all the rest: pictures, PDF, and what is at a position.

## Get the tile from Zig

[Installation](installation.md#use-the-zig-package) shows how to add tile57 to your build. Then you import the module `tile57`:

```zig
const std = @import("std");
const tile57 = @import("tile57");

pub fn main() !void {
    // tile57 needs an allocator and a std.Io. The C ABI uses std.heap.c_allocator.
    const gpa = std.heap.c_allocator;
    var threaded: std.Io.Threaded = .init(gpa, .{});
    defer threaded.deinit();
    const io = threaded.io();

    // A compositor over the archives. The content of partition.tpart saves the
    // work to find out again which chart has which part of the ground.
    const paths = [_][]const u8{"out/US5MD1MC/US5MD1MC.pmtiles"};
    const partition = try std.Io.Dir.cwd().readFileAlloc(io, "out/partition.tpart", gpa, .unlimited);
    defer gpa.free(partition);
    const src = (try tile57.compose.ComposeSource.openFiles(io, gpa, &paths, partition)) orelse return;
    defer src.deinit();

    // One tile.
    const result = try src.tile(gpa, 14, 4711, 6263);
    if (result.tile) |tile| {
        defer gpa.free(tile);
        std.debug.print("{d} bytes of MLT\n", .{tile.len});
    }

    // One composed view as a PNG, with the S-52 display defaults.
    var settings = tile57.render.resolve.Settings{};
    const png = try tile57.compose.renderView(src, -76.48, 38.974, 13.5, 1600, 1200, .day, &settings, .png, null);
    defer tile57.freeBytes(png);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = "view.png", .data = png });
}
```

The end of the example draws a picture of the same place into `view.png`. [Zig API](zig-api.md) has the bake, the readers of the raw charts, and the style.

[Architecture](architecture.md) shows what happens between the chart file and the tile.
