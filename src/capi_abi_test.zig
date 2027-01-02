//! Tests of libtile57 through its C ABI: the test links the static library and
//! calls the exported functions as a C host does, with the types translated
//! from include/tile57.h. Each case has a good control beside it.

const std = @import("std");
const c = @import("c");
const testing = std.testing;

const font = @embedFile("font_ttf");
const template = @embedFile("template_json");
const colortables = @embedFile("colortables_json");

/// The status enum translates as c_uint and the constants as c_int, so both
/// widen to i64 for the compare.
fn eq(want: anytype, got: anytype) !void {
    try testing.expectEqual(@as(i64, want), @as(i64, got));
}

fn noErr() c.tile57_error {
    return std.mem.zeroes(c.tile57_error);
}

test "a NULL pointer gives BADARG and the outs stay defined" {
    var e = noErr();
    var chart: ?*c.tile57_chart = @ptrFromInt(0x10);
    try eq(c.TILE57_ERR_BADARG, c.tile57_chart_open_source(null, &chart, &e));
    try testing.expect(chart == null);
    try eq(c.TILE57_ERR_BADARG, c.tile57_chart_open_source("", &chart, null));
    try eq(c.TILE57_ERR_BADARG, c.tile57_chart_open_source("x", null, &e));
    try eq(c.TILE57_ERR_BADARG, c.tile57_chart_open_bytes(null, 10, &chart, &e));
    try testing.expect(chart == null);
    try eq(c.TILE57_ERR_BADARG, c.tile57_chart_open_bytes("x", 1, null, &e));
    // A wrong length: bytes that are not an archive.
    try testing.expect(c.tile57_chart_open_bytes("not an archive", 14, &chart, &e) != c.TILE57_OK);
    try testing.expect(chart == null);
    // A NULL error pointer is allowed.
    try eq(c.TILE57_ERR_BADARG, c.tile57_chart_open_bytes(null, 10, &chart, null));
}

test "close and free of NULL do nothing" {
    c.tile57_chart_close(null);
    c.tile57_compose_close(null);
    c.tile57_free(null);
    c.tile57_assets_free(null);
}

test "tile57_free leaves a pointer it did not hand out alone" {
    // A buffer from malloc, as a host might pass by mistake. Its first bytes
    // carry no export header, so the free does nothing.
    const raw: [*]u8 = @ptrCast(std.c.malloc(64) orelse return error.OutOfMemory);
    defer std.c.free(raw);
    @memset(raw[0..64], 0xAB);
    c.tile57_free(raw + 16);
    try testing.expectEqual(@as(u8, 0xAB), raw[20]);

    // Good control: a buffer the library handed out frees.
    var out: [*c]u8 = null;
    var n: usize = 0;
    var e = noErr();
    try eq(c.TILE57_OK, c.tile57_s57_report("LIGHTS", 6, "US5X", 4, "{}", 2, &out, &n, &e));
    try testing.expect(out != null and n > 0);
    c.tile57_free(out);
}

test "a count past the limit gives BADARG" {
    var e = noErr();
    const huge: usize = 1 << 40;
    var baked: u32 = 7;
    const paths = [_][*c]const u8{"a"};
    try eq(c.TILE57_ERR_BADARG, c.tile57_bake_files(&paths, &paths, huge, 1, null, null, null, &baked, &e));
    var comp: ?*c.tile57_compose = null;
    const charts = [_]?*c.tile57_chart{null};
    try eq(c.TILE57_ERR_BADARG, c.tile57_compose_open(&charts, huge, null, &comp, &e));
    try testing.expect(comp == null);
    var assets = std.mem.zeroes(c.tile57_assets);
    const cps = [_]u32{'A'};
    try eq(c.TILE57_ERR_BADARG, c.tile57_bake_glyph_sdf_codepoints(&assets, font.ptr, font.len, &cps, huge, &e));
    try eq(c.TILE57_ERR_BADARG, c.tile57_bake_glyph_sdf_codepoints(&assets, font.ptr, huge, &cps, 1, &e));
}

test "font bytes that are not a safe font are refused" {
    var e = noErr();
    var assets = std.mem.zeroes(c.tile57_assets);
    const cps = [_]u32{ 'A', 'b', '8' };
    const junk = "this is not a font, it is text, and it is long enough to read a header from";
    try eq(c.TILE57_ERR_PARSE, c.tile57_bake_glyph_sdf_codepoints(&assets, junk.ptr, junk.len, &cps, cps.len, &e));
    var covers = true;
    try eq(c.TILE57_ERR_PARSE, c.tile57_font_covers(junk.ptr, junk.len, 'A', &covers, &e));
    try testing.expect(!covers);
    // A table offset past the end of the file.
    const bad = try testing.allocator.dupe(u8, font);
    defer testing.allocator.free(bad);
    std.mem.writeInt(u32, bad[12 + 8 ..][0..4], @intCast(bad.len), .big);
    try eq(c.TILE57_ERR_PARSE, c.tile57_bake_glyph_sdf_codepoints(&assets, bad.ptr, bad.len, &cps, cps.len, &e));

    // Good control: the bundled face bakes.
    try eq(c.TILE57_OK, c.tile57_bake_glyph_sdf_codepoints(&assets, font.ptr, font.len, &cps, cps.len, &e));
    c.tile57_assets_free(&assets);
    try eq(c.TILE57_OK, c.tile57_font_covers(font.ptr, font.len, 'A', &covers, &e));
    try testing.expect(covers);
}

fn styleBuild(m: *const c.tile57_mariner) c.tile57_status {
    var out: [*c]u8 = null;
    var n: usize = 0;
    var e = noErr();
    const st = c.tile57_style_build(template.ptr, template.len, m, colortables.ptr, colortables.len, null, 0, null, 0, 0, &out, &n, &e);
    if (out != null) c.tile57_free(out);
    return st;
}

test "a mariner with a non-finite value or a huge list gives BADARG" {
    var m: c.tile57_mariner = undefined;
    c.tile57_mariner_defaults(&m);
    // Good control.
    try eq(c.TILE57_OK, styleBuild(&m));

    var bad = m;
    bad.safety_contour = std.math.nan(f64);
    try eq(c.TILE57_ERR_BADARG, styleBuild(&bad));
    bad = m;
    bad.size_scale = std.math.inf(f64);
    try eq(c.TILE57_ERR_BADARG, styleBuild(&bad));
    bad = m;
    bad.text_size_scale = 1e300;
    try eq(c.TILE57_ERR_BADARG, styleBuild(&bad));
    bad = m;
    const vgs = [_]i32{ 1, 2, 3 };
    bad.viewing_groups_off = &vgs;
    bad.viewing_groups_off_len = 70000;
    try eq(c.TILE57_ERR_BADARG, styleBuild(&bad));
    // Good control: a short list.
    bad.viewing_groups_off_len = vgs.len;
    try eq(c.TILE57_OK, styleBuild(&bad));
}

test "a viewing date that is not one gives BADARG" {
    var m: c.tile57_mariner = undefined;
    c.tile57_mariner_defaults(&m);
    // The last two fill the field, with no NUL.
    for ([_][]const u8{ "", "today", "20261225", "20240229", "20260229", "20261301", "20260431", "00000000", "tomorrow", "2026", "2026-12-", "2026-12-2", "202612259" }, 0..) |date, i| {
        errdefer std.debug.print("date_view \"{s}\"\n", .{date});
        m.date_view = @splat(0);
        for (date, m.date_view[0..date.len]) |b, *to| to.* = @bitCast(b);
        try eq(if (i < 4) c.TILE57_OK else c.TILE57_ERR_BADARG, styleBuild(&m));
    }
}

test "a sprite pixel_ratio past the limit gives BADARG" {
    var e = noErr();
    var assets = std.mem.zeroes(c.tile57_assets);
    try eq(c.TILE57_ERR_BADARG, c.tile57_bake_sprite_mln(null, std.math.inf(f64), c.TILE57_SCHEME_DAY, &assets, &e));
    try eq(c.TILE57_ERR_BADARG, c.tile57_bake_sprite_mln(null, 1e300, c.TILE57_SCHEME_DAY, &assets, &e));
    var rgba: [*c]u8 = null;
    var w: u32 = 0;
    var h: u32 = 0;
    try eq(c.TILE57_ERR_BADARG, c.tile57_render_symbol_run(null, "SOUNDG11", std.math.inf(f64), c.TILE57_SCHEME_DAY, &rgba, &w, &h, &e));
    try testing.expect(rgba == null and w == 0 and h == 0);
    // Good control: ratio 1, and NaN still reads as 1.
    try eq(c.TILE57_OK, c.tile57_render_symbol_run(null, "SOUNDG11", 1, c.TILE57_SCHEME_DAY, &rgba, &w, &h, &e));
    if (rgba != null) c.tile57_free(rgba);
    try eq(c.TILE57_OK, c.tile57_render_symbol_run(null, "SOUNDG11", std.math.nan(f64), c.TILE57_SCHEME_DAY, &rgba, &w, &h, &e));
    if (rgba != null) c.tile57_free(rgba);
}

test "tile57_symbology_png checks its parameters" {
    var e = noErr();
    var out: [*c]u8 = @ptrFromInt(0x10);
    var n: usize = 7;
    var p: c.tile57_symbology_params = undefined;
    c.tile57_symbology_params_defaults(&p);
    // The good control: a symbol on the defaults.
    try eq(c.TILE57_OK, c.tile57_symbology_png(c.TILE57_SYMBOLOGY_SYMBOL, "BOYCAN11", &p, &out, &n, &e));
    try testing.expect(out != null and n > 8);
    c.tile57_free(out);
    // An unknown ID is OK with no bytes.
    try eq(c.TILE57_OK, c.tile57_symbology_png(c.TILE57_SYMBOLOGY_SYMBOL, "NOSUCH99", &p, &out, &n, &e));
    try testing.expect(out == null and n == 0);
    // Each bad value gives BADARG, and the outs stay defined.
    var bad = p;
    bad.scale = std.math.nan(f64);
    try eq(c.TILE57_ERR_BADARG, c.tile57_symbology_png(c.TILE57_SYMBOLOGY_SYMBOL, "BOYCAN11", &bad, &out, &n, &e));
    try testing.expect(out == null and n == 0);
    bad = p;
    bad.px_w = 5000;
    try eq(c.TILE57_ERR_BADARG, c.tile57_symbology_png(c.TILE57_SYMBOLOGY_PATTERN, "DIAMOND1", &bad, &out, &n, &e));
    // The message names the field and its limit.
    try testing.expectEqualStrings("the width px_w is 5000 px; it must be 1 to 4096 px", std.mem.sliceTo(&e.message, 0));
    bad = p;
    bad.px_w = 2048;
    bad.px_h = 2048;
    bad.pixel_ratio = 4;
    try eq(c.TILE57_ERR_BADARG, c.tile57_symbology_png(c.TILE57_SYMBOLOGY_SYMBOL, "BOYCAN11", &bad, &out, &n, &e));
    try testing.expectEqualStrings("px_w * pixel_ratio is 8192 px; it must be 1 to 4096 px", std.mem.sliceTo(&e.message, 0));
    // A pattern cell over the cap: BADARG, with the pattern, the cell in
    // px, and the cap. One scale step below, the pattern draws.
    bad = p;
    bad.px_w = 296;
    bad.px_h = 296;
    bad.scale = 6;
    try eq(c.TILE57_ERR_BADARG, c.tile57_symbology_png(c.TILE57_SYMBOLOGY_PATTERN, "DIAMOND1", &bad, &out, &n, &e));
    try testing.expect(out == null and n == 0);
    try testing.expectEqualStrings("the cell of pattern DIAMOND1 is 510 x 978 px; the cap is 854 px", std.mem.sliceTo(&e.message, 0));
    bad.scale = 5;
    try eq(c.TILE57_OK, c.tile57_symbology_png(c.TILE57_SYMBOLOGY_PATTERN, "DIAMOND1", &bad, &out, &n, &e));
    try testing.expect(out != null and n > 8);
    c.tile57_free(out);
    bad = p;
    bad.pixel_ratio = 17;
    try eq(c.TILE57_ERR_BADARG, c.tile57_symbology_png(c.TILE57_SYMBOLOGY_LINESTYLE, "ACHARE51", &bad, &out, &n, &e));
    bad = p;
    bad.palette = 7;
    try eq(c.TILE57_ERR_BADARG, c.tile57_symbology_png(c.TILE57_SYMBOLOGY_SYMBOL, "BOYCAN11", &bad, &out, &n, &e));
    bad = p;
    bad.ground = "";
    try eq(c.TILE57_ERR_BADARG, c.tile57_symbology_png(c.TILE57_SYMBOLOGY_SYMBOL, "BOYCAN11", &bad, &out, &n, &e));
    try eq(c.TILE57_ERR_BADARG, c.tile57_symbology_png(9, "BOYCAN11", &p, &out, &n, &e));
    try eq(c.TILE57_ERR_BADARG, c.tile57_symbology_png(c.TILE57_SYMBOLOGY_SYMBOL, null, &p, &out, &n, &e));
    try eq(c.TILE57_ERR_BADARG, c.tile57_symbology_png(c.TILE57_SYMBOLOGY_SYMBOL, "BOYCAN11", &p, null, &n, &e));
    // The list.
    try eq(c.TILE57_OK, c.tile57_symbology_list(&out, &n, &e));
    try testing.expect(out != null and n > 1000);
    c.tile57_free(out);
}

test "cached source owns its records after the caller frees the input" {
    const tc = @import("s101").testchart;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.Io.Threaded.global_single_threaded.io();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tc.write(io, tmp.dir, &.{
        .{ .name = "TS5TEST1.000", .data = try tc.s57Base(a, .{}, true) },
    });
    const path = try std.fmt.allocPrintSentinel(a, ".zig-cache/tmp/{s}/TS5TEST1.000", .{&tmp.sub_path}, 0);
    var e = noErr();
    var chart: ?*c.tile57_chart = null;
    var status: c_int = -1;
    var data: [*c]u8 = null;
    var len: usize = 0;
    try eq(c.TILE57_ERR_BADARG, c.tile57_chart_open_cached_source(path, null, 1, &chart, &status, &e));
    try testing.expect(chart == null);
    try eq(c.TILE57_ERR_BADARG, c.tile57_chart_open_cached_source(path, null, 0, null, &status, &e));
    try eq(c.TILE57_ERR_BADARG, c.tile57_chart_source_cache(null, &data, &len, &e));
    try eq(c.TILE57_OK, c.tile57_chart_open_cached_source(path, null, 0, &chart, &status, &e));
    {
        defer c.tile57_chart_close(chart);
        try eq(c.TILE57_CACHE_MISS, status);
        try eq(c.TILE57_ERR_BADARG, c.tile57_chart_source_cache(chart, null, &len, &e));
        try eq(c.TILE57_OK, c.tile57_chart_source_cache(chart, &data, &len, &e));
    }
    const saved = try a.dupe(u8, data[0..len]);
    c.tile57_free(data);
    try testing.expect(saved.len > 0);
    try eq(c.TILE57_OK, c.tile57_chart_open_cached_source(path, saved.ptr, saved.len, &chart, &status, &e));
    {
        defer c.tile57_chart_close(chart);
        try eq(c.TILE57_CACHE_HIT, status);
        saved[saved.len - 1] ^= 1;
        try eq(c.TILE57_OK, c.tile57_chart_source_cache(chart, &data, &len, &e));
        defer c.tile57_free(data);
        try testing.expectEqual(saved.len, len);
        try testing.expectEqual(saved[len - 1] ^ 1, data[len - 1]);
    }
    try eq(c.TILE57_OK, c.tile57_chart_open_cached_source(path, saved.ptr, saved.len, &chart, &status, &e));
    c.tile57_chart_close(chart);
    try eq(c.TILE57_CACHE_INVALID, status);
    try eq(c.TILE57_OK, c.tile57_chart_open_cached_source(path, null, 0, &chart, null, &e));
    c.tile57_chart_close(chart);
}

test "tile57_enc_report and tile57_chart_report name an update that is not used" {
    const tc = @import("s101").testchart;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.Io.Threaded.global_single_threaded.io();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tc.s57Base(a, .{}, true);
    try tc.write(io, tmp.dir, &.{
        .{ .name = "TS5TEST1.000", .data = base },
        .{ .name = "TS5TEST1.002", .data = try tc.s57Update(a, .{ .update = 2 }, .adds) },
        .{ .name = "TS5EMPTY.000", .data = try tc.s57Empty(a, .{}) },
    });
    const dir = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    const path = try std.fmt.allocPrintSentinel(a, "{s}/TS5TEST1.000", .{dir}, 0);
    const empty = try std.fmt.allocPrintSentinel(a, "{s}/TS5EMPTY.000", .{dir}, 0);

    var out: [*c]u8 = null;
    var n: usize = 0;
    var e = noErr();
    try eq(c.TILE57_OK, c.tile57_enc_report(path, &out, &n, &e));
    try testing.expect(std.mem.indexOf(u8, out[0..n], "\"file\":\"TS5TEST1.001\",\"update\":1,\"reason\":\"missing\"") != null);
    c.tile57_free(out);

    // No feature of the class, and an update is missing: the result is empty and
    // says so. NULL would read as "there is none".
    try eq(c.TILE57_OK, c.tile57_enc_features(path, "WRECKS", &out, &n, &e));
    try testing.expect(out != null);
    try testing.expect(std.mem.indexOf(u8, out[0..n], "\"features\":[],\"report\":{\"complete\":false") != null);
    c.tile57_free(out);

    try eq(c.TILE57_OK, c.tile57_enc_objects(path, "WRECKS", &out, &n, &e));
    try testing.expect(std.mem.indexOf(u8, out[0..n], "\"features\":[],\"report\":{\"complete\":false") != null);
    c.tile57_free(out);
    try eq(c.TILE57_OK, c.tile57_enc_objects_bytes(base.ptr, base.len, "WRECKS", &out, &n, &e));
    try testing.expect(std.mem.indexOf(u8, out[0..n], "\"looked\":false") != null);
    c.tile57_free(out);
    try eq(c.TILE57_ERR_BADARG, c.tile57_enc_objects(path, null, &out, &n, &e));
    try eq(c.TILE57_ERR_BADARG, c.tile57_enc_objects_bytes(null, 1, "WRECKS", &out, &n, &e));
    try testing.expect(out == null and n == 0);

    // An incomplete chain must never silently become a live display.
    var live: ?*c.tile57_chart = @ptrFromInt(0x10);
    try eq(c.TILE57_ERR_PARSE, c.tile57_chart_open_source(path, &live, &e));
    try testing.expect(live == null);

    // The archive of the bake says the same.
    try eq(c.TILE57_OK, c.tile57_bake_chart_bytes(path, &out, &n, &e));
    var chart: ?*c.tile57_chart = null;
    try eq(c.TILE57_OK, c.tile57_chart_open_bytes(out, n, &chart, &e));
    c.tile57_free(out);
    defer c.tile57_chart_close(chart);
    try eq(c.TILE57_OK, c.tile57_chart_report(chart, &out, &n, &e));
    try testing.expect(std.mem.indexOf(u8, out[0..n], "\"reason\":\"missing\"") != null);
    c.tile57_free(out);

    // Bytes alone.
    try eq(c.TILE57_OK, c.tile57_enc_report_bytes(base.ptr, base.len, &out, &n, &e));
    try testing.expect(std.mem.indexOf(u8, out[0..n], "\"looked\":false") != null);
    c.tile57_free(out);

    // A chart with no features fails with its reason, in each reader.
    try eq(c.TILE57_ERR_PARSE, c.tile57_enc_charts(empty, &out, &n, &e));
    try testing.expect(std.mem.endsWith(u8, std.mem.sliceTo(&e.message, 0), "the chart has no feature records"));
    try eq(c.TILE57_ERR_PARSE, c.tile57_enc_features(empty, "DEPARE", &out, &n, &e));
    try eq(c.TILE57_ERR_PARSE, c.tile57_enc_report(empty, &out, &n, &e));
    try eq(c.TILE57_ERR_PARSE, c.tile57_bake_chart_bytes(empty, &out, &n, &e));
    try testing.expect(out == null and n == 0);
    try eq(c.TILE57_ERR_BADARG, c.tile57_enc_report(null, &out, &n, &e));
    try eq(c.TILE57_ERR_BADARG, c.tile57_enc_report_bytes(null, 1, &out, &n, &e));
    try eq(c.TILE57_ERR_BADARG, c.tile57_chart_report(null, &out, &n, &e));
}

test "a compositor keeps its partition in the file that the host names" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.Io.Threaded.global_single_threaded.io();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const dir = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    try tmp.dir.createDirPath(io, "charts/ONE");
    const archive = try std.fmt.allocPrintSentinel(a, "{s}/charts/ONE/ONE.pmtiles", .{dir}, 0);
    const part = try std.fmt.allocPrintSentinel(a, "{s}/library.tpart", .{dir}, 0);
    const nowhere = try std.fmt.allocPrintSentinel(a, "{s}/no-folder/library.tpart", .{dir}, 0);

    var e = noErr();
    var out: [*c]u8 = null;
    var n: usize = 0;
    try eq(c.TILE57_OK, c.tile57_bake_chart_bytes("bindings/go/testdata/US5MD1MC.000", &out, &n, &e));
    try tmp.dir.writeFile(io, .{ .sub_path = "charts/ONE/ONE.pmtiles", .data = out[0..n] });
    c.tile57_free(out);
    var chart: ?*c.tile57_chart = null;
    try eq(c.TILE57_OK, c.tile57_chart_open(archive, &chart, &e));
    defer c.tile57_chart_close(chart);
    const Open = struct {
        fn once(ch: ?*c.tile57_chart, path: ?[*:0]const u8) !void {
            var err = noErr();
            var comp: ?*c.tile57_compose = null;
            const charts = [_]?*c.tile57_chart{ch};
            try eq(c.TILE57_OK, c.tile57_compose_open(&charts, 1, path, &comp, &err));
            defer c.tile57_compose_close(comp);
            var tile: [*c]u8 = null;
            var len: usize = 0;
            try eq(c.TILE57_OK, c.tile57_compose_tile(comp, 13, 2356, 3131, &tile, &len, null, &err));
            defer c.tile57_free(tile);
            try testing.expect(len > 0);

            // The signs of a view, with the own ship in its middle and with no ship.
            const ship = c.tile57_clear{ .lon = -76.442, .lat = 38.984, .mm = 20 };
            for ([_]?*const c.tile57_clear{ null, &ship }) |clear| {
                var signs: [*c]u8 = null;
                try eq(c.TILE57_OK, c.tile57_compose_signs(comp, -76.442, 38.984, 18.5, 0, 500, 350, null, clear, &signs, &len, &err));
                try testing.expect(signs != null and len > 0);
                c.tile57_free(signs);
            }
            var none: [*c]u8 = null;
            for ([_]f64{ std.math.nan(f64), -1, std.math.inf(f64) }) |mm| {
                const bad = c.tile57_clear{ .lon = 0, .lat = 0, .mm = mm };
                try eq(c.TILE57_ERR_BADARG, c.tile57_compose_signs(comp, -76.442, 38.984, 18.5, 0, 500, 350, null, &bad, &none, &len, &err));
            }
            try eq(c.TILE57_ERR_BADARG, c.tile57_compose_signs(comp, -76.442, 38.984, 18.5, 0, 0, 350, null, null, &none, &len, &err));
            // This chart has the contours of 6 and 12 ft, and none of 2 or 3 m.
            for ([_][2]f64{ .{ 1.8288, std.math.nan(f64) }, .{ 1.8, 1.8288 }, .{ 2, 3.6576 }, .{ 3, 3.6576 }, .{ 3.6576, std.math.nan(f64) }, .{ 0, std.math.nan(f64) }, .{ 100, std.math.nan(f64) } }) |x| {
                var deeper: f64 = 0;
                try eq(c.TILE57_OK, c.tile57_compose_deeper_contour(comp, -76.455, 38.96, 15, 14, 800, 600, x[0], &deeper, &err));
                if (std.math.isNan(x[1])) try testing.expect(std.math.isNan(deeper)) else try testing.expectEqual(x[1], deeper);
                // No chart is there.
                try eq(c.TILE57_OK, c.tile57_compose_deeper_contour(comp, 100, 0, 15, 14, 800, 600, x[0], &deeper, &err));
                try testing.expect(std.math.isNan(deeper));
                try eq(c.TILE57_ERR_BADARG, c.tile57_compose_deeper_contour(comp, -76.455, 38.96, 15, 14, 0, 600, x[0], &deeper, &err));
                try eq(c.TILE57_ERR_BADARG, c.tile57_compose_deeper_contour(comp, -76.455, 38.96, 15, 14, 800, 600, x[0], null, &err));
            }
            // One chart alone: no finer one waits.
            try testing.expectEqual(32, @sizeOf(c.tile57_held));
            try testing.expectEqual(28, @offsetOf(c.tile57_held, "scale"));
            for ([_]?*c.tile57_compose{ comp, null }) |from| {
                var held: c.tile57_held = undefined;
                @memset(std.mem.asBytes(&held), 0xab);
                try testing.expect(!c.tile57_compose_held(from, -76.5, 38.95, -76.4, 39, 15, 14, &held));
                try testing.expectEqual(0, held.lon);
                try testing.expectEqual(0, held.level);
                try testing.expectEqual(0, held.scale);
            }
            try testing.expect(!c.tile57_compose_held(comp, -76.5, 38.95, -76.4, 39, 15, 14, null));
            try eq(0, c.tile57_compose_step(null, 38.97, 15));
            try eq(0, c.tile57_compose_step(comp, std.math.nan(f64), 15));
            try eq(0, c.tile57_compose_coarsest_scale_at_step(null, -76.5, 38.95, -76.4, 39, 0));
            try eq(0, c.tile57_compose_finest_scale(null, -76.5, 38.95, -76.4, 39));
            try testing.expect(c.tile57_compose_finest_scale(comp, -76.47, 38.95, -76.43, 38.99) > 0);
            {
                const step = c.tile57_compose_step(comp, 38.97, 14);
                try eq(c.tile57_compose_coarsest_scale(comp, -76.47, 38.95, -76.43, 38.99, 13), c.tile57_compose_coarsest_scale_at_step(comp, -76.47, 38.95, -76.43, 38.99, step));
                var bytes: [2][*c]u8 = .{ null, null };
                var lens: [2]usize = .{ 0, 0 };
                try eq(c.TILE57_ERR_BADARG, c.tile57_compose_tile_at_step(null, step, 13, 2356, 3131, &bytes[0], &lens[0], null, &err));
                try eq(c.TILE57_OK, c.tile57_compose_tile_at_step(comp, step, 13, 2356, 3131, &bytes[0], &lens[0], null, &err));
                try eq(c.TILE57_OK, c.tile57_compose_tile(comp, 13, 2356, 3131, &bytes[1], &lens[1], null, &err));
                defer for (bytes) |b| c.tile57_free(b);
                try testing.expect(lens[0] > 0);
                try testing.expectEqualSlices(u8, bytes[1][0..lens[1]], bytes[0][0..lens[0]]);
            }
            {
                const Count = struct {
                    fn feature(ctx: ?*anyopaque, _: [*c]const u8, _: usize, _: [*c]const u8, _: usize, _: [*c]const u8, _: usize) callconv(.c) void {
                        const found: *usize = @ptrCast(@alignCast(ctx.?));
                        found.* += 1;
                    }
                };
                var hits: [2]usize = .{ 0, 0 };
                var cb: [2]c.tile57_query_cb = undefined;
                for (&cb, &hits) |*q, *p| {
                    q.* = std.mem.zeroes(c.tile57_query_cb);
                    q.ctx = p;
                    q.feature = &Count.feature;
                }
                try eq(c.TILE57_ERR_BADARG, c.tile57_compose_query_at_step(null, 9, -76.45, 38.97, 15, null, &cb[0], &err));
                try eq(c.TILE57_ERR_BADARG, c.tile57_compose_query_at_step(comp, 9, -76.45, 38.97, 15, null, null, &err));
                try eq(c.TILE57_OK, c.tile57_compose_query(comp, -76.45, 38.97, 15, null, &cb[0], &err));
                try eq(c.TILE57_OK, c.tile57_compose_query_at_step(comp, c.tile57_compose_step(comp, 38.97, 15), -76.45, 38.97, 15, null, &cb[1], &err));
                try testing.expect(hits[0] > 0);
                try testing.expectEqual(hits[0], hits[1]);
                try eq(c.TILE57_ERR_BADARG, c.tile57_compose_query_at_tiles(null, 9, 15, -76.45, 38.97, 15, null, &cb[0], &err));
                try eq(c.TILE57_ERR_BADARG, c.tile57_compose_query_at_tiles(comp, 9, 15, -76.45, 38.97, 15, null, null, &err));
                hits[1] = 0;
                try eq(c.TILE57_OK, c.tile57_compose_query_at_tiles(comp, c.tile57_compose_step(comp, 38.97, 15), c.TILE57_LEVEL_OF_STEP, -76.45, 38.97, 15, null, &cb[1], &err));
                try testing.expectEqual(hits[0], hits[1]);
            }
            try eq(c.TILE57_ERR_BADARG, c.tile57_compose_query_held(null, -76.45, 38.97, 15, 14, null, null, &err));
            try eq(c.TILE57_ERR_BADARG, c.tile57_compose_query_held(comp, -76.45, 38.97, 15, 14, null, null, &err));
            try way(comp);
            // On the other side of the world there is no chart and no sign.
            try eq(c.TILE57_OK, c.tile57_compose_signs(comp, 100, 0, 18.5, 0, 500, 350, null, null, &none, &len, &err));
            try testing.expect(none == null and len == 0);
        }

        /// To the north past the Severn: a danger 36 m to port, before the shore.
        fn way(comp: ?*c.tile57_compose) !void {
            const Finds = struct {
                danger: ?c.tile57_way_find = null,
                last: f64 = 0,
                fn find(ctx: ?*anyopaque, f: [*c]const c.tile57_way_find) callconv(.c) void {
                    const self: *@This() = @ptrCast(@alignCast(ctx));
                    std.debug.assert(f.*.along_m >= self.last); // in the order of the way
                    self.last = f.*.along_m;
                    if (f.*.kind == c.TILE57_WAY_DANGER and std.mem.eql(u8, f.*.cls[0..f.*.cls_len], "OBSTRN")) self.danger = f.*;
                }
            };
            var e2 = noErr();
            var finds: Finds = .{};
            const cb = c.tile57_way_cb{ .ctx = &finds, .find = &Finds.find };
            const points = [_]c.tile57_way_point{
                .{ .lon = -76.455, .lat = 38.965, .port_m = 50, .starboard_m = 50 },
                .{ .lon = -76.455, .lat = 38.990, .port_m = 0, .starboard_m = 0 },
            };
            const boat = c.tile57_vessel{ .safety_contour_m = 2, .height_m = 0 };
            try eq(c.TILE57_OK, c.tile57_compose_way(comp, &points, points.len, &boat, &cb, &e2));
            const f = finds.danger orelse return error.NoDanger;
            try testing.expectApproxEqAbs(978, f.along_m, 2);
            try testing.expectApproxEqAbs(-36, f.beside_m, 1);
            try testing.expectApproxEqAbs(0.1, f.value, 0.01);
            for ([_]usize{ 0, 1 }) |count| try eq(c.TILE57_ERR_BADARG, c.tile57_compose_way(comp, &points, count, &boat, &cb, &e2));
            try eq(c.TILE57_ERR_BADARG, c.tile57_compose_way(comp, null, 2, &boat, &cb, &e2));
            try eq(c.TILE57_ERR_BADARG, c.tile57_compose_way(comp, &points, 2, null, &cb, &e2));
            try eq(c.TILE57_ERR_BADARG, c.tile57_compose_way(comp, &points, 2, &boat, null, &e2));
            try eq(c.TILE57_ERR_BADARG, c.tile57_compose_way(null, &points, 2, &boat, &cb, &e2));
        }
    };

    // With no name, no file comes beside the charts of a person.
    try Open.once(chart, null);
    var walk = try tmp.dir.walk(a);
    defer walk.deinit();
    var files: usize = 0;
    while (try walk.next(io)) |f| files += @intFromBool(f.kind == .file);
    try testing.expectEqual(@as(usize, 1), files);

    // The first open makes the file, and the next one leaves it as it is.
    try Open.once(chart, part);
    const whole = try tmp.dir.readFileAlloc(io, "library.tpart", a, .unlimited);
    try testing.expect(whole.len > 100);
    const made = try tmp.dir.statFile(io, "library.tpart", .{});
    try Open.once(chart, part);
    const kept = try tmp.dir.statFile(io, "library.tpart", .{});
    try testing.expectEqual(made.inode, kept.inode);

    // Half a file, and an empty one, are written again.
    for ([_]usize{ whole.len / 2, 0 }) |len| {
        try tmp.dir.writeFile(io, .{ .sub_path = "library.tpart", .data = whole[0..len] });
        try Open.once(chart, part);
        try testing.expectEqualSlices(u8, whole, try tmp.dir.readFileAlloc(io, "library.tpart", a, .unlimited));
    }

    // A folder that is not there is no error.
    try Open.once(chart, nowhere);
}

test "a frame owns a patch after its source closes" {
    const tc = @import("s101").testchart;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.Io.Threaded.global_single_threaded.io();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tc.write(io, tmp.dir, &.{
        .{ .name = "TS5TEST1.000", .data = try tc.s57Base(a, .{}, true) },
    });
    const path = try std.fmt.allocPrintSentinel(a, ".zig-cache/tmp/{s}/TS5TEST1.000", .{&tmp.sub_path}, 0);
    var e = noErr();
    var f: ?*c.tile57_frame = null;
    try eq(c.TILE57_ERR_BADARG, c.tile57_chart_frame(null, 0, -76.45, 38.95, 14, 224, 160, null, &f, &e));
    try eq(c.TILE57_ERR_BADARG, c.tile57_compose_frame(null, -76.45, 38.95, 14, 224, 160, null, &f, &e));
    {
        var chart: ?*c.tile57_chart = null;
        try eq(c.TILE57_OK, c.tile57_chart_open_source(path, &chart, &e));
        defer c.tile57_chart_close(chart);
        const charts = [_]?*c.tile57_chart{ chart, chart };
        try eq(c.TILE57_ERR_BADARG, c.tile57_chart_frame(&charts, charts.len, -76.45, 38.95, 14, 224, 160, null, &f, &e));
        try eq(c.TILE57_OK, c.tile57_chart_frame(&charts, 1, -76.45, 38.95, 14, 224, 160, null, &f, &e));
    }
    defer c.tile57_frame_close(f);
    var pixels: [*c]u8 = null;
    var len: usize = 0;
    var draws: usize = 0;
    try eq(c.TILE57_ERR_BADARG, c.tile57_frame_rgba(f, 1, 0, 0xffffffff, 1, &pixels, &len, &draws, &e));
    try eq(c.TILE57_OK, c.tile57_frame_rgba(f, 0, 0, 224, 160, &pixels, &len, &draws, &e));
    defer c.tile57_free(pixels);
    try testing.expectEqual(@as(usize, 224 * 160 * 4), len);
    try testing.expect(draws > 0);
    var patch: [*c]u8 = null;
    try eq(c.TILE57_OK, c.tile57_frame_rgba(f, 73, 63, 65, 31, &patch, &len, null, &e));
    defer c.tile57_free(patch);
    try testing.expectEqual(@as(usize, 65 * 31 * 4), len);
    for (0..31) |y| try testing.expectEqualSlices(u8, pixels[((y + 63) * 224 + 73) * 4 ..][0..260], patch[y * 260 ..][0..260]);
}
