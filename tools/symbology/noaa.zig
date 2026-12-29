//! Loads one chart of NOAA into a folder that the user chose.
//!
//! A chart comes only from `host`, over TLS with the certificate checked. A
//! redirect is an error. The connection is direct, and never through a proxy:
//! behind a proxy the HTTP client of Zig 0.17 sends the request without TLS.
//! A computer that needs a proxy gets the message that the connection failed.
//! The name of the chart has 8 capital letters and digits, so it can name no
//! other path of the host or of the disk.
//!
//! NOAA gives a zip for each chart: ENC_ROOT/NAME/NAME.000 with its updates
//! NAME.001 and so on, and some texts. `unpack` takes the chart and the
//! updates only, checks the form of each file, and has a limit for the size.
//! No path of the archive goes to the disk: `save` makes each name itself,
//! writes into a new folder, and renames it to NAME at the end. So a folder
//! NAME is complete, and one that was there stays as it was.
//!
//! A `Job` runs in a thread of its own. The thread and the app hold it
//! together: the last one frees it. So a job that the user stops ends when
//! the network answers it, and the app waits for nothing.

const std = @import("std");
const ztcl = @import("ztcl");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Archive = @FieldType(ztcl.vfs.Mount, "z");

pub const host = "charts.noaa.gov";
/// The largest zip, and the largest sum of its unpacked files. The largest
/// chart of NOAA today has 13 MB unpacked.
const max_zip = 64 << 20;
const max_files = 256 << 20;

pub fn goodName(name: []const u8) bool {
    if (name.len != 8) return false;
    for (name) |c| if (!std.ascii.isDigit(c) and !std.ascii.isUpper(c)) return false;
    return true;
}

/// True for the first bytes of an ISO 8211 file: the length of the record as
/// 5 digits, then the leader.
pub fn isCell(bytes: []const u8) bool {
    if (bytes.len < 24) return false;
    for (bytes[0..5]) |c| if (!std.ascii.isDigit(c)) return false;
    return bytes[6] == 'L';
}

pub const File = struct {
    /// The number of the update, or 0 for the chart.
    number: u16,
    bytes: []const u8,
};

/// The chart NAME and its updates in the zip, in the order of the numbers.
/// The memory is that of `arena`, or of `zip`.
pub fn unpack(arena: Allocator, name: []const u8, zip: []const u8) ![]const File {
    const z = Archive.parse(arena, zip) catch return error.NotZip;
    var out: std.ArrayList(File) = .empty;
    var sum: u64 = 0;
    for (z.entries) |*e| {
        if (e.dir or e.name.len != "ENC_ROOT/".len + 8 + 1 + 12) continue;
        const number = std.fmt.parseInt(u16, e.name[e.name.len - 3 ..], 10) catch continue;
        var want: [30]u8 = undefined;
        if (!std.mem.eql(u8, e.name, std.fmt.bufPrint(&want, "ENC_ROOT/{s}/{s}.{d:0>3}", .{ name, name, number }) catch continue)) continue;
        sum += e.size;
        if (sum > max_files) return error.TooLarge;
        const bytes = z.extract(arena, e) catch return error.BadZip;
        if (!isCell(bytes)) return error.NotChart;
        try out.append(arena, .{ .number = number, .bytes = bytes });
    }
    if (out.items.len == 0 or out.items[0].number != 0) return error.NoChart;
    return out.items;
}

/// Writes the files as FOLDER/NAME/NAME.ddd.
pub fn save(io: Io, arena: Allocator, folder: []const u8, name: []const u8, files: []const File) !void {
    var dir = try Io.Dir.cwd().openDir(io, folder, .{});
    defer dir.close(io);
    if (dir.access(io, name, .{})) |_| return error.PathAlreadyExists else |_| {}
    const part = try std.fmt.allocPrint(arena, "{s}.part-{d}", .{ name, Io.Timestamp.now(io, .real).nanoseconds });
    try dir.createDir(io, part, .default_dir);
    errdefer dir.deleteTree(io, part) catch {};
    {
        var sub = try dir.openDir(io, part, .{});
        defer sub.close(io);
        for (files) |f| {
            const file = try std.fmt.allocPrint(arena, "{s}.{d:0>3}", .{ name, f.number });
            try sub.writeFile(io, .{ .sub_path = file, .data = f.bytes });
        }
    }
    try Io.Dir.rename(dir, part, dir, name, io);
}

/// An error for each answer that has no zip. A harbor or hotel network can
/// answer in the place of NOAA with the page of its login.
fn judge(status: std.http.Status, content_type: ?[]const u8) !void {
    switch (status) {
        .ok => {},
        .not_found, .forbidden => return error.NoChart,
        else => return error.BadAnswer,
    }
    if (std.ascii.startsWithIgnoreCase(content_type orelse "", "text/html")) return error.WebPage;
}

pub const Job = struct {
    pub const Kind = enum { size, load };
    pub const State = enum(u8) { run, done, fail };

    gpa: Allocator,
    io: Io,
    kind: Kind,
    name: [8]u8,
    /// The folder of a load, else "".
    folder: []const u8,
    holders: std.atomic.Value(u8) = .init(2),
    stopped: std.atomic.Value(bool) = .init(false),
    /// The thread writes `err` before it sets the state to `fail`.
    state: std.atomic.Value(State) = .init(.run),
    err: anyerror = error.Unexpected,
    /// The bytes of the zip, 0 when not known, and those that are here.
    total: std.atomic.Value(u64) = .init(0),
    got: std.atomic.Value(u64) = .init(0),

    pub fn start(gpa: Allocator, io: Io, kind: Kind, name: []const u8, folder: []const u8) !*Job {
        std.debug.assert(goodName(name));
        const j = try gpa.create(Job);
        errdefer gpa.destroy(j);
        j.* = .{ .gpa = gpa, .io = io, .kind = kind, .name = name[0..8].*, .folder = try gpa.dupe(u8, folder) };
        errdefer gpa.free(j.folder);
        const t = try std.Thread.spawn(.{}, run, .{j});
        t.detach();
        return j;
    }

    /// The app no longer needs the job. It ends at its next step, and it
    /// writes no file after that.
    pub fn stop(j: *Job) void {
        j.stopped.store(true, .release);
        j.release();
    }

    fn release(j: *Job) void {
        if (j.holders.fetchSub(1, .acq_rel) != 1) return;
        j.gpa.free(j.folder);
        j.gpa.destroy(j);
    }

    fn run(j: *Job) void {
        defer j.release();
        if (j.work()) |_| {
            j.state.store(.done, .release);
        } else |e| {
            j.err = e;
            j.state.store(.fail, .release);
        }
    }

    fn work(j: *Job) !void {
        var arena_state: std.heap.ArenaAllocator = .init(j.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var client: std.http.Client = .{ .allocator = j.gpa, .io = j.io };
        defer client.deinit();
        const url = try std.fmt.allocPrint(arena, "https://" ++ host ++ "/ENCs/{s}.zip", .{j.name});
        var req = try client.request(if (j.kind == .size) .HEAD else .GET, try std.Uri.parse(url), .{
            .redirect_behavior = .not_allowed,
            .keep_alive = false,
            .headers = .{ .user_agent = .{ .override = "tile57-symbology" }, .accept_encoding = .omit },
        });
        defer req.deinit();
        if (req.connection.?.protocol != .tls) return error.TlsInitializationFailed;
        try req.sendBodiless();
        var resp = try req.receiveHead(&.{});
        try judge(resp.head.status, resp.head.content_type);
        const total = resp.head.content_length orelse 0;
        if (total > max_zip) return error.TooLarge;
        j.total.store(total, .release);
        if (j.kind == .size) return;

        var buf: [16 << 10]u8 = undefined;
        const r = resp.reader(&buf);
        var zip: std.Io.Writer.Allocating = .init(arena);
        while (true) {
            const n = r.stream(&zip.writer, .limited(64 << 10)) catch |e| switch (e) {
                error.EndOfStream => break,
                else => return e,
            };
            if (j.stopped.load(.acquire)) return error.Stopped;
            if (j.got.fetchAdd(n, .acq_rel) + n > max_zip) return error.TooLarge;
        }
        if (total != 0 and zip.written().len != total) return error.EndOfStream;
        const files = try unpack(arena, &j.name, zip.written());
        if (j.stopped.load(.acquire)) return error.Stopped;
        try save(j.io, arena, j.folder, &j.name, files);
    }
};

/// The reason of a job that failed, for the page.
pub fn reason(e: anyerror) []const u8 {
    return switch (e) {
        error.NoChart => "NOAA has no chart with this name",
        error.PathAlreadyExists => "the folder already has something with this name",
        error.TooLarge => "the file is larger than a chart can be",
        error.NotZip, error.BadZip, error.NotChart => "the file of NOAA has a fault",
        error.WebPage => "a web page came in place of the chart, so this network may need a login",
        error.TooManyHttpRedirects, error.BadAnswer => "NOAA did not give the file",
        error.AccessDenied, error.PermissionDenied, error.ReadOnlyFileSystem => "the app cannot write in the folder",
        error.NoSpaceLeft, error.DiskQuota => "the disk is full",
        error.FileNotFound, error.NotDir => "the folder is not there",
        error.TlsInitializationFailed, error.CertificateBundleLoadFailure => "the connection to NOAA was not safe",
        error.OutOfMemory => "there is not enough memory",
        else => "the connection to NOAA failed",
    };
}

// ---- tests ------------------------------------------------------------------------

const testing = std.testing;
const cell = "00256" ++ "3LE1 0900073   6604  " ++ "rest of the file";

fn testZip(a: Allocator, entries: []const [2][]const u8) ![]const u8 {
    var list: std.ArrayList(ztcl.zipwrite.Entry) = .empty;
    for (entries) |e| try list.append(a, .{ .name = e[0], .data = e[1] });
    return ztcl.zipwrite.write(a, list.items, true);
}

test "a name has 8 capital letters and digits" {
    try testing.expect(goodName("US5MD1MC"));
    for ([_][]const u8{ "", "US5MD1M", "US5MD1MCA", "us5md1mc", "../../ab", "US5/D1MC", "US5MD1M.", "US5%2F1C", "US5MD1M\x00" }) |n|
        try testing.expect(!goodName(n));
}

test "unpack takes the chart and its updates, and nothing else" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const zip = try testZip(a, &.{
        .{ "ENC_ROOT/README.TXT", "text" },
        .{ "ENC_ROOT/US5MD1MC/US5MD1MC.002", cell ++ "2" },
        .{ "ENC_ROOT/US5MD1MC/US5MD1MC.000", cell },
        .{ "ENC_ROOT/US5MD1MC/US5MD1MC.TXT", "text" },
        .{ "ENC_ROOT/US5MD1MC/US5MD1MC.+01", cell },
        .{ "ENC_ROOT/US5MD2MC/US5MD2MC.000", cell },
        .{ "US5MD1MC.000", cell },
    });
    const files = try unpack(a, "US5MD1MC", zip);
    try testing.expectEqual(2, files.len);
    try testing.expectEqual(0, files[0].number);
    try testing.expectEqualStrings(cell, files[0].bytes);
    try testing.expectEqual(2, files[1].number);
    try testing.expectEqualStrings(cell ++ "2", files[1].bytes);
}

test "unpack takes no file with another form" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const chart = "ENC_ROOT/US5MD1MC/US5MD1MC.000";
    const update = "ENC_ROOT/US5MD1MC/US5MD1MC.001";
    try testing.expectError(error.NotZip, unpack(a, "US5MD1MC", "<html>no</html>"));
    try testing.expectError(error.NoChart, unpack(a, "US5MD1MC", try testZip(a, &.{.{ update, cell }})));
    try testing.expectError(error.NotChart, unpack(a, "US5MD1MC", try testZip(a, &.{.{ chart, "#!/bin/sh\nexit 0\n# and more" }})));
    try testing.expectError(error.NotChart, unpack(a, "US5MD1MC", try testZip(a, &.{ .{ chart, cell }, .{ update, "short" } })));
}

test "a web page in place of the zip is an error before the app shows a size" {
    try judge(.ok, "application/zip");
    try judge(.ok, null);
    try testing.expectError(error.WebPage, judge(.ok, "text/html"));
    try testing.expectError(error.WebPage, judge(.ok, "Text/HTML; charset=utf-8"));
    try testing.expectError(error.NoChart, judge(.not_found, "text/html"));
    try testing.expectError(error.BadAnswer, judge(.found, "text/html"));
}

test "save writes a complete folder, and leaves one that is there" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const io = testing.io;
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const folder = try tmp.dir.realPathFileAlloc(io, ".", a);
    try save(io, a, folder, "US5MD1MC", &.{ .{ .number = 0, .bytes = cell }, .{ .number = 12, .bytes = "u" } });
    try testing.expectEqualStrings(cell, try tmp.dir.readFileAlloc(io, "US5MD1MC/US5MD1MC.000", a, .limited(1 << 10)));
    try testing.expectEqualStrings("u", try tmp.dir.readFileAlloc(io, "US5MD1MC/US5MD1MC.012", a, .limited(1 << 10)));
    try testing.expectError(error.PathAlreadyExists, save(io, a, folder, "US5MD1MC", &.{.{ .number = 0, .bytes = "new" }}));
    try testing.expectEqualStrings(cell, try tmp.dir.readFileAlloc(io, "US5MD1MC/US5MD1MC.000", a, .limited(1 << 10)));
    // No temporary folder stays.
    var n: usize = 0;
    var iter = tmp.dir.iterate();
    while (try iter.next(io)) |_| n += 1;
    try testing.expectEqual(1, n);
}
