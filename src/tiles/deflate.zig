//! gzip for data that is whole in memory, such as a tile. The output is that of
//! `std.compress.flate.Compress` with its default options, byte for byte: the
//! same matches, the same blocks, and the same Huffman codes. The library makes
//! a stream, so it moves a window and checks its buffers. This code has all the
//! input and one output buffer that is long enough, and it takes 45% less time.
//!
//! The method, the options, and the order of the choices are from Compress.zig
//! of Zig 0.17 (MIT license, see THIRD_PARTY_LICENSES.md). A test compares the
//! two, so another version of Zig that compresses in another way stops here.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

const min_match = 3;
const max_match = 258;
const window = 32768;
/// The number of tokens of a block.
const block_tokens = 32768;
const hash_bits = 15;

// Level 6 of zlib: after a match of `good` bytes look at a quarter of the
// chain, stop at a match of `nice` bytes, and look for no better match one byte
// later after a match of `lazy` bytes.
const good_len = 8;
const nice_len = 128;
const lazy_len = 16;
const max_chain = 128;

/// The working memory of one call. It has no state from call to call.
pub const Work = struct {
    /// By hash of 3 bytes: the last position with it. The u16 of a short input
    /// use the first half.
    head: [1 << hash_bits]u32,
    /// By position in the window: the position before it with the same hash.
    chain: [window]u32,
    tokens: [block_tokens]Token,
};

/// A byte, or a match: 1 << 31 | (length - 3) << 16 | (distance - 1).
const Token = u32;
const match_bit: Token = 1 << 31;

/// The longest output for `n` bytes. A match has at most 31 bits for 3 bytes in
/// a block with the fixed codes, and a block with its own codes is shorter.
fn bound(n: usize) usize {
    return n + n / 2 + 1024;
}

/// gzip `data`. The caller owns the result.
pub fn gzip(gpa: Allocator, work: *Work, data: []const u8) Allocator.Error![]u8 {
    const out = try gpa.alloc(u8, bound(data.len));
    errdefer gpa.free(out);
    // ID, deflate, no flags, no time, no extra flags, Unix.
    out[0..10].* = .{ 0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3 };
    var e: Encoder = .{ .bits = .{ .out = out, .at = 10 }, .tokens = &work.tokens, .data = data };
    const n = if (data.len <= window) n: {
        const heads: *[2 << hash_bits]u16 = @ptrCast(&work.head);
        const chains: *[2 * window]u16 = @ptrCast(&work.chain);
        break :n e.run(u16, heads[0 .. 1 << hash_bits], chains[0..window]);
    } else e.run(u32, &work.head, &work.chain);
    e.block(n, true);
    e.bits.alignByte();
    const at = e.bits.at;
    std.mem.writeInt(u32, out[at..][0..4], crc32(data), .little);
    std.mem.writeInt(u32, out[at + 4 ..][0..4], @truncate(data.len), .little);
    return gpa.realloc(out, at + 8);
}

const Encoder = struct {
    bits: BitWriter,
    data: []const u8,
    tokens: *[block_tokens]Token,
    /// The position in `data` of the first byte of the block.
    block_start: usize = 0,
    lit_freqs: [286]u16 = @splat(0),
    dist_freqs: [30]u16 = @splat(0),

    /// Adds the token of the byte at `i`, or of the match at `i`, after `n`
    /// tokens. The caller holds the count, so it can stay in a register.
    inline fn literal(e: *Encoder, n: usize, i: usize) usize {
        const at = if (n == block_tokens) e.fullBlock(i) else n;
        const b = e.data[i];
        e.tokens[at] = b;
        e.lit_freqs[b] += 1;
        return at + 1;
    }

    inline fn match(e: *Encoder, n: usize, i: usize, m: Match) usize {
        const at = if (n == block_tokens) e.fullBlock(i) else n;
        const len = m.len - min_match;
        const dist = m.dist - 1;
        e.tokens[at] = match_bit | len << 16 | dist;
        e.lit_freqs[@as(usize, 257) + len_code[len]] += 1;
        e.dist_freqs[distCode(dist)] += 1;
        return at + 1;
    }

    /// Writes the full block. The next one starts at `i`, with 0 tokens.
    noinline fn fullBlock(e: *Encoder, i: usize) usize {
        @branchHint(.cold);
        e.block(block_tokens, false);
        e.block_start = i;
        return 0;
    }

    /// Splits the data into tokens. `Pos` holds each position: with u16, the
    /// input is not longer than the window, so no position gets too old. Returns
    /// the number of tokens of the last block.
    fn run(e: *Encoder, comptime Pos: type, head: *[1 << hash_bits]Pos, chain: *[window]Pos) usize {
        const data = e.data;
        const f: Finder(Pos) = .{ .data = data, .head = head, .chain = chain };
        @memset(head, Finder(Pos).none);
        const end = data.len -| (min_match - 1);
        var n: usize = 0;
        var i: usize = 0;
        while (i < end) {
            const h = hash(data, i);
            var m = f.find(i, h, min_match - 1, max_chain, good_len);
            f.add(i, h);
            if (m.len < min_match) {
                n = e.literal(n, i);
                i += 1;
                continue;
            }
            var start = i;
            i += 1;
            // A longer match one byte later is better than this one.
            if (m.len < lazy_len and m.len < data.len - i) {
                const reduced = m.len >= good_len;
                const h1 = hash(data, i);
                const later = f.find(i, h1, m.len, if (reduced) max_chain / 4 else max_chain, if (reduced) max_match else good_len);
                f.add(i, h1);
                i += 1;
                if (later.len > m.len) {
                    n = e.literal(n, start);
                    start += 1;
                    m = later;
                }
            }
            n = e.match(n, start, m);
            const next = start + m.len;
            while (i < @min(next, end)) : (i += 1) f.add(i, hash(data, i));
            i = next;
        }
        while (i < data.len) : (i += 1) n = e.literal(n, i);
        return n;
    }

    /// Writes the tokens as one block, in the shortest of the three forms.
    fn block(e: *Encoder, n: usize, final: bool) void {
        const w = &e.bits;
        defer {
            e.lit_freqs = @splat(0);
            e.dist_freqs = @splat(0);
        }
        e.lit_freqs[256] = 1;
        var codes: [286 + 30]u16 = undefined;
        var lens: [286 + 30]u8 = @splat(0);
        const lit = huffman(286, &e.lit_freqs, codes[0..286], lens[0..286], 15, true);
        const n_lit = @max(257, lit.last + 1);
        // The lengths of the second code follow the first one with no gap.
        const dist = huffman(30, &e.dist_freqs, codes[n_lit..][0..30], lens[n_lit..][0..30], 15, true);
        const n_dist = @max(1, dist.last + 1);

        const table: LengthTable = .init(lens[0 .. n_lit + n_dist]);
        const own_bits = 14 + (4 + table.n_order) * 3 + table.bits + lit.bits + dist.bits;
        const fixed_bits = fixedBits(&e.lit_freqs);
        const has_match = for (e.dist_freqs) |f| {
            if (f != 0) break true;
        } else false;
        if (!has_match) {
            const stored_bits = ((5 -% w.count) & 7) + 32 + n * 8;
            if (@min(own_bits, fixed_bits) >= stored_bits) {
                w.write(@intFromBool(final), 3);
                w.alignByte();
                const len: u16 = @intCast(n);
                std.mem.writeInt(u16, w.out[w.at..][0..2], len, .little);
                std.mem.writeInt(u16, w.out[w.at + 2 ..][0..2], ~len, .little);
                @memcpy(w.out[w.at + 4 ..][0..n], e.data[e.block_start..][0..n]);
                w.at += 4 + n;
                return;
            }
        }
        if (own_bits < fixed_bits) {
            w.write(@as(u32, @intFromBool(final)) | 2 << 1 | (n_lit - 257) << 3 | (n_dist - 1) << 8 | table.n_order << 13, 17);
            table.write(w);
            e.writeTokens(n, codes[0..286], lens[0..286], codes[n_lit..][0..30], lens[n_lit..][0..30], n_lit);
        } else {
            w.write(@as(u32, @intFromBool(final)) | 1 << 1, 3);
            e.writeTokens(n, &fixed_lit_codes, &fixed_lit_lens, &fixed_dist_codes, &fixed_dist_lens, 286);
        }
    }

    fn writeTokens(e: *Encoder, n: usize, codes: *const [286]u16, lens: *const [286]u8, dist_codes: *const [30]u16, dist_lens: *const [30]u8, n_lit: usize) void {
        // Code and length together, so a token needs one look.
        var lit: [286]u32 = undefined;
        for (lit[0..n_lit], codes[0..n_lit], lens[0..n_lit]) |*v, c, l| v.* = @as(u32, l) << 16 | c;
        var w = e.bits;
        const tokens = e.tokens[0..n];
        for (tokens) |t| {
            // Up to 7 bits are left from before, and a token has at most 48.
            if (t & match_bit == 0) {
                const c = lit[t & 0xff];
                w.push(c & 0xffff, c >> 16);
            } else {
                const len = t >> 16 & 0xff;
                const dist = t & 0x7fff;
                const lc = len_code[len];
                const c = lit[@as(usize, 257) + lc];
                w.push(c & 0xffff, c >> 16);
                w.push(len - len_base[lc], len_extra[lc]);
                const dc = distCode(dist);
                w.push(dist_codes[dc], dist_lens[dc]);
                w.push(dist - dist_base[dc], dist_extra[dc]);
            }
            w.flush();
        }
        w.push(lit[256] & 0xffff, lit[256] >> 16);
        w.flush();
        e.bits = w;
    }
};

const Match = struct { len: u32, dist: u32 };

inline fn hash(data: []const u8, i: usize) usize {
    const v = if (i + 4 <= data.len)
        std.mem.readInt(u32, data[i..][0..4], .big) >> 8
    else
        std.mem.readInt(u24, data[i..][0..3], .big);
    return (v *% 0x9E3779B1) >> (32 - hash_bits);
}

fn Finder(comptime Pos: type) type {
    return struct {
        data: []const u8,
        head: *[1 << hash_bits]Pos,
        chain: *[window]Pos,

        const none = std.math.maxInt(Pos);
        const F = @This();

        inline fn add(f: F, i: usize, h: usize) void {
            // The position before it can be too old: `find` stops there.
            f.chain[i % window] = f.head[h];
            f.head[h] = @intCast(i);
        }

        /// The longest match at `i` with more than `min` bytes, and of those the
        /// nearest one. With none, `len` is `min`.
        inline fn find(f: F, i: usize, h: usize, min: u32, chain_len: u32, good_at: u32) Match {
            const first = f.head[h];
            if (first == none or (Pos == u32 and i - first > window)) return .{ .len = min, .dist = 0 };
            return f.walk(i, first, min, chain_len, good_at);
        }

        fn walk(f: F, i: usize, first: Pos, min: u32, chain_len: u32, good_at: u32) Match {
            const here = f.data[i..];
            const longest: u32 = @intCast(@min(here.len, max_match));
            const nice = @min(nice_len, longest);
            var best: Match = .{ .len = min, .dist = 0 };
            var left = chain_len;
            var good = good_at;
            var at: usize = first;
            var tail: Tail = .init(here, min);
            while (true) {
                // Most positions of the chain fail here, so this loop has only
                // what they need.
                while (!tail.fits(f.data, at)) {
                    left -= 1;
                    if (left == 0) return best;
                    const next = f.chain[at % window];
                    if (next == none) return best;
                    at = next;
                    if (Pos == u32 and i - at > window) return best;
                }
                const len = matchLen(f.data[at..], here, longest);
                if (len > best.len) {
                    best = .{ .len = len, .dist = @intCast(i - at) };
                    if (len >= nice) return best;
                    if (len >= good) {
                        // The step to this position counts for the quarter too.
                        left = ((left - 1) >> 2) + 1;
                        good = max_match; // one time only
                    }
                    tail = .init(here, len);
                }
                left -= 1;
                if (left == 0) return best;
                const next = f.chain[at % window];
                if (next == none) return best;
                at = next;
                if (Pos == u32 and i - at > window) return best;
            }
        }
    };
}

/// The last 4 bytes of a match that is one byte longer than the best one. A
/// position without them has no better match. After a best match of 2 bytes it
/// is only 3 bytes, but a fourth one can always be read.
const Tail = struct {
    offset: usize,
    mask: u32,
    bytes: u32,

    inline fn init(here: []const u8, len: u32) Tail {
        if (len == min_match - 1) {
            const bytes = @as(u32, std.mem.readInt(u16, here[0..2], .little)) | @as(u32, here[2]) << 16;
            return .{ .offset = 0, .mask = 0xffffff, .bytes = bytes };
        }
        return .{ .offset = len - 3, .mask = 0xffffffff, .bytes = std.mem.readInt(u32, here[len - 3 ..][0..4], .little) };
    }

    inline fn fits(t: Tail, data: []const u8, at: usize) bool {
        return std.mem.readInt(u32, data[at + t.offset ..][0..4], .little) & t.mask == t.bytes;
    }
};

inline fn matchLen(a: []const u8, b: []const u8, longest: u32) u32 {
    var n: u32 = 0;
    while (n + 8 <= longest) : (n += 8) {
        const diff = std.mem.readInt(u64, a[n..][0..8], .little) ^ std.mem.readInt(u64, b[n..][0..8], .little);
        if (diff != 0) return n + @ctz(diff) / 8;
    }
    while (n < longest and a[n] == b[n]) n += 1;
    return n;
}

const BitWriter = struct {
    out: []u8,
    at: usize,
    /// The bits that are not in `out` yet, the first one lowest. After `flush`
    /// they are fewer than 8.
    buf: u64 = 0,
    count: u32 = 0,

    inline fn push(w: *BitWriter, v: u32, n: u32) void {
        w.buf |= @as(u64, v) << @intCast(w.count);
        w.count += n;
    }

    inline fn flush(w: *BitWriter) void {
        std.mem.writeInt(u64, w.out[w.at..][0..8], w.buf, .little);
        w.at += w.count >> 3;
        w.buf >>= @intCast(w.count & 0x38);
        w.count &= 7;
    }

    fn write(w: *BitWriter, v: u32, n: u32) void {
        w.push(v, n);
        w.flush();
    }

    fn alignByte(w: *BitWriter) void {
        if (w.count == 0) return;
        w.count = 8;
        w.flush();
    }
};

/// The lengths of the two codes of a block, with their own code.
const LengthTable = struct {
    values: [286 + 30]u8 = undefined,
    extra: [286 + 30]u8 = undefined,
    len: usize = 0,
    codes: [19]u16 = undefined,
    lens: [19]u8 = @splat(0),
    /// The number of lengths in `order` after the first 4.
    n_order: u32 = 0,
    /// The bits of the table without the lengths in `order`.
    bits: u32 = 0,

    const order = [19]u8{ 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 };
    const extra_bits: [19]u8 = @as([16]u8, @splat(0)) ++ .{ 2, 3, 7 };

    fn init(all: []const u8) LengthTable {
        var t: LengthTable = .{};
        var freqs: [19]u16 = @splat(0);
        var prev: u8 = 0;
        var i: usize = 0;
        while (i < all.len) {
            const v = all[i];
            // A repeat of a length comes after the length itself.
            const longest: usize = if (v == 0) 138 else if (v != prev) 1 else 6;
            prev = v;
            var n: usize = 1;
            while (n < longest and i + n < all.len and all[i + n] == v) n += 1;
            i += n;
            switch (n) {
                1, 2 => for (0..n) |_| t.add(&freqs, v, 0),
                3...10 => t.add(&freqs, if (v == 0) 17 else 16, @intCast(n - 3)),
                else => t.add(&freqs, 18, @intCast(n - 11)),
            }
        }
        t.bits += huffman(19, &freqs, &t.codes, &t.lens, 7, false).bits;
        for (order[4..], 1..) |k, n| {
            if (freqs[k] != 0) t.n_order = @intCast(n);
        }
        return t;
    }

    fn add(t: *LengthTable, freqs: *[19]u16, value: u8, extra: u8) void {
        t.values[t.len] = value;
        t.extra[t.len] = extra;
        t.len += 1;
        freqs[value] += 1;
        t.bits += extra_bits[value];
    }

    fn write(t: *const LengthTable, w: *BitWriter) void {
        for (order[0 .. 4 + t.n_order]) |k| w.write(t.lens[k], 3);
        for (t.values[0..t.len], t.extra[0..t.len]) |v, x| {
            w.push(t.codes[v], t.lens[v]);
            w.push(x, extra_bits[v]);
            w.flush();
        }
    }
};

const Code = struct {
    /// The bits of all symbols together.
    bits: u32,
    /// The last symbol with a code.
    last: u32,
};

/// The Huffman code for `freqs`: the bits of each symbol, reversed, and its
/// length. A symbol with frequency 0 has length 0 and no code. `lens` is all 0
/// before. Symbols with the same frequency can get different lengths, and the
/// order of this heap decides which, so it is the order of the library.
fn huffman(comptime n: usize, freqs: *const [n]u16, codes: *[n]u16, lens: *[n]u8, max_len: u8, one_is_enough: bool) Code {
    // An entry is frequency << 32 | depth << 16 | node. A symbol is its own
    // node, and the inner nodes follow from n.
    var heap: [n + 1]u64 = undefined;
    var len: usize = 0;
    for (freqs, 0..) |f, i| {
        heap[len] = @as(u64, f) << 32 | i;
        len += @intFromBool(f != 0);
    }
    if (len == 0) {
        heap[0] = 0;
        len = 1;
    }
    if (len == 1 and one_is_enough) {
        const only: u16 = @truncate(heap[0]);
        lens[only] = 1;
        codes[only] = 0;
        return .{ .bits = freqs[only], .last = only };
    }
    const last = @max(@as(u16, @truncate(heap[len - 1])), 1);
    if (len == 1) {
        const other: u16 = @intFromBool(@as(u16, @truncate(heap[0])) == 0);
        heap[1] = @as(u64, freqs[other]) << 32 | other;
        len = 2;
    }

    var i = (len - 2) / 2 + 1;
    while (i > 0) {
        i -= 1;
        siftDown(heap[0..len], i, heap[i]);
    }
    var parents: [2 * n]u16 = undefined;
    // The nodes in the order in which they get a parent, so parents are later.
    var nodes: [2 * n]u16 = undefined;
    var n_nodes: usize = 0;
    var inner: u16 = n;
    while (len > 1) : (inner += 1) {
        const a = heap[0];
        len -= 1;
        siftDown(heap[0..len], 0, heap[len]);
        const b = heap[0];
        for ([_]u64{ a, b }) |v| {
            const node: u16 = @truncate(v);
            nodes[n_nodes] = node;
            n_nodes += 1;
            parents[node] = inner;
        }
        const depth = @max(a >> 16 & 0xffff, b >> 16 & 0xffff) + 1;
        siftDown(heap[0..len], 0, ((a >> 32) + (b >> 32)) << 32 | depth << 16 | inner);
    }

    // From the root down: the length of a node is one more than of its parent.
    var counts: [16]u16 = @splat(0);
    var node_lens: [2 * n]u8 = undefined;
    @memset(node_lens[0..n], 0);
    node_lens[inner - 1] = 0;
    var too_long: usize = 0;
    var k = n_nodes;
    while (k > 0) {
        k -= 1;
        const node = nodes[k];
        const above = node_lens[parents[node]];
        too_long += @intFromBool(above == max_len);
        const l = above + @intFromBool(above != max_len);
        node_lens[node] = l;
        counts[l] += @intFromBool(node < n);
    }
    lens.* = node_lens[0..n].*;
    if (too_long > 0) {
        @branchHint(.unlikely);
        shorten(n, lens, &counts, nodes[0..n_nodes], too_long, max_len);
    }

    var next: [16]u16 = undefined;
    next[0] = 0;
    var code: u16 = 0;
    for (counts[1..], next[1..]) |c, *v| {
        v.* = code;
        code +%= c;
        code <<= 1;
    }
    var bits: u32 = 0;
    for (freqs, codes, lens) |f, *c, l| {
        // With length 0, all of it is 0. No branch: it would be a wrong guess
        // for many of the symbols.
        c.* = @intCast(@as(u32, @bitReverse(next[l])) >> @intCast(16 - @as(u32, l)));
        next[l] += @intFromBool(l != 0);
        bits += @as(u32, f) * l;
    }
    return .{ .bits = bits, .last = last };
}

/// Puts `v` at `start` or below, so that each entry is not larger than the two
/// under it. Of two equal ones the left one goes up, and `v` stays above one
/// that is equal to it, as in the library.
inline fn siftDown(heap: []u64, start: usize, v: u64) void {
    // The smaller ones go up as far as the end, without a look at `v`: it came
    // from the end or is a sum, so its place is almost always near the end. Then
    // it goes up from there. This has one wrong guess and not one for each level.
    var i = start;
    while (2 * i + 2 < heap.len) {
        const l = 2 * i + 1;
        const min = l + @intFromBool(heap[l + 1] | 0xffff < heap[l]);
        heap[i] = heap[min];
        i = min;
    }
    if (2 * i + 1 < heap.len) {
        heap[i] = heap[2 * i + 1];
        i = 2 * i + 1;
    }
    while (i > start) {
        const up = (i - 1) / 2;
        if (heap[up] >> 16 < v >> 16) break;
        heap[i] = heap[up];
        i = up;
    }
    heap[i] = v;
}

/// `too_long` nodes would be under the depth `max_len`. Moves them up, each one
/// beside a symbol of a smaller depth, and gives out the lengths again: the
/// longest to the rarest symbols.
fn shorten(comptime n: usize, lens: *[n]u8, counts: *[16]u16, nodes: []const u16, too_long: usize, max_len: u8) void {
    var left = too_long;
    outer: while (true) {
        var deepest = max_len - 1;
        while (counts[deepest] == 0) deepest -= 1;
        while (left != 0) {
            counts[deepest] -= 1;
            counts[deepest + 1] += 2;
            counts[max_len] -= 1;
            left -= 2;
            if (left == 0) break :outer;
            deepest += 1;
            if (deepest == max_len) continue :outer;
        }
    }
    var k = nodes.len;
    for (counts[1..], 1..) |count, l| {
        var remaining = count;
        while (remaining != 0) {
            k -= 1;
            if (nodes[k] >= n) continue;
            lens[nodes[k]] = @intCast(l);
            remaining -= 1;
        }
    }
}

fn fixedBits(lit_freqs: *const [286]u16) u32 {
    var bits: u32 = 0;
    for (lit_freqs, fixed_lit_lens, 0..) |f, l, i| {
        // The 5 bits of the distance of a match.
        bits += @as(u32, f) * (l + @as(u32, if (i > 256) 5 else 0));
    }
    return bits;
}

const fixed_lit_lens: [286]u8 = @as([144]u8, @splat(8)) ++ @as([112]u8, @splat(9)) ++ @as([24]u8, @splat(7)) ++ @as([6]u8, @splat(8));
const fixed_lit_codes: [286]u16 = blk: {
    @setEvalBranchQuota(4000);
    var out: [286]u16 = undefined;
    for (&out, 0..) |*c, i| c.* = switch (i) {
        0...143 => @bitReverse(@as(u8, 0x30 + i)),
        144...255 => @bitReverse(@as(u9, 0x190 + i - 144)),
        256...279 => @bitReverse(@as(u7, i - 256)),
        else => @bitReverse(@as(u8, 0xc0 + i - 280)),
    };
    break :blk out;
};
const fixed_dist_lens: [30]u8 = @splat(5);
const fixed_dist_codes: [30]u16 = blk: {
    var out: [30]u16 = undefined;
    for (&out, 0..) |*c, i| c.* = @bitReverse(@as(u5, i));
    break :blk out;
};

/// The codes of a length less 3 and of a distance less 1 (RFC 1951, 3.2.5).
const len_extra = [29]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 };
const len_base = [29]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 12, 14, 16, 20, 24, 28, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 255 };
const len_code: [256]u8 = blk: {
    @setEvalBranchQuota(20_000);
    var out: [256]u8 = undefined;
    for (len_base, 0..) |base, c| {
        for (out[base..]) |*v| v.* = c;
    }
    break :blk out;
};
const dist_extra = [30]u8{ 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 };
const dist_base = [30]u32{ 0, 1, 2, 3, 4, 6, 8, 12, 16, 24, 32, 48, 64, 96, 128, 192, 256, 384, 512, 768, 1024, 1536, 2048, 3072, 4096, 6144, 8192, 12288, 16384, 24576 };

/// Two codes for each power of 2: the highest bit, and the one after it.
inline fn distCode(dist: u32) u32 {
    if (dist < 4) return dist;
    const top = 31 - @as(u32, @clz(dist));
    return 2 * top + (dist >> @intCast(top - 1) & 1);
}

/// CRC-32 of gzip, 16 bytes at a time: one table for each place in the 16.
pub fn crc32(data: []const u8) u32 {
    var crc: u32 = 0xffffffff;
    var rest = data;
    while (rest.len >= 16) : (rest = rest[16..]) {
        var v: [16]u8 = rest[0..16].*;
        const first = std.mem.readInt(u32, v[0..4], .little) ^ crc;
        std.mem.writeInt(u32, v[0..4], first, .little);
        crc = 0;
        inline for (0..16) |i| crc ^= crc_tables[15 - i][v[i]];
    }
    for (rest) |b| crc = crc >> 8 ^ crc_tables[0][@as(u8, @truncate(crc)) ^ b];
    return ~crc;
}

const crc_tables: [16][256]u32 = blk: {
    @setEvalBranchQuota(100_000);
    var t: [16][256]u32 = undefined;
    for (0..256) |i| {
        var c: u32 = i;
        for (0..8) |_| c = if (c & 1 != 0) c >> 1 ^ 0xedb88320 else c >> 1;
        t[0][i] = c;
    }
    for (1..16) |k| {
        for (0..256) |i| t[k][i] = t[k - 1][i] >> 8 ^ t[0][t[k - 1][i] & 0xff];
    }
    break :blk t;
};

// ---- tests -------------------------------------------------------------------

fn library(a: Allocator, data: []const u8) ![]u8 {
    const flate = std.compress.flate;
    var out = try std.Io.Writer.Allocating.initCapacity(a, 64);
    defer out.deinit();
    var buffer: [flate.max_window_len]u8 = undefined;
    var c = try flate.Compress.init(&out.writer, &buffer, .gzip, .default);
    try c.writer.writeAll(data);
    try c.finish();
    return out.toOwnedSlice();
}

fn expectSame(work: *Work, data: []const u8) !void {
    const a = std.testing.allocator;
    const want = try library(a, data);
    defer a.free(want);
    const got = try gzip(a, work, data);
    defer a.free(got);
    if (std.mem.eql(u8, want, got)) return;
    std.debug.print("{d} bytes: {d} from the library, {d} from here\n", .{ data.len, want.len, got.len });
    return error.NotTheSame;
}

test "crc32 is the one of the library for each length" {
    var data: [100]u8 = undefined;
    for (&data, 0..) |*b, i| b.* = @truncate(i * 37 + 11);
    for (0..data.len + 1) |n| try std.testing.expectEqual(std.hash.Crc32.hash(data[0..n]), crc32(data[0..n]));
}

test "each distance and length has the code of the RFC" {
    for (0..window) |d| {
        const c = distCode(@intCast(d));
        try std.testing.expect(d >= dist_base[c] and d - dist_base[c] < @as(u32, 1) << @intCast(dist_extra[c]));
    }
    for (0..256) |l| {
        const c = len_code[l];
        try std.testing.expect(l >= len_base[c] and l - len_base[c] < @as(u32, 1) << @intCast(len_extra[c]));
    }
}

/// Data with matches of many lengths and distances. `kind` selects how many
/// different bytes there are, and how often a part comes again.
fn fill(r: std.Random, data: []u8, kind: usize) void {
    const letters: u16 = ([_]u16{ 256, 2, 4, 16, 64, 1, 256, 40 })[kind % 8];
    const copies: u8 = ([_]u8{ 0, 10, 60, 90 })[kind / 8 % 4];
    var i: usize = 0;
    while (i < data.len) {
        if (i > 0 and r.uintLessThan(u8, 100) < copies) {
            const far = if (r.boolean()) 64 else if (r.boolean()) @as(usize, 5000) else 40_000;
            const dist = 1 + r.uintLessThan(usize, @min(i, far));
            const len = 1 + r.uintLessThan(usize, if (r.uintLessThan(u8, 8) == 0) 600 else 24);
            const end = @min(data.len, i + len);
            while (i < end) : (i += 1) data[i] = data[i - dist];
        } else {
            // The rare letters are much rarer, for codes of very different lengths.
            const v = r.uintLessThan(u16, letters);
            data[i] = @truncate(if (kind >= 32) @min(v, @as(u16, @clz(r.int(u32))) * 9) else v);
            i += 1;
        }
    }
}

test "the output is the one of the library, for many kinds of data" {
    const a = std.testing.allocator;
    const work = try a.create(Work);
    defer a.destroy(work);
    var prng: std.Random.DefaultPrng = .init(20261224);
    const r = prng.random();
    const data = try a.alloc(u8, 200_000);
    defer a.free(data);
    // Each short length, and the lengths at the borders of the window, of a
    // block, and of the buffer of the library.
    for (0..300) |n| {
        fill(r, data[0..n], n);
        try expectSame(work, data[0..n]);
    }
    for (0..64) |kind| {
        const sizes = [_]usize{ 32766, 32767, 32768, 32769, 33026, 65535, 65536, 65537, 65800, 98304, 200_000 };
        for (0..2) |k| {
            const n = sizes[(kind + k * 5) % sizes.len];
            fill(r, data[0..n], kind);
            try expectSame(work, data[0..n]);
        }
        for (0..6) |_| {
            const n = r.uintLessThan(usize, 12_000);
            fill(r, data[0..n], kind);
            try expectSame(work, data[0..n]);
        }
    }
}

test "a match at the full length of the window, and one byte more" {
    const a = std.testing.allocator;
    const work = try a.create(Work);
    defer a.destroy(work);
    var prng: std.Random.DefaultPrng = .init(7);
    const data = try a.alloc(u8, 3 * window);
    defer a.free(data);
    for ([_]usize{ window - 1, window, window + 1 }) |dist| {
        for ([_]usize{ 0, 5000, window - 3 }) |at| {
            prng.random().bytes(data);
            @memcpy(data[at + dist ..][0..40], data[at..][0..40]);
            try expectSame(work, data);
            // The same 3 bytes in between, so the far one is not the first.
            @memcpy(data[at + dist - 100 ..][0..3], data[at..][0..3]);
            try expectSame(work, data);
        }
    }
}

test "codes that would be longer than 15 bits" {
    const a = std.testing.allocator;
    const work = try a.create(Work);
    defer a.destroy(work);
    var prng: std.Random.DefaultPrng = .init(3);
    const r = prng.random();
    var data = std.ArrayList(u8).empty;
    defer data.deinit(a);
    // The deepest tree has symbols that are each 1.7 times as common as the one
    // before. The rare ones are bytes, the common ones are matches, each with
    // its own length: bytes that are so common would make matches by chance.
    for (14..19) |symbols| {
        // One block of random bytes, to copy from.
        data.clearRetainingCapacity();
        for (0..block_tokens) |_| try data.append(a, r.int(u8));
        var order: [40_000]u8 = undefined;
        var n: usize = 0;
        var count: f32 = 1;
        for (0..symbols) |k| {
            const c: usize = @intFromFloat(count);
            @memset(order[n..][0..c], @intCast(k));
            n += c;
            count *= 1.7;
        }
        r.shuffle(u8, order[0..n]);
        for (order[0..n]) |k| {
            if (k < 10) {
                try data.append(a, k);
                continue;
            }
            const from = data.items.len - 100 - r.uintLessThan(usize, 20_000);
            const len = @as(usize, k - 10) + min_match;
            for (0..len) |i| try data.append(a, data.items[from + i]);
        }
        try expectSame(work, data.items);
    }
}

test "the choice of the form of a block, where two are as short or almost" {
    const a = std.testing.allocator;
    const work = try a.create(Work);
    defer a.destroy(work);
    var prng: std.Random.DefaultPrng = .init(4);
    const r = prng.random();
    // A byte of 144 or more has 9 bits with the fixed codes, so the number of
    // them decides if the bytes as they are would be shorter.
    var data: [260]u8 = undefined;
    for (20..40) |high| {
        for (0..high) |i| data[i] = @intCast(144 + i);
        for (high..high + 20) |i| data[i] = @intCast(i);
        try expectSame(work, data[0..high]);
        try expectSame(work, data[0 .. high + 20]);
    }
    for (0..4000) |k| {
        const n = r.uintLessThan(usize, data.len);
        fill(r, data[0..n], k);
        try expectSame(work, data[0..n]);
    }
}
