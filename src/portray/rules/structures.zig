//! Fixed works: berths, docks, gates, dams, cranes, walls and tunnels.
//! Several of them carry their clearances below their name.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const c = @import("common.zig");
const span = @import("span.zig");
const decimal = @import("decimal.zig");
const simple = @import("simple.zig");
const Str = []const u8;
const solid = simple.solid;
const dash = simple.dash;
const mark = simple.mark;

pub const Kind = enum {
    Berth,
    Causeway,
    Conveyor,
    Crane,
    Dam,
    DockArea,
    FenceWall,
    FortifiedStructure,
    Gate,
    LockBasin,
    Rapids,
    StructureOverNavigableWater,
    Tunnel,
    Vegetation,
    Waterfall,
    WindTurbine,
};

const reads = [_]Str{ "categoryOfCargo", "waterLevelEffect", "categoryOfConveyor", "radarConspicuous", "colour", "inTheWater", "visualProminence", "categoryOfDam", "condition", "categoryOfGate", "categoryOfVegetation" } ++ children;
const children = span.complexes ++ [_]Str{"verticalClearanceUnlimited"};

const Form = struct { group: Str, priority: u8, radar: bool = true, draw: Str };

pub fn draw(out: *c.Stream, kind: Kind, row: anytype, s: c.Settings) c.Error!void {
    const shape = std.meta.stringToEnum(enum { Point, Curve, Surface }, row.primitive) orelse return error.Unsupported;
    if (!c.accepts(row.code, row.primitive)) return error.Unsupported;
    const a = row.root.simple;
    try c.checkFor(row.code, a, &reads);
    const notes = try c.Annotations.read(row.code, row.root, s.preferred_language, &children);
    const point = shape == .Point;
    const line = shape == .Curve;
    const prominent = (try c.code(a, "visualProminence") orelse 0) == 1;
    const wet = try c.flag(a, "inTheWater");
    // A thing in the water is in the group of the dangers, and one that
    // stands out is in the group of the landmarks.
    const standing: Str = if (wet) "12200" else if (prominent) "22220" else "32220";
    const f: Form = switch (kind) {
        .Berth => .{ .group = "32440", .priority = if (shape == .Surface) 9 else 15, .radar = shape != .Surface, .draw = if (line) solid("0.96", "CHGRD") else "" },
        .Causeway => blk: {
            const washed = (try c.code(a, "waterLevelEffect") orelse 0) == 4;
            break :blk .{ .group = "22010", .priority = 15, .radar = line, .draw = if (line)
                (if (washed) dash("0.96", "LANDF") else solid("0.96", "LANDF"))
            else if (washed)
                "ColorFill:DEPIT;" ++ comptime dash("0.64", "CSTLN")
            else
                "ColorFill:CHBRN;" ++ comptime solid("0.32", "CSTLN") };
        },
        .Conveyor => .{ .group = "12210", .priority = 24, .draw = if (!line) "" else if ((try c.code(a, "categoryOfConveyor") orelse 0) == 2) solid("0.96", "CHGRD") else dash("1.28", "CHGRD") },
        .Crane => .{ .group = if (wet) "12200" else if (prominent) "22220" else "32440", .priority = 12, .radar = point, .draw = if (point)
            (if (prominent) mark("CRANES03") else mark("CRANES01"))
        else if (prominent)
            "ColorFill:CHBRN;" ++ comptime solid("0.32", "CHBLK")
        else
            "ColorFill:CHBRN;" ++ comptime solid("0.32", "LANDF") },
        .Dam => if ((try c.code(a, "categoryOfDam") orelse 0) == 3)
            .{ .group = "12410", .priority = 18, .radar = line, .draw = if (line) solid("0.64", "CSTLN") else "ColorFill:CHBRN;" ++ comptime solid("0.64", "CSTLN") }
        else if (line)
            .{ .group = "22010", .priority = 18, .draw = solid("1.28", "LANDF") }
        else
            .{ .group = "22010", .priority = 9, .radar = false, .draw = "ColorFill:CHBRN;" ++ comptime solid("0.32", "LANDF") },
        // Any condition of the dock, such as under construction, dashes its edge.
        .DockArea => .{ .group = "22010", .priority = 9, .radar = false, .draw = if (c.value(a, "condition") != null) "ColorFill:DEPVS;" ++ comptime dash("0.32", "CHBLK") else "ColorFill:DEPVS;" ++ comptime solid("0.32", "CHBLK") },
        .LockBasin => .{ .group = "22010", .priority = 9, .radar = false, .draw = "ColorFill:DEPVS;" ++ comptime solid("0.32", "CHBLK") },
        .FenceWall => .{ .group = if (prominent) "22220" else "32220", .priority = 9, .draw = if (prominent) solid("0.32", "CHBLK") else solid("0.32", "LANDF") },
        .FortifiedStructure => .{ .group = standing, .priority = 12, .radar = shape != .Surface, .draw = switch (shape) {
            .Point => if (prominent) mark("FORSTC11") else mark("FORSTC01"),
            .Curve => solid("0.96", "LANDF"),
            .Surface => if (prominent) "ColorFill:CHBRN;" ++ comptime solid("0.32", "CHBLK") else "ColorFill:CHBRN;" ++ comptime solid("0.32", "LANDF"),
        } },
        .Gate => blk: {
            const category = try c.code(a, "categoryOfGate") orelse 0;
            break :blk switch (shape) {
                .Point => .{ .group = if (category == 3 or category == 4) "32440" else "22010", .priority = 24, .draw = if (category == 4) mark("GATCON03") else mark("GATCON04") },
                .Curve => .{ .group = "12410", .priority = 24, .draw = switch (category) {
                    3 => comptime solid("0.64", "CSTLN") ++ ";" ++ mark("GATCON04"),
                    4 => comptime solid("0.64", "CSTLN") ++ ";" ++ mark("GATCON03"),
                    else => solid("0.64", "CSTLN"),
                } },
                .Surface => .{ .group = "12410", .priority = 24, .radar = false, .draw = "ColorFill:CHBRN;" ++ comptime solid("0.64", "CSTLN") },
            };
        },
        .Rapids => .{ .group = "32050", .priority = 9, .radar = shape != .Surface, .draw = switch (shape) {
            .Point => "NullInstruction",
            .Curve => solid("0.96", "CHGRD"),
            .Surface => "ColorFill:CHGRD",
        } },
        .StructureOverNavigableWater => .{ .group = "12210", .priority = 24, .draw = "ColorFill:CHGRF,0.5;" ++ comptime solid("0.32", "CHBLK") },
        .Tunnel => .{ .group = "32250", .priority = 12, .radar = line, .draw = dash("0.32", "CHGRD") },
        .Vegetation => blk: {
            const category = try c.code(a, "categoryOfVegetation") orelse 0;
            const wood = category == 7 or category == 21;
            break :blk .{ .group = "32030", .priority = 9, .radar = line, .draw = switch (shape) {
                .Point => if (wood) mark("TREPNT05") else if (category == 11) mark("MARSHES1P") else mark("TREPNT04"),
                .Curve => dash("0.32", "LANDF"),
                .Surface => if (wood) "AreaFillReference:VEGATN04;" ++ comptime dash("0.32", "LANDF") else "AreaFillReference:VEGATN03;" ++ comptime dash("0.32", "LANDF"),
            } };
        },
        .Waterfall => .{ .group = "32050", .priority = 9, .draw = if (point)
            (if (prominent) mark("WATFAL01") else mark("WATFAL02"))
        else if (prominent)
            solid("0.96", "CHWHT")
        else
            solid("0.96", "CHGRF") },
        .WindTurbine => .{ .group = standing, .priority = 18, .draw = if (prominent) mark("WIMCON11") else mark("WIMCON01") },
    };
    try out.scale(a, s);
    const plane = if (f.radar) s.plane() else "UnderRadar";
    if (kind == .WindTurbine) {
        try out.print("ViewingGroup:{s}", .{f.group});
        if (wet) try out.add("AlertReference:NavHazard");
        try out.print("DrawingPriority:18;DisplayPlane:{s};Hover:true", .{plane});
    } else {
        if (wet or kind == .Conveyor or kind == .StructureOverNavigableWater) try out.add("AlertReference:NavHazard");
        try out.start(f.group, f.priority, plane);
    }
    if (f.draw.len != 0) try out.add(f.draw);
    const name = notes.name orelse "";
    switch (kind) {
        .Berth => {
            try out.add(if ((try c.codes(8, a, "categoryOfCargo")).isSet(7)) "PointInstruction:BRTHDNG1" else "PointInstruction:BRTHNO01");
            try out.add(if (line) "LocalOffset:0,0;TextAlignHorizontal:Center;TextAlignVertical:Center;FontSize:10;FontColor:CHBLK" else "LocalOffset:3.51,0;FontSize:10;FontColor:CHBLK");
            try out.named("29", f.group, f.priority, "Nr ", name);
        },
        .Conveyor => {
            if (try c.flag(a, "radarConspicuous")) try out.add("PointInstruction:RACNSP01");
            if (try c.single(row.root.children, "verticalClearanceFixed")) |node| if (c.value(node.simple, "verticalClearanceValue")) |raw| {
                var buf: [32]u8 = undefined;
                try out.add("LocalOffset:3.51,0;FontSize:10;FontColor:CHBLK");
                try out.named("11", f.group, f.priority, "clr ", try decimal.fixed(&buf, raw, 1, 4));
            };
            if (!line) try out.add(solid("0.96", "CHGRD"));
            if (notes.name) |n| try out.pointName(n, f.group);
        },
        .DockArea, .LockBasin, .StructureOverNavigableWater, .Tunnel, .Gate => {
            const clearances = try span.Clearances.read(row.code, row.root.children);
            const any = if (kind == .DockArea or kind == .LockBasin) clearances.horizontal() else clearances.any();
            if (name.len != 0 or any) {
                var at = span.Place{ .x = "0", .y = 0 };
                if (kind == .Gate and point) {
                    at.y = -351;
                    try out.add("TextAlignVertical:Top;LocalOffset:0,-3.51;TextAlignHorizontal:Center;FontColor:CHBLK");
                } else if (kind == .Gate and line) {
                    at = .{ .x = "5.265", .y = 50 };
                    try out.add("LocalOffset:5.265,0.5;FontColor:CHBLK");
                } else if (kind == .Gate) {
                    try out.add("TextAlignVertical:Center;LocalOffset:0,0;TextAlignHorizontal:Center;FontColor:CHBLK");
                } else try out.add("LocalOffset:0,0;TextAlignHorizontal:Center;TextAlignVertical:Center;FontColor:CHBLK");
                try out.named("26", f.group, 9, "", name);
                if (name.len != 0) at.y -= 351;
                try clearances.draw(out, f.group, at);
            }
        },
        .WindTurbine => if (notes.name) |n| try out.pointName(n, if (wet) "12200" else if (prominent) "22200" else "32200"),
        else => if (notes.name) |n| try out.pointName(n, f.group),
    }
    // The rule of the catalogue gives another group for the marks of a
    // wind turbine than for its symbol.
    const marks = if (kind != .WindTurbine or wet) f.group else if (prominent) "22200" else "32200";
    try out.information(marks, s, notes);
}
