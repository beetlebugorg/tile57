//! The material on the sea floor, in the survey's order. A drying
//! ledge is shown by the area pattern instead of its material label.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const c = @import("common.zig");

fn material(code: u16) c.Error![]const u8 {
    return switch (code) {
        1 => "M",
        2 => "Cy",
        3 => "Si",
        4 => "S",
        5 => "St",
        6 => "G",
        7 => "P",
        8 => "Cb",
        9, 11, 18 => "R",
        14 => "Co",
        17 => "Sh",
        else => error.Unsupported,
    };
}

pub fn draw(out: *c.Stream, row: anytype, s: c.Settings) c.Error!void {
    const area = c.eq(row.primitive, "Surface");
    if (!area and !c.eq(row.primitive, "Point")) return error.Unsupported;
    const a = row.root.simple;
    const nested = for (row.root.children) |child| {
        if (c.eq(child.code, "surfaceCharacteristics") and child.nodes.len != 0) break true;
    } else false;
    try c.checkFor("SeabedArea", a, if (nested) &.{ "waterLevelEffect", "natureOfSurface" } else &.{"waterLevelEffect"});
    const water = try c.code(a, "waterLevelEffect") orelse 0;
    const notes = try c.Annotations.read(row.root.children, s.preferred_language, &.{"surfaceCharacteristics"});
    const group = "34010";
    const priority: u8 = if (area) 9 else 12;
    const surfaces = for (row.root.children) |child| {
        if (c.eq(child.code, "surfaceCharacteristics")) break child.nodes;
    } else &.{};
    const edge = area and surfaces.len != 0 and (water == 3 or water == 4);
    const first = if (surfaces.len == 0) 0 else try c.code(surfaces[0].simple, "natureOfSurface") orelse return error.Unsupported;
    const ledge = edge and water == 4 and (first == 9 or first == 11 or first == 14);

    try out.scale(a, s);
    try out.start(group, priority, if (edge) "UnderRadar" else s.plane());
    if (ledge) try out.add("AreaFillReference:RCKLDG01");
    if (edge) try out.add("Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHGRD;LineInstruction:_simple_");
    if (surfaces.len != 0 and !ledge) {
        try out.add("FontSize:10;FontColor:CHBLK;TextAlignHorizontal:Center;TextAlignVertical:Center;ViewingGroup:25,34010;DrawingPriority:24;TextInstruction:");
        for (surfaces, 0..) |node, i| {
            try c.check(node.simple, &.{ "natureOfSurface", "natureOfSurfaceQualifyingTerms" });
            const nature = try c.code(node.simple, "natureOfSurface") orelse return error.Unsupported;
            if (i != 0) try out.append(" ");
            try out.append(try material(nature));
        }
        try out.print("ViewingGroup:34010;DrawingPriority:{d}", .{priority});
    }
    if (notes.name) |name| try out.pointName(name, group);
    try out.information(group, s, notes);
}

test "only a leading drying ledge replaces the material label" {
    const t = std.testing;
    const Pair = struct { name: []const u8, value: []const u8 };
    const Node = struct { simple: []const Pair };
    const Child = struct { code: []const u8, nodes: []const Node };
    const rock = Node{ .simple = &.{.{ .name = "natureOfSurface", .value = "9" }} };
    const sand = Node{ .simple = &.{.{ .name = "natureOfSurface", .value = "4" }} };
    var surfaces = [_]Node{ rock, sand };
    const children = [_]Child{.{ .code = "surfaceCharacteristics", .nodes = &surfaces }};
    const row = .{ .primitive = "Surface", .root = .{ .simple = @as([]const Pair, &.{.{ .name = "waterLevelEffect", .value = "4" }}), .children = &children } };
    const s = c.Settings{ .shared_edges = false, .radar_overlay = true, .contours = .{ .shallow = 2, .safety = 10, .deep = 30, .four_shades = true } };
    var out: c.Stream = .{};
    try draw(&out, row, s);
    try t.expectEqualStrings("ViewingGroup:34010;DrawingPriority:9;DisplayPlane:UnderRadar;AreaFillReference:RCKLDG01;Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHGRD;LineInstruction:_simple_", out.slice());
    out.len = 0;
    std.mem.swap(Node, &surfaces[0], &surfaces[1]);
    try draw(&out, row, s);
    try t.expect(std.mem.endsWith(u8, out.slice(), "TextInstruction:S R;ViewingGroup:34010;DrawingPriority:9"));
    try t.expect(std.mem.indexOf(u8, out.slice(), "AreaFillReference:") == null);
}
