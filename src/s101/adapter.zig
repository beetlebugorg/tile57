//! S-57 -> S-101 feature adaptation for the portrayal engine: map each S-57
//! feature's object class to its S-101 feature class name and translate the
//! S-57 attribute codes the rules read into S-101 attribute names. A minimal,
//! growing port of internal/engine/s101/complex.go (resolveCode + buildRoot).
//!
//! The adapted features feed the Host* callbacks; geometry stays in s57.Cell and
//! is attached when instructions are translated to MVT.

const std = @import("std");
const s57 = @import("s57");
const catalogue = @import("catalogue.zig");

pub const NameVal = struct { name: []const u8, value: []const u8 };

/// One node of the synthesized attribute tree (port of internal/engine/s101/
/// complex.go's `cnode`): leaf simple values keyed by S-101 sub-attribute name,
/// plus nested complex children keyed by name (each name -> its ordered instances).
/// The feature root reuses this shape: `simple` holds the feature's own simple
/// attributes (translated to S-101 names, one raw value each — the host splits S-57
/// list values by the catalogue value type), and `children` hold the synthesized
/// top-level complex attributes, each possibly nesting further (light sectors). The
/// Host* path serves the tree via tgp_simple / tgp_complex_count, resolving the
/// framework attributePath through it. Built in adaptCell's arena; instances are
/// tiny, so key/value slices are used rather than maps.
pub const CNode = struct {
    simple: []const NameVal = &.{},
    children: []const ChildEntry = &.{},

    /// Walk the framework attributePath ("code:idx;code:idx;…") from this node to the
    /// container being queried. An empty path is the node itself; idx is 1-based.
    /// Returns null if any segment is missing — the framework then reads count 0 / no
    /// value, i.e. "attribute absent". Port of complex.go cnode.resolve.
    pub fn resolve(self: *const CNode, path: []const u8) ?*const CNode {
        if (path.len == 0) return self;
        var cur: *const CNode = self;
        var it = std.mem.splitScalar(u8, path, ';');
        while (it.next()) |seg| {
            const colon = std.mem.indexOfScalar(u8, seg, ':') orelse return null;
            const idx = std.fmt.parseInt(usize, std.mem.trim(u8, seg[colon + 1 ..], " "), 10) catch return null;
            if (idx < 1) return null;
            const list = cur.childList(seg[0..colon]) orelse return null;
            if (idx > list.len) return null;
            cur = &list[idx - 1];
        }
        return cur;
    }

    pub fn childList(self: *const CNode, code: []const u8) ?[]const CNode {
        for (self.children) |c| if (std.mem.eql(u8, c.code, code)) return c.nodes;
        return null;
    }

    /// First raw value of simple sub-attribute `code` at this node, or null.
    pub fn simpleValue(self: *const CNode, code: []const u8) ?[]const u8 {
        for (self.simple) |s| if (std.mem.eql(u8, s.name, code)) return s.value;
        return null;
    }

    /// Number of instances of complex child `code` at this node.
    pub fn childCount(self: *const CNode, code: []const u8) usize {
        return if (self.childList(code)) |l| l.len else 0;
    }
};

/// A named complex-attribute child of a CNode: `code` -> its ordered instances.
pub const ChildEntry = struct { code: []const u8, nodes: []const CNode };

/// Incrementally builds a CNode in `a` (an arena): accumulate simple values and
/// complex children, then `.build()`. addSimple drops empty values (mirrors Go
/// cnode.addSimple) so the framework reads "absent" rather than an empty string;
/// addChild appends instances under a code (a repeated code accumulates).
const NodeBuilder = struct {
    a: std.mem.Allocator,
    simple: std.ArrayList(NameVal) = .empty,
    children: std.ArrayList(ChildEntry) = .empty,

    fn addSimple(self: *NodeBuilder, code: []const u8, value: []const u8) !void {
        const v = trimValue(value);
        if (v.len == 0) return;
        try self.simple.append(self.a, .{ .name = code, .value = v });
    }

    /// Append a sub-attribute keeping the value VERBATIM (even when empty), for the
    /// rare case the framework must read a present-but-empty value rather than absent.
    fn addSimpleRaw(self: *NodeBuilder, code: []const u8, value: []const u8) !void {
        try self.simple.append(self.a, .{ .name = code, .value = value });
    }

    fn addChild(self: *NodeBuilder, code: []const u8, node: CNode) !void {
        try appendChild(self.a, &self.children, code, node);
    }

    fn build(self: NodeBuilder) CNode {
        return .{ .simple = self.simple.items, .children = self.children.items };
    }
};

/// Append one complex-attribute instance under `code` in `list`, accumulating a
/// repeated code into its ordered instance slice (port of cnode.addChild). Allocates
/// the (re)grown node slice in `a`.
fn appendChild(a: std.mem.Allocator, list: *std.ArrayList(ChildEntry), code: []const u8, node: CNode) !void {
    for (list.items) |*ce| {
        if (std.mem.eql(u8, ce.code, code)) {
            const grown = try a.alloc(CNode, ce.nodes.len + 1);
            @memcpy(grown[0..ce.nodes.len], ce.nodes);
            grown[ce.nodes.len] = node;
            ce.nodes = grown;
            return;
        }
    }
    const one = try a.alloc(CNode, 1);
    one[0] = node;
    try list.append(a, .{ .code = code, .nodes = one });
}

// S-57 simple attributes the S-101 catalogue models as a single-instance complex
// attribute wrapping one *Value sub-attribute. The DRAFT rules index these
// complexes directly (e.g. feature.verticalClearanceClosed.verticalClearanceValue,
// feature.orientation.orientationValue), so synthesize them when the S-57 attr is
// present. Ported from chartplotter-go's `clearances` map + the orientation alias.
const ComplexFromSimple = struct { code: u16, complex: []const u8, sub: []const u8 };
const complex_from_simple = [_]ComplexFromSimple{
    .{ .code = s57.ATTR_ORIENT, .complex = "orientation", .sub = "orientationValue" },
    .{ .code = s57.ATTR_VERCCL, .complex = "verticalClearanceClosed", .sub = "verticalClearanceValue" },
    .{ .code = s57.ATTR_VERCLR, .complex = "verticalClearanceFixed", .sub = "verticalClearanceValue" },
    .{ .code = s57.ATTR_VERCOP, .complex = "verticalClearanceOpen", .sub = "verticalClearanceValue" },
    .{ .code = s57.ATTR_VERCSA, .complex = "verticalClearanceSafe", .sub = "verticalClearanceValue" },
    .{ .code = s57.ATTR_HORCLR, .complex = "horizontalClearanceFixed", .sub = "horizontalClearanceValue" },
    // Current velocity (knots) -> speed.speedMaximum: CurrentNonGravitational /
    // TidalStreamFloodEbb read feature.speed.speedMaximum to place the "%4.1f kn"
    // label. Same unit both sides, so a straight single-instance-complex wrap.
    .{ .code = s57.ATTR_CURVEL, .complex = "speed", .sub = "speedMaximum" },
};

pub const Adapted = struct {
    /// For a rule that reads individual edge qualities. Uniform sections
    /// need no extra allocation. Preserve source order and orientation.
    pub const BoundaryEdge = struct { rcid: u32, reverse: bool, approximate: bool, beside: Beside = .{} };

    /// What the other features on an edge say to a depth area there. Only a
    /// pass with shared edges fills it.
    pub const Beside = struct {
        /// The depth of a depth contour, in metres.
        contour: ?f64 = null,
        /// The least depth of another depth area or dredged area.
        depth: ?f64 = null,
        /// Land or water without a survey, and no inland water.
        shore: bool = false,
    };

    pub fn attachEdges(self: *Adapted, arena: std.mem.Allocator, cell: *const s57.Cell) !void {
        const refs = cell.features[self.feature_index].refs;
        const buf = try arena.alloc(BoundaryEdge, refs.len);
        var n: usize = 0;
        for (refs) |ref| {
            if (ref.name.rcnm != s57.RCNM_VE) continue;
            const id = ref.name.rcid;
            // An edge that the file lacks has no quality, and nothing is drawn on it.
            const doubtful = if (cell.edges.get(id)) |v| s57.isLowAccuracyQuapos(cell.vectors[v].quapos) else false;
            buf[n] = .{ .rcid = id, .reverse = ref.ornt == 2, .approximate = doubtful };
            n += 1;
        }
        self.boundary = buf[0..n];
    }
    boundary: []const BoundaryEdge = &.{},
    /// The object is the equipment of a structure, or it has equipment. Only a
    /// pass fills it, for a distance mark, which has no symbol of its own there.
    on_structure: bool = false,

    // Index into cell.features (for geometry). A bridge can have two entries, its
    // Bridge and its span: portray/pass.zig joins their instruction streams.
    feature_index: usize,
    code: []const u8, // S-101 feature class name (== rule file name)
    primitive: []const u8, // "Point" | "Curve" | "Surface"
    // The synthesized attribute tree: root.simple = the feature's own simple attrs
    // (S-101 name -> value), root.children = the top-level complex attributes (each
    // possibly nested). The Host* path resolves the framework attributePath through it.
    root: CNode = .{},
    /// For a span, the attributes of its Bridge in S-101: a span has no construction and
    /// no use. No rule reads it here. portray/feature.zig puts it into the report.
    bridge: ?CNode = null,
    // Point geometry (lon, lat, z) served to the rules via _HostFeaturePoints, so
    // HostGetSpatial can return a real Point for `#P` features — the S-101
    // framework's GetSpatial re-enters forever on a nil Point (the OBSTRN/WRECKS
    // "C stack overflow"). One entry for a point feature; empty otherwise.
    points: []const [3]f64 = &.{},
};

// --- Derived depth attributes (S-101 DCEG 30.1 and 30.4) -------------------
// OBSTRN07 and WRECKS05 need a depth for each danger. A danger with no VALSOU has
// defaultClearanceDepth, and UDWHAZ05 compares surroundingDepth with the safety
// contour. S-57 has neither, so they are derived here from the attributes of the
// danger and the DRVAL1 of each DEPARE/DRGARE that it lies on.

const DepthArea = struct {
    edges: EdgeIndex = .{},
    drval1: f64,
    has_drval1: bool,
    /// An unsurveyed area (UNSARE), which has no depth.
    unsurveyed: bool = false,
    rings: []const []s57.LonLat, // first part is the exterior ring
    min_lon: f64,
    min_lat: f64,
    max_lon: f64,
    max_lat: f64,

    fn contains(self: DepthArea, lon: f64, lat: f64, boundary: ?s57.LonLat) bool {
        if (self.edges.runs.len != 0) return self.edges.contains(lon, lat, boundary);
        if (s57.pointInRingsEvenOdd(lon, lat, self.rings)) return true;
        return if (boundary) |p| onBoundary(p, self.rings) else false;
    }
};

const OBJL_RESARE: u16 = 112;
const OBJL_RUNWAY: u16 = 117;
const OBJL_UNSARE: u16 = 154;
const OBJL_PIPSOL: u16 = 94;
const in_dispute = @import("in_dispute.zig");
const OBJL_CTNARE: u16 = 27;
const ATTR_SORDAT: u16 = 147;

const DepthIndex = struct {
    const spatial = @import("tiles").spatial;
    areas: []const DepthArea,
    index: ?spatial.Index = null,

    fn window(area: DepthArea) spatial.Box {
        return .{ area.min_lon - ON_BOUNDARY, area.min_lat - ON_BOUNDARY, area.max_lon + ON_BOUNDARY, area.max_lat + ON_BOUNDARY };
    }

    fn init(a: std.mem.Allocator, areas: []const DepthArea) !DepthIndex {
        if (areas.len < 32) return .{ .areas = areas };
        var extent = window(areas[0]);
        for (areas[1..]) |area| {
            const box = window(area);
            for (0..2) |j| {
                extent[j] = @min(extent[j], box[j]);
                extent[j + 2] = @max(extent[j + 2], box[j + 2]);
            }
        }
        var index = try spatial.Index.init(a, areas.len, extent);
        for (areas, 0..) |area, i| index.add(i, window(area), false);
        index.finish();
        return .{ .areas = areas, .index = index };
    }

    const Candidates = struct {
        areas: []const DepthArea,
        mask: ?spatial.Cursor,

        fn next(it: *Candidates) ?DepthArea {
            if (it.mask) |*cursor| return it.areas[cursor.next() orelse return null];
            if (it.areas.len == 0) return null;
            defer it.areas = it.areas[1..];
            return it.areas[0];
        }
    };

    fn candidates(self: *const DepthIndex, bounds: spatial.Box) Candidates {
        return .{ .areas = self.areas, .mask = if (self.index) |*index| index.query(bounds, null) else null };
    }

    /// The shoalest and the deepest DRVAL1 of the areas that danger `f` lies on. An
    /// unsurveyed area, and an area with no DRVAL1, can have any depth. One such area
    /// makes both unknown. For the shoalest one this is S-101 DCEG 30.1. For the
    /// deepest one DCEG 30.4 and S-52 PresLib 13.2.19 ask for 0, which is unsafe water:
    /// the danger then loses the isolated danger symbol and leaves the display base.
    /// tile57 differs on purpose, because a known danger must stay on the standard
    /// display. UDWHAZ05 takes an unknown depth as safe water. Both are null with no
    /// area too.
    ///
    /// One case is as in S-52 and the plots of S-64 5.1: a danger with a known depth
    /// (VALSOU) that lies partly in an unsurveyed area. The part with a known depth
    /// decides alone. A danger with no other part has null.
    fn below(self: DepthIndex, a: std.mem.Allocator, cell: *const s57.Cell, f: s57.Feature) !DepthsBelow {
        var out = DepthsBelow{};
        var unknown = false;
        var unsurveyed = false;
        const known_danger = attrTrim(f, s57.ATTR_VALSOU).len > 0;
        var shape = if (f.prim == 1) blk: {
            const p = cell.pointGeometry(f) orelse return out;
            break :blk Shape{ .point = p };
        } else blk: {
            const rings = try cell.lineGeometryParts(a, f);
            break :blk Shape{ .path = .{ .parts = try Parts.init(a, rings), .closed = f.prim != 2 } };
        };
        // The bounds of a line or an area, to pass each depth area that is not near it.
        const bounds: spatial.Box = switch (shape) {
            .point => |p| .{ p.lon(), p.lat(), p.lon(), p.lat() },
            .path => |path| path.parts.box,
        };
        var it = self.candidates(bounds);
        while (it.next()) |area| {
            const b = window(area);
            if (bounds[0] > b[2] or bounds[2] < b[0] or bounds[1] > b[3] or bounds[3] < b[1]) continue;
            if (!try liesOn(a, &shape, area)) continue;
            if (!area.has_drval1) {
                if (area.unsurveyed and known_danger) unsurveyed = true else unknown = true;
                continue;
            }
            out.shoalest = @min(out.shoalest orelse area.drval1, area.drval1);
            out.deepest = @max(out.deepest orelse area.drval1, area.drval1);
        }
        // The unsurveyed part counts as 0 m (S-101 DCEG 30.4). So a danger that is partly
        // on ground that dries has its sign when the dangers in shallow water are on.
        if (unsurveyed) if (out.deepest) |d| {
            out.deepest = @max(d, 0);
        };
        return if (unknown) .{} else out;
    }

    /// Whether (lon,lat) lies inside ANY indexed area (depth value irrelevant).
    /// Used for the inTheWater land/water test over the land and water indices.
    fn containsPoint(self: DepthIndex, lon: f64, lat: f64) bool {
        var it = self.candidates(.{ lon, lat, lon, lat });
        while (it.next()) |area| {
            if (lon < area.min_lon or lon > area.max_lon or lat < area.min_lat or lat > area.max_lat) continue;
            if (area.contains(lon, lat, null)) return true;
        }
        return false;
    }
};

const DepthsBelow = struct { shoalest: ?f64 = null, deepest: ?f64 = null };

const Shape = union(enum) {
    point: s57.LonLat,
    path: struct {
        parts: Parts,
        closed: bool,
        representative: ?s57.LonLat = null,
    },
};

/// A position this near to a boundary, in degrees (about 0.1 m), is on the boundary.
/// Objects that share an edge have the same vertices, so this is only for the
/// rounding of the coordinates and of the intersections.
const ON_BOUNDARY: f64 = 1e-6;

/// Test many dangers and structures against the same area. A run starts
/// with the previous vertex, so its first segment includes the join to
/// the preceding run, or the closing segment of its ring. No coordinates
/// are projected, rounded, simplified or copied into a separate polygon.
const EdgeIndex = struct {
    const Point = s57.LonLat;
    const Box = [4]f64;
    const Run = struct {
        first: Point,
        rest: []const Point,
        starts: bool,
        box: Box,
    };
    const run_size = 24;
    const page_size = 32;

    runs: []const Run = &.{},
    pages: []const Box = &.{},

    fn build(a: std.mem.Allocator, rings: []const []Point) !EdgeIndex {
        var n: usize = 0;
        for (rings) |ring| n = try std.math.add(usize, n, std.math.divCeil(usize, ring.len, run_size) catch unreachable);
        if (n < 4) return .{};

        const runs = try a.alloc(Run, n);
        errdefer a.free(runs);
        const pages = try a.alloc(Box, std.math.divCeil(usize, n, page_size) catch unreachable);
        var next: usize = 0;
        for (rings) |ring| {
            if (ring.len == 0) continue;
            var first = ring[ring.len - 1];
            var tail = ring;
            while (tail.len != 0) {
                const rest = tail[0..@min(tail.len, run_size)];
                var lo = first;
                var hi = first;
                for (rest) |p| {
                    lo.lon_e7 = @min(lo.lon_e7, p.lon_e7);
                    lo.lat_e7 = @min(lo.lat_e7, p.lat_e7);
                    hi.lon_e7 = @max(hi.lon_e7, p.lon_e7);
                    hi.lat_e7 = @max(hi.lat_e7, p.lat_e7);
                }
                const box = Box{ lo.lon(), lo.lat(), hi.lon(), hi.lat() };
                runs[next] = .{ .first = first, .rest = rest, .box = box, .starts = tail.len == ring.len };
                const page = &pages[next / page_size];
                if (next % page_size == 0) {
                    page.* = box;
                } else {
                    page.* = .{ @min(page[0], box[0]), @min(page[1], box[1]), @max(page[2], box[2]), @max(page[3], box[3]) };
                }
                next += 1;
                first = rest[rest.len - 1];
                tail = tail[rest.len..];
            }
        }
        std.debug.assert(next == n);
        return .{ .runs = runs, .pages = pages };
    }

    fn pageRuns(self: EdgeIndex, i: usize) []const Run {
        const from = i * page_size;
        return self.runs[from..][0..@min(page_size, self.runs.len - from)];
    }

    fn clear(b: Box, x: f64, y: f64) bool {
        return b[1] > y + ON_BOUNDARY or b[3] < y - ON_BOUNDARY or b[2] < x - ON_BOUNDARY;
    }

    /// The point test uses the same half-open ray as pointInRingsEvenOdd.
    /// A danger on the edge counts too. For inTheWater only parity counts.
    fn contains(self: EdgeIndex, lon: f64, lat: f64, boundary: ?Point) bool {
        var inside = false;
        for (self.pages, 0..) |page, i| {
            if (clear(page, lon, lat)) continue;
            for (self.pageRuns(i)) |run| {
                if (clear(run.box, lon, lat)) continue;
                // The whole run lies to the right of the point. Every
                // crossing counts. Pairs cancel, leaving the endpoints.
                if (lon < run.box[0] - ON_BOUNDARY) {
                    if ((run.first.lat() > lat) != (run.rest[run.rest.len - 1].lat() > lat)) inside = !inside;
                    continue;
                }
                var prev = run.first;
                for (run.rest) |p| {
                    if (boundary) |q| if (onSegment(q, .{ prev, p })) return true;
                    if ((p.lat() > lat) != (prev.lat() > lat) and
                        lon < (prev.lon() - p.lon()) * (lat - p.lat()) / (prev.lat() - p.lat()) + p.lon()) inside = !inside;
                    prev = p;
                }
            }
        }
        return inside;
    }
};

/// Whether a danger lies on a depth area (S-52 PresLib 13.2.19: the area intersects or
/// includes the danger). A point or a line on the boundary of an area lies on it. A
/// danger area must share more than its boundary with the depth area.
fn liesOn(a: std.mem.Allocator, danger: *Shape, area: DepthArea) !bool {
    const water = Parts{ .rings = area.rings, .box = .{ area.min_lon, area.min_lat, area.max_lon, area.max_lat }, .edges = area.edges };
    switch (danger.*) {
        .point => |p| {
            if (p.lon() < area.min_lon - ON_BOUNDARY or p.lon() > area.max_lon + ON_BOUNDARY or
                p.lat() < area.min_lat - ON_BOUNDARY or p.lat() > area.max_lat + ON_BOUNDARY) return false;
            return area.contains(p.lon(), p.lat(), p);
        },
        .path => |*path| {
            const source = path.parts;
            if (!path.closed) return runInside(a, source, water, true);
            if (try runInside(a, source, water, false)) return true;
            // No part of the boundary of the danger is inside the depth area, so the
            // two overlap only when the danger covers the whole depth area.
            if (try runInside(a, water, source, false)) return true;
            // The two boundaries can be the same. Every depth area
            // that touches this danger uses the same interior point.
            if (path.representative == null) path.representative = s57.areaRepresentativePoint(a, source.rings);
            const p = path.representative orelse return false;
            return water.inside(p) and !onBoundary(p, area.rings);
        },
    }
}

/// 'runs' splits a ring but never joins two rings together. Short
/// shapes use the same walk with the whole ring as the only run.
const Parts = struct {
    rings: []const []s57.LonLat,
    box: EdgeIndex.Box,
    edges: EdgeIndex = .{},

    fn init(a: std.mem.Allocator, rings: []const []s57.LonLat) !Parts {
        return .{ .rings = rings, .box = boundsOf(rings), .edges = try EdgeIndex.build(a, rings) };
    }

    fn inside(self: Parts, p: s57.LonLat) bool {
        if (self.edges.runs.len != 0) return self.edges.contains(p.lon(), p.lat(), null);
        return s57.pointInRingsEvenOdd(p.lon(), p.lat(), self.rings);
    }

    fn run(self: Parts, i: *usize) ?EdgeIndex.Run {
        if (self.edges.runs.len != 0) {
            if (i.* == self.edges.runs.len) return null;
            defer i.* += 1;
            return self.edges.runs[i.*];
        }
        while (i.* < self.rings.len) {
            const ring = self.rings[i.*];
            i.* += 1;
            if (ring.len != 0) return .{ .first = ring[ring.len - 1], .rest = ring, .box = self.box, .starts = true };
        }
        return null;
    }
};

fn separated(b: EdgeIndex.Box, window: EdgeIndex.Box) bool {
    return b[0] > window[2] + ON_BOUNDARY or b[2] < window[0] - ON_BOUNDARY or
        b[1] > window[3] + ON_BOUNDARY or b[3] < window[1] - ON_BOUNDARY;
}

fn boundsOf(rings: []const []s57.LonLat) [4]f64 {
    const inf = std.math.inf(f64);
    var b = [4]f64{ inf, inf, -inf, -inf };
    for (rings) |ring| for (ring) |p| {
        b = .{ @min(b[0], p.lon()), @min(b[1], p.lat()), @max(b[2], p.lon()), @max(b[3], p.lat()) };
    };
    return b;
}

fn segmentMeets(p: s57.LonLat, q: s57.LonLat, b: [4]f64) bool {
    return @max(p.lon(), q.lon()) >= b[0] - ON_BOUNDARY and @min(p.lon(), q.lon()) <= b[2] + ON_BOUNDARY and
        @max(p.lat(), q.lat()) >= b[1] - ON_BOUNDARY and @min(p.lat(), q.lat()) <= b[3] + ON_BOUNDARY;
}

fn onSegment(p: s57.LonLat, s: [2]s57.LonLat) bool {
    if (!segmentMeets(s[0], s[1], .{ p.lon(), p.lat(), p.lon(), p.lat() })) return false;
    const dx = s[1].lon() - s[0].lon();
    const dy = s[1].lat() - s[0].lat();
    const len2 = dx * dx + dy * dy;
    const t = if (len2 == 0) 0 else std.math.clamp(((p.lon() - s[0].lon()) * dx + (p.lat() - s[0].lat()) * dy) / len2, 0, 1);
    return std.math.hypot(p.lon() - s[0].lon() - t * dx, p.lat() - s[0].lat() - t * dy) <= ON_BOUNDARY;
}

fn onBoundary(p: s57.LonLat, rings: []const []s57.LonLat) bool {
    const lat = p.lat();
    for (rings) |ring| {
        if (ring.len == 0) continue;
        var v = ring[ring.len - 1];
        for (ring) |w| {
            // Most segments are clear of the latitude of `p`.
            const clear = @min(v.lat(), w.lat()) > lat + ON_BOUNDARY or @max(v.lat(), w.lat()) < lat - ON_BOUNDARY;
            if (!clear and onSegment(p, .{ v, w })) return true;
            v = w;
        }
    }
    return false;
}

/// Whether some length of the lines `parts` is inside `rings`. A length on the boundary
/// of `rings` counts only with `boundary_counts`.
///
/// Each segment is cut where it meets the boundary. All of a line between two cuts is on
/// one side, so one position of it gives the answer for the length to the next cut.
fn runInside(a: std.mem.Allocator, parts: Parts, rings: Parts, boundary_counts: bool) !bool {
    const pb = parts.box;
    const rb = rings.box;
    if (pb[0] > rb[2] or pb[2] < rb[0] or pb[1] > rb[3] or pb[3] < rb[1]) return false;
    // The boundary is closed. Include the joining segment of each run.
    var near = std.ArrayList([2]s57.LonLat).empty;
    defer near.deinit(a);
    var i: usize = 0;
    while (rings.run(&i)) |run| {
        if (separated(run.box, pb)) continue;
        var v = run.first;
        for (run.rest) |w| {
            if (segmentMeets(v, w, pb)) try near.append(a, .{ v, w });
            v = w;
        }
    }
    var cuts = std.ArrayList(f64).empty;
    defer cuts.deinit(a);
    var j: usize = 0;
    var known = false;
    while (parts.run(&j)) |run| {
        // A line does not have an implicit closing segment. Carry the
        // result of a length across runs of the same line only.
        if (run.starts) known = false;
        const rest = if (run.starts) run.rest[1..] else run.rest;
        var prev = if (run.starts) run.rest[0] else run.first;
        if (separated(run.box, rb)) {
            // Repeated vertices have no length and do not change known.
            for (rest) |q| if (q.lon_e7 != prev.lon_e7 or q.lat_e7 != prev.lat_e7) {
                known = true;
                break;
            };
            continue;
        }
        for (rest) |q| {
            const p = prev;
            prev = q;
            if (q.lon_e7 == p.lon_e7 and q.lat_e7 == p.lat_e7) continue;
            if (!segmentMeets(p, q, rb)) {
                known = true;
                continue;
            }
            const dx = q.lon() - p.lon();
            const dy = q.lat() - p.lat();
            const len = std.math.hypot(dx, dy);
            cuts.clearRetainingCapacity();
            const sb = [4]f64{ @min(p.lon(), q.lon()), @min(p.lat(), q.lat()), @max(p.lon(), q.lon()), @max(p.lat(), q.lat()) };
            for (near.items) |s| {
                if (!segmentMeets(s[0], s[1], sb)) continue;
                // An end of the boundary segment on this segment.
                for (s) |v| {
                    if (onSegment(v, .{ p, q })) try cuts.append(a, ((v.lon() - p.lon()) * dx + (v.lat() - p.lat()) * dy) / (len * len));
                }
                // An end of this segment on the boundary segment.
                if (onSegment(p, s)) try cuts.append(a, 0);
                if (onSegment(q, s)) try cuts.append(a, 1);
                const ex = s[1].lon() - s[0].lon();
                const ey = s[1].lat() - s[0].lat();
                const det = dx * ey - dy * ex;
                if (det == 0) continue;
                const ox = s[0].lon() - p.lon();
                const oy = s[0].lat() - p.lat();
                const t = (ox * ey - oy * ex) / det;
                const u = (ox * dy - oy * dx) / det;
                if (t >= 0 and t <= 1 and u >= 0 and u <= 1) try cuts.append(a, t);
            }
            if (cuts.items.len == 0 and known) continue;
            try cuts.appendSlice(a, &.{ 0, 1 });
            std.mem.sort(f64, cuts.items, {}, std.sort.asc(f64));
            var from: f64 = 0;
            for (cuts.items) |c| {
                const to = std.math.clamp(c, 0, 1);
                if ((to - from) * len <= ON_BOUNDARY and to < 1) continue;
                if (to > from) {
                    const mid = s57.LonLat.init(p.lon() + dx * (from + to) / 2, p.lat() + dy * (from + to) / 2);
                    const on = for (near.items) |s| {
                        if (onSegment(mid, s)) break true;
                    } else false;
                    if (if (on) boundary_counts else rings.inside(mid)) return true;
                }
                from = to;
            }
            // A cut at the end of this segment starts a new length.
            known = cuts.items[cuts.items.len - 2] < 1;
        }
    }
    return false;
}

/// Index the cell's polygons of the given S-57 object classes (rings + DRVAL1 +
/// bbox), for the depth and point-in-area lookups. Allocates into `a`.
fn buildAreaIndex(a: std.mem.Allocator, cell: *const s57.Cell, objls: []const u16) ![]DepthArea {
    var areas = std.ArrayList(DepthArea).empty;
    for (cell.features) |f| {
        if (std.mem.indexOfScalar(u16, objls, f.objl) == null) continue;
        const rings = try cell.lineGeometryParts(a, f);
        if (rings.len == 0 or rings[0].len == 0) continue;
        var da = DepthArea{
            .edges = try EdgeIndex.build(a, rings),
            .drval1 = 0,
            .has_drval1 = false,
            .unsurveyed = f.objl == OBJL_UNSARE,
            .rings = rings,
            .min_lon = rings[0][0].lon(),
            .min_lat = rings[0][0].lat(),
            .max_lon = rings[0][0].lon(),
            .max_lat = rings[0][0].lat(),
        };
        if (f.attrFloat(s57.ATTR_DRVAL1)) |d| {
            da.drval1 = d;
            da.has_drval1 = true;
        }
        for (rings) |ring| for (ring) |c| {
            da.min_lon = @min(da.min_lon, c.lon());
            da.max_lon = @max(da.max_lon, c.lon());
            da.min_lat = @min(da.min_lat, c.lat());
            da.max_lat = @max(da.max_lat, c.lat());
        };
        try areas.append(a, da);
    }
    return areas.items;
}

/// A structure's representative point: its node for a point primitive, the middle of
/// its longest part for a line, else the area representative point of its parts. The
/// centre of a line that bends can be off the line: the top of a slope along the bank
/// of a river has its centre in the river.
fn representativePoint(a: std.mem.Allocator, cell: *const s57.Cell, f: s57.Feature) ?s57.LonLat {
    if (f.prim == 1) return cell.pointGeometry(f);
    const parts = cell.lineGeometryParts(a, f) catch return null;
    if (f.prim == 2) return middleOfLine(parts);
    return s57.areaRepresentativePoint(a, parts);
}

/// The middle of the longest part of a line, by length in degrees with the longitude
/// scaled to the latitude.
fn middleOfLine(parts: []const []const s57.LonLat) ?s57.LonLat {
    var longest: []const s57.LonLat = &.{};
    var length: f64 = 0;
    for (parts) |part| {
        var l: f64 = 0;
        for (part[@min(1, part.len)..], 0..) |q, i| l += segmentLength(part[i], q);
        if (longest.len == 0 or l > length) {
            longest = part;
            length = l;
        }
    }
    if (longest.len == 0) return null;
    var left = length / 2;
    for (longest[1..], 0..) |q, i| {
        const p = longest[i];
        const l = segmentLength(p, q);
        if (l > 0 and l >= left) {
            const t = left / l;
            return s57.LonLat.init(p.lon() + (q.lon() - p.lon()) * t, p.lat() + (q.lat() - p.lat()) * t);
        }
        left -= l;
    }
    return longest[longest.len - 1];
}

fn segmentLength(p: s57.LonLat, q: s57.LonLat) f64 {
    return std.math.hypot((q.lon() - p.lon()) * @cos(p.lat() * std.math.pi / 180.0), q.lat() - p.lat());
}

// --- TOPMAR folding (S-52 TOPMAR02) ----------------------------------------
// S-57 encodes a buoy/beacon topmark as a SEPARATE TOPMAR point feature
// co-located with its parent; S-101 models it as a complex attribute ON the
// parent (read by the TOPMAR02 CSP). Index TOPMAR features by location so each
// can be folded into its co-located parent. A TOPMAR with no such parent, for
// example on a light vessel or a pile, is a Daymark (S-65 §12.6).
// Port of internal/engine/portrayal/s101topmark.go + s101/complex.go.

const TopmarkData = struct { shape: []const u8, colour: []const u8, note: []const u8, dates: u64 };

/// The topmarks at each place, in the order of the chart.
const TopmarkIndex = std.StringHashMap(std.ArrayList(TopmarkData));

/// A number for the dates on which the feature is there. 0 for one without dates.
fn datesOf(f: s57.Feature) u64 {
    var h = std.hash.Wyhash.init(1);
    var any = false;
    for ([_]u16{ s57.ATTR_DATSTA, s57.ATTR_DATEND, s57.ATTR_PERSTA, s57.ATTR_PEREND }) |code| {
        const v = attrTrim(f, code);
        any = any or v.len > 0;
        h.update(v);
        h.update(",");
    }
    return if (any) h.final() else 0;
}

/// False for a topmark and a buoy that each have dates of their own. The buoy of the
/// summer and the one of the winter stand at one place, each with its topmark, and the
/// dates say which topmark is of which buoy.
fn datesFit(a: u64, b: u64) bool {
    return a == 0 or b == 0 or a == b;
}

/// The topmark of an object with these dates: the last one with the same dates, or else
/// the last one that fits. Null when each topmark at the place is of other dates.
fn topmarkFor(topmarks: []const TopmarkData, dates: u64) ?TopmarkData {
    var found: ?TopmarkData = null;
    for (topmarks) |t| {
        if (!datesFit(t.dates, dates)) continue;
        if (found) |old| if (old.dates == dates and t.dates != dates) continue;
        found = t;
    }
    return found;
}

// A stable location key for a point feature's vertex, quantized so a parent and
// its topmark (which share the vertex) collide. Mirrors the Go pointLocKey
// (7-decimal fixed format); the exact string only needs to be self-consistent.
fn pointLocKey(a: std.mem.Allocator, pt: s57.LonLat) ![]const u8 {
    return std.fmt.allocPrint(a, "{d:.7},{d:.7}", .{ pt.lon(), pt.lat() });
}

fn buildTopmarkIndex(a: std.mem.Allocator, cell: *const s57.Cell) !TopmarkIndex {
    var idx = TopmarkIndex.init(a);
    for (cell.features) |f| {
        if (f.objl != s57.OBJL_TOPMAR) continue;
        const pt = cell.pointGeometry(f) orelse continue;
        const shape = std.mem.trim(u8, f.attr(s57.ATTR_TOPSHP) orelse "", " ");
        const raw = attrTrim(f, s57.ATTR_COLOUR);
        // S-101 has one list of colours for a mark, and a Daymark has all of it.
        const colour = if (allNumbers(raw)) try filterPermitted(a, "Daymark", "colour", raw) else "";
        if (shape.len == 0 and colour.len == 0) continue;
        const at = try idx.getOrPutValue(try pointLocKey(a, pt), .empty);
        try at.value_ptr.append(a, .{ .shape = shape, .colour = colour, .note = attrTrim(f, s57.ATTR_INFORM), .dates = datesOf(f) });
    }
    return idx;
}

/// The objects that take the TOPMAR at their position, as their dates at each place.
fn buildTopmarkParents(a: std.mem.Allocator, cell: *const s57.Cell) !std.StringHashMap(std.ArrayList(u64)) {
    var places = std.StringHashMap(std.ArrayList(u64)).init(a);
    for (cell.features) |f| {
        if (!isTopmarkParent(f)) continue;
        const at = try places.getOrPutValue(try pointLocKey(a, cell.pointGeometry(f) orelse continue), .empty);
        try at.value_ptr.append(a, datesOf(f));
    }
    return places;
}

/// True when a TOPMAR at the position of `f` is a part of `f`: a buoy, a beacon,
/// or a light float. An installation buoy takes it too, and S-101 has no topmark
/// for that class, so it goes nowhere (S-65 §12.4.1).
fn isTopmarkParent(f: s57.Feature) bool {
    if (f.prim != 1) return false;
    if (f.objl == s57.OBJL_MORFAC) return std.mem.eql(u8, resolveClass(f) orelse "", "MooringBuoy");
    const acr = catalogue.acronymByObjl(f.objl) orelse return false;
    return std.mem.startsWith(u8, acr, "BOY") or
        std.mem.startsWith(u8, acr, "BCN") or
        std.mem.eql(u8, acr, "LITFLT");
}

/// True when the TOPMAR feature `topmark` is the topmark of `f`: the two are at
/// one position, the class of `f` has a topmark, and the dates fit. The display draws it with
/// `f`, so no drawing names the TOPMAR feature itself.
pub fn isTopmarkOf(cell: *const s57.Cell, topmark: s57.Feature, f: s57.Feature) bool {
    if (topmark.objl != s57.OBJL_TOPMAR or !isTopmarkParent(f)) return false;
    if (!datesFit(datesOf(topmark), datesOf(f))) return false;
    const x = cell.pointGeometry(topmark) orelse return false;
    const y = cell.pointGeometry(f) orelse return false;
    return x.lon_e7 == y.lon_e7 and x.lat_e7 == y.lat_e7;
}

fn isDangerCode(code: []const u8) bool {
    return std.mem.eql(u8, code, "Obstruction") or
        std.mem.eql(u8, code, "Wreck") or
        std.mem.eql(u8, code, "UnderwaterAwashRock");
}

/// The depth that stands for the unknown depth of a danger. S-57 has no attribute for
/// it, so it has the values of S-101 DCEG 30.1. They follow S-52 PresLib 13.2.3
/// (DEPVAL02), 13.2.5 (OBSTRN07), and 13.2.20 (WRECKS05). `least_depth` is the DRVAL1
/// of the depth area below the danger, or null when that is unknown.
///
/// The least depth stands for the danger only when the chart says that the danger is
/// always under water (WATLEV 3) and is not shoaler than the depth area (EXPSOU 1 or
/// 3). A missing EXPSOU says nothing about the danger. Each other case has a fail-safe
/// value of 0.1 m or less, so the danger is shoaler than the safety contour. The
/// exception is a non-dangerous wreck, which has at least 20.1 m of water over it.
/// (S-52 has 0.01 m where S-101 has 0.1 m. S-101 depths have steps of 0.1 m.)
///
/// This function is the one place that decides for an S-57 chart. The catalogue has its
/// own copy of the rule (DEPVAL02.lua), which runs only for a danger with no
/// defaultClearanceDepth. An S-57 chart has no such danger. The copy differs in two
/// points, and each makes a danger less visible: it takes the deepest depth area below
/// the danger as its depth, and it gives no depth to some dangers (see
/// `missingClearanceDepth`).
fn defaultClearanceDepth(code: []const u8, f: s57.Feature, least_depth: ?f64) f64 {
    const category = attrTrim(f, if (std.mem.eql(u8, code, "Wreck")) s57.ATTR_CATWRK else s57.ATTR_CATOBS);
    return carefulDepth(code, .{
        .water_level = firstListVal(attrTrim(f, s57.ATTR_WATLEV)),
        .exposition = firstListVal(attrTrim(f, s57.ATTR_EXPSOU)),
        .category = if (category.len == 0) null else firstListVal(category),
    }, least_depth);
}

const carefulDepth = @import("clearance").carefulDepth;

/// The careful depth of a danger of a native S-101 chart with no depth of its own, or
/// null when the chart has one.
///
/// S-101 DCEG 30.1 asks for valueOfSounding or defaultClearanceDepth. For a danger with
/// neither, the rules take the same careful depth, but only for some water levels:
/// WRECKS05.lua for 3, 4, or 5, and OBSTRN07.lua also for none. Each other one would get
/// no isolated danger symbol and no alert, and would leave the display base. That would
/// hide a wreck of which the chart knows least.
///
/// A danger for which the rules find the depth needs it here too. The bake compares the
/// depth with each safety contour (portray/dangers.zig). With no depth to compare, it kept only
/// the symbol for its own contour, and that one is not the sign of an isolated danger.
pub fn missingClearanceDepth(code: []const u8, root: CNode) ?f64 {
    if (!isDangerCode(code)) return null;
    if (root.simpleValue("valueOfSounding") != null or root.simpleValue("defaultClearanceDepth") != null) return null;
    const wreck = std.mem.eql(u8, code, "Wreck");
    const category = root.simpleValue(if (wreck) "categoryOfWreck" else "categoryOfObstruction");
    // A number such as 1e999 is no depth of the water, and the rules cannot read it.
    const water: ?f64 = if (std.fmt.parseFloat(f64, root.simpleValue("surroundingDepth") orelse "")) |w|
        (if (std.math.isFinite(w)) w else null)
    else |_|
        null;
    return carefulDepth(code, .{
        .water_level = firstListVal(root.simpleValue("waterLevelEffect") orelse ""),
        .exposition = firstListVal(root.simpleValue("expositionOfSounding") orelse ""),
        .category = if (category) |c| firstListVal(c) else null,
    }, water);
}

// S-101 structure classes whose rule branches on feature.inTheWater (a producer-
// computed boolean with no S-57 source): a structure in the water is a navigational
// hazard (viewingGroup 12200 + AlertReference:NavHazard) rather than a land feature.
const IN_THE_WATER_CLASSES = [_][]const u8{
    "Building", "BuiltUpArea", "Crane",        "FortifiedStructure",
    "Landmark", "SiloTank",    "SlopeTopline", "WindTurbine",
};
/// True when the point `f` is on a land area. A point with no area below it is
/// not on land.
fn onLand(cell: *const s57.Cell, f: s57.Feature, land: *const DepthIndex) bool {
    const pt = cell.pointGeometry(f) orelse return false;
    return land.containsPoint(pt.lon(), pt.lat());
}

fn readsInTheWater(code: []const u8) bool {
    return listHasStr(&IN_THE_WATER_CLASSES, code);
}
fn listHasStr(list: []const []const u8, want: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, want)) return true;
    return false;
}

pub fn fmtFloat(a: std.mem.Allocator, v: f64) ![]const u8 {
    return std.fmt.allocPrint(a, "{d}", .{v});
}

/// The degrees of a VALLMA, which S-57 gives in minutes (S-65 Annex B 3.1.2), or
/// "" when it is not a number.
fn anomalyDegrees(a: std.mem.Allocator, minutes: []const u8) ![]const u8 {
    const v = std.fmt.parseFloat(f64, minutes) catch return "";
    if (!std.math.isFinite(v)) return "";
    return fmtFloat(a, @round(v / 60 * 1e4) / 1e4);
}

/// S-57 object class (OBJL) -> S-101 feature class code, via the Feature
/// Catalogue (OBJL -> acronym -> code). Covers all ~150 classes. (Attribute-
/// dependent aliasing — LIGHTS, MORFAC, ADMARE — is handled later; this returns
/// the catalogue's primary alias target.)
pub fn resolveCode(objl: u16) ?[]const u8 {
    return catalogue.resolveFeatureByObjl(objl);
}

fn primitiveName(prim: u8) []const u8 {
    return switch (prim) {
        1 => "Point",
        2 => "Curve",
        3 => "Surface",
        else => "",
    };
}

// --- LIGHTS (S-52 sectored/all-around lights) ------------------------------
// Port of internal/engine/s101/complex.go's resolveLightClass + buildLightSectors +
// buildRhythmOfLight: S-57 stores a light's characteristic/sector data flat; the
// LightSectored rule reads a nested sectorCharacteristics -> lightSector ->
// sectorLimit/directionalCharacter tree, and every light reads rhythmOfLight for its
// characteristic text. We synthesize both from the S-57 LIGHTS simple attributes.

/// The value of an attribute without the space around it. A producer can end a
/// text with a line break, and the font has no sign for one.
pub fn trimValue(value: []const u8) []const u8 {
    return std.mem.trim(u8, value, " \t\r\n");
}

/// Trimmed value of S-57 attribute `code` on `f`, or "" if absent.
fn attrTrim(f: s57.Feature, code: u16) []const u8 {
    return trimValue(f.attr(code) orelse "");
}

/// Whether the S-57 comma-separated list value `csv` contains the integer `want`.
/// Port of complex.go hasListVal.
fn hasListVal(csv: []const u8, want: i64) bool {
    var it = std.mem.splitScalar(u8, csv, ',');
    while (it.next()) |p| {
        const n = std.fmt.parseInt(i64, std.mem.trim(u8, p, " "), 10) catch continue;
        if (n == want) return true;
    }
    return false;
}

/// The sector of a light: the bearing from seaward of its first limit, and
/// its width clockwise from there. Both are in degrees.
const LightSector = struct {
    start: f64,
    width: f64,

    /// A difference of bearings below this is a rounding error. SECTR1 and
    /// SECTR2 have a resolution of 0.01 degrees.
    const eps = 1e-6;

    /// Whether the two sectors have more than a limit in common.
    fn overlaps(self: LightSector, other: LightSector) bool {
        return @mod(other.start - self.start, 360.0) < self.width - eps or
            @mod(self.start - other.start, 360.0) < other.width - eps;
    }
};

/// The sectors of the lights at each position (pointLocKey).
const SectorIndex = std.StringHashMap(std.ArrayList(LightSector));

fn buildSectorIndex(a: std.mem.Allocator, cell: *const s57.Cell) !SectorIndex {
    var idx = SectorIndex.init(a);
    for (cell.features) |f| {
        if (f.objl != s57.OBJL_LIGHTS or isLeftOut(f)) continue;
        const sector = lightSector(f) orelse continue;
        const pt = cell.pointGeometry(f) orelse continue;
        const slot = try idx.getOrPut(try pointLocKey(a, pt));
        if (!slot.found_existing) slot.value_ptr.* = .empty;
        try slot.value_ptr.append(a, sector);
    }
    return idx;
}

/// Whether the arc of `sector` must move out from 20 mm to 25 mm: a wider
/// sector at the same position overlaps it, and the two arcs are on each
/// other at 20 mm (the loop for co-located lights of LIGHTS06, S-52 13.2.4).
/// S-101 has the result as sectorArcExtension.
fn arcExtended(sector: LightSector, at_position: []const LightSector) bool {
    for (at_position) |other| {
        if (other.width > sector.width + LightSector.eps and sector.overlaps(other)) return true;
    }
    return false;
}

/// The sector of LIGHTS feature `f`, or null when its limits make no sector
/// (LIGHTS06, S-52 13.2.4): a limit is absent, the two limits are equal, or
/// they are 0 and 360. A limit that is not a number counts as absent.
fn lightSector(f: s57.Feature) ?LightSector {
    const one = sectorLimit(f, s57.ATTR_SECTR1) orelse return null;
    const two = sectorLimit(f, s57.ATTR_SECTR2) orelse return null;
    const width = @mod(two - one, 360.0);
    if (width < LightSector.eps or width > 360.0 - LightSector.eps) return null;
    return .{ .start = one, .width = width };
}

fn sectorLimit(f: s57.Feature, code: u16) ?f64 {
    const v = std.fmt.parseFloat(f64, attrTrim(f, code)) catch return null;
    return if (std.math.isFinite(v)) v else null;
}

/// Whether LIGHTS feature `f` marks a direction to steer: a directional light
/// (CATLIT 1) or a moire effect light (CATLIT 16), which is a type of
/// directional light.
fn isDirectional(f: s57.Feature) bool {
    return hasListVal(attrTrim(f, s57.ATTR_CATLIT), 1) or isMoire(f);
}

fn isMoire(f: s57.Feature) bool {
    return hasListVal(attrTrim(f, s57.ATTR_CATLIT), 16);
}

/// S-101 light class for an S-57 LIGHTS feature (port of complex.go resolveLightClass):
/// limits that make a sector OR a directional light -> LightSectored (sector legs/arcs +
/// directional characters); air obstruction / fog detector -> their dedicated rules;
/// everything else an all-around light.
fn resolveLightClass(f: s57.Feature) []const u8 {
    if (lightSector(f) != null) return "LightSectored";
    const catlit = attrTrim(f, s57.ATTR_CATLIT);
    if (isDirectional(f)) return "LightSectored"; // directional function, moire effect
    if (hasListVal(catlit, 6)) return "LightAirObstruction";
    if (hasListVal(catlit, 7)) return "LightFogDetector";
    return "LightAllAround";
}

// --- S-65 Annex B value-level conversion (Gap A) ----------------------------
// The adapter forwards attribute VALUES verbatim (name-translated only), but S-65
// prohibits or remaps some raw S-57 enumerate values in S-101. Applied per S-57
// attribute code so it covers every feature class that reads the attribute.
//
//   TECSOU (§2.2.3.5): 6 (swept by wire-drag) -> 18 (mechanically swept), 7 (found by
//     laser) -> 15 (LIDAR), 14 (computer generated) -> 17 (hyperspectral imagery). Every
//     surviving S-57 value is already in the S-101 techniqueOfVerticalMeasurement list.
//   QUASOU (§2.2.3.3): 5 (no bottom found) is prohibited for quality of vertical
//     measurement -> drop. (On SOUNDG proper, S-65 re-routes the feature to
//     DepthNoBottomFound; SOUNDG is emitted as a multipoint upstream of this adapter,
//     so here — Wreck/Obstruction/UnderwaterAwashRock — the attribute simply drops.)
//
//   A number of one class only: CATSPM 9 -> 10 for BCNSPP (§12.3.1), and CATPIP
//     5 -> 7 for PIPSOL (§11.6.1). Another class keeps the number of S-57.
//
//   CATCBL: 4 (telephone) and 5 (telegraph) have the one value 10
//     (telecommunications cable) in S-101.
//   CONRAD: radarConspicuous is a boolean. 1 (radar conspicuous) and 3 (radar
//     conspicuous, has a radar reflector) are true, and 2 is false (DCEG 2.4.10).
//
// TECSOU is an S-57 list, so map element-wise and rejoin; an all-dropped list (or a
// single dropped value) yields "" and the caller omits the attribute.
fn s65RemapValue(a: std.mem.Allocator, objl: u16, code: u16, v: []const u8) ![]const u8 {
    if (code == s57.ATTR_CONRAD) return if (hasListVal(v, 1) or hasListVal(v, 3)) "true" else if (hasListVal(v, 2)) "false" else "";
    switch (code) {
        s57.ATTR_TECSOU, s57.ATTR_QUASOU, s57.ATTR_CATCBL, s57.ATTR_CATSPM, s57.ATTR_CATACH, ATTR_CATREA, ATTR_CATPIP => {},
        else => return v,
    }
    var out = std.ArrayList(u8).empty;
    var it = std.mem.splitScalar(u8, v, ',');
    while (it.next()) |p| {
        const t = std.mem.trim(u8, p, " ");
        if (t.len == 0) continue;
        const n = std.fmt.parseInt(i64, t, 10) catch {
            if (out.items.len > 0) try out.append(a, ',');
            try out.appendSlice(a, t); // non-numeric (unexpected): forward verbatim
            continue;
        };
        const mapped: ?i64 = switch (code) {
            s57.ATTR_CATCBL => switch (n) {
                4, 5 => 10, // telephone, telegraph -> telecommunications cable
                else => n,
            },
            // ODAS -> recording mark, for a beacon only (S-65 §12.3.1). A buoy keeps its 9,
            // and with it the symbol of a large buoy.
            s57.ATTR_CATSPM => if (n == 9 and objl == OBJL_BCNSPP) 10 else n,
            s57.ATTR_CATACH => if (n == 9) 10 else n, // up to 24 hours -> a limited time
            ATTR_CATREA => if (n == 26) 32 else n, // water skiing -> recreation
            ATTR_CATPIP => if (n == 5 and objl == OBJL_PIPSOL) 7 else n, // bubbler system -> bubble curtain (11.6.1)
            s57.ATTR_TECSOU => switch (n) {
                6 => 18, // swept by wire-drag -> mechanically swept
                7 => 15, // found by laser -> found by LIDAR
                14 => 17, // computer generated -> hyperspectral imagery
                else => n,
            },
            s57.ATTR_QUASOU => switch (n) {
                5 => null, // "no bottom found" prohibited for quality of vertical measurement
                else => n,
            },
            else => n,
        };
        if (mapped) |m| {
            if (out.items.len > 0) try out.append(a, ',');
            try out.appendSlice(a, try std.fmt.allocPrint(a, "{d}", .{m}));
        }
    }
    return out.items;
}

/// True when S-65 does not convert `f`, although S-101 has a class for others of its
/// kind: a control point that is no triangulation mark (CATCTR 1) and no boundary mark
/// (5), which are the ones that a mariner can see (§4.3), and the sector where
/// something hides a light (LITVIS 7, §12.8.6). The display has nothing for them.
fn isLeftOut(f: s57.Feature) bool {
    return switch (f.objl) {
        s57.OBJL_CTRPNT => !hasListVal(attrTrim(f, s57.ATTR_CATCTR), 1) and !hasListVal(attrTrim(f, s57.ATTR_CATCTR), 5),
        s57.OBJL_LIGHTS => hasListVal(attrTrim(f, s57.ATTR_LITVIS), 7),
        else => false,
    };
}

/// S-65 §2.2.3 QUAPOS -> qualityOfHorizontalMeasurement value map (Gap A.1). The raw
/// S-57 QUAPOS enumerate is NOT a valid S-101 value as-is: each of 3 to 9 and 11
/// becomes 4 (approximate), and 1 (surveyed) / 2 (unsurveyed) /
/// 10 (precisely known) have no S-101 quality-of-horizontal-measurement equivalent and
/// drop (null, as does the 0 "absent" aggregate). Applied to the featureQuapos
/// aggregate; the low-accuracy dashed-line switch reads that raw aggregate directly
/// (scene), so this remap only shapes the value carried in the adapted feature model.
pub fn s65RemapQuapos(q: i32) ?i64 {
    return switch (q) {
        3...9, 11 => 4,
        else => null, // 0 absent; 1/2/10 have no S-101 equivalent
    };
}

/// The attributes that the class has in S-101, each one time. S-57 permits some that
/// S-101 does not, and a chart can have one that neither permits. A rule reads none of
/// these. An attribute with one value in S-101 that is a list in S-57, such as CATVEG
/// 16,13, keeps the first value.
///
/// Three groups stay that the class does not have. Some rules read a part of a complex
/// attribute on the feature, for example orientationValue. The adapter puts the quality
/// of a position on the feature, and it derives inTheWater for a slope. And the rules
/// of a light with sectors can read its rhythm on the feature.
fn ofClass(a: std.mem.Allocator, class: []const u8, simple: []const NameVal, children: []const ChildEntry) !CNode {
    const bindings = catalogue.bindings(class);
    var values: std.ArrayList(NameVal) = try .initCapacity(a, simple.len);
    next: for (simple) |attr| {
        for (values.items) |have| if (std.mem.eql(u8, have.name, attr.name)) continue :next;
        if (listHasStr(&.{ "qualityOfHorizontalMeasurement", "inTheWater" }, attr.name)) {
            values.appendAssumeCapacity(attr);
            continue;
        }
        const binding = bindingOf(bindings, attr.name) orelse for (bindings) |b| {
            // The topmark of a buoy or a beacon is an object of its own in S-57.
            if (std.mem.eql(u8, b.ref, "topmark")) continue;
            if (catalogue.isComplex(b.ref)) if (bindingOf(catalogue.bindings(b.ref), attr.name)) |part| break part;
        } else continue;
        // A complex attribute with the name of an S-57 attribute has its own node.
        const kind = catalogue.valueType(attr.name) orelse continue;
        if (isOfColours(attr.name) and !allNumbers(attr.value)) continue;
        const value = if (std.mem.eql(u8, kind, "enumeration"))
            try numbersOf(a, attr.value, binding.upper == 1) orelse continue
        else
            attr.value;
        values.appendAssumeCapacity(.{ .name = attr.name, .value = value });
    }
    var nodes: std.ArrayList(ChildEntry) = try .initCapacity(a, children.len);
    for (children) |child| {
        const light = std.mem.eql(u8, child.code, "rhythmOfLight") and std.mem.startsWith(u8, class, "Light");
        if (light or bindingOf(bindings, child.code) != null) nodes.appendAssumeCapacity(child);
    }
    return .{ .simple = values.items, .children = nodes.items };
}

/// The Bridge of a span. The values were compared with the list of the span, and S-101
/// has another one for a bridge: a suspension bridge is no kind of opening bridge.
fn bridgeOf(a: std.mem.Allocator, simple: []const NameVal, children: []const ChildEntry) !CNode {
    var values: std.ArrayList(NameVal) = try .initCapacity(a, simple.len);
    for (simple) |attr| {
        const value = try filterPermitted(a, "Bridge", attr.name, attr.value);
        if (value.len > 0 or attr.value.len == 0) values.appendAssumeCapacity(.{ .name = attr.name, .value = value });
    }
    return ofClass(a, "Bridge", values.items, children);
}

/// The numbers in the value of an enumeration, or the first one, or null when no part is
/// a number. An attribute with a value that nobody can read is as absent: the chart still
/// shows its buoy. An empty value stays, because it is an unknown one.
fn numbersOf(a: std.mem.Allocator, value: []const u8, first: bool) !?[]const u8 {
    if (value.len == 0) return value;
    var out: std.ArrayList(u8) = .empty;
    var parts = std.mem.splitScalar(u8, value, ',');
    while (parts.next()) |raw| {
        const part = std.mem.trim(u8, raw, " ");
        _ = std.fmt.parseInt(u16, part, 10) catch continue;
        if (first) return part;
        if (out.items.len > 0) try out.append(a, ',');
        try out.appendSlice(a, part);
    }
    return if (out.items.len > 0) out.items else null;
}

fn isOfColours(name: []const u8) bool {
    return listHasStr(&.{ "colour", "colourPattern" }, name);
}

/// The colours of a mark or a light say in their order which one it is. With one of
/// them lost, the others are another mark, so all of them count as absent.
fn allNumbers(value: []const u8) bool {
    var parts = std.mem.splitScalar(u8, value, ',');
    while (parts.next()) |part| _ = std.fmt.parseInt(u16, std.mem.trim(u8, part, " "), 10) catch return value.len == 0;
    return true;
}

/// True when S-57 has the value `n` for COLOUR or COLPAT.
fn inS57(attr: []const u8, n: i64) bool {
    return n >= 1 and n <= @as(i64, if (std.mem.eql(u8, attr, "colour")) 13 else 6);
}

fn bindingOf(bindings: []const catalogue.Binding, name: []const u8) ?catalogue.Binding {
    for (bindings) |b| if (std.mem.eql(u8, b.ref, name)) return b;
    return null;
}

/// Drop enumerate values not on the S-101 per-class permitted list (FeatureCatalogue
/// attributeBinding <permittedValues>; S-65 Table A-2 "restricted allowable values").
/// List-valued attributes filter element-wise; a fully-emptied list returns "" and the
/// caller omits the attribute. Attributes with no per-class restriction pass through,
/// as do non-numeric elements (defensive — permitted lists only bind enumerations).
/// Runs AFTER s65RemapValue, so a remapped value (TECSOU 14->17) is checked as 17.
fn filterPermitted(a: std.mem.Allocator, class: []const u8, attr: []const u8, v: []const u8) ![]const u8 {
    const allowed = catalogue.permittedValues(class, attr) orelse return v;
    var out = std.ArrayList(u8).empty;
    var it = std.mem.splitScalar(u8, v, ',');
    while (it.next()) |p| {
        const t = std.mem.trim(u8, p, " ");
        if (t.len == 0) continue;
        const n = std.fmt.parseInt(i64, t, 10) catch {
            if (out.items.len > 0) try out.append(a, ',');
            try out.appendSlice(a, t);
            continue;
        };
        if (std.mem.indexOfScalar(i64, allowed, n) == null) {
            // With a colour that S-57 does not have, nobody knows the mark (see
            // allNumbers). One that only this class lacks goes alone, as S-65 has it: a
            // light of white and black is a white light.
            if (isOfColours(attr) and !inS57(attr, n)) return "";
            continue; // off-list -> drop
        }
        if (out.items.len > 0) try out.append(a, ',');
        try out.appendSlice(a, t);
    }
    return out.items;
}

// --- S-65 Annex B §E per-object whole-attribute drop-list (Gap E) -----------
// S-65 lists attributes that "will not be converted" for a given S-57 object: the
// S-101 feature class either prohibits the attribute or has no home for it. The
// generic attribute loop translates by NAME only, so absent this filter it would
// forward the attribute and the adapted model would carry a value S-101 rejects for
// that class (a rule reading it then renders a plausible-but-wrong chart). This is
// the write-side analog of filterPermitted — that drops off-list VALUES, this drops
// the whole ATTRIBUTE. Keyed by the raw S-57 (object acronym, attribute acronym)
// pair, matching S-65 §E and tools/s101_coverage.zig's `DROP` table (keep the two in
// sync: the coverage tool reports the read-side at-risk view, this enforces the write
// side). SOUNDG/EXPSOU never fires here (SOUNDG is skipped upstream as a multipoint);
// it is kept for a 1:1 correspondence with the coverage table.
pub const AttrDrop = struct { obj: []const u8, acr: []const u8 };
pub const DROP_ATTRS = [_]AttrDrop{
    .{ .obj = "DEPARE", .acr = "QUASOU" },
    .{ .obj = "CBLSUB", .acr = "DRVAL1" },
    .{ .obj = "CBLSUB", .acr = "DRVAL2" },
    .{ .obj = "CONZNE", .acr = "STATUS" },
    .{ .obj = "BOYINB", .acr = "MARSYS" },
    .{ .obj = "BOYINB", .acr = "VERLEN" },
    .{ .obj = "PONTON", .acr = "NATCON" },
    .{ .obj = "LNDRGN", .acr = "NATQUA" },
    .{ .obj = "OFSPLF", .acr = "NATCON" },
    .{ .obj = "RADSTA", .acr = "DATEND" },
    .{ .obj = "RADSTA", .acr = "DATSTA" },
    .{ .obj = "RDOSTA", .acr = "ORIENT" },
    .{ .obj = "MAGVAR", .acr = "DATEND" },
    .{ .obj = "MAGVAR", .acr = "DATSTA" },
    .{ .obj = "SWPARE", .acr = "QUASOU" },
    .{ .obj = "SWPARE", .acr = "SOUACC" },
    .{ .obj = "SWPARE", .acr = "TECSOU" },
    .{ .obj = "SOUNDG", .acr = "EXPSOU" },
    .{ .obj = "DRYDOC", .acr = "HORACC" },
    .{ .obj = "FLODOC", .acr = "HORACC" },
    .{ .obj = "OBSTRN", .acr = "NATCON" },
    .{ .obj = "OBSTRN", .acr = "NATQUA" },
    // techniqueOfVerticalMeasurement is prohibited for Quality of Bathymetric Data
    // (S-65 §2.2.3.1); producers wanting to keep it re-encode it on the individual
    // dangers or a Quality of Survey. NOT dropped for M_SREL: S-101 *allows* it on
    // Quality of Survey (S-57 prohibits TECSOU on M_SREL anyway, so it never occurs).
    .{ .obj = "M_QUAL", .acr = "TECSOU" },
};

/// Whether S-65 Annex B §E says S-57 attribute `attl` "will not convert" for S-57
/// object `objl` — i.e. drop the whole attribute from the adapted feature model.
/// Resolves both codes to their S-57 acronyms (the DROP_ATTRS key); an unknown code
/// yields no acronym and so no drop (fail-open: never drop an attribute we can't name).
fn isDroppedAttr(objl: u16, attl: u16) bool {
    const obj = catalogue.acronymByObjl(objl) orelse return false;
    const acr = catalogue.attrAcronym(attl) orelse return false;
    for (DROP_ATTRS) |d|
        if (std.mem.eql(u8, d.obj, obj) and std.mem.eql(u8, d.acr, acr)) return true;
    return false;
}

/// First integer in the S-57 comma-separated list `csv`, or 0 if none.
/// Port of complex.go firstListVal.
fn firstListVal(csv: []const u8) i64 {
    var it = std.mem.splitScalar(u8, csv, ',');
    const first = it.next() orelse return 0;
    return std.fmt.parseInt(i64, std.mem.trim(u8, first, " "), 10) catch 0;
}

// S-101 natureOfSurface allowable enumerate list (FeatureCatalogue.xml). S-57
// NATSUR can carry values off this list (10 marsh, 12/13, 15/16); S-65 Annex B
// says off-list values "will not convert" — and SeabedArea.lua's abbrev table
// (keyed by exactly this set) would nil-concat and error under pcall on one, so
// dropping them is both conformance-correct and crash-safe.
const NATURE_OF_SURFACE_ALLOWED = [_]i64{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 14, 17, 18 };

const max_natures = 32;

/// NATSUR (nature of surface) is an S-57 list; S-101 models each value as its own
/// surfaceCharacteristics complex instance: one natureOfSurface (shared enum, no
/// value remap), its term from NATQUA, and the number of layers above it. No seabed
/// has more than max_natures. SeabedArea's rule iterates feature.surfaceCharacteristics
/// and reads [i].natureOfSurface for the SEABED abbreviation text and rock-ledge
/// fill; without this it silent-defaults to the plain fill. Off-list values drop.
fn buildSurfaceCharacteristics(a: std.mem.Allocator, children: *std.ArrayList(ChildEntry), f: s57.Feature) !void {
    // A slash begins the next layer down, and a comma the next nature in one layer.
    // NATQUA has the same separators, so its values are at the same places.
    var layers = std.mem.splitScalar(u8, attrTrim(f, s57.ATTR_NATSUR), '/');
    var layer_terms = std.mem.splitScalar(u8, attrTrim(f, s57.ATTR_NATQUA), '/');
    var depth: usize = 0;
    var count: usize = 0;
    while (layers.next()) |layer| : (depth += 1) {
        var natures = std.mem.splitScalar(u8, layer, ',');
        var terms = std.mem.splitScalar(u8, layer_terms.next() orelse "", ',');
        while (natures.next()) |p| {
            const term = std.mem.trim(u8, terms.next() orelse "", " ");
            const t = std.mem.trim(u8, p, " ");
            const n = std.fmt.parseInt(i64, t, 10) catch continue;
            if (std.mem.indexOfScalar(i64, &NATURE_OF_SURFACE_ALLOWED, n) == null) continue;
            if (count == max_natures) return;
            count += 1;
            const term_value = std.fmt.parseInt(u8, term, 10) catch 0;
            var subs = std.ArrayList(NameVal).empty;
            try subs.append(a, .{ .name = "natureOfSurface", .value = t });
            if (term_value >= 1 and term_value <= 10) try subs.append(a, .{ .name = "natureOfSurfaceQualifyingTerms", .value = term });
            try subs.append(a, .{ .name = "underlyingLayer", .value = try std.fmt.allocPrint(a, "{d}", .{depth}) });
            try appendChild(a, children, "surfaceCharacteristics", .{ .simple = subs.items });
        }
    }
}

/// MORFAC (mooring/warping facility) decomposes by CATMOR into distinct point
/// classes (no single alias). Port of complex.go resolveMooringClass.
fn resolveMooringClass(f: s57.Feature) ?[]const u8 {
    const code: []const u8 = switch (firstListVal(attrTrim(f, s57.ATTR_CATMOR))) {
        4 => "ShorelineConstruction", // tie-up wall
        // No category: S-65 gives no class. S-52 draws the symbol of a dolphin.
        0 => if (f.prim == 2) "Pile" else "Dolphin",
        1, 2 => "Dolphin", // dolphin, deviation dolphin
        3 => "Bollard",
        // A chain, wire, or cable. The class of a submarine cable has a line only.
        6 => if (f.prim == 2) "CableSubmarine" else "MooringTrot",
        7 => "MooringBuoy",
        else => "Pile", // post or pile (5), unknown
    };
    return if (catalogue.hasFeature(code)) code else null;
}

/// True when BOYSPP `f` marks a new wreck: a general warning mark (CATSPM 27)
/// in blue and yellow (COLOUR 5,6 or 6,5) vertical stripes (COLPAT 2), with a
/// buoy shape that the S-101 class permits (BOYSHP 1 to 6). S-65 §12.4.1.1.
fn isEmergencyWreckBuoy(f: s57.Feature) bool {
    const shape = firstListVal(attrTrim(f, s57.ATTR_BOYSHP));
    if (shape < 1 or shape > 6) return false;
    if (!isOnlyVal(attrTrim(f, s57.ATTR_CATSPM), 27)) return false;
    if (!isOnlyVal(attrTrim(f, s57.ATTR_COLPAT), 2)) return false;
    // The order of two vertical stripes has no meaning.
    const colour = attrTrim(f, s57.ATTR_COLOUR);
    return std.mem.eql(u8, colour, "5,6") or std.mem.eql(u8, colour, "6,5");
}

const OBJL_NEWOBJ: u16 = 163;
const OBJL_BCNSPP: u16 = 9;
const ATTR_CLSNAM: u16 = 191;
const ATTR_SYMINS: u16 = 192;

/// The names of the virtual aids of S-57 (UOC table 12.6), and the value of
/// virtualAISAidToNavigationType for each. A lateral aid has the same name in
/// the two IALA regions, and other colours. The mark in its drawing (SYMINS)
/// says which region it is. The symbols of the values 7 and 8 are the lateral
/// marks of region B, and the feature catalogue names these values "preferred
/// channel".
const virtual_aids = [_]struct { name: []const u8, mark: []const u8 = "", type: []const u8 }{
    .{ .name = "North Cardinal", .type = "1" },
    .{ .name = "East Cardinal", .type = "2" },
    .{ .name = "South Cardinal", .type = "3" },
    .{ .name = "West Cardinal", .type = "4" },
    .{ .name = "Port Lateral", .mark = "SY(BOYLAT24)", .type = "5" },
    .{ .name = "Starboard Lateral", .mark = "SY(BOYLAT13)", .type = "6" },
    .{ .name = "Port Lateral", .mark = "SY(BOYLAT23)", .type = "7" },
    .{ .name = "Starboard Lateral", .mark = "SY(BOYLAT14)", .type = "8" },
    .{ .name = "Isolated Danger", .type = "9" },
    .{ .name = "Safe Water", .type = "10" },
    .{ .name = "Special Purpose", .type = "11" },
    .{ .name = "Wreck Marking", .type = "12" },
};

/// The S-101 type of the virtual AIS aid `f`, from the class name of the new
/// object. Null for each other object, for a name that is not in the table,
/// and for a lateral aid of an unknown region: a guess can give it the wrong
/// colour. S-65 §12.14.1.1. Upper and lower case count the same, and so do
/// spaces around the parts of the name.
pub fn virtualAidType(f: s57.Feature) ?[]const u8 {
    if (f.objl != OBJL_NEWOBJ or f.prim != 1) return null;
    const class = attrTrim(f, ATTR_CLSNAM);
    const comma = std.mem.indexOfScalar(u8, class, ',') orelse return null;
    if (!std.ascii.eqlIgnoreCase(std.mem.trim(u8, class[0..comma], " "), "Virtual AtoN")) return null;
    const name = std.mem.trim(u8, class[comma + 1 ..], " ");
    const drawing = attrTrim(f, ATTR_SYMINS);
    for (virtual_aids) |aid| {
        if (std.ascii.eqlIgnoreCase(name, aid.name) and std.mem.indexOf(u8, drawing, aid.mark) != null) return aid.type;
    }
    return null;
}

/// True when the new object `f` says that it is a virtual AIS aid: in its class name or
/// its note, or with the text "V-AIS" of its drawing. S-65 §12.14.1.1. Its type can be
/// unknown (see `virtualAidType`). Each other new object has no class of S-101.
fn isVirtualAid(f: s57.Feature) bool {
    for ([_]u16{ ATTR_CLSNAM, s57.ATTR_INFORM, ATTR_SYMINS }) |code| {
        const text = attrTrim(f, code);
        for ([_][]const u8{ "virtual", "v-ais" }) |word| {
            if (std.ascii.findIgnoreCase(text, word) != null) return true;
        }
    }
    return false;
}

/// True when the anchorage or anchor berth `f` is a mooring area for small craft
/// (CATACH 8). S-101 has the class MooringArea for it, and no value 8 in
/// categoryOfAnchorage. S-65 §9.2.1 and §9.2.2.
fn isSmallCraftMooring(f: s57.Feature) bool {
    return f.prim != 2 and isOnlyVal(attrTrim(f, s57.ATTR_CATACH), 8);
}

const OBJL_VEGATN: u16 = 155;
const OBJL_LNDRGN: u16 = 73;
const OBJL_SEAARE: u16 = 119;
const OBJL_SMCFAC: u16 = 128;
const ATTR_CATVEG: u16 = 68;

/// True when VEGATN `f` has mangroves (CATVEG 7) or mangrove trees (21), also
/// beside other plants: the mangroves are the danger.
fn isMangrove(f: s57.Feature) bool {
    const plants = attrTrim(f, ATTR_CATVEG);
    return hasListVal(plants, 7) or hasListVal(plants, 21);
}

/// Whether the S-57 list value `csv` is the one value `want`.
fn isOnlyVal(csv: []const u8, want: i64) bool {
    return std.mem.indexOfScalar(u8, csv, ',') == null and firstListVal(csv) == want;
}

const ATTR_CATCOA: u16 = 15;
const ATTR_CATSCF: u16 = 65;
const ATTR_HORACC: u16 = 97;
const ATTR_SIGSEQ: u16 = 143;
const ATTR_SORIND: u16 = 148;
const ATTR_VERACC: u16 = 180;
const ATTR_CATREA: u16 = 56;
const ATTR_CATRUN: u16 = 58;
const ATTR_CATPIP: u16 = 47;

/// The values of CATBRG that S-101 has in two other attributes (S-65 §4.8.10).
const bridge_kinds = [_]struct { catbrg: i64, attr: []const u8, value: []const u8 }{
    .{ .catbrg = 6, .attr = "bridgeConstruction", .value = "3" }, // pontoon
    .{ .catbrg = 8, .attr = "bridgeConstruction", .value = "5" }, // transporter
    .{ .catbrg = 10, .attr = "bridgeConstruction", .value = "2" }, // viaduct
    .{ .catbrg = 12, .attr = "bridgeConstruction", .value = "4" }, // suspension
    .{ .catbrg = 9, .attr = "bridgeFunction", .value = "3" }, // for walkers
    .{ .catbrg = 11, .attr = "bridgeFunction", .value = "4" }, // aqueduct
};

/// The classes that S-101 has for a line or an area only. S-65 does not convert a point
/// of them (§4.6.6.6, §4.7.7.1, §4.8.3, §4.8.8, §4.8.12).
const no_point_classes = [_][]const u8{ "Gridiron", "Rapids", "Road", "Runway", "Tunnel" };

/// The kinds of a coastline that are its material in S-101: CATCOA, and the value of
/// natureOfSurface (S-65 §4.5.1).
const shore_materials = [_]struct { catcoa: []const u8, surface: []const u8 }{
    .{ .catcoa = "3", .surface = "4" }, // sand
    .{ .catcoa = "4", .surface = "5" }, // stone
    .{ .catcoa = "5", .surface = "7" }, // pebbles
    .{ .catcoa = "9", .surface = "14" }, // coral
    .{ .catcoa = "11", .surface = "17" }, // shells
};

/// The categories that S-57 has only as a note (S-65 §6.2.2 and §11.7.4).
/// With `wins`, the note goes before a value of the chart, which is only the nearest one
/// that S-57 has.
const note_categories = [_]struct { class: []const u8, note: []const u8, attr: []const u8, value: []const u8, wins: bool = false }{
    .{ .class = "Obstruction", .note = "Wave energy device", .attr = "categoryOfObstruction", .value = "12" },
    .{ .class = "Obstruction", .note = "Underwater turbine", .attr = "categoryOfObstruction", .value = "20" },
    .{ .class = "Obstruction", .note = "Decommissioned platform jacket", .attr = "categoryOfObstruction", .value = "24" },
    .{ .class = "OffshoreProductionArea", .note = "Wave farm", .attr = "categoryOfOffshoreProductionArea", .value = "2" },
    .{ .class = "OffshoreProductionArea", .note = "Current farm", .attr = "categoryOfOffshoreProductionArea", .value = "3" },
    .{ .class = "Building", .note = "Boathouse", .attr = "function", .value = "47" },
    .{ .class = "Building", .note = "Boatshed", .attr = "function", .value = "47" },
    .{ .class = "CoastGuardStation", .note = "Maritime Rescue and Coordination Centre", .attr = "isMRCC", .value = "true" },
    .{ .class = "VerticalDatumOfData", .note = "Baltic Sea chart datum 2000", .attr = "verticalDatum", .value = "44", .wins = true },
    .{ .class = "SoundingDatum", .note = "Baltic Sea chart datum 2000", .attr = "verticalDatum", .value = "44", .wins = true },
    .{ .class = "SoundingDatum", .note = "National low water datum", .attr = "verticalDatum", .value = "50", .wins = true },
    .{ .class = "Berth", .note = "Dangerous or hazardous cargo", .attr = "categoryOfCargo", .value = "7" },
    .{ .class = "FogSignal", .note = "Radio activated", .attr = "signalGeneration", .value = "5", .wins = true },
    .{ .class = "FogSignal", .note = "Call activated", .attr = "signalGeneration", .value = "6", .wins = true },
    // The text of such a light ends with "(man)".
    .{ .class = "LightAllAround", .note = "Radio activated light", .attr = "signalGeneration", .value = "5" },
    .{ .class = "LightAllAround", .note = "Call activated light", .attr = "signalGeneration", .value = "6" },
    .{ .class = "LightSectored", .note = "Radio activated light", .attr = "signalGeneration", .value = "5" },
    .{ .class = "LightSectored", .note = "Call activated light", .attr = "signalGeneration", .value = "6" },
    .{ .class = "LightFogDetector", .note = "Radio activated light", .attr = "signalGeneration", .value = "5" },
    .{ .class = "LightFogDetector", .note = "Call activated light", .attr = "signalGeneration", .value = "6" },
};

/// The notes of an ADMARE that is a district of its own kind.
const district_notes = [_]struct { note: []const u8, class: []const u8 }{
    .{ .note = "Marine pollution regulations area", .class = "MarinePollutionRegulationsArea" },
    .{ .note = "Vessel traffic service area", .class = "VesselTrafficServiceArea" },
    .{ .note = "Pilotage district", .class = "PilotageDistrict" },
};

/// The notes of a named area that has a class of its own in S-101.
const area_notes = [_]struct { objl: u16, note: []const u8, class: []const u8 }{
    .{ .objl = OBJL_LNDRGN, .note = "Island group", .class = "IslandGroup" },
    .{ .objl = OBJL_SEAARE, .note = "Traffic separation scheme", .class = "TrafficSeparationScheme" },
    .{ .objl = OBJL_SEAARE, .note = "Archipelagic sea lane", .class = "ArchipelagicSeaLane" },
};

/// The units of a distance on a waterway, and their values in S-101 (S-65 §4.4).
const distance_units = [_]struct { word: []const u8, value: []const u8 }{
    .{ .word = " metres", .value = "1" },
    .{ .word = " yards", .value = "2" },
    .{ .word = " kilometres", .value = "3" },
    .{ .word = " statute miles", .value = "4" },
    .{ .word = " nautical miles", .value = "5" },
};

/// `text` when it is a number of zero or more, or null.
fn amount(text: []const u8) ?[]const u8 {
    const n = std.fmt.parseFloat(f64, text) catch return null;
    return if (n >= 0 and n < 1e6) text else null;
}

/// True when `attrs` has a value for `name`.
fn hasValue(attrs: []const NameVal, name: []const u8) bool {
    for (attrs) |at| if (std.mem.eql(u8, at.name, name)) return true;
    return false;
}

/// A complex attribute with the value `value` of `name`, and its accuracy, which is "" when
/// the chart gives none: `across` for a width and `up` for a height (S-65 §2.2.4).
fn clearance(a: std.mem.Allocator, name: []const u8, value: []const u8, across: []const u8, up: []const u8) !CNode {
    var node = NodeBuilder{ .a = a };
    try node.addSimple(name, value);
    if (amount(across)) |n| try node.addSimple("horizontalDistanceUncertainty", n);
    if (amount(up)) |n| {
        var part = NodeBuilder{ .a = a };
        try part.addSimple("uncertaintyFixed", n);
        try node.addChild("verticalUncertainty", part.build());
    }
    return node.build();
}

/// Gives `name` the value `value` in `attrs`, also when it has another one.
fn setValue(a: std.mem.Allocator, attrs: *std.ArrayList(NameVal), name: []const u8, value: []const u8) !void {
    for (attrs.items) |*at| if (std.mem.eql(u8, at.name, name)) {
        at.value = value;
        return;
    };
    try attrs.append(a, .{ .name = name, .value = value });
}

/// The number in a note such as "3 chimneys" on a landmark of that category.
fn countOfLandmarks(f: s57.Feature) ?[]const u8 {
    const kinds = [_]struct { catlmk: i64, word: []const u8 }{ .{ .catlmk = 3, .word = " chimneys" }, .{ .catlmk = 5, .word = " flagpoles" } };
    for (kinds) |k| {
        if (!hasListVal(attrTrim(f, s57.ATTR_CATLMK), k.catlmk)) continue;
        const v = noteValue(f, "", k.word) orelse continue;
        const n = std.fmt.parseInt(u16, v, 10) catch return null;
        return if (n > 1) v else null;
    }
    return null;
}

const ais_note = "Automatic Identification System (AIS) aid to navigation";

/// True when INFORM of `f` is the note `text`. S-57 has no value for some objects of
/// S-101, so the producer writes a fixed note, and S-65 gives the object its class or its
/// category by it. The note must be the whole text: a longer text can say the opposite.
fn hasNote(f: s57.Feature, text: []const u8) bool {
    return std.ascii.eqlIgnoreCase(attrTrim(f, s57.ATTR_INFORM), text);
}

/// The words of the note of `f` between `before` and `after`, or null when the note is
/// another one.
fn noteValue(f: s57.Feature, before: []const u8, after: []const u8) ?[]const u8 {
    const note = attrTrim(f, s57.ATTR_INFORM);
    if (!std.ascii.startsWithIgnoreCase(note, before) or !std.ascii.endsWithIgnoreCase(note, after)) return null;
    if (note.len <= before.len + after.len) return null;
    return note[before.len .. note.len - after.len];
}

/// The longest time that a ship may stay at the anchorage `f`, in whole hours (S-65
/// §9.2.1 and §9.2.2).
fn anchorageHours(f: s57.Feature) ?[]const u8 {
    if (noteValue(f, "Anchorage limited to ", " hours")) |h| {
        if (std.fmt.parseInt(u16, h, 10)) |_| return h else |_| {}
    }
    return if (hasListVal(attrTrim(f, s57.ATTR_CATACH), 9)) "24" else null;
}

/// The speed limit that the note of `f` gives (S-65 §9.1.2).
fn speedLimit(f: s57.Feature) ?struct { value: []const u8, units: []const u8 } {
    const units = [_]struct { []const u8, []const u8 }{ .{ " knots", "4" }, .{ " km/h", "2" }, .{ " mph", "3" } };
    for (units) |u| {
        const v = noteValue(f, "Speed limit is ", u[0]) orelse continue;
        const n = std.fmt.parseFloat(f64, v) catch return null;
        return if (n > 0 and n < 200) .{ .value = v, .units = u[1] } else null;
    }
    return null;
}

fn isOneOf(code: []const u8, list: []const []const u8) bool {
    for (list) |c| if (std.mem.eql(u8, c, code)) return true;
    return false;
}

/// True when CATBRG of `f` has a kind of bridge that opens: opening, swing,
/// lifting, bascule, or draw bridge. A pontoon or transporter bridge is fixed,
/// unless the list also has one of these (S-65 §4.8.10).
fn isOpeningBridge(f: s57.Feature) bool {
    const cb = attrTrim(f, s57.ATTR_CATBRG);
    for ([_]i64{ 2, 3, 4, 5, 7 }) |k| if (hasListVal(cb, k)) return true;
    return false;
}

/// The span class that has the clearances of BRIDGE `f`, or null when it has
/// none. In S-101 only a span has a clearance. The clearance that the chart
/// gives selects the class: VERCCL and VERCOP are of an opening span, and
/// VERCLR is of a fixed span, which an opening bridge can have too.
fn resolveSpanClass(f: s57.Feature) ?[]const u8 {
    const moves = attrTrim(f, s57.ATTR_VERCCL).len > 0 or attrTrim(f, s57.ATTR_VERCOP).len > 0;
    const fixed = attrTrim(f, s57.ATTR_VERCLR).len > 0;
    if (moves and fixed) return if (isOpeningBridge(f)) "SpanOpening" else "SpanFixed";
    if (moves) return "SpanOpening";
    if (fixed) return "SpanFixed";
    if (attrTrim(f, s57.ATTR_HORCLR).len == 0) return null;
    return if (isOpeningBridge(f)) "SpanOpening" else "SpanFixed";
}

/// True when BRIDGE `f` with a span also needs its Bridge feature drawn: for the
/// name, or for the opening symbol of a bridge whose span is fixed. Without
/// these, S-101 has the bridge with no geometry, and the span is the drawing.
fn needsBridgeAndSpan(f: s57.Feature, span: []const u8) bool {
    if (attrTrim(f, s57.ATTR_OBJNAM).len > 0 or attrTrim(f, s57.ATTR_NOBJNM).len > 0) return true;
    return isOpeningBridge(f) and std.mem.eql(u8, span, "SpanFixed");
}

/// S-57 object class -> S-101 feature class, including the attribute-dependent
/// aliases (LIGHTS, MORFAC, ADMARE, TSELNE/TSEZNE) and the meta classes (M_*);
/// an unmapped class returns null. Port of complex.go resolveCode + resolveClass.
/// Public so the tile emitter can tell a genuinely-unknown class (null → the
/// §10.1.1 QUESMRK1 mark) from a mapped class the rule simply didn't draw.
pub fn resolveClass(f: s57.Feature) ?[]const u8 {
    switch (f.objl) {
        s57.OBJL_LIGHTS => return resolveLightClass(f),
        // Three kinds of a district have a class of their own (S-65 §11.16, §12.13, and §13.1.2).
        s57.OBJL_ADMARE => {
            if (f.prim == 3) for (district_notes) |d| if (hasNote(f, d.note)) return d.class;
            if (catalogue.hasFeature("AdministrationArea")) return "AdministrationArea";
        },
        s57.OBJL_MORFAC => if (resolveMooringClass(f)) |code| return code,
        OBJL_LNDRGN, OBJL_SEAARE => if (f.prim == 3) for (area_notes) |n| if (f.objl == n.objl and hasNote(f, n.note)) return n.class,
        // A mooring for visitors (S-65 §4.6.5). A buoy is a point only.
        OBJL_SMCFAC => if (f.prim == 1 and hasListVal(attrTrim(f, ATTR_CATSCF), 29)) return "MooringBuoy",
        // Any object that S-57 has no class for. The class table has the virtual aid for
        // it, and a mariner would look for that one on the AIS.
        OBJL_NEWOBJ => if (f.prim == 1 and !isVirtualAid(f)) return null,
        s57.OBJL_TSELNE, s57.OBJL_TSEZNE => if (catalogue.hasFeature("SeparationZoneOrLine")) return "SeparationZoneOrLine",

        // A place where the depth changes between two surveys. S-65 §5.8.1.
        OBJL_UNSARE => if (f.prim == 3 and hasNote(f, "Depth discontinuity")) return "DepthDiscontinuity",

        // A dredging area. With a second category it stays a restricted area. S-65 §11.1.
        OBJL_RESARE => if (f.prim == 3 and isOnlyVal(attrTrim(f, ATTR_CATREA), 21)) return "OffshoreProductionArea",

        // One S-57 class, two S-101 classes: a value of the category gives the
        // class of its own. S-101 removed the value from the first class, so
        // the object must not stay there with no category. A primitive that the
        // second class does not have stays in the first class: S-65 does not
        // convert a line of foul ground, and an obstruction is the safe drawing.
        s57.OBJL_OBSTRN => { // S-65 §6.2.2
            if (f.prim != 2 and isOnlyVal(attrTrim(f, s57.ATTR_CATOBS), 7)) return "FoulGround";
            if (f.prim != 1 and hasNote(f, "Submerged weir")) return "Dam";
        },
        OBJL_RUNWAY => if (f.prim == 1 and isOnlyVal(attrTrim(f, ATTR_CATRUN), 2)) return "Helipad", // S-65 §4.8.12
        OBJL_CTNARE => {
            if (f.prim != 2 and hasNote(f, "Discoloured water")) return "DiscolouredWater"; // S-65 §6.5
            if (f.prim == 3 and hasNote(f, "Collision regulations")) return "CollisionRegulations"; // S-65 §11.13.5
        },
        s57.OBJL_LNDMRK => if (f.prim == 1 and isOnlyVal(attrTrim(f, s57.ATTR_CATLMK), 19)) return "WindTurbine", // S-65 §4.8.15
        // A line stays vegetation: the rule Obstruction has no drawing of mangroves for it.
        OBJL_VEGATN => if (f.prim != 2 and isMangrove(f)) return "Obstruction", // S-65 §4.7.11
        s57.OBJL_WEDKLP => if (f.prim != 2 and isOnlyVal(attrTrim(f, s57.ATTR_CATWED), 3)) return "Seagrass", // S-65 §7.2.2
        s57.OBJL_ACHARE, s57.OBJL_ACHBRT => if (isSmallCraftMooring(f)) return "MooringArea",
        // The class of a pipeline is a line only. A point is an obstruction in the
        // water, and adaptCell makes a landmark of it on land (S-65 §11.6.1).
        OBJL_PIPSOL => if (f.prim == 1) return "Obstruction",
        s57.OBJL_BOYSPP => if (isEmergencyWreckBuoy(f)) return "EmergencyWreckMarkingBuoy",

        // CTRPNT (control point) has no S-101 class of its own; S-65 §4.3 re-models it
        // to Landmark (its categoryOfLandmark is synthesized from CATCTR in adaptCell).
        // Without this it resolves to null and the feature is dropped entirely.
        s57.OBJL_CTRPNT => if (catalogue.hasFeature("Landmark")) return "Landmark",
        // BRIDGE aliases three S-101 classes (Bridge/SpanFixed/SpanOpening). The
        // clearances of a bridge are attributes of a span, so a bridge with a
        // clearance is a span (resolveSpanClass), and adaptCell adds its Bridge
        // feature where that draws more. A bridge with no clearance is a Bridge, with
        // openingBridge from CATBRG. A point bridge has no Bridge/Span primitive
        // (Bridge.lua errors on Point), so re-model it to Landmark per S-65 §4.8.10.
        s57.OBJL_BRIDGE => {
            if (f.prim == 1) {
                if (catalogue.hasFeature("Landmark")) return "Landmark";
            } else return resolveSpanClass(f) orelse "Bridge";
        },
        // DAMCON (dam) aliases the S-101 Dam class, whose rule handles only Curve/Surface
        // and errors on a Point (Dam.lua:55). A point dam therefore has no valid Dam
        // portrayal, so S-65 §4.8.15 re-models it to Landmark (the generic point-structure
        // fallback, as for point BRIDGE). Line/area DAMCON stays Dam. Any CONVIS flows
        // through the generic loop as visualProminence; categoryOfLandmark isn't sourced
        // (DAMCON has no CATLMK) so Landmark draws its generic POSGEN01 mark. Note: CRANES
        // and VEGATN are NOT re-modelled — Crane.lua / Vegetation.lua handle Point natively.
        s57.OBJL_DAMCON => {
            if (f.prim == 1) {
                if (catalogue.hasFeature("Landmark")) return "Landmark";
            } else if (catalogue.hasFeature("Dam")) return "Dam";
        },
        else => {},
    }
    // Default: catalogue alias by numeric class, then by acronym for meta (M_*)
    // classes absent from the numeric table (M_QUAL -> QualityOfBathymetricData, …).
    if (resolveCode(f.objl)) |code| return code;
    if (catalogue.acronymByObjl(f.objl)) |acr| {
        // M_NSYS is two S-101 classes. An area with ORIENT is a local direction
        // of buoyage. An area with no ORIENT is a navigational system of marks
        // (S-65 §12.2). S-101 does not draw that one: the scene has its limit for the
        // view of the meta objects.
        if (std.mem.eql(u8, acr, "M_NSYS")) {
            if (f.prim != 3) return null;
            return if (attrTrim(f, s57.ATTR_ORIENT).len > 0) "LocalDirectionOfBuoyage" else "NavigationalSystemOfMarks";
        }
        return catalogue.resolveFeature(acr);
    }
    return null;
}

/// LITCHR of `f`, or "" for a value that S-101 does not have: interrupted quick (9),
/// interrupted very quick (10), and 20 (S-65 §12.8.1).
fn lightCharacteristic(f: s57.Feature) []const u8 {
    const v = attrTrim(f, s57.ATTR_LITCHR);
    return switch (firstListVal(v)) {
        1...8, 11...19, 25...29 => v,
        else => "",
    };
}

/// The nested sectorCharacteristics -> lightSector -> sectorLimit or
/// directionalCharacter of LightSectored. A LIGHTS object of S-57 has one sector, and
/// `members` are the objects of one light (LightGroups). The sectors with the same rhythm
/// are one sectorCharacteristics. `at_position` has the sectors of all lights there.
fn buildLightSectors(a: std.mem.Allocator, children: *std.ArrayList(ChildEntry), members: []const s57.Feature, at_position: []const LightSector) !void {
    const own_notes = !sameNotes(members);
    for (members, 0..) |f, n| {
        for (members[0..n]) |before| {
            if (sameRhythm(before, f)) break;
        } else {
            var sc = NodeBuilder{ .a = a };
            try sc.addSimple("lightCharacteristic", lightCharacteristic(f));
            try sc.addSimple("signalGroup", attrTrim(f, s57.ATTR_SIGGRP));
            try sc.addSimple("signalPeriod", attrTrim(f, s57.ATTR_SIGPER));
            for (members[n..]) |m| {
                if (sameRhythm(m, f)) if (try lightSectorNode(a, m, at_position, own_notes)) |node| try sc.addChild("lightSector", node);
            }
            if (sc.children.items.len > 0) try appendChild(a, children, "sectorCharacteristics", sc.build());
        }
    }
}

fn sameRhythm(x: s57.Feature, y: s57.Feature) bool {
    for ([_]u16{ s57.ATTR_LITCHR, s57.ATTR_SIGGRP, s57.ATTR_SIGPER }) |code| {
        if (!std.mem.eql(u8, attrTrim(x, code), attrTrim(y, code))) return false;
    }
    return true;
}

/// True when the objects of a light have the same notes, so that the light has them.
fn sameNotes(members: []const s57.Feature) bool {
    for (members[1..]) |m| for ([_]u16{ s57.ATTR_INFORM, s57.ATTR_NINFOM }) |code| {
        if (!std.mem.eql(u8, attrTrim(m, code), attrTrim(members[0], code))) return false;
    };
    return true;
}

fn lightSectorNode(a: std.mem.Allocator, f: s57.Feature, at_position: []const LightSector, own_notes: bool) !?CNode {
    const sector = lightSector(f);
    if (sector == null and !isDirectional(f)) return null;
    var ls = NodeBuilder{ .a = a };
    // colour / lightVisibility are S-57 list values; addSimple stores the raw value and
    // the host splits it by the catalogue value type (== Go splitValue).
    const colour = attrTrim(f, s57.ATTR_COLOUR);
    // The catalogue lists the colours of a light at the other light classes.
    if (allNumbers(colour)) try ls.addSimple("colour", try filterPermitted(a, "LightAllAround", "colour", colour));
    try ls.addSimple("valueOfNominalRange", attrTrim(f, s57.ATTR_VALNMR));
    try ls.addSimple("lightVisibility", attrTrim(f, s57.ATTR_LITVIS));

    if (sector) |own| {
        var sl = NodeBuilder{ .a = a };
        var one = NodeBuilder{ .a = a };
        try one.addSimple("sectorBearing", attrTrim(f, s57.ATTR_SECTR1));
        var two = NodeBuilder{ .a = a };
        try two.addSimple("sectorBearing", attrTrim(f, s57.ATTR_SECTR2));
        try sl.addChild("sectorLimitOne", one.build());
        try sl.addChild("sectorLimitTwo", two.build());
        try ls.addChild("sectorLimit", sl.build());
        if (arcExtended(own, at_position)) try ls.addSimple("sectorArcExtension", "true");
    } else { // directional
        // The orientation complex is mandatory. A light with no ORIENT has it
        // with no value, and the rule then draws the question mark.
        var dc = NodeBuilder{ .a = a };
        var o = NodeBuilder{ .a = a };
        try o.addSimple("orientationValue", attrTrim(f, s57.ATTR_ORIENT));
        try dc.addChild("orientation", o.build());
        if (isMoire(f)) try dc.addSimple("moireEffect", "true");
        try ls.addChild("directionalCharacter", dc.build());
    }
    if (own_notes) for ([_]struct { u16, []const u8 }{ .{ s57.ATTR_INFORM, "eng" }, .{ s57.ATTR_NINFOM, "und" } }) |note| {
        const text = attrTrim(f, note[0]);
        if (text.len > 0) try ls.addChild("sectorInformation", .{ .simple = try a.dupe(NameVal, &.{ .{ .name = "language", .value = note[1] }, .{ .name = "text", .value = text } }) });
    };
    return ls.build();
}

/// The LIGHTS objects that are one sectored light of S-101 (S-65 §12.8.6.1): they have the
/// same position and the same structure, and only the values of a sector are different.
/// Two lights of one structure with another height, name, or date stay two lights.
const LightGroups = struct {
    /// The objects of a light, by the index of its first object. One object alone is not there.
    members: std.AutoHashMapUnmanaged(usize, []const s57.Feature) = .empty,
    /// The other objects of these lights.
    others: std.AutoHashMapUnmanaged(usize, void) = .empty,

    /// The values that a sector has for itself, and the source, which a light does not have.
    const own_values = [_]u16{
        s57.ATTR_SECTR1, s57.ATTR_SECTR2, s57.ATTR_ORIENT, s57.ATTR_COLOUR, s57.ATTR_VALNMR, s57.ATTR_LITVIS,
        s57.ATTR_LITCHR, s57.ATTR_SIGGRP, s57.ATTR_SIGPER, s57.ATTR_INFORM, s57.ATTR_NINFOM, ATTR_SIGSEQ,
        ATTR_SORDAT,     ATTR_SORIND,
    };

    fn init(a: std.mem.Allocator, cell: *const s57.Cell) !LightGroups {
        var out: LightGroups = .{};
        var structures: std.AutoHashMapUnmanaged(usize, usize) = .empty;
        for (cell.features, 0..) |f, i| for (f.frefs) |ref| {
            if (ref.rind != 2) continue;
            const light = cell.featureIndexByFoid(ref.lnam) orelse continue;
            if (cell.features[light].objl != s57.OBJL_LIGHTS) continue;
            _ = try structures.getOrPutValue(a, light, i);
            // A light can be the structure of the others.
            if (f.objl == s57.OBJL_LIGHTS) _ = try structures.getOrPutValue(a, i, i);
        };
        if (structures.size == 0) return out;

        var groups: std.StringArrayHashMapUnmanaged(std.ArrayList(usize)) = .empty;
        for (cell.features, 0..) |f, i| {
            if (f.objl != s57.OBJL_LIGHTS or isLeftOut(f)) continue;
            const structure = structures.get(i) orelse continue;
            if (!joins(f)) continue;
            const pt = cell.pointGeometry(f) orelse continue;
            const key = try std.fmt.allocPrint(a, "{s}|{d}|{x}", .{ try pointLocKey(a, pt), structure, otherValues(f) });
            const slot = try groups.getOrPutValue(a, key, .empty);
            try slot.value_ptr.append(a, i);
        }
        for (groups.values()) |group| {
            if (group.items.len < 2) continue;
            const members = try a.alloc(s57.Feature, group.items.len);
            for (group.items, members) |i, *m| m.* = cell.features[i];
            try out.members.put(a, group.items[0], members);
            for (group.items[1..]) |i| try out.others.put(a, i, {});
        }
        return out;
    }

    /// True for a sector that a rule can draw. A sector with a limit that is no bearing
    /// stays alone, so its error is not an error of the whole light. A directional light
    /// stays alone too: the rule does not take back the offset of the text before it, so
    /// the symbol of a second direction is away from the light.
    fn joins(f: s57.Feature) bool {
        if (!std.mem.eql(u8, resolveLightClass(f), "LightSectored") or lightSector(f) == null) return false;
        for ([_]u16{ s57.ATTR_SECTR1, s57.ATTR_SECTR2 }) |code| {
            const text = attrTrim(f, code);
            for (text) |ch| if (ch != '.' and !std.ascii.isDigit(ch)) return false;
            const bearing = sectorLimit(f, code) orelse return false;
            if (text.len > 12 or bearing > 360) return false;
        }
        return true;
    }

    /// A number for the values that are not of a sector, in each order.
    fn otherValues(f: s57.Feature) u64 {
        var sum: u64 = 0;
        for (f.attrs) |at| {
            const v = trimValue(at.value);
            if (v.len == 0 or std.mem.indexOfScalar(u16, &own_values, at.code) != null) continue;
            sum +%= std.hash.Wyhash.hash(at.code, v);
        }
        return sum;
    }
};

/// Synthesize the rhythmOfLight complex (lightCharacteristic / signalGroup /
/// signalPeriod) LITDSN02 reads to build a light's characteristic text, from the S-57
/// LITCHR / SIGGRP / SIGPER. Built whenever any of the three is present. Port of
/// complex.go buildRhythmOfLight.
fn buildRhythmOfLight(a: std.mem.Allocator, children: *std.ArrayList(ChildEntry), f: s57.Feature) !void {
    const litchr = lightCharacteristic(f);
    const siggrp = attrTrim(f, s57.ATTR_SIGGRP);
    const sigper = attrTrim(f, s57.ATTR_SIGPER);
    if (litchr.len == 0 and siggrp.len == 0 and sigper.len == 0) return;
    var rol = NodeBuilder{ .a = a };
    try rol.addSimple("lightCharacteristic", litchr);
    try rol.addSimple("signalGroup", siggrp);
    try rol.addSimple("signalPeriod", sigper);
    try appendChild(a, children, "rhythmOfLight", rol.build());
}

/// fixedDateRange from DATSTA/DATEND and periodicDateRange from PERSTA/PEREND, for a
/// class that has the complex attribute. ProcessFixedAndPeriodicDates reads them for the
/// dates of the object, and AddDateDependentSymbol puts SY(CHDATD01) at it. S-57 does not
/// require the two ends, and one end is enough for the symbol, so a range has the ends
/// that the chart gives.
fn buildDateRanges(a: std.mem.Allocator, children: *std.ArrayList(ChildEntry), f: s57.Feature, code: []const u8) !void {
    const ranges = [_]struct { complex: []const u8, start: u16, end: u16 }{
        .{ .complex = "fixedDateRange", .start = s57.ATTR_DATSTA, .end = s57.ATTR_DATEND },
        .{ .complex = "periodicDateRange", .start = s57.ATTR_PERSTA, .end = s57.ATTR_PEREND },
    };
    for (ranges) |r| {
        const start = attrTrim(f, r.start);
        const end = attrTrim(f, r.end);
        if (start.len == 0 and end.len == 0) continue;
        for (catalogue.bindings(code)) |b| {
            if (std.mem.eql(u8, b.ref, r.complex)) break;
        } else continue;
        var range = NodeBuilder{ .a = a };
        try range.addSimple("dateStart", try truncatedDate(a, start));
        try range.addSimple("dateEnd", try truncatedDate(a, end));
        if (range.simple.items.len > 0) try appendChild(a, children, r.complex, range.build());
    }
}

/// A source date in the form of S-101. Here a year alone is a year: "2024" is "2024----".
fn sourceDate(a: std.mem.Allocator, raw: []const u8) ![]const u8 {
    if (raw.len != 4) return truncatedDate(a, raw);
    for (raw) |c| if (!std.ascii.isDigit(c)) return "";
    return std.fmt.allocPrint(a, "{s}----", .{raw});
}

/// An S-57 date in the form of S-101 (S100_TruncatedDate), which has 8 places with a
/// dash for each digit that is not given. S-57 writes a yearly date with 2 dashes for
/// the year: "--0401" is "----0401", and "--04" (the whole month) is "----04--". A text
/// that is no date gives "". So does a year alone ("2027" can also be a month and a day
/// with no dashes).
fn truncatedDate(a: std.mem.Allocator, raw: []const u8) ![]const u8 {
    const digits = std.mem.trim(u8, raw, "- ");
    for (digits) |c| if (!std.ascii.isDigit(c)) return "";
    const yearly = std.mem.startsWith(u8, raw, "--");
    const year: usize = if (yearly) 0 else 4;
    if (digits.len != year + 2 and digits.len != year + 4) return "";
    const month = std.fmt.parseInt(u8, digits[year..][0..2], 10) catch return "";
    if (month < 1 or month > 12) return "";
    if (digits.len == year + 4) {
        const day = std.fmt.parseInt(u8, digits[year + 2 ..][0..2], 10) catch return "";
        if (day < 1 or day > 31) return "";
    }
    const out = try a.alloc(u8, 8);
    @memset(out, '-');
    @memcpy(out[4 - year ..][0..digits.len], digits);
    return out;
}

/// Build the S-101 `information` complex (alias INFORM) that ProcessNauticalInformation
/// reads for the "information available" (VG 90020) / "file available" (VG 90021)
/// indicators — and that pick reports surface. One instance per present source: INFORM
/// and NINFOM -> {language, text}; TXTDSC and NTXTDS -> {language, fileReference} (the
/// external text file). `language` is mandatory on the complex (FC multiplicity [1,1]).
/// S-57 does not record the language of the national attributes, so they get ISO 639-2
/// "und", undetermined, as NOBJNM does. Runs for every feature (any class can carry it).
fn buildInformation(a: std.mem.Allocator, children: *std.ArrayList(ChildEntry), f: s57.Feature) !void {
    const sources = [_]struct { attr: u16, language: []const u8, part: []const u8 }{
        .{ .attr = s57.ATTR_INFORM, .language = "eng", .part = "text" },
        .{ .attr = s57.ATTR_NINFOM, .language = "und", .part = "text" },
        .{ .attr = s57.ATTR_TXTDSC, .language = "eng", .part = "fileReference" },
        .{ .attr = s57.ATTR_NTXTDS, .language = "und", .part = "fileReference" },
    };
    for (sources) |src| {
        const v = attrTrim(f, src.attr);
        if (v.len == 0) continue;
        // The note of a virtual aid repeats its class name for old displays.
        // S-65 §12.14.1.1 does not convert it.
        if (src.attr == s57.ATTR_INFORM and virtualAidType(f) != null) continue;
        const subs = try a.alloc(NameVal, 2);
        subs[0] = .{ .name = "language", .value = src.language };
        subs[1] = .{ .name = src.part, .value = v };
        try appendChild(a, children, "information", .{ .simple = subs });
    }
}

/// Position/depth accuracy a ZOC category asserts, per the ZOC table (S-57 App. A
/// Ch. 2, as amended by Supplement 3): ±(fixed + factor·depth) metres. D (5) and
/// U (6) are unquantified ("worse than ZOC C" / "unassessed") — no row, so no
/// uncertainty is emitted for them. An empty factor means the row has no
/// depth-dependent term (addSimple drops empties).
const ZocAccuracy = struct { hfix: []const u8, hvar: []const u8, vfix: []const u8, vvar: []const u8 };
fn zocAccuracy(catzoc: i64) ?ZocAccuracy {
    return switch (catzoc) {
        1 => .{ .hfix = "5", .hvar = "0.05", .vfix = "0.5", .vvar = "0.01" }, // A1
        2 => .{ .hfix = "20", .hvar = "", .vfix = "1.0", .vvar = "0.02" }, // A2
        3 => .{ .hfix = "50", .hvar = "", .vfix = "1.0", .vvar = "0.02" }, // B
        4 => .{ .hfix = "500", .hvar = "", .vfix = "2.0", .vvar = "0.05" }, // C
        else => null,
    };
}

/// M_QUAL -> Quality of Bathymetric Data (S-65 §2.2.3.1, "one of the most significant
/// changes from S-57 to S-101"): deconstruct CATZOC into its component parts, per the
/// ZOC table each category encodes. categoryOfZoneOfConfidenceInData stays identical
/// to CATZOC — ECDIS portrayal derives from it (the dual-fuel discipline) — and the
/// deconstructed mandatory components ride alongside:
///   - dataAssessment: 1 (assessed) for ZOC A1..D; 3 (unassessed) for U or absent.
///     (2 "assessed (oceanic)" needs a producer decision no converter can make.)
///   - categoryOfTemporalVariation: 5 (unlikely to change), or 6 (unassessed) for U.
///   - fullSeafloorCoverageAchieved + featuresDetected: A1/A2 = full area search with
///     significant features detected and least depths measured (true); B/C/D = not
///     (false — that IS the ZOC row's assertion, not an invention); U/absent = omitted
///     (unassessed; "populated as empty (null)" per the guidance).
///   - zoneOfConfidence[1].horizontal/verticalUncertainty from the ZOC row's accuracy
///     formula; a populated POSACC/SOUACC (a measured accuracy) overrides the row's
///     class bound (§2.2.3.1).
///   - surveyDateRange{dateStart<-SURSTA, dateEnd<-SUREND} when populated (dateEnd is
///     mandatory in S-101 but stays null when SUREND is absent, per the guidance).
/// zoneOfConfidence itself is ALWAYS emitted for this class: the rule draws the
/// NODATA03 "quality unknown" fill from an entry with no category
/// (QualityOfBathymetricData.lua:57, mirroring S-52's bare-M_QUAL lookup line), so
/// omitting the entry when CATZOC is absent rendered nothing at all — a silent miss.
/// An off-list CATZOC (outside 1..6) is treated as absent: the rule would
/// concatenate a nil symbol name and error.
fn buildQualityOfBathymetricData(a: std.mem.Allocator, attrs: *std.ArrayList(NameVal), children: *std.ArrayList(ChildEntry), f: s57.Feature) !void {
    const catzoc_raw = attrTrim(f, s57.ATTR_CATZOC);
    const catzoc = firstListVal(catzoc_raw);
    const assessed = catzoc >= 1 and catzoc <= 5;
    try attrs.append(a, .{ .name = "dataAssessment", .value = if (assessed) "1" else "3" });
    try attrs.append(a, .{ .name = "categoryOfTemporalVariation", .value = if (assessed) "5" else "6" });
    if (assessed) {
        const full = catzoc <= 2; // A1/A2: full area search undertaken
        const fv = if (full) "true" else "false";
        try attrs.append(a, .{ .name = "fullSeafloorCoverageAchieved", .value = fv });
        var fd = NodeBuilder{ .a = a };
        try fd.addSimple("significantFeaturesDetected", fv);
        try fd.addSimple("leastDepthOfDetectedFeaturesMeasured", fv);
        try appendChild(a, children, "featuresDetected", fd.build());
    }

    var zoc = NodeBuilder{ .a = a };
    if (catzoc >= 1 and catzoc <= 6) try zoc.addSimple("categoryOfZoneOfConfidenceInData", catzoc_raw);
    const acc = zocAccuracy(catzoc);
    const posacc = attrTrim(f, s57.ATTR_POSACC);
    if (posacc.len > 0 or acc != null) {
        var h = NodeBuilder{ .a = a };
        if (posacc.len > 0) {
            try h.addSimple("uncertaintyFixed", posacc);
        } else {
            try h.addSimple("uncertaintyFixed", acc.?.hfix);
            try h.addSimple("uncertaintyVariableFactor", acc.?.hvar);
        }
        try zoc.addChild("horizontalPositionUncertainty", h.build());
    }
    const souacc = attrTrim(f, s57.ATTR_SOUACC);
    if (souacc.len > 0 or acc != null) {
        var vu = NodeBuilder{ .a = a };
        if (souacc.len > 0) {
            try vu.addSimple("uncertaintyFixed", souacc);
        } else {
            try vu.addSimple("uncertaintyFixed", acc.?.vfix);
            try vu.addSimple("uncertaintyVariableFactor", acc.?.vvar);
        }
        try zoc.addChild("verticalUncertainty", vu.build());
    }
    try appendChild(a, children, "zoneOfConfidence", zoc.build());

    try buildSurveyDateRange(a, children, f);
}

/// surveyDateRange{dateStart<-SURSTA, dateEnd<-SUREND} for the quality meta classes
/// (dateEnd is mandatory in S-101 for both Quality of Bathymetric Data and Quality of
/// Survey, but stays null when SUREND is absent, per the conversion guidance).
fn buildSurveyDateRange(a: std.mem.Allocator, children: *std.ArrayList(ChildEntry), f: s57.Feature) !void {
    const sursta = attrTrim(f, s57.ATTR_SURSTA);
    const surend = attrTrim(f, s57.ATTR_SUREND);
    if (sursta.len > 0 or surend.len > 0) {
        var sdr = NodeBuilder{ .a = a };
        try sdr.addSimple("dateStart", sursta);
        try sdr.addSimple("dateEnd", surend);
        try appendChild(a, children, "surveyDateRange", sdr.build());
    }
}

/// The distinct non-English featureName languages a chart states, in the order
/// they first appear. An S-57 cell yields at most `und`, because the adapter
/// tags NOBJNM that way and S-57 records no language for it. A native S-101
/// dataset yields its real ISO 639-2 codes.
pub fn languages(a: std.mem.Allocator, adapted: []const Adapted) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    for (adapted) |ad| {
        const names = ad.root.childList("featureName") orelse continue;
        for (names) |n| {
            const lang = n.simpleValue("language") orelse continue;
            if (n.simpleValue("name") == null) continue;
            if (std.mem.eql(u8, lang, "eng")) continue;
            var seen = false;
            for (out.items) |h| {
                if (std.mem.eql(u8, h, lang)) seen = true;
            }
            if (seen) continue;
            try out.append(a, lang);
        }
    }
    return out.items;
}

/// The language for the rules, so that the names of a chart show in the language
/// `pref` of the mariner. S-57 does not say the language of a national name, and
/// `adaptCell` marks it `und`. So `und` answers for each language that the chart
/// does not state, and "eng" answers when the chart has neither. A list of
/// languages, such as "nld,eng,und", stays as it is: the rules take the first
/// one that has a name.
pub fn chartLanguage(a: std.mem.Allocator, adapted: []const Adapted, pref: []const u8) ![:0]const u8 {
    if (pref.len == 0 or std.mem.eql(u8, pref, "eng")) return "eng";
    return languageFor(a, try languages(a, adapted), pref);
}

/// As `chartLanguage`, for a chart whose languages are known.
pub fn languageFor(a: std.mem.Allocator, available: []const []const u8, pref: []const u8) ![:0]const u8 {
    if (pref.len == 0 or std.mem.eql(u8, pref, "eng")) return "eng";
    if (std.mem.indexOfScalar(u8, pref, ',') != null) return a.dupeSentinel(u8, pref, 0);
    var und = false;
    for (available) |l| {
        if (std.mem.eql(u8, l, pref)) return a.dupeSentinel(u8, l, 0);
        if (std.mem.eql(u8, l, "und")) und = true;
    }
    return if (und) "und" else "eng";
}

/// The zones that lie under a caution area with the note "In dispute" (in_dispute.zig).
const Disputes = struct {
    /// The feature index of each such zone, and a point in it.
    zones: std.AutoHashMapUnmanaged(usize, s57.LonLat) = .empty,

    fn init(a: std.mem.Allocator, cell: *const s57.Cell) !Disputes {
        var out = Disputes{};
        for (cell.features) |mark| {
            if (!in_dispute.isMark(mark)) continue;
            const rings = try cell.areaGeometryParts(a, mark);
            for (cell.features, 0..) |f, i| {
                if (!in_dispute.isZone(f)) continue;
                const at = representativePoint(a, cell, f) orelse continue;
                if (s57.pointInRingsEvenOdd(at.lon(), at.lat(), rings)) try out.zones.put(a, i, at);
            }
        }
        return out;
    }

    fn has(self: Disputes, feature: usize) bool {
        return self.zones.contains(feature);
    }

    /// A caution area over no zone stays: its note is all that says it.
    fn marksZone(self: Disputes, a: std.mem.Allocator, cell: *const s57.Cell, mark: s57.Feature) !bool {
        if (self.zones.count() == 0) return false;
        const rings = try cell.areaGeometryParts(a, mark);
        var it = self.zones.valueIterator();
        while (it.next()) |at| if (s57.pointInRingsEvenOdd(at.lon(), at.lat(), rings)) return true;
        return false;
    }
};

/// Adapt all mappable features of a cell. Allocates into `a` (use an arena). A
/// native S-101 chart has its records already, and gives those.
pub fn adaptCell(a: std.mem.Allocator, cell: *const s57.Cell) ![]Adapted {
    if (cell.native_adapted) |p| return @as(*const []Adapted, @ptrCast(@alignCast(p))).*;
    var out = std.ArrayList(Adapted).empty;
    // The charted water: DEPARE, DRGARE, and UNSARE. An unsurveyed area has no depth.
    const depth_index = try DepthIndex.init(a, try buildAreaIndex(a, cell, &.{ 42, 46, OBJL_UNSARE }));
    // Land areas, for the inTheWater test: a structure is "in the water" when its
    // representative point is over the water AND over no LNDARE (S-65 §4.8.15).
    const land_index = try DepthIndex.init(a, try buildAreaIndex(a, cell, &.{s57.OBJL_LNDARE}));
    // TOPMAR features (built from the FULL feature set) fold into co-located
    // buoys/beacons below; the standalone features are then skipped.
    var topmark_index = try buildTopmarkIndex(a, cell);
    const topmark_parents: std.StringHashMap(std.ArrayList(u64)) = if (topmark_index.count() == 0) .init(a) else try buildTopmarkParents(a, cell);
    const sector_index = try buildSectorIndex(a, cell);
    const light_groups = try LightGroups.init(a, cell);
    const disputes = try Disputes.init(a, cell);
    for (cell.features, 0..) |f, i| {
        // SOUNDG (objl 129) is emitted directly as a multipoint by scene
        // (bypassing portrayal), so don't portray it — it would just error on the
        // multipoint primitive the rule path doesn't model.
        if (f.objl == 129) continue;
        if (isLeftOut(f) or light_groups.others.contains(i)) continue;
        if (in_dispute.isMark(f) and try disputes.marksZone(a, cell, f)) continue;
        // S-57 object class -> S-101 feature class, including the attribute-dependent
        // aliases (LIGHTS, MORFAC, ADMARE, TSELNE/TSEZNE) and the meta classes (M_*);
        // an unmapped class is skipped.
        const code = if (f.objl == s57.OBJL_TOPMAR) code: {
            // A buoy or a beacon at the position has it as its topmark complex (below).
            // On a light vessel, a pile, or anything else it is a mark of its own: S-65
            // §12.6 names the first two, and no mark may go with no word about it. The
            // same holds when it has dates, and each buoy there has other ones.
            const pt = cell.pointGeometry(f) orelse continue;
            const dates = datesOf(f);
            const has_buoy = if (topmark_parents.get(try pointLocKey(a, pt))) |marks| for (marks.items) |d| {
                if (datesFit(dates, d)) break true;
            } else false else false;
            if (has_buoy) continue;
            break :code "Daymark";
        } else if (f.objl == OBJL_PIPSOL and f.prim == 1 and onLand(cell, f, &land_index))
            "Landmark"
        else
            resolveClass(f) orelse continue;
        // A depth discontinuity is a line only: the boundary of its area.
        const prim = if (std.mem.eql(u8, code, "DepthDiscontinuity")) "Curve" else primitiveName(f.prim);
        if (prim.len == 0) continue;
        // S-65 Annex B §10.1.1: surface is NOT an allowable geometric primitive for
        // Recommended Track, so "RECTRC of geometric primitive area will not be converted
        // across to S-101" (the producer should have re-encoded it as FAIRWY/TWRTPT/DWRTPT
        // or a line RECTRC). Converting it anyway routes to the Curve-only RecommendedTrack
        // rule and paints QUESMRK1, so skip it here — it is simply not carried into S-101.
        if (f.prim == 3 and std.mem.eql(u8, code, "RecommendedTrack")) continue;
        if (f.prim == 1 and isOneOf(code, &no_point_classes)) continue;
        var attrs = std.ArrayList(NameVal).empty;
        var children = std.ArrayList(ChildEntry).empty;
        var name: []const u8 = "";
        var nat_name: []const u8 = "";
        // M_QUAL deconstructs (S-65 §2.2.3.1): five S-57 attributes feed the proper
        // S-101 complexes below instead of the generic name-for-name loop. M_SREL ->
        // Quality of Survey shares the surveyDateRange piece (§2.2.3.2).
        const qobd = std.mem.eql(u8, code, "QualityOfBathymetricData");
        const qos = std.mem.eql(u8, code, "QualityOfSurvey");
        for (f.attrs) |at| {
            // A present-but-blank S-57 attribute (e.g. an unknown VALSOU, all
            // spaces) means "absent": serving "" would make the framework build a
            // malformed ScaledDecimal{Value=nil} for a 'real' attr (tonumber("")
            // == nil), which crashes the danger depth comparison. Skip it, and
            // serve the trimmed value so numeric strings parse cleanly.
            const v = trimValue(at.value);
            if (v.len == 0) continue;
            // First match, matching s57.Feature.attr, which scene.zig reads to
            // build the label twin. S-57 types both as single valued, and
            // mergeNatf does not dedupe within one NATF field, so a cell
            // repeating either code would otherwise give the model one value
            // and the surface another.
            if (at.code == s57.ATTR_OBJNAM and name.len == 0) name = v; // OBJNAM -> featureName
            if (at.code == s57.ATTR_NOBJNM and nat_name.len == 0) nat_name = v; // NOBJNM -> featureName
            // Consumed by buildQualityOfBathymetricData: forwarding them flat would be
            // model-noise (SOUACC aliases the *complex* verticalUncertainty itself,
            // SURSTA/SUREND the bare dateStart/dateEnd, CATZOC the bare category).
            if (qobd) switch (at.code) {
                s57.ATTR_CATZOC, s57.ATTR_POSACC, s57.ATTR_SOUACC, s57.ATTR_SURSTA, s57.ATTR_SUREND => continue,
                else => {},
            };
            // Quality of Survey likewise consumes SURSTA/SUREND into its mandatory
            // surveyDateRange complex (S-65 §2.2.3.2) instead of flat dateStart/dateEnd.
            if (qos) switch (at.code) {
                s57.ATTR_SURSTA, s57.ATTR_SUREND => continue,
                else => {},
            };
            // INFORM/TXTDSC feed the `information` COMPLEX (buildInformation below);
            // forwarding them flat would mis-model a complex as a simple attr the
            // framework then ignores (isComplex("information")).
            switch (at.code) {
                s57.ATTR_INFORM, s57.ATTR_TXTDSC => continue,
                // The dates feed their complexes (buildDateRanges below).
                s57.ATTR_DATSTA, s57.ATTR_DATEND, s57.ATTR_PERSTA, s57.ATTR_PEREND => continue,
                // NOBJNM feeds the featureName complex below, like OBJNAM.
                s57.ATTR_NOBJNM => continue,
                // CATDIS is a category, and S-101 has a boolean (below).
                s57.ATTR_CATDIS => if (f.objl == s57.OBJL_DISMAR) continue,
                // A date below, in the form of S-101.
                ATTR_SORDAT => continue,
                // In minutes. The complex below has the degrees.
                s57.ATTR_VALLMA => continue,
                else => {},
            }
            if (catalogue.resolveAttrByCode(at.code)) |aname| {
                // S-65 Annex B §E: some attributes "will not convert" for this S-57
                // object (S-101 prohibits them for the class) — drop the whole
                // attribute so the adapted model never carries a value the class
                // rejects. Precedes the value-level filters below.
                if (isDroppedAttr(f.objl, at.code)) continue;
                // A Wreck has a depth or a category, and not the two (S-65 §6.2.1). With
                // the category "distributed remains" the drawing has no depth and is no
                // isolated danger, however little water there is.
                if (at.code == s57.ATTR_CATWRK and f.attrFloat(s57.ATTR_VALSOU) != null) continue;
                // The class has its own category, built below.
                if (at.code == s57.ATTR_CATPRA and std.mem.eql(u8, code, "OffshoreProductionArea")) continue;
                // S-65 Annex B value-level conversion: some raw S-57 values are
                // invalid in S-101 and must be dropped or remapped before the rule
                // reads them. First the global value remaps (TECSOU/QUASOU), then the
                // per-class permitted-value restriction. "" => every value dropped, so
                // omit the attribute.
                const tv = try s65RemapValue(a, f.objl, at.code, v);
                // The kind of a bridge is of the bridge, also when the object is a span.
                const class = if (at.code == s57.ATTR_CATBRG) "Bridge" else code;
                const pv = try filterPermitted(a, class, aname, tv);
                if (pv.len > 0) try attrs.append(a, .{ .name = aname, .value = pv });
            }
        }

        // featureName from OBJNAM and NOBJNM. language + nameUsage are mandatory:
        // the framework's GetFeatureName requires nameUsage (and matches language
        // against contextParameters.PreferredLanguage); without them
        // PortrayFeatureName emits no text (mirrors Go complex.go:90-92).
        //
        // OBJNAM takes nameUsage 1, the entry GetFeatureName falls back to when no
        // language matches. S-57 does not record which language NOBJNM is written
        // in, so it takes ISO 639-2 "und", undetermined. A cell carrying only
        // NOBJNM gives it nameUsage 1, which is what makes that name render at all.
        // Only one entry may hold nameUsage 1.
        if (name.len > 0) {
            const subs = try a.alloc(NameVal, 3);
            subs[0] = .{ .name = "name", .value = name };
            subs[1] = .{ .name = "language", .value = "eng" };
            subs[2] = .{ .name = "nameUsage", .value = "1" };
            try appendChild(a, &children, "featureName", .{ .simple = subs });
        }
        if (nat_name.len > 0) {
            const subs = try a.alloc(NameVal, 3);
            subs[0] = .{ .name = "name", .value = nat_name };
            subs[1] = .{ .name = "language", .value = "und" };
            subs[2] = .{ .name = "nameUsage", .value = if (name.len > 0) "2" else "1" };
            try appendChild(a, &children, "featureName", .{ .simple = subs });
        }
        // M_QUAL -> Quality of Bathymetric Data: deconstruct CATZOC into the
        // mandatory S-101 components + POSACC/SOUACC/SURSTA/SUREND (S-65 §2.2.3.1).
        if (qobd) try buildQualityOfBathymetricData(a, &attrs, &children, f);
        // M_SREL -> Quality of Survey: the mandatory surveyDateRange from SURSTA/
        // SUREND (§2.2.3.2). SURATH/SURTYP flow the generic loop (FC aliases).
        if (qos) try buildSurveyDateRange(a, &children, f);
        // orientation / clearance complexes from their S-57 simple attrs, so the
        // route + bridge rules (NavigationLine, RecommendedTrack, SpanOpening) can
        // index feature.<complex>.<value> instead of erroring on a nil complex.
        for (complex_from_simple) |m| {
            // Gate binds horizontalClearanceOpen, not …Fixed (handled just below), so
            // don't wrap its HORCLR into the class-invalid Fixed complex.
            if (m.code == s57.ATTR_HORCLR and std.mem.eql(u8, code, "Gate")) continue;
            // S-65 Annex B §E also drops these source attrs for some classes (e.g.
            // RDOSTA drops ORIENT), so don't synthesize their complex either.
            if (isDroppedAttr(f.objl, m.code)) continue;
            const raw = f.attr(m.code) orelse continue;
            const v = trimValue(raw);
            if (v.len == 0) continue;
            const vertical = std.mem.eql(u8, m.sub, "verticalClearanceValue");
            const across = std.mem.eql(u8, m.sub, "horizontalClearanceValue");
            const node = if (vertical)
                try clearance(a, m.sub, v, "", attrTrim(f, ATTR_VERACC))
            else
                try clearance(a, m.sub, v, if (across and !isDroppedAttr(f.objl, ATTR_HORACC)) attrTrim(f, ATTR_HORACC) else "", "");
            // GATCON has VERCLR and no VERCOP. Gate has verticalClearanceOpen
            // only, so the height is of the open passage, as HORCLR is below. A chart
            // that has both all the same gives one height, that of VERCLR.
            if (m.code == s57.ATTR_VERCOP and std.mem.eql(u8, code, "Gate") and attrTrim(f, s57.ATTR_VERCLR).len > 0) continue;
            const open_gate = m.code == s57.ATTR_VERCLR and std.mem.eql(u8, code, "Gate");
            try appendChild(a, &children, if (open_gate) "verticalClearanceOpen" else m.complex, node);
        }
        // Gate's HORCLR is a movable gate's clearance-when-open: its S-101 FeatureCatalogue
        // binding permits horizontalClearanceOpen only (Canal/DockArea/Span… bind …Fixed,
        // covered above). S-57 has a single HORCLR — no fixed/open split — so this is a
        // class-keyed route, not a value split. Without it the framework drops the
        // class-invalid Fixed complex and the "H.clr op" label never draws.
        if (std.mem.eql(u8, code, "Gate")) {
            const hc = attrTrim(f, s57.ATTR_HORCLR);
            if (hc.len > 0) {
                try appendChild(a, &children, "horizontalClearanceOpen", try clearance(a, "horizontalClearanceValue", hc, attrTrim(f, ATTR_HORACC), ""));
            }
        }
        // The accuracy of a depth, and of a height that is no clearance (S-65 §2.2.3.4 and
        // §2.2.4.3). ofClass drops it for a class that has none.
        if (!qobd and !isDroppedAttr(f.objl, s57.ATTR_SOUACC)) {
            const depth = attrTrim(f, s57.ATTR_SOUACC);
            const v = if (depth.len > 0 or std.mem.eql(u8, code, "Gate")) depth else attrTrim(f, ATTR_VERACC);
            if (amount(v)) |n| try appendChild(a, &children, "verticalUncertainty", .{ .simple = try a.dupe(NameVal, &.{.{ .name = "uncertaintyFixed", .value = n }}) });
        }
        // TidalStreamFloodEbb reads the maximum of the speed with no test that there is
        // a speed. An empty one gives the arrow with no text.
        if (std.mem.eql(u8, code, "TidalStreamFloodEbb") and attrTrim(f, s57.ATTR_CURVEL).len == 0)
            try appendChild(a, &children, "speed", .{});
        // The span rules index feature.verticalClearanceFixed / …Closed
        // unconditionally, so guarantee that the complex exists: empty when the
        // bridge has no such clearance, and the rule reads a nil value instead of
        // crashing on a nil complex.
        const span_fixed = std.mem.eql(u8, code, "SpanFixed");
        const span_opening = std.mem.eql(u8, code, "SpanOpening");
        if (span_fixed and attrTrim(f, s57.ATTR_VERCLR).len == 0)
            try appendChild(a, &children, "verticalClearanceFixed", .{});
        // The height of an open span has no limit when the object has no VERCOP. A
        // VERCOP with no value is an unknown height, which is never unlimited.
        // S-65 §4.8.10.
        if (span_opening) {
            const given = attrTrim(f, s57.ATTR_VERCOP).len > 0;
            const unknown = std.mem.indexOfScalar(u16, f.unknown, s57.ATTR_VERCOP) != null;
            // A VERCOP of blanks is no height either, but the object has it.
            const present = f.attr(s57.ATTR_VERCOP) != null or unknown;
            const unlimited: NameVal = .{ .name = "verticalClearanceUnlimited", .value = if (present) "false" else "true" };
            if (given) {
                for (children.items) |*c| if (std.mem.eql(u8, c.code, "verticalClearanceOpen")) {
                    const simple = try std.mem.concat(a, NameVal, &.{ c.nodes[0].simple, &.{unlimited} });
                    c.nodes = try a.dupe(CNode, &.{.{ .simple = simple, .children = c.nodes[0].children }});
                };
            } else {
                try appendChild(a, &children, "verticalClearanceOpen", .{ .simple = try a.dupe(NameVal, &.{unlimited}) });
            }
        }
        if (span_opening and attrTrim(f, s57.ATTR_VERCCL).len == 0)
            try appendChild(a, &children, "verticalClearanceClosed", .{});

        // SeabedArea reads feature.surfaceCharacteristics[i].natureOfSurface; split
        // the S-57 NATSUR list into per-value complex instances (off-list values drop).
        if (std.mem.eql(u8, code, "SeabedArea")) try buildSurfaceCharacteristics(a, &children, f);

        // Dolphin reads feature.categoryOfDolphin to pick the deviation (2) vs
        // mooring symbol. S-101 categoryOfDolphin shares CATMOR's 1=mooring /
        // 2=deviation coding and the class only exists for CATMOR in {1,2}
        // (resolveMooringClass), so forward the value directly — no S-57 alias
        // maps to categoryOfDolphin, so it is synthesized here rather than sourced.
        if (std.mem.eql(u8, code, "Dolphin")) {
            const cm = attrTrim(f, s57.ATTR_CATMOR);
            if (cm.len > 0) try attrs.append(a, .{ .name = "categoryOfDolphin", .value = cm });
        }

        // Two kinds of MORFAC are a category of another class (S-65 §4.6.7.1). A chain
        // is a junction cable (9), which draws as a cable in the category Other. S-52
        // draws it in the category Standard, as the rule draws a mooring cable (6). The
        // owner decided for S-65.
        if (f.objl == s57.OBJL_MORFAC) {
            if (std.mem.eql(u8, code, "ShorelineConstruction")) try attrs.append(a, .{ .name = "categoryOfShorelineConstruction", .value = "23" });
            if (std.mem.eql(u8, code, "CableSubmarine")) try attrs.append(a, .{ .name = "categoryOfCable", .value = "9" });
        }
        // Mangroves are an obstruction of the category 23, partly submerged at high water
        // (S-65 §4.7.11).
        if (f.objl == OBJL_VEGATN and std.mem.eql(u8, code, "Obstruction")) {
            try attrs.append(a, .{ .name = "categoryOfObstruction", .value = "23" });
            if (!hasValue(attrs.items, "waterLevelEffect")) try attrs.append(a, .{ .name = "waterLevelEffect", .value = "1" });
        }
        // The shape of a mooring buoy is mandatory in S-101. Without one it is a sphere
        // (S-65 §4.6.5 and §4.6.7.1).
        if (std.mem.eql(u8, code, "MooringBuoy")) {
            if (!hasValue(attrs.items, "buoyShape")) try attrs.append(a, .{ .name = "buoyShape", .value = "3" });
            if (f.objl == OBJL_SMCFAC) try attrs.append(a, .{ .name = "visitorsMooring", .value = "true" });
        }

        // CATPRA is the alias of two S-101 attributes with their own lists. The
        // generic loop gives categoryOfProductionArea, which only an area on land
        // has. At sea, 9 (wind farm) is 1 and 8 (tank farm) is 4. The other values
        // of CATPRA are for land and have no value at sea.
        if (std.mem.eql(u8, code, "OffshoreProductionArea")) {
            const category: ?[]const u8 = switch (firstListVal(attrTrim(f, s57.ATTR_CATPRA))) {
                9 => "1",
                8 => "4",
                else => null,
            };
            if (category) |c| try attrs.append(a, .{ .name = "categoryOfOffshoreProductionArea", .value = c });
            if (f.objl == OBJL_RESARE) try attrs.append(a, .{ .name = "categoryOfOffshoreProductionArea", .value = "5" });
        }

        // A volcano has no value of CATOBS, only a note (S-65 §6.2.2). The rule permits it
        // for a point only, so a line and an area stay an obstruction, with its danger.
        if (f.prim == 1 and std.mem.eql(u8, code, "Obstruction") and hasNote(f, "Active submarine volcano")) {
            for (attrs.items) |*at| {
                if (!std.mem.eql(u8, at.name, "categoryOfObstruction")) continue;
                at.value = "21";
                break;
            } else try attrs.append(a, .{ .name = "categoryOfObstruction", .value = "21" });
        }

        // A category that the chart gives stays: it can be that of a foul area.
        for (note_categories) |n| {
            if (!std.mem.eql(u8, code, n.class) or !hasNote(f, n.note)) continue;
            if (n.wins) try setValue(a, &attrs, n.attr, n.value) else if (!hasValue(attrs.items, n.attr))
                try attrs.append(a, .{ .name = n.attr, .value = n.value });
        }
        // The draught of a ship that may use the place (S-65 §4.6.6 and §10).
        if (catalogue.classHasAttr(code, "maximumPermittedDraught")) {
            if (noteValue(f, "Maximum draught permitted = ", " metres")) |v| if (amount(v)) |n|
                try attrs.append(a, .{ .name = "maximumPermittedDraught", .value = n });
        }
        // One landmark can stand for some of them, which the note counts (S-65 §4.8.15).
        if (std.mem.eql(u8, code, "Landmark")) if (countOfLandmarks(f)) |n|
            try attrs.append(a, .{ .name = "numberOfFeatures", .value = n });

        if (std.mem.eql(u8, code, "AnchorageArea") or std.mem.eql(u8, code, "AnchorBerth")) {
            if (anchorageHours(f)) |h| try attrs.append(a, .{ .name = "maximumAnchorageTime", .value = h });
        }
        // S-101 permits a reported anchorage for a point only.
        if (f.objl == s57.OBJL_ACHARE and f.prim == 1 and hasNote(f, "Reported anchorage") and !hasValue(attrs.items, "categoryOfAnchorage"))
            try attrs.append(a, .{ .name = "categoryOfAnchorage", .value = "15" });
        if (speedLimit(f)) |s| if (catalogue.classHasAttr(code, "vesselSpeedLimit"))
            try appendChild(a, &children, "vesselSpeedLimit", .{ .simple = try a.dupe(NameVal, &.{ .{ .name = "speedLimit", .value = s.value }, .{ .name = "speedUnits", .value = s.units } }) });

        // An anchorage for explosives is a category of the cargo (S-65 §9.2.1).
        if ((f.objl == s57.OBJL_ACHARE or f.objl == s57.OBJL_ACHBRT) and !std.mem.eql(u8, code, "MooringArea") and
            hasListVal(attrTrim(f, s57.ATTR_CATACH), 4))
            try attrs.append(a, .{ .name = "categoryOfCargo", .value = "7" });

        // The source date of a dredged area is the date of its depth (S-65 §5.5).
        if (std.mem.eql(u8, code, "DredgedArea")) {
            const date = try sourceDate(a, attrTrim(f, ATTR_SORDAT));
            if (date.len > 0) try attrs.append(a, .{ .name = "dredgedDate", .value = date });
        }
        // Where S-101 has a date of a report or of a sweep, SORDAT is that date (S-65 §2.2.5.1).
        for ([_][]const u8{ "reportedDate", "sweptDate" }) |attr| {
            if (!catalogue.classHasAttr(code, attr)) continue;
            const date = try sourceDate(a, attrTrim(f, ATTR_SORDAT));
            if (date.len > 0) try attrs.append(a, .{ .name = attr, .value = date });
        }

        if (virtualAidType(f)) |t| try attrs.append(a, .{ .name = "virtualAISAidToNavigationType", .value = t });

        // MooringArea from CATACH 8 is the category "small craft" of S-101.
        if (std.mem.eql(u8, code, "MooringArea"))
            try attrs.append(a, .{ .name = "categoryOfMooringArea", .value = "1" });

        // distanceMarkVisible (S-65 §4.4): CATDIS 1 is a distance mark that is not
        // physically installed, and so is a mark with no CATDIS. Each other value
        // is a mark that a mariner can see.
        if (f.objl == s57.OBJL_DISMAR) {
            const cd = firstListVal(attrTrim(f, s57.ATTR_CATDIS));
            try attrs.append(a, .{ .name = "distanceMarkVisible", .value = if (cd > 1) "true" else "false" });
            for (distance_units) |u| if (noteValue(f, "Waterway distance = ", u.word)) |v| if (amount(v)) |n|
                try appendChild(a, &children, "measuredDistanceValue", .{ .simple = try a.dupe(NameVal, &.{ .{ .name = "waterwayDistance", .value = n }, .{ .name = "distanceUnitOfMeasurement", .value = u.value } }) });
        }
        // The length of a measured distance along a line (S-65 §10.1.1), a whole number.
        if (std.mem.eql(u8, code, "NavigationLine")) if (noteValue(f, "Measured distance = ", " metres")) |v| {
            if (std.fmt.parseInt(u32, v, 10)) |_| try attrs.append(a, .{ .name = "measuredDistance", .value = v }) else |_| {}
        };
        // The height of a light on a vessel or a buoy, above the water (S-65 §12.8.1).
        if (std.mem.eql(u8, code, "LightAllAround") or std.mem.eql(u8, code, "LightFogDetector")) {
            if (noteValue(f, "Height of light ", " metres")) |v| if (amount(v)) |n| if (!hasValue(attrs.items, "verticalLength"))
                try attrs.append(a, .{ .name = "verticalLength", .value = n });
        }

        if (std.mem.eql(u8, code, "Coastline")) {
            const kind = attrTrim(f, ATTR_CATCOA);
            for (shore_materials) |m| if (std.mem.eql(u8, m.catcoa, kind))
                try attrs.append(a, .{ .name = "natureOfSurface", .value = m.surface });
        }

        // Bridge.lua branches on feature.openingBridge to add the opening-bridge symbol
        // (BRIDGE01). It has no S-57 alias (a producer boolean), so derive it from
        // CATBRG (S-65 §4.8.10). A bridge with an opening span is an opening bridge.
        // (categoryOfOpeningBridge, which aliases CATBRG, flows through the generic
        // loop + filterPermitted [3,4,5,7] for a valid model, but no rule reads it.)
        if (std.mem.eql(u8, code, "Bridge") or span_fixed or span_opening) {
            try attrs.append(a, .{ .name = "openingBridge", .value = if (span_opening or isOpeningBridge(f)) "true" else "false" });
            const kind = attrTrim(f, s57.ATTR_CATBRG);
            for (bridge_kinds) |k| {
                if (hasListVal(kind, k.catbrg) and !hasValue(attrs.items, k.attr)) try attrs.append(a, .{ .name = k.attr, .value = k.value });
            }
            // An opening pontoon bridge or footbridge with no kind counts as a swing bridge.
            if (hasListVal(kind, 2) and (hasListVal(kind, 6) or hasListVal(kind, 9)) and !hasValue(attrs.items, "categoryOfOpeningBridge"))
                try attrs.append(a, .{ .name = "categoryOfOpeningBridge", .value = "3" });
        }

        // CTRPNT -> Landmark reads feature.categoryOfLandmark to pick its symbol. That
        // attribute aliases CATLMK (not CATCTR), so the generic attribute loop never
        // sources it for a control point; synthesize it from CATCTR per S-65 §4.3:
        // 1 (triangulation point) -> 22 (triangulation mark), 5 (boundary mark) -> 23
        // (boundary mark). Other CATCTR values have no S-101 landmark category and stay
        // absent (Landmark.lua's generic POSGEN01 default). Gated on CTRPNT so a native
        // LNDMRK's CATLMK-sourced categoryOfLandmark is untouched.
        if (f.objl == s57.OBJL_CTRPNT) {
            const mapped: ?[]const u8 = switch (firstListVal(attrTrim(f, s57.ATTR_CATCTR))) {
                1 => "22",
                5 => "23",
                else => null,
            };
            if (mapped) |m| try attrs.append(a, .{ .name = "categoryOfLandmark", .value = m });
        }
        // A point bridge and a point dam are landmarks of these categories (S-65
        // §4.8.10 and §4.8.5). The rule draws the mark of a landmark with no symbol.
        if (std.mem.eql(u8, code, "Landmark")) {
            if (f.objl == s57.OBJL_BRIDGE) try attrs.append(a, .{ .name = "categoryOfLandmark", .value = "26" });
            if (f.objl == s57.OBJL_DAMCON) try attrs.append(a, .{ .name = "categoryOfLandmark", .value = "27" });
            const made = f.objl == s57.OBJL_CTRPNT or f.objl == s57.OBJL_DAMCON;
            if (made and !hasValue(attrs.items, "visualProminence"))
                try attrs.append(a, .{ .name = "visualProminence", .value = "2" });
        }
        // A post of a mooring is a pile of that category (S-65 §4.6.7.1).
        if (f.objl == s57.OBJL_MORFAC and std.mem.eql(u8, code, "Pile") and hasListVal(attrTrim(f, s57.ATTR_CATMOR), 5))
            try attrs.append(a, .{ .name = "categoryOfPile", .value = "8" });

        // LocalMagneticAnomaly writes valueOfLocalMagneticAnomaly[1].magneticAnomalyValue
        // beside its symbol. S-57 has no direction (east or west) for it, so
        // referenceDirection stays absent and the rule writes the bare "(N°)". A
        // value that is unknown is there with no value: the rule then writes "Local
        // Magnetic Anomaly", and it stops when the attribute is absent.
        if (std.mem.eql(u8, code, "LocalMagneticAnomaly")) {
            const subs = try a.alloc(NameVal, 1);
            subs[0] = .{ .name = "magneticAnomalyValue", .value = try anomalyDegrees(a, attrTrim(f, s57.ATTR_VALLMA)) };
            try appendChild(a, &children, "valueOfLocalMagneticAnomaly", .{ .simple = subs });
        }

        if (disputes.has(i)) try attrs.append(a, .{ .name = "inDispute", .value = "true" });

        // inTheWater (S-65 §4.8.15): a structure over a depth area, a dredged area, or
        // an unsurveyed area, and over no land area, is a navigational hazard, not a
        // land feature. S-57 has no source for it, so derive it from the water/land
        // indices. Emit true only when confidently in the water; otherwise leave the
        // attribute absent (the rule's land-plane default). Never emit false: a false
        // value would still be a positive assertion the ENC did not make.
        if (readsInTheWater(code)) {
            if (representativePoint(a, cell, f)) |pt| {
                if (depth_index.containsPoint(pt.lon(), pt.lat()) and !land_index.containsPoint(pt.lon(), pt.lat()))
                    try attrs.append(a, .{ .name = "inTheWater", .value = "true" });
            }
        }

        // TOPMAR folding: a co-located TOPMAR's shape/colour -> the parent's
        // S-101 `topmark` complex (read by the TOPMAR02 CSP, which picks the
        // topmark symbol from topmarkDaymarkShape). Mirrors s101/complex.go.
        if (isTopmarkParent(f) and !std.mem.eql(u8, code, "InstallationBuoy")) {
            if (cell.pointGeometry(f)) |pt| {
                const key = try pointLocKey(a, pt);
                if (topmarkFor(if (topmark_index.get(key)) |t| t.items else &.{}, datesOf(f))) |tm| {
                    var subs = std.ArrayList(NameVal).empty;
                    // Without a shape, the rule draws the mark of an unknown topmark.
                    if (tm.shape.len > 0) try subs.append(a, .{ .name = "topmarkDaymarkShape", .value = tm.shape });
                    if (tm.colour.len > 0) try subs.append(a, .{ .name = "colour", .value = tm.colour });
                    var words = std.ArrayList(ChildEntry).empty;
                    // The note of a topmark is about its shape (S-65 §12.6).
                    if (tm.note.len > 0)
                        try appendChild(a, &words, "shapeInformation", .{ .simple = try a.dupe(NameVal, &.{ .{ .name = "language", .value = "eng" }, .{ .name = "text", .value = tm.note } }) });
                    try appendChild(a, &children, "topmark", .{ .simple = subs.items, .children = words.items });
                }
            }
        }

        // LIGHTS sector tree + rhythm of light: the LightSectored rule reads the
        // nested sectorCharacteristics (sectored/directional lights); LITDSN02 reads
        // rhythmOfLight for every light's characteristic text. Synthesized from the
        // S-57 LIGHTS simple attributes (port of complex.go buildLightSectors /
        // buildRhythmOfLight). Gated on the S-57 LIGHTS object class (OBJL 75).
        // information complex (INFORM/TXTDSC) — nautical-info indicators + pick text.
        const light: []const s57.Feature = light_groups.members.get(i) orelse &.{f};
        if (sameNotes(light)) try buildInformation(a, &children, f);
        try buildDateRanges(a, &children, f, code);

        if (f.objl == s57.OBJL_LIGHTS) {
            const at_position: []const LightSector = if (cell.pointGeometry(f)) |pt|
                if (sector_index.get(try pointLocKey(a, pt))) |l| l.items else &.{}
            else
                &.{};
            try buildLightSectors(a, &children, light, at_position);
            try buildRhythmOfLight(a, &children, f);
            // majorLight: LightAllAround draws the range ring (ArcByRadius 0,0,26,0,360 —
            // a full circle stroked black + the light colour) ONLY when feature.majorLight
            // is set. It has no S-57 source; the FC calls it a compiler cartographic hint
            // ("a cartographic attribute to aid the compiler ... not ... a formal
            // classification method for lights"), so the S-57->S-101 conversion derives it:
            // a light of nominal range >= 10 M is a major light (the paper-chart cutoff).
            // LightAllAround itself re-excludes aero (CATLIT 5) and Morse (LITCHR 12) lights
            // (notAeroLight / notMorseCodeLight), so only the range test is supplied here.
            const valnmr = std.fmt.parseFloat(f64, attrTrim(f, s57.ATTR_VALNMR)) catch -1.0;
            if (valnmr >= 10.0) try attrs.append(a, .{ .name = "majorLight", .value = "true" });
        }

        // Derived depth attributes of a danger: defaultClearanceDepth ALWAYS (else the
        // rule errors on a nil depth) and surroundingDepth ONLY when the danger lies on
        // a depth area (its absence keeps UDWHAZ05's conservative "unknown surrounding
        // => dangerous" branch). The rules read VALSOU before defaultClearanceDepth.
        //
        // The danger can lie on more than one depth area. Its own depth then comes from
        // the shoalest one (S-101 DCEG 30.1). The deepest one is surroundingDepth (30.4):
        // one area from the safety contour on makes it a danger in safe water (S-52
        // PresLib 13.2.19), for each safety contour that the mariner sets.
        if (isDangerCode(code)) {
            const depths = try depth_index.below(a, cell, f);
            if (depths.deepest) |d| try attrs.append(a, .{ .name = "surroundingDepth", .value = try fmtFloat(a, d) });
            try attrs.append(a, .{ .name = "defaultClearanceDepth", .value = try fmtFloat(a, defaultClearanceDepth(code, f, depths.shoalest)) });
        }

        // Low-accuracy geometry (QUAPOS): the value of the node of a point, else the
        // aggregate of the edges. Expose it as the
        // S-101 qualityOfHorizontalMeasurement, remapped per S-65 §2.2.3 (the raw
        // S-57 QUAPOS enumerate is not a valid S-101 value — s65RemapQuapos drops
        // 1/2/10 and makes 4 of the others). The approximate-position dashed
        // line style is applied separately in the instruction-translation layer,
        // which reads the raw aggregate directly (scene cell.featureQuapos), so it
        // is unaffected by this remap. The per-class permitted list still applies.
        const quapos = if (f.prim == 1) cell.pointQuapos(f) else cell.featureQuapos(f);
        if (s65RemapQuapos(quapos)) |m| {
            const qv = try std.fmt.allocPrint(a, "{d}", .{m});
            const pv = try filterPermitted(a, code, "qualityOfHorizontalMeasurement", qv);
            if (pv.len > 0) try attrs.append(a, .{ .name = "qualityOfHorizontalMeasurement", .value = pv });
        }

        // Point geometry for `#P` spatial resolution: a point feature's node, with
        // z = VALSOU (a sounding/danger depth) when present. The framework needs a
        // real Point from HostGetSpatial or it recurses (see Adapted.points).
        var points: []const [3]f64 = &.{};
        if (f.prim == 1) {
            if (cell.pointGeometry(f)) |pg| {
                const z = f.attrFloat(s57.ATTR_VALSOU) orelse 0;
                const arr = try a.alloc([3]f64, 1);
                arr[0] = .{ pg.lon(), pg.lat(), z };
                points = arr;
            }
        }

        // The Bridge feature of a span goes first, so that the span, which has the
        // clearances, is the class of the feature for a reader of one class.
        // An aid that sends an AIS signal also is an aid of the AIS (S-65 §12.14.1). The aid
        // itself comes after it, because the last entry is the one that a relation means.
        if (f.prim == 1 and f.objl != s57.OBJL_LIGHTS and f.objl != s57.OBJL_TOPMAR and f.objl != OBJL_NEWOBJ and hasNote(f, ais_note))
            try out.append(a, .{ .feature_index = i, .code = "PhysicalAISAidToNavigation", .primitive = prim, .points = points });
        const bridge: ?CNode = if (span_fixed or span_opening) try bridgeOf(a, attrs.items, children.items) else null;
        if (bridge) |root| if (needsBridgeAndSpan(f, code))
            try out.append(a, .{ .feature_index = i, .code = "Bridge", .primitive = prim, .root = root, .points = points });

        try out.append(a, .{ .feature_index = i, .code = code, .primitive = prim, .root = try ofClass(a, code, attrs.items, children.items), .bridge = bridge, .points = points });
    }
    return out.items;
}

test "adapt a depth area" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const attrs = [_]s57.Attr{
        .{ .code = s57.ATTR_DRVAL1, .value = "5" },
        .{ .code = s57.ATTR_DRVAL2, .value = "10" },
        .{ .code = 999, .value = "x" }, // unmapped -> dropped
    };
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 42, .attrs = &attrs },
        .{ .rcnm = 100, .rcid = 2, .prim = 1, .objl = 9999 }, // unmapped class -> dropped
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 1), adapted.len);
    try std.testing.expectEqualStrings("DepthArea", adapted[0].code);
    try std.testing.expectEqualStrings("Surface", adapted[0].primitive);
    try std.testing.expectEqual(@as(usize, 2), adapted[0].root.simple.len);
    try std.testing.expectEqualStrings("depthRangeMinimumValue", adapted[0].root.simple[0].name);
    try std.testing.expectEqualStrings("5", adapted[0].root.simple[0].value);
    // resolve("") returns the root itself; depthRangeMinimumValue reads back.
    try std.testing.expectEqualStrings("5", adapted[0].root.resolve("").?.simpleValue("depthRangeMinimumValue").?);
}

test "a feature keeps only what its class has, with one value where S-101 has one" {
    try catalogue.warmUp();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const plants = try ofClass(a, "Vegetation", &.{ .{ .name = "categoryOfVegetation", .value = "16,13" }, .{ .name = "colour", .value = "4" } }, &.{});
    try std.testing.expectEqual(1, plants.simple.len);
    try std.testing.expectEqualStrings("16", plants.simple[0].value);
    // A value that is no number is as absent. A list keeps its other parts, but a mark
    // with one lost colour has no colours, because the others are another mark.
    const buoy = try ofClass(a, "LateralBuoy", &.{ .{ .name = "buoyShape", .value = "x" }, .{ .name = "status", .value = "8,x,18" }, .{ .name = "colour", .value = "3,x,1" }, .{ .name = "colourPattern", .value = "1,,2" } }, &.{});
    try std.testing.expectEqual(1, buoy.simple.len);
    try std.testing.expectEqualStrings("8,18", buoy.simple[0].value);
    try std.testing.expectEqualStrings("", try filterPermitted(a, "LateralBuoy", "colour", "3,99,1"));
    try std.testing.expectEqualStrings("3,1", try filterPermitted(a, "LateralBuoy", "colour", "3,1"));
    // A light has no black in S-101, and S-57 has black.
    try std.testing.expectEqualStrings("1", try filterPermitted(a, "LightAllAround", "colour", "1,2"));
    try std.testing.expectEqualStrings("", try filterPermitted(a, "LightAllAround", "colour", "1,99"));
    try std.testing.expectEqual(0, (try ofClass(a, "LateralBuoy", &.{.{ .name = "topmarkDaymarkShape", .value = "1" }}, &.{})).simple.len);
    const good = try ofClass(a, "LateralBuoy", &.{.{ .name = "colour", .value = "3, 1" }}, &.{});
    try std.testing.expectEqualStrings("3,1", good.simple[0].value);
    // The rule of a tidal stream reads the angle on the feature.
    const stream = try ofClass(a, "TidalStreamFloodEbb", &.{.{ .name = "orientationValue", .value = "90" }}, &.{});
    try std.testing.expectEqualStrings("90", stream.simple[0].value);
    // Two accuracies of S-57 have the name of one complex attribute.
    const gate = try ofClass(a, "Gate", &.{ .{ .name = "verticalUncertainty", .value = "0.5" }, .{ .name = "verticalUncertainty", .value = "1" }, .{ .name = "status", .value = "1,2" }, .{ .name = "status", .value = "3" } }, &.{});
    try std.testing.expectEqual(1, gate.simple.len);
    try std.testing.expectEqualStrings("1,2", gate.simple[0].value);
    // An opening bridge has a closed and an open height, and no fixed one.
    const span = try ofClass(a, "SpanOpening", &.{}, &.{
        .{ .code = "verticalClearanceClosed", .nodes = &.{.{}} },
        .{ .code = "verticalClearanceFixed", .nodes = &.{.{}} },
        .{ .code = "verticalClearanceOpen", .nodes = &.{.{}} },
    });
    try std.testing.expectEqual(2, span.children.len);
    try std.testing.expectEqualStrings("verticalClearanceOpen", span.children[1].code);
}

test "Gap E: isDroppedAttr matches the S-65 §E per-object drop-list" {
    // On the list -> dropped (S-57 object / attribute numeric codes; see DROP_ATTRS).
    try std.testing.expect(isDroppedAttr(42, 125)); // DEPARE / QUASOU
    try std.testing.expect(isDroppedAttr(134, 125)); // SWPARE / QUASOU
    try std.testing.expect(isDroppedAttr(134, 144)); // SWPARE / SOUACC
    try std.testing.expect(isDroppedAttr(134, 156)); // SWPARE / TECSOU
    try std.testing.expect(isDroppedAttr(22, 87)); // CBLSUB / DRVAL1
    try std.testing.expect(isDroppedAttr(22, 88)); // CBLSUB / DRVAL2
    try std.testing.expect(isDroppedAttr(105, 117)); // RDOSTA / ORIENT
    try std.testing.expect(isDroppedAttr(86, 112)); // OBSTRN / NATCON
    // Off the list -> kept.
    try std.testing.expect(!isDroppedAttr(42, 87)); // DEPARE / DRVAL1 (kept: depth range)
    try std.testing.expect(!isDroppedAttr(134, 87)); // SWPARE / DRVAL1 (not on the list)
    try std.testing.expect(!isDroppedAttr(86, 156)); // OBSTRN / TECSOU (OBSTRN drops NATCON/NATQUA only)
    try std.testing.expect(!isDroppedAttr(9999, 125)); // unknown object -> no acronym -> kept
    try std.testing.expect(!isDroppedAttr(42, 9999)); // unknown attribute -> no acronym -> kept
}

test "Gap E: DepthArea drops QUASOU but keeps DRVAL1 through the adapter" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // DEPARE carrying DRVAL1 (kept -> depthRangeMinimumValue) and QUASOU (S-65 §E:
    // dropped for DEPARE). QUASOU=1 is a valid value with no per-class permitted
    // restriction (permitted[DepthArea][qualityOfVerticalMeasurement] is absent), so
    // absent the §E drop it WOULD be forwarded — this pins the drop, not filterPermitted.
    const attrs = [_]s57.Attr{
        .{ .code = s57.ATTR_DRVAL1, .value = "5" },
        .{ .code = s57.ATTR_QUASOU, .value = "1" },
    };
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 42, .attrs = &attrs }, // DEPARE
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 1), adapted.len);
    const root = &adapted[0].root;
    try std.testing.expectEqualStrings("5", root.simpleValue("depthRangeMinimumValue").?);
    try std.testing.expect(root.simpleValue("qualityOfVerticalMeasurement") == null);
}

test "Gap E: SWPARE (HighConfidenceDepthArea) drops QUASOU/SOUACC/TECSOU, keeps DRVAL1" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // SWPARE: S-65 §E drops QUASOU, SOUACC, TECSOU. Non-remapped/permitted values
    // (QUASOU=1 not the =5 drop; TECSOU=4 not a prohibited value) so the §E drop is
    // what removes them. DRVAL1 stays as the least-depth control.
    const attrs = [_]s57.Attr{
        .{ .code = s57.ATTR_DRVAL1, .value = "7" },
        .{ .code = s57.ATTR_QUASOU, .value = "1" },
        .{ .code = 144, .value = "0.5" }, // SOUACC -> verticalUncertainty
        .{ .code = s57.ATTR_TECSOU, .value = "4" },
    };
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 134, .attrs = &attrs }, // SWPARE
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 1), adapted.len);
    try std.testing.expectEqualStrings("HighConfidenceDepthArea", adapted[0].code);
    const root = &adapted[0].root;
    try std.testing.expectEqualStrings("7", root.simpleValue("depthRangeMinimumValue").?);
    try std.testing.expect(root.simpleValue("qualityOfVerticalMeasurement") == null);
    try std.testing.expect(root.simpleValue("verticalUncertainty") == null);
    try std.testing.expect(root.simpleValue("techniqueOfVerticalMeasurement") == null);
}

test "Gap B: point DAMCON re-models to Landmark; line/area DAMCON stays Dam" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Dam.lua has no Point branch (errors on Point), so S-65 §4.8.15 routes a point
    // dam to Landmark; a line/area dam stays Dam (which handles Curve/Surface).
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = s57.OBJL_DAMCON }, // point -> Landmark
        .{ .rcnm = 100, .rcid = 2, .prim = 2, .objl = s57.OBJL_DAMCON }, // line  -> Dam
        .{ .rcnm = 100, .rcid = 3, .prim = 3, .objl = s57.OBJL_DAMCON }, // area  -> Dam
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 3), adapted.len);
    try std.testing.expectEqualStrings("Landmark", adapted[0].code); // point
    try std.testing.expectEqualStrings("Point", adapted[0].primitive);
    try std.testing.expectEqualStrings("Dam", adapted[1].code); // line
    try std.testing.expectEqualStrings("Dam", adapted[2].code); // area
}

test "TS_FEB (objl 160) resolves to TidalStreamFloodEbb with synthesized attrs" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // objl 160 = TS_FEB (tidal stream flood/ebb): was missing from s57codes.json's
    // object map, so it resolved to null and rendered as the QUESMRK1 unknown mark.
    // With the code added it routes to TidalStreamFloodEbb, whose rule reads
    // categoryOfTidalStream (CAT_TS), orientationValue (ORIENT), speed.speedMaximum
    // (CURVEL) — all synthesized by the adapter.
    const attrs = [_]s57.Attr{
        .{ .code = 188, .value = "1" }, // CAT_TS -> categoryOfTidalStream (1 = flood)
        .{ .code = s57.ATTR_ORIENT, .value = "195" }, // ORIENT -> orientationValue
        .{ .code = s57.ATTR_CURVEL, .value = "1.5" }, // CURVEL -> speed.speedMaximum
    };
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 160, .attrs = &attrs },
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 1), adapted.len);
    try std.testing.expectEqualStrings("TidalStreamFloodEbb", adapted[0].code);
    const root = &adapted[0].root;
    try std.testing.expectEqualStrings("1", root.simpleValue("categoryOfTidalStream").?);
    try std.testing.expectEqualStrings("195", root.simpleValue("orientationValue").?);
    // speed complex from CURVEL: feature.speed.speedMaximum
    try std.testing.expectEqualStrings("1.5", root.resolve("speed:1").?.simpleValue("speedMaximum").?);
}

test "S-65 10.1.1: area RECTRC is not converted; line RECTRC becomes RecommendedTrack" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // RECTRC (objl 109) is L,A in S-57 but Curve-only in S-101. S-65 Annex B 10.1.1: a surface
    // (area) RECTRC "will not be converted across to S-101" — the producer should have re-encoded
    // it (FAIRWY/TWRTPT/DWRTPT or a line RECTRC). So the adapter DROPS the area one rather than
    // routing it to the Curve-only rule (which would paint QUESMRK1); the line one converts.
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 109 }, // area RECTRC -> dropped
        .{ .rcnm = 100, .rcid = 2, .prim = 2, .objl = 109 }, // line RECTRC -> RecommendedTrack
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 1), adapted.len); // only the line RECTRC survives
    try std.testing.expectEqualStrings("RecommendedTrack", adapted[0].code);
    try std.testing.expectEqualStrings("Curve", adapted[0].primitive);
    try std.testing.expectEqual(@as(usize, 1), adapted[0].feature_index); // = feats[1], the line one
}

test "TOPMAR folds into co-located buoy as the topmark complex" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const node_ref = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }};
    const topmar_attrs = [_]s57.Attr{.{ .code = s57.ATTR_TOPSHP, .value = "2" }};
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 10, .prim = 1, .objl = 17, .refs = &node_ref }, // BOYLAT
        .{ .rcnm = 100, .rcid = 11, .prim = 1, .objl = s57.OBJL_TOPMAR, .refs = &node_ref, .attrs = &topmar_attrs },
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();
    try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(-76.5, 39.0));

    const adapted = try adaptCell(a, &cell);
    // The standalone TOPMAR is dropped; only the buoy is adapted.
    try std.testing.expectEqual(@as(usize, 1), adapted.len);
    // The topmark complex resolves through the tree: feature.topmark[1].topmarkDaymarkShape.
    const root = &adapted[0].root;
    try std.testing.expectEqual(@as(usize, 1), root.childCount("topmark"));
    const tm = root.resolve("topmark:1").?;
    try std.testing.expectEqualStrings("2", tm.simpleValue("topmarkDaymarkShape").?);
}

test "a topmark goes to the buoy with its dates" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const node_ref = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }};
    const Of = struct {
        fn f(id: u32, objl: u16, attrs: []const s57.Attr) s57.Feature {
            return .{ .rcnm = 100, .rcid = id, .prim = 1, .objl = objl, .refs = &node_ref, .attrs = attrs };
        }
    };
    const summer = [_]s57.Attr{ .{ .code = s57.ATTR_PERSTA, .value = "--0401" }, .{ .code = s57.ATTR_PEREND, .value = "--1031" } };
    const winter = [_]s57.Attr{ .{ .code = s57.ATTR_PERSTA, .value = "--1101" }, .{ .code = s57.ATTR_PEREND, .value = "--0331" } };
    const spring = [_]s57.Attr{.{ .code = s57.ATTR_PERSTA, .value = "--0301" }};
    const Shp = struct {
        fn of(comptime v: []const u8) [1]s57.Attr {
            return .{.{ .code = s57.ATTR_TOPSHP, .value = v }};
        }
    };
    const TOP = s57.OBJL_TOPMAR;
    // The features, and what each object of the chart has then: the shape of its
    // topmark, "-" for a buoy with none, or "D" for a topmark that is drawn by itself.
    const cases = [_]struct { feats: []const s57.Feature, want: []const []const u8 }{
        // Each its own, in both orders.
        .{ .feats = &.{ Of.f(1, 17, &summer), Of.f(2, 17, &winter), Of.f(3, TOP, &(Shp.of("1") ++ summer)), Of.f(4, TOP, &(Shp.of("2") ++ winter)) }, .want = &.{ "1", "2" } },
        .{ .feats = &.{ Of.f(4, TOP, &(Shp.of("2") ++ winter)), Of.f(3, TOP, &(Shp.of("1") ++ summer)), Of.f(1, 17, &summer), Of.f(2, 17, &winter) }, .want = &.{ "1", "2" } },
        // Only the buoy of the summer has a topmark.
        .{ .feats = &.{ Of.f(1, 17, &summer), Of.f(2, 17, &winter), Of.f(3, TOP, &(Shp.of("1") ++ summer)) }, .want = &.{ "1", "-" } },
        // One without dates is of each buoy, and one with the dates of the buoy goes first.
        .{ .feats = &.{ Of.f(1, 17, &summer), Of.f(2, 17, &winter), Of.f(3, TOP, &Shp.of("1")) }, .want = &.{ "1", "1" } },
        .{ .feats = &.{ Of.f(1, 17, &summer), Of.f(2, 17, &winter), Of.f(3, TOP, &(Shp.of("1") ++ summer)), Of.f(4, TOP, &Shp.of("2")) }, .want = &.{ "1", "2" } },
        // A buoy without dates has a topmark with dates.
        .{ .feats = &.{ Of.f(1, 17, &.{}), Of.f(3, TOP, &(Shp.of("1") ++ summer)) }, .want = &.{"1"} },
        // A topmark of other dates than each buoy is drawn by itself.
        .{ .feats = &.{ Of.f(1, 17, &summer), Of.f(2, 17, &winter), Of.f(3, TOP, &(Shp.of("1") ++ spring)) }, .want = &.{ "-", "-", "D" } },
    };
    for (cases) |c| {
        var cell = s57.Cell{
            .params = .{},
            .vectors = &.{},
            .features = c.feats,
            .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
            .edges = std.AutoHashMap(u32, usize).init(a),
            .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
            .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
        };
        defer cell.arena.deinit();
        try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(-76.5, 39.0));
        const adapted = try adaptCell(a, &cell);
        try std.testing.expectEqual(c.want.len, adapted.len);
        for (adapted, c.want) |o, want| {
            const got = if (std.mem.eql(u8, o.code, "Daymark")) "D" else if (o.root.resolve("topmark:1")) |t| t.simpleValue("topmarkDaymarkShape").? else "-";
            try std.testing.expectEqualStrings(want, got);
        }
        // A tap says the same: which buoy has the topmark.
        for (c.feats) |t| if (t.objl == TOP and c.want.len == 3) for (c.feats) |f| try std.testing.expect(!isTopmarkOf(&cell, t, f));
    }
}

test "CURVEL synthesizes the speed complex (speed.speedMaximum)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const node_ref = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }};
    const cur_attrs = [_]s57.Attr{.{ .code = s57.ATTR_CURVEL, .value = "2.5" }};
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 36, .refs = &node_ref, .attrs = &cur_attrs }, // CURENT
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();
    try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(-76.5, 39.0));

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 1), adapted.len);
    try std.testing.expectEqualStrings("CurrentNonGravitational", adapted[0].code);
    // feature.speed[1].speedMaximum resolves to the raw CURVEL value.
    const root = &adapted[0].root;
    try std.testing.expectEqual(@as(usize, 1), root.childCount("speed"));
    try std.testing.expectEqualStrings("2.5", root.resolve("speed:1").?.simpleValue("speedMaximum").?);
}

test "NATSUR splits into surfaceCharacteristics instances, off-list values drop" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // NATSUR "4,10,9": 4 (sand) and 9 (rock) are S-101-allowable; 10 (marsh) is not.
    const attrs = [_]s57.Attr{.{ .code = s57.ATTR_NATSUR, .value = "4,10,9" }};
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 121, .attrs = &attrs }, // SBDARE surface
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 1), adapted.len);
    try std.testing.expectEqualStrings("SeabedArea", adapted[0].code);
    const root = &adapted[0].root;
    // 10 dropped -> exactly two instances, order preserved (4 then 9).
    try std.testing.expectEqual(@as(usize, 2), root.childCount("surfaceCharacteristics"));
    try std.testing.expectEqualStrings("4", root.resolve("surfaceCharacteristics:1").?.simpleValue("natureOfSurface").?);
    try std.testing.expectEqualStrings("9", root.resolve("surfaceCharacteristics:2").?.simpleValue("natureOfSurface").?);
}

test "MORFAC CATMOR=2 routes to Dolphin carrying categoryOfDolphin=2" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const node_ref = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }};
    const attrs = [_]s57.Attr{.{ .code = s57.ATTR_CATMOR, .value = "2" }}; // deviation dolphin
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = s57.OBJL_MORFAC, .refs = &node_ref, .attrs = &attrs },
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();
    try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(-76.5, 39.0));

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 1), adapted.len);
    try std.testing.expectEqualStrings("Dolphin", adapted[0].code);
    try std.testing.expectEqualStrings("2", adapted[0].root.resolve("").?.simpleValue("categoryOfDolphin").?);
}

test "the minutes of VALLMA are degrees in valueOfLocalMagneticAnomaly" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const node_ref = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }};
    const attrs = [_]s57.Attr{.{ .code = s57.ATTR_VALLMA, .value = "100" }};
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 78, .refs = &node_ref, .attrs = &attrs }, // LOCMAG
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();
    try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(-76.5, 39.0));

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 1), adapted.len);
    try std.testing.expectEqualStrings("LocalMagneticAnomaly", adapted[0].code);
    const root = &adapted[0].root;
    try std.testing.expectEqual(@as(usize, 1), root.childCount("valueOfLocalMagneticAnomaly"));
    try std.testing.expectEqualStrings("1.6667", root.resolve("valueOfLocalMagneticAnomaly:1").?.simpleValue("magneticAnomalyValue").?);
    // The minutes are not in the model under the name of the degrees.
    try std.testing.expectEqual(@as(?[]const u8, null), root.simpleValue("magneticAnomalyValue"));
}

test "a virtual AIS aid has the type of its class name, and not its note" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { name: []const u8, drawing: []const u8 = "", type: ?[]const u8, virtual: bool = true }{
        .{ .name = "Virtual AtoN, North Cardinal", .type = "1" },
        .{ .name = "Virtual AtoN, East Cardinal", .type = "2" },
        .{ .name = "Virtual AtoN, South Cardinal", .type = "3" },
        .{ .name = "Virtual AtoN, West Cardinal", .type = "4" },
        .{ .name = "Virtual AtoN, Port Lateral", .drawing = "SY(BRTHNO01);SY(BOYLAT24)", .type = "5" },
        .{ .name = "Virtual AtoN, Starboard Lateral", .drawing = "SY(BRTHNO01);SY(BOYLAT13)", .type = "6" },
        .{ .name = "Virtual AtoN, Port Lateral", .drawing = "SY(BRTHNO01);SY(BOYLAT23)", .type = "7" },
        .{ .name = "Virtual AtoN, Starboard Lateral", .drawing = "SY(BRTHNO01);SY(BOYLAT14)", .type = "8" },
        .{ .name = "Virtual AtoN, Port Lateral", .type = null },
        .{ .name = "Virtual AtoN, Starboard Lateral", .drawing = "SY(BRTHNO01)", .type = null },
        .{ .name = "Virtual AtoN, Isolated Danger", .type = "9" },
        .{ .name = "Virtual AtoN, Safe Water", .type = "10" },
        .{ .name = "Virtual AtoN, Special Purpose", .type = "11" },
        .{ .name = "Virtual AtoN, Wreck Marking", .type = "12" },
        .{ .name = " virtual aton,WRECK MARKING ", .type = "12" },
        .{ .name = "Virtual AtoN, Lighthouse", .type = null },
        .{ .name = "North Cardinal", .drawing = "SY(BRTHNO01);TX('V-AIS',3,2,2,'15110',2,0,CHMGD,11)", .type = null },
        .{ .name = "North Cardinal", .type = null, .virtual = false },
        .{ .name = "", .type = null, .virtual = false },
        .{ .name = "Wave buoy", .drawing = "SY(BOYSPP11)", .type = null, .virtual = false },
    };
    const node_ref = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }};
    for (cases) |c| {
        const attrs = [_]s57.Attr{ .{ .code = ATTR_CLSNAM, .value = c.name }, .{ .code = ATTR_SYMINS, .value = c.drawing }, .{ .code = s57.ATTR_INFORM, .value = "A note" } };
        const feats = [_]s57.Feature{.{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = OBJL_NEWOBJ, .refs = &node_ref, .attrs = &attrs }};
        var cell = s57.Cell{
            .params = .{},
            .vectors = &.{},
            .features = &feats,
            .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
            .edges = std.AutoHashMap(u32, usize).init(a),
            .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
            .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
        };
        defer cell.arena.deinit();
        try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(-76.5, 39.0));
        const adapted = try adaptCell(a, &cell);
        try std.testing.expectEqual(@as(usize, if (c.virtual) 1 else 0), adapted.len);
        if (!c.virtual) continue;
        try std.testing.expectEqualStrings("VirtualAISAidToNavigation", adapted[0].code);
        const got = adapted[0].root.simpleValue("virtualAISAidToNavigationType");
        if (c.type) |want| try std.testing.expectEqualStrings(want, got orelse return error.NoType) else try std.testing.expectEqual(null, got);
        try std.testing.expectEqual(@as(usize, if (c.type == null) 1 else 0), adapted[0].root.childCount("information"));
    }
}

test "CTRPNT routes to Landmark with categoryOfLandmark synthesized from CATCTR (S-65 §4.3)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const node_ref = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }};
    // CATCTR=1 (triangulation point) -> categoryOfLandmark 22; CATCTR=3 (fixed point)
    // does not convert. Two co-located control points.
    const attrs_a = [_]s57.Attr{.{ .code = s57.ATTR_CATCTR, .value = "1" }};
    const attrs_b = [_]s57.Attr{.{ .code = s57.ATTR_CATCTR, .value = "3" }};
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = s57.OBJL_CTRPNT, .refs = &node_ref, .attrs = &attrs_a },
        .{ .rcnm = 100, .rcid = 2, .prim = 1, .objl = s57.OBJL_CTRPNT, .refs = &node_ref, .attrs = &attrs_b },
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();
    try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(-76.5, 39.0));

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 1), adapted.len);
    try std.testing.expectEqualStrings("Landmark", adapted[0].code);
    try std.testing.expectEqualStrings("22", adapted[0].root.resolve("").?.simpleValue("categoryOfLandmark").?);
}

test "Gate has its clearances as open ones, and one height" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const node_ref = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }};
    // S-57 has no VERCOP for GATCON. A chart that has it all the same keeps one height.
    const both = [_]s57.Attr{ .{ .code = s57.ATTR_HORCLR, .value = "12.5" }, .{ .code = s57.ATTR_VERCOP, .value = "20" }, .{ .code = s57.ATTR_VERCLR, .value = "8" } };
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 61, .refs = &node_ref, .attrs = &both }, // GATCON -> Gate
        .{ .rcnm = 100, .rcid = 2, .prim = 1, .objl = 61, .refs = &node_ref, .attrs = both[0..2] },
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();
    try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(-76.5, 39.0));

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 2), adapted.len);
    try std.testing.expectEqualStrings("Gate", adapted[0].code);
    for (adapted, [_][]const u8{ "8", "20" }) |gate, height| {
        try std.testing.expectEqual(1, gate.root.childCount("verticalClearanceOpen"));
        try std.testing.expectEqualStrings(height, gate.root.resolve("verticalClearanceOpen:1").?.simpleValue("verticalClearanceValue").?);
    }
    const root = &adapted[0].root;
    // HORCLR -> horizontalClearanceOpen[1].horizontalClearanceValue (the bound attr)…
    try std.testing.expectEqual(@as(usize, 1), root.childCount("horizontalClearanceOpen"));
    try std.testing.expectEqualStrings("12.5", root.resolve("horizontalClearanceOpen:1").?.simpleValue("horizontalClearanceValue").?);
    // …and NOT the class-invalid horizontalClearanceFixed.
    try std.testing.expectEqual(@as(usize, 0), root.childCount("horizontalClearanceFixed"));
}

test "BRIDGE re-models: line -> Bridge (openingBridge from CATBRG), point -> Landmark" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const node_ref = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }};
    const opening = [_]s57.Attr{.{ .code = s57.ATTR_CATBRG, .value = "2" }}; // opening
    const fixed = [_]s57.Attr{.{ .code = s57.ATTR_CATBRG, .value = "1" }}; // fixed
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 2, .objl = s57.OBJL_BRIDGE, .attrs = &opening }, // line, opening
        .{ .rcnm = 100, .rcid = 2, .prim = 2, .objl = s57.OBJL_BRIDGE, .attrs = &fixed }, // line, fixed
        .{ .rcnm = 100, .rcid = 3, .prim = 1, .objl = s57.OBJL_BRIDGE, .refs = &node_ref }, // point
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();
    try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(-76.5, 39.0));

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 3), adapted.len);
    // CATBRG=2 (opening), no clearance: Bridge with openingBridge=true (drives the BRIDGE01 symbol).
    try std.testing.expectEqualStrings("Bridge", adapted[0].code);
    try std.testing.expectEqualStrings("true", adapted[0].root.resolve("").?.simpleValue("openingBridge").?);
    // CATBRG=1 (fixed): Bridge with openingBridge=false (drawn as a plain fixed bridge).
    try std.testing.expectEqualStrings("Bridge", adapted[1].code);
    try std.testing.expectEqualStrings("false", adapted[1].root.resolve("").?.simpleValue("openingBridge").?);
    // Point bridge -> Landmark (Bridge.lua has no Point branch; S-65 §4.8.15).
    try std.testing.expectEqualStrings("Landmark", adapted[2].code);
}

test "LIGHTS: majorLight synthesized from VALNMR >= 10 M (drives the LightAllAround range ring)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const node_ref = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }};
    // white all-around light, nominal range 15 M (>= 10) -> majorLight
    const major = [_]s57.Attr{
        .{ .code = s57.ATTR_COLOUR, .value = "1" },
        .{ .code = s57.ATTR_LITCHR, .value = "2" },
        .{ .code = s57.ATTR_VALNMR, .value = "15" },
    };
    // same but range 5 M (< 10) -> no majorLight
    const minor = [_]s57.Attr{
        .{ .code = s57.ATTR_COLOUR, .value = "1" },
        .{ .code = s57.ATTR_LITCHR, .value = "2" },
        .{ .code = s57.ATTR_VALNMR, .value = "5" },
    };
    // absent VALNMR -> no majorLight (e.g. a co-located reduced-intensity standby)
    const norange = [_]s57.Attr{
        .{ .code = s57.ATTR_COLOUR, .value = "1" },
        .{ .code = s57.ATTR_LITCHR, .value = "2" },
    };
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 75, .attrs = &major, .refs = &node_ref },
        .{ .rcnm = 100, .rcid = 2, .prim = 1, .objl = 75, .attrs = &minor, .refs = &node_ref },
        .{ .rcnm = 100, .rcid = 3, .prim = 1, .objl = 75, .attrs = &norange, .refs = &node_ref },
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();
    try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(-74.0, 40.5));

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 3), adapted.len);
    // VALNMR 15 -> LightAllAround carrying majorLight=true (the yellow range ring)
    try std.testing.expectEqualStrings("LightAllAround", adapted[0].code);
    try std.testing.expectEqualStrings("true", adapted[0].root.resolve("").?.simpleValue("majorLight").?);
    // VALNMR 5 -> below the cutoff, no majorLight
    try std.testing.expectEqual(@as(?[]const u8, null), adapted[1].root.resolve("").?.simpleValue("majorLight"));
    // no VALNMR -> no majorLight
    try std.testing.expectEqual(@as(?[]const u8, null), adapted[2].root.resolve("").?.simpleValue("majorLight"));
}

test "s65RemapValue: TECSOU/QUASOU S-65 value conversion" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Non-remapped code passes through untouched.
    try std.testing.expectEqualStrings("5", try s65RemapValue(a, 0, s57.ATTR_VALSOU, "5"));
    // TECSOU: 6->18, 7->15, 14->17, list order preserved, in-list values kept.
    try std.testing.expectEqualStrings("3,18", try s65RemapValue(a, 0, s57.ATTR_TECSOU, "3,6"));
    try std.testing.expectEqualStrings("17", try s65RemapValue(a, 0, s57.ATTR_TECSOU, "14"));
    try std.testing.expectEqualStrings("3,15,17", try s65RemapValue(a, 0, s57.ATTR_TECSOU, "3,7,14"));
    // QUASOU: 5 dropped, others kept.
    try std.testing.expectEqualStrings("", try s65RemapValue(a, 0, s57.ATTR_QUASOU, "5"));
    try std.testing.expectEqualStrings("6", try s65RemapValue(a, 0, s57.ATTR_QUASOU, "6"));
}

test "s65RemapQuapos: S-65 §2.2.3 QUAPOS -> qualityOfHorizontalMeasurement map" {
    // 3 to 9 and 11 -> 4 (approximate); 1/2/10 (+ 0 absent) drop.
    for ([_]i32{ 3, 4, 5, 6, 7, 8, 9, 11 }) |q| try std.testing.expectEqual(@as(?i64, 4), s65RemapQuapos(q));
    for ([_]i32{ 0, 1, 2, 10 }) |q| try std.testing.expectEqual(@as(?i64, null), s65RemapQuapos(q));
}

test "low-accuracy QUAPOS remaps to qualityOfHorizontalMeasurement=4 through the adapter" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // One drawn VE edge carrying QUAPOS=3 (inadequately surveyed) -> featureQuapos
    // returns 3 -> S-65 remaps to qualityOfHorizontalMeasurement "4".
    const vectors = try a.alloc(s57.VectorRecord, 1);
    vectors[0] = .{ .rcnm = s57.RCNM_VE, .rcid = 10, .points = &.{}, .soundings = &.{}, .quapos = 3 };
    var edges = std.AutoHashMap(u32, usize).init(a);
    try edges.put(10, 0);

    const refs = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = 10 }, .ornt = 1 }};
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 2, .objl = 22, .refs = &refs }, // CBLSUB -> CableSubmarine (Curve)
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = vectors,
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = edges,
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 1), adapted.len);
    try std.testing.expectEqualStrings("CableSubmarine", adapted[0].code);
    try std.testing.expectEqualStrings("4", adapted[0].root.resolve("").?.simpleValue("qualityOfHorizontalMeasurement").?);

    // A surveyed edge (QUAPOS=1) is not low-accuracy: featureQuapos returns 0, so
    // the attribute is absent (no positive S-101 assertion).
    const vectors2 = try a.alloc(s57.VectorRecord, 1);
    vectors2[0] = .{ .rcnm = s57.RCNM_VE, .rcid = 20, .points = &.{}, .soundings = &.{}, .quapos = 1 };
    var edges2 = std.AutoHashMap(u32, usize).init(a);
    try edges2.put(20, 0);
    const refs2 = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = 20 }, .ornt = 1 }};
    const feats2 = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 2, .prim = 2, .objl = 22, .refs = &refs2 },
    };
    var cell2 = s57.Cell{
        .params = .{},
        .vectors = vectors2,
        .features = &feats2,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = edges2,
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell2.arena.deinit();

    const adapted2 = try adaptCell(a, &cell2);
    try std.testing.expectEqual(@as(usize, 1), adapted2.len);
    try std.testing.expectEqual(@as(?[]const u8, null), adapted2[0].root.resolve("").?.simpleValue("qualityOfHorizontalMeasurement"));
}

test "prohibited QUASOU=5 is dropped from an adapted Wreck" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const node_ref = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }};
    const attrs = [_]s57.Attr{
        .{ .code = s57.ATTR_QUASOU, .value = "5" }, // prohibited -> dropped
        .{ .code = s57.ATTR_TECSOU, .value = "3,6" }, // 6 becomes 18
    };
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 159, .refs = &node_ref, .attrs = &attrs }, // WRECKS
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();
    try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(-76.5, 39.0));

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 1), adapted.len);
    try std.testing.expectEqualStrings("Wreck", adapted[0].code);
    const root = adapted[0].root.resolve("").?;
    try std.testing.expect(root.simpleValue("qualityOfVerticalMeasurement") == null); // dropped
    try std.testing.expectEqualStrings("3,18", root.simpleValue("techniqueOfVerticalMeasurement").?);
}

test "off-list enum values drop per the FC permitted-value list" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // CableArea (CBLARE) permits categoryOfCable in {1,10}; "2,1" -> "1".
    const attrs = [_]s57.Attr{.{ .code = 11, .value = "2,1" }}; // 11 = CATCBL
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 20, .attrs = &attrs }, // CBLARE surface
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 1), adapted.len);
    try std.testing.expectEqualStrings("CableArea", adapted[0].code);
    // 2 is off the CableArea permitted list and drops; 1 survives.
    try std.testing.expectEqualStrings("1", adapted[0].root.resolve("").?.simpleValue("categoryOfCable").?);
}

test "resolveLightClass routes by sector limits / CATLIT" {
    const mk = struct {
        fn f(attrs: []const s57.Attr) s57.Feature {
            return .{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 75, .attrs = attrs };
        }
    }.f;
    try std.testing.expectEqualStrings("LightSectored", resolveLightClass(mk(&.{
        .{ .code = s57.ATTR_SECTR1, .value = "045" }, .{ .code = s57.ATTR_SECTR2, .value = "090" },
    })));
    try std.testing.expectEqualStrings("LightSectored", resolveLightClass(mk(&.{.{ .code = s57.ATTR_CATLIT, .value = "1" }})));
    try std.testing.expectEqualStrings("LightAirObstruction", resolveLightClass(mk(&.{.{ .code = s57.ATTR_CATLIT, .value = "6" }})));
    try std.testing.expectEqualStrings("LightFogDetector", resolveLightClass(mk(&.{.{ .code = s57.ATTR_CATLIT, .value = "7" }})));
    try std.testing.expectEqualStrings("LightAllAround", resolveLightClass(mk(&.{})));
}

test "sectored LIGHTS adapts to LightSectored + nested sectorCharacteristics tree" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const node_ref = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }};
    const light_attrs = [_]s57.Attr{
        .{ .code = s57.ATTR_SECTR1, .value = "045" },
        .{ .code = s57.ATTR_SECTR2, .value = "090" },
        .{ .code = s57.ATTR_COLOUR, .value = "1,3" },
        .{ .code = s57.ATTR_LITCHR, .value = "2" },
        .{ .code = s57.ATTR_SIGGRP, .value = "(2)" },
        .{ .code = s57.ATTR_SIGPER, .value = "6" },
        .{ .code = s57.ATTR_VALNMR, .value = "10" },
    };
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 10, .prim = 1, .objl = 75, .refs = &node_ref, .attrs = &light_attrs },
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();
    try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(-76.5, 39.0));

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 1), adapted.len);
    try std.testing.expectEqualStrings("LightSectored", adapted[0].code);
    const root = &adapted[0].root;

    // sectorCharacteristics[1].lightSector[1] carries the colour (raw; the host splits
    // the S-57 list value) + nominal range; its sectorLimit holds the two bearings.
    try std.testing.expectEqual(@as(usize, 1), root.childCount("sectorCharacteristics"));
    const ls = root.resolve("sectorCharacteristics:1;lightSector:1").?;
    try std.testing.expectEqualStrings("1,3", ls.simpleValue("colour").?);
    try std.testing.expectEqualStrings("10", ls.simpleValue("valueOfNominalRange").?);
    const one = root.resolve("sectorCharacteristics:1;lightSector:1;sectorLimit:1;sectorLimitOne:1").?;
    try std.testing.expectEqualStrings("045", one.simpleValue("sectorBearing").?);
    const two = root.resolve("sectorCharacteristics:1;lightSector:1;sectorLimit:1;sectorLimitTwo:1").?;
    try std.testing.expectEqualStrings("090", two.simpleValue("sectorBearing").?);

    // rhythmOfLight backs the characteristic text (lightCharacteristic + signalPeriod).
    const rol = root.resolve("rhythmOfLight:1").?;
    try std.testing.expectEqualStrings("2", rol.simpleValue("lightCharacteristic").?);
    try std.testing.expectEqualStrings("6", rol.simpleValue("signalPeriod").?);
}

test "a topmark and a light sector have no colours when S-57 does not know one of them" {
    for ([_][2][]const u8{ .{ "3,1", "3,1" }, .{ "3,99", "" }, .{ "3,x", "" } }) |case| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const places = [_][1]s57.SpatialRef{
            .{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }},
            .{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 2 }, .ornt = 255 }},
        };
        const top = [_]s57.Attr{ .{ .code = s57.ATTR_TOPSHP, .value = "2" }, .{ .code = s57.ATTR_COLOUR, .value = case[0] } };
        const light = [_]s57.Attr{ .{ .code = s57.ATTR_SECTR1, .value = "045" }, .{ .code = s57.ATTR_SECTR2, .value = "090" }, .{ .code = s57.ATTR_COLOUR, .value = case[0] } };
        const feats = [_]s57.Feature{
            .{ .rcnm = 100, .rcid = 10, .prim = 1, .objl = 17, .refs = &places[0] }, // BOYLAT
            .{ .rcnm = 100, .rcid = 11, .prim = 1, .objl = s57.OBJL_TOPMAR, .refs = &places[0], .attrs = &top },
            .{ .rcnm = 100, .rcid = 12, .prim = 1, .objl = 75, .refs = &places[1], .attrs = &light },
        };
        var cell = s57.Cell{
            .params = .{},
            .vectors = &.{},
            .features = &feats,
            .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
            .edges = std.AutoHashMap(u32, usize).init(a),
            .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
            .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
        };
        defer cell.arena.deinit();
        for (1..3) |i| try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | i, s57.LonLat.init(-76.5, 39.0 + @as(f64, @floatFromInt(i))));
        const adapted = try adaptCell(a, &cell);
        try std.testing.expectEqual(2, adapted.len);
        const mark = adapted[0].root.resolve("topmark:1").?;
        try std.testing.expectEqualStrings("2", mark.simpleValue("topmarkDaymarkShape").?);
        try std.testing.expectEqualStrings(case[1], mark.simpleValue("colour") orelse "");
        const sector = adapted[1].root.resolve("sectorCharacteristics:1;lightSector:1").?;
        try std.testing.expectEqualStrings(case[1], sector.simpleValue("colour") orelse "");
    }
}

test "the depths below a danger come from each depth area that it lies on" {
    const t = std.testing;
    const wreck = 159;
    const depare = 42;
    const d5 = [_]s57.Attr{.{ .code = s57.ATTR_DRVAL1, .value = "5" }};
    const d10 = [_]s57.Attr{.{ .code = s57.ATTR_DRVAL1, .value = "10" }};
    const Case = struct {
        /// The west and the south side, and the size (0: a point).
        danger: [3]f64,
        around: ?[]const u8, // surroundingDepth: the deepest
        own: []const u8, // defaultClearanceDepth: the shoalest, or the fail-safe value
        valsou: []const u8 = "",
    };
    // Water from 5 m in x 0 to 10, from 10 m in x 10 to 20, and from 5 m in x 20 to 30.
    // An unsurveyed area is in x 30 to 40.
    const cases = [_]Case{
        .{ .danger = .{ 4, 4, 0 }, .around = "5", .own = "5" },
        .{ .danger = .{ 14, 4, 0 }, .around = "10", .own = "10" },
        // A point on the line between two areas.
        .{ .danger = .{ 10, 4, 0 }, .around = "10", .own = "5" },
        .{ .danger = .{ 20, 4, 0 }, .around = "10", .own = "5" },
        // An area in one of the two waters, or against the line between them.
        .{ .danger = .{ 4, 4, 2 }, .around = "5", .own = "5" },
        .{ .danger = .{ 14, 4, 2 }, .around = "10", .own = "10" },
        .{ .danger = .{ 8, 4, 2 }, .around = "5", .own = "5" },
        .{ .danger = .{ 10, 4, 2 }, .around = "10", .own = "10" },
        // An area across the line, with its larger part in the shallow water.
        .{ .danger = .{ 7, 4, 4 }, .around = "10", .own = "5" },
        .{ .danger = .{ 19, 4, 4 }, .around = "10", .own = "5" },
        // An area that is a depth area, and one that covers a depth area.
        .{ .danger = .{ 10, 0, 10 }, .around = "10", .own = "10" },
        .{ .danger = .{ 9, -1, 12 }, .around = "10", .own = "5" },
        // An area that is partly in water with no survey.
        .{ .danger = .{ 29, 4, 2 }, .around = null, .own = "-15" },
        .{ .danger = .{ 34, 4, 2 }, .around = null, .own = "-15" },
        // The same with a known depth: the part with a survey decides, if there is one.
        .{ .danger = .{ 29, 4, 2 }, .around = "5", .own = "5", .valsou = "4" },
        .{ .danger = .{ 34, 4, 2 }, .around = null, .own = "-15", .valsou = "4" },
        // A danger in no charted water.
        .{ .danger = .{ 50, 4, 2 }, .around = null, .own = "-15" },
    };
    for (cases, 0..) |c, n| {
        errdefer std.debug.print("case {d}\n", .{n});
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const cell = try squaresCell(a, &.{
            .{ .objl = wreck, .x = c.danger[0], .y = c.danger[1], .size = c.danger[2], .attrs = &.{
                .{ .code = s57.ATTR_CATWRK, .value = "2" },
                .{ .code = s57.ATTR_WATLEV, .value = "3" },
                .{ .code = s57.ATTR_EXPSOU, .value = "1" },
                .{ .code = s57.ATTR_VALSOU, .value = c.valsou },
            } },
            .{ .objl = depare, .x = 0, .y = 0, .size = 10, .attrs = &d5 },
            .{ .objl = depare, .x = 10, .y = 0, .size = 10, .attrs = &d10 },
            .{ .objl = depare, .x = 20, .y = 0, .size = 10, .attrs = &d5 },
            .{ .objl = 154, .x = 30, .y = 0, .size = 10 },
        });
        const root = (try adaptCell(a, &cell))[0].root.resolve("").?;
        const around = root.simpleValue("surroundingDepth");
        if (c.around) |d| try t.expectEqualStrings(d, around.?) else try t.expect(around == null);
        try t.expectEqualStrings(c.own, root.simpleValue("defaultClearanceDepth").?);
    }
}

test "indexed water edges keep every crossing, hole and boundary decision" {
    const t = std.testing;
    const P = s57.LonLat;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Two page boundaries, a partial final run, repeated vertices and
    // one explicit closing segment. The hole closes implicitly.
    var outer: [1603]P = undefined;
    var hole: [99]P = undefined;
    for ([_][]P{ &outer, &hole }, 0..) |ring, r| {
        for (ring, 0..) |*p, i| {
            const angle = (2.0 * std.math.pi) * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(ring.len));
            const radius: f64 = if (r == 1) 2 else if (i % 3 == 0) 9 else 10;
            p.* = P.init(-123 + @cos(angle) * radius, 48 + @sin(angle) * radius);
        }
    }
    outer[outer.len - 1] = outer[0];
    @memset(outer[21..52], outer[20]);
    var single = [_]P{P.init(-125, 45)};
    const rings = [_][]P{ &outer, &.{}, &hole, &single };
    const indexed = try EdgeIndex.build(a, &rings);
    try t.expect(indexed.pages.len >= 3);

    var prng = std.Random.DefaultPrng.init(9001);
    const rand = prng.random();
    for (0..3000) |i| {
        const p = if (i < 1000) blk: {
            const v = outer[i];
            const delta: i32 = @intCast(i % 25);
            break :blk P{ .lon_e7 = v.lon_e7 + delta - 12, .lat_e7 = v.lat_e7 };
        } else P.init(-135 + 24 * rand.float(f64), 36 + 24 * rand.float(f64));
        const inside = s57.pointInRingsEvenOdd(p.lon(), p.lat(), &rings);
        try t.expectEqual(inside, indexed.contains(p.lon(), p.lat(), null));
        try t.expectEqual(inside or onBoundary(p, &rings), indexed.contains(p.lon(), p.lat(), p));
    }
    const candidate = Parts{ .rings = &rings, .box = boundsOf(&rings), .edges = indexed };
    const slow = Parts{ .rings = &rings, .box = candidate.box };
    for (0..65) |i| {
        var way = [_]P{
            P.init(-135, 48 + 10 * rand.float(f64)),
            P.init(-126 + 15 * rand.float(f64), 48),
            P.init(-121, 42 + 12 * rand.float(f64)),
        };
        if (i < 32) {
            const j = i * EdgeIndex.run_size;
            way = outer[j..][0..3].*;
        }
        const lines = [_][]P{&way};
        const path = Parts{ .rings = &lines, .box = boundsOf(&lines) };
        for ([_]bool{ true, false }) |counts| {
            try t.expectEqual(try runInside(t.allocator, path, slow, counts), try runInside(t.allocator, path, candidate, counts));
            try t.expectEqual(try runInside(t.allocator, slow, path, counts), try runInside(t.allocator, candidate, path, counts));
        }
    }
}

test "indexed water edges keep tolerance and do not close an open danger line" {
    const P = s57.LonLat;
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var box = [_]P{ P.init(0, 0), P.init(3, 0), P.init(3, 3), P.init(0, 3) };
    const water = [_][]P{ &box, &box, &box, &box, &box };
    const indexed = try EdgeIndex.build(a, &water);
    for ([_]i32{ -11, -10, -9, 0, 1, 30_000_000, 30_000_010, 30_000_011 }) |x| {
        const p = P{ .lon_e7 = x, .lat_e7 = 12_345_678 };
        const hit = s57.pointInRingsEvenOdd(p.lon(), p.lat(), &water) or onBoundary(p, &water);
        try t.expectEqual(hit, indexed.contains(p.lon(), p.lat(), p));
    }
    var line: [120]P = undefined;
    @memset(line[0..24], P.init(-1, 1));
    @memset(line[24..92], P.init(-1, 4));
    @memset(line[92..], P.init(4, 4));
    const lines = [_][]P{&line};
    const path = Parts{ .rings = &lines, .box = boundsOf(&lines), .edges = try EdgeIndex.build(a, &lines) };
    const polygon = Parts{ .rings = &water, .box = boundsOf(&water), .edges = indexed };
    try t.expect(!try runInside(t.allocator, path, polygon, true));
}

test "a line danger lies on the water that it goes through or along" {
    const t = std.testing;
    var ring = [_]s57.LonLat{ s57.LonLat.init(0, 0), s57.LonLat.init(10, 0), s57.LonLat.init(10, 10), s57.LonLat.init(0, 10), s57.LonLat.init(0, 0) };
    var rings = [_][]s57.LonLat{&ring};
    const area = DepthArea{ .drval1 = 5, .has_drval1 = true, .rings = &rings, .min_lon = 0, .min_lat = 0, .max_lon = 10, .max_lat = 10 };
    const Case = struct { line: [3][2]f64, on: bool };
    for ([_]Case{
        .{ .line = .{ .{ 2, 2 }, .{ 4, 4 }, .{ 6, 2 } }, .on = true },
        // Both ends are outside, and the middle goes through.
        .{ .line = .{ .{ -5, 5 }, .{ -4, 5 }, .{ 15, 6 } }, .on = true },
        .{ .line = .{ .{ -5, 5 }, .{ -3, 6 }, .{ -1, 5 } }, .on = false },
        // Along the boundary, and beside the bounds of the area.
        .{ .line = .{ .{ 10, -5 }, .{ 10, 5 }, .{ 10, 15 } }, .on = true },
        .{ .line = .{ .{ 9, -5 }, .{ 12, -1 }, .{ 15, 5 } }, .on = false },
    }, 0..) |c, n| {
        errdefer std.debug.print("case {d}\n", .{n});
        var line: [3]s57.LonLat = undefined;
        for (c.line, &line) |p, *q| q.* = s57.LonLat.init(p[0], p[1]);
        var parts = [_][]s57.LonLat{&line};
        var danger = Shape{ .path = .{ .parts = try Parts.init(t.allocator, &parts), .closed = false } };
        try t.expectEqual(c.on, try liesOn(t.allocator, &danger, area));
    }
}

test "a danger with no sounding has the clearance depth of its attributes" {
    const t = std.testing;
    const Case = struct {
        objl: u16, // 159 WRECKS, 86 OBSTRN, 153 UWTROC
        cat: []const u8 = "", // CATWRK or CATOBS
        watlev: []const u8 = "",
        expsou: []const u8 = "",
        /// DRVAL1 of the depth area below the danger. Null: the area has none.
        drval1: ?[]const u8 = "30",
        want: []const u8,
    };
    const cases = [_]Case{
        // The depth area gives the depth only with WATLEV 3 and EXPSOU 1 or 3.
        .{ .objl = 159, .cat = "2", .watlev = "3", .expsou = "1", .want = "30" },
        .{ .objl = 159, .cat = "1", .watlev = "3", .expsou = "3", .want = "30" },
        .{ .objl = 86, .watlev = "3", .expsou = "1", .want = "30" },
        .{ .objl = 153, .watlev = "3", .expsou = "3", .want = "30" },
        .{ .objl = 159, .cat = "2", .watlev = "3", .expsou = "2", .want = "-15" },
        .{ .objl = 159, .cat = "2", .watlev = "5", .expsou = "1", .want = "-15" },
        .{ .objl = 159, .cat = "2", .watlev = "3", .expsou = "1", .drval1 = null, .want = "-15" },
        .{ .objl = 86, .watlev = "3", .expsou = "2", .want = "0.1" },
        .{ .objl = 153, .watlev = "3", .expsou = "1", .drval1 = null, .want = "0.1" },
        // A wreck that is dangerous, or that shows its masts or its hull.
        .{ .objl = 159, .cat = "2", .watlev = "3", .want = "-15" },
        .{ .objl = 159, .cat = "2", .want = "-15" },
        .{ .objl = 159, .cat = "4", .watlev = "2", .want = "-15" },
        .{ .objl = 159, .cat = "5", .watlev = "2", .want = "-15" },
        // A non-dangerous wreck: 20.1 m, or 66 m above the seabed in deep water.
        .{ .objl = 159, .cat = "1", .watlev = "3", .want = "20.1" },
        .{ .objl = 159, .cat = "1", .watlev = "3", .drval1 = "5", .want = "20.1" },
        .{ .objl = 159, .cat = "1", .watlev = "3", .drval1 = "100.3", .want = "34.3" },
        .{ .objl = 159, .cat = "1", .watlev = "3", .drval1 = null, .want = "20.1" },
        // A wreck with no category.
        .{ .objl = 159, .watlev = "3", .want = "0" },
        .{ .objl = 159, .watlev = "5", .want = "0" },
        .{ .objl = 159, .watlev = "4", .want = "-15" },
        .{ .objl = 159, .want = "-15" },
        // Obstructions and rocks.
        .{ .objl = 86, .cat = "6", .want = "0.1" },
        .{ .objl = 86, .watlev = "3", .want = "0.1" },
        .{ .objl = 86, .watlev = "5", .want = "0" },
        .{ .objl = 86, .watlev = "4", .want = "-15" },
        .{ .objl = 86, .want = "-15" },
        .{ .objl = 153, .watlev = "3", .want = "0.1" },
        .{ .objl = 153, .watlev = "5", .want = "0" },
        .{ .objl = 153, .watlev = "4", .want = "-15" },
        .{ .objl = 153, .want = "-15" },
    };
    for (cases, 0..) |c, n| {
        errdefer std.debug.print("case {d}\n", .{n});
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();

        // A triangle A(0,0) B(10,0) C(5,10) is the depth area. The danger is at (5,3).
        var nodes = std.AutoHashMap(u64, s57.LonLat).init(a);
        try nodes.put((@as(u64, s57.RCNM_VC) << 32) | 1, s57.LonLat.init(0, 0));
        try nodes.put((@as(u64, s57.RCNM_VC) << 32) | 2, s57.LonLat.init(10, 0));
        try nodes.put((@as(u64, s57.RCNM_VC) << 32) | 3, s57.LonLat.init(5, 10));
        try nodes.put((@as(u64, s57.RCNM_VI) << 32) | 100, s57.LonLat.init(5, 3));
        var vecs = [_]s57.VectorRecord{
            .{ .rcnm = s57.RCNM_VE, .rcid = 10, .points = &.{}, .soundings = &.{}, .begin_node = 1, .end_node = 2 },
            .{ .rcnm = s57.RCNM_VE, .rcid = 11, .points = &.{}, .soundings = &.{}, .begin_node = 2, .end_node = 3 },
            .{ .rcnm = s57.RCNM_VE, .rcid = 12, .points = &.{}, .soundings = &.{}, .begin_node = 3, .end_node = 1 },
        };
        var edges = std.AutoHashMap(u32, usize).init(a);
        for ([_]u32{ 10, 11, 12 }, 0..) |id, i| try edges.put(id, i);
        const area_refs = [_]s57.SpatialRef{
            .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = 10 }, .ornt = 1 },
            .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = 11 }, .ornt = 1 },
            .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = 12 }, .ornt = 1 },
        };
        const danger_refs = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 100 }, .ornt = 255 }};

        const area_attrs = [_]s57.Attr{.{ .code = s57.ATTR_DRVAL1, .value = c.drval1 orelse "" }};
        var danger_attrs = std.ArrayList(s57.Attr).empty;
        const cat_code: u16 = if (c.objl == 159) s57.ATTR_CATWRK else s57.ATTR_CATOBS;
        if (c.cat.len > 0) try danger_attrs.append(a, .{ .code = cat_code, .value = c.cat });
        if (c.watlev.len > 0) try danger_attrs.append(a, .{ .code = s57.ATTR_WATLEV, .value = c.watlev });
        if (c.expsou.len > 0) try danger_attrs.append(a, .{ .code = s57.ATTR_EXPSOU, .value = c.expsou });
        const feats = [_]s57.Feature{
            .{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = c.objl, .refs = &danger_refs, .attrs = danger_attrs.items },
            .{ .rcnm = 100, .rcid = 2, .prim = 3, .objl = 42, .refs = &area_refs, .attrs = &area_attrs }, // DEPARE
        };
        var cell = s57.Cell{
            .params = .{},
            .vectors = &vecs,
            .features = &feats,
            .nodes = nodes,
            .edges = edges,
            .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
            .arena = std.heap.ArenaAllocator.init(t.allocator),
        };
        defer cell.arena.deinit();

        const adapted = try adaptCell(a, &cell);
        const root = adapted[0].root.resolve("").?;
        try t.expectEqualStrings(c.want, root.simpleValue("defaultClearanceDepth").?);
        // The depth of the water around the danger does not depend on the danger.
        const around = root.simpleValue("surroundingDepth");
        if (c.drval1) |d| try t.expectEqualStrings(d, around.?) else try t.expect(around == null);
    }
}

test "inTheWater predicate: containsPoint over water and land indices" {
    const t = std.testing;
    // Water = a 10x10 box; land = a 2..8 island nested inside it (overlapping ENC).
    var water_ring = [_]s57.LonLat{
        s57.LonLat.init(0, 0),   s57.LonLat.init(10, 0),
        s57.LonLat.init(10, 10), s57.LonLat.init(0, 10),
    };
    var land_ring = [_]s57.LonLat{
        s57.LonLat.init(2, 2), s57.LonLat.init(8, 2),
        s57.LonLat.init(8, 8), s57.LonLat.init(2, 8),
    };
    var wparts = [_][]s57.LonLat{water_ring[0..]};
    var lparts = [_][]s57.LonLat{land_ring[0..]};
    const water = DepthIndex{ .areas = &[_]DepthArea{
        .{ .drval1 = 0, .has_drval1 = false, .rings = wparts[0..], .min_lon = 0, .min_lat = 0, .max_lon = 10, .max_lat = 10 },
    } };
    const land = DepthIndex{ .areas = &[_]DepthArea{
        .{ .drval1 = 0, .has_drval1 = false, .rings = lparts[0..], .min_lon = 2, .min_lat = 2, .max_lon = 8, .max_lat = 8 },
    } };
    // (1,1): in water, not on land -> in the water.
    try t.expect(water.containsPoint(1, 1) and !land.containsPoint(1, 1));
    // (5,5): in water AND on the nested island -> NOT in the water.
    try t.expect(!(water.containsPoint(5, 5) and !land.containsPoint(5, 5)));
    // (20,20): no water coverage -> not in the water (attribute stays absent).
    try t.expect(!water.containsPoint(20, 20));
}

/// A feature of `squaresCell`: a square with the corner (x, y) and the side `size`, or a
/// point when `size` is 0.
pub const TestShape = struct { objl: u16, x: f64, y: f64, size: f64 = 0, attrs: []const s57.Attr = &.{} };

pub fn squaresCell(a: std.mem.Allocator, shapes: []const TestShape) !s57.Cell {
    var nodes = std.AutoHashMap(u64, s57.LonLat).init(a);
    var edges = std.AutoHashMap(u32, usize).init(a);
    const vecs = try a.alloc(s57.VectorRecord, shapes.len);
    const feats = try a.alloc(s57.Feature, shapes.len);
    for (shapes, vecs, feats, 1..) |sh, *v, *f, n| {
        const id: u32 = @intCast(n);
        const area = sh.size > 0;
        const rcnm: u8 = if (area) s57.RCNM_VC else s57.RCNM_VI;
        try nodes.put((@as(u64, rcnm) << 32) | id, s57.LonLat.init(sh.x, sh.y));
        v.* = .{ .rcnm = rcnm, .rcid = id, .points = &.{}, .soundings = &.{} };
        if (area) {
            const corners = try a.dupe(s57.LonLat, &.{
                s57.LonLat.init(sh.x + sh.size, sh.y),
                s57.LonLat.init(sh.x + sh.size, sh.y + sh.size),
                s57.LonLat.init(sh.x, sh.y + sh.size),
            });
            v.* = .{ .rcnm = s57.RCNM_VE, .rcid = id, .points = corners, .soundings = &.{}, .begin_node = id, .end_node = id };
            try edges.put(id, n - 1);
        }
        const refs = try a.dupe(s57.SpatialRef, &.{.{ .name = .{ .rcnm = v.rcnm, .rcid = id }, .ornt = 1 }});
        f.* = .{ .rcnm = 100, .rcid = id, .prim = if (area) 3 else 1, .objl = sh.objl, .refs = refs, .attrs = sh.attrs };
    }
    return .{
        .params = .{},
        .vectors = vecs,
        .features = feats,
        .nodes = nodes,
        .edges = edges,
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(a),
    };
}

test "a point has the position quality of its node" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Case = struct { quapos: i32, want: ?[]const u8 };
    for ([_]Case{
        .{ .quapos = 4, .want = "4" }, // approximate
        .{ .quapos = 5, .want = "4" }, // position doubtful
        .{ .quapos = 8, .want = "4" }, // reported, not confirmed
        .{ .quapos = 1, .want = null }, // surveyed
        .{ .quapos = 0, .want = null },
    }) |c| {
        errdefer std.debug.print("QUAPOS {d}\n", .{c.quapos});
        var cell = try squaresCell(a, &.{.{ .objl = 86, .x = 5, .y = 5 }});
        cell.vectors[0].quapos = c.quapos;
        cell.node_quapos = try s57.nodeQuapos(a, cell.vectors);
        const got = (try adaptCell(a, &cell))[0].root.resolve("").?.simpleValue("qualityOfHorizontalMeasurement");
        if (c.want) |w| try t.expectEqualStrings(w, got.?) else try t.expect(got == null);
    }
}

test "a structure over each kind of charted water is in the water" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // DEPARE, DRGARE, UNSARE, then LNDARE, with a landmark in each one.
    for ([_]u16{ 42, 46, 154, s57.OBJL_LNDARE }) |ground| {
        errdefer std.debug.print("ground {d}\n", .{ground});
        const cell = try squaresCell(a, &.{
            .{ .objl = 74, .x = 5, .y = 5 },
            .{ .objl = ground, .x = 0, .y = 0, .size = 10 },
        });
        const in_water = (try adaptCell(a, &cell))[0].root.resolve("").?.simpleValue("inTheWater");
        try t.expectEqual(ground != s57.OBJL_LNDARE, in_water != null);
    }
}

test "inTheWater end-to-end: a LNDMRK over DEPARE geometry gets inTheWater=true (land excludes)" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // DEPARE triangle A(0,0) B(10,0) C(5,10) via edges 10/11/12; a small LNDARE wedge
    // G(0,0) H(3,0) I(0,3) via edges 20/21/22 (overlapping ENC, near the origin corner).
    var nodes = std.AutoHashMap(u64, s57.LonLat).init(a);
    try nodes.put((@as(u64, s57.RCNM_VC) << 32) | 1, s57.LonLat.init(0, 0));
    try nodes.put((@as(u64, s57.RCNM_VC) << 32) | 2, s57.LonLat.init(10, 0));
    try nodes.put((@as(u64, s57.RCNM_VC) << 32) | 3, s57.LonLat.init(5, 10));
    try nodes.put((@as(u64, s57.RCNM_VC) << 32) | 4, s57.LonLat.init(0, 0));
    try nodes.put((@as(u64, s57.RCNM_VC) << 32) | 5, s57.LonLat.init(3, 0));
    try nodes.put((@as(u64, s57.RCNM_VC) << 32) | 6, s57.LonLat.init(0, 3));
    // Isolated (VI) nodes for the three structure points.
    try nodes.put((@as(u64, s57.RCNM_VI) << 32) | 100, s57.LonLat.init(5, 3)); // in water, not land
    try nodes.put((@as(u64, s57.RCNM_VI) << 32) | 101, s57.LonLat.init(1, 1)); // in water AND land
    try nodes.put((@as(u64, s57.RCNM_VI) << 32) | 102, s57.LonLat.init(20, 20)); // no coverage

    const vecs = try a.alloc(s57.VectorRecord, 6);
    vecs[0] = .{ .rcnm = s57.RCNM_VE, .rcid = 10, .points = &.{}, .soundings = &.{}, .begin_node = 1, .end_node = 2 };
    vecs[1] = .{ .rcnm = s57.RCNM_VE, .rcid = 11, .points = &.{}, .soundings = &.{}, .begin_node = 2, .end_node = 3 };
    vecs[2] = .{ .rcnm = s57.RCNM_VE, .rcid = 12, .points = &.{}, .soundings = &.{}, .begin_node = 3, .end_node = 1 };
    vecs[3] = .{ .rcnm = s57.RCNM_VE, .rcid = 20, .points = &.{}, .soundings = &.{}, .begin_node = 4, .end_node = 5 };
    vecs[4] = .{ .rcnm = s57.RCNM_VE, .rcid = 21, .points = &.{}, .soundings = &.{}, .begin_node = 5, .end_node = 6 };
    vecs[5] = .{ .rcnm = s57.RCNM_VE, .rcid = 22, .points = &.{}, .soundings = &.{}, .begin_node = 6, .end_node = 4 };
    var edges = std.AutoHashMap(u32, usize).init(a);
    inline for (.{ .{ 10, 0 }, .{ 11, 1 }, .{ 12, 2 }, .{ 20, 3 }, .{ 21, 4 }, .{ 22, 5 } }) |e| try edges.put(e[0], e[1]);

    const depare_refs = [_]s57.SpatialRef{
        .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = 10 }, .ornt = 1 },
        .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = 11 }, .ornt = 1 },
        .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = 12 }, .ornt = 1 },
    };
    const lndare_refs = [_]s57.SpatialRef{
        .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = 20 }, .ornt = 1 },
        .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = 21 }, .ornt = 1 },
        .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = 22 }, .ornt = 1 },
    };
    const depare_attrs = [_]s57.Attr{.{ .code = s57.ATTR_DRVAL1, .value = "5" }};
    const s1 = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 100 }, .ornt = 255 }};
    const s2 = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 101 }, .ornt = 255 }};
    const s3 = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 102 }, .ornt = 255 }};
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 42, .refs = &depare_refs, .attrs = &depare_attrs }, // DEPARE
        .{ .rcnm = 100, .rcid = 2, .prim = 3, .objl = s57.OBJL_LNDARE, .refs = &lndare_refs }, // LNDARE
        .{ .rcnm = 100, .rcid = 3, .prim = 1, .objl = 74, .refs = &s1 }, // LNDMRK in water
        .{ .rcnm = 100, .rcid = 4, .prim = 1, .objl = 74, .refs = &s2 }, // LNDMRK over land
        .{ .rcnm = 100, .rcid = 5, .prim = 1, .objl = 74, .refs = &s3 }, // LNDMRK no coverage
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = vecs,
        .features = &feats,
        .nodes = nodes,
        .edges = edges,
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(t.allocator),
    };
    defer cell.arena.deinit();

    const adapted = try adaptCell(a, &cell);
    var seen: usize = 0;
    for (adapted) |ad| {
        const itw = ad.root.resolve("").?.simpleValue("inTheWater");
        switch (ad.feature_index) {
            2 => { // over DEPARE, not over LNDARE -> in the water
                try t.expectEqualStrings("Landmark", ad.code);
                try t.expectEqualStrings("true", itw.?);
                seen += 1;
            },
            3 => { // over DEPARE AND LNDARE -> land excludes, absent
                try t.expectEqual(@as(?[]const u8, null), itw);
                seen += 1;
            },
            4 => { // no water coverage -> absent
                try t.expectEqual(@as(?[]const u8, null), itw);
                seen += 1;
            },
            else => {},
        }
    }
    try t.expectEqual(@as(usize, 3), seen); // all three structures were adapted and checked
}

/// Minimal geometry-less cell over `feats` for adapter-only tests.
fn testCell(a: std.mem.Allocator, feats: []const s57.Feature) s57.Cell {
    return .{
        .params = .{},
        .vectors = &.{},
        .features = feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
}

test "Gap D: CATZOC=1 (ZOC A1) deconstructs into the full Quality of Bathymetric Data" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const attrs = [_]s57.Attr{
        .{ .code = s57.ATTR_CATZOC, .value = "1" },
        .{ .code = s57.ATTR_SUREND, .value = "20230415" },
        .{ .code = s57.ATTR_SURSTA, .value = "20220101" },
        .{ .code = s57.ATTR_TECSOU, .value = "3" }, // prohibited for QoBD -> dropped
        .{ .code = s57.ATTR_DRVAL1, .value = "10" }, // still flows the generic loop
    };
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 308, .attrs = &attrs }, // M_QUAL (Surface)
    };
    var cell = testCell(a, &feats);
    defer cell.arena.deinit();

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 1), adapted.len);
    try std.testing.expectEqualStrings("QualityOfBathymetricData", adapted[0].code);
    const root = &adapted[0].root;

    // Deconstructed mandatory components (ZOC A1 row).
    try std.testing.expectEqualStrings("1", root.simpleValue("dataAssessment").?);
    try std.testing.expectEqualStrings("5", root.simpleValue("categoryOfTemporalVariation").?);
    try std.testing.expectEqualStrings("true", root.simpleValue("fullSeafloorCoverageAchieved").?);
    const fd = root.resolve("featuresDetected:1").?;
    try std.testing.expectEqualStrings("true", fd.simpleValue("significantFeaturesDetected").?);
    try std.testing.expectEqualStrings("true", fd.simpleValue("leastDepthOfDetectedFeaturesMeasured").?);

    // zoneOfConfidence carries the identical category + the A1 accuracy formula.
    const zoc = root.resolve("zoneOfConfidence:1").?;
    try std.testing.expectEqualStrings("1", zoc.simpleValue("categoryOfZoneOfConfidenceInData").?);
    const hpu = root.resolve("zoneOfConfidence:1;horizontalPositionUncertainty:1").?;
    try std.testing.expectEqualStrings("5", hpu.simpleValue("uncertaintyFixed").?);
    try std.testing.expectEqualStrings("0.05", hpu.simpleValue("uncertaintyVariableFactor").?);
    const vu = root.resolve("zoneOfConfidence:1;verticalUncertainty:1").?;
    try std.testing.expectEqualStrings("0.5", vu.simpleValue("uncertaintyFixed").?);
    try std.testing.expectEqualStrings("0.01", vu.simpleValue("uncertaintyVariableFactor").?);

    // surveyDateRange from SURSTA/SUREND.
    const sdr = root.resolve("surveyDateRange:1").?;
    try std.testing.expectEqualStrings("20220101", sdr.simpleValue("dateStart").?);
    try std.testing.expectEqualStrings("20230415", sdr.simpleValue("dateEnd").?);

    // Consumed/prohibited attributes do NOT forward flat.
    try std.testing.expectEqual(@as(?[]const u8, null), root.simpleValue("techniqueOfVerticalMeasurement"));
    try std.testing.expectEqual(@as(?[]const u8, null), root.simpleValue("categoryOfZoneOfConfidenceInData"));
    try std.testing.expectEqual(@as(?[]const u8, null), root.simpleValue("dateEnd"));
    try std.testing.expectEqual(@as(?[]const u8, null), root.simpleValue("dateStart"));
    // DRVAL1 is not consumed by the deconstruction: the rule reads it for the
    // safety-contour intersection, via the generic loop.
    try std.testing.expectEqualStrings("10", root.simpleValue("depthRangeMinimumValue").?);
}

test "Gap D: CATZOC=6 / absent M_QUAL is unassessed; zoneOfConfidence still draws NODATA03" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // ZOC U: unassessed - no coverage/features/uncertainty assertions.
    const attrs_u = [_]s57.Attr{.{ .code = s57.ATTR_CATZOC, .value = "6" }};
    const feats_u = [_]s57.Feature{.{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 308, .attrs = &attrs_u }};
    var cell_u = testCell(a, &feats_u);
    defer cell_u.arena.deinit();
    const root_u = &(try adaptCell(a, &cell_u))[0].root;
    try std.testing.expectEqualStrings("3", root_u.simpleValue("dataAssessment").?);
    try std.testing.expectEqualStrings("6", root_u.simpleValue("categoryOfTemporalVariation").?);
    try std.testing.expectEqual(@as(?[]const u8, null), root_u.simpleValue("fullSeafloorCoverageAchieved"));
    try std.testing.expectEqual(@as(usize, 0), root_u.childCount("featuresDetected"));
    const zoc_u = root_u.resolve("zoneOfConfidence:1").?;
    try std.testing.expectEqualStrings("6", zoc_u.simpleValue("categoryOfZoneOfConfidenceInData").?);
    try std.testing.expectEqual(@as(usize, 0), zoc_u.childCount("horizontalPositionUncertainty"));
    try std.testing.expectEqual(@as(usize, 0), zoc_u.childCount("verticalUncertainty"));

    // No CATZOC at all: the zoneOfConfidence entry must still exist (category absent)
    // so the rule's NODATA03 "quality unknown" branch fires instead of rendering nothing.
    const feats_n = [_]s57.Feature{.{ .rcnm = 100, .rcid = 2, .prim = 3, .objl = 308 }};
    var cell_n = testCell(a, &feats_n);
    defer cell_n.arena.deinit();
    const root_n = &(try adaptCell(a, &cell_n))[0].root;
    try std.testing.expectEqual(@as(usize, 1), root_n.childCount("zoneOfConfidence"));
    const zoc_n = root_n.resolve("zoneOfConfidence:1").?;
    try std.testing.expectEqual(@as(?[]const u8, null), zoc_n.simpleValue("categoryOfZoneOfConfidenceInData"));
    try std.testing.expectEqualStrings("3", root_n.simpleValue("dataAssessment").?);
}

test "Gap D: POSACC/SOUACC override the ZOC-derived uncertainties" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // ZOC A2 would give h=20 / v=1.0+0.02d; measured POSACC/SOUACC replace both.
    const attrs = [_]s57.Attr{
        .{ .code = s57.ATTR_CATZOC, .value = "2" },
        .{ .code = s57.ATTR_POSACC, .value = "10" },
        .{ .code = s57.ATTR_SOUACC, .value = "0.3" },
    };
    const feats = [_]s57.Feature{.{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 308, .attrs = &attrs }};
    var cell = testCell(a, &feats);
    defer cell.arena.deinit();
    const root = &(try adaptCell(a, &cell))[0].root;
    const hpu = root.resolve("zoneOfConfidence:1;horizontalPositionUncertainty:1").?;
    try std.testing.expectEqualStrings("10", hpu.simpleValue("uncertaintyFixed").?);
    try std.testing.expectEqual(@as(?[]const u8, null), hpu.simpleValue("uncertaintyVariableFactor"));
    const vu = root.resolve("zoneOfConfidence:1;verticalUncertainty:1").?;
    try std.testing.expectEqualStrings("0.3", vu.simpleValue("uncertaintyFixed").?);
    try std.testing.expectEqual(@as(?[]const u8, null), vu.simpleValue("uncertaintyVariableFactor"));
    // The flat SOUACC alias (verticalUncertainty is itself the alias target) must not
    // double-emit at the root.
    try std.testing.expectEqual(@as(usize, 0), root.childCount("verticalUncertainty"));
    try std.testing.expectEqual(@as(?[]const u8, null), root.simpleValue("verticalUncertainty"));
}

test "Gap D: M_SREL adapts to QualityOfSurvey with surveyDateRange (render-neutral NullInstruction rule)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const attrs = [_]s57.Attr{
        .{ .code = 150, .value = "NOAA" }, // SURATH -> surveyAuthority
        .{ .code = 153, .value = "1" }, // SURTYP -> surveyType (1 = reconnaissance)
        .{ .code = s57.ATTR_SUREND, .value = "19950601" },
    };
    const feats = [_]s57.Feature{.{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 310, .attrs = &attrs }}; // M_SREL
    var cell = testCell(a, &feats);
    defer cell.arena.deinit();

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 1), adapted.len);
    try std.testing.expectEqualStrings("QualityOfSurvey", adapted[0].code);
    const root = &adapted[0].root;
    try std.testing.expectEqualStrings("NOAA", root.simpleValue("surveyAuthority").?);
    try std.testing.expectEqualStrings("1", root.simpleValue("surveyType").?);
    const sdr = root.resolve("surveyDateRange:1").?;
    try std.testing.expectEqualStrings("19950601", sdr.simpleValue("dateEnd").?);
    // SUREND goes only into surveyDateRange, never to a flat dateEnd.
    try std.testing.expectEqual(@as(?[]const u8, null), root.simpleValue("dateEnd"));
}

test "Gap D: QualityOfSurvey has qualityOfHorizontalMeasurement 4 for a doubtful edge" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // A drawn VE edge with QUAPOS=5 (position doubtful): the aggregate becomes 4,
    // the one value that Quality of Survey permits (§2.2.3).
    const vectors = try a.alloc(s57.VectorRecord, 1);
    vectors[0] = .{ .rcnm = s57.RCNM_VE, .rcid = 10, .points = &.{}, .soundings = &.{}, .quapos = 5 };
    var edges = std.AutoHashMap(u32, usize).init(a);
    try edges.put(10, 0);
    const refs = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = 10 }, .ornt = 1 }};
    const feats = [_]s57.Feature{.{ .rcnm = 100, .rcid = 1, .prim = 2, .objl = 310, .refs = &refs }}; // M_SREL line
    var cell = s57.Cell{
        .params = .{},
        .vectors = vectors,
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = edges,
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 1), adapted.len);
    try std.testing.expectEqualStrings("QualityOfSurvey", adapted[0].code);
    try std.testing.expectEqualStrings("4", adapted[0].root.simpleValue("qualityOfHorizontalMeasurement").?);
}

test "NOBJNM becomes a featureName the portrayal can select" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Two BUAARE: one with both names, one with the national name alone.
    const both = [_]s57.Attr{
        .{ .code = s57.ATTR_OBJNAM, .value = "Shanghai" },
        .{ .code = s57.ATTR_NOBJNM, .value = "上海" },
    };
    const national_only = [_]s57.Attr{
        .{ .code = s57.ATTR_NOBJNM, .value = "日本" },
    };
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 13, .attrs = &both },
        .{ .rcnm = 100, .rcid = 2, .prim = 3, .objl = 13, .attrs = &national_only },
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 2), adapted.len);

    // Both names present: OBJNAM holds nameUsage 1, so GetFeatureName returns it
    // unless PreferredLanguage selects the other entry.
    try std.testing.expectEqual(@as(usize, 2), adapted[0].root.childCount("featureName"));
    const eng = adapted[0].root.resolve("featureName:1").?;
    try std.testing.expectEqualStrings("Shanghai", eng.simpleValue("name").?);
    try std.testing.expectEqualStrings("eng", eng.simpleValue("language").?);
    try std.testing.expectEqualStrings("1", eng.simpleValue("nameUsage").?);
    const nat = adapted[0].root.resolve("featureName:2").?;
    try std.testing.expectEqualStrings("上海", nat.simpleValue("name").?);
    try std.testing.expectEqualStrings("und", nat.simpleValue("language").?);
    try std.testing.expectEqualStrings("2", nat.simpleValue("nameUsage").?);

    // National name alone: it takes nameUsage 1, which is what makes it render.
    // The feature carried no name at all before.
    try std.testing.expectEqual(@as(usize, 1), adapted[1].root.childCount("featureName"));
    const only = adapted[1].root.resolve("featureName:1").?;
    try std.testing.expectEqualStrings("日本", only.simpleValue("name").?);
    try std.testing.expectEqualStrings("1", only.simpleValue("nameUsage").?);

    // NOBJNM feeds the complex, so it is not also forwarded as a flat attribute.
    for (adapted[0].root.simple) |s| try std.testing.expect(!std.mem.eql(u8, s.value, "上海"));
}

test "a repeated name attribute reads the same way the surface reads it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // S-57 types OBJNAM and NOBJNM as single valued, and mergeNatf does not
    // dedupe within one NATF field. s57.Feature.attr returns the first match
    // and scene.zig reads it for the label twin, so the adapter takes the
    // first too.
    const dupes = [_]s57.Attr{
        .{ .code = s57.ATTR_OBJNAM, .value = "First" },
        .{ .code = s57.ATTR_OBJNAM, .value = "Second" },
        .{ .code = s57.ATTR_NOBJNM, .value = "Eerste" },
        .{ .code = s57.ATTR_NOBJNM, .value = "Tweede" },
    };
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 13, .attrs = &dupes },
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqualStrings("First", adapted[0].root.resolve("featureName:1").?.simpleValue("name").?);
    try std.testing.expectEqualStrings("Eerste", adapted[0].root.resolve("featureName:2").?.simpleValue("name").?);
    try std.testing.expectEqualStrings("First", feats[0].attr(s57.ATTR_OBJNAM).?);
    try std.testing.expectEqualStrings("Eerste", feats[0].attr(s57.ATTR_NOBJNM).?);
}

test "a name that ends with a line break has none on the chart" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // The calling-in line and the berth of S-64 3.6.5a end their names so.
    const names = [_]s57.Attr{
        .{ .code = s57.ATTR_OBJNAM, .value = "Pier 6\r\n" },
        .{ .code = s57.ATTR_NOBJNM, .value = "\tKai 6 \n" },
    };
    const blank = [_]s57.Attr{.{ .code = s57.ATTR_OBJNAM, .value = "\r\n" }};
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 13, .attrs = &names },
        .{ .rcnm = 100, .rcid = 2, .prim = 3, .objl = 13, .attrs = &blank },
    };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();

    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqualStrings("Pier 6", adapted[0].root.resolve("featureName:1").?.simpleValue("name").?);
    try std.testing.expectEqualStrings("Kai 6", adapted[0].root.resolve("featureName:2").?.simpleValue("name").?);
    try std.testing.expect(adapted[1].root.resolve("featureName:1") == null);
}

test "truncatedDate gives the 8 places of an S-101 date" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const rows = [_][2][]const u8{
        .{ "20270401", "20270401" }, .{ "--0401", "----0401" }, .{ "--04", "----04--" },
        .{ "202704", "202704--" },   .{ "2027", "" },           .{ "--04--", "----04--" },
        .{ "", "" },                 .{ "--", "" },             .{ "--1301", "" },
        .{ "20270400", "" },         .{ "0401", "" },           .{ "spring", "" },
    };
    for (rows) |row| try std.testing.expectEqualStrings(row[1], try truncatedDate(arena.allocator(), row[0]));
}

test "the dates of an object give its date ranges, for a class that has them" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const dates = [_]s57.Attr{
        .{ .code = s57.ATTR_DATSTA, .value = "20270101" },
        .{ .code = s57.ATTR_DATEND, .value = "20291231" },
        .{ .code = s57.ATTR_PERSTA, .value = "--0401" },
        .{ .code = s57.ATTR_PEREND, .value = "--10" },
    };
    const start = [_]s57.Attr{.{ .code = s57.ATTR_DATSTA, .value = "20270101" }};
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 17, .attrs = &dates }, // BOYLAT
        .{ .rcnm = 100, .rcid = 2, .prim = 1, .objl = 17, .attrs = &start },
        .{ .rcnm = 100, .rcid = 3, .prim = 1, .objl = 17 },
        .{ .rcnm = 100, .rcid = 4, .prim = 3, .objl = 42, .attrs = &dates }, // DEPARE has no dates
    };
    var cell = testCell(a, &feats);
    defer cell.arena.deinit();
    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 4), adapted.len);

    const fixed = adapted[0].root.resolve("fixedDateRange:1") orelse return error.NoRange;
    try std.testing.expectEqualStrings("20270101", fixed.simpleValue("dateStart").?);
    try std.testing.expectEqualStrings("20291231", fixed.simpleValue("dateEnd").?);
    const season = adapted[0].root.resolve("periodicDateRange:1") orelse return error.NoRange;
    try std.testing.expectEqualStrings("----0401", season.simpleValue("dateStart").?);
    try std.testing.expectEqualStrings("----10--", season.simpleValue("dateEnd").?);
    const from = adapted[1].root.resolve("fixedDateRange:1") orelse return error.NoRange;
    try std.testing.expect(from.simpleValue("dateEnd") == null);
    for (adapted[1..], [_]usize{ 1, 0, 0 }) |ad, n| {
        try std.testing.expectEqual(n, ad.root.childCount("fixedDateRange"));
        try std.testing.expectEqual(@as(usize, 0), ad.root.childCount("periodicDateRange"));
    }
    for (adapted) |ad| try std.testing.expect(ad.root.simpleValue("dateStart") == null);
}

test "a note or a text file in the national language alone gives information" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const note = [_]s57.Attr{.{ .code = s57.ATTR_NINFOM, .value = "R\u{E9}gates" }};
    const file = [_]s57.Attr{.{ .code = s57.ATTR_NTXTDS, .value = "TEST01A.TXT" }};
    const all = [_]s57.Attr{
        .{ .code = s57.ATTR_INFORM, .value = "Races" },
        .{ .code = s57.ATTR_NINFOM, .value = "R\u{E9}gates" },
    };
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 17, .attrs = &note },
        .{ .rcnm = 100, .rcid = 2, .prim = 1, .objl = 17, .attrs = &file },
        .{ .rcnm = 100, .rcid = 3, .prim = 1, .objl = 17, .attrs = &all },
    };
    var cell = testCell(a, &feats);
    defer cell.arena.deinit();
    const adapted = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 3), adapted.len);

    const n = adapted[0].root.resolve("information:1") orelse return error.NoInformation;
    try std.testing.expectEqualStrings("R\u{E9}gates", n.simpleValue("text").?);
    try std.testing.expectEqualStrings("und", n.simpleValue("language").?);
    const t = adapted[1].root.resolve("information:1") orelse return error.NoInformation;
    try std.testing.expectEqualStrings("TEST01A.TXT", t.simpleValue("fileReference").?);
    try std.testing.expect(t.simpleValue("text") == null);
    // The two texts of one note are two instances, the English one first.
    try std.testing.expectEqual(@as(usize, 2), adapted[2].root.childCount("information"));
    try std.testing.expectEqualStrings("Races", adapted[2].root.resolve("information:1").?.simpleValue("text").?);
}

test "languages lists the non-English featureName languages" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const both = [_]s57.Attr{
        .{ .code = s57.ATTR_OBJNAM, .value = "Rossett Island" },
        .{ .code = s57.ATTR_NOBJNM, .value = "Rossett Inseln" },
    };
    const feats = [_]s57.Feature{.{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 13, .attrs = &both }};
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();

    const adapted = try adaptCell(a, &cell);
    const langs = try languages(a, adapted);
    try std.testing.expectEqual(@as(usize, 1), langs.len);
    try std.testing.expectEqualStrings("und", langs[0]);

    // Every name in English: no national pass to run.
    const eng = [_]s57.Attr{.{ .code = s57.ATTR_OBJNAM, .value = "Boston" }};
    const f2 = [_]s57.Feature{.{ .rcnm = 100, .rcid = 2, .prim = 3, .objl = 13, .attrs = &eng }};
    cell.features = &f2;
    const a2 = try adaptCell(a, &cell);
    try std.testing.expectEqual(@as(usize, 0), (try languages(a, a2)).len);
}
