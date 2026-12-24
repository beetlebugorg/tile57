//! The symbology of the portrayal catalogue: the symbols, line styles, area
//! fill patterns, and colour tokens, one item at a time.
//!
//! The drawing functions here are shared. `tile57 sheet` calls them for each
//! cell of its PDF pages, and `png` calls them for one item on a PNG. Each
//! function draws in canvas px on a PixelSurface; `upp` is the number of
//! surface units in one canvas px.

const std = @import("std");
const render = @import("render");
const sprite = @import("sprite");
const scene = @import("scene");
const style = @import("style");
const embedded = @import("catalog");
const tile = @import("tiles").tile;
const chart = @import("../chart.zig");

const rs = render.surface;
const linestyle = scene.linestyle;

/// The symbol scale of the engine.
pub const SYMBOL_SCALE = render.sndfrm.SYMBOL_SCALE;
/// Canvas px per millimetre at a size scale of 1.
pub const PX_PER_MM: f64 = SYMBOL_SCALE * 100.0;
/// The largest side of a PNG, in px.
pub const MAX_PX: u32 = 4096;
/// The largest pixel ratio.
pub const MAX_PIXEL_RATIO: f64 = 16;
/// The largest side of a pattern cell, in device px. The symbol store of the
/// engine draws no larger cell. Above it, `png` gives PatternTooLarge. The
/// sweep test of the patterns in api_test.zig keeps this number and the cap
/// of the store equal.
pub const MAX_PATTERN_CELL_PX: u32 = 854;

pub const Palette = render.resolve.PaletteId;

/// The kind of a catalogue item.
pub const Kind = enum(u8) { symbol = 0, linestyle = 1, pattern = 2 };

/// One item of the catalogue.
pub const Item = struct { kind: Kind, id: []const u8 };

/// How `png` draws one item. The defaults give the item at its true size on a
/// 256 x 256 px box with no ground.
pub const Params = struct {
    palette: Palette = .day,
    /// The size of the box, in CSS px. The PNG is px_w * pixel_ratio wide.
    px_w: u32 = 256,
    px_h: u32 = 256,
    /// The device px in one CSS px.
    pixel_ratio: f64 = 1,
    /// The size of the item relative to its true size.
    scale: f64 = 1,
    /// Symbol: the clockwise rotation about the pivot, in degrees.
    rotation_deg: f64 = 0,
    /// Symbol: draw the pivot as a red cross.
    pivot: bool = false,
    /// Symbol: draw the extent of the drawing as a grey box.
    bbox: bool = false,
    /// Line style: the bend of the line, from -1 to 1. 0 is a straight line.
    /// The value is the height of the arc divided by its chord.
    curve: f64 = 0,
    /// Line style: the direction of the line, in degrees clockwise from east.
    angle_deg: f64 = 0,
    /// Line style: the chord of the line, in CSS px. A line that goes past the
    /// margin of the box is drawn smaller. 0 gives the longest chord that
    /// stays inside the box at this angle.
    length_px: f64 = 0,
    /// Pattern: the origin of the pattern lattice, in CSS px from the corner.
    phase_x: f64 = 0,
    phase_y: f64 = 0,
    /// A colour token for the ground under the item. Null gives NODTA, the
    /// S-52 colour of an area with no data.
    ground: ?[]const u8 = null,
};

pub const ParamsError = error{InvalidParams};

/// Check `p`: each number is finite, the box is 1 to MAX_PX on each side,
/// the pixel ratio is above 0 and at most MAX_PIXEL_RATIO, the scale is above
/// 0 and at most 64, the curve is from -1 to 1, and the length is 0 to MAX_PX.
/// `fault` gives the reason.
pub fn check(p: Params) ParamsError!void {
    var buf: [160]u8 = undefined;
    if (paramsFault(&buf, p) != null) return error.InvalidParams;
}

/// The reason that `p` fails `check`, with the field and its limit, in
/// `buf`. Null when `p` passes.
fn paramsFault(buf: []u8, p: Params) ?[]const u8 {
    const names = [_][]const u8{ "pixel_ratio", "scale", "rotation_deg", "curve", "angle_deg", "length_px", "phase_x", "phase_y" };
    const nums = [_]f64{ p.pixel_ratio, p.scale, p.rotation_deg, p.curve, p.angle_deg, p.length_px, p.phase_x, p.phase_y };
    for (names, nums) |n, v| if (!std.math.isFinite(v)) return say(buf, "{s} is not a finite number", .{n});
    if (p.px_w == 0 or p.px_w > MAX_PX) return say(buf, "the width px_w is {d} px; it must be 1 to {d} px", .{ p.px_w, MAX_PX });
    if (p.px_h == 0 or p.px_h > MAX_PX) return say(buf, "the height px_h is {d} px; it must be 1 to {d} px", .{ p.px_h, MAX_PX });
    if (!(p.pixel_ratio > 0) or p.pixel_ratio > MAX_PIXEL_RATIO) return say(buf, "pixel_ratio is {d}; it must be above 0 and at most {d}", .{ p.pixel_ratio, MAX_PIXEL_RATIO });
    if (!(p.scale > 0) or p.scale > 64) return say(buf, "scale is {d}; it must be above 0 and at most 64", .{p.scale});
    if (p.curve < -1 or p.curve > 1) return say(buf, "curve is {d}; it must be from -1 to 1", .{p.curve});
    if (p.length_px < 0 or p.length_px > MAX_PX) return say(buf, "length_px is {d}; it must be 0 to {d} px", .{ p.length_px, MAX_PX });
    const w = @as(f64, @floatFromInt(p.px_w)) * p.pixel_ratio;
    const h = @as(f64, @floatFromInt(p.px_h)) * p.pixel_ratio;
    if (w > MAX_PX or w < 1) return say(buf, "px_w * pixel_ratio is {d} px; it must be 1 to {d} px", .{ w, MAX_PX });
    if (h > MAX_PX or h < 1) return say(buf, "px_h * pixel_ratio is {d} px; it must be 1 to {d} px", .{ h, MAX_PX });
    return null;
}

fn say(buf: []u8, comptime fmt: []const u8, args: anytype) []const u8 {
    return std.fmt.bufPrint(buf, fmt, args) catch "a parameter is out of range";
}

// ---- The shared drawing ----------------------------------------------------

/// A surface point from canvas px.
pub fn pt(upp: f64, x: f64, y: f64) rs.TilePoint {
    return .{ .x = @intFromFloat(@round(x * upp)), .y = @intFromFloat(@round(y * upp)) };
}

/// Where a symbol goes in a box.
pub const SymbolFit = struct {
    /// The extent of the drawing about the pivot, in mm.
    b: [4]f64,
    /// The pivot, in canvas px.
    px: f64,
    py: f64,
    /// The canvas px in one mm of the symbol.
    k: f64,
    /// The size relative to `px_per_mm`: 1, or less when the symbol is too
    /// large for the box.
    fit: f64,
};

/// Place `sym` in the middle of a box of `avail_w` x `avail_h` px about
/// (`cx`, `cy`), at `px_per_mm`, smaller if it does not fit. Some pivots lie
/// outside the drawing (AIRARE02P: 18 mm below and right of it), so the box
/// fits the union of the drawing and the pivot.
pub fn fitSymbol(sym: *const render.symbols.Symbol, cx: f64, cy: f64, avail_w: f64, avail_h: f64, px_per_mm: f64) SymbolFit {
    const b = render.symbols.bounds(sym, 1.0) orelse [4]f64{ -1, -1, 1, 1 };
    const u = [4]f64{ @min(b[0], 0), @min(b[1], 0), @max(b[2], 0), @max(b[3], 0) };
    const w_px = (u[2] - u[0]) * px_per_mm;
    const h_px = (u[3] - u[1]) * px_per_mm;
    const fit = @min(1.0, @min(avail_w / @max(w_px, 1e-3), avail_h / @max(h_px, 1e-3)));
    const k = px_per_mm * fit;
    return .{
        .b = b,
        .px = cx - (u[0] + u[2]) / 2 * k,
        .py = cy - (u[1] + u[3]) / 2 * k,
        .k = k,
        .fit = fit,
    };
}

/// Draw the pivot of a symbol as a cross of `arm` px, over the other draws.
pub fn drawPivot(sf: rs.Surface, upp: f64, px: f64, py: f64, arm: f64, width: f64, color: []const u8) !void {
    const h = [_]rs.TilePoint{ pt(upp, px - arm, py), pt(upp, px + arm, py) };
    const v = [_]rs.TilePoint{ pt(upp, px, py - arm), pt(upp, px, py + arm) };
    const lines = [_][]const rs.TilePoint{ &h, &v };
    const top_meta = rs.FeatureMeta{ .display_category = 0, .display_priority = 99 };
    try sf.beginFeature(&top_meta);
    try sf.strokeLine(color, width, .solid, &lines, null);
    try sf.endFeature();
}

/// Fill a box of `w` x `h` px at (`x`, `y`) with the pattern `id` at
/// `px_per_mm`. A cell too large for `min_repeats` repeats along each side is
/// drawn at a smaller density. The lattice starts at (`ox`, `oy`) px. Gives
/// the density relative to `px_per_mm`, or null when the store has no such
/// pattern.
pub fn drawPatternBox(a: std.mem.Allocator, ps: *render.pixel.PixelSurface, store: render.symbols.SymbolStore, id: []const u8, upp: f64, x: f64, y: f64, w: f64, h: f64, px_per_mm: f64, min_repeats: f64, ox: f64, oy: f64) !?f64 {
    const full = store.getPattern(id, @floatCast(px_per_mm)) orelse return null;
    const big: f64 = @floatFromInt(@max(@max(full.w, full.h), 1));
    const fit = if (min_repeats > 0) @min(1.0, @min(w, h) / (min_repeats * big)) else 1.0;
    const cell = if (fit < 1.0) store.getPattern(id, @floatCast(px_per_mm * fit)) orelse full else full;
    // A copy with its own phase. The copy shares the pixels of the cell.
    const phased = try a.create(render.canvas.Pattern);
    phased.* = cell.*;
    phased.ox = @intFromFloat(@round(ox));
    phased.oy = @intFromFloat(@round(oy));
    const ring = [_]rs.TilePoint{ pt(upp, x, y), pt(upp, x + w, y), pt(upp, x + w, y + h), pt(upp, x, y + h), pt(upp, x, y) };
    const rings = [_][]const rs.TilePoint{&ring};
    const m = rs.FeatureMeta{ .display_category = 0 };
    const sf = ps.asSurface();
    try sf.beginFeature(&m);
    try ps.fillPatternCell(&rings, phased);
    try sf.endFeature();
    return fit;
}

/// Draw the line style `id` along `line`, in canvas px. A style in the
/// complex line style table walks its period at `size_scale`. Any other style
/// is one stroke with the pen of `xml`, or with `fallback` when `xml` has none.
pub fn drawLinestyle(a: std.mem.Allocator, ps: *render.pixel.PixelSurface, upp: f64, id: []const u8, xml: []const u8, line: []const [2]f64, size_scale: f64, fallback: []const u8) !void {
    if (line.len < 2) return;
    const sf = ps.asSurface();
    const m = rs.FeatureMeta{ .display_category = 0 };
    if (linestyle.lookup(id)) |info| {
        // The walk keeps an embedded symbol only inside one tile, so the line
        // is drawn in local units from an origin at the corner of its extent.
        var x0 = line[0][0];
        var y0 = line[0][1];
        for (line) |q| {
            x0 = @min(x0, q[0]);
            y0 = @min(y0, q[1]);
        }
        ps.origin = .{ .x = @floatCast(x0), .y = @floatCast(y0) };
        defer ps.origin = .{ .x = 0, .y = 0 };
        const fp = try a.alloc(tile.FPoint, line.len);
        for (line, 0..) |p, i| fp[i] = .{ .x = (p[0] - x0) * upp, .y = (p[1] - y0) * upp };
        try sf.beginFeature(&m);
        try linestyle.drawComplexRun(a, fp, 0, info, info.color_token, size_scale, true, sf);
        try sf.endFeature();
    } else {
        // A style with no repeat interval: one stroke with its pen.
        const parsed = style.parseLineStyle(a, xml) catch style.ParsedLine{};
        const pen = if (parsed.pen_color.len > 0) parsed.pen_color else fallback;
        const w = @max(parsed.pen_width * PX_PER_MM, 0.9); // strokeLine applies the device scale
        const tp = try a.alloc(rs.TilePoint, line.len);
        for (line, 0..) |p, i| tp[i] = pt(upp, p[0], p[1]);
        const lines = [_][]const rs.TilePoint{tp};
        try sf.beginFeature(&m);
        try sf.strokeLine(pen, w, .solid, &lines, null);
        try sf.endFeature();
    }
}

// ---- One item to a PNG -----------------------------------------------------

fn findEmbedded(entries: anytype, id: []const u8) ?[]const u8 {
    for (entries) |e| if (std.mem.eql(u8, e.name, id)) return e.bytes;
    return null;
}

pub const PngError = error{ InvalidParams, OutOfMemory, PatternTooLarge, RenderFailed };

/// The PNG of one catalogue item, drawn by the pixel path of the engine.
/// Gives null when the catalogue has no item with that kind and ID. The PNG
/// is owned by `alloc`. PatternTooLarge: the cell of the pattern at the
/// scale and pixel ratio of `p` is over MAX_PATTERN_CELL_PX on a side.
/// RenderFailed: the catalogue or the colour profile in the library does not
/// load, or the drawing fails. `fault` gives the text of each limit.
pub fn png(alloc: std.mem.Allocator, item: Item, p: Params) PngError!?[]u8 {
    try check(p);
    return drawPng(alloc, item, p) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.PatternTooLarge => error.PatternTooLarge,
        else => error.RenderFailed,
    };
}

/// The reason that `png` gives InvalidParams or PatternTooLarge, in `buf`:
/// the field and its limit, or the pattern, its cell in device px, and the
/// cap. Null when neither applies.
pub fn fault(buf: []u8, item: Item, p: Params) ?[]const u8 {
    if (paramsFault(buf, p)) |text| return text;
    if (item.kind != .pattern) return null;
    const c = patternCellPx(item.id, p) orelse return null;
    if (@max(c[0], c[1]) <= MAX_PATTERN_CELL_PX) return null;
    return say(buf, "the cell of pattern {s} is {d} x {d} px; the cap is {d} px", .{ item.id, c[0], c[1], MAX_PATTERN_CELL_PX });
}

/// The lattice of an area fill: v1.x, v2.x, and v2.y, in mm.
fn lattice(xml: []const u8) [3]f64 {
    const v1 = tagText(xml, "v1") orelse "";
    const v2 = tagText(xml, "v2") orelse "";
    var out: [3]f64 = undefined;
    for ([_]?[]const u8{ tagText(v1, "x"), tagText(v2, "x"), tagText(v2, "y") }, 0..) |t, i|
        out[i] = std.fmt.parseFloat(f64, t orelse "0") catch 0;
    return out;
}

/// The cell of the area fill pattern `id`, in mm: the width and the height.
/// A staggered lattice repeats after two rows, so its cell is two rows high.
/// Null when the catalogue has no such pattern.
pub fn patternCell(id: []const u8) ?[2]f64 {
    const l = lattice(findEmbedded(embedded.areafills, id) orelse return null);
    const rows: f64 = if (@abs(l[1]) > 1e-6) 2 else 1;
    return .{ l[0], l[2] * rows };
}

/// The cell of the pattern `id` in device px at the scale and pixel ratio of
/// `p`, rounded as the symbol store rounds it. Null when the catalogue has no
/// such pattern. `p` must pass `check`.
pub fn patternCellPx(id: []const u8, p: Params) ?[2]u32 {
    const l = lattice(findEmbedded(embedded.areafills, id) orelse return null);
    const ppm: f64 = @as(f32, @floatCast(PX_PER_MM * p.scale * p.pixel_ratio));
    const rows: u32 = if (@abs(l[1]) > 1e-6) 2 else 1;
    const w: u32 = @intFromFloat(@max(@round(l[0] * ppm), 0));
    const row: u32 = @intFromFloat(@max(@round(l[2] * ppm), 0));
    return .{ w, row * rows };
}

fn drawPng(alloc: std.mem.Allocator, item: Item, p: Params) !?[]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const colors = try chart.sharedColors();
    const store = (try chart.sharedStore(p.palette)).asStore();

    const r = p.pixel_ratio;
    const w_px: u32 = @intFromFloat(@round(@as(f64, @floatFromInt(p.px_w)) * r));
    const h_px: u32 = @intFromFloat(@round(@as(f64, @floatFromInt(p.px_h)) * r));
    const wf: f64 = @floatFromInt(w_px);
    const hf: f64 = @floatFromInt(h_px);
    // One tile spans the whole canvas, so a line style keeps every embedded
    // symbol. The size scale makes the device scale scale * ratio.
    const ppt: f64 = @floatFromInt(@max(w_px, h_px));
    const upp = @as(f64, @floatFromInt(tile.EXTENT)) / ppt;
    const dev = p.scale * r;

    var settings = render.resolve.Settings{};
    settings.ignore_scamin = true;
    settings.show_inform_callouts = true;
    settings.data_quality = true;
    settings.size_scale = dev * 256.0 / ppt;

    var ps = render.pixel.PixelSurface.initCanvas(a, colors, p.palette, &settings, 14.0, 0, w_px, h_px, @floatCast(ppt), @intCast(tile.EXTENT));
    ps.store = store;
    ps.bg_token = p.ground;
    const sf = ps.asSurface();
    try sf.beginScene(14);
    const m = rs.FeatureMeta{ .display_category = 0 };

    switch (item.kind) {
        .symbol => {
            const sym = store.get(item.id) orelse return null;
            const ppm = PX_PER_MM * dev;
            // No fit: the scale sets the size. The box is the whole canvas.
            const f = fitSymbol(sym, wf / 2, hf / 2, std.math.inf(f64), std.math.inf(f64), ppm);
            if (p.bbox) {
                const rad = p.rotation_deg * std.math.pi / 180.0;
                const c = @cos(rad);
                const s = @sin(rad);
                const corners = [_][2]f64{ .{ f.b[0], f.b[1] }, .{ f.b[2], f.b[1] }, .{ f.b[2], f.b[3] }, .{ f.b[0], f.b[3] }, .{ f.b[0], f.b[1] } };
                var ring: [5]rs.TilePoint = undefined;
                for (corners, 0..) |q, i| {
                    const lx = q[0] * f.k;
                    const ly = q[1] * f.k;
                    ring[i] = pt(upp, f.px + lx * c - ly * s, f.py + lx * s + ly * c);
                }
                const rings = [_][]const rs.TilePoint{&ring};
                try sf.beginFeature(&m);
                try sf.strokeLine("CHGRD", 0.6 * r, .solid, &rings, null);
                try sf.endFeature();
            }
            try sf.beginFeature(&m);
            try sf.drawSymbol(item.id, pt(upp, f.px, f.py), p.rotation_deg, SYMBOL_SCALE, false, .point, null);
            try sf.endFeature();
            if (p.pivot) try drawPivot(sf, upp, f.px, f.py, 4 * r, 0.8 * r, "CHRED");
        },
        .pattern => {
            if (findEmbedded(embedded.areafills, item.id) == null) return null;
            const fit = try drawPatternBox(a, &ps, store, item.id, upp, 0, 0, wf, hf, PX_PER_MM * dev, 0, p.phase_x * r, p.phase_y * r);
            if (fit == null) {
                const c = patternCellPx(item.id, p).?;
                return if (@max(c[0], c[1]) > MAX_PATTERN_CELL_PX) error.PatternTooLarge else error.RenderFailed;
            }
        },
        .linestyle => {
            const xml = findEmbedded(embedded.linestyles, item.id) orelse return null;
            // The line spans the box less a margin, through its middle. A small
            // box has a smaller margin, so the line keeps a length above zero.
            const mx = @min(12 * r, wf / 4);
            const my = @min(12 * r, hf / 4);
            const ang = p.angle_deg * std.math.pi / 180.0;
            // The longest chord at this angle that stays inside the box.
            const ax = @abs(@cos(ang));
            const ay = @abs(@sin(ang));
            const hx = if (ax > 1e-9) (wf / 2 - mx) / ax else std.math.inf(f64);
            const hy = if (ay > 1e-9) (hf / 2 - my) / ay else std.math.inf(f64);
            const half_len = @max(if (p.length_px > 0) p.length_px * r / 2 else @min(hx, hy), 1);
            const n = 96;
            var pts: [n + 1][2]f64 = undefined;
            const ux = @cos(ang);
            const uy = @sin(ang);
            // The normal, to the left of the direction.
            const nx = uy;
            const ny = -ux;
            const sag = p.curve * 2 * half_len;
            var lo = [2]f64{ std.math.inf(f64), std.math.inf(f64) };
            var hi = [2]f64{ -std.math.inf(f64), -std.math.inf(f64) };
            for (0..n + 1) |i| {
                const t = @as(f64, @floatFromInt(i)) / n * 2 - 1; // -1 .. 1
                const along = t * half_len;
                const off = sag * (1 - t * t);
                pts[i] = .{ along * ux + off * nx, along * uy + off * ny };
                for (0..2) |j| {
                    lo[j] = @min(lo[j], pts[i][j]);
                    hi[j] = @max(hi[j], pts[i][j]);
                }
            }
            // A bent line can leave the box: shrink it to fit, and centre it.
            const fx = (wf - 2 * mx) / @max(hi[0] - lo[0], 1e-9);
            const fy = (hf - 2 * my) / @max(hi[1] - lo[1], 1e-9);
            const k = @min(1.0, @min(fx, fy));
            for (&pts) |*q| {
                q[0] = wf / 2 + (q[0] - (lo[0] + hi[0]) / 2) * k;
                q[1] = hf / 2 + (q[1] - (lo[1] + hi[1]) / 2) * k;
            }
            try drawLinestyle(a, &ps, upp, item.id, xml, &pts, settings.size_scale, "CHBLK");
        },
    }
    return try sf.endScene(alloc);
}

// ---- The list --------------------------------------------------------------

/// The text between `<tag>` and `</tag>` in `xml`, or null.
pub fn tagText(xml: []const u8, comptime tag: []const u8) ?[]const u8 {
    const i = std.mem.indexOf(u8, xml, "<" ++ tag ++ ">") orelse return null;
    const start = i + tag.len + 2;
    const j = std.mem.indexOfPos(u8, xml, start, "</" ++ tag ++ ">") orelse return null;
    return std.mem.trim(u8, xml[start..j], " \t\r\n");
}

/// The `exposition="…"` of the S100Meta line of a line style or area fill.
fn exposition(xml: []const u8) []const u8 {
    const key = "exposition=\"";
    const i = std.mem.indexOf(u8, xml, key) orelse return "";
    const start = i + key.len;
    const j = std.mem.indexOfScalarPos(u8, xml, start, '"') orelse return "";
    return xml[start..j];
}

/// The description of each colour token in the colour profile.
fn colorDescription(profile: []const u8, token: []const u8) []const u8 {
    var buf: [64]u8 = undefined;
    const key = std.fmt.bufPrint(&buf, "token=\"{s}\"", .{token}) catch return "";
    const i = std.mem.indexOf(u8, profile, key) orelse return "";
    const end = std.mem.indexOfPos(u8, profile, i, "</color>") orelse return "";
    return tagText(profile[i..end], "description") orelse "";
}

fn lessName(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The items of the embedded catalogue as JSON, sorted by ID:
///
///     {"px_per_mm":N,
///      "symbols":[{"id","desc","bounds":[x0,y0,x1,y1]}],
///      "linestyles":[{"id","desc"}],
///      "patterns":[{"id","desc","cell":[w,h]}],
///      "colors":{"day":[{"token","desc","hex","rgb":[r,g,b]}],"dusk":[…],"night":[…]}}
///
/// `px_per_mm` is the number of CSS px in one mm of an item at scale 1.
/// `bounds` is the extent of the drawing of a symbol about its pivot, in mm.
/// `cell` is the lattice cell of a pattern, in mm (`patternCell`). The cell
/// in device px is cell * px_per_mm * scale * pixel ratio; above
/// MAX_PATTERN_CELL_PX on a side, `png` gives PatternTooLarge.
/// The JSON is owned by `alloc`.
pub fn list(alloc: std.mem.Allocator) error{OutOfMemory}![]u8 {
    return buildList(alloc) catch |e| switch (e) {
        error.OutOfMemory, error.WriteFailed => error.OutOfMemory,
    };
}

fn buildList(alloc: std.mem.Allocator) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const colors = try chart.sharedColors();
    const store = (try chart.sharedStore(.day)).asStore();
    const profile = embedded.colorprofile[0].bytes;

    var out: std.Io.Writer.Allocating = .init(alloc);
    errdefer out.deinit();
    var js: std.json.Stringify = .{ .writer = &out.writer };

    try js.beginObject();
    try js.objectField("px_per_mm");
    try js.write(PX_PER_MM);
    try js.objectField("symbols");
    try js.beginArray();
    for (try sortedNames(a, embedded.symbols)) |e| {
        try js.beginObject();
        try js.objectField("id");
        try js.write(e.name);
        try js.objectField("desc");
        try js.write(tagText(e.bytes, "desc") orelse "");
        try js.objectField("bounds");
        const b: [4]f64 = if (store.get(e.name)) |sym| render.symbols.bounds(sym, 1.0) orelse .{ 0, 0, 0, 0 } else .{ 0, 0, 0, 0 };
        try js.beginArray();
        for (b) |v| try js.write(@round(v * 100) / 100);
        try js.endArray();
        try js.endObject();
    }
    try js.endArray();
    inline for (.{ .{ "linestyles", embedded.linestyles }, .{ "patterns", embedded.areafills } }) |kv| {
        try js.objectField(kv[0]);
        try js.beginArray();
        for (try sortedNames(a, kv[1])) |e| {
            try js.beginObject();
            try js.objectField("id");
            try js.write(e.name);
            try js.objectField("desc");
            try js.write(exposition(e.bytes));
            if (comptime std.mem.eql(u8, kv[0], "patterns")) {
                const c = patternCell(e.name).?;
                try js.objectField("cell");
                try js.write([2]f64{ @round(c[0] * 1e4) / 1e4, @round(c[1] * 1e4) / 1e4 });
            }
            try js.endObject();
        }
        try js.endArray();
    }
    try js.objectField("colors");
    try js.beginObject();
    for ([_]Palette{ .day, .dusk, .night }) |pal| {
        try js.objectField(@tagName(pal));
        const map = &colors.maps[@backingInt(pal)];
        var names = std.ArrayList([]const u8).empty;
        var it = map.keyIterator();
        while (it.next()) |k| try names.append(a, k.*);
        std.mem.sort([]const u8, names.items, {}, lessName);
        try js.beginArray();
        for (names.items) |name| {
            const c = map.get(name).?;
            var hex: [7]u8 = undefined;
            _ = std.fmt.bufPrint(&hex, "#{x:0>2}{x:0>2}{x:0>2}", .{ c.r, c.g, c.b }) catch unreachable;
            try js.beginObject();
            try js.objectField("token");
            try js.write(name);
            try js.objectField("desc");
            try js.write(colorDescription(profile, name));
            try js.objectField("hex");
            try js.write(&hex);
            try js.objectField("rgb");
            try js.write([3]u16{ c.r, c.g, c.b });
            try js.endObject();
        }
        try js.endArray();
    }
    try js.endObject();
    try js.endObject();
    return out.toOwnedSlice();
}

const Named = struct { name: []const u8, bytes: []const u8 };

fn lessNamed(_: void, x: Named, y: Named) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

fn sortedNames(a: std.mem.Allocator, entries: anytype) ![]Named {
    const out = try a.alloc(Named, entries.len);
    for (entries, 0..) |e, i| out[i] = .{ .name = e.name, .bytes = e.bytes };
    std.mem.sort(Named, out, {}, lessNamed);
    return out;
}

test "check rejects a number that is not finite and a box too large" {
    try check(.{});
    try std.testing.expectError(error.InvalidParams, check(.{ .scale = std.math.nan(f64) }));
    try std.testing.expectError(error.InvalidParams, check(.{ .px_w = MAX_PX + 1 }));
    try std.testing.expectError(error.InvalidParams, check(.{ .pixel_ratio = 17 }));
    try std.testing.expectError(error.InvalidParams, check(.{ .px_w = 4096, .pixel_ratio = 2 }));
    try std.testing.expectError(error.InvalidParams, check(.{ .curve = 2 }));
    try std.testing.expectError(error.InvalidParams, check(.{ .length_px = -1 }));
    try std.testing.expectError(error.InvalidParams, check(.{ .length_px = MAX_PX + 1 }));
}
