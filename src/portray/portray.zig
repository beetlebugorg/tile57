//! The portrayal of a chart by the rules of S-101: this file has the entry
//! points. A pass adapts the features of the chart (s101.adapter), runs the rules
//! in the embedded Lua, and gives each feature its instructions, which
//! s101.instructions reads.
//!
//! - context.zig: the settings of the mariner
//! - host.zig: what the rules ask about the features (lua_shim.c)
//! - pass.zig: one pass of the rules
//! - dangers.zig: the outcomes of the dangers for all settings
//! - variants.zig: the passes for the tiles, side by side
//! - unmapped.zig: the objects with no class in S-101
//! - feature.zig, items.zig, trace.zig: the results for other programs
//!
//! Lib-only (links Lua via the C shim) — not part of the pure root.zig used by
//! the tests/bake exe.

const std = @import("std");
const s57 = @import("s57");
const adapter = @import("s101").adapter;
const host = @import("host.zig");
const pass = @import("pass.zig");
const unmapped = @import("unmapped.zig");
/// One adapted feature, as the bridge accessors serve it to the rules.
pub const Adapted = adapter.Adapted;
const trace = @import("trace.zig");
/// One event of a rule trace (see `traced`).
pub const TraceEvent = trace.TraceEvent;
/// The trace of one feature (see `traced`).
pub const FeatureTrace = trace.FeatureTrace;

pub const Context = @import("context.zig").Context;
pub const engine = @import("dispatch.zig").engine;
/// Whether this build has the Lua rules: for the rule trace and a folder of own rules.
pub const has_lua = @import("dispatch.zig").has_lua;
/// The attributes that each reference rule reads, by class.
pub const rule_reads = @import("rules/reads.zig");
pub const setQuiet = host.setQuiet;
pub const danger_test = @import("dangers.zig").danger_test;

const variants = @import("variants.zig");
pub const CellPortrayal = variants.CellPortrayal;
pub const LangStreams = variants.LangStreams;
pub const portrayCellVariants = variants.portrayCellVariants;
pub const portrayCellVariantsAdapted = variants.portrayCellVariantsAdapted;
/// How many threads the passes of one chart can use. The worker of a bake sets
/// it for its thread, as it sets `bake_enc.tile_threads`. With more than 1, the
/// arena of `portrayCellVariants` must take calls from several threads: an
/// `ArenaAllocator` does, when the allocator under it does.
pub threadlocal var pass_threads: usize = 1;

const items_mod = @import("items.zig");
/// One thing that an instruction stream draws (see items.zig).
pub const Item = items_mod.Item;
/// The display items of one instruction stream, in instruction order.
pub const items = items_mod.items;

const feature_mod = @import("feature.zig");
/// The options, the result, and the timings of `feature` (see feature.zig).
pub const Options = feature_mod.Options;
pub const FeatureResult = feature_mod.FeatureResult;
pub const Attribute = feature_mod.Attribute;
pub const Timings = feature_mod.Timings;
pub const Result = feature_mod.Result;
/// Portray the features of a chart that the caller describes.
pub const feature = feature_mod.feature;
/// Portray some features of a parsed chart, with the same result type.
pub const cellFeatures = feature_mod.cellFeatures;

// lua_shim.c calls the exports of these two files: the rules in memory
// (tg_embedded_lua), and the functions of the host. Zig emits an export only
// for a file that is analyzed, also when a program takes only `Context`.
comptime {
    if (@import("rule_options").lua) _ = @import("rules_embed.zig");
    _ = host;
}

/// True when the native rule of a row can read all of it. For tests.
pub fn readable(arena: std.mem.Allocator, row: Adapted, ctx: Context) error{OutOfMemory}!bool {
    const native = @import("native.zig");
    var scratch = native.Stream{ .arena = arena };
    _ = native.render(&scratch, 0, row, .fromContext(ctx)) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unsupported => return false,
    };
    return true;
}

/// The stream of each row from the native rules, and from the reference rules.
/// The native one is empty when no native rule takes the row. For tests: a
/// program uses one engine. Each row needs a feature of its own.
pub const Streams = struct { native: []const []const u8, reference: []const ?[]const u8 };
pub fn bothEngines(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []const adapter.Adapted, ctx: Context) !Streams {
    if (engine != .lua) return error.RequiresReferenceRules;
    const native = @import("native.zig");
    const edges = try arena.alloc(bool, adapted.len);
    const rows = try arena.dupe(adapter.Adapted, adapted);
    for (rows, edges) |*row, *own| {
        own.* = pass.readsQuality(cell, row.*);
        if (own.*) try row.attachEdges(arena, cell);
    }
    try pass.markStructures(arena, cell, rows);
    if (ctx.shared_edges) {
        const own = try arena.alloc(usize, rows.len);
        for (own, 0..) |*o, i| o.* = i;
        const on = try pass.featuresOnEdges(arena, cell, rows, own);
        try @import("rules/depth_edges.zig").attach(arena, cell, rows, &on);
    }
    const out = try arena.alloc([]const u8, adapted.len);
    _ = try native.prepare(arena, rows, edges, out, .fromContext(ctx));
    return .{ .native = out, .reference = try pass.runAdapted(arena, cell, adapted, "", ctx) };
}

/// Portray a cell with the settings of the tiles (Context.bake), and with the
/// safety contour of them on the edges of the depth areas.
pub fn portrayCell(arena: std.mem.Allocator, cell: *const s57.Cell, rules_dir: []const u8) ![]?[]const u8 {
    const adapted = try adapter.adaptCell(arena, cell);
    return portrayCellWithAdapted(arena, cell, adapted, rules_dir, Context.bake.with(.{ .shared_edges = true }));
}

/// Portray a cell with an explicit S-101 context — the native-render entry
/// point: the mariner's REAL safety contour / depth /
/// boundary + point styles evaluate inside the rules, so the output needs none
/// of the tile path's live-swap props. One pass, one context.
pub fn portrayCellWith(arena: std.mem.Allocator, cell: *const s57.Cell, rules_dir: []const u8, ctx: Context) ![]?[]const u8 {
    const adapted = try adapter.adaptCell(arena, cell);
    const own = ctx.with(.{ .preferred_language = try adapter.chartLanguage(arena, adapted, ctx.preferred_language) });
    return portrayCellWithAdapted(arena, cell, adapted, rules_dir, own);
}

/// Like `portrayCellWith` but over a PRE-BUILT adapted set — the native-S-101 entry
/// point (skips `adapter.adaptCell`; see `portrayCellVariantsAdapted`).
pub fn portrayCellWithAdapted(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []const adapter.Adapted, rules_dir: []const u8, ctx: Context) ![]?[]const u8 {
    return unmapped.drawUnmapped(arena, cell, try pass.runAdapted(arena, cell, adapted, rules_dir, ctx), ctx, .all);
}

/// As `portrayCellWithAdapted` with the embedded catalogue, for a view that has no
/// report beside it: a feature that the rules give no outcome is an error.
pub fn portrayCellStrict(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []const adapter.Adapted, ctx: Context) ![]?[]const u8 {
    return unmapped.drawUnmapped(arena, cell, try pass.runPass(arena, cell, adapted, "", ctx, null, true), ctx, .all);
}

/// The instructions of the lights alone, with the settings of the tiles. Only a light
/// has legs and arcs. The place of its text can have a leg too, and it is a feature of
/// its own (TextPlacement).
pub fn lightStreams(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []const adapter.Adapted, rules_dir: []const u8) !?[]const ?[]const u8 {
    var lights = std.ArrayList(adapter.Adapted).empty;
    for (adapted) |ad| {
        if (std.mem.startsWith(u8, ad.code, "Light") or std.mem.eql(u8, ad.code, "TextPlacement")) try lights.append(arena, ad);
    }
    return if (lights.items.len == 0) null else try pass.runAdapted(arena, cell, lights.items, rules_dir, .bake);
}

// ---- a pass with a trace -------------------------------------------------------

/// Portray a parsed chart and trace the features `indexes` (chart feature
/// indexes). Gives one entry for each index, in the order of `indexes`. The
/// pass portrays the WHOLE chart, so the co-located and associated features of
/// a traced feature stay as they are. The instruction text of every feature is
/// the same as `portrayCellWith` gives. `rules_dir` "" is the embedded
/// catalogue. All memory comes from `arena`.
pub fn traced(arena: std.mem.Allocator, cell: *const s57.Cell, rules_dir: []const u8, ctx: Context, indexes: []const u32) ![]FeatureTrace {
    var sink = try trace.Sink.init(arena, cell.features.len, indexes);
    const by_feature = try portrayCellTracedAdapted(arena, cell, try adapter.adaptCell(arena, cell), rules_dir, ctx, &sink);
    const out = try arena.alloc(FeatureTrace, indexes.len);
    for (indexes, out) |fi, *o| {
        o.* = .{ .feature = fi, .instructions = null, .events = &.{} };
        if (fi >= cell.features.len) continue;
        o.instructions = by_feature[fi];
        o.events = sink.eventsOf(fi);
    }
    return out;
}

/// Test hook: the instruction text of every feature of a pass that traces
/// `indexes`, by feature index, the same as `portrayCellWith` gives.
pub fn tracedStreams(arena: std.mem.Allocator, cell: *const s57.Cell, rules_dir: []const u8, ctx: Context, indexes: []const u32) ![]?[]const u8 {
    var sink = try trace.Sink.init(arena, cell.features.len, indexes);
    return portrayCellTracedAdapted(arena, cell, try adapter.adaptCell(arena, cell), rules_dir, ctx, &sink);
}

/// Like `portrayCellWithAdapted`, and record the rule trace of the features
/// of `sink` in it (see `traced`). The instruction text of every feature is
/// the same as an untraced pass gives.
pub fn portrayCellTracedAdapted(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []const adapter.Adapted, rules_dir: []const u8, ctx: Context, sink: *trace.Sink) ![]?[]const u8 {
    const by_feature = try pass.runPass(arena, cell, adapted, rules_dir, ctx, sink, false);
    if (sink.failed) return error.OutOfMemory;
    return unmapped.drawUnmapped(arena, cell, by_feature, ctx, .all);
}

/// Test hook: run one Lua chunk against the bridge accessors, with `adapted` as
/// the features of the pass. Returns 0 when the chunk runs, 1 on a Lua error,
/// and 2 when the chunk does not compile.
pub fn probeBridge(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []adapter.Adapted, chunk: []const u8) !c_int {
    if (!@import("rule_options").lua) return error.ProbeRequiresLua;
    const results = try arena.alloc([]const u8, adapted.len);
    for (results) |*r| r.* = "";
    const feat_to_adapted = try arena.alloc(?usize, cell.features.len);
    for (feat_to_adapted) |*x| x.* = null;
    var ctx = host.Ctx{ .adapted = adapted, .results = results, .arena = arena, .cell = cell, .feat_to_adapted = feat_to_adapted };
    return host.probe(&ctx, chunk);
}
