const std = @import("std");
const chart = @import("chart");
const render = @import("render");
fn now() i128 {
    var ts: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i128, ts.sec) * 1_000_000_000 + ts.nsec;
}
pub fn run(io: std.Io, a: std.mem.Allocator, args: []const [:0]const u8) !void {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, args[2], a, .unlimited);
    const zoom = try std.fmt.parseFloat(f64, args[3]);
    const w = try std.fmt.parseInt(u32, args[4], 10);
    const h = try std.fmt.parseInt(u32, args[5], 10);
    const n = try std.fmt.parseInt(usize, args[6], 10);
    const out: render.pixel.Output = if (std.mem.eql(u8, args[7], "png")) .png else .ppm;
    const c = try chart.Chart.openBytes(bytes, .auto, null);
    var s: render.resolve.Settings = .{};
    s.size_scale = 2;
    s.show_overscale = false;
    for (0..n) |i| {
        const t = now();
        const p = try c.renderView(-76.485 + @as(f64, @floatFromInt(i % 5)) * 0.0003, 38.975, zoom, w, h, .day, &s, out, null);
        const d = now() - t;
        std.debug.print("{d:.1} ms {x}\n", .{ @as(f64, @floatFromInt(d)) / 1e6, std.hash.Wyhash.hash(0, p) });
        chart.freeBytes(p);
    }
}
