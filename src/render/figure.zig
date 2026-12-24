//! The shape of a light figure (surface.Figure): the ring of a major light, a
//! sector arc, or a sector leg. A figure has a place on the chart and a size on
//! the screen, as a symbol has. So a surface draws it as a symbol whose origin
//! is the light, and it keeps its size in millimetres at each zoom.

const std = @import("std");
const cv = @import("canvas.zig");
const rs = @import("surface.zig");
const sym = @import("symbols.zig");
const numcast = @import("tiles").numcast;

/// The degrees of one straight piece of an arc: at a radius of 26 mm the piece
/// is 0.01 mm off the circle.
const STEP_DEG = 3.0;

/// The point at a bearing from true north, `r` mm from the light. y is down.
fn at(deg: f64, r: f64) cv.Point {
    const rad = deg * std.math.pi / 180.0;
    return .{ .x = @floatCast(@sin(rad) * r), .y = @floatCast(-@cos(rad) * r) };
}

/// The number of straight pieces for a sweep, from 1 to 120.
fn pieces(sweep: f64) usize {
    return @max(numcast.satInt(usize, @ceil(@min(@abs(sweep), 360.0) / STEP_DEG)), 1);
}

/// The marks of a line of `len` mm: { from, to } of each.
const Marks = struct {
    len: f64,
    on: f64,
    period: f64,
    pos: f64 = 0,

    fn init(len: f64, dash: rs.Dash) Marks {
        const p = dash.pattern() orelse return .{ .len = len, .on = len, .period = len };
        return .{ .len = len, .on = p[0], .period = p[0] + p[1] };
    }

    fn next(self: *Marks) ?[2]f64 {
        if (!(self.pos < self.len) or !(self.period > 0)) return null;
        defer self.pos += self.period;
        return .{ self.pos, @min(self.pos + self.on, self.len) };
    }
};

/// The figure as a symbol in millimetres, with the light at its pivot. The
/// marks are filled outlines and not strokes, so each surface that fills a
/// symbol draws the same shape. Null for a figure with no size.
pub fn symbol(a: std.mem.Allocator, fig: *const rs.Figure, color: cv.Color) !?sym.Symbol {
    if (!fig.valid()) return null;
    const half = fig.width_mm / 2;
    var contours = std.ArrayList([]const cv.Point).empty;
    switch (fig.shape) {
        .ray => |ray| {
            const u = at(ray.bearing_deg, 1);
            // A quarter turn to the right of the leg, half a line wide.
            const n = at(ray.bearing_deg + 90, half);
            var marks = Marks.init(ray.length_mm, fig.dash);
            while (marks.next()) |m| {
                const f: f32 = @floatCast(m[0]);
                const t: f32 = @floatCast(m[1]);
                try contours.append(a, try a.dupe(cv.Point, &.{
                    .{ .x = u.x * f + n.x, .y = u.y * f + n.y }, .{ .x = u.x * t + n.x, .y = u.y * t + n.y },
                    .{ .x = u.x * t - n.x, .y = u.y * t - n.y }, .{ .x = u.x * f - n.x, .y = u.y * f - n.y },
                }));
            }
        },
        .arc => |arc| {
            const sweep = arc.turn();
            const inner = @max(arc.radius_mm - half, 0);
            const outer = arc.radius_mm + half;
            if (@abs(sweep) >= 360 and fig.dash == .solid) {
                // Two circles: the fill rule makes the inner one a hole.
                for ([_]f64{ outer, inner }) |r| {
                    const n = pieces(sweep);
                    const ring = try a.alloc(cv.Point, n);
                    for (ring, 0..) |*p, i| p.* = at(360.0 * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n)), r);
                    try contours.append(a, ring);
                }
            } else {
                const deg_per_mm = 180.0 / (std.math.pi * arc.radius_mm) * std.math.sign(sweep);
                var marks = Marks.init(@abs(sweep) / @abs(deg_per_mm), fig.dash);
                while (marks.next()) |m| {
                    const from = arc.start_deg + m[0] * deg_per_mm;
                    const span = (m[1] - m[0]) * deg_per_mm;
                    const n = pieces(span);
                    const ring = try a.alloc(cv.Point, 2 * (n + 1));
                    for (0..n + 1) |i| {
                        const deg = from + span * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
                        ring[i] = at(deg, outer);
                        ring[ring.len - 1 - i] = at(deg, inner);
                    }
                    try contours.append(a, ring);
                }
            }
        },
    }
    if (contours.items.len == 0) return null;
    const paths = try a.alloc(sym.StyledPath, 1);
    paths[0] = .{ .fill = color, .contours = contours.items };
    return .{ .paths = paths, .pivot = .{ .x = 0, .y = 0 } };
}

/// The distance in mm from the middle of the line of the figure to a point,
/// which is `x` mm right of the light and `y` mm below it. A gap of a dash
/// counts as line. Infinite for a figure with no size.
pub fn distance(fig: *const rs.Figure, x: f64, y: f64) f64 {
    if (!fig.valid()) return std.math.inf(f64);
    switch (fig.shape) {
        .ray => |ray| {
            const end = at(ray.bearing_deg, ray.length_mm);
            const t = std.math.clamp((x * end.x + y * end.y) / (ray.length_mm * ray.length_mm), 0, 1);
            return std.math.hypot(x - t * end.x, y - t * end.y);
        },
        .arc => |arc| {
            const sweep = arc.turn();
            const deg = std.math.atan2(x, -y) * 180.0 / std.math.pi;
            // How far the point is past the start, in the direction of the sweep.
            const past = @mod(if (sweep < 0) arc.start_deg - deg else deg - arc.start_deg, 360.0);
            if (past <= @abs(sweep)) return @abs(std.math.hypot(x, y) - arc.radius_mm);
            var d = std.math.inf(f64);
            for ([_]f64{ arc.start_deg, arc.start_deg + sweep }) |end| {
                const p = at(end, arc.radius_mm);
                d = @min(d, std.math.hypot(x - p.x, y - p.y));
            }
            return d;
        },
    }
}

/// The figures that a scene has, so that a figure from two tiles draws once.
pub const Seen = struct {
    set: std.AutoHashMapUnmanaged(u64, void) = .empty,

    /// True the first time for a figure of the feature `meta` with the light at
    /// (x, y), in steps of the scene that are the same for each tile.
    pub fn first(self: *Seen, a: std.mem.Allocator, fig: *const rs.Figure, meta: *const rs.FeatureMeta, x: f64, y: f64) !bool {
        var h = std.hash.Wyhash.init(0);
        const nums = switch (fig.shape) {
            .ray => |r| [3]f64{ r.bearing_deg, r.length_mm, -1 },
            .arc => |r| [3]f64{ r.start_deg, r.sweep_deg, r.radius_mm },
        };
        h.update(std.mem.asBytes(&[_]f64{ @round(x), @round(y), fig.width_mm, nums[0], nums[1], nums[2] }));
        h.update(std.mem.asBytes(&[_]i64{ meta.scamin orelse -1, meta.display_category, meta.display_priority, meta.display_plane, @backingInt(fig.dash) }));
        h.update(fig.color);
        return !(try self.set.getOrPut(a, h.final())).found_existing;
    }
};

const testing = std.testing;
const BLACK = cv.Color{ .r = 0, .g = 0, .b = 0 };

/// True when a point is in the filled outline, by the even-odd rule.
fn covers(s: *const sym.Symbol, x: f64, y: f64) bool {
    var in = false;
    for (s.paths) |p| for (p.contours) |c| {
        var j = c.len - 1;
        for (c, 0..) |q, i| {
            const r = c[j];
            if ((q.y > y) != (r.y > y) and x < (r.x - q.x) * (y - q.y) / (r.y - q.y) + q.x) in = !in;
            j = i;
        }
    };
    return in;
}

test "a ring is a line of its width at its radius" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ring = rs.Figure{ .color = "CHBLK", .width_mm = 1.28, .shape = .{ .arc = .{ .radius_mm = 26, .start_deg = 0, .sweep_deg = 360 } } };
    const s = (try symbol(arena.allocator(), &ring, BLACK)).?;
    for ([_]f64{ 1, 46, 91, 181, 271, 359 }) |deg| {
        for ([_]f64{ 25.4, 26, 26.6 }) |r| try testing.expect(covers(&s, at(deg, r).x, at(deg, r).y));
        for ([_]f64{ 0, 13, 25.3, 26.7 }) |r| try testing.expect(!covers(&s, at(deg, r).x, at(deg, r).y));
        try testing.expectApproxEqAbs(@as(f64, 3), distance(&ring, at(deg, 29).x, at(deg, 29).y), 1e-4);
    }
}

test "an arc draws its sweep in each direction, and across north" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][2]f64{ .{ 350, 30 }, .{ 20, -30 } }) |c| {
        const arc = rs.Figure{ .color = "LITRD", .width_mm = 0.64, .shape = .{ .arc = .{ .radius_mm = 20, .start_deg = c[0], .sweep_deg = c[1] } } };
        const s = (try symbol(a, &arc, BLACK)).?;
        for ([_]f64{ 351, 0.5, 19 }) |deg| {
            try testing.expect(covers(&s, at(deg, 20).x, at(deg, 20).y));
            try testing.expectApproxEqAbs(@as(f64, 0), distance(&arc, at(deg, 20).x, at(deg, 20).y), 1e-4);
        }
        for ([_]f64{ 349, 21, 180 }) |deg| {
            try testing.expect(!covers(&s, at(deg, 20).x, at(deg, 20).y));
            try testing.expect(distance(&arc, at(deg, 20).x, at(deg, 20).y) > 0.3);
        }
    }
}

test "a dashed leg has the marks and the gaps of its style" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const leg = rs.Figure{ .color = "CHBLK", .width_mm = 0.32, .dash = .dashed, .shape = .{ .ray = .{ .bearing_deg = 90, .length_mm = 25 } } };
    const s = (try symbol(arena.allocator(), &leg, BLACK)).?;
    // 3.6 mm of each 5.4 mm, and the last mark stops at 25 mm.
    try testing.expectEqual(@as(usize, 5), s.paths[0].contours.len);
    for ([_]f64{ 0.1, 3.5, 5.5, 24.9 }) |x| try testing.expect(covers(&s, x, 0));
    for ([_]f64{ 3.7, 5.3, 25.1 }) |x| try testing.expect(!covers(&s, x, 0));
    try testing.expectApproxEqAbs(@as(f64, 2), distance(&leg, 4.5, 2), 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 5), distance(&leg, 30, 0), 1e-6);
}

test "a figure with a number that is not finite draws nothing" {
    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    for ([_]rs.Figure{
        .{ .color = "CHBLK", .width_mm = nan, .shape = .{ .ray = .{ .bearing_deg = 0, .length_mm = 25 } } },
        .{ .color = "CHBLK", .width_mm = 1, .shape = .{ .ray = .{ .bearing_deg = inf, .length_mm = 25 } } },
        .{ .color = "CHBLK", .width_mm = 1, .shape = .{ .ray = .{ .bearing_deg = 0, .length_mm = inf } } },
        .{ .color = "CHBLK", .width_mm = 1, .shape = .{ .ray = .{ .bearing_deg = 0, .length_mm = 0 } } },
        .{ .color = "CHBLK", .width_mm = 1, .shape = .{ .arc = .{ .radius_mm = -1, .start_deg = 0, .sweep_deg = 90 } } },
        .{ .color = "CHBLK", .width_mm = 1, .shape = .{ .arc = .{ .radius_mm = 20, .start_deg = 0, .sweep_deg = nan } } },
        .{ .color = "CHBLK", .width_mm = 1, .shape = .{ .arc = .{ .radius_mm = 1e9, .start_deg = 0, .sweep_deg = 90 } } },
    }) |fig| {
        try testing.expectEqual(@as(?sym.Symbol, null), try symbol(testing.failing_allocator, &fig, BLACK));
        try testing.expect(distance(&fig, 0, 0) == inf);
    }
}
