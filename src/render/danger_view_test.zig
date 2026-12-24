//! The dangers of a baked tile against the rules. The rules run on a chart with
//! the settings of a mariner, and the marks that they give are the reference. A
//! tile is baked one time for all settings, and the marks that the display gates
//! leave of it must be the same marks, for each setting.

const std = @import("std");
const s57 = @import("s57");
const portray = @import("portray");
const scene = @import("scene");
const render = @import("render");
const tiles = @import("tiles");

const rs = render.surface;
const Settings = render.resolve.Settings;
const Marks = std.ArrayList([]const u8);

/// A surface that keeps one text for each mark of a danger that the settings
/// show.
const Recorder = struct {
    a: std.mem.Allocator,
    m: *const Settings,
    zoom: f64,
    cur: rs.FeatureMeta = .{},
    marks: Marks = .empty,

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
    };

    fn asSurface(self: *Recorder) rs.Surface {
        return .{ .ptr = self, .vtable = &vtable };
    }
    fn mark(ctx: *anyopaque, name: ?[]const u8, comptime fmt: []const u8, args: anytype) rs.Error!void {
        const self: *Recorder = @ptrCast(@alignCast(ctx));
        if (!rs.Danger.isClass(self.cur.class)) return;
        if (!render.resolve.visible(&self.cur, name, .at(self.zoom, 0), self.m)) return;
        try self.marks.append(self.a, try std.fmt.allocPrint(self.a, fmt, args));
    }
    fn beginScene(_: *anyopaque, _: u8) rs.Error!void {}
    fn beginFeature(ctx: *anyopaque, meta: *const rs.FeatureMeta) rs.Error!void {
        const self: *Recorder = @ptrCast(@alignCast(ctx));
        self.cur = meta.*;
    }
    fn fillArea(ctx: *anyopaque, token: []const u8, _: []const []const rs.TilePoint, _: ?rs.DepthRange) rs.Error!void {
        return mark(ctx, null, "area {s}", .{token});
    }
    fn fillPattern(ctx: *anyopaque, name: []const u8, _: []const []const rs.TilePoint) rs.Error!void {
        return mark(ctx, name, "pattern {s}", .{name});
    }
    fn strokeLine(ctx: *anyopaque, token: []const u8, width: f64, dash: rs.Dash, lines: []const []const rs.TilePoint, _: ?f64) rs.Error!void {
        return mark(ctx, null, "line {s} {t} {d:.2} of {d}", .{ token, dash, width, lines.len });
    }
    fn drawSymbol(ctx: *anyopaque, name: []const u8, at: rs.TilePoint, _: f64, _: f64, _: bool, _: rs.SymbolPlacement, danger_depth: ?f64) rs.Error!void {
        const self: *Recorder = @ptrCast(@alignCast(ctx));
        // The surfaces select DANGER01 or DANGER02 again, as here.
        const drawn = if (danger_depth) |d| (if (d > self.m.safety_depth) "DANGER02" else "DANGER01") else name;
        return mark(ctx, name, "{s} at {d},{d}", .{ drawn, at.x, at.y });
    }
    fn drawSounding(ctx: *anyopaque, depth: f64, _: bool, _: bool, at: rs.TilePoint) rs.Error!void {
        return mark(ctx, null, "depth {d} at {d},{d}", .{ depth, at.x, at.y });
    }
    fn drawText(_: *anyopaque, _: []const u8, _: *const rs.TextStyle, _: rs.TilePoint) rs.Error!void {}
    fn endFeature(_: *anyopaque) rs.Error!void {}
    fn endScene(_: *anyopaque, out: std.mem.Allocator) rs.Error![]u8 {
        return out.alloc(u8, 0);
    }

    fn sorted(self: *Recorder) Marks {
        std.mem.sort([]const u8, self.marks.items, {}, struct {
            fn less(_: void, l: []const u8, r: []const u8) bool {
                return std.mem.lessThan(u8, l, r);
            }
        }.less);
        return self.marks;
    }
};

/// The marks of the dangers of a tile that `m` shows at `zoom`, sorted.
fn shown(a: std.mem.Allocator, layers: []const tiles.mvt.DecodedLayer, zoom: f64, m: *const Settings) !Marks {
    var r = Recorder{ .a = a, .m = m, .zoom = zoom };
    try scene.replayTile(a, r.asSurface(), layers);
    return r.sorted();
}

fn has(marks: Marks, name: []const u8) usize {
    var n: usize = 0;
    for (marks.items) |t| n += @intFromBool(std.mem.startsWith(u8, t, name));
    return n;
}

const Tile = struct { z: u8, x: u32, y: u32 };

/// The marks of a chart whose rules ran with the settings `m`.
fn live(a: std.mem.Allocator, cell: *s57.Cell, t: Tile, m: *const Settings) !Marks {
    const streams = try portray.portrayCellWith(a, cell, "", .{
        .safety_contour = m.safety_contour,
        .safety_depth = m.safety_depth,
        .shallow_water_dangers = m.show_isolated_dangers_shallow,
    });
    var r = Recorder{ .a = a, .m = m, .zoom = @floatFromInt(t.z) };
    try scene.appendTile(r.asSurface(), a, &.{.{ .cell = cell, .portrayal = streams }}, t.z, t.x, t.y, false);
    return r.sorted();
}

/// A tile that is baked for all settings.
fn baked(a: std.mem.Allocator, cell: *s57.Cell, t: Tile) ![]const tiles.mvt.DecodedLayer {
    const cp = try portray.portrayCellVariants(a, cell, "");
    const bytes = try scene.encodeTile(a, a, &.{.{ .cell = cell, .portrayal = cp.base, .portrayal_plain = cp.plain, .portrayal_simplified = cp.simplified, .dangers = cp.dangers }}, t.z, t.x, t.y, .mlt, false);
    return tiles.mlt.decode(a, bytes);
}

fn expectSame(want: Marks, got: Marks) !void {
    errdefer {
        std.debug.print("the rules:\n", .{});
        for (want.items) |t| std.debug.print("  {s}\n", .{t});
        std.debug.print("the tile:\n", .{});
        for (got.items) |t| std.debug.print("  {s}\n", .{t});
    }
    try std.testing.expectEqual(want.items.len, got.items.len);
    for (want.items, got.items) |w, g| try std.testing.expectEqualStrings(w, g);
}

const contours = [_]f64{ 0, 1, 2.4, 3, 4.3, 5, 7.5, 10, 15, 20, 30, 45 };

test "the tiles have the dangers of the rules for each setting, on the sample chart" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = try s57.parseCell(std.testing.allocator, @embedFile("sample_chart"));
    defer cell.deinit();
    const b = cell.bounds().?;
    const at = tiles.tile.tileAt((b[0] + b[2]) / 2, (b[1] + b[3]) / 2, 11);
    const t = Tile{ .z = 11, .x = at.x, .y = at.y };
    const layers = try baked(a, &cell, t);
    var isolated: usize = 0;
    for (contours) |contour| for ([_]f64{ 2, 4.3, 30 }) |depth| for ([_]bool{ false, true }) |shallow| for ([_]bool{ false, true }) |all| {
        const m = Settings{ .safety_contour = contour, .safety_depth = depth, .show_isolated_dangers_shallow = shallow, .display_standard = all, .display_other = all };
        const want = try live(a, &cell, t, &m);
        isolated += has(want, "ISODGR01");
        errdefer std.debug.print("contour {d}, depth {d}, shallow {}, all {}\n", .{ contour, depth, shallow, all });
        try expectSame(want, try shown(a, layers, @floatFromInt(t.z), &m));
    };
    // Control: the comparison has isolated dangers.
    try std.testing.expect(isolated > 100);
}

/// Three depth areas side by side, of 5 to 10 m, 10 to 20 m, and 20 to 30 m, and
/// in each of them the same dangers.
fn dangerChart(gpa: std.mem.Allocator) !s57.write.Builder {
    var b = try s57.write.Builder.init(gpa, .{ .dsnm = "TEST01.000", .isdt = "20261221", .params = .{ .cscl = 52000 } });
    errdefer b.deinit();
    const drval1 = try b.attributeCode("DRVAL1");
    const drval2 = try b.attributeCode("DRVAL2");
    const valsou = try b.attributeCode("VALSOU");
    const watlev = try b.attributeCode("WATLEV");
    const scamin = try b.attributeCode("SCAMIN");
    for ([_][2][]const u8{ .{ "5", "10" }, .{ "10", "20" }, .{ "20", "30" } }, 0..) |range, i| {
        const w = -76.50 + 0.02 * @as(f64, @floatFromInt(i));
        _ = try b.area(try b.objectCode("DEPARE"), &.{&.{
            .{ .lon = w, .lat = 38.90 },        .{ .lon = w + 0.02, .lat = 38.90 },
            .{ .lon = w + 0.02, .lat = 38.96 }, .{ .lon = w, .lat = 38.96 },
            .{ .lon = w, .lat = 38.90 },
        }}, &.{ .{ .code = drval1, .value = range[0] }, .{ .code = drval2, .value = range[1] } });
        var lat: f64 = 38.902;
        for ([_][]const u8{ "OBSTRN", "WRECKS", "UWTROC" }) |class| for ([_][]const u8{ "1", "3", "4", "5" }) |level| for ([_]?[]const u8{ "3.5", "12.8", "35", null }) |depth| {
            var attrs: [3]s57.Attr = undefined;
            attrs[0] = .{ .code = watlev, .value = level };
            attrs[1] = .{ .code = scamin, .value = "89999" };
            var n: usize = 2;
            if (depth) |d| {
                attrs[2] = .{ .code = valsou, .value = d };
                n = 3;
            }
            _ = try b.point(try b.objectCode(class), .{ .lon = w + 0.01, .lat = lat }, attrs[0..n]);
            lat += 0.001;
        };
    }
    return b;
}

test "a danger in water of each depth shows for each setting, at each scale" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try dangerChart(std.testing.allocator);
    defer b.deinit();
    var cell = try s57.parseCell(std.testing.allocator, try s57.write.writeCell(a, b.cell(), null));
    defer cell.deinit();
    // The SCAMIN of the dangers hides them at the first of the two zooms.
    for ([_]u8{ 8, 13 }) |z| {
        const at = tiles.tile.tileAt(-76.47, 38.93, z);
        const t = Tile{ .z = z, .x = at.x, .y = at.y };
        const layers = try baked(a, &cell, t);
        for (contours) |contour| for ([_]f64{ 2, 12.8, 40 }) |depth| for ([_]bool{ false, true }) |shallow| for ([_]bool{ false, true }) |all| {
            const m = Settings{ .safety_contour = contour, .safety_depth = depth, .show_isolated_dangers_shallow = shallow, .display_standard = all, .display_other = all };
            const want = try live(a, &cell, t, &m);
            errdefer std.debug.print("z{d}, contour {d}, depth {d}, shallow {}, all {}\n", .{ z, contour, depth, shallow, all });
            try expectSame(want, try shown(a, layers, @floatFromInt(z), &m));
            // The water of 10 and 20 m is safe for a contour of 5 m.
            if (contour == 5) try std.testing.expect(has(want, "ISODGR01") > 0);
        };
    }
}

test "with no setting changed, a danger in shallow water has its mark" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A rock at 3.5 m in water of 5 to 10 m. The start contour is 10 m, so the
    // water around it is not safe.
    var b = try s57.write.Builder.init(std.testing.allocator, .{ .dsnm = "TEST01.000", .isdt = "20261223", .params = .{ .cscl = 52000 } });
    defer b.deinit();
    _ = try b.area(try b.objectCode("DEPARE"), &.{&.{
        .{ .lon = -76.50, .lat = 38.90 }, .{ .lon = -76.44, .lat = 38.90 },
        .{ .lon = -76.44, .lat = 38.96 }, .{ .lon = -76.50, .lat = 38.96 },
        .{ .lon = -76.50, .lat = 38.90 },
    }}, &.{ .{ .code = try b.attributeCode("DRVAL1"), .value = "5" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "10" } });
    _ = try b.point(try b.objectCode("UWTROC"), .{ .lon = -76.47, .lat = 38.93 }, &.{
        .{ .code = try b.attributeCode("VALSOU"), .value = "3.5" }, .{ .code = try b.attributeCode("WATLEV"), .value = "3" },
    });
    var cell = try s57.parseCell(std.testing.allocator, try s57.write.writeCell(a, b.cell(), null));
    defer cell.deinit();
    const at = tiles.tile.tileAt(-76.47, 38.93, 13);
    const t = Tile{ .z = 13, .x = at.x, .y = at.y };
    const layers = try baked(a, &cell, t);
    const off = Settings{ .show_isolated_dangers_shallow = false };
    for ([_]Settings{ .{}, off }, [_]usize{ 1, 0 }) |m, n| {
        try std.testing.expectEqual(n, has(try live(a, &cell, t, &m), "ISODGR01"));
        try std.testing.expectEqual(n, has(try shown(a, layers, 13, &m), "ISODGR01"));
    }
    // The two sets of start values are one set.
    const ctx = portray.Context{};
    const m = Settings{};
    try std.testing.expectEqual(m.safety_contour, ctx.safety_contour);
    try std.testing.expectEqual(m.safety_depth, ctx.safety_depth);
    try std.testing.expectEqual(m.shallow_contour, ctx.shallow_contour);
    try std.testing.expectEqual(m.deep_contour, ctx.deep_contour);
    try std.testing.expectEqual(m.show_isolated_dangers_shallow, ctx.shallow_water_dangers);
}

test "each pass of the tiles has the settings of the bake, and not of the mariner" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // At 12.8 m, a danger is one for the 30 m of the bake, and none for the
    // 10 m of the mariner.
    var b = try dangerChart(std.testing.allocator);
    defer b.deinit();
    _ = try b.area(try b.objectCode("OBSTRN"), &.{&.{
        .{ .lon = -76.478, .lat = 38.955 }, .{ .lon = -76.474, .lat = 38.955 },
        .{ .lon = -76.474, .lat = 38.958 }, .{ .lon = -76.478, .lat = 38.955 },
    }}, &.{ .{ .code = try b.attributeCode("VALSOU"), .value = "12.8" }, .{ .code = try b.attributeCode("WATLEV"), .value = "3" } });
    var cell = try s57.parseCell(std.testing.allocator, try s57.write.writeCell(a, b.cell(), null));
    defer cell.deinit();
    const cp = try portray.portrayCellVariants(a, &cell, "");
    const bake = portray.Context.bake;
    const mariner = portray.Context{ .shared_edges = false };
    var differ = [_]usize{ 0, 0 };
    for ([_]?[]const ?[]const u8{ cp.plain, cp.simplified }, 0..) |pass, i| {
        const right = try portray.portrayCellWith(a, &cell, "", if (i == 0) bake.with(.{ .plain_boundaries = true }) else bake.with(.{ .simplified_symbols = true }));
        const wrong = try portray.portrayCellWith(a, &cell, "", if (i == 0) mariner.with(.{ .plain_boundaries = true }) else mariner.with(.{ .simplified_symbols = true }));
        for (pass.?, right, wrong) |got, want, other| {
            const g = got orelse continue;
            try std.testing.expectEqualStrings(want.?, g);
            differ[i] += @intFromBool(!std.mem.eql(u8, want.?, other.?));
        }
    }
    // Control: the two contexts give another drawing in each pass.
    try std.testing.expect(differ[0] > 0 and differ[1] > 0);
}

test "a tile with no results of the rules shows each danger that can be isolated" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try dangerChart(std.testing.allocator);
    defer b.deinit();
    var cell = try s57.parseCell(std.testing.allocator, try s57.write.writeCell(a, b.cell(), null));
    defer cell.deinit();
    // The tile of an older bake: one result, with the safety contour at 30 m.
    const at = tiles.tile.tileAt(-76.47, 38.93, 12);
    const t = Tile{ .z = 12, .x = at.x, .y = at.y };
    const bytes = try scene.encodeTile(a, a, &.{.{ .cell = &cell, .portrayal = try portray.portrayCell(a, &cell, "") }}, t.z, t.x, t.y, .mvt, false);
    const layers = try tiles.mvt.decode(a, bytes);
    for (contours) |contour| {
        const m = Settings{ .safety_contour = contour, .display_standard = false };
        const old = try shown(a, layers, 2, &m);
        for ((try live(a, &cell, t, &m)).items) |mark| {
            const place = mark[(std.mem.indexOf(u8, mark, " at ") orelse continue)..];
            errdefer std.debug.print("contour {d}: no mark for {s}\n", .{ contour, mark });
            for (old.items) |o| {
                if (std.mem.endsWith(u8, o, place)) break;
            } else return error.DangerMissing;
        }
    }
    // A danger known to be deeper than the contour keeps its category.
    const m = Settings{ .safety_contour = 5, .display_standard = false };
    try std.testing.expectEqual(@as(usize, 0), has(try shown(a, layers, 2, &m), "depth 12.8"));
}
