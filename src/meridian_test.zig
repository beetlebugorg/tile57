//! Charts at the 180th meridian. Each test makes charts there, and the same charts 90
//! degrees west of there. A quarter of the world is a whole number of tiles from zoom 2
//! on, so the tiles, the pictures, and the taps must be the same, moved.

const std = @import("std");
const tile57 = @import("tile57");
const testing = std.testing;
const enc = tile57.enc;
const tile = tile57.tile;
const mvt = tile57.mvt;
const Allocator = std.mem.Allocator;
const Settings = tile57.render.resolve.Settings;

const LAT = -16.8;
const VIEW = 300;

const Place = enum {
    meridian,
    control,

    fn middle(p: Place) f64 {
        return if (p == .meridian) 180 else 90;
    }
    /// The longitude `d` degrees east of the middle. S-57 has -180 to 180, and a
    /// chart west of the meridian has 180 at the meridian itself.
    fn lon(p: Place, d: f64, east: bool) f64 {
        const l = p.middle() + d;
        return if (l > 180 or (l == 180 and east)) l - 360 else l;
    }
    /// The column `dx` tiles east of the one that starts at the middle.
    fn column(p: Place, z: u8, dx: i64) u32 {
        const n = @as(i64, 1) << @intCast(z);
        return @intCast(@mod((if (p == .meridian) 0 else @divExact(3 * n, 4)) + dx, n));
    }
};

/// One chart of a scene. The places are in degrees from the middle.
const Draft = struct {
    a: Allocator,
    p: Place,
    b: enc.Builder,
    name: []const u8,
    /// The west and the east end.
    ends: [2]f64,

    fn init(a: Allocator, p: Place, name: []const u8, cscl: i32, ends: [2]f64) !Draft {
        return .{ .a = a, .p = p, .name = name, .ends = ends, .b = try .init(a, .{ .dsnm = name, .isdt = "20261221", .params = .{ .cscl = cscl } }) };
    }
    fn at(d: *Draft, q: [2]f64) enc.Point {
        return .{ .lon = d.p.lon(q[0], d.ends[0] == 0), .lat = LAT + q[1] };
    }
    fn attrs(d: *Draft, list: []const [2][]const u8) ![]enc.Attr {
        const out = try d.a.alloc(enc.Attr, list.len);
        for (list, out) |l, *o| o.* = .{ .code = try d.b.attributeCode(l[0]), .value = l[1] };
        return out;
    }
    fn point(d: *Draft, class: []const u8, q: [2]f64, list: []const [2][]const u8) !void {
        _ = try d.b.point(try d.b.objectCode(class), d.at(q), try d.attrs(list));
    }
    fn line(d: *Draft, class: []const u8, qs: []const [2]f64, list: []const [2][]const u8) !void {
        const pts = try d.a.alloc(enc.Point, qs.len);
        for (qs, pts) |q, *o| o.* = d.at(q);
        _ = try d.b.line(try d.b.objectCode(class), pts, try d.attrs(list));
    }
    /// The first ring is clockwise, and the holes are not. `Builder.area` measures the
    /// direction itself, which a ring over the meridian deceives.
    fn area(d: *Draft, class: []const u8, rings: []const []const [2]f64, list: []const [2][]const u8) !void {
        const refs = try d.a.alloc(tile57.formats.s57.SpatialRef, rings.len);
        for (rings, refs, 0..) |ring, *ref, i| {
            const pts = try d.a.alloc(enc.Point, ring.len);
            for (ring, pts) |q, *o| o.* = d.at(q);
            const n = try d.b.node(tile57.formats.s57.RCNM_VC, pts[0]);
            const e = try d.b.edge(n, n, pts[1 .. pts.len - 1]);
            ref.* = .{ .name = .{ .rcnm = tile57.formats.s57.RCNM_VE, .rcid = e }, .ornt = 1, .usag = if (i == 0) 1 else 2, .mask = 255 };
        }
        _ = try d.b.feature(try d.b.objectCode(class), 3, refs, try d.attrs(list));
    }
    /// The part of a box in the chart, or null.
    fn box(d: *Draft, w: f64, s: f64, e: f64, n: f64) !?[]const [2]f64 {
        const l = @max(w, d.ends[0]);
        const r = @min(e, d.ends[1]);
        if (l >= r) return null;
        return try d.a.dupe([2]f64, &.{ .{ l, s }, .{ l, n }, .{ r, n }, .{ r, s }, .{ l, s } });
    }
};

/// Charts in a compositor.
const Library = struct {
    charts: []*tile57.Chart,
    src: *tile57.compose.ComposeSource,

    fn open(a: Allocator, cells: []const []const u8, names: []const []const u8) !Library {
        var charts = std.ArrayList(*tile57.Chart).empty;
        errdefer for (charts.items) |c| c.deinit();
        const archives = try a.alloc(tile57.compose.ChartArchive, cells.len);
        const io = std.Io.Threaded.global_single_threaded.io();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        for (cells, names, archives) |cell, name, *archive| {
            const path = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &tmp.sub_path, name });
            try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = cell });
            const pm = (try tile57.bake.chartBytes(path, null)) orelse return error.ChartLost;
            defer tile57.freeBytes(pm);
            const c = try tile57.Chart.openBytes(try a.dupe(u8, pm), .pmtiles, null);
            try charts.append(a, c);
            archive.* = .{ .reader = c.pmtilesReader().?, .cov = c.decodedCoverage().? };
        }
        return .{ .charts = charts.items, .src = (try tile57.compose.ComposeSource.open(testing.allocator, archives, null)) orelse return error.NoCoverage };
    }
    fn deinit(l: Library) void {
        l.src.deinit();
        for (l.charts) |c| c.deinit();
    }
};

const Scene = enum { two_charts, one_chart, finer_on_top };

/// Water with an island, a contour, a cable, a closed area, and sand waves over the
/// middle, and two lights with sectors beside it. A bay with no data is in the
/// coverage, east of the middle.
fn scene(a: Allocator, p: Place, kind: Scene, cscl: i32) ![]Draft {
    const k = @as(f64, @floatFromInt(cscl)) / 12_000;
    const all = [_]Draft{
        try .init(a, p, "TS5MERID.000", cscl, .{ -0.05 * k, 0.05 * k }),
        try .init(a, p, "TS5MERIW.000", cscl, .{ -0.05 * k, 0 }),
        try .init(a, p, "TS5MERIE.000", cscl, .{ 0, 0.05 * k }),
    };
    const out = try a.dupe(Draft, if (kind == .one_chart) all[0..1] else all[1..]);
    for (out) |*d| {
        const west = d.ends[0] < 0;
        const east = d.ends[1] > 0;
        const ground = (try d.box(-0.05 * k, -0.05, 0.05 * k, 0.05)).?;
        const bay = [_][2]f64{ .{ 0.03 * k, 0.02 }, .{ 0.04 * k, 0.02 }, .{ 0.04 * k, 0.03 }, .{ 0.03 * k, 0.03 }, .{ 0.03 * k, 0.02 } };
        const rings: []const []const [2]f64 = if (east) &.{ ground, &bay } else &.{ground};
        try d.area("M_COVR", rings, &.{.{ "CATCOV", "1" }});
        try d.area("DEPARE", rings, &.{ .{ "DRVAL1", "5" }, .{ "DRVAL2", "10" } });
        try d.area("LNDARE", &.{(try d.box(-0.004 * k, 0.01, 0.004 * k, 0.015)).?}, &.{});
        try d.area("RESARE", &.{(try d.box(-0.009 * k, -0.012, 0.007 * k, -0.008)).?}, &.{.{ "RESTRN", "1" }});
        try d.area("SNDWAV", &.{(try d.box(-0.01 * k, -0.03, 0.01 * k, -0.02)).?}, &.{});
        const l = @max(-0.03 * k, d.ends[0]);
        const r = @min(0.03 * k, d.ends[1]);
        try d.line("DEPCNT", &.{ .{ l, -0.002 }, .{ r, -0.002 } }, &.{.{ "VALDCO", "5" }});
        try d.line("CBLSUB", &.{ .{ l, -0.004 }, .{ r, -0.004 } }, &.{});
        for ([_]bool{ west, east }, [_]f64{ -k, k }) |has, g| {
            if (!has) continue;
            try d.point("LIGHTS", .{ 0.0006 * g, 0.004 }, &.{ .{ "COLOUR", "3" }, .{ "SECTR1", "0" }, .{ "SECTR2", "270" }, .{ "VALNMR", "9" }, .{ "LITCHR", "1" } });
            try d.point("BOYSPP", .{ 0.0002 * g, 0.0015 }, &.{ .{ "BOYSHP", "4" }, .{ "COLOUR", "6" } });
            try d.point("WRECKS", .{ 0.0004 * g, -0.006 }, &.{ .{ "VALSOU", "2" }, .{ "CATWRK", "2" }, .{ "WATLEV", "3" } });
            try d.point("SEAARE", .{ 0.001 * g, 0.008 }, &.{.{ "OBJNAM", if (g < 0) "Western Reach" else "Eastern Reach" }});
        }
    }
    return out;
}

/// A coarse chart over the middle, and a finer one on the middle of its areas and of
/// its contour. So the signs and the numbers of the coarse one move (movesigns.zig).
/// The areas lie over the middle, wholly east of it, and wholly west of it.
fn finer(a: Allocator, p: Place) ![]Draft {
    const out = try a.dupe(Draft, &.{
        try .init(a, p, "TS4MERID.000", 50_000, .{ -0.2, 0.2 }),
        try .init(a, p, "TS5MERID.000", 12_000, .{ -0.02, 0.03 }),
        try .init(a, p, "TS5MERIE.000", 12_000, .{ 0.09, 0.11 }),
        try .init(a, p, "TS5MERIW.000", 12_000, .{ -0.12, -0.1 }),
    });
    for (out, 0..) |*d, i| {
        const h: f64 = if (i == 0) 0.2 else 0.05;
        const ground = (try d.box(-1, -h, 1, h)).?;
        try d.area("M_COVR", &.{ground}, &.{.{ "CATCOV", "1" }});
        try d.area("DEPARE", &.{ground}, &.{ .{ "DRVAL1", "5" }, .{ "DRVAL2", "10" } });
        if (i > 0) continue;
        try d.area("RESARE", &.{(try d.box(-0.07, -0.03, 0.08, -0.01)).?}, &.{.{ "RESTRN", "1" }});
        try d.area("SEAARE", &.{(try d.box(-0.08, 0.01, 0.07, 0.03)).?}, &.{.{ "OBJNAM", "Middle Ground" }});
        try d.area("RESARE", &.{(try d.box(0.085, 0.01, 0.13, 0.03)).?}, &.{.{ "RESTRN", "1" }});
        try d.area("RESARE", &.{(try d.box(-0.16, 0.01, -0.09, 0.03)).?}, &.{.{ "RESTRN", "7" }});
        try d.line("DEPCNT", &.{ .{ -0.15, 0.001 }, .{ -0.05, 0.002 }, .{ 0.05, 0.001 }, .{ 0.18, 0.002 } }, &.{.{ "VALDCO", "10" }});
    }
    return out;
}

/// The library of a scene in `a`.
fn library(a: Allocator, p: Place, kind: Scene, cscl: i32) !Library {
    var cells: [4][]const u8 = undefined;
    var names: [4][]const u8 = undefined;
    const drafts = if (kind == .finer_on_top) try finer(a, p) else try scene(a, p, kind, cscl);
    for (drafts, 0..) |*d, i| {
        cells[i] = try d.b.write(a, null);
        names[i] = d.name;
    }
    return .open(a, cells[0..drafts.len], names[0..drafts.len]);
}

/// The layers without the points on a straight side of an area: a chart that is
/// joined at the meridian keeps two there, and they draw nothing.
fn plain(a: Allocator, bytes: ?[]const u8) ![]mvt.DecodedLayer {
    const layers = try tile57.mlt.decode(a, bytes orelse return &.{});
    for (layers) |l| for (l.features) |*f| {
        if (f.geom_type != .polygon) continue;
        for (f.parts) |*ring| {
            var out = std.ArrayList(mvt.Point).empty;
            for (ring.*, 0..) |q, i| {
                const u = ring.*[(i + ring.len - 1) % ring.len];
                const v = ring.*[(i + 1) % ring.len];
                if ((u.x == q.x and q.x == v.x) or (u.y == q.y and q.y == v.y)) continue;
                try out.append(a, q);
            }
            // The first point of a ring has no meaning.
            var first: usize = 0;
            for (out.items, 0..) |q, i| {
                const b = out.items[first];
                if (q.y < b.y or (q.y == b.y and q.x < b.x)) first = i;
            }
            std.mem.rotate(mvt.Point, out.items, first);
            ring.* = out.items;
        }
    };
    return layers;
}

/// True for a sign of a pattern, such as SNDWAV01P. The grid of a pattern starts at the
/// corner of the world, and a quarter of the world is no whole number of its steps.
fn onPatternGrid(f: mvt.DecodedFeature) bool {
    for (f.properties) |p| if (std.mem.eql(u8, p.key, "symbol_name")) return std.mem.endsWith(u8, p.value.string, "P");
    return false;
}

/// The features of `layers` that are not in `other`. One unit, 1/4096 of a tile, is the
/// step of the grid: a longitude of 180 and one of 90 can round to both sides of it.
fn missing(layers: []const mvt.DecodedLayer, other: []const mvt.DecodedLayer) usize {
    var n: usize = 0;
    for (layers) |l| {
        const same = for (other) |o| {
            if (std.mem.eql(u8, l.name, o.name)) break o.features;
        } else &.{};
        for (l.features) |f| {
            if (onPatternGrid(f)) continue;
            for (same) |g| {
                if (equal(f, g)) break;
            } else n += 1;
        }
    }
    return n;
}

fn equal(f: mvt.DecodedFeature, g: mvt.DecodedFeature) bool {
    if (f.geom_type != g.geom_type or f.parts.len != g.parts.len or f.properties.len != g.properties.len) return false;
    for (f.properties) |p| {
        // The start of a pattern along a line is measured in floats.
        if (std.mem.eql(u8, p.key, "ls_arc0")) continue;
        // A tile has the properties in the order of their first use.
        const q = for (g.properties) |q| {
            if (std.mem.eql(u8, p.key, q.key)) break q;
        } else return false;
        if (std.meta.activeTag(p.value) != std.meta.activeTag(q.value)) return false;
        if (p.value == .string) {
            if (!std.mem.eql(u8, p.value.string, q.value.string)) return false;
        } else if (!std.meta.eql(p.value, q.value)) return false;
    }
    for (f.parts, g.parts) |p, q| {
        if (p.len != q.len) return false;
        for (p, q) |u, v| if (@abs(u.x - v.x) > 1 or @abs(u.y - v.y) > 1) return false;
    }
    return true;
}

/// Compares the tiles around the middle, at each zoom of the library, and gives the
/// number of the features that are in one of the two only.
fn differentTiles(a: Allocator, m: Library, c: Library, composed: bool) !usize {
    var n: usize = 0;
    var seen: usize = 0;
    var z: u8 = 2;
    while (z <= m.src.loop_max) : (z += 1) {
        const row: i64 = tile.tileAt(0, LAT, z).y;
        var y = @max(row - 2, 0);
        while (y <= @min(row + 2, (@as(i64, 1) << @intCast(z)) - 1)) : (y += 1) {
            for ([_]i64{ -2, -1, 0, 1 }) |dx| for (0..if (composed) 1 else m.charts.len) |i| {
                var got: [2][]mvt.DecodedLayer = undefined;
                for ([_]Library{ m, c }, [_]Place{ .meridian, .control }, &got) |l, p, *out| {
                    const x = p.column(z, dx);
                    const bytes: ?[]const u8 = if (composed) (try l.src.tile(a, z, x, @intCast(y))).tile else try l.charts[i].pmtilesReader().?.getTile(a, z, x, @intCast(y));
                    out.* = try plain(a, bytes);
                }
                const d = missing(got[0], got[1]) + missing(got[1], got[0]);
                if (d > 0 and n == 0) std.debug.print("tile {d}, {d} columns from the middle, row {d}: {d} features differ\n", .{ z, dx, y, d });
                n += d;
                for (got[1]) |l| seen += l.features.len;
            };
        }
    }
    // A comparison of nothing says nothing.
    try testing.expect(seen > 20);
    return n;
}

const Taps = struct {
    a: Allocator,
    text: std.ArrayList(u8) = .empty,

    fn hit(ctx: ?*anyopaque, class: [*]const u8, len: usize, _: [*]const u8, _: usize, _: [*]const u8, _: usize) callconv(.c) void {
        const t: *Taps = @ptrCast(@alignCast(ctx.?));
        t.text.print(t.a, "{s},", .{class[0..len]}) catch unreachable;
    }
};

/// The number of the taps on a grid around the middle that name other objects.
fn differentTaps(a: Allocator, m: Library, c: Library, zoom: f64) !usize {
    const px = 360 / (256 * @exp2(zoom));
    var n: usize = 0;
    var iy: f64 = -60;
    while (iy <= 60) : (iy += 6) {
        var ix: f64 = -20;
        while (ix <= 20) : (ix += 4) {
            var got: [2]Taps = .{ .{ .a = a }, .{ .a = a } };
            for ([_]Library{ m, c }, [_]Place{ .meridian, .control }, &got) |l, p, *t| {
                const cb = tile57.render.query.QueryCb{ .ctx = t, .feature = Taps.hit };
                try tile57.compose.queryPoint(l.src, p.lon((ix + 0.3) * px, false), LAT + iy * px, zoom, &.{ .display_other = true }, &cb);
            }
            n += @intFromBool(!std.mem.eql(u8, got[0].text.items, got[1].text.items));
        }
    }
    return n;
}

/// The number of the bytes that differ in two pictures of the middle.
fn differentBytes(a: anytype, b: @TypeOf(a), zoom: f64) !usize {
    const st = Settings{ .display_other = true };
    var got: [2][]u8 = undefined;
    for ([_]@TypeOf(a){ a, b }, [_]Place{ .meridian, .control }, &got) |of, p, *out| out.* = if (@TypeOf(a) == *tile57.Chart)
        try of.renderView(p.middle(), LAT, zoom, VIEW, VIEW, .day, &st, .ppm, null)
    else
        try tile57.compose.renderView(of, p.middle(), LAT, zoom, VIEW, VIEW, .day, &st, .ppm, null);
    defer for (got) |g| tile57.freeBytes(g);
    var n: usize = 0;
    for (got[0], got[1]) |x, y| n += @intFromBool(x != y);
    return n;
}

fn both(a: Allocator, kind: Scene, cscl: i32) ![2]Library {
    tile57.portray.setQuiet(true);
    const c = try library(a, .control, kind, cscl);
    errdefer c.deinit();
    return .{ try library(a, .meridian, kind, cscl), c };
}

test "a chart over the 180th meridian has the tiles of the same chart elsewhere" {
    for ([_]i32{ 12_000, 3_000_000 }) |cscl| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const l = try both(arena.allocator(), .one_chart, cscl);
        defer for (l) |x| x.deinit();
        try testing.expectEqual(0, try differentTiles(arena.allocator(), l[0], l[1], false));
        // The box of the chart goes on past 180, and not around the world.
        const b = l[0].charts[0].bounds() orelse return error.NoBounds;
        try testing.expect(b[0] < 180 and b[2] > 180 and b[2] - b[0] < 30);
    }
}

test "a chart that ends at the 180th meridian has its lights and its edge in the tiles past it" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const l = try both(arena.allocator(), .two_charts, 12_000);
    defer for (l) |x| x.deinit();
    try testing.expectEqual(0, try differentTiles(arena.allocator(), l[0], l[1], false));
}

test "the leg of a light goes on for miles past the 180th meridian" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var l: [2]Library = undefined;
    for ([_]Place{ .control, .meridian }) |p| {
        // The chart is more than one tile of its first zoom from the meridian.
        var d = try Draft.init(a, p, "TS5MERIL.000", 4000, .{ 0.0086, 0.041 });
        const ground = (try d.box(0, -0.02, 1, 0.02)).?;
        try d.area("M_COVR", &.{ground}, &.{.{ "CATCOV", "1" }});
        try d.area("DEPARE", &.{ground}, &.{ .{ "DRVAL1", "5" }, .{ "DRVAL2", "10" } });
        try d.point("LIGHTS", .{ 0.012, 0 }, &.{ .{ "COLOUR", "1" }, .{ "CATLIT", "1" }, .{ "ORIENT", "85" }, .{ "VALNMR", "9" }, .{ "LITCHR", "1" } });
        l[if (p == .meridian) 0 else 1] = try .open(a, &.{try d.b.write(a, null)}, &.{d.name});
    }
    defer for (l) |x| x.deinit();
    // The chart has no ground west of the middle, so this tile has the leg alone.
    const y = tile.tileAt(0, LAT, 16).y;
    for (l, [_]Place{ .meridian, .control }) |x, p| {
        const west = try plain(a, try x.charts[0].pmtilesReader().?.getTile(a, 16, p.column(16, -1), y));
        try testing.expect(west.len > 0);
    }
    try testing.expectEqual(0, try differentTiles(a, l[0], l[1], false));
}

test "the composed tiles and pictures go on over the 180th meridian" {
    for ([_]Scene{ .one_chart, .two_charts }) |kind| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const l = try both(arena.allocator(), kind, 12_000);
        defer for (l) |x| x.deinit();
        try testing.expectEqual(0, try differentTiles(arena.allocator(), l[0], l[1], true));
        // The ground of the charts fills these views. The pattern for no data starts at
        // the corner of the world, so it is another one beside the charts.
        for ([_]f64{ 14, 14.6, 16 }) |zoom| try testing.expectEqual(0, try differentBytes(l[0].src, l[1].src, zoom));
    }
}

test "a tap beside the 180th meridian names the objects on both sides" {
    for ([_]Scene{ .one_chart, .two_charts }) |kind| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const l = try both(arena.allocator(), kind, 12_000);
        defer for (l) |x| x.deinit();
        for ([_]f64{ 9, 14 }) |zoom| try testing.expectEqual(0, try differentTaps(arena.allocator(), l[0], l[1], zoom));
    }
}

test "a chart with no bake is the same over the 180th meridian" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var charts: [2]*tile57.Chart = undefined;
    for ([_]Place{ .meridian, .control }, &charts) |p, *c| {
        const drafts = try scene(a, p, .one_chart, 12_000);
        c.* = try .openBytes(try drafts[0].b.write(a, null), .auto, null);
    }
    defer for (charts) |c| c.deinit();
    try testing.expectEqual(0, try differentBytes(charts[0], charts[1], 14));
}

const Texts = struct {
    const V = tile57.render.vector;
    n: usize = 0,

    fn fill(_: ?*anyopaque, _: *const V.CFeature, _: *const V.CWorldRings, _: V.CColor, _: c_int) callconv(.c) void {}
    fn stroke(_: ?*anyopaque, _: *const V.CFeature, _: *const V.CWorldRings, _: f32, _: f32, _: f32, _: V.CColor) callconv(.c) void {}
    fn symbol(_: ?*anyopaque, _: *const V.CFeature, _: V.CWorldPt, _: *const V.CLocalRings, _: V.CColor, _: c_int, _: f32, _: V.CRotAlign) callconv(.c) void {}
    fn glyphs(_: ?*anyopaque, _: *const V.CFeature, _: V.CWorldPt, _: *const V.CLocalRings, _: V.CColor, _: V.CColor, _: f32, _: V.CRotAlign, _: i32) callconv(.c) void {}
    fn text(ctx: ?*anyopaque, _: *const V.CFeature, _: V.CWorldPt, _: f32, _: f32, _: [*]const u8, _: usize, _: f32, _: f32, _: V.CRotAlign, _: V.CColor, _: V.CColor, _: i32, _: i32) callconv(.c) void {
        const t: *Texts = @ptrCast(@alignCast(ctx.?));
        t.n += 1;
    }
};

test "two names on the two sides of the 180th meridian do not cover each other" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const l = try both(arena.allocator(), .two_charts, 12_000);
    defer for (l) |x| x.deinit();
    const st = Settings{ .display_other = true };
    var texts: [2]Texts = .{ .{}, .{} };
    var quads: [2]usize = undefined;
    for (l, [_]Place{ .meridian, .control }, &texts, &quads) |x, p, *t, *q| {
        const cb = Texts.V.CSurface{ .ctx = t, .fill_area = Texts.fill, .stroke_line = Texts.stroke, .draw_symbol = Texts.symbol, .draw_text = Texts.glyphs, .draw_text_str = Texts.text };
        try tile57.compose.renderLabels(x.src, p.middle(), LAT, 14, 0, VIEW, VIEW, .day, &st, &cb);
        const g = try tile57.compose.renderGpuScene(x.src, p.middle(), LAT, 14, VIEW, VIEW, .day, &st, 1);
        defer g.deinit();
        q.* = g.scene.quads.len;
    }
    try testing.expect(texts[1].n > 0);
    try testing.expectEqual(texts[1].n, texts[0].n);
    try testing.expectEqual(quads[1], quads[0]);
}

test "a real chart that is moved to the 180th meridian has the same tiles and pictures" {
    tile57.portray.setQuiet(true);
    const s57 = tile57.formats.s57;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.Io.Threaded.global_single_threaded.io();
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, "bindings/go/testdata/US5MD1MC.000", a, .unlimited);
    var l: [2]Library = undefined;
    for ([_]Place{ .control, .meridian }) |p| {
        var cell = try s57.parseCell(testing.allocator, bytes);
        defer cell.deinit();
        const b = cell.bounds().?;
        // A whole number of units, and the same latitudes in both places.
        const east: i64 = @intFromFloat(@round((p.middle() - (b[0] + b[2]) / 2) * 1e7));
        const south: i64 = @intFromFloat(@round((LAT - (b[1] + b[3]) / 2) * 1e7));
        for (cell.vectors) |v| {
            for (v.points) |*q| q.* = .{ .lon_e7 = turned(q.lon_e7 + east), .lat_e7 = @intCast(q.lat_e7 + south) };
            for (v.soundings) |*q| q.* = .{ .lon_e7 = turned(q.lon_e7 + east), .lat_e7 = @intCast(q.lat_e7 + south), .depth = q.depth };
        }
        const moved = try enc.writeCell(a, enc.fromReader(&cell), null);
        l[if (p == .meridian) 0 else 1] = try .open(a, &.{moved}, &.{"US5MD1MC.000"});
    }
    defer for (l) |x| x.deinit();
    try testing.expectEqual(0, try differentTiles(a, l[0], l[1], false));
    try testing.expectEqual(0, try differentTiles(a, l[0], l[1], true));
    try testing.expectEqual(0, try differentTaps(a, l[0], l[1], 14));
}

fn turned(lon_e7: i64) i32 {
    return @intCast(if (lon_e7 > 1_800_000_000) lon_e7 - 3_600_000_000 else lon_e7);
}

test "the box of charts at the 180th meridian has west below east, and a place in it is found" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]Scene{ .one_chart, .two_charts }) |kind| {
        const l = try both(a, kind, 12_000);
        defer for (l) |x| x.deinit();
        try testing.expectApproxEqAbs(179.95, l[0].src.bounds[0], 1e-6);
        try testing.expectApproxEqAbs(180.05, l[0].src.bounds[2], 1e-6);
        try testing.expectApproxEqAbs(89.95, l[1].src.bounds[0], 1e-6);
        try testing.expectApproxEqAbs(90.05, l[1].src.bounds[2], 1e-6);
        // Each way to write a longitude finds the chart: a harbor chart goes to
        // zoom 16, and the water around the library has the maximum of the library.
        l[0].src.loop_max = 30;
        for ([_]f64{ -179.98, 179.98, 180.02, -180.02, -180 }) |lon| {
            try testing.expectEqual(16, l[0].src.maxZoomAt(lon, LAT));
            var t = Taps{ .a = a };
            const cb = tile57.render.query.QueryCb{ .ctx = &t, .feature = Taps.hit };
            l[0].src.loop_max = 16;
            defer l[0].src.loop_max = 30;
            try tile57.compose.queryPoint(l[0].src, lon, LAT, 14, &.{}, &cb);
            try testing.expect(std.mem.indexOf(u8, t.text.items, "DEPARE") != null);
        }
        for ([_]f64{ -179.9, 179.9, 180.1, 0 }) |lon| try testing.expectEqual(30, l[0].src.maxZoomAt(lon, LAT));
    }
    // A chart on one side keeps its own longitudes.
    const l = try both(a, .two_charts, 12_000);
    defer for (l) |x| x.deinit();
    for ([_][2]f64{ .{ 179.95, 180 }, .{ -180, -179.95 } }, l[0].charts) |want, c| {
        const b = c.bounds() orelse return error.NoBounds;
        try testing.expectApproxEqAbs(want[0], b[0], 1e-6);
        try testing.expectApproxEqAbs(want[1], b[2], 1e-6);
    }
    // The box from the file alone, as an inventory reads it.
    const drafts = try scene(a, .meridian, .one_chart, 12_000);
    const b = tile57.formats.s57.peekMeta(a, try drafts[0].b.write(a, null)).?.bounds.?;
    try testing.expectApproxEqAbs(179.95, b[0], 1e-6);
    try testing.expectApproxEqAbs(180.05, b[2], 1e-6);
}

test "the run of longitudes of some boxes" {
    const Run = tile57.formats.s57.LonRun;
    const none = std.math.nan(f64);
    for ([_]struct { [3][2]f64, [2]f64 }{
        .{ .{ .{ 179, 180 }, .{ -180, -179 }, .{ none, none } }, .{ 179, 181 } },
        .{ .{ .{ 179.95, 180.05 }, .{ -179.9, -179.8 }, .{ none, none } }, .{ 179.95, 180.2 } },
        .{ .{ .{ 180, 180.05 }, .{ none, none }, .{ none, none } }, .{ -180, -179.95 } },
        .{ .{ .{ -80, -60 }, .{ 5, 10 }, .{ none, none } }, .{ -80, 10 } },
        // A library of the whole world stays one from -180 to 180.
        .{ .{ .{ -10, 10 }, .{ 179, 181 }, .{ none, none } }, .{ -180, 180 } },
        .{ .{ .{ -170, -20 }, .{ -5, 5 }, .{ 20, 170 } }, .{ -170, 170 } },
    }) |c| {
        var run: Run = .{};
        for (c[0]) |b| if (b[0] == b[0]) run.addBox(b[0], b[1]);
        for (c[1], run.ends().?) |want, got| try testing.expectApproxEqAbs(want, got, 1e-9);
    }
    try testing.expectEqual(null, (Run{}).ends());
}

test "a hole in the coverage stays a hole when it is past the 180th meridian" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ll = tile57.formats.s57.LonLat.init;
    const ground = [_]tile57.formats.s57.LonLat{ ll(179, -17), ll(179, -16), ll(-179, -16), ll(-179, -17), ll(179, -17) };
    const hole = [_]tile57.formats.s57.LonLat{ ll(-179.6, -16.6), ll(-179.4, -16.6), ll(-179.4, -16.4), ll(-179.6, -16.4), ll(-179.6, -16.6) };
    const cells = try tile57.compose.toPlaneCells(a, &.{.{ .name = "A", .date = "", .cscl = 12_000, .coverage = &.{&.{ &ground, &hole }}, .bounds = .{ -180, -17, 180, -16 } }});
    var part = try tile57.partition.build(testing.allocator, cells);
    defer part.deinit();
    for ([_]f64{ 179.5, -179.5, -179.8, -179.2, 0 }, [_]f64{ -16.2, -16.5, -16.5, -16.5, -16.5 }, [_]?usize{ 0, null, 0, 0, null }) |lon, lat, owner|
        try testing.expectEqual(owner, part.ownerAt(16, @intFromFloat(lon * 1e7), @intFromFloat(lat * 1e7)));
}

test "a sign that a finer chart moves is right over the 180th meridian" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const l = try both(a, .finer_on_top, 0);
    defer for (l) |x| x.deinit();
    // Without a move the test proves nothing.
    var moves: [2]usize = @splat(0);
    for (l, &moves) |x, *n| for (0..x.charts.len) |i| {
        for (try x.src.signs.?.of(i, 14)) |m| n.* += @intFromBool(!m.stays());
    };
    try testing.expectEqual(12, moves[1]);
    try testing.expectEqual(moves[1], moves[0]);
    // The ground of a chart is cut at the meridian, so the edge of a pattern has a
    // point more there. The signs, the numbers, and the names are all points.
    var seen: usize = 0;
    var z: u8 = 9;
    while (z <= l[0].src.loop_max) : (z += 1) {
        const row: i64 = tile.tileAt(0, LAT, z).y;
        const n = @as(i64, 1) << @intCast(z);
        // The areas go 0.16 degrees to each side, and the finer charts 0.05 up and down.
        const wide = @divFloor(n * 16, 36_000) + 1;
        const high = @divFloor(n * 6, 36_000) + 1;
        var dx = -wide - 1;
        while (dx <= wide) : (dx += 1) {
            var y = row - high;
            while (y <= row + high) : (y += 1) {
                var got: [2][]mvt.DecodedLayer = undefined;
                for (l, [_]Place{ .meridian, .control }, &got) |x, p, *out| {
                    out.* = try plain(a, (try x.src.tile(a, z, p.column(z, dx), @intCast(y))).tile);
                    for (out.*) |*layer| {
                        var points = std.ArrayList(mvt.DecodedFeature).empty;
                        for (layer.features) |f| if (f.geom_type == .point) {
                            try points.append(a, f);
                        } else if (f.geom_type == .linestring) for (f.parts) |part| for (part[1..], part[0 .. part.len - 1]) |q, o| {
                            // No line goes along the meridian.
                            const edge: i32 = if (dx == -1) tile.EXTENT else if (dx == 0) 0 else continue;
                            try testing.expect(o.y == q.y or @abs(q.x - edge) > 1 or @abs(o.x - edge) > 1);
                        };
                        layer.features = points.items;
                        seen += points.items.len;
                    }
                }
                errdefer std.debug.print("tile {d}, {d} columns from the middle, row {d}\n", .{ z, dx, y });
                try testing.expectEqual(0, missing(got[0], got[1]) + missing(got[1], got[0]));
            }
        }
    }
    try testing.expect(seen > 100);
}
