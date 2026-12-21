//! `tile57 sheet` writes a PDF of the whole portrayal catalogue, laid out like
//! the symbol pages of the IHO portrayal specifications: the symbols, the area
//! fill patterns, the line styles, and the colors of one palette.
//!
//! Each section draws through the vector PDF path of the engine: the pixel
//! surface buffers the symbols, patterns, line styles, and text, and paints
//! each page onto one PdfCanvas. One canvas px is one PDF point, and the
//! surface draws symbols at the S-52 screen pitch of 2.835 px per mm, so a
//! symbol prints at its true size in millimetres.

const std = @import("std");
const engine = @import("engine");
const render = @import("render");
const sprite = @import("sprite");
const bundle = @import("bundle");
const style = @import("style");
const catalog_embed = @import("catalog");
const common = @import("common.zig");

const rs = render.surface;
const linestyle = engine.scene.linestyle;
const tile = engine.tile;
const SYMBOL_SCALE = render.sndfrm.SYMBOL_SCALE;

/// A4 portrait, in points.
const PAGE_W: u32 = 595;
const PAGE_H: u32 = 842;
const MARGIN: f64 = 36;
/// Surface units per point: the surface is one 256 px tile of tile.EXTENT units.
const UNITS: f64 = @as(f64, @floatFromInt(tile.EXTENT)) / 256.0;
/// Points per millimetre at the S-52 screen pitch.
const PT_PER_MM: f64 = SYMBOL_SCALE * 100.0;

const SYM_COLS = 4;
const SYM_ROWS = 6;
/// The largest side of a pattern box, in points, when the cell allows two
/// or more repeats.
const PAT_BOX: f64 = 150;
/// The most repeats of a pattern cell along each side of its box.
const PAT_REPEATS: f64 = 3;
const LINE_MM: f64 = 60;
const LINE_ROW: f64 = 26;
const COLOR_ROW: f64 = 16;
const COLOR_COLS = 3;

/// What the sheet holds, for the report and the tests.
pub const Stats = struct {
    symbols: usize = 0,
    /// Symbols the catalogue lists that the surface cannot draw. Each still
    /// gets a cell with its ID.
    symbols_blank: usize = 0,
    patterns: usize = 0,
    /// Patterns the surface cannot draw. Each still gets a cell with its ID.
    patterns_blank: usize = 0,
    linestyles: usize = 0,
    colors: usize = 0,
    pages: usize = 0,
};

pub const Result = struct { pdf: []u8, stats: Stats };

/// The source counts of a catalogue, for the tests.
pub const Counts = struct { symbols: usize, patterns: usize, linestyles: usize, colors: usize };

pub const Palette = render.resolve.PaletteId;

fn cssName(p: Palette) []const u8 {
    return switch (p) {
        .day => bundle.DEFAULT_CSS,
        .dusk => bundle.DUSK_CSS,
        .night => bundle.NIGHT_CSS,
    };
}

fn lessSvg(_: void, x: sprite.SvgSrc, y: sprite.SvgSrc) bool {
    return std.mem.lessThan(u8, x.id, y.id);
}
fn lessFill(_: void, x: sprite.AreaFillSrc, y: sprite.AreaFillSrc) bool {
    return std.mem.lessThan(u8, x.id, y.id);
}
fn lessLine(_: void, x: style.LineStyleSrc, y: style.LineStyleSrc) bool {
    return std.mem.lessThan(u8, x.id, y.id);
}
fn lessStr(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The text between `<tag>` and `</tag>` in `xml`, or null.
fn tagText(xml: []const u8, comptime tag: []const u8) ?[]const u8 {
    const i = std.mem.indexOf(u8, xml, "<" ++ tag ++ ">") orelse return null;
    const start = i + tag.len + 2;
    const j = std.mem.indexOfPos(u8, xml, start, "</" ++ tag ++ ">") orelse return null;
    return std.mem.trim(u8, xml[start..j], " \t\r\n");
}

/// The `version="…"` of the portrayalCatalog element, or null.
fn catalogueVersion(xml: []const u8) ?[]const u8 {
    const root = std.mem.indexOf(u8, xml, "portrayalCatalog") orelse return null;
    const key = "version=\"";
    const i = std.mem.indexOfPos(u8, xml, root, key) orelse return null;
    const start = i + key.len;
    const j = std.mem.indexOfScalarPos(u8, xml, start, '"') orelse return null;
    return xml[start..j];
}

/// Lays out the pages. Each page is one pixel surface, painted onto the
/// shared PdfCanvas when the next page starts.
const Sheet = struct {
    a: std.mem.Allocator,
    colors: *const render.resolve.Colors,
    palette: Palette,
    settings: *const render.resolve.Settings,
    store: render.symbols.SymbolStore,
    pc: render.pdf.PdfCanvas,
    ps: ?*render.pixel.PixelSurface = null,
    page_no: usize = 0,

    const meta = rs.FeatureMeta{ .display_category = 0 };

    fn surf(s: *Sheet) rs.Surface {
        return s.ps.?.asSurface();
    }

    fn pt(x: f64, y: f64) rs.TilePoint {
        return .{ .x = @intFromFloat(@round(x * UNITS)), .y = @intFromFloat(@round(y * UNITS)) };
    }

    /// Finish the current page, if any, and start a new one with `heading`.
    fn newPage(s: *Sheet, heading: []const u8) !void {
        try s.flush();
        const ps = try s.a.create(render.pixel.PixelSurface);
        ps.* = render.pixel.PixelSurface.initView(s.a, s.colors, s.palette, s.settings, 14.0, PAGE_W, PAGE_H, 256, @intCast(tile.EXTENT));
        ps.store = s.store;
        s.ps = ps;
        s.page_no += 1;
        const sf = s.surf();
        try sf.beginScene(14);
        // The page ground: the UI background of the palette, so the sheet reads in each palette.
        try s.rect(0, 0, PAGE_W, PAGE_H, "UIBCK", null, -1);
        if (heading.len > 0) {
            try s.text(heading, MARGIN, MARGIN, 14, .bold, "left", "top", "CHBLK");
            try s.hline(MARGIN, MARGIN + 20, @as(f64, PAGE_W) - MARGIN, 0.5, "CHGRD");
        }
        var buf: [32]u8 = undefined;
        const num = try std.fmt.bufPrint(&buf, "{d}", .{s.page_no});
        try s.text(num, @as(f64, PAGE_W) / 2, @as(f64, PAGE_H) - MARGIN / 2, 8, .regular, "center", "middle", "CHBLK");
    }

    fn flush(s: *Sheet) !void {
        const ps = s.ps orelse return;
        try ps.paintPdfPage(&s.pc);
        try s.pc.newPage();
        s.ps = null;
    }

    /// Paint the last page and assemble the document.
    fn finish(s: *Sheet, out: std.mem.Allocator) ![]u8 {
        const ps = s.ps orelse return error.NoPages;
        try ps.paintPdfPage(&s.pc);
        s.ps = null;
        return s.pc.finish(out);
    }

    fn text(s: *Sheet, str: []const u8, x: f64, y: f64, size: f64, weight: render.font.Weight, halign: []const u8, valign: []const u8, color: []const u8) !void {
        const sf = s.surf();
        const st = rs.TextStyle{ .color = color, .font_size = size, .weight = weight, .halign = halign, .valign = valign, .group = 11 };
        try sf.beginFeature(&meta);
        try sf.drawText(str, &st, pt(x, y));
        try sf.endFeature();
    }

    fn hline(s: *Sheet, x0: f64, y: f64, x1: f64, w: f64, color: []const u8) !void {
        const line = [_]rs.TilePoint{ pt(x0, y), pt(x1, y) };
        try s.stroke(&line, w, color);
    }

    fn stroke(s: *Sheet, line: []const rs.TilePoint, w: f64, color: []const u8) !void {
        const sf = s.surf();
        const lines = [_][]const rs.TilePoint{line};
        try sf.beginFeature(&meta);
        try sf.strokeLine(color, w, .solid, &lines, null);
        try sf.endFeature();
    }

    /// A filled rectangle (fill token or null) with an outline (token or null).
    /// `prio` orders it among the other draws of the page.
    fn rect(s: *Sheet, x: f64, y: f64, w: f64, h: f64, fill: ?[]const u8, outline: ?[]const u8, prio: i64) !void {
        const sf = s.surf();
        const ring = [_]rs.TilePoint{ pt(x, y), pt(x + w, y), pt(x + w, y + h), pt(x, y + h), pt(x, y) };
        const rings = [_][]const rs.TilePoint{&ring};
        const m = rs.FeatureMeta{ .display_category = 0, .display_priority = prio };
        try sf.beginFeature(&m);
        if (fill) |f| try sf.fillArea(f, &rings, null);
        if (outline) |o| try sf.strokeLine(o, 0.3, .solid, &rings, null);
        try sf.endFeature();
    }
};

/// Split `str` into lines of at most `max` bytes, at spaces where it can.
fn wrap(a: std.mem.Allocator, str: []const u8, max: usize, max_lines: usize) ![]const []const u8 {
    var lines = std.ArrayList([]const u8).empty;
    var rest = std.mem.trim(u8, str, " ");
    while (rest.len > 0 and lines.items.len < max_lines) {
        if (rest.len <= max) {
            try lines.append(a, rest);
            break;
        }
        var cut = max;
        while (cut > 0 and rest[cut] != ' ') cut -= 1;
        if (cut == 0) cut = max;
        var line = rest[0..cut];
        rest = std.mem.trim(u8, rest[cut..], " ");
        if (lines.items.len + 1 == max_lines and rest.len > 0) {
            line = try std.fmt.allocPrint(a, "{s}…", .{std.mem.trimEnd(u8, line[0..@min(line.len, max - 1)], " ")});
        }
        try lines.append(a, line);
    }
    return lines.items;
}

fn drawSymbols(s: *Sheet, srcs: []const sprite.SvgSrc, stats: *Stats) !void {
    const cell_w = (@as(f64, PAGE_W) - 2 * MARGIN) / SYM_COLS;
    const top = MARGIN + 30;
    const cell_h = (@as(f64, PAGE_H) - top - MARGIN) / SYM_ROWS;
    const area_h = cell_h - 30;
    for (srcs, 0..) |src, i| {
        const slot = i % (SYM_COLS * SYM_ROWS);
        if (slot == 0) try s.newPage("1  Symbols");
        const cx = MARGIN + @as(f64, @floatFromInt(slot % SYM_COLS)) * cell_w;
        const cy = top + @as(f64, @floatFromInt(slot / SYM_COLS)) * cell_h;
        try s.text(src.id, cx + 4, cy + area_h + 4, 8, .bold, "left", "top", "CHBLK");
        const desc = tagText(src.svg, "desc") orelse "";
        for (try wrap(s.a, desc, 34, 2), 0..) |line, k| {
            try s.text(line, cx + 4, cy + area_h + 15 + 8 * @as(f64, @floatFromInt(k)), 6, .regular, "left", "top", "CHBLK");
        }
        const sym = s.store.get(src.id) orelse {
            try s.text("(cannot draw)", cx + cell_w / 2, cy + area_h / 2, 7, .regular, "center", "middle", "CHGRD");
            stats.symbols_blank += 1;
            continue;
        };
        stats.symbols += 1;
        // The extent about the pivot, in mm; then the scale that fits the area.
        const b = render.symbols.bounds(sym, 1.0) orelse [4]f64{ -1, -1, 1, 1 };
        const w_pt = (b[2] - b[0]) * PT_PER_MM;
        const h_pt = (b[3] - b[1]) * PT_PER_MM;
        const fit = @min(1.0, @min((cell_w - 12) / @max(w_pt, 1e-3), (area_h - 8) / @max(h_pt, 1e-3)));
        const k = PT_PER_MM * fit;
        // Place the pivot so the box sits in the middle of the area.
        const px = cx + cell_w / 2 - (b[0] + b[2]) / 2 * k;
        const py = cy + area_h / 2 - (b[1] + b[3]) / 2 * k;
        try s.rect(px + b[0] * k, py + b[1] * k, (b[2] - b[0]) * k, (b[3] - b[1]) * k, null, "CHGRD", 0);
        const sf = s.surf();
        const m = Sheet.meta;
        try sf.beginFeature(&m);
        try sf.drawSymbol(src.id, Sheet.pt(px, py), 0, SYMBOL_SCALE * fit, false, .point, null);
        try sf.endFeature();
        // The pivot: a small red cross, drawn over the symbol.
        const arm = 3.0;
        const h = [_]rs.TilePoint{ Sheet.pt(px - arm, py), Sheet.pt(px + arm, py) };
        const v = [_]rs.TilePoint{ Sheet.pt(px, py - arm), Sheet.pt(px, py + arm) };
        const lines = [_][]const rs.TilePoint{ &h, &v };
        const top_meta = rs.FeatureMeta{ .display_category = 0, .display_priority = 99 };
        try sf.beginFeature(&top_meta);
        try sf.strokeLine("CHRED", 0.4, .solid, &lines, null);
        try sf.endFeature();
        if (fit < 1.0) {
            var buf: [32]u8 = undefined;
            const note = try std.fmt.bufPrint(&buf, "shown at {d}%", .{@round(fit * 100)});
            try s.text(try s.a.dupe(u8, note), cx + cell_w - 4, cy + area_h + 4, 6, .regular, "right", "top", "CHGRD");
        }
    }
}

fn drawPatterns(s: *Sheet, fills: []const sprite.AreaFillSrc, stats: *Stats) !void {
    const top = MARGIN + 30;
    const right = @as(f64, PAGE_W) - MARGIN;
    const bottom = @as(f64, PAGE_H) - MARGIN;
    const label_h = 22;
    // A flow layout: boxes left to right, then the next row.
    var cur_x: f64 = MARGIN;
    var cur_y: f64 = top;
    var row_h: f64 = 0;
    try s.newPage("2  Area fill patterns");
    for (fills) |f| {
        stats.patterns += 1;
        // The surface rasterizes the repeat cell at PT_PER_MM, the same
        // density as its fillPattern call.
        const cell = s.store.getPattern(f.id, @floatCast(PT_PER_MM));
        const pw: f64 = if (cell) |c| @floatFromInt(@max(c.w, 1)) else 60;
        const ph: f64 = if (cell) |c| @floatFromInt(@max(c.h, 1)) else 60;
        const nx = std.math.clamp(@floor(PAT_BOX / pw), 1, PAT_REPEATS);
        const ny = std.math.clamp(@floor(PAT_BOX / ph), 1, PAT_REPEATS);
        const w = nx * pw;
        const h = ny * ph;
        // The canvas tiles a pattern from the page origin. Put the box on
        // the lattice of its cell, so that the box shows whole repeats.
        var x = @ceil(cur_x / pw) * pw;
        if (x + w > right and cur_x > MARGIN) {
            cur_x = MARGIN;
            cur_y += row_h;
            row_h = 0;
            x = @ceil(cur_x / pw) * pw;
        }
        var y = @ceil(cur_y / ph) * ph;
        if (y + h + label_h > bottom) {
            try s.newPage("2  Area fill patterns");
            cur_x = MARGIN;
            cur_y = top;
            row_h = 0;
            x = @ceil(cur_x / pw) * pw;
            y = @ceil(cur_y / ph) * ph;
        }
        const label_w = @max(w, 110);
        cur_x = x + label_w + 18;
        row_h = @max(row_h, y + h + label_h + 10 - cur_y);
        if (cell == null) {
            try s.text(f.id, x, y, 8, .bold, "left", "top", "CHBLK");
            try s.text("(cannot draw)", x, y + 12, 7, .regular, "left", "top", "CHGRD");
            stats.patterns_blank += 1;
            continue;
        }
        const ring = [_]rs.TilePoint{ Sheet.pt(x, y), Sheet.pt(x + w, y), Sheet.pt(x + w, y + h), Sheet.pt(x, y + h), Sheet.pt(x, y) };
        const rings = [_][]const rs.TilePoint{&ring};
        const sf = s.surf();
        const m = Sheet.meta;
        try sf.beginFeature(&m);
        try sf.fillPattern(f.id, &rings);
        try sf.endFeature();
        try s.rect(x, y, w, h, null, "CHGRD", 1);
        try s.text(f.id, x, y + h + 4, 8, .bold, "left", "top", "CHBLK");
        const reps = try std.fmt.allocPrint(s.a, "{d} x {d} repeats", .{ nx, ny });
        try s.text(reps, x, y + h + 14, 6, .regular, "left", "top", "CHBLK");
    }
}

fn drawLinestyles(s: *Sheet, srcs: []const style.LineStyleSrc, stats: *Stats) !void {
    const top = MARGIN + 34;
    const per_page: usize = @intFromFloat(@floor((@as(f64, PAGE_H) - top - MARGIN) / LINE_ROW));
    const x0 = MARGIN + 120;
    const len = LINE_MM * PT_PER_MM;
    for (srcs, 0..) |src, i| {
        const slot = i % per_page;
        if (slot == 0) try s.newPage("3  Line styles");
        const y = top + @as(f64, @floatFromInt(slot)) * LINE_ROW + LINE_ROW / 2;
        try s.text(src.id, MARGIN, y, 8, .bold, "left", "middle", "CHBLK");
        stats.linestyles += 1;
        const ps = s.ps.?;
        if (linestyle.lookup(src.id)) |info| {
            // The walk keeps an embedded symbol only inside one tile, so the
            // sample is drawn in local units from an origin at its start.
            ps.origin = .{ .x = @floatCast(x0), .y = @floatCast(y) };
            defer ps.origin = .{ .x = 0, .y = 0 };
            const sample = [_]tile.FPoint{ .{ .x = 0, .y = 0 }, .{ .x = len * UNITS, .y = 0 } };
            const sf = s.surf();
            const m = Sheet.meta;
            try sf.beginFeature(&m);
            try linestyle.drawComplexRun(s.a, &sample, 0, info, info.color_token, 1.0, true, sf);
            try sf.endFeature();
        } else {
            // A style with no repeat interval: one stroke with its pen.
            const parsed = style.parseLineStyle(s.a, src.xml) catch style.ParsedLine{};
            const pen = if (parsed.pen_color.len > 0) parsed.pen_color else "CHBLK";
            const w = @max(parsed.pen_width * PT_PER_MM, 0.9);
            const line = [_]rs.TilePoint{ Sheet.pt(x0, y), Sheet.pt(x0 + len, y) };
            try s.stroke(&line, w, pen);
        }
    }
}

fn drawColors(s: *Sheet, stats: *Stats) !void {
    const map = &s.colors.maps[@backingInt(s.palette)];
    var names = std.ArrayList([]const u8).empty;
    var it = map.keyIterator();
    while (it.next()) |k| try names.append(s.a, k.*);
    std.mem.sort([]const u8, names.items, {}, lessStr);
    const top = MARGIN + 34;
    const rows: usize = @intFromFloat(@floor((@as(f64, PAGE_H) - top - MARGIN) / COLOR_ROW));
    const col_w = (@as(f64, PAGE_W) - 2 * MARGIN) / COLOR_COLS;
    for (names.items, 0..) |name, i| {
        const slot = i % (rows * COLOR_COLS);
        if (slot == 0) try s.newPage(try std.fmt.allocPrint(s.a, "4  Colors ({s} palette)", .{@tagName(s.palette)}));
        // Column-major: read down a column, then the next.
        const x = MARGIN + @as(f64, @floatFromInt(slot / rows)) * col_w;
        const y = top + @as(f64, @floatFromInt(slot % rows)) * COLOR_ROW;
        try s.rect(x, y + 2, 24, COLOR_ROW - 4, name, "CHGRD", 0);
        const c = map.get(name).?;
        const label = try std.fmt.allocPrint(s.a, "{s}  #{x:0>2}{x:0>2}{x:0>2}  ({d}, {d}, {d})", .{ name, c.r, c.g, c.b, c.r, c.g, c.b });
        try s.text(label, x + 30, y + COLOR_ROW / 2, 7, .regular, "left", "middle", "CHBLK");
        stats.colors += 1;
    }
}

/// The catalogue sources, sorted by ID.
const Sources = struct {
    symbols: []sprite.SvgSrc,
    fills: []sprite.AreaFillSrc,
    lines: []style.LineStyleSrc,
    css: []const u8,
    profile: []const u8,
    version: []const u8,
};

fn readSources(io: std.Io, a: std.mem.Allocator, catalog_dir: []const u8, palette: Palette) !Sources {
    const symbols = try bundle.readSymbols(io, a, catalog_dir);
    const fills = try bundle.readFills(io, a, catalog_dir);
    const lines = try bundle.readLinestyles(io, a, catalog_dir);
    std.mem.sort(sprite.SvgSrc, symbols, {}, lessSvg);
    std.mem.sort(sprite.AreaFillSrc, fills, {}, lessFill);
    std.mem.sort(style.LineStyleSrc, lines, {}, lessLine);
    const index: ?[]const u8 = if (catalog_dir.len == 0)
        catalog_embed.catalogue_xml
    else blk: {
        const p = try std.fs.path.join(a, &.{ catalog_dir, "portrayal_catalogue.xml" });
        break :blk std.Io.Dir.cwd().readFileAlloc(io, p, a, .limited(64 << 20)) catch null;
    };
    return .{
        .symbols = symbols,
        .fills = fills,
        .lines = lines,
        .css = try bundle.readCss(io, a, catalog_dir, cssName(palette)),
        .profile = try bundle.readColorProfile(io, a, catalog_dir),
        .version = if (index) |x| catalogueVersion(x) orelse "unknown" else "unknown",
    };
}

/// The number of each kind of item in a catalogue.
pub fn counts(io: std.Io, a: std.mem.Allocator, catalog_dir: []const u8, palette: Palette) !Counts {
    const src = try readSources(io, a, catalog_dir, palette);
    var colors = try render.resolve.Colors.init(a, src.profile);
    return .{ .symbols = src.symbols.len, .patterns = src.fills.len, .linestyles = src.lines.len, .colors = colors.maps[@backingInt(palette)].count() };
}

/// Build the sheet of the catalogue in `catalog_dir` ("" = the embedded one).
/// All memory comes from `a`; the caller frees it as one arena.
pub fn build(io: std.Io, a: std.mem.Allocator, catalog_dir: []const u8, palette: Palette) !Result {
    const src = try readSources(io, a, catalog_dir, palette);
    var colors = try render.resolve.Colors.init(a, src.profile);
    const store = try sprite.CatalogStore.init(a, src.symbols, src.fills, src.css);
    defer store.deinit();
    // The complex line styles: the table is process-wide and set once.
    bundle.registerLinestyles(std.heap.page_allocator, src.lines);

    var settings = render.resolve.Settings{};
    settings.ignore_scamin = true;
    settings.show_inform_callouts = true;
    settings.data_quality = true;

    var s = Sheet{
        .a = a,
        .colors = &colors,
        .palette = palette,
        .settings = &settings,
        .store = store.asStore(),
        .pc = render.pdf.PdfCanvas.init(a, PAGE_W, PAGE_H),
    };
    s.pc.font_data = render.font.notosans;
    var stats = Stats{};

    // The title page.
    try s.newPage("");
    try s.text("S-101 Portrayal Catalogue", MARGIN, 200, 24, .bold, "left", "top", "CHBLK");
    try s.text("Symbols, area fills, line styles, and colors", MARGIN, 236, 12, .regular, "left", "top", "CHBLK");
    const facts = [_][2][]const u8{
        .{ "Catalogue version", src.version },
        .{ "Palette", @tagName(palette) },
        .{ "Source", common.catalogLabel(catalog_dir) },
        .{ "Symbols", try std.fmt.allocPrint(a, "{d}", .{src.symbols.len}) },
        .{ "Area fills", try std.fmt.allocPrint(a, "{d}", .{src.fills.len}) },
        .{ "Line styles", try std.fmt.allocPrint(a, "{d}", .{src.lines.len}) },
        .{ "Colors", try std.fmt.allocPrint(a, "{d}", .{colors.maps[@backingInt(palette)].count()}) },
        .{ "Made by", common.VERSION },
    };
    for (facts, 0..) |f, i| {
        const y = 290 + 16 * @as(f64, @floatFromInt(i));
        try s.text(f[0], MARGIN, y, 9, .bold, "left", "top", "CHBLK");
        try s.text(f[1], MARGIN + 130, y, 9, .regular, "left", "top", "CHBLK");
    }
    try s.text("Each symbol is drawn at its true size in millimetres when the page prints at 100%.", MARGIN, 440, 8, .regular, "left", "top", "CHBLK");
    try s.text("A symbol too large for its cell is drawn smaller; its cell shows the scale.", MARGIN, 452, 8, .regular, "left", "top", "CHBLK");
    try s.text("The red cross marks the pivot point. The grey box is the extent of the drawing.", MARGIN, 464, 8, .regular, "left", "top", "CHBLK");

    try drawSymbols(&s, src.symbols, &stats);
    try drawPatterns(&s, src.fills, &stats);
    try drawLinestyles(&s, src.lines, &stats);
    try drawColors(&s, &stats);
    stats.pages = s.page_no;
    return .{ .pdf = try s.finish(a), .stats = stats };
}

/// `sheet -o FILE.pdf [--palette day|dusk|night] [--rules DIR]`
pub fn run(io: std.Io, a: std.mem.Allocator, args: []const [:0]const u8) !void {
    var out: ?[]const u8 = null;
    var catalog: ?[]const u8 = null;
    var palette: Palette = .day;
    var f = common.Flags{ .args = args };
    while (f.next()) |arg| {
        if (std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "--output")) {
            out = f.val(arg) orelse return;
        } else if (std.mem.eql(u8, arg, "--rules")) {
            catalog = f.val(arg) orelse return;
        } else if (std.mem.eql(u8, arg, "--palette")) {
            const v = f.val(arg) orelse return;
            palette = std.meta.stringToEnum(Palette, v) orelse fail("--palette takes day, dusk, or night", .{});
        } else {
            return common.usageErr("unknown argument");
        }
    }
    const out_path = out orelse return common.usageErr("missing -o/--output <file.pdf>");
    const dir = common.resolveCatalogDir(catalog);
    const res = build(io, a, dir, palette) catch |e| switch (e) {
        error.FileNotFound, error.NotDir, error.AccessDenied => fail("cannot read the portrayal catalogue in {s} ({s}); give the folder that holds Symbols, AreaFills, LineStyles, and ColorProfiles", .{ dir, @errorName(e) }),
        error.MissingCss, error.MissingColorProfile => fail("the portrayal catalogue in {s} has no {s}", .{ common.catalogLabel(dir), @errorName(e) }),
        else => return e,
    };
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = res.pdf }) catch |e|
        fail("cannot write {s} ({s})", .{ out_path, @errorName(e) });
    const st = res.stats;
    std.debug.print("{s}: {d} pages, {d} symbols, {d} area fills, {d} line styles, {d} colors\n", .{ out_path, st.pages, st.symbols + st.symbols_blank, st.patterns, st.linestyles, st.colors });
    if (st.symbols_blank > 0) std.debug.print("  {d} symbols could not be drawn; their cells show the ID only\n", .{st.symbols_blank});
    if (st.patterns_blank > 0) std.debug.print("  {d} patterns could not be drawn; their cells show the ID only\n", .{st.patterns_blank});
}

fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("error: " ++ fmt ++ "\n", args);
    std.process.exit(1);
}

test "the sheet holds every item of the embedded catalogue" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    const want = try counts(io, a, "", .day);
    const res = try build(io, a, "", .day);
    const st = res.stats;
    try std.testing.expectEqual(want.symbols, st.symbols + st.symbols_blank);
    try std.testing.expectEqual(@as(usize, 0), st.symbols_blank);
    try std.testing.expectEqual(want.patterns, st.patterns);
    try std.testing.expectEqual(@as(usize, 0), st.patterns_blank);
    try std.testing.expectEqual(want.linestyles, st.linestyles);
    try std.testing.expectEqual(want.colors, st.colors);
    try std.testing.expect(want.symbols > 0 and want.patterns > 0 and want.linestyles > 0 and want.colors > 0);
    // A PDF: the header, the end marker, and one page object for each page.
    try std.testing.expect(std.mem.startsWith(u8, res.pdf, "%PDF-"));
    try std.testing.expect(std.mem.endsWith(u8, res.pdf, "%%EOF\n"));
    var buf: [32]u8 = undefined;
    const count = try std.fmt.bufPrint(&buf, "/Count {d} ", .{st.pages});
    try std.testing.expect(std.mem.indexOf(u8, res.pdf, count) != null);
}

test "two sheets of one catalogue are byte-identical" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    const one = try build(io, a, "", .night);
    const two = try build(io, a, "", .night);
    try std.testing.expectEqualSlices(u8, one.pdf, two.pdf);
}

test "a catalogue folder that does not exist is an error" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectError(error.FileNotFound, build(std.testing.io, a, "/nonexistent/tile57-sheet-test", .day));
}

test "wrap splits at spaces and marks a cut" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const l = try wrap(a, "anchorage area as a point at small scale, or anchor points", 20, 2);
    try std.testing.expectEqual(@as(usize, 2), l.len);
    try std.testing.expectEqualStrings("anchorage area as a", l[0]);
    try std.testing.expect(std.mem.endsWith(u8, l[1], "…"));
}
