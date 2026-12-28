//! One pass of the rules over the features of a chart. Features that look
//! alike to the rules run them one time and share the instructions.

const std = @import("std");
const s57 = @import("s57");
const adapter = @import("s101").adapter;
const trace = @import("trace.zig");
const host = @import("host.zig");
const Ctx = host.Ctx;
const dispatch = @import("dispatch.zig");
const depth_edges = @import("rules/depth_edges.zig");
const Context = @import("context.zig").Context;

/// Run the S-101 rules over `adapted` with `ov`, returning a stream array indexed
/// by cell.features index (null where the adapted subset doesn't cover a feature,
/// or it emitted nothing). `features_len` is cell.features.len.
pub fn runAdapted(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []const adapter.Adapted, rules_dir: []const u8, pctx: Context) ![]?[]const u8 {
    return runPass(arena, cell, adapted, rules_dir, pctx, null, false);
}

/// `runAdapted` with a trace in `sink`. A `strict` pass is an error when a
/// feature has no outcome.
pub fn runPass(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []const adapter.Adapted, rules_dir: []const u8, pctx: Context, sink: ?*trace.Sink, strict: bool) ![]?[]const u8 {
    const engine = try dispatch.choose(rules_dir, sink != null);
    // Portrayal dedup: a Curve/Surface feature with no FFPT relationship portrays as a
    // pure function of (class, primitive, attributes) — see dedupKey. Run the S-101
    // rules ONCE per distinct key and fan the instruction stream out to the rest, so a
    // cell with hundreds of same-depth areas/contours evaluates the (expensive) Lua
    // rules a few dozen times instead of thousands. Point / FFPT-related features carry
    // per-instance context (co-located aids, related equipment) and always run.
    var referenced = std.AutoHashMap(u64, void).init(arena);
    for (cell.features) |cf| for (cf.frefs) |fr| try referenced.put(fr.lnam, {});

    // The reduced pass = representatives + every non-deduped feature, in original order.
    // `src` maps each original adapted index to the reduced index whose result it takes.
    var reduced = std.ArrayList(adapter.Adapted).empty;
    var by_edge = std.ArrayList(bool).empty; // per reduced feature: readsQuality
    const src = try arena.alloc(usize, adapted.len);
    var groups = std.StringHashMap(usize).init(arena); // dedupKey -> representative's reduced index
    for (adapted, 0..) |ad, i| {
        // The stream of a depth area depends on its neighbours when the rules
        // read the edges, and the stream of a feature of mixed quality names
        // its own edges.
        const own_edges = readsQuality(cell, ad);
        const key = if (own_edges or (pctx.shared_edges and host.readsEdges(ad.code))) "" else dedupKey(arena, ad, cell.features[ad.feature_index], &referenced);
        if (key.len > 0) {
            if (groups.get(key)) |ri| {
                src[i] = ri; // a later duplicate reuses the representative's result
                // A traced feature runs its own rule, so its trace holds its own
                // events: it replaces an untraced representative. The
                // place (the Lua feature ID) stays, so no instruction text changes.
                if (sink) |t| if (t.tracesFeature(ad.feature_index) and !t.tracesFeature(reduced.items[ri].feature_index)) {
                    reduced.items[ri] = ad;
                };
                continue;
            }
            try groups.put(key, reduced.items.len);
        }
        src[i] = reduced.items.len;
        try reduced.append(arena, ad);
        if (engine != .lua and own_edges) {
            try reduced.items[reduced.items.len - 1].attachEdges(arena, cell);
        }
        try by_edge.append(arena, own_edges);
    }

    var edge_features: std.AutoHashMapUnmanaged(u32, std.ArrayList(usize)) = .empty;
    if (pctx.shared_edges) {
        edge_features = try featuresOnEdges(arena, cell, adapted, src);
        if (engine != .lua) try depth_edges.attach(arena, cell, reduced.items, &edge_features);
    }
    if (engine != .lua) try markStructures(arena, cell, reduced.items);
    const results = try arena.alloc([]const u8, reduced.items.len);
    if (engine == .zig) {
        try dispatch.rows(arena, reduced.items, by_edge.items, results, pctx, null);
        return collect(arena, cell, adapted, src, results);
    }
    @memset(results, "");

    // Reverse index cell.features index -> reduced index, so an FFPT pointer (resolved
    // to a feature index via Cell.featureIndexByFoid) maps back to the opaque Lua
    // feature ID (the reduced index) that HostFeatureGetCode/featureCache use. Deduped
    // features are absent, but dedupKey never dedupes a referenced FOID, so nothing
    // resolves to them. Only features present in THIS pass are mapped, so a subset
    // (variant) pass resolves associations among its own features.
    const feat_to_adapted = try arena.alloc(?usize, cell.features.len);
    for (feat_to_adapted) |*x| x.* = null;
    for (reduced.items, 0..) |ad, i| {
        if (ad.feature_index < feat_to_adapted.len) feat_to_adapted[ad.feature_index] = i;
    }

    if (sink) |t| {
        // A traced duplicate of a traced representative shares its events.
        for (adapted, 0..) |ad, i| {
            const rep = reduced.items[src[i]].feature_index;
            if (rep != ad.feature_index) t.share(ad.feature_index, rep);
        }
        const fis = try arena.alloc(usize, reduced.items.len);
        const codes = try arena.alloc([]const u8, reduced.items.len);
        for (reduced.items, 0..) |ad, i| {
            fis[i] = ad.feature_index;
            codes[i] = ad.code;
        }
        try t.bind(fis, codes);
    }

    var ctx = Ctx{ .adapted = reduced.items, .results = results, .arena = arena, .cell = cell, .feat_to_adapted = feat_to_adapted, .trace = sink, .by_edge = by_edge.items, .edge_features = edge_features };
    if (strict or engine == .compare) ctx.emissions = try .init(arena, results.len);
    for (reduced.items, 0..) |ad, i| {
        if (feat_to_adapted[ad.feature_index] != i) continue; // one entry for each structure
        for (cell.features[ad.feature_index].frefs) |fr| {
            if (fr.rind != 2) continue;
            const equipment = cell.featureIndexByFoid(fr.lnam) orelse continue;
            const e = try ctx.structures_of.getOrPutValue(arena, equipment, .empty);
            try e.value_ptr.append(arena, i);
        }
    }
    if (dispatch.has_lua) try host.run(&ctx, rules_dir, pctx);
    if (engine == .compare) try dispatch.compare(arena, reduced.items, by_edge.items, results, pctx);
    return collect(arena, cell, adapted, src, results);
}

/// Tell each distance mark if a feature of this pass is its structure or its
/// equipment.
pub fn markStructures(arena: std.mem.Allocator, cell: *const s57.Cell, rows: []adapter.Adapted) !void {
    var marks: std.AutoHashMapUnmanaged(usize, usize) = .empty; // feature index -> row
    for (rows, 0..) |row, i| {
        if (std.mem.eql(u8, row.code, "DistanceMark")) try marks.put(arena, row.feature_index, i);
    }
    if (marks.size == 0) return;
    for (rows) |row| for (cell.features[row.feature_index].frefs) |ref| {
        const other = cell.featureIndexByFoid(ref.lnam) orelse continue;
        if (other == row.feature_index) continue;
        // The structure names its equipment with the pointer of a slave.
        if (ref.rind == 2) if (marks.get(other)) |i| {
            rows[i].on_structure = true;
        };
        if (marks.get(row.feature_index)) |i| {
            if (!rows[i].on_structure) rows[i].on_structure = for (rows) |r| {
                if (r.feature_index == other) break true;
            } else false;
        }
    };
}

/// For each edge of a depth area or a dredged area, the reduced indexes of the
/// features on it.
pub fn featuresOnEdges(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []const adapter.Adapted, src: []const usize) !std.AutoHashMapUnmanaged(u32, std.ArrayList(usize)) {
    var on: std.AutoHashMapUnmanaged(u32, std.ArrayList(usize)) = .empty;
    for (adapted) |ad| {
        if (!host.readsEdges(ad.code)) continue;
        for (cell.features[ad.feature_index].refs) |ref| {
            if (ref.name.rcnm == s57.RCNM_VE) _ = try on.getOrPutValue(arena, ref.name.rcid, .empty);
        }
    }
    // A feature that shares its result has the class and the attributes of
    // its representative, which is all that DEPARE03 reads of a neighbour.
    for (adapted, src) |ad, ri| {
        for (cell.features[ad.feature_index].refs) |ref| {
            if (ref.name.rcnm != s57.RCNM_VE) continue;
            const list = on.getPtr(ref.name.rcid) orelse continue;
            if (std.mem.indexOfScalar(usize, list.items, ri) == null) try list.append(arena, ri);
        }
    }
    return on;
}

fn collect(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []const adapter.Adapted, src: []const usize, results: []const []const u8) ![]?[]const u8 {

    // Re-key results to cell feature index: each original feature takes its
    // representative's (or, undeduped, its own) instruction stream.
    const by_feature = try arena.alloc(?[]const u8, cell.features.len);
    for (by_feature) |*b| b.* = null;
    for (adapted, 0..) |ad, i| {
        const r = results[src[i]];
        if (r.len == 0) continue;
        const prev = by_feature[ad.feature_index] orelse "";
        by_feature[ad.feature_index] = if (prev.len == 0) r else try joinStreams(arena, prev, r);
    }
    return by_feature;
}

/// Serialize an adapted attribute node (simple sub-attrs + complex children,
/// recursively) into `kb` — the part of the dedup key that captures everything the
/// rules read via tgp_simple / tgp_complex. Byte separators (unit/record/group) keep
/// distinct trees distinct.
fn appendNode(arena: std.mem.Allocator, kb: *std.ArrayList(u8), node: adapter.CNode) !void {
    for (node.simple) |s| {
        try kb.append(arena, 0x1f);
        try kb.appendSlice(arena, s.name);
        try kb.append(arena, '=');
        try kb.appendSlice(arena, s.value);
    }
    for (node.children) |ch| {
        try kb.append(arena, 0x1e);
        try kb.appendSlice(arena, ch.code);
        try kb.append(arena, '{');
        for (ch.nodes) |n| {
            try appendNode(arena, kb, n);
            try kb.append(arena, 0x1d);
        }
        try kb.append(arena, '}');
    }
}

/// The portrayal of a Curve/Surface feature with no feature-to-feature relationship is
/// a pure function of what the rules can read for it: its class, primitive, and the
/// SYNTHESIZED attribute tree (adaptCell's output, which already folds in the S-65
/// spatial derivations — inTheWater, surroundingDepth — so two features agreeing on it
/// truly portray alike). The host serves such features NO geometry (tgp_points_count is
/// 0, so tgp_colocated finds nothing and GetSpatial is never consulted) and NO
/// associations (tgp_assoc_features is empty without FFPT). Point features are excluded
/// — they carry geometry the rules query (co-located aids, sector construction) — as are
/// FFPT sources and targets, whose portrayal folds in a related feature. Returns "" (do
/// not dedupe) for any of those.
fn dedupKey(arena: std.mem.Allocator, ad: adapter.Adapted, f: s57.Feature, referenced: *const std.AutoHashMap(u64, void)) []const u8 {
    if (std.mem.eql(u8, ad.primitive, "Point")) return "";
    return dedupKeyAny(arena, ad, f, referenced);
}

/// The key of `dedupKey`, for a point too. Only for a pass in which no rule
/// reads the place of a feature or another feature at its place: the pass of
/// the dangers.
pub fn dedupKeyAny(arena: std.mem.Allocator, ad: adapter.Adapted, f: s57.Feature, referenced: *const std.AutoHashMap(u64, void)) []const u8 {
    if (f.frefs.len > 0) return "";
    if (f.foid != 0 and referenced.contains(f.foid)) return "";
    var kb = std.ArrayList(u8).empty;
    kb.appendSlice(arena, ad.code) catch return "";
    kb.append(arena, ':') catch return "";
    kb.appendSlice(arena, ad.primitive) catch return "";
    appendNode(arena, &kb, ad.root) catch return "";
    return kb.items;
}

/// True for a line or an area with edges of different position quality, of a
/// class whose rule draws each edge by its own quality: QUALIN02, SLCONS04,
/// DEPCNT03, OBSTRN07, and WRECKS05. A feature with one quality on all its
/// edges needs no edges: the attribute of the feature gives the same lines.
pub fn readsQuality(cell: *const s57.Cell, ad: adapter.Adapted) bool {
    for ([_][]const u8{ "Coastline", "LandArea", "ShorelineConstruction", "DepthContour", "Obstruction", "Wreck" }) |code| {
        if (std.mem.eql(u8, ad.code, code)) return cell.mixedQuapos(cell.features[ad.feature_index]);
    }
    return false;
}

/// Join the streams of the two S-101 features of one S-57 bridge, the Bridge and
/// its span. Each stream starts from the initial text and offset state. Both draw
/// the line and the opening symbol of the bridge, so the first one leaves out a
/// drawing that the second one has. The stream of the span stays whole: its
/// alert is in force for its line.
fn joinStreams(arena: std.mem.Allocator, first: []const u8, second: []const u8) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    var it = std.mem.splitScalar(u8, first, ';');
    while (it.next()) |item| {
        if (item.len == 0) continue;
        if (std.mem.startsWith(u8, item, "PointInstruction:") or std.mem.startsWith(u8, item, "LineInstruction:")) {
            var have = std.mem.splitScalar(u8, second, ';');
            const drawn = while (have.next()) |h| {
                if (std.mem.eql(u8, h, item)) break true;
            } else false;
            if (drawn) continue;
        }
        if (out.items.len > 0) try out.append(arena, ';');
        try out.appendSlice(arena, item);
    }
    if (out.items.len > 0) try out.append(arena, ';');
    try out.appendSlice(arena, "LocalOffset:0,0;TextAlignHorizontal:Start;TextAlignVertical:Bottom;");
    try out.appendSlice(arena, second);
    return out.items;
}
