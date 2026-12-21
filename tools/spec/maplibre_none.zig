//! The stub of the MapLibre adapter, for a runner built without charttable
//! (no -Dmaplibre). The runner refuses --adapter maplibre before it gets here.

const std = @import("std");

pub const Tokens = struct {};
pub const Output = struct {};
pub const Item = struct { kind: []const u8, id: []const u8, color: []const []const u8 };

pub fn tokens(_: std.mem.Allocator, _: []const u8, _: []const u8) !Tokens {
    return .{};
}
pub fn load(_: std.mem.Allocator, _: std.Io, _: []const u8, _: *[]const u8) !*Output {
    return error.NoMaplibre;
}
pub fn scaleZoom(scale: f64) f64 {
    return scale;
}
pub fn hits(_: std.mem.Allocator, _: std.Io, _: *Output, _: f64, _: f64, _: f64) ![]const u8 {
    return error.NoMaplibre;
}
pub fn items(_: std.mem.Allocator, _: *const Tokens, _: u8) ![]Item {
    return error.NoMaplibre;
}
