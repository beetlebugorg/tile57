//! PixelSurface: the Surface implementation that RESOLVES and DRAWS — the
//! pixel-side counterpart of the tile surfaces. Written once; every pixel
//! format below it is just a Canvas (RasterCanvas now, PDF later).
//!
//!   Surface calls ─► resolver (token->RGB @ palette, display gates @ zoom)
//!                ─► op buffer ─► endScene: stable sort by display_priority ─► Canvas
//!
//! Buffering exists because the engine emits features in CELL order (the tile
//! path routes by layer and lets the client sort on the display_priority prop);
//! pixels must PAINT in S-52 priority order, and the P4 collision pass needs
//! the whole scene anyway.
//!
//! P2 scope: area fills + line strokes end-to-end. Symbols, soundings,
//! patterns and text buffer nothing yet — they land with P3 (catalogue SVG
//! replay) and P4 (glyphs + collision).

const std = @import("std");
const Allocator = std.mem.Allocator;
const rs = @import("surface.zig");
const paint = @import("paint.zig");
const resolve = @import("resolve.zig");
const cv = @import("canvas.zig");
const raster = @import("raster.zig");
const damage = @import("damage.zig");
const png = @import("tiles").png;
const tile = @import("tiles").tile;
const seethrough = @import("seethrough.zig");
const sym = @import("symbols.zig");
const figure = @import("figure.zig");
const sndfrm = @import("sndfrm.zig");
const dc = @import("declutter.zig");
const fontmod = @import("font.zig");
const pdf = @import("pdf.zig");
const cb_canvas = @import("cb_canvas.zig");

/// Unmapped color tokens paint magenta, same as the MapLibre style's fallback —
/// visible, never silent.
const FALLBACK = cv.Color{ .r = 255, .g = 0, .b = 255 };

const OpKind = union(enum) {
    fill: struct { rings: []const []const cv.Point, color: cv.Color, rule: cv.FillRule = .nonzero },
    pattern: struct { rings: []const []const cv.Point, cell: *const cv.Pattern },
    stroke: struct { lines: []const []const cv.Point, width: f32, dash: ?[2]f32, color: cv.Color },
    /// A shaped label (outlines for raster + the glyph run for text-object
    /// canvases). `bbox` [minx,miny,maxx,maxy] and `group` (the S-52 text group)
    /// feed the collision pass.
    text: struct { run: cv.GlyphRun, bbox: [4]f32, group: i64, class: []const u8, line: dc.Line },
};

/// Paint class. This is a TAG, not a sort key — the ONE thing it still orders
/// is text (see orderLt).
///
/// It is NOT the major sort key. A class-major order, as in the tile style's
/// layer stack (areas -> patterns -> lines -> symbols -> soundings -> text),
/// is wrong. S-101 orders portrayal by DisplayPlane, then DrawingPriority,
/// then emission order; the portrayal catalogue encodes NO geometry-class axis
/// at all, and the tile style's layer array exists to REALISE display_priority as the
/// sole axis under MapLibre's constraint that a layer cannot interleave line and
/// symbol geometry (see maplibre.zig SYMBOL_SORT: "display_priority is the SOLE axis
/// ... not a class tier"). Sorting class-major inverts the catalogue wherever a
/// line outranks a symbol — a LightSectored arc (DrawingPriority 24) sinks under
/// a Wreck symbol (12), so wrecks paint over light sectors.
///
/// A symbol's own fill/stroke ops must not leak into the global sort and
/// interleave with area fills. A stable (prio, seq) sort prevents that — every op a
/// symbol pushes shares its parent feature's priority and takes consecutive seq,
/// so the group stays contiguous on its own.
const OpLayer = paint.Layer;

/// Paint order, straight out of S-52 PresLib Ed 4.0.0 §10.3.4.1 (p.70):
///
///   "The display priority applies irrespective of whether an object is a point,
///    line or area. If the display priority is equal among objects, line objects
///    have to be drawn on top of area objects whereas point objects have to be
///    drawn on top of both. If the display priority is still equal among objects
///    of the same type of geometry ... the given sequence in the data structure
///    of the SENC ... must be used."
///
/// Above priority sits DisplayPlane, per §10.3.4.2 (p.72) — but CONDITIONALLY:
/// "When the RADAR overlay is present on the ECDIS chart display the OVERRADAR
/// flag takes precedence over the objects display priority." Read the condition,
/// not just the rule. With no radar overlay there is nothing for OverRadar to be
/// over, and applying it anyway hoists those features above every higher-priority
/// one — a built-up area at priority 24 climbing over a light sector arc at 24.
/// So the axis is gated on Settings.radar_overlay.
///
/// So the levels, in this order:
///   1. DisplayPlane     — 0 UnderRadar, 1 OverRadar; ONLY with a radar overlay
///   2. display priority — class-independent
///   3. geometry class   — tiebreak ONLY at equal priority (area < line < point)
///   4. emission order   — tiebreak at equal priority AND class
///
/// OpLayer's relative order is the spec's tiebreak order; it applies at level
/// 3, never at level 2. Level 4 is load-bearing, not
/// incidental: the catalogue emits fill-then-boundary (Gate.lua:127-129) and the
/// light arc's casing-then-core (LightSectored.lua:141-143) at one priority and
/// relies on the second landing on top.
///
/// Text is exempt and drawn last, also per §10.3.4.1 ("Text must be drawn last
/// ... in priority 8") and §16 rule 3 ("Text must always have display priority 8
/// ... independent of the object it applies to"). That matters because
/// AddTextInstruction inherits its feature's priority (LandArea.lua:49 passes 3),
/// so honouring it would sink labels under the fills they annotate.
///
/// The DisplayPlane value is still carried on every feature and over the ABI —
/// a host compositing a radar picture needs it. It just does not order the
/// chart on its own.
/// `radar` is whether a RADAR overlay is present — the condition §10.3.4.2 puts
/// on the DisplayPlane axis. Without it, DisplayPlane is not an ordering axis at
/// all and priority leads.
fn orderLt(radar: bool, l: Op, r: Op) bool {
    const lk = paint.key(l.layer, l.prio, l.display_plane, radar);
    const rk = paint.key(r.layer, r.prio, r.display_plane, radar);
    if (lk != rk) return lk < rk;
    return l.seq < r.seq; // equal key: emission order (SENC sequence)
}

/// The bytes of a binary PPM: a header of text, then R, G, and B of each
/// pixel of `rgba`, row by row.
fn encodePpm(a: Allocator, rgba: []const u8, w: u32, h: u32) Allocator.Error![]u8 {
    var buf: [40]u8 = undefined;
    const head = std.fmt.bufPrint(&buf, "P6\n{d} {d}\n255\n", .{ w, h }) catch unreachable;
    const n = rgba.len / 4;
    const out = try a.alloc(u8, head.len + 3 * n);
    @memcpy(out[0..head.len], head);
    const rgb = out[head.len..];
    for (0..n) |i| rgb[3 * i ..][0..3].* = rgba[4 * i ..][0..3].*;
    return out;
}

test "ppm: the header, and the colours with no alpha" {
    const got = try encodePpm(std.testing.allocator, &.{ 1, 2, 3, 255, 250, 251, 252, 255 }, 2, 1);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualSlices(u8, "P6\n2 1\n255\n\x01\x02\x03\xfa\xfb\xfc", got);
}

const Op = struct {
    layer: OpLayer,
    prio: i64,
    display_plane: i64 = 0,
    seq: usize,
    kind: OpKind,
};

/// `ppm` is the raw picture for a host in the same process: a binary PPM
/// (P6), with no compression to do and undo. A view is opaque, so the three
/// colours are the whole pixel.
pub const Output = enum { png, ppm, pdf, callback };

/// A selection HIGHLIGHT overlay painted ON TOP of the finished chart raster —
/// the `explore --tui` live cell map sets it so the SELECTED feature stands out
/// from every other charted feature. Coordinates are canvas px: the caller
/// (`chart.renderCellView`) has already projected the feature's anchor lon/lat
/// (and, for a line/area, its bbox) into this scene's pixel frame. Null (the
/// default) leaves every other render — tiles, `renderView`, `renderFeature` —
/// byte-for-byte unchanged.
pub const ScreenHighlight = struct {
    /// Feature anchor in canvas px: the ring + reticle centre (any geometry).
    cx: f32,
    cy: f32,
    /// Line/area extent in canvas px [x0, y0, x1, y1] — a dashed box drawn
    /// around the feature; null for a point (reticle only).
    bbox: ?[4]f32 = null,
};

/// Highlight reticle colours: a hi-vis amber core over a near-black halo — a
/// pairing that pops against the whole S-52 palette (blue sea, tan land, white
/// safe water) and reads as a UI overlay, not chart content.
const HL_CORE = cv.Color{ .r = 255, .g = 221, .b = 0 };
const HL_HALO = cv.Color{ .r = 0, .g = 0, .b = 0, .a = 235 };

pub const PixelSurface = struct {
    a: Allocator,
    colors: *const resolve.Colors,
    palette: resolve.PaletteId,
    settings: *const resolve.Settings,
    /// The scale of the view, for the limits of the objects.
    view_scale: resolve.Scale,
    /// Output size in pixels; a tile render is square (w == h == px_per_tile),
    /// a view spans several tiles. `scale` maps tile-extent units into px;
    /// `origin` is the CURRENT tile's top-left in canvas px (the view driver
    /// moves it between tiles; 0,0 for single-tile renders).
    w_px: u32,
    h_px: u32,
    px_per_tile: f32,
    scale: f32,
    /// How many times wider than px_per_tile the view draws each tile
    /// (setStretch).
    stretch: f32 = 1,
    /// How many times wider than 256 px the view draws each tile: from 2 to 4
    /// (tile.viewTilePx). It is in px_per_tile.
    zoom_stretch: f64 = 1,
    origin: cv.Point = .{ .x = 0, .y = 0 },
    /// The first origin of the scene. The borders of the tiles count from it.
    first_origin: cv.Point = .{ .x = 0, .y = 0 },
    has_origin: bool = false,
    /// The corner of the world, at 180 degrees west in the north, in canvas px.
    /// The patterns start there, so a pattern moves with the chart (S-52 PresLib
    /// 8.5.4). Null for a scene that is no view: its patterns start at the
    /// corner of the canvas.
    world_origin: ?[2]f64 = null,
    /// The pattern cells of the scene with their start. The PDF counts a cell
    /// by its address, so each cell has one.
    anchored: std.AutoHashMapUnmanaged(*const cv.Pattern, *const cv.Pattern) = .empty,
    /// Catalogue symbol geometry (null = symbols/soundings are skipped —
    /// fills/lines-only render). Wired from the sprite module's nanosvg-backed
    /// store, or a test fake.
    store: ?sym.SymbolStore = null,
    /// endScene output format: raster PNG (default), vector PDF, or callback.
    output: Output = .png,
    /// When set, send the same sorted, decluttered drawing to a new
    /// retained frame instead of encoding a complete picture.
    retain: ?*damage.Frame = null,
    /// For output == .callback: the C paint table geometry is forwarded to.
    cb: ?*const cb_canvas.CCanvas = null,
    /// Background colour token the scene clears to (null = "NODTA", the S-52
    /// no-data shade, as every whole-scene render does). Overridden only by the
    /// isolated single-feature thumbnail, which frames one feature on a solid
    /// sea/neutral fill.
    bg_token: ?[]const u8 = null,
    /// Optional selection highlight painted over the finished raster (see
    /// ScreenHighlight); null for every normal render.
    highlight: ?ScreenHighlight = null,
    /// Set for a view of one chart that its producer withdrew: the name of the chart,
    /// or "". The finished picture gets stripes and a band, which no setting hides.
    cancelled_chart: ?[]const u8 = null,
    /// The embedded label face; null only if the embedded TTF fails to parse.
    fnt: ?fontmod.Font = null,
    fnt_bold: ?fontmod.Font = null,
    fnt_italic: ?fontmod.Font = null,
    // Keyed by (face_idx << 16 | gid): glyph ids are per-face, so the cache must
    // distinguish the regular / bold / italic outline for the same id.
    glyph_cache: std.AutoHashMapUnmanaged(u32, []const []const cv.Point) = .empty,
    ops: std.ArrayList(Op) = .empty,
    cur: rs.FeatureMeta = .{},
    /// The light figures of the scene: a view gets one from more than one tile.
    figures: figure.Seen = .{},
    cur_visible: bool = true,

    eff_safety: ?f64 = null,

    const vtable = rs.Surface.VTable{
        .beginScene = beginScene,
        .beginFeature = beginFeature,
        .fillArea = fillArea,
        .fillPattern = fillPattern,
        .strokeLine = strokeLine,
        .drawSymbol = drawSymbol,
        .drawSounding = drawSounding,
        .drawText = drawText,
        .endFeature = endFeature,
        .endScene = endScene,
        .size_scale = sizeScale,
        .set_contour_ladder = setContourLadder,
        .draw_contour_label = drawContourLabel,
        .shallow_pattern = shallowPattern,
        .draw_figure = drawFigure,
        .wants_far = wantsFar,
        .draw_depth_text = drawDepthText,
    };

    fn wantsFar(ctx: *anyopaque) bool {
        return sp(ctx).settings.ignore_scamin;
    }

    fn setContourLadder(ctx: *anyopaque, ladder: []const f64) void {
        const self = sp(ctx);
        self.eff_safety = rs.Surface.effectiveSafety(self.settings.safety_contour, ladder);
    }

    /// Settings with the SNAPPED safety contour (see gpu.zig's twin).
    fn effSettings(self: anytype) resolve.Settings {
        var m2 = self.settings.*;
        if (self.eff_safety) |v| m2.safety_contour = v;
        return m2;
    }

    /// `a` should be the same scratch arena the engine allocates geometry
    /// from — buffered ops live until endScene, exactly like the tile
    /// surface's feature lists.
    pub fn init(a: Allocator, colors: *const resolve.Colors, palette: resolve.PaletteId, settings: *const resolve.Settings, zoom: f64, lat: f64, size_px: u32, tile_extent: u32) PixelSurface {
        return initCanvas(a, colors, palette, settings, zoom, lat, size_px, size_px, @floatFromInt(size_px), tile_extent);
    }

    /// A canvas that is no view of a chart, such as a page or the picture of one
    /// symbol. The marks have their own size where px_per_tile is 256.
    pub fn initCanvas(a: Allocator, colors: *const resolve.Colors, palette: resolve.PaletteId, settings: *const resolve.Settings, zoom: f64, lat: f64, w_px: u32, h_px: u32, px_per_tile: f32, tile_extent: u32) PixelSurface {
        var self = initView(a, colors, palette, settings, zoom, lat, w_px, h_px, px_per_tile, tile_extent);
        self.zoom_stretch = 1;
        return self;
    }

    /// A multi-tile view scene: w x h output px, each source tile occupying
    /// px_per_tile px. That is tile.viewTilePx(zoom), times the device px in one CSS
    /// px: the size of the marks counts from it.
    pub fn initView(a: Allocator, colors: *const resolve.Colors, palette: resolve.PaletteId, settings: *const resolve.Settings, zoom: f64, lat: f64, w_px: u32, h_px: u32, px_per_tile: f32, tile_extent: u32) PixelSurface {
        return .{
            .a = a,
            .colors = colors,
            .palette = palette,
            .settings = settings,
            .view_scale = .at(zoom, lat),
            .w_px = w_px,
            .h_px = h_px,
            .px_per_tile = px_per_tile,
            .scale = px_per_tile / @as(f32, @floatFromInt(tile_extent)),
            .zoom_stretch = @floatCast(tile.viewTilePx(zoom) / 256.0),
            .fnt = fontmod.Font.init(fontmod.notosans) catch null,
            .fnt_bold = fontmod.Font.init(fontmod.notosans_bold) catch null,
            .fnt_italic = fontmod.Font.init(fontmod.notosans_italic) catch null,
        };
    }

    /// Draws each tile `factor` times wider than px_per_tile, for a view past
    /// the deepest zoom of an archive. The geometry grows. The symbols, the
    /// lines, the patterns, and the text keep their size.
    pub fn setStretch(self: *PixelSurface, factor: f32) void {
        self.scale *= factor / self.stretch;
        self.stretch = factor;
    }

    /// Position the NEXT tile's geometry: its top-left corner in canvas px.
    pub fn setOrigin(self: *PixelSurface, x: f32, y: f32) void {
        self.origin = .{ .x = x, .y = y };
        if (!self.has_origin) self.first_origin = self.origin;
        self.has_origin = true;
    }

    pub fn asSurface(self: *PixelSurface) rs.Surface {
        return .{ .ptr = self, .vtable = &vtable };
    }

    fn sp(ctx: *anyopaque) *PixelSurface {
        return @ptrCast(@alignCast(ctx));
    }

    fn resolveColor(self: *const PixelSurface, token: []const u8) cv.Color {
        const rgb = self.colors.get(self.palette, token) orelse return FALLBACK;
        return .{ .r = rgb.r, .g = rgb.g, .b = rgb.b };
    }

    fn toCanvas(self: *PixelSurface, parts: []const []const rs.TilePoint) ![]const []const cv.Point {
        const out = try self.a.alloc([]const cv.Point, parts.len);
        for (parts, 0..) |part, i| {
            const pts = try self.a.alloc(cv.Point, part.len);
            for (part, 0..) |p, j| pts[j] = .{
                .x = self.origin.x + @as(f32, @floatFromInt(p.x)) * self.scale,
                .y = self.origin.y + @as(f32, @floatFromInt(p.y)) * self.scale,
            };
            out[i] = pts;
        }
        return out;
    }

    /// The canvas rings of a see-through fill, cut at the borders of the tile
    /// (seethrough.zig). A border that is inside of a pixel gives that pixel a
    /// part of each fill, which is less than one full fill. So the border goes
    /// to the nearest whole pixel.
    fn cutToTile(self: *PixelSurface, rings: []const []const rs.TilePoint) ![]const []const cv.Point {
        const parts = try seethrough.cut(self.a, rings);
        const out = try self.toCanvas(parts);
        for (parts, out) |part, pts| for (part, @constCast(pts)) |p, *q| {
            if (p.x == 0 or p.x == tile.EXTENT) q.x = self.border(self.origin.x, self.first_origin.x, p.x != 0);
            if (p.y == 0 or p.y == tile.EXTENT) q.y = self.border(self.origin.y, self.first_origin.y, p.y != 0);
        };
        return out;
    }

    /// The whole pixel of the border of a tile: its near side, or its `far`
    /// side. Each border is a count of tiles from the first tile of the view,
    /// so the two tiles of a border get one result.
    fn border(self: *const PixelSurface, at: f32, first: f32, far: bool) f32 {
        const width = @as(f64, self.scale) * @as(f64, @floatFromInt(tile.EXTENT));
        const n = @round((@as(f64, at) - first) / width) + @as(f64, if (far) 1 else 0);
        return @floatCast(@round(first + n * width));
    }

    fn push(self: *PixelSurface, layer: OpLayer, kind: OpKind) !void {
        try self.ops.append(self.a, .{ .layer = layer, .prio = self.cur.display_priority, .display_plane = self.cur.display_plane, .seq = self.ops.items.len, .kind = kind });
    }

    // ---- Surface impl ---------------------------------------------------------

    fn beginScene(_: *anyopaque, _: u8) rs.Error!void {}

    fn beginFeature(ctx: *anyopaque, meta: *const rs.FeatureMeta) rs.Error!void {
        const self = sp(ctx);
        self.cur = resolve.liveMeta(meta, self.settings);
        // Category / viewing-group / SCAMIN gates apply per feature; the
        // symbol-specific ISODGR01 case re-evaluates at drawSymbol (P3).
        // A view of a cancelled chart draws its own stripes: see drawCancelled.
        self.cur_visible = resolve.visible(meta, null, self.view_scale, self.settings) and
            !(meta.cancelled and self.cancelled_chart != null);
    }

    fn fillArea(ctx: *anyopaque, token: rs.ColorToken, rings: []const []const rs.TilePoint, depth: ?rs.DepthRange) rs.Error!void {
        const self = sp(ctx);
        if (!self.cur_visible) return;
        // Chart over picture: see gpu.zig fillArea.
        if (self.settings.fillSuppressed(self.cur.class)) return;
        // ColorFill "NAME[,transparency]": apply the S-101 fill transparency (alpha).
        const ft = rs.fillToken(token);
        // A depth area re-shades LIVE against the mariner's contours (SEABED01) — the
        // baked token carries the bake context's contours, not this mariner's.
        var effm = self.effSettings();
        const name = if (depth) |d| resolve.seabedToken(d, &effm) else ft.name;
        var col = self.resolveColor(name);
        col.a = ft.alpha;
        // The canvas ends at the border of a scene of one tile.
        const cut = col.a < 255 and self.has_origin;
        const drawn = if (cut) try self.cutToTile(rings) else try self.toCanvas(rings);
        if (drawn.len == 0) return;
        try self.push(.area, .{ .fill = .{ .rings = drawn, .color = col } });
    }

    /// Device px per CSS px: the supersample factor (a 512px tile is the @2x
    /// render of the 256 baseline, and the fraction of the zoom is no part of
    /// it: a symbol has a fixed size at each zoom) times the mariner's physical-size
    /// multiplier (settings.size_scale — the style applies the same factor to
    /// icon-size / line-width / text-size so 1 S-52 mm reads as a true mm on
    /// a calibrated display) and the density of the screen (settings.device_scale),
    /// which a page passes for a picture that it shows at 1/density.
    fn devScale(self: *const PixelSurface) f64 {
        return self.settings.size_scale * self.settings.device_scale * @as(f64, @floatCast(self.px_per_tile)) / (256.0 * self.zoom_stretch);
    }

    /// devScale with the mariner's extra TEXT multiplier (mariner.text_size_scale) —
    /// the one scale that sizes a label AND its declutter box, so enlarged labels
    /// still collide correctly. 1.0 = no extra scale (byte-identical output).
    fn textDev(self: *const PixelSurface) f64 {
        return self.devScale() * self.settings.text_size_scale;
    }

    /// Surface contract: the physical-size multiplier the engine uses to walk
    /// complex-linestyle periods (scene.walkComplexRun), so --scale widens the
    /// spacing AND enlarges the bricks together (matching drawSymbol's devScale).
    /// NOT devScale: the period is in tile-coord and gets px_per_tile separately.
    /// In a stretched tile a period of the same size has fewer tile units.
    fn sizeScale(ctx: *anyopaque) f64 {
        const self = sp(ctx);
        return self.settings.size_scale * self.settings.device_scale / (self.stretch * self.zoom_stretch);
    }

    fn shallowPattern(ctx: *anyopaque, depth: rs.DepthRange) bool {
        const self = sp(ctx);
        const eff = self.effSettings();
        return resolve.shallowPattern(depth, &eff);
    }

    /// `cell` with its start at the corner of the world.
    fn onChart(self: *PixelSurface, cell: *const cv.Pattern) !*const cv.Pattern {
        const o = self.world_origin orelse return cell;
        if (cell.w == 0 or cell.h == 0) return cell;
        const got = try self.anchored.getOrPut(self.a, cell);
        if (!got.found_existing) {
            errdefer _ = self.anchored.remove(cell);
            const own = try self.a.create(cv.Pattern);
            own.* = cell.*;
            own.ox = @intFromFloat(@mod(@round(o[0]), @as(f64, @floatFromInt(cell.w))));
            own.oy = @intFromFloat(@mod(@round(o[1]), @as(f64, @floatFromInt(cell.h))));
            got.value_ptr.* = own;
        }
        return got.value_ptr.*;
    }

    fn fillPattern(ctx: *anyopaque, name: rs.SymbolName, rings: []const []const rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        const store = self.store orelse return;
        if (!self.cur_visible) return;
        // The pattern cell rasterizes at this scene's screen density, so it
        // repeats at the same on-screen period as the MapLibre fill-pattern.
        const ppm: f32 = @floatCast(sndfrm.SYMBOL_SCALE * 100.0 * self.devScale());
        const cell = store.getPattern(name, ppm) orelse return;
        try self.push(.pattern, .{ .pattern = .{ .rings = try self.toCanvas(rings), .cell = try self.onChart(cell) } });
    }

    fn strokeLine(ctx: *anyopaque, token: rs.ColorToken, width_px: f64, dash: rs.Dash, lines: []const []const rs.TilePoint, valdco: ?f64) rs.Error!void {
        const self = sp(ctx);
        const label_only = !self.cur_visible and valdco != null and resolve.onlyLabel(&self.cur, self.view_scale, self.settings);
        if (!self.cur_visible and !label_only) return;
        const w: f32 = @floatCast(width_px * self.devScale());
        const mm = sndfrm.PX_PER_MM * self.devScale();
        const d: ?[2]f32 = if (dash.pattern()) |p| .{ @floatCast(p[0] * mm), @floatCast(p[1] * mm) } else null;
        const canvas_lines = try self.toCanvas(lines);
        if (!label_only) try self.push(.line, .{ .stroke = .{ .lines = canvas_lines, .width = w, .dash = d, .color = self.resolveColor(token) } });
        // Depth-contour label: the value in the mariner's unit, placed at the
        // midpoint of the longest segment (v1 horizontal placement; collision
        // culls the rest). Value formatting mirrors mariner.contourLabelField
        // (a depth errs SHALLOW).
        if (valdco) |v| {
            var longest: f32 = 0;
            var mid = cv.Point{ .x = 0, .y = 0 };
            for (canvas_lines) |line| {
                for (0..line.len -| 1) |i| {
                    const dx = line[i + 1].x - line[i].x;
                    const dy = line[i + 1].y - line[i].y;
                    const len = dx * dx + dy * dy;
                    if (len > longest) {
                        longest = len;
                        mid = .{ .x = (line[i].x + line[i + 1].x) / 2, .y = (line[i].y + line[i + 1].y) / 2 };
                    }
                }
            }
            if (longest < 100) return; // too short to label at this zoom
            var buf: [24]u8 = undefined;
            const label = sndfrm.contourText(&buf, v, self.settings.depth_unit == .feet);
            if (label.len == 0) return;
            const color = self.resolveColor(resolve.contourNumber(self.palette));
            // A contour value is not one of the spec's IMPORTANT text groups.
            if (self.fnt) |*rf| try self.pushText(rf, 0, label, 10, "center", "middle", 0, 0, color, false, 0, mid);
        }
    }

    fn drawSymbol(ctx: *anyopaque, name: rs.SymbolName, at: rs.TilePoint, rot_deg: f64, scale: f64, rot_north: bool, placement: rs.SymbolPlacement, danger_depth: ?f64) rs.Error!void {
        _ = rot_north; // north-up scene: rotation is rot_deg either way
        _ = placement;
        const self = sp(ctx);
        const store = self.store orelse return;
        // Re-gate with the symbol name: ISODGR01 rides its own toggle.
        if (!resolve.visible(&self.cur, name, self.view_scale, self.settings)) return;
        if (!resolve.markVisible(name, self.settings)) return;
        // Live danger swap (mirrors mariner.pointSymbolImage): a danger
        // below the mariner's safety depth draws the subdued DANGER02
        // (OBSTRN07, WRECKS05).
        var eff = name;
        if (danger_depth) |dd| {
            eff = if (dd > self.settings.safety_depth) "DANGER02" else "DANGER01";
        }
        const s = store.get(eff) orelse return; // unknown glyph: skip (the tile
        // path shows QUESMRK1 for unmapped CLASSES; an unmapped symbol NAME is
        // a catalogue gap and drawing nothing beats a wrong mark)
        try self.pushSymbol(.symbol, s, at, rot_deg, scale);
    }

    fn drawSounding(ctx: *anyopaque, depth_m: f64, swept: bool, low_acc: bool, at: rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        const store = self.store orelse return;
        if (!resolve.visible(&self.cur, null, self.view_scale, self.settings)) return;
        // Bold/faint split at the mariner's LIVE safety depth (metres), display
        // value in the mariner's unit — the same composition the tile path
        // bakes as sym_s/sym_g(+_ft) and picks via soundingsIconImage.
        const feet = self.settings.depth_unit == .feet;
        const shown = if (feet) depth_m * sndfrm.M_TO_FT else depth_m;
        const prefix: []const u8 = if (depth_m <= self.settings.safety_depth) "SOUNDS" else "SOUNDG";
        const list = try sndfrm.syms(self.a, prefix, shown, swept, low_acc, feet);
        var it = std.mem.splitScalar(u8, list, ',');
        while (it.next()) |glyph| {
            if (glyph.len == 0) continue;
            // Each digit glyph self-positions by its pivot: draw all at the point.
            if (store.get(glyph)) |s| try self.pushSymbol(.sounding, s, at, 0, sndfrm.SYMBOL_SCALE);
        }
    }

    /// A depth contour's value, composed in the mariner's unit. The catalogue's
    /// SAFCON01 composes metres only, so the emitter hands the raw value here
    /// instead (see Surface.draw_contour_label). The glyphs are the same ones
    /// the rule would have picked — a contour reads identically in metres, and
    /// correctly in feet.
    ///
    /// Drawn on the plain symbol layer, not the sounding one: the sounding
    /// layer carries the mariner's extra sounding multiplier, which a contour
    /// label does not take.
    fn drawContourLabel(ctx: *anyopaque, valdco_m: f64, at: rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        const store = self.store orelse return;
        if (!resolve.visible(&self.cur, null, self.view_scale, self.settings)) return;
        const feet = self.settings.depth_unit == .feet;
        const shown = if (feet) valdco_m * sndfrm.M_TO_FT else valdco_m;
        const list = try sndfrm.safconSyms(self.a, shown, feet);
        var it = std.mem.splitScalar(u8, list, ',');
        while (it.next()) |glyph| {
            if (glyph.len == 0) continue;
            if (store.get(glyph)) |s| try self.pushSymbol(.symbol, s, at, 0, sndfrm.SYMBOL_SCALE);
        }
    }

    /// A figure of a light, on the layer of the lines, below the symbols.
    fn drawFigure(ctx: *anyopaque, fig: *const rs.Figure, at: rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        if (!self.cur_visible) return;
        const x = self.origin.x + @as(f32, @floatFromInt(at.x)) * self.scale;
        const y = self.origin.y + @as(f32, @floatFromInt(at.y)) * self.scale;
        if (!try self.figures.first(self.a, fig, &self.cur, x, y)) return;
        const s = (try figure.symbol(self.a, fig, self.resolveColor(fig.color))) orelse return;
        try self.pushSymbol(.line, &s, at, 0, sndfrm.SYMBOL_SCALE);
    }

    /// Buffer one symbol's styled paths, transformed into canvas space:
    /// symbol-mm geometry relative to the pivot, scaled by `scale` (screen px
    /// per 0.01 mm) x the device scale (supersample + physical multiplier),
    /// rotated, anchored at `at`.
    fn pushSymbol(self: *PixelSurface, layer: OpLayer, s: *const sym.Symbol, at: rs.TilePoint, rot_deg: f64, scale: f64) !void {
        // Soundings get the mariner's extra sounding multiplier — enlarging each
        // digit AND its pivot-baked spacing together; plain symbols do not.
        const dev = if (layer == .sounding) self.devScale() * self.settings.sounding_size_scale else self.devScale();
        const k: f32 = @floatCast(scale * 100.0 * dev);
        const rad: f32 = @floatCast(rot_deg * std.math.pi / 180.0);
        const cosr = @cos(rad);
        const sinr = @sin(rad);
        const ax = self.origin.x + @as(f32, @floatFromInt(at.x)) * self.scale;
        const ay = self.origin.y + @as(f32, @floatFromInt(at.y)) * self.scale;
        for (s.paths) |p| {
            const rings = try self.a.alloc([]const cv.Point, p.contours.len);
            for (p.contours, 0..) |contour, i| {
                const pts = try self.a.alloc(cv.Point, contour.len);
                for (contour, 0..) |c, j| {
                    const lx = (c.x - s.pivot.x) * k;
                    const ly = (c.y - s.pivot.y) * k;
                    pts[j] = .{ .x = ax + lx * cosr - ly * sinr, .y = ay + lx * sinr + ly * cosr };
                }
                rings[i] = pts;
            }
            if (p.fill) |color| try self.push(layer, .{ .fill = .{ .rings = rings, .color = color, .rule = .even_odd } });
            if (p.stroke) |st| try self.push(layer, .{ .stroke = .{ .lines = rings, .width = st.width * k, .dash = null, .color = st.color } });
        }
    }

    /// A dredged area's depth text in the mariner's unit. DredgedArea composes
    /// it in metres only, so the emitter passes the raw value and whatever
    /// followed it (see Surface.draw_depth_text).
    fn drawDepthText(ctx: *anyopaque, value_m: f64, trailer: []const u8, style: *const rs.TextStyle, at: rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        const feet = self.settings.depth_unit == .feet;
        try drawText(ctx, try sndfrm.depthText(self.a, value_m, trailer, feet), style, at);
    }

    fn drawText(ctx: *anyopaque, text: []const u8, style: *const rs.TextStyle, at: rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        if (!self.cur_visible) return;
        if (!resolve.textGroupVisible(style.group, self.settings)) return;
        // The label in the mariner's language. The scene fills style.national
        // and replay reads it back from the tile, so both paths arrive here
        // the same way.
        const shown = rs.labelText(text, style, self.settings.preferred_language, self.settings.official_text);
        const font_px: f32 = @floatCast(if (style.font_size > 0) style.font_size else 12);
        // LocalOffset is millimetres, converted inside pushText at the S-52
        // screen pitch (3.78 px/mm x device scale) — NOT via em units of the
        // font size, which would overshoot the spec offset for a 12px label.
        const ox: f32 = @floatCast(style.offset_x);
        const oy: f32 = @floatCast(style.offset_y);
        // S-52/S-101 text is SOLID (FontBackgroundColor transparent) — the served
        // style deliberately renders no halo; match it. The GlyphRun halo plumbing
        // stays for a future opt-in legibility setting.
        const haloed = false;
        if (self.fnt == null) return;
        const face = self.pickFace(style.weight, style.slant);
        try self.pushText(face.f, face.idx, shown, font_px, if (style.halign.len > 0) style.halign else "center", if (style.valign.len > 0) style.valign else "middle", ox, oy, self.resolveColor(style.color), haloed, style.group, .{
            .x = self.origin.x + @as(f32, @floatFromInt(at.x)) * self.scale,
            .y = self.origin.y + @as(f32, @floatFromInt(at.y)) * self.scale,
        });
    }

    /// The parsed face + its cache index for a label's weight/slant, falling back
    /// to regular when the bold/italic face failed to load.
    /// Glyph-cache face index for the fallback. 0, 1 and 2 are the bundled
    /// regular, bold and italic faces.
    const FALLBACK_FACE_IDX: u32 = 3;

    fn pickFace(self: *PixelSurface, weight: fontmod.Weight, slant: fontmod.Slant) struct { f: *const fontmod.Font, idx: u32 } {
        if (weight == .bold) if (self.fnt_bold) |*b| return .{ .f = b, .idx = 1 };
        if (slant == .italic) if (self.fnt_italic) |*i| return .{ .f = i, .idx = 2 };
        return .{ .f = &self.fnt.?, .idx = 0 };
    }

    fn glyphOutline(self: *PixelSurface, face: *const fontmod.Font, idx: u32, gid: u16) ![]const []const cv.Point {
        const key = (idx << 16) | gid;
        if (self.glyph_cache.get(key)) |hit| return hit;
        const out = try face.outline(self.a, gid);
        try self.glyph_cache.put(self.a, key, out);
        return out;
    }

    /// Shape + buffer one label: glyphs advance left-to-right at `font_px`
    /// (CSS px; device scale applied here), anchored per halign/valign with
    /// MILLIMETRE offsets (S-52 LocalOffset, +y down), optional halo.
    fn pushText(self: *PixelSurface, face: *const fontmod.Font, face_idx: u32, text: []const u8, font_px_css: f32, halign: []const u8, valign: []const u8, ox_mm: f32, oy_mm: f32, color: cv.Color, haloed: bool, group: i64, anchor: cv.Point) !void {
        const f = face;
        const px = font_px_css * @as(f32, @floatCast(self.textDev()));
        if (px <= 1) return;
        const mm_px: f32 = @floatCast(sndfrm.SYMBOL_SCALE * 100.0 * self.textDev());

        // Shape: glyph ids + pen positions (+ the PDF 1000/em advances).
        var gids = std.ArrayList(cv.Glyph).empty;
        // The face each glyph came from, parallel to `gids`. A codepoint the
        // run's face has no glyph for is drawn from the fallback face when one
        // is installed, so a label in another script draws instead of boxes.
        var faces = std.ArrayList(struct { f: *const fontmod.Font, idx: u32 }).empty;
        var pen: f32 = 0;
        var it = (std.unicode.Utf8View.init(text) catch return).iterator();
        while (it.nextCodepoint()) |cp| {
            var gf = f;
            var gidx = face_idx;
            var gid = f.glyphIndex(cp);
            if (gid == 0) {
                if (fontmod.fallback) |*fb| {
                    const fgid = fb.glyphIndex(cp);
                    if (fgid != 0) {
                        gf = fb;
                        gidx = FALLBACK_FACE_IDX;
                        gid = fgid;
                    }
                }
            }
            const adv = gf.advance(gid);
            try gids.append(self.a, .{ .gid = gid, .cp = cp, .x = pen, .w1000 = @intFromFloat(std.math.clamp(@round(adv * 1000.0), 0, 65535)) });
            try faces.append(self.a, .{ .f = gf, .idx = gidx });
            pen += adv * px;
        }
        if (gids.items.len == 0) return;

        const width = pen;
        var x0 = anchor.x + ox_mm * mm_px;
        if (std.mem.eql(u8, halign, "center")) x0 -= width / 2;
        if (std.mem.eql(u8, halign, "right")) x0 -= width;
        var baseline = anchor.y + oy_mm * mm_px;
        if (std.mem.eql(u8, valign, "top")) {
            baseline += f.ascent * px;
        } else if (std.mem.eql(u8, valign, "middle")) {
            baseline += (f.ascent - f.descent) / 2 * px;
        } else { // bottom (and the tile default)
            baseline -= f.descent * px;
        }

        var rings = std.ArrayList([]const cv.Point).empty;
        var bbox = [4]f32{ std.math.floatMax(f32), std.math.floatMax(f32), -std.math.floatMax(f32), -std.math.floatMax(f32) };
        for (gids.items, faces.items) |g, gf| {
            const contours = try self.glyphOutline(gf.f, gf.idx, g.gid);
            for (contours) |contour| {
                const pts = try self.a.alloc(cv.Point, contour.len);
                for (contour, 0..) |p, i| {
                    // em units, y up -> canvas px, y down.
                    pts[i] = .{ .x = x0 + g.x + p.x * px, .y = baseline - p.y * px };
                    bbox[0] = @min(bbox[0], pts[i].x);
                    bbox[1] = @min(bbox[1], pts[i].y);
                    bbox[2] = @max(bbox[2], pts[i].x);
                    bbox[3] = @max(bbox[3], pts[i].y);
                }
                try rings.append(self.a, pts);
            }
        }
        if (rings.items.len == 0) return;
        const halo_w = @as(f32, @floatCast(self.devScale())); // 1 CSS px
        try self.push(.text, .{ .text = .{
            .run = .{
                .rings = rings.items,
                .glyphs = try gids.toOwnedSlice(self.a),
                .origin = .{ .x = x0, .y = baseline },
                .size = px,
                .color = color,
                .halo = if (haloed) self.resolveColor("CHWHT") else null,
                .halo_w = halo_w,
                .text = try self.a.dupe(u8, text),
                .face_idx = face_idx,
            },
            .bbox = .{ bbox[0] - halo_w, bbox[1] - halo_w, bbox[2] + halo_w, bbox[3] + halo_w },
            .group = group,
            .class = self.cur.class,
            .line = .{ .x = anchor.x, .y = anchor.y, .dy_mm = oy_mm, .column = dc.column(halign, valign, ox_mm) },
        } });
    }

    fn endFeature(_: *anyopaque) rs.Error!void {}

    // Paint the sorted, decluttered op list onto any Canvas — the raster and
    // PDF outputs share this exactly (Gate 3's self-consistency by construction).
    fn paintOps(self: *PixelSurface, canvas: cv.Canvas, kept: *const dc.Kept) !void {
        for (self.ops.items) |op| switch (op.kind) {
            .fill => |f| try canvas.fillPath(f.rings, f.color, f.rule),
            .pattern => |p| try canvas.fillPattern(p.rings, p.cell),
            .stroke => |s| try canvas.strokePath(s.lines, s.width, s.dash, s.color),
            .text => |*t| {
                if (!kept.has(op.seq)) continue;
                try canvas.drawGlyphRun(&t.run);
            },
        };
    }

    /// The band and the stripes over a chart that its producer withdrew. They are in
    /// canvas pixels, so each part of the view has them at each zoom. The stripes are
    /// partly clear, and the chart under them stays readable.
    fn drawCancelled(self: *PixelSurface, canvas: cv.Canvas) !void {
        const name = self.cancelled_chart orelse return;
        const w: f32 = @floatFromInt(self.w_px);
        const h: f32 = @floatFromInt(self.h_px);
        const px: f32 = @floatCast(self.textDev());
        const color = self.resolveColor("CHMGD");
        // White is dim at dusk and at night, and this warning must be read. So the text
        // has a color that is brighter than each color of these two palettes.
        const ink = switch (self.palette) {
            .day => self.resolveColor("CHWHT"),
            .dusk => cv.Color{ .r = 0xdd, .g = 0xe7, .b = 0xec },
            .night => cv.Color{ .r = 0xaa, .g = 0xb7, .b = 0xbf },
        };
        var clear = color;
        clear.a = 150;
        // The PDF canvas has no partly clear colors, so its stripes are thinner.
        const width: f32 = if (self.output == .pdf) 1.5 else 3;
        var c: f32 = 22 * px;
        while (c < w + h) : (c += 44 * px) {
            try canvas.strokePath(&.{&.{ .{ .x = 0, .y = c }, .{ .x = c, .y = 0 } }}, width * px, null, clear);
        }

        const texts = [_]struct { text: []const u8, size: f32, face: u32, y: f32 }{
            .{ .text = "CANCELLED CHART", .size = 20, .face = 1, .y = 20 },
            .{
                .text = try std.fmt.allocPrint(self.a, "{s} is withdrawn. Do not use it to navigate.", .{if (name.len > 0) name else "The chart"}),
                .size = 16,
                .face = 0,
                .y = 43,
            },
        };
        var runs: [texts.len]?Op = @splat(null);
        // The band is at most a third of the picture, and its text fits the width.
        var fit: f32 = @min(1, h / (3 * 58 * px));
        for (0..2) |pass| {
            for (texts, &runs) |t, *run| {
                const face = if (t.face == 1) &(self.fnt_bold orelse continue) else &(self.fnt orelse continue);
                const n = self.ops.items.len;
                try self.pushText(face, t.face, t.text, t.size * fit, "left", "middle", 0, 0, ink, false, 0, .{ .x = 14 * px * fit, .y = t.y * px * fit });
                run.* = if (self.ops.items.len > n) self.ops.pop() else null;
                if (pass == 0) if (run.*) |r| {
                    fit = @min(fit, fit * (w - 14 * px * fit) / r.kind.text.bbox[2]);
                };
            }
        }
        const y = 58 * px * fit;
        try canvas.fillPath(&.{&.{ .{ .x = 0, .y = 0 }, .{ .x = w, .y = 0 }, .{ .x = w, .y = y }, .{ .x = 0, .y = y } }}, color, .nonzero);
        for (&runs) |*run| if (run.*) |*r| try canvas.drawGlyphRun(&r.kind.text.run);
    }

    // Paint the selection HIGHLIGHT (if any) over the finished chart: a ring +
    // crosshair reticle at the feature's anchor and, for a line/area, a dashed
    // box around its extent. A hi-vis amber core over a near-black halo so it
    // reads against any S-52 shade. Canvas-space; a no-op when unset, so every
    // ordinary render is untouched.
    fn drawHighlight(self: *PixelSurface, canvas: cv.Canvas) !void {
        const hl = self.highlight orelse return;
        const md: f32 = @floatFromInt(@min(self.w_px, self.h_px));
        const r = std.math.clamp(md * 0.055, 12.0, 64.0); // ring radius
        const gap = r * 0.42; // crosshair centre gap (the feature stays visible)
        const arm = r * 1.85; // crosshair half-length
        const core_w = std.math.clamp(md * 0.006, 1.5, 4.0);
        const halo_w = core_w + std.math.clamp(md * 0.005, 1.5, 3.5);

        // Reticle: a closed ring + four radial ticks (N/S/E/W).
        const N = 48;
        var ring: [N + 1]cv.Point = undefined;
        for (0..N + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) * (2.0 * std.math.pi / @as(f32, N));
            ring[i] = .{ .x = hl.cx + r * @cos(t), .y = hl.cy + r * @sin(t) };
        }
        const up = [_]cv.Point{ .{ .x = hl.cx, .y = hl.cy - gap }, .{ .x = hl.cx, .y = hl.cy - arm } };
        const dn = [_]cv.Point{ .{ .x = hl.cx, .y = hl.cy + gap }, .{ .x = hl.cx, .y = hl.cy + arm } };
        const lf = [_]cv.Point{ .{ .x = hl.cx - gap, .y = hl.cy }, .{ .x = hl.cx - arm, .y = hl.cy } };
        const rt = [_]cv.Point{ .{ .x = hl.cx + gap, .y = hl.cy }, .{ .x = hl.cx + arm, .y = hl.cy } };
        const reticle = [_][]const cv.Point{ &ring, &up, &dn, &lf, &rt };

        // Halo (wide, dark) first, bright core last so the core sits inside it.
        try canvas.strokePath(&reticle, halo_w, null, HL_HALO);

        // Line/area extent box (dashed), padded a hair outside the geometry.
        if (hl.bbox) |b| {
            const pad = r * 0.25;
            const box = [_]cv.Point{
                .{ .x = b[0] - pad, .y = b[1] - pad },
                .{ .x = b[2] + pad, .y = b[1] - pad },
                .{ .x = b[2] + pad, .y = b[3] + pad },
                .{ .x = b[0] - pad, .y = b[3] + pad },
                .{ .x = b[0] - pad, .y = b[1] - pad },
            };
            const boxlines = [_][]const cv.Point{&box};
            const dash = [2]f32{ 9.0 * core_w, 6.0 * core_w };
            try canvas.strokePath(&boxlines, halo_w, dash, HL_HALO);
            try canvas.strokePath(&boxlines, core_w, dash, HL_CORE);
        }
        try canvas.strokePath(&reticle, core_w, null, HL_CORE);
    }

    /// Paint the buffered ops onto the current page of `pc`, in paint order,
    /// with every label kept and no page background. A caller that lays out
    /// a document (the catalogue sheet) places each label in its own space,
    /// so the declutter pass has nothing to settle. The scene is not finished:
    /// the caller calls pc.newPage and pc.finish.
    /// Fill `rings` with a pattern cell that the caller supplies, at the
    /// priority of the current feature. The cell keeps its own phase (ox, oy).
    pub fn fillPatternCell(self: *PixelSurface, rings: []const []const rs.TilePoint, cell: *const cv.Pattern) !void {
        if (!self.cur_visible) return;
        try self.push(.pattern, .{ .pattern = .{ .rings = try self.toCanvas(rings), .cell = cell } });
    }

    pub fn paintPdfPage(self: *PixelSurface, pc: *pdf.PdfCanvas) !void {
        var kept = dc.Kept{};
        defer kept.deinit(self.a);
        for (self.ops.items) |op| {
            if (op.kind == .text) try kept.ids.put(self.a, op.seq, {});
        }
        std.mem.sort(Op, self.ops.items, self.settings.imageBeneath(), orderLt);
        try self.paintOps(pc.asCanvas(), &kept);
    }

    /// The pattern for no data over the whole page, under the chart: grey alone
    /// does not say that nobody knows what is here (S-52 PresLib 10.1.8). A
    /// picture with a ground of its own is no view of a chart, and has none.
    fn drawNoData(self: *PixelSurface, canvas: cv.Canvas) !void {
        if (self.bg_token != null) return;
        const store = self.store orelse return;
        const ppm: f32 = @floatCast(sndfrm.SYMBOL_SCALE * 100.0 * self.devScale());
        const cell = store.getPattern("NODATA03", ppm) orelse return;
        const w: f32 = @floatFromInt(self.w_px);
        const h: f32 = @floatFromInt(self.h_px);
        const page = [_]cv.Point{ .{ .x = 0, .y = 0 }, .{ .x = w, .y = 0 }, .{ .x = w, .y = h }, .{ .x = 0, .y = h } };
        try canvas.fillPattern(&.{&page}, try self.onChart(cell));
    }

    fn paintRaster(self: *PixelSurface, rc: *raster.RasterCanvas, kept: *const dc.Kept) !void {
        const canvas = rc.asCanvas();
        try self.drawNoData(canvas);
        try self.paintOps(canvas, kept);
        try self.drawCancelled(canvas);
        try self.drawHighlight(canvas);
    }

    fn endScene(ctx: *anyopaque, out: Allocator) rs.Error![]u8 {
        const self = sp(ctx);
        // Label declutter, through the shared pool (render/declutter.zig owns the
        // whole policy). Only text competes: symbols and soundings all draw, and
        // text is drawn last, over them. Candidates go in by EMISSION order — the
        // SENC sequence the pool settles peers by — never by paint order.
        var pool = dc.Pool{};
        defer pool.deinit(self.a);
        for (self.ops.items) |op| {
            if (op.kind != .text) continue;
            const b = op.kind.text.bbox;
            // A label outside of the picture takes no space from one inside.
            if (b[2] <= 0 or b[3] <= 0 or b[0] >= @as(f32, @floatFromInt(self.w_px)) or b[1] >= @as(f32, @floatFromInt(self.h_px))) continue;
            try pool.addLine(self.a, op.seq, op.kind.text.group, op.kind.text.class, op.kind.text.run.text, .{ .x0 = b[0], .y0 = b[1], .x1 = b[2], .y1 = b[3] }, op.kind.text.line);
        }
        // Canvas px include the device scale (supersample x physical), so the
        // reference spacing scales with it.
        var kept = try pool.resolve(self.a, dc.REPEAT_PX * self.devScale());
        defer kept.deinit(self.a);

        // Paint order = (DrawingPriority, emission order). See OpLayer for why
        // geometry class is NOT a key.
        std.mem.sort(Op, self.ops.items, self.settings.imageBeneath(), orderLt);

        if (self.retain) |f| {
            f.background = self.resolveColor(self.bg_token orelse "NODTA");
            var rc = f.recorder(self.a);
            defer rc.deinit();
            try self.paintRaster(&rc, &kept);
            return out.alloc(u8, 0);
        }
        switch (self.output) {
            .png, .ppm => {
                var rc = try raster.RasterCanvas.init(self.a, self.w_px, self.h_px);
                defer rc.deinit();
                // NODTA under everything (S-52 no-data); the palette picks the shade.
                // The isolated-feature thumbnail overrides this via bg_token.
                rc.clear(self.resolveColor(self.bg_token orelse "NODTA"));
                try self.paintRaster(&rc, &kept);
                if (self.output == .ppm) return encodePpm(out, rc.px, rc.w, rc.h);
                return png.encodeRgba(out, rc.px, rc.w, rc.h);
            },
            .pdf => {
                var pc = pdf.PdfCanvas.init(self.a, self.w_px, self.h_px);
                pc.font_data = fontmod.notosans; // labels become REAL text objects
                const canvas = pc.asCanvas();
                // NODTA page background.
                const bg = [_]cv.Point{
                    .{ .x = 0, .y = 0 },
                    .{ .x = @floatFromInt(self.w_px), .y = 0 },
                    .{ .x = @floatFromInt(self.w_px), .y = @floatFromInt(self.h_px) },
                    .{ .x = 0, .y = @floatFromInt(self.h_px) },
                };
                const bg_rings = [_][]const cv.Point{&bg};
                try canvas.fillPath(&bg_rings, self.resolveColor(self.bg_token orelse "NODTA"), .nonzero);
                try self.drawNoData(canvas);
                try self.paintOps(canvas, &kept);
                try self.drawCancelled(canvas);
                try self.drawHighlight(canvas);
                return pc.finish(out);
            },
            .callback => {
                // Forward every resolved, flattened primitive to the C paint
                // table (pixel space, endScene paint order). No bytes returned.
                var cc = cb_canvas.CbCanvas.init(self.a, self.cb.?);
                const canvas = cc.asCanvas();
                // NODTA background as a full-canvas fill, first (base layer).
                const bg = [_]cv.Point{
                    .{ .x = 0, .y = 0 },
                    .{ .x = @floatFromInt(self.w_px), .y = 0 },
                    .{ .x = @floatFromInt(self.w_px), .y = @floatFromInt(self.h_px) },
                    .{ .x = 0, .y = @floatFromInt(self.h_px) },
                };
                const bg_rings = [_][]const cv.Point{&bg};
                try canvas.fillPath(&bg_rings, self.resolveColor(self.bg_token orelse "NODTA"), .nonzero);
                try self.drawNoData(canvas);
                try self.paintOps(canvas, &kept);
                try self.drawCancelled(canvas);
                return out.alloc(u8, 0);
            },
        }
    }
};

// ---- tests -------------------------------------------------------------------

const test_profile =
    \\<palette name="Day">
    \\ <item token="NODTA"><srgb><red>160</red><green>160</green><blue>160</blue></srgb></item>
    \\ <item token="DEPVS"><srgb><red>180</red><green>210</green><blue>230</blue></srgb></item>
    \\ <item token="CHBLK"><srgb><red>0</red><green>0</green><blue>0</blue></srgb></item>
    \\</palette>
;

// Every depth shade, so a swapped band is distinguishable from the baked token.
const depth_profile =
    \\<palette name="Day">
    \\ <item token="DEPIT"><srgb><red>1</red><green>1</green><blue>1</blue></srgb></item>
    \\ <item token="DEPVS"><srgb><red>2</red><green>2</green><blue>2</blue></srgb></item>
    \\ <item token="DEPMS"><srgb><red>3</red><green>3</green><blue>3</blue></srgb></item>
    \\ <item token="DEPMD"><srgb><red>4</red><green>4</green><blue>4</blue></srgb></item>
    \\ <item token="DEPDW"><srgb><red>5</red><green>5</green><blue>5</blue></srgb></item>
    \\</palette>
;

// The bug this pins: the S-101 rules bake a depth area's fill token against the
// FIXED bake context (safety/deep 30 m), so the surface was painting that shade no
// matter what the mariner's contours were — deep water never reached DEPDW, and
// moving a contour did nothing. A depth area must re-shade from the DRVAL range the
// scene hands fillArea. (VectorSurface does the same swap for GPU hosts.)
test "PixelSurface: a depth area shades from the MARINER's contours, not the baked token" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var colors = try resolve.Colors.init(a, depth_profile);
    const ring = [_]rs.TilePoint{ .{ .x = 0, .y = 0 }, .{ .x = 64, .y = 0 }, .{ .x = 64, .y = 64 } };
    const rings = [_][]const rs.TilePoint{&ring};

    // One 12–20 m area, portrayed by the rules as DEPMS (the bake context's 2/30/30
    // bands put every depth under 30 m in the middle shade). The mariner decides.
    const fillOnce = struct {
        fn go(al: Allocator, cols: *const resolve.Colors, m: *const resolve.Settings, rr: []const []const rs.TilePoint, depth: ?rs.DepthRange) !cv.Color {
            var ps = PixelSurface.init(al, cols, .day, m, 14.0, 0, 64, 64);
            const surf = ps.asSurface();
            try surf.beginScene(14);
            const meta = rs.FeatureMeta{ .class = "DEPARE", .display_category = 0 };
            try surf.beginFeature(&meta);
            try surf.fillArea("DEPMS", rr, depth);
            try surf.endFeature();
            try std.testing.expectEqual(@as(usize, 1), ps.ops.items.len);
            return ps.ops.items[0].kind.fill.color;
        }
    }.go;

    const dr = rs.DepthRange{ .d1 = 12, .d2 = 20 };

    // Four shades (shallow 2 / safety 10 / deep 30): 12 m is past the safety
    // contour but not the deep one -> medium-deep, NOT the baked DEPMS.
    const std_m = resolve.Settings{ .shallow_contour = 2, .safety_contour = 10, .deep_contour = 30, .four_shade_water = true };
    try std.testing.expectEqual(@as(u8, 4), (try fillOnce(a, &colors, &std_m, &rings, dr)).r); // DEPMD

    // The mariner pulls the deep contour in to 10 m: the SAME area is now deep
    // water. This is the shade that could never appear before.
    const deep_m = resolve.Settings{ .shallow_contour = 2, .safety_contour = 5, .deep_contour = 10, .four_shade_water = true };
    try std.testing.expectEqual(@as(u8, 5), (try fillOnce(a, &colors, &deep_m, &rings, dr)).r); // DEPDW

    // Two-shade water: the safety contour is the only split, so 12 m reads deep.
    const two_m = resolve.Settings{ .safety_contour = 10, .deep_contour = 30, .four_shade_water = false };
    try std.testing.expectEqual(@as(u8, 5), (try fillOnce(a, &colors, &two_m, &rings, dr)).r); // DEPDW

    // A non-depth area (no DRVAL range) still takes its baked token, untouched.
    try std.testing.expectEqual(@as(u8, 3), (try fillOnce(a, &colors, &std_m, &rings, null)).r); // DEPMS
}

test "PixelSurface: resolves tokens, gates SCAMIN, sorts by display_priority" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var colors = try resolve.Colors.init(a, test_profile);
    const settings = resolve.Settings{};
    var ps = PixelSurface.init(a, &colors, .day, &settings, 14.0, 0, 64, 64);
    const surf = ps.asSurface();

    try surf.beginScene(14);

    // Low-prio full-cover fill, emitted FIRST but painted UNDER the later
    // higher-prio one? No — higher prio paints LATER (on top). Emit the
    // high-prio fill first to prove sorting reorders it above.
    const big = [_]rs.TilePoint{ .{ .x = 0, .y = 0 }, .{ .x = 64, .y = 0 }, .{ .x = 64, .y = 64 }, .{ .x = 0, .y = 64 } };
    const rings = [_][]const rs.TilePoint{&big};

    const hi = rs.FeatureMeta{ .display_priority = 8 };
    try surf.beginFeature(&hi);
    try surf.fillArea("DEPVS", &rings, null);
    try surf.endFeature();

    const lo = rs.FeatureMeta{ .display_priority = 2 };
    try surf.beginFeature(&lo);
    try surf.fillArea("CHBLK", &rings, null);
    try surf.endFeature();

    // A SCAMIN 1:30000 feature at zoom 10 (it shows from 14.27): dropped entirely.
    var ps_low = PixelSurface.init(a, &colors, .day, &settings, 10.0, 0, 64, 64);
    const surf_low = ps_low.asSurface();
    const gated = rs.FeatureMeta{ .display_priority = 9, .scamin = 30000 };
    try surf_low.beginFeature(&gated);
    try surf_low.fillArea("CHBLK", &rings, null);
    try std.testing.expectEqual(@as(usize, 0), ps_low.ops.items.len);

    const bytes = try surf.endScene(a);
    // Decode-free check: PNG signature + the sort left DEPVS (prio 8) on top —
    // verify via the op order after endScene's sort.
    try std.testing.expectEqualSlices(u8, &.{ 0x89, 'P', 'N', 'G' }, bytes[0..4]);
    try std.testing.expectEqual(@as(i64, 2), ps.ops.items[0].prio);
    try std.testing.expectEqual(@as(i64, 8), ps.ops.items[1].prio);
}

test "PixelSurface: a see-through fill has one color at the borders of the tiles" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, test_profile);
    defer colors.deinit(a);
    const settings = resolve.Settings{};
    const none = dc.Kept{};
    // An area over four tiles, with a hole over the corner that they share. The
    // fill of a tile goes 64 units past its border.
    const lo = -tile.BUFFER;
    const hi = tile.EXTENT + tile.BUFFER;
    const full = [_]rs.TilePoint{ .{ .x = lo, .y = lo }, .{ .x = hi, .y = lo }, .{ .x = hi, .y = hi }, .{ .x = lo, .y = hi } };
    var prng = std.Random.DefaultPrng.init(100);
    for (0..60) |i| {
        // The borders at each part of a pixel, half pixels too, and tiles of
        // each size that a view has.
        const f: f32 = if (i % 6 == 0) 0.5 else prng.random().float(f32);
        const size: f32 = if (i % 5 == 0) 64 else 45.3 + 45 * prng.random().float(f32);
        for ([_][]const u8{ "CHBLK,0.75", "CHBLK,0.5", "CHBLK" }) |token| {
            var ps = PixelSurface.initView(a, &colors, .day, &settings, 12, 0, 60, 60, size, tile.EXTENT);
            const surf = ps.asSurface();
            for (0..2) |ty| for (0..2) |tx| {
                ps.setOrigin(30 + f - size + size * @as(f32, @floatFromInt(tx)), 30 + f - size + size * @as(f32, @floatFromInt(ty)));
                // The hole has the other winding. It is 256 units to each side.
                const hx: i32 = if (tx == 0) tile.EXTENT else 0;
                const hy: i32 = if (ty == 0) tile.EXTENT else 0;
                const hole = [_]rs.TilePoint{
                    .{ .x = @max(hx - 256, lo), .y = @max(hy - 256, lo) }, .{ .x = @max(hx - 256, lo), .y = @min(hy + 256, hi) },
                    .{ .x = @min(hx + 256, hi), .y = @min(hy + 256, hi) }, .{ .x = @min(hx + 256, hi), .y = @max(hy - 256, lo) },
                };
                try surf.beginFeature(&.{ .class = "TSEZNE" });
                try surf.fillArea(token, &.{ &full, &hole }, null);
            };
            var rc = try raster.RasterCanvas.init(a, 60, 60);
            rc.clear(ps.resolveColor("NODTA"));
            try ps.paintOps(rc.asCanvas(), &none);
            const at = struct {
                fn px(c: *const raster.RasterCanvas, x: usize, y: usize) [3]u8 {
                    return c.px[(y * 60 + x) * 4 ..][0..3].*;
                }
            }.px;
            errdefer std.debug.print("{s}: border at {d}, tile {d}\n", .{ token, 30 + f, size });
            const want = at(&rc, 2, 2);
            try std.testing.expect(!std.meta.eql(want, [3]u8{ 160, 160, 160 }));
            for (0..60) |y| for (0..60) |x| {
                // Outside of the hole and its edge.
                const m = size / 16 + 2;
                const fx = @abs(@as(f32, @floatFromInt(x)) + 0.5 - 30 - f);
                const fy = @abs(@as(f32, @floatFromInt(y)) + 0.5 - 30 - f);
                if (fx < m and fy < m) continue;
                try std.testing.expectEqual(want, at(&rc, x, y));
            };
            // The hole shows the ground.
            try std.testing.expectEqual([3]u8{ 160, 160, 160 }, at(&rc, 30, 30));
        }
    }
}

test "PixelSurface: unknown token falls back magenta, the dashes keep their length for each pen" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var colors = try resolve.Colors.init(a, test_profile);
    const settings = resolve.Settings{};
    var ps = PixelSurface.init(a, &colors, .day, &settings, 14.0, 0, 64, 4096);
    const surf = ps.asSurface();

    const line = [_]rs.TilePoint{ .{ .x = 0, .y = 2048 }, .{ .x = 4096, .y = 2048 } };
    const lines = [_][]const rs.TilePoint{&line};
    const meta = rs.FeatureMeta{ .display_priority = 5 };
    try surf.beginFeature(&meta);
    try surf.strokeLine("NOSUCH", 2, .dashed, &lines, null);
    try surf.endFeature();

    const op = ps.ops.items[0].kind.stroke;
    try std.testing.expectEqual(FALLBACK, op.color);
    // Stroke width scales with the device scale (64px canvas = 0.25x the 256
    // baseline): 2 CSS px -> 0.5 device px.
    try std.testing.expectEqual(@as(f32, 0.5), op.width);
    // A dash is 3.6 mm of 5.4 mm, and a dot 0.6 mm of 1.8 mm, at 96 px per inch.
    for ([_]f64{ 1, 4 }) |pen| {
        for ([_]rs.Dash{ .dashed, .dotted, .solid }, [_]?[2]f32{ .{ 3.6, 1.8 }, .{ 0.6, 1.2 }, null }) |dash, want| {
            try surf.strokeLine("CHBLK", pen, dash, &lines, null);
            const got = ps.ops.items[ps.ops.items.len - 1].kind.stroke.dash;
            if (want) |mm| {
                for (mm, got.?) |m, px| try std.testing.expectApproxEqAbs(m / 25.4 * 96 / 4, px, 1e-3);
            } else try std.testing.expect(got == null);
        }
    }
    // 4096-extent geometry landed in 64px space.
    try std.testing.expectEqual(@as(f32, 32), op.lines[0][1].y);
    try std.testing.expectEqual(@as(f32, 64), op.lines[0][1].x);
}

test "PixelSurface: a place with no chart has the pattern for no data, under the chart" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const Fake = struct {
        cell: cv.Pattern,
        asked: usize = 0,
        const vt = sym.SymbolStore.VTable{ .get = get, .getPattern = getPattern };
        fn get(_: *anyopaque, _: []const u8) ?*const sym.Symbol {
            return null;
        }
        fn getPattern(ctx: *anyopaque, name: []const u8, _: f32) ?*const cv.Pattern {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            if (!std.mem.eql(u8, name, "NODATA03")) return null;
            self.asked += 1;
            return &self.cell;
        }
    };
    // A row of dashes, two pixels wide and two apart.
    var fake = Fake{ .cell = .{ .w = 4, .h = 1, .rgba = &.{ 1, 2, 3, 255, 1, 2, 3, 255, 0, 0, 0, 0, 0, 0, 0, 0 } } };
    var colors = try resolve.Colors.init(a, test_profile);
    const settings = resolve.Settings{};
    for ([_]?[]const u8{ null, "DEPVS" }) |ground| {
        var ps = PixelSurface.init(a, &colors, .day, &settings, 14.0, 0, 256, tile.EXTENT);
        ps.store = .{ .ptr = &fake, .vtable = &Fake.vt };
        ps.output = .ppm;
        ps.bg_token = ground;
        const surf = ps.asSurface();
        try surf.beginFeature(&.{ .class = "LNDARE" });
        const half = tile.EXTENT / 2;
        const left = [_]rs.TilePoint{ .{ .x = 0, .y = 0 }, .{ .x = half, .y = 0 }, .{ .x = half, .y = tile.EXTENT }, .{ .x = 0, .y = tile.EXTENT } };
        try surf.fillArea("CHBLK", &.{&left}, null);
        try surf.endFeature();
        const ppm = try surf.endScene(a);
        const px = ppm[ppm.len - 256 * 256 * 3 ..];
        var dashes = [2]usize{ 0, 0 };
        var grey: usize = 0;
        for (0..256 * 256) |i| {
            const c = px[i * 3 ..][0..3].*;
            if (std.meta.eql(c, [3]u8{ 1, 2, 3 })) dashes[(i % 256) / 128] += 1;
            if (std.meta.eql(c, [3]u8{ 160, 160, 160 })) grey += 1;
        }
        // A picture of one object has a ground of its own, and no pattern.
        const want: usize = if (ground == null) 256 * 64 else 0;
        try std.testing.expectEqual([2]usize{ 0, want }, dashes);
        try std.testing.expectEqual(want, grey);
    }
    try std.testing.expectEqual(@as(usize, 1), fake.asked);
}

test "drawSymbol: pivot/scale/rotate transform, even-odd fill, danger swap, sounding digits" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    // Fake store: one 2x2mm square with pivot at its centre, named for every
    // lookup this test makes (symbol, danger variants, sounding digit glyphs).
    const Fake = struct {
        square: sym.Symbol,
        hits: std.ArrayList([]const u8),
        alloc: Allocator,
        const vt = sym.SymbolStore.VTable{ .get = get, .getPattern = getPattern };
        fn getPattern(_: *anyopaque, _: []const u8, _: f32) ?*const cv.Pattern {
            return null;
        }
        fn get(ctx: *anyopaque, name: []const u8) ?*const sym.Symbol {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.hits.append(self.alloc, self.alloc.dupe(u8, name) catch return null) catch return null;
            return &self.square;
        }
    };
    const ring = [_]cv.Point{ .{ .x = -1, .y = -1 }, .{ .x = 1, .y = -1 }, .{ .x = 1, .y = 1 }, .{ .x = -1, .y = 1 } };
    const contours = [_][]const cv.Point{&ring};
    var fake = Fake{
        .square = .{
            .paths = &.{.{ .fill = .{ .r = 10, .g = 20, .b = 30 }, .contours = &contours }},
            .pivot = .{ .x = 0, .y = 0 },
        },
        .hits = .empty,
        .alloc = a,
    };

    var colors = try resolve.Colors.init(a, test_profile);
    const settings = resolve.Settings{ .display_other = true, .safety_depth = 10 };
    var ps = PixelSurface.init(a, &colors, .day, &settings, 14.0, 0, 256, 256);
    ps.store = .{ .ptr = &fake, .vtable = &Fake.vt };
    const surf = ps.asSurface();

    const meta = rs.FeatureMeta{ .display_priority = 9 };
    try surf.beginFeature(&meta);
    // A symbol of the catalogue is in mm: 96 px in an inch at 256px; 90° rotation.
    const mm: f32 = 96.0 / 25.4;
    try surf.drawSymbol("BOYLAT13", .{ .x = 128, .y = 128 }, 90, sndfrm.SYMBOL_SCALE, false, .point, null);
    try surf.endFeature();
    try std.testing.expectEqual(@as(usize, 1), ps.ops.items.len);
    const fill = ps.ops.items[0].kind.fill;
    try std.testing.expectEqual(cv.FillRule.even_odd, fill.rule);
    // (-1,-1)mm, rotated 90° -> (1,-1)mm + anchor(128,128).
    try std.testing.expectApproxEqAbs(128 + mm, fill.rings[0][0].x, 1e-2);
    try std.testing.expectApproxEqAbs(128 - mm, fill.rings[0][0].y, 1e-2);

    // Danger swap: deeper than the safety depth of 10 m -> DANGER02.
    try surf.beginFeature(&meta);
    try surf.drawSymbol("DANGER01", .{ .x = 10, .y = 10 }, 0, sndfrm.SYMBOL_SCALE, false, .point, 15.0);
    try surf.drawSymbol("DANGER01", .{ .x = 10, .y = 10 }, 0, sndfrm.SYMBOL_SCALE, false, .point, 5.0);
    try surf.endFeature();
    try std.testing.expectEqualStrings("DANGER02", fake.hits.items[1]);
    try std.testing.expectEqualStrings("DANGER01", fake.hits.items[2]);

    // Sounding: 4.5 m <= safety depth -> bold SOUNDS digits 14 + 55.
    try surf.beginFeature(&meta);
    try surf.drawSounding(4.5, false, false, .{ .x = 50, .y = 50 });
    try surf.endFeature();
    try std.testing.expectEqualStrings("SOUNDS14", fake.hits.items[3]);
    try std.testing.expectEqualStrings("SOUNDS55", fake.hits.items[4]);
    // 54 m deep -> faint SOUNDG digits.
    try surf.beginFeature(&meta);
    try surf.drawSounding(54.0, false, false, .{ .x = 60, .y = 60 });
    try surf.endFeature();
    try std.testing.expectEqualStrings("SOUNDG15", fake.hits.items[5]);
    try std.testing.expectEqualStrings("SOUNDG04", fake.hits.items[6]);
}

test "PixelSurface: the size of a mark does not follow the zoom" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, test_profile);
    const settings = resolve.Settings{};
    for ([_]f64{ 14.0, 14.4, 14.49, 14.5, 14.75, 13.9 }) |zoom| {
        for ([_]f64{ 1, 2 }) |dpr| {
            // The size of a tile in a view (scene.generateView).
            const per_tile = tile.viewTilePx(zoom) * dpr;
            var ps = PixelSurface.initView(a, &colors, .day, &settings, zoom, 0, 512, 512, @floatCast(per_tile), 4096);
            try std.testing.expectApproxEqRel(dpr, ps.devScale(), 1e-6);
            // The period of a complex line style is in tile units: on the canvas
            // it is as long as on a 256 px tile at a whole zoom.
            const on_canvas = 40.0 * 4096.0 / 256.0 * PixelSurface.sizeScale(&ps) * ps.scale;
            try std.testing.expectApproxEqRel(40.0 * dpr, on_canvas, 1e-6);
        }
    }
}

test "PixelSurface: the density of the screen makes marks, text and line periods larger" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, test_profile);
    const plain = resolve.Settings{ .size_scale = 1.5, .text_size_scale = 1.2 };
    var dense = plain;
    dense.device_scale = 2;
    const per_tile: f32 = @floatCast(tile.viewTilePx(14));
    var one = PixelSurface.initView(a, &colors, .day, &plain, 14, 0, 512, 512, per_tile, 4096);
    var two = PixelSurface.initView(a, &colors, .day, &dense, 14, 0, 512, 512, per_tile, 4096);
    try std.testing.expectApproxEqRel(2 * one.devScale(), two.devScale(), 1e-9);
    try std.testing.expectApproxEqRel(2 * one.textDev(), two.textDev(), 1e-9);
    try std.testing.expectApproxEqRel(2 * PixelSurface.sizeScale(&one), PixelSurface.sizeScale(&two), 1e-9);
}

test "drawText: shaping, group gate, halo, and collision declutter" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var colors = try resolve.Colors.init(a, test_profile);
    const settings = resolve.Settings{};
    var ps = PixelSurface.init(a, &colors, .day, &settings, 14.0, 0, 256, 256);
    const surf = ps.asSurface();

    // A named label (group 26, text_names on) at prio 9.
    const hi = rs.FeatureMeta{ .display_priority = 9 };
    try surf.beginFeature(&hi);
    const style = rs.TextStyle{ .color = "CHBLK", .font_size = 12, .halign = "left", .valign = "bottom", .offset_x = 0, .offset_y = 0, .group = 26 };
    try surf.drawText("Reef 12", &style, .{ .x = 100, .y = 100 });
    try surf.endFeature();
    try std.testing.expectEqual(@as(usize, 1), ps.ops.items.len);
    const t = ps.ops.items[0].kind.text;
    try std.testing.expect(t.run.rings.len >= 6); // R,e,e,f,1,2 (space has none)
    try std.testing.expect(t.run.glyphs.len == 7); // incl. the space glyph
    try std.testing.expect(t.run.halo == null); // S-52: solid text, no halo
    try std.testing.expect(t.bbox[2] > t.bbox[0] and t.bbox[3] > t.bbox[1]);
    try std.testing.expect(t.bbox[0] >= 99); // halign left: extends right of x=100

    // Same spot, same text group (both Other text): peers, so the SENC sequence
    // settles it and the label emitted FIRST keeps the space. The feature draw
    // priority is deliberately not consulted — see declutter.zig.
    const lo = rs.FeatureMeta{ .display_priority = 3 };
    try surf.beginFeature(&lo);
    try surf.drawText("Overlap", &style, .{ .x = 102, .y = 101 });
    try surf.endFeature();
    // A light description with the toggle OFF: gated before buffering.
    const no_lights = resolve.Settings{ .show_light_descriptions = false };
    var ps2 = PixelSurface.init(a, &colors, .day, &no_lights, 14.0, 0, 256, 256);
    const lstyle = rs.TextStyle{ .color = "CHBLK", .font_size = 11, .halign = "left", .valign = "bottom", .offset_x = 0, .offset_y = 0, .group = 23 };
    try ps2.asSurface().beginFeature(&hi);
    try ps2.asSurface().drawText("Fl R 4s", &lstyle, .{ .x = 10, .y = 10 });
    try std.testing.expectEqual(@as(usize, 0), ps2.ops.items.len);

    const bytes = try surf.endScene(a);
    try std.testing.expectEqualSlices(u8, &.{ 0x89, 'P', 'N', 'G' }, bytes[0..4]);
    // Both labels are BUFFERED (the collision set is internal to endScene, which
    // paints only the survivor — "Reef 12", the earlier peer). declutter.zig's
    // own tests pin the ranking; here we pin that text still buffers and paints.
    try std.testing.expectEqual(@as(usize, 2), ps.ops.items.len);
}

test "PixelSurface: the number on a contour has a color of the palette" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const profile = "<palette name=\"Night\"><item token=\"SNDG2\"><srgb><red>54</red><green>65</green><blue>71</blue></srgb></item></palette>";
    var colors = try resolve.Colors.init(a, profile);
    const settings = resolve.Settings{};
    var ps = PixelSurface.init(a, &colors, .night, &settings, 14.0, 0, 256, 256);
    const surf = ps.asSurface();
    try surf.beginFeature(&.{});
    const line = [_]rs.TilePoint{ .{ .x = 0, .y = 2048 }, .{ .x = 4096, .y = 2048 } };
    try surf.strokeLine("DEPCN", 1, .solid, &.{&line}, 5);
    try surf.endFeature();
    const text = ps.ops.items[ps.ops.items.len - 1].kind.text;
    try std.testing.expectEqual(cv.Color{ .r = 54, .g = 65, .b = 71 }, text.run.color);
}

test "a label outside of the picture does not hide the same text inside" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, test_profile);
    const style = rs.TextStyle{ .color = "CHBLK", .font_size = 12, .halign = "left", .valign = "bottom", .offset_x = 0, .offset_y = 0, .group = 26 };
    const picture = struct {
        fn of(al: Allocator, cols: *const resolve.Colors, st: *const rs.TextStyle, xs: []const i32) ![]u8 {
            const settings = resolve.Settings{};
            var ps = PixelSurface.init(al, cols, .day, &settings, 14.0, 0, 256, 256);
            const surf = ps.asSurface();
            for (xs) |x| {
                try surf.beginFeature(&.{});
                try surf.drawText("090 deg", st, .{ .x = x, .y = 100 });
                try surf.endFeature();
            }
            return surf.endScene(al);
        }
    }.of;
    const alone = try picture(a, &colors, &style, &.{20});
    try std.testing.expectEqualSlices(u8, alone, try picture(a, &colors, &style, &.{ -90, 20 }));
    // The control: a label in the picture hides the second one of the same text.
    try std.testing.expect(!std.mem.eql(u8, alone, try picture(a, &colors, &style, &.{ 100, 20 })));
}

test "drawHighlight: reticle straddles the anchor, bbox adds a dashed box, hi-vis colours" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    // A recording Canvas: each strokePath call's colour, dash flag, and the
    // bounding box of every point it drew.
    const Rec = struct { color: cv.Color, dashed: bool, minx: f32, miny: f32, maxx: f32, maxy: f32 };
    const Fake = struct {
        recs: std.ArrayList(Rec),
        alloc: Allocator,
        const vt = cv.Canvas.VTable{ .fillPath = fillPath, .fillPattern = fillPattern, .strokePath = strokePath, .drawGlyphRun = drawGlyphRun };
        fn fillPath(_: *anyopaque, _: []const []const cv.Point, _: cv.Color, _: cv.FillRule) cv.Error!void {}
        fn fillPattern(_: *anyopaque, _: []const []const cv.Point, _: *const cv.Pattern) cv.Error!void {}
        fn drawGlyphRun(_: *anyopaque, _: *const cv.GlyphRun) cv.Error!void {}
        fn strokePath(ctx: *anyopaque, lines: []const []const cv.Point, _: f32, dash: ?[2]f32, color: cv.Color) cv.Error!void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            var r = Rec{ .color = color, .dashed = dash != null, .minx = 1e9, .miny = 1e9, .maxx = -1e9, .maxy = -1e9 };
            for (lines) |ln| for (ln) |p| {
                r.minx = @min(r.minx, p.x);
                r.miny = @min(r.miny, p.y);
                r.maxx = @max(r.maxx, p.x);
                r.maxy = @max(r.maxy, p.y);
            };
            self.recs.append(self.alloc, r) catch {};
        }
    };

    var colors = try resolve.Colors.init(a, test_profile);
    const settings = resolve.Settings{};
    var ps = PixelSurface.init(a, &colors, .day, &settings, 14.0, 0, 400, 400);

    // POINT: reticle only (no dashed box). Both halo + core passes straddle the
    // anchor at (200,200).
    var fake = Fake{ .recs = .empty, .alloc = a };
    ps.highlight = .{ .cx = 200, .cy = 200 };
    try ps.drawHighlight(.{ .ptr = &fake, .vtable = &Fake.vt });
    var saw_core = false;
    var saw_halo = false;
    var saw_dash = false;
    try std.testing.expect(fake.recs.items.len >= 2);
    for (fake.recs.items) |r| {
        if (std.meta.eql(r.color, HL_CORE)) saw_core = true;
        if (std.meta.eql(r.color, HL_HALO)) saw_halo = true;
        if (r.dashed) saw_dash = true;
        try std.testing.expect(r.minx < 200 and r.maxx > 200 and r.miny < 200 and r.maxy > 200);
    }
    try std.testing.expect(saw_core and saw_halo and !saw_dash);

    // LINE/AREA: the bbox adds a dashed extent box in the core colour.
    var fake2 = Fake{ .recs = .empty, .alloc = a };
    ps.highlight = .{ .cx = 200, .cy = 200, .bbox = .{ 120, 140, 280, 260 } };
    try ps.drawHighlight(.{ .ptr = &fake2, .vtable = &Fake.vt });
    var dashed_box = false;
    for (fake2.recs.items) |r| {
        if (r.dashed and std.meta.eql(r.color, HL_CORE)) dashed_box = true;
    }
    try std.testing.expect(dashed_box);
}

test "paintPdfPage: paints in priority order onto pages of one document" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, test_profile);
    const settings = resolve.Settings{};
    const sq = [_]rs.TilePoint{ .{ .x = 0, .y = 0 }, .{ .x = 32, .y = 0 }, .{ .x = 32, .y = 32 }, .{ .x = 0, .y = 32 } };
    const rings = [_][]const rs.TilePoint{&sq};
    var pc = pdf.PdfCanvas.init(a, 64, 64);
    for ([_][]const u8{ "DEPVS", "CHBLK" }, 0..) |tok, i| {
        var ps = PixelSurface.init(a, &colors, .day, &settings, 14.0, 0, 64, 64);
        const surf = ps.asSurface();
        try surf.beginScene(14);
        const hi = rs.FeatureMeta{ .display_priority = 8 };
        try surf.beginFeature(&hi);
        try surf.fillArea(tok, &rings, null);
        try surf.endFeature();
        const lo = rs.FeatureMeta{ .display_priority = 2 };
        try surf.beginFeature(&lo);
        try surf.fillArea("NODTA", &rings, null);
        try surf.endFeature();
        try ps.paintPdfPage(&pc);
        // The sort put the low priority fill first.
        try std.testing.expectEqual(@as(i64, 2), ps.ops.items[0].prio);
        if (i == 0) try pc.newPage();
    }
    const doc = try pc.finish(a);
    try std.testing.expect(std.mem.indexOf(u8, doc, "/Count 2") != null);
    // No page background: each page holds its two fills only.
    try std.testing.expectEqual(@as(usize, 4), std.mem.count(u8, doc, "h\nf\n"));
}
