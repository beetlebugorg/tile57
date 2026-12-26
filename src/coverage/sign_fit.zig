//! The scale from which an offset sign of an area lies in the area.
//!
//! A sign such as "no anchoring" stands beside the middle of its area, so that
//! the area can have more than one sign. The offset is in mm of the display, so
//! far out the sign lands beside the area and seems to be of the area there.
//! S-52 PresLib 8.5.1: a sign is not drawn when the middle of its box is outside
//! of its area.

const std = @import("std");
const s57 = @import("s57");

/// The pixels of a mm and the N of 1:N of the whole world in 512 px at the equator, as
/// `render` has them. This module is under it, so a test of scene.zig compares them.
pub const PX_PER_MM: f64 = @as(f64, @as(f32, 0.01 / 0.26458)) * 100.0;
pub const WORLD: f64 = 78271.516964020485 / 0.0002645;

/// The middle of the box of a sign from its pivot, in mm, y down.
pub const Offset = struct { name: []const u8, x: f64, y: f64 };

/// The signs of the S-101 catalogue whose box (class symbolBox) does not hold
/// the pivot, without those that only points and lines have. LOWACC01 is not
/// here: it says that a danger has a low accuracy, and it must stay with it. A
/// test compares the numbers with the catalogue.
pub const offsets = [_]Offset{
    .{ .name = "ACHRES51", .x = 12.545, .y = 11.65 },
    .{ .name = "ACHRES61", .x = 13.575, .y = 11.65 },
    .{ .name = "ACHRES71", .x = 11.455, .y = 11.65 },
    .{ .name = "CTNARE51", .x = -12.88, .y = 10.97 },
    .{ .name = "CTYARE51", .x = -12.88, .y = 10.97 },
    .{ .name = "CTYARE71", .x = -14.085, .y = 10.97 },
    .{ .name = "DIRBOY01", .x = 0.06, .y = -26.295 },
    .{ .name = "DIRBOYA1", .x = 0.06, .y = -26.295 },
    .{ .name = "DIRBOYB1", .x = 0.06, .y = -26.295 },
    .{ .name = "DWRTPT51", .x = 0.59, .y = -12.67 },
    .{ .name = "ENTRES51", .x = -14.92, .y = -3.78 },
    .{ .name = "ENTRES61", .x = -14.035, .y = -3.655 },
    .{ .name = "ENTRES71", .x = -16.125, .y = -3.78 },
    .{ .name = "ESSARE01", .x = 0, .y = 5 },
    .{ .name = "FSHRES51", .x = 15.585, .y = -7.14 },
    .{ .name = "FSHRES61", .x = 16.245, .y = -7.115 },
    .{ .name = "FSHRES71", .x = 14.255, .y = -7.14 },
    .{ .name = "INFARE51", .x = 17.98, .y = 1.475 },
    .{ .name = "LOCMAG51", .x = -0.83, .y = 30.755 },
    .{ .name = "MAGVAR51", .x = -0.7, .y = -27.47 },
    .{ .name = "PRCARE51", .x = 0.09, .y = 15.345 },
    .{ .name = "PSSARE01", .x = 0, .y = 5 },
    .{ .name = "RSRDEF51", .x = -13.195, .y = -3.87 },
    .{ .name = "SWPARE51", .x = -0.095, .y = -1.56 },
    .{ .name = "TSSCRS51", .x = -13.04, .y = 10.99 },
};

/// True for a sign that stands beside its pivot.
pub fn isOffset(name: []const u8) bool {
    return find(name) != null;
}

/// The middle of the box from the pivot of a turned sign, in mm, y down. A sign that is
/// not in the list has its box on its pivot.
pub fn middleOf(name: []const u8, rotation_deg: f64) [2]f64 {
    const o = find(name) orelse return .{ 0, 0 };
    const c = @cos(rotation_deg * std.math.pi / 180);
    const s = @sin(rotation_deg * std.math.pi / 180);
    return .{ o.x * c - o.y * s, o.x * s + o.y * c };
}

fn find(name: []const u8) ?Offset {
    for (offsets) |o| if (std.mem.eql(u8, o.name, name)) return o;
    return null;
}

/// The N of 1:N from which a sign of the normal size lies in its area. Null when the
/// sign has no offset, or no edge is in its way.
pub const Fit = struct {
    /// In a view with north up: the first edge on the way to the sign counts.
    north_up: ?i64 = null,
    /// In a view with any turn. A sign stays upright when the chart turns (course up),
    /// so on the chart it goes round its pivot, and the nearest edge in any direction
    /// counts. For a sign that turns with the chart, it is the same as `north_up`.
    turned: ?i64 = null,
};

/// The scales from which the sign `name` lies in the area `rings`, with its pivot at
/// `pivot`. `turns` is true for a sign that turns with the chart.
pub fn fitOf(rings: []const []const s57.LonLat, pivot: s57.LonLat, name: []const u8, rotation_deg: f64, turns: bool) Fit {
    const o = find(name) orelse return .{};
    const mm = std.math.hypot(o.x, o.y);
    const turn = rotation_deg * std.math.pi / 180;
    const way = [2]f64{ (o.x * @cos(turn) - o.y * @sin(turn)) / mm, (o.x * @sin(turn) + o.y * @cos(turn)) / mm };
    // The plane that touches the Mercator map at the pivot: the edge that counts
    // is near, or the sign shows from far out.
    const sx: f64 = 1.0 / 360.0;
    const sy = -sx / @cos(pivot.lat() * std.math.pi / 180);
    var ahead = std.math.inf(f64);
    var around = std.math.inf(f64);
    for (rings) |r| {
        if (r.len < 3) continue;
        var q = r[r.len - 1];
        for (r) |p| {
            defer q = p;
            const a = [2]f64{ (q.lon() - pivot.lon()) * sx, (q.lat() - pivot.lat()) * sy };
            const b = [2]f64{ (p.lon() - pivot.lon()) * sx, (p.lat() - pivot.lat()) * sy };
            ahead = @min(ahead, crossing(a, b, way));
            around = @min(around, distance(a, b));
        }
    }
    const north_up = scaleOf(ahead, mm, pivot.lat());
    return .{ .north_up = north_up, .turned = if (turns) north_up else scaleOf(around, mm, pivot.lat()) };
}

/// The scale at which `mm` of the display are `room` parts of the world wide.
fn scaleOf(room: f64, mm: f64, lat: f64) ?i64 {
    if (!std.math.isFinite(room)) return null;
    // The world of a view is 256 px wide at zoom 0.
    const zoom = std.math.clamp(std.math.log2(mm * PX_PER_MM / (256 * room)), 0, 24);
    return @max(1, std.math.lossyCast(i64, @floor(2 * WORLD * @cos(lat * std.math.pi / 180) / std.math.exp2(zoom))));
}

/// The zoom of the map at which the scale is 1:`n`, as the style compares it.
pub fn zoomOf(n: i64, lat: f64) f32 {
    const z = std.math.log2(WORLD * @cos(lat * std.math.pi / 180) / @as(f64, @floatFromInt(@max(1, n))));
    return @floatCast(std.math.clamp(z, 0, 24));
}

/// The distance from the origin to the edge from `a` to `b`.
fn distance(a: [2]f64, b: [2]f64) f64 {
    const e = [2]f64{ b[0] - a[0], b[1] - a[1] };
    const len2 = e[0] * e[0] + e[1] * e[1];
    const t = if (len2 > 0) std.math.clamp(-(a[0] * e[0] + a[1] * e[1]) / len2, 0, 1) else 0;
    return std.math.hypot(a[0] + t * e[0], a[1] + t * e[1]);
}

/// The distance from the origin to the edge from `a` to `b` in the direction `u`.
/// It is infinite when the edge is not there.
fn crossing(a: [2]f64, b: [2]f64, u: [2]f64) f64 {
    const none = std.math.inf(f64);
    // The side of each end from the way, and the place of the crossing.
    const sa = u[0] * a[1] - u[1] * a[0];
    const sb = u[0] * b[1] - u[1] * b[0];
    if ((sa > 0) == (sb > 0)) return none;
    const t = sa / (sa - sb);
    const along = u[0] * (a[0] + t * (b[0] - a[0])) + u[1] * (a[1] + t * (b[1] - a[1]));
    return if (along > 0) along else none;
}

/// The distance in mm of a display at 1:`n` between two places on the equator that
/// are `deg` degrees apart.
fn mmAt(deg: f64, n: ?i64) f64 {
    const world_px = 256 * 2 * WORLD / @as(f64, @floatFromInt(n.?));
    return deg / 360 * world_px / PX_PER_MM;
}

const P = s57.LonLat;
const middle = P.init(0, 0);
const box = [_]P{ P.init(-0.01, -0.01), P.init(0.03, -0.01), P.init(0.03, 0.01), P.init(-0.01, 0.01) };

test "an upright sign shows from the scale where it lies in its area" {
    const t = std.testing;
    const rings = [_][]const P{&box};
    // A sign with no offset shows at each scale.
    try t.expectEqual(Fit{}, fitOf(&rings, middle, "TSSLPT51", 0, false));
    // Three edges are 0.01 degrees from the pivot, and the one to the right is 0.03.
    // INFARE51 stands to the right, and ENTRES51 to the left.
    for ([_]struct { name: []const u8, room: f64 }{
        .{ .name = "INFARE51", .room = 0.03 }, .{ .name = "ENTRES51", .room = 0.01 },
    }) |c| {
        const o = find(c.name).?;
        const fit = fitOf(&rings, middle, c.name, 0, false);
        try t.expectApproxEqAbs(@abs(o.x), mmAt(c.room, fit.north_up), 0.02);
        // In a turned view it can stand over each of the edges.
        try t.expectApproxEqAbs(std.math.hypot(o.x, o.y), mmAt(0.01, fit.turned), 0.01);
        for (0..72) |i| {
            const turn = @as(f64, @floatFromInt(i)) * std.math.pi / 36;
            const x = o.x * @cos(turn) - o.y * @sin(turn);
            const y = o.x * @sin(turn) + o.y * @cos(turn);
            const near = mmAt(0.01, fit.turned);
            try t.expect(x >= -near and x <= 3 * near and @abs(y) <= near);
        }
    }
    // A hole in the way counts as an edge. In a turned view, its nearest part counts.
    const hole = [_]P{ P.init(0.003, 0.004), P.init(0.006, 0.004), P.init(0.006, -0.008) };
    const fit = fitOf(&.{ &box, &hole }, middle, "INFARE51", 0, false);
    // The way crosses the edge at 0.004084 degrees.
    try t.expectApproxEqAbs(17.98, mmAt(0.004084, fit.north_up), 0.02);
    try t.expect(fit.turned.? < fit.north_up.?);
    // The scale is the true one at the latitude. At 60 degrees, 0.02 degrees of
    // longitude are as long as 0.01 at the equator.
    const high = [_]P{ P.init(-0.02, 59.99), P.init(0.02, 59.99), P.init(0.02, 60.01), P.init(-0.02, 60.01) };
    try t.expectApproxEqAbs(18.04, mmAt(0.01, fitOf(&.{&high}, P.init(0, 60), "INFARE51", 0, false).turned), 0.01);
}

test "a sign that turns with the chart has one scale for each view" {
    const t = std.testing;
    const rings = [_][]const P{&box};
    // DIRBOY01 stands 26.295 mm above its pivot.
    const up = fitOf(&rings, middle, "DIRBOY01", 0, true);
    try t.expectApproxEqAbs(26.295, mmAt(0.01, up.north_up), 0.02);
    try t.expectEqual(up.north_up, up.turned);
    // Turned to the east, it has 3 times the room.
    try t.expectApproxEqAbs(26.295, mmAt(0.03, fitOf(&rings, middle, "DIRBOY01", 90, true).turned), 0.02);
}
