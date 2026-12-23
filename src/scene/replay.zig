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
const band = @import("tiles").band;
const rs = @import("render").surface;
const resolve = @import("render").resolve;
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

fn propOf(props: []const mvt.Prop, key: []const u8) ?mvt.Value {
    for (props) |p| if (std.mem.eql(u8, p.key, key)) return p.value;
    return null;
}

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
    return .{
        .display_priority = propInt(props, "display_priority", 0),
        // Emitted only for OverRadar (see scene.appendMeta), so absent => 0
        // UnderRadar. The baked-tile path must read it, or every feature
        // replays as UnderRadar.
        .display_plane = propInt(props, "display_plane", 0),
        .display_category = propInt(props, "display_category", 1),
        .vg = propInt(props, "vg", 0),
        .scamin = if (propOf(props, "scamin")) |_| propInt(props, "scamin", 0) else null,
        .class = propStr(props, "class"),
        .s57_json = propStr(props, "s57"), // cursor-pick attribute blob (baked)
        .cell_name = propStr(props, "cell"), // source cell badge (baked)
        .band = @intCast(std.math.clamp(propInt(props, "band", rs.BAND_UNKNOWN), 0, 255)),
        .bnd = propInt(props, "bnd", 2),
        .pts = propInt(props, "pts", 2),
        .sect = propInt(props, "sect", 2),
        .masked = propInt(props, "masked", 0) != 0,
        .date_start = propStr(props, "date_start"),
        .date_end = propStr(props, "date_end"),
        .safety = if (propF64(props, "safety_hi")) |hi| .{
            .lo = propF64(props, "safety_lo") orelse -std.math.inf(f64),
            .hi = hi,
            .valdco = propF64(props, "valdco"),
        } else null,
        .danger = dangerFromProps(props),
    };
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

/// Replay one decoded tile's layers as Surface calls (between the caller's
/// begin/endScene). Layer names route exactly as TileSurface emitted them.
/// The `text_<lang>` properties a tile holds for one label. The key after
/// `text_` is the language code the scene baked it under.
fn nationalTexts(a: Allocator, props: []const mvt.Prop) ![]const rs.NationalText {
    var out = std.ArrayList(rs.NationalText).empty;
    for (props) |p| {
        if (!std.mem.startsWith(u8, p.key, "text_")) continue;
        const lang = p.key["text_".len..];
        if (lang.len == 0 or std.mem.eql(u8, lang, "ft")) continue; // the depth twin
        switch (p.value) {
            .string => |v| try out.append(a, .{ .lang = lang, .text = v }),
            else => {},
        }
    }
    return out.items;
}

pub fn replayTile(a: Allocator, surf: rs.Surface, layers: []const mvt.DecodedLayer) !void {
    return replay(a, surf, layers, null);
}

/// replayTile for a tile of level `z` that has more than one chart, in a view of
/// the engine.
pub fn replayComposedTile(a: Allocator, surf: rs.Surface, layers: []const mvt.DecodedLayer, z: u8) !void {
    return replay(a, surf, layers, z);
}

/// The SCAMIN of an object in a composed view. A chart takes the ground from the
/// coarser chart at the first level of its band, and that chart has the object
/// for the coarser scales. The bake raises the SCAMIN to the scale of that level
/// in the style (bake_enc.effScaminFloor), so that no object is missing between
/// the two charts. A view of the engine draws the level at up to 2^1.5 times that
/// scale: its tiles are 256 px wide, and it takes the level from half a zoom
/// before. So the SCAMIN goes up to that scale here. Below the band no coarser
/// chart has the ground, and the SCAMIN of the chart applies.
///
/// The soundings keep their SCAMIN, as in the bake (scene.effScamin): it sets
/// their density. The soundings of a 1:12,000 chart at 1:75,000 lie on each other
/// and cover the lights and the dangers between them.
fn composedScamin(scamin: ?i64, class: []const u8, chart_band: u8, z: u8) ?i64 {
    const s = scamin orelse return null;
    if (std.mem.eql(u8, class, "SOUNDG") or std.mem.eql(u8, class, "Sounding")) return s;
    if (s <= 0 or chart_band > @backingInt(band.Band.overview)) return s;
    const first = band.bandZooms(@fromBackingInt(@intCast(chart_band))).min;
    if (first == 0 or z < first) return s;
    const denom = resolve.DENOM_Z0 * std.math.pow(f64, 2, 1.5 - @as(f64, @floatFromInt(first)));
    return @max(s, @as(i64, @intFromFloat(@ceil(denom))));
}

test "an object of a composed view shows from the first level of its chart" {
    // A buoy of a harbor chart, which starts at level 13, with SCAMIN 1:12,000.
    // The bake raised it to the scale of level 13 in the style.
    const baked: i64 = @intFromFloat(@ceil(resolve.DENOM_Z0 / 8192.0));
    const harbor: u8 = @backingInt(band.Band.harbor);
    for ([_]f64{ 0, 45, 70 }) |lat| {
        for ([_]f64{ 12.5, 12.9, 13, 13.4, 14, 16 }) |zoom| {
            const z: u8 = @intFromFloat(@round(zoom));
            try std.testing.expect(resolve.scaminVisible(composedScamin(baked, "BOYLAT", harbor, z), resolve.scaleZoom(zoom, lat)));
        }
    }
    // Before that level the SCAMIN applies, and a view of the chart alone has it.
    try std.testing.expectEqual(@as(?i64, baked), composedScamin(baked, "BOYLAT", harbor, 12));
    try std.testing.expect(!resolve.scaminVisible(baked, resolve.scaleZoom(13, 0)));
    try std.testing.expectEqual(@as(?i64, null), composedScamin(null, "BOYLAT", harbor, 14));
    try std.testing.expectEqual(@as(?i64, 5), composedScamin(5, "BOYLAT", @backingInt(band.Band.overview), 3));
    try std.testing.expectEqual(@as(?i64, 5), composedScamin(5, "BOYLAT", rs.BAND_UNKNOWN, 14));
    // A sounding keeps its SCAMIN.
    try std.testing.expectEqual(@as(?i64, 17999), composedScamin(17999, "SOUNDG", harbor, 13));
    try std.testing.expectEqual(@as(?i64, 17999), composedScamin(17999, "Sounding", harbor, 13));
}

fn replay(a: Allocator, surf: rs.Surface, layers: []const mvt.DecodedLayer, composed_z: ?u8) !void {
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
    for (layers) |layer| {
        const is_areas = std.mem.startsWith(u8, layer.name, "areas");
        const is_patterns = std.mem.startsWith(u8, layer.name, "area_patterns");
        const is_safety = std.mem.eql(u8, layer.name, "safety_contour");
        const is_lines = std.mem.startsWith(u8, layer.name, "lines");
        const is_points = std.mem.startsWith(u8, layer.name, "point_symbols");
        const is_soundings = std.mem.eql(u8, layer.name, "soundings");
        const is_text = std.mem.startsWith(u8, layer.name, "text");
        // Query-only rings (a note area the chart does not fill). A render
        // surface has nothing to do with them.
        const is_pick = std.mem.eql(u8, layer.name, "pick_areas");
        if (is_pick and !surf.wantsPickArea()) continue;
        for (layer.features) |f| {
            var meta = metaFromProps(f.properties);
            if (composed_z) |z| meta.scamin = composedScamin(meta.scamin, meta.class, meta.band, z);
            try surf.beginFeature(&meta);
            defer surf.endFeature() catch {};
            if (is_pick) {
                try surf.pickArea(f.parts);
            } else if (is_patterns) {
                try surf.fillPattern(propStr(f.properties, "pattern_name"), f.parts);
            } else if (is_areas) {
                const d1 = propF64(f.properties, "drval1");
                const dr: ?rs.DepthRange = if (d1) |v| .{ .d1 = @floatCast(v), .d2 = @floatCast(propF64(f.properties, "drval2") orelse v) } else null;
                try surf.fillArea(propStr(f.properties, "color_token"), f.parts, dr);
            } else if (is_safety) {
                // Without its range a line has no test, and a false safety
                // contour is worse than none.
                if (meta.safety == null) continue;
                const dash = rs.Dash.named(propStr(f.properties, "dash"));
                try surf.strokeLine(propStr(f.properties, "color_token"), propF64(f.properties, "width_px") orelse 1, dash, f.parts, null);
            } else if (is_lines) {
                // Complex (symbolised) linestyle: the bake stored the clipped run
                // un-tessellated (tagged ls_style). Re-walk the period at the render
                // surface's display scale so spacing + brick size track the display.
                const ls_style = propStr(f.properties, "ls_style");
                if (ls_style.len > 0) {
                    if (linestyle.lookup(ls_style)) |info| {
                        const color = propStr(f.properties, "color_token");
                        const arc0 = propF64(f.properties, "ls_arc0") orelse 0;
                        for (f.parts) |part| {
                            if (part.len < 2) continue;
                            const fpts = try a.alloc(tile.FPoint, part.len);
                            for (part, 0..) |p, i| fpts[i] = .{ .x = @floatFromInt(p.x), .y = @floatFromInt(p.y) };
                            try linestyle.drawComplexRun(a, fpts, arc0, info, color, surf.sizeScale(), true, surf);
                        }
                        continue;
                    }
                    // Style not registered (host without the table): fall back to a
                    // plain dashed stroke so the line never disappears.
                    try surf.strokeLine(propStr(f.properties, "color_token"), propF64(f.properties, "width_px") orelse 1, .dashed, f.parts, null);
                    continue;
                }
                const dash = rs.Dash.named(propStr(f.properties, "dash"));
                try surf.strokeLine(propStr(f.properties, "color_token"), propF64(f.properties, "width_px") orelse 1, dash, f.parts, propF64(f.properties, "valdco"));
            } else if (is_points) {
                if (f.parts.len == 0 or f.parts[0].len == 0) continue;
                // A contour label was baked as its raw metres, not as glyphs, so
                // the surface composes it in the mariner's unit (scene.zig
                // drawContourLabel). Surfaces that cannot get the metric run
                // straight from the tile.
                if (propF64(f.properties, "valdco")) |valdco| {
                    if (surf.wantsContourLabel()) {
                        try surf.drawContourLabel(valdco, f.parts[0][0]);
                        continue;
                    }
                    var it = std.mem.splitScalar(u8, propStr(f.properties, "safcon"), ',');
                    while (it.next()) |glyph| {
                        if (glyph.len == 0) continue;
                        try surf.drawSymbol(glyph, f.parts[0][0], 0, propF64(f.properties, "scale") orelse SYMBOL_SCALE, false, .point, null);
                    }
                    continue;
                }
                try surf.drawSymbol(
                    propStr(f.properties, "symbol_name"),
                    f.parts[0][0],
                    propF64(f.properties, "rotation_deg") orelse 0,
                    propF64(f.properties, "scale") orelse SYMBOL_SCALE,
                    propInt(f.properties, "rot_north", 0) != 0,
                    .point,
                    propF64(f.properties, "danger_depth"), // live swap re-evaluates
                );
            } else if (is_soundings) {
                if (f.parts.len == 0 or f.parts[0].len == 0) continue;
                const depth = propF64(f.properties, "depth") orelse continue;
                // The quality-ring flags are encoded in the baked glyph list's
                // leading tokens (SNDFRM04 B1 swept / C2/C3 low-accuracy) —
                // recover them so the live recomposition keeps the rings.
                const sym_s = propStr(f.properties, "sym_s");
                const swept = std.mem.indexOf(u8, sym_s, "SB1") != null;
                const low_acc = std.mem.indexOf(u8, sym_s, "SC3") != null;
                try surf.drawSounding(depth, swept, low_acc, f.parts[0][0]);
            } else if (is_text) {
                if (f.parts.len == 0 or f.parts[0].len == 0) continue;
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
                };
                // A dredged area's depth was baked as its raw metres beside the
                // metric string, so the surface writes it in the mariner's unit.
                // Surfaces that do not format depth text take the metric string.
                const text = propStr(f.properties, "text");
                if (propF64(f.properties, "drval1")) |drval1| {
                    if (surf.wantsDepthText()) {
                        if (sndfrm.depthTrailer(text)) |trailer| {
                            try surf.drawDepthText(drval1, trailer, &ts, f.parts[0][0]);
                            continue;
                        }
                    }
                }
                try surf.drawText(text, &ts, f.parts[0][0]);
            }
        }
    }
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
