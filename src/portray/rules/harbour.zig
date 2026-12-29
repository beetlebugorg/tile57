//! Harbour structures, minor aids, land cover and chart extents.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const c = @import("common.zig");
const span = @import("span.zig");
const topmark = @import("aids.zig").topmark;
const Stream = c.Stream;
const Error = c.Error;
const Str = []const u8;

pub const Kind = enum {
    Dolphin,
    FogSignal,
    MooringBuoy,
    IceArea,
    DataCoverage,
    Pontoon,
    Retroreflector,
    UnsurveyedArea,
    HarbourAreaAdministrative,
    SoundingDatum,
    VerticalDatumOfData,
    ProductionStorageArea,
    Canal,
    DryDock,
    LogPond,
    Hulk,
    SmallCraftFacility,
    PylonBridgeSupport,
    CoastGuardStation,
    HarbourFacility,
    OffshorePlatform,
    RadarTransponderBeacon,
    RadioStation,
    DistanceMark,
    AirportAirfield,
    Runway,
    Railway,
    Dyke,
    SlopeTopline,
    Sandwave,
    FoulGround,
    OilBarrier,
};

const Primitive = enum { Point, Curve, Surface };
const Hazard = enum { none, navigation, contour };

const Style = struct {
    group: Str,
    priority: u8,
    commands: Str,
    hazard: Hazard = .none,
    radar: bool = false,
    scale: bool = true,
};

fn point(group: Str, priority: u8, commands: Str, hazard: Hazard) Style {
    return .{ .group = group, .priority = priority, .commands = commands, .hazard = hazard, .radar = true };
}

const pier = "LineStyle:_simple_,,0.64,CSTLN;LineInstruction:_simple_";
const edge = "LineStyle:_simple_,,0.32,CHBLK;LineInstruction:_simple_";
const dashed = "Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHBLK;LineInstruction:_simple_";
const works = "Dash:0,3.6;LineStyle:_simple_,5.4,0.32,LANDF;LineInstruction:_simple_";

/// A prominent plant, tank farm or wind farm has its own group and symbol.
fn production(shape: Primitive, category: u16, prominent: bool) Error!Style {
    const stands_out = prominent and (category == 5 or category == 8 or category == 9);
    return .{
        .group = if (stands_out) "22220" else "32270",
        .priority = 12,
        .radar = shape == .Point,
        .commands = switch (shape) {
            .Point => switch (category) {
                5 => if (prominent) "PointInstruction:FLASTK11" else "PointInstruction:FLASTK01",
                6 => "PointInstruction:TMBYRD01",
                8 => if (prominent) "PointInstruction:TNKCON12" else "PointInstruction:TNKCON02",
                9 => if (prominent) "PointInstruction:WIMCON11" else "PointInstruction:WIMCON01",
                else => "PointInstruction:PRDINS02",
            },
            .Surface => if (stands_out) switch (category) {
                5 => "PointInstruction:RFNERY11;" ++ dashed,
                8 => "PointInstruction:TNKFRM11;" ++ dashed,
                else => "PointInstruction:WNDFRM61;" ++ dashed,
            } else productionArea(category),
            .Curve => return error.Unsupported,
        },
    };
}

fn productionArea(category: u16) Str {
    return switch (category) {
        1 => "PointInstruction:QUARRY01;" ++ works,
        5 => "PointInstruction:RFNERY01;" ++ works,
        6 => "PointInstruction:TMBYRD01;" ++ works,
        8 => "PointInstruction:TNKFRM01;" ++ works,
        9 => "PointInstruction:WNDFRM51;" ++ works,
        else => works,
    };
}

fn style(kind: Kind, shape: Primitive, value: u16, s: c.Settings) Error!Style {
    if (kind == .HarbourFacility and shape != .Curve) return .{
        .group = "32410",
        .priority = 12,
        .radar = shape == .Point,
        .commands = switch (value) {
            1 => "PointInstruction:ROLROL01",
            4 => "PointInstruction:HRBFAC09",
            5 => "PointInstruction:SMCFAC02",
            else => "PointInstruction:CHINFO07",
        },
    };
    if (shape == .Point) return switch (kind) {
        .FoulGround => .{ .group = "34050", .priority = 12, .commands = "PointInstruction:FOULGND1" },
        .OffshorePlatform => point("12210", 15, "PointInstruction:OFSPLF01", .navigation),
        .RadioStation => point("38010", 12, if (value == 10) "PointInstruction:DRFSTA02" else "PointInstruction:RDOSTA02", .none),
        .RadarTransponderBeacon => point("27210", 18, "PointInstruction:RTPBCN02", .none),
        .DistanceMark => point("27030", 21, if (value == 1) "PointInstruction:DISMAR07" else "PointInstruction:DISMAR06", .none),
        .AirportAirfield => point("32240", 12, if (value == 3 or value == 4) "PointInstruction:HELIPD02" else "PointInstruction:AIRARE02", .none),
        .Sandwave => point("24010", 12, "PointInstruction:SNDWAV02", .none),
        .Dolphin => point("12410", 18, if (value == 2) "PointInstruction:MORFAC04" else "PointInstruction:MORFAC03", .navigation),
        .PylonBridgeSupport => point("12210", 24, "PointInstruction:POSGEN03", .navigation),
        .LogPond => point("34050", 12, "PointInstruction:FLTHAZ02", .navigation),
        .MooringBuoy => point("27010", 24, switch (if (s.simplified_symbols) @as(u16, 0) else value) {
            3 => "PointInstruction:BOYMOR01",
            6 => "PointInstruction:BOYMOR03",
            else => "PointInstruction:BOYMOR11",
        }, .navigation),
        .FogSignal => point("27080", 18, "PointInstruction:FOGSIG01", .none),
        .Retroreflector => point("27080", 18, if (s.simplified_symbols) "PointInstruction:RETRFL02" else "PointInstruction:RETRFL01", .none),
        .DataCoverage => .{ .group = "31040", .priority = 3, .commands = "NullInstruction", .scale = false },
        .Hulk => point("12410", 15, "PointInstruction:HULKES01", .contour),
        .CoastGuardStation => point("38030", 21, "PointInstruction:CGUSTA02", .none),
        .SmallCraftFacility => .{ .group = "38210", .priority = 12, .commands = "PointInstruction:SMCFAC02" },
        else => error.Unsupported,
    };
    if (shape == .Curve) return switch (kind) {
        .DataCoverage => .{ .group = "31040", .priority = 3, .commands = "NullInstruction", .scale = false },
        .Sandwave => .{ .group = "24010", .priority = 12, .radar = true, .commands = "Dash:0,3.6;LineStyle:_simple_,5.4,0.64,CHGRD;LineInstruction:_simple_;PointInstruction:SNDWAV02" },
        .Canal => .{ .group = "12420", .priority = 6, .radar = true, .commands = edge },
        .OilBarrier => .{ .group = "12410", .priority = 12, .radar = true, .hazard = .navigation, .commands = "Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHBLK;LineInstruction:_simple_" },
        .Pontoon => .{ .group = "12410", .priority = 15, .commands = pier, .hazard = .contour, .radar = true },
        .Runway => .{ .group = "32240", .priority = 18, .commands = "LineStyle:_simple_,,0.96,LANDF;LineInstruction:_simple_", .radar = true },
        .Railway => .{ .group = "32250", .priority = 12, .commands = "LineStyle:_simple_,,0.64,LANDF;LineInstruction:_simple_", .radar = true },
        .Dyke => .{ .group = "22010", .priority = 12, .commands = "LineStyle:_simple_,,0.96,LANDF;LineInstruction:_simple_", .radar = true },
        .SlopeTopline => .{ .group = "32010", .priority = 12, .commands = if (value == 2 or value == 6) "LineStyle:_simple_,,0.32,CHGRD;LineInstruction:_simple_" else "LineStyle:_simple_,,0.32,LANDF;LineInstruction:_simple_", .radar = true },
        else => error.Unsupported,
    };
    return switch (kind) {
        .Dyke => .{ .group = "22010", .priority = 9, .commands = "ColorFill:CHBRN;LineStyle:_simple_,,0.32,LANDF;LineInstruction:_simple_" },
        .CoastGuardStation => point("38030", 21, "PointInstruction:CGUSTA02", .none),
        .SmallCraftFacility => .{ .group = "38210", .priority = 12, .commands = "ColorFill:CHBRN;PointInstruction:SMCFAC02;LineStyle:_simple_,,0.32,LANDF;LineInstruction:_simple_" },
        .Runway => .{ .group = "32240", .priority = 15, .commands = "ColorFill:CHBRN" },
        .AirportAirfield => .{ .group = "32240", .priority = 6, .commands = if (value == 3 or value == 4)
            "PointInstruction:HELIPD02;LineStyle:_simple_,,0.32,LANDF;LineInstruction:_simple_"
        else
            "AreaFillReference:AIRARE02;LineStyle:_simple_,,0.32,LANDF;LineInstruction:_simple_" },
        .OffshorePlatform => .{ .group = "12210", .priority = 15, .commands = "ColorFill:CHBRN;LineStyle:_simple_,,1.28,CSTLN;LineInstruction:_simple_", .hazard = .navigation, .radar = true },
        .FoulGround => .{ .group = "34050", .priority = 12, .commands = "PointInstruction:FOULGD51;Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHGRD;LineInstruction:_simple_" },
        .PylonBridgeSupport => .{ .group = "12210", .priority = 18, .hazard = .navigation, .commands = "ColorFill:CHBRN;" ++ pier },
        .LogPond => .{ .group = "12410", .priority = 15, .hazard = .navigation, .commands = "PointInstruction:FLTHAZ02;Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHBLK;LineInstruction:_simple_" },
        .Sandwave => .{ .group = "24010", .priority = 12, .commands = if (s.plain_boundaries)
            "AreaFillReference:SNDWAV01;Dash:0,3.6;LineStyle:_simple_,5.4,0.64,CHGRD;LineInstruction:_simple_"
        else
            "AreaFillReference:SNDWAV01;LineInstruction:NAVARE51" },
        .DataCoverage => .{ .group = "31040", .priority = 3, .commands = "NullInstruction", .scale = false },
        .SoundingDatum, .VerticalDatumOfData => .{ .group = "31010", .priority = 0, .commands = "NullInstruction", .scale = false },
        .Dolphin => .{ .group = "12410", .priority = 18, .hazard = .navigation, .commands = "ColorFill:CHBRN;" ++ edge },
        .IceArea => .{ .group = "12410", .priority = 9, .hazard = .navigation, .commands = "ColorFill:NODTA,0.5;AreaFillReference:ICEARE04;Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHGRD;LineInstruction:_simple_" },
        .Pontoon, .Hulk => .{ .group = "12410", .priority = 6, .hazard = .contour, .commands = "ColorFill:CHBRN;" ++ pier },
        .UnsurveyedArea => .{ .group = "11050", .priority = 3, .hazard = .contour, .scale = false, .commands = "ColorFill:NODTA;AreaFillReference:NODATA03;LineStyle:_simple_,,0.64,CHGRD;LineInstruction:_simple_" },
        .HarbourAreaAdministrative => .{ .group = "36020", .priority = 6, .commands = if (s.plain_boundaries) "Dash:0,3.6;LineStyle:_simple_,5.4,0.64,CHGRD;LineInstruction:_simple_" else "LineInstruction:NAVARE51" },
        .Canal => .{ .group = "12420", .priority = 6, .commands = "ColorFill:DEPVS;" ++ edge },
        .DryDock => .{ .group = "32440", .priority = 12, .commands = "ColorFill:LANDA;LineStyle:_simple_,,0.32,CSTLN;LineInstruction:_simple_" },
        else => error.Unsupported,
    };
}

pub fn draw(out: *Stream, kind: Kind, _: usize, row: anytype, s: c.Settings) Error!void {
    const shape = std.meta.stringToEnum(Primitive, row.primitive) orelse return error.Unsupported;
    const attrs = row.root.simple;
    const key: ?Str = switch (kind) {
        .FogSignal => "signalGeneration",
        .Dolphin => "categoryOfDolphin",
        .MooringBuoy => "buoyShape",
        .ProductionStorageArea => "categoryOfProductionArea",
        .HarbourFacility => "categoryOfHarbourFacility",
        .AirportAirfield => "categoryOfAirportAirfield",
        .RadioStation => "categoryOfRadioStation",
        .DistanceMark => "distanceMarkVisible",
        .SlopeTopline => "categoryOfSlope",
        .Canal => "condition",
        else => null,
    };
    const value = if (key) |k| blk: {
        try c.checkFor(@tagName(kind), attrs, if (kind == .SlopeTopline) &.{ k, "inTheWater", "radarConspicuous", "visualProminence" } else if (kind == .ProductionStorageArea) &.{ k, "visualProminence" } else &.{k});
        if (kind == .HarbourFacility or kind == .AirportAirfield or kind == .RadioStation or kind == .Dolphin) {
            const set = try c.codes(11, attrs, k);
            // Choose the first matching category in symbol priority order.
            const kinds: []const u16 = switch (kind) {
                .HarbourFacility => &.{ 1, 4, 5 },
                .AirportAirfield => &.{ 3, 4 },
                .RadioStation => &.{10},
                .Dolphin => &.{2},
                else => unreachable,
            };
            for (kinds) |v| if (set.isSet(v)) break :blk v;
            break :blk @as(u16, 0);
        }
        if (kind == .DistanceMark) break :blk @intFromBool(try c.flag(attrs, k));
        break :blk try c.code(attrs, k) orelse 0;
    } else blk: {
        if (kind == .DataCoverage)
            try c.checkFor(@tagName(kind), attrs, &.{ "optimumDisplayScale", "minimumDisplayScale", "maximumDisplayScale" })
        else
            try c.checkFor(@tagName(kind), attrs, if (kind == .FoulGround) &.{"valueOfSounding"} else if (kind == .Dyke) &.{"radarConspicuous"} else if (kind == .OffshorePlatform) &.{"flareStack"} else &.{});
        break :blk @as(u16, 0);
    };
    if (kind == .Dolphin and shape == .Curve) {
        // A line does not describe a single dolphin. The reference draws
        // its unknown-line symbol even if the source gives a minimum scale.
        return c.unknown(out, row, s);
    }
    var st = if (kind == .ProductionStorageArea)
        try production(shape, value, (try c.code(attrs, "visualProminence") orelse 0) == 1)
    else
        try style(kind, shape, value, s);
    if (kind == .FoulGround and c.value(attrs, "valueOfSounding") != null) {
        st.group = "34051";
        st.radar = true;
    }
    // Any condition of the canal, such as under construction, dashes its edge.
    if (kind == .Canal and shape == .Surface and c.value(attrs, "condition") != null) st.commands = "ColorFill:DEPVS;" ++ dashed;
    if (kind == .Dyke and shape == .Curve and try c.flag(attrs, "radarConspicuous")) {
        st.group = "22210";
        st.commands = "LineStyle:_simple_,,0.64,CHBLK;LineInstruction:_simple_";
    }
    if (kind == .SlopeTopline and (value == 2 or value == 6) and ((try c.code(attrs, "visualProminence") orelse 0) == 1 or try c.flag(attrs, "radarConspicuous"))) {
        st.group = "22210";
        st.commands = edge;
    }
    if (kind == .SlopeTopline and try c.flag(attrs, "inTheWater")) {
        // The top of a submerged slope belongs in Display Other.
        st.group = "33020";
        st.commands = "LineInstruction:CLIFFSUB2";
    }
    const notes = try c.Annotations.read(row.code, row.root, s.preferred_language, if (kind == .Canal) &span.complexes else if (kind == .MooringBuoy) &.{"topmark"} else if (kind == .DistanceMark) &.{"measuredDistanceValue"} else &.{});
    if (st.scale) try out.scale(attrs, s);
    switch (st.hazard) {
        .none => {},
        .navigation => try out.add("AlertReference:NavHazard"),
        .contour => try out.add("AlertReference:SafetyContour"),
    }
    try out.start(st.group, st.priority, if (st.radar) s.plane() else "UnderRadar");
    const on_structure = kind == .DistanceMark and @hasField(@TypeOf(row), "on_structure") and row.on_structure;
    if (!on_structure) try out.add(st.commands);
    if (kind == .MooringBuoy and shape == .Point) try topmark(out, false, st.group, row.root.children);
    if (kind == .DistanceMark) try distance(out, row.root.children, on_structure, value == 1);
    if (kind == .FogSignal and (value == 3 or value == 5 or value == 6)) {
        try out.add("LocalOffset:-14,-5;FontSize:10;FontColor:CHBLK;ViewingGroup:23,27080;DrawingPriority:24;TextInstruction:(man);ViewingGroup:27080;DrawingPriority:18");
    }
    if (kind == .Canal) {
        const clearances = try span.Clearances.read(row.code, row.root.children);
        const name = notes.name orelse "";
        if (name.len != 0 or clearances.horizontal()) {
            try out.add("LocalOffset:0,0;TextAlignHorizontal:Center;TextAlignVertical:Center;FontColor:CHBLK");
            try out.named("26", st.group, 9, "", name);
            try clearances.draw(out, "12420", .line("0", @intFromBool(name.len != 0)));
        }
        return out.information(st.group, s, notes);
    }
    if (notes.name) |name| switch (kind) {
        .Sandwave => {},
        .OffshorePlatform => {
            try out.add("LocalOffset:3.51,3.51;FontSize:10;FontColor:CHBLK");
            try out.named("21", st.group, 15, "Prod ", name);
        },
        else => try out.pointName(name, st.group),
    };
    if (kind == .OffshorePlatform and try c.flag(attrs, "flareStack")) {
        try out.add(if (shape == .Point) "LocalOffset:3.51,0;TextAlignHorizontal:Start;TextAlignVertical:Center" else "LocalOffset:0,0;TextAlignHorizontal:Center;TextAlignVertical:Center");
        try out.add("FontSize:10;FontColor:CHBLK;ViewingGroup:21,12210;DrawingPriority:24;TextInstruction:Fla;ViewingGroup:12210;DrawingPriority:15");
    }
    try out.information(st.group, s, notes);
}

/// The unit and the distance of a mark on a waterway.
fn distance(out: *Stream, children: anytype, on_structure: bool, visible: bool) Error!void {
    for (children) |child| {
        if (!c.eq(child.code, "measuredDistanceValue")) continue;
        if (child.nodes.len != 1) return error.Unsupported;
        const a = child.nodes[0].simple;
        const unit: Str = switch (try c.code(a, "distanceUnitOfMeasurement") orelse 0) {
            1 => "m",
            2 => "yd",
            3 => "km",
            4 => "SM",
            5 => "M",
            else => "",
        };
        const length = c.value(a, "waterwayDistance") orelse "";
        try out.add(if (on_structure) "LocalOffset:-7.02,0;TextAlignHorizontal:End" else "LocalOffset:3.15,0");
        try out.print("TextAlignVertical:Center;FontWeight:Light;FontColor:{s}", .{if (on_structure or visible) "CHBLK" else "CHMGD"});
        if (unit.len + length.len == 0) return;
        try out.add("ViewingGroup:21,27030;DrawingPriority:24;TextInstruction:");
        try out.append(unit);
        try out.append(length);
        try out.add("ViewingGroup:27030;DrawingPriority:21");
    }
}

const TestPair = struct { name: Str, value: Str };
const TestNode = struct { simple: []const TestPair };
const TestChild = struct { code: Str, nodes: []const TestNode };

fn expectStream(expected: Str, kind: Kind, primitive: Str, attrs: []const TestPair, children: []const TestChild) !void {
    var out = Stream{};
    const cfg = c.Settings{ .contours = .{ .shallow = 2, .safety = 10, .deep = 30, .four_shades = true }, .shared_edges = false, .radar_overlay = true };
    try draw(&out, kind, 0, .{ .code = @tagName(kind), .primitive = primitive, .root = .{ .simple = attrs, .children = children } }, cfg);
    try std.testing.expectEqualStrings(expected, out.slice());
}

test "only a foul ground with a depth is a sounding over the radar picture" {
    const depth = [_]TestPair{.{ .name = "valueOfSounding", .value = "14.2" }};
    const area = "PointInstruction:FOULGD51;Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHGRD;LineInstruction:_simple_";
    try expectStream("ViewingGroup:34051;DrawingPriority:12;DisplayPlane:OverRadar;PointInstruction:FOULGND1", .FoulGround, "Point", &depth, &.{});
    try expectStream("ViewingGroup:34050;DrawingPriority:12;DisplayPlane:UnderRadar;PointInstruction:FOULGND1", .FoulGround, "Point", &.{}, &.{});
    try expectStream("ViewingGroup:34051;DrawingPriority:12;DisplayPlane:OverRadar;" ++ area, .FoulGround, "Surface", &depth, &.{});
    try expectStream("ViewingGroup:34050;DrawingPriority:12;DisplayPlane:UnderRadar;" ++ area, .FoulGround, "Surface", &.{}, &.{});
}

test "a production area has a prominent form for three of its categories" {
    const Case = struct { Str, Str, bool, Str };
    for ([_]Case{
        .{ "Point", "5", false, "32270 FLASTK01" },   .{ "Point", "5", true, "22220 FLASTK11" },
        .{ "Point", "6", true, "32270 TMBYRD01" },    .{ "Point", "8", true, "22220 TNKCON12" },
        .{ "Point", "9", false, "32270 WIMCON01" },   .{ "Point", "1", true, "32270 PRDINS02" },
        .{ "Surface", "1", true, "32270 QUARRY01" },  .{ "Surface", "5", true, "22220 RFNERY11" },
        .{ "Surface", "8", false, "32270 TNKFRM01" }, .{ "Surface", "9", true, "22220 WNDFRM61" },
    }) |case| {
        const area = c.eq(case[0], "Surface");
        const attrs = [_]TestPair{ .{ .name = "categoryOfProductionArea", .value = case[1] }, .{ .name = "visualProminence", .value = if (case[2]) "1" else "2" } };
        var b: [256]u8 = undefined;
        const line = if (!area) "" else if (c.eq(case[3][0..5], "22220")) ";" ++ dashed else ";" ++ works;
        const want = try std.fmt.bufPrint(&b, "ViewingGroup:{s};DrawingPriority:12;DisplayPlane:{s};PointInstruction:{s}{s}", .{ case[3][0..5], if (area) "UnderRadar" else "OverRadar", case[3][6..], line });
        try expectStream(want, .ProductionStorageArea, case[0], &attrs, &.{});
    }
}

test "a canal centres its name and puts the width above it" {
    const names = [_]TestPair{ .{ .name = "language", .value = "eng" }, .{ .name = "nameUsage", .value = "1" }, .{ .name = "name", .value = "Ship Canal" } };
    const name = TestChild{ .code = "featureName", .nodes = &.{.{ .simple = &names }} };
    const width = TestChild{ .code = "horizontalClearanceFixed", .nodes = &.{.{ .simple = &.{.{ .name = "horizontalClearanceValue", .value = "24" }} }} };
    const height = TestChild{ .code = "verticalClearanceFixed", .nodes = &.{.{ .simple = &.{.{ .name = "verticalClearanceValue", .value = "9" }} }} };
    const text = ";LocalOffset:0,0;TextAlignHorizontal:Center;TextAlignVertical:Center;FontColor:CHBLK";
    const start = "ViewingGroup:12420;DrawingPriority:6;DisplayPlane:";
    const label = "ViewingGroup:11,12420;DrawingPriority:24;TextInstruction:H.clr 24.0;ViewingGroup:12420;DrawingPriority:24";
    try expectStream(start ++ "OverRadar;" ++ edge ++ text ++ ";ViewingGroup:26,12420;DrawingPriority:24;TextInstruction:Ship Canal;ViewingGroup:12420;DrawingPriority:9;LocalOffset:0,-3.51;FontColor:CHBLK;" ++ label, .Canal, "Curve", &.{}, &.{ name, width });
    try expectStream(start ++ "UnderRadar;ColorFill:DEPVS;" ++ dashed ++ text ++ ";LocalOffset:0,0;FontColor:CHBLK;" ++ label, .Canal, "Surface", &.{.{ .name = "condition", .value = "1" }}, &.{width});
    // A height alone gives no label.
    try expectStream(start ++ "UnderRadar;ColorFill:DEPVS;" ++ edge, .Canal, "Surface", &.{}, &.{height});
}
