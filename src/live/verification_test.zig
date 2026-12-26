//! Public API checks for a source view. The charts here are small enough
//! that each expected feature and each missing update can be named.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const t = std.testing;
const tile57 = @import("tile57");
const Chart = tile57.Chart;
const tc = tile57.formats.s101.testchart;
const Settings = tile57.Mariner;

fn has(stream: ?[]const u8, instruction: []const u8) bool {
    var items = std.mem.splitScalar(u8, stream orelse return false, ';');
    while (items.next()) |item| if (std.mem.eql(u8, item, instruction)) return true;
    return false;
}

test "a source view needs a checked chain and a chart in force" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base = try tc.s101Base(a, .{ .edition = "2.0" });
    const first = tile57.source.Update{ .number = 1, .bytes = try tc.s101Update(a, .{ .update = 1 }, .adds) };
    const second = tile57.source.Update{ .number = 2, .bytes = try tc.s101Update(a, .{ .update = 2 }, .adds) };
    const cancel = tile57.source.Update{ .number = 2, .bytes = try tc.s101Update(a, .{ .edition = "0", .update = 2 }, .none) };

    try t.expectError(error.IncompleteUpdates, Chart.openSourceFiles(.{ .base = base }));
    try t.expectError(error.IncompleteUpdates, Chart.openSourceFiles(.{ .base = base, .looked = true, .updates = &.{second} }));
    try t.expectError(error.IncompleteUpdates, Chart.openSourceFiles(.{ .base = base, .looked = true, .updates = &.{.{ .number = 1, .bytes = null }} }));
    try t.expectError(error.ChartCancelled, Chart.openSourceFiles(.{ .base = base, .looked = true, .updates = &.{ first, cancel } }));

    const chart = try Chart.openSourceFiles(.{ .base = base, .looked = true, .updates = &.{ first, second } });
    defer chart.deinit();
    try t.expect(chart.isSourceView());
    try t.expect(chart.pmtilesReader() == null);
    const report = try chart.report(a);
    try t.expect(report.complete());
    const view = try chart.sourceView(&.{});
    try t.expectEqual(@as(usize, 4), view.streams.len);
    for ([_]u32{ 1, 2 }) |n| {
        const p = tc.obstruction(n);
        const hits = try chart.queryFeatures(a, p.lon, p.lat, 14);
        for (hits) |hit| {
            if (hit.feature == n + 1) break;
        } else return error.MissingUpdatedFeature;
    }
}

test "source view selects danger groups without inventing a depth in a pick" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]tc.Danger{
        .{ .class = .obstruction, .water_level = "3" },
        .{ .class = .rock, .water_level = "3" },
        .{ .class = .wreck, .water_level = "3", .category = "2" },
        .{ .class = .wreck },
        .{ .class = .wreck, .category = "1" },
    };
    const bytes = try tc.s101Dangers(a, &cases);
    const chart = try Chart.openSourceFiles(.{ .base = bytes, .looked = true });
    defer chart.deinit();
    const initial = try chart.sourceView(&.{});
    try t.expectEqual(@as(usize, 2 + cases.len), initial.streams.len);
    for (initial.streams[2..6]) |stream| {
        try t.expect(has(stream, "AlertReference:NavHazard"));
        try t.expect(has(stream, "ViewingGroup:14010"));
        try t.expect(has(stream, "PointInstruction:ISODGR01"));
        try t.expect(!has(stream, "PointInstruction:QUESMRK1"));
    }
    try t.expect(!has(initial.streams[6], "PointInstruction:ISODGR01"));
    const loc = tc.obstruction(1);
    const found = try chart.queryFeatures(a, loc.lon, loc.lat, 14);
    for (found) |hit| {
        if (hit.feature != 3) continue;
        try t.expectEqualStrings("UnderwaterAwashRock", hit.class);
        try t.expect(std.mem.indexOf(u8, hit.attrs_json, "defaultClearanceDepth") == null);
        try t.expect(std.mem.indexOf(u8, hit.attrs_json, "valueOfSounding") == null);
        break;
    } else return error.MissingRock;

    var m = Settings{ .safety_contour = 30, .show_isolated_dangers_shallow = true };
    const altered = try chart.sourceView(&m);
    for (altered.streams[2..6]) |stream| {
        try t.expect(has(stream, "ViewingGroup:24020"));
        try t.expect(has(stream, "PointInstruction:ISODGR01"));
    }
    m.show_isolated_dangers_shallow = false;
    const shallow_off = try chart.sourceView(&m);
    for (shallow_off.streams[2..6]) |stream| {
        try t.expect(!has(stream, "PointInstruction:ISODGR01"));
        try t.expect(has(stream, "AlertReference:NavHazard"));
    }
}

fn picture(chart: *Chart, m: *const Settings) ![]u8 {
    const at = tc.obstruction(1);
    return chart.renderView(at.lon, at.lat, 13, 420, 300, .day, m, .png, null);
}

test "source view changes the chart on screen and restores the first pixels" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const bytes = try tc.s101Dangers(arena.allocator(), &.{.{ .class = .rock, .water_level = "3" }});
    const chart = try Chart.openSourceFiles(.{ .base = bytes, .looked = true });
    defer chart.deinit();
    const first = try picture(chart, &.{});
    defer tile57.freeBytes(first);
    try t.expect(first.len > 32 and std.mem.startsWith(u8, first, "\x89PNG\r\n\x1a\n"));
    const view = try chart.sourceView(&.{});
    try t.expect(has(view.streams[1], "ColorFill:DEPMD"));
    try t.expectError(error.InvalidView, picture(chart, &.{ .safety_contour = std.math.nan(f64) }));
    try t.expectError(error.InvalidView, chart.sourceView(&.{ .preferred_language = "eng\x00fra" }));
    const same = try chart.sourceView(&.{ .shallow_pattern = true });
    try t.expectEqual(view.streams.ptr, same.streams.ptr);
    const changed = try picture(chart, &.{ .safety_contour = 30 });
    defer tile57.freeBytes(changed);
    try t.expect(!std.mem.eql(u8, first, changed));
    const again = try picture(chart, &.{});
    defer tile57.freeBytes(again);
    try t.expectEqualSlices(u8, first, again);
}

test "archive and source show the same isolated dangers when the chart gives no depth" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.Io.Threaded.global_single_threaded.io();
    var folder = t.tmpDir(.{});
    defer folder.cleanup();
    const base = try tc.s101Dangers(a, &.{
        .{ .class = .obstruction, .water_level = "3" },
        .{ .class = .rock, .water_level = "3" },
        .{ .class = .wreck, .water_level = "3", .category = "2" },
    });
    try tc.write(io, folder.dir, &.{.{ .name = "TS5TEST1.000", .data = base }});
    const path = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &folder.sub_path, "TS5TEST1.000" });
    const live = try Chart.openSource(io, path);
    defer live.deinit();
    const bytes = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(bytes);
    const baked = try Chart.openBytes(bytes, .pmtiles, null);
    defer baked.deinit();
    try t.expect(!baked.isSourceView());
    try t.expectError(error.Unsupported, baked.sourceView(&.{}));
    try t.expect((try baked.report(a)).complete());

    // Here the same chart fits one scale and the same symbols are at the
    // same positions in both images. Neither a different zoom nor a seam
    // can explain a missing symbol.
    for ([_]Settings{
        .{},
        .{ .safety_contour = 30, .show_isolated_dangers_shallow = true },
        .{ .safety_contour = 30, .show_isolated_dangers_shallow = false },
        .{ .safety_contour = 10, .show_isolated_dangers_shallow = false },
    }) |m| {
        const first = try picture(live, &m);
        defer tile57.freeBytes(first);
        const other = try picture(baked, &m);
        defer tile57.freeBytes(other);
        errdefer std.debug.print("contour {d}, shallow {}, source {d} bytes, archive {d} bytes\n", .{ m.safety_contour, m.show_isolated_dangers_shallow, first.len, other.len });
        try t.expect(std.mem.eql(u8, first, other));
    }
}

test "the Zig only engine refuses to show or bake a chart with an unsupported rule" {
    if (tile57.portray.engine != .zig) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.Io.Threaded.global_single_threaded.io();
    var folder = t.tmpDir(.{});
    defer folder.cleanup();
    // Leave the geometry, record sizes and feature IDs intact.
    const base = try tc.s101Base(a, .{ .edition = "2.0" });
    const off = std.mem.indexOf(u8, base, "DepthArea") orelse return error.NoTestFeature;
    @memcpy(base[off..][0..9], "TestClass");
    try tc.write(io, folder.dir, &.{.{ .name = "TS5TEST1.000", .data = base }});
    const path = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &folder.sub_path, "TS5TEST1.000" });
    const live = try Chart.openSource(io, path);
    defer live.deinit();
    try t.expectError(error.UnsupportedPortrayalRule, live.sourceView(&.{}));
    try t.expectError(error.UnsupportedPortrayalRule, picture(live, &.{}));
    try t.expectError(error.UnsupportedPortrayalRule, tile57.bake.chartBytes(path, null));
}

test "a source cache is bound to the base and the contents of every update" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = tile57.source.Files{
        .name = "TS5TEST1.000",
        .looked = true,
        .base = try tc.s57Base(a, .{}, true),
        .updates = &.{
            .{ .name = "TS5TEST1.001", .number = 1, .bytes = try tc.s57Update(a, .{ .update = 1, .note = "North" }, .adds) },
            .{ .name = "TS5TEST1.002", .number = 2, .bytes = try tc.s57Update(a, .{ .update = 2 }, .adds) },
        },
    };
    const chart = try Chart.openCachedSourceFiles(files, "");
    defer chart.deinit();
    try t.expectEqual(.miss, chart.sourceCacheStatus());
    const bytes = try chart.sourceCacheBytes(a);
    const cached = try Chart.openCachedSourceFiles(files, bytes);
    defer cached.deinit();
    try t.expectEqual(.hit, cached.sourceCacheStatus());
    try t.expectEqualSlices(u8, bytes, try cached.sourceCacheBytes(a));
    const report = try cached.report(a);
    try t.expect(report.complete());
    try t.expectEqual(@as(u32, 2), report.charts[0].source.?.update);

    var altered = files;
    const replacement = try tc.s57Update(a, .{ .update = 1, .note = "South" }, .adds);
    try t.expectEqual(files.updates[0].bytes.?.len, replacement.len);
    altered.updates = &.{ .{ .name = "TS5TEST1.001", .number = 1, .bytes = replacement }, files.updates[1] };
    const newer = try Chart.openCachedSourceFiles(altered, bytes);
    defer newer.deinit();
    try t.expectEqual(.stale, newer.sourceCacheStatus());
    try t.expect(!std.mem.eql(u8, bytes, try newer.sourceCacheBytes(a)));
    altered = files;
    altered.base = try tc.s57Base(a, .{}, false);
    const alternate = try Chart.openCachedSourceFiles(altered, bytes);
    defer alternate.deinit();
    try t.expectEqual(.stale, alternate.sourceCacheStatus());

    // A previously valid cache cannot repair a gap, cancel a withdrawal,
    // or stand in for looking for an update.
    altered = files;
    altered.looked = false;
    try t.expectError(error.IncompleteUpdates, Chart.openCachedSourceFiles(altered, bytes));
    altered = files;
    altered.updates = files.updates[1..];
    try t.expectError(error.IncompleteUpdates, Chart.openCachedSourceFiles(altered, bytes));
    altered.updates = &.{ files.updates[0], .{ .number = 2, .bytes = try tc.s57Update(a, .{ .edition = "0", .update = 2 }, .none) } };
    try t.expectError(error.ChartCancelled, Chart.openCachedSourceFiles(altered, bytes));
}

test "a corrupt cache cannot change the chart and a restored view obeys live safety settings" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = tile57.source.Files{ .base = try tc.s57Base(a, .{}, true), .looked = true };
    const fresh = try Chart.openCachedSourceFiles(files, "");
    defer fresh.deinit();
    const bytes = try fresh.sourceCacheBytes(a);
    const broken = try a.dupe(u8, bytes);
    broken[broken.len / 2] ^= 0x40;
    for ([_][]const u8{ broken, bytes[0..1], bytes[0 .. bytes.len - 1], try std.mem.concat(a, u8, &.{ bytes, "x" }) }) |bad| {
        const recovered = try Chart.openCachedSourceFiles(files, bad);
        defer recovered.deinit();
        try t.expectEqual(.invalid, recovered.sourceCacheStatus());
        try t.expectEqualSlices(u8, bytes, try recovered.sourceCacheBytes(a));
    }
    const hit = try Chart.openCachedSourceFiles(files, bytes);
    defer hit.deinit();
    try t.expectEqual(.hit, hit.sourceCacheStatus());
    for ([_]f64{ 10, 30, 10 }) |contour| {
        const s = Settings{ .safety_contour = contour };
        const lhs = try fresh.sourceView(&s);
        const rhs = try hit.sourceView(&s);
        try t.expectEqual(lhs.streams.len, rhs.streams.len);
        try t.expect(lhs.streams.len > 1 and lhs.streams[1] != null);
        try t.expect(has(rhs.streams[1], if (contour == 10) "ColorFill:DEPMD" else "ColorFill:DEPMS"));
        for (lhs.streams, rhs.streams) |l, r| {
            try t.expect((l == null) == (r == null));
            if (l) |text| try t.expectEqualStrings(text, r.?);
        }
        const f = try fresh.renderView(-76.45, 38.95, 14, 224, 160, .day, &s, .png, null);
        defer tile57.freeBytes(f);
        const h = try hit.renderView(-76.45, 38.95, 14, 224, 160, .day, &s, .png, null);
        defer tile57.freeBytes(h);
        try t.expectEqualSlices(u8, f, h);
    }
    try t.expectEqualSlices(u8, bytes, try hit.sourceCacheBytes(a));
}

fn expectRetained(frame: *const tile57.render.damage.Frame, ppm: []const u8, rect: tile57.render.damage.Rect) !void {
    const patch = try frame.paintRect(t.allocator, rect);
    defer patch.deinit(t.allocator);
    const rgb = ppm[ppm.len - @as(usize, frame.w) * frame.h * 3 ..];
    for (0..rect.h) |y| {
        var from = ((y + rect.y) * frame.w + rect.x) * 3;
        var dst = y * rect.w * 4;
        for (0..rect.w) |_| {
            if (!std.mem.eql(u8, rgb[from..][0..3], patch.pixels[dst..][0..3]) or patch.pixels[dst + 3] != 255)
                return error.DifferentPixel;
            from += 3;
            dst += 4;
        }
    }
}

test "a retained source view paints patches after a change of safety depth and close" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = tile57.source.Files{ .base = try tc.s57Base(a, .{}, true), .looked = true };
    const settings = Settings{ .safety_contour = 10 };
    const ppm, var frame = blk: {
        const chart = try Chart.openSourceFiles(files);
        defer chart.deinit();
        const rgb = try chart.renderView(-76.45, 38.95, 14, 224, 160, .day, &settings, .ppm, null);
        errdefer tile57.freeBytes(rgb);
        var saved = try chart.retainView(t.allocator, -76.45, 38.95, 14, 224, 160, .day, &settings);
        errdefer saved.deinit();
        try chart.prepareView(&.{ .safety_contour = 30 });
        break :blk .{ rgb, saved };
    };
    defer tile57.freeBytes(ppm);
    defer frame.deinit();
    try t.expect(frame.count() != 0);
    try expectRetained(&frame, ppm, frame.fullRect());
    try expectRetained(&frame, ppm, .{ .x = 111, .y = 65, .w = 53, .h = 32 });
    try expectRetained(&frame, ppm, .{ .x = 218, .y = 0, .w = 6, .h = 160 });
}

fn rectangleCell(a: std.mem.Allocator, name: []const u8, west: f64, scale: i32, shallow: bool) !*Chart {
    const s57 = tile57.formats.s57;
    var b = try s57.write.Builder.init(a, .{ .dsnm = name, .edtn = "1", .updn = "0", .isdt = "20261221", .params = .{ .cscl = scale } });
    defer b.deinit();
    const ring = [_]s57.write.Point{
        .{ .lon = west, .lat = 38.9 },       .{ .lon = west + 0.1, .lat = 38.9 },
        .{ .lon = west + 0.1, .lat = 39.0 }, .{ .lon = west, .lat = 39.0 },
        .{ .lon = west, .lat = 38.9 },
    };
    _ = try b.area(try b.objectCode("M_COVR"), &.{&ring}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&ring}, &.{
        .{ .code = s57.ATTR_DRVAL1, .value = if (shallow) "0" else "20" },
        .{ .code = s57.ATTR_DRVAL2, .value = if (shallow) "5" else "30" },
    });
    return Chart.openSourceFiles(.{ .base = try b.write(a, null), .looked = true });
}

test "a live quilt follows real coverage across the seam in either input order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const broad = try rectangleCell(a, "TS5WIDE1.000", -76.5, 45000, false);
    defer broad.deinit();
    const fine = try rectangleCell(a, "TS5FINE1.000", -76.45, 12000, true);
    defer fine.deinit();
    const distant = try rectangleCell(a, "TS5FAR01.000", 39, 5000, true);
    defer distant.deinit();
    const s = Settings{ .safety_contour = 10 };
    const t57 = tile57.retainSources;
    try t.expectError(error.DuplicateSource, t57(a, &.{ broad, broad }, -76.45, 38.95, 14, 224, 160, .day, &s));
    var u = try t57(t.allocator, &.{ broad, fine, distant }, -76.45, 38.95, 14, 224, 160, .day, &s);
    defer u.deinit();
    var v = try t57(t.allocator, &.{ distant, fine, broad }, -76.45, 38.95, 14, 224, 160, .day, &s);
    defer v.deinit();
    const uv = try u.paintRect(a, u.fullRect());
    const vu = try v.paintRect(a, v.fullRect());
    try t.expectEqualSlices(u8, uv.pixels, vu.pixels);
    const split = try u.paintRect(a, .{ .x = 105, .y = 50, .w = 14, .h = 60 });
    for (0..60) |y| try t.expectEqualSlices(u8, uv.pixels[((y + 50) * 224 + 105) * 4 ..][0..56], split.pixels[y * 56 ..][0..56]);
    const left = try broad.renderView(-76.45, 38.95, 14, 224, 160, .day, &s, .ppm, null);
    defer tile57.freeBytes(left);
    const right = try fine.renderView(-76.45, 38.95, 14, 224, 160, .day, &s, .ppm, null);
    defer tile57.freeBytes(right);
    try expectRetained(&u, left, .{ .x = 10, .y = 62, .w = 50, .h = 30 });
    try expectRetained(&u, right, .{ .x = 154, .y = 62, .w = 50, .h = 30 });
    try t.expect(!std.mem.eql(u8, uv.pixels[4 * 30 ..][0..4], uv.pixels[4 * 198 ..][0..4]));
}
