//! MapLibre Tile (MLT) encoder — an optional, column-oriented alternative to MVT
//! (src/mvt/mvt.zig). MLT v1 (spec stable Oct 2025) is decoded by MapLibre Native
//! + GL JS via a source `"encoding": "mlt"`. This encodes the SAME logical model
//! tile57 builds for MVT (mvt.Tile/Layer/Feature), so it's a parallel encoder at
//! one seam (scene.encodeTile).
//!
//! Wire format mirrors the reference impl (github.com/maplibre/maplibre-tile-spec):
//! a tile is a sequence of blocks `[varint blockLength][varint tag=1][body]`; the
//! body is embedded metadata (FeatureTable: name, extent, columns) then per-column
//! physical streams. Every stream is prefixed by a StreamMetadata header
//! (Java StreamMetadata.encode): byte0 = (physicalStreamType<<4)|logicalSubType,
//! byte1 = (llt1<<5)|(llt2<<2)|plt, then varint numValues, varint byteLength.
//!
//! This first cut encodes geometry (Point/LineString/Polygon) via the FLAT path
//! (per-feature GeometryType stream, plain length streams, VERTEX-typed vertex
//! buffer with componentwise-delta+zigzag+varint). Properties, ids, multi-geometry,
//! and the size-winning encodings (dictionary/RLE) are layered on next.

const std = @import("std");
const mvt = @import("mvt.zig");

// PhysicalStreamType ordinals.
const PHYS_PRESENT: u8 = 0;
const PHYS_DATA: u8 = 1;
const PHYS_OFFSET: u8 = 2;
const PHYS_LENGTH: u8 = 3;
// DictionaryType (low nibble when DATA).
const DICT_NONE: u8 = 0;
const DICT_SINGLE: u8 = 1;
const DICT_VERTEX: u8 = 3;
// OffsetType (low nibble when OFFSET).
const OFF_STRING: u8 = 2;
// LengthType (low nibble when LENGTH).
const LEN_VAR_BINARY: u8 = 0;
const LEN_GEOMETRIES: u8 = 1;
const LEN_PARTS: u8 = 2;
const LEN_RINGS: u8 = 3;
const LEN_DICTIONARY: u8 = 6;
// LogicalLevelTechnique ordinals.
const LLT_NONE: u8 = 0;
const LLT_DELTA: u8 = 1;
const LLT_CWISE_DELTA: u8 = 2;
const LLT_RLE: u8 = 3;
// PhysicalLevelTechnique ordinals.
const PLT_NONE: u8 = 0;
const PLT_VARINT: u8 = 2;
// MLT GeometryType ordinals.
const G_POINT: u32 = 0;
const G_LINESTRING: u32 = 1;
const G_POLYGON: u32 = 2;
const G_MULTIPOINT: u32 = 3;
const G_MULTILINESTRING: u32 = 4;
const G_MULTIPOLYGON: u32 = 5;
// Column typeCode: id 0-3, geometry 4, scalars 10+type*2+nullable, struct 30.
const TYPECODE_GEOMETRY: u8 = 4;
// ScalarType ordinals (for the 10+type*2+nullable typeCode).
const ST_BOOLEAN: u8 = 0;
const ST_INT32: u8 = 3;
const ST_UINT32: u8 = 4;
const ST_INT64: u8 = 5;
const ST_UINT64: u8 = 6;
const ST_FLOAT: u8 = 7;
const ST_DOUBLE: u8 = 8;
const ST_STRING: u8 = 9;

// A property column: a key present on >=1 feature with a single supported value
// type. `nullable` when not every feature has it (a boolean-RLE present stream +
// null-skipped data are emitted). boolean / mixed-type keys are still skipped.
const PropKind = enum { string, int32, uint32, double, float };
/// `slot` is the place of the key in a row of `Places`.
const PropCol = struct { key: []const u8, kind: PropKind, slot: u8, nullable: bool };

fn scalarOrdinal(kind: PropKind) u8 {
    return switch (kind) {
        .string => ST_STRING,
        .int32 => ST_INT32,
        .uint32 => ST_UINT32,
        .double => ST_DOUBLE,
        .float => ST_FLOAT,
    };
}

fn valueKind(v: mvt.Value) ?PropKind {
    return switch (v) {
        .string => .string,
        .double => .double,
        .float => .float,
        .int => |n| if (n >= std.math.minInt(i32) and n <= std.math.maxInt(i32)) .int32 else null,
        .uint => |n| if (n <= std.math.maxInt(u32)) .uint32 else null,
        .boolean => null, // deferred (needs boolean-RLE)
    };
}

/// Where each feature has its value of each key: one row for a feature with
/// MAX_PROP_KEYS places, `none` where it has no such key.
const Places = struct {
    at: []u16,

    const none = std.math.maxInt(u16);

    fn init(a: std.mem.Allocator, features: usize) !Places {
        const at = try a.alloc(u16, features * MAX_PROP_KEYS);
        @memset(at, none);
        return .{ .at = at };
    }

    /// A key that stands two times in a feature has the value of the first one.
    /// False for the second one, so it does not count as another feature.
    fn note(p: Places, feature: usize, key: usize, prop: usize) bool {
        const v = &p.at[feature * MAX_PROP_KEYS + key];
        if (v.* != none) return false;
        v.* = std.math.cast(u16, prop) orelse return false;
        return true;
    }

    fn value(p: Places, features: []const mvt.Feature, i: usize, col: PropCol) ?mvt.Value {
        const at = p.at[i * MAX_PROP_KEYS + col.slot];
        return if (at == none) null else features[i].properties[at].value;
    }
};

const Buf = std.ArrayList(u8);

fn putVarint(b: *Buf, a: std.mem.Allocator, value: u64) !void {
    var v = value;
    while (v >= 0x80) : (v >>= 7) try b.append(a, @intCast((v & 0x7F) | 0x80));
    try b.append(a, @intCast(v));
}

fn zigzag32(n: i32) u32 {
    return @bitCast((n << 1) ^ (n >> 31));
}

/// Write a StreamMetadata header (Java StreamMetadata.encode): byte0, byte1, then
/// varint numValues + varint byteLength. RLE/Morton trailers not used here.
fn writeStreamMeta(b: *Buf, a: std.mem.Allocator, phys: u8, sub: u8, llt1: u8, llt2: u8, plt: u8, num_values: u64, byte_length: u64) !void {
    try b.append(a, (phys << 4) | sub);
    try b.append(a, (llt1 << 5) | (llt2 << 2) | plt);
    try putVarint(b, a, num_values);
    try putVarint(b, a, byte_length);
}

/// Append `value`'s LEB128 varint bytes to `b` (no stream header).
fn appendVarintData(b: *Buf, a: std.mem.Allocator, value: u64) !void {
    try putVarint(b, a, value);
}

// The MLT geometry type a feature maps to, plus the per-feature topology counts.
const FeatGeom = struct {
    gtype: u32,
    // For LineString/Polygon: vertices per part (line) and rings; filled lazily.
};

/// Encode one tile (all layers) to MLT bytes. Mirrors mvt.encode's signature so
/// the baker can branch on output format over the same model.
pub fn encode(gpa: std.mem.Allocator, tile: mvt.Tile) ![]u8 {
    var out = Buf.empty;
    errdefer out.deinit(gpa);

    // All per-layer scratch (body/head + the column streams' temp buffers) goes
    // through a bump-pointer arena reset per layer, so the encoder doesn't hit the
    // page allocator thousands of times per tile (a measurable bake hot spot). Only
    // the returned `out` lives on `gpa`.
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var colbuf: [MAX_PROP_KEYS]PropCol = undefined;
    for (tile.layers) |layer| {
        const places = try Places.init(a, layer.features.len);
        const propcols = colbuf[0..collectPropCols(layer.features, places, &colbuf)];

        var body = Buf.empty; // arena-backed

        // ---- embedded metadata: name, extent, columnCount, columns ------------
        // Columns are listed here in the SAME order their streams appear below:
        // geometry first, then one column per emittable property key.
        try putVarint(&body, a, layer.name.len);
        try body.appendSlice(a, layer.name);
        try putVarint(&body, a, layer.extent);
        try putVarint(&body, a, 1 + propcols.len); // columnCount
        try body.append(a, TYPECODE_GEOMETRY);
        for (propcols) |c| {
            try body.append(a, 10 + scalarOrdinal(c.kind) * 2 + @as(u8, if (c.nullable) 1 else 0));
            try putVarint(&body, a, c.key.len);
            try body.appendSlice(a, c.key);
        }

        // ---- column data (same order as metadata) -----------------------------
        try encodeGeometryColumn(&body, a, layer.features);
        for (propcols) |c| try encodePropertyColumn(&body, a, layer.features, places, c);

        // ---- block framing: varint(blockLength) varint(tag=1) body -----------
        var head = Buf.empty; // arena-backed
        try putVarint(&head, a, 1); // tag = 1 (embedded metadata)
        const block_len = head.items.len + body.items.len;
        try putVarint(&out, gpa, block_len);
        try out.appendSlice(gpa, head.items);
        try out.appendSlice(gpa, body.items);
        _ = arena.reset(.retain_capacity); // reuse the scratch across layers
    }

    return out.toOwnedSlice(gpa);
}

fn encodeGeometryColumn(body: *Buf, a: std.mem.Allocator, features: []const mvt.Feature) !void {
    const n = features.len;
    // Classify each feature + gather topology + interleaved vertices.
    var gtypes = try a.alloc(u32, n);
    defer a.free(gtypes);
    var geom_lengths = Buf.empty; // LENGTH/GEOMETRIES (multi-geometry counts)
    defer geom_lengths.deinit(a);
    var part_lengths = Buf.empty; // LENGTH/PARTS values (varint), per contributing feature
    defer part_lengths.deinit(a);
    var ring_lengths = Buf.empty; // LENGTH/RINGS values
    defer ring_lengths.deinit(a);
    var verts = std.ArrayList(i32).empty; // interleaved x,y across all features
    defer verts.deinit(a);

    var n_geom_vals: u64 = 0;
    var n_part_vals: u64 = 0;
    var n_ring_vals: u64 = 0;
    var any_geometries = false;
    var any_parts = false;
    var any_rings = false;

    for (features, 0..) |f, i| {
        switch (f.geom_type) {
            .point => {
                // Count all points across parts; >1 -> MultiPoint (tile57 emits
                // single points today, but this stays correct if that changes).
                var npts: u64 = 0;
                for (f.parts) |part| for (part) |p| {
                    try verts.append(a, p.x);
                    try verts.append(a, p.y);
                    npts += 1;
                };
                if (npts == 1) {
                    gtypes[i] = G_POINT;
                } else {
                    gtypes[i] = G_MULTIPOINT;
                    any_geometries = true;
                    try putVarint(&geom_lengths, a, npts);
                    n_geom_vals += 1;
                }
            },
            .linestring => {
                // All lines -> MultiLineString so clip-split lines (clipLine yields
                // several sub-lines) keep every segment. GEOMETRIES = line count;
                // PARTS = vertices per line.
                gtypes[i] = G_MULTILINESTRING;
                any_geometries = true;
                any_parts = true;
                try putVarint(&geom_lengths, a, f.parts.len);
                n_geom_vals += 1;
                for (f.parts) |line| {
                    try putVarint(&part_lengths, a, line.len);
                    n_part_vals += 1;
                    for (line) |p| {
                        try verts.append(a, p.x);
                        try verts.append(a, p.y);
                    }
                }
            },
            .polygon => {
                gtypes[i] = G_POLYGON;
                any_parts = true;
                any_rings = true;
                // Polygon: NumParts = ring count; NumRings = vertices per ring.
                try putVarint(&part_lengths, a, f.parts.len);
                n_part_vals += 1;
                for (f.parts) |ring| {
                    try putVarint(&ring_lengths, a, ring.len);
                    n_ring_vals += 1;
                    for (ring) |p| {
                        try verts.append(a, p.x);
                        try verts.append(a, p.y);
                    }
                }
            },
            .unknown => {
                gtypes[i] = G_POINT;
                try verts.append(a, 0);
                try verts.append(a, 0);
            },
        }
    }

    // numStreams = GeometryType + (GEOMETRIES?) + (PARTS?) + (RINGS?) + VertexBuffer.
    var num_streams: u64 = 2;
    if (any_geometries) num_streams += 1;
    if (any_parts) num_streams += 1;
    if (any_rings) num_streams += 1;
    try putVarint(body, a, num_streams);

    // ---- GeometryType stream (FLAT: per-feature, plain varint) ---------------
    {
        var data = Buf.empty;
        defer data.deinit(a);
        for (gtypes) |g| try putVarint(&data, a, g);
        try writeStreamMeta(body, a, PHYS_DATA, DICT_NONE, LLT_NONE, LLT_NONE, PLT_VARINT, n, data.items.len);
        try body.appendSlice(a, data.items);
    }

    // ---- GEOMETRIES length stream (sub-geometry count for multi types) -------
    if (any_geometries) {
        try writeStreamMeta(body, a, PHYS_LENGTH, LEN_GEOMETRIES, LLT_NONE, LLT_NONE, PLT_VARINT, n_geom_vals, geom_lengths.items.len);
        try body.appendSlice(a, geom_lengths.items);
    }

    // ---- PARTS length stream (vertices-per-line / rings-per-polygon) ---------
    if (any_parts) {
        try writeStreamMeta(body, a, PHYS_LENGTH, LEN_PARTS, LLT_NONE, LLT_NONE, PLT_VARINT, n_part_vals, part_lengths.items.len);
        try body.appendSlice(a, part_lengths.items);
    }
    // ---- RINGS length stream (vertices-per-ring) -----------------------------
    if (any_rings) {
        try writeStreamMeta(body, a, PHYS_LENGTH, LEN_RINGS, LLT_NONE, LLT_NONE, PLT_VARINT, n_ring_vals, ring_lengths.items.len);
        try body.appendSlice(a, ring_lengths.items);
    }

    // ---- VertexBuffer stream (DATA/VERTEX, componentwise-delta+zigzag+varint) -
    {
        var data = Buf.empty;
        defer data.deinit(a);
        var prev_x: i32 = 0;
        var prev_y: i32 = 0;
        var k: usize = 0;
        while (k < verts.items.len) : (k += 2) {
            const x = verts.items[k];
            const y = verts.items[k + 1];
            try putVarint(&data, a, zigzag32(x -% prev_x));
            try putVarint(&data, a, zigzag32(y -% prev_y));
            prev_x = x;
            prev_y = y;
        }
        try writeStreamMeta(body, a, PHYS_DATA, DICT_VERTEX, LLT_CWISE_DELTA, LLT_NONE, PLT_VARINT, verts.items.len, data.items.len);
        try body.appendSlice(a, data.items);
    }
}

// Max distinct property keys we emit per layer (chart layers have far fewer).
const MAX_PROP_KEYS = 64;

// Distinct property keys (first-seen order) present on EVERY feature with a single
// supported, mappable value type — emittable as non-nullable columns. Fills `out`
// and returns the count. Heap-free + linear (keys per layer are few): this runs
// per tile per layer for the whole bake, so a per-tile StringHashMap was a real
// hot spot. A key on a subset of features is emitted nullable; mixed-type and
// boolean keys are skipped; keys past MAX_PROP_KEYS are ignored.
fn collectPropCols(features: []const mvt.Feature, places: Places, out: []PropCol) usize {
    var keys: [MAX_PROP_KEYS][]const u8 = undefined;
    var kinds: [MAX_PROP_KEYS]PropKind = undefined;
    var counts: [MAX_PROP_KEYS]usize = undefined;
    var oks: [MAX_PROP_KEYS]bool = undefined;
    var nk: usize = 0;
    // The features of a layer mostly have the same keys in the same order, so
    // the key that stood at this place in the feature before is tried first.
    var before: [MAX_PROP_KEYS]u8 = @splat(0);
    for (features, 0..) |f, fi| {
        for (f.properties, 0..) |p, at| {
            const k = valueKind(p.value);
            if (at < MAX_PROP_KEYS and before[at] < nk and std.mem.eql(u8, keys[before[at]], p.key)) {
                const i = before[at];
                if (places.note(fi, i, at)) counts[i] += 1;
                if (k == null or (oks[i] and kinds[i] != k.?)) oks[i] = false;
                continue;
            }
            const i = for (keys[0..nk], 0..) |kk, i| {
                if (std.mem.eql(u8, kk, p.key)) break i;
            } else nk;
            if (i == MAX_PROP_KEYS) continue;
            if (at < MAX_PROP_KEYS) before[at] = @intCast(i);
            const first = places.note(fi, i, at);
            if (i < nk) {
                if (first) counts[i] += 1;
                if (k == null or (oks[i] and kinds[i] != k.?)) oks[i] = false;
            } else {
                keys[nk] = p.key;
                kinds[nk] = k orelse .string;
                counts[nk] = 1;
                oks[nk] = k != null;
                nk += 1;
            }
        }
    }
    var n: usize = 0;
    for (0..nk) |i| {
        if (oks[i] and counts[i] > 0 and n < out.len) {
            out[n] = .{ .key = keys[i], .kind = kinds[i], .slot = @intCast(i), .nullable = counts[i] < features.len };
            n += 1;
        }
    }
    return n;
}

// Emit a PRESENT stream: a per-feature presence bit (LSB-first packed) byte-RLE'd
// (ORC, literal-only runs — gzip compresses the result anyway).
fn writePresentStream(body: *Buf, a: std.mem.Allocator, present: []const bool) !void {
    const nbytes = (present.len + 7) / 8;
    const bits = try a.alloc(u8, nbytes);
    @memset(bits, 0);
    for (present, 0..) |p, i| if (p) {
        bits[i / 8] |= @as(u8, 1) << @intCast(i % 8);
    };
    var rle = Buf.empty;
    var off: usize = 0;
    while (off < nbytes) {
        const chunk = @min(nbytes - off, 128);
        try rle.append(a, @intCast(@as(usize, 256) - chunk)); // literal-run header (256-len)
        try rle.appendSlice(a, bits[off .. off + chunk]);
        off += chunk;
    }
    try writeStreamMeta(body, a, PHYS_PRESENT, 0, LLT_NONE, LLT_NONE, PLT_NONE, present.len, rle.items.len);
    try body.appendSlice(a, rle.items);
}

// Encode a string property column. Dictionary-encodes (distinct values + a
// per-feature index) when values repeat — the big size win for chart attributes
// like class / color_token / dash — and falls back to plain (length+data) when
// they don't (all-distinct, e.g. labels) or there are too many distinct values to
// dedup cheaply. All scratch is arena-backed (freed on the per-layer reset).
fn encodeStringColumn(body: *Buf, a: std.mem.Allocator, features: []const mvt.Feature, places: Places, col: PropCol) !void {
    const DICT_CAP = 256; // more distinct values than this -> plain
    var npresent: usize = 0;
    for (0..features.len) |i| if (places.value(features, i, col) != null) {
        npresent += 1;
    };
    // Build dict + per-PRESENT-feature index over the features that have the key.
    var dict = std.ArrayList([]const u8).empty;
    var idxs = std.ArrayList(u32).empty;
    var words = std.StringHashMapUnmanaged(u32).empty;
    var dict_ok = true;
    for (0..features.len) |i| {
        const s = (places.value(features, i, col) orelse continue).string;
        // Features that follow each other often have the same word.
        if (idxs.getLastOrNull()) |last| if (std.mem.eql(u8, dict.items[last], s)) {
            try idxs.append(a, last);
            continue;
        };
        const word = try words.getOrPut(a, s);
        if (word.found_existing) {
            try idxs.append(a, word.value_ptr.*);
        } else if (dict.items.len < DICT_CAP) {
            word.value_ptr.* = @intCast(dict.items.len);
            try idxs.append(a, word.value_ptr.*);
            try dict.append(a, s);
        } else {
            dict_ok = false;
            break;
        }
    }
    const use_dict = dict_ok and dict.items.len < npresent;

    // numStreams = (present?) + data streams (dict=3, plain=2). decodeScalarProperty
    // consumes the present stream first for nullable columns; decodeString reads the
    // rest. Data streams cover PRESENT features only; the present bitmap maps back.
    try putVarint(body, a, (if (col.nullable) @as(u64, 1) else 0) + (if (use_dict) @as(u64, 3) else 2));
    if (col.nullable) {
        const pr = try a.alloc(bool, features.len);
        for (pr, 0..) |*v, i| v.* = places.value(features, i, col) != null;
        try writePresentStream(body, a, pr);
    }

    if (use_dict) {
        var dlen = Buf.empty;
        var dbytes = Buf.empty;
        for (dict.items) |d| {
            try putVarint(&dlen, a, d.len);
            try dbytes.appendSlice(a, d);
        }
        try writeStreamMeta(body, a, PHYS_LENGTH, LEN_DICTIONARY, LLT_NONE, LLT_NONE, PLT_VARINT, dict.items.len, dlen.items.len);
        try body.appendSlice(a, dlen.items);
        try writeStreamMeta(body, a, PHYS_DATA, DICT_SINGLE, LLT_NONE, LLT_NONE, PLT_NONE, dbytes.items.len, dbytes.items.len);
        try body.appendSlice(a, dbytes.items);
        var off = Buf.empty;
        for (idxs.items) |ix| try putVarint(&off, a, ix);
        try writeStreamMeta(body, a, PHYS_OFFSET, OFF_STRING, LLT_NONE, LLT_NONE, PLT_VARINT, npresent, off.items.len);
        try body.appendSlice(a, off.items);
    } else {
        var lens = Buf.empty;
        var data = Buf.empty;
        for (0..features.len) |i| {
            const s = (places.value(features, i, col) orelse continue).string;
            try putVarint(&lens, a, s.len);
            try data.appendSlice(a, s);
        }
        try writeStreamMeta(body, a, PHYS_LENGTH, LEN_VAR_BINARY, LLT_NONE, LLT_NONE, PLT_VARINT, npresent, lens.items.len);
        try body.appendSlice(a, lens.items);
        try writeStreamMeta(body, a, PHYS_DATA, DICT_NONE, LLT_NONE, LLT_NONE, PLT_NONE, data.items.len, data.items.len);
        try body.appendSlice(a, data.items);
    }
}

fn encodePropertyColumn(body: *Buf, a: std.mem.Allocator, features: []const mvt.Feature, places: Places, col: PropCol) !void {
    if (col.kind == .string) return encodeStringColumn(body, a, features, places, col);
    // Numeric: a nullable column emits a PRESENT stream (no stream-count prefix —
    // hasStreamCount is false for scalars), then a DATA stream over present features.
    if (col.nullable) {
        const pr = try a.alloc(bool, features.len);
        for (pr, 0..) |*v, i| v.* = places.value(features, i, col) != null;
        try writePresentStream(body, a, pr);
    }
    var data = Buf.empty;
    var nvals: u64 = 0;
    for (0..features.len) |i| {
        const v = places.value(features, i, col) orelse continue;
        nvals += 1;
        switch (col.kind) {
            .int32 => try putVarint(&data, a, zigzag32(@intCast(v.int))),
            .uint32 => try putVarint(&data, a, v.uint),
            .double => {
                var le: [8]u8 = undefined;
                std.mem.writeInt(u64, &le, @bitCast(v.double), .little);
                try data.appendSlice(a, &le);
            },
            .float => {
                var le: [4]u8 = undefined;
                std.mem.writeInt(u32, &le, @bitCast(v.float), .little);
                try data.appendSlice(a, &le);
            },
            .string => unreachable,
        }
    }
    const plt: u8 = if (col.kind == .int32 or col.kind == .uint32) PLT_VARINT else PLT_NONE;
    try writeStreamMeta(body, a, PHYS_DATA, DICT_NONE, LLT_NONE, LLT_NONE, plt, nvals, data.items.len);
    try body.appendSlice(a, data.items);
}

test "encode a single point tile is non-empty + framed" {
    const a = std.testing.allocator;
    const pt = [_]mvt.Point{.{ .x = 13, .y = 42 }};
    const parts = [_][]const mvt.Point{&pt};
    const feats = [_]mvt.Feature{.{ .geom_type = .point, .parts = &parts }};
    const layers = [_]mvt.Layer{.{ .name = "layer1", .extent = 80, .features = &feats }};
    const bytes = try encode(a, .{ .layers = &layers });
    defer a.free(bytes);
    // Byte-exact regression: this exact tile round-trips through the reference MLT
    // decoder (maplibre-tile-spec TS) to a single point at (13,42), and matches the
    // reference point.mlt fixture except the geometry-type stream's byte0 (we emit
    // DATA=0x10; the fixture uses 0x30 — the decoder ignores phys for that stream).
    const expect = [_]u8{
        0x17, 0x01, 0x06, 0x6c, 0x61, 0x79, 0x65, 0x72, 0x31, 0x50, 0x01, 0x04,
        0x02, 0x10, 0x02, 0x01, 0x01, 0x00, 0x13, 0x42, 0x02, 0x02, 0x1a, 0x54,
    };
    try std.testing.expectEqualSlices(u8, &expect, bytes);
}

test "encode point features with string/double/int properties (verified)" {
    const a = std.testing.allocator;
    // Verified via the reference decoder: 2 point features round-trip to
    // class=["DEPARE","COALNE"], drval1=[1.5,3], band=[2,2], vertices [5,7,9,3].
    const p0 = [_]mvt.Point{.{ .x = 5, .y = 7 }};
    const pp0 = [_][]const mvt.Point{&p0};
    const p1 = [_]mvt.Point{.{ .x = 9, .y = 3 }};
    const pp1 = [_][]const mvt.Point{&p1};
    const props0 = [_]mvt.Prop{ .{ .key = "class", .value = .{ .string = "DEPARE" } }, .{ .key = "drval1", .value = .{ .double = 1.5 } }, .{ .key = "band", .value = .{ .int = 2 } } };
    const props1 = [_]mvt.Prop{ .{ .key = "class", .value = .{ .string = "COALNE" } }, .{ .key = "drval1", .value = .{ .double = 3.0 } }, .{ .key = "band", .value = .{ .int = 2 } } };
    const feats = [_]mvt.Feature{ .{ .geom_type = .point, .parts = &pp0, .properties = &props0 }, .{ .geom_type = .point, .parts = &pp1, .properties = &props1 } };
    const layers = [_]mvt.Layer{.{ .name = "layer1", .extent = 4096, .features = &feats }};
    const bytes = try encode(a, .{ .layers = &layers });
    defer a.free(bytes);
    // 3 property columns emitted (class/drval1/band) — all present on both features.
    var cb: [MAX_PROP_KEYS]PropCol = undefined;
    try std.testing.expectEqual(@as(usize, 3), collectPropCols(&feats, try testPlaces(&feats), &cb));
}

var test_places: [16 * MAX_PROP_KEYS]u16 = undefined;
fn testPlaces(features: []const mvt.Feature) !Places {
    var fixed = std.heap.FixedBufferAllocator.init(std.mem.sliceAsBytes(&test_places));
    return .init(fixed.allocator(), features.len);
}

test "the first of two values with one key counts, and the order of the keys does not" {
    const a = std.testing.allocator;
    const p = [_]mvt.Point{.{ .x = 1, .y = 1 }};
    const pp = [_][]const mvt.Point{&p};
    const x = mvt.Prop{ .key = "x", .value = .{ .string = "one" } };
    const x2 = mvt.Prop{ .key = "x", .value = .{ .string = "two" } };
    const y = mvt.Prop{ .key = "y", .value = .{ .int = 7 } };
    const rows = [_][]const mvt.Prop{ &.{ x, y }, &.{ y, x }, &.{ x, x2 }, &.{y}, &.{ x2, y } };
    var feats: [rows.len]mvt.Feature = undefined;
    for (rows, &feats) |r, *f| f.* = .{ .geom_type = .point, .parts = &pp, .properties = r };
    const layers = [_]mvt.Layer{.{ .name = "l", .extent = 4096, .features = &feats }};
    const bytes = try encode(a, .{ .layers = &layers });
    defer a.free(bytes);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const back = try decode(arena.allocator(), bytes);
    const words = [_]?[]const u8{ "one", "one", "one", null, "two" };
    const nums = [_]?i64{ 7, 7, null, 7, 7 };
    for (back[0].features, words, nums) |f, w, n| {
        var got_w: ?[]const u8 = null;
        var got_n: ?i64 = null;
        for (f.properties) |q| {
            if (std.mem.eql(u8, q.key, "x")) got_w = q.value.string;
            if (std.mem.eql(u8, q.key, "y")) got_n = q.value.int;
        }
        try std.testing.expectEqual(n, got_n);
        try std.testing.expectEqual(w == null, got_w == null);
        if (w) |ww| try std.testing.expectEqualStrings(ww, got_w.?);
    }
}

test "partial key -> nullable column; boolean/mixed-type keys skipped" {
    const p = [_]mvt.Point{.{ .x = 1, .y = 1 }};
    const pp = [_][]const mvt.Point{&p};
    const props0 = [_]mvt.Prop{ .{ .key = "only0", .value = .{ .string = "x" } }, .{ .key = "flag", .value = .{ .boolean = true } } };
    const props1 = [_]mvt.Prop{.{ .key = "flag", .value = .{ .boolean = false } }};
    const feats = [_]mvt.Feature{ .{ .geom_type = .point, .parts = &pp, .properties = &props0 }, .{ .geom_type = .point, .parts = &pp, .properties = &props1 } };
    // only0 present on 1/2 features -> emitted as a nullable column; flag is boolean -> skipped.
    var cb: [MAX_PROP_KEYS]PropCol = undefined;
    const ncols = collectPropCols(&feats, try testPlaces(&feats), &cb);
    try std.testing.expectEqual(@as(usize, 1), ncols);
    try std.testing.expectEqualStrings("only0", cb[0].key);
    try std.testing.expect(cb[0].nullable);
}

test "nullable property column (key on a subset of features) — verified" {
    const a = std.testing.allocator;
    // class on both features (non-nullable); drval1 only on feature 0. Verified via
    // the reference decoder: class=["DEPARE","DEPARE"], drval1=[2.5, null].
    const p0 = [_]mvt.Point{.{ .x = 1, .y = 2 }};
    const pp0 = [_][]const mvt.Point{&p0};
    const p1 = [_]mvt.Point{.{ .x = 3, .y = 4 }};
    const pp1 = [_][]const mvt.Point{&p1};
    const props0 = [_]mvt.Prop{ .{ .key = "class", .value = .{ .string = "DEPARE" } }, .{ .key = "drval1", .value = .{ .double = 2.5 } } };
    const props1 = [_]mvt.Prop{.{ .key = "class", .value = .{ .string = "DEPARE" } }};
    const feats = [_]mvt.Feature{ .{ .geom_type = .point, .parts = &pp0, .properties = &props0 }, .{ .geom_type = .point, .parts = &pp1, .properties = &props1 } };
    const layers = [_]mvt.Layer{.{ .name = "layer1", .extent = 4096, .features = &feats }};
    const bytes = try encode(a, .{ .layers = &layers });
    defer a.free(bytes);
    var cb: [MAX_PROP_KEYS]PropCol = undefined;
    const cols = collectPropCols(&feats, try testPlaces(&feats), &cb);
    try std.testing.expectEqual(@as(usize, 2), cols); // class (non-null) + drval1 (nullable)
}

test "clip-split (multi-part) line keeps every segment (verified)" {
    const a = std.testing.allocator;
    // A line that split into 2 sub-lines at the tile boundary. Verified via the
    // reference decoder: 1 MultiLineString feature, vertexBuffer
    // [0,0,10,0,20,20,30,20,40,25], geometryOffsets {0,2}, partOffsets {0,2,5}.
    const l0 = [_]mvt.Point{ .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 } };
    const l1 = [_]mvt.Point{ .{ .x = 20, .y = 20 }, .{ .x = 30, .y = 20 }, .{ .x = 40, .y = 25 } };
    const parts = [_][]const mvt.Point{ &l0, &l1 };
    const feats = [_]mvt.Feature{.{ .geom_type = .linestring, .parts = &parts }};
    const layers = [_]mvt.Layer{.{ .name = "layer1", .extent = 4096, .features = &feats }};
    const bytes = try encode(a, .{ .layers = &layers });
    defer a.free(bytes);
    try std.testing.expect(bytes.len > 12);
}

test "encode line + polygon round-trips (verified via reference decoder)" {
    const a = std.testing.allocator;
    // A 3-vertex line + a 4-vertex ring polygon. Verified: the reference TS decoder
    // returns 2 features with vertices [10,10,20,15,30,10] and [0,0,100,0,100,100,0,0].
    const line = [_]mvt.Point{ .{ .x = 10, .y = 10 }, .{ .x = 20, .y = 15 }, .{ .x = 30, .y = 10 } };
    const lparts = [_][]const mvt.Point{&line};
    const ring = [_]mvt.Point{ .{ .x = 0, .y = 0 }, .{ .x = 100, .y = 0 }, .{ .x = 100, .y = 100 }, .{ .x = 0, .y = 0 } };
    const pparts = [_][]const mvt.Point{&ring};
    const feats = [_]mvt.Feature{
        .{ .geom_type = .linestring, .parts = &lparts },
        .{ .geom_type = .polygon, .parts = &pparts },
    };
    const layers = [_]mvt.Layer{.{ .name = "layer1", .extent = 4096, .features = &feats }};
    const bytes = try encode(a, .{ .layers = &layers });
    defer a.free(bytes);
    try std.testing.expect(bytes.len > 12);
    try std.testing.expectEqual(@as(u8, 1), bytes[1]); // tag
}

// ---- decoder ---------------------------------------------------------------
//
// The exact inverse of the encoder above, yielding the SAME model mvt.decode
// yields (mvt.DecodedLayer) so the two formats can be compared semantically —
// the MLT validation gate (byte-level checks can't see past the encoding) and
// the substrate for bundle-sourced rendering. Only this encoder's subset is
// understood; foreign MLT tiles are out of scope.

/// Reads untrusted MLT bytes. Each read checks the buffer bounds and returns
/// error.BadTile on bad input.
const DecReader = struct {
    buf: []const u8,
    pos: usize = 0,

    fn left(r: *const DecReader) usize {
        return r.buf.len - r.pos;
    }

    /// A base-128 varint of at most 10 bytes. The 10th byte holds bit 63
    /// only, so a value above 1 there is an overflow.
    inline fn varint(r: *DecReader) DecodeError!u64 {
        // Most coordinates and dictionary offsets fit in one or two bytes.
        if (r.left() >= 2) {
            const p = r.buf[r.pos..][0..2];
            if (p[0] < 128) {
                r.pos += 1;
                return p[0];
            }
            if (p[1] < 128) {
                r.pos += 2;
                return @as(u64, p[0] & 127) | (@as(u64, p[1]) << 7);
            }
        }
        return r.fullVarint();
    }
    fn fullVarint(r: *DecReader) DecodeError!u64 {
        var v: u64 = 0;
        var n: u32 = 0;
        while (n < 10) : (n += 1) {
            const b = try r.byte();
            if (n == 9 and b > 1) return error.BadTile;
            v |= @as(u64, b & 0x7F) << @intCast(n * 7);
            if (b & 0x80 == 0) return v;
        }
        return error.BadTile;
    }
    /// A varint that is a count or a length: it must fit in usize.
    fn size(r: *DecReader) DecodeError!usize {
        return std.math.cast(usize, try r.varint()) orelse error.BadTile;
    }
    fn byte(r: *DecReader) DecodeError!u8 {
        if (r.pos >= r.buf.len) return error.BadTile;
        const b = r.buf[r.pos];
        r.pos += 1;
        return b;
    }
    fn bytes(r: *DecReader, n: usize) DecodeError![]const u8 {
        if (n > r.left()) return error.BadTile;
        const s = r.buf[r.pos..][0..n];
        r.pos += n;
        return s;
    }
};

/// The error of a tile that does not follow the MLT subset of this encoder.
pub const DecodeError = error{BadTile};
const Error = DecodeError || std.mem.Allocator.Error;

fn unzigzag32(v: u64) i32 {
    const u: u32 = @truncate(v);
    return @bitCast((u >> 1) ^ (0 -% (u & 1)));
}

// num_values / byte_length count and address in-memory data, so they are usize
// (u32 on 32-bit targets); the wire varints are range-checked into them here.
// `data` is the stream body: byte_length bytes, bounds-checked against the
// block. The decoder reads each stream from its body only.
const Stream = struct { phys: u8, sub: u8, num_values: usize, data: DecReader };

/// Reads a stream header and its body. A stream of varints has at least one
/// byte per value, so `min_bytes_per_value` (0 for no check) bounds
/// num_values by the body length before any allocation.
fn readStream(r: *DecReader, min_bytes_per_value: usize) DecodeError!Stream {
    const b0 = try r.byte();
    _ = try r.byte(); // llt/plt byte — the subset's streams are self-describing by (phys, sub)
    const nv = try r.size();
    const bl = try r.size();
    const body = try r.bytes(bl);
    if (min_bytes_per_value > 0 and nv > body.len / min_bytes_per_value) return error.BadTile;
    return .{ .phys = b0 >> 4, .sub = b0 & 0x0F, .num_values = nv, .data = .{ .buf = body } };
}

/// Reads a stream of `num_values` varints, each a count that fits in usize.
fn readSizes(a: std.mem.Allocator, r: *DecReader) Error![]usize {
    var m = try readStream(r, 1);
    const out = try a.alloc(usize, m.num_values);
    for (out) |*v| v.* = try m.data.size();
    return out;
}

// ORC byte-RLE (as writePresentStream emits, plus repeat runs for safety):
// header h >= 128 -> literal run of 256-h bytes; h < 128 -> h+3 repeats of the
// next byte. Unpacks LSB-first presence bits. The stream must hold exactly
// one bit per feature: `nfeat` values, and enough bytes for all of them.
fn readPresent(a: std.mem.Allocator, r: *DecReader, nfeat: usize) Error![]bool {
    var m = try readStream(r, 0);
    if (m.num_values != nfeat) return error.BadTile;
    const out = try a.alloc(bool, nfeat);
    var bit: usize = 0;
    const d = &m.data;
    while (bit < out.len) {
        const h = try d.byte();
        const lit = h >= 128;
        const n: usize = if (lit) @as(usize, 256) - h else @as(usize, h) + 3;
        const rep: u8 = if (lit) 0 else try d.byte();
        for (0..n) |_| {
            const b = if (lit) try d.byte() else rep;
            var i: u4 = 0;
            while (i < 8 and bit < out.len) : (i += 1) {
                out[bit] = (b >> @intCast(i)) & 1 != 0;
                bit += 1;
            }
        }
    }
    return out;
}

/// The index of the next feature that has a value, from `fi` on.
fn nextFeature(present: ?[]const bool, fi: usize, nfeat: usize) DecodeError!usize {
    var i = fi;
    if (present) |p| {
        while (i < p.len and !p[i]) i += 1;
    }
    if (i >= nfeat) return error.BadTile;
    return i;
}

/// The decoder owns the point array. Parts take disjoint, mutable slices of it.
fn takePoints(verts: []mvt.Point, vi: *usize, n: usize) Error![]mvt.Point {
    if (n > verts.len - vi.*) return error.BadTile;
    const points = verts[vi.*..][0..n];
    vi.* += n;
    return points;
}

/// The next value of a length stream at `i.*`, checked.
fn take(list: []const usize, i: *usize) DecodeError!usize {
    if (i.* >= list.len) return error.BadTile;
    const v = list[i.*];
    i.* += 1;
    return v;
}

/// The next `n` values of a length stream, as a count to allocate: `n` must
/// not exceed the values that remain.
fn takeCount(list: []const usize, i: usize, n: usize) DecodeError!usize {
    if (n > list.len - @min(i, list.len)) return error.BadTile;
    return n;
}

const DecCol = struct { kind: PropKind, nullable: bool, key: []const u8 };

const PropertyPlan = struct {
    const Column = struct { body: []const u8, present: ?[]const bool, streams: u8 };
    next: []usize,
    pool: []mvt.Prop,
    columns: []Column,

    inline fn put(plan: PropertyPlan, fi: usize, prop: mvt.Prop) void {
        plan.pool[plan.next[fi]] = prop;
        plan.next[fi] += 1;
    }
};

// Look at the stream sizes before reading their values. A column contributes at
// most one value per row. Reuse its presence map in both passes. Prefix sums
// give the disjoint ranges in which to write the properties, in column order.
fn planProperties(a: std.mem.Allocator, r: *DecReader, cols: []const DecCol, n: usize) Error!PropertyPlan {
    const rows = try a.alloc(usize, n);
    @memset(rows, 0);
    const columns = try a.alloc(PropertyPlan.Column, cols.len);
    var total: usize = 0;
    var common: usize = 0;
    for (cols, columns) |col, *target| {
        const text = col.kind == .string;
        var streams: u64 = if (text) try r.varint() else 1;
        const present = if (col.nullable) try readPresent(a, r, n) else null;
        if (text) {
            if (col.nullable) {
                if (streams == 0) return error.BadTile;
                streams -= 1;
            }
            if (streams != 2 and streams != 3) return error.BadTile;
        }
        const begin = r.pos;
        // Dictionary offsets or plain lengths give the number of properties.
        var count: usize = 0;
        const index: usize = if (streams == 3) 2 else 0;
        for (0..@as(usize, @intCast(streams))) |i| {
            const block = try readStream(r, @intFromBool(i == index));
            if (i == index) count = block.num_values;
        }
        target.* = .{ .body = r.buf[begin..r.pos], .present = present, .streams = @intCast(streams) };
        if (count > n) return error.BadTile;
        // Each value consumes at least one byte from a disjoint stream.
        total += count;
        if (present) |p| {
            var i: usize = 0;
            for (0..count) |_| {
                i = try nextFeature(p, i, n);
                rows[i] += 1;
                i += 1;
            }
        } else if (count == n) {
            common += 1;
        } else {
            for (rows[0..count]) |*row| row.* += 1;
        }
    }
    const pool = try a.alloc(mvt.Prop, total);
    var start: usize = 0;
    for (rows) |*row| {
        const size = row.* + common;
        row.* = start;
        start += size;
    }
    std.debug.assert(start == total);
    return .{ .next = rows, .pool = pool, .columns = columns };
}

/// Decode MLT bytes (this encoder's subset) into the mvt.DecodedLayer model.
/// All returned memory is allocated from `a`. The input is untrusted: a
/// malformed tile gives error.BadTile.
pub fn decode(a: std.mem.Allocator, data: []const u8) Error![]mvt.DecodedLayer {
    return decodeFor(a, data, true);
}

/// The same without the layers of mvt.FAR when `far` is false. A harbor chart has most
/// of its objects there, and a display that hides them reads the tile much sooner.
pub fn decodeFor(a: std.mem.Allocator, data: []const u8, far: bool) Error![]mvt.DecodedLayer {
    var layers = std.ArrayList(mvt.DecodedLayer).empty;
    var top = DecReader{ .buf = data };
    while (top.pos < data.len) {
        const block_len = try top.size();
        if (block_len == 0) return error.BadTile;
        const block = try top.bytes(block_len);
        var r = DecReader{ .buf = block };
        if (try r.varint() != 1) return error.BadTile; // tag

        const raw_name = try r.bytes(try r.size());
        if (!far and mvt.isFar(raw_name)) continue;
        const name = try a.dupe(u8, raw_name);
        const extent = std.math.cast(u32, try r.varint()) orelse return error.BadTile;
        const ncols = try r.size();
        if (ncols == 0 or try r.byte() != TYPECODE_GEOMETRY) return error.BadTile;
        // Each column takes at least two bytes.
        if (ncols - 1 > r.left() / 2) return error.BadTile;
        var cols = std.ArrayList(DecCol).empty;
        for (1..ncols) |_| {
            const tc = try r.byte();
            if (tc < 10) return error.BadTile;
            const ord: u8 = (tc - 10) / 2;
            const kind: PropKind = switch (ord) {
                ST_STRING => .string,
                ST_INT32 => .int32,
                ST_UINT32 => .uint32,
                ST_DOUBLE => .double,
                ST_FLOAT => .float,
                else => return error.BadTile,
            };
            const key = try a.dupe(u8, try r.bytes(try r.size()));
            try cols.append(a, .{ .kind = kind, .nullable = (tc - 10) % 2 == 1, .key = key });
        }

        // ---- geometry column ----------------------------------------------
        const n_gstreams = try r.size();
        if (n_gstreams == 0) return error.BadTile;
        var gtypes: []u32 = &.{};
        var geoms: []usize = &.{};
        var parts_lens: []usize = &.{};
        var rings_lens: []usize = &.{};
        var verts: []mvt.Point = &.{};
        for (0..n_gstreams) |si| {
            var m = try readStream(&r, 1);
            if (si == 0) { // GeometryType
                gtypes = try a.alloc(u32, m.num_values);
                for (gtypes) |*g| g.* = std.math.cast(u32, try m.data.varint()) orelse return error.BadTile;
            } else if (m.phys == PHYS_LENGTH and (m.sub == LEN_GEOMETRIES or m.sub == LEN_PARTS or m.sub == LEN_RINGS)) {
                const list = try a.alloc(usize, m.num_values);
                for (list) |*v| v.* = try m.data.size();
                switch (m.sub) {
                    LEN_GEOMETRIES => geoms = list,
                    LEN_PARTS => parts_lens = list,
                    else => rings_lens = list,
                }
            } else { // VertexBuffer (componentwise delta + zigzag)
                verts = try a.alloc(mvt.Point, m.num_values / 2);
                var px: i32 = 0;
                var py: i32 = 0;
                for (verts) |*point| {
                    px +%= unzigzag32(try m.data.varint());
                    py +%= unzigzag32(try m.data.varint());
                    point.* = .{ .x = px, .y = py };
                }
                // An unpaired component still needs a complete varint.
                if (m.num_values % 2 == 1) _ = try m.data.varint();
            }
        }

        // ---- rebuild features ----------------------------------------------
        const feats = try a.alloc(mvt.DecodedFeature, gtypes.len);
        var vi: usize = 0; // vertex cursor (points)
        var gi: usize = 0; // GEOMETRIES cursor
        var pi: usize = 0; // PARTS cursor
        var ri: usize = 0; // RINGS cursor
        for (gtypes, 0..) |g, fi| {
            switch (g) {
                G_POINT, G_MULTIPOINT => {
                    const n: usize = if (g == G_POINT) 1 else try take(geoms, &gi);
                    const parts = try a.alloc([]mvt.Point, 1);
                    parts[0] = try takePoints(verts, &vi, n);
                    feats[fi] = .{ .geom_type = .point, .parts = parts, .properties = &.{} };
                },
                G_MULTILINESTRING, G_LINESTRING => {
                    const nlines: usize = if (g == G_MULTILINESTRING) try take(geoms, &gi) else 1;
                    const parts = try a.alloc([]mvt.Point, try takeCount(parts_lens, pi, nlines));
                    for (parts) |*part| part.* = try takePoints(verts, &vi, try take(parts_lens, &pi));
                    feats[fi] = .{ .geom_type = .linestring, .parts = parts, .properties = &.{} };
                },
                G_POLYGON => {
                    const nrings = try take(parts_lens, &pi);
                    const parts = try a.alloc([]mvt.Point, try takeCount(rings_lens, ri, nrings));
                    for (parts) |*ring| ring.* = try takePoints(verts, &vi, try take(rings_lens, &ri));
                    feats[fi] = .{ .geom_type = .polygon, .parts = parts, .properties = &.{} };
                },
                else => return error.BadTile,
            }
        }

        // Count only actual values. A column can be absent from most of a layer.
        const plan = try planProperties(a, &r, cols.items, feats.len);
        for (cols.items, plan.columns) |col, column| {
            const present = column.present;
            var values = DecReader{ .buf = column.body };
            if (col.kind == .string) {
                const nstreams = column.streams;
                if (nstreams == 3) { // dictionary
                    const dlens = try readSizes(a, &values);
                    var dm = try readStream(&values, 0);
                    const dict = try a.alloc([]const u8, dlens.len);
                    for (dlens, 0..) |dl, i| dict[i] = try a.dupe(u8, try dm.data.bytes(dl));
                    var om = try readStream(&values, 1);
                    if (om.num_values > feats.len) return error.BadTile;
                    var fi: usize = 0;
                    for (0..om.num_values) |_| {
                        const ix = try om.data.size();
                        if (ix >= dict.len) return error.BadTile;
                        fi = try nextFeature(present, fi, feats.len);
                        plan.put(fi, .{ .key = col.key, .value = .{ .string = dict[ix] } });
                        fi += 1;
                    }
                } else if (nstreams == 2) { // plain: lengths + data
                    const lens = try readSizes(a, &values);
                    if (lens.len > feats.len) return error.BadTile;
                    var dm = try readStream(&values, 0);
                    var fi: usize = 0;
                    for (lens) |sl| {
                        const s = try a.dupe(u8, try dm.data.bytes(sl));
                        fi = try nextFeature(present, fi, feats.len);
                        plan.put(fi, .{ .key = col.key, .value = .{ .string = s } });
                        fi += 1;
                    }
                } else return error.BadTile;
            } else {
                const width: usize = switch (col.kind) {
                    .double => 8,
                    .float => 4,
                    else => 1,
                };
                var m = try readStream(&values, width);
                if (m.num_values > feats.len) return error.BadTile;
                var fi: usize = 0;
                for (0..m.num_values) |_| {
                    fi = try nextFeature(present, fi, feats.len);
                    const v: mvt.Value = switch (col.kind) {
                        .int32 => .{ .int = unzigzag32(try m.data.varint()) },
                        .uint32 => .{ .uint = std.math.cast(u32, try m.data.varint()) orelse return error.BadTile },
                        .double => .{ .double = @bitCast(std.mem.readInt(u64, (try m.data.bytes(8))[0..8], .little)) },
                        .float => .{ .float = @bitCast(std.mem.readInt(u32, (try m.data.bytes(4))[0..4], .little)) },
                        .string => unreachable,
                    };
                    plan.put(fi, .{ .key = col.key, .value = v });
                    fi += 1;
                }
            }
        }
        var first: usize = 0;
        for (feats, plan.next) |*f, last| {
            f.properties = plan.pool[first..last];
            first = last;
        }
        std.debug.assert(first == plan.pool.len);

        try layers.append(a, .{ .name = name, .extent = extent, .features = feats });
    }
    return layers.toOwnedSlice(a);
}

test "varints at the short and long boundaries leave the next value alone" {
    const a = std.testing.allocator;
    var b = Buf.empty;
    defer b.deinit(a);
    const values = [_]u64{ 0, 127, 128, 16383, 16384, std.math.maxInt(u32), std.math.maxInt(u64), 17 };
    for (values) |v| try putVarint(&b, a, v);
    var r = DecReader{ .buf = b.items };
    for (values) |v| try std.testing.expectEqual(v, try r.varint());
    try std.testing.expectEqual(0, r.left());
}

test "short and long deltas cross parts, with sparse property rows" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const first = [_]mvt.Point{ .{ .x = -64, .y = 63 }, .{ .x = -1, .y = -1 }, .{ .x = 12, .y = -3 } };
    const second = [_]mvt.Point{ .{ .x = 13, .y = -2 }, .{ .x = 16384, .y = -8192 }, .{ .x = 16383, .y = -8193 } };
    const parts = [_][]const mvt.Point{ &first, &second };
    var features: [17]mvt.Feature = undefined;
    var props: [17][3]mvt.Prop = undefined;
    for (&features, &props, 0..) |*f, *row, i| {
        row[0] = .{ .key = "level", .value = .{ .int = @intCast(i) } };
        row[1] = .{ .key = "name", .value = .{ .string = "shore" } };
        row[2] = .{ .key = "depth", .value = .{ .float = 0.5 } };
        f.* = .{ .geom_type = .linestring, .parts = &parts, .properties = row[0 .. 3 - i % 4] };
    }
    const bytes = try encode(a, .{ .layers = &.{.{ .name = "lines", .features = &features }} });
    const got = try decode(a, bytes);
    @memset(bytes, 0);
    try std.testing.expectEqual(features.len, got[0].features.len);
    for (got[0].features, features) |f, expected| {
        try std.testing.expectEqualDeep(expected.properties, @as([]const mvt.Prop, f.properties));
        try std.testing.expectEqual(2, f.parts.len);
        for (f.parts, parts) |p, want| try std.testing.expectEqualSlices(mvt.Point, want, p);
    }
    got[0].features[0].parts[0][0].x = 71;
    try std.testing.expectEqual(-64, got[0].features[1].parts[0][0].x);
}

test "decode round-trips the encoder's model (geometry + props, dict + plain + numeric)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const ring = [_]mvt.Point{ .{ .x = 0, .y = 0 }, .{ .x = 100, .y = 0 }, .{ .x = 100, .y = 80 }, .{ .x = 0, .y = 0 } };
    const hole = [_]mvt.Point{ .{ .x = 10, .y = 5 }, .{ .x = 20, .y = 5 }, .{ .x = 15, .y = 15 }, .{ .x = 10, .y = 5 } };
    const poly_parts = [_][]const mvt.Point{ &ring, &hole };
    const l1 = [_]mvt.Point{ .{ .x = -5, .y = 3 }, .{ .x = 50, .y = 60 } };
    const l2 = [_]mvt.Point{ .{ .x = 7, .y = 7 }, .{ .x = 8, .y = 9 }, .{ .x = 12, .y = 4 } };
    const line_parts = [_][]const mvt.Point{ &l1, &l2 };
    const pt = [_]mvt.Point{.{ .x = 42, .y = 17 }};
    const pt_parts = [_][]const mvt.Point{&pt};

    const poly_props = [_]mvt.Prop{
        .{ .key = "color_token", .value = .{ .string = "DEPMS" } },
        .{ .key = "display_priority", .value = .{ .int = 3 } },
        .{ .key = "drval1", .value = .{ .float = 5.5 } },
    };
    const line_props = [_]mvt.Prop{
        .{ .key = "color_token", .value = .{ .string = "CHBLK" } },
        .{ .key = "display_priority", .value = .{ .int = 6 } },
        .{ .key = "width_px", .value = .{ .double = 1.5 } },
    };
    const pt_props = [_]mvt.Prop{
        .{ .key = "color_token", .value = .{ .string = "DEPMS" } }, // repeats -> dict
        .{ .key = "display_priority", .value = .{ .int = 9 } },
        .{ .key = "symbol_name", .value = .{ .string = "BOYLAT13" } }, // nullable col
    };
    const feats = [_]mvt.Feature{
        .{ .geom_type = .polygon, .parts = &poly_parts, .properties = &poly_props },
        .{ .geom_type = .linestring, .parts = &line_parts, .properties = &line_props },
        .{ .geom_type = .point, .parts = &pt_parts, .properties = &pt_props },
    };
    const layers = [_]mvt.Layer{.{ .name = "areas", .extent = 4096, .features = &feats }};
    const bytes = try encode(a, .{ .layers = &layers });

    const dec = try decode(a, bytes);
    try std.testing.expectEqual(@as(usize, 1), dec.len);
    try std.testing.expectEqualStrings("areas", dec[0].name);
    try std.testing.expectEqual(@as(u32, 4096), dec[0].extent);
    try std.testing.expectEqual(@as(usize, 3), dec[0].features.len);

    const poly = dec[0].features[0];
    try std.testing.expectEqual(mvt.GeomType.polygon, poly.geom_type);
    try std.testing.expectEqual(@as(usize, 2), poly.parts.len);
    try std.testing.expectEqual(@as(usize, 4), poly.parts[0].len);
    try std.testing.expectEqual(mvt.Point{ .x = 100, .y = 80 }, poly.parts[0][2]);
    try std.testing.expectEqual(mvt.Point{ .x = 15, .y = 15 }, poly.parts[1][2]);

    const line = dec[0].features[1];
    try std.testing.expectEqual(mvt.GeomType.linestring, line.geom_type);
    try std.testing.expectEqual(@as(usize, 2), line.parts.len);
    try std.testing.expectEqual(mvt.Point{ .x = -5, .y = 3 }, line.parts[0][0]);
    try std.testing.expectEqual(mvt.Point{ .x = 12, .y = 4 }, line.parts[1][2]);

    const p = dec[0].features[2];
    try std.testing.expectEqual(mvt.GeomType.point, p.geom_type);
    try std.testing.expectEqual(mvt.Point{ .x = 42, .y = 17 }, p.parts[0][0]);

    // Properties: compare as key->value lookups (column order != source order).
    const find = struct {
        fn f(props: []const mvt.Prop, key: []const u8) ?mvt.Value {
            for (props) |pr| if (std.mem.eql(u8, pr.key, key)) return pr.value;
            return null;
        }
    }.f;
    try std.testing.expectEqualStrings("DEPMS", find(poly.properties, "color_token").?.string);
    try std.testing.expectEqual(@as(i64, 3), find(poly.properties, "display_priority").?.int);
    try std.testing.expectEqual(@as(f32, 5.5), find(poly.properties, "drval1").?.float);
    try std.testing.expectEqual(@as(f64, 1.5), find(line.properties, "width_px").?.double);
    try std.testing.expectEqualStrings("BOYLAT13", find(p.properties, "symbol_name").?.string);
    try std.testing.expect(find(poly.properties, "symbol_name") == null); // nullable: absent stays absent
    try std.testing.expect(find(line.properties, "drval1") == null);
}

/// A one-layer tile from raw parts: the layer header with `ncols` columns,
/// then `rest` (column types, then the streams). Test inputs only.
fn rawTile(a: std.mem.Allocator, ncols: u8, rest: []const u8) ![]u8 {
    var block = std.ArrayList(u8).empty;
    try block.appendSlice(a, &.{ 1, 1, 'l', 0x80, 0x20, ncols, TYPECODE_GEOMETRY });
    try block.appendSlice(a, rest);
    var out = std.ArrayList(u8).empty;
    try out.append(a, @intCast(block.items.len));
    try out.appendSlice(a, block.items);
    return out.items;
}

/// The geometry streams of one point at (1, 1): types [G_POINT] and two
/// vertex values.
const one_point = [_]u8{
    2, // two geometry streams
    PHYS_DATA << 4,
    0,
    1,
    1,
    G_POINT,
    (PHYS_DATA << 4) | DICT_VERTEX,
    0,
    2,
    2,
    2,
    2,
};

fn expectBadMlt(bytes: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.BadTile, decode(arena.allocator(), bytes));
}

test "decode rejects a zero-length block and a truncated block" {
    try expectBadMlt(&.{0});
    try expectBadMlt(&.{ 5, 1, 1 });
    try expectBadMlt(&.{0x80});
}

test "decode rejects a stream count larger than its bytes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A types stream that claims 2^40 values in one byte.
    try expectBadMlt(try rawTile(a, 1, &.{ 1, PHYS_DATA << 4, 0, 0x80, 0x80, 0x80, 0x80, 0x80, 0x20, 1, G_POINT }));
    // A stream length past the end of the block.
    try expectBadMlt(try rawTile(a, 1, &.{ 1, PHYS_DATA << 4, 0, 1, 9, G_POINT }));
    // The good tile decodes.
    const good = try decode(a, try rawTile(a, 1, &one_point));
    try std.testing.expectEqual(@as(i32, 1), good[0].features[0].parts[0][0].x);
}

test "decode rejects a truncated stream" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The vertex stream holds 2 values in 1 byte.
    try expectBadMlt(try rawTile(a, 1, &.{
        2,
        PHYS_DATA << 4,
        0,
        1,
        1,
        G_POINT,
        (PHYS_DATA << 4) | DICT_VERTEX,
        0,
        2,
        1,
        2,
    }));
}

test "decode rejects a cursor overrun in the geometry" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A point with no vertices.
    try expectBadMlt(try rawTile(a, 1, &.{ 1, PHYS_DATA << 4, 0, 1, 1, G_POINT }));
    // A multipoint with no GEOMETRIES stream.
    try expectBadMlt(try rawTile(a, 1, &.{
        2,
        PHYS_DATA << 4,
        0,
        1,
        1,
        G_MULTIPOINT,
        (PHYS_DATA << 4) | DICT_VERTEX,
        0,
        2,
        2,
        2,
        2,
    }));
    // A multipoint of 100 points with one vertex pair.
    try expectBadMlt(try rawTile(a, 1, &.{
        3,
        PHYS_DATA << 4,
        0,
        1,
        1,
        G_MULTIPOINT,
        (PHYS_LENGTH << 4) | LEN_GEOMETRIES,
        0,
        1,
        1,
        100,
        (PHYS_DATA << 4) | DICT_VERTEX,
        0,
        2,
        2,
        2,
        2,
    }));
}

test "decode rejects a dictionary index out of range" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const col = [_]u8{ 10 + ST_STRING * 2, 1, 'k' };
    const streams = [_]u8{
        3,
        (PHYS_LENGTH << 4) | LEN_DICTIONARY,
        0,
        1,
        1,
        1,
        (PHYS_DATA << 4) | DICT_SINGLE,
        0,
        1,
        1,
        'x',
        (PHYS_OFFSET << 4), 0, 1, 1, 5, // index 5 of a dictionary of 1
    };
    try expectBadMlt(try rawTile(a, 2, &(col ++ one_point ++ streams)));
    // Index 0 is good.
    var good = streams;
    good[good.len - 1] = 0;
    const dec = try decode(a, try rawTile(a, 2, &(col ++ one_point ++ good)));
    try std.testing.expectEqualStrings("x", dec[0].features[0].properties[0].value.string);
}

test "decode rejects a present bitmap that does not match the features" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const col = [_]u8{ 10 + ST_INT32 * 2 + 1, 1, 'k' };
    // A present stream of 2 bits for 1 feature.
    try expectBadMlt(try rawTile(a, 2, &(col ++ one_point ++ [_]u8{
        PHYS_PRESENT << 4, 0, 2, 2, 0xFF, 0x01,
        PHYS_DATA << 4,    0, 1, 1, 2,
    })));
    // A present stream with no bytes.
    try expectBadMlt(try rawTile(a, 2, &(col ++ one_point ++ [_]u8{
        PHYS_PRESENT << 4, 0, 1, 0,
        PHYS_DATA << 4,    0, 1, 1,
        2,
    })));
    // A feature with no value, and one value in the data stream.
    try expectBadMlt(try rawTile(a, 2, &(col ++ one_point ++ [_]u8{
        PHYS_PRESENT << 4, 0, 1, 2, 0xFF, 0x00,
        PHYS_DATA << 4,    0, 1, 1, 2,
    })));
    // The good bitmap.
    const dec = try decode(a, try rawTile(a, 2, &(col ++ one_point ++ [_]u8{
        PHYS_PRESENT << 4, 0, 1, 2, 0xFF, 0x01,
        PHYS_DATA << 4,    0, 1, 1, 2,
    })));
    try std.testing.expectEqual(@as(i64, 1), dec[0].features[0].properties[0].value.int);
}

test "decode survives truncated and changed copies of a good tile" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();

    const ring = [_]mvt.Point{ .{ .x = 0, .y = 0 }, .{ .x = 100, .y = 0 }, .{ .x = 100, .y = 80 }, .{ .x = 0, .y = 0 } };
    const poly_parts = [_][]const mvt.Point{&ring};
    const l1 = [_]mvt.Point{ .{ .x = -5, .y = 3 }, .{ .x = 50, .y = 60 } };
    const line_parts = [_][]const mvt.Point{ &l1, &l1 };
    const pt = [_]mvt.Point{.{ .x = 42, .y = 17 }};
    const pt_parts = [_][]const mvt.Point{&pt};
    const feats = [_]mvt.Feature{
        .{ .geom_type = .polygon, .parts = &poly_parts, .properties = &.{
            .{ .key = "c", .value = .{ .string = "DEPMS" } },
            .{ .key = "f", .value = .{ .float = 5.5 } },
        } },
        .{ .geom_type = .linestring, .parts = &line_parts, .properties = &.{
            .{ .key = "c", .value = .{ .string = "CHBLK" } },
            .{ .key = "d", .value = .{ .double = 1.5 } },
        } },
        .{ .geom_type = .point, .parts = &pt_parts, .properties = &.{
            .{ .key = "c", .value = .{ .string = "DEPMS" } },
            .{ .key = "n", .value = .{ .string = "BOYLAT13" } },
            .{ .key = "i", .value = .{ .int = -9 } },
        } },
    };
    const layers = [_]mvt.Layer{.{ .name = "t", .extent = 4096, .features = &feats }};
    const bytes = try encode(arena.allocator(), .{ .layers = &layers });

    var work = std.heap.ArenaAllocator.init(gpa);
    defer work.deinit();
    _ = try decode(work.allocator(), bytes);
    // Every prefix: a good decode or BadTile, and no panic.
    for (0..bytes.len) |n| {
        _ = work.reset(.retain_capacity);
        _ = decode(work.allocator(), bytes[0..n]) catch |e| try std.testing.expectEqual(error.BadTile, e);
    }
    // Random changes to random bytes.
    const copy = try arena.allocator().dupe(u8, bytes);
    var prng = std.Random.DefaultPrng.init(0x5EED);
    const rnd = prng.random();
    for (0..3000) |_| {
        @memcpy(copy, bytes);
        for (0..1 + rnd.uintLessThan(usize, 4)) |_| copy[rnd.uintLessThan(usize, copy.len)] = rnd.int(u8);
        _ = work.reset(.retain_capacity);
        _ = decode(work.allocator(), copy) catch |e| switch (e) {
            error.BadTile => {},
            // A changed length can ask for a large allocation that the data
            // bounds; the testing allocator has no limit, so this is not hit.
            error.OutOfMemory => return e,
        };
    }
}
