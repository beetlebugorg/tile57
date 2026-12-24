//! The zoom from which an offset sign of an area lies in the area.
//!
//! A sign such as "no anchoring" stands beside the middle of its area, so that
//! the area can have more than one sign. The offset is in mm of the display, so
//! far out the sign lands beside the area and seems to be of the area there.
//! S-52 PresLib 8.5.1: a sign is not drawn when the middle of its box is outside
//! of its area.

const std = @import("std");
const s57 = @import("s57");
const PX_PER_MM = @import("render").sndfrm.PX_PER_MM;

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
    for (offsets) |o| if (std.mem.eql(u8, o.name, name)) return true;
    return false;
}

/// The view zoom from which the sign `name` lies in the area `rings` when its
/// pivot is at `pivot`, with north up and signs of the normal size. The world is
/// 256 px wide at zoom 0. 0 when the sign has no offset, or no edge is in its way.
///
/// It is the first edge on the way from the pivot to the sign that counts. In an
/// area with a bay, a sign on the far side of the bay does not show.
pub fn zoomFrom(rings: []const []const s57.LonLat, pivot: s57.LonLat, name: []const u8, rotation_deg: f64) f64 {
    const o = for (offsets) |o| {
        if (std.mem.eql(u8, o.name, name)) break o;
    } else return 0;
    const turn = rotation_deg * std.math.pi / 180;
    const mm = std.math.hypot(o.x, o.y);
    const ux = (o.x * @cos(turn) - o.y * @sin(turn)) / mm;
    const uy = (o.x * @sin(turn) + o.y * @cos(turn)) / mm;
    // The plane that touches the Mercator map at the pivot: the edge that counts
    // is near, or the sign shows from far out.
    const sx: f64 = 1.0 / 360.0;
    const sy = -sx / @cos(pivot.lat() * std.math.pi / 180);
    var nearest = std.math.inf(f64);
    for (rings) |r| {
        if (r.len < 3) continue;
        var q = r[r.len - 1];
        for (r) |p| {
            defer q = p;
            const ax = (q.lon() - pivot.lon()) * sx;
            const ay = (q.lat() - pivot.lat()) * sy;
            const bx = (p.lon() - pivot.lon()) * sx;
            const by = (p.lat() - pivot.lat()) * sy;
            // The side of each end from the way, and the place of the crossing.
            const sa = ux * ay - uy * ax;
            const sb = ux * by - uy * bx;
            if ((sa > 0) == (sb > 0)) continue;
            const t = sa / (sa - sb);
            const along = ux * (ax + t * (bx - ax)) + uy * (ay + t * (by - ay));
            if (along > 0) nearest = @min(nearest, along);
        }
    }
    if (!std.math.isFinite(nearest)) return 0;
    return std.math.clamp(std.math.log2(mm * PX_PER_MM / (256 * nearest)), 0, 24);
}

test "an offset sign shows from the zoom where it lies in its area" {
    const t = std.testing;
    const P = s57.LonLat;
    const box = [_]P{ P.init(-0.01, -0.01), P.init(0.03, -0.01), P.init(0.03, 0.01), P.init(-0.01, 0.01) };
    const rings = [_][]const P{&box};
    const middle = P.init(0, 0);
    // A sign with no offset shows at each zoom.
    try t.expectEqual(@as(f64, 0), zoomFrom(&rings, middle, "TSSLPT51", 0));
    // ACHRES51 is 12.545 mm to the right and 11.65 mm down, so the lower edge
    // comes first: 0.01 degrees down.
    const z = zoomFrom(&rings, middle, "ACHRES51", 0);
    const down_px = 0.01 / 360.0 * 256 * std.math.exp2(z);
    try t.expectApproxEqAbs(11.65 * PX_PER_MM, down_px, 0.01);
    // ENTRES51 is to the left, 14.92 mm. That edge is as near.
    const left_px = 0.01 / 360.0 * 256 * std.math.exp2(zoomFrom(&rings, middle, "ENTRES51", 0));
    try t.expectApproxEqAbs(14.92 * PX_PER_MM, left_px, 0.01);
    // Turned half way round, it is to the right, where the edge is 3 times as far.
    const right_px = 0.03 / 360.0 * 256 * std.math.exp2(zoomFrom(&rings, middle, "ENTRES51", 180));
    try t.expectApproxEqAbs(14.92 * PX_PER_MM, right_px, 0.01);
    // A hole in the way counts as an edge.
    const hole = [_]P{ P.init(0.004, -0.008), P.init(0.006, -0.008), P.init(0.006, -0.002), P.init(0.004, -0.002) };
    const holed = [_][]const P{ &box, &hole };
    try t.expect(zoomFrom(&holed, middle, "ACHRES51", 0) > z + 0.5);
}
