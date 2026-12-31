//! The one way to open a source chart (.000), for each caller: the bake, the
//! readers of raw charts, the program, and the bindings.
//!
//! `read` takes the base and its updates from their folders. `open` finds
//! the format from the bytes (S-57, or native S-101), applies the updates in
//! their sequence, and gives the chart with a `Report`: the update that the
//! chart is at, and each file that is not in it, with the reason. A chart that
//! lacks an update shows old water around a new danger, so a caller must be able
//! to tell it from a complete one.
//!
//! Bytes in memory have no folder. A chart from bytes alone has
//! `Report.looked` false: nothing looked for its updates.

const std = @import("std");
const Allocator = std.mem.Allocator;
const s57 = @import("s57");
const adapter = @import("adapter.zig");
const dataset = @import("dataset.zig");
const native = @import("native.zig");
const in_dispute = @import("in_dispute.zig");

/// The most any single chart file may claim. Charts have a few MiB, so a size
/// past this marks a damaged or hostile file.
pub const max_file_bytes: u64 = 256 << 20;

pub const Standard = enum { s57, s101 };

/// Why an update is not in the chart.
pub const Reason = enum {
    /// The number is not there, and a later update is.
    missing,
    /// An update before it is missing or did not apply.
    gap,
    in_base,
    other_edition,
    other_chart,
    other_factors,
    damaged,
    unreadable,
    wrong_crc,

    pub fn text(self: Reason) []const u8 {
        return switch (self) {
            .missing => "the update is missing",
            .gap => "an update before it is missing or did not apply",
            .in_base => "the base chart has this update already",
            .other_edition => "the update is for another edition of the chart",
            .other_chart => "the update is for another chart",
            .other_factors => "the update has other coordinate factors than the base chart",
            .damaged => "the file does not read as an update of this chart",
            .unreadable => "the file could not be read",
            .wrong_crc => "the file does not match the CRC of the catalogue",
        };
    }
};

/// One update file. `bytes` is null when the file did not read, and `fault`
/// says why.
pub const Update = struct {
    /// The file name, empty for bytes with no name.
    name: []const u8 = "",
    /// The number from the file name, 0 when there is none.
    number: u32 = 0,
    bytes: ?[]const u8,
    fault: Reason = .unreadable,
};

/// The files of one source chart.
pub const Files = struct {
    /// The file name of the base, empty for bytes with no name.
    name: []const u8 = "",
    base: []const u8,
    updates: []const Update = &.{},
    /// The caller looked for updates: in a folder or an archive, or it gave them.
    looked: bool = false,

    /// Frees files that `read` or `dupe` made with `gpa`.
    pub fn deinit(self: *Files, gpa: Allocator) void {
        for (self.updates) |u| {
            gpa.free(u.name);
            if (u.bytes) |b| gpa.free(b);
        }
        gpa.free(self.updates);
        gpa.free(self.name);
        gpa.free(self.base);
        self.* = undefined;
    }

    /// The files of a chart in memory: a base, and the updates that the caller
    /// has. The slices of `updates` are borrowed. Free the list with `a`.
    pub fn fromBytes(a: Allocator, name: []const u8, base: []const u8, updates: []const []const u8) !Files {
        const ups = try a.alloc(Update, updates.len);
        for (ups, updates) |*u, b| u.* = .{ .bytes = b };
        return .{ .name = name, .base = base, .updates = ups, .looked = updates.len > 0 };
    }
};

/// The CRC of each file from a catalogue, by the path that the reads use.
///
/// A catalogue gives a path with '/', and a walk of a folder on Windows gives it
/// with '\\'. Both name one file here. With two keys the check would find no CRC,
/// and a damaged chart would pass.
pub const Crcs = std.HashMapUnmanaged([]const u8, u32, struct {
    pub fn hash(_: @This(), path: []const u8) u64 {
        var h: std.hash.Wyhash = .init(0);
        var it = std.mem.splitAny(u8, path, "/\\");
        while (it.next()) |part| {
            h.update(part);
            h.update("/");
        }
        return h.final();
    }
    pub fn eql(_: @This(), x: []const u8, y: []const u8) bool {
        if (x.len != y.len) return false;
        for (x, y) |p, q| if (p != q and !(isSlash(p) and isSlash(q))) return false;
        return true;
    }
    fn isSlash(c: u8) bool {
        return c == '/' or c == '\\';
    }
}, std.hash_map.default_max_load_percentage);

/// The number of an update from its file name: the three digits of its
/// extension. Null for another name.
pub fn fileNumber(name: []const u8) ?u32 {
    if (name.len < 4 or name[name.len - 4] != '.') return null;
    for (name[name.len - 3 ..]) |c| if (!std.ascii.isDigit(c)) return null;
    return std.fmt.parseInt(u32, name[name.len - 3 ..], 10) catch null;
}

/// True for a folder that has the number of an edition or an update for its name.
pub fn isNumbered(folder: []const u8) bool {
    if (folder.len == 0 or folder.len > 3) return false;
    for (folder) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

/// The folder of a path with its last separator, or "".
fn folderOf(path: []const u8) []const u8 {
    return path[0 .. path.len - std.fs.path.basename(path).len];
}

/// The folders that hold the updates of the base at `path` and the files that it
/// names. Each one ends with its separator, and "" is `dir` itself. The folder of
/// the base is the first.
///
/// Most exchange sets have the updates beside the base. Some chart offices give each
/// update a folder of its own, with its number for a name: CHART/EDITION/0/CHART.000,
/// then CHART/EDITION/1/CHART.001. So for a base in such a folder, the numbered
/// folders beside that one count too, in the order of their numbers.
///
/// Other offices give a folder to each edition only: CHART/1/CHART.000 beside
/// CHART/2/CHART.000. So a folder with a base of another edition does not count:
/// the cancellation of an old edition must not take the new one away. A base that
/// does not read, or states no edition, is such a base too.
pub fn folders(io: std.Io, a: Allocator, dir: std.Io.Dir, path: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    const own = try a.dupe(u8, folderOf(path));
    try out.append(a, own);
    if (own.len > 0 and isNumbered(std.fs.path.basename(own))) {
        const up = folderOf(own[0 .. own.len - 1]);
        // The base opens also when nobody may list the folder over it.
        var parent = dir.openDir(io, if (up.len > 0) up else ".", .{ .iterate = true }) catch return out.items;
        defer parent.close(io);
        var it = parent.iterate();
        while (it.next(io) catch return error.ReadFailed) |ent| {
            if (ent.kind == .file or !isNumbered(ent.name) or std.mem.eql(u8, ent.name, std.fs.path.basename(own))) continue;
            try out.append(a, try std.mem.concat(a, u8, &.{ up, ent.name, own[own.len - 1 ..] }));
        }
        const base = try head(io, a, dir, path) orelse "";
        var kept: usize = 1;
        for (out.items[1..]) |at| {
            const other = try std.mem.concat(a, u8, &.{ at, std.fs.path.basename(path) });
            if (try head(io, a, dir, other)) |bytes| {
                if (!sameEdition(base, bytes)) continue;
            }
            out.items[kept] = at;
            kept += 1;
        }
        out.shrinkRetainingCapacity(kept);
        std.mem.sort([]const u8, out.items[1..], {}, struct {
            fn number(folder: []const u8) u32 {
                return std.fmt.parseInt(u32, std.fs.path.basename(folder), 10) catch 0;
            }
            fn lt(_: void, x: []const u8, y: []const u8) bool {
                return number(x) < number(y);
            }
        }.lt);
    }
    return out.items;
}

/// The first bytes of a chart, with its edition in them. Null when no such file is
/// there, and empty when it does not read.
fn head(io: std.Io, a: Allocator, dir: std.Io.Dir, path: []const u8) !?[]const u8 {
    const file = dir.openFile(io, path, .{}) catch |e| return if (e == error.FileNotFound) null else "";
    defer file.close(io);
    const buf = try a.alloc(u8, 64 << 10);
    return buf[0 .. file.readPositionalAll(io, buf, 0) catch 0];
}

/// True when two charts state one edition.
pub fn sameEdition(x: []const u8, y: []const u8) bool {
    return (statedEdition(x) orelse return false) == (statedEdition(y) orelse return false);
}
fn statedEdition(bytes: []const u8) ?u32 {
    if (!dataset.detect(bytes)) return s57.peekEdition(bytes);
    return std.fmt.parseInt(u32, (dataset.peekIdentity(bytes) orelse return null).editionText(), 10) catch null;
}

/// The updates of `paths` with no base of their chart in one of the folders that
/// `folders` gives for it. Nothing reads such an update, so a caller must name it: the
/// chart that it belongs to does not know of it.
pub fn withoutBase(a: Allocator, paths: []const []const u8) ![]const []const u8 {
    var bases: std.StringHashMapUnmanaged(void) = .empty;
    for (paths) |p| if (fileNumber(p) == 0) try bases.put(a, try chartKey(a, p), {});
    var out = std.ArrayList([]const u8).empty;
    for (paths) |p| {
        if ((fileNumber(p) orelse 0) == 0 or bases.contains(try chartKey(a, p))) continue;
        try out.append(a, p);
    }
    return out.items;
}

/// The same text for a base and each update that `updateFiles` can give for it.
fn chartKey(a: Allocator, path: []const u8) ![]const u8 {
    const name = std.fs.path.basename(path);
    const own = folderOf(path);
    const numbered = own.len > 0 and isNumbered(std.fs.path.basename(own));
    const at = if (numbered) folderOf(own[0 .. own.len - 1]) else own;
    return std.mem.concat(a, u8, &.{ at, if (numbered) "#/" else "", name[0 .. name.len - 4] });
}

/// True when the base at `path` is a later one than the base at `other`, by the
/// numbers of their folders: CHART/2/0 after CHART/1/0, and CHART/2 after CHART/1.
pub fn isLater(path: []const u8, other: []const u8) bool {
    const x = numbersOf(path);
    const y = numbersOf(other);
    if (!std.mem.eql(u8, x.chart, y.chart) or x.n != y.n) return false;
    return std.mem.order(u32, x.numbers[0..x.n], y.numbers[0..y.n]) == .gt;
}

/// The numbered folders just above a base, two at most, and the folder over them.
fn numbersOf(path: []const u8) struct { chart: []const u8, numbers: [2]u32, n: usize } {
    var at = folderOf(path);
    var numbers: [2]u32 = undefined;
    var n: usize = 0;
    while (n < 2 and at.len > 0 and isNumbered(std.fs.path.basename(at))) : (n += 1) {
        numbers[1] = numbers[0];
        numbers[0] = std.fmt.parseInt(u32, std.fs.path.basename(at), 10) catch 0;
        at = folderOf(at[0 .. at.len - 1]);
    }
    return .{ .chart = at, .numbers = numbers, .n = n };
}

pub const UpdateFile = struct { path: []const u8, number: u32 };

/// The update files of the base at `path` below `dir`, by number. The first folder
/// that has a number gives it.
pub fn updateFiles(io: std.Io, a: Allocator, dir: std.Io.Dir, path: []const u8) ![]const UpdateFile {
    const name = std.fs.path.basename(path);
    var out = std.ArrayList(UpdateFile).empty;
    var seen: std.StaticBitSet(1000) = .empty;
    seen.set(0); // the base
    for (try folders(io, a, dir, path), 0..) |at, i| {
        // A number can also be the name of a dead link: that takes no update away.
        var folder = dir.openDir(io, if (at.len > 0) at else ".", .{ .iterate = true }) catch |e|
            if (i == 0) return e else continue;
        defer folder.close(io);
        var it = folder.iterate();
        while (it.next(io) catch return error.ReadFailed) |ent| {
            const n = fileNumber(ent.name) orelse continue;
            if (ent.name.len != name.len or !std.mem.eql(u8, ent.name[0 .. name.len - 4], name[0 .. name.len - 4])) continue;
            if (seen.isSet(n)) continue;
            seen.set(n);
            try out.append(a, .{ .path = try std.mem.concat(a, u8, &.{ at, ent.name }), .number = n });
        }
    }
    std.mem.sort(UpdateFile, out.items, {}, struct {
        fn lt(_: void, x: UpdateFile, y: UpdateFile) bool {
            return x.number < y.number;
        }
    }.lt);
    return out.items;
}

/// Reads the base at `path` below `dir`, and its updates (`folders`).
///
/// The numbers can start above .001 and can have a gap: a re-issued base has
/// its earlier updates in it, and comes with only the ones after them. `open`
/// selects the ones that apply. A base with no .000 extension, or in a folder
/// that does not list, comes alone, with `looked` false.
pub fn read(io: std.Io, gpa: Allocator, dir: std.Io.Dir, path: []const u8, crcs: ?*const Crcs) !Files {
    const base = try dir.readFileAlloc(io, path, gpa, .limited(max_file_bytes));
    errdefer gpa.free(base);
    return readWithBase(io, gpa, dir, path, crcs, base);
}

/// For a chart library that holds its base file fixed while opening
/// it, borrow a read-only mapping. Use read for a mutable exchange set.
/// Update discovery and checking are the same for both paths.
pub const Mapped = struct {
    files: Files,
    map: std.Io.File.MemoryMap,
    pub fn deinit(self: *Mapped, io: std.Io, gpa: Allocator) void {
        self.files.base = &.{};
        self.files.deinit(gpa);
        const file = self.map.file;
        self.map.destroy(io);
        file.close(io);
    }
};
pub fn readMapped(io: std.Io, gpa: Allocator, dir: std.Io.Dir, path: []const u8, crcs: ?*const Crcs) !Mapped {
    const file = try dir.openFile(io, path, .{});
    errdefer file.close(io);
    const len = try file.length(io);
    if (len == 0 or len >= max_file_bytes) return error.InvalidBaseSize;
    var map = try file.createMemoryMap(io, .{ .len = @intCast(len), .protection = .{ .read = true, .write = false } });
    errdefer map.destroy(io);
    return .{ .files = try readWithBase(io, gpa, dir, path, crcs, map.memory), .map = map };
}
fn readWithBase(io: std.Io, gpa: Allocator, dir: std.Io.Dir, path: []const u8, crcs: ?*const Crcs, base: []const u8) !Files {
    const name = try gpa.dupe(u8, std.fs.path.basename(path));
    errdefer gpa.free(name);
    var out: Files = .{ .name = name, .base = base };
    if (fileNumber(name) != 0) return out;

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const found = updateFiles(io, a, dir, path) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ReadFailed => return error.ReadFailed,
        else => return out,
    };
    const updates = try gpa.alloc(Update, found.len);
    var n: usize = 0;
    errdefer {
        for (updates[0..n]) |u| {
            gpa.free(u.name);
            if (u.bytes) |b| gpa.free(b);
        }
        gpa.free(updates);
    }
    for (found, updates) |f, *u| {
        u.* = .{ .name = try gpa.dupe(u8, std.fs.path.basename(f.path)), .number = f.number, .bytes = null };
        n += 1;
        const bytes = dir.readFileAlloc(io, f.path, gpa, .limited(max_file_bytes)) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            continue;
        };
        if (crcs) |m| if (m.get(f.path)) |want| if (std.hash.Crc32.hash(bytes) != want) {
            gpa.free(bytes);
            u.fault = .wrong_crc;
            continue;
        };
        u.bytes = bytes;
    }
    out.updates = updates;
    out.looked = true;
    return out;
}

/// One update that is not in the chart.
pub const Unused = struct {
    /// The file name, empty for bytes with no name.
    file: []const u8,
    /// The update number, 0 when the file states none.
    number: u32,
    reason: Reason,
};

/// What an open did with the files of a chart.
pub const Report = struct {
    standard: Standard = .s57,
    /// Something looked for updates. False for bytes alone: the chart is the
    /// base, and it can have updates.
    looked: bool = false,
    /// The number of update files in the chart.
    applied: u32 = 0,
    /// The update number that the chart is at, with those of a re-issued base.
    update: u32 = 0,
    /// The producer withdrew the chart. The features are the last ones it had.
    cancelled: bool = false,
    /// The records that the base states and does not have: a cut file.
    missing_records: u32 = 0,
    /// The updates that are not in the chart, by number.
    unused: []const Unused = &.{},

    /// True when the chart has all that its files have. False when an update is
    /// missing or did not apply, when the base lacks records, and when nothing
    /// looked for updates. A cancelled chart can be complete.
    pub fn complete(self: Report) bool {
        if (!self.looked or self.missing_records > 0) return false;
        for (self.unused) |u| if (u.reason != .in_base) return false;
        return true;
    }

    /// A copy with its strings in `a`.
    pub fn dupe(self: Report, a: Allocator) !Report {
        var out = self;
        const list = try a.alloc(Unused, self.unused.len);
        for (list, self.unused) |*l, u| {
            l.* = u;
            l.file = try a.dupe(u8, u.file);
        }
        out.unused = list;
        return out;
    }

    /// The report as JSON: `{"standard":"s57","looked":true,"applied":1,
    /// "update":1,"complete":false,"cancelled":false,"missingRecords":0,
    /// "unused":[{"file":"A.003","update":3,"reason":"gap","text":"..."}]}`.
    pub fn json(self: Report, a: Allocator) ![]u8 {
        const Row = struct { file: []const u8, update: u32, reason: Reason, text: []const u8 };
        const rows = try a.alloc(Row, self.unused.len);
        defer a.free(rows);
        for (rows, self.unused) |*r, u| r.* = .{ .file = u.file, .update = u.number, .reason = u.reason, .text = u.reason.text() };
        return std.json.Stringify.valueAlloc(a, .{
            .standard = self.standard,
            .looked = self.looked,
            .applied = self.applied,
            .update = self.update,
            .complete = self.complete(),
            .cancelled = self.cancelled,
            .missingRecords = self.missing_records,
            .unused = rows,
        }, .{});
    }

    /// One line of text for each thing that a person must know: nothing for a
    /// complete chart that is not cancelled.
    pub fn print(self: Report, w: *std.Io.Writer, chart: []const u8) !void {
        if (self.cancelled) try w.print("CHART CANCELLED {s}: the producer withdrew the chart\n", .{chart});
        if (self.missing_records > 0) try w.print("CHART CUT {s}: {d} records are missing\n", .{ chart, self.missing_records });
        for (self.unused) |u| {
            if (u.reason == .in_base) continue;
            if (u.file.len > 0) {
                try w.print("UPDATE NOT USED {s}: {s}\n", .{ u.file, u.reason.text() });
            } else {
                try w.print("UPDATE NOT USED {s} update {d}: {s}\n", .{ chart, u.number, u.reason.text() });
            }
        }
    }
};

/// A chart with its report. The cell owns all of it: free it with
/// `cell.deinit`.
pub const Opened = struct {
    cell: s57.Cell,
    /// The portrayal records of a native chart, by feature index. Null for an
    /// S-57 chart, which the adapter converts.
    adapted: ?[]const adapter.Adapted = null,
    report: Report,
};

fn ErrorsOf(comptime f: anytype) type {
    return @typeInfo(@typeInfo(@TypeOf(f)).@"fn".return_type.?).error_union.error_set;
}
/// The errors of `read` and `open`: why a source chart did not open.
pub const Error = ErrorsOf(read) || ErrorsOf(open);

/// Opens a chart: finds the format, and applies the updates that follow the
/// base. An update that does not apply is in the report. A base that does not
/// read, that has no features, or that is an update is an error.
pub fn open(gpa: Allocator, files: Files) !Opened {
    // A file that did not read goes in with no bytes, so the parse stops there:
    // a file after it that states no number must not apply.
    const updates = try gpa.alloc([]const u8, files.updates.len);
    defer gpa.free(updates);
    for (updates, files.updates) |*b, u| b.* = u.bytes orelse "";
    const results = try gpa.alloc(s57.UpdateResult, updates.len);
    defer gpa.free(results);

    var out: Opened = blk: {
        if (dataset.detect(files.base)) {
            const l = try native.parseResults(gpa, files.base, updates, results);
            break :blk .{ .cell = l.cell, .adapted = l.adapted, .report = .{ .standard = .s101 } };
        }
        break :blk .{ .cell = try s57.parseCellResults(gpa, files.base, updates, results), .report = .{} };
    };
    errdefer out.cell.deinit();
    out.cell.unfold(null);
    if (out.adapted == null) {
        try s57.charted_feet.restore(&out.cell);
        try in_dispute.cut(&out.cell);
    }
    const r = &out.report;
    r.looked = files.looked;
    r.applied = std.math.lossyCast(u32, out.cell.updates_applied);
    r.update = std.fmt.parseInt(u32, std.mem.trim(u8, out.cell.dsid.updn, " "), 10) catch 0;
    r.cancelled = out.cell.cancelled;
    r.missing_records = out.cell.missing_records;
    r.unused = try unusedOf(out.cell.arena.allocator(), files, results, r.standard, r.update);
    return out;
}

fn unusedOf(a: Allocator, files: Files, results: []const s57.UpdateResult, standard: Standard, at: u32) ![]const Unused {
    var list = std.ArrayList(Unused).empty;
    var last_gap: u32 = 0;
    for (files.updates, results) |u, result| {
        const number = if (u.number > 0) u.number else if (u.bytes) |b| statedNumber(b, standard) else 0;
        const reason: Reason = if (u.bytes == null) u.fault else switch (result) {
            .applied => continue,
            inline else => |t| @field(Reason, @tagName(t)),
        };
        if (reason == .gap) last_gap = @max(last_gap, number);
        try list.append(a, .{ .file = try a.dupe(u8, u.name), .number = number, .reason = reason });
    }
    // Name each number that is not there, up to the last file after a gap. The
    // numbers of a file end at 999.
    const given = list.items.len;
    var n = at +| 1;
    while (n < @min(last_gap, 1000)) : (n += 1) {
        for (list.items[0..given]) |u| {
            if (u.number == n) break;
        } else {
            const file = if (fileNumber(files.name) != null)
                try std.fmt.allocPrint(a, "{s}.{d:0>3}", .{ files.name[0 .. files.name.len - 4], n })
            else
                "";
            try list.append(a, .{ .file = file, .number = n, .reason = .missing });
        }
    }
    std.mem.sort(Unused, list.items, {}, struct {
        fn lt(_: void, x: Unused, y: Unused) bool {
            return x.number < y.number;
        }
    }.lt);
    return list.items;
}

/// The number that an update states in its own DSID, 0 when it states none.
fn statedNumber(bytes: []const u8, standard: Standard) u32 {
    return switch (standard) {
        .s57 => s57.peekUpdateNumber(bytes),
        .s101 => fileNumber((dataset.peekIdentity(bytes) orelse return 0).dsnm) orelse 0,
    };
}
