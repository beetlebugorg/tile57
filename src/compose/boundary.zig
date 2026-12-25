//! The chart scale boundary: a line where the navigational purpose of the charts
//! on one display changes (S-52 PresLib e4.0.0 Part I §10.1.9.1).
//!
//! A bake sees one chart alone, so only the compositor knows that another chart
//! begins here. It works on the ground that each chart shows in one tile: the
//! line is where the ground of one chart touches that of the other one. So no
//! line shows over a better chart, and none at the end of all data.

const std = @import("std");
const geometry = @import("geometry");
const mvt = @import("tiles").mvt;
const band = @import("tiles").band;

/// The navigational purpose of a chart, from its name, or `unknown`.
///
/// The third character of the name of an ENC is its purpose, 1 to 6, and 7 to 9
/// on inland waters (S-57 Appendix B.1 §5.6.3). The scale cannot take its place:
/// a chart of 1:40,000 can be one for a harbor or for an approach.
pub const Purpose = enum(u8) {
    unknown = 0,
    /// A chart of S-101 has no purpose, only its scales.
    s101 = 255,
    _,

    pub fn ofName(name: []const u8) Purpose {
        if (std.mem.startsWith(u8, name, "101")) return .s101;
        if (name.len != 8) return .unknown;
        for (name) |c| if (!std.ascii.isAlphanumeric(c)) return .unknown;
        if (std.ascii.isDigit(name[0]) and std.ascii.isDigit(name[1])) return .unknown;
        return if (name[2] >= '1' and name[2] <= '9') @fromBackingInt(name[2] - '0') else .unknown;
    }
};

/// The scales of S-98 Ed 3.0.0 Appendix E-1.2, from small to large.
const STEPS = [_]i32{ 10_000_000, 3_500_000, 1_500_000, 700_000, 350_000, 180_000, 90_000, 45_000, 22_000, 12_000, 8_000, 4_000, 3_000, 2_000, 1_000 };

fn stepOf(cscl: i32) usize {
    var n: usize = 0;
    for (STEPS) |s| n += @intFromBool(cscl <= s);
    return n;
}

pub const Side = struct { purpose: Purpose, cscl: i32 };

/// True when a line belongs between two charts.
///
/// Charts of S-57 have one where the purpose differs, and none for a small change
/// of the scale inside of one purpose (S-52 PresLib §10.1.9.1). Charts of S-101
/// have one where the scale differs by more than three steps (S-98 §11.3.1). For
/// one of each kind, and for a chart whose name has no purpose, no text gives an
/// answer: there the scale says the purpose, and either rule is enough.
pub fn between(a: Side, b: Side) bool {
    const known = struct {
        fn f(p: Purpose) bool {
            return p != .unknown and p != .s101;
        }
    }.f;
    if (known(a.purpose) and known(b.purpose)) return a.purpose != b.purpose;
    if (a.cscl <= 0 or b.cscl <= 0) return false;
    const x = stepOf(a.cscl);
    const y = stepOf(b.cscl);
    const steps = @max(x, y) - @min(x, y) > 3;
    if (a.purpose == .s101 and b.purpose == .s101) return steps;
    return steps or band.bandOf(a.cscl) != band.bandOf(b.cscl);
}

const Rings = []const []const geometry.boolean.Pt;

/// The ground of one chart in a tile, in tile units.
pub const Ground = struct {
    rings: Rings,
    side: Side,
    box: Box,

    pub fn init(rings: Rings, side: Side) Ground {
        var b = Box{};
        for (rings) |ring| for (ring) |p| b.add(p.x, p.y);
        return .{ .rings = rings, .side = side, .box = b };
    }
};

const Box = struct {
    x0: i64 = std.math.maxInt(i64),
    y0: i64 = std.math.maxInt(i64),
    x1: i64 = std.math.minInt(i64),
    y1: i64 = std.math.minInt(i64),

    fn add(b: *Box, x: i64, y: i64) void {
        b.x0 = @min(b.x0, x);
        b.y0 = @min(b.y0, y);
        b.x1 = @max(b.x1, x);
        b.y1 = @max(b.y1, y);
    }
    fn near(a: Box, b: Box) bool {
        return a.x0 <= b.x1 + TOUCH and b.x0 <= a.x1 + TOUCH and a.y0 <= b.y1 + TOUCH and b.y0 <= a.y1 + TOUCH;
    }
};

/// Two edges this near are one edge. The ground is exact, but each corner is
/// rounded to a tile unit, and an edge can have a corner that its twin has not.
const TOUCH: i64 = 2;

/// The ground of the other chart must go on this far past the edge, about one
/// pixel. Two charts of one purpose seldom meet to the meter, and the coarser
/// chart shows through the gap. A strip that nobody can see has no line.
const DEEP: f64 = 8;

const Span = struct { from: f64, to: f64 };

/// The lines between the grounds of one tile, one feature for all of them, or null.
pub fn feature(a: std.mem.Allocator, grounds: []const Ground) !?mvt.Feature {
    var parts = std.ArrayList([]const mvt.Point).empty;
    var s101_only = true;
    for (grounds, 0..) |g, i| {
        var others = std.ArrayList(Ground).empty;
        for (grounds[i + 1 ..]) |o| {
            if (!between(g.side, o.side) or !g.box.near(o.box)) continue;
            try others.append(a, o);
            if (g.side.purpose != .s101 or o.side.purpose != .s101) s101_only = false;
        }
        if (others.items.len > 0) try along(a, &parts, g.rings, others.items);
    }
    if (parts.items.len == 0) return null;
    const priority: i64 = if (s101_only) 9 else 3;
    return .{
        .geom_type = .linestring,
        .parts = parts.items,
        .properties = try a.dupe(mvt.Prop, &.{
            .{ .key = "color_token", .value = .{ .string = "CHGRD" } },
            .{ .key = "width_px", .value = .{ .double = 1 } },
            .{ .key = "dash", .value = .{ .string = "solid" } },
            .{ .key = "display_priority", .value = .{ .int = priority } },
            .{ .key = "display_plane", .value = .{ .int = 1 } },
            .{ .key = "display_category", .value = .{ .int = 1 } },
            .{ .key = "vg", .value = .{ .int = band.OVERSCALE_VIEWING_GROUP } },
            // The sort key that a bake gives to each line (scene.augmentV3).
            .{ .key = "lsk", .value = .{ .int = priority * 1000 - 1 } },
        }),
    };
}

/// Appends the parts of `rings` where the ground of one of `others` touches them.
fn along(a: std.mem.Allocator, parts: *std.ArrayList([]const mvt.Point), rings: Rings, others: []const Ground) !void {
    var spans = std.ArrayList(Span).empty;
    for (rings) |ring| {
        if (ring.len < 3) continue;
        var run = std.ArrayList(mvt.Point).empty;
        for (ring, 0..) |p, k| {
            const q = ring[(k + 1) % ring.len];
            if (p.x == q.x and p.y == q.y) continue;
            spans.clearRetainingCapacity();
            for (others) |o| try touching(a, &spans, p, q, o);
            std.mem.sort(Span, spans.items, {}, struct {
                fn lt(_: void, x: Span, y: Span) bool {
                    return x.from < y.from;
                }
            }.lt);
            const len = std.math.hypot(num(q.x - p.x), num(q.y - p.y));
            var n: usize = 0;
            while (n < spans.items.len) {
                var s = spans.items[n];
                n += 1;
                while (n < spans.items.len and spans.items[n].from <= s.to + num(TOUCH)) : (n += 1) s.to = @max(s.to, spans.items[n].to);
                const from = at(p, q, s.from / len);
                const to = at(p, q, s.to / len);
                if (from.x == to.x and from.y == to.y) continue;
                const last = run.getLastOrNull();
                if (last == null or last.?.x != from.x or last.?.y != from.y) {
                    if (run.items.len > 1) try parts.append(a, try a.dupe(mvt.Point, run.items));
                    run.clearRetainingCapacity();
                    try run.append(a, from);
                }
                try run.append(a, to);
            }
        }
        if (run.items.len > 1) try parts.append(a, try a.dupe(mvt.Point, run.items));
    }
}

/// Appends each part of the edge p-q, as lengths from p, that is an edge of `o` too
/// and has the ground of `o` beside it.
fn touching(a: std.mem.Allocator, spans: *std.ArrayList(Span), p: geometry.boolean.Pt, q: geometry.boolean.Pt, o: Ground) !void {
    var box = Box{};
    box.add(p.x, p.y);
    box.add(q.x, q.y);
    if (!box.near(o.box)) return;
    const len = std.math.hypot(num(q.x - p.x), num(q.y - p.y));
    const ux = num(q.x - p.x) / len;
    const uy = num(q.y - p.y) / len;
    for (o.rings) |ring| for (ring, 0..) |c, k| {
        const d = ring[(k + 1) % ring.len];
        var e = Box{};
        e.add(c.x, c.y);
        e.add(d.x, d.y);
        if (!box.near(e)) continue;
        // Along the edge, and away from it.
        const tc = num(c.x - p.x) * ux + num(c.y - p.y) * uy;
        const td = num(d.x - p.x) * ux + num(d.y - p.y) * uy;
        const nc = num(c.y - p.y) * ux - num(c.x - p.x) * uy;
        const nd = num(d.y - p.y) * ux - num(d.x - p.x) * uy;
        const from = @max(0, @min(tc, td));
        const to = @min(len, @max(tc, td));
        if (to <= from) continue;
        // How far the twin is from the edge at both ends of the part they share.
        const slope = (nd - nc) / (td - tc);
        const limit = num(TOUCH);
        if (@abs(nc + (from - tc) * slope) > limit or @abs(nc + (to - tc) * slope) > limit) continue;
        const mid = (from + to) / 2;
        const x = num(p.x) + ux * mid;
        const y = num(p.y) + uy * mid;
        if (!inside(o.rings, x - uy * DEEP, y + ux * DEEP) and !inside(o.rings, x + uy * DEEP, y - ux * DEEP)) continue;
        try spans.append(a, .{ .from = from, .to = to });
    };
}

fn inside(rings: Rings, x: f64, y: f64) bool {
    var in = false;
    for (rings) |ring| for (ring, 0..) |p, k| {
        const q = ring[(k + 1) % ring.len];
        if ((num(p.y) > y) == (num(q.y) > y)) continue;
        if (x < num(p.x) + (y - num(p.y)) / num(q.y - p.y) * num(q.x - p.x)) in = !in;
    };
    return in;
}

fn at(p: geometry.boolean.Pt, q: geometry.boolean.Pt, t: f64) mvt.Point {
    return .{
        .x = @intFromFloat(@round(num(p.x) + num(q.x - p.x) * t)),
        .y = @intFromFloat(@round(num(p.y) + num(q.y - p.y) * t)),
    };
}

fn num(v: i64) f64 {
    return @floatFromInt(v);
}

const expect = std.testing.expect;

test "the name of a chart gives its purpose" {
    try std.testing.expectEqual(5, @backingInt(Purpose.ofName("US5MD1MC")));
    try std.testing.expectEqual(4, @backingInt(Purpose.ofName("2J4X0001")));
    try std.testing.expectEqual(Purpose.s101, Purpose.ofName("101GB00GB4X0000"));
    for ([_][]const u8{ "", "FINE", "12345678", "USXMD1MC", "my chart" }) |n|
        try std.testing.expectEqual(Purpose.unknown, Purpose.ofName(n));
}

test "a line belongs between two purposes, and between S-101 charts more than three steps apart" {
    const s = struct {
        fn f(name: []const u8, cscl: i32) Side {
            return .{ .purpose = .ofName(name), .cscl = cscl };
        }
    }.f;
    // One purpose with two scales, and two purposes with scales of one band.
    try expect(!between(s("US5AAAAA", 40_000), s("US5BBBBB", 10_000)));
    try expect(between(s("US5AAAAA", 40_000), s("US4BBBBB", 80_000)));
    // Three steps, and four.
    try expect(!between(s("101AA00A", 12_000), s("101AA00B", 90_000)));
    try expect(between(s("101AA00A", 12_000), s("101AA00B", 180_000)));
    // One of each kind, and a chart with a free name.
    try expect(between(s("101AA00A", 12_000), s("US4BBBBB", 50_000)));
    try expect(!between(s("home", 12_000), s("US5BBBBB", 20_000)));
}

test "the line is the edge that two grounds share, and nothing else" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const P = geometry.boolean.Pt;
    const harbor = Side{ .purpose = .ofName("US5AAAAA"), .cscl = 12_000 };
    const coast = Side{ .purpose = .ofName("US3AAAAA"), .cscl = 200_000 };
    // The harbor has the west. The coast has the east down to y 3000 with a corner
    // of its own in the shared edge, and from there on there is no data.
    const west: []const P = &.{ .{ .x = 0, .y = 0 }, .{ .x = 2000, .y = 0 }, .{ .x = 2000, .y = 4096 }, .{ .x = 0, .y = 4096 } };
    const east: []const P = &.{ .{ .x = 2000, .y = 0 }, .{ .x = 4096, .y = 0 }, .{ .x = 4096, .y = 3000 }, .{ .x = 2000, .y = 3000 }, .{ .x = 2000, .y = 1200 } };
    const f = (try feature(a, &.{ .init(&.{west}, harbor), .init(&.{east}, coast) })).?;
    try std.testing.expectEqual(1, f.parts.len);
    try std.testing.expectEqual(mvt.Point{ .x = 2000, .y = 0 }, f.parts[0][0]);
    try std.testing.expectEqual(mvt.Point{ .x = 2000, .y = 3000 }, f.parts[0][f.parts[0].len - 1]);

    // The coast shows through a gap that no eye can see: no line.
    const gap: []const P = &.{ .{ .x = 2000, .y = 0 }, .{ .x = 2004, .y = 0 }, .{ .x = 2004, .y = 4096 }, .{ .x = 2000, .y = 4096 } };
    try std.testing.expectEqual(null, try feature(a, &.{ .init(&.{west}, harbor), .init(&.{gap}, coast) }));

    // A harbor chart in the middle of the coast has a line all around it.
    const isle: []const P = &.{ .{ .x = 1000, .y = 1000 }, .{ .x = 3000, .y = 1000 }, .{ .x = 3000, .y = 3000 }, .{ .x = 1000, .y = 3000 } };
    const sea: []const P = &.{ .{ .x = 0, .y = 0 }, .{ .x = 4096, .y = 0 }, .{ .x = 4096, .y = 4096 }, .{ .x = 0, .y = 4096 } };
    const ring = (try feature(a, &.{ .init(&.{isle}, harbor), .init(&.{ sea, isle }, coast) })).?;
    var total: f64 = 0;
    for (ring.parts) |part| for (part[1..], part[0 .. part.len - 1]) |p, q| {
        total += std.math.hypot(num(p.x - q.x), num(p.y - q.y));
    };
    try std.testing.expectEqual(8000, total);
}
