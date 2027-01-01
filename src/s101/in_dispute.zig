//! The part of a zone that is in dispute is a zone of its own.
//!
//! S-57 says it with a caution area over the part, whose note is "In dispute". S-101 has
//! the attribute inDispute on the zone. So S-65 Annex B 11.2.1, 11.2.4, 11.2.5, and
//! 11.2.8 cut the zone at the caution area. This is a step after the parse, so that each
//! part is a feature with its own geometry. The adapter then gives inDispute to the
//! parts under the caution area, and leaves the caution area out.
//!
//! A chart that has its zones cut already stays as it is.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT

const std = @import("std");
const s57 = @import("s57");
const boolean = @import("geometry").boolean;
const Allocator = std.mem.Allocator;
const Pt = boolean.Pt;

const CTNARE: u16 = 27;
/// ADMARE, CONZNE, EXEZNE, TESARE.
const zones = [_]u16{ 1, 31, 50, 135 };
/// A corner that the cut makes is at a whole coordinate, so it can be this far from the
/// line that it is on, in units of 1e-7 degrees.
const NEAR = 2;

pub fn isZone(f: s57.Feature) bool {
    return f.prim == 3 and std.mem.indexOfScalar(u16, &zones, f.objl) != null;
}

/// True for the caution area that says it. The note must be the whole text.
pub fn isMark(f: s57.Feature) bool {
    if (f.objl != CTNARE or f.prim != 3) return false;
    const note = f.attr(s57.ATTR_INFORM) orelse return false;
    return std.ascii.eqlIgnoreCase(std.mem.trim(u8, note, " \t\r\n"), "In dispute");
}

/// The most looks for a piece of a limit that the chart does not draw, in one chart.
const MAX_LOOKS = 100_000_000;

pub fn cut(cell: *s57.Cell) !void {
    // The cell changes only at the end, so its zones are all whole here.
    cutZones(cell) catch |e| return if (e != error.CannotCut) e;
}

/// error.CannotCut: the chart has no free number for a new record, or its zones have so
/// many pieces that the cut takes too long.
fn cutZones(cell: *s57.Cell) !void {
    var any_zone = false;
    var any_mark = false;
    for (cell.features) |f| {
        if (isZone(f)) any_zone = true;
        if (isMark(f)) any_mark = true;
    }
    if (!any_zone or !any_mark) return;

    var scratch = std.heap.ArenaAllocator.init(cell.nodes.allocator);
    defer scratch.deinit();
    const a = scratch.allocator();
    var marks = std.ArrayList(boolean.Polygon).empty;
    for (cell.features) |f| {
        if (isMark(f)) try marks.append(a, try polygonOf(a, cell, f));
    }
    const disputed = boolean.unionAll(a, marks.items) catch |e| return tooComplex(e);

    var to = Records{ .cell = cell };
    for (cell.features) |f| to.feature_id = @max(to.feature_id, f.rcid);
    for (cell.vectors) |v| to.vector_id = @max(to.vector_id, v.rcid);
    try to.features.appendSlice(a, cell.features);
    for (cell.features, 0..) |f, i| {
        if (!isZone(f)) continue;
        const zone = try polygonOf(a, cell, f);
        const under = boolean.compute(a, zone, disputed, .intersect) catch |e| {
            try tooComplex(e);
            continue;
        };
        if (under.len == 0) continue;
        const rest = boolean.compute(a, zone, disputed, .diff) catch |e| {
            try tooComplex(e);
            continue;
        };
        if (rest.len == 0) continue;
        const hidden = try Hidden.of(a, cell, f);
        // The object keeps its identity and its place in the list.
        to.features.items[i].refs = try to.edges(a, rest, hidden);
        var part = f;
        part.rcid = try next(&to.feature_id);
        part.foid = 0;
        part.frefs = &.{};
        part.refs = try to.edges(a, under, hidden);
        try to.features.append(a, part);
    }
    if (to.features.items.len == cell.features.len) return;
    try to.finish();
}

/// A zone with too many crossings stays whole. The chart opens.
fn tooComplex(e: anyerror) error{OutOfMemory}!void {
    if (e == error.OutOfMemory) return error.OutOfMemory;
}

fn next(id: *u32) !u32 {
    id.* = std.math.add(u32, id.*, 1) catch return error.CannotCut;
    return id.*;
}

fn polygonOf(a: Allocator, cell: *const s57.Cell, f: s57.Feature) !boolean.Polygon {
    const parts = try cell.areaGeometryParts(a, f);
    const out = try a.alloc([]const Pt, parts.len);
    for (parts, out) |ring, *o| {
        const n = ring.len - @intFromBool(ring.len > 1 and std.meta.eql(ring[0], ring[ring.len - 1]));
        const pts = try a.alloc(Pt, n);
        for (ring[0..n], pts) |p, *q| q.* = .{ .x = p.lon_e7, .y = p.lat_e7 };
        o.* = pts;
    }
    return out;
}

/// The pieces of the limit of a zone that the chart does not draw: the ones on the edge of
/// the chart, and the ones on the coast.
const Hidden = struct {
    lines: []const [2]Pt,

    fn of(a: Allocator, cell: *const s57.Cell, f: s57.Feature) !Hidden {
        var out = std.ArrayList([2]Pt).empty;
        for (f.refs) |ref| {
            if (ref.name.rcnm != s57.RCNM_VE) continue;
            if (ref.mask != 1 and ref.usag != 3 and !cell.coast_edges.contains(ref.name.rcid)) continue;
            const pts = try cell.edgeCoordsRaw(a, ref.name.rcid, 1);
            if (pts.len < 2) continue;
            for (pts[0 .. pts.len - 1], pts[1..]) |p, q|
                try out.append(a, .{ .{ .x = p.lon_e7, .y = p.lat_e7 }, .{ .x = q.lon_e7, .y = q.lat_e7 } });
        }
        return .{ .lines = out.items };
    }

    fn has(self: Hidden, p: Pt, q: Pt) bool {
        for (self.lines) |l| if (isNear(l, p) and isNear(l, q)) return true;
        return false;
    }

    fn isNear(l: [2]Pt, p: Pt) bool {
        if (p.x < @min(l[0].x, l[1].x) - NEAR or p.x > @max(l[0].x, l[1].x) + NEAR) return false;
        if (p.y < @min(l[0].y, l[1].y) - NEAR or p.y > @max(l[0].y, l[1].y) + NEAR) return false;
        const dx: f64 = @floatFromInt(l[1].x - l[0].x);
        const dy: f64 = @floatFromInt(l[1].y - l[0].y);
        const area: f64 = @floatFromInt(@abs(boolean.signedArea(l[0], l[1], p)));
        return area <= NEAR * std.math.hypot(dx, dy);
    }
};

/// The records that the cut adds. The cell gets them at the end, all together.
const Records = struct {
    cell: *s57.Cell,
    feature_id: u32 = 0,
    vector_id: u32 = 0,
    looks: u64 = 0,
    features: std.ArrayList(s57.Feature) = .empty,
    vectors: std.ArrayList(s57.VectorRecord) = .empty,

    fn edges(self: *Records, a: Allocator, rings: []const []const Pt, hidden: Hidden) ![]const s57.SpatialRef {
        var refs = std.ArrayList(s57.SpatialRef).empty;
        for (rings) |ring| {
            const n = ring.len;
            self.looks += @as(u64, n) * hidden.lines.len;
            if (self.looks > MAX_LOOKS) return error.CannotCut;
            const hides = try a.alloc(bool, n);
            for (hides, 0..) |*h, i| h.* = hidden.has(ring[i], ring[(i + 1) % n]);
            // An edge goes on while its pieces are all hidden or all drawn.
            var start: usize = 0;
            while (start < n and hides[start] == hides[(start + n - 1) % n]) start += 1;
            const parted = start < n;
            if (!parted) start = 0;
            const first = try self.node(a, ring[start]);
            var begin = first;
            var i: usize = 0;
            while (i < n) {
                const hide = hides[(start + i) % n];
                var j = i + 1;
                while (j < n and hides[(start + j) % n] == hide) j += 1;
                const end = if (j == n) first else try self.node(a, ring[(start + j) % n]);
                const keep = self.cell.arena.allocator();
                const inner = try keep.alloc(s57.LonLat, j - i - 1);
                for (inner, i + 1..) |*p, k| p.* = lonLat(ring[(start + k) % n]);
                const id = try next(&self.vector_id);
                try self.vectors.append(a, .{ .rcnm = s57.RCNM_VE, .rcid = id, .points = inner, .soundings = &.{}, .begin_node = begin, .end_node = end });
                try refs.append(a, .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = id }, .ornt = 1, .usag = 1, .mask = if (hide) 1 else 2 });
                begin = end;
                i = j;
            }
        }
        return self.cell.arena.allocator().dupe(s57.SpatialRef, refs.items);
    }

    fn node(self: *Records, a: Allocator, p: Pt) !u32 {
        const id = try next(&self.vector_id);
        const at = try self.cell.arena.allocator().dupe(s57.LonLat, &.{lonLat(p)});
        try self.vectors.append(a, .{ .rcnm = s57.RCNM_VC, .rcid = id, .points = at, .soundings = &.{} });
        return id;
    }

    fn finish(self: *Records) !void {
        const cell = self.cell;
        const keep = cell.arena.allocator();
        const vectors = try std.mem.concat(keep, s57.VectorRecord, &.{ cell.vectors, self.vectors.items });
        const features = try keep.dupe(s57.Feature, self.features.items);
        try cell.nodes.ensureUnusedCapacity(@intCast(self.vectors.items.len));
        try cell.edges.ensureUnusedCapacity(@intCast(self.vectors.items.len));
        for (self.vectors.items, cell.vectors.len..) |v, i| {
            if (v.rcnm == s57.RCNM_VE)
                cell.edges.putAssumeCapacity(v.rcid, i)
            else
                cell.nodes.putAssumeCapacity((@as(u64, v.rcnm) << 32) | v.rcid, v.points[0]);
        }
        cell.vectors = vectors;
        cell.features = features;
    }
};

fn lonLat(p: Pt) s57.LonLat {
    return .{ .lon_e7 = @intCast(p.x), .lat_e7 = @intCast(p.y) };
}

const t = std.testing;

fn corner(x: i32, y: i32) s57.LonLat {
    return .{ .lon_e7 = x * 1000, .lat_e7 = y * 1000 };
}

/// A chart with a zone of 4000 by 4000 and a caution area with `note` over its west half.
/// Edge 1 is the west side of the zone, which the chart does not draw. Edge 2 is the rest.
fn testCell(note: []const u8) !s57.Cell {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    errdefer arena.deinit();
    const a = arena.allocator();
    const vectors = try a.dupe(s57.VectorRecord, &.{
        .{ .rcnm = s57.RCNM_VC, .rcid = 1, .points = try a.dupe(s57.LonLat, &.{corner(0, 0)}), .soundings = &.{} },
        .{ .rcnm = s57.RCNM_VC, .rcid = 2, .points = try a.dupe(s57.LonLat, &.{corner(0, 4000)}), .soundings = &.{} },
        .{ .rcnm = s57.RCNM_VE, .rcid = 1, .points = &.{}, .soundings = &.{}, .begin_node = 1, .end_node = 2 },
        .{ .rcnm = s57.RCNM_VE, .rcid = 2, .points = try a.dupe(s57.LonLat, &.{ corner(4000, 4000), corner(4000, 0) }), .soundings = &.{}, .begin_node = 2, .end_node = 1 },
        .{ .rcnm = s57.RCNM_VE, .rcid = 3, .points = try a.dupe(s57.LonLat, &.{ corner(2000, 4000), corner(2000, 0) }), .soundings = &.{}, .begin_node = 2, .end_node = 1 },
    });
    const Edge = struct {
        fn ref(id: u32, mask: u8) s57.SpatialRef {
            return .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = id }, .ornt = 1, .usag = 1, .mask = mask };
        }
    };
    const features = try a.dupe(s57.Feature, &.{
        .{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 135, .foid = 7, .refs = try a.dupe(s57.SpatialRef, &.{ Edge.ref(1, 1), Edge.ref(2, 2) }) },
        .{ .rcnm = 100, .rcid = 2, .prim = 3, .objl = CTNARE, .foid = 8, .refs = try a.dupe(s57.SpatialRef, &.{ Edge.ref(1, 2), Edge.ref(3, 2) }), .attrs = try a.dupe(s57.Attr, &.{.{ .code = s57.ATTR_INFORM, .value = try a.dupe(u8, note) }}) },
    });
    return s57.assemble(t.allocator, &arena, .{ .params = .{}, .dsid = .{}, .applied = 0, .vectors = vectors, .features = features });
}

fn holds(cell: *const s57.Cell, a: Allocator, f: s57.Feature, x: i32, y: i32) !bool {
    const p = corner(x, y);
    return s57.pointInRingsEvenOdd(p.lon(), p.lat(), try cell.areaGeometryParts(a, f));
}

test "S-65 11.2.8: a zone is cut at the part that is in dispute" {
    var scratch = std.heap.ArenaAllocator.init(t.allocator);
    defer scratch.deinit();
    const a = scratch.allocator();
    var cell = try testCell("In dispute");
    defer cell.deinit();
    try cut(&cell);
    try t.expectEqual(3, cell.features.len);
    const rest = cell.features[0];
    const under = cell.features[2];
    try t.expectEqual(7, rest.foid);
    try t.expect(try holds(&cell, a, rest, 3000, 1000));
    try t.expect(!try holds(&cell, a, rest, 1000, 1000));
    try t.expect(try holds(&cell, a, under, 1000, 1000));
    try t.expect(!try holds(&cell, a, under, 3000, 1000));
    // The side that the chart does not draw stays so, and only that side.
    var masked: usize = 0;
    for (under.refs) |ref| if (ref.mask == 1) {
        masked += 1;
        for (try cell.edgeCoordsRaw(a, ref.name.rcid, 1)) |p| try t.expectEqual(0, p.lon_e7);
    };
    try t.expectEqual(1, masked);
    for (rest.refs) |ref| try t.expect(ref.mask != 1);

    const out = try @import("adapter.zig").adaptCell(a, &cell);
    try t.expectEqual(2, out.len); // the caution area says no more than the zone does
    try t.expectEqual(null, out[0].root.simpleValue("inDispute"));
    try t.expectEqualStrings("true", out[1].root.simpleValue("inDispute").?);

    // A second cut finds nothing to do.
    try cut(&cell);
    try t.expectEqual(3, cell.features.len);
}

test "a chart with no free number for a record opens with its zone whole" {
    for (0..2) |kind| {
        var cell = try testCell("In dispute");
        defer cell.deinit();
        const top = std.math.maxInt(u32);
        const features = try cell.arena.allocator().dupe(s57.Feature, cell.features);
        if (kind == 0) features[1].rcid = top else cell.vectors[0].rcid = top;
        cell.features = features;
        const refs = features[0].refs;
        try cut(&cell);
        try t.expectEqual(2, cell.features.len);
        try t.expectEqual(refs.ptr, cell.features[0].refs.ptr);
    }
}

test "S-65 11.2.8: another note cuts nothing" {
    var scratch = std.heap.ArenaAllocator.init(t.allocator);
    defer scratch.deinit();
    var cell = try testCell("Strong currents");
    defer cell.deinit();
    try cut(&cell);
    try t.expectEqual(2, cell.features.len);
    try t.expectEqual(2, (try @import("adapter.zig").adaptCell(scratch.allocator(), &cell)).len);
}
