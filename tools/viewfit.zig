//! Finds a view of a chart with no gray in it, for `tile57 cases index --view`.
//!
//! A chart draws gray (the NODTA color) outside its M_COVR polygons with
//! CATCOV 1 and inside an unsurveyed area (UNSARE). A view is a rectangle of
//! px in Web Mercator at one zoom, with 512 px tiles. The fit of a place is:
//!
//!   1. The view with the place in its center, when it has no gray. When no
//!      edge of the polygons crosses the view, one point decides for all of
//!      it. This is the common case, and it needs no raster.
//!   2. Else the nearest center whose view has no gray and still holds the
//!      place, at least `keep` px from its edges.
//!   3. Else the center whose view has the least gray.
//!
//! Steps 2 and 3 read a raster of the area around the place that each such
//! view can reach. A cell is 2 px wide. A scanline over the edges fills it,
//! and a summed-area table gives the gray cells of a view in 4 reads.

const std = @import("std");
const engine = @import("engine");
const LonLat = engine.s57.LonLat;

pub const Point = [2]f64;
const Ring = []const Point;
/// The rings of one area, with the even-odd rule.
const Area = struct { rings: []const Ring, box: [4]f64 };

const cell_px = 2.0;
/// The gray must stay this far outside the view: the edge of an area is
/// anti-aliased, and the view of a page can be on a fraction of a px.
const guard = 4.0;

pub const Fit = struct {
    center: Point,
    moved: bool = false,
    /// The part of the view that is gray, from 0 to 1.
    gray: f64 = 0,
};

pub fn worldPx(lon: f64, lat: f64, zoom: u8) Point {
    const size = 512.0 * @as(f64, @floatFromInt(@as(u64, 1) << @intCast(zoom)));
    const r = lat * std.math.pi / 180.0;
    return .{
        (lon + 180.0) / 360.0 * size,
        (1.0 - @log(@tan(r) + 1.0 / @cos(r)) / std.math.pi) / 2.0 * size,
    };
}

pub fn lonLat(p: Point, zoom: u8) Point {
    const size = 512.0 * @as(f64, @floatFromInt(@as(u64, 1) << @intCast(zoom)));
    const n = std.math.pi * (1.0 - 2.0 * p[1] / size);
    return .{ p[0] / size * 360.0 - 180.0, std.math.atan(std.math.sinh(n)) * 180.0 / std.math.pi };
}

pub const Coverage = struct {
    zoom: u8,
    /// The size of the view in px.
    w: f64,
    h: f64,
    covered: std.ArrayList(Area) = .empty,
    unsurveyed: std.ArrayList(Area) = .empty,

    pub const Which = enum { covered, unsurveyed };

    pub fn isUnsurveyed(self: *const Coverage, at: Point) bool {
        return contains(self.unsurveyed.items, at);
    }

    /// The same coverage, with an unsurveyed area as good as any other. The
    /// pattern of such an area has no view without gray.
    pub fn withUnsurveyed(self: *const Coverage) Coverage {
        var out = self.*;
        out.unsurveyed = .empty;
        return out;
    }

    pub fn add(self: *Coverage, a: std.mem.Allocator, which: Which, rings: []const []const LonLat) !void {
        var box = [4]f64{ 1e18, 1e18, -1e18, -1e18 };
        const out = try a.alloc(Ring, rings.len);
        for (rings, out) |ring, *o| {
            const pts = try a.alloc(Point, ring.len);
            for (ring, pts) |p, *q| {
                q.* = worldPx(p.lon(), p.lat(), self.zoom);
                box = .{ @min(box[0], q[0]), @min(box[1], q[1]), @max(box[2], q[0]), @max(box[3], q[1]) };
            }
            o.* = pts;
        }
        const list = switch (which) {
            .covered => &self.covered,
            .unsurveyed => &self.unsurveyed,
        };
        try list.append(a, .{ .rings = out, .box = box });
    }

    /// The best view of the place `at`, in world px. `keep` is the least
    /// distance of the place from each edge of the view.
    pub fn fit(self: *const Coverage, a: std.mem.Allocator, at: Point, keep: f64) !Fit {
        const rect = [4]f64{
            at[0] - self.w / 2 - guard, at[1] - self.h / 2 - guard,
            at[0] + self.w / 2 + guard, at[1] + self.h / 2 + guard,
        };
        if (!self.crossed(rect)) {
            if (contains(self.covered.items, at) and !contains(self.unsurveyed.items, at)) return .{ .center = at };
        }
        return self.search(a, at, keep);
    }

    fn crossed(self: *const Coverage, rect: [4]f64) bool {
        for ([_][]const Area{ self.covered.items, self.unsurveyed.items }) |areas| {
            for (areas) |area| {
                if (area.box[0] > rect[2] or area.box[2] < rect[0] or area.box[1] > rect[3] or area.box[3] < rect[1]) continue;
                for (area.rings) |ring| {
                    if (ring.len == 0) continue;
                    var q = ring[ring.len - 1];
                    for (ring) |p| {
                        if (segmentMeets(q, p, rect)) return true;
                        q = p;
                    }
                }
            }
        }
        return false;
    }

    fn search(self: *const Coverage, a: std.mem.Allocator, at: Point, keep: f64) !Fit {
        // The farthest move of the center to each side, in cells.
        const mx: usize = @intFromFloat(@max(0, self.w / 2 - keep) / cell_px);
        const my: usize = @intFromFloat(@max(0, self.h / 2 - keep) / cell_px);
        const vw: usize = @intFromFloat(@ceil((self.w + 2 * guard) / cell_px));
        const vh: usize = @intFromFloat(@ceil((self.h + 2 * guard) / cell_px));
        const cols = vw + 2 * mx;
        const rows = vh + 2 * my;
        const x0 = at[0] - self.w / 2 - guard - @as(f64, @floatFromInt(mx)) * cell_px;
        const y0 = at[1] - self.h / 2 - guard - @as(f64, @floatFromInt(my)) * cell_px;

        const mask = try a.alloc(bool, cols * rows);
        defer a.free(mask);
        @memset(mask, false);
        try paint(a, mask, cols, rows, x0, y0, self.covered.items, true);
        try paint(a, mask, cols, rows, x0, y0, self.unsurveyed.items, false);

        // sum[r][c] is the count of the gray cells above and left of r, c.
        const stride = cols + 1;
        const sum = try a.alloc(u32, stride * (rows + 1));
        defer a.free(sum);
        @memset(sum[0..stride], 0);
        for (0..rows) |r| {
            var line: u32 = 0;
            sum[(r + 1) * stride] = 0;
            for (0..cols) |c| {
                line += @intFromBool(!mask[r * cols + c]);
                sum[(r + 1) * stride + c + 1] = sum[r * stride + c + 1] + line;
            }
        }

        var best_gray: u32 = std.math.maxInt(u32);
        var best_far: f64 = 0;
        var best: Point = .{ 0, 0 };
        for (0..2 * my + 1) |r| {
            for (0..2 * mx + 1) |c| {
                const gray = sum[(r + vh) * stride + c + vw] + sum[r * stride + c] -
                    sum[r * stride + c + vw] - sum[(r + vh) * stride + c];
                if (gray > best_gray) continue;
                const dx = (@as(f64, @floatFromInt(c)) - @as(f64, @floatFromInt(mx))) * cell_px;
                const dy = (@as(f64, @floatFromInt(r)) - @as(f64, @floatFromInt(my))) * cell_px;
                const far = dx * dx + dy * dy;
                if (gray == best_gray and far >= best_far) continue;
                best_gray = gray;
                best_far = far;
                best = .{ dx, dy };
            }
        }
        return .{
            .center = .{ at[0] + best[0], at[1] + best[1] },
            .moved = best_far > 0,
            .gray = @as(f64, @floatFromInt(best_gray)) / @as(f64, @floatFromInt(vw * vh)),
        };
    }
};

fn contains(areas: []const Area, p: Point) bool {
    for (areas) |area| {
        if (p[0] < area.box[0] or p[0] > area.box[2] or p[1] < area.box[1] or p[1] > area.box[3]) continue;
        var inside = false;
        for (area.rings) |ring| {
            if (ring.len == 0) continue;
            var q = ring[ring.len - 1];
            for (ring) |s| {
                if ((s[1] > p[1]) != (q[1] > p[1]) and
                    p[0] < (q[0] - s[0]) * (p[1] - s[1]) / (q[1] - s[1]) + s[0]) inside = !inside;
                q = s;
            }
        }
        if (inside) return true;
    }
    return false;
}

/// Sets each cell of the mask whose middle is inside an area to `value`.
fn paint(a: std.mem.Allocator, mask: []bool, cols: usize, rows: usize, x0: f64, y0: f64, areas: []const Area, value: bool) !void {
    const x1 = x0 + @as(f64, @floatFromInt(cols)) * cell_px;
    var hits: std.ArrayList(f64) = .empty;
    defer hits.deinit(a);
    for (areas) |area| {
        if (area.box[0] > x1 or area.box[2] < x0) continue;
        for (0..rows) |r| {
            const y = y0 + (@as(f64, @floatFromInt(r)) + 0.5) * cell_px;
            if (y < area.box[1] or y > area.box[3]) continue;
            hits.clearRetainingCapacity();
            for (area.rings) |ring| {
                if (ring.len == 0) continue;
                var q = ring[ring.len - 1];
                for (ring) |p| {
                    if ((p[1] > y) != (q[1] > y))
                        try hits.append(a, (q[0] - p[0]) * (y - p[1]) / (q[1] - p[1]) + p[0]);
                    q = p;
                }
            }
            std.mem.sort(f64, hits.items, {}, std.sort.asc(f64));
            var i: usize = 0;
            while (i + 1 < hits.items.len) : (i += 2) {
                const from = cellAt(hits.items[i], x0, cols);
                const to = cellAt(hits.items[i + 1], x0, cols);
                @memset(mask[r * cols + from .. r * cols + to], value);
            }
        }
    }
}

/// The first cell whose middle is at or right of x.
fn cellAt(x: f64, x0: f64, cols: usize) usize {
    const c = @ceil((x - x0) / cell_px - 0.5);
    return @intFromFloat(std.math.clamp(c, 0, @as(f64, @floatFromInt(cols))));
}

/// True when the segment has a point in the rectangle (Liang-Barsky).
fn segmentMeets(p: Point, q: Point, rect: [4]f64) bool {
    var t0: f64 = 0;
    var t1: f64 = 1;
    inline for (0..2) |k| {
        const d = q[k] - p[k];
        if (d == 0) {
            if (p[k] < rect[k] or p[k] > rect[k + 2]) return false;
        } else {
            const a = (rect[k] - p[k]) / d;
            const b = (rect[k + 2] - p[k]) / d;
            t0 = @max(t0, @min(a, b));
            t1 = @min(t1, @max(a, b));
        }
    }
    return t0 <= t1;
}

// A made-up chart: coverage of 1000 x 1000 px, with an unsurveyed area of
// 300 x 300 px in its northeast corner. The view is 200 x 100 px.
fn testChart(a: std.mem.Allocator) !Coverage {
    var c: Coverage = .{ .zoom = 13, .w = 200, .h = 100 };
    const o = worldPx(-76.0, 39.0, 13);
    try c.add(a, .covered, &.{&testSquare(o, 0, 0, 1000, 1000)});
    try c.add(a, .unsurveyed, &.{&testSquare(o, 700, 0, 1000, 300)});
    return c;
}

fn testSquare(o: Point, x0: f64, y0: f64, x1: f64, y1: f64) [5]LonLat {
    var out: [5]LonLat = undefined;
    for (&out, [_]Point{ .{ x0, y0 }, .{ x1, y0 }, .{ x1, y1 }, .{ x0, y1 }, .{ x0, y0 } }) |*p, q| {
        const at = lonLat(.{ o[0] + q[0], o[1] + q[1] }, 13);
        p.* = .{ .lon_e7 = engine.s57.degToE7(at[0]), .lat_e7 = engine.s57.degToE7(at[1]) };
    }
    return out;
}

fn testFit(c: *const Coverage, a: std.mem.Allocator, x: f64, y: f64) !Fit {
    const o = worldPx(-76.0, 39.0, 13);
    var f = try c.fit(a, .{ o[0] + x, o[1] + y }, 20);
    f.center = .{ f.center[0] - o[0], f.center[1] - o[1] };
    return f;
}

test "a view inside the coverage stays in the middle of its place" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const c = try testChart(arena.allocator());
    const f = try testFit(&c, arena.allocator(), 500, 500);
    try std.testing.expect(!f.moved);
    try std.testing.expectEqual(0, f.gray);
}

test "a view over the edge of the coverage moves inside and holds its place" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const c = try testChart(arena.allocator());
    const f = try testFit(&c, arena.allocator(), 30, 500);
    try std.testing.expect(f.moved);
    try std.testing.expectEqual(0, f.gray);
    // 100 px of half a view and 4 px of guard, in steps of 2 px.
    try std.testing.expectApproxEqAbs(104, f.center[0], 2.1);
    try std.testing.expectApproxEqAbs(500, f.center[1], 0.1);
}

test "a view moves off an unsurveyed area" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const c = try testChart(arena.allocator());
    const f = try testFit(&c, arena.allocator(), 650, 150);
    try std.testing.expect(f.moved);
    try std.testing.expectEqual(0, f.gray);
    try std.testing.expect(f.center[0] + 100 <= 700);
}

test "the pattern of an unsurveyed area keeps its place in the middle" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const c = try testChart(arena.allocator());
    const o = worldPx(-76.0, 39.0, 13);
    try std.testing.expect(c.isUnsurveyed(.{ o[0] + 850, o[1] + 150 }));
    try std.testing.expect(!c.isUnsurveyed(.{ o[0] + 500, o[1] + 500 }));
    const f = try testFit(&c.withUnsurveyed(), arena.allocator(), 850, 150);
    try std.testing.expect(!f.moved);
    try std.testing.expectEqual(0, f.gray);
}

test "a place with no gray-free view gives the view with the least gray" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const c = try testChart(arena.allocator());
    // In the unsurveyed area, 100 px from its nearest edge: the view can
    // move 80 px to the west, and each view has gray.
    const f = try testFit(&c, arena.allocator(), 800, 150);
    try std.testing.expect(f.moved);
    try std.testing.expect(f.gray > 0 and f.gray < 1);
    // Far outside the chart, all of each view is gray.
    try std.testing.expectEqual(1, (try testFit(&c, arena.allocator(), 5000, 5000)).gray);
}

test "two coverage polygons with a common edge have no gray between them" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Coverage = .{ .zoom = 13, .w = 200, .h = 100 };
    const o = worldPx(-76.0, 39.0, 13);
    try c.add(a, .covered, &.{&testSquare(o, 0, 0, 500, 1000)});
    try c.add(a, .covered, &.{&testSquare(o, 500, 0, 1000, 1000)});
    const f = try testFit(&c, a, 500, 500);
    try std.testing.expect(!f.moved);
    try std.testing.expectEqual(0, f.gray);
}
