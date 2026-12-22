//! The shades of the depth areas of a baked tile against the rules. The rules
//! (S-101 SEABED01) run on a chart with the contours of a mariner, and the
//! color that they give to each depth area is the reference. A tile is baked
//! one time for all settings, and a surface selects the color again from the
//! depths of the area in the tile. The two must agree for each contour.

const std = @import("std");
const s57 = @import("s57");
const portray = @import("portray");
const scene = @import("scene");
const render = @import("render");
const tiles = @import("tiles");

const rs = render.surface;
const Settings = render.resolve.Settings;
const Shades = std.ArrayList([]const u8);

/// A surface that keeps one text for each fill of a depth area. With `rules`,
/// the color is the one of the instruction. Without it, the color is the one
/// that a render surface selects (pixel.zig fillArea).
const Recorder = struct {
    a: std.mem.Allocator,
    m: *const Settings,
    rules: bool,
    safety: ?f64 = null,
    shades: Shades = .empty,

    const vtable = rs.Surface.VTable{
        .beginScene = beginScene,
        .beginFeature = beginFeature,
        .fillArea = fillArea,
        .fillPattern = fillPattern,
        .strokeLine = strokeLine,
        .drawSymbol = drawSymbol,
        .drawSounding = drawSounding,
        .drawText = drawText,
        .endFeature = endFeature,
        .endScene = endScene,
        .set_contour_ladder = setContourLadder,
    };

    fn asSurface(self: *Recorder) rs.Surface {
        return .{ .ptr = self, .vtable = &vtable };
    }
    fn setContourLadder(ctx: *anyopaque, ladder: []const f64) void {
        const self: *Recorder = @ptrCast(@alignCast(ctx));
        self.safety = rs.Surface.effectiveSafety(self.m.safety_contour, ladder);
    }
    fn beginScene(_: *anyopaque, _: u8) rs.Error!void {}
    fn beginFeature(_: *anyopaque, _: *const rs.FeatureMeta) rs.Error!void {}
    fn fillArea(ctx: *anyopaque, token: []const u8, _: []const []const rs.TilePoint, depth: ?rs.DepthRange) rs.Error!void {
        const self: *Recorder = @ptrCast(@alignCast(ctx));
        const d = depth orelse return;
        var m = self.m.*;
        if (self.safety) |v| m.safety_contour = v;
        const shade = if (self.rules) rs.fillToken(token).name else render.resolve.seabedToken(d, &m);
        try self.shades.append(self.a, try std.fmt.allocPrint(self.a, "{d:.1} m: {s}", .{ d.d1, shade }));
    }
    fn fillPattern(_: *anyopaque, _: []const u8, _: []const []const rs.TilePoint) rs.Error!void {}
    fn strokeLine(_: *anyopaque, _: []const u8, _: f64, _: rs.Dash, _: []const []const rs.TilePoint, _: ?f64) rs.Error!void {}
    fn drawSymbol(_: *anyopaque, _: []const u8, _: rs.TilePoint, _: f64, _: f64, _: bool, _: rs.SymbolPlacement, _: ?f64) rs.Error!void {}
    fn drawSounding(_: *anyopaque, _: f64, _: bool, _: bool, _: rs.TilePoint) rs.Error!void {}
    fn drawText(_: *anyopaque, _: []const u8, _: *const rs.TextStyle, _: rs.TilePoint) rs.Error!void {}
    fn endFeature(_: *anyopaque) rs.Error!void {}
    fn endScene(_: *anyopaque, out: std.mem.Allocator) rs.Error![]u8 {
        return out.alloc(u8, 0);
    }

    fn sorted(self: *Recorder) Shades {
        std.mem.sort([]const u8, self.shades.items, {}, struct {
            fn less(_: void, l: []const u8, r: []const u8) bool {
                return std.mem.lessThan(u8, l, r);
            }
        }.less);
        return self.shades;
    }
};

/// The number of areas of depthChart that have a shade of a depth.
const areas_in_chart = 9;

/// Depth areas side by side, with the depths of a chart in fathoms, two
/// dredged areas, and areas with a part of their depths or none. A dredged
/// area has no DRVAL2.
fn depthChart(gpa: std.mem.Allocator) !s57.write.Builder {
    var b = try s57.write.Builder.init(gpa, .{ .dsnm = "TEST02.000", .isdt = "20261222", .params = .{ .cscl = 52000 } });
    errdefer b.deinit();
    const drval1 = try b.attributeCode("DRVAL1");
    const drval2 = try b.attributeCode("DRVAL2");
    const areas = [_]struct { class: []const u8, d1: ?[]const u8, d2: ?[]const u8 }{
        .{ .class = "DEPARE", .d1 = "0", .d2 = "1.8" },
        .{ .class = "DEPARE", .d1 = "1.8", .d2 = "3.6" },
        .{ .class = "DEPARE", .d1 = "3.6", .d2 = "5.4" },
        .{ .class = "DEPARE", .d1 = "5.4", .d2 = "9.1" },
        .{ .class = "DEPARE", .d1 = "9.1", .d2 = "18.2" },
        .{ .class = "DRGARE", .d1 = "5", .d2 = null },
        .{ .class = "DRGARE", .d1 = "8.1", .d2 = null },
        .{ .class = "DEPARE", .d1 = null, .d2 = "3" },
        .{ .class = "DRGARE", .d1 = null, .d2 = null },
        // No survey: the rules give it no shade of a depth.
        .{ .class = "DEPARE", .d1 = null, .d2 = null },
    };
    for (areas, 0..) |area, i| {
        const w = -76.50 + 0.01 * @as(f64, @floatFromInt(i));
        var attrs: [2]s57.Attr = undefined;
        var n: usize = 0;
        if (area.d1) |d1| {
            attrs[n] = .{ .code = drval1, .value = d1 };
            n += 1;
        }
        if (area.d2) |d2| {
            attrs[n] = .{ .code = drval2, .value = d2 };
            n += 1;
        }
        _ = try b.area(try b.objectCode(area.class), &.{&.{
            .{ .lon = w, .lat = 38.90 },        .{ .lon = w + 0.01, .lat = 38.90 },
            .{ .lon = w + 0.01, .lat = 38.96 }, .{ .lon = w, .lat = 38.96 },
            .{ .lon = w, .lat = 38.90 },
        }}, attrs[0..n]);
    }
    return b;
}

test "the depth areas of a tile have the shades of the rules for each contour" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try depthChart(std.testing.allocator);
    defer b.deinit();
    var cell = try s57.parseCell(std.testing.allocator, try s57.write.writeCell(a, b.cell(), null));
    defer cell.deinit();
    // A tile that has the whole chart.
    const z = 9;
    const at = tiles.tile.tileAt(-76.47, 38.93, z);
    const cp = try portray.portrayCellVariants(a, &cell, "");
    const ref = [_]scene.CellRef{.{ .cell = &cell, .portrayal = cp.base, .portrayal_plain = cp.plain, .portrayal_simplified = cp.simplified, .dangers = cp.dangers }};
    const mlt = try tiles.mlt.decode(a, try scene.encodeTile(a, a, &ref, z, at.x, at.y, .mlt, false));
    const mvt = try tiles.mvt.decode(a, try scene.encodeTile(a, a, &ref, z, at.x, at.y, .mvt, false));

    var safe: usize = 0;
    // Each depth of the chart, and values between them.
    const contours = [_]f64{ 0, 1, 1.8, 2, 3.6, 4, 5, 5.2, 5.4, 7, 8.1, 9.1, 10, 18.2, 30 };
    for (contours) |safety| for (contours) |other| for ([_]bool{ false, true }) |four| {
        const m = Settings{
            .safety_contour = safety,
            .shallow_contour = @min(other, safety),
            .deep_contour = @max(other, safety),
            .four_shade_water = four,
        };
        const streams = try portray.portrayCellWith(a, &cell, "", .{
            .safety_contour = m.safety_contour,
            .shallow_contour = m.shallow_contour,
            .deep_contour = m.deep_contour,
            .four_shades = four,
        });
        var rules = Recorder{ .a = a, .m = &m, .rules = true };
        try scene.appendTile(rules.asSurface(), a, &.{.{ .cell = &cell, .portrayal = streams }}, z, at.x, at.y, false);
        const want = rules.sorted();
        try std.testing.expectEqual(@as(usize, areas_in_chart), want.items.len);
        for (want.items) |shade| safe += @intFromBool(std.mem.endsWith(u8, shade, "DEPDW") or std.mem.endsWith(u8, shade, "DEPMD"));
        for ([_][]const tiles.mvt.DecodedLayer{ mlt, mvt }) |layers| {
            var tile = Recorder{ .a = a, .m = &m, .rules = false };
            try scene.replayTile(a, tile.asSurface(), layers);
            const got = tile.sorted();
            errdefer std.debug.print("safety {d}, shallow {d}, deep {d}, four shades {}\n", .{ m.safety_contour, m.shallow_contour, m.deep_contour, four });
            try std.testing.expectEqual(want.items.len, got.items.len);
            for (want.items, got.items) |w, g| try std.testing.expectEqualStrings(w, g);
        }
    };
    // Control: the comparison has safe water.
    try std.testing.expect(safe > 500);
}
