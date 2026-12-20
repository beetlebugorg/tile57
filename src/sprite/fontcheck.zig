//! A bounds check of a TrueType or OpenType font before stb_truetype reads it.
//!
//! stb_truetype trusts the font: it reads tables, glyph outlines, and
//! composite glyphs at the offsets the font gives, with no bounds checks, and
//! it follows composite glyphs with no depth limit. A host can pass any bytes
//! as a font, so `looksValid` walks the same structures first and refuses a
//! font where an offset, a length, or a count leaves its table, or where a
//! composite glyph nests too deep or refers to itself.
//!
//! The check covers the sfnt directory, head, maxp, hhea, hmtx, cmap, loca,
//! and every glyf outline. A CFF font (OTTO) passes on the directory checks
//! alone: stb_truetype reads CFF through its own length-checked buffers.

const std = @import("std");

/// The deepest composite glyph accepted. Real fonts nest two or three levels.
pub const max_composite_depth = 8;

const Table = struct { off: usize, len: usize };

fn be16(b: []const u8, at: usize) ?u16 {
    if (at > b.len or b.len - at < 2) return null;
    return std.mem.readInt(u16, b[at..][0..2], .big);
}
fn be32(b: []const u8, at: usize) ?u32 {
    if (at > b.len or b.len - at < 4) return null;
    return std.mem.readInt(u32, b[at..][0..4], .big);
}

/// True when `font` passes every check described above.
pub fn looksValid(font: []const u8) bool {
    return check(font) != null;
}

fn check(font: []const u8) ?void {
    // A collection: check the first face, the one stb_truetype reads.
    var base: usize = 0;
    const tag = be32(font, 0) orelse return null;
    if (tag == 0x74746366) { // "ttcf"
        const n = be32(font, 8) orelse return null;
        if (n == 0) return null;
        base = be32(font, 12) orelse return null;
    }
    const ver = be32(font, base) orelse return null;
    if (ver != 0x00010000 and ver != 0x74727565 and ver != 0x4F54544F) return null; // 1.0, "true", "OTTO"

    const num_tables = be16(font, base + 4) orelse return null;
    const dir_end = std.math.add(usize, base + 12, @as(usize, num_tables) * 16) catch return null;
    if (dir_end > font.len) return null;

    var head: ?Table = null;
    var maxp: ?Table = null;
    var hhea: ?Table = null;
    var hmtx: ?Table = null;
    var cmap: ?Table = null;
    var loca: ?Table = null;
    var glyf: ?Table = null;
    for (0..num_tables) |i| {
        const rec = base + 12 + i * 16;
        const t = be32(font, rec).?;
        const off = be32(font, rec + 8).?;
        const len = be32(font, rec + 12).?;
        const end = std.math.add(usize, off, len) catch return null;
        if (end > font.len) return null;
        const tb = Table{ .off = off, .len = len };
        switch (t) {
            0x68656164 => head = tb, // head
            0x6D617870 => maxp = tb, // maxp
            0x68686561 => hhea = tb, // hhea
            0x686D7478 => hmtx = tb, // hmtx
            0x636D6170 => cmap = tb, // cmap
            0x6C6F6361 => loca = tb, // loca
            0x676C7966 => glyf = tb, // glyf
            else => {},
        }
    }
    const hd = sub(font, head orelse return null);
    const mp = sub(font, maxp orelse return null);
    const hh = sub(font, hhea orelse return null);
    const hm = sub(font, hmtx orelse return null);
    const cm = sub(font, cmap orelse return null);

    if (hd.len < 54) return null;
    const loc_fmt = be16(hd, 50).?;
    if (loc_fmt > 1) return null;
    const num_glyphs = be16(mp, 4) orelse return null;
    if (hh.len < 36) return null;
    const num_hm = be16(hh, 34).?;
    if (num_hm == 0 or num_hm > num_glyphs) return null;
    if (hm.len < @as(usize, num_hm) * 4) return null;
    checkCmap(cm) orelse return null;

    // TrueType outlines. A face with neither glyf nor CFF draws nothing, and
    // stb_truetype refuses it at init.
    if (glyf) |gt| {
        const gl = sub(font, gt);
        const lo = sub(font, loca orelse return null);
        const entry: usize = if (loc_fmt == 0) 2 else 4;
        if (lo.len < (@as(usize, num_glyphs) + 1) * entry) return null;
        var g: u16 = 0;
        while (g < num_glyphs) : (g += 1) {
            const span = glyphSpan(lo, loc_fmt, g, gl.len) orelse return null;
            if (span[1] > span[0]) checkGlyph(gl[span[0]..span[1]], num_glyphs) orelse return null;
        }
        // Composite depth and cycles, from every glyph.
        var memo: [65536]u8 = undefined;
        @memset(memo[0..num_glyphs], 0);
        g = 0;
        while (g < num_glyphs) : (g += 1) _ = depthOf(gl, lo, loc_fmt, memo[0..num_glyphs], g) orelse return null;
    }
}

fn sub(font: []const u8, t: Table) []const u8 {
    return font[t.off..][0..t.len];
}

/// The byte span of glyph `g` in glyf, or null when loca points outside glyf
/// or runs backwards.
fn glyphSpan(lo: []const u8, fmt: u16, g: u16, glyf_len: usize) ?[2]usize {
    const a: usize, const b: usize = if (fmt == 0)
        .{ @as(usize, be16(lo, @as(usize, g) * 2).?) * 2, @as(usize, be16(lo, (@as(usize, g) + 1) * 2).?) * 2 }
    else
        .{ be32(lo, @as(usize, g) * 4).?, be32(lo, (@as(usize, g) + 1) * 4).? };
    if (a > b or b > glyf_len) return null;
    return .{ a, b };
}

fn checkCmap(cm: []const u8) ?void {
    const n = be16(cm, 2) orelse return null;
    if (4 + @as(usize, n) * 8 > cm.len) return null;
    for (0..n) |i| {
        const off = be32(cm, 4 + i * 8 + 4).?;
        const fmt = be16(cm, off) orelse return null;
        const len: usize = switch (fmt) {
            0, 2, 4, 6 => be16(cm, @as(usize, off) + 2) orelse return null,
            8, 10, 12, 13 => be32(cm, @as(usize, off) + 4) orelse return null,
            14 => be32(cm, @as(usize, off) + 2) orelse return null,
            else => continue, // stb_truetype reads no other format
        };
        const end = std.math.add(usize, off, len) catch return null;
        if (end > cm.len) return null;
        const t = cm[off..end];
        switch (fmt) {
            4 => {
                // segCountX2, then four arrays of segCount u16 and a pad.
                const seg2 = be16(t, 6) orelse return null;
                if (16 + @as(usize, seg2) * 4 > t.len) return null;
            },
            6 => {
                const count = be16(t, 8) orelse return null;
                if (10 + @as(usize, count) * 2 > t.len) return null;
            },
            12, 13 => {
                const groups = be32(t, 12) orelse return null;
                const need = std.math.add(usize, 16, std.math.mul(usize, groups, 12) catch return null) catch return null;
                if (need > t.len) return null;
            },
            0 => if (t.len < 6 + 256) return null,
            else => {},
        }
    }
}

/// Walk one outline as stb_truetype does and check that it stays inside `g`.
fn checkGlyph(g: []const u8, num_glyphs: u16) ?void {
    if (g.len < 10) return null;
    const nc: i16 = @bitCast(be16(g, 0).?);
    if (nc >= 0) {
        const n: usize = @intCast(nc);
        var at: usize = 10 + n * 2;
        if (at + 2 > g.len) return null;
        var npts: usize = 0;
        var prev: i32 = -1;
        for (0..n) |c| {
            const e = be16(g, 10 + c * 2).?;
            if (@as(i32, e) < prev) return null;
            prev = e;
            npts = @as(usize, e) + 1;
        }
        const ins = be16(g, at).?;
        at += 2 + ins;
        if (at > g.len) return null;
        // Flags, with repeats, then the x and y coordinate sizes they give.
        var xs: usize = 0;
        var ys: usize = 0;
        var p: usize = 0;
        while (p < npts) {
            if (at >= g.len) return null;
            const f = g[at];
            at += 1;
            var rep: usize = 1;
            if (f & 8 != 0) {
                if (at >= g.len) return null;
                rep += g[at];
                at += 1;
            }
            const x: usize = if (f & 2 != 0) 1 else if (f & 16 != 0) 0 else 2;
            const y: usize = if (f & 4 != 0) 1 else if (f & 32 != 0) 0 else 2;
            xs += x * rep;
            ys += y * rep;
            p += rep;
        }
        if (at + xs + ys > g.len) return null;
    } else {
        var at: usize = 10;
        while (true) {
            const flags = be16(g, at) orelse return null;
            const gid = be16(g, at + 2) orelse return null;
            if (gid >= num_glyphs) return null;
            at += 4;
            at += if (flags & 1 != 0) 4 else 2;
            if (flags & 8 != 0) at += 2 else if (flags & 0x40 != 0) at += 4 else if (flags & 0x80 != 0) at += 8;
            if (at > g.len) return null;
            if (flags & 0x20 == 0) break;
        }
    }
}

/// The composite depth of glyph `g`, or null past max_composite_depth or on a
/// cycle. `memo` holds 0 for a glyph not seen, 1 while it is on the walk, and
/// 2 + its depth once known, so each glyph is walked once.
fn depthOf(gl: []const u8, lo: []const u8, fmt: u16, memo: []u8, g: u16) ?u8 {
    switch (memo[g]) {
        0 => {},
        1 => return null, // a cycle
        else => |m| return m - 2,
    }
    memo[g] = 1;
    var d: u8 = 0;
    const span = glyphSpan(lo, fmt, g, gl.len).?;
    if (span[1] - span[0] >= 10) {
        const b = gl[span[0]..span[1]];
        const nc: i16 = @bitCast(be16(b, 0).?);
        if (nc < 0) {
            var at: usize = 10;
            while (true) {
                const flags = be16(b, at).?;
                const gid = be16(b, at + 2).?;
                const cd = depthOf(gl, lo, fmt, memo, gid) orelse return null;
                d = @max(d, cd + 1);
                if (d > max_composite_depth) return null;
                at += 4;
                at += if (flags & 1 != 0) 4 else 2;
                if (flags & 8 != 0) at += 2 else if (flags & 0x40 != 0) at += 4 else if (flags & 0x80 != 0) at += 8;
                if (flags & 0x20 == 0) break;
            }
        }
    }
    memo[g] = d + 2;
    return d;
}

const testing = std.testing;
const noto = @import("render").font.notosans;

fn tableOf(font: []const u8, tag: *const [4]u8) Table {
    const n = be16(font, 4).?;
    for (0..n) |i| {
        const rec = 12 + i * 16;
        if (std.mem.eql(u8, font[rec..][0..4], tag))
            return .{ .off = be32(font, rec + 8).?, .len = be32(font, rec + 12).? };
    }
    unreachable;
}

fn putBe16(b: []u8, at: usize, v: u16) void {
    std.mem.writeInt(u16, b[at..][0..2], v, .big);
}
fn putBe32(b: []u8, at: usize, v: u32) void {
    std.mem.writeInt(u32, b[at..][0..4], v, .big);
}

test "the bundled face passes" {
    try testing.expect(looksValid(noto));
}

test "a font with an offset or a count outside its table fails" {
    const a = testing.allocator;
    const f = try a.dupe(u8, noto);
    defer a.free(f);

    // Too short, and not a font.
    try testing.expect(!looksValid(noto[0..11]));
    try testing.expect(!looksValid("not a font at all, just text"));
    // A table that runs past the end of the file.
    putBe32(f, 12 + 12, @intCast(f.len));
    try testing.expect(!looksValid(f));
    @memcpy(f, noto);
    // More hmtx entries than glyphs.
    const hh = tableOf(f, "hhea");
    putBe16(f, hh.off + 34, 0xFFFF);
    try testing.expect(!looksValid(f));
    @memcpy(f, noto);
    // A loca entry past the end of glyf.
    const lo = tableOf(f, "loca");
    const hd = tableOf(f, "head");
    if (be16(f, hd.off + 50).? == 0) putBe16(f, lo.off + 2, 0xFFFF) else putBe32(f, lo.off + 4, 0x7FFF_FFFF);
    try testing.expect(!looksValid(f));
    @memcpy(f, noto);
    // A cmap subtable past the end of cmap.
    const cm = tableOf(f, "cmap");
    putBe32(f, cm.off + 8, @intCast(cm.len));
    try testing.expect(!looksValid(f));
    @memcpy(f, noto);
    // Good control: the copy, unchanged, passes.
    try testing.expect(looksValid(f));
}

test "a composite glyph that refers to itself fails" {
    const a = testing.allocator;
    const f = try a.dupe(u8, noto);
    defer a.free(f);
    const gl = tableOf(f, "glyf");
    const lo = tableOf(f, "loca");
    const fmt = be16(f, tableOf(f, "head").off + 50).?;
    const num = be16(f, tableOf(f, "maxp").off + 4).?;
    // The first glyph after .notdef with room for a one-component composite.
    var g: u16 = 1;
    const span = while (g < num) : (g += 1) {
        const s = glyphSpan(f[lo.off..][0..lo.len], fmt, g, gl.len).?;
        if (s[1] - s[0] >= 16) break s;
    } else unreachable;
    const at = gl.off + span[0];
    putBe16(f, at, 0xFFFF); // numberOfContours = -1
    putBe16(f, at + 10, 0); // flags: byte args, no more components
    putBe16(f, at + 12, g); // the glyph itself
    try testing.expect(!looksValid(f));
    // Good control: a component that is a simple glyph passes.
    putBe16(f, at + 12, 0);
    try testing.expect(looksValid(f));
}

test "truncated or corrupted fonts never crash the check" {
    const a = testing.allocator;
    var n: usize = 0;
    while (n < noto.len) : (n += 997) _ = looksValid(noto[0..n]);
    const f = try a.dupe(u8, noto);
    defer a.free(f);
    var prng = std.Random.DefaultPrng.init(0x5EED);
    const rnd = prng.random();
    for (0..300) |_| {
        @memcpy(f, noto);
        // Most changes land in the directory and the small tables at the front.
        for (0..1 + rnd.uintLessThan(usize, 6)) |_| {
            const span = if (rnd.boolean()) @min(f.len, 4096) else f.len;
            f[rnd.uintLessThan(usize, span)] = rnd.int(u8);
        }
        // A font the check passes must also be safe for the rasterizer.
        if (looksValid(f)) {
            const glyph = @import("glyph.zig");
            _ = glyph.present(f, 'A');
            var arena = std.heap.ArenaAllocator.init(a);
            defer arena.deinit();
            _ = glyph.build(arena.allocator(), f, &.{ 'A', 0xE9, '8' }, 32.0, 6) catch {};
        }
    }
}
