//! Public API checks for a source view. The charts here are small enough
//! that each expected feature and each missing update can be named.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT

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
    const initial = try chart.sourceView(&four_shades);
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

/// Four shades of water, and a safety contour below the water of the chart of the tests.
const four_shades = Settings{ .safety_contour = 10, .four_shade_water = true };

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
    const first = try picture(chart, &four_shades);
    defer tile57.freeBytes(first);
    try t.expect(first.len > 32 and std.mem.startsWith(u8, first, "\x89PNG\r\n\x1a\n"));
    const view = try chart.sourceView(&four_shades);
    try t.expect(has(view.streams[1], "ColorFill:DEPMD"));
    try t.expectError(error.InvalidView, picture(chart, &.{ .safety_contour = std.math.nan(f64) }));
    try t.expectError(error.InvalidView, chart.sourceView(&.{ .preferred_language = "eng\x00fra" }));
    const same = try chart.sourceView(&.{ .safety_contour = 10, .four_shade_water = true, .shallow_pattern = true });
    try t.expectEqual(view.streams.ptr, same.streams.ptr);
    const changed = try picture(chart, &.{ .safety_contour = 30, .four_shade_water = true });
    defer tile57.freeBytes(changed);
    try t.expect(!std.mem.eql(u8, first, changed));
    const again = try picture(chart, &four_shades);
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
    try t.expectEqual(chart.backend.cell.cell.span, cached.backend.cell.cell.span);
    try t.expectEqual(chart.backend.cell.cell.span_lat, cached.backend.cell.cell.span_lat);
    try t.expect(cached.backend.cell.cell.span_lat[1] > cached.backend.cell.cell.span_lat[0]);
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
        const s = Settings{ .safety_contour = contour, .four_shade_water = true };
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

test "a tap on a chart in feet finds the same in its saved copy" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "US5FEET1.000", .agen = 550, .params = .{ .cscl = 12000 } });
    defer b.deinit();
    const drval1 = try b.attributeCode("DRVAL1");
    const drval2 = try b.attributeCode("DRVAL2");
    const all = [_]tile57.enc.Point{ .{ .lon = 10, .lat = 50 }, .{ .lon = 10.02, .lat = 50 }, .{ .lon = 10.02, .lat = 50.02 }, .{ .lon = 10, .lat = 50.02 }, .{ .lon = 10, .lat = 50 } };
    _ = try b.area(try b.objectCode("M_COVR"), &.{&all}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&all}, &.{ .{ .code = drval1, .value = "3.6" }, .{ .code = drval2, .value = "5.4" } });
    _ = try b.line(try b.objectCode("DEPCNT"), &.{ .{ .lon = 10.002, .lat = 50.015 }, .{ .lon = 10.008, .lat = 50.015 } }, &.{.{ .code = try b.attributeCode("VALDCO"), .value = "1.8" }});
    const files = tile57.source.Files{ .name = "US5FEET1.000", .base = try b.write(a, null), .looked = true };

    const fresh = try Chart.openCachedSourceFiles(files, "");
    defer fresh.deinit();
    const bytes = try fresh.sourceCacheBytes(a);
    const saved = try Chart.openCachedSourceFiles(files, bytes);
    defer saved.deinit();
    try t.expectEqual(.hit, saved.sourceCacheStatus());
    // A copy of the copy is the same too.
    try t.expectEqualSlices(u8, bytes, try saved.sourceCacheBytes(a));

    const Tap = struct {
        a: std.mem.Allocator,
        depths: []const u8 = "",
        fn hit(ctx: ?*anyopaque, cls: [*]const u8, cls_len: usize, s57: [*]const u8, s57_len: usize, _: [*]const u8, _: usize) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            if (std.mem.eql(u8, cls[0..cls_len], "DEPARE")) self.depths = self.a.dupe(u8, s57[0..s57_len]) catch "";
        }
    };
    for ([_]*Chart{ fresh, saved }) |chart| {
        var tap: Tap = .{ .a = a };
        const callback = tile57.render.query.QueryCb{ .ctx = &tap, .feature = &Tap.hit };
        try chart.queryPoint(10.01, 50.005, 14, null, &callback);
        try t.expectEqualStrings("{\"DRVAL1\":\"3.6\",\"DRVAL1_FT\":\"12\",\"DRVAL2\":\"5.4\",\"DRVAL2_FT\":\"18\"}", tap.depths);
        for (chart.backend.cell.cell.features) |f| if (f.attr(drval1)) |v| try t.expectEqualStrings("3.6576", v);
    }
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
    return Chart.openSourceFiles(.{ .base = try rectangleData(a, name, west, scale, shallow), .looked = true });
}

fn rectangleData(a: std.mem.Allocator, name: []const u8, west: f64, scale: i32, shallow: bool) ![]const u8 {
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
    return b.write(a, null);
}

test "source and archive give the same chart the overlap at each zoom" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.Io.Threaded.global_single_threaded.io();
    var folder = t.tmpDir(.{});
    defer folder.cleanup();
    // Two rectangles with different depths and the Washington scale
    // pair. The finer one starts halfway across the broad one.
    const names = [_][]const u8{ "TS5WIDE1.000", "TS5FINE1.000" };
    var live: [2]*Chart = undefined;
    var baked: [2]*Chart = undefined;
    var archives: [2]tile57.compose.ChartArchive = undefined;
    var opened: usize = 0;
    defer for (0..opened) |i| {
        baked[i].deinit();
        live[i].deinit();
    };
    for (names, [_]i32{ 180_000, 45_000 }, 0..) |name, scale, i| {
        const data = try rectangleData(a, name, if (i == 0) -76.5 else -76.45, scale, i == 1);
        try tc.write(io, folder.dir, &.{.{ .name = name, .data = data }});
        const path = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &folder.sub_path, name });
        live[i] = try Chart.openSource(io, path);
        errdefer live[i].deinit();
        const bytes = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
        defer tile57.freeBytes(bytes);
        baked[i] = try Chart.openBytes(bytes, .pmtiles, null);
        errdefer baked[i].deinit();
        archives[i] = .{
            .reader = baked[i].pmtilesReader() orelse return error.NoReader,
            .cov = baked[i].decodedCoverage() orelse return error.NoCoverage,
        };
        opened += 1;
    }
    const source = (try tile57.compose.ComposeSource.open(t.allocator, &archives, null)) orelse return error.NoChart;
    defer source.deinit();
    const s = Settings{ .safety_contour = 10 };
    const w = 96;
    const h = 64;
    // The smallest scale of the fine chart is 1:90,000. Until then it fills only the
    // uncovered strip.
    const begins = tile57.band.displayZoom(90_000, 38.95);
    for ([_]f64{ 9.5, 11.4253212, begins - 0.001, begins + 0.001, 13, 14 }) |z| {
        for ([_]f64{ -76.475, -76.425, -76.375 }, 0..) |lon, strip| {
            const owner: usize = if (strip == 2 or (strip == 1 and z >= begins)) 1 else 0;
            errdefer std.debug.print("zoom {d}, strip {d}, expected chart {d}\n", .{ z, strip, owner });
            {
                // Check the depth in the middle of each strip. A chart
                // alone has no overscale pattern, and beside a finer
                // chart it has one, so this comparison leaves it out.
                const plain = Settings{ .safety_contour = 10, .show_overscale = false };
                const want = try live[owner].renderView(lon, 38.95, z, w, h, .day, &plain, .ppm, null);
                defer tile57.freeBytes(want);
                const got = try tile57.compose.renderView(source, lon, 38.95, z, w, h, .day, &plain, .ppm, null);
                defer tile57.freeBytes(got);
                const offset = (w * h - (h / 2 * w + w / 2)) * 3;
                try t.expectEqualSlices(u8, want[want.len - offset ..][0..3], got[got.len - offset ..][0..3]);
            }
            // Then compare all pixels, with the partial coverage across
            // the seam. The pattern belongs to a display with charts of
            // two scales. A tile of the archive cannot know the display,
            // so in the west strip it has a pattern that must not show.
            const marked = Settings{ .safety_contour = 10, .show_overscale = strip == 1 };
            const reference = try tile57.compose.renderView(source, lon, 38.95, z, w, h, .day, &marked, .ppm, null);
            defer tile57.freeBytes(reference);
            for ([_][2]*Chart{ live, .{ live[1], live[0] } }) |charts| {
                var frame = try tile57.retainSources(t.allocator, &charts, lon, 38.95, z, w, h, .day, &s);
                defer frame.deinit();
                try expectRetained(&frame, reference, frame.fullRect());
            }
        }
    }
    // Both charts are on this display, and its first tile has only the
    // broad one. The pattern is on all ground of the broad chart, up to
    // the seam, and on no ground of the finer chart.
    const across = try tile57.compose.renderView(source, -76.45, 38.95, 13, 1280, h, .day, &s, .ppm, null);
    defer tile57.freeBytes(across);
    const plain = try tile57.compose.renderView(source, -76.45, 38.95, 13, 1280, h, .day, &.{ .safety_contour = 10, .show_overscale = false }, .ppm, null);
    defer tile57.freeBytes(plain);
    try t.expect(!std.mem.eql(u8, across, plain));
    for ([_][2]*Chart{ live, .{ live[1], live[0] } }) |charts| {
        var frame = try tile57.retainSources(t.allocator, &charts, -76.45, 38.95, 13, 1280, h, .day, &s);
        defer frame.deinit();
        try expectRetained(&frame, across, frame.fullRect());
    }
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
    // The wide chart is more than two times too large here. Beside the fine one it has the
    // overscale pattern, and alone it has none.
    const s = Settings{ .safety_contour = 10, .show_overscale = false };
    const t57 = tile57.retainSources;
    try t.expectError(error.DuplicateSource, t57(a, &.{ broad, broad }, -76.45, 38.95, 15, 224, 160, .day, &s));
    var u = try t57(t.allocator, &.{ broad, fine, distant }, -76.45, 38.95, 15, 224, 160, .day, &s);
    defer u.deinit();
    var v = try t57(t.allocator, &.{ distant, fine, broad }, -76.45, 38.95, 15, 224, 160, .day, &s);
    defer v.deinit();
    const uv = try u.paintRect(a, u.fullRect());
    const vu = try v.paintRect(a, v.fullRect());
    try t.expectEqualSlices(u8, uv.pixels, vu.pixels);
    const split = try u.paintRect(a, .{ .x = 105, .y = 50, .w = 14, .h = 60 });
    for (0..60) |y| try t.expectEqualSlices(u8, uv.pixels[((y + 50) * 224 + 105) * 4 ..][0..56], split.pixels[y * 56 ..][0..56]);
    const left = try broad.renderView(-76.45, 38.95, 15, 224, 160, .day, &s, .ppm, null);
    defer tile57.freeBytes(left);
    const right = try fine.renderView(-76.45, 38.95, 15, 224, 160, .day, &s, .ppm, null);
    defer tile57.freeBytes(right);
    try expectRetained(&u, left, .{ .x = 10, .y = 62, .w = 50, .h = 30 });
    try expectRetained(&u, right, .{ .x = 154, .y = 62, .w = 50, .h = 30 });
    try t.expect(!std.mem.eql(u8, uv.pixels[4 * 30 ..][0..4], uv.pixels[4 * 198 ..][0..4]));
}

test "a pick without display filters keeps the prepared safety settings" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const bytes = try tc.s101Dangers(arena.allocator(), &.{.{ .class = .wreck, .water_level = "3", .category = "2" }});
    const chart = try Chart.openSourceFiles(.{ .base = bytes, .looked = true });
    defer chart.deinit();
    const s = Settings{ .safety_contour = 17, .safety_depth = 14 };
    const first = try chart.sourceView(&s);
    const streams = @intFromPtr(first.streams.ptr);
    const at = tc.obstruction(1);
    const Hook = struct {
        fn hit(_: ?*anyopaque, _: [*]const u8, _: usize, _: [*]const u8, _: usize, _: [*]const u8, _: usize) callconv(.c) void {}
    };
    const callback = tile57.render.query.QueryCb{ .ctx = null, .feature = &Hook.hit };
    try chart.queryPoint(at.lon, at.lat, 14, null, &callback);
    try t.expectEqual(streams, @intFromPtr(chart.backend.cell.portrayal.?.ptr));
    try chart.queryPoint(at.lon, at.lat, 14, &.{ .safety_contour = 7 }, &callback);
    try t.expect(streams != @intFromPtr(chart.backend.cell.portrayal.?.ptr));
}

/// A chart with a buoy whose scale minimum is larger than the first zoom of its band, and
/// with three areas that have signs: a wreck in shoal water, an anchorage with a name, and
/// a caution area.
fn markedData(a: std.mem.Allocator, name: []const u8, scale: i32) ![]const u8 {
    const s57 = tile57.formats.s57;
    const P = s57.write.Point;
    var b = try s57.write.Builder.init(a, .{ .dsnm = name, .edtn = "1", .updn = "0", .isdt = "20261221", .params = .{ .cscl = scale } });
    defer b.deinit();
    const box = struct {
        fn box(w: f64, s: f64, e: f64, n: f64) [5]P {
            return .{ .{ .lon = w, .lat = s }, .{ .lon = e, .lat = s }, .{ .lon = e, .lat = n }, .{ .lon = w, .lat = n }, .{ .lon = w, .lat = s } };
        }
    }.box;
    const ground = box(-76.5, 38.9, -76.4, 39.0);
    _ = try b.area(try b.objectCode("M_COVR"), &.{&ground}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&ground}, &.{
        .{ .code = s57.ATTR_DRVAL1, .value = "20" },
        .{ .code = s57.ATTR_DRVAL2, .value = "30" },
    });
    _ = try b.area(try b.objectCode("OBSTRN"), &.{&box(-76.49, 38.955, -76.41, 38.995)}, &.{
        .{ .code = s57.ATTR_VALSOU, .value = "3" },
        .{ .code = try b.attributeCode("WATLEV"), .value = "3" },
    });
    _ = try b.area(try b.objectCode("ACHARE"), &.{&box(-76.49, 38.91, -76.455, 38.95)}, &.{
        .{ .code = try b.attributeCode("OBJNAM"), .value = "North Anchorage" },
    });
    _ = try b.area(try b.objectCode("CTNARE"), &.{&box(-76.445, 38.91, -76.41, 38.95)}, &.{});
    _ = try b.point(try b.objectCode("BOYLAT"), .{ .lon = -76.45, .lat = 38.953 }, &.{
        .{ .code = try b.attributeCode("BOYSHP"), .value = "2" },
        .{ .code = try b.attributeCode("CATLAM"), .value = "1" },
        .{ .code = try b.attributeCode("COLOUR"), .value = "3" },
        .{ .code = try b.attributeCode("SCAMIN"), .value = "4000" },
    });
    return b.write(a, null);
}

/// A tile of the archive rounds the start of a border with signs in it, so that border can
/// lie a part of a pixel beside the one of the live view. Plain borders do not differ.
const plain_lines = Settings{ .safety_contour = 10, .boundary_style = .plain };

/// A chart from its source, and the same chart from its archive.
const Pair = struct {
    live: *Chart,
    baked: *Chart,

    fn open(a: std.mem.Allocator, folder: *std.testing.TmpDir, name: []const u8, data: []const u8) !Pair {
        const io = std.Io.Threaded.global_single_threaded.io();
        try tc.write(io, folder.dir, &.{.{ .name = name, .data = data }});
        const path = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &folder.sub_path, name });
        const live = try Chart.openSource(io, path);
        errdefer live.deinit();
        const bytes = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
        defer tile57.freeBytes(bytes);
        return .{ .live = live, .baked = try Chart.openBytes(bytes, .pmtiles, null) };
    }

    fn deinit(p: Pair) void {
        p.live.deinit();
        p.baked.deinit();
    }

    fn expectSame(p: Pair, lon: f64, lat: f64, zoom: f64) !void {
        return p.expectSameWith(plain_lines, lon, lat, zoom);
    }

    fn expectSameWith(p: Pair, s: Settings, lon: f64, lat: f64, zoom: f64) !void {
        errdefer std.debug.print("view {d},{d} at zoom {d}\n", .{ lon, lat, zoom });
        const want = try p.baked.renderView(lon, lat, zoom, 420, 300, .day, &s, .ppm, null);
        defer tile57.freeBytes(want);
        const got = try p.live.renderView(lon, lat, zoom, 420, 300, .day, &s, .ppm, null);
        defer tile57.freeBytes(got);
        try t.expectEqual(want.len, got.len);
        var different: usize = 0;
        for (want, got) |x, y| different += @intFromBool(x != y);
        try t.expectEqual(@as(usize, 0), different);
    }
};

test "a live chart keeps its marks below its scale, as its archive does" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var folder = t.tmpDir(.{});
    defer folder.cleanup();
    const p = try Pair.open(arena.allocator(), &folder, "TS5TEST1.000", try markedData(arena.allocator(), "TS5TEST1.000", 12_000));
    defer p.deinit();
    for ([_]f64{ 5, 9, 13, 13.7, 14.4 }) |zoom| try p.expectSame(-76.45, 38.953, zoom);
}

/// Two buoys in one place with one display priority. The first in the file has a SCAMIN,
/// and a tile has it after the other one.
fn twoSignsData(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    const s57 = tile57.formats.s57;
    var b = try s57.write.Builder.init(a, .{ .dsnm = name, .edtn = "1", .updn = "0", .isdt = "20261221", .params = .{ .cscl = 12_000 } });
    defer b.deinit();
    const P = s57.write.Point;
    const ground = [_]P{ .{ .lon = -76.5, .lat = 38.9 }, .{ .lon = -76.4, .lat = 38.9 }, .{ .lon = -76.4, .lat = 39.0 }, .{ .lon = -76.5, .lat = 39.0 }, .{ .lon = -76.5, .lat = 38.9 } };
    _ = try b.area(try b.objectCode("M_COVR"), &.{&ground}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&ground}, &.{
        .{ .code = s57.ATTR_DRVAL1, .value = "20" },
        .{ .code = s57.ATTR_DRVAL2, .value = "30" },
    });
    for ([_][3][]const u8{ .{ "3", "1", "90000" }, .{ "4", "2", "" } }, 0..) |v, i| {
        const at = P{ .lon = -76.45 + 0.0001 * @as(f64, @floatFromInt(i)), .lat = 38.953 };
        const list = [_]s57.write.Attr{
            .{ .code = try b.attributeCode("BOYSHP"), .value = "2" },
            .{ .code = try b.attributeCode("COLOUR"), .value = v[0] },
            .{ .code = try b.attributeCode("CATLAM"), .value = v[1] },
            .{ .code = try b.attributeCode("SCAMIN"), .value = v[2] },
        };
        _ = try b.point(try b.objectCode("BOYLAT"), at, list[0..if (v[2].len > 0) 4 else 3]);
    }
    return b.write(a, null);
}

/// Two soundings in nearly one place: 2.5 m and 16.7 m, the one at `limited` with a SCAMIN.
fn twoSoundingsData(a: std.mem.Allocator, name: []const u8, limited: usize) ![]const u8 {
    const s57 = tile57.formats.s57;
    var b = try s57.write.Builder.init(a, .{ .dsnm = name, .edtn = "1", .updn = "0", .isdt = "20261221", .params = .{ .cscl = 12_000 } });
    defer b.deinit();
    const P = s57.write.Point;
    const ground = [_]P{ .{ .lon = -76.5, .lat = 38.9 }, .{ .lon = -76.4, .lat = 38.9 }, .{ .lon = -76.4, .lat = 39.0 }, .{ .lon = -76.5, .lat = 39.0 }, .{ .lon = -76.5, .lat = 38.9 } };
    _ = try b.area(try b.objectCode("M_COVR"), &.{&ground}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&ground}, &.{
        .{ .code = s57.ATTR_DRVAL1, .value = "2" },
        .{ .code = s57.ATTR_DRVAL2, .value = "30" },
    });
    for ([_]f64{ 2.5, 16.7 }, 0..) |depth, i| {
        const at = [3]f64{ -76.45 + 0.0001 * @as(f64, @floatFromInt(i)), 38.953, depth };
        const list = [_]s57.write.Attr{.{ .code = try b.attributeCode("SCAMIN"), .value = "90000" }};
        _ = try b.soundings(&.{at}, list[0..if (i == limited) 1 else 0]);
    }
    return b.write(a, null);
}

test "two soundings in one place keep the order of the file, in a live chart and in its archive" {
    // Soundings are in the display category Other.
    var s = plain_lines;
    s.display_other = true;
    for ([_]usize{ 0, 1 }) |limited| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var folder = t.tmpDir(.{});
        defer folder.cleanup();
        const p = try Pair.open(arena.allocator(), &folder, "TS5TEST1.000", try twoSoundingsData(arena.allocator(), "TS5TEST1.000", limited));
        defer p.deinit();
        for ([_]f64{ 13.7, 15 }) |zoom| {
            try p.expectSameWith(s, -76.45, 38.953, zoom);
            // The numbers are there: without Other, the picture is another one.
            const full = try p.live.renderView(-76.45, 38.953, zoom, 420, 300, .day, &s, .ppm, null);
            defer tile57.freeBytes(full);
            const bare = try p.live.renderView(-76.45, 38.953, zoom, 420, 300, .day, &plain_lines, .ppm, null);
            defer tile57.freeBytes(bare);
            try t.expect(!std.mem.eql(u8, full, bare));
        }
    }
}

test "of two signs in one place, a live chart has the same one on top as its archive" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var folder = t.tmpDir(.{});
    defer folder.cleanup();
    const p = try Pair.open(arena.allocator(), &folder, "TS5TEST1.000", try twoSignsData(arena.allocator(), "TS5TEST1.000"));
    defer p.deinit();
    for ([_]f64{ 13.7, 15 }) |zoom| try p.expectSame(-76.45, 38.953, zoom);
}

test "a live view that cuts an area shows its sign, as the archive does" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var folder = t.tmpDir(.{});
    defer folder.cleanup();
    const p = try Pair.open(arena.allocator(), &folder, "TS5TEST1.000", try markedData(arena.allocator(), "TS5TEST1.000", 12_000));
    defer p.deinit();
    // One corner of the dangerous area, of the anchorage, and of the caution area.
    for ([_][2]f64{ .{ -76.485, 38.99 }, .{ -76.485, 38.915 }, .{ -76.415, 38.915 } }) |at| {
        for ([_]f64{ 14, 15.5 }) |zoom| try p.expectSame(at[0], at[1], zoom);
    }
}

test "an area with two signs beside its middle has both on its covered ground" {
    const s57 = tile57.formats.s57;
    const P = s57.write.Point;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var folder = t.tmpDir(.{});
    defer folder.cleanup();
    var b = try s57.write.Builder.init(a, .{ .dsnm = "TS5TEST1.000", .edtn = "1", .updn = "0", .isdt = "20261221", .params = .{ .cscl = 12_000 } });
    defer b.deinit();
    const box = struct {
        fn box(w: f64, s: f64, e: f64, n: f64) [5]P {
            return .{ .{ .lon = w, .lat = s }, .{ .lon = e, .lat = s }, .{ .lon = e, .lat = n }, .{ .lon = w, .lat = n }, .{ .lon = w, .lat = s } };
        }
    }.box;
    const ground = box(-76.5, 38.9, -76.4, 39.0);
    _ = try b.area(try b.objectCode("M_COVR"), &.{&ground}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&ground}, &.{
        .{ .code = s57.ATTR_DRVAL1, .value = "20" },
        .{ .code = s57.ATTR_DRVAL2, .value = "30" },
    });
    // No anchoring, with a note. Its east end goes past the coverage.
    _ = try b.area(try b.objectCode("RESARE"), &.{&box(-76.405, 38.948, -76.396, 38.952)}, &.{
        .{ .code = try b.attributeCode("RESTRN"), .value = "1" },
        .{ .code = try b.attributeCode("INFORM"), .value = "Ask the harbour office" },
    });
    const data = try b.write(a, null);
    const p = try Pair.open(a, &folder, "TS5TEST1.000", data);
    defer p.deinit();
    const bytes = try Chart.openBytes(data, .auto, null);
    defer bytes.deinit();
    // The scale at which each sign fits is another one, so it shows on some of these.
    for ([_]f64{ 13, 14, 14.5, 15, 15.5, 16, 14.5 }) |zoom| {
        try p.expectSame(-76.401, 38.95, zoom);
        try (Pair{ .live = bytes, .baked = p.baked }).expectSame(-76.401, 38.95, zoom);
    }
}

test "an area with a finer chart over its middle has its sign in the part that is seen" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var folder = t.tmpDir(.{});
    defer folder.cleanup();
    const broad = try Pair.open(a, &folder, "TS5WIDE1.000", try markedData(a, "TS5WIDE1.000", 45_000));
    defer broad.deinit();
    // It begins just west of the middle of the dangerous area.
    const fine = try Pair.open(a, &folder, "TS5FINE1.000", try rectangleData(a, "TS5FINE1.000", -76.452, 12_000, false));
    defer fine.deinit();
    var archives: [2]tile57.compose.ChartArchive = undefined;
    for ([_]Pair{ broad, fine }, &archives) |p, *x| x.* = .{
        .reader = p.baked.pmtilesReader() orelse return error.NoReader,
        .cov = p.baked.decodedCoverage() orelse return error.NoCoverage,
    };
    const source = (try tile57.compose.ComposeSource.open(t.allocator, &archives, null)) orelse return error.NoChart;
    defer source.deinit();
    // The pattern of the archive has its own test above.
    var s = plain_lines;
    s.show_overscale = false;
    // The first view has the old place of the sign, under the finer chart, and the
    // new one. The second has neither, only a corner of the area.
    for ([_][3]f64{ .{ -76.462, 38.975, 14.2 }, .{ -76.485, 38.99, 14.8 } }) |v| {
        errdefer std.debug.print("view {d},{d} at zoom {d}\n", .{ v[0], v[1], v[2] });
        const want = try tile57.compose.renderView(source, v[0], v[1], v[2], 420, 300, .day, &s, .ppm, null);
        defer tile57.freeBytes(want);
        for ([_][2]*Chart{ .{ broad.live, fine.live }, .{ fine.live, broad.live } }) |charts| {
            var frame = try tile57.retainSources(t.allocator, &charts, v[0], v[1], v[2], 420, 300, .day, &s);
            defer frame.deinit();
            try expectRetained(&frame, want, frame.fullRect());
        }
    }
}

/// A chart with a directional light of 25 miles in its south-east corner, or in its
/// north-east corner south of the equator.
fn beamData(a: std.mem.Allocator, lat: f64) ![]const u8 {
    const s57 = tile57.formats.s57;
    var b = try s57.write.Builder.init(a, .{ .dsnm = "TS5BEAM1.000", .edtn = "1", .updn = "0", .isdt = "20261221", .params = .{ .cscl = 5_000 } });
    defer b.deinit();
    const at = s57.write.Point{ .lon = -1.215711, .lat = lat };
    const far = lat + std.math.copysign(@as(f64, 0.01), lat);
    const ring = [_]s57.write.Point{
        .{ .lon = -1.235711, .lat = @min(lat, far) }, .{ .lon = at.lon, .lat = @min(lat, far) },
        .{ .lon = at.lon, .lat = @max(lat, far) },    .{ .lon = -1.235711, .lat = @max(lat, far) },
        .{ .lon = -1.235711, .lat = @min(lat, far) },
    };
    _ = try b.area(try b.objectCode("M_COVR"), &.{&ring}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.point(try b.objectCode("LIGHTS"), at, &.{
        .{ .code = try b.attributeCode("CATLIT"), .value = "1" },
        .{ .code = try b.attributeCode("COLOUR"), .value = "1" },
        // The leg goes the other way: just south of east, and just north of it.
        .{ .code = try b.attributeCode("ORIENT"), .value = if (lat > 0) "271" else "269" },
        .{ .code = try b.attributeCode("VALNMR"), .value = "25" },
    });
    return b.write(a, null);
}

test "the end of a long light leg shows with the chart of its light outside the view" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = Settings{ .show_full_sector_lines = true };
    // The leg ends 32 px inside the one tile of this view. The tile is nearer to the equator
    // than the light, and its own latitude gives a reach that is too short.
    const lon = 0.000295;
    for ([_]f64{ 70, -70 }) |lat| {
        errdefer std.debug.print("light at {d}\n", .{lat});
        const end = lat - std.math.copysign(@as(f64, 0.00727), lat);
        const box: [4]f64 = .{ -0.02, end - 0.01, 0.02, end + 0.01 };
        const deep = [2][]const u8{ "20", "30" };
        const sea = try Chart.openSourceFiles(.{ .base = try depthData(a, "TS5SEA01.000", 12_000, box, deep), .looked = true });
        defer sea.deinit();
        const other = try Chart.openSourceFiles(.{ .base = try depthData(a, "TS5SEA02.000", 45_000, box, deep), .looked = true });
        defer other.deinit();
        const beam = try Chart.openSourceFiles(.{ .base = try beamData(a, lat), .looked = true });
        defer beam.deinit();
        var none = try tile57.retainSources(t.allocator, &.{ sea, other }, lon, end, 18, 100, 80, .day, &s);
        defer none.deinit();
        const without = try none.paintRect(a, none.fullRect());
        // The first frame does not know the reach of the light yet. The second does.
        for ([_][3]*Chart{ .{ sea, other, beam }, .{ beam, sea, other } }) |charts| {
            var frame = try tile57.retainSources(t.allocator, &charts, lon, end, 18, 100, 80, .day, &s);
            defer frame.deinit();
            const with = try frame.paintRect(a, frame.fullRect());
            var last: usize = 0;
            for (0..100 * 80) |i| {
                if (!std.mem.eql(u8, with.pixels[i * 4 ..][0..4], without.pixels[i * 4 ..][0..4])) last = @max(last, i % 100);
            }
            // The view begins 5 px inside the tile. A gap of the dashes can cover the
            // last 6 px of the leg.
            errdefer std.debug.print("the last column is {d}\n", .{last});
            try t.expect(last >= 20 and last <= 28);
        }
    }
}

/// A chart with only its coverage and one depth area.
fn depthData(a: std.mem.Allocator, name: []const u8, scale: i32, box: [4]f64, depths: [2][]const u8) ![]const u8 {
    const s57 = tile57.formats.s57;
    var b = try s57.write.Builder.init(a, .{ .dsnm = name, .edtn = "1", .updn = "0", .isdt = "20261221", .params = .{ .cscl = scale } });
    defer b.deinit();
    const w, const s, const e, const n = box;
    const ring = [_]s57.write.Point{ .{ .lon = w, .lat = s }, .{ .lon = e, .lat = s }, .{ .lon = e, .lat = n }, .{ .lon = w, .lat = n }, .{ .lon = w, .lat = s } };
    _ = try b.area(try b.objectCode("M_COVR"), &.{&ring}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&ring}, &.{
        .{ .code = s57.ATTR_DRVAL1, .value = depths[0] },
        .{ .code = s57.ATTR_DRVAL2, .value = depths[1] },
    });
    return b.write(a, null);
}

// A deep number over a shoal is the worst fault of a chart. A wide chart far past its scale
// kept the ground until the band of the fine one began, and a chart with no scale lost it to
// each chart below.
test "a wide chart does not hide the shoal of a finer one" {
    const io = std.Io.Threaded.global_single_threaded.io();
    // The scale of the wide chart, that of the fine one, and the smallest one of the fine
    // chart, where it takes the ground.
    for ([_]struct { i32, i32, f64 }{
        .{ 80_000, 5_000, 8_000 },
        .{ 45_000, 5_000, 8_000 },
        .{ 700_000, 22_000, 45_000 },
        .{ 180_000, 0, 90_000 },
    }) |pair| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var folder = t.tmpDir(.{});
        defer folder.cleanup();
        try tc.write(io, folder.dir, &.{
            .{ .name = "TS5WIDE1.000", .data = try depthData(a, "TS5WIDE1.000", pair[0], .{ -76.6, 38.8, -76.3, 39.1 }, .{ "20", "30" }) },
            .{ .name = "TS5FINE1.000", .data = try depthData(a, "TS5FINE1.000", pair[1], .{ -76.46, 38.94, -76.44, 38.96 }, .{ "2", "5" }) },
        });
        const wide = try Chart.openSource(io, try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &folder.sub_path, "TS5WIDE1.000" }));
        defer wide.deinit();
        const fine = try Chart.openSource(io, try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &folder.sub_path, "TS5FINE1.000" }));
        defer fine.deinit();
        for ([_]f64{ 2, 1.001, 0.999, 0.5, 0.1 }) |k| {
            errdefer std.debug.print("1:{d} over 1:{d} at {d} times 1:{d}\n", .{ pair[0], pair[1], k, pair[2] });
            const zoom = tile57.band.displayZoom(pair[2] * k, 38.95);
            const shows = if (k > 1) wide else fine;
            for ([_][2]*Chart{ .{ wide, fine }, .{ fine, wide } }) |charts| {
                var frame = try tile57.retainSources(t.allocator, &charts, -76.45, 38.95, zoom, 32, 32, .day, &plain_lines);
                defer frame.deinit();
                var one = try tile57.retainSources(t.allocator, &.{shows}, -76.45, 38.95, zoom, 32, 32, .day, &plain_lines);
                defer one.deinit();
                const got = try frame.paintRect(a, frame.fullRect());
                const want = try one.paintRect(a, one.fullRect());
                const middle = (16 * 32 + 16) * 4;
                try t.expectEqualSlices(u8, want.pixels[middle..][0..4], got.pixels[middle..][0..4]);
            }
        }
    }
}

/// A chart of one rectangle of water, with a hole in the middle or not.
const Random = struct { box: [4]f64, hole: bool, scale: i32, depth: [2][]const u8, date: []const u8 };

fn randomChart(a: std.mem.Allocator, name: []const u8, c: Random) ![]const u8 {
    const s57 = tile57.formats.s57;
    var b = try s57.write.Builder.init(a, .{ .dsnm = name, .edtn = "1", .updn = "0", .isdt = c.date, .params = .{ .cscl = c.scale } });
    defer b.deinit();
    const w, const s, const e, const n = c.box;
    const dx = (e - w) / 4;
    const dy = (n - s) / 4;
    const outer = [_]s57.write.Point{ .{ .lon = w, .lat = s }, .{ .lon = e, .lat = s }, .{ .lon = e, .lat = n }, .{ .lon = w, .lat = n }, .{ .lon = w, .lat = s } };
    const inner = [_]s57.write.Point{ .{ .lon = w + dx, .lat = s + dy }, .{ .lon = w + dx, .lat = n - dy }, .{ .lon = e - dx, .lat = n - dy }, .{ .lon = e - dx, .lat = s + dy }, .{ .lon = w + dx, .lat = s + dy } };
    const rings: []const []const s57.write.Point = if (c.hole) &.{ &outer, &inner } else &.{&outer};
    _ = try b.area(try b.objectCode("M_COVR"), rings, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), rings, &.{ .{ .code = s57.ATTR_DRVAL1, .value = c.depth[0] }, .{ .code = s57.ATTR_DRVAL2, .value = c.depth[1] } });
    return b.write(a, null);
}

// Two to five charts of any scales, dates, and holes lie over each other at random. The
// view from the sources shows the same chart at each place as the one from the archives.
// A picture from archives paints the border of a tile over the next one, so a wide chart can
// lie up to 8 px over the edge of a finer one. This is at most 7 % of the picture.
test "a live source waits for geometry without delaying cache export" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try rectangleData(a, "TS5RANK1.000", -76.5, 180_000, false);
    const plain = try Chart.openSourceFiles(.{ .base = data, .looked = true });
    defer plain.deinit();
    const source = plain.backend.cell.live.?;
    try t.expect(source.ranks_pending);
    try t.expectEqual(@as(usize, 0), source.ranks.count());
    try t.expectError(error.Unsupported, plain.sourceCacheBytes(a));
    const settings = Settings{};
    try plain.prepareView(&settings);
    try t.expect(!source.ranks_pending);
    try t.expect(source.ranks.count() > 0);
    try t.expectEqual(source.ranks.points.ptr, source.geometry.ranks.points.ptr);
    const first = source.ranks.points.ptr;
    try plain.prepareView(&.{ .safety_contour = 20 });
    try t.expectEqual(first, source.ranks.points.ptr);
    const cacheable = try Chart.openCachedSourceFiles(.{ .base = data, .looked = true }, &.{});
    defer cacheable.deinit();
    try t.expect(!cacheable.backend.cell.live.?.ranks_pending);
    const bytes = try cacheable.sourceCacheBytes(a);
    const hit = try Chart.openCachedSourceFiles(.{ .base = data, .looked = true }, bytes);
    defer hit.deinit();
    try t.expectEqual(.hit, hit.sourceCacheStatus());
    try t.expect(!hit.backend.cell.live.?.ranks_pending);
    try t.expectEqual(source.ranks.count(), hit.backend.cell.live.?.ranks.count());
}

test "random charts give the ground to the same one, from sources and from archives" {
    const io = std.Io.Threaded.global_single_threaded.io();
    const w = 160;
    const h = 120;
    const settings = Settings{ .safety_contour = 10, .show_overscale = false };
    const depths = [_][2][]const u8{ .{ "0", "2" }, .{ "2", "5" }, .{ "5", "10" }, .{ "20", "30" }, .{ "-2", "0" } };
    const near = [_]i32{ 5_000, 12_000, 12_000, 22_000, 45_000, 45_000, 80_000, 180_000, 350_000 };
    const far = [_]i32{ 12_000, 45_000, 180_000, 1_000_000, 3_000_000 };
    var shown: usize = 0;
    for ([_][]const i32{ &near, &far }) |scales| for (0..20) |seed| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var prng = std.Random.DefaultPrng.init(seed);
        const r = prng.random();
        const n = r.intRangeAtMost(usize, 2, 5);
        var live: [5]*Chart = undefined;
        var baked: [5]*Chart = undefined;
        var archives: [5]tile57.compose.ChartArchive = undefined;
        var opened: usize = 0;
        defer for (0..opened) |i| {
            live[i].deinit();
            baked[i].deinit();
        };
        var folder = t.tmpDir(.{});
        defer folder.cleanup();
        for (0..n) |i| {
            const west = -76.5 + 0.01 * @as(f64, @floatFromInt(r.uintLessThan(u8, 10)));
            const south = 38.9 + 0.01 * @as(f64, @floatFromInt(r.uintLessThan(u8, 10)));
            const wide = 0.03 + 0.01 * @as(f64, @floatFromInt(r.uintLessThan(u8, 12)));
            const high = 0.03 + 0.01 * @as(f64, @floatFromInt(r.uintLessThan(u8, 12)));
            const name = try std.fmt.allocPrint(a, "TS5RND{d}1.000", .{i});
            const data = try randomChart(a, name, .{
                .box = .{ west, south, west + wide, south + high },
                .hole = r.uintLessThan(u8, 3) == 0,
                .scale = scales[r.uintLessThan(usize, scales.len)],
                .depth = depths[r.uintLessThan(usize, depths.len)],
                .date = if (r.boolean()) "20240101" else "20250101",
            });
            try tc.write(io, folder.dir, &.{.{ .name = name, .data = data }});
            const path = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &folder.sub_path, name });
            const bytes = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
            defer tile57.freeBytes(bytes);
            const one = try Chart.openSource(io, path);
            errdefer one.deinit();
            baked[i] = try Chart.openBytes(bytes, .pmtiles, null);
            live[i] = one;
            opened += 1;
            archives[i] = .{ .reader = baked[i].pmtilesReader().?, .cov = baked[i].decodedCoverage().? };
        }
        const source = (try tile57.compose.ComposeSource.open(t.allocator, archives[0..n], null)).?;
        defer source.deinit();
        for ([_]f64{ 6, 8, 9.5, 11, 12, 13.4, 14, 15, 16 }) |zoom| {
            const lon = -76.45 + 0.05 * r.float(f64);
            const lat = 38.95 + 0.05 * r.float(f64);
            const want = try tile57.compose.renderView(source, lon, lat, zoom, w, h, .day, &settings, .ppm, null);
            defer tile57.freeBytes(want);
            var frame = try tile57.retainSources(t.allocator, live[0..n], lon, lat, zoom, w, h, .day, &settings);
            defer frame.deinit();
            const got = try frame.paintRect(t.allocator, frame.fullRect());
            defer got.deinit(t.allocator);
            const pixels = want[want.len - w * h * 3 ..];
            var other: usize = 0;
            for (0..w * h) |p| if (!std.mem.eql(u8, pixels[p * 3 ..][0..3], got.pixels[p * 4 ..][0..3])) {
                other += 1;
            };
            shown += 1;
            if (other * 100 > 7 * w * h) {
                std.debug.print("set {d} of 1:{d} at zoom {d}, {d:.4} {d:.4}: {d} % of the pixels differ\n", .{ seed, scales[0], zoom, lon, lat, other * 100 / (w * h) });
                return error.OtherChartOnTop;
            }
        }
    };
    try t.expectEqual(@as(usize, 2 * 20 * 9), shown);
}
