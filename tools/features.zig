const std = @import("std");
const engine = @import("engine");
const common = @import("common.zig");
const chart = @import("chart"); // streaming ENC_ROOT open + quilted view render

pub fn run(io: std.Io, a: std.mem.Allocator, args: []const [:0]const u8) !void {
    _ = a;
    // GeoJSON of some classes: the features (tile57_enc_features), or one point
    // with its words for each object (tile57_enc_objects).
    const objects = std.mem.eql(u8, args[1], "objects");
    if (args.len < 4) {
        std.debug.print("usage: tile57 {s} <cell.000 | ENC_ROOT> <ACR[,ACR...]>\n", .{args[1]});
        std.process.exit(2);
    }
    engine.portray.setQuiet(true);
    const c = chart.Chart.openPath(args[2], null, false) catch |e| common.fail(args[2], e);
    defer c.deinit();
    const json = ((if (objects) c.objectsJson(args[3]) else c.featuresJson(args[3])) catch |e| common.fail(args[2], e)) orelse {
        std.debug.print("no matching features\n", .{});
        return;
    };
    defer chart.freeBytes(json);
    var stdout = std.Io.File.stdout();
    stdout.writeStreamingAll(io, json) catch {};
    stdout.writeStreamingAll(io, "\n") catch {};
    return;
}
