//! The MapLibre adapter: it answers the portrayal questions of the contract
//! (ADAPTER.md of the suite) from MapLibre output alone, the way a MapLibre client draws it. The output
//! comes from any pipeline: the build program writes `style.json` and the tile
//! sources that the style names into OUTDIR. The adapter evaluates the style
//! at a position with the query of charttable (style, source, and query
//! modules only: no map, no GPU, no window).
//!
//! The answers use only the evaluated output (the "MapLibre profile"):
//!
//! - id: the evaluated `icon-image` or `fill-pattern` (or `line-pattern`)
//!   string. Sprite names are S-101 symbol and pattern IDs.
//! - color: the evaluated RGB, mapped back to the S-101 colour tokens of the
//!   palette, with the colour tables of the catalogue. Tokens with the same RGB
//!   all come back.
//! - order: the drawing order of the hits, from 0.
//!
//! The view: a scale 1:SCALE is the zoom log2(559082264.028 / SCALE) - 1, for
//! tiles of 512 px (zoom 0 is one tile of 512 px).

const std = @import("std");
const ct = @import("charttable");

const query = ct.query;
const styles = ct.style;
const pmtiles = ct.pmtiles;
const mvt = ct.mvt;
const mlt = ct.mlt;
const coord = ct.coord;

/// The hit distance of points and lines, in px.
pub const TOLERANCE_PX: f64 = 4;

/// The zoom of a display scale 1:SCALE, for tiles of 512 px.
pub fn scaleZoom(scale: f64) f64 {
    return std.math.log2(559082264.028 / scale) - 1;
}

const Src = struct {
    name: []const u8,
    reader: ?pmtiles.Reader = null,
    /// A z/x/y template below OUTDIR, when the source has `tiles`.
    template: ?[]const u8 = null,
    mlt: bool = false,
    minzoom: u8 = 0,
    maxzoom: u8 = 22,
};

/// One loaded output: the style and its sources.
pub const Output = struct {
    arena: std.heap.ArenaAllocator,
    style: styles.Style,
    srcs: []Src,

    pub fn deinit(self: *Output) void {
        for (self.srcs) |*s| if (s.reader) |*r| r.deinit();
        self.style.deinit();
        self.arena.deinit();
    }
};

pub const Error = error{ NoStyle, BadSource, OutOfMemory } || std.Io.Dir.ReadFileAllocError;

/// Loads OUTDIR/style.json and the sources it names. A PMTiles source is
/// `pmtiles://NAME` (the file NAME below OUTDIR, a path or a base name). A
/// z/x/y source is a `tiles` template, relative to OUTDIR.
pub fn load(gpa: std.mem.Allocator, io: std.Io, outdir: []const u8, msg: *[]const u8) !*Output {
    const out = try gpa.create(Output);
    errdefer gpa.destroy(out);
    out.arena = .init(gpa);
    errdefer out.arena.deinit();
    const a = out.arena.allocator();
    const path = try std.fs.path.join(a, &.{ outdir, "style.json" });
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(64 << 20)) catch {
        msg.* = "no style.json in the build output";
        return error.NoStyle;
    };
    out.style = styles.parse(gpa, text) catch {
        msg.* = "style.json does not parse";
        return error.NoStyle;
    };
    errdefer out.style.deinit();
    var list: std.ArrayList(Src) = .empty;
    var it = out.style.sources.iterator();
    while (it.next()) |e| {
        const v = switch (e.value_ptr.*) {
            .vector => |v| v,
            else => continue,
        };
        var s = Src{ .name = e.key_ptr.*, .minzoom = @intFromFloat(v.minzoom), .maxzoom = @intFromFloat(@min(v.maxzoom, 22)) };
        if (v.encoding) |enc| s.mlt = std.mem.eql(u8, enc, "mlt");
        if (v.url) |u| if (std.mem.startsWith(u8, u, "pmtiles://")) {
            const name = std.fs.path.basename(u["pmtiles://".len..]);
            const p = try std.fs.path.join(a, &.{ outdir, name });
            s.reader = pmtiles.Reader.open(gpa, io, p) catch {
                msg.* = try std.fmt.allocPrint(a, "the source {s} names {s}, which is not in the build output", .{ s.name, name });
                return error.BadSource;
            };
            const h = s.reader.?.header;
            s.mlt = h.tile_type == .mlt;
            s.minzoom = h.min_zoom;
            s.maxzoom = h.max_zoom;
        };
        if (s.reader == null and v.tiles.len > 0) {
            var t = v.tiles[0];
            if (std.mem.indexOf(u8, t, "://")) |k| t = t[k + 3 ..];
            s.template = try std.fs.path.join(a, &.{ outdir, t });
        }
        if (s.reader == null and s.template == null) continue;
        try list.append(a, s);
    }
    out.srcs = list.items;
    return out;
}

fn fillTemplate(a: std.mem.Allocator, t: []const u8, id: coord.TileId) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < t.len) {
        if (std.mem.startsWith(u8, t[i..], "{z}")) {
            try out.print(a, "{d}", .{id.z});
            i += 3;
        } else if (std.mem.startsWith(u8, t[i..], "{x}")) {
            try out.print(a, "{d}", .{id.x});
            i += 3;
        } else if (std.mem.startsWith(u8, t[i..], "{y}")) {
            try out.print(a, "{d}", .{id.y});
            i += 3;
        } else {
            try out.append(a, t[i]);
            i += 1;
        }
    }
    return out.items;
}

/// The hits of the style at the position, in drawing order.
pub fn hits(a: std.mem.Allocator, io: std.Io, o: *Output, lon: f64, lat: f64, zoom: f64) ![]query.Hit {
    const opts = query.Options{ .tolerance_px = TOLERANCE_PX };
    const w = query.worldPoint(lon, lat);
    var tiles: std.ArrayList(query.Tile) = .empty;
    for (try query.sourcesFor(a, &o.style, opts)) |name| {
        const s = for (o.srcs) |*s| {
            if (std.mem.eql(u8, s.name, name)) break s;
        } else continue;
        const z = query.tileZoom(zoom, 0, s.minzoom, s.maxzoom);
        const id = coord.fromWorld(w, z);
        const bytes: []const u8 = blk: {
            if (s.reader) |*r| break :blk (try r.getTile(a, id.z, id.x, id.y)) orelse continue;
            const p = try fillTemplate(a, s.template.?, id);
            break :blk std.Io.Dir.cwd().readFileAlloc(io, p, a, .limited(64 << 20)) catch continue;
        };
        const t = try a.create(mvt.Tile);
        t.* = if (s.mlt) (mlt.decode(a, bytes) catch continue) else (mvt.decode(a, bytes) catch continue);
        try tiles.append(a, .{ .id = id, .tile = t, .source = s.name });
    }
    return query.run(a, &o.style, tiles.items, lon, lat, zoom, opts);
}

/// The colour tokens of each RGB of one palette, from colortables.json.
pub const Tokens = std.AutoHashMapUnmanaged([3]u8, std.ArrayList([]const u8));

pub fn tokens(a: std.mem.Allocator, colortables_json: []const u8, palette: []const u8) !Tokens {
    var out: Tokens = .empty;
    const v = try std.json.parseFromSliceLeaky(std.json.Value, a, colortables_json, .{});
    if (v != .object) return out;
    const p = v.object.get(palette) orelse return out;
    if (p != .object) return out;
    var keys: std.ArrayList([]const u8) = .empty;
    var it = p.object.iterator();
    while (it.next()) |e| try keys.append(a, e.key_ptr.*);
    std.mem.sort([]const u8, keys.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    for (keys.items) |k| {
        const hex = p.object.get(k).?;
        if (hex != .string or hex.string.len != 7 or hex.string[0] != '#') continue;
        var rgb: [3]u8 = undefined;
        for (0..3) |c| rgb[c] = std.fmt.parseInt(u8, hex.string[1 + 2 * c ..][0..2], 16) catch continue;
        const gop = try out.getOrPut(a, rgb);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        try gop.value_ptr.append(a, k);
    }
    return out;
}

/// One display item of a hit: kind, id, and colour tokens.
pub const Item = struct {
    kind: []const u8,
    id: []const u8,
    color: []const []const u8,
};

fn colorTokens(t: *const Tokens, v: ?ct.value.Value) []const []const u8 {
    const c = v orelse return &.{};
    if (c != .color) return &.{};
    const p = c.color.rgba8();
    const l = t.get(.{ p[0], p[1], p[2] }) orelse return &.{};
    return l.items;
}

fn str(v: ?ct.value.Value) ?[]const u8 {
    const x = v orelse return null;
    if (x != .string or x.string.len == 0) return null;
    return x.string;
}

/// The display items of one hit. A symbol layer gives a symbol (icon-image)
/// and a text (text-field), each when set.
pub fn items(a: std.mem.Allocator, t: *const Tokens, h: query.Hit) ![]Item {
    var out: std.ArrayList(Item) = .empty;
    switch (h.layer_type) {
        .fill => if (str(h.get("fill-pattern"))) |p| {
            try out.append(a, .{ .kind = "pattern", .id = p, .color = &.{} });
        } else {
            try out.append(a, .{ .kind = "fill", .id = "", .color = colorTokens(t, h.get("fill-color")) });
        },
        .line => if (str(h.get("line-pattern"))) |p| {
            try out.append(a, .{ .kind = "line", .id = p, .color = &.{} });
        } else {
            try out.append(a, .{ .kind = "line", .id = "simple", .color = colorTokens(t, h.get("line-color")) });
        },
        .symbol => {
            if (str(h.get("icon-image"))) |p| try out.append(a, .{ .kind = "symbol", .id = p, .color = &.{} });
            if (str(h.get("text-field"))) |p| try out.append(a, .{ .kind = "text", .id = p, .color = colorTokens(t, h.get("text-color")) });
        },
        else => {},
    }
    return out.items;
}
