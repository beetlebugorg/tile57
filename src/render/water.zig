//! How far the water of a chart goes from a point, in each direction. An app asks
//! it for an effect that must stay on the water, such as the ripple of a touch.
//!
//! The tiles at the point go through `WaterSurface`, which paints the depth areas
//! and the land into a small mask, with one cell for each pixel of the view.
//! `reach` then walks from the middle until the water ends.
const std = @import("std");
const rs = @import("surface.zig");
const resolve = @import("resolve.zig");

/// The largest distance, in pixels of the view. The tiles beside the one at the
/// point are in reach of it, and no others.
pub const MAX_PX = 64;

/// The level of the tile that a map with tiles of 512 px draws for a view at `zoom`.
/// The water must end where the shore of that tile is.
pub fn level(zoom: f64) f64 {
    // The margin is for the round trip of a zoom through its scale.
    return @floor(zoom - 1 + 1e-9);
}

const SIDE = 2 * MAX_PX + 1;
const Mask = std.StaticBitSet(SIDE * SIDE);

pub const WaterSurface = struct {
    /// The point, in the units of the tile that comes through.
    qx: f64 = 0,
    qy: f64 = 0,
    view_zoom: f64,
    units_per_px: f64,
    water: Mask = .empty,
    land: Mask = .empty,
    cur: rs.FeatureMeta = .{},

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
    };

    pub fn asSurface(self: *WaterSurface) rs.Surface {
        return .{ .ptr = self, .vtable = &vtable };
    }

    /// Fills `out` with the pixels of water from the point to the first cell that
    /// is no water, at most `max_px`. The first direction is `bearing`, in degrees
    /// from north, and the others follow clockwise around the whole circle.
    ///
    /// Two areas with one border can leave a cell between them, as the tile rounds
    /// each area by itself. So one empty cell does not end the water. Land does.
    pub fn reach(self: *const WaterSurface, max_px: f64, bearing: f64, out: []f32) void {
        const most = std.math.clamp(max_px, 0, MAX_PX);
        for (out, 0..) |*o, i| {
            const a = std.math.degreesToRadians(bearing + 360 * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(out.len)));
            var r: f64 = 0;
            var empty = false; // the cell before
            while (r < most) : (r += 1) {
                const col: usize = @intFromFloat(@round(MAX_PX + r * @sin(a)));
                const row: usize = @intFromFloat(@round(MAX_PX - r * @cos(a)));
                const cell = row * SIDE + col;
                if (self.land.isSet(cell)) break;
                const water = self.water.isSet(cell);
                if (empty and !water) break;
                empty = !water;
            }
            if (empty) r -= 1;
            o.* = @floatCast(@min(r, most));
        }
    }

    /// Adds the cells with their middle in the rings, by the even-odd rule.
    fn paint(self: *WaterSurface, mask: *Mask, rings: []const []const rs.TilePoint) void {
        // Bit c of a row: the cells left of column c change sides at an edge.
        var turns: [SIDE]std.StaticBitSet(SIDE + 1) = @splat(.empty);
        for (rings) |ring| {
            if (ring.len < 3) continue;
            var p = self.cellOf(ring[ring.len - 1]);
            for (ring) |point| {
                const q = self.cellOf(point);
                defer p = q;
                const top = @max(@ceil(@min(p[1], q[1])), 0);
                const end = @min(@ceil(@max(p[1], q[1])), SIDE);
                if (top >= end) continue;
                for (@intFromFloat(top)..@intFromFloat(end)) |row| {
                    const y: f64 = @floatFromInt(row);
                    const x = p[0] + (q[0] - p[0]) * (y - p[1]) / (q[1] - p[1]);
                    turns[row].toggle(@intFromFloat(std.math.clamp(@ceil(x), 0, SIDE)));
                }
            }
        }
        for (turns, 0..) |t, row| {
            var inside = false;
            var col: usize = SIDE;
            while (col > 0) : (col -= 1) {
                if (t.isSet(col)) inside = !inside;
                if (inside) mask.set(row * SIDE + col - 1);
            }
        }
    }

    fn cellOf(self: *const WaterSurface, p: rs.TilePoint) [2]f64 {
        return .{
            MAX_PX + (@as(f64, @floatFromInt(p.x)) - self.qx) / self.units_per_px,
            MAX_PX + (@as(f64, @floatFromInt(p.y)) - self.qy) / self.units_per_px,
        };
    }

    fn sp(ctx: *anyopaque) *WaterSurface {
        return @ptrCast(@alignCast(ctx));
    }
    fn beginFeature(ctx: *anyopaque, meta: *const rs.FeatureMeta) rs.Error!void {
        sp(ctx).cur = meta.*;
    }
    fn fillArea(ctx: *anyopaque, _: rs.ColorToken, rings: []const []const rs.TilePoint, _: ?rs.DepthRange) rs.Error!void {
        const self = sp(ctx);
        if (!resolve.scaminVisible(self.cur.scamin, self.view_zoom)) return;
        const eql = std.mem.eql;
        const class = self.cur.class;
        if (eql(u8, class, "DEPARE") or eql(u8, class, "DRGARE")) {
            self.paint(&self.water, rings);
        } else if (eql(u8, class, "LNDARE")) {
            self.paint(&self.land, rings);
        }
    }
    fn beginScene(_: *anyopaque, _: u8) rs.Error!void {}
    fn fillPattern(_: *anyopaque, _: rs.SymbolName, _: []const []const rs.TilePoint) rs.Error!void {}
    fn strokeLine(_: *anyopaque, _: rs.ColorToken, _: f64, _: rs.Dash, _: []const []const rs.TilePoint, _: ?f64) rs.Error!void {}
    fn drawSymbol(_: *anyopaque, _: rs.SymbolName, _: rs.TilePoint, _: f64, _: f64, _: bool, _: rs.SymbolPlacement, _: ?f64) rs.Error!void {}
    fn drawSounding(_: *anyopaque, _: f64, _: bool, _: bool, _: rs.TilePoint) rs.Error!void {}
    fn drawText(_: *anyopaque, _: []const u8, _: *const rs.TextStyle, _: rs.TilePoint) rs.Error!void {}
    fn endFeature(_: *anyopaque) rs.Error!void {}
    fn endScene(_: *anyopaque, out: std.mem.Allocator) rs.Error![]u8 {
        return out.alloc(u8, 0);
    }
};

test "the water ends at the land, at a hole, and at the edge of the chart" {
    var s: WaterSurface = .{ .qx = 1000, .qy = 1000, .view_zoom = 14, .units_per_px = 16 };
    const surf = s.asSurface();
    // Water 40 px to the east, 30 px to the south, and far to the north and west.
    const sea = [_]rs.TilePoint{ .{ .x = -5000, .y = -5000 }, .{ .x = 1000 + 40 * 16, .y = -5000 }, .{ .x = 1000 + 40 * 16, .y = 1000 + 30 * 16 }, .{ .x = -5000, .y = 1000 + 30 * 16 } };
    // A hole of 10 px that starts 20 px to the west.
    const hole = [_]rs.TilePoint{ .{ .x = 1000 - 30 * 16, .y = 900 }, .{ .x = 1000 - 20 * 16, .y = 900 }, .{ .x = 1000 - 20 * 16, .y = 1100 }, .{ .x = 1000 - 30 * 16, .y = 1100 } };
    // Land over the water, 10 px to the north. It comes before the water.
    const land = [_]rs.TilePoint{ .{ .x = 900, .y = 0 }, .{ .x = 1100, .y = 0 }, .{ .x = 1100, .y = 1000 - 10 * 16 }, .{ .x = 900, .y = 1000 - 10 * 16 } };
    var meta: rs.FeatureMeta = .{ .class = "LNDARE" };
    try surf.beginFeature(&meta);
    try surf.fillArea("LANDA", &.{&land}, null);
    meta.class = "DEPARE";
    try surf.beginFeature(&meta);
    try surf.fillArea("DEPVS", &.{ &sea, &hole }, null);
    meta.class = "RESARE"; // no water
    try surf.beginFeature(&meta);
    try surf.fillArea("DEPVS", &.{&land}, null);
    var out: [4]f32 = undefined;
    s.reach(50, 0, &out);
    for ([_]f32{ 10, 40, 30, 20 }, out) |want, got| try std.testing.expectApproxEqAbs(want, got, 1);
    s.reach(15, 0, &out);
    try std.testing.expectEqual(@as(f32, 15), out[1]);
    s.reach(50, 90, &out);
    for ([_]f32{ 40, 30, 20, 10 }, out) |want, got| try std.testing.expectApproxEqAbs(want, got, 1);
    // From the land there is no water.
    s.qy = 500;
    s.water = .empty;
    s.land = .empty;
    s.paint(&s.water, &.{&sea});
    s.paint(&s.land, &.{&land});
    s.reach(50, 0, &out);
    try std.testing.expectEqualSlices(f32, &.{ 0, 0, 0, 0 }, &out);
}

test "a cell between two areas with one border does not end the water" {
    var s: WaterSurface = .{ .qx = 0, .qy = 0, .view_zoom = 14, .units_per_px = 16 };
    const far = 100 * 16;
    // Water to the south of 20 px north, and again from 21 px north.
    const south = [_]rs.TilePoint{ .{ .x = -far, .y = -20 * 16 + 4 }, .{ .x = far, .y = -20 * 16 + 4 }, .{ .x = far, .y = 30 * 16 }, .{ .x = -far, .y = 30 * 16 } };
    const north = [_]rs.TilePoint{ .{ .x = -far, .y = -far }, .{ .x = far, .y = -far }, .{ .x = far, .y = -20 * 16 - 4 }, .{ .x = -far, .y = -20 * 16 - 4 } };
    s.paint(&s.water, &.{&south});
    s.paint(&s.water, &.{&north});
    var out: [2]f32 = undefined;
    s.reach(50, 0, &out);
    try std.testing.expectEqualSlices(f32, &.{ 50, 30 }, &out);
    // The same cell as land is a shore.
    const land = [_]rs.TilePoint{ .{ .x = -far, .y = -20 * 16 - 4 }, .{ .x = far, .y = -20 * 16 - 4 }, .{ .x = far, .y = -20 * 16 + 4 }, .{ .x = -far, .y = -20 * 16 + 4 } };
    s.paint(&s.land, &.{&land});
    s.reach(50, 0, &out);
    try std.testing.expectEqualSlices(f32, &.{ 20, 30 }, &out);
}
