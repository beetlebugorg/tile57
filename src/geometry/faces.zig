//! The parts of an area whose rings touch.
//!
//! Two parts of an area can touch at one point or at several. The edges are the same
//! then, whether a ring goes around both parts or around each one. `boolean.compute`
//! takes any of these ways, because the ground is the same. Who needs one place in
//! each part needs a ring around each part.

const std = @import("std");
const boolean = @import("boolean.zig");
const Pt = @import("plane.zig").Pt;
const Allocator = std.mem.Allocator;

/// A corner of ring `ring`, and one of its two edges: to the next corner or to the one before.
const Exit = struct { ring: usize, at: usize, ahead: bool };

/// The same ground (even-odd) with rings that visit no corner twice, and with one outer
/// ring for each part that touches others only at corners. A ring begins at a corner
/// that no other ring has, when there is one. `a` is an arena: the result shares rings with `rings`.
///
/// No two edges may cross or lie on each other, as in a result of `boolean.compute`.
pub fn split(a: Allocator, rings: []const []const Pt) ![]const []const Pt {
    var seen = std.AutoHashMap(Pt, u32).init(a);
    var shared: usize = 0;
    for (rings) |ring| if (ring.len >= 3) for (ring) |p| {
        const slot = try seen.getOrPutValue(p, 0);
        slot.value_ptr.* += 1;
        if (slot.value_ptr.* == 2) shared += 1;
    };
    if (shared == 0) return rings;

    var out = std.ArrayList([]const Pt).empty;
    var exits = std.array_hash_map.Auto(Pt, std.ArrayList(Exit)).empty;
    for (rings, 0..) |ring, r| {
        if (ring.len < 3) continue;
        var alone = true;
        for (ring, 0..) |p, i| {
            if (seen.get(p).? < 2) continue;
            alone = false;
            const slot = try exits.getOrPutValue(a, p, .empty);
            for ([_]bool{ true, false }) |ahead| try slot.value_ptr.append(a, .{ .ring = r, .at = i, .ahead = ahead });
        }
        if (alone) try out.append(a, ring);
    }
    for (exits.keys(), exits.values()) |p, list| std.mem.sort(Exit, list.items, Order{ .rings = rings, .at = p }, Order.before);

    // Each edge that leaves a shared corner with the ground on its left begins one walk.
    var used = std.AutoHashMap(Exit, void).init(a);
    for (exits.keys(), exits.values()) |p, list| {
        const first = @intFromBool(!groundOnLeft(rings, p, next(rings, list.items[0])));
        var k: usize = first;
        while (k < list.items.len) : (k += 2) {
            if (used.contains(list.items[k])) continue;
            try walk(a, rings, &seen, &exits, &used, list.items[k], &out);
        }
    }
    return out.items;
}

/// Goes once around the ground on the left of `begin`, and adds the rings of its border.
fn walk(a: Allocator, rings: []const []const Pt, seen: *const std.AutoHashMap(Pt, u32), exits: *const std.array_hash_map.Auto(Pt, std.ArrayList(Exit)), used: *std.AutoHashMap(Exit, void), begin: Exit, out: *std.ArrayList([]const Pt)) !void {
    var path = std.ArrayList(Pt).empty;
    var where = std.AutoHashMap(Pt, usize).init(a);
    var way = begin;
    while (true) {
        try used.put(way, {});
        const ring = rings[way.ring];
        const from = ring[way.at];
        try where.put(from, path.items.len);
        try path.append(a, from);
        var at = way.at;
        while (true) {
            at = if (way.ahead) (at + 1) % ring.len else (at + ring.len - 1) % ring.len;
            if (seen.get(ring[at]).? > 1) break;
            try path.append(a, ring[at]);
        }
        // A corner for the second time: what lies between is a ring of its own.
        if (where.get(ring[at])) |start| {
            const loop = path.items[start..];
            for (loop) |p| _ = where.remove(p);
            if (loop.len >= 3) try out.append(a, try fromOwnCorner(a, seen, loop));
            path.shrinkRetainingCapacity(start);
        }
        // The ground is on the left, so the next edge is the first one clockwise.
        const list = exits.get(ring[at]).?.items;
        const back = Exit{ .ring = way.ring, .at = at, .ahead = !way.ahead };
        const k = for (list, 0..) |e, i| {
            if (std.meta.eql(e, back)) break i;
        } else unreachable;
        way = list[(k + list.len - 1) % list.len];
        if (std.meta.eql(way, begin)) return;
    }
}

fn fromOwnCorner(a: Allocator, seen: *const std.AutoHashMap(Pt, u32), loop: []const Pt) ![]const Pt {
    const ring = try a.dupe(Pt, loop);
    for (ring, 0..) |p, i| if (seen.get(p).? < 2) {
        std.mem.rotate(Pt, ring, i);
        break;
    };
    return ring;
}

fn next(rings: []const []const Pt, e: Exit) Pt {
    const ring = rings[e.ring];
    return ring[if (e.ahead) (e.at + 1) % ring.len else (e.at + ring.len - 1) % ring.len];
}

/// The edges of a corner counterclockwise, from the direction of growing `x`.
const Order = struct {
    rings: []const []const Pt,
    at: Pt,

    fn before(o: Order, l: Exit, r: Exit) bool {
        const p = next(o.rings, l);
        const q = next(o.rings, r);
        const low = p.y < o.at.y or (p.y == o.at.y and p.x < o.at.x);
        const other = q.y < o.at.y or (q.y == o.at.y and q.x < o.at.x);
        if (low != other) return other;
        return boolean.signedArea(o.at, p, q) > 0;
    }
};

/// Whether the ground is on the left of the edge from `p` to `q`: counts the edges
/// beyond its middle, straight up, or to the right for an upright edge.
fn groundOnLeft(rings: []const []const Pt, p: Pt, q: Pt) bool {
    const upright = p.x == q.x;
    // Double places, so that the middle is a whole one.
    const mx: i128 = if (upright) @as(i128, p.y) + q.y else @as(i128, p.x) + q.x;
    const my: i128 = if (upright) @as(i128, p.x) + q.x else @as(i128, p.y) + q.y;
    var beyond = false;
    for (rings) |ring| {
        if (ring.len < 3) continue;
        var from = ring[ring.len - 1];
        for (ring) |to| {
            defer from = to;
            if ((from.eql(p) and to.eql(q)) or (from.eql(q) and to.eql(p))) continue;
            const ax: i128 = 2 * @as(i128, if (upright) from.y else from.x);
            const ay: i128 = 2 * @as(i128, if (upright) from.x else from.y);
            const bx: i128 = 2 * @as(i128, if (upright) to.y else to.x);
            const by: i128 = 2 * @as(i128, if (upright) to.x else to.y);
            if ((ax > mx) == (bx > mx)) continue;
            const over = (ay - my) * (bx - ax) + (by - ay) * (mx - ax);
            if ((over > 0) == (bx > ax)) beyond = !beyond;
        }
    }
    // Up is left of an edge that goes to the right, and right is left of one that goes down.
    return beyond == if (upright) q.y < p.y else q.x > p.x;
}

const t = std.testing;

fn corners(comptime list: []const [2]i64) []const Pt {
    return &struct {
        const ring = made: {
            var out: [list.len]Pt = undefined;
            for (list, &out) |p, *o| o.* = .{ .x = p[0], .y = p[1] };
            break :made out;
        };
    }.ring;
}

test "two parts that touch at two points are two rings" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const left = corners(&.{ .{ 0, 0 }, .{ 10, 5 }, .{ 4, 10 }, .{ 10, 15 }, .{ 0, 20 } });
    const right = corners(&.{ .{ 20, 0 }, .{ 20, 20 }, .{ 10, 15 }, .{ 16, 10 }, .{ 10, 5 } });
    const around = corners(&.{ .{ 0, 0 }, .{ 10, 5 }, .{ 20, 0 }, .{ 20, 20 }, .{ 10, 15 }, .{ 0, 20 } });
    const between = corners(&.{ .{ 10, 5 }, .{ 16, 10 }, .{ 10, 15 }, .{ 4, 10 } });
    const across = corners(&.{ .{ 0, 0 }, .{ 10, 5 }, .{ 4, 10 }, .{ 10, 15 }, .{ 20, 20 }, .{ 20, 0 }, .{ 10, 5 }, .{ 16, 10 }, .{ 10, 15 }, .{ 0, 20 } });
    for ([_][]const []const Pt{ &.{ left, right }, &.{ around, between }, &.{across} }) |rings| {
        const parts = try split(a, rings);
        try t.expectEqual(2, parts.len);
        for (parts) |ring| {
            try t.expectEqual(5, ring.len);
            const west = ring[0].x < 10;
            for (ring) |p| try t.expect(if (west) p.x <= 10 else p.x >= 10);
        }
    }
}

test "a hole that touches the border at one point stays a hole" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const parts = try split(arena.allocator(), &.{corners(&.{ .{ 0, 0 }, .{ 20, 0 }, .{ 20, 20 }, .{ 0, 20 }, .{ 0, 10 }, .{ 8, 14 }, .{ 8, 6 }, .{ 0, 10 } })});
    try t.expectEqual(2, parts.len);
    try t.expectEqual(8, parts[0].len + parts[1].len);
    try t.expectEqual(3, @min(parts[0].len, parts[1].len));
}

test "the parts of random squares are the parts of their ground" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for (0..400) |seed| {
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        var rng = std.Random.DefaultPrng.init(seed);
        const random = rng.random();
        // Squares of a board, turned by an eighth.
        const n = 7;
        var board = @as([n + 2][n + 2]bool, @splat(@splat(false)));
        var squares = std.ArrayList(boolean.Polygon).empty;
        for (1..n + 1) |x| for (1..n + 1) |y| {
            if (random.boolean()) continue;
            board[x][y] = true;
            const ring = try a.alloc(Pt, 4);
            for (ring, [_][2]usize{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }) |*p, c| {
                const u: i64 = @intCast(10 * (x + c[0]));
                const v: i64 = @intCast(10 * (y + c[1]));
                p.* = if (seed % 2 == 0) .{ .x = u, .y = v } else .{ .x = u - v, .y = u + v };
            }
            try squares.append(a, try a.dupe([]const Pt, &.{ring}));
        };
        const all = try boolean.unionAll(a, squares.items);
        const rings = try split(a, all);
        for (rings) |ring| for (ring, 0..) |p, i| {
            for (ring[i + 1 ..]) |q| try t.expect(!p.eql(q));
        };
        // Count the parts of the board by filling, and the outer rings.
        var parts: usize = 0;
        var left = board;
        for (1..n + 1) |x| for (1..n + 1) |y| {
            if (!left[x][y]) continue;
            parts += 1;
            fill(&left, x, y);
        };
        var outer: usize = 0;
        for (rings) |ring| {
            var low = ring[0];
            var low_at: usize = 0;
            for (ring, 0..) |p, i| if (p.y < low.y or (p.y == low.y and p.x < low.x)) {
                low = p;
                low_at = i;
            };
            // The ground above the lowest corner is inside of an outer ring only.
            const f = Exit{ .ring = 0, .at = low_at, .ahead = true };
            const b = Exit{ .ring = 0, .at = low_at, .ahead = false };
            const q = next(&.{ring}, f);
            const inward = boolean.signedArea(low, q, next(&.{ring}, b)) > 0;
            if (groundOnLeft(rings, low, q) == inward) outer += 1;
        }
        try t.expectEqual(parts, outer);
        for (0..200) |_| {
            const x = random.intRangeAtMost(i64, -80, 170);
            const y = random.intRangeAtMost(i64, 0, 170);
            try t.expectEqual(boolean.pointInEvenOdd(all, x, y), boolean.pointInEvenOdd(rings, x, y));
        }
    }
}

fn fill(board: anytype, x: usize, y: usize) void {
    if (!board[x][y]) return;
    board[x][y] = false;
    fill(board, x + 1, y);
    fill(board, x - 1, y);
    fill(board, x, y + 1);
    fill(board, x, y - 1);
}
