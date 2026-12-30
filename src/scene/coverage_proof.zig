//! An exact, sufficient containment test before a polygon difference.
//! Both inputs contain E7 coordinates widened from signed 32-bit points.
const std = @import("std");
const geometry = @import("geometry");
pub const prove = FullyCovered.prove;

// For a simple coverage ring, the exterior is connected to infinity.
// A feature whose every boundary segment lies in or on the coverage
// therefore has no filled part outside it, including multi-part areas.
// Any ambiguity falls back to the existing polygon difference.
const FullyCovered = struct {
    const Pt = geometry.boolean.Pt;
    const turn = geometry.boolean.signedArea;
    const Poly = []const []const Pt;

    const Bounds = struct {
        x0: i64,
        x1: i64,
        y0: i64,
        y1: i64,
        fn of(p: Pt, q: Pt) Bounds {
            return .{ .x0 = @min(p.x, q.x), .x1 = @max(p.x, q.x), .y0 = @min(p.y, q.y), .y1 = @max(p.y, q.y) };
        }
        fn add(self: *Bounds, p: Pt) void {
            self.x0 = @min(self.x0, p.x);
            self.x1 = @max(self.x1, p.x);
            self.y0 = @min(self.y0, p.y);
            self.y1 = @max(self.y1, p.y);
        }
        fn apart(self: Bounds, p: Pt, q: Pt) bool {
            return @max(p.x, q.x) < self.x0 or @min(p.x, q.x) > self.x1 or @max(p.y, q.y) < self.y0 or @min(p.y, q.y) > self.y1;
        }
        fn contains(self: Bounds, p: Pt) bool {
            return p.x >= self.x0 and p.x <= self.x1 and p.y >= self.y0 and p.y <= self.y1;
        }
    };

    fn sameSide(a: i128, b: i128) bool {
        return (a > 0 and b > 0) or (a < 0 and b < 0);
    }

    // Ignore a repeated closing point. Other repeated vertices, reversals
    // or intersections cannot certify a simple ring.
    fn simple(loop: []const Pt) bool {
        for (loop, 0..) |p, i| {
            const q = loop[(i + 1) % loop.len];
            const r = loop[(i + 2) % loop.len];
            if (p.eql(q)) return false;
            if (turn(p, q, r) == 0 and !Bounds.of(p, r).contains(q)) return false;
            const box = Bounds.of(p, q);
            for (loop[0..i], 0..) |a, j| {
                if (j + 1 == i or (j == 0 and i + 1 == loop.len)) continue;
                const b = loop[j + 1];
                if (box.apart(a, b)) continue;
                if (!sameSide(turn(a, b, p), turn(a, b, q)) and !sameSide(turn(p, q, a), turn(p, q, b))) return false;
            }
        }
        return true;
    }

    // The midpoint of a segment with no interior boundary contact. Double
    // E7 coordinates for an exact half-step, using the usual half-open ray.
    fn inside(loop: []const Pt, p: Pt, q: Pt) bool {
        const mid = Pt{ .x = p.x + q.x, .y = p.y + q.y };
        var yes = false;
        var a = loop[loop.len - 1];
        for (loop) |b| {
            defer a = b;
            if ((2 * a.y > mid.y) == (2 * b.y > mid.y)) continue;
            const cross = turn(.{ .x = 2 * a.x, .y = 2 * a.y }, .{ .x = 2 * b.x, .y = 2 * b.y }, mid);
            if ((cross > 0) == (b.y > a.y)) yes = !yes;
        }
        return yes;
    }

    fn edge(loop: []const Pt, p: Pt, q: Pt, budget: u8) bool {
        if (p.eql(q)) return true;
        const box = Bounds.of(p, q);
        var a = loop[loop.len - 1];
        for (loop) |b| {
            defer a = b;
            if (box.apart(a, b)) continue;
            const pa = turn(p, q, a);
            const pb = turn(p, q, b);
            if (sameSide(pa, pb)) continue;
            if (pa == 0 and pb == 0 and Bounds.of(a, b).contains(p) and Bounds.of(a, b).contains(q)) return true;
            if (pb == 0 and box.contains(b) and !p.eql(b) and !q.eql(b)) {
                // Test both sides of an exact touch. Limit recursion on
                // edges that follow a long series of collinear vertices.
                if (budget == 0) return false;
                return edge(loop, p, b, budget - 1) and edge(loop, b, q, budget - 1);
            }
            if (pa == 0 or pb == 0) continue;
            const ap = turn(a, b, p);
            const aq = turn(a, b, q);
            if (ap != 0 and aq != 0 and !sameSide(ap, aq)) return false;
        }
        return inside(loop, p, q);
    }

    fn chain(loop: []const Pt, start: Pt, pts: []const Pt) bool {
        var box = Bounds.of(start, start);
        for (pts) |pt| box.add(pt);
        var a = loop[loop.len - 1];
        for (loop) |b| {
            defer a = b;
            if (!box.apart(a, b)) {
                var p = start;
                for (pts) |q| {
                    if (!edge(loop, p, q, 8)) return false;
                    p = q;
                }
                return true;
            }
        }
        return inside(loop, start, start);
    }

    fn prove(ground: Poly, areas: Poly) bool {
        if (ground.len != 1 or ground[0].len < 3 or ground[0].len > 1024) return false;
        const r = ground[0];
        const loop = if (r[0].eql(r[r.len - 1])) r[0 .. r.len - 1] else r;
        if (loop.len < 3 or !simple(loop)) return false;
        for (areas) |area| {
            if (area.len < 3) return false;
            var last = area[area.len - 1];
            var i: usize = 0;
            while (i < area.len) {
                const j = @min(area.len, i + 32);
                if (!chain(loop, last, area[i..j])) return false;
                last = area[j - 1];
                i = j;
            }
        }
        return true;
    }
};

const P = geometry.boolean.Pt;
fn p2(x: i64, y: i64) P {
    return .{ .x = x, .y = y };
}
test "coverage proof keeps a concave bay, a hole and a crossing out of the shortcut" {
    const e = std.testing.expect;
    const ring = [_]P{ p2(0, 0), p2(10, 0), p2(10, 10), p2(7, 10), p2(7, 3), p2(3, 3), p2(3, 10), p2(0, 10), p2(0, 0) };
    const valid = [_]P{ p2(0, 0), p2(10, 0), p2(10, 3), p2(0, 3) };
    const coast = [_]P{ p2(7, 0), p2(10, 0), p2(10, 10), p2(7, 10) };
    const gap = [_]P{ p2(1, 1), p2(9, 1), p2(9, 8), p2(1, 8) };
    const edge = [_]P{ p2(1, 1), p2(9, 1), p2(9, 3), p2(1, 3) };
    const touch = [_]P{ p2(1, 1), p2(9, 1), p2(7, 3), p2(3, 3) };
    const above = [_]P{ p2(2, 10), p2(8, 10), p2(2, 9) };
    const two = [_]P{ p2(2, 4), p2(8, 2), p2(1, 1) };
    const hole = [_]P{ p2(1, 1), p2(2, 1), p2(2, 2), p2(1, 2) };
    const folded = [_]P{ p2(0, 0), p2(10, 10), p2(10, 0), p2(0, 10) };
    const duplicate = [_]P{ p2(0, 0), p2(8, 0), p2(1, 0), p2(2, 2), p2(0, 10) };
    const ok = FullyCovered.prove;
    try e(ok(&.{&ring}, &.{&valid}));
    try e(ok(&.{&ring}, &.{&ring}));
    try e(ok(&.{&ring}, &.{&coast}));
    try e(ok(&.{&ring}, &.{&edge}));
    try e(ok(&.{&ring}, &.{&touch}));
    try e(ok(&.{&ring}, &.{ &valid, &hole }));
    try e(!ok(&.{&ring}, &.{&gap}));
    try e(!ok(&.{&ring}, &.{&above}));
    try e(!ok(&.{&ring}, &.{&two}));
    try e(!ok(&.{&ring}, &.{ &valid, &gap }));
    try e(!ok(&.{&folded}, &.{&valid}));
    try e(!ok(&.{&duplicate}, &.{&valid}));
    try e(!ok(&.{ &ring, &hole }, &.{&valid}));
    try e(!ok(&.{}, &.{&valid}));
}
test "inside proof implies an empty polygon difference across random boxes and bays" {
    var random = std.Random.DefaultPrng.init(99417);
    const rng = random.random();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var taken: usize = 0;
    var fallback: usize = 0;
    for (0..16000) |i| {
        defer _ = arena.reset(.retain_capacity);
        const lo = rng.intRangeAtMost(i64, 1, 48);
        const hi = rng.intRangeAtMost(i64, 52, 99);
        const z = rng.intRangeAtMost(i64, 1, 99);
        var ring = [_]P{ p2(0, 0), p2(100, 0), p2(100, 100), p2(hi, 100), p2(hi, z), p2(lo, z), p2(lo, 100), p2(0, 100) };
        const x = rng.intRangeAtMost(i64, -2, 96);
        const y = rng.intRangeAtMost(i64, -2, 96);
        const w = rng.intRangeAtMost(i64, x + 1, 103);
        const h = rng.intRangeAtMost(i64, y + 1, 103);
        var area = [_]P{ p2(x, y), p2(w, y), p2(w, h), p2(x, h) };
        const expected = x >= 0 and y >= 0 and h <= 100 and w <= 100 and (h <= z or w <= lo or x >= hi);
        if (i % 2 == 0) std.mem.reverse(P, &ring);
        if (i % 3 == 0) std.mem.reverse(P, &area);
        const shift = if (i % 4 == 0) @as(i64, 2147483535) else if (i % 4 == 1) @as(i64, -2147483636) else 0;
        for (&ring) |*p| {
            p.x += shift;
            p.y += shift;
        }
        for (&area) |*p| {
            p.x += shift;
            p.y += shift;
        }
        const outcome = FullyCovered.prove(&.{&ring}, &.{&area});
        try std.testing.expect(outcome == expected);
        if (outcome) {
            taken += 1;
            const left = try geometry.boolean.compute(arena.allocator(), &.{&area}, &.{&ring}, .diff);
            try std.testing.expectEqual(@as(usize, 0), left.len);
        } else fallback += 1;
    }
    try std.testing.expect(taken > 0 and fallback > 0);
}
