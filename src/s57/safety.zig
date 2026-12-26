//! The safety contour on the edges of the depth areas (S-52 DEPARE, S-101
//! DEPARE03), as a range that a renderer tests against the safety contour of
//! the mariner.
//!
//! The rule draws an edge when the depth contour on it has the safety value,
//! or when one side is safe water and the other side is not. A side is unsafe
//! when its DRVAL1 is less than the safety contour, or when it is land. The
//! answer for one edge thus depends only on the two sides and on the contour,
//! so a chart keeps them once and each safety contour reads the same data.

const std = @import("std");
const s57 = @import("s57.zig");
const Allocator = std.mem.Allocator;

const VE = s57.RCNM_VE;
const ATTR_WATLEV: u16 = 187;

/// The safety contour data of one edge.
pub const Edge = struct {
    /// DRVAL1 of the shallow side in metres. Negative infinity for land.
    lo: f64,
    /// DRVAL1 of the deep side in metres.
    hi: f64,
    /// The value of the depth contour on the edge.
    valdco: ?f64 = null,
    /// Index of the depth area that draws the edge. Two areas share the edge,
    /// and only one of them draws it.
    owner: usize,
};

pub const Edges = std.AutoHashMapUnmanaged(u32, Edge);

/// What the features of one edge say about it.
const Sides = struct {
    owner: usize,
    lo: f64,
    hi: f64,
    areas: u8 = 1,
    /// One of the areas has a DRVAL1 or a DRVAL2. DepthArea does not run
    /// DEPARE03 for an area with no depth range.
    ranged: bool,
    valdco: ?f64 = null,
    land: bool = false,
    unsurveyed: bool = false,
    inland: bool = false,
    /// A structure on the edge holds the water back at all states of the tide.
    barrier: bool = false,

    /// The rule reads land only where no other depth area is on the edge. An
    /// unsurveyed area counts as land only behind a barrier, and inland water
    /// removes the land.
    fn landward(self: Sides) bool {
        if (self.areas > 1 or self.inland) return false;
        return self.land or (self.unsurveyed and self.barrier);
    }

    fn edge(self: Sides) ?Edge {
        if (!self.ranged) return null;
        const lo = if (self.landward()) -std.math.inf(f64) else self.lo;
        if (lo == self.hi and self.valdco == null) return null;
        return .{ .lo = lo, .hi = self.hi, .valdco = self.valdco, .owner = self.owner };
    }
};

/// The edges of `features` that are the safety contour for some value, by
/// edge RCID. `codes` replaces the object class of each feature, for a chart
/// whose `objl` is a surrogate. `scratch` holds the working set.
pub fn edges(a: Allocator, scratch: Allocator, features: []const s57.Feature, codes: ?[]const u16) !Edges {
    var sides: std.AutoHashMapUnmanaged(u32, Sides) = .empty;
    defer sides.deinit(scratch);

    // Two depth areas usually share an edge. A hint bounded by the
    // references already read avoids repeated growth on large cells.
    var refs: usize = 0;
    for (features) |f| {
        if (f.prim == 3 and (f.objl == 42 or f.objl == 46)) refs +|= f.refs.len;
    }
    try sides.ensureTotalCapacity(scratch, @intCast(@min(refs / 2, 65536)));

    for (features, 0..) |f, i| {
        if (f.prim != 3 or (f.objl != 42 and f.objl != 46)) continue;
        const d1 = f.attrFloat(s57.ATTR_DRVAL1);
        const drval1 = d1 orelse -1; // the default of DEPARE03
        const ranged = f.objl == 46 or d1 != null or f.attrFloat(s57.ATTR_DRVAL2) != null;
        for (f.refs) |ref| {
            if (ref.name.rcnm != VE) continue;
            const g = try sides.getOrPut(scratch, ref.name.rcid);
            if (!g.found_existing) {
                g.value_ptr.* = .{ .owner = i, .lo = drval1, .hi = drval1, .ranged = ranged };
            } else if (g.value_ptr.owner != i) {
                g.value_ptr.lo = @min(g.value_ptr.lo, drval1);
                g.value_ptr.hi = @max(g.value_ptr.hi, drval1);
                g.value_ptr.areas +|= 1;
                g.value_ptr.ranged = g.value_ptr.ranged or ranged;
            }
        }
    }

    for (features, 0..) |f, i| {
        const code = if (codes) |c| c[i] else f.objl;
        switch (code) {
            43, 71, 154, 45, 79, 114, 69, 23, 61, 38, 122, 26 => {},
            else => continue,
        }
        // Each attribute belongs to the feature, even when it follows
        // hundreds of different spatial records.
        const contour = if (code == 43) f.attrFloat(s57.ATTR_VALDCO) orelse 0 else 0;
        const level = if (code == 122) f.attrFloat(ATTR_WATLEV) else null;
        for (f.refs) |ref| {
            if (ref.name.rcnm != VE) continue;
            const s = sides.getPtr(ref.name.rcid) orelse continue;
            switch (code) {
                43 => s.valdco = contour, // DEPCNT
                71 => s.land = true, // LNDARE
                154 => s.unsurveyed = true, // UNSARE
                45, 79, 114, 69, 23 => s.inland = true, // DOCARE LOKBSN RIVERS LAKARE CANALS
                61, 38, 26 => s.barrier = true, // GATCON DAMCON CAUSWY
                122 => { // SLCONS: partly submerged at high water, always dry, or floating
                    if (level == null or level.? == 1 or level.? == 2 or level.? == 6) s.barrier = true;
                },
                else => unreachable,
            }
        }
    }

    // This table stays in the cell arena. Size it once so that old
    // allocations do not stay alive beside the finished table.
    var count: u32 = 0;
    var values = sides.valueIterator();
    while (values.next()) |s| count += @intFromBool(s.edge() != null);
    var out: Edges = .empty;
    try out.ensureTotalCapacity(a, count);
    var it = sides.iterator();
    while (it.next()) |e| {
        if (e.value_ptr.edge()) |result| out.putAssumeCapacity(e.key_ptr.*, result);
    }
    return out;
}

/// A run of connected edges with the same safety contour data.
pub const Run = struct {
    lo: f64,
    hi: f64,
    valdco: ?f64,
    /// The position of the edges is approximate (QUAPOS), so the line is dashed.
    low_accuracy: bool,
    points: []s57.LonLat,
    /// The points in world coords, when a bake has made them for all tiles.
    world: ?s57.WorldPart = null,
};

/// The runs that depth area `fi` draws, in the order of its edges.
pub fn runs(a: Allocator, cell: s57.Cell, fi: usize) ![]Run {
    var out = std.ArrayList(Run).empty;
    var points = std.ArrayList(s57.LonLat).empty;
    var drawn: std.AutoHashMapUnmanaged(u32, void) = .empty;
    for (cell.features[fi].refs) |ref| {
        if (ref.name.rcnm != VE) continue;
        const e = cell.safety_edges.get(ref.name.rcid) orelse continue;
        if (e.owner != fi) continue;
        if ((try drawn.getOrPut(a, ref.name.rcid)).found_existing) continue;
        const part = try cell.edgeCoordsRaw(a, ref.name.rcid, ref.ornt);
        if (part.len < 2) continue;
        const quapos = cell.vectors[cell.edges.get(ref.name.rcid).?].quapos;
        const run = Run{ .lo = e.lo, .hi = e.hi, .valdco = e.valdco, .low_accuracy = s57.isLowAccuracyQuapos(quapos), .points = &.{} };
        if (out.items.len > 0) {
            const last = &out.items[out.items.len - 1];
            const tail = points.items[points.items.len - 1];
            if (last.lo == run.lo and last.hi == run.hi and std.meta.eql(last.valdco, run.valdco) and
                last.low_accuracy == run.low_accuracy and std.meta.eql(tail, part[0]))
            {
                try points.appendSlice(a, part[1..]);
                last.points = points.items;
                continue;
            }
        }
        points = .empty;
        try points.appendSlice(a, part);
        try out.append(a, run);
        out.items[out.items.len - 1].points = points.items;
    }
    return out.items;
}

// ---- tests --------------------------------------------------------------

fn area(objl: u16, attrs: []const s57.Attr, refs: []const s57.SpatialRef) s57.Feature {
    return .{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = objl, .attrs = attrs, .refs = refs };
}

fn edge(comptime rcid: u32) s57.SpatialRef {
    return .{ .name = .{ .rcnm = VE, .rcid = rcid }, .ornt = 1 };
}

test "an edge between two depth areas has the DRVAL1 of each side" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const features = [_]s57.Feature{
        area(42, &.{.{ .code = s57.ATTR_DRVAL1, .value = "9.1" }}, &.{ edge(1), edge(2), edge(3) }),
        area(42, &.{.{ .code = s57.ATTR_DRVAL1, .value = "5.4" }}, &.{ edge(1), edge(4) }),
        area(46, &.{.{ .code = s57.ATTR_DRVAL1, .value = "9.1" }}, &.{edge(2)}),
        .{ .rcnm = 100, .rcid = 1, .prim = 2, .objl = 43, .attrs = &.{.{ .code = s57.ATTR_VALDCO, .value = "9.1" }}, .refs = &.{edge(1)} },
    };
    const out = try edges(arena.allocator(), t.allocator, &features, null);
    try t.expectEqual(Edge{ .lo = 5.4, .hi = 9.1, .valdco = 9.1, .owner = 0 }, out.get(1).?);
    // The same depth on the two sides, and an edge with one side: never a
    // safety contour.
    try t.expectEqual(@as(u32, 1), out.count());
}

test "land is the unsafe side only where the rule reads it" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const inf = std.math.inf(f64);
    const deep = [_]s57.Attr{.{ .code = s57.ATTR_DRVAL1, .value = "5" }};
    const features = [_]s57.Feature{
        area(42, &deep, &.{ edge(1), edge(2), edge(3), edge(4), edge(5) }),
        area(71, &.{}, &.{ edge(1), edge(2), edge(5) }),
        area(114, &.{}, &.{edge(2)}), // a river on the edge
        area(154, &.{}, &.{ edge(3), edge(4) }),
        .{ .rcnm = 100, .rcid = 1, .prim = 2, .objl = 122, .refs = &.{edge(4)} },
        area(42, &.{.{ .code = s57.ATTR_DRVAL1, .value = "2" }}, &.{edge(5)}),
    };
    const out = try edges(arena.allocator(), t.allocator, &features, null);
    try t.expectEqual(-inf, out.get(1).?.lo);
    try t.expect(out.get(2) == null);
    try t.expect(out.get(3) == null);
    try t.expectEqual(-inf, out.get(4).?.lo);
    try t.expectEqual(@as(f64, 2), out.get(5).?.lo); // the other depth area wins
}

test "two areas with no depth range have no safety contour between them" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const contour = s57.Feature{ .rcnm = 100, .rcid = 1, .prim = 2, .objl = 43, .refs = &.{edge(1)} };
    const none = [_]s57.Feature{ area(42, &.{}, &.{edge(1)}), area(42, &.{}, &.{edge(1)}), contour };
    try t.expectEqual(@as(u32, 0), (try edges(arena.allocator(), t.allocator, &none, null)).count());
    // Control: a range on one side gives the edge.
    const one = [_]s57.Feature{ area(42, &.{}, &.{edge(1)}), area(42, &.{.{ .code = s57.ATTR_DRVAL2, .value = "3" }}, &.{edge(1)}), contour };
    try t.expectEqual(@as(u32, 1), (try edges(arena.allocator(), t.allocator, &one, null)).count());
}
