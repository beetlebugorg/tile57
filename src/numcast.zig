//! Checked conversions from floats and wide integers to integer types.
//!
//! `@intFromFloat` on NaN, an infinity, or a value outside the target type is
//! undefined behaviour: a panic in a safe build, any result in a fast build.
//! The same is true of `@intCast` out of range. Chart attributes, tile
//! properties, and coordinates come from files, so every conversion of such a
//! value goes through one of these helpers. Each call site states its policy:
//! `toInt` gives null (the caller treats the value as absent), and `satInt`
//! saturates (NaN gives 0).

const std = @import("std");

/// The truncation of `v` as a `T`, or null when `v` is NaN, an infinity, or
/// outside the range of `T`. -0.0 gives 0.
pub fn toInt(comptime T: type, v: f64) ?T {
    if (!inRange(T, v)) return null;
    return @intFromFloat(v);
}

/// The truncation of `v` as a `T`, saturated at the range of `T`. NaN gives 0.
pub fn satInt(comptime T: type, v: f64) T {
    if (inRange(T, v)) return @intFromFloat(v);
    if (v > 0) return std.math.maxInt(T);
    if (v < 0) return std.math.minInt(T);
    return 0;
}

/// `v` as a `T` when it fits, else null.
pub fn intCast(comptime T: type, v: anytype) ?T {
    return std.math.cast(T, v);
}

/// `v` as a `T`, saturated at the range of `T`.
pub fn satCast(comptime T: type, v: anytype) T {
    return std.math.lossyCast(T, std.math.clamp(v, @max(std.math.minInt(T), std.math.minInt(@TypeOf(v))), @min(std.math.maxInt(T), std.math.maxInt(@TypeOf(v)))));
}

/// `v` when it is finite, else null.
pub fn finite(v: f64) ?f64 {
    return if (std.math.isFinite(v)) v else null;
}

/// True when the truncation of `v` fits in `T`. False for NaN.
fn inRange(comptime T: type, v: f64) bool {
    // `lower - 1` is exact for the small types and rounds to `lower` for the
    // wide ones, so both tests are needed.
    return (v >= lower(T) or v > lower(T) - 1.0) and v < upper(T);
}

/// The minimum of `T` as an f64: a power of two (or 0), so the f64 is exact.
fn lower(comptime T: type) f64 {
    return @floatFromInt(std.math.minInt(T));
}

/// The first f64 past the range of `T`: 2^(bits) for unsigned, 2^(bits-1)
/// for signed. Exact in f64.
fn upper(comptime T: type) f64 {
    const info = @typeInfo(T).int;
    const bits = if (info.signedness == .signed) info.bits - 1 else info.bits;
    return std.math.ldexp(@as(f64, 1.0), bits);
}

const testing = std.testing;
const nan = std.math.nan(f64);
const inf = std.math.inf(f64);

test "toInt refuses NaN, infinity, and values out of range" {
    inline for (.{ i32, i64, u8, u32, u64, usize }) |T| {
        try testing.expectEqual(@as(?T, null), toInt(T, nan));
        try testing.expectEqual(@as(?T, null), toInt(T, inf));
        try testing.expectEqual(@as(?T, null), toInt(T, -inf));
        try testing.expectEqual(@as(?T, null), toInt(T, 1e300));
        try testing.expectEqual(@as(?T, null), toInt(T, -1e300));
        // Good controls.
        try testing.expectEqual(@as(?T, 0), toInt(T, -0.0));
        try testing.expectEqual(@as(?T, 42), toInt(T, 42.9));
        try testing.expectEqual(@as(?T, std.math.maxInt(u8)), toInt(T, 255.0));
    }
    // The edges are exact. i64 max is not an f64; 2^63 is one past it.
    try testing.expectEqual(@as(?i64, null), toInt(i64, 9223372036854775808.0));
    try testing.expectEqual(@as(?i64, std.math.minInt(i64)), toInt(i64, -9223372036854775808.0));
    try testing.expectEqual(@as(?i64, 9223372036854774784), toInt(i64, 9223372036854774784.0));
    try testing.expectEqual(@as(?u64, null), toInt(u64, 18446744073709551616.0));
    try testing.expectEqual(@as(?u64, null), toInt(u64, -1.0));
    try testing.expectEqual(@as(?u64, 0), toInt(u64, -0.5));
    try testing.expectEqual(@as(?i32, 2147483647), toInt(i32, 2147483647.5));
    try testing.expectEqual(@as(?i32, null), toInt(i32, 2147483648.0));
}

test "satInt saturates and gives 0 for NaN" {
    try testing.expectEqual(@as(i64, 0), satInt(i64, nan));
    try testing.expectEqual(@as(i64, std.math.maxInt(i64)), satInt(i64, inf));
    try testing.expectEqual(@as(i64, std.math.minInt(i64)), satInt(i64, -inf));
    try testing.expectEqual(@as(i64, std.math.maxInt(i64)), satInt(i64, 1e300));
    try testing.expectEqual(@as(u8, 0), satInt(u8, -1e300));
    try testing.expectEqual(@as(u8, 255), satInt(u8, 1e300));
    try testing.expectEqual(@as(u64, std.math.maxInt(u64)), satInt(u64, 18446744073709551616.0));
    // Good controls.
    try testing.expectEqual(@as(i64, 0), satInt(i64, -0.0));
    try testing.expectEqual(@as(i32, -7), satInt(i32, -7.9));
    try testing.expectEqual(@as(u8, 200), satInt(u8, 200.0));
}

test "intCast and satCast on wide integers" {
    try testing.expectEqual(@as(?i64, null), intCast(i64, @as(u64, std.math.maxInt(u64))));
    try testing.expectEqual(@as(?i64, std.math.maxInt(i64)), intCast(i64, @as(u64, std.math.maxInt(i64))));
    try testing.expectEqual(@as(?u32, null), intCast(u32, @as(i64, -1)));
    try testing.expectEqual(@as(?u32, 5), intCast(u32, @as(i64, 5)));
    try testing.expectEqual(@as(i64, std.math.maxInt(i64)), satCast(i64, @as(u64, std.math.maxInt(u64))));
    try testing.expectEqual(@as(u8, 255), satCast(u8, @as(i64, std.math.maxInt(i64))));
    try testing.expectEqual(@as(u8, 0), satCast(u8, @as(i64, std.math.minInt(i64))));
    try testing.expectEqual(@as(u8, 7), satCast(u8, @as(i64, 7)));
}

test "finite" {
    try testing.expectEqual(@as(?f64, null), finite(nan));
    try testing.expectEqual(@as(?f64, null), finite(-inf));
    try testing.expectEqual(@as(?f64, 1e300), finite(1e300));
    try testing.expectEqual(@as(?f64, -0.0), finite(-0.0));
}
