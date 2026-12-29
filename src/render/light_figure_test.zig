//! The figures of a light keep their size on the screen: the ring, the arcs, and
//! the legs of a baked tile and of a live chart, in each drawing. A view
//! stretches a tile, and it gets one light from more than one tile.

const std = @import("std");
const s57 = @import("s57");
const scene = @import("scene");
const render = @import("render");
const tiles = @import("tiles");
const colorprofile_registry = @import("colorprofile_registry");

const rs = render.surface;
const testing = std.testing;
const PX_PER_MM = render.sndfrm.PX_PER_MM;

/// A light with a ring of 26 mm, a dashed leg of 25 mm to the east, and a leg of
/// one mile on the ground to the north.
const STREAM = "ViewingGroup:27070;DrawingPriority:24;DisplayPlane:UnderRadar;" ++
    "ArcByRadius:0,0,26,0,360;AugmentedPath:LocalCRS,GeographicCRS,LocalCRS;" ++
    "LineStyle:_simple_,,1.28,CHBLK;LineInstruction:_simple_;" ++
    "LineStyle:_simple_,,0.64,LITRD;LineInstruction:_simple_;ClearGeometry;" ++
    "AugmentedRay:GeographicCRS,90,LocalCRS,25;Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHBLK;LineInstruction:_simple_;ClearGeometry;" ++
    "AugmentedRay:GeographicCRS,0,GeographicCRS,1852;LineInstruction:_simple_";

const Z = 14;
const X = 4710;
const Y = 6262;

const Chart = struct {
    cell: s57.Cell,
    streams: [1]?[]const u8 = .{STREAM},

    /// The light at (px, py) of tile X/Y, in tile units.
    fn init(a: std.mem.Allocator, px: f64, py: f64) !Chart {
        const ll = tiles.tile.tileToLonLat(px, py, Z, X, Y, tiles.tile.EXTENT);
        const refs = try a.dupe(s57.SpatialRef, &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }});
        const feats = try a.dupe(s57.Feature, &.{.{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 75, .refs = refs }});
        var c = Chart{ .cell = .{
            .params = .{ .cscl = 20_000 },
            .vectors = &.{},
            .features = feats,
            .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
            .edges = std.AutoHashMap(u32, usize).init(a),
            .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
            .arena = std.heap.ArenaAllocator.init(a),
        } };
        try c.cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(ll[0], ll[1]));
        return c;
    }

    fn ref(c: *Chart) scene.CellRef {
        return .{ .cell = &c.cell, .portrayal = &c.streams };
    }

    fn baked(c: *Chart, a: std.mem.Allocator, x: u32, y: u32) ![]const tiles.mvt.DecodedLayer {
        return tiles.mlt.decode(a, try scene.encodeTile(a, a, &.{c.ref()}, Z, x, y, .mlt, false));
    }

    /// Draw a tile: from the rules, or from its baked form.
    fn draw(c: *Chart, a: std.mem.Allocator, surf: rs.Surface, live: bool, x: u32, y: u32) !void {
        if (live) return scene.appendTile(surf, a, &.{c.ref()}, Z, x, y, false);
        return scene.replayTile(a, surf, try c.baked(a, x, y));
    }
};

fn hypot(x: f64, y: f64) f64 {
    return std.math.hypot(x, y);
}

/// The points of a drawing farthest from the light, and the number of its
/// figures. In screen pixels.
const Found = struct {
    ring: f64 = 0,
    leg: f64 = 0,
    figures: usize = 0,

    fn check(f: Found, scale: f64) !void {
        // The outside of the ring is half a line past 26 mm, and the last mark of
        // the leg is at the end of its 25 mm.
        try testing.expectApproxEqAbs((26 + 0.64) * PX_PER_MM * scale, f.ring, 0.05);
        try testing.expectApproxEqAbs(25 * PX_PER_MM * scale, f.leg, 0.05);
        try testing.expectEqual(@as(usize, 3), f.figures);
    }
};

test "a picture draws a light figure at its size, at each zoom and symbol size" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try render.resolve.Colors.init(a, colorprofile_registry.entries[0].bytes);
    // In the tile, and past the edge of a tile that a view has.
    for ([_][2]f64{ .{ 2048, 2048 }, .{ 100, 2048 }, .{ -100, 4200 } }) |at| {
        var chart = try Chart.init(a, at[0], at[1]);
        for ([_]bool{ true, false }) |live| for ([_]f64{ 1, 1.5, 3.65 }) |size| for ([_][2]f64{ .{ Z - 0.5, 1 }, .{ Z, 1 }, .{ Z + 0.4, 1 }, .{ Z, 4 } }) |view| {
            const settings = render.resolve.Settings{ .size_scale = size, .display_other = true };
            // A view between two zooms, and one past the deepest tiles of a chart.
            const px: f32 = @floatCast(256 * @exp2(view[0] - Z));
            var ps = render.pixel.PixelSurface.initView(a, &colors, .day, &settings, view[0], 0, 512, 512, px, tiles.tile.EXTENT);
            ps.zoom_stretch = @exp2(view[0] - Z);
            ps.setStretch(@floatCast(view[1]));
            const px_per_tile = px * @as(f32, @floatCast(view[1]));
            const surf = ps.asSurface();
            try surf.beginScene(Z);
            // The four tiles around the corner, as a view has them.
            for ([_][2]i32{ .{ 0, 0 }, .{ -1, 0 }, .{ 0, 1 }, .{ -1, 1 } }) |d| {
                const dx: f32 = @floatFromInt(d[0]);
                const dy: f32 = @floatFromInt(d[1]);
                ps.setOrigin(dx * px_per_tile, dy * px_per_tile);
                try chart.draw(a, surf, live, @intCast(X + d[0]), @intCast(Y + d[1]));
            }
            const lx = at[0] / tiles.tile.EXTENT * px_per_tile;
            const ly = at[1] / tiles.tile.EXTENT * px_per_tile;
            var found = Found{};
            for (ps.ops.items) |op| switch (op.kind) {
                .fill => |f| {
                    found.figures += 1;
                    for (f.rings) |ring| for (ring) |p| {
                        const far = hypot(p.x - lx, p.y - ly);
                        if (f.rings.len == 2) found.ring = @max(found.ring, far) else found.leg = @max(found.leg, p.x - lx);
                    };
                },
                else => {},
            };
            try found.check(size);
        };
    }
}

test "a tile has the figures of a light up to one tile away" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try render.resolve.Colors.init(a, colorprofile_registry.entries[0].bytes);
    for ([_]struct { f64, usize }{ .{ -0.9, 3 }, .{ 1.9, 3 }, .{ -1.1, 0 } }) |case| for ([_]bool{ true, false }) |live| {
        var chart = try Chart.init(a, case[0] * tiles.tile.EXTENT, 2048);
        const settings = render.resolve.Settings{ .size_scale = 2.5, .display_other = true };
        var ps = render.pixel.PixelSurface.initView(a, &colors, .day, &settings, Z, 0, 256, 256, 256, tiles.tile.EXTENT);
        ps.zoom_stretch = 1;
        const surf = ps.asSurface();
        try surf.beginScene(Z);
        try chart.draw(a, surf, live, X, Y);
        try testing.expectEqual(case[1], ps.ops.items.len);
    };
}

test "the callback and the GPU drawings give a light figure a fixed size at the light" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try render.resolve.Colors.init(a, colorprofile_registry.entries[0].bytes);
    var chart = try Chart.init(a, 100, 2048);

    const Rec = struct {
        found: Found = .{},
        fn onSymbol(ctx: ?*anyopaque, _: *const render.vector.CFeature, _: render.vector.CWorldPt, r: *const render.vector.CLocalRings, _: render.vector.CColor, _: c_int, _: f32, alignment: render.vector.CRotAlign) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            if (alignment != .map) return; // a figure turns with the chart
            self.found.figures += 1;
            for (r.pts[0..r.n]) |p| {
                if (r.ring_count == 2) self.found.ring = @max(self.found.ring, hypot(p.x, p.y)) else self.found.leg = @max(self.found.leg, p.x);
            }
        }
        fn noFill(_: ?*anyopaque, _: *const render.vector.CFeature, _: *const render.vector.CWorldRings, _: render.vector.CColor, _: c_int) callconv(.c) void {}
        fn noStroke(_: ?*anyopaque, _: *const render.vector.CFeature, _: *const render.vector.CWorldRings, _: f32, _: f32, _: f32, _: render.vector.CColor) callconv(.c) void {}
        fn noText(_: ?*anyopaque, _: *const render.vector.CFeature, _: render.vector.CWorldPt, _: *const render.vector.CLocalRings, _: render.vector.CColor, _: render.vector.CColor, _: f32, _: render.vector.CRotAlign, _: i32) callconv(.c) void {}
    };
    for ([_]bool{ true, false }) |live| for ([_]f64{ 1, 1.5 }) |size| {
        const settings = render.resolve.Settings{ .size_scale = size, .display_other = true };
        var rec = Rec{};
        const cb = render.vector.CSurface{ .ctx = &rec, .fill_area = Rec.noFill, .stroke_line = Rec.noStroke, .draw_symbol = Rec.onSymbol, .draw_text = Rec.noText };
        var vs = render.vector.VectorSurface.init(a, &colors, .day, &settings, &cb);
        const surf = vs.asSurface();
        try surf.beginScene(Z);
        for ([_]u32{ X, X - 1 }) |x| {
            vs.setTile(Z, x, Y);
            try chart.draw(a, surf, live, x, Y);
        }
        _ = try surf.endScene(a);
        try rec.found.check(size);

        var gs = try render.gpu.GpuSurface.init(a, &colors, .day, &settings, Z);
        defer gs.deinit();
        for ([_]u32{ X, X - 1 }) |x| {
            gs.setTile(Z, x, Y);
            try chart.draw(a, gs.asSurface(), live, x, Y);
        }
        const out = try gs.build(a);
        var far: f64 = 0;
        for (out.vertices) |v| if (v.map_align != 0) {
            far = @max(far, hypot(v.ox, v.oy));
        };
        try testing.expectApproxEqAbs((26 + 0.64) * PX_PER_MM * size, far, 0.05);
    };
}

test "the query answers on a light figure at the size of the view" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var chart = try Chart.init(a, 100, 2048);
    const layers = try chart.baked(a, X, Y);
    const Hits = struct {
        var n: usize = 0;
        fn feature(_: *anyopaque, _: *const rs.FeatureMeta, _: render.query.Parts) void {
            n += 1;
        }
    };
    // 26 mm at 45 degrees, where no leg is.
    const mm = 26 * PX_PER_MM * @sqrt(0.5);
    for ([_]f64{ Z, Z + 0.4, Z + 2 }) |zoom| for ([_]f64{ 1, 0.5, 2 }) |part| {
        const units = render.query.unitsPerPx(tiles.tile.EXTENT, Z, zoom);
        var q = render.query.QuerySurface{
            .qx = 100 + mm * units * part,
            .qy = 2048 - mm * units * part,
            .radius = 4 * units,
            .scale = .all,
            .units_per_px = units,
            .hits = .{ .ctx = &chart, .feature = Hits.feature },
        };
        Hits.n = 0;
        try scene.replayTile(a, q.asSurface(), layers);
        try testing.expectEqual(@as(usize, if (part == 1) 2 else 0), Hits.n);
    };
}

test "the query answers on the lines of a light figure for a map with a style" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var chart = try Chart.init(a, 100, 2048);
    const layers = try chart.baked(a, X, Y);
    const Hits = struct {
        var n: usize = 0;
        fn feature(_: *anyopaque, _: *const rs.FeatureMeta, _: render.query.Parts) void {
            n += 1;
        }
    };
    // 26 mm at 45 degrees on a tile of 512 px. The line is stretched with the tile, so it
    // stays at the same place of the tile. The figure is there only at that size.
    const at = 26 * PX_PER_MM * @sqrt(0.5) * tiles.tile.EXTENT / 512.0;
    for ([_]f64{ Z + 0.4, Z + 1, Z + 1.5 }) |zoom| for ([_]bool{ true, false }) |lines| {
        const units = render.query.unitsPerPx(tiles.tile.EXTENT, Z, zoom);
        var q = render.query.QuerySurface{
            .qx = 100 + at,
            .qy = 2048 - at,
            .radius = 4 * units,
            .scale = .all,
            .units_per_px = units,
            .figure_lines = lines,
            .hits = .{ .ctx = &chart, .feature = Hits.feature },
        };
        Hits.n = 0;
        try scene.replayTile(a, q.asSurface(), layers);
        try testing.expectEqual(@as(usize, if (lines or zoom == Z + 1) 2 else 0), Hits.n);
    };
}

test "a tile keeps the lines of the figures for a style, with a mark" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var chart = try Chart.init(a, 2048, 2048);
    var marked: usize = 0;
    var ground: usize = 0;
    var points: usize = 0;
    for (try chart.baked(a, X, Y)) |layer| for (layer.features) |f| {
        if (std.mem.eql(u8, layer.name, "light_figures")) points += 1;
        if (!std.mem.eql(u8, layer.name, "lines")) continue;
        const mark = for (f.properties) |p| {
            if (std.mem.eql(u8, p.key, "figure")) break true;
        } else false;
        // The leg of one mile is ground, so each drawing uses its line.
        if (mark) marked += 1 else ground += 1;
    };
    try testing.expectEqual([3]usize{ 3, 1, 3 }, .{ marked, ground, points });
}
