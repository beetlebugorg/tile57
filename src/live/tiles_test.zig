//! A chart from its files and the archive of its bake are the same chart to a compositor.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT

const std = @import("std");
const t = std.testing;
const tile57 = @import("tile57");
const zipsrc = @import("zipsrc"); // the test archive writer
const Chart = tile57.Chart;
const Compose = tile57.compose.ComposeSource;
const s57 = tile57.formats.s57;
const tc = tile57.formats.s101.testchart;
const Settings = tile57.Mariner;
const io = std.Io.Threaded.global_single_threaded.io();

const middle = [2]f64{ -76.45, 38.95 };

/// A chart with a dangerous area, a buoy with a scale minimum, and a light with a leg that
/// goes over the edge of the chart.
fn chartData(a: std.mem.Allocator, name: []const u8, scale: i32, half: f64, depth: []const u8) ![]const u8 {
    const P = s57.write.Point;
    var b = try s57.write.Builder.init(a, .{ .dsnm = name, .edtn = "1", .updn = "0", .isdt = "20261221", .params = .{ .cscl = scale } });
    defer b.deinit();
    const box = struct {
        fn box(r: f64) [5]P {
            const w, const s, const e, const n = .{ middle[0] - r, middle[1] - r, middle[0] + r, middle[1] + r };
            return .{ .{ .lon = w, .lat = s }, .{ .lon = e, .lat = s }, .{ .lon = e, .lat = n }, .{ .lon = w, .lat = n }, .{ .lon = w, .lat = s } };
        }
    }.box;
    _ = try b.area(try b.objectCode("M_COVR"), &.{&box(half)}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&box(half)}, &.{ .{ .code = s57.ATTR_DRVAL1, .value = depth }, .{ .code = s57.ATTR_DRVAL2, .value = "30" } });
    _ = try b.area(try b.objectCode("OBSTRN"), &.{&box(half / 3)}, &.{ .{ .code = s57.ATTR_VALSOU, .value = "3" }, .{ .code = try b.attributeCode("WATLEV"), .value = "3" } });
    // A small danger, a thin one, and a short line, which are under two pixels far out.
    for ([_][2]f64{ .{ 0.0004, 0.0003 }, .{ half / 4, 0.0001 } }, [_]f64{ 0.7, 0.8 }) |size, up| {
        const w, const s, const e, const n = .{ middle[0] - half / 2, middle[1] + half * up, middle[0] - half / 2 + size[0], middle[1] + half * up + size[1] };
        _ = try b.area(try b.objectCode("OBSTRN"), &.{&[_]P{ .{ .lon = w, .lat = s }, .{ .lon = e, .lat = s }, .{ .lon = e, .lat = n }, .{ .lon = w, .lat = n }, .{ .lon = w, .lat = s } }}, &.{ .{ .code = s57.ATTR_VALSOU, .value = "2" }, .{ .code = try b.attributeCode("WATLEV"), .value = "3" } });
    }
    _ = try b.line(try b.objectCode("OBSTRN"), &.{ .{ .lon = middle[0] - half / 2, .lat = middle[1] - half * 0.7 }, .{ .lon = middle[0] - half / 2 + 0.0004, .lat = middle[1] - half * 0.7 } }, &.{.{ .code = try b.attributeCode("CATOBS"), .value = "10" }});
    _ = try b.point(try b.objectCode("BOYLAT"), .{ .lon = middle[0] + half / 2, .lat = middle[1] }, &.{
        .{ .code = try b.attributeCode("BOYSHP"), .value = "2" },
        .{ .code = try b.attributeCode("CATLAM"), .value = "1" },
        .{ .code = try b.attributeCode("COLOUR"), .value = "3" },
        .{ .code = try b.attributeCode("SCAMIN"), .value = "20000" },
    });
    _ = try b.point(try b.objectCode("LIGHTS"), .{ .lon = middle[0] + half / 2, .lat = middle[1] + half / 2 }, &.{
        .{ .code = try b.attributeCode("CATLIT"), .value = "1" },
        .{ .code = try b.attributeCode("COLOUR"), .value = "1" },
        .{ .code = try b.attributeCode("ORIENT"), .value = "271" },
        .{ .code = try b.attributeCode("VALNMR"), .value = "9" },
    });
    return b.write(a, null);
}

const Library = struct {
    arena: std.heap.ArenaAllocator,
    folder: t.TmpDir,
    /// First from the files, then from the bake.
    charts: [2][2]*Chart = undefined,

    const names = [2][]const u8{ "TS4WIDE1.000", "TS5FINE1.000" };

    fn init(l: *Library) !void {
        l.* = .{ .arena = .init(t.allocator), .folder = t.tmpDir(.{}) };
        const a = l.arena.allocator();
        for (names, [2]i32{ 45_000, 12_000 }, [2]f64{ 0.05, 0.02 }, [2][]const u8{ "20", "8" }, 0..) |name, scale, half, depth, i| {
            try tc.write(io, l.folder.dir, &.{.{ .name = name, .data = try chartData(a, name, scale, half, depth) }});
            const file = try l.path(name);
            l.charts[0][i] = try Chart.openTiles(io, file);
            const bytes = (try tile57.bake.chartBytes(file, null)) orelse return error.NoArchive;
            defer tile57.freeBytes(bytes);
            l.charts[1][i] = try Chart.openBytes(bytes, .pmtiles, null);
        }
    }

    fn deinit(l: *Library) void {
        for (l.charts) |both| for (both) |c| c.deinit();
        l.folder.cleanup();
        l.arena.deinit();
    }

    fn path(l: *Library, name: []const u8) ![]const u8 {
        return std.fs.path.join(l.arena.allocator(), &.{ ".zig-cache", "tmp", &l.folder.sub_path, name });
    }
};

fn compose(charts: [2]*Chart) !*Compose {
    var archives: [2]tile57.compose.ChartArchive = undefined;
    for (charts, &archives) |c, *x| x.* = .{ .reader = c.pmtilesReader() orelse return error.NoReader, .cov = c.decodedCoverage() orelse return error.NoCoverage };
    return (try Compose.open(t.allocator, &archives, null)) orelse error.NoChart;
}

const Hits = struct {
    a: std.mem.Allocator,
    text: std.ArrayList(u8) = .empty,

    fn add(ctx: ?*anyopaque, cls: [*]const u8, n: usize, attrs: [*]const u8, m: usize, cell: [*]const u8, k: usize) callconv(.c) void {
        const h: *Hits = @ptrCast(@alignCast(ctx.?));
        h.text.print(h.a, "{s} {s} {s}\n", .{ cls[0..n], attrs[0..m], cell[0..k] }) catch unreachable;
    }
};

/// All that a compositor answers, as one text.
fn answers(a: std.mem.Allocator, c: *Compose) ![]const u8 {
    var h: Hits = .{ .a = a };
    const lon, const lat = middle;
    try h.text.print(a, "zoom {d}..{d} deepest {d} scale {d} bounds {any}\n", .{ c.minz, c.loop_max, c.maxZoomAt(lon, lat), c.coarsestScale(lon - 0.05, lat - 0.05, lon + 0.05, lat + 0.05, 12), c.bounds });
    const cb: tile57.render.query.QueryCb = .{ .ctx = &h, .feature = Hits.add };
    const s: Settings = .{ .safety_contour = 10 };
    for ([_]f64{ 11, 13.5, 15 }) |zoom| {
        for ([_][2]f64{ .{ lon, lat }, .{ lon + 0.01, lat }, .{ lon + 0.04, lat + 0.03 } }) |at| {
            try tile57.compose.queryPoint(c, at[0], at[1], zoom, &s, &cb);
            try tile57.compose.queryAtLevel(c, at[0], at[1], zoom, @intFromFloat(zoom), &s, &cb);
            var free: [16]f32 = undefined;
            try tile57.compose.waterAround(c, at[0], at[1], zoom, 300, 0, &free);
            try h.text.print(a, "water {any}\n", .{free});
            try tile57.compose.waterAtLevel(c, at[0], at[1], zoom, @intFromFloat(zoom), 300, 0, &free);
            try h.text.print(a, "water {any}\n", .{free});
        }
        try h.text.print(a, "contour {any}\n", .{try tile57.compose.deeperContour(c, lon, lat, zoom, null, 400, 300, 10)});
        const picture = try tile57.compose.renderView(c, lon + 0.008, lat, zoom, 400, 300, .day, &s, .ppm, null);
        defer tile57.freeBytes(picture);
        try h.text.appendSlice(a, picture);
    }
    for (try tile57.compose.way(c, a, &.{ .{ .lon = lon - 0.06, .lat = lat, .port_m = 100, .starboard_m = 100 }, .{ .lon = lon + 0.06, .lat = lat, .port_m = 100, .starboard_m = 100 } }, .{ .safety_contour = 10, .height = null })) |f| {
        try h.text.print(a, "way {any} {d} {d} {d} {s} {s}\n", .{ f.kind, f.along, f.until, f.value, f.class, f.s57_json });
    }
    return h.text.items;
}

fn sameTiles(want: *Compose, got: *Compose) !usize {
    var n: usize = 0;
    for (0..18) |zoom| {
        const z: u8 = @intCast(zoom);
        // Wider than the charts, for the leg of the light.
        const from = tile57.tile.tileAt(middle[0] - 0.12, middle[1] + 0.06, z);
        const to = tile57.tile.tileAt(middle[0] + 0.06, middle[1] - 0.06, z);
        const step = @max(1, (to.x - from.x) / 12);
        var x = from.x;
        while (x <= to.x) : (x += step) {
            var y = from.y;
            while (y <= to.y) : (y += step) {
                const one = try want.tile(t.allocator, z, x, y);
                defer if (one.owned) if (one.tile) |b| t.allocator.free(b);
                const two = try got.tile(t.allocator, z, x, y);
                defer if (two.owned) if (two.tile) |b| t.allocator.free(b);
                errdefer std.debug.print("tile {d}/{d}/{d}\n", .{ z, x, y });
                try t.expectEqual(one.tile == null, two.tile == null);
                if (one.tile) |b| try t.expectEqualSlices(u8, b, two.tile.?);
                n += @intFromBool(one.tile != null);
            }
        }
    }
    return n;
}

test "a library of chart files answers as the one of their archives" {
    var l: Library = undefined;
    try l.init();
    defer l.deinit();
    defer tile57.setTilesMemory(768 << 20);
    const files, const baked = l.charts;
    const a = l.arena.allocator();
    const want = try compose(baked);
    defer want.deinit();
    const expected = try answers(a, want);
    // From the files only, and beside an archive. With no memory each chart goes at once.
    for ([_][2]*Chart{ files, .{ files[0], baked[1] }, .{ baked[0], files[1] } }) |charts| for ([_]usize{ 768 << 20, 0 }) |limit| {
        tile57.setTilesMemory(limit);
        const got = try compose(charts);
        defer got.deinit();
        try t.expectEqualStrings(expected, try answers(a, got));
        try t.expect(try sameTiles(want, got) > 200);
        if (limit == 0) try t.expectEqual(@as(usize, 0), tile57.tilesMemory());
    };
    for (files, baked) |x, y| {
        try t.expect(x.tilesError() == null);
        try t.expectEqual(y.nativeScale(), x.nativeScale());
        try t.expectEqualStrings(try (try y.report(a)).charts[0].source.?.json(a), try (try x.report(a)).charts[0].source.?.json(a));
        // The chart alone, without a compositor.
        const p = try y.renderView(middle[0], middle[1], 14, 300, 200, .day, &.{}, .ppm, null);
        defer tile57.freeBytes(p);
        const q = try x.renderView(middle[0], middle[1], 14, 300, 200, .day, &.{}, .ppm, null);
        defer tile57.freeBytes(q);
        try t.expectEqualSlices(u8, p, q);
    }
}

test "a tap or the water can be the first to ask for a chart" {
    var l: Library = undefined;
    try l.init();
    defer l.deinit();
    const c = try compose(l.charts[0]);
    defer c.deinit();
    for (l.charts[0]) |x| try t.expectEqual(@as(usize, 0), x.tiles.?.runs);
    var h: Hits = .{ .a = l.arena.allocator() };
    const s: Settings = .{ .safety_contour = 10 };
    try tile57.compose.queryPoint(c, middle[0], middle[1], 15, &s, &.{ .ctx = &h, .feature = Hits.add });
    try t.expect(std.mem.indexOf(u8, h.text.items, "OBSTRN") != null or std.mem.indexOf(u8, h.text.items, "bstruction") != null);
    tile57.trimCaches();
    try t.expectEqual(@as(usize, 0), tile57.tilesMemory());
    // Beside the dangerous area.
    var free: [8]f32 = undefined;
    try tile57.compose.waterAround(c, middle[0] + 0.0075, middle[1], 15, 2000, 0, &free);
    try t.expect(std.mem.min(f32, &free) < 100);
}

test "a chart from its files has no tile outside of the grid" {
    var l: Library = undefined;
    try l.init();
    defer l.deinit();
    const r = l.charts[0][0].pmtilesReader().?;
    for ([_][3]u32{ .{ 10, std.math.maxInt(u32), 0 }, .{ 10, 0, std.math.maxInt(u32) }, .{ 0, 1, 0 }, .{ 255, 0, 0 } }) |a| {
        try t.expect((try r.getTile(t.allocator, @intCast(a[0]), a[1], a[2])) == null);
        try t.expect(!try r.hasTile(@intCast(a[0]), a[1], a[2]));
    }
    try t.expectEqual(@as(usize, 0), l.charts[0][0].tiles.?.runs);
}

test "with memory for one chart the old one goes and the new one stays" {
    var l: Library = undefined;
    try l.init();
    defer l.deinit();
    defer tile57.setTilesMemory(768 << 20);
    const old, const new = l.charts[0];
    const at = tile57.tile.tileAt(middle[0], middle[1], 12);
    const get = struct {
        fn get(c: *Chart, x: u32, y: u32) !void {
            t.allocator.free((try c.pmtilesReader().?.getTile(t.allocator, 12, x, y)) orelse return);
        }
    }.get;
    var sizes: [2]usize = undefined;
    for ([_]*Chart{ new, old }, &sizes) |c, *size| {
        tile57.trimCaches();
        try get(c, at.x, at.y);
        try get(c, at.x + 2, at.y); // used once more after its rules ran
        size.* = tile57.tilesMemory();
    }
    // Room for each of the two with some tiles, and not for both.
    tile57.setTilesMemory(@max(sizes[0], sizes[1]) + @min(sizes[0], sizes[1]) / 2);
    try get(new, at.x, at.y + 2);
    try get(new, at.x + 1, at.y);
    try get(new, at.x, at.y + 1);
    try t.expectEqual(@as(usize, 2), new.tiles.?.runs);
    try get(old, at.x + 1, at.y);
    try t.expectEqual(@as(usize, 2), old.tiles.?.runs);
}

test "the places of the symbols of a chart stay when its rules go" {
    var l: Library = undefined;
    try l.init();
    defer l.deinit();
    const a = l.arena.allocator();
    defer tile57.setTilesMemory(768 << 20);
    const c = l.charts[0][1];
    const tiles = c.tiles.?;
    const maker = c.pmtilesReader().?.maker.?;
    const at = tile57.tile.tileAt(middle[0], middle[1], 14);
    _ = try maker.tile(maker.ctx, a, 14, at.x, at.y);
    try t.expectEqual(@as(usize, 1), tiles.runs);
    const first = try maker.signs(maker.ctx, a);
    // Room for the tiles and the places, and not for the chart.
    tile57.setTilesMemory(tiles.tile_size);
    try t.expect(tiles.ready == null);
    try t.expectEqualSlices(u8, first, try maker.signs(maker.ctx, a));
    try t.expectEqual(@as(usize, 1), tiles.runs);
    for (0..16) |n| {
        var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = n });
        const got = maker.signs(maker.ctx, failing.allocator()) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        failing.allocator().free(got);
        break;
    } else return error.NeverWorks;
    // With less room the places go before the tiles, and come again.
    tile57.setTilesMemory(tiles.tile_size - 1);
    try t.expect(tiles.area_bytes == null and tiles.made.count() == 1);
    tile57.setTilesMemory(768 << 20);
    try t.expectEqualSlices(u8, first, try maker.signs(maker.ctx, a));
    try t.expectEqual(@as(usize, 2), tiles.runs);
    // Another edition does not get the places of the old one.
    tile57.setTilesMemory(tiles.tile_size);
    const old = try chartData(a, Library.names[1], 12_000, 0.02, "8");
    try tc.write(io, l.folder.dir, &.{.{ .name = Library.names[1], .data = try chartData(a, Library.names[1], 12_000, 0.02, "2") }});
    for (0..2) |_| try t.expectError(error.SourceChanged, maker.signs(maker.ctx, a));
    try t.expectEqual(error.SourceChanged, c.tilesError().?);
    try tc.write(io, l.folder.dir, &.{.{ .name = Library.names[1], .data = old }});
    try t.expectEqualSlices(u8, first, try maker.signs(maker.ctx, a));
    try t.expect(c.tilesError() == null);
    tile57.trimCaches();
    try t.expectEqual(@as(usize, 0), tile57.tilesMemory());
}

fn ask(c: *Compose, out: *?anyerror) void {
    const at = tile57.tile.tileAt(middle[0], middle[1], 14);
    const got = c.tile(std.heap.smp_allocator, 14, at.x, at.y) catch |e| {
        out.* = e;
        return;
    };
    out.* = if (got.tile == null) error.NoTile else null;
    if (got.owned) if (got.tile) |b| std.heap.smp_allocator.free(b);
}

test "threads that ask for the same chart run its rules once" {
    var l: Library = undefined;
    try l.init();
    defer l.deinit();
    const c = try compose(l.charts[0]);
    defer c.deinit();
    var threads: [6]std.Thread = undefined;
    var results: [6]?anyerror = @splat(error.NotRun);
    for (&threads, &results) |*th, *r| th.* = try std.Thread.spawn(.{ .stack_size = 16 << 20 }, ask, .{ c, r });
    for (threads) |th| th.join();
    for (results) |r| if (r) |e| return e;
    try t.expectEqual(@as(usize, 1), l.charts[0][1].tiles.?.runs);
}

const V = tile57.render.vector;
const none = struct {
    fn fill(_: ?*anyopaque, _: *const V.CFeature, _: *const V.CWorldRings, _: V.CColor, _: c_int) callconv(.c) void {}
    fn stroke(_: ?*anyopaque, _: *const V.CFeature, _: *const V.CWorldRings, _: f32, _: f32, _: f32, _: V.CColor) callconv(.c) void {}
    fn symbol(_: ?*anyopaque, _: *const V.CFeature, _: V.CWorldPt, _: *const V.CLocalRings, _: V.CColor, _: c_int, _: f32, _: V.CRotAlign) callconv(.c) void {}
    fn text(_: ?*anyopaque, _: *const V.CFeature, _: V.CWorldPt, _: *const V.CLocalRings, _: V.CColor, _: V.CColor, _: f32, _: V.CRotAlign, _: i32) callconv(.c) void {}
};
const answer_count = 15;

/// Each way to ask the chart `c` alone, and the ones to draw the library `all`.
fn answer(a: std.mem.Allocator, i: usize, c: *Chart, all: *Compose) !void {
    const lon, const lat = middle;
    const at = tile57.tile.tileAt(lon, lat, 14);
    const s: Settings = .{};
    const cb = V.CSurface{ .ctx = null, .fill_area = none.fill, .stroke_line = none.stroke, .draw_symbol = none.symbol, .draw_text = none.text };
    var h: Hits = .{ .a = a };
    var free: [8]f32 = undefined;
    switch (i) {
        0 => tile57.freeBytes(try c.renderView(lon, lat, 14, 300, 200, .day, &s, .ppm, null)),
        1 => {
            var frame = try c.retainView(t.allocator, lon, lat, 14, 300, 200, .day, &s);
            frame.deinit();
        },
        2 => try c.renderSurfaceView(lon, lat, 14, 0, 300, 200, .day, &s, &cb),
        3 => (try c.renderGpuScene(lon, lat, 14, 300, 200, .day, &s, 1)).deinit(),
        4 => (try c.renderTileGpuScene(14, at.x, at.y, .day, &s, 1)).deinit(),
        5 => try c.renderSurfaceLabels(lon, lat, 14, 0, 300, 200, .day, &s, &cb),
        6 => try c.renderSurfaceTile(14, at.x, at.y, .day, &s, &cb),
        7 => try c.queryPoint(lon, lat, 14, &s, &.{ .ctx = &h, .feature = Hits.add }),
        8 => _ = try c.queryFeatures(a, lon, lat, 14),
        9 => try c.waterAround(lon, lat, 14, 100, 0, &free),
        10 => tile57.freeBytes(try c.renderAscii(lon, lat, 14, 40, 20, .day, &s, false)),
        // The fine chart is on the screen from zoom 15 on.
        11 => tile57.freeBytes(try tile57.compose.renderView(all, lon, lat, 15, 300, 200, .day, &s, .ppm, null)),
        12 => (try tile57.compose.renderGpuScene(all, lon, lat, 15, 300, 200, .day, &s, 1)).deinit(),
        13 => try tile57.compose.renderSurfaceView(all, lon, lat, 15, 0, 300, 200, .day, &s, &cb),
        14 => try tile57.compose.renderLabels(all, lon, lat, 15, 0, 300, 200, .day, &s, &cb),
        else => unreachable,
    }
}

test "a chart that fails gives its reason and no empty tile" {
    var l: Library = undefined;
    try l.init();
    defer l.deinit();
    const a = l.arena.allocator();
    const c = try compose(l.charts[0]);
    defer c.deinit();
    const fine = l.charts[0][1];
    const at = tile57.tile.tileAt(middle[0], middle[1], 14);
    const old = try chartData(a, Library.names[1], 12_000, 0.02, "8");
    // The next edition has another depth.
    try tc.write(io, l.folder.dir, &.{.{ .name = Library.names[1], .data = try chartData(a, Library.names[1], 12_000, 0.02, "2") }});
    try t.expectError(error.SourceChanged, c.tile(t.allocator, 14, at.x, at.y));
    try t.expectEqual(error.SourceChanged, fine.tilesError().?);
    try t.expect(l.charts[0][0].tilesError() == null);
    var h: Hits = .{ .a = a };
    try t.expectError(error.SourceChanged, tile57.compose.queryPoint(c, middle[0], middle[1], 15, null, &.{ .ctx = &h, .feature = Hits.add }));
    var free: [8]f32 = undefined;
    try t.expectError(error.SourceChanged, tile57.compose.waterAround(c, middle[0], middle[1], 15, 100, 0, &free));
    try t.expectError(error.SourceChanged, tile57.compose.deeperContour(c, middle[0], middle[1], 15, null, 100, 100, 10));
    for (0..answer_count) |i| {
        errdefer std.debug.print("answer {d}\n", .{i});
        if (answer(a, i, fine, c)) return error.LooksEmpty else |e| try t.expect(e == error.SourceChanged or e == error.TileGen);
    }
    const file = try l.path(Library.names[1]);
    try l.folder.dir.deleteFile(io, Library.names[1]);
    try t.expectError(error.FileNotFound, c.tile(t.allocator, 14, at.x, at.y));
    // The file is back, and the next call works.
    try tc.write(io, l.folder.dir, &.{.{ .name = Library.names[1], .data = old }});
    const got = try c.tile(t.allocator, 14, at.x, at.y);
    defer if (got.owned) t.allocator.free(got.tile.?);
    try t.expect(got.tile != null and fine.tilesError() == null);
    for (0..answer_count) |i| try answer(a, i, fine, c);
    // A file that is no chart fails at the open.
    try tc.write(io, l.folder.dir, &.{.{ .name = Library.names[1], .data = "no chart" }});
    if (Chart.openTiles(io, file)) |x| {
        x.deinit();
        return error.OpenedNoChart;
    } else |_| {}
}

fn openFromZip(set: *tile57.ZipSet, name: []const u8, out: *anyerror!*Chart) void {
    out.* = Chart.openTilesZip(set, name);
}

test "the charts of a ZIP answer as their archives, also after the ZIP handle is closed" {
    var l: Library = undefined;
    try l.init();
    defer l.deinit();
    defer tile57.setTilesMemory(768 << 20);
    const a = l.arena.allocator();
    var entries: [2]zipsrc.TestFile = undefined;
    for (Library.names, &entries) |name, *e| e.* = .{
        .name = try std.fmt.allocPrint(a, "ENC_ROOT/{s}/{s}", .{ std.fs.path.stem(name), name }),
        .data = try l.folder.dir.readFileAlloc(io, name, a, .unlimited),
        .deflate = true,
    };
    const file = try l.path("set.zip");
    try zipsrc.writeTestZip(a, io, file, &entries);
    // Both charts at the same time from one handle, and no memory to keep one.
    tile57.setTilesMemory(0);
    const set = try tile57.ZipSet.open(io, file);
    var opened: [2]anyerror!*Chart = @splat(error.NotRun);
    var threads: [2]std.Thread = undefined;
    for (&threads, &opened, entries) |*th, *o, e| th.* = try std.Thread.spawn(.{ .stack_size = 16 << 20 }, openFromZip, .{ set, e.name, o });
    for (threads) |th| th.join();
    try t.expectError(error.FileNotFound, Chart.openTilesZip(set, "ENC_ROOT/NONE.000"));
    set.release();
    const charts = [2]*Chart{ try opened[0], try opened[1] };
    defer for (charts) |c| c.deinit();
    const want = try compose(l.charts[1]);
    defer want.deinit();
    const got = try compose(charts);
    defer got.deinit();
    try t.expectEqualStrings(try answers(a, want), try answers(a, got));
    try t.expect(try sameTiles(want, got) > 200);

    // The ZIP goes, and another one comes to its place: no answer looks empty.
    const at = tile57.tile.tileAt(middle[0], middle[1], 14);
    try l.folder.dir.deleteFile(io, "set.zip");
    try t.expectError(error.FileNotFound, got.tile(t.allocator, 14, at.x, at.y));
    try t.expectEqual(error.FileNotFound, charts[1].tilesError().?);
    var next = entries;
    next[1].data = try chartData(a, Library.names[1], 12_000, 0.02, "2");
    try zipsrc.writeTestZip(a, io, file, &next);
    for (0..answer_count) |i| {
        errdefer std.debug.print("answer {d}\n", .{i});
        if (answer(a, i, charts[1], got)) return error.LooksEmpty else |_| {}
    }
    try l.folder.dir.writeFile(io, .{ .sub_path = "set.zip", .data = "no zip" });
    if (got.tile(t.allocator, 14, at.x, at.y)) |_| return error.LooksEmpty else |_| {}
    try zipsrc.writeTestZip(a, io, file, &entries);
    for (0..answer_count) |i| try answer(a, i, charts[1], got);
    try t.expect(charts[1].tilesError() == null);
}

test "a newer ZIP at the same path: an open chart gives an error, and a new one has the update" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    defer tile57.setTilesMemory(768 << 20);
    tile57.setTilesMemory(0);
    const file = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &tmp.sub_path, "set.zip" });
    const next = [_]zipsrc.TestFile{
        .{ .name = "A/TS5TEST1.000", .data = try tc.s57Base(a, .{}, true), .deflate = true },
        .{ .name = "A/TS5TEST1.001", .data = try tc.s57Update(a, .{ .update = 1 }, .adds), .deflate = true },
        .{ .name = "B/TS5TEST2.000", .data = try tc.s57Base(a, .{ .stem = "TS5TEST2" }, true), .deflate = true },
        .{ .name = "A/TS5TEST1.002", .data = try tc.s57Update(a, .{ .update = 2 }, .adds), .deflate = true },
    };
    // Before, the ZIP has no update 2. Both ZIPs have the other entries at the same place.
    try zipsrc.writeTestZip(a, io, file, next[0..3]);
    const set = try tile57.ZipSet.open(io, file);
    defer set.release();
    const old = try Chart.openTilesZip(set, next[0].name);
    defer old.deinit();
    const other = try Chart.openTilesZip(set, next[2].name);
    defer other.deinit();
    const view = try compose(.{ other, old });
    defer view.deinit();
    try zipsrc.writeTestZip(a, io, file, &next);
    if (answer(a, 0, old, view)) return error.OldAnswer else |_| {}
    try t.expect(old.tilesError() != null);
    // A chart with no change goes on, and the same handle opens the new files.
    const alone = try compose(.{ other, other });
    defer alone.deinit();
    try answer(a, 0, other, alone);
    const new = try Chart.openTilesZip(set, next[0].name);
    defer new.deinit();
    const r = (try new.report(a)).charts[0].source.?;
    try t.expect(r.complete());
    try t.expectEqual(@as(u32, 2), r.update);
    const now = try compose(.{ other, new });
    defer now.deinit();
    try answer(a, 0, new, now);

    // An update that is gone, with a later one: the report names it and does not count
    // the later one.
    try zipsrc.writeTestZip(a, io, file, &.{ next[0], next[3] });
    const gap = try Chart.openTilesZip(set, next[0].name);
    defer gap.deinit();
    const g = (try gap.report(a)).charts[0].source.?;
    try t.expect(!g.complete());
    try t.expectEqual(@as(u32, 0), g.update);

    try tmp.dir.deleteFile(io, "set.zip");
    try t.expectError(error.FileNotFound, Chart.openTilesZip(set, next[0].name));
}

test "a chart in a ZIP that lacks an update opens and names it, and an update alone does not open" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const file = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &tmp.sub_path, "set.zip" });
    try zipsrc.writeTestZip(a, io, file, &.{
        .{ .name = "TS5TEST1/TS5TEST1.000", .data = try tc.s57Base(a, .{}, true), .deflate = true },
        .{ .name = "TS5TEST1/TS5TEST1.002", .data = try tc.s57Update(a, .{ .update = 2 }, .adds), .deflate = true },
        .{ .name = "TS5TEST2/TS5TEST2.000", .data = try tc.s57Base(a, .{ .stem = "TS5TEST2" }, true), .deflate = true },
        .{ .name = "bad/TS5TEST3.000", .data = "no chart", .deflate = false },
    });
    const set = try tile57.ZipSet.open(io, file);
    defer set.release();
    const gap = try Chart.openTilesZip(set, "TS5TEST1/TS5TEST1.000");
    defer gap.deinit();
    const r = (try gap.report(a)).charts[0].source.?;
    try t.expect(!r.complete());
    try t.expectEqual(tile57.source.Reason.missing, r.unused[0].reason);
    try t.expectEqual(@as(u32, 1), r.unused[0].number);
    const whole = try Chart.openTilesZip(set, "TS5TEST2/TS5TEST2.000");
    defer whole.deinit();
    try t.expect((try whole.report(a)).charts[0].source.?.complete());
    try t.expectError(error.UpdateAsBase, Chart.openTilesZip(set, "TS5TEST1/TS5TEST1.002"));
    if (Chart.openTilesZip(set, "bad/TS5TEST3.000")) |x| {
        x.deinit();
        return error.OpenedNoChart;
    } else |_| {}
}

test "the rows of a ZIP are the rows of its folder, and a damaged entry has a reason" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    const file = try std.fs.path.join(a, &.{ root, "set.zip" });
    const entries = [_]zipsrc.TestFile{
        .{ .name = "TS5TEST2.000", .data = try tc.s57Base(a, .{ .stem = "TS5TEST2", .edition = "7" }, true), .deflate = true },
        .{ .name = "README.TXT", .data = "no chart", .deflate = false },
        .{ .name = "TS5TEST1.002", .data = try tc.s57Update(a, .{ .update = 2 }, .adds), .deflate = true },
        .{ .name = "TS5TEST1.000", .data = try tc.s57Base(a, .{}, true), .deflate = true },
        .{ .name = "TS5TEST3.000", .data = "no chart, and it stands as it is", .deflate = false },
    };
    try zipsrc.writeTestZip(a, io, file, &entries);
    for (entries) |e| try tmp.dir.writeFile(io, .{ .sub_path = e.name, .data = e.data });
    const set = try tile57.ZipSet.open(io, file);
    const inv = try tile57.inventory.ofZip(set);
    set.release();
    defer inv.deinit();
    const folder = try tile57.inventory.open(io, root);
    defer folder.deinit();
    try t.expectEqual(@as(usize, 4), inv.rows.len);
    try t.expectEqual(folder.rows.len, inv.rows.len);
    for (folder.rows, inv.rows) |want, got| {
        try t.expectEqualStrings(std.fs.path.basename(want.path), got.path);
        var same = got;
        same.path = want.path;
        try t.expectEqualDeep(want, same);
    }
    try t.expectEqualStrings("7", inv.rows[2].edition);
    try t.expectEqualStrings("2", inv.rows[1].update);
    try t.expect(inv.rows[2].bounds != null);

    // One wrong byte in an entry costs its own row and no other.
    const bytes = try tmp.dir.readFileAlloc(io, "set.zip", a, .unlimited);
    bytes[std.mem.indexOf(u8, bytes, "it stands").?] ^= 1;
    try tmp.dir.writeFile(io, .{ .sub_path = "bad.zip", .data = bytes });
    const at = try std.fs.path.join(a, &.{ root, "bad.zip" });
    const bad = try tile57.ZipSet.open(io, at);
    defer bad.release();
    const rows = try tile57.inventory.ofZip(bad);
    defer rows.deinit();
    try t.expectEqualStrings("ChecksumMismatch", rows.rows[3].reason);
    try t.expectEqualStrings("7", rows.rows[2].edition);

    // The rows are those of the ZIP that is there now.
    try zipsrc.writeTestZip(a, io, at, entries[2..4]);
    const now = try tile57.inventory.ofZip(bad);
    defer now.deinit();
    try t.expectEqual(@as(usize, 2), now.rows.len);
    try t.expectEqualStrings("2", now.rows[1].update);
}

test "a withdrawn chart from its files hides its older copy" {
    var l: Library = undefined;
    try l.init();
    defer l.deinit();
    const a = l.arena.allocator();
    const base = try tc.s101Base(a, .{ .edition = "2.0" });
    const cancel = tile57.source.Update{ .number = 1, .bytes = try tc.s101Update(a, .{ .edition = "0", .update = 1 }, .none) };
    const files: tile57.source.Files = .{ .name = "101TS00TEST1.000", .base = base, .looked = true, .updates = &.{cancel} };
    const live = try Chart.openTilesFiles(files, files.name);
    defer live.deinit();
    try t.expect((try live.report(a)).cancelled());
    try t.expect(live.decodedCoverage().?.cancelled);
    const alone = [_]tile57.compose.ChartArchive{.{ .reader = live.pmtilesReader().?, .cov = live.decodedCoverage().? }};
    try t.expectError(error.EachChartCancelled, Compose.open(t.allocator, &alone, null));
}

test "a chart outside of the world is lost with its reason (#157)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var folder = t.tmpDir(.{});
    defer folder.cleanup();
    // The place, whether the factor is damaged, and the error.
    for ([_]struct { f64, f64, bool, ?anyerror }{
        .{ -76.5, 38.9, true, error.OutsideWorld },
        .{ -76.5, -39, true, error.OutsideWorld },
        .{ 50, 5, true, error.OutsideWorld },
        .{ -60, 5, true, error.OutsideWorld },
        .{ 10, 86, false, error.NearPole },
        .{ 10, 88, false, error.NearPole },
        .{ 10, -89, false, error.NearPole },
        .{ 10, 85, false, null },
        .{ 179.9, 38.9, false, null },
        .{ -180, 38.9, false, null },
    }) |case| {
        const lon, const lat, const damaged, const lost = case;
        errdefer std.debug.print("the chart at {d} {d}\n", .{ lon, lat });
        const box = [4]f64{ lon, lat, lon + 0.1, lat + 0.1 };
        var b = try s57.write.Builder.init(a, .{ .dsnm = "TS5AWAY1.000", .edtn = "1", .updn = "0", .isdt = "20261221", .params = .{ .cscl = 12_000 } });
        const ring = [_]s57.write.Point{ .{ .lon = box[0], .lat = box[1] }, .{ .lon = box[2], .lat = box[1] }, .{ .lon = box[2], .lat = box[3] }, .{ .lon = box[0], .lat = box[3] }, .{ .lon = box[0], .lat = box[1] } };
        _ = try b.area(try b.objectCode("M_COVR"), &.{&ring}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
        _ = try b.area(try b.objectCode("DEPARE"), &.{&ring}, &.{ .{ .code = s57.ATTR_DRVAL1, .value = "5" }, .{ .code = s57.ATTR_DRVAL2, .value = "9" } });
        const data = try b.write(a, null);
        if (damaged) {
            // The factor of the coordinates, 10,000,000, with one byte damaged: each
            // coordinate comes out 4.7 times as large.
            const at = std.mem.indexOf(u8, data, &.{ 0x80, 0x96, 0x98, 0 }) orelse return error.NoFactor;
            data[at + 2] = 0x20;
        }
        try tc.write(io, folder.dir, &.{.{ .name = "TS5AWAY1.000", .data = data }});
        const file = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &folder.sub_path, "TS5AWAY1.000" });
        if (lost) |e| {
            try t.expectError(e, tile57.bake.chartBytes(file, null));
            try t.expectError(e, Chart.openTiles(io, file));
        } else {
            tile57.freeBytes((try tile57.bake.chartBytes(file, null)).?);
            (try Chart.openTiles(io, file)).deinit();
        }
    }
}

test "a second question about a place composes no tile, and has the same answer" {
    var l: Library = undefined;
    try l.init();
    defer l.deinit();
    for (l.charts) |both| {
        const c = try compose(both);
        defer c.deinit();
        const lon, const lat = middle;
        var first: [16]f32 = undefined;
        try tile57.compose.waterAround(c, lon, lat, 13.5, 64, 0, &first);
        const made = c.asked.made;
        try t.expect(made > 0);
        var next: [16]f32 = undefined;
        try tile57.compose.waterAround(c, lon, lat, 13.5, 64, 0, &next);
        try t.expectEqual(first, next);
        // The report of a tap reads the tile that its ripple had.
        var h: Hits = .{ .a = l.arena.allocator() };
        try tile57.compose.queryPoint(c, lon, lat, 13.5, null, &.{ .ctx = &h, .feature = Hits.add });
        const text = h.text.items;
        try t.expect(text.len > 0);
        try t.expectEqual(made, c.asked.made);
        // Many other places take its room, and then it is made again.
        for (0..8) |i| try tile57.compose.waterAround(c, lon + 0.2 * @as(f64, @floatFromInt(i + 1)), lat, 13.5, 64, 0, &next);
        const then = c.asked.made;
        h.text = .empty;
        try tile57.compose.queryPoint(c, lon, lat, 13.5, null, &.{ .ctx = &h, .feature = Hits.add });
        try t.expect(c.asked.made > then);
        try t.expectEqualStrings(text, h.text.items);
    }
}

test "questions from some threads at one time" {
    var l: Library = undefined;
    try l.init();
    defer l.deinit();
    const c = try compose(l.charts[1]);
    defer c.deinit();
    const Asker = struct {
        fn run(src: *Compose, seed: usize, bad: *std.atomic.Value(u32)) void {
            var want: [6][8]f32 = undefined;
            for (0..60) |i| {
                const k = (i * (seed + 1)) % 6;
                var out: [8]f32 = undefined;
                tile57.compose.waterAround(src, middle[0] + 0.03 * @as(f64, @floatFromInt(k)), middle[1], 14, 64, 0, &out) catch {
                    _ = bad.fetchAdd(1, .monotonic);
                    continue;
                };
                // The first thread asks for each place in turn, so it knows the answers.
                if (i < 6) want[k] = out;
                if (i >= 6 and seed == 0 and !std.meta.eql(want[k], out)) _ = bad.fetchAdd(1, .monotonic);
            }
        }
    };
    var bad: std.atomic.Value(u32) = .init(0);
    var threads: [4]std.Thread = undefined;
    for (&threads, 0..) |*x, i| x.* = try std.Thread.spawn(.{}, Asker.run, .{ c, i, &bad });
    for (threads) |x| x.join();
    try t.expectEqual(0, bad.load(.monotonic));
}

test "a tile that does not read is an error for each question and picture, and never open water" {
    var l: Library = undefined;
    try l.init();
    defer l.deinit();
    const good = l.charts[1];
    var bad: [2]*Chart = undefined;
    for (good, &bad) |g, *b| {
        const r = g.pmtilesReader().?;
        const bytes = try l.arena.allocator().dupe(u8, r.bytes);
        // The directories and the coverage stay whole, only the tiles are damaged.
        @memset(bytes[@intCast(r.header.tile_data_offset)..][0..@intCast(r.header.tile_data_length)], 0xaa);
        b.* = try Chart.openBytes(bytes, .pmtiles, null);
    }
    defer for (bad) |b| b.deinit();
    var silent: usize = 0;
    for ([_][2]*Chart{ good, bad }, 0..) |both, damaged| {
        const c = try compose(both);
        defer c.deinit();
        for (0..answer_count + 2) |i| {
            var arena: std.heap.ArenaAllocator = .init(t.allocator);
            defer arena.deinit();
            const a = arena.allocator();
            var h: Hits = .{ .a = a };
            var free: [4]f32 = @splat(-1);
            const s: Settings = .{};
            const got: anyerror!void = switch (i) {
                answer_count => tile57.compose.queryPoint(c, middle[0], middle[1], 15, &s, &.{ .ctx = &h, .feature = Hits.add }),
                answer_count + 1 => tile57.compose.waterAround(c, middle[0], middle[1], 15, 300, 0, &free),
                else => answer(a, i, both[1], c),
            };
            if (damaged == 0) {
                try got;
            } else if (got) |_| {
                silent += 1;
                std.debug.print("way {d} of answer: no error, water {any}, {d} bytes of report\n", .{ i, free, h.text.items.len });
            } else |_| {}
        }
    }
    try t.expectEqual(0, silent);
}
