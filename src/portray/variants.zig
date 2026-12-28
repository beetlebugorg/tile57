//! The passes of a chart for the tiles: the common one, and one for each
//! setting that a reader of the tiles can change. They run side by side.

const std = @import("std");
const s57 = @import("s57");
const adapter = @import("s101").adapter;
const rank = @import("rank");
const portray = @import("portray.zig");
const Context = portray.Context;
const pass = @import("pass.zig");
const unmapped = @import("unmapped.zig");
const Dangers = @import("dangers.zig").Dangers;

/// A cell's default portrayal plus its display-variant passes. `plain` is the
/// PlainBoundaries=true pass over AREA features only (S-52 §8.6.1 boundary
/// symbolization); `simplified` is the SimplifiedSymbols=true pass over (non-
/// SOUNDG) POINT features only (§11.2.2). Both are indexed by cell.features index
/// and non-null only for the relevant feature kind; either may be null if its pass
/// failed (the axis then degrades to the default/common pass downstream).
pub const CellPortrayal = struct {
    base: []const ?[]const u8,
    plain: ?[]const ?[]const u8 = null,
    simplified: ?[]const ?[]const u8 = null,
    /// FullLightLines=true pass over sectored-light points only (S-52 §12.2.4
    /// full-length sector legs); the sect tag's variant axis.
    lights: ?[]const ?[]const u8 = null,
    /// One pass per non-English featureName language the chart states, with
    /// PreferredLanguage set to it, so GetFeatureName returns that language's
    /// name where a feature has one. Empty when every name is English. Only the
    /// label text differs from `base`, which is what scene bakes as the
    /// per-language text twin.
    national: []const LangStreams = &.{},
    /// The outcomes of the danger rules, by feature index (see s57.danger).
    dangers: ?[]const s57.danger.Entry = null,
};

/// A portrayal pass and the language it was run for.
pub const LangStreams = struct {
    lang: []const u8,
    streams: []const ?[]const u8,
};

/// Portray a cell three ways so the client can toggle boundary style (areas) and
/// point-symbol style (points) live: the default pass, a PlainBoundaries pass over
/// only the area features, and a SimplifiedSymbols pass over only the point
/// features. The variant passes portray only the geometry kind whose display they
/// vary (areas for bnd, points for pts) — lines/soundings never read either
/// override — so the extra rule evaluation is bounded to the relevant features.
pub fn portrayCellVariants(arena: std.mem.Allocator, cell: *const s57.Cell, rules_dir: []const u8) !CellPortrayal {
    return portrayCellVariantsAdapted(arena, cell, try adapter.adaptCell(arena, cell), rules_dir);
}

/// Like `portrayCellVariants` but over a PRE-BUILT adapted set — the native-S-101
/// entry point. A native cell's features already carry S-101 class + attribute
/// records (`s101.native`), so this bypasses `adapter.adaptCell` entirely: the
/// dedup / three-variant machinery is identical, only the adaptation source differs.
pub fn portrayCellVariantsAdapted(arena: std.mem.Allocator, cell: *const s57.Cell, all: []const adapter.Adapted, rules_dir: []const u8) !CellPortrayal {
    const adapted = try zonesForEachContour(arena, all);
    // Partition the adapted features by the variant they can contribute. "Surface"
    // → the plain-boundary variant; "Point" → the simplified-symbol variant
    // (SOUNDG is already excluded from `adapted`, and "Curve" varies under neither).
    var areas = std.ArrayList(adapter.Adapted).empty;
    var points = std.ArrayList(adapter.Adapted).empty;
    // The sectored lights alone: LightSectored is the one rule that reads
    // FullLightLines, so the variant pass is bounded to the features whose
    // legs it lengthens.
    var lights = std.ArrayList(adapter.Adapted).empty;
    for (adapted) |ad| {
        if (std.mem.eql(u8, ad.primitive, "Surface")) {
            try areas.append(arena, ad);
        } else if (std.mem.eql(u8, ad.primitive, "Point")) {
            try points.append(arena, ad);
            if (std.mem.eql(u8, ad.code, "LightSectored")) try lights.append(arena, ad);
        }
    }

    // DistanceMark asks for its structure, which can be a line or an area. That
    // structure is in the point pass too, and its stream is removed after it.
    const points_len = points.items.len;
    for (adapted) |ad| {
        if (!std.mem.eql(u8, ad.primitive, "Point") and hasDistanceMark(cell, ad)) try points.append(arena, ad);
    }

    // Each pass has its own Lua state and its own results, so the passes run side by
    // side. The largest ones are the first: the common pass and those of the languages.
    const langs = try adapter.languages(arena, adapted);
    var jobs = std.ArrayList(Job).empty;
    // The pass of the dangers is the longest one of a chart with many rocks: it
    // runs the rules up to six times for each. Each run is alone in the rules, so
    // the pass goes in parts, one for each thread.
    const dangers = try Dangers.prepare(arena, cell, adapted);
    const danger_parts = if (@import("builtin").single_threaded) 1 else @max(@min(portray.pass_threads, MAX_PASS_THREADS + 1, dangers.count() / MIN_DANGER_PART), 1);
    try jobs.ensureTotalCapacity(arena, 4 + langs.len + danger_parts);
    jobs.appendAssumeCapacity(.{ .work = .{ .streams = .{ .adapted = adapted, .ctx = Context.bake, .unmapped = .all } } });
    const first_lang = jobs.items.len;
    for (langs) |lang| {
        var job: Job = .{ .work = .{ .language = adapted }, .lang = lang };
        if (lang.len >= job.lang_z.len) continue;
        @memcpy(job.lang_z[0..lang.len], lang);
        job.lang_z[lang.len] = 0;
        jobs.appendAssumeCapacity(job);
    }
    const last_lang = jobs.items.len;
    for (0..danger_parts) |k| jobs.appendAssumeCapacity(.{ .work = .{ .dangers = .{ .all = &dangers, .k = k, .of = danger_parts } } });
    const plain: ?usize = if (areas.items.len > 0 or unmapped.hasUnmappedArea(cell)) jobs.items.len else null;
    if (plain != null) jobs.appendAssumeCapacity(.{ .work = .{ .streams = .{
        .adapted = areas.items,
        .ctx = Context.bake.with(.{ .plain_boundaries = true }),
        .unmapped = .areas,
    } } });
    const simplified: ?usize = if (points_len > 0) jobs.items.len else null;
    if (simplified != null) jobs.appendAssumeCapacity(.{ .work = .{ .streams = .{
        .adapted = points.items,
        .ctx = Context.bake.with(.{ .simplified_symbols = true }),
    } } });
    const full: ?usize = if (lights.items.len > 0) jobs.items.len else null;
    if (full != null) jobs.appendAssumeCapacity(.{ .work = .{ .streams = .{
        .adapted = lights.items,
        .ctx = Context.bake.with(.{ .full_light_lines = true }),
    } } });
    try runJobs(arena, cell, rules_dir, jobs.items);

    var cp = CellPortrayal{ .base = jobs.items[0].streams, .dangers = dangers.finish() };
    if (plain) |i| cp.plain = jobs.items[i].streams;
    if (simplified) |i| {
        const streams = jobs.items[i].streams;
        for (points.items[points_len..]) |ad| streams[ad.feature_index] = null;
        cp.simplified = streams;
    }
    if (full) |i| cp.lights = jobs.items[i].streams;
    // One pass per language the chart states. The catalogue compares
    // featureName.language against PreferredLanguage, so each pass picks that
    // language's name and leaves every other instruction as it was.
    if (last_lang > first_lang) {
        const passes = try arena.alloc(LangStreams, last_lang - first_lang);
        for (passes, jobs.items[first_lang..last_lang]) |*p, job| p.* = .{ .lang = job.lang, .streams = job.streams };
        cp.national = passes;
    }
    return cp;
}

/// True when `ad` names a distance mark as its equipment.
fn hasDistanceMark(cell: *const s57.Cell, ad: adapter.Adapted) bool {
    for (cell.features[ad.feature_index].frefs) |fr| {
        if (fr.rind != 2) continue;
        const k = cell.featureIndexByFoid(fr.lnam) orelse continue;
        if (cell.features[k].objl == s57.OBJL_DISMAR) return true;
    }
    return false;
}

/// `adapted` with no depth range on the zones of bathymetric data quality. The
/// rule draws a zone only when the safety contour is in its range, and the
/// safety contour of the bake is fixed. The tiles keep each zone with its range
/// (FeatureMeta.zone), and the display tests the safety contour of the mariner.
fn zonesForEachContour(arena: std.mem.Allocator, adapted: []const adapter.Adapted) ![]const adapter.Adapted {
    const out = try arena.dupe(adapter.Adapted, adapted);
    for (out) |*ad| {
        if (!std.mem.eql(u8, ad.code, "QualityOfBathymetricData")) continue;
        var simple = std.ArrayList(adapter.NameVal).empty;
        for (ad.root.simple) |at| {
            if (std.mem.eql(u8, at.name, "depthRangeMinimumValue") or std.mem.eql(u8, at.name, "depthRangeMaximumValue")) continue;
            try simple.append(arena, at);
        }
        ad.root.simple = simple.items;
    }
    return out;
}

// ---- the passes side by side ----------------------------------------------

/// One pass of the rules over a chart, with its result.
const Job = struct {
    work: union(enum) {
        /// The features of `adapted` with the settings `ctx`, and with `unmapped`
        /// the drawings of the classes that S-101 does not have.
        streams: struct { adapted: []const adapter.Adapted, ctx: Context, unmapped: ?unmapped.UnmappedOf = null },
        /// The common pass with the names in the language `lang`.
        language: []const adapter.Adapted,
        /// Part `k` of `of` parts of the pass of the dangers.
        dangers: struct { all: *const Dangers, k: usize, of: usize },
    },
    lang: []const u8 = "",
    lang_z: [16]u8 = undefined,
    streams: []?[]const u8 = &.{},
    failed: ?anyerror = null,

    fn run(job: *Job, arena: std.mem.Allocator, cell: *const s57.Cell, rules_dir: []const u8) void {
        job.make(arena, cell, rules_dir) catch |e| {
            job.failed = e;
        };
    }

    fn make(job: *Job, arena: std.mem.Allocator, cell: *const s57.Cell, rules_dir: []const u8) !void {
        switch (job.work) {
            .streams => |w| {
                const streams = try pass.runAdapted(arena, cell, w.adapted, rules_dir, w.ctx);
                job.streams = if (w.unmapped) |which| try unmapped.drawUnmapped(arena, cell, streams, w.ctx, which) else streams;
            },
            .language => |adapted| {
                const z: [:0]const u8 = job.lang_z[0..job.lang.len :0];
                job.streams = try portray.portrayCellWithAdapted(arena, cell, adapted, rules_dir, Context.bake.with(.{ .preferred_language = z }));
            },
            .dangers => |w| try w.all.rules(arena, w.k, w.of, rules_dir),
        }
    }
};

const JobQueue = struct {
    jobs: []Job,
    next: std.atomic.Value(usize) = .init(0),
    arena: std.mem.Allocator,
    cell: *const s57.Cell,
    rules_dir: []const u8,

    /// `own` is the allocator of this thread for the jobs that it takes.
    fn work(q: *JobQueue, own: std.mem.Allocator) void {
        while (true) {
            const i = q.next.fetchAdd(1, .monotonic);
            if (i >= q.jobs.len) return;
            q.jobs[i].run(own, q.cell, q.rules_dir);
        }
    }

    /// A thread beside the caller. Its results stay, so its arena has no end of
    /// its own: the memory goes back with the arena of the chart.
    fn beside(q: *JobQueue) void {
        var own = std.heap.ArenaAllocator.init(q.arena);
        q.work(own.allocator());
    }
};

/// Runs each job, on `pass_threads` threads at most, and gives the first error
/// in the order of the jobs. The results do not depend on the count of threads.
fn runJobs(arena: std.mem.Allocator, cell: *const s57.Cell, rules_dir: []const u8, jobs: []Job) !void {
    var q = JobQueue{ .jobs = jobs, .arena = arena, .cell = cell, .rules_dir = rules_dir };
    var threads: [MAX_PASS_THREADS]std.Thread = undefined;
    var spawned: usize = 0;
    // The comptime side prunes the spawn on a build with one thread (wasm).
    if (!@import("builtin").single_threaded) {
        const beside = @min(@min(portray.pass_threads, jobs.len), threads.len + 1) -| 1;
        while (spawned < beside) : (spawned += 1) {
            threads[spawned] = rank.spawn(.{}, JobQueue.beside, .{&q}) catch break;
        }
    }
    q.work(arena);
    for (threads[0..spawned]) |t| t.join();
    for (jobs) |job| if (job.failed) |e| return e;
}

/// The most threads beside the caller for the passes of one chart.
const MAX_PASS_THREADS = 7;

/// The fewest runs of a part of the pass of the dangers. A part has a Lua state
/// of its own, with the rules loaded, so a small part costs more than it saves.
const MIN_DANGER_PART = 64;
