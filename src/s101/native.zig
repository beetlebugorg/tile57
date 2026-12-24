//! Native S-101 assembly: turn a parsed `dataset.Dataset` into the two things the
//! rendering pipeline consumes, WITHOUT the S-57 -> S-101 adapter:
//!
//!   1. an `s57.Cell` GEOMETRY SHELL — the S-100 spatial records (point / multipoint
//!      / curve / composite-curve / surface) mapped onto the S-57 vector model
//!      (nodes / edges / sounding vectors + per-feature FSPT-style refs), so every
//!      existing geometry, masking, and boolean accessor works unchanged; and
//!   2. `[]adapter.Adapted` PORTRAYAL RECORDS built directly from the S-101 feature
//!      records — class name from the in-band FTCS table, the attribute `CNode` tree
//!      reconstructed from ATTR's PAIX parent links. The S-101 data already speaks
//!      the portrayal vocabulary, so there is nothing to translate.
//!
//! The S-57 `objl`/attribute surrogates on the shell features exist ONLY for the
//! handful of classes `scene.zig` special-cases (soundings, depth contours, dangers,
//! coastline masking, lights); general portrayal flows through the native `Adapted`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const s57 = @import("s57");
const dataset = @import("dataset.zig");
const adapter = @import("adapter.zig");

const CNode = adapter.CNode;
const NameVal = adapter.NameVal;
const ChildEntry = adapter.ChildEntry;

// Internal vector-record name codes for the shell (S-57 conventions the geometry
// accessors key on): points -> connected node (VC), multipoints -> isolated node
// (VI, which holds SG3D), curves -> edge (VE).
const VC = s57.RCNM_VC; // 120
const VI = s57.RCNM_VI; // 110
const VE = s57.RCNM_VE; // 130

pub const Loaded = struct {
    cell: s57.Cell,
    /// Native portrayal records, indexed 1:1 with `cell.features`. Lives in the
    /// cell's arena — valid for the cell's lifetime. Pass to `portray` in place of
    /// `adapter.adaptCell`.
    adapted: []const adapter.Adapted,
};

/// Detect + parse + assemble a native S-101 dataset, applying its `.001…` update
/// chain. On a non-S-101 base returns `error.NotS101` so the caller can fall through
/// to the S-57 reader.
pub fn parseDataset(gpa: Allocator, base: []const u8, updates: []const []const u8) !Loaded {
    return parseResults(gpa, base, updates, null);
}

/// parseDataset, with the result of each update in `results`, which has the
/// length of `updates`.
pub fn parseResults(gpa: Allocator, base: []const u8, updates: []const []const u8, results: ?[]s57.UpdateResult) !Loaded {
    if (!dataset.detect(base)) return error.NotS101;
    var ds = try dataset.parseResults(gpa, base, updates, results);
    defer ds.deinit(); // the shell dupes everything it keeps into its own arena
    var l = try assemble(gpa, &ds);
    errdefer l.cell.deinit();
    // A feature with a class code that no table names is left out.
    if (l.cell.features.len == 0 and ds.features.len > 0) return error.NoFeatures;
    l.cell.updates_applied = ds.updates_applied;
    l.cell.cancelled = ds.cancelled;
    l.cell.missing_records = ds.missing_records;
    // The identity in the fields of the S-57 one, so a reader of the cell does
    // not ask which format the chart has. DSED gives the edition before its dot.
    const ca = l.cell.arena.allocator();
    l.cell.dsid.dsnm = try ca.dupe(u8, ds.dsnm);
    l.cell.dsid.edtn = try ca.dupe(u8, ds.dsed[0 .. std.mem.indexOfScalar(u8, ds.dsed, '.') orelse ds.dsed.len]);
    l.cell.dsid.updn = try std.fmt.allocPrint(ca, "{d}", .{ds.update});
    return l;
}

fn combineOrnt(a: u8, b: u8) u8 {
    return if ((a == 2) != (b == 2)) 2 else 1;
}

/// S-101 class name -> the S-57 object class `scene.zig` keys its special-cases on
/// (soundings, depth areas/contours, dangers, coastline-masking definers, lights),
/// or 0 when the class needs no surrogate (general portrayal is class-name driven).
fn surrogateObjl(class: []const u8) u16 {
    const eql = std.mem.eql;
    if (eql(u8, class, "Sounding")) return 129; // SOUNDG (scene emits the multipoint)
    if (eql(u8, class, "DepthArea")) return 42; // DEPARE
    if (eql(u8, class, "DredgedArea")) return 46; // DRGARE
    if (eql(u8, class, "DepthContour")) return 43; // DEPCNT (VALDCO label)
    if (eql(u8, class, "Obstruction")) return 86; // OBSTRN (danger depth)
    if (eql(u8, class, "UnderwaterAwashRock")) return 153; // UWTROC
    if (eql(u8, class, "Wreck")) return 159; // WRECKS
    if (eql(u8, class, "DataCoverage")) return 302; // M_COVR (quilting)
    if (eql(u8, class, "NavigationalSystemOfMarks")) return 306; // M_NSYS
    if (eql(u8, class, "Coastline")) return 30; // COALNE (coast-coincident masking)
    if (eql(u8, class, "LandArea")) return 71; // LNDARE
    if (eql(u8, class, "ShorelineConstruction")) return 122; // SLCONS
    if (std.mem.startsWith(u8, class, "Light") and !eql(u8, class, "Lighthouse")) return 75; // LIGHTS (range rings)
    return 0;
}

/// The S-57 object class that the safety contour of a depth area edge reads for
/// an S-101 class (s57.safety), or the surrogate of the class.
fn safetyObjl(class: []const u8, objl: u16) u16 {
    const classes = [_]struct { []const u8, u16 }{
        .{ "UnsurveyedArea", 154 }, .{ "DockArea", 45 }, .{ "LockBasin", 79 },
        .{ "River", 114 },          .{ "Lake", 69 },     .{ "Canal", 23 },
        .{ "Gate", 61 },            .{ "Dam", 38 },      .{ "Causeway", 26 },
    };
    for (classes) |c| if (std.mem.eql(u8, class, c[0])) return c[1];
    return objl;
}

/// S-101 simple-attribute name -> the S-57 attribute code `scene.zig`'s special-case
/// branches (and the danger-depth derivation) read directly, or null. General
/// portrayal reads attributes by S-101 NAME through the `CNode`; this is only the
/// bridge for the code-keyed scene branches.
fn surrogateAttr(name: []const u8) ?u16 {
    const eql = std.mem.eql;
    if (eql(u8, name, "scaleMinimum")) return 133; // SCAMIN — S-52 scale-based feature culling
    if (eql(u8, name, "valueOfSounding")) return s57.ATTR_VALSOU; // 179 (danger depth)
    if (eql(u8, name, "valueOfDepthContour")) return s57.ATTR_VALDCO; // 174 (contour label)
    if (eql(u8, name, "depthRangeMinimumValue")) return s57.ATTR_DRVAL1; // 87
    if (eql(u8, name, "depthRangeMaximumValue")) return s57.ATTR_DRVAL2; // 88
    return null;
}

fn assemble(gpa: Allocator, ds: *dataset.Dataset) !Loaded {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    // The working memory of one object, used again for the next one. The arena
    // above gets a copy of the result with its exact length: a list that grows
    // there would leave its unused end and its earlier copies in the chart.
    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();
    const t = scratch.allocator();
    var names: Names = .{ .a = a, .map = .init(gpa) };
    defer names.map.deinit();

    // --- Geometry: spatial records -> S-57 vector model -------------------
    // nodes/edges/sounding_vecs use the gpa (Cell.deinit frees them); the record
    // slices live in the arena. Mirrors s57.parseCellWithUpdates' final Cell.
    var nodes = std.AutoHashMap(u64, s57.LonLat).init(gpa);
    var edges = std.AutoHashMap(u32, usize).init(gpa);
    var sounding_vecs = std.AutoHashMap(u64, usize).init(gpa);
    errdefer {
        nodes.deinit();
        edges.deinit();
        sounding_vecs.deinit();
    }

    // Point records -> connected nodes, keyed by (VC, rcid). Serve both curve
    // endpoints and standalone point-feature geometry.
    for (ds.points) |p| {
        try nodes.put((@as(u64, VC) << 32) | p.rcid, s57.LonLat.init(p.lon, p.lat));
    }

    var vectors = try std.ArrayList(s57.VectorRecord).initCapacity(a, ds.curves.len + ds.multis.len);
    // Curves -> edges (begin/end nodes + interior vertices).
    for (ds.curves) |c| {
        const idx = vectors.items.len;
        try vectors.append(a, .{
            .rcnm = VE,
            .rcid = c.rcid,
            .points = try a.dupe(s57.LonLat, c.interior),
            .soundings = &.{},
            .begin_node = c.begin_rcid,
            .end_node = c.end_rcid,
        });
        try edges.put(c.rcid, idx);
    }
    // Multipoints -> sounding vectors (keyed by (VI, rcid); soundingsFor reads them).
    for (ds.multis) |m| {
        const idx = vectors.items.len;
        try vectors.append(a, .{
            .rcnm = VI,
            .rcid = m.rcid,
            .points = &.{},
            .soundings = try a.dupe(s57.Sounding, m.soundings),
        });
        try sounding_vecs.put((@as(u64, VI) << 32) | m.rcid, idx);
    }

    // Index composites + surfaces for SPAS resolution.
    var comp_index = std.AutoHashMap(u32, dataset.CompositeRec).init(gpa);
    defer comp_index.deinit();
    for (ds.composites) |c| try comp_index.put(c.rcid, c);
    var surf_index = std.AutoHashMap(u32, dataset.SurfaceRec).init(gpa);
    defer surf_index.deinit();
    for (ds.surfaces) |s| try surf_index.put(s.rcid, s);

    // --- Features -> shell features + native Adapted ----------------------
    var n_features: usize = 0;
    var n_adapted: usize = 0;
    for (ds.features) |fr| {
        const class = ds.featureName(fr) orelse continue;
        n_features += 1;
        n_adapted += @intFromBool(isPortrayed(surrogateObjl(class), primOf(fr)));
    }
    var features = try std.ArrayList(s57.Feature).initCapacity(a, n_features);
    var adapted = try std.ArrayList(adapter.Adapted).initCapacity(a, n_adapted);
    // The chart's compilation-scale denominator (S-57 CSCL analog), read from the
    // DataCoverage feature's display-scale metadata — WITHOUT it every native cell
    // defaults to the approach band [z11,13], so a small-scale overview chart with
    // a huge coverage bakes an enormous z13 tile pyramid. The optimum display scale
    // is the intended viewing scale (the natural band); fall back to the max/min.
    // Finest (smallest denominator) across the chart's coverages preserves detail.
    var chart_cscl: i32 = 0;
    // Per-feature pick-report data (parallel to `features`): S-101 class + a JSON of
    // the S-101 attribute tree, so the cursor-pick report serves real S-101 data.
    var pick_classes = try std.ArrayList([]const u8).initCapacity(a, n_features);
    var pick_jsons = try std.ArrayList([]const u8).initCapacity(a, n_features);

    for (ds.features) |fr| {
        _ = scratch.reset(.retain_capacity);
        const class = try names.of(ds.featureName(fr) orelse continue); // unresolved code: skip
        const prim = primOf(fr);

        // Resolve SPAS -> S-57 spatial refs (VC node / VI sounding / VE edges).
        var refs = std.ArrayList(s57.SpatialRef).empty;
        for (fr.spas) |sp| {
            switch (sp.rrnm) {
                dataset.RCNM_POINT => try refs.append(t, .{ .name = .{ .rcnm = VC, .rcid = sp.rrid }, .ornt = 1 }),
                dataset.RCNM_MULTIPOINT => try refs.append(t, .{ .name = .{ .rcnm = VI, .rcid = sp.rrid }, .ornt = 1 }),
                dataset.RCNM_CURVE => try refs.append(t, .{ .name = .{ .rcnm = VE, .rcid = sp.rrid }, .ornt = sp.ornt, .mask = maskFor(fr, sp.rrid) }),
                dataset.RCNM_COMPOSITE => try appendComposite(t, &refs, &comp_index, sp.rrid, sp.ornt, 0, fr),
                dataset.RCNM_SURFACE => {
                    if (surf_index.get(sp.rrid)) |surf| {
                        for (surf.rings) |ring| {
                            switch (ring.rrnm) {
                                dataset.RCNM_CURVE => try refs.append(t, .{ .name = .{ .rcnm = VE, .rcid = ring.rrid }, .ornt = ring.ornt, .usag = ring.usag, .mask = maskFor(fr, ring.rrid) }),
                                dataset.RCNM_COMPOSITE => try appendComposite(t, &refs, &comp_index, ring.rrid, ring.ornt, ring.usag, fr),
                                else => {},
                            }
                        }
                    }
                },
                else => {},
            }
        }

        // Surrogate objl + the code-keyed attrs scene.zig reads directly.
        const objl = surrogateObjl(class);
        var s57attrs = std.ArrayList(s57.Attr).empty;
        for (fr.attrs) |at| {
            if (at.paix != 0) continue; // only top-level simple attrs surrogate
            const nm = ds.attrName(at) orelse continue;
            if (surrogateAttr(nm)) |code| {
                const v = adapter.trimValue(at.val);
                if (v.len > 0) try s57attrs.append(t, .{ .code = code, .value = try a.dupe(u8, v) });
            }
        }
        if (objl == 302) try s57attrs.append(t, .{ .code = 18, .value = "1" }); // CATCOV=1 (coverage)

        const fi = features.items.len;
        try features.append(a, .{
            .rcnm = 100,
            .rcid = fr.rcid,
            .prim = prim,
            .objl = objl,
            .foid = (@as(u64, fr.foid.agen) << 48) | (@as(u64, fr.foid.fidn) << 16) | fr.foid.fids,
            .refs = try a.dupe(s57.SpatialRef, refs.items),
            .attrs = try a.dupe(s57.Attr, s57attrs.items),
        });

        // The S-101 attribute tree, reused for the pick report (all features) and the
        // portrayal Adapted (non-SOUNDG). Class + attribute JSON feed the cursor pick.
        const root = try buildNode(&names, t, ds.*, fr.attrs, 0);
        var jbuf = std.ArrayList(u8).empty;
        try cnodeJson(t, &jbuf, root);
        try pick_classes.append(a, class);
        try pick_jsons.append(a, try a.dupe(u8, jbuf.items));

        // The chart's band scale, from a DataCoverage's display-scale metadata.
        if (std.mem.eql(u8, class, "DataCoverage")) {
            const sv = root.simpleValue("optimumDisplayScale") orelse
                root.simpleValue("maximumDisplayScale") orelse
                root.simpleValue("minimumDisplayScale");
            if (sv) |s| {
                if (std.fmt.parseInt(i32, std.mem.trim(u8, s, " "), 10)) |n| {
                    if (n > 0 and (chart_cscl == 0 or n < chart_cscl)) chart_cscl = n;
                } else |_| {}
            }
        }

        // Native Adapted: class name + CNode tree from ATTR (no adapter). SOUNDG
        // (objl 129) is emitted directly as a multipoint by scene, and a feature with
        // no spatial primitive can't portray — neither goes through the rules (the
        // Sounding rule would error on the multipoint the rule path doesn't model).
        if (isPortrayed(objl, prim)) {
            var points: []const [3]f64 = &.{};
            if (prim == 1 and fr.spas.len > 0 and fr.spas[0].rrnm == dataset.RCNM_POINT) {
                if (nodes.get((@as(u64, VC) << 32) | fr.spas[0].rrid)) |pt| {
                    const one = try a.alloc([3]f64, 1);
                    one[0] = .{ pt.lon(), pt.lat(), 0 };
                    points = one;
                }
            }
            try adapted.append(a, .{
                .feature_index = fi,
                .code = class,
                .primitive = primitiveName(prim),
                .root = root,
                .points = points,
            });
        }
    }

    // Coast-coincident masking set (COALNE/LNDARE/SLCONS edges).
    var coast_edges: std.AutoHashMapUnmanaged(u32, void) = .{};
    for (features.items) |f| {
        if (!s57.isCoastDefiner(f.objl)) continue;
        for (f.refs) |ref| if (ref.name.rcnm == VE) try coast_edges.put(a, ref.name.rcid, {});
    }

    const safety_codes = try a.alloc(u16, features.items.len);
    for (safety_codes, pick_classes.items, features.items) |*c, class, f| c.* = safetyObjl(class, f.objl);

    // FOID -> feature index (feature-to-feature association resolution).
    var n_foids: u32 = 0;
    for (features.items) |f| n_foids += @intFromBool(f.foid != 0);
    var foid_index: std.AutoHashMapUnmanaged(u64, usize) = .{};
    try foid_index.ensureTotalCapacity(a, n_foids);
    for (features.items, 0..) |f, i| {
        if (f.foid != 0) try foid_index.put(a, f.foid, i);
    }

    var file_names = std.ArrayList([]const u8).empty;
    for (ds.features) |r| try appendFileNames(a, &file_names, r.attrs);
    for (ds.infos) |r| try appendFileNames(a, &file_names, r.attrs);

    const own = try a.create([]adapter.Adapted);
    own.* = adapted.items;
    const cell = s57.Cell{
        .native_adapted = @ptrCast(own),
        .params = .{ .comf = @intFromFloat(ds.params.cmfx), .somf = @intFromFloat(ds.params.cmfz), .cscl = chart_cscl },
        .vectors = vectors.items,
        .features = features.items,
        .nodes = nodes,
        .edges = edges,
        .sounding_vecs = sounding_vecs,
        .coast_edges = coast_edges,
        .safety_edges = try s57.safety.edges(a, gpa, features.items, safety_codes),
        .foid_index = foid_index,
        .native = true,
        .pick_class = pick_classes.items,
        .pick_json = pick_jsons.items,
        .file_names = file_names.items,
        .arena = arena,
    };
    return .{ .cell = cell, .adapted = adapted.items };
}

/// Adds each value with a dot before its last 3 or 4 characters.
fn appendFileNames(a: Allocator, out: *std.ArrayList([]const u8), attrs: []const dataset.Attr) !void {
    for (attrs) |at| {
        const v = std.mem.trim(u8, at.val, " ");
        const ext = std.fs.path.extension(v);
        if (ext.len == 4 or ext.len == 5) try out.append(a, try a.dupe(u8, v));
    }
}

/// Serialize a `CNode` attribute tree to a JSON object for the pick report: simple
/// sub-attributes as `"name":"value"` and each complex sub-attribute as
/// `"name":[ {…}, … ]` (its ordered instances). Values are emitted verbatim except
/// for the JSON-mandatory escapes — UTF-8 bytes pass through, so accented text
/// (e.g. a French leading-line note) survives intact.
fn cnodeJson(a: Allocator, buf: *std.ArrayList(u8), node: CNode) !void {
    try buf.append(a, '{');
    var n: usize = 0;
    for (node.simple) |nv| {
        if (n > 0) try buf.append(a, ',');
        try jsonString(a, buf, nv.name);
        try buf.append(a, ':');
        try jsonString(a, buf, nv.value);
        n += 1;
    }
    for (node.children) |ch| {
        if (n > 0) try buf.append(a, ',');
        try jsonString(a, buf, ch.code);
        try buf.appendSlice(a, ":[");
        for (ch.nodes, 0..) |sub, i| {
            if (i > 0) try buf.append(a, ',');
            try cnodeJson(a, buf, sub);
        }
        try buf.append(a, ']');
        n += 1;
    }
    try buf.append(a, '}');
}

/// Append `s` as a JSON string (quotes included): escape `"`, `\`, and C0 control
/// characters; every other byte — including UTF-8 continuation bytes — passes through.
fn jsonString(a: Allocator, buf: *std.ArrayList(u8), s: []const u8) !void {
    try buf.append(a, '"');
    for (s) |c| switch (c) {
        '"' => try buf.appendSlice(a, "\\\""),
        '\\' => try buf.appendSlice(a, "\\\\"),
        '\n' => try buf.appendSlice(a, "\\n"),
        '\r' => try buf.appendSlice(a, "\\r"),
        '\t' => try buf.appendSlice(a, "\\t"),
        else => if (c < 0x20) {
            var hb: [6]u8 = undefined;
            try buf.appendSlice(a, std.fmt.bufPrint(&hb, "\\u{x:0>4}", .{c}) catch unreachable);
        } else try buf.append(a, c),
    };
    try buf.append(a, '"');
}

/// The MASK indicator (1=mask/not-drawn, else 0) a feature applies to boundary
/// spatial record `rrid`, if any.
fn maskFor(fr: dataset.FeatureRec, rrid: u32) u8 {
    for (fr.spas) |sp| if (sp.rrid == rrid and sp.mask == 1) return 1;
    return 0;
}

/// Expand a composite curve into its constituent curve edges as feature refs,
/// composing the outer orientation with each member's.
fn appendComposite(
    a: Allocator,
    refs: *std.ArrayList(s57.SpatialRef),
    comp_index: *std.AutoHashMap(u32, dataset.CompositeRec),
    comp_rcid: u32,
    ornt: u8,
    usag: u8,
    fr: dataset.FeatureRec,
) !void {
    const comp = comp_index.get(comp_rcid) orelse return;
    for (comp.members) |m| {
        try refs.append(a, .{
            .name = .{ .rcnm = VE, .rcid = m.rrid },
            .ornt = combineOrnt(ornt, m.ornt),
            .usag = usag,
            .mask = maskFor(fr, m.rrid),
        });
    }
}

/// The geometry primitive of an object: 1 point, 2 curve, 3 surface, 255 none.
fn primOf(fr: dataset.FeatureRec) u8 {
    if (fr.spas.len == 0) return 255;
    return switch (fr.spas[0].rrnm) {
        dataset.RCNM_POINT, dataset.RCNM_MULTIPOINT => 1,
        dataset.RCNM_CURVE, dataset.RCNM_COMPOSITE => 2,
        dataset.RCNM_SURFACE => 3,
        else => 255,
    };
}

/// True when the object goes through the portrayal rules.
fn isPortrayed(objl: u16, prim: u8) bool {
    return objl != 129 and primitiveName(prim).len > 0;
}

/// The names of classes and attributes. A chart repeats a few hundred names
/// for each of its objects, so it keeps each one time.
const Names = struct {
    a: Allocator,
    map: std.StringHashMap(void),

    fn of(self: *Names, name: []const u8) ![]const u8 {
        if (self.map.getKey(name)) |k| return k;
        const k = try self.a.dupe(u8, name);
        try self.map.put(k, {});
        return k;
    }
};

fn primitiveName(prim: u8) []const u8 {
    return switch (prim) {
        1 => "Point",
        2 => "Curve",
        3 => "Surface",
        else => "",
    };
}

/// Build the `CNode` sub-tree rooted at the attribute occupying 1-based position
/// `parent_pos` (0 = the feature root). Direct children are the ATTR records whose
/// `paix == parent_pos`; a child that is itself a parent (some record's `paix`
/// equals its position) becomes a nested complex `ChildEntry`, otherwise a simple
/// `NameVal` leaf. Repeated simple values under the same name are comma-joined, so
/// the portrayal host splits them exactly as it does S-57 list attributes.
///
/// Each attribute names one parent, so the walk from the root reaches each
/// attribute at most one time, and a parent cycle is never reached from the
/// root. `depth` bounds the recursion: a chain deeper than max_attr_depth
/// gives error.AttrTooDeep. dataset.parseAttrs caps the attribute count, so a
/// position always fits in u16.
///
/// The node is in the arena of `names`, with exact lengths. `t` is the working
/// memory, which the caller frees.
fn buildNode(names: *Names, t: Allocator, ds: dataset.Dataset, attrs: []const dataset.Attr, parent_pos: u16) !CNode {
    if (attrs.len > dataset.max_attrs) return error.TooManyAttributes;
    return buildNodeAt(names, t, ds, attrs, parent_pos, 0);
}

/// The deepest nesting of complex attributes. Real S-101 data nests a few
/// levels.
pub const max_attr_depth = 32;

/// A simple attribute under construction: its name and the comma-joined
/// values, in one buffer that grows.
const SimpleBuf = struct { name: []const u8, value: std.ArrayList(u8) };

fn buildNodeAt(names: *Names, t: Allocator, ds: dataset.Dataset, attrs: []const dataset.Attr, parent_pos: u16, depth: usize) !CNode {
    const a = names.a;
    if (depth > max_attr_depth) return error.AttrTooDeep;
    var simple = std.ArrayList(SimpleBuf).empty;
    // Parallel insertion-ordered lists: a complex-attribute NAME and its instances.
    // A feature has only a handful of distinct complex children, so a linear scan
    // to group instances by name is cheaper than a map.
    var child_names = std.ArrayList([]const u8).empty;
    var child_lists = std.ArrayList(std.ArrayList(CNode)).empty;

    for (attrs, 0..) |at, i| {
        if (at.paix != parent_pos) continue;
        const pos = std.math.cast(u16, i + 1) orelse return error.TooManyAttributes;
        const name = ds.attrName(at) orelse continue;
        if (isParent(attrs, pos)) {
            const node = try buildNodeAt(names, t, ds, attrs, pos, depth + 1);
            var slot: ?usize = null;
            for (child_names.items, 0..) |nm, k| if (std.mem.eql(u8, nm, name)) {
                slot = k;
            };
            if (slot) |k| {
                try child_lists.items[k].append(t, node);
            } else {
                try child_names.append(t, name);
                var list = std.ArrayList(CNode).empty;
                try list.append(t, node);
                try child_lists.append(t, list);
            }
        } else {
            const v = adapter.trimValue(at.val);
            if (v.len == 0) continue; // a blank simple attr means "absent"
            try appendSimple(t, &simple, name, v);
        }
    }

    const children = try a.alloc(ChildEntry, child_names.items.len);
    for (child_names.items, child_lists.items, 0..) |nm, list, k| {
        children[k] = .{ .code = try names.of(nm), .nodes = try a.dupe(CNode, list.items) };
    }
    const simple_out = try a.alloc(NameVal, simple.items.len);
    for (simple.items, simple_out) |sb, *nv| nv.* = .{ .name = try names.of(sb.name), .value = try a.dupe(u8, sb.value.items) };
    return .{ .simple = simple_out, .children = children };
}

/// True when some ATTR record names `pos` as its parent (so `pos` is a complex
/// container, not a simple leaf).
fn isParent(attrs: []const dataset.Attr, pos: u16) bool {
    for (attrs) |at| if (at.paix == pos) return true;
    return false;
}

/// Add a simple value under `name`, comma-joining a repeated name into a list.
/// The values of one name grow in one buffer, so a name that repeats costs
/// linear time and memory.
fn appendSimple(a: Allocator, simple: *std.ArrayList(SimpleBuf), name: []const u8, v: []const u8) !void {
    for (simple.items) |*sb| if (std.mem.eql(u8, sb.name, name)) {
        try sb.value.append(a, ',');
        try sb.value.appendSlice(a, v);
        return;
    };
    var value = std.ArrayList(u8).empty;
    try value.appendSlice(a, v);
    try simple.append(a, .{ .name = name, .value = value });
}

// -------------------------------------------------------------------------
/// `buildNode` with all its memory from the arena `ar`.
fn testNode(ar: Allocator, ds: dataset.Dataset, attrs: []const dataset.Attr, parent_pos: u16) !CNode {
    var names: Names = .{ .a = ar, .map = .init(ar) };
    return buildNode(&names, ar, ds, attrs, parent_pos);
}

test "buildNode reconstructs the complex-attribute tree from PAIX links" {
    // A minimal dataset with an attribute code table and a nested tree:
    //   pos1 simpleTop = "5"            (paix 0)
    //   pos2 container  = ""            (paix 0, complex)
    //   pos3 childA     = "1"           (paix 2)
    //   pos4 childB     = "2"           (paix 2)
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const ar = arena.allocator();

    var ds: dataset.Dataset = .{ .arena = undefined };
    try ds.attr_codes.by_code.put(ar, 1, "simpleTop");
    try ds.attr_codes.by_code.put(ar, 2, "container");
    try ds.attr_codes.by_code.put(ar, 3, "childA");
    try ds.attr_codes.by_code.put(ar, 4, "childB");
    const attrs = [_]dataset.Attr{
        .{ .natc = 1, .atix = 1, .paix = 0, .atin = 1, .val = "5" },
        .{ .natc = 2, .atix = 1, .paix = 0, .atin = 1, .val = "" },
        .{ .natc = 3, .atix = 1, .paix = 2, .atin = 1, .val = "1" },
        .{ .natc = 4, .atix = 1, .paix = 2, .atin = 1, .val = "2" },
    };
    const root = try testNode(ar, ds, &attrs, 0);
    try std.testing.expectEqualStrings("5", root.simpleValue("simpleTop").?);
    try std.testing.expectEqual(@as(usize, 1), root.childCount("container"));
    const c = root.resolve("container:1").?;
    try std.testing.expectEqualStrings("1", c.simpleValue("childA").?);
    try std.testing.expectEqualStrings("2", c.simpleValue("childB").?);
}

/// A dataset whose attribute code `n` is named "a<n>", for codes 1..8.
fn testDataset(ar: Allocator) !dataset.Dataset {
    var ds: dataset.Dataset = .{ .arena = undefined };
    const names = [_][]const u8{ "a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8" };
    for (names, 1..) |nm, code| try ds.attr_codes.by_code.put(ar, @intCast(code), nm);
    return ds;
}

test "buildNode skips parent cycles and self-parents that the root cannot reach" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const ds = try testDataset(ar);
    // pos1 -> pos2 -> pos1 is a cycle, pos3 is its own parent, pos4 is a root
    // leaf (the control).
    const attrs = [_]dataset.Attr{
        .{ .natc = 1, .atix = 1, .paix = 2, .atin = 1, .val = "x" },
        .{ .natc = 2, .atix = 1, .paix = 1, .atin = 1, .val = "y" },
        .{ .natc = 3, .atix = 1, .paix = 3, .atin = 1, .val = "z" },
        .{ .natc = 4, .atix = 1, .paix = 0, .atin = 1, .val = "ok" },
    };
    const root = try testNode(ar, ds, &attrs, 0);
    try std.testing.expectEqualStrings("ok", root.simpleValue("a4").?);
    try std.testing.expectEqual(@as(usize, 1), root.simple.len);
    try std.testing.expectEqual(@as(usize, 0), root.children.len);
}

test "buildNode stops a chain deeper than max_attr_depth" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const ds = try testDataset(ar);
    // A chain: position k + 1 is the child of position k.
    const n = max_attr_depth + 3;
    var attrs: [n]dataset.Attr = undefined;
    for (&attrs, 0..) |*at, k| at.* = .{ .natc = 1, .atix = 1, .paix = @intCast(k), .atin = 1, .val = "v" };
    try std.testing.expectError(error.AttrTooDeep, testNode(ar, ds, &attrs, 0));
    // A chain at the limit is good.
    const at_limit = attrs[0 .. max_attr_depth + 1];
    const root = try testNode(ar, ds, at_limit, 0);
    try std.testing.expectEqual(@as(usize, 1), root.childCount("a1"));
}

test "repeated simple values join in one buffer" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const ds = try testDataset(ar);
    var attrs: [1000]dataset.Attr = undefined;
    for (&attrs) |*at| at.* = .{ .natc = 1, .atix = 1, .paix = 0, .atin = 1, .val = "7" };
    const root = try testNode(ar, ds, &attrs, 0);
    const v = root.simpleValue("a1").?;
    try std.testing.expectEqual(@as(usize, 1999), v.len);
    try std.testing.expectEqualStrings("7,7", v[0..3]);
}

test "parseAttrs and buildNode survive truncated and changed ATTR fields" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const ar = arena.allocator();
    const ds = try testDataset(ar);
    // A small valid tree: two root leaves, a container with two children,
    // and a nested container.
    const recs = [_]struct { u16, u16, []const u8 }{
        .{ 1, 0, "5" }, .{ 2, 0, "" },  .{ 3, 2, "1" }, .{ 4, 2, "2" },
        .{ 5, 2, "" },  .{ 6, 5, "x" }, .{ 7, 0, "y" },
    };
    var good = std.ArrayList(u8).empty;
    for (recs) |r| {
        var b: [7]u8 = undefined;
        std.mem.writeInt(u16, b[0..2], r[0], .little);
        std.mem.writeInt(u16, b[2..4], 1, .little);
        std.mem.writeInt(u16, b[4..6], r[1], .little);
        b[6] = 1;
        try good.appendSlice(ar, &b);
        try good.appendSlice(ar, r[2]);
        try good.append(ar, 0x1f);
    }
    var work = std.heap.ArenaAllocator.init(gpa);
    defer work.deinit();
    const run = struct {
        fn f(w: Allocator, d: dataset.Dataset, bytes: []const u8) void {
            const attrs = dataset.parseAttrsForTest(w, bytes, d.attr_codes) catch return;
            _ = testNode(w, d, attrs, 0) catch {};
        }
    }.f;
    {
        const attrs = try dataset.parseAttrsForTest(work.allocator(), good.items, ds.attr_codes);
        const root = try testNode(work.allocator(), ds, attrs, 0);
        try std.testing.expectEqualStrings("x", root.resolve("a2:1;a5:1").?.simpleValue("a6").?);
    }
    for (0..good.items.len) |n| {
        _ = work.reset(.retain_capacity);
        run(work.allocator(), ds, good.items[0..n]);
    }
    const copy = try ar.dupe(u8, good.items);
    var prng = std.Random.DefaultPrng.init(0x5EED);
    const rnd = prng.random();
    for (0..5000) |_| {
        @memcpy(copy, good.items);
        for (0..1 + rnd.uintLessThan(usize, 4)) |_| copy[rnd.uintLessThan(usize, copy.len)] = rnd.int(u8);
        _ = work.reset(.retain_capacity);
        run(work.allocator(), ds, copy);
    }
}

test "a node stays whole when the working memory goes, and has each name one time" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const ds = try testDataset(ar);
    // a1 = "x,y" (two records), a2 = { a1 = "z" }, twice.
    const attrs = [_]dataset.Attr{
        .{ .natc = 1, .atix = 1, .paix = 0, .atin = 1, .val = "x" },
        .{ .natc = 1, .atix = 2, .paix = 0, .atin = 1, .val = "y" },
        .{ .natc = 2, .atix = 1, .paix = 0, .atin = 1, .val = "" },
        .{ .natc = 1, .atix = 1, .paix = 3, .atin = 1, .val = "z" },
        .{ .natc = 2, .atix = 2, .paix = 0, .atin = 1, .val = "" },
        .{ .natc = 1, .atix = 1, .paix = 5, .atin = 1, .val = "w" },
    };
    var names: Names = .{ .a = ar, .map = .init(std.testing.allocator) };
    defer names.map.deinit();
    const root = blk: {
        // The testing allocator writes over memory that is given back.
        var scratch = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer scratch.deinit();
        break :blk try buildNode(&names, scratch.allocator(), ds, &attrs, 0);
    };
    try std.testing.expectEqualStrings("x,y", root.simpleValue("a1").?);
    try std.testing.expectEqual(@as(usize, 2), root.childCount("a2"));
    const one = root.resolve("a2:1").?;
    const two = root.resolve("a2:2").?;
    try std.testing.expectEqualStrings("z", one.simpleValue("a1").?);
    try std.testing.expectEqualStrings("w", two.simpleValue("a1").?);
    try std.testing.expectEqual(root.simple[0].name.ptr, one.simple[0].name.ptr);
    try std.testing.expectEqual(one.simple[0].name.ptr, two.simple[0].name.ptr);
    try std.testing.expectEqual(@as(u32, 2), names.map.count());
}
