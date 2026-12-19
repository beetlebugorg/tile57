# Compose

The compositor joins the archives of many charts into one chart. It serves each tile (Z, X, Y) on demand through the ownership partition, so two charts never draw over each other where they meet. It gives the same view outputs as one [chart](render.md). It borrows its charts: their mapped readers and their decoded coverage. The set of charts is never all in memory, and the charts must stay open until the compositor closes. Open it one time, serve many requests, then call `deinit`.

```zig
var src = (try tile57.compose.ComposeSource.openFiles(io, gpa, paths, "/out/partition.tpart")).?;
defer src.deinit();
const result = try src.tile(gpa, 13, 2355, 3131); // result.tile: ?[]u8, result.owned: bool

const png = try tile57.compose.renderView(src, -76.48, 38.974, 13.5, 1600, 1200, .day, &settings, .png, null);
defer tile57.freeBytes(png);
```

## Open and serve

```zig
pub fn ComposeSource.openFiles(io: std.Io, gpa: std.mem.Allocator,
                               paths: []const []const u8, load_partition: ?[]const u8) !?*ComposeSource

pub fn ComposeSource.open(gpa: std.mem.Allocator, archives: []const ChartArchive,
                          load_partition: ?[]const u8) !?*ComposeSource

pub fn ComposeSource.tile(self: *ComposeSource, gpa: std.mem.Allocator,
                          z: u8, tx: u32, ty: u32) !TileResult

pub fn ComposeSource.serializePartition(self: *ComposeSource, gpa: std.mem.Allocator) ![]u8

pub fn ComposeSource.deinit(self: *ComposeSource) void
```

- `ComposeSource.openFiles` opens the PMTiles archives at PATHS with mmap. `load_partition` names a file `.tpart` to load in place of a new build of the partition, or `null`. The call gives `null` when no archive has coverage.
- `ComposeSource.open` composes the archives of charts that are open. The compositor borrows each archive, so the charts must stay open until `deinit`. Make each `ChartArchive` from `pmtilesReader()` and `decodedCoverage()` of a chart.
- `ComposeSource.tile` composes one tile. `TileResult` is `{ tile: ?[]u8, owned: bool }`. A `null` tile with `owned` false is empty water, and a cache can keep it. A `null` tile with `owned` true is ground that a chart owns but that gives nothing, which happens while the bake of that chart runs.
- `ComposeSource.serializePartition` gives the bytes of the ownership partition, for a file that a later `openFiles` loads.
- `ComposeSource.deinit` releases the compositor. The charts stay open, and you close them.

```zig
const archives = [_]tile57.compose.ChartArchive{
    .{ .reader = chart.pmtilesReader().?, .cov = chart.decodedCoverage().? },
};
var src = (try tile57.compose.ComposeSource.open(gpa, &archives, null)).?;
defer src.deinit();
```

## Composed render surfaces

Each composed output is the [render surface](render.md#render-surfaces) of one chart over the whole set. It takes a `*ComposeSource` as the first argument, the same `palette` (`.day`, `.dusk`, or `.night`), the same `settings` (`*const tile57.Mariner`), and the same callbacks. It declutters the labels across the seams of tiles and of charts. These functions are in `tile57.compose` because their render path uses `Chart`.

### Finished view (PNG / PDF)

```zig
pub fn compose.renderView(src: *ComposeSource, lon: f64, lat: f64, zoom: f64, w: u32, h: u32,
                          palette: render.resolve.PaletteId, settings: *const render.resolve.Settings,
                          output: render.pixel.Output, cb_table: ?*const render.cb_canvas.CCanvas) ![]u8
```

`output` selects a PNG, a PDF, or a callback canvas (`cb_table`). Free the bytes with `tile57.freeBytes`. This is the composed form of [`Chart.renderView`](render.md#finished-view-png--pdf).

### Host surface (vector callbacks)

```zig
pub fn compose.renderSurfaceView(src: *ComposeSource, lon: f64, lat: f64, zoom: f64, rotation_rad: f64,
                                 w: u32, h: u32, palette: render.resolve.PaletteId,
                                 settings: *const render.resolve.Settings, cb: *const render.vector.CSurface) !void
```

The call drives the `tile57.render.vector.CSurface` table of [`Chart.renderSurfaceView`](render.md#host-surface-vector-callbacks) over the whole set. `rotation_rad` is the view rotation in radians, clockwise, with 0 at north. The C API page gives the rules: [Host surface](../api/render.md#host-surface-vector-callbacks) and [Paint order](../api/render.md#paint-order).

### Draw-ready GPU scene

```zig
pub fn compose.renderGpuScene(src: *ComposeSource, lon: f64, lat: f64, zoom: f64, w: u32, h: u32,
                              palette: render.resolve.PaletteId, settings: *const render.resolve.Settings,
                              pixel_ratio: f64) !*GpuScene
```

The call portrays a whole chart library into one `tile57.GpuScene`, with the seams between the charts joined. Use it as [`Chart.renderGpuScene`](render.md#draw-ready-gpu-scene): upload the buffers of `gs.scene`, draw the ranges of `gs.scene.ranges` in order, then call `gs.deinit()`. `pixel_ratio` is the display density of the sprite atlas that you upload.

### Cross-view label pass

```zig
pub fn compose.renderLabels(src: *ComposeSource, lon: f64, lat: f64, zoom: f64, rotation_rad: f64,
                            w: u32, h: u32, palette: render.resolve.PaletteId,
                            settings: *const render.resolve.Settings, cb: *const render.vector.CSurface) !void
```

The call gives only the labels that stay after a declutter over the whole view, through the text callbacks of `CSurface`, at the world anchors of `renderSurfaceView`. It draws no other feature. A host that keeps the geometry of each tile in a cache draws the cache, then calls this function and draws the text last. Refer to the [cross-view label pass](../api/render.md#per-tile-surface--cross-view-labels) of the C API.

### Cursor pick

```zig
pub fn compose.queryPoint(src: *ComposeSource, lon: f64, lat: f64, zoom: f64,
                          cb: *const render.query.QueryCb) !void
```

The call is the S-52 cursor pick (section 10.8) across the boundaries of the charts, the composed form of [`Chart.queryPoint`](render.md#query-the-features-under-a-point). It calls `cb` for each feature at (LON, LAT) at the zoom of the view.

`tile57.compose.tile` is the core without state that `ComposeSource.tile` uses. `tile57.partition` is the ownership partition and its file `.tpart`.
