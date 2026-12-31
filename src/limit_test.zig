//! Charts that meet, and what lies exactly on the line between them. A producer puts
//! such an object into one of the charts, and never into both.

const std = @import("std");
const tile57 = @import("tile57");
const testing = std.testing;
const enc = tile57.enc;
const tile = tile57.tile;

const Buoy = struct { at: [2]f64, name: []const u8 };
/// The four charts around the middle, and half the size of each one.
const SIDES = [4][2]f64{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 } };
/// A view of zoom 13 reads the tiles of zoom 12, one below the band of the charts.
/// There a chart of this size is far more than 90 points wide: a much smaller one
/// has no buoys in those tiles (scene.HAZARDS_PT).
const D = 0.04;

/// The buoys of a chart: one in the middle of each of the two lines that it shares, and
/// one in the corner of the first chart, where all four meet.
fn buoys(a: std.mem.Allocator, i: usize) ![]const Buoy {
    const s = SIDES[i];
    var out = std.ArrayList(Buoy).empty;
    try out.append(a, .{ .at = .{ 0, s[1] * D * (0.3 + 0.1 * @as(f64, @floatFromInt(i))) }, .name = try std.fmt.allocPrint(a, "side {d}", .{i}) });
    try out.append(a, .{ .at = .{ s[0] * D * (0.3 + 0.1 * @as(f64, @floatFromInt(i))), 0 }, .name = try std.fmt.allocPrint(a, "top {d}", .{i}) });
    if (i == 0) try out.append(a, .{ .at = .{ 0, 0 }, .name = "corner" });
    return out.items;
}

const Hits = struct {
    names: std.ArrayList([]const u8) = .empty,
    a: std.mem.Allocator,

    fn hit(ctx: ?*anyopaque, _: [*]const u8, _: usize, s57: [*]const u8, len: usize, _: [*]const u8, _: usize) callconv(.c) void {
        const h: *Hits = @ptrCast(@alignCast(ctx.?));
        h.names.append(h.a, h.a.dupe(u8, s57[0..len]) catch unreachable) catch unreachable;
    }
};

test "a buoy exactly on the line between two charts is in the composed tiles and under a tap" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.Io.Threaded.global_single_threaded.io();
    // At 11.25 east and at the equator the lines are also the edges of tiles, at each zoom.
    for ([_][2]f64{ .{ 11.253, 0.0032 }, .{ 11.25, 0 }, .{ -70.123, 41.0017 } }) |mid| {
        var charts: [4]*tile57.Chart = undefined;
        var archives: [4]tile57.compose.ChartArchive = undefined;
        for (SIDES, 0..) |s, i| {
            const name = try std.fmt.allocPrint(a, "TS5LIM0{d}.000", .{i});
            var b = try enc.Builder.init(a, .{ .dsnm = name, .isdt = "20261221", .params = .{ .cscl = 12_000 } });
            const x = [2]f64{ mid[0], mid[0] + s[0] * D };
            const y = [2]f64{ mid[1], mid[1] + s[1] * D };
            const ring = [_]enc.Point{ .{ .lon = x[0], .lat = y[0] }, .{ .lon = x[1], .lat = y[0] }, .{ .lon = x[1], .lat = y[1] }, .{ .lon = x[0], .lat = y[1] }, .{ .lon = x[0], .lat = y[0] } };
            _ = try b.area(try b.objectCode("M_COVR"), &.{&ring}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
            _ = try b.area(try b.objectCode("DEPARE"), &.{&ring}, &.{ .{ .code = try b.attributeCode("DRVAL1"), .value = "5" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "10" } });
            for (try buoys(a, i)) |q| _ = try b.point(try b.objectCode("BOYLAT"), .{ .lon = mid[0] + q.at[0], .lat = mid[1] + q.at[1] }, &.{
                .{ .code = try b.attributeCode("CATLAM"), .value = "1" },
                .{ .code = try b.attributeCode("BOYSHP"), .value = "2" },
                .{ .code = try b.attributeCode("COLOUR"), .value = "3" },
                .{ .code = try b.attributeCode("OBJNAM"), .value = q.name },
            });
            // A light with a sector, on the east or the west side of the chart.
            _ = try b.point(try b.objectCode("LIGHTS"), .{ .lon = mid[0], .lat = mid[1] + s[1] * D * (0.6 + 0.1 * @as(f64, @floatFromInt(i))) }, &.{
                .{ .code = try b.attributeCode("COLOUR"), .value = "3" },
                .{ .code = try b.attributeCode("LITCHR"), .value = "2" },
                .{ .code = try b.attributeCode("SECTR1"), .value = "10" },
                .{ .code = try b.attributeCode("SECTR2"), .value = "80" },
                .{ .code = try b.attributeCode("VALNMR"), .value = "9" },
            });
            var tmp = testing.tmpDir(.{});
            defer tmp.cleanup();
            const path = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &tmp.sub_path, name });
            try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try b.write(a, null) });
            const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.ChartLost;
            defer tile57.freeBytes(pm);
            charts[i] = try .openBytes(try a.dupe(u8, pm), .pmtiles, null);
            archives[i] = .{ .reader = charts[i].pmtilesReader().?, .cov = charts[i].decodedCoverage().? };
        }
        defer for (charts) |c| c.deinit();
        const src = (try tile57.compose.ComposeSource.open(testing.allocator, &archives, null)) orelse return error.NoCoverage;
        defer src.deinit();

        var lost: usize = 0;
        for (SIDES, 0..) |_, i| for (try buoys(a, i)) |q| {
            const lon = mid[0] + q.at[0];
            const lat = mid[1] + q.at[1];
            for ([_]f64{ 13, 15, 16 }) |zoom| {
                var hits = Hits{ .a = a };
                const cb = tile57.render.query.QueryCb{ .ctx = &hits, .feature = Hits.hit };
                try tile57.compose.queryPoint(src, lon, lat, zoom, &.{ .display_other = true }, &cb);
                const found = for (hits.names.items) |n| {
                    if (std.mem.indexOf(u8, n, q.name) != null) break true;
                } else false;
                if (!found) {
                    std.debug.print("middle {d} {d}, zoom {d}: a tap does not find \"{s}\"\n", .{ mid[0], mid[1], zoom, q.name });
                    lost += 1;
                }
            }
        };
        try testing.expectEqual(0, lost);

        // Each light has its arc in the tile where it is. When the line is the edge of a
        // tile, the arc is in the tile west of it too.
        const z = 15;
        for (SIDES, 0..) |s, i| for (0..if (mid[1] == 0) 2 else 1) |west| {
            const lat = mid[1] + s[1] * D * (0.6 + 0.1 * @as(f64, @floatFromInt(i)));
            var t = tile.tileAt(mid[0], lat, z);
            t.x -= @intCast(west);
            const w = tile.lonLatToWorld(mid[0], lat);
            const n: f64 = @exp2(@as(f64, z));
            const x = (w[0] * n - @as(f64, @floatFromInt(t.x))) * tile.EXTENT;
            const y = (w[1] * n - @as(f64, @floatFromInt(t.y))) * tile.EXTENT;
            const raw = (try src.tile(a, z, t.x, t.y)).tile orelse return error.NoTile;
            var arcs: usize = 0;
            for (try tile57.mlt.decode(a, raw)) |layer| {
                if (!std.mem.eql(u8, layer.name, "light_figures")) continue;
                for (layer.features) |f| {
                    const p = f.parts[0][0];
                    if (@abs(@as(f64, @floatFromInt(p.x)) - x) < 2 and @abs(@as(f64, @floatFromInt(p.y)) - y) < 2) arcs += 1;
                }
            }
            if (arcs == 0) std.debug.print("middle {d} {d}: the light of chart {d} has no figure in tile {d}\n", .{ mid[0], mid[1], i, t.x });
            lost += @intFromBool(arcs == 0);
        };
        try testing.expectEqual(0, lost);
    }
}

/// How many figure lines of lights a tile has in each layer, and the zoom of their SCAMIN.
const Rings = struct {
    near: usize = 0,
    far: usize = 0,
    vz: ?f64 = null,

    fn of(a: std.mem.Allocator, src: *tile57.compose.ComposeSource, z: u8, x: u32, y: u32) !Rings {
        var out = Rings{};
        const raw = (try src.tile(a, z, x, y)).tile orelse return out;
        for (try tile57.mlt.decode(a, raw)) |layer| for (layer.features) |f| {
            var mark = false;
            var vz: ?f64 = null;
            for (f.properties) |p| {
                if (std.mem.eql(u8, p.key, "figure")) mark = true;
                if (std.mem.eql(u8, p.key, "vz")) vz = p.value.float;
            }
            if (!mark) continue;
            if (std.mem.eql(u8, layer.name, "far-lines")) out.far += 1 else out.near += 1;
            out.vz = vz;
        };
        return out;
    }
};

// The limits of an object go by the latitude of its tile, and in the north two rows of
// tiles differ much. The upper one had a part of the ring when the lower one, which has
// the light, hid the light: the ring ended at a straight line.
test "a ring of a light in the north shows on both sides of the edge of a tile, or on none" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.Io.Threaded.global_single_threaded.io();
    const lon = -146.5;
    const edge = tile.tileBoundsLonLat(5, 2, 9)[3];
    const lat = edge - 0.004;
    var wrong: usize = 0;
    var shown: usize = 0;
    var hidden: usize = 0;
    for ([_][]const u8{ "200000", "350000", "499999", "700000", "999999", "1400000", "3000000" }, 0..) |scamin, i| {
        const name = try std.fmt.allocPrint(a, "TS3RNG0{d}.000", .{i});
        var b = try enc.Builder.init(a, .{ .dsnm = name, .isdt = "20261231", .params = .{ .cscl = 180_000 } });
        const ring = [_]enc.Point{ .{ .lon = lon - 1, .lat = edge - 1 }, .{ .lon = lon + 1, .lat = edge - 1 }, .{ .lon = lon + 1, .lat = edge + 1 }, .{ .lon = lon - 1, .lat = edge + 1 }, .{ .lon = lon - 1, .lat = edge - 1 } };
        _ = try b.area(try b.objectCode("M_COVR"), &.{&ring}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
        _ = try b.area(try b.objectCode("DEPARE"), &.{&ring}, &.{ .{ .code = try b.attributeCode("DRVAL1"), .value = "5" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "10" } });
        _ = try b.point(try b.objectCode("LIGHTS"), .{ .lon = lon, .lat = lat }, &.{
            .{ .code = try b.attributeCode("COLOUR"), .value = "3" },
            .{ .code = try b.attributeCode("LITCHR"), .value = "2" },
            .{ .code = try b.attributeCode("SECTR1"), .value = "100" },
            .{ .code = try b.attributeCode("SECTR2"), .value = "260" },
            .{ .code = try b.attributeCode("SCAMIN"), .value = scamin },
        });
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const path = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &tmp.sub_path, name });
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try b.write(a, null) });
        const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.ChartLost;
        defer tile57.freeBytes(pm);
        const chart: *tile57.Chart = try .openBytes(try a.dupe(u8, pm), .pmtiles, null);
        defer chart.deinit();
        const archives = [_]tile57.compose.ChartArchive{.{ .reader = chart.pmtilesReader().?, .cov = chart.decodedCoverage().? }};
        const src = (try tile57.compose.ComposeSource.open(testing.allocator, &archives, null)) orelse return error.NoCoverage;
        defer src.deinit();
        for (5..12) |zoom| {
            const z: u8 = @intCast(zoom);
            const home = tile.tileAt(lon, lat, z);
            const below = try Rings.of(a, src, z, home.x, home.y);
            const above = try Rings.of(a, src, z, home.x, home.y - 1);
            if (below.near + below.far > 0) shown += 1 else hidden += 1;
            const same = (below.near > 0) == (above.near > 0) and (below.far > 0) == (above.far > 0) and
                (below.vz == null) == (above.vz == null) and @abs((below.vz orelse 0) - (above.vz orelse 0)) < 1e-4;
            if (same) continue;
            std.debug.print("SCAMIN {s}, zoom {d}: with the light {any}, north of it {any}\n", .{ scamin, z, below, above });
            wrong += 1;
        }
    }
    try testing.expect(shown > 0 and hidden > 0);
    try testing.expectEqual(0, wrong);
}
