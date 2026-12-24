//! The signs of a small area. The signs of a pattern stand on a fixed grid of
//! the chart, up to 40 mm apart, so a small or thin area can lie between them
//! and show none. S-52 PresLib 8.5.4 wants the signs of such an area closer
//! together.
//!
//! Only the bake has the whole area, as a tile has a part of it. So the bake
//! looks at each area with a pattern: when the grid gives no whole sign, it
//! writes the signs as points in place of the pattern. They stand on the same
//! grid with half the step, else with a quarter, else one stands in the middle.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A place in px at the zoom of the tile, from the corner of the world.
pub const Point = struct { x: f64, y: f64 };

/// One pattern in px.
pub const Info = struct {
    symbol: []const u8,
    /// The step between two signs of a row, and between two rows.
    step: Point,
    /// Each second row starts half a step later.
    staggered: bool,
    /// The drawing of the sign, from its pivot.
    min: Point,
    max: Point,

    fn half(self: Info) Point {
        return .{ .x = (self.max.x - self.min.x) / 2, .y = (self.max.y - self.min.y) / 2 };
    }
    fn middle(self: Info) Point {
        return .{ .x = (self.max.x + self.min.x) / 2, .y = (self.max.y + self.min.y) / 2 };
    }
};

/// The places for the pivots of the signs of an area. Null when the pattern
/// itself has a whole sign in the area, or when the area is smaller than a sign.
/// `rings` has the outer rings and the holes in any order, and `inside` is a
/// place in the area for a sign that fits nowhere on the grid.
pub fn place(a: Allocator, rings: []const []const Point, info: Info, inside: Point) !?[]const Point {
    if (!(info.step.x > 0 and info.step.y > 0)) return null;
    const half = info.half();
    const box = bounds(rings) orelse return null;
    if (box.max.x - box.min.x < 2 * half.x or box.max.y - box.min.y < 2 * half.y) return null;
    if (surface(rings) < 4 * half.x * half.y) return null;

    // The pattern has the pivot of a sign on each place of the grid.
    const off = info.middle();
    var out: std.ArrayList(Point) = .empty;
    if (try onGrid(a, rings, box, info, 1, off, null)) return null;
    for ([_]f64{ 2, 4 }) |parts| {
        _ = try onGrid(a, rings, box, info, parts, .{ .x = 0, .y = 0 }, &out);
        if (out.items.len > 0) break;
    } else try out.append(a, inside);
    for (out.items) |*p| p.* = .{ .x = p.x - off.x, .y = p.y - off.y };
    return out.items;
}

const Box = struct { min: Point, max: Point };

fn bounds(rings: []const []const Point) ?Box {
    var b: ?Box = null;
    for (rings) |ring| for (ring) |p| {
        if (b) |*o| {
            o.min = .{ .x = @min(o.min.x, p.x), .y = @min(o.min.y, p.y) };
            o.max = .{ .x = @max(o.max.x, p.x), .y = @max(o.max.y, p.y) };
        } else b = .{ .min = p, .max = p };
    };
    return b;
}

/// The px² of the area: the largest ring less the others that lie in it. The
/// holes of a chart have the other direction or the same, so the sign of a ring
/// says nothing, and the sum by the even-odd rule is not needed here: more
/// outer rings only make the area larger.
fn surface(rings: []const []const Point) f64 {
    var most: f64 = 0;
    for (rings) |ring| {
        var twice: f64 = 0;
        for (ring, 0..) |p, i| {
            const q = ring[(i + 1) % ring.len];
            twice += p.x * q.y - q.x * p.y;
        }
        most = @max(most, @abs(twice) / 2);
    }
    return most;
}

/// Looks at each place of the grid with `1 / parts` of the step. A sign has its
/// middle `off` beside the place. With `out` it adds the middle of each whole
/// sign, and without it stops at the first one. Gives whether there is one.
fn onGrid(a: Allocator, rings: []const []const Point, box: Box, info: Info, parts: f64, off: Point, out: ?*std.ArrayList(Point)) !bool {
    const half = info.half();
    const step: Point = .{ .x = info.step.x / parts, .y = info.step.y / parts };
    var edges: std.ArrayList([2]f64) = .empty;
    defer edges.deinit(a);
    var any = false;
    var row = @ceil((box.min.y + half.y - off.y) / step.y - 0.5);
    while (true) : (row += 1) {
        const y = (row + 0.5) * step.y + off.y;
        if (y + half.y > box.max.y) break;
        // What the edges take of the band of this row.
        edges.clearRetainingCapacity();
        for (rings) |ring| for (ring, 0..) |p, i| {
            if (span(p, ring[(i + 1) % ring.len], y - half.y, y + half.y)) |s| try edges.append(a, s);
        };
        std.mem.sort([2]f64, edges.items, {}, struct {
            fn less(_: void, l: [2]f64, r: [2]f64) bool {
                return l[0] < r[0];
            }
        }.less);
        const shift: f64 = if (info.staggered and @mod(row, 2) == 1) 1 else 0.5;
        // Between two edges with room for a sign, all is inside or all outside.
        var from: f64 = -std.math.inf(f64);
        for (edges.items) |e| {
            defer from = @max(from, e[1]);
            if (e[0] - from < 2 * half.x or from == -std.math.inf(f64)) continue;
            if (!isInside(rings, .{ .x = (from + e[0]) / 2, .y = y })) continue;
            var col = @ceil((from + half.x - off.x) / step.x - shift);
            while (true) : (col += 1) {
                const x = (col + shift) * step.x + off.x;
                if (x + half.x > e[0]) break;
                any = true;
                const list = out orelse return true;
                try list.append(a, .{ .x = x, .y = y });
            }
        }
    }
    return any;
}

/// The part of the line in the band, from left to right. Null outside the band.
fn span(p: Point, q: Point, top: f64, bottom: f64) ?[2]f64 {
    const lo, const hi = if (p.y <= q.y) .{ p, q } else .{ q, p };
    if (hi.y < top or lo.y > bottom) return null;
    if (hi.y == lo.y) return .{ @min(p.x, q.x), @max(p.x, q.x) };
    const slope = (hi.x - lo.x) / (hi.y - lo.y);
    const a = lo.x + slope * (@max(top, lo.y) - lo.y);
    const b = lo.x + slope * (@min(bottom, hi.y) - lo.y);
    return .{ @min(a, b), @max(a, b) };
}

fn isInside(rings: []const []const Point, at: Point) bool {
    var in = false;
    for (rings) |ring| for (ring, 0..) |p, i| {
        const q = ring[(i + 1) % ring.len];
        if ((p.y > at.y) == (q.y > at.y)) continue;
        if (at.x < p.x + (at.y - p.y) / (q.y - p.y) * (q.x - p.x)) in = !in;
    };
    return in;
}

const testing = std.testing;

/// A pattern with a sign of 10 by 4 px each 40 by 30 px. The pivot is the lower
/// right corner of the sign.
const test_info: Info = .{
    .symbol = "TEST01P",
    .step = .{ .x = 40, .y = 30 },
    .staggered = true,
    .min = .{ .x = -10, .y = -4 },
    .max = .{ .x = 0, .y = 0 },
};

fn rect(x0: f64, y0: f64, x1: f64, y1: f64) [4]Point {
    return .{ .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y0 }, .{ .x = x1, .y = y1 }, .{ .x = x0, .y = y1 } };
}

fn testPlace(a: Allocator, rings: []const []const Point) !?[]const Point {
    return place(a, rings, test_info, .{ .x = -1, .y = -1 });
}

test "a large area keeps its pattern" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A step in each direction and the sign beside it always have one whole sign.
    var i: f64 = 0;
    while (i < 40) : (i += 1) {
        const r = rect(i, i * 2, i + 51, i * 2 + 65);
        try testing.expectEqual(null, try testPlace(a, &.{&r}));
    }
}

test "an area between two signs gets its own, each whole and on the grid" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The pattern has the pivots at y 15, 45, ..., so it has no whole sign from 16 to 40.
    const r = rect(3, 16, 90, 40);
    const signs = (try testPlace(a, &.{&r})).?;
    try testing.expect(signs.len > 1);
    for (signs) |p| {
        try testing.expect(p.x - 10 >= 3 and p.x <= 90 and p.y - 4 >= 16 and p.y <= 40);
        // The middle is on the grid with half the step: the rows at 7.5, 22.5, ...
        const row = (p.y - 2) / 15 - 0.5;
        try testing.expectApproxEqAbs(@round(row), row, 1e-9);
        const col = (p.x - 5) / 20 - @as(f64, if (@mod(@round(row), 2) == 1) 1 else 0.5);
        try testing.expectApproxEqAbs(@round(col), col, 1e-9);
    }
}

test "an area with room for one sign off the grid has it in the middle" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The grid with a quarter of the step has the rows at 3.75, 11.25, ...
    const r = rect(100, 5, 112, 10);
    const signs = (try place(a, &.{&r}, test_info, .{ .x = 106, .y = 7.5 })).?;
    try testing.expectEqualSlices(Point, &.{.{ .x = 111, .y = 9.5 }}, signs);
}

test "an area smaller than its sign has none, and keeps what it has" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const low = rect(100, 5, 190, 8);
    try testing.expectEqual(null, try testPlace(a, &.{&low}));
    // Larger than the sign in both directions, and with less surface.
    const thin = [_]Point{ .{ .x = 100, .y = 5 }, .{ .x = 101, .y = 5 }, .{ .x = 121, .y = 12 }, .{ .x = 120, .y = 12 } };
    try testing.expectEqual(null, try testPlace(a, &.{&thin}));
    try testing.expectEqual(null, try testPlace(a, &.{}));
}

test "no sign stands in a hole" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = rect(3, 16, 90, 40);
    const all = (try testPlace(a, &.{&r})).?;
    // A hole at the first sign takes this one alone.
    const p = all[0];
    const hole = rect(p.x - 6, p.y - 3, p.x - 4, p.y - 1);
    for ([_][]const []const Point{ &.{ &r, &hole }, &.{ &hole, &r } }) |rings| {
        const signs = (try testPlace(a, rings)).?;
        try testing.expectEqualSlices(Point, all[1..], signs);
    }
}
