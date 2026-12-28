//! Makes the small copy of a label font that goes into the library.
//!
//!   slim-font IN.ttf OUT.ttf
//!
//! The build runs it for each font of vendor/fonts. tile57 draws the plain
//! outlines of a font: it reads no hints and no layout tables. So the copy
//! has the same letters with the same numbers, widths, and points, and is
//! half as large. What goes out:
//!
//! - the hint programs: `fpgm`, `prep`, `cvt `, `gasp`, and the
//!   instructions of each glyph,
//! - the layout tables `GDEF`, `GPOS`, and `GSUB`,
//! - the names of the glyphs in `post`.
//!
//! The copy is a full font, because a PDF of tile57 carries it. The name table
//! stays, with the copyright and the license of the font.

const std = @import("std");
const Allocator = std.mem.Allocator;

fn get(comptime T: type, d: []const u8, at: usize) !T {
    if (at > d.len or d.len - at < @sizeOf(T)) return error.BadFont;
    return std.mem.readInt(T, d[at..][0..@sizeOf(T)], .big);
}
fn put(comptime T: type, d: []u8, at: usize, v: T) void {
    std.mem.writeInt(T, d[at..][0..@sizeOf(T)], v, .big);
}
fn part(d: []const u8, at: usize, len: usize) ![]const u8 {
    if (at > d.len or d.len - at < len) return error.BadFont;
    return d[at..][0..len];
}

/// The bytes of the table TAG.
fn table(font: []const u8, tag: *const [4]u8) ![]const u8 {
    for (0..try get(u16, font, 4)) |i| {
        const rec = try part(font, 12 + 16 * i, 16);
        if (std.mem.eql(u8, rec[0..4], tag)) return part(font, try get(u32, rec, 8), try get(u32, rec, 12));
    }
    return error.BadFont;
}

/// Appends the glyph G without its instructions.
fn addGlyph(a: Allocator, out: *std.ArrayList(u8), g: []const u8) !void {
    if (g.len == 0) return;
    const contours = try get(i16, g, 0);
    if (contours >= 0) {
        const at = 10 + 2 * @as(usize, @intCast(contours));
        const n = try get(u16, g, at);
        _ = try part(g, at + 2, n);
        try out.appendSlice(a, g[0..at]);
        try out.appendSlice(a, &.{ 0, 0 });
        try out.appendSlice(a, g[at + 2 + n ..]);
    } else {
        // A glyph made of others. Its instructions stand after the last part.
        const start = out.items.len;
        var at: usize = 10;
        while (true) {
            const flags = try get(u16, g, at);
            const args: usize = if (flags & 0x0001 != 0) 4 else 2;
            const scale: usize = if (flags & 0x0008 != 0) 2 else if (flags & 0x0040 != 0) 4 else if (flags & 0x0080 != 0) 8 else 0;
            const len = 4 + args + scale;
            _ = try part(g, at, len);
            if (out.items.len == start) try out.appendSlice(a, g[0..10]);
            const here = out.items.len;
            try out.appendSlice(a, g[at..][0..len]);
            put(u16, out.items, here, flags & ~@as(u16, 0x0100)); // "has instructions"
            at += len;
            if (flags & 0x0020 == 0) break; // "one more part"
        }
    }
    try pad(a, out);
}

fn pad(a: Allocator, out: *std.ArrayList(u8)) !void {
    while (out.items.len % 4 != 0) try out.append(a, 0);
}

fn sum(d: []const u8) u32 {
    var s: u32 = 0;
    var i: usize = 0;
    while (i < d.len) : (i += 4) {
        var word: [4]u8 = @splat(0);
        const n = @min(4, d.len - i);
        @memcpy(word[0..n], d[i..][0..n]);
        s +%= std.mem.readInt(u32, &word, .big);
    }
    return s;
}

/// The small copy of FONT, a TrueType file with one face.
pub fn slim(a: Allocator, font: []const u8) ![]u8 {
    const head = try a.dupe(u8, try table(font, "head"));
    if (head.len < 54 or try get(u16, head, 50) != 1) return error.BadFont; // long offsets in `loca`
    put(u32, head, 8, 0);
    const glyf = try table(font, "glyf");
    const loca = try table(font, "loca");
    const n = try get(u16, try table(font, "maxp"), 4);

    var glyphs: std.ArrayList(u8) = .empty;
    const places = try a.alloc(u8, 4 * (@as(usize, n) + 1));
    for (0..n) |g| {
        put(u32, places, 4 * g, @intCast(glyphs.items.len));
        const from = try get(u32, loca, 4 * g);
        const to = try get(u32, loca, 4 * g + 4);
        if (to < from) return error.BadFont;
        try addGlyph(a, &glyphs, try part(glyf, from, to - from));
    }
    put(u32, places, 4 * @as(usize, n), @intCast(glyphs.items.len));

    // Version 3 of `post` is its head alone, with no names.
    const post = try a.dupe(u8, try part(try table(font, "post"), 0, 32));
    put(u32, post, 0, 0x0003_0000);

    // The directory names the tables in the order of the alphabet.
    const tables = [_]struct { tag: *const [4]u8, data: []const u8 }{
        .{ .tag = "OS/2", .data = try table(font, "OS/2") },
        .{ .tag = "cmap", .data = try table(font, "cmap") },
        .{ .tag = "glyf", .data = glyphs.items },
        .{ .tag = "head", .data = head },
        .{ .tag = "hhea", .data = try table(font, "hhea") },
        .{ .tag = "hmtx", .data = try table(font, "hmtx") },
        .{ .tag = "loca", .data = places },
        .{ .tag = "maxp", .data = try table(font, "maxp") },
        .{ .tag = "name", .data = try table(font, "name") },
        .{ .tag = "post", .data = post },
    };
    const count: u16 = tables.len;
    const step = std.math.floorPowerOfTwo(u16, count);
    var out: std.ArrayList(u8) = .empty;
    try out.appendNTimes(a, 0, 12 + 16 * tables.len);
    put(u32, out.items, 0, 0x0001_0000);
    put(u16, out.items, 4, count);
    put(u16, out.items, 6, step * 16);
    put(u16, out.items, 8, std.math.log2_int(u16, step));
    put(u16, out.items, 10, (count - step) * 16);
    var at_head: usize = 0;
    for (tables, 0..) |t, i| {
        const rec = 12 + 16 * i;
        if (t.data.ptr == head.ptr) at_head = out.items.len;
        @memcpy(out.items[rec..][0..4], t.tag);
        put(u32, out.items, rec + 4, sum(t.data));
        put(u32, out.items, rec + 8, @intCast(out.items.len));
        put(u32, out.items, rec + 12, @intCast(t.data.len));
        try out.appendSlice(a, t.data);
        try pad(a, &out);
    }
    put(u32, out.items, at_head + 8, 0xB1B0_AFBA -% sum(out.items));
    return out.items;
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 3) {
        std.debug.print("usage: slim-font IN.ttf OUT.ttf\n", .{});
        std.process.exit(2);
    }
    const cwd = std.Io.Dir.cwd();
    const font = try cwd.readFileAlloc(init.io, args[1], a, .limited(64 << 20));
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = try slim(a, font) });
}

const testing = std.testing;
const whole = [_][]const u8{ @embedFile("whole_regular"), @embedFile("whole_bold"), @embedFile("whole_italic") };

test "the small copy has the same letters, widths, and points" {
    const Font = @import("render").font.Font;
    for (whole) |font| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const small = try slim(a, font);
        const one = try Font.init(font);
        const two = try Font.init(small);
        try testing.expectEqual(one.num_glyphs, two.num_glyphs);
        try testing.expectEqual(one.ascent, two.ascent);
        try testing.expectEqual(one.descent, two.descent);
        for (0..0x10000) |cp| try testing.expectEqual(one.glyphIndex(@intCast(cp)), two.glyphIndex(@intCast(cp)));
        var drawn: usize = 0;
        for (0..one.num_glyphs) |g| {
            try testing.expectEqual(one.advance(@intCast(g)), two.advance(@intCast(g)));
            const p = try one.outline(a, @intCast(g));
            const q = try two.outline(a, @intCast(g));
            try testing.expectEqual(p.len, q.len);
            for (p, q) |c, d| try testing.expectEqualSlices(std.meta.Elem(@TypeOf(c)), c, d);
            if (p.len > 0) drawn += 1;
        }
        try testing.expect(drawn > one.num_glyphs / 2);
    }
}

test "the small copy is a whole font of about half the size" {
    for (whole) |font| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const small = try slim(arena.allocator(), font);
        try testing.expect(small.len < font.len * 11 / 20);
        // The sum over a whole font is always this number.
        try testing.expectEqual(@as(u32, 0xB1B0_AFBA), sum(small));
        try testing.expectEqualSlices(u8, try table(font, "name"), try table(small, "name"));
        for ([_]*const [4]u8{ "fpgm", "prep", "cvt ", "GPOS" }) |gone| try testing.expectError(error.BadFont, table(small, gone));
    }
}

test "a font that ends too early is an error, and no crash" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const small = try slim(a, whole[0]);
    var refused: usize = 0;
    var len: usize = 0;
    while (len < whole[0].len) : (len += 9973) {
        // Who loses only a table that goes out anyway loses nothing.
        if (slim(a, whole[0][0..len])) |copy| {
            try testing.expect(std.mem.eql(u8, small, copy));
        } else |e| {
            try testing.expectEqual(error.BadFont, e);
            refused += 1;
        }
    }
    try testing.expect(refused > 40);
}
