//! A host whose first call opens a compositor. The test runs in a process of
//! its own, because a bake or a warmup in the same process fills the table of
//! complex line styles and hides a table that nobody filled.

const std = @import("std");
const testing = std.testing;
const c = @import("c");

test "the first tile of a process has the marks along the limit of an anchorage" {
    var err: c.tile57_error = std.mem.zeroes(c.tile57_error);
    // build.zig bakes the chart and starts the test in its folder.
    var comp: ?*c.tile57_compose = null;
    var count: u32 = 0;
    try testing.expectEqual(c.TILE57_OK, @as(c_int, @intCast(c.tile57_compose_tree(".", &comp, &count, &err))));
    defer c.tile57_compose_close(comp);
    try testing.expectEqual(@as(u32, 1), count);

    var tile: [*c]u8 = null;
    var len: usize = 0;
    try testing.expectEqual(c.TILE57_OK, @as(c_int, @intCast(c.tile57_compose_tile(comp, 14, 4711, 6263, &tile, &len, null, &err))));
    defer c.tile57_free(tile);
    // The anchor of the line style ACHARE51, between its dashes.
    try testing.expect(std.mem.indexOf(u8, tile[0..len], "EMACHAR1") != null);
}
