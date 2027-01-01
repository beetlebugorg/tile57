//! Portable cache of one checked S-57 edition and its updates. A cache is
//! disposable. Always check the complete source chain before using it.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
const std = @import("std");
const s57 = @import("s57");
const source = @import("s101").source;
const scene = @import("scene");
const frame = @import("frame.zig");
const build = @import("buildinfo");
const Allocator = std.mem.Allocator;
const Str = []const u8;
const Hash = std.crypto.hash.sha2.Sha256;
pub const Status = enum { disabled, miss, hit, stale, invalid };
pub const Revision = [Hash.digest_length]u8;

// Bump the version when the record layout, update handling, longitude
// convention, projection or ranking changes. Rules are evaluated on open.
const magic = "T57CELL\x02";
const prefix = magic.len + @sizeOf(Revision);
const header = prefix + Hash.digest_length;

fn field(h: *Hash, bytes: Str) void {
    var n: [8]u8 = undefined;
    std.mem.writeInt(u64, &n, bytes.len, .little);
    h.update(&n);
    h.update(bytes);
}

/// Include boundaries and update order. Equal edition numbers or equal
/// lengths cannot establish that two copies of an update are the same.
pub fn revision(files: source.Files) !Revision {
    if (!files.looked) return error.IncompleteUpdates;
    var h = Hash.init(.{});
    h.update(magic);
    // Another build can read the same files in another way.
    field(&h, build.version);
    field(&h, build.commit);
    field(&h, files.name);
    field(&h, files.base);
    for (files.updates) |u| {
        const data = u.bytes orelse return error.IncompleteUpdates;
        var number: [4]u8 = undefined;
        std.mem.writeInt(u32, &number, u.number, .little);
        h.update(&number);
        field(&h, u.name);
        field(&h, data);
    }
    return h.finalResult();
}

const Sizer = struct {
    pub const measuring = true;
    size: u64 = header,
    pub fn skip(w: *Sizer, n: u64) !void {
        if (n > std.math.maxInt(u32) - w.size) return error.CacheTooLarge;
        w.size += n;
    }
    pub fn put(w: *Sizer, comptime T: type, _: T) !void {
        try w.skip(@sizeOf(T));
    }
    pub fn count(w: *Sizer, n: usize) !void {
        if (n > std.math.maxInt(u32)) return error.CacheTooLarge;
        try w.skip(4);
    }
    pub fn bytes(w: *Sizer, s: Str) !void {
        try w.skip(s.len);
    }
    fn text(w: *Sizer, s: Str) !void {
        try w.count(s.len);
        try w.bytes(s);
    }
};

const Writer = struct {
    pub const measuring = false;
    rest: []u8,
    pub inline fn put(w: *Writer, comptime T: type, v: T) !void {
        std.mem.writeInt(T, w.rest[0..@sizeOf(T)], v, .little);
        w.rest = w.rest[@sizeOf(T)..];
    }
    pub inline fn count(w: *Writer, n: usize) !void {
        try w.put(u32, @intCast(n));
    }
    pub fn bytes(w: *Writer, s: Str) !void {
        @memcpy(w.rest[0..s.len], s);
        w.rest = w.rest[s.len..];
    }
    fn text(w: *Writer, s: Str) !void {
        try w.count(s.len);
        try w.bytes(s);
    }
};

const Reader = struct {
    rest: Str,
    a: Allocator,
    pub fn take(rd: *Reader, n: usize) !Str {
        if (n > rd.rest.len) return error.InvalidCache;
        const head = rd.rest[0..n];
        rd.rest = rd.rest[n..];
        return head;
    }
    pub inline fn get(rd: *Reader, comptime T: type) !T {
        if (rd.rest.len < @sizeOf(T)) return error.InvalidCache;
        const n = std.mem.readInt(T, rd.rest[0..@sizeOf(T)], .little);
        rd.rest = rd.rest[@sizeOf(T)..];
        return n;
    }
    pub fn count(rd: *Reader, minimum: usize) !usize {
        const n = try rd.get(u32);
        if (n > rd.rest.len / minimum) return error.InvalidCache;
        return n;
    }
    fn text(rd: *Reader) !Str {
        return rd.a.dupe(u8, try rd.take(try rd.get(u32)));
    }
    fn array(rd: *Reader, comptime T: type, min: usize) ![]T {
        const n = try rd.count(min);
        return rd.a.alloc(T, n);
    }
};

fn writeVectors(w: anytype, vectors: []const s57.VectorRecord) !void {
    try w.count(vectors.len);
    for (vectors) |v| {
        if (@TypeOf(w.*).measuring) {
            try w.skip(29 + 8 * @as(u64, v.points.len) + 16 * @as(u64, v.soundings.len) + 5 * @as(u64, v.vptrs.len));
            continue;
        }
        try w.put(u8, v.rcnm);
        try w.put(u32, v.rcid);
        try w.put(u32, v.begin_node);
        try w.put(u32, v.end_node);
        try w.put(i32, v.quapos);
        try w.count(v.points.len);
        if (comptime bulk_points) {
            try w.bytes(std.mem.sliceAsBytes(v.points));
        } else {
            for (v.points) |p| {
                try w.put(i32, p.lon_e7);
                try w.put(i32, p.lat_e7);
            }
        }
        try w.count(v.soundings.len);
        for (v.soundings) |p| {
            try w.put(i32, p.lon_e7);
            try w.put(i32, p.lat_e7);
            try w.put(u64, @bitCast(p.depth));
        }
        try w.count(v.vptrs.len);
        for (v.vptrs) |ptr| {
            try w.put(u32, ptr.rcid);
            try w.put(u8, ptr.topi);
        }
    }
}

const bulk_points = @import("builtin").cpu.arch.endian() == .little and @sizeOf(s57.LonLat) == 8 and @offsetOf(s57.LonLat, "lon_e7") == 0 and @offsetOf(s57.LonLat, "lat_e7") == 4;

fn readVectors(rd: *Reader) ![]s57.VectorRecord {
    const vectors = try rd.array(s57.VectorRecord, 29);
    for (vectors) |*v| {
        v.* = .{ .rcnm = try rd.get(u8), .rcid = try rd.get(u32), .begin_node = try rd.get(u32), .end_node = try rd.get(u32), .quapos = try rd.get(i32), .points = &.{}, .soundings = &.{} };
        v.points = try rd.array(s57.LonLat, 8);
        if (comptime bulk_points) {
            @memcpy(std.mem.sliceAsBytes(v.points), try rd.take(v.points.len * 8));
        } else {
            for (v.points) |*p| p.* = .{ .lon_e7 = try rd.get(i32), .lat_e7 = try rd.get(i32) };
        }
        v.soundings = try rd.array(s57.Sounding, 16);
        for (v.soundings) |*p| {
            p.* = .{ .lon_e7 = try rd.get(i32), .lat_e7 = try rd.get(i32), .depth = @bitCast(try rd.get(u64)) };
            if (!std.math.isFinite(p.depth)) return error.InvalidCache;
        }
        const pointers = try rd.array(s57.VPtr, 5);
        for (pointers) |*ptr| ptr.* = .{ .rcid = try rd.get(u32), .topi = try rd.get(u8) };
        v.vptrs = pointers;
    }
    return vectors;
}

fn writeFeatures(w: anytype, features: []const s57.Feature) !void {
    try w.count(features.len);
    for (features) |f| {
        try w.put(u8, f.rcnm);
        try w.put(u32, f.rcid);
        try w.put(u8, f.prim);
        try w.put(u16, f.objl);
        try w.put(u64, f.foid);
        try w.count(f.refs.len);
        for (f.refs) |p| {
            try w.put(u8, p.name.rcnm);
            try w.put(u32, p.name.rcid);
            try w.put(u8, p.ornt);
            try w.put(u8, p.usag);
            try w.put(u8, p.mask);
        }
        // What the chart states. `decode` gives the depths their full foot again.
        const attrs = f.stated orelse f.attrs;
        try w.count(attrs.len);
        for (attrs) |p| {
            try w.put(u16, p.code);
            try w.text(p.value);
        }
        try w.count(f.unknown.len);
        for (f.unknown) |u| try w.put(u16, u);
        try w.count(f.frefs.len);
        for (f.frefs) |p| {
            try w.put(u64, p.lnam);
            try w.put(u8, p.rind);
            try w.text(p.comt);
        }
    }
}

fn readFeatures(rd: *Reader) ![]s57.Feature {
    const features = try rd.array(s57.Feature, 32);
    for (features) |*f| {
        f.* = .{ .rcnm = try rd.get(u8), .rcid = try rd.get(u32), .prim = try rd.get(u8), .objl = try rd.get(u16), .foid = try rd.get(u64) };
        const refs = try rd.array(s57.SpatialRef, 8);
        for (refs) |*p| p.* = .{ .name = .{ .rcnm = try rd.get(u8), .rcid = try rd.get(u32) }, .ornt = try rd.get(u8), .usag = try rd.get(u8), .mask = try rd.get(u8) };
        const attrs = try rd.array(s57.Attr, 6);
        for (attrs) |*p| p.* = .{ .code = try rd.get(u16), .value = try rd.text() };
        const missing = try rd.array(u16, 2);
        for (missing) |*u| u.* = try rd.get(u16);
        const links = try rd.array(s57.FeatureRef, 13);
        for (links) |*p| p.* = .{ .lnam = try rd.get(u64), .rind = try rd.get(u8), .comt = try rd.text() };
        f.refs = refs;
        f.attrs = attrs;
        f.unknown = missing;
        f.frefs = links;
    }
    return features;
}

fn writeBody(w: anytype, cell: *const s57.Cell, report: source.Report, ranks: *const scene.PointRanks) !void {
    try w.put(i64, cell.params.comf);
    try w.put(i64, cell.params.somf);
    try w.put(i32, cell.params.cscl);
    try w.text(cell.dsid.dsnm);
    try w.text(cell.dsid.edtn);
    try w.text(cell.dsid.updn);
    try w.text(cell.dsid.isdt);
    try w.put(u16, cell.dsid.agen);
    try w.put(u8, cell.dsid.prof);
    try w.put(u32, report.applied);
    try w.put(u32, report.update);
    try w.count(report.unused.len);
    for (report.unused) |u| {
        if (u.reason != .in_base) return error.IncompleteUpdates;
        try w.text(u.file);
        try w.put(u32, u.number);
    }
    try writeVectors(w, cell.vectors);
    try writeFeatures(w, cell.features);
    try ranks.writeCache(w);
}

pub fn encode(a: Allocator, id: Revision, cell: *const s57.Cell, report: source.Report, ranks: *const scene.PointRanks) ![]u8 {
    try frame.requireCurrent(report);
    if (cell.native or report.standard != .s57) return error.Unsupported;
    if (cell.cancelled or cell.missing_records != 0 or report.applied != cell.updates_applied) return error.IncompleteUpdates;
    var size = Sizer{};
    try writeBody(&size, cell, report, ranks);
    const buf = try a.alloc(u8, @intCast(size.size));
    errdefer a.free(buf);
    @memcpy(buf[0..magic.len], magic);
    @memcpy(buf[magic.len..prefix], &id);
    var w = Writer{ .rest = buf[header..] };
    try writeBody(&w, cell, report, ranks);
    std.debug.assert(w.rest.len == 0);
    var h = Hash.init(.{});
    h.update(buf[0..prefix]);
    h.update(buf[header..]);
    h.final(buf[prefix..header]);
    return buf;
}

pub const Decoded = struct {
    loaded: source.Opened,
    ranks: scene.PointRanks,

    pub fn deinit(self: *Decoded, a: Allocator) void {
        self.ranks.deinit(a);
        self.loaded.cell.deinit();
    }
};

/// The digest detects an incomplete write or accidental change. Only use
/// a private cache from this installation. It does not authenticate a chart.
pub fn decode(a: Allocator, id: Revision, data: Str) !Decoded {
    if (data.len < header or !std.mem.eql(u8, data[0..magic.len], magic)) return error.InvalidCache;
    if (!std.mem.eql(u8, data[magic.len..prefix], &id)) return error.StaleCache;
    var h = Hash.init(.{});
    h.update(data[0..prefix]);
    h.update(data[header..]);
    if (!std.mem.eql(u8, data[prefix..header], &h.finalResult())) return error.InvalidCache;
    var arena = std.heap.ArenaAllocator.init(a);
    errdefer arena.deinit();
    var rd = Reader{ .rest = data[header..], .a = arena.allocator() };
    const params = s57.DatasetParams{ .comf = try rd.get(i64), .somf = try rd.get(i64), .cscl = try rd.get(i32) };
    const dsid = s57.Dsid{ .dsnm = try rd.text(), .edtn = try rd.text(), .updn = try rd.text(), .isdt = try rd.text(), .agen = try rd.get(u16), .prof = try rd.get(u8) };
    var report = source.Report{ .looked = true, .applied = try rd.get(u32), .update = try rd.get(u32) };
    const unused = try rd.array(source.Unused, 8);
    for (unused) |*u| u.* = .{ .file = try rd.text(), .number = try rd.get(u32), .reason = .in_base };
    report.unused = unused;
    const vec = try readVectors(&rd);
    const feat = try readFeatures(&rd);
    var ranks = try scene.PointRanks.readCache(a, &rd);
    errdefer ranks.deinit(a);
    if (rd.rest.len != 0) return error.InvalidCache;
    var cell = try s57.assemble(a, &arena, .{ .params = params, .dsid = dsid, .applied = report.applied, .vectors = vec, .features = feat });
    s57.charted_feet.restore(&cell) catch |e| {
        cell.deinit();
        arena = .init(a); // the cell had it
        return e;
    };
    @import("s101").in_dispute.cut(&cell) catch |e| {
        cell.deinit();
        arena = .init(a);
        return e;
    };
    cell.measure();
    return .{ .loaded = .{ .cell = cell, .report = report }, .ranks = ranks };
}
