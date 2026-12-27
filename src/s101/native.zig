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

    var vectors = std.ArrayList(s57.VectorRecord).empty;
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
    var features = std.ArrayList(s57.Feature).empty;
    var adapted = std.ArrayList(adapter.Adapted).empty;
    // The chart's compilation-scale denominator (S-57 CSCL analog), read from the
    // DataCoverage feature's display-scale metadata — WITHOUT it every native cell
    // defaults to the approach band [z11,13], so a small-scale overview chart with
    // a huge coverage bakes an enormous z13 tile pyramid. The optimum display scale
    // is the intended viewing scale (the natural band); fall back to the max/min.
    // Finest (smallest denominator) across the chart's coverages preserves detail.
    var chart_cscl: i32 = 0;
    // Per-feature pick-report data (parallel to `features`): S-101 class + a JSON of
    // the S-101 attribute tree, so the cursor-pick report serves real S-101 data.
    var pick_classes = std.ArrayList([]const u8).empty;
    var pick_jsons = std.ArrayList([]const u8).empty;

    var n_refs: usize = 0;
    for (ds.features) |fr| {
        const class = ds.featureName(fr) orelse continue; // unresolved code: skip
        const prim: u8 = if (fr.spas.len == 0) 255 else switch (fr.spas[0].rrnm) {
            dataset.RCNM_POINT, dataset.RCNM_MULTIPOINT => 1,
            dataset.RCNM_CURVE, dataset.RCNM_COMPOSITE => 2,
            dataset.RCNM_SURFACE => 3,
            else => 255,
        };

        // Resolve SPAS -> S-57 spatial refs (VC node / VI sounding / VE edges).
        var refs = std.ArrayList(s57.SpatialRef).empty;
        var masked: Masked = .empty;
        for (fr.spas) |sp| if (sp.mask == 1) try masked.put(a, sp.rrid, {});
        for (fr.spas) |sp| {
            switch (sp.rrnm) {
                dataset.RCNM_POINT => try refs.append(a, .{ .name = .{ .rcnm = VC, .rcid = sp.rrid }, .ornt = 1 }),
                dataset.RCNM_MULTIPOINT => try refs.append(a, .{ .name = .{ .rcnm = VI, .rcid = sp.rrid }, .ornt = 1 }),
                dataset.RCNM_CURVE => try refs.append(a, .{ .name = .{ .rcnm = VE, .rcid = sp.rrid }, .ornt = sp.ornt, .mask = maskFor(&masked, sp.rrid) }),
                dataset.RCNM_COMPOSITE => try appendComposite(a, &refs, n_refs, &comp_index, sp.rrid, sp.ornt, 0, &masked),
                dataset.RCNM_SURFACE => {
                    if (surf_index.get(sp.rrid)) |surf| {
                        if (n_refs + refs.items.len + surf.rings.len > MAX_REFS) return error.TooLarge;
                        for (surf.rings) |ring| {
                            switch (ring.rrnm) {
                                dataset.RCNM_CURVE => try refs.append(a, .{ .name = .{ .rcnm = VE, .rcid = ring.rrid }, .ornt = ring.ornt, .usag = ring.usag, .mask = maskFor(&masked, ring.rrid) }),
                                dataset.RCNM_COMPOSITE => try appendComposite(a, &refs, n_refs, &comp_index, ring.rrid, ring.ornt, ring.usag, &masked),
                                else => {},
                            }
                        }
                    }
                },
                else => {},
            }
        }
        n_refs += refs.items.len;
        if (n_refs > MAX_REFS) return error.TooLarge;

        // Surrogate objl + the code-keyed attrs scene.zig reads directly.
        const objl = surrogateObjl(class);
        var s57attrs = std.ArrayList(s57.Attr).empty;
        for (fr.attrs) |at| {
            if (at.paix != 0) continue; // only top-level simple attrs surrogate
            const nm = ds.attrName(at) orelse continue;
            if (surrogateAttr(nm)) |code| {
                const v = adapter.trimValue(at.val);
                if (v.len > 0) try s57attrs.append(a, .{ .code = code, .value = try a.dupe(u8, v) });
            }
        }
        if (objl == 302) try s57attrs.append(a, .{ .code = 18, .value = "1" }); // CATCOV=1 (coverage)

        const fi = features.items.len;
        try features.append(a, .{
            .rcnm = 100,
            .rcid = fr.rcid,
            .prim = prim,
            .objl = objl,
            .foid = (@as(u64, fr.foid.agen) << 48) | (@as(u64, fr.foid.fidn) << 16) | fr.foid.fids,
            .refs = refs.items,
            .attrs = s57attrs.items,
        });

        // The S-101 attribute tree, reused for the pick report (all features) and the
        // portrayal Adapted (non-SOUNDG). Class + attribute JSON feed the cursor pick.
        const root = try buildNode(a, ds.*, fr.attrs, 0);
        var jbuf = std.ArrayList(u8).empty;
        try cnodeJson(a, &jbuf, root);
        try pick_classes.append(a, try a.dupe(u8, class));
        try pick_jsons.append(a, jbuf.items);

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
        const primitive = primitiveName(prim);
        if (objl != 129 and primitive.len > 0) {
            var points: []const [3]f64 = &.{};
            if (prim == 1 and fr.spas.len > 0 and fr.spas[0].rrnm == dataset.RCNM_POINT) {
                if (nodes.get((@as(u64, VC) << 32) | fr.spas[0].rrid)) |pt| {
                    const one = try a.alloc([3]f64, 1);
                    one[0] = .{ pt.lon(), pt.lat(), 0 };
                    points = one;
                }
            }
            // Only the rules see the careful depth. The query gives what the chart has.
            var portrayed = root;
            if (adapter.missingClearanceDepth(class, root)) |depth| {
                portrayed.simple = try std.mem.concat(a, NameVal, &.{ root.simple, &.{
                    .{ .name = "defaultClearanceDepth", .value = try adapter.fmtFloat(a, depth) },
                } });
            }
            try adapted.append(a, .{
                .feature_index = fi,
                .code = try a.dupe(u8, class),
                .primitive = primitive,
                .root = portrayed,
                .points = points,
            });
        }
    }

    try s57.checkUse(vectors.items, features.items, &edges, &sounding_vecs);

    // Coast-coincident masking set (COALNE/LNDARE/SLCONS edges).
    var coast_edges: std.AutoHashMapUnmanaged(u32, void) = .{};
    for (features.items) |f| {
        if (!s57.isCoastDefiner(f.objl)) continue;
        for (f.refs) |ref| if (ref.name.rcnm == VE) try coast_edges.put(a, ref.name.rcid, {});
    }

    const safety_codes = try a.alloc(u16, features.items.len);
    for (safety_codes, pick_classes.items, features.items) |*c, class, f| c.* = safetyObjl(class, f.objl);

    // FOID -> feature index (feature-to-feature association resolution).
    var foid_index: std.AutoHashMapUnmanaged(u64, usize) = .{};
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

/// The most edges that all features of a chart may name. A surface can name one long
/// composite many times, so a small file could give endless lists. The longest list of
/// a chart in the test data of the IHO is far below it.
const MAX_REFS = 4_000_000;

/// The spatial records that a feature masks.
const Masked = std.AutoHashMapUnmanaged(u32, void);

/// The MASK indicator (1=mask/not-drawn, else 0) a feature applies to boundary
/// spatial record `rrid`, if any.
fn maskFor(masked: *const Masked, rrid: u32) u8 {
    return @intFromBool(masked.contains(rrid));
}

/// Expand a composite curve into its constituent curve edges as feature refs,
/// composing the outer orientation with each member's.
fn appendComposite(
    a: Allocator,
    refs: *std.ArrayList(s57.SpatialRef),
    n_refs: usize,
    comp_index: *std.AutoHashMap(u32, dataset.CompositeRec),
    comp_rcid: u32,
    ornt: u8,
    usag: u8,
    masked: *const Masked,
) !void {
    const comp = comp_index.get(comp_rcid) orelse return;
    if (n_refs + refs.items.len + comp.members.len > MAX_REFS) return error.TooLarge;
    for (comp.members) |m| {
        try refs.append(a, .{
            .name = .{ .rcnm = VE, .rcid = m.rrid },
            .ornt = combineOrnt(ornt, m.ornt),
            .usag = usag,
            .mask = maskFor(masked, m.rrid),
        });
    }
}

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
fn buildNode(a: Allocator, ds: dataset.Dataset, attrs: []const dataset.Attr, parent_pos: u16) !CNode {
    if (attrs.len > dataset.max_attrs) return error.TooManyAttributes;
    return buildNodeAt(a, ds, attrs, parent_pos, 0);
}

/// The deepest nesting of complex attributes. Real S-101 data nests a few
/// levels.
pub const max_attr_depth = 32;

/// A simple attribute under construction: its name and the comma-joined
/// values, in one buffer that grows.
const SimpleBuf = struct { name: []const u8, value: std.ArrayList(u8) };

fn buildNodeAt(a: Allocator, ds: dataset.Dataset, attrs: []const dataset.Attr, parent_pos: u16, depth: usize) !CNode {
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
            const node = try buildNodeAt(a, ds, attrs, pos, depth + 1);
            var slot: ?usize = null;
            for (child_names.items, 0..) |nm, k| if (std.mem.eql(u8, nm, name)) {
                slot = k;
            };
            if (slot) |k| {
                try child_lists.items[k].append(a, node);
            } else {
                try child_names.append(a, name);
                var list = std.ArrayList(CNode).empty;
                try list.append(a, node);
                try child_lists.append(a, list);
            }
        } else {
            const v = adapter.trimValue(at.val);
            if (v.len == 0) continue; // a blank simple attr means "absent"
            try appendSimple(a, &simple, name, v);
        }
    }

    var children = try a.alloc(ChildEntry, child_names.items.len);
    for (child_names.items, child_lists.items, 0..) |nm, list, k| {
        children[k] = .{ .code = try a.dupe(u8, nm), .nodes = list.items };
    }
    const simple_out = try a.alloc(NameVal, simple.items.len);
    for (simple.items, simple_out) |sb, *nv| nv.* = .{ .name = sb.name, .value = sb.value.items };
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
    try simple.append(a, .{ .name = try a.dupe(u8, name), .value = value });
}

// -------------------------------------------------------------------------
test "a small chart cannot take its points without a limit" {
    const gpa = std.testing.allocator;
    const testchart = @import("testchart.zig");
    const some = try testchart.s101Repeated(gpa, 10);
    defer gpa.free(some);
    var ok = try parseDataset(gpa, some, &.{});
    ok.cell.deinit();
    const many = try testchart.s101Repeated(gpa, 110);
    defer gpa.free(many);
    try std.testing.expect(many.len < 8000);
    try std.testing.expectError(error.TooLarge, parseDataset(gpa, many, &.{}));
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
    const root = try buildNode(ar, ds, &attrs, 0);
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
    const root = try buildNode(ar, ds, &attrs, 0);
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
    try std.testing.expectError(error.AttrTooDeep, buildNode(ar, ds, &attrs, 0));
    // A chain at the limit is good.
    const at_limit = attrs[0 .. max_attr_depth + 1];
    const root = try buildNode(ar, ds, at_limit, 0);
    try std.testing.expectEqual(@as(usize, 1), root.childCount("a1"));
}

test "repeated simple values join in one buffer" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const ds = try testDataset(ar);
    var attrs: [1000]dataset.Attr = undefined;
    for (&attrs) |*at| at.* = .{ .natc = 1, .atix = 1, .paix = 0, .atin = 1, .val = "7" };
    const root = try buildNode(ar, ds, &attrs, 0);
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
            _ = buildNode(w, d, attrs, 0) catch {};
        }
    }.f;
    {
        const attrs = try dataset.parseAttrsForTest(work.allocator(), good.items, ds.attr_codes);
        const root = try buildNode(work.allocator(), ds, attrs, 0);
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
