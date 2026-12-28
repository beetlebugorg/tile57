//! Show the confidence of the survey at the safety contour. Each zone
//! supplies one pattern and boundary. Keep the order given by the chart.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const c = @import("common.zig");
const decimal = @import("decimal.zig");
const bands = @import("depth_area.zig");

const centre = "LocalOffset:0,-3.51;TextAlignHorizontal:Center;TextAlignVertical:Center;FontSize:10";

pub fn dredged(out: *c.Stream, row: anytype, s: c.Settings) c.Error!void {
    if (!c.eq(row.primitive, "Surface") or s.shared_edges or !s.contours.valid()) return error.Unsupported;
    const a = row.root.simple;
    try c.checkFor("DredgedArea", a, &.{ "depthRangeMinimumValue", "depthRangeMaximumValue", "restriction", "dredgedDate" });
    const notes = try c.Annotations.read(row.root.children, s.preferred_language, &.{});
    const range = bands.Range{
        .minimum = try c.number(a, "depthRangeMinimumValue"),
        .maximum = try c.number(a, "depthRangeMaximumValue"),
    };
    try out.add(bands.fill(range, s.contours));
    try out.add("AreaFillReference:DRGARE01;Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHGRF;LineInstruction:_simple_");
    try @import("restricted.zig").sign(out, a);
    try out.add(centre ++ ";FontSlant:Italics;FontColor:CHBLK");
    if (c.value(a, "depthRangeMinimumValue")) |raw| {
        var buf: [32]u8 = undefined;
        try out.add("ViewingGroup:11,13030;DrawingPriority:24");
        try out.print("TextInstruction:{s}m", .{try decimal.label(&buf, raw, true)});
        if (c.value(a, "dredgedDate")) |date| {
            if (date.len != 8) return error.Unsupported;
            for (date) |ch| if (ch != '-' and !std.ascii.isDigit(ch)) return error.Unsupported;
            try out.append(" (");
            try out.append(date);
            try out.append(")");
        }
        try out.add("ViewingGroup:13030;DrawingPriority:3");
    }
    if (notes.name) |name| try out.pointName(name, "13030");
    try out.information("13030", s, notes);
}

pub fn swept(out: *c.Stream, row: anytype, s: c.Settings) c.Error!void {
    if (!c.eq(row.primitive, "Surface")) return error.Unsupported;
    const a = row.root.simple;
    try c.checkFor("HighConfidenceDepthArea", a, &.{"depthRangeMinimumValue"});
    const notes = try c.Annotations.read(row.root.children, s.preferred_language, &.{});
    try out.scale(a, s);
    try out.start("23030", 12, "UnderRadar");
    try out.add("PointInstruction:SWPARE51;" ++ centre ++ ";FontColor:CHBLK");
    if (c.value(a, "depthRangeMinimumValue")) |raw| {
        var buf: [32]u8 = undefined;
        try out.add("ViewingGroup:27,23030;DrawingPriority:24");
        try out.print("TextInstruction:swept to {s}", .{try decimal.fixed(&buf, raw, 1, 5)});
        try out.add("ViewingGroup:23030;DrawingPriority:12");
    }
    try out.add(if (s.plain_boundaries) "Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHGRD;LineInstruction:_simple_" else "LineInstruction:NAVARE51");
    try out.information("23030", s, notes);
}

pub fn quality(out: *c.Stream, row: anytype, settings: c.Settings) c.Error!void {
    if (!c.eq(row.primitive, "Surface") or !std.math.isFinite(settings.contours.safety)) return error.Unsupported;
    const attrs = row.root.simple;
    try c.checkFor("QualityOfBathymetricData", attrs, &.{ "depthRangeMinimumValue", "depthRangeMaximumValue" });
    const notes = try c.Annotations.read(row.root.children, settings.preferred_language, &.{ "zoneOfConfidence", "featuresDetected", "surveyDateRange" });
    const min = try c.number(attrs, "depthRangeMinimumValue");
    const max = try c.number(attrs, "depthRangeMaximumValue");
    const depth = settings.contours.safety;
    try out.start("90010", 12, "UnderRadar");
    const outside = (min != null and depth < min.?) or (max != null and depth > max.?);
    for (row.root.children) |child| {
        if (!c.eq(child.code, "zoneOfConfidence")) continue;
        for (child.nodes) |zone| {
            if (outside) {
                try out.add("NullInstruction");
                continue;
            }
            try c.check(zone.simple, &.{"categoryOfZoneOfConfidenceInData"});
            const code = try c.code(zone.simple, "categoryOfZoneOfConfidenceInData") orelse return error.Unsupported;
            const pattern: []const u8 = switch (code) {
                1 => "DQUALA11",
                2 => "DQUALA21",
                3 => "DQUALB01",
                4 => "DQUALC01",
                5 => "DQUALD01",
                6 => "DQUALU01",
                else => return error.Unsupported,
            };
            try out.print("AreaFillReference:{s}", .{pattern});
            try out.add("Dash:0,3.6;LineStyle:_simple_,5.4,0.64,CHGRD;LineInstruction:_simple_");
        }
    }
    try out.information("90010", settings, notes);
}

test "bathymetric quality includes both limits and keeps the order of zones" {
    const Pair = struct { name: []const u8, value: []const u8 };
    const Node = struct { simple: []const Pair };
    const Child = struct { code: []const u8, nodes: []const Node };
    const opts = [_]Pair{ .{ .name = "depthRangeMinimumValue", .value = "10" }, .{ .name = "depthRangeMaximumValue", .value = "30" } };
    const zones = [_]Node{
        .{ .simple = &.{.{ .name = "categoryOfZoneOfConfidenceInData", .value = "2" }} },
        .{ .simple = &.{.{ .name = "categoryOfZoneOfConfidenceInData", .value = "6" }} },
    };
    const children = [_]Child{.{ .code = "zoneOfConfidence", .nodes = &zones }};
    const row = .{ .primitive = "Surface", .root = .{ .simple = &opts, .children = &children } };
    var s = c.Settings{ .shared_edges = false, .contours = .{ .shallow = 2, .safety = 10, .deep = 30, .four_shades = true } };
    for ([_]f64{ 9.99, 10, 30, 30.01 }) |depth| {
        s.contours.safety = depth;
        var out: c.Stream = .{};
        try quality(&out, row, s);
        if (depth < 10 or depth > 30) {
            try std.testing.expect(std.mem.endsWith(u8, out.slice(), ";NullInstruction;NullInstruction"));
        } else {
            const first = std.mem.indexOf(u8, out.slice(), "DQUALA21").?;
            const next = std.mem.indexOf(u8, out.slice(), "DQUALU01").?;
            try std.testing.expect(first < next);
        }
    }
}
