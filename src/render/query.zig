//! QuerySurface: a Surface backend for cursor object-query (S-52 §10.8 pick).
//! Given a point in a tile's local coordinates, it replays that tile and records
//! which features the point falls in — an area you are inside, a line within a
//! small radius, or a symbol whose drawn mark covers the point. It reports each
//! hit feature's S-57 class + attribute JSON + source cell through a C callback.
//! The engine hands the class/s57_json/cell on the FeatureMeta contract, so no
//! S-57 decode is needed here.
const std = @import("std");
const rs = @import("surface.zig");
const resolve = @import("resolve.zig");
const sym = @import("symbols.zig");
const figure = @import("figure.zig");
const PX_PER_MM = @import("sndfrm.zig").PX_PER_MM;
const EXTENT = @import("tiles").tile.EXTENT;
const band = @import("tiles").band;

/// C callback: one call per feature the query point falls in. Pointers are valid
/// only for the duration of the call.
pub const QueryCb = extern struct {
    ctx: ?*anyopaque,
    feature: *const fn (?*anyopaque, cls: [*]const u8, cls_len: usize, s57: [*]const u8, s57_len: usize, cell: [*]const u8, cell_len: usize) callconv(.c) void,
};

/// The Zig callback of a query: one call per feature that the point falls in,
/// with the full meta of the feature. The texts are valid only for the call.
pub const HitCb = struct {
    ctx: *anyopaque,
    feature: *const fn (*anyopaque, *const rs.FeatureMeta, Parts) void,
    /// One call per sounding of a visible feature, before its `feature` call.
    sounding: ?*const fn (*anyopaque, *const rs.FeatureMeta, Sounding) void = null,
};

/// What a feature has at the query point, apart from the hit itself.
pub const Parts = struct {
    /// The point is inside an area of the feature.
    inside: bool = false,
    /// The edge of an area of the feature.
    edge: bool = false,
    /// A line that the view draws, with the symbols of a complex line style.
    line: bool = false,
    /// The line of the safety contour of `QuerySurface.safety_contour`.
    safety: bool = false,
    /// The feature draws something at the point. An area with only a limit has nothing
    /// inside of it, and a tap finds it there all the same.
    drawn: bool = false,

    /// True at an edge where the view leaves the line of the area out, such
    /// as the coastline or the limit of the chart.
    pub fn bareEdge(p: Parts) bool {
        return p.edge and !p.line;
    }

    pub fn with(p: Parts, q: Parts) Parts {
        return .{ .inside = p.inside or q.inside, .edge = p.edge or q.edge, .line = p.line or q.line, .safety = p.safety or q.safety, .drawn = p.drawn or q.drawn };
    }
};

/// One sounding that a feature draws.
pub const Sounding = struct {
    /// The depth in metres.
    depth_m: f64,
    /// The swept depth and low accuracy marks of the sounding.
    swept: bool,
    low_acc: bool,
    /// The query point is on this sounding.
    hit: bool,
};

/// Tile units per reference pixel for a tile of level `tile_z` shown at
/// `view_zoom`.
///
/// A tile is `extent` units wide and covers 256 reference px at its own level,
/// so the ratio is extent/256 there. The pick replays the tile at a ROUNDED and
/// CLAMPED zoom, so the view is usually not at that level: every zoom level
/// above it doubles the px the tile covers and halves the units per px. Without
/// this the box for a symbol is 2^(view_zoom - tile_z) times too large, without
/// bound once the view runs past the archive's deepest zoom.
pub fn unitsPerPx(extent: i32, tile_z: f64, view_zoom: f64) f64 {
    return @as(f64, @floatFromInt(extent)) / 256.0 / std.math.exp2(view_zoom - tile_z);
}

pub const QuerySurface = struct {
    qx: f64,
    qy: f64,
    radius: f64, // near-hit radius for line/point features (tile units)
    /// The scale of the view, for the objects that it hides by SCAMIN.
    scale: resolve.Scale,
    /// Report a feature at each scale, as the mariner setting of a view.
    ignore_scamin: bool = false,
    /// The safety contour in metres, for the answer for one view: its lines
    /// count, and a line that the view does not draw counts as an edge. Null
    /// is the pick, where the depth area answers for its lines.
    safety_contour: ?f64 = null,
    /// The settings of the mariner. The pick answers only for what a view with
    /// them shows (S-52 PresLib 10.8, rule 7). Null answers for each object at
    /// the scale.
    settings: ?*const resolve.Settings = null,
    cb: ?*const QueryCb = null,
    /// The callback that also gets the identity of the feature.
    hits: ?HitCb = null,
    /// Catalogue symbol geometry, so a pick answers on the mark that is DRAWN.
    /// Null falls back to the anchor radius alone.
    store: ?sym.SymbolStore = null,
    /// Tile units per reference pixel AT THE VIEW ZOOM. A symbol's drawn size is
    /// fixed in reference px and the pick works in tile units, so the box test
    /// needs the ratio. It is not a constant: the query replays the tile at a
    /// rounded, clamped zoom, and a tile displayed above its own level is
    /// stretched. Callers set it with unitsPerPx.
    units_per_px: f64 = 16.0,
    /// The view draws the ring, the arcs, and the short legs of a light as the lines of
    /// the tile, stretched with it (`FeatureMeta.figure`), as a map with the generated
    /// style does. False for a view that draws them at their size (Surface.draw_figure).
    figure_lines: bool = false,
    cur: rs.FeatureMeta = .{},
    hit: bool = false,
    parts: Parts = .{},
    /// The feature is an area that a tap finds and nobody draws.
    tap: bool = false,
    visible: bool = false, // current feature shows at the scale of the view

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
        .pick_area = pickArea,
        .pick_run = pickRun,
        .draw_figure = drawFigure,
        .keeps_figure_lines = true,
        .wants_far = wantsFar,
    };

    fn wantsFar(ctx: *anyopaque) bool {
        const q = sp(ctx);
        return if (q.settings) |m| m.ignore_scamin else q.ignore_scamin;
    }

    pub fn asSurface(self: *QuerySurface) rs.Surface {
        return .{ .ptr = self, .vtable = &vtable };
    }
    fn sp(ctx: *anyopaque) *QuerySurface {
        return @ptrCast(@alignCast(ctx));
    }

    /// The size of a sign, as the mariner set it.
    pub fn size(self: *const QuerySurface) f64 {
        return if (self.settings) |m| m.size_scale else 1;
    }

    fn beginScene(_: *anyopaque, _: u8) rs.Error!void {}
    fn beginFeature(ctx: *anyopaque, meta: *const rs.FeatureMeta) rs.Error!void {
        const self = sp(ctx);
        self.cur = meta.*;
        self.hit = false;
        self.tap = false;
        self.parts = .{};
        if (self.settings) |m| {
            // The picture has one line on a shared edge, and the pick names the objects
            // of both.
            var alone = meta.*;
            alone.vg_over = 0;
            alone.cat_over = null;
            alone.radar_over = false;
            alone.safety_over = null;
            self.visible = !meta.cancelled and resolve.visible(&alone, null, self.scale, m);
            return;
        }
        // Only report what the view actually shows: apply the same SCAMIN cull the
        // renderer does, so a zoomed-out click doesn't return finer-scale features.
        // A light with sectors is there two times: with short legs, and with legs as
        // long as its range (`sect` 1). The pick knows no setting of the mariner, so
        // it takes the short ones. A long leg that no view draws would name a light
        // far away.
        const far_legs = self.cb != null and meta.sect == 1;
        self.visible = !meta.cancelled and !far_legs and (self.ignore_scamin or (self.scale.shows(meta.scamin) and resolve.signFits(meta.fit_scale, self.scale, 1))) and
            !(self.safety_contour != null and (meta.masked or meta.vg_over != 0)) and
            !(if (self.safety_contour) |value| if (meta.safety_over) |e| e.shows(value) else false else false);
    }
    fn endFeature(ctx: *anyopaque) rs.Error!void {
        const self = sp(ctx);
        if (!self.hit or !self.visible) return;
        const m = self.cur;
        // The overscale pattern and the limit of a chart or of a scale are about the
        // charts, and no objects of them. Only the answer for one view has them.
        const about_chart = m.overscale or m.vg == band.OVERSCALE_VIEWING_GROUP or m.vg == band.UNOFFICIAL_VIEWING_GROUP;
        if (about_chart and self.safety_contour == null) return;
        self.parts.drawn = !self.tap;
        if (self.hits) |h| h.feature(h.ctx, &self.cur, self.parts);
        if (self.cb) |cb| cb.feature(cb.ctx, m.class.ptr, m.class.len, m.s57_json.ptr, m.s57_json.len, m.cell_name.ptr, m.cell_name.len);
    }
    fn endScene(_: *anyopaque, out: std.mem.Allocator) rs.Error![]u8 {
        return out.alloc(u8, 0);
    }

    // ---- point tests (tile-local coordinates) ------------------------------
    fn pointInRings(self: *QuerySurface, rings: []const []const rs.TilePoint) bool {
        // Even-odd across every ring (exterior + holes): a point in a hole
        // toggles twice and is correctly excluded.
        var inside = false;
        for (rings) |ring| {
            if (ring.len < 3) continue;
            var j: usize = ring.len - 1;
            var i: usize = 0;
            while (i < ring.len) : (i += 1) {
                const xi: f64 = @floatFromInt(ring[i].x);
                const yi: f64 = @floatFromInt(ring[i].y);
                const xj: f64 = @floatFromInt(ring[j].x);
                const yj: f64 = @floatFromInt(ring[j].y);
                if ((yi > self.qy) != (yj > self.qy)) {
                    const xint = (xj - xi) * (self.qy - yi) / (yj - yi) + xi;
                    if (self.qx < xint) inside = !inside;
                }
                j = i;
            }
        }
        return inside;
    }
    fn testRings(self: *QuerySurface, rings: []const []const rs.TilePoint) void {
        if (self.pointInRings(rings)) {
            self.hit = true;
            self.parts.inside = true;
        }
        if (self.safety_contour == null) return; // only an answer for one view uses the edge
        for (rings) |ring| for (ring, 0..) |p, i| {
            const q = ring[(i + 1) % ring.len];
            if (clipEdge(p.x, q.x) or clipEdge(p.y, q.y)) continue;
            if (self.distSeg(p, q) <= self.radius) self.parts.edge = true;
        };
    }
    /// True for a segment that the clip of a tile makes in the border around it.
    fn clipEdge(p: anytype, q: @TypeOf(p)) bool {
        return p == q and (p < 0 or p > EXTENT);
    }
    fn distSeg(self: *QuerySurface, a: rs.TilePoint, b: rs.TilePoint) f64 {
        const ax: f64 = @floatFromInt(a.x);
        const ay: f64 = @floatFromInt(a.y);
        const dx: f64 = @as(f64, @floatFromInt(b.x)) - ax;
        const dy: f64 = @as(f64, @floatFromInt(b.y)) - ay;
        const len2 = dx * dx + dy * dy;
        var t: f64 = 0;
        if (len2 > 1e-9) t = std.math.clamp(((self.qx - ax) * dx + (self.qy - ay) * dy) / len2, 0, 1);
        const ex = self.qx - (ax + t * dx);
        const ey = self.qy - (ay + t * dy);
        return @sqrt(ex * ex + ey * ey);
    }
    fn nearLines(self: *QuerySurface, lines: []const []const rs.TilePoint) bool {
        for (lines) |line| {
            var k: usize = 0;
            while (k + 1 < line.len) : (k += 1)
                if (self.distSeg(line[k], line[k + 1]) <= self.radius) return true;
        }
        return false;
    }
    fn nearPoint(self: *QuerySurface, at: rs.TilePoint) bool {
        const dx = @as(f64, @floatFromInt(at.x)) - self.qx;
        const dy = @as(f64, @floatFromInt(at.y)) - self.qy;
        return dx * dx + dy * dy <= self.radius * self.radius;
    }
    /// A symbol is drawn AROUND its anchor, not on it: a buoy or a beacon puts
    /// nearly all of its mark above the charted position, and the mariner clicks
    /// the topmark that is visible. Test the drawn box.
    ///
    /// The transform is pixel.zig pushSymbol's: local = (c - pivot) * scale*100
    /// in reference px, then a rotation by rot_deg. Here it runs in tile units
    /// (units_per_px carries the conversion) and inverted, so the query point is
    /// compared in the symbol's own upright frame. The size of the mariner
    /// (size_scale) makes the box larger, as it makes the sign. With no settings the
    /// size is 1.
    ///
    /// False when the store is absent, the name is a catalogue gap, or the
    /// symbol has no geometry — the caller still has the anchor radius.
    fn inSymbolExtent(self: *QuerySurface, name: rs.SymbolName, at: rs.TilePoint, rot_deg: f64, scale: f64) bool {
        const store = self.store orelse return false;
        const s = store.get(name) orelse return false;
        const b = sym.bounds(s, scale * 100.0 * self.units_per_px * self.size()) orelse return false;
        const dx = self.qx - @as(f64, @floatFromInt(at.x));
        const dy = self.qy - @as(f64, @floatFromInt(at.y));
        const rad = -rot_deg * std.math.pi / 180.0; // into the symbol's frame
        const c = @cos(rad);
        const s_r = @sin(rad);
        const lx = dx * c - dy * s_r;
        const ly = dx * s_r + dy * c;
        return lx >= b[0] and lx <= b[2] and ly >= b[1] and ly <= b[3];
    }

    fn fillArea(ctx: *anyopaque, _: rs.ColorToken, rings: []const []const rs.TilePoint, _: ?rs.DepthRange) rs.Error!void {
        const self = sp(ctx);
        self.testRings(rings);
    }
    fn fillPattern(ctx: *anyopaque, _: rs.SymbolName, rings: []const []const rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        self.testRings(rings);
    }
    /// An area the chart does not fill: a note area answers a pick anywhere
    /// inside it, not only under its INFORM01 marker.
    fn pickArea(ctx: *anyopaque, rings: []const []const rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        // The area of M_NPUB has its note and no mark of its own. So the switch of
        // the limits of such areas does not take the note away.
        if (self.settings) |m| {
            var s = m.*;
            s.show_meta_bounds = true;
            self.visible = !self.cur.cancelled and resolve.visible(&self.cur, null, self.scale, &s);
        }
        self.tap = true;
        self.testRings(rings);
    }
    fn strokeLine(ctx: *anyopaque, _: rs.ColorToken, _: f64, _: rs.Dash, lines: []const []const rs.TilePoint, _: ?f64) rs.Error!void {
        const self = sp(ctx);
        if (self.cur.figure and !self.figure_lines) return; // drawFigure answers
        // The depth area answers for its safety contour lines, which hold every
        // edge and not only those that the view shows.
        if (self.cur.safety) |e| {
            const value = self.safety_contour orelse return;
            if (!e.shows(value) or !self.nearLines(lines)) return;
            self.hit = true;
            self.parts.safety = true;
            return;
        }
        if (!self.nearLines(lines)) return;
        self.hit = true;
        self.parts.line = true;
    }
    /// A complex line answers along its whole length, and not only on its dashes.
    fn pickRun(ctx: *anyopaque, run: []const rs.TilePoint) bool {
        const self = sp(ctx);
        if (!self.visible or self.parts.line) return true;
        if (!self.nearLines(&.{run})) return self.store == null;
        self.hit = true;
        self.parts.line = true;
        return true;
    }
    /// A figure of a light answers along its line, at the size that the view
    /// draws. A gap of a dashed leg counts, as for a dashed line.
    fn drawFigure(ctx: *anyopaque, fig: *const rs.Figure, at: rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        if (self.figure_lines) return;
        const units_per_mm = PX_PER_MM * self.units_per_px * self.size();
        const x = (self.qx - @as(f64, @floatFromInt(at.x))) / units_per_mm;
        const y = (self.qy - @as(f64, @floatFromInt(at.y))) / units_per_mm;
        if (!(figure.distance(fig, x, y) * units_per_mm <= self.radius)) return;
        self.hit = true;
        self.parts.line = true;
    }
    /// The drawn box UNIONED with the anchor radius: the radius stays a floor,
    /// so a small symbol picks exactly as it did before and this test only adds
    /// hits. rot_north does not enter it, for the same reason it does not enter
    /// pushSymbol: the scene is north-up.
    fn drawSymbol(ctx: *anyopaque, name: rs.SymbolName, at: rs.TilePoint, rot_deg: f64, scale: f64, _: bool, placement: rs.SymbolPlacement, _: ?f64) rs.Error!void {
        const self = sp(ctx);
        if (self.settings) |m| if (!resolve.markVisible(name, m)) return;
        if (!self.nearPoint(at) and !self.inSymbolExtent(name, at, rot_deg, scale)) return;
        self.hit = true;
        if (placement == .line) self.parts.line = true;
    }
    /// A sounding and a label keep the anchor test. A sounding's digits are laid
    /// out AROUND the anchor by their baked pivots and stay inside the radius,
    /// and reproducing either extent needs state the query path does not carry
    /// (an allocator and the mariner's depth unit for a sounding, the font face
    /// and shaping for a label).
    fn drawSounding(ctx: *anyopaque, depth_m: f64, swept: bool, low_acc: bool, at: rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        const near = self.nearPoint(at);
        if (near) self.hit = true;
        if (!self.visible) return;
        const hits = self.hits orelse return;
        const f = hits.sounding orelse return;
        f(hits.ctx, &self.cur, .{ .depth_m = depth_m, .swept = swept, .low_acc = low_acc, .hit = near });
    }
    fn drawText(ctx: *anyopaque, _: []const u8, style: *const rs.TextStyle, at: rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        if (self.settings) |m| if (!resolve.textGroupVisible(style.group, m)) return;
        if (self.nearPoint(at)) self.hit = true;
    }
};

test "a stretched tile carries fewer tile units per pixel" {
    // At the tile's own level, 4096 units span the 256-px native pitch.
    try std.testing.expectEqual(@as(f64, 16), unitsPerPx(4096, 16, 16));
    // The query rounds and clamps the tile level, so the view sits above it far
    // more often than not. Every level above halves the units per pixel.
    try std.testing.expectEqual(@as(f64, 8), unitsPerPx(4096, 16, 17));
    try std.testing.expectEqual(@as(f64, 4), unitsPerPx(4096, 16, 18));
    try std.testing.expectEqual(@as(f64, 2), unitsPerPx(4096, 16, 19));
    // Rounding puts the view half a level below the tile just as often.
    try std.testing.expectEqual(@as(f64, 32), unitsPerPx(4096, 16, 15));
}

test "a symbol answers a pick on the mark it draws, above the anchor" {
    const cv = @import("canvas.zig");
    const Seen = struct {
        var n: usize = 0;
        fn feature(_: ?*anyopaque, _: [*]const u8, _: usize, _: [*]const u8, _: usize, _: [*]const u8, _: usize) callconv(.c) void {
            n += 1;
        }
    };
    const cb = QueryCb{ .ctx = null, .feature = Seen.feature };

    // A beacon-shaped symbol: 2 mm wide, 20 mm tall, all of it ABOVE the pivot.
    const Fake = struct {
        mark: sym.Symbol,
        const vt = sym.SymbolStore.VTable{ .get = get, .getPattern = getPattern };
        fn getPattern(_: *anyopaque, _: []const u8, _: f32) ?*const cv.Pattern {
            return null;
        }
        fn get(ctx: *anyopaque, _: []const u8) ?*const sym.Symbol {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            return &self.mark;
        }
    };
    const ring = [_]cv.Point{ .{ .x = -1, .y = -20 }, .{ .x = 1, .y = -20 }, .{ .x = 1, .y = 0 }, .{ .x = -1, .y = 0 } };
    const contours = [_][]const cv.Point{&ring};
    var fake = Fake{ .mark = .{
        .paths = &.{.{ .fill = .{ .r = 0, .g = 0, .b = 0 }, .contours = &contours }},
        .pivot = .{ .x = 0, .y = 0 },
    } };
    const store = sym.SymbolStore{ .ptr = &fake, .vtable = &Fake.vt };

    // scale 0.01 x 100 x 16 tile units per px = k 16, so the drawn box spans
    // x -16..16 and y -320..0 tile units about the anchor. Radius 96.
    const meta = rs.FeatureMeta{ .class = "BCNLAT" };
    const anchor = rs.TilePoint{ .x = 2048, .y = 2048 };
    const Case = struct { dx: f64, dy: f64, rot: f64, store: bool, want: usize };
    for ([_]Case{
        // The mariner clicks the topmark, 200 units above the anchor. Without a
        // store the pick is an anchor radius, and it misses.
        .{ .dx = 0, .dy = -200, .rot = 0, .store = false, .want = 0 },
        .{ .dx = 0, .dy = -200, .rot = 0, .store = true, .want = 1 },
        .{ .dx = 0, .dy = -400, .rot = 0, .store = true, .want = 0 }, // past the mark
        .{ .dx = 30, .dy = -200, .rot = 0, .store = true, .want = 0 }, // a box, not a fat radius
        .{ .dx = 0, .dy = 50, .rot = 0, .store = true, .want = 1 }, // the radius floor holds
        // Rotated a half turn, the mark hangs BELOW the anchor.
        .{ .dx = 0, .dy = -200, .rot = 180, .store = true, .want = 0 },
        .{ .dx = 0, .dy = 200, .rot = 180, .store = true, .want = 1 },
    }) |c| {
        Seen.n = 0;
        var qs = QuerySurface{
            .qx = @as(f64, @floatFromInt(anchor.x)) + c.dx,
            .qy = @as(f64, @floatFromInt(anchor.y)) + c.dy,
            .radius = 96,
            .scale = .all,
            .cb = &cb,
            .store = if (c.store) store else null,
            .units_per_px = 16,
        };
        const surf = qs.asSurface();
        try surf.beginFeature(&meta);
        try surf.drawSymbol("BCNGEN03", anchor, c.rot, 0.01, false, .point, null);
        try surf.endFeature();
        try std.testing.expectEqual(c.want, Seen.n);
    }
}

test "a pick answers on the short legs of a light, and not on its long ones" {
    const Seen = struct {
        var n: usize = 0;
        fn feature(_: ?*anyopaque, _: [*]const u8, _: usize, _: [*]const u8, _: usize, _: [*]const u8, _: usize) callconv(.c) void {
            n += 1;
        }
    };
    const cb = QueryCb{ .ctx = null, .feature = Seen.feature };
    const legs = [_][]const rs.TilePoint{&.{ .{ .x = 0, .y = 2048 }, .{ .x = 4096, .y = 2048 } }};
    for ([_]struct { sect: i64, want: usize }{
        .{ .sect = 0, .want = 1 },
        .{ .sect = 1, .want = 0 },
        .{ .sect = 2, .want = 1 }, // a chart with one variant only
    }) |c| {
        Seen.n = 0;
        var qs = QuerySurface{ .qx = 3000, .qy = 2050, .radius = 96, .scale = .all, .cb = &cb };
        const surf = qs.asSurface();
        try surf.beginFeature(&.{ .class = "LIGHTS", .sect = c.sect });
        try surf.strokeLine("CHBLK", 1, .solid, &legs, null);
        try surf.endFeature();
        try std.testing.expectEqual(c.want, Seen.n);
    }
}

test "a note area answers a pick inside it, and only inside it" {
    const Seen = struct {
        var n: usize = 0;
        fn feature(_: ?*anyopaque, _: [*]const u8, _: usize, _: [*]const u8, _: usize, _: [*]const u8, _: usize) callconv(.c) void {
            n += 1;
        }
    };
    const cb = QueryCb{ .ctx = null, .feature = Seen.feature };
    // A square from (100,100) to (900,900) — the note area, which draws no fill.
    const ring = [_]rs.TilePoint{
        .{ .x = 100, .y = 100 }, .{ .x = 900, .y = 100 },
        .{ .x = 900, .y = 900 }, .{ .x = 100, .y = 900 },
    };
    const rings = [_][]const rs.TilePoint{&ring};
    const meta = rs.FeatureMeta{ .class = "M_NPUB" };

    for ([_][2]f64{ .{ 500, 500 }, .{ 2000, 500 } }, [_]usize{ 1, 0 }) |at, want| {
        Seen.n = 0;
        var qs = QuerySurface{ .qx = at[0], .qy = at[1], .radius = 96, .scale = .all, .cb = &cb };
        const surf = qs.asSurface();
        try surf.beginFeature(&meta);
        try surf.pickArea(&rings);
        try surf.endFeature();
        try std.testing.expectEqual(want, Seen.n);
    }
    // The overscale pattern covers the point too, and is no object of the chart.
    Seen.n = 0;
    var qs = QuerySurface{ .qx = 500, .qy = 500, .radius = 96, .scale = .{ .denom = 60000 }, .cb = &cb };
    const surf = qs.asSurface();
    // So does the line between two charts.
    for ([_]rs.FeatureMeta{ .{ .overscale = true }, .{ .vg = 21030 } }) |m| {
        try surf.beginFeature(&m);
        try surf.pickArea(&rings);
        try surf.endFeature();
    }
    try std.testing.expectEqual(0, Seen.n);
}

test "a hit has the lines at the point, for the safety contour and the scale of the view" {
    const Got = struct {
        var parts: ?Parts = null;
        fn feature(_: *anyopaque, _: *const rs.FeatureMeta, p: Parts) void {
            parts = p;
        }
    };
    const near = [_]rs.TilePoint{ .{ .x = 0, .y = 100 }, .{ .x = 1000, .y = 100 } };
    const far = [_]rs.TilePoint{ .{ .x = 0, .y = 900 }, .{ .x = 1000, .y = 900 } };
    const Case = struct { meta: rs.FeatureMeta = .{}, line: []const rs.TilePoint = &near, want: ?Parts };
    var ctx: u8 = 0;
    for ([_]Case{
        .{ .want = .{ .line = true, .drawn = true } },
        .{ .line = &far, .want = null },
        // The view does not draw the limit of the cell.
        .{ .meta = .{ .masked = true }, .want = null },
        // Only the safety contour of the settings is a line of the view.
        .{ .meta = .{ .safety = .{ .lo = 5, .hi = 10 } }, .want = .{ .safety = true, .drawn = true } },
        .{ .meta = .{ .safety = .{ .lo = 10, .hi = 20 } }, .want = null },
        // The scale of the view is 1:50,000.
        .{ .meta = .{ .scamin = 50000 }, .want = .{ .line = true, .drawn = true } },
        .{ .meta = .{ .scamin = 49999 }, .want = null },
        // The view draws no line below one of higher priority.
        .{ .meta = .{ .vg = 26220, .vg_over = 12410 }, .want = null },
        // This view has each display category on.
        .{ .meta = .{ .vg = 26220, .vg_over = 34010, .cat_over = 2 }, .want = null },
    }) |c| {
        Got.parts = null;
        var qs = QuerySurface{
            .qx = 500,
            .qy = 110,
            .radius = 96,
            .scale = .{ .denom = 50000 },
            .safety_contour = 10,
            .hits = .{ .ctx = &ctx, .feature = Got.feature },
        };
        const surf = qs.asSurface();
        try surf.beginFeature(&c.meta);
        try surf.strokeLine("CHBLK", 1, .solid, &.{c.line}, null);
        try surf.endFeature();
        try std.testing.expectEqual(c.want, Got.parts);
    }
}

test "a pick finds a line below another one, which the view does not draw" {
    const Got = struct {
        var n: usize = 0;
        fn feature(_: *anyopaque, _: *const rs.FeatureMeta, _: Parts) void {
            n += 1;
        }
    };
    const meta = rs.FeatureMeta{ .class = "NAVLNE", .vg = 26220, .vg_over = 12410 };
    const settings = resolve.Settings{};
    var ctx: u8 = 0;
    for ([_]?*const resolve.Settings{ null, &settings }) |m| {
        Got.n = 0;
        var qs = QuerySurface{ .qx = 500, .qy = 110, .radius = 96, .scale = .{ .denom = 50000 }, .settings = m, .hits = .{ .ctx = &ctx, .feature = Got.feature } };
        const surf = qs.asSurface();
        try surf.beginFeature(&meta);
        try surf.strokeLine("CHBLK", 1, .solid, &.{&.{ .{ .x = 0, .y = 100 }, .{ .x = 1000, .y = 100 } }}, null);
        try surf.endFeature();
        try std.testing.expectEqual(1, Got.n);
    }
}

test "an area hit tells an edge with no line" {
    const Got = struct {
        var parts: Parts = .{};
        fn feature(_: *anyopaque, _: *const rs.FeatureMeta, p: Parts) void {
            parts = parts.with(p);
        }
    };
    const ring = [_]rs.TilePoint{
        .{ .x = 100, .y = 100 }, .{ .x = 900, .y = 100 },
        .{ .x = 900, .y = 900 }, .{ .x = 100, .y = 900 },
        .{ .x = 100, .y = 100 },
    };
    const Case = struct { qx: f64, qy: f64, edge: bool, line: bool, bare: bool };
    // The area draws its line on the top edge only.
    for ([_]Case{
        .{ .qx = 500, .qy = 110, .edge = true, .line = true, .bare = false },
        .{ .qx = 500, .qy = 890, .edge = true, .line = false, .bare = true },
        .{ .qx = 500, .qy = 500, .edge = false, .line = false, .bare = false },
    }) |c| {
        Got.parts = .{};
        var ctx: u8 = 0;
        var qs = QuerySurface{
            .qx = c.qx,
            .qy = c.qy,
            .radius = 50,
            .scale = .all,
            .safety_contour = 10,
            .hits = .{ .ctx = &ctx, .feature = Got.feature },
        };
        const surf = qs.asSurface();
        try surf.beginFeature(&.{});
        try surf.fillArea("DEPVS", &.{&ring}, null);
        try surf.endFeature();
        try surf.beginFeature(&.{});
        try surf.strokeLine("CHBLK", 1, .solid, &.{ring[0..2]}, null);
        try surf.endFeature();
        try std.testing.expect(Got.parts.inside);
        try std.testing.expectEqual(c.edge, Got.parts.edge);
        try std.testing.expectEqual(c.line, Got.parts.line);
        try std.testing.expectEqual(c.bare, Got.parts.bareEdge());
    }
}

test "a query leaves out an offset sign that lies outside of its area" {
    const meta = rs.FeatureMeta{ .fit_scale = 30000 };
    for ([_]struct { denom: f64, ignore: bool = false, shows: bool }{
        .{ .denom = 30001, .shows = false },
        .{ .denom = 30000, .shows = true },
        .{ .denom = 90000, .ignore = true, .shows = true },
    }) |c| {
        var qs = QuerySurface{ .qx = 0, .qy = 0, .radius = 1, .scale = .{ .denom = c.denom }, .ignore_scamin = c.ignore };
        try qs.asSurface().beginFeature(&meta);
        try std.testing.expectEqual(c.shows, qs.visible);
    }
}
