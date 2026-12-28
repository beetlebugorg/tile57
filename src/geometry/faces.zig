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

/// The parts of rings from `split`: for each part its outer ring, and then its holes.
pub fn parts(a: Allocator, rings: []const []const Pt) ![]const []const []const Pt {
    const depth = try a.alloc(usize, rings.len);
    for (rings, depth, 0..) |ring, *d, i| {
        d.* = 0;
        for (rings, 0..) |other, j| d.* += @intFromBool(j != i and inside(ring, other));
    }
    var out = std.ArrayList([]const []const Pt).empty;
    for (rings, depth, 0..) |outer, d, i| {
        if (outer.len < 3 or d % 2 == 1) continue; // a hole
        var part = std.ArrayList([]const Pt).empty;
        try part.append(a, outer);
        for (rings, depth, 0..) |ring, e, j| {
            if (j != i and ring.len >= 3 and e == d + 1 and inside(ring, outer)) try part.append(a, ring);
        }
        try out.append(a, part.items);
    }
    return out.items;
}

/// Whether `ring` is inside of `other`. Each corner of a ring can be a corner of the
/// other one too, but the middle of an edge is never on the other ring.
fn inside(ring: []const Pt, other: []const Pt) bool {
    if (ring.len < 3) return false;
    var from = ring[ring.len - 1];
    for (ring) |to| {
        defer from = to;
        if (!to.eql(from)) return oddBeyond(&.{other}, from, to);
    }
    return false;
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

/// Whether the ground is on the left of the edge from `p` to `q`.
fn groundOnLeft(rings: []const []const Pt, p: Pt, q: Pt) bool {
    // Up is left of an edge that goes to the right, and right is left of one that goes down.
    return oddBeyond(rings, p, q) == if (p.x == q.x) q.y < p.y else q.x > p.x;
}

/// Whether the count of the edges beyond the middle of the edge from `p` to `q` is odd:
/// straight up, or to the right for an upright edge. The edge itself does not count.
fn oddBeyond(rings: []const []const Pt, p: Pt, q: Pt) bool {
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
    return beyond;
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
        const pieces = try split(a, rings);
        try t.expectEqual(2, pieces.len);
        for (pieces) |ring| {
            try t.expectEqual(5, ring.len);
            const west = ring[0].x < 10;
            for (ring) |p| try t.expect(if (west) p.x <= 10 else p.x >= 10);
        }
    }
}

test "a hole that touches the border at one point stays a hole" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const pieces = try split(arena.allocator(), &.{corners(&.{ .{ 0, 0 }, .{ 20, 0 }, .{ 20, 20 }, .{ 0, 20 }, .{ 0, 10 }, .{ 8, 14 }, .{ 8, 6 }, .{ 0, 10 } })});
    try t.expectEqual(2, pieces.len);
    try t.expectEqual(8, pieces[0].len + pieces[1].len);
    try t.expectEqual(3, @min(pieces[0].len, pieces[1].len));
}

test "the middle one of five squares that touch at corners is a part" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var squares: [5]boolean.Polygon = undefined;
    for (&squares, [_][2]i64{ .{ 1, 1 }, .{ 0, 2 }, .{ 2, 2 }, .{ 0, 0 }, .{ 2, 0 } }) |*square, at| {
        const ring = try a.alloc(Pt, 4);
        for (ring, [_][2]i64{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }) |*p, c| p.* = turned(at[0] + c[0], at[1] + c[1], 2);
        square.* = try a.dupe([]const Pt, &.{ring});
    }
    const found = try parts(a, try split(a, try boolean.unionAll(a, &squares)));
    try t.expectEqual(5, found.len);
    for (found) |part| try t.expectEqual(1, part.len);
}

test "the parts of random squares are the parts of their ground" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for (0..400) |seed| {
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        var rng = std.Random.DefaultPrng.init(seed);
        const random = rng.random();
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
                p.* = turned(u, v, seed);
            }
            try squares.append(a, try a.dupe([]const Pt, &.{ring}));
        };
        const all = try boolean.unionAll(a, squares.items);
        const rings = try split(a, all);
        for (rings) |ring| for (ring, 0..) |p, i| {
            for (ring[i + 1 ..]) |q| try t.expect(!p.eql(q));
        };
        // Each part of the board, found by filling, is one part of the rings.
        var left = board;
        const found = try parts(a, rings);
        var used: usize = 0;
        for (found) |part| used += part.len;
        try t.expectEqual(rings.len, used);
        var count: usize = 0;
        for (1..n + 1) |x| for (1..n + 1) |y| {
            if (!left[x][y]) continue;
            count += 1;
            const before = left;
            fill(&left, x, y);
            const home = for (found) |part| {
                if (inPart(part, x, y, seed)) break part;
            } else return error.NoPart;
            for (1..n + 1) |u| for (1..n + 1) |v| {
                try t.expectEqual(before[u][v] and !left[u][v], inPart(home, u, v, seed));
            };
        };
        try t.expectEqual(count, found.len);
        for (0..200) |_| {
            const x = random.intRangeAtMost(i64, -80, 170);
            const y = random.intRangeAtMost(i64, 0, 170);
            try t.expectEqual(boolean.pointInEvenOdd(all, x, y), boolean.pointInEvenOdd(rings, x, y));
        }
    }
}

/// A place of the board: as it is, turned by an eighth, or on a slant.
fn turned(u: i64, v: i64, seed: usize) Pt {
    return switch (seed % 3) {
        0 => .{ .x = u, .y = v },
        1 => .{ .x = u - v, .y = u + v },
        else => .{ .x = -6 * u, .y = -2 * u - 6 * v },
    };
}

fn inPart(part: []const []const Pt, x: usize, y: usize, seed: usize) bool {
    const p = turned(@intCast(10 * x + 5), @intCast(10 * y + 5), seed);
    return boolean.pointInEvenOdd(part, p.x, p.y);
}

fn fill(board: anytype, x: usize, y: usize) void {
    if (!board[x][y]) return;
    board[x][y] = false;
    fill(board, x + 1, y);
    fill(board, x - 1, y);
    fill(board, x, y + 1);
    fill(board, x, y - 1);
}
