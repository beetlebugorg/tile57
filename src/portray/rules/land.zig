//! Rules for land, named water, inland water and simple point marks.
//! Keep the display plane of a fill independent of the marks on it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const c = @import("common.zig");
const Stream = c.Stream;
const Error = c.Error;

pub const Kind = enum {
    LandArea,
    LandElevation,
    LandRegion,
    SeaAreaNamedWaterArea,
    BuiltUpArea,
    SlopingGround,
    Lake,
    River,
    Pile,
    WeedKelp,
    Seagrass,
};
const Primitive = enum { Point, Curve, Surface };

fn label(out: *Stream, name: []const u8, group: []const u8, priority: u8, offset: []const u8) Error!void {
    try out.print("LocalOffset:{s}", .{offset});
    if (!c.eq(offset, "3.51,0")) try out.add("TextAlignHorizontal:Center");
    try out.add("TextAlignVertical:Center;FontSize:10;FontColor:CHBLK");
    try out.named("26", group, priority, "", name);
}

fn elevation(out: *Stream, v: f64) Error!void {
    if (!std.math.isFinite(v) or @abs(v) > 99999) return error.Unsupported;
    const lower = @floor(@abs(v));
    const half = @abs(v) - lower;
    // The height is shown in whole metres, with ties going to even.
    const n: u32 = @intFromFloat(lower);
    const m = n + @as(u32, @intFromBool(half > 0.5 or (half == 0.5 and n % 2 == 1)));
    const sign = std.math.signbit(v);
    try out.add("ViewingGroup:28,32010;DrawingPriority:24;TextInstruction:");
    if (m < 10) try out.append(" ");
    if (m < 100 and !sign) try out.append(" ");
    if (sign) try out.append("-");
    var digits: [12]u8 = undefined;
    try out.append(std.fmt.bufPrint(&digits, "{d} m", .{m}) catch unreachable);
    try out.add("ViewingGroup:32010;DrawingPriority:12");
}

pub fn building(out: *Stream, row: anytype, s: c.Settings) Error!void {
    const prim = std.meta.stringToEnum(Primitive, row.primitive) orelse return error.Unsupported;
    if (prim == .Curve) return error.Unsupported;
    const attrs = row.root.simple;
    try c.checkFor("Building", attrs, &.{ "visualProminence", "function", "inTheWater" });
    const notes = try c.Annotations.read(row.code, row.root, s.preferred_language, &.{});
    const prominent = (try c.code(attrs, "visualProminence") orelse 0) == 1;
    const wet = try c.flag(attrs, "inTheWater");
    const functions = try c.codes(36, attrs, "function");
    const explicit_name = functions.isSet(33) and notes.name != null;
    const group: []const u8 = if (wet) "12200" else if (prominent) "22220" else "32220";
    const priority: u8 = if (wet or (prominent and prim == .Point)) 18 else 12;
    try out.scale(attrs, s);
    if (wet) try out.add("AlertReference:NavHazard");
    try out.start(group, priority, if (prim == .Point) s.plane() else "UnderRadar");
    if (prim == .Surface) {
        try out.add("ColorFill:CHBRN");
        if (explicit_name) try label(out, notes.name.?, group, priority, "0,0");
        try out.print("LineStyle:_simple_,,0.32,{s};LineInstruction:_simple_", .{if (prominent) "CHBLK" else "LANDF"});
    } else {
        const mark: []const u8 = if (explicit_name)
            "POSGEN03"
        else if (functions.isSet(20) or functions.isSet(21))
            (if (prominent) "BUIREL13" else "BUIREL01")
        else if (functions.isSet(22) or functions.isSet(23) or functions.isSet(24) or functions.isSet(25))
            (if (prominent) "BUIREL14" else "BUIREL04")
        else if (functions.isSet(26) or functions.isSet(27))
            (if (prominent) "BUIREL15" else "BUIREL05")
        else if (functions.isSet(33))
            "POSGEN03"
        else if (functions.isSet(35))
            (if (prominent) "TNKCON12" else "TNKCON02")
        else if (prominent) "BUISGL11" else "BUISGL01";
        try out.print("PointInstruction:{s}", .{mark});
        if (explicit_name) try label(out, notes.name.?, group, priority, "3.51,0");
    }
    if (!explicit_name) if (notes.name) |name| try out.pointName(name, group);
    try out.information(group, s, notes);
}

pub fn draw(out: *Stream, kind: Kind, id: usize, row: anytype, s: c.Settings) Error!void {
    const prim = std.meta.stringToEnum(Primitive, row.primitive) orelse return error.Unsupported;
    const a = row.root.simple;
    const point = prim == .Point;
    const area = prim == .Surface;
    switch (kind) {
        .LandArea => try c.checkFor(@tagName(kind), a, &.{"qualityOfHorizontalMeasurement"}),
        .LandElevation => try c.checkFor(@tagName(kind), a, &.{"elevation"}),
        .LandRegion => try c.checkFor(@tagName(kind), a, &.{"categoryOfLandRegion"}),
        .BuiltUpArea => try c.checkFor(@tagName(kind), a, &.{"inTheWater"}),
        .SlopingGround => try c.checkFor(@tagName(kind), a, &.{ "visualProminence", "radarConspicuous" }),
        else => try c.checkFor(@tagName(kind), a, &.{}),
    }
    const wet = kind == .BuiltUpArea and try c.flag(a, "inTheWater");
    const notes = try c.Annotations.read(row.code, row.root, s.preferred_language, &.{});
    const group: []const u8 = switch (kind) {
        .LandArea => "12010",
        .LandElevation, .SlopingGround => "32010",
        .SeaAreaNamedWaterArea, .LandRegion => "21060",
        .BuiltUpArea => if (wet) "12410" else "22240",
        .River => "12420",
        .Lake => "22010",
        .Pile => "12410",
        .WeedKelp, .Seagrass => "34020",
    };
    try out.scale(a, s);
    var standard_name = true;
    switch (kind) {
        .LandArea => {
            const q = try c.code(a, "qualityOfHorizontalMeasurement") orelse 0;
            if (q > 11) return error.Unsupported;
            const approximate = q >= 2 and q <= 9;
            try out.add("AlertReference:SafetyContour");
            const priority: u8 = switch (prim) {
                .Point => 12,
                .Curve => 24,
                .Surface => 3,
            };
            try out.start(group, priority, if (area) "UnderRadar" else s.plane());
            switch (prim) {
                .Point => try out.add("PointInstruction:LNDARE01"),
                .Surface => try out.add("ColorFill:LANDA"),
                .Curve => {
                    if (s.mixed_accuracy) try @import("coast.zig").boundaryLine(out, row, @import("coast.zig").coast_line) else if (approximate) try out.print("SpatialReference:{d}#C;LineInstruction:LOWACC21;ClearGeometry", .{id}) else try out.print("SpatialReference:{d}#C;LineStyle:_simple_,,0.32,CSTLN;LineInstruction:_simple_;ClearGeometry", .{id});
                },
            }
            if (notes.name) |name| {
                if (prim == .Curve) {
                    try out.add("LocalOffset:0,-3.51;TextAlignHorizontal:Center;FontSize:10;FontColor:CHBLK");
                    try out.named("26", "12010", 24, "", name);
                } else try label(out, name, group, priority, if (area) "-3.51,3.51" else "0,-3.51");
            }
            // The mark of a doubtful position stands on top of the name.
            if (point and approximate) try out.add("ViewingGroup:12010,90011;PointInstruction:LOWACC01");
            standard_name = false;
        },
        .LandElevation => {
            if (area) return error.Unsupported;
            try out.start(group, 12, s.plane());
            if (!point) try out.add("LineStyle:_simple_,,0.32,LANDF;LineInstruction:_simple_") else try out.add("PointInstruction:POSGEN04;LocalOffset:3.51,0;TextAlignVertical:Center;FontSize:10;FontColor:CHBLK");
            if (point) if (try c.number(a, "elevation")) |v| try elevation(out, v);
        },
        .LandRegion, .SeaAreaNamedWaterArea => {
            if (prim == .Curve and kind != .LandRegion) return error.Unsupported;
            const mark = point and kind == .LandRegion;
            const priority: u8 = if (mark) 12 else 9;
            try out.start(group, priority, if (mark) s.plane() else "UnderRadar");
            const category = try c.codes(13, a, "categoryOfLandRegion");
            if (area and (category.isSet(2) or category.isSet(12))) {
                try out.add("AreaFillReference:MARSHES1");
            } else {
                if (mark) try out.add("PointInstruction:POSGEN04");
                if (notes.name) |name| try label(out, name, group, priority, if (mark) "0,3.51" else "0,0");
                if (kind == .SeaAreaNamedWaterArea or (!mark and notes.name == null)) try out.add("NullInstruction");
                standard_name = false;
            }
        },
        .BuiltUpArea => {
            if (prim == .Curve) return error.Unsupported;
            if (wet) try out.add("AlertReference:SafetyContour");
            try out.start(group, 9, if (area) "UnderRadar" else s.plane());
            try out.add(if (!area) "PointInstruction:BUAARE02" else if (wet) "ColorFill:CHGRF,0.5;LineInstruction:LOWACC21" else "ColorFill:CHBRN;LineStyle:_simple_,,0.32,LANDF;LineInstruction:_simple_");
            if (notes.name) |name| try label(out, name, "22240", 9, if (area) "0,0" else "3.51,0");
            standard_name = false;
        },
        .SlopingGround => {
            if (prim == .Curve) return error.Unsupported;
            try out.start(group, 9, "UnderRadar");
            const prominent = (try c.code(a, "visualProminence") orelse 0) == 1 or try c.flag(a, "radarConspicuous");
            try out.add(if (point) (if (prominent) "PointInstruction:HILTOP11" else "PointInstruction:HILTOP01") else if (prominent) "ColorFill:CHGRD;LineStyle:_simple_,,0.32,CHBLK;LineInstruction:_simple_" else "ColorFill:LANDF;LineStyle:_simple_,,0.32,CHGRD;LineInstruction:_simple_");
        },
        .Lake, .River => {
            if (!area and !(kind == .River and prim == .Curve)) return error.Unsupported;
            try out.start(group, 6, if (area) "UnderRadar" else s.plane());
            if (area) try out.add("ColorFill:DEPVS");
            try out.add("LineStyle:_simple_,,0.32,CHBLK;LineInstruction:_simple_");
        },
        .Pile => {
            try out.add("AlertReference:NavHazard");
            try out.start(group, 15, s.plane());
            try out.add(if (point) "PointInstruction:PILPNT02" else "LineInstruction:PILPNT01");
        },
        .WeedKelp, .Seagrass => {
            if (prim == .Curve) return error.Unsupported;
            try out.start(group, 9, s.plane());
            try out.add(if (kind == .Seagrass) "PointInstruction:SEAGRASS" else "PointInstruction:WEDKLP03");
            if (area) try out.add("Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHGRF;LineInstruction:_simple_");
        },
    }
    if (standard_name) if (notes.name) |name| try out.pointName(name, group);
    try out.information(group, s, notes);
}

test "heights are right aligned, preserve negative zero and round ties to even" {
    const t = std.testing;
    var out = Stream{};
    for ([_]f64{ 2.5, 3.5, -0.25, -12.65, 5431 }, [_][]const u8{ "  2", "  4", " -0", "-13", "5431" }) |v, text| {
        out.len = 0;
        try elevation(&out, v);
        const start = std.mem.indexOf(u8, out.slice(), "TextInstruction:").? + "TextInstruction:".len;
        try t.expectEqualStrings(text, out.slice()[start .. start + text.len]);
    }
}

test "the mark of a doubtful position comes after the name of the land" {
    const Pair = struct { name: []const u8, value: []const u8 };
    const Node = struct { simple: []const Pair };
    const Child = struct { code: []const u8, nodes: []const Node };
    const attrs = [_]Pair{.{ .name = "qualityOfHorizontalMeasurement", .value = "4" }};
    const names = [_]Pair{ .{ .name = "language", .value = "eng" }, .{ .name = "nameUsage", .value = "1" }, .{ .name = "name", .value = "Rock" } };
    const children = [_]Child{.{ .code = "featureName", .nodes = &.{.{ .simple = &names }} }};
    var out = Stream{};
    try draw(&out, .LandArea, 0, .{ .code = "LandArea", .root = .{ .simple = &attrs, .children = &children }, .primitive = "Point" }, .{ .contours = .{ .shallow = 2, .safety = 10, .deep = 30, .four_shades = true }, .shared_edges = false });
    try std.testing.expect(std.mem.endsWith(u8, out.slice(), "TextInstruction:Rock;ViewingGroup:12010;DrawingPriority:12;ViewingGroup:12010,90011;PointInstruction:LOWACC01"));
}

test "a named station in the water keeps its hazard group and priority" {
    const Pair = struct { name: []const u8, value: []const u8 };
    const Node = struct { simple: []const Pair };
    const Child = struct { code: []const u8, nodes: []const Node };
    const attrs = [_]Pair{ .{ .name = "inTheWater", .value = "true" }, .{ .name = "function", .value = "20,33" } };
    const names = [_]Pair{ .{ .name = "language", .value = "eng" }, .{ .name = "nameUsage", .value = "1" }, .{ .name = "name", .value = "Wharf" } };
    const children = [_]Child{.{ .code = "featureName", .nodes = &.{ .{ .simple = &names }, .{ .simple = &.{} } } }};
    const row = .{ .code = "LandArea", .root = .{ .simple = &attrs, .children = &children }, .primitive = "Point" };
    var stream = Stream{};
    try building(&stream, row, .{ .contours = .{ .shallow = 2, .safety = 10, .deep = 30, .four_shades = true }, .shared_edges = false });
    try std.testing.expectEqualStrings("AlertReference:NavHazard;ViewingGroup:12200;DrawingPriority:18;DisplayPlane:UnderRadar;PointInstruction:POSGEN03;LocalOffset:3.51,0;TextAlignVertical:Center;FontSize:10;FontColor:CHBLK;ViewingGroup:26,12200;DrawingPriority:24;TextInstruction:Wharf;ViewingGroup:12200;DrawingPriority:18", stream.slice());
}
