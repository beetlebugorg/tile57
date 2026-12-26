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

test "read a bearing as a scaled decimal before taking its reciprocal" {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("0.93099999999998", try geographic(&buf, (try scaled("180.931")) - 180));
    try std.testing.expectError(error.Unsupported, scaled("180.4.2"));
    try std.testing.expectError(error.Unsupported, scaled("NaN"));
    try std.testing.expectError(error.Unsupported, scaled("."));
}
