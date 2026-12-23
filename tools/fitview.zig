//! The view of `tile57 png` and `tile57 pdf` for a baked library with no
//! `--view`: the center and the zoom that show the whole library.

const std = @import("std");

pub const View = struct { lon: f64, lat: f64, zoom: f64 };

/// The last latitude of Web Mercator, north and south.
const max_lat = 85.05112878;

/// The view that shows all of `bounds` ([west, south, east, north] in
/// degrees) in a picture of `w` by `h` pixels, with a margin of 5 % on each
/// side. The world is 256 pixels wide at zoom 0, in Web Mercator. The zoom is
/// at most `maxz`, the deepest zoom of the library. The center has 5 decimal
/// places, which is one meter, and the zoom has 2, rounded down. A person
/// copies these numbers from the output line, and `--view` with them gives
/// the same picture.
pub fn fitView(bounds: [4]f64, maxz: u8, w: u32, h: u32) View {
    const rad = std.math.rad_per_deg;
    // Web Mercator ends at this latitude: a pole has no place in it.
    const south = std.math.clamp(bounds[1], -max_lat, max_lat);
    const north = std.math.clamp(bounds[3], -max_lat, max_lat);
    const y_s = @log(@tan(std.math.pi / 4.0 + south * rad / 2.0));
    const y_n = @log(@tan(std.math.pi / 4.0 + north * rad / 2.0));
    const y_mid = (y_s + y_n) / 2.0;
    // The part of the world that the bounds cover on each axis.
    const part_x = @max((bounds[2] - bounds[0]) / 360.0, 1e-9);
    const part_y = @max((y_n - y_s) / std.math.tau, 1e-9);
    const px_x = 0.9 * @as(f64, @floatFromInt(w)) / 256.0;
    const px_y = 0.9 * @as(f64, @floatFromInt(h)) / 256.0;
    const zoom = @log2(@min(px_x / part_x, px_y / part_y));
    const lon = (bounds[0] + bounds[2]) / 2.0;
    const lat = (2.0 * std.math.atan(@exp(y_mid)) - std.math.pi / 2.0) / rad;
    return .{
        .lon = @round(lon * 1e5) / 1e5,
        .lat = @round(lat * 1e5) / 1e5,
        .zoom = @floor(std.math.clamp(zoom, 0.0, @as(f64, @floatFromInt(maxz))) * 100.0) / 100.0,
    };
}

test "fitView: the bounds fill 90 % of the short side of the picture" {
    // One degree by about one degree at the equator, in 256 by 256 pixels:
    // 360 degrees are 256 pixels at zoom 0, so 1 degree is 230.4 pixels at
    // zoom log2(0.9 * 360).
    const v = fitView(.{ -0.5, -0.5, 0.5, 0.5 }, 16, 256, 256);
    try std.testing.expectApproxEqAbs(@as(f64, 0), v.lon, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0), v.lat, 1e-9);
    try std.testing.expectApproxEqAbs(@log2(0.9 * 360.0), v.zoom, 1e-2);
    try std.testing.expect(v.zoom <= @log2(0.9 * 360.0));
    // A wide picture: the height sets the zoom, so it stays the same.
    try std.testing.expectApproxEqAbs(v.zoom, fitView(.{ -0.5, -0.5, 0.5, 0.5 }, 16, 1024, 256).zoom, 1e-9);
    // The zoom stops at the deepest zoom of the library.
    try std.testing.expectEqual(@as(f64, 5), fitView(.{ -0.5, -0.5, 0.5, 0.5 }, 5, 256, 256).zoom);
    // The center is the middle of the picture in Mercator, north of the middle latitude.
    try std.testing.expect(fitView(.{ 0, 60, 1, 70 }, 16, 256, 256).lat > 65.0);
}

test "fitView: a library that reaches a pole has its center on the map" {
    // The whole world: the center is the equator, and 256 pixels show it
    // at zoom log2(0.9), which is below 0.
    const world = fitView(.{ -180, -90, 180, 90 }, 16, 256, 256);
    try std.testing.expectEqual(@as(f64, 0), world.lon);
    try std.testing.expectEqual(@as(f64, 0), world.lat);
    try std.testing.expectEqual(@as(f64, 0), world.zoom);
    // A chart of Antarctica: the south edge is the edge of the map.
    const south = fitView(.{ -180, -90, 180, -60 }, 16, 1024, 256);
    try std.testing.expect(south.lat > -85.0 and south.lat < -60.0);
    // Bounds with no pole stay as they were: the middle of 80 south and
    // 84 north in Mercator is about 14.5 north.
    const v = fitView(.{ -180, -80, 180, 84 }, 16, 256, 256);
    try std.testing.expectApproxEqAbs(@as(f64, 14.5), v.lat, 0.5);
}

test "fitView: the numbers print in 5 and 2 decimal places" {
    const v = fitView(.{ -76.61234567, 38.98765432, -76.37012345, 39.11723456 }, 16, 1600, 1200);
    const values = [_]f64{ v.lon, v.lat, v.zoom };
    const places = [_]usize{ 5, 5, 2 };
    for (values, places) |value, n| {
        var buf: [32]u8 = undefined;
        const text = try std.fmt.bufPrint(&buf, "{d}", .{value});
        const dot = std.mem.indexOfScalar(u8, text, '.') orelse text.len - 1;
        try std.testing.expect(text.len - dot - 1 <= n);
        // The printed number reads back as the same value.
        try std.testing.expectEqual(value, try std.fmt.parseFloat(f64, text));
    }
}
