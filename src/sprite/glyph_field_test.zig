//! glyph_field.h gives the bytes of stb_truetype, for the letters of each face.

const std = @import("std");

extern fn tg_field(font: [*]const u8, stb: c_int, cp: c_int, em: f32, pad: c_int, onedge: c_int, dist: f32, box: *[4]c_int) ?[*]u8;

test "the field of a letter has the bytes of stb_truetype" {
    const faces = [_][]const u8{ @embedFile("font_ttf"), @embedFile("font_ttf_bold"), @embedFile("font_ttf_italic") };
    // The sheet for the GPU, and the glyphs of MapLibre
    const kinds = [_]struct { em: f32, pad: c_int, onedge: c_int, dist: f32 }{
        .{ .em = 32, .pad = 6, .onedge = 128, .dist = 127.0 / 6.0 },
        .{ .em = 24, .pad = 3, .onedge = 191, .dist = 255.0 / 8.0 },
        // A letter smaller than the reach of a byte, and a large one
        .{ .em = 7, .pad = 12, .onedge = 128, .dist = 127.0 / 12.0 },
        .{ .em = 90, .pad = 2, .onedge = 180, .dist = 40 },
    };
    var inked: usize = 0;
    for (faces, 0..) |font, face| for (kinds, 0..) |k, i| {
        var cp: c_int = 0x20;
        while (cp <= 0xA693) : (cp = switch (cp) {
            // In these two, stb gives a distance to a curve that is too large.
            0x47D => 0x1E1B,
            0x1E1B => 0xA693,
            else => if (cp < 0x180) cp + 1 else cp + 5,
        }) {
            var a: [4]c_int = @splat(0);
            var b: [4]c_int = @splat(0);
            const got = tg_field(font.ptr, 0, cp, k.em, k.pad, k.onedge, k.dist, &a);
            defer std.c.free(got);
            const want = tg_field(font.ptr, 1, cp, k.em, k.pad, k.onedge, k.dist, &b);
            defer std.c.free(want);
            errdefer std.debug.print("face {d}, U+{X:0>4}, {d} px\n", .{ face, @as(u32, @intCast(cp)), k.em });
            try std.testing.expectEqual(want == null, got == null);
            if (want == null) continue;
            inked += 1;
            try std.testing.expectEqual(b, a);
            const n: usize = @intCast(a[0] * a[1]);
            if (i < 2) {
                try std.testing.expectEqualSlices(u8, want.?[0..n], got.?[0..n]);
            } else for (want.?[0..n], got.?[0..n]) |x, y| {
                // The steps come in another order, so a distance may round in another way.
                try std.testing.expect(@max(x, y) - @min(x, y) <= 1);
            }
        }
    };
    try std.testing.expect(inked > 4000);
}
