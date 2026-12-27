//! Cell-driven S-101 portrayal. Adapts a cell's features (s101.adapter), exposes
//! them to the embedded Lua via C-ABI accessors (tgp_*), runs the rules once
//! (tg_portray_run in lua_shim.c), and returns per-feature instruction streams
//! for translation to MVT (s101.instructions).
//!
//! Lib-only (links Lua via the C shim) — not part of the pure root.zig used by
//! the tests/bake exe.

const std = @import("std");
const s57 = @import("s57");
const rank = @import("rank");
const adapter = @import("s101").adapter;
const unmapped = @import("unmapped.zig");
/// One adapted feature, as the bridge accessors serve it to the rules.
pub const Adapted = adapter.Adapted;
const catalogue = @import("s101").catalogue; // S-57 OBJL -> acronym for the quesmrk diagnostic
const trace = @import("trace.zig");
/// One event of a rule trace (see `traced`).
pub const TraceEvent = trace.TraceEvent;
/// The trace of one feature (see `traced`).
pub const FeatureTrace = trace.FeatureTrace;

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

// The embedded S-101 rules accessor (tg_embedded_lua) — referenced so its C-ABI
// exports land in the compiled module; the Lua `require` searcher in lua_shim.c
// calls them to load rule modules from memory.
comptime {
    _ = @import("rules_embed.zig");
}

const Emissions = @import("emissions.zig").Emissions;

const Ctx = struct {
    /// For a strict pass: the features that must still give an outcome.
    emissions: ?Emissions = null,
    adapted: []adapter.Adapted,
    results: [][]const u8, // per adapted index -> instruction stream (arena-owned)
    arena: std.mem.Allocator,
    cell: *const s57.Cell, // for FFPT feature-to-feature association resolution
    feat_to_adapted: []const ?usize, // cell.features index -> this pass's adapted index
    trace: ?*trace.Sink = null, // the rule trace of a traced pass; null otherwise
    /// Edge RCID -> the features of this pass on it, for the edges of the depth
    /// areas. Empty when the pass does not serve edges (Context.shared_edges).
    edge_features: std.AutoHashMapUnmanaged(u32, std.ArrayList(usize)) = .empty,
    /// Per feature of this pass: its rule gets the edges one by one, each with
    /// its own quality (readsQuality).
    by_edge: []const bool = &.{},
    /// cell.features index of an equipment -> the features of this pass that
    /// name it as their equipment.
    structures_of: std.AutoHashMapUnmanaged(usize, std.ArrayList(usize)) = .empty,
    /// The settings of each feature of a danger pass, per adapted index. Empty
    /// in a pass with one context.
    settings: []const DangerSettings = &.{},
    /// An allocation of an accessor failed, so a stream is missing.
    no_memory: bool = false,
    /// The runs of a danger pass that this state makes: the run `first` and
    /// then each `step`-th one. The accessors serve all of them.
    first: usize = 0,
    step: usize = 1,
};

/// The settings that the danger rules read, for one feature of a danger pass.
const DangerSettings = struct {
    safety_contour: f64,
    safety_depth: f64,
    shallow_water_dangers: bool,
};

/// True for the classes whose rule (DEPARE03) reads the features on each edge.
fn readsEdges(code: []const u8) bool {
    return std.mem.eql(u8, code, "DepthArea") or std.mem.eql(u8, code, "DredgedArea");
}

/// True for a line or an area with edges of different position quality, of a
/// class whose rule draws each edge by its own quality: QUALIN02, SLCONS04,
/// DEPCNT03, OBSTRN07, and WRECKS05. A feature with one quality on all its
/// edges needs no edges: the attribute of the feature gives the same lines.
fn readsQuality(cell: *const s57.Cell, ad: adapter.Adapted) bool {
    for ([_][]const u8{ "Coastline", "LandArea", "ShorelineConstruction", "DepthContour", "Obstruction", "Wreck" }) |code| {
        if (std.mem.eql(u8, ad.code, code)) return cell.mixedQuapos(cell.features[ad.feature_index]);
    }
    return false;
}

// One in-flight portrayal per thread. The tgp_* accessors below run on the same
// thread that called portrayCell (the C shim's Lua callbacks are synchronous), so
// making this thread-local lets the baker portray many cells in parallel — each
// thread its own context — while the single-threaded live path is unaffected.
threadlocal var g_ctx: ?*Ctx = null;

// Implemented in C (lua_shim.c): loads the framework + rules from `dir`,
// dispatches every feature exposed by the tgp_* accessors, and calls tgp_emit
// for each. `ctx` carries the pass's S-101 context parameters (null = the
// fixed bake context). Returns 0 on success.
extern fn tg_portray_run(dir_ptr: [*]const u8, dir_len: usize, ctx: ?*const CContext) callconv(.c) c_int;

/// Runs the rules for the features of `ctx`. The shim reports each other error on
/// stderr, and its features have no stream. A lack of memory is an error, and in a
/// strict pass each other one too.
fn run(ctx: *const Ctx, rules_dir: []const u8, cctx: *const CContext) error{ OutOfMemory, PortrayalFailed }!void {
    const no_memory = -101; // TG_NO_MEMORY of lua_shim.c
    const status = tg_portray_run(rules_dir.ptr, rules_dir.len, cctx);
    if (status == no_memory or ctx.no_memory) return error.OutOfMemory;
    if (ctx.emissions) |e| try e.finish(status);
}

// Mirror of lua_shim.c's tg_portray_ctx (keep field order/types in sync).
const CContext = extern struct {
    plain_boundaries: c_int,
    simplified_symbols: c_int,
    radar_overlay: c_int,
    four_shades: c_int,
    full_light_lines: c_int,
    ignore_scale_minimum: c_int,
    shallow_water_dangers: c_int,
    safety_contour: f64,
    safety_depth: f64,
    shallow_contour: f64,
    deep_contour: f64,
    safety_height: f64,
    preferred_language: [*:0]const u8,
};

// Suppress the per-cell "[s101] portrayed …" stderr summary (extern in lua_shim.c).
extern fn tg_set_quiet(q: c_int) callconv(.c) void;

// TILE57_DEBUG env gate (extern in lua_shim.c), shared with the framework Debug channel —
// gates the per-feature QUESMRK1 diagnostic in tgp_emit.
extern fn tg_debug_enabled() callconv(.c) c_int;

/// Silence the per-cell portrayal stderr summary — set before a parallel bake so
/// concurrent threads don't garble progress output.
pub fn setQuiet(quiet: bool) void {
    tg_set_quiet(if (quiet) 1 else 0);
}

// ---- accessors the C Host* callbacks read --------------------------------

fn tgp_count() callconv(.c) usize {
    return if (g_ctx) |c| c.adapted.len else 0;
}

/// For the driver of lua_shim.c: 1 with the part of a danger pass that this
/// state makes, the run `first` and then each `step`-th one. 0 when it makes
/// all of them.
fn tgp_part(first: *usize, step: *usize) callconv(.c) c_int {
    const c = g_ctx orelse return 0;
    if (c.step <= 1) return 0;
    first.* = c.first;
    step.* = c.step;
    return 1;
}

// The C shim checks each feature ID from Lua before the call. These checks
// repeat that, so an unchecked caller gets an empty value, not a bad read.
fn tgp_code(i: usize, out_len: *usize) callconv(.c) [*]const u8 {
    const c = g_ctx orelse return emptyOut(out_len);
    if (i >= c.adapted.len) return emptyOut(out_len);
    const s = c.adapted[i].code;
    out_len.* = s.len;
    return s.ptr;
}

fn tgp_primitive(i: usize, out_len: *usize) callconv(.c) [*]const u8 {
    const c = g_ctx orelse return emptyOut(out_len);
    if (i >= c.adapted.len) return emptyOut(out_len);
    const s = c.adapted[i].primitive;
    out_len.* = s.len;
    return s.ptr;
}

fn emptyOut(out_len: *usize) [*]const u8 {
    out_len.* = 0;
    return "".ptr;
}

/// Raw value of simple sub-attribute `code` at the synthesized-tree node addressed
/// by the framework attributePath `path` (the root when empty), on feature i. Null
/// when the node or the sub-attribute is absent. The caller (lua_shim) splits S-57
/// list values by the catalogue value type. Backs HostFeatureGetSimpleAttribute;
/// resolves the FULL path through the tree, not only the leading complex name.
fn tgp_simple(i: usize, path_ptr: [*]const u8, path_len: usize, code_ptr: [*]const u8, code_len: usize, out_len: *usize) callconv(.c) ?[*]const u8 {
    const c = g_ctx orelse return null;
    if (i >= c.adapted.len) return null;
    const path = path_ptr[0..path_len];
    const code = code_ptr[0..code_len];
    const v = if (c.adapted[i].root.resolve(path)) |node| node.simpleValue(code) else null;
    if (c.trace) |t| t.attr(i, path, code, v);
    const s = v orelse return null;
    out_len.* = s.len;
    return s.ptr;
}

/// Number of instances of complex child `code` at the synthesized-tree node
/// addressed by the framework attributePath `path` (the root when empty), on
/// feature i. Backs HostFeatureGetComplexAttributeCount; resolves the full path
/// through the tree, not only the root-level complexes.
fn tgp_complex_count(i: usize, path_ptr: [*]const u8, path_len: usize, code_ptr: [*]const u8, code_len: usize) callconv(.c) usize {
    const c = g_ctx orelse return 0;
    if (i >= c.adapted.len) return 0;
    const path = path_ptr[0..path_len];
    const code = code_ptr[0..code_len];
    const n = if (c.adapted[i].root.resolve(path)) |node| node.childCount(code) else 0;
    if (c.trace) |t| t.complexCount(i, path, code, n);
    return n;
}

/// Number of point-geometry vertices for feature i (1 for a point feature, 0
/// otherwise). Backs `_HostFeaturePoints` so HostGetSpatial can build a real
/// Point/MultiPoint for `#P`/`#M` spatials.
fn tgp_points_count(i: usize) callconv(.c) usize {
    const c = g_ctx orelse return 0;
    if (i >= c.adapted.len) return 0;
    return c.adapted[i].points.len;
}

/// Vertex j (lon, lat, z) of feature i's point geometry. Gives (0, 0, 0) when
/// i or j is out of range.
fn tgp_point(i: usize, j: usize, x: *f64, y: *f64, z: *f64) callconv(.c) void {
    x.* = 0;
    y.* = 0;
    z.* = 0;
    const c = g_ctx orelse return;
    if (i >= c.adapted.len) return;
    const p = c.adapted[i].points;
    if (j >= p.len) return;
    x.* = p[j][0];
    y.* = p[j][1];
    z.* = p[j][2];
}

/// Feature indices co-located with point feature `i` (same lon/lat within ~1 cm),
/// excluding `i`. Backs HostSpatialGetAssociatedFeatureIDs for `#P` spatials so
/// LightFlareAndDescription's co-located-light rule (the 45° flare — an S-101
/// portrayal DEFAULT; S-65 does NOT derive flareBearing for this) can run. Writes up
/// to `max` indices into `out`, returns the count; 0 for a non-point feature. O(n)
/// per call, invoked only for the few white/yellow/orange all-round lights whose rule
/// reads AssociatedFeatures. NOAA co-located aids share the exact S-57 node, so a
/// tight position epsilon reconstructs the S-101 shared-spatial association.
fn tgp_colocated(i: usize, out: [*]usize, max: usize) callconv(.c) usize {
    const c = g_ctx orelse return 0;
    if (i >= c.adapted.len) return 0;
    const n = colocated(c, i, out, max);
    if (c.trace) |t| t.spatial(i, "colocated", n);
    return n;
}

fn colocated(c: *const Ctx, i: usize, out: [*]usize, max: usize) usize {
    const pi = c.adapted[i].points;
    if (pi.len == 0) return 0;
    const lon = pi[0][0];
    const lat = pi[0][1];
    const eps: f64 = 1e-7;
    var n: usize = 0;
    for (c.adapted, 0..) |aj, j| {
        if (j == i or aj.points.len == 0) continue;
        if (@abs(aj.points[0][0] - lon) <= eps and @abs(aj.points[0][1] - lat) <= eps) {
            if (n >= max) break;
            out[n] = j;
            n += 1;
        }
    }
    return n;
}

/// The next edge of feature i, for the curve associations of its geometry:
/// gives the RCID and the direction, and moves the cursor `next`, which starts
/// at 0. Gives 0 past the last edge. A feature whose rule does not read edges
/// has none.
fn tgp_edge(i: usize, next: *usize, forward: *c_int) callconv(.c) u32 {
    const c = g_ctx orelse return 0;
    if (i >= c.adapted.len) return 0;
    const own_edges = i < c.by_edge.len and c.by_edge[i];
    if (!own_edges and (c.edge_features.size == 0 or !readsEdges(c.adapted[i].code))) return 0;
    const refs = c.cell.features[c.adapted[i].feature_index].refs;
    while (next.* < refs.len) {
        const ref = refs[next.*];
        next.* += 1;
        if (ref.name.rcnm != s57.RCNM_VE) continue;
        forward.* = @intFromBool(ref.ornt != 2);
        return ref.name.rcid;
    }
    return 0;
}

/// The features on edge `rcid`. Writes up to `max` indices into `out`, and
/// returns the count.
fn tgp_edge_features(rcid: u32, out: [*]usize, max: usize) callconv(.c) usize {
    const c = g_ctx orelse return 0;
    const list = c.edge_features.get(rcid) orelse return 0;
    const n = @min(list.items.len, max);
    @memcpy(out[0..n], list.items[0..n]);
    return n;
}

/// qualityOfHorizontalMeasurement of edge `rcid`, or 0 when it has none. Each
/// QUAPOS of low accuracy gives a value, also 2 (unsurveyed), which S-101 does
/// not list: the line stays an approximate one.
fn tgp_edge_quality(rcid: u32) callconv(.c) c_int {
    const c = g_ctx orelse return 0;
    const v = c.cell.edges.get(rcid) orelse return 0;
    const q = c.cell.vectors[v].quapos;
    if (!s57.isLowAccuracyQuapos(q)) return 0;
    return @intCast(adapter.s65RemapQuapos(q) orelse 4);
}

/// The settings of feature i in a danger pass. Gives 0 in each other pass.
fn tgp_danger_settings(i: usize, contour: *f64, depth: *f64, shallow: *c_int) callconv(.c) c_int {
    const c = g_ctx orelse return 0;
    if (i >= c.settings.len) return 0;
    contour.* = c.settings[i].safety_contour;
    depth.* = c.settings[i].safety_depth;
    shallow.* = @intFromBool(c.settings[i].shallow_water_dangers);
    return 1;
}

fn eqlAny(role: []const u8, names: []const []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, role, n)) return true;
    return false;
}

/// True when an FFPT pointer with relationship indicator `rind` (1=master,
/// 2=slave, 3=peer) satisfies an S-101 association `roleCode`. S-57 FFPT carries
/// only the RIND, not the S-101 role, so the role of the REFERENCED feature is
/// derived from it: a master pointer means the referenced object is the
/// collection/whole/structure, a slave pointer means it is the component/part/
/// equipment. In practice NOAA encodes aids-to-navigation as the structure (beacon/
/// buoy) carrying a SLAVE pointer to its equipment (LIGHTS/DAYMAR/TOPMAR), so
/// `theEquipment`/`theComponent` map to RIND=2. An empty role (the framework's nil)
/// matches any pointer; an unrecognised role is permissive (matches any) rather than
/// silently dropping an association the caller only existence-checks.
fn roleMatchesRind(role: []const u8, rind: u8) bool {
    if (role.len == 0) return true;
    if (eqlAny(role, &.{ "theStructure", "theCollection", "thePrimaryFeature", "theRoofedStructure", "theUpdate" })) return rind == 1;
    if (eqlAny(role, &.{ "theEquipment", "theComponent", "theSupport", "theAuxiliaryFeature", "theUpdatedObject", "theCartographicText", "thePositionProvider" })) return rind == 2;
    return true;
}

/// This-pass adapted indices of the features that feature `i`'s FFPT pointers
/// reference, restricted to the `assoc` association code and filtered by `role`
/// (RIND-derived; see roleMatchesRind). Backs HostFeatureGetAssociatedFeatureIDs so the
/// framework's StructureEquipment association resolves — DistanceMark's standalone-symbol
/// suppression and the structure->equipment text-placement lookup. The returned indices
/// are the same opaque IDs lp_feature_ids/featureCache use. Writes up to `max` into `out`.
///
/// We MUST honor `assoc`: S-57 FFPT only models the structure<->equipment relationship (a
/// beacon/buoy/landmark and its LIGHTS/DAYMAR/TOPMAR) and carries no S-101 association
/// code, so StructureEquipment is the only code we can answer. The catalogue also queries
/// 'TextAssociation' (PortrayalModel), which S-57 has no representation for. Answering that
/// from FFPT returned wrong-class features, and the framework then read the
/// TextPlacement-only attribute `.textType` on a beacon ("Invalid attribute code textType")
/// -> the rule errored -> Default() painted QUESMRK1 on every FFPT-bearing aid. So any code
/// other than StructureEquipment returns empty. O(frefs), non-empty only for FFPT-bearers.
fn tgp_assoc_features(i: usize, assoc_ptr: [*]const u8, assoc_len: usize, role_ptr: [*]const u8, role_len: usize, out: [*]usize, max: usize) callconv(.c) usize {
    const c = g_ctx orelse return 0;
    if (i >= c.adapted.len) return 0;
    const n = assocFeatures(c, i, assoc_ptr[0..assoc_len], role_ptr[0..role_len], out, max);
    if (c.trace) |t| t.spatial(i, "assoc", n);
    return n;
}

fn assocFeatures(c: *const Ctx, i: usize, assoc: []const u8, role: []const u8, out: [*]usize, max: usize) usize {
    if (!std.mem.eql(u8, assoc, "StructureEquipment")) return 0;
    const fi = c.adapted[i].feature_index;
    if (fi >= c.cell.features.len) return 0;
    const frefs = c.cell.features[fi].frefs;
    var n: usize = 0;
    for (frefs) |fr| {
        if (!roleMatchesRind(role, fr.rind)) continue;
        const tfi = c.cell.featureIndexByFoid(fr.lnam) orelse continue;
        if (tfi >= c.feat_to_adapted.len) continue;
        const aj = c.feat_to_adapted[tfi] orelse continue;
        if (aj == i) continue; // a feature never associates with itself
        if (n >= max) break;
        out[n] = aj;
        n += 1;
    }
    // The pointer of S-57 is on the structure (the master), and it names the
    // equipment as its slave. S-101 lets the equipment ask for its structure, so
    // answer from the pointers that name feature i.
    if (role.len > 0 and !std.mem.eql(u8, role, "theStructure")) return n;
    const structures = c.structures_of.get(fi) orelse return n;
    for (structures.items) |aj| {
        if (n >= max) break;
        if (aj == i or std.mem.indexOfScalar(usize, out[0..n], aj) != null) continue;
        out[n] = aj;
        n += 1;
    }
    return n;
}

/// C calls this with each feature's joined instruction stream.
fn tgp_emit(i: usize, instr_ptr: [*]const u8, instr_len: usize) callconv(.c) void {
    const c = g_ctx orelse return;
    const instr = instr_ptr[0..instr_len];
    if (c.emissions) |*e| e.record(i, instr);
    if (i >= c.results.len) return;
    c.results[i] = c.arena.dupe(u8, instr) catch {
        c.no_memory = true;
        return;
    };
    if (c.trace) |t| t.emit(i, c.results[i]);
    // Diagnostic (TILE57_DEBUG): a feature that couldn't be portrayed carries Default()'s
    // QUESMRK1 "?". Name the exact offender — cell, S-101 class, primitive, S-57 rcid,
    // position — so a "?" on the chart traces to one feature, not an anonymous rule error.
    if (tg_debug_enabled() != 0 and i < c.adapted.len and std.mem.indexOf(u8, instr, "QUESMRK1") != null) {
        const ad = c.adapted[i];
        const in_range = ad.feature_index < c.cell.features.len;
        const rcid: u32 = if (in_range) c.cell.features[ad.feature_index].rcid else 0;
        const objl: u16 = if (in_range) c.cell.features[ad.feature_index].objl else 0;
        const s57acr = catalogue.acronymByObjl(objl) orelse "?"; // S-57 source class, for mis-route triage
        const cell_name = if (c.cell.name.len > 0) c.cell.name else "?";
        if (ad.points.len > 0)
            std.debug.print("[s101:quesmrk] cell={s} class={s} s57={s} prim={s} rcid={d} lonlat={d:.6},{d:.6}\n", .{ cell_name, ad.code, s57acr, ad.primitive, rcid, ad.points[0][0], ad.points[0][1] })
        else
            std.debug.print("[s101:quesmrk] cell={s} class={s} s57={s} prim={s} rcid={d}\n", .{ cell_name, ad.code, s57acr, ad.primitive, rcid });
    }
}

// ---- the rule trace ------------------------------------------------------

/// For the driver of lua_shim.c: -1 when the pass has no trace, else 1 when
/// pass index `i` is traced and 0 when it is not.
fn tgp_traced(i: usize) callconv(.c) c_int {
    const c = g_ctx orelse return -1;
    const t = c.trace orelse return -1;
    return @intFromBool(t.tracesPass(i));
}

/// The kinds of `tgp_trace` (keep in sync with TG_TRACE_* in lua_shim.c).
const TraceKind = enum(c_int) { begin = 0, end = 1, call = 2, err = 3 };

/// The one entry from lua_shim.c into the trace. `begin` (pass index `i`) and
/// `end` mark the dispatch window of a traced feature; `call` gives a rule
/// function (`a` the name, `b` the chunk source, `line`); `err` gives a rule
/// error message in `a`.
fn tgp_trace(kind: c_int, i: usize, a_ptr: ?[*]const u8, a_len: usize, b_ptr: ?[*]const u8, b_len: usize, line: c_int) callconv(.c) void {
    const c = g_ctx orelse return;
    const t = c.trace orelse return;
    const a: []const u8 = if (a_ptr) |p| p[0..a_len] else "";
    const b: []const u8 = if (b_ptr) |p| p[0..b_len] else "";
    switch (std.enums.fromInt(TraceKind, kind) orelse return) {
        .begin => t.begin(i),
        .end => t.end(),
        .call => t.call(a, b, @intCast(@max(line, 0))),
        .err => t.err(a),
    }
}

// ---- entry point ---------------------------------------------------------

/// S-101 context parameters for a portrayal pass. The defaults are the start
/// values of the mariner (style/mariner.zig), which are not the ones of S-52:
/// 10 m in place of 30 m, and the dangers in shallow water on. The tile path
/// uses `bake`, which is fixed, and defers mariner choices to swappable props.
/// A native render passes the mariner's REAL settings here — the rules then evaluate the
/// actual safety contour, boundary style, and point-symbol style, with no
/// prop-swap machinery.
pub const Context = struct {
    plain_boundaries: bool = false, // S-52 §8.6.1 boundary symbolization
    simplified_symbols: bool = false, // S-52 §11.2.2 point-symbol style
    radar_overlay: bool = false,
    four_shades: bool = true,
    full_light_lines: bool = false,
    ignore_scale_minimum: bool = false,
    shallow_water_dangers: bool = true,
    safety_contour: f64 = 10,
    safety_depth: f64 = 10,
    shallow_contour: f64 = 2,
    deep_contour: f64 = 30,
    safety_height: f64 = 0,
    /// ISO 639-2 code the rules match featureName.language against. The
    /// catalogue's GetFeatureName returns the entry whose language equals this
    /// and falls back to the nameUsage 1 entry when none does.
    /// `portrayCellWith` and `portray.cellFeatures` take the code of a mariner:
    /// they map it to the language of the chart (adapter.chartLanguage).
    preferred_language: [:0]const u8 = "eng",
    /// Give DEPARE03 the features on each edge of a depth area, so that it adds
    /// the safety contour of this context to the stream. The bake turns it
    /// off: its safety contour is fixed, and the tiles keep the edges for
    /// each safety contour (s57.safety).
    shared_edges: bool = true,

    /// The context of the tiles. The runs of a danger for the other settings
    /// (dangerRuns) and the style depend on these values.
    /// The rules use the radar setting only for the display plane, so the
    /// tiles get the plane of each mark with the radar on, and a renderer
    /// orders the marks by it only with a radar picture (render.paint.key).
    pub const bake: Context = .{ .radar_overlay = true, .shallow_water_dangers = false, .safety_contour = 30, .safety_depth = 30, .shared_edges = false };

    /// This context with the fields of `change`, such as
    /// `Context.bake.with(.{ .plain_boundaries = true })`. Each pass of the
    /// tiles starts from `bake`, because `.{ ... }` starts from the values of
    /// the mariner.
    pub fn with(self: Context, change: anytype) Context {
        var c = self;
        inline for (comptime std.meta.fieldNames(@TypeOf(change))) |name| @field(c, name) = @field(change, name);
        return c;
    }

    fn toC(self: Context) CContext {
        return .{
            .plain_boundaries = @intFromBool(self.plain_boundaries),
            .simplified_symbols = @intFromBool(self.simplified_symbols),
            .radar_overlay = @intFromBool(self.radar_overlay),
            .four_shades = @intFromBool(self.four_shades),
            .full_light_lines = @intFromBool(self.full_light_lines),
            .ignore_scale_minimum = @intFromBool(self.ignore_scale_minimum),
            .shallow_water_dangers = @intFromBool(self.shallow_water_dangers),
            .safety_contour = self.safety_contour,
            .safety_depth = self.safety_depth,
            .shallow_contour = self.shallow_contour,
            .deep_contour = self.deep_contour,
            .safety_height = self.safety_height,
            .preferred_language = self.preferred_language.ptr,
        };
    }
};

/// Run the S-101 rules over `adapted` with `ov`, returning a stream array indexed
/// by cell.features index (null where the adapted subset doesn't cover a feature,
/// or it emitted nothing). `features_len` is cell.features.len.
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
fn dedupKeyAny(arena: std.mem.Allocator, ad: adapter.Adapted, f: s57.Feature, referenced: *const std.AutoHashMap(u64, void)) []const u8 {
    if (f.frefs.len > 0) return "";
    if (f.foid != 0 and referenced.contains(f.foid)) return "";
    var kb = std.ArrayList(u8).empty;
    kb.appendSlice(arena, ad.code) catch return "";
    kb.append(arena, ':') catch return "";
    kb.appendSlice(arena, ad.primitive) catch return "";
    appendNode(arena, &kb, ad.root) catch return "";
    return kb.items;
}

fn runAdapted(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []const adapter.Adapted, rules_dir: []const u8, pctx: Context) ![]?[]const u8 {
    return runPass(arena, cell, adapted, rules_dir, pctx, null, false);
}

fn runPass(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []const adapter.Adapted, rules_dir: []const u8, pctx: Context, sink: ?*trace.Sink, strict: bool) ![]?[]const u8 {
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
        const key = if (own_edges or (pctx.shared_edges and readsEdges(ad.code))) "" else dedupKey(arena, ad, cell.features[ad.feature_index], &referenced);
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
        try by_edge.append(arena, own_edges);
    }

    const results = try arena.alloc([]const u8, reduced.items.len);
    for (results) |*r| r.* = "";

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

    var ctx = Ctx{ .adapted = reduced.items, .results = results, .arena = arena, .cell = cell, .feat_to_adapted = feat_to_adapted, .trace = sink, .by_edge = by_edge.items };
    if (strict) ctx.emissions = try .init(arena, results.len);
    for (reduced.items, 0..) |ad, i| {
        if (feat_to_adapted[ad.feature_index] != i) continue; // one entry for each structure
        for (cell.features[ad.feature_index].frefs) |fr| {
            if (fr.rind != 2) continue;
            const equipment = cell.featureIndexByFoid(fr.lnam) orelse continue;
            const e = try ctx.structures_of.getOrPutValue(arena, equipment, .empty);
            try e.value_ptr.append(arena, i);
        }
    }
    if (pctx.shared_edges) {
        for (adapted) |ad| {
            if (!readsEdges(ad.code)) continue;
            for (cell.features[ad.feature_index].refs) |ref| {
                if (ref.name.rcnm == s57.RCNM_VE) _ = try ctx.edge_features.getOrPutValue(arena, ref.name.rcid, .empty);
            }
        }
        // A feature that shares its result has the class and the attributes of
        // its representative, which is all that DEPARE03 reads of a neighbour.
        for (adapted, src) |ad, ri| {
            for (cell.features[ad.feature_index].refs) |ref| {
                if (ref.name.rcnm != s57.RCNM_VE) continue;
                const list = ctx.edge_features.getPtr(ref.name.rcid) orelse continue;
                if (std.mem.indexOfScalar(usize, list.items, ri) == null) try list.append(arena, ri);
            }
        }
    }
    g_ctx = &ctx;
    defer g_ctx = null;

    const cctx = pctx.toC();
    try run(&ctx, rules_dir, &cctx);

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

/// Portray a cell: returns an array indexed by cell.features index, each the
/// feature's S-101 instruction stream (or null if the class is unmapped / it
/// emitted nothing). Allocates into `arena` (must outlive tile generation).
extern fn tg_bridge_probe(chunk: [*]const u8, len: usize) callconv(.c) c_int;

/// Test hook: run one Lua chunk against the bridge accessors, with `adapted` as
/// the features of the pass. Returns 0 when the chunk runs, 1 on a Lua error,
/// and 2 when the chunk does not compile.
pub fn probeBridge(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []adapter.Adapted, chunk: []const u8) !c_int {
    const results = try arena.alloc([]const u8, adapted.len);
    for (results) |*r| r.* = "";
    const feat_to_adapted = try arena.alloc(?usize, cell.features.len);
    for (feat_to_adapted) |*x| x.* = null;
    var ctx = Ctx{ .adapted = adapted, .results = results, .arena = arena, .cell = cell, .feat_to_adapted = feat_to_adapted };
    g_ctx = &ctx;
    defer g_ctx = null;
    return tg_bridge_probe(chunk.ptr, chunk.len);
}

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
    const by_feature = try runPass(arena, cell, adapted, rules_dir, ctx, sink, false);
    if (sink.failed) return error.OutOfMemory;
    return drawUnmapped(arena, cell, by_feature, ctx, .all);
}

/// Give each S-57 object with no S-101 class its instructions in `streams`
/// (see unmapped.zig), and give `streams` back.
const UnmappedOf = enum { all, areas };

fn drawUnmapped(arena: std.mem.Allocator, cell: *const s57.Cell, streams: []?[]const u8, ctx: Context, which: UnmappedOf) ![]?[]const u8 {
    if (cell.native) return streams;
    for (cell.features, streams) |f, *st| {
        if (st.* != null or (which == .areas and f.prim != 3) or !unmapped.isUnmapped(f)) continue;
        st.* = try unmapped.stream(arena, f, .{ .plain_boundaries = ctx.plain_boundaries, .radar_overlay = ctx.radar_overlay });
    }
    return streams;
}

fn hasUnmappedArea(cell: *const s57.Cell) bool {
    if (cell.native) return false;
    for (cell.features) |f| if (f.prim == 3 and unmapped.isUnmapped(f)) return true;
    return false;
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
    return drawUnmapped(arena, cell, try runAdapted(arena, cell, adapted, rules_dir, ctx), ctx, .all);
}

/// The instructions of the lights alone, with the settings of the tiles. Only a light
/// has legs and arcs. The place of its text can have a leg too, and it is a feature of
/// its own (TextPlacement).
pub fn lightStreams(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []const adapter.Adapted, rules_dir: []const u8) !?[]const ?[]const u8 {
    var lights = std.ArrayList(adapter.Adapted).empty;
    for (adapted) |ad| {
        if (std.mem.startsWith(u8, ad.code, "Light") or std.mem.eql(u8, ad.code, "TextPlacement")) try lights.append(arena, ad);
    }
    return if (lights.items.len == 0) null else try runAdapted(arena, cell, lights.items, rules_dir, .bake);
}

/// As `portrayCellWithAdapted` with the embedded catalogue, for a view that has no
/// report beside it: a feature that the rules give no outcome is an error.
pub fn portrayCellStrict(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []const adapter.Adapted, ctx: Context) ![]?[]const u8 {
    return drawUnmapped(arena, cell, try runPass(arena, cell, adapted, "", ctx, null, true), ctx, .all);
}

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

/// True for the S-101 classes whose rule compares depths with the settings of
/// the mariner (OBSTRN07 and WRECKS05).
fn isDanger(code: []const u8) bool {
    return eqlAny(code, &.{ "Obstruction", "Wreck", "UnderwaterAwashRock" });
}

fn depthAttr(ad: adapter.Adapted, name: []const u8) ?f64 {
    const v = std.fmt.parseFloat(f64, ad.root.simpleValue(name) orelse return null) catch return null;
    return if (std.math.isFinite(v)) v else null;
}

/// Run the rules one time for each outcome of each danger, in one pass.
/// `prepare` lists the runs, `rules` makes them, in parts when the caller has
/// threads for them, and `finish` gives each danger its outcome. The
/// settings of a run are on the side of the depths of the feature that gives
/// the outcome, so the rules make each choice and this code makes none.
const Dangers = struct {
    cell: *const s57.Cell,
    adapted: []const adapter.Adapted,
    out: []s57.danger.Entry,
    /// For each feature of the cell that is a danger with a choice: the place
    /// of its first run in the results. Dangers of one kind share their runs.
    first_run: []const usize,
    /// The accessors of the rules. `ctx.adapted` has one entry for each run.
    ctx: Ctx,

    fn prepare(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []const adapter.Adapted) !Dangers {
        const Outcome = s57.danger.Outcome;
        const out = try arena.alloc(s57.danger.Entry, cell.features.len);
        @memset(out, .fixed);

        var runs = std.ArrayList(adapter.Adapted).empty;
        var settings = std.ArrayList(DangerSettings).empty;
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
            const own_edges = readsQuality(cell, ad);
            out[ad.feature_index] = .{ .choice = .{ .depth = depth, .water = water, .sounding = sounding, .shoal = @splat(null), .deep = @splat(null) } };
            const kind = if (own_edges or cell.native or !danger_test.share_kinds) "" else dedupKeyAny(arena, ad, cell.features[ad.feature_index], &referenced);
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
                    try runs.append(arena, ad);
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
    fn count(d: *const Dangers) usize {
        return d.ctx.adapted.len;
    }

    /// Makes part `k` of `of` parts: the run `k` and then each `of`-th one. Each
    /// run is alone in the rules, with its own settings, so the parts can run on
    /// threads, each with an `arena` of its own.
    fn rules(d: *const Dangers, arena: std.mem.Allocator, k: usize, of: usize, rules_dir: []const u8) !void {
        if (d.count() == 0) return;
        var ctx = d.ctx;
        ctx.arena = arena;
        ctx.first = k;
        ctx.step = of;
        g_ctx = &ctx;
        defer g_ctx = null;
        const cctx = Context.bake.toC();
        try run(&ctx, rules_dir, &cctx);
    }

    /// The outcome of each danger, after all parts ran.
    fn finish(d: *const Dangers) []const s57.danger.Entry {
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

fn runDangers(arena: std.mem.Allocator, cell: *const s57.Cell, adapted: []const adapter.Adapted, rules_dir: []const u8) ![]const s57.danger.Entry {
    const d = try Dangers.prepare(arena, cell, adapted);
    try d.rules(arena, 0, 1, rules_dir);
    return d.finish();
}

/// A safety contour that gives the outcome `o`, or null when no contour does.
fn contourFor(o: s57.danger.Outcome, depth: f64, water: ?f64) ?f64 {
    return switch (o) {
        .normal => depth - 1,
        .isolated => if (water == null or depth <= water.?) depth else null,
        .shallow => if (water) |w| (if (w >= 0) @max(depth, w) + 1 else null) else null,
    };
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

/// Portray a cell three ways so the client can toggle boundary style (areas) and
/// point-symbol style (points) live: the default pass, a PlainBoundaries pass over
/// only the area features, and a SimplifiedSymbols pass over only the point
/// features. The variant passes portray only the geometry kind whose display they
/// vary (areas for bnd, points for pts) — lines/soundings never read either
/// override — so the extra rule evaluation is bounded to the relevant features.
pub fn portrayCellVariants(arena: std.mem.Allocator, cell: *const s57.Cell, rules_dir: []const u8) !CellPortrayal {
    return portrayCellVariantsAdapted(arena, cell, try adapter.adaptCell(arena, cell), rules_dir);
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
    const danger_parts = if (@import("builtin").single_threaded) 1 else @max(@min(pass_threads, MAX_PASS_THREADS + 1, dangers.count() / MIN_DANGER_PART), 1);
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
    const plain: ?usize = if (areas.items.len > 0 or hasUnmappedArea(cell)) jobs.items.len else null;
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
        for (passes, jobs.items[first_lang..last_lang]) |*pass, job| pass.* = .{ .lang = job.lang, .streams = job.streams };
        cp.national = passes;
    }
    return cp;
}

/// How many threads the passes of one chart can use. The worker of a bake sets
/// it for its thread, as it sets `bake_enc.tile_threads`. With more than 1, the
/// arena of `portrayCellVariants` must take calls from several threads: an
/// `ArenaAllocator` does, when the allocator under it does.
pub threadlocal var pass_threads: usize = 1;

/// One pass of the rules over a chart, with its result.
const Job = struct {
    work: union(enum) {
        /// The features of `adapted` with the settings `ctx`, and with `unmapped`
        /// the drawings of the classes that S-101 does not have.
        streams: struct { adapted: []const adapter.Adapted, ctx: Context, unmapped: ?UnmappedOf = null },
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
                const streams = try runAdapted(arena, cell, w.adapted, rules_dir, w.ctx);
                job.streams = if (w.unmapped) |which| try drawUnmapped(arena, cell, streams, w.ctx, which) else streams;
            },
            .language => |adapted| {
                const z: [:0]const u8 = job.lang_z[0..job.lang.len :0];
                job.streams = try portrayCellWithAdapted(arena, cell, adapted, rules_dir, Context.bake.with(.{ .preferred_language = z }));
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
        const beside = @min(@min(pass_threads, jobs.len), threads.len + 1) -| 1;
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

/// For the tests of the pass of the dangers.
pub const danger_test = struct {
    /// False: each danger runs the rules itself, as before dangers of one
    /// kind shared their runs.
    pub threadlocal var share_kinds: bool = true;
    /// The count of runs of the last pass that this thread prepared.
    pub threadlocal var runs: usize = 0;
};

/// The fewest runs of a part of the pass of the dangers. A part has a Lua state
/// of its own, with the rules loaded, so a small part costs more than it saves.
const MIN_DANGER_PART = 64;

// The C of the embedded Lua (lua_shim.c) calls these. They are hidden, so a
// shared library exports only the API of include/tile57.h (tile57#94).
comptime {
    for ([_][]const u8{
        "tgp_count",
        "tgp_part",
        "tgp_code",
        "tgp_primitive",
        "tgp_simple",
        "tgp_complex_count",
        "tgp_points_count",
        "tgp_point",
        "tgp_colocated",
        "tgp_edge",
        "tgp_edge_features",
        "tgp_edge_quality",
        "tgp_danger_settings",
        "tgp_assoc_features",
        "tgp_emit",
        "tgp_traced",
        "tgp_trace",
    }) |name| @export(&@field(@This(), name), .{ .name = name, .visibility = .hidden });
}
