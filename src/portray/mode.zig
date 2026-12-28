//! Select one rule engine for the CLI, libraries and Wasm.
const std = @import("std");

pub const Engine = enum { zig, lua, compare };

/// Lua, until the native rules have their review against the standard.
pub const default: Engine = .lua;

pub fn select(distribution: bool, requested: ?Engine) error{ReferenceInDistribution}!Engine {
    const mode = requested orelse default;
    if (distribution and mode == .compare) return error.ReferenceInDistribution;
    return mode;
}

test "a distribution build draws with one engine" {
    for ([_]bool{ false, true }) |distribution| {
        try std.testing.expectEqual(default, try select(distribution, null));
        try std.testing.expectEqual(Engine.zig, try select(distribution, .zig));
    }
    for ([_]Engine{ .lua, .compare }) |mode| {
        try std.testing.expectEqual(mode, try select(false, mode));
    }
    try std.testing.expectError(error.ReferenceInDistribution, select(true, .compare));
}
