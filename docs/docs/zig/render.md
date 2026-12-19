# Render: the `Chart`

A `Chart` is one open chart. It gives the metadata, the extraction of features, the S-52 cursor pick, and the renders of a view. It does no composition: the [compositor](compose.md) serves tiles for many charts.

## Open a chart

An open and a bake take a `std.Io` and an allocator. Make them one time. Any allocator works, and the C ABI uses `std.heap.c_allocator`:

```zig
const std = @import("std");
const tile57 = @import("tile57");

const gpa = std.heap.c_allocator;
var threaded: std.Io.Threaded = .init(gpa, .{});
defer threaded.deinit();
const io = threaded.io();
```

The usual case is one baked PMTiles archive. Read its bytes, and open them with the format `.pmtiles`. The call copies the bytes:

```zig
const bytes = try std.Io.Dir.cwd().readFileAlloc(io, "out/US5MD1MC/US5MD1MC.pmtiles", gpa, .unlimited);
defer gpa.free(bytes);

var chart = try tile57.Chart.openBytes(bytes, .pmtiles, null);
defer chart.deinit();

const bbox = chart.bounds();   // [w, s, e, n], or null
```

> [!NOTE]
> The public root of the package has no open of an archive from a path. The C call `tile57_chart_open` maps the file. To serve tiles from many archives on the disk with mmap, open them with `tile57.compose.ComposeSource.openFiles` ([Compose](compose.md)).

### Other open modes

What a chart can give depends on how it opens:

```zig
pub fn Chart.openBytes(bytes: []const u8, fmt: Format, rules_dir: ?[]const u8) !*Chart

pub fn Chart.openPath(path: []const u8, rules_dir: ?[]const u8, pick_attrs: bool) !*Chart

pub fn Chart.openCharts(cells: []const ChartInput, rules_dir: ?[]const u8, pick_attrs: bool) !*Chart
pub fn Chart.openChartsStreaming(metas: []const ChartMeta, reader: ChartReadFn,
                                 user: ?*anyopaque, rules_dir: ?[]const u8, pick_attrs: bool) !*Chart
```

- `Chart.openBytes` opens a baked archive (`.pmtiles`), or one S-57 cell (`.s57`). `.auto` tries PMTiles first, then S-57. A cell renders its views with the S-101 rules at each call.
- `Chart.openPath` opens an ENC_ROOT, or one `.000` file, as a stream. At the open, it reads the bounds and the compilation scale of each cell. It reads the bytes of a cell only when a query needs them, and frees them later. A whole catalogue opens fast. This mode gives metadata and extraction only: `chartsJson`, `featuresJson`, `scamin`, and `bounds`. It gives no views and no tiles.
- `Chart.openCharts` and `Chart.openChartsStreaming` give the same stream from cells in memory, or from a reader callback of the host.

`Format` is `.auto`, `.pmtiles`, or `.s57`. `rules_dir` is the folder of the S-101 portrayal rules for S-57 cells. `null` or `""` uses the rules in the library, or the folder of `TILE57_S101_RULES` when that variable is set. The stream open uses the extern types `tile57.ChartMeta` (the bounds and `cscl`), `tile57.ChartBytes` (the base and the updates of a cell, which the library then owns), and `tile57.ChartReadFn` (the reader callback). `openCharts` takes `tile57.ChartInput` values.

## Render surfaces

Each render surface draws the same portrayal of the same view: a center, a fractional zoom, and a size in pixels. The engine replays the baked tiles through the S-52 pixel path. It makes one scene from each covering tile, declutters the labels over the whole view, and draws the catalogue symbols as vectors. The surfaces differ in their output.

`palette` is a `tile57.render.resolve.PaletteId`: `.day`, `.dusk`, or `.night`. `settings` is a `*const tile57.Mariner`, the S-52 display settings that the [style builder](style.md) also takes (the type `render.resolve.Settings`). The engine reads the settings at each render. The forms for a composed set are on the [compositor](compose.md) page.

### Finished view (PNG / PDF)

```zig
pub fn Chart.renderView(self: *Chart, lon: f64, lat: f64, zoom: f64, w: u32, h: u32,
                        palette: render.resolve.PaletteId, settings: *const render.resolve.Settings,
                        output: render.pixel.Output, cb_table: ?*const render.cb_canvas.CCanvas) ![]u8
```

`Chart.renderView` renders a view through the S-52 pixel path. `output` selects a PNG, a PDF, or a callback canvas (`cb_table`). The engine allocates the bytes. Free them with `tile57.freeBytes`.

### Host surface (vector callbacks)

```zig
pub fn Chart.renderSurfaceView(self: *Chart, lon: f64, lat: f64, zoom: f64, rotation_rad: f64,
                               w: u32, h: u32, palette: render.resolve.PaletteId,
                               settings: *const render.resolve.Settings,
                               cb: *const render.vector.CSurface) !void
```

`Chart.renderSurfaceView` portrays the view one time and calls the world-space callbacks of `cb`. A GPU host tessellates the stream one time and transforms it at each frame. `rotation_rad` is the view rotation in radians, clockwise, with 0 at north. The host applies it.

`cb` is a `tile57.render.vector.CSurface` table, the same table as `tile57_surface_cb` of the C ABI. The C API page gives the rules of the callbacks and of the paint order: [Host surface](../api/render.md#host-surface-vector-callbacks) and [Paint order](../api/render.md#paint-order).

### Draw-ready GPU scene

`renderGpuScene` gives the geometry triangulated, in paint order, and in ranges that each draw with one pipeline. The host needs no tessellator and no copy of the S-52 order rules.

```zig
pub fn Chart.renderGpuScene(self: *Chart, lon: f64, lat: f64, zoom: f64, w: u32, h: u32,
                            palette: render.resolve.PaletteId, settings: *const render.resolve.Settings,
                            pixel_ratio: f64) !*GpuScene
```

The call has no rotation argument. The geometry stays north up, and the host applies the view rotation, so a view that turns with the course does not build the scene again. `pixel_ratio` is the display density (1, 2, and up), the same as for the sprite atlas that you upload. The `*tile57.GpuScene` owns an arena. Call `.deinit()` after the upload. The buffers are in `.scene`, a `tile57.render.gpu.Scene`:

```zig
const gpu = tile57.render.gpu;

var gs = try chart.renderGpuScene(-76.48, 38.974, 13.5, 1600, 1200, .day, &settings, 2.0);
defer gs.deinit();

const s: gpu.Scene = gs.scene;
uploadVertices(s.vertices);   // []const gpu.Vertex
uploadIndices(s.indices);     // []const u32
uploadQuads(s.quads);         // []const gpu.Quad, 6 vertices for each quad

// Draw each range in order. The ranges are in paint order.
for (s.ranges) |r| {
    switch (r.prim) {
        .triangles => drawIndexed(
            r.first, r.count, r.color,
            if (r.pattern != gpu.NO_PATTERN) s.patterns[r.pattern] else null,
        ),
        .quads => drawQuads(r.first, r.count, r.atlas),
    }
}
```

The functions `uploadVertices`, `drawIndexed`, and the others are the functions of your host. Each vertex has a world position, which the camera transforms, and an offset in reference pixels on the screen, `(ox, oy)`. With this split, a symbol or a label keeps a fixed size on the screen while its anchor moves with the chart. The `scamin` and `disp_cat` of each vertex are the visibility gates that the shader applies. A range with bit 0 of `flags` set is opaque, and can draw first, front to back, with a depth test. The C API page describes the other fields: [Draw-ready GPU scenes](../api/render.md#draw-ready-gpu-scenes-batched-buffers).

The form for a whole chart library is [`tile57.compose.renderGpuScene`](compose.md#composed-render-surfaces).

### Terminal (ASCII)

```zig
pub fn Chart.renderAscii(self: *Chart, lon: f64, lat: f64, zoom: f64, cols: u32, rows: u32,
                         palette: render.resolve.PaletteId, settings: *const render.resolve.Settings,
                         ansi: bool) ![]u8
```

`Chart.renderAscii` renders the view as a grid of Unicode text. With `ansi` true, the text has colour escapes.

## Query the features under a point

```zig
pub fn Chart.queryPoint(self: *Chart, lon: f64, lat: f64, zoom: f64,
                        cb: *const render.query.QueryCb) !void
```

`Chart.queryPoint` is the S-52 cursor pick (section 10.8). It replays the tile at (LON, LAT) and calls `cb` for each feature at the point, with the class, the S-57 attribute JSON, and the source cell. The zoom of the view applies the SCAMIN gate of the renderer, so the call gives only the features that show at that zoom.

## Metadata + extraction

The engine allocates each JSON buffer. Free it with `tile57.freeBytes`.

| Method | Description |
|---|---|
| `chartsJson(self) !?[]u8` | The metadata of each cell, as a JSON array (the CLI command `tile57 cells`). |
| `featuresJson(self, classes) !?[]u8` | GeoJSON for object classes with commas. |
| `coverage(self) ?[]const []const []const LonLat` | The M_COVR coverage rings. |
| `bounds(self) ?[4]f64` | The extent `[w, s, e, n]`, when it is known. |
| `anchor(self) ?struct { lat, lon, zoom }` | A start view on real data. |
| `bands(self) u32` | A bit mask of the navigational bands of the chart. |
| `zoomRange(self) struct { min, max }` | The zoom range of the chart. |
| `nativeScale(self) i32` | The compilation scale (1:N), or 0 when it is not known. |
| `scamin(self) ![]u32` | The distinct SCAMIN denominators. |
| `languages(self) ![]const []const u8` | The label languages of the chart other than English. |
| `tileType(self) pmtiles.TileType` | The tile encoding: MVT or MLT. |
| `format(self) Format` | The format of the open, after `.auto`. |
| `pmtilesReader(self) ?*pmtiles.Reader` | The reader of the stored tiles of an archive. |
| `decodedCoverage(self) ?ChartCoverage` | The decoded coverage. |
| `deinit(self) void` | Releases the chart and its cached tiles. |

The compositor borrows `pmtilesReader()` and `decodedCoverage()` when you compose charts that are open ([Compose](compose.md)).
