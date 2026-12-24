//! Each mark of a baked tile against the rules, for settings near the depths of
//! the chart. The rules run on a chart with the settings of a mariner, and the
//! fills, lines, symbols, and depths that they give are the reference. A tile is
//! baked one time for all settings, and it must show the same marks.
//!
//! danger_view_test.zig has fixed settings and the dangers alone. This test takes
//! its contours from the depths of the chart itself: the depth, 0.1 m on each side
//! of it, and the next number on each side of it. A host that calculates 1.9 - 0.1
//! gets such a number, 1.7999999999999998, and a danger at 1.8 m must keep its sign.
//!
//! It runs on the sample chart. TILE57_MARK_CHARTS adds the charts of a list of
//! paths with ":" between them, and TILE57_MARK_SEED changes the settings.

const std = @import("std");
const s57 = @import("s57");
const portray = @import("portray");
const scene = @import("scene");
const render = @import("render");
const tiles = @import("tiles");

const rs = render.surface;
const Settings = render.resolve.Settings;

/// A surface that keeps one text for each mark that the settings show. With
/// `rules`, a fill has the color of the instruction. Without it, the color is the
/// one that a render surface selects from the depths of the area.
const Recorder = struct {
    a: std.mem.Allocator,
    m: *const Settings,
    zoom: f64,
    lat: f64 = 0,
    rules: bool,
    cur: rs.FeatureMeta = .{},
    safety: ?f64 = null, // the depth contour that stands for the safety contour
    marks: std.ArrayList([]const u8) = .empty,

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
        .set_contour_ladder = setLadder,
    };

    fn of(ctx: *anyopaque) *Recorder {
        return @ptrCast(@alignCast(ctx));
    }
    fn mark(self: *Recorder, symbol: ?[]const u8, comptime fmt: []const u8, args: anytype) rs.Error!void {
        if (!render.resolve.visible(&self.cur, symbol, .at(self.zoom, self.lat), self.m)) return;
        try self.marks.append(self.a, try std.fmt.allocPrint(self.a, "{s} " ++ fmt, .{self.cur.class} ++ args));
    }

    fn setLadder(ctx: *anyopaque, ladder: []const f64) void {
        const self = of(ctx);
        self.safety = rs.Surface.effectiveSafety(self.m.safety_contour, ladder);
    }
    fn beginScene(_: *anyopaque, _: u8) rs.Error!void {}
    fn beginFeature(ctx: *anyopaque, meta: *const rs.FeatureMeta) rs.Error!void {
        of(ctx).cur = meta.*;
    }
    fn fillArea(ctx: *anyopaque, token: []const u8, rings: []const []const rs.TilePoint, depth: ?rs.DepthRange) rs.Error!void {
        const self = of(ctx);
        var m = self.m.*;
        if (self.safety) |v| m.safety_contour = v;
        const color = if (depth != null and !self.rules) render.resolve.seabedToken(depth.?, &m) else rs.fillToken(token).name;
        const d = depth orelse return self.mark(null, "fill {s}, {d} rings", .{ color, rings.len });
        return self.mark(null, "fill {s} {d:.2} to {d:.2}, {d} rings", .{ color, d.d1, d.d2, rings.len });
    }
    fn fillPattern(ctx: *anyopaque, name: []const u8, rings: []const []const rs.TilePoint) rs.Error!void {
        return of(ctx).mark(name, "pattern {s}, {d} rings", .{ name, rings.len });
    }
    fn strokeLine(ctx: *anyopaque, token: []const u8, width: f64, dash: rs.Dash, lines: []const []const rs.TilePoint, _: ?f64) rs.Error!void {
        var points: usize = 0;
        for (lines) |l| points += l.len;
        return of(ctx).mark(null, "line {s} {t} {d:.2}, {d} points", .{ token, dash, width, points });
    }
    fn drawSymbol(ctx: *anyopaque, name: []const u8, at: rs.TilePoint, _: f64, _: f64, _: bool, _: rs.SymbolPlacement, danger_depth: ?f64) rs.Error!void {
        const self = of(ctx);
        // The surfaces select these two again from the depth of the danger.
        const drawn = if (danger_depth) |d| (if (d > self.m.safety_depth) "DANGER02" else "DANGER01") else name;
        return self.mark(name, "symbol {s} at {d},{d}", .{ drawn, at.x, at.y });
    }
    fn drawSounding(ctx: *anyopaque, depth: f64, _: bool, _: bool, at: rs.TilePoint) rs.Error!void {
        return of(ctx).mark(null, "depth {d} at {d},{d}", .{ depth, at.x, at.y });
    }
    fn drawText(_: *anyopaque, _: []const u8, _: *const rs.TextStyle, _: rs.TilePoint) rs.Error!void {}
    fn endFeature(_: *anyopaque) rs.Error!void {}
    fn endScene(_: *anyopaque, out: std.mem.Allocator) rs.Error![]u8 {
        return out.alloc(u8, 0);
    }

    fn surface(self: *Recorder) rs.Surface {
        return .{ .ptr = self, .vtable = &vtable };
    }
    fn sorted(self: *Recorder) []const []const u8 {
        std.mem.sort([]const u8, self.marks.items, {}, struct {
            fn less(_: void, l: []const u8, r: []const u8) bool {
                return std.mem.lessThan(u8, l, r);
            }
        }.less);
        return self.marks.items;
    }
};

/// Prints each mark that only one of the two sorted lists has, and gives the count.
fn differences(rules: []const []const u8, tile: []const []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    var j: usize = 0;
    while (i < rules.len or j < tile.len) {
        const order: std.math.Order = if (i == rules.len) .gt else if (j == tile.len) .lt else std.mem.order(u8, rules[i], tile[j]);
        switch (order) {
            .eq => {},
            .lt => std.debug.print("  the tile does not have: {s}\n", .{rules[i]}),
            .gt => std.debug.print("  the tile has too:       {s}\n", .{tile[j]}),
        }
        n += @intFromBool(order != .eq);
        i += @intFromBool(order != .gt);
        j += @intFromBool(order != .lt);
    }
    return n;
}

/// The depths of the chart: DRVAL1, DRVAL2, VALDCO, some soundings, and the VALSOU
/// of each danger. A danger is in the list each time, so most settings are near one.
fn depthsOf(a: std.mem.Allocator, cell: *const s57.Cell) ![]const f64 {
    var out = std.ArrayList(f64).empty;
    for (cell.features) |f| {
        if (f.attrFloat(s57.ATTR_VALSOU)) |v| try out.append(a, v);
        for ([_]u16{ s57.ATTR_DRVAL1, s57.ATTR_DRVAL2, 174 }) |code| {
            const v = f.attrFloat(code) orelse continue;
            if (std.mem.indexOfScalar(f64, out.items, v) == null) try out.append(a, v);
        }
        if (f.objl != 129) continue; // SOUNDG
        for (cell.soundingsFor(a, f) catch continue) |p| {
            if (out.items.len > 200) break;
            if (std.mem.indexOfScalar(f64, out.items, p.depth) == null) try out.append(a, p.depth);
        }
    }
    if (out.items.len == 0) try out.append(a, 10);
    return out.items;
}

fn settingsNear(r: std.Random, depths: []const f64) Settings {
    const near = struct {
        fn depth(rnd: std.Random, list: []const f64) f64 {
            const d = list[rnd.uintLessThan(usize, list.len)];
            // The number beside 0 has an exponent that no setting has.
            return switch (rnd.uintLessThan(u8, if (d == 0) 5 else 8)) {
                0, 1, 2 => d,
                3 => d + 0.1,
                4 => d - 0.1,
                5 => std.math.nextAfter(f64, d, 1000),
                6 => std.math.nextAfter(f64, d, -1000),
                else => @round(rnd.float(f64) * 400) / 10,
            };
        }
    }.depth;
    const categories = r.uintLessThan(u8, 3);
    const safety = near(r, depths);
    return .{
        .safety_contour = safety,
        .safety_depth = near(r, depths),
        // S-52 orders the contours: shallow, safety, deep.
        .shallow_contour = @min(near(r, depths), safety),
        .deep_contour = @max(near(r, depths), safety),
        .four_shade_water = r.boolean(),
        .show_isolated_dangers_shallow = r.boolean(),
        .display_standard = categories > 0,
        .display_other = categories > 1,
    };
}

/// Compares `count` settings with 3 tiles each, and gives the count of the marks.
fn compare(cell: *s57.Cell, name: []const u8, seed: u64, count: usize) !usize {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    const bounds = cell.bounds() orelse return 0;
    const depths = try depthsOf(arena.allocator(), cell);
    // The zoom at which the chart is about as wide as a tile.
    const wide: u8 = @intFromFloat(std.math.clamp(@round(std.math.log2(360 / (bounds[2] - bounds[0]))), 7, 14));
    const bake = try portray.portrayCellVariants(arena.allocator(), cell, "");
    var marks: usize = 0;
    var differ: usize = 0;
    for (0..count) |_| {
        var pass = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer pass.deinit();
        const a = pass.allocator();
        const m = settingsNear(r, depths);
        const streams = try portray.portrayCellWith(a, cell, "", .{
            .safety_contour = m.safety_contour,
            .safety_depth = m.safety_depth,
            .shallow_contour = m.shallow_contour,
            .deep_contour = m.deep_contour,
            .four_shades = m.four_shade_water,
            .shallow_water_dangers = m.show_isolated_dangers_shallow,
        });
        for (0..3) |i| {
            // The first tile has much of the chart, so it has most of the dangers.
            const z = if (i == 0) wide else 7 + r.uintLessThan(u8, 10);
            const lon = bounds[0] + r.float(f64) * (bounds[2] - bounds[0]);
            const lat = bounds[1] + r.float(f64) * (bounds[3] - bounds[1]);
            const at = tiles.tile.tileAt(lon, lat, z);
            var rules = Recorder{ .a = a, .m = &m, .zoom = @floatFromInt(z), .rules = true };
            try scene.appendTile(rules.surface(), a, &.{.{ .cell = cell, .portrayal = streams }}, z, at.x, at.y, false);
            const bytes = try scene.encodeTile(a, a, &.{.{
                .cell = cell,
                .portrayal = bake.base,
                .portrayal_plain = bake.plain,
                .portrayal_simplified = bake.simplified,
                .portrayal_lights = bake.lights,
                .dangers = bake.dangers,
            }}, z, at.x, at.y, .mlt, false);
            var tile = Recorder{ .a = a, .m = &m, .zoom = @floatFromInt(z), .rules = false };
            try scene.replayTile(a, tile.surface(), try tiles.mlt.decode(a, bytes));
            const n = differences(rules.sorted(), tile.sorted());
            if (n > 0) std.debug.print("^ {s} {d}/{d}/{d}, {any}\n", .{ name, z, at.x, at.y, m });
            differ += n;
            marks += rules.marks.items.len;
        }
    }
    return if (differ > 0) error.MarksDiffer else marks;
}

fn environment(name: [*:0]const u8) ?[]const u8 {
    return if (std.c.getenv(name)) |v| std.mem.span(v) else null;
}

test "a baked tile has each mark of the rules, for settings near the depths of the chart" {
    portray.setQuiet(true);
    const gpa = std.testing.allocator;
    const seed = if (environment("TILE57_MARK_SEED")) |v| try std.fmt.parseInt(u64, v, 10) else 4;
    var sample = try s57.parseCell(gpa, @embedFile("sample_chart"));
    defer sample.deinit();
    // Control: the comparison has marks.
    try std.testing.expect(try compare(&sample, "the sample chart", seed, 16) > 1000);

    var charts = std.mem.tokenizeScalar(u8, environment("TILE57_MARK_CHARTS") orelse return, ':');
    var failed = false;
    while (charts.next()) |path| {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, path, gpa, .unlimited);
        defer gpa.free(bytes);
        var cell = try s57.parseCell(gpa, bytes);
        defer cell.deinit();
        const marks = compare(&cell, path, seed, 12) catch |e| {
            if (e != error.MarksDiffer) return e;
            failed = true;
            continue;
        };
        std.debug.print("{s}: {d} marks, no difference\n", .{ path, marks });
    }
    try std.testing.expect(!failed);
}

test "a picture and a composed tile show the same objects in each season" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = try s57.parseCell(std.testing.allocator, @embedFile("sample_chart"));
    defer cell.deinit();
    const bake = try portray.portrayCellVariants(a, &cell, "");
    const streams = try portray.portrayCellWith(a, &cell, "", .{});
    // The seasonal buoys south of the harbor of Annapolis
    const z = 14;
    const x = 4711;
    const y = 6263;
    const lat = 38.95; // the buoys show from 1:29,999, and not at this zoom on the equator
    const bytes = try scene.encodeTile(a, a, &.{.{
        .cell = &cell,
        .portrayal = bake.base,
        .portrayal_plain = bake.plain,
        .portrayal_simplified = bake.simplified,
        .portrayal_lights = bake.lights,
        .dangers = bake.dangers,
    }}, z, x, y, .mlt, false);
    const composed = try tiles.mlt.decode(a, try scene.walkTile(a, a, try tiles.mlt.decode(a, bytes), .mlt, z, x, y, 512));
    var counts: [3]usize = undefined;
    for ([_][]const u8{ "", "20260715", "20260115" }, &counts) |day, *count| {
        const m = Settings{ .date_view = day };
        var rules = Recorder{ .a = a, .m = &m, .zoom = z, .lat = lat, .rules = true };
        try scene.appendTile(rules.surface(), a, &.{.{ .cell = &cell, .portrayal = streams }}, z, x, y, false);
        var tile = Recorder{ .a = a, .m = &m, .zoom = z, .lat = lat, .rules = false };
        try scene.replayTile(a, tile.surface(), composed);
        try std.testing.expectEqual(0, differences(rules.sorted(), tile.sorted()));
        count.* = rules.marks.items.len;
    }
    // Control: the buoys show in summer and with no date, and not in winter.
    try std.testing.expectEqual(counts[0], counts[1]);
    try std.testing.expect(counts[2] + 5 <= counts[1]);
}

/// The properties of a feature as one text. The display zooms are not in it: the
/// composer writes them again for the latitude of the tile.
fn propertiesOf(a: std.mem.Allocator, layer: []const u8, f: anytype) ![]const u8 {
    var parts = std.ArrayList([]const u8).empty;
    for (f.properties) |p| {
        if (std.mem.eql(u8, p.key, "vz") or std.mem.eql(u8, p.key, "oz")) continue;
        try parts.append(a, switch (p.value) {
            .string => |v| try std.fmt.allocPrint(a, "{s}={s}", .{ p.key, v }),
            .boolean => |v| try std.fmt.allocPrint(a, "{s}={}", .{ p.key, v }),
            .int => |v| try std.fmt.allocPrint(a, "{s}={d}", .{ p.key, v }),
            .uint => |v| try std.fmt.allocPrint(a, "{s}={d}", .{ p.key, v }),
            inline .float, .double => |v| try std.fmt.allocPrint(a, "{s}={d:.4}", .{ p.key, v }),
        });
    }
    std.mem.sort([]const u8, parts.items, {}, struct {
        fn less(_: void, l: []const u8, r: []const u8) bool {
            return std.mem.lessThan(u8, l, r);
        }
    }.less);
    return std.fmt.allocPrint(a, "{s}: {s}", .{ layer, try std.mem.join(a, " ", parts.items) });
}

test "a composed tile keeps each property of each object of a chart" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = try s57.parseCell(std.testing.allocator, @embedFile("sample_chart"));
    defer cell.deinit();
    const bake = try portray.portrayCellVariants(a, &cell, "");
    // The harbor of Annapolis, the seasonal buoys south of it, and the whole chart
    var dated: usize = 0;
    for ([_][3]u32{ .{ 14, 4711, 6262 }, .{ 14, 4711, 6263 }, .{ 12, 1177, 1565 } }) |t| {
        const z: u8 = @intCast(t[0]);
        const bytes = try scene.encodeTile(a, a, &.{.{
            .cell = &cell,
            .portrayal = bake.base,
            .portrayal_plain = bake.plain,
            .portrayal_simplified = bake.simplified,
            .portrayal_lights = bake.lights,
            .dangers = bake.dangers,
        }}, z, t[1], t[2], .mlt, false);
        const baked = try tiles.mlt.decode(a, bytes);
        const composed = try tiles.mlt.decode(a, try scene.walkTile(a, a, baked, .mlt, z, t[1], t[2], 512));
        var left = std.StringHashMapUnmanaged(usize).empty;
        for (composed) |l| for (l.features) |f| {
            const e = try left.getOrPutValue(a, try propertiesOf(a, l.name, f), 0);
            e.value_ptr.* += 1;
        };
        var lost: usize = 0;
        for (baked) |l| {
            // The composer draws the lines with symbols in them as other objects.
            if (std.mem.startsWith(u8, l.name, "lines-ls-")) continue;
            for (l.features) |f| {
                const text = try propertiesOf(a, l.name, f);
                if (std.mem.indexOf(u8, text, "date_recurring=1") != null) dated += 1;
                if (left.getPtr(text)) |n| if (n.* > 0) {
                    n.* -= 1;
                    continue;
                };
                if (lost < 5) std.debug.print("{d}/{d}/{d} lost {s}\n", .{ z, t[1], t[2], text });
                lost += 1;
            }
        }
        try std.testing.expectEqual(0, lost);
    }
    // Control: the chart has buoys that are there only in a part of each year.
    try std.testing.expect(dated > 10);
}
