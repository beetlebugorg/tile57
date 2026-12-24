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

    /// True at an edge where the view leaves the line of the area out, such
    /// as the coastline or the limit of the chart.
    pub fn bareEdge(p: Parts) bool {
        return p.edge and !p.line;
    }

    pub fn with(p: Parts, q: Parts) Parts {
        return .{ .inside = p.inside or q.inside, .edge = p.edge or q.edge, .line = p.line or q.line, .safety = p.safety or q.safety };
    }
};

/// Where the mark that a feature draws is, for the order of a pick report.
pub const Near = struct {
    /// The geometric primitive, in the order of the report.
    pub const Kind = enum { point, line, area };

    kind: Kind = .point,
    /// From the query point to the mark, in tile units. 0 is inside an area.
    dist: f64 = std.math.inf(f64),
    /// The symbol, the sounding, or the label that was hit.
    mark: ?Mark = null,

    pub const Mark = struct {
        dist: f64,
        /// The anchor, from the query point, in tile units.
        at: [2]f64,
    };

    fn point(dist: f64, at: [2]f64) Near {
        return .{ .dist = dist, .mark = .{ .dist = dist, .at = at } };
    }

    /// Both marks are of one feature: an area can have a symbol and a line too.
    pub fn with(p: Near, q: Near) Near {
        const nearer = if (q.dist < p.dist) q else p;
        const other = if (q.dist < p.dist) p else q;
        return .{
            .kind = @fromBackingInt(@intCast(@max(@backingInt(p.kind), @backingInt(q.kind)))),
            .dist = nearer.dist,
            .mark = nearer.mark orelse other.mark,
        };
    }
};

/// The features of a pick, one time each, in the order of a pick report
/// (S-52 PresLib 10.8.4): the highest drawing priority first, and then points,
/// lines, and areas. S-52 says no more. Here the nearest one comes next, so that
/// a tap on one buoy does not answer with the light of another. Objects at the
/// same place stay together, the light first.
pub const Report = struct {
    alloc: std.mem.Allocator,
    query: *const QuerySurface,
    items: std.ArrayList(Item) = .empty,
    failed: bool = false,

    const Item = struct {
        class: []const u8,
        s57_json: []const u8,
        cell_name: []const u8,
        priority: i64,
        near: Near,
        /// The place in the order that the tiles gave.
        seq: usize,
        /// The nearest distance of a point at this place, and its first `seq`.
        place: struct { f64, usize } = .{ 0, 0 },

        fn before(_: void, a: Item, b: Item) bool {
            if (a.priority != b.priority) return a.priority > b.priority;
            if (a.near.kind != b.near.kind) return @backingInt(a.near.kind) < @backingInt(b.near.kind);
            if (a.place[0] != b.place[0]) return a.place[0] < b.place[0];
            if (a.place[1] != b.place[1]) return a.place[1] < b.place[1];
            if (isLight(a.class) != isLight(b.class)) return isLight(a.class);
            return a.seq < b.seq;
        }
    };

    /// The callback for `QuerySurface.hits`.
    pub fn hits(self: *Report) HitCb {
        return .{ .ctx = self, .feature = feature };
    }

    fn feature(ctx: *anyopaque, m: *const rs.FeatureMeta, _: Parts) void {
        const self: *Report = @ptrCast(@alignCast(ctx));
        self.add(m, self.query.near) catch {
            self.failed = true;
        };
    }

    /// A feature near an edge is in the tiles on both sides, and a feature with
    /// a line and a symbol has a hit for each. It counts with its highest
    /// priority.
    fn add(self: *Report, m: *const rs.FeatureMeta, near: Near) !void {
        for (self.items.items) |*e| {
            if (!std.mem.eql(u8, e.class, m.class) or !std.mem.eql(u8, e.s57_json, m.s57_json) or
                !std.mem.eql(u8, e.cell_name, m.cell_name)) continue;
            e.priority = @max(e.priority, m.display_priority);
            e.near = e.near.with(near);
            return;
        }
        try self.items.append(self.alloc, .{
            .class = try self.alloc.dupe(u8, m.class),
            .s57_json = try self.alloc.dupe(u8, m.s57_json),
            .cell_name = try self.alloc.dupe(u8, m.cell_name),
            .priority = m.display_priority,
            .near = near,
            .seq = self.items.items.len,
        });
    }

    /// Calls `cb` for each feature, in the order of the report.
    pub fn send(self: *Report, cb: *const QueryCb) error{OutOfMemory}!void {
        if (self.failed) return error.OutOfMemory;
        const items = self.items.items;
        for (items) |*a| {
            // The legs of a sector light are lines, but the light is a point.
            const m = a.near.mark orelse continue;
            if (isLight(a.class)) a.near = .point(m.dist, m.at);
        }
        for (items) |*a| {
            a.place = .{ a.near.dist, 0 };
            if (a.near.kind != .point) continue;
            const m = a.near.mark orelse continue;
            a.place[1] = a.seq;
            for (items) |b| {
                if (b.near.kind != .point) continue;
                const n = b.near.mark orelse continue;
                // Two tiles can round one place to neighbouring units.
                if (@abs(m.at[0] - n.at[0]) > 1 or @abs(m.at[1] - n.at[1]) > 1) continue;
                a.place = .{ @min(a.place[0], n.dist), @min(a.place[1], b.seq) };
            }
        }
        std.mem.sort(Item, items, {}, Item.before);
        for (items) |i| cb.feature(cb.ctx, i.class.ptr, i.class.len, i.s57_json.ptr, i.s57_json.len, i.cell_name.ptr, i.cell_name.len);
    }

    /// The class of a light, as an S-57 or as an S-101 chart names it.
    fn isLight(class: []const u8) bool {
        for ([_][]const u8{ "LIGHTS", "LightAllAround", "LightSectored", "LightFogDetector", "LightAirObstruction" }) |l| {
            if (std.mem.eql(u8, class, l)) return true;
        }
        return false;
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
    view_zoom: f64, // the view zoom, for the SCAMIN visibility cull
    /// Report a feature at each scale, as the mariner setting of a view.
    ignore_scamin: bool = false,
    /// The scale 1:N of the display, for a view that hides a feature by the
    /// scale at its latitude. Null: the gate of the zoom, `resolve.scaminVisible`.
    denom: ?f64 = null,
    /// The safety contour in metres, for the answer for one view: its lines
    /// count, and a line that the view does not draw counts as an edge. Null
    /// is the pick, where the depth area answers for its lines.
    safety_contour: ?f64 = null,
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
    cur: rs.FeatureMeta = .{},
    hit: bool = false,
    parts: Parts = .{},
    near: Near = .{},
    visible: bool = false, // current feature passes SCAMIN at view_zoom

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
        .store_complex_run = complexRun,
        .draw_figure = drawFigure,
    };

    pub fn asSurface(self: *QuerySurface) rs.Surface {
        return .{ .ptr = self, .vtable = &vtable };
    }
    fn sp(ctx: *anyopaque) *QuerySurface {
        return @ptrCast(@alignCast(ctx));
    }

    fn beginScene(_: *anyopaque, _: u8) rs.Error!void {}
    fn beginFeature(ctx: *anyopaque, meta: *const rs.FeatureMeta) rs.Error!void {
        const self = sp(ctx);
        self.cur = meta.*;
        self.hit = false;
        self.parts = .{};
        self.near = .{};
        // Only report what the view actually shows: apply the same SCAMIN cull the
        // renderer does, so a zoomed-out click doesn't return finer-scale features.
        self.visible = !meta.cancelled and (self.ignore_scamin or self.scaminShows(meta.scamin)) and
            !(meta.masked and self.safety_contour != null);
    }
    fn scaminShows(self: *const QuerySurface, scamin: ?i64) bool {
        const d = self.denom orelse return resolve.scaminVisible(scamin, self.view_zoom);
        const s = scamin orelse return true;
        // The margin is for the round trip of a scale through its zoom.
        return s <= 0 or d <= @as(f64, @floatFromInt(s)) * (1.0 + 1e-9);
    }
    fn endFeature(ctx: *anyopaque) rs.Error!void {
        const self = sp(ctx);
        if (!self.hit or !self.visible) return;
        const m = self.cur;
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
            self.found(.{ .kind = .area, .dist = 0 });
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
    /// The current feature draws a mark at the query point.
    fn found(self: *QuerySurface, near: Near) void {
        self.near = if (self.hit) self.near.with(near) else near;
        self.hit = true;
    }
    /// True when one of the lines is in the radius.
    fn hitLines(self: *QuerySurface, lines: []const []const rs.TilePoint) bool {
        var dist = std.math.inf(f64);
        for (lines) |line| {
            var k: usize = 0;
            while (k + 1 < line.len) : (k += 1)
                dist = @min(dist, self.distSeg(line[k], line[k + 1]));
        }
        if (!(dist <= self.radius)) return false;
        self.found(.{ .kind = .line, .dist = dist });
        return true;
    }
    fn fromQuery(self: *const QuerySurface, at: rs.TilePoint) [2]f64 {
        return .{ @as(f64, @floatFromInt(at.x)) - self.qx, @as(f64, @floatFromInt(at.y)) - self.qy };
    }
    fn hitPoint(self: *QuerySurface, at: rs.TilePoint) bool {
        const d = self.fromQuery(at);
        const dist = std.math.hypot(d[0], d[1]);
        if (!(dist <= self.radius)) return false;
        self.found(.point(dist, d));
        return true;
    }
    /// A symbol is drawn AROUND its anchor, not on it: a buoy or a beacon puts
    /// nearly all of its mark above the charted position, and the mariner clicks
    /// the topmark that is visible. Test the drawn box.
    ///
    /// The transform is pixel.zig pushSymbol's: local = (c - pivot) * scale*100
    /// in reference px, then a rotation by rot_deg. Here it runs in tile units
    /// (units_per_px carries the conversion) and inverted, so the query point is
    /// compared in the symbol's own upright frame. The device scale is 1: the
    /// query API takes no Settings, so a mariner's physical-size multiplier is
    /// not visible here and the box only ever under-covers.
    ///
    /// The distance from the query point to the middle of the box. Null when the
    /// point is not in it, the store is absent, the name is a catalogue gap, or
    /// the symbol has no geometry — the caller still has the anchor radius.
    fn inSymbolExtent(self: *QuerySurface, name: rs.SymbolName, at: rs.TilePoint, rot_deg: f64, scale: f64) ?f64 {
        const store = self.store orelse return null;
        const s = store.get(name) orelse return null;
        const b = sym.bounds(s, scale * 100.0 * self.units_per_px) orelse return null;
        const dx = self.qx - @as(f64, @floatFromInt(at.x));
        const dy = self.qy - @as(f64, @floatFromInt(at.y));
        const rad = -rot_deg * std.math.pi / 180.0; // into the symbol's frame
        const c = @cos(rad);
        const s_r = @sin(rad);
        const lx = dx * c - dy * s_r;
        const ly = dx * s_r + dy * c;
        if (!(lx >= b[0] and lx <= b[2] and ly >= b[1] and ly <= b[3])) return null;
        return std.math.hypot(lx - (b[0] + b[2]) / 2, ly - (b[1] + b[3]) / 2);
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
        self.testRings(rings);
    }
    fn strokeLine(ctx: *anyopaque, _: rs.ColorToken, _: f64, _: rs.Dash, lines: []const []const rs.TilePoint, _: ?f64) rs.Error!void {
        const self = sp(ctx);
        // The depth area answers for its safety contour lines, which hold every
        // edge and not only those that the view shows.
        if (self.cur.safety) |e| {
            const value = self.safety_contour orelse return;
            if (!e.shows(value) or !self.hitLines(lines)) return;
            self.parts.safety = true;
            return;
        }
        if (!self.hitLines(lines)) return;
        self.parts.line = true;
    }
    /// A complex line answers along its whole length, and not only on its dashes.
    fn complexRun(ctx: *anyopaque, _: []const u8, _: rs.ColorToken, _: f64, _: f64, run: []const rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        if (!self.hitLines(&.{run})) return;
        self.parts.line = true;
    }
    /// A figure of a light answers along its line, at the size that the view
    /// draws. A gap of a dashed leg counts, as for a dashed line.
    fn drawFigure(ctx: *anyopaque, fig: *const rs.Figure, at: rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        const units_per_mm = PX_PER_MM * self.units_per_px;
        const x = (self.qx - @as(f64, @floatFromInt(at.x))) / units_per_mm;
        const y = (self.qy - @as(f64, @floatFromInt(at.y))) / units_per_mm;
        const dist = figure.distance(fig, x, y) * units_per_mm;
        if (!(dist <= self.radius)) return;
        self.found(.{ .kind = .line, .dist = dist });
        self.parts.line = true;
    }
    /// The drawn box UNIONED with the anchor radius: the radius stays a floor,
    /// so a small symbol picks exactly as it did before and this test only adds
    /// hits. rot_north does not enter it, for the same reason it does not enter
    /// pushSymbol: the scene is north-up.
    fn drawSymbol(ctx: *anyopaque, name: rs.SymbolName, at: rs.TilePoint, rot_deg: f64, scale: f64, _: bool, placement: rs.SymbolPlacement, _: ?f64) rs.Error!void {
        const self = sp(ctx);
        var hit = self.hitPoint(at);
        if (self.inSymbolExtent(name, at, rot_deg, scale)) |dist| {
            self.found(.point(dist, self.fromQuery(at)));
            hit = true;
        }
        if (!hit or placement != .line) return;
        self.near.kind = .line;
        self.parts.line = true;
    }
    /// A sounding and a label keep the anchor test. A sounding's digits are laid
    /// out AROUND the anchor by their baked pivots and stay inside the radius,
    /// and reproducing either extent needs state the query path does not carry
    /// (an allocator and the mariner's depth unit for a sounding, the font face
    /// and shaping for a label).
    fn drawSounding(ctx: *anyopaque, depth_m: f64, swept: bool, low_acc: bool, at: rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        const near = self.hitPoint(at);
        if (!self.visible) return;
        const hits = self.hits orelse return;
        const f = hits.sounding orelse return;
        f(hits.ctx, &self.cur, .{ .depth_m = depth_m, .swept = swept, .low_acc = low_acc, .hit = near });
    }
    fn drawText(ctx: *anyopaque, _: []const u8, _: *const rs.TextStyle, at: rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        _ = self.hitPoint(at);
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
            .view_zoom = 16,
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
        var qs = QuerySurface{ .qx = at[0], .qy = at[1], .radius = 96, .view_zoom = 12, .cb = &cb };
        const surf = qs.asSurface();
        try surf.beginFeature(&meta);
        try surf.pickArea(&rings);
        try surf.endFeature();
        try std.testing.expectEqual(want, Seen.n);
    }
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
        .{ .want = .{ .line = true } },
        .{ .line = &far, .want = null },
        // The view does not draw the limit of the cell.
        .{ .meta = .{ .masked = true }, .want = null },
        // Only the safety contour of the settings is a line of the view.
        .{ .meta = .{ .safety = .{ .lo = 5, .hi = 10 } }, .want = .{ .safety = true } },
        .{ .meta = .{ .safety = .{ .lo = 10, .hi = 20 } }, .want = null },
        // The scale of the view is 1:50,000.
        .{ .meta = .{ .scamin = 50000 }, .want = .{ .line = true } },
        .{ .meta = .{ .scamin = 49999 }, .want = null },
    }) |c| {
        Got.parts = null;
        var qs = QuerySurface{
            .qx = 500,
            .qy = 110,
            .radius = 96,
            .view_zoom = 0,
            .denom = 50000,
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
            .view_zoom = 0,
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

test "a pick report has the order of S-52 10.8.4, and then the nearest first" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const Seen = struct {
        text: std.ArrayList(u8) = .empty,
        fn feature(ctx: ?*anyopaque, cls: [*]const u8, cls_len: usize, s57: [*]const u8, s57_len: usize, _: [*]const u8, _: usize) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.text.print(std.testing.allocator, "{s}{s} ", .{ cls[0..cls_len], s57[0..s57_len] }) catch {};
        }
    };
    var seen = Seen{};
    defer seen.text.deinit(a);
    const cb = QueryCb{ .ctx = &seen, .feature = Seen.feature };

    var qs = QuerySurface{ .qx = 1000, .qy = 1000, .radius = 100, .view_zoom = 14 };
    var report = Report{ .alloc = arena.allocator(), .query = &qs };
    qs.hits = report.hits();
    const surf = qs.asSurface();
    const area = [_][]const rs.TilePoint{&.{ .{ .x = 0, .y = 0 }, .{ .x = 2000, .y = 0 }, .{ .x = 2000, .y = 2000 }, .{ .x = 0, .y = 2000 } }};
    const line = [_][]const rs.TilePoint{&.{ .{ .x = 0, .y = 1010 }, .{ .x = 2000, .y = 1010 } }};
    const Draw = struct {
        fn mark(s: rs.Surface, class: []const u8, id: []const u8, prio: i64, x: i32) !void {
            const m = rs.FeatureMeta{ .class = class, .s57_json = id, .display_priority = prio };
            try s.beginFeature(&m);
            try s.drawSymbol("X", .{ .x = x, .y = 1000 }, 0, 1, false, .point, null);
            try s.endFeature();
        }
    };
    // The order of the drawing: the ground first, and the light of the other
    // buoy last.
    const depth = rs.FeatureMeta{ .class = "DepthArea", .display_priority = 3 };
    try surf.beginFeature(&depth);
    try surf.fillArea("DEPDW", &area, null);
    try surf.endFeature();
    const contour = rs.FeatureMeta{ .class = "DepthContour", .display_priority = 15 };
    try surf.beginFeature(&contour);
    try surf.strokeLine("DEPCN", 1, .solid, &line, null);
    try surf.endFeature();
    // An area and a line with the priority of the marks come after them.
    const zone = rs.FeatureMeta{ .class = "Zone", .display_priority = 24 };
    try surf.beginFeature(&zone);
    try surf.fillArea("CHMGD", &area, null);
    try surf.endFeature();
    const leading = rs.FeatureMeta{ .class = "Leading", .display_priority = 24 };
    try surf.beginFeature(&leading);
    try surf.strokeLine("CHBLK", 1, .solid, &line, null);
    try surf.endFeature();
    try Draw.mark(surf, "BuoyLateral", "9", 24, 1060);
    try Draw.mark(surf, "BuoyLateral", "8", 24, 1005);
    try Draw.mark(surf, "LightAllAround", "8", 24, 1006);
    try Draw.mark(surf, "LightAllAround", "9", 24, 1060);
    // The legs of a sector light are lines, but the light comes with the points.
    try Draw.mark(surf, "LightSectored", "", 24, 1080);
    const legs = rs.FeatureMeta{ .class = "LightSectored", .display_priority = 24 };
    try surf.beginFeature(&legs);
    try surf.strokeLine("CHBLK", 1, .dashed, &line, null);
    try surf.endFeature();
    // The same buoy again, from the tile beside it.
    try Draw.mark(surf, "BuoyLateral", "8", 24, 1005);
    // A wreck first draws its area, and then its danger sign on top.
    const wreck = rs.FeatureMeta{ .class = "Wreck", .display_priority = 12 };
    try surf.beginFeature(&wreck);
    try surf.fillArea("DEPVS", &area, null);
    try surf.endFeature();
    try Draw.mark(surf, "Wreck", "", 30, 1090);

    try report.send(&cb);
    try std.testing.expectEqualStrings("Wreck LightAllAround8 BuoyLateral8 LightAllAround9 BuoyLateral9 LightSectored Leading Zone DepthContour DepthArea ", seen.text.items);
}
