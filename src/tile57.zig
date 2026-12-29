//! Tile57 opens an ENC and its updates for a live view, or bakes each
//! cell to an archive. Both routes use the same scene and renderers.
//! Use Chart.openSource or Chart.openSourceFiles for a view that runs
//! portrayal with the current settings. Use bake.chartBytes followed by
//! Chart.openBytes for stored tiles, distribution and composition.
//!
//! This module is the curated public surface. Add it as a dependency and
//! `@import("tile57")`. The C ABI in include/tile57.h is a thin shim over the same
//! Zig API (see capi.zig). Consumers that want only one layer can depend on that
//! module directly — `iso8211`, `s57`, `s101`, `tiles`, `geometry`, `coverage`,
//! `compose`, `render`, and `style` are each standalone.
//!
//! Surface:
//!   - Chart:    `Chart` — open, then render / query / inspect
//!   - Bake:     `bake` — a chart (or a tree of charts) to per-chart PMTiles
//!   - Compose:  `compose` — per-chart archives + `partition` -> tiles on demand
//!   - Style:    `style` — the MapLibre style; `sprite` — the atlases
//!   - Tiling:   `mvt`, `mlt`, `tile`, `pmtiles`, `gzip`, `band`, `scene`
//!   - Render:   `render` — the Surface/Canvas rendering path
//!   - Formats:  `formats.{iso8211, s57, s101}`, `coverage`

const std = @import("std");

/// Library version. A release build reports the tag (see -Dversion).
pub const version = @import("buildinfo").version;

// ---- Chart: open a chart, then render / query / inspect --------------------
const chart = @import("chart.zig");
/// An embeddable chart source: open from a path, from bytes, or as a multi-chart
/// ENC_ROOT (streaming), then render / query / inspect. See chart.zig.
pub const Chart = chart.Chart;
/// The checked S-57 record and point cache for live views.
pub const SourceCache = chart.SourceCache;
pub const retainSources = chart.retainSources;
/// A ZIP with charts that `Chart.openTilesZip` opens in place.
pub const ZipSet = chart.ZipSet;
pub const Format = chart.Format;
pub const ChartInput = chart.ChartInput;
/// The open of one source chart (.000), S-57 or native S-101, with its updates:
/// `source.read` takes the files from a folder, `source.open` gives the parsed
/// chart and a `source.Report` of each update that is not in it.
/// Both the live and archive routes use it. Chart.report gives the report
/// of an open chart. Chart.sourceView exposes the active rule results.
pub const source = @import("s101").source;
/// The report of an open chart or of a set: `Chart.report`.
pub const SetReport = chart.SetReport;
pub const Progress = chart.Progress;
/// A draw-ready GPU scene: geometry already triangulated, in paint order, and
/// split into one-pipeline ranges. Built by `Chart.renderGpuScene` (one chart) or
/// `compose.renderGpuScene` (a whole library); free with `GpuScene.deinit`. The
/// Zig side of the C ABI's `tile57_gpu_scene`.
pub const GpuScene = chart.GpuScene;
/// Streaming ENC_ROOT open (read a chart's bytes on demand, low memory): see
/// Chart.openChartsStreaming.
pub const ChartMeta = chart.ChartMeta;
pub const ChartBytes = chart.ChartBytes;
pub const ChartReadFn = chart.ChartReadFn;
/// The text of an error of this API, for a person.
pub const errorText = @import("errors").describe;
/// Free bytes returned by the render / bake entry points.
pub const freeBytes = chart.freeBytes;
/// Warm the embedded S-101 catalogue + Lua rules once, before serving.
pub const warmup = chart.warmup;
/// Drop the reclaimable caches of the engine (the GPU geometry of each tile),
/// for a host that gets a memory warning. Call it with no scene build running.
pub const trimCaches = chart.dropAll;
/// The bytes that all charts from `Chart.openTiles` can have in memory together.
pub const setTilesMemory = chart.live_tiles.setLimit;
/// The bytes that they have now.
pub const tilesMemory = chart.live_tiles.inMemory;

// ---- RasterChart: a chart made of pictures ---------------------------------
/// A georeferenced pyramid of picture tiles — satellite imagery a mariner
/// supplies as MBTiles, another vendor's chart rendered to tiles, or an RNC
/// baked from a BSB/KAP sheet. A PEER of `Chart`, not a kind of one: it serves
/// tiles and nothing else — no portrayal, no pick, no view output. Open with
/// `RasterChart.open`, read with `.tile`.
pub const RasterChart = raster.RasterChart;
/// What a raster chart declares: zoom range, encoding, tile size, coverage, and
/// the compilation scale that decides whether it can own ground (0 = it cannot).
pub const RasterChartInfo = raster.Info;
pub const RasterEncoding = raster.Encoding;
/// The raster-chart readers (`raster.mbtiles`, `raster.bakebsb`) and their error set.
pub const raster = @import("raster");

// ---- ENC: the raw S-57 source ----------------------------------------------
/// The writer of ENC base cells (.000). `enc.Builder` makes the records of
/// points, lines, and areas, and `enc.writeCell` writes the records as ISO
/// 8211. A written cell reads back with `formats.s57.parseCell` and bakes
/// like any other chart.
pub const enc = struct {
    const w = @import("s57").write;
    pub const Builder = w.Builder;
    pub const Dataset = w.Dataset;
    pub const Cell = w.Cell;
    pub const Point = w.Point;
    pub const Attr = w.Attr;
    pub const Codes = w.Codes;
    pub const Detail = w.Detail;
    pub const CheckError = w.CheckError;
    /// Write a cell. The caller owns the bytes.
    pub const writeCell = w.writeCell;
    /// Check the records of a cell, as `writeCell` does before it writes.
    pub const check = w.check;
    /// The cell of the reader as the input of `writeCell`.
    pub const fromReader = w.fromReader;
    /// The role of a feature pointer (RIND), for `Builder.relate`.
    pub const Rind = w.Rind;
    /// A small chart in JSON (`Description.parse`), written as a base cell.
    pub const Description = @import("s57").describe.Description;

    const schema = @import("s101").schema;
    /// The attributes of an S-57 object class, with their types, units, and
    /// enumerated values. The data comes from the vendored S-101 feature
    /// catalogue, through the S-57 aliases of its classes and attributes.
    /// It is not the S-57 object catalogue: an attribute that S-101 does
    /// not bind, for example SORIND, is not in the list.
    pub const classAttributes = schema.classAttributes;
    /// The description of one S-57 attribute, for an attribute that the
    /// caller adds to a class by hand.
    pub const attributeInfo = schema.attributeInfo;
    pub const ClassInfo = schema.ClassInfo;
    pub const AttrInfo = schema.AttrInfo;
};

// ---- Bake: charts -> per-chart PMTiles archives ----------------------------
/// Bake each chart to its own PMTiles at its compilation scale — the input the
/// compositor serves from. Strictly one chart, one archive.
pub const bake = struct {
    pub const chartBytes = chart.bakeChartBytes; // one chart + updates -> PMTiles bytes
    pub const sheetBytes = raster.bakebsb.bakeBytes; // one BSB/KAP sheet -> PMTiles bytes (PNG tiles)
    pub const chartsParallel = chart.bakeChartsParallel; // N charts -> N archives, threaded
    pub const chartsToFiles = chart.bakeChartsToFiles; // N charts -> files under a dir
    pub const tree = chart.bakeTree; // walk an ENC_ROOT, bake each chart to a mirrored path
    pub const pmtilesMetadata = chart.pmtilesMetadata; // read an archive's TileJSON metadata
    pub const zip = chart.bakeZip; // a whole exchange set out of its .zip -> archives under a dir
    pub const zipCharts = chart.bakeZipChartsToFiles; // `chartsToFiles` with the charts read out of a .zip
    pub const sheetsToFiles = sheets.sheetsToFiles; // N BSB/KAP sheets -> files, plus the partition
    pub const zipSheets = sheets.zipSheets; // `sheetsToFiles` with the sheets read out of a .zip
    pub const partitionDebug = bundle.bakePartitionDebug; // the ownership-partition debug tiles of an ENC_ROOT
    pub const assets = bakeAssets; // all portrayal assets in memory
    pub const Assets = BakeAssets;
    pub const Progress = chart.BakeProgress;
    pub const Label = chart.BakeLabel;
    /// The options of `chartsToFiles` and `zipCharts`: the aux files, and the
    /// S-57 feature links in the tiles.
    pub const Options = chart.BakeOptions;
};

// ---- Zip: charts inside a .zip ---------------------------------------------
/// A .zip of charts: list its entries, extract some, or bake from it with
/// `bake.zip`, `bake.zipCharts`, and `bake.zipSheets`.
pub const zip = struct {
    const mod = @import("zipsrc");
    /// An open .zip: `Archive.open`, then `find` / `readAlloc` / `extractTo`,
    /// then `deinit`.
    pub const Archive = mod.Archive;
    /// Every entry of a .zip as JSON.
    pub const list = mod.list;
    /// Inflate entries to paths the caller names.
    pub const extract = mod.extract;
    pub const Progress = mod.Progress;
    /// The cap on the bytes of one archive.
    pub const max_total_bytes = mod.max_total_bytes;
};

const sheets = @import("sheets.zig");
const bundle = @import("bundle");

/// All portrayal assets in memory: the files the offline bake writes to disk.
pub const BakeAssets = struct {
    colortables: []u8,
    linestyles: []u8,
    sprite_json: []u8,
    sprite_png: []u8,
    pattern_json: []u8,
    pattern_png: []u8,

    pub fn deinit(self: *BakeAssets, gpa: std.mem.Allocator) void {
        gpa.free(self.colortables);
        gpa.free(self.linestyles);
        gpa.free(self.sprite_json);
        gpa.free(self.sprite_png);
        gpa.free(self.pattern_json);
        gpa.free(self.pattern_png);
        self.* = undefined;
    }
};

/// Generate all portrayal assets from the embedded catalogue (`catalog_dir`
/// empty) or from an on-disk one. The caller owns the result: free it with
/// `deinit` and the same allocator.
fn bakeAssets(io: std.Io, gpa: std.mem.Allocator, catalog_dir: []const u8) !BakeAssets {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const ct = try bundle.colorTablesBytes(io, a, catalog_dir);
    const ls = try bundle.linestylesBytes(io, a, catalog_dir);
    const spr = try bundle.spriteAtlasBytes(io, a, catalog_dir, bundle.DEFAULT_CSS);
    const pat = try bundle.patternAtlasBytes(io, a, catalog_dir, bundle.DEFAULT_CSS);
    var out: BakeAssets = undefined;
    out.colortables = try gpa.dupe(u8, ct);
    errdefer gpa.free(out.colortables);
    out.linestyles = try gpa.dupe(u8, ls);
    errdefer gpa.free(out.linestyles);
    out.sprite_json = try gpa.dupe(u8, spr.json);
    errdefer gpa.free(out.sprite_json);
    out.sprite_png = try gpa.dupe(u8, spr.png);
    errdefer gpa.free(out.sprite_png);
    out.pattern_json = try gpa.dupe(u8, pat.json);
    errdefer gpa.free(out.pattern_json);
    out.pattern_png = try gpa.dupe(u8, pat.png);
    return out;
}

// ---- Inventory: what a folder holds ----------------------------------------
/// What the files below a path hold: `inventory.open`, then `Inventory.rows`,
/// then `Inventory.deinit`.
pub const Inventory = chart.Inventory;
pub const inventory = struct {
    pub const open = chart.inventoryOpen;
    pub const ofZip = chart.inventoryOfZip;
    pub const Row = chart.InventoryRow;
    pub const FileKind = chart.FileKind;
    pub const Standard = chart.Standard;
};

// ---- Compose: per-chart archives + a partition -> any output on demand -----
/// The runtime compositor: a `ComposeSource` (open with `ComposeSource.open` /
/// `ComposeSource.openFiles`) over per-chart archives + a partition offers the
/// SAME outputs as a Chart, composed — `ComposeSource.tile` for one tile,
/// `renderView` / `renderSurfaceView` / `queryPoint` for composed views and the
/// composed pick. (The view calls are implemented beside Chart — the underlying
/// `compose` module is a dependency leaf without the render path — and surfaced
/// here under the compose name they belong to.)
pub const compose = struct {
    const mod = @import("compose");
    pub const ComposeSource = mod.ComposeSource;
    pub const ChartArchive = mod.ChartArchive;
    /// Which kind of chart a compositor holds — one compositor, one kind.
    pub const Kind = mod.Kind;
    /// The picture-tile seam (`ComposeSource.openRasters` composes through it).
    pub const raster = mod.raster;
    pub const TileResult = mod.TileResult;
    pub const LoadedCov = mod.LoadedCov;
    pub const tile = mod.composeTile; // the stateless core ComposeSource.tile uses
    pub const toPlaneCells = mod.toPlaneCells;
    pub const clip = mod.clip;
    /// The composed view render — PNG, PDF, or a callback canvas.
    pub const renderView = chart.renderComposeView;
    pub const retainView = chart.retainComposeView;
    /// The composed world-space surface stream (the GPU vector twin).
    pub const renderSurfaceView = chart.renderComposeSurfaceView;
    /// The signs that a view of the chart tiles lacks, as one tile.
    pub const signTile = chart.composeSignTile;
    /// The composed draw-ready GPU scene (the GPU twin of `renderSurfaceView`): a
    /// whole chart library into one `GpuScene`, seams stitched across cells. The
    /// Zig side of the C ABI's `tile57_compose_gpu_scene`.
    pub const renderGpuScene = chart.renderComposeGpuScene;
    /// The composed view-level, globally-decluttered TEXT-only pass (draws no
    /// geometry — the host draws that from its per-tile cache).
    pub const renderLabels = chart.renderComposeLabels;
    /// The composed cursor pick (S-52 §10.8, across chart boundaries).
    pub const queryPoint = chart.composeQueryPoint;
    pub const queryAtLevel = chart.composeQueryAtLevel;
    pub const queryAtStep = chart.composeQueryOfStep;
    pub const queryAtTiles = chart.composeQueryOfTiles;
    pub const queryHeld = chart.composeQueryHeld;
    /// The composed form of `Chart.waterAround`.
    pub const waterAround = chart.composeWaterAround;
    pub const waterAtLevel = chart.composeWaterAtLevel;
    /// The deeper safety contour that a view has in place of the one of the mariner.
    pub const deeperContour = chart.composeDeeperContour;
    /// What lies in the way of a vessel, for a look ahead and for a route.
    pub const way = chart.composeWay;
};
/// The auxiliary files of a chart directory: the text and pictures that
/// features name. `aux.Reader.open`, then `get`, then `deinit`.
pub const aux = struct {
    pub const Reader = @import("auxfiles").Reader;
};
/// The ownership partition and its `.tpart` sidecar (serialize / deserialize).
pub const partition = @import("geometry").partition;
/// The integer computational geometry the compositor and baker share.
pub const geometry = @import("geometry");

// ---- Style + portrayal assets ----------------------------------------------
/// MapLibre style generation: `style.json` builds a style.json, `style.Options`
/// its inputs, `style.mariner` the S-52 display settings, `style.diff` the minimal
/// mutation to retint/refilter, plus the color tables and line styles.
pub const style = struct {
    const mod = @import("style");
    pub const SCHEMA_VERSION = mod.SCHEMA_VERSION;
    pub const Options = mod.Options;
    pub const json = mod.json;
    /// The lines whose important text is their bearing: it gives way to the text of a light.
    pub const BEARING_CLASSES = mod.BEARING_CLASSES;
    pub const displayDenom = mod.displayDenom;
    pub const displayDenomZ = mod.displayDenomZ;
    /// CSS px in one mm: the scale of the lines and of the symbols.
    pub const linestyle_px_per_mm = mod.linestyle_px_per_mm;
    pub const scaminDisplayZoom = mod.scaminDisplayZoom;
    pub const scaminGateK = mod.scaminGateK;
    pub const buildFromTemplate = mod.buildFromTemplate;
    pub const buildFromTemplateScamin = mod.buildFromTemplateScamin;
    pub const diff = mod.diff;
    pub const mariner = mod.mariner;
    /// The dates of an object: `Range.of` the range of two dates, and `holds` if the
    /// object shows on a day.
    pub const dates = mod.dates;
    pub const colorTablesJson = mod.colorTablesJson;
    pub const LineStyleSrc = mod.LineStyleSrc;
    pub const Dash = mod.Dash;
    pub const PlacedSym = mod.PlacedSym;
    pub const ParsedLine = mod.ParsedLine;
    pub const parseLineStyle = mod.parseLineStyle;
    pub const linestylesJson = mod.linestylesJson;
    /// True when `font` can draw `codepoint`.
    pub const fontCovers = sprite.glyph.covers;
    /// True when the label face of the library can draw `codepoint`.
    pub fn labelFontCovers(gpa: std.mem.Allocator, codepoint: u32) !bool {
        return sprite.glyph.covers(gpa, render.font.notosans, codepoint);
    }
};
/// The symbology of the portrayal catalogue, one item at a time: the
/// symbols, line styles, area fill patterns, and colour tokens.
/// `symbology.list` gives every item as JSON, and `symbology.png` draws one
/// item with the pixel path of the engine.
pub const symbology = struct {
    const mod = chart.symbology;
    pub const Kind = mod.Kind;
    pub const Item = mod.Item;
    pub const Params = mod.Params;
    pub const MAX_PX = mod.MAX_PX;
    pub const MAX_PIXEL_RATIO = mod.MAX_PIXEL_RATIO;
    pub const MAX_PATTERN_CELL_PX = mod.MAX_PATTERN_CELL_PX;
    pub const PngError = mod.PngError;
    pub const check = mod.check;
    pub const list = mod.list;
    pub const png = mod.png;
    pub const fault = mod.fault;
    pub const patternCell = mod.patternCell;
    pub const patternCellPx = mod.patternCellPx;
};
/// The S-52 mariner display settings model (`style.mariner.Settings`).
pub const Mariner = style.mariner.Settings;
/// S-101 sprite + area-fill pattern atlases (SVG raster).
pub const sprite = struct {
    const mod = @import("sprite");
    pub const glyph = mod.glyph;
    pub const glyphpbf = mod.glyphpbf;
    pub const px_per_unit = mod.px_per_unit;
    pub const sprite_atlas_width = mod.sprite_atlas_width;
    pub const SvgSrc = mod.SvgSrc;
    pub const CellRect = mod.CellRect;
    pub const Atlas = mod.Atlas;
    pub const spriteAtlas = mod.spriteAtlas;
    pub const AreaFillSrc = mod.AreaFillSrc;
    pub const patternAtlas = mod.patternAtlas;
    pub const mln_drawn_scale = mod.mln_drawn_scale;
    pub const mlnPpm = mod.mlnPpm;
    pub const spriteMln = mod.spriteMln;
    pub const spriteMlnOpts = mod.spriteMlnOpts;
    pub const spritePatterns = mod.spritePatterns;
    pub const RunImage = mod.RunImage;
    pub const renderSymbolRun = mod.renderSymbolRun;
    pub const parseSymbol = mod.parseSymbol;
    pub const CatalogStore = mod.CatalogStore;
    /// Render one comma-joined symbol run (such as "SOUNDG11,SOUNDG53") to a
    /// pivot-centred RGBA image, from the embedded catalogue (`catalog_dir`
    /// empty) or an on-disk one. `css_name` selects the palette stylesheet.
    /// Null when the run names no known symbol.
    pub const symbolRun = bundle.symbolRunImage;
    /// The palette stylesheets for `symbolRun`.
    pub const day_css = bundle.DEFAULT_CSS;
    pub const dusk_css = bundle.DUSK_CSS;
    pub const night_css = bundle.NIGHT_CSS;
};

// ---- Tiling / encoding -----------------------------------------------------
pub const mvt = @import("tiles").mvt; // Mapbox Vector Tile encode/decode
pub const mlt = @import("tiles").mlt; // MapLibre Tile encode/decode (the bake default)
pub const tile = @import("tiles").tile; // web-mercator tiling + clipping
pub const pmtiles = @import("tiles").pmtiles; // PMTiles read/write
pub const gzip = @import("tiles").gzip; // gzip (tile payloads, PMTiles internals)
pub const band = @import("tiles").band; // compilation-scale -> zoom-range mapping
pub const scene = @import("scene"); // S-57 + portrayal -> tile surface
pub const bake_enc = @import("scene").bake_enc; // the banded chart baker

// ---- Portrayal ----------------------------------------------------------------
/// The S-101 portrayal of one parsed chart: the drawing instructions of each
/// feature, as the catalogue rules give them, for one set of mariner
/// settings. The test runner of the specifications reads them.
pub const portray = struct {
    const mod = @import("portray");
    /// The mariner settings that the rules read (the context parameters).
    pub const Context = mod.Context;
    /// The instruction text of each feature of a parsed chart, by feature
    /// index (null: no rule, or no output). `rules_dir` "" is the embedded
    /// catalogue. All memory comes from `arena`.
    pub const cell = mod.portrayCellWith;
    /// One event of a rule trace: the entry `rule`, a `call` of a rule
    /// function, an `attr` read, a `spatial` query, the `emit` of the
    /// instruction text, or a rule `err`.
    pub const TraceEvent = mod.TraceEvent;
    /// The trace of one feature: its index, its instruction text, and its
    /// events in order (the `rule` event first).
    pub const FeatureTrace = mod.FeatureTrace;
    /// Portray a parsed chart and trace the features `indexes`: one entry for
    /// each index, in the order of `indexes`. The pass portrays the whole
    /// chart, so the instruction text of each feature is the same as `cell`
    /// gives. `rules_dir` "" is the embedded catalogue. All memory comes from
    /// `arena`. Not thread-safe across one chart; each thread may run its own.
    pub const traced = mod.traced;
    /// Turn the warnings of the rules on stderr off (true) or on.
    pub const setQuiet = mod.setQuiet;
    /// One thing that an instruction stream draws: a fill, a pattern, a
    /// symbol, a line, or a text, with its viewing group, drawing priority,
    /// display plane, and the index of its instruction.
    pub const Item = mod.Item;
    /// The display items of one instruction stream, in instruction order.
    /// All memory comes from `arena`. The call has no shared state.
    pub const items = mod.items;
    /// The options of `feature`: the folder of the rule files ("" is the
    /// embedded catalogue), and `trace`, the rule trace of each feature.
    pub const Options = mod.Options;
    /// One attribute of the S-101 view of a feature: a simple attribute and
    /// its values, or a complex attribute and its instances.
    pub const Attribute = mod.Attribute;
    /// The portrayal of one described feature: its S-101 class and
    /// attributes, its instruction stream, its display items, and its rule
    /// trace when `Options.trace` is set.
    pub const FeatureResult = mod.FeatureResult;
    /// The time of each step of `feature` in nanoseconds: write, parse,
    /// adapt, rules, and the total.
    pub const Timings = mod.Timings;
    /// The result of `feature`: one `FeatureResult` for each input feature,
    /// and the timings.
    pub const Result = mod.Result;
    /// Portray the features of a chart that the caller describes with
    /// `enc.Builder`. The features go the path of a real chart: the writer,
    /// the reader, the S-101 adapter, and the rules. `features[i]` of the
    /// result belongs to feature i of the input. The feature pointers of
    /// `enc.Builder.relate` go with the chart, so the rules see the links of
    /// an aid to its light and its topmark. A chart that does not pass the
    /// checks of the writer gives `enc.CheckError`. All memory comes from
    /// `arena`. The call is not synchronized: one call at a time on a thread.
    pub const feature = mod.feature;
    /// Portray some features of a parsed chart: `features[i]` of the result
    /// belongs to the feature `indexes[i]`. The result type and the options
    /// are those of `feature`. The pass portrays the whole chart, so the
    /// instructions are the same as `cell` gives. An index outside the chart
    /// gives error.NoFeature. All memory comes from `arena`. The call is not
    /// synchronized: one call at a time on a thread.
    pub const cellFeatures = mod.cellFeatures;
    /// The `Context` of the settings of the mariner. The language text is in
    /// `arena`.
    pub const marinerContext = chart.featurepng.marinerContext;
    /// How `png` draws: the size, the zoom, the centre, the palette, the ground
    /// colour, the features that draw, and the settings of the mariner.
    pub const PngParams = chart.featurepng.Params;
    /// The largest side of the picture of `png`, in device px.
    pub const MAX_PNG_PX = chart.featurepng.MAX_PX;
    /// The largest pixel ratio of `png`.
    pub const MAX_PNG_PIXEL_RATIO = chart.featurepng.MAX_PIXEL_RATIO;
    /// The PNG of the features of a chart that the caller describes, over a
    /// ground of one colour. The input is that of `feature`. The caller owns
    /// the bytes. The call is not synchronized: one call at a time on a thread.
    pub const png = chart.featurepng.png;
    /// The reason that `png` gives error.InvalidParams, with the field and its
    /// limit. Null when the parameters pass.
    pub const pngFault = chart.featurepng.fault;
};

// ---- Render surfaces -------------------------------------------------------
/// The Surface/Canvas rendering path: PNG raster, vector PDF, ASCII, and the
/// callback surfaces a GPU host drives.
pub const render = struct {
    const mod = @import("render");
    pub const surface = mod.surface;
    pub const damage = mod.damage;
    pub const figure = mod.figure;
    pub const noop = mod.noop;
    pub const inspect = mod.inspect;
    pub const query = mod.query;
    pub const water = mod.water;
    pub const contour = mod.contour;
    /// What lies in the way of a vessel (`compose.way`).
    pub const way = @import("render").way;
    pub const resolve = mod.resolve;
    pub const canvas = mod.canvas;
    pub const raster = mod.raster;
    pub const png = mod.png;
    pub const pixel = mod.pixel;
    pub const ascii = mod.ascii;
    pub const tess = mod.tess;
    pub const paint = mod.paint;
    pub const gpu = mod.gpu;
    pub const batch = mod.batch;
    pub const kitty = mod.kitty;
    pub const symbols = mod.symbols;
    pub const sndfrm = mod.sndfrm;
    pub const font = mod.font;
    pub const labeltier = mod.labeltier;
    pub const pdf = mod.pdf;
    pub const cb_canvas = mod.cb_canvas;
    pub const vector = mod.vector;
    pub const declutter = mod.declutter;
    pub const labelcache = mod.labelcache;
    /// Portray one MLT tile from bytes to a world-space callback surface, with
    /// no chart open. The colour profile and the symbols are the embedded ones.
    pub const mltTile = chart.renderMltTileSurface;
};

/// Each pub decl of `Mod` is also a decl of `Curated`, so a new module member
/// cannot go missing from the curated struct.
fn expectAllDecls(comptime Mod: type, comptime Curated: type) void {
    inline for (comptime std.meta.declarations(Mod)) |name| {
        if (!@hasDecl(Curated, name)) @compileError("tile57." ++ @typeName(Curated) ++ " misses " ++ name);
    }
}

// Checked at each compile of the root: the curated render, style, and sprite
// structs hold every member of their module.
comptime {
    expectAllDecls(@import("render"), render);
    expectAllDecls(@import("style"), style);
    expectAllDecls(@import("sprite"), sprite);
}

// ---- Raw formats (advanced) ------------------------------------------------
pub const formats = struct {
    pub const iso8211 = @import("s57").iso8211; // ISO/IEC 8211 container records
    pub const s57 = @import("s57"); // the S-57 chart parser + geometry
    pub const s101 = @import("s101"); // S-101 catalogue + adapter + instructions
};
/// Per-chart M_COVR coverage sidecar (carried in an archive's PMTiles metadata).
pub const coverage = @import("coverage");

test {
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(formats);
    std.testing.refAllDecls(bake);
}
