const std = @import("std");
const common = @import("common.zig");
const engine = @import("engine");

// Thin gaps between neighbours: walk every tile, and cut the areas of group 1 of
// S-57 (the skin of the earth) with one scan line for each display pixel. These
// areas cover the ground one time, so a gap or an overlap of less than MAX units
// between two of them comes from the way the tile was made, and not from the
// chart. The low zooms have a gap too where the bake drops a very small area.
const MAX = 24.0;
const SKIN = [_][]const u8{ "DEPARE", "DRGARE", "FLODOC", "HULKES", "LNDARE", "PONTON", "UNSARE" };

const Sum = struct { tiles: usize = 0, points: usize = 0, gaps: usize = 0, gap_len: f64 = 0, overs: usize = 0, over_len: f64 = 0, crossings: usize = 0 };

pub fn run(io: std.Io, a: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len < 3) {
        std.debug.print("usage: tile57 audit-gaps <file.pmtiles>...\n", .{});
        std.process.exit(2);
    }
    var sums: [32]Sum = @splat(.{});
    var bytes_total: usize = 0;
    for (args[2..]) |path| {
        const data = common.readFile(io, a, path);
        bytes_total += data.len;
        var r = try engine.pmtiles.Reader.init(a, data);
        defer r.deinit();
        var ids = std.ArrayList(u64).empty;
        _ = try r.getCompressed(0, 0, 0); // reads the root directory
        try walk(&r, a, r.root, &ids);
        var scratch = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
        defer scratch.deinit();
        for (ids.items) |tid| {
            const at = engine.pmtiles.tileIdToZxy(tid) orelse continue;
            _ = scratch.reset(.retain_capacity);
            const s = scratch.allocator();
            const bytes = (r.getTile(s, at.z, at.x, at.y) catch continue) orelse continue;
            const layers = if (r.header.tile_type == .mlt) try engine.mlt.decode(s, bytes) else try engine.mvt.decode(s, bytes);
            const sum = &sums[at.z];
            sum.tiles += 1;
            for (layers) |l| for (l.features) |f| for (f.parts) |p| {
                sum.points += p.len;
            };
            for (layers) |l| if (std.mem.eql(u8, l.name, "areas")) try cut(s, l.features, sum);
        }
    }
    std.debug.print("{d} files, {d} bytes\nzoom  tiles   points   edges     gaps  %edges  mean px    overlaps  mean px\n", .{ args.len - 2, bytes_total });
    for (sums, 0..) |x, z| if (x.tiles > 0) {
        const c: f64 = @floatFromInt(@max(1, x.crossings));
        std.debug.print("{d:>4} {d:>6} {d:>8} {d:>7} {d:>8}  {d:>5.1}  {d:>6.3}    {d:>8}  {d:>6.3}\n", .{ z, x.tiles, x.points, x.crossings, x.gaps, 100 * @as(f64, @floatFromInt(x.gaps)) / c, x.gap_len / 8 / @as(f64, @floatFromInt(@max(1, x.gaps))), x.overs, x.over_len / 8 / @as(f64, @floatFromInt(@max(1, x.overs))) });
    };
}

fn walk(r: *engine.pmtiles.Reader, a: std.mem.Allocator, dir: []const engine.pmtiles.Entry, out: *std.ArrayList(u64)) !void {
    for (dir) |e| {
        if (e.run_length == 0) {
            const raw0 = r.bytes[@intCast(r.header.leaf_dir_offset + e.offset)..][0..e.length];
            const raw = if (r.header.internal_compression == .gzip) try engine.gzip.decompress(a, raw0, engine.gzip.max_directory) else raw0;
            try walk(r, a, try engine.pmtiles.deserializeDir(a, raw), out);
            continue;
        }
        var k: u64 = 0;
        while (k < e.run_length) : (k += 1) try out.append(a, e.tile_id + k);
    }
}

fn cut(a: std.mem.Allocator, features: anytype, sum: *Sum) !void {
    var y: f64 = 4.5;
    while (y < 4096) : (y += 8) {
        var spans = std.ArrayList([2]f64).empty;
        next: for (features) |f| {
            const class = for (f.properties) |p| {
                if (std.mem.eql(u8, p.key, "class")) break switch (p.value) {
                    .string => |s| s,
                    else => continue :next,
                };
            } else continue;
            for (SKIN) |s| {
                if (std.mem.eql(u8, s, class)) break;
            } else continue;
            var xs = std.ArrayList(f64).empty;
            for (f.parts) |ring| for (ring, 0..) |p, i| {
                const q = ring[(i + 1) % ring.len];
                const py: f64 = @floatFromInt(p.y);
                const qy: f64 = @floatFromInt(q.y);
                if ((py > y) == (qy > y)) continue;
                const px: f64 = @floatFromInt(p.x);
                const qx: f64 = @floatFromInt(q.x);
                try xs.append(a, px + (qx - px) * (y - py) / (qy - py));
            };
            std.mem.sort(f64, xs.items, {}, std.sort.asc(f64));
            var i: usize = 0;
            while (i + 1 < xs.items.len) : (i += 2) try spans.append(a, .{ xs.items[i], xs.items[i + 1] });
        }
        std.mem.sort([2]f64, spans.items, {}, struct {
            fn less(_: void, l: [2]f64, r: [2]f64) bool {
                return l[0] < r[0];
            }
        }.less);
        var end: ?f64 = null;
        for (spans.items) |s| {
            if (end) |e| {
                const d = s[0] - e;
                if (e > 0 and e < 4096 and @abs(d) < MAX) {
                    sum.crossings += 1;
                    if (d > 0.05) {
                        sum.gaps += 1;
                        sum.gap_len += d;
                    } else if (d < -0.05) {
                        sum.overs += 1;
                        sum.over_len -= d;
                    }
                }
                end = @max(e, s[1]);
            } else end = s[1];
        }
    }
}
