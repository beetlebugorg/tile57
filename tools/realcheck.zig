//! `realcheck` reads real chart files and reports one line for each file. It
//! is the driver of the real-data sweep: run it with two builds over the same
//! files, and compare the output. The files come only from the command line;
//! a folder argument is walked for files of the kind.
//!
//!   tile57 realcheck archives <file.pmtiles | dir>...
//!       Open each archive, walk its directories, and decode one tile for each
//!       directory entry (a run of tiles shares one body).
//!       Line: OK <tiles> <path> | FAIL <error> <path>
//!   tile57 realcheck kaps <file.kap | dir>...
//!       Decode the header and the raster of each BSB/KAP sheet.
//!       Line: OK <w>x<h> <pixel hash> <path> | FAIL <error> <path>
//!   tile57 realcheck mbtiles <file.mbtiles | dir>... [--sample N]
//!       Print the metadata, then read N tiles (default 2000) at fixed
//!       pseudo-random places inside the bounds, over every zoom.
//!       Lines: META ... <path> and SAMPLE n= hits= misses= fails= hash= <path>
//!
//! Each line goes to stdout in one write, so parallel runs do not mix lines.
//! The exit status is 1 when any file fails, and 0 otherwise.

const std = @import("std");
const engine = @import("engine");
const raster = @import("raster");
const common = @import("common.zig");
const usageErr = common.usageErr;

const Kind = enum { archives, kaps, mbtiles };

pub fn run(io: std.Io, a: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len < 4) return usageErr("realcheck needs a kind (archives | kaps | mbtiles) and at least one path");
    const kind = std.meta.stringToEnum(Kind, args[2]) orelse return usageErr("realcheck kind must be archives, kaps, or mbtiles");
    var sample: u32 = 2000;
    var paths = std.ArrayList([]const u8).empty;
    var i: usize = 3;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--sample") and i + 1 < args.len) {
            sample = std.fmt.parseInt(u32, args[i + 1], 10) catch return usageErr("bad --sample");
            i += 1;
            continue;
        }
        try collect(io, a, args[i], ext(kind), &paths);
    }
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);

    var failed = false;
    for (paths.items) |path| {
        var st = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer st.deinit();
        const ok = switch (kind) {
            .archives => archive(io, st.allocator(), path),
            .kaps => kap(io, st.allocator(), path),
            .mbtiles => mbtiles(io, st.allocator(), path, sample),
        };
        if (!ok) failed = true;
    }
    if (failed) std.process.exit(1);
}

fn ext(kind: Kind) []const u8 {
    return switch (kind) {
        .archives => ".pmtiles",
        .kaps => ".kap",
        .mbtiles => ".mbtiles",
    };
}

/// Add `arg` when it is a file, or each file under it with the extension
/// `suffix` (any case) when it is a folder.
fn collect(io: std.Io, a: std.mem.Allocator, arg: []const u8, suffix: []const u8, out: *std.ArrayList([]const u8)) !void {
    var d = std.Io.Dir.cwd().openDir(io, arg, .{ .iterate = true }) catch {
        try out.append(a, arg);
        return;
    };
    defer d.close(io);
    var walker = try d.walk(a);
    defer walker.deinit();
    while (try walker.next(io)) |e| {
        if (e.kind != .file) continue;
        if (e.path.len < suffix.len) continue;
        if (!std.ascii.eqlIgnoreCase(e.path[e.path.len - suffix.len ..], suffix)) continue;
        try out.append(a, try std.fs.path.join(a, &.{ arg, e.path }));
    }
}

/// Write one line to stdout in one call.
fn line(io: std.Io, a: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.allocPrint(a, fmt ++ "\n", args) catch return;
    std.Io.File.stdout().writeStreamingAll(io, s) catch {};
}

// ---- archives ---------------------------------------------------------------

fn archive(io: std.Io, a: std.mem.Allocator, path: []const u8) bool {
    if (decodeArchive(io, a, path)) |n| {
        line(io, a, "OK {d} {s}", .{ n, path });
        return true;
    } else |e| {
        line(io, a, "FAIL {s} {s}", .{ @errorName(e), path });
        return false;
    }
}

fn decodeArchive(io: std.Io, a: std.mem.Allocator, path: []const u8) !usize {
    const data = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .unlimited);
    var r = try engine.pmtiles.Reader.init(a, data);
    // The root directory decodes on the first tile probe.
    _ = try r.getCompressed(0, 0, 0);
    var n: usize = 0;
    try walk(&r, a, r.root, &n, 0);
    return n;
}

fn walk(rd: *engine.pmtiles.Reader, a: std.mem.Allocator, dir: []const engine.pmtiles.Entry, n: *usize, depth: u8) !void {
    if (depth > 4) return error.BadDirectory;
    for (dir) |e| {
        if (e.run_length == 0) {
            const lo = rd.header.leaf_dir_offset;
            if (e.offset > rd.header.leaf_dir_length or e.length > rd.header.leaf_dir_length - e.offset) return error.BadDirectory;
            const raw0 = rd.bytes[@intCast(lo + e.offset)..][0..@intCast(e.length)];
            const raw = if (rd.header.internal_compression == .gzip) try engine.gzip.decompress(a, raw0, engine.gzip.max_directory) else raw0;
            const leaf = try engine.pmtiles.deserializeDir(a, raw);
            try walk(rd, a, leaf, n, depth + 1);
            continue;
        }
        const zxy = engine.pmtiles.tileIdToZxy(e.tile_id) orelse return error.BadDirectory;
        var tmp = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer tmp.deinit();
        const ta = tmp.allocator();
        const tile = (try rd.getTile(ta, zxy.z, zxy.x, zxy.y)) orelse return error.MissingTile;
        if (rd.header.tile_type == .mlt) {
            _ = try engine.mlt.decode(ta, tile);
        } else if (rd.header.tile_type == .mvt) {
            _ = try engine.mvt.decode(ta, tile);
        }
        n.* += 1;
    }
}

// ---- KAP sheets -------------------------------------------------------------

fn kap(io: std.Io, a: std.mem.Allocator, path: []const u8) bool {
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, a, .unlimited) catch |e| {
        line(io, a, "FAIL {s} {s}", .{ @errorName(e), path });
        return false;
    };
    var c = raster.bsb.decode(std.heap.page_allocator, bytes) catch |e| {
        line(io, a, "FAIL {s} {s}", .{ @errorName(e), path });
        return false;
    };
    defer c.deinit();
    line(io, a, "OK {d}x{d} {x} {s}", .{ c.header.width, c.header.height, std.hash.Wyhash.hash(0, c.pixels), path });
    return true;
}

// ---- MBTiles ----------------------------------------------------------------

fn mbtiles(io: std.Io, a: std.mem.Allocator, path: []const u8, want: u32) bool {
    const pz = a.dupeSentinel(u8, path, 0) catch return false;
    var r = raster.mbtiles.Reader.open(std.heap.page_allocator, pz, null) catch |e| {
        line(io, a, "FAIL {s} {s}", .{ @errorName(e), path });
        return false;
    };
    defer r.close();
    const m = r.meta;
    line(io, a, "META z{d}..{d} enc={s} scheme={s} size={d} bounds={d:.6},{d:.6},{d:.6},{d:.6} {s}", .{ m.min_zoom, m.max_zoom, @tagName(m.encoding), @tagName(m.scheme), m.tile_size, m.west, m.south, m.east, m.north, path });
    var prng = std.Random.DefaultPrng.init(57);
    const rnd = prng.random();
    var hits: u32 = 0;
    var misses: u32 = 0;
    var fails: u32 = 0;
    var h: u64 = 0;
    const nz: u32 = if (m.max_zoom >= m.min_zoom) @as(u32, m.max_zoom) - m.min_zoom + 1 else 1;
    var i: u32 = 0;
    while (i < want) : (i += 1) {
        const z: u8 = @intCast(@min(30, m.min_zoom + i % nz));
        const lon = m.west + rnd.float(f64) * (m.east - m.west);
        const lat = std.math.clamp(m.south + rnd.float(f64) * (m.north - m.south), -85.05112878, 85.05112878);
        const span: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));
        const fx = (lon + 180.0) / 360.0 * span;
        const lr = std.math.degreesToRadians(lat);
        const fy = (1.0 - @log(@tan(lr) + 1.0 / @cos(lr)) / std.math.pi) / 2.0 * span;
        if (!std.math.isFinite(fx) or !std.math.isFinite(fy)) {
            misses += 1;
            continue;
        }
        const x: u32 = @intFromFloat(std.math.clamp(fx, 0, span - 1));
        const y: u32 = @intFromFloat(std.math.clamp(fy, 0, span - 1));
        const t = r.tile(std.heap.page_allocator, z, x, y) catch {
            fails += 1;
            continue;
        };
        if (t) |b| {
            hits += 1;
            h ^= std.hash.Wyhash.hash(i, b);
            std.heap.page_allocator.free(b);
        } else misses += 1;
    }
    line(io, a, "SAMPLE n={d} hits={d} misses={d} fails={d} hash={x} {s}", .{ want, hits, misses, fails, h, path });
    return fails == 0;
}
