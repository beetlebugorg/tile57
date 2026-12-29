//! The pass of the dangers: the rules run for each outcome that a rock, a
//! wreck, or an obstruction can have with the settings of a mariner.

const std = @import("std");
const s57 = @import("s57");
const adapter = @import("s101").adapter;
const host = @import("host.zig");
const Ctx = host.Ctx;
const dispatch = @import("dispatch.zig");
const pass = @import("pass.zig");

/// Run the rules one time for each outcome of each danger, in one pass.
/// `prepare` lists the runs, `rules` makes them, in parts when the caller has
/// threads for them, and `finish` gives each danger its outcome. The
/// settings of a run are on the side of the depths of the feature that gives
/// the outcome, so the rules make each choice and this code makes none.
pub const Dangers = struct {
    cell: *const s57.Cell,
    adapted: []const adapter.Adapted,
    out: []s57.danger.Entry,
    /// For each feature of the cell that is a danger with a choice: the place
    /// of its first run in the results. Dangers of one kind share their runs.
    first_run: []const usize,
    /// The accessors of the rules. `ctx.adapted` has one entry for each run.
    ctx: Ctx,

    pub fn prepare(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []const adapter.Adapted) !Dangers {
        const Outcome = s57.danger.Outcome;
        const out = try arena.alloc(s57.danger.Entry, cell.features.len);
        @memset(out, .fixed);

        var runs = std.ArrayList(adapter.Adapted).empty;
        var settings = std.ArrayList(host.DangerSettings).empty;
        var by_edge = std.ArrayList(bool).empty; // per run: readsQuality, as in runPass
        // Two dangers with the same class, shape, and attributes get the same
        // answers: the rules of the three classes read these, the settings, and
        // the quality of the position, and the depths are attributes. They read
        // no place and no other feature at it. So one of a kind runs, as in
        // `runPass`, and here a point has a kind too. A native S-101 cell can
        // have the quality of a position in a record that is not in the tree,
        // so there each danger runs.
        const first_run = try arena.alloc(usize, cell.features.len);
        @memset(first_run, 0);
        var referenced = std.AutoHashMap(u64, void).init(arena);
        for (cell.features) |cf| for (cf.frefs) |fr| try referenced.put(fr.lnam, {});
        var kinds = std.StringHashMap(usize).init(arena); // the key of a kind -> the feature that runs for it
        for (adapted) |ad| {
            if (!isDanger(ad.code)) continue;
            out[ad.feature_index] = .unknown;
            const sounding = depthAttr(ad, "valueOfSounding");
            const depth = sounding orelse depthAttr(ad, "defaultClearanceDepth") orelse continue;
            const water = depthAttr(ad, "surroundingDepth");
            const own_edges = pass.readsQuality(cell, ad);
            out[ad.feature_index] = .{ .choice = .{ .depth = depth, .water = water, .sounding = sounding, .shoal = @splat(null), .deep = @splat(null) } };
            var row = ad;
            if (dispatch.engine != .lua and own_edges) try row.attachEdges(arena, cell);
            const kind = if (own_edges or cell.native or !danger_test.share_kinds) "" else pass.dedupKeyAny(arena, ad, cell.features[ad.feature_index], &referenced);
            if (kind.len > 0) {
                const gop = try kinds.getOrPut(kind);
                if (gop.found_existing) {
                    first_run[ad.feature_index] = first_run[gop.value_ptr.*];
                    continue;
                }
                gop.value_ptr.* = ad.feature_index;
            }
            first_run[ad.feature_index] = runs.items.len;
            for (std.enums.values(Outcome)) |o| {
                const contour = contourFor(o, depth, water) orelse continue;
                for ([_]bool{ false, true }) |below| {
                    if (below and sounding == null) continue;
                    try runs.append(arena, row);
                    try by_edge.append(arena, own_edges);
                    try settings.append(arena, .{
                        .safety_contour = contour,
                        .safety_depth = if (below) depth - 1 else depth,
                        .shallow_water_dangers = o == .shallow,
                    });
                }
            }
        }
        danger_test.runs = runs.items.len;
        const results = try arena.alloc([]const u8, runs.items.len);
        for (results) |*r| r.* = "";
        const feat_to_adapted = try arena.alloc(?usize, cell.features.len);
        @memset(feat_to_adapted, null);
        for (runs.items, 0..) |ad, i| feat_to_adapted[ad.feature_index] = i;
        const ctx = Ctx{ .adapted = runs.items, .results = results, .arena = arena, .cell = cell, .feat_to_adapted = feat_to_adapted, .settings = settings.items, .by_edge = by_edge.items };
        return .{ .cell = cell, .adapted = adapted, .out = out, .first_run = first_run, .ctx = ctx };
    }

    /// The count of runs.
    pub fn count(d: *const Dangers) usize {
        return d.ctx.adapted.len;
    }

    /// Makes part `k` of `of` parts: the run `k` and then each `of`-th one. Each
    /// run is alone in the rules, with its own settings, so the parts can run on
    /// threads, each with an `arena` of its own.
    pub fn rules(d: *const Dangers, arena: std.mem.Allocator, k: usize, of: usize, rules_dir: []const u8) !void {
        if (d.count() == 0) return;
        var ctx = d.ctx;
        ctx.arena = arena;
        ctx.first = k;
        ctx.step = of;
        const engine = try dispatch.choose(rules_dir, false);
        if (engine == .zig) return dispatch.dangers(&ctx, false);
        if (dispatch.has_lua) try host.run(&ctx, rules_dir, .bake);
        if (engine == .compare) try dispatch.dangers(&ctx, true);
    }

    /// The outcome of each danger, after all parts ran.
    pub fn finish(d: *const Dangers) []const s57.danger.Entry {
        const Outcome = s57.danger.Outcome;
        const out = d.out;
        const results = d.ctx.results;
        // The runs of a feature follow each other in the order of the loops of
        // `prepare`. Dangers of one kind have the same depths, so the same runs.
        for (d.adapted) |ad| {
            const e = &out[ad.feature_index];
            if (!isDanger(ad.code) or e.* != .choice) continue;
            const c = &e.choice;
            const first = d.first_run[ad.feature_index];
            var i = first;
            var failed = false;
            for (std.enums.values(Outcome)) |o| {
                if (contourFor(o, c.depth, c.water) == null) continue;
                for ([_]bool{ false, true }) |below| {
                    if (below and c.sounding == null) continue;
                    const r = results[i];
                    i += 1;
                    if (r.len == 0 or std.mem.startsWith(u8, r, "ERROR:")) failed = true;
                    (if (below) &c.deep else &c.shoal)[@backingInt(o)] = r;
                }
            }
            const same = for (results[first..i]) |r| {
                if (!std.mem.eql(u8, r, results[first])) break false;
            } else true;
            if (failed) e.* = .unknown else if (same) e.* = .fixed;
        }
        return out;
    }
};

/// True for the S-101 classes whose rule compares depths with the settings of
/// the mariner (OBSTRN07 and WRECKS05).
fn isDanger(code: []const u8) bool {
    return host.eqlAny(code, &.{ "Obstruction", "Wreck", "UnderwaterAwashRock" });
}

fn depthAttr(ad: adapter.Adapted, name: []const u8) ?f64 {
    const v = std.fmt.parseFloat(f64, ad.root.simpleValue(name) orelse return null) catch return null;
    return if (std.math.isFinite(v)) v else null;
}

/// A safety contour that gives the outcome `o`, or null when no contour does.
fn contourFor(o: s57.danger.Outcome, depth: f64, water: ?f64) ?f64 {
    return switch (o) {
        .normal => depth - 1,
        .isolated => if (water == null or depth <= water.?) depth else null,
        .shallow => if (water) |w| (if (w >= 0) @max(depth, w) + 1 else null) else null,
    };
}

/// For the tests of the pass of the dangers.
pub const danger_test = struct {
    /// False: each danger runs the rules itself, as before dangers of one
    /// kind shared their runs.
    pub threadlocal var share_kinds: bool = true;
    /// The count of runs of the last pass that this thread prepared.
    pub threadlocal var runs: usize = 0;
};
