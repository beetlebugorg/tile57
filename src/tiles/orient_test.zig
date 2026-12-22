//! Tests of the ring order and the winding of a clipped area.
//!
//! A chart area is an even-odd set of rings: an exterior, its holes, and the
//! islands in the holes. The clip to a tile cuts each ring alone, and
//! `mvt.orientAreaRings` then finds which ring is a hole. Each case here makes
//! a source area, clips it to a box, and compares sample points. A point has
//! the same side in the source area and in the output, for both ways that a
//! reader of a tile fills an area:
//!
//! - the nonzero rule over all rings (the raster canvas and the tessellator),
//! - the MapLibre rule: a ring with the winding of an exterior starts a
//!   polygon, and each ring of the other winding after it is a hole of it.

const std = @import("std");
const mvt = @import("mvt.zig");
const tile = @import("tile.zig");

const Point = mvt.Point;
const Allocator = std.mem.Allocator;
const testing = std.testing;

/// The winding number of `ring` around the point (`x`, `y`).
fn winding(ring: []const Point, x: f64, y: f64) i32 {
    var n: i32 = 0;
    if (ring.len < 3) return 0;
    var q = ring[ring.len - 1];
    for (ring) |p| {
        const ax: f64 = @floatFromInt(q.x);
        const ay: f64 = @floatFromInt(q.y);
        const bx: f64 = @floatFromInt(p.x);
        const by: f64 = @floatFromInt(p.y);
        if ((ay > y) != (by > y) and x < (bx - ax) * (y - ay) / (by - ay) + ax) {
            n += if (by > ay) 1 else -1;
        }
        q = p;
    }
    return n;
}

fn inSource(rings: []const []const Point, x: f64, y: f64) bool {
    var n: i32 = 0;
    for (rings) |r| n += winding(r, x, y);
    return @mod(n, 2) != 0;
}

fn inNonzero(parts: []const []const Point, x: f64, y: f64) bool {
    var n: i32 = 0;
    for (parts) |r| n += winding(r, x, y);
    return n != 0;
}

fn inMapLibre(parts: []const []const Point, x: f64, y: f64) bool {
    var in_any = false;
    var in_cur = false;
    var first: i64 = 0;
    for (parts) |r| {
        const area = tile.ringArea2(r);
        if (area == 0) continue;
        if (first == 0) first = area;
        const in_ring = @mod(winding(r, x, y), 2) != 0;
        if ((area > 0) == (first > 0)) {
            in_any = in_any or in_cur;
            in_cur = in_ring;
        } else if (in_ring) {
            in_cur = false;
        }
    }
    return in_any or in_cur;
}

/// The distance from (`x`, `y`) to the nearest edge of `rings`.
fn edgeDistance(rings: []const []const Point, x: f64, y: f64) f64 {
    var best: f64 = std.math.inf(f64);
    for (rings) |r| {
        var q = r[r.len - 1];
        for (r) |p| {
            const ax = @as(f64, @floatFromInt(q.x)) - x;
            const ay = @as(f64, @floatFromInt(q.y)) - y;
            const dx: f64 = @floatFromInt(p.x - q.x);
            const dy: f64 = @floatFromInt(p.y - q.y);
            const len2 = dx * dx + dy * dy;
            const t = if (len2 == 0) 0 else std.math.clamp(-(ax * dx + ay * dy) / len2, 0, 1);
            best = @min(best, std.math.hypot(ax + t * dx, ay + t * dy));
            q = p;
        }
    }
    return best;
}

/// Clip `source` to `box`, orient it, and compare `samples` points. `slack`
/// is the distance from a source edge below which a point is skipped.
fn expectSameArea(a: Allocator, rnd: std.Random, source: []const []const Point, box: tile.Box, detail: ?tile.Detail, slack: f64, samples: usize) !void {
    var clipped = std.ArrayList([]const Point).empty;
    for (source) |r| {
        var c: []const Point = try tile.clipPolygon(a, r, box);
        if (detail) |d| if (c.len >= 3) {
            c = try tile.simplifyRing(a, c, d);
        };
        if (c.len >= 3) try clipped.append(a, c);
    }
    const out = try mvt.orientAreaRings(a, clipped.items);
    const span: f64 = @floatFromInt(box.max - box.min);
    const lo: f64 = @floatFromInt(box.min);
    for (0..samples) |_| {
        const x = lo + slack + rnd.float(f64) * (span - 2 * slack);
        const y = lo + slack + rnd.float(f64) * (span - 2 * slack);
        if (edgeDistance(source, x, y) <= slack) continue;
        const want = inSource(source, x, y);
        const nz = inNonzero(out, x, y);
        const ml = inMapLibre(out, x, y);
        if (nz == want and ml == want) continue;
        std.debug.print("at {d:.1},{d:.1}: source {}, nonzero {}, MapLibre {}\n", .{ x, y, want, nz, ml });
        for (source) |r| std.debug.print("  source  {any}\n", .{r});
        for (out) |r| std.debug.print("  output  {any}\n", .{r});
        return error.TestUnexpectedResult;
    }
}

fn rect(a: Allocator, x0: i32, y0: i32, x1: i32, y1: i32) ![]Point {
    return a.dupe(Point, &.{ .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y0 }, .{ .x = x1, .y = y1 }, .{ .x = x0, .y = y1 } });
}

/// Turn the ring to a random start vertex, and to a random direction: the
/// rings of a chart have no fixed start and no fixed winding.
fn shuffleRing(rnd: std.Random, r: []Point) void {
    std.mem.rotate(Point, r, rnd.uintLessThan(usize, r.len));
    if (rnd.boolean()) std.mem.reverse(Point, r);
}

const BOX: tile.Box = .{ .min = -64, .max = 1088 };

test "orientAreaRings: a hole that covers a corner of the tile stays a hole" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var prng = std.Random.DefaultPrng.init(1);
    const rnd = prng.random();

    // The exterior covers the tile, so the hole and the exterior share the
    // border of the tile after the clip. Each start vertex and each corner.
    const holes = [_][4]i32{
        .{ -900, -900, 500, 500 }, .{ 500, -900, 1900, 500 },  .{ -900, 500, 500, 1900 },
        .{ 500, 500, 1900, 1900 }, .{ -900, 300, 1900, 600 },  .{ 300, -900, 600, 1900 },
        .{ -900, 300, 500, 600 },  .{ 500, 300, 1900, 600 },   .{ 300, -900, 600, 500 },
        .{ 300, 500, 600, 1900 },  .{ -900, -900, 1900, 500 }, .{ -900, 500, 1900, 1900 },
    };
    for (holes) |h| for (0..4) |start| for ([_]bool{ false, true }) |turn| {
        const ext = try rect(a, -2000, -2000, 3000, 3000);
        const hole = try rect(a, h[0], h[1], h[2], h[3]);
        std.mem.rotate(Point, hole, start);
        if (turn) std.mem.reverse(Point, hole);
        try expectSameArea(a, rnd, &.{ ext, hole }, BOX, null, 2, 60);
        try expectSameArea(a, rnd, &.{ hole, ext }, BOX, null, 2, 60);
    };
}

test "orientAreaRings: a hole equal to the tile leaves no area" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var prng = std.Random.DefaultPrng.init(2);
    const rnd = prng.random();

    const ext = try rect(a, -3000, -3000, 4000, 4000);
    // The tile is inside the hole, and the hole has the ring of the tile.
    try expectSameArea(a, rnd, &.{ ext, try rect(a, -2000, -2000, 3000, 3000) }, BOX, null, 2, 60);
    try expectSameArea(a, rnd, &.{ ext, try rect(a, -64, -64, 1088, 1088) }, BOX, null, 2, 60);
    // An island in that hole is area again, also when it is equal to the tile.
    try expectSameArea(a, rnd, &.{ ext, try rect(a, -2000, -2000, 3000, 3000), try rect(a, -900, 200, 700, 1900) }, BOX, null, 2, 60);
    try expectSameArea(a, rnd, &.{ ext, try rect(a, -2000, -2000, 3000, 3000), try rect(a, -1000, -1000, 2000, 2000) }, BOX, null, 2, 60);
    // Two equal rings in the tile have no area between them.
    try expectSameArea(a, rnd, &.{ ext, try rect(a, 200, 200, 700, 700), try rect(a, 200, 200, 700, 700) }, BOX, null, 2, 60);
}

test "orientAreaRings: rings that touch, and an exterior that the clip cuts in parts" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var prng = std.Random.DefaultPrng.init(3);
    const rnd = prng.random();

    const ext = try rect(a, 0, 0, 1000, 1000);
    for (0..16) |_| {
        // The hole touches the exterior with a vertex, and with an edge.
        const tri = try a.dupe(Point, &.{ .{ .x = 0, .y = 500 }, .{ .x = 400, .y = 300 }, .{ .x = 400, .y = 700 } });
        shuffleRing(rnd, tri);
        try expectSameArea(a, rnd, &.{ tri, ext }, BOX, null, 2, 40);
        const side = try rect(a, 0, 300, 400, 700);
        shuffleRing(rnd, side);
        try expectSameArea(a, rnd, &.{ side, ext }, BOX, null, 2, 40);
        // Two holes touch at a vertex.
        const h1 = try rect(a, 200, 200, 500, 500);
        const h2 = try rect(a, 500, 500, 800, 800);
        shuffleRing(rnd, h1);
        shuffleRing(rnd, h2);
        try expectSameArea(a, rnd, &.{ h1, ext, h2 }, BOX, null, 2, 40);
        // A comb with its back outside the tile: the clip leaves three teeth
        // that the border of the tile joins. One tooth has a hole.
        const comb = try a.dupe(Point, &.{
            .{ .x = 100, .y = -500 }, .{ .x = 1000, .y = -500 }, .{ .x = 1000, .y = 900 }, .{ .x = 800, .y = 900 },
            .{ .x = 800, .y = -200 }, .{ .x = 700, .y = -200 },  .{ .x = 700, .y = 900 },  .{ .x = 400, .y = 900 },
            .{ .x = 400, .y = -200 }, .{ .x = 300, .y = -200 },  .{ .x = 300, .y = 900 },  .{ .x = 100, .y = 900 },
        });
        shuffleRing(rnd, comb);
        const gap = try rect(a, 450, -150, 650, 600);
        shuffleRing(rnd, gap);
        try expectSameArea(a, rnd, &.{ gap, comb }, BOX, null, 2, 60);
    }
}

test "orientAreaRings: one ring that passes a vertex two times" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var prng = std.Random.DefaultPrng.init(4);
    const rnd = prng.random();

    // Two holes that touch at a vertex, chained to one ring. The two loops
    // have opposite windings in `cross`, and the same winding in `turn`.
    const cross = [_]Point{
        .{ .x = 500, .y = 500 }, .{ .x = 200, .y = 500 }, .{ .x = 200, .y = 200 }, .{ .x = 500, .y = 200 },
        .{ .x = 500, .y = 500 }, .{ .x = 500, .y = 800 }, .{ .x = 800, .y = 800 }, .{ .x = 800, .y = 500 },
    };
    const turn = [_]Point{
        .{ .x = 500, .y = 500 }, .{ .x = 200, .y = 500 }, .{ .x = 200, .y = 200 }, .{ .x = 500, .y = 200 },
        .{ .x = 500, .y = 500 }, .{ .x = 800, .y = 500 }, .{ .x = 800, .y = 800 }, .{ .x = 500, .y = 800 },
    };
    // A hole that touches the exterior at a vertex, in one ring with it.
    const inner = [_]Point{
        .{ .x = 0, .y = 0 },   .{ .x = 1000, .y = 0 },  .{ .x = 1000, .y = 1000 }, .{ .x = 0, .y = 1000 },
        .{ .x = 0, .y = 500 }, .{ .x = 400, .y = 700 }, .{ .x = 400, .y = 300 },   .{ .x = 0, .y = 500 },
    };
    const ext = try rect(a, 0, 0, 1000, 1000);
    for (0..16) |_| {
        for ([_][]const Point{ &cross, &turn }) |shape| {
            const r = try a.dupe(Point, shape);
            shuffleRing(rnd, r);
            try expectSameArea(a, rnd, &.{r}, BOX, null, 2, 60);
            try expectSameArea(a, rnd, &.{ r, ext }, BOX, null, 2, 60);
        }
        const r = try a.dupe(Point, &inner);
        shuffleRing(rnd, r);
        try expectSameArea(a, rnd, &.{r}, BOX, null, 2, 60);
    }
}

/// A star-shaped ring around (`cx`, `cy`) with radii from `r0` to `r1`.
fn blob(a: Allocator, rnd: std.Random, cx: f64, cy: f64, r0: f64, r1: f64) ![]Point {
    const n = rnd.intRangeAtMost(usize, 5, 24);
    const r = try a.alloc(Point, n);
    const turn = rnd.float(f64) * std.math.tau;
    for (r, 0..) |*p, i| {
        const t = turn + std.math.tau * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
        const d = r0 + rnd.float(f64) * (r1 - r0);
        p.* = .{ .x = @intFromFloat(@round(cx + d * @cos(t))), .y = @intFromFloat(@round(cy + d * @sin(t))) };
    }
    shuffleRing(rnd, r);
    return r;
}

test "orientAreaRings: each sample point of a random area keeps its side after the clip" {
    var prng = std.Random.DefaultPrng.init(0x57_57_57);
    const rnd = prng.random();
    for (0..1500) |round| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();

        // A grid of 3 by 3 holes in the exterior, larger than the tile. A
        // hole can have an island, and the island a hole. Each ring is in the
        // circle of radius cos(pi/5) of the ring around it, so no two cross.
        const scale: f64 = 300 + rnd.float(f64) * 5000;
        const ox = 512 + (rnd.float(f64) - 0.5) * 2 * scale;
        const oy = 512 + (rnd.float(f64) - 0.5) * 2 * scale;
        var rings = std.ArrayList([]const Point).empty;
        try rings.append(a, try blob(a, rnd, ox, oy, scale * 1.85, scale * 2.6));
        for (0..9) |i| {
            if (rnd.uintLessThan(u8, 5) == 0) continue;
            const cx = ox + (@as(f64, @floatFromInt(i % 3)) - 1) * scale * 0.7;
            const cy = oy + (@as(f64, @floatFromInt(i / 3)) - 1) * scale * 0.7;
            var r = scale * 0.34;
            for (0..3) |_| {
                try rings.append(a, try blob(a, rnd, cx, cy, r * 0.7, r));
                r *= 0.5;
                if (rnd.boolean()) break;
            }
        }
        rnd.shuffle([]const Point, rings.items);
        const detail: ?tile.Detail = switch (round % 3) {
            0 => null,
            1 => tile.Detail.native,
            else => tile.Detail.fill_down,
        };
        // The simplifier moves an edge up to the square root of eps2.
        const slack: f64 = if (detail) |d| @sqrt(@as(f64, @floatFromInt(d.eps2))) + 2 else 2;
        try expectSameArea(a, rnd, rings.items, BOX, detail, slack, 60);
    }
}
