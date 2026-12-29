//! Bridge spans carry their own clearance labels. The parent bridge
//! supplies the name and the shared geometry in the joined result.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const c = @import("common.zig");
const fixed = @import("decimal.zig").fixed;
const Str = []const u8;

pub const complexes = [_]Str{ "verticalClearanceFixed", "verticalClearanceClosed", "verticalClearanceOpen", "horizontalClearanceFixed", "horizontalClearanceOpen" };

/// The height of an open bridge that lets everything pass.
const unlimited = "\u{221E}";

/// The heights and widths of one feature. A node can be there with no value.
pub const Clearances = struct {
    // The order of `complexes`.
    present: [5]bool = @splat(false),
    raw: [5]?Str = @splat(null),

    pub fn read(class: Str, children: anytype) c.Error!Clearances {
        var self = Clearances{};
        for (complexes, 0..) |name, i| {
            const node = try c.single(children, name) orelse continue;
            const field: Str = if (i < 3) "verticalClearanceValue" else "horizontalClearanceValue";
            const open = i == 2;
            try c.checkFor(class, node.simple, if (open) &.{ field, "verticalClearanceUnlimited" } else &.{field});
            self.present[i] = true;
            self.raw[i] = if (open and try c.flag(node.simple, "verticalClearanceUnlimited")) unlimited else c.value(node.simple, field);
        }
        return self;
    }

    pub fn horizontal(self: Clearances) bool {
        return self.present[3] or self.present[4];
    }

    pub fn any(self: Clearances) bool {
        return std.mem.indexOfScalar(bool, &self.present, true) != null;
    }

    /// One label on each line, from the place `at` upwards. With a width below them,
    /// the closed and the open height share one line.
    pub fn draw(self: Clearances, out: *c.Stream, group: Str, at: Place) c.Error!void {
        const width: ?Str = if (self.present[3]) self.raw[3] else self.raw[4];
        const fixed_height = self.present[0];
        const closed: ?Str = if (fixed_height) null else self.raw[1];
        const open: ?Str = if (fixed_height) null else self.raw[2];
        if (self.raw[0] == null and closed == null and open == null and width == null) return;
        var line = Lines{ .out = out, .group = group, .at = at };
        try line.offset();
        try out.add("FontColor:CHBLK");
        if (self.raw[0]) |v| {
            try line.write("V.clr ", v, null);
            try line.next();
        }
        if (closed) |v| {
            const shared = if (width != null) open else null;
            try line.write("V.clr cl ", v, shared);
            try line.next();
        }
        if (open) |v| if (closed == null or width == null) {
            try line.write("V.clr op ", v, null);
            try line.next();
        };
        if (width) |v| try line.write(if (self.present[3]) "H.clr " else "H.clr op ", v, null);
    }
};

/// A place beside the object. `y` is in hundredths of a millimetre.
pub const Place = struct {
    x: Str,
    y: i32,

    /// The place of line `n` of a text that is centred on the object.
    pub fn line(x: Str, n: u8) Place {
        return .{ .x = x, .y = -351 * @as(i32, n) };
    }
};

const Lines = struct {
    out: *c.Stream,
    group: Str,
    at: Place,

    fn offset(self: Lines) c.Error!void {
        try self.out.print("LocalOffset:{s},{d}", .{ self.at.x, @as(f64, @floatFromInt(self.at.y)) / 100 });
    }

    fn next(self: *Lines) c.Error!void {
        self.at.y -= 351;
        try self.offset();
    }

    fn number(buf: *[32]u8, raw: Str) c.Error!Str {
        return if (c.eq(raw, unlimited)) raw else fixed(buf, raw, 1, 4);
    }

    fn write(self: Lines, prefix: Str, raw: Str, open: ?Str) c.Error!void {
        var buf: [32]u8 = undefined;
        try self.out.print("ViewingGroup:11,{s};DrawingPriority:24;TextInstruction:{s}{s}", .{ self.group, prefix, try number(&buf, raw) });
        if (open) |v| {
            try self.out.escaped("; op ");
            try self.out.append(try number(&buf, v));
        }
        try self.out.print("ViewingGroup:{s};DrawingPriority:24", .{self.group});
    }
};

pub fn draw(out: *c.Stream, row: anytype, settings: c.Settings) c.Error!void {
    const area = c.eq(row.primitive, "Surface");
    if (!area and !c.eq(row.primitive, "Curve")) return error.Unsupported;
    const attrs = row.root.simple;
    const opens = c.eq(row.code, "SpanOpening");
    try c.checkFor(row.code, attrs, &.{ "verticalClearanceFixed", "verticalClearanceClosed", "verticalClearanceOpen", "horizontalClearanceValue", "categoryOfOpeningBridge", "openingBridge" });
    const notes = try c.Annotations.read(row.code, row.root, settings.preferred_language, &complexes);
    const clearances = try Clearances.read(row.code, row.root.children);
    // The alert depends on this height. The adapter always supplies it, and
    // an unknown height needs the alert as much as a low one. Without it the
    // reference cannot draw the span and shows the unknown mark.
    if (!clearances.present[@intFromBool(opens)]) return c.unknown(out, row, settings);
    if (!std.math.isFinite(settings.safety_height)) return error.Unsupported;
    const low = if (clearances.raw[@intFromBool(opens)]) |raw|
        (std.fmt.parseFloat(f64, raw) catch return error.Unsupported) <= settings.safety_height
    else
        true;
    try out.scale(attrs, settings);
    if (low) try out.add("AlertReference:NavHazard");
    try out.start("12210", 24, settings.plane());
    if (opens and area) try out.add("PointInstruction:BRIDGE01");
    try out.add(if (area) "LineStyle:_simple_,,1.28,CHGRD;LineInstruction:_simple_" else "LineStyle:_simple_,,1.6,CHGRD;LineInstruction:_simple_");
    if (opens and !area) try out.add("PointInstruction:BRIDGE01");
    if (!area) {
        try out.add("TextAlignHorizontal:Center;TextAlignVertical:Center");
    } else if (!opens) {
        try out.add("TextAlignHorizontal:Center");
    }
    try clearances.draw(out, "12210", .line(if (opens and area) "3.51" else "0", @intFromBool(!area)));
    try out.information("12210", settings, notes);
}

test "a low or an unknown height alerts, and a width joins the two heights on one line" {
    const t = std.testing;
    const Pair = struct { name: Str, value: Str };
    const Node = struct { simple: []const Pair };
    const Child = struct { code: Str, nodes: []const Node };
    const cfg = c.Settings{ .contours = .{ .shallow = 2, .safety = 10, .deep = 30, .four_shades = true }, .shared_edges = false, .safety_height = 5 };
    const height = "verticalClearanceValue";
    const closed = Child{ .code = "verticalClearanceClosed", .nodes = &.{.{ .simple = &.{.{ .name = height, .value = "5" }} }} };
    const open = Child{ .code = "verticalClearanceOpen", .nodes = &.{.{ .simple = &.{.{ .name = height, .value = "21.3" }} }} };
    const width = Child{ .code = "horizontalClearanceFixed", .nodes = &.{.{ .simple = &.{.{ .name = "horizontalClearanceValue", .value = "88.3" }} }} };
    const unknown = Child{ .code = "verticalClearanceFixed", .nodes = &.{.{ .simple = &.{} }} };
    const none: []const Pair = &.{};
    var out = c.Stream{};
    try draw(&out, .{ .code = "SpanOpening", .primitive = "Curve", .root = .{ .simple = none, .children = @as([]const Child, &.{ closed, open, width }) } }, cfg);
    try t.expectEqualStrings("AlertReference:NavHazard;ViewingGroup:12210;DrawingPriority:24;DisplayPlane:UnderRadar;LineStyle:_simple_,,1.6,CHGRD;LineInstruction:_simple_;PointInstruction:BRIDGE01;TextAlignHorizontal:Center;TextAlignVertical:Center;LocalOffset:0,-3.51;FontColor:CHBLK;ViewingGroup:11,12210;DrawingPriority:24;TextInstruction:V.clr cl  5.0&s op 21.3;ViewingGroup:12210;DrawingPriority:24;LocalOffset:0,-7.02;ViewingGroup:11,12210;DrawingPriority:24;TextInstruction:H.clr 88.3;ViewingGroup:12210;DrawingPriority:24", out.slice());
    out.len = 0;
    var high = cfg;
    high.safety_height = 4.9;
    try draw(&out, .{ .code = "SpanOpening", .primitive = "Surface", .root = .{ .simple = none, .children = @as([]const Child, &.{ closed, open }) } }, high);
    try t.expectEqualStrings("ViewingGroup:12210;DrawingPriority:24;DisplayPlane:UnderRadar;PointInstruction:BRIDGE01;LineStyle:_simple_,,1.28,CHGRD;LineInstruction:_simple_;LocalOffset:3.51,0;FontColor:CHBLK;ViewingGroup:11,12210;DrawingPriority:24;TextInstruction:V.clr cl  5.0;ViewingGroup:12210;DrawingPriority:24;LocalOffset:3.51,-3.51;ViewingGroup:11,12210;DrawingPriority:24;TextInstruction:V.clr op 21.3;ViewingGroup:12210;DrawingPriority:24;LocalOffset:3.51,-7.02", out.slice());
    out.len = 0;
    try draw(&out, .{ .code = "SpanFixed", .primitive = "Surface", .root = .{ .simple = none, .children = @as([]const Child, &.{unknown}) } }, cfg);
    try t.expectEqualStrings("AlertReference:NavHazard;ViewingGroup:12210;DrawingPriority:24;DisplayPlane:UnderRadar;LineStyle:_simple_,,1.28,CHGRD;LineInstruction:_simple_;TextAlignHorizontal:Center", out.slice());
}
