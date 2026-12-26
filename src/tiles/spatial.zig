//! Window queries in drawing order. Each bit is one feature (or one
//! drawing operation) in its original position. The four masks answer
//! "starts by x", "starts by y", "ends after x", "ends after y". Their
//! intersection is conservative. The caller tests the exact bounds of
//! the set bits, including the ones at the edge of a bin.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
pub const Box = [4]f64;
const bins = 32;
const Word = u64;
const bits = @bitSizeOf(Word);

fn valid(b: Box) bool {
    for (b) |v| if (!std.math.isFinite(v)) return false;
    return b[0] <= b[2] and b[1] <= b[3];
}

/// The index belongs to the caller's arena. Fill in order or at random,
/// then finish once. After that any number of queries may share it.
pub const Index = struct {
    data: []Word,
    len: usize,
    words: usize,
    origin: [2]f64,
    scale: [2]f64,

    pub fn init(arena: Allocator, len: usize, extent: Box) !Index {
        const words = len / bits + @as(usize, @intFromBool(len % bits != 0));
        const data = try arena.alloc(Word, std.math.mul(usize, words, bins * 4 + 1) catch return error.OutOfMemory);
        @memset(data, 0);
        var scale: [2]f64 = .{ 0, 0 };
        if (valid(extent)) {
            for (&scale, 0..) |*s, j| {
                const width = extent[j + 2] - extent[j];
                if (width > 0 and std.math.isFinite(bins / width)) s.* = bins / width;
            }
        }
        return .{ .data = data, .len = len, .words = words, .origin = .{ extent[0], extent[1] }, .scale = scale };
    }

    pub fn extentOf(boxes: []const ?Box) Box {
        const max = std.math.floatMax(f64);
        var b = Box{ max, max, -max, -max };
        for (boxes) |maybe| {
            const x = maybe orelse continue;
            if (!valid(x)) continue;
            for (0..2) |j| {
                b[j] = @min(b[j], x[j]);
                b[j + 2] = @max(b[j + 2], x[j + 2]);
            }
        }
        return b;
    }

    inline fn slot(self: *const Index, v: f64, j: usize) usize {
        const k = self.scale[j];
        if (k == 0) return 0;
        return @intFromFloat(@min(bins - 1, @max(0, (v - self.origin[j]) * k)));
    }

    inline fn offsets(self: *const Index, maybe: ?Box) [4]usize {
        if (maybe) |b| if (valid(b)) return .{
            self.slot(b[0], 0), self.slot(b[1], 1),
            self.slot(b[2], 0), self.slot(b[3], 1),
        };
        // An unknown extent must never make a feature disappear.
        return .{ 0, 0, bins - 1, bins - 1 };
    }

    /// A feature with extended reach (e.g. a light sector) can be
    /// queried with a second, larger window in the same walk.
    pub fn add(self: *Index, i: usize, b: ?Box, extended: bool) void {
        std.debug.assert(i < self.len);
        const w = i / bits;
        const bit = @as(Word, 1) << @truncate(i % bits);
        const pos = self.offsets(b);
        inline for (0..4) |j| self.data[(j * bins + pos[j]) * self.words + w] |= bit;
        if (extended) self.data[4 * bins * self.words + w] |= bit;
    }

    pub fn finish(self: *Index) void {
        inline for (0..4) |j| {
            for (1..bins) |k| {
                const b = if (j < 2) k else bins - 1 - k;
                const row = (j * bins + b) * self.words;
                const prev = if (j < 2) row - self.words else row + self.words;
                for (self.data[row..][0..self.words], self.data[prev..][0..self.words]) |*dst, src| dst.* |= src;
            }
        }
    }

    fn masks(self: *const Index, b: Box) Masks {
        const q = self.offsets(b);
        var m: Masks = undefined;
        inline for (0..4) |j| m.ends[j] = self.data[(j * bins + q[j ^ 2]) * self.words ..][0..self.words];
        return m;
    }

    pub fn query(self: *const Index, near: Box, extended: ?Box) Cursor {
        return .{
            .regular = self.masks(near),
            .wide = if (extended) |b| self.masks(b) else null,
            .extended = self.data[4 * bins * self.words ..],
        };
    }
};

const Masks = struct {
    ends: [4][]const Word,
    inline fn get(m: *const Masks, i: usize) Word {
        return m.ends[0][i] & m.ends[1][i] & m.ends[2][i] & m.ends[3][i];
    }
};

pub const Cursor = struct {
    regular: Masks,
    wide: ?Masks,
    extended: []const Word,
    pending: Word = 0,
    row: usize = 0,

    pub fn next(it: *Cursor) ?usize {
        while (it.pending == 0) {
            const i = it.row;
            if (i == it.extended.len) return null;
            it.row += 1;
            it.pending = it.regular.get(i);
            if (it.wide) |*wide| it.pending |= it.extended[i] & wide.get(i);
        }
        const bit = @ctz(it.pending);
        it.pending &= it.pending - 1;
        return (it.row - 1) * bits + bit;
    }
};

fn touches(x: Box, y: Box) bool {
    return x[0] <= y[2] and x[2] >= y[0] and x[1] <= y[3] and x[3] >= y[1];
}

test "the window preserves every hit once in order, including extended and unknown bounds" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var rng = std.Random.DefaultPrng.init(97531);
    const r = rng.random();
    const randomBox = struct {
        fn make(rand: std.Random) Box {
            const x = @as(f64, @floatFromInt(rand.int(i16))) / 1024;
            const y = @as(f64, @floatFromInt(rand.int(i16))) / 1024;
            return .{ x, y, x + rand.float(f64) * 4, y + rand.float(f64) * 4 };
        }
    }.make;
    var boxes: [321]?Box = undefined;
    for (&boxes, 0..) |*b, i| b.* = if (i % 83 == 0) null else randomBox(r);
    for ([_]usize{ 0, 1, 63, 64, 65, boxes.len }) |n| {
        var index = try Index.init(arena.allocator(), n, Index.extentOf(boxes[0..n]));
        for (boxes[0..n], 0..) |b, i| index.add(i, b, i % 5 == 0);
        index.finish();
        for (0..400) |_| {
            const q = randomBox(r);
            const w = Box{ q[0] - 6, q[1] - 3, q[2] + 6, q[3] + 3 };
            var it = index.query(q, w);
            var candidate = it.next();
            for (boxes[0..n], 0..) |b, i| {
                if (candidate == i) {
                    candidate = it.next();
                    continue;
                }
                const known = b orelse return error.HidUnknownFeature;
                try std.testing.expect(!touches(known, if (i % 5 == 0) w else q));
            }
            try std.testing.expect(candidate == null);
        }
    }
}

test "edges, coincident points and positions beyond the grid stay visible" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var index = try Index.init(arena.allocator(), 3, .{ 0, 7, 32, 7 });
    index.add(2, .{ 35, 7, 36, 7 }, false);
    index.add(0, .{ -1, 7, 5, 7 }, false);
    index.add(1, .{ 5, 7, 5, 7 }, false);
    index.finish();
    var q = index.query(.{ 5, 7, 5, 7 }, null);
    try std.testing.expectEqual(@as(?usize, 0), q.next());
    try std.testing.expectEqual(@as(?usize, 1), q.next());
    try std.testing.expect(q.next() == null);
    var beyond = index.query(.{ 36, 7, 36, 7 }, null);
    try std.testing.expectEqual(@as(?usize, 2), beyond.next());
}
