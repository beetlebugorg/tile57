//! Harbour structures, minor aids, land cover and chart extents.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const c = @import("common.zig");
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
    Rapids,
    Vegetation,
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
    Gate,
    Dam,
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
const works = "Dash:0,3.6;LineStyle:_simple_,5.4,0.32,LANDF;LineInstruction:_simple_";

fn production(category: u16) Str {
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
        .FoulGround => point("34051", 12, "PointInstruction:FOULGND1", .none),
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
        .CoastGuardStation => point("38030", 21, "PointInstruction:CGUSTA02", .none),
        .SmallCraftFacility => .{ .group = "38210", .priority = 12, .commands = "PointInstruction:SMCFAC02" },
        .Vegetation => .{ .group = "32030", .priority = 9, .commands = switch (value) {
            7, 21 => "PointInstruction:TREPNT05",
            11 => "PointInstruction:MARSHES1P",
            else => "PointInstruction:TREPNT04",
        } },
        else => error.Unsupported,
    };
    if (shape == .Curve) return switch (kind) {
        .Canal => .{ .group = "12420", .priority = 6, .radar = true, .commands = edge },
        .OilBarrier => .{ .group = "12410", .priority = 12, .radar = true, .hazard = .navigation, .commands = "Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHBLK;LineInstruction:_simple_" },
        .Gate => .{ .group = "12410", .priority = 24, .radar = true, .commands = pier },
        .Pontoon => .{ .group = "12410", .priority = 15, .commands = pier, .hazard = .contour, .radar = true },
        .Runway => .{ .group = "32240", .priority = 18, .commands = "LineStyle:_simple_,,0.96,LANDF;LineInstruction:_simple_", .radar = true },
        .Railway => .{ .group = "32250", .priority = 12, .commands = "LineStyle:_simple_,,0.64,LANDF;LineInstruction:_simple_", .radar = true },
        .Dyke => .{ .group = "22010", .priority = 12, .commands = "LineStyle:_simple_,,0.96,LANDF;LineInstruction:_simple_", .radar = true },
        .SlopeTopline => .{ .group = "32010", .priority = 12, .commands = if (value == 2 or value == 6) "LineStyle:_simple_,,0.32,CHGRD;LineInstruction:_simple_" else "LineStyle:_simple_,,0.32,LANDF;LineInstruction:_simple_", .radar = true },
        else => error.Unsupported,
    };
    return switch (kind) {
        .Runway => .{ .group = "32240", .priority = 15, .commands = "ColorFill:CHBRN" },
        .AirportAirfield => .{ .group = "32240", .priority = 6, .commands = if (value == 3 or value == 4)
            "PointInstruction:HELIPD02;LineStyle:_simple_,,0.32,LANDF;LineInstruction:_simple_"
        else
            "AreaFillReference:AIRARE02;LineStyle:_simple_,,0.32,LANDF;LineInstruction:_simple_" },
        .OffshorePlatform => .{ .group = "12210", .priority = 15, .commands = "ColorFill:CHBRN;LineStyle:_simple_,,1.28,CSTLN;LineInstruction:_simple_", .hazard = .navigation, .radar = true },
        .FoulGround => .{ .group = "34050", .priority = 12, .commands = "PointInstruction:FOULGD51;Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHGRD;LineInstruction:_simple_" },
        .Dam => .{ .group = "22010", .priority = 9, .commands = "ColorFill:CHBRN;LineStyle:_simple_,,0.32,LANDF;LineInstruction:_simple_" },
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
        .ProductionStorageArea => .{ .group = "32270", .priority = 12, .commands = production(value) },
        .Canal => .{ .group = "12420", .priority = 6, .commands = "ColorFill:DEPVS;" ++ edge },
        .DryDock => .{ .group = "32440", .priority = 12, .commands = "ColorFill:LANDA;LineStyle:_simple_,,0.32,CSTLN;LineInstruction:_simple_" },
        .Rapids => .{ .group = "32050", .priority = 9, .commands = "ColorFill:CHGRD" },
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
        .Vegetation => "categoryOfVegetation",
        .ProductionStorageArea => "categoryOfProductionArea",
        .HarbourFacility => "categoryOfHarbourFacility",
        .AirportAirfield => "categoryOfAirportAirfield",
        .RadioStation => "categoryOfRadioStation",
        .DistanceMark => "distanceMarkVisible",
        .SlopeTopline => "categoryOfSlope",
        else => null,
    };
    const value = if (key) |k| blk: {
        try c.checkFor(@tagName(kind), attrs, if (kind == .SlopeTopline) &.{ k, "inTheWater" } else if (kind == .ProductionStorageArea) &.{ k, "visualProminence" } else &.{k});
        if (kind == .HarbourFacility or kind == .AirportAirfield or kind == .RadioStation) {
            const set = try c.codes(11, attrs, k);
            // Choose the first matching category in symbol priority order.
            const kinds: []const u16 = switch (kind) {
                .HarbourFacility => &.{ 1, 4, 5 },
                .AirportAirfield => &.{ 3, 4 },
                .RadioStation => &.{10},
                else => unreachable,
            };
            for (kinds) |v| if (set.isSet(v)) break :blk v;
            break :blk @as(u16, 0);
        }
        break :blk try c.code(attrs, k) orelse 0;
    } else blk: {
        if (kind == .DataCoverage)
            try c.checkFor(@tagName(kind), attrs, &.{ "optimumDisplayScale", "minimumDisplayScale", "maximumDisplayScale" })
        else
            try c.checkFor(@tagName(kind), attrs, &.{});
        break :blk @as(u16, 0);
    };
    if (kind == .Dolphin and shape == .Curve) {
        // A line does not describe a single dolphin. The reference draws
        // its unknown-line sign even if the source gives a minimum scale.
        try out.print("DisplayPlane:{s};ViewingGroup:21010;DrawingPriority:15;LineInstruction:QUESMRK1", .{s.plane()});
        return;
    }
    var st = try style(kind, shape, value, s);
    if (kind == .ProductionStorageArea and value == 8 and (try c.code(attrs, "visualProminence") orelse 0) == 1) {
        st.group = "22220";
        st.commands = "PointInstruction:TNKFRM11;Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHBLK;LineInstruction:_simple_";
    }
    if (kind == .SlopeTopline and try c.flag(attrs, "inTheWater")) {
        // The top of a submerged slope belongs in Display Other.
        st.group = "33020";
        st.commands = "LineInstruction:CLIFFSUB2";
    }
    const notes = try c.Annotations.read(row.root.children, s.preferred_language, &.{});
    if (st.scale) try out.scale(attrs, s);
    switch (st.hazard) {
        .none => {},
        .navigation => try out.add("AlertReference:NavHazard"),
        .contour => try out.add("AlertReference:SafetyContour"),
    }
    try out.start(st.group, st.priority, if (st.radar) s.plane() else "UnderRadar");
    try out.add(st.commands);
    if (kind == .FogSignal and (value == 3 or value == 5 or value == 6)) {
        try out.add("LocalOffset:-14,-5;FontSize:10;FontColor:CHBLK;ViewingGroup:23,27080;DrawingPriority:24;TextInstruction:(man);ViewingGroup:27080;DrawingPriority:18");
    }
    if (notes.name) |name| switch (kind) {
        .Sandwave => {},
        .OffshorePlatform => {
            try out.add("LocalOffset:3.51,3.51;FontSize:10;FontColor:CHBLK;ViewingGroup:21,12210;DrawingPriority:24");
            try out.add("TextInstruction:Prod ");
            try out.escaped(name);
            try out.add("ViewingGroup:12210;DrawingPriority:15");
        },
        else => try out.pointName(name, st.group),
    };
    try out.information(st.group, s, notes);
}
