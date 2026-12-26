//! Show the confidence of the survey at the safety contour. Each zone
//! supplies one pattern and boundary. Keep the order given by the chart.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const c = @import("common.zig");

pub fn quality(out: *c.Stream, row: anytype, settings: c.Settings) c.Error!void {
    if (!c.eq(row.primitive, "Surface") or !std.math.isFinite(settings.contours.safety)) return error.Unsupported;
    const attrs = row.root.simple;
    try c.check(attrs, &.{ "depthRangeMinimumValue", "depthRangeMaximumValue" });
    const notes = try c.Annotations.read(row.root.children, settings.preferred_language, &.{"zoneOfConfidence"});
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
