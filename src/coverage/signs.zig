//! The areas of a chart that have a sign or a text at their middle, in a block of
//! the archive. The metadata has the place of the block ("signs"), so that the open
//! of a library does not read the lists.
//!
//! A bake puts the sign of an area at one point, the middle of the area in that
//! chart. The compositor hides this point where a finer chart covers it, and the
//! rest of the area is then a border that does not say what it forbids. With this
//! list the compositor finds the middle of the part that is still seen
//! (compose/movesigns.zig).
//!
//! The shape is for that search only and is drawn nowhere. So it is simplified, to
//! `TOLERANCE_M` of the paper chart or to 1 part in `TOLERANCE_PART` of its size.

const std = @import("std");
const s57 = @import("s57");
const jsonlimit = s57.jsonlimit;

/// The simplification of a shape, in metres on the paper chart.
pub const TOLERANCE_M: f64 = 0.0005;

/// The same for a large area, as a part of its size: a sea area along a coast has
/// thousands of points, and its middle does not need them. The size is at most
/// `WIDTHS` times the mean width. So a long, bent band keeps its form, and its
/// middle stays inside of it.
pub const TOLERANCE_PART: f64 = 200;
const WIDTHS: f64 = 10;

/// One area. Each point is lon and lat in 1e-7 degrees.
pub const AreaSign = struct {
    /// The index of the object in its chart, as its signs in the tiles have it in
    /// "object".
    object: u32,
    /// The point of the sign in the tiles.
    at: [2]i32,
    /// The exterior ring and the holes, each closed. For a line, one list of places
    /// along the line where its number or name can be.
    rings: []const []const [2]i32,
    line: bool = false,
};

/// The metres of one unit of latitude.
const METRES: f64 = 1e-7 * 60 * 1852;

/// A shape for the list. Null when nothing is left of it, or when it goes the long
/// way around the world.
pub fn shape(a: std.mem.Allocator, parts: []const []const s57.LonLat, cscl: i32) !?[]const []const [2]i32 {
    var out = std.ArrayList([]const [2]i32).empty;
    const tol = TOLERANCE_M * @as(f64, @floatFromInt(@max(cscl, 1))) / METRES;
    var box = [4]i64{ std.math.maxInt(i64), std.math.maxInt(i64), std.math.minInt(i64), std.math.minInt(i64) };
    for (parts) |part| for (part) |p| {
        box[0] = @min(box[0], p.lon_e7);
        box[1] = @min(box[1], p.lat_e7);
        box[2] = @max(box[2], p.lon_e7);
        box[3] = @max(box[3], p.lat_e7);
    };
    if (box[0] > box[2]) return null;
    const mid = std.math.degreesToRadians(@as(f64, @floatFromInt(box[1] + box[3])) / 2 * 1e-7);
    const size = @min(
        @as(f64, @floatFromInt(box[2] - box[0])) * @cos(mid),
        @as(f64, @floatFromInt(box[3] - box[1])),
        WIDTHS * meanWidth(parts, @cos(mid)),
    );
    for (parts, 0..) |part, i| {
        const ring = try simplified(a, part, @max(tol, size / TOLERANCE_PART));
        if (ring.len < 4) {
            if (i == 0) return null; // the exterior
            continue;
        }
        var lo = ring[0][0];
        var hi = lo;
        for (ring) |p| {
            lo = @min(lo, p[0]);
            hi = @max(hi, p[0]);
        }
        if (@as(i64, hi) - lo > 1_800_000_000) return null;
        try out.append(a, ring);
    }
    return if (out.items.len == 0) null else out.items;
}

/// The width that a band of this area and this edge has, in units of latitude: two
/// times the area over the length of the edge. The first ring is the exterior, and
/// the others are holes, in any direction.
fn meanWidth(parts: []const []const s57.LonLat, kx: f64) f64 {
    var twice: f64 = 0;
    var around: f64 = 0;
    for (parts, 0..) |part, i| {
        var ring: f64 = 0;
        for (part, 0..) |p, k| {
            const q = part[if (k + 1 == part.len) 0 else k + 1];
            const u = [2]f64{ (toF(p.lon_e7) - toF(part[0].lon_e7)) * kx, toF(p.lat_e7) - toF(part[0].lat_e7) };
            const v = [2]f64{ (toF(q.lon_e7) - toF(part[0].lon_e7)) * kx, toF(q.lat_e7) - toF(part[0].lat_e7) };
            ring += u[0] * v[1] - u[1] * v[0];
            around += std.math.hypot(v[0] - u[0], v[1] - u[1]);
        }
        twice += if (i == 0) @abs(ring) else -@abs(ring);
    }
    return if (around > 0) @max(twice, 0) / around else 0;
}

/// Douglas-Peucker on a closed ring, with its first point and the point farthest
/// from it as the fixed ones.
fn simplified(a: std.mem.Allocator, part: []const s57.LonLat, tol: f64) ![]const [2]i32 {
    if (part.len < 4) return &.{};
    var pts = std.ArrayList([2]i32).empty;
    for (part) |p| try pts.append(a, .{ p.lon_e7, p.lat_e7 });
    if (!std.meta.eql(pts.items[0], pts.items[pts.items.len - 1])) try pts.append(a, pts.items[0]);
    const p = pts.items;
    const kx = @cos(std.math.degreesToRadians(@as(f64, @floatFromInt(p[0][1])) * 1e-7));
    var far: usize = 0;
    var far_d: f64 = -1;
    for (p, 0..) |q, i| {
        const d = std.math.hypot((toF(q[0]) - toF(p[0][0])) * kx, toF(q[1]) - toF(p[0][1]));
        if (d > far_d) {
            far = i;
            far_d = d;
        }
    }
    const keep = try a.alloc(bool, p.len);
    @memset(keep, false);
    keep[0] = true;
    keep[far] = true;
    keep[p.len - 1] = true;
    var todo = std.ArrayList([2]usize).empty;
    try todo.appendSlice(a, &.{ .{ 0, far }, .{ far, p.len - 1 } });
    while (todo.pop()) |span| {
        var worst: f64 = tol;
        var at: ?usize = null;
        for (span[0] + 1..@max(span[1], span[0] + 1)) |i| {
            const d = segmentDistance(p[i], p[span[0]], p[span[1]], kx);
            if (d > worst) {
                worst = d;
                at = i;
            }
        }
        if (at) |i| {
            keep[i] = true;
            try todo.appendSlice(a, &.{ .{ span[0], i }, .{ i, span[1] } });
        }
    }
    var out = std.ArrayList([2]i32).empty;
    for (p, keep) |q, k| if (k) try out.append(a, q);
    return out.items;
}

fn toF(v: i32) f64 {
    return @floatFromInt(v);
}

/// The distance of a point from a segment, in units of latitude.
fn segmentDistance(p: [2]i32, u: [2]i32, v: [2]i32, kx: f64) f64 {
    const dx = (toF(v[0]) - toF(u[0])) * kx;
    const dy = toF(v[1]) - toF(u[1]);
    const px = (toF(p[0]) - toF(u[0])) * kx;
    const py = toF(p[1]) - toF(u[1]);
    const len2 = dx * dx + dy * dy;
    const t = if (len2 > 0) std.math.clamp((px * dx + py * dy) / len2, 0, 1) else 0;
    return std.math.hypot(px - t * dx, py - t * dy);
}

/// The rings are in steps of 1e-6 degrees, 11 cm: far less than the tolerance.
const STEP = 10;

/// The first byte of a list. A list of another form is empty for this reader.
const FORM = 1;

/// The bytes of the list, before the compression of the archive. Each number is a
/// varint, and each point is the difference from the one before it. The last
/// point of a ring is the first one again, and it is left out.
pub fn encode(a: std.mem.Allocator, list: []const AreaSign) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(a);
    try out.append(a, FORM);
    try put(a, &out, @intCast(list.len));
    var last = [2]i32{ 0, 0 };
    for (list) |s| {
        try put(a, &out, s.object);
        for (0..2) |k| try put(a, &out, @as(i64, s.at[k]) - last[k]);
        last = s.at;
        try put(a, &out, if (s.line) -1 else @intCast(s.rings.len));
        var p = [2]i64{ @divFloor(s.at[0], STEP), @divFloor(s.at[1], STEP) };
        for (s.rings) |ring| {
            const n = if (s.line) ring.len else ring.len -| 1;
            try put(a, &out, @intCast(n));
            for (ring[0..n]) |q| for (0..2) |k| {
                const v = @divFloor(@as(i64, q[k]) + STEP / 2, STEP);
                try put(a, &out, v - p[k]);
                p[k] = v;
            };
        }
    }
    return out.toOwnedSlice(a);
}

fn put(a: std.mem.Allocator, out: *std.ArrayList(u8), v: i64) !void {
    var u: u64 = @bitCast((v << 1) ^ (v >> 63));
    while (u >= 0x80) : (u >>= 7) try out.append(a, @as(u8, @truncate(u)) | 0x80);
    try out.append(a, @truncate(u));
}

const Take = struct {
    bytes: []const u8,
    at: usize = 0,

    fn number(t: *Take) !i64 {
        var u: u64 = 0;
        for (0..10) |i| {
            if (t.at >= t.bytes.len) return error.BadList;
            const b = t.bytes[t.at];
            t.at += 1;
            u |= @as(u64, b & 0x7f) << @intCast(7 * i);
            if (b < 0x80) return @as(i64, @bitCast(u >> 1)) ^ -@as(i64, @intCast(u & 1));
        }
        return error.BadList;
    }
    /// A count of things that have `least` bytes or more each.
    fn count(t: *Take, least: usize) !usize {
        const n = std.math.cast(usize, try t.number()) orelse return error.BadList;
        return if (n > (t.bytes.len - t.at) / least) error.BadList else n;
    }
};

/// The list of `encode`, in `a`. The bytes can be of any origin.
pub fn decode(a: std.mem.Allocator, bytes: []const u8) error{ BadList, OutOfMemory }![]const AreaSign {
    if (bytes.len == 0 or bytes[0] != FORM) return error.BadList;
    var t = Take{ .bytes = bytes, .at = 1 };
    const list = try a.alloc(AreaSign, try t.count(4));
    var last = [2]i64{ 0, 0 };
    for (list) |*s| {
        const object = std.math.cast(u32, try t.number()) orelse return error.BadList;
        for (&last) |*v| v.* = std.math.add(i64, v.*, try t.number()) catch return error.BadList;
        const at = [2]i32{ try coordinate(last[0]), try coordinate(last[1]) };
        const line = t.at < bytes.len and bytes[t.at] == 1; // -1
        if (line) t.at += 1;
        const rings = try a.alloc([]const [2]i32, if (line) 1 else try t.count(1));
        var p = [2]i64{ @divFloor(last[0], STEP), @divFloor(last[1], STEP) };
        for (rings) |*r| {
            const m = try t.count(2);
            if (m == 0) return error.BadList;
            const ring = try a.alloc([2]i32, if (line) m else m + 1);
            for (ring[0..m]) |*q| for (0..2) |k| {
                p[k] = std.math.add(i64, p[k], try t.number()) catch return error.BadList;
                q[k] = try coordinate(std.math.mul(i64, p[k], STEP) catch return error.BadList);
            };
            if (!line) ring[m] = ring[0];
            r.* = ring;
        }
        s.* = .{ .object = object, .at = at, .rings = rings, .line = line };
    }
    return list;
}

/// A chart over the 180th meridian goes on past 180 degrees (s57.Cell.unfold).
fn coordinate(v: i64) error{BadList}!i32 {
    return if (v < -1_800_000_000) error.BadList else std.math.cast(i32, v) orelse error.BadList;
}

const Envelope = struct { signs: ?[2]u64 = null };

/// The place and the length of the list in the data section of the archive, from
/// the metadata ("signs"). Null for an archive with no list.
pub fn placeFromMetadata(a: std.mem.Allocator, metadata_json: []const u8) ?[2]u64 {
    jsonlimit.check(metadata_json) catch return null;
    const env = std.json.parseFromSliceLeaky(Envelope, a, metadata_json, .{ .ignore_unknown_fields = true }) catch return null;
    return env.signs;
}

test "the shape of an area keeps its corners and drops the points of a straight side" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ll = s57.LonLat.init;
    const ring = [_]s57.LonLat{ ll(10, 50), ll(10, 50.05), ll(10, 50.1), ll(10.05, 50.1), ll(10.1, 50.1), ll(10.1, 50), ll(10.05, 50.0000001), ll(10, 50) };
    const got = (try shape(a, &.{&ring}, 50_000)).?;
    try std.testing.expectEqual(@as(usize, 1), got.len);
    try std.testing.expectEqualDeep(@as([]const [2]i32, &.{
        .{ 100_000_000, 500_000_000 }, .{ 100_000_000, 501_000_000 }, .{ 101_000_000, 501_000_000 },
        .{ 101_000_000, 500_000_000 }, .{ 100_000_000, 500_000_000 },
    }), got[0]);

    try std.testing.expectEqual([2]u64{ 7, 9 }, placeFromMetadata(a, "{\"name\":\"x\",\"signs\":[7,9]}").?);
    try std.testing.expectEqual(null, placeFromMetadata(a, "{\"name\":\"x\"}"));
}

test "a long, narrow, bent area keeps its form, and a wide one needs few points" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A band of 40 km that bends by 80 degrees, as a cable area does. Without the
    // mean width its shape was up to 100 m beside it, and so was its sign.
    const n = 400;
    for ([_]f64{ 100, 740 }) |wide| {
        const radius = 40_000.0 / std.math.degreesToRadians(80.0);
        var ring: [2 * n + 1]s57.LonLat = undefined;
        for (0..n) |i| {
            const angle = std.math.degreesToRadians(80.0) * toF(@intCast(i)) / (n - 1);
            for ([_]f64{ radius - wide / 2, radius + wide / 2 }, [_]usize{ i, 2 * n - 1 - i }) |r, k|
                ring[k] = .{ .lon_e7 = @intFromFloat(r * @cos(angle) / METRES), .lat_e7 = @intFromFloat(r * @sin(angle) / METRES) };
        }
        ring[2 * n] = ring[0];
        const kx = @cos(std.math.degreesToRadians(0.2));
        try std.testing.expectApproxEqRel(wide, meanWidth(&.{&ring}, kx) * METRES, 0.02);
        const got = (try shape(a, &.{&ring}, 12_000)).?[0];
        try std.testing.expect(got.len < 150);
        for (ring) |p| {
            var near = std.math.inf(f64);
            for (got[0 .. got.len - 1], got[1..]) |u, v| near = @min(near, segmentDistance(.{ p.lon_e7, p.lat_e7 }, u, v, kx));
            try std.testing.expect(near * METRES < @max(6.1, wide / 19));
        }
    }

    // A hole counts against the ring around it, in each direction.
    const ll = s57.LonLat.init;
    const outer = [_]s57.LonLat{ ll(0, 0), ll(0.1, 0), ll(0.1, 0.1), ll(0, 0.1), ll(0, 0) };
    const hole = [_]s57.LonLat{ ll(0.01, 0.01), ll(0.09, 0.01), ll(0.09, 0.09), ll(0.01, 0.09), ll(0.01, 0.01) };
    var back = hole;
    std.mem.reverse(s57.LonLat, &back);
    for ([_][]const s57.LonLat{ &hole, &back }) |h|
        try std.testing.expectApproxEqRel(0.01, meanWidth(&.{ &outer, h }, 1) * 1e-7, 1e-6);
}

test "a list of areas comes back, and bytes of any origin give no fault" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const list = [_]AreaSign{
        .{ .object = 70_000, .at = .{ -1_799_999_993, 899_999_999 }, .rings = &.{&.{ .{ -1_800_000_000, 0 }, .{ -20, 10 }, .{ 0, -900_000_000 }, .{ -1_800_000_000, 0 } }} },
        .{ .object = 0, .at = .{ 5, -7 }, .rings = &.{ &.{ .{ 0, 0 }, .{ 10, 0 }, .{ 0, 10 }, .{ 0, 0 } }, &.{ .{ 20, 0 }, .{ 30, 0 }, .{ 30, 40 }, .{ 20, 0 } } } },
        // A chart over the 180th meridian goes on past 180 degrees.
        .{ .object = 3, .at = .{ 1_800_500_000, 5 }, .rings = &.{&.{ .{ 1_799_000_000, 0 }, .{ 1_802_000_000, 10 }, .{ 1_799_000_000, 10 }, .{ 1_799_000_000, 0 } }} },
        .{ .object = 7, .at = .{ 11, 12 }, .rings = &.{&.{ .{ 0, 0 }, .{ 10, 10 }, .{ 20, 30 } }}, .line = true },
    };
    const bytes = try encode(a, &list);
    try std.testing.expectEqualDeep(@as([]const AreaSign, &list), try decode(a, bytes));
    try std.testing.expectEqual(0, (try decode(a, try encode(a, &.{}))).len);
    for (0..bytes.len) |n| try std.testing.expectError(error.BadList, decode(a, bytes[0..n]));
    // Each byte changed: a list or an error, and no fault.
    for (0..bytes.len) |i| for ([_]u8{ 0, 1, 0x7f, 0x80, 0xff }) |v| {
        const bad = try a.dupe(u8, bytes);
        bad[i] = v;
        _ = decode(a, bad) catch {};
    };
}
