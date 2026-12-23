# Use the Zig API

tile57 is a Zig package. A program that uses it is one binary with the whole engine: it bakes charts, makes map tiles, and draws pictures. This page builds such a program, which draws this picture, and then gives the rules that each function follows.

![The harbor of Annapolis, drawn from the sample chart](img/gen/annapolis-day.png)

You need Zig 0.17. The [API reference](https://beetlebug.org/tile57/reference/c-bake/) has each function, with the tab Zig for the Zig form.

## Make a project

In an empty folder:

```sh
zig init -m
zig fetch --save https://github.com/beetlebugorg/tile57/archive/refs/tags/v0.4.0.tar.gz
```

`zig init -m` writes `build.zig` and `build.zig.zon`. `zig fetch --save` adds tile57 to `build.zig.zon`.

Replace the build script with this one, which gives tile57 to the program as a module:

`build.zig`:

```zig
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const tile57 = b.dependency("tile57", .{ .target = target, .optimize = optimize });

    const exe = b.addExecutable(.{
        .name = "chart",
        .root_module = b.createModule(.{
            .root_source_file = b.path("main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    exe.root_module.addImport("tile57", tile57.module("tile57"));
    b.installArtifact(exe);

    const run = b.addRunArtifact(exe);
    run.setCwd(b.path("."));
    b.step("run", "Run the program").dependOn(&run.step);
}
```

Download the sample chart into a folder `enc`:

```sh
mkdir enc
cd enc
curl -fsSLO https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000
cd ..
```

## Write the program

`main.zig`:

```zig
const std = @import("std");
const tile57 = @import("tile57");

pub fn main() !void {
    // tile57 needs an allocator and a std.Io. Make them one time.
    const gpa = std.heap.c_allocator;
    var threaded: std.Io.Threaded = .init(gpa, .{});
    defer threaded.deinit();
    const io = threaded.io();

    // Bake each chart below enc/ to an archive below charts/, with 2 threads.
    const baked = try tile57.bake.tree(io, "enc", "charts", null, 2, null, null, null);
    std.debug.print("baked {d} chart(s)\n", .{baked});

    // Open the archives as one map. null: no chart has coverage.
    const paths = [_][]const u8{"charts/US5MD1MC.pmtiles"};
    const map = (try tile57.compose.ComposeSource.openFiles(io, gpa, &paths, null)) orelse
        return error.NoCoverage;
    defer map.deinit();

    // One tile for a web map: zoom 14, column 4711, row 6263.
    const result = try map.tile(gpa, 14, 4711, 6263);
    if (result.tile) |bytes| {
        defer gpa.free(bytes);
        std.debug.print("tile: {d} bytes\n", .{bytes.len});
    }

    // One view as a PNG, with the default display settings.
    const settings: tile57.Mariner = .{};
    const png = try tile57.compose.renderView(map, -76.48, 38.974, 15, 800, 600, .day, &settings, .png, null);
    defer tile57.freeBytes(png);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = "chart.png", .data = png });
    std.debug.print("chart.png: {d} bytes\n", .{png.len});
}
```

## Run it

```sh
zig build --fetch=all
```

This command downloads the portrayal catalogue of the IHO, a separate package that tile57 uses. You need it one time.

```console
$ zig build run
...
baked 1 chart(s)
...
tile: 114625 bytes
chart.png: 299605 bytes
```

The first build compiles the full engine, with Lua and SQLite, which can take some minutes. The next builds compile only your program. The other lines of the output are the progress lines of the engine.

## What the arguments mean

| Call | Arguments |
|---|---|
| `bake.tree` | The `Io`, the input folder, and the output folder. Then the folder of the portrayal rules (null: the rules in the package), the count of threads, and a progress callback, its context, and a label callback, which can be null. It skips a chart whose archive is up to date. |
| `ComposeSource.openFiles` | The paths of the archives. The last argument is the content of a `partition.tpart` file, which makes the open of a large library faster, or null. Give the bytes of the file. With a path, the call ignores it and builds the partition. |
| `ComposeSource.tile` | Z, X, and Y are the numbers of a web map tile. `result.owned` tells an empty tile on a chart from a tile where no chart is. |
| `compose.renderView` | Longitude, latitude, zoom, width, and height in pixels. Then the palette, the display settings, the output (`.png` or `.pdf`), and a callback table for the canvas output only. |

[Portrayal and display settings](concepts/portrayal.md) explains the fields of `tile57.Mariner`.

## When it does not work

| Fault | Fix |
|---|---|
| `panic: unable to find module "tile57"` | The portrayal catalogue is not on this machine. Run `zig build --fetch=all`, then build again. |
| `error: FileNotFound` from `bake.tree` | The program runs in another folder. `run.setCwd` in `build.zig` makes `zig build run` use the folder of the project. |
| `error: NoCoverage` | The archives have no coverage. Bake them again with this version of tile57. |

## The rules of the API

### Errors

A call that can fail gives an error union: use `try` or `catch`. When there is no result, such as a tile outside the charts, the call gives null or an empty value. The section Errors of each entry of the reference lists the errors of the function. `tile57.errorText(err)` gives a sentence for a user.

### Memory

- A call that has an allocator argument gives memory of that allocator.
- Free the other bytes that the engine gives with `tile57.freeBytes`, such as a PNG.
- Release a `Chart` and a `ComposeSource` with `deinit`. A compositor of `ComposeSource.open` borrows its charts: release the compositor first. A compositor of `openFiles` owns its archives.

### Threads

> [!WARNING]
> A handle has no lock. Do not call one handle from two threads at the same time.

Call `tile57.warmup()` one time on the main thread before other threads open or bake charts.

### Updates

`Chart.openFile` opens a source chart with the update files of its folder. When an update is missing or does not apply, the open continues with the chart at the update before it. `Chart.report` names each such update.

### Versions

`tile57.version` is the version of the package. It is below 1.0, and the API can change between two releases.

## Low-level modules

These modules have no C equivalent. They are for a caller that makes its own pipeline below `Chart` and `ComposeSource`.

| Module | Description |
|---|---|
| `tile57.mvt`, `tile57.mlt` | Encode and decode Mapbox Vector Tiles and MapLibre Tiles. |
| `tile57.tile` | Web Mercator tiles and clipping. |
| `tile57.pmtiles` | Read and write PMTiles. |
| `tile57.gzip` | gzip for tile payloads and PMTiles. |
| `tile57.band` | The map from compilation scale to zoom range. |
| `tile57.bake_enc` | The banded baker of charts. |
| `tile57.scene` | S-57 features and portrayal to a tile surface. |
| `tile57.render` | The Surface and Canvas path: PNG, PDF, ASCII, and callbacks. |
| `tile57.partition`, `tile57.geometry` | The ownership partition and its geometry. |
| `tile57.formats.iso8211` | ISO/IEC 8211 records. |
| `tile57.formats.s57` | The S-57 chart parser and its geometry. |
| `tile57.formats.s101` | The S-101 catalogue, the S-57 adapter, and the instruction stream. |
| `tile57.coverage` | The M_COVR coverage of a chart, which the metadata of its archive holds. |
