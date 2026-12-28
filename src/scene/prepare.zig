//! Chart geometry shared by source views and archive preparation.
//! All outputs except ranks belong to the chart arena. A baker can discard
//! the ranks as soon as it has cut the shared lines. A live chart needs
//! them again when the settings change.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT

const std = @import("std");
const scene = @import("scene.zig");
const s57 = @import("s57");
const spatial = @import("tiles").spatial;
const AreaSign = @import("coverage").signs.AreaSign;
const Allocator = std.mem.Allocator;

pub const Geometry = struct {
    parts: scene.GeoParts,
    world: scene.GeoWorld,
    bounds: []const ?[4]f64,
    coverage: []const []const []const s57.LonLat,
    ranks: scene.PointRanks,

    /// Assemble the coordinates and project each distinct point once. Use
    /// the same point ranks on either side of a shared edge and for each
    /// of its strokes, including the safety contour.
    pub fn build(arena: Allocator, scratch: Allocator, keep_ranks: Allocator, cell: *s57.Cell) !Geometry {
        var ranks = try scene.buildPointRanks(keep_ranks, scratch, cell);
        errdefer ranks.deinit(keep_ranks);
        return withRanks(arena, scratch, cell, ranks);
    }

    /// Reuse the same projections and ranks after restoring a checked
    /// cell. The caller owns the ranks, including on error.
    pub fn withRanks(arena: Allocator, scratch: Allocator, cell: *s57.Cell, ranks: scene.PointRanks) !Geometry {
        const parts = try scene.buildGeoCache(arena, scratch, cell);
        const world = try scene.buildGeoWorld(arena, parts, &ranks);
        const bounds = try scene.buildFeatBBox(arena, scratch, cell, parts);
        const coverage = try cell.readCoverage(arena);
        const lines = try scene.buildDrawnBoundary(arena, scratch, cell, &ranks);
        const runs = try scene.buildSafetyRuns(arena, cell, &ranks);
        cell.low_accuracy = try scene.buildLowAccuracy(arena, cell);
        cell.drawn_boundary = lines;
        cell.safety_runs = runs;
        return .{
            .parts = parts,
            .world = world,
            .bounds = bounds,
            .coverage = coverage,
            .ranks = ranks,
        };
    }
};

/// Geometry for a live chart with a single owner. Coverage, safety edges
/// and the bounds of every feature are available before the first view.
/// Only the drawing arrays wait until the feature reaches a tile, and
/// they survive a pan, a change of settings and a pick.
///
/// The slots are allocated in the chart's arena. The scene and the cell
/// borrow read-only slices of those slots. Keep the arena and the point
/// ranks alive until the last use, and call deinit to free scratch.
pub const LazyGeometry = struct {
    arena: Allocator,
    tmp: std.heap.ArenaAllocator,
    index: spatial.Index,
    extent: ?spatial.Box,
    has_lights: bool,
    ranks: scene.PointRanks,
    parts: []?[][]s57.LonLat,
    world: []?[]s57.WorldPart,
    lines: []?s57.DrawnBoundary,
    runs: [][]const s57.safety.Run,
    bounds: []const ?[4]f64,
    coverage: []const []const []const s57.LonLat,
    signs: []Sign,
    ground: []?[]const []const s57.LonLat,

    /// What is known about the sign of a feature, for a view that cuts the feature.
    const Sign = union(enum) { unknown, none, place: AreaSign };

    pub fn init(a: Allocator, scratch: Allocator, cell: *s57.Cell, ranks: scene.PointRanks) !LazyGeometry {
        const n = cell.features.len;
        const parts = try a.alloc(?[][]s57.LonLat, n);
        const world = try a.alloc(?[]s57.WorldPart, n);
        const lines = try a.alloc(?s57.DrawnBoundary, n);
        const runs = try a.alloc([]const s57.safety.Run, n);
        @memset(parts, null);
        @memset(world, null);
        @memset(lines, null);
        @memset(runs, &.{});
        const bounds = try scene.buildEdgeBounds(a, scratch, cell);
        const extent = spatial.Index.extentOf(bounds);
        var index = try spatial.Index.init(a, n, extent);
        var lights = false;
        for (bounds, cell.features, 0..) |b, f, i| {
            index.add(i, b, f.objl == 75);
            if (f.objl == 75) lights = true;
        }
        index.finish();
        const coverage = try cell.readCoverage(a);
        cell.covered = coverage;
        const anchors = try a.alloc(?s57.LonLat, n);
        @memset(anchors, null);
        cell.anchors = anchors;
        const fits = try a.alloc(s57.SignFit, n);
        @memset(fits, .{});
        cell.sign_fits = fits;
        const ground = try a.alloc(?[]const []const s57.LonLat, n);
        @memset(ground, null);
        cell.sign_ground = ground;
        const signs = try a.alloc(Sign, n);
        @memset(signs, .unknown);
        cell.low_accuracy = try scene.buildLowAccuracy(a, cell);
        cell.drawn_boundary = lines;
        cell.safety_runs = runs;
        return .{
            .arena = a,
            .tmp = .init(scratch),
            .index = index,
            .extent = if (extent[0] <= extent[2]) extent else null,
            .has_lights = lights,
            .ranks = ranks,
            .parts = parts,
            .world = world,
            .lines = lines,
            .runs = runs,
            .bounds = bounds,
            .coverage = coverage,
            .signs = signs,
            .ground = ground,
        };
    }

    pub fn deinit(g: *LazyGeometry) void {
        g.tmp.deinit();
    }

    /// Publish the result only after all arrays for this feature exist.
    /// An empty slice is a completed feature. A null slot may be retried.
    pub fn ensure(g: *LazyGeometry, cell: *const s57.Cell, fi: usize) !void {
        if (g.world[fi] != null) return;
        const f = cell.features[fi];
        if (f.prim != 2 and f.prim != 3) return;
        defer _ = g.tmp.reset(.retain_capacity);
        const a = g.arena;
        const tmp = g.tmp.allocator();
        const parts = try scene.copyParts(a, try cell.geometryParts(tmp, f));
        const world = try scene.projectParts(a, parts, &g.ranks);
        const boundary = try scene.drawnBoundary(a, tmp, cell, f, &g.ranks);
        const runs = try scene.safetyRunsFor(a, cell, fi, &g.ranks);
        g.parts[fi] = parts;
        g.lines[fi] = boundary;
        g.runs[fi] = runs;
        g.world[fi] = world;
    }

    /// The entry of the area in Cell.sign_ground. An area can have two signs beside its
    /// middle, and Cell.sign_fits holds the answer for one.
    pub fn ensureGround(g: *LazyGeometry, cell: *const s57.Cell, fi: usize) !void {
        if (g.ground[fi] != null) return;
        defer _ = g.tmp.reset(.retain_capacity);
        g.ground[fi] = try scene.groundOf(g.arena, g.tmp.allocator(), cell, g.parts, g.coverage, fi);
    }

    /// The sign of a feature as `scene.signOf` gives it. The outline of a large area
    /// has many points, so the first view that asks for it does the work for all.
    pub fn signOf(g: *LazyGeometry, cell: *const s57.Cell, fi: usize, stream: []const u8) !?AreaSign {
        if (g.signs[fi] == .none or !scene.hasSign(cell.features[fi], stream)) return null;
        if (g.signs[fi] == .unknown) {
            try g.ensure(cell, fi);
            defer _ = g.tmp.reset(.retain_capacity);
            g.signs[fi] = if (try scene.signPlace(g.arena, g.tmp.allocator(), cell, g.parts, fi)) |s| .{ .place = s } else .none;
        }
        return switch (g.signs[fi]) {
            .place => |s| s,
            else => null,
        };
    }
};
