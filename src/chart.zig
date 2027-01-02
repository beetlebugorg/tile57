//! The tile57 engine API, in Zig. A `Chart` is an embeddable nautical-chart
//! tile source: open it from a file or from in-memory bytes (a PMTiles archive, or
//! one source chart, S-57 or native S-101) and it serves decompressed Mapbox
//! Vector Tiles by (z, x, y). A set (an ENC_ROOT) gives metadata and features: it
//! indexes its cells cheaply, and parses one when a call reads it. Baking is
//! strictly per-cell: each cell to its own PMTiles archive. Every open of a source
//! chart goes through s101.source, and `Chart.report` says which updates it did
//! not use.
//!
//! This is the single source of truth; the C ABI (capi.zig / include/tile57.h)
//! is a thin shim over these types. The engine uses a single thread-safe
//! general-purpose allocator internally — the render / bake / JSON entry points
//! return bytes owned by it; free them with `freeBytes`.
//!
//! Threading: a Chart is NOT internally synchronized — don't call its render /
//! query methods on the same Chart from multiple threads concurrently. Distinct
//! charts are independent. `openCharts`/`bakeChartsParallel` parallelize
//! internally over cores.

const std = @import("std");
const rank = @import("rank");
const builtin = @import("builtin");
const pmtiles = @import("tiles").pmtiles;
const filemap = @import("tiles").filemap;
const mlt = @import("tiles").mlt;
const tiles_mvt = @import("tiles").mvt;
const gzip = @import("tiles").gzip;
const s57 = @import("s57");
const scene = @import("scene");
const portray = @import("portray");
const bake_enc = @import("scene").bake_enc;
const catalogue = @import("s101").catalogue;
const s101 = @import("s101");
const tile = @import("tiles").tile;
const render = @import("render");
const damage = render.damage;
const sprite = @import("sprite");
const embedded_assets = @import("catalog"); // S-101 portrayal assets (renderView store)
const style = @import("style"); // displayDenomZ (the physical display-scale formula)
const cell_coverage = @import("coverage"); // per-cell M_COVR coverage embedded in archive metadata
const live_signs = @import("live/signs.zig");
const compose_mod = @import("compose"); // the runtime compositor (compose-backed view renders)
const zipsrc = @import("zipsrc"); // charts read straight out of a .zip
const source = s101.source; // the open of a source chart, with its updates
const errors = @import("errors"); // the text of each error
const auxfiles = @import("auxfiles"); // the text and pictures a cell points at
const raster_pkg = @import("raster"); // picture charts, for the inventory probe
/// The symbology of the catalogue, one item at a time (the sheet and the
/// symbology PNGs).
pub const symbology = @import("render/symbology.zig");
/// The picture of described features (`portray.png` of the public API).
pub const featurepng = @import("render/featurepng.zig");

// lua_shim.c is compiled into every binary that links the portray module, and
// it references 30 symbols exported from portray/host.zig, s101/catalogue.zig and
// portray/rules_embed.zig. Zig emits an export only after analyzing the
// declaration, and the tests in this file reach none of the three, so without
// these references a test binary links lua_shim.o against 30 undefined
// symbols. rules_embed follows from portray.
comptime {
    _ = portray;
    _ = catalogue;
}

// c_allocator, not smp_allocator: smp's per-CPU slab freelists never return
// pages to the OS, so a long-lived host process's footprint ratchets up to the
// worst transient peak (compose bursts) and never recovers. libc malloc frees
// large blocks (arena chunks) back to the OS and is visible to Instruments.
// Hot-path allocation flows through arenas, so per-alloc speed is not the
// bottleneck. Matches the bake CLI + C ABI.
const heap = @import("heap");
const gpa = heap.allocator;

// The S-52 colour tables, parsed once per process from the embedded profile (see
// Chart.viewColorsRef). Immutable after init — every chart shares these, so the
// parse cannot be charged to a chart open. gpa is thread-safe and the tables live
// for the process, so they are deliberately never freed.
// One-shot: 0 = unparsed, 1 = a thread is parsing, 2 = ready. Zig puts mutexes
// behind an Io (which the engine deliberately does not take), so the guard is a CAS
// plus a spin — and it can only ever contend on the very first tile of the first
// chart. After that this is one acquire load.
var colors_state: std.atomic.Value(u8) = .init(0);
var shared_colors: render.resolve.Colors = undefined;
// The error set of the parse, not anyerror: a caller of sharedColors then
// gets an exact inferred error set (the reference lists it).
const ColorsError = @typeInfo(@typeInfo(@TypeOf(render.resolve.Colors.init)).@"fn".return_type.?).error_union.error_set;
var shared_colors_err: ?ColorsError = null;

pub fn sharedColors() !*render.resolve.Colors {
    while (colors_state.load(.acquire) != 2) {
        if (colors_state.cmpxchgStrong(@as(u8, 0), @as(u8, 1), .acquire, .monotonic) == null) {
            // TILE57_COLORPROFILE (via the C shim) overrides the embedded profile —
            // its bytes are process-lifetime, so the Colors' token keys may slice in.
            var ov_len: usize = 0;
            const profile_xml: []const u8 = if (tg_colorprofile_override(&ov_len)) |p|
                p[0..ov_len]
            else
                embedded_assets.colorprofile[0].bytes;
            if (render.resolve.Colors.init(gpa, profile_xml)) |c| {
                shared_colors = c;
            } else |e| {
                if (e == error.OutOfMemory) {
                    colors_state.store(0, .release); // the next caller tries again
                    return e;
                }
                shared_colors_err = e;
            }
            colors_state.store(2, .release);
            break;
        }
        std.atomic.spinLoopHint();
    }
    if (shared_colors_err) |e| return e;
    return &shared_colors;
}

// Process-global per-palette symbol stores — the handle-less twin of
// Chart.viewStoreFor, for a renderer that has tile bytes but no chart handle
// (renderMltTileSurface / tile57_render_mlt_tile). The SVG-catalogue parse is
// costly, so build each palette once, gpa-owned for the process lifetime. Same
// one-shot CAS+spin as sharedColors; contends only on the first tile per palette.
var store_state: [3]std.atomic.Value(u8) = .{ .init(0), .init(0), .init(0) };
var shared_stores: [3]?*sprite.CatalogStore = .{ null, null, null };
const StoreError = @typeInfo(@typeInfo(@TypeOf(viewSymbolStore)).@"fn".return_type.?).error_union.error_set;
var shared_store_err: [3]?StoreError = .{ null, null, null };

pub fn sharedStore(palette: render.resolve.PaletteId) !*sprite.CatalogStore {
    const i: usize = @backingInt(palette);
    while (store_state[i].load(.acquire) != 2) {
        if (store_state[i].cmpxchgStrong(@as(u8, 0), @as(u8, 1), .acquire, .monotonic) == null) {
            if (viewSymbolStore(gpa, palette)) |st| {
                shared_stores[i] = st;
            } else |e| {
                if (e == error.OutOfMemory) {
                    store_state[i].store(0, .release); // the next caller tries again
                    return e;
                }
                shared_store_err[i] = e;
            }
            store_state[i].store(2, .release);
            break;
        }
        std.atomic.spinLoopHint();
    }
    if (shared_store_err[i]) |e| return e;
    return shared_stores[i].?;
}

/// Portray ONE MLT tile from CALLER-SUPPLIED bytes to a surface — the handle-less
/// twin of Chart.renderSurfaceTile, for a host holding tile bytes (e.g. fetched
/// over HTTP from a tile server) but with no chart archive open. Colours and the
/// per-palette symbol store come from the process-global caches; decluttering is
/// per-tile (as with renderSurfaceTile). `bytes` are raw (decompressed) MLT.
pub fn renderMltTileSurface(bytes: []const u8, z: u8, x: u32, y: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, cb: *const render.vector.CSurface) !void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    const colors = try sharedColors();
    const store = try sharedStore(palette);

    var vs = render.vector.VectorSurface.init(a, colors, palette, settings, cb);
    vs.store = store.asStore();
    vs.setTileView(z, x, y);
    const surf = vs.asSurface();

    try surf.beginScene(z);
    if (mlt.decodeFor(a, bytes, surf.wantsFar())) |layers| {
        vs.setTile(z, x, y);
        scene.replayTile(a, surf, layers) catch |err| reportTileLost(z, x, y, err);
    } else |_| {} // an undecodable tile paints nothing, not an error
    _ = try surf.endScene(a);
}

test "renderMltTileSurface: handle-less colour/store/surface setup; undecodable tile is a no-op" {
    const V = render.vector;
    const noop = struct {
        fn fill(_: ?*anyopaque, _: *const V.CFeature, _: *const V.CWorldRings, _: V.CColor, _: c_int) callconv(.c) void {}
        fn stroke(_: ?*anyopaque, _: *const V.CFeature, _: *const V.CWorldRings, _: f32, _: f32, _: f32, _: V.CColor) callconv(.c) void {}
        fn symbol(_: ?*anyopaque, _: *const V.CFeature, _: V.CWorldPt, _: *const V.CLocalRings, _: V.CColor, _: c_int, _: f32, _: V.CRotAlign) callconv(.c) void {}
        fn text(_: ?*anyopaque, _: *const V.CFeature, _: V.CWorldPt, _: *const V.CLocalRings, _: V.CColor, _: V.CColor, _: f32, _: V.CRotAlign, _: i32) callconv(.c) void {}
    };
    const cb = V.CSurface{
        .ctx = null,
        .fill_area = noop.fill,
        .stroke_line = noop.stroke,
        .draw_symbol = noop.symbol,
        .draw_text = noop.text,
    };
    const settings = render.resolve.Settings{};
    // No chart handle: this drives sharedColors + sharedStore + the whole surface
    // lifecycle. Garbage bytes fail to decode and paint nothing — still success.
    try renderMltTileSurface(&[_]u8{ 0, 1, 2, 3 }, 14, 4680, 6260, .day, &settings, &cb);
}

// Env access lives in C (Zig puts env behind Io); returns the S-101 rules
// dir from TILE57_S101_RULES or null. Provided by the portrayal C shim.
extern fn tg_env_rules() callconv(.c) ?[*:0]const u8;

// TILE57_COLORPROFILE override, also via the C shim: a colorProfile.xml the host
// points at to recolour the chart (e.g. a monochrome "ink" profile) without a
// rebuild. Returns the file's bytes (process-lifetime; NULL -> use the embedded
// profile). See sharedColors().
extern fn tg_colorprofile_override(len: *usize) callconv(.c) ?[*]const u8;

/// Backend / on-disk format. `auto` sniffs PMTiles first, then S-57.
pub const Format = enum { auto, pmtiles, s57 };

/// One ENC cell: the base .000 bytes plus its sequential update files (.001…).
/// Bytes are borrowed for the duration of the call (copied where retained).
pub const ChartInput = struct {
    base: []const u8,
    updates: []const []const u8 = &.{},
    /// Source ENC cell name (dataset stem, e.g. "US4MD81M") for the pick report's
    /// "source cell" badge. "" = unknown (the `cell` prop is omitted). The eager
    /// (openCharts) path copies it; the bake path borrows it for the call.
    name: []const u8 = "",
};

/// Progress callback for `bakeArchive`: stage 0 = loading/portraying cells,
/// stage 1 = baking tiles. `band_index`/`band_count` locate the current band among
/// the bands that actually bake; `band_name` is its navigational-purpose name (a
/// static NUL-terminated string), null for stage 0. C-callconv so a C host can pass
/// one directly. See bake_enc.Progress (structurally identical).
pub const Progress = ?*const fn (user: ?*anyopaque, stage: u8, done: usize, total: usize, band_index: u8, band_count: u8, band_name: ?[*:0]const u8) callconv(.c) void;

/// Pre-peeked metadata for one cell in a streaming open: its geographic extent
/// and compilation scale (1:cscl). The host supplies these (cheap to compute, or
/// already known) so the source opens without reading any cell bytes.
pub const ChartMeta = extern struct {
    west: f64,
    south: f64,
    east: f64,
    north: f64,
    cscl: i32,
};

/// Cell bytes returned by a streaming reader. The reader transfers OWNERSHIP of
/// malloc-allocated buffers (base + each update); the engine frees them with
/// libc free() once the cell is parsed. update arrays are parallel, length
/// update_count (0 / null for a base-only cell).
pub const ChartBytes = extern struct {
    base: [*]const u8 = undefined,
    base_len: usize = 0,
    updates: ?[*]const [*]const u8 = null,
    update_lens: ?[*]const usize = null,
    update_count: usize = 0,
};

/// Streaming cell reader: fill `out` with cell `index`'s malloc'd bytes (the
/// engine frees them), returning true on success. Called each time a call reads the
/// cell, so the host holds only the bytes of one cell — not the whole ENC_ROOT.
pub const ChartReadFn = *const fn (user: ?*anyopaque, index: usize, out: *ChartBytes) callconv(.c) bool;

/// Free bytes returned by the render / bake / JSON entry points (page-allocator owned).
pub fn freeBytes(bytes: []u8) void {
    gpa.free(bytes);
}

// ---- backends ------------------------------------------------------------

pub const SourceCache = @import("live/cache.zig");
const live_view = @import("live/view.zig");
pub const live_tiles = @import("live/tiles.zig");

const CellBackend = struct {
    live: ?*live_view.Source = null,
    cell: s57.Cell,
    report: source.Report, // in the arena of `cell`
    portrayal: ?[]const ?[]const u8 = null, // per-feature default S-101 instruction stream
    portrayal_plain: ?[]const ?[]const u8 = null, // PlainBoundaries variant (areas)
    portrayal_simplified: ?[]const ?[]const u8 = null, // SimplifiedSymbols variant (points)
    portrayal_lights: ?[]const ?[]const u8 = null, // FullLightLines variant (sectored lights)
    dangers: ?[]const s57.danger.Entry = null, // the results of the danger rules
    line_cuts: ?scene.shared_edges.Cuts = null, // lines under another line on a shared edge
    portrayal_national: []const scene.LangStreams = &.{}, // one pass per national language
    portray_arena: ?*std.heap.ArenaAllocator = null,
    coverage: []const []const []const s57.LonLat = &.{}, // M_COVR (in portray_arena)
    cscl: i32 = 0, // compilation scale (DSPM CSCL, 1:N)
    // Baker-style per-cell caches (in portray_arena), built once at open so each of
    // the view's tiles reuses them instead of re-assembling geometry + re-projecting
    // + re-processing every feature every rebuild (see renderSurfaceView's .cell arm).
    geo: ?scene.GeoParts = null, // assembled ring geometry
    geo_world: ?scene.GeoWorld = null, // its web-mercator projection
    feat_bbox: ?[]const ?[4]f64 = null, // per-feature lon/lat bbox (spatial cull)
};

/// A built GPU scene and the arena its buffers live in. Handed out by
/// `renderGpuScene`, which is the only thing that constructs one; the caller
/// holds it for as long as it draws from the buffers, then deinits.
pub const GpuScene = struct {
    arena: std.heap.ArenaAllocator,
    scene: render.gpu.Scene,
    /// A cached tile's shaped label candidates (empty on assembled/label scenes),
    /// decluttered per view into the final label geometry. Arena-owned.
    candidates: []render.gpu.LabelCandidate = &.{},

    pub fn deinit(self: *GpuScene) void {
        self.arena.deinit();
        gpa.destroy(self);
    }
};

/// The live-cell backend as the scene engine's one-cell reference: the cell plus
/// the open-time portrayal streams and per-cell geometry caches the view paths
/// replay from.
fn cellRef(cb: *CellBackend) scene.CellRef {
    const pass = if (cb.live) |live| live.current() else null;
    return .{
        .lazy_geometry = if (cb.live) |live| &live.geometry else null,
        .parsed = if (pass) |p| p.parsed else null,
        .light_range_m = if (pass) |p| p.lights.range_m else 0,
        .light_latitude = tile.lightLatitude(if (pass) |p| p.lights.bbox else null),
        .cell = &cb.cell,
        .portrayal = cb.portrayal,
        .portrayal_plain = cb.portrayal_plain,
        .portrayal_simplified = cb.portrayal_simplified,
        .portrayal_lights = cb.portrayal_lights,
        .dangers = cb.dangers,
        .line_cuts = if (pass) |p| &p.cuts else if (cb.line_cuts) |*lc| lc else null,
        .portrayal_national = cb.portrayal_national,
        .geo = cb.geo,
        .geo_world = cb.geo_world,
        .feat_bbox = cb.feat_bbox,
    };
}

const SourceProvider = struct {
    charts: []const *Chart,
    settings: *const render.resolve.Settings,

    pub fn get(p: SourceProvider, i: u32) !scene.CellRef {
        const c = p.charts[i];
        try c.prepareView(p.settings);
        return cellRef(&c.backend.cell);
    }
};

/// Retain a view across current source charts without baking or encoding
/// tiles. Each named cell has one active edition. The caller may close
/// the charts once the frame is ready. Rebuild for new data or settings.
pub fn retainSources(allocator: std.mem.Allocator, charts: []const *Chart, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings) !damage.Frame {
    try tile.checkPicture(lon, lat, zoom, w, h);
    if (charts.len == 0) return error.InvalidView;
    if (charts.len == 1) {
        if (!charts[0].isSourceView()) return error.Unsupported;
        return charts[0].retainView(allocator, lon, lat, zoom, w, h, palette, settings);
    }
    const quilt = @import("live/quilt.zig");
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const pt: f32 = @floatCast(tile.viewTilePx(zoom));
    const view = scene.ViewTiles.init(lon, lat, zoom, w, h, pt);
    const members = try a.alloc(quilt.Member, charts.len);
    for (charts, members) |c, *m| {
        if (!c.isSourceView()) return error.Unsupported;
        const cb = &c.backend.cell;
        const live = cb.live.?;
        const g = &live.geometry;
        const ctx = try live.inputs(a, settings);
        m.* = .{
            .cell = &cb.cell,
            .extent = g.extent,
            .coverage = cb.coverage,
            .lights = g.has_lights,
            .reach = if (live.frames.matches(ctx)) quilt.reachOf(cellRef(cb), view.z) else null,
        };
    }

    var frame = try damage.Frame.init(allocator, w, h, .{ .r = 0, .g = 0, .b = 0 });
    errdefer frame.deinit();
    const colors = try charts[0].viewColorsRef();
    const store = try charts[0].viewStoreFor(palette);
    var ps = render.pixel.PixelSurface.initView(a, colors, palette, settings, zoom, lat, w, h, pt, tile.EXTENT);
    ps.store = store.asStore();
    ps.retain = &frame;
    const shown = try quilt.draw(a, members, SourceProvider{ .charts = charts, .settings = settings }, &ps, view, @import("tiles").band.stepOf(@import("tiles").band.displayDenom(zoom, lat)));
    if (shown.len != 0) try drawSigns(a, &ps, view, try live_signs.find(a, shown, groundOf(view, lon, lat, w, h, 0, settings), view.z, ps.asSurface().wantsFar(), null));
    _ = try ps.asSurface().endScene(a);
    try frame.finish();
    return frame;
}

// One chart of a set (an ENC_ROOT, or charts in memory): its cheap metadata, and
// its files when the set holds them. The set gives metadata and features, and no
// pictures, so nothing keeps a parsed chart of a large set.
const LazyCell = struct {
    /// Owned. Empty for a chart that the set reads on demand.
    files: source.Files = .{ .base = &.{} },
    /// Source cell name for the pick report (gpa-owned copy; the host's input bytes
    /// are borrowed only for the open call). "" = unknown.
    name: []const u8 = "",
    bbox: [4]f64, // [west, south, east, north]
    band: bake_enc.Band,
    cscl: i32 = 0, // compilation-scale denominator (peeked; 0 = unknown)
    /// The parsed chart, for a set of one. Its open parses it, so that a chart
    /// that does not read is an error there.
    opened: ?source.Opened = null,
    /// The chart is in `Chart.lost`.
    lost: bool = false,
    noted: bool = false, // stderr has what the chart lacks
    index: usize = 0, // passed to the reader
};

const LazySource = struct {
    cells: []LazyCell,
    reader: ?ChartReadFn = null, // streaming: read a cell's bytes on demand
    reader_user: ?*anyopaque = null,
    // Path-backed streaming (chart-api.md): when the chart was opened from an on-disk
    // ENC_ROOT, this owns the retained Io + Dir + per-cell paths, and the reads
    // use it; freed in deinit. null for byte/reader-supplied streaming.
    path_ctx: ?*PathCtx = null,

    /// The file that a chart comes from, or the name that the caller gave.
    fn fileOf(ls: *const LazySource, lc: *const LazyCell) []const u8 {
        return if (ls.path_ctx) |c| c.paths[lc.index] else lc.name;
    }

    /// Reads the files of a chart and opens it. The caller frees the cell.
    fn open(ls: *LazySource, lc: *const LazyCell) !source.Opened {
        if (ls.path_ctx) |c| {
            var files = try source.read(c.io, gpa, c.dir, c.paths[lc.index], &c.crcs);
            defer files.deinit(gpa);
            return source.open(gpa, files);
        }
        const rd = ls.reader orelse return source.open(gpa, lc.files);
        var cb: ChartBytes = .{};
        if (!rd(ls.reader_user, lc.index, &cb)) return error.ReadFailed;
        defer freeCellBytes(&cb);
        const n = if (cb.updates != null and cb.update_lens != null) cb.update_count else 0;
        const ups = try gpa.alloc([]const u8, n);
        defer gpa.free(ups);
        for (ups, 0..) |*u, k| u.* = cb.updates.?[k][0..cb.update_lens.?[k]];
        const files = try source.Files.fromBytes(gpa, lc.name, cb.base[0..cb.base_len], ups);
        defer gpa.free(files.updates);
        return source.open(gpa, files);
    }
};

// Owned state for a path-backed streaming chart: the retained filesystem handles +
// per-cell base .000 paths (index-aligned with the LazySource cells). Lives for the
// chart's lifetime so cells can be read on demand; freed by deinit via PathCtx.deinit.
const PathCtx = struct {
    threaded: *std.Io.Threaded,
    io: std.Io,
    dir: std.Io.Dir,
    paths: [][]u8, // base .000 path per cell, relative to `dir`
    /// CRC per file from the exchange set's catalogue, keyed by the same
    /// relative path the reads use. Empty when the set has no catalogue, or
    /// when its producer left the CRCs out. Keys are owned.
    ///
    /// The base cells are verified once at open. The update files are read
    /// later, on demand, so their CRCs travel here to be checked at that point
    /// rather than costing a second pass over the whole set.
    crcs: source.Crcs = .empty,

    fn deinit(self: *PathCtx) void {
        for (self.paths) |p| gpa.free(p);
        gpa.free(self.paths);
        var it = self.crcs.keyIterator();
        while (it.next()) |k| gpa.free(k.*);
        self.crcs.deinit(gpa);
        self.dir.close(self.io);
        self.threaded.deinit();
        gpa.destroy(self.threaded);
        gpa.destroy(self);
    }
};

const Backend = union(enum) {
    reader: pmtiles.Reader,
    cell: CellBackend,
    cells: LazySource, // ENC_ROOT: lazy spatial index, parsed/portrayed on demand
};

fn bboxOverlap(a_: [4]f64, b_: [4]f64) bool {
    return a_[0] <= b_[2] and a_[2] >= b_[0] and a_[1] <= b_[3] and a_[3] >= b_[1];
}

// Free the host-malloc'd buffers a streaming reader transferred to us (libc free).
fn freeCellBytes(cb: *ChartBytes) void {
    if (cb.base_len != 0) std.c.free(@ptrCast(@constCast(cb.base)));
    if (cb.updates) |ups| {
        var k: usize = 0;
        while (k < cb.update_count) : (k += 1) std.c.free(@ptrCast(@constCast(ups[k])));
        std.c.free(@ptrCast(@constCast(ups)));
    }
    if (cb.update_lens) |ul| std.c.free(@ptrCast(@constCast(ul)));
}

// ---- path-backed streaming helpers (chart-api.md) --------------------------

fn isDirIo(io: std.Io, path: []const u8) bool {
    var d = std.Io.Dir.cwd().openDir(io, path, .{}) catch return false;
    d.close(io);
    return true;
}

// Peek `relpath`'s bbox+scale; on success append an index-aligned meta + a gpa-owned
// copy of the path. A chart that does not read or has no extent is an error, and
// both lists stay as they were, so meta[i] and paths[i] stay aligned.
fn addPathCell(io: std.Io, dir: std.Io.Dir, relpath: []const u8, metas: *std.ArrayList(ChartMeta), paths: *std.ArrayList([]u8), want_crc: ?u32) !void {
    const bytes = try dir.readFileAlloc(io, relpath, gpa, .limited(MAX_CELL_BYTES));
    defer gpa.free(bytes);
    // S-57 Part 3 3.4: the catalogue may include a CRC per file. A cell whose
    // bytes disagree with it is not the cell the producer published.
    if (want_crc) |want| {
        if (std.hash.Crc32.hash(bytes) != want) return error.WrongCrc;
    }
    const m = peekMeta(bytes) orelse return error.InvalidCell;
    const bb = m.bounds orelse return error.NoExtent;
    const copy = try gpa.dupe(u8, relpath);
    errdefer gpa.free(copy);
    try metas.ensureUnusedCapacity(gpa, 1);
    try paths.append(gpa, copy);
    metas.appendAssumeCapacity(.{ .west = bb[0], .south = bb[1], .east = bb[2], .north = bb[3], .cscl = m.cscl });
}

/// A cell's compilation scale and extent, whichever model it is in.
///
/// s57.peekMeta reads the S-57 DSPM and the raw SG2D/SG3D coordinates. A native
/// S-101 dataset has neither, so it reported no extent and every caller dropped
/// the chart, though source.open parses it. S-101 keeps its display scale on a
/// DataCoverage feature's attributes, which needs the record assembly, so the
/// native branch parses the dataset instead of peeking it. Native charts are the
/// rare path and were being lost outright, so the cost buys correctness.
pub fn peekMeta(bytes: []const u8) ?s57.CellMeta {
    if (s101.dataset.detect(bytes)) {
        var loaded = s101.native.parseDataset(gpa, bytes, &.{}) catch return null;
        defer loaded.cell.deinit();
        return .{ .cscl = loaded.cell.params.cscl, .bounds = loaded.cell.bounds() };
    }
    return s57.peekMeta(gpa, bytes);
}

/// peekMeta of an S-101 chart that is parsed already. Null when the peek must
/// read the bytes: it reads the base alone, and not the updates. The peek of an
/// S-57 chart is cheap.
fn openedMeta(kept: ?*?source.Opened, in: ChartInput) ?s57.CellMeta {
    const o = (kept orelse return null).* orelse return null;
    if (o.adapted == null or in.updates.len > 0) return null;
    return .{ .cscl = o.cell.params.cscl, .bounds = o.cell.bounds() };
}

/// The inventory row for one cell, whichever format it is in.
///
/// s57.peekCellInfo reads an S-57 DSID. An S-101 DSID holds different subfields
/// in those positions, so it produced a row of unrelated strings: the S-100
/// profile name where the cell name goes, the product specification URN as the
/// update number, and two bytes of the file name read as an agency code. A
/// native dataset gets its identity from the S-101 reader instead. Strings are
/// duped into `a`, so the row outlives the bytes it was read from.
fn peekAnyInfo(a: std.mem.Allocator, base: []const u8) ?s57.CellInfo {
    if (!s101.dataset.detect(base)) return s57.peekCellInfo(a, base, &.{});

    const id = s101.dataset.peekIdentity(base) orelse return null;
    const m = peekMeta(base) orelse return null;
    var info = s57.CellInfo{ .scale = m.cscl, .bounds = m.bounds };
    const ext = std.fs.path.extension(id.dsnm);
    info.name = a.dupe(u8, id.dsnm[0 .. id.dsnm.len - ext.len]) catch return null;
    info.edition = a.dupe(u8, id.editionText()) catch return null;
    info.update = a.dupe(u8, id.updateText()) catch return null;
    return info;
}

/// Portray a cell three ways, using the native adapted set (S-101) when present,
/// else the S-57 adapter.
/// The portrayal's national passes as the scene's own type. The two modules
/// state the same pair, and scene has no dependency on portray.
fn nationalPasses(a: std.mem.Allocator, passes: []const portray.LangStreams) []const scene.LangStreams {
    const out = a.alloc(scene.LangStreams, passes.len) catch return &.{};
    for (passes, out) |p, *o| o.* = .{ .lang = p.lang, .streams = p.streams };
    return out;
}

fn portrayVariantsAny(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: ?[]const s101.adapter.Adapted, dir: []const u8) !portray.CellPortrayal {
    // The workers of a bake that have no chart any more run passes of the rules.
    const lent = bake_enc.takeSpare(bake_enc.MAX_TILE_THREADS);
    portray.pass_threads += lent;
    defer {
        portray.pass_threads -= lent;
        bake_enc.giveSpare(lent);
    }
    if (adapted) |ad| return portray.portrayCellVariantsAdapted(arena, cell, ad, dir);
    return portray.portrayCellVariants(arena, cell, dir);
}

fn lazyFreeCell(lc: *LazyCell) void {
    if (lc.opened) |*o| o.cell.deinit();
    if (lc.files.base.len > 0) lc.files.deinit(gpa);
    if (lc.name.len > 0) gpa.free(lc.name);
}

// Resolve the S-101 rules dir: explicit arg, else TILE57_S101_RULES, else "" —
// which uses the rules embedded in the binary (the Lua searcher in lua_shim.c),
// so no on-disk catalogue is required. A non-empty path overrides the embedded
// copy (read from disk).
fn resolveRulesDir(rules_dir: ?[]const u8) []const u8 {
    if (rules_dir) |d| if (d.len > 0) return d;
    if (tg_env_rules()) |dirz| return std.mem.span(dirz);
    return "";
}

/// Why `bytes` are no archive. A source chart has a reason of its own: its first
/// record begins with five digits, and the leader has an L at place 6 (ISO 8211).
fn notArchive(bytes: []const u8) error{ SourceChart, InvalidArchive } {
    if (bytes.len < 24 or bytes[6] != 'L') return error.InvalidArchive;
    for (bytes[0..5]) |c| if (!std.ascii.isDigit(c)) return error.InvalidArchive;
    return error.SourceChart;
}

// Open a PMTiles archive from owned bytes (takes ownership on success, frees on
// failure). Returns null if the bytes are not a valid PMTiles archive.
fn openPmtiles(copy: []u8) !?*Chart {
    const reader = pmtiles.Reader.init(gpa, copy) catch |e| {
        gpa.free(copy);
        return if (e == error.OutOfMemory) error.OutOfMemory else null;
    };
    const src = gpa.create(Chart) catch {
        var r = reader;
        r.deinit();
        gpa.free(copy);
        return error.OutOfMemory;
    };
    src.* = .{ .backend = .{ .reader = reader }, .data = copy, .cache = std.AutoHashMap(u64, []u8).init(gpa) };
    errdefer src.deinit();
    try attachEmbeddedCoverage(src);
    return src;
}

// A per-cell bake embeds the source cell's M_COVR coverage + compilation scale in
// the archive's metadata JSON; surface them on the opened chart so coverage() and
// nativeScale() answer for a baked archive exactly as they did for the live cell.
// An archive without (or with unparseable) coverage attaches nothing. With too little
// memory it is an error: a library leaves out a chart that has no coverage.
fn attachEmbeddedCoverage(src: *Chart) !void {
    const memory = heap.Watch.start();
    attachCoverage(src);
    try memory.check();
}

fn attachCoverage(src: *Chart) void {
    const rd = &src.backend.reader;
    // Gunzip with gpa and free after decode: the JSON TEXT (bigger than the
    // decoded rings) must not sit in the retained coverage arena as garbage.
    const meta = (rd.metadataJson(gpa) catch return) orelse return;
    defer meta.deinit(gpa);
    const json = meta.text;
    if (scene.bakeRevision(json)) |n| src.outdated = n < scene.BAKE_REVISION;
    const cov_arena = gpa.create(std.heap.ArenaAllocator) catch return;
    cov_arena.* = std.heap.ArenaAllocator.init(gpa);
    const a = cov_arena.allocator();
    const drop = struct {
        fn f(ar: *std.heap.ArenaAllocator) void {
            ar.deinit();
            gpa.destroy(ar);
        }
    }.f;
    const cov = (cell_coverage.decodeFromMetadata(a, gpa, json) catch null) orelse return drop(cov_arena);
    src.incomplete = cov.incomplete;
    if (cov.cscl == 0 and cov.cov1.len == 0 and !cov.cancelled) return drop(cov_arena);
    src.cell_cov = cov;
    src.coverage_arena = cov_arena;
}

/// Open a baked PMTiles archive from a file path, mmap'd rather than copied — a
/// whole chart library can be open without being resident (the page cache holds the
/// working set). The mapping is released in deinit; the file must stay in place for
/// the chart's lifetime.
pub fn openPmtilesPath(io: std.Io, path: []const u8) !*Chart {
    var f = std.Io.Dir.cwd().openFile(io, path, .{}) catch return error.NotFound;
    defer f.close(io);
    const st = f.stat(io) catch return error.IoFailed;
    const len: usize = @intCast(st.size);
    if (len == 0) return error.InvalidArchive;
    const map = filemap.mapReadonly(f.handle, len) catch return error.IoFailed;
    errdefer filemap.unmap(map);
    var reader = pmtiles.Reader.initMapped(gpa, map) catch return notArchive(map);
    const src = gpa.create(Chart) catch {
        reader.deinit();
        return error.OutOfMemory;
    };
    src.* = .{ .backend = .{ .reader = reader }, .data_map = map, .cache = std.AutoHashMap(u64, []u8).init(gpa) };
    src.source_path = gpa.dupe(u8, path) catch null;
    errdefer src.deinit();
    try attachEmbeddedCoverage(src);
    return src;
}

// A tile whose data the surface cannot replay renders without that tile's
// features. The render goes on, and this line reports the lost tile, in the
// form the composed path uses.
fn reportTileLost(z: u8, x: u32, y: u32, err: anyerror) void {
    note("TILE LOST z{d}/{d}/{d}: replay FAILED ({s})\n", .{ z, x, y, @errorName(err) });
}

// Parse (+ apply updates) + portray one chart into a CellBackend. Reads the bytes
// but does not take ownership. Portrayal failure is non-fatal (classify() fallback).
fn buildCellBackend(files: source.Files, dir: []const u8) !CellBackend {
    const memory = heap.Watch.start();
    const loaded = try source.open(gpa, files);
    // Use the parsed cell's compilation scale (S-57 DSPM CSCL, or a native S-101
    // chart's DataCoverage display scale) — `peekScale` reads only the S-57 DSPM and
    // returns 0 for native, which would mis-band a native chart in the live compositor.
    var cb = CellBackend{ .cell = loaded.cell, .report = loaded.report, .cscl = loaded.cell.params.cscl };
    errdefer freeCellBackend(&cb);
    const pa = try gpa.create(std.heap.ArenaAllocator);
    pa.* = std.heap.ArenaAllocator.init(gpa);
    cb.portray_arena = pa;
    // Real M_COVR data-coverage polygons for the host to report as chart coverage.
    cb.coverage = cb.cell.mcovrCoverage(pa.allocator());
    if (portrayVariantsAny(pa.allocator(), &cb.cell, loaded.adapted, dir)) |cp| {
        cb.portrayal = cp.base;
        cb.portrayal_plain = cp.plain;
        cb.portrayal_simplified = cp.simplified;
        cb.portrayal_lights = cp.lights;
        cb.dangers = cp.dangers;
        cb.portrayal_national = nationalPasses(pa.allocator(), cp.national);
    } else |e| {
        if (portray.engine != .lua) return e;
        noteMemory(e);
    }
    // Assemble geometry + its projection + per-feature bboxes ONCE (the baker's
    // per-cell caches) so live per-view rendering reuses them across the view's tiles
    // instead of re-assembling + re-projecting + re-processing every feature per tile.
    if (scene.buildGeoCache(pa.allocator(), gpa, &cb.cell)) |g| {
        cb.geo = g;
        var ranks: ?scene.PointRanks = scene.buildPointRanks(gpa, gpa, &cb.cell) catch null;
        defer if (ranks) |*r| r.deinit(gpa);
        const point_ranks: ?*const scene.PointRanks = if (ranks) |*r| r else null;
        cb.geo_world = scene.buildGeoWorld(pa.allocator(), g, point_ranks) catch null;
        // The place of the sign of an area is the same in each view, as in a bake.
        cb.cell.covered = cb.coverage;
        cb.cell.label_cache = scene.buildLabelCache(pa.allocator(), gpa, &cb.cell, g, cb.portrayal) catch null;
        cb.cell.sign_ground = scene.buildSignGround(pa.allocator(), gpa, &cb.cell, g, cb.portrayal) catch null;
        cb.cell.sign_fits = if (pa.allocator().alloc(s57.SignFit, cb.cell.features.len)) |slots| blk: {
            @memset(slots, .{});
            break :blk slots;
        } else |_| null;
        // The drawn lines keep the same points as the areas, as in a bake.
        cb.cell.drawn_boundary = scene.buildDrawnBoundary(pa.allocator(), gpa, &cb.cell, point_ranks) catch null;
        cb.cell.safety_runs = scene.buildSafetyRuns(pa.allocator(), &cb.cell, point_ranks) catch null;
        cb.feat_bbox = scene.buildFeatBBox(pa.allocator(), gpa, &cb.cell, g) catch null;
        if (cb.portrayal) |base| cb.line_cuts = scene.shared_edges.build(pa.allocator(), &cb.cell, .{ .base = base, .plain = cb.portrayal_plain, .dangers = cb.dangers, .geo = g, .ranks = point_ranks }) catch null;
    } else |_| {}
    try memory.check();
    return cb;
}

/// The rules have an allocator of their own, so their lack of memory comes as an error.
fn noteMemory(e: anyerror) void {
    if (e == error.OutOfMemory) heap.fail();
}

fn freeCellBackend(cb: *CellBackend) void {
    if (cb.live) |live| live.deinit(gpa);
    cb.cell.deinit();
    if (cb.portray_arena) |pa| {
        pa.deinit();
        gpa.destroy(pa);
    }
}

/// The files of one ENC cell: a chart from a folder and one out of a zip bake
/// through the same path.
pub const CellFiles = source.Files;

/// The most any single file an exchange set names may claim: a cell, one of its
/// updates, an aux file it references, or the catalogue that lists them. Cells
/// run to a few MiB, so a size past this marks a damaged or hostile set,
/// and the point of a cap is to find that out before allocating rather than
/// after. The zip reads and the on-disk reads share it.
pub const MAX_CELL_BYTES: u64 = source.max_file_bytes;

/// An open ZIP that charts share. It lives until its owner and each chart from it let
/// go, in any order. Only the list of the entries is in memory. When another ZIP comes to
/// the path, a chart that opens or reads its files again gets those of the new ZIP.
pub const ZipSet = struct {
    io: std.Io,
    arc: zipsrc.Archive,
    users: std.atomic.Value(usize) = .init(1),

    pub fn open(io: std.Io, path: []const u8) !*ZipSet {
        const set = try gpa.create(ZipSet);
        errdefer gpa.destroy(set);
        set.* = .{ .io = io, .arc = try zipsrc.Archive.open(gpa, io, path) };
        return set;
    }

    fn retain(set: *ZipSet) void {
        _ = set.users.fetchAdd(1, .monotonic);
    }

    pub fn release(set: *ZipSet) void {
        if (set.users.fetchSub(1, .acq_rel) != 1) return;
        set.arc.deinit();
        gpa.destroy(set);
    }

    /// The files of a chart as the ZIP at the path has them now. A newer ZIP can stand
    /// there since `open`, with one more update, so the list of the entries is compared
    /// after the read. With another list the read goes again, as for a folder.
    fn files(set: *ZipSet, entry: []const u8) !source.Files {
        const first = readIn(set.io, &set.arc, entry);
        const other = set.arc.changed(set.io) catch |e| {
            discard(first);
            return e;
        };
        if (!other) return first;
        discard(first);
        var arc = try zipsrc.Archive.open(gpa, set.io, set.arc.path);
        defer arc.deinit();
        return readIn(set.io, &arc, entry);
    }

    fn readIn(io: std.Io, arc: *const zipsrc.Archive, entry: []const u8) !source.Files {
        return readCellFromZip(io, arc, arc.find(entry) orelse return error.FileNotFound);
    }

    fn discard(got: anyerror!source.Files) void {
        var f = got catch return;
        f.deinit(gpa);
    }

    fn read(ctx: *anyopaque, entry: []const u8) anyerror!source.Files {
        const set: *ZipSet = @ptrCast(@alignCast(ctx));
        return set.files(entry);
    }

    fn drop(ctx: *anyopaque) void {
        release(@ptrCast(@alignCast(ctx)));
    }
};

/// `source.read` out of a zip: the base entry plus its updates, each
/// inflated on its own. Nothing is written to disk and nothing larger than one
/// cell is held.
pub fn readCellFromZip(io: std.Io, arc: *const zipsrc.Archive, idx: usize) !CellFiles {
    const base = try arc.readAlloc(gpa, io, idx, MAX_CELL_BYTES);
    errdefer gpa.free(base);
    const name = try gpa.dupe(u8, std.fs.path.basename(arc.entries[idx].name));
    errdefer gpa.free(name);

    const files = try filesInZip(io, arc, idx, base);
    defer gpa.free(files);
    const up_idx = try arc.updatesFor(gpa, idx, files);
    defer gpa.free(up_idx);
    const updates = try gpa.alloc(source.Update, up_idx.len);
    var n: usize = 0;
    errdefer {
        for (updates[0..n]) |u| {
            gpa.free(u.name);
            if (u.bytes) |b| gpa.free(b);
        }
        gpa.free(updates);
    }
    // One bound for the chart: small entries can expand to a thousand big updates.
    var left = MAX_CELL_BYTES - base.len;
    for (up_idx) |ui| {
        const un = try gpa.dupe(u8, std.fs.path.basename(arc.entries[ui].name));
        updates[n] = .{ .name = un, .number = source.fileNumber(un) orelse 0, .bytes = null, .fault = .unreadable };
        n += 1;
        // An entry with a wrong CRC does not read. The chart stays, and its
        // report names the file.
        updates[n - 1].bytes = arc.readAlloc(gpa, io, ui, left) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.ChecksumMismatch => blk: {
                updates[n - 1].fault = .wrong_crc;
                break :blk null;
            },
            else => null,
        };
        if (updates[n - 1].bytes) |b| left -= b.len;
    }
    return .{ .name = name, .base = base, .updates = updates, .looked = source.fileNumber(name) == 0 };
}

/// The twin of `source.folders` for a zip: the entries in the folders of a chart,
/// with none from a folder that has a base of another edition. Free with `gpa`.
fn filesInZip(io: std.Io, arc: *const zipsrc.Archive, idx: usize, base: []const u8) ![]usize {
    const path = std.fs.path;
    const files = try arc.filesOf(gpa, idx);
    errdefer gpa.free(files);
    const name = path.basename(arc.entries[idx].name);
    var others: std.StringHashMapUnmanaged(void) = .empty; // the folders to leave out
    defer others.deinit(gpa);
    for (files) |k| {
        const at = arc.entries[k].name;
        if (k == idx or !std.mem.eql(u8, path.basename(at), name)) continue;
        const bytes = arc.readAlloc(gpa, io, k, MAX_CELL_BYTES) catch |e| if (e == error.OutOfMemory) return e else "";
        defer gpa.free(bytes);
        if (!source.sameEdition(base, bytes)) try others.put(gpa, path.dirname(at) orelse "", {});
    }
    var n: usize = 0;
    for (files) |k| {
        if (others.contains(path.dirname(arc.entries[k].name) orelse "")) continue;
        files[n] = k;
        n += 1;
    }
    return gpa.realloc(files, n);
}

/// The directory to write a chart's referenced files into, or null when the
/// caller did not give this chart a directory of its own.
///
/// A cell's .TXT and pictures are named per exchange set, not per chart —
/// US1EEZ3M references US1EEZ3A.TXT — so several charts baked flat into one
/// directory would share a manifest and overwrite each other's. Rather than
/// guess, the rule is explicit: aux files are written only when the archive
/// sits in a directory named for the chart (<out>/US1EEZ3M/US1EEZ3M.pmtiles),
/// which is the exchange set's own shape and what tile57_aux_open expects.
fn auxDirFor(out_path: []const u8, stem: []const u8) ?[]const u8 {
    const dir = std.fs.path.dirname(out_path) orelse return null;
    if (!std.mem.eql(u8, std.fs.path.basename(dir), stem)) return null;
    return dir;
}

/// Write the text and pictures a cell references beside its baked archive, out
/// of the cell's own directory in the archive. Best-effort: a chart still
/// draws without its caution notes, so a failure here is not a bake failure.
fn writeAuxFromZip(io: std.Io, arc: *const zipsrc.Archive, idx: usize, out_path: []const u8, names: *const auxfiles.Names) void {
    const stem = std.fs.path.stem(std.fs.path.basename(arc.entries[idx].name));
    const dst = auxDirFor(out_path, stem) orelse return;

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = std.ArrayList(auxfiles.File).empty;
    const base = arc.readAlloc(a, io, idx, MAX_CELL_BYTES) catch return;
    const at = filesInZip(io, arc, idx, base) catch return;
    defer gpa.free(at);
    for (at) |si| {
        const name = arc.entries[si].name;
        if (!auxfiles.isContent(name) or !(names.has(a, name) catch continue)) continue;
        const bytes = arc.readAlloc(a, io, si, auxfiles.max_file_bytes) catch continue;
        putAux(a, &files, .{ .owner = stem, .name = name, .bytes = bytes }) catch continue;
    }
    noteMissing(a, stem, names, files.items);
    _ = auxfiles.writeDir(io, a, dst, files.items) catch |err|
        std.debug.print("AUX LOST {s}: write FAILED ({s})\n", .{ dst, @errorName(err) });
}

/// Names the texts and pictures that the chart names and that are not beside it. A
/// host then has no text for the caution that points at one.
fn noteMissing(a: std.mem.Allocator, chart: []const u8, names: *const auxfiles.Names, files: []const auxfiles.File) void {
    const line = (names.missing(a, files) catch return) orelse return;
    note("FILES MISSING {s}: {s}\n", .{ chart, line });
}

/// Adds a file. The text that comes with a later update takes the place of the one
/// before it.
fn putAux(a: std.mem.Allocator, files: *std.ArrayList(auxfiles.File), file: auxfiles.File) !void {
    const name = std.fs.path.basename(file.name);
    for (files.items) |*f| {
        if (std.mem.eql(u8, std.fs.path.basename(f.name), name)) {
            f.* = file;
            return;
        }
    }
    try files.append(a, file);
}

/// The same, for a cell read from a directory. The directory can be any folder
/// of a person, so a file that the cell does not name stays there.
fn writeAuxFromDir(io: std.Io, cell_path: []const u8, out_path: []const u8, names: *const auxfiles.Names) void {
    const stem = std.fs.path.stem(std.fs.path.basename(cell_path));
    const dst = auxDirFor(out_path, stem) orelse return;

    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var files = std.ArrayList(auxfiles.File).empty;
    for (source.folders(io, a, std.Io.Dir.cwd(), cell_path) catch return) |at| {
        var dir = std.Io.Dir.cwd().openDir(io, if (at.len > 0) at else ".", .{ .iterate = true }) catch continue;
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch null) |ent| {
            if (ent.kind != .file or !auxfiles.isContent(ent.name) or !(names.has(a, ent.name) catch continue)) continue;
            // The iterator reuses its name buffer, so both the name and the bytes
            // must be copied before the next step.
            const name = a.dupe(u8, ent.name) catch continue;
            const bytes = dir.readFileAlloc(io, name, a, .limited(auxfiles.max_file_bytes)) catch continue;
            putAux(a, &files, .{ .owner = stem, .name = name, .bytes = bytes }) catch continue;
        }
    }
    noteMissing(a, stem, names, files.items);
    _ = auxfiles.writeDir(io, a, dst, files.items) catch |err|
        std.debug.print("AUX LOST {s}: write FAILED ({s})\n", .{ dst, @errorName(err) });
}

/// Bake a SINGLE .000 cell (+ updates) to a PMTiles archive over its NATIVE band's
/// zoom range (`bandZooms(bandOf(cscl))`) and nothing else — the composite model bakes
/// each cell at its own compilation scale; the stitcher combines them and handles any
/// cross-band zoom expansion. Returns the bytes (gpa-owned; free with tile57_free).
/// A chart that gives no tile is an error.
///
/// The archive metadata embeds the cell's own coverage (M_COVR + cscl + date/name),
/// so the composite stitcher rebuilds the ownership partition from the baked archives
/// without re-parsing the .000. Read it back with `decodedCoverageFromArchive`.
pub fn bakeChartBytes(cell_path: []const u8, rules_dir: ?[]const u8) !?[]u8 {
    return bakeChartBytesOpts(cell_path, rules_dir, .{}, null);
}

/// The options of a bake to files.
pub const BakeOptions = struct {
    /// Write the text and pictures each chart references beside its archive.
    aux: bool = true,
    /// Write the S-57 feature-to-feature links into the tile properties:
    /// `LNAM` (the feature's long name) and `LNAM_REFS` (the long names that
    /// its FFPT pointers name, comma-joined), in the forms of GDAL's S-57
    /// driver. Off by default, so the default tiles do not change.
    feature_links: bool = false,
};

fn bakeChartBytesOpts(cell_path: []const u8, rules_dir: ?[]const u8, opts: BakeOptions, names: ?*auxfiles.Names) !?[]u8 {
    var threaded: std.Io.Threaded = .init(gpa, .{});
    defer threaded.deinit();
    var cf = try source.read(threaded.io(), gpa, std.Io.Dir.cwd(), cell_path, null);
    defer cf.deinit(gpa);
    return bakeCellFilesOpts(&cf, cell_path, rules_dir, opts, names);
}

/// `bakeChartBytes` for a cell ALREADY IN MEMORY. `cell_name` is the cell's
/// name — a path or a zip entry name; only its stem is read, as the ownership
/// tie-break and the pick report's source-cell badge. Nothing is read from
/// disk, so this is the entry point for a cell inflated straight out of an
/// archive.
pub fn bakeCellFiles(cf: *const CellFiles, cell_name: []const u8, rules_dir: ?[]const u8) !?[]u8 {
    return bakeCellFilesOpts(cf, cell_name, rules_dir, .{}, null);
}

/// `names` gets the files that the cell names after its updates (gpa-owned).
fn bakeCellFilesOpts(cf: *const CellFiles, cell_name: []const u8, rules_dir: ?[]const u8, opts: BakeOptions, names: ?*auxfiles.Names) !?[]u8 {
    // Populate the read-only portrayal globals (feature catalogue + complex-linestyle table)
    // before portraying: without them, complex lines fall back to plain geometry and their S-52
    // linestyle is dropped from the tile. Idempotent; in the parallel batch path bakeChartsParallel
    // has already warmed up before spawning workers, so this is a no-op there (and race-free).
    const memory = heap.Watch.start();
    warmup();
    return wholeBake(memory, bakeFilesNow(cf, cell_name, rules_dir, opts, names, .tiles));
}

/// The bytes of a picture that began with `memory`, or an error after an allocation
/// that failed: the picture can lack a danger then.
fn wholePicture(memory: heap.Watch, picture: anytype) (error{ OutOfMemory, TileGen })![]u8 {
    memory.check() catch |e| {
        if (picture) |bytes| gpa.free(bytes) else |_| {}
        return e;
    };
    return picture;
}

/// The error of a picture that began with `memory` and stops at `e`.
fn pictureError(memory: heap.Watch, e: anyerror) error{ OutOfMemory, TileGen } {
    memory.check() catch |none| return none;
    return if (e == error.OutOfMemory) error.OutOfMemory else error.TileGen;
}

/// The result of a bake that began with `memory`. After an allocation that failed, it is
/// that error, and not the archive or the error that came from it.
fn wholeBake(memory: heap.Watch, baked: anytype) @TypeOf(baked) {
    errdefer if (baked) |out| (if (out) |bytes| gpa.free(bytes)) else |_| {};
    try memory.check();
    return baked;
}

fn bakeFilesNow(cf: *const CellFiles, cell_name: []const u8, rules_dir: ?[]const u8, opts: BakeOptions, names: ?*auxfiles.Names, until: @FieldType(Sidecar, "until")) !?[]u8 {
    // Capture coverage for the embedded sidecar. The bake below goes on with the
    // same parsed cell (Sidecar.opened). The stem is the
    // ownership tie-break name — matches the coverage loader.
    var cov_arena = std.heap.ArenaAllocator.init(gpa);
    defer cov_arena.deinit();
    // Parse native-aware (S-101 or S-57): the band scale + the archive's coverage
    // sidecar both come from the real cell, so a native S-101 chart bands by its
    // DataCoverage display scale (not the S-57-misparsed cscl=0 approach default).
    // The dataset stem is the ownership tie-break name AND the pick-report's
    // "source cell" badge — pass it into the tile bake below (bakeArchive borrows
    // it for cell.name), or every feature's `cell` prop bakes empty.
    const stem = std.fs.path.stem(std.fs.path.basename(cell_name));
    var kept: ?source.Opened = try source.open(gpa, cf.*);
    defer if (kept) |*o| o.cell.deinit();
    const opened = &kept.?;
    if (until != .ready) noteReport(opened.report, stem); // its outline said it
    if (!opened.cell.cancelled) if (opened.cell.bounds()) |b| {
        // A chart over the 180th meridian goes on past it, and has a part on this side.
        if (b[1] > 90 or b[3] < -90 or b[0] > 180 or b[2] < -180) return error.OutsideWorld;
        if (b[1] > tile.max_lat or b[3] < -tile.max_lat) return error.NearPole;
    };
    if (names) |n| {
        for (opened.cell.features) |f| for (f.attrs) |at| try n.add(gpa, at.value);
        for (opened.cell.file_names) |v| try n.add(gpa, v);
    }
    const cscl = opened.cell.params.cscl;
    const band: u8 = @backingInt(bake_enc.bandOf(cscl));
    const cc = scene.coverage.fromCell(cov_arena.allocator(), &opened.cell, stem, band);
    const side: Sidecar = .{
        .coverage = scene.coverage.encodeJson(cov_arena.allocator(), cc) catch null,
        .source = try opened.report.json(cov_arena.allocator()),
        .cancelled = opened.cell.cancelled,
        .opened = &kept,
        .until = until,
    };

    // The cell's band window, plus the extend_min fill DOWN to z0: sub-band tiles
    // (scamin-thinned by the scene cull) let the compositor pull this cell up into
    // coarser zooms where nothing coarser covers — a harbor-only region still
    // shows land and coast at z4. No overscale above the window.
    const zr = bake_enc.bandZooms(bake_enc.bandOf(cscl));
    // As source.open: a file that did not read keeps its place.
    const updates = try cov_arena.allocator().alloc([]const u8, cf.updates.len);
    for (updates, cf.updates) |*b, u| b.* = u.bytes orelse "";
    const cell_in = [_]ChartInput{.{ .base = cf.base, .updates = updates, .name = stem }};
    return try bakeArchiveOpts(&cell_in, resolveRulesDir(rules_dir), 0, zr.max, .mlt, true, opts.feature_links, null, null, side) orelse error.NoTiles;
}

// ---- parallel batch cell-bake -------------------------------------------------
// Bake many cells to their own per-cell PMTiles concurrently. The engine returns BYTES only — it
// never touches an output directory; the host writes each archive into the cache it manages. Each
// concurrent bake holds a whole cell's parse + portray + raster working set, so `workers` is a
// MEMORY bound (keep it small), not a core count.

// MAX_BAKE_WORKERS is a hard ceiling on batch-bake threads; the host normally passes far fewer.
const MAX_BAKE_WORKERS = 32;

const BakeCtx = struct {
    next: std.atomic.Value(usize),
    paths: []const []const u8,
    rules_dir: ?[]const u8,
    out: []?[]u8,
};

fn bakeCellWorker(ctx: *BakeCtx) void {
    // One cell per thread, and the tiles of a cell on that thread: W workers stay W threads,
    // never W x cpus.
    while (true) {
        const i = ctx.next.fetchAdd(1, .monotonic);
        if (i >= ctx.paths.len) return;
        ctx.out[i] = bakeChartBytes(ctx.paths[i], ctx.rules_dir) catch |e| blk: {
            noteLost(ctx.paths[i], e);
            break :blk null;
        };
    }
}

/// Bake each cell in `paths` (a .000 path; its .001.. updates auto-read) to its own native-scale
/// PMTiles bytes IN PARALLEL across up to `workers` threads, writing cell i's archive to out[i]
/// (caller owns it — free each with freeBytes) or leaving it null when that cell produced nothing
/// or failed. out.len must equal paths.len. Race-free: warms up the process globals first, then
/// each bakeChartBytes is independent (thread-safe allocator, thread-local portrayal context).
/// `workers` is clamped to [1, min(paths.len, MAX_BAKE_WORKERS)] and is a MEMORY bound.
pub fn bakeChartsParallel(paths: []const []const u8, rules_dir: ?[]const u8, workers: usize, out: []?[]u8) void {
    std.debug.assert(out.len == paths.len);
    for (out) |*o| o.* = null;
    if (paths.len == 0) return;
    warmup(); // idempotent — populate the read-only globals before any worker touches them
    var ctx = BakeCtx{ .next = std.atomic.Value(usize).init(0), .paths = paths, .rules_dir = rules_dir, .out = out };
    var n = @min(@max(workers, 1), paths.len);
    if (n > MAX_BAKE_WORKERS) n = MAX_BAKE_WORKERS;
    // Single-threaded build (wasm): spawn is a compile error, so the comptime
    // condition prunes the fan-out and this thread bakes every cell.
    if (@import("builtin").single_threaded or n <= 1) return bakeCellWorker(&ctx);
    var threads: [MAX_BAKE_WORKERS]std.Thread = undefined;
    var spawned: usize = 0;
    while (spawned < n - 1) : (spawned += 1) {
        threads[spawned] = rank.spawn(.{}, bakeCellWorker, .{&ctx}) catch break;
    }
    bakeCellWorker(&ctx); // this thread participates too
    for (threads[0..spawned]) |t| t.join();
}

// ---- parallel batch cell-bake TO FILES (the host-cache path) -------------------
// Same parallel bake, but the engine WRITES each cell's PMTiles to a caller-provided path and
// frees it right after — so a host never holds N archives (peak memory ~ the worker count). The
// APP owns the cache: it names every out_path, so distinct library consumers don't clash. A
// <out_path>.sha content-hash sidecar is written beside each archive for the host's cache token.

/// Progress callback: invoked with (ctx, done, total) after each cell is processed, so a host can
/// drive an import progress bar. It may be called CONCURRENTLY from worker threads (done arrives
/// monotonically per fetch but can be delivered slightly out of order), so the callback must be
/// thread-safe. Null to skip.
///
/// Returns true to continue, false to CANCEL the bake: no further cell is picked up, but the cells
/// already in flight run to completion (a bake is not interruptible mid-cell), so the bake unwinds
/// within ~one cell's bake time rather than instantly. Every archive already written is complete, so
/// the incremental skip in bakeTree lets a later run resume. A host with no cancel returns true.
pub const BakeProgress = ?*const fn (?*anyopaque, u32, u32) callconv(.c) bool;

/// Per-chart LABEL callback: invoked with (ctx, index) after in_paths[index] finishes, so a caller
/// that owns the input list can name the chart just baked. Charts bake concurrently, so the
/// count-only progress callback cannot say WHICH chart a step belongs to. It takes the progress
/// context and has the same concurrency contract as BakeProgress: called from worker threads, out
/// of order, so it must be thread-safe. Null to skip.
pub const BakeLabel = ?*const fn (?*anyopaque, u32) callconv(.c) void;

const BakeFileCtx = struct {
    next: std.atomic.Value(usize),
    /// The threads that make the tiles of one chart (bake_enc.tile_threads).
    tile_threads: usize = 1,
    /// The workers with no chart (bake_enc.spare).
    spare: std.atomic.Value(usize) = .init(0),
    /// Cell paths, or — when `zip` is set — names of entries inside it.
    in_paths: []const []const u8,
    out_paths: []const []const u8,
    rules_dir: ?[]const u8,
    /// The archive the cells are read out of, or null to read from disk. The
    /// archive is immutable once opened and every read opens its own handle,
    /// so all the workers share this one.
    zip: ?*const zipsrc.Archive = null,
    io: std.Io,
    ok: []bool,
    ms: []i64, // per-cell wall time — the bake profiles itself (slowest cells printed at the end)
    progress: BakeProgress,
    progress_ctx: ?*anyopaque,
    label: BakeLabel,
    done: std.atomic.Value(u32),
    /// Set when a progress callback returned false; every worker drains out at its next cell.
    cancel: std.atomic.Value(bool),
    /// CRC per file from the exchange set's catalogue, keyed as `in_paths`
    /// names them. Empty when the set published none, or when reading from an
    /// archive, where every entry is checked against its own CRC as it
    /// inflates. Read-only once the workers start.
    crcs: source.Crcs = .empty,
    opts: BakeOptions = .{},
};

fn bakeOneToFile(ctx: *BakeFileCtx, i: usize) void {
    const t0 = std.Io.Clock.awake.now(ctx.io);
    defer {
        const t1 = std.Io.Clock.awake.now(ctx.io);
        ctx.ms[i] = @intCast(@divTrunc(t1.nanoseconds - t0.nanoseconds, 1_000_000));
    }
    // From the archive or from disk — the bake below cannot tell which.
    var zip_idx: ?usize = null;
    var names = auxfiles.Names{};
    defer names.deinit(gpa);
    const arc = blk: {
        if (ctx.zip) |z| {
            const idx = z.find(ctx.in_paths[i]) orelse return;
            zip_idx = idx;
            var cf = readCellFromZip(ctx.io, z, idx) catch |e| return noteLost(ctx.in_paths[i], e);
            defer cf.deinit(gpa);
            break :blk (bakeCellFilesOpts(&cf, ctx.in_paths[i], ctx.rules_dir, ctx.opts, &names) catch |e| return noteLost(ctx.in_paths[i], e)) orelse return;
        }
        break :blk (bakeChartBytesOpts(ctx.in_paths[i], ctx.rules_dir, ctx.opts, &names) catch |e| return noteLost(ctx.in_paths[i], e)) orelse return;
    };
    defer freeBytes(arc);
    // The files this cell references, beside it — a pick report resolves
    // TXTDSC by name, so a chart without them answers "see US1EEZ3A.TXT" and
    // cannot show it.
    if (ctx.opts.aux) {
        if (zip_idx) |idx| {
            writeAuxFromZip(ctx.io, ctx.zip.?, idx, ctx.out_paths[i], &names);
        } else {
            writeAuxFromDir(ctx.io, ctx.in_paths[i], ctx.out_paths[i], &names);
        }
    }
    // The archive comes last: with it the chart counts as ready, and a run that
    // was stopped before has to do this chart again.
    zipsrc.writeWhole(ctx.io, ctx.out_paths[i], arc) catch |e| return noteLost(ctx.out_paths[i], e);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(arc, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    var sha_buf: [std.fs.max_path_bytes + 8]u8 = undefined;
    if (std.fmt.bufPrint(&sha_buf, "{s}.sha", .{ctx.out_paths[i]})) |sha_path| {
        std.Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = sha_path, .data = &hex }) catch {};
    } else |_| {}
    ctx.ok[i] = true;
}

fn bakeFileWorker(ctx: *BakeFileCtx) void {
    // Fewer charts than workers: the workers with no chart make tiles of the charts
    // that are there. The count of threads stays that of the workers.
    bake_enc.tile_threads = ctx.tile_threads;
    defer bake_enc.tile_threads = 1;
    portray.pass_threads = ctx.tile_threads;
    defer portray.pass_threads = 1;
    // No chart is left for this worker at its end: its threads help the charts
    // that other workers still make.
    bake_enc.spare = &ctx.spare;
    defer {
        bake_enc.spare = null;
        _ = ctx.spare.fetchAdd(ctx.tile_threads, .monotonic);
    }
    while (true) {
        if (ctx.cancel.load(.monotonic)) return; // a peer's progress callback said stop
        const i = ctx.next.fetchAdd(1, .monotonic);
        if (i >= ctx.in_paths.len) return;
        // A file that fails its catalogue CRC has already named itself, so it
        // is not baked and does not draw the generic loss line below.
        const verified = ctx.crcs.count() == 0 or catalogVerified(ctx.io, ctx.in_paths[i], &ctx.crcs);
        if (verified) bakeOneToFile(ctx, i);
        // The label names a chart that was written. It fired for every cell
        // before, so a host printed a finished chart for one that failed.
        if (ctx.ok[i]) {
            if (ctx.label) |lb| lb(ctx.progress_ctx, @intCast(i));
        } else if (verified) {
            note("CHART LOST {s}: bake produced no archive\n", .{ctx.in_paths[i]});
        }
        const d = ctx.done.fetchAdd(1, .monotonic) + 1; // attempted count (smooth progress)
        if (ctx.progress) |cb| {
            if (!cb(ctx.progress_ctx, d, @intCast(ctx.in_paths.len))) {
                ctx.cancel.store(true, .monotonic);
                return;
            }
        }
    }
}

/// Bake each in_paths[i] in parallel (up to `workers` threads) and WRITE its PMTiles to
/// out_paths[i] (plus an <out_path>.sha content-hash sidecar), freeing each archive right after
/// the write — so the host never holds N archives (peak memory ~ the worker count). The app owns
/// the cache and names every out_path. `progress(progress_ctx, done, total)` fires (serialised)
/// after each cell and may CANCEL by returning false (see BakeProgress); `label(progress_ctx, i)`
/// fires beside it and names the chart that finished. Race-free (warms up first; each bake is
/// independent). Returns the count written — fewer than in_paths.len when cancelled.
///
/// `opts.aux` writes the text and pictures each cell references beside its
/// archive (see auxDirFor for when that is possible). `opts.feature_links`
/// writes the S-57 feature links into the tiles (see BakeOptions).
pub fn bakeChartsToFiles(io: std.Io, in_paths: []const []const u8, out_paths: []const []const u8, rules_dir: ?[]const u8, workers: usize, progress: BakeProgress, progress_ctx: ?*anyopaque, label: BakeLabel, opts: BakeOptions) usize {
    return bakeToFiles(io, null, in_paths, out_paths, rules_dir, workers, progress, progress_ctx, label, opts);
}

/// `bakeChartsToFiles` reading every cell STRAIGHT OUT of `arc`: `names` are
/// entry names inside the archive rather than paths, and nothing is unzipped
/// — each cell and its updates are inflated when their turn comes and freed
/// with the archive they bake into. Workers pull from one open archive
/// concurrently, so this runs at the same rate as the on-disk bake.
///
/// A name the archive does not hold is skipped, like a cell that fails to
/// bake: *out_baked counts what was written.
pub fn bakeZipChartsToFiles(io: std.Io, arc: *const zipsrc.Archive, names: []const []const u8, out_paths: []const []const u8, rules_dir: ?[]const u8, workers: usize, progress: BakeProgress, progress_ctx: ?*anyopaque, label: BakeLabel, opts: BakeOptions) usize {
    return bakeToFiles(io, arc, names, out_paths, rules_dir, workers, progress, progress_ctx, label, opts);
}

fn bakeToFiles(io: std.Io, zip: ?*const zipsrc.Archive, in_paths: []const []const u8, out_paths: []const []const u8, rules_dir: ?[]const u8, workers: usize, progress: BakeProgress, progress_ctx: ?*anyopaque, label: BakeLabel, opts: BakeOptions) usize {
    std.debug.assert(out_paths.len == in_paths.len);
    if (in_paths.len == 0) return 0;
    warmup();
    const ok = gpa.alloc(bool, in_paths.len) catch return 0;
    defer gpa.free(ok);
    @memset(ok, false);
    const cell_ms = gpa.alloc(i64, in_paths.len) catch return 0;
    defer gpa.free(cell_ms);
    @memset(cell_ms, 0);
    // A zip entry is checked against its own CRC as it inflates, so the
    // catalogue lookup is for the on-disk bake only.
    var crcs = if (zip == null) catalogCrcsFor(io, in_paths) else source.Crcs.empty;
    defer freeCrcMap(&crcs);
    // A producer can leave out the CRC of a chart. But a chart with no check looks
    // like one that passed it, so the bake says how many there are.
    const unchecked = countWithoutCrc(in_paths, &crcs);
    if (unchecked > 0) note("CRC NOT CHECKED: the catalogue gives no CRC for {d} of {d} charts\n", .{ unchecked, in_paths.len });
    var ctx = BakeFileCtx{ .next = std.atomic.Value(usize).init(0), .in_paths = in_paths, .out_paths = out_paths, .rules_dir = rules_dir, .zip = zip, .io = io, .ok = ok, .ms = cell_ms, .progress = progress, .progress_ctx = progress_ctx, .label = label, .done = std.atomic.Value(u32).init(0), .cancel = std.atomic.Value(bool).init(false), .opts = opts, .crcs = crcs };
    var n = @min(@max(workers, 1), in_paths.len);
    if (n > MAX_BAKE_WORKERS) n = MAX_BAKE_WORKERS;
    ctx.tile_threads = @max(@min(workers, MAX_BAKE_WORKERS) / n, 1);
    // The workers that this division leaves over help from the start.
    ctx.spare = .init(@min(workers, MAX_BAKE_WORKERS) -| n * ctx.tile_threads);
    // The comptime lhs prunes the spawn branch on a single-threaded build (wasm).
    if (@import("builtin").single_threaded or n <= 1) {
        bakeFileWorker(&ctx);
    } else {
        var threads: [MAX_BAKE_WORKERS]std.Thread = undefined;
        var spawned: usize = 0;
        while (spawned < n - 1) : (spawned += 1) threads[spawned] = rank.spawn(.{}, bakeFileWorker, .{&ctx}) catch break;
        bakeFileWorker(&ctx);
        for (threads[0..spawned]) |t| t.join();
    }
    var count: usize = 0;
    for (ok) |o| {
        if (o) count += 1;
    }
    // The bake profiles itself: total per-cell work and the slowest cells,
    // every run — 'the bake is slow' must never again need external tooling
    // to answer WHERE.
    {
        var total: i64 = 0;
        for (cell_ms) |m| total += m;
        note("bake profile: {d} cells, {d} ms cell-work total\n", .{ in_paths.len, total });
        var shown: usize = 0;
        while (shown < 10) : (shown += 1) {
            var best: usize = 0;
            var best_ms: i64 = -1;
            for (cell_ms, 0..) |m, mi| {
                if (m > best_ms) {
                    best_ms = m;
                    best = mi;
                }
            }
            if (best_ms <= 0) break;
            note("  slow cell: {d} ms  {s}\n", .{ best_ms, in_paths[best] });
            cell_ms[best] = -1;
        }
    }
    return count;
}

/// Walk `in_dir` for S-57 base cells (*.000) and bake each, IN PARALLEL, to the SAME relative path
/// under `out_dir` with a .pmtiles extension (in_dir/d1/US4CT1AA.000 -> out_dir/d1/US4CT1AA.pmtiles),
/// plus an <out>.sha sidecar. Output subdirs are created as needed. `in_dir` is the source ENC data;
/// `out_dir` is the caller's own cache (it owns the location + names, so consumers don't clash). The
/// engine writes + frees each archive, so the host never holds N in memory. `progress` fires per
/// cell (serialised) for an import progress bar and may CANCEL by returning false (see
/// BakeProgress). INCREMENTAL: a cell whose mirrored archive is already at least as new as its whole
/// input (.000 + update chain) is skipped, so a re-run over an unchanged tree bakes nothing — and a
/// run that resumes a cancelled one only bakes what the cancel left undone. Returns the count baked
/// THIS run; errors if `in_dir` is unreadable.
/// The CRCs an exchange set's catalogue gives, keyed by path the way
/// `in_paths` names each cell, so a bake can check a file against the value
/// the set publishes for it.
///
/// S-57 Part 3 puts CATALOG.031 at the exchange set's root, with the cells
/// beside it or in folders below: ENC_ROOT/CHART, or ENC_ROOT/OFFICE/CHART/EDITION/
/// UPDATE. So a cell's own directory and the four above it are the places to look, and
/// the nearest catalogue counts. Each catalogue found is parsed once,
/// however many cells it covers. An empty result means the set published no
/// catalogue, which S-57 allows, and the bake proceeds unchecked as before.
fn catalogCrcsFor(io: std.Io, in_paths: []const []const u8) source.Crcs {
    var out: source.Crcs = .empty;
    var roots: std.StringArrayHashMapUnmanaged(void) = .empty;
    defer roots.deinit(gpa);

    for (in_paths) |p| {
        var next = std.fs.path.dirname(p);
        for (0..5) |_| {
            const root = next orelse break;
            next = std.fs.path.dirname(root);
            roots.put(gpa, root, {}) catch continue;
        }
    }
    // The longest path first: of two catalogues above a chart, that is the nearest.
    std.mem.sort([]const u8, roots.keys(), {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return x.len > y.len;
        }
    }.lt);
    for (roots.keys()) |root| {
        const cat = std.fs.path.join(gpa, &.{ root, "CATALOG.031" }) catch continue;
        defer gpa.free(cat);
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, cat, gpa, .limited(MAX_CELL_BYTES)) catch continue;
        defer gpa.free(bytes);
        var carena = std.heap.ArenaAllocator.init(gpa);
        defer carena.deinit();
        const entries = s57.parseCatalog(carena.allocator(), bytes) orelse continue;
        for (entries) |e| {
            const want = s57.catalogCrc(e.crcs) orelse continue;
            const key = std.fs.path.join(gpa, &.{ root, e.path }) catch continue;
            const slot = out.getOrPut(gpa, key) catch {
                gpa.free(key);
                continue;
            };
            if (slot.found_existing) gpa.free(key) else slot.value_ptr.* = want;
        }
    }
    return out;
}

fn freeCrcMap(m: *source.Crcs) void {
    var it = m.keyIterator();
    while (it.next()) |k| gpa.free(k.*);
    m.deinit(gpa);
}

/// The number of the charts that a bake cannot check, while the catalogue has CRCs for
/// other files. 0 when no catalogue gives a CRC: then there is nothing to check.
fn countWithoutCrc(in_paths: []const []const u8, crcs: *const source.Crcs) usize {
    if (crcs.count() == 0) return 0;
    var n: usize = 0;
    for (in_paths) |p| n += @intFromBool(!crcs.contains(p));
    return n;
}

/// True when the cell at `path` and each of its updates match the CRC the
/// catalogue gives. A file the catalogue gives no CRC for passes, the case
/// S-57 lets a producer leave out.
///
/// A damaged update fails the whole cell rather than truncating its chain: the
/// bake writes one archive per cell, and an archive built to an earlier update
/// than the set names cannot be told apart from a complete one afterwards. The
/// serve path keeps the cell and stops the chain instead, because a mariner
/// underway needs the chart already in hand.
fn catalogVerified(io: std.Io, path: []const u8, crcs: *const source.Crcs) bool {
    const check = struct {
        fn one(io_: std.Io, p: []const u8, m: *const source.Crcs) bool {
            const want = m.get(p) orelse return true;
            const bytes = std.Io.Dir.cwd().readFileAlloc(io_, p, gpa, .limited(MAX_CELL_BYTES)) catch {
                note("CHART LOST {s}: did not read\n", .{p});
                return false;
            };
            defer gpa.free(bytes);
            const got = std.hash.Crc32.hash(bytes);
            if (got != want) {
                note("CHART LOST {s}: catalogue CRC is {x:0>8}, file is {x:0>8}\n", .{ p, want, got });
                return false;
            }
            return true;
        }
    }.one;

    if (!check(io, path, crcs)) return false;
    if (!std.mem.endsWith(u8, path, ".000")) return true;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const updates = source.updateFiles(io, arena.allocator(), std.Io.Dir.cwd(), path) catch return true;
    for (updates) |u| if (!check(io, u.path, crcs)) return false;
    return true;
}

/// Names each update that no chart of `paths` gets.
pub fn noteWithoutBase(a: std.mem.Allocator, paths: []const []const u8) void {
    for (source.withoutBase(a, paths) catch return) |p|
        note("UPDATE NOT USED {s}: the base chart (.000) is not in its folder\n", .{p});
}

pub fn bakeTree(io: std.Io, in_dir: []const u8, out_dir: []const u8, rules_dir: ?[]const u8, workers: usize, progress: BakeProgress, progress_ctx: ?*anyopaque, label: BakeLabel) !usize {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var in_paths = std.ArrayList([]const u8).empty;
    var out_paths = std.ArrayList([]const u8).empty;

    var dir = try std.Io.Dir.cwd().openDir(io, in_dir, .{ .iterate = true });
    defer dir.close(io);

    var cells = std.ArrayList([]const u8).empty;
    var files = std.ArrayList([]const u8).empty; // the cells and the updates
    var walker = try dir.walk(a);
    defer walker.deinit();
    while (walker.next(io) catch null) |entry| {
        if (entry.kind != .file) continue;
        const n = source.fileNumber(entry.path) orelse continue;
        const path = try a.dupe(u8, entry.path);
        try files.append(a, path);
        if (n == 0) try cells.append(a, path);
    }
    noteWithoutBase(a, files.items);
    for (cells.items) |cell| {
        const in_path = std.fs.path.join(a, &.{ in_dir, cell }) catch continue;
        // Mirror the relative path, swapping .000 -> .pmtiles.
        const rel_noext = cell[0 .. cell.len - ".000".len];
        const out_rel = std.fmt.allocPrint(a, "{s}.pmtiles", .{rel_noext}) catch continue;
        const out_path = std.fs.path.join(a, &.{ out_dir, out_rel }) catch continue;
        // Incremental: skip a cell whose mirrored archive already exists and is at least as new as
        // its whole input — the .000 AND each of its updates — so re-baking a provider (adding a
        // district, or dropping in a new update) only re-bakes what actually changed.
        if (fileModNs(io, out_path)) |out_ns| {
            if (newestNs(io, a, in_path)) |in_ns| {
                if (out_ns >= in_ns) continue;
            }
        }
        if (std.fs.path.dirname(out_path)) |d| std.Io.Dir.cwd().createDirPath(io, d) catch {};
        in_paths.append(a, in_path) catch continue;
        out_paths.append(a, out_path) catch continue;
    }
    if (in_paths.items.len == 0) return 0;
    return bakeChartsToFiles(io, in_paths.items, out_paths.items, rules_dir, workers, progress, progress_ctx, label, .{});
}

/// Bake a whole exchange set STILL IN ITS ARCHIVE: find the cells, name every
/// output, bake. The zip twin of `bakeTree`, and for the same reason — working
/// out where each chart goes is this engine's job, not a thing every host
/// reinvents. A host copy of this rule tends to carry the archive's own
/// wrapper directory into the output.
///
/// THE NAMING RULE. Mirror each entry's path BELOW the directory the archive
/// wraps everything in. NOAA's All_ENCs.zip puts every cell under `ENC_ROOT/`;
/// that name belongs to the archive, not to the library being built, so an
/// `out_dir` of `.../ENC_ROOT` must not produce `.../ENC_ROOT/ENC_ROOT/`. The
/// prefix is COMPUTED — the longest whole-component prefix the cells share —
/// rather than assumed to be one level, so an archive holding two districts
/// keeps them apart. That is what the mirroring is for: two districts carrying
/// the same boundary cell keep their own copies instead of overwriting each
/// other, and each cell's referenced text lands beside the right chart.
///
/// A cell sharing its directory with no other (a single-cell archive) gets a
/// directory named for itself — the layout the aux manifest needs, and what a
/// bake from a loose `.000` already writes.
pub fn bakeZip(io: std.Io, zip_path: []const u8, out_dir: []const u8, rules_dir: ?[]const u8, workers: usize, progress: BakeProgress, progress_ctx: ?*anyopaque, label: BakeLabel) !usize {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var arc = try zipsrc.Archive.open(a, io, zip_path);
    defer arc.deinit();

    var names = std.ArrayList([]const u8).empty;
    var files = std.ArrayList([]const u8).empty;
    for (arc.entries) |e| {
        if (std.mem.endsWith(u8, e.name, ".000")) names.append(a, e.name) catch continue;
        if (source.fileNumber(e.name) != null) try files.append(a, e.name);
    }
    noteWithoutBase(a, files.items);
    if (names.items.len == 0) return 0;

    // Say the count the moment it is known, before the pass below decides what
    // is already done. That pass stats one file per chart, which on a phone or
    // tablet is slow enough to look like a hang — and until this fired the host
    // had no denominator to draw anything but a spinner with.
    if (progress) |p| {
        if (!p(progress_ctx, 0, @intCast(names.items.len))) return 0;
    }

    const root = archiveRootPrefix(names.items);

    // The cells this run will actually bake, and where each goes. `kept` is a
    // subset of `names` once the incremental skip below has had its say, and
    // the two lists must stay index-aligned: `label` names a chart by its index
    // into what was HANDED to the bake, not into the archive.
    var kept = std.ArrayList([]const u8).empty;
    var out_paths = std.ArrayList([]const u8).empty;
    for (names.items) |n| {
        const base = std.fs.path.basename(n);
        const stem = base[0 .. std.mem.lastIndexOfScalar(u8, base, '.') orelse base.len];
        const dir = zipDirOf(n);
        var rel = dir[@min(root.len, dir.len)..];
        while (rel.len != 0 and rel[0] == '/') rel = rel[1..];
        const chart_dir = if (rel.len == 0)
            std.fs.path.join(a, &.{ out_dir, stem }) catch continue
        else
            std.fs.path.join(a, &.{ out_dir, rel }) catch continue;
        const name = std.fmt.allocPrint(a, "{s}.pmtiles", .{stem}) catch continue;
        const out_path = std.fs.path.join(a, &.{ chart_dir, name }) catch continue;
        // INCREMENTAL, as bakeTree is: an archive already newer than the zip it
        // came from is done. A national exchange set is hours of work on a
        // tablet and WILL be interrupted — the app is backgrounded, the battery
        // goes, the mariner stops it to sail — and without this every resume
        // starts from the first cell again and never finishes.
        if (fileModNs(io, out_path)) |out_ns| {
            if (inputNs(io, zip_path)) |zip_ns| {
                if (out_ns >= zip_ns) continue;
            }
        }
        std.Io.Dir.cwd().createDirPath(io, chart_dir) catch {};
        kept.append(a, n) catch continue;
        out_paths.append(a, out_path) catch continue;
    }
    if (out_paths.items.len != kept.items.len) return error.OutOfMemory;
    if (kept.items.len == 0) return 0; // everything already prepared

    // Correct the count to the work actually left. A resumed import skips what
    // it already baked, so the number from the listing was the archive's size,
    // not this run's.
    if (progress) |p| {
        if (!p(progress_ctx, 0, @intCast(kept.items.len))) return 0;
    }

    return bakeZipChartsToFiles(io, &arc, kept.items, out_paths.items, rules_dir, workers, progress, progress_ctx, label, .{});
}

/// Zip entry names always use '/', whatever the platform, so these split on
/// that rather than on the host separator.
fn zipDirOf(path: []const u8) []const u8 {
    const at = std.mem.lastIndexOfScalar(u8, path, '/') orelse return "";
    return path[0..at];
}

/// The directory every one of `paths` sits under, as whole path components.
pub fn archiveRootPrefix(paths: []const []const u8) []const u8 {
    if (paths.len == 0) return "";
    var pre: []const u8 = zipDirOf(paths[0]);
    for (paths[1..]) |p| {
        pre = commonComponents(pre, zipDirOf(p));
        if (pre.len == 0) break;
    }
    return pre;
}

/// The longest common prefix of `a` and `b` ending on a component boundary, so
/// `ENC_ROOT/US5` and `ENC_ROOT/US4` share `ENC_ROOT`, not `ENC_ROOT/US`.
fn commonComponents(a: []const u8, b: []const u8) []const u8 {
    var i: usize = 0;
    var boundary: usize = 0;
    while (i < a.len and i < b.len and a[i] == b[i]) : (i += 1) {
        if (a[i] == '/') boundary = i;
    }
    if (i == a.len and (i == b.len or b[i] == '/')) return a;
    if (i == b.len and a[i] == '/') return b;
    return a[0..boundary];
}

test "an archive's own root directory is not part of the output path" {
    // NOAA's All_ENCs.zip: every cell under one ENC_ROOT/. Carrying that
    // through made `-o ~/Charts/ENC_ROOT` write ~/Charts/ENC_ROOT/ENC_ROOT/ — a
    // second library beside the real one, which a host that opens the parent
    // then composes together with it, one vintage silently winning per tile.
    const noaa = [_][]const u8{ "ENC_ROOT/US5MD12M/US5MD12M.000", "ENC_ROOT/US4MD11M/US4MD11M.000" };
    try std.testing.expectEqualStrings("ENC_ROOT", archiveRootPrefix(&noaa));

    // What the mirroring is FOR survives it: two districts carrying the same
    // boundary cell keep their own copies.
    const districts = [_][]const u8{ "ENC_ROOT/D1/US5MD12M/US5MD12M.000", "ENC_ROOT/D2/US5MD12M/US5MD12M.000" };
    try std.testing.expectEqualStrings("ENC_ROOT", archiveRootPrefix(&districts));

    // A near-miss must not split mid-component.
    const near = [_][]const u8{ "ENC_ROOT/US5/a.000", "ENC_ROOT/US4/b.000" };
    try std.testing.expectEqualStrings("ENC_ROOT", archiveRootPrefix(&near));

    // A flat archive shares nothing; one cell under one directory shares all of
    // it, and both fall back to a directory named for the chart.
    const flat = [_][]const u8{ "a.000", "b.000" };
    try std.testing.expectEqualStrings("", archiveRootPrefix(&flat));
    const one = [_][]const u8{"ENC_ROOT/US5MD12M/US5MD12M.000"};
    try std.testing.expectEqualStrings("ENC_ROOT/US5MD12M", archiveRootPrefix(&one));
}

test "the cells of the symbols are the same with and without their pixels" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const srcs = try a.alloc(sprite.SvgSrc, embedded_assets.symbols.len);
    for (embedded_assets.symbols, srcs) |e, *s| s.* = .{ .id = e.name, .svg = e.bytes };
    const css = embedded_assets.css[0].bytes;
    const stacks = [_][]const u8{ "SOUNDS12,SOUNDS54", "SOUNDSC3,SOUNDS11", "NO_SUCH_SYMBOL" };
    for ([_]f64{ 1, 1.37, 2 }) |ratio| {
        const drawn = try sprite.spriteMlnOpts(a, srcs, css, &stacks, ratio, true);
        const sized = try sprite.spriteMlnOpts(a, srcs, css, &stacks, ratio, false);
        try t.expectEqual(drawn.width, sized.width);
        try t.expectEqual(drawn.height, sized.height);
        try t.expectEqual(drawn.cells.count(), sized.cells.count());
        try t.expect(drawn.cells.count() > srcs.len / 2);
        var it = drawn.cells.iterator();
        while (it.next()) |e| try t.expectEqual(e.value_ptr.*, sized.cells.get(e.key_ptr.*).?);
        try t.expect(drawn.png.len > 0 and sized.png.len == 0);
        try t.expect(drawn.json.len > 0 and sized.json.len == 0);
    }
}

test "the GPU atlas declares the scale its cells were baked at" {
    // A sprite quad is sized cell px x scale/ppm, so the ppm buildSpriteAtlas
    // declares must be the one spriteMlnOpts rasterized the cells at.
    for ([_]f64{ 1.0, 2.0, 3.0 }) |ratio| {
        try std.testing.expectApproxEqRel(
            sprite.mlnPpm(ratio),
            sprite.px_per_unit * 100.0 * ratio * sprite.mln_drawn_scale,
            1e-12,
        );
    }
    // The drawn scale is the engine's symbol scale, so a cell measured through
    // that ppm is the size drawSymbol tessellates.
    try std.testing.expectApproxEqRel(
        sprite.mln_drawn_scale * sprite.px_per_unit,
        render.sndfrm.SYMBOL_SCALE,
        1e-12,
    );
    // A symbol and a line of the same length in mm have the same length on the
    // display: the widths and the line styles use the same px in one mm.
    try std.testing.expectEqual(s101.instructions.PX_PER_MM, render.sndfrm.PX_PER_MM);
    try std.testing.expectEqual(style.linestyle_px_per_mm, render.sndfrm.SYMBOL_SCALE * 100.0);
}

/// The file's modification time in nanoseconds, or null if it doesn't exist / can't be statted.
fn fileModNs(io: std.Io, path: []const u8) ?i96 {
    // statFile, not open+fstat+close: this runs once per chart before any bake
    // starts, and on Android's FUSE-backed storage those three syscalls are
    // three round trips each. Over a 7,217-cell exchange set that was minutes
    // of the import spent deciding what was already done.
    const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch return null;
    return st.mtime.nanoseconds;
}

/// When a source file changed or came onto this disk, or null as `fileModNs`.
fn inputNs(io: std.Io, path: []const u8) ?i96 {
    return arrivedNs(std.Io.Dir.cwd().statFile(io, path, .{}) catch return null);
}

/// The latest `inputNs` of a chart and its updates. The numbers of the updates can
/// start above .001 and can have a gap, so each update that is there counts.
fn newestNs(io: std.Io, a: std.mem.Allocator, in_path: []const u8) ?i96 {
    var newest = inputNs(io, in_path) orelse return null;
    for (source.updateFiles(io, a, std.Io.Dir.cwd(), in_path) catch return null) |u|
        newest = @max(newest, inputNs(io, u.path) orelse return null);
    return newest;
}

/// The later one of the two times of a file. An unzip gives an update the time at
/// which its producer packed it, and that can be before the last bake. The system
/// alone sets `ctime`, so it says when the file came here.
fn arrivedNs(st: std.Io.File.Stat) i96 {
    return @max(st.mtime.nanoseconds, st.ctime.nanoseconds);
}

// Build the embedded-catalogue symbol + area-fill store for a view render (in `a`;
// deinit when done) and register the complex-linestyle table (idempotent,
// gpa-backed — the registry outlives the render, shared with any later bake).
fn viewSymbolStore(a: std.mem.Allocator, palette: render.resolve.PaletteId) !*sprite.CatalogStore {
    const css_name = switch (palette) {
        .day => "daySvgStyle",
        .dusk => "duskSvgStyle",
        .night => "nightSvgStyle",
    };
    var css_data: []const u8 = "";
    for (embedded_assets.css) |e| {
        if (std.mem.eql(u8, e.name, css_name)) css_data = e.bytes;
    }
    const sym_srcs = try a.alloc(sprite.SvgSrc, embedded_assets.symbols.len);
    for (embedded_assets.symbols, 0..) |e, i| sym_srcs[i] = .{ .id = e.name, .svg = e.bytes };
    const fill_srcs = try a.alloc(sprite.AreaFillSrc, embedded_assets.areafills.len);
    for (embedded_assets.areafills, 0..) |e, i| fill_srcs[i] = .{ .id = e.name, .xml = e.bytes };
    const store = try sprite.CatalogStore.init(a, sym_srcs, fill_srcs, css_data);

    try registerLinestyles();
    return store;
}

/// One SDF glyph atlas from a face, at the em_px/pad tile57_bake_glyph_sdf(_face)
/// bakes — so the internal metrics match the texture the host uploads.
fn buildGlyphAtlas(a: std.mem.Allocator, font: []const u8, cps: []const u21) !render.gpu.GlyphAtlas {
    // The host has the sheet; the scene needs the places in it.
    const gatlas = try sprite.glyph.layout(a, font, cps, 32.0, 6);
    var glyphs = render.gpu.GlyphAtlas{ .em_px = gatlas.em_px };
    var git = gatlas.glyphs.iterator();
    while (git.next()) |e| {
        const g = e.value_ptr.*;
        try glyphs.glyphs.put(a, e.key_ptr.*, .{
            .u0 = g.u0,
            .v0 = g.v0,
            .u1 = g.u1,
            .v1 = g.v1,
            .off_x = g.off_x,
            .off_y = g.off_y,
            .w = g.w,
            .h = g.h,
            .advance = g.advance,
        });
    }
    return glyphs;
}

/// The places of the symbols in the sheet for `ratio`, in memory of its own.
/// Cell SIZES are geometry, palette-independent, so the day stylesheet gives UVs that
/// index the host's atlas PNG whichever palette the host baked it under.
fn buildSpriteAtlas(ratio: f64) !*SymbolPlaces {
    const memory = heap.Watch.start();
    const out = try gpa.create(SymbolPlaces);
    errdefer gpa.destroy(out);
    out.* = .{ .ratio = ratio, .arena = .init(gpa), .sprites = undefined };
    errdefer out.arena.deinit();
    const a = out.arena.allocator();

    // What the builder needs goes again; the places stay.
    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();
    const sa = scratch.allocator();
    var css_data: []const u8 = "";
    for (embedded_assets.css) |e| {
        if (std.mem.eql(u8, e.name, "daySvgStyle")) css_data = e.bytes;
    }
    const sym_srcs = try sa.alloc(sprite.SvgSrc, embedded_assets.symbols.len);
    for (embedded_assets.symbols, 0..) |e, i| sym_srcs[i] = .{ .id = e.name, .svg = e.bytes };

    // Reuse the same builder tile57_bake_sprite_mln does at the
    // SAME display ratio, so the cell rects are byte-for-byte the layout the
    // host's uploaded PNG carries (the normalized UVs must index that texture).
    // Layout only: the scene consumer reads cells + dims, never the pixels —
    // the full bake here (composite + zlib) was ~2/3 of the render path's
    // cycles in a field profile whenever the shared atlases (re)built.
    // The ppm must be the one the cells were rasterized at: render/gpu.zig
    // sizes a sprite quad as cell px x scale/ppm, so a mismatch draws every
    // symbol, sounding and linestyle brick at the ratio between the two.
    var atlas = try sprite.spriteMlnOpts(sa, sym_srcs, css_data, &[_][]const u8{}, ratio, false);
    out.sprites = .{ .width = atlas.width, .height = atlas.height, .ppm = @floatCast(sprite.mlnPpm(ratio)) };
    try out.sprites.cells.ensureTotalCapacity(a, atlas.cells.count());
    var cit = atlas.cells.iterator();
    while (cit.next()) |e| {
        const r = e.value_ptr.*;
        out.sprites.cells.putAssumeCapacity(try a.dupe(u8, e.key_ptr.*), .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h });
    }
    try memory.check(); // a symbol too few would be missing for as long as the process
    return out;
}

/// The SDF glyph places, one map per label-tier face (regular / bold / italic): the
/// same faces + em_px/pad tile57_bake_glyph_sdf(_face) bakes for the host.
fn buildFaces() !Faces {
    const memory = heap.Watch.start();
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const cps = try sprite.glyph.defaultCodepoints(a);
    const faces: Faces = .{
        .regular = try buildGlyphAtlas(a, render.font.notosans, cps),
        .bold = try buildGlyphAtlas(a, render.font.notosans_bold, cps),
        .italic = try buildGlyphAtlas(a, render.font.notosans_italic, cps),
    };
    try memory.check();
    return faces; // for as long as the process, so the arena has no other owner
}

// ---- per-tile GEOMETRY cache (internal; the host never sees tiles) ----------
//
// The GPU scene is portray-once-then-translate: the host asks for a whole view
// and just uploads + draws it, but a pan/zoom that re-asks must not re-tessellate
// every tile. So tile57 caches each tile's built GEOMETRY (fills, lines, sprites,
// soundings — NO text) keyed by (handle, z, x, y), and assembles a view by
// concatenating cached tiles, portraying only the newly-exposed ones. LABELS are
// NOT cached here: they declutter across the whole view every call (see the label
// pass in renderGpuScene), so a name never repeats across a tile seam.
/// `step` is that of the scale of the view, for a compositor. One chart has only step 0.
const GeomKey = struct { handle: usize, step: u8 = 0, z: u8, x: u32, y: u32 };
const GeomEntry = struct { scene: *GpuScene, gen: u64, bytes: usize };
var g_geom: std.AutoHashMapUnmanaged(GeomKey, GeomEntry) = .empty;
var g_geom_gen: u64 = 0;
var g_geom_bytes: usize = 0;
/// Entries at/after this generation belong to the walk in progress — its parts
/// still reference their arenas, so eviction never crosses it (set by
/// renderComposeGpuScene).
var g_geom_floor: u64 = 0;
/// The kept tiles are of all handles, and two handles may draw on two threads. So a
/// walk has them alone from its first look to the end of its assembly.
var g_geom_lock: pmtiles.Lock = .{};
threadlocal var g_geom_mine: bool = false;

/// The kept tiles for one thread. A take inside a take of the same thread does nothing.
const GeomHold = struct {
    first: bool,
    fn take() GeomHold {
        if (g_geom_mine) return .{ .first = false };
        g_geom_lock.lock();
        g_geom_mine = true;
        return .{ .first = true };
    }
    fn release(h: GeomHold) void {
        if (!h.first) return;
        g_geom_mine = false;
        g_geom_lock.unlock();
    }
};
var g_geom_hash: u64 = 0;
var g_geom_hash_set = false;
const GEOM_CACHE_MAX = 1024;
// The cache is bounded by BYTES as well as entries: 1024 tessellated tiles can
// be gigabytes, and on a memory-limited device (iOS jetsam) that grows the
// process to where big allocations FAIL — scenes stop assembling exactly on
// the widest views. 160 MB holds several views' worth of tiles; past it the
// LRU pays a re-portray instead of the process paying with its life.
const GEOM_CACHE_MAX_BYTES: usize = 160 << 20;

/// Content hash of the geometry-affecting settings. A byte hash won't do —
/// Settings has slice fields (whose pointers move per call) and floats (whose
/// padding is undefined) — so hash field by field, slices by content.
fn settingsHash(s: *const render.resolve.Settings) u64 {
    var h = std.hash.Wyhash.init(0);
    inline for (@typeInfo(render.resolve.Settings).@"struct".field_names) |name| hashVal(&h, @field(s.*, name));
    return h.final();
}
fn hashVal(h: *std.hash.Wyhash, v: anytype) void {
    switch (@typeInfo(@TypeOf(v))) {
        // A float's bit pattern is well-defined for a given value; only the
        // struct's PADDING was the byte-hash hazard, and this walks fields.
        .float => h.update(std.mem.asBytes(&v)),
        .optional => if (v) |vv| {
            h.update(&[_]u8{1});
            hashVal(h, vv);
        } else h.update(&[_]u8{0}),
        .pointer => |p| if (p.size == .slice) h.update(std.mem.sliceAsBytes(v)) else h.update(std.mem.asBytes(&v)),
        .@"enum" => h.update(std.mem.asBytes(&@backingInt(v))),
        .bool => h.update(&[_]u8{@intFromBool(v)}),
        else => h.update(std.mem.asBytes(&v)), // ints, packed structs, int arrays
    }
}

/// Drop the whole geometry cache when the geometry-affecting settings change —
/// contours, units, size scales, palette (via scheme) all rebake a tile. So does the
/// pixel ratio: a tile has the places of its symbols in the sheet for one ratio.
fn geomInvalidate(s: *const render.resolve.Settings, pixel_ratio: f64) void {
    const hh = std.hash.Wyhash.hash(settingsHash(s), std.mem.asBytes(&pixel_ratio));
    if (g_geom_hash_set and hh == g_geom_hash) return;
    var it = g_geom.valueIterator();
    while (it.next()) |e| e.scene.deinit();
    g_geom.clearRetainingCapacity();
    g_geom_bytes = 0;
    g_geom_hash = hh;
    g_geom_hash_set = true;
}

/// Drop EVERY cached tile: the memory-pressure valve. Called when a scene
/// assembly fails allocation — reclaiming the cache and re-portraying beats
/// a build that fails identically every frame forever. ONLY safe between
/// walks: a walk's parts reference cached arenas until assemble copies out.
pub fn geomDropAll() void {
    const hold = GeomHold.take();
    defer hold.release();
    var it = g_geom.valueIterator();
    while (it.next()) |e| e.scene.deinit();
    g_geom.clearRetainingCapacity();
    g_geom_bytes = 0;
}

/// All that the engine can make again.
pub fn dropAll() void {
    geomDropAll();
    live_tiles.drop();
}

/// The MID-WALK pressure valve: drop every cached tile EXCEPT the walk in
/// progress's own (gen >= g_geom_floor) — those arenas are still referenced
/// by the walk's parts, and freeing them is a use-after-free in assemble
/// (crashed in memcpy on device).
fn geomDropCold() void {
    const hold = GeomHold.take();
    defer hold.release();
    // It runs when there is no memory, so it takes none.
    var it = g_geom.iterator();
    while (it.next()) |kv| if (kv.value_ptr.gen < g_geom_floor) {
        g_geom_bytes -= @min(g_geom_bytes, kv.value_ptr.bytes);
        kv.value_ptr.scene.deinit();
        g_geom.removeByPtr(kv.key_ptr);
    };
}

/// Drop every cached tile belonging to a handle — called when it closes, so a
/// later handle reusing the address never reads its geometry.
pub fn geomDropHandle(handle: usize) void {
    const hold = GeomHold.take();
    defer hold.release();
    // A removal moves no other entry, so this needs no memory for a list.
    var it = g_geom.iterator();
    while (it.next()) |kv| if (kv.key_ptr.handle == handle) {
        g_geom_bytes -= @min(g_geom_bytes, kv.value_ptr.bytes);
        kv.value_ptr.scene.deinit();
        g_geom.removeByPtr(kv.key_ptr);
    };
}

fn geomGet(key: GeomKey) ?*GpuScene {
    if (g_geom.getPtr(key)) |e| {
        g_geom_gen += 1;
        e.gen = g_geom_gen;
        return e.scene;
    }
    return null;
}

fn geomPut(key: GeomKey, sc: *GpuScene) void {
    g_geom_gen += 1;
    const bytes = sc.arena.queryCapacity();
    g_geom.put(gpa, key, .{ .scene = sc, .gen = g_geom_gen, .bytes = bytes }) catch {
        sc.deinit();
        return;
    };
    g_geom_bytes += bytes;
    // Evict least-recently-used until under BOTH bounds (linear scans; the map
    // is bounded). Entries stored this generation are never evicted here —
    // they are this walk's own tiles, still referenced by the caller.
    while (g_geom.count() > GEOM_CACHE_MAX or g_geom_bytes > GEOM_CACHE_MAX_BYTES) {
        var oldest_key: ?GeomKey = null;
        var oldest_gen: u64 = std.math.maxInt(u64);
        var it = g_geom.iterator();
        while (it.next()) |kv| {
            if (kv.value_ptr.gen < oldest_gen) {
                oldest_gen = kv.value_ptr.gen;
                oldest_key = kv.key_ptr.*;
            }
        }
        if (oldest_gen >= g_geom_floor) break; // only this walk's own tiles remain
        const doomed = oldest_key orelse break;
        if (g_geom.fetchRemove(doomed)) |kv| {
            g_geom_bytes -= @min(g_geom_bytes, kv.value.bytes);
            kv.value.scene.deinit();
        } else break;
    }
}

// The GPU-scene atlases are static (per catalogue + font), so every render, single
// chart or composed, shares them. The letters are the same on each display, and are
// made once. The places of the symbols follow the pixel ratio, which must be that of
// the texture the host uploaded (tile57_bake_sprite_mln).
const Faces = struct { regular: render.gpu.GlyphAtlas, bold: render.gpu.GlyphAtlas, italic: render.gpu.GlyphAtlas };
const SymbolPlaces = struct {
    ratio: f64,
    arena: std.heap.ArenaAllocator,
    sprites: render.gpu.SpriteAtlas,
    /// The drawings that read it now, and whether it is still in `g_places`. Both only
    /// with g_atlas_lock.
    uses: usize = 0,
    kept: bool = true,

    fn destroy(p: *SymbolPlaces) void {
        p.arena.deinit();
        gpa.destroy(p);
    }
};
var g_faces: ?Faces = null;
/// The last ratios, the newest first. A window between two displays asks for the same
/// two again and again. One that a drawing still reads when it leaves this list goes
/// with the last `SharedAtlases.release`.
var g_places: [4]?*SymbolPlaces = @splat(null);
var g_atlas_lock: pmtiles.Lock = .{};

const SharedAtlases = struct {
    sprites: ?*const render.gpu.SpriteAtlas = null,
    glyphs: ?*const render.gpu.GlyphAtlas = null,
    glyphs_bold: ?*const render.gpu.GlyphAtlas = null,
    glyphs_italic: ?*const render.gpu.GlyphAtlas = null,
    places: ?*SymbolPlaces = null,

    /// After the last use of `sprites`. A scene and its labels have copies.
    fn release(s: SharedAtlases) void {
        const p = s.places orelse return;
        g_atlas_lock.lock();
        defer g_atlas_lock.unlock();
        p.uses -= 1;
        if (p.uses == 0 and !p.kept) p.destroy();
    }
};

/// The caller must `release` them.
fn sharedGpuAtlases(ratio: f64) SharedAtlases {
    g_atlas_lock.lock();
    defer g_atlas_lock.unlock();
    const places = symbolPlaces(if (ratio > 0) ratio else 1) catch |err| return atlasesFailed(err);
    if (g_faces == null) g_faces = buildFaces() catch |err| return atlasesFailed(err);
    const faces = &g_faces.?;
    places.uses += 1;
    return .{ .places = places, .sprites = &places.sprites, .glyphs = &faces.regular, .glyphs_bold = &faces.bold, .glyphs_italic = &faces.italic };
}

/// A FAILED build must not latch: one transient OutOfMemory here must not null the
/// atlases for the rest of the process. Every symbol would then TESSELLATE (the
/// no-atlas fallback): black-blob symbols, quads=0, and 5-10x the vertices, whose
/// memory pressure feeds the very OOM that started it. Nothing is kept, so the next
/// scene tries again; report every failure.
fn atlasesFailed(err: anyerror) SharedAtlases {
    note("gpu atlases: build FAILED ({s}) — will retry next scene; symbols tessellate until then\n", .{@errorName(err)});
    // Reclaim. A worker of a walk leaves it to the walk, which has the kept tiles.
    if (g_geom_mine) geomDropCold();
    return .{};
}

/// Call it with g_atlas_lock.
fn symbolPlaces(ratio: f64) !*SymbolPlaces {
    var at: usize = 0;
    while (at < g_places.len) : (at += 1) if (g_places[at]) |p| if (p.ratio == ratio) break;
    const found = if (at < g_places.len) g_places[at].? else new: {
        const io = std.Io.Threaded.global_single_threaded.io();
        const start = std.Io.Clock.awake.now(io);
        const made = try buildSpriteAtlas(ratio);
        note("gpu atlases built @ {d:.2}x in {d} ms\n", .{ ratio, @divTrunc(std.Io.Clock.awake.now(io).nanoseconds - start.nanoseconds, 1_000_000) });
        at = g_places.len - 1;
        if (g_places[at]) |old| {
            old.kept = false;
            if (old.uses == 0) old.destroy();
        }
        break :new made;
    };
    std.mem.copyBackwards(?*SymbolPlaces, g_places[1 .. at + 1], g_places[0..at]);
    g_places[0] = found;
    return found;
}

// ---- compose-backed view renders --------------------------------------------
//
// The compositor is the tile source; these are its VIEW backends: compose every
// covering tile on demand (seams stitched through the ownership partition) and
// replay it through the native S-52 pixel path — the same scene Chart.renderView
// replays from a single archive, but across the whole composed set.

/// Render a VIEW over a runtime compositor to PNG / PDF / a callback canvas
/// (per `output`; bytes are gpa-owned, freeBytes — empty for the callback
/// output). The mariner's live-swappable settings evaluate at render time.
pub fn renderComposeView(src: *compose_mod.ComposeSource, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, output: render.pixel.Output, cb_table: ?*const render.cb_canvas.CCanvas) ![]u8 {
    return renderComposeViewInto(src, lon, lat, zoom, w, h, palette, settings, output, cb_table, null);
}

/// Capture one complete view. A frame owns its edges and patterns and
/// may outlive the chart. Call deinit when done. Rebuild on a change of
/// source, camera, settings or palette. paintRect repairs an unchanged
/// view, for example where an overlay has moved.
pub fn retainComposeView(src: *compose_mod.ComposeSource, allocator: std.mem.Allocator, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings) !damage.Frame {
    try tile.checkPicture(lon, lat, zoom, w, h);
    var frame = try damage.Frame.init(allocator, w, h, .{ .r = 0, .g = 0, .b = 0 });
    errdefer frame.deinit();
    const empty = try renderComposeViewInto(src, lon, lat, zoom, w, h, palette, settings, .ppm, null, &frame);
    gpa.free(empty);
    try frame.finish();
    return frame;
}

fn renderComposeViewInto(src: *compose_mod.ComposeSource, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, output: render.pixel.Output, cb_table: ?*const render.cb_canvas.CCanvas, keep: ?*damage.Frame) ![]u8 {
    try tile.checkPicture(lon, lat, zoom, w, h);
    const memory = heap.Watch.start();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    const colors = try sharedColors();
    const store = try viewSymbolStore(a, palette);
    defer store.deinit();

    const pt: f32 = @floatCast(tile.viewTilePx(zoom));
    var ps = render.pixel.PixelSurface.initView(a, colors, palette, settings, zoom, lat, w, h, pt, tile.EXTENT);
    ps.store = store.asStore();
    ps.output = output;
    ps.cb = cb_table;
    ps.retain = keep;

    // The compositor serves no tile past `loop_max`, so a deeper view draws
    // the tiles of that level larger, as Chart.renderView does for an archive.
    const level = Chart.ViewLevel.of(zoom, src.loop_max);
    ps.setStretch(level.stretch);
    var vt = scene.ViewTiles.initAt(lon, lat, level.z, w, h, pt * level.stretch);
    ps.world_origin = vt.worldOrigin();
    const all = vt;
    const step = src.viewStep(lat, zoom);
    const surf = ps.asSurface();
    try surf.beginScene(vt.z);
    while (vt.next()) |t| {
        const res = try src.tileAtStep(a, step, t.z, t.x, t.y);
        const bytes = res.tile orelse continue;
        const layers = try mlt.decodeFor(a, bytes, surf.wantsFar()); // the compositor serves raw MLT
        ps.setOrigin(t.origin_x, t.origin_y);
        scene.replayTile(a, surf, layers) catch |e| return pictureError(memory, e);
    }
    drawSigns(a, &ps, all, src.viewSigns(a, groundOf(all, lon, lat, w, h, 0, settings), step, all.z, surf.wantsFar(), false) catch |e| return pictureError(memory, e)) catch |e| return pictureError(memory, e);
    return wholePicture(memory, surf.endScene(gpa) catch error.TileGen);
}

/// The VIEW-level, GLOBALLY-decluttered TEXT pass over a compositor: gather the
/// label candidates of every covering tile into ONE shared declutter pool and emit
/// ONLY the survivors (via draw_text_str / draw_text) — no fills, lines, symbols or
/// soundings. For a tile-renderer host that already draws geometry + symbols from
/// its own per-tile cache (tile57_compose_tile / a per-tile surface) but needs
/// labels decluttered ACROSS tile and CHART seams, which a per-tile pass cannot do.
/// World anchors + coordinate space are identical to renderComposeSurfaceView, so
/// text overlays the cached geometry with no re-projection.
///
/// Candidates memoize per tile (render/labelcache.zig), so a tile is composed,
/// decoded and portrayed ONCE per portrayal identity: a repeat call at any centre,
/// zoom or rotation over tiles already seen does no portrayal work at all — it
/// re-resolves the memoized candidates against the new view. Changing the palette
/// or any mariner setting retires the memo.
pub fn renderComposeLabels(src: *compose_mod.ComposeSource, lon: f64, lat: f64, zoom: f64, rotation_rad: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, cb: *const render.vector.CSurface) !void {
    try tile.checkPicture(lon, lat, zoom, w, h);
    if (!std.math.isFinite(rotation_rad)) return error.InvalidView;
    const memory = heap.Watch.start();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    const colors = try sharedColors();
    var vs = render.vector.VectorSurface.init(a, colors, palette, settings, cb);
    vs.setView(zoom, lat); // scale at which labels declutter
    vs.view_x = tile.lonLatToWorld(lon, lat)[0];
    vs.view_rotation = rotation_rad; // contour-label uprightness + screen-frame declutter
    vs.labels_only = true; // the view-level text pass draws no geometry
    const surf = vs.asSurface();

    const cache = try composeLabelCache(src);
    // The tiles of another step can be those of other charts.
    const step = src.viewStep(lat, zoom);
    cache.retarget(gpa, render.labelcache.epochOf(palette, settings) +% step *% @as(u64, 0x9e37_79b9_7f4a_7c15));

    // The symbol store is built on the FIRST cache miss and not at all when the
    // view is fully memoized — for a compositor it is a per-call parse of the whole
    // SVG catalogue, which on a settled view is the largest cost left. A labels-only
    // walk never draws a symbol, but the store's init also registers the complex
    // linestyle catalogue the portrayal walk reads, so a MISS must still have it.
    var store: ?*sprite.CatalogStore = null;
    defer if (store) |s| s.deinit();

    const Portray = struct {
        src: *compose_mod.ComposeSource,
        a: std.mem.Allocator,
        surf: render.surface.Surface,
        vs: *render.vector.VectorSurface,
        store: *?*sprite.CatalogStore,
        palette: render.resolve.PaletteId,
        step: u8,

        fn portray(self: *const @This(), z: u8, x: u32, y: u32) !void {
            if (self.store.* == null) {
                self.store.* = try viewSymbolStore(self.a, self.palette);
                self.vs.store = self.store.*.?.asStore();
            }
            const res = try self.src.tileAtStep(self.a, self.step, z, x, y);
            const bytes = res.tile orelse return;
            const layers = try mlt.decodeFor(self.a, bytes, self.surf.wantsFar());
            try scene.replayTile(self.a, self.surf, layers);
        }
    };
    const ctx = Portray{ .src = src, .a = a, .surf = surf, .vs = &vs, .store = &store, .palette = palette, .step = step };

    var vt = viewTiles(lon, lat, zoom, w, h);
    try surf.beginScene(vt.z);
    while (vt.next()) |t| {
        for (try tileCandidates(cache, &vs, t.z, t.x, t.y, &ctx)) |c| try vs.pushCandidate(c);
    }
    _ = try surf.endScene(a);
    try memory.check();
}

/// The label-candidate memo hung off a compositor, created on first use and
/// released when the source closes (compose.ComposeSource.render_cache).
fn composeLabelCache(src: *compose_mod.ComposeSource) !*render.labelcache.Cache {
    if (src.render_cache) |p| return @ptrCast(@alignCast(p));
    const c = try gpa.create(render.labelcache.Cache);
    c.* = .{};
    src.render_cache = c;
    src.render_cache_free = freeComposeLabelCache;
    return c;
}

fn freeComposeLabelCache(p: *anyopaque) void {
    const c: *render.labelcache.Cache = @ptrCast(@alignCast(p));
    c.deinit(gpa);
    gpa.destroy(c);
}

/// One tile's label candidates for a labels-only walk: the memo's, or — on a miss —
/// the ones `ctx.portray` shapes, captured into the new cache entry's own arena so
/// they outlive this call. An empty result is cached like any other (a tile with no
/// labels must not be re-portrayed either), and a tile that cannot be stored simply
/// contributes nothing, mirroring the decoded-tile memo's OOM behaviour.
fn tileCandidates(cache: *render.labelcache.Cache, vs: *render.vector.VectorSurface, z: u8, x: u32, y: u32, ctx: anytype) ![]const render.vector.Candidate {
    if (cache.get(z, x, y)) |hit| return hit;
    const memory = heap.Watch.start();
    const e = cache.newEntry(gpa) orelse return error.OutOfMemory;
    errdefer {
        e.arena.deinit();
        gpa.destroy(e);
    }
    var cap = render.vector.Capture{ .a = e.arena.allocator() };
    vs.capture = &cap;
    defer vs.capture = null;
    vs.setTile(z, x, y);
    try ctx.portray(z, x, y); // a view without its names looks whole
    try memory.check(); // the cache would keep the tile without its names
    return cache.store(gpa, z, x, y, e, cap.list.items) orelse &.{};
}

/// renderComposeView's GPU-vector twin: the SAME composed view emitted as a
/// WORLD-SPACE tagged stream to the C surface callback (see render/vector.zig).
pub fn renderComposeSurfaceView(src: *compose_mod.ComposeSource, lon: f64, lat: f64, zoom: f64, rotation_rad: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, cb: *const render.vector.CSurface) !void {
    try tile.checkPicture(lon, lat, zoom, w, h);
    if (!std.math.isFinite(rotation_rad)) return error.InvalidView;
    const memory = heap.Watch.start();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    const colors = try sharedColors();
    const store = try viewSymbolStore(a, palette);
    defer store.deinit();

    var vs = render.vector.VectorSurface.init(a, colors, palette, settings, cb);
    vs.store = store.asStore();
    vs.setView(zoom, lat); // scale at which labels/symbols declutter
    vs.view_x = tile.lonLatToWorld(lon, lat)[0];
    vs.view_rotation = rotation_rad; // contour-label uprightness + screen-frame declutter

    var vt = viewTiles(lon, lat, zoom, w, h);
    const surf = vs.asSurface();
    try surf.beginScene(vt.z);
    vs.tile_px = vt.pt;
    const step = src.viewStep(lat, zoom);
    while (vt.next()) |t| {
        const res = try src.tileAtStep(a, step, t.z, t.x, t.y);
        const bytes = res.tile orelse continue;
        const layers = try mlt.decodeFor(a, bytes, surf.wantsFar());
        vs.setTile(t.z, t.x, t.y);
        try scene.replayTile(a, surf, layers);
    }
    for (try src.viewSigns(a, groundOf(vt, lon, lat, w, h, rotation_rad, settings), step, vt.z, surf.wantsFar(), true)) |s| {
        vs.setTile(vt.z, s.x, s.y);
        try scene.replayTile(a, surf, s.layers);
    }
    _ = try surf.endScene(a);
    try memory.check();
}

/// The signs that a view of the chart tiles lacks, as one tile. See
/// `ComposeSource.signTile`. `clear` has the longitude and the latitude of a place that
/// new signs keep clear of, and the distance in mm.
pub fn composeSignTile(src: *compose_mod.ComposeSource, lon: f64, lat: f64, zoom: f64, rotation_rad: f64, w: u32, h: u32, settings: *const render.resolve.Settings, clear: ?[3]f64) !?[]u8 {
    try tile.checkView(lon, lat, zoom, w, h);
    if (!std.math.isFinite(rotation_rad)) return error.InvalidView;
    const vt = viewTiles(lon, lat, zoom, w, h);
    var view = groundOf(vt, lon, lat, w, h, rotation_rad, settings);
    if (clear) |c| {
        try tile.checkView(c[0], c[1], zoom, 1, 1);
        if (!(c[2] >= 0 and c[2] <= 1000)) return error.InvalidView;
        view.clear = .{ .at = tile.lonLatToWorld(c[0], c[1]), .room = c[2] * view.mm };
    }
    return src.signTile(gpa, view, src.viewStep(lat, zoom), vt.z, settings.ignore_scamin);
}

/// The composed DRAW-READY twin: geometry cached per tile, labels decluttered
/// across the whole view — see Chart.renderGpuScene, with the compositor as the
/// tile source so a host draws a chart LIBRARY without owning a scene. Result
/// owns its arena (GpuScene.deinit).
pub fn renderComposeGpuScene(src: *compose_mod.ComposeSource, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, pixel_ratio: f64) !*GpuScene {
    try tile.checkPicture(lon, lat, zoom, w, h);
    if (!std.math.isFinite(pixel_ratio) or pixel_ratio <= 0 or pixel_ratio > 16) return error.InvalidView;
    // A failure here (the error set is allocation) is almost always the
    // process squeezed by its own caches (a memory-limited device under
    // jetsam pressure): reclaim the biggest pool and retry ONCE. Without
    // this the host retries the identical failing build every frame,
    // forever, displaying a stale band's scene — "cells at the wrong zooms".
    const hold = GeomHold.take();
    defer hold.release();
    return renderComposeGpuSceneInner(src, lon, lat, zoom, w, h, palette, settings, pixel_ratio) catch |err| {
        note("gpu scene: build failed ({s}) — dropping tile geometry cache and retrying\n", .{@errorName(err)});
        geomDropAll();
        return renderComposeGpuSceneInner(src, lon, lat, zoom, w, h, palette, settings, pixel_ratio);
    };
}

// ---- parallel per-tile portrayal (the view build's fan-out) -------------------
// A coarse view portrays 28-35 tiles and they do not interact: each is composed
// from the partition and tessellated into its own arena. Serially that was the
// whole cost of a zoom-out (885/1101/1442 ms for z7/z6/z4 on a Tab M9), on ONE
// core of eight. Only the misses fan out — see renderComposeGpuSceneInner.

const MAX_COMPOSE_WORKERS = 8;

const TileSlot = struct {
    t: scene.ViewTiles.Tile,
    key: GeomKey,
    /// Non-null when the cache already had it: the workers skip this slot.
    hit: ?*GpuScene,
    built: ?*GpuScene = null,
    err: ?[]const u8 = null,
};

const ComposeTileCtx = struct {
    next: std.atomic.Value(usize),
    slots: []TileSlot,
    src: *compose_mod.ComposeSource,
    palette: render.resolve.PaletteId,
    settings: *const render.resolve.Settings,
    pixel_ratio: f64,
};

/// How many threads to portray `fresh` misses with. The frame-critical render
/// thread needs a core of its own — on the 2-big/6-little phones this targets,
/// taking every core just moves the stall — so this leaves one behind and caps
/// at 4: each worker holds a whole tile's compose working set, and the app has
/// been lmkd-killed on this workload before. TILE57_COMPOSE_WORKERS overrides.
fn composeWorkerCount(fresh: u32) usize {
    if (std.c.getenv("TILE57_COMPOSE_WORKERS")) |v| {
        const s = std.mem.span(v);
        if (std.fmt.parseInt(usize, s, 10)) |n| {
            return @max(1, @min(n, MAX_COMPOSE_WORKERS));
        } else |_| {}
    }
    const cpus = std.Thread.getCpuCount() catch 2;
    const n = @min(@max(cpus -| 1, 1), 4);
    return @max(1, @min(n, fresh));
}

fn composeTileWorker(ctx: *ComposeTileCtx) void {
    while (true) {
        const i = ctx.next.fetchAdd(1, .monotonic);
        if (i >= ctx.slots.len) return;
        const s = &ctx.slots[i];
        if (s.hit != null) continue; // cache hit — nothing to portray
        if (composeTileGpuScene(ctx.src, s.key.step, s.t.z, s.t.x, s.t.y, ctx.palette, ctx.settings, ctx.pixel_ratio, false)) |built| {
            s.built = built;
        } else |err| {
            s.err = @errorName(err);
        }
    }
}

fn runComposeTileWorkers(ctx: *ComposeTileCtx, n: usize) void {
    // The comptime lhs prunes the spawn code on a single-threaded build (wasm).
    if (@import("builtin").single_threaded or n <= 1) return composeTileWorker(ctx);
    var threads: [MAX_COMPOSE_WORKERS]std.Thread = undefined;
    var spawned: usize = 0;
    while (spawned < n - 1) : (spawned += 1) {
        threads[spawned] = rank.spawn(.{}, composeTileWorker, .{ctx}) catch break;
    }
    composeTileWorker(ctx); // this thread portrays too
    for (threads[0..spawned]) |t| t.join();
}

/// Populate the process-wide lazies a portrayal reads, on THIS thread, before any
/// worker touches them, so that no worker waits for another at their guards.
fn warmSharedForCompose(a: std.mem.Allocator, palette: render.resolve.PaletteId, pixel_ratio: f64) void {
    _ = sharedColors() catch {};
    sharedGpuAtlases(pixel_ratio).release();
    if (viewSymbolStore(a, palette)) |st| st.deinit() else |_| {}
}

fn renderComposeGpuSceneInner(src: *compose_mod.ComposeSource, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, pixel_ratio: f64) !*GpuScene {
    geomInvalidate(settings, pixel_ratio);
    g_geom_floor = g_geom_gen + 1; // eviction never touches this walk's tiles
    const out = try gpa.create(GpuScene);
    errdefer gpa.destroy(out);
    out.* = .{ .arena = std.heap.ArenaAllocator.init(gpa), .scene = undefined };
    errdefer out.arena.deinit();

    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();
    const sa = scratch.allocator();
    var parts = std.ArrayList(render.gpu.Scene).empty;
    var cands = std.ArrayList(render.gpu.LabelCandidate).empty;

    var vt = viewTiles(lon, lat, zoom, w, h);
    // A tile that fails to build ends the call: a hole in the scene looks like open water.
    var total: u32 = 0;
    var empty: u32 = 0; // tiles that contributed NO geometry this call
    var fresh: u32 = 0; // tiles portrayed this call (the rest were cache hits)
    // Empty tiles are NEVER cached: a truly-empty (open ocean) tile rebuilds
    // for the cost of one partition classify, and a TRANSIENTLY empty one —
    // whatever emptied it — must not become a hole that sticks until eviction.
    // They still contribute to THIS call, so their arenas live until after
    // assemble copies out of them.
    var ephemeral = std.ArrayList(*GpuScene).empty;
    defer for (ephemeral.items) |e| e.deinit();

    // The view's tiles are INDEPENDENT of one another, so the misses portray in
    // parallel; the cache and the paint order stay strictly serial around that.
    // Three phases:
    //   1. serial   — walk ViewTiles, take the cache hits (LRU touch included)
    //   2. parallel — portray only the misses, each into its own slot
    //   3. serial   — publish in TILE ORDER: put, count, append
    // Phase 3 in the original walk order is what keeps `parts` (and therefore the
    // scene digest) identical to the one-thread build; the workers touch nothing
    // shared but their own slot.
    const step = src.viewStep(lat, zoom);
    var slots = std.ArrayList(TileSlot).empty;
    while (vt.next()) |t| {
        total += 1;
        const key = GeomKey{ .handle = @intFromPtr(src), .step = step, .z = t.z, .x = t.x, .y = t.y };
        const hit = geomGet(key);
        if (hit == null) fresh += 1;
        try slots.append(sa, .{ .t = t, .key = key, .hit = hit });
    }
    if (fresh > 0) {
        warmSharedForCompose(sa, palette, pixel_ratio);
        var ctx = ComposeTileCtx{
            .next = std.atomic.Value(usize).init(0),
            .slots = slots.items,
            .src = src,
            .palette = palette,
            .settings = settings,
            .pixel_ratio = pixel_ratio,
        };
        runComposeTileWorkers(&ctx, composeWorkerCount(fresh));
    }
    errdefer for (slots.items) |s| if (s.built) |b| b.deinit();
    for (slots.items) |*s| {
        if (s.hit == null) {
            // A worker that ran out of memory could not reclaim (the cache is
            // this thread's alone) — retry it here, where geomDropCold is safe.
            if (s.err != null and s.built == null and std.mem.eql(u8, s.err.?, "OutOfMemory")) {
                if (renderComposeTileGpuScene(src, step, s.t.z, s.t.x, s.t.y, palette, settings, pixel_ratio)) |b| {
                    s.built = b;
                    s.err = null;
                } else |e2| s.err = @errorName(e2);
            }
            if (s.err) |e| {
                if (std.mem.eql(u8, e, "OutOfMemory")) return error.OutOfMemory;
                // With a hole the picture looks like open water.
                note("TILE LOST z{d}/{d}/{d}: {s}\n", .{ s.t.z, s.t.x, s.t.y, e });
                return error.TileGen;
            }
            const built = s.built orelse return error.TileGen;
            if (built.scene.vertices.len == 0 and built.scene.quads.len == 0) {
                empty += 1;
                try ephemeral.append(sa, built);
                s.built = null;
                try parts.append(sa, built.scene);
                try cands.appendSlice(sa, built.candidates);
                continue;
            }
            s.built = null;
            geomPut(s.key, built);
        }
        if (geomGet(s.key)) |g| {
            if (g.scene.vertices.len == 0 and g.scene.quads.len == 0) empty += 1;
            try parts.append(sa, g.scene);
            try cands.appendSlice(sa, g.candidates);
        } else return error.OutOfMemory; // geomPut had no room for it, and freed it
    }
    // Not necessarily wrong (open ocean beyond coverage IS empty), but the
    // first thing to read when tile-shaped holes appear over charted ground.
    if (empty > 0) note("gpu scene z{d}: {d}/{d} tiles empty ({d} fresh)\n", .{ vt.z, empty, total, fresh });

    const memory = heap.Watch.start(); // each tile above has its own
    const signs = try src.viewSigns(sa, groundOf(vt, lon, lat, w, h, 0, settings), step, vt.z, settings.ignore_scamin, true);
    try signScene(sa, signs, vt.z, 1, palette, settings, pixel_ratio, &parts, &cands);
    turnLabels(cands.items, lon);
    try parts.append(sa, try render.gpu.assembleLabels(sa, sa, cands.items, zoom, lat, settings.ignore_scamin));

    out.scene = try render.gpu.assemble(out.arena.allocator(), sa, parts.items);
    try memory.check();
    return out;
}

/// ONE composed tile into a draw-ready scene — the per-tile twin of
/// renderComposeGpuScene, for a host that caches tiles (see Chart.renderTileGpuScene).
pub fn renderComposeTileGpuScene(src: *compose_mod.ComposeSource, step: u8, z: u8, x: u32, y: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, pixel_ratio: f64) !*GpuScene {
    return composeTileGpuScene(src, step, z, x, y, palette, settings, pixel_ratio, true);
}

/// `may_reclaim` is FALSE on the view build's worker threads: the geometry cache
/// belongs to the calling thread, so a worker must not geomDropCold to satisfy its
/// own OOM. It reports the error instead and the serial phase retries with reclaim.
fn composeTileGpuScene(src: *compose_mod.ComposeSource, step: u8, z: u8, x: u32, y: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, pixel_ratio: f64, may_reclaim: bool) !*GpuScene {
    var memory = heap.Watch.start();
    const out = try gpa.create(GpuScene);
    errdefer gpa.destroy(out);
    out.* = .{ .arena = std.heap.ArenaAllocator.init(gpa), .scene = undefined };
    errdefer out.arena.deinit();

    const colors = try sharedColors();
    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();
    const sa = scratch.allocator();
    const store = try viewSymbolStore(sa, palette);
    defer store.deinit();

    var gs = try render.gpu.GpuSurface.init(sa, colors, palette, settings, @floatFromInt(z));
    defer gs.deinit();
    gs.store = store.asStore();
    const atl = sharedGpuAtlases(pixel_ratio);
    defer atl.release();
    gs.sprites = atl.sprites;
    gs.glyphs = atl.glyphs;
    gs.glyphs_bold = atl.glyphs_bold;
    gs.glyphs_italic = atl.glyphs_italic;
    gs.stretch = render.gpu.VIEW_STRETCH;
    gs.setTile(z, x, y);
    const surf = gs.asSurface();
    try surf.beginScene(z);
    // A per-tile OutOfMemory reclaims the biggest pool and retries once —
    // without this, coarse tiles vanished one by one on a memory-limited
    // device while every counter upstream read healthy.
    try memory.check();
    const tile_res = src.tileContent(sa, step, z, x, y, surf.wantsFar()) catch |err| blk: {
        if (err == error.OutOfMemory and may_reclaim) {
            geomDropCold(); // NOT geomDropAll: the walk's own tiles are still referenced
            memory = .start();
            break :blk src.tileContent(sa, step, z, x, y, surf.wantsFar());
        }
        break :blk err;
    };
    if (tile_res) |res| switch (res.content) {
        // Seam-composed: the features come back decoded — portray them as-is.
        .layers => |layers| try scene.replayTile(sa, surf, layers),
        // Verbatim single-owner blob: decode the stored MLT, then portray.
        .bytes => |bytes| try scene.replayTile(sa, surf, try mlt.decodeFor(sa, bytes, surf.wantsFar())),
        // Nothing served: say why — the owner with no tile, or charted
        // ground the tier map gave to nobody. (True ocean stays silent.)
        .none => src.explainEmpty(step, z, x, y),
    } else |err| return err;
    out.scene = try gs.build(out.arena.allocator());
    out.candidates = try gs.takeCandidates(out.arena.allocator());
    try memory.check();
    return out;
}

/// The tiles for a view at `zoom`.
fn viewTiles(lon: f64, lat: f64, zoom: f64, w: u32, h: u32) scene.ViewTiles {
    return scene.ViewTiles.init(lon, lat, zoom, w, h, @floatCast(tile.viewTilePx(zoom)));
}

/// The pick's tolerance in px, and the contract a shell's mark makes.
///
/// A shell marks the pick with a circle 34 px across. Everything under that
/// circle must be in the report, so the tolerance is the mark's radius. A
/// smaller tolerance misses objects the circle plainly covers.
pub const PICK_RADIUS_PX = 17.0;

/// The ground of a view, for the signs of areas that it cuts.
fn groundOf(vt: scene.ViewTiles, lon: f64, lat: f64, w: u32, h: u32, turn: f64, settings: *const render.resolve.Settings) compose_mod.viewsigns.View {
    return .of(lon, lat, w, h, turn, vt.z, vt.pt, settings.size_scale * settings.device_scale);
}

/// The symbols for the signs of cut areas, for each palette. A view draws a few signs,
/// and a new store reads the whole catalogue. Only under `sign_lock`.
var sign_stores: [3]?*sprite.CatalogStore = .{ null, null, null };
var sign_lock: pmtiles.Lock = .{};

/// A scene with the signs of areas that the view cuts, in the memory of `a`.
fn signScene(a: std.mem.Allocator, signs: []const compose_mod.TileSigns, z: u8, stretch: f64, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, pixel_ratio: f64, parts: *std.ArrayList(render.gpu.Scene), cands: *std.ArrayList(render.gpu.LabelCandidate)) !void {
    if (signs.len == 0) return;
    sign_lock.lock();
    defer sign_lock.unlock();
    const kept = &sign_stores[@backingInt(palette)];
    if (kept.* == null) kept.* = try viewSymbolStore(gpa, palette);
    const atl = sharedGpuAtlases(pixel_ratio);
    defer atl.release();
    for (signs) |s| {
        var gs = try render.gpu.GpuSurface.init(a, try sharedColors(), palette, settings, @floatFromInt(z));
        gs.store = kept.*.?.asStore();
        gs.sprites = atl.sprites;
        gs.glyphs = atl.glyphs;
        gs.glyphs_bold = atl.glyphs_bold;
        gs.glyphs_italic = atl.glyphs_italic;
        gs.stretch = render.gpu.VIEW_STRETCH * stretch;
        gs.setTile(z, s.x, s.y);
        const surf = gs.asSurface();
        try surf.beginScene(z);
        try scene.replayTile(a, surf, s.layers);
        try parts.append(a, try gs.build(a));
        try cands.appendSlice(a, try gs.takeCandidates(a));
    }
}

/// The areas of an archive that have a sign, in `keep`. A list that does not read gives
/// none.
fn signAreas(keep: std.mem.Allocator, a: std.mem.Allocator, rd: *pmtiles.Reader) ![]const compose_mod.viewsigns.Area {
    const signs = compose_mod.movesigns.signsOf(keep, a, rd) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return if (rd.maker == null) &.{} else err,
    };
    return compose_mod.viewsigns.Area.list(keep, signs);
}

const Covered = compose_mod.viewsigns.Covered;

/// The signs of the areas that one picture of an archive cuts, drawn over its tiles.
/// `cov` is the coverage of the chart, and `scale` its compilation scale, or 0.
pub fn drawArchiveSigns(a: std.mem.Allocator, ps: *render.pixel.PixelSurface, rd: *pmtiles.Reader, cov: []const []const []const s57.LonLat, scale: i32, vt: scene.ViewTiles, lon: f64, lat: f64, w: u32, h: u32) !void {
    var taken = compose_mod.viewsigns.Taken.empty;
    var signs = compose_mod.SignSource{ .a = a, .from = .{ .reader = rd }, .cscl = scale, .z = vt.z, .far = ps.asSurface().wantsFar() };
    const view = groundOf(vt, lon, lat, w, h, 0, ps.settings);
    const moves = try compose_mod.viewsigns.find(a, view, try signAreas(a, a, rd), &.{}, Covered{ .rings = cov }, &signs, null, 0, &taken);
    try drawSigns(a, ps, vt, try signs.tiles(a, moves));
}

/// Draws the signs of areas that a picture cuts, over the tiles of `vt`.
fn drawSigns(a: std.mem.Allocator, ps: *render.pixel.PixelSurface, vt: scene.ViewTiles, signs: []const compose_mod.TileSigns) !void {
    if (signs.len == 0) return;
    var tiles = vt;
    while (tiles.next()) |t| for (signs) |s| {
        if (s.x != t.x or s.y != t.y) continue;
        ps.setOrigin(t.origin_x, t.origin_y);
        try scene.replayTile(a, ps.asSurface(), s.layers);
    };
}

/// Replays composed tiles through `surf`. `q` is its state, with the point in the
/// units of each tile. A tile that does not read is an error: without it the place looks
/// like open water.
fn composeReplay(src: *compose_mod.ComposeSource, a: std.mem.Allocator, step: u8, z: u8, tiles: []const Chart.QueryTile, surf: render.surface.Surface, q: anytype) !void {
    for (tiles) |qt| {
        q.qx = qt.qx;
        q.qy = qt.qy;
        const res = try src.tileContent(a, step, z, qt.tx, qt.ty, surf.wantsFar());
        switch (res.content) {
            .layers => |layers| try scene.replayTile(a, surf, layers),
            .bytes => |bytes| try scene.replayTile(a, surf, try mlt.decodeFor(a, bytes, surf.wantsFar())),
            .none => continue,
        }
    }
}

/// The same with the tiles of `ask`, for a question that a person asks again and again.
fn replayAsked(ask: *compose_mod.asked.Question, a: std.mem.Allocator, step: u8, z: u8, tiles: []const Chart.QueryTile, surf: render.surface.Surface, q: anytype) !void {
    for (tiles) |qt| {
        q.qx = qt.qx;
        q.qy = qt.qy;
        try scene.replayTile(a, surf, try ask.layers(.{ .step = step, .z = z, .x = qt.tx, .y = qt.ty, .far = surf.wantsFar() }));
    }
}

/// The level of the tiles that a question about a view at `zoom` reads: `level`, or with
/// null the one that a map with tiles of 512 px takes. A map can draw another one, as one
/// that takes the nearest level does. The charts are those of `ComposeSource.stepOnScreen`.
fn composeLevel(src: *const compose_mod.ComposeSource, zoom: f64, level: ?u8) u8 {
    return @max(@min(level orelse tile.viewLevel(zoom), src.loop_max), src.minz);
}

/// `Chart.waterAround` over a runtime compositor, across the borders of the charts.
pub fn composeWaterAround(src: *compose_mod.ComposeSource, lon: f64, lat: f64, zoom: f64, max_px: f64, bearing: f64, out: []f32) !void {
    return composeWaterAtLevel(src, lon, lat, zoom, null, max_px, bearing, out);
}

/// The same from the tiles of `level`, for a map that draws those at `zoom`.
pub fn composeWaterAtLevel(src: *compose_mod.ComposeSource, lon: f64, lat: f64, zoom: f64, level: ?u8, max_px: f64, bearing: f64, out: []f32) !void {
    const memory = heap.Watch.start();
    try tile.checkView(lon, lat, zoom, 1, 1);
    if (!std.math.isFinite(max_px) or !std.math.isFinite(bearing)) return error.InvalidView;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    // The water ends where the shore of the tile on the screen is.
    const z = composeLevel(src, zoom, level);
    const upp = render.query.unitsPerPx(tile.EXTENT, @floatFromInt(z), zoom);
    var ws: render.water.WaterSurface = .{ .scale = .at(zoom, lat), .units_per_px = upp };
    var slots: [4]Chart.QueryTile = undefined;
    var ask: compose_mod.asked.Question = .{ .src = src };
    defer ask.deinit();
    try replayAsked(&ask, arena.allocator(), src.stepOnScreen(lat, zoom, level), z, Chart.waterTiles(lon, lat, z, upp, &slots), ws.asSurface(), &ws);
    try memory.check(); // a rock too few is water
    ws.reach(max_px, bearing, out);
}

fn floorInt(v: f64) i64 {
    return @intFromFloat(@floor(v));
}

/// The contour that the charts of a view draw in place of the safety contour `safety`,
/// because they lack it. The deepest one, or null when they have it or need none. `level`
/// is the one of the tiles that the map draws at `zoom`, as for `composeQueryAtLevel`.
pub fn composeDeeperContour(src: *compose_mod.ComposeSource, lon: f64, lat: f64, zoom: f64, level: ?u8, w: u32, h: u32, safety: f64) !?f64 {
    try tile.checkView(lon, lat, zoom, w, h);
    if (!std.math.isFinite(safety)) return error.InvalidView;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const z = composeLevel(src, zoom, level);
    const upp = render.query.unitsPerPx(tile.EXTENT, @floatFromInt(z), zoom);
    const ext: f64 = @floatFromInt(tile.EXTENT);
    const half = [2]f64{ @as(f64, @floatFromInt(w)) / 2 * upp, @as(f64, @floatFromInt(h)) / 2 * upp };
    var cs: render.contour.ContourSurface = .{ .want = @floatCast(safety), .half = half };
    const n: i64 = @as(i64, 1) << @intCast(z);
    const at = tile.lonLatToWorld(lon, lat);
    const mid = [2]f64{ (at[0] - @floor(at[0])) * @as(f64, @floatFromInt(n)), std.math.clamp(at[1], 0, 1) * @as(f64, @floatFromInt(n)) };
    // One turn of the world at most.
    const reach = [2]f64{ @min(half[0] / ext, @as(f64, @floatFromInt(n)) / 2), half[1] / ext };
    var y: i64 = @max(0, floorInt(mid[1] - reach[1]));
    while (y <= @min(n - 1, floorInt(mid[1] + reach[1]))) : (y += 1) {
        var x = floorInt(mid[0] - reach[0]);
        while (x <= floorInt(mid[0] + reach[0])) : (x += 1) {
            _ = arena.reset(.retain_capacity);
            const one = [_]Chart.QueryTile{.{
                .tx = @intCast(@mod(x, n)),
                .ty = @intCast(y),
                .qx = (mid[0] - @as(f64, @floatFromInt(x))) * ext,
                .qy = (mid[1] - @as(f64, @floatFromInt(y))) * ext,
            }};
            try composeReplay(src, arena.allocator(), src.stepOnScreen(lat, zoom, level), z, &one, cs.asSurface(), &cs);
        }
    }
    // A tile has the depth with 32 bits. Each whole foot has at most four decimals of a
    // meter. With fewer, 30 ft would come back as a little less, and read 29.
    return if (cs.drawn) |d| @round(@as(f64, d) * 10_000) / 10_000 else null;
}

/// The deepest tiles that a way reads. At this zoom one unit is less than 0.2 m.
const WAY_ZOOM = 16;

/// What lies in the way of a vessel, across the borders of the charts, in the order of
/// the way. The finds and their texts are in `a`. See `render.way`.
///
/// It reads the deepest tiles at the last step, where each chart has begun, so what a view
/// hides counts too. A coarser chart
/// serves where no finer one is. Where even that has nothing, the find is `no_chart`.
/// A tile that does not read is an error: with less, the way would look clear.
pub fn composeWay(src: *compose_mod.ComposeSource, a: std.mem.Allocator, points: []const render.way.Point, vessel: render.way.Vessel) ![]const render.way.Find {
    const memory = heap.Watch.start();
    var legs = render.way.Legs.init(points) orelse return error.InvalidView;
    if (!std.math.isFinite(vessel.safety_contour)) return error.InvalidView;
    if (vessel.height) |h| if (!std.math.isFinite(h)) return error.InvalidView;
    const z = @max(@min(WAY_ZOOM, src.loop_max), src.minz);
    const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));
    var finds: std.ArrayList(render.way.Find) = .empty;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var tiles = std.heap.ArenaAllocator.init(gpa);
    defer tiles.deinit();
    var start: f64 = 0;
    while (legs.next()) |leg| : (start += leg.length) {
        _ = arena.reset(.retain_capacity);
        var ws: render.way.WaySurface = try .init(arena.allocator(), a, &finds, leg, vessel, start);
        const surf = ws.asSurface();
        const b = leg.bounds();
        var y: i64 = @max(0, tileAxis(b[1], n));
        while (y <= @min(tileAxis(b[3], n), @as(i64, @intFromFloat(n)) - 1)) : (y += 1) {
            var x = tileAxis(b[0], n);
            while (x <= tileAxis(b[2], n)) : (x += 1) {
                if (!leg.meets(@as(f64, @floatFromInt(x)) / n, @as(f64, @floatFromInt(y)) / n, 1 / n)) continue;
                _ = tiles.reset(.retain_capacity);
                const ta = tiles.allocator();
                const ty: u32 = @intCast(y);
                // The columns go around the world.
                const res = try src.tileContent(ta, std.math.maxInt(u8), z, @intCast(@mod(x, @as(i64, @intFromFloat(n)))), ty, true);
                const layers = switch (res.content) {
                    .layers => |l| l,
                    .bytes => |bytes| try mlt.decodeFor(ta, bytes, true),
                    .none => continue,
                };
                ws.at(z, x, ty);
                try scene.replayTile(ta, surf, layers);
            }
        }
        try ws.finish();
    }
    std.mem.sort(render.way.Find, finds.items, {}, render.way.before);
    try memory.check(); // the way can look clear without a danger
    return finds.items;
}

fn tileAxis(world: f64, n: f64) i64 {
    return @intFromFloat(@floor(world * n));
}

/// Puts each label on the side of the world that is nearest to the middle of the
/// view, so that two labels beside the 180th meridian are beside each other.
fn turnLabels(cands: []render.gpu.LabelCandidate, lon: f64) void {
    const middle = lon / 360 + 0.5;
    for (cands) |*c| c.ax += @floatCast(@round(middle - c.ax));
}

/// Cursor object-query over a runtime compositor (the S-52 §10.8 pick across the
/// whole composed set — seams included): replay the composed tile covering
/// (lon,lat) at the view zoom through a QuerySurface and report each feature the
/// point falls in via `cb`.
pub fn composeQueryPoint(src: *compose_mod.ComposeSource, lon: f64, lat: f64, zoom: f64, settings: ?*const render.resolve.Settings, cb: *const render.query.QueryCb) !void {
    return composeQueryAtLevel(src, lon, lat, zoom, null, settings, cb);
}

/// The same for the finer chart that waits under the point (ComposeSource.heldIn): what a
/// person would find there further in. With no such chart it calls nothing.
pub fn composeQueryHeld(src: *compose_mod.ComposeSource, lon: f64, lat: f64, zoom: f64, level: ?u8, settings: ?*const render.resolve.Settings, cb: *const render.query.QueryCb) !void {
    try tile.checkView(lon, lat, zoom, 1, 1);
    const held = src.heldIn(.{ lon, lat, lon, lat }, zoom, level) orelse return;
    return composeQueryAtStep(src, lon, lat, zoom, held.step, held.level, false, settings, cb);
}

/// The same from the tiles of `level`, for a map that draws those at `zoom`. What a chart
/// shows at a scale (SCAMIN) and the size of the pick stay those of `zoom`.
pub fn composeQueryAtLevel(src: *compose_mod.ComposeSource, lon: f64, lat: f64, zoom: f64, level: ?u8, settings: ?*const render.resolve.Settings, cb: *const render.query.QueryCb) !void {
    try tile.checkView(lon, lat, zoom, 1, 1);
    return composeQueryAtStep(src, lon, lat, zoom, src.stepOnScreen(lat, zoom, level), level, false, settings, cb);
}

/// The same from the charts of `step`, for a map whose tiles are still those of another
/// scale than the one of its view (`ComposeSource.tileAtStep`).
pub fn composeQueryOfStep(src: *compose_mod.ComposeSource, step: u8, lon: f64, lat: f64, zoom: f64, settings: ?*const render.resolve.Settings, cb: *const render.query.QueryCb) !void {
    return composeQueryAtStep(src, lon, lat, zoom, step, null, false, settings, cb);
}

/// The same from the tiles of `level` with the charts of `step`: what a map has on the
/// screen that draws `ComposeSource.tileAtStep` at a level of its own, with the generated
/// style. A ring, an arc, or a short leg of a light answers where the line of the tile is.
pub fn composeQueryOfTiles(src: *compose_mod.ComposeSource, step: u8, level: ?u8, lon: f64, lat: f64, zoom: f64, settings: ?*const render.resolve.Settings, cb: *const render.query.QueryCb) !void {
    return composeQueryAtStep(src, lon, lat, zoom, step, level, true, settings, cb);
}

fn composeQueryAtStep(src: *compose_mod.ComposeSource, lon: f64, lat: f64, zoom: f64, step: u8, level: ?u8, figure_lines: bool, settings: ?*const render.resolve.Settings, cb: *const render.query.QueryCb) !void {
    const memory = heap.Watch.start();
    try tile.checkView(lon, lat, zoom, 1, 1);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // Query the tile at the VIEW zoom, clamped into the served range: its features
    // are already SCAMIN-bucketed to what's displayed and the pick radius (tile
    // units) maps to a constant on-screen distance.
    const z = composeLevel(src, zoom, level);
    const zc: f64 = @floatFromInt(z);
    const at = tile.tileAt(lon, lat, z);
    const tx = at.x;
    const ty = at.y;
    const local = tile.project(at.lon, lat, z, tx, ty, tile.EXTENT);
    // Symbol geometry, so the pick answers on the mark a symbol draws and not on
    // its anchor alone. The store is per-palette but the geometry is not — a
    // palette supplies only fill and stroke colours — so the day store serves
    // every pick. A store failure degrades to the anchor radius.
    const store: ?*sprite.CatalogStore = sharedStore(.day) catch null;
    const upp = render.query.unitsPerPx(tile.EXTENT, zc, zoom);
    var dedupe = Chart.PickDedupe{ .inner = cb, .alloc = a };
    const inner_cb = dedupe.cb();
    var qs = render.query.QuerySurface{
        .qx = @floatFromInt(local.x),
        .qy = @floatFromInt(local.y),
        .radius = PICK_RADIUS_PX * upp, // whatever the tile is stretched to
        .scale = .at(zoom, lat),
        .figure_lines = figure_lines,
        .settings = settings,
        .cb = &inner_cb,
        .store = if (store) |st| st.asStore() else null,
        .units_per_px = upp,
    };
    const surf = qs.asSurface();
    try surf.beginScene(z);
    var slots: [4]Chart.QueryTile = undefined;
    var ask: compose_mod.asked.Question = .{ .src = src };
    defer ask.deinit();
    try replayAsked(&ask, a, step, z, Chart.pickQueryTiles(@floatFromInt(local.x), @floatFromInt(local.y), tx, ty, z, Chart.pickReach(upp * @max(1, qs.size())), &slots), surf, &qs);
    _ = surf.endScene(a) catch {};
    try memory.check();
}

/// The metadata JSON blob of a PMTiles archive (decompressed), duped into `a`, or null
/// if the archive carries none. For a host to read the embedded scamin / coverage
/// without a full open. This engine writes metadata uncompressed; gzip is handled for
/// archives from another writer.
pub fn pmtilesMetadata(a: std.mem.Allocator, archive: []const u8) !?[]u8 {
    var r = try pmtiles.Reader.init(a, archive);
    defer r.deinit();
    const meta = (try r.metadataJson(a)) orelse return null;
    return meta.owned orelse try a.dupe(u8, meta.text);
}

/// Decode the per-cell coverage embedded in a baked per-cell archive's metadata, or
/// null if absent. The whole result (rings + strings) is allocated in `a`. The
/// composite stitcher calls this over each cell's archive to rebuild the ownership
/// partition without re-parsing the source .000.
pub fn decodedCoverageFromArchive(a: std.mem.Allocator, archive: []const u8) !?scene.coverage.ChartCoverage {
    const json = (try pmtilesMetadata(a, archive)) orelse return null;
    return scene.coverage.decodeFromMetadata(a, gpa, json);
}

/// Populate the process-global READ-ONLY registries (the S-100 feature catalogue and
/// the tables of line styles and patterns) on the CALLING thread. The first chart does
/// it too, and a second thread waits for it, so a host calls this only to have the
/// wait at its start.
pub fn warmup() void {
    catalogue.warmUp() catch heap.fail();
    registerLinestyles() catch heap.fail();
}

/// Register the complex line styles and the patterns of the embedded catalogue.
/// The second call and each later one change nothing.
pub fn registerLinestyles() error{OutOfMemory}!void {
    var ls_srcs = std.ArrayList(style.LineStyleSrc).empty;
    defer ls_srcs.deinit(gpa);
    for (embedded_assets.linestyles) |e| try ls_srcs.append(gpa, .{ .id = e.name, .xml = e.bytes });
    try scene.linestyle.registerLinestylesXml(gpa, ls_srcs.items);
    try registerPatterns();
}

var patterns_once: s101.Once = .{};

/// The grid of each pattern and the drawing of its sign, in px.
fn registerPatterns() error{OutOfMemory}!void {
    if (!patterns_once.begin()) return;
    var ok = false;
    defer patterns_once.end(ok);
    for (embedded_assets.areafills) |fill| {
        const symbol = scene.areasigns.symbolOf(fill.bytes) orelse continue;
        for (embedded_assets.symbols) |s| {
            if (std.mem.eql(u8, s.name, symbol)) try scene.areasigns.registerXml(gpa, fill.name, fill.bytes, s.bytes);
        }
    }
    ok = scene.areasigns.count() > 0;
}

// Parallel open worker: peek each cell's band + bbox and copy its bytes.
/// The files of a chart in memory, as copies.
fn dupeInput(in: ChartInput) !source.Files {
    const base = try gpa.dupe(u8, in.base);
    errdefer gpa.free(base);
    const ups = try gpa.alloc(source.Update, in.updates.len);
    var n: usize = 0;
    errdefer {
        for (ups[0..n]) |u| gpa.free(u.bytes.?);
        gpa.free(ups);
    }
    for (in.updates) |u| {
        ups[n] = .{ .bytes = try gpa.dupe(u8, u) };
        n += 1;
    }
    return .{ .base = base, .updates = ups, .looked = in.updates.len > 0 };
}

const OpenWork = struct {
    inputs: []const ChartInput,
    out: []LazyCell,
    ok: []bool,

    fn run(uptr: *anyopaque, i: usize, scratch: std.mem.Allocator) void {
        _ = scratch; // persistent outputs go straight to `gpa`
        const c: *OpenWork = @ptrCast(@alignCast(uptr));
        const in = c.inputs[i];
        const meta = peekMeta(in.base) orelse return;
        const bbox = meta.bounds orelse return;
        const files = dupeInput(in) catch return;
        const name = if (in.name.len > 0) (gpa.dupe(u8, in.name) catch "") else "";
        c.out[i] = .{ .files = files, .name = name, .bbox = bbox, .band = bake_enc.bandOf(meta.cscl), .cscl = meta.cscl };
        c.ok[i] = true;
    }
};

/// Why a chart of a set is not in it.
pub const LostError = source.Error || error{ WrongCrc, NoExtent, InvalidCell, NotInCatalogue };

/// A chart of a set that did not open.
pub const Lost = struct { file: []const u8, err: LostError };

fn freeLost(l: *std.ArrayList(Lost)) void {
    for (l.items) |x| gpa.free(x.file);
    l.deinit(gpa);
}

fn noReader(_: ?*anyopaque, _: usize, _: *ChartBytes) callconv(.c) bool {
    return false;
}

/// What is in an open chart, or in each chart of a set: see `Chart.report`.
pub const SetReport = struct {
    pub const Row = struct {
        /// The file or the name that the chart came from, empty when unknown.
        file: []const u8,
        /// The dataset name with no extension.
        name: []const u8,
        /// Null for an archive that does not say: another program baked it, or
        /// an older bake.
        source: ?source.Report,
    };
    charts: []const Row,
    lost: []const Lost,

    /// True when each chart opened, and has each update that its files have.
    pub fn complete(self: SetReport) bool {
        if (self.lost.len > 0) return false;
        for (self.charts) |c| if (!(c.source orelse return false).complete()) return false;
        return true;
    }

    /// True when the producer withdrew one of the charts.
    pub fn cancelled(self: SetReport) bool {
        for (self.charts) |c| if (c.source) |r| if (r.cancelled) return true;
        return false;
    }

    /// `{"complete":false,"charts":[{"file":"A.000","name":"A","source":{...}}],
    /// "lost":[{"file":"B.000","text":"the chart has no feature records"}]}`. See
    /// `source.Report.json` for the source object. `all` false leaves out the
    /// charts that are complete and not cancelled.
    pub fn json(self: SetReport, a: std.mem.Allocator, all: bool) ![]u8 {
        var out = std.ArrayList(u8).empty;
        errdefer out.deinit(a);
        try out.print(a, "{{\"complete\":{},\"charts\":[", .{self.complete()});
        var first = true;
        for (self.charts) |c| {
            if (!all) if (c.source) |r| if (r.complete() and !r.cancelled) continue;
            if (!first) try out.append(a, ',');
            first = false;
            try out.appendSlice(a, "{\"file\":");
            try appendJsonStr(a, &out, c.file);
            try out.appendSlice(a, ",\"name\":");
            try appendJsonStr(a, &out, c.name);
            try out.appendSlice(a, ",\"source\":");
            if (c.source) |r| {
                const j = try r.json(a);
                defer a.free(j);
                try out.appendSlice(a, j);
            } else try out.appendSlice(a, "null");
            try out.append(a, '}');
        }
        try out.appendSlice(a, "],\"lost\":[");
        for (self.lost, 0..) |l, i| {
            if (i > 0) try out.append(a, ',');
            try out.appendSlice(a, "{\"file\":");
            try appendJsonStr(a, &out, l.file);
            try out.appendSlice(a, ",\"text\":");
            try appendJsonStr(a, &out, errors.describe(l.err));
            try out.append(a, '}');
        }
        try out.appendSlice(a, "]}");
        return out.toOwnedSlice(a);
    }
};

/// The public chart handle. Open with `openFile`/`openBytes`/`openCharts`;
/// release with `deinit`.
pub const Chart = struct {
    /// The tiles of a chart that is open from its files (openTiles).
    tiles: ?*live_tiles.Tiles = null,
    backend: Backend,
    data: ?[]u8 = null, // owned archive bytes (PMTiles backend only)
    /// Where this chart was opened from, when it came from a path (owned; null
    /// for byte-backed opens). The compositor uses it to find the ownership
    /// partition sidecar the bake wrote next to the archives, so a host never
    /// has to know that file exists.
    source_path: ?[]u8 = null,
    /// The charts of a set that are not in the results: those that the open left
    /// out, and those that a later read did not open. The open succeeds while
    /// one chart reads, so a host reads this to tell a set with a gap in it from
    /// a complete one. `report` gives it with the updates of each chart.
    lost: std.ArrayList(Lost) = .empty,
    /// The length of `lost`.
    skipped_cells: u32 = 0,
    // See `isOutdated`.
    outdated: bool = false,
    incomplete: bool = false,
    cache: std.AutoHashMap(u64, []u8), // tile key -> MVT bytes (owned)
    cache_max: usize = 8192,
    // Emit the per-feature pick-report attrs (s57/cell) on live-generated tiles.
    // Defaults ON; the C ABI open can turn it off for lean tiles. (No effect on a
    // PMTiles/reader backend — those tiles are already baked.)
    pick_attrs: bool = true,
    // The tile encoding reported for a cell backend (via tileType); fixed at MVT.
    // A PMTiles/reader backend ignores it — stored tiles serve verbatim in their
    // baked encoding (see tileType).
    tile_format: scene.TileFormat = .mvt,
    // The per-cell coverage decoded from the opened archive's metadata (name, date,
    // cscl, bbox, M_COVR rings) — read back by coverage()/nativeScale(), and what a
    // compositor borrows to place this chart in the ownership partition. Storage
    // lives in coverage_arena (freed in deinit).
    cell_cov: ?cell_coverage.ChartCoverage = null,
    coverage_arena: ?*std.heap.ArenaAllocator = null,
    // A path-opened archive is mmap'd rather than copied (never fully resident);
    // released in deinit. Bytes-opened archives use `data` instead.
    data_map: ?[]align(std.heap.page_size_min) const u8 = null,

    // ---- view-render caches (reader backend) --------------------------------
    // A view re-render replays mostly the SAME tiles (a pan reveals one strip, a
    // zoom settle swaps one band), and profiling put ~35% of every re-render in
    // gzip+MLT decode and another ~3% in re-building the palette and re-parsing
    // the SVG symbol catalogue. All of it is immutable for an open handle, so it
    // caches here: decoded tiles in a generation-evicted map (each entry owns its
    // arena, so eviction frees exactly one tile), colors + per-palette symbol
    // stores in one handle-lifetime arena. Same threading rule as the handle:
    // NOT synchronized.
    view_tiles: std.AutoHashMapUnmanaged(u64, *DecodedTile) = .empty,
    view_gen: u64 = 0,
    view_tiles_max: usize = 192, // > the ~96 tiles of one 2560px view: never evicts mid-render
    view_arena: ?*std.heap.ArenaAllocator = null,
    /// The areas with a sign, for a view of a part of one, in `view_arena`.
    sign_areas: ?[]const compose_mod.viewsigns.Area = null,
    /// The places of the signs in the last view that a host drew.
    last_signs: ?compose_mod.viewsigns.Last = null,
    view_stores: [3]?*sprite.CatalogStore = .{ null, null, null },
    // The view label pass's per-tile candidate memo (render/labelcache.zig): what
    // lets renderSurfaceLabels run on every view-settle instead of re-portraying
    // the covering tiles each time. Bounded and released with the handle.
    label_cache: render.labelcache.Cache = .{},

    /// Open a source from in-memory bytes. `fmt` selects the backend (`.auto`
    /// takes a PMTiles archive, or a source chart in either format); `rules_dir`
    /// is the S-101 rules dir for cells (null = TILE57_S101_RULES env, else the
    /// vendored default). Bytes are copied.
    ///
    /// Bytes have no folder, so a source chart is the base alone, and its
    /// `report` has `looked` false. Use `openFile` for a chart with its updates,
    /// or `openFiles` with the updates in memory.
    pub fn openBytes(bytes: []const u8, fmt: Format, rules_dir: ?[]const u8) !*Chart {
        if (fmt == .pmtiles or (fmt == .auto and std.mem.startsWith(u8, bytes, "PMTiles"))) {
            const copy = try gpa.dupe(u8, bytes);
            return try openPmtiles(copy) orelse notArchive(bytes); // it freed `copy`
        }
        return openFiles(.{ .base = bytes }, rules_dir);
    }

    /// Open one source chart and its updates, with no intermediate archive.
    /// The first view runs the rules for its own settings. A cancelled chart
    /// or an incomplete update chain cannot supply a current display.
    pub fn openSource(io: std.Io, path: []const u8) !*Chart {
        var files = try source.read(io, gpa, std.Io.Dir.cwd(), path, null);
        defer files.deinit(gpa);
        return openSourceFiles(files);
    }

    /// Open a chart from its files as a member of a library. It answers as its archive
    /// does, with the same tiles. The open reads its outline only. The rules run when
    /// the first tile is asked for, and again after the chart was let go for its memory
    /// (live_tiles.setLimit).
    pub fn openTiles(io: std.Io, path: []const u8) !*Chart {
        const own = try gpa.dupe(u8, path);
        errdefer gpa.free(own);
        var files = try source.read(io, gpa, std.Io.Dir.cwd(), path, null);
        defer files.deinit(gpa);
        const src = try openOutline(&files, .{ .file = .{ .io = io, .path = own } });
        src.source_path = gpa.dupe(u8, path) catch null;
        return src;
    }

    /// `openTiles` for the base file `entry` of a ZIP that stays open. Threads can open
    /// charts of one ZIP at the same time. Nothing goes to the disk.
    pub fn openTilesZip(set: *ZipSet, entry: []const u8) !*Chart {
        if ((source.fileNumber(entry) orelse 0) != 0) return error.UpdateAsBase;
        const own = try gpa.dupe(u8, entry);
        errdefer gpa.free(own);
        var files = try set.files(entry);
        defer files.deinit(gpa);
        set.retain();
        errdefer set.release();
        const src = try openOutline(&files, .{ .archive = .{ .ctx = set, .name = own, .read = ZipSet.read, .release = ZipSet.drop } });
        src.source_path = gpa.dupe(u8, entry) catch null;
        return src;
    }

    /// `name` is the name of the chart, or its path. The files are copied.
    pub fn openTilesFiles(files: source.Files, name: []const u8) !*Chart {
        const own = try gpa.dupe(u8, name);
        errdefer gpa.free(own);
        var copy = try live_tiles.copyOf(gpa, files);
        errdefer copy.deinit(gpa);
        return openOutline(&files, .{ .memory = .{ .files = copy, .name = own } });
    }

    fn openOutline(files: *const source.Files, from: live_tiles.From) !*Chart {
        const memory = heap.Watch.start();
        warmup();
        const outline = (try wholeBake(memory, bakeFilesNow(files, from.name(), null, .{}, null, .outline))) orelse return error.InvalidCell;
        const src = (try openPmtiles(outline)) orelse return error.InvalidArchive;
        errdefer src.deinit();
        // The withdrawal of a chart that is not here has no data, and no tile.
        if (src.bounds() == null) {
            var unused = from;
            unused.deinit(gpa);
            return src;
        }
        src.tiles = try live_tiles.Tiles.create(gpa, from, live_tiles.revisionOf(files.*), src.nativeScale(), prepareTiles);
        src.tiles.?.attach(&src.backend.reader);
        return src;
    }

    fn prepareTiles(files: *const source.Files, name: []const u8) error{ OutOfMemory, PortrayalFailed }!live_tiles.Ready {
        const memory = heap.Watch.start();
        var ready: ?live_tiles.Ready = null;
        errdefer if (ready) |*r| r.deinit(gpa);
        const rest = (wholeBake(memory, bakeFilesNow(files, name, null, .{}, null, .{ .ready = &ready })) catch |e|
            return if (e == error.OutOfMemory) error.OutOfMemory else error.PortrayalFailed) orelse return error.PortrayalFailed;
        gpa.free(rest);
        // A reference bake can continue without the rules. A live view cannot.
        if (ready == null or ready.?.chart.portrayal == null) return error.PortrayalFailed;
        return ready.?;
    }

    /// Why the last tile of a chart from openTiles could not be made. Null: it could, or
    /// there was none yet.
    pub fn tilesError(self: *const Chart) ?pmtiles.Reader.Maker.Error {
        return if (self.tiles) |t| t.failure() else null;
    }

    pub fn openSourceFiles(files: source.Files) !*Chart {
        return sourceBackend(try source.open(gpa, files), .disabled, null, null);
    }

    /// Reuse bytes previously returned by sourceCacheBytes. An empty slice
    /// enables a first fill. A miss, stale revision or damaged entry opens
    /// the source normally. An invalid source still fails the open.
    pub fn openCachedSource(io: std.Io, path: []const u8, cache: []const u8) !*Chart {
        var files = try source.read(io, gpa, std.Io.Dir.cwd(), path, null);
        defer files.deinit(gpa);
        return openCachedSourceFiles(files, cache);
    }

    pub fn openCachedSourceFiles(files: source.Files, bytes: []const u8) !*Chart {
        // Native S-101 datasets retain their own adapted records. Version
        // one of this cache represents only the S-57 exchange format.
        if (s101.dataset.detect(files.base)) return openSourceFiles(files);
        const revision = try SourceCache.revision(files);
        var status: SourceCache.Status = .miss;
        if (bytes.len != 0) {
            const decoded: ?SourceCache.Decoded = SourceCache.decode(gpa, revision, bytes) catch |err| switch (err) {
                error.StaleCache => blk: {
                    status = .stale;
                    break :blk null;
                },
                error.InvalidCache => blk: {
                    status = .invalid;
                    break :blk null;
                },
                else => return err,
            };
            if (decoded) |d| return sourceBackend(d.loaded, .hit, revision, d.ranks);
        }
        return sourceBackend(try source.open(gpa, files), status, revision, null);
    }

    pub fn sourceCacheStatus(self: *const Chart) SourceCache.Status {
        if (!self.isSourceView()) return .disabled;
        return self.backend.cell.live.?.status;
    }

    /// Export the checked source data and its precomputed zoom detail.
    /// No portrayal, current safety choices or display filters are stored.
    /// The caller frees the result with the allocator it supplied.
    pub fn sourceCacheBytes(self: *const Chart, a: std.mem.Allocator) ![]u8 {
        if (!self.isSourceView()) return error.Unsupported;
        const cb = &self.backend.cell;
        const state = cb.live.?;
        return SourceCache.encode(a, state.revision orelse return error.Unsupported, &cb.cell, cb.report, &state.ranks);
    }

    fn sourceBackend(loaded: source.Opened, status: SourceCache.Status, id: ?SourceCache.Revision, saved: ?scene.PointRanks) !*Chart {
        var cb = CellBackend{ .cell = loaded.cell, .report = loaded.report, .cscl = loaded.cell.params.cscl };
        errdefer {
            if (cb.live == null) if (saved) |ranked| {
                var r = ranked;
                r.deinit(gpa);
            };
            freeCellBackend(&cb);
        }
        const pa = try gpa.create(std.heap.ArenaAllocator);
        pa.* = .init(gpa);
        cb.portray_arena = pa;
        try live_view.load(&cb, pa.allocator(), gpa, loaded, status, id, saved);
        const self = try gpa.create(Chart);
        self.* = .{ .backend = .{ .cell = cb }, .data = null, .cache = std.AutoHashMap(u64, []u8).init(gpa) };
        return self;
    }

    pub fn isSourceView(self: *const Chart) bool {
        return switch (self.backend) {
            .cell => |*cb| cb.live != null,
            else => false,
        };
    }

    /// View, pick and the GPU cache take their instructions from the same
    /// frame. A failed refresh propagates to the caller before any drawing.
    pub fn prepareView(self: *Chart, settings: *const render.resolve.Settings) !void {
        const cb = switch (self.backend) {
            .cell => |*cb| cb,
            else => return,
        };
        const state = cb.live orelse return;
        var tmp = std.heap.ArenaAllocator.init(gpa);
        defer tmp.deinit();
        const ctx = try state.inputs(tmp.allocator(), settings);
        if (state.frames.matches(ctx)) return;
        geomDropHandle(@intFromPtr(self));
        self.label_cache.deinit(gpa);
        self.label_cache = .{};
        try state.prepare(gpa, &cb.cell, cb.geo.?, ctx);
        cb.portrayal = state.current().streams;
    }

    /// Inspect the instructions a source chart gives the renderer and the
    /// picker. The chart owns the result until the next change of rule
    /// inputs or until it closes. A baked archive has no source records.
    pub fn sourceView(self: *Chart, settings: *const render.resolve.Settings) !View {
        if (!self.isSourceView()) return error.Unsupported;
        try self.prepareView(settings);
        const pass = self.backend.cell.live.?.current();
        return .{
            .streams = pass.streams,
            .line_cuts = &pass.cuts,
            .safety_contour = settings.safety_contour,
        };
    }

    /// Open one chart file for pictures and queries: a baked archive, or a source
    /// chart in either format with the updates beside it. `report` says what is
    /// not in it. A chart with no features is `error.NoFeatures`.
    pub fn openFile(io: std.Io, path: []const u8, rules_dir: ?[]const u8) !*Chart {
        var magic: [7]u8 = undefined;
        const head = try std.Io.Dir.cwd().readFile(io, path, &magic);
        if (std.mem.eql(u8, head, "PMTiles")) return openPmtilesPath(io, path);
        var files = try source.read(io, gpa, std.Io.Dir.cwd(), path, null);
        defer files.deinit(gpa);
        return openFiles(files, rules_dir);
    }

    /// Open one source chart from its files in memory. The bytes are not kept.
    pub fn openFiles(files: source.Files, rules_dir: ?[]const u8) !*Chart {
        var cb = try buildCellBackend(files, resolveRulesDir(rules_dir));
        noteReport(cb.report, files.name);
        const src = gpa.create(Chart) catch {
            freeCellBackend(&cb);
            return error.OutOfMemory;
        };
        src.* = .{ .backend = .{ .cell = cb }, .data = null, .cache = std.AutoHashMap(u64, []u8).init(gpa) };
        return src;
    }

    /// Open an ENC_ROOT as a multi-cell source for its metadata and features:
    /// cells are indexed cheaply (band + bbox) in parallel and parsed when a call
    /// reads them. All bytes are copied. Errors if no cell's header parses. A set
    /// of one chart parses it here, and gives its error.
    pub fn openCharts(cells_in: []const ChartInput, rules_dir: ?[]const u8, pick_attrs: bool) !*Chart {
        _ = rules_dir; // a set gives no pictures
        if (cells_in.len == 0) return error.NotFound;
        if (cells_in.len == 1) {
            const files = try dupeInput(cells_in[0]);
            const lc = try soloCell(files, cells_in[0].name);
            return newSet(&.{lc}, pick_attrs);
        }

        const tmp = try gpa.alloc(LazyCell, cells_in.len);
        defer gpa.free(tmp);
        const ok = try gpa.alloc(bool, cells_in.len);
        defer gpa.free(ok);
        @memset(ok, false);

        var ow = OpenWork{ .inputs = cells_in, .out = tmp, .ok = ok };
        bake_enc.parallelFor(gpa, cells_in.len, &ow, OpenWork.run);

        var valid: usize = 0;
        for (ok, 0..) |k, i| if (k) {
            tmp[valid] = tmp[i];
            valid += 1;
        };
        if (valid == 0) return error.InvalidCell; // cells provided, but none parsed
        const src = try newSet(tmp[0..valid], pick_attrs);
        errdefer src.deinit();
        for (ok, cells_in) |k, in| if (!k) try src.addLost(in.name, error.InvalidCell);
        return src;
    }

    /// A chart over `cells`, which it owns, and frees when it fails.
    fn newSet(cells: []const LazyCell, pick_attrs: bool) !*Chart {
        const own = gpa.dupe(LazyCell, cells) catch |e| {
            for (cells) |lc| {
                var c = lc;
                lazyFreeCell(&c);
            }
            return e;
        };
        errdefer {
            for (own) |*lc| lazyFreeCell(lc);
            gpa.free(own);
        }
        const src = try gpa.create(Chart);
        src.* = .{
            .backend = .{ .cells = .{ .cells = own } },
            .cache = std.AutoHashMap(u64, []u8).init(gpa),
            .pick_attrs = pick_attrs,
        };
        return src;
    }

    /// The one chart of a set of one, parsed. It takes `files`.
    fn soloCell(files: source.Files, name: []const u8) !LazyCell {
        var f = files;
        defer f.deinit(gpa);
        var o = try source.open(gpa, f);
        errdefer o.cell.deinit();
        noteReport(o.report, name);
        const cscl = o.cell.params.cscl;
        // A cancelled base has no extent, and `bounds` reads this box as none.
        const bb = o.cell.bounds() orelse [4]f64{ 0, 0, 0, 0 };
        return .{ .name = if (name.len > 0) try gpa.dupe(u8, name) else "", .bbox = bb, .band = bake_enc.bandOf(cscl), .cscl = cscl, .opened = o };
    }

    /// Puts a chart in `lost`, and says so on stderr.
    fn addLost(self: *Chart, file: []const u8, e: LostError) !void {
        noteLost(file, e);
        try self.lost.ensureUnusedCapacity(gpa, 1);
        self.lost.appendAssumeCapacity(.{ .file = try gpa.dupe(u8, file), .err = e });
        self.skipped_cells += 1;
    }

    /// Open an ENC_ROOT as a streaming multi-cell source: the host supplies cheap
    /// per-cell metadata (bbox + scale) up front and a `reader` callback that
    /// returns a cell's bytes on demand. Cell bytes are read when a call
    /// needs them and freed after it, so the host holds the bytes of one cell — not
    /// the whole ENC_ROOT. No bytes are read at open. Errors if empty.
    pub fn openChartsStreaming(metas: []const ChartMeta, reader: ChartReadFn, user: ?*anyopaque, rules_dir: ?[]const u8, pick_attrs: bool) !*Chart {
        _ = rules_dir; // a set gives no pictures
        if (metas.len == 0) return error.NotFound;
        const cells = try gpa.alloc(LazyCell, metas.len);
        defer gpa.free(cells);
        for (cells, metas, 0..) |*lc, m, i| {
            lc.* = .{
                .bbox = .{ m.west, m.south, m.east, m.north },
                .band = bake_enc.bandOf(m.cscl),
                .cscl = m.cscl,
                .index = i,
            };
        }
        const src = try newSet(cells, pick_attrs);
        src.backend.cells.reader = reader;
        src.backend.cells.reader_user = user;
        return src;
    }

    /// Open an on-disk ENC_ROOT directory (or a single `.000` file) for its
    /// metadata and features: enumerate the cells (those of CATALOG.031, else each
    /// `*.000`), peek each one's bbox + compilation scale at open, then read the
    /// files of a chart when a call needs them — the caller hands over only a path.
    /// The chart owns the retained Io + Dir for its lifetime (freed in deinit).
    /// Errors if no cell parses. A single file is parsed here, with its updates,
    /// and gives its own error.
    pub fn openPath(path: []const u8, rules_dir: ?[]const u8, pick_attrs: bool) !*Chart {
        const threaded = try gpa.create(std.Io.Threaded);
        errdefer gpa.destroy(threaded);
        threaded.* = .init(gpa, .{});
        errdefer threaded.deinit();
        const io = threaded.io();

        if (!isDirIo(io, path)) {
            const files = try source.read(io, gpa, std.Io.Dir.cwd(), path, null);
            const lc = try soloCell(files, std.fs.path.basename(path));
            const src = try newSet(&.{lc}, pick_attrs);
            threaded.deinit();
            gpa.destroy(threaded);
            return src;
        }
        var dir = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
        errdefer dir.close(io);

        var metas = std.ArrayList(ChartMeta).empty;
        defer metas.deinit(gpa);
        var paths = std.ArrayList([]u8).empty;
        errdefer {
            for (paths.items) |p| gpa.free(p);
            paths.deinit(gpa);
        }
        // Cells the walk found and could not use. The open succeeds on the
        // rest, so this is what tells a host the set has a gap.
        var lost = std.ArrayList(Lost).empty;
        errdefer freeLost(&lost);
        const add = struct {
            fn f(l: *std.ArrayList(Lost), io_: std.Io, d: std.Io.Dir, rel: []const u8, ms: *std.ArrayList(ChartMeta), ps: *std.ArrayList([]u8), crc: ?u32) !void {
                addPathCell(io_, d, rel, ms, ps, crc) catch |e| {
                    if (e == error.OutOfMemory) return e;
                    noteLost(rel, e);
                    try l.ensureUnusedCapacity(gpa, 1);
                    l.appendAssumeCapacity(.{ .file = try gpa.dupe(u8, rel), .err = e });
                };
            }
        }.f;
        var crcs: source.Crcs = .empty;
        errdefer freeCrcMap(&crcs);

        // The charts that the catalogue lists, in lower case: a file system can
        // give a name in the other case.
        var listed: std.StringHashMapUnmanaged(void) = .empty;
        var larena = std.heap.ArenaAllocator.init(gpa);
        defer larena.deinit();
        const la = larena.allocator();
        if (dir.readFileAlloc(io, "CATALOG.031", gpa, .limited(MAX_CELL_BYTES))) |cbytes| {
            defer gpa.free(cbytes);
            var carena = std.heap.ArenaAllocator.init(gpa);
            defer carena.deinit();
            if (s57.parseCatalog(carena.allocator(), cbytes)) |entries| {
                // Keep every CRC the catalogue gives, cells and updates alike.
                // A cell is verified below, as its bytes are already read; an
                // update is verified when the chain reaches it.
                for (entries) |e| {
                    const want = s57.catalogCrc(e.crcs) orelse continue;
                    const key = gpa.dupe(u8, e.path) catch continue;
                    crcs.put(gpa, key, want) catch gpa.free(key);
                }
                for (entries) |e| {
                    if (!e.is_cell) continue;
                    try listed.put(la, try std.ascii.allocLowerString(la, e.path), {});
                    try add(&lost, io, dir, e.path, &metas, &paths, s57.catalogCrc(e.crcs));
                }
            }
        } else |_| {}
        var walker = try dir.walk(gpa);
        defer walker.deinit();
        while (try walker.next(io)) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.path, ".000")) continue;
            if (listed.count() > 0) {
                // The catalogue gives the charts of the set. A chart beside them
                // is not one, and the report says so.
                const key = try std.ascii.allocLowerString(la, entry.path);
                std.mem.replaceScalar(u8, key, '\\', '/');
                if (listed.contains(key)) continue;
                noteLost(entry.path, error.NotInCatalogue);
                try lost.ensureUnusedCapacity(gpa, 1);
                lost.appendAssumeCapacity(.{ .file = try gpa.dupe(u8, entry.path), .err = error.NotInCatalogue });
                continue;
            }
            try add(&lost, io, dir, entry.path, &metas, &paths, null);
        }
        // One reason for one file, and the general one for more.
        if (metas.items.len == 0) return if (lost.items.len == 1) lost.items[0].err else error.OpenFailed;

        const src = try openChartsStreaming(metas.items, noReader, null, rules_dir, pick_attrs);
        errdefer src.deinit();
        const ctx = try gpa.create(PathCtx);
        errdefer gpa.destroy(ctx);
        ctx.* = .{ .threaded = threaded, .io = io, .dir = dir, .paths = try paths.toOwnedSlice(gpa), .crcs = crcs };
        src.lost = lost;
        src.skipped_cells = @intCast(lost.items.len);
        src.backend.cells.reader = null;
        src.backend.cells.path_ctx = ctx;
        return src;
    }

    /// Release the source and all cached tiles.
    const DecodedTile = struct {
        arena: std.heap.ArenaAllocator,
        layers: []tiles_mvt.DecodedLayer,
        gen: u64,
    };

    /// With `far` the tile has the layers of mvt.FAR too. The highest bit is free: no
    /// archive has a zoom of 32.
    fn viewTileKey(z: u8, x: u32, y: u32, far: bool) u64 {
        return (@as(u64, @intFromBool(far)) << 63) | (@as(u64, z) << 58) | (@as(u64, x) << 29) | @as(u64, y);
    }

    /// The signs for the areas of which the view shows only a part, and not their sign.
    fn viewSigns(self: *Chart, a: std.mem.Allocator, rd: *pmtiles.Reader, view: compose_mod.viewsigns.View, z: u8, far: bool, live: bool) ![]const compose_mod.TileSigns {
        const viewsigns = compose_mod.viewsigns;
        const areas = self.sign_areas orelse blk: {
            self.sign_areas = try signAreas(try self.viewArena(), a, rd);
            break :blk self.sign_areas.?;
        };
        if (live and self.last_signs == null) self.last_signs = .{ .gpa = gpa };
        const last: ?*viewsigns.Last = if (live) &self.last_signs.? else null;
        defer if (last) |l| l.end();
        var taken = viewsigns.Taken.empty;
        var signs = compose_mod.SignSource{ .a = a, .from = .{ .reader = rd }, .cscl = self.nativeScale(), .z = z, .far = far };
        return signs.tiles(a, try viewsigns.find(a, view, areas, &.{}, Covered{ .rings = if (self.cell_cov) |c| c.cov1 else &.{} }, &signs, last, 0, &taken));
    }

    /// `viewSigns` for a chart that is drawn from its source.
    fn liveSigns(self: *const Chart, a: std.mem.Allocator, ref: scene.CellRef, view: compose_mod.viewsigns.View, z: u8, far: bool, last: ?*compose_mod.viewsigns.Last) ![]const compose_mod.TileSigns {
        const cb = &self.backend.cell;
        return live_signs.find(a, &.{.{ .ref = ref, .name = cb.cell.name, .date = cb.cell.dsid.isdt, .covered = cb.coverage }}, view, z, far, last);
    }

    /// One picture of a chart from its source, with the signs of the areas that it cuts.
    fn liveView(self: *const Chart, a: std.mem.Allocator, ps: *render.pixel.PixelSurface, ref: scene.CellRef, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, settings: *const render.resolve.Settings) ![]u8 {
        const all = viewTiles(lon, lat, zoom, w, h);
        var vt = all;
        ps.world_origin = vt.worldOrigin();
        const surf = ps.asSurface();
        try surf.beginScene(vt.z);
        while (vt.next()) |t| {
            ps.setOrigin(t.origin_x, t.origin_y);
            try scene.appendTile(surf, a, &.{ref}, t.z, t.x, t.y, self.pick_attrs);
        }
        try drawSigns(a, ps, all, try self.liveSigns(a, ref, groundOf(all, lon, lat, w, h, 0, settings), all.z, surf.wantsFar(), null));
        return surf.endScene(gpa);
    }

    /// The decoded layers of stored tile (z,x,y) through the handle's decoded-tile
    /// cache. Null when the archive has no tile there (not cached — the miss is a
    /// directory binary-search, no decompression). Entries stay valid until this
    /// handle either evicts them (never within one render; see view_tiles_max) or
    /// closes.
    /// A tile that does not read is an error: with "no tile" it would look like open water.
    /// A level past the deepest one of the archive gives a part of the deepest tile.
    fn viewTileLayers(self: *Chart, rd: *pmtiles.Reader, z: u8, x: u32, y: u32, far: bool) !?[]tiles_mvt.DecodedLayer {
        const memory = heap.Watch.start();
        const key = viewTileKey(z, x, y, far);
        self.view_gen += 1;
        if (self.view_tiles.getPtr(key)) |ep| {
            ep.*.gen = self.view_gen;
            return ep.*.layers;
        }
        const last = rd.header.max_zoom;
        const shift: u5 = @intCast(@min(z -| last, 31));
        const deepest = if (shift == 0) null else try self.viewTileLayers(rd, last, x >> shift, y >> shift, far) orelse return null;
        const e = try gpa.create(DecodedTile);
        errdefer gpa.destroy(e);
        e.* = .{ .arena = std.heap.ArenaAllocator.init(gpa), .layers = &.{}, .gen = self.view_gen };
        errdefer e.arena.deinit();
        const ea = e.arena.allocator();
        if (deepest) |layers| {
            e.layers = try compose_mod.descendantTile(ea, layers, shift, x, y);
        } else {
            const is_mlt = rd.header.tile_type == .mlt;
            const bytes = try rd.getTile(ea, z, x, y) orelse {
                e.arena.deinit();
                gpa.destroy(e);
                return null;
            };
            e.layers = if (is_mlt) try mlt.decodeFor(ea, bytes, far) else try tiles_mvt.decode(ea, bytes);
        }
        try memory.check(); // the next view reads the tile again
        if (self.view_tiles.count() >= self.view_tiles_max) {
            // Evict the least-recently-touched entry (linear scan; the map is small).
            var oldest_key: u64 = 0;
            var oldest_gen: u64 = std.math.maxInt(u64);
            var it = self.view_tiles.iterator();
            while (it.next()) |kv| {
                if (kv.value_ptr.*.gen < oldest_gen) {
                    oldest_gen = kv.value_ptr.*.gen;
                    oldest_key = kv.key_ptr.*;
                }
            }
            if (self.view_tiles.fetchRemove(oldest_key)) |kv| {
                kv.value.arena.deinit();
                gpa.destroy(kv.value);
            }
        }
        try self.view_tiles.put(gpa, key, e);
        return e.layers;
    }

    /// The handle-lifetime arena backing the cached palette + symbol stores.
    fn viewArena(self: *Chart) !std.mem.Allocator {
        if (self.view_arena == null) {
            const va = try gpa.create(std.heap.ArenaAllocator);
            va.* = std.heap.ArenaAllocator.init(gpa);
            self.view_arena = va;
        }
        return self.view_arena.?.allocator();
    }

    /// The palette colour tables (all three palettes). Parsed once per PROCESS, not
    /// once per handle: they are a pure function of the embedded colour profile — the
    /// same bytes for every chart — and read-only once parsed. A host that opens and
    /// purges chart handles as it walks a quilt (a large chart set makes that constant)
    /// was re-parsing the whole profile on every open, which showed up as a visible
    /// slice of frame time under the tile path.
    fn viewColorsRef(_: *Chart) !*render.resolve.Colors {
        return sharedColors();
    }

    /// The palette's symbol store, built once per handle per palette (the SVG
    /// catalogue parse is too slow to repeat for each render).
    fn viewStoreFor(self: *Chart, palette: render.resolve.PaletteId) !*sprite.CatalogStore {
        const idx: usize = @backingInt(palette);
        if (self.view_stores[idx]) |st| return st;
        const va = try self.viewArena();
        const st = try viewSymbolStore(va, palette);
        self.view_stores[idx] = st;
        return st;
    }

    pub fn deinit(self: *Chart) void {
        geomDropHandle(@intFromPtr(self));
        switch (self.backend) {
            .reader => |*r| {
                r.deinit();
                if (self.tiles) |t| t.destroy();
            },
            .cell => |*cb| freeCellBackend(cb),
            .cells => |*ls| {
                for (ls.cells) |*lc| lazyFreeCell(lc);
                gpa.free(ls.cells);
                if (ls.path_ctx) |c| c.deinit();
            },
        }
        var it = self.cache.valueIterator();
        while (it.next()) |v| gpa.free(v.*);
        self.cache.deinit();
        freeLost(&self.lost);
        if (self.data) |d| gpa.free(d);
        if (self.source_path) |sp| gpa.free(sp);
        if (self.data_map) |m| filemap.unmap(m);
        if (self.coverage_arena) |ca| {
            ca.deinit();
            gpa.destroy(ca);
        }
        {
            var vit = self.view_tiles.valueIterator();
            while (vit.next()) |v| {
                v.*.arena.deinit();
                gpa.destroy(v.*);
            }
            self.view_tiles.deinit(gpa);
        }
        self.label_cache.deinit(gpa);
        if (self.last_signs) |*l| l.deinit();
        if (self.view_arena) |va| {
            va.deinit();
            gpa.destroy(va);
        }
        gpa.destroy(self);
    }

    /// The resolved backend format (after an `.auto` sniff).
    pub fn format(self: *Chart) Format {
        return switch (self.backend) {
            .reader => .pmtiles,
            .cell, .cells => .s57,
        };
    }

    /// The cell's M_COVR(CATCOV=1) data-coverage polygons (polygon -> rings ->
    /// lon/lat points), for the host to report as chart coverage so OpenCPN quilts
    /// gaps to coarser cells. A live cell parses it; a per-cell baked PMTiles
    /// surfaces the copy embedded in its archive metadata. Null when absent.
    pub fn coverage(self: *const Chart) ?[]const []const []const s57.LonLat {
        if (self.cell_cov) |cc| {
            if (cc.cov1.len > 0) return cc.cov1;
        }
        return switch (self.backend) {
            .cell => |*c| if (c.coverage.len > 0) c.coverage else null,
            else => null,
        };
    }

    /// The name of the chart when its producer withdrew it, else null. The name can
    /// be empty.
    fn cancelledName(self: *const Chart) ?[]const u8 {
        if (self.cell_cov) |cc| if (cc.cancelled) return cc.name;
        return switch (self.backend) {
            .cell => |*c| if (c.cell.cancelled) std.fs.path.stem(c.cell.dsid.dsnm) else null,
            else => null,
        };
    }

    /// The cell's compilation scale (DSPM CSCL, 1:N), so the host doesn't derive an
    /// over-detailed one from the 0..18 zoom range. A live cell parses it; a per-cell
    /// baked PMTiles reads the copy in its archive metadata. 0 = unknown (derive from
    /// the zoom band instead).
    pub fn nativeScale(self: *const Chart) i32 {
        if (self.cell_cov) |cc| {
            if (cc.cscl != 0) return cc.cscl;
        }
        return switch (self.backend) {
            .cell => |*c| c.cscl,
            else => 0,
        };
    }

    /// True for a baked archive of an older engine that can miss a danger, or
    /// have another depth than a bake of today. Bake its source again. False for
    /// a source chart, a picture, and an archive of another program.
    pub fn isOutdated(self: *const Chart) bool {
        return self.outdated;
    }

    /// True for a baked archive of a chart whose update is missing or did not
    /// apply, or whose file lacks records. `report` names them.
    pub fn isIncomplete(self: *const Chart) bool {
        return self.incomplete;
    }

    /// The chart's PMTiles reader, for a compositor to borrow (null unless this is an
    /// archive-backed chart). The reader lives inside the chart: the chart must outlive
    /// every borrower, and a borrower's reads must not run concurrently with this
    /// chart's own render/query calls (no internal lock).
    pub fn pmtilesReader(self: *Chart) ?*pmtiles.Reader {
        return switch (self.backend) {
            .reader => |*r| r,
            else => null,
        };
    }

    /// The per-cell coverage embedded in the opened archive's metadata (name, date,
    /// cscl, bbox, M_COVR rings), or null if the archive carries none. Borrows the
    /// chart's storage.
    pub fn decodedCoverage(self: *const Chart) ?cell_coverage.ChartCoverage {
        return self.cell_cov;
    }

    /// The tile encoding this chart's tiles carry: a PMTiles backend reports its
    /// archive's stored tile type (tiles serve verbatim); a cell backend reports its
    /// live generation format (`tile_format`). Non-vector archive types (png/…) are
    /// reported as-is.
    pub fn tileType(self: *Chart) pmtiles.TileType {
        return switch (self.backend) {
            .reader => |r| r.header.tile_type,
            .cell, .cells => switch (self.tile_format) {
                .mvt => .mvt,
                .mlt => .mlt,
            },
        };
    }

    /// Min/max zoom served (PMTiles: archive range; cell: 0..18).
    pub fn zoomRange(self: *Chart) struct { min: u8, max: u8 } {
        return switch (self.backend) {
            .reader => |r| .{ .min = r.header.min_zoom, .max = r.header.max_zoom },
            .cell, .cells => .{ .min = 0, .max = 18 },
        };
    }

    /// Bitmask of navigational bands present (bit r = band rank r has a cell;
    /// 0=berthing/finest … 5=overview/coarsest). 0 for a single cell / PMTiles.
    pub fn bands(self: *Chart) u32 {
        return switch (self.backend) {
            .cells => |ls| blk: {
                var mask: u32 = 0;
                for (ls.cells) |lc| mask |= @as(u32, 1) << @as(u5, @intCast(@backingInt(lc.band)));
                break :blk mask;
            },
            else => 0,
        };
    }

    /// Geographic bounds [west, south, east, north] degrees, or null if unknown /
    /// degenerate / near-global. PMTiles -> archive bounds; cell -> data extent.
    /// West is less than east, and in -180 to 180. A chart over the 180th meridian has
    /// an east above 180, such as 179.95 to 180.05.
    pub fn bounds(self: *Chart) ?[4]f64 {
        var b: [4]f64 = undefined;
        switch (self.backend) {
            .reader => |r| {
                const h = r.header;
                if (h.min_lon_e7 == 0 and h.max_lon_e7 == 0 and h.min_lat_e7 == 0 and h.max_lat_e7 == 0) return null;
                b = .{
                    @as(f64, @floatFromInt(h.min_lon_e7)) / 1e7,
                    @as(f64, @floatFromInt(h.min_lat_e7)) / 1e7,
                    @as(f64, @floatFromInt(h.max_lon_e7)) / 1e7,
                    @as(f64, @floatFromInt(h.max_lat_e7)) / 1e7,
                };
            },
            .cell => |*cb| b = cb.cell.bounds() orelse return null,
            .cells => |ls| {
                if (ls.cells.len == 0) return null;
                var u: [4]f64 = .{ 1e9, 1e9, -1e9, -1e9 };
                for (ls.cells) |lc| {
                    u[0] = @min(u[0], lc.bbox[0]);
                    u[1] = @min(u[1], lc.bbox[1]);
                    u[2] = @max(u[2], lc.bbox[2]);
                    u[3] = @max(u[3], lc.bbox[3]);
                }
                b = u;
            },
        }
        if (b[0] >= 180) for ([_]usize{ 0, 2 }) |i| {
            b[i] -= 360;
        };
        if (b[2] - b[0] <= 1e-9 or b[3] - b[1] <= 1e-9) return null;
        if (b[2] - b[0] >= 359.0 or b[3] - b[1] >= 179.0) return null;
        return b;
    }

    /// A good initial camera on real data (the smallest chart cell near the data
    /// median, at a navigable zoom), for when fitting the whole source would zoom
    /// out uselessly. null for PMTiles / single cell (use fit-to-bounds).
    pub fn anchor(self: *Chart) ?struct { lat: f64, lon: f64, zoom: f64 } {
        switch (self.backend) {
            .cells => |ls| {
                var cnt: usize = 0;
                for (ls.cells) |lc| {
                    if (lc.bbox[2] - lc.bbox[0] < 10.0 and lc.bbox[3] - lc.bbox[1] < 10.0) cnt += 1;
                }
                if (cnt == 0) return null;
                const lons = gpa.alloc(f64, cnt) catch return null;
                defer gpa.free(lons);
                const lats = gpa.alloc(f64, cnt) catch return null;
                defer gpa.free(lats);
                var i: usize = 0;
                for (ls.cells) |lc| {
                    if (lc.bbox[2] - lc.bbox[0] >= 10.0 or lc.bbox[3] - lc.bbox[1] >= 10.0) continue;
                    lons[i] = (lc.bbox[0] + lc.bbox[2]) / 2;
                    lats[i] = (lc.bbox[1] + lc.bbox[3]) / 2;
                    i += 1;
                }
                std.mem.sort(f64, lons, {}, std.sort.asc(f64));
                std.mem.sort(f64, lats, {}, std.sort.asc(f64));
                const mlon = lons[cnt / 2];
                const mlat = lats[cnt / 2];
                var bestArea: f64 = 1e30;
                var best: ?[4]f64 = null;
                var nbd: f64 = 1e30;
                var nearest: ?[4]f64 = null;
                for (ls.cells) |lc| {
                    if (lc.bbox[2] - lc.bbox[0] >= 10.0 or lc.bbox[3] - lc.bbox[1] >= 10.0) continue;
                    const cx = (lc.bbox[0] + lc.bbox[2]) / 2;
                    const cy = (lc.bbox[1] + lc.bbox[3]) / 2;
                    const d = (cx - mlon) * (cx - mlon) + (cy - mlat) * (cy - mlat);
                    if (d < nbd) {
                        nbd = d;
                        nearest = lc.bbox;
                    }
                    if (@abs(cx - mlon) > 3.0 or @abs(cy - mlat) > 3.0) continue;
                    const area = (lc.bbox[2] - lc.bbox[0]) * (lc.bbox[3] - lc.bbox[1]);
                    if (area < bestArea) {
                        bestArea = area;
                        best = lc.bbox;
                    }
                }
                const b = best orelse nearest orelse return null;
                return .{ .lon = (b[0] + b[2]) / 2, .lat = (b[1] + b[3]) / 2, .zoom = 12 };
            },
            else => return null,
        }
    }

    /// The tile level that a view of an archive reads, and how many times wider
    /// than usual it draws the tiles.
    pub const ViewLevel = struct {
        z: u8,
        stretch: f32,

        /// The most levels between the view and its tiles: a tile of the
        /// widest view stays below the limit of scene.ViewTiles. A view further past
        /// the deepest level takes parts of the deepest tiles (viewTileLayers).
        const max_levels = 6;

        pub fn of(zoom: f64, max_zoom: u8) ViewLevel {
            const want = tile.viewLevel(zoom);
            const over = @min(want -| max_zoom, max_levels);
            return .{ .z = want - over, .stretch = @floatFromInt(@as(u32, 1) << @intCast(over)) };
        }
    };

    /// The level that a view of this chart reads. A cell draws each level, and an archive
    /// has a deepest one.
    fn viewLevel(self: *const Chart, zoom: f64) ViewLevel {
        return switch (self.backend) {
            .reader => |*rd| .of(zoom, rd.header.max_zoom),
            else => .{ .z = tile.viewLevel(zoom), .stretch = 1 },
        };
    }

    fn levelTiles(level: ViewLevel, lon: f64, lat: f64, zoom: f64, w: u32, h: u32) scene.ViewTiles {
        return scene.ViewTiles.initAt(lon, lat, level.z, w, h, @as(f32, @floatCast(tile.viewTilePx(zoom))) * level.stretch);
    }

    /// Render a VIEW of the chart — centre + fractional zoom + pixel size —
    /// through the native S-52 pixel path: real portrayal, vector symbols,
    /// labels + declutter over the whole canvas. Returns PNG bytes (gpa-owned;
    /// free with freeBytes). A cell draws from its portrayal, and an archive
    /// from its baked tiles. A view past the deepest zoom of an archive draws
    /// the deepest tiles larger, up to 7 zoom levels, and the symbols, the
    /// lines, and the text keep their size.
    pub fn renderView(self: *Chart, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, output: render.pixel.Output, cb_table: ?*const render.cb_canvas.CCanvas) ![]u8 {
        return renderViewInto(self, lon, lat, zoom, w, h, palette, settings, output, cb_table, null);
    }

    /// Capture one complete view. A frame owns its edges and patterns and
    /// may outlive the chart. Call deinit when done. Rebuild on a change of
    /// source, camera, settings or palette. paintRect repairs an unchanged
    /// view, for example where an overlay has moved.
    pub fn retainView(self: *Chart, allocator: std.mem.Allocator, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings) !damage.Frame {
        try tile.checkPicture(lon, lat, zoom, w, h);
        var frame = try damage.Frame.init(allocator, w, h, .{ .r = 0, .g = 0, .b = 0 });
        errdefer frame.deinit();
        const empty = try renderViewInto(self, lon, lat, zoom, w, h, palette, settings, .ppm, null, &frame);
        gpa.free(empty);
        try frame.finish();
        return frame;
    }

    fn renderViewInto(self: *Chart, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, output: render.pixel.Output, cb_table: ?*const render.cb_canvas.CCanvas, keep: ?*damage.Frame) ![]u8 {
        try tile.checkPicture(lon, lat, zoom, w, h);
        const memory = heap.Watch.start();
        try self.prepareView(settings);
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();

        const colors = try self.viewColorsRef();
        const store = try self.viewStoreFor(palette);

        // Continuous scaling between integer zooms; the host applies physical
        // calibration / @2x via settings.size_scale.
        const pt: f32 = @floatCast(tile.viewTilePx(zoom));
        var ps = render.pixel.PixelSurface.initView(a, colors, palette, settings, zoom, lat, w, h, pt, @import("tiles").tile.EXTENT);
        ps.store = store.asStore();
        ps.output = output;
        ps.cb = cb_table;
        ps.retain = keep;
        ps.cancelled_chart = self.cancelledName();

        switch (self.backend) {
            .reader => |*rd| {
                // Bundle-sourced replay: decode each covering baked tile and
                // re-emit it as Surface calls. Lossy by design — the bake-time
                // portrayal context is frozen — but the live-swappable props
                // (danger depth, sounding composition/unit) re-evaluate here.
                const level = ViewLevel.of(zoom, rd.header.max_zoom);
                ps.setStretch(level.stretch);
                var vt = scene.ViewTiles.initAt(lon, lat, level.z, w, h, pt * level.stretch);
                ps.world_origin = vt.worldOrigin();
                const all = vt;
                const surf = ps.asSurface();
                try surf.beginScene(vt.z);
                while (vt.next()) |t| {
                    const layers = try self.viewTileLayers(rd, t.z, t.x, t.y, surf.wantsFar()) orelse continue;
                    ps.setOrigin(t.origin_x, t.origin_y);
                    scene.replayTile(a, surf, layers) catch |e| return pictureError(memory, e);
                }
                const signs = self.viewSigns(a, rd, groundOf(all, lon, lat, w, h, 0, settings), all.z, surf.wantsFar(), false) catch |e| return pictureError(memory, e);
                drawSigns(a, &ps, all, signs) catch |e| return pictureError(memory, e);
                return wholePicture(memory, surf.endScene(gpa) catch error.TileGen);
            },
            .cell => |*cb| {
                const one = [_]scene.CellRef{cellRef(cb)};
                const picture = self.liveView(a, &ps, one[0], lon, lat, zoom, w, h, settings);
                memory.check() catch |e| {
                    if (picture) |bytes| gpa.free(bytes) else |_| {}
                    return e;
                };
                return picture;
            },
            // Baked tiles only: a multi-cell live view render would re-implement
            // the baker's composition — bake, then render the archive.
            .cells => return error.TileGen,
        }
    }

    /// renderView's GPU-vector twin: drive a VectorSurface over the same view
    /// tiles, emitting a WORLD-SPACE tagged stream to the C surface callback
    /// (see render/vector.zig). Live for both a baked bundle (.reader tile
    /// replay) and a live cell (.cell portrayal). No bytes are produced.
    pub fn renderSurfaceView(self: *Chart, lon: f64, lat: f64, zoom: f64, rotation_rad: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, cb: *const render.vector.CSurface) !void {
        try tile.checkPicture(lon, lat, zoom, w, h);
        if (!std.math.isFinite(rotation_rad)) return error.InvalidView;
        const memory = heap.Watch.start();
        try self.prepareView(settings);
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();

        const colors = try self.viewColorsRef();
        const store = try self.viewStoreFor(palette);

        var vs = render.vector.VectorSurface.init(a, colors, palette, settings, cb);
        vs.store = store.asStore();
        vs.setView(zoom, lat); // scale at which labels/symbols declutter
        vs.view_x = tile.lonLatToWorld(lon, lat)[0];
        vs.view_rotation = rotation_rad; // contour-label uprightness + screen-frame declutter
        const surf = vs.asSurface();

        var vt = levelTiles(self.viewLevel(zoom), lon, lat, zoom, w, h);
        try surf.beginScene(vt.z);
        vs.tile_px = vt.pt;
        switch (self.backend) {
            .reader => |*rd| {
                while (vt.next()) |t| {
                    const layers = try self.viewTileLayers(rd, t.z, t.x, t.y, surf.wantsFar()) orelse continue;
                    vs.setTile(t.z, t.x, t.y);
                    try scene.replayTile(a, surf, layers);
                }
                for (try self.viewSigns(a, rd, groundOf(vt, lon, lat, w, h, rotation_rad, settings), vt.z, surf.wantsFar(), true)) |s| {
                    vs.setTile(vt.z, s.x, s.y);
                    try scene.replayTile(a, surf, s.layers);
                }
            },
            .cell => |*cb2| {
                const one = [_]scene.CellRef{cellRef(cb2)};
                while (vt.next()) |t| {
                    vs.setTile(t.z, t.x, t.y);
                    scene.appendTile(surf, a, &one, t.z, t.x, t.y, self.pick_attrs) catch |err| {
                        if (cb2.live != null) return err;
                        continue;
                    };
                }
                if (cb2.live != null) {
                    if (self.last_signs == null) self.last_signs = .{ .gpa = gpa };
                    for (try self.liveSigns(a, one[0], groundOf(vt, lon, lat, w, h, rotation_rad, settings), vt.z, surf.wantsFar(), &self.last_signs.?)) |s| {
                        vs.setTile(vt.z, s.x, s.y);
                        try scene.replayTile(a, surf, s.layers);
                    }
                }
            },
            .cells => return error.Unsupported,
        }
        _ = try surf.endScene(a);
        try memory.check();
    }

    /// renderSurfaceView's DRAW-READY twin: instead of calling back per draw, it
    /// returns triangulated geometry already in S-52 paint order, packed into
    /// ranges a host draws one pipeline at a time (render/gpu.zig).
    ///
    /// A GPU host must batch by pipeline, which destroys the order the engine
    /// emitted in — so a callback host has to rebuild paint order, and to do that
    /// it grows a tessellator, a class taxonomy and a copy of the S-52 ordering
    /// rule. That is a second scene, free to drift from this one. This call exists so a
    /// host owns no scene and knows no S-52.
    ///
    /// PORTRAY ONCE, TRANSLATE. Geometry is cached per tile (see the geometry
    /// cache above), so a pan/zoom that re-asks re-tessellates only the newly
    /// exposed tiles and memcpys the rest. LABELS are the exception: they
    /// declutter across the WHOLE view every call — a name must not repeat across
    /// a tile seam — so they are portrayed fresh (cheap: shape + box, no
    /// tessellation) and assembled on top. The result owns its arena; release it
    /// with `GpuScene.deinit`.
    ///
    /// No rotation parameter, deliberately: geometry stays north-up in absolute
    /// world coordinates and the host applies the view rotation, so a course-up
    /// view that turns continuously never rebuilds.
    pub fn renderGpuScene(self: *Chart, lon: f64, lat: f64, zoom: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, pixel_ratio: f64) !*GpuScene {
        try tile.checkPicture(lon, lat, zoom, w, h);
        if (!std.math.isFinite(pixel_ratio) or pixel_ratio <= 0 or pixel_ratio > 16) return error.InvalidView;
        try self.prepareView(settings);
        const hold = GeomHold.take();
        defer hold.release();
        geomInvalidate(settings, pixel_ratio);
        g_geom_floor = g_geom_gen + 1; // as in renderComposeGpuSceneInner
        const memory = heap.Watch.start();
        const out = try gpa.create(GpuScene);
        errdefer gpa.destroy(out);
        out.* = .{ .arena = std.heap.ArenaAllocator.init(gpa), .scene = undefined };
        errdefer out.arena.deinit();

        var scratch = std.heap.ArenaAllocator.init(gpa);
        defer scratch.deinit();
        const sa = scratch.allocator();

        // Each covering tile's cached geometry scene + its cached label candidates.
        var parts = std.ArrayList(render.gpu.Scene).empty;
        var cands = std.ArrayList(render.gpu.LabelCandidate).empty;

        const level = self.viewLevel(zoom);
        var vt = levelTiles(level, lon, lat, zoom, w, h);
        while (vt.next()) |t| {
            const key = GeomKey{ .handle = @intFromPtr(self), .step = @intFromFloat(level.stretch), .z = t.z, .x = t.x, .y = t.y };
            if (geomGet(key) == null) {
                geomPut(key, try self.tileGpuScene(level.stretch, t.z, t.x, t.y, palette, settings, pixel_ratio));
            }
            if (geomGet(key)) |g| {
                try parts.append(sa, g.scene);
                try cands.appendSlice(sa, g.candidates);
            } else return error.OutOfMemory; // geomPut had no room for it, and freed it
        }
        // Labels: box every candidate at the view zoom and declutter across the
        // WHOLE view at once, so a name never repeats across a seam. Cheap — no
        // re-shaping (that was cached per tile).
        if (self.backend == .reader) {
            const signs = try self.viewSigns(sa, &self.backend.reader, groundOf(vt, lon, lat, w, h, 0, settings), vt.z, settings.ignore_scamin, true);
            try signScene(sa, signs, vt.z, level.stretch, palette, settings, pixel_ratio, &parts, &cands);
        }
        turnLabels(cands.items, lon);
        try parts.append(sa, try render.gpu.assembleLabels(sa, sa, cands.items, zoom, lat, settings.ignore_scamin));

        out.scene = try render.gpu.assemble(out.arena.allocator(), sa, parts.items);
        try memory.check();
        return out;
    }

    /// ONE tile portrayed into a draw-ready scene — the per-tile twin of
    /// renderGpuScene, so a host CACHES each tile's buffers and pan/zoom becomes a
    /// pure GPU transform of cached tiles, portraying only newly-exposed ones. The
    /// scene is in absolute-world coordinates (the host draws every cached tile
    /// with one camera), and declutter is PER-TILE at the tile's native zoom, so a
    /// label may repeat across a seam — a host wanting cross-tile text runs the
    /// view-level label pass on top. Result owns its arena (GpuScene.deinit).
    pub fn renderTileGpuScene(self: *Chart, z: u8, x: u32, y: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, pixel_ratio: f64) !*GpuScene {
        return self.tileGpuScene(1, z, x, y, palette, settings, pixel_ratio);
    }

    /// `stretch` is how many times wider than usual the view draws the tile.
    fn tileGpuScene(self: *Chart, stretch: f64, z: u8, x: u32, y: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, pixel_ratio: f64) !*GpuScene {
        const memory = heap.Watch.start();
        try self.prepareView(settings);
        const out = try gpa.create(GpuScene);
        errdefer gpa.destroy(out);
        out.* = .{ .arena = std.heap.ArenaAllocator.init(gpa), .scene = undefined };
        errdefer out.arena.deinit();

        const colors = try self.viewColorsRef();
        const store = try self.viewStoreFor(palette);
        var scratch = std.heap.ArenaAllocator.init(gpa);
        defer scratch.deinit();
        const sa = scratch.allocator();

        var gs = try render.gpu.GpuSurface.init(sa, colors, palette, settings, @floatFromInt(z));
        defer gs.deinit();
        gs.store = store.asStore();
        const atl = sharedGpuAtlases(pixel_ratio);
        defer atl.release();
        gs.sprites = atl.sprites;
        gs.glyphs = atl.glyphs;
        gs.glyphs_bold = atl.glyphs_bold;
        gs.glyphs_italic = atl.glyphs_italic;
        gs.stretch = render.gpu.VIEW_STRETCH * stretch;
        gs.setTile(z, x, y);
        const surf = gs.asSurface();
        try surf.beginScene(z);
        switch (self.backend) {
            .reader => |*rd| {
                // One tile by itself is a stored one: its host draws it larger.
                const stored = stretch > 1 or z <= rd.header.max_zoom;
                if (if (stored) try self.viewTileLayers(rd, z, x, y, surf.wantsFar()) else null) |layers| try scene.replayTile(sa, surf, layers);
            },
            .cell => |*cb2| {
                const one = [_]scene.CellRef{cellRef(cb2)};
                scene.appendTile(surf, sa, &one, z, x, y, self.pick_attrs) catch |err| {
                    if (cb2.live != null) return err;
                    reportTileLost(z, x, y, err);
                };
            },
            .cells => return error.Unsupported,
        }
        out.scene = try gs.build(out.arena.allocator());
        out.candidates = try gs.takeCandidates(out.arena.allocator());
        try memory.check();
        return out;
    }

    /// The VIEW-level, GLOBALLY-decluttered TEXT pass — renderSurfaceView's twin
    /// that emits ONLY the surviving labels (draw_text_str / draw_text), no fills,
    /// lines, symbols or soundings. For a tile-renderer host that draws geometry +
    /// symbols from its own per-tile cache (renderSurfaceTile / tile57_chart_tile_surface)
    /// but needs labels decluttered ACROSS tile seams, which the per-tile pass cannot
    /// do. Same world anchors + coordinate space as renderSurfaceView, so the text
    /// overlays the cached geometry directly.
    ///
    /// Label candidates memoize per tile (render/labelcache.zig): a tile is portrayed
    /// ONCE per portrayal identity, and a repeat call at any centre, zoom or rotation
    /// over tiles already seen only re-resolves those candidates against the new view.
    /// Changing the palette or any mariner setting retires the memo. Live for a baked
    /// bundle (.reader) and a live cell (.cell); .cells is unsupported (bake, then
    /// compose).
    pub fn renderSurfaceLabels(self: *Chart, lon: f64, lat: f64, zoom: f64, rotation_rad: f64, w: u32, h: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, cb: *const render.vector.CSurface) !void {
        try tile.checkPicture(lon, lat, zoom, w, h);
        if (!std.math.isFinite(rotation_rad)) return error.InvalidView;
        const memory = heap.Watch.start();
        try self.prepareView(settings);
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();

        const colors = try self.viewColorsRef();
        var vs = render.vector.VectorSurface.init(a, colors, palette, settings, cb);
        vs.setView(zoom, lat); // scale at which labels declutter
        vs.view_x = tile.lonLatToWorld(lon, lat)[0];
        vs.view_rotation = rotation_rad; // contour-label uprightness + screen-frame declutter
        vs.labels_only = true; // the view-level text pass draws no geometry
        const surf = vs.asSurface();
        // A labels-only walk draws no symbol, but the store's init also registers the
        // complex-linestyle catalogue the portrayal walk reads. It is memoized per
        // handle, so this is a hash lookup after the first view.
        vs.store = (try self.viewStoreFor(palette)).asStore();

        self.label_cache.retarget(gpa, render.labelcache.epochOf(palette, settings));

        var vt = levelTiles(self.viewLevel(zoom), lon, lat, zoom, w, h);
        try surf.beginScene(vt.z);
        switch (self.backend) {
            .reader => |*rd| {
                const Portray = struct {
                    self: *Chart,
                    rd: *pmtiles.Reader,
                    a: std.mem.Allocator,
                    surf: render.surface.Surface,
                    fn portray(p: *const @This(), z: u8, x: u32, y: u32) !void {
                        const layers = try p.self.viewTileLayers(p.rd, z, x, y, p.surf.wantsFar()) orelse return;
                        try scene.replayTile(p.a, p.surf, layers);
                    }
                };
                const ctx = Portray{ .self = self, .rd = rd, .a = a, .surf = surf };
                while (vt.next()) |t| {
                    for (try tileCandidates(&self.label_cache, &vs, t.z, t.x, t.y, &ctx)) |c| try vs.pushCandidate(c);
                }
            },
            .cell => |*cb2| {
                const Portray = struct {
                    one: [1]scene.CellRef,
                    a: std.mem.Allocator,
                    surf: render.surface.Surface,
                    pick_attrs: bool,
                    fn portray(p: *const @This(), z: u8, x: u32, y: u32) !void {
                        try scene.appendTile(p.surf, p.a, &p.one, z, x, y, p.pick_attrs);
                    }
                };
                const ctx = Portray{ .one = .{cellRef(cb2)}, .a = a, .surf = surf, .pick_attrs = self.pick_attrs };
                while (vt.next()) |t| {
                    for (try tileCandidates(&self.label_cache, &vs, t.z, t.x, t.y, &ctx)) |c| try vs.pushCandidate(c);
                }
            },
            .cells => return error.Unsupported,
        }
        _ = try surf.endScene(a);
        try memory.check();
    }

    /// Portray a SINGLE tile (z, x, y) to a CSurface — the per-tile twin of
    /// renderSurfaceView. Emits the same WORLD-SPACE tagged draw calls, but for
    /// exactly one tile instead of every tile under a view, so a host can portray +
    /// tessellate each tile ONCE, cache the geometry, and compose tiles itself
    /// (the MapLibre model). Decluttering is per-tile (labels resolve within the
    /// tile), so a host that wants cross-tile label suppression must still do a
    /// separate view-level text pass. `view_zoom` is the tile's own zoom.
    pub fn renderSurfaceTile(self: *Chart, z: u8, x: u32, y: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, cb: *const render.vector.CSurface) !void {
        const memory = heap.Watch.start();
        try self.prepareView(settings);
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();

        const colors = try self.viewColorsRef();
        const store = try self.viewStoreFor(palette);

        var vs = render.vector.VectorSurface.init(a, colors, palette, settings, cb);
        vs.store = store.asStore();
        vs.setTileView(z, x, y);
        const surf = vs.asSurface();

        try surf.beginScene(z);
        switch (self.backend) {
            .reader => |*rd| {
                if (if (z <= rd.header.max_zoom) try self.viewTileLayers(rd, z, x, y, surf.wantsFar()) else null) |layers| {
                    vs.setTile(z, x, y);
                    try scene.replayTile(a, surf, layers);
                }
            },
            .cell => |*cb2| {
                const one = [_]scene.CellRef{cellRef(cb2)};
                vs.setTile(z, x, y);
                scene.appendTile(surf, a, &one, z, x, y, self.pick_attrs) catch |err| {
                    if (cb2.live != null) return err;
                    reportTileLost(z, x, y, err);
                };
            },
            .cells => return error.Unsupported,
        }
        _ = try surf.endScene(a);
        try memory.check();
    }

    /// The tiles a pick must replay: the one under the point, and every
    /// neighbour whose edge stands within `reach` tile units of it. A symbol is
    /// drawn AROUND its anchor and its mark overhangs its tile's edge, but the
    /// feature lives in the tile that holds the anchor — a pick on the overhang
    /// answered nothing. Each entry carries the query point expressed in that
    /// tile's own frame (outside [0,extent] there, which the point tests take).
    const QueryTile = struct { tx: u32, ty: u32, qx: f64, qy: f64 };

    fn pickQueryTiles(local_x: f64, local_y: f64, tx: u32, ty: u32, z: u8, full_reach: f64, out: *[4]QueryTile) []QueryTile {
        const ext: f64 = @floatFromInt(tile.EXTENT);
        // Half a tile at most, so that a point is near one edge of each pair.
        // A view far below the first level of an archive draws its tiles so
        // small that the reach is wider than that.
        const reach = @min(full_reach, ext / 2);
        const n: u32 = @as(u32, 1) << @intCast(@min(z, tile.MAX_ZOOM));
        var count: usize = 0;
        out[count] = .{ .tx = tx, .ty = ty, .qx = local_x, .qy = local_y };
        count += 1;
        // The columns go around the world: west of the first one is the last one.
        const west = local_x < reach and n > 1;
        const east = ext - local_x < reach and n > 1;
        const tw = (tx + n - 1) % n;
        const te = (tx + 1) % n;
        const north = local_y < reach and ty > 0;
        const south = ext - local_y < reach and ty + 1 < n;
        if (west) {
            out[count] = .{ .tx = tw, .ty = ty, .qx = local_x + ext, .qy = local_y };
            count += 1;
        }
        if (east) {
            out[count] = .{ .tx = te, .ty = ty, .qx = local_x - ext, .qy = local_y };
            count += 1;
        }
        if (north) {
            out[count] = .{ .tx = tx, .ty = ty - 1, .qx = local_x, .qy = local_y + ext };
            count += 1;
        }
        if (south) {
            out[count] = .{ .tx = tx, .ty = ty + 1, .qx = local_x, .qy = local_y - ext };
            count += 1;
        }
        // At a corner both edges are near, and the diagonal neighbour's symbol
        // can reach the point too. At most one diagonal joins, and the four slots
        // hold.
        if (west and north) {
            out[count] = .{ .tx = tw, .ty = ty - 1, .qx = local_x + ext, .qy = local_y + ext };
            count += 1;
        } else if (west and south) {
            out[count] = .{ .tx = tw, .ty = ty + 1, .qx = local_x + ext, .qy = local_y - ext };
            count += 1;
        } else if (east and north) {
            out[count] = .{ .tx = te, .ty = ty - 1, .qx = local_x - ext, .qy = local_y + ext };
            count += 1;
        } else if (east and south) {
            out[count] = .{ .tx = te, .ty = ty + 1, .qx = local_x - ext, .qy = local_y - ext };
            count += 1;
        }
        return out[0..count];
    }

    /// How far past a tile's edge a drawn mark can reach, in tile units: the
    /// biggest S-52 point symbols stand under 54 reference px tall.
    fn pickReach(units_per_px: f64) f64 {
        return 64.0 * units_per_px;
    }

    /// A query across several tiles answers once per feature, as the single-tile
    /// query did: a feature near an edge is baked into both tiles' buffers and
    /// would answer twice. Emit first, then record — a full table must not eat
    /// a hit.
    const PickDedupe = struct {
        inner: *const render.query.QueryCb,
        alloc: std.mem.Allocator,
        seen: std.ArrayList([3][]const u8) = .empty,

        fn feature(ctx: ?*anyopaque, cls: [*]const u8, cls_len: usize, attrs: [*]const u8, attrs_len: usize, cell: [*]const u8, cell_len: usize) callconv(.c) void {
            const self: *PickDedupe = @ptrCast(@alignCast(ctx orelse return));
            const c = cls[0..cls_len];
            const s = attrs[0..attrs_len];
            const ch = cell[0..cell_len];
            for (self.seen.items) |e| {
                if (std.mem.eql(u8, e[0], c) and std.mem.eql(u8, e[1], s) and
                    std.mem.eql(u8, e[2], ch)) return;
            }
            self.inner.feature(self.inner.ctx, cls, cls_len, attrs, attrs_len, cell, cell_len);
            const dc = self.alloc.dupe(u8, c) catch return;
            const ds = self.alloc.dupe(u8, s) catch return;
            const dch = self.alloc.dupe(u8, ch) catch return;
            self.seen.append(self.alloc, .{ dc, ds, dch }) catch {};
        }

        fn cb(self: *PickDedupe) render.query.QueryCb {
            return .{ .ctx = self, .feature = feature };
        }
    };

    /// Cursor object-query: replay the finest tile covering (lon,lat) through a
    /// QuerySurface and report each feature the point falls in (class + S-57
    /// attribute JSON + source cell) via `cb`. Used for the S-52 §10.8 pick.
    pub fn queryPoint(self: *Chart, lon: f64, lat: f64, zoom: f64, settings: ?*const render.resolve.Settings, cb: *const render.query.QueryCb) !void {
        try tile.checkView(lon, lat, zoom, 1, 1);
        // A pick without display filters uses the portrayal on screen.
        // Do not replace it with the default depths and run the rules again.
        if (settings) |current| {
            try self.prepareView(current);
        } else if (self.backend == .cell and self.backend.cell.portrayal == null) {
            try self.prepareView(&.{});
        }
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var dedupe = PickDedupe{ .inner = cb, .alloc = a };
        const inner_cb = dedupe.cb();
        var qs = render.query.QuerySurface{ .qx = 0, .qy = 0, .radius = 0, .scale = .at(zoom, lat), .settings = settings, .cb = &inner_cb };
        try self.replayPick(a, lon, lat, zoom, .{}, &qs);
    }

    /// One feature that the display shows at a point.
    pub const QueryHit = struct {
        /// The index of the feature in the records of the source cell. It is
        /// null for a chart from an archive, which has no index.
        feature: ?u32,
        /// The object class acronym.
        class: []const u8,
        /// The attributes as a JSON object, or "".
        attrs_json: []const u8,
        /// The name of the source cell, or "".
        chart_name: []const u8,
        /// The viewing group, the drawing priority, and the display plane (1
        /// is over the radar picture) that a view paints the feature with.
        vg: i64 = 0,
        display_priority: i64 = 0,
        display_plane: i64 = 0,
        /// The soundings that the feature draws in the tiles at the point.
        /// `hit` tells those at the point.
        soundings: []const render.query.Sounding = &.{},
        /// The lines and the edges of the feature at the point.
        parts: render.query.Parts = .{},
    };

    pub const QueryOptions = struct {
        /// Find a feature at each scale, also past its SCAMIN.
        ignore_scamin: bool = false,
        /// The view is a map with the generated style, in which a tile has
        /// 512 px. The style hides a feature by the scale at its latitude
        /// (`style.displayDenom`). The views of this library have tiles of
        /// 256 px, so their zoom is one more for the same scale.
        map: bool = false,
        /// Report what a view draws with these settings. Null reports each
        /// variant of a feature for the settings of the bake.
        view: ?View = null,
    };

    /// The settings of a view of one cell.
    pub const View = struct {
        /// The instruction stream of each feature, from the S-101 rules with
        /// the settings.
        streams: []const ?[]const u8,
        /// The safety contour in metres. The hits have its lines too.
        safety_contour: f64,
        /// The lines that another line hides in part, from `streams`.
        line_cuts: ?*const scene.shared_edges.Cuts = null,
    };

    /// The features at (lon,lat), as `queryPoint` finds them, with the
    /// identity of each. Two features with the same class and the same
    /// attributes give two hits. The hits of an archive have no index, so
    /// there such features give one hit, as with `queryPoint`. `arena` holds
    /// the result.
    pub fn queryFeatures(self: *Chart, arena: std.mem.Allocator, lon: f64, lat: f64, zoom: f64) ![]QueryHit {
        return self.queryFeaturesWith(arena, lon, lat, zoom, .{});
    }

    /// `queryFeatures` with options.
    pub fn queryFeaturesWith(self: *Chart, arena: std.mem.Allocator, lon: f64, lat: f64, zoom: f64, opts: QueryOptions) ![]QueryHit {
        try tile.checkView(lon, lat, zoom, 1, 1);
        if (opts.view == null and self.backend == .cell and self.backend.cell.portrayal == null) try self.prepareView(&.{});
        var tmp = std.heap.ArenaAllocator.init(gpa);
        defer tmp.deinit();
        var list = HitList{ .arena = arena };
        var qs = render.query.QuerySurface{
            .qx = 0,
            .qy = 0,
            .radius = 0,
            .ignore_scamin = opts.ignore_scamin,
            // The zoom of a map with tiles of 512 px is one less than that of a view.
            .scale = .at(if (opts.map) zoom + 1 else zoom, lat),
            .safety_contour = if (opts.view) |v| v.safety_contour else null,
            .hits = .{ .ctx = &list, .feature = HitList.feature, .sounding = HitList.sounding },
        };
        try self.replayPick(tmp.allocator(), lon, lat, zoom, opts, &qs);
        if (list.failed) return error.OutOfMemory;
        return list.items.toOwnedSlice(arena);
    }

    /// The hits of `queryFeatures`, one for each feature. A feature is in the
    /// tiles on both sides of an edge, and in each display variant.
    const HitList = struct {
        arena: std.mem.Allocator,
        items: std.ArrayList(QueryHit) = .empty,
        failed: bool = false,
        /// The soundings of the feature `of` that no hit has yet. Each part
        /// of a feature can hit by itself, and the soundings come first.
        pending: std.ArrayList(render.query.Sounding) = .empty,
        of: ?u32 = null,

        fn sounding(ctx: *anyopaque, m: *const render.surface.FeatureMeta, s: render.query.Sounding) void {
            const self: *HitList = @ptrCast(@alignCast(ctx));
            if (m.feature == null) return;
            if (self.of != m.feature) self.pending.clearRetainingCapacity();
            self.of = m.feature;
            self.pending.append(self.arena, s) catch {
                self.failed = true;
            };
        }

        fn attach(self: *HitList, h: *QueryHit) void {
            if (self.pending.items.len == 0 or h.feature == null or self.of != h.feature) return;
            h.soundings = std.mem.concat(self.arena, render.query.Sounding, &.{ h.soundings, self.pending.items }) catch {
                self.failed = true;
                return;
            };
            self.pending.clearRetainingCapacity();
        }

        fn feature(ctx: *anyopaque, m: *const render.surface.FeatureMeta, parts: render.query.Parts) void {
            const self: *HitList = @ptrCast(@alignCast(ctx));
            for (self.items.items) |*h| if (same(h.*, m)) {
                h.parts = h.parts.with(parts);
                return self.attach(h);
            };
            self.add(m, parts) catch {
                self.failed = true;
            };
        }

        fn same(h: QueryHit, m: *const render.surface.FeatureMeta) bool {
            if (h.feature != null or m.feature != null) return h.feature == m.feature;
            // The lines about the chart itself have no class, only a viewing group.
            if (m.class.len == 0 and h.vg != m.vg) return false;
            return std.mem.eql(u8, h.class, m.class) and
                std.mem.eql(u8, h.attrs_json, m.s57_json) and
                std.mem.eql(u8, h.chart_name, m.cell_name);
        }

        fn add(self: *HitList, m: *const render.surface.FeatureMeta, parts: render.query.Parts) !void {
            try self.items.append(self.arena, .{
                .feature = m.feature,
                .class = try self.arena.dupe(u8, m.class),
                .attrs_json = try self.arena.dupe(u8, m.s57_json),
                .chart_name = try self.arena.dupe(u8, m.cell_name),
                .vg = m.vg,
                .display_priority = m.display_priority,
                .display_plane = m.display_plane,
                .parts = parts,
            });
            self.attach(&self.items.items[self.items.items.len - 1]);
        }
    };

    /// Replays the tiles at (lon,lat) through `qs`. It sets the point, the
    /// radius, the view zoom, and the symbols of `qs`. The caller sets the
    /// callback.
    fn replayPick(self: *Chart, a: std.mem.Allocator, lon: f64, lat: f64, zoom: f64, opts: QueryOptions, qs: *render.query.QuerySurface) !void {
        const memory = heap.Watch.start();
        const t = @import("tiles").tile;
        // The tiles end here. Closer to the pole, the last row would answer for another place.
        if (@abs(lat) > 85.05112878) return;
        // Query the tile at the VIEW zoom, not the finest: its features are already
        // SCAMIN-bucketed to what's displayed, the tile exists (it's what's drawn),
        // and the pick radius (tile units) maps to a constant on-screen distance.
        const zr = self.zoomRange();
        // The zoom of a map with tiles of 512 px is one less than that of a view.
        const view_zoom = if (opts.map) zoom + 1 else zoom;
        const z = @min(@max(@min(t.viewLevel(view_zoom), zr.max), zr.min), t.MAX_ZOOM);
        const zc: f64 = @floatFromInt(z);
        const at = t.tileAt(lon, lat, z);
        const tx = at.x;
        const ty = at.y;
        const local = t.project(at.lon, lat, z, tx, ty, t.EXTENT);
        // Symbol geometry, so the pick answers on the mark a symbol draws and not
        // on its anchor alone. Symbol geometry is palette-independent — a palette
        // supplies only fill and stroke colours — so the day store serves every
        // pick. A store failure degrades to the anchor radius.
        const store: ?*sprite.CatalogStore = self.viewStoreFor(.day) catch null;
        const upp = render.query.unitsPerPx(t.EXTENT, zc, view_zoom);
        qs.radius = PICK_RADIUS_PX * upp; // whatever the tile is stretched to
        qs.store = if (store) |st| st.asStore() else null;
        qs.units_per_px = upp;
        const surf = qs.asSurface();
        try surf.beginScene(z);
        var slots: [4]QueryTile = undefined;
        try self.replayTiles(a, z, pickQueryTiles(@floatFromInt(local.x), @floatFromInt(local.y), tx, ty, z, pickReach(upp * @max(1, qs.size())), &slots), opts, surf, qs);
        _ = surf.endScene(a) catch {};
        try memory.check();
    }

    /// Replays tiles through `surf`. `q` is its state, with the point in the units
    /// of each tile. A tile that does not read is an error, as in `composeReplay`.
    fn replayTiles(self: *Chart, a: std.mem.Allocator, z: u8, tiles: []const QueryTile, opts: QueryOptions, surf: render.surface.Surface, q: anytype) !void {
        for (tiles) |qt| {
            q.qx = qt.qx;
            q.qy = qt.qy;
            switch (self.backend) {
                .reader => |*rd| {
                    const is_mlt = rd.header.tile_type == .mlt;
                    const bytes = try rd.getTile(a, z, qt.tx, qt.ty) orelse continue;
                    if (bytes.len == 0) continue;
                    const layers = if (is_mlt)
                        try @import("tiles").mlt.decodeFor(a, bytes, surf.wantsFar())
                    else
                        try @import("tiles").mvt.decode(a, bytes);
                    try scene.replayTile(a, surf, layers);
                },
                .cell => |*cb2| {
                    const one = [_]scene.CellRef{if (opts.view) |v| .{
                        .cell = &cb2.cell,
                        .portrayal = v.streams,
                        .line_cuts = v.line_cuts,
                        .lazy_geometry = if (cb2.live) |live| &live.geometry else null,
                        .geo = cb2.geo,
                        .geo_world = cb2.geo_world,
                        .feat_bbox = cb2.feat_bbox,
                    } else cellRef(cb2)};
                    scene.appendTile(surf, a, &one, z, qt.tx, qt.ty, self.pick_attrs or cb2.live != null) catch |err| {
                        if (cb2.live != null) return err;
                        continue;
                    };
                },
                .cells => return,
            }
        }
    }

    /// The tiles that `water.MAX_PX` pixels around (lon,lat) need.
    fn waterTiles(lon: f64, lat: f64, z: u8, units_per_px: f64, slots: *[4]QueryTile) []QueryTile {
        const at = tile.tileAt(lon, lat, z);
        const local = tile.project(at.lon, lat, z, at.x, at.y, tile.EXTENT);
        return pickQueryTiles(@floatFromInt(local.x), @floatFromInt(local.y), at.x, at.y, z, render.water.MAX_PX * units_per_px, slots);
    }

    /// Fills `out` with the distance that the water of the chart goes from
    /// (lon,lat), in pixels of a view at `zoom`. The directions go clockwise
    /// around the point from `bearing`, in degrees. The water is that of the
    /// depth areas and the dredged areas, less the land. 0 is a point on land.
    /// `max_px` is at most `render.water.MAX_PX`.
    pub fn waterAround(self: *Chart, lon: f64, lat: f64, zoom: f64, max_px: f64, bearing: f64, out: []f32) !void {
        const memory = heap.Watch.start();
        try tile.checkView(lon, lat, zoom, 1, 1);
        if (self.backend == .cell and self.backend.cell.portrayal == null) try self.prepareView(&.{});
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        if (!std.math.isFinite(max_px) or !std.math.isFinite(bearing)) return error.InvalidView;
        const zr = self.zoomRange();
        // The water ends where the shore of the tile on the screen is.
        const z = @min(@max(@min(tile.viewLevel(zoom), zr.max), zr.min), tile.MAX_ZOOM);
        const upp = render.query.unitsPerPx(tile.EXTENT, @floatFromInt(z), zoom);
        var ws: render.water.WaterSurface = .{ .scale = .at(zoom, lat), .units_per_px = upp };
        var slots: [4]QueryTile = undefined;
        try self.replayTiles(arena.allocator(), z, waterTiles(lon, lat, z, upp, &slots), .{}, ws.asSurface(), &ws);
        try memory.check(); // a rock too few is water
        ws.reach(max_px, bearing, out);
    }

    /// Render a VIEW as ASCII art — renderView's shape on the text surface:
    /// one Unicode character per terminal cell (cols x rows), optional
    /// ANSI-256 color. Returns UTF-8 bytes, one '\n'-terminated row per grid
    /// row (gpa-owned; free with freeBytes). Same backends as renderView.
    pub fn renderAscii(self: *Chart, lon: f64, lat: f64, zoom: f64, cols: u32, rows: u32, palette: render.resolve.PaletteId, settings: *const render.resolve.Settings, ansi: bool) ![]u8 {
        try tile.checkPicture(lon, lat, zoom, cols, rows);
        const memory = heap.Watch.start();
        try self.prepareView(settings);
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();

        // ANSI mode resolves tokens through the same embedded colour profile
        // the pixel path uses; plain mode never consults it. No symbol store
        // and no complex-linestyle table: the ASCII surface lowers symbol
        // NAMES to glyphs itself, and complex linestyles degrading to the
        // generic dashed stroke is exactly the fidelity a text grid carries.
        const colors = try sharedColors();
        const pt: f32 = @floatCast(tile.viewTilePx(zoom));
        var as = render.ascii.AsciiSurface.initView(a, colors, palette, settings, zoom, lat, cols, rows, pt, @import("tiles").tile.EXTENT);
        as.ansi = ansi;

        switch (self.backend) {
            .reader => |*rd| {
                // Bundle-sourced replay, exactly like renderView.
                var vt = viewTiles(lon, lat, zoom, as.w_px, as.h_px);
                const surf = as.asSurface();
                try surf.beginScene(vt.z);
                const is_mlt = rd.header.tile_type == .mlt;
                while (vt.next()) |t| {
                    const bytes = (rd.getTile(a, t.z, t.x, t.y) catch |e| return pictureError(memory, e)) orelse continue;
                    const layers = if (is_mlt)
                        try @import("tiles").mlt.decodeFor(a, bytes, surf.wantsFar())
                    else
                        try @import("tiles").mvt.decode(a, bytes);
                    as.setOrigin(t.origin_x, t.origin_y);
                    scene.replayTile(a, surf, layers) catch |e| return pictureError(memory, e);
                }
                return wholePicture(memory, surf.endScene(gpa) catch error.TileGen);
            },
            .cell => |*cb| {
                const one = [_]scene.CellRef{cellRef(cb)};
                return wholePicture(memory, scene.generateView(&as, a, gpa, &one, lon, lat, zoom, self.pick_attrs) catch error.TileGen);
            },
            // Baked tiles only: a multi-cell live view render would re-implement
            // the baker's composition — bake, then render the archive.
            .cells => return error.TileGen,
        }
    }

    fn setRow(self: *Chart, a: std.mem.Allocator, o: *const source.Opened, i: usize) !SetReport.Row {
        const ls = &self.backend.cells;
        return .{
            .file = try a.dupe(u8, ls.fileOf(&ls.cells[i])),
            .name = try a.dupe(u8, std.fs.path.stem(o.cell.dsid.dsnm)),
            .source = try o.report.dupe(a),
        };
    }

    /// What is in the chart: the update that it is at, each update that it lacks
    /// and why, a cancellation, and the charts of a set that did not open. Ask it
    /// after an open: a chart that lacks an update draws as a complete one does.
    /// An archive has the report of its bake. A set reads each chart. The result
    /// and its strings are in `a`, an arena.
    pub fn report(self: *Chart, a: std.mem.Allocator) !SetReport {
        var rows = std.ArrayList(SetReport.Row).empty;
        switch (self.backend) {
            .reader => |*r| try rows.append(a, .{
                .file = if (self.source_path) |p| try a.dupe(u8, p) else "",
                .name = if (self.cell_cov) |c| try a.dupe(u8, c.name) else "",
                .source = try reportFromMetadata(a, r),
            }),
            .cell => |*cb| try rows.append(a, .{
                .file = "",
                .name = try a.dupe(u8, std.fs.path.stem(cb.cell.dsid.dsnm)),
                .source = try cb.report.dupe(a),
            }),
            .cells => {
                var it = SetIterator{ .chart = self };
                while (it.next() catch |e| switch (e) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => null, // it is in `lost`
                }) |o| {
                    defer it.done();
                    try rows.append(a, try self.setRow(a, o, it.i - 1));
                }
            },
        }
        const lost = try a.alloc(Lost, self.lost.items.len);
        for (lost, self.lost.items) |*l, x| l.* = .{ .file = try a.dupe(u8, x.file), .err = x.err };
        return .{ .charts = rows.items, .lost = lost };
    }

    /// The chart's per-cell metadata as a JSON array:
    /// [{"name","scale","edition","update","issueDate","agency","bbox"?}, …].
    /// DSID fields reflect the applied update chain; bbox is the cell's
    /// geometry extent, omitted when none parses. Returns null when the chart
    /// has no cells (a PMTiles chart carries no cell files — its manifest is
    /// the host-side sidecar). gpa-owned; free with freeBytes.
    pub fn chartsJson(self: *Chart) !?[]u8 {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var infos = std.ArrayList(s57.CellInfo).empty;
        switch (self.backend) {
            .reader => return null,
            .cell => |*cb| {
                // A bytes-open keeps only the parsed cell: read the identity
                // from its merged DSID + params.
                const d = cb.cell.dsid;
                const ext = std.fs.path.extension(d.dsnm);
                try infos.append(a, .{
                    .name = d.dsnm[0 .. d.dsnm.len - ext.len],
                    .edition = d.edtn,
                    .update = d.updn,
                    .issue_date = d.isdt,
                    .agency = d.agen,
                    .scale = cb.cell.params.cscl,
                    .bounds = cb.cell.bounds(),
                });
            },
            .cells => {
                var it = SetIterator{ .chart = self };
                while (try it.next()) |o| {
                    defer it.done();
                    const d = o.cell.dsid;
                    const ext = std.fs.path.extension(d.dsnm);
                    try infos.append(a, .{
                        .name = try a.dupe(u8, d.dsnm[0 .. d.dsnm.len - ext.len]),
                        .edition = try a.dupe(u8, d.edtn),
                        .update = try a.dupe(u8, d.updn),
                        .issue_date = try a.dupe(u8, d.isdt),
                        .agency = d.agen,
                        .scale = o.cell.params.cscl,
                        .bounds = o.cell.bounds(),
                    });
                }
            },
        }
        if (infos.items.len == 0) return null;

        var out = std.ArrayList(u8).empty;
        try out.append(a, '[');
        for (infos.items, 0..) |ci, i| {
            if (i > 0) try out.append(a, ',');
            try out.appendSlice(a, "{\"name\":");
            try appendJsonStr(a, &out, ci.name);
            try out.print(a, ",\"scale\":{d},\"edition\":", .{ci.scale});
            try appendJsonStr(a, &out, ci.edition);
            try out.appendSlice(a, ",\"update\":");
            try appendJsonStr(a, &out, ci.update);
            try out.appendSlice(a, ",\"issueDate\":");
            try appendJsonStr(a, &out, ci.issue_date);
            try out.print(a, ",\"agency\":{d}", .{ci.agency});
            if (ci.bounds) |b| try out.print(a, ",\"bbox\":[{d},{d},{d},{d}]", .{ b[0], b[1], b[2], b[3] });
            try out.append(a, '}');
        }
        try out.append(a, ']');
        return try gpa.dupe(u8, out.items);
    }

    /// The chart's features for the given comma-separated object-class
    /// acronyms, as a GeoJSON FeatureCollection:
    /// geometry in lon/lat, properties = {"class": …, plus the feature's full
    /// S-57 acronym→value attribute map, plus the feature links in GDAL's
    /// names: LNAM, LNAM_REFS, FFPT_RIND}. A feature with no geometry (a
    /// collection) has a null geometry. Parsed without portrayal. Polygon
    /// rings are emitted largest-first (exterior heuristic). The member "report"
    /// names each chart that is not complete or is cancelled. Returns null when
    /// nothing matched and the report names no chart: with a missing update, "no
    /// wreck" can be wrong, so that collection is empty and has the report.
    /// gpa-owned; free with freeBytes.
    pub fn featuresJson(self: *Chart, classes: []const u8) !?[]u8 {
        return self.collectionJson(.features, classes);
    }

    /// The objects of the given comma-separated object-class acronyms, for a
    /// search: a GeoJSON FeatureCollection with one Point for each object and
    /// the words that the report of a picked feature shows. The point of an area
    /// is the place of its centred symbol, inside the area and, when it can be,
    /// inside the coverage of the chart. The point of a line is the middle of its
    /// longest part. Properties: "class", "name" (only when the chart names the
    /// object), "title", "subtitle" (only when there is one), and "notes", a list.
    /// Soundings and features with no geometry are left out. The member "report",
    /// a null result, and the memory are as in `featuresJson`.
    pub fn objectsJson(self: *Chart, classes: []const u8) !?[]u8 {
        return self.collectionJson(.objects, classes);
    }

    fn collectionJson(self: *Chart, comptime what: enum { features, objects }, classes: []const u8) !?[]u8 {
        const append = switch (what) {
            .features => appendCellGeoJson,
            .objects => appendCellObjects,
        };
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();

        // Wanted object-class acronyms (matched against each feature's class).
        var want = std.ArrayList([]const u8).empty;
        var it = std.mem.splitScalar(u8, classes, ',');
        while (it.next()) |acr_raw| {
            const acr = std.mem.trim(u8, acr_raw, " ");
            if (acr.len > 0) try want.append(a, acr);
        }
        if (want.items.len == 0) return null;

        var out = std.ArrayList(u8).empty;
        try out.appendSlice(a, "{\"type\":\"FeatureCollection\",\"features\":[");
        var n: usize = 0;
        var rows = std.ArrayList(SetReport.Row).empty;
        switch (self.backend) {
            .reader => return null,
            .cell => |*cb| {
                try rows.append(a, .{ .file = "", .name = std.fs.path.stem(cb.cell.dsid.dsnm), .source = cb.report });
                try append(a, &out, &cb.cell, want.items, &n);
            },
            .cells => {
                var set = SetIterator{ .chart = self };
                while (try set.next()) |o| {
                    defer set.done();
                    try rows.append(a, try self.setRow(a, o, set.i - 1));
                    try append(a, &out, &o.cell, want.items, &n);
                }
            },
        }
        const r = SetReport{ .charts = rows.items, .lost = self.lost.items };
        if (n == 0 and r.complete() and !r.cancelled()) return null;
        // GeoJSON lets a collection have other members (RFC 7946 6.1).
        try out.print(a, "],\"report\":{s}}}", .{try r.json(a, false)});
        return try gpa.dupe(u8, out.items);
    }

    /// The distinct SCAMIN denominators present in the source, ascending. The host
    /// publishes these as the live SCAMIN manifest so its style builds one native
    /// per-value bucket layer per denominator (host-canonical-backend.md §2). A baked
    /// (PMTiles) source reads them from the archive metadata; a cell / ENC_ROOT source
    /// scans every cell's features (parsed without portrayal — SCAMIN is a plain S-57
    /// attribute), reading streamed cells transiently. Returns a gpa-owned slice; free
    /// the bytes with `freeBytes` (cast: `@ptrCast(vals.ptr)[0 .. vals.len * 4]`).
    pub fn scamin(self: *Chart) ![]u32 {
        var set = std.AutoHashMap(u32, void).init(gpa);
        defer set.deinit();
        switch (self.backend) {
            .reader => |*r| scaminFromMetadata(r, &set),
            .cell => |*cb| collectScaminCell(&cb.cell, &set),
            .cells => {
                var it = SetIterator{ .chart = self };
                while (try it.next()) |o| {
                    defer it.done();
                    collectScaminCell(&o.cell, &set);
                }
            },
        }
        const vals = try gpa.alloc(u32, set.count());
        var i: usize = 0;
        var it = set.keyIterator();
        while (it.next()) |k| : (i += 1) vals[i] = k.*;
        std.mem.sort(u32, vals, {}, std.sort.asc(u32));
        return vals;
    }

    /// The label languages the chart states besides English, as ISO 639-2
    /// codes, ascending. A host offers the mariner these and nothing else,
    /// because `preferred_language` outside the set draws the portrayed name.
    /// A baked source reads them from the archive metadata; a cell source
    /// takes them from the adapted features. Returns a gpa-owned slice of
    /// gpa-owned codes.
    pub fn languages(self: *Chart) ![]const []const u8 {
        var out = std.ArrayList([]const u8).empty;
        switch (self.backend) {
            .reader => |*r| languagesFromMetadata(r, &out),
            .cell => |*cb| if (cb.live) |live| {
                errdefer {
                    for (out.items) |s| gpa.free(s);
                    out.deinit(gpa);
                }
                try out.ensureTotalCapacity(gpa, live.languages.len);
                for (live.languages) |lang| out.appendAssumeCapacity(try gpa.dupe(u8, lang));
            } else for (cb.portrayal_national) |p| {
                const code = gpa.dupe(u8, p.lang) catch continue;
                out.append(gpa, code) catch gpa.free(code);
            },
            .cells => {},
        }
        std.mem.sort([]const u8, out.items, {}, struct {
            fn lt(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.lessThan(u8, x, y);
            }
        }.lt);
        return out.toOwnedSlice(gpa);
    }
};

/// Render ONE feature's resolved portrayal onto a solid background — the
/// `explore --kitty` thumbnail's isolated "mini scene". Only feature `fi` of
/// `cell` is portrayed (via its per-feature S-101 instruction stream in
/// `portrayal`, `only_fi` skipping the rest of the cell); the canvas is cleared
/// to the `bg` colour token (e.g. "DEPMS", the S-52 shallow-water shade) and the
/// feature framed by the caller's centre + zoom (a point sits at its node at
/// native size; a line/area is centred on its bbox). SCAMIN is ignored so the
/// feature always shows at the framing zoom. No Chart handle needed: the sprite
/// store + colour profile are built from the embedded catalogue exactly as
/// Chart.renderView does. Returns PNG/PDF bytes (gpa-owned; free with freeBytes).
pub fn renderFeature(
    cell: *s57.Cell,
    portrayal: ?[]const ?[]const u8,
    fi: usize,
    lon: f64,
    lat: f64,
    zoom: f64,
    w: u32,
    h: u32,
    palette: render.resolve.PaletteId,
    settings: *const render.resolve.Settings,
    bg: []const u8,
    output: render.pixel.Output,
) ![]u8 {
    const memory = heap.Watch.start();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    const colors = try sharedColors();
    const css_name = switch (palette) {
        .day => "daySvgStyle",
        .dusk => "duskSvgStyle",
        .night => "nightSvgStyle",
    };
    var css_data: []const u8 = "";
    for (embedded_assets.css) |e| {
        if (std.mem.eql(u8, e.name, css_name)) css_data = e.bytes;
    }
    const sym_srcs = try a.alloc(sprite.SvgSrc, embedded_assets.symbols.len);
    for (embedded_assets.symbols, 0..) |e, i| sym_srcs[i] = .{ .id = e.name, .svg = e.bytes };
    const fill_srcs = try a.alloc(sprite.AreaFillSrc, embedded_assets.areafills.len);
    for (embedded_assets.areafills, 0..) |e, i| fill_srcs[i] = .{ .id = e.name, .xml = e.bytes };
    const store = try sprite.CatalogStore.init(a, sym_srcs, fill_srcs, css_data);
    defer store.deinit();

    // Complex-linestyle table (idempotent), same as renderView.
    try registerLinestyles();

    // Always show the previewed feature regardless of its SCAMIN at the framing zoom.
    var s = settings.*;
    s.ignore_scamin = true;

    const pt: f32 = @floatCast(tile.viewTilePx(zoom));
    var ps = render.pixel.PixelSurface.initView(a, colors, palette, &s, zoom, lat, w, h, pt, tile.EXTENT);
    ps.store = store.asStore();
    ps.output = output;
    ps.bg_token = bg;

    const one = [_]scene.CellRef{.{ .cell = cell, .portrayal = portrayal, .only_fi = fi }};
    return wholePicture(memory, scene.generateView(&ps, a, gpa, &one, lon, lat, zoom, false) catch error.TileGen);
}

/// A feature to HIGHLIGHT over a `renderCellView` — the `explore --tui` live cell
/// map pins the SELECTED feature so it stands out from every other charted
/// feature. `lon`/`lat` is the anchor (point node, or a line/area's bbox centre);
/// `bbox` = [west, south, east, north] additionally draws a box around a
/// line/area's extent (null for a point). Passing null to `renderCellView`
/// renders exactly as before.
pub const Highlight = struct {
    lon: f64,
    lat: f64,
    bbox: ?[4]f64 = null,
};

/// Render a FULL-CONTEXT view of an already-parsed cell + its portrayal — the
/// real quilted chart (ALL features, honouring SCAMIN, on the normal chart
/// background), centred on `lon`/`lat` at `zoom`. The `explore --tui --kitty`
/// live cell map draws with this: a whole-cell overview when a class header is
/// selected, or the cell zoomed IN to frame a feature (with its neighbours /
/// depths around it) when a feature is selected. Unlike `renderFeature` there is
/// no single-feature isolation and no forced background — it is `renderView`'s
/// `.cell` path, but driven from a caller-held cell so the TUI needn't open a
/// Chart handle (it already holds the parsed cell + portrayal). Returns PNG/PDF
/// bytes (gpa-owned; free with freeBytes). `highlight` (null for every other
/// caller) pins one feature over the finished chart — see `Highlight`.
pub fn renderCellView(
    cell: *s57.Cell,
    portrayal: ?[]const ?[]const u8,
    lon: f64,
    lat: f64,
    zoom: f64,
    w: u32,
    h: u32,
    palette: render.resolve.PaletteId,
    settings: *const render.resolve.Settings,
    output: render.pixel.Output,
    highlight: ?Highlight,
) ![]u8 {
    const memory = heap.Watch.start();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    const colors = try sharedColors();
    const css_name = switch (palette) {
        .day => "daySvgStyle",
        .dusk => "duskSvgStyle",
        .night => "nightSvgStyle",
    };
    var css_data: []const u8 = "";
    for (embedded_assets.css) |e| {
        if (std.mem.eql(u8, e.name, css_name)) css_data = e.bytes;
    }
    const sym_srcs = try a.alloc(sprite.SvgSrc, embedded_assets.symbols.len);
    for (embedded_assets.symbols, 0..) |e, i| sym_srcs[i] = .{ .id = e.name, .svg = e.bytes };
    const fill_srcs = try a.alloc(sprite.AreaFillSrc, embedded_assets.areafills.len);
    for (embedded_assets.areafills, 0..) |e, i| fill_srcs[i] = .{ .id = e.name, .xml = e.bytes };
    const store = try sprite.CatalogStore.init(a, sym_srcs, fill_srcs, css_data);
    defer store.deinit();

    // Complex-linestyle table (idempotent), same as renderView / renderFeature.
    try registerLinestyles();

    const pt: f32 = @floatCast(tile.viewTilePx(zoom));
    var ps = render.pixel.PixelSurface.initView(a, colors, palette, settings, zoom, lat, w, h, pt, tile.EXTENT);
    ps.store = store.asStore();
    ps.output = output;
    if (cell.cancelled) ps.cancelled_chart = std.fs.path.stem(cell.dsid.dsnm);

    // Project the highlight's lon/lat (and bbox) into this view's canvas px so
    // the surface can pin the selected feature over the finished chart. The view
    // frame is standard web-mercator: `world` px span a normalised globe unit,
    // the centre lon/lat maps to the canvas centre.
    if (highlight) |hl| {
        const world = 256.0 * std.math.pow(f64, 2.0, zoom);
        const c = tile.lonLatToWorld(lon, lat);
        const cw = @as(f64, @floatFromInt(w)) / 2.0;
        const ch = @as(f64, @floatFromInt(h)) / 2.0;
        const toPx = struct {
            fn f(plon: f64, plat: f64, cc: [2]f64, wpx: f64, hw: f64, hh: f64) [2]f32 {
                const p = tile.lonLatToWorld(plon, plat);
                return .{ @floatCast((p[0] - cc[0]) * wpx + hw), @floatCast((p[1] - cc[1]) * wpx + hh) };
            }
        }.f;
        const anchor = toPx(hl.lon, hl.lat, c, world, cw, ch);
        var sh = render.pixel.ScreenHighlight{ .cx = anchor[0], .cy = anchor[1] };
        if (hl.bbox) |b| {
            const nw = toPx(b[0], b[3], c, world, cw, ch); // west,  north
            const se = toPx(b[2], b[1], c, world, cw, ch); // east,  south
            sh.bbox = .{ @min(nw[0], se[0]), @min(nw[1], se[1]), @max(nw[0], se[0]), @max(nw[1], se[1]) };
        }
        ps.highlight = sh;
    }

    const line_cuts: ?scene.shared_edges.Cuts = if (portrayal) |base| scene.shared_edges.build(a, cell, .{ .base = base }) catch null else null;
    const one = [_]scene.CellRef{.{ .cell = cell, .portrayal = portrayal, .line_cuts = if (line_cuts) |*lc| lc else null }};
    return wholePicture(memory, scene.generateView(&ps, a, gpa, &one, lon, lat, zoom, false) catch error.TileGen);
}

fn appendJsonStr(a: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) !void {
    try out.append(a, '"');
    for (s) |c| switch (c) {
        '"' => try out.appendSlice(a, "\\\""),
        '\\' => try out.appendSlice(a, "\\\\"),
        else => if (c < 0x20) {
            try out.print(a, "\\u{x:0>4}", .{c});
        } else try out.append(a, c),
    };
    try out.append(a, '"');
}

// The acronym of the class of `f` when it is in `want`, else null. The
// collection classes are not in the portrayal catalogue, which has no use for
// them. They have their names here, so a caller can read the links.
fn wantedClass(f: s57.Feature, want: []const []const u8) ?[]const u8 {
    const acr = catalogue.acronymByObjl(f.objl) orelse switch (f.objl) {
        400 => "C_AGGR",
        401 => "C_ASSO",
        402 => "C_STAC",
        else => return null,
    };
    for (want) |w| if (std.mem.eql(u8, w, acr)) return acr;
    return null;
}

// Append one point with its words for each matching object of a cell
// (Chart.objectsJson).
fn appendCellObjects(a: std.mem.Allocator, out: *std.ArrayList(u8), cell: *s57.Cell, want: []const []const u8, n: *usize) !void {
    // The scratch of one object goes before the next one: a large area needs
    // much more memory than its one point.
    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();
    const t = scratch.allocator();
    // The coverage is read one time for the cell, and not for each area.
    var covered = cell.*;
    covered.covered = cell.mcovrCoverage(a);
    for (cell.features, 0..) |f, fi| {
        if (f.objl == 129) continue; // SOUNDG
        const acr = wantedClass(f, want) orelse continue;
        _ = scratch.reset(.retain_capacity);
        const at = objectPoint(t, covered, fi, f) orelse continue;
        const w = try s57.decode.words(t, acr, try scene.encodeS57Attrs(t, f));

        if (n.* > 0) try out.append(a, ',');
        n.* += 1;
        try out.print(a, "{{\"type\":\"Feature\",\"geometry\":{{\"type\":\"Point\",\"coordinates\":[{d},{d}]}},\"properties\":{{\"class\":", .{ at.lon(), at.lat() });
        try appendJsonStr(a, out, acr);
        if (w.name) |name| {
            try out.appendSlice(a, ",\"name\":");
            try appendJsonStr(a, out, name);
        }
        try out.appendSlice(a, ",\"title\":");
        try appendJsonStr(a, out, w.title);
        if (w.subtitle) |subtitle| {
            try out.appendSlice(a, ",\"subtitle\":");
            try appendJsonStr(a, out, subtitle);
        }
        try out.appendSlice(a, ",\"notes\":[");
        for (w.notes, 0..) |text, i| {
            if (i > 0) try out.append(a, ',');
            try appendJsonStr(a, out, text);
        }
        try out.appendSlice(a, "]}}");
    }
}

// One place for an object, or null when it has no geometry.
fn objectPoint(a: std.mem.Allocator, cell: s57.Cell, fi: usize, f: s57.Feature) ?s57.LonLat {
    if (f.prim == 1) return cell.pointGeometry(f);
    if (f.prim != 2 and f.prim != 3) return null;
    const parts = scene.featureParts(a, cell, null, fi, f) catch return null;
    if (f.prim == 2) return s57.middleOfLine(parts);
    return scene.labelPoint(a, cell, fi, parts);
}

// Append one cell's matching features to a GeoJSON feature array (comma-led
// after the first). Geometry: prim 1 -> Point (SOUNDG -> MultiPoint of its
// 3-D soundings), prim 2 -> LineString/MultiLineString, prim 3 -> Polygon with
// rings ordered largest-|area|-first (exterior heuristic; ample for coverage /
// water-mask consumers). Properties: class + the full S-57 attribute map.
fn appendCellGeoJson(a: std.mem.Allocator, out: *std.ArrayList(u8), cell: *s57.Cell, want: []const []const u8, n: *usize) !void {
    for (cell.features, 0..) |f, fi| {
        const acr = wantedClass(f, want) orelse continue;

        var geom = std.ArrayList(u8).empty;
        if (f.prim == 255) {
            // A feature with no geometry (a collection: C_AGGR, C_ASSO) has a
            // null geometry, as in GDAL's output. Its links are its content.
            try geom.appendSlice(a, "null");
        } else if (f.prim == 1) {
            if (f.objl == 129) {
                const snds = cell.soundingsFor(a, f) catch continue;
                if (snds.len == 0) continue;
                try geom.appendSlice(a, "{\"type\":\"MultiPoint\",\"coordinates\":[");
                for (snds, 0..) |sd, i| {
                    if (i > 0) try geom.append(a, ',');
                    try geom.print(a, "[{d},{d},{d}]", .{ sd.lon(), sd.lat(), sd.depth });
                }
                try geom.appendSlice(a, "]}");
            } else {
                const pg = cell.pointGeometry(f) orelse continue;
                try geom.print(a, "{{\"type\":\"Point\",\"coordinates\":[{d},{d}]}}", .{ pg.lon(), pg.lat() });
            }
        } else {
            const parts = scene.featureParts(a, cell.*, null, fi, f) catch continue;
            if (parts.len == 0) continue;
            if (f.prim == 3) {
                // Rings largest-first: |shoelace| descending.
                const areas = try a.alloc(f64, parts.len);
                for (parts, 0..) |ring, i| {
                    var s2: f64 = 0;
                    for (0..ring.len -| 1) |j| s2 += ring[j].lon() * ring[j + 1].lat() - ring[j + 1].lon() * ring[j].lat();
                    areas[i] = @abs(s2);
                }
                const order = try a.alloc(usize, parts.len);
                for (order, 0..) |*o, i| o.* = i;
                std.mem.sort(usize, order, areas, struct {
                    fn lt(ar: []f64, x: usize, y: usize) bool {
                        return ar[x] > ar[y];
                    }
                }.lt);
                try geom.appendSlice(a, "{\"type\":\"Polygon\",\"coordinates\":[");
                var emitted: usize = 0;
                for (order) |oi| {
                    const ring = parts[oi];
                    if (ring.len < 4) continue;
                    if (emitted > 0) try geom.append(a, ',');
                    try geom.append(a, '[');
                    for (ring, 0..) |p, i| {
                        if (i > 0) try geom.append(a, ',');
                        try geom.print(a, "[{d},{d}]", .{ p.lon(), p.lat() });
                    }
                    try geom.append(a, ']');
                    emitted += 1;
                }
                try geom.appendSlice(a, "]}");
                if (emitted == 0) continue;
            } else {
                const multi = parts.len > 1;
                if (multi) {
                    try geom.appendSlice(a, "{\"type\":\"MultiLineString\",\"coordinates\":[");
                } else {
                    try geom.appendSlice(a, "{\"type\":\"LineString\",\"coordinates\":");
                }
                for (parts, 0..) |line, li| {
                    if (li > 0) try geom.append(a, ',');
                    try geom.append(a, '[');
                    for (line, 0..) |p, i| {
                        if (i > 0) try geom.append(a, ',');
                        try geom.print(a, "[{d},{d}]", .{ p.lon(), p.lat() });
                    }
                    try geom.append(a, ']');
                }
                if (multi) try geom.append(a, ']');
                try geom.append(a, '}');
            }
        }
        if (geom.items.len == 0) continue;

        if (n.* > 0) try out.append(a, ',');
        n.* += 1;
        try out.appendSlice(a, "{\"type\":\"Feature\",\"geometry\":");
        try out.appendSlice(a, geom.items);
        // properties = {"class":ACR, ...full attr map} — splice class into the
        // engine's existing acronym->value pick blob.
        const attrs = scene.encodeS57Attrs(a, f) catch "{}";
        try out.appendSlice(a, ",\"properties\":{\"class\":");
        try appendJsonStr(a, out, acr);
        if (attrs.len > 2) {
            try out.append(a, ',');
            try out.appendSlice(a, attrs[1 .. attrs.len - 1]);
        }
        try appendFeatureLinks(a, out, f);
        try out.appendSlice(a, "}}");
    }
}

// The S-57 feature-to-feature links of `f`, in the names and forms of GDAL's
// S-57 driver (GeoJSON output): "LNAM", the feature's own long name;
// "LNAM_REFS", the long names that its FFPT pointers name, in record order;
// "FFPT_RIND", the matching relationship indicators (1 master, 2 slave,
// 3 peer). No FOID gives no LNAM, and no FFPT gives neither list. No S-57
// attribute has one of these acronyms.
fn appendFeatureLinks(a: std.mem.Allocator, out: *std.ArrayList(u8), f: s57.Feature) !void {
    if (f.foid != 0) try out.print(a, ",\"LNAM\":\"{s}\"", .{&s57.lnamHex(f.foid)});
    if (f.frefs.len == 0) return;
    try out.appendSlice(a, ",\"LNAM_REFS\":[");
    for (f.frefs, 0..) |r, i| {
        if (i > 0) try out.append(a, ',');
        try out.print(a, "\"{s}\"", .{&s57.lnamHex(r.lnam)});
    }
    try out.appendSlice(a, "],\"FFPT_RIND\":[");
    for (f.frefs, 0..) |r, i| {
        if (i > 0) try out.append(a, ',');
        try out.print(a, "{d}", .{r.rind});
    }
    try out.append(a, ']');
}

test "appendFeatureLinks: a buoy with a link, and a feature with none" {
    const a = std.testing.allocator;
    var out = std.ArrayList(u8).empty;
    defer out.deinit(a);
    const k = struct {
        fn key(fidn: u64) u64 {
            return (@as(u64, 0x0226) << 48) | (fidn << 16) | 1;
        }
    }.key;
    const refs = [_]s57.FeatureRef{ .{ .lnam = k(0x26400), .rind = 2 }, .{ .lnam = k(0x26401), .rind = 3 } };
    const buoy = s57.Feature{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 17, .foid = k(0x263FF), .frefs = &refs };
    try appendFeatureLinks(a, &out, buoy);
    try std.testing.expectEqualStrings(",\"LNAM\":\"0226000263FF0001\",\"LNAM_REFS\":[\"0226000264000001\",\"0226000264010001\"],\"FFPT_RIND\":[2,3]", out.items);
    out.clearRetainingCapacity();
    // The control: a light with no FFPT has its LNAM and no link keys.
    const light = s57.Feature{ .rcnm = 100, .rcid = 2, .prim = 1, .objl = 75, .foid = k(0x26400) };
    try appendFeatureLinks(a, &out, light);
    try std.testing.expectEqualStrings(",\"LNAM\":\"0226000264000001\"", out.items);
}

// Collect a parsed cell's distinct SCAMIN denominators into `set`.
fn collectScaminCell(cell: *const s57.Cell, set: *std.AutoHashMap(u32, void)) void {
    // A SCAMIN past u32 comes from a malformed cell and is left out.
    for (cell.features) |f| if (scene.featureScamin(f)) |sc| if (s57.numcast.intCast(u32, sc)) |v| set.put(v, {}) catch {};
    const cscl = cell.params.cscl;
    if (cscl > 0) {
        // The overscale (`oscl`) X2 gate denominator (cscl/OVERSCALE_FACTOR): the
        // AP(OVERSC01) hatch must flip on at a client crossing exactly at 2x, so
        // the live SCAMIN ladder needs this value too (the bake path picks it up
        // from the emitted tiles; the live path is precomputed from cells here).
        const gate = bake_enc.overscaleGateDenom(cscl);
        if (gate > 0) set.put(@intCast(gate), {}) catch {};
    }
}

/// Opens each chart of a set in turn, with its updates. A chart that does not
/// open goes into `Chart.lost` and the next one follows; when none opens, the
/// call fails with the reason of the last. A set with no result must not read as
/// a set with no charts.
const SetIterator = struct {
    chart: *Chart,
    i: usize = 0,
    opened: usize = 0,
    current: ?source.Opened = null, // a chart to free after its turn

    fn next(self: *SetIterator) source.Error!?*source.Opened {
        const ls = &self.chart.backend.cells;
        var last: ?source.Error = null;
        while (self.i < ls.cells.len) {
            const lc = &ls.cells[self.i];
            self.i += 1;
            if (lc.opened) |*o| {
                self.opened += 1;
                return o;
            }
            self.current = ls.open(lc) catch |e| {
                if (e == error.OutOfMemory) return e;
                last = e;
                if (!lc.lost) {
                    lc.lost = true;
                    try self.chart.addLost(ls.fileOf(lc), e);
                }
                continue;
            };
            self.opened += 1;
            if (!lc.noted) noteReport(self.current.?.report, ls.fileOf(lc));
            lc.noted = true;
            return &self.current.?;
        }
        if (self.opened == 0) if (last) |e| return e;
        return null;
    }

    /// Ends the turn of the chart that `next` gave.
    fn done(self: *SetIterator) void {
        if (self.current) |*o| o.cell.deinit();
        self.current = null;
    }
};

/// The report that the bake wrote in the metadata of an archive, or null.
fn reportFromMetadata(a: std.mem.Allocator, r: *pmtiles.Reader) !?source.Report {
    const meta = (r.metadataJson(gpa) catch return null) orelse return null;
    defer meta.deinit(gpa);
    s57.jsonlimit.check(meta.text) catch return null;
    const Row = struct { file: []const u8, update: u32, reason: source.Reason };
    const Wire = struct {
        source: ?struct {
            standard: source.Standard,
            looked: bool,
            applied: u32,
            update: u32,
            cancelled: bool,
            missingRecords: u32,
            unused: []const Row,
        } = null,
    };
    const w = std.json.parseFromSliceLeaky(Wire, a, meta.text, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch |e|
        return if (e == error.OutOfMemory) error.OutOfMemory else null;
    const s = w.source orelse return null;
    const unused = try a.alloc(source.Unused, s.unused.len);
    for (unused, s.unused) |*u, x| u.* = .{ .file = x.file, .number = x.update, .reason = x.reason };
    return .{ .standard = s.standard, .looked = s.looked, .applied = s.applied, .update = s.update, .cancelled = s.cancelled, .missing_records = s.missingRecords, .unused = unused };
}

// Pull the distinct SCAMIN denominators from a baked archive's metadata JSON (the
// "scamin":[…] array that bakeArchive / the bundle bake splice in). The metadata is
// uncompressed in this engine's archives; gunzip it if some other writer compressed it.
fn scaminFromMetadata(r: *pmtiles.Reader, set: *std.AutoHashMap(u32, void)) void {
    const meta = (r.metadataJson(gpa) catch return) orelse return;
    defer meta.deinit(gpa);
    scanScaminArray(meta.text, set);
}

// Minimal extractor for `"scamin":[<uint>,<uint>,…]` from a metadata JSON object;
// tolerant of whitespace. Ignores everything else (no full JSON parse needed).
fn scanScaminArray(json: []const u8, set: *std.AutoHashMap(u32, void)) void {
    const ki = std.mem.indexOf(u8, json, "\"scamin\"") orelse return;
    var i = ki + "\"scamin\"".len;
    while (i < json.len and json[i] != '[' and json[i] != '}') i += 1; // skip ` : `
    if (i >= json.len or json[i] != '[') return;
    i += 1;
    while (i < json.len and json[i] != ']') {
        while (i < json.len and (json[i] < '0' or json[i] > '9') and json[i] != ']') i += 1;
        if (i >= json.len or json[i] == ']') break;
        var v: u32 = 0;
        while (i < json.len and json[i] >= '0' and json[i] <= '9') : (i += 1) v = v *% 10 +% (json[i] - '0');
        if (v > 0) set.put(v, {}) catch {};
    }
}

// The archive metadata's `"languages":["…"]` array, the codes the bake spliced
// in. Read the same way scaminFromMetadata reads its ladder: the metadata is
// uncompressed in this engine's archives, and a gzip writer is handled too.
fn languagesFromMetadata(r: *pmtiles.Reader, out: *std.ArrayList([]const u8)) void {
    const meta = (r.metadataJson(gpa) catch return) orelse return;
    defer meta.deinit(gpa);
    scanLanguageArray(meta.text, out);
}

// Minimal extractor for `"languages":["zho","und"]`, tolerant of whitespace.
// Each code is duped into gpa, so it outlives a decompressed metadata buffer.
fn scanLanguageArray(json: []const u8, out: *std.ArrayList([]const u8)) void {
    const ki = std.mem.indexOf(u8, json, "\"languages\"") orelse return;
    var i = ki + "\"languages\"".len;
    while (i < json.len and json[i] != '[' and json[i] != '}') i += 1; // skip ` : `
    if (i >= json.len or json[i] != '[') return;
    i += 1;
    while (i < json.len and json[i] != ']') {
        while (i < json.len and json[i] != '"' and json[i] != ']') i += 1;
        if (i >= json.len or json[i] == ']') break;
        i += 1;
        const start = i;
        while (i < json.len and json[i] != '"') i += 1;
        if (i >= json.len) return;
        const code = gpa.dupe(u8, json[start..i]) catch return;
        out.append(gpa, code) catch gpa.free(code);
        i += 1;
    }
}

// ---- ENC_ROOT bake -------------------------------------------------------

const BakeSource = struct {
    base: []const u8,
    updates: []const []const u8,
    name: []const u8 = "",
    /// Sidecar.opened
    opened: ?*?source.Opened = null,
};

const BakeWork = struct {
    sources: []const BakeSource,
    outs: []?bake_enc.Backend,
    // One writer per chart. Read only after the workers have joined.
    rule_errors: []?anyerror,
    arenas: []?*std.heap.ArenaAllocator,
    rules_dir: []const u8,
    build_geo: bool,
    minzoom: u8,
    maxzoom: u8,
    /// Sidecar.until
    outline: bool,

    /// False for a damaged chart whose bake would not end, after a line that
    /// names the chart.
    fn canEnd(c: *const BakeWork, name: []const u8, cscl: i32, b: [4]f64, cover: [4]f64, light: scene.LightReach) bool {
        switch (bake_enc.Span.of(b, cover, light.bbox, light.range_m, cscl, c.minzoom, c.maxzoom)) {
            .good => return true,
            .far_data => note("CHART LOST {s}: it has a point far from its coverage. Its data is in the box {d:.4} {d:.4} {d:.4} {d:.4}\n", .{ name, b[0], b[1], b[2], b[3] }),
            .too_large => note("CHART LOST {s}: it is too large for its scale. Its coverage or the range of a light is wrong\n", .{name}),
        }
        return false;
    }

    /// The parsed cell, which the caller owns.
    fn open(src: BakeSource) !source.Opened {
        if (src.opened) |kept| if (kept.*) |o| {
            kept.* = null;
            return o;
        };
        const files = try source.Files.fromBytes(gpa, src.name, src.base, src.updates);
        defer gpa.free(files.updates);
        return source.open(gpa, files);
    }

    /// Sidecar.until
    fn outlineOf(c: *const BakeWork, cell: *s57.Cell, given: ?[]const s101.adapter.Adapted, b: [4]f64, cover: [4]f64) !bake_enc.Backend {
        const a = cell.arena.allocator();
        const adapted = given orelse try s101.adapter.adaptCell(a, cell);
        // Missing legs change the extent of a chart even before the first tile.
        const lights = portray.lightStreams(a, cell, adapted, c.rules_dir) catch |e|
            if (portray.engine != .lua or e == error.OutOfMemory) return e else null;
        const lr = scene.collectLightReach(cell, lights);
        if (!c.canEnd(cell.name, cell.params.cscl, b, cover, lr)) return error.TooLarge;
        const languages = try s101.adapter.languages(a, adapted);
        const national = try a.alloc(scene.LangStreams, languages.len);
        for (languages, national) |l, *n| n.* = .{ .lang = l, .streams = &.{} };
        return .{ .cell = cell.*, .portrayal = null, .portrayal_national = national, .bounds = b, .cscl = cell.params.cscl, .light_bbox = lr.bbox, .light_range_m = lr.range_m };
    }

    fn run(uptr: *anyopaque, i: usize, scratch: std.mem.Allocator) void {
        _ = scratch; // owns persistent backends via its own arenas / `gpa`
        const c: *BakeWork = @ptrCast(@alignCast(uptr));
        const src = c.sources[i];
        const loaded = open(src) catch return;
        var cell = loaded.cell;
        cell.name = src.name; // pick-report badge (borrowed for the bake call)
        // A chart just east of the 180th meridian has figures of lights in the tiles
        // west of it.
        cell.unfold(bake_enc.NEAR_MERIDIAN);
        const b = cell.bounds() orelse {
            cell.deinit();
            return;
        };
        const cover = cell.coverageBounds(cell.arena.allocator());
        if (!c.canEnd(src.name, cell.params.cscl, b, cover, .{})) return cell.deinit();
        if (c.outline) {
            c.outs[i] = c.outlineOf(&cell, loaded.adapted, b, cover) catch |e| {
                if (portray.engine != .lua and e != error.TooLarge) c.rule_errors[i] = e;
                noteMemory(e);
                return cell.deinit();
            };
            return;
        }
        var portrayal: ?[]const ?[]const u8 = null;
        var portrayal_plain: ?[]const ?[]const u8 = null;
        var portrayal_simplified: ?[]const ?[]const u8 = null;
        var portrayal_lights: ?[]const ?[]const u8 = null;
        var dangers: ?[]const s57.danger.Entry = null;
        var line_cuts: ?scene.shared_edges.Cuts = null;
        var portrayal_national: []const scene.LangStreams = &.{};
        var geo: ?scene.GeoParts = null;
        var geo_world: ?scene.GeoWorld = null;
        var feat_bbox: ?[]const ?[4]f64 = null;
        var parsed: ?scene.ParsedFeatures = null;
        const pa: ?*std.heap.ArenaAllocator = gpa.create(std.heap.ArenaAllocator) catch null;
        if (pa == null and portray.engine != .lua) {
            c.rule_errors[i] = error.OutOfMemory;
            return cell.deinit();
        }
        if (pa) |p| {
            p.* = std.heap.ArenaAllocator.init(gpa);
            if (portrayVariantsAny(p.allocator(), &cell, loaded.adapted, c.rules_dir)) |cp| {
                portrayal = cp.base;
                portrayal_plain = cp.plain;
                portrayal_simplified = cp.simplified;
                portrayal_lights = cp.lights;
                dangers = cp.dangers;
                portrayal_national = nationalPasses(p.allocator(), cp.national);
            } else |e| {
                if (portray.engine != .lua) {
                    c.rule_errors[i] = e;
                    p.deinit();
                    gpa.destroy(p);
                    return cell.deinit();
                }
                noteMemory(e);
            }
            // Build the geometry cache for EVERY cell, unconditionally.
            // `build_geo` (cacheGeoForBand) gated it to the finer bands, but coarse cells are
            // exactly the ones that hurt without it: the geo cache both cheapens per-tile
            // reprojection AND lets buildLabelCache assemble each feature's parts to populate
            // the label-point cache. Skipping it left the pole-of-inaccessibility (polylabel)
            // search running per tile on huge coarse cells (US1GC09M: minutes).
            geo = scene.buildGeoCache(p.allocator(), gpa, &cell) catch null;
            // The world-coordinate cache is what actually cheapens the reprojection above:
            // lon/lat -> web-mercator costs a tan + cos + log per point, and a feature's
            // points are re-projected into every tile at every zoom it touches. World
            // coords are tile-invariant, so compute them ONCE per cell here and let the
            // per-tile path reduce to worldToTile (multiply + round). Without this the
            // per-tile loop falls back to the full transcendental projection.
            var ranks: ?scene.PointRanks = scene.buildPointRanks(gpa, gpa, &cell) catch null;
            defer if (ranks) |*r| r.deinit(gpa);
            const point_ranks: ?*const scene.PointRanks = if (ranks) |*r| r else null;
            if (geo) |g| geo_world = scene.buildGeoWorld(p.allocator(), g, point_ranks) catch null;
            // Per-feature lon/lat bbox — the per-tile spatial cull in appendCellFeatures.
            // Without it every feature in the cell is walked (and its portrayal parsed)
            // for every tile, even the ones it lies nowhere near.
            feat_bbox = scene.buildFeatBBox(p.allocator(), gpa, &cell, geo) catch null;
            // Per-feature label-point (polylabel) cache — tile-invariant, so compute it ONCE
            // per cell (only for Text/centred-symbol features) instead of re-running the search
            // for every tile a feature touches; the arena outlives the call via c.arenas.
            cell.label_cache = scene.buildLabelCache(p.allocator(), gpa, &cell, geo, portrayal) catch null;
            cell.sign_ground = scene.buildSignGround(p.allocator(), gpa, &cell, geo, portrayal) catch null;
            cell.sign_fits = if (p.allocator().alloc(s57.SignFit, cell.features.len)) |slots| blk: {
                @memset(slots, .{});
                break :blk slots;
            } else |_| null;
            // Per-feature drawn-boundary cache (masked/coast-clipped area boundaries):
            // assemble the drawableLineParts subset + precompute its world coords ONCE, so
            // the per-tile stroke reprojects with a linear map instead of the transcendental
            // projection on every tile the area spans — the last per-tile projection hotspot
            // on Inland-ENC river cells (long shared coast boundaries).
            cell.drawn_boundary = scene.buildDrawnBoundary(p.allocator(), gpa, &cell, point_ranks) catch null;
            cell.safety_runs = scene.buildSafetyRuns(p.allocator(), &cell, point_ranks) catch null;
            parsed = scene.buildParsed(p.allocator(), &cell, portrayal, portrayal_plain, portrayal_simplified, portrayal_lights, portrayal_national, dangers) catch null;
            cell.low_accuracy = scene.buildLowAccuracy(p.allocator(), &cell) catch null;
            if (portrayal) |base| line_cuts = scene.shared_edges.build(p.allocator(), &cell, .{ .base = base, .plain = portrayal_plain, .dangers = dangers, .geo = geo, .ranks = point_ranks }) catch null;
        }
        // M_COVR coverage + scale for per-cell quilting (allocate into the cell's own
        // arena before the move, so it outlives with the backend).
        const coverage = cell.mcovrCoverage(cell.arena.allocator());
        const scamins = bake_enc.collectScamins(cell.arena.allocator(), &cell) catch &.{};
        const cscl = cell.params.cscl;
        // Sector-figure reach (exact, from the portrayal streams): buildTileMap
        // addresses the neighbouring tiles the cell's light legs/arcs cross.
        const lr = scene.collectLightReach(&cell, portrayal);
        const signs = scene.collectSigns(cell.arena.allocator(), gpa, &cell, geo, portrayal) catch &.{};
        if (!c.canEnd(src.name, cscl, b, cover, lr)) {
            if (pa) |p| {
                p.deinit();
                gpa.destroy(p);
            }
            return cell.deinit();
        }
        c.outs[i] = .{ .cell = cell, .portrayal = portrayal, .portrayal_plain = portrayal_plain, .portrayal_simplified = portrayal_simplified, .portrayal_lights = portrayal_lights, .dangers = dangers, .line_cuts = line_cuts, .portrayal_national = portrayal_national, .geo = geo, .geo_world = geo_world, .feat_bbox = feat_bbox, .parsed = parsed, .bounds = b, .cscl = cscl, .coverage = coverage, .scamins = scamins, .light_bbox = lr.bbox, .light_range_m = lr.range_m, .signs = signs };
        c.arenas[i] = pa;
    }
};

/// Bake an ENC_ROOT (the same cells as `openCharts`) into ONE PMTiles archive,
/// zoom-banded per cell by compilation scale. Returns the archive bytes (free
/// with `freeBytes`), or null if nothing was covered. Streams band-by-band
/// (finest → coarsest, best-band dedup + the scamin-aware band handoff), holding
/// at most two adjacent bands' parsed cells at a time (a band's cells ride into
/// the next-coarser pass for its deferred floor tiles), not the whole catalogue.
/// `progress` (nullable) fires during the load+portray phase (stage 0) and the
/// tile-bake phase (stage 1). The caller owns the input bytes for the call.
pub fn bakeArchive(
    cells_in: []const ChartInput,
    rules_dir: ?[]const u8,
    minzoom: u8,
    maxzoom: u8,
    fmt: scene.TileFormat,
    pick_attrs: bool,
    progress: Progress,
    user: ?*anyopaque,
    coverage_json: ?[]const u8,
) !?[]u8 {
    const memory = heap.Watch.start();
    return wholeBake(memory, bakeArchiveOpts(cells_in, rules_dir, minzoom, maxzoom, fmt, pick_attrs, false, progress, user, .{ .coverage = coverage_json }));
}

/// What the bake of one chart writes about it in the metadata of the archive.
const Sidecar = struct {
    coverage: ?[]const u8 = null,
    source: ?[]const u8 = null,
    /// The producer withdrew the chart. Its archive is written also when it has no
    /// tile, so that it takes the place of the archive of an earlier bake.
    cancelled: bool = false,
    /// The one chart, parsed already. The bake takes it and leaves null.
    opened: ?*?source.Opened = null,
    /// How far the bake of the one chart goes. An archive with no tiles has the rest.
    until: union(enum) {
        tiles,
        /// Only what the metadata has, but not the list of the signs. The rules run for
        /// the lights alone, as their legs reach over the edge of the chart.
        outline,
        /// The chart, ready for its tiles, goes here.
        ready: *?live_tiles.Ready,
    } = .tiles,
};

// bakeArchive with the feature links (BakeOptions.feature_links).
fn bakeArchiveOpts(
    cells_in: []const ChartInput,
    rules_dir: ?[]const u8,
    minzoom: u8,
    maxzoom: u8,
    fmt: scene.TileFormat,
    pick_attrs: bool,
    feature_links: bool,
    progress: Progress,
    user: ?*anyopaque,
    // A single-cell composite bake passes that cell's coverage object (from
    // `scene.coverage.encodeJson`) and the report of its open to embed in the
    // archive metadata; multi-cell bakes pass neither.
    side: Sidecar,
) !?[]u8 {
    const dir = resolveRulesDir(rules_dir);

    var band_idx: [bake_enc.bands_fine_to_coarse.len]std.ArrayList(usize) = undefined;
    for (&band_idx) |*bi| bi.* = std.ArrayList(usize).empty;
    defer for (&band_idx) |*bi| bi.deinit(gpa);
    // Per-cell band + peek bbox: the bbox feeds the fill-down gate (a finer band
    // fills below its window only where no strictly-coarser band's footprint
    // covers). An empty bbox (no geometry) can't cover anything, so it never gates.
    const cbands = gpa.alloc(bake_enc.Band, cells_in.len) catch return error.BakeFailed;
    defer gpa.free(cbands);
    const cbboxes = gpa.alloc([4]f64, cells_in.len) catch return error.BakeFailed;
    defer gpa.free(cbboxes);
    for (cells_in, 0..) |in, i| {
        const m = openedMeta(side.opened, in) orelse peekMeta(in.base);
        const band = bake_enc.bandOf(if (m) |mm| mm.cscl else 0);
        cbands[i] = band;
        cbboxes[i] = if (m) |mm| (mm.bounds orelse .{ 1e9, 1e9, -1e9, -1e9 }) else .{ 1e9, 1e9, -1e9, -1e9 };
        band_idx[@backingInt(band)].append(gpa, i) catch return error.BakeFailed;
    }

    try catalogue.warmUp();
    portray.setQuiet(true);
    // Stream tiles into a StreamWriter (gzip+dedup, no raw-tile retention); the C
    // ABI returns bytes, so serialize the whole archive at the end.
    var sw = pmtiles.StreamWriter.init(gpa);
    defer sw.deinit();
    var baker = bake_enc.Baker.init(gpa, minzoom, maxzoom, .{ .ctx = &sw, .func = streamSink });
    baker.format = fmt;
    baker.pick_attrs = pick_attrs;
    baker.feature_links = feature_links;
    defer baker.deinit();

    // Distinct SCAMIN denominators across all cells -> published in the archive
    // metadata so the client builds one native-minzoom bucket per value at load
    // (host-canonical-backend.md §2). Collected from the parsed cells (the source
    // of truth) while they're alive, before each band frees them.
    var scamin_set = std.AutoHashMap(u32, void).init(gpa);
    defer scamin_set.deinit();
    // The label languages every cell in the bake states, for the archive's
    // "languages" key. A host reads them to offer the mariner what the chart
    // holds.
    var langs = std.ArrayList([]const u8).empty;
    defer {
        for (langs.items) |l| gpa.free(l);
        langs.deinit(gpa);
    }

    // The coarsest populated band gets .extend_min (fill down to minzoom — the
    // live tileRefs coarsest-band fallback); every other populated band defers its
    // floor into the next-coarser pass (.defer_down, the band handoff).
    var coarsest_pop: ?bake_enc.Band = null;
    for (bake_enc.bands_fine_to_coarse) |band| {
        if (band_idx[@backingInt(band)].items.len > 0) coarsest_pop = band;
    }
    // Band label (host §3): count the passes that actually bake — a band with no
    // cells still runs when the next-finer band deferred its floor tiles into it.
    var band_count: u8 = 0;
    {
        var carry_n: usize = 0;
        for (bake_enc.bands_fine_to_coarse) |band| {
            const own_n = band_idx[@backingInt(band)].items.len;
            const floor: bake_enc.FloorMode = if (coarsest_pop == band) .extend_min else .defer_down;
            if (bake_enc.passHasWork(band, minzoom, maxzoom, own_n, carry_n, floor)) band_count += 1;
            carry_n = if (own_n > 0 and floor == .defer_down and bake_enc.floorDeferred(band, minzoom, maxzoom)) own_n else 0;
        }
    }
    baker.band_count = band_count;

    // Band-handoff carry: the previous (finer) band's parsed backends + portrayal
    // arenas, kept alive through this pass so its deferred floor tiles bake with
    // both bands' cells. Peak memory: two adjacent bands.
    var carry_backs = std.ArrayList(bake_enc.Backend).empty;
    var carry_arenas = std.ArrayList(?*std.heap.ArenaAllocator).empty;
    defer {
        for (carry_backs.items) |*be| be.cell.deinit();
        for (carry_arenas.items) |pa| if (pa) |p| {
            p.deinit();
            gpa.destroy(p);
        };
        carry_backs.deinit(gpa);
        carry_arenas.deinit(gpa);
    }

    var loaded: usize = 0;
    var band_ord: u8 = 0;
    // Union sector-figure reach across the baked cells — published as the
    // archive's "light_reach" metadata so the compositor widens its tile
    // addressing by the same ring the baker did (null = no figures anywhere).
    var lr_union: ?[4]f64 = null;
    var lr_range_m: f64 = 0;
    // The areas with a sign, of each baked cell.
    var signs_arena = std.heap.ArenaAllocator.init(gpa);
    defer signs_arena.deinit();
    var signs = std.ArrayList(cell_coverage.signs.AreaSign).empty;
    for (bake_enc.bands_fine_to_coarse) |band| {
        const idxs = band_idx[@backingInt(band)].items;
        const floor: bake_enc.FloorMode = if (coarsest_pop == band) .extend_min else .defer_down;
        // Whether this band's cells must outlive their own pass (floor deferred
        // into the next one). A no-work pass can still defer (fully-clamped range).
        const deferred = idxs.len > 0 and floor == .defer_down and bake_enc.floorDeferred(band, minzoom, maxzoom);
        const has_work = bake_enc.passHasWork(band, minzoom, maxzoom, idxs.len, carry_backs.items.len, floor);
        if (!has_work and !deferred) {
            // Nothing bakes here and nothing rides on: drop a consumed-less carry.
            for (carry_backs.items) |*be| be.cell.deinit();
            for (carry_arenas.items) |pa| if (pa) |p| {
                p.deinit();
                gpa.destroy(p);
            };
            carry_backs.clearRetainingCapacity();
            carry_arenas.clearRetainingCapacity();
            continue;
        }
        if (has_work) {
            baker.band_index = band_ord;
            band_ord += 1;
        }

        // Parse + portray this band's own cells (also when the pass itself bakes
        // nothing but defers them — the next-coarser pass consumes them as carry).
        var sources = std.ArrayList(BakeSource).empty;
        defer {
            for (sources.items) |s| gpa.free(s.updates);
            sources.deinit(gpa);
        }
        try sources.ensureTotalCapacity(gpa, idxs.len);
        for (idxs) |i| {
            const in = cells_in[i];
            const ups = try gpa.dupe([]const u8, in.updates);
            sources.appendAssumeCapacity(.{ .base = in.base, .updates = ups, .name = in.name, .opened = side.opened });
        }

        const outs = try gpa.alloc(?bake_enc.Backend, sources.items.len);
        defer gpa.free(outs);
        @memset(outs, null);
        const pas = try gpa.alloc(?*std.heap.ArenaAllocator, sources.items.len);
        defer gpa.free(pas);
        @memset(pas, null);
        const rule_errors = try gpa.alloc(?anyerror, sources.items.len);
        defer gpa.free(rule_errors);
        @memset(rule_errors, null);
        var bw = BakeWork{ .sources = sources.items, .outs = outs, .rule_errors = rule_errors, .arenas = pas, .rules_dir = dir, .build_geo = bake_enc.cacheGeoForBand(band), .minzoom = minzoom, .maxzoom = maxzoom, .outline = side.until == .outline };
        var backs = std.ArrayList(bake_enc.Backend).empty;
        var band_arenas = std.ArrayList(?*std.heap.ArenaAllocator).empty;
        // The charts of this band are free after an error too, until they are the carry
        // of the next one.
        defer {
            for (backs.items) |*be| be.cell.deinit();
            for (band_arenas.items) |pa| if (pa) |p| {
                p.deinit();
                gpa.destroy(p);
            };
            backs.deinit(gpa);
            band_arenas.deinit(gpa);
        }
        try backs.ensureTotalCapacity(gpa, outs.len);
        try band_arenas.ensureTotalCapacity(gpa, outs.len);
        bake_enc.parallelFor(gpa, sources.items.len, &bw, BakeWork.run);
        // Count the cells that produced a backend. `idxs.len` counted the ones
        // attempted, so progress reached the total whether they loaded or not.
        for (outs, idxs, rule_errors) |o, ci, failure| {
            if (failure != null) continue;
            if (o != null) {
                loaded += 1;
            } else {
                // The bake keeps going. This line is the report: a cell absent
                // from the archive with no word for it reads as empty ocean.
                // A chart that is only a cancellation has nothing to parse.
                if (!side.cancelled) note("CHART LOST {s}: parse produced no cell\n", .{cells_in[ci].name});
            }
        }
        if (progress) |cb| if (has_work) cb(user, 0, loaded, cells_in.len, band_ord - 1, band_count, @tagName(band).ptr);

        for (outs, pas) |o, pa| if (o) |be| {
            backs.appendAssumeCapacity(be);
            band_arenas.appendAssumeCapacity(pa);
        };
        // Take ownership of every successful chart before returning an error.
        // A partial archive would silently lose the chart that failed a rule.
        for (rule_errors, idxs) |failure, ci| if (failure) |e| {
            note("Portrayal failed for {s}: {s}\n", .{ cells_in[ci].name, @errorName(e) });
            return e;
        };
        for (backs.items) |be| {
            for (be.cell.features) |f| {
                // A SCAMIN past u32 comes from a malformed cell and is left out.
                if (scene.featureScamin(f)) |sc| if (s57.numcast.intCast(u32, sc)) |v| scamin_set.put(v, {}) catch {};
            }
            // The cell's overscale gate denominator joins the ladder: the client
            // needs a crossing at the exact emitted `oscl` value (spec §5), so
            // the hatch flips exactly at the X2 boundary.
            if (be.cscl > 0) {
                const q = bake_enc.overscaleGateDenom(be.cscl);
                if (q > 0) scamin_set.put(@intCast(q), {}) catch {};
            }
            for (be.portrayal_national) |p| {
                var seen = false;
                for (langs.items) |l| {
                    if (std.mem.eql(u8, l, p.lang)) seen = true;
                }
                if (seen) continue;
                const owned = gpa.dupe(u8, p.lang) catch continue;
                langs.append(gpa, owned) catch gpa.free(owned);
            }
            // The memory of a cell goes with its band, so the list takes copies.
            for (be.signs) |s| {
                const sa = signs_arena.allocator();
                const rings = try sa.alloc([]const [2]i32, s.rings.len);
                for (s.rings, rings) |r, *q| q.* = try sa.dupe([2]i32, r);
                try signs.append(sa, .{ .object = s.object, .at = s.at, .rings = rings, .line = s.line });
            }
            // Fold the sector-figure reach for the archive's "light_reach" key
            // (union bbox, max ground leg) while the backends are alive.
            if (be.light_bbox) |lb| {
                if (lr_union) |*u| {
                    u[0] = @min(u[0], lb[0]);
                    u[1] = @min(u[1], lb[1]);
                    u[2] = @max(u[2], lb[2]);
                    u[3] = @max(u[3], lb[3]);
                } else lr_union = lb;
                lr_range_m = @max(lr_range_m, be.light_range_m);
            }
        }
        if (side.until != .tiles) {
            if (backs.items.len == 0 and side.cancelled) continue;
            if (backs.items.len != 1) return null;
            baker.union_b = backs.items[0].bounds;
            switch (side.until) {
                .ready => |out| out.* = .{ .chart = backs.pop().?, .arena = band_arenas.pop().? },
                else => {},
            }
            continue;
        }
        if (has_work) {
            // Own cells first, then the finer band's carry (bakeBand own_len split).
            var all = std.ArrayList(bake_enc.Backend).empty;
            defer all.deinit(gpa);
            try all.appendSlice(gpa, backs.items);
            try all.appendSlice(gpa, carry_backs.items);
            // A band that failed ends the bake: its zooms would read as empty water.
            try baker.bakeBand(band, all.items, backs.items.len, floor, null, progress, user);
        }
        // Fill-down: this band fills its below-window zooms where it is the
        // coarsest band covering the ground (no strictly-coarser band's footprint
        // overlaps) — the district-pack empty-low-zoom hole that extend_min (the
        // single globally-coarsest band) can't reach. Mirrors the live tileRefs
        // fallbackBand; only cells a coarser band doesn't blanket participate.
        if (floor == .defer_down and backs.items.len > 0 and bake_enc.fillDownZooms(band, minzoom, maxzoom) != null) {
            var coarser = std.ArrayList(bake_enc.CoarserBox).empty;
            defer coarser.deinit(gpa);
            for (cbands, cbboxes) |cb, bx| {
                if (@backingInt(cb) > @backingInt(band)) // strictly coarser
                    coarser.append(gpa, .{ .bbox = bx, .max_z = bake_enc.bandZooms(cb).max }) catch {};
            }
            var fd = std.ArrayList(bake_enc.Backend).empty;
            defer fd.deinit(gpa);
            for (backs.items) |be| {
                if (!bake_enc.coveredByCoarser(be.bounds, coarser.items)) fd.append(gpa, be) catch {};
            }
            if (fd.items.len > 0) try baker.bakeFillDown(band, fd.items, coarser.items, progress, user);
        }
        // The carry block's ride ends here; the own block becomes the NEXT pass's
        // carry (deferred) or is freed with it.
        for (carry_backs.items) |*be| be.cell.deinit();
        for (carry_arenas.items) |pa| if (pa) |p| {
            p.deinit();
            gpa.destroy(p);
        };
        carry_backs.clearRetainingCapacity();
        carry_arenas.clearRetainingCapacity();
        if (deferred) {
            try carry_backs.ensureUnusedCapacity(gpa, backs.items.len);
            try carry_arenas.ensureUnusedCapacity(gpa, band_arenas.items.len);
            carry_backs.appendSliceAssumeCapacity(backs.items);
            carry_arenas.appendSliceAssumeCapacity(band_arenas.items);
            backs.clearRetainingCapacity();
            band_arenas.clearRetainingCapacity();
        }
    }

    const bare = side.cancelled or side.until != .tiles;
    if (sw.num_addressed == 0 and !bare) return null;
    const no_ground = sw.num_addressed == 0 and (side.until == .tiles or baker.union_b[0] > baker.union_b[2]);
    var ub = if (no_ground) [4]f64{ 0, 0, 0, 0 } else baker.unionBounds();
    if (ub[0] >= 180) for ([_]usize{ 0, 2 }) |i| {
        ub[i] -= 360; // a chart just east of the 180th meridian (BakeWork.run)
    };
    var scamin_vals = std.ArrayList(u32).empty;
    defer scamin_vals.deinit(gpa);
    {
        var it = scamin_set.keyIterator();
        while (it.next()) |k| try scamin_vals.append(gpa, k.*);
        std.mem.sort(u32, scamin_vals.items, {}, std.sort.asc(u32));
    }
    std.mem.sort([]const u8, langs.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    var light_reach_json: ?[]const u8 = null;
    defer if (light_reach_json) |lj| gpa.free(lj);
    if (lr_union) |u| light_reach_json = scene.coverage.encodeLightReachJson(gpa, .{ .bbox = u, .range_m = lr_range_m }) catch null;
    var signs_at: ?[2]u64 = null;
    if (signs.items.len > 0) {
        const bytes = try cell_coverage.signs.encode(gpa, signs.items);
        defer gpa.free(bytes);
        signs_at = try sw.addBlock(bytes);
    }
    const meta = try scene.metadataJson(gpa, scamin_vals.items, langs.items, side.coverage, light_reach_json, signs_at, side.source);
    defer gpa.free(meta);
    return try sw.finishBytes(.{
        .metadata_json = meta,
        .without_tiles = bare,
        .min_lon_e7 = @intFromFloat(@round(ub[0] * 1e7)),
        .min_lat_e7 = @intFromFloat(@round(ub[1] * 1e7)),
        .max_lon_e7 = @intFromFloat(@round(ub[2] * 1e7)),
        .max_lat_e7 = @intFromFloat(@round(ub[3] * 1e7)),
        .tile_type = if (fmt == .mlt) .mlt else .mvt,
    });
}

// Tile sink: feed each streamed tile into the StreamWriter. The Baker already
// gzipped the tile in its parallel gen worker (bake_enc gzipTile), so `comp` is
// ALREADY compressed — use addCompressed (verbatim), NOT add (which would gzip a
// second time, double-gzipping every tile). MVT survives that (maplibre auto-
// inflates a gzip-magic body) but an MLT tile does not: the client strips one
// gzip layer and hands the MLT decoder still-gzipped bytes ("Unable to parse the
// tile"). The bundle.zig sink already does this correctly; this path had drifted.
// The Baker frees the buffer after this returns, so addCompressed copies it.
fn streamSink(ctx: ?*anyopaque, z: u8, x: u32, y: u32, comp: []const u8) anyerror!void {
    const sw: *pmtiles.StreamWriter = @ptrCast(@alignCast(ctx.?));
    try sw.addCompressed(z, x, y, comp);
}

// ---- the inventory ----------------------------------------------------------
//
// What a path holds. An extension shortlists the files to open, and the file
// states what it is. See tile57_inventory_open in include/tile57.h.

pub const FileKind = enum(u8) { other = 0, source = 1, update = 2, baked = 3, raster = 4 };

pub const Standard = enum(u8) { none = 0, s57 = 1, s101 = 2 };

/// One file the inventory looked at. Every string lives in the inventory's
/// arena. A field the file does not state is empty.
pub const InventoryRow = struct {
    path: [:0]const u8,
    bytes: u64 = 0,
    kind: FileKind = .other,
    standard: Standard = .none,
    name: [:0]const u8 = "",
    edition: [:0]const u8 = "",
    update: [:0]const u8 = "",
    issue_date: [:0]const u8 = "",
    agency: u16 = 0,
    scale: i32 = 0,
    bounds: ?[4]f64 = null,
    reason: [:0]const u8 = "",
    /// See `Chart.isOutdated`.
    outdated: bool = false,
    /// See `Chart.isIncomplete`.
    incomplete: bool = false,
};

pub const Inventory = struct {
    arena: std.heap.ArenaAllocator,
    rows: []InventoryRow,

    pub fn deinit(self: *Inventory) void {
        self.arena.deinit();
        gpa.destroy(self);
    }
};

/// True when a name could be a chart file. The three digit extensions are the
/// S-57 and S-101 dataset numbering, where .000 is the base and .001 up are its
/// updates.
fn shortlisted(basename: []const u8) bool {
    const dot = std.mem.lastIndexOfScalar(u8, basename, '.') orelse return false;
    const ext = basename[dot + 1 ..];
    for ([_][]const u8{ "pmtiles", "mbtiles", "kap", "bsb" }) |e| {
        if (std.ascii.eqlIgnoreCase(ext, e)) return true;
    }
    if (ext.len != 3) return false;
    for (ext) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

/// The three digit dataset number, or null when the extension is not one.
fn datasetNumber(basename: []const u8) ?u16 {
    const dot = std.mem.lastIndexOfScalar(u8, basename, '.') orelse return null;
    const ext = basename[dot + 1 ..];
    if (ext.len != 3) return null;
    return std.fmt.parseInt(u16, ext, 10) catch null;
}

fn dupeZ(a: std.mem.Allocator, s: []const u8) [:0]const u8 {
    return a.dupeSentinel(u8, s, 0) catch "";
}

/// What the bytes of a dataset say, in `row`. `number` is the number of its extension.
fn datasetRow(a: std.mem.Allocator, raw: []const u8, number: u16, row: *InventoryRow) void {
    // A dataset states its own name in DSID. No name means the file is
    // not one, whatever its extension suggested.
    const info = peekAnyInfo(a, raw) orelse s57.CellInfo{};
    if (info.name.len == 0) {
        row.reason = dupeZ(a, "not a chart dataset");
        return;
    }
    row.standard = if (s101.dataset.detect(raw)) .s101 else .s57;
    row.kind = if (number == 0) .source else .update;
    row.name = dupeZ(a, info.name);
    row.edition = dupeZ(a, info.edition);
    row.update = dupeZ(a, info.update);
    row.issue_date = dupeZ(a, info.issue_date);
    row.agency = info.agency;
    row.scale = info.scale;
    row.bounds = info.bounds;
}

/// Read one shortlisted file and say what it is.
fn inventoryRow(a: std.mem.Allocator, io: std.Io, path: []const u8) InventoryRow {
    const basename = std.fs.path.basename(path);
    var row: InventoryRow = .{ .path = dupeZ(a, path), .bytes = fileBytes(io, path) };

    if (datasetNumber(basename)) |number| {
        const raw = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(MAX_CELL_BYTES)) catch {
            row.reason = dupeZ(a, "the file could not be read");
            return row;
        };
        defer gpa.free(raw);
        datasetRow(a, raw, number, &row);
        return row;
    }

    const zpath = a.dupeSentinel(u8, path, 0) catch {
        row.reason = dupeZ(a, "out of memory");
        return row;
    };
    if (std.ascii.eqlIgnoreCase(std.fs.path.extension(basename), ".pmtiles")) {
        const c = openPmtilesPath(io, path) catch |e| {
            row.reason = dupeZ(a, @errorName(e));
            return row;
        };
        defer c.deinit();
        // A baked archive has no dataset name inside it. The bake writes the
        // chart name as the archive stem, so the stem here is this engine's
        // own output naming.
        const ext = std.fs.path.extension(basename);
        row.name = dupeZ(a, basename[0 .. basename.len - ext.len]);
        // Its tiles say whether it holds pictures. tile_type cannot: MLT is 2,
        // and 2 is PNG in the PMTiles header.
        row.kind = switch (c.tileType()) {
            .png, .jpeg, .webp, .avif => .raster,
            else => .baked,
        };
        row.scale = c.nativeScale();
        row.outdated = c.isOutdated();
        row.incomplete = c.isIncomplete();
        row.bounds = c.bounds();
        return row;
    }

    // .mbtiles, .kap and .bsb: the reader's own text names the cause when one
    // will not open.
    var msg: raster_pkg.ErrMsg = .{};
    var rc = raster_pkg.RasterChart.open(io, gpa, zpath, &msg) catch |e| {
        row.reason = dupeZ(a, if (msg.len > 0) msg.slice() else @errorName(e));
        return row;
    };
    defer rc.close();
    const ri = rc.getInfo();
    row.kind = .raster;
    row.scale = std.math.cast(i32, ri.scale) orelse 0;
    if (ri.bounds_declared) row.bounds = .{ ri.west, ri.south, ri.east, ri.north };
    return row;
}

/// Report the files under `path` that look like charts. One file, or a
/// directory walked to the bottom. See tile57.h.
pub fn inventoryOpen(io: std.Io, path: []const u8) !*Inventory {
    const inv = try gpa.create(Inventory);
    errdefer gpa.destroy(inv);
    inv.* = .{ .arena = std.heap.ArenaAllocator.init(gpa), .rows = &.{} };
    errdefer inv.arena.deinit();
    const a = inv.arena.allocator();

    if (!isDirIo(io, path)) {
        if (!shortlisted(std.fs.path.basename(path))) return inv;
        inv.rows = try a.alloc(InventoryRow, 1);
        inv.rows[0] = inventoryRow(a, io, path);
        return inv;
    }

    var paths = std.ArrayList([]const u8).empty;
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch return error.NotFound;
    defer dir.close(io);
    var walker = try dir.walk(a);
    defer walker.deinit();
    while (walker.next(io) catch null) |entry| {
        if (entry.kind != .file) continue;
        if (!shortlisted(entry.basename)) continue;
        try paths.append(a, std.fs.path.join(a, &.{ path, entry.path }) catch continue);
    }
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    inv.rows = try a.alloc(InventoryRow, paths.items.len);
    var ctx: InventoryCtx = .{ .a = a, .io = io, .paths = paths.items, .rows = inv.rows };
    ctx.runAll(MAX_INVENTORY_WORKERS);
    return inv;
}

/// The rows of the datasets in an open ZIP, as `inventoryOpen` gives them for a folder.
/// The path of a row is the name of its entry. The ZIP can close before the inventory.
/// When another ZIP comes to the path, the rows are those of the new one.
pub fn inventoryOfZip(set: *ZipSet) !*Inventory {
    const inv = try gpa.create(Inventory);
    errdefer gpa.destroy(inv);
    inv.* = .{ .arena = std.heap.ArenaAllocator.init(gpa), .rows = &.{} };
    errdefer inv.arena.deinit();
    inv.rows = try zipRows(inv.arena.allocator(), set.io, &set.arc);
    if (try set.arc.changed(set.io)) {
        var arc = try zipsrc.Archive.open(gpa, set.io, set.arc.path);
        defer arc.deinit();
        _ = inv.arena.reset(.free_all);
        inv.rows = try zipRows(inv.arena.allocator(), set.io, &arc);
    }
    return inv;
}

fn zipRows(a: std.mem.Allocator, io: std.Io, arc: *const zipsrc.Archive) ![]InventoryRow {
    var names = std.ArrayList([]const u8).empty;
    defer names.deinit(gpa);
    for (arc.entries) |e| {
        if (datasetNumber(std.fs.path.basename(e.name)) != null) try names.append(gpa, e.name);
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    const rows = try a.alloc(InventoryRow, names.items.len);
    var ctx: InventoryCtx = .{ .a = a, .io = io, .paths = names.items, .rows = rows, .zip = arc };
    ctx.runAll(MAX_ZIP_WORKERS);
    return rows;
}

fn zipRow(a: std.mem.Allocator, io: std.Io, arc: *const zipsrc.Archive, name: []const u8) InventoryRow {
    const i = arc.find(name).?;
    var row: InventoryRow = .{ .path = dupeZ(a, name), .bytes = arc.entries[i].uncompressed_size };
    const raw = arc.readAlloc(gpa, io, i, MAX_CELL_BYTES) catch |e| {
        row.reason = dupeZ(a, @errorName(e));
        return row;
    };
    defer gpa.free(raw);
    datasetRow(a, raw, datasetNumber(std.fs.path.basename(name)).?, &row);
    return row;
}

/// The most threads that read files for one inventory. Each one holds a whole
/// dataset in memory, so this limits the memory too.
const MAX_INVENTORY_WORKERS = 8;

/// The same for a ZIP, where a small file can hold large entries: at most 1 GB.
const MAX_ZIP_WORKERS = 4;

const InventoryCtx = struct {
    next: std.atomic.Value(usize) = .init(0),
    a: std.mem.Allocator,
    io: std.Io,
    paths: []const []const u8,
    rows: []InventoryRow,
    /// Set when the paths are entries of a ZIP.
    zip: ?*const zipsrc.Archive = null,

    fn run(ctx: *InventoryCtx) void {
        while (true) {
            const i = ctx.next.fetchAdd(1, .monotonic);
            if (i >= ctx.paths.len) return;
            ctx.rows[i] = if (ctx.zip) |z| zipRow(ctx.a, ctx.io, z, ctx.paths[i]) else inventoryRow(ctx.a, ctx.io, ctx.paths[i]);
        }
    }

    /// Read the file of each path into the row with the same index, on all cores up to
    /// `most`. `a` is the arena of the inventory, and an arena takes calls from several
    /// threads.
    fn runAll(ctx: *InventoryCtx, most: usize) void {
        var threads: [MAX_INVENTORY_WORKERS - 1]std.Thread = undefined;
        var spawned: usize = 0;
        // A build with one thread (wasm) has no spawn.
        if (!@import("builtin").single_threaded) {
            const cpus = std.Thread.getCpuCount() catch 1;
            const want = @min(cpus, ctx.paths.len, most);
            while (spawned + 1 < want) : (spawned += 1) {
                threads[spawned] = rank.spawn(.{}, InventoryCtx.run, .{ctx}) catch break;
            }
        }
        ctx.run();
        for (threads[0..spawned]) |t| t.join();
    }
};

fn fileBytes(io: std.Io, path: []const u8) u64 {
    var f = std.Io.Dir.cwd().openFile(io, path, .{}) catch return 0;
    defer f.close(io);
    const st = f.stat(io) catch return 0;
    return st.size;
}

test "a bake with too little memory is an error, and never a chart with a hole" {
    const testchart = @import("s101").testchart;
    const a = std.testing.allocator;
    const base = try testchart.s57Base(a, .{ .stem = "TS5MEMRY" }, true);
    defer a.free(base);
    // The update adds a danger. It is lost first when nobody looks at an error.
    const update = try testchart.s57Update(a, .{ .stem = "TS5MEMRY", .update = 1 }, .adds);
    defer a.free(update);
    const files: CellFiles = .{ .name = "TS5MEMRY.000", .base = base, .updates = &.{.{ .name = "TS5MEMRY.001", .bytes = update, .number = 1 }} };

    const whole = (try bakeCellFiles(&files, files.name, null)).?;
    defer freeBytes(whole);
    const T = heap.Test;
    defer T.fails.store(std.math.maxInt(usize), .monotonic);
    var lacks: usize = 0;
    var n: usize = 0;
    while (true) : (n += 1) {
        const live = T.live.load(.monotonic);
        const start = T.count.load(.monotonic);
        T.fails.store(start + n, .monotonic);
        const out = bakeCellFiles(&files, files.name, null) catch |e| {
            try std.testing.expectEqual(error.OutOfMemory, e);
            try std.testing.expectEqual(live, T.live.load(.monotonic));
            lacks += 1;
            continue;
        };
        defer freeBytes(out.?);
        // Only the run with no failure gives a chart.
        try std.testing.expectEqualSlices(u8, whole, out.?);
        if (T.count.load(.monotonic) <= start + n) break;
    }
    try std.testing.expect(lacks > 100);
}

test "a view with too little memory is an error, and the next one is whole" {
    const testchart = @import("s101").testchart;
    const a = std.testing.allocator;
    const base = try testchart.s57Base(a, .{ .stem = "TS5VIEWS" }, true);
    defer a.free(base);
    const files: CellFiles = .{ .name = "TS5VIEWS.000", .base = base, .updates = &.{} };
    const bytes = (try bakeCellFiles(&files, files.name, null)).?;
    defer freeBytes(bytes);

    const View = struct {
        seen: usize = 0,

        fn feature(ctx: ?*anyopaque, _: [*]const u8, _: usize, _: [*]const u8, _: usize, _: [*]const u8, _: usize) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.seen += 1;
        }

        /// The picture and the objects in its middle, of a chart that is new each time.
        fn of(archive: []const u8) !struct { []u8, usize } {
            const src = try Chart.openBytes(archive, .pmtiles, null);
            defer src.deinit();
            const cov = src.decodedCoverage() orelse return error.NoCoverage;
            const b = cov.bbox;
            const lon = @as(f64, @floatFromInt(b[0] + b[2])) / 2e7;
            const lat = @as(f64, @floatFromInt(b[1] + b[3])) / 2e7;
            var self: @This() = .{};
            const cb: render.query.QueryCb = .{ .ctx = &self, .feature = feature };
            try src.queryPoint(lon, lat, 14, null, &cb);
            var charts = [_]compose_mod.ChartArchive{.{ .reader = src.pmtilesReader().?, .cov = cov }};
            const lib = (try compose_mod.ComposeSource.open(gpa, &charts, null)).?;
            defer lib.deinit();
            try composeQueryPoint(lib, lon, lat, 14, null, &cb);
            const settings: render.resolve.Settings = .{};
            return .{ try renderComposeView(lib, lon, lat, 14, 120, 90, .day, &settings, .png, null), self.seen };
        }
    };
    const good = try View.of(bytes);
    defer freeBytes(good[0]);
    try std.testing.expect(good[1] > 1);

    const T = heap.Test;
    defer T.fails.store(std.math.maxInt(usize), .monotonic);
    var lacks: usize = 0;
    var n: usize = 0;
    while (true) : (n += 1) {
        const live = T.live.load(.monotonic);
        const start = T.count.load(.monotonic);
        T.fails.store(start + n, .monotonic);
        const got = View.of(bytes) catch |e| {
            try std.testing.expectEqual(error.OutOfMemory, e);
            try std.testing.expectEqual(live, T.live.load(.monotonic));
            lacks += 1;
            continue;
        };
        defer freeBytes(got[0]);
        // Some steps find another way, and their answer is the same.
        try std.testing.expectEqualSlices(u8, good[0], got[0]);
        try std.testing.expectEqual(good[1], got[1]);
        if (T.count.load(.monotonic) <= start + n) break;
    }
    try std.testing.expect(lacks > 30);
}

test "the shortlist opens what could be a chart and skips the rest" {
    // The dataset numbering, both standards.
    try std.testing.expect(shortlisted("US5MD1MC.000"));
    try std.testing.expect(shortlisted("101AA00DS0001.000"));
    try std.testing.expect(shortlisted("10100AA_X01SW.000"));
    try std.testing.expect(shortlisted("US5MD1MC.001"));
    // The stem is not part of the test. The shortlist accepts any stem and
    // the file states what it is.
    try std.testing.expect(shortlisted("CATALOG.031"));
    try std.testing.expect(shortlisted("anything at all.000"));
    // The other chart files.
    try std.testing.expect(shortlisted("US5MD1MC.pmtiles"));
    try std.testing.expect(shortlisted("ncds_08.mbtiles"));
    try std.testing.expect(shortlisted("11013_1.KAP"));
    // What a chart folder also holds. The S-164 sets carry 72 xml and 45 log
    // files beside 26 datasets.
    try std.testing.expect(!shortlisted("checks.log"));
    try std.testing.expect(!shortlisted("10100AA_SCAMN.xml"));
    try std.testing.expect(!shortlisted("ReadMe-V3.txt"));
    try std.testing.expect(!shortlisted("FoldersV3.pdf"));
    try std.testing.expect(!shortlisted("partition.tpart"));
    try std.testing.expect(!shortlisted("noextension"));

    try std.testing.expectEqual(@as(?u16, 0), datasetNumber("US5MD1MC.000"));
    try std.testing.expectEqual(@as(?u16, 31), datasetNumber("CATALOG.031"));
    try std.testing.expectEqual(@as(?u16, null), datasetNumber("US5MD1MC.pmtiles"));
}

test "a folder holding no chart file inventories to no rows" {
    const io = std.Io.Threaded.global_single_threaded.io();
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "checks.log", .data = "x" });
    try tmp.dir.writeFile(io, .{ .sub_path = "notes.xml", .data = "x" });
    const root = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(root);

    const inv = try inventoryOpen(io, root);
    defer inv.deinit();
    try std.testing.expectEqual(@as(usize, 0), inv.rows.len);
}

test "a shortlisted file that is not a chart says so" {
    const io = std.Io.Threaded.global_single_threaded.io();
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    // The extension is the S-57 update numbering and the file is not a
    // dataset. This is the case a name test was carrying.
    try tmp.dir.writeFile(io, .{ .sub_path = "CATALOG.031", .data = "not a dataset" });
    const root = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(root);

    const inv = try inventoryOpen(io, root);
    defer inv.deinit();
    try std.testing.expectEqual(@as(usize, 1), inv.rows.len);
    try std.testing.expectEqual(FileKind.other, inv.rows[0].kind);
    try std.testing.expectEqual(Standard.none, inv.rows[0].standard);
    try std.testing.expect(inv.rows[0].reason.len > 0);
}

test "each row of a large folder has its own file, in the order of the paths" {
    const io = std.Io.Threaded.global_single_threaded.io();
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    // More files than threads, and a size for each that no other one has.
    const count = 100;
    const text: [count]u8 = @splat('x');
    for (0..count) |i| {
        var name: [16]u8 = undefined;
        try tmp.dir.writeFile(io, .{
            .sub_path = try std.fmt.bufPrint(&name, "C{d:0>3}.000", .{count - 1 - i}),
            .data = text[0 .. count - i],
        });
    }
    const root = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(root);

    const inv = try inventoryOpen(io, root);
    defer inv.deinit();
    try std.testing.expectEqual(@as(usize, count), inv.rows.len);
    for (inv.rows, 0..) |r, i| {
        var name: [16]u8 = undefined;
        try std.testing.expectEqualStrings(try std.fmt.bufPrint(&name, "C{d:0>3}.000", .{i}), std.fs.path.basename(r.path));
        try std.testing.expectEqual(@as(u64, i + 1), r.bytes);
        try std.testing.expect(r.reason.len > 0);
    }
}

// The real cells, from the environment: T57_INV_DIR names a folder to look
// through. Skipped when it is not set, so the gate runs everywhere and a
// developer can point it at an exchange set.
test "a real folder inventories to the charts in it" {
    const dirz = std.c.getenv("T57_INV_DIR") orelse return error.SkipZigTest;
    const io = std.Io.Threaded.global_single_threaded.io();
    const inv = try inventoryOpen(io, std.mem.span(dirz));
    defer inv.deinit();
    try std.testing.expect(inv.rows.len > 0);
    for (inv.rows) |r| {
        try std.testing.expect(r.path.len > 0);
        if (r.kind == .source or r.kind == .update) {
            try std.testing.expect(r.standard != .none);
            try std.testing.expect(r.name.len > 0);
        }
        if (r.kind != .other) try std.testing.expectEqualStrings("", r.reason);
    }
}

test "scanLanguageArray reads the codes the bake spliced in" {
    var out = std.ArrayList([]const u8).empty;
    defer {
        for (out.items) |c| gpa.free(c);
        out.deinit(gpa);
    }
    scanLanguageArray("{\"name\":\"chartplotter\",\"languages\":[\"und\",\"zho\"],\"scamin\":[1000]}", &out);
    try std.testing.expectEqual(@as(usize, 2), out.items.len);
    try std.testing.expectEqualStrings("und", out.items[0]);
    try std.testing.expectEqualStrings("zho", out.items[1]);

    // Whitespace, and an archive that states none.
    var ws = std.ArrayList([]const u8).empty;
    defer {
        for (ws.items) |c| gpa.free(c);
        ws.deinit(gpa);
    }
    scanLanguageArray("{ \"languages\" : [ \"fin\" ] }", &ws);
    try std.testing.expectEqual(@as(usize, 1), ws.items.len);
    try std.testing.expectEqualStrings("fin", ws.items[0]);

    var none = std.ArrayList([]const u8).empty;
    defer none.deinit(gpa);
    scanLanguageArray("{\"name\":\"chartplotter\",\"scamin\":[1000]}", &none);
    try std.testing.expectEqual(@as(usize, 0), none.items.len);
    scanLanguageArray("{\"languages\":[]}", &none);
    try std.testing.expectEqual(@as(usize, 0), none.items.len);
}

test "the tiles of a pick are at most four, also when its reach is wider than a tile" {
    const ext: f64 = @floatFromInt(tile.EXTENT);
    var slots: [4]Chart.QueryTile = undefined;
    // The reach at 1 px, at 8 px, and in a view far below the first level.
    for ([_]f64{ 64, 512, ext / 2, ext, 100 * ext, std.math.inf(f64) }) |reach| {
        for ([_]f64{ 0, 1, 100, ext / 2 - 1, ext / 2, ext / 2 + 1, ext - 1, ext }) |x| {
            for ([_]f64{ 0, 100, ext / 2, ext - 1, ext }) |y| {
                const tiles = Chart.pickQueryTiles(x, y, 5, 5, 9, reach, &slots);
                // A build for speed does not see the end of the slots.
                try std.testing.expect(tiles.len <= slots.len);
                try std.testing.expectEqual(@as(u32, 5), tiles[0].tx);
                // Each tile is one of the nine around the point, once, and it
                // has the point in its own units.
                for (tiles, 0..) |t, i| {
                    try std.testing.expectEqual(x, t.qx + (@as(f64, @floatFromInt(t.tx)) - 5) * ext);
                    try std.testing.expectEqual(y, t.qy + (@as(f64, @floatFromInt(t.ty)) - 5) * ext);
                    for (tiles[0..i]) |o| try std.testing.expect(o.tx != t.tx or o.ty != t.ty);
                }
            }
        }
    }
    // Near a corner the tiles there come too.
    try std.testing.expectEqual(@as(usize, 4), Chart.pickQueryTiles(10, 10, 5, 5, 9, 64, &slots).len);
    try std.testing.expectEqual(@as(usize, 1), Chart.pickQueryTiles(1000, 1000, 5, 5, 9, 64, &slots).len);
}

test "a view or query with bad coordinates gives InvalidView" {
    // A one-tile archive: an empty MVT layer at z0.
    const layers = [_]tiles_mvt.Layer{.{ .name = "areas", .features = &.{} }};
    const tile_bytes = try tiles_mvt.encode(gpa, .{ .layers = &layers });
    defer gpa.free(tile_bytes);
    var w = pmtiles.StreamWriter.init(gpa);
    defer w.deinit();
    try w.add(0, 0, 0, tile_bytes);
    const archive = try w.finishBytes(.{});
    defer gpa.free(archive);
    const c = try Chart.openBytes(archive, .pmtiles, null);
    defer c.deinit();

    const Cb = struct {
        fn feature(_: ?*anyopaque, _: [*]const u8, _: usize, _: [*]const u8, _: usize, _: [*]const u8, _: usize) callconv(.c) void {}
    };
    const cb = render.query.QueryCb{ .ctx = null, .feature = Cb.feature };
    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    for ([_][3]f64{ .{ nan, 0, 0 }, .{ 0, nan, 0 }, .{ 0, 0, nan }, .{ inf, 0, 0 }, .{ 1e300, 0, 0 }, .{ 0, 0, -inf } }) |v| {
        try std.testing.expectError(error.InvalidView, c.queryPoint(v[0], v[1], v[2], null, &cb));
        try std.testing.expectError(error.InvalidView, c.renderView(v[0], v[1], v[2], 64, 64, .day, &.{}, .png, null));
    }
    // A picture has a deepest zoom, each kind of it, and a query has none.
    const deep = tile.MAX_PICTURE_ZOOM;
    const s: render.resolve.Settings = .{};
    gpa.free(try c.renderView(0, 0, deep, 64, 64, .day, &s, .png, null));
    for ([_]f64{ deep + 0.01, 40, 99, 1e9 }) |z| {
        try std.testing.expectError(error.InvalidView, c.renderView(0, 0, z, 64, 64, .day, &s, .png, null));
        try std.testing.expectError(error.InvalidView, c.renderAscii(0, 0, z, 64, 64, .day, &s, false));
        try c.queryPoint(0, 0, z, null, &cb);
    }
    // The text of the error names the same limit.
    try std.testing.expect(std.mem.indexOf(u8, errors.describe(error.InvalidView), std.fmt.comptimePrint("picture at most {d},", .{deep})) != null);
    try std.testing.expectError(error.InvalidView, c.renderView(0, 0, 0, 0, 64, .day, &.{}, .png, null));
    try std.testing.expectError(error.InvalidView, c.renderView(0, 0, 0, 64, 1 << 20, .day, &.{}, .png, null));
    // Edge coordinates are good: lon 180, the poles, and a huge zoom clamp.
    try c.queryPoint(180, 0, 0, null, &cb);
    try c.queryPoint(-180, 90, 99, null, &cb);
    try c.queryPoint(540, -90, -5, null, &cb);
    const png = try c.renderView(180, 85, 0, 64, 64, .day, &.{}, .png, null);
    freeBytes(png);
}

/// True when pixel `i` of a view of 64 x 64 px has the color of the land by day. The
/// ground has the pattern for no data, which moves with the chart, so two views
/// have the same land and not the same picture.
fn isLand(ppm: []const u8, i: usize) bool {
    const c = (sharedColors() catch return false).get(.day, "LANDA") orelse return false;
    return std.mem.eql(u8, ppm[ppm.len - 64 * 64 * 3 ..][i * 3 ..][0..3], &.{ c.r, c.g, c.b });
}

fn landPixels(ppm: []const u8) usize {
    var n: usize = 0;
    for (0..64 * 64) |i| n += @intFromBool(isLand(ppm, i));
    return n;
}

fn expectSameLand(want: []const u8, got: []const u8) !void {
    for (0..64 * 64) |i| try std.testing.expectEqual(isLand(want, i), isLand(got, i));
}

test "a view past the deepest zoom of an archive draws the deepest tiles larger" {
    // One tile at z0: land in the west half, and nothing in the east half.
    const west = [_]tiles_mvt.Point{ .{ .x = 0, .y = 0 }, .{ .x = 2048, .y = 0 }, .{ .x = 2048, .y = 4096 }, .{ .x = 0, .y = 4096 }, .{ .x = 0, .y = 0 } };
    const layers = [_]tiles_mvt.Layer{.{ .name = "areas", .features = &.{.{
        .geom_type = .polygon,
        .parts = &.{&west},
        .properties = &.{ .{ .key = "class", .value = .{ .string = "LNDARE" } }, .{ .key = "color_token", .value = .{ .string = "LANDA" } }, .{ .key = "cat", .value = .{ .int = 0 } } },
    }} }};
    const tile_bytes = try tiles_mvt.encode(gpa, .{ .layers = &layers });
    defer gpa.free(tile_bytes);
    var w = pmtiles.StreamWriter.init(gpa);
    defer w.deinit();
    try w.add(0, 0, 0, tile_bytes);
    const archive = try w.finishBytes(.{});
    defer gpa.free(archive);
    const c = try Chart.openBytes(archive, .pmtiles, null);
    defer c.deinit();

    const at_max = try c.renderView(0, 0, 0, 64, 64, .day, &.{}, .ppm, null);
    defer freeBytes(at_max);
    const east = try c.renderView(90, 0, 0, 64, 64, .day, &.{}, .ppm, null);
    defer freeBytes(east);
    // The two views are different: the control.
    try std.testing.expectEqual(@as(usize, 32 * 64), landPixels(at_max));
    try std.testing.expectEqual(@as(usize, 0), landPixels(east));
    // The edge of the land is at longitude 0 at each zoom, so the view keeps
    // its picture. A view with no tile has the picture of the east half.
    for ([_]f64{ 1, 3, 7, 8, 12, 20, 24 }) |z| {
        const png = try c.renderView(0, 0, z, 64, 64, .day, &.{}, .ppm, null);
        defer freeBytes(png);
        try expectSameLand(at_max, png);
    }
    // One tile by itself past that zoom has nothing: its host draws the stored one larger.
    const alone = try c.renderTileGpuScene(8, 127, 127, .day, &.{}, 1);
    defer alone.deinit();
    try std.testing.expectEqual(@as(usize, 0), alone.scene.vertices.len);

    // A scene for the graphics card and a stream of calls have the same tile.
    const Fills = struct {
        n: usize = 0,
        const V = render.vector;
        fn fill(ctx: ?*anyopaque, _: *const V.CFeature, _: *const V.CWorldRings, _: V.CColor, _: c_int) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.n += 1;
        }
    };
    for ([_]f64{ 0, 1, 3, 7, 9, 12, 20 }) |z| {
        const g = try c.renderGpuScene(0, 0, z, 64, 64, .day, &.{}, 1);
        defer g.deinit();
        try std.testing.expect(g.scene.vertices.len > 0);
        for (g.scene.vertices) |v| try std.testing.expect(v.x >= 0 and v.x <= 0.5 + 1e-6);
        var fills = Fills{};
        try c.renderSurfaceView(0, 0, z, 0, 64, 64, .day, &.{}, &.{ .ctx = &fills, .fill_area = Fills.fill, .stroke_line = undefined, .draw_symbol = undefined, .draw_text = undefined });
        try std.testing.expect(fills.n > 0);
    }
}

test "a view past the deepest zoom of a library draws the deepest tiles larger" {
    // A harbor chart, and the widest one that there is.
    try deepestTilesLarger(16, 18840, 25050, 20_000);
    try deepestTilesLarger(7, 36, 48, 5_000_000);
}

/// A chart with one tile at `z`, its deepest zoom: land in the west half, and no feature in
/// the east half.
fn deepestTilesLarger(z: u8, tx: u32, ty: u32, scale: i32) !void {
    const west = [_]tiles_mvt.Point{ .{ .x = 0, .y = 0 }, .{ .x = 2048, .y = 0 }, .{ .x = 2048, .y = 4096 }, .{ .x = 0, .y = 4096 }, .{ .x = 0, .y = 0 } };
    const layers = [_]tiles_mvt.Layer{.{ .name = "areas", .features = &.{.{
        .geom_type = .polygon,
        .parts = &.{&west},
        .properties = &.{ .{ .key = "class", .value = .{ .string = "LNDARE" } }, .{ .key = "color_token", .value = .{ .string = "LANDA" } }, .{ .key = "cat", .value = .{ .int = 0 } } },
    }} }};
    const tile_bytes = try mlt.encode(gpa, .{ .layers = &layers });
    defer gpa.free(tile_bytes);
    var w = pmtiles.StreamWriter.init(gpa);
    defer w.deinit();
    try w.add(z, tx, ty, tile_bytes);
    const archive = try w.finishBytes(.{ .tile_type = .mlt });
    defer gpa.free(archive);
    var rd = try pmtiles.Reader.init(gpa, archive);
    defer rd.deinit();

    // The chart covers its tile and a margin of one tile on each side.
    const tb = tile.tileBoundsLonLat(z, tx, ty); // [min_lon, min_lat, max_lon, max_lat]
    const dx = tb[2] - tb[0];
    const dy = tb[3] - tb[1];
    const box = [4]f64{ tb[0] - dx, tb[1] - dy, tb[2] + dx, tb[3] + dy };
    const corners = [5][2]f64{ .{ box[0], box[1] }, .{ box[2], box[1] }, .{ box[2], box[3] }, .{ box[0], box[3] }, .{ box[0], box[1] } };
    var ring: [5]s57.LonLat = undefined;
    for (corners, 0..) |c, i| ring[i] = .{ .lon_e7 = @intFromFloat(@round(c[0] * 1e7)), .lat_e7 = @intFromFloat(@round(c[1] * 1e7)) };
    const cov = cell_coverage.ChartCoverage{
        .name = "TEST",
        .date = "20240101",
        .cscl = scale,
        .band = 0,
        .bbox = .{ ring[0].lon_e7, ring[0].lat_e7, ring[2].lon_e7, ring[2].lat_e7 },
        .cov1 = &.{&.{&ring}},
    };
    const src = (try compose_mod.ComposeSource.open(gpa, &.{.{ .reader = &rd, .cov = cov }}, null)) orelse return error.NoCoverage;
    defer src.deinit();
    // A wide band goes on for one level.
    try std.testing.expect(src.loop_max - z <= 1);

    // The edge of the land is on the middle meridian of the tile.
    const lon = (tb[0] + tb[2]) / 2;
    const lat = (tb[1] + tb[3]) / 2;
    const at_max = try renderComposeView(src, lon, lat, @floatFromInt(z + 1), 64, 64, .day, &.{}, .ppm, null);
    defer freeBytes(at_max);
    const east = try renderComposeView(src, lon + dx / 4.0, lat, @floatFromInt(z + 1), 64, 64, .day, &.{}, .ppm, null);
    defer freeBytes(east);
    // The two views are different: the control.
    try std.testing.expectEqual(@as(usize, 32 * 64), landPixels(at_max));
    try std.testing.expectEqual(@as(usize, 0), landPixels(east));
    // The edge stays in the middle of the view at each zoom, so the view
    // keeps its picture. A view with no tile has the picture of the east half.
    for (z + 1..25) |at| {
        const zoom: f64 = @floatFromInt(at);
        const png = try renderComposeView(src, lon, lat, zoom, 64, 64, .day, &.{}, .ppm, null);
        defer freeBytes(png);
        try expectSameLand(at_max, png);
        const g = try renderComposeGpuScene(src, lon, lat, zoom, 64, 64, .day, &.{}, 1);
        defer g.deinit();
        try std.testing.expect(g.scene.vertices.len > 0);
    }
}

test "ViewLevel: the level and the stretch of a view" {
    const L = Chart.ViewLevel;
    try std.testing.expectEqual(L{ .z = 12, .stretch = 1 }, L.of(13.4, 16));
    try std.testing.expectEqual(L{ .z = 16, .stretch = 1 }, L.of(17.9, 16));
    try std.testing.expectEqual(L{ .z = 16, .stretch = 2 }, L.of(18, 16));
    try std.testing.expectEqual(L{ .z = 16, .stretch = 8 }, L.of(20.2, 16));
    try std.testing.expectEqual(L{ .z = 15, .stretch = 64 }, L.of(22, 7));
}

/// Says that a chart is not in the result, and why.
fn noteLost(path: []const u8, e: anyerror) void {
    note("CHART LOST {s}: {s}\n", .{ path, errors.describe(e) });
}

/// Says what a chart lacks. A complete chart prints nothing.
fn noteReport(r: source.Report, name: []const u8) void {
    var buf: [4096]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    r.print(&w, name) catch {}; // a list past the buffer is cut
    note("{s}", .{w.buffered()});
}

/// Prints a progress or diagnostic line to stderr. A test binary prints
/// nothing, so a test run that passes has no stderr output. A test that
/// links the library is no test binary for the library: it sets
/// TILE57_QUIET (build.zig).
pub fn note(comptime fmt: []const u8, args: anytype) void {
    if (builtin.is_test) return;
    if (builtin.link_libc and std.c.getenv("TILE57_QUIET") != null) return;
    std.debug.print(fmt, args);
}

test "the nearest catalogue counts, in each order of the charts" {
    const io = std.Io.Threaded.global_single_threaded.io();
    const tc = @import("s101").testchart;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "set/GB");
    try tc.write(io, tmp.dir, &.{
        .{ .name = "CATALOG.031", .data = try tc.catalog(a, "set/GB/X/1/1/X.001", 1) },
        .{ .name = "set/CATALOG.031", .data = try tc.catalog(a, "GB/X/1/1/X.001", 2) },
    });
    const root = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    // The first is too deep to reach the upper catalogue by itself.
    const deep = try std.fs.path.join(a, &.{ root, "set/GB/X/1/0/X.000" });
    const flat = try std.fs.path.join(a, &.{ root, "set/Y.000" });
    const update = try std.fs.path.join(a, &.{ root, "set/GB/X/1/1/X.001" });
    for ([_][2][]const u8{ .{ deep, flat }, .{ flat, deep } }) |paths| {
        var crcs = catalogCrcsFor(io, &paths);
        defer freeCrcMap(&crcs);
        try std.testing.expectEqual(@as(?u32, 2), crcs.get(update));
    }
}

test "a damaged chart fails the CRC with each kind of slash in its path" {
    const io = std.Io.Threaded.global_single_threaded.io();
    var crcs: source.Crcs = .empty;
    defer crcs.deinit(std.testing.allocator);
    // The catalogue has '/', and the folder before it is from the caller.
    try crcs.put(std.testing.allocator, "C:\\charts/GB/X/1/0/X.000", 1);
    for ([_][]const u8{ "C:\\charts\\GB\\X\\1\\0\\X.000", "C:/charts/GB/X/1/0/X.000", "C:\\charts/GB\\X/1/0\\X.000" }) |path| {
        try std.testing.expectEqual(@as(?u32, 1), crcs.get(path));
        // It is not there to read, so only a chart with no CRC would pass.
        try std.testing.expect(!catalogVerified(io, path, &crcs));
    }
    try std.testing.expectEqual(@as(?u32, null), crcs.get("C:/charts/GB/X/1/00/X.000"));
    try std.testing.expectEqual(@as(?u32, null), crcs.get("C:/charts/GB/X1/0/X.000"));

    const paths = [_][]const u8{ "C:\\charts\\GB\\X\\1\\0\\X.000", "C:\\charts\\Y.000" };
    try std.testing.expectEqual(@as(usize, 1), countWithoutCrc(&paths, &crcs));
    try std.testing.expectEqual(@as(usize, 0), countWithoutCrc(&paths, &.empty));
}
