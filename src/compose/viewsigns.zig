//! The sign of an area when the view shows only a part of the area.
//!
//! A tile has the sign of an area at one point, near the middle. A view of a corner
//! does not have this point, so it showed a border that does not say what it
//! forbids. S-52 PresLib 6.2.2 asks for the sign in the part that the view shows.
//!
//! A tile does not know the view, so this is a step of the program that draws one:
//! `find` gives the areas with no sign in the view, and a place for each of them.
//! The signs come from the list of the archive (coverage.signs), and their features
//! from the tile that has them, as for a sign that moves (movesigns.zig). So the
//! color, the text, the scale minimum, and the data of a tap are the same.
//!
//! The place is a point of a grid on the ground: the point of the coarsest grid that
//! lies in the part. So a picture that is made twice has it at the same place. In a
//! pan a point of a coarser grid can come in while the old place is still in the
//! view, about one time for each width of the view. A program that draws again and
//! again gives `Last`: then a sign stays until its place leaves the view.

const std = @import("std");
const tiles = @import("tiles");
const coverage = @import("coverage");
const s57 = @import("s57");
const movesigns = @import("movesigns.zig");
const tile = tiles.tile;
const Move = movesigns.Move;
const AreaSign = coverage.signs.AreaSign;

/// The least distance in px between the sign and the edge of the view or of the
/// area. A thin part has its sign without this room.
const ROOM_PX: f64 = 14;

/// The step of the finest grid in px. A part that no point of it meets is too small
/// for a sign.
const FINEST_PX: f64 = 20;

/// The start of the grids of an object. Each object has its own, or two zones that are
/// both larger than the view would have their signs on each other.
fn startOf(object: u32) [2]f64 {
    var random = std.Random.DefaultPrng.init(object);
    return .{ random.random().float(f64), random.random().float(f64) };
}

/// The ground that a picture shows, in the world of web-mercator from 0 to 1.
pub const View = struct {
    center: [2]f64,
    /// Half of the width and of the height.
    half: [2]f64,
    /// The turn of the picture, in radians.
    turn: f64 = 0,
    /// The size of a px.
    px: f64,

    /// `level` is the zoom of the tiles, and `tile_px` the size at which they are
    /// drawn.
    pub fn of(lon: f64, lat: f64, w: u32, h: u32, turn: f64, level: u8, tile_px: f64) View {
        const px = 1 / (tile_px * @as(f64, @floatFromInt(@as(u64, 1) << @intCast(level))));
        return .{
            .center = tile.lonLatToWorld(lon, lat),
            .half = .{ @as(f64, @floatFromInt(w)) / 2 * px, @as(f64, @floatFromInt(h)) / 2 * px },
            .turn = turn,
            .px = px,
        };
    }

    /// The place at `x` and `y` of the picture, each from 0 to 1, in 1e-7 degrees.
    pub fn at(v: View, x: f64, y: f64) [2]i64 {
        const d = [2]f64{ (2 * x - 1) * v.half[0], (2 * y - 1) * v.half[1] };
        const c = @cos(v.turn);
        const s = @sin(v.turn);
        const e7 = lonLat(.{ v.center[0] + d[0] * c + d[1] * s, v.center[1] - d[0] * s + d[1] * c });
        return .{ inWorld(e7[0]), e7[1] };
    }

    /// True when the picture has the point, at least `room` away from its edge.
    pub fn has(v: View, p: [2]f64, room: f64) bool {
        const d = [2]f64{ near(p[0] - v.center[0]), p[1] - v.center[1] };
        const c = @cos(v.turn);
        const s = @sin(v.turn);
        return @abs(d[0] * c - d[1] * s) <= v.half[0] - room and @abs(d[0] * s + d[1] * c) <= v.half[1] - room;
    }

    /// Half of the box around the turned view.
    fn reach(v: View) [2]f64 {
        const c = @abs(@cos(v.turn));
        const s = @abs(@sin(v.turn));
        return .{ v.half[0] * c + v.half[1] * s, v.half[0] * s + v.half[1] * c };
    }
};

/// A longitude in 1e-7 degrees from -180 to 180.
pub fn inWorld(lon_e7: i64) i64 {
    return @mod(lon_e7 + 1_800_000_000, 3_600_000_000) - 1_800_000_000;
}

/// The short way around the world.
fn near(d: f64) f64 {
    return d - @round(d);
}

/// The places of the signs in the last view of a program that draws again and again.
pub const Last = struct {
    gpa: std.mem.Allocator,
    places: Places = .empty,
    /// Those of the view that is made now.
    next: Places = .empty,

    const Key = struct { chart: u32, object: u32, part: u32 };
    const Places = std.AutoHashMapUnmanaged(Key, [2]f64);

    pub fn deinit(l: *Last) void {
        l.places.deinit(l.gpa);
        l.next.deinit(l.gpa);
    }

    /// Ends a view, after `find` for each of its charts.
    pub fn end(l: *Last) void {
        std.mem.swap(Places, &l.places, &l.next);
        l.next.clearRetainingCapacity();
    }
};

/// The areas of one chart, with a box for each, in the world from 0. An area over the
/// 180th meridian goes on past 1.
pub const Area = struct {
    sign: AreaSign,
    box: [4]f64,

    pub fn list(a: std.mem.Allocator, signs: []const AreaSign) ![]const Area {
        var out = std.ArrayList(Area).empty;
        for (signs) |s| {
            // The number of a line is on each stretch of it that is seen.
            if (s.line or s.rings.len == 0) continue;
            var lo = s.rings[0][0];
            var hi = lo;
            for (s.rings[0]) |p| for (0..2) |k| {
                lo[k] = @min(lo[k], p[k]);
                hi[k] = @max(hi[k], p[k]);
            };
            const nw = worldOf(.{ lo[0], hi[1] });
            const se = worldOf(.{ hi[0], lo[1] });
            try out.append(a, .{ .sign = s, .box = .{ nw[0], nw[1], se[0], se[1] } });
        }
        return out.items;
    }
};

fn worldOf(p: [2]i32) [2]f64 {
    return tile.lonLatToWorld(@as(f64, @floatFromInt(p[0])) / 1e7, @as(f64, @floatFromInt(p[1])) / 1e7);
}

/// The areas with no sign in the view, each with a place for one. `moves` are the
/// signs of this chart that the compositor moved. `ground.shows(lon_e7, lat_e7)` says
/// whether the picture has this chart at a point.
/// `last` has the places of chart `chart` in the last view, or is null for one picture.
pub fn find(a: std.mem.Allocator, view: View, areas: []const Area, moves: []const Move, ground: anytype, last: ?*Last, chart: u32) ![]const Move {
    var out = std.ArrayList(Move).empty;
    const reach = view.reach();
    for (areas) |area| {
        const mid = (area.box[0] + area.box[2]) / 2;
        // The box, in the turn of the world that is nearest to the view.
        const turn = near(mid - view.center[0]) - (mid - view.center[0]);
        const box = [4]f64{
            @max(area.box[0] + turn, view.center[0] - reach[0]), @max(area.box[1], view.center[1] - reach[1]),
            @min(area.box[2] + turn, view.center[0] + reach[0]), @min(area.box[3], view.center[1] + reach[1]),
        };
        if (box[0] > box[2] or box[1] > box[3]) continue;
        var moved = false;
        for (moves, 0..) |m, i| {
            if (m.object != area.sign.object or m.gone) continue;
            moved = true;
            if (view.has(m.to, 0)) continue;
            if (try kept(view, box, m.part, m.to, ground, last, .{ .chart = chart, .object = m.object, .part = @intCast(i) })) |to| try out.append(a, put(m.from, to, turn, m.object, m.part));
        }
        if (moved) continue;
        const at = worldOf(area.sign.at);
        if (view.has(at, 0)) continue;
        const to = try kept(view, box, area.sign.rings, at, ground, last, .{ .chart = chart, .object = area.sign.object, .part = std.math.maxInt(u32) }) orelse continue;
        const part = try a.alloc([]const s57.LonLat, area.sign.rings.len);
        for (area.sign.rings, part) |ring, *q| {
            const points = try a.alloc(s57.LonLat, ring.len);
            for (ring, points) |p, *n| n.* = .{ .lon_e7 = p[0], .lat_e7 = p[1] };
            q.* = points;
        }
        try out.append(a, put(.{ at[0] - @floor(at[0]), at[1] }, to, turn, area.sign.object, part));
    }
    return out.items;
}

/// `turn` is what `to` has more than the longitudes of the area.
fn put(from: [2]f64, to: [2]f64, turn: f64, object: u32, part: []const []const s57.LonLat) Move {
    const e7 = lonLat(.{ to[0] - turn, to[1] });
    return .{
        .object = object,
        .from = from,
        .to = .{ to[0] - @floor(to[0]), to[1] },
        .part = part,
        .at = .{ .lon_e7 = @intCast(std.math.clamp(e7[0], std.math.minInt(i32), std.math.maxInt(i32))), .lat_e7 = @intCast(e7[1]) },
    };
}

fn lonLat(p: [2]f64) [2]i64 {
    const ll = tile.tileToLonLat(p[0], p[1], 0, 0, 0, 1);
    return .{ @intFromFloat(@round(ll[0] * 1e7)), @intFromFloat(@round(ll[1] * 1e7)) };
}

/// The place of the last view while it is in this one, or else a new one.
fn kept(view: View, box: [4]f64, rings: anytype, old: [2]f64, ground: anytype, last: ?*Last, key: Last.Key) !?[2]f64 {
    const l = last orelse return place(view, box, rings, old, ground, key.object);
    const to = blk: {
        if (l.places.get(key)) |p| {
            const e7 = lonLat(p);
            if (view.has(p, 0) and inside(rings, p, 0) and ground.shows(e7[0], e7[1])) break :blk p;
        }
        break :blk place(view, box, rings, old, ground, key.object) orelse return null;
    };
    try l.next.put(l.gpa, key, to);
    return to;
}

/// The place of a sign in the part of `rings` that the view shows, in `box`. Null when
/// the part is too small. `old` is the place of the sign in the tiles.
fn place(view: View, box: [4]f64, rings: anytype, old: [2]f64, ground: anytype, object: u32) ?[2]f64 {
    const start = startOf(object);
    const widest = @max(view.half[0], view.half[1]) * 2;
    // Room is for a sign of the usual size. In a very small view there is less.
    const room = @min(ROOM_PX * view.px, @min(view.half[0], view.half[1]) / 3);
    for ([_]f64{ room, 0 }) |r| {
        var step = @exp2(@ceil(@log2(widest)));
        while (step >= FINEST_PX * view.px) : (step /= 2) {
            var best: ?[2]f64 = null;
            var least = std.math.inf(f64);
            var j = @ceil((box[1] - start[1]) / step);
            while (start[1] + j * step <= box[3]) : (j += 1) {
                var i = @ceil((box[0] - start[0]) / step);
                while (start[0] + i * step <= box[2]) : (i += 1) {
                    const p = [2]f64{ start[0] + i * step, start[1] + j * step };
                    const far = std.math.hypot(near(p[0] - old[0]), p[1] - old[1]);
                    if (far >= least or !view.has(p, room) or !inside(rings, p, r)) continue;
                    const e7 = lonLat(p);
                    if (!ground.shows(e7[0], e7[1])) continue;
                    best = p;
                    least = far;
                }
            }
            if (best) |p| return p;
        }
    }
    return null;
}

/// True when the point and the points `room` around it are in the area.
fn inside(rings: anytype, p: [2]f64, room: f64) bool {
    if (!contains(rings, lonLat(p))) return false;
    if (room == 0) return true;
    for ([_][2]f64{ .{ -1, 0 }, .{ 1, 0 }, .{ 0, -1 }, .{ 0, 1 } }) |d| {
        if (!contains(rings, lonLat(.{ p[0] + d[0] * room, p[1] + d[1] * room }))) return false;
    }
    return true;
}

/// Even-odd, with the holes. An area can go on past 180 degrees, and the point can be
/// in another turn of the world.
fn contains(rings: anytype, p: [2]i64) bool {
    const TURN = 3_600_000_000;
    for ([_]i64{ 0, TURN, -TURN }) |turn| {
        var in = false;
        for (rings) |ring| {
            var last = ring[ring.len - 1];
            for (ring) |next| {
                defer last = next;
                const a = xy(last);
                const b = xy(next);
                if ((a[1] > p[1]) == (b[1] > p[1])) continue;
                const along = @as(f64, @floatFromInt(p[1] - a[1])) / @as(f64, @floatFromInt(b[1] - a[1]));
                const x = @as(f64, @floatFromInt(a[0])) + along * @as(f64, @floatFromInt(b[0] - a[0]));
                if (@as(f64, @floatFromInt(p[0] + turn)) < x) in = !in;
            }
        }
        if (in) return true;
    }
    return false;
}

fn xy(p: anytype) [2]i64 {
    return if (@TypeOf(p) == s57.LonLat) .{ p.lon_e7, p.lat_e7 } else .{ p[0], p[1] };
}

const Everywhere = struct {
    pub fn shows(_: @This(), _: i64, _: i64) bool {
        return true;
    }
};
/// The ground of a chart that is alone in the picture.
pub const everywhere = Everywhere{};

const testing = std.testing;

/// A ground of 1 by 1 degree at 10 E, 50 N, with a hole in its north-east quarter.
const test_area = [_]AreaSign{.{ .object = 7, .at = .{ 105_000_000, 505_000_000 }, .rings = &.{
    &.{ .{ 100_000_000, 500_000_000 }, .{ 110_000_000, 500_000_000 }, .{ 110_000_000, 510_000_000 }, .{ 100_000_000, 510_000_000 }, .{ 100_000_000, 500_000_000 } },
    &.{ .{ 106_000_000, 506_000_000 }, .{ 109_000_000, 506_000_000 }, .{ 109_000_000, 509_000_000 }, .{ 106_000_000, 509_000_000 }, .{ 106_000_000, 506_000_000 } },
} }};

fn testView(lon: f64, lat: f64, turn: f64) View {
    return .of(lon, lat, 800, 600, turn, 12, 512);
}

test "each corner of an area that is larger than the view has a sign in the area" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const areas = try Area.list(a, &test_area);
    for ([_][2]f64{ .{ 10, 50 }, .{ 11, 50 }, .{ 10, 51 }, .{ 11, 51 }, .{ 10.5, 50.2 } }) |c| for ([_]f64{ 0, 0.7, -2 }) |turn| {
        const v = testView(c[0], c[1], turn);
        const got = try find(a, v, areas, &.{}, everywhere, null, 0);
        try testing.expectEqual(1, got.len);
        try testing.expect(v.has(got[0].to, 0));
        try testing.expect(contains(test_area[0].rings, .{ got[0].at.lon_e7, got[0].at.lat_e7 }));
        try testing.expect(contains(got[0].part, .{ got[0].at.lon_e7, got[0].at.lat_e7 }));
    };
    // With the sign of the tile in the view, and in a hole or beside the area, none.
    for ([_][2]f64{ .{ 10.5, 50.5 }, .{ 10.75, 50.75 }, .{ 12, 50.5 } }) |c| {
        try testing.expectEqual(0, (try find(a, testView(c[0], c[1], 0), areas, &.{}, everywhere, null, 0)).len);
    }
}

test "in a pan across an area each view has one sign, and it stays while its place is in the view" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const areas = try Area.list(a, &test_area);
    const at = worldOf(test_area[0].at);
    var memory = Last{ .gpa = testing.allocator };
    defer memory.deinit();
    // The views go over seven widths of a view, there and back.
    for ([_]?*Last{ null, &memory }, [_]usize{ 24, 0 }) |last, most| {
        var before: ?[2]f64 = null;
        var jumps: usize = 0;
        for (0..800) |i| {
            const step: f64 = @floatFromInt(if (i < 400) i else 799 - i);
            const v = testView(10.03 + 0.94 * step / 400, 50.45, 0);
            const got = try find(a, v, areas, &.{}, everywhere, last, 0);
            if (last) |l| l.end();
            try testing.expectEqual(@as(usize, if (v.has(at, 0)) 0 else 1), got.len);
            const now = if (got.len > 0) got[0].to else at;
            // The sign of the tile takes over when it comes in.
            if (before) |p| if (v.has(p, 0) and !std.meta.eql(p, now) and !std.meta.eql(now, at)) {
                jumps += 1;
            };
            before = now;
        }
        errdefer std.debug.print("{d} jumps\n", .{jumps});
        try testing.expect(jumps <= most);
    }
}

test "zones that are all larger than the view have their signs apart" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var signs: [4]AreaSign = @splat(test_area[0]);
    for (&signs, 0..) |*s, i| s.object = @intCast(i);
    const areas = try Area.list(a, &signs);
    var close: usize = 0;
    for (0..100) |i| {
        const v = testView(10.1 + 0.002 * @as(f64, @floatFromInt(i)), 50.2, 0);
        const got = try find(a, v, areas, &.{}, everywhere, null, 0);
        try testing.expectEqual(4, got.len);
        for (got, 0..) |p, k| for (got[0..k]) |q| {
            if (std.math.hypot(p.to[0] - q.to[0], p.to[1] - q.to[1]) < 40 * v.px) close += 1;
        };
    }
    // Two places by chance can be near each other, but seldom.
    errdefer std.debug.print("{d} of 600 pairs\n", .{close});
    try testing.expect(close <= 30);
}

test "a sign that the compositor moved has its own part, and hidden ground has none" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const areas = try Area.list(a, &test_area);
    // The west half of the area is seen.
    const west: []const []const s57.LonLat = &.{&.{ .{ .lon_e7 = 100_000_000, .lat_e7 = 500_000_000 }, .{ .lon_e7 = 105_000_000, .lat_e7 = 500_000_000 }, .{ .lon_e7 = 105_000_000, .lat_e7 = 510_000_000 }, .{ .lon_e7 = 100_000_000, .lat_e7 = 510_000_000 }, .{ .lon_e7 = 100_000_000, .lat_e7 = 500_000_000 } }};
    const from = worldOf(test_area[0].at);
    const moves = [_]Move{.{ .object = 7, .from = from, .to = worldOf(.{ 102_500_000, 505_000_000 }), .part = west, .at = .{ .lon_e7 = 102_500_000, .lat_e7 = 505_000_000 } }};
    const got = try find(a, testView(10, 50, 0), areas, &moves, everywhere, null, 0);
    try testing.expectEqual(1, got.len);
    try testing.expect(contains(west, .{ got[0].at.lon_e7, got[0].at.lat_e7 }));
    try testing.expectEqual(0, (try find(a, testView(11, 50, 0), areas, &moves, everywhere, null, 0)).len);
    const Hidden = struct {
        pub fn shows(_: @This(), _: i64, _: i64) bool {
            return false;
        }
    };
    try testing.expectEqual(0, (try find(a, testView(10, 50, 0), areas, &.{}, Hidden{}, null, 0)).len);
}

test "an area over the 180th meridian has a sign on each side of it" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const signs = [_]AreaSign{.{ .object = 1, .at = .{ 1_800_000_000, 5_000_000 }, .rings = &.{&.{ .{ 1_790_000_000, 0 }, .{ 1_810_000_000, 0 }, .{ 1_810_000_000, 10_000_000 }, .{ 1_790_000_000, 10_000_000 }, .{ 1_790_000_000, 0 } }} }};
    const areas = try Area.list(a, &signs);
    for ([_]f64{ 179, -179, 181 }) |lon| {
        const v = testView(lon, 0.9, 0);
        const got = try find(a, v, areas, &.{}, everywhere, null, 0);
        try testing.expectEqual(1, got.len);
        try testing.expect(v.has(got[0].to, 0));
    }
}
