//! A wide chart, and a much finer one inside it, with no chart of a scale between them.
//! At each zoom one of the two must show the ground. The wide one stays, larger than its
//! own scale, until the smallest scale of the fine one (S-98 edition 3.0.0, E-1.3; tile57#147,
//! tile57#159). At 54 degrees zoom 11 begins at 1:84,900, and each zoom halves that.

const std = @import("std");
const tile57 = @import("tile57");
const testing = std.testing;
const enc = tile57.enc;
const tile = tile57.tile;
const Allocator = std.mem.Allocator;

const LON = 10.0;
const LAT = 54.0;

/// A chart with one depth: a square of `half` degrees to each side of the middle. With
/// `light` it has a light in the middle with this SCAMIN.
const Square = struct { cscl: i32, half: f64, depth: []const u8, lon: f64 = LON, light: ?[]const u8 = null };

fn library(a: Allocator, squares: []const Square) !*tile57.compose.ComposeSource {
    const io = std.Io.Threaded.global_single_threaded.io();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const archives = try a.alloc(tile57.compose.ChartArchive, squares.len);
    for (squares, archives, 0..) |s, *archive, i| {
        const name = try std.fmt.allocPrint(a, "TS{d}GAP00.000", .{i + 1});
        var b: enc.Builder = try .init(a, .{ .dsnm = name, .isdt = "20261226", .params = .{ .cscl = s.cscl } });
        const ring = [_]enc.Point{
            .{ .lon = s.lon - s.half, .lat = LAT - s.half }, .{ .lon = s.lon - s.half, .lat = LAT + s.half },
            .{ .lon = s.lon + s.half, .lat = LAT + s.half }, .{ .lon = s.lon + s.half, .lat = LAT - s.half },
            .{ .lon = s.lon - s.half, .lat = LAT - s.half },
        };
        _ = try b.area(try b.objectCode("M_COVR"), &.{&ring}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
        _ = try b.area(try b.objectCode("DEPARE"), &.{&ring}, &.{
            .{ .code = try b.attributeCode("DRVAL1"), .value = s.depth },
            .{ .code = try b.attributeCode("DRVAL2"), .value = "50" },
        });
        if (s.light) |scamin| _ = try b.point(try b.objectCode("LIGHTS"), .{ .lon = s.lon, .lat = LAT }, &.{
            .{ .code = try b.attributeCode("COLOUR"), .value = "3" },
            .{ .code = try b.attributeCode("SCAMIN"), .value = scamin },
        });
        const path = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &tmp.sub_path, name });
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try b.write(a, null) });
        const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.ChartLost;
        defer tile57.freeBytes(pm);
        const c = try tile57.Chart.openBytes(try a.dupe(u8, pm), .pmtiles, null);
        archive.* = .{ .reader = c.pmtilesReader().?, .cov = c.decodedCoverage().? };
    }
    return (try tile57.compose.ComposeSource.open(testing.allocator, archives, null)) orelse error.NoCoverage;
}

/// The least depth of the area that a tile shows at a place, or null with no water.
fn depthAt(a: Allocator, src: *tile57.compose.ComposeSource, z: u8, lon: f64, lat: f64) !?f64 {
    return depthAtStep(a, src, src.stepOfLevel(z), z, lon, lat);
}

fn depthAtStep(a: Allocator, src: *tile57.compose.ComposeSource, step: u8, z: u8, lon: f64, lat: f64) !?f64 {
    const w = tile.lonLatToWorld(lon, lat);
    const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));
    const tx: u32 = @intFromFloat(w[0] * n);
    const ty: u32 = @intFromFloat(w[1] * n);
    const x: i64 = @intFromFloat((w[0] * n - @floor(w[0] * n)) * tile.EXTENT);
    const y: i64 = @intFromFloat((w[1] * n - @floor(w[1] * n)) * tile.EXTENT);
    const bytes = (try src.tileAtStep(a, step, z, tx, ty)).tile orelse return null;
    var found: ?f64 = null;
    for (try tile57.mlt.decode(a, bytes)) |layer| for (layer.features) |f| {
        if (f.geom_type != .polygon) continue;
        var depth: ?f64 = null;
        var water = false;
        for (f.properties) |p| {
            if (std.mem.eql(u8, p.key, "class")) water = p.value == .string and std.mem.eql(u8, p.value.string, "DEPARE");
            if (std.mem.eql(u8, p.key, "drval1")) depth = switch (p.value) {
                .int => |v| @floatFromInt(v),
                .double => |v| v,
                .float => |v| v,
                else => null,
            };
        }
        if (!water or depth == null) continue;
        var inside = false;
        for (f.parts) |ring| for (ring, 0..) |p, i| {
            const q = ring[(i + 1) % ring.len];
            if ((p.y > y) == (q.y > y)) continue;
            const side = @as(i64, q.x - p.x) * (y - p.y) - @as(i64, x - p.x) * (q.y - p.y);
            if ((side > 0) == (q.y > p.y)) inside = !inside;
        };
        if (!inside) continue;
        // Two depths at one place are never right.
        if (found != null and found.? != depth.?) return error.TwoCharts;
        found = depth;
    };
    return found;
}

test "a much finer chart shows from where the wide chart around it ends" {
    tile57.portray.setQuiet(true);
    const Case = struct { wide: i32, fine: i32, half: f64, last: u8, top: u8 };
    for ([_]Case{
        // `last` is the last zoom of the wide chart, and `top` the last one of the fine.
        // 1:5,000 begins at 1:8,000.
        .{ .wide = 80_000, .fine = 5_000, .half = 0.02, .last = 14, .top = 18 },
        .{ .wide = 45_000, .fine = 5_000, .half = 0.02, .last = 14, .top = 18 },
        // The tiles of the wide chart end in the gap, at zoom 10 and at zoom 12. It goes on.
        .{ .wide = 700_000, .fine = 22_000, .half = 0.05, .last = 11, .top = 16 },
        .{ .wide = 200_000, .fine = 5_000, .half = 0.02, .last = 14, .top = 18 },
        // The charts of Honolulu.
        .{ .wide = 90_000, .fine = 12_000, .half = 0.05, .last = 12, .top = 16 },
        // No gap: 1:22,000 begins at 1:45,000.
        .{ .wide = 45_000, .fine = 22_000, .half = 0.05, .last = 11, .top = 16 },
        .{ .wide = 20_000, .fine = 12_000, .half = 0.02, .last = 12, .top = 16 },
    }) |c| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const src = try library(a, &.{
            .{ .cscl = c.wide, .half = c.half * 4, .depth = "20" },
            .{ .cscl = c.fine, .half = c.half, .depth = "2" },
        });
        defer src.deinit();
        errdefer std.debug.print("1:{d} around 1:{d}\n", .{ c.wide, c.fine });
        var z: u8 = c.last - 1;
        while (z <= c.top) : (z += 1) {
            errdefer std.debug.print("at zoom {d}\n", .{z});
            const want: f64 = if (z <= c.last) 20 else 2;
            try testing.expectEqual(@as(?f64, want), try depthAt(a, src, z, LON + 0.0001, LAT + 0.0001));
            // Around the fine chart the wide one stays, larger, down to the end.
            try testing.expectEqual(@as(?f64, 20), try depthAt(a, src, z, LON + c.half * 2, LAT + 0.0001));
        }
    }
}

test "the finest scale of a view counts a chart that waits, and ends at its edge" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const src = try library(arena.allocator(), &.{
        .{ .cscl = 90_000, .half = 0.2, .depth = "20" },
        .{ .cscl = 12_000, .half = 0.05, .depth = "2" },
    });
    defer src.deinit();
    for ([_]struct { box: [4]f64, want: i32 }{
        // The whole view in the fine chart, and a wide view where the fine one waits.
        .{ .box = .{ LON - 0.001, LAT - 0.001, LON + 0.001, LAT + 0.001 }, .want = 12_000 },
        .{ .box = .{ LON - 0.15, LAT - 0.15, LON + 0.15, LAT + 0.15 }, .want = 12_000 },
        // A quarter of the view, and then none of it.
        .{ .box = .{ LON + 0.04, LAT + 0.04, LON + 0.06, LAT + 0.06 }, .want = 12_000 },
        .{ .box = .{ LON + 0.10, LAT - 0.01, LON + 0.12, LAT + 0.01 }, .want = 90_000 },
        .{ .box = .{ LON + 0.5, LAT + 0.5, LON + 0.6, LAT + 0.6 }, .want = 0 },
        // The same view, another turn of the world.
        .{ .box = .{ LON - 0.001 - 360, LAT - 0.001, LON + 0.001 - 360, LAT + 0.001 }, .want = 12_000 },
        // No view.
        .{ .box = .{ LON, LAT + 0.1, LON, LAT }, .want = 0 },
        .{ .box = .{ LON + 360.001, LAT - 0.001, LON - 0.001, LAT + 0.001 }, .want = 0 },
        .{ .box = .{ std.math.nan(f64), LAT, LON, LAT }, .want = 0 },
    }) |c| {
        errdefer std.debug.print("view {any}\n", .{c.box});
        try testing.expectEqual(c.want, src.finestScale(c.box[0], c.box[1], c.box[2], c.box[3]));
    }
}

// The change is at the scale of the display, and not at a zoom of the tiles. What a map draws
// and what it answers change at the same place.
test "a finer chart comes on the screen at its smallest scale to the percent" {
    tile57.portray.setQuiet(true);
    const band = tile57.band;
    for ([_]struct { wide: i32, fine: i32, at: f64 }{
        .{ .wide = 90_000, .fine = 12_000, .at = 22_000 },
        .{ .wide = 45_000, .fine = 5_000, .at = 8_000 },
        .{ .wide = 700_000, .fine = 22_000, .at = 45_000 },
        .{ .wide = 180_000, .fine = 12_000, .at = 22_000 },
        .{ .wide = 3_000_000, .fine = 45_000, .at = 90_000 },
    }) |c| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        errdefer std.debug.print("1:{d} around 1:{d}\n", .{ c.wide, c.fine });
        const src = try library(a, &.{
            .{ .cscl = c.wide, .half = 0.2, .depth = "20" },
            .{ .cscl = c.fine, .half = 0.05, .depth = "2" },
        });
        defer src.deinit();
        var pictures: [4][]u8 = undefined;
        for ([_]f64{ 1.3, 1.01, 0.99, 0.8 }, &pictures, 0..) |k, *picture, i| {
            errdefer std.debug.print("at {d} times the scale\n", .{k});
            const fine = k < 1;
            const zoom = band.displayZoom(c.at * k, LAT);
            const step = src.viewStep(LAT, zoom);
            const z = tile57.tile.viewLevel(zoom);
            const box = [4]f64{ LON - 0.001, LAT - 0.001, LON + 0.001, LAT + 0.001 };
            // A map can draw the tiles of the next level too.
            for ([_]u8{ z, z + 1 }) |level| try testing.expectEqual(@as(?f64, if (fine) 2 else 20), try depthAtStep(a, src, step, level, LON + 0.0001, LAT + 0.0001));
            try testing.expectEqual(if (fine) c.fine else c.wide, src.coarsestScaleAtStep(box[0], box[1], box[2], box[3], step));
            var pick: Pick = .{};
            defer pick.text.deinit(testing.allocator);
            const cb: tile57.render.query.QueryCb = .{ .ctx = &pick, .feature = &Pick.feature };
            try tile57.compose.queryPoint(src, LON + 0.0001, LAT + 0.0001, zoom, null, &cb);
            try testing.expectEqualStrings(if (fine) "TS2GAP00" else "TS1GAP00", pick.text.items);
            try testing.expectEqual(@as(?f64, if (fine) 50 else null), try tile57.compose.deeperContour(src, LON, LAT, zoom, null, 20, 20, 10));
            if (src.heldIn(box, zoom, null)) |h| {
                try testing.expect(!fine and h.cscl == c.fine);
                try testing.expectApproxEqRel(c.at, band.displayDenom(h.zoom, h.lat), 1e-6);
                try testing.expect(src.viewStep(h.lat, h.zoom) == h.step and h.step > step);
            } else try testing.expect(fine);
            const settings: tile57.render.resolve.Settings = .{ .safety_contour = 10, .show_overscale = false };
            picture.* = (try tile57.compose.renderView(src, LON, LAT, zoom, 40, 40, .day, &settings, .ppm, null));
            errdefer std.debug.print("picture {d}\n", .{i});
        }
        defer for (pictures) |p| tile57.freeBytes(p);
        // 20 m and 2 m have two colors. The first two pictures have one chart, and so have
        // the other two.
        const color = struct {
            fn of(p: []const u8) []const u8 {
                return p[p.len - 40 * 40 * 3 ..][(10 * 40 + 10) * 3 ..][0..3];
            }
        }.of;
        try testing.expectEqualSlices(u8, color(pictures[0]), color(pictures[1]));
        try testing.expectEqualSlices(u8, color(pictures[2]), color(pictures[3]));
        try testing.expect(!std.mem.eql(u8, color(pictures[1]), color(pictures[2])));
    }
}

test "the scale of a view goes by its latitude" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const src = try library(arena.allocator(), &.{
        .{ .cscl = 90_000, .half = 0.2, .depth = "20" },
        .{ .cscl = 12_000, .half = 0.05, .depth = "2" },
    });
    defer src.deinit();
    // Zoom 14 is 1:36,100 on the equator, and 1:18,100 at 60 degrees.
    try testing.expect(src.viewStep(0, 14) < src.viewStep(60, 14));
    try testing.expectEqual(src.viewStep(60, 14), src.viewStep(60, 20));
    try testing.expectEqual(@as(u8, 0), src.viewStep(0, 3));
}

test "a harbor chart with no wider one around it shows at each smaller scale" {
    tile57.portray.setQuiet(true);
    for ([_]i32{ 5_000, 12_000, 22_000, 45_000 }) |cscl| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        errdefer std.debug.print("1:{d}\n", .{cscl});
        // The wide chart is beside the harbor, and not over it.
        const src = try library(a, &.{
            .{ .cscl = cscl, .half = 0.1, .depth = "2" },
            .{ .cscl = 1_500_000, .half = 3, .depth = "20", .lon = LON + 4 },
        });
        defer src.deinit();
        for (6..17) |z| {
            errdefer std.debug.print("at zoom {d}\n", .{z});
            try testing.expectEqual(@as(?f64, 2), try depthAt(a, src, @intCast(z), LON + 0.0001, LAT + 0.0001));
        }
    }
}

test "a wide chart that is not in the library leaves the ground to the harbor chart" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const harbor: Square = .{ .cscl = 12_000, .half = 0.5, .depth = "2" };
    const both = try library(a, &.{ harbor, .{ .cscl = 80_000, .half = 2, .depth = "20" } });
    defer both.deinit();
    const alone = try library(a, &.{harbor});
    defer alone.deinit();
    for (4..15) |z| {
        errdefer std.debug.print("at zoom {d}\n", .{z});
        const want: f64 = if (z <= 12) 20 else 2;
        try testing.expectEqual(@as(?f64, want), try depthAt(a, both, @intCast(z), LON + 0.0001, LAT + 0.0001));
        try testing.expectEqual(@as(?f64, 2), try depthAt(a, alone, @intCast(z), LON + 0.0001, LAT + 0.0001));
    }
}

test "a finer chart does not fill a hole of a wider one that is in its range" {
    // The hole is only in a third chart, so the coarsest one shows there and not the
    // finest: at zoom 10 (1:170,000) the chart of 1:180,000 is in its range.
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const src = try library(a, &.{
        .{ .cscl = 12_000, .half = 0.1, .depth = "2" },
        .{ .cscl = 90_000, .half = 0.5, .depth = "10", .lon = LON + 1 },
        .{ .cscl = 150_000, .half = 2, .depth = "20" },
    });
    defer src.deinit();
    try testing.expectEqual(@as(?f64, 20), try depthAt(a, src, 10, LON + 0.0001, LAT + 0.0001));
    try testing.expectEqual(@as(?f64, 10), try depthAt(a, src, 10, LON + 1, LAT + 0.0001));
    try testing.expectEqual(@as(?f64, 2), try depthAt(a, src, 13, LON + 0.0001, LAT + 0.0001));
}

test "a tap reads the tiles that the map has on the screen" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const src = try library(arena.allocator(), &.{
        .{ .cscl = 80_000, .half = 0.08, .depth = "20" },
        .{ .cscl = 5_000, .half = 0.02, .depth = "2" },
    });
    defer src.deinit();
    const Taps = struct {
        cell: [32]u8 = undefined,
        len: usize = 0,
        fn feature(ctx: ?*anyopaque, cls: [*]const u8, cls_len: usize, _: [*]const u8, _: usize, cell: [*]const u8, cell_len: usize) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            if (!std.mem.eql(u8, cls[0..cls_len], "DEPARE")) return;
            self.len = cell_len;
            @memcpy(self.cell[0..cell_len], cell[0..cell_len]);
        }
    };
    // This is 1:5,490, and the fine chart begins at 1:8,000. A map that draws the tiles of a
    // level has the wide chart at level 14, which begins at 1:10,600.
    const zoom = 15.95;
    for ([_]?u8{ null, 14, 15 }, [_][]const u8{ "TS2GAP00", "TS1GAP00", "TS2GAP00" }) |level, want| {
        var taps: Taps = .{};
        const cb: tile57.render.query.QueryCb = .{ .ctx = &taps, .feature = &Taps.feature };
        try tile57.compose.queryAtLevel(src, LON + 0.0001, LAT + 0.0001, zoom, level, null, &cb);
        try testing.expectEqualStrings(want, taps.cell[0..taps.len]);
    }
    // The view is past the scale of the fine chart, and the map still shows the tiles from
    // before it. A tap is about those.
    const now = src.stepOnScreen(LAT, zoom, null);
    const begins = tile57.band.firstStep(5_000);
    try testing.expect(now >= begins);
    for ([_]u8{ now, begins, begins - 1 }, [_][]const u8{ "TS2GAP00", "TS2GAP00", "TS1GAP00" }) |step, want| {
        var taps: Taps = .{};
        const cb: tile57.render.query.QueryCb = .{ .ctx = &taps, .feature = &Taps.feature };
        try tile57.compose.queryAtStep(src, step, LON + 0.0001, LAT + 0.0001, zoom, null, &cb);
        try testing.expectEqualStrings(want, taps.cell[0..taps.len]);
    }
    // A map can have the step of the view in the tiles of another level. The level alone
    // names the wide chart here, and with the step the answer is about the fine one.
    for ([_]u8{ now, begins - 1 }, [_][]const u8{ "TS2GAP00", "TS1GAP00" }) |step, want| {
        for ([_]?u8{ null, 14, 15 }) |level| {
            var taps: Taps = .{};
            const cb: tile57.render.query.QueryCb = .{ .ctx = &taps, .feature = &Taps.feature };
            try tile57.compose.queryAtTiles(src, step, level, LON + 0.0001, LAT + 0.0001, zoom, null, &cb);
            try testing.expectEqualStrings(want, taps.cell[0..taps.len]);
        }
    }
    // The area of the fine chart goes from 2 to 50 m, and that of the wide one from 20 m.
    // With a safety contour of 10 m only the fine one is unsafe, up to its deeper end.
    for ([_]?u8{ null, 14, 15 }, [_]?f64{ 50, null, 50 }) |level, want|
        try testing.expectEqual(want, try tile57.compose.deeperContour(src, LON, LAT, zoom, level, 3000, 3000, 10));
    // The water goes on in both, and a level past the last one is the last one.
    for ([_]?u8{ null, 15, 255 }) |level| {
        var far: [8]f32 = undefined;
        try tile57.compose.waterAtLevel(src, LON, LAT, zoom, level, 40, 0, &far);
        for (far) |d| try testing.expectEqual(40, d);
    }
}

test "a tap at a step and a level answers from the tiles of that level" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const src = try library(arena.allocator(), &.{.{ .cscl = 150_000, .half = 0.5, .depth = "20", .light = "259999" }});
    defer src.deinit();
    const Lights = struct {
        fn feature(ctx: ?*anyopaque, cls: [*]const u8, cls_len: usize, _: [*]const u8, _: usize, _: [*]const u8, _: usize) callconv(.c) void {
            const n: *usize = @ptrCast(@alignCast(ctx.?));
            if (std.mem.eql(u8, cls[0..cls_len], "LIGHTS")) n.* += 1;
        }
    };
    // The view shows the light. The tiles of level 8 do not have it, because their scales are
    // more than two zooms past its SCAMIN.
    const zoom = 11.3;
    const step = src.stepOnScreen(LAT, zoom, null);
    for ([_]?u8{ null, 11, 10, 9, 8 }, [_]usize{ 1, 1, 1, 1, 0 }) |level, want| {
        var lights: usize = 0;
        const cb: tile57.render.query.QueryCb = .{ .ctx = &lights, .feature = &Lights.feature };
        try tile57.compose.queryAtTiles(src, step, level, LON, LAT, zoom, null, &cb);
        try testing.expectEqual(want, lights);
    }
}

// The fine chart ends a little above the border of a tile or on it, and has no tile below
// it. A picture paints the lower tile with its buffer last, so the wide chart in it must leave
// out the strip that the fine one shows.
test "a wide chart does not lie over the edge of a finer one beside the border of a tile" {
    for ([_]f64{ 35, 0 }) |above| try edgeIsKept(above);
}

/// `above` is how far the fine chart ends above the border, in units of the tile.
fn edgeIsKept(above: f64) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const level = 12;
    const row: u32 = @intFromFloat(tile.lonLatToWorld(LON, LAT - 0.05)[1] * (1 << level));
    const south = tile.tileToLonLat(0, tile.EXTENT - above, level, 0, row, tile.EXTENT)[1];
    const src = try library(a, &.{
        .{ .cscl = 45_000, .half = LAT - south, .depth = "2" },
        .{ .cscl = 180_000, .half = 0.4, .depth = "20" },
    });
    defer src.deinit();
    const w = 20;
    const h = 100;
    for ([_]f64{ level, level + 0.4, level + 1, level + 1.4 }) |zoom| {
        const ppm = try tile57.compose.renderView(src, LON, south, zoom, w, h, .day, &.{ .safety_contour = 10, .show_overscale = false }, .ppm, null);
        defer tile57.freeBytes(ppm);
        const px = ppm[ppm.len - w * h * 3 ..];
        const at = struct {
            fn of(p: []const u8, y: usize) []const u8 {
                return p[(y * w + w / 2) * 3 ..][0..3];
            }
        }.of;
        try testing.expect(!std.mem.eql(u8, at(px, 5), at(px, h - 5)));
        try testing.expectEqualSlices(u8, at(px, 5), at(px, h / 2 - 2));
        try testing.expectEqualSlices(u8, at(px, h - 5), at(px, h / 2 + 1));
    }
}

// The line where the scale changes is gray, and with no object its feature has no class. The wide
// chart ends at zoom 14 here, and the fine one goes on. The meridian is the border of a
// tile at each zoom from 5.
test "an edge on the border of a tile keeps the line between the two scales" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const edge = 11.25;
    for ([_]f64{ -0.03, 0.03 }) |side| {
        errdefer std.debug.print("side {d}\n", .{side});
        const src = try library(a, &.{
            .{ .cscl = 22_000, .half = 0.03, .depth = "2", .lon = edge + side },
            .{ .cscl = 45_000, .half = 0.03, .depth = "20", .lon = edge },
        });
        defer src.deinit();
        for (13..17) |z| {
            errdefer std.debug.print("zoom {d}\n", .{z});
            const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));
            const w = tile.lonLatToWorld(edge, LAT);
            const right: u32 = @intFromFloat(@round(w[0] * n));
            const ty: u32 = @intFromFloat(w[1] * n);
            var lines: usize = 0;
            for ([_]u32{ right - 1, right }) |tx| {
                const bytes = (try src.tile(a, @intCast(z), tx, ty)).tile orelse continue;
                for (try tile57.mlt.decode(a, bytes)) |layer| for (layer.features) |f| {
                    if (f.geom_type != .linestring) continue;
                    var gray = false;
                    var named = false;
                    for (f.properties) |p| {
                        if (std.mem.eql(u8, p.key, "class")) named = true;
                        if (std.mem.eql(u8, p.key, "color_token")) gray = p.value == .string and std.mem.eql(u8, p.value.string, "CHGRD");
                    }
                    if (gray and !named) lines += 1;
                };
            }
            try testing.expect(lines > 0);
        }
    }
}

/// The names of the charts whose water a pick finds.
const Pick = struct {
    text: std.ArrayList(u8) = .empty,

    fn feature(ctx: ?*anyopaque, cls: [*]const u8, cls_len: usize, _: [*]const u8, _: usize, cell: [*]const u8, cell_len: usize) callconv(.c) void {
        const self: *Pick = @ptrCast(@alignCast(ctx.?));
        if (!std.mem.eql(u8, cls[0..cls_len], "DEPARE")) return;
        self.text.appendSlice(testing.allocator, cell[0..cell_len]) catch @panic("memory");
    }
};

test "a pick finds the finer chart that waits, and only while it waits" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const src = try library(arena.allocator(), &.{
        .{ .cscl = 45_000, .half = 0.1, .depth = "20" },
        .{ .cscl = 12_000, .half = 0.02, .depth = "1" },
    });
    defer src.deinit();
    // A view at zoom 13.5 is 1:30,000 at 54 degrees, and the harbor chart waits.
    // At zoom 12.5 the wide chart is not larger than its scale.
    for ([_]struct { zoom: f64, lon: f64, want: []const u8 }{
        .{ .zoom = 13.5, .lon = LON, .want = "TS2GAP00" },
        .{ .zoom = 13.5, .lon = LON + 0.05, .want = "" },
        .{ .zoom = 12.5, .lon = LON, .want = "" },
        .{ .zoom = 16, .lon = LON, .want = "" },
    }) |c| {
        var pick: Pick = .{};
        defer pick.text.deinit(testing.allocator);
        const cb: tile57.render.query.QueryCb = .{ .ctx = &pick, .feature = &Pick.feature };
        try tile57.compose.queryHeld(src, c.lon, LAT, c.zoom, null, null, &cb);
        errdefer std.debug.print("zoom {d} lon {d}\n", .{ c.zoom, c.lon });
        try testing.expectEqualStrings(c.want, pick.text.items);
    }
}

// A light and a sounding with no SCAMIN have no limit, and a buoy has the one of its
// producer: nothing of a chart shows at a smaller scale than the chart says (tile57#159).
test "a chart hides an object by its own SCAMIN and by nothing else" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.Io.Threaded.global_single_threaded.io();
    var b: enc.Builder = try .init(a, .{ .dsnm = "TS5OWN00.000", .isdt = "20261227", .params = .{ .cscl = 12_000 } });
    const ring = [_]enc.Point{
        .{ .lon = LON - 0.2, .lat = LAT - 0.2 }, .{ .lon = LON - 0.2, .lat = LAT + 0.2 },
        .{ .lon = LON + 0.2, .lat = LAT + 0.2 }, .{ .lon = LON + 0.2, .lat = LAT - 0.2 },
        .{ .lon = LON - 0.2, .lat = LAT - 0.2 },
    };
    _ = try b.area(try b.objectCode("M_COVR"), &.{&ring}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&ring}, &.{
        .{ .code = try b.attributeCode("DRVAL1"), .value = "5" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "10" },
    });
    _ = try b.point(try b.objectCode("LIGHTS"), .{ .lon = LON, .lat = LAT }, &.{.{ .code = try b.attributeCode("COLOUR"), .value = "3" }});
    _ = try b.soundings(&.{.{ LON, LAT, 7.2 }}, &.{});
    _ = try b.point(try b.objectCode("BOYSPP"), .{ .lon = LON, .lat = LAT }, &.{
        .{ .code = try b.attributeCode("BOYSHP"), .value = "4" }, .{ .code = try b.attributeCode("SCAMIN"), .value = "29999" },
    });
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &tmp.sub_path, "TS5OWN00.000" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try b.write(a, null) });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.ChartLost;
    defer tile57.freeBytes(pm);
    const chart = try tile57.Chart.openBytes(try a.dupe(u8, pm), .pmtiles, null);
    defer chart.deinit();
    for ([_]f64{ 12_000, 29_000, 31_000, 60_000, 300_000 }) |denom| {
        errdefer std.debug.print("at 1:{d}\n", .{denom});
        const found = try chart.queryFeaturesWith(a, LON, LAT, tile57.style.scaminDisplayZoom(denom, LAT) + 1, .{});
        const names = [_][]const u8{ "LIGHTS", "SOUNDG", "BOYSPP" };
        for (names, [_]bool{ true, true, denom < 29_999 }) |name, want| {
            var has = false;
            for (found) |f| has = has or std.mem.eql(u8, f.class, name);
            errdefer std.debug.print("{s}\n", .{name});
            try testing.expectEqual(want, has);
        }
    }
}

// In a gap the wide chart is on the screen, and it can say that the water is deep where the
// harbor chart has a shoal. The way of a vessel must not go by the screen.
test "the way of a vessel finds the shoal of a chart that is held back" {
    tile57.portray.setQuiet(true);
    for ([_][2]i32{ .{ 90_000, 12_000 }, .{ 80_000, 5_000 }, .{ 12_000, 1_000 } }) |pair| {
        errdefer std.debug.print("1:{d} over 1:{d}\n", .{ pair[0], pair[1] });
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const src = try library(a, &.{
            .{ .cscl = pair[0], .half = 0.04, .depth = "20" },
            .{ .cscl = pair[1], .half = 0.005, .depth = "2" },
        });
        defer src.deinit();
        // The wide chart is on the screen at zoom 12, and the water is deep there.
        try testing.expectEqual(@as(?f64, 20), try depthAt(a, src, 12, LON + 0.0001, LAT + 0.0001));
        const finds = try tile57.compose.way(src, a, &.{
            .{ .lon = LON - 0.02, .lat = LAT + 0.0001, .port_m = 20, .starboard_m = 20 },
            .{ .lon = LON + 0.02, .lat = LAT + 0.0001, .port_m = 20, .starboard_m = 20 },
        }, .{ .safety_contour = 5 });
        var shoal = false;
        for (finds) |f| shoal = shoal or f.value == 2;
        try testing.expect(shoal);
    }
}

// A wide chart draws its last tiles larger until the finer one begins, how far that ever is.
// An overview chart has tiles to level 7, and a berth chart of 1:1,000 begins at 1:2,000.
test "no level between two charts is empty, for each pair of scales" {
    tile57.portray.setQuiet(true);
    const scales = [_]i32{ 1_000, 3_000, 8_000, 22_000, 90_000, 350_000, 1_500_000, 3_500_000, 10_000_000 };
    for (scales, 0..) |fine, i| for (scales[i + 1 ..]) |wide| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const src = try library(a, &.{
            .{ .cscl = wide, .half = 0.08, .depth = "20" },
            .{ .cscl = fine, .half = 0.02, .depth = "2" },
        });
        defer src.deinit();
        const band = tile57.band;
        const begins = band.firstStep(fine);
        // From the last level that the wide one has itself, down to the last one of all.
        for (band.bandZooms(band.bandOf(wide)).max..19) |z| for ([_]f64{ 0, LAT }) |lat| for ([_]f64{ 1, 1.999 }) |k| {
            // The scales at which a map draws the tiles of this level.
            const denom = band.displayDenom(@as(f64, @floatFromInt(z)) + 1, lat) / k;
            const step = band.stepOf(denom);
            errdefer std.debug.print("1:{d} in 1:{d}, level {d}, view 1:{d:.0}\n", .{ fine, wide, z, denom });
            const depth = (try depthAtStep(a, src, step, @intCast(z), LON + 0.0001, LAT + 0.0001)) orelse return error.EmptyPlace;
            try testing.expectEqual(@as(f64, if (step >= begins) 2 else 20), depth);
        };
    };
}
