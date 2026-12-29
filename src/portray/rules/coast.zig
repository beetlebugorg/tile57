//! Natural shorelines, built shorelines and marks for turbulent water.
//! One edge reference is only valid for a boundary of uniform quality.
//! Each mixed boundary uses its original directed edge references.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const c = @import("common.zig");
pub const Kind = enum { Coastline, ShorelineConstruction, WaterTurbulence };
const span = @import("span.zig");
const Shape = enum { Point, Curve, Surface };
const dashed = "Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CSTLN;LineInstruction:_simple_";
const low = "LineInstruction:LOWACC21";

pub const coast_line = "LineStyle:_simple_,,0.32,CSTLN;LineInstruction:_simple_";

const radar_line = "LineStyle:_simple_,,0.96,CHMGF;LineInstruction:_simple_";

pub fn boundaryLine(out: *c.Stream, row: anytype, good: []const u8) c.Error!void {
    return edgeLines(out, row, low, good);
}

/// Each edge of a line or an area by itself, as its position is doubtful or not.
pub fn edgeLines(out: *c.Stream, row: anytype, doubtful: []const u8, good: []const u8) c.Error!void {
    if (!@hasField(@TypeOf(row), "boundary") or row.boundary.len == 0) return error.Unsupported;
    for (row.boundary) |edge| {
        try out.print("SpatialReference:{d}#E{s}", .{ edge.rcid, if (edge.reverse) @as([]const u8, ",false") else "" });
        try out.add(if (edge.approximate) doubtful else good);
        try out.add("ClearGeometry");
    }
}

pub fn draw(out: *c.Stream, kind: Kind, id: usize, row: anytype, ctx: c.Settings) c.Error!void {
    const shape = std.meta.stringToEnum(Shape, row.primitive) orelse return error.Unsupported;
    const a = row.root.simple;
    const notes = try c.Annotations.read(row.code, row.root, ctx.preferred_language, if (kind == .ShorelineConstruction) &span.complexes else &.{});
    if (kind == .WaterTurbulence) {
        try c.checkFor(@tagName(kind), a, &.{"categoryOfWaterTurbulence"});
        try out.scale(a, ctx);
        try out.start("33040", if (shape == .Point) 9 else 12, if (shape == .Surface) "UnderRadar" else ctx.plane());
        const symbol = "PointInstruction:WATTUR02";
        if (shape != .Curve) try out.add(symbol);
        if (shape != .Point) try out.add("Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHGRD;LineInstruction:_simple_");
        if (shape == .Curve) try out.add(symbol);
        if (notes.name) |name| try out.pointName(name, "33040");
        return out.information("33040", ctx, notes);
    }
    const q = try c.code(a, "qualityOfHorizontalMeasurement") orelse 0;
    if (q > 11) return error.Unsupported;
    const approx = q >= 2 and q <= 9;
    if (kind == .Coastline) {
        if (shape != .Curve) return error.Unsupported;
        try c.checkFor(@tagName(kind), a, &.{ "categoryOfCoastline", "radarConspicuous", "qualityOfHorizontalMeasurement" });
        const cat = try c.code(a, "categoryOfCoastline") orelse 0;
        const good = if (try c.flag(a, "radarConspicuous")) radar_line else coast_line;
        try out.start("12410", 21, ctx.plane());
        switch (cat) {
            6, 7, 8, 10 => try out.add(dashed),
            else => {
                if (ctx.mixed_accuracy) try boundaryLine(out, row, good) else {
                    try out.print("SpatialReference:{d}#C", .{id});
                    try out.add(if (approx) low else good);
                    try out.add("ClearGeometry");
                }
            },
        }
        if (notes.name) |name| try out.pointName(name, "12410");
    } else {
        try c.checkFor(@tagName(kind), a, &.{ "categoryOfShorelineConstruction", "waterLevelEffect", "condition", "qualityOfHorizontalMeasurement" });
        try out.scale(a, ctx);
        try out.add("AlertReference:SafetyContour");
        try out.start("12410", if (shape == .Point) 24 else 21, if (shape == .Surface) "UnderRadar" else ctx.plane());
        if (shape == .Point) {
            try out.add("PointInstruction:MORFAC03");
            if (approx) try out.add("ViewingGroup:12410,90011;PointInstruction:LOWACC01");
        } else {
            const condition = try c.code(a, "condition") orelse 0;
            const cat = try c.code(a, "categoryOfShorelineConstruction") orelse 0;
            const level = try c.code(a, "waterLevelEffect") orelse 0;
            const thick = switch (cat) {
                6, 15, 16, 22 => true,
                else => false,
            };
            const good: []const u8 = if (condition == 1 or condition == 2) dashed else if (thick) "LineStyle:_simple_,,1.28,CSTLN;LineInstruction:_simple_" else if (level == 3 or level == 4) "Dash:0,3.6;LineStyle:_simple_,5.4,0.64,CSTLN;LineInstruction:_simple_" else "LineStyle:_simple_,,0.64,CSTLN;LineInstruction:_simple_";
            if (ctx.mixed_accuracy) try boundaryLine(out, row, good) else {
                try out.print("SpatialReference:{d}#{s}", .{ id, if (shape == .Surface) @as([]const u8, "exterior") else "C" });
                try out.add(if (approx) low else good);
                try out.add("ClearGeometry");
            }
        }
        const clearances = try span.Clearances.read(row.code, row.root.children);
        const name = notes.name orelse "";
        if (name.len != 0 or clearances.horizontal()) {
            try out.add("TextAlignVertical:Center");
            try out.add(if (shape == .Point) "LocalOffset:0,-3.51" else "LocalOffset:0,0");
            try out.add("TextAlignHorizontal:Center;FontColor:CHBLK");
            try out.named("26", "12410", 9, "", name);
            try clearances.draw(out, "12410", .line("0", @as(u8, @intFromBool(shape == .Point)) + @intFromBool(name.len != 0)));
        }
    }
    try out.information("12410", ctx, notes);
}

test "mixed boundaries preserve order, direction and the quality of each edge" {
    const Edge = struct { rcid: u32, reverse: bool = false, approximate: bool = false };
    const edges = [_]Edge{ .{ .rcid = 5, .approximate = true }, .{ .rcid = 7, .reverse = true } };
    var out = c.Stream{};
    try boundaryLine(&out, .{ .boundary = edges[0..] }, "LineInstruction:TEST");
    try std.testing.expectEqualStrings("SpatialReference:5#E;LineInstruction:LOWACC21;ClearGeometry;SpatialReference:7#E,false;LineInstruction:TEST;ClearGeometry", out.slice());
}
