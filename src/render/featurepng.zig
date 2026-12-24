//! The picture of features that the caller describes: `portray.png` of the
//! public API. The features go the path of a real chart: the S-57 writer,
//! the reader, the S-101 rules with the settings of the mariner, and the
//! pixel surface. No archive is made.

const std = @import("std");
const render = @import("render");
const scene = @import("scene");
const s57 = @import("s57");
const portray = @import("portray");
const tile = @import("tiles").tile;
const chart = @import("../chart.zig");

const Mariner = render.resolve.Settings;

/// The object class code of SOUNDG.
const objl_soundg: u16 = 129;

/// The largest side of a picture, in device px.
pub const MAX_PX: u32 = 4096;
/// The largest pixel ratio. Up to 4, each fill pattern of the catalogue is
/// below the cell cap of the symbol store. Above 4, a pattern with a large
/// cell is left out, so a caller goes above 4 only for symbols and lines.
pub const MAX_PIXEL_RATIO: f64 = 12;

/// How `png` draws the features.
pub const Params = struct {
    palette: render.resolve.PaletteId = .day,
    /// The size of the picture, in CSS px. The PNG is px_w * pixel_ratio wide.
    px_w: u32 = 256,
    px_h: u32 = 256,
    /// The device px in one CSS px.
    pixel_ratio: f64 = 1,
    /// The display zoom, as for the picture of a chart.
    zoom: f64 = 14,
    /// The centre, longitude and latitude in degrees. Null gives the middle of
    /// the features that draw.
    at: ?[2]f64 = null,
    /// A colour token for the ground under the features. Null gives NODTA,
    /// the S-52 colour of an area with no data.
    ground: ?[]const u8 = null,
    /// The indexes of the features that draw. Null draws each feature. The
    /// other features are still in the chart, so the rules read them.
    draw: ?[]const u32 = null,
    /// The settings of the mariner, for the rules and for the display. The
    /// default shows each display category and ignores SCAMIN, so that no
    /// feature is hidden. `palette` replaces `scheme`.
    mariner: Mariner = .{ .display_other = true, .ignore_scamin = true },
};

/// The reason that `png` gives InvalidParams for `p`, with the field and its
/// limit, in `buf`. Null when `p` passes. `features` is the number of
/// features of the chart.
pub fn fault(buf: []u8, p: Params, features: usize) ?[]const u8 {
    for ([_][]const u8{ "pixel_ratio", "zoom" }, [_]f64{ p.pixel_ratio, p.zoom }) |n, v|
        if (!std.math.isFinite(v)) return say(buf, "{s} is not a finite number", .{n});
    if (!(p.pixel_ratio > 0) or p.pixel_ratio > MAX_PIXEL_RATIO) return say(buf, "pixel_ratio is {d}; it must be above 0 and at most {d}", .{ p.pixel_ratio, MAX_PIXEL_RATIO });
    if (p.zoom < 0 or p.zoom > 22) return say(buf, "zoom is {d}; it must be from 0 to 22", .{p.zoom});
    for ([_][]const u8{ "px_w", "px_h" }, [_]u32{ p.px_w, p.px_h }) |n, v| {
        const px = @as(f64, @floatFromInt(v)) * p.pixel_ratio;
        if (px < 1 or px > MAX_PX) return say(buf, "{s} * pixel_ratio is {d} px; it must be 1 to {d} px", .{ n, px, MAX_PX });
    }
    if (p.at) |c| {
        if (!std.math.isFinite(c[0]) or @abs(c[0]) > 180) return say(buf, "at: the longitude {d} is outside -180 to 180", .{c[0]});
        if (!std.math.isFinite(c[1]) or @abs(c[1]) > 90) return say(buf, "at: the latitude {d} is outside -90 to 90", .{c[1]});
    }
    if (p.ground) |g| {
        const colors = chart.sharedColors() catch return null;
        if (colors.get(p.palette, g) == null) return say(buf, "ground: unknown colour token \"{s}\"", .{g});
    }
    if (p.draw) |list| for (list) |fi| if (fi >= features)
        return say(buf, "draw: no feature {d}; the chart has {d}", .{ fi, features });
    return null;
}

fn say(buf: []u8, comptime fmt: []const u8, args: anytype) []const u8 {
    return std.fmt.bufPrint(buf, fmt, args) catch "a parameter is out of range";
}

/// The settings that the rules read, from the settings of the mariner. The
/// depths of both are in metres. An empty `preferred_language` gives "eng".
/// The language text is in `arena`.
pub fn marinerContext(arena: std.mem.Allocator, m: Mariner) error{OutOfMemory}!portray.Context {
    return .{
        .plain_boundaries = m.boundary_style == .plain,
        .simplified_symbols = m.simplified_points,
        .radar_overlay = m.radar_overlay,
        .four_shades = m.four_shade_water,
        .full_light_lines = m.show_full_sector_lines,
        .ignore_scale_minimum = m.ignore_scamin,
        .shallow_water_dangers = m.show_isolated_dangers_shallow,
        .safety_contour = m.safety_contour,
        .safety_depth = m.safety_depth,
        .shallow_contour = m.shallow_contour,
        .deep_contour = m.deep_contour,
        .preferred_language = if (m.preferred_language.len > 0) try arena.dupeSentinel(u8, m.preferred_language, 0) else "eng",
    };
}

/// The PNG of the features of `cell`, a chart that the caller describes, for
/// example with `enc.Builder`, over a ground of one colour. The PNG is owned
/// by `alloc`. A chart that does not pass the checks of the writer gives the
/// error of the writer (`enc.CheckError`). InvalidParams: `fault` gives the
/// reason. The call is not synchronized: one call at a time on a thread.
pub fn png(alloc: std.mem.Allocator, cell: s57.write.Cell, p: Params) ![]u8 {
    var buf: [160]u8 = undefined;
    if (fault(&buf, p, cell.features.len) != null) return error.InvalidParams;
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();

    var settings = p.mariner;
    settings.scheme = switch (p.palette) {
        .day => .day,
        .dusk => .dusk,
        .night => .night,
    };
    var parsed = try s57.parseCell(a, try s57.write.writeCell(a, cell, null));
    const streams = try portray.portrayCellWith(a, &parsed, "", try marinerContext(a, settings));
    // The scene drops a light with no SCAMIN below the zoom range of its
    // chart. The picture has one chart and shows it at each zoom, so the
    // scene gets the smallest scale. The rules already ran.
    parsed.params.cscl = 10_000_000;

    // The reader keeps the record ID of each feature. One reference to the
    // chart for each feature that draws, in the order of the chart.
    var refs = std.ArrayList(scene.CellRef).empty;
    var box: ?[4]f64 = null;
    for (parsed.features, 0..) |f, pi| {
        if (p.draw) |list| {
            for (list) |fi| {
                if (cell.features[fi].rcid == f.rcid) break;
            } else continue;
        }
        try refs.append(a, .{ .cell = &parsed, .portrayal = streams, .only_fi = pi });
        try extend(a, &box, &parsed, f, pi);
    }
    const centre = p.at orelse if (box) |b| [2]f64{ (b[0] + b[2]) / 2, (b[1] + b[3]) / 2 } else [2]f64{ 0, 0 };

    chart.registerLinestyles();
    const px = [2]u32{
        @intFromFloat(@round(@as(f64, @floatFromInt(p.px_w)) * p.pixel_ratio)),
        @intFromFloat(@round(@as(f64, @floatFromInt(p.px_h)) * p.pixel_ratio)),
    };
    const per_tile = 256.0 * std.math.pow(f64, 2.0, p.zoom - @round(p.zoom)) * p.pixel_ratio;
    var ps = render.pixel.PixelSurface.initView(a, try chart.sharedColors(), p.palette, &settings, p.zoom, centre[1], px[0], px[1], @floatCast(per_tile), tile.EXTENT);
    ps.store = (try chart.sharedStore(p.palette)).asStore();
    ps.bg_token = p.ground;
    return scene.generateView(&ps, a, alloc, refs.items, centre[0], centre[1], p.zoom, false) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.RenderFailed,
    };
}

/// Extend `box` (west, south, east, north) with the geometry of feature `f`.
fn extend(a: std.mem.Allocator, box: *?[4]f64, cell: *s57.Cell, f: s57.Feature, fi: usize) !void {
    switch (f.prim) {
        1 => if (f.objl == objl_soundg) {
            for (try cell.soundingsFor(a, f)) |s| add(box, s.lon(), s.lat());
        } else if (cell.pointGeometry(f)) |p| add(box, p.lon(), p.lat()),
        2, 3 => for (try scene.featureParts(a, cell.*, null, fi, f)) |part| {
            for (part) |p| add(box, p.lon(), p.lat());
        },
        else => {},
    }
}

fn add(box: *?[4]f64, lon: f64, lat: f64) void {
    const b = box.* orelse [4]f64{ lon, lat, lon, lat };
    box.* = .{ @min(b[0], lon), @min(b[1], lat), @max(b[2], lon), @max(b[3], lat) };
}
