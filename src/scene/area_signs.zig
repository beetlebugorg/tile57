//! One sign of an area in each view that shows a part of the area.
//!
//! An area has its signs at one place, near its middle. S-100 Part 9a (area
//! placement `visibleParts`, the default) puts a sign in the visible part of the
//! surface, so a view of a corner of a large area needs the sign too. A tile does
//! not know the view. So the bake gives it spare places: the `area_signs` layer
//! has one place in each cell of a grid, inside the area. A renderer that knows
//! its view draws the signs at the first place when it is in the view, and at one
//! spare place when it is not.
//!
//! All signs of an area move together, because some are made for one point, such
//! as a sign and the letter in it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const mvt = @import("tiles").mvt;
const mlt = @import("tiles").mlt;
const tile = @import("tiles").tile;
const rs = @import("render").surface;
const replay = @import("replay.zig");

/// Cells of the grid along a side of a tile: a place in each 64 px.
pub const GRID = 4;
const CELL: i32 = tile.EXTENT / GRID;

/// The number of an area that its signs and its spare places share. 0 = none.
/// A tile stores it as a signed number of 32 bits, so it is less than 2^31.
/// `dataset` is the name in the chart (DSNM): areas of two charts are apart.
pub fn areaNumber(dataset: []const u8, fi: usize) u32 {
    var h = std.hash.Wyhash.init(0);
    h.update(dataset);
    h.update(std.mem.asBytes(&std.mem.nativeToLittle(u64, fi)));
    return @max(1, @as(u31, @truncate(h.final())));
}

/// True when the area is larger than a cell of the grid. A smaller one has its
/// sign in almost each view of it, and gets no spare places.
pub fn isLarge(rings: []const []const mvt.Point) bool {
    var lo = [2]i32{ std.math.maxInt(i32), std.math.maxInt(i32) };
    var hi = [2]i32{ std.math.minInt(i32), std.math.minInt(i32) };
    for (rings) |r| for (r) |p| {
        lo = .{ @min(lo[0], p.x), @min(lo[1], p.y) };
        hi = .{ @max(hi[0], p.x), @max(hi[1], p.y) };
    };
    return @as(i64, hi[0]) - lo[0] > CELL or @as(i64, hi[1]) - lo[1] > CELL;
}

/// The spare places of an area in a tile. `rings` is the area there (even-odd),
/// `first` the first place in the same units, in or out of the tile. The cell of
/// the first place gets no spare.
pub fn spares(a: Allocator, rings: []const []const mvt.Point, first: ?mvt.Point) ![]const mvt.Point {
    var out = std.ArrayList(mvt.Point).empty;
    var row: i32 = 0;
    while (row < GRID) : (row += 1) {
        var col: i32 = 0;
        while (col < GRID) : (col += 1) {
            const x0 = col * CELL;
            const y0 = row * CELL;
            if (first) |p| if (p.x >= x0 and p.x < x0 + CELL and p.y >= y0 and p.y < y0 + CELL) continue;
            if (try middleInCell(a, rings, x0, y0)) |p| try out.append(a, p);
        }
    }
    return out.items;
}

const Seg = struct {
    a: mvt.Point,
    b: mvt.Point,
};

/// The point of a cell that is inside the area and the farthest from its edges,
/// of a set of samples. Null when the area has no sample in the cell.
fn middleInCell(a: Allocator, rings: []const []const mvt.Point, x0: i32, y0: i32) !?mvt.Point {
    const N = 8;
    const mid = mvt.Point{ .x = x0 + CELL / 2, .y = y0 + CELL / 2 };
    var near = std.ArrayList(Seg).empty;
    defer near.deinit(a);
    // The edges that can be nearer to a sample than the target in the cell.
    var close = std.ArrayList(Seg).empty;
    defer close.deinit(a);
    const reach = CELL;
    // The edges that a ray to the left of a sample can cross, or that are in the cell.
    var cut = false;
    for (rings) |r| {
        if (r.len < 3) continue;
        var j = r.len - 1;
        for (r, 0..) |p, i| {
            const q = r[j];
            j = i;
            if (@max(p.y, q.y) < y0 - reach or @min(p.y, q.y) > y0 + CELL + reach or @min(p.x, q.x) > x0 + CELL + reach) continue;
            const seg = Seg{ .a = p, .b = q };
            // The clip to the box of the tile made these: they are no edges of the area.
            const lo = -tile.BUFFER;
            const hi = tile.EXTENT + tile.BUFFER;
            const clip = (p.x == q.x and (p.x == lo or p.x == hi)) or (p.y == q.y and (p.y == lo or p.y == hi));
            if (!clip and @max(p.x, q.x) >= x0 - reach) try close.append(a, seg);
            if (@max(p.y, q.y) < y0 or @min(p.y, q.y) > y0 + CELL or @min(p.x, q.x) > x0 + CELL) continue;
            if (!clip and @max(p.x, q.x) >= x0) cut = true;
            try near.append(a, seg);
        }
    }
    if (!cut) return if (inside(near.items, mid)) mid else null;
    var best: ?mvt.Point = null;
    var best_d: f64 = 0;
    var sy: i32 = 0;
    while (sy < N) : (sy += 1) {
        var sx: i32 = 0;
        while (sx < N) : (sx += 1) {
            const p = mvt.Point{
                .x = x0 + @divTrunc((2 * sx + 1) * CELL, 2 * N),
                .y = y0 + @divTrunc((2 * sy + 1) * CELL, 2 * N),
            };
            // The middle of the cell is the target when no edge is near.
            const off = @max(@abs(p.x - mid.x), @abs(p.y - mid.y));
            var d: f64 = @floatFromInt(CELL / 2 - @as(i32, @intCast(off)) + CELL / 4);
            d *= d;
            if (best != null and d <= best_d) continue;
            for (close.items) |s| {
                d = @min(d, distance2(p, s));
                if (best != null and d <= best_d) break;
            } else if (inside(near.items, p)) {
                best = p;
                best_d = d;
            }
        }
    }
    return best;
}

fn inside(segs: []const Seg, p: mvt.Point) bool {
    var in = false;
    for (segs) |s| {
        if ((s.a.y > p.y) == (s.b.y > p.y)) continue;
        const t = @as(f64, @floatFromInt(@as(i64, p.y) - s.a.y)) / @as(f64, @floatFromInt(@as(i64, s.b.y) - s.a.y));
        const x = @as(f64, @floatFromInt(s.a.x)) + t * @as(f64, @floatFromInt(@as(i64, s.b.x) - s.a.x));
        if (@as(f64, @floatFromInt(p.x)) > x) in = !in;
    }
    return in;
}

/// The square of the distance.
fn distance2(p: mvt.Point, s: Seg) f64 {
    const ax: f64 = @floatFromInt(s.a.x);
    const ay: f64 = @floatFromInt(s.a.y);
    const dx = @as(f64, @floatFromInt(s.b.x)) - ax;
    const dy = @as(f64, @floatFromInt(s.b.y)) - ay;
    const px = @as(f64, @floatFromInt(p.x)) - ax;
    const py = @as(f64, @floatFromInt(p.y)) - ay;
    const len = dx * dx + dy * dy;
    const t = if (len > 0) std.math.clamp((px * dx + py * dy) / len, 0, 1) else 0;
    const ex = px - t * dx;
    const ey = py - t * dy;
    return ex * ex + ey * ey;
}

/// A sign of an area in a tile: its first place, or its spare places.
pub const Sign = struct {
    area: u32,
    first: bool,
    places: []const mvt.Point,
    symbol: []const u8 = "",
    rotation: f64 = 0,
    scale: f64 = 0,
    rot_north: bool = false,
    meta: rs.FeatureMeta = .{},
};

/// The signs of the large areas of one tile. The result has its own copy of
/// everything in `a`, so it can stay when the tile goes.
pub fn collect(a: Allocator, layers: []const mvt.DecodedLayer) ![]const Sign {
    var out = std.ArrayList(Sign).empty;
    for (layers) |layer| {
        const spare = std.mem.eql(u8, layer.name, LAYER);
        if (!spare and !std.mem.eql(u8, layer.name, "point_symbols")) continue;
        for (layer.features) |f| {
            const area = std.math.cast(u32, replay.propInt(f.properties, "area", 0)) orelse continue;
            if (area == 0) continue;
            var places = std.ArrayList(mvt.Point).empty;
            for (f.parts) |part| try places.appendSlice(a, part);
            if (places.items.len == 0) continue;
            if (!spare) {
                try out.append(a, .{ .area = area, .first = true, .places = places.items });
                continue;
            }
            try out.append(a, .{
                .area = area,
                .first = false,
                .places = places.items,
                .symbol = try a.dupe(u8, replay.propStr(f.properties, "symbol_name")),
                .rotation = replay.propF64(f.properties, "rotation_deg") orelse 0,
                .scale = replay.propF64(f.properties, "scale") orelse 0,
                .rot_north = replay.propInt(f.properties, "rot_north", 0) != 0,
                .meta = try ownMeta(a, replay.metaFromProps(f.properties)),
            });
        }
    }
    return out.items;
}

pub const LAYER = "area_signs";

fn ownMeta(a: Allocator, m: rs.FeatureMeta) !rs.FeatureMeta {
    var out = m;
    out.class = try a.dupe(u8, m.class);
    out.s57_json = "";
    out.cell_name = "";
    out.lnam = "";
    out.lnam_refs = "";
    out.date_start = try a.dupe(u8, m.date_start);
    out.date_end = try a.dupe(u8, m.date_end);
    return out;
}

/// A surface that gives each call to `inner`, and keeps the signs of the large
/// areas: `collect` for a chart that draws from its portrayal and has no tile.
/// `inner` is a surface of a view, so it has each optional call that is here.
pub const Tee = struct {
    a: Allocator,
    inner: rs.Surface,
    cur: rs.FeatureMeta = .{},
    signs: std.ArrayList(Sign) = .empty,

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
        .draw_depth_text = drawDepthText,
        .shallow_pattern = shallowPattern,
        .spare_symbol = spareSymbol,
    };

    pub fn surface(self: *Tee) rs.Surface {
        return .{ .ptr = self, .vtable = &vtable };
    }

    /// The signs since the last call: those of one tile.
    pub fn take(self: *Tee) []const Sign {
        defer self.signs = .empty;
        return self.signs.items;
    }

    fn of(ctx: *anyopaque) *Tee {
        return @ptrCast(@alignCast(ctx));
    }
    fn beginScene(ctx: *anyopaque, z: u8) rs.Error!void {
        return of(ctx).inner.beginScene(z);
    }
    fn beginFeature(ctx: *anyopaque, meta: *const rs.FeatureMeta) rs.Error!void {
        of(ctx).cur = meta.*;
        return of(ctx).inner.beginFeature(meta);
    }
    fn fillArea(ctx: *anyopaque, token: rs.ColorToken, rings: []const []const rs.TilePoint, depth: ?rs.DepthRange) rs.Error!void {
        return of(ctx).inner.fillArea(token, rings, depth);
    }
    fn fillPattern(ctx: *anyopaque, name: rs.SymbolName, rings: []const []const rs.TilePoint) rs.Error!void {
        return of(ctx).inner.fillPattern(name, rings);
    }
    fn strokeLine(ctx: *anyopaque, token: rs.ColorToken, width_px: f64, dash: rs.Dash, lines: []const []const rs.TilePoint, valdco: ?f64) rs.Error!void {
        return of(ctx).inner.strokeLine(token, width_px, dash, lines, valdco);
    }
    fn drawSymbol(ctx: *anyopaque, name: rs.SymbolName, at: rs.TilePoint, rot_deg: f64, scale: f64, rot_north: bool, placement: rs.SymbolPlacement, danger_depth: ?f64) rs.Error!void {
        const self = of(ctx);
        if (self.cur.area != 0 and placement == .point)
            try self.signs.append(self.a, .{ .area = self.cur.area, .first = true, .places = try self.a.dupe(mvt.Point, &.{at}) });
        return self.inner.drawSymbol(name, at, rot_deg, scale, rot_north, placement, danger_depth);
    }
    fn drawSounding(ctx: *anyopaque, depth_m: f64, swept: bool, low_acc: bool, at: rs.TilePoint) rs.Error!void {
        return of(ctx).inner.drawSounding(depth_m, swept, low_acc, at);
    }
    fn drawText(ctx: *anyopaque, text: []const u8, style: *const rs.TextStyle, at: rs.TilePoint) rs.Error!void {
        return of(ctx).inner.drawText(text, style, at);
    }
    fn endFeature(ctx: *anyopaque) rs.Error!void {
        return of(ctx).inner.endFeature();
    }
    fn endScene(ctx: *anyopaque, out: Allocator) rs.Error![]u8 {
        return of(ctx).inner.endScene(out);
    }
    fn sizeScale(ctx: *anyopaque) f64 {
        return of(ctx).inner.sizeScale();
    }
    fn setContourLadder(ctx: *anyopaque, ladder: []const f64) void {
        of(ctx).inner.setContourLadder(ladder);
    }
    fn drawContourLabel(ctx: *anyopaque, valdco_m: f64, at: rs.TilePoint) rs.Error!void {
        return of(ctx).inner.drawContourLabel(valdco_m, at);
    }
    fn drawDepthText(ctx: *anyopaque, value_m: f64, trailer: []const u8, style: *const rs.TextStyle, at: rs.TilePoint) rs.Error!void {
        return of(ctx).inner.drawDepthText(value_m, trailer, style, at);
    }
    fn shallowPattern(ctx: *anyopaque, depth: rs.DepthRange) bool {
        const f = of(ctx).inner.vtable.shallow_pattern orelse return false;
        return f(of(ctx).inner.ptr, depth);
    }
    fn spareSymbol(ctx: *anyopaque, name: rs.SymbolName, places: []const rs.TilePoint, rot_deg: f64, scale: f64, rot_north: bool) rs.Error!void {
        const self = of(ctx);
        if (places.len == 0) return;
        try self.signs.append(self.a, .{
            .area = self.cur.area,
            .first = false,
            .places = try self.a.dupe(mvt.Point, places),
            .symbol = try self.a.dupe(u8, name),
            .rotation = rot_deg,
            .scale = scale,
            .rot_north = rot_north,
            .meta = try ownMeta(self.a, self.cur),
        });
    }
};

/// The tiles of a view with their signs. Add each tile of the view, then place.
pub const View = struct {
    a: Allocator,
    w: f64,
    h: f64,
    /// Pixels of the view for each unit of a tile.
    scale: f64,
    /// The turn of the view in radians, about its middle.
    rotation: f64 = 0,
    tiles: std.ArrayList(Tile) = .empty,

    const Tile = struct { z: u8, x: u32, y: u32, left: f64, top: f64, signs: []const Sign };

    pub const Placed = struct { z: u8, x: u32, y: u32, left: f32, top: f32, at: mvt.Point, sign: *const Sign };

    /// `t` is a tile of scene.ViewTiles.
    pub fn add(self: *View, t: anytype, signs: []const Sign) !void {
        if (signs.len == 0) return;
        try self.tiles.append(self.a, .{ .z = t.z, .x = t.x, .y = t.y, .left = t.origin_x, .top = t.origin_y, .signs = signs });
    }

    fn position(self: *const View, t: *const Tile, p: mvt.Point) [2]f64 {
        const dx = t.left + @as(f64, @floatFromInt(p.x)) * self.scale - self.w / 2;
        const dy = t.top + @as(f64, @floatFromInt(p.y)) * self.scale - self.h / 2;
        const c = @cos(self.rotation);
        const s = @sin(self.rotation);
        return .{ dx * c - dy * s, dx * s + dy * c };
    }

    fn holds(self: *const View, p: [2]f64) bool {
        return @abs(p[0]) <= self.w / 2 and @abs(p[1]) <= self.h / 2;
    }

    /// Pixels between the signs of two areas, when the areas have the room.
    const APART = 48;

    const Area = struct {
        has_first: bool = false,
        n: f64 = 0,
        sum: [2]f64 = .{ 0, 0 },
        best: ?struct { tile: usize, at: mvt.Point, px: [2]f64, d: f64 } = null,
    };

    /// The signs to draw at a spare place: those of each area with no first place
    /// in the view. The place is the one nearest the middle of the places of the
    /// area that the view shows, so it is near the middle of the visible part. The
    /// signs of two areas are apart.
    pub fn place(self: *const View) ![]const Placed {
        var areas: std.AutoArrayHashMapUnmanaged(u32, Area) = .empty;
        var taken = std.ArrayList([2]f64).empty; // the places of signs in the view
        for (self.tiles.items) |*t| for (t.signs) |*s| for (s.places) |p| {
            const at = self.position(t, p);
            if (!self.holds(at)) continue;
            const g = try areas.getOrPut(self.a, s.area);
            if (!g.found_existing) g.value_ptr.* = .{};
            if (s.first) {
                g.value_ptr.has_first = true;
                try taken.append(self.a, at);
                continue;
            }
            g.value_ptr.n += 1;
            g.value_ptr.sum[0] += at[0];
            g.value_ptr.sum[1] += at[1];
        };
        for (areas.keys(), areas.values()) |number, *area| {
            if (area.has_first) continue;
            for (self.tiles.items, 0..) |*t, ti| for (t.signs) |*s| {
                if (s.first or s.area != number) continue;
                for (s.places) |p| {
                    const at = self.position(t, p);
                    if (!self.holds(at)) continue;
                    var d = std.math.hypot(at[0] - area.sum[0] / area.n, at[1] - area.sum[1] / area.n);
                    // Areas that all fill the view have one middle, and their signs
                    // must not be on top of each other.
                    for (taken.items) |o| if (std.math.hypot(at[0] - o[0], at[1] - o[1]) < APART) {
                        d += self.w + self.h;
                        break;
                    };
                    if (area.best == null or d < area.best.?.d) area.best = .{ .tile = ti, .at = p, .px = at, .d = d };
                }
            };
            if (area.best) |best| try taken.append(self.a, best.px);
        }
        var out = std.ArrayList(Placed).empty;
        for (self.tiles.items, 0..) |*t, ti| for (t.signs) |*s| {
            const area = areas.getPtr(s.area) orelse continue;
            if (area.has_first or s.first) continue;
            const best = area.best orelse continue;
            if (best.tile != ti) continue;
            for (s.places) |p| if (p.x == best.at.x and p.y == best.at.y) {
                try out.append(self.a, .{ .z = t.z, .x = t.x, .y = t.y, .left = @floatCast(t.left), .top = @floatCast(t.top), .at = p, .sign = s });
                break;
            };
        };
        return out.items;
    }
};

/// Draw the spare signs of the view on a picture (setOrigin).
pub fn drawOnPicture(view: *const View, ps: anytype) !void {
    for (try view.place()) |p| {
        ps.setOrigin(p.left, p.top);
        try draw(ps.asSurface(), p);
    }
}

/// Draw one placed sign. The surface already has the tile of the sign.
pub fn draw(surf: rs.Surface, p: View.Placed) !void {
    try surf.beginFeature(&p.sign.meta);
    try surf.drawSymbol(p.sign.symbol, p.at, p.sign.rotation, p.sign.scale, p.sign.rot_north, .point, null);
    try surf.endFeature();
}

test "each number of an area comes back from a tile" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (0..40) |fi| {
        const n = areaNumber("TS5TEST1.000", fi);
        try std.testing.expect(n != areaNumber("TS5TEST2.000", fi));
        const props = [_]mvt.Prop{.{ .key = "area", .value = .{ .int = n } }};
        const feats = [_]mvt.Feature{.{ .geom_type = .point, .parts = &.{&.{.{ .x = 5, .y = 6 }}}, .properties = &props }};
        const bytes = try mlt.encode(a, .{ .layers = &.{.{ .name = LAYER, .features = &feats }} });
        const got = try collect(a, try mlt.decode(a, bytes));
        try std.testing.expectEqual(1, got.len);
        try std.testing.expectEqual(n, got[0].area);
    }
}

test "spares: a place in each cell of a full tile, and none in the cell of the first place" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const full = [_]mvt.Point{ .{ .x = -64, .y = -64 }, .{ .x = 4160, .y = -64 }, .{ .x = 4160, .y = 4160 }, .{ .x = -64, .y = 4160 } };
    const all = try spares(arena.allocator(), &.{&full}, null);
    try std.testing.expectEqual(GRID * GRID, all.len);
    try std.testing.expectEqual(mvt.Point{ .x = CELL / 2, .y = CELL / 2 }, all[0]);
    try std.testing.expectEqual(GRID * GRID - 1, (try spares(arena.allocator(), &.{&full}, .{ .x = 100, .y = 100 })).len);
    // The first place is in another tile.
    try std.testing.expectEqual(GRID * GRID, (try spares(arena.allocator(), &.{&full}, .{ .x = 9000, .y = 100 })).len);
}

test "spares: each place is inside the area, and not in its hole" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const outer = [_]mvt.Point{ .{ .x = -64, .y = -64 }, .{ .x = 4160, .y = -64 }, .{ .x = -64, .y = 4160 } };
    const hole = [_]mvt.Point{ .{ .x = 100, .y = 100 }, .{ .x = 100, .y = 1300 }, .{ .x = 1300, .y = 1300 }, .{ .x = 1300, .y = 100 } };
    const got = try spares(arena.allocator(), &.{ &outer, &hole }, null);
    try std.testing.expect(got.len > 5 and got.len < GRID * GRID);
    for (got) |p| {
        try std.testing.expect(p.x + p.y < 4096);
        try std.testing.expect(!(p.x > 100 and p.x < 1300 and p.y > 100 and p.y < 1300));
    }
}

test "a view with no first place of an area gets one spare, and each of its signs is there" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const T = struct { z: u8 = 3, x: u32, y: u32 = 0, origin_x: f32, origin_y: f32 = 0 };
    const full = [_]mvt.Point{ .{ .x = -64, .y = -64 }, .{ .x = 4160, .y = -64 }, .{ .x = 4160, .y = 4160 }, .{ .x = -64, .y = 4160 } };
    const places = try spares(a, &.{&full}, null);
    const two = [_]Sign{
        .{ .area = 7, .first = false, .places = places, .symbol = "A" },
        .{ .area = 7, .first = false, .places = places, .symbol = "B" },
    };
    const home = [_]Sign{.{ .area = 7, .first = true, .places = &.{.{ .x = 3000, .y = 2000 }} }};
    var v = View{ .a = a, .w = 512, .h = 256, .scale = 256.0 / 4096.0 };
    try v.add(T{ .x = 0, .origin_x = 0 }, &two);
    try v.add(T{ .x = 1, .origin_x = 256 }, &two);
    const got = try v.place();
    try std.testing.expectEqual(2, got.len);
    try std.testing.expectEqual(got[0].at, got[1].at);
    try std.testing.expectEqual(got[0].x, got[1].x);
    try std.testing.expect(!std.mem.eql(u8, got[0].sign.symbol, got[1].sign.symbol));
    // The first place in the view: no spare. Just out of the view: one again.
    try v.add(T{ .x = 1, .origin_x = 256 }, &home);
    try std.testing.expectEqual(0, (try v.place()).len);
    v.tiles.items[2].left = 400;
    try std.testing.expectEqual(2, (try v.place()).len);
}

test "the signs of areas that all fill the view are apart" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const T = struct { z: u8 = 3, x: u32 = 0, y: u32 = 0, origin_x: f32 = 0, origin_y: f32 = 0 };
    const full = [_]mvt.Point{ .{ .x = -64, .y = -64 }, .{ .x = 4160, .y = -64 }, .{ .x = 4160, .y = 4160 }, .{ .x = -64, .y = 4160 } };
    const places = try spares(a, &.{&full}, null);
    const signs = [_]Sign{
        .{ .area = 1, .first = false, .places = places },
        .{ .area = 2, .first = false, .places = places },
        .{ .area = 3, .first = false, .places = places },
        .{ .area = 4, .first = true, .places = &.{.{ .x = 2560, .y = 2560 }} },
    };
    var v = View{ .a = a, .w = 256, .h = 256, .scale = 256.0 / 4096.0 };
    try v.add(T{}, &signs);
    const got = try v.place();
    try std.testing.expectEqual(3, got.len);
    for (got, 0..) |p, i| {
        try std.testing.expect(p.at.x != 2560 or p.at.y != 2560);
        for (got[0..i]) |o| try std.testing.expect(p.at.x != o.at.x or p.at.y != o.at.y);
    }
}
