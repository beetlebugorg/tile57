//! Point symbols for a sounding. The second digit names the glyph, the
//! first digit places it relative to the centre of the number.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const common = @import("common.zig");

pub const Quality = struct {
    approximate: bool = false,
    doubtful: bool = false,
    swept: bool = false,

    pub fn fromAttributes(attrs: anytype) common.Error!Quality {
        const horizontal = try common.code(attrs, "qualityOfHorizontalMeasurement") orelse 0;
        const vertical = try common.codes(12, attrs, "qualityOfVerticalMeasurement");
        const technique = try common.codes(20, attrs, "techniqueOfVerticalMeasurement");
        const status = try common.codes(20, attrs, "status");
        return .{
            .approximate = horizontal >= 2 and horizontal <= 9,
            .doubtful = status.isSet(18) or for ([_]u8{ 3, 4, 5, 8, 9 }) |n| {
                if (vertical.isSet(n)) break true;
            } else false,
            .swept = technique.isSet(4) or technique.isSet(18),
        };
    }
};

pub const Placement = enum { point, line };

fn digit(out: *common.Stream, style: u8, at: Placement, place: u8, n: u8) common.Error!void {
    if (at == .line) try out.add("LinePlacement:Relative,0.5");
    try out.add("PointInstruction:SOUND");
    try out.append(&.{ style, place, '0' + n });
}

pub fn draw(out: *common.Stream, metres: f64, safety_depth: f64, quality: Quality) common.Error!void {
    return drawAt(out, metres, safety_depth, quality, .point);
}

pub fn drawAt(out: *common.Stream, metres: f64, safety_depth: f64, quality: Quality, at: Placement) common.Error!void {
    const magnitude = @abs(metres);
    if (!(magnitude < 100000) or !std.math.isFinite(safety_depth)) return error.Unsupported;
    const shoal = metres <= safety_depth;
    const style: u8 = if (shoal) 'S' else 'G';
    const whole: u32 = @intFromFloat(magnitude);
    // Decide in metres. A whole sounding must never acquire an extra
    // tenths digit or move the other digits when converted to an integer.
    const has_fraction = magnitude > @floor(magnitude);
    const tenths = has_fraction and whole < 31;
    const shifted = if (whole < 100) tenths and whole >= 10 else whole < 1000 or whole >= 10000;
    if (at == .point) try out.add(if (shifted) "LocalOffset:1.6,0.0" else "LocalOffset:0.0,0.0");
    if (quality.swept) try digit(out, style, at, 'B', 1);
    if (quality.doubtful or quality.approximate) try digit(out, style, at, 'C', if (shoal) 3 else 2);
    if (metres < 0) try digit(out, style, at, 'A', if (whole < 10) 1 else if (has_fraction) 3 else 2);
    if (whole < 10) {
        try digit(out, style, at, '1', @intCast(whole));
    } else {
        const last = whole >= 1000;
        const upper = if (last) whole / 10 else whole;
        if (upper >= 1000) try digit(out, style, at, '3', @intCast(upper / 1000));
        if (upper >= 100) try digit(out, style, at, '2', @intCast(upper / 100 % 10));
        try digit(out, style, at, if (tenths) '2' else '1', @intCast(upper / 10 % 10));
        try digit(out, style, at, if (tenths) '1' else '0', @intCast(upper % 10));
        if (last) try digit(out, style, at, '4', @intCast(whole % 10));
    }
    if (tenths) {
        const scaled: u32 = @intFromFloat(magnitude * 10);
        try digit(out, style, at, '5', @intCast(scaled % 10));
    }
    if (at == .point) try out.add("LocalOffset:0.0,0.0");
}

test "soundings keep the tenths place only below 31 m" {
    var out = common.Stream{};
    try draw(&out, -2.7, 10, .{});
    try std.testing.expectEqualStrings("LocalOffset:0.0,0.0;PointInstruction:SOUNDSA1;PointInstruction:SOUNDS12;PointInstruction:SOUNDS57;LocalOffset:0.0,0.0", out.slice());
    out.len = 0;
    try draw(&out, 31.2, 10, .{});
    try std.testing.expectEqualStrings("LocalOffset:0.0,0.0;PointInstruction:SOUNDG13;PointInstruction:SOUNDG01;LocalOffset:0.0,0.0", out.slice());
}

test "an integral sounding has no tenths digit or fractional offset" {
    var out = common.Stream{};
    for (0..31) |n| {
        const depth: f64 = @floatFromInt(n);
        for ([_]f64{ depth, -depth }) |v| {
            out.len = 0;
            try draw(&out, v, 31, .{});
            try std.testing.expect(std.mem.startsWith(u8, out.slice(), "LocalOffset:0.0,0.0;"));
            try std.testing.expect(std.mem.indexOf(u8, out.slice(), "PointInstruction:SOUNDS5") == null);
            out.len = 0;
            try draw(&out, v + 0.5, 31, .{});
            try std.testing.expect(std.mem.indexOf(u8, out.slice(), "PointInstruction:SOUNDS55") != null);
        }
    }
}
