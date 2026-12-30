//! Objects with one form for each primitive: a symbol, a line or a fill, with
//! another line where the mariner asks for plain boundaries.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const c = @import("common.zig");
const restricted = @import("restricted.zig");
const Str = []const u8;

pub const Shape = enum { Point, Curve, Surface };

pub inline fn dash(comptime width: Str, comptime colour: Str) Str {
    return "Dash:0,3.6;LineStyle:_simple_,5.4," ++ width ++ "," ++ colour ++ ";LineInstruction:_simple_";
}

pub inline fn solid(comptime width: Str, comptime colour: Str) Str {
    return "LineStyle:_simple_,," ++ width ++ "," ++ colour ++ ";LineInstruction:_simple_";
}

pub inline fn mark(comptime symbol: Str) Str {
    return "PointInstruction:" ++ symbol;
}

inline fn line(comptime symbol: Str) Str {
    return "LineInstruction:" ++ symbol;
}

/// The name of an object that has nothing else to draw.
const Label = struct { subgroup: Str = "21", offset: Str = "LocalOffset:0,0;TextAlignHorizontal:Center;TextAlignVertical:Center;FontSize:10;FontColor:CHBLK" };

const Form = struct {
    group: Str,
    priority: u8,
    radar: bool = false,
    alert: ?Str = null,
    draw: Str,
    /// What follows `draw` with symbolized and with plain boundaries.
    edge: ?Str = null,
    plain: ?Str = null,
    restriction: bool = false,
    label: ?Label = null,
};

pub const Kind = enum {
    ArchipelagicSeaLane,
    ArchipelagicSeaLaneArea,
    ArchipelagicSeaLaneAxis,
    Bollard,
    CargoTranshipmentArea,
    Checkpoint,
    CollisionRegulations,
    CustomZone,
    DeepWaterRoute,
    DepthDiscontinuity,
    DiscolouredWater,
    FairwaySystem,
    FishingGround,
    FloatingDock,
    FreePortArea,
    Gridiron,
    Helipad,
    InshoreTrafficZone,
    IslandGroup,
    MarinePollutionRegulationsArea,
    MooringTrot,
    NavigationalSystemOfMarks,
    PhysicalAISAidToNavigation,
    PilotageDistrict,
    QualityOfNonBathymetricData,
    QualityOfSurvey,
    RadarLine,
    RadarRange,
    RadarReflector,
    RangeSystem,
    RescueStation,
    Road,
    SeaplaneLandingArea,
    SignalStationTraffic,
    SignalStationWarning,
    Spring,
    StraightTerritorialSeaBaseline,
    SubmarineTransitLane,
    TidalStreamPanelData,
    Tideway,
    TrafficSeparationScheme,
    TrafficSeparationSchemeCrossing,
    TrafficSeparationSchemeRoundabout,
    TwoWayRoute,
    VesselTrafficServiceArea,
};

fn named(priority: u8, radar: bool) Form {
    return .{ .group = "21060", .priority = priority, .radar = radar, .draw = "", .label = .{} };
}

fn form(kind: Kind, shape: Shape) Form {
    const point = shape == .Point;
    return switch (kind) {
        .ArchipelagicSeaLane, .DeepWaterRoute, .IslandGroup => named(15, false),
        .FairwaySystem => .{ .group = "21060", .priority = 15, .draw = "", .label = .{ .subgroup = "26" } },
        .RangeSystem => .{ .group = "21060", .priority = 15, .draw = "", .label = .{ .offset = if (shape == .Curve) "LocalOffset:3.51,0;FontSize:10;FontColor:CHBLK" else "LocalOffset:0,0;TextAlignHorizontal:Center;TextAlignVertical:Center;FontSize:10" } },
        .TrafficSeparationScheme, .TwoWayRoute => named(18, true),
        .MooringTrot => named(24, true),
        .ArchipelagicSeaLaneArea => .{ .group = "26260", .priority = 15, .draw = line("ARCSLN01") },
        .ArchipelagicSeaLaneAxis => .{ .group = "26260", .priority = 15, .draw = dash("0.64", "CHMGF") },
        .Checkpoint => .{ .group = "32410", .priority = 12, .draw = if (point) mark("CHKPNT01") else mark("POSGEN04") },
        .CollisionRegulations => .{ .group = "25001", .priority = 4, .draw = line("COLREG01") },
        .CustomZone => .{ .group = "36020", .priority = 6, .draw = dash("0.32", "CHGRF") },
        .FreePortArea => .{ .group = "36020", .priority = 6, .draw = dash("0.64", "CHGRF") },
        .DepthDiscontinuity => .{ .group = "33020", .priority = 15, .radar = true, .draw = solid("0.64", "CHGRD") },
        .FishingGround => .{ .group = "26210", .priority = 9, .draw = mark("FSHGRD01") ++ ";" ++ dash("0.64", "CHGRF") },
        .Gridiron => .{ .group = "27060", .priority = 15, .draw = dash("0.32", "CHGRD") },
        .Helipad => .{ .group = "32240", .priority = 12, .radar = true, .draw = mark("HELIPD02") },
        .InshoreTrafficZone => .{
            .group = "25010",
            .priority = 15,
            .alert = "ProhAre,53013,53013",
            .draw = mark("ITZARE51"),
            .edge = line("RESARE51"),
            .plain = dash("0.32", "TRFCD"),
            .restriction = true,
        },
        .MarinePollutionRegulationsArea => .{ .group = "36060", .priority = 6, .draw = "", .edge = line("ADMARE01"), .plain = dash("0.64", "CHGRF") },
        .PilotageDistrict => .{ .group = "28010", .priority = 6, .draw = "", .edge = line("ADMARE01"), .plain = dash("0.64", "CHGRF") },
        .QualityOfNonBathymetricData => .{ .group = "31010", .priority = 12, .draw = dash("0.64", "CHGRD") },
        .QualityOfSurvey => .{ .group = "31010", .priority = 0, .draw = "NullInstruction" },
        .RadarRange => .{ .group = "25040", .priority = 9, .draw = dash("0.32", "TRFCF") },
        .RadarReflector => .{ .group = "27230", .priority = 18, .radar = true, .draw = mark("RADRFL03") },
        .RadarLine => .{ .group = "25040", .priority = 18, .radar = true, .draw = dash("0.64", "TRFCD") },
        .Road => if (shape == .Curve)
            .{ .group = "32250", .priority = 12, .radar = true, .draw = solid("0.64", "LANDF") }
        else
            .{ .group = "32250", .priority = 12, .draw = "ColorFill:LANDA;" ++ solid("0.32", "LANDF") },
        .StraightTerritorialSeaBaseline => .{ .group = "36050", .priority = 9, .radar = true, .draw = dash("0.32", "CHGRF") },
        .Spring => .{ .group = "34020", .priority = 12, .radar = true, .draw = mark("SPRING02") },
        .RescueStation => .{ .group = "38030", .priority = 21, .radar = true, .draw = mark("RSCSTA02") },
        .SignalStationTraffic => .{ .group = "28020", .priority = 21, .radar = true, .draw = if (point) mark("SISTAT03") else "ViewingGroup:28020;DrawingPriority:21;" ++ mark("SISTAT03") },
        .SignalStationWarning => .{ .group = "28020", .priority = 21, .radar = true, .draw = if (point) mark("SISTAW03") else "ViewingGroup:28020;DrawingPriority:21;" ++ mark("SISTAW03") },
        .TidalStreamPanelData => if (point)
            .{ .group = "33060", .priority = 12, .radar = true, .draw = mark("TIDSTR01") }
        else
            .{ .group = "33060", .priority = 6, .draw = mark("TIDSTR01"), .edge = line("TIDINF51"), .plain = dash("0.32", "CHGRD") },
        .Tideway => if (shape == .Curve)
            .{ .group = "32070", .priority = 9, .radar = true, .draw = solid("0.32", "CHGRF") }
        else
            .{ .group = "32070", .priority = 21, .draw = dash("0.32", "CHGRF"), .label = .{ .subgroup = "25" } },
        .TrafficSeparationSchemeCrossing => .{ .group = "25010", .priority = 18, .draw = "AreaFillReference:TSSJCT02;" ++ mark("TSSCRS51"), .restriction = true },
        .TrafficSeparationSchemeRoundabout => .{ .group = "25010", .priority = 18, .draw = mark("TSSRON51"), .restriction = true },
        .CargoTranshipmentArea => if (point)
            .{ .group = "26250", .priority = 12, .radar = true, .draw = mark("CHINFO07") }
        else
            .{ .group = "26250", .priority = 9, .draw = mark("INFARE51"), .edge = line("CTYARE51"), .plain = dash("0.32", "CHMGF") },
        .SeaplaneLandingArea => if (point)
            .{ .group = "26040", .priority = 12, .radar = true, .alert = "ProhAre,53021,53021", .draw = mark("CHINFO06") }
        else
            .{ .group = "26040", .priority = 12, .alert = "ProhAre,53021,53021", .draw = mark("CTYARE51"), .edge = line("CTYARE51"), .plain = dash("0.32", "CHMGD"), .restriction = true },
        .SubmarineTransitLane => .{ .group = "26040", .priority = 12, .alert = "ProhAre,53022,53022", .draw = mark("CTYARE51"), .edge = line("CTYARE51"), .plain = dash("0.32", "CHMGD"), .restriction = true },
        .VesselTrafficServiceArea => .{ .group = "36050", .priority = 6, .draw = "", .edge = line("VTSARE51"), .plain = dash("0.64", "CHMGD") },
        .FloatingDock => if (shape == .Curve)
            .{ .group = "12410", .priority = 15, .radar = true, .alert = "SafetyContour", .draw = solid("0.96", "CSTLN") }
        else
            .{ .group = "12410", .priority = 6, .alert = "SafetyContour", .draw = "ColorFill:CHBRN;" ++ solid("0.64", "CSTLN") },
        .DiscolouredWater => if (point)
            .{ .group = "26150", .priority = 12, .radar = true, .alert = "ProhAre,53017,53017", .draw = mark("EMDSCWTR") }
        else
            .{ .group = "26150", .priority = 9, .alert = "ProhAre,53017,53017", .draw = mark("DSCWTR51"), .edge = "ViewingGroup:26150;DrawingPriority:9;DisplayPlane:UnderRadar;" ++ line("DSCWTR51"), .plain = dash("0.64", "CHGRD") },
        // These have a sequence of their own, in `draw`.
        .Bollard, .NavigationalSystemOfMarks, .PhysicalAISAidToNavigation => unreachable,
    };
}

pub fn draw(out: *c.Stream, kind: Kind, row: anytype, s: c.Settings) c.Error!void {
    const shape = std.meta.stringToEnum(Shape, row.primitive) orelse return error.Unsupported;
    const a = row.root.simple;
    try c.checkFor(row.code, a, &.{ "restriction", "orientationValue", "qualityOfHorizontalMeasurement" });
    const notes = try c.Annotations.read(row.code, row.root, s.preferred_language, &.{});
    try out.scale(a, s);
    const group: Str = switch (kind) {
        .Bollard => blk: {
            try out.print("AlertReference:NavHazard;ViewingGroup:32440;DrawingPriority:18;DisplayPlane:{s};PointInstruction:PILPNT02", .{s.plane()});
            break :blk "32440";
        },
        .PhysicalAISAidToNavigation => blk: {
            try out.print("DisplayPlane:{s};AlertReference:NavHazard;ViewingGroup:27240;DrawingPriority:24;Hover:true;PointInstruction:AISPHY05", .{s.plane()});
            break :blk "27240";
        },
        .NavigationalSystemOfMarks => blk: {
            for (0..2) |_| try out.start("27040", 12, "UnderRadar");
            try out.add("NullInstruction");
            break :blk "27040";
        },
        else => {
            const f = form(kind, shape);
            if (f.alert) |alert| try out.print("AlertReference:{s}", .{alert});
            try out.start(f.group, f.priority, if (f.radar) s.plane() else "UnderRadar");
            if (kind == .TrafficSeparationSchemeRoundabout and !s.plain_boundaries) try out.add("AreaFillReference:TSSJCT02");
            if (f.draw.len != 0) try out.add(f.draw);
            if (if (s.plain_boundaries) f.plain else f.edge) |edge| try out.add(edge);
            if (f.restriction and shape != .Point) try restricted.sign(out, a);
            if (kind == .RadarLine) {
                try @import("traffic.zig").course(out, c.value(a, "orientationValue"), f.group, f.priority);
            }
            if (f.label) |label| {
                if (notes.name) |name| {
                    try out.add(label.offset);
                    try out.named(label.subgroup, f.group, f.priority, "", name);
                }
            } else if (kind == .VesselTrafficServiceArea) {
                if (notes.name) |name| {
                    try out.add("LocalOffset:0,0;TextAlignHorizontal:Center;TextAlignVertical:Center;FontSize:10;FontColor:CHMGD");
                    try out.named("21", f.group, 18, "VTS ", name);
                }
            } else if (notes.name) |name| try out.pointName(name, f.group);
            return out.information(f.group, s, notes);
        },
    };
    if (notes.name) |name| try out.pointName(name, group);
    try out.information(group, s, notes);
}
