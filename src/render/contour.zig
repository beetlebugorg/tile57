//! The safety contour that a chart can draw.
//!
//! A chart has some depth contours only, such as 3.6, 5.4, and 9.1 m. When it lacks the
//! safety contour of the mariner, S-52 (PresLib 10.5.12 and DEPCNT03) takes the next deeper
//! one, and the display must say so: water that is deep enough shows as unsafe.
//!
//! An area with less water than the contour at its shallow end and more at its deep end is
//! where that happens. It counts as unsafe as a whole, so the chart draws the line at its
//! deep end.

const std = @import("std");
const rs = @import("surface.zig");

pub const ContourSurface = struct {
    /// The contour of the mariner, in meters
    want: f32,
    /// Half of the view, in units of the tile
    half: [2]f64,
    /// The middle of the view in the current tile. `chart.composeReplay` sets both.
    qx: f64 = 0,
    qy: f64 = 0,
    /// The deepest contour that stands for `want` in the view
    drawn: ?f32 = null,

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

    pub fn asSurface(self: *ContourSurface) rs.Surface {
        return .{ .ptr = self, .vtable = &vtable };
    }

    fn fillArea(ctx: *anyopaque, _: rs.ColorToken, rings: []const []const rs.TilePoint, depth: ?rs.DepthRange) rs.Error!void {
        const self: *ContourSurface = @ptrCast(@alignCast(ctx));
        const d = depth orelse return;
        if (!(d.d1 < self.want and d.d2 > self.want)) return;
        if (self.drawn) |now| if (d.d2 <= now) return;
        if (!self.inView(rings)) return;
        self.drawn = d.d2;
    }

    /// If a part of an area is in the view. An edge in the view has the area on one of
    /// its sides. With no edge there, the view is in the area or out of it as a whole.
    fn inView(self: *const ContourSurface, rings: []const []const rs.TilePoint) bool {
        const mid = [2]f64{ self.qx, self.qy };
        var inside = false;
        for (rings) |ring| for (ring, 0..) |p, i| {
            const q = ring[(i + 1) % ring.len];
            const a = [2]f64{ @as(f64, @floatFromInt(p.x)) - mid[0], @as(f64, @floatFromInt(p.y)) - mid[1] };
            const b = [2]f64{ @as(f64, @floatFromInt(q.x)) - mid[0], @as(f64, @floatFromInt(q.y)) - mid[1] };
            if (crosses(a, b, self.half)) return true;
            if ((a[1] > 0) != (b[1] > 0) and a[0] + (b[0] - a[0]) * a[1] / (a[1] - b[1]) > 0) inside = !inside;
        };
        return inside;
    }

    /// If a part of the line from `a` to `b` is in the box around 0 with these half sides.
    fn crosses(a: [2]f64, b: [2]f64, half: [2]f64) bool {
        var from: f64 = 0;
        var to: f64 = 1;
        for (a, b, half) |u, v, h| {
            const d = v - u;
            if (d == 0) {
                if (@abs(u) >= h) return false;
                continue;
            }
            const t0 = (-h - u) / d;
            const t1 = (h - u) / d;
            from = @max(from, @min(t0, t1));
            to = @min(to, @max(t0, t1));
        }
        return from < to;
    }

    fn beginScene(_: *anyopaque, _: u8) rs.Error!void {}
    fn beginFeature(_: *anyopaque, _: *const rs.FeatureMeta) rs.Error!void {}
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

test "the deep end of the area around the contour is the line of the chart" {
    const box = [_]rs.TilePoint{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 10 }, .{ .x = 0, .y = 10 } };
    const far = [_]rs.TilePoint{ .{ .x = 900, .y = 0 }, .{ .x = 910, .y = 0 }, .{ .x = 910, .y = 10 } };
    const Case = struct { want: f32, drawn: ?f32 };
    // The chart has 0, 1.8, 3.6, 5.4, and 9.1 m, and 5 to 50 m outside the view.
    for ([_]Case{
        .{ .want = 5, .drawn = 5.4 },
        .{ .want = 2, .drawn = 3.6 },
        // It has these.
        .{ .want = 1.8, .drawn = null },
        .{ .want = 5.4, .drawn = null },
        // All water is safe, or none is.
        .{ .want = 0, .drawn = null },
        .{ .want = 20, .drawn = null },
    }) |c| {
        var s: ContourSurface = .{ .want = c.want, .half = .{ 100, 100 } };
        const surf = s.asSurface();
        const depths = [_]f32{ 0, 1.8, 3.6, 5.4, 9.1 };
        for (depths[0 .. depths.len - 1], depths[1..]) |d1, d2| try surf.fillArea("DEPMS", &.{&box}, .{ .d1 = d1, .d2 = d2 });
        try surf.fillArea("DEPMS", &.{&far}, .{ .d1 = 0, .d2 = 50 });
        try surf.fillArea("LANDA", &.{&box}, null);
        try std.testing.expectEqual(c.drawn, s.drawn);
    }
}

test "an area counts only when a part of it is in the view" {
    const R = []const rs.TilePoint;
    const big: R = &.{ .{ .x = 0, .y = 0 }, .{ .x = 200, .y = 0 }, .{ .x = 200, .y = 200 }, .{ .x = 0, .y = 200 } };
    const Case = struct { rings: []const R, seen: bool };
    for ([_]Case{
        // Its box is around the view, and it goes past a corner.
        .{ .rings = &.{&.{ .{ .x = 0, .y = 0 }, .{ .x = 100, .y = 0 }, .{ .x = 0, .y = 100 } }}, .seen = false },
        .{ .rings = &.{&.{ .{ .x = 0, .y = 0 }, .{ .x = 160, .y = 0 }, .{ .x = 0, .y = 160 } }}, .seen = true },
        .{ .rings = &.{big}, .seen = true },
        // The view is in a hole.
        .{ .rings = &.{ big, &.{ .{ .x = 70, .y = 70 }, .{ .x = 90, .y = 70 }, .{ .x = 90, .y = 90 }, .{ .x = 70, .y = 90 } } }, .seen = false },
        // The hole is in the view, or it ends in the view.
        .{ .rings = &.{ big, &.{ .{ .x = 79, .y = 79 }, .{ .x = 81, .y = 79 }, .{ .x = 81, .y = 81 }, .{ .x = 79, .y = 81 } } }, .seen = true },
        .{ .rings = &.{ big, &.{ .{ .x = 70, .y = 70 }, .{ .x = 81, .y = 70 }, .{ .x = 81, .y = 90 }, .{ .x = 70, .y = 90 } } }, .seen = true },
        // It ends at the side of the view.
        .{ .rings = &.{&.{ .{ .x = 0, .y = 0 }, .{ .x = 78, .y = 0 }, .{ .x = 78, .y = 200 }, .{ .x = 0, .y = 200 } }}, .seen = false },
        .{ .rings = &.{}, .seen = false },
    }) |c| {
        var s: ContourSurface = .{ .want = 5, .half = .{ 2, 2 }, .qx = 80, .qy = 80 };
        try s.asSurface().fillArea("DEPMS", c.rings, .{ .d1 = 3, .d2 = 10 });
        try std.testing.expectEqual(c.seen, s.drawn != null);
    }
}
