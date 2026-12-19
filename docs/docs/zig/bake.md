# Bake

The engine makes tiles in two steps: bake, then compose. First, each chart bakes to its own PMTiles archive at its compilation scale. The metadata of the archive has the M_COVR coverage, the compilation scale, and the name of the chart. Then a [compositor](compose.md) opens the archives and serves each tile (Z, X, Y) on demand. One chart gives one archive.

The engine allocates each byte buffer that a call gives. Free it with `tile57.freeBytes` ([Errors and lifecycle](errors-lifecycle.md)).

```zig
// Bake each chart below an ENC_ROOT to the same relative path below /out.
// Arguments: io, in_dir, out_dir, rules_dir, workers, progress, progress_ctx, label.
const n = try tile57.bake.tree(io, "/enc/ENC_ROOT", "/out", null, 4, null, null, null);
```

```zig
pub fn bake.chartBytes(cell_path: []const u8, rules_dir: ?[]const u8) !?[]u8

pub fn bake.chartsParallel(paths: []const []const u8, rules_dir: ?[]const u8,
                           workers: usize, out: []?[]u8) void

pub fn bake.chartsToFiles(io: std.Io, in_paths: []const []const u8,
                          out_paths: []const []const u8, rules_dir: ?[]const u8,
                          workers: usize, progress: bake.Progress, progress_ctx: ?*anyopaque,
                          label: ?*const fn (?*anyopaque, u32) callconv(.c) void, aux: bool) usize

pub fn bake.tree(io: std.Io, in_dir: []const u8, out_dir: []const u8,
                 rules_dir: ?[]const u8, workers: usize,
                 progress: bake.Progress, progress_ctx: ?*anyopaque,
                 label: ?*const fn (?*anyopaque, u32) callconv(.c) void) !usize

pub fn bake.pmtilesMetadata(a: std.mem.Allocator, archive: []const u8) !?[]u8
```

- `bake.chartBytes` bakes one `.000` file and its update files to the bytes of an archive. It gives `null` when the chart gives no tiles. A `rules_dir` of `null` or `""` uses the S-101 catalogue in the library.
- `bake.chartsParallel` bakes N charts on WORKERS threads. `out[i]` gets the archive of chart I, or `null`. WORKERS limits the memory, so give a small count.
- `bake.chartsToFiles` bakes `in_paths[i]` to the file `out_paths[i]`. It writes and frees each archive in turn. With `aux` true, it also writes the text and picture files of each chart. It gives the count of files that it writes.
- `bake.tree` bakes each `*.000` file below IN_DIR to the same relative path below OUT_DIR, with the extension `.pmtiles`. It skips a chart whose archive is as new as the chart and its updates. It gives the count of charts that this run bakes.
- `bake.pmtilesMetadata` gives the metadata JSON of an archive, or `null`.
- `bake.sheetBytes` bakes one BSB/KAP sheet to an archive of PNG tiles. Refer to [Raster charts](../raster-charts.md).

`bake.Progress` is the type of the optional progress callback: `?*const fn (?*anyopaque, u32, u32) callconv(.c) bool`. It runs after each chart, and it can stop the bake with `false`. A later run of `tree` bakes only the charts that the stop left.

The CLI command `tile57 bake SOURCE -o DIR` writes the same structure: `DIR/STEM/STEM.pmtiles` for each chart, and `DIR/partition.tpart`.

To read raw S-57 data with no bake, such as a list of charts or GeoJSON features, open a streaming `Chart` with `openPath`, and use `chartsJson` and `featuresJson` ([Render](render.md#metadata--extraction)).
