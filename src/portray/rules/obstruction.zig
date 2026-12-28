//! An obstruction can have a sounding, a clearance alone, or neither.
//! Keep the warning at the safety contour separate from the colours of
//! the sounding at the safety depth.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const c = @import("common.zig");
const coast = @import("coast.zig");
const sounding = @import("sounding.zig");
const Danger = @import("rock.zig").Danger;
const Shape = enum { Point, Curve, Surface };
const Str = []const u8;
const simple = "LineInstruction:_simple_";
const shallow_line = "Dash:0,0.6;LineStyle:_simple_,1.8,0.64,CHBLK;" ++ simple;
const deep_line = "Dash:0,3.6;LineStyle:_simple_,5.4,0.64,CHGRD;" ++ simple;

fn floating(out: *c.Stream, shape: Shape, category: u16, measured: bool, plane: Str) c.Error!Str {
    const anchor = category == 9;
    const group: Str = if (shape != .Point or category < 8) "12410" else if (measured) "34051" else "34050";
    try out.start(group, 12, plane);
    if (shape == .Point and category < 8) try out.add("AlertReference:NavHazard");
    if (shape != .Curve) try out.add(if (anchor) "PointInstruction:ACHARE02" else "PointInstruction:FLTHAZ02");
    if (shape != .Point) {
        try out.add(if (anchor) "Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHMGD" else "Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CSTLN");
        if (category < 8) try out.add("AlertReference:NavHazard");
        try out.add(simple);
    }
    return group;
}

fn point(out: *c.Stream, d: Danger, foul: bool, safety: f64, quality: sounding.Quality) c.Error!void {
    if (d.sounding) |depth| {
        if (depth > safety) {
            try out.add("PointInstruction:DANGER02");
        } else if (!foul and d.exposed()) {
            return out.add("PointInstruction:OBSTRN11");
        } else {
            try out.add(if (!foul and (d.level == 4 or d.level == 5)) "PointInstruction:DANGER03" else "PointInstruction:DANGER01");
        }
        try sounding.draw(out, depth, safety, quality);
    } else {
        try out.add(switch (if (foul) @as(u16, 0) else d.level) {
            1, 2 => "PointInstruction:OBSTRN11",
            4, 5 => "PointInstruction:OBSTRN03",
            else => "PointInstruction:OBSTRN01",
        });
    }
}

fn surface(out: *c.Stream, d: Danger, foul: bool, isolated: bool, safety: f64) c.Error!void {
    if (isolated) {
        try out.add("ColorFill:DEPVS;AreaFillReference:FOULAR01;" ++ shallow_line);
    } else if (d.sounding) |depth| {
        try out.add(if (depth <= safety) shallow_line else deep_line);
    } else if (foul) {
        try out.add("AreaFillReference:FOULAR01;" ++ shallow_line);
    } else {
        try out.add(switch (d.level) {
            1, 2 => "ColorFill:CHBRN;LineStyle:_simple_,,0.64,CSTLN;" ++ simple,
            4 => "ColorFill:DEPIT;Dash:0,3.6;LineStyle:_simple_,5.4,0.64,CSTLN;" ++ simple,
            else => "ColorFill:DEPVS;" ++ shallow_line,
        });
    }
}

pub fn draw(out: *c.Stream, id: usize, row: anytype, ctx: c.Settings) c.Error!void {
    const shape = std.meta.stringToEnum(Shape, row.primitive) orelse return error.Unsupported;
    const attrs = row.root.simple;
    try c.checkFor("Obstruction", attrs, &.{ "waterLevelEffect", "categoryOfObstruction", "valueOfSounding", "defaultClearanceDepth", "surroundingDepth", "expositionOfSounding", "qualityOfHorizontalMeasurement", "qualityOfVerticalMeasurement", "techniqueOfVerticalMeasurement", "status" });
    const notes = try c.Annotations.read(row.code, row.root, ctx.preferred_language, &.{});
    if (!std.math.isFinite(ctx.safety_depth) or !std.math.isFinite(ctx.contours.safety)) return error.Unsupported;
    const category = try c.code(attrs, "categoryOfObstruction") orelse 0;
    const level = try c.code(attrs, "waterLevelEffect") orelse 0;
    const plane: Str = if (shape == .Surface) "UnderRadar" else ctx.plane();
    const measured = c.value(attrs, "valueOfSounding") != null;
    const floating_category = category >= 8 and category <= 10;
    var group: Str = undefined;
    if (category == 21 or category == 23) {
        if (shape == .Curve or (shape == .Surface and category == 21)) return c.unknown(out, row, ctx);
        try out.scale(attrs, ctx);
        group = if (shape == .Surface) "12410" else if (category == 21) "14020" else "34050";
        try out.start(group, 12, plane);
        try out.add(if (category == 21) "AlertReference:NavHazard;PointInstruction:VOLCANO01" else if (shape == .Point) "PointInstruction:VEGATN04P" else "Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CSTLN;" ++ simple ++ ";LinePlacement:Relative,0.5;AreaFillReference:VEGATN04");
    } else if (level == 7 or floating_category) {
        try out.scale(attrs, ctx);
        group = try floating(out, shape, if (floating_category) category else 0, measured, plane);
    } else {
        const d = try Danger.read("Obstruction", attrs);
        // The ring of the sounding is for a quality of the whole position.
        // One doubtful edge of several marks the area and not its depth.
        const q = try sounding.Quality.fromAttributes(attrs);
        const approximate = q.approximate or ctx.mixed_accuracy;
        try out.scale(attrs, ctx);
        try out.start("34050", 12, plane);
        const alert = try d.beginAlert(out, ctx);
        group = alert orelse "34050";
        const isolated = alert != null and !d.exposed();
        const foul = category == 6;
        if (shape == .Point) {
            if (!isolated) try point(out, d, foul, ctx.safety_depth, q);
        } else if (shape == .Surface) {
            try surface(out, d, foul, isolated, ctx.safety_depth);
        } else {
            const doubtful = if (isolated) "LineInstruction:LOWACC41" else "LineInstruction:LOWACC31";
            const good = if (!isolated and d.sounding != null and d.sounding.? > ctx.safety_depth) deep_line else shallow_line;
            if (ctx.mixed_accuracy) try coast.edgeLines(out, row, doubtful, good) else {
                try out.print("SpatialReference:{d}#C", .{id});
                try out.add(if (approximate) doubtful else good);
                try out.add("ClearGeometry");
            }
        }
        if (isolated) {
            if (shape == .Curve) try out.add("LinePlacement:Relative,0.5");
            try out.add("PointInstruction:ISODGR01");
        } else if (shape != .Point) {
            if (d.sounding) |v| try sounding.drawAt(out, v, ctx.safety_depth, q, if (shape == .Curve) .line else .point);
        }
        if (approximate and shape != .Curve) try out.print("ViewingGroup:{s},90011;PointInstruction:LOWACC01", .{group});
        // Simplified point symbols keep the feature's annotations in
        // their original group even when the danger itself moves.
        if (shape == .Point and ctx.simplified_symbols) group = "34050";
    }
    if (notes.name) |name| try out.pointName(name, group);
    try out.information(group, ctx, notes);
}

test "obstruction: the contour controls the warning and the safety depth controls the digits" {
    const Pair = struct { name: []const u8, value: []const u8 };
    const Node = struct { simple: []const Pair };
    const Child = struct { code: []const u8, nodes: []const Node };
    const cfg = c.Settings{ .shared_edges = false, .shallow_water_dangers = false, .radar_overlay = true, .simplified_symbols = true, .safety_depth = 4, .contours = .{ .shallow = 2, .safety = 10, .deep = 30, .four_shades = true } };
    var attrs = [_]Pair{
        .{ .name = "waterLevelEffect", .value = "3" },
        .{ .name = "surroundingDepth", .value = "3" },
        .{ .name = "valueOfSounding", .value = "5" },
    };
    const children = [_]Child{.{ .code = "information", .nodes = &.{
        .{ .simple = &.{.{ .name = "fileReference", .value = "note.txt" }} },
        .{ .simple = &.{.{ .name = "text", .value = "notes" }} },
        .{ .simple = &.{.{ .name = "text", .value = "again" }} },
    } }};
    var out = c.Stream{};
    const empty: []const Child = &.{};
    try draw(&out, 17, .{ .code = "Obstruction", .primitive = "Curve", .root = .{ .simple = &attrs, .children = empty } }, cfg);
    try std.testing.expectEqualStrings("ViewingGroup:34050;DrawingPriority:12;DisplayPlane:OverRadar;AlertReference:NavHazard;SpatialReference:17#C;Dash:0,3.6;LineStyle:_simple_,5.4,0.64,CHGRD;LineInstruction:_simple_;ClearGeometry;LinePlacement:Relative,0.5;PointInstruction:SOUNDG15", out.slice());
    out.len = 0;
    attrs[1].value = "10";
    try draw(&out, 17, .{ .code = "Obstruction", .primitive = "Point", .root = .{ .simple = &attrs, .children = &children } }, cfg);
    try std.testing.expect(std.mem.indexOf(u8, out.slice(), "ViewingGroup:14010;DrawingPriority:24;DisplayPlane:OverRadar;ScaleMinimum:2147483647;PointInstruction:ISODGR01") != null);
    try std.testing.expect(std.mem.endsWith(u8, out.slice(), "ViewingGroup:34050,90020;DrawingPriority:24;PointInstruction:INFORM01;DisplayPlane:OverRadar;ViewingGroup:34050,90021;DrawingPriority:24;PointInstruction:INFORM01"));
    try std.testing.expectEqual(2, std.mem.count(u8, out.slice(), "PointInstruction:INFORM01"));
    out.len = 0;
    try draw(&out, 17, .{ .code = "Obstruction", .primitive = "Surface", .root = .{ .simple = &attrs, .children = empty } }, cfg);
    try std.testing.expect(std.mem.indexOf(u8, out.slice(), "ColorFill:DEPVS;AreaFillReference:FOULAR01") != null);
    try std.testing.expect(std.mem.endsWith(u8, out.slice(), "LineInstruction:_simple_;PointInstruction:ISODGR01"));
    out.len = 0;
    attrs[1].value = "3";
    var mixed = cfg;
    mixed.mixed_accuracy = true;
    try draw(&out, 17, .{ .code = "Obstruction", .primitive = "Surface", .root = .{ .simple = &attrs, .children = empty } }, mixed);
    try std.testing.expect(std.mem.endsWith(u8, out.slice(), "LocalOffset:0.0,0.0;PointInstruction:SOUNDG15;LocalOffset:0.0,0.0;ViewingGroup:34050,90011;PointInstruction:LOWACC01"));
}
