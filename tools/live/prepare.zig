//! Time preparation of a source cell. The cold measurement stops when
//! the bytes are in memory. Persistence and reopening have their own clocks.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const api = @import("tile57");
const cache = api.SourceCache;
const Str = []const u8;
const clock = std.Io.Clock.awake;

fn elapsed(start: std.Io.Timestamp, end: std.Io.Timestamp) f64 {
    return @as(f64, @floatFromInt(start.durationTo(end).toNanoseconds())) / 1e6;
}

fn equal(a: anytype, b: @TypeOf(a)) bool {
    return switch (@typeInfo(@TypeOf(a))) {
        .pointer => |p| blk: {
            if (p.size != .slice) @compileError("expected slice");
            if (a.len != b.len) return false;
            if (comptime std.meta.hasUniqueRepresentation(p.child)) break :blk std.mem.eql(u8, std.mem.sliceAsBytes(a), std.mem.sliceAsBytes(b));
            for (a, b) |x, y| if (!equal(x, y)) return false;
            break :blk true;
        },
        .@"struct" => blk: {
            inline for (comptime std.meta.fieldNames(@TypeOf(a))) |n| if (!equal(@field(a, n), @field(b, n))) return false;
            break :blk true;
        },
        .array => blk: {
            for (a, b) |x, y| if (!equal(x, y)) return false;
            break :blk true;
        },
        .optional => if (a) |v| b != null and equal(v, b.?) else b == null,
        .float => std.mem.eql(u8, std.mem.asBytes(&a), std.mem.asBytes(&b)),
        else => a == b,
    };
}

fn trial(io: std.Io, path: Str, expected: u32, dst: ?Str, geometry: bool, view: ?api.scene.ViewTiles) !void {
    const gpa = std.heap.c_allocator;
    const dir = std.Io.Dir.cwd();
    const start = clock.now(io);
    var mapped = try api.source.readMapped(io, gpa, dir, path, null);
    defer mapped.deinit(io, gpa);
    const files = mapped.files;
    const read = clock.now(io);
    const id = try cache.revision(files);
    const identified = clock.now(io);
    var open = try api.source.open(gpa, files);
    defer open.cell.deinit();
    if (open.report.standard != .s57 or !open.report.complete() or open.report.cancelled or open.report.update != expected) return error.WrongSource;
    const cell = &open.cell;
    cell.unfold(api.scene.bake_enc.NEAR_MERIDIAN);
    const parsed = clock.now(io);
    var ranks = try api.scene.buildPointRanks(gpa, gpa, cell);
    defer ranks.deinit(gpa);
    const projected = clock.now(io);
    const data = try cache.encode(gpa, id, cell, open.report, &ranks);
    defer gpa.free(data);
    const encoded = clock.now(io);
    if (dst) |name| {
        const file = try dir.createFile(io, name, .{ .exclusive = true });
        defer file.close(io);
        try file.writeStreamingAll(io, data);
    }
    const written = clock.now(io);
    const bytes = if (dst) |name| try dir.readFileAlloc(io, name, gpa, .limited(std.math.add(usize, data.len, 1) catch return error.CacheTooLarge)) else data;
    defer if (dst != null) gpa.free(bytes);
    const reloaded = clock.now(io);
    var restored = try cache.decode(gpa, id, bytes);
    defer restored.deinit(gpa);
    const reopened = clock.now(io);

    // A matching checksum alone cannot show that the writer stored each
    // field. Check against the separately decoded source before reporting.
    const other = &restored.loaded.cell;
    if (!equal(open.report, restored.loaded.report) or !equal(cell.dsid, other.dsid) or
        !equal(cell.params, other.params) or !equal(cell.vectors, other.vectors) or
        !equal(cell.features, other.features) or !equal(cell.span, other.span) or
        !equal(ranks.points[0..ranks.n], restored.ranks.points[0..restored.ranks.n]) or !equal(ranks.levels[0..ranks.n], restored.ranks.levels[0..restored.ranks.n])) return error.CacheChangedSource;
    var edges = cell.safety_edges.iterator();
    if (cell.safety_edges.count() != other.safety_edges.count()) return error.ChangedSafetyEdges;
    while (edges.next()) |entry| if (!equal(entry.value_ptr.*, other.safety_edges.get(entry.key_ptr.*) orelse return error.LostSafetyEdge)) return error.ChangedSafetyEdges;
    var expansion: ?f64 = null;
    var indexing: ?f64 = null;
    var first: ?f64 = null;
    var repeat: ?f64 = null;
    var selected: ?usize = null;
    if (geometry) {
        // Compare every coordinate and cut from the independently assembled cells.
        // These caches are built by the view, after restoring the source data.
        var geo = std.heap.ArenaAllocator.init(gpa);
        defer geo.deinit();
        const ga = geo.allocator();
        const t = clock.now(io);
        var rhs = try api.scene.LazyGeometry.init(ga, gpa, other, restored.ranks);
        defer rhs.deinit();
        const indexed = clock.now(io);
        indexing = elapsed(t, indexed);
        if (view) |v| {
            try api.scene.prepareGeometry(&rhs, other, v);
            const ready = clock.now(io);
            try api.scene.prepareGeometry(&rhs, other, v);
            const again = clock.now(io);
            first = elapsed(indexed, ready);
            repeat = elapsed(ready, again);
            var count: usize = 0;
            for (rhs.world) |w| count += @intFromBool(w != null);
            selected = count;
        }
        // Walk the rest in reverse. Check that lazy assembly, including
        // revisiting a slot, gives exactly the eager archive geometry.
        const walking = clock.now(io);
        for (0..other.features.len) |i| try rhs.ensure(other, other.features.len - 1 - i);
        expansion = elapsed(walking, clock.now(io)) + (first orelse 0);
        const lhs = try api.scene.Geometry.withRanks(ga, gpa, cell, ranks);
        if (!equal(lhs.parts, rhs.parts) or !equal(lhs.world, rhs.world) or !equal(lhs.bounds, rhs.bounds) or !equal(lhs.coverage, rhs.coverage) or !equal(cell.safety_runs, other.safety_runs) or
            !equal(cell.drawn_boundary, other.drawn_boundary) or !equal(cell.low_accuracy, other.low_accuracy))
            return error.CacheChangedGeometry;
    }
    var size = files.base.len;
    for (files.updates) |u| size += u.bytes.?.len;
    const result = try std.json.Stringify.valueAlloc(gpa, .{
        .name = cell.dsid.dsnm,
        .edition = cell.dsid.edtn,
        .update = open.report.update,
        .applied = open.report.applied,
        .records = cell.features.len,
        .vectors = cell.vectors.len,
        .ranked = ranks.n,
        .safety_edges = cell.safety_edges.count(),
        .source_bytes = size,
        .cache_bytes = data.len,
        .verified = true,
        .view_paths = selected,
        .ms = .{
            .read = elapsed(start, read),
            .identify = elapsed(read, identified),
            .parse = elapsed(identified, parsed),
            .rank = elapsed(parsed, projected),
            .encode = elapsed(projected, encoded),
            .prepare = elapsed(start, encoded),
            .geometry_index = indexing,
            .view_geometry = first,
            .repeat_geometry = repeat,
            .expand_geometry = expansion,
            .write = if (dst != null) elapsed(encoded, written) else null,
            .read_cache = if (dst != null) elapsed(written, reloaded) else null,
            .restore = elapsed(reloaded, reopened),
            .verified_open = elapsed(start, identified) + elapsed(written, reopened),
        },
    }, .{});
    defer gpa.free(result);
    try std.Io.File.stdout().writeStreamingAll(io, result);
    try std.Io.File.stdout().writeStreamingAll(io, "\n");
}
pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 4 or (args.len > 6 and args.len != 11)) {
        std.debug.print("usage: prepare-cell chart.000 expected-update output|- [trials [--geometry [lon lat zoom width height]]]\n", .{});
        return error.ExpectedChart;
    }
    const update = try std.fmt.parseInt(u32, args[2], 10);
    const output = if (std.mem.eql(u8, args[3], "-")) null else args[3];
    const geo = args.len >= 6 and std.mem.eql(u8, args[5], "--geometry");
    if (args.len >= 6 and !geo) return error.ExpectedOption;
    const view: ?api.scene.ViewTiles = if (args.len == 11) blk: {
        const lon = try std.fmt.parseFloat(f64, args[6]);
        const lat = try std.fmt.parseFloat(f64, args[7]);
        const zoom = try std.fmt.parseFloat(f64, args[8]);
        const w = try std.fmt.parseInt(u32, args[9], 10);
        const h = try std.fmt.parseInt(u32, args[10], 10);
        try api.tile.checkView(lon, lat, zoom, w, h);
        break :blk api.scene.ViewTiles.init(lon, lat, zoom, w, h, @floatCast(api.tile.viewTilePx(zoom)));
    } else null;
    const runs = if (args.len >= 5) try std.fmt.parseInt(u32, args[4], 10) else 1;
    if (runs == 0 or (runs != 1 and output != null)) return error.ExpectedSingleOutput;
    for (0..runs) |_| try trial(init.io, args[1], update, output, geo, view);
}
