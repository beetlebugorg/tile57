const std = @import("std");
const engine = @import("engine");
const common = @import("common.zig");
const chart = @import("chart"); // streaming ENC_ROOT open + quilted view render

pub fn run(io: std.Io, a: std.mem.Allocator, args: []const [:0]const u8) !void {
    _ = a;
    // Per-cell metadata JSON (the tile57_chart_cells ABI).
    if (args.len < 3) {
        std.debug.print("usage: tile57 cells <cell.000 | ENC_ROOT>\n", .{});
        std.process.exit(2);
    }
    engine.portray.setQuiet(true);
    const c = chart.Chart.openPath(args[2], null, false) catch |e| common.fail(args[2], e);
    defer c.deinit();
    const json = (c.chartsJson() catch |e| common.fail(args[2], e)) orelse {
        std.debug.print("no cells\n", .{});
        return;
    };
    defer chart.freeBytes(json);
    var stdout = std.Io.File.stdout();
    stdout.writeStreamingAll(io, json) catch {};
    stdout.writeStreamingAll(io, "\n") catch {};
    return;
}
