//! The safety contour on the edges of a depth area or a dredged area. An edge
//! has it if the water on one side is safe and on the other side it is not, or
//! if a depth contour of that depth lies there.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const s57 = @import("s57");
const c = @import("common.zig");
const contour = @import("contour.zig");
const Adapted = @import("s101").adapter.Adapted;

/// Give each depth area and dredged area its edges, with what lies beside them.
/// `on` has the rows on each edge.
pub fn attach(arena: std.mem.Allocator, cell: *const s57.Cell, rows: []Adapted, on: *const std.AutoHashMapUnmanaged(u32, std.ArrayList(usize))) !void {
    for (rows, 0..) |*row, id| {
        if (!c.oneOf(row.code, &.{ "DepthArea", "DredgedArea" })) continue;
        try row.attachEdges(arena, cell);
        const edges = try arena.dupe(Adapted.BoundaryEdge, row.boundary);
        for (edges) |*edge| {
            const list = on.get(edge.rcid) orelse continue;
            edge.beside = beside(rows, list.items, id);
        }
        row.boundary = edges;
    }
}

const Kind = enum { DepthContour, DepthArea, DredgedArea, LandArea, UnsurveyedArea, Gate, Dam, ShorelineConstruction, Causeway, River, Lake, Canal, DockArea, LockBasin };

fn beside(rows: []const Adapted, list: []const usize, own: usize) Adapted.Beside {
    // The last feature of a class counts for the class.
    var last = std.EnumArray(Kind, ?usize).initFill(null);
    for (list) |i| {
        if (i == own) continue;
        if (std.meta.stringToEnum(Kind, rows[i].code)) |kind| last.set(kind, i);
    }
    var out = Adapted.Beside{};
    if (last.get(.DepthContour)) |i| {
        // A value that is no number is no depth to show. The contour has the mark of an
        // unknown object, and the depths beside the edge still count.
        out.contour = if (c.number(rows[i].root.simple, "valueOfDepthContour")) |v| v orelse 0 else |_| null;
    }
    if (last.get(.DepthArea) orelse last.get(.DredgedArea)) |i| {
        // With no depth that can be read, the water there is not safe.
        out.depth = (c.number(rows[i].root.simple, "depthRangeMinimumValue") catch null) orelse -1;
    }
    if (last.get(.LandArea) == null and last.get(.UnsurveyedArea) == null) return out;
    for ([_]Kind{ .River, .Lake, .Canal, .DockArea, .LockBasin }) |inland| if (last.get(inland) != null) return out;
    const firm = for ([_]Kind{ .LandArea, .Gate, .Dam, .ShorelineConstruction, .Causeway }) |kind| {
        if (last.get(kind)) |i| break i;
    } else return out;
    const level = c.value(rows[firm].root.simple, "waterLevelEffect");
    out.shore = level == null or c.oneOf(level.?, &.{ "1", "2", "6" });
    return out;
}

pub fn draw(out: *c.Stream, row: anytype, minimum: ?f64, s: c.Settings) c.Error!void {
    if (!@hasField(@TypeOf(row), "boundary")) return error.Unsupported;
    const safety = s.contours.safety;
    for (row.boundary) |edge| {
        const near = edge.beside;
        var unsafe = (minimum orelse -1) < safety;
        var safe = !unsafe;
        const at = near.contour != null and near.contour.? == safety;
        if (!at) {
            if (near.depth) |depth| {
                if (depth < safety) unsafe = true else safe = true;
            } else if (near.shore) unsafe = true;
        }
        if (!at and !(unsafe and safe)) continue;
        if (unsafe) try out.add("AlertReference:SafetyContour");
        try out.start("13010", 24, s.plane());
        try out.print("SpatialReference:{d}#E{s}", .{ edge.rcid, if (edge.reverse) @as([]const u8, ",false") else "" });
        try out.add(if (edge.approximate) "Dash:0,3.6;LineStyle:_simple_,5.4,0.64,DEPSC" else "LineStyle:_simple_,,0.64,DEPSC");
        try out.add("LineInstruction:_simple_");
        if (near.contour) |depth| {
            try out.start("90030", 24, s.plane());
            try out.add("LinePlacement:Relative,0.5,,true");
            try contour.label(out, depth);
        }
        try out.add("ClearGeometry;AlertReference");
    }
}
