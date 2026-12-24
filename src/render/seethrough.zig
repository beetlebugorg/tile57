//! See-through fills at the borders of the tiles.
//!
//! The fill of a tile goes past the border of the tile (tile.BUFFER), so that
//! two tiles overlap and no gap shows between them. The overlap of an opaque
//! fill has the same color. A see-through fill adds up there, and shows a
//! darker strip. So a surface cuts a see-through fill at the border of its
//! tile. The two sides of a border have the same coordinates, and each pixel
//! gets the fill of one tile.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tile = @import("tiles").tile;
const TilePoint = @import("surface.zig").TilePoint;

/// The part of `rings` that is in the tile. The rings keep their winding, so
/// a hole stays a hole.
pub fn cut(a: Allocator, rings: []const []const TilePoint) ![]const []const TilePoint {
    var out = try std.ArrayList([]const TilePoint).initCapacity(a, rings.len);
    for (rings) |ring| {
        const part = try tile.clipPolygon(a, ring, .{ .min = 0, .max = tile.EXTENT });
        if (part.len >= 3) out.appendAssumeCapacity(part);
    }
    return out.items;
}

test "cut: the rings end at the tile, and a hole keeps its winding" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const outer = [_]TilePoint{ .{ .x = -64, .y = -64 }, .{ .x = 4160, .y = -64 }, .{ .x = 4160, .y = 4160 }, .{ .x = -64, .y = 4160 } };
    const hole = [_]TilePoint{ .{ .x = 4000, .y = 100 }, .{ .x = 4000, .y = 200 }, .{ .x = 4160, .y = 200 }, .{ .x = 4160, .y = 100 } };
    const past = [_]TilePoint{ .{ .x = 4100, .y = 100 }, .{ .x = 4160, .y = 100 }, .{ .x = 4160, .y = 200 } };
    const out = try cut(a, &.{ &outer, &hole, &past });
    // The ring that is only in the overlap is gone.
    try std.testing.expectEqual(@as(usize, 2), out.len);
    try std.testing.expectEqual(@as(i64, 2 * 4096 * 4096), twiceArea(out[0]));
    try std.testing.expectEqual(@as(i64, -2 * 96 * 100), twiceArea(out[1]));
}

fn twiceArea(ring: []const TilePoint) i64 {
    var sum: i64 = 0;
    for (ring, 0..) |p, i| {
        const q = ring[(i + 1) % ring.len];
        sum += @as(i64, p.x) * q.y - @as(i64, q.x) * p.y;
    }
    return sum;
}
