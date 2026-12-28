//! Point marks and their labels. A triangle has a separate inverted
//! form in each symbol set. A name comes after the mark, before notes.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const c = @import("common.zig");
const Stream = c.Stream;
const Error = c.Error;

pub fn daymark(out: *Stream, row: anytype, settings: c.Settings) Error!void {
    if (!c.eq(row.primitive, "Point")) return error.Unsupported;
    const attrs = row.root.simple;
    try c.checkFor("Daymark", attrs, &.{ "topmarkDaymarkShape", "natureOfConstruction", "colour" });
    const notes = try c.Annotations.read(row.root.children, settings.preferred_language, &.{});
    const symbol: []const u8 = switch (try c.code(attrs, "topmarkDaymarkShape") orelse 0) {
        24 => if (settings.simplified_symbols) "DAYTRI01" else "DAYTRI21",
        25 => if (settings.simplified_symbols) "DAYTRI05" else "DAYTRI25",
        else => if (settings.simplified_symbols) "DAYSQR01" else "DAYSQR21",
    };
    try out.scale(attrs, settings);
    try out.add("AlertReference:NavHazard");
    try out.start("27025", 21, settings.plane());
    try out.print("PointInstruction:{s}", .{symbol});
    if (notes.name) |name| {
        try out.add("LocalOffset:-3.51,3.51;TextAlignHorizontal:End;FontSize:10;FontColor:CHBLK");
        try out.add("ViewingGroup:21,27025;DrawingPriority:24");
        try out.add("TextInstruction:bn ");
        try out.escaped(name);
        try out.add("ViewingGroup:27025;DrawingPriority:21");
    }
    try out.information("27025", settings, notes);
}

test "daymark swaps the shape and symbol set independently" {
    const Pair = struct { name: []const u8, value: []const u8 };
    const Node = struct { simple: []const Pair };
    const Child = struct { code: []const u8, nodes: []const Node };
    const a = [_]Pair{.{ .name = "topmarkDaymarkShape", .value = "25" }};
    const row = .{ .primitive = "Point", .root = .{ .simple = &a, .children = @as([]const Child, &.{}) } };
    var s = c.Settings{ .shared_edges = false, .contours = .{ .shallow = 2, .safety = 10, .deep = 30, .four_shades = true } };
    var out: Stream = .{};
    try daymark(&out, row, s);
    try std.testing.expectEqualStrings("AlertReference:NavHazard;ViewingGroup:27025;DrawingPriority:21;DisplayPlane:UnderRadar;PointInstruction:DAYTRI25", out.slice());
    s.simplified_symbols = true;
    s.radar_overlay = true;
    out.len = 0;
    try daymark(&out, row, s);
    try std.testing.expect(std.mem.endsWith(u8, out.slice(), "DisplayPlane:OverRadar;PointInstruction:DAYTRI05"));
}
