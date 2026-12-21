//! Bake BSB/KAP sheets to files: the raster twin of `bake.chartsToFiles`.
//! The sheets come from disk (`sheetsToFiles`) or from a .zip (`zipSheets`).
//! Each sheet bakes on a worker thread with a deep stack, and the ownership
//! partition goes beside the archives when at least one sheet bakes.

const std = @import("std");
const builtin = @import("builtin");
const chart = @import("chart.zig");
const raster = @import("raster");
const compose = @import("compose");
const zipsrc = @import("zipsrc");

/// The largest a single raster sheet may claim to expand to. A KAP runs to
/// tens of megabytes; the cap makes a bad header fail instead of allocating.
pub const max_sheet_bytes: u64 = 512 << 20;

/// One raster bake in flight, shared by its workers.
const Job = struct {
    next: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    done: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
    cancel: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// Sheet paths, or, when `zip` is set, names of entries inside it.
    in: []const []const u8,
    out: []const []const u8,
    ok: []bool,
    /// The archive the sheets are read out of, or null to read from disk.
    zip: ?*const zipsrc.Archive = null,
    progress: chart.BakeProgress,
    label: chart.BakeLabel,
    ctx: ?*anyopaque,
};

/// Bake the sheets at `in_paths` to the archives at `out_paths`, with up to
/// `workers` threads (at most 8). `progress` can stop the bake; `label` names
/// each finished sheet by its index. Returns the count of sheets baked. A
/// sheet that does not bake is left out, and the bake goes on.
pub fn sheetsToFiles(io: std.Io, in_paths: []const []const u8, out_paths: []const []const u8, workers: usize, progress: chart.BakeProgress, progress_ctx: ?*anyopaque, label: chart.BakeLabel) usize {
    return run(io, null, in_paths, out_paths, workers, progress, progress_ctx, label);
}

/// `sheetsToFiles` with the sheets read out of the .zip `arc`. `names` are
/// entry names in the archive.
pub fn zipSheets(io: std.Io, arc: *const zipsrc.Archive, names: []const []const u8, out_paths: []const []const u8, workers: usize, progress: chart.BakeProgress, progress_ctx: ?*anyopaque, label: chart.BakeLabel) usize {
    return run(io, arc, names, out_paths, workers, progress, progress_ctx, label);
}

fn run(io: std.Io, arc: ?*const zipsrc.Archive, in: []const []const u8, out: []const []const u8, workers: usize, progress: chart.BakeProgress, ctx: ?*anyopaque, label: chart.BakeLabel) usize {
    const n = @min(in.len, out.len);
    if (n == 0) return 0;
    const a = std.heap.c_allocator;
    const ok = a.alloc(bool, n) catch return 0;
    defer a.free(ok);
    @memset(ok, false);

    var job = Job{ .in = in[0..n], .out = out[0..n], .ok = ok, .zip = arc, .progress = progress, .label = label, .ctx = ctx };
    // A worker holds one whole sheet, so `workers` is a MEMORY bound.
    //
    // EVERY worker is a thread of ours, and the calling thread only waits.
    // The warp of an ocean sheet (about 180 megapixels) needs a deep stack,
    // and a host pool thread can have a small one (libdispatch gives 512 KB).
    const stack = 16 * 1024 * 1024;
    var threads: [8]std.Thread = undefined;
    var spawned: usize = 0;
    // A single-threaded build (wasm) cannot spawn, so the caller does the work.
    if (!builtin.single_threaded) {
        const want = @min(@max(workers, 1), @min(threads.len, n));
        while (spawned < want) : (spawned += 1) {
            threads[spawned] = std.Thread.spawn(.{ .stack_size = stack }, worker, .{&job}) catch break;
        }
    }
    if (spawned == 0) worker(&job);
    for (threads[0..spawned]) |t| t.join();

    var baked: usize = 0;
    for (ok) |o| {
        if (o) baked += 1;
    }
    // The ownership partition, beside the archives, as the ENC bake writes
    // one. Without it, each open builds the quilt again in memory.
    if (baked > 0) writePartition(io, job.out, ok);
    return baked;
}

/// One sheet: read, warp, write. It decodes whole plus the pyramid it warps
/// into, so it takes libc's allocator and frees all before the next sheet.
fn bakeOne(io: std.Io, job: *Job, i: usize) void {
    const a = std.heap.c_allocator;
    const stem = std.fs.path.stem(std.fs.path.basename(job.in[i]));
    const kap = blk: {
        if (job.zip) |z| {
            const idx = z.find(job.in[i]) orelse return;
            break :blk z.readAlloc(a, io, idx, max_sheet_bytes) catch return;
        }
        break :blk std.Io.Dir.cwd().readFileAlloc(io, job.in[i], a, .unlimited) catch return;
    };
    defer a.free(kap);
    const baked = raster.bakebsb.bakeBytes(a, kap, stem) catch return;
    defer a.free(baked.bytes);
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = job.out[i], .data = baked.bytes }) catch return;
    job.ok[i] = true;
}

fn worker(job: *Job) void {
    const a = std.heap.c_allocator;
    // Its own std.Io: a worker must not share the caller's.
    const threaded = a.create(std.Io.Threaded) catch return;
    threaded.* = .init(a, .{});
    defer {
        threaded.deinit();
        a.destroy(threaded);
    }
    const io = threaded.io();
    while (true) {
        if (job.cancel.load(.monotonic)) return; // a peer's progress callback said stop
        const i = job.next.fetchAdd(1, .monotonic);
        if (i >= job.in.len) return;
        bakeOne(io, job, i);
        if (job.label) |lb| lb(job.ctx, @intCast(i));
        const d = job.done.fetchAdd(1, .monotonic) + 1;
        if (job.progress) |cb| {
            if (!cb(job.ctx, d, @intCast(job.in.len))) {
                job.cancel.store(true, .monotonic);
                return;
            }
        }
    }
}

/// Build the quilt over the archives just written, and write it beside them.
/// Best effort: a library with no partition still draws, only slower.
fn writePartition(io: std.Io, out_list: []const []const u8, ok: []const bool) void {
    const gpa = std.heap.c_allocator;
    var charts = std.ArrayList(*raster.RasterChart).empty;
    defer {
        for (charts.items) |rc| {
            rc.close();
            gpa.destroy(rc);
        }
        charts.deinit(gpa);
    }
    var archives = std.ArrayList(compose.ChartArchive).empty;
    defer archives.deinit(gpa);

    var dir: []const u8 = "";
    for (out_list, ok) |path, good| {
        if (!good) continue;
        const pz = gpa.dupeSentinel(u8, path, 0) catch continue;
        defer gpa.free(pz);
        const opened = raster.RasterChart.open(io, gpa, pz, null) catch continue;
        const rc = gpa.create(raster.RasterChart) catch continue;
        rc.* = opened;
        charts.append(gpa, rc) catch continue;
        // One directory per chart, so the library is the directory above.
        if (dir.len == 0) {
            const own = std.fs.path.dirname(path) orelse continue;
            dir = std.fs.path.dirname(own) orelse own;
        }
        const rd = rc.pmtilesReader() orelse continue;
        const cov = rc.decodedCoverage() orelse continue;
        archives.append(gpa, .{ .reader = rd, .cov = cov }) catch continue;
    }
    if (archives.items.len == 0 or dir.len == 0) return;

    const src = (compose.ComposeSource.openRasters(gpa, archives.items, null) catch return) orelse return;
    defer src.deinit();
    const bytes = src.serializePartition(gpa) catch return;
    defer gpa.free(bytes);
    const path = std.fs.path.join(gpa, &.{ dir, "partition.tpart" }) catch return;
    defer gpa.free(path);
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes }) catch {};
}
