//! `tile57 water`: how far the water of a baked chart goes from a place, for an
//! effect that must stay on the water, such as the ripple of a touch.

const std = @import("std");
const common = @import("common.zig");
const query = @import("query.zig");
const chart = @import("chart");
const usageErr = common.usageErr;

const usage = "water <chart.pmtiles | baked-dir> --at <lon,lat,zoom> [--distance PX] [--bearing DEG] [--count N] [-o <file>]";

pub fn run(io: std.Io, a: std.mem.Allocator, args: []const [:0]const u8) !void {
    var path: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var at: ?[3]f64 = null;
    var distance: f64 = 64;
    var bearing: f64 = 0;
    var count: usize = 48;
    var f = common.Flags{ .args = args };
    while (f.next()) |arg| {
        const eql = std.mem.eql;
        if (eql(u8, arg, "-o")) {
            out = f.val(arg) orelse return;
        } else if (eql(u8, arg, "--at")) {
            at = query.place(f.val(arg) orelse return) orelse return usageErr("--at needs lon,lat,zoom");
        } else if (eql(u8, arg, "--distance") or eql(u8, arg, "--bearing")) {
            const v = std.fmt.parseFloat(f64, f.val(arg) orelse return) catch return usageErr("--distance and --bearing need a number");
            if (eql(u8, arg, "--bearing")) bearing = v else distance = v;
        } else if (eql(u8, arg, "--count")) {
            count = f.int(usize, arg) orelse return;
            if (count < 1 or count > 720) return usageErr("--count is 1 to 720");
        } else if (arg.len > 0 and arg[0] == '-') {
            return usageErr("unknown flag");
        } else path = arg;
    }
    const src = path orelse return usageErr(usage);
    const p = at orelse return usageErr(usage);
    const far = try a.alloc(f32, count);
    switch (try query.open(io, a, src) orelse return) {
        .chart => |c| c.waterAround(p[0], p[1], p[2], distance, bearing, far) catch |e| common.fail(src, e),
        .library => |l| chart.composeWaterAround(l, p[0], p[1], p[2], distance, bearing, far) catch |e| common.fail(src, e),
    }
    var text: std.Io.Writer.Allocating = .init(a);
    for (far, 0..) |v, i| try text.writer.print("{s}{d:.1}", .{ if (i == 0) "" else " ", v });
    try text.writer.writeAll("\n");
    try query.give(io, out, text.written());
}
