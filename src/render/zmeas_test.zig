const std = @import("std");
const s57 = @import("s57");
const portray = @import("portray");
const catalog = @import("catalog");

fn num(tag: []const u8, key: []const u8) f64 {
    const i = std.mem.indexOf(u8, tag, key).? + key.len;
    return std.fmt.parseFloat(f64, tag[i..std.mem.indexOfScalarPos(u8, tag, i, '"').?]) catch unreachable;
}
fn middle(name: []const u8) ?[2]f64 {
    for (catalog.symbols) |s| if (std.mem.eql(u8, s.name, name)) {
        const at = std.mem.indexOf(u8, s.bytes, "class=\"symbolBox") orelse return null;
        const st = std.mem.lastIndexOfScalar(u8, s.bytes[0..at], '<').?;
        const t = s.bytes[st..std.mem.indexOfScalarPos(u8, s.bytes, at, '>').?];
        return .{ num(t, " x=\"") + num(t, " width=\"") / 2, num(t, " y=\"") + num(t, " height=\"") / 2 };
    };
    return null;
}
test "measure" {
    portray.setQuiet(true);
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const dir = std.mem.span(std.c.getenv("MEAS").?);
    var d = try std.Io.Dir.cwd().openDir(io, dir, .{ .iterate = true });
    var it = d.iterate();
    while (try it.next(io)) |e| {
        if (!std.mem.endsWith(u8, e.name, ".000")) continue;
        const bytes = try d.readFileAlloc(io, e.name, a, .unlimited);
        var cell = s57.parseCell(std.heap.page_allocator, bytes) catch |er| { std.debug.print("SKIP {s} {any}\n", .{ e.name, er }); continue; };
        const streams = portray.portrayCell(a, &cell, "") catch |er| { std.debug.print("SKIP {s} {any}\n", .{ e.name, er }); continue; };
        std.debug.print("CELL {s} {d}\n", .{ e.name, cell.params.cscl });
        for (cell.features, 0..) |f, i| {
            if (f.prim != 3 or i >= streams.len) continue;
            const st = streams[i] orelse continue;
            if (std.mem.indexOf(u8, st, "PointInstruction:") == null) continue;
            const parts = try cell.geometryParts(a, f);
            const p = s57.areaRepresentativePoint(a, parts) orelse continue;
            const kx = 111320.0 * @cos(p.lat() * std.math.pi / 180.0);
            const sc = f.attrFloat(133) orelse 0;
            var rest = st;
            while (std.mem.indexOf(u8, rest, "PointInstruction:")) |k| {
                rest = rest[k + 17 ..];
                const n = rest[0 .. std.mem.indexOfAny(u8, rest, ";,") orelse rest.len];
                const m = middle(n) orelse continue;
                std.debug.print("AT {s} {d:.5} {d:.5}\nSIGN {s} {s} {d} {d:.2} {d:.2} {d}", .{ n, p.lon(), p.lat(), e.name, n, f.objl, m[0], m[1], sc });
                for ([_]f64{ 90000, 45000, 22000, 12000, 8000, 5000, 2500, 1250 }) |N| {
                    const q = s57.LonLat.init(p.lon() + m[0] * N / 1000 / kx, p.lat() - m[1] * N / 1000 / 110900.0);
                    // Is the first way out the only one? Count it as out at t<1 on the ray.
                    const in = s57.pointInRingsEvenOdd(q.lon(), q.lat(), parts);
                    var clear = true;
                    var s: f64 = 0.01;
                    while (s < 1) : (s += 0.01) if (!s57.pointInRingsEvenOdd(p.lon() + (q.lon() - p.lon()) * s, p.lat() + (q.lat() - p.lat()) * s, parts)) { clear = false; };
                    std.debug.print(" {s}", .{if (in and clear) "in" else if (in) "re" else "out"});
                }
                std.debug.print("\n", .{});
            }
        }
    }
}
