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
//!
//! S-52 draws many signs beside their pivot, up to 68 px, so that the signs of one area
//! are not on each other. So the box of the sign decides, and not the pivot: it is in
//! the view, in the area (S-52 PresLib 8.5.1), and clear of the other signs.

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

/// The least distance in px between two signs. A sign goes nearer only when its part has
/// no other place.
const APART_PX: f64 = 60;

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
    /// The size of a mm of a sign.
    mm: f64,
    /// A place that new signs keep clear of, such as the own ship.
    clear: ?Clear = null,

    pub const Clear = struct { at: [2]f64, room: f64 };

    /// `level` is the zoom of the tiles, and `tile_px` the size at which they are
    /// drawn. `scale` is the size of the signs, 1 for that of S-52.
    pub fn of(lon: f64, lat: f64, w: u32, h: u32, turn: f64, level: u8, tile_px: f64, scale: f64) View {
        const px = 1 / (tile_px * @as(f64, @floatFromInt(@as(u64, 1) << @intCast(level))));
        return .{
            .center = tile.lonLatToWorld(lon, lat),
            .half = .{ @as(f64, @floatFromInt(w)) / 2 * px, @as(f64, @floatFromInt(h)) / 2 * px },
            .turn = turn,
            .px = px,
            .mm = px * coverage.sign_fit.PX_PER_MM * scale,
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

    /// The middle of the box of a sign with its pivot at `p`.
    fn middle(v: View, p: [2]f64, m: Mark) [2]f64 {
        const c = if (m.turns) 1 else @cos(v.turn);
        const s = if (m.turns) 0 else @sin(v.turn);
        const x = m.offset[0] * v.mm;
        const y = m.offset[1] * v.mm;
        return .{ p[0] + x * c + y * s, p[1] - x * s + y * c };
    }

    /// Half of the box around the turned view.
    pub fn reach(v: View) [2]f64 {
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

/// A sign or a text of an area. S-52 has signs with their box beside the pivot, so that
/// the signs of one area are not on each other.
pub const Mark = struct {
    /// The middle of the box from the pivot, in mm, y down.
    offset: [2]f64 = .{ 0, 0 },
    /// True when the sign turns with the chart.
    turns: bool = false,
};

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

/// The ground of one chart (M_COVR). A chart with none has all of it.
pub const Covered = struct {
    rings: []const []const []const s57.LonLat,

    pub fn shows(c: Covered, lon_e7: i64, lat_e7: i64) bool {
        for (c.rings) |rings| if (contains(rings, .{ lon_e7, lat_e7 })) return true;
        return c.rings.len == 0;
    }
};

/// The places of the signs that a view has already, from each of its charts.
pub const Taken = std.ArrayList([2]f64);

/// The areas with no sign in the view, each with a place for one. `moves` are the
/// signs of this chart that the compositor moved. `ground.shows(lon_e7, lat_e7)` says
/// whether the picture has this chart at a point. `source.marks(object, from)` gives the
/// signs and texts of an object that the tiles have at `from`. `last` has the places of
/// the last view, or is null for one picture.
pub fn find(a: std.mem.Allocator, view: View, areas: []const Area, moves: []const Move, ground: anytype, source: anytype, last: ?*Last, chart: u32, taken: *Taken) ![]const Move {
    // Each part of an area that the view meets.
    const Part = struct { area: *const Area, move: ?u32, from: [2]f64, to: [2]f64, box: [4]f64, turn: f64, marks: []const Mark };
    var parts = std.ArrayList(Part).empty;
    const reach = view.reach();
    for (areas) |*area| {
        const mid = (area.box[0] + area.box[2]) / 2;
        // The box, in the turn of the world that is nearest to the view.
        const turn = near(mid - view.center[0]) - (mid - view.center[0]);
        const box = [4]f64{
            @max(area.box[0] + turn, view.center[0] - reach[0]), @max(area.box[1], view.center[1] - reach[1]),
            @min(area.box[2] + turn, view.center[0] + reach[0]), @min(area.box[3], view.center[1] + reach[1]),
        };
        if (box[0] > box[2] or box[1] > box[3]) continue;
        var part = Part{ .area = area, .move = null, .from = undefined, .to = undefined, .box = box, .turn = turn, .marks = undefined };
        for (moves, 0..) |m, i| {
            if (m.object != area.sign.object or m.gone) continue;
            part.move = @intCast(i);
            part.from = m.from;
            part.to = m.to;
            try parts.append(a, part);
        }
        if (part.move != null) continue;
        const at = worldOf(area.sign.at);
        part.from = .{ at[0] - @floor(at[0]), at[1] };
        part.to = part.from;
        try parts.append(a, part);
    }

    // The signs of the tiles that are in the view.
    var n: usize = 0;
    for (parts.items) |part| {
        var p = part;
        p.marks = try source.marks(a, part.area.sign.object, part.from);
        // The tiles have none, as for an object with only a border.
        if (p.marks.len == 0) continue;
        var seen = false;
        for (p.marks) |m| {
            const middle = view.middle(p.to, m);
            if (!view.has(middle, 0)) continue;
            seen = true;
            try taken.append(a, middle);
        }
        if (seen) continue;
        parts.items[n] = p;
        n += 1;
    }
    parts.shrinkRetainingCapacity(n);

    // Those of the last view that stay, and then the new ones.
    var tmp = std.heap.ArenaAllocator.init(a);
    defer tmp.deinit();
    var out = std.ArrayList(Move).empty;
    for ([_]bool{ true, false }) |old| for (parts.items) |*p| {
        if (p.marks.len == 0) continue;
        const key = Last.Key{ .chart = chart, .object = p.area.sign.object, .part = p.move orelse std.math.maxInt(u32) };
        const to: [2]f64 = to: {
            if (old) break :to if (p.move) |i| kept(view, moves[i].part, p.marks, ground, last, key) else kept(view, p.area.sign.rings, p.marks, ground, last, key);
            defer _ = tmp.reset(.retain_capacity);
            break :to if (p.move) |i|
                place(view, p.box, try runsOf(tmp.allocator(), moves[i].part), p.marks, p.to, ground, key.object, taken.items)
            else
                place(view, p.box, try runsOf(tmp.allocator(), p.area.sign.rings), p.marks, p.to, ground, key.object, taken.items);
        } orelse continue;
        for (p.marks) |m| try taken.append(a, view.middle(to, m));
        if (last) |l| try l.next.put(l.gpa, key, to);
        const rings = if (p.move) |i| moves[i].part else try ringsOf(a, p.area.sign.rings);
        var m = put(p.from, to, p.turn, key.object, rings);
        // `isGood` looked at each sign for this view.
        m.fits = true;
        try out.append(a, m);
        p.marks = &.{};
    };
    return out.items;
}

fn ringsOf(a: std.mem.Allocator, rings: []const []const [2]i32) ![]const []const s57.LonLat {
    const part = try a.alloc([]const s57.LonLat, rings.len);
    for (rings, part) |ring, *q| {
        const points = try a.alloc(s57.LonLat, ring.len);
        for (ring, points) |p, *n| n.* = .{ .lon_e7 = p[0], .lat_e7 = p[1] };
        q.* = points;
    }
    return part;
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

/// The place of the last view while the signs there are in this one.
fn kept(view: View, rings: anytype, marks: []const Mark, ground: anytype, last: ?*Last, key: Last.Key) ?[2]f64 {
    const l = last orelse return null;
    const at = l.places.get(key) orelse return null;
    return if (isGood(view, rings, marks, at, ground, 0, &.{}, 0)) at else null;
}

// Order by the original four requirements, then grid level, distance and
// iteration order. Once a coarser level has a candidate for a requirement,
// no finer point meeting only that requirement can win.
const no_fit: u8 = 4;
const tight: u8 = 1;
const crowded: u8 = 2;

// Setting tight relaxes the margin. Setting crowded relaxes the minimum
// distance. Their sum gives the original order of the four search passes.
fn placementRank(row: *const Row, view: View, rings: anytype, marks: []const Mark, p: [2]f64, ground: anytype, room: f64, taken: []const [2]f64, apart: f64, limit: u8) u8 {
    const e7 = [2]i64{ lonLat(.{ p[0], 0 })[0], row.y };
    if (!row.has(rings, e7[0]) or !ground.shows(e7[0], e7[1])) return no_fit;
    if (!view.has(p, 0)) return no_fit;
    var rank: u8 = 0;
    for (marks) |m| {
        const center = view.middle(p, m);
        if (view.clear) |c| if (std.math.hypot(near(center[0] - c.at[0]), center[1] - c.at[1]) < c.room) return no_fit;
        if (!view.has(center, 0)) return no_fit;
        if ((rank & tight) == 0 and !view.has(center, room)) rank |= tight;
        if (rank >= limit) return no_fit;
    }

    for (marks) |m| {
        const center = view.middle(p, m);
        const at = lonLat(center);
        if (at[0] != e7[0] or at[1] != e7[1]) {
            if (!contains(rings, at) or !ground.shows(at[0], at[1])) return no_fit;
        }
        if ((rank & crowded) == 0 and !isApart(center, taken, apart)) {
            rank |= crowded;
            if (rank >= limit) return no_fit;
        }
        if ((rank & tight) == 0 and room != 0) {
            for ([_][2]f64{ .{ -1, 0 }, .{ 1, 0 }, .{ 0, -1 }, .{ 0, 1 } }) |d| {
                if (!contains(rings, lonLat(.{ center[0] + d[0] * room, center[1] + d[1] * room }))) {
                    rank |= tight;
                    if (rank >= limit) return no_fit;
                    break;
                }
            }
        }
    }
    return rank;
}

fn place(view: View, box: [4]f64, rings: anytype, marks: []const Mark, old: [2]f64, ground: anytype, object: u32, taken: []const [2]f64) ?[2]f64 {
    const start = startOf(object);
    const widest = @max(view.half[0], view.half[1]) * 2;
    const least = @min(view.half[0], view.half[1]);
    const room = @min(ROOM_PX * view.px, least / 3);
    const apart = @min(APART_PX * view.px, least / 2);
    const first = @exp2(@ceil(@log2(widest)));
    var step = first;
    var best: ?[2]f64 = null;
    var limit: u8 = no_fit;
    while (step >= FINEST_PX * view.px) : (step /= 2) {
        var rank = limit;
        var nearest = std.math.inf(f64);
        var j = @ceil((box[1] - start[1]) / step);
        while (start[1] + j * step <= box[3]) : (j += 1) {
            var row = Row{ .y = lonLat(.{ 0, start[1] + j * step })[1] };
            rings.walk(row.y, &row);
            if (row.len == 0) continue;
            // Halving the step repeats exactly the even/even points.
            const repeat_row = step != first and @trunc(j * 0.5) == j * 0.5;
            var i = @ceil((box[0] - start[0]) / step);
            while (start[0] + i * step <= box[2]) : (i += 1) {
                if (repeat_row and @trunc(i * 0.5) == i * 0.5) continue;
                const p = [2]f64{ start[0] + i * step, start[1] + j * step };
                const far = std.math.hypot(near(p[0] - old[0]), p[1] - old[1]);
                // Only a closer point can tie this level's best preference.
                // A coarser level wins a tie regardless of distance.
                const bound = @min(limit, rank + @as(u8, @intFromBool(far < nearest)));
                if (bound == 0) continue;
                const preference = placementRank(&row, view, rings, marks, p, ground, room, taken, apart, bound);
                if (preference >= bound) continue;
                rank = preference;
                nearest = far;
                best = p;
            }
        }
        if (rank == 0) return best;
        limit = rank;
    }
    return best;
}

/// True when each sign of a pivot at `p` is in the view and in the area. The pivot is
/// there too, as a tap on it finds the area.
fn isGood(view: View, area: anytype, marks: []const Mark, p: [2]f64, ground: anytype, room: f64, taken: []const [2]f64, apart: f64) bool {
    if (!view.has(p, 0)) return false;
    for (marks) |m| {
        const middle = view.middle(p, m);
        if (view.clear) |c| if (std.math.hypot(near(middle[0] - c.at[0]), middle[1] - c.at[1]) < c.room) return false;
        if (!view.has(middle, room) or !isApart(middle, taken, apart)) return false;
    }
    const e7 = lonLat(p);
    if (!contains(area, e7) or !ground.shows(e7[0], e7[1])) return false;
    for (marks) |m| {
        const middle = view.middle(p, m);
        const at = lonLat(middle);
        if (!inside(area, middle, room) or !ground.shows(at[0], at[1])) return false;
    }
    return true;
}

fn isApart(p: [2]f64, taken: []const [2]f64, least: f64) bool {
    if (least == 0) return true;
    for (taken) |t| {
        // Most signs are far away on one axis alone, and `hypot` is slow.
        const y = p[1] - t[1];
        if (@abs(y) >= least) continue;
        const x = near(p[0] - t[0]);
        if (@abs(x) < least and std.math.hypot(x, y) < least) return false;
    }
    return true;
}

/// True when the point and the points `room` around it are in the area.
fn inside(area: anytype, p: [2]f64, room: f64) bool {
    if (!contains(area, lonLat(p))) return false;
    if (room == 0) return true;
    for ([_][2]f64{ .{ -1, 0 }, .{ 1, 0 }, .{ 0, -1 }, .{ 0, 1 } }) |d| {
        if (!contains(area, lonLat(.{ p[0] + d[0] * room, p[1] + d[1] * room }))) return false;
    }
    return true;
}

/// Even-odd, with the holes. An area can go on past 180 degrees, and the point can be
/// in another turn of the world. `area` is the rings of an area, or its `runsOf`.
pub fn contains(area: anytype, p: [2]i64) bool {
    if (comptime @typeInfo(@TypeOf(area)) == .@"struct") return area.testPoint(p);
    var in = Turns{ .p = p };
    for (area) |points| {
        if (points.len < 3) continue;
        crossRun(&in, points[points.len - 1], points);
    }
    return in.odd != 0;
}

inline fn crossRun(in: anytype, before: anytype, points: anytype) void {
    var last = before;
    for (points) |next| {
        in.cross(xy(last), xy(next));
        last = next;
    }
}

/// Eight latitude ranges in one 64-byte line. The first edge of each
/// run starts at the preceding vertex, including the closing edge.
const Bounds = struct {
    south: [8]i32 align(64),
    north: [8]i32 align(32),

    comptime {
        std.debug.assert(@sizeOf(@This()) == 64 and @alignOf(@This()) == 64);
    }

    inline fn mask(b: *const Bounds, y: i32) u8 {
        // south <= north, so the comparisons differ just on [south, north).
        const v: @Vector(4, i32) = @splat(y);
        var result: u8 = 0;
        inline for (.{ 0, 4 }) |first| {
            const lo: @Vector(4, i32) = b.south[first..][0..4].*;
            const hi: @Vector(4, i32) = b.north[first..][0..4].*;
            const active = @as(u4, @bitCast(v < lo)) ^ @as(u4, @bitCast(v < hi));
            result |= @as(u8, active) << first;
        }
        return result;
    }
};

fn Runs(comptime Point: type) type {
    return struct {
        const Run = struct { before: Point, points: []const Point };
        bounds: []const Bounds,
        runs: []const Run,

        fn testPoint(self: @This(), p: [2]i64) bool {
            var in = Turns{ .p = p };
            self.walk(p[1], &in);
            return in.odd != 0;
        }

        fn walk(self: @This(), lat: i64, target: anytype) void {
            if (lat < std.math.minInt(i32) or lat >= std.math.maxInt(i32)) return;
            const y: i32 = @intCast(lat);
            for (self.bounds, 0..) |*b, i| {
                var bits = b.mask(y);
                while (bits != 0) : (bits &= bits - 1) {
                    const seg = self.runs[i * 8 + @ctz(bits)];
                    crossRun(target, seg.before, seg.points);
                }
            }
        }
    };
}

/// Keep a single allocation. Queries touch the points and slices only on a hit.
fn runsOf(a: std.mem.Allocator, rings: anytype) !Runs(std.meta.Elem(std.meta.Elem(@TypeOf(rings)))) {
    const Table = Runs(std.meta.Elem(std.meta.Elem(@TypeOf(rings))));
    const length = 32;
    var n: usize = 0;
    for (rings) |ring| {
        if (ring.len >= 3) n += 1 + (ring.len - 1) / length;
    }
    if (n == 0) return .{ .bounds = &.{}, .runs = &.{} };
    const index_bytes = @sizeOf(Bounds) * ((n + 7) / 8);
    const storage = try a.alignedAlloc(u8, .of(Bounds), index_bytes + @sizeOf(Table.Run) * n);
    const bounds = std.mem.bytesAsSlice(Bounds, storage[0..index_bytes]);
    const tail_bytes: []align(@alignOf(Table.Run)) u8 = @alignCast(storage[index_bytes..]);
    const runs = std.mem.bytesAsSlice(Table.Run, tail_bytes);
    var used: usize = 0;
    for (rings) |ring| {
        if (ring.len < 3) continue;
        var before = ring[ring.len - 1];
        var left = ring;
        while (left.len > 0) {
            const points = left[0..@min(length, left.len)];
            left = left[points.len..];
            var south = xy(before)[1];
            var north = south;
            for (points) |p| {
                south = @min(south, xy(p)[1]);
                north = @max(north, xy(p)[1]);
            }
            if (south < north) {
                runs[used] = .{ .before = before, .points = points };
                const b = &bounds[used / 8];
                b.south[used % 8] = @intCast(south);
                b.north[used % 8] = @intCast(north);
                used += 1;
            }
            before = points[points.len - 1];
        }
    }
    if (used % 8 != 0) {
        const tail = &bounds[used / 8];
        @memset(tail.south[used % 8 ..], 0);
        @memset(tail.north[used % 8 ..], 0);
    }
    return .{ .bounds = bounds[0 .. (used + 7) / 8], .runs = runs[0..used] };
}

/// A row of the search grid shares an exact projected latitude.
/// Cache its intersections only for this row. Dense borders use the
/// ordinary point check once the local array fills.
const Row = struct {
    y: i64,
    xs: [64]f64 = undefined,
    len: usize = 0,

    inline fn cross(row: *Row, a: [2]i64, b: [2]i64) void {
        if (row.len > row.xs.len) return;
        const x = crossing(row.y, a, b) orelse return;
        if (row.len < row.xs.len) row.xs[row.len] = x;
        row.len += 1;
    }

    inline fn has(row: *const Row, area: anytype, x: i64) bool {
        if (row.len > row.xs.len) return contains(area, .{ x, row.y });
        var in = Turns{ .p = .{ x, row.y } };
        for (row.xs[0..row.len]) |at| in.toggle(at);
        return in.odd != 0;
    }
};

inline fn crossing(y: i64, a: [2]i64, b: [2]i64) ?f64 {
    if ((a[1] > y) == (b[1] > y)) return null;
    const along = @as(f64, @floatFromInt(y - a[1])) / @as(f64, @floatFromInt(b[1] - a[1]));
    return @as(f64, @floatFromInt(a[0])) + along * @as(f64, @floatFromInt(b[0] - a[0]));
}

/// The edges east of a point, in each of its three turns of the world.
const Turns = struct {
    p: [2]i64,
    /// A bit for each turn with an odd number of edges.
    odd: u3 = 0,

    inline fn cross(t: *Turns, a: [2]i64, b: [2]i64) void {
        t.toggle(crossing(t.p[1], a, b) orelse return);
    }

    inline fn toggle(t: *Turns, x: f64) void {
        const p = t.p;
        for ([_]i64{ 0, 3_600_000_000, -3_600_000_000 }, 0..) |turn, i| {
            t.odd ^= @as(u3, @intFromBool(@as(f64, @floatFromInt(p[0] + turn)) < x)) << @intCast(i);
        }
    }
};

fn xy(p: anytype) [2]i64 {
    return if (@TypeOf(p) == s57.LonLat) .{ p.lon_e7, p.lat_e7 } else .{ p[0], p[1] };
}

const testing = std.testing;

test "the runs of an area say the same as the rings, also over the 180th meridian" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var prng = std.Random.DefaultPrng.init(373);
    const r = prng.random();
    var inside_count: usize = 0;
    for (0..60) |round| {
        const lon: f64 = if (round % 3 == 0) 180 else if (round % 3 == 1) -179.9 else 10;
        const view = View.of(lon, 50, 800, 600, if (round % 2 == 0) 0 else 0.7, 12, 512, 1);
        const reach = view.reach();
        const middle = lonLat(view.center);
        const corner = lonLat(.{ view.center[0] + reach[0], view.center[1] - reach[1] });
        const half = [2]f64{ @floatFromInt(corner[0] - middle[0]), @floatFromInt(corner[1] - middle[1]) };
        // A ring around the view, with many or few points, some of them on one latitude,
        // and a hole.
        const rings = try a.alloc([]const [2]i32, 3);
        for (rings, [_]f64{ 1.4, 0.5, 0.1 }, [_]usize{ if (round % 2 == 0) 3000 else 5, 40, 2 }) |*ring, size, n| {
            const points = try a.alloc([2]i32, n);
            for (points, 0..) |*q, i| {
                const angle = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n)) * std.math.tau;
                const far = size * (0.6 + 0.8 * r.float(f64));
                q.* = .{ @intFromFloat(@as(f64, @floatFromInt(@mod(middle[0], 3_600_000_000))) - @as(f64, if (lon < 0) 3.6e9 else 0) + far * half[0] * @cos(angle)), @intFromFloat(@as(f64, @floatFromInt(middle[1])) + far * half[1] * @sin(angle)) };
                if (i % 7 == 1) q[1] = points[i - 1][1];
            }
            ring.* = points;
        }
        const runs = try runsOf(a, rings);
        for (0..400) |i| {
            var p = view.at(r.float(f64), r.float(f64));
            // The latitude of a point of the ring, and of one where two runs meet.
            if (i % 4 == 0) p[1] = rings[0][i % rings[0].len][1];
            if (i % 4 == 1) p[1] = rings[0][(i / 4 * 32 + 31) % rings[0].len][1];
            const in = contains(rings, p);
            inside_count += @intFromBool(in);
            try testing.expectEqual(in, contains(runs, p));
        }
    }
    try testing.expect(inside_count > 4000 and inside_count < 23000);
}

test "a place is apart from each sign by its true distance" {
    var prng = std.Random.DefaultPrng.init(60);
    const r = prng.random();
    for (0..2000) |_| {
        const p = [2]f64{ r.float(f64), r.float(f64) };
        const t = [2]f64{ @mod(p[0] + r.float(f64) * 0.02 - 0.01, 1), p[1] + r.float(f64) * 0.02 - 0.01 };
        const far = std.math.hypot(near(p[0] - t[0]), p[1] - t[1]);
        for ([_]f64{ 0, 0.005, 0.01, far }) |least| try testing.expectEqual(far >= least, isApart(p, &.{t}, least));
    }
}

const Everywhere = struct {
    pub fn shows(_: @This(), _: i64, _: i64) bool {
        return true;
    }
};
/// The ground of a chart that is alone in the picture.
const everywhere = Everywhere{};

/// Each area has these signs.
const Marks = struct {
    list: []const Mark,
    fn marks(m: Marks, _: std.mem.Allocator, _: u32, _: [2]f64) ![]const Mark {
        return m.list;
    }
};

fn findOne(a: std.mem.Allocator, view: View, areas: []const Area, moves: []const Move, ground: anytype, last: ?*Last, chart: u32) ![]const Move {
    var taken = Taken.empty;
    return find(a, view, areas, moves, ground, Marks{ .list = &.{.{}} }, last, chart, &taken);
}

/// A ground of 1 by 1 degree at 10 E, 50 N, with a hole in its north-east quarter.
const test_area = [_]AreaSign{.{ .object = 7, .at = .{ 105_000_000, 505_000_000 }, .rings = &.{
    &.{ .{ 100_000_000, 500_000_000 }, .{ 110_000_000, 500_000_000 }, .{ 110_000_000, 510_000_000 }, .{ 100_000_000, 510_000_000 }, .{ 100_000_000, 500_000_000 } },
    &.{ .{ 106_000_000, 506_000_000 }, .{ 109_000_000, 506_000_000 }, .{ 109_000_000, 509_000_000 }, .{ 106_000_000, 509_000_000 }, .{ 106_000_000, 506_000_000 } },
} }};

fn testView(lon: f64, lat: f64, turn: f64) View {
    return .of(lon, lat, 800, 600, turn, 12, 512, 1);
}

test "each corner of an area that is larger than the view has a sign in the area" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const areas = try Area.list(a, &test_area);
    for ([_][2]f64{ .{ 10, 50 }, .{ 11, 50 }, .{ 10, 51 }, .{ 11, 51 }, .{ 10.5, 50.2 } }) |c| for ([_]f64{ 0, 0.7, -2 }) |turn| {
        const v = testView(c[0], c[1], turn);
        const got = try findOne(a, v, areas, &.{}, everywhere, null, 0);
        try testing.expectEqual(1, got.len);
        try testing.expect(v.has(got[0].to, 0));
        try testing.expect(contains(test_area[0].rings, .{ got[0].at.lon_e7, got[0].at.lat_e7 }));
        try testing.expect(contains(got[0].part, .{ got[0].at.lon_e7, got[0].at.lat_e7 }));
    };
    // With the sign of the tile in the view, and in a hole or beside the area, none.
    for ([_][2]f64{ .{ 10.5, 50.5 }, .{ 10.75, 50.75 }, .{ 12, 50.5 } }) |c| {
        try testing.expectEqual(0, (try findOne(a, testView(c[0], c[1], 0), areas, &.{}, everywhere, null, 0)).len);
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
            const got = try findOne(a, v, areas, &.{}, everywhere, last, 0);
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
    for (0..100) |i| {
        const v = testView(10.1 + 0.002 * @as(f64, @floatFromInt(i)), 50.2, 0);
        const got = try findOne(a, v, areas, &.{}, everywhere, null, 0);
        try testing.expectEqual(4, got.len);
        for (got, 0..) |p, k| for (got[0..k]) |q| {
            try testing.expect(std.math.hypot(p.to[0] - q.to[0], p.to[1] - q.to[1]) >= APART_PX * v.px);
        };
    }
}

test "a sign that stands beside its pivot is in the view and in the area with its box" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const areas = try Area.list(a, &test_area);
    const source = Marks{ .list = &.{ .{}, .{ .offset = coverage.sign_fit.middleOf("INFARE51", 0) } } };
    for ([_][2]f64{ .{ 10, 50 }, .{ 11, 50 }, .{ 11, 51 }, .{ 10.5, 50.2 } }) |c| for ([_]f64{ 0, 0.7, -2 }) |turn| {
        const v = testView(c[0], c[1], turn);
        var taken = Taken.empty;
        const got = try find(a, v, areas, &.{}, everywhere, source, null, 0, &taken);
        try testing.expectEqual(1, got.len);
        try testing.expect(got[0].fits);
        // 17.98 mm to the right on the screen.
        const middle = v.middle(got[0].to, source.list[1]);
        try testing.expectApproxEqAbs(18.04 * v.mm, std.math.hypot(middle[0] - got[0].to[0], middle[1] - got[0].to[1]), 0.01 * v.mm);
        try testing.expect(v.has(middle, 0) and contains(test_area[0].rings, lonLat(middle)));
    };
    // The pivot of the tile is in the view, and its only sign is not.
    const at = worldOf(test_area[0].at);
    var v = testView(10.5, 50.5, 0);
    v.center = .{ at[0] - v.half[0] + 10 * v.px, at[1] };
    var taken = Taken.empty;
    try testing.expectEqual(1, (try find(a, v, areas, &.{}, everywhere, Marks{ .list = source.list[1..] }, null, 0, &taken)).len);
    // An object with no sign in the tiles gets none.
    try testing.expectEqual(0, (try find(a, v, areas, &.{}, everywhere, Marks{ .list = &.{} }, null, 0, &taken)).len);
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
    const got = try findOne(a, testView(10, 50, 0), areas, &moves, everywhere, null, 0);
    try testing.expectEqual(1, got.len);
    try testing.expect(contains(west, .{ got[0].at.lon_e7, got[0].at.lat_e7 }));
    try testing.expectEqual(0, (try findOne(a, testView(11, 50, 0), areas, &moves, everywhere, null, 0)).len);
    const Hidden = struct {
        pub fn shows(_: @This(), _: i64, _: i64) bool {
            return false;
        }
    };
    try testing.expectEqual(0, (try findOne(a, testView(10, 50, 0), areas, &.{}, Hidden{}, null, 0)).len);
}

test "an area over the 180th meridian has a sign on each side of it" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const signs = [_]AreaSign{.{ .object = 1, .at = .{ 1_800_000_000, 5_000_000 }, .rings = &.{&.{ .{ 1_790_000_000, 0 }, .{ 1_810_000_000, 0 }, .{ 1_810_000_000, 10_000_000 }, .{ 1_790_000_000, 10_000_000 }, .{ 1_790_000_000, 0 } }} }};
    const areas = try Area.list(a, &signs);
    for ([_]f64{ 179, -179, 181 }) |lon| {
        const v = testView(lon, 0.9, 0);
        const got = try findOne(a, v, areas, &.{}, everywhere, null, 0);
        try testing.expectEqual(1, got.len);
        try testing.expect(v.has(got[0].to, 0));
    }
}

// Sweep every mask and tail size. No ring math should execute for dummy lanes.
test "all latitude masks, including equal bounds" {
    for (0..256) |want| {
        var b: Bounds = undefined;
        for (0..8) |i| {
            const emit = want & (@as(usize, 1) << @intCast(i)) != 0;
            b.south[i] = if (emit) -3 else if (i % 2 == 0) -2 else -8;
            b.north[i] = if (emit) 0 else if (i % 2 == 0) 1 else -3;
        }
        try testing.expectEqual(@as(u8, @intCast(want)), b.mask(-3));
        try testing.expectEqual(@as(u8, 0), b.mask(1));
        try testing.expectEqual(@as(u8, 0), b.mask(-9));
        @memset(&b.south, 0);
        @memset(&b.north, 0);
        try testing.expectEqual(@as(u8, 0), b.mask(0));
    }
}
test "aligned bounds keep a tail, predecessor, flat run and both input types exact" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ll = std.math.minInt(i32);
    const hh = std.math.maxInt(i32);
    const edge = [_][2]i32{ .{ 0, ll }, .{ 3, ll }, .{ 3, hh }, .{ 0, hh } };
    const edgeSet = [_][]const [2]i32{&edge};
    const special = try runsOf(a, edgeSet[0..]);
    for ([_]i64{ ll - 1, ll, ll + 1, -1, 0, 1, hh - 1, hh, hh + 1 }) |y| {
        for ([_]i64{ -1, 0, 2, 3, 4, 3_600_000_002, -3_599_999_998 }) |x| {
            try testing.expectEqual(contains(edgeSet[0..], .{ x, y }), contains(special, .{ x, y }));
        }
    }
    for (0..18) |n| {
        const rings = try a.alloc([]const [2]i32, n + 3);
        const alt = try a.alloc([]const s57.LonLat, n + 3);
        for (rings, alt, 0..) |*r, *other, i| {
            const len = if (i < 3) i else if (i % 3 == 1) @as(usize, 65) else @as(usize, 4);
            const ring = try a.alloc([2]i32, len);
            const long = try a.alloc(s57.LonLat, len);
            const k: i32 = @intCast(i * 11);
            for (ring, long, 0..) |*p, *q, j| {
                const z = if (i % 2 == 0) len - 1 - j else j;
                p.* = .{ if (z == 0 or z == len - 1) -3 else 5, if (z < 2) k - 99 else k - 92 };
                q.* = .{ .lon_e7 = p[0], .lat_e7 = p[1] };
            }
            r.* = ring;
            other.* = long;
        }
        const t = try runsOf(a, rings);
        const u = try runsOf(a, alt);
        if (t.bounds.len != 0) try testing.expect(@intFromPtr(t.bounds.ptr) % 64 == 0);
        for (0..247) |j| {
            const y = @as(i64, @intCast(j)) - 99;
            for ([_]i64{ -4, -3, -2, 1, 4, 5, 6, 3600000000 }) |x| {
                const want = contains(rings, .{ x, y });
                try testing.expectEqual(want, contains(t, .{ x, y }));
                try testing.expectEqual(want, contains(u, .{ x, y }));
            }
        }
    }
}

test "equal places keep visit order, then an earlier grid wins the same preference" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    // Binary steps, well away from a seam. Each finer grid also visits
    // the two tied points of the coarser grid in the original search.
    var id: u32 = 0;
    while (id < 1024) : (id += 1) {
        const q = startOf(id);
        if (q[0] > 0.3 and q[0] < 0.4 and q[1] > 0.3 and q[1] < 0.4) break;
    }
    try testing.expect(id < 1024);
    const p = startOf(id);
    const d: f64 = 1.0 / 512.0;
    var v = View.of(0, 0, 512, 512, 0, 7, 512, 1);
    v.center = p;
    v.clear = .{ .at = p, .room = d / 8 };
    const ring = [_][2]i32{ .{ -1000000000, -100000000 }, .{ 0, -100000000 }, .{ 0, 800000000 }, .{ -1000000000, 800000000 } };
    const rings: []const []const [2]i32 = &.{&ring};
    const table = try runsOf(arena.allocator(), rings);
    for (0..2) |axis| {
        var bounds = [4]f64{ p[0], p[1], p[0], p[1] };
        bounds[axis] -= d;
        bounds[axis + 2] += d;
        var taken: [6][2]f64 = @splat(p);
        for ([_]f64{ d, d / 2, d / 4 }, 0..) |step, i| {
            taken[2 * i][axis] -= step;
            taken[2 * i + 1][axis] += step;
        }
        for ([_]usize{ 0, 2, 6 }, [_]usize{ 0, 2, 0 }) |n, want| {
            const got = place(v, bounds, table, &.{.{}}, p, everywhere, id, taken[0..n]) orelse return error.NoPlace;
            try testing.expectEqual(taken[want], got);
        }
    }
}

test "a hole beyond the first 64 crossings still changes the answer" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const outer = [_][2]i32{ .{ -100, -100 }, .{ 1000, -100 }, .{ 1000, 100 }, .{ -100, 100 } };
    var holes: [32][4][2]i32 = undefined;
    var rings: [33][]const [2]i32 = undefined;
    rings[0] = &outer;
    for (&holes, 0..) |*h, i| {
        const x: i32 = @intCast(i * 20);
        h.* = .{ .{ x, -5 }, .{ x, 5 }, .{ x + 10, 5 }, .{ x + 10, -5 } };
        rings[i + 1] = h;
    }
    const fast = try runsOf(arena.allocator(), rings[0..32]);
    const dense = try runsOf(arena.allocator(), rings[0..]);
    var line = Row{ .y = 0 };
    var crowded_line = Row{ .y = 0 };
    fast.walk(0, &line);
    dense.walk(0, &crowded_line);
    try testing.expectEqual(line.xs.len, line.len);
    try testing.expect(crowded_line.len > crowded_line.xs.len);
    try testing.expect(line.has(fast, 625));
    try testing.expect(!crowded_line.has(dense, 625));
    for (0..1110) |j| {
        for ([_]i64{ 0, 3600000000, -3600000000 }) |turn| {
            const x = @as(i64, @intCast(j)) - 105 + turn;
            try testing.expectEqual(contains(rings[0..32], .{ x, 0 }), line.has(fast, x));
            try testing.expectEqual(contains(rings[0..], .{ x, 0 }), crowded_line.has(dense, x));
        }
    }
}
