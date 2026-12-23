//! One sign of an area in each view that shows a part of it (tile57#126), in each
//! renderer that knows its view: the calls of the surface, the scene for a GPU,
//! and the picture. The chart has one square area with an entry prohibited sign.

const std = @import("std");
const tile57 = @import("tile57");
const testing = std.testing;
const s57 = tile57.formats.s57;
const Chart = tile57.Chart;
const V = tile57.render.vector;

const west = -76.5;
const east = -76.4;
const south = 38.9;
const north = 39.0;

fn chartBytes(a: std.mem.Allocator) ![]u8 {
    var b = try s57.write.Builder.init(a, .{ .dsnm = "TS5SIGN1.000", .edtn = "1", .updn = "0", .isdt = "20261221", .params = .{ .cscl = 12000 } });
    const cover = [_]s57.write.Point{
        .{ .lon = west - 0.05, .lat = south - 0.05 }, .{ .lon = east + 0.05, .lat = south - 0.05 }, .{ .lon = east + 0.05, .lat = north + 0.05 },
        .{ .lon = west - 0.05, .lat = north + 0.05 }, .{ .lon = west - 0.05, .lat = south - 0.05 },
    };
    const ring = [_]s57.write.Point{
        .{ .lon = west, .lat = south }, .{ .lon = east, .lat = south }, .{ .lon = east, .lat = north },
        .{ .lon = west, .lat = north }, .{ .lon = west, .lat = south },
    };
    _ = try b.area(try b.objectCode("M_COVR"), &.{&cover}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&cover}, &.{
        .{ .code = s57.ATTR_DRVAL1, .value = "20" }, .{ .code = s57.ATTR_DRVAL2, .value = "30" },
    });
    _ = try b.area(try b.objectCode("RESARE"), &.{&ring}, &.{.{ .code = try b.attributeCode("RESTRN"), .value = "7" }});
    return b.write(a, null);
}

/// The signs of the area that a view draws. A tile of the view can have a sign
/// just out of the view, and that one does not count.
const Signs = struct {
    mid: [2]f64,
    rotation: f64,
    n: usize = 0,
    off_area: usize = 0,

    fn fill(_: ?*anyopaque, _: *const V.CFeature, _: *const V.CWorldRings, _: V.CColor, _: c_int) callconv(.c) void {}
    fn stroke(_: ?*anyopaque, _: *const V.CFeature, _: *const V.CWorldRings, _: f32, _: f32, _: f32, _: V.CColor) callconv(.c) void {}
    fn outline(_: ?*anyopaque, _: *const V.CFeature, _: V.CWorldPt, _: *const V.CLocalRings, _: V.CColor, _: c_int, _: f32, _: V.CRotAlign) callconv(.c) void {}
    fn text(_: ?*anyopaque, _: *const V.CFeature, _: V.CWorldPt, _: *const V.CLocalRings, _: V.CColor, _: V.CColor, _: f32, _: V.CRotAlign, _: i32) callconv(.c) void {}
    fn sprite(ctx: ?*anyopaque, _: *const V.CFeature, name: [*]const u8, len: usize, at: V.CWorldPt, _: f32, _: V.CRotAlign, _: f32, _: f32) callconv(.c) void {
        const self: *Signs = @ptrCast(@alignCast(ctx.?));
        if (!std.mem.startsWith(u8, name[0..len], "ENTRES")) return;
        const dx = (at.x - self.mid[0]) * px;
        const dy = (at.y - self.mid[1]) * px;
        const x = dx * @cos(self.rotation) - dy * @sin(self.rotation);
        const y = dx * @sin(self.rotation) + dy * @cos(self.rotation);
        if (@abs(x) > size / 2 or @abs(y) > size / 2) return;
        self.n += 1;
        const lo = tile57.tile.lonLatToWorld(west, north);
        const hi = tile57.tile.lonLatToWorld(east, south);
        if (at.x < lo[0] or at.x > hi[0] or at.y < lo[1] or at.y > hi[1]) self.off_area += 1;
    }
};

const size = 512;
const zoom = 15;
const px = 256.0 * 32768.0;

fn inView(c: *Chart, lon: f64, lat: f64, rotation: f64) !usize {
    var s = Signs{ .mid = tile57.tile.lonLatToWorld(lon, lat), .rotation = rotation };
    const cb = V.CSurface{ .ctx = &s, .fill_area = Signs.fill, .stroke_line = Signs.stroke, .draw_symbol = Signs.outline, .draw_text = Signs.text, .draw_sprite = Signs.sprite };
    try c.renderSurfaceView(lon, lat, zoom, rotation, size, size, .day, &.{}, &cb);
    try testing.expectEqual(0, s.off_area);
    return s.n;
}

/// The places of the upright signs of a scene. The signs of the limit of the area
/// turn with the chart, so they are not in it.
fn upright(quads: []const tile57.render.gpu.Quad) usize {
    var n: usize = 0;
    for (quads, 0..) |q, i| {
        if (q.map_align != 0) continue;
        for (quads[0..i]) |o| {
            if (o.map_align == 0 and o.x == q.x and o.y == q.y) break;
        } else n += 1;
    }
    return n;
}

test "each corner of an area that is larger than the view has the sign of the area" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = try chartBytes(a);
    const live = try Chart.openBytes(bytes, .auto, null);
    defer live.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.Io.Threaded.global_single_threaded.io();
    try tmp.dir.writeFile(io, .{ .sub_path = "TS5SIGN1.000", .data = bytes });
    const path = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &tmp.sub_path, "TS5SIGN1.000" });
    const archive = (try tile57.bake.chartBytes(path, null)) orelse return error.NoArchive;
    defer tile57.freeBytes(archive);
    const baked = try Chart.openBytes(archive, .auto, null);
    defer baked.deinit();
    for ([_]*Chart{ live, baked }) |c| {
        for ([_][2]f64{ .{ west, north }, .{ east, north }, .{ east, south }, .{ west, south } }) |corner| {
            try testing.expectEqual(1, try inView(c, corner[0], corner[1], 0));
            try testing.expectEqual(1, try inView(c, corner[0], corner[1], 0.7));
            const scene = try c.renderGpuScene(corner[0], corner[1], zoom, size, size, .day, &.{}, 1);
            defer scene.deinit();
            try testing.expectEqual(1, upright(scene.scene.quads));
        }
        // Far from the area there is none.
        try testing.expectEqual(0, try inView(c, west - 0.03, north, 0));
        // A pan over the area: one sign at each step, and never two.
        var lon: f64 = west;
        while (lon <= east) : (lon += 0.0021) try testing.expectEqual(1, try inView(c, lon, 38.93 + (lon - west) / 3, 0));
    }
    // The picture of the baked chart has the sign where the picture of the live one
    // has it. The rest can differ: a line has a seam at the border of two tiles.
    const p1 = try live.renderView(west, north, zoom, size, size, .day, &.{}, .ppm, null);
    defer tile57.freeBytes(p1);
    const p2 = try baked.renderView(west, north, zoom, size, size, .day, &.{}, .ppm, null);
    defer tile57.freeBytes(p2);
    const header = p1.len - size * size * 3;
    const ground = p1[header..][(300 * size + 300) * 3 ..][0..3];
    var ink: usize = 0;
    for (300..400) |y| for (300..400) |x| {
        const at = header + (y * size + x) * 3;
        try testing.expectEqualSlices(u8, p1[at..][0..3], p2[at..][0..3]);
        if (!std.mem.eql(u8, ground, p1[at..][0..3])) ink += 1;
    };
    try testing.expect(ink > 100);
}
