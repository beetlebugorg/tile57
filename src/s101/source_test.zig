//! Tests of source.zig, in both formats: which updates are in a chart, and
//! what the report says about the others.

const std = @import("std");
const s57 = @import("s57");
const source = @import("source.zig");
const tc = @import("testchart.zig");
const testing = std.testing;
const Reason = source.Reason;

const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    native: bool,

    fn init(native: bool) Fixture {
        return .{ .arena = .init(testing.allocator), .native = native };
    }
    fn deinit(f: *Fixture) void {
        f.arena.deinit();
    }
    fn base(f: *Fixture, at: u32) ![]const u8 {
        const a = f.arena.allocator();
        if (!f.native) return tc.s57Base(a, .{ .update = at }, true);
        return tc.s101Base(a, .{ .edition = try std.fmt.allocPrint(a, "2.{d}", .{at}) });
    }
    fn update(f: *Fixture, n: u32, edition: []const u8, body: tc.Body) ![]const u8 {
        const a = f.arena.allocator();
        const id: tc.Id = .{ .edition = edition, .update = n };
        return if (f.native) tc.s101Update(a, id, body) else tc.s57Update(a, id, body);
    }
    fn file(f: *Fixture, n: u32, edition: []const u8, body: tc.Body) !source.Update {
        const name = try std.fmt.allocPrint(f.arena.allocator(), "TS5TEST1.{d:0>3}", .{n});
        return .{ .name = name, .number = n, .bytes = try f.update(n, edition, body) };
    }
    fn open(f: *Fixture, base_at: u32, updates: []const source.Update) !source.Opened {
        return source.open(testing.allocator, .{ .name = "TS5TEST1.000", .base = try f.base(base_at), .updates = updates, .looked = true });
    }
};

/// The number of obstructions: one for each update in the chart.
fn obstructions(o: source.Opened) usize {
    var n: usize = 0;
    for (o.cell.features) |f| {
        if (f.objl == 86) n += 1;
    }
    return n;
}

const Want = struct { []const u8, Reason };

fn expectUnused(want: []const Want, r: source.Report) !void {
    errdefer for (r.unused) |u| std.debug.print("unused: {s} {d} {s}\n", .{ u.file, u.number, @tagName(u.reason) });
    try testing.expectEqual(want.len, r.unused.len);
    for (want, r.unused) |w, u| {
        try testing.expectEqualStrings(w[0], u.file);
        try testing.expectEqual(w[1], u.reason);
    }
}

test "updates apply in sequence, and the report is complete" {
    for ([_]bool{ false, true }) |native| {
        var f = Fixture.init(native);
        defer f.deinit();
        var o = try f.open(0, &.{ try f.file(1, "2", .adds), try f.file(2, "2", .adds) });
        defer o.cell.deinit();
        try testing.expectEqual(@as(usize, 2), obstructions(o));
        try testing.expectEqual(@as(u32, 2), o.report.applied);
        try testing.expectEqual(@as(u32, 2), o.report.update);
        try testing.expect(o.report.complete());
        try testing.expect(!o.report.cancelled);
        try testing.expectEqual(@as(u32, 0), o.report.missing_records);
        try testing.expectEqual(native, o.adapted != null);
        try testing.expectEqualStrings("2", o.cell.dsid.updn);
        try testing.expectEqualStrings("2", o.cell.dsid.edtn);
    }
}

test "a gap keeps the updates before it, and names the missing one" {
    for ([_]bool{ false, true }) |native| {
        var f = Fixture.init(native);
        defer f.deinit();
        var o = try f.open(0, &.{ try f.file(1, "2", .adds), try f.file(3, "2", .adds), try f.file(4, "2", .adds) });
        defer o.cell.deinit();
        try testing.expectEqual(@as(usize, 1), obstructions(o));
        try testing.expectEqual(@as(u32, 1), o.report.update);
        try testing.expect(!o.report.complete());
        try expectUnused(&.{ .{ "TS5TEST1.002", .missing }, .{ "TS5TEST1.003", .gap }, .{ "TS5TEST1.004", .gap } }, o.report);
    }
}

test "an update of an earlier edition lacks nothing, and one of a later edition does" {
    for ([_]bool{ false, true }) |native| {
        var f = Fixture.init(native);
        defer f.deinit();
        // .003 is a file of edition 1 that a new edition left in the folder.
        {
            var o = try f.open(0, &.{ try f.file(1, "2", .adds), try f.file(3, "1", .adds) });
            defer o.cell.deinit();
            try testing.expectEqual(@as(usize, 1), obstructions(o));
            try testing.expect(o.report.complete());
            try expectUnused(&.{.{ "TS5TEST1.003", .earlier_edition }}, o.report);
        }
        // The new edition came, and nobody has its update 1 yet.
        {
            var o = try f.open(0, &.{try f.file(1, "1", .adds)});
            defer o.cell.deinit();
            try testing.expectEqual(@as(usize, 0), obstructions(o));
            try testing.expect(o.report.complete());
        }
        // The old one takes no fault away from the updates of the new edition.
        {
            var o = try f.open(0, &.{ try f.file(1, "1", .adds), try f.file(2, "2", .adds) });
            defer o.cell.deinit();
            try testing.expectEqual(@as(usize, 0), obstructions(o));
            try testing.expect(!o.report.complete());
        }
        // The chart is the old one, and the update is of the next edition.
        var o = try f.open(0, &.{ try f.file(1, "2", .adds), try f.file(2, "3", .adds) });
        defer o.cell.deinit();
        try testing.expect(!o.report.complete());
        try expectUnused(&.{.{ "TS5TEST1.002", .other_edition }}, o.report);
    }
}

test "a re-issued base goes on after the updates that it has" {
    for ([_]bool{ false, true }) |native| {
        var f = Fixture.init(native);
        defer f.deinit();
        var o = try f.open(2, &.{ try f.file(1, "2", .adds), try f.file(2, "2", .adds), try f.file(3, "2", .adds) });
        defer o.cell.deinit();
        try testing.expectEqual(@as(usize, 1), obstructions(o));
        try testing.expectEqual(@as(u32, 1), o.report.applied);
        try testing.expectEqual(@as(u32, 3), o.report.update);
        // The files that the base has are in the list, and lack nothing.
        try expectUnused(&.{ .{ "TS5TEST1.001", .in_base }, .{ "TS5TEST1.002", .in_base } }, o.report);
        try testing.expect(o.report.complete());
    }
}

test "a damaged update changes nothing, and the ones after it do not apply" {
    for ([_]bool{ false, true }) |native| {
        var f = Fixture.init(native);
        defer f.deinit();
        var o = try f.open(0, &.{ try f.file(1, "2", .adds), try f.file(2, "2", .damaged), try f.file(3, "2", .adds) });
        defer o.cell.deinit();
        try testing.expectEqual(@as(usize, 1), obstructions(o));
        try expectUnused(&.{ .{ "TS5TEST1.002", .damaged }, .{ "TS5TEST1.003", .gap } }, o.report);
    }
}

test "a file that did not read has its own reason" {
    var f = Fixture.init(false);
    defer f.deinit();
    var o = try f.open(0, &.{ .{ .name = "TS5TEST1.001", .number = 1, .bytes = null, .fault = .wrong_crc }, try f.file(2, "2", .adds) });
    defer o.cell.deinit();
    try testing.expectEqual(@as(usize, 0), obstructions(o));
    try expectUnused(&.{ .{ "TS5TEST1.001", .wrong_crc }, .{ "TS5TEST1.002", .gap } }, o.report);
}

test "an update with edition 0 and no record cancels the chart" {
    for ([_]bool{ false, true }) |native| {
        var f = Fixture.init(native);
        defer f.deinit();
        var o = try f.open(0, &.{ try f.file(1, "2", .adds), try f.file(2, "0", .none) });
        defer o.cell.deinit();
        try testing.expect(o.report.cancelled);
        try testing.expect(o.report.complete());
        try testing.expectEqual(@as(usize, 1), obstructions(o));
    }
}

test "bytes alone say that nothing looked for updates" {
    for ([_]bool{ false, true }) |native| {
        var f = Fixture.init(native);
        defer f.deinit();
        var o = try source.open(testing.allocator, .{ .base = try f.base(0) });
        defer o.cell.deinit();
        try testing.expect(!o.report.looked);
        try testing.expect(!o.report.complete());
        // With the updates of the caller, in the bytes and with no names.
        const files = try source.Files.fromBytes(f.arena.allocator(), "", try f.base(0), &.{ try f.update(1, "2", .adds), try f.update(3, "2", .adds) });
        var u = try source.open(testing.allocator, files);
        defer u.cell.deinit();
        try testing.expectEqual(@as(usize, 2), u.report.unused.len);
        try testing.expectEqualDeep(source.Unused{ .file = "", .number = 2, .reason = .missing }, u.report.unused[0]);
        try testing.expectEqualDeep(source.Unused{ .file = "", .number = 3, .reason = .gap }, u.report.unused[1]);
    }
}

test "a chart with no feature is an error, and a true empty one is not" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const gpa = testing.allocator;
    try testing.expectError(error.NoFeatures, s57.parseCell(gpa, try tc.s57Empty(a, .{})));
    try testing.expectError(error.NoFeatures, source.open(gpa, .{ .base = try tc.s57Empty(a, .{}) }));
    // The S-57 reader finds no feature in a native chart.
    const native = try tc.s101Base(a, .{ .edition = "2.0" });
    try testing.expectError(error.NoFeatures, s57.parseCell(gpa, native));
    // An update is no base, in either format.
    try testing.expectError(error.UpdateAsBase, source.open(gpa, .{ .base = try tc.s57Update(a, .{ .update = 1 }, .adds) }));
    try testing.expectError(error.UpdateAsBase, source.open(gpa, .{ .base = try tc.s101Update(a, .{ .update = 1 }, .adds) }));
    // A file that is no chart.
    try testing.expectError(error.ShortLeader, source.open(gpa, .{ .base = "" }));
    try testing.expectError(error.BadAsciiInt, source.open(gpa, .{ .base = "<html><body>not a chart</body></html>" }));

    // A chart with its coverage only has one feature.
    var cover = try s57.parseCell(gpa, try tc.s57Base(a, .{}, false));
    defer cover.deinit();
    try testing.expectEqual(@as(usize, 1), cover.features.len);
    // A base that is itself a cancellation is empty by its own records.
    var gone = try source.open(gpa, .{ .base = try tc.s57Empty(a, .{ .edition = "0" }), .looked = true });
    defer gone.cell.deinit();
    try testing.expect(gone.report.cancelled);
}

test "a file cut between two records says how many are missing, and one cut in a record fails" {
    const gpa = testing.allocator;
    for ([_]bool{ false, true }) |native| {
        var f = Fixture.init(native);
        defer f.deinit();
        const base = try f.base(0);
        // The start of the last record.
        var last: usize = 0;
        var at: usize = 0;
        while (at < base.len) {
            last = at;
            at += try std.fmt.parseInt(usize, base[at..][0..5], 10);
        }
        var o = try source.open(gpa, .{ .base = base[0..last], .looked = true });
        defer o.cell.deinit();
        try testing.expectEqual(@as(u32, 1), o.report.missing_records);
        try testing.expect(!o.report.complete());
        try testing.expectError(error.BadRecordLength, source.open(gpa, .{ .base = base[0 .. last + 40] }));
    }
}

test "read finds the updates beside the base, and only those" {
    var f = Fixture.init(false);
    defer f.deinit();
    const a = f.arena.allocator();
    const io = testing.io;
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "d");
    const one = try f.update(1, "2", .adds);
    try tc.write(io, tmp.dir, &.{
        .{ .name = "d/TS5TEST1.000", .data = try f.base(0) },
        .{ .name = "d/TS5TEST1.001", .data = one },
        .{ .name = "d/TS5TEST1.002", .data = try f.update(2, "2", .adds) },
        .{ .name = "d/TS5TEST1.TXT", .data = "a note" },
        .{ .name = "d/TS5TEST2.003", .data = "another chart" },
        .{ .name = "ab", .data = try f.base(0) },
    });
    {
        var files = try source.read(io, testing.allocator, tmp.dir, "d/TS5TEST1.000", null);
        defer files.deinit(testing.allocator);
        try testing.expect(files.looked);
        try testing.expectEqual(@as(usize, 2), files.updates.len);
        try testing.expectEqualStrings("TS5TEST1.002", files.updates[1].name);
    }
    {
        var crcs: source.Crcs = .empty;
        try crcs.put(a, "d/TS5TEST1.001", std.hash.Crc32.hash(one));
        try crcs.put(a, "d/TS5TEST1.002", 1);
        var files = try source.read(io, testing.allocator, tmp.dir, "d/TS5TEST1.000", &crcs);
        defer files.deinit(testing.allocator);
        try testing.expect(files.updates[0].bytes != null);
        try testing.expect(files.updates[1].bytes == null and files.updates[1].fault == .wrong_crc);
    }
    {
        // A short name has no number, so nothing can look for its updates.
        var files = try source.read(io, testing.allocator, tmp.dir, "ab", null);
        defer files.deinit(testing.allocator);
        try testing.expect(!files.looked);
    }
    try testing.expectError(error.FileNotFound, source.read(io, testing.allocator, tmp.dir, "none.000", null));
}

test "read finds the updates that have a folder of their own" {
    var f = Fixture.init(false);
    defer f.deinit();
    const io = testing.io;
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    for ([_][]const u8{ "TS5TEST1/2/0", "TS5TEST1/2/1", "TS5TEST1/2/2", "TS5TEST1/2/10", "TS5TEST1/2/notes", "TS5TEST1/3/0", "5", "6" }) |d| try tmp.dir.createDirPath(io, d);
    try tc.write(io, tmp.dir, &.{
        .{ .name = "TS5TEST1/2/0/TS5TEST1.000", .data = try f.base(0) },
        .{ .name = "TS5TEST1/2/1/TS5TEST1.001", .data = try f.update(1, "2", .adds) },
        // A folder can have the earlier updates too. One of each number counts.
        .{ .name = "TS5TEST1/2/2/TS5TEST1.001", .data = try f.update(1, "2", .adds) },
        .{ .name = "TS5TEST1/2/2/TS5TEST1.002", .data = try f.update(2, "2", .adds) },
        .{ .name = "TS5TEST1/2/2/TS5TEST2.003", .data = "another chart" },
        .{ .name = "TS5TEST1/2/10/TS5TEST1.003", .data = try f.update(3, "2", .adds) },
        .{ .name = "TS5TEST1/2/notes/TS5TEST1.004", .data = "not in a folder with a number" },
        .{ .name = "TS5TEST1/3/0/TS5TEST1.005", .data = "another edition" },
        .{ .name = "5/TS5TEST1.000", .data = try f.base(0) },
        .{ .name = "6/TS5TEST1.001", .data = try f.update(1, "2", .adds) },
    });
    for ([_]struct { []const u8, usize }{ .{ "TS5TEST1/2/0/TS5TEST1.000", 3 }, .{ "5/TS5TEST1.000", 1 } }) |c| {
        var files = try source.read(io, testing.allocator, tmp.dir, c[0], null);
        defer files.deinit(testing.allocator);
        try testing.expectEqual(c[1], files.updates.len);
        var o = try source.open(testing.allocator, files);
        defer o.cell.deinit();
        try testing.expect(o.report.complete());
        try testing.expectEqual(c[1], obstructions(o));
    }
}

test "an update with no base of its chart in its folders has a name" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const got = try source.withoutBase(arena.allocator(), &.{
        "A/A.000", "A/A.001", "A/B.001", "A.001", "C/1/0/C.000", "C/1/1/C.001", "C/2/1/C.001", "C/C.002", "0/D.000", "1/D.001",
    });
    const want = [_][]const u8{ "A/B.001", "A.001", "C/2/1/C.001", "C/C.002" };
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try testing.expectEqualStrings(w, g);
}

test "the numbers of the folders say which base is the later one" {
    try testing.expect(source.isLater("X/10/0/X.000", "X/9/0/X.000"));
    try testing.expect(source.isLater("X/10/0/X.000", "X/9/4/X.000"));
    try testing.expect(source.isLater("X/1/4/X.000", "X/1/0/X.000"));
    try testing.expect(source.isLater("X/2/X.000", "X/1/X.000"));
    try testing.expect(!source.isLater("X/1/0/X.000", "X/2/0/X.000"));
    // Two folders of charts, or no number: nothing tells.
    try testing.expect(!source.isLater("N/X/2/0/X.000", "M/X/1/0/X.000"));
    try testing.expect(!source.isLater("X/X.000", "X/1/0/X.000"));
    try testing.expect(!source.isLater("X.000", "X.000"));
}

test "a folder for each edition: an update of one edition is not in the other" {
    for ([_]bool{ false, true }) |native| {
        var f = Fixture.init(native);
        defer f.deinit();
        const io = testing.io;
        const a = f.arena.allocator();
        var tmp = testing.tmpDir(.{ .iterate = true });
        defer tmp.cleanup();
        for ([_][]const u8{ "X/2", "X/3" }) |d| try tmp.dir.createDirPath(io, d);
        const third = if (native) try tc.s101Base(a, .{ .edition = "3.0" }) else try tc.s57Base(a, .{ .edition = "3" }, true);
        try tc.write(io, tmp.dir, &.{
            .{ .name = "X/2/TS5TEST1.000", .data = try f.base(0) },
            .{ .name = "X/2/TS5TEST1.001", .data = try f.update(1, "2", .adds) },
            .{ .name = "X/2/TS5TEST1.002", .data = try f.update(2, "2", .adds) },
            .{ .name = "X/3/TS5TEST1.000", .data = third },
        });
        for ([_]usize{ 0, 1 }) |own| {
            if (own == 1) try tc.write(io, tmp.dir, &.{.{ .name = "X/3/TS5TEST1.001", .data = try f.update(1, "3", .adds) }});
            for ([_]struct { []const u8, usize }{ .{ "X/2/TS5TEST1.000", 2 }, .{ "X/3/TS5TEST1.000", own } }) |c| {
                var files = try source.read(io, testing.allocator, tmp.dir, c[0], null);
                defer files.deinit(testing.allocator);
                var o = try source.open(testing.allocator, files);
                defer o.cell.deinit();
                try testing.expect(o.report.complete());
                try testing.expectEqual(@as(usize, 0), o.report.unused.len);
                try testing.expectEqual(c[1], obstructions(o));
            }
        }
    }
}

test "the report as JSON and as text" {
    var f = Fixture.init(false);
    defer f.deinit();
    const a = f.arena.allocator();
    var o = try f.open(0, &.{try f.file(2, "2", .adds)});
    defer o.cell.deinit();
    try testing.expectEqualStrings(
        \\{"standard":"s57","looked":true,"applied":0,"update":0,"complete":false,"cancelled":false,"missingRecords":0,"unused":[{"file":"TS5TEST1.001","update":1,"reason":"missing","text":"the update is missing"},{"file":"TS5TEST1.002","update":2,"reason":"gap","text":"an update before it is missing or did not apply"}]}
    , try o.report.json(a));
    var w = std.Io.Writer.Allocating.init(a);
    try o.report.print(&w.writer, "TS5TEST1");
    try testing.expectEqualStrings(
        \\UPDATE NOT USED TS5TEST1.001: the update is missing
        \\UPDATE NOT USED TS5TEST1.002: an update before it is missing or did not apply
        \\
    , w.written());
}

test "an update with no number does not apply after a file that did not read" {
    var f = Fixture.init(false);
    defer f.deinit();
    const a = f.arena.allocator();
    // UPDN is blank: the edition 2, then the number.
    const key = "TS5TEST1.002\x1f2\x1f";
    const blank = try a.dupe(u8, try f.update(2, "2", .adds));
    blank[std.mem.indexOf(u8, blank, key).? + key.len] = ' ';
    const second: source.Update = .{ .name = "TS5TEST1.002", .number = 2, .bytes = blank };
    var o = try f.open(0, &.{ .{ .name = "TS5TEST1.001", .number = 1, .bytes = null }, second });
    defer o.cell.deinit();
    try testing.expectEqual(@as(usize, 0), obstructions(o));
    try expectUnused(&.{ .{ "TS5TEST1.001", .unreadable }, .{ "TS5TEST1.002", .gap } }, o.report);
    // The control: after update 1, it applies.
    var whole = try f.open(0, &.{ try f.file(1, "2", .adds), second });
    defer whole.cell.deinit();
    try testing.expectEqual(@as(usize, 2), obstructions(whole));
    try testing.expect(whole.report.complete());
}

test "an S-57 update with edition 0 cancels the chart when it has records" {
    var f = Fixture.init(false);
    defer f.deinit();
    // The records are not applied, whether they read or not.
    for ([_]tc.Body{ .adds, .damaged }) |body| {
        var o = try f.open(0, &.{ try f.file(1, "2", .adds), try f.file(2, "0", body) });
        defer o.cell.deinit();
        try testing.expect(o.report.cancelled);
        try testing.expectEqual(@as(u32, 2), o.report.update);
        try testing.expectEqual(@as(usize, 1), obstructions(o));
    }
}

test "a cancellation after a missing or a damaged update still cancels the chart" {
    for ([_]bool{ false, true }) |native| {
        var f = Fixture.init(native);
        defer f.deinit();
        const first = try f.file(1, "2", .adds);
        const cancel = try f.file(3, "0", .none);
        {
            var o = try f.open(0, &.{ first, cancel });
            defer o.cell.deinit();
            try testing.expect(o.report.cancelled);
            try testing.expectEqual(@as(usize, 1), obstructions(o));
            try expectUnused(&.{ .{ "TS5TEST1.002", .missing }, .{ "TS5TEST1.003", .gap } }, o.report);
        }
        {
            var o = try f.open(0, &.{ first, try f.file(2, "2", .damaged), cancel });
            defer o.cell.deinit();
            try testing.expect(o.report.cancelled);
            try expectUnused(&.{ .{ "TS5TEST1.002", .damaged }, .{ "TS5TEST1.003", .gap } }, o.report);
        }
        // An update of the same edition after the gap does not cancel it.
        var o = try f.open(0, &.{ first, try f.file(3, "2", .none) });
        defer o.cell.deinit();
        try testing.expect(!o.report.cancelled);
    }
}

test "a cancellation of an earlier edition does not cancel the new one" {
    for ([_]bool{ false, true }) |native| {
        var f = Fixture.init(native);
        defer f.deinit();
        const a = f.arena.allocator();
        // It follows the base, comes after a gap, and has records.
        for ([_]struct { u32, tc.Body }{ .{ 1, .none }, .{ 3, .none }, .{ 1, .adds } }) |case| {
            const n, const body = case;
            // The base has the date 20261221. On the same day, the file cancels it.
            for ([_]bool{ true, false }) |old| {
                const id: tc.Id = .{ .edition = "0", .update = n, .date = if (old) "20260101" else "20261221" };
                const name = try std.fmt.allocPrint(a, "TS5TEST1.{d:0>3}", .{n});
                var o = try f.open(0, &.{.{ .name = name, .number = n, .bytes = if (native) try tc.s101Update(a, id, body) else try tc.s57Update(a, id, body) }});
                defer o.cell.deinit();
                try testing.expectEqual(@as(usize, 0), obstructions(o));
                if (old) {
                    try testing.expect(!o.report.cancelled);
                    try expectUnused(&.{.{ name, .earlier_edition }}, o.report);
                    try testing.expect(o.report.complete());
                } else if (!native or body == .none) try testing.expect(o.report.cancelled);
            }
        }
        // The updates of the new edition stay in use beside a later number of the old one.
        const late: tc.Id = .{ .edition = "0", .update = 2, .date = "20260101" };
        const bytes = if (native) try tc.s101Update(a, late, .none) else try tc.s57Update(a, late, .none);
        var o = try f.open(0, &.{ try f.file(1, "2", .adds), .{ .name = "TS5TEST1.002", .number = 2, .bytes = bytes } });
        defer o.cell.deinit();
        try testing.expect(!o.report.cancelled);
        try testing.expectEqual(@as(u32, 1), o.report.update);
        try testing.expectEqual(@as(usize, 1), obstructions(o));
    }
}

test "a re-issue in a folder beside the base still counts, and a dead link takes nothing away" {
    for ([_]bool{ false, true }) |native| {
        var f = Fixture.init(native);
        defer f.deinit();
        const io = testing.io;
        var tmp = testing.tmpDir(.{ .iterate = true });
        defer tmp.cleanup();
        for ([_][]const u8{ "X/1/0", "X/1/1", "X/1/2" }) |d| try tmp.dir.createDirPath(io, d);
        try tc.write(io, tmp.dir, &.{
            .{ .name = "X/1/0/TS5TEST1.000", .data = try f.base(0) },
            .{ .name = "X/1/1/TS5TEST1.001", .data = try f.update(1, "2", .adds) },
            .{ .name = "X/1/2/TS5TEST1.000", .data = try f.base(2) },
            .{ .name = "X/1/2/TS5TEST1.002", .data = try f.update(2, "2", .adds) },
        });
        if (@import("builtin").os.tag != .windows) try tmp.dir.symLink(io, "nowhere", "X/1/7", .{});
        var files = try source.read(io, testing.allocator, tmp.dir, "X/1/0/TS5TEST1.000", null);
        defer files.deinit(testing.allocator);
        var o = try source.open(testing.allocator, files);
        defer o.cell.deinit();
        try testing.expect(o.report.complete());
        try testing.expectEqual(@as(usize, 2), obstructions(o));

        // A base that does not read says nothing about the folder, so it does not count.
        try tc.write(io, tmp.dir, &.{.{ .name = "X/1/2/TS5TEST1.000", .data = "no chart" }});
        var fewer = try source.read(io, testing.allocator, tmp.dir, "X/1/0/TS5TEST1.000", null);
        defer fewer.deinit(testing.allocator);
        try testing.expectEqual(@as(usize, 1), fewer.updates.len);
    }
}
