//! gzip compress/decompress over the Zig streaming flate API.
//! Used for MVT tile payloads and PMTiles directories/metadata.

const std = @import("std");
const flate = std.compress.flate;
const Allocator = std.mem.Allocator;

/// gzip-compress `data`. Caller owns the returned slice.
pub fn compress(gpa: Allocator, data: []const u8) ![]u8 {
    // Allocating output needs a non-trivial buffer (Compress asserts > 8).
    var out = try std.Io.Writer.Allocating.initCapacity(gpa, @max(64, data.len / 2));
    defer out.deinit();
    var work: [flate.max_window_len]u8 = undefined; // Compress asserts >= window
    var c = try flate.Compress.init(&out.writer, &work, .gzip, flate.Compress.Options.default);
    try c.writer.writeAll(data);
    try c.finish();
    return try out.toOwnedSlice();
}

/// The output limit of one tile payload.
pub const max_tile: usize = 32 << 20;
/// The output limit of one PMTiles directory (root or leaf).
pub const max_directory: usize = 32 << 20;
/// The output limit of the metadata JSON of an archive.
pub const max_metadata: usize = 64 << 20;

pub const DecompressError = error{
    /// The output is longer than the limit of the call.
    TooLarge,
    /// The input is not a valid gzip stream.
    BadGzip,
} || Allocator.Error;

/// gzip-decompress `data` into at most `limit` bytes. A longer output gives
/// error.TooLarge before the decoder allocates past the limit. Caller owns
/// the returned slice.
pub fn decompress(gpa: Allocator, data: []const u8, limit: usize) DecompressError![]u8 {
    var in = std.Io.Reader.fixed(data);
    var window: [flate.max_window_len]u8 = undefined;
    var d = flate.Decompress.init(&in, .gzip, &window);
    return d.reader.allocRemaining(gpa, .limited(limit)) catch |e| switch (e) {
        error.StreamTooLong => error.TooLarge,
        error.ReadFailed => error.BadGzip,
        error.OutOfMemory => error.OutOfMemory,
    };
}

test "gzip round-trip" {
    const a = std.testing.allocator;
    const inputs = [_][]const u8{
        "",
        "hello",
        comptime repeat("the quick brown fox ", 50),
    };
    for (inputs) |src| {
        const z = try compress(a, src);
        defer a.free(z);
        const back = try decompress(a, z, src.len);
        defer a.free(back);
        try std.testing.expectEqualSlices(u8, src, back);
        // gzip magic
        if (z.len >= 2) {
            try std.testing.expectEqual(@as(u8, 0x1f), z[0]);
            try std.testing.expectEqual(@as(u8, 0x8b), z[1]);
        }
    }
}

/// The bytes of `s`, `n` times, at comptime. Test inputs only.
fn repeat(comptime s: []const u8, comptime n: usize) *const [s.len * n]u8 {
    comptime {
        @setEvalBranchQuota(100_000);
        var buf: [s.len * n]u8 = undefined;
        for (0..n) |i| @memcpy(buf[i * s.len ..][0..s.len], s);
        const out = buf;
        return &out;
    }
}

test "decompress stops at the limit" {
    const a = std.testing.allocator;
    // A bomb: 1 MiB of zeros packs to about 1 KiB.
    const big = try a.alloc(u8, 1 << 20);
    defer a.free(big);
    @memset(big, 0);
    const z = try compress(a, big);
    defer a.free(z);
    try std.testing.expect(z.len < 8 << 10);
    try std.testing.expectError(error.TooLarge, decompress(a, z, big.len - 1));
    try std.testing.expectError(error.TooLarge, decompress(a, z, 0));
    // Exactly at the limit is good.
    const back = try decompress(a, z, big.len);
    defer a.free(back);
    try std.testing.expectEqual(big.len, back.len);
}

test "decompress rejects a truncated stream and a bad header" {
    const a = std.testing.allocator;
    const z = try compress(a, comptime repeat("the quick brown fox ", 50));
    defer a.free(z);
    try std.testing.expectError(error.BadGzip, decompress(a, z[0 .. z.len / 2], max_tile));
    try std.testing.expectError(error.BadGzip, decompress(a, z[0 .. z.len - 4], max_tile));
    const bad = try a.dupe(u8, z);
    defer a.free(bad);
    bad[0] = 0x1e;
    try std.testing.expectError(error.BadGzip, decompress(a, bad, max_tile));
    try std.testing.expectError(error.BadGzip, decompress(a, "", max_tile));
}

test "each output limit stops a bomb one byte over it" {
    const a = std.testing.allocator;
    for ([_]usize{ max_tile, max_directory, max_metadata }) |limit| {
        const big = try a.alloc(u8, limit + 1);
        defer a.free(big);
        @memset(big, 0);
        const z = try compress(a, big);
        defer a.free(z);
        try std.testing.expect(z.len < limit / 512);
        try std.testing.expectError(error.TooLarge, decompress(a, z, limit));
    }
}
