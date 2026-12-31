//! Bundle-sourced replay: turn a decoded baked tile (mvt layers) back into
//! Surface draw calls, so the native pixel/PDF/ASCII path renders a pre-baked
//! archive the same way it renders a live cell. Reads the tile properties the
//! scene emitter wrote; re-walks complex linestyles at the surface's display
//! scale through the linestyle module.

const std = @import("std");
const Allocator = std.mem.Allocator;
const mvt = @import("tiles").mvt;
const numcast = @import("tiles").numcast;
const tile = @import("tiles").tile;
const rs = @import("render").surface;
const linestyle = @import("linestyle.zig");
const sndfrm = @import("render").sndfrm;
const SYMBOL_SCALE: f64 = sndfrm.SYMBOL_SCALE;

//
// The tile schema is a serialized Surface-call stream, so a baked tile can be
// replayed onto any Surface — the substrate for rendering PMTiles bundles to
// pixels with no source cells. LOSSY by design: the bake-time portrayal
// context is frozen (SafetyContour/Depth 30); the live-swappable props the
// tile path bakes (the results of the danger rules, danger_depth/sym_deep,
// sym_s/sym_g depth + quality-ring prefixes) are re-expanded here, so the
// mariner's dangers, sounding bold/faint split, and display unit still
// evaluate LIVE.

const propOf = mvt.valueOf;

fn propInt(props: []const mvt.Prop, key: []const u8, default: i64) i64 {
    const v = propOf(props, key) orelse return default;
    return switch (v) {
        .int => |i| i,
        // Saturating, NaN gives 0: the properties come from the tile.
        .uint => |u| numcast.satCast(i64, u),
        .double => |d| numcast.satInt(i64, d),
        .float => |f| numcast.satInt(i64, f),
        else => default,
    };
}

fn propF64(props: []const mvt.Prop, key: []const u8) ?f64 {
    const v = propOf(props, key) orelse return null;
    return switch (v) {
        // A NaN or infinite property reads as absent.
        .double => |d| numcast.finite(d),
        .float => |f| numcast.finite(f),
        .int => |i| @floatFromInt(i),
        .uint => |u| @floatFromInt(u),
        else => null,
    };
}

fn propStr(props: []const mvt.Prop, key: []const u8) []const u8 {
    const v = propOf(props, key) orelse return "";
    return switch (v) {
        .string => |s| s,
        else => "",
    };
}

fn metaFromProps(props: []const mvt.Prop) rs.FeatureMeta {
    // The overscale pattern shows from its gate `oscl` to each finer scale, which
    // is what SCAMIN does. So it has the gate as its SCAMIN too, and a host that
    // culls a scene by SCAMIN needs no second rule.
    const overscale = std.mem.eql(u8, propStr(props, "pattern_name"), "OVERSC01");
    const oscl = propInt(props, "oscl", 0);
    return .{
        .oscl = oscl,
        .overscale = overscale,
        .display_priority = propInt(props, "display_priority", 0),
        // Emitted only for OverRadar (see scene.appendMeta), so absent => 0
        // UnderRadar. The baked-tile path must read it, or every feature
        // replays as UnderRadar.
        .display_plane = propInt(props, "display_plane", 0),
        .display_category = propInt(props, "display_category", 1),
        .vg = propInt(props, "vg", 0),
        .vg2 = propInt(props, "vg2", 0),
        .vg_over = propInt(props, "vg_over", 0),
        .cat_over = if (propOf(props, "cat_over")) |_| propInt(props, "cat_over", 1) else null,
        .radar_over = propInt(props, "radar_over", 0) != 0,
        .safety_over = if (propF64(props, "over_hi")) |hi| .{
            .lo = propF64(props, "over_lo") orelse -std.math.inf(f64),
            .hi = hi,
            .valdco = propF64(props, "over_valdco"),
        } else null,
        .scamin = if (overscale) oscl else if (propOf(props, "scamin")) |_| propInt(props, "scamin", 0) else null,
        .fit_scale = if (propOf(props, "fit_scale")) |_| propInt(props, "fit_scale", 0) else null,
        .fit_scale_turned = if (propOf(props, "fit_scale_turned")) |_| propInt(props, "fit_scale_turned", 0) else null,
        .object = if (propOf(props, "object")) |_| std.math.cast(u32, propInt(props, "object", -1)) else null,
        .class = propStr(props, "class"),
        .s57_json = propStr(props, "s57"), // cursor-pick attribute blob (baked)
        .cell_name = propStr(props, "cell"), // source cell badge (baked)
        .band = @intCast(std.math.clamp(propInt(props, "band", rs.BAND_UNKNOWN), 0, 255)),
        .bnd = propInt(props, "bnd", 2),
        .pts = propInt(props, "pts", 2),
        .sect = propInt(props, "sect", 2),
        .masked = propInt(props, "masked", 0) != 0,
        .figure = propInt(props, "figure", 0) != 0,
        .cancelled = propInt(props, "cancelled", 0) != 0,
        .date_start = propStr(props, "date_start"),
        .date_end = propStr(props, "date_end"),
        .zone = if (propOf(props, "zone_lo") != null or propOf(props, "zone_hi") != null) .{
            .lo = propF64(props, "zone_lo") orelse -std.math.inf(f64),
            .hi = propF64(props, "zone_hi") orelse std.math.inf(f64),
        } else null,
        .safety = if (propF64(props, "safety_hi")) |hi| .{
            .lo = propF64(props, "safety_lo") orelse -std.math.inf(f64),
            .hi = hi,
            .valdco = propF64(props, "valdco"),
        } else null,
        .danger = dangerFromProps(props),
    };
}

/// A tile holds a date of each year as its month and day, with `date_recurring`
/// beside it. The dates of a feature have a "--" before them for that. Without it,
/// a tile that is written again compares "0301" with a full date, and a buoy of the
/// summer is never in its season.
fn yearlyDates(a: Allocator, props: []const mvt.Prop, meta: *rs.FeatureMeta) !void {
    if (propInt(props, "date_recurring", 0) != 1) return;
    if (meta.date_start.len > 0) meta.date_start = try std.mem.concat(a, u8, &.{ "--", meta.date_start });
    if (meta.date_end.len > 0) meta.date_end = try std.mem.concat(a, u8, &.{ "--", meta.date_end });
}

/// The data of a danger, or null for each other feature. A tile that is older
/// than tile57/4 has no `danger`: its label and its callouts keep the gates of the
/// tile, and each other mark is of an unknown result.
fn dangerFromProps(props: []const mvt.Prop) ?rs.Danger {
    if (propOf(props, "danger") == null) {
        if (!rs.Danger.isClass(propStr(props, "class")) or propOf(props, "text") != null) return null;
        for ([_][]const u8{ "INFORM01", "CHDATD01" }) |callout| if (std.mem.eql(u8, propStr(props, "symbol_name"), callout)) return null;
        return .{ .kind = .unknown, .depth = propF64(props, "danger_depth") orelse propF64(props, "depth") orelse -std.math.inf(f64) };
    }
    return .{
        // A number that this version does not have reads as a mark that always shows.
        .kind = std.enums.fromInt(rs.Danger.Kind, std.math.clamp(propInt(props, "danger", 0), 0, 254)) orelse .fixed,
        .depth = propF64(props, "danger_lo") orelse -std.math.inf(f64),
        .water = propF64(props, "danger_hi") orelse std.math.inf(f64),
        .deep = if (propOf(props, "danger_deep") != null) propInt(props, "danger_deep", 0) != 0 else null,
    };
}

/// The figure of a feature of the layer `light_figures`, or null when a number
/// of its shape is missing.
fn figureFromProps(props: []const mvt.Prop) ?rs.Figure {
    return .{
        .color = propStr(props, "color_token"),
        .width_mm = propF64(props, "width_mm") orelse return null,
        .dash = rs.Dash.named(propStr(props, "dash")),
        .shape = if (propF64(props, "radius_mm")) |r| .{ .arc = .{
            .radius_mm = r,
            .start_deg = propF64(props, "start_deg") orelse return null,
            .sweep_deg = propF64(props, "sweep_deg") orelse return null,
        } } else .{ .ray = .{
            .bearing_deg = propF64(props, "bearing_deg") orelse return null,
            .length_mm = propF64(props, "length_mm") orelse return null,
        } },
    };
}

/// Replay one decoded tile's layers as Surface calls (between the caller's
/// begin/endScene). Layer names route exactly as TileSurface emitted them.
/// The `text_<lang>` properties a tile holds for one label, each with its
/// `text_official_<lang>`. The key after `text_` is the language code the scene
/// baked it under.
fn nationalTexts(a: Allocator, props: []const mvt.Prop) ![]const rs.NationalText {
    var out = std.ArrayList(rs.NationalText).empty;
    for (props) |p| {
        if (!std.mem.startsWith(u8, p.key, "text_")) continue;
        const lang = p.key["text_".len..];
        if (lang.len == 0 or std.mem.eql(u8, lang, "ft")) continue; // the depth twin
        if (std.mem.startsWith(u8, lang, "official")) continue; // the twin of a text
        switch (p.value) {
            .string => |v| try out.append(a, .{ .lang = lang, .text = v, .official = official: {
                const key = try std.fmt.allocPrint(a, "text_official_{s}", .{lang});
                break :official propStr(props, key);
            } }),
            else => {},
        }
    }
    return out.items;
}

/// The depth range of an area, or null for an area that is not a depth area.
fn depthRange(props: []const mvt.Prop) ?rs.DepthRange {
    const d1 = propF64(props, "drval1") orelse return null;
    return .{ .d1 = @floatCast(d1), .d2 = @floatCast(propF64(props, "drval2") orelse d1) };
}

/// The space around a tile that its geometry can use. No tile of tile57 leaves its
/// own by more than `tile.BUFFER`, but a damaged one can name any 32 bit number, and
/// a line of that length has more dashes than the memory holds.
const SPACE: tile.Box = .{ .min = -16 * tile.EXTENT, .max = 16 * tile.EXTENT };

const Shape = enum { area, line, point };

fn holds(p: mvt.Point) bool {
    return @min(p.x, p.y) >= SPACE.min and @max(p.x, p.y) <= SPACE.max;
}

fn allInside(part: []const mvt.Point) bool {
    return for (part) |p| {
        if (!holds(p)) break false;
    } else true;
}

/// The parts of a feature inside SPACE. The parts of a true tile come back as they are.
fn inSpace(a: Allocator, parts: []const []const mvt.Point, shape: Shape) ![]const []const mvt.Point {
    const whole = for (parts) |part| {
        if (!allInside(part)) break false;
    } else true;
    if (whole) return parts;
    var out = std.ArrayList([]const mvt.Point).empty;
    for (parts) |part| {
        if (allInside(part)) {
            try out.append(a, part);
        } else switch (shape) {
            .area => {
                const ring = try tile.clipPolygon(a, part, SPACE);
                if (ring.len >= 3) try out.append(a, ring);
            },
            .line => for (try tile.clipLine(a, part, SPACE)) |run| try out.append(a, run),
            .point => {
                var kept = std.ArrayList(mvt.Point).empty;
                for (part) |p| if (holds(p)) try kept.append(a, p);
                if (kept.items.len > 0) try out.append(a, kept.items);
            },
        }
    }
    return out.items;
}

/// The dashes and symbols of lines that one tile can still have. The most in
/// a tile of the harbour chart US5MD1MC is 28,000, in a view that stretches the tile
/// 128 times. A line that needs more than the rest comes as one plain stroke: a
/// cable stays on the chart, and the memory ends here.
const Marks = struct {
    left: f64 = 1_000_000,

    fn take(self: *Marks, n: f64) bool {
        if (!(n <= self.left)) return false;
        self.left -= n;
        return true;
    }

    fn dash(self: *Marks, wanted: rs.Dash, parts: []const []const mvt.Point, size_scale: f64) rs.Dash {
        const mm = wanted.pattern() orelse return wanted;
        const ss = if (size_scale > 0) size_scale else 1;
        const period = (mm[0] + mm[1]) * sndfrm.PX_PER_MM * ss * @as(f64, @floatFromInt(tile.EXTENT)) / 256.0;
        var n: f64 = 0;
        for (parts) |part| n += lengthOf(part) / period + 1;
        return if (self.take(n)) wanted else .solid;
    }
};

fn lengthOf(part: []const mvt.Point) f64 {
    var sum: f64 = 0;
    for (1..@max(part.len, 1)) |i| {
        const p = part[i - 1];
        const q = part[i];
        sum += std.math.hypot(@as(f64, @floatFromInt(q.x)) - @as(f64, @floatFromInt(p.x)), @as(f64, @floatFromInt(q.y)) - @as(f64, @floatFromInt(p.y)));
    }
    return sum;
}

pub fn replayTile(a: Allocator, surf: rs.Surface, layers: []const mvt.DecodedLayer) !void {
    // Pre-scan the tile's depth-contour ladder (DEPCN valdco + DEPARE drval1)
    // so a render surface can snap the mariner's safety contour to the next
    // DEEPER contour that actually exists (S-52) — and bold exactly that line.
    {
        var ladder: [64]f64 = undefined;
        var n: usize = 0;
        outer: for (layers) |layer| {
            const areas = std.mem.startsWith(u8, layer.name, "areas");
            const lines = std.mem.startsWith(u8, layer.name, "lines");
            if (!areas and !lines) continue;
            for (layer.features) |f| {
                const v = propF64(f.properties, if (areas) "drval1" else "valdco") orelse continue;
                var seen = false;
                for (ladder[0..n]) |lv| {
                    if (lv == v) {
                        seen = true;
                        break;
                    }
                }
                if (!seen) {
                    ladder[n] = v;
                    n += 1;
                    if (n == ladder.len) break :outer; // ladder is tiny in practice
                }
            }
        }
        surf.setContourLadder(ladder[0..n]);
    }
    var budget = Marks{};
    for (layers) |layer| {
        const far = mvt.isFar(layer.name);
        if (far and !surf.wantsFar()) continue;
        const name = mvt.baseName(layer.name);
        const is_areas = std.mem.startsWith(u8, name, "areas");
        const is_patterns = std.mem.startsWith(u8, name, "area_patterns");
        const is_safety = std.mem.eql(u8, name, "safety_contour");
        const is_lines = std.mem.startsWith(u8, name, "lines");
        const is_points = std.mem.startsWith(u8, name, "point_symbols");
        const is_soundings = std.mem.eql(u8, name, "soundings");
        const is_text = std.mem.startsWith(u8, name, "text");
        // Query-only rings (a note area the chart does not fill). A render
        // surface has nothing to do with them.
        const is_pick = std.mem.eql(u8, name, "pick_areas");
        if (is_pick and !surf.wantsPickArea()) continue;
        const is_figures = std.mem.eql(u8, name, "light_figures");
        if (is_figures and !surf.wantsFigure()) continue;
        const shape: Shape = if (is_areas or is_patterns or is_pick) .area else if (is_lines or is_safety) .line else .point;
        for (layer.features) |f| {
            var meta = metaFromProps(f.properties);
            const parts = try inSpace(a, f.parts, shape);
            if (parts.len == 0 and f.parts.len > 0) continue;
            meta.far = far;
            try yearlyDates(a, f.properties, &meta);
            if (meta.figure and is_lines and !surf.wantsFigureLine()) continue;
            const range = if (is_areas and !is_patterns) depthRange(f.properties) else null;
            try surf.shallowPattern(&meta, range, parts);
            try surf.beginFeature(&meta);
            defer surf.endFeature() catch {};
            if (is_figures) {
                const fig = figureFromProps(f.properties) orelse continue;
                for (parts) |part| for (part) |p| try surf.drawFigure(&fig, p);
            } else if (is_pick) {
                try surf.pickArea(parts);
            } else if (is_patterns) {
                try surf.fillPattern(propStr(f.properties, "pattern_name"), parts);
            } else if (is_areas) {
                try surf.fillArea(propStr(f.properties, "color_token"), parts, range);
            } else if (is_safety) {
                // Without its range a line has no test, and a false safety
                // contour is worse than none.
                if (meta.safety == null) continue;
                const dash = budget.dash(rs.Dash.named(propStr(f.properties, "dash")), parts, surf.sizeScale());
                try surf.strokeLine(propStr(f.properties, "color_token"), propF64(f.properties, "width_px") orelse 1, dash, parts, null);
            } else if (is_lines) {
                // Complex (symbolised) linestyle: the bake stored the clipped run
                // un-tessellated (tagged ls_style). Re-walk the period at the render
                // surface's display scale so spacing + brick size track the display.
                const ls_style = propStr(f.properties, "ls_style");
                if (ls_style.len > 0) {
                    if (linestyle.lookup(ls_style)) |info| {
                        const color = propStr(f.properties, "color_token");
                        const arc0 = propF64(f.properties, "ls_arc0") orelse 0;
                        for (parts) |part| {
                            if (part.len < 2) continue;
                            if (!budget.take(linestyle.marks(info, lengthOf(part), surf.sizeScale()))) {
                                try surf.strokeLine(info.pen(color), info.width_px, .solid, &.{part}, null);
                                continue;
                            }
                            try linestyle.drawRoundedRun(a, part, arc0, info, color, true, surf);
                        }
                        continue;
                    }
                    // Style not registered (host without the table): fall back to a
                    // plain dashed stroke so the line never disappears.
                    try surf.strokeLine(propStr(f.properties, "color_token"), propF64(f.properties, "width_px") orelse 1, budget.dash(.dashed, parts, surf.sizeScale()), parts, null);
                    continue;
                }
                const dash = budget.dash(rs.Dash.named(propStr(f.properties, "dash")), parts, surf.sizeScale());
                try surf.strokeLine(propStr(f.properties, "color_token"), propF64(f.properties, "width_px") orelse 1, dash, parts, propF64(f.properties, "valdco"));
            } else if (is_points) {
                if (parts.len == 0 or parts[0].len == 0) continue;
                // A contour label was baked as its raw metres, not as glyphs, so
                // the surface composes it in the mariner's unit (scene.zig
                // drawContourLabel). Surfaces that cannot get the metric run
                // straight from the tile.
                if (propF64(f.properties, "valdco")) |valdco| {
                    if (surf.wantsContourLabel()) {
                        try surf.drawContourLabel(valdco, parts[0][0]);
                        continue;
                    }
                    var it = std.mem.splitScalar(u8, propStr(f.properties, "safcon"), ',');
                    while (it.next()) |glyph| {
                        if (glyph.len == 0) continue;
                        try surf.drawSymbol(glyph, parts[0][0], 0, propF64(f.properties, "scale") orelse SYMBOL_SCALE, false, .point, null);
                    }
                    continue;
                }
                try surf.drawSymbol(
                    propStr(f.properties, "symbol_name"),
                    parts[0][0],
                    propF64(f.properties, "rotation_deg") orelse 0,
                    propF64(f.properties, "scale") orelse SYMBOL_SCALE,
                    propInt(f.properties, "rot_north", 0) != 0,
                    .point,
                    propF64(f.properties, "danger_depth"), // live swap re-evaluates
                );
            } else if (is_soundings) {
                if (parts.len == 0 or parts[0].len == 0) continue;
                const depth = propF64(f.properties, "depth") orelse continue;
                // The quality-ring flags are encoded in the baked glyph list's
                // leading tokens (SNDFRM04 B1 swept / C2/C3 low-accuracy) —
                // recover them so the live recomposition keeps the rings.
                const sym_s = propStr(f.properties, "sym_s");
                const swept = std.mem.indexOf(u8, sym_s, "SB1") != null;
                const low_acc = std.mem.indexOf(u8, sym_s, "SC3") != null;
                try surf.drawSounding(depth, swept, low_acc, parts[0][0]);
            } else if (is_text) {
                if (parts.len == 0 or parts[0].len == 0) continue;
                var ox: f64 = 0;
                var oy: f64 = 0;
                const loff = propStr(f.properties, "loff");
                if (loff.len > 0) {
                    var it = std.mem.splitScalar(u8, loff, ',');
                    const TEXT_BODY_MM = 3.51;
                    // A NaN or infinite offset reads as no offset.
                    ox = (numcast.finite(std.fmt.parseFloat(f64, it.next() orelse "0") catch 0) orelse 0) * TEXT_BODY_MM;
                    oy = (numcast.finite(std.fmt.parseFloat(f64, it.next() orelse "0") catch 0) orelse 0) * TEXT_BODY_MM;
                }
                const ts = rs.TextStyle{
                    .color = propStr(f.properties, "color_token"),
                    .font_size = propF64(f.properties, "font_size_px") orelse 12,
                    // Label-tier face (render.labeltier): props omitted => regular/upright.
                    .weight = if (std.mem.eql(u8, propStr(f.properties, "font_weight"), "bold")) .bold else .regular,
                    .slant = if (std.mem.eql(u8, propStr(f.properties, "font_slant"), "italic")) .italic else .upright,
                    .halign = propStr(f.properties, "halign"),
                    .valign = propStr(f.properties, "valign"),
                    .offset_x = ox,
                    .offset_y = oy,
                    .group = propInt(f.properties, "tgrp", 0),
                    // Every language the bake stored beside the label, so a
                    // surface reading a bundle sees the same set the scene
                    // hands one reading a chart.
                    .national = try nationalTexts(a, f.properties),
                    .official = propStr(f.properties, "text_official"),
                };
                // A dredged area's depth was baked as its raw metres beside the
                // metric string, so the surface writes it in the mariner's unit.
                // Surfaces that do not format depth text take the metric string.
                const text = propStr(f.properties, "text");
                if (propF64(f.properties, "drval1")) |drval1| {
                    if (surf.wantsDepthText()) {
                        if (sndfrm.depthTrailer(text)) |trailer| {
                            try surf.drawDepthText(drval1, trailer, &ts, parts[0][0]);
                            continue;
                        }
                    }
                }
                try surf.drawText(text, &ts, parts[0][0]);
            }
        }
    }
}

/// What a tile with one line draws: its strokes, and the most any point is away.
const Drawn = struct {
    strokes: usize = 0,
    solid: usize = 0,
    far: i64 = 0,

    fn stroke(p: *anyopaque, _: rs.ColorToken, _: f64, dash: rs.Dash, lines: []const []const rs.TilePoint, _: ?f64) rs.Error!void {
        const self: *Drawn = @ptrCast(@alignCast(p));
        self.strokes += 1;
        if (dash == .solid) self.solid += 1;
        for (lines) |line| for (line) |q| {
            self.far = @max(self.far, q.x, q.y, -@as(i64, q.x), -@as(i64, q.y));
        };
    }

    fn of(a: Allocator, prop: mvt.Prop, line: []const mvt.Point) !Drawn {
        var noop = @import("render").noop.NoopSurface.init();
        var vt = noop.asSurface().vtable.*;
        vt.strokeLine = stroke;
        var d = Drawn{};
        try replayTile(a, .{ .ptr = &d, .vtable = &vt }, &.{.{ .name = "lines", .extent = 4096, .features = @constCast(&[_]mvt.DecodedFeature{.{
            .geom_type = .linestring,
            .parts = @constCast(&[_][]mvt.Point{@constCast(line)}),
            .properties = @constCast(&[_]mvt.Prop{prop}),
        }}) }});
        return d;
    }
};

test "a line of any length ends, and it stays on the chart" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try linestyle.registerLinestyle(std.heap.page_allocator, "ENDS", .{ .period_px = 10, .on_runs = &.{.{ 0, 6 }}, .symbols = &.{}, .color_token = "CHBLK", .width_px = 1 });
    const style = mvt.Prop{ .key = "ls_style", .value = .{ .string = "ENDS" } };
    const dashed = mvt.Prop{ .key = "dash", .value = .{ .string = "dashed" } };
    const max = std.math.maxInt(i32);
    const min = std.math.minInt(i32);

    // A true line has all its dashes, and none is plain.
    const true_line = [_]mvt.Point{ .{ .x = -64, .y = 10 }, .{ .x = 4160, .y = 10 } };
    try t.expectEqual(Drawn{ .strokes = 27, .solid = 27, .far = 4160 }, try Drawn.of(a, style, &true_line));
    try t.expectEqual(Drawn{ .strokes = 1, .solid = 0, .far = 4160 }, try Drawn.of(a, dashed, &true_line));

    // Two points as far away as a tile can name: the part around the tile is left.
    const long = [_]mvt.Point{ .{ .x = min, .y = 10 }, .{ .x = max, .y = 10 } };
    try t.expectEqual(16 * tile.EXTENT, (try Drawn.of(a, dashed, &long)).far);
    const cut = try Drawn.of(a, style, &long);
    try t.expect(cut.strokes > 800 and cut.strokes < 850);

    // Many points inside the tile: one plain stroke with its pen.
    const zigzag = try a.alloc(mvt.Point, 200_000);
    for (zigzag, 0..) |*p, i| p.* = .{ .x = if (i % 2 == 0) 0 else 4096, .y = 10 };
    for ([_]mvt.Prop{ style, dashed }) |prop| {
        try t.expectEqual(Drawn{ .strokes = 1, .solid = 1, .far = 4096 }, try Drawn.of(a, prop, zigzag));
    }

    // A line that never comes near the tile is not drawn.
    const away = [_]mvt.Point{ .{ .x = max, .y = 0 }, .{ .x = max, .y = 5 } };
    try t.expectEqual(@as(usize, 0), (try Drawn.of(a, dashed, &away)).strokes);
}

test "nationalTexts pairs each language with its official text" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const got = try nationalTexts(arena.allocator(), &.{
        .{ .key = "text", .value = .{ .string = "Six" } },
        .{ .key = "text_official", .value = .{ .string = "by Six" } },
        .{ .key = "text_und", .value = .{ .string = "Sechs" } },
        .{ .key = "text_official_und", .value = .{ .string = "by Sechs" } },
        .{ .key = "text_ft", .value = .{ .string = "12 ft" } },
        .{ .key = "text_fra", .value = .{ .string = "Six F" } },
    });
    try std.testing.expectEqual(2, got.len);
    try std.testing.expectEqualStrings("Sechs", got[0].text);
    try std.testing.expectEqualStrings("by Sechs", got[0].official);
    try std.testing.expectEqualStrings("fra", got[1].lang);
    try std.testing.expectEqualStrings("", got[1].official);
}

test "the overscale pattern of a tile keeps its gate" {
    const m = metaFromProps(&.{
        .{ .key = "pattern_name", .value = .{ .string = "OVERSC01" } },
        .{ .key = "oscl", .value = .{ .int = 22_500 } },
    });
    try std.testing.expect(m.overscale);
    try std.testing.expectEqual(@as(?i64, 22_500), m.scamin);
    // Another pattern has the scale of its chart, and no gate.
    const other = metaFromProps(&.{
        .{ .key = "pattern_name", .value = .{ .string = "DIAMOND1" } },
        .{ .key = "oscl", .value = .{ .int = 22_500 } },
    });
    try std.testing.expect(!other.overscale and other.scamin == null);
}

test "a NaN, infinite, or huge tile property does not reach an integer" {
    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    const cases = [_]struct { v: mvt.Value, int: i64, num: ?f64 }{
        .{ .v = .{ .double = nan }, .int = 0, .num = null },
        .{ .v = .{ .double = inf }, .int = std.math.maxInt(i64), .num = null },
        .{ .v = .{ .double = -inf }, .int = std.math.minInt(i64), .num = null },
        .{ .v = .{ .double = 1e300 }, .int = std.math.maxInt(i64), .num = 1e300 },
        .{ .v = .{ .float = std.math.nan(f32) }, .int = 0, .num = null },
        .{ .v = .{ .uint = std.math.maxInt(u64) }, .int = std.math.maxInt(i64), .num = 18446744073709551615.0 },
        .{ .v = .{ .int = std.math.maxInt(i64) }, .int = std.math.maxInt(i64), .num = 9223372036854775807.0 },
        // Good controls.
        .{ .v = .{ .double = -0.0 }, .int = 0, .num = -0.0 },
        .{ .v = .{ .double = 12.7 }, .int = 12, .num = 12.7 },
        .{ .v = .{ .uint = 5 }, .int = 5, .num = 5 },
    };
    for (cases) |c| {
        const props = [_]mvt.Prop{.{ .key = "k", .value = c.v }};
        try std.testing.expectEqual(c.int, propInt(&props, "k", -1));
        try std.testing.expectEqual(c.num, propF64(&props, "k"));
    }
}

test "the result of the danger rules reads back from a tile, and an older tile has none" {
    const t = std.testing;
    const wreck = mvt.Prop{ .key = "class", .value = .{ .string = "WRECKS" } };
    const d = dangerFromProps(&.{ wreck, .{ .key = "danger", .value = .{ .int = 2 } }, .{ .key = "danger_lo", .value = .{ .double = 3.5 } }, .{ .key = "danger_hi", .value = .{ .double = 10 } }, .{ .key = "danger_deep", .value = .{ .int = 1 } } }).?;
    try t.expectEqual(rs.Danger{ .kind = .isolated, .depth = 3.5, .water = 10, .deep = true }, d);
    // An unknown depth of the water has no field, and is safe for each contour.
    const open_water = dangerFromProps(&.{ wreck, .{ .key = "danger", .value = .{ .int = 2 } }, .{ .key = "danger_lo", .value = .{ .double = 3.5 } } }).?;
    try t.expect(open_water.shows(1000, 0, false));
    // A number of a later version always shows.
    try t.expect(dangerFromProps(&.{ wreck, .{ .key = "danger", .value = .{ .int = 9 } } }).?.shows(0, 0, false));

    const old = dangerFromProps(&.{ wreck, .{ .key = "danger_depth", .value = .{ .double = 12 } } }).?;
    try t.expect(old.mustShow(12) and !old.mustShow(11));
    try t.expect(dangerFromProps(&.{wreck}).?.mustShow(-10));
    try t.expectEqual(@as(?rs.Danger, null), dangerFromProps(&.{ wreck, .{ .key = "text", .value = .{ .string = "a" } } }));
    try t.expectEqual(@as(?rs.Danger, null), dangerFromProps(&.{ wreck, .{ .key = "symbol_name", .value = .{ .string = "INFORM01" } } }));
    try t.expectEqual(@as(?rs.Danger, null), dangerFromProps(&.{.{ .key = "class", .value = .{ .string = "BOYLAT" } }}));
}

test "a tap between dashes of a symbolized line and on a mark beside it" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cv = @import("render").canvas;
    const sym = @import("render").symbols;
    const Fake = struct {
        mark: sym.Symbol,
        const vt = sym.SymbolStore.VTable{ .get = get, .getPattern = getPattern };
        fn getPattern(_: *anyopaque, _: []const u8, _: f32) ?*const cv.Pattern {
            return null;
        }
        fn get(ctx: *anyopaque, _: []const u8) ?*const sym.Symbol {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            return &self.mark;
        }
    };
    const ring = [_]cv.Point{ .{ .x = -1, .y = -8 }, .{ .x = 1, .y = -8 }, .{ .x = 1, .y = 0 }, .{ .x = -1, .y = 0 } };
    const contours = [_][]const cv.Point{&ring};
    var fake = Fake{ .mark = .{
        .paths = &.{.{ .fill = .{ .r = 0, .g = 0, .b = 0 }, .contours = &contours }},
        .pivot = .{ .x = 0, .y = 0 },
    } };
    const store = sym.SymbolStore{ .ptr = &fake, .vtable = &Fake.vt };
    try linestyle.registerLinestyle(std.heap.page_allocator, "GAP_TEST", .{ .period_px = 20, .on_runs = &.{.{ 0, 4 }}, .symbols = &.{.{ .name = "TEST", .offset_px = 8 }}, .color_token = "CHBLK", .width_px = 1 });
    const style = mvt.Prop{ .key = "ls_style", .value = .{ .string = "GAP_TEST" } };
    var line = [_]mvt.Point{ .{ .x = 0, .y = 1200 }, .{ .x = 1280, .y = 1200 } };
    var parts = [_][]mvt.Point{&line};
    var props = [_]mvt.Prop{style};
    var features = [_]mvt.DecodedFeature{.{ .geom_type = .linestring, .parts = &parts, .properties = &props }};
    const layers = [_]mvt.DecodedLayer{.{ .name = "lines", .extent = 4096, .features = &features }};
    const raw = mvt.Tile{ .layers = &.{.{ .name = "lines", .features = &.{.{ .geom_type = .linestring, .parts = &parts, .properties = &props }} }} };
    const mlt = @import("tiles").mlt;
    const vector = try mvt.decode(a, try mvt.encode(a, raw));
    const column = try mlt.decode(a, try mlt.encode(a, raw));
    const Case = struct { x: f64, y: f64, hit: bool };
    for ([_]Case{
        .{ .x = 32, .y = 1200, .hit = true }, // on a dash
        .{ .x = 128, .y = 1150, .hit = true }, // above the run, inside the symbol
        .{ .x = 240, .y = 1150, .hit = false }, // outside that symbol
        .{ .x = 240, .y = 1203, .hit = true }, // between dashes
        .{ .x = 240, .y = 1208, .hit = false }, // just past the pick radius
    }) |c| {
        for ([_][]const mvt.DecodedLayer{ &layers, vector, column }) |source| {
            var q = @import("render").query.QuerySurface{ .qx = c.x, .qy = c.y, .radius = 6, .scale = .all, .store = store };
            try replayTile(a, q.asSurface(), source);
            try t.expectEqual(c.hit, q.hit);
            try t.expectEqual(c.hit, q.parts.line);
        }
    }
}
