//! The contours of a chart that NOAA draws in whole feet.
//!
//! The paper chart has a contour of 12 ft, which is 3.6576 m. The cell holds it as 3.6:
//! meters, cut off after one decimal. A mariner who sets 12 ft then gets the next deeper
//! contour, and the label reads 11. A chart that passes the test below gets the full foot
//! back for its contours and its depth areas, so the lines, the shades, the labels, and the
//! dangers on a way all use the contour of the paper chart.
//!
//! The producer alone does not say it: many cells of NOAA hold true meters. About one of
//! three such values is a whole foot by chance, so each contour of the chart must be one.

const std = @import("std");
const s57 = @import("s57.zig");

const NOAA = 550;
const DEPARE = 42;
const DEPCNT = 43;
/// With fewer contours, chance can make a chart in meters look like one in feet.
const LEAST = 3;
const FOOT = 0.3048;

const contour_attrs = [_]u16{ s57.ATTR_DRVAL1, s57.ATTR_DRVAL2, s57.ATTR_VALDCO };

/// The meters of the whole foot that `metres` is cut off from, or null when there is none.
pub fn whole(metres: f64) ?f64 {
    if (!(metres > 0 and metres < 20_000)) return null;
    // 1e-6: a value of exactly 0.1 m more is the next decimal of the chart.
    const foot = @ceil(metres / FOOT - 1e-6) * FOOT;
    return if (foot < metres + 0.1 - 1e-6) foot else null;
}

/// If each contour of the chart deeper than 0 is a whole foot, and there are enough.
fn inFeet(cell: *const s57.Cell) bool {
    if (cell.dsid.agen != NOAA) return false;
    var seen: [LEAST]f64 = undefined;
    var n: usize = 0;
    for (cell.features) |f| {
        if (f.objl != DEPARE and f.objl != DEPCNT) continue;
        for (contour_attrs) |code| {
            const v = f.attrFloat(code) orelse continue;
            if (v <= 0) continue;
            _ = whole(v) orelse return false;
            if (n < LEAST and std.mem.findScalar(f64, seen[0..n], v) == null) {
                seen[n] = v;
                n += 1;
            }
        }
    }
    return n == LEAST;
}

/// Gives the contours and the depth areas of a chart in feet their full foot. What the cell
/// states stays in `Feature.stated`. Call it after the updates.
pub fn restore(cell: *s57.Cell) !void {
    if (!inFeet(cell)) return;
    const a = cell.arena.allocator();
    const features = try a.dupe(s57.Feature, cell.features);
    for (features) |*f| {
        if (f.objl != DEPARE and f.objl != DEPCNT) continue;
        const attrs = try a.dupe(s57.Attr, f.attrs);
        for (attrs) |*at| {
            if (std.mem.findScalar(u16, &contour_attrs, at.code) == null) continue;
            const foot = whole(f.attrFloat(at.code) orelse continue) orelse continue;
            at.value = try std.fmt.allocPrint(a, "{d}", .{foot});
        }
        f.stated = f.attrs;
        f.attrs = attrs;
    }
    cell.features = features;
    // The thick line of the safety contour comes from the same depths.
    cell.safety_edges = try s57.safety.edges(a, cell.nodes.allocator, features, null);
}

test "whole gives back each foot, and no other depth" {
    var foot: f64 = 1;
    while (foot <= 6000) : (foot += 1) {
        try std.testing.expectEqual(foot * FOOT, whole(@floor(foot * FOOT * 10 + 1e-6) / 10));
    }
    // The usual contours in meters. 10 m is 33 ft cut off, by chance.
    for ([_]f64{ 2, 5, 20, 30, 0, -0.5, std.math.nan(f64) }) |v| try std.testing.expectEqual(null, whole(v));
    try std.testing.expect(whole(10) != null);
}
