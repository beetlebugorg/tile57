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
        if (!render.resolve.visible(&self.cur, name, self.zoom, self.m)) return;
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

/// A danger on a line: its points and the place of its mark, in degrees east
/// and north of a corner.
const LineDanger = struct { depth: []const u8, line: []const [2]f64, mark: []const u8, mid: [2]f64 };

/// The marks of each tile of zoom `z` in an area, in the units of the tiles of
/// the world. A mark on the edge of two tiles counts one time.
fn placesOf(a: std.mem.Allocator, cell: *s57.Cell, z: u8, m: *const Settings, from_tile: bool, name: []const u8) !std.AutoArrayHashMapUnmanaged([2]i64, void) {
    var out: std.AutoArrayHashMapUnmanaged([2]i64, void) = .empty;
    const nw = tiles.tile.tileAt(-76.50, 38.96, z);
    const se = tiles.tile.tileAt(-76.42, 38.90, z);
    for (nw.y..se.y + 1) |y| for (nw.x..se.x + 1) |x| {
        const t = Tile{ .z = z, .x = @intCast(x), .y = @intCast(y) };
        const marks = if (from_tile) try shown(a, try baked(a, cell, t), @floatFromInt(z), m) else try live(a, cell, t, m);
        for (marks.items) |k| {
            if (!std.mem.startsWith(u8, k, name)) continue;
            var it = std.mem.splitScalar(u8, k[std.mem.lastIndexOfScalar(u8, k, ' ').? + 1 ..], ',');
            const px = try std.fmt.parseInt(i64, it.first(), 10);
            const py = try std.fmt.parseInt(i64, it.next().?, 10);
            const e: i64 = tiles.tile.EXTENT;
            try out.put(a, .{ @as(i64, @intCast(x)) * e + px, @as(i64, @intCast(y)) * e + py }, {});
        }
    };
    return out;
}

test "the mark and the depth of a danger on a line are at half of its length" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try s57.write.Builder.init(std.testing.allocator, .{ .dsnm = "TEST02.000", .isdt = "20261222", .params = .{ .cscl = 52000 } });
    defer b.deinit();
    const watlev = try b.attributeCode("WATLEV");
    const valsou = try b.attributeCode("VALSOU");
    const objl = try b.objectCode("OBSTRN");
    _ = try b.area(try b.objectCode("DEPARE"), &.{&.{
        .{ .lon = -76.50, .lat = 38.90 }, .{ .lon = -76.42, .lat = 38.90 },
        .{ .lon = -76.42, .lat = 38.96 }, .{ .lon = -76.50, .lat = 38.96 },
        .{ .lon = -76.50, .lat = 38.90 },
    }}, &.{ .{ .code = try b.attributeCode("DRVAL1"), .value = "50" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "60" } });

    // The edge of two tiles of z 13 is at -76.4648, so it cuts each long line.
    const corner = [2]f64{ -76.475, 38.905 };
    const cases = [_]LineDanger{
        .{ .depth = "2", .line = &.{ .{ 0, 0 }, .{ 0.02, 0 } }, .mark = "ISODGR01", .mid = .{ 0.01, 0 } },
        .{ .depth = "2", .line = &.{ .{ 0, 0.004 }, .{ 0.002, 0.004 }, .{ 0.02, 0.004 } }, .mark = "ISODGR01", .mid = .{ 0.01, 0.004 } },
        .{ .depth = "2", .line = &.{ .{ 0, 0.008 }, .{ 0.006, 0.008 }, .{ 0.012, 0.008 }, .{ 0.02, 0.008 } }, .mark = "ISODGR01", .mid = .{ 0.01, 0.008 } },
        .{ .depth = "15", .line = &.{ .{ 0, 0.012 }, .{ 0.006, 0.012 }, .{ 0.012, 0.012 }, .{ 0.02, 0.012 } }, .mark = "depth 15", .mid = .{ 0.01, 0.012 } },
        // A closed line: half of its length is at the opposite corner.
        .{ .depth = "2", .line = &.{ .{ 0, 0.016 }, .{ 0.012, 0.016 }, .{ 0.012, 0.018 }, .{ 0, 0.018 }, .{ 0, 0.016 } }, .mark = "ISODGR01", .mid = .{ 0.012, 0.018 } },
        // Two edges, joined below.
        .{ .depth = "2", .line = &.{ .{ 0, 0.022 }, .{ 0.004, 0.022 } }, .mark = "ISODGR01", .mid = .{ 0.01, 0.022 } },
        .{ .depth = "2", .line = &.{ .{ 0.02, 0.022 }, .{ 0.004, 0.022 } }, .mark = "ISODGR01", .mid = .{ 0.01, 0.022 } },
    };
    for (cases) |c| {
        const pts = try a.alloc(s57.write.Point, c.line.len);
        for (c.line, pts) |q, *p| p.* = .{ .lon = corner[0] + q[0], .lat = corner[1] + q[1] };
        _ = try b.line(objl, pts, &.{ .{ .code = watlev, .value = "3" }, .{ .code = valsou, .value = c.depth } });
    }
    // The last line becomes the second edge of the line before it, in the
    // reverse direction.
    var back = b.features.pop().?.refs[0];
    back.ornt = 2;
    const joined = &b.features.items[b.features.items.len - 1];
    joined.refs = try std.mem.concat(a, s57.SpatialRef, &.{ joined.refs, &.{back} });

    var cell = try s57.parseCell(std.testing.allocator, try s57.write.writeCell(a, b.cell(), null));
    defer cell.deinit();
    const m = Settings{ .safety_contour = 10, .safety_depth = 10, .display_standard = true, .display_other = true };
    // All lines are in one tile of z 10, and in more than one tile of z 13.
    for ([_]u8{ 10, 13 }) |z| for ([_]bool{ false, true }) |from_tile| {
        errdefer std.debug.print("z{d}, from the tile {}\n", .{ z, from_tile });
        const isolated = try placesOf(a, &cell, z, &m, from_tile, "ISODGR01");
        const depths = try placesOf(a, &cell, z, &m, from_tile, "depth 15");
        for (cases[0 .. cases.len - 1]) |c| {
            const places = if (std.mem.eql(u8, c.mark, "ISODGR01")) isolated else depths;
            const w = tiles.tile.lonLatToWorld(corner[0] + c.mid[0], corner[1] + c.mid[1]);
            const units: f64 = @floatFromInt(@as(i64, tiles.tile.EXTENT) << @intCast(z));
            errdefer {
                std.debug.print("no {s} at {d:.0},{d:.0}, but at:\n", .{ c.mark, w[0] * units, w[1] * units });
                for (places.keys()) |p| std.debug.print("  {d},{d}\n", .{ p[0], p[1] });
            }
            for (places.keys()) |p| {
                const dx = @as(f64, @floatFromInt(p[0])) - w[0] * units;
                const dy = @as(f64, @floatFromInt(p[1])) - w[1] * units;
                if (@abs(dx) <= 1.5 and @abs(dy) <= 1.5) break;
            } else return error.MarkNotInTheMiddle;
        }
        // Each danger has one mark, so none is at a second place in another tile.
        try std.testing.expectEqual(@as(usize, 5), isolated.count());
        try std.testing.expectEqual(@as(usize, 1), depths.count());
    };
}
