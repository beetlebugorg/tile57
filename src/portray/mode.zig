//! Select one rule engine for the CLI, libraries and Wasm.
const std = @import("std");

pub const Engine = enum { zig, lua, compare };

pub fn select(distribution: bool, requested: ?Engine) error{ReferenceInDistribution}!Engine {
    const mode = requested orelse .zig;
    if (distribution and mode != .zig) return error.ReferenceInDistribution;
    return mode;
}

test "Zig is the default and the only distribution engine" {
    for ([_]bool{ false, true }) |distribution| {
        try std.testing.expectEqual(Engine.zig, try select(distribution, null));
        try std.testing.expectEqual(Engine.zig, try select(distribution, .zig));
    }
    for ([_]Engine{ .lua, .compare }) |mode| {
        try std.testing.expectEqual(mode, try select(false, mode));
        try std.testing.expectError(error.ReferenceInDistribution, select(true, mode));
    }
}
