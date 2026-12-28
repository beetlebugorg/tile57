//! Routes, sea areas and stations whose rule has a form of its own.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const c = @import("common.zig");
const decimal = @import("decimal.zig");
const restricted = @import("restricted.zig");
const simple = @import("simple.zig");
const traffic = @import("traffic.zig");
const Str = []const u8;
const solid = simple.solid;
const dash = simple.dash;
const mark = simple.mark;

pub const Kind = enum {
    Chart1Feature,
    CurrentNonGravitational,
    DeepWaterRouteCentreline,
    DeepWaterRoutePart,
    FishingFacility,
    LocalDirectionOfBuoyage,
    MooringArea,
    OffshoreProductionArea,
    RadarStation,
    RecommendedRouteCentreline,
    TidalStreamFloodEbb,
    UpdateInformation,
};

const reads = [_]Str{ "orientationValue", "trafficFlow", "basedOnFixedMarks", "restriction", "categoryOfFishingFacility", "marksNavigationalSystemOf", "categoryOfMooringArea", "categoryOfOffshoreProductionArea", "categoryOfRadarStation", "communicationChannel", "categoryOfTidalStream", "updateType", "drawingInstruction" };

/// The rotated mark of a stream, and its speed at `priority`.
fn stream(out: *c.Stream, row: anytype, symbol: Str, priority: u8, always: bool) c.Error!void {
    try traffic.rotation(out, c.value(row.root.simple, "orientationValue").?, symbol, true);
    const speed: ?Str = if (try c.single(row.root.children, "speed")) |node| c.value(node.simple, "speedMaximum") else null;
    if (speed == null and !always) return;
    try out.add("LocalOffset:3.51,3.51;FontSize:10;FontColor:CHBLK");
    const raw = speed orelse return;
    var buf: [32]u8 = undefined;
    try out.print("ViewingGroup:30,33060;DrawingPriority:24;TextInstruction:{s} kn;ViewingGroup:33060;DrawingPriority:{d}", .{ try decimal.fixed(&buf, raw, 1, 4), priority });
}

fn label(out: *c.Stream, offset: Str, purposes: std.StaticBitSet(8)) c.Error!void {
    var buf: [64]u8 = undefined;
    var text = std.Io.Writer.fixed(&buf);
    for ([_]Str{ "Small Crafts", "Visitors", "Tankers" }, 1..) |word, i| if (purposes.isSet(i)) {
        text.print("{s}{s}", .{ if (text.end == 0) "" else ",", word }) catch return error.Unsupported;
    };
    if (text.end == 0) return;
    try out.print("LocalOffset:{s};TextAlignHorizontal:Center;TextAlignVertical:Top;FontSlant:Italics;FontColor:CHBLK", .{offset});
    // The words are one text with commas, as the reference writes them.
    try out.print("ViewingGroup:24,26220;DrawingPriority:24;TextInstruction:{s};ViewingGroup:26220;DrawingPriority:18", .{text.buffered()});
}

pub fn draw(out: *c.Stream, kind: Kind, row: anytype, s: c.Settings) c.Error!void {
    if (!c.accepts(row.code, row.primitive)) return error.Unsupported;
    const shape = std.meta.stringToEnum(enum { Point, Curve, Surface }, row.primitive) orelse return error.Unsupported;
    const a = row.root.simple;
    try c.checkFor(row.code, a, &reads);
    const notes = try c.Annotations.read(row.code, row.root, s.preferred_language, &.{"speed"});
    const point = shape == .Point;
    const area = shape == .Surface;
    const plain = s.plain_boundaries;
    const bearing = c.value(a, "orientationValue");
    const flow = try c.code(a, "trafficFlow") orelse 0;
    const update = if (kind == .UpdateInformation) try c.code(a, "updateType") orelse 0 else 0;
    if (kind == .UpdateInformation and !(update >= 1 and update <= 3) and !(update == 4 and shape == .Curve)) return c.unknown(out, row, s);
    try out.scale(a, s);
    const group: Str = switch (kind) {
        .Chart1Feature => "21020",
        .CurrentNonGravitational, .TidalStreamFloodEbb => "33060",
        .DeepWaterRouteCentreline, .DeepWaterRoutePart => "25010",
        .FishingFacility => "26210",
        .LocalDirectionOfBuoyage => "27040",
        .MooringArea => "26220",
        .OffshoreProductionArea => "26040",
        .RadarStation => "38010",
        .RecommendedRouteCentreline => "25020",
        .UpdateInformation => "90040",
    };
    const plane = if (area or (kind == .UpdateInformation and !point)) "UnderRadar" else s.plane();
    // The rule can write the name itself, or leave it to the usual place.
    var name: ?Str = notes.name;
    switch (kind) {
        .Chart1Feature => {
            // The feature brings its own instructions. It is for the test
            // chart of the standard.
            name = null;
            try out.add("DisplayPlane:UnderRadar;TextAlignHorizontal:Center;TextAlignVertical:Center;FontColor:CHBLK");
            if (c.value(a, "drawingInstruction")) |text| try out.add(text);
            if (notes.name) |n| if (n.len != 0) {
                try out.add("ViewingGroup:21,21020;DrawingPriority:24;TextInstruction:");
                try out.escaped(n);
                try out.add("ViewingGroup:21020");
            };
        },
        .CurrentNonGravitational => {
            try out.start(group, 15, plane);
            if (bearing != null) try stream(out, row, "CURENT01", 15, false) else try out.add("PointInstruction:CURDEF01");
        },
        .TidalStreamFloodEbb => {
            const symbol: ?Str = if (bearing == null) null else switch (try c.code(a, "categoryOfTidalStream") orelse 0) {
                1 => "FLDSTR01",
                2 => "EBBSTR01",
                3 => "CURENT01",
                else => null,
            };
            try out.start(group, if (symbol == null and area) 6 else 12, plane);
            if (symbol) |mark_| {
                try stream(out, row, mark_, 12, true);
            } else {
                try out.add("PointInstruction:CURDEF01");
                if (area) try out.add(if (plain) dash("0.32", "CHGRD") else "LineInstruction:TIDINF51");
            }
        },
        .DeepWaterRouteCentreline, .RecommendedRouteCentreline => {
            const deep = kind == .DeepWaterRouteCentreline;
            const fixed = try c.flag(a, "basedOnFixedMarks");
            try out.start(group, 18, plane);
            try out.add(switch (flow) {
                1, 2, 3 => if (deep) (if (fixed) "LineInstruction:DWRTCL08" else "LineInstruction:DWRTCL07") else if (fixed) "LineInstruction:RCRTCL14" else "LineInstruction:RCRTCL12",
                4 => if (deep) (if (fixed) "LineInstruction:DWRTCL06" else "LineInstruction:DWRTCL05") else if (fixed) "LineInstruction:RCRTCL13" else "LineInstruction:RCRTCL11",
                else => if (deep) "LineInstruction:DWLDEF01" else "LineInstruction:RCRDEF11",
            });
            if (deep or bearing != null) try traffic.course(out, bearing, group, 18);
        },
        .DeepWaterRoutePart => {
            try out.start(group, 12, plane);
            if (bearing != null and flow >= 1 and flow <= 4) try traffic.rotation(out, bearing.?, if (flow == 4) "DWRUTE51" else "TSSLPT51", true) else try out.add("PointInstruction:TSLDEF51");
            try out.add("PointInstruction:DWRTPT51");
            try out.add(if (plain) dash("0.96", "TRFCD") else "LineInstruction:DWRUTE51");
            try restricted.sign(out, a);
        },
        .FishingFacility => {
            const category = try c.code(a, "categoryOfFishingFacility") orelse 0;
            const net = category >= 2 and category <= 4;
            try out.add("AlertReference:NavHazard");
            try out.start(group, 12, plane);
            switch (shape) {
                .Point => try out.add(if (category == 1) mark("FSHFAC03") else if (net) mark("FSHFAC02") else mark("FSHHAV01")),
                .Curve => try out.add(if (category == 1) "LineInstruction:FSHFAC02" else dash("0.64", "CHGRD")),
                .Surface => if (plain) {
                    try out.add(if (category == 1) "AreaFillReference:FSHFAC03" else if (net) "AreaFillReference:FSHFAC04" else "AreaFillReference:FSHHAV02");
                    try out.add(dash("0.32", "CHGRD"));
                } else {
                    try out.add(if (category == 1) mark("FSHFAC03") else mark("FSHFAC02"));
                    try out.add("LineInstruction:NAVARE51");
                },
            }
        },
        .LocalDirectionOfBuoyage => {
            try out.start(group, 12, plane);
            if (bearing) |angle| {
                const system = try c.code(a, "marksNavigationalSystemOf") orelse 0;
                try traffic.rotation(out, angle, if (system == 1) "DIRBOYA1" else if (system == 2) "DIRBOYB1" else "DIRBOY01", true);
                try out.add(if (plain) dash("0.32", "CHGRD") else "LineInstruction:NAVARE51");
            } else {
                try out.start(group, 12, plane);
                try out.add("NullInstruction");
            }
        },
        .MooringArea => {
            const priority: u8 = if (point) 18 else 9;
            try out.add("AlertReference:ProhAre,53023,53023");
            try out.start(group, priority, plane);
            try out.add(if (point) "PointInstruction:BOYMOR02" else "PointInstruction:BOYMOR51");
            if (area) {
                try out.add(if (plain) dash("0.64", "CHGRF") else "LineInstruction:NAVARE52");
                try restricted.sign(out, a);
            }
            if (c.firstName(row.root.children) != null) {
                name = null;
                try out.add(if (point) "LocalOffset:3,2;FontColor:CHBLK" else "LocalOffset:5,2;FontColor:CHBLK");
                try out.named("26", group, priority, "", notes.name orelse "");
            }
            try label(out, if (point) "0,-2" else "0,-6", try c.codes(8, a, "categoryOfMooringArea"));
        },
        .OffshoreProductionArea => {
            try out.add("AlertReference:ProhAre,53018,53018");
            try out.start(group, 12, plane);
            try out.add(if (plain) dash("0.64", "CHGRD") else "LineInstruction:NAVARE51");
            try out.add(switch (try c.code(a, "categoryOfOffshoreProductionArea") orelse 0) {
                2, 3, 6 => "PointInstruction:RENERG51",
                1 => "PointInstruction:WNDFRM52",
                4 => "PointInstruction:TNKFRM",
                else => "PointInstruction:CTYARE51",
            });
            try restricted.sign(out, a);
        },
        .RadarStation => {
            try out.start(group, 15, plane);
            if ((try c.codes(8, a, "categoryOfRadarStation")).isSet(2)) {
                try out.add("PointInstruction:RDOSTA02");
                if (c.value(a, "communicationChannel")) |channel| if (channel.len != 0) {
                    try out.add("LocalOffset:0,0;FontSize:10;FontColor:CHBLK");
                    try out.named("11", group, 15, "ch ", channel);
                };
            } else try out.add("PointInstruction:POSGEN01");
        },
        .UpdateInformation => {
            try out.print("ViewingGroup:90040;DrawingPriority:30;DisplayPlane:{s}", .{plane});
            if (update == 4) {
                try out.add("Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHCOR;LineInstructionUnsuppressed:_simple_");
            } else {
                const gone = update != 1;
                const new = update != 2;
                if (!point and gone) try out.add("LineInstructionUnsuppressed:CHRVDEL2");
                if (!point and new) try out.add("LineInstructionUnsuppressed:CHRVID02");
                if (area and new) try out.add("PointInstruction:CHRVID01");
                if (shape != .Curve and gone) try out.add("PointInstruction:CHRVDEL1");
                if (point and new) try out.add("PointInstruction:CHRVID01");
            }
        },
    }
    if (name) |n| try out.pointName(n, group);
    try out.information(group, s, notes);
}
