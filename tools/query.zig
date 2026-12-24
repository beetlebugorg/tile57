//! `tile57 query`: the objects of a baked chart at a place, as JSON.
//!
//! The answer is the pick of a chart display: each object that the view shows
//! within PICK_RADIUS_PX of the place, with its class, its chart, and its S-57
//! attributes.

const std = @import("std");
const common = @import("common.zig");
const chart = @import("chart");
const compose = @import("compose");
const Allocator = std.mem.Allocator;
const QueryCb = @import("render").query.QueryCb;
const usageErr = common.usageErr;

const usage = "query <chart.pmtiles | baked-dir> --at <lon,lat,zoom> [-o <file.json>]";

/// The objects as one JSON array.
const Answer = struct {
    out: std.Io.Writer.Allocating,
    n: usize = 0,
    failed: bool = false,

    fn feature(ctx: ?*anyopaque, cls: [*]const u8, cls_len: usize, attrs: [*]const u8, attrs_len: usize, name: [*]const u8, name_len: usize) callconv(.c) void {
        const self: *Answer = @ptrCast(@alignCast(ctx.?));
        self.add(cls[0..cls_len], attrs[0..attrs_len], name[0..name_len]) catch {
            self.failed = true;
        };
    }

    fn add(self: *Answer, class: []const u8, attrs: []const u8, name: []const u8) !void {
        const w = &self.out.writer;
        try w.writeAll(if (self.n == 0) "\n" else ",\n");
        self.n += 1;
        // The attributes are a JSON object already.
        try w.print("{{\"class\":{f},\"chart\":{f},\"attributes\":{s}}}", .{
            std.json.fmt(class, .{}), std.json.fmt(name, .{}), if (attrs.len == 0) "{}" else attrs,
        });
    }
};

/// The three numbers of `--at`
pub fn place(text: []const u8) ?[3]f64 {
    var it = std.mem.splitScalar(u8, text, ',');
    var v: [3]f64 = undefined;
    for (&v) |*p| p.* = std.fmt.parseFloat(f64, it.next() orelse "") catch return null;
    return if (it.next() == null) v else null;
}

pub const Source = union(enum) { chart: *chart.Chart, library: *compose.ComposeSource };

/// Opens a baked chart or a folder of them, or prints why not.
pub fn open(io: std.Io, a: Allocator, src: []const u8) !?Source {
    if (std.mem.endsWith(u8, src, ".pmtiles")) return .{ .chart = chart.openPmtilesPath(io, src) catch |e| common.fail(src, e) };
    const paths = try common.archivePaths(io, a, src);
    const l = compose.ComposeSource.openFiles(io, a, paths, null) catch |e| common.fail(src, e);
    if (l == null) usageErr("no baked chart in the folder");
    return if (l) |x| .{ .library = x } else null;
}

/// Writes the answer to the file OUT, or to the standard output.
pub fn give(io: std.Io, out: ?[]const u8, text: []const u8) !void {
    if (out) |o| return std.Io.Dir.cwd().writeFile(io, .{ .sub_path = o, .data = text });
    try std.Io.File.stdout().writeStreamingAll(io, text);
}

pub fn run(io: std.Io, a: Allocator, args: []const [:0]const u8) !void {
    var path: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var at: ?[3]f64 = null;
    var f = common.Flags{ .args = args };
    while (f.next()) |arg| {
        if (std.mem.eql(u8, arg, "-o")) {
            out = f.val(arg) orelse return;
        } else if (std.mem.eql(u8, arg, "--at")) {
            at = place(f.val(arg) orelse return) orelse return usageErr("--at needs lon,lat,zoom");
        } else if (arg.len > 0 and arg[0] == '-') {
            return usageErr("unknown flag");
        } else path = arg;
    }
    const src = path orelse return usageErr(usage);
    const p = at orelse return usageErr(usage);

    var answer: Answer = .{ .out = .init(a) };
    try answer.out.writer.writeAll("[");
    const cb: QueryCb = .{ .ctx = &answer, .feature = Answer.feature };
    switch (try open(io, a, src) orelse return) {
        .chart => |c| c.queryPoint(p[0], p[1], p[2], &cb) catch |e| common.fail(src, e),
        .library => |l| chart.composeQueryPoint(l, p[0], p[1], p[2], &cb) catch |e| common.fail(src, e),
    }
    if (answer.failed) return error.OutOfMemory;
    try answer.out.writer.writeAll(if (answer.n == 0) "]\n" else "\n]\n");
    try give(io, out, answer.out.written());
}

test "an answer is a JSON array, with a name that has a quote" {
    var answer: Answer = .{ .out = .init(std.testing.allocator) };
    defer answer.out.deinit();
    try answer.out.writer.writeAll("[");
    try answer.add("BOYLAT", "{\"OBJNAM\":\"Buoy 7\"}", "a \"b\"");
    try answer.add("DEPARE", "", "US5MD1MC");
    try answer.out.writer.writeAll("\n]");
    const v = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, answer.out.written(), .{});
    defer v.deinit();
    const list = v.value.array.items;
    try std.testing.expectEqual(@as(usize, 2), list.len);
    try std.testing.expectEqualStrings("a \"b\"", list[0].object.get("chart").?.string);
    try std.testing.expectEqualStrings("Buoy 7", list[0].object.get("attributes").?.object.get("OBJNAM").?.string);
}
