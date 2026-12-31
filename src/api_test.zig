//! Tests of the public Zig API (`@import("tile57")`) for the functions that
//! the C API wraps. Each case has a good control beside it.

const std = @import("std");
const tile57 = @import("tile57");
const zipsrc = @import("zipsrc"); // the test archive writer
const testing = std.testing;

const sample = "bindings/go/testdata/US5MD1MC.000";

test {
    _ = @import("open_test.zig"); // each way to open a chart
    _ = @import("limit_test.zig"); // objects on the line between two charts
    _ = @import("meridian_test.zig"); // charts at the 180th meridian
    _ = @import("scale_gap_test.zig"); // a wide chart and a much finer one
    _ = @import("bake_revision_test.zig"); // the number of a bake
    _ = @import("tile_schema_test.zig"); // the tiles are as the docs say
}

fn testIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

/// tmpDir lives under the build root's .zig-cache; the calls take paths.
fn tmpPath(a: std.mem.Allocator, tmp: *std.testing.TmpDir) ![]u8 {
    return std.fs.path.join(a, &.{ ".zig-cache", "tmp", &tmp.sub_path });
}

fn exists(io: std.Io, path: []const u8) bool {
    std.Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

test "zip.list gives every entry, and a file that is not a zip fails" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(a, &tmp);
    const zp = try std.fs.path.join(a, &.{ dir, "t.zip" });
    try zipsrc.writeTestZip(a, io, zp, &.{
        .{ .name = "ENC_ROOT/A.TXT", .data = "note", .deflate = false },
        .{ .name = "ENC_ROOT/B.TXT", .data = "other note other note other note other note other note other note other note", .deflate = true },
    });
    const json = try tile57.zip.list(testing.allocator, io, zp);
    defer testing.allocator.free(json);
    try testing.expect(std.mem.indexOf(u8, json, "\"ENC_ROOT/A.TXT\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"ENC_ROOT/B.TXT\"") != null);

    const bad = try std.fs.path.join(a, &.{ dir, "not.zip" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = bad, .data = "not a zip file at all" });
    try testing.expectError(error.ZipNoEndRecord, tile57.zip.list(testing.allocator, io, bad));
}

test "zip.extract writes the named entries and leaves out a missing name" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(a, &tmp);
    const zp = try std.fs.path.join(a, &.{ dir, "t.zip" });
    try zipsrc.writeTestZip(a, io, zp, &.{.{ .name = "x/one.bin", .data = "one", .deflate = false }});
    var arc = try tile57.zip.Archive.open(a, io, zp);
    defer arc.deinit();
    const out1 = try std.fs.path.join(a, &.{ dir, "one.out" });
    const out2 = try std.fs.path.join(a, &.{ dir, "two.out" });
    const done = tile57.zip.extract(io, &arc, &.{ "x/one.bin", "x/missing.bin" }, &.{ out1, out2 }, null, null);
    try testing.expectEqual(@as(u32, 1), done);
    const got = try std.Io.Dir.cwd().readFileAlloc(io, out1, a, .unlimited);
    try testing.expectEqualStrings("one", got);
    try testing.expect(!exists(io, out2));
}

test "bake.zip and bake.zipCharts bake a chart out of a zip" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(a, &tmp);
    const cell = try std.Io.Dir.cwd().readFileAlloc(io, sample, a, .unlimited);
    const zp = try std.fs.path.join(a, &.{ dir, "set.zip" });
    try zipsrc.writeTestZip(a, io, zp, &.{.{ .name = "ENC_ROOT/US5MD1MC/US5MD1MC.000", .data = cell, .deflate = true }});

    const out_dir = try std.fs.path.join(a, &.{ dir, "out" });
    try testing.expectEqual(@as(usize, 1), try tile57.bake.zip(io, zp, out_dir, null, 1, null, null, null));

    var arc = try tile57.zip.Archive.open(a, io, zp);
    defer arc.deinit();
    const one = try std.fs.path.join(a, &.{ dir, "one.pmtiles" });
    const none = try std.fs.path.join(a, &.{ dir, "none.pmtiles" });
    const baked = tile57.bake.zipCharts(io, &arc, &.{ "ENC_ROOT/US5MD1MC/US5MD1MC.000", "ENC_ROOT/NOPE.000" }, &.{ one, none }, null, 1, null, null, null, .{ .aux = false });
    try testing.expectEqual(@as(usize, 1), baked);
    try testing.expect(exists(io, one));
}

test "a chart with one point on the other side of the earth does not stop a bake (#134)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(a, &tmp);
    const cell = try std.Io.Dir.cwd().readFileAlloc(io, sample, a, .unlimited);
    // One point of the sample, 38.9337814 N 76.4600946 W, at the date line. S-57
    // writes the latitude and then the longitude, as whole numbers.
    var point: [8]u8 = undefined;
    std.mem.writeInt(i32, point[0..4], 389337814, .little);
    std.mem.writeInt(i32, point[4..8], -764600946, .little);
    const at = std.mem.indexOf(u8, cell, &point) orelse return error.TestUnexpectedResult;
    const damaged = try a.dupe(u8, cell);
    std.mem.writeInt(i32, damaged[at + 4 ..][0..4], 1800000000, .little);

    const bad = try std.fs.path.join(a, &.{ dir, "DAMAGED.000" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = bad, .data = damaged });
    const o1 = try std.fs.path.join(a, &.{ dir, "bad.pmtiles" });
    const o2 = try std.fs.path.join(a, &.{ dir, "good.pmtiles" });
    // The next chart of the folder comes out.
    const baked = tile57.bake.chartsToFiles(io, &.{ bad, sample }, &.{ o1, o2 }, null, 1, null, null, null, .{ .aux = false });
    try testing.expectEqual(@as(usize, 1), baked);
    try testing.expect(!exists(io, o1));
    try testing.expect(exists(io, o2));
}

test "bake.sheetsToFiles and bake.zipSheets bake a sheet and leave out a bad one" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(a, &tmp);
    const kap = try tile57.raster.bakebsb.synthKap(a, 0, 0);
    const kp = try std.fs.path.join(a, &.{ dir, "S.KAP" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = kp, .data = kap });
    const bad = try std.fs.path.join(a, &.{ dir, "BAD.KAP" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = bad, .data = "BSB/NA=X\r\n" });

    // One folder for each archive, so the partition goes in `lib`.
    const lib = try std.fs.path.join(a, &.{ dir, "lib" });
    const o1 = try std.fs.path.join(a, &.{ lib, "S", "S.pmtiles" });
    const o2 = try std.fs.path.join(a, &.{ lib, "BAD", "BAD.pmtiles" });
    try std.Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(o1).?);
    try std.Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(o2).?);
    try testing.expectEqual(@as(usize, 1), tile57.bake.sheetsToFiles(io, &.{ kp, bad }, &.{ o1, o2 }, 2, null, null, null));
    try testing.expect(exists(io, o1));
    try testing.expect(!exists(io, o2));
    try testing.expect(exists(io, try std.fs.path.join(a, &.{ lib, "partition.tpart" })));

    const zp = try std.fs.path.join(a, &.{ dir, "kaps.zip" });
    try zipsrc.writeTestZip(a, io, zp, &.{.{ .name = "BSB_ROOT/S.KAP", .data = kap, .deflate = true }});
    var arc = try tile57.zip.Archive.open(a, io, zp);
    defer arc.deinit();
    const z1 = try std.fs.path.join(a, &.{ dir, "zlib", "S", "S.pmtiles" });
    try std.Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(z1).?);
    try testing.expectEqual(@as(usize, 1), tile57.bake.zipSheets(io, &arc, &.{ "BSB_ROOT/S.KAP", "BSB_ROOT/NOPE.KAP" }, &.{ z1, o2 }, 1, null, null, null));
    try testing.expect(exists(io, z1));
}

test "bake.partitionDebug covers a chart, and an empty folder has no geometry" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(a, &tmp);
    const root = try std.fs.path.join(a, &.{ dir, "ENC_ROOT" });
    try std.Io.Dir.cwd().createDirPath(io, root);
    const cell = try std.Io.Dir.cwd().readFileAlloc(io, sample, a, .unlimited);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fs.path.join(a, &.{ root, "US5MD1MC.000" }), .data = cell });
    const out = try std.fs.path.join(a, &.{ dir, "debug.pmtiles" });
    try testing.expect(try tile57.bake.partitionDebug(io, std.heap.c_allocator, root, out, 0, 12, -1) >= 1);
    try testing.expect(exists(io, out));

    const empty = try std.fs.path.join(a, &.{ dir, "EMPTY" });
    try std.Io.Dir.cwd().createDirPath(io, empty);
    try testing.expectError(error.NoGeometry, tile57.bake.partitionDebug(io, std.heap.c_allocator, empty, out, 0, 12, -1));
}

test "bake.assets gives every asset, and a missing catalogue fails" {
    const io = testIo();
    var as = try tile57.bake.assets(io, testing.allocator, "");
    defer as.deinit(testing.allocator);
    try testing.expect(as.colortables.len > 0 and as.linestyles.len > 0);
    try testing.expect(as.sprite_json.len > 0 and as.sprite_png.len > 0);
    try testing.expect(as.pattern_json.len > 0 and as.pattern_png.len > 0);
    if (tile57.bake.assets(io, testing.allocator, "/nonexistent/tile57/catalogue")) |got| {
        var g = got;
        g.deinit(testing.allocator);
        return error.TestUnexpectedResult;
    } else |_| {}
}

test "inventory.open lists a chart, and a missing path fails" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(a, &tmp);
    const cell = try std.Io.Dir.cwd().readFileAlloc(io, sample, a, .unlimited);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fs.path.join(a, &.{ dir, "US5MD1MC.000" }), .data = cell });
    const inv = try tile57.inventory.open(io, dir);
    defer inv.deinit();
    try testing.expectEqual(@as(usize, 1), inv.rows.len);
    try testing.expectEqual(tile57.inventory.FileKind.source, inv.rows[0].kind);
    try testing.expectEqualStrings("US5MD1MC", inv.rows[0].name);

    // A path that does not exist holds no chart.
    if (tile57.inventory.open(io, "/nonexistent/tile57/path")) |none| {
        defer none.deinit();
        try testing.expectEqual(@as(usize, 0), none.rows.len);
    } else |_| {}
}

test "a chart of an older bake is outdated, and a chart of today is not" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(a, &tmp);
    const today = try std.fs.path.join(a, &.{ dir, "a.pmtiles" });
    const older = try std.fs.path.join(a, &.{ dir, "b.pmtiles" });
    const baked = try a.dupe(u8, (try tile57.bake.chartBytes(sample, null)) orelse return error.NoArchive);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = today, .data = baked });
    // An older bake wrote no number. The other key keeps the length of the text.
    const at = std.mem.indexOf(u8, baked, "\"bake\":").?;
    @memcpy(baked[at..][0..6], "\"none\"");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = older, .data = baked });

    const inv = try tile57.inventory.open(io, dir);
    defer inv.deinit();
    try testing.expectEqual(@as(usize, 2), inv.rows.len);
    for ([_][]const u8{ today, older }, inv.rows, [_]bool{ false, true }) |path, row, outdated| {
        try testing.expectEqual(tile57.inventory.FileKind.baked, row.kind);
        try testing.expectEqual(outdated, row.outdated);
        const c = try tile57.Chart.openFile(io, path, null);
        defer c.deinit();
        try testing.expectEqual(outdated, c.isOutdated());
    }
}

test "aux.Reader gives a referenced file, and null for a name it does not hold" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(a, &tmp);
    const auxfiles = @import("auxfiles");
    _ = try auxfiles.writeDir(io, a, dir, &.{.{ .name = "US5MD1MC.TXT", .bytes = "a caution note" }});
    var r = (try tile57.aux.Reader.open(io, testing.allocator, dir)).?;
    defer r.deinit();
    const got = (try r.get(io, "US5MD1MC.TXT")).?;
    try testing.expectEqualStrings("a caution note", got.bytes);
    try testing.expectEqualStrings("text/plain", got.mime);
    try testing.expect((try r.get(io, "NOPE.TXT")) == null);

    // A folder with no manifest references nothing.
    const bare = try std.fs.path.join(a, &.{ dir, "bare" });
    try std.Io.Dir.cwd().createDirPath(io, bare);
    try testing.expect((try tile57.aux.Reader.open(io, testing.allocator, bare)) == null);
}

const V = tile57.render.vector;

const Count = struct {
    var calls: usize = 0;
    fn fill(_: ?*anyopaque, _: *const V.CFeature, _: *const V.CWorldRings, _: V.CColor, _: c_int) callconv(.c) void {
        calls += 1;
    }
    fn stroke(_: ?*anyopaque, _: *const V.CFeature, _: *const V.CWorldRings, _: f32, _: f32, _: f32, _: V.CColor) callconv(.c) void {
        calls += 1;
    }
    fn symbol(_: ?*anyopaque, _: *const V.CFeature, _: V.CWorldPt, _: *const V.CLocalRings, _: V.CColor, _: c_int, _: f32, _: V.CRotAlign) callconv(.c) void {
        calls += 1;
    }
    fn text(_: ?*anyopaque, _: *const V.CFeature, _: V.CWorldPt, _: *const V.CLocalRings, _: V.CColor, _: V.CColor, _: f32, _: V.CRotAlign, _: i32) callconv(.c) void {
        calls += 1;
    }
};

test "render.mltTile draws a baked tile, and paints nothing for bytes that do not decode" {
    const pm = (try tile57.bake.chartBytes(sample, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    var r = try tile57.pmtiles.Reader.init(testing.allocator, pm);
    defer r.deinit();

    const cb = V.CSurface{ .ctx = null, .fill_area = Count.fill, .stroke_line = Count.stroke, .draw_symbol = Count.symbol, .draw_text = Count.text };
    const settings = tile57.render.resolve.Settings{};
    // The biggest tile of the root directory: it has content to draw.
    _ = try r.getCompressed(0, 0, 0);
    var best: ?tile57.pmtiles.Entry = null;
    for (r.root) |e| {
        if (e.run_length == 0) continue;
        if (best == null or e.length > best.?.length) best = e;
    }
    const at = tile57.pmtiles.tileIdToZxy(best.?.tile_id).?;
    const tile = (try r.getTile(testing.allocator, at.z, at.x, at.y)) orelse return error.NoTile;
    defer testing.allocator.free(tile);
    Count.calls = 0;
    try tile57.render.mltTile(tile, at.z, at.x, at.y, .day, &settings, &cb);
    try testing.expect(Count.calls > 0);

    Count.calls = 0;
    try tile57.render.mltTile(&[_]u8{ 0, 1, 2, 3 }, 14, 4680, 6260, .day, &settings, &cb);
    try testing.expectEqual(@as(usize, 0), Count.calls);
}

/// Counts the safety contour lines: a depth area strokes at priority 24.
fn safetyStroke(_: ?*anyopaque, f: *const V.CFeature, _: *const V.CWorldRings, _: f32, _: f32, _: f32, _: V.CColor) callconv(.c) void {
    if (f.display_priority == 24 and std.mem.eql(u8, std.mem.span(f.cls), "DEPARE")) Count.calls += 1;
}

test "one baked tile draws the safety contour of each mariner" {
    const pm = (try tile57.bake.chartBytes(sample, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    var r = try tile57.pmtiles.Reader.init(testing.allocator, pm);
    defer r.deinit();
    // The tile of the depth contour of 9.1 m, between DRVAL1 5.4 and 9.1.
    const z = 14;
    const at = tile57.tile.lonLatToWorld(-76.4267287, 38.9394418);
    const n: f64 = 1 << z;
    const x: u32 = @intFromFloat(at[0] * n);
    const y: u32 = @intFromFloat(at[1] * n);
    const tile = (try r.getTile(testing.allocator, z, x, y)) orelse return error.NoTile;
    defer testing.allocator.free(tile);

    const none = struct {
        fn fill(_: ?*anyopaque, _: *const V.CFeature, _: *const V.CWorldRings, _: V.CColor, _: c_int) callconv(.c) void {}
        fn symbol(_: ?*anyopaque, _: *const V.CFeature, _: V.CWorldPt, _: *const V.CLocalRings, _: V.CColor, _: c_int, _: f32, _: V.CRotAlign) callconv(.c) void {}
        fn text(_: ?*anyopaque, _: *const V.CFeature, _: V.CWorldPt, _: *const V.CLocalRings, _: V.CColor, _: V.CColor, _: f32, _: V.CRotAlign, _: i32) callconv(.c) void {}
    };
    const cb = V.CSurface{ .ctx = null, .fill_area = none.fill, .stroke_line = safetyStroke, .draw_symbol = none.symbol, .draw_text = none.text };
    // 9.1 is the contour, and 7 has no contour, so the next deeper one shows.
    // No depth of the chart is 60 m or more.
    for ([_]f64{ 9.1, 7, 60 }, [_]bool{ true, true, false }) |safety, shows| {
        const settings = tile57.render.resolve.Settings{ .safety_contour = safety };
        Count.calls = 0;
        try tile57.render.mltTile(tile, z, x, y, .day, &settings, &cb);
        try testing.expectEqual(shows, Count.calls > 0);
    }
}

test "style.fontCovers and style.labelFontCovers" {
    const font = tile57.render.font.notosans;
    try testing.expect(try tile57.style.fontCovers(testing.allocator, font, 'A'));
    try testing.expect(!try tile57.style.fontCovers(testing.allocator, font, 0xE000));
    try testing.expectError(error.InvalidCodepoint, tile57.style.fontCovers(testing.allocator, font, 0x110000));
    try testing.expectError(error.InvalidFont, tile57.style.fontCovers(testing.allocator, "not a font", 'A'));
    try testing.expect(try tile57.style.labelFontCovers(testing.allocator, 'A'));
    try testing.expectError(error.InvalidCodepoint, tile57.style.labelFontCovers(testing.allocator, 0x110000));
}

test "sprite.symbolRun draws a known run, and gives null for an unknown one" {
    const io = testIo();
    const img = (try tile57.sprite.symbolRun(io, testing.allocator, "", tile57.sprite.day_css, "SOUNDG11", 1)).?;
    defer testing.allocator.free(img.rgba);
    try testing.expect(img.w > 0 and img.h > 0);
    try testing.expectEqual(@as(usize, img.w) * img.h * 4, img.rgba.len);
    try testing.expect((try tile57.sprite.symbolRun(io, testing.allocator, "", tile57.sprite.day_css, "NOSUCHSYMBOL", 1)) == null);
}

test "trimCaches runs with no scene built" {
    tile57.trimCaches();
    tile57.trimCaches();
}

test "a scene follows the display: 1x, 2x, and 1x again give the scene of a fresh start" {
    const a = testing.allocator;
    const chart = try tile57.Chart.openFile(testIo(), sample, null);
    defer chart.deinit();
    const pm = (try tile57.bake.chartBytes(sample, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    const baked = try tile57.Chart.openBytes(pm, .pmtiles, null);
    defer baked.deinit();
    const src = (try tile57.compose.ComposeSource.open(a, &.{.{ .reader = baked.pmtilesReader().?, .cov = baked.decodedCoverage().? }}, null)) orelse return error.NoCoverage;
    defer src.deinit();
    const settings: tile57.render.resolve.Settings = .{};
    const Quads = struct {
        fn of(c: ?*tile57.Chart, s: *tile57.compose.ComposeSource, m: *const tile57.render.resolve.Settings, ratio: f64) ![]u8 {
            const made = if (c) |one|
                try one.renderGpuScene(-76.4828, 38.9764, 15.25, 640, 420, .day, m, ratio)
            else
                try tile57.compose.renderGpuScene(s, -76.4828, 38.9764, 15.25, 640, 420, .day, m, ratio);
            defer made.deinit();
            return testing.allocator.dupe(u8, std.mem.sliceAsBytes(made.scene.quads));
        }
    };
    for ([_]?*tile57.Chart{ chart, null }) |one| {
        var fresh: [2][]u8 = .{ &.{}, &.{} };
        defer for (fresh) |f| a.free(f);
        for (&fresh, [_]f64{ 1, 2 }) |*f, ratio| {
            tile57.trimCaches();
            f.* = try Quads.of(one, src, &settings, ratio);
            try testing.expect(f.len > 0);
        }
        // The control: the two sheets have the symbols at different places.
        try testing.expect(!std.mem.eql(u8, fresh[0], fresh[1]));
        tile57.trimCaches();
        for ([_]usize{ 0, 1, 1, 0, 1 }) |i| {
            const got = try Quads.of(one, src, &settings, @floatFromInt(i + 1));
            defer a.free(got);
            try testing.expectEqualSlices(u8, fresh[i], got);
        }
    }
}

test "charts and compositions on threads of their own, at more ratios than are kept, give the scenes of one thread" {
    const a = testing.allocator;
    const ratios = [_]f64{ 1, 1.25, 1.5, 1.75, 2, 2.5, 3 };
    const Want = [ratios.len][]u8;
    const Draw = struct {
        composed: bool,
        want: *Want,
        /// The first ratio of a comparison, or null to write `want`.
        first: ?usize = null,
        fault: ?anyerror = null,

        fn all(d: *@This()) void {
            d.run() catch |err| {
                d.fault = err;
            };
        }
        fn run(d: *@This()) !void {
            const gpa = testing.allocator;
            const pm = (try tile57.bake.chartBytes(sample, null)) orelse return error.NoArchive;
            defer tile57.freeBytes(pm);
            const chart = try tile57.Chart.openBytes(pm, .pmtiles, null);
            defer chart.deinit();
            const src = (try tile57.compose.ComposeSource.open(gpa, &.{.{ .reader = chart.pmtilesReader().?, .cov = chart.decodedCoverage().? }}, null)) orelse return error.NoCoverage;
            defer src.deinit();
            for (0..if (d.first == null) ratios.len else 2 * ratios.len) |n| {
                const i = ((d.first orelse 0) + n) % ratios.len;
                const made = if (d.composed)
                    try tile57.compose.renderGpuScene(src, -76.4828, 38.9764, 15.25, 320, 240, .day, &.{}, ratios[i])
                else
                    try chart.renderGpuScene(-76.4828, 38.9764, 15.25, 320, 240, .day, &.{}, ratios[i]);
                defer made.deinit();
                const got = std.mem.sliceAsBytes(made.scene.quads);
                if (d.first == null) {
                    if (got.len == 0) return error.EmptyScene;
                    d.want[i] = try gpa.dupe(u8, got);
                } else if (!std.mem.eql(u8, d.want[i], got)) return error.AnotherScene;
            }
        }
    };
    var want: [2]Want = @splat(@splat(&.{}));
    defer for (want) |w| for (w) |one| a.free(one);
    for (&want, 0..) |*w, k| {
        var d: Draw = .{ .composed = k == 1, .want = w };
        try d.run();
    }
    var draws: [4]Draw = undefined;
    var threads: [draws.len]std.Thread = undefined;
    var started: usize = 0;
    {
        defer for (threads[0..started]) |t| t.join();
        for (&draws, &threads, 0..) |*d, *t, i| {
            d.* = .{ .composed = i % 2 == 1, .want = &want[i % 2], .first = i * 2 };
            t.* = try std.Thread.spawn(.{}, Draw.all, .{d});
            started += 1;
        }
    }
    for (draws) |d| if (d.fault) |err| return err;
}

const QueryClasses = struct {
    var seen: [8][16]u8 = undefined;
    var n: usize = 0;
    fn onFeature(_: ?*anyopaque, cls: [*]const u8, cls_len: usize, _: [*]const u8, _: usize, _: [*]const u8, _: usize) callconv(.c) void {
        if (n == seen.len or cls_len > 16) return;
        @memset(&seen[n], 0);
        @memcpy(seen[n][0..cls_len], cls[0..cls_len]);
        n += 1;
    }
    fn has(name: []const u8) bool {
        for (seen[0..n]) |s| if (std.mem.eql(u8, std.mem.sliceTo(&s, 0), name)) return true;
        return false;
    }
};

test "enc.Builder writes a cell that bakes, and the archive holds its features" {
    const a = testing.allocator;
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "TEST01.000", .isdt = "20261221", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    _ = try b.point(try b.objectCode("LIGHTS"), .{ .lon = -76.48, .lat = 38.97 }, &.{
        .{ .code = try b.attributeCode("COLOUR"), .value = "3" },
        .{ .code = try b.attributeCode("VALNMR"), .value = "10" },
    });
    _ = try b.area(try b.objectCode("DEPARE"), &.{&.{
        .{ .lon = -76.5, .lat = 38.9 }, .{ .lon = -76.4, .lat = 38.9 }, .{ .lon = -76.4, .lat = 39.0 },
        .{ .lon = -76.5, .lat = 39.0 }, .{ .lon = -76.5, .lat = 38.9 },
    }}, &.{ .{ .code = try b.attributeCode("DRVAL1"), .value = "5" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "10" } });
    _ = try b.area(try b.objectCode("M_COVR"), &.{&.{
        .{ .lon = -76.5, .lat = 38.9 }, .{ .lon = -76.4, .lat = 38.9 }, .{ .lon = -76.4, .lat = 39.0 },
        .{ .lon = -76.5, .lat = 39.0 }, .{ .lon = -76.5, .lat = 38.9 },
    }}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    const bytes = try b.write(a, null);
    defer a.free(bytes);

    const io = testIo();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(a, &tmp);
    defer a.free(dir);
    const path = try std.fs.path.join(a, &.{ dir, "TEST01.000" });
    defer a.free(path);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });

    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    const chart = try tile57.Chart.openBytes(pm, .pmtiles, null);
    defer chart.deinit();
    const cb: tile57.render.query.QueryCb = .{ .ctx = null, .feature = &QueryClasses.onFeature };
    QueryClasses.n = 0;
    try chart.queryPoint(-76.48, 38.97, 15, null, &cb);
    try testing.expect(QueryClasses.has("LIGHTS"));
    try testing.expect(QueryClasses.has("DEPARE"));
    // The same place has water around it, and a point outside the cell has none.
    var far: [8]f32 = undefined;
    try chart.waterAround(-76.48, 38.97, 15, 10, 0, &far);
    for (far) |f| try testing.expectEqual(@as(f32, 10), f);
    try chart.waterAround(-70.0, 30.0, 15, 10, 0, &far);
    for (far) |f| try testing.expectEqual(@as(f32, 0), f);
    try testing.expectError(error.InvalidView, chart.waterAround(-76.48, 38.97, 15, std.math.nan(f64), 0, &far));
    // The control: a point outside the cell has no feature.
    QueryClasses.n = 0;
    try chart.queryPoint(-70.0, 30.0, 15, null, &cb);
    try testing.expect(!QueryClasses.has("LIGHTS"));
}

// S-52 PresLib 10.8, rule 7: a pick reports only what the display shows.
test "a pick with the settings of the view names only what the view shows" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(a, &.{ try tmpPath(a, &tmp), "TS5PICK0.000" });
    try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = path, .data = try (try tile57.enc.Description.parse(a,
        \\{"description":1,"name":"TS5PICK0","scale":12000,"features":[
        \\{"id":"c1","class":"M_COVR","prim":"area","geometry":[[[-76.5,38.9],[-76.4,38.9],[-76.4,39.0],[-76.5,39.0],[-76.5,38.9]]],"attrs":{"CATCOV":"1"}},
        \\{"id":"d1","class":"DEPARE","prim":"area","geometry":[[[-76.5,38.9],[-76.4,38.9],[-76.4,39.0],[-76.5,39.0],[-76.5,38.9]]],"attrs":{"DRVAL1":"5","DRVAL2":"10"}},
        \\{"id":"n1","class":"M_NPUB","prim":"area","geometry":[[[-76.5,38.9],[-76.4,38.9],[-76.4,39.0],[-76.5,39.0],[-76.5,38.9]]],"attrs":{"INFORM":"A note"}},
        \\{"id":"r1","class":"RESARE","prim":"area","geometry":[[[-76.5,38.9],[-76.4,38.9],[-76.4,39.0],[-76.5,39.0],[-76.5,38.9]]],"attrs":{"RESTRN":"1"}},
        \\{"id":"b1","class":"BOYLAT","prim":"point","geometry":[[-76.48,38.97]],"attrs":{"BOYSHP":"2","CATLAM":"1","COLOUR":"4","OBJNAM":"Seven","PERSTA":"--0301","PEREND":"--1201"}},
        \\{"id":"s1","class":"SBDARE","prim":"point","geometry":[[-76.46,38.97]],"attrs":{"NATSUR":"4"}}]}
    , null)).write(a, null) });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    const chart = try tile57.Chart.openBytes(pm, .pmtiles, null);
    defer chart.deinit();
    const cb: tile57.render.query.QueryCb = .{ .ctx = null, .feature = &QueryClasses.onFeature };
    const Settings = tile57.render.resolve.Settings;
    const buoy = -76.48;
    const seabed = -76.46;
    const summer: Settings = .{ .date_view = "20260715" };
    for ([_]struct { lon: f64, m: ?Settings, class: []const u8, there: bool }{
        .{ .lon = buoy, .m = null, .class = "BOYLAT", .there = true },
        .{ .lon = buoy, .m = summer, .class = "BOYLAT", .there = true },
        .{ .lon = buoy, .m = .{ .date_view = "20260115" }, .class = "BOYLAT", .there = false },
        // With its name off, the buoy itself still shows.
        .{ .lon = buoy, .m = .{ .text_names = false }, .class = "BOYLAT", .there = true },
        .{ .lon = buoy, .m = .{ .display_standard = false }, .class = "BOYLAT", .there = false },
        // The area has no line and no sign, and its color shows.
        .{ .lon = buoy, .m = .{ .display_standard = false }, .class = "DEPARE", .there = true },
        .{ .lon = seabed, .m = null, .class = "SBDARE", .there = true },
        .{ .lon = seabed, .m = .{ .display_other = true }, .class = "SBDARE", .there = true },
        .{ .lon = seabed, .m = .{ .display_other = false }, .class = "SBDARE", .there = false },
        // Nobody may anchor here. The area has a limit and a sign, both far from here.
        .{ .lon = seabed, .m = null, .class = "RESARE", .there = true },
        .{ .lon = seabed, .m = .{}, .class = "RESARE", .there = true },
        .{ .lon = seabed, .m = .{ .display_standard = false }, .class = "RESARE", .there = false },
        // The note of an area answers, also with the limits of such areas off.
        .{ .lon = seabed, .m = .{ .display_other = true }, .class = "M_NPUB", .there = true },
    }, 0..) |row, i| {
        QueryClasses.n = 0;
        try chart.queryPoint(row.lon, 38.97, 15, if (row.m) |*m| m else null, &cb);
        testing.expectEqual(row.there, QueryClasses.has(row.class)) catch |e| {
            std.debug.print("row {d}: {s}\n", .{ i, row.class });
            return e;
        };
    }
}

test "a pick far from a light with sectors does not name it" {
    const a = testing.allocator;
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "TEST01.000", .isdt = "20261221", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    // The leg at 0 degrees from the sea goes south from the light.
    _ = try b.point(try b.objectCode("LIGHTS"), .{ .lon = -76.48, .lat = 38.97 }, &.{
        .{ .code = try b.attributeCode("COLOUR"), .value = "3" },
        .{ .code = try b.attributeCode("VALNMR"), .value = "3" },
        .{ .code = try b.attributeCode("SECTR1"), .value = "0" },
        .{ .code = try b.attributeCode("SECTR2"), .value = "90" },
    });
    const ring = [_]tile57.enc.Point{
        .{ .lon = -76.5, .lat = 38.9 }, .{ .lon = -76.4, .lat = 38.9 }, .{ .lon = -76.4, .lat = 39.0 },
        .{ .lon = -76.5, .lat = 39.0 }, .{ .lon = -76.5, .lat = 38.9 },
    };
    _ = try b.area(try b.objectCode("DEPARE"), &.{&ring}, &.{ .{ .code = try b.attributeCode("DRVAL1"), .value = "5" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "10" } });
    _ = try b.area(try b.objectCode("M_COVR"), &.{&ring}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    const bytes = try b.write(a, null);
    defer a.free(bytes);

    const io = testIo();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(a, &tmp);
    defer a.free(dir);
    const path = try std.fs.path.join(a, &.{ dir, "TEST01.000" });
    defer a.free(path);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });

    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    const chart = try tile57.Chart.openBytes(pm, .pmtiles, null);
    defer chart.deinit();
    const cb: tile57.render.query.QueryCb = .{ .ctx = null, .feature = &QueryClasses.onFeature };
    QueryClasses.n = 0;
    try chart.queryPoint(-76.48, 38.97, 15, null, &cb);
    try testing.expect(QueryClasses.has("LIGHTS"));
    // On the long leg, 1 km from the light
    QueryClasses.n = 0;
    try chart.queryPoint(-76.48, 38.961, 15, null, &cb);
    try testing.expect(QueryClasses.has("DEPARE"));
    try testing.expect(!QueryClasses.has("LIGHTS"));
}

test "a line over the radar covers the limit of an area only with a radar picture" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // S-52 PresLib 10.3.4.2. The fence has the priority 9 and is over the radar. The
    // limit of the practice area has 12 and is under it.
    for ([_]bool{ true, false }) |fence| {
        var b = try tile57.enc.Builder.init(a, .{ .dsnm = "RADAR001.000", .isdt = "20261223", .params = .{ .cscl = 12000 } });
        const sea = [_]tile57.enc.Point{
            .{ .lon = 10.0, .lat = 50.0 },  .{ .lon = 10.02, .lat = 50.0 }, .{ .lon = 10.02, .lat = 50.01 },
            .{ .lon = 10.0, .lat = 50.01 }, .{ .lon = 10.0, .lat = 50.0 },
        };
        const limit = [_]tile57.enc.Point{
            .{ .lon = 10.005, .lat = 50.002 }, .{ .lon = 10.015, .lat = 50.002 }, .{ .lon = 10.015, .lat = 50.008 },
            .{ .lon = 10.005, .lat = 50.008 }, .{ .lon = 10.005, .lat = 50.002 },
        };
        _ = try b.area(try b.objectCode("M_COVR"), &.{&sea}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
        _ = try b.area(try b.objectCode("DEPARE"), &.{&sea}, &.{ .{ .code = try b.attributeCode("DRVAL1"), .value = "5" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "10" } });
        _ = try b.area(try b.objectCode("MIPARE"), &.{&limit}, &.{});
        // Each fence crosses the limit at a small angle, so it meets dashes and gaps.
        if (fence) for (0..8) |i| {
            const lon = 10.0055 + 0.001 * @as(f64, @floatFromInt(i));
            _ = try b.line(try b.objectCode("FNCLNE"), &.{ .{ .lon = lon, .lat = 50.0019 }, .{ .lon = lon + 0.001, .lat = 50.0021 } }, &.{.{ .code = try b.attributeCode("CONVIS"), .value = "1" }});
        };
        const bytes = try b.write(a, null);
        const live = try tile57.Chart.openBytes(bytes, .auto, null);
        defer live.deinit();
        const path = try std.fs.path.join(a, &.{ try tmpPath(a, &tmp), "RADAR001.000" });
        try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = path, .data = bytes });
        const archive = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
        defer tile57.freeBytes(archive);
        const baked = try tile57.Chart.openBytes(archive, .pmtiles, null);
        defer baked.deinit();
        for ([_]*tile57.Chart{ live, baked }) |c| {
            var views: [2][]const u8 = undefined;
            for (&views, [_]bool{ false, true }) |*v, radar| {
                const settings: tile57.Mariner = .{ .radar_overlay = radar };
                const p = try c.renderView(10.01, 50.005, 15, 512, 512, .day, &settings, .png, null);
                defer tile57.freeBytes(p);
                v.* = try a.dupe(u8, p);
            }
            try testing.expectEqual(fence, !std.mem.eql(u8, views[0], views[1]));
        }
    }
}

test "Chart.queryFeatures gives the index of each feature, also with equal attributes" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "SAME01.000", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    const obstrn = try b.objectCode("OBSTRN");
    const attrs = [_]tile57.enc.Attr{ .{ .code = try b.attributeCode("VALSOU"), .value = "2" }, .{ .code = try b.attributeCode("WATLEV"), .value = "3" } };
    // Features 0 and 1 are at one position, and feature 2 is away from them.
    const here = tile57.enc.Point{ .lon = 10.005, .lat = 50.005 };
    const there = tile57.enc.Point{ .lon = 10.015, .lat = 50.005 };
    for ([_]tile57.enc.Point{ here, here, there }) |p| _ = try b.point(obstrn, p, &attrs);
    _ = try b.area(try b.objectCode("M_COVR"), &.{&.{
        .{ .lon = 10.0, .lat = 50.0 },  .{ .lon = 10.02, .lat = 50.0 }, .{ .lon = 10.02, .lat = 50.01 },
        .{ .lon = 10.0, .lat = 50.01 }, .{ .lon = 10.0, .lat = 50.0 },
    }}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    const bytes = try b.write(a, null);
    defer a.free(bytes);

    const chart = try tile57.Chart.openBytes(bytes, .auto, null);
    defer chart.deinit();
    try expectObstructions(&.{ 0, 1 }, try chart.queryFeatures(arena, here.lon, here.lat, 15));
    try expectObstructions(&.{2}, try chart.queryFeatures(arena, there.lon, there.lat, 15));
    // The control: a point away from each obstruction.
    try expectObstructions(&.{}, try chart.queryFeatures(arena, 10.01, 50.002, 15));

    // An archive has no index: the two equal features give one hit.
    const io = testIo();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(arena, &.{ try tmpPath(arena, &tmp), "SAME01.000" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    const baked = try tile57.Chart.openBytes(pm, .pmtiles, null);
    defer baked.deinit();
    try expectObstructions(&.{null}, try baked.queryFeatures(arena, here.lon, here.lat, 15));
}

test "Chart.queryFeaturesWith gives the soundings of a feature, and finds one past its SCAMIN" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "DEEP01.000", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    _ = try b.soundings(&.{ .{ 10.005, 50.005, 4.7 }, .{ 10.006, 50.005, 12 } }, &.{
        .{ .code = try b.attributeCode("SCAMIN"), .value = "10000" },
        .{ .code = try b.attributeCode("QUASOU"), .value = "4" },
    });
    const bytes = try b.write(a, null);
    defer a.free(bytes);
    const chart = try tile57.Chart.openBytes(bytes, .auto, null);
    defer chart.deinit();

    const hits = try chart.queryFeatures(arena, 10.005, 50.005, 16);
    try testing.expectEqual(1, hits.len);
    try testing.expectEqual(18, hits[0].display_priority);
    var at_point: usize = 0;
    for (hits[0].soundings) |s| if (s.hit) {
        at_point += 1;
        try testing.expectApproxEqAbs(4.7, s.depth_m, 1e-6);
        try testing.expect(s.low_acc and !s.swept);
    };
    try testing.expectEqual(1, at_point);
    // At a small scale the SCAMIN hides the soundings, and the option finds them.
    try testing.expectEqual(0, (try chart.queryFeatures(arena, 10.005, 50.005, 14)).len);
    try testing.expectEqual(1, (try chart.queryFeaturesWith(arena, 10.005, 50.005, 14, .{ .ignore_scamin = true })).len);
}

test "a chart of NOAA in whole feet has the contours of the paper chart" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // 12 ft is 3.6576 m, and NOAA cuts it off to 3.6.
    const foot = 0.3048;
    const Case = struct { agen: u16 = 550, contours: [3][]const u8, feet: bool };
    for ([_]Case{
        .{ .contours = .{ "1.8", "3.6", "5.4" }, .feet = true },
        // One contour that is no whole foot: the numbers can be true meters.
        .{ .contours = .{ "2", "3.6", "5.4" }, .feet = false },
        // Two contours are too few to tell.
        .{ .contours = .{ "1.8", "3.6", "3.6" }, .feet = false },
        // Another producer
        .{ .agen = 540, .contours = .{ "1.8", "3.6", "5.4" }, .feet = false },
    }) |c| {
        errdefer std.debug.print("producer {d}, contours {s} {s} {s}\n", .{ c.agen, c.contours[0], c.contours[1], c.contours[2] });
        var b = try tile57.enc.Builder.init(a, .{ .dsnm = "FEET01.000", .agen = c.agen, .params = .{ .cscl = 12000 } });
        defer b.deinit();
        const drval1 = try b.attributeCode("DRVAL1");
        const drval2 = try b.attributeCode("DRVAL2");
        const all = [_]tile57.enc.Point{ .{ .lon = 10, .lat = 50 }, .{ .lon = 10.02, .lat = 50 }, .{ .lon = 10.02, .lat = 50.02 }, .{ .lon = 10, .lat = 50.02 }, .{ .lon = 10, .lat = 50 } };
        _ = try b.area(try b.objectCode("M_COVR"), &.{&all}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
        // Two areas share the edge in the middle. It is the safety contour between them.
        const n1 = try b.node(tile57.formats.s57.RCNM_VC, .{ .lon = 10.01, .lat = 50 });
        const n2 = try b.node(tile57.formats.s57.RCNM_VC, .{ .lon = 10.01, .lat = 50.02 });
        const mid = try b.edge(n1, n2, &.{});
        const west = try b.edge(n2, n1, &.{ .{ .lon = 10, .lat = 50.02 }, .{ .lon = 10, .lat = 50 } });
        const east = try b.edge(n2, n1, &.{ .{ .lon = 10.02, .lat = 50.02 }, .{ .lon = 10.02, .lat = 50 } });
        const on = struct {
            fn on(id: u32) tile57.formats.s57.SpatialRef {
                return .{ .name = .{ .rcnm = tile57.formats.s57.RCNM_VE, .rcid = id }, .ornt = 1, .usag = 1, .mask = 255 };
            }
        }.on;
        _ = try b.feature(try b.objectCode("DEPARE"), 3, &.{ on(mid), on(west) }, &.{ .{ .code = drval1, .value = c.contours[0] }, .{ .code = drval2, .value = "3.6" } });
        _ = try b.feature(try b.objectCode("DEPARE"), 3, &.{ on(mid), on(east) }, &.{ .{ .code = drval1, .value = "3.6" }, .{ .code = drval2, .value = c.contours[2] } });
        _ = try b.line(try b.objectCode("DEPCNT"), &.{ .{ .lon = 10.002, .lat = 50.015 }, .{ .lon = 10.008, .lat = 50.015 } }, &.{.{ .code = try b.attributeCode("VALDCO"), .value = "3.6" }});
        // A sounding stays: a chart in feet can have a survey in meters.
        _ = try b.soundings(&.{.{ 10.005, 50.012, 3.6 }}, &.{});
        const bytes = try b.write(arena, null);
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const path = try std.fs.path.join(arena, &.{ try tmpPath(arena, &tmp), "FEET01.000" });
        try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = path, .data = bytes });
        const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
        defer tile57.freeBytes(pm);
        var r = try tile57.pmtiles.Reader.init(a, pm);
        defer r.deinit();

        const z = 13;
        const w = tile57.tile.lonLatToWorld(10.01, 50.01);
        const n: f64 = 1 << z;
        const raw = (try r.getTile(arena, z, @intFromFloat(w[0] * n), @intFromFloat(w[1] * n))) orelse return error.NoTile;
        var deepest: f64 = 0; // DRVAL1 of the deeper area
        var line: f64 = 0;
        var safety: f64 = 0; // the thick line
        var label: []const u8 = "";
        var sounding: []const u8 = "";
        var stated: usize = 0;
        for (try tile57.mlt.decode(arena, raw)) |layer| for (layer.features) |f| for (f.properties) |p| {
            if (std.mem.eql(u8, p.key, "drval1")) deepest = @max(deepest, switch (p.value) {
                .float => |v| v,
                .double => |v| v,
                else => return error.OtherType,
            });
            if (std.mem.eql(u8, p.key, "valdco")) line = p.value.double;
            if (std.mem.eql(u8, p.key, "safety_hi")) safety = p.value.double;
            if (std.mem.eql(u8, p.key, "safcon_ft")) label = p.value.string;
            if (std.mem.eql(u8, p.key, "sym_s_ft")) sounding = p.value.string;
            // The report of a tap has the text of the cell.
            if (std.mem.eql(u8, p.key, "s57")) {
                if (std.mem.find(u8, p.value.string, "\"DRVAL1\":\"3.6\"") != null) stated += 1;
                // A host that shows feet takes the foot from here.
                for ([_][]const u8{ "DRVAL1", "DRVAL2", "VALDCO" }) |acronym| {
                    const depth = try std.fmt.allocPrint(arena, "\"{s}\":\"3.6\"", .{acronym});
                    if (std.mem.find(u8, p.value.string, depth) == null) continue;
                    const foot_of = try std.fmt.allocPrint(arena, "{s},\"{s}_FT\":\"12\"", .{ depth, acronym });
                    try testing.expectEqual(c.feet, std.mem.find(u8, p.value.string, foot_of) != null);
                }
                try testing.expect(std.mem.find(u8, p.value.string, "3.65") == null);
            }
        };
        errdefer std.debug.print("area {d}, line {d}, thick line {d}, label {s}, sounding {s}, stated {d}\n", .{ deepest, line, safety, label, sounding, stated });
        // A mariner who sets 12 ft gets this contour, and not the next deeper one.
        try testing.expectEqual(c.feet, line >= 12 * foot);
        try testing.expectEqual(c.feet, deepest >= @as(f32, 12 * foot));
        try testing.expectEqual(c.feet, safety >= 12 * foot);
        try testing.expect(safety > 3);
        try testing.expectApproxEqAbs(@as(f64, if (c.feet) 12 * foot else 3.6), line, 1e-9);
        try testing.expectEqualStrings(if (c.feet) "SAFCON21,SAFCON12" else "SAFCON21,SAFCON11", label);
        try testing.expectEqualStrings("SOUNDS11,SOUNDS01", sounding);
        try testing.expect(stated > 0);
    }
}

test "the contour of 360 ft has its number" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "FEET01.000", .agen = 550, .params = .{ .cscl = 12000 } });
    defer b.deinit();
    const all = [_]tile57.enc.Point{ .{ .lon = 10, .lat = 50 }, .{ .lon = 10.02, .lat = 50 }, .{ .lon = 10.02, .lat = 50.02 }, .{ .lon = 10, .lat = 50.02 }, .{ .lon = 10, .lat = 50 } };
    _ = try b.area(try b.objectCode("M_COVR"), &.{&all}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    const valdco = try b.attributeCode("VALDCO");
    // 60, 120, 360, and 420 ft
    for ([_][]const u8{ "18.2", "36.5", "109.7", "128" }, 0..) |value, i| {
        const lat = 50.002 + 0.004 * @as(f64, @floatFromInt(i));
        _ = try b.line(try b.objectCode("DEPCNT"), &.{ .{ .lon = 10.002, .lat = lat }, .{ .lon = 10.008, .lat = lat } }, &.{.{ .code = valdco, .value = value }});
    }
    const bytes = try b.write(arena, null);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(arena, &.{ try tmpPath(arena, &tmp), "FEET01.000" });
    try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = path, .data = bytes });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    var r = try tile57.pmtiles.Reader.init(a, pm);
    defer r.deinit();
    const z = 13;
    const w = tile57.tile.lonLatToWorld(10.005, 50.01);
    const n: f64 = 1 << z;
    const raw = (try r.getTile(arena, z, @intFromFloat(w[0] * n), @intFromFloat(w[1] * n))) orelse return error.NoTile;
    var feet: []const u8 = "";
    var metres: []const u8 = "";
    for (try tile57.mlt.decode(arena, raw)) |layer| {
        if (!std.mem.eql(u8, layer.name, "point_symbols")) continue;
        for (layer.features) |f| {
            var here = false;
            for (f.properties) |p| {
                if (std.mem.eql(u8, p.key, "valdco") and p.value.double == 109.728) here = true;
            }
            if (here) for (f.properties) |p| {
                if (std.mem.eql(u8, p.key, "safcon_ft")) feet = p.value.string;
                if (std.mem.eql(u8, p.key, "safcon")) metres = p.value.string;
            };
        }
    }
    try testing.expectEqualStrings("SAFCON83,SAFCON06,SAFCON90", feet);
    try testing.expectEqualStrings("SAFCON81,SAFCON00,SAFCON99", metres);
}

test "each survey of a NOAA chart in whole feet has the soundings of the paper chart" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const Survey = struct { date: []const u8 = "", source: []const u8 = "", depths: []const f64, want: []const f64 };
    const surveys = [_]Survey{
        // 7, 8, 10 to 14, and 30 ft. A half foot of 1.5 stays, and a rock that dries 2 ft has them.
        .{
            .date = "2004",
            .source = "US,US,graph,Chart A",
            .depths = &.{ 2.1, 2.4, 3, 3.3, 3.6, 3.9, 4.2, 9.1, 0.4, -0.6 },
            .want = &.{ 2.1336, 2.4384, 3.048, 3.3528, 3.6576, 3.9624, 4.2672, 9.144, 0.4, -0.6096 },
        },
        // The same source of another date, in meters: 5 m is no whole foot.
        .{ .date = "2019", .source = "US,US,graph,Chart A", .depths = &.{ 5, 5.4, 5.7, 6, 6.4, 6.7, 7, 7.3, 7.6 }, .want = &.{ 5, 5.4, 5.7, 6, 6.4, 6.7, 7, 7.3, 7.6 } },
        // Seven different depths are too few, also when one comes two times.
        .{ .date = "2004", .source = "US,US,graph,H-1", .depths = &.{ 18.2, 18.5, 18.8, 19.2, 19.5, 19.8, 20.1, 20.1 }, .want = &.{ 18.2, 18.5, 18.8, 19.2, 19.5, 19.8, 20.1, 20.1 } },
        // No source and no date: these can be of many surveys.
        .{ .depths = &.{ 10, 10.3, 10.6, 10.9, 11.2, 11.5, 11.8, 12.1 }, .want = &.{ 10, 10.3, 10.6, 10.9, 11.2, 11.5, 11.8, 12.1 } },
    };
    for ([_]u16{ 550, 540 }) |agen| {
        var b = try tile57.enc.Builder.init(a, .{ .dsnm = "FEET01.000", .agen = agen, .params = .{ .cscl = 12000 } });
        defer b.deinit();
        const all = [_]tile57.enc.Point{ .{ .lon = 10, .lat = 50 }, .{ .lon = 10.02, .lat = 50 }, .{ .lon = 10.02, .lat = 50.02 }, .{ .lon = 10, .lat = 50.02 }, .{ .lon = 10, .lat = 50 } };
        _ = try b.area(try b.objectCode("M_COVR"), &.{&all}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
        var want: std.ArrayList(f64) = .empty;
        for (surveys, 0..) |s, row| {
            const attrs = [_]tile57.formats.s57.Attr{ .{ .code = try b.attributeCode("SORDAT"), .value = s.date }, .{ .code = try b.attributeCode("SORIND"), .value = s.source } };
            // Two objects hold one survey.
            for ([_][]const f64{ s.depths[0..4], s.depths[4..] }, 0..) |part, half| {
                const at = try arena.alloc([3]f64, part.len);
                for (part, at, 0..) |d, *q, i| q.* = .{ 10.001 + 0.001 * @as(f64, @floatFromInt(i + 6 * half)), 50.005 + 0.002 * @as(f64, @floatFromInt(row)), d };
                _ = try b.soundings(at, if (s.source.len > 0) &attrs else &.{});
            }
            try want.appendSlice(arena, if (agen == 550) s.want else s.depths);
        }
        const bytes = try b.write(arena, null);
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const path = try std.fs.path.join(arena, &.{ try tmpPath(arena, &tmp), "FEET01.000" });
        try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = path, .data = bytes });
        const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
        defer tile57.freeBytes(pm);
        var r = try tile57.pmtiles.Reader.init(a, pm);
        defer r.deinit();

        // One tile has the whole chart.
        const z = 11;
        const w = tile57.tile.lonLatToWorld(10.01, 50.01);
        const n: f64 = 1 << z;
        const raw = (try r.getTile(arena, z, @intFromFloat(w[0] * n), @intFromFloat(w[1] * n))) orelse return error.NoTile;
        var got: std.ArrayList(f64) = .empty;
        var thirty: []const u8 = "";
        for (try tile57.mlt.decode(arena, raw)) |layer| {
            if (!std.mem.eql(u8, layer.name, "soundings")) continue;
            for (layer.features) |f| {
                var depth: f64 = 0;
                var label: []const u8 = "";
                for (f.properties) |p| {
                    if (std.mem.eql(u8, p.key, "depth")) depth = p.value.double;
                    if (std.mem.eql(u8, p.key, "sym_s_ft")) label = p.value.string;
                }
                try got.append(arena, depth);
                if (depth > 9 and depth < 9.5) thirty = label;
            }
        }
        std.mem.sort(f64, got.items, {}, std.sort.asc(f64));
        std.mem.sort(f64, want.items, {}, std.sort.asc(f64));
        errdefer std.debug.print("producer {d}\n got {any}\nwant {any}\n", .{ agen, got.items, want.items });
        try testing.expectEqual(want.items.len, got.items.len);
        for (want.items, got.items) |x, y| try testing.expectApproxEqAbs(x, y, 1e-9);
        try testing.expectEqualStrings(if (agen == 550) "SOUNDS13,SOUNDS00" else "SOUNDS12,SOUNDS09", thirty);
    }
}

test "a chart of NOAA in feet and its neighbor in meters each keep their own contours" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // The same water, 3.6 m to 5.4 m, lies on both sides of the border at 10.01 east.
    var charts: [2]*tile57.Chart = undefined;
    var archives: [2]tile57.compose.ChartArchive = undefined;
    for ([_]f64{ 10, 10.01 }, [_][]const u8{ "1.8", "2" }, [_][]const u8{ "FEET01.000", "METER1.000" }, 0..) |west, other, name, i| {
        var b = try tile57.enc.Builder.init(a, .{ .dsnm = name, .agen = 550, .params = .{ .cscl = 12000 } });
        defer b.deinit();
        const box = struct {
            fn box(lon: f64, south: f64, north: f64) [5]tile57.enc.Point {
                return .{ .{ .lon = lon, .lat = south }, .{ .lon = lon + 0.01, .lat = south }, .{ .lon = lon + 0.01, .lat = north }, .{ .lon = lon, .lat = north }, .{ .lon = lon, .lat = south } };
            }
        }.box;
        const drval1 = try b.attributeCode("DRVAL1");
        const drval2 = try b.attributeCode("DRVAL2");
        _ = try b.area(try b.objectCode("M_COVR"), &.{&box(west, 50, 50.02)}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
        _ = try b.area(try b.objectCode("DEPARE"), &.{&box(west, 50, 50.015)}, &.{ .{ .code = drval1, .value = "3.6" }, .{ .code = drval2, .value = "5.4" } });
        _ = try b.area(try b.objectCode("DEPARE"), &.{&box(west, 50.015, 50.02)}, &.{ .{ .code = drval1, .value = other }, .{ .code = drval2, .value = "3.6" } });
        const bytes = try b.write(arena, null);
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const path = try std.fs.path.join(arena, &.{ try tmpPath(arena, &tmp), name });
        try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = path, .data = bytes });
        const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
        defer tile57.freeBytes(pm);
        charts[i] = try tile57.Chart.openBytes(pm, .pmtiles, null);
        archives[i] = .{ .reader = charts[i].pmtilesReader().?, .cov = charts[i].decodedCoverage().? };
    }
    defer for (charts) |c| c.deinit();
    const src = (try tile57.compose.ComposeSource.open(a, &archives, null)) orelse return error.NoCoverage;
    defer src.deinit();
    const view = struct {
        fn view(from: *tile57.compose.ComposeSource, lon: f64, safety: f64) ![]u8 {
            return tile57.compose.renderView(from, lon, 50.007, 14, 64, 64, .day, &.{ .safety_contour = safety, .four_shade_water = false }, .png, null);
        }
    }.view;
    // 3 m: safe on both sides. 4 m: safe on none.
    const safe = try view(src, 10.005, 3);
    defer tile57.freeBytes(safe);
    const unsafe = try view(src, 10.005, 4);
    defer tile57.freeBytes(unsafe);
    try testing.expect(!std.mem.eql(u8, safe, unsafe));
    // 12 ft: safe in the chart in feet. The chart in meters has only 3.6 m, which is less.
    const feet = try view(src, 10.005, 3.6576);
    defer tile57.freeBytes(feet);
    try testing.expectEqualSlices(u8, safe, feet);
    const metres = try view(src, 10.015, 3.6576);
    defer tile57.freeBytes(metres);
    try testing.expectEqualSlices(u8, unsafe, metres);
}

test "Chart.queryFeaturesWith at the zoom of a map hides a feature at the scale of its latitude" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "MAPS01.000", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    _ = try b.point(try b.objectCode("BOYSPP"), .{ .lon = 10.005, .lat = 60.005 }, &.{
        .{ .code = try b.attributeCode("BOYSHP"), .value = "4" },
        .{ .code = try b.attributeCode("SCAMIN"), .value = "22000" },
    });
    const bytes = try b.write(a, null);
    defer a.free(bytes);
    const chart = try tile57.Chart.openBytes(bytes, .auto, null);
    defer chart.deinit();
    const Case = struct { denom: f64, want: usize };
    for ([_]Case{ .{ .denom = 21999, .want = 1 }, .{ .denom = 22000, .want = 1 }, .{ .denom = 22100, .want = 0 } }) |c| {
        const zoom = tile57.style.scaminDisplayZoom(c.denom, 60.005);
        const hits = try chart.queryFeaturesWith(arena, 10.005, 60.005, zoom, .{ .map = true });
        try testing.expectEqual(c.want, hits.len);
        if (hits.len > 0) try testing.expect(!hits[0].parts.line);
    }
}

test "a pick names the low accuracy of the position of a danger, with its mark on or off" {
    const a = testing.allocator;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testIo(), sample, a, .unlimited);
    defer a.free(bytes);
    var cell = try tile57.formats.s57.parseCell(a, bytes);
    defer cell.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const path = try std.fs.path.join(arena.allocator(), &.{ try tmpPath(arena.allocator(), &tmp), "US5MD1MC.000" });
    try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = path, .data = bytes });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    const chart = try tile57.Chart.openBytes(pm, .pmtiles, null);
    defer chart.deinit();

    const Find = struct {
        want: []const u8,
        found: bool = false,
        fn onFeature(ctx: ?*anyopaque, _: [*]const u8, _: usize, json: [*]const u8, json_len: usize, _: [*]const u8, _: usize) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            if (std.mem.indexOf(u8, json[0..json_len], self.want) != null) self.found = true;
        }
    };
    var n: usize = 0;
    for (cell.features) |f| {
        if (f.prim != 1 or (f.objl != 86 and f.objl != 153 and f.objl != 159)) continue;
        const q = cell.pointQuapos(f);
        if (!tile57.formats.s57.isLowAccuracyQuapos(q)) continue;
        const at = cell.pointGeometry(f) orelse return error.NoPlace;
        var find = Find{ .want = try std.fmt.allocPrint(arena.allocator(), "\"QUAPOS\":\"{d}\"", .{q}) };
        const cb: tile57.render.query.QueryCb = .{ .ctx = &find, .feature = &Find.onFeature };
        for ([_]bool{ false, true }) |on| {
            find.found = false;
            const m = tile57.render.resolve.Settings{ .data_quality = on };
            try chart.queryPoint(at.lon(), at.lat(), tile57.style.scaminDisplayZoom(12_000, at.lat()) + 1, &m, &cb);
            errdefer std.debug.print("{d}, {d}, data_quality {}\n", .{ at.lon(), at.lat(), on });
            try testing.expect(find.found);
        }
        n += 1;
    }
    try testing.expect(n > 0);
}

test "Chart.queryFeaturesWith follows the safety contour: a danger in safe water has no SCAMIN" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "SAFE01.000", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    // A danger at 2 m over water from 20 m, with a SCAMIN of 1:21,999.
    const danger = tile57.enc.Point{ .lon = 10.01, .lat = 50.005 };
    _ = try b.point(try b.objectCode("OBSTRN"), danger, &.{
        .{ .code = try b.attributeCode("VALSOU"), .value = "2" },
        .{ .code = try b.attributeCode("WATLEV"), .value = "3" },
        .{ .code = try b.attributeCode("SCAMIN"), .value = "21999" },
    });
    _ = try b.area(try b.objectCode("DEPARE"), &.{&.{
        .{ .lon = 10.0, .lat = 50.0 },  .{ .lon = 10.02, .lat = 50.0 }, .{ .lon = 10.02, .lat = 50.01 },
        .{ .lon = 10.0, .lat = 50.01 }, .{ .lon = 10.0, .lat = 50.0 },
    }}, &.{
        .{ .code = try b.attributeCode("DRVAL1"), .value = "20" },
        .{ .code = try b.attributeCode("DRVAL2"), .value = "30" },
    });
    const bytes = try b.write(a, null);
    defer a.free(bytes);
    var cell = try tile57.formats.s57.parseCell(a, bytes);
    defer cell.deinit();
    const chart = try tile57.Chart.openBytes(bytes, .auto, null);
    defer chart.deinit();

    // With a safety contour of 10 m the danger is in safe water, and it shows at each
    // scale. With 30 m it is in shallow water, and its SCAMIN is its smallest scale.
    // Zoom 15 is about 1:17,000, and zoom 12 about 1:136,000. With the scale minimum
    // off, it shows at each scale in both.
    for ([_]struct { contour: f64, zoom: f64, shows: bool, all: bool = false }{
        .{ .contour = 10, .zoom = 15, .shows = true },
        .{ .contour = 10, .zoom = 12, .shows = true },
        .{ .contour = 10, .zoom = 8, .shows = true },
        .{ .contour = 30, .zoom = 15, .shows = true },
        .{ .contour = 30, .zoom = 12, .shows = false },
        .{ .contour = 30, .zoom = 8, .shows = false },
        .{ .contour = 30, .zoom = 12, .shows = true, .all = true },
        .{ .contour = 30, .zoom = 8, .shows = true, .all = true },
        .{ .contour = 30, .zoom = 3, .shows = true, .all = true },
    }) |c| {
        errdefer std.debug.print("safety contour {d}, zoom {d}\n", .{ c.contour, c.zoom });
        const streams = try tile57.portray.cell(arena, &cell, "", .{ .safety_contour = c.contour });
        const hits = try chart.queryFeaturesWith(arena, danger.lon, danger.lat, c.zoom, .{
            .view = .{ .streams = streams, .safety_contour = c.contour },
            .ignore_scamin = c.all,
        });
        try expectObstructions(if (c.shows) &.{0} else &.{}, hits);
    }
}

test "a view answers for the limits of an unofficial chart and of a scale, and for the buoyage system" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]struct { name: []const u8, agen: u16, official: bool }{
        .{ .name = "GB5X01NE.000", .agen = 540, .official = true },
        .{ .name = "1B5X01NE.000", .agen = 540, .official = false },
        .{ .name = "GB5X01NE.000", .agen = 65535, .official = false },
    }) |c| {
        errdefer std.debug.print("chart {s}, producer {d}\n", .{ c.name, c.agen });
        var b = try tile57.enc.Builder.init(a, .{ .dsnm = c.name, .agen = c.agen, .params = .{ .cscl = 12000 } });
        defer b.deinit();
        const whole = [_]tile57.enc.Point{ .{ .lon = 10, .lat = 50 }, .{ .lon = 10.02, .lat = 50 }, .{ .lon = 10.02, .lat = 50.01 }, .{ .lon = 10, .lat = 50.01 }, .{ .lon = 10, .lat = 50 } };
        const east = [_]tile57.enc.Point{ .{ .lon = 10.01, .lat = 50 }, .{ .lon = 10.02, .lat = 50 }, .{ .lon = 10.02, .lat = 50.01 }, .{ .lon = 10.01, .lat = 50.01 }, .{ .lon = 10.01, .lat = 50 } };
        _ = try b.area(try b.objectCode("M_COVR"), &.{&whole}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
        _ = try b.area(try b.objectCode("M_NSYS"), &.{&whole}, &.{.{ .code = try b.attributeCode("MARSYS"), .value = "1" }});
        _ = try b.area(try b.objectCode("M_CSCL"), &.{&east}, &.{.{ .code = try b.attributeCode("CSCALE"), .value = "8000" }});
        const bytes = try b.write(arena, null);
        var cell = try tile57.formats.s57.parseCell(a, bytes);
        defer cell.deinit();
        const chart = try tile57.Chart.openBytes(bytes, .auto, null);
        defer chart.deinit();
        const streams = try tile57.portray.cell(arena, &cell, "", .{});
        for ([_]struct { lon: f64, limit: bool = false, scale: bool = false }{
            .{ .lon = 10, .limit = !c.official },
            .{ .lon = 10.005 },
            .{ .lon = 10.01, .scale = true },
        }) |at| {
            errdefer std.debug.print("longitude {d}\n", .{at.lon});
            var limit = false;
            var scale = false;
            for (try chart.queryFeaturesWith(arena, at.lon, 50.005, 14, .{ .view = .{ .streams = streams, .safety_contour = 30 } })) |h| {
                if (h.class.len > 0) continue;
                if (h.vg == 11060) limit = h.parts.line;
                if (h.vg == 21030) scale = h.parts.line;
            }
            try testing.expectEqual(at.limit, limit);
            try testing.expectEqual(at.scale, scale);
        }
        // A tap finds the buoyage system, and no line about the chart.
        var system = false;
        for (try chart.queryFeatures(arena, 10.005, 50.005, 14)) |h| {
            if (std.mem.eql(u8, h.class, "M_NSYS")) system = true;
        }
        try testing.expect(system);
        for (try chart.queryFeatures(arena, 10, 50.005, 14)) |h| try testing.expect(h.class.len > 0);
    }
}

fn expectObstructions(want: []const ?u32, hits: []const tile57.Chart.QueryHit) !void {
    var n: usize = 0;
    for (hits) |h| {
        if (!std.mem.eql(u8, h.class, "OBSTRN")) continue;
        try testing.expect(n < want.len);
        try testing.expectEqual(want[n], h.feature);
        try testing.expect(std.mem.indexOf(u8, h.attrs_json, "VALSOU") != null);
        n += 1;
    }
    try testing.expectEqual(want.len, n);
}

test "symbology.list gives every kind of item" {
    const gpa = std.testing.allocator;
    const json = try tile57.symbology.list(gpa);
    defer gpa.free(json);
    const parsed = try std.json.parseFromSlice(std.json.Value, gpa, json, .{});
    defer parsed.deinit();
    const o = parsed.value.object;
    try std.testing.expect(o.get("symbols").?.array.items.len > 700);
    try std.testing.expect(o.get("linestyles").?.array.items.len > 50);
    try std.testing.expect(o.get("patterns").?.array.items.len > 20);
    try std.testing.expect(o.get("colors").?.object.get("night").?.array.items.len > 60);
    try std.testing.expect(jsonNumber(o.get("px_per_mm").?) > 0);
    const rgb = o.get("colors").?.object.get("day").?.array.items[0].object.get("rgb").?;
    try std.testing.expectEqual(@as(usize, 3), rgb.array.items.len);
}

test "symbology.png draws each kind, and gives null for an unknown ID" {
    const gpa = std.testing.allocator;
    const sig = "\x89PNG\r\n\x1a\n";
    const items = [_]tile57.symbology.Item{
        .{ .kind = .symbol, .id = "BOYCAN11" },
        .{ .kind = .linestyle, .id = "ACHARE51" },
        .{ .kind = .pattern, .id = "DIAMOND1" },
    };
    for (items) |it| {
        const png = (try tile57.symbology.png(gpa, it, .{ .palette = .night, .px_w = 120, .px_h = 80, .pixel_ratio = 2, .rotation_deg = 30, .curve = 0.3, .pivot = true, .bbox = true, .ground = "DEPDW" })).?;
        defer gpa.free(png);
        try std.testing.expect(std.mem.startsWith(u8, png, sig));
        // The width and the height of the IHDR: the box times the ratio.
        try std.testing.expectEqual(@as(u32, 240), std.mem.readInt(u32, png[16..20], .big));
        try std.testing.expectEqual(@as(u32, 160), std.mem.readInt(u32, png[20..24], .big));
    }
    try std.testing.expect((try tile57.symbology.png(gpa, .{ .kind = .symbol, .id = "NOSUCH99" }, .{})) == null);
    try std.testing.expectError(error.InvalidParams, tile57.symbology.png(gpa, .{ .kind = .pattern, .id = "DIAMOND1" }, .{ .scale = std.math.inf(f64) }));
}

test "symbology.png draws a line style at its length, whatever the box" {
    const gpa = std.testing.allocator;
    const line = tile57.symbology.Item{ .kind = .linestyle, .id = "ACHARE51" };
    // The box less its margin of 12 px on each side is 300 px wide.
    const chord = (try tile57.symbology.png(gpa, line, .{ .px_w = 324, .px_h = 100 })).?;
    defer gpa.free(chord);
    const length = (try tile57.symbology.png(gpa, line, .{ .px_w = 324, .px_h = 100, .length_px = 300 })).?;
    defer gpa.free(length);
    try std.testing.expectEqualSlices(u8, chord, length);
    // A shorter line in the same box is another picture.
    const short = (try tile57.symbology.png(gpa, line, .{ .px_w = 324, .px_h = 100, .length_px = 200 })).?;
    defer gpa.free(short);
    try std.testing.expect(!std.mem.eql(u8, chord, short));
    // A line longer than the box is drawn at the size of the box.
    const long = (try tile57.symbology.png(gpa, line, .{ .px_w = 324, .px_h = 100, .length_px = 900 })).?;
    defer gpa.free(long);
    try std.testing.expectEqualSlices(u8, chord, long);
}

/// The box of the pixels that differ from the first one, as width and height.
fn drawnBox(a: std.mem.Allocator, bytes: []const u8) ![2]f64 {
    const img = try tile57.render.png.decodeRgba(a, bytes);
    const px = std.mem.bytesAsSlice(u32, img.rgba);
    var lo = [2]u32{ img.w, img.h };
    var hi = [2]u32{ 0, 0 };
    for (0..img.h) |y| for (0..img.w) |x| if (px[y * img.w + x] != px[0]) {
        lo = .{ @min(lo[0], @as(u32, @intCast(x))), @min(lo[1], @as(u32, @intCast(y))) };
        hi = .{ @max(hi[0], @as(u32, @intCast(x)) + 1), @max(hi[1], @as(u32, @intCast(y)) + 1) };
    };
    return .{ @as(f64, @floatFromInt(hi[0])) - @as(f64, @floatFromInt(lo[0])), @as(f64, @floatFromInt(hi[1])) - @as(f64, @floatFromInt(lo[1])) };
}

test "symbology.png draws the pen of a line at its width in mm" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // SCLBDY51 is a solid line with a pen of 0.96 mm.
    const pen = 0.96 * (1.0 / 0.264583);
    for ([_]f64{ 1, 2, 4 }) |ratio| for ([_]f64{ 1, 3 }) |scale| {
        const png = (try tile57.symbology.png(a, .{ .kind = .linestyle, .id = "SCLBDY51" }, .{ .px_w = 340, .px_h = 100, .length_px = 300, .pixel_ratio = ratio, .scale = scale, .ground = "DEPDW" })).?;
        const box = try drawnBox(a, png);
        try testing.expectApproxEqAbs(pen * ratio * scale, box[1], 1.5);
        try testing.expectApproxEqAbs(300 * ratio, box[0], pen * ratio * scale + 2);
    };
}

test "symbology.png draws each line style in a box smaller than its margins" {
    const gpa = std.testing.allocator;
    const json = try tile57.symbology.list(gpa);
    defer gpa.free(json);
    const parsed = try std.json.parseFromSlice(std.json.Value, gpa, json, .{});
    defer parsed.deinit();
    for (parsed.value.object.get("linestyles").?.array.items) |line| {
        const item = tile57.symbology.Item{ .kind = .linestyle, .id = line.object.get("id").?.string };
        for ([_][2]u32{ .{ 28, 18 }, .{ 2, 2 }, .{ 240, 8 }, .{ 8, 240 } }) |box| {
            const png = (try tile57.symbology.png(gpa, item, .{ .px_w = box[0], .px_h = box[1] })).?;
            gpa.free(png);
        }
    }
}

test "symbology.png tells an unknown pattern from a pattern cell over the cap" {
    const gpa = std.testing.allocator;
    const sym = tile57.symbology;
    try std.testing.expect((try sym.png(gpa, .{ .kind = .pattern, .id = "NOSUCH99" }, .{})) == null);
    const cases = [_]struct { id: []const u8, scale: f64, cell: [2]u32 }{
        .{ .id = "DIAMOND1", .scale = 6, .cell = .{ 510, 978 } },
        .{ .id = "AIRARE02", .scale = 3, .cell = .{ 434, 862 } },
    };
    for (cases) |cs| {
        const item = sym.Item{ .kind = .pattern, .id = cs.id };
        const p = sym.Params{ .px_w = 296, .px_h = 296, .scale = cs.scale };
        try std.testing.expectError(error.PatternTooLarge, sym.png(gpa, item, p));
        try std.testing.expectEqual(cs.cell, sym.patternCellPx(cs.id, p).?);
        var buf: [256]u8 = undefined;
        const text = sym.fault(&buf, item, p).?;
        try std.testing.expect(std.mem.indexOf(u8, text, cs.id) != null);
        try std.testing.expect(std.mem.indexOf(u8, text, "854 px") != null);
        // The control: one scale step below, the pattern draws.
        const ok = (try sym.png(gpa, item, .{ .px_w = 296, .px_h = 296, .scale = cs.scale - 1 })).?;
        gpa.free(ok);
        try std.testing.expect(sym.fault(&buf, item, .{ .scale = cs.scale - 1 }) == null);
    }
    // The fault of a parameter names the field and its limit.
    var buf: [256]u8 = undefined;
    const box = sym.Item{ .kind = .symbol, .id = "BOYCAN11" };
    try std.testing.expectEqualStrings("the width px_w is 4097 px; it must be 1 to 4096 px", sym.fault(&buf, box, .{ .px_w = 4097, .px_h = 10 }).?);
    try std.testing.expectEqualStrings("px_w * pixel_ratio is 8192 px; it must be 1 to 4096 px", sym.fault(&buf, box, .{ .px_w = 2048, .px_h = 2048, .pixel_ratio = 4 }).?);
    try std.testing.expect(sym.fault(&buf, box, .{}) == null);
}

/// A number of a JSON text. A whole number has no decimal point in the text,
/// so the parser gives it as an integer.
fn jsonNumber(v: std.json.Value) f64 {
    return switch (v) {
        .integer => |n| @floatFromInt(n),
        .float => |x| x,
        else => unreachable,
    };
}

test "symbology.png of each pattern gives a picture or PatternTooLarge, as the list predicts" {
    const gpa = std.testing.allocator;
    const sym = tile57.symbology;
    const json = try sym.list(gpa);
    defer gpa.free(json);
    const parsed = try std.json.parseFromSlice(std.json.Value, gpa, json, .{});
    defer parsed.deinit();
    const px_per_mm = jsonNumber(parsed.value.object.get("px_per_mm").?);
    const patterns = parsed.value.object.get("patterns").?.array.items;
    try std.testing.expectEqual(@as(usize, 25), patterns.len);
    var too_large: usize = 0;
    for (patterns) |e| {
        const id = e.object.get("id").?.string;
        const cell = e.object.get("cell").?.array.items;
        const big = @max(jsonNumber(cell[0]), jsonNumber(cell[1]));
        try std.testing.expect(big > 0);
        for ([_]f64{ 1, 2, 4 }) |ratio| {
            var first_fail: ?f64 = null;
            for (1..7) |si| {
                const scale: f64 = @floatFromInt(si);
                // A small box: the box has no effect on the cell.
                const p = sym.Params{ .px_w = 24, .px_h = 24, .pixel_ratio = ratio, .scale = scale };
                const c = sym.patternCellPx(id, p).?;
                const over = @max(c[0], c[1]) > sym.MAX_PATTERN_CELL_PX;
                if (sym.png(gpa, .{ .kind = .pattern, .id = id }, p)) |got| {
                    const bytes = got.?;
                    defer gpa.free(bytes);
                    try std.testing.expect(!over);
                    try std.testing.expect(std.mem.startsWith(u8, bytes, "\x89PNG"));
                } else |err| {
                    try std.testing.expectEqual(error.PatternTooLarge, err);
                    try std.testing.expect(over);
                    too_large += 1;
                    if (first_fail == null) first_fail = scale;
                }
            }
            // The list predicts the first scale that fails at ratio 1.
            if (ratio == 1) {
                var predicted: ?f64 = null;
                for (1..7) |si| {
                    const scale: f64 = @floatFromInt(si);
                    if (predicted == null and @round(big * px_per_mm * scale) > @as(f64, @floatFromInt(sym.MAX_PATTERN_CELL_PX))) predicted = scale;
                }
                try std.testing.expectEqual(predicted, first_fail);
            }
        }
    }
    try std.testing.expect(too_large > 0);
}

/// A light over a depth area, with the colour and the sector limits given.
fn lightChart(a: std.mem.Allocator, colour: []const u8, sectr1: []const u8, sectr2: []const u8) !tile57.enc.Builder {
    const json = try std.fmt.allocPrint(a,
        \\{{"description":1,"name":"TS5LIGHT","scale":12000,"features":[
        \\{{"id":"d1","class":"DEPARE","prim":"area","geometry":[[[-76.6,38.8],[-76.4,38.8],[-76.4,39.0],[-76.6,39.0],[-76.6,38.8]]],"attrs":{{"DRVAL1":"3","DRVAL2":"5"}}}},
        \\{{"id":"l1","class":"LIGHTS","prim":"point","geometry":[[-76.49,38.905]],"attrs":{{"COLOUR":"{s}","LITCHR":"2","SIGPER":"4","SECTR1":"{s}","SECTR2":"{s}","VALNMR":"9"}}}}]}}
    , .{ colour, sectr1, sectr2 });
    return (try tile57.enc.Description.parse(a, json, null)).builder(testing.allocator, null);
}

test "portray.png draws a light, and a changed colour or sector changes the picture" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p: tile57.portray.PngParams = .{ .px_w = 200, .px_h = 160, .pixel_ratio = 2, .ground = "DEPMS", .draw = &.{1} };
    const cases = [_][3][]const u8{ .{ "3", "45", "135" }, .{ "4", "45", "135" }, .{ "3", "90", "270" } };
    var pics: [cases.len][]const u8 = undefined;
    for (cases, &pics) |c, *pic| {
        var b = try lightChart(a, c[0], c[1], c[2]);
        defer b.deinit();
        pic.* = try tile57.portray.png(a, b.cell(), p);
        try testing.expectEqualStrings("\x89PNG", pic.*[0..4]);
        // The IHDR has the size in device px.
        try testing.expectEqual(@as(u32, 400), std.mem.readInt(u32, pic.*[16..20], .big));
        try testing.expectEqual(@as(u32, 320), std.mem.readInt(u32, pic.*[20..24], .big));
    }
    try testing.expect(!std.mem.eql(u8, pics[0], pics[1]));
    try testing.expect(!std.mem.eql(u8, pics[0], pics[2]));

    // The controls: the same input gives the same bytes, and the picture
    // with no light differs.
    var b = try lightChart(a, "3", "45", "135");
    defer b.deinit();
    try testing.expectEqualSlices(u8, pics[0], try tile57.portray.png(a, b.cell(), p));
    var none = p;
    none.draw = &.{};
    none.at = .{ -76.49, 38.905 };
    const ground = try tile57.portray.png(a, b.cell(), none);
    try testing.expect(!std.mem.eql(u8, pics[0], ground));
    // The light draws below the zoom range of its chart too.
    var far = p;
    far.zoom = 5;
    none.zoom = 5;
    try testing.expect(!std.mem.eql(u8, try tile57.portray.png(a, b.cell(), far), try tile57.portray.png(a, b.cell(), none)));
}

test "portray.png draws the ground at the scale of its zoom, and a mark at its size" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const west = -76.49;
    const east = -76.485;
    var b = try (try tile57.enc.Description.parse(a, std.fmt.comptimePrint(
        \\{{"description":1,"name":"TS5SCALE","scale":12000,"features":[
        \\{{"id":"a1","class":"LNDARE","prim":"area","geometry":[[[{d},38.9],[{d},38.9],[{d},38.901],[{d},38.901],[{d},38.9]]]}},
        \\{{"id":"b1","class":"BOYLAT","prim":"point","geometry":[[{d},38.9]],"attrs":{{"BOYSHP":"2","CATLAM":"1","COLOUR":"4"}}}}]}}
    , .{ west, east, east, west, west, west }), null)).builder(testing.allocator, null);
    defer b.deinit();
    const buoy = try drawnBox(a, (try tile57.symbology.png(a, .{ .kind = .symbol, .id = "BOYCAN01" }, .{ .ground = "DEPDW" })).?);
    for ([_]f64{ 1, 2 }) |ratio| for ([_]f64{ 13, 13.4, 13.5, 14, 14.9 }) |zoom| {
        var p: tile57.portray.PngParams = .{ .px_w = 700, .px_h = 300, .pixel_ratio = ratio, .zoom = zoom, .ground = "DEPDW", .draw = &.{0} };
        const land = try drawnBox(a, try tile57.portray.png(a, b.cell(), p));
        // The world is 256 px wide at zoom 0.
        try testing.expectApproxEqAbs((east - west) / 360.0 * 256 * @exp2(zoom) * ratio, land[0], 3 * ratio);
        p.draw = &.{1};
        const mark = try drawnBox(a, try tile57.portray.png(a, b.cell(), p));
        for (0..2) |i| try testing.expectApproxEqAbs(buoy[i] * ratio, mark[i], 2 * ratio);
    };
}

test "portray.png names the field of a bad parameter" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try lightChart(a, "3", "45", "135");
    defer b.deinit();
    const Case = struct { p: tile57.portray.PngParams, text: []const u8 };
    for ([_]Case{
        .{ .p = .{ .ground = "NOPE" }, .text = "ground: unknown colour token \"NOPE\"" },
        .{ .p = .{ .px_w = 0 }, .text = "px_w * pixel_ratio is 0 px; it must be 1 to 4096 px" },
        .{ .p = .{ .pixel_ratio = 13 }, .text = "pixel_ratio is 13; it must be above 0 and at most 12" },
        .{ .p = .{ .zoom = 23 }, .text = "zoom is 23; it must be from 0 to 22" },
        .{ .p = .{ .at = .{ 181, 0 } }, .text = "at: the longitude 181 is outside -180 to 180" },
        .{ .p = .{ .draw = &.{2} }, .text = "draw: no feature 2; the chart has 2" },
    }) |c| {
        var buf: [160]u8 = undefined;
        try testing.expectEqualStrings(c.text, tile57.portray.pngFault(&buf, c.p, 2).?);
        try testing.expectError(error.InvalidParams, tile57.portray.png(a, b.cell(), c.p));
    }
    var buf: [160]u8 = undefined;
    try testing.expect(tile57.portray.pngFault(&buf, .{ .ground = "DEPMS" }, 2) == null);
}

test "portray.marinerContext gives the settings of the mariner to the rules" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const d = try tile57.portray.marinerContext(arena.allocator(), .{});
    // The values that S-101 starts with.
    try testing.expectEqual(@as(f64, 30), d.safety_contour);
    try testing.expect(!d.simplified_symbols and d.plain_boundaries and !d.four_shades);
    try testing.expectEqualStrings("eng", d.preferred_language);
    const c = try tile57.portray.marinerContext(arena.allocator(), .{ .safety_contour = 5, .simplified_points = true, .boundary_style = .symbolized, .four_shade_water = true, .show_full_sector_lines = true, .preferred_language = "fra" });
    try testing.expectEqual(@as(f64, 5), c.safety_contour);
    try testing.expect(c.simplified_symbols and !c.plain_boundaries and c.four_shades and c.full_light_lines);
    try testing.expectEqualStrings("fra", c.preferred_language);
}

/// One drawing of a tile, in paint order.
const Drawn = struct {
    kind: enum { fill, pattern, line, symbol, text },
    class: []const u8,
    /// The symbol, the pattern, or the text. Empty for a fill and a line.
    name: []const u8,
    priority: i32,
    dashed: bool = false,
    /// The place of a symbol, in the world from 0 to 1.
    at: [2]f64 = .{ 0, 0 },
    over_radar: bool = false,
};

const Recorder = struct {
    a: std.mem.Allocator,
    list: std.ArrayList(Drawn) = .empty,

    fn add(ctx: ?*anyopaque, f: *const V.CFeature, d: Drawn) void {
        const self: *Recorder = @ptrCast(@alignCast(ctx.?));
        var out = d;
        out.class = self.a.dupe(u8, std.mem.span(f.cls)) catch unreachable;
        out.name = self.a.dupe(u8, d.name) catch unreachable;
        out.priority = f.display_priority;
        out.over_radar = f.display_plane == .over_radar;
        self.list.append(self.a, out) catch unreachable;
    }
    fn fill(ctx: ?*anyopaque, f: *const V.CFeature, _: *const V.CWorldRings, _: V.CColor, _: c_int) callconv(.c) void {
        add(ctx, f, .{ .kind = .fill, .class = "", .name = "", .priority = 0 });
    }
    fn stroke(ctx: ?*anyopaque, f: *const V.CFeature, _: *const V.CWorldRings, _: f32, on: f32, _: f32, _: V.CColor) callconv(.c) void {
        add(ctx, f, .{ .kind = .line, .class = "", .name = "", .priority = 0, .dashed = on > 0 });
    }
    fn outline(_: ?*anyopaque, _: *const V.CFeature, _: V.CWorldPt, _: *const V.CLocalRings, _: V.CColor, _: c_int, _: f32, _: V.CRotAlign) callconv(.c) void {}
    fn glyphs(_: ?*anyopaque, _: *const V.CFeature, _: V.CWorldPt, _: *const V.CLocalRings, _: V.CColor, _: V.CColor, _: f32, _: V.CRotAlign, _: i32) callconv(.c) void {}
    fn sprite(ctx: ?*anyopaque, f: *const V.CFeature, name: [*]const u8, len: usize, at: V.CWorldPt, _: f32, _: V.CRotAlign, _: f32, _: f32) callconv(.c) void {
        add(ctx, f, .{ .kind = .symbol, .class = "", .name = name[0..len], .priority = 0, .at = .{ at.x, at.y } });
    }
    fn pattern(ctx: ?*anyopaque, f: *const V.CFeature, name: [*]const u8, len: usize, _: *const V.CWorldRings) callconv(.c) void {
        add(ctx, f, .{ .kind = .pattern, .class = "", .name = name[0..len], .priority = 0 });
    }
    fn string(ctx: ?*anyopaque, f: *const V.CFeature, _: V.CWorldPt, _: f32, _: f32, s: [*]const u8, len: usize, _: f32, _: f32, _: V.CRotAlign, _: V.CColor, _: V.CColor, _: i32, _: i32) callconv(.c) void {
        add(ctx, f, .{ .kind = .text, .class = "", .name = s[0..len], .priority = 0 });
    }

    /// The place in the paint order of the first drawing of `class` with this
    /// kind and name, or null.
    fn find(self: *const Recorder, class: []const u8, kind: @FieldType(Drawn, "kind"), name: []const u8) ?usize {
        for (self.list.items, 0..) |d, i| {
            if (d.kind == kind and std.mem.eql(u8, d.class, class) and std.mem.eql(u8, d.name, name)) return i;
        }
        return null;
    }
};

/// The drawings of a small baked chart: a depth area of 0 to 5 m, and on it one
/// object of each case below. The safety contour is 10 m.
fn drawnOnShallowWater(arena: std.mem.Allocator, mariner: tile57.render.resolve.Settings) !Recorder {
    const Pt = tile57.enc.Point;
    const Attr = tile57.enc.Attr;
    const box = struct {
        fn at(x: f64, y: f64, w: f64) [5]Pt {
            const l = 10.005 + x * 0.001;
            const b = 50.004 + y * 0.001;
            const d = w * 0.001;
            return .{ .{ .lon = l, .lat = b }, .{ .lon = l + d, .lat = b }, .{ .lon = l + d, .lat = b + d }, .{ .lon = l, .lat = b + d }, .{ .lon = l, .lat = b } };
        }
    }.at;
    var b = try tile57.enc.Builder.init(arena, .{ .dsnm = "PRIO01.000", .params = .{ .cscl = 12000 } });
    // The zone is before the depth area: the order of the file does not count.
    _ = try b.area(try b.objectCode("EXEZNE"), &.{&box(0, 0, 1)}, &.{});
    // SQUARE has no S-101 class, and M_HOPA is a meta object with none.
    const SQUARE: u16 = 131;
    _ = try b.area(SQUARE, &.{&box(1.2, 0, 1)}, &.{});
    _ = try b.line(SQUARE, &.{ .{ .lon = 10.0075, .lat = 50.004 }, .{ .lon = 10.0085, .lat = 50.004 } }, &.{});
    _ = try b.area(try b.objectCode("M_HOPA"), &.{&box(0.2, 0.2, 2)}, &.{});
    _ = try b.area(try b.objectCode("M_NSYS"), &.{&box(0, 1.2, 1)}, &.{
        Attr{ .code = try b.attributeCode("MARSYS"), .value = "2" },
        Attr{ .code = try b.attributeCode("ORIENT"), .value = "45" },
    });
    _ = try b.area(try b.objectCode("M_NSYS"), &.{&box(1.2, 1.2, 1)}, &.{Attr{ .code = try b.attributeCode("MARSYS"), .value = "1" }});
    _ = try b.point(try b.objectCode("NEWOBJ"), .{ .lon = 10.0082, .lat = 50.0055 }, &.{
        Attr{ .code = try b.attributeCode("SYMINS"), .value = "SY(BRTHNO01);SY(BCNCAR01);TX('V-AIS',3,2,2,'15110',2,0,CHMGD,11)" },
    });
    // A virtual aid has the same drawing, and a class name of S-57 UOC table 12.6.
    _ = try b.point(try b.objectCode("NEWOBJ"), .{ .lon = 10.0072, .lat = 50.0055 }, &.{
        Attr{ .code = try b.attributeCode("CLSNAM"), .value = "Virtual AtoN, East Cardinal" },
        Attr{ .code = try b.attributeCode("SYMINS"), .value = "SY(BRTHNO01);SY(BCNCAR02);TX('V-AIS',3,2,2,'15110',2,0,CHMGD,11)" },
        Attr{ .code = try b.attributeCode("INFORM"), .value = "Virtual AIS AtoN, East Cardinal" },
    });
    // A new object with no drawing of its own.
    _ = try b.point(try b.objectCode("NEWOBJ"), .{ .lon = 10.0062, .lat = 50.0055 }, &.{
        Attr{ .code = try b.attributeCode("CLSNAM"), .value = "Wave energy device" },
    });
    for ([_][]const u8{ "DEPARE", "M_COVR" }) |class| _ = try b.area(try b.objectCode(class), &.{&box(-1, -1, 6)}, if (class[0] == 'D') &.{
        Attr{ .code = try b.attributeCode("DRVAL1"), .value = "0" },
        Attr{ .code = try b.attributeCode("DRVAL2"), .value = "5" },
    } else &.{Attr{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    const io = testIo();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(arena, &.{ try tmpPath(arena, &tmp), "PRIO01.000" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try b.write(arena, null) });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    var r = try tile57.pmtiles.Reader.init(arena, pm);
    const z = 14;
    const n: f64 = 1 << z;
    const at = tile57.tile.lonLatToWorld(10.0062, 50.0052);
    const x: u32 = @intFromFloat(at[0] * n);
    const y: u32 = @intFromFloat(at[1] * n);
    const tile = (try r.getTile(arena, z, x, y)) orelse return error.NoTile;

    var rec = Recorder{ .a = arena };
    var settings = mariner;
    settings.safety_contour = 10;
    settings.display_other = true;
    const cb = V.CSurface{ .ctx = &rec, .fill_area = Recorder.fill, .stroke_line = Recorder.stroke, .draw_symbol = Recorder.outline, .draw_text = Recorder.glyphs, .draw_sprite = Recorder.sprite, .draw_pattern = Recorder.pattern, .draw_text_str = Recorder.string };
    try tile57.render.mltTile(tile, z, x, y, .day, &settings, &cb);
    return rec;
}

test "the limit between two buoyage systems has one line, with its letters apart" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const VC = tile57.formats.s57.RCNM_VC;
    const Ref = tile57.formats.s57.SpatialRef;
    const edge = struct {
        fn ref(id: u32, ornt: u8, usag: u8) Ref {
            return .{ .name = .{ .rcnm = tile57.formats.s57.RCNM_VE, .rcid = id }, .ornt = ornt, .usag = usag, .mask = 255 };
        }
    }.ref;
    var count = [2]usize{ 0, 0 };
    // The area of system A alone, then the two areas on the two sides of the limit.
    for (&count, [_]bool{ false, true }) |*n, both| {
        var b = try tile57.enc.Builder.init(a, .{ .dsnm = "SYSTEM.000", .params = .{ .cscl = 12000 } });
        const south = try b.node(VC, .{ .lon = 10.0062, .lat = 50 });
        const north = try b.node(VC, .{ .lon = 10.0062, .lat = 50.01 });
        const limit = try b.edge(south, north, &.{});
        // The other edges are the limit of the chart, and have no line.
        const west = edge(try b.edge(south, north, &.{ .{ .lon = 10, .lat = 50 }, .{ .lon = 10, .lat = 50.01 } }), 1, 3);
        const east = edge(try b.edge(north, south, &.{ .{ .lon = 10.012, .lat = 50.01 }, .{ .lon = 10.012, .lat = 50 } }), 1, 3);
        _ = try b.feature(try b.objectCode("M_COVR"), 3, &.{ west, east }, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
        _ = try b.feature(try b.objectCode("DEPARE"), 3, &.{ west, east }, &.{ .{ .code = try b.attributeCode("DRVAL1"), .value = "20" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "30" } });
        const system = try b.attributeCode("MARSYS");
        _ = try b.feature(try b.objectCode("M_NSYS"), 3, &.{ west, edge(limit, 2, 1) }, &.{.{ .code = system, .value = "1" }});
        if (both) _ = try b.feature(try b.objectCode("M_NSYS"), 3, &.{ edge(limit, 1, 1), east }, &.{.{ .code = system, .value = "2" }});
        const io = testIo();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const path = try std.fs.path.join(a, &.{ try tmpPath(a, &tmp), "SYSTEM.000" });
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try b.write(a, null) });
        const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
        defer tile57.freeBytes(pm);
        var r = try tile57.pmtiles.Reader.init(a, pm);
        const at = tile57.tile.lonLatToWorld(10.0062, 50.005);
        const z = 14;
        const x: u32 = @intFromFloat(at[0] * (1 << z));
        const y: u32 = @intFromFloat(at[1] * (1 << z));
        const tile = (try r.getTile(a, z, x, y)) orelse return error.NoTile;
        for ([_]bool{ false, true }) |shown| {
            var rec = Recorder{ .a = a };
            const settings: tile57.render.resolve.Settings = .{ .display_other = true, .show_meta_bounds = shown };
            const cb = V.CSurface{ .ctx = &rec, .fill_area = Recorder.fill, .stroke_line = Recorder.stroke, .draw_symbol = Recorder.outline, .draw_text = Recorder.glyphs, .draw_sprite = Recorder.sprite, .draw_pattern = Recorder.pattern, .draw_text_str = Recorder.string };
            try tile57.render.mltTile(tile, z, x, y, .day, &settings, &cb);
            if (!shown) {
                try testing.expectEqual(null, rec.find("M_NSYS", .symbol, "EMMARS01"));
                continue;
            }
            for ([_][]const u8{ "EMMARS01", "EMMARS02" }) |letter| try testing.expect(rec.find("M_NSYS", .symbol, letter) != null);
            for (rec.list.items) |d| n.* += @intFromBool(d.kind == .symbol and std.mem.startsWith(u8, d.name, "EMMARS"));
        }
    }
    try testing.expectEqual(count[0], count[1]);
}

test "the limit of a part with another compilation scale has a line" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // S-57 Appendix A numbers this class 301. S-64 test 3.7.3 has these scales.
    const M_CSCL = 301;
    for ([_]struct { scale: ?[]const u8, off: []const i32 = &.{}, line: bool }{
        .{ .scale = "45000", .line = true },
        .{ .scale = "52000", .line = false },
        .{ .scale = null, .line = false },
        .{ .scale = "45000", .off = &.{21030}, .line = false },
    }) |c| {
        var b = try tile57.enc.Builder.init(a, .{ .dsnm = "SCALES.000", .params = .{ .cscl = 52000 } });
        try testing.expectEqual(M_CSCL, try b.objectCode("M_CSCL"));
        const box = struct {
            fn at(w: f64, e: f64) [5]tile57.enc.Point {
                return .{ .{ .lon = w, .lat = 50 }, .{ .lon = e, .lat = 50 }, .{ .lon = e, .lat = 50.03 }, .{ .lon = w, .lat = 50.03 }, .{ .lon = w, .lat = 50 } };
            }
        }.at;
        _ = try b.area(try b.objectCode("M_COVR"), &.{&box(10, 10.04)}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
        // Water, as a chart with nothing to draw has no archive.
        _ = try b.area(try b.objectCode("DEPARE"), &.{&box(10, 10.04)}, &.{
            .{ .code = try b.attributeCode("DRVAL1"), .value = "20" },
            .{ .code = try b.attributeCode("DRVAL2"), .value = "30" },
        });
        _ = try b.area(M_CSCL, &.{&box(10.02, 10.03)}, if (c.scale) |s| &.{.{ .code = try b.attributeCode("CSCALE"), .value = s }} else &.{});
        const io = testIo();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const path = try std.fs.path.join(a, &.{ try tmpPath(a, &tmp), "SCALES.000" });
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try b.write(a, null) });
        const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
        defer tile57.freeBytes(pm);
        var r = try tile57.pmtiles.Reader.init(a, pm);
        const at = tile57.tile.lonLatToWorld(10.025, 50.015);
        const z = 13;
        const x: u32 = @intFromFloat(at[0] * (1 << z));
        const y: u32 = @intFromFloat(at[1] * (1 << z));
        const tile = (try r.getTile(a, z, x, y)) orelse return error.NoTile;
        var rec = Recorder{ .a = a };
        const settings = tile57.render.resolve.Settings{ .viewing_groups_off = c.off };
        const cb = V.CSurface{ .ctx = &rec, .fill_area = Recorder.fill, .stroke_line = Recorder.stroke, .draw_symbol = Recorder.outline, .draw_text = Recorder.glyphs, .draw_sprite = Recorder.sprite, .draw_pattern = Recorder.pattern, .draw_text_str = Recorder.string };
        try tile57.render.mltTile(tile, z, x, y, .day, &settings, &cb);
        const line = rec.find("", .line, "");
        try testing.expectEqual(c.line, line != null);
        if (line) |i| {
            try testing.expectEqual(@as(i32, 3), rec.list.items[i].priority);
            try testing.expect(rec.list.items[i].over_radar and !rec.list.items[i].dashed);
        }
    }
}

test "the fill of shallow water is under a zone" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const rec = try drawnOnShallowWater(arena.allocator(), .{});
    const water = rec.find("DEPARE", .fill, "") orelse return error.NoFill;
    try testing.expectEqual(@as(i32, 3), rec.list.items[water].priority);
    const zone = rec.find("EXEZNE", .line, "") orelse return error.NoZone;
    try testing.expect(zone > water);
}

test "the shallow water pattern shows when the mariner turns it on" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for ([_]bool{ false, true }) |on| {
        const rec = try drawnOnShallowWater(arena.allocator(), .{ .shallow_pattern = on });
        const water = rec.find("DEPARE", .fill, "") orelse return error.NoFill;
        const pattern = rec.find("DEPARE", .pattern, "DIAMOND1");
        try testing.expectEqual(on, pattern != null);
        // S-101 SEABED01: the pattern has priority 9, and the fill keeps 3.
        try testing.expectEqual(@as(i32, 3), rec.list.items[water].priority);
        if (pattern) |i| try testing.expectEqual(@as(i32, 9), rec.list.items[i].priority);
    }
}

test "a line and an area of an unknown class have their line" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for ([_]bool{ false, true }) |plain| {
        const rec = try drawnOnShallowWater(arena.allocator(), .{ .boundary_style = if (plain) .plain else .symbolized });
        // S-101 Default: priority 15, and the question mark on the area alone.
        var lines: usize = 0;
        var marks: usize = 0;
        // The line of the line is over a radar picture, the line of the area is under it.
        var over = [2]usize{ 0, 0 };
        for (rec.list.items) |d| {
            if (!std.mem.eql(u8, d.class, "SQUARE")) continue;
            if (d.kind == .line) lines += 1;
            if (d.kind == .line) over[@intFromBool(d.over_radar)] += 1;
            if (d.kind == .symbol) try testing.expect(!d.over_radar);
            if (d.kind == .symbol and std.mem.eql(u8, d.name, "QUESMRK1")) marks += 1;
            try testing.expectEqual(@as(i32, 15), d.priority);
        }
        try testing.expect(lines >= 2 and over[0] > 0 and over[1] > 0);
        try testing.expectEqual(@as(usize, 1), marks);
        // A meta object with no S-101 class has no mark.
        for (rec.list.items) |d| try testing.expect(!std.mem.eql(u8, d.class, "M_HOPA"));
    }
}

test "a direction of buoyage has its arrow and its limit" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for ([_]bool{ false, true }) |plain| {
        const rec = try drawnOnShallowWater(arena.allocator(), .{ .boundary_style = if (plain) .plain else .symbolized });
        // S-101 LocalDirectionOfBuoyage: the arrow of IALA B, and priority 12.
        const arrow = rec.find("M_NSYS", .symbol, "DIRBOYB1") orelse return error.NoArrow;
        try testing.expectEqual(@as(i32, 12), rec.list.items[arrow].priority);
        const limit = rec.find("M_NSYS", .line, "") orelse return error.NoLimit;
        // The dashes of the symbolized limit are lines of their own.
        try testing.expectEqual(plain, rec.list.items[limit].dashed);
        // The area with no ORIENT shows only with the limits of the meta objects.
        try testing.expectEqual(null, rec.find("M_NSYS", .symbol, "EMMARS01"));
    }
}

test "a tile says from which scale an offset sign lies in its area" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Attr = tile57.enc.Attr;
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "SIGN01.000", .params = .{ .cscl = 12000 } });
    const box = struct {
        fn at(x: f64, y: f64, w: f64, h: f64) [5]tile57.enc.Point {
            const l = 10.002 + x * 0.001;
            const s = 50.009 + y * 0.001;
            return .{ .{ .lon = l, .lat = s }, .{ .lon = l + w * 0.001, .lat = s }, .{ .lon = l + w * 0.001, .lat = s + h * 0.001 }, .{ .lon = l, .lat = s + h * 0.001 }, .{ .lon = l, .lat = s } };
        }
    }.at;
    const no_anchor = [_]Attr{.{ .code = try b.attributeCode("RESTRN"), .value = "1" }};
    const low_box = box(0, 0, 8, 1);
    const high_box = box(0, 3, 24, 6);
    const cover = box(-1, -1, 28, 12);
    _ = try b.area(try b.objectCode("RESARE"), &.{&low_box}, &no_anchor);
    _ = try b.area(try b.objectCode("RESARE"), &.{&high_box}, &no_anchor);
    _ = try b.area(try b.objectCode("M_COVR"), &.{&cover}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    const io = testIo();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(a, &.{ try tmpPath(a, &tmp), "SIGN01.000" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try b.write(a, null) });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    var r = try tile57.pmtiles.Reader.init(a, pm);
    const z = 13;
    const at = tile57.tile.lonLatToWorld(10.006, 50.013);
    const n: f64 = 1 << z;
    const tile = (try r.getTile(a, z, @intFromFloat(at[0] * n), @intFromFloat(at[1] * n))) orelse return error.NoTile;
    var first: i64 = 0;
    var last: i64 = std.math.maxInt(i64);
    var signs: usize = 0;
    for (try tile57.mlt.decode(a, tile)) |layer| {
        if (!std.mem.eql(u8, layer.name, "point_symbols")) continue;
        for (layer.features) |f| {
            var name: []const u8 = "";
            var fit: i64 = 0;
            var turned: f64 = 0;
            var fz = [2]f64{ 0, 0 };
            for (f.properties) |p| {
                if (std.mem.eql(u8, p.key, "symbol_name")) name = p.value.string;
                if (std.mem.eql(u8, p.key, "fit_scale")) fit = p.value.int;
                if (std.mem.eql(u8, p.key, "fit_scale_turned")) turned = @floatFromInt(p.value.int);
                if (std.mem.eql(u8, p.key, "fz")) fz[0] = p.value.float;
                if (std.mem.eql(u8, p.key, "fzt")) fz[1] = p.value.float;
            }
            if (!std.mem.eql(u8, name, "ACHRES51")) continue;
            signs += 1;
            first = @max(first, fit);
            last = @min(last, fit);
            // The style has the same scales as a zoom of MapLibre.
            for (fz, [2]f64{ @floatFromInt(fit), turned }) |zoom, scale|
                try testing.expectApproxEqRel(scale, tile57.render.resolve.Scale.at(zoom + 1, 50.013).denom, 1e-3);
            // The sign is 11.65 mm below its pivot, and 17.12 mm from it.
            try testing.expectApproxEqRel(11.65 / 17.12, turned / @as(f64, @floatFromInt(fit)), 0.01);
        }
    }
    // Each area has a sign for each style of its boundary.
    try testing.expectEqual(@as(usize, 4), signs);
    // The low area is 111 m high, so its lower edge is at 55.6 m. The other one is 6
    // times as high.
    try testing.expectApproxEqRel(@as(f64, 55_600.0 / 11.65), @as(f64, @floatFromInt(last)), 0.03);
    try testing.expectApproxEqRel(@as(f64, 6), @as(f64, @floatFromInt(first)) / @as(f64, @floatFromInt(last)), 0.01);
}

test "a virtual aid has the S-101 symbol of its type, and not the drawing of the chart" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const rec = try drawnOnShallowWater(arena.allocator(), .{});
    const water = rec.find("DEPARE", .fill, "") orelse return error.NoFill;
    const aid = rec.find("NEWOBJ", .symbol, "VATON02") orelse return error.NoAid;
    try testing.expect(aid > water);
    // The mark of an unknown object is on the one with no drawing, and it has no "V-AIS".
    try testing.expect((rec.find("NEWOBJ", .symbol, "QUESMRK1") orelse return error.NoMark) > water);
    for ([_][]const u8{ "BCNCAR02", "VATON00", "INFORM01" }) |name|
        try testing.expectEqual(null, rec.find("NEWOBJ", .symbol, name));
}

test "each symbol of a SYMINS is over the water" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const rec = try drawnOnShallowWater(arena.allocator(), .{});
    const water = rec.find("DEPARE", .fill, "") orelse return error.NoFill;
    for ([_][]const u8{ "BRTHNO01", "BCNCAR01" }) |name| {
        const i = rec.find("NEWOBJ", .symbol, name) orelse return error.NoSymins;
        try testing.expect(i > water);
    }
    try testing.expect(rec.find("NEWOBJ", .text, "V-AIS") != null);
}

test "a picture and a query hide an object at the scale of its latitude (#136)" {
    const a = testing.allocator;
    // The far north, where the old limit of one scale for the world came too late,
    // and the south.
    for ([_]f64{ 60.005, 70.005, -60.005 }) |lat| {
        var b = try tile57.enc.Builder.init(a, .{ .dsnm = "NORTH1.000", .params = .{ .cscl = 12000 } });
        defer b.deinit();
        _ = try b.point(try b.objectCode("BOYSPP"), .{ .lon = 10.005, .lat = lat }, &.{
            .{ .code = try b.attributeCode("BOYSHP"), .value = "4" },
            .{ .code = try b.attributeCode("SCAMIN"), .value = "22000" },
        });
        const bytes = try b.write(a, null);
        defer a.free(bytes);
        const chart = try tile57.Chart.openBytes(bytes, .auto, null);
        defer chart.deinit();

        const Case = struct { denom: f64, shows: bool };
        for ([_]Case{ .{ .denom = 21900, .shows = true }, .{ .denom = 22000, .shows = true }, .{ .denom = 22100, .shows = false } }) |c| {
            errdefer std.debug.print("at {d}, 1:{d}\n", .{ lat, c.denom });
            // The zoom of a view is one more than that of a map with the style.
            const zoom = tile57.style.scaminDisplayZoom(c.denom, lat) + 1;
            QueryClasses.n = 0;
            const cb = tile57.render.query.QueryCb{ .ctx = null, .feature = QueryClasses.onFeature };
            try chart.queryPoint(10.005, lat, zoom, null, &cb);
            try testing.expectEqual(@as(usize, @intFromBool(c.shows)), QueryClasses.n);

            const live = try chart.renderView(10.005, lat, zoom, 64, 64, .day, &.{}, .png, null);
            defer tile57.freeBytes(live);
            const all = try chart.renderView(10.005, lat, zoom, 64, 64, .day, &.{ .ignore_scamin = true }, .png, null);
            defer tile57.freeBytes(all);
            try testing.expectEqual(c.shows, std.mem.eql(u8, live, all));

            // A scene for the GPU chooses its symbols for the view.
            const gpu = try chart.renderGpuScene(10.005, lat, zoom, 64, 64, .day, &.{}, 1);
            defer gpu.deinit();
            var found = false;
            for (gpu.scene.vertices) |v| found = found or v.scamin == 22000;
            for (gpu.scene.quads) |q| found = found or q.scamin == 22000;
            try testing.expectEqual(c.shows, found);
        }
    }
}

/// The box of the strokes with the color of a centered sign, in the px of a
/// finished picture. The edge of the area has another color.
const SignBox = struct {
    x0: f32 = std.math.inf(f32),
    y0: f32 = std.math.inf(f32),
    x1: f32 = -std.math.inf(f32),
    y1: f32 = -std.math.inf(f32),

    const cb = tile57.render.cb_canvas;
    /// CHMGF and TRFCF by day, as 0xRRGGBBAA.
    const color: cb.CColor = 0xcba9f9ff;

    fn stroke(ctx: ?*anyopaque, rings: *const cb.CRings, _: f32, _: f32, _: f32, c: cb.CColor) callconv(.c) void {
        const self: *SignBox = @ptrCast(@alignCast(ctx));
        if (c != color) return;
        for (rings.pts[0..rings.n]) |p| {
            self.x0 = @min(self.x0, p.x);
            self.y0 = @min(self.y0, p.y);
            self.x1 = @max(self.x1, p.x);
            self.y1 = @max(self.y1, p.y);
        }
    }
    fn fill(_: ?*anyopaque, _: *const cb.CRings, _: cb.CColor, _: c_int) callconv(.c) void {}
    fn pattern(_: ?*anyopaque, _: *const cb.CRings, _: u32, _: u32, _: [*]const u8) callconv(.c) void {}
    fn glyphs(_: ?*anyopaque, _: *const cb.CRings, _: cb.CColor, _: cb.CColor, _: f32) callconv(.c) void {}
};

// S-52 PresLib 8.5.4: the start of a pattern is a place of the chart, so a pan
// moves the pattern with the coast. A pattern that starts at the corner of the
// picture stays at the same pixels, and the chart slides below it.
test "a pattern moves with the chart in a pan" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testIo();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(a, &.{ try tmpPath(a, &tmp), "TS5WAVES.000" });
    // Sand waves with a corner in the view, so that the picture has a coast of
    // its own to compare the pattern with.
    const json =
        \\{"description":1,"name":"TS5WAVES","scale":20000,"features":[
        \\{"id":"c1","class":"M_COVR","prim":"area","geometry":[[[61.3,-32.7],[61.5,-32.7],[61.5,-32.5],[61.3,-32.5],[61.3,-32.7]]],"attrs":{"CATCOV":"1"}},
        \\{"id":"d1","class":"DEPARE","prim":"area","geometry":[[[61.3,-32.7],[61.5,-32.7],[61.5,-32.5],[61.3,-32.5],[61.3,-32.7]]],"attrs":{"DRVAL1":"10","DRVAL2":"20"}},
        \\{"id":"w1","class":"SNDWAV","prim":"area","geometry":[[[61.4,-32.6],[61.45,-32.6],[61.45,-32.55],[61.4,-32.55],[61.4,-32.6]]],"attrs":{}}]}
    ;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try (try tile57.enc.Description.parse(a, json, null)).write(a, null) });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    const chart = try tile57.Chart.openBytes(pm, .pmtiles, null);
    defer chart.deinit();
    const settings: tile57.render.resolve.Settings = .{ .display_other = true };
    const size = 600;
    const Shot = struct {
        /// The picture at `zoom`, its center (`dx`, `dy`) px from the corner of the area.
        fn of(alloc: std.mem.Allocator, c: anytype, s: *const tile57.render.resolve.Settings, zoom: f64, dx: f64, dy: f64) ![]const u8 {
            const world = tile57.tile.lonLatToWorld(61.4, -32.55);
            const px = 256 * @exp2(zoom);
            const lon = (world[0] + dx / px) * 360 - 180;
            const lat = std.math.radiansToDegrees(std.math.atan(std.math.sinh(std.math.pi * (1 - 2 * (world[1] + dy / px)))));
            const out = try c.renderView(lon, lat, zoom, size, size, .day, s, .ppm, null);
            defer tile57.freeBytes(out);
            return alloc.dupe(u8, out[out.len - size * size * 3 ..]);
        }
        /// The px of `x`, `y` in the picture.
        fn at(p: []const u8, x: usize, y: usize) [3]u8 {
            return p[(y * size + x) * 3 ..][0..3].*;
        }
    };
    // Past the deepest tiles, and between two zooms, as well.
    for ([_]f64{ 13, 14.4, 17 }) |zoom| {
        const first = try Shot.of(a, chart, &settings, zoom, 200, 180);
        const second = try Shot.of(a, chart, &settings, zoom, 207, 193);
        // Each px of the second picture is one of the first, 7 px to the right and
        // 13 px down. The line of the area can round to another shade.
        var other: usize = 0;
        var marks: usize = 0;
        for (150..size - 20) |y| for (150..size - 20) |x| {
            const p = Shot.at(first, x + 7, y + 13);
            if (!std.meta.eql(p, Shot.at(second, x, y))) other += 1;
            if (!std.meta.eql(p, Shot.at(first, 400, 400))) marks += 1;
        };
        testing.expect(other == 0 and marks > 100) catch |e| {
            std.debug.print("zoom {d}: {d} px differ, {d} px of marks\n", .{ zoom, other, marks });
            return e;
        };
    }
}

// S-52 PresLib 8.5.4: a small area shows a sign of its pattern. The signs of sand
// waves stand 32 mm by 22 mm apart, so an area of 60 px by 24 px has room for one
// sign, and the pattern shows none in most places.
test "a small area shows a whole sign of its pattern in each place" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testIo();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(a, &.{ try tmpPath(a, &tmp), "TS5SMALL.000" });
    const zoom = 14;
    const px = 256 * @exp2(@as(f64, zoom));
    const corner = tile57.tile.lonLatToWorld(61.4, -32.55);
    const Area = struct { x: f64, y: f64, w: f64, h: f64 };
    var areas: [12]Area = undefined;
    for (&areas, 0..) |*area, i| {
        const n: f64 = @floatFromInt(i);
        area.* = .{ .x = 30 + @mod(n, 4) * 137, .y = 30 + @floor(n / 4) * 101, .w = 60, .h = 24 };
    }
    var json: std.ArrayList(u8) = .empty;
    try json.appendSlice(a,
        \\{"description":1,"name":"TS5SMALL","scale":20000,"features":[
        \\{"id":"c1","class":"M_COVR","prim":"area","geometry":[[[61.3,-32.7],[61.5,-32.7],[61.5,-32.5],[61.3,-32.5],[61.3,-32.7]]],"attrs":{"CATCOV":"1"}},
        \\{"id":"d1","class":"DEPARE","prim":"area","geometry":[[[61.3,-32.7],[61.5,-32.7],[61.5,-32.5],[61.3,-32.5],[61.3,-32.7]]],"attrs":{"DRVAL1":"10","DRVAL2":"20"}}
    );
    const Place = struct {
        /// The longitude and the latitude `x`, `y` px from the corner.
        fn of(c: [2]f64, x: f64, y: f64) [2]f64 {
            return .{ (c[0] + x / px) * 360 - 180, std.math.radiansToDegrees(std.math.atan(std.math.sinh(std.math.pi * (1 - 2 * (c[1] + y / px))))) };
        }
    };
    for (areas, 0..) |r, i| {
        const p = Place.of(corner, r.x, r.y);
        const q = Place.of(corner, r.x + r.w, r.y + r.h);
        try json.print(a, ",{{\"id\":\"w{d}\",\"class\":\"SNDWAV\",\"prim\":\"area\",\"geometry\":[[[{d},{d}],[{d},{d}],[{d},{d}],[{d},{d}],[{d},{d}]]],\"attrs\":{{}}}}", .{ i, p[0], q[1], q[0], q[1], q[0], p[1], p[0], p[1], p[0], q[1] });
    }
    try json.appendSlice(a, "]}");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try (try tile57.enc.Description.parse(a, json.items, null)).write(a, null) });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    const chart = try tile57.Chart.openBytes(pm, .pmtiles, null);
    defer chart.deinit();
    // A plain line has the color of the sign and can lie over its edge.
    const settings: tile57.render.resolve.Settings = .{ .display_other = true, .boundary_style = .symbolized };
    const size = 600;
    const at = Place.of(corner, size / 2, size / 2);
    const out = try chart.renderView(at[0], at[1], zoom, size, size, .day, &settings, .ppm, null);
    defer tile57.freeBytes(out);
    const picture = out[out.len - size * size * 3 ..];
    var least: usize = std.math.maxInt(usize);
    var most: usize = 0;
    for (areas) |r| {
        // Inside the line of the area.
        var marks: usize = 0;
        const x0: usize = @intFromFloat(r.x + 4);
        const y0: usize = @intFromFloat(r.y + 4);
        const water = picture[(y0 * size + x0) * 3 ..][0..3];
        for (y0..y0 + 16) |y| for (x0..x0 + 52) |x| {
            if (!std.mem.eql(u8, picture[(y * size + x) * 3 ..][0..3], water)) marks += 1;
        };
        least = @min(least, marks);
        most = @max(most, marks);
        // A tap beside the sign names the area too, and one time only.
        for ([_][2]f64{ .{ 3, 3 }, .{ r.w / 2, r.h / 2 } }) |d| {
            const p = Place.of(corner, r.x + d[0], r.y + d[1]);
            var waves: usize = 0;
            for (try chart.queryFeaturesWith(a, p[0], p[1], zoom, .{})) |hit| {
                if (std.mem.eql(u8, hit.class, "SNDWAV")) waves += 1;
            }
            try testing.expectEqual(1, waves);
        }
    }
    // One sign in each area. Its edges take other shades on another px.
    testing.expect(least > 40 and most < 2 * least) catch |e| {
        std.debug.print("the areas have {d} to {d} px of marks\n", .{ least, most });
        return e;
    };
}

// S-101 draws the pattern of an obstruction (12) under the depth numbers (18), and
// the one sign of a danger is above them (19). A sign of the pattern in a small foul
// area is a part of the area, so it never covers a depth number.
test "the signs of a small foul area stay under the depth numbers" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testIo();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(a, &.{ try tmpPath(a, &tmp), "TS5FOUL0.000" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try (try tile57.enc.Description.parse(a,
        \\{"description":1,"name":"TS5FOUL0","scale":20000,"features":[
        \\{"id":"c1","class":"M_COVR","prim":"area","geometry":[[[61.3,-32.7],[61.5,-32.7],[61.5,-32.5],[61.3,-32.5],[61.3,-32.7]]],"attrs":{"CATCOV":"1"}},
        \\{"id":"d1","class":"DEPARE","prim":"area","geometry":[[[61.3,-32.7],[61.5,-32.7],[61.5,-32.5],[61.3,-32.5],[61.3,-32.7]]],"attrs":{"DRVAL1":"10","DRVAL2":"20"}},
        \\{"id":"f1","class":"OBSTRN","prim":"area","geometry":[[[61.4,-32.6],[61.403,-32.6],[61.403,-32.598],[61.4,-32.598],[61.4,-32.6]]],"attrs":{"CATOBS":"6","WATLEV":"3"}},
        \\{"id":"o1","class":"OBSTRN","prim":"point","geometry":[[61.41,-32.6]],"attrs":{"CATOBS":"1","WATLEV":"3","VALSOU":"4"}}]}
    , null)).write(a, null) });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    var r = try tile57.pmtiles.Reader.init(a, pm);
    var signs: usize = 0;
    var dangers: usize = 0;
    _ = try r.getCompressed(0, 0, 0); // reads the root directory
    for (r.root) |entry| {
        if (entry.run_length == 0) continue;
        const at = tile57.pmtiles.tileIdToZxy(entry.tile_id).?;
        const bytes = (try r.getTile(a, at.z, at.x, at.y)) orelse continue;
        for (try tile57.mlt.decode(a, bytes)) |layer| {
            if (!std.mem.startsWith(u8, layer.name, "point_symbols")) continue;
            for (layer.features) |f| {
                var name: []const u8 = "";
                var class: []const u8 = "";
                var rank: i64 = -1;
                for (f.properties) |p| {
                    if (std.mem.eql(u8, p.key, "symbol_name")) name = p.value.string;
                    if (std.mem.eql(u8, p.key, "class")) class = p.value.string;
                    if (std.mem.eql(u8, p.key, "ep")) rank = p.value.int;
                }
                if (!std.mem.eql(u8, class, "OBSTRN")) continue;
                if (std.mem.eql(u8, name, "FOULAR01P")) {
                    signs += 1;
                    // 12, and 17 where the area counts as a danger. A number has 18.
                    try testing.expect(rank == 12 or rank == 17);
                } else {
                    dangers += 1;
                    try testing.expectEqual(19, rank);
                }
            }
        }
    }
    try testing.expect(signs > 0 and dangers > 0);
}

// The finished place, not the instruction. The drawing of a sign is beside its
// pivot by the offset of its file, so that some signs at one place do not cover
// each other. The pivot is the middle of the drawing less this offset, and it
// must be the center of gravity of the area, also for an area of 20 m.
test "the pivot of a centered sign is at the center of its area in the finished picture" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testIo();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(a, &tmp);

    // RESTRN, and the middle of the symbolBox of the sign in mm (x right, y down).
    const signs = [_]struct { restrn: []const u8, x: f64, y: f64 }{
        .{ .restrn = "1", .x = 12.545, .y = 11.65 }, // ACHRES51
        .{ .restrn = "3", .x = 15.585, .y = -7.14 }, // FSHRES51
        .{ .restrn = "7", .x = -14.92, .y = -3.78 }, // ENTRES51
    };
    // The side of the area in degrees: 11 m, 22 m, 44 m, and 890 m.
    const sides = [_]f64{ 0.0001, 0.0002, 0.0004, 0.008 };
    const West = 61.35;
    const South = -32.62;
    for (signs, 0..) |sign, i| for (sides, 0..) |side, j| {
        const w = West + 0.0123457 * @as(f64, @floatFromInt(i + 1));
        const s = South + 0.0112343 * @as(f64, @floatFromInt(j + 1));
        const json = try std.fmt.allocPrint(a,
            \\{{"description":1,"name":"TS5SIGN1","scale":5000,"features":[
            \\{{"id":"c1","class":"M_COVR","prim":"area","geometry":[[[61.3,-32.7],[61.5,-32.7],[61.5,-32.5],[61.3,-32.5],[61.3,-32.7]]],"attrs":{{"CATCOV":"1"}}}},
            \\{{"id":"d1","class":"DEPARE","prim":"area","geometry":[[[61.3,-32.7],[61.5,-32.7],[61.5,-32.5],[61.3,-32.5],[61.3,-32.7]]],"attrs":{{"DRVAL1":"10","DRVAL2":"20"}}}},
            \\{{"id":"r1","class":"RESARE","prim":"area","geometry":[[[{d:.7},{d:.7}],[{d:.7},{d:.7}],[{d:.7},{d:.7}],[{d:.7},{d:.7}],[{d:.7},{d:.7}]]],"attrs":{{"RESTRN":"{s}"}}}}]}}
        , .{ w, s, w + side, s, w + side, s + side, w, s + side, w, s, sign.restrn });
        const path = try std.fs.path.join(a, &.{ dir, "TS5SIGN1.000" });
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try (try tile57.enc.Description.parse(a, json, null)).write(a, null) });
        const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
        defer tile57.freeBytes(pm);
        const chart = try tile57.Chart.openBytes(pm, .pmtiles, null);
        defer chart.deinit();

        var box: SignBox = .{};
        const table: SignBox.cb.CCanvas = .{ .ctx = &box, .fill_path = SignBox.fill, .stroke_path = SignBox.stroke, .fill_pattern = SignBox.pattern, .draw_glyphs = SignBox.glyphs };
        // In the small areas the sign has no room, so only a view with no limit of the
        // scale draws it.
        const settings: tile57.render.resolve.Settings = .{ .ignore_scamin = true };
        const size = 800;
        const zoom = 18;
        const out = try chart.renderView(w + side / 2, s + side / 2, zoom, size, size, .day, &settings, .callback, &table);
        tile57.freeBytes(out);
        const mm = tile57.render.sndfrm.PX_PER_MM;
        const dx = (box.x0 + box.x1) / 2 - sign.x * mm - size / 2;
        const dy = (box.y0 + box.y1) / 2 - sign.y * mm - size / 2;
        // One px is 0.5 m here. The position in a tile and the line of the
        // drawing round to less than 2 px.
        testing.expect(@abs(dx) < 2 and @abs(dy) < 2) catch |e| {
            std.debug.print("RESTRN {s}, side {d} degrees: the pivot is {d:.1}, {d:.1} px from the center\n", .{ sign.restrn, side, dx, dy });
            return e;
        };
    };
}

test "a traffic separation zone lets the depth through in a picture and in a PDF (#118)" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const json =
        \\{"description":1,"name":"TS5ZONE1","scale":50000,"features":[
        \\{"id":"c1","class":"M_COVR","prim":"area","geometry":[[[9.9,49.9],[10.1,49.9],[10.1,50.1],[9.9,50.1],[9.9,49.9]]],"attrs":{"CATCOV":"1"}},
        \\{"id":"d1","class":"DEPARE","prim":"area","geometry":[[[9.9,49.9],[10.1,49.9],[10.1,50.1],[9.9,50.1],[9.9,49.9]]],"attrs":{"DRVAL1":"0","DRVAL2":"1.8"}},
        \\{"id":"z1","class":"TSEZNE","prim":"area","geometry":[[[10.0,49.9],[10.1,49.9],[10.1,50.1],[10.0,50.1],[10.0,49.9]]],"attrs":{}}]}
    ;
    const path = try std.fs.path.join(a, &.{ try tmpPath(a, &tmp), "TS5ZONE1.000" });
    try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = path, .data = try (try tile57.enc.Description.parse(a, json, null)).write(a, null) });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    const chart = try tile57.Chart.openBytes(pm, .pmtiles, null);
    defer chart.deinit();

    const settings: tile57.render.resolve.Settings = .{};
    const size = 400;
    const png = try chart.renderView(10, 50, 13, size, size, .day, &settings, .png, null);
    defer tile57.freeBytes(png);
    const img = try tile57.render.png.decodeRgba(a, png);
    // The zone is the right half. TRFCF by day is #cba9f9.
    const zone = [3]f64{ 0xcb, 0xa9, 0xf9 };
    const depth = img.rgba[(100 * size + 100) * 4 ..][0..3];
    const mixed = img.rgba[(100 * size + 300) * 4 ..][0..3];
    for (zone, depth, mixed) |z, d, m| {
        const want = @as(f64, @floatFromInt(d)) * 0.75 + z * 0.25;
        try testing.expectApproxEqAbs(want, @as(f64, @floatFromInt(m)), 1.5);
    }

    const pdf = try chart.renderView(10, 50, 13, size, size, .day, &settings, .pdf, null);
    defer tile57.freeBytes(pdf);
    // 63 of 255 is the opacity of a transparency of 0.75.
    try testing.expect(std.mem.indexOf(u8, pdf, "/A63 << /ca 0.2471") != null);
    try testing.expect(std.mem.indexOf(u8, pdf, "/A63 gs\n0.80 0.66 0.98 rg\n") != null);
}

test "a buoy of two charts stays in the picture where the finer chart takes over (#136)" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = testIo();
    // A coast chart of 1:80,000 and a harbor chart of 1:12,000 have the same buoy. The one
    // of the harbor shows only at the scales for which its chart is made.
    for ([_]f64{ 39.005, 60.005, -60.005 }) |lat| {
        var charts: [2]*tile57.Chart = undefined;
        var archives: [2]tile57.compose.ChartArchive = undefined;
        for ([_]i32{ 80_000, 12_000 }, [_][]const u8{ "179999", "21999" }, [_]f64{ 0.5, 0.1 }, 0..) |cscl, scamin, half, i| {
            const name = if (i == 0) "COAST1.000" else "HARBR1.000";
            var b = try tile57.enc.Builder.init(a, .{ .dsnm = name, .isdt = "20261221", .params = .{ .cscl = cscl } });
            defer b.deinit();
            _ = try b.point(try b.objectCode("BOYSPP"), .{ .lon = 10.005, .lat = lat }, &.{
                .{ .code = try b.attributeCode("BOYSHP"), .value = "4" },
                .{ .code = try b.attributeCode("SCAMIN"), .value = scamin },
            });
            _ = try b.area(try b.objectCode("M_COVR"), &.{&.{
                .{ .lon = 10 - half, .lat = lat - half }, .{ .lon = 10 + half, .lat = lat - half },
                .{ .lon = 10 + half, .lat = lat + half }, .{ .lon = 10 - half, .lat = lat + half },
                .{ .lon = 10 - half, .lat = lat - half },
            }}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
            const bytes = try b.write(arena, null);
            var tmp = testing.tmpDir(.{});
            defer tmp.cleanup();
            const path = try std.fs.path.join(arena, &.{ try tmpPath(arena, &tmp), name });
            try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });
            const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
            defer tile57.freeBytes(pm);
            charts[i] = try tile57.Chart.openBytes(try arena.dupe(u8, pm), .pmtiles, null);
            archives[i] = .{ .reader = charts[i].pmtilesReader().?, .cov = charts[i].decodedCoverage().? };
        }
        defer for (charts) |c| c.deinit();
        const src = (try tile57.compose.ComposeSource.open(a, &archives, null)) orelse return error.NoCoverage;
        defer src.deinit();

        const first = tile57.style.scaminDisplayZoom(179_999, lat) + 1;
        var zoom = first + 0.01;
        while (zoom < 17) : (zoom += 0.13) {
            errdefer std.debug.print("at {d}, zoom {d}, 1:{d}\n", .{ lat, zoom, tile57.style.displayDenom(zoom - 1, lat) });
            QueryClasses.n = 0;
            const cb = tile57.render.query.QueryCb{ .ctx = null, .feature = QueryClasses.onFeature };
            try tile57.compose.queryPoint(src, 10.005, lat, zoom, null, &cb);
            try testing.expect(QueryClasses.has("BOYSPP"));
            // The picture has the buoy, so it is the one with no limits.
            const live = try tile57.compose.renderView(src, 10.005, lat, zoom, 64, 64, .day, &.{}, .png, null);
            defer tile57.freeBytes(live);
            const all = try tile57.compose.renderView(src, 10.005, lat, zoom, 64, 64, .day, &.{ .ignore_scamin = true }, .png, null);
            defer tile57.freeBytes(all);
            try testing.expectEqualSlices(u8, all, live);
        }
        // The control: just before the limit of the coast chart there is no buoy.
        QueryClasses.n = 0;
        const cb = tile57.render.query.QueryCb{ .ctx = null, .feature = QueryClasses.onFeature };
        try tile57.compose.queryPoint(src, 10.005, lat, first - 0.01, null, &cb);
        try testing.expect(!QueryClasses.has("BOYSPP"));
    }
}

/// An archive with two lines on one edge. `scamin` has the smallest scale of the lower
/// line and of the upper one.
fn sharedEdge(a: std.mem.Allocator, arena: std.mem.Allocator, scamin: ?[2][]const u8) ![]const u8 {
    // An anchorage whose north side is the boundary of a traffic scheme. No coastline:
    // there S-57 leaves out the line of the area itself.
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "EDGE001.000", .isdt = "20261225", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    const box = struct {
        fn box(w: f64, s: f64, e: f64, n: f64) [5]tile57.enc.Point {
            return .{ .{ .lon = w, .lat = s }, .{ .lon = w, .lat = n }, .{ .lon = e, .lat = n }, .{ .lon = e, .lat = s }, .{ .lon = w, .lat = s } };
        }
    }.box;
    _ = try b.area(try b.objectCode("M_COVR"), &.{&box(10, 50, 10.02, 50.01)}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&box(10, 50, 10.02, 50.01)}, &.{
        .{ .code = try b.attributeCode("DRVAL1"), .value = "5" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "10" },
    });
    const s57 = tile57.formats.s57;
    const w = try b.node(s57.RCNM_VC, .{ .lon = 10.005, .lat = 50.005 });
    const e = try b.node(s57.RCNM_VC, .{ .lon = 10.015, .lat = 50.005 });
    const shared: s57.SpatialRef = .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = try b.edge(w, e, &.{}) }, .ornt = 1, .usag = 1, .mask = 255 };
    const south: s57.SpatialRef = .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = try b.edge(e, w, &.{ .{ .lon = 10.015, .lat = 50.002 }, .{ .lon = 10.005, .lat = 50.002 } }) }, .ornt = 1, .usag = 1, .mask = 255 };
    _ = try b.feature(try b.objectCode("ACHARE"), 3, &.{ shared, south }, if (scamin) |sc| &.{.{ .code = try b.attributeCode("SCAMIN"), .value = sc[0] }} else &.{});
    _ = try b.feature(try b.objectCode("TSSBND"), 2, &.{shared}, if (scamin) |sc| &.{.{ .code = try b.attributeCode("SCAMIN"), .value = sc[1] }} else &.{});
    const bytes = try b.write(arena, null);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(arena, &.{ try tmpPath(arena, &tmp), "EDGE001.000" });
    try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = path, .data = bytes });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    return arena.dupe(u8, pm);
}

test "on a shared edge a tile has only the line of the higher priority" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const pm = try sharedEdge(a, arena, null);
    const chart = try tile57.Chart.openBytes(pm, .pmtiles, null);
    defer chart.deinit();
    const archives = [_]tile57.compose.ChartArchive{.{ .reader = chart.pmtilesReader().?, .cov = chart.decodedCoverage().? }};
    const src = (try tile57.compose.ComposeSource.open(a, &archives, null)) orelse return error.NoCoverage;
    defer src.deinit();

    const tile = tile57.tile;
    const z = 14;
    const n: f64 = 1 << z;
    // How many lines of a class cross the meridian 10.01 at the shared edge, and at the south side.
    var scheme: usize = 0;
    var limit_north: usize = 0;
    var limit_south: usize = 0;
    // The part of the limit below the scheme, for a pick and for a display without the
    // group of the scheme.
    var below: usize = 0;
    const at = tile.lonLatToWorld(10.01, 50.0035);
    const tx: u32 = @intFromFloat(at[0] * n);
    for ([_]f64{ 50.005, 50.002 }) |lat| {
        const ty: u32 = @intFromFloat(tile.lonLatToWorld(10.01, lat)[1] * n);
        const raw = (try src.tile(arena, z, tx, ty)).tile orelse return error.NoTile;
        for (try tile57.mlt.decode(arena, raw)) |layer| for (layer.features) |f| {
            if (f.geom_type != .linestring) continue;
            const class = for (f.properties) |p| {
                if (std.mem.eql(u8, p.key, "class")) break p.value.string;
            } else continue;
            const hidden = tile57.mvt.valueOf(f.properties, "vg_over") != null;
            for (f.parts) |part| for (part[0 .. part.len - 1], part[1..]) |p, q| {
                const from = tile.tileToLonLat(@floatFromInt(p.x), @floatFromInt(p.y), z, tx, ty, tile.EXTENT);
                const to = tile.tileToLonLat(@floatFromInt(q.x), @floatFromInt(q.y), z, tx, ty, tile.EXTENT);
                if (@abs(from[1] - lat) > 0.0001 or @abs(to[1] - lat) > 0.0001 or from[0] == to[0]) continue;
                if (std.mem.eql(u8, class, "TSSBND")) scheme += 1;
                if (std.mem.eql(u8, class, "ACHARE")) if (hidden) {
                    below += 1;
                } else if (lat == 50.005) {
                    limit_north += 1;
                } else {
                    limit_south += 1;
                };
            };
        };
    }
    try testing.expect(scheme > 0);
    try testing.expect(limit_south > 0);
    try testing.expectEqual(0, limit_north);
    try testing.expect(below > 0);
}

test "a chart that is a dot on the display has its land, its depths, and its dangers, and no more" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // A harbor chart of 0.1 degrees. Its band begins at zoom 13. In the largest view
    // of a tile of zoom 7 it is 36 points wide and 57 high, and at zoom 9 it is 146
    // wide: scene.HAZARDS_PT is between them.
    const lat = 50.05;
    const half = 0.05;
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "HARBR2.000", .isdt = "20261226", .params = .{ .cscl = 12_000 } });
    defer b.deinit();
    const ring = [_]tile57.enc.Point{
        .{ .lon = 10 - half, .lat = lat - half }, .{ .lon = 10 - half, .lat = lat + half },
        .{ .lon = 10 + half, .lat = lat + half }, .{ .lon = 10 + half, .lat = lat - half },
        .{ .lon = 10 - half, .lat = lat - half },
    };
    const small = [_]tile57.enc.Point{
        .{ .lon = 10.01, .lat = lat + 0.01 }, .{ .lon = 10.01, .lat = lat + 0.02 }, .{ .lon = 10.02, .lat = lat + 0.02 },
        .{ .lon = 10.02, .lat = lat + 0.01 }, .{ .lon = 10.01, .lat = lat + 0.01 },
    };
    _ = try b.area(try b.objectCode("M_COVR"), &.{&ring}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&ring}, &.{
        .{ .code = try b.attributeCode("DRVAL1"), .value = "5" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "10" },
    });
    _ = try b.area(try b.objectCode("LNDARE"), &.{&small}, &.{});
    _ = try b.area(try b.objectCode("RESARE"), &.{&small}, &.{.{ .code = try b.attributeCode("RESTRN"), .value = "1" }});
    _ = try b.point(try b.objectCode("UWTROC"), .{ .lon = 9.98, .lat = lat }, &.{ .{ .code = try b.attributeCode("VALSOU"), .value = "1.5" }, .{ .code = try b.attributeCode("WATLEV"), .value = "3" } });
    _ = try b.point(try b.objectCode("PILPNT"), .{ .lon = 9.99, .lat = lat }, &.{});
    // No SCAMIN: S-52 shows these at each scale.
    _ = try b.point(try b.objectCode("BOYLAT"), .{ .lon = 10, .lat = lat }, &.{ .{ .code = try b.attributeCode("BOYSHP"), .value = "2" }, .{ .code = try b.attributeCode("CATLAM"), .value = "1" } });
    _ = try b.point(try b.objectCode("LNDMRK"), .{ .lon = 10.004, .lat = lat + 0.002 }, &.{.{ .code = try b.attributeCode("CATLMK"), .value = "17" }});
    const bytes = try b.write(arena, null);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(arena, &.{ try tmpPath(arena, &tmp), "HARBR2.000" });
    try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = path, .data = bytes });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    const chart = try tile57.Chart.openBytes(pm, .pmtiles, null);
    defer chart.deinit();
    const archives = [_]tile57.compose.ChartArchive{.{ .reader = chart.pmtilesReader().?, .cov = chart.decodedCoverage().? }};
    const src = (try tile57.compose.ComposeSource.open(a, &archives, null)) orelse return error.NoCoverage;
    defer src.deinit();

    const names = [_][]const u8{ "DEPARE", "LNDARE", "UWTROC", "PILPNT", "RESARE", "BOYLAT", "LNDMRK" };
    for ([_]u8{ 7, 9, 11, 13 }) |z| {
        errdefer std.debug.print("zoom {d}\n", .{z});
        const n: f64 = @floatFromInt(@as(u32, 1) << @intCast(z));
        const w = tile57.tile.lonLatToWorld(10, lat);
        const raw = (try src.tile(arena, z, @intFromFloat(w[0] * n), @intFromFloat(w[1] * n))).tile orelse return error.NoTile;
        var has = std.mem.zeroes([names.len]bool);
        for (try tile57.mlt.decode(arena, raw)) |layer| for (layer.features) |f| {
            const class = for (f.properties) |p| {
                if (std.mem.eql(u8, p.key, "class")) break p.value.string;
            } else continue;
            for (names, &has) |name, *h| h.* = h.* or std.mem.eql(u8, class, name);
        };
        // The Display Base and the hazards are in each tile.
        try testing.expectEqualSlices(bool, &.{ true, true, true, true }, has[0..4]);
        // The rest is there from 90 points on.
        const wide = z >= 9;
        try testing.expectEqualSlices(bool, &.{ wide, wide, wide }, has[4..]);
    }
}

/// The classes of `names` that the tile of zoom `z` at a position has, and for each
/// one the count of its lines that are hidden under another line (`vg_over`).
fn classesInTile(arena: std.mem.Allocator, src: *tile57.compose.ComposeSource, z: u8, lon: f64, lat: f64, names: []const []const u8, has: []bool, under: []usize) !void {
    const n: f64 = @floatFromInt(@as(u32, 1) << @intCast(z));
    const w = tile57.tile.lonLatToWorld(lon, lat);
    const raw = (try src.tile(arena, z, @intFromFloat(w[0] * n), @intFromFloat(w[1] * n))).tile orelse return error.NoTile;
    for (try tile57.mlt.decode(arena, raw)) |layer| for (layer.features) |f| {
        var class: []const u8 = "";
        var over = false;
        for (f.properties) |p| {
            if (std.mem.eql(u8, p.key, "class")) class = p.value.string;
            if (std.mem.eql(u8, p.key, "vg_over")) over = true;
        }
        for (names, has, under) |name, *h, *u| if (std.mem.eql(u8, class, name)) {
            h.* = true;
            if (over) u.* += 1;
        };
    };
}

test "a native chart of S-101 keeps each object far below its scale" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // A pile with a scale minimum of 1:21,999 on a chart of 1:12,000. A pile is a
    // hazard, and in a native chart it has no S-57 code that says so. So the rule of
    // the two zooms past a SCAMIN does not run there.
    const s101 = tile57.formats.s101;
    const bytes = try s101.testchart.s101Pile(arena, "21999");
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(arena, &.{ try tmpPath(arena, &tmp), "TS5TEST1.000" });
    try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = path, .data = bytes });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    const chart = try tile57.Chart.openBytes(pm, .pmtiles, null);
    defer chart.deinit();
    const archives = [_]tile57.compose.ChartArchive{.{ .reader = chart.pmtilesReader().?, .cov = chart.decodedCoverage().? }};
    const src = (try tile57.compose.ComposeSource.open(a, &archives, null)) orelse return error.NoCoverage;
    defer src.deinit();
    const at = s101.testchart.obstruction(0);
    for ([_]u8{ 4, 8, 12 }) |z| {
        errdefer std.debug.print("zoom {d}\n", .{z});
        var has = [_]bool{false};
        var under = [_]usize{0};
        try classesInTile(arena, src, z, at.lon, at.lat, &.{"Pile"}, &has, &under);
        try testing.expect(has[0]);
    }
}

test "a tall and narrow chart is no dot while its height is over the limit" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // A harbor chart of 0.02 by 0.3 degrees, as of a river. In the largest view of a
    // tile of zoom 10 it is 58 points wide and 1,359 high. At zoom 6 it is 85 high.
    const lat = 50.05;
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "RIVER1.000", .isdt = "20261226", .params = .{ .cscl = 12_000 } });
    defer b.deinit();
    const ring = [_]tile57.enc.Point{
        .{ .lon = 9.99, .lat = lat - 0.15 },  .{ .lon = 9.99, .lat = lat + 0.15 },
        .{ .lon = 10.01, .lat = lat + 0.15 }, .{ .lon = 10.01, .lat = lat - 0.15 },
        .{ .lon = 9.99, .lat = lat - 0.15 },
    };
    _ = try b.area(try b.objectCode("M_COVR"), &.{&ring}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&ring}, &.{
        .{ .code = try b.attributeCode("DRVAL1"), .value = "5" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "10" },
    });
    _ = try b.point(try b.objectCode("BOYLAT"), .{ .lon = 10, .lat = lat }, &.{ .{ .code = try b.attributeCode("BOYSHP"), .value = "2" }, .{ .code = try b.attributeCode("CATLAM"), .value = "1" } });
    const bytes = try b.write(arena, null);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(arena, &.{ try tmpPath(arena, &tmp), "RIVER1.000" });
    try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = path, .data = bytes });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    const chart = try tile57.Chart.openBytes(pm, .pmtiles, null);
    defer chart.deinit();
    const archives = [_]tile57.compose.ChartArchive{.{ .reader = chart.pmtilesReader().?, .cov = chart.decodedCoverage().? }};
    const src = (try tile57.compose.ComposeSource.open(a, &archives, null)) orelse return error.NoCoverage;
    defer src.deinit();

    for ([_]u8{ 6, 8, 10 }) |z| {
        errdefer std.debug.print("zoom {d}\n", .{z});
        var has = [_]bool{false};
        var under = [_]usize{0};
        try classesInTile(arena, src, z, 10, lat, &.{"BOYLAT"}, &has, &under);
        try testing.expectEqual(z >= 8, has[0]);
    }
}

test "the limit of a hazard has no gap where the line above it is not in the tile" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // A harbor chart of 0.1 degrees. The north side of a fish farm is the boundary of a traffic
    // scheme, and the line of the scheme is the higher one.
    const lat = 50.05;
    const half = 0.05;
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "HARBR3.000", .isdt = "20261226", .params = .{ .cscl = 12_000 } });
    defer b.deinit();
    const ring = [_]tile57.enc.Point{
        .{ .lon = 10 - half, .lat = lat - half }, .{ .lon = 10 - half, .lat = lat + half },
        .{ .lon = 10 + half, .lat = lat + half }, .{ .lon = 10 + half, .lat = lat - half },
        .{ .lon = 10 - half, .lat = lat - half },
    };
    _ = try b.area(try b.objectCode("M_COVR"), &.{&ring}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&ring}, &.{
        .{ .code = try b.attributeCode("DRVAL1"), .value = "5" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "10" },
    });
    const s57 = tile57.formats.s57;
    const w = try b.node(s57.RCNM_VC, .{ .lon = 9.97, .lat = lat + 0.03 });
    const e = try b.node(s57.RCNM_VC, .{ .lon = 10.03, .lat = lat + 0.03 });
    const shared: s57.SpatialRef = .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = try b.edge(w, e, &.{}) }, .ornt = 1, .usag = 1, .mask = 255 };
    const south: s57.SpatialRef = .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = try b.edge(e, w, &.{ .{ .lon = 10.03, .lat = lat - 0.03 }, .{ .lon = 9.97, .lat = lat - 0.03 } }) }, .ornt = 1, .usag = 1, .mask = 255 };
    _ = try b.feature(try b.objectCode("MARCUL"), 3, &.{ shared, south }, &.{});
    _ = try b.feature(try b.objectCode("TSSBND"), 2, &.{shared}, &.{});
    const bytes = try b.write(arena, null);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(arena, &.{ try tmpPath(arena, &tmp), "HARBR3.000" });
    try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = path, .data = bytes });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    const chart = try tile57.Chart.openBytes(pm, .pmtiles, null);
    defer chart.deinit();
    const archives = [_]tile57.compose.ChartArchive{.{ .reader = chart.pmtilesReader().?, .cov = chart.decodedCoverage().? }};
    const src = (try tile57.compose.ComposeSource.open(a, &archives, null)) orelse return error.NoCoverage;
    defer src.deinit();

    for ([_]u8{ 7, 13 }) |z| {
        errdefer std.debug.print("zoom {d}\n", .{z});
        var has = [_]bool{ false, false };
        var under = [_]usize{ 0, 0 };
        try classesInTile(arena, src, z, 10, lat + 0.03, &.{ "MARCUL", "TSSBND" }, &has, &under);
        try testing.expect(has[0]);
        // In the band the boundary of the scheme hides the north side of the fish farm.
        // Where the chart is a dot, the boundary is gone, and the limit is whole.
        try testing.expectEqual(z == 13, has[1]);
        try testing.expectEqual(z == 13, under[0] > 0);
    }
}

test "two zooms below the band of its chart each object is in a layer of its own, and shows with the scale minimum off (#109, #110)" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // A coast chart from 9.5 to 10.5 east, and a harbor chart over its middle. Each has
    // the same objects at one place on the ground of the harbor chart, and the coast
    // chart has a landmark there too.
    var charts: [2]*tile57.Chart = undefined;
    var archives: [2]tile57.compose.ChartArchive = undefined;
    const lat = 50.05;
    for ([_]i32{ 200_000, 12_000 }, [_]f64{ 0.5, 0.05 }, [_][]const u8{ "COAST1.000", "HARBR1.000" }, 0..) |cscl, half, name, i| {
        var b = try tile57.enc.Builder.init(a, .{ .dsnm = name, .isdt = "20261225", .params = .{ .cscl = cscl } });
        defer b.deinit();
        const ring = [_]tile57.enc.Point{
            .{ .lon = 10 - half, .lat = lat - half }, .{ .lon = 10 - half, .lat = lat + half },
            .{ .lon = 10 + half, .lat = lat + half }, .{ .lon = 10 + half, .lat = lat - half },
            .{ .lon = 10 - half, .lat = lat - half },
        };
        _ = try b.area(try b.objectCode("M_COVR"), &.{&ring}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
        _ = try b.area(try b.objectCode("DEPARE"), &.{&ring}, &.{
            .{ .code = try b.attributeCode("DRVAL1"), .value = "5" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "10" },
        });
        if (i == 0) {
            _ = try b.point(try b.objectCode("LNDMRK"), .{ .lon = 10, .lat = lat }, &.{.{ .code = try b.attributeCode("CATLMK"), .value = "17" }});
        } else {
            const scamin: tile57.enc.Attr = .{ .code = try b.attributeCode("SCAMIN"), .value = "21999" };
            _ = try b.point(try b.objectCode("BOYSPP"), .{ .lon = 10, .lat = lat }, &.{ .{ .code = try b.attributeCode("BOYSHP"), .value = "4" }, scamin });
            _ = try b.point(try b.objectCode("LIGHTS"), .{ .lon = 10, .lat = lat }, &.{.{ .code = try b.attributeCode("COLOUR"), .value = "3" }});
            // One sounding with a SCAMIN, and one with none.
            _ = try b.soundings(&.{.{ 10, lat, 7.1 }}, &.{scamin});
            _ = try b.soundings(&.{.{ 10, lat, 7.2 }}, &.{});
        }
        const bytes = try b.write(arena, null);
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const path = try std.fs.path.join(arena, &.{ try tmpPath(arena, &tmp), name });
        try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = path, .data = bytes });
        const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
        defer tile57.freeBytes(pm);
        charts[i] = try tile57.Chart.openBytes(pm, .pmtiles, null);
        archives[i] = .{ .reader = charts[i].pmtilesReader().?, .cov = charts[i].decodedCoverage().? };
    }
    defer for (charts) |c| c.deinit();

    const tile = tile57.tile;
    for ([_]bool{ false, true }) |both| {
        // Alone the harbor chart shows from the first zoom on. Beside the coast chart it
        // shows from zoom 14 on (1:11,600), and the coast chart is in the picture before.
        const src = (try tile57.compose.ComposeSource.open(a, if (both) &archives else archives[1..], null)) orelse return error.NoCoverage;
        defer src.deinit();
        // The buoy and its sounding show from 1:21,999 on, which is in the tiles of zoom 13.
        // They are there down to zoom 11, two zooms past (scene.FAR_ZOOMS), and farther out
        // they are not. The light and the other sounding have no SCAMIN, so nothing hides
        // them.
        for ([_]u8{ 8, 10, 11, 12 }) |z| {
            errdefer std.debug.print("zoom {d}, both charts {}\n", .{ z, both });
            const n: f64 = @floatFromInt(@as(u32, 1) << @intCast(z));
            const w = tile.lonLatToWorld(10, lat);
            const raw = (try src.tile(arena, z, @intFromFloat(w[0] * n), @intFromFloat(w[1] * n))).tile orelse return error.NoTile;
            var near: usize = 0;
            var far = std.mem.zeroes([3]usize);
            var landmark = false;
            for (try tile57.mlt.decode(arena, raw)) |layer| for (layer.features) |f| {
                const class = for (f.properties) |p| {
                    if (std.mem.eql(u8, p.key, "class")) break p.value.string;
                } else continue;
                landmark = landmark or std.mem.eql(u8, class, "LNDMRK");
                for ([_][]const u8{ "BOYSPP", "LIGHTS", "SOUNDG" }, &far) |name, *count| if (std.mem.eql(u8, class, name)) {
                    if (tile57.mvt.isFar(layer.name)) count.* += 1 else near += 1;
                };
            };
            errdefer std.debug.print("near {d}, far {any}\n", .{ near, far });
            try testing.expectEqual(both, landmark);
            try testing.expectEqual(!both, near > 0);
            try testing.expectEqual(0, far[1]);
            if (!both and z >= 11) {
                try testing.expect(far[0] > 0 and far[2] == 1);
            } else {
                try testing.expectEqualSlices(usize, &.{ 0, 0, 0 }, &far);
            }
            // The switch of the mariner decides what the picture and the scene have.
            const zoom = @as(f64, @floatFromInt(z)) + 0.5;
            const off = try tile57.compose.renderView(src, 10, lat, zoom, 128, 128, .day, &.{ .display_other = true }, .png, null);
            defer tile57.freeBytes(off);
            const on = try tile57.compose.renderView(src, 10, lat, zoom, 128, 128, .day, &.{ .display_other = true, .ignore_scamin = true }, .png, null);
            defer tile57.freeBytes(on);
            // A view of this zoom reads the tiles of the zoom before it.
            const seen = z >= 12;
            try testing.expectEqual(both or !seen, std.mem.eql(u8, off, on));
            const alone = try charts[1].renderView(10, lat, zoom, 128, 128, .day, &.{ .display_other = true, .ignore_scamin = true }, .png, null);
            defer tile57.freeBytes(alone);
            if (!both) try testing.expectEqualSlices(u8, alone, on);
            // A tap names an object when the picture has it.
            for ([_]bool{ false, true }) |ignore| {
                const m = tile57.render.resolve.Settings{ .display_other = true, .ignore_scamin = ignore };
                const picked: tile57.render.query.QueryCb = .{ .ctx = null, .feature = &QueryClasses.onFeature };
                QueryClasses.n = 0;
                try tile57.compose.queryPoint(src, 10, lat, zoom, &m, &picked);
                try testing.expectEqual(ignore and !both and seen, QueryClasses.has("BOYSPP"));
                QueryClasses.n = 0;
                try charts[1].queryPoint(10, lat, zoom, &m, &picked);
                try testing.expectEqual(ignore and seen, QueryClasses.has("BOYSPP"));
            }
        }
    }
}

test "below the band of a chart a hidden line has the line above it in the same tile" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // The smallest scale of a line decides whether it is in a far layer. The upper line
    // shows at least as far out as the one that it hides, or it hides nothing.
    for ([_]struct { scamin: [2][]const u8, hides: bool }{
        .{ .scamin = .{ "20000", "20000" }, .hides = true },
        .{ .scamin = .{ "20000", "9000000" }, .hides = true },
        .{ .scamin = .{ "9000000", "20000" }, .hides = false },
    }) |c| {
        const chart = try tile57.Chart.openBytes(try sharedEdge(a, arena, c.scamin), .pmtiles, null);
        defer chart.deinit();
        var hidden: usize = 0;
        for ([_]u8{ 8, 10, 14 }) |z| {
            const at = tile57.tile.lonLatToWorld(10.01, 50.005);
            const n: f64 = @floatFromInt(@as(u32, 1) << @intCast(z));
            const raw = (try chart.pmtilesReader().?.getTile(arena, z, @intFromFloat(at[0] * n), @intFromFloat(at[1] * n))) orelse return error.NoTile;
            // The lines in the layers that each display reads, and in all of them.
            var upper = [2]usize{ 0, 0 };
            var lower = [2]usize{ 0, 0 };
            for (try tile57.mlt.decode(arena, raw)) |layer| for (layer.features) |f| {
                if (f.geom_type != .linestring) continue;
                const far = @intFromBool(tile57.mvt.isFar(layer.name));
                const class = (tile57.mvt.valueOf(f.properties, "class") orelse continue).string;
                if (std.mem.eql(u8, class, "TSSBND")) upper[far] += 1;
                if (std.mem.eql(u8, class, "ACHARE") and tile57.mvt.valueOf(f.properties, "vg_over") != null) lower[far] += 1;
            };
            hidden += lower[0] + lower[1];
            if (lower[0] > 0) try testing.expect(upper[0] > 0);
            if (lower[1] > 0) try testing.expect(upper[0] + upper[1] > 0);
        }
        try testing.expectEqual(c.hides, hidden > 0);
    }
}

const SignTile = struct {
    /// The places of the restricted zone in the tile of a view, in the world from 0 to 1.
    fn of(a: std.mem.Allocator, src: *tile57.compose.ComposeSource, lon: f64, lat: f64, zoom: f64, turn: f64, settings: *const tile57.render.resolve.Settings, clear: ?[3]f64) ![]const [2]f64 {
        const bytes = try tile57.compose.signTile(src, lon, lat, zoom, turn, 400, 300, settings, clear) orelse return &.{};
        defer tile57.freeBytes(bytes);
        var out = std.ArrayList([2]f64).empty;
        for (try tile57.mlt.decode(a, bytes)) |layer| {
            try testing.expectEqual(1 << 30, layer.extent);
            for (layer.features) |f| {
                const class = tile57.mvt.valueOf(f.properties, "class") orelse continue;
                if (!std.mem.eql(u8, layer.name, "point_symbols") or !std.mem.eql(u8, class.string, "RESARE")) continue;
                const p = f.parts[0][0];
                try out.append(a, .{ @as(f64, @floatFromInt(p.x)) / (1 << 30), @as(f64, @floatFromInt(p.y)) / (1 << 30) });
            }
        }
        return out.items;
    }
};

test "each part of an area beside a finer chart keeps its sign and its name" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = testIo();
    // The coast chart goes from 10.00 to 10.02 east. The harbor chart covers it
    // from 10.01 to 10.015, and has none of the areas.
    const Area = struct { class: []const u8, key: []const u8, value: []const u8, w: f64, e: f64, s: f64 };
    const areas = [_]Area{
        // The middle is covered, and a part on each side is seen.
        .{ .class = "RESARE", .key = "RESTRN", .value = "1", .w = 10.0065, .e = 10.02, .s = 50.002 },
        .{ .class = "SEAARE", .key = "OBJNAM", .value = "Long Reach", .w = 10.0065, .e = 10.02, .s = 50.005 },
        // The middle is seen: it stays where it is.
        .{ .class = "ACHARE", .key = "OBJNAM", .value = "West", .w = 10.001, .e = 10.004, .s = 50.007 },
        // Only 14 m are seen on each side, less than 1 mm on the paper chart.
        .{ .class = "MIPARE", .key = "OBJNAM", .value = "Strip", .w = 10.0098, .e = 10.0152, .s = 50.008 },
        // The middle is seen, but the east is covered. The sign goes to the middle of the
        // west, as an offset sign at its old place could lie on the harbor chart. A small
        // area in it has the same middle and is not cut, so its sign stays there.
        .{ .class = "CTNARE", .key = "INFORM", .value = "Care", .w = 10.0025, .e = 10.0145, .s = 50.0002 },
        // The area goes on past the chart (M_COVR). Its middle is on the ground with no data.
        .{ .class = "DMPGRD", .key = "INFORM", .value = "Past", .w = 10.0175, .e = 10.06, .s = 50.0055 },
        // A contour along the areas: its number is in the middle, 0.001 over .s.
        .{ .class = "DEPCNT", .key = "VALDCO", .value = "5", .w = 10.0005, .e = 10.0198, .s = 50.0035 },
    };
    var charts: [2]*tile57.Chart = undefined;
    var archives: [2]tile57.compose.ChartArchive = undefined;
    for ([_]i32{ 50_000, 12_000 }, [_]f64{ 10, 10.01 }, [_]f64{ 10.02, 10.015 }, 0..) |cscl, west, east, i| {
        const name = if (i == 0) "COAST1.000" else "HARBR1.000";
        var b = try tile57.enc.Builder.init(a, .{ .dsnm = name, .isdt = "20261221", .params = .{ .cscl = cscl } });
        defer b.deinit();
        const box = struct {
            fn box(w: f64, s: f64, e: f64, n: f64) [5]tile57.enc.Point {
                return .{ .{ .lon = w, .lat = s }, .{ .lon = w, .lat = n }, .{ .lon = e, .lat = n }, .{ .lon = e, .lat = s }, .{ .lon = w, .lat = s } };
            }
        }.box;
        _ = try b.area(try b.objectCode("M_COVR"), &.{&box(west, 50, east, 50.01)}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
        _ = try b.area(try b.objectCode("DEPARE"), &.{&box(west, 50, east, 50.01)}, &.{
            .{ .code = try b.attributeCode("DRVAL1"), .value = "5" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "10" },
        });
        if (i == 0) for (areas) |ar| {
            if (std.mem.eql(u8, ar.class, "DEPCNT")) {
                _ = try b.line(try b.objectCode(ar.class), &.{ .{ .lon = ar.w, .lat = ar.s + 0.001 }, .{ .lon = ar.e, .lat = ar.s + 0.001 } }, &.{.{ .code = try b.attributeCode(ar.key), .value = ar.value }});
                continue;
            }
            if (std.mem.eql(u8, ar.class, "CTNARE"))
                _ = try b.area(try b.objectCode(ar.class), &.{&box(10.008, ar.s, 10.009, ar.s + 0.002)}, &.{.{ .code = try b.attributeCode(ar.key), .value = ar.value }});
            _ = try b.area(try b.objectCode(ar.class), &.{&box(ar.w, ar.s, ar.e, ar.s + 0.002)}, &.{.{ .code = try b.attributeCode(ar.key), .value = ar.value }});
        };
        const bytes = try b.write(arena, null);
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const path = try std.fs.path.join(arena, &.{ try tmpPath(arena, &tmp), name });
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });
        const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
        defer tile57.freeBytes(pm);
        charts[i] = try tile57.Chart.openBytes(try arena.dupe(u8, pm), .pmtiles, null);
        archives[i] = .{ .reader = charts[i].pmtilesReader().?, .cov = charts[i].decodedCoverage().? };
    }
    defer for (charts) |c| c.deinit();
    const src = (try tile57.compose.ComposeSource.open(a, &archives, null)) orelse return error.NoCoverage;
    defer src.deinit();

    // Each point of a class in the tiles of the two charts, in degrees.
    const tile = tile57.tile;
    var offset_signs: usize = 0;
    var fits: usize = 0;
    for ([_]u8{ 10, 14, 16 }) |z| {
        // At zoom 10 the harbor chart does not show, so the middle is not covered.
        const covered = z > 10;
        const wants: [areas.len][]const f64 = if (covered)
            .{ &.{ 10.00825, 10.0175 }, &.{ 10.00825, 10.0175 }, &.{10.0025}, &.{}, &.{ 10.00625, 10.0085 }, &.{10.01875}, &.{ 10.00316, 10.01714 } }
        else
            .{ &.{10.01325}, &.{10.01325}, &.{10.0025}, &.{10.0125}, &.{10.0085}, &.{10.01875}, &.{10.01015} };
        var seen: [areas.len][2]u32 = @splat(.{ 0, 0 });
        const nw = tile.lonLatToWorld(10, 50.01);
        const se = tile.lonLatToWorld(10.02, 50);
        const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));
        var ty: u32 = @intFromFloat(nw[1] * n);
        while (ty <= @as(u32, @intFromFloat(se[1] * n))) : (ty += 1) {
            var tx: u32 = @intFromFloat(nw[0] * n);
            while (tx <= @as(u32, @intFromFloat(se[0] * n))) : (tx += 1) {
                const res = try src.tile(arena, z, tx, ty);
                const raw = res.tile orelse continue;
                for (try tile57.mlt.decode(arena, raw)) |layer| for (layer.features) |f| {
                    if (f.geom_type != .point) continue;
                    const class = for (f.properties) |p| {
                        if (std.mem.eql(u8, p.key, "class")) break p.value.string;
                    } else continue;
                    for (areas, wants, &seen) |ar, want, *count| {
                        if (!std.mem.eql(u8, ar.class, class)) continue;
                        const at = tile.tileToLonLat(@floatFromInt(f.parts[0][0].x), @floatFromInt(f.parts[0][0].y), z, tx, ty, tile.EXTENT);
                        errdefer std.debug.print("{s} at zoom {d}: {d:.5}, {d:.5}\n", .{ class, z, at[0], at[1] });
                        try testing.expectApproxEqAbs(ar.s + 0.001, at[1], 0.0002);
                        const part = for (want, 0..) |lon, k| {
                            if (@abs(lon - at[0]) < 0.0002) break k;
                        } else return error.SignOutsideOfAPart;
                        // An offset sign shows from the scale where it lies in its part, and
                        // not from the one for the whole area.
                        if (std.mem.eql(u8, class, "RESARE") or (covered and std.mem.eql(u8, class, "CTNARE"))) for (f.properties) |p| {
                            if (!std.mem.eql(u8, p.key, "symbol_name")) continue;
                            const edges: [2]f64 = if (!covered) .{ ar.w, ar.e } else if (part == 0) .{ ar.w, 10.01 } else if (std.mem.eql(u8, class, "CTNARE")) .{ 10.008, 10.009 } else .{ 10.015, ar.e };
                            const P = tile57.formats.s57.LonLat;
                            const ring = [_]P{ P.init(edges[0], ar.s), P.init(edges[1], ar.s), P.init(edges[1], ar.s + 0.002), P.init(edges[0], ar.s + 0.002) };
                            if (!tile57.coverage.sign_fit.isOffset(p.value.string)) continue;
                            const fit = tile57.coverage.sign_fit.fitOf(&.{&ring}, P.init(want[part], ar.s + 0.001), p.value.string, 0, false);
                            offset_signs += 1;
                            for (f.properties) |q| {
                                const is = if (std.mem.eql(u8, q.key, "fit_scale")) fit.north_up else if (std.mem.eql(u8, q.key, "fit_scale_turned")) fit.turned else continue;
                                try testing.expectApproxEqRel(@as(f64, @floatFromInt(is.?)), @as(f64, @floatFromInt(q.value.int)), 0.01);
                                fits += 1;
                            }
                        };
                        count[part] += 1;
                    }
                };
            }
        }
        // Zoom 10 may hide a sign or a text of its own, so the count is for the others.
        if (covered) for (areas, wants, seen) |ar, want, count| {
            errdefer std.debug.print("{s} at zoom {d}: {any} signs\n", .{ ar.class, z, count });
            for (0..want.len) |k| try testing.expect(count[k] > 0);
        };
        // One name for each part, and not one for each tile.
        if (z == 14) for ([_]usize{ 1, areas.len - 1 }) |k| try testing.expectEqual([2]u32{ 1, 1 }, seen[k]);
    }
    try testing.expect(offset_signs > 0);
    try testing.expectEqual(2 * offset_signs, fits);

    // Alone the coast chart has the sign of the area that goes on past it on its own ground.
    const own = tile.lonLatToWorld(10.01875, 50.0065);
    const own_tile = [2]u32{ @intFromFloat(own[0] * (1 << 12)), @intFromFloat(own[1] * (1 << 12)) };
    var on_ground: usize = 0;
    for (try tile57.mlt.decode(arena, (try charts[0].pmtilesReader().?.getTile(arena, 12, own_tile[0], own_tile[1])).?)) |layer| for (layer.features) |f| {
        const class = tile57.mvt.valueOf(f.properties, "class") orelse continue;
        if (f.geom_type != .point or !std.mem.eql(u8, class.string, "DMPGRD")) continue;
        const at = tile.tileToLonLat(@floatFromInt(f.parts[0][0].x), @floatFromInt(f.parts[0][0].y), 12, own_tile[0], own_tile[1], tile.EXTENT);
        try testing.expectApproxEqAbs(10.01875, at[0], 0.0001);
        on_ground += 1;
    };
    try testing.expect(on_ground > 0);

    // A view of a part of the zone, with no sign of the tiles in it. The parts that
    // are seen go to 10.01, and from 10.015. In the coast chart alone all is seen.
    const settings = tile57.render.resolve.Settings{ .display_other = true };
    const cb = V.CSurface{ .ctx = null, .fill_area = Recorder.fill, .stroke_line = Recorder.stroke, .draw_symbol = Recorder.outline, .draw_text = Recorder.glyphs, .draw_sprite = Recorder.sprite, .draw_pattern = Recorder.pattern, .draw_text_str = Recorder.string };
    for ([_]struct { lon: f64, zoom: f64 = 18.5, turn: f64 = 0, quilt: ?[2]f64, alone: usize = 1 }{
        .{ .lon = 10.0068, .quilt = .{ 10.0065, 10.01 } },
        .{ .lon = 10.0068, .turn = 0.8, .quilt = .{ 10.0065, 10.01 } },
        // Larger than the deepest tile.
        .{ .lon = 10.0068, .zoom = 20, .quilt = .{ 10.0065, 10.01 } },
        // The edge of the finer chart goes through the view.
        .{ .lon = 10.0099, .quilt = .{ 10.0065, 10.01 } },
        .{ .lon = 10.0154, .quilt = .{ 10.015, 10.02 } },
        // The finer chart, with no zone.
        .{ .lon = 10.0125, .quilt = null },
        .{ .lon = 10.004, .quilt = null, .alone = 0 },
    }) |c| {
        errdefer std.debug.print("the view at {d}, zoom {d}\n", .{ c.lon, c.zoom });
        const lat = 50.0026;
        const center = tile.lonLatToWorld(c.lon, lat);
        for ([_]bool{ true, false }) |quilt| {
            var rec = Recorder{ .a = arena };
            var with = cb;
            with.ctx = &rec;
            if (quilt) try tile57.compose.renderSurfaceView(src, c.lon, lat, c.zoom, c.turn, 400, 300, .day, &settings, &with) else try charts[0].renderSurfaceView(c.lon, lat, c.zoom, c.turn, 400, 300, .day, &settings, &with);
            // The same signs as a tile, for a map that draws the tiles by itself.
            const signs = if (quilt) try SignTile.of(arena, src, c.lon, lat, c.zoom, c.turn, &settings, null) else &.{};
            if (c.quilt == null) try testing.expectEqual(0, signs.len);
            var n: usize = 0;
            for (rec.list.items) |d| {
                // A mark of the border is no sign of the area.
                if (d.kind != .symbol or !std.mem.eql(u8, d.class, "RESARE") or std.mem.startsWith(u8, d.name, "EM")) continue;
                const x = (d.at[0] - center[0]) * 256 * @exp2(c.zoom);
                const y = (d.at[1] - center[1]) * 256 * @exp2(c.zoom);
                if (@abs(x * @cos(c.turn) - y * @sin(c.turn)) > 200 or @abs(x * @sin(c.turn) + y * @cos(c.turn)) > 150) continue;
                n += 1;
                const lon = d.at[0] * 360 - 180;
                const in: [2]f64 = if (quilt) c.quilt orelse .{ 0, 0 } else .{ 10.0065, 10.02 };
                try testing.expect(lon >= in[0] and lon <= in[1]);
                if (quilt) {
                    for (signs) |p| {
                        if (@abs(p[0] - d.at[0]) < 1e-8 and @abs(p[1] - d.at[1]) < 1e-8) break;
                    } else return error.NoSignInTheTile;
                }
                // The scene for a graphics card has it too, at the same place.
                if (c.turn != 0) continue;
                const s = if (quilt) try tile57.compose.renderGpuScene(src, c.lon, lat, c.zoom, 400, 300, .day, &settings, 1) else try charts[0].renderGpuScene(c.lon, lat, c.zoom, 400, 300, .day, &settings, 1);
                defer s.deinit();
                for (s.scene.quads) |q| {
                    if (@abs(q.x - d.at[0]) < 2e-7 and @abs(q.y - d.at[1]) < 2e-7) break;
                } else return error.NoSignInTheScene;
            }
            try testing.expectEqual(if (quilt) @intFromBool(c.quilt != null) else c.alone, n);
            // The own ship comes to the sign, and the sign goes 20 mm away.
            for (signs) |old| {
                const ship = [3]f64{ old[0] * 360 - 180, 90 - 360.0 / std.math.pi * std.math.atan(@exp((old[1] - 0.5) * 2 * std.math.pi)), 20 };
                for (try SignTile.of(arena, src, c.lon, lat, c.zoom, c.turn, &settings, ship)) |p| {
                    // The middle of a sign is up to 68 px from its pivot.
                    try testing.expect(std.math.hypot(p[0] - old[0], p[1] - old[1]) * 256 * @exp2(c.zoom) > 20 * tile57.coverage.sign_fit.PX_PER_MM - 69);
                    try testing.expect(p[0] != old[0] or p[1] != old[1]);
                }
            }
        }
    }
}

test "a danger shows down to its SCAMIN, and not farther" {
    const a = testing.allocator;
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "US3TEST1.000", .params = .{ .cscl = 200_000 } });
    defer b.deinit();
    const Mark = struct { class: []const u8, at: tile57.enc.Point };
    const marks = [_]Mark{
        .{ .class = "OBSTRN", .at = .{ .lon = -75.4, .lat = 39.2 } },
        .{ .class = "UWTROC", .at = .{ .lon = -75.6, .lat = 39.2 } },
        .{ .class = "WRECKS", .at = .{ .lon = -75.8, .lat = 39.2 } },
    };
    // Dangers in shallow water, so their SCAMIN counts (UDWHAZ05).
    for (marks) |m| _ = try b.point(try b.objectCode(m.class), m.at, &.{
        .{ .code = try b.attributeCode("SCAMIN"), .value = "259999" },
        .{ .code = try b.attributeCode("VALSOU"), .value = "2" },
        .{ .code = try b.attributeCode("WATLEV"), .value = "3" },
    });
    const box = [_]tile57.enc.Point{
        .{ .lon = -76, .lat = 39 },   .{ .lon = -75, .lat = 39 }, .{ .lon = -75, .lat = 39.5 },
        .{ .lon = -76, .lat = 39.5 }, .{ .lon = -76, .lat = 39 },
    };
    _ = try b.area(try b.objectCode("M_COVR"), &.{&box}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&box}, &.{
        .{ .code = try b.attributeCode("DRVAL1"), .value = "5" },
        .{ .code = try b.attributeCode("DRVAL2"), .value = "9" },
    });
    const bytes = try b.write(a, null);
    defer a.free(bytes);
    const baked = try bakedChart("US3TEST1.000", bytes);
    defer baked.deinit();

    // Dangers with the SCAMIN of their producer. A bake before number 11 raised it to the
    // first zoom of the band, about 1:450,000 here.
    const settings = tile57.render.resolve.Settings{};
    for ([_]struct { f64, bool }{ .{ 200_000, true }, .{ 259_000, true }, .{ 262_000, false }, .{ 440_000, false } }) |c| {
        for (marks) |m| try expectAt(baked.chart, m.class, m.at.lon, m.at.lat, c[0], &settings, c[1]);
    }
}

test "each danger of the sample chart shows at the scale of the chart" {
    const a = testing.allocator;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testIo(), sample, a, .unlimited);
    defer a.free(bytes);
    var cell = try tile57.formats.s57.parseCell(a, bytes);
    defer cell.deinit();
    const baked = try bakedChart("US5MD1MC.000", bytes);
    defer baked.deinit();
    var n: usize = 0;
    for (cell.features) |f| {
        const class = switch (f.objl) {
            86 => "OBSTRN",
            153 => "UWTROC",
            159 => "WRECKS",
            else => continue,
        };
        if (f.prim != 1) continue;
        const at = cell.pointGeometry(f) orelse return error.NoPlace;
        try expectAt(baked.chart, class, at.lon(), at.lat(), 12_000, &.{}, true);
        n += 1;
    }
    try testing.expectEqual(50, n);
}

/// An open archive with its bytes, which the chart reads from.
const Baked = struct {
    pm: []u8,
    chart: *tile57.Chart,
    fn deinit(self: Baked) void {
        self.chart.deinit();
        tile57.freeBytes(self.pm);
    }
};

/// The chart of `bytes`, baked and opened as an archive.
fn bakedChart(name: []const u8, bytes: []const u8) !Baked {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(arena.allocator(), &.{ try tmpPath(arena.allocator(), &tmp), name });
    try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = path, .data = bytes });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    errdefer tile57.freeBytes(pm);
    return .{ .pm = pm, .chart = try tile57.Chart.openBytes(pm, .pmtiles, null) };
}

fn expectAt(chart: *tile57.Chart, class: []const u8, lon: f64, lat: f64, denom: f64, m: *const tile57.render.resolve.Settings, shows: bool) !void {
    errdefer std.debug.print("{s} at {d}, {d}, 1:{d}\n", .{ class, lon, lat, denom });
    // QueryClasses keeps 8 objects, and a harbor has more at one point.
    const Find = struct {
        class: []const u8,
        found: bool = false,
        fn onFeature(ctx: ?*anyopaque, cls: [*]const u8, cls_len: usize, _: [*]const u8, _: usize, _: [*]const u8, _: usize) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            if (std.mem.eql(u8, cls[0..cls_len], self.class)) self.found = true;
        }
    };
    var find = Find{ .class = class };
    const cb: tile57.render.query.QueryCb = .{ .ctx = &find, .feature = &Find.onFeature };
    // A view of the library has one zoom more than a map with the style.
    try chart.queryPoint(lon, lat, tile57.style.scaminDisplayZoom(denom, lat) + 1, m, &cb);
    try testing.expectEqual(shows, find.found);
}

/// A chart with one depth area, and what `add` puts into it, as an archive.
fn wayChart(a: std.mem.Allocator, arena: std.mem.Allocator, name: []const u8, cscl: i32, east: f64, depth: []const u8, add: *const fn (*tile57.enc.Builder) anyerror!void) !*tile57.Chart {
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = name, .isdt = "20261225", .params = .{ .cscl = cscl } });
    defer b.deinit();
    const sea = wayBox(10, 50, east, 50.02);
    _ = try b.area(try b.objectCode("M_COVR"), &.{&sea}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&sea}, &.{
        .{ .code = try b.attributeCode("DRVAL1"), .value = depth }, .{ .code = try b.attributeCode("DRVAL2"), .value = "50" },
    });
    try add(&b);
    const bytes = try b.write(arena, null);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(arena, &.{ try tmpPath(arena, &tmp), name });
    try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = path, .data = bytes });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    return tile57.Chart.openBytes(try arena.dupe(u8, pm), .pmtiles, null);
}

fn wayBox(w: f64, s: f64, e: f64, n: f64) [5]tile57.enc.Point {
    return .{ .{ .lon = w, .lat = s }, .{ .lon = w, .lat = n }, .{ .lon = e, .lat = n }, .{ .lon = e, .lat = s }, .{ .lon = w, .lat = s } };
}

test "what lies in the way: the best chart of each place, and what a view hides" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const Has = struct {
        fn attr(b: *tile57.enc.Builder, name: []const u8, value: []const u8) !tile57.formats.s57.Attr {
            return .{ .code = try b.attributeCode(name), .value = value };
        }
        fn fine(b: *tile57.enc.Builder) anyerror!void {
            // A rock that a view hides from 1:5,000 on, and a deep one.
            _ = try b.point(try b.objectCode("UWTROC"), .{ .lon = 10.005, .lat = 50.0101 }, &.{ try attr(b, "VALSOU", "1.5"), try attr(b, "WATLEV", "3"), try attr(b, "SCAMIN", "4999") });
            _ = try b.point(try b.objectCode("UWTROC"), .{ .lon = 10.007, .lat = 50.01 }, &.{ try attr(b, "VALSOU", "18"), try attr(b, "WATLEV", "3") });
            // A restricted area, whose fill no view shows.
            // A tower in the open sea stands on a land area that is only a point.
            _ = try b.point(try b.objectCode("LNDARE"), .{ .lon = 10.0085, .lat = 50.0095 }, &.{});
            _ = try b.area(try b.objectCode("RESARE"), &.{&wayBox(10.010, 50.005, 10.012, 50.015)}, &.{try attr(b, "RESTRN", "1")});
        }
        fn nothing(_: *tile57.enc.Builder) anyerror!void {}
        fn coarse(b: *tile57.enc.Builder) anyerror!void {
            // Shoals: one below the better chart, which does not have it, and one beside.
            for ([_]f64{ 10.015, 10.030 }) |west| _ = try b.area(try b.objectCode("DEPARE"), &.{&wayBox(west, 50.008, west + 0.002, 50.012)}, &.{ try attr(b, "DRVAL1", "0"), try attr(b, "DRVAL2", "2") });
        }
    };
    const fine = try wayChart(a, arena, "FINE001.000", 12000, 10.02, "20", &Has.fine);
    defer fine.deinit();
    const coarse = try wayChart(a, arena, "COARSE1.000", 90000, 10.04, "20", &Has.coarse);
    defer coarse.deinit();
    const archives = [_]tile57.compose.ChartArchive{
        .{ .reader = fine.pmtilesReader().?, .cov = fine.decodedCoverage().? },
        .{ .reader = coarse.pmtilesReader().?, .cov = coarse.decodedCoverage().? },
    };
    const src = (try tile57.compose.ComposeSource.open(a, &archives, null)) orelse return error.NoCoverage;
    defer src.deinit();

    const Point = tile57.render.way.Point;
    // To the east, and out of all charts. 1:90,000 is good enough for 100 m.
    var points = [_]Point{ .{ .lon = 10.001, .lat = 50.01, .port_m = 100, .starboard_m = 100 }, .{ .lon = 10.045, .lat = 50.01, .port_m = 0, .starboard_m = 0 } };
    var f = try tile57.compose.way(src, arena, &points, .{ .safety_contour = 5 });
    const Kind = tile57.render.way.Kind;
    // One degree of longitude here is 71,700 m.
    const want = [_]struct { Kind, f64, []const u8 }{ .{ .danger, 287, "UWTROC" }, .{ .land, 537, "LNDARE" }, .{ .area, 645, "RESARE" }, .{ .shoal, 2079, "DEPARE" }, .{ .no_chart, 2796, "" } };
    for (f) |x| if (f.len != want.len) std.debug.print("{t} {d:.0} {s} {s}\n", .{ x.kind, x.along, x.class, x.cell });
    try testing.expectEqual(want.len, f.len);
    for (want, f) |w, x| {
        try testing.expectEqual(w[0], x.kind);
        try testing.expectApproxEqAbs(w[1], x.along, 12);
        try testing.expectEqualStrings(w[2], x.class);
    }
    try testing.expectEqual(1.5, f[0].value);
    // The rock is 11 m to the north, so to port.
    try testing.expectApproxEqAbs(-11, f[0].beside, 1);
    try testing.expectApproxEqAbs(10.005, f[0].lon, 1e-5);

    // The same way back has the same finds in the other order, and the rock to starboard.
    points = .{ .{ .lon = 10.045, .lat = 50.01, .port_m = 100, .starboard_m = 100 }, .{ .lon = 10.001, .lat = 50.01, .port_m = 0, .starboard_m = 0 } };
    f = try tile57.compose.way(src, arena, &points, .{ .safety_contour = 5 });
    try testing.expectEqual(want.len, f.len);
    try testing.expectEqual(Kind.danger, f[want.len - 1].kind);
    try testing.expectApproxEqAbs(11, f[want.len - 1].beside, 1);

    // A way that lies wholly inside of the restricted area crosses no limit of it. The sign
    // of the area stands in its middle, 300 m from here.
    const inside = [_]Point{ .{ .lon = 10.0107, .lat = 50.0073, .port_m = 10, .starboard_m = 10 }, .{ .lon = 10.0113, .lat = 50.0073, .port_m = 0, .starboard_m = 0 } };
    const in_it = for (try tile57.compose.way(src, arena, &inside, .{ .safety_contour = 5 })) |x| {
        if (x.kind == .area) break x;
    } else return error.NoArea;
    try testing.expectEqualStrings("RESARE", in_it.class);

    // In a strip of 10 m the coarse chart says nothing about the place of a shoal.
    points[0].port_m = 10;
    f = try tile57.compose.way(src, arena, &points, .{ .safety_contour = 5 });
    const has = for (f) |x| {
        if (x.kind == .coarse) break x;
    } else return error.NoCoarse;
    try testing.expectEqual(90000, has.value);

    // Water that begins at the contour is not less deep than it. A tile has 32 bits.
    for ([_][]const u8{ "1.8", "3.6", "10.9" }) |depth| {
        const edge = try wayChart(a, arena, "EDGE001.000", 12000, 10.02, depth, &Has.nothing);
        defer edge.deinit();
        const alone = (try tile57.compose.ComposeSource.open(a, &.{.{ .reader = edge.pmtilesReader().?, .cov = edge.decodedCoverage().? }}, null)) orelse return error.NoCoverage;
        defer alone.deinit();
        const line = [_]Point{ .{ .lon = 10.001, .lat = 50.01, .port_m = 50, .starboard_m = 50 }, .{ .lon = 10.019, .lat = 50.01, .port_m = 0, .starboard_m = 0 } };
        const contour = try std.fmt.parseFloat(f64, depth);
        try testing.expectEqual(0, (try tile57.compose.way(alone, arena, &line, .{ .safety_contour = contour })).len);
        const shallow = try tile57.compose.way(alone, arena, &line, .{ .safety_contour = contour + 0.1 });
        try testing.expectEqual(1, shallow.len);
        try testing.expectEqual(contour, shallow[0].value);
    }
    try testing.expectError(error.InvalidView, tile57.compose.way(src, arena, points[0..1], .{ .safety_contour = 5 }));
    try testing.expectError(error.InvalidView, tile57.compose.way(src, arena, &points, .{ .safety_contour = std.math.nan(f64) }));
}

test "a pick closer to a pole than the tiles go finds nothing" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "POLE001.000", .isdt = "20261225", .params = .{ .cscl = 90000 } });
    defer b.deinit();
    const sea = wayBox(10, 84.9, 11, 86);
    _ = try b.area(try b.objectCode("M_COVR"), &.{&sea}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&sea}, &.{ .{ .code = try b.attributeCode("DRVAL1"), .value = "5" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "10" } });
    const bytes = try b.write(arena, null);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(arena, &.{ try tmpPath(arena, &tmp), "POLE001.000" });
    try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = path, .data = bytes });
    const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(pm);
    const chart = try tile57.Chart.openBytes(try arena.dupe(u8, pm), .pmtiles, null);
    defer chart.deinit();
    const cb = tile57.render.query.QueryCb{ .ctx = null, .feature = &QueryClasses.onFeature };
    for ([_]f64{ 85.04, 85.06, 85.5, -85.5 }, [_]bool{ true, false, false, false }) |lat, there| {
        errdefer std.debug.print("latitude {d}\n", .{lat});
        QueryClasses.n = 0;
        try chart.queryPoint(10.5, lat, 12, null, &cb);
        try testing.expectEqual(there, QueryClasses.has("DEPARE"));
    }
}

test "a danger smaller than two pixels stays in the tiles far out" {
    const a = testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "US5TEST1.000", .params = .{ .cscl = 12_000 } });
    defer b.deinit();
    const box = [_]tile57.enc.Point{
        .{ .lon = 10, .lat = 50 },   .{ .lon = 10.1, .lat = 50 }, .{ .lon = 10.1, .lat = 50.1 },
        .{ .lon = 10, .lat = 50.1 }, .{ .lon = 10, .lat = 50 },
    };
    _ = try b.area(try b.objectCode("M_COVR"), &.{&box}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&box}, &.{
        .{ .code = try b.attributeCode("DRVAL1"), .value = "5" },
        .{ .code = try b.attributeCode("DRVAL2"), .value = "9" },
    });
    // An obstruction and a wreck of 40 m, and an obstruction of 2 km that is 10 m wide.
    const Mark = struct { class: []const u8, w: f64, h: f64, lat: f64 };
    for ([_]Mark{
        .{ .class = "OBSTRN", .w = 0.0005, .h = 0.0004, .lat = 50.02 },
        .{ .class = "WRECKS", .w = 0.0005, .h = 0.0004, .lat = 50.05 },
        .{ .class = "OBSTRN", .w = 0.0300, .h = 0.0001, .lat = 50.08 },
    }) |m| _ = try b.area(try b.objectCode(m.class), &.{&.{
        .{ .lon = 10.05, .lat = m.lat },             .{ .lon = 10.05 + m.w, .lat = m.lat },
        .{ .lon = 10.05 + m.w, .lat = m.lat + m.h }, .{ .lon = 10.05, .lat = m.lat + m.h },
        .{ .lon = 10.05, .lat = m.lat },
    }}, &.{
        .{ .code = try b.attributeCode("VALSOU"), .value = "2" },
        .{ .code = try b.attributeCode("WATLEV"), .value = "3" },
    });
    // A boom of 40 m: a line of two points.
    _ = try b.line(try b.objectCode("OBSTRN"), &.{ .{ .lon = 10.05, .lat = 50.03 }, .{ .lon = 10.0505, .lat = 50.0302 } }, &.{
        .{ .code = try b.attributeCode("CATOBS"), .value = "10" },
        .{ .code = try b.attributeCode("WATLEV"), .value = "7" },
    });
    const bytes = try b.write(a, null);
    defer a.free(bytes);
    const baked = try bakedChart("US5TEST1.000", bytes);
    defer baked.deinit();

    for (0..14) |z| {
        errdefer std.debug.print("zoom {d}\n", .{z});
        const n: f64 = @floatFromInt(@as(u32, 1) << @intCast(z));
        // `h` is 1 for the line, which has a length and no width.
        for ([_]Mark{
            .{ .class = "OBSTRN", .w = 0, .h = 1, .lat = 50.0301 },
            .{ .class = "OBSTRN", .w = 0, .h = 0, .lat = 50.0202 },
            .{ .class = "WRECKS", .w = 0, .h = 0, .lat = 50.0502 },
            .{ .class = "OBSTRN", .w = 0, .h = 0, .lat = 50.08005 },
        }) |m| {
            errdefer std.debug.print("{s} at {d}\n", .{ m.class, m.lat });
            const at = tile57.tile.lonLatToWorld(10.05025, m.lat);
            const x: u32 = @intFromFloat(at[0] * n);
            const y: u32 = @intFromFloat(at[1] * n);
            const here = tile57.tile.project(10.05025, m.lat, @intCast(z), x, y, tile57.tile.EXTENT);
            const raw = (try baked.chart.pmtilesReader().?.getTile(arena, @intCast(z), x, y)) orelse return error.NoTile;
            var areas: usize = 0;
            for (try tile57.mlt.decode(arena, raw)) |layer| for (layer.features) |f| {
                const class = (tile57.mvt.valueOf(f.properties, "class") orelse continue).string;
                if (f.geom_type == .point or !std.mem.eql(u8, class, m.class)) continue;
                // A wreck has only a line. Within one pixel of its place, and at least two pixels wide.
                var lo = f.parts[0][0];
                var hi = lo;
                for (f.parts[0]) |p| {
                    lo = .{ .x = @min(lo.x, p.x), .y = @min(lo.y, p.y) };
                    hi = .{ .x = @max(hi.x, p.x), .y = @max(hi.y, p.y) };
                }
                const size = if (m.h == 1) @max(hi.x - lo.x, hi.y - lo.y) else @min(hi.x - lo.x, hi.y - lo.y);
                if (size >= @as(i32, if (z < 13) 16 else 1) and here.x >= lo.x - 8 and here.x <= hi.x + 8 and here.y >= lo.y - 8 and here.y <= hi.y + 8) areas += 1;
            };
            try testing.expect(areas > 0);
        }
    }
}
