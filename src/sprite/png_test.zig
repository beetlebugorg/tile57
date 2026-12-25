//! png.c gives the bytes of stb_image_write, for pictures of each kind and shape.

const std = @import("std");

extern fn tg_png_write(rgba: [*]const u8, w: c_int, h: c_int, len: *usize) ?[*]u8;
extern fn tg_png_stb(rgba: [*]const u8, w: c_int, h: c_int, len: *c_int) ?[*]u8;
extern fn tg_png_bad_codes() c_int;

const Kind = enum { noise, clear, sparse, slope, tiles, copies };

fn paint(rnd: std.Random, kind: Kind, px: []u8, w: usize) void {
    for (px, 0..) |*p, i| {
        const x = i / 4 % w;
        const y = i / 4 / w;
        p.* = switch (kind) {
            .noise => rnd.int(u8),
            .clear => 0,
            .sparse => if (rnd.uintLessThan(u8, 20) == 0) rnd.int(u8) else 0,
            .slope => @truncate(x * 3 + i % 4),
            .tiles => @intCast((x / 7 + y / 5) % 3 * 100),
            .copies => (if (i > 4) px[i - 1 - rnd.uintLessThan(usize, 4)] else 9) +% @intFromBool(rnd.uintLessThan(u8, 50) == 0),
        };
    }
}

/// Compares the two files of a picture, and gives the length.
fn expectSame(px: []const u8, w: usize, h: usize) !usize {
    var len: usize = 0;
    var stb_len: c_int = 0;
    const got = tg_png_write(px.ptr, @intCast(w), @intCast(h), &len) orelse return error.OutOfMemory;
    defer std.c.free(got);
    const want = tg_png_stb(px.ptr, @intCast(w), @intCast(h), &stb_len) orelse return error.OutOfMemory;
    defer std.c.free(want);
    try std.testing.expectEqualSlices(u8, want[0..@intCast(stb_len)], got[0..len]);
    return len;
}

test "the PNG has the bytes of stb_image_write" {
    const gpa = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(57);
    const rnd = prng.random();
    // One pixel, one row, one column, a row longer than the window of the
    // matcher, and then random sizes
    const shapes = [_][2]usize{ .{ 1, 1 }, .{ 700, 1 }, .{ 1, 700 }, .{ 9000, 2 }, .{ 512, 300 } };
    for (std.enums.values(Kind)) |kind| for (0..45) |k| {
        const w, const h = if (k < shapes.len) shapes[k] else .{ 1 + rnd.uintLessThan(usize, 90), 1 + rnd.uintLessThan(usize, 60) };
        const px = try gpa.alloc(u8, w * h * 4);
        defer gpa.free(px);
        paint(rnd, kind, px, w);
        errdefer std.debug.print("{t}, {d} by {d}\n", .{ kind, w, h });
        const len = try expectSame(px, w, h);
        // Control: the noise does not compress, and has the blocks for that.
        if (kind == .noise and w * h > 5000) try std.testing.expect(len > px.len);
    };
}

test "each length and distance has room in the extra bits of its code" {
    try std.testing.expectEqual(@as(c_int, 0), tg_png_bad_codes());
}
