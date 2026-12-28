//! Buoys, beacons and virtual aids to navigation.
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

pub const Kind = enum {
    SpecialPurposeGeneralBeacon,
    LateralBeacon,
    CardinalBeacon,
    IsolatedDangerBeacon,
    SafeWaterBeacon,
    SpecialPurposeGeneralBuoy,
    LateralBuoy,
    IsolatedDangerBuoy,
    CardinalBuoy,
    SafeWaterBuoy,
    EmergencyWreckMarkingBuoy,
    InstallationBuoy,
    LightFloat,
    LightVessel,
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

    fn redWhite(self: Colours) bool {
        return (self.first == 3 and self.second == 1) or (self.first == 1 and self.second == 3);
    }

    fn danger(self: Colours) bool {
        return self.first == 2 and self.second == 3 and self.third == 2;
    }
};

/// What a mark is for. A special mark can have several purposes.
const Purpose = struct { category: u16 = 0, listed: std.StaticBitSet(64) = .empty };

fn symbol(buf: *[8]u8, stem: *const [6]u8, variant: Str) Str {
    @memcpy(buf[0..6], stem);
    @memcpy(buf[6..8], variant);
    return buf;
}

fn beacon(buf: *[8]u8, kind: Kind, shape: u16, purpose: Purpose, col: Colours, simple: bool, prominent: bool) Str {
    const special = kind == .SpecialPurposeGeneralBeacon;
    const stake = shape == 1 or shape == 2 or shape == 7;
    if (special) {
        // A prominent cairn keeps its shape, whatever the mark is for.
        if (shape == 6 and prominent) return "CAIRNS11";
        if (purpose.listed.isSet(18)) return "NOTBRD11";
        if (purpose.listed.isSet(44)) return if (simple) "BCNSPP13" else "BCNGEN01";
    }
    const cairn: Str = if (prominent) "CAIRNS11" else "CAIRNS01";
    if (simple) {
        switch (kind) {
            .CardinalBeacon => return if (purpose.category >= 1 and purpose.category <= 4) symbol(buf, "BCNCAR", &.{ '0', '0' + @as(u8, @intCast(purpose.category)) }) else "BCNDEF13",
            .IsolatedDangerBeacon => return "BCNISD21",
            .SafeWaterBeacon => return if (stake) "BCNSAW21" else "BCNSAW13",
            else => {},
        }
        if (shape == 6 and (special or !col.bands())) return cairn;
        if (special) return if (shape >= 3 and shape <= 5) "BCNSPP13" else "BCNSPP21";
        return switch (col.first) {
            3 => if (stake) "BCNLAT21" else "BCNLAT15",
            4 => if (stake) "BCNLAT22" else "BCNLAT16",
            else => "BCNDEF13",
        };
    }
    const suffix: Str = switch (kind) {
        .LateralBeacon => col.lateral(true),
        .CardinalBeacon => col.cardinal(),
        .IsolatedDangerBeacon => if (col.danger()) "40" else "01",
        .SafeWaterBeacon => if (col.redWhite()) "50" else "01",
        else => if (col.first == 6) "12" else if (col.first == 2 and shape == 3) "13" else "01",
    };
    return switch (shape) {
        1 => "BCNSTK02",
        2 => if (kind != .LateralBeacon) "BCNGEN03" else switch (purpose.category) {
            1 => "PRICKE03",
            2 => "PRICKE04",
            else => "BCNGEN03",
        },
        3 => symbol(buf, "BCNTOW", suffix),
        4 => "BCNLTC01",
        5, 7 => symbol(buf, "BCNGEN", suffix),
        6 => if (special or kind == .LateralBeacon) cairn else "BCNGEN03",
        else => "BCNGEN03",
    };
}

fn simpleBuoy(kind: Kind, shape: u16, purpose: Purpose, col: Colours) Str {
    const category = purpose.category;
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
        .EmergencyWreckMarkingBuoy => "BOYNDM02",
        .InstallationBuoy => "BOYMOR11",
        .LightFloat => "LITFLT02",
        .LightVessel => "LITVES02",
        .SpecialPurposeGeneralBuoy => if ((purpose.listed.isSet(9) or purpose.listed.isSet(15)) and
            !(shape == 1 or shape == 2) and !(purpose.listed.isSet(54) and (shape == 4 or shape == 5)))
            "BOYSUP02"
        else if ((purpose.listed.isSet(9) or purpose.listed.isSet(15)) and (shape == 1 or shape == 2) and
            !purpose.listed.isSet(19) and !purpose.listed.isSet(54))
            "BOYSUP02"
        else switch (shape) {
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

fn buoy(buf: *[8]u8, kind: Kind, shape: u16, purpose: Purpose, col: Colours, simple: bool) Str {
    if (simple) return simpleBuoy(kind, shape, purpose, col);
    switch (kind) {
        .InstallationBuoy => return "BOYINB01",
        .LightFloat => return "LITFLT01",
        .LightVessel => return "LITVES01",
        .EmergencyWreckMarkingBuoy => return switch (shape) {
            3 => "BOYSPH60",
            4 => "BOYPIL60",
            5 => "BOYSPR60",
            else => "BOYGEN03",
        },
        // A cone or a can has no form of its own here.
        .SafeWaterBuoy => if (shape == 1 or shape == 2) return "BOYGEN03",
        else => {},
    }
    if (kind == .SpecialPurposeGeneralBuoy and (col.first != 6 or shape == 0 or shape > 6)) {
        if (purpose.listed.isSet(9)) return "BOYSUP01";
        if (purpose.listed.isSet(15)) return "BOYSUP03";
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
        .IsolatedDangerBuoy => if (tall and col.danger()) "40" else "01",
        .SafeWaterBuoy => if ((tall or shape == 3) and col.redWhite()) "50" else "01",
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
        const shape = try c.code(child.nodes[0].simple, "topmarkDaymarkShape") orelse 0;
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
    const notes = try c.Annotations.read(row.code, row.root, s.preferred_language, &.{"topmark"});
    try out.scale(a, s);
    try out.add("AlertReference:NavHazard");
    if (kind == .VirtualAISAidToNavigation) {
        try c.checkFor(@tagName(kind), a, &.{"virtualAISAidToNavigationType"});
        const subtype = virtualSymbol(try c.code(a, "virtualAISAidToNavigationType"));
        try out.print("DisplayPlane:UnderRadar;ViewingGroup:21020;DrawingPriority:18;PointInstruction:VATON{d:0>2}", .{subtype});
        if (notes.name) |name| try out.pointName(name, "27240");
        return out.information("27240", s, notes);
    }
    const fixed = switch (kind) {
        .SpecialPurposeGeneralBeacon, .LateralBeacon, .CardinalBeacon, .IsolatedDangerBeacon, .SafeWaterBeacon => true,
        else => false,
    };
    const vessel = kind == .LightVessel or kind == .LightFloat;
    const key: Str = if (fixed) "beaconShape" else "buoyShape";
    const cat: Str = switch (kind) {
        .CardinalBuoy, .CardinalBeacon => "categoryOfCardinalMark",
        .LateralBuoy, .LateralBeacon => "categoryOfLateralMark",
        else => "categoryOfSpecialPurposeMark",
    };
    const special = kind == .SpecialPurposeGeneralBeacon;
    try c.checkFor(@tagName(kind), a, &.{ key, cat, "colour", "visualProminence" });
    const prominent = (try c.code(a, "visualProminence") orelse 0) == 1;
    const shape = try c.code(a, key) orelse 0;
    const several = special or kind == .SpecialPurposeGeneralBuoy;
    const purpose: Purpose = if (several) .{ .listed = try c.codes(64, a, cat) } else .{ .category = try c.code(a, cat) orelse 0 };
    const colours = try Colours.parse(c.value(a, "colour"));
    var buf: [8]u8 = undefined;
    const mark = if (fixed) beacon(&buf, kind, shape, purpose, colours, s.simplified_symbols, prominent) else buoy(&buf, kind, shape, purpose, colours, s.simplified_symbols);
    const group: Str = if (fixed) "27020" else if (kind == .LightVessel) "27011" else "27010";
    if (!vessel) try out.add("Hover:true");
    try out.start(group, 24, s.plane());
    try out.print("PointInstruction:{s}", .{mark});
    if (kind != .InstallationBuoy and kind != .LightVessel) try topmark(out, fixed, group, row.root.children, s);
    if (notes.name) |name| {
        const x: Str = if (c.oneOf(mark, &.{ "BOYSUP01", "BOYSUP03" }) or (kind == .SpecialPurposeGeneralBuoy and shape == 8 and !s.simplified_symbols)) "-7.02" else "-3.51";
        // The name goes lower at a tall mark that has no colour. At an
        // isolated danger it goes lower at each mark.
        const lower = fixed and !special and !s.simplified_symbols and
            (kind == .IsolatedDangerBeacon or c.oneOf(mark, &.{ "BCNTOW01", "BCNLTC01", "BCNGEN01" }));
        const y: Str = if (lower) "7.02" else "3.51";
        try out.print("LocalOffset:{s},{s};TextAlignHorizontal:End;FontSize:10;FontColor:CHBLK", .{ x, y });
        try out.named("21", group, 24, if (fixed) "bn " else if (kind == .LightVessel) "LtV " else "by ", name);
    }
    try out.information(group, s, notes);
}

test "lateral marks distinguish red and green bands and a spar from a sphere" {
    const t = std.testing;
    var buf: [8]u8 = undefined;
    const red = try Colours.parse("3,4,3");
    const green = try Colours.parse("4,3,4");
    try t.expectEqualStrings("BOYSPR30", buoy(&buf, .LateralBuoy, 5, .{ .category = 3 }, red, false));
    try t.expectEqualStrings("BOYSPH11", buoy(&buf, .LateralBuoy, 3, .{ .category = 3 }, green, false));
    try t.expectEqualStrings("BOYLAT23", buoy(&buf, .LateralBuoy, 5, .{ .category = 3 }, green, true));
    try t.expectEqualStrings("BOYLAT14", buoy(&buf, .LateralBuoy, 1, .{ .category = 3 }, red, true));
    try t.expectEqualStrings("BCNTOW31", beacon(&buf, .LateralBeacon, 3, .{}, green, false, false));
    var board = Purpose{};
    board.listed.set(18);
    for ([_]bool{ false, true }) |simple| {
        try t.expectEqualStrings("CAIRNS11", beacon(&buf, .SpecialPurposeGeneralBeacon, 6, board, .{}, simple, true));
        try t.expectEqualStrings("CAIRNS01", beacon(&buf, .SpecialPurposeGeneralBeacon, 6, .{}, .{}, simple, false));
        try t.expectEqualStrings("NOTBRD11", beacon(&buf, .SpecialPurposeGeneralBeacon, 1, board, .{}, simple, true));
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
