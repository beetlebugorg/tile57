//! The symbols of the areas at the limit of a chart, from the S-57 records to
//! the tiles: each symbol is in the tiles of a zoom one time, and its pivot and
//! its drawing are on ground that the chart covers.

const std = @import("std");
const s57 = @import("s57");
const portray = @import("portray");
const scene = @import("scene");
const tiles = @import("tiles");
const tile = tiles.tile;

const W = -72.60;
const S = 41.10;
const E = -72.30;
const N = 41.40;

fn box(b: *s57.write.Builder, class: []const u8, w: f64, s: f64, e: f64, n: f64, attrs: []const s57.Attr) !void {
    _ = try b.area(try b.objectCode(class), &.{&.{
        .{ .lon = w, .lat = s }, .{ .lon = e, .lat = s }, .{ .lon = e, .lat = n },
        .{ .lon = w, .lat = n }, .{ .lon = w, .lat = s },
    }}, attrs);
}

/// The middle of CTNARE51 (the circle of its drawing), in mm from the pivot.
const MIDDLE = [2]f64{ -12.88, 10.97 };

/// The caution areas: at each side and corner, in the middle, and past the south
/// limit of the chart.
const areas = [_][4]f64{
    .{ W + 0.10, S, W + 0.101, S + 0.001 },
    .{ W, S, W + 0.002, S + 0.002 },
    .{ E - 0.002, S, E, S + 0.002 },
    .{ W, N - 0.002, W + 0.002, N },
    .{ E - 0.002, N - 0.002, E, N },
    .{ W, S + 0.15, W + 0.001, S + 0.151 },
    .{ W + 0.14, S + 0.14, W + 0.16, S + 0.16 },
    .{ W + 0.20, S - 0.30, W + 0.22, S + 0.02 },
};

test "the symbols of the areas at the limit of a chart are on covered ground" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try s57.write.Builder.init(std.testing.allocator, .{ .dsnm = "TEST03.000", .isdt = "20261222", .params = .{ .cscl = 45000 } });
    defer b.deinit();
    try box(&b, "M_COVR", W, S, E, N, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    for (areas) |r| try box(&b, "CTNARE", r[0], r[1], r[2], r[3], &.{});
    var cell = try s57.parseCell(std.testing.allocator, try s57.write.writeCell(a, b.cell(), null));
    defer cell.deinit();
    const cp = try portray.portrayCellVariants(a, &cell, "");

    // The baker keeps the boxes, the label points, and the offsets. A chart that
    // is open keeps the boxes only, and the live path keeps none of them. They
    // give the same symbols.
    const geo = try scene.buildGeoCache(a, &cell);
    const boxed = scene.CellRef{ .cell = &cell, .portrayal = cp.base, .geo = geo, .feat_bbox = try scene.buildFeatBBox(a, &cell, geo) };
    const live = scene.CellRef{ .cell = &cell, .portrayal = cp.base };
    const labels = try scene.buildLabelCache(a, &cell, geo, cp.base);
    const offsets = try scene.buildSymbolOffsets(a, &cell, &.{ cp.base, cp.plain, cp.simplified });

    var moved: usize = 0;
    for (11..18) |zoom| {
        const z: u8 = @intCast(zoom);
        cell.label_cache = labels;
        cell.symbol_offsets = offsets;
        const from_bake = try cautions(a, &boxed, z);
        cell.label_cache = null;
        cell.symbol_offsets = null;
        errdefer std.debug.print("zoom {d}: {d} symbols\n", .{ z, from_bake.len });
        try std.testing.expectEqual(areas.len, from_bake.len);
        try std.testing.expectEqualSlices([2]f64, from_bake, try cautions(a, &boxed, z));
        try std.testing.expectEqualSlices([2]f64, from_bake, try cautions(a, &live, z));

        // The size of 1 mm in the web-mercator square, at the scale of a tile.
        const mm = 100.0 * @import("render").sndfrm.SYMBOL_SCALE / 256.0 / @as(f64, @floatFromInt(@as(u32, 1) << @intCast(z)));
        const nw = tile.lonLatToWorld(W, N);
        const se = tile.lonLatToWorld(E, S);
        for (from_bake) |p| for ([_]f64{ 0, 0.5, 1, 1.4 }) |k| {
            const x = p[0] + k * MIDDLE[0] * mm;
            const y = p[1] + k * MIDDLE[1] * mm;
            errdefer std.debug.print("zoom {d}: pivot {d} {d}, stretch {d}\n", .{ z, p[0], p[1], k });
            // A tile has 4,096 units.
            const unit = 1.0 / 4096.0 / @as(f64, @floatFromInt(@as(u32, 1) << @intCast(z)));
            try std.testing.expect(x >= nw[0] - unit and x <= se[0] + unit and y >= nw[1] - unit and y <= se[1] + unit);
        };
        // Control: the area in the middle of the chart keeps its place.
        const mid = tile.lonLatToWorld(W + 0.15, S + 0.15);
        for (from_bake) |p| {
            if (std.math.hypot(p[0] - mid[0], p[1] - mid[1]) < mm) moved += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 7), moved);
}

/// The places of the caution symbols in all tiles of a zoom, in order.
fn cautions(a: std.mem.Allocator, ref: *const scene.CellRef, z: u8) ![]const [2]f64 {
    const n: f64 = @floatFromInt(@as(u32, 1) << @intCast(z));
    const first = tile.tileAt(W - 0.05, N + 0.05, z);
    const last = tile.tileAt(E + 0.05, S - 0.35, z);
    var out = std.ArrayList([2]f64).empty;
    // The tiles that an area or its symbol can be in, and not the empty ones.
    for (first.y..last.y + 1) |ty| for (first.x..last.x + 1) |tx| {
        const tb = tile.tileBoundsLonLat(z, @intCast(tx), @intCast(ty));
        const mx = tb[2] - tb[0];
        const my = tb[3] - tb[1];
        const wanted = for (areas) |r| {
            if (r[0] < tb[2] + mx and r[2] > tb[0] - mx and r[1] < tb[3] + my and r[3] > tb[1] - my) break true;
        } else false;
        if (!wanted) continue;
        const bytes = try scene.encodeTile(a, a, &.{ref.*}, z, @intCast(tx), @intCast(ty), .mlt, false);
        for (try tiles.mlt.decode(a, bytes)) |layer| {
            if (!std.mem.startsWith(u8, layer.name, "point_symbols")) continue;
            for (layer.features) |f| for (f.properties) |p| {
                if (!std.mem.eql(u8, p.key, "symbol_name") or !std.mem.eql(u8, p.value.string, "CTNARE51")) continue;
                const at = f.parts[0][0];
                try out.append(a, .{
                    (@as(f64, @floatFromInt(tx)) + @as(f64, @floatFromInt(at.x)) / 4096.0) / n,
                    (@as(f64, @floatFromInt(ty)) + @as(f64, @floatFromInt(at.y)) / 4096.0) / n,
                });
            };
        }
    };
    return out.items;
}
