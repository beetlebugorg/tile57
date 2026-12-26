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
    if (shape == .Point) return switch (kind) {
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
    if (shape == .Curve) return if (kind == .Pontoon) .{ .group = "12410", .priority = 15, .commands = pier, .hazard = .contour, .radar = true } else error.Unsupported;
    return switch (kind) {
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
        else => null,
    };
    const value = if (key) |k| blk: {
        try c.check(attrs, &.{k});
        break :blk try c.code(attrs, k) orelse 0;
    } else blk: {
        if (kind == .DataCoverage)
            try c.check(attrs, &.{ "optimumDisplayScale", "minimumDisplayScale", "maximumDisplayScale" })
        else
            try c.check(attrs, &.{});
        break :blk @as(u16, 0);
    };
    if (kind == .Dolphin and shape == .Curve) {
        // A line does not describe a single dolphin. The reference draws
        // its unknown-line sign even if the source gives a minimum scale.
        try out.print("DisplayPlane:{s};ViewingGroup:21010;DrawingPriority:15;LineInstruction:QUESMRK1", .{s.plane()});
        return;
    }
    const st = try style(kind, shape, value, s);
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
    if (notes.name) |name| try out.pointName(name, st.group);
    try out.information(st.group, s, notes);
}
