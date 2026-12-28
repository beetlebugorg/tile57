//! Buoys, beacons and virtual aids to navigation.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const c = @import("common.zig");
const Stream = c.Stream;
const Error = c.Error;
const Str = []const u8;

pub const Kind = enum {
    SpecialPurposeGeneralBeacon,
    LateralBeacon,
    SpecialPurposeGeneralBuoy,
    LateralBuoy,
    IsolatedDangerBuoy,
    CardinalBuoy,
    SafeWaterBuoy,
    VirtualAISAidToNavigation,
};

const Colours = struct {
    first: u16 = 0,
    second: u16 = 0,
    third: u16 = 0,

    fn parse(text: ?Str) Error!Colours {
        var out = Colours{};
        var parts = std.mem.splitScalar(u8, text orelse return out, ',');
        var i: usize = 0;
        while (parts.next()) |part| : (i += 1) {
            const n = std.fmt.parseInt(u16, part, 10) catch return error.Unsupported;
            switch (i) {
                0 => out.first = n,
                1 => out.second = n,
                2 => out.third = n,
                else => {},
            }
        }
        return out;
    }

    fn bands(self: Colours) bool {
        return self.first == self.third and ((self.first == 3 and self.second == 4) or (self.first == 4 and self.second == 3));
    }

    fn lateral(self: Colours, banded: bool) Str {
        if (banded and self.bands()) return if (self.first == 3) "30" else "31";
        return switch (self.first) {
            3 => "10",
            4 => "11",
            else => "01",
        };
    }

    fn cardinal(self: Colours) Str {
        if (self.first == 2 and self.second == 6) return if (self.third == 2) "23" else "22";
        if (self.first == 6 and self.second == 2) return if (self.third == 6) "25" else "24";
        return "01";
    }
};

fn symbol(buf: *[8]u8, stem: *const [6]u8, variant: Str) Str {
    @memcpy(buf[0..6], stem);
    @memcpy(buf[6..8], variant);
    return buf;
}

fn beacon(buf: *[8]u8, special: bool, shape: u16, category: u16, col: Colours, simple: bool, prominent: bool) Str {
    if (special) {
        // A prominent cairn keeps its shape, whatever the mark is for.
        if (shape == 6 and prominent) return "CAIRNS11";
        if (category == 18) return "NOTBRD11";
        if (category == 44) return if (simple) "BCNSPP13" else "BCNGEN01";
    }
    if (simple) {
        if (shape == 6 and (special or !col.bands())) return "CAIRNS01";
        if (special) return if (shape >= 3 and shape <= 5) "BCNSPP13" else "BCNSPP21";
        const stake = shape == 1 or shape == 2 or shape == 7;
        return switch (col.first) {
            3 => if (stake) "BCNLAT21" else "BCNLAT15",
            4 => if (stake) "BCNLAT22" else "BCNLAT16",
            else => "BCNDEF13",
        };
    }
    const suffix: Str = if (!special) col.lateral(true) else if (col.first == 6) "12" else if (col.first == 2 and shape == 3) "13" else "01";
    return switch (shape) {
        1 => "BCNSTK02",
        3 => symbol(buf, "BCNTOW", suffix),
        4 => "BCNLTC01",
        5, 7 => symbol(buf, "BCNGEN", suffix),
        6 => "CAIRNS01",
        else => "BCNGEN03",
    };
}

fn simpleBuoy(kind: Kind, shape: u16, category: u16, col: Colours) Str {
    return switch (kind) {
        .CardinalBuoy => switch (category) {
            1 => "BOYCAR01",
            2 => "BOYCAR02",
            3 => "BOYCAR03",
            4 => "BOYCAR04",
            else => "BOYDEF03",
        },
        .SafeWaterBuoy => "BOYSAW12",
        .IsolatedDangerBuoy => "BOYISD12",
        .SpecialPurposeGeneralBuoy => if (category == 9 or category == 15) "BOYSUP02" else switch (shape) {
            1 => "BOYSPP15",
            2 => "BOYSPP25",
            4, 5, 8 => "BOYSPP35",
            7 => "BOYSUP02",
            else => "BOYSPP11",
        },
        .LateralBuoy => blk: {
            const red = col.first == 3;
            if (!red and col.first != 4) break :blk "BOYDEF03";
            if (shape == 1) break :blk if (red) "BOYLAT14" else "BOYLAT13";
            if (shape == 2) break :blk if (red) "BOYLAT24" else "BOYLAT23";
            if (category == 2 or (category == 4 and col.bands())) break :blk if (red) "BOYLAT14" else "BOYLAT13";
            if (category == 1 or (category == 3 and col.bands())) break :blk if (red) "BOYLAT24" else "BOYLAT23";
            break :blk "BOYDEF03";
        },
        else => unreachable,
    };
}

fn buoy(buf: *[8]u8, kind: Kind, shape: u16, category: u16, col: Colours, simple: bool) Str {
    if (simple) return simpleBuoy(kind, shape, category, col);
    if (kind == .SpecialPurposeGeneralBuoy and (col.first != 6 or shape == 0 or shape > 6)) {
        if (category == 9) return "BOYSUP01";
        if (category == 15) return "BOYSUP03";
    }
    const stem: *const [6]u8 = switch (shape) {
        1 => "BOYCON",
        2 => "BOYCAN",
        3 => "BOYSPH",
        4 => "BOYPIL",
        5 => "BOYSPR",
        6 => "BOYBAR",
        7 => return "BOYSUP01",
        8 => return "BOYSPR01",
        else => return "BOYGEN03",
    };
    const tall = shape == 4 or shape == 5;
    const variant: Str = switch (kind) {
        .LateralBuoy => col.lateral(shape != 3 and shape != 6),
        .SpecialPurposeGeneralBuoy => if (col.first == 6) "12" else "01",
        .IsolatedDangerBuoy => if (tall and col.first == 2 and col.second == 3 and col.third == 2) "40" else "01",
        .SafeWaterBuoy => if ((tall or shape == 3) and col.first == 3 and col.second == 1) "50" else "01",
        .CardinalBuoy => if (tall) col.cardinal() else "01",
        else => unreachable,
    };
    return symbol(buf, stem, variant);
}

// The fixed and floating versions of a shape have different feet. Keep
// the shape code as the subscript, including zero for a missing shape.
const fixed_topmarks = [_]u8{ 0, 22, 24, 30, 32, 33, 34, 85, 86, 36, 28, 27, 14, 25, 26, 88, 87, 0, 30, 33, 34, 33, 34, 34, 22, 24, 30, 86, 89, 22, 86, 14, 30 };
const floating_topmarks = [_]u8{ 0, 2, 4, 10, 12, 13, 14, 65, 17, 16, 8, 7, 14, 5, 6, 0, 0, 0, 10, 13, 14, 13, 14, 14, 2, 4, 10, 17, 18, 2, 17, 14, 10 };

fn topmark(out: *Stream, fixed: bool, group: Str, children: anytype, settings: c.Settings) Error!void {
    if (settings.simplified_symbols) return;
    for (children) |child| {
        if (!c.eq(child.code, "topmark")) continue;
        if (child.nodes.len != 1) return error.Unsupported;
        const shape = try c.code(child.nodes[0].simple, "topmarkDaymarkShape") orelse return error.Unsupported;
        const marks = if (fixed) &fixed_topmarks else &floating_topmarks;
        const number = if (shape < marks.len) marks[shape] else 0;
        try out.print("ViewingGroup:{s},27050", .{group});
        if (number == 0) {
            try out.add(if (fixed) "PointInstruction:TMARDEF1" else "PointInstruction:TMARDEF2");
        } else {
            try out.print("PointInstruction:TOPMAR{d:0>2}", .{number});
        }
        try out.print("ViewingGroup:{s}", .{group});
    }
}

pub fn draw(out: *Stream, kind: Kind, _: usize, row: anytype, s: c.Settings) Error!void {
    if (!c.eq(row.primitive, "Point")) return error.Unsupported;
    const a = row.root.simple;
    const notes = try c.Annotations.read(row.root.children, s.preferred_language, &.{"topmark"});
    try out.scale(a, s);
    try out.add("AlertReference:NavHazard");
    if (kind == .VirtualAISAidToNavigation) {
        try c.checkFor(@tagName(kind), a, &.{"virtualAISAidToNavigationType"});
        const subtype = virtualSymbol(try c.code(a, "virtualAISAidToNavigationType"));
        try out.print("DisplayPlane:UnderRadar;ViewingGroup:21020;DrawingPriority:18;PointInstruction:VATON{d:0>2}", .{subtype});
        if (notes.name) |name| try out.pointName(name, "27240");
        return out.information("27240", s, notes);
    }
    const fixed = kind == .LateralBeacon or kind == .SpecialPurposeGeneralBeacon;
    const key: Str = if (fixed) "beaconShape" else "buoyShape";
    const cat: Str = switch (kind) {
        .CardinalBuoy => "categoryOfCardinalMark",
        .LateralBuoy, .LateralBeacon => "categoryOfLateralMark",
        else => "categoryOfSpecialPurposeMark",
    };
    const special = kind == .SpecialPurposeGeneralBeacon;
    try c.checkFor(@tagName(kind), a, if (special) &.{ key, cat, "colour", "visualProminence" } else &.{ key, cat, "colour" });
    const prominent = special and (try c.code(a, "visualProminence") orelse 0) == 1;
    const shape = try c.code(a, key) orelse 0;
    const category = try c.code(a, cat) orelse 0;
    const colours = try Colours.parse(c.value(a, "colour"));
    var buf: [8]u8 = undefined;
    const mark = if (fixed) beacon(&buf, special, shape, category, colours, s.simplified_symbols, prominent) else buoy(&buf, kind, shape, category, colours, s.simplified_symbols);
    const group: Str = if (fixed) "27020" else "27010";
    try out.add("Hover:true");
    try out.start(group, 24, s.plane());
    try out.print("PointInstruction:{s}", .{mark});
    try topmark(out, fixed, group, row.root.children, s);
    if (notes.name) |name| {
        const x: Str = if (c.oneOf(mark, &.{ "BOYSUP01", "BOYSUP03" }) or (kind == .SpecialPurposeGeneralBuoy and shape == 8 and !s.simplified_symbols)) "-7.02" else "-3.51";
        const y: Str = if (kind == .LateralBeacon and c.eq(mark, "BCNLTC01")) "7.02" else "3.51";
        try out.print("LocalOffset:{s},{s};TextAlignHorizontal:End;FontSize:10;FontColor:CHBLK;ViewingGroup:21,{s};DrawingPriority:24;TextInstruction:{s} ", .{ x, y, group, if (fixed) "bn" else "by" });
        try out.escaped(name);
        try out.print("ViewingGroup:{s};DrawingPriority:24", .{group});
    }
    try out.information(group, s, notes);
}

test "lateral marks distinguish red and green bands and a spar from a sphere" {
    const t = std.testing;
    var buf: [8]u8 = undefined;
    const red = try Colours.parse("3,4,3");
    const green = try Colours.parse("4,3,4");
    try t.expectEqualStrings("BOYSPR30", buoy(&buf, .LateralBuoy, 5, 3, red, false));
    try t.expectEqualStrings("BOYSPH11", buoy(&buf, .LateralBuoy, 3, 3, green, false));
    try t.expectEqualStrings("BOYLAT23", buoy(&buf, .LateralBuoy, 5, 3, green, true));
    try t.expectEqualStrings("BOYLAT14", buoy(&buf, .LateralBuoy, 1, 3, red, true));
    try t.expectEqualStrings("BCNTOW31", beacon(&buf, false, 3, 0, green, false, false));
    for ([_]bool{ false, true }) |simple| {
        try t.expectEqualStrings("CAIRNS11", beacon(&buf, true, 6, 18, .{}, simple, true));
        try t.expectEqualStrings("CAIRNS01", beacon(&buf, true, 6, 0, .{}, simple, false));
        try t.expectEqualStrings("NOTBRD11", beacon(&buf, true, 1, 18, .{}, simple, true));
    }
}

/// Twelve types have a symbol with the number of the type. Any other
/// type, and an aid with no type, has the general symbol 0.
fn virtualSymbol(kind: ?u16) u16 {
    return switch (kind orelse 0) {
        1...12 => |n| n,
        else => 0,
    };
}

test "a virtual aid of an unknown type has the general symbol" {
    const cases = [_]struct { ?u16, u16 }{ .{ null, 0 }, .{ 0, 0 }, .{ 1, 1 }, .{ 7, 7 }, .{ 12, 12 }, .{ 13, 0 } };
    for (cases) |case| try std.testing.expectEqual(case[1], virtualSymbol(case[0]));
}
