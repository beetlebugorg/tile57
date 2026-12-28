//! Compare the source-only attribute allowance with independently measured
//! rule reads. Input is a text file of "Feature attribute" pairs, no values.
//! Run from the repository root after refreshing the list of measured names:
//! zig run src/portray/rules/companion_audit.zig -- rule-reads.txt
//! A match requires review. The list can include indirect reads and miss
//! dynamically assembled names. An empty or damaged input must not pass.
const std = @import("std");
const c = @import("common.zig");

const Pair = struct { name: []const u8, value: []const u8 = "1" };
fn identifier(name: []const u8) bool {
    if (name.len == 0 or !std.ascii.isAlphabetic(name[0])) return false;
    for (name[1..]) |ch| if (!std.ascii.isAlphanumeric(ch)) return false;
    return true;
}

fn conflicts(class: []const u8, field: []const u8) bool {
    // With no explicitly consumed fields this calls the production guard.
    // scaleMinimum is consumed by Stream.scale, independent of class.
    if (c.eq(field, "scaleMinimum")) return false;
    c.checkFor(class, &[_]Pair{.{ .name = field }}, &.{}) catch return false;
    return true;
}

fn count(raw: []const u8, report: bool) !usize {
    var lines = std.mem.tokenizeAny(u8, raw, "\r\n");
    var seen: usize = 0;
    var hits: usize = 0;
    while (lines.next()) |line| {
        var names = std.mem.tokenizeAny(u8, line, " \t");
        const class = names.next() orelse return error.InvalidInput;
        const field = names.next() orelse return error.InvalidInput;
        if (names.next() != null or !identifier(class) or !identifier(field)) return error.InvalidInput;
        seen += 1;
        if (conflicts(class, field)) {
            if (report) std.debug.print("Review {s} {s}\n", .{ class, field });
            hits += 1;
        }
    }
    if (seen == 0) return error.EmptyInput;
    if (report) std.debug.print("{d} reads checked, {d} companion overlaps\n", .{ seen, hits });
    return hits;
}

pub fn main(init: std.process.Init) !void {
    const alloc = init.arena.allocator();
    const args = try init.minimal.args.toSlice(alloc);
    if (args.len != 2) return error.ExpectedReadList;
    const raw = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], alloc, .limited(8 * 1024 * 1024));
    if (try count(raw, true) != 0) return error.ReadAsCompanion;
}

test "the guard detects a previously ignored field even in a mixed list" {
    try std.testing.expectEqual(@as(usize, 1), try count("Unrelated sample\r\nLandArea\tname\n", false));
    try std.testing.expectEqual(@as(usize, 0), try count("LandArea scaleMinimum\nLandArea unknown\n", false));
    try std.testing.expectError(error.EmptyInput, count("", false));
    try std.testing.expectError(error.InvalidInput, count("Beacon", false));
    try std.testing.expectError(error.InvalidInput, count("Beacon shape extra", false));
    try std.testing.expectError(error.InvalidInput, count("Beacon bad/name", false));
}
