# Use the Zig API

The engine is a Zig package with the name `tile57`. It needs Zig 0.17.1. `@import("tile57")` gives the public surface of `src/tile57.zig`. The C API is a layer over this API, and the two have the same shape: bake, then compose (or bake, then render).

The [API reference](https://beetlebug.org/tile57/reference/c-bake/) has each function in Zig and in C. The tab Zig of an entry gives the Zig function, its signature, its error sets, and an example. This page gives the rules that each entry uses.

## Add the package

```sh
zig fetch --save "https://github.com/beetlebugorg/tile57/archive/refs/tags/vVERSION.tar.gz"
```

Then, in `build.zig`, import the module ([Installation](installation.md)):

```zig
const tile57 = b.dependency("tile57", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("tile57", tile57.module("tile57"));
```

A fetched package gets the S-101 catalogue as a lazy dependency, so it needs no submodules.

## The allocator and the I/O

An open and a bake take a `std.Io`, and some calls take an allocator. Make them one time. Any allocator works, and the C ABI uses `std.heap.c_allocator`. The examples of the reference use the names `gpa` and `io`:

```zig
const std = @import("std");
const tile57 = @import("tile57");

const gpa = std.heap.c_allocator;
var threaded: std.Io.Threaded = .init(gpa, .{});
defer threaded.deinit();
const io = threaded.io();
```

## Errors

The Zig API uses error unions. A call that can fail gives `!T`. Use `try`, or `catch` to handle the error. The Zig API has no status codes: the `tile57_status` and the `tile57_error` of the [C API](c-api.md) map these errors. A call that finds nothing does not fail. It gives an empty value or `null`.

The section Errors of each entry gives the error set of each Zig function, as the compiler infers it. `tools/ref-coverage.tcl -zig` compares these sets with the code.

## Lifetime and threading

> [!WARNING]
> A handle has no lock. Do not call one handle from two threads at the same time.

- A handle must stay open while another handle borrows it. A compositor of `ComposeSource.open` borrows its charts: their readers and their decoded coverage. Call `deinit` on the compositor before the charts.
- Release a `Chart` with `chart.deinit()`, and a `ComposeSource` with `src.deinit()`.
- Free the bytes that the engine allocates with `tile57.freeBytes`, such as a tile, a style, or the bytes of a PNG. A call that takes an allocator gives memory of that allocator.
- `tile57.warmup()` fills the read-only tables of the process. The first open or bake does it too, and a second thread waits for it. Call it only to have this wait at the start of the program.

`tile57.version` is the version of the package, the same as the version of `build.zig.zon`. The version is below 1.0, and the API can change.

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
