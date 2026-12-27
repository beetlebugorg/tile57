//! Union, common part, and difference of two polygons with whole numbers as corners.
//!
//! The numbers are degrees times 10,000,000 for the ownership of the charts, or the units
//! of a tile. The even-odd rule says what is in a polygon, so the direction of a ring has
//! no meaning, on the way in and on the way out. mvt.orientAreaRings sets it for a tile.
//!
//! A crossing of two edges is seldom at a whole number. Rounding it turns an edge a little,
//! and where two borders lie one unit apart the turned edge can cross a third one. So the
//! edges are rounded all together, with snap rounding (Hobby, "Practical segment
//! intersection with finite precision output", 1999):
//!
//! 1. A pixel is the unit square around a whole point, with its left and its lower side.
//!    The pixels with a corner or a crossing are hot.
//! 2. Each edge goes through the centre of each hot pixel that it touches. Then no two
//!    edges cross: they are apart, have an end in common, or are equal. No edge moves by
//!    more than one unit, about 1 cm on the ground. A border that two charts have in common
//!    stays one border.
//! 3. An edge is in the result when the operation has another answer on its two sides.
//!
//! Each step is one pass over a list that does not grow, so each input comes to an end. All
//! tests are exact, in i128. A ring stays closed in step 2, so the edges of the result
//! close too. The order of the result depends on the corners alone: the same input makes
//! the same bytes.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A point. i64 holds any coordinate (degrees × 10⁷, or world pixels) with headroom.
pub const Pt = struct {
    x: i64,
    y: i64,
    pub inline fn eql(a: Pt, b: Pt) bool {
        return a.x == b.x and a.y == b.y;
    }
};

/// A contour is an open ring (first vertex != last); a polygon is a set of
/// contours interpreted with the even-odd rule.
pub const Polygon = []const []const Pt;

pub const Op = enum { intersect, unite, diff, sym_diff };

// ---------------------------------------------------------------------------
// Exact predicates (i128).
// ---------------------------------------------------------------------------

/// Twice the signed area of triangle (a,b,c). >0 ⇔ c is left of the directed
/// edge a→b (counter-clockwise in a y-up frame). Exact in i128.
pub inline fn signedArea(a: Pt, b: Pt, c: Pt) i128 {
    const abx: i128 = @as(i128, b.x) - a.x;
    const aby: i128 = @as(i128, b.y) - a.y;
    const acx: i128 = @as(i128, c.x) - a.x;
    const acy: i128 = @as(i128, c.y) - a.y;
    return abx * acy - aby * acx;
}

// ---------------------------------------------------------------------------
// Segment intersection (exact classification, snapped point).
// ---------------------------------------------------------------------------

/// Segment-intersection result: `n` is 0 (disjoint), 1 (a single crossing at
/// `p0`), or 2 (a collinear overlap spanning [`p0`,`p1`]).
pub const Inter = struct { n: u2, p0: Pt, p1: Pt };

/// Intersect segment a0→a1 with b0→b1 on integer coordinates. Public so the
/// coverage clip (plane.zig) can reuse the exact classification + snapped point.
pub fn segIntersect(a0: Pt, a1: Pt, b0: Pt, b1: Pt) Inter {
    return findIntersection(a0, a1, b0, b1);
}

inline fn roundDiv(a: Pt, num: i128, den: i128, d: Pt) Pt {
    // a + (num/den)*d, rounded to the nearest integer point. den != 0.
    const t = @as(f64, @floatFromInt(num)) / @as(f64, @floatFromInt(den));
    const rx = @round(@as(f64, @floatFromInt(a.x)) + t * @as(f64, @floatFromInt(d.x)));
    const ry = @round(@as(f64, @floatFromInt(a.y)) + t * @as(f64, @floatFromInt(d.y)));
    return .{ .x = @intFromFloat(rx), .y = @intFromFloat(ry) };
}

/// 0 = disjoint, 1 = one crossing point (p0), 2 = collinear overlap [p0,p1].
fn findIntersection(a0: Pt, a1: Pt, b0: Pt, b1: Pt) Inter {
    const d0: Pt = .{ .x = a1.x - a0.x, .y = a1.y - a0.y };
    const d1: Pt = .{ .x = b1.x - b0.x, .y = b1.y - b0.y };
    const e: Pt = .{ .x = b0.x - a0.x, .y = b0.y - a0.y };

    const cross: i128 = @as(i128, d0.x) * d1.y - @as(i128, d0.y) * d1.x;
    if (cross != 0) {
        // Lines cross; solve for the two parameters exactly (as ratios).
        var sNum: i128 = @as(i128, e.x) * d1.y - @as(i128, e.y) * d1.x; // s = sNum/cross
        var tNum: i128 = @as(i128, e.x) * d0.y - @as(i128, e.y) * d0.x; // t = tNum/cross
        var den: i128 = cross;
        if (den < 0) {
            den = -den;
            sNum = -sNum;
            tNum = -tNum;
        }
        if (sNum < 0 or sNum > den) return .{ .n = 0, .p0 = a0, .p1 = a0 };
        if (tNum < 0 or tNum > den) return .{ .n = 0, .p0 = a0, .p1 = a0 };
        const ip = roundDiv(a0, sNum, den, d0);
        return .{ .n = 1, .p0 = ip, .p1 = ip };
    }
    // Parallel. Collinear iff b0 lies on line a0→a1.
    const crossE: i128 = @as(i128, e.x) * d0.y - @as(i128, e.y) * d0.x;
    if (crossE != 0) return .{ .n = 0, .p0 = a0, .p1 = a0 };
    // Collinear: project b0,b1 onto a0→a1, scaled by |d0|². Overlap of the
    // scaled interval [0,L] with [min(pb0,pb1), max(...)].
    const sqrLen0: i128 = @as(i128, d0.x) * d0.x + @as(i128, d0.y) * d0.y;
    if (sqrLen0 == 0) return .{ .n = 0, .p0 = a0, .p1 = a0 }; // degenerate a-segment
    const pb0: i128 = @as(i128, d0.x) * e.x + @as(i128, d0.y) * e.y;
    const e2: Pt = .{ .x = b1.x - a0.x, .y = b1.y - a0.y };
    const pb1: i128 = @as(i128, d0.x) * e2.x + @as(i128, d0.y) * e2.y;
    const lo = @max(@as(i128, 0), @min(pb0, pb1));
    const hi = @min(sqrLen0, @max(pb0, pb1));
    if (lo > hi) return .{ .n = 0, .p0 = a0, .p1 = a0 };
    if (lo == hi) {
        const ip = roundDiv(a0, lo, sqrLen0, d0);
        return .{ .n = 1, .p0 = ip, .p1 = ip };
    }
    const q0 = roundDiv(a0, lo, sqrLen0, d0);
    const q1 = roundDiv(a0, hi, sqrLen0, d0);
    return .{ .n = 2, .p0 = q0, .p1 = q1 };
}

const Segment = struct { a: Pt, b: Pt, clip: bool };

/// The work that one operation may do. The steps are the pairs of edges that it compares,
/// and the memory is the places that it keeps. The most that nine
/// true charts needed was 0.3 percent of the steps and 1.7 percent of the places. A damaged
/// file can need hours and all the memory, and has `error.TooComplex` then. This counts the
/// work and not the time, so a chart has the same result on each computer.
const Work = struct {
    /// 200 MB at most, also for a file of many corners: a phone has no more.
    const KEPT_MOST = 4_000_000;

    steps: usize,
    kept: usize,

    fn of(edges: usize) Work {
        return .{ .steps = 20_000_000 +| 5_000 *| edges, .kept = @min(1_000_000 +| 100 *| edges, KEPT_MOST) };
    }

    fn step(w: *Work, n: usize) error{TooComplex}!void {
        if (w.steps < n) return error.TooComplex;
        w.steps -= n;
    }

    fn keep(w: *Work) error{TooComplex}!void {
        if (w.kept == 0) return error.TooComplex;
        w.kept -= 1;
    }
};

/// `compute`, with a copy of `instead` for an operation that is too complex. Give what
/// shows more: two charts on one ground, and never a hole.
pub fn computeOr(gpa: Allocator, subject: Polygon, clip: Polygon, op: Op, instead: Polygon) ![][]Pt {
    return compute(gpa, subject, clip, op) catch |e| switch (e) {
        error.TooComplex => dupePolygon(gpa, instead),
        else => e,
    };
}

/// `subject op clip` as open rings for the even-odd rule. The caller frees them with
/// `freePolygon`. The rings of one operand may cross each other, and may share edges.
/// `error.TooComplex` is for a file with too many crossings (`Work`).
pub fn compute(gpa: Allocator, subject: Polygon, clip: Polygon, op: Op) ![][]Pt {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    const segments = try edgesOf(a, subject, clip);
    if (segments.len == 0) return gpa.alloc([]Pt, 0);
    var work: Work = .of(segments.len);
    const strips = try Strips.init(a, Segment, segments, false);
    const hot = try hotPixels(a, segments, strips, &work);
    const pieces = try merge(a, try route(a, segments, strips, hot, &work));
    return ringsOf(gpa, a, try border(a, pieces, op, &work));
}

fn edgesOf(a: Allocator, subject: Polygon, clip: Polygon) ![]Segment {
    var count: usize = 0;
    for ([_]Polygon{ subject, clip }) |rings| for (rings) |ring| {
        count += ring.len;
    };
    var out = try std.ArrayList(Segment).initCapacity(a, count);
    for ([_]Polygon{ subject, clip }, 0..) |rings, operand| for (rings) |ring| {
        if (ring.len < 3) continue;
        var last = ring[ring.len - 1];
        for (ring) |p| {
            if (!p.eql(last)) out.appendAssumeCapacity(.{ .a = last, .b = p, .clip = operand == 1 });
            last = p;
        }
    };
    return out.items;
}

/// The pieces with another answer of `op` on their two sides.
fn border(a: Allocator, pieces: []const Piece, op: Op, work: *Work) ![]Piece {
    if (pieces.len == 0) return &.{};
    var out = std.ArrayList(Piece).empty;
    const rows = try Strips.init(a, Piece, pieces, false);
    // A flat piece has its two sides above and below it, so it looks along the other axis.
    const any_flat = for (pieces) |p| {
        if (p.a.y == p.b.y) break true;
    } else false;
    const columns = if (any_flat) try Strips.init(a, Piece, pieces, true) else rows;
    for (pieces, 0..) |p, i| {
        const flat = p.a.y == p.b.y;
        const one = try beside(pieces, i, if (flat) columns else rows, flat, work);
        const two: Sides = .{ .subject = one.subject != p.in.subject, .clip = one.clip != p.in.clip };
        if (one.has(op) != two.has(op)) try out.append(a, p);
    }
    return out.items;
}

/// The border as rings. Each corner has an even number of pieces, so a walk that starts at a
/// corner ends there. `error.OpenRing` would be a fault of this file.
fn ringsOf(gpa: Allocator, a: Allocator, pieces: []const Piece) ![][]Pt {
    const End = struct { p: Pt, piece: u32 };
    const ends = try a.alloc(End, 2 * pieces.len);
    for (pieces, 0..) |p, i| {
        ends[2 * i] = .{ .p = p.a, .piece = @intCast(i) };
        ends[2 * i + 1] = .{ .p = p.b, .piece = @intCast(i) };
    }
    std.mem.sort(End, ends, {}, struct {
        fn lt(_: void, u: End, v: End) bool {
            return if (u.p.eql(v.p)) u.piece < v.piece else before({}, u.p, v.p);
        }
    }.lt);
    // For each piece, the first end at each of its two corners. next[] is the first end at a
    // corner that the walk has not looked at.
    const at = try a.alloc([2]u32, pieces.len);
    var first: u32 = 0;
    for (ends, 0..) |e, i| {
        if (!e.p.eql(ends[first].p)) first = @intCast(i);
        at[e.piece][@intFromBool(e.p.eql(pieces[e.piece].b))] = first;
    }
    const next = try a.alloc(u32, ends.len);
    for (next, 0..) |*x, i| x.* = @intCast(i);
    const used = try a.alloc(bool, pieces.len);
    @memset(used, false);

    var out = std.ArrayList([]Pt).empty;
    errdefer {
        for (out.items) |ring| gpa.free(ring);
        out.deinit(gpa);
    }
    var ring = std.ArrayList(Pt).empty;
    for (pieces, 0..) |start, s| {
        if (used[s]) continue;
        used[s] = true;
        ring.clearRetainingCapacity();
        try ring.append(a, start.a);
        var corner = start.b;
        var group = at[s][1];
        while (!corner.eql(start.a)) {
            try ring.append(a, corner);
            while (next[group] < ends.len and ends[next[group]].p.eql(corner) and used[ends[next[group]].piece]) next[group] += 1;
            if (next[group] == ends.len or !ends[next[group]].p.eql(corner)) return error.OpenRing;
            const i = ends[next[group]].piece;
            used[i] = true;
            const side: usize = @intFromBool(pieces[i].a.eql(corner));
            corner = if (side == 1) pieces[i].b else pieces[i].a;
            group = at[i][side];
        }
        const copy = try gpa.dupe(Pt, ring.items);
        out.append(gpa, copy) catch |e| {
            gpa.free(copy);
            return e;
        };
    }
    return out.toOwnedSlice(gpa);
}

// ---- the strips -----------------------------------------------------------------

/// The edges by strips of y, or of x when `turned`: a question for one y reads one strip.
/// The count of the strips keeps the sum of the entries under 6 for an edge.
const Strips = struct {
    low: i64,
    size: i64,
    /// The entries of strip k are items[start[k]..start[k + 1]].
    start: []const usize,
    items: []const u32,

    fn init(a: Allocator, comptime T: type, edges: []const T, turned: bool) !Strips {
        var low: i64 = std.math.maxInt(i64);
        var high: i64 = std.math.minInt(i64);
        var sum: i128 = 0;
        for (edges) |e| {
            const lo, const hi = extent(e, turned);
            low = @min(low, lo);
            high = @max(high, hi);
            sum += hi - lo;
        }
        const range: i128 = @as(i128, high) - low + 1;
        const n: i128 = @intCast(edges.len);
        const count = @max(1, @min(range, n, @divTrunc(4 * n * range, sum + 1)));
        var s: Strips = .{ .low = low, .size = @intCast(@divTrunc(range + count - 1, count)), .start = &.{}, .items = &.{} };
        const start = try a.alloc(usize, s.of(high) + 2);
        @memset(start, 0);
        for (edges) |e| {
            const lo, const hi = extent(e, turned);
            for (s.of(lo)..s.of(hi) + 1) |k| start[k + 1] += 1;
        }
        for (1..start.len) |k| start[k] += start[k - 1];
        const items = try a.alloc(u32, start[start.len - 1]);
        const next = try a.dupe(usize, start);
        for (edges, 0..) |e, i| {
            const lo, const hi = extent(e, turned);
            for (s.of(lo)..s.of(hi) + 1) |k| {
                items[next[k]] = @intCast(i);
                next[k] += 1;
            }
        }
        s.start = start;
        s.items = items;
        return s;
    }

    fn extent(e: anytype, turned: bool) struct { i64, i64 } {
        const u, const v = if (turned) .{ e.a.x, e.b.x } else .{ e.a.y, e.b.y };
        return .{ @min(u, v), @max(u, v) };
    }

    fn of(s: Strips, v: i64) usize {
        return @intCast(@divFloor(v - s.low, s.size));
    }

    fn strip(s: Strips, k: usize) []const u32 {
        return s.items[s.start[k]..s.start[k + 1]];
    }
};

// ---- the hot pixels -------------------------------------------------------------

fn before(_: void, p: Pt, q: Pt) bool {
    return if (p.x != q.x) p.x < q.x else p.y < q.y;
}

/// The hot pixels of each strip, in the order of x.
fn hotPixels(a: Allocator, segments: []const Segment, strips: Strips, work: *Work) ![]const []const Pt {
    const hot = try a.alloc(std.ArrayList(Pt), strips.start.len - 1);
    @memset(hot, .empty);
    for (segments) |s| for ([_]Pt{ s.a, s.b }) |p| try hot[strips.of(p.y)].append(a, p);

    var order = std.ArrayList(u32).empty;
    for (0..hot.len) |k| {
        order.clearRetainingCapacity();
        try order.appendSlice(a, strips.strip(k));
        std.mem.sort(u32, order.items, segments, struct {
            fn lt(all: []const Segment, i: u32, j: u32) bool {
                const u = @min(all[i].a.x, all[i].b.x);
                const v = @min(all[j].a.x, all[j].b.x);
                return if (u != v) u < v else i < j;
            }
        }.lt);
        for (order.items, 0..) |i, at| {
            const s = segments[i];
            const right = @max(s.a.x, s.b.x);
            for (order.items[at + 1 ..]) |j| {
                const t = segments[j];
                if (@min(t.a.x, t.b.x) > right) break;
                try work.step(1);
                const low = @max(@min(s.a.y, s.b.y), @min(t.a.y, t.b.y));
                // Two edges can be in many strips together: the first one has the pair.
                if (low > @min(@max(s.a.y, s.b.y), @max(t.a.y, t.b.y)) or strips.of(low) != k) continue;
                if (crossing(s, t)) |p| {
                    try work.keep();
                    try hot[strips.of(p.y)].append(a, p);
                }
            }
        }
    }
    const out = try a.alloc([]const Pt, hot.len);
    for (hot, out) |*h, *o| {
        std.mem.sort(Pt, h.items, {}, before);
        var n: usize = 0;
        for (h.items) |p| {
            if (n > 0 and h.items[n - 1].eql(p)) continue;
            h.items[n] = p;
            n += 1;
        }
        o.* = h.items[0..n];
    }
    return out;
}

/// The pixel with the crossing of two edges that are not parallel. The ends of two edges on
/// one line are hot already.
fn crossing(s: Segment, t: Segment) ?Pt {
    const dx: i128 = s.b.x - s.a.x;
    const dy: i128 = s.b.y - s.a.y;
    const ex: i128 = t.b.x - t.a.x;
    const ey: i128 = t.b.y - t.a.y;
    const fx: i128 = t.a.x - s.a.x;
    const fy: i128 = t.a.y - s.a.y;
    var den = dx * ey - dy * ex;
    if (den == 0) return null;
    var u = fx * ey - fy * ex;
    var v = fx * dy - fy * dx;
    if (den < 0) {
        den = -den;
        u = -u;
        v = -v;
    }
    if (u < 0 or u > den or v < 0 or v > den) return null;
    return .{
        .x = s.a.x + @as(i64, @intCast(@divFloor(2 * u * dx + den, 2 * den))),
        .y = s.a.y + @as(i64, @intCast(@divFloor(2 * u * dy + den, 2 * den))),
    };
}

// ---- the way of an edge through the hot pixels ----------------------------------

/// The place on an edge where it comes into a pixel, as a fraction of its length. `open`
/// when that place is not in the pixel.
const Place = struct {
    num: i128,
    den: i128,
    open: bool = false,

    fn order(p: Place, q: Place) std.math.Order {
        return std.math.order(p.num * q.den, q.num * p.den);
    }
};

/// Where the edge comes into the pixel of `p`, or null when it does not touch it. The pixel
/// has its left and its lower side, and not the two others.
fn enters(s: Segment, p: Pt) ?Place {
    var from: Place = .{ .num = 0, .den = 1 };
    var to: Place = .{ .num = 1, .den = 1 };
    for ([_][3]i64{ .{ s.a.x, s.b.x, p.x }, .{ s.a.y, s.b.y, p.y } }) |axis| {
        const d: i128 = 2 * (@as(i128, axis[1]) - axis[0]);
        const c: i128 = 2 * (@as(i128, axis[2]) - axis[0]);
        // The numbers of this axis in the pixel are c - 1 <= d * t < c + 1.
        if (d == 0) {
            if (c - 1 > 0 or c + 1 <= 0) return null;
            continue;
        }
        const in: Place = if (d > 0) .{ .num = c - 1, .den = d } else .{ .num = -(c + 1), .den = -d, .open = true };
        const out: Place = if (d > 0) .{ .num = c + 1, .den = d, .open = true } else .{ .num = -(c - 1), .den = -d };
        switch (in.order(from)) {
            .gt => from = in,
            .eq => from.open = from.open or in.open,
            .lt => {},
        }
        switch (out.order(to)) {
            .lt => to = out,
            .eq => to.open = to.open or out.open,
            .gt => {},
        }
    }
    return switch (from.order(to)) {
        .lt => from,
        .eq => if (from.open or to.open) null else from,
        .gt => null,
    };
}

/// Each edge as its pieces from one hot pixel to the next.
fn route(a: Allocator, segments: []const Segment, strips: Strips, hot: []const []const Pt, work: *Work) ![]Segment {
    const Stop = struct { p: Pt, at: Place };
    var out = std.ArrayList(Segment).empty;
    var stops = std.ArrayList(Stop).empty;
    for (segments) |s| {
        stops.clearRetainingCapacity();
        const low = @min(s.a.y, s.b.y);
        const high = @max(s.a.y, s.b.y);
        for (strips.of(@max(low - 1, strips.low))..@min(strips.of(high + 1), hot.len - 1) + 1) |k| {
            const left, const right = reach(s, strips, k);
            const first = std.sort.partitionPoint(Pt, hot[k], left, struct {
                fn less(x: i64, p: Pt) bool {
                    return p.x < x;
                }
            }.less);
            for (hot[k][first..]) |p| {
                if (p.x > right) break;
                try work.step(1);
                if (p.y < low - 1 or p.y > high + 1) continue;
                if (enters(s, p)) |at| {
                    try work.keep();
                    try stops.append(a, .{ .p = p, .at = at });
                }
            }
        }
        std.mem.sort(Stop, stops.items, {}, struct {
            fn lt(_: void, u: Stop, v: Stop) bool {
                return switch (u.at.order(v.at)) {
                    .lt => true,
                    .gt => false,
                    .eq => !u.at.open and v.at.open,
                };
            }
        }.lt);
        for (stops.items[0 .. stops.items.len - 1], stops.items[1..]) |u, v| try out.append(a, .{ .a = u.p, .b = v.p, .clip = s.clip });
    }
    return out.items;
}

/// The numbers of x that the edge has in strip `k`, with some room for the rounding.
fn reach(s: Segment, strips: Strips, k: usize) struct { i64, i64 } {
    const lo = @min(s.a.x, s.b.x) - 1;
    const hi = @max(s.a.x, s.b.x) + 1;
    if (s.a.y == s.b.y) return .{ lo, hi };
    const slope = @as(f64, @floatFromInt(s.b.x - s.a.x)) / @as(f64, @floatFromInt(s.b.y - s.a.y));
    var ends: [2]i64 = undefined;
    const bottom = strips.low + @as(i64, @intCast(k)) * strips.size;
    for ([_]i64{ bottom - 1, bottom + strips.size + 1 }, &ends) |y, *x| {
        const clamped = std.math.clamp(y, @min(s.a.y, s.b.y), @max(s.a.y, s.b.y));
        x.* = s.a.x + @as(i64, @intFromFloat(@round(slope * @as(f64, @floatFromInt(clamped - s.a.y)))));
    }
    return .{ @max(lo, @min(ends[0], ends[1]) - 3), @min(hi, @max(ends[0], ends[1]) + 3) };
}

// ---- the two sides of an edge ---------------------------------------------------

/// For the two operands: whether an edge is a border of it, or whether a place is in it.
const Sides = struct {
    subject: bool = false,
    clip: bool = false,

    fn has(s: Sides, op: Op) bool {
        return switch (op) {
            .intersect => s.subject and s.clip,
            .unite => s.subject or s.clip,
            .diff => s.subject and !s.clip,
            .sym_diff => s.subject != s.clip,
        };
    }
};

const Piece = struct { a: Pt, b: Pt, in: Sides };

/// Equal pieces as one. A piece that an operand has twice is no border of it.
fn merge(a: Allocator, segments: []Segment) ![]Piece {
    for (segments) |*s| if (before({}, s.b, s.a)) std.mem.swap(Pt, &s.a, &s.b);
    std.mem.sort(Segment, segments, {}, struct {
        fn lt(_: void, u: Segment, v: Segment) bool {
            return if (u.a.eql(v.a)) before({}, u.b, v.b) else before({}, u.a, v.a);
        }
    }.lt);
    var out = std.ArrayList(Piece).empty;
    var i: usize = 0;
    while (i < segments.len) {
        var p: Piece = .{ .a = segments[i].a, .b = segments[i].b, .in = .{} };
        while (i < segments.len and segments[i].a.eql(p.a) and segments[i].b.eql(p.b)) : (i += 1) {
            if (segments[i].clip) p.in.clip = !p.in.clip else p.in.subject = !p.in.subject;
        }
        if (p.in.subject or p.in.clip) try out.append(a, p);
    }
    return out.items;
}

/// The operands that have the ground directly beside the middle of a piece, on its side of
/// the larger x, or of the larger y when `turned`: the count of the borders from there on.
fn beside(pieces: []const Piece, i: usize, strips: Strips, turned: bool, work: *Work) !Sides {
    const V = struct {
        fn of(p: Pt, t: bool) Pt {
            return if (t) .{ .x = p.y, .y = p.x } else p;
        }
    };
    const ea = V.of(pieces[i].a, turned);
    const eb = V.of(pieces[i].b, turned);
    // Twice the middle, so it is a whole number.
    const mx: i128 = ea.x + eb.x;
    const my: i128 = ea.y + eb.y;
    var out: Sides = .{};
    const near = strips.strip(strips.of(@intCast(@divFloor(my, 2))));
    try work.step(near.len);
    for (near) |k| {
        if (k == i) continue;
        var p = V.of(pieces[k].a, turned);
        var q = V.of(pieces[k].b, turned);
        if ((2 * @as(i128, p.y) > my) == (2 * @as(i128, q.y) > my)) continue;
        if (p.y > q.y) std.mem.swap(Pt, &p, &q);
        const dx: i128 = q.x - p.x;
        const dy: i128 = q.y - p.y;
        const at = (my - 2 * @as(i128, p.y)) * dx - (mx - 2 * @as(i128, p.x)) * dy;
        // A piece through the middle itself lies on the side to which it goes from there.
        const up: i128 = if (eb.y > ea.y) 1 else -1;
        const beyond = if (at != 0) at > 0 else dx * (eb.y - ea.y) * up > (eb.x - ea.x) * up * dy;
        if (!beyond) continue;
        if (pieces[k].in.subject) out.subject = !out.subject;
        if (pieces[k].in.clip) out.clip = !out.clip;
    }
    return out;
}

pub fn freePolygon(gpa: Allocator, poly: [][]Pt) void {
    for (poly) |ring| gpa.free(ring);
    gpa.free(poly);
}

fn dupePolygon(gpa: Allocator, poly: Polygon) ![][]Pt {
    const out = try gpa.alloc([]Pt, poly.len);
    errdefer gpa.free(out);
    var n: usize = 0;
    errdefer for (out[0..n]) |r| gpa.free(r);
    while (n < poly.len) : (n += 1) out[n] = try gpa.dupe(Pt, poly[n]);
    return out;
}

/// The union of many polygons, also when they lie on each other. It joins them in pairs, and
/// then the results in pairs, so many small ones do not go again and again through one that
/// grows.
pub fn unionAll(gpa: Allocator, polys: []const Polygon) ![][]Pt {
    if (polys.len == 0) return gpa.alloc([]Pt, 0);
    var arenas: [2]std.heap.ArenaAllocator = .{ .init(gpa), .init(gpa) };
    defer for (&arenas) |*a| a.deinit();
    var now = try arenas[0].allocator().dupe(Polygon, polys);
    var side: usize = 0;
    while (now.len > 1) {
        side = 1 - side;
        const a = arenas[side].allocator();
        const next = try a.alloc(Polygon, (now.len + 1) / 2);
        for (next, 0..) |*n, i| {
            const alone = 2 * i + 1 == now.len;
            n.* = if (alone) @ptrCast(try dupePolygon(a, now[2 * i])) else @ptrCast(try compute(a, now[2 * i], now[2 * i + 1], .unite));
        }
        now = next;
        _ = arenas[1 - side].reset(.retain_capacity);
    }
    return dupePolygon(gpa, now[0]);
}

// ---------------------------------------------------------------------------
// Even-odd point-in-polygon (exact) — the result oracle and a public helper.
// ---------------------------------------------------------------------------

/// Even-odd containment of (x,y) in a ring-set. On-boundary results are
/// edge-dependent (as with every even-odd test); callers that care sample off
/// the edges. Exact integer arithmetic (no float).
pub fn pointInEvenOdd(rings: []const []const Pt, x: i64, y: i64) bool {
    var inside = false;
    for (rings) |ring| {
        if (ring.len < 3) continue;
        var j = ring.len - 1;
        for (ring, 0..) |pi, i| {
            const pj = ring[j];
            j = i;
            if ((pi.y > y) != (pj.y > y)) {
                const dy: i128 = @as(i128, pj.y) - pi.y; // != 0 here
                const lhs: i128 = (@as(i128, x) - pi.x) * dy;
                const rhs: i128 = (@as(i128, y) - pi.y) * (@as(i128, pj.x) - pi.x);
                if (dy > 0) {
                    if (lhs < rhs) inside = !inside;
                } else {
                    if (lhs > rhs) inside = !inside;
                }
            }
        }
    }
    return inside;
}

/// True if (x,y) lies exactly on any edge of the ring-set. Used by tests to
/// skip ambiguous on-boundary samples.
pub fn pointOnEdge(rings: []const []const Pt, x: i64, y: i64) bool {
    const q: Pt = .{ .x = x, .y = y };
    for (rings) |ring| {
        if (ring.len < 2) continue;
        var j = ring.len - 1;
        for (ring, 0..) |pi, i| {
            const pj = ring[j];
            j = i;
            if (signedArea(pj, pi, q) != 0) continue; // not collinear with edge
            if (q.x < @min(pi.x, pj.x) or q.x > @max(pi.x, pj.x)) continue;
            if (q.y < @min(pi.y, pj.y) or q.y > @max(pi.y, pj.y)) continue;
            return true;
        }
    }
    return false;
}

// ===========================================================================
// Tests
// ===========================================================================

const testing = std.testing;

fn box(a: Allocator, x0: i64, y0: i64, x1: i64, y1: i64) ![]const []const Pt {
    const ring = try a.alloc(Pt, 4);
    ring[0] = .{ .x = x0, .y = y0 };
    ring[1] = .{ .x = x1, .y = y0 };
    ring[2] = .{ .x = x1, .y = y1 };
    ring[3] = .{ .x = x0, .y = y1 };
    const rings = try a.alloc([]const Pt, 1);
    rings[0] = ring;
    return rings;
}

// Free a ring-set: inner rings first, then the outer array (the ring slices
// live *inside* the outer buffer, so the order matters).
fn freeRings(a: Allocator, rings: []const []const Pt) void {
    for (rings) |ring| a.free(ring);
    a.free(rings);
}

fn combine(op: Op, in_a: bool, in_b: bool) bool {
    return switch (op) {
        .intersect => in_a and in_b,
        .unite => in_a or in_b,
        .diff => in_a and !in_b,
        .sym_diff => in_a != in_b,
    };
}

test "signedArea sign and exactness at E7 scale" {
    const a: Pt = .{ .x = -1_800_000_000, .y = -900_000_000 };
    const b: Pt = .{ .x = 1_800_000_000, .y = -900_000_000 };
    const c: Pt = .{ .x = 0, .y = 900_000_000 };
    try testing.expect(signedArea(a, b, c) > 0); // c left of a→b (CCW)
    try testing.expect(signedArea(a, c, b) < 0);
    try testing.expectEqual(@as(i128, 0), signedArea(a, b, b));
}

test "findIntersection: proper crossing, snapped" {
    const it = findIntersection(.{ .x = 0, .y = 0 }, .{ .x = 100, .y = 100 }, .{ .x = 0, .y = 100 }, .{ .x = 100, .y = 0 });
    try testing.expectEqual(@as(u2, 1), it.n);
    try testing.expectEqual(@as(i64, 50), it.p0.x);
    try testing.expectEqual(@as(i64, 50), it.p0.y);
}

test "findIntersection: collinear overlap returns the shared interval" {
    const it = findIntersection(.{ .x = 0, .y = 0 }, .{ .x = 100, .y = 0 }, .{ .x = 40, .y = 0 }, .{ .x = 160, .y = 0 });
    try testing.expectEqual(@as(u2, 2), it.n);
    try testing.expectEqual(@as(i64, 40), it.p0.x);
    try testing.expectEqual(@as(i64, 100), it.p1.x);
}

test "findIntersection: parallel non-collinear is disjoint" {
    const it = findIntersection(.{ .x = 0, .y = 0 }, .{ .x = 100, .y = 0 }, .{ .x = 0, .y = 10 }, .{ .x = 100, .y = 10 });
    try testing.expectEqual(@as(u2, 0), it.n);
}

test "union of two disjoint boxes keeps both areas" {
    const a = testing.allocator;
    const s = try box(a, 0, 0, 100, 100);
    defer freeRings(a, s);
    const c = try box(a, 200, 200, 300, 300);
    defer freeRings(a, c);
    const r = try compute(a, s, c, .unite);
    defer freePolygon(a, r);
    try testing.expect(pointInEvenOdd(r, 50, 50));
    try testing.expect(pointInEvenOdd(r, 250, 250));
    try testing.expect(!pointInEvenOdd(r, 150, 150));
}

test "difference punches the overlap" {
    const a = testing.allocator;
    const s = try box(a, 0, 0, 100, 100);
    defer freeRings(a, s);
    const c = try box(a, 50, 50, 150, 150);
    defer freeRings(a, c);
    const r = try compute(a, s, c, .diff);
    defer freePolygon(a, r);
    try testing.expect(pointInEvenOdd(r, 25, 25)); // subject-only corner kept
    try testing.expect(!pointInEvenOdd(r, 75, 75)); // overlap removed
    try testing.expect(!pointInEvenOdd(r, 125, 125)); // clip-only not added
}

test "intersection keeps only the overlap" {
    const a = testing.allocator;
    const s = try box(a, 0, 0, 100, 100);
    defer freeRings(a, s);
    const c = try box(a, 50, 50, 150, 150);
    defer freeRings(a, c);
    const r = try compute(a, s, c, .intersect);
    defer freePolygon(a, r);
    try testing.expect(pointInEvenOdd(r, 75, 75));
    try testing.expect(!pointInEvenOdd(r, 25, 25));
    try testing.expect(!pointInEvenOdd(r, 125, 125));
}

test "shared-edge seam: abutting boxes union to one rectangle, no slit" {
    const a = testing.allocator;
    const s = try box(a, 0, 0, 100, 100);
    defer freeRings(a, s);
    const c = try box(a, 100, 0, 200, 100); // shares the x=100 edge exactly
    defer freeRings(a, c);
    const r = try compute(a, s, c, .unite);
    defer freePolygon(a, r);
    // Points either side of the shared seam and on it are all inside.
    try testing.expect(pointInEvenOdd(r, 50, 50));
    try testing.expect(pointInEvenOdd(r, 150, 50));
    try testing.expect(pointInEvenOdd(r, 99, 50));
    try testing.expect(pointInEvenOdd(r, 101, 50));
    try testing.expect(!pointInEvenOdd(r, 250, 50));
}

test "difference against identical polygon is empty" {
    const a = testing.allocator;
    const s = try box(a, 0, 0, 100, 100);
    defer freeRings(a, s);
    const c = try box(a, 0, 0, 100, 100);
    defer freeRings(a, c);
    const r = try compute(a, s, c, .diff);
    defer freePolygon(a, r);
    try testing.expectEqual(@as(usize, 0), r.len);
}

test "difference of a hole-creating clip yields a ring with a hole (even-odd)" {
    const a = testing.allocator;
    const s = try box(a, 0, 0, 100, 100);
    defer freeRings(a, s);
    const c = try box(a, 25, 25, 75, 75); // fully interior
    defer freeRings(a, c);
    const r = try compute(a, s, c, .diff);
    defer freePolygon(a, r);
    try testing.expect(pointInEvenOdd(r, 10, 10)); // ring body
    try testing.expect(!pointInEvenOdd(r, 50, 50)); // hole
}

// A random bag of axis-aligned boxes on a coarse grid (so the ≤0.5-unit
// intersection snap can never move a query point across an edge). The boxes may
// overlap each other — a simple operand is obtained by `unionAll`-ing them.
const BoxBag = struct {
    boxes: [3][4]Pt,
    n: usize,
    fn contains(self: *const BoxBag, x: i64, y: i64) bool {
        for (self.boxes[0..self.n]) |bxr| {
            if (x >= bxr[0].x and x <= bxr[1].x and y >= bxr[0].y and y <= bxr[2].y) return true;
        }
        return false;
    }
    // Present each box as a single-ring Polygon. `backing` supplies storage for
    // the length-1 ring slices and must outlive the returned polygons.
    fn polys(self: *const BoxBag, backing: *[3][1][]const Pt) [3]Polygon {
        var out: [3]Polygon = undefined;
        for (0..self.n) |i| {
            backing[i][0] = self.boxes[i][0..];
            out[i] = backing[i][0..];
        }
        return out;
    }
};

fn randBoxBag(rnd: std.Random, grid: i64) BoxBag {
    const n = rnd.intRangeAtMost(usize, 1, 3);
    var bag: BoxBag = .{ .boxes = undefined, .n = n };
    for (0..n) |i| {
        const x0 = rnd.intRangeAtMost(i64, -8, 6) * grid;
        const y0 = rnd.intRangeAtMost(i64, -8, 6) * grid;
        const w = rnd.intRangeAtMost(i64, 1, 6) * grid;
        const h = rnd.intRangeAtMost(i64, 1, 6) * grid;
        bag.boxes[i] = .{
            .{ .x = x0, .y = y0 },
            .{ .x = x0 + w, .y = y0 },
            .{ .x = x0 + w, .y = y0 + h },
            .{ .x = x0, .y = y0 + h },
        };
    }
    return bag;
}

test "fuzz: unionAll of overlapping boxes == 'in any box'" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    var prng = std.Random.DefaultPrng.init(0x5EED1);
    const rnd = prng.random();
    const grid: i64 = 64;

    var trial: usize = 0;
    while (trial < 1500) : (trial += 1) {
        const bag = randBoxBag(rnd, grid);
        var backing: [3][1][]const Pt = undefined;
        const ps = bag.polys(&backing);
        const u = try unionAll(a, ps[0..bag.n]);
        var qy: i64 = -9 * grid;
        while (qy <= 12 * grid) : (qy += 17) {
            var qx: i64 = -9 * grid;
            while (qx <= 12 * grid) : (qx += 17) {
                if (pointOnEdge(u, qx, qy)) continue;
                const want = bag.contains(qx, qy);
                const got = pointInEvenOdd(u, qx, qy);
                if (want != got) {
                    std.debug.print("unionAll MISMATCH trial={} at ({},{}): want={} got={}\n", .{ trial, qx, qy, want, got });
                    std.debug.print("  bag n={} boxes={any}\n  U={any}\n", .{ bag.n, bag.boxes[0..bag.n], u });
                    return error.UnionAllMismatch;
                }
            }
        }
        _ = arena_state.reset(.retain_capacity);
    }
}

test "fuzz: even-odd(result) == even-odd(A) op even-odd(B), A/B cleaned via unionAll" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    var prng = std.Random.DefaultPrng.init(0xC0FFEEBABE);
    const rnd = prng.random();
    const grid: i64 = 64;
    const ops = [_]Op{ .unite, .intersect, .diff, .sym_diff };

    var trial: usize = 0;
    while (trial < 1500) : (trial += 1) {
        const bagA = randBoxBag(rnd, grid);
        const bagB = randBoxBag(rnd, grid);
        var backA: [3][1][]const Pt = undefined;
        var backB: [3][1][]const Pt = undefined;
        const psA = bagA.polys(&backA);
        const psB = bagB.polys(&backB);
        const A = try unionAll(a, psA[0..bagA.n]); // simple operand
        const B = try unionAll(a, psB[0..bagB.n]);
        for (ops) |op| {
            const r = try compute(a, A, B, op);
            var qy: i64 = -9 * grid;
            while (qy <= 12 * grid) : (qy += 17) {
                var qx: i64 = -9 * grid;
                while (qx <= 12 * grid) : (qx += 17) {
                    if (pointOnEdge(A, qx, qy) or pointOnEdge(B, qx, qy) or pointOnEdge(r, qx, qy)) continue;
                    const want = combine(op, pointInEvenOdd(A, qx, qy), pointInEvenOdd(B, qx, qy));
                    const got = pointInEvenOdd(r, qx, qy);
                    if (want != got) {
                        std.debug.print("MISMATCH trial={} op={} at ({},{}): want={} got={}\n", .{ trial, op, qx, qy, want, got });
                        std.debug.print("  A={any}\n  B={any}\n  R={any}\n", .{ A, B, r });
                        return error.BooleanMismatch;
                    }
                }
            }
        }
        _ = arena_state.reset(.retain_capacity);
    }
}

test "fuzz: raw even-odd operands — self-overlapping rings within one operand" {
    // Operands are the boxes THEMSELVES (no unionAll cleaning): rings of one
    // operand may overlap in area, cross, and share collinear runs — the shape a
    // baked MVT polygon presents when several of its rings run along one tile
    // clip edge. Even-odd oracle: a point is inside an operand iff it is in an
    // odd number of that operand's boxes.
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    var prng = std.Random.DefaultPrng.init(0xDEADFA11);
    const rnd = prng.random();
    const grid: i64 = 64;
    const ops = [_]Op{ .unite, .intersect, .diff, .sym_diff };

    var trial: usize = 0;
    while (trial < 1500) : (trial += 1) {
        const bagA = randBoxBag(rnd, grid);
        const bagB = randBoxBag(rnd, grid);
        var backA: [3][1][]const Pt = undefined;
        var backB: [3][1][]const Pt = undefined;
        const psA = bagA.polys(&backA);
        const psB = bagB.polys(&backB);
        // Flatten each bag's rings into ONE even-odd operand, uncleaned.
        var ringsA = std.ArrayList([]const Pt).empty;
        for (psA[0..bagA.n]) |p| try ringsA.appendSlice(a, p);
        var ringsB = std.ArrayList([]const Pt).empty;
        for (psB[0..bagB.n]) |p| try ringsB.appendSlice(a, p);
        for (ops) |op| {
            const r = try compute(a, ringsA.items, ringsB.items, op);
            var qy: i64 = -9 * grid;
            while (qy <= 12 * grid) : (qy += 17) {
                var qx: i64 = -9 * grid;
                while (qx <= 12 * grid) : (qx += 17) {
                    if (pointOnEdge(ringsA.items, qx, qy) or pointOnEdge(ringsB.items, qx, qy) or pointOnEdge(r, qx, qy)) continue;
                    const want = combine(op, pointInEvenOdd(ringsA.items, qx, qy), pointInEvenOdd(ringsB.items, qx, qy));
                    const got = pointInEvenOdd(r, qx, qy);
                    if (want != got) {
                        std.debug.print("RAW MISMATCH trial={} op={} at ({},{}): want={} got={}\n", .{ trial, op, qx, qy, want, got });
                        std.debug.print("  A={any}\n  B={any}\n  R={any}\n", .{ ringsA.items, ringsB.items, r });
                        return error.BooleanMismatch;
                    }
                }
            }
        }
        _ = arena_state.reset(.retain_capacity);
    }
}

test "fuzz: union is commutative and idempotent (region equality)" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    var prng = std.Random.DefaultPrng.init(0x1234ABCD);
    const rnd = prng.random();
    const grid: i64 = 64;

    var trial: usize = 0;
    while (trial < 400) : (trial += 1) {
        const bagA = randBoxBag(rnd, grid);
        const bagB = randBoxBag(rnd, grid);
        var backA: [3][1][]const Pt = undefined;
        var backB: [3][1][]const Pt = undefined;
        const psA = bagA.polys(&backA);
        const psB = bagB.polys(&backB);
        const A = try unionAll(a, psA[0..bagA.n]);
        const B = try unionAll(a, psB[0..bagB.n]);
        const ab = try compute(a, A, B, .unite);
        const ba = try compute(a, B, A, .unite);
        const aa = try compute(a, A, A, .unite);
        var qy: i64 = -9 * grid;
        while (qy <= 12 * grid) : (qy += 23) {
            var qx: i64 = -9 * grid;
            while (qx <= 12 * grid) : (qx += 23) {
                if (pointOnEdge(ab, qx, qy) or pointOnEdge(ba, qx, qy)) continue;
                try testing.expectEqual(pointInEvenOdd(ab, qx, qy), pointInEvenOdd(ba, qx, qy));
                if (!pointOnEdge(A, qx, qy) and !pointOnEdge(aa, qx, qy)) {
                    try testing.expectEqual(pointInEvenOdd(A, qx, qy), pointInEvenOdd(aa, qx, qy));
                }
            }
        }
        _ = arena_state.reset(.retain_capacity);
    }
}

test "determinism: same input yields byte-identical rings" {
    const a = testing.allocator;
    const s = try box(a, 0, 0, 100, 100);
    defer freeRings(a, s);
    const c = try box(a, 50, 25, 150, 75);
    defer freeRings(a, c);
    const r1 = try compute(a, s, c, .unite);
    defer freePolygon(a, r1);
    const r2 = try compute(a, s, c, .unite);
    defer freePolygon(a, r2);
    try testing.expectEqual(r1.len, r2.len);
    for (r1, r2) |ring1, ring2| {
        try testing.expectEqualSlices(Pt, ring1, ring2);
    }
}

/// A point is far enough from each edge that rounding cannot put it on the other side.
fn isFar(rings: Polygon, c: Pt) bool {
    for (rings) |ring| for (ring, 0..) |u, i| {
        const v = ring[(i + 1) % ring.len];
        const dx: f64 = @floatFromInt(v.x - u.x);
        const dy: f64 = @floatFromInt(v.y - u.y);
        const cx: f64 = @floatFromInt(c.x - u.x);
        const cy: f64 = @floatFromInt(c.y - u.y);
        const t = if (dx == 0 and dy == 0) 0 else std.math.clamp((cx * dx + cy * dy) / (dx * dx + dy * dy), 0, 1);
        if (std.math.hypot(cx - t * dx, cy - t * dy) < 3) return false;
    };
    return true;
}

/// Each corner of the result has an even number of edges, and no edge is there twice.
fn expectClosed(a: Allocator, rings: Polygon) !void {
    var seen = std.AutoHashMap([2]Pt, void).init(a);
    for (rings) |ring| for (ring, 0..) |u, i| {
        const v = ring[(i + 1) % ring.len];
        const got = try seen.getOrPut(if (before({}, u, v)) .{ u, v } else .{ v, u });
        try testing.expect(!got.found_existing and !u.eql(v));
    };
}

test "borders that are almost one border" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var prng = std.Random.DefaultPrng.init(157);
    const r = prng.random();
    for (0..6000) |k| {
        _ = arena.reset(.retain_capacity);
        const span: i64 = ([_]i64{ 40, 4096, 40_000_000 })[k % 3];
        // Stars around one middle: a corner of the second one is often beside one of the
        // first, on it, or on one of its edges.
        var stars: [2][]Pt = undefined;
        for (&stars, 0..) |*star, which| {
            star.* = try a.alloc(Pt, r.intRangeAtMost(usize, 3, 9));
            for (star.*, 0..) |*p, i| {
                const turn = std.math.tau * (@as(f64, @floatFromInt(i)) + r.float(f64) * 0.8) / @as(f64, @floatFromInt(star.len));
                const far = (0.1 + 0.4 * r.float(f64)) * @as(f64, @floatFromInt(span));
                p.* = .{ .x = @divTrunc(span, 2) + @as(i64, @intFromFloat(far * @cos(turn))), .y = @divTrunc(span, 2) + @as(i64, @intFromFloat(far * @sin(turn))) };
                if (which == 0 or r.boolean()) continue;
                const o = stars[0];
                const j = r.uintLessThan(usize, o.len);
                p.* = o[j];
                if (r.boolean()) {
                    const q = o[(j + 1) % o.len];
                    p.* = .{ .x = @divTrunc(p.x + q.x, 2), .y = @divTrunc(p.y + q.y, 2) };
                }
                p.x += r.intRangeAtMost(i64, -1, 1);
                p.y += r.intRangeAtMost(i64, -1, 1);
            }
        }
        const p: Polygon = &.{stars[0]};
        const q: Polygon = &.{stars[1]};
        for ([_]Op{ .unite, .intersect, .diff, .sym_diff }) |op| {
            const res = try compute(a, p, q, op);
            try expectClosed(a, res);
            for (0..40) |_| {
                const c: Pt = .{ .x = r.intRangeAtMost(i64, 0, span), .y = r.intRangeAtMost(i64, 0, span) };
                if (!isFar(p, c) or !isFar(q, c)) continue;
                try testing.expectEqual(combine(op, pointInEvenOdd(p, c.x, c.y), pointInEvenOdd(q, c.x, c.y)), pointInEvenOdd(res, c.x, c.y));
            }
        }
    }
}

test "a union of many bands holds each of them" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var prng = std.Random.DefaultPrng.init(400);
    const r = prng.random();
    const bands = try a.alloc(Polygon, 400);
    for (bands) |*b| {
        const x = r.intRangeAtMost(i64, 0, 4000);
        const y = r.intRangeAtMost(i64, 0, 4000);
        const w = r.intRangeAtMost(i64, 10, 900);
        const h = r.intRangeAtMost(i64, -300, 300);
        b.* = try a.dupe([]const Pt, &.{try a.dupe(Pt, &.{ .{ .x = x, .y = y }, .{ .x = x + w, .y = y + h }, .{ .x = x + w, .y = y + h + 16 }, .{ .x = x, .y = y + 16 } })});
    }
    const all = try unionAll(testing.allocator, bands);
    defer freePolygon(testing.allocator, all);
    try expectClosed(a, all);
    for (0..4000) |_| {
        const c: Pt = .{ .x = r.intRangeAtMost(i64, 0, 5000), .y = r.intRangeAtMost(i64, -400, 4400) };
        var in = false;
        const far = for (bands) |b| {
            if (!isFar(b, c)) break false;
            in = in or pointInEvenOdd(b, c.x, c.y);
        } else true;
        if (far) try testing.expectEqual(in, pointInEvenOdd(all, c.x, c.y));
    }
}

/// A comb with `n` teeth, on its side when `turned`: each tooth of one crosses each of the
/// other.
fn comb(a: Allocator, n: usize, turned: bool) ![]Pt {
    const ring = try a.alloc(Pt, 2 * n + 1);
    for (ring[0 .. 2 * n], 0..) |*p, i| p.* = .{ .x = @intCast(i * 40), .y = if (i % 2 == 0) 0 else @intCast(80 * n) };
    ring[2 * n] = .{ .x = @intCast(80 * n), .y = -40 };
    if (turned) for (ring) |*p| std.mem.swap(i64, &p.x, &p.y);
    return ring;
}

test "a shape with too many crossings is an error, and has an end" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p: Polygon = &.{try comb(a, 3000, false)};
    const q: Polygon = &.{try comb(a, 3000, true)};
    try testing.expectError(error.TooComplex, compute(testing.allocator, p, q, .unite));
    // More corners have more steps, but the memory has a top.
    try testing.expectEqual(Work.KEPT_MOST, Work.of(1 << 40).kept);
    const kept = try computeOr(testing.allocator, p, q, .diff, p);
    defer freePolygon(testing.allocator, kept);
    try testing.expectEqualSlices(Pt, p[0], kept[0]);
    // A small one is no error.
    try expectClosed(a, try compute(a, &.{try comb(a, 40, false)}, &.{try comb(a, 40, true)}, .diff));
}
