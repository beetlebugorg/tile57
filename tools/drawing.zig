//! `tile57 drawing SOURCE --view LON,LAT,ZOOM --size WxH -o OUT`: a view of a
//! chart as one file that a program with no chart engine can draw, such as ztk
//! on a board with no operating system. The form of the file is in
//! docs/docs/drawing-file.md.
//!
//! The file has the calls of the C surface (`tile57_surface_cb`) in the order of
//! the paint. A sign is a cell of one sheet and many places, a text is a string,
//! and each color is a row with its three palettes. So a program changes from
//! day to night and reads nothing again.

const std = @import("std");
const render = @import("render");
const chart = @import("chart");
const compose = @import("compose");
const sprite = @import("sprite");
const bundle = @import("bundle");
const common = @import("common.zig");
const vector = render.vector;
const Allocator = std.mem.Allocator;
const usageErr = common.usageErr;

const Kind = enum(u8) { area, line, pattern, sign, text };

/// The fields of a call that each item of a run shares. `a` is a row of the
/// colors, or for a pattern its cell. `b` is the color of the halo.
const Style = struct {
    kind: Kind,
    /// An area or a line: bit 0 the even-odd rule, bit 1 a figure, which keeps
    /// its size at a zoom. A text: its face.
    flags: u8 = 0,
    a: u32 = 0,
    b: u32 = 0,
    size: f32 = 0, // the width of a line, or the size of a text
    on: f32 = 0,
    off: f32 = 0,
};

const Item = struct {
    style: Style,
    scamin: u32,
    /// The points in pixels from the center of the view, y down. Those of a
    /// figure are from its place.
    pts: []const [2]f32,
    place: [2]f32 = .{ 0, 0 }, // of a figure
    /// The number of points of each ring or line.
    rings: []const u32 = &.{},
    ref: u32 = 0, // the cell of a sign, or the string of a text
    rot: f32 = 0,
    map: bool = false, // turns with the chart
    offset: [2]f32 = .{ 0, 0 },
};

/// Gives each different name an index, in the order of the first use.
const Names = struct {
    map: std.StringArrayHashMapUnmanaged(void) = .empty,

    fn index(n: *Names, a: Allocator, s: []const u8) !u32 {
        const e = try n.map.getOrPut(a, s);
        if (!e.found_existing) e.key_ptr.* = try a.dupe(u8, s);
        return @intCast(e.index);
    }
};

const Recorder = struct {
    /// The items and their points. `names` keeps what more than one view uses.
    a: Allocator,
    names: Allocator,
    center: [2]f64,
    px: f64,
    tolerance: f64,
    items: std.ArrayList(Item) = .empty,
    signs: Names = .{},
    patterns: Names = .{},
    texts: Names = .{},
    points_in: u64 = 0,
    failed: ?anyerror = null,
    what: What = .all,

    fn of(ctx: ?*anyopaque) *Recorder {
        return @ptrCast(@alignCast(ctx.?));
    }

    fn place(r: *const Recorder, p: vector.CWorldPt) [2]f32 {
        return .{ @floatCast((p.x - r.center[0]) * r.px), @floatCast((p.y - r.center[1]) * r.px) };
    }

    fn add(r: *Recorder, f: *const vector.CFeature, item: Item) void {
        if (r.failed != null) return;
        var it = item;
        // The display base shows at each scale.
        it.scamin = if (f.scamin <= 0 or f.display_category == .base) 0 else std.math.cast(u32, f.scamin) orelse 0;
        r.items.append(r.a, it) catch |e| {
            r.failed = e;
        };
    }

    fn shape(r: *Recorder, f: *const vector.CFeature, style: Style, rings: *const vector.CWorldRings, closed: bool) void {
        const s = r.simple(rings, closed) catch |e| {
            r.failed = e;
            return;
        };
        if (s.rings.len > 0) r.add(f, .{ .style = style, .scamin = 0, .pts = s.pts, .rings = s.rings });
    }

    fn simple(r: *Recorder, rings: *const vector.CWorldRings, closed: bool) !struct { pts: []const [2]f32, rings: []const u32 } {
        r.points_in += rings.n;
        var pts: std.ArrayList([2]f32) = .empty;
        var counts: std.ArrayList(u32) = .empty;
        for (0..rings.ring_count) |i| {
            const end = if (i + 1 < rings.ring_count) rings.ring_starts[i + 1] else rings.n;
            const src = rings.pts[rings.ring_starts[i]..end];
            const ring = try r.a.alloc([2]f32, src.len);
            for (src, ring) |p, *q| q.* = r.place(p);
            const before = pts.items.len;
            try thin(r.a, ring, closed, r.tolerance, &pts);
            const n = pts.items.len - before;
            if (n < (if (closed) @as(usize, 3) else 2)) {
                pts.shrinkRetainingCapacity(before);
            } else try counts.append(r.a, @intCast(n));
        }
        return .{ .pts = pts.items, .rings = counts.items };
    }

    fn fillArea(ctx: ?*anyopaque, f: *const vector.CFeature, rings: *const vector.CWorldRings, color: vector.CColor, even_odd: c_int) callconv(.c) void {
        of(ctx).shape(f, .{ .kind = .area, .a = color, .flags = @intFromBool(even_odd != 0) }, rings, true);
    }
    fn strokeLine(ctx: ?*anyopaque, f: *const vector.CFeature, rings: *const vector.CWorldRings, width: f32, on: f32, off: f32, color: vector.CColor) callconv(.c) void {
        of(ctx).shape(f, .{ .kind = .line, .a = color, .size = width, .on = on, .off = off }, rings, false);
    }
    fn drawPattern(ctx: ?*anyopaque, f: *const vector.CFeature, name: [*]const u8, len: usize, rings: *const vector.CWorldRings) callconv(.c) void {
        const r = of(ctx);
        const cell = r.patterns.index(r.names, name[0..len]) catch |e| {
            r.failed = e;
            return;
        };
        r.shape(f, .{ .kind = .pattern, .a = cell }, rings, true);
    }
    fn drawSprite(ctx: ?*anyopaque, f: *const vector.CFeature, name: [*]const u8, len: usize, at: vector.CWorldPt, rot: f32, al: vector.CRotAlign, half_w: f32, half_h: f32) callconv(.c) void {
        const r = of(ctx);
        if (r.joinDigit(name[0..len], at) catch |e| {
            r.failed = e;
            return;
        }) return;
        r.point(f, .{ .style = .{ .kind = .sign }, .scamin = 0, .pts = &.{}, .rot = rot, .map = al == .map }, &r.signs, std.fmt.allocPrint(r.a, "{d:.2} {s}", .{ @max(half_w, half_h), name[0..len] }) catch return, at);
    }
    fn drawTextStr(ctx: ?*anyopaque, f: *const vector.CFeature, at: vector.CWorldPt, ox: f32, oy: f32, text: [*]const u8, len: usize, size: f32, rot: f32, al: vector.CRotAlign, color: vector.CColor, halo: vector.CColor, _: i32, face: i32) callconv(.c) void {
        const r = of(ctx);
        if (r.what == .shapes) return;
        const style: Style = .{ .kind = .text, .a = color, .b = halo, .size = size, .flags = @intCast(std.math.clamp(face, 0, 2)) };
        r.point(f, .{ .style = style, .scamin = 0, .pts = &.{}, .rot = rot, .map = al == .map, .offset = .{ ox, oy } }, &r.texts, text[0..len], at);
    }
    /// The digits of a sounding come one by one at the same place. They become
    /// one sign, with the names in one string ("6.61 SOUNDS12,SOUNDS54").
    fn joinDigit(r: *Recorder, name: []const u8, at: vector.CWorldPt) !bool {
        if (r.items.items.len == 0 or !std.mem.startsWith(u8, name, "SOUND")) return false;
        const last = &r.items.items[r.items.items.len - 1];
        if (last.style.kind != .sign or !std.meta.eql(last.pts[0], r.place(at))) return false;
        const key = r.signs.map.keys()[last.ref];
        const before = key[std.mem.findScalar(u8, key, ' ').? + 1 ..];
        if (!std.mem.startsWith(u8, before, "SOUND")) return false;
        // Two soundings at one place are two signs: a digit comes once in one.
        var it = std.mem.splitScalar(u8, before, ',');
        while (it.next()) |b| if (std.mem.eql(u8, b, name)) return false;
        last.ref = try r.signs.index(r.names, try std.fmt.allocPrint(r.a, "{s},{s}", .{ key, name }));
        return true;
    }
    fn point(r: *Recorder, f: *const vector.CFeature, item: Item, names: *Names, name: []const u8, at: vector.CWorldPt) void {
        var it = item;
        it.ref = names.index(r.names, name) catch |e| {
            r.failed = e;
            return;
        };
        const p = r.a.create([1][2]f32) catch |e| {
            r.failed = e;
            return;
        };
        p[0] = r.place(at);
        it.pts = p;
        r.points_in += 1;
        r.add(f, it);
    }

    /// Only a figure (the sectors of a light) comes as an outline: a line or an
    /// area of a fixed size on the screen, around its place.
    fn drawSymbol(ctx: ?*anyopaque, f: *const vector.CFeature, at: vector.CWorldPt, rings: *const vector.CLocalRings, color: vector.CColor, even_odd: c_int, width: f32, _: vector.CRotAlign) callconv(.c) void {
        const r = of(ctx);
        const pts = r.a.alloc(vector.CWorldPt, rings.n) catch |e| {
            r.failed = e;
            return;
        };
        // The recorder counts from the center of the view: so a point of the
        // figure is as far from there as from its place.
        for (rings.pts[0..rings.n], pts) |p, *q| q.* = .{ .x = r.center[0] + p.x / r.px, .y = r.center[1] + p.y / r.px };
        const wr: vector.CWorldRings = .{ .pts = pts.ptr, .n = rings.n, .ring_starts = rings.ring_starts, .ring_count = rings.ring_count };
        const before = r.items.items.len;
        if (width > 0) r.shape(f, .{ .kind = .line, .flags = 2, .a = color, .size = width }, &wr, false) else r.shape(f, .{ .kind = .area, .a = color, .flags = 2 + @as(u8, @intFromBool(even_odd != 0)) }, &wr, true);
        for (r.items.items[before..]) |*it| it.place = r.place(at);
    }
    fn drawText(_: ?*anyopaque, _: *const vector.CFeature, _: vector.CWorldPt, _: *const vector.CLocalRings, _: vector.CColor, _: vector.CColor, _: f32, _: vector.CRotAlign, _: i32) callconv(.c) void {}

    fn surface(r: *Recorder) vector.CSurface {
        return .{ .ctx = r, .fill_area = fillArea, .stroke_line = strokeLine, .draw_symbol = drawSymbol, .draw_text = drawText, .draw_sprite = drawSprite, .draw_pattern = drawPattern, .draw_text_str = drawTextStr };
    }
};

/// Appends `ring` to `out` with no point that is nearer than `tolerance` to
/// the line without it (Douglas and Peucker). A closed ring starts at its
/// lowest x, then y, so two areas with the same border keep the same points.
fn thin(a: Allocator, ring: []const [2]f32, closed: bool, tolerance: f64, out: *std.ArrayList([2]f32)) !void {
    if (ring.len == 0) return;
    if (!closed) return thinOpen(a, ring, tolerance, out, true);
    var pts = ring;
    if (pts.len > 1 and std.meta.eql(pts[0], pts[pts.len - 1])) pts = pts[0 .. pts.len - 1];
    if (pts.len < 3) return;
    var lo: usize = 0;
    var hi: usize = 0;
    for (pts, 0..) |p, i| {
        if (p[0] < pts[lo][0] or (p[0] == pts[lo][0] and p[1] < pts[lo][1])) lo = i;
        if (p[0] > pts[hi][0] or (p[0] == pts[hi][0] and p[1] > pts[hi][1])) hi = i;
    }
    if (lo == hi) return;
    const half = try a.alloc([2]f32, pts.len + 1);
    defer a.free(half);
    for ([_][2]usize{ .{ lo, hi }, .{ hi, lo } }) |e| {
        const n = (e[1] + pts.len - e[0]) % pts.len;
        for (0..n + 1) |k| half[k] = pts[(e[0] + k) % pts.len];
        try thinOpen(a, half[0 .. n + 1], tolerance, out, false);
    }
}

fn thinOpen(a: Allocator, pts: []const [2]f32, tolerance: f64, out: *std.ArrayList([2]f32), last: bool) !void {
    const keep = try a.alloc(bool, pts.len);
    defer a.free(keep);
    @memset(keep, false);
    keep[0] = true;
    keep[pts.len - 1] = true;
    var stack: std.ArrayList([2]usize) = .empty;
    defer stack.deinit(a);
    try stack.append(a, .{ 0, pts.len - 1 });
    while (stack.pop()) |s| {
        var far: f64 = tolerance;
        var at: ?usize = null;
        for (s[0] + 1..@max(s[1], s[0] + 1)) |i| {
            const d = distance(pts[i], pts[s[0]], pts[s[1]]);
            if (d > far) {
                far = d;
                at = i;
            }
        }
        if (at) |i| {
            keep[i] = true;
            try stack.append(a, .{ s[0], i });
            try stack.append(a, .{ i, s[1] });
        }
    }
    for (pts, keep, 0..) |p, k, i| {
        if (k and (last or i + 1 < pts.len)) try out.append(a, p);
    }
}

fn distance(p: [2]f32, q: [2]f32, r: [2]f32) f64 {
    const dx: f64 = @as(f64, r[0]) - q[0];
    const dy: f64 = @as(f64, r[1]) - q[1];
    const px: f64 = @as(f64, p[0]) - q[0];
    const py: f64 = @as(f64, p[1]) - q[1];
    const l2 = dx * dx + dy * dy;
    const t = if (l2 == 0) 0 else std.math.clamp((px * dx + py * dy) / l2, 0, 1);
    return std.math.hypot(px - t * dx, py - t * dy);
}

const palettes = [_]render.resolve.PaletteId{ .day, .dusk, .night };
const css_names = [_][]const u8{ "daySvgStyle", "duskSvgStyle", "nightSvgStyle" };

/// The pictures of one kind in the three palettes: the cells have the same
/// places in each of the three sheets.
const Sheet = struct { cells: []const [4]u16, png: [3][]const u8 };
const Picture = struct { w: u32, h: u32, rgba: []const u8 };

/// Packs the pictures of each palette, `pics[palette][cell]`, into rows.
fn pack(a: Allocator, pics: [3][]const Picture) !Sheet {
    const n = pics[0].len;
    const order = try a.alloc(usize, n);
    for (order, 0..) |*o, i| o.* = i;
    var widest: u32 = 1;
    for (pics[0]) |p| widest = @max(widest, p.w + 1);
    std.mem.sort(usize, order, pics[0], struct {
        fn taller(ps: []const Picture, x: usize, y: usize) bool {
            return ps[x].h > ps[y].h or (ps[x].h == ps[y].h and x < y);
        }
    }.taller);
    const width = @max(widest, 512);
    const cells = try a.alloc([4]u16, n);
    var x: u32 = 0;
    var y: u32 = 0;
    var row: u32 = 0;
    for (order) |i| {
        const p = pics[0][i];
        if (x + p.w + 1 > width) {
            x = 0;
            y += row;
            row = 0;
        }
        cells[i] = .{ @intCast(x), std.math.cast(u16, y) orelse return error.TooManySigns, @intCast(p.w), @intCast(p.h) };
        x += p.w + 1;
        row = @max(row, p.h + 1);
    }
    const height = @max(y + row, 1);
    var out: Sheet = .{ .cells = cells, .png = undefined };
    for (pics, &out.png) |ps, *png| {
        const rgba = try a.alloc(u8, @as(usize, width) * height * 4);
        @memset(rgba, 0);
        for (ps, cells) |p, c| {
            if (p.w != c[2] or p.h != c[3]) return error.PalettesDiffer;
            for (0..p.h) |r| @memcpy(rgba[((c[1] + r) * width + c[0]) * 4 ..][0 .. p.w * 4], p.rgba[r * p.w * 4 ..][0 .. p.w * 4]);
        }
        png.* = try sprite.encodePng(a, rgba, width, height);
    }
    return out;
}

/// Where the catalogue has no picture: one clear pixel, so that a reader needs
/// no special case.
const no_picture: Picture = .{ .w = 1, .h = 1, .rgba = &.{ 0, 0, 0, 0 } };

/// `keys` are half the longer side of the outline on the screen, and the name. The
/// scale of a sign is in the baked chart, so its size comes from the call.
fn signSheet(io: std.Io, a: Allocator, keys: []const []const u8, ratio: f64) !Sheet {
    const symbols = try bundle.readSymbols(io, a, "");
    const outlines = try sprite.CatalogStore.init(a, symbols, &.{}, try bundle.readCss(io, a, "", css_names[0]));
    var pics: [3][]const Picture = undefined;
    for (css_names, &pics) |css_name, *out| {
        const css = try bundle.readCss(io, a, "", css_name);
        const ps = try a.alloc(Picture, keys.len);
        for (keys, ps) |key, *p| {
            p.* = no_picture;
            const space = std.mem.findScalar(u8, key, ' ').?;
            const glyphs = key[space + 1 ..];
            const first = glyphs[0 .. std.mem.findScalar(u8, glyphs, ',') orelse glyphs.len];
            const outline = outlines.asStore().get(first) orelse continue;
            const half = render.symbols.halfExtent(outline, 1);
            const px_per_mm = try std.fmt.parseFloat(f64, key[0..space]) / @max(half[0], half[1]);
            const i = try sprite.renderSymbolRun(a, symbols, css, glyphs, ratio * px_per_mm / render.sndfrm.PX_PER_MM) orelse continue;
            p.* = .{ .w = i.w, .h = i.h, .rgba = i.rgba };
        }
        out.* = ps;
    }
    return pack(a, pics);
}

fn patternSheet(io: std.Io, a: Allocator, names: []const []const u8, ratio: f64) !Sheet {
    const symbols = try bundle.readSymbols(io, a, "");
    const fills = try bundle.readFills(io, a, "");
    var pics: [3][]const Picture = undefined;
    for (css_names, &pics) |css_name, *out| {
        const store = try sprite.CatalogStore.init(a, symbols, fills, try bundle.readCss(io, a, "", css_name));
        const ps = try a.alloc(Picture, names.len);
        // The scale is the one of a view of tile57 at this ratio.
        for (names, ps) |name, *p| p.* = if (store.asStore().getPattern(name, @floatCast(ratio * render.sndfrm.SYMBOL_SCALE))) |c| .{ .w = c.w, .h = c.h, .rgba = c.rgba } else no_picture;
        out.* = ps;
    }
    return pack(a, pics);
}

/// The rows of the colors: each different day, dusk, and night of one call.
const Colors = struct {
    rows: std.AutoArrayHashMapUnmanaged([3]u32, void) = .empty,

    fn row(c: *Colors, a: Allocator, v: [3]u32) !u32 {
        return @intCast((try c.rows.getOrPut(a, v)).index);
    }
};

fn put(w: *std.Io.Writer, v: anytype) !void {
    const T = @TypeOf(v);
    if (T == f32) return w.writeInt(u32, @bitCast(v), .little);
    if (T == f64) return w.writeInt(u64, @bitCast(v), .little);
    return w.writeInt(T, v, .little);
}

const magic = "T57DRAW1";
/// A region: blocks that share their colors, signs, and patterns.
const region_magic = "T57AREA1";
const no_sheet: Sheet = .{ .cells = &.{}, .png = .{ "", "", "" } };

/// The triangles of an area: places, and three corners each.
const Triangles = struct { verts: []const [2]f32 = &.{}, corners: []const u32 = &.{} };

/// The triangles of each area and pattern, so that a program with a graphics
/// chip computes nothing.
fn triangles(a: Allocator, items: []const Item) ![]Triangles {
    var tess = try render.tess.Tessellator.init(a);
    defer tess.deinit();
    const out = try a.alloc(Triangles, items.len);
    for (items, out) |it, *t| {
        t.* = .{};
        if (it.style.kind != .area and it.style.kind != .pattern) continue;
        const rings = try a.alloc([]const [2]f32, it.rings.len);
        var at: usize = 0;
        for (it.rings, rings) |n, *r| {
            r.* = it.pts[at..][0..n];
            at += n;
        }
        const nonzero = it.style.kind == .area and it.style.flags & 1 == 0;
        const got = try tess.run(rings, if (nonzero) .nonzero else .even_odd) orelse continue;
        const verts = try a.alloc([2]f32, got.verts.len / 2);
        for (verts, 0..) |*v, i| v.* = got.verts[2 * i ..][0..2].*;
        if (verts.len > max_corner) return error.AreaTooLarge;
        t.* = .{ .verts = verts, .corners = try a.dupe(u32, got.indices) };
    }
    return out;
}

/// A corner is a u16, so a run ends before it has more places than this.
const max_corner = 65535;
/// A run of signs ends after this number, so that a small board loads a block in
/// short steps.
const max_signs = 100;

const Part = struct { name: *const [4]u8, n: u32, bytes: []const u8 };

/// Writes the file: the head, the table of the parts, and the parts, each at a
/// multiple of 4 bytes. Gives the number of triangles.
fn write(a: Allocator, w: *std.Io.Writer, name8: *const [8]u8, view: View, items: []const Item, colors: []const [3]u32, texts: []const []const u8, signs: Sheet, patterns: Sheet, more: []const Part) !u32 {
    var parts: std.ArrayList(Part) = .empty;
    if (colors.len > 0) {
        var b: std.Io.Writer.Allocating = .init(a);
        for (colors) |c| for (c) |v| try b.writer.writeInt(u32, v, .big); // the bytes R G B A
        try parts.append(a, .{ .name = "PALE", .n = @intCast(colors.len), .bytes = b.written() });
    }
    if (texts.len > 0) {
        var b: std.Io.Writer.Allocating = .init(a);
        for (texts) |t| {
            for (t) |ch| try b.writer.writeByte(if (ch == '\n') ' ' else ch);
            try b.writer.writeByte('\n');
        }
        try parts.append(a, .{ .name = "TEXT", .n = @intCast(texts.len), .bytes = b.written() });
    }
    for ([_]Sheet{ signs, patterns }, [_]*const [4]u8{ "SIGN", "PATT" }, [_][3]*const [4]u8{ .{ "SIG0", "SIG1", "SIG2" }, .{ "PAT0", "PAT1", "PAT2" } }) |s, name, pngs| {
        if (s.cells.len == 0) continue;
        var b: std.Io.Writer.Allocating = .init(a);
        for (s.cells) |c| for (c) |v| try put(&b.writer, v);
        try parts.append(a, .{ .name = name, .n = @intCast(s.cells.len), .bytes = b.written() });
        for (pngs, s.png) |n, png| try parts.append(a, .{ .name = n, .n = 1, .bytes = png });
    }
    var runs: std.Io.Writer.Allocating = .init(a);
    var data: std.Io.Writer.Allocating = .init(a);
    var tria: std.Io.Writer.Allocating = .init(a);
    const tris = try triangles(a, items);
    var n_tris: u32 = 0;
    var n_runs: u32 = 0;
    var i: usize = 0;
    while (i < items.len) : (n_runs += 1) {
        const s = items[i].style;
        var end = i + 1;
        var verts = tris[i].verts.len;
        while (end < items.len and std.meta.eql(items[end].style, s)) : (end += 1) {
            verts += tris[end].verts.len;
            if (verts > max_corner) break;
            if (s.kind == .sign and end - i == max_signs) break;
        }
        const run_items = items[i..end];
        const r = &runs.writer;
        try put(r, @as(u8, @backingInt(s.kind)));
        try put(r, s.flags);
        try put(r, @as(u16, 0));
        try put(r, s.a);
        try put(r, if (s.kind == .area or s.kind == .pattern) @as(u32, @intCast(tria.written().len)) else s.b);
        try put(r, s.size);
        try put(r, s.on);
        try put(r, s.off);
        try put(r, @as(u32, @intCast(run_items.len)));
        try put(r, @as(u32, @intCast(data.written().len)));
        const d = &data.writer;
        for (run_items) |it| try put(d, it.scamin);
        switch (s.kind) {
            .area, .line, .pattern => {
                for (run_items) |it| try put(d, @as(u32, @intCast(it.rings.len)));
                for (run_items) |it| for (it.rings) |n| try put(d, n);
                if (s.flags & 2 != 0) for (run_items) |it| for (it.place) |v| try put(d, v);
            },
            .sign, .text => {
                for (run_items) |it| try put(d, it.ref);
                for (run_items) |it| try put(d, @as(u32, @intFromBool(it.map)));
                for (run_items) |it| try put(d, it.rot);
                if (s.kind == .text) for (run_items) |it| for (it.offset) |v| try put(d, v);
            },
        }
        for (run_items) |it| for (it.pts) |p| for (p) |v| try put(d, v);
        if (s.kind == .area or s.kind == .pattern) {
            const t = &tria.writer;
            var places: u32 = 0;
            for (tris[i..end]) |x| {
                try put(t, @as(u32, @intCast(x.corners.len / 3)));
                n_tris += @intCast(x.corners.len / 3);
                places += @intCast(x.verts.len);
            }
            try put(t, places);
            for (tris[i..end]) |x| for (x.verts) |p| for (p) |v| try put(t, v);
            var first: u32 = 0;
            for (tris[i..end]) |x| {
                for (x.corners) |c| try put(t, @as(u16, @intCast(first + c)));
                first += @intCast(x.verts.len);
            }
            try t.splatByteAll(0, std.mem.alignForward(usize, tria.written().len, 4) - tria.written().len);
        }
        i = end;
    }
    if (n_runs > 0) {
        try parts.append(a, .{ .name = "RUNS", .n = n_runs, .bytes = runs.written() });
        try parts.append(a, .{ .name = "DATA", .n = @intCast(items.len), .bytes = data.written() });
    }
    if (n_tris > 0) try parts.append(a, .{ .name = "TRIA", .n = n_tris, .bytes = tria.written() });
    try parts.appendSlice(a, more);

    try w.writeAll(name8);
    try put(w, view.lon);
    try put(w, view.lat);
    try put(w, view.zoom);
    try put(w, view.w);
    try put(w, view.h);
    try put(w, @as(f32, @floatCast(view.ratio)));
    try put(w, @as(u32, @intCast(parts.items.len)));
    var at: u32 = @intCast(48 + 16 * parts.items.len);
    for (parts.items) |p| {
        try w.writeAll(p.name);
        try put(w, p.n);
        try put(w, at);
        try put(w, @as(u32, @intCast(p.bytes.len)));
        at += std.mem.alignForward(u32, @intCast(p.bytes.len), 4);
    }
    for (parts.items) |p| {
        try w.writeAll(p.bytes);
        try w.splatByteAll(0, std.mem.alignForward(usize, p.bytes.len, 4) - p.bytes.len);
    }
    return n_tris;
}

const View = struct { lon: f64, lat: f64, zoom: f64, w: u32, h: u32, ratio: f64 = 1 };

/// Opens a baked chart or a folder of them.
const Source = union(enum) {
    chart: *chart.Chart,
    library: *compose.ComposeSource,

    fn draw(s: Source, v: View, palette: render.resolve.PaletteId, m: *const render.resolve.Settings, cb: *const vector.CSurface, what: What) !void {
        if (what == .texts) return switch (s) {
            .chart => |c| c.renderSurfaceLabels(v.lon, v.lat, v.zoom, 0, v.w, v.h, palette, m, cb),
            .library => |l| chart.renderComposeLabels(l, v.lon, v.lat, v.zoom, 0, v.w, v.h, palette, m, cb),
        };
        switch (s) {
            .chart => |c| try c.renderSurfaceView(v.lon, v.lat, v.zoom, 0, v.w, v.h, palette, m, cb),
            .library => |l| try chart.renderComposeSurfaceView(l, v.lon, v.lat, v.zoom, 0, v.w, v.h, palette, m, cb),
        }
    }
};

const usage = "drawing <chart.pmtiles | baked-dir> --view <lon,lat,zoom> --size WxH -o <out> [--tolerance PX] [--ratio R] [mariner flags]\n       tile57 drawing <chart.pmtiles | baked-dir> --area <west,south,east,north> --zooms <A-B> -o <out> [flags]";

pub fn run(io: std.Io, a: Allocator, args: []const [:0]const u8) !void {
    var path: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var view: ?[3]f64 = null;
    var size: ?[2]u32 = null;
    var area: ?[4]f64 = null;
    var zooms: [2]u8 = .{ 0, 0 };
    var tolerance: f64 = 0.25;
    var ratio: f64 = 1;
    var palette_name: ?[]const u8 = null;
    var m = render.resolve.Settings{ .display_other = true };
    var f = common.Flags{ .args = args };
    while (f.next()) |arg| {
        const eql = std.mem.eql;
        if (eql(u8, arg, "-o")) {
            out = f.val(arg) orelse return;
        } else if (eql(u8, arg, "--view")) {
            var it = std.mem.splitScalar(u8, f.val(arg) orelse return, ',');
            var v: [3]f64 = undefined;
            for (&v) |*p| p.* = std.fmt.parseFloat(f64, it.next() orelse "") catch return usageErr("--view needs lon,lat,zoom");
            view = v;
        } else if (eql(u8, arg, "--area")) {
            var it = std.mem.splitScalar(u8, f.val(arg) orelse return, ',');
            var v: [4]f64 = undefined;
            for (&v) |*p| p.* = std.fmt.parseFloat(f64, it.next() orelse "") catch return usageErr("--area needs west,south,east,north");
            if (!(v[0] < v[2] and v[1] < v[3] and v[0] >= -180 and v[2] <= 180 and v[1] >= -85 and v[3] <= 85)) return usageErr("--area needs west,south,east,north");
            area = v;
        } else if (eql(u8, arg, "--zooms")) {
            var it = std.mem.splitScalar(u8, f.val(arg) orelse return, '-');
            for (&zooms) |*z| z.* = std.fmt.parseInt(u8, it.next() orelse "", 10) catch return usageErr("--zooms needs two zooms, such as 11-16");
            if (zooms[0] < 1 or zooms[0] > zooms[1] or zooms[1] > 22) return usageErr("--zooms needs two zooms, such as 11-16");
        } else if (eql(u8, arg, "--size")) {
            var it = std.mem.splitScalar(u8, f.val(arg) orelse return, 'x');
            var v: [2]u32 = undefined;
            for (&v) |*p| p.* = std.fmt.parseInt(u32, it.next() orelse "", 10) catch return usageErr("--size needs WxH");
            size = v;
        } else if (eql(u8, arg, "--tolerance") or eql(u8, arg, "--ratio")) {
            const v = std.fmt.parseFloat(f64, f.val(arg) orelse return) catch return usageErr("--tolerance and --ratio need a number");
            if (eql(u8, arg, "--ratio")) {
                if (!(v >= 0.5 and v <= 4)) return usageErr("--ratio is 0.5 to 4");
                ratio = v;
            } else {
                if (!(v >= 0 and v <= 16)) return usageErr("--tolerance is 0 to 16 pixels");
                tolerance = v;
            }
        } else if (common.marinerFlag(&f, arg, &m, &palette_name)) |hit| {
            if (hit) continue;
            if (arg.len > 0 and arg[0] == '-') return usageErr("unknown flag");
            path = arg;
        } else return;
    }
    if (palette_name != null) return usageErr("the file has the three palettes: --palette has no effect");
    const src_path = path orelse return usageErr(usage);
    const out_path = out orelse return usageErr(usage);
    if (area != null) {
        if (zooms[1] == 0 or view != null or size != null) return usageErr("--area needs --zooms, and no --view or --size");
        view = .{ 0, 0, 0 };
        size = .{ block_px, block_px };
    }
    const vw = view orelse return usageErr(usage);
    const sz = size orelse return usageErr(usage);
    const v: View = .{ .lon = vw[0], .lat = vw[1], .zoom = vw[2], .w = sz[0], .h = sz[1], .ratio = ratio };

    const source: Source = if (std.mem.endsWith(u8, src_path, ".pmtiles"))
        .{ .chart = chart.openPmtilesPath(io, src_path) catch |e| common.fail(src_path, e) }
    else
        .{ .library = (compose.ComposeSource.openFiles(io, a, try common.archivePaths(io, a, src_path), null) catch |e| common.fail(src_path, e)) orelse return usageErr("no baked chart in the folder") };

    var pen = try Pen.init(io, a, source, m, tolerance);
    if (area) |box| return region(io, a, &pen, box, zooms, ratio, out_path);
    const items = try pen.items(a, v, .all);
    const recs = &pen.recs;
    const colors = &pen.colors;
    const signs = try signSheet(io, a, recs[0].signs.map.keys(), ratio);
    const patterns = try patternSheet(io, a, recs[0].patterns.map.keys(), ratio);
    var file: std.Io.Writer.Allocating = .init(a);
    _ = try write(a, &file.writer, magic, v, items, colors.rows.keys(), recs[0].texts.map.keys(), signs, patterns, &.{});
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = file.written() });

    var counts = @as([5]u32, @splat(0));
    var points = @as([5]u64, @splat(0));
    var turned: u32 = 0;
    for (items) |it| {
        const k = @backingInt(it.style.kind);
        counts[k] += 1;
        points[k] += it.pts.len;
        if (it.rot != 0) turned += 1;
    }
    std.debug.print("{s}: {d} bytes, {d} points of {d}\n  {d} areas ({d} points), {d} lines ({d}), {d} patterns ({d}), {d} signs of {d} pictures ({d} turned), {d} texts, {d} colors\n", .{ out_path, file.written().len, points[0] + points[1] + points[2] + points[3] + points[4], recs[0].points_in, counts[0], points[0], counts[1], points[1], counts[2], points[2], counts[3], signs.cells.len, turned, counts[4], colors.rows.count() });
}

/// Records views of a source. Its signs, patterns, texts, and colors have one
/// number in all of the views.
const Pen = struct {
    source: Source,
    m: render.resolve.Settings,
    recs: [3]Recorder,
    colors: Colors = .{},
    a: Allocator,

    fn init(io: std.Io, a: Allocator, source: Source, m: render.resolve.Settings, tolerance: f64) !Pen {
        var pen: Pen = .{ .source = source, .m = m, .recs = undefined, .a = a };
        for (&pen.recs) |*r| r.* = .{ .a = a, .names = a, .center = .{ 0, 0 }, .px = 1, .tolerance = tolerance };
        // Row 0 is the ground under the chart: no data.
        const profile = try render.resolve.Colors.init(a, try bundle.readColorProfile(io, a, ""));
        var ground: [3]u32 = undefined;
        for (palettes, &ground) |p, *g| {
            const rgb = profile.get(p, "NODTA") orelse return error.MissingColorProfile;
            g.* = vector.packColor(.{ .r = rgb.r, .g = rgb.g, .b = rgb.b, .a = 255 });
        }
        _ = try pen.colors.row(a, ground);
        return pen;
    }

    /// The items of a view, with their colors as rows. With `.shapes` the texts of
    /// the view are not in it, and with `.texts` nothing else is.
    fn items(pen: *Pen, a: Allocator, v: View, what: What) ![]Item {
        for (&pen.recs, palettes) |*r, p| {
            r.a = a;
            r.items = .empty;
            r.center = world(v.lon, v.lat);
            r.px = 256 * std.math.exp2(v.zoom);
            r.what = what;
            const cb = r.surface();
            try pen.source.draw(v, p, &pen.m, &cb, what);
            if (r.failed) |e| return e;
        }
        // The same calls came three times, and only their colors differ.
        const out = pen.recs[0].items.items;
        for (out, 0..) |*it, i| {
            var ca: [3]u32 = undefined;
            var cb: [3]u32 = undefined;
            for (&pen.recs, 0..) |*r, k| {
                const o = if (i < r.items.items.len and r.items.items.len == out.len) r.items.items[i] else return error.PalettesDiffer;
                if (o.style.kind != it.style.kind or o.ref != it.ref or o.pts.len != it.pts.len) return error.PalettesDiffer;
                ca[k] = if (k == 0) it.style.a else o.style.a;
                cb[k] = if (k == 0) it.style.b else o.style.b;
            }
            if (it.style.kind == .area or it.style.kind == .line or it.style.kind == .text) it.style.a = try pen.colors.row(pen.a, ca);
            if (it.style.kind == .text) it.style.b = try pen.colors.row(pen.a, cb);
        }
        return out;
    }
};

const What = enum { all, shapes, texts };

/// The side of a block in pixels: two tiles of tile57 at its zoom.
const block_px = 512;
/// The blocks that come from one view. The texts of a view do not cover one
/// another, so the views are large, with a margin for the texts of the next one.
const view_blocks = 8;
const margin_px = 256;

/// The block of a shape, a sign, or a text, from the corner of the view. Each shape
/// is from one tile and goes a few pixels over its edge, so its middle is in the tile.
fn blockOf(it: Item, side: f64) ?[2]usize {
    var lo: [2]f32 = @splat(std.math.inf(f32));
    var hi: [2]f32 = @splat(-std.math.inf(f32));
    const figure = [_][2]f32{it.place};
    const pts: []const [2]f32 = if (it.style.flags & 2 != 0 and it.style.kind != .text) &figure else it.pts;
    for (pts) |p| for (0..2) |k| {
        lo[k] = @min(lo[k], p[k]);
        hi[k] = @max(hi[k], p[k]);
    };
    var at: [2]usize = undefined;
    for (&at, lo, hi) |*q, l, h| {
        const x = (@as(f64, l) + h) / 2 + side / 2;
        if (!(x >= 0 and x < side)) return null;
        q.* = @intFromFloat(x / block_px);
    }
    return at;
}

/// Writes a region as one file: the colors, signs, and patterns one time, and a
/// block for each square of the ground at each zoom.
fn region(io: std.Io, a: Allocator, pen: *Pen, box: [4]f64, zooms: [2]u8, ratio: f64, out_path: []const u8) !void {
    const Row = struct { z: u32, x: u32, y: u32, at: u32, len: u32 };
    var rows: std.ArrayList(Row) = .empty;
    var blocks: std.Io.Writer.Allocating = .init(a);
    var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);
    defer arena.deinit();
    const nw = world(box[0], box[3]);
    const se = world(box[2], box[1]);
    var most: usize = 0;
    var most_tris: u32 = 0;
    var z: u8 = zooms[0];
    while (z <= zooms[1]) : (z += 1) {
        const n = 256 * std.math.exp2(@as(f64, @floatFromInt(z))) / block_px; // blocks around the world
        const x0: u32 = @intFromFloat(@floor(nw[0] * n));
        const y0: u32 = @intFromFloat(@floor(nw[1] * n));
        const x1: u32 = @intFromFloat(@floor(se[0] * n));
        const y1: u32 = @intFromFloat(@floor(se[1] * n));
        var y = y0;
        while (y <= y1) : (y += view_blocks) {
            var x = x0;
            while (x <= x1) : (x += view_blocks) {
                _ = arena.reset(.retain_capacity);
                const t = arena.allocator();
                const c = lonLat((@as(f64, @floatFromInt(x)) + view_blocks / 2) / n, (@as(f64, @floatFromInt(y)) + view_blocks / 2) / n);
                const side = view_blocks * block_px;
                var v: View = .{ .lon = c[0], .lat = c[1], .zoom = @floatFromInt(z), .w = side, .h = side, .ratio = ratio };
                var lists: [view_blocks][view_blocks]std.ArrayList(Item) = @splat(@splat(.empty));
                for ([_]What{ .shapes, .texts }) |what| {
                    if (what == .texts) {
                        v.w += 2 * margin_px;
                        v.h += 2 * margin_px;
                    }
                    for (try pen.items(t, v, what)) |it| {
                        const at = blockOf(it, side) orelse continue;
                        if (x + at[0] > x1 or y + at[1] > y1) continue;
                        try lists[at[1]][at[0]].append(t, it);
                    }
                }
                for (&lists, 0..) |*line, j| for (line, 0..) |*list, i| {
                    if (list.items.len == 0) continue;
                    // The points count from the middle of the block.
                    const mid = [2]f32{ @floatFromInt(block_px / 2 * (2 * @as(i32, @intCast(i)) + 1 - view_blocks)), @floatFromInt(block_px / 2 * (2 * @as(i32, @intCast(j)) + 1 - view_blocks)) };
                    var texts: Names = .{};
                    const all = pen.recs[0].texts.map.keys();
                    for (list.items) |*it| {
                        const figure = it.style.flags & 2 != 0 and it.style.kind != .text;
                        if (figure) {
                            it.place = .{ it.place[0] - mid[0], it.place[1] - mid[1] };
                        } else {
                            const pts = try t.alloc([2]f32, it.pts.len);
                            for (it.pts, pts) |p, *q| q.* = .{ p[0] - mid[0], p[1] - mid[1] };
                            it.pts = pts;
                        }
                        if (it.style.kind == .text) it.ref = try texts.index(t, all[it.ref]);
                    }
                    const bx: u32 = x + @as(u32, @intCast(i));
                    const by: u32 = y + @as(u32, @intCast(j));
                    const bc = lonLat((@as(f64, @floatFromInt(bx)) + 0.5) / n, (@as(f64, @floatFromInt(by)) + 0.5) / n);
                    var b: std.Io.Writer.Allocating = .init(t);
                    const tris = try write(t, &b.writer, magic, .{ .lon = bc[0], .lat = bc[1], .zoom = @floatFromInt(z), .w = block_px, .h = block_px, .ratio = ratio }, list.items, &.{}, texts.map.keys(), no_sheet, no_sheet, &.{});
                    try rows.append(a, .{ .z = z, .x = bx, .y = by, .at = std.math.cast(u32, blocks.written().len) orelse return error.FileTooLarge, .len = @intCast(b.written().len) });
                    try blocks.writer.writeAll(b.written());
                    most = @max(most, b.written().len);
                    most_tris = @max(most_tris, tris);
                };
            }
        }
    }
    if (rows.items.len == 0) return usageErr("no chart in the area at these zooms");
    std.mem.sort(Row, rows.items, {}, struct {
        fn less(_: void, l: Row, r: Row) bool {
            if (l.z != r.z) return l.z < r.z;
            return if (l.y != r.y) l.y < r.y else l.x < r.x;
        }
    }.less);
    var list: std.Io.Writer.Allocating = .init(a);
    for (rows.items) |r| for ([_]u32{ r.z, r.x, r.y, r.at, r.len }) |q| try put(&list.writer, q);
    const signs = try signSheet(io, a, pen.recs[0].signs.map.keys(), ratio);
    const patterns = try patternSheet(io, a, pen.recs[0].patterns.map.keys(), ratio);
    var file: std.Io.Writer.Allocating = .init(a);
    const mid = lonLat((nw[0] + se[0]) / 2, (nw[1] + se[1]) / 2);
    _ = try write(a, &file.writer, region_magic, .{ .lon = mid[0], .lat = mid[1], .zoom = @floatFromInt(zooms[1]), .w = block_px, .h = block_px, .ratio = ratio }, &.{}, pen.colors.rows.keys(), &.{}, signs, patterns, &.{
        .{ .name = "LIST", .n = @intCast(rows.items.len), .bytes = list.written() },
        .{ .name = "BLOK", .n = @intCast(rows.items.len), .bytes = blocks.written() },
    });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = file.written() });
    std.debug.print("{s}: {d} bytes, {d} blocks, {d} signs, {d} patterns, {d} colors\n  the largest block has {d} bytes, and the most triangles are {d}\n", .{ out_path, file.written().len, rows.items.len, signs.cells.len, patterns.cells.len, pen.colors.rows.count(), most, most_tris });
}

/// The longitude and the latitude of a place of the world, 0 to 1 from the
/// north-west corner.
fn lonLat(x: f64, y: f64) [2]f64 {
    return .{ (x - 0.5) * 360, std.math.atan(std.math.sinh(std.math.pi * (1 - 2 * y))) * std.math.deg_per_rad };
}

fn world(lon: f64, lat: f64) [2]f64 {
    const s = @sin(lat * std.math.rad_per_deg);
    return .{ lon / 360 + 0.5, 0.5 - @log((1 + s) / (1 - s)) / (4 * std.math.pi) };
}

test "thin keeps the corners, and takes out the points on a line" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.ArrayList([2]f32) = .empty;
    try thin(a, &.{ .{ 0, 0 }, .{ 5, 0.1 }, .{ 10, 0 }, .{ 10, 10 } }, false, 0.25, &out);
    try std.testing.expectEqualSlices([2]f32, &.{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 } }, out.items);
    out = .empty;
    try thin(a, &.{ .{ 0, 0 }, .{ 0, 0 } }, false, 0.25, &out);
    try std.testing.expectEqual(@as(usize, 2), out.items.len);
}

test "two rings of one area with another start or end keep the same points" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ring = [_][2]f32{ .{ 0, 0 }, .{ 4, 0.1 }, .{ 9, 0 }, .{ 10, 5 }, .{ 9, 10 }, .{ 4, 9.9 }, .{ 0, 10 } };
    var one: std.ArrayList([2]f32) = .empty;
    try thin(a, &ring, true, 0.25, &one);
    var turned: [ring.len + 1][2]f32 = undefined;
    for (&turned, 0..) |*p, i| p.* = ring[(i + 3) % ring.len]; // and it closes itself
    var two: std.ArrayList([2]f32) = .empty;
    try thin(a, &turned, true, 0.25, &two);
    try std.testing.expectEqualSlices([2]f32, one.items, two.items);
    try std.testing.expectEqual(@as(usize, 5), one.items.len);
}

test "the digits of a sounding are one sign, and two soundings are two" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var r: Recorder = .{ .a = arena.allocator(), .names = arena.allocator(), .center = .{ 0, 0 }, .px = 100, .tolerance = 0 };
    const cb = r.surface();
    const f: vector.CFeature = .{ .cls = "SOUNDG", .scamin = 5000, .display_priority = 0, .display_plane = .under_radar, .display_category = .other, .paint_key = 0 };
    for ([_][]const u8{ "SOUNDS12", "SOUNDS54", "SOUNDS12", "BOYLAT13" }) |n| cb.draw_sprite.?(cb.ctx, &f, n.ptr, n.len, .{ .x = 0.5, .y = 0.25 }, 0, .viewport, 6.614, 1);
    try std.testing.expectEqual(@as(usize, 3), r.items.items.len);
    try std.testing.expectEqualStrings("6.61 SOUNDS12,SOUNDS54", r.signs.map.keys()[r.items.items[0].ref]);
    try std.testing.expectEqual(@as(u32, 5000), r.items.items[0].scamin);
    try std.testing.expectEqual([2]f32{ 50, 25 }, r.items.items[0].pts[0]);
}

test "the file: the head, the parts, and a run of two lines" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const style: Style = .{ .kind = .line, .a = 1, .size = 2 };
    const items = [_]Item{
        .{ .style = style, .scamin = 0, .pts = &.{ .{ 0, 0 }, .{ 1, 1 } }, .rings = &.{2} },
        .{ .style = style, .scamin = 9, .pts = &.{ .{ 2, 2 }, .{ 3, 3 }, .{ 4, 4 } }, .rings = &.{3} },
    };
    var w: std.Io.Writer.Allocating = .init(a);
    _ = try write(a, &w.writer, magic, .{ .lon = 1, .lat = 2, .zoom = 3, .w = 4, .h = 5 }, &items, &.{ .{ 0x112233ff, 0, 0 }, .{ 0, 0, 0 } }, &.{"a\nb"}, no_sheet, no_sheet, &.{});
    const b = w.written();
    try std.testing.expectEqualStrings(magic, b[0..8]);
    const word = struct {
        fn at(bytes: []const u8, i: usize) u32 {
            return std.mem.readInt(u32, bytes[i..][0..4], .little);
        }
    }.at;
    try std.testing.expectEqual(@as(u32, 4), word(b, 44)); // the parts
    var part: [4][]const u8 = undefined;
    for (&part, 0..) |*p, i| {
        const at = 48 + 16 * i;
        p.* = b[word(b, at + 8)..][0..word(b, at + 12)];
        try std.testing.expectEqualStrings(([_][]const u8{ "PALE", "TEXT", "RUNS", "DATA" })[i], b[at..][0..4]);
    }
    try std.testing.expectEqualSlices(u8, &.{ 0x11, 0x22, 0x33, 0xff }, part[0][0..4]);
    try std.testing.expectEqualStrings("a b\n", part[1]);
    try std.testing.expectEqual(@as(usize, 32), part[2].len); // one run
    try std.testing.expectEqual(@as(u32, 2), word(part[2], 24));
    // Two scale limits, two counts of rings, two counts of points, five points.
    try std.testing.expectEqual(@as(usize, 4 * (2 + 2 + 2 + 10)), part[3].len);
    try std.testing.expectEqual(@as(u32, 9), word(part[3], 4));
    try std.testing.expectEqual(@as(u32, 3), word(part[3], 20));
}

test "the triangles of a run count the places of the items before" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const style: Style = .{ .kind = .area, .a = 1 };
    const square = [_][2]f32{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 4 }, .{ 0, 4 } };
    // The second one has a hole, by its other direction.
    const holed = square ++ [_][2]f32{ .{ 1, 1 }, .{ 1, 3 }, .{ 3, 3 }, .{ 3, 1 } };
    const items = [_]Item{
        .{ .style = style, .scamin = 0, .pts = &square, .rings = &.{4} },
        .{ .style = style, .scamin = 0, .pts = &holed, .rings = &.{ 4, 4 } },
    };
    var w: std.Io.Writer.Allocating = .init(a);
    try std.testing.expectEqual(@as(u32, 10), try write(a, &w.writer, magic, .{ .lon = 1, .lat = 2, .zoom = 3, .w = 4, .h = 5 }, &items, &.{.{ 1, 2, 3 }}, &.{}, no_sheet, no_sheet, &.{}));
    const b = w.written();
    const row = b[48 + 16 * 3 ..][0..16]; // after PALE, RUNS, and DATA
    try std.testing.expectEqualStrings("TRIA", row[0..4]);
    const t = b[std.mem.readInt(u32, row[8..12], .little)..][0..std.mem.readInt(u32, row[12..16], .little)];
    var head: [3]u32 = undefined;
    for (&head, 0..) |*h, i| h.* = std.mem.readInt(u32, t[4 * i ..][0..4], .little);
    try std.testing.expectEqualSlices(u32, &.{ 2, 8, 12 }, &head);
    // The area of the triangles of each item: 16, and 16 less the hole of 4.
    const at = struct {
        fn at(x: []const u8, c: usize) [2]f32 {
            const v = std.mem.readInt(u16, x[12 + 8 * 12 + 2 * c ..][0..2], .little);
            var p: [2]f32 = undefined;
            for (&p, 0..) |*q, k| q.* = @bitCast(std.mem.readInt(u32, x[12 + 8 * @as(usize, v) + 4 * k ..][0..4], .little));
            return p;
        }
    }.at;
    var sums: [2]f32 = .{ 0, 0 };
    for (0..10) |i| {
        const p = [3][2]f32{ at(t, 3 * i), at(t, 3 * i + 1), at(t, 3 * i + 2) };
        sums[@intFromBool(i >= 2)] += @abs((p[1][0] - p[0][0]) * (p[2][1] - p[0][1]) - (p[2][0] - p[0][0]) * (p[1][1] - p[0][1])) / 2;
    }
    try std.testing.expectEqual([2]f32{ 16, 12 }, sums);
}

test "a shape is in the block of its middle, and a figure in the block of its place" {
    const side = 4 * block_px;
    const over = [_][2]f32{ .{ -1030, -1030 }, .{ -500, -500 } }; // a few pixels over each edge
    try std.testing.expectEqual([2]usize{ 0, 0 }, blockOf(.{ .style = .{ .kind = .area }, .scamin = 0, .pts = &over }, side).?);
    try std.testing.expectEqual([2]usize{ 2, 1 }, blockOf(.{ .style = .{ .kind = .line, .flags = 2 }, .scamin = 0, .pts = &over, .place = .{ 0, -1 } }, side).?);
    // An italic text has the same bit as a figure.
    const at = [_][2]f32{.{ 1023, -1024 }};
    try std.testing.expectEqual([2]usize{ 3, 0 }, blockOf(.{ .style = .{ .kind = .text, .flags = 2 }, .scamin = 0, .pts = &at }, side).?);
    // The next view has it.
    const next = [_][2]f32{.{ 1024, 0 }};
    try std.testing.expect(blockOf(.{ .style = .{ .kind = .sign }, .scamin = 0, .pts = &next }, side) == null);
}

test "lonLat gives back the place that world took" {
    for ([_][2]f64{ .{ -76.4767, 38.9763 }, .{ 179.5, -60 }, .{ 0, 0 } }) |p| {
        const w = world(p[0], p[1]);
        const q = lonLat(w[0], w[1]);
        for (p, q) |x, y| try std.testing.expectApproxEqAbs(x, y, 1e-9);
    }
}
