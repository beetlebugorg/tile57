//! Mapbox Vector Tile (MVT) v2 encoder + a minimal decoder for tests.
//!
//! The encoder takes plain-data `Tile`/`Layer`/`Feature` structs (so the same
//! types cross the C ABI later) and produces protobuf bytes per the MVT spec:
//! https://github.com/mapbox/vector-tile-spec/tree/master/2.1
//!
//! Geometry coordinates are already in tile space (0..extent); the encoder does
//! the command/zigzag/delta encoding. This mirrors internal/engine/mvt in the
//! Go reference.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const GeomType = enum(u32) { unknown = 0, point = 1, linestring = 2, polygon = 3 };

pub const Point = struct { x: i32, y: i32 };

/// A tag value. Strings are borrowed; the caller owns them for the encode call.
pub const Value = union(enum) {
    string: []const u8,
    float: f32,
    double: f64,
    int: i64,
    uint: u64,
    boolean: bool,

    fn eql(a: Value, b: Value) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .string => std.mem.eql(u8, a.string, b.string),
            .float => a.float == b.float,
            .double => a.double == b.double,
            .int => a.int == b.int,
            .uint => a.uint == b.uint,
            .boolean => a.boolean == b.boolean,
        };
    }
};

pub const Prop = struct { key: []const u8, value: Value };

pub const Feature = struct {
    id: ?u64 = null,
    geom_type: GeomType,
    /// Geometry parts: one part per point (points), per line (linestrings), or
    /// per ring — exterior then holes — (polygons). Coordinates in tile space.
    parts: []const []const Point,
    properties: []const Prop = &.{},
};

pub const Layer = struct {
    name: []const u8,
    extent: u32 = 4096,
    features: []const Feature,
};

pub const Tile = struct {
    layers: []const Layer,
};

// ---- protobuf primitives ------------------------------------------------

const Buf = std.ArrayList(u8);

fn putVarint(b: *Buf, a: Allocator, value: u64) !void {
    var v = value;
    while (v >= 0x80) : (v >>= 7) {
        try b.append(a, @intCast((v & 0x7F) | 0x80));
    }
    try b.append(a, @intCast(v));
}

fn putTag(b: *Buf, a: Allocator, field: u32, wire: u3) !void {
    try putVarint(b, a, (@as(u64, field) << 3) | wire);
}

fn putLenDelim(b: *Buf, a: Allocator, field: u32, bytes: []const u8) !void {
    try putTag(b, a, field, 2);
    try putVarint(b, a, bytes.len);
    try b.appendSlice(a, bytes);
}

fn zigzag(n: i64) u64 {
    return @bitCast((n << 1) ^ (n >> 63));
}

// ---- geometry -----------------------------------------------------------

fn cmd(id: u32, count: u32) u32 {
    return (id & 0x7) | (count << 3);
}

fn encodeGeometry(b: *Buf, a: Allocator, gt: GeomType, parts: []const []const Point) !void {
    var cx: i32 = 0;
    var cy: i32 = 0;
    for (parts) |part| {
        if (part.len == 0) continue;
        switch (gt) {
            .point => {
                // A single MoveTo covering all points in this "part".
                try putVarint(b, a, cmd(1, @intCast(part.len)));
                for (part) |p| {
                    try putVarint(b, a, zigzag(p.x - cx));
                    try putVarint(b, a, zigzag(p.y - cy));
                    cx = p.x;
                    cy = p.y;
                }
            },
            .linestring, .polygon => {
                // For polygons the MVT ring is implicitly closed by ClosePath, so a
                // closing-duplicate vertex (last == first, as S-57 area ring assembly
                // produces) must be dropped or it encodes a redundant LineTo back to
                // the start. Mirrors the Go encoder's dropClosingDuplicate; linestrings
                // keep every vertex (encodeLines never drops it).
                var ring = part;
                if (gt == .polygon and ring.len >= 2 and
                    ring[ring.len - 1].x == ring[0].x and ring[ring.len - 1].y == ring[0].y)
                {
                    ring = ring[0 .. ring.len - 1];
                }
                // MoveTo first vertex.
                try putVarint(b, a, cmd(1, 1));
                try putVarint(b, a, zigzag(ring[0].x - cx));
                try putVarint(b, a, zigzag(ring[0].y - cy));
                cx = ring[0].x;
                cy = ring[0].y;
                // LineTo the remaining vertices.
                const rest = ring[1..];
                if (rest.len > 0) {
                    try putVarint(b, a, cmd(2, @intCast(rest.len)));
                    for (rest) |p| {
                        try putVarint(b, a, zigzag(p.x - cx));
                        try putVarint(b, a, zigzag(p.y - cy));
                        cx = p.x;
                        cy = p.y;
                    }
                }
                if (gt == .polygon) try putVarint(b, a, cmd(7, 1)); // ClosePath
            },
            .unknown => {},
        }
    }
}

// ---- value encoding -----------------------------------------------------

fn encodeValue(b: *Buf, a: Allocator, v: Value) !void {
    var inner = Buf.empty;
    defer inner.deinit(a);
    switch (v) {
        .string => |s| try putLenDelim(&inner, a, 1, s),
        .float => |f| {
            try putTag(&inner, a, 2, 5);
            const bits: u32 = @bitCast(f);
            try inner.appendSlice(a, std.mem.asBytes(&std.mem.nativeToLittle(u32, bits)));
        },
        .double => |d| {
            try putTag(&inner, a, 3, 1);
            const bits: u64 = @bitCast(d);
            try inner.appendSlice(a, std.mem.asBytes(&std.mem.nativeToLittle(u64, bits)));
        },
        .int => |i| {
            try putTag(&inner, a, 4, 0);
            try putVarint(&inner, a, @bitCast(i));
        },
        .uint => |u| {
            try putTag(&inner, a, 5, 0);
            try putVarint(&inner, a, u);
        },
        .boolean => |x| {
            try putTag(&inner, a, 7, 0);
            try putVarint(&inner, a, @intFromBool(x));
        },
    }
    try putLenDelim(b, a, 4, inner.items); // Layer.values (field 4)
}

// ---- encode -------------------------------------------------------------

/// Encode a tile to MVT protobuf bytes. Caller owns the returned slice.
pub fn encode(gpa: Allocator, tile: Tile) ![]u8 {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    var out = Buf.empty;
    errdefer out.deinit(gpa);

    for (tile.layers) |layer| {
        var lb = Buf.empty; // layer message body

        // Intern keys and values across this layer's features.
        var keys = std.ArrayList([]const u8).empty;
        var values = std.ArrayList(Value).empty;
        var key_idx = std.StringHashMap(u32).init(a);

        // Pre-compute per-feature tag arrays.
        var feat_tags = std.ArrayList([]u32).empty;
        for (layer.features) |f| {
            var tags = std.ArrayList(u32).empty;
            for (f.properties) |p| {
                const ki = key_idx.get(p.key) orelse blk: {
                    const idx: u32 = @intCast(keys.items.len);
                    try keys.append(a, p.key);
                    try key_idx.put(p.key, idx);
                    break :blk idx;
                };
                // Find or add the value (linear; value sets are small per layer).
                var vi: u32 = 0;
                const found = for (values.items, 0..) |vv, i| {
                    if (vv.eql(p.value)) break @as(u32, @intCast(i));
                } else null;
                if (found) |fi| {
                    vi = fi;
                } else {
                    vi = @intCast(values.items.len);
                    try values.append(a, p.value);
                }
                try tags.append(a, ki);
                try tags.append(a, vi);
            }
            try feat_tags.append(a, tags.items);
        }

        // version = 15 (field 15, varint)
        try putTag(&lb, a, 15, 0);
        try putVarint(&lb, a, 2);
        // name = 1
        try putLenDelim(&lb, a, 1, layer.name);

        // features = 2
        for (layer.features, 0..) |f, fi| {
            var fb = Buf.empty;
            if (f.id) |id| {
                try putTag(&fb, a, 1, 0);
                try putVarint(&fb, a, id);
            }
            // tags = 2 (packed)
            const tags = feat_tags.items[fi];
            if (tags.len > 0) {
                var tb = Buf.empty;
                for (tags) |t| try putVarint(&tb, a, t);
                try putLenDelim(&fb, a, 2, tb.items);
            }
            // type = 3
            try putTag(&fb, a, 3, 0);
            try putVarint(&fb, a, @backingInt(f.geom_type));
            // geometry = 4 (packed)
            var gb = Buf.empty;
            try encodeGeometry(&gb, a, f.geom_type, f.parts);
            try putLenDelim(&fb, a, 4, gb.items);

            try putLenDelim(&lb, a, 2, fb.items);
        }

        // keys = 3
        for (keys.items) |k| try putLenDelim(&lb, a, 3, k);
        // values = 4
        for (values.items) |v| try encodeValue(&lb, a, v);
        // extent = 5 (always emit; MapLibre requires it)
        try putTag(&lb, a, 5, 0);
        try putVarint(&lb, a, layer.extent);

        // Tile.layers = 3
        try putLenDelim(&out, gpa, 3, lb.items);
    }

    return out.toOwnedSlice(gpa);
}

// ---- minimal decoder (for tests) ---------------------------------------

pub const DecodedFeature = struct {
    geom_type: GeomType,
    parts: [][]Point,
    properties: []Prop,
};
pub const DecodedLayer = struct {
    name: []const u8,
    extent: u32,
    features: []DecodedFeature,
};

/// The error of a tile that does not follow the MVT wire format.
pub const DecodeError = error{BadTile};

/// Reads protobuf fields from untrusted bytes. Each read checks the buffer
/// bounds and returns error.BadTile on bad input.
const Reader = struct {
    buf: []const u8,
    pos: usize = 0,

    fn more(r: *const Reader) bool {
        return r.pos < r.buf.len;
    }

    /// A base-128 varint of at most 10 bytes. The 10th byte holds bit 63
    /// only, so a value above 1 there is an overflow.
    fn varint(r: *Reader) DecodeError!u64 {
        var result: u64 = 0;
        var n: u32 = 0;
        while (n < 10) : (n += 1) {
            if (r.pos >= r.buf.len) return error.BadTile;
            const b = r.buf[r.pos];
            r.pos += 1;
            if (n == 9 and b > 1) return error.BadTile;
            result |= @as(u64, b & 0x7F) << @intCast(n * 7);
            if (b & 0x80 == 0) return result;
        }
        return error.BadTile;
    }

    fn varint32(r: *Reader) DecodeError!u32 {
        return std.math.cast(u32, try r.varint()) orelse error.BadTile;
    }

    fn bytes(r: *Reader, n: u64) DecodeError![]const u8 {
        if (n > r.buf.len - r.pos) return error.BadTile;
        const len: usize = @intCast(n);
        const s = r.buf[r.pos..][0..len];
        r.pos += len;
        return s;
    }

    /// The bytes of a length-delimited field.
    fn lenDelim(r: *Reader) DecodeError![]const u8 {
        return r.bytes(try r.varint());
    }

    fn skip(r: *Reader, wire: u64) DecodeError!void {
        switch (wire) {
            0 => _ = try r.varint(),
            1 => _ = try r.bytes(8),
            2 => _ = try r.lenDelim(),
            5 => _ = try r.bytes(4),
            else => return error.BadTile,
        }
    }
};

fn unzig(u: u64) i64 {
    const i: i64 = @bitCast(u >> 1);
    return i ^ -@as(i64, @intCast(u & 1));
}

/// Decodes a tile. Everything is allocated in `a` (use an arena). The input
/// is untrusted: a malformed tile gives error.BadTile.
pub fn decode(a: Allocator, data: []const u8) (DecodeError || Allocator.Error)![]DecodedLayer {
    var layers = std.ArrayList(DecodedLayer).empty;
    var r = Reader{ .buf = data };
    while (r.more()) {
        const tag = try r.varint();
        const field = tag >> 3;
        const wire = tag & 7;
        if (field == 3 and wire == 2) {
            const lay = try decodeLayer(a, try r.lenDelim());
            try layers.append(a, lay);
        } else try r.skip(wire);
    }
    return layers.items;
}

fn decodeLayer(a: Allocator, data: []const u8) (DecodeError || Allocator.Error)!DecodedLayer {
    var name: []const u8 = "";
    var extent: u32 = 4096;
    var keys = std.ArrayList([]const u8).empty;
    var values = std.ArrayList(Value).empty;
    var feat_bufs = std.ArrayList([]const u8).empty;
    var r = Reader{ .buf = data };
    while (r.more()) {
        const tag = try r.varint();
        const field = tag >> 3;
        const wire = tag & 7;
        const want: u64 = switch (field) {
            15, 5 => 0,
            1, 2, 3, 4 => 2,
            else => wire,
        };
        if (wire != want) return error.BadTile;
        switch (field) {
            15 => _ = try r.varint(),
            1 => name = try r.lenDelim(),
            2 => try feat_bufs.append(a, try r.lenDelim()),
            3 => try keys.append(a, try r.lenDelim()),
            4 => try values.append(a, try decodeValue(try r.lenDelim())),
            5 => extent = try r.varint32(),
            else => try r.skip(wire),
        }
    }
    var feats = std.ArrayList(DecodedFeature).empty;
    for (feat_bufs.items) |fb| {
        try feats.append(a, try decodeFeature(a, fb, keys.items, values.items));
    }
    return .{ .name = name, .extent = extent, .features = feats.items };
}

fn decodeValue(data: []const u8) DecodeError!Value {
    var r = Reader{ .buf = data };
    const tag = try r.varint();
    const field = tag >> 3;
    const wire = tag & 7;
    return switch (field) {
        1 => if (wire != 2) error.BadTile else .{ .string = try r.lenDelim() },
        2 => if (wire != 5) error.BadTile else .{ .float = @bitCast(std.mem.readInt(u32, (try r.bytes(4))[0..4], .little)) },
        3 => if (wire != 1) error.BadTile else .{ .double = @bitCast(std.mem.readInt(u64, (try r.bytes(8))[0..8], .little)) },
        4 => if (wire != 0) error.BadTile else .{ .int = @bitCast(try r.varint()) },
        5 => if (wire != 0) error.BadTile else .{ .uint = try r.varint() },
        7 => if (wire != 0) error.BadTile else .{ .boolean = (try r.varint()) != 0 },
        else => .{ .int = 0 },
    };
}

/// The varints of a packed field, as u32.
fn packed32(a: Allocator, list: *std.ArrayList(u32), data: []const u8) (DecodeError || Allocator.Error)!void {
    var p = Reader{ .buf = data };
    while (p.more()) try list.append(a, try p.varint32());
}

fn decodeFeature(a: Allocator, data: []const u8, keys: []const []const u8, values: []const Value) (DecodeError || Allocator.Error)!DecodedFeature {
    var gt: GeomType = .unknown;
    var tags = std.ArrayList(u32).empty;
    var geom = std.ArrayList(u32).empty;
    var r = Reader{ .buf = data };
    while (r.more()) {
        const tag = try r.varint();
        const field = tag >> 3;
        const wire = tag & 7;
        const want: u64 = switch (field) {
            1, 3 => 0,
            2, 4 => 2,
            else => wire,
        };
        if (wire != want) return error.BadTile;
        switch (field) {
            1 => _ = try r.varint(),
            2 => try packed32(a, &tags, try r.lenDelim()),
            3 => gt = switch (try r.varint()) {
                0 => .unknown,
                1 => .point,
                2 => .linestring,
                3 => .polygon,
                else => return error.BadTile,
            },
            4 => try packed32(a, &geom, try r.lenDelim()),
            else => try r.skip(wire),
        }
    }
    // Properties: key and value index pairs.
    if (tags.items.len % 2 != 0) return error.BadTile;
    var props = std.ArrayList(Prop).empty;
    var i: usize = 0;
    while (i < tags.items.len) : (i += 2) {
        const ki = tags.items[i];
        const vi = tags.items[i + 1];
        if (ki >= keys.len or vi >= values.len) return error.BadTile;
        try props.append(a, .{ .key = keys[ki], .value = values[vi] });
    }
    const parts = try decodeGeometry(a, gt, geom.items);
    return .{ .geom_type = gt, .parts = parts, .properties = props.items };
}

/// Adds a zigzag delta to a coordinate. A result outside i32 is a bad tile.
fn step(c: i32, delta: u32) DecodeError!i32 {
    const v = @as(i64, c) + unzig(delta);
    return std.math.cast(i32, v) orelse error.BadTile;
}

fn decodeGeometry(a: Allocator, gt: GeomType, g: []const u32) (DecodeError || Allocator.Error)![][]Point {
    var parts = std.ArrayList([]Point).empty;
    var cur = std.ArrayList(Point).empty;
    var cx: i32 = 0;
    var cy: i32 = 0;
    var i: usize = 0;
    while (i < g.len) {
        const command = g[i] & 0x7;
        const count = g[i] >> 3;
        i += 1;
        switch (command) {
            1, 2 => { // MoveTo, LineTo
                if (count > (g.len - i) / 2) return error.BadTile;
                var k: u32 = 0;
                while (k < count) : (k += 1) {
                    if (command == 1 and gt != .point and cur.items.len > 0) {
                        try parts.append(a, cur.items);
                        cur = std.ArrayList(Point).empty;
                    }
                    cx = try step(cx, g[i]);
                    cy = try step(cy, g[i + 1]);
                    i += 2;
                    try cur.append(a, .{ .x = cx, .y = cy });
                }
            },
            7 => {}, // ClosePath: ring implicitly closed
            else => return error.BadTile,
        }
    }
    if (cur.items.len > 0) try parts.append(a, cur.items);
    return parts.items;
}

// ---- tests --------------------------------------------------------------

test "round-trip point + polygon with properties" {
    const a = std.testing.allocator;

    const pt_parts = [_][]const Point{&.{.{ .x = 100, .y = 200 }}};
    const poly_parts = [_][]const Point{&.{
        .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 10 }, .{ .x = 0, .y = 10 },
    }};
    const feats = [_]Feature{
        .{ .geom_type = .point, .parts = &pt_parts, .properties = &.{
            .{ .key = "class", .value = .{ .string = "BOYLAT" } },
            .{ .key = "scale", .value = .{ .double = 0.5 } },
        } },
        .{ .geom_type = .polygon, .parts = &poly_parts, .properties = &.{
            .{ .key = "class", .value = .{ .string = "DEPARE" } },
            .{ .key = "drval1", .value = .{ .int = 5 } },
        } },
    };
    const layers = [_]Layer{.{ .name = "test", .features = &feats }};
    const tile = Tile{ .layers = &layers };

    const bytes = try encode(a, tile);
    defer a.free(bytes);

    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const dec = try decode(arena.allocator(), bytes);

    try std.testing.expectEqual(@as(usize, 1), dec.len);
    try std.testing.expectEqualStrings("test", dec[0].name);
    try std.testing.expectEqual(@as(u32, 4096), dec[0].extent);
    try std.testing.expectEqual(@as(usize, 2), dec[0].features.len);

    const p = dec[0].features[0];
    try std.testing.expectEqual(GeomType.point, p.geom_type);
    try std.testing.expectEqual(@as(i32, 100), p.parts[0][0].x);
    try std.testing.expectEqual(@as(i32, 200), p.parts[0][0].y);

    const poly = dec[0].features[1];
    try std.testing.expectEqual(GeomType.polygon, poly.geom_type);
    try std.testing.expectEqual(@as(usize, 4), poly.parts[0].len);
    try std.testing.expectEqual(@as(i32, 10), poly.parts[0][2].x);

    // property round-trip
    try std.testing.expectEqualStrings("class", poly.properties[0].key);
    try std.testing.expectEqualStrings("DEPARE", poly.properties[0].value.string);
    try std.testing.expectEqual(@as(i64, 5), poly.properties[1].value.int);
}

test "polygon closing-duplicate vertex is dropped (dropClosingDuplicate)" {
    const a = std.testing.allocator;

    const open_ring = [_]Point{
        .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 10 }, .{ .x = 0, .y = 10 },
    };
    // Same ring but explicitly closed (last == first), as area assembly produces.
    const closed_ring = [_]Point{
        .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 10 }, .{ .x = 0, .y = 10 }, .{ .x = 0, .y = 0 },
    };

    const open_parts = [_][]const Point{&open_ring};
    const closed_parts = [_][]const Point{&closed_ring};
    const open_feats = [_]Feature{.{ .geom_type = .polygon, .parts = &open_parts }};
    const closed_feats = [_]Feature{.{ .geom_type = .polygon, .parts = &closed_parts }};
    const open_layers = [_]Layer{.{ .name = "t", .features = &open_feats }};
    const closed_layers = [_]Layer{.{ .name = "t", .features = &closed_feats }};

    const open_bytes = try encode(a, Tile{ .layers = &open_layers });
    defer a.free(open_bytes);
    const closed_bytes = try encode(a, Tile{ .layers = &closed_layers });
    defer a.free(closed_bytes);

    // The closing duplicate is dropped, so both encode to byte-identical tiles.
    try std.testing.expectEqualSlices(u8, open_bytes, closed_bytes);

    // And a linestring with a repeated final vertex KEEPS it (no drop).
    const line_parts = [_][]const Point{&closed_ring};
    const line_feats = [_]Feature{.{ .geom_type = .linestring, .parts = &line_parts }};
    const line_layers = [_]Layer{.{ .name = "t", .features = &line_feats }};
    const line_bytes = try encode(a, Tile{ .layers = &line_layers });
    defer a.free(line_bytes);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const dec = try decode(arena.allocator(), line_bytes);
    try std.testing.expectEqual(@as(usize, 5), dec[0].features[0].parts[0].len);
}

test "zigzag" {
    try std.testing.expectEqual(@as(u64, 0), zigzag(0));
    try std.testing.expectEqual(@as(u64, 1), zigzag(-1));
    try std.testing.expectEqual(@as(u64, 2), zigzag(1));
    try std.testing.expectEqual(@as(i64, -1), unzig(zigzag(-1)));
    try std.testing.expectEqual(@as(i64, 12345), unzig(zigzag(12345)));
}

// ---- tile schema + polygon ring winding ------------------------------------

/// The MVT source-layer set of the tile57/2 schema, in emit order. The scene
/// emitter fills these layers and the compositor stitches them by name.
///
/// `safety_contour` holds the depth area edges that are the safety contour for
/// some value of the mariner. It is not in `lines`: a style that has no test of
/// the safety contour draws each line of `lines`.
///
/// `pick_areas` carries no style: it holds the rings of an area that the chart
/// does not fill (a note area), so the cursor pick can find it anywhere inside
/// it. A renderer never reads that layer.
pub const VECTOR_LAYERS = [_][]const u8{
    "areas", "area_patterns", "lines", "safety_contour", "point_symbols", "soundings", "text", "pick_areas",
};

/// Shoelace signed area (x2) of a ring in tile space; only its sign is used.
/// y is down, so a positive value is a clockwise (exterior) ring per the MVT spec.
fn ringSignedArea(ring: []const Point) i64 {
    if (ring.len < 3) return 0;
    var area: i64 = 0;
    var j: usize = ring.len - 1;
    for (ring, 0..) |p, i| {
        const q = ring[j];
        area += @as(i64, q.x) * @as(i64, p.y) - @as(i64, p.x) * @as(i64, q.y);
        j = i;
    }
    return area;
}

/// Even-odd ray test: is tile-space point `pt` inside `ring`?
fn ringContains(ring: []const Point, pt: Point) bool {
    if (ring.len < 3) return false;
    var inside = false;
    const px: f64 = @floatFromInt(pt.x);
    const py: f64 = @floatFromInt(pt.y);
    var j: usize = ring.len - 1;
    for (ring, 0..) |p, i| {
        const q = ring[j];
        const ax: f64 = @floatFromInt(p.x);
        const ay: f64 = @floatFromInt(p.y);
        const bx: f64 = @floatFromInt(q.x);
        const by: f64 = @floatFromInt(q.y);
        if ((ay > py) != (by > py) and
            px < (bx - ax) * (py - ay) / (by - ay) + ax)
        {
            inside = !inside;
        }
        j = i;
    }
    return inside;
}

/// Orient + order a feature's clipped area rings into MVT multipolygon parts so
/// holes are SUBTRACTED instead of filled (e.g. an island inside a sea/depth
/// area). Classify each ring by geometric nesting depth (even = exterior, odd =
/// hole), force exteriors to a positive signed area (clockwise in y-down tile
/// space) and holes to negative, and emit each exterior immediately followed by
/// the holes it directly contains. This is independent of the FSPT USAG tags, and
/// keeps disjoint multi-part areas (multiple exteriors) working as a proper
/// multipolygon. `rings` are the clipped rings (open, >= 3 pts); returned parts
/// may reverse a ring into a fresh copy. The scene emitter and the ownership
/// partition both wind rings through this, so they agree.
pub fn orientAreaRings(a: std.mem.Allocator, rings: []const []const Point) ![]const []const Point {
    const n = rings.len;
    const depth = try a.alloc(usize, n);
    for (rings, 0..) |ri, i| {
        var d: usize = 0;
        for (rings, 0..) |rj, j| {
            if (i != j and ringContains(rj, ri[0])) d += 1;
        }
        depth[i] = d;
    }

    const done = try a.alloc(bool, n);
    @memset(done, false);
    var out = std.ArrayList([]const Point).empty;

    const emit = struct {
        fn one(al: std.mem.Allocator, list: *std.ArrayList([]const Point), ring: []const Point, d: usize) !void {
            const want_pos = (d % 2) == 0; // even depth = exterior (positive), odd = hole
            if ((ringSignedArea(ring) >= 0) == want_pos) {
                try list.append(al, ring);
            } else {
                const rev = try al.alloc(Point, ring.len);
                for (ring, 0..) |p, k| rev[ring.len - 1 - k] = p;
                try list.append(al, rev);
            }
        }
    }.one;

    // Each exterior (even depth) followed by the holes it directly contains, so a
    // decoder attaches each hole to the right exterior (depth exactly +1, inside).
    for (0..n) |i| {
        if (done[i] or depth[i] % 2 != 0) continue;
        done[i] = true;
        try emit(a, &out, rings[i], depth[i]);
        for (0..n) |k| {
            if (done[k] or depth[k] != depth[i] + 1) continue;
            if (ringContains(rings[i], rings[k][0])) {
                done[k] = true;
                try emit(a, &out, rings[k], depth[k]);
            }
        }
    }
    // Safety net: emit anything not placed (malformed nesting) on its own.
    for (0..n) |i| {
        if (done[i]) continue;
        done[i] = true;
        try emit(a, &out, rings[i], depth[i]);
    }
    return out.items;
}

test "orientAreaRings subtracts a hole: exterior CW (+), interior CCW (-)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // A sea-area exterior square (CCW as authored) with a smaller island hole
    // inside it (also CCW as authored). y is down in tile space.
    const ext = [_]Point{
        .{ .x = 0, .y = 0 },     .{ .x = 0, .y = 100 },
        .{ .x = 100, .y = 100 }, .{ .x = 100, .y = 0 },
    };
    const hole = [_]Point{
        .{ .x = 40, .y = 40 }, .{ .x = 40, .y = 60 },
        .{ .x = 60, .y = 60 }, .{ .x = 60, .y = 40 },
    };
    // Pass the hole first to prove ordering is by geometry, not input order.
    const rings = [_][]const Point{ hole[0..], ext[0..] };
    const out = try orientAreaRings(a, &rings);

    try std.testing.expectEqual(@as(usize, 2), out.len);
    try std.testing.expect(ringSignedArea(out[0]) > 0);
    try std.testing.expect(ringSignedArea(out[1]) < 0);
    try std.testing.expect(@abs(ringSignedArea(out[0])) > @abs(ringSignedArea(out[1])));
}

test "orientAreaRings keeps disjoint parts as separate exteriors (multipolygon)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const r0 = [_]Point{
        .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 10 }, .{ .x = 10, .y = 10 }, .{ .x = 10, .y = 0 },
    };
    const r1 = [_]Point{
        .{ .x = 50, .y = 50 }, .{ .x = 50, .y = 60 }, .{ .x = 60, .y = 60 }, .{ .x = 60, .y = 50 },
    };
    const rings = [_][]const Point{ r0[0..], r1[0..] };
    const out = try orientAreaRings(a, &rings);
    try std.testing.expectEqual(@as(usize, 2), out.len);
    try std.testing.expect(ringSignedArea(out[0]) > 0);
    try std.testing.expect(ringSignedArea(out[1]) > 0);
}

fn expectBadTile(bytes: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.BadTile, decode(arena.allocator(), bytes));
}

/// A tile with one layer that holds `feat` as its only feature, plus one key
/// and one value.
fn oneFeatureTile(buf: []u8, feat: []const u8) []const u8 {
    var layer: [256]u8 = undefined;
    var n: usize = 0;
    for ([_]u8{ 0x0A, 1, 'l', 0x1A, 1, 'k', 0x22, 2, 0x28, 1 }) |b| {
        layer[n] = b;
        n += 1;
    }
    layer[n] = 0x12;
    layer[n + 1] = @intCast(feat.len);
    n += 2;
    @memcpy(layer[n..][0..feat.len], feat);
    n += feat.len;
    buf[0] = 0x1A;
    buf[1] = @intCast(n);
    @memcpy(buf[2..][0..n], layer[0..n]);
    return buf[0 .. n + 2];
}

test "decode rejects a truncated varint" {
    try expectBadTile(&.{0x80});
    try expectBadTile(&.{ 0x1A, 0xFF });
}

test "decode rejects a varint of more than 64 bits" {
    try expectBadTile(&.{ 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x02 });
    try expectBadTile(&.{ 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x01 });
}

test "decode rejects a length past the end of the buffer" {
    try expectBadTile(&.{ 0x1A, 0x05, 0x0A });
    try expectBadTile(&.{ 0x1A, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01 });
    // A fixed64 and a fixed32 field with too few bytes.
    try expectBadTile(&.{ 0x09, 1, 2, 3 });
    try expectBadTile(&.{ 0x0D, 1, 2 });
    // A float value with too few bytes.
    try expectBadTile(&.{ 0x1A, 0x04, 0x22, 0x02, 0x15, 0x00 });
}

test "decode rejects a bad wire type" {
    try expectBadTile(&.{0x1B}); // wire type 3
    try expectBadTile(&.{ 0x1A, 0x02, 0x08, 0x01 }); // layer name as a varint
}

test "decode rejects a bad key or value index" {
    var buf: [300]u8 = undefined;
    // Feature tags [1, 0]: key index 1 with one key.
    try expectBadTile(oneFeatureTile(&buf, &.{ 0x12, 2, 1, 0 }));
    // Feature tags [0, 1]: value index 1 with one value.
    try expectBadTile(oneFeatureTile(&buf, &.{ 0x12, 2, 0, 1 }));
    // An odd count of tags.
    try expectBadTile(oneFeatureTile(&buf, &.{ 0x12, 1, 0 }));
    // A geometry type out of range.
    try expectBadTile(oneFeatureTile(&buf, &.{ 0x18, 9 }));
    // Tags [0, 0] are good.
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const dec = try decode(arena.allocator(), oneFeatureTile(&buf, &.{ 0x12, 2, 0, 0 }));
    try std.testing.expectEqual(@as(usize, 1), dec[0].features[0].properties.len);
}

test "decode rejects bad geometry commands" {
    var buf: [300]u8 = undefined;
    // MoveTo with a count of 2 and one coordinate pair.
    try expectBadTile(oneFeatureTile(&buf, &.{ 0x18, 1, 0x22, 3, 0x11, 2, 2 }));
    // An unknown command id.
    try expectBadTile(oneFeatureTile(&buf, &.{ 0x18, 1, 0x22, 1, 0x0B }));
    // Deltas that go past the i32 range: MoveTo(+max), LineTo(+max).
    try expectBadTile(oneFeatureTile(&buf, &.{
        0x18, 2,    0x22, 14,
        0x09, 0xFE, 0xFF, 0xFF,
        0xFF, 0x0F, 0x00, 0x0A,
        0xFE, 0xFF, 0xFF, 0xFF,
        0x0F, 0x00,
    }));
}

test "decode survives truncated and changed copies of a good tile" {
    const a = std.testing.allocator;
    const pt_parts = [_][]const Point{&.{.{ .x = 100, .y = 200 }}};
    const line_parts = [_][]const Point{&.{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 5 }, .{ .x = -3, .y = 7 } }};
    const feats = [_]Feature{
        .{ .geom_type = .point, .parts = &pt_parts, .properties = &.{
            .{ .key = "class", .value = .{ .string = "BOYLAT" } },
            .{ .key = "f", .value = .{ .float = 1.5 } },
            .{ .key = "d", .value = .{ .double = 0.5 } },
        } },
        .{ .geom_type = .linestring, .parts = &line_parts, .properties = &.{
            .{ .key = "u", .value = .{ .uint = 7 } },
            .{ .key = "b", .value = .{ .boolean = true } },
        } },
    };
    const layers = [_]Layer{.{ .name = "test", .features = &feats }};
    const bytes = try encode(a, .{ .layers = &layers });
    defer a.free(bytes);

    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    // Every prefix: a good decode or BadTile, and no panic.
    for (0..bytes.len) |n| {
        _ = arena.reset(.retain_capacity);
        _ = decode(arena.allocator(), bytes[0..n]) catch |e| try std.testing.expectEqual(error.BadTile, e);
    }
    // Random changes to random bytes.
    const copy = try a.dupe(u8, bytes);
    defer a.free(copy);
    var prng = std.Random.DefaultPrng.init(0x5EED);
    const rnd = prng.random();
    for (0..2000) |_| {
        @memcpy(copy, bytes);
        for (0..1 + rnd.uintLessThan(usize, 4)) |_| copy[rnd.uintLessThan(usize, copy.len)] = rnd.int(u8);
        _ = arena.reset(.retain_capacity);
        _ = decode(arena.allocator(), copy) catch |e| try std.testing.expectEqual(error.BadTile, e);
    }
}
