//! The instruction protocol represents geographic angles and ray lengths
//! with 14 significant digits and a decimal point, even for whole degrees.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause
const std = @import("std");
const Error = @import("common.zig").Error;

/// The supported range needs neither negative nor scientific notation.
/// Round the binary fraction once. Multiplying in f64 first would lose
/// the last digit for narrow sectors that cross the zero bearing.
pub fn geographic(buf: *[32]u8, value: f64) Error![]const u8 {
    if (!(value >= 0 and value < 1e10)) return error.Unsupported;
    if (@trunc(value) == value) return std.fmt.bufPrint(buf, "{d}.0", .{@as(u64, @intFromFloat(value))}) catch unreachable;
    if (value < 1e-4) return error.Unsupported;
    var places: usize = 17;
    var factor: u64 = 100_000_000_000_000_000;
    var limit: f64 = 0.001;
    while (value >= limit) {
        limit *= 10;
        places -= 1;
        factor /= 10;
    }
    const bits: u64 = @bitCast(value);
    const mantissa = (bits & ((1 << 52) - 1)) | (1 << 52);
    const shift: u7 = @intCast(1075 - (bits >> 52));
    const product = @as(u128, mantissa) * factor;
    const low = product & ((@as(u128, 1) << shift) - 1);
    const half = @as(u128, 1) << (shift - 1);
    var digits: u64 = @intCast(product >> shift);
    if (low > half or (low == half and digits & 1 != 0)) digits += 1;
    while (places > 1 and digits % 10 == 0) {
        digits /= 10;
        places -= 1;
    }
    var i: usize = buf.len;
    for (0..places) |_| {
        i -= 1;
        buf[i] = '0' + @as(u8, @intCast(digits % 10));
        digits /= 10;
    }
    i -= 1;
    buf[i] = '.';
    while (true) {
        i -= 1;
        buf[i] = '0' + @as(u8, @intCast(digits % 10));
        digits /= 10;
        if (digits == 0) break;
    }
    return buf[i..];
}

test "geographic formatting retains the last significant digit of a narrow sector" {
    const t = std.testing;
    var buf: [32]u8 = undefined;
    try t.expectEqualStrings("180.0", try geographic(&buf, 180));
    try t.expectEqualStrings("0.099999999999994", try geographic(&buf, 0.09999999999999432));
    try t.expectEqualStrings("0.10000000000002", try geographic(&buf, 0.10000000000002274));
    try t.expectEqualStrings("0.00010000000003174", try geographic(&buf, 0.00010000000003174137));
    try t.expectError(error.Unsupported, geographic(&buf, std.math.nan(f64)));
}

/// Chart reals in the reference host are scaled one decimal place at
/// a time. Rounding only once can disagree after subtracting 180 degrees.
pub fn scaled(raw: []const u8) Error!f64 {
    var v: u64 = 0;
    var fractional = false;
    var places: usize = 0;
    var n: usize = 0;
    for (raw) |digit| {
        if (digit == '.' and !fractional) {
            fractional = true;
            continue;
        }
        if (!std.ascii.isDigit(digit) or n == 15) return error.Unsupported;
        v = 10 * v + digit - '0';
        n += 1;
        if (fractional) places += 1;
    }
    if (n == 0) return error.Unsupported;
    var result: f64 = @floatFromInt(v);
    for (0..places) |_| result /= 10;
    return result;
}

fn unsigned(raw: []const u8) []const u8 {
    return if (raw.len > 0 and (raw[0] == '-' or raw[0] == '+')) raw[1..] else raw;
}

/// Preserve the source precision of a point variation. A depth label
/// drops trailing zeros. Read the number first to check the syntax.
pub fn label(buf: *[32]u8, raw: []const u8, trim: bool) Error![]const u8 {
    const number = unsigned(raw);
    const magnitude = try scaled(number);
    const dot = std.mem.indexOfScalar(u8, number, '.') orelse number.len;
    const whole = std.mem.trimStart(u8, number[0..dot], "0");
    const digits = if (dot < number.len) number[dot + 1 ..] else "";
    const fraction = if (trim) std.mem.trimEnd(u8, digits, "0") else digits;
    return std.fmt.bufPrint(buf, "{s}{s}{s}{s}", .{
        if (raw[0] == '-' and magnitude != 0) "-" else "",
        if (whole.len == 0) "0" else whole,
        if (fraction.len > 0) "." else "",
        fraction,
    }) catch error.Unsupported;
}

/// Round to nearest, ties to even. The product alone can lose the side
/// of the half-unit boundary, so subtract that boundary in the same step.
pub fn fixed(buf: *[32]u8, raw: []const u8, comptime places: u2, comptime width: usize) Error![]const u8 {
    comptime std.debug.assert(places <= 2 and width <= 32);
    const magnitude = try scaled(unsigned(raw));
    if (magnitude > 1e6) return error.Unsupported;
    const sign: []const u8 = if (raw[0] == '-' and magnitude != 0) "-" else "";
    const factor = switch (places) {
        0 => 1.0,
        1 => 10.0,
        2 => 100.0,
        else => unreachable,
    };
    const base = @floor(magnitude * factor);
    const side = @mulAdd(f64, magnitude, factor, -(base + 0.5));
    var n: u32 = @intFromFloat(base);
    if (side > 0 or (side == 0 and n & 1 != 0)) n += 1;
    const result = switch (places) {
        0 => std.fmt.bufPrint(buf, "{s}{d}", .{ sign, n }),
        1 => std.fmt.bufPrint(buf, "{s}{d}.{d}", .{ sign, n / 10, n % 10 }),
        2 => std.fmt.bufPrint(buf, "{s}{d}.{d:0>2}", .{ sign, n / 100, n % 100 }),
        else => unreachable,
    } catch unreachable;
    if (result.len >= width) return result;
    const pad = width - result.len;
    std.mem.copyBackwards(u8, buf[pad..width], result);
    @memset(buf[0..pad], ' ');
    return buf[0..width];
}

test "a clearance rounds to a tenth and a chart label can keep its precision" {
    const t = std.testing;
    var b: [32]u8 = undefined;
    try t.expectEqualStrings(" 1.2", try fixed(&b, "1.25", 1, 4));
    try t.expectEqualStrings(" 1.8", try fixed(&b, "1.75", 1, 4));
    try t.expectEqualStrings("123.0", try fixed(&b, "123", 1, 4));
    try t.expectEqualStrings("0.50", try label(&b, "+00.50", false));
    try t.expectEqualStrings("-0.5", try label(&b, "-00.50", true));
    try t.expectError(error.Unsupported, fixed(&b, "", 1, 4));
    try t.expectError(error.Unsupported, label(&b, "NaN", true));
}

test "read a bearing as a scaled decimal before taking its reciprocal" {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("0.93099999999998", try geographic(&buf, (try scaled("180.931")) - 180));
    try std.testing.expectError(error.Unsupported, scaled("180.4.2"));
    try std.testing.expectError(error.Unsupported, scaled("NaN"));
    try std.testing.expectError(error.Unsupported, scaled("."));
}
