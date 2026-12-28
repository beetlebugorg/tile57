//! Traffic direction, tracks, reporting points and safety boundaries.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const c = @import("common.zig");
const Stream = c.Stream;
const Error = c.Error;
const Str = []const u8;

const restricted = @import("restricted.zig");
pub const Kind = enum {
    TrafficSeparationSchemeLanePart,
    TrafficSeparationSchemeBoundary,
    SeparationZoneOrLine,
    PrecautionaryArea,
    CautionArea,
    RadioCallingInPoint,
    Fairway,
    FerryRoute,
    NavigationLine,
    TwoWayRoutePart,
    RecommendedTrack,
    RecommendedTrafficLanePart,
};
const simple = @import("simple.zig");
const route = "Dash:0,3.6;LineStyle:_simple_,5.4,1.28,TRFCD;LineInstruction:_simple_";
const caution = "Dash:0,3.6;LineStyle:_simple_,5.4,0.64,TRFCD;LineInstruction:_simple_";
const dashed = "Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHGRD;LineInstruction:_simple_";
const normal = "Rotation:PortrayalCRS,0";

pub fn rotation(out: *Stream, angle: Str, symbol: Str, reset: bool) Error!void {
    // Rotation takes a number as text. Preserve an explicit fractional part.
    if (angle.len == 0 or angle.len > 16) return error.Unsupported;
    for (angle) |ch| if (!std.ascii.isDigit(ch) and ch != '.') return error.Unsupported;
    const degrees = std.fmt.parseFloat(f64, angle) catch return error.Unsupported;
    if (!(degrees >= 0 and degrees <= 360)) return error.Unsupported;
    try out.print("Rotation:GeographicCRS,{s};PointInstruction:{s}", .{ angle, symbol });
    if (reset) try out.add(normal);
}

pub fn course(out: *Stream, angle: ?Str, group: Str, priority: u8) Error!void {
    try out.add("LocalOffset:0,3.51;TextAlignHorizontal:Center;FontSize:10;FontColor:CHBLK");
    const raw = angle orelse return;
    const v = std.fmt.parseFloat(f64, raw) catch return error.Unsupported;
    if (!(v >= 0 and v <= 360)) return error.Unsupported;
    const n: u16 = @intFromFloat(v);
    const frac = v - @as(f64, @floatFromInt(n));
    const degrees = n + @as(u16, @intFromBool(frac > 0.5 or (frac == 0.5 and n % 2 == 1)));
    try out.print("ViewingGroup:11,{s};DrawingPriority:24;TextInstruction:{d:0>3} deg;ViewingGroup:{s};DrawingPriority:{d}", .{ group, degrees, group, priority });
}

fn radioText(out: *Stream, text: Str, channel: bool) Error!void {
    try out.add(if (channel) "LocalOffset:3.51,-3.51" else "LocalOffset:3.51,3.51");
    try out.add("FontSize:10;FontColor:CHBLK");
    try out.named(if (channel) "11" else "21", "25060", 18, if (channel) "ch " else "Nr ", text);
}

pub fn draw(out: *Stream, kind: Kind, _: usize, row: anytype, s: c.Settings) Error!void {
    const shape = std.meta.stringToEnum(enum { Point, Curve, Surface }, row.primitive) orelse return error.Unsupported;
    const valid = switch (kind) {
        .CautionArea, .PrecautionaryArea, .RecommendedTrafficLanePart => shape != .Curve,
        .FerryRoute => shape != .Point,
        .RadioCallingInPoint => shape != .Surface,
        .SeparationZoneOrLine => shape != .Point,
        .TrafficSeparationSchemeBoundary, .RecommendedTrack, .NavigationLine => shape == .Curve,
        else => shape == .Surface,
    };
    if (!valid) return error.Unsupported;
    const a = row.root.simple;
    try c.checkFor(@tagName(kind), a, &.{ "orientationValue", "trafficFlow", "categoryOfNavigationLine", "restriction", "basedOnFixedMarks", "categoryOfFerry", "communicationChannel" });
    const notes = try c.Annotations.read(row.code, row.root, s.preferred_language, &.{"orientation"});
    const flow = try c.code(a, "trafficFlow") orelse 0;
    const bearing = c.value(a, "orientationValue");
    const one_way = flow >= 1 and flow <= 3;
    const oriented = bearing != null and (one_way or flow == 4);
    const group: Str = switch (kind) {
        .CautionArea => "26150",
        .RadioCallingInPoint => "25060",
        .Fairway => "26050",
        .FerryRoute => "25030",
        .RecommendedTrack, .RecommendedTrafficLanePart => "25020",
        else => "25010",
    };
    var nav: ?Str = null;
    if (kind == .NavigationLine) {
        for (row.root.children) |child| if (c.eq(child.code, "orientation")) {
            if (child.nodes.len != 1) return error.Unsupported;
            nav = c.value(child.nodes[0].simple, "orientationValue");
        };
        const cat = try c.code(a, "categoryOfNavigationLine") orelse 0;
        if (cat != 1 and cat != 2) {
            nav = null;
        } else if (nav == null) {
            return c.unknown(out, row, s);
        }
    }
    try out.scale(a, s);
    switch (kind) {
        .TrafficSeparationSchemeBoundary => {
            try out.start(group, 21, s.plane());
            try out.add(route);
        },
        .TrafficSeparationSchemeLanePart => {
            try out.start(group, 18, "UnderRadar");
            if (bearing) |v| try rotation(out, v, "TSSLPT51", true) else {
                if (!s.plain_boundaries) try out.add("AreaFillReference:TSSJCT02");
                try out.add("PointInstruction:CTNARE51");
            }
        },
        .SeparationZoneOrLine => {
            if (shape == .Surface) {
                try out.add("AlertReference:ProhAre,53012,53012");
                try out.start(group, 12, "UnderRadar");
                try out.add("ColorFill:TRFCF,0.75");
            } else {
                try out.start(group, 24, s.plane());
                try out.add("LineStyle:_simple_,,1.92,TRFCF;LineInstruction:_simple_");
            }
        },
        .CautionArea => {
            try out.add("AlertReference:ProhAre,53017,53017");
            if (shape == .Point) {
                try out.start(group, 12, s.plane());
                try out.add("PointInstruction:CHINFO06");
            } else {
                try out.start(group, 9, "UnderRadar");
                try out.add("PointInstruction:CTNARE51");
                try out.add(if (s.plain_boundaries) caution else "LineInstruction:CTNARE51");
            }
        },
        .PrecautionaryArea => {
            if (shape == .Point) {
                try out.start(group, 15, s.plane());
                try out.add("PointInstruction:PRCARE12");
                if (notes.name) |name| try out.pointName(name, group);
            } else {
                try out.start(group, 12, "UnderRadar");
                if (!s.plain_boundaries) try out.add("AreaFillReference:TSSJCT02");
                try out.add("PointInstruction:PRCARE51");
                try out.add(if (s.plain_boundaries) caution else "LineInstruction:PRCARE51");
            }
        },
        .TwoWayRoutePart => {
            try out.start(group, 12, "UnderRadar");
            if (oriented) try rotation(out, bearing.?, if (one_way) "TWRTPT53" else "TWRTPT52", true) else try out.add("PointInstruction:TWRDEF51");
            try out.add(if (s.plain_boundaries) route else "LineInstruction:CTYARE51");
        },
        .Fairway => {
            try out.start(group, 12, "UnderRadar");
            if (oriented) try rotation(out, bearing.?, if (one_way) "FAIRWY51" else "FAIRWY52", true);
            if (notes.name) |name| {
                try out.add("LocalOffset:7.02,0;TextAlignVertical:Center;FontSize:10;FontColor:CHBLK");
                try out.named("26", group, 12, "", name);
            }
            try out.add(if (s.plain_boundaries) dashed else "LineInstruction:NAVARE51");
        },
        .RecommendedTrafficLanePart => {
            try out.start(group, 12, if (shape == .Point) s.plane() else "UnderRadar");
            if (bearing) |v| try rotation(out, v, "RCTLPT52", true) else try out.add("PointInstruction:RTLDEF51");
        },
        .RecommendedTrack => {
            try out.start(group, 18, s.plane());
            const fixed = try c.flag(a, "basedOnFixedMarks");
            const symbol: Str = if (one_way) (if (fixed) "RECTRC12" else "RECTRC11") else if (flow == 4) (if (fixed) "RECTRC10" else "RECTRC09") else "RECDEF02";
            try out.print("LineInstruction:{s}", .{symbol});
            try course(out, bearing, group, 18);
            if (notes.name) |name| try out.pointName(name, group);
        },
        .FerryRoute => {
            const category = try c.code(a, "categoryOfFerry") orelse 0;
            if (shape == .Curve) {
                try out.start(group, 12, s.plane());
                try out.add(if (category == 1 or category == 5) "LineInstruction:FERYRT01" else "LineInstruction:FERYRT02");
            } else {
                try out.start(group, 9, "UnderRadar");
                try out.add(if (category == 2) "PointInstruction:FRYARE52" else "PointInstruction:FRYARE51");
                try out.add(if (!s.plain_boundaries) "LineInstruction:NAVARE51" else if (category == 2) comptime simple.dash("0.64", "CHBLK") else comptime simple.dash("0.64", "CHMGD"));
            }
            if (notes.name) |name| try out.pointName(name, group);
        },
        .NavigationLine => {
            try out.start(group, 12, s.plane());
            try out.add(dashed);
            if (nav != null) try course(out, nav, group, 12);
        },
        .RadioCallingInPoint => {
            try out.start(group, 18, s.plane());
            if (shape == .Curve) try out.add("Dash:0,3.6;LineStyle:_simple_,5.4,0.32,TRFCD;LineInstruction:_simple_");
            if (oriented) {
                var directions = std.mem.splitScalar(u8, bearing.?, ',');
                const first = directions.first();
                // Traffic in both directions has one mark for each, or one mark for both.
                const second = if (flow == 4) directions.next() else null;
                const symbol: Str = if (one_way or second != null) "RDOCAL02" else "RDOCAL03";
                try rotation(out, first, symbol, second == null and (shape == .Curve or flow != 3 or s.simplified_symbols));
                if (second) |v| try rotation(out, v, symbol, true);
            } else try out.add("PointInstruction:RCLDEF01");
            if (!oriented) {
                if (c.firstName(row.root.children) != null) {
                    try out.add("LocalOffset:3.51,3.51;TextAlignVertical:Center;FontSize:10;FontColor:CHBLK");
                    try out.named("21", group, 18, "Nr ", notes.name orelse "");
                }
            } else {
                if (notes.name) |name| try radioText(out, name, false);
                if (c.value(a, "communicationChannel")) |chan| try radioText(out, chan, true);
            }
        },
    }
    switch (kind) {
        .PrecautionaryArea => if (shape == .Surface) {
            try restricted.sign(out, a);
            if (notes.name) |name| try out.pointName(name, group);
        },
        .Fairway, .TrafficSeparationSchemeLanePart => if (shape == .Surface) try restricted.sign(out, a),
        else => {},
    }
    try out.information(group, s, notes);
}
