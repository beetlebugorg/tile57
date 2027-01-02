//! Each way to open a chart, through the public Zig API: a file, a folder, a
//! zip, bytes, and the bake. Each one gives the same updates, and each one says
//! which updates it did not use. A chart with no features is an error in each.

const std = @import("std");
const tile57 = @import("tile57");
const zipsrc = @import("zipsrc"); // the test archive writer
const testing = std.testing;
const tc = tile57.formats.s101.testchart;
const Chart = tile57.Chart;
const Report = tile57.source.Report;

fn testIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

/// A folder with one chart, in one of the two formats.
const Folder = struct {
    arena: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    native: bool,

    fn init(native: bool) Folder {
        return .{ .arena = .init(testing.allocator), .tmp = testing.tmpDir(.{}), .native = native };
    }
    fn deinit(f: *Folder) void {
        f.tmp.cleanup();
        f.arena.deinit();
    }
    fn path(f: *Folder, name: []const u8) ![]const u8 {
        return std.fs.path.join(f.arena.allocator(), &.{ ".zig-cache", "tmp", &f.tmp.sub_path, name });
    }
    fn base(f: *Folder) ![]const u8 {
        const a = f.arena.allocator();
        return if (f.native) tc.s101Base(a, .{ .edition = "2.0" }) else tc.s57Base(a, .{}, true);
    }
    fn update(f: *Folder, n: u32) ![]const u8 {
        const a = f.arena.allocator();
        return if (f.native) tc.s101Update(a, .{ .update = n }, .adds) else tc.s57Update(a, .{ .update = n }, .adds);
    }
    /// Writes TS5TEST1.000 and the updates `numbers` into the folder `dir`.
    fn write(f: *Folder, dir: []const u8, numbers: []const u32) !void {
        const io = testIo();
        const a = f.arena.allocator();
        try f.tmp.dir.createDirPath(io, dir);
        try tc.write(io, f.tmp.dir, &.{.{ .name = try std.fs.path.join(a, &.{ dir, "TS5TEST1.000" }), .data = try f.base() }});
        for (numbers) |n| try tc.write(io, f.tmp.dir, &.{.{
            .name = try std.fmt.allocPrint(a, "{s}/TS5TEST1.{d:0>3}", .{ dir, n }),
            .data = try f.update(n),
        }});
    }
};

/// The features under the obstruction of update `n`, by class.
var picked: [16][32]u8 = undefined;
var picked_n: usize = 0;
fn onPick(_: ?*anyopaque, cls: [*]const u8, len: usize, _: [*]const u8, _: usize, _: [*]const u8, _: usize) callconv(.c) void {
    if (picked_n == picked.len or len > 32) return;
    @memset(&picked[picked_n], 0);
    @memcpy(picked[picked_n][0..len], cls[0..len]);
    picked_n += 1;
}
fn hasObstruction(c: *Chart, n: u32) !bool {
    picked_n = 0;
    const at = tc.obstruction(n);
    const cb: tile57.render.query.QueryCb = .{ .ctx = null, .feature = &onPick };
    try c.queryPoint(at.lon, at.lat, 15, null, &cb);
    for (picked[0..picked_n]) |s| {
        const name = std.mem.sliceTo(&s, 0);
        if (std.mem.eql(u8, name, "OBSTRN") or std.mem.eql(u8, name, "Obstruction")) return true;
    }
    return false;
}

/// The report of the one chart that `c` has.
fn one(a: std.mem.Allocator, c: *Chart) !Report {
    const r = try c.report(a);
    try testing.expectEqual(@as(usize, 1), r.charts.len);
    try testing.expectEqual(@as(usize, 0), r.lost.len);
    const s = r.charts[0].source orelse return error.NoReport;
    try testing.expectEqual(s.complete(), r.complete());
    return s;
}

fn count(text: []const u8, what: []const u8) usize {
    return std.mem.count(u8, text, what);
}

fn png(c: *Chart) ![]u8 {
    const settings: tile57.Mariner = .{ .display_other = true };
    return c.renderView(-76.45, 38.95, 14, 256, 256, .day, &settings, .png, null);
}

test "each open of a chart file applies the updates beside it" {
    const io = testIo();
    for ([_]bool{ false, true }) |native| {
        var f = Folder.init(native);
        defer f.deinit();
        const a = f.arena.allocator();
        try f.write("in", &.{ 1, 2 });
        const path = try f.path("in/TS5TEST1.000");

        const file = try Chart.openFile(io, path, null);
        defer file.deinit();
        const archive = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
        defer tile57.freeBytes(archive);
        const baked = try Chart.openBytes(archive, .auto, null);
        defer baked.deinit();
        try testing.expectEqual(tile57.Format.pmtiles, baked.format());

        try zipsrc.writeTestZip(a, io, try f.path("t.zip"), &.{
            .{ .name = "ENC_ROOT/TS5TEST1.000", .data = try f.base(), .deflate = true },
            .{ .name = "ENC_ROOT/TS5TEST1.001", .data = try f.update(1), .deflate = true },
            .{ .name = "ENC_ROOT/TS5TEST1.002", .data = try f.update(2), .deflate = true },
        });
        try testing.expectEqual(@as(usize, 1), try tile57.bake.zip(io, try f.path("t.zip"), try f.path("z"), null, 1, null, null, null));
        const zipped = try Chart.openFile(io, try f.path("z/TS5TEST1/TS5TEST1.pmtiles"), null);
        defer zipped.deinit();

        for ([_]*Chart{ file, baked, zipped }) |c| {
            try testing.expect(try hasObstruction(c, 1));
            try testing.expect(try hasObstruction(c, 2));
            const r = try one(a, c);
            try testing.expect(r.complete());
            try testing.expectEqual(@as(u32, 2), r.update);
            try testing.expectEqual(@as(tile57.source.Standard, if (native) .s101 else .s57), r.standard);
        }

        // A picture has the updates: it is another one than that of the base.
        const alone = try Chart.openBytes(try f.base(), .auto, null);
        defer alone.deinit();
        try testing.expect(!try hasObstruction(alone, 1));
        const with = try png(file);
        defer tile57.freeBytes(with);
        const without = try png(alone);
        defer tile57.freeBytes(without);
        try testing.expect(!std.mem.eql(u8, with, without));
        const r = try one(a, alone);
        try testing.expect(!r.looked and !r.complete());

        // The raw readers.
        const set = try Chart.openPath(path, null, false);
        defer set.deinit();
        const json = (try set.featuresJson("OBSTRN")) orelse return error.NoFeatures;
        defer tile57.freeBytes(json);
        try testing.expectEqual(@as(usize, 2), count(json, "\"type\":\"Feature\""));
        try testing.expect(count(json, "\"report\":{\"complete\":true,\"charts\":[],\"lost\":[]}") == 1);
        // The same two, each with one point and its words.
        const objects = (try set.objectsJson("OBSTRN,SOUNDG")) orelse return error.NoFeatures;
        defer tile57.freeBytes(objects);
        try testing.expectEqual(@as(usize, 2), count(objects, "\"type\":\"Point\""));
        try testing.expectEqual(@as(usize, 2), count(objects, "\"class\":\"OBSTRN\",\"title\":\"Obstruction\""));
        try testing.expectEqual(null, try set.objectsJson("WRECKS"));
        // A complete chart with no feature of the class gives nothing.
        try testing.expectEqual(null, try set.featuresJson("WRECKS"));
        const meta = (try set.chartsJson()) orelse return error.NoCharts;
        defer tile57.freeBytes(meta);
        try testing.expect(count(meta, "\"update\":\"2\"") == 1);
        try testing.expect((try one(a, set)).complete());
    }
}

test "each open names the update that a gap lacks, and keeps the chart" {
    const io = testIo();
    for ([_]bool{ false, true }) |native| {
        var f = Folder.init(native);
        defer f.deinit();
        const a = f.arena.allocator();
        try f.write("in", &.{ 1, 3 });
        const path = try f.path("in/TS5TEST1.000");

        const file = try Chart.openFile(io, path, null);
        defer file.deinit();
        const archive = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
        defer tile57.freeBytes(archive);
        const baked = try Chart.openBytes(archive, .pmtiles, null);
        defer baked.deinit();
        const set = try Chart.openPath(path, null, false);
        defer set.deinit();
        const folder = try Chart.openPath(try f.path("in"), null, false);
        defer folder.deinit();
        const bytes = try Chart.openCharts(&.{.{ .base = try f.base(), .updates = &.{ try f.update(1), try f.update(3) } }}, null, false);
        defer bytes.deinit();

        for ([_]*Chart{ file, baked, set, folder, bytes }, 0..) |c, i| {
            const r = try one(a, c);
            try testing.expect(!r.complete());
            try testing.expectEqual(@as(u32, 1), r.update);
            try testing.expectEqual(@as(usize, 2), r.unused.len);
            try testing.expectEqual(tile57.source.Reason.missing, r.unused[0].reason);
            try testing.expectEqual(@as(u32, 2), r.unused[0].number);
            try testing.expectEqual(tile57.source.Reason.gap, r.unused[1].reason);
            if (i < 4) try testing.expectEqualStrings("TS5TEST1.002", r.unused[0].file);
        }
        try testing.expect(try hasObstruction(baked, 1));
        try testing.expect(!try hasObstruction(baked, 3));

        // The chart is at update 1, and not at the last file.
        const meta = (try folder.chartsJson()) orelse return error.NoCharts;
        defer tile57.freeBytes(meta);
        try testing.expect(count(meta, "\"update\":\"1\"") == 1);
        const json = (try folder.featuresJson("OBSTRN")) orelse return error.NoFeatures;
        defer tile57.freeBytes(json);
        try testing.expectEqual(@as(usize, 1), count(json, "\"type\":\"Feature\""));
        try testing.expect(count(json, "\"report\":{\"complete\":false,\"charts\":[{\"file\":\"TS5TEST1.000\"") == 1);
    }
}

test "a chart with no features fails in each open, and a file that is no chart too" {
    const io = testIo();
    var f = Folder.init(false);
    defer f.deinit();
    const a = f.arena.allocator();
    const empty = try tc.s57Empty(a, .{});
    const page = "<html><body>404 not found, and more text than a leader</body></html>";
    const base = try f.base();
    try tc.write(io, f.tmp.dir, &.{
        .{ .name = "TS5EMPTY.000", .data = empty },
        .{ .name = "TS5PAGE1.000", .data = page },
        .{ .name = "TS5CUT01.000", .data = base[0 .. base.len - 20] },
        .{ .name = "TS5TEST1.001", .data = try f.update(1) },
    });
    const Case = struct { []const u8, []const u8, anyerror };
    for ([_]Case{
        .{ "TS5EMPTY.000", empty, error.NoFeatures },
        .{ "TS5PAGE1.000", page, error.BadAsciiInt },
        .{ "TS5CUT01.000", base[0 .. base.len - 20], error.BadRecordLength },
        .{ "TS5TEST1.001", try f.update(1), error.UpdateAsBase },
    }) |c| {
        errdefer std.debug.print("file: {s}\n", .{c[0]});
        const path = try f.path(c[0]);
        try testing.expectError(c[2], Chart.openFile(io, path, null));
        try testing.expectError(c[2], Chart.openPath(path, null, false));
        try testing.expectError(c[2], Chart.openBytes(c[1], .auto, null));
        try testing.expectError(c[2], Chart.openBytes(c[1], .s57, null));
        try testing.expectError(c[2], Chart.openCharts(&.{.{ .base = c[1] }}, null, false));
        try testing.expectError(c[2], tile57.bake.chartBytes(path, null));
        try testing.expect(tile57.errorText(c[2]).ptr != @errorName(c[2]).ptr);
    }
    try testing.expectError(error.FileNotFound, Chart.openPath(try f.path("none.000"), null, false));
    // A source chart where an archive must be has a reason of its own, and a page has not.
    try testing.expectError(error.SourceChart, Chart.openBytes(base, .pmtiles, null));
    try testing.expectError(error.InvalidArchive, Chart.openBytes(page, .pmtiles, null));
    try testing.expectError(error.InvalidArchive, Chart.openBytes(base[0..23], .pmtiles, null));
    // Bytes that say they are an archive fail as one.
    try testing.expectError(error.InvalidArchive, Chart.openBytes("PMTiles\x03 and no header", .auto, null));

    // A chart with its coverage only is a chart.
    const cover = try Chart.openBytes(try tc.s57Base(a, .{}, false), .auto, null);
    cover.deinit();
}

test "a set keeps its good charts, and names the ones that did not open" {
    var f = Folder.init(false);
    defer f.deinit();
    const a = f.arena.allocator();
    try f.write("set/A", &.{1});
    // The extent of this chart reads, and its features are cut off.
    const base = try f.base();
    var end: usize = 0;
    while (std.mem.indexOf(u8, base[end..][0..@min(120, base.len - end)], "FRID") == null or end == 0) {
        end += try std.fmt.parseInt(usize, base[end..][0..5], 10);
    }
    try tc.write(testIo(), f.tmp.dir, &.{
        .{ .name = "set/TS5NOFTR.000", .data = base[0..end] },
        .{ .name = "set/TS5PAGE1.000", .data = "not a chart, but a text that is long enough" },
    });
    const set = try Chart.openPath(try f.path("set"), null, false);
    defer set.deinit();
    const json = (try set.featuresJson("OBSTRN")) orelse return error.NoFeatures;
    defer tile57.freeBytes(json);
    try testing.expectEqual(@as(usize, 1), count(json, "\"type\":\"Feature\""));
    const r = try set.report(a);
    try testing.expect(!r.complete());
    try testing.expectEqual(@as(usize, 1), r.charts.len);
    try testing.expectEqual(@as(usize, 2), r.lost.len);
    try testing.expectEqual(@as(u32, 2), set.skipped_cells);
    const text = try r.json(a, true);
    try testing.expect(count(text, "{\"file\":\"TS5NOFTR.000\",\"text\":\"the chart has no feature records\"}") == 1);

    // When no chart opens, a call fails: no features is no answer.
    try tc.write(testIo(), f.tmp.dir, &.{.{ .name = "set/A/TS5TEST1.000", .data = base[0..end] }});
    const bad = try Chart.openPath(try f.path("set"), null, false);
    defer bad.deinit();
    try testing.expectError(error.NoFeatures, bad.featuresJson("OBSTRN"));
    try testing.expectError(error.NoFeatures, bad.chartsJson());
}

test "a chart that the catalogue of its folder does not list is lost, with its name" {
    const io = testIo();
    var f = Folder.init(false);
    defer f.deinit();
    const a = f.arena.allocator();
    try f.write("set/A", &.{1});
    try f.write("set/B", &.{1});
    const iso = tile57.formats.iso8211;
    var catalog = std.ArrayList(u8).empty;
    try iso.writeRecord(a, &catalog, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(a, &catalog, 'D', &.{.{ .tag = "CATD", .data = "CD1A\\TS5TEST1.000\x1f\x1f\x1fBIN0\x1f0\x1f0\x1f0" }});
    try tc.write(io, f.tmp.dir, &.{.{ .name = "set/CATALOG.031", .data = catalog.items }});
    {
        const set = try Chart.openPath(try f.path("set"), null, false);
        defer set.deinit();
        const r = try set.report(a);
        try testing.expectEqual(@as(usize, 1), r.charts.len);
        try testing.expect(r.charts[0].source.?.complete());
        try testing.expectEqual(@as(usize, 1), r.lost.len);
        try testing.expectEqual(error.NotInCatalogue, r.lost[0].err);
        try testing.expect(!r.complete());
    }
    // A catalogue that does not read lists nothing: each chart is in the set.
    try tc.write(io, f.tmp.dir, &.{.{ .name = "set/CATALOG.031", .data = "not a catalogue, but a text that is long" }});
    const set = try Chart.openPath(try f.path("set"), null, false);
    defer set.deinit();
    const r = try set.report(a);
    try testing.expectEqual(@as(usize, 2), r.charts.len);
    try testing.expect(r.complete());
}

test "bake.tree bakes a chart again for a new update, also after a gap" {
    const io = testIo();
    var f = Folder.init(false);
    defer f.deinit();
    try f.write("in/A", &.{});
    const in = try f.path("in");
    const out = try f.path("out");
    try testing.expectEqual(@as(usize, 1), try tile57.bake.tree(io, in, out, null, 1, null, null, null));
    try testing.expectEqual(@as(usize, 0), try tile57.bake.tree(io, in, out, null, 1, null, null, null));
    // Past the step of the file times.
    try std.Io.sleep(io, .fromMilliseconds(50), .awake);
    try tc.write(io, f.tmp.dir, &.{.{ .name = "in/A/TS5TEST1.002", .data = try f.update(2) }});
    try testing.expectEqual(@as(usize, 1), try tile57.bake.tree(io, in, out, null, 1, null, null, null));
    const c = try Chart.openFile(io, try f.path("out/A/TS5TEST1.pmtiles"), null);
    defer c.deinit();
    try testing.expect(!(try one(f.arena.allocator(), c)).complete());
}

test "an inventory names a prepared chart that lacks an update, until the update comes" {
    const io = testIo();
    var f = Folder.init(false);
    defer f.deinit();
    try f.write("in/A", &.{});
    const in = try f.path("in");
    const out = try f.path("out");
    // The base, then a gap before update 2, then all of them.
    for ([_]?u32{ null, 2, 1 }, [_]bool{ false, true, false }) |number, incomplete| {
        // Past the step of the file times.
        try std.Io.sleep(io, .fromMilliseconds(50), .awake);
        if (number) |n| {
            const name = if (n == 1) "in/A/TS5TEST1.001" else "in/A/TS5TEST1.002";
            try tc.write(io, f.tmp.dir, &.{.{ .name = name, .data = try f.update(n) }});
        }
        try testing.expectEqual(@as(usize, 1), try tile57.bake.tree(io, in, out, null, 1, null, null, null));
        const inv = try tile57.inventory.open(io, out);
        defer inv.deinit();
        try testing.expectEqual(@as(usize, 1), inv.rows.len);
        try testing.expectEqual(incomplete, inv.rows[0].incomplete);
        try testing.expect(!inv.rows[0].outdated);
    }
}

test "bake.tree bakes a chart again for an update that its producer packed before the last bake" {
    const io = testIo();
    var f = Folder.init(false);
    defer f.deinit();
    try f.write("in/A", &.{});
    const in = try f.path("in");
    const out = try f.path("out");
    try testing.expectEqual(@as(usize, 1), try tile57.bake.tree(io, in, out, null, 1, null, null, null));
    try std.Io.sleep(io, .fromMilliseconds(50), .awake);
    // An unzip writes the file now and gives it the time in the archive.
    const old = std.Io.Timestamp.fromNanoseconds(1_700_000_000 * std.time.ns_per_s);
    try tc.write(io, f.tmp.dir, &.{.{ .name = "in/A/TS5TEST1.001", .data = try f.update(1) }});
    {
        // Zig 0.17 sets the time of an open file on Windows, and not by its path.
        const file = try f.tmp.dir.openFile(io, "in/A/TS5TEST1.001", .{ .mode = .read_write });
        defer file.close(io);
        try file.setTimestamps(io, .{ .modify_timestamp = .{ .new = old } });
    }
    try testing.expectEqual(@as(usize, 1), try tile57.bake.tree(io, in, out, null, 1, null, null, null));
    try testing.expectEqual(@as(usize, 0), try tile57.bake.tree(io, in, out, null, 1, null, null, null));
}

test "bake.tree bakes a chart again for an update that comes in a folder of its own" {
    const io = testIo();
    var f = Folder.init(false);
    defer f.deinit();
    try f.write("in/A/2/0", &.{});
    const in = try f.path("in");
    const out = try f.path("out");
    try testing.expectEqual(@as(usize, 1), try tile57.bake.tree(io, in, out, null, 1, null, null, null));
    try std.Io.sleep(io, .fromMilliseconds(50), .awake);
    try f.tmp.dir.createDirPath(io, "in/A/2/1");
    try tc.write(io, f.tmp.dir, &.{.{ .name = "in/A/2/1/TS5TEST1.001", .data = try f.update(1) }});
    try testing.expectEqual(@as(usize, 1), try tile57.bake.tree(io, in, out, null, 1, null, null, null));
    try testing.expectEqual(@as(usize, 0), try tile57.bake.tree(io, in, out, null, 1, null, null, null));
    const c = try Chart.openFile(io, try f.path("out/A/2/0/TS5TEST1.pmtiles"), null);
    defer c.deinit();
    try testing.expectEqual(@as(u32, 1), (try one(f.arena.allocator(), c)).applied);
}

test "a folder for each edition: each one is complete, from a folder and from a zip" {
    const io = testIo();
    for ([_]bool{ false, true }) |native| {
        var f = Folder.init(native);
        defer f.deinit();
        const a = f.arena.allocator();
        try f.write("in/A/2", &.{ 1, 2, 3 });
        try f.tmp.dir.createDirPath(io, "in/A/3");
        const id: tc.Id = .{ .edition = if (native) "3.0" else "3" };
        const third = if (native) try tc.s101Base(a, id) else try tc.s57Base(a, id, true);
        const first: tc.Id = .{ .edition = "3", .update = 1 };
        try tc.write(io, f.tmp.dir, &.{
            .{ .name = "in/A/3/TS5TEST1.000", .data = third },
            .{ .name = "in/A/3/TS5TEST1.001", .data = if (native) try tc.s101Update(a, first, .adds) else try tc.s57Update(a, first, .adds) },
        });
        // Edition 2 ended with a cancellation, and edition 3 lives.
        const end: tc.Id = .{ .edition = "0", .update = 4 };
        try tc.write(io, f.tmp.dir, &.{.{ .name = "in/A/2/TS5TEST1.004", .data = if (native) try tc.s101Update(a, end, .none) else try tc.s57Update(a, end, .none) }});
        var entries: [7]zipsrc.TestFile = undefined;
        for (&entries, [_][]const u8{ "2/TS5TEST1.000", "2/TS5TEST1.001", "2/TS5TEST1.002", "2/TS5TEST1.003", "2/TS5TEST1.004", "3/TS5TEST1.000", "3/TS5TEST1.001" }) |*e, n| {
            const name = try std.fmt.allocPrint(a, "in/A/{s}", .{n});
            e.* = .{ .name = name["in/".len..], .data = try f.tmp.dir.readFileAlloc(io, name, a, .unlimited), .deflate = true };
        }
        const zp = try f.path("set.zip");
        try zipsrc.writeTestZip(a, io, zp, &entries);
        try testing.expectEqual(@as(usize, 2), try tile57.bake.tree(io, try f.path("in"), try f.path("out"), null, 1, null, null, null));
        try testing.expectEqual(@as(usize, 2), try tile57.bake.zip(io, zp, try f.path("zout"), null, 1, null, null, null));
        for ([_]struct { []const u8, u32 }{ .{ "out/A/2", 4 }, .{ "out/A/3", 1 }, .{ "zout/2", 4 }, .{ "zout/3", 1 } }) |want| {
            const c = try Chart.openFile(io, try f.path(try std.fmt.allocPrint(a, "{s}/TS5TEST1.pmtiles", .{want[0]})), null);
            defer c.deinit();
            const r = try one(a, c);
            try testing.expectEqual(want[1], r.applied);
            try testing.expect(r.complete());
            try testing.expectEqual(@as(usize, 0), r.unused.len);
            try testing.expectEqual(want[1] == 4, r.cancelled);
        }
    }
}

test "the bake copies the files that a chart names, and no other file beside it" {
    const io = testIo();
    for ([_]bool{ false, true }) |native| {
        var f = Folder.init(native);
        defer f.deinit();
        const a = f.arena.allocator();
        try f.write("in/TS5TEST1", &.{});
        // Only the update names the note, in another case than the file has.
        const id = tc.Id{ .update = 1, .note = "TS5NOTE.TXT" };
        const files = [_]tc.File{
            .{ .name = "in/TS5TEST1/TS5TEST1.001", .data = if (native) try tc.s101Update(a, id, .adds) else try tc.s57Update(a, id, .adds) },
            .{ .name = "in/TS5TEST1/ts5note.txt", .data = "a caution note" },
            .{ .name = "in/TS5TEST1/holiday.jpg", .data = "private" },
            .{ .name = "in/TS5TEST1/notes.txt", .data = "private" },
        };
        try tc.write(io, f.tmp.dir, &files);
        try testing.expectEqual(@as(usize, 1), try tile57.bake.tree(io, try f.path("in"), try f.path("out"), null, 1, null, null, null));

        const zp = try f.path("set.zip");
        var entries: [files.len + 1]zipsrc.TestFile = undefined;
        entries[0] = .{ .name = "in/TS5TEST1/TS5TEST1.000", .data = try f.base(), .deflate = true };
        for (entries[1..], files) |*e, file| e.* = .{ .name = file.name, .data = file.data, .deflate = true };
        try zipsrc.writeTestZip(a, io, zp, &entries);
        try testing.expectEqual(@as(usize, 1), try tile57.bake.zip(io, zp, try f.path("zout"), null, 1, null, null, null));

        for ([_][]const u8{ "out", "zout" }) |out| {
            const dir = try f.path(try std.fmt.allocPrint(a, "{s}/TS5TEST1", .{out}));
            var r = (try tile57.aux.Reader.open(io, testing.allocator, dir)) orelse return error.NoNote;
            defer r.deinit();
            try testing.expectEqualStrings("a caution note", (try r.get(io, id.note)).?.bytes);
            for ([_][]const u8{ "holiday.jpg", "notes.txt" }) |private| {
                try testing.expect((try r.get(io, private)) == null);
                try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(io, try std.fs.path.join(a, &.{ dir, private }), .{}));
            }
        }
    }
}

test "a cancelled chart keeps its features, and says that it is withdrawn" {
    const io = testIo();
    for ([_]bool{ false, true }) |native| {
        var f = Folder.init(native);
        defer f.deinit();
        const a = f.arena.allocator();
        try f.write("in", &.{1});
        const id: tc.Id = .{ .edition = "0", .update = 2 };
        const gone = if (native) try tc.s101Update(a, id, .none) else try tc.s57Update(a, id, .none);
        try tc.write(io, f.tmp.dir, &.{.{ .name = "in/TS5TEST1.002", .data = gone }});
        const path = try f.path("in/TS5TEST1.000");
        const archive = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
        defer tile57.freeBytes(archive);
        const c = try Chart.openBytes(archive, .pmtiles, null);
        defer c.deinit();
        const r = try one(a, c);
        try testing.expect(r.cancelled);
        try testing.expectEqual(@as(u32, 2), r.update);
        try testing.expect(try hasObstruction(c, 1));
    }
}

/// The view of `png`, with each switch of the mariner off.
fn quiet(c: *Chart) ![]u8 {
    const settings: tile57.Mariner = .{ .display_base = false, .display_standard = false, .display_other = false, .show_overscale = false };
    return c.renderView(-76.45, 38.95, 14, 256, 256, .day, &settings, .png, null);
}

/// True when the tile under the view of `png` has the stripes of a cancelled chart.
fn striped(a: std.mem.Allocator, c: *Chart) !bool {
    const bytes = (try c.pmtilesReader().?.getTile(a, 14, 4712, 6264)) orelse return error.NoTile;
    return std.mem.indexOf(u8, bytes, "cancelled") != null;
}

test "a cancelled chart by itself has a band and stripes that no setting hides" {
    const io = testIo();
    for ([_]bool{ false, true }) |native| {
        var f = Folder.init(native);
        defer f.deinit();
        const a = f.arena.allocator();
        try f.write("good", &.{1});
        try f.write("gone", &.{1});
        const id: tc.Id = .{ .edition = "0", .update = 2 };
        try tc.write(io, f.tmp.dir, &.{.{ .name = "gone/TS5TEST1.002", .data = if (native) try tc.s101Update(a, id, .none) else try tc.s57Update(a, id, .none) }});
        var views: [2][2][]u8 = undefined;
        for ([_][]const u8{ "good/TS5TEST1.000", "gone/TS5TEST1.000" }, &views, 0..) |name, *v, gone| {
            const path = try f.path(name);
            const live = try Chart.openFile(io, path, null);
            defer live.deinit();
            const archive = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
            defer tile57.freeBytes(archive);
            const baked = try Chart.openBytes(archive, .pmtiles, null);
            defer baked.deinit();
            try testing.expectEqual(gone == 1, try striped(a, baked));
            for ([_]*Chart{ live, baked }, v) |c, *view| {
                const p = try quiet(c);
                defer tile57.freeBytes(p);
                view.* = try a.dupe(u8, p);
            }
        }
        // The chart itself is off in each view, so the two sources give one picture.
        try testing.expectEqualSlices(u8, views[0][0], views[0][1]);
        try testing.expectEqualSlices(u8, views[1][0], views[1][1]);
        try testing.expect(!std.mem.eql(u8, views[0][0], views[1][0]));
    }
}

test "a library leaves a cancelled chart out, and each older copy of it" {
    const io = testIo();
    var f = Folder.init(false);
    defer f.deinit();
    const a = f.arena.allocator();
    try f.write("in/A", &.{1});
    try f.write("in/B", &.{1});
    try tc.write(io, f.tmp.dir, &.{.{ .name = "in/B/TS5TEST1.002", .data = try tc.s57Update(a, .{ .edition = "0", .update = 2 }, .none) }});
    const out = try f.path("out");
    try testing.expectEqual(@as(usize, 2), try tile57.bake.tree(io, try f.path("in"), out, null, 1, null, null, null));
    const good = try f.path("out/A/TS5TEST1.pmtiles");
    const gone = try f.path("out/B/TS5TEST1.pmtiles");

    const Source = tile57.compose.ComposeSource;
    const alone = (try Source.openFiles(io, testing.allocator, &.{good}, null)) orelse return error.NoChart;
    alone.deinit();
    for ([_][]const []const u8{ &.{gone}, &.{ good, gone }, &.{ gone, good } }) |paths| {
        try testing.expectError(error.EachChartCancelled, Source.openFiles(io, testing.allocator, paths, null));
        // The same over open charts.
        var charts: [2]*Chart = undefined;
        var archives: [2]tile57.compose.ChartArchive = undefined;
        for (paths, 0..) |p, i| {
            charts[i] = try Chart.openFile(io, p, null);
            archives[i] = .{ .reader = charts[i].pmtilesReader().?, .cov = charts[i].decodedCoverage().? };
        }
        defer for (charts[0..paths.len]) |c| c.deinit();
        try testing.expectError(error.EachChartCancelled, Source.open(testing.allocator, archives[0..paths.len], null));
        // A newer chart with the same name is a new chart.
        if (paths.len == 2) {
            for (&archives) |*ar| if (!ar.cov.cancelled) {
                ar.cov.date = "29990101";
            };
            const again = (try Source.open(testing.allocator, &archives, null)) orelse return error.NoChart;
            defer again.deinit();
            try testing.expectEqual(@as(usize, 1), again.readers.len);
        }
    }
}

test "a library keeps a new edition beside the cancellation of the earlier one" {
    const io = testIo();
    for ([_]bool{ false, true }) |native| {
        var f = Folder.init(native);
        defer f.deinit();
        const a = f.arena.allocator();
        try f.write("in/A", &.{});
        const id: tc.Id = .{ .edition = "0", .update = 1, .date = "20260101" };
        try tc.write(io, f.tmp.dir, &.{.{ .name = "in/A/TS5TEST1.001", .data = if (native) try tc.s101Update(a, id, .none) else try tc.s57Update(a, id, .none) }});
        const out = try f.path("out");
        try testing.expectEqual(@as(usize, 1), try tile57.bake.tree(io, try f.path("in"), out, null, 1, null, null, null));
        const library = (try tile57.compose.ComposeSource.openFiles(io, testing.allocator, &.{try f.path("out/A/TS5TEST1.pmtiles")}, null)) orelse return error.NoChart;
        defer library.deinit();
        try testing.expectEqual(@as(usize, 1), library.readers.len);
    }
}

test "the bake of a chart that is only a cancellation takes the place of the old archive" {
    const io = testIo();
    var f = Folder.init(false);
    defer f.deinit();
    const a = f.arena.allocator();
    try f.write("in/A", &.{});
    const in = try f.path("in");
    const out = try f.path("out");
    try testing.expectEqual(@as(usize, 1), try tile57.bake.tree(io, in, out, null, 1, null, null, null));
    try std.Io.sleep(io, .fromMilliseconds(50), .awake); // past the step of the file times
    try tc.write(io, f.tmp.dir, &.{.{ .name = "in/A/TS5TEST1.000", .data = try tc.s57Empty(a, .{ .edition = "0" }) }});
    try testing.expectEqual(@as(usize, 1), try tile57.bake.tree(io, in, out, null, 1, null, null, null));
    const path = try f.path("out/A/TS5TEST1.pmtiles");
    const c = try Chart.openFile(io, path, null);
    defer c.deinit();
    try testing.expect((try one(a, c)).cancelled);
    try testing.expectError(error.EachChartCancelled, tile57.compose.ComposeSource.openFiles(io, testing.allocator, &.{path}, null));
    const view = try png(c);
    defer tile57.freeBytes(view);
    const live = try Chart.openFile(io, try f.path("in/A/TS5TEST1.000"), null);
    defer live.deinit();
    const same = try png(live);
    defer tile57.freeBytes(same);
    try testing.expectEqualSlices(u8, same, view);
}
