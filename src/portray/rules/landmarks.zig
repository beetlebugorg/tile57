//! Landmarks, silos and tanks. A structure in the water keeps its own
//! symbol and can have a navigation alert in either symbol set.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT

const std = @import("std");
const c = @import("common.zig");
const Str = []const u8;
const Mark = struct { symbol: Str, tower_name: bool = false };

fn landmark(a: anytype, prominent: bool) c.Error!Mark {
    const categories = try c.codes(26, a, "categoryOfLandmark");
    const functions = try c.codes(34, a, "function");
    const tower = categories.isSet(17);
    if ((categories.isSet(15) or tower or categories.isSet(20)) and
        (functions.isSet(20) or (prominent and functions.isSet(21))))
        return .{ .symbol = if (prominent) "BUIREL13" else "BUIREL01" };
    if (tower and functions.isSet(31))
        return .{ .symbol = if (prominent) "TOWERS15" else "TOWERS05", .tower_name = true };
    if (tower and functions.isSet(33))
        return .{ .symbol = if (prominent) "TOWERS03" else "TOWERS01", .tower_name = true };
    if (prominent and categories.isSet(20) and (functions.isSet(26) or functions.isSet(27)))
        return .{ .symbol = "BUIREL15" };

    // Specific functions above take precedence over the outline of a
    // structure. For the outline choose the first applicable category.
    var it = categories.iterator(.{});
    while (it.next()) |id| {
        const symbol: Str = switch (id) {
            1 => if (prominent) "CAIRNS11" else "CAIRNS01",
            3 => if (prominent) "CHIMNY11" else "CHIMNY01",
            4 => if (prominent) "DSHAER11" else "DSHAER01",
            5 => if (prominent) "FLGSTF02" else "FLGSTF01",
            6 => if (prominent) "FLASTK11" else "FLASTK01",
            7 => if (prominent) "MSTCON14" else "MSTCON04",
            8 => "POSGEN03",
            9, 10, 12, 13 => if (prominent) "MONUMT12" else "MONUMT02",
            15 => if (prominent) "DOMES011" else "DOMES001",
            16 => if (prominent) "RASCAN11" else "RASCAN01",
            17 => if (prominent) "TOWERS03" else "TOWERS01",
            18 => if (prominent) "WNDMIL12" else "WNDMIL02",
            20 => if (prominent) "POSGEN03" else "POSGEN01",
            22 => if (prominent) continue else "POSGEN05",
            24 => if (prominent) "FERWHL03" else "FERWHL04",
            25 => if (prominent) "TORII11" else "TORII01",
            else => continue,
        };
        return .{ .symbol = symbol };
    }
    return .{ .symbol = if (prominent) "POSGEN03" else "POSGEN01" };
}

fn tank(category: u16, prominent: bool) Mark {
    return .{ .symbol = switch (category) {
        1 => if (prominent) "SILBUI11" else "SILBUI01",
        3 => if (prominent) "TOWERS03" else "TOWERS01",
        4 => if (prominent) "TOWERS12" else "TOWERS02",
        else => if (prominent) "TNKCON12" else "TNKCON02",
    } };
}

pub fn draw(out: *c.Stream, row: anytype, s: c.Settings) c.Error!void {
    const silo = c.eq(row.code, "SiloTank");
    const surface = c.eq(row.primitive, "Surface");
    if (!(silo and surface) and !c.eq(row.primitive, "Point")) return error.Unsupported;
    const a = row.root.simple;
    try c.checkFor(row.code, a, if (silo) &.{ "visualProminence", "inTheWater", "categoryOfSiloTank" } else &.{ "visualProminence", "inTheWater", "categoryOfLandmark", "function" });
    const notes = try c.Annotations.read(row.root.children, s.preferred_language, &.{});
    const wet = try c.flag(a, "inTheWater");
    const prominent = (try c.code(a, "visualProminence") orelse 0) == 1;
    const group: Str = if (wet) "12200" else if (prominent) "22220" else "32220";
    const priority: u8 = if (!silo and prominent) 18 else 12;
    try out.scale(a, s);
    if (wet) try out.add("AlertReference:NavHazard");
    if (!silo) try out.add("Hover:true");
    try out.start(group, priority, if (surface) "UnderRadar" else s.plane());
    var tower_name = false;
    if (surface) {
        try out.print("ColorFill:CHBRN;LineStyle:_simple_,,0.32,{s};LineInstruction:_simple_", .{if (prominent) "CHBLK" else "LANDF"});
    } else {
        const m = if (silo) tank(try c.code(a, "categoryOfSiloTank") orelse 0, prominent) else try landmark(a, prominent);
        try out.print("PointInstruction:{s}", .{m.symbol});
        tower_name = m.tower_name;
    }
    if (notes.name) |name| {
        if (tower_name) {
            try out.add("LocalOffset:3.51,3.51;TextAlignVertical:Center;FontColor:CHBLK");
            try out.print("ViewingGroup:26,{s};DrawingPriority:24", .{group});
            try out.textInstruction(name);
            try out.print("ViewingGroup:{s};DrawingPriority:{d}", .{ group, priority });
        } else try out.pointName(name, group);
    }
    try out.information(group, s, notes);
}

pub fn bridge(out: *c.Stream, row: anytype, s: c.Settings) c.Error!void {
    if (!c.oneOf(row.primitive, &.{ "Curve", "Surface" })) return error.Unsupported;
    const a = row.root.simple;
    try c.checkFor("Bridge", a, &.{"openingBridge"});
    const notes = try c.Annotations.read(row.root.children, s.preferred_language, &.{});
    try out.scale(a, s);
    try out.start("12210", 24, s.plane());
    try out.add("LineStyle:_simple_,,1.6,CHGRD;LineInstruction:_simple_");
    if (try c.flag(a, "openingBridge")) try out.add("PointInstruction:BRIDGE01");
    if (notes.name) |name| {
        try out.add("LocalOffset:3.51,3.51;FontColor:CHBLK;ViewingGroup:26,12210;DrawingPriority:24");
        try out.textInstruction(name);
        try out.add("ViewingGroup:12210;DrawingPriority:24");
    }
    try out.information("12210", s, notes);
}

test "a tower's function takes precedence over the first landmark category" {
    const Pair = struct { name: Str, value: Str };
    const a = [_]Pair{ .{ .name = "categoryOfLandmark", .value = "1,17" }, .{ .name = "function", .value = "31" } };
    const mark = try landmark(&a, true);
    try std.testing.expect(mark.tower_name);
    try std.testing.expectEqualStrings("TOWERS15", mark.symbol);
    try std.testing.expectEqualStrings("CAIRNS01", (try landmark(a[0..1], false)).symbol);
}
