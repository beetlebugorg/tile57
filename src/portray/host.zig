//! The side of the chart for the rules of S-101: what the embedded Lua asks
//! about the features of a pass (the `tgp_*` functions, which lua_shim.c calls),
//! and where it brings the instructions of each feature.

const std = @import("std");
const s57 = @import("s57");
const adapter = @import("s101").adapter;
const catalogue = @import("s101").catalogue; // S-57 OBJL -> acronym for the quesmrk diagnostic
const trace = @import("trace.zig");
const Emissions = @import("emissions.zig").Emissions;
const engine = @import("rule_options").engine;
const has_lua = @import("rule_options").lua;
const context = @import("context.zig");
const Context = context.Context;
const CContext = context.CContext;

pub const Ctx = struct {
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
pub const DangerSettings = struct {
    safety_contour: f64,
    safety_depth: f64,
    shallow_water_dangers: bool,
};

/// True for the classes whose rule (DEPARE03) reads the features on each edge.
pub fn readsEdges(code: []const u8) bool {
    return std.mem.eql(u8, code, "DepthArea") or std.mem.eql(u8, code, "DredgedArea");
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
pub fn run(ctx: *Ctx, rules_dir: []const u8, settings: Context) error{ OutOfMemory, PortrayalFailed }!void {
    const no_memory = -101; // TG_NO_MEMORY of lua_shim.c
    g_ctx = ctx;
    defer g_ctx = null;
    const status = tg_portray_run(rules_dir.ptr, rules_dir.len, &settings.toC());
    if (status == no_memory or ctx.no_memory) return error.OutOfMemory;
    if (engine == .compare and status != 0) return error.PortrayalFailed;
    if (ctx.emissions) |e| try e.finish(status);
}

extern fn tg_bridge_probe(chunk: [*]const u8, len: usize) callconv(.c) c_int;

/// Runs one Lua chunk against the accessors, with the features of `ctx`. Gives
/// 0 when the chunk runs, 1 on a Lua error, and 2 when it does not compile.
pub fn probe(ctx: *Ctx, chunk: []const u8) c_int {
    g_ctx = ctx;
    defer g_ctx = null;
    return tg_bridge_probe(chunk.ptr, chunk.len);
}

// Suppress the per-cell "[s101] portrayed …" stderr summary (extern in lua_shim.c).
extern fn tg_set_quiet(q: c_int) callconv(.c) void;

// TILE57_DEBUG env gate (extern in lua_shim.c), shared with the framework Debug channel —
// gates the per-feature QUESMRK1 diagnostic in tgp_emit.
extern fn tg_debug_enabled() callconv(.c) c_int;

/// Silence the per-cell portrayal stderr summary — set before a parallel bake so
/// concurrent threads don't garble progress output.
pub fn setQuiet(quiet: bool) void {
    if (has_lua) tg_set_quiet(if (quiet) 1 else 0);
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

pub fn eqlAny(role: []const u8, names: []const []const u8) bool {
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

// The C of the embedded Lua (lua_shim.c) calls these. They are hidden, so a
// shared library exports only the API of include/tile57.h (tile57#94).
comptime {
    if (has_lua) for ([_][]const u8{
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
