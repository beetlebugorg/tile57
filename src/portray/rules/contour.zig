//! Depth contours. The prefix of a SAFCON digit selects its offset
//! from the centre of the label, independently of the depth units.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const c = @import("common.zig");

fn digit(out: *c.Stream, at: u8, n: u32) c.Error!void {
    try out.add("PointInstruction:SAFCON");
    try out.append(&.{ at, '0' + @as(u8, @intCast(n % 10)) });
}

/// The value of a contour line, as symbols of digits.
pub fn label(out: *c.Stream, value: f64) c.Error!void {
    if (value < 0 or value >= 100000) return;
    const metres: u32 = @intFromFloat(value);
    const places: []const u8 = switch (metres) {
        0...9 => "0",
        10...99 => "21",
        100...999 => "809",
        1000...9999 => "3217",
        else => "43217",
    };
    var divisor: u32 = switch (places.len) {
        1 => 1,
        2 => 10,
        3 => 100,
        4 => 1000,
        else => 10000,
    };
    for (places) |at| {
        try digit(out, at, metres / divisor);
        divisor /= 10;
    }
    if (metres <= 30 and value != @as(f64, @floatFromInt(metres)))
        try digit(out, if (metres < 10) '6' else '5', @intFromFloat(value * 10));
}

pub fn draw(out: *c.Stream, id: usize, row: anytype, ctx: c.Settings) c.Error!void {
    if (!c.eq(row.primitive, "Curve")) return error.Unsupported;
    const a = row.root.simple;
    try c.checkFor("DepthContour", a, &.{ "valueOfDepthContour", "qualityOfHorizontalMeasurement" });
    const notes = try c.Annotations.read(row.code, row.root, ctx.preferred_language, &.{});
    const q = try c.code(a, "qualityOfHorizontalMeasurement") orelse 0;
    if (q > 11) return error.Unsupported;
    const value = try c.number(a, "valueOfDepthContour") orelse 0;
    try out.scale(a, ctx);
    try out.start("33020", 15, ctx.plane());
    const dashed = "Dash:0,3.6;LineStyle:_simple_,5.4,0.32,DEPCN";
    const solid = "LineStyle:_simple_,,0.32,DEPCN";
    if (ctx.mixed_accuracy) {
        // The doubtful edges are one dashed line, and then the others one line.
        for ([_]bool{ true, false }) |doubtful| {
            try out.add(if (doubtful) dashed else solid);
            if (!@hasField(@TypeOf(row), "boundary")) return error.Unsupported;
            for (row.boundary) |edge| if (edge.approximate == doubtful) try out.print("SpatialReference:{d}#E{s}", .{ edge.rcid, if (edge.reverse) @as([]const u8, ",false") else "" });
            try out.add("LineInstruction:_simple_;ClearGeometry");
        }
    } else {
        try out.add(if (q >= 2 and q <= 9) dashed else solid);
        try out.print("SpatialReference:{d}#C;LineInstruction:_simple_;ClearGeometry", .{id});
    }
    try out.add("ViewingGroup:33020,90031;LinePlacement:Relative,0.5,,true");
    try label(out, value);
    try out.information("33020", ctx, notes);
}

test "contours: truncated tenths through 30 metres and centred deep labels" {
    const t = std.testing;
    var s = c.Stream{};
    try label(&s, 30.99);
    try t.expectEqualStrings("PointInstruction:SAFCON23;PointInstruction:SAFCON10;PointInstruction:SAFCON59", s.slice());
    s.len = 0;
    try label(&s, 31.99);
    try t.expectEqualStrings("PointInstruction:SAFCON23;PointInstruction:SAFCON11", s.slice());
    s.len = 0;
    try label(&s, 123.5);
    try t.expectEqualStrings("PointInstruction:SAFCON81;PointInstruction:SAFCON02;PointInstruction:SAFCON93", s.slice());
}
