//! A wide chart, and a much finer one inside it, with no chart of a scale between them.
//! The wide one ends some zooms before the band of the fine one begins. At each zoom
//! one of the two must show the ground, and never the wide one past its reach where the
//! fine one has it (tile57#147).

const std = @import("std");
const tile57 = @import("tile57");
const testing = std.testing;
const enc = tile57.enc;
const tile = tile57.tile;
const Allocator = std.mem.Allocator;

const LON = 10.0;
const LAT = 54.0;

/// A chart with one depth: a square of `half` degrees to each side of the middle.
/// It can have a buoy a little off the middle, with this SCAMIN.
const Square = struct { cscl: i32, half: f64, depth: []const u8, lon: f64 = LON, lat: f64 = LAT, buoy: ?[]const u8 = null };

fn library(a: Allocator, squares: []const Square) !*tile57.compose.ComposeSource {
    const io = std.Io.Threaded.global_single_threaded.io();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const archives = try a.alloc(tile57.compose.ChartArchive, squares.len);
    for (squares, archives, 0..) |s, *archive, i| {
        const name = try std.fmt.allocPrint(a, "TS{d}GAP00.000", .{i + 1});
        var b: enc.Builder = try .init(a, .{ .dsnm = name, .isdt = "20261226", .params = .{ .cscl = s.cscl } });
        const ring = [_]enc.Point{
            .{ .lon = s.lon - s.half, .lat = s.lat - s.half }, .{ .lon = s.lon - s.half, .lat = s.lat + s.half },
            .{ .lon = s.lon + s.half, .lat = s.lat + s.half }, .{ .lon = s.lon + s.half, .lat = s.lat - s.half },
            .{ .lon = s.lon - s.half, .lat = s.lat - s.half },
        };
        _ = try b.area(try b.objectCode("M_COVR"), &.{&ring}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
        _ = try b.area(try b.objectCode("DEPARE"), &.{&ring}, &.{
            .{ .code = try b.attributeCode("DRVAL1"), .value = s.depth },
            .{ .code = try b.attributeCode("DRVAL2"), .value = "50" },
        });
        if (s.buoy) |scamin| _ = try b.point(try b.objectCode("BOYLAT"), .{ .lon = s.lon + 0.001, .lat = s.lat + 0.001 }, &.{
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
    const w = tile.lonLatToWorld(lon, lat);
    const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));
    const tx: u32 = @intFromFloat(w[0] * n);
    const ty: u32 = @intFromFloat(w[1] * n);
    const x: i64 = @intFromFloat((w[0] * n - @floor(w[0] * n)) * tile.EXTENT);
    const y: i64 = @intFromFloat((w[1] * n - @floor(w[1] * n)) * tile.EXTENT);
    const bytes = (try src.tile(a, z, tx, ty)).tile orelse return null;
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
        .{ .wide = 80_000, .fine = 5_000, .half = 0.02, .last = 14, .top = 18 },
        .{ .wide = 700_000, .fine = 22_000, .half = 0.05, .last = 10, .top = 16 },
        .{ .wide = 3_000_000, .fine = 50_000, .half = 0.1, .last = 8, .top = 13 },
        .{ .wide = 200_000, .fine = 5_000, .half = 0.02, .last = 12, .top = 18 },
        // The bands meet: no zoom lies between them.
        .{ .wide = 80_000, .fine = 22_000, .half = 0.05, .last = 12, .top = 16 },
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
    // A map with tiles of 512 px is at 14.95 here. It draws level 15 when it takes the
    // nearest one, and there the wide chart has ended.
    const zoom = 15.95;
    for ([_]?u8{ null, 14, 15 }, [_][]const u8{ "TS1GAP00", "TS1GAP00", "TS2GAP00" }) |level, want| {
        var taps: Taps = .{};
        const cb: tile57.render.query.QueryCb = .{ .ctx = &taps, .feature = &Taps.feature };
        try tile57.compose.queryAtLevel(src, LON + 0.0001, LAT + 0.0001, zoom, level, null, &cb);
        try testing.expectEqualStrings(want, taps.cell[0..taps.len]);
    }
    // The area of the fine chart goes from 2 to 50 m, and that of the wide one from 20 m.
    // With a safety contour of 10 m only the fine one is unsafe, up to its deeper end.
    for ([_]?u8{ null, 14, 15 }, [_]?f64{ null, null, 50 }) |level, want|
        try testing.expectEqual(want, try tile57.compose.deeperContour(src, LON, LAT, zoom, level, 3000, 3000, 10));
    // The water goes on in both, and a level past the last one is the last one.
    for ([_]?u8{ null, 15, 255 }) |level| {
        var far: [8]f32 = undefined;
        try tile57.compose.waterAtLevel(src, LON, LAT, zoom, level, 40, 0, &far);
        for (far) |d| try testing.expectEqual(40, d);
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
        const ppm = try tile57.compose.renderView(src, LON, south, zoom, w, h, .day, &.{ .show_overscale = false }, .ppm, null);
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

// A map takes the first tiles of the finer chart up to 0.625 of a level before their zoom:
// Charttable rounds the zoom to quarters, and then to the nearest level. The same buoy is
// in both charts. The wide one showed it until there, so the fine one must show it too.
test "a buoy does not go where the finer chart takes the place" {
    tile57.portray.setQuiet(true);
    // The equator, Charleston, Maine, and Washington.
    for ([_]f64{ 0, 32.8, 44.33, 48.58 }) |lat| for ([_]struct { wide: i32, fine: i32, level: u8 }{
        .{ .wide = 350_000, .fine = 90_000, .level = 11 },
        .{ .wide = 90_000, .fine = 22_000, .level = 13 },
        .{ .wide = 22_000, .fine = 5_000, .level = 16 },
    }) |c| {
        errdefer std.debug.print("1:{d} in 1:{d} at {d} north\n", .{ c.fine, c.wide, lat });
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const src = try library(a, &.{
            .{ .cscl = c.wide, .half = 0.04, .depth = "20", .lat = lat, .buoy = "699999" },
            .{ .cscl = c.fine, .half = 0.01, .depth = "2", .lat = lat, .buoy = "3999" },
        });
        defer src.deinit();
        const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(c.level));
        const w = tile.lonLatToWorld(LON + 0.001, lat + 0.001);
        const bytes = (try src.tile(a, c.level, @intFromFloat(w[0] * n), @intFromFloat(w[1] * n))).tile orelse return error.NoTile;
        var limit: ?f64 = null;
        for (try tile57.mlt.decode(a, bytes)) |layer| for (layer.features) |f| {
            if (f.geom_type != .point) continue;
            var buoy = false;
            var scamin: ?f64 = null;
            for (f.properties) |p| {
                if (std.mem.eql(u8, p.key, "class")) buoy = p.value == .string and std.mem.eql(u8, p.value.string, "BOYLAT");
                if (std.mem.eql(u8, p.key, "scamin")) scamin = switch (p.value) {
                    .int => |v| @floatFromInt(v),
                    .double => |v| v,
                    .float => |v| v,
                    else => null,
                };
            }
            if (buoy) limit = scamin;
        };
        const first = tile57.style.scaminGateK(lat) / @exp2(@as(f64, @floatFromInt(c.level)) - 0.625);
        try testing.expect((limit orelse return error.NoBuoy) >= first);
    };
}
