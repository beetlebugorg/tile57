//! The number of a bake (`scene.BAKE_REVISION`) tells an app that a baked chart is
//! outdated. Nobody sees a danger that a repair of the bake adds, when the file on
//! the disk is the old one and its number is the new one. So this test bakes a real
//! chart and compares its depths and its dangers with those of the last number.
//!
//! Land, buoys, lights, bridges, and limits are not in it. Think of the number
//! yourself when one of them comes or goes.

const std = @import("std");
const tile57 = @import("tile57");
const portray = @import("portray");

/// The number, and the digest of the depths and the dangers that it stands for.
///
/// When the test fails, look at what changed in the bake:
/// - A danger or a depth shows, goes, or has another value: raise `BAKE_REVISION`
///   by one and say there why. Then copy both numbers of the failed test.
/// - Something else, such as another tile for a point at an edge: copy the digest,
///   and leave the number.
const REVISION = 12;
const DIGEST = 0x3a7815991b59a069;

/// What the digest has of a feature. A feature with none of `VALUES` is not in it: a
/// change of its look needs no new bake.
const VALUES = [_][]const u8{ "danger", "danger_lo", "danger_hi", "danger_deep", "danger_depth", "depth", "drval1", "drval2", "valdco", "safety_lo", "safety_hi" };
/// These hide a feature from some or from all scales, or give it another sign.
const SHOWS = [_][]const u8{ "display_category", "scamin", "vg", "symbol_name" };
/// The step of the place of a point, in units of a tile: 1/256 of its width. A finer
/// step fails for a last digit that differs between two builds.
const STEP = 16;

fn isIn(list: []const []const u8, key: []const u8) bool {
    for (list) |k| if (std.mem.eql(u8, k, key)) return true;
    return false;
}

fn number(v: tile57.mvt.Value) f64 {
    return switch (v) {
        .int => |n| @floatFromInt(n),
        .uint => |n| @floatFromInt(n),
        .float => |n| n,
        .double => |n| n,
        .boolean => |n| @floatFromInt(@intFromBool(n)),
        .string => |s| @floatFromInt(std.hash.Crc32.hash(s)),
    };
}

/// The sum of the hashes of the features, so their order does not count.
fn digest(a: std.mem.Allocator, chart: *tile57.Chart, seen: *usize) !u64 {
    const tile = tile57.tile;
    const reader = chart.pmtilesReader().?;
    const b = chart.decodedCoverage().?.bbox;
    var sum: u64 = 0;
    for (reader.header.min_zoom..reader.header.max_zoom + 1) |zoom| {
        const z: u8 = @intCast(zoom);
        const nw = tile.tileAt(@as(f64, @floatFromInt(b[0])) / 1e7, @as(f64, @floatFromInt(b[3])) / 1e7, z);
        const se = tile.tileAt(@as(f64, @floatFromInt(b[2])) / 1e7, @as(f64, @floatFromInt(b[1])) / 1e7, z);
        for (nw.y..se.y + 1) |y| for (nw.x..se.x + 1) |x| {
            const raw = (try reader.getTile(a, z, @intCast(x), @intCast(y))) orelse continue;
            for (try tile57.mlt.decode(a, raw)) |layer| for (layer.features) |f| {
                const counts = for (f.properties) |p| {
                    if (isIn(&VALUES, p.key)) break true;
                } else false;
                if (!counts) continue;
                var one = std.hash.Wyhash.hash(0, layer.name) +% std.hash.Wyhash.hash(1, std.mem.asBytes(&[3]u32{ z, @intCast(x), @intCast(y) }));
                for (f.properties) |p| {
                    if (!isIn(&VALUES, p.key) and !isIn(&SHOWS, p.key)) continue;
                    // A float of 32 bits has no more than seven good digits.
                    const v: i64 = @intFromFloat(@round(number(p.value) * 1000));
                    one +%= std.hash.Wyhash.hash(std.hash.Wyhash.hash(2, p.key), std.mem.asBytes(&v));
                }
                if (f.parts.len == 1 and f.parts[0].len == 1) {
                    const at = [2]i32{ @divFloor(f.parts[0][0].x, STEP), @divFloor(f.parts[0][0].y, STEP) };
                    one +%= std.hash.Wyhash.hash(4, std.mem.asBytes(&at));
                }
                sum +%= std.hash.Wyhash.hash(3, std.mem.asBytes(&one));
                seen.* += 1;
            };
        };
    }
    return sum;
}

test "a bake with other depths or dangers has another number" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = (try tile57.bake.chartBytes("bindings/go/testdata/US5MD1MC.000", null)) orelse return error.NoArchive;
    defer tile57.freeBytes(bytes);
    const chart = try tile57.Chart.openBytes(try a.dupe(u8, bytes), .pmtiles, null);
    defer chart.deinit();
    const meta = (try chart.pmtilesReader().?.metadataJson(a)).?;
    const revision = tile57.scene.bakeRevision(meta.text).?;
    var seen: usize = 0;
    const got = try digest(a, chart, &seen);
    try std.testing.expect(seen > 1000);
    if (got == DIGEST and revision == REVISION) return;
    std.debug.print(
        \\The depths or the dangers of a baked chart are not those of number {d}.
        \\Read the comment of DIGEST in src/bake_revision_test.zig. This bake has:
        \\  const REVISION = {d};
        \\  const DIGEST = 0x{x};
        \\
    , .{ REVISION, revision, got });
    return error.TheBakeIsNotTheOneOfItsNumber;
}

test "the tiles of a chart made by four threads give the bytes of one thread" {
    tile57.portray.setQuiet(true);
    const cell = "bindings/go/testdata/US5MD1MC.000";
    const one = (try tile57.bake.chartBytes(cell, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(one);
    // A worker of a bake with fewer charts than workers sets this for its thread.
    tile57.scene.bake_enc.tile_threads = 4;
    defer tile57.scene.bake_enc.tile_threads = 1;
    const four = (try tile57.bake.chartBytes(cell, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(four);
    try std.testing.expectEqual(one.len, four.len);
    try std.testing.expect(std.mem.eql(u8, one, four));
}

test "the rules of a chart run by four threads give the bytes of one thread" {
    tile57.portray.setQuiet(true);
    const cell = "bindings/go/testdata/US5MD1MC.000";
    const one = (try tile57.bake.chartBytes(cell, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(one);
    // A worker of a bake with fewer charts than workers sets this for its thread.
    portray.pass_threads = 4;
    defer portray.pass_threads = 1;
    const four = (try tile57.bake.chartBytes(cell, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(four);
    try std.testing.expectEqual(one.len, four.len);
    try std.testing.expect(std.mem.eql(u8, one, four));
}

test "a chart that takes the spare workers of a bake gives the same bytes, and gives them back" {
    tile57.portray.setQuiet(true);
    const cell = "bindings/go/testdata/US5MD1MC.000";
    const one = (try tile57.bake.chartBytes(cell, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(one);
    // Three workers of the bake have no chart any more.
    var pool = std.atomic.Value(usize).init(3);
    tile57.scene.bake_enc.spare = &pool;
    defer tile57.scene.bake_enc.spare = null;
    const helped = (try tile57.bake.chartBytes(cell, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(helped);
    try std.testing.expectEqual(one.len, helped.len);
    try std.testing.expect(std.mem.eql(u8, one, helped));
    try std.testing.expectEqual(3, pool.load(.monotonic));
    try std.testing.expectEqual(1, portray.pass_threads);
}

test "a taker of spare workers gets no more than there are, and no more than it asks for" {
    const bake_enc = tile57.scene.bake_enc;
    try std.testing.expectEqual(0, bake_enc.takeSpare(4)); // no bake with workers
    var pool = std.atomic.Value(usize).init(3);
    bake_enc.spare = &pool;
    defer bake_enc.spare = null;
    try std.testing.expectEqual(2, bake_enc.takeSpare(2));
    try std.testing.expectEqual(0, bake_enc.takeSpare(0));
    try std.testing.expectEqual(1, bake_enc.takeSpare(4));
    try std.testing.expectEqual(0, bake_enc.takeSpare(4));
    bake_enc.giveSpare(3);
    bake_enc.giveSpare(0);
    try std.testing.expectEqual(3, pool.load(.monotonic));
}
