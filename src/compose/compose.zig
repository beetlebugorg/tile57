//! compose — the runtime tile compositor. Given N per-cell PMTiles archives plus
//! an ownership partition, it serves any (z, x, y) tile ON DEMAND by clipping each
//! owning cell's tile to the face it owns and stitching the result. Separate from
//! baking: it reads already-baked archives and never parses S-57 or runs
//! portrayal, so it depends only on the tile/geometry/coverage leaves.
//!
//!   ComposeSource           — resident compositor over mmap'd archives + a partition
//!   composeTile             — compose one tile (the stateless core ComposeSource uses)
//!   openComposeSourceFiles  — open archives from disk, load or build the partition
//!   openComposeSourceCharts — same, borrowing already-open charts' readers + coverage
//!   clip                    — the per-face clip-to-owned-geometry core (submodule)
//!   raster                  — the same partition over PICTURE tiles (submodule)
//!
//! ONE COMPOSITOR HOLDS ONE KIND. Vector charts clip geometry at a seam; raster
//! charts stack pixels at one. Above the partition the two paths share nothing,
//! and a host wanting both opens two compositors — which is what the mariner
//! wants anyway: two layers, not one blended chart.

const std = @import("std");
const heap = @import("heap");
const builtin = @import("builtin");
const pmtiles = @import("tiles").pmtiles;
const mvt = @import("tiles").mvt;
const mlt = @import("tiles").mlt;
const gzip = @import("tiles").gzip;
const tile = @import("tiles").tile;
pub const band = @import("tiles").band;
const filemap = @import("tiles").filemap;
const geometry = @import("geometry");
const coverage = @import("coverage");
const s57 = @import("s57");

/// The per-face clip-to-owned-geometry core: project an owned face to tile space
/// and clip each feature to it. Pure over tiles + geometry.
pub const clip = @import("clip.zig");

/// The line where two charts of a different purpose meet. Pure over tiles + geometry.
pub const boundary = @import("boundary.zig");

/// The picture-tile seam: the same ownership partition, resolved by stacking
/// tiles instead of clipping features. Pure over tiles + geometry.
pub const raster = @import("raster.zig");

/// A sign in each part of an area that is seen.
pub const movesigns = @import("movesigns.zig");
pub const viewsigns = @import("viewsigns.zig");
pub const asked = @import("asked.zig");

pub const LoadedCov = struct {
    name: []const u8, // DSNM stem
    date: []const u8, // DSID issue/update date (YYYYMMDD)
    cscl: i32, // compilation scale (1:N)
    coverage: []const []const []const s57.LonLat, // M_COVR(CATCOV=1) rings
    bounds: [4]f64, // [w,s,e,n] over the coverage
    light_reach: ?coverage.LightReach = null, // sector-figure reach ("light_reach" metadata)
};

pub fn toPlaneCells(a: std.mem.Allocator, loaded: []const LoadedCov) ![]geometry.plane.Cell {
    const n = loaded.len;
    const rank = try a.alloc(usize, n);
    for (rank, 0..) |*v, i| v.* = i;
    std.mem.sort(usize, rank, loaded, struct {
        fn lt(ls: []const LoadedCov, x: usize, y: usize) bool {
            return geometry.partition.ordersBeforeKeys(ls[x].date, ls[x].name, ls[y].date, ls[y].name);
        }
    }.lt);
    const order = try a.alloc(u64, n);
    for (rank, 0..) |ci, r| order[ci] = r;

    const cells = try a.alloc(geometry.plane.Cell, n);
    for (loaded, 0..) |lc, i| {
        var out = std.ArrayList(geometry.plane.Poly).empty;
        for (lc.coverage) |feat| {
            const rings = try a.alloc([]geometry.plane.Pt, feat.len);
            for (feat, 0..) |ring, ri| {
                const pts = try a.alloc(geometry.plane.Pt, ring.len);
                for (ring, 0..) |p, pi| pts[pi] = .{ .x = p.lon_e7, .y = p.lat_e7 };
                // UNWRAP: an antimeridian-crossing ring jumps ±360° between
                // neighbours; make longitudes continuous so the polygon is a
                // polygon, not a world-spanning accident.
                if (pts.len > 1) {
                    // A hole starts on the side of the exterior ring.
                    var prev = if (ri == 0) pts[0].x else rings[0][0].x;
                    for (pts) |*q| {
                        var x = q.x;
                        while (x - prev > 1_800_000_000) x -= 3_600_000_000;
                        while (prev - x > 1_800_000_000) x += 3_600_000_000;
                        q.x = x;
                        prev = x;
                    }
                }
                rings[ri] = pts;
            }
            // SPLIT at ±180°: a flat plane has no wraparound, so a cell whose
            // (unwrapped) coverage leaves [-180,180] is cut into per-world-copy
            // parts, each shifted back into range. Without this the flat
            // even-odd face of a Pacific antimeridian cell OWNS bands of ground
            // across the whole world — stripes of stolen, unserveable tiles.
            var min_x: i64 = std.math.maxInt(i64);
            var max_x: i64 = std.math.minInt(i64);
            for (rings) |ring| for (ring) |p| {
                min_x = @min(min_x, p.x);
                max_x = @max(max_x, p.x);
            };
            const HALF: i64 = 1_800_000_000;
            const FULL: i64 = 3_600_000_000;
            if (min_x >= -HALF and max_x <= HALF) {
                try out.append(a, rings);
            } else {
                var win: i64 = -1;
                while (win <= 1) : (win += 1) {
                    const w0 = -HALF + win * FULL;
                    const w1 = HALF + win * FULL;
                    if (max_x <= w0 or min_x >= w1) continue;
                    const rect = [_]geometry.plane.Pt{
                        .{ .x = w0, .y = -900_000_000 }, .{ .x = w1, .y = -900_000_000 },
                        .{ .x = w1, .y = 900_000_000 },  .{ .x = w0, .y = 900_000_000 },
                        .{ .x = w0, .y = -900_000_000 },
                    };
                    const rect_rings = [_][]const geometry.plane.Pt{&rect};
                    const part = try geometry.boolean.computeOr(a, rings, &rect_rings, .intersect, try geometry.plane.rectClipRings(a, rings, .{ .min_x = w0, .min_y = -900_000_000, .max_x = w1, .max_y = 900_000_000 }));
                    if (part.len == 0) continue;
                    for (part) |ring| for (ring) |*p| {
                        p.x -= win * FULL;
                    };
                    try out.append(a, part);
                }
            }
        }
        cells[i] = .{
            .name = lc.name,
            .cscl = lc.cscl,
            .band_floor = band.firstStep(lc.cscl),
            .last = band.lastStep(lc.cscl),
            .order = order[i],
            .cov1 = try out.toOwnedSlice(a),
            .purpose = @backingInt(boundary.Purpose.ofName(lc.name)),
            .light_bbox = if (lc.light_reach) |lr| lr.bbox else null,
            .light_range_m = if (lc.light_reach) |lr| lr.range_m else 0,
        };
    }
    return cells;
}

/// Even-odd ray cast: is (px,py) inside the coverage `polys` (a bag of polygons,
/// each outer ring + holes)? Crossing every ring with one XOR accumulator means a
/// point inside a hole reads as outside, exactly as CATCOV=1 minus its holes.
fn pointInCoverage(px: i64, py: i64, polys: []const geometry.plane.Poly) bool {
    var inside = false;
    for (polys) |poly| {
        for (poly) |ring| {
            if (ring.len < 3) continue;
            var j = ring.len - 1;
            for (ring, 0..) |p, i| {
                const q = ring[j];
                if ((p.y > py) != (q.y > py)) {
                    const dy: f64 = @floatFromInt(q.y - p.y);
                    const t: f64 = @as(f64, @floatFromInt(py - p.y)) / dy;
                    const xint = @as(f64, @floatFromInt(p.x)) + t * @as(f64, @floatFromInt(q.x - p.x));
                    if (@as(f64, @floatFromInt(px)) < xint) inside = !inside;
                }
                j = i;
            }
        }
    }
    return inside;
}

/// Bounding box [w,s,e,n] of the rings `pointInCoverage` would actually cross.
/// Empty (no ring of 3+ points) yields an inverted box, which rejects every
/// point — matching the ray cast's `false` for the same input.
fn coverageBBox(polys: []const geometry.plane.Poly) [4]i64 {
    var b = [4]i64{ std.math.maxInt(i64), std.math.maxInt(i64), std.math.minInt(i64), std.math.minInt(i64) };
    for (polys) |poly| for (poly) |ring| {
        if (ring.len < 3) continue; // skipped by the ray cast; keep the box tight
        for (ring) |p| {
            b[0] = @min(b[0], p.x);
            b[1] = @min(b[1], p.y);
            b[2] = @max(b[2], p.x);
            b[3] = @max(b[3], p.y);
        }
    };
    return b;
}

fn reachDesc(reach: []const u8, l: u32, r: u32) bool {
    return reach[l] > reach[r];
}

/// `maxZoomAt`'s lookup index over `cells`, allocated in `a`. `reach` is the deepest zoom
/// that each of them can serve.
const MaxZoomIndex = struct { order: []const u32, bbox: []const [4]i64 };
fn buildMaxZoomIndex(a: std.mem.Allocator, cells: []const geometry.plane.Cell, reach: []const u8) !MaxZoomIndex {
    const order = try a.alloc(u32, cells.len);
    const bbs = try a.alloc([4]i64, cells.len);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    for (bbs, cells) |*b, c| b.* = coverageBBox(c.cov1);
    std.mem.sort(u32, order, reach, reachDesc);
    return .{ .order = order, .bbox = bbs };
}

// A normalised web-mercator world axis coordinate ([0,1]) -> tile index at `scale`
// (= 2^z), clamped to [0, scale-1].
pub fn worldAxisToTile(w: f64, scale: f64) u32 {
    const f = @floor(w * scale);
    // `!(f >= 0)` so that NaN also gives tile 0.
    if (!(f >= 0)) return 0;
    return @intFromFloat(@min(f, scale - 1));
}

// ===========================================================================
// Per-cell composite — the on-demand tile compositor
// ===========================================================================
//
// Combine N per-cell PMTiles (each native-band-scale, its M_COVR coverage embedded in the
// metadata) into ONE merged PMTiles driven by the ownership partition. At every output tile,
// each owning cell's decoded features are clipped to the ground it OWNS (partition.ownedFace,
// projected into the tile) and concatenated per layer. The faces are a disjoint partition, so
// there is no double-draw at a seam and no z-order re-sort — S-52 draw priority rides the
// per-feature `display_priority` property, which the style sorts client-side (so feature order within
// a tile is cosmetic). This retires the streaming in-bake cross-cell combiner: the per-cell
// bakes stay dumb + cacheable, and all cross-cell logic is precomputed as the partition.

const N_COMPOSE_LAYERS = mvt.VECTOR_LAYERS.len;

/// explainEmpty print budget (process-wide) — see ComposeSource.explainEmpty.
var g_explain_count: usize = 0;

// The tile-index cover (nw..se) of an owner face's lon/lat bbox at zoom `scale = 1<<z`. The
// on-demand composeTile culls candidate tiles through this exact box.
const TileBBox = struct { tx0: u32, tx1: u32, ty0: u32, ty1: u32 };
/// `fb` is the face's lon/lat bbox, precomputed once per map (BandMap.bbox) — walking
/// the rings here instead cost 3% of all native time, re-derived per tile per face.
fn faceTileBBox(fb: [4]f64, scale: f64) TileBBox {
    const w_tl = tile.lonLatToWorld(fb[0], fb[3]); // NW: min lon, max lat
    const w_br = tile.lonLatToWorld(fb[2], fb[1]); // SE: max lon, min lat
    // EXPANDED one tile each side: lonLatToWorld runs through the SYSTEM libm
    // (@tan/@cos/@log), and macOS and iOS libm differ by ulps. One ulp at a
    // face edge can flip the @floor into tile indices and drop an entire ROW
    // of tiles from a big face.
    // This bbox is only a CULL — the integer classifier decides exactly — so
    // widening it removes the OS's math library from the outcome entirely.
    const max_t: u32 = @intFromFloat(scale - 1);
    return .{
        .tx0 = worldAxisToTile(w_tl[0], scale) -| 1,
        .tx1 = @min(worldAxisToTile(w_br[0], scale) + 1, max_t),
        .ty0 = worldAxisToTile(w_tl[1], scale) -| 1,
        .ty1 = @min(worldAxisToTile(w_br[1], scale) + 1, max_t),
    };
}

/// True when a face with the cover `bb` can be in tile (tx,ty) or in its buffer. The
/// first and the last column are neighbors, at 180 degrees.
fn inCover(bb: TileBBox, scale: f64, tx: u32, ty: u32) bool {
    if (ty < bb.ty0 or ty > bb.ty1) return false;
    const last: u32 = @intFromFloat(scale - 1);
    return (tx >= bb.tx0 and tx <= bb.tx1) or (tx == 0 and bb.tx1 == last) or (tx == last and bb.tx0 == 0);
}

/// The part of `face` in `box`, the box of a tile with its buffer. The buffer of a tile
/// at 180 degrees goes on at the other end of the map, and its ground is joined here.
fn faceInBox(a: std.mem.Allocator, face: []const []const geometry.plane.Pt, box: geometry.plane.Box) ![]const []const geometry.plane.Pt {
    const half = 1_800_000_000;
    var out: []const []const geometry.plane.Pt = try geometry.plane.rectClipRings(a, face, box);
    if (box.min_x >= -half and box.max_x <= half) return out;
    for ([_]i64{ -2 * half, 2 * half }) |turn| {
        if (if (turn > 0) box.min_x >= -half else box.max_x <= half) continue;
        const more = try geometry.plane.rectClipRings(a, face, .{ .min_x = box.min_x + turn, .min_y = box.min_y, .max_x = box.max_x + turn, .max_y = box.max_y });
        if (more.len == 0) continue;
        for (more) |ring| for (ring) |*p| {
            p.x -= turn;
        };
        out = if (out.len == 0) more else try geometry.boolean.computeOr(a, out, more, .unite, try std.mem.concat(a, []const geometry.plane.Pt, &.{ out, more }));
    }
    return out;
}

// The classifier's owned-face grid cell width at zoom z, in integer lon/lat (deg × 1e7).
fn tileWidthE7(z: u8) i64 {
    return @max(1, @divFloor(@as(i64, 3_600_000_000), @as(i64, 1) << @intCast(z)));
}

// The (z,tx,ty) box expanded by the render BUFFER, in integer lon/lat — the region a verbatim
// passthrough must fully own (tile AND its buffer) before it fires.
fn tileClassifyBox(z: u8, tx: u32, ty: u32) geometry.plane.Box {
    const t = tileBox(z, tx, ty);
    const bufx = @divTrunc((t.max_x - t.min_x) * @as(i64, tile.BUFFER), @as(i64, tile.EXTENT));
    const bufy = @divTrunc((t.max_y - t.min_y) * @as(i64, tile.BUFFER), @as(i64, tile.EXTENT));
    return .{ .min_x = t.min_x - bufx, .min_y = t.min_y - bufy, .max_x = t.max_x + bufx, .max_y = t.max_y + bufy };
}

/// The (z,tx,ty) box alone, in integer lon/lat.
fn tileBox(z: u8, tx: u32, ty: u32) geometry.plane.Box {
    const tb = tile.tileBoundsLonLat(z, tx, ty); // [min_lon, min_lat, max_lon, max_lat]
    return .{
        .min_x = @intFromFloat(@round(tb[0] * 1e7)),
        .min_y = @intFromFloat(@round(tb[1] * 1e7)),
        .max_x = @intFromFloat(@round(tb[2] * 1e7)),
        .max_y = @intFromFloat(@round(tb[3] * 1e7)),
    };
}

// Compose one seam/overscale tile from its contributing owner slots (in face order) into decoded
// per-layer features, or null if nothing survives the clip. Decode each owner's tile (native or
// overscaled ancestor), clip its features to the owner's projected owned face, per-layer concat in
// VECTOR_LAYERS order, re-orient polygons. `ra` owns every surviving feature — the per-tile scratch
// for a byte-serving caller (which encodes and drops them), the caller's allocator for the GPU
// scene path (which portrays them directly, never paying the encode/decode round-trip). Shared by
// the batch pass 2 and the on-demand composeTile, so both emit byte-identical tiles.
/// Deep-copy a clipped feature out of the per-contributor scratch arena: parts,
/// points and properties all move into `a` before the scratch resets.
fn dupeFeature(c: *Copies, f: mvt.Feature) !mvt.Feature {
    const parts = try c.a.alloc([]const mvt.Point, f.parts.len);
    for (f.parts, 0..) |p, i| parts[i] = try c.a.dupe(mvt.Point, p);
    return .{ .id = f.id, .geom_type = f.geom_type, .parts = parts, .properties = try c.props(f.properties) };
}

/// Copies of the features of one decoded tile into `a`. Clip borrows the words
/// from that tile, and its arena is reset right after, so each one needs a copy.
/// The names of the properties, and most words, are the same in the feature
/// after. The decoder gives them the same address, so one copy serves for all.
/// A new decoded tile needs new `Copies`, as an address can come back.
const Copies = struct {
    a: std.mem.Allocator,
    keys: [places]Word = @splat(.{}),
    words: [places]Word = @splat(.{}),

    const places = 32;
    const Word = struct { from: []const u8 = "", to: []const u8 = "" };

    fn props(c: *Copies, from: []const mvt.Prop) ![]mvt.Prop {
        const out = try c.a.alloc(mvt.Prop, from.len);
        for (from, out, 0..) |p, *o, i| o.* = .{
            .key = try c.word(&c.keys, i, p.key),
            .value = switch (p.value) {
                .string => |s| .{ .string = try c.word(&c.words, i, s) },
                else => p.value,
            },
        };
        return out;
    }

    fn word(c: *Copies, last: *[places]Word, i: usize, s: []const u8) ![]const u8 {
        if (s.len == 0) return "";
        const w = &last[i % places];
        if (w.from.ptr != s.ptr or w.from.len != s.len) w.* = .{ .from = s, .to = try c.a.dupe(u8, s) };
        return w.to;
    }
};

test "copies outlive the tile that they come from, and share the words with one address" {
    var source = std.heap.ArenaAllocator.init(std.testing.allocator);
    var out = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer out.deinit();
    const from = source.allocator();
    const key = try from.dupe(u8, "class");
    const one = try from.dupe(u8, "DEPARE");
    const two = try from.dupe(u8, "LNDARE");
    const rows = [_][]const mvt.Prop{
        &.{ .{ .key = key, .value = .{ .string = one } }, .{ .key = "vg", .value = .{ .int = 3 } } },
        &.{.{ .key = key, .value = .{ .string = one } }},
        // A shorter word at the same address, another word, and an empty one
        &.{.{ .key = key, .value = .{ .string = one[0..3] } }},
        &.{.{ .key = key, .value = .{ .string = two } }},
        &.{.{ .key = key, .value = .{ .string = "" } }},
    };
    var c: Copies = .{ .a = out.allocator() };
    var got: [rows.len][]const mvt.Prop = undefined;
    for (rows, &got) |r, *g| g.* = try c.props(r);
    @memset(one, '?');
    @memset(key, '?');
    source.deinit();
    for (got, [_][]const u8{ "DEPARE", "DEPARE", "DEP", "LNDARE", "" }) |g, w| {
        try std.testing.expectEqualStrings("class", g[0].key);
        try std.testing.expectEqualStrings(w, g[0].value.string);
    }
    try std.testing.expectEqual(3, got[0][1].value.int);
    try std.testing.expectEqual(got[0][0].value.string.ptr, got[1][0].value.string.ptr);
}

/// One cross-band fill contribution: cell `ci`'s features, clipped to `region`
/// (the ground the finer bands left bare within one tile), served with deep
/// overscale. Regions are exact-integer boolean results, so the fill can never
/// double-draw over finer-band ground.
/// `oscl` is the display scale from which the region has the overscale pattern
/// (overscaleGate), 0 for none.
const ExtraFill = struct { ci: u32, region: []const []const geometry.plane.Pt, deep: bool, oscl: i64 = 0 };

/// How far away a finer chart may be, in tiles, to be on the same display. A view
/// draws a tile at least 181 pixels wide, so this is a display of 4,000 pixels.
/// More is the safe side: too few lines end in open water, on one chart.
const DISPLAY_TILES: f64 = 24;

/// The X2 gate denominator (band.overscaleGateDenom) of the overscale pattern on
/// the ground of cell `ci` in this tile, or 0 when the tile needs no pattern.
///
/// S-52 PresLib e4.0.0 Part I §10.1.10.2: the pattern AP(OVERSC01) marks the data
/// of the smaller scale where charts of two scales are on one display. A bake
/// sees one chart alone and cannot know this, so the compositor adds the pattern.
/// The rule looks past the tile, at each finer face within one display: a rule
/// for the tile alone ends the pattern at the edge of a tile, in open water. The
/// pattern of a view with no finer chart in it is §10.1.10.1, a number that the
/// host shows.
fn overscaleGate(part: *const geometry.partition.Partition, map: *const geometry.partition.BandMap, ci: usize, z: u8, tx: u32, ty: u32) i64 {
    const cscl = part.cells[ci].cscl;
    const oscl = band.overscaleGateDenom(cscl);
    if (oscl == 0) return 0;
    const scale: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));
    // The finest display of this tile is one zoom past it, just before the next
    // tiles take over: twice its scale, so the X2 gate opens there when the scale
    // of the tile itself is finer than the chart. 10 % is for the pixel size, on
    // which the renderers and the style differ.
    if (worldDenom(z, tx, ty) / scale > @as(f64, @floatFromInt(cscl)) * 1.1) return 0;
    // The display around the tile as lon/lat, so each face costs four comparisons.
    const px = DISPLAY_TILES * @as(f64, @floatFromInt(tile.EXTENT));
    const nw = tile.tileToLonLat(-px, -px, z, tx, ty, tile.EXTENT);
    const se = tile.tileToLonLat(px + tile.EXTENT, px + tile.EXTENT, z, tx, ty, tile.EXTENT);
    // A map leaves some ground open for the coarser ones, and a finer chart can be there too.
    const first = (@intFromPtr(map) - @intFromPtr(part.maps.ptr)) / @sizeOf(geometry.partition.BandMap);
    for (part.maps[first..]) |m| for (m.faces, m.bbox) |face, bb| {
        if (face.owned.len == 0) continue;
        const other = part.cells[face.index].cscl;
        if (!band.isFinerScale(other, cscl)) continue;
        if (bb[1] >= nw[1] or bb[3] <= se[1]) continue;
        // A display over 180 degrees goes past the end of the map, on each side.
        for ([_]f64{ -360, 0, 360 }) |turn| if (bb[0] + turn < se[0] and bb[2] + turn > nw[0]) return oscl;
    };
    return 0;
}

/// The display denominator of zoom 0 at the latitude of a tile: the number of
/// the style (scaminGateK), for a pixel of 0.2645 mm on a tile of 512 pixels.
fn worldDenom(z: u8, tx: u32, ty: u32) f64 {
    const tb = tile.tileBoundsLonLat(z, tx, ty);
    return 78271.516964020485 / 0.0002645 * @cos(std.math.degreesToRadians((tb[1] + tb[3]) / 2));
}

/// The overscale pattern over `face_px`, with the properties that the bake gives
/// to it (scene.emitOverscaleHatch, scene.augmentV3). `oz` is the display zoom of
/// the gate, which the style compares.
fn overscalePattern(a: std.mem.Allocator, face_px: []const []const geometry.boolean.Pt, cscl: i32, oscl: i64, world_denom: f64) !mvt.Feature {
    const parts = try a.alloc([]const mvt.Point, face_px.len);
    for (face_px, parts) |ring, *part| {
        const pts = try a.alloc(mvt.Point, ring.len);
        for (ring, pts) |p, *q| q.* = .{ .x = @intCast(p.x), .y = @intCast(p.y) };
        part.* = pts;
    }
    return .{ .geom_type = .polygon, .parts = parts, .properties = try a.dupe(mvt.Prop, &.{
        .{ .key = "pattern_name", .value = .{ .string = "OVERSC01" } },
        .{ .key = "oscl", .value = .{ .int = oscl } },
        .{ .key = "oz", .value = .{ .float = @floatCast(@log2(world_denom / @as(f64, @floatFromInt(oscl)))) } },
        .{ .key = "display_priority", .value = .{ .int = 3 } },
        .{ .key = "display_category", .value = .{ .int = 1 } },
        .{ .key = "vg", .value = .{ .int = band.OVERSCALE_VIEWING_GROUP } },
        .{ .key = "band", .value = .{ .int = @backingInt(band.bandOf(cscl)) } },
    }) };
}

/// The point of a feature of the layer `light_figures`: the light.
fn figureLight(feat: mvt.DecodedFeature) ?mvt.Point {
    return if (feat.parts.len > 0 and feat.parts[0].len > 0) feat.parts[0][0] else null;
}

/// True for a figure whose light is in the tile of a neighbor.
fn figureFromNeighbor(feat: mvt.DecodedFeature) bool {
    const p = figureLight(feat) orelse return false;
    return p.x < 0 or p.y < 0 or p.x >= tile.EXTENT or p.y >= tile.EXTENT;
}

/// The places within one unit of a light: the light, the corners, and those between.
const AROUND = blk: {
    var out: [25][2]f64 = undefined;
    out[0..5].* = .{ .{ 0, 0 }, .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 } };
    var n: usize = 5;
    for (0..5) |i| for (0..5) |j| {
        const at = [2]f64{ @as(f64, i) / 2 - 1, @as(f64, j) / 2 - 1 };
        if (@abs(at[0]) == 1 and @abs(at[1]) == 1 or at[0] == 0 and at[1] == 0) continue;
        out[n] = at;
        n += 1;
    };
    break :blk out;
};

/// True when cell `ci` shows the ground of the light of a figure. A figure
/// follows its light: a light that a finer cell hides has no figure, and a light
/// in the tile of a neighbor keeps its figure in this tile.
fn showsLight(part: *const geometry.partition.Partition, step: u8, ci: usize, feat: mvt.DecodedFeature, z: u8, tx: u32, ty: u32) bool {
    const p = figureLight(feat) orelse return false;
    // A tile that is scaled up from an ancestor has lights that are far away.
    const near = tile.EXTENT / 2;
    if (p.x < -near or p.y < -near or p.x > tile.EXTENT + near or p.y > tile.EXTENT + near) return false;
    // A light exactly on the line between two charts is in one of them, and the line is
    // on one side. So the places around the light count too, as for its symbol (clip.zig).
    // Far out a harbor chart is only a few units wide, and its edge is no box. So the
    // places are half a unit apart.
    for (AROUND) |d| {
        const ll = tile.tileToLonLat(@as(f64, @floatFromInt(p.x)) + d[0], @as(f64, @floatFromInt(p.y)) + d[1], z, tx, ty, tile.EXTENT);
        const lon = ll[0] - 360 * @round(ll[0] / 360); // the light can be past 180 degrees
        if (part.shownAt(step, @intFromFloat(@round(lon * 1e7)), @intFromFloat(@round(ll[1] * 1e7))) == ci) return true;
    }
    return false;
}

fn passFigure(a: std.mem.Allocator, out: *std.ArrayList(mvt.Feature), feat: mvt.DecodedFeature) !void {
    try out.append(a, .{ .geom_type = .point, .parts = feat.parts, .properties = feat.properties });
}

/// How many levels the tile of a chart is scaled up here: 0 for a tile that it has.
fn levelsUp(r: *pmtiles.Reader, cscl: i32, z: u8, tx: u32, ty: u32) !u5 {
    const nmax = band.bandZooms(band.bandOf(cscl)).max;
    return if (z <= nmax or try r.hasTile(z, tx, ty)) 0 else @intCast(z - nmax);
}

/// True for the line of a figure that is also in the layer `light_figures`.
fn isFigureLine(feat: mvt.DecodedFeature) bool {
    if (feat.geom_type != .linestring) return false;
    for (feat.properties) |p| if (std.mem.eql(u8, p.key, "figure")) return true;
    return false;
}

fn propNumber(props: []const mvt.Prop, key: []const u8) ?f64 {
    for (props) |p| if (std.mem.eql(u8, p.key, key)) return switch (p.value) {
        .int => |v| @floatFromInt(v),
        .uint => |v| @floatFromInt(v),
        .float => |v| v,
        .double => |v| v,
        else => null,
    };
    return null;
}

/// The line of a figure of the layer `light_figures`, for a tile that is scaled up by
/// `up` levels, or null when no part of it is in the tile. A figure has a fixed size on
/// the screen. Its line in the ancestor tile becomes too large with the tile, and ends at
/// the edge of that tile. So this makes it again, as the bake does (scene.emitAugFigures).
fn figureLine(a: std.mem.Allocator, feat: mvt.Feature, up: u5, z: u8, tx: u32, ty: u32) !?mvt.Feature {
    if (feat.parts.len == 0 or feat.parts[0].len == 0) return null;
    const light = feat.parts[0][0];
    const mm = coverage.sign_fit.PX_PER_MM * @as(f64, tile.EXTENT) / 512.0;
    const width = propNumber(feat.properties, "width_mm") orelse return null;
    const radius = propNumber(feat.properties, "radius_mm");
    const size = radius orelse propNumber(feat.properties, "length_mm") orelse return null;
    const start = propNumber(feat.properties, if (radius != null) "start_deg" else "bearing_deg") orelse return null;
    var sweep = propNumber(feat.properties, "sweep_deg") orelse 0;
    // A NaN fails each of these tests. The limits are those of render.Figure.valid.
    if (!(size > 0 and size <= 1000 and width > 0 and width <= 1000 and @abs(start) <= 1e6 and @abs(sweep) <= 1e6)) return null;
    sweep = if (sweep == 0) 360 else std.math.clamp(sweep, -360, 360);
    const n: usize = if (radius == null) 1 else @max(@as(usize, @intFromFloat(@ceil(@abs(sweep) / 3))), 8);
    const pts = try a.alloc(mvt.Point, n + 1);
    for (pts, 0..) |*p, i| {
        const along = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
        const turn = std.math.degreesToRadians(if (radius == null) start else start + sweep * along);
        const far = size * mm * (if (radius == null) along else 1);
        p.* = .{
            .x = light.x +| @as(i32, @intFromFloat(@round(@sin(turn) * far))),
            .y = light.y -| @as(i32, @intFromFloat(@round(@cos(turn) * far))),
        };
    }
    const runs = try tile.clipLine(a, pts, tile.Box.default(tile.EXTENT, tile.BUFFER));
    if (runs.len == 0) return null;
    const parts = try a.alloc([]const mvt.Point, runs.len);
    for (runs, parts) |run, *part| part.* = run;

    var props = std.ArrayList(mvt.Prop).empty;
    for (feat.properties) |p| {
        for ([_][]const u8{ "width_mm", "radius_mm", "start_deg", "sweep_deg", "bearing_deg", "length_mm" }) |own| {
            if (std.mem.eql(u8, p.key, own)) break;
        } else try props.append(a, p);
    }
    const width_px = width * coverage.sign_fit.PX_PER_MM;
    const priority = std.math.clamp(propNumber(feat.properties, "display_priority") orelse 0, 0, 1000);
    try props.append(a, .{ .key = "width_px", .value = .{ .double = width_px } });
    try props.append(a, .{ .key = "figure", .value = .{ .int = 1 } });
    try props.append(a, .{ .key = "lsk", .value = .{ .int = @intFromFloat(@round(priority) * 1000 - @round(width_px)) } });
    // The light has the limit of its own tile, so the line takes the same one.
    if (propNumber(feat.properties, "scamin")) |n_min| if (n_min > 0 and propNumber(feat.properties, "vz") == null) {
        const row = @divFloor(@as(i64, ty) * tile.EXTENT + light.y, tile.EXTENT);
        const last = (@as(i64, 1) << @intCast(z)) - 1;
        const light_ty: u32 = @intCast(std.math.clamp(row, 0, last));
        const vz = @log2(worldDenom(z - up, tx >> up, light_ty >> up) / n_min);
        try props.append(a, .{ .key = "vz", .value = .{ .float = @floatCast(std.math.clamp(vz, 0, 24)) } });
    };
    return .{ .geom_type = .linestring, .parts = parts, .properties = props.items };
}

fn sideOf(cell: geometry.plane.Cell) boundary.Side {
    return .{ .purpose = @fromBackingInt(cell.purpose), .cscl = cell.cscl };
}

/// How far from its place a sign can be, in units of a tile at zoom `z`. A tile that
/// is scaled up from the last zoom of its chart has coarser points.
fn signSlack(cscl: i32, z: u8) f64 {
    const nmax = band.bandZooms(band.bandOf(cscl)).max;
    return 2 * @as(f64, @floatFromInt(@as(u32, 1) << @intCast(z -| nmax)));
}

/// The sign of an area of chart `ci`, for a tile.
const SignMove = struct { ci: u32, move: movesigns.Move };

/// The units of the tile of `signTile`: 4 cm of ground at the equator.
const SIGN_EXTENT = 1 << 30;

// A frame asks who owns the same small piece of ground many times.
// Bin the edges that can cross an eastward ray by latitude, keeping
// map and face order. Each face starts afresh, including all its holes.
// An index that does not fit, or a point off its edge, uses shownAt.
const ViewRows = struct {
    const Partition = geometry.partition.Partition;
    const Span = [4]i64;
    const H = std.math.maxInt(i32);
    const L = std.math.minInt(i32);
    const Edge = struct {
        y0: i32,
        y1: i32,
        x0: i32,
        x1: i32,
        begin: u32, // chart index + 1 on the first edge of each face in this row

        fn crosses(e: *const Edge, x: i64, y: i64) bool {
            if (y < e.y0 or y >= e.y1 or (e.x0 <= x and e.x1 <= x)) return false;
            if (e.x0 > x and e.x1 > x) return true;
            return (@as(i128, x) - e.x0) * (@as(i128, e.y1) - e.y0) <
                (@as(i128, y) - e.y0) * (@as(i128, e.x1) - e.x0);
        }
    };

    part: *const Partition,
    tier: u8,
    limits: Span = .{ 1, 1, -1, -1 },
    rows: [16]std.ArrayList(Edge) = @splat(.empty),
    shift: u5 = 0,

    fn bounds(view: viewsigns.View) Span {
        var r = Span{ H, H, L, L };
        for ([_]f64{ 0, 1 }) |x| for ([_]f64{ 0, 1 }) |y| {
            const pt = view.at(x, y);
            r[0] = @min(r[0], pt[0]);
            r[1] = @min(r[1], pt[1]);
            r[2] = @max(r[2], pt[0]);
            r[3] = @max(r[3], pt[1]);
        };
        if (r[2] - r[0] > 1800000000 or view.reach()[0] >= 0.25) {
            r[0] = -1800000000;
            r[2] = 1800000000;
        }
        return r;
    }

    inline fn bin(self: *const ViewRows, y: i64) usize {
        return @as(u32, @intCast(y - self.limits[1])) >> self.shift;
    }

    fn make(a: std.mem.Allocator, p: *const Partition, z: u8, limits: Span) ViewRows {
        const plain = ViewRows{ .part = p, .tier = z };
        const first = p.mapForZoom(z) orelse return plain;
        if (limits[0] < L or limits[1] < L or limits[2] > H or limits[3] > H or limits[0] > limits[2] or limits[1] > limits[3]) return plain;
        const delta: u32 = @intCast(limits[3] - limits[1]);
        const bits: u6 = 32 - @clz(delta);
        var w = ViewRows{ .part = p, .tier = z, .limits = limits, .shift = @intCast(bits -| 4) };
        var count: usize = 0;
        var rect: [4]f64 = undefined;
        for (limits, 0..) |c, i| rect[i] = @as(f64, @floatFromInt(c)) / 1e7;
        for (p.maps) |*m| {
            if (m.tier > first.tier) continue;
            for (m.faces, m.bbox) |face, bb| {
                if (bb[0] > rect[2] or bb[2] < rect[0] or bb[1] > rect[3] or bb[3] < rect[1]) continue;
                if (face.index >= std.math.maxInt(u32)) return plain;
                var begin: [16]u32 = @splat(@intCast(face.index + 1));
                for (face.owned) |ring| {
                    if (ring.len < 3) continue;
                    var prev = ring[ring.len - 1];
                    for (ring, 0..) |curr, i| {
                        // A run wholly to the east contributes only the parity
                        // of crossing from its first latitude to its last.
                        if (prev.x > limits[2] and curr.x > limits[2] and i + 1 < ring.len and ring[i + 1].x > limits[2]) continue;
                        defer prev = curr;
                        if (prev.y == curr.y or @max(prev.x, curr.x) <= limits[0]) continue;
                        const lo = if (prev.y < curr.y) prev else curr;
                        const hi = if (prev.y < curr.y) curr else prev;
                        if (lo.y > limits[3] or hi.y <= limits[1]) continue;
                        if (lo.y < L or hi.y > H or @min(lo.x, hi.x) < L or @max(lo.x, hi.x) > H) return plain;
                        const row0 = w.bin(@max(lo.y, limits[1]));
                        const past = w.bin(@min(hi.y - 1, limits[3])) + 1;
                        count += past - row0;
                        if (count > 8192) return plain;
                        for (row0..past) |r| {
                            w.rows[r].append(a, .{
                                .begin = begin[r],
                                .y0 = @intCast(lo.y),
                                .y1 = @intCast(hi.y),
                                .x0 = @intCast(lo.x),
                                .x1 = @intCast(hi.x),
                            }) catch return plain;
                            begin[r] = 0;
                        }
                    }
                }
            }
        }
        return w;
    }

    fn at(w: *const ViewRows, x: i64, y: i64) ?usize {
        const c = w.limits;
        if (x < c[0] or x > c[2] or y < c[1] or y > c[3]) return w.part.shownAt(w.tier, x, y);
        var odd = false;
        var current: u32 = 0;
        for (w.rows[w.bin(y)].items) |*e| {
            if (e.begin != 0) {
                if (odd) return current - 1;
                current = e.begin;
            }
            odd = odd != e.crosses(x, y);
        }
        return if (odd) current - 1 else null;
    }
};

/// The charts that a view shows. A strip that is thinner than a step of these places has
/// no room for a symbol.
pub fn shownIn(a: std.mem.Allocator, part: *const geometry.partition.Partition, view: viewsigns.View, tier: u8) ![]const u32 {
    return sampleView(a, &.{ .part = part, .tier = tier }, view);
}

fn sampleView(a: std.mem.Allocator, ground: *const ViewRows, view: viewsigns.View) ![]const u32 {
    const n = 24;
    var shown: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    // Keep the original sample order. Without rotation each axis is independent.
    var axis: [n][2]i64 = undefined;
    if (view.turn == 0) for (&axis, 0..) |*p, i| {
        const t = (@as(f64, @floatFromInt(i)) + 0.5) / n;
        p.* = view.at(t, t);
    };
    for (0..n) |i| for (0..n) |j| {
        const p = if (view.turn == 0) [2]i64{ axis[i][0], axis[j][1] } else view.at((@as(f64, @floatFromInt(i)) + 0.5) / n, (@as(f64, @floatFromInt(j)) + 0.5) / n);
        if (ground.at(p[0], p[1])) |ci| try shown.put(a, @intCast(ci), {});
    };
    return shown.keys();
}

/// Who shows which ground, for charts that a live view draws, at each scale: `loaded` is in
/// the order in which they take it. The caller frees the partition, and `a` holds its cells.
pub fn partitionInOrder(gpa: std.mem.Allocator, a: std.mem.Allocator, loaded: []const LoadedCov) !geometry.partition.Partition {
    const cells = try toPlaneCells(a, loaded);
    for (cells, 0..) |*c, i| {
        c.cscl = @intCast(i);
        c.band_floor = 0;
        c.last = std.math.maxInt(u8);
    }
    const part = try geometry.partition.build(gpa, cells);
    // The place of a sign goes by the scale.
    for (cells, loaded) |*c, l| c.cscl = l.cscl;
    return part;
}

/// The ground that chart `ci` shows, for viewsigns.find.
pub const Ground = struct {
    part: *const geometry.partition.Partition,
    tier: u8,
    ci: usize,
    rows: ?*const ViewRows = null,

    pub fn shows(g: Ground, x: i64, y: i64) bool {
        const lon = viewsigns.inWorld(x);
        if (g.rows) |r| return r.at(lon, y) == g.ci;
        return g.part.shownAt(g.tier, lon, y) == g.ci;
    }
};

test "the rows of a view give the same ground for a symbol, on a hole and at the edges too" {
    const Pt = geometry.plane.Pt;
    var outer = [_]Pt{ .{ .x = -9, .y = -9 }, .{ .x = 11, .y = -9 }, .{ .x = 12, .y = 7 }, .{ .x = 10, .y = 6 }, .{ .x = 9, .y = 9 }, .{ .x = -9, .y = 9 } };
    var hole = [_]Pt{ .{ .x = -5, .y = -5 }, .{ .x = 4, .y = -5 }, .{ .x = 4, .y = 4 }, .{ .x = -5, .y = 4 } };
    var rings = [_][]Pt{ &outer, &hole };
    var faces = [_]geometry.plane.OwnedCell{.{ .index = 0, .owned = &rings }};
    var boxes = [_][4]f64{.{ -9e-7, -9e-7, 12e-7, 9e-7 }};
    var maps = [_]geometry.partition.BandMap{.{ .tier = 2, .faces = &faces, .bbox = &boxes, .pos = &.{} }};
    const part = geometry.partition.Partition{ .gpa = std.testing.allocator, .maps = &maps, .tiers = &.{}, .cells = &.{} };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const rows = ViewRows.make(arena.allocator(), &part, 0, .{ -8, -6, 7, 8 });
    try std.testing.expect(rows.limits[0] <= rows.limits[2]);
    const ground = Ground{ .part = &part, .tier = 0, .ci = 0, .rows = &rows };
    for (0..27) |i| for (0..21) |j| {
        const x = @as(i64, @intCast(i)) - 12;
        const y = @as(i64, @intCast(j)) - 10;
        try std.testing.expectEqual(part.shownAt(0, x, y), rows.at(x, y));
        try std.testing.expectEqual(part.shownAt(0, x, y) == 0, ground.shows(x + 3_600_000_000, y));
    };
}

/// Signs for one tile of a view: the features at places in it.
pub const TileSigns = struct { x: u32, y: u32, layers: []const mvt.DecodedLayer };

/// The signs in the tiles of one archive, for a view at zoom `z`.
pub const SignSource = SignsFrom(ArchiveTiles);

const ArchiveTiles = struct {
    reader: *pmtiles.Reader,

    fn tileOf(t: ArchiveTiles, a: std.mem.Allocator, cscl: i32, z: u8, at: [2]u32, _: u32, far: bool) ![]const mvt.DecodedLayer {
        // A tile that does not read has no signs.
        return (ownerTile(a, t.reader, cscl, z, at[0], at[1], true, far) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => if (t.reader.maker != null) return e else null,
        }) orelse &.{};
    }
};

/// The points of a tile by their object, so that a view with hundreds of areas does not
/// go over the whole tile for each of them. Figures of lights are no signs.
const PointsOfTile = struct {
    layers: []const mvt.DecodedLayer,
    /// By object, and then in the order of the tile.
    places: []const Place,

    const Place = struct { object: u32, layer: u32, feature: u32 };

    fn of(a: std.mem.Allocator, layers: []const mvt.DecodedLayer) !PointsOfTile {
        var places = std.ArrayList(Place).empty;
        for (layers, 0..) |layer, i| {
            if (std.mem.eql(u8, mvt.baseName(layer.name), "light_figures")) continue;
            for (layer.features, 0..) |feat, j| {
                if (feat.geom_type != .point) continue;
                const object = movesigns.Move.number(mvt.valueOf(feat.properties, "object") orelse continue);
                if (!(object >= 0 and object <= std.math.maxInt(u32)) or @trunc(object) != object) continue;
                try places.append(a, .{ .object = @intFromFloat(object), .layer = @intCast(i), .feature = @intCast(j) });
            }
        }
        std.mem.sort(Place, places.items, {}, struct {
            fn less(_: void, x: Place, y: Place) bool {
                if (x.object != y.object) return x.object < y.object;
                return if (x.layer != y.layer) x.layer < y.layer else x.feature < y.feature;
            }
        }.less);
        return .{ .layers = layers, .places = places.items };
    }

    fn ofObject(p: PointsOfTile, object: u32) []const Place {
        const from, const to = std.sort.equalRange(Place, p.places, object, struct {
            fn order(want: u32, place: Place) std.math.Order {
                return std.math.order(want, place.object);
            }
        }.order);
        return p.places[from..to];
    }
};

/// The signs of one chart, for a view at zoom `z`. `T.tileOf` gives the layers of a tile
/// with the signs of an object. It can give those of other objects too.
pub fn SignsFrom(comptime T: type) type {
    return struct {
        const Self = @This();
        a: std.mem.Allocator,
        from: T,
        cscl: i32,
        z: u8,
        far: bool,
        seen: std.AutoHashMapUnmanaged([3]u32, PointsOfTile) = .empty,

        fn tileOf(s: *Self, m: movesigns.Move) !PointsOfTile {
            const at = m.source(s.z);
            // A tile of an archive has all objects, so it is read one time.
            const key = [3]u32{ at[0], at[1], if (T == ArchiveTiles) 0 else m.object };
            if (s.seen.get(key)) |layers| return layers;
            const points = try PointsOfTile.of(s.a, try s.from.tileOf(s.a, s.cscl, s.z, at, m.object, s.far));
            try s.seen.put(s.a, key, points);
            return points;
        }

        /// The signs and the texts of `object` at `from`, for viewsigns.find.
        pub fn marks(s: *Self, a: std.mem.Allocator, object: u32, from: [2]f64) ![]const viewsigns.Mark {
            const m = movesigns.Move{ .object = object, .from = from, .to = from, .part = &.{}, .at = .init(0, 0) };
            var out = std.ArrayList(viewsigns.Mark).empty;
            const points = try s.tileOf(m);
            for (points.ofObject(object)) |at| {
                const feat = points.layers[at.layer].features[at.feature];
                if (!m.has(feat, s.z, m.source(s.z), signSlack(s.cscl, s.z))) continue;
                const name = mvt.valueOf(feat.properties, "symbol_name");
                const turns = mvt.valueOf(feat.properties, "rot_north");
                try out.append(a, .{
                    .offset = if (name) |n| coverage.sign_fit.middleOf(if (n == .string) n.string else "", if (mvt.valueOf(feat.properties, "rotation_deg")) |r| movesigns.Move.number(r) else 0) else .{ 0, 0 },
                    .turns = if (turns) |t| movesigns.Move.number(t) != 0 else false,
                });
            }
            return out.items;
        }

        /// The features of `moves` for the tiles of their new places.
        pub fn tiles(s: *Self, a: std.mem.Allocator, moves: []const movesigns.Move) ![]const TileSigns {
            var out = std.ArrayList(TileSigns).empty;
            for (moves) |m| {
                const to = m.target(s.z);
                const tb = tile.tileBoundsLonLat(s.z, to[0], to[1]);
                var layers = std.ArrayList(mvt.DecodedLayer).empty;
                const points = try s.tileOf(m);
                var rest = points.ofObject(m.object);
                while (rest.len > 0) {
                    const layer = points.layers[rest[0].layer];
                    var n: usize = 1;
                    while (n < rest.len and rest[n].layer == rest[0].layer) n += 1;
                    defer rest = rest[n..];
                    var feats = std.ArrayList(mvt.DecodedFeature).empty;
                    for (rest[0..n]) |at| {
                        const feat = layer.features[at.feature];
                        if (!m.has(feat, s.z, m.source(s.z), signSlack(s.cscl, s.z))) continue;
                        const f = try m.moved(a, feat, s.z, @max(@abs(tb[1]), @abs(tb[3])));
                        const parts = try a.alloc([]mvt.Point, f.parts.len);
                        for (f.parts, parts) |p, *q| q.* = try a.dupe(mvt.Point, p);
                        try feats.append(a, .{ .geom_type = f.geom_type, .parts = parts, .properties = try a.dupe(mvt.Prop, f.properties) });
                    }
                    if (feats.items.len == 0) continue;
                    var l = layer;
                    l.features = feats.items;
                    try layers.append(a, l);
                }
                if (layers.items.len > 0) try out.append(a, .{ .x = to[0], .y = to[1], .layers = layers.items });
            }
            return out.items;
        }
    };
}

/// The signs that the charts of `contribs` have in this tile and not in the tiles
/// of their archives.
fn signMoves(a: std.mem.Allocator, signs: ?*movesigns.Signs, contribs: []const ExtraFill, step: u8, z: u8, tx: u32, ty: u32) ![]const SignMove {
    var out = std.ArrayList(SignMove).empty;
    const sg = signs orelse return out.items;
    for (contribs, 0..) |c, i| {
        const again = for (contribs[0..i]) |b| {
            if (b.ci == c.ci) break true;
        } else false;
        if (again) continue;
        for (try sg.of(c.ci, step)) |m| {
            if (m.isIn(z, tx, ty)) try out.append(a, .{ .ci = c.ci, .move = m });
        }
    }
    return out.items;
}

fn composeLayers(ra: std.mem.Allocator, part: *const geometry.partition.Partition, readers: []const *pmtiles.Reader, contribs: []const ExtraFill, reach_cells: []const u32, moves: []const SignMove, step: u8, z: u8, tx: u32, ty: u32, far: bool) !?[]const mvt.Layer {
    const compose = clip;
    var buckets: [N_COMPOSE_LAYERS]std.ArrayList(mvt.Feature) = undefined;
    for (&buckets) |*b| b.* = std.ArrayList(mvt.Feature).empty;
    // tile57/3 splits linestyle-decorated lines into per-style
    // `lines-ls-<STYLE>` source-layers; the split survives a seam compose by
    // bucketing those layers by NAME beside the fixed canonical set.
    var ls_buckets: std.StringArrayHashMapUnmanaged(std.ArrayList(mvt.Feature)) = .empty;
    // EVERY contribution arrives with its region already rect-clipped to the
    // tile, so projection, clipping and memory here are bounded by the TILE —
    // never by the face (whole-cell faces at coarse tiers are hundreds of
    // thousands of points; projecting them per tile made per-tile arenas grow
    // by hundreds of MB, whose doubling requests FAILED on a memory-limited
    // device: the field's 'compose FAILED (OutOfMemory)').
    // Each contributor's DECODED tile lives only for its own clip: decode into
    // a per-contributor sub-arena, deep-dupe the (borrowed) properties of the
    // clipped survivors into `ta`, reset. Holding every contributor's decode
    // until encode peaked at 2.5 GB on a many-cell coarse tile — a guaranteed
    // per-tile OutOfMemory on a memory-limited device, forever, for exactly
    // those tiles.
    var sub = std.heap.ArenaAllocator.init(heap.allocator);
    defer sub.deinit();
    // The ground of each chart in the tile, for the line between them. Only a tile
    // with two purposes needs it, so the others copy nothing.
    var grounds = std.ArrayList(boundary.Ground).empty;
    const lines = for (contribs, 0..) |x, i| {
        if (for (contribs[i + 1 ..]) |y| {
            if (boundary.between(sideOf(part.cells[x.ci]), sideOf(part.cells[y.ci]))) break true;
        } else false) break true;
    } else false;
    const tb = tile.tileBoundsLonLat(z, tx, ty);
    const gate_lat = (tb[1] + tb[3]) / 2;
    for (contribs) |ex| {
        // EVERYTHING transient for this contributor — its decoded tile, the
        // face projection, and every feature clip's boolean intermediates —
        // lives in the reset-per-contributor scratch; only the clipped
        // SURVIVORS are copied into the tile arena. Clip intermediates
        // accumulating across thousands of features were the last
        // hundreds-of-MB spike that still OOM'd the fattest coarse tiles on
        // a memory-limited device.
        _ = sub.reset(.retain_capacity);
        const sa2 = sub.allocator();
        var copies: Copies = .{ .a = ra };
        const layers = (try ownerTile(sa2, readers[ex.ci], part.cells[ex.ci].cscl, z, tx, ty, ex.deep, far)) orelse continue;
        const up = try levelsUp(readers[ex.ci], part.cells[ex.ci].cscl, z, tx, ty);
        const slack = signSlack(part.cells[ex.ci].cscl, z);
        const face_px = try compose.projectFace(sa2, ex.region, z, tx, ty);
        if (face_px.len == 0) continue;
        if (lines) {
            const rings = try ra.alloc([]const geometry.boolean.Pt, face_px.len);
            for (face_px, rings) |ring, *r| r.* = try ra.dupe(geometry.boolean.Pt, ring);
            try grounds.append(ra, .init(rings, sideOf(part.cells[ex.ci])));
        }
        // One edge index over the face per contributor: clipFeatureToFace
        // consults it to spare every boundary-far feature the full-face scan.
        var fgrid = try geometry.plane.EdgeGrid.init(sa2, face_px, 512);
        defer fgrid.deinit();
        for (layers) |layer| {
            const bucket: *std.ArrayList(mvt.Feature) = if (layerIndex(layer.name)) |li|
                &buckets[li]
            else if (std.mem.startsWith(u8, mvt.baseName(layer.name), "lines-ls-")) blk: {
                const g = try ls_buckets.getOrPut(ra, layer.name);
                if (!g.found_existing) {
                    g.key_ptr.* = try ra.dupe(u8, layer.name);
                    g.value_ptr.* = .empty;
                }
                break :blk g.value_ptr;
            } else continue;
            var tmpb = std.ArrayList(mvt.Feature).empty;
            const figures = std.mem.eql(u8, mvt.baseName(layer.name), "light_figures");
            for (layer.features) |feat| {
                if (figures and figureFromNeighbor(feat)) {
                    if (showsLight(part, step, ex.ci, feat, z, tx, ty)) try passFigure(sa2, &tmpb, feat);
                } else if (up == 0 or !isFigureLine(feat)) {
                    var f = feat;
                    const gone = for (moves) |m| {
                        if (m.ci != ex.ci or !m.move.stays() or !m.move.has(feat, z, .{ tx, ty }, slack)) continue;
                        if (m.move.gone) break true;
                        f.properties = try m.move.scales(sa2, feat.properties, gate_lat);
                    } else false;
                    if (gone) continue;
                    try compose.clipFeatureToFace(sa2, &tmpb, f, face_px, &fgrid);
                }
            }
            for (tmpb.items) |f| {
                try bucket.append(ra, try dupeFeature(&copies, f));
                if (!figures or up == 0) continue;
                if (try figureLine(sa2, f, up, z, tx, ty)) |line| try buckets[layerIndex("lines").?].append(ra, try dupeFeature(&copies, line));
            }
        }
        if (ex.oscl > 0) try buckets[layerIndex("area_patterns").?].append(ra, try overscalePattern(ra, face_px, part.cells[ex.ci].cscl, ex.oscl, worldDenom(z, tx, ty)));
    }
    if (try boundary.feature(ra, grounds.items)) |line| try buckets[layerIndex("lines").?].append(ra, line);
    // Reach-ring cells: no owned ground in this tile, but their light sector
    // figures sweep in (the bake addressed the tile for exactly that reach).
    // Contribute ONLY the constructed LIGHTS figures, whole — the same
    // clipFeatureToFace exception, minus a face. Everything else in the tile
    // (ground the cell doesn't own here) stays with its owners.
    for (reach_cells) |ci| {
        _ = sub.reset(.retain_capacity);
        var copies: Copies = .{ .a = ra };
        const layers = (try ownerTile(sub.allocator(), readers[ci], part.cells[ci].cscl, z, tx, ty, true, far)) orelse continue;
        const up = try levelsUp(readers[ci], part.cells[ci].cscl, z, tx, ty);
        for (layers) |layer| {
            const li = layerIndex(layer.name) orelse continue;
            const figures = std.mem.eql(u8, mvt.baseName(layer.name), "light_figures");
            for (layer.features) |feat| {
                if (figures) {
                    if (!showsLight(part, step, ci, feat, z, tx, ty)) continue;
                    var kept = std.ArrayList(mvt.Feature).empty;
                    try passFigure(sub.allocator(), &kept, feat);
                    for (kept.items) |f| {
                        try buckets[li].append(ra, try dupeFeature(&copies, f));
                        if (up == 0) continue;
                        if (try figureLine(sub.allocator(), f, up, z, tx, ty)) |line| try buckets[layerIndex("lines").?].append(ra, try dupeFeature(&copies, line));
                    }
                    continue;
                }
                // A line of an ancestor tile is too large here (figureLine).
                if (up > 0) continue;
                if (feat.geom_type != .linestring or !compose.isLightFigure(feat)) continue;
                const parts = try ra.alloc([]const mvt.Point, feat.parts.len);
                for (feat.parts, 0..) |p, i| parts[i] = try ra.dupe(mvt.Point, p);
                try buckets[li].append(ra, .{ .geom_type = .linestring, .parts = parts, .properties = try copies.props(feat.properties) });
            }
        }
    }
    for (moves) |m| {
        if (m.move.stays()) continue;
        _ = sub.reset(.retain_capacity);
        const sa = sub.allocator();
        const cscl = part.cells[m.ci].cscl;
        const from = m.move.source(z);
        var copies: Copies = .{ .a = ra };
        const layers = (try ownerTile(sa, readers[m.ci], cscl, z, from[0], from[1], true, far)) orelse continue;
        const slack = signSlack(cscl, z);
        for (layers) |layer| {
            const li = layerIndex(layer.name) orelse continue;
            if (std.mem.eql(u8, mvt.baseName(layer.name), "light_figures")) continue;
            for (layer.features) |feat| {
                if (m.move.has(feat, z, from, slack)) try buckets[li].append(ra, try dupeFeature(&copies, try m.move.moved(sa, feat, z, gate_lat)));
            }
        }
    }
    var out_layers = std.ArrayList(mvt.Layer).empty;
    for (&buckets, 0..) |*bucket, li| {
        if (bucket.items.len == 0) continue;
        const feats = try orientPolys(ra, bucket.items);
        if (feats.len == 0) continue;
        try out_layers.append(ra, .{ .name = mvt.VECTOR_LAYERS[li], .features = feats });
        // The per-style line layers ride right after their base layer, keeping
        // the canonical order around them.
        if (std.mem.eql(u8, mvt.VECTOR_LAYERS[li], "lines")) {
            var it = ls_buckets.iterator();
            while (it.next()) |e| {
                if (e.value_ptr.items.len == 0) continue;
                try out_layers.append(ra, .{ .name = e.key_ptr.*, .features = e.value_ptr.items });
            }
        }
    }
    // A tile can carry ls layers with an empty base `lines` bucket; they must
    // not vanish with it.
    if (buckets[layerIndex("lines").?].items.len == 0) {
        var it = ls_buckets.iterator();
        while (it.next()) |e| {
            if (e.value_ptr.items.len == 0) continue;
            try out_layers.append(ra, .{ .name = e.key_ptr.*, .features = e.value_ptr.items });
        }
    }
    if (out_layers.items.len == 0) return null;
    return out_layers.items;
}

/// Compose ONE tile on demand from a resident partition + mmap'd per-cell `readers` (cell index ==
/// reader index, exactly as openComposeSourceFiles aligns them). `gzip` = true returns the gzipped MLT the
/// batch archive stores (byte-identical to it — a verbatim owner blob copied verbatim, or a freshly
/// composed seam tile re-gzipped); `gzip` = false returns the raw decompressed MLT (what a live tile
/// server wants — the HTTP layer gzips on the wire). gpa-owned; null if no cell owns this tile. This
/// is the runtime compositor: with the partition loaded once, serving a tile is a classify plus
/// either one memcpy/decompress or one decode/clip/encode, not a whole-district pass.
pub fn composeTile(gpa: std.mem.Allocator, part: *const geometry.partition.Partition, readers: []const *pmtiles.Reader, step: u8, z: u8, tx: u32, ty: u32, want_gzip: bool) !TileResult {
    return composeTileMoved(gpa, part, readers, null, step, z, tx, ty, want_gzip);
}

/// The same, with a sign in each part of an area that is seen (movesigns.zig).
///
/// A chart that finds no memory for its part would leave its ground bare, and the tile
/// would look whole. So an allocation that failed is an error of the tile.
pub fn composeTileMoved(gpa: std.mem.Allocator, part: *const geometry.partition.Partition, readers: []const *pmtiles.Reader, signs: ?*movesigns.Signs, step: u8, z: u8, tx: u32, ty: u32, want_gzip: bool) !TileResult {
    const res = try composeTileContent(gpa, part, readers, signs, step, z, tx, ty, if (want_gzip) .gzip_bytes else .raw_bytes, true);
    return .{ .tile = switch (res.content) {
        .bytes => |b| b,
        else => null,
    }, .owned = res.owned };
}

fn composeTileContent(a: std.mem.Allocator, part: *const geometry.partition.Partition, readers: []const *pmtiles.Reader, signs: ?*movesigns.Signs, step: u8, z: u8, tx: u32, ty: u32, mode: ContentMode, far: bool) !TileContentResult {
    const memory = heap.Watch.start();
    var counted: heap.Counted = .{ .in = a };
    const res = try composeContent(counted.allocator(), part, readers, signs, step, z, tx, ty, mode, far);
    errdefer if (res.content == .bytes) a.free(res.content.bytes);
    try memory.check();
    return res;
}

fn composeContent(a: std.mem.Allocator, part: *const geometry.partition.Partition, readers: []const *pmtiles.Reader, signs: ?*movesigns.Signs, step: u8, z: u8, tx: u32, ty: u32, mode: ContentMode, far: bool) !TileContentResult {
    const map = part.mapForZoom(step) orelse return .{ .content = .none, .owned = false };
    const scale: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));

    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const ta = arena.allocator();

    // Pass-1-equivalent for this one tile: walk owners in face order (the batch's tie order), cull
    // by face bbox, classify. An owner that fully owns the tile (buffer included) is the verbatim
    // candidate — faces are a disjoint partition, so that owner is unique — but the copy is
    // deferred until the reach scan below proves no neighbouring cell's sector figures sweep in.
    // Every other contributing owner (seam, or fully-owned-but-no-native) is collected in face order.
    // `owned` = at least one cell's coverage face covers this tile (the partition says it SHOULD
    // render here) — so a caller can tell a transient/erroneous empty from true empty ocean.
    const dbg = std.c.getenv("TILE57_COMPOSE_DEBUG") != null;
    var owned = false;
    var contribs = std.ArrayList(ExtraFill).empty;
    var verbatim: ?usize = null; // cell index of the unique tile+buffer-owning cell
    const no_fill = std.c.getenv("TILE57_NO_FILL") != null; // measurement valve
    const cb0 = tileClassifyBox(z, tx, ty);
    // The ground of the charts that reach only into the buffer, and have no tile here. Their
    // own tile beside this one draws it, so no wider chart may take it.
    var beside = std.ArrayList([]const geometry.plane.Pt).empty;
    // An edge on the border, with the rounding of its place, is not ground in the tile.
    var inner = tileBox(z, tx, ty);
    inner = .{ .min_x = inner.min_x + 1, .min_y = inner.min_y + 1, .max_x = inner.max_x - 1, .max_y = inner.max_y - 1 };
    for (map.faces, 0..) |face, fslot| {
        if (face.owned.len == 0) continue;
        const ci = face.index;
        const cscl = part.cells[ci].cscl;
        const bb = faceTileBBox(map.bbox[fslot], scale);
        if (!inCover(bb, scale, tx, ty)) continue;

        // Rect-clip the face to the tile FIRST: everything downstream —
        // classify, projection, booleans, memory — is bounded by the tile,
        // never by the face (whole-cell faces at coarse tiers OOM'd a
        // memory-limited device tile by tile).
        const clipped = try faceInBox(ta, face.owned, cb0);
        if (dbg) note("cmp z{d}/{d}/{d} tier{d} ci{d} cscl{d} clippedRings={d} hasTile={}\n", .{ z, tx, ty, map.tier, ci, cscl, clipped.len, ownerHasTile(readers[ci], cscl, z, tx, ty) catch false });
        if (clipped.len == 0) continue; // owns none of this tile
        owned = true;
        if (!(try ownerHasTile(readers[ci], cscl, z, tx, ty))) {
            // Past its own tiles a chart draws the last ones larger, down to the scale where
            // a finer one begins (S-98 edition 3.0.0, E-1.3).
            if (try ownerHasTileDeep(readers[ci], cscl, z, tx, ty, true)) {
                try contribs.append(ta, .{ .ci = @intCast(ci), .region = clipped, .deep = true });
            } else if ((try faceInBox(ta, face.owned, inner)).len == 0) try beside.appendSlice(ta, clipped);
            continue;
        }
        var grid = try geometry.plane.EdgeGrid.init(ta, clipped, tileWidthE7(z));
        defer grid.deinit();
        if (grid.classify(cb0) == .empty) { // owns the whole tile (buffer included)
            verbatim = ci;
        }
        try contribs.append(ta, .{ .ci = @intCast(ci), .region = clipped, .deep = false });
    }

    // Reach ring (spec §2.3, the cross-TILE half): a cell owning ground at this
    // tier — just none in this tile — can still have light sector figures
    // sweeping in, and the bake addressed this tile for exactly that reach
    // (buildTileMap's lightReachTiles ring around the cell's light_bbox). Apply
    // the SAME ring here: consult each such cell's archive and let
    // composeLayers take only its constructed LIGHTS figures, whole.
    // Without this the figures amputate exactly at the composed-tile boundary.
    var reach = std.ArrayList(u32).empty;
    {
        var contributed = try ta.alloc(bool, part.cells.len);
        @memset(contributed, false);
        for (contribs.items) |c| contributed[c.ci] = true;
        var seen = try ta.alloc(bool, part.cells.len);
        @memset(seen, false);
        // The coarser maps have the charts that this one leaves out (plane.Cell.last).
        const first = (@intFromPtr(map) - @intFromPtr(part.maps.ptr)) / @sizeOf(geometry.partition.BandMap);
        for (part.maps[first..]) |m| for (m.faces) |face| {
            if (face.owned.len == 0) continue;
            const ci = face.index;
            if (contributed[ci] or seen[ci]) continue;
            seen[ci] = true;
            const c = part.cells[ci];
            const lb = c.light_bbox orelse continue;
            const r = tile.lightBoxReachTiles(c.light_range_m, z, lb);
            const w_tl = tile.lonLatToWorld(lb[0], lb[3]);
            const w_br = tile.lonLatToWorld(lb[2], lb[1]);
            const fx: f64 = @floatFromInt(tx);
            const fy: f64 = @floatFromInt(ty);
            // The figures go on past 180 degrees, at the other end of the map.
            const near = for ([_]f64{ -scale, 0, scale }) |turn| {
                if (fx + turn + 1.0 > w_tl[0] * scale - r and fx + turn < w_br[0] * scale + r) break true;
            } else false;
            if (!near or fy + 1.0 <= w_tl[1] * scale - r or fy >= w_br[1] * scale + r) continue;
            // Past its own tiles a chart draws the last ones larger, and its lights with them.
            if (!(try ownerHasTileDeep(readers[ci], c.cscl, z, tx, ty, true))) continue;
            try reach.append(ta, @intCast(ci));
        };
    }

    var moves = try signMoves(ta, signs, contribs.items, step, z, tx, ty);

    // Verbatim fast path: only when no reach cell contributes (else the figures
    // must merge, so the tile seam-composes; content-identical for the owner).
    // A tile that gets the overscale pattern is not the tile of the archive.
    if (reach.items.len == 0 and moves.len == 0) if (verbatim) |ci| if (overscaleGate(part, map, ci, z, tx, ty) == 0) {
        if (mode == .gzip_bytes) {
            if (try readers[ci].getGzipped(a, z, tx, ty)) |blob| return .{ .content = .{ .bytes = blob }, .owned = true };
        } else if (try readers[ci].getTile(ta, z, tx, ty)) |raw| return .{ .content = .{ .bytes = try a.dupe(u8, raw) }, .owned = true };
    };
    // Cross-band fill (partial OR whole-tile): whatever ground the governing
    // band leaves bare in THIS tile composes from coarser bands, clipped to
    // exactly the bare region via the exact integer booleans — so the fill can
    // never double-draw over finer-band ground — and served with deep
    // overscale (the paper-chart / ECDIS behaviour, and what the partition
    // docs promise: "the ground is owned by a coarser band, reached by
    // querying that band's map").
    // (fill contributions append into `contribs` with deep=true)
    // The whole residual computation lives in a throwaway arena: the boolean
    // chain's intermediates over hundreds of contributors were ~100 MB per fat
    // tile in the tile arena; only surviving fill regions are copied out.
    var fill_arena = std.heap.ArenaAllocator.init(heap.allocator);
    defer fill_arena.deinit();
    const fa = fill_arena.allocator();
    if (verbatim == null and !no_fill) fill: {
        // The fill exists to hand bare ground to a COARSER band — so first ask
        // whether any coarser cell could take it at all: same face-bbox +
        // deep-tile filters the loop below applies, none of the geometry. At
        // the coarsest populated band (every Great Lakes tile at z4) there are
        // no takers, and the residual chain — hundreds of diff sweeps on a fat
        // tile — was pure discovery cost for an empty answer. No candidates
        // means the block cannot contribute, so skipping it is output-identical.
        var mi: usize = 0;
        while (mi < part.maps.len and &part.maps[mi] != map) mi += 1;
        {
            var any = false;
            var cm = mi + 1;
            outer: while (cm < part.maps.len) : (cm += 1) {
                for (part.maps[cm].faces, 0..) |face, fslot| {
                    if (face.owned.len == 0) continue;
                    const bb = faceTileBBox(part.maps[cm].bbox[fslot], scale);
                    if (!inCover(bb, scale, tx, ty)) continue;
                    if (!(try ownerHasTileDeep(readers[face.index], part.cells[face.index].cscl, z, tx, ty, true))) continue;
                    any = true;
                    break :outer;
                }
            }
            if (!any) break :fill;
        }
        const cb = tileClassifyBox(z, tx, ty);
        const rect = [_]geometry.plane.Pt{
            .{ .x = cb.min_x, .y = cb.min_y }, .{ .x = cb.max_x, .y = cb.min_y },
            .{ .x = cb.max_x, .y = cb.max_y }, .{ .x = cb.min_x, .y = cb.max_y },
            .{ .x = cb.min_x, .y = cb.min_y },
        };
        var residual: [][]geometry.plane.Pt = blk: {
            const rings = try fa.alloc([]geometry.plane.Pt, 1);
            rings[0] = try fa.dupe(geometry.plane.Pt, &rect);
            break :blk rings;
        };
        // Two arenas ping-pong across bands: each band's boolean scratch dies
        // with its arena reset once the surviving residual has moved to the
        // drained side, so the peak is one band of scratch, never the chain.
        var fill_arena2 = std.heap.ArenaAllocator.init(heap.allocator);
        defer fill_arena2.deinit();
        var arenas = [2]*std.heap.ArenaAllocator{ &fill_arena, &fill_arena2 };
        var cur_a: usize = 0;
        // Governing band: its faces are a disjoint partition, so the plain
        // concatenation of the contributor regions is already their even-odd
        // union — ONE diff sweep takes them all out of the residual, where a
        // per-contributor chain re-swept the whole residual hundreds of times
        // on a fat coarse tile.
        if (contribs.items.len != 0 or beside.items.len != 0) {
            const wa = arenas[cur_a].allocator();
            var nrings: usize = beside.items.len;
            for (contribs.items) |c| nrings += c.region.len;
            const all = try wa.alloc([]const geometry.plane.Pt, nrings);
            var ri: usize = 0;
            for (contribs.items) |c| for (c.region) |ring| {
                all[ri] = ring;
                ri += 1;
            };
            @memcpy(all[ri..], beside.items);
            residual = try geometry.boolean.computeOr(wa, residual, all, .diff, residual);
            if (residual.len == 0) break :fill; // governing band covers the whole tile
        }
        var ci_map = mi + 1;
        while (ci_map < part.maps.len and residual.len > 0) : (ci_map += 1) {
            // One band at a time: its faces are disjoint, so every face
            // intersects the SAME band-entry residual (no face can own ground
            // a sibling already took), and the band's regions then leave the
            // residual in a single concatenated diff.
            const wa = arenas[cur_a].allocator();
            var band_rings = std.ArrayList([]const geometry.plane.Pt).empty;
            for (part.maps[ci_map].faces, 0..) |face, fslot| {
                if (face.owned.len == 0) continue;
                const ci = face.index;
                const bb = faceTileBBox(part.maps[ci_map].bbox[fslot], scale);
                if (!inCover(bb, scale, tx, ty)) continue;
                const clipped = try faceInBox(wa, face.owned, cb);
                if (clipped.len == 0) continue;
                if (!(try ownerHasTileDeep(readers[ci], part.cells[ci].cscl, z, tx, ty, true))) {
                    if ((try faceInBox(wa, face.owned, inner)).len == 0) try band_rings.appendSlice(wa, clipped);
                    continue;
                }
                const region = try geometry.boolean.computeOr(wa, clipped, residual, .intersect, clipped);
                if (region.len == 0) continue;
                try band_rings.appendSlice(wa, region);
                // Copy the surviving region OUT of the throwaway arenas.
                const kept = try ta.alloc([]geometry.plane.Pt, region.len);
                for (region, 0..) |ring, ri| kept[ri] = try ta.dupe(geometry.plane.Pt, ring);
                try contribs.append(ta, .{ .ci = @intCast(ci), .region = kept, .deep = true });
            }
            if (band_rings.items.len == 0) continue;
            const next = try geometry.boolean.computeOr(wa, residual, band_rings.items, .diff, residual);
            // Move the surviving residual to the drained arena and drop the
            // band's scratch with this side's reset.
            const other = 1 - cur_a;
            const oa = arenas[other].allocator();
            const moved = try oa.alloc([]geometry.plane.Pt, next.len);
            for (next, 0..) |ring, ri| moved[ri] = try oa.dupe(geometry.plane.Pt, ring);
            _ = arenas[cur_a].reset(.retain_capacity);
            residual = moved;
            cur_a = other;
        }
        if (contribs.items.len > 0) owned = true;
        // A chart that fills ground here brings its figures with it.
        var left: usize = 0;
        for (reach.items) |ci| {
            for (contribs.items) |c| {
                if (c.ci == ci) break;
            } else {
                reach.items[left] = ci;
                left += 1;
            }
        }
        reach.shrinkRetainingCapacity(left);
        moves = try signMoves(ta, signs, contribs.items, step, z, tx, ty);
    }

    if (contribs.items.len == 0 and reach.items.len == 0)
        return .{ .content = .none, .owned = owned };

    // Layers mode composes into the CALLER's allocator (the features ARE the
    // result); byte modes compose into the tile arena, encode, and only the
    // bytes leave. Same features, same order, either way.
    const ra = if (mode == .layers) a else ta;
    for (contribs.items) |*c| c.oscl = overscaleGate(part, map, c.ci, z, tx, ty);
    const layers = (try composeLayers(ra, part, readers, contribs.items, reach.items, moves, step, z, tx, ty, far)) orelse return .{ .content = .none, .owned = owned };
    if (mode == .layers) return .{ .content = .{ .layers = try decodedView(a, layers) }, .owned = true };
    const enc = try mlt.encode(ta, .{ .layers = layers });
    // gzip_bytes → match the archive's stored (gzipped) bytes; raw_bytes → the raw MLT.
    const bytes = if (mode == .gzip_bytes) try pmtiles.StreamWriter.gzipTile(a, enc) else try a.dupe(u8, enc);
    return .{ .content = .{ .bytes = bytes }, .owned = true };
}

/// The outcome of composing one tile: its bytes (null if nothing rendered) and whether the ownership
/// partition says a cell SHOULD render here. `tile == null and owned` = expected-but-empty (a cell
/// owns the ground but produced nothing — transient during a bake, suspect once a bake is done);
/// `tile == null and !owned` = true empty (no cell owns this ground — open ocean, safe to cache).
pub const TileResult = struct { tile: ?[]u8, owned: bool };

/// One composed tile as CONTENT rather than wire bytes: `bytes` is a verbatim
/// owner blob (raw MLT, still to decode — the single-owner fast path has no
/// decoded form to give), `layers` are the composed features themselves,
/// allocated in the caller's allocator. The GPU scene and query paths portray
/// `layers` directly — the same features the byte contract would have encoded,
/// minus the encode/decode round-trip that was ~a fifth of a cold scene build.
pub const TileContent = union(enum) { none, bytes: []u8, layers: []const mvt.DecodedLayer };
pub const TileContentResult = struct { content: TileContent, owned: bool };

/// What form composeTileContent hands back: the archive-matching gzipped MLT,
/// the raw MLT a live server wants, or the decoded layers a renderer wants.
const ContentMode = enum { gzip_bytes, raw_bytes, layers };

/// DecodedLayer views over freshly composed features. Every part and property
/// slice here was allocated by THIS compose call and is unaliased, so shedding
/// the const the builder types carry is sound — the consumer (replay) only
/// reads either way.
fn decodedView(a: std.mem.Allocator, layers: []const mvt.Layer) ![]const mvt.DecodedLayer {
    const out = try a.alloc(mvt.DecodedLayer, layers.len);
    for (layers, 0..) |layer, li| {
        const feats = try a.alloc(mvt.DecodedFeature, layer.features.len);
        for (layer.features, 0..) |f, fi| {
            const parts = try a.alloc([]mvt.Point, f.parts.len);
            for (f.parts, 0..) |part, pi| parts[pi] = @constCast(part);
            feats[fi] = .{ .geom_type = f.geom_type, .parts = parts, .properties = @constCast(f.properties) };
        }
        out[li] = .{ .name = layer.name, .extent = tile.EXTENT, .features = feats };
    }
    return out;
}

/// A resident compositor: the per-cell archives held mmap'd and the ownership partition built once
/// (or loaded from a sidecar), so `serve` composes any tile without a whole-district pass. Open once,
/// serve many, deinit. Only coverage-carrying archives are kept; cell index == reader index. This is
/// the runtime backing for on-demand serving — the batch is for producing a full archive; this is for
/// a camera asking for tiles.
pub const ComposeSource = struct {
    gpa: std.mem.Allocator,
    arena: std.heap.ArenaAllocator, // owns the readers/maps arrays + adapted cells (borrowed by part)
    maps: []const []align(std.heap.page_size_min) const u8,
    readers: []const *pmtiles.Reader,
    /// What the composed charts ARE. A compositor holds one kind: the partition
    /// is common, and everything above it — clip a feature or stack a picture,
    /// portray or not — is not. Set at open and never changed.
    kind: Kind = .vector,
    /// Charts handed to the open that embed no usable coverage, or that their
    /// producer withdrew. They own no
    /// ground, so they are absent from every composed tile, and the open
    /// succeeds without them.
    skipped: u32 = 0,
    // A files-open owns its readers + mmaps (deinit closes them); a charts-open
    // borrows them from the charts, which must outlive this source.
    owns_archives: bool = true,
    part: geometry.partition.Partition,
    /// `maxZoomAt` acceleration, arena-owned, built beside the partition: cell
    /// indices by DESCENDING `reach`, and each cell's cov1 bbox. Both index
    /// `part.cells`. See `maxZoomAt` for why the naive walk was too slow.
    /// The deepest zoom that each chart can serve, for `maxZoomAt`.
    mz_reach: []const u8 = &.{},
    mz_order: []const u32 = &.{},
    mz_bbox: []const [4]i64 = &.{},
    /// A sign for each part of an area that is seen. Null for pictures.
    signs: ?movesigns.Signs = null,
    /// The places of the signs in the last view that a host drew. Under `last_lock`.
    last_signs: ?viewsigns.Last = null,
    last_lock: pmtiles.Lock = .{},
    /// The tiles of the last questions about a place
    asked: asked.Asked = .{},
    /// Cell names aligned with `readers` — diagnostics + partition identity.
    names: []const []const u8 = &.{},
    /// DSID dates aligned with `names` — the other half of the identity the v4
    /// sidecar references faces by.
    dates: []const []const u8 = &.{},
    /// False when any face had to be SWEPT (no sidecar, or one whose ground
    /// partially changed). The C layer uses it to refresh the cache on disk,
    /// so a stale sidecar heals itself instead of costing every open.
    part_loaded: bool = false,
    minz: u8,
    maxz: u8,
    loop_max: u8, // deepest zoom the sources can serve (native windows + one fill-up overscale zoom)
    /// The box of the coverage, [west, south, east, north] in degrees. West is less than
    /// east, and in -180 to 180. Charts over the 180th meridian give an east above 180.
    bounds: [4]f64,

    // A RENDER-layer cache hung off this source for its lifetime — today the per-tile
    // label-candidate memo the view label pass resolves from (render/labelcache.zig).
    // The compositor reads baked archives and nothing else — it sits below the render
    // path as a dependency leaf — so it cannot NAME that type: it holds the slot
    // opaquely and releases it at deinit through the free function the render layer
    // installs alongside it. Set both fields together or neither.
    render_cache: ?*anyopaque = null,
    render_cache_free: ?*const fn (*anyopaque) void = null,

    /// How wide the CONSUMER draws a tile. Complex linestyles are walked into
    /// plain geometry on the way out, and S-101 lays their figures out in
    /// 256-px-per-tile space, so this is what the rhythm is restated in: 256
    /// for that native convention, 512 for the MapLibre style spec's world
    /// tile. It moves spacing only, never stroke width or symbol size.
    ///
    /// Held as a plain number because the compositor sits below the render
    /// path and cannot name what does the walking; the C entry point reads
    /// this and does the work.
    draw_px_per_tile: u32 = 256,

    /// Compose one tile → raw (decompressed) MLT + the ownership flag (gpa-owned bytes; null when
    /// nothing rendered — `owned` then says whether a cell SHOULD have). This is what a live tile
    /// server hands its HTTP layer, which gzips on the wire. Byte-faithful to the batch.
    ///
    /// A RASTER compositor returns an encoded picture here instead — the one
    /// output the two kinds share, and the only one a raster compositor has.
    pub fn tile(self: *ComposeSource, gpa: std.mem.Allocator, z: u8, tx: u32, ty: u32) !TileResult {
        return self.tileAtStep(gpa, self.stepOfLevel(z), z, tx, ty);
    }

    /// The same tile for a view whose scale is in `step` (`viewStep`). The charts that show
    /// go by the scale of the display and not by the level of the tile, so a map that keeps
    /// tiles keeps the step with each one.
    pub fn tileAtStep(self: *ComposeSource, gpa: std.mem.Allocator, step: u8, z: u8, tx: u32, ty: u32) !TileResult {
        if (self.kind == .raster) {
            const memory = heap.Watch.start();
            var counted: heap.Counted = .{ .in = gpa };
            const r = try raster.tile(counted.allocator(), &self.part, self.readers, z, tx, ty);
            errdefer if (r.tile) |t| gpa.free(t);
            try memory.check();
            return .{ .tile = r.tile, .owned = r.owned };
        }
        return composeTileMoved(gpa, &self.part, self.readers, if (self.signs) |*sg| sg else null, step, z, tx, ty, false);
    }

    /// The step of the scale of a view at `zoom`, whose px is 1/256 of a tile of that zoom.
    /// Two views with one step show the same charts. Pictures of paper charts go by the
    /// level, and this is that one.
    pub fn viewStep(self: *const ComposeSource, lat: f64, zoom: f64) u8 {
        const at = if (self.kind == .raster) @import("tiles").tile.viewLevel(zoom) else band.stepOf(band.displayDenom(zoom, lat));
        const map = self.part.mapForZoom(at) orelse return 0;
        return map.tier; // steps with the same charts are one
    }

    /// The step of what a map has on the screen in a view: one that draws the tiles of
    /// `level` by `tile`, or with null one that draws those of the step of the view.
    pub fn stepOnScreen(self: *const ComposeSource, lat: f64, zoom: f64, level: ?u8) u8 {
        return if (level) |l| self.stepOfLevel(@max(@min(l, self.loop_max), self.minz)) else self.viewStep(lat, zoom);
    }

    /// The step for a tile when nobody says the scale of the view: that at which its level
    /// begins, in the middle of the charts, so that all tiles of a level have one.
    pub fn stepOfLevel(self: *const ComposeSource, z: u8) u8 {
        return self.viewStep((self.bounds[1] + self.bounds[3]) / 2, @as(f64, @floatFromInt(z)) + 1);
    }

    /// The same tile as decoded content (see TileContent): what a renderer or
    /// query wants — layers to portray directly, or a verbatim blob to decode.
    /// The signs for the areas of which the view shows only a part, and not their sign
    /// (viewsigns.zig). `z` is the zoom of the tiles of the view, and `step`
    /// that of its scale. `live` is for a host
    /// that draws again and again: a sign then stays while its place is in the view.
    pub fn viewSigns(self: *ComposeSource, a: std.mem.Allocator, view: viewsigns.View, step: u8, z: u8, far: bool, live: bool) ![]const TileSigns {
        const signs = if (self.signs) |*s| s else return &.{};
        const memory = heap.Watch.start();
        if (live) self.last_lock.lock();
        defer if (live) self.last_lock.unlock();
        if (live and self.last_signs == null) self.last_signs = .{ .gpa = self.gpa };
        const last: ?*viewsigns.Last = if (live) &self.last_signs.? else null;
        defer if (last) |l| l.end();
        var out = std.ArrayList(TileSigns).empty;
        var taken = viewsigns.Taken.empty;
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        const rows = ViewRows.make(scratch.allocator(), &self.part, step, ViewRows.bounds(view));
        for (try sampleView(a, &rows, view)) |ci| {
            var source = SignSource{ .a = a, .from = .{ .reader = self.readers[ci] }, .cscl = self.part.cells[ci].cscl, .z = z, .far = far };
            const moves = try viewsigns.find(a, view, try signs.areasOf(ci), try signs.of(ci, step), Ground{ .part = &self.part, .tier = step, .ci = ci, .rows = &rows }, &source, last, ci, &taken);
            try out.appendSlice(a, try source.tiles(a, moves));
        }
        try memory.check();
        return out.items;
    }

    /// The signs of `viewSigns` as one tile for the whole world (0/0/0), in MLT, or null
    /// when the view needs none. A map that draws the tiles by itself shows it as a second
    /// source. It is one tile, so all signs change in one frame. The caller frees it with
    /// `gpa_`.
    pub fn signTile(self: *ComposeSource, gpa_: std.mem.Allocator, view: viewsigns.View, step: u8, z: u8, far: bool) !?[]u8 {
        var arena = std.heap.ArenaAllocator.init(gpa_);
        defer arena.deinit();
        const a = arena.allocator();
        var layers: std.StringArrayHashMapUnmanaged(std.ArrayList(mvt.Feature)) = .empty;
        for (try self.viewSigns(a, view, step, z, far, true)) |t| {
            const at = [2]f64{ @floatFromInt(t.x), @floatFromInt(t.y) };
            const unit = SIGN_EXTENT / @as(f64, @floatFromInt(@as(u64, 1) << @intCast(z)));
            for (t.layers) |l| {
                const got = try layers.getOrPutValue(a, l.name, .empty);
                const size = unit / @as(f64, @floatFromInt(l.extent));
                for (l.features) |f| {
                    const parts = try a.alloc([]const mvt.Point, f.parts.len);
                    for (f.parts, parts) |part, *q| {
                        const points = try a.alloc(mvt.Point, part.len);
                        for (part, points) |p, *n| n.* = .{
                            .x = @intFromFloat(@round(at[0] * unit + @as(f64, @floatFromInt(p.x)) * size)),
                            .y = @intFromFloat(@round(at[1] * unit + @as(f64, @floatFromInt(p.y)) * size)),
                        };
                        q.* = points;
                    }
                    try got.value_ptr.append(a, .{ .geom_type = f.geom_type, .parts = parts, .properties = f.properties });
                }
            }
        }
        if (layers.count() == 0) return null;
        const out = try a.alloc(mvt.Layer, layers.count());
        for (layers.keys(), layers.values(), out) |name, feats, *l| l.* = .{ .name = name, .extent = SIGN_EXTENT, .features = feats.items };
        return try mlt.encode(gpa_, .{ .layers = out });
    }

    /// Everything in the result is allocated in `a`. With `far` false it leaves out the
    /// layers of mvt.FAR when it can, and a verbatim blob still has them.
    pub fn tileContent(self: *ComposeSource, a: std.mem.Allocator, step: u8, z: u8, tx: u32, ty: u32, far: bool) !TileContentResult {
        return composeTileContent(a, &self.part, self.readers, if (self.signs) |*sg| sg else null, step, z, tx, ty, .layers, far);
    }

    /// The complete serving story of ONE point at ONE zoom — printed on every
    /// cursor pick when TILE57_COMPOSE_DEBUG is set, so tapping a hole in the
    /// chart explains the hole: the tile
    /// address, the owner (or NOBODY) at the governing tier and every coarser
    /// one, whether each owner's archive HAS the tile (normal and deep
    /// overscale), and what composeTile actually returns.
    pub fn explainPoint(self: *ComposeSource, gpa_: std.mem.Allocator, lon: f64, lat: f64, zoom: f64, level: ?u8) void {
        // The point comes from the caller. Out of range, there is no story.
        if (!(lon >= -180 and lon <= 180 and lat >= -90 and lat <= 90 and std.math.isFinite(zoom))) return;
        const z = @max(@min(level orelse @import("tiles").tile.viewLevel(zoom), self.loop_max), self.minz);
        const w = @import("tiles").tile.lonLatToWorld(lon, lat);
        const scale: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));
        const tx = worldAxisToTile(w[0], scale);
        const ty = worldAxisToTile(w[1], scale);
        const step = self.stepOnScreen(lat, zoom, level);
        note("tap ({d:.5},{d:.5}) z{d:.2} -> tile {d}/{d}/{d} step {d}\n", .{ lon, lat, zoom, z, tx, ty, step });
        const px: i64 = @intFromFloat(@round(lon * 1e7));
        const py: i64 = @intFromFloat(@round(lat * 1e7));
        var gov = true;
        for (self.part.maps) |*m| {
            if (m.tier > step and gov) continue; // finer than governing: irrelevant
            var owner: ?usize = null;
            for (m.faces) |f| {
                if (f.owned.len == 0) continue;
                if (geometry.boolean.pointInEvenOdd(f.owned, px, py)) {
                    owner = f.index;
                    break;
                }
            }
            if (owner) |ci| {
                const has = ownerHasTileDeep(self.readers[ci], self.part.cells[ci].cscl, z, tx, ty, false) catch false;
                const deep = ownerHasTileDeep(self.readers[ci], self.part.cells[ci].cscl, z, tx, ty, true) catch false;
                const name = if (ci < self.names.len) self.names[ci] else "?";
                note("  tier{d}{s}: owner {s} (1:{d}) hasTile={} deepOverscale={}\n", .{ m.tier, if (gov) " (governing)" else "", name, self.part.cells[ci].cscl, has, deep });
            } else {
                note("  tier{d}{s}: owner NOBODY\n", .{ m.tier, if (gov) " (governing)" else "" });
            }
            gov = false;
        }
        const res = self.tileAtStep(gpa_, step, z, tx, ty) catch {
            note("  composeTile: ERROR\n", .{});
            return;
        };
        if (res.tile) |b| {
            note("  composeTile: {d} bytes (owned={})\n", .{ b.len, res.owned });
            gpa_.free(b);
        } else note("  composeTile: NOTHING (owned={})\n", .{res.owned});
    }

    /// Name, for the log, every cell whose owned face covers tile (z,tx,ty) —
    /// and whether its archive HAS the tile. Called by the scene builder for a
    /// tile that is OWNED yet served nothing: the one line that says which cell
    /// swallowed the ground and why (no tile at this zoom vs clipped-empty).
    /// Capped so an ocean of legitimate empties cannot flood a session.
    pub fn explainEmpty(self: *ComposeSource, step: u8, z: u8, tx: u32, ty: u32) void {
        if (g_explain_count >= 80) return;
        const map = self.part.mapForZoom(step) orelse return;
        const scale: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));
        var spoke = false;
        for (map.faces, 0..) |face, fslot| {
            if (face.owned.len == 0) continue;
            const ci = face.index;
            const bb = faceTileBBox(map.bbox[fslot], scale);
            if (tx < bb.tx0 or tx > bb.tx1 or ty < bb.ty0 or ty > bb.ty1) continue;
            var grid = geometry.plane.EdgeGrid.init(self.gpa, face.owned, tileWidthE7(z)) catch continue;
            defer grid.deinit();
            if (grid.classify(tileClassifyBox(z, tx, ty)) == .full) continue; // owns none of this tile
            g_explain_count += 1;
            spoke = true;
            const has = ownerHasTile(self.readers[ci], self.part.cells[ci].cscl, z, tx, ty) catch false;
            const name = if (ci < self.names.len) self.names[ci] else "?";
            note("empty-owned z{d}/{d}/{d}: {s} (1:{d}, tier{d}) hasTile={}\n", .{ z, tx, ty, name, self.part.cells[ci].cscl, map.tier, has });
        }
        if (spoke) return;
        // NO face owns this tile at this tier — yet some cell's COVERAGE
        // contains its centre: the tier map has a gap where the library has
        // ground. That is a partition defect, and it must not be silent.
        const tb = @import("tiles").tile.tileBoundsLonLat(z, tx, ty);
        const cx: i64 = @intFromFloat(@round((tb[0] + tb[2]) * 0.5 * 1e7));
        const cy: i64 = @intFromFloat(@round((tb[1] + tb[3]) * 0.5 * 1e7));
        for (self.part.cells, 0..) |c, ci| {
            if (!pointInCoverage(cx, cy, c.cov1)) continue;
            g_explain_count += 1;
            const name = if (ci < self.names.len) self.names[ci] else "?";
            note("UNOWNED-GAP z{d}/{d}/{d} (tier{d}): covered by {s} (1:{d}) but owned by NOBODY\n", .{ z, tx, ty, map.tier, name, c.cscl });
            return; // one witness cell is enough
        }
    }
    /// Serialize the resident ownership partition to a sidecar blob (gpa-owned) a later open can
    /// adopt faces from instead of re-sweeping them.
    pub fn serializePartition(self: *ComposeSource, gpa: std.mem.Allocator) ![]u8 {
        const ids = try gpa.alloc(geometry.partition.CellId, self.names.len);
        defer gpa.free(ids);
        for (ids, self.names, self.dates) |*id, n, d| id.* = .{ .name = n, .date = d };
        return geometry.partition.serialize(gpa, &self.part, ids);
    }

    /// The deepest zoom any cell COVERING (lon,lat) can serve — `reach` (its native
    /// window + overscale fill-up). Zooming past this over that ground hits nodata:
    /// a host caps its zoom-in here, per view, instead of at the library-wide max
    /// (which a distant deep chart inflates). Returns loop_max when the point lies
    /// outside every cell's coverage (no cell to restrict against). Coverage points
    /// are lon_e7/lat_e7 (see toPlaneCells), so the test is a plain lon/lat ray cast.
    /// Walked in DESCENDING `reach` (mz_order), so the first covering cell IS the
    /// answer — nothing later can beat it. The bbox (mz_bbox) rejects the rest
    /// without a ray cast: `pointInCoverage` is linear in every ring of every
    /// cell, and a host calling this per frame measured 48% of render-thread CPU
    /// during a pinch on Android. Cells at reach 0 never win (a coarser cell's
    /// fill-up covers them), and descending order means the first is the last.
    /// A longitude is good in each turn of the world: 180.02 is -179.98. A point that
    /// is not finite, or outside of tile.MAX_ABS_LON or lat ±90, covers no chart and
    /// gives loop_max.
    pub fn maxZoomAt(self: *const ComposeSource, lon: f64, lat: f64) u8 {
        if (!(@abs(lon) <= @import("tiles").tile.MAX_ABS_LON and lat >= -90 and lat <= 90)) return self.loop_max;
        const px: i64 = @intFromFloat((lon - 360 * @floor((lon + 180) / 360)) * 1e7);
        const py: i64 = @intFromFloat(lat * 1e7);
        for (self.mz_order) |ci| {
            const deep = self.mz_reach[ci];
            if (deep == 0) break;
            const b = self.mz_bbox[ci];
            if (px < b[0] or px > b[2] or py < b[1] or py > b[3]) continue;
            if (pointInCoverage(px, py, self.part.cells[ci].cov1)) return deep;
        }
        return self.loop_max;
    }
    /// The coarsest compilation scale among the charts that show ground in a view
    /// at zoom `z`, as the denominator, or 0 where no chart shows any. S-52 PresLib
    /// e4.0.0 Part I §10.1.10.1 asks a host for the number of the enlargement, and
    /// this one belongs to the chart in view that is enlarged the most.
    pub fn coarsestScale(self: *const ComposeSource, west: f64, south: f64, east: f64, north: f64, z: u8) i32 {
        return self.part.coarsestScale(west, south, east, north, self.stepOfLevel(z));
    }

    /// The same for a view whose scale is in `step` (`viewStep`).
    pub fn coarsestScaleAtStep(self: *const ComposeSource, west: f64, south: f64, east: f64, north: f64, step: u8) i32 {
        return self.part.coarsestScale(west, south, east, north, step);
    }

    /// The compilation scale of the most detailed chart in a view, as the denominator, or 0
    /// where no chart has ground. A chart that waits (`heldIn`) counts too, so the answer is
    /// the same at each zoom of the display. The view and its places are those of
    /// `coarsestScale`. It reads no tile.
    pub fn finestScale(self: *const ComposeSource, west: f64, south: f64, east: f64, north: f64) i32 {
        const n = 16;
        for ([_]f64{ west, south, east, north }) |v| if (!(@abs(v) <= 360)) return 0;
        const wide = if (east < west) east + 360 - west else east - west;
        if (!(north >= south) or wide < 0 or wide > 360) return 0;
        var xs: [n]i64 = undefined;
        var ys: [n]i64 = undefined;
        for (&xs, &ys, 0..) |*x, *y, i| {
            const part = (@as(f64, @floatFromInt(i)) + 0.5) / n;
            const lon = west + wide * part;
            x.* = @intFromFloat((lon - 360 * @floor((lon + 180) / 360)) * 1e7);
            y.* = @intFromFloat((south + (north - south) * part) * 1e7);
        }
        var finest: i32 = 0;
        // The deepest charts come first, so most of the others end at their scale.
        for (self.mz_order) |ci| {
            const cell = self.part.cells[ci];
            if (cell.cscl <= 0 or (finest > 0 and cell.cscl >= finest)) continue;
            const b = self.mz_bbox[ci];
            if (ys[n - 1] < b[1] or ys[0] > b[3]) continue;
            const has = for (xs) |x| {
                if (x < b[0] or x > b[2]) continue;
                const hit = for (ys) |y| {
                    if (y >= b[1] and y <= b[3] and pointInCoverage(x, y, cell.cov1)) break true;
                } else false;
                if (hit) break true;
            } else false;
            if (has) finest = cell.cscl;
        }
        return finest;
    }

    /// A chart that waits in a view: a place that it covers, its scale, and the zoom, the
    /// level of the tiles, and the step at which it comes on the screen there.
    pub const Held = struct { lon: f64, lat: f64, zoom: f64, level: u8, step: u8, cscl: i32 };

    /// The finer chart that waits in a view, while a wider one is on the screen larger than
    /// its own scale. `box` is [west, south, east, north], `zoom` is the zoom of the view, and
    /// `level` is as in `stepOnScreen`. Null when no chart waits. It reads no tile.
    pub fn heldIn(self: *const ComposeSource, box: [4]f64, zoom: f64, level: ?u8) ?Held {
        for (box) |v| if (!(@abs(v) <= 360)) return null;
        if (!std.math.isFinite(zoom)) return null;
        const step = self.stepOnScreen((box[1] + box[3]) / 2, zoom, level);
        const h = self.part.heldIn(box[0], box[1], box[2], box[3], step, band.displayDenom(zoom, 0)) orelse return null;
        const lat = @as(f64, @floatFromInt(h.y)) / 1e7;
        const at = if (level != null or self.kind == .raster) first: {
            var z: u8 = 0;
            while (z < self.loop_max and self.stepOfLevel(z) < h.zoom) z += 1;
            break :first @as(f64, @floatFromInt(z)) + 1;
        } else band.displayZoom(@floatFromInt(band.scaleOfStep(h.zoom) orelse return null), lat);
        return .{
            .lon = @as(f64, @floatFromInt(h.x)) / 1e7,
            .lat = lat,
            .zoom = at,
            .level = @import("tiles").tile.viewLevel(at),
            .step = h.zoom,
            .cscl = self.part.cells[h.cell].cscl,
        };
    }
    pub fn deinit(self: *ComposeSource) void {
        const gpa = self.gpa;
        if (self.render_cache) |p| {
            if (self.render_cache_free) |f| f(p);
        }
        if (self.signs) |*sg| sg.deinit();
        if (self.last_signs) |*l| l.deinit();
        self.asked.deinit(gpa);
        self.part.deinit();
        if (self.owns_archives) {
            for (self.readers) |rp| rp.deinit();
            for (self.maps) |m| filemap.unmap(m);
        }
        self.arena.deinit();
        gpa.destroy(self);
    }

    /// Open over per-chart PMTiles paths (mmap'd; the chart set is never fully
    /// resident). Null when no archive carries coverage.
    pub const openFiles = openSourceFiles;
    /// Open over already-open charts' archives (everything is BORROWED — the
    /// charts must outlive this source). Null when no archive carries coverage.
    pub const open = openSourceCharts;
    /// The same, over already-open RASTER charts' archives. Ownership resolves
    /// identically — the partition sees only coverage and scale — and the
    /// resulting compositor serves pictures from `tile` and nothing else.
    pub const openRasters = openSourceRasters;
};

/// Which kind of chart a compositor holds. See the module comment: one
/// compositor, one kind.
pub const Kind = enum { vector, raster };

/// What an archive holds, by the tile type it declares. The only thing that
/// decides a chart's kind — never a file name, never an extension.
pub fn kindOf(r: *const pmtiles.Reader) Kind {
    return switch (r.header.tile_type) {
        .png, .jpeg, .webp, .avif => .raster,
        else => .vector,
    };
}

/// Open a resident ComposeSource over per-cell PMTiles at `paths` (mmap'd, so the cell set is never
/// fully resident). If `load_partition` is non-null and valid for this cell set the partition is
/// loaded (no build); else it is built. Returns null if no archive carries coverage, and
/// `error.EachChartCancelled` if the producer withdrew each chart that is left. Free with
/// `ComposeSource.deinit`.
fn openSourceFiles(io: std.Io, gpa: std.mem.Allocator, paths: []const []const u8, load_partition: ?[]const u8) !?*ComposeSource {
    const memory = heap.Watch.start();
    const src = try gpa.create(ComposeSource);
    src.* = .{ .gpa = gpa, .arena = std.heap.ArenaAllocator.init(gpa), .maps = &.{}, .readers = &.{}, .part = undefined, .minz = 0, .maxz = 0, .loop_max = 0, .bounds = .{ 0, 0, 0, 0 } };
    errdefer {
        src.arena.deinit();
        gpa.destroy(src);
    }
    const a = src.arena.allocator();

    // mmap + open each archive; keep only those carrying coverage, so readers/maps/shims stay
    // aligned (cell index == reader index) for composeTile.
    var readers = std.ArrayList(*pmtiles.Reader).empty;
    var maps = std.ArrayList([]align(std.heap.page_size_min) const u8).empty;
    var shims = std.ArrayList(LoadedCov).empty;
    errdefer {
        for (readers.items) |rp| rp.deinit();
        for (maps.items) |m| filemap.unmap(m);
    }
    // A directory names no kind, so the ARCHIVES do: the first one that carries
    // coverage decides, and anything of the other kind is skipped with a line
    // saying so. One compositor holds one kind — a picture archive read as MLT
    // is not a degraded chart, it is nonsense.
    var kind: ?Kind = null;
    var wrong_kind: usize = 0;
    var withdrawn = std.ArrayList(Withdrawn).empty;
    for (paths) |path| {
        var f = std.Io.Dir.cwd().openFile(io, path, .{}) catch continue;
        const st = f.stat(io) catch {
            f.close(io);
            continue;
        };
        const len: usize = @intCast(st.size);
        if (len == 0) {
            f.close(io);
            continue;
        }
        const map = filemap.mapReadonly(f.handle, len) catch {
            f.close(io);
            continue;
        };
        f.close(io);
        const rp = a.create(pmtiles.Reader) catch {
            filemap.unmap(map);
            continue;
        };
        rp.* = pmtiles.Reader.initMapped(gpa, map) catch {
            filemap.unmap(map);
            continue;
        };
        // Metadata JSON text + parser scratch go through gpa and are freed
        // here; only the decoded coverage lands in the compositor's arena.
        const meta = readMetaJson(gpa, rp) orelse {
            rp.deinit();
            filemap.unmap(map);
            continue;
        };
        defer if (rp.header.internal_compression == .gzip) gpa.free(meta);
        const cc = (coverage.decodeFromMetadata(a, gpa, meta) catch null) orelse {
            rp.deinit();
            filemap.unmap(map);
            continue;
        };
        if (cc.cancelled) {
            try withdrawn.append(a, .{ .name = cc.name, .date = cc.date });
            rp.deinit();
            filemap.unmap(map);
            continue;
        }
        const k = kindOf(rp);
        if (kind == null) kind = k;
        if (kind != k) {
            wrong_kind += 1;
            rp.deinit();
            filemap.unmap(map);
            continue;
        }
        try maps.append(a, map);
        try readers.append(a, rp);
        try shims.append(a, .{ .name = cc.name, .date = cc.date, .cscl = cc.cscl, .coverage = cc.cov1, .bounds = covDegBounds(cc), .light_reach = cc.light_reach });
    }
    var kept: usize = 0;
    for (readers.items, maps.items, shims.items) |r, m, s| {
        if (Withdrawn.has(withdrawn.items, s.name, s.date)) {
            r.deinit();
            filemap.unmap(m);
            continue;
        }
        readers.items[kept] = r;
        maps.items[kept] = m;
        shims.items[kept] = s;
        kept += 1;
    }
    readers.shrinkRetainingCapacity(kept);
    maps.shrinkRetainingCapacity(kept);
    shims.shrinkRetainingCapacity(kept);
    noteWithdrawn(withdrawn.items);
    // Not an empty library: a caller must say that the charts are withdrawn.
    if (readers.items.len == 0 and withdrawn.items.len > 0) return error.EachChartCancelled;
    if (readers.items.len == 0) {
        try memory.check();
        src.arena.deinit();
        gpa.destroy(src);
        return null;
    }
    if (wrong_kind > 0) note("compose: {d} archive(s) of the other chart kind skipped (a compositor holds one kind)\n", .{wrong_kind});
    src.kind = kind orelse .vector;
    return try finishOpen(memory, gpa, src, readers.items, maps.items, shims.items, load_partition, true);
}

/// A chart that its producer withdrew. A compositor leaves it out, and each copy of
/// the same chart that is not newer: a library can hold the chart in two folders,
/// with the cancellation in one of them.
const Withdrawn = struct {
    name: []const u8,
    date: []const u8,

    fn has(list: []const Withdrawn, name: []const u8, date: []const u8) bool {
        for (list) |w| {
            if (std.mem.eql(u8, w.name, name) and std.mem.order(u8, date, w.date) != .gt) return true;
        }
        return false;
    }
};

/// One already-open per-cell archive for a compositor to compose over: the archive's
/// PMTiles reader plus the per-cell coverage embedded in its metadata. The compositor
/// BORROWS both — whatever owns them (a chart handle) must outlive the source.
pub const ChartArchive = struct {
    reader: *pmtiles.Reader,
    cov: coverage.ChartCoverage,
};

/// Open a resident ComposeSource over already-open charts' archives. Nothing is
/// opened or mmap'd here and deinit closes none of it: every archive is borrowed,
/// so the charts must OUTLIVE this source. Archives without coverage rings are
/// skipped (they can own no ground); returns null if none carries coverage, and
/// `error.EachChartCancelled` if the producer withdrew each chart that is left.
/// `load_partition` as in `openFiles`.
fn openSourceCharts(gpa: std.mem.Allocator, archives: []const ChartArchive, load_partition: ?[]const u8) !?*ComposeSource {
    return openBorrowed(gpa, archives, load_partition, .vector);
}

/// A compositor over baked RNC archives. Identical to the vector open in every
/// respect the partition can see — which is the point of baking an RNC into the
/// per-chart archive shape: quilting comes free, and only the seam differs.
fn openSourceRasters(gpa: std.mem.Allocator, archives: []const ChartArchive, load_partition: ?[]const u8) !?*ComposeSource {
    return openBorrowed(gpa, archives, load_partition, .raster);
}

fn noteWithdrawn(list: []const Withdrawn) void {
    for (list) |w| note("CHART CANCELLED {s}: the producer withdrew the chart, and the library leaves it out\n", .{w.name});
}

fn openBorrowed(gpa: std.mem.Allocator, archives: []const ChartArchive, load_partition: ?[]const u8, kind: Kind) !?*ComposeSource {
    const memory = heap.Watch.start();
    const src = try gpa.create(ComposeSource);
    src.* = .{ .gpa = gpa, .arena = std.heap.ArenaAllocator.init(gpa), .maps = &.{}, .readers = &.{}, .part = undefined, .minz = 0, .maxz = 0, .loop_max = 0, .bounds = .{ 0, 0, 0, 0 } };
    errdefer {
        src.arena.deinit();
        gpa.destroy(src);
    }
    const a = src.arena.allocator();
    var readers = std.ArrayList(*pmtiles.Reader).empty;
    var shims = std.ArrayList(LoadedCov).empty;
    var withdrawn = std.ArrayList(Withdrawn).empty;
    for (archives) |ar| {
        if (ar.cov.cancelled) try withdrawn.append(a, .{ .name = ar.cov.name, .date = ar.cov.date });
    }
    noteWithdrawn(withdrawn.items);
    for (archives) |ar| {
        // A caller that hands a picture archive to a vector compositor (or the
        // reverse) has made a category error, not a recoverable one: the tiles
        // would be decoded as a format they are not. Say so rather than
        // composing nonsense.
        if (kindOf(ar.reader) != kind) return error.MixedChartKinds;
        if (ar.cov.cov1.len == 0 or ar.cov.cancelled) continue;
        if (Withdrawn.has(withdrawn.items, ar.cov.name, ar.cov.date)) continue;
        try readers.append(a, ar.reader);
        try shims.append(a, .{ .name = ar.cov.name, .date = ar.cov.date, .cscl = ar.cov.cscl, .coverage = ar.cov.cov1, .bounds = covDegBounds(ar.cov), .light_reach = ar.cov.light_reach });
    }
    // Not an empty library: a caller must say that the charts are withdrawn.
    if (readers.items.len == 0 and withdrawn.items.len > 0) return error.EachChartCancelled;
    if (readers.items.len == 0) {
        try memory.check();
        src.arena.deinit();
        gpa.destroy(src);
        return null;
    }
    src.kind = kind;
    return try finishOpen(memory, gpa, src, readers.items, &.{}, shims.items, load_partition, false);
}

// The coverage bbox (integer lon/lat e7) as degree bounds [w, s, e, n].
fn covDegBounds(cc: coverage.ChartCoverage) [4]f64 {
    return .{
        @as(f64, @floatFromInt(cc.bbox[0])) / 1e7, @as(f64, @floatFromInt(cc.bbox[1])) / 1e7,
        @as(f64, @floatFromInt(cc.bbox[2])) / 1e7, @as(f64, @floatFromInt(cc.bbox[3])) / 1e7,
    };
}

// Shared open tail over aligned (readers, shims): build (or load) the ownership
// partition, derive the zoom range + union bounds, and finish `src`. The arrays
// already live in src.arena; on error the caller's errdefer tears down whatever
// it owns per `owns_archives`.
/// Put the cell set in ONE canonical order, whatever order the caller handed the
/// archives over in.
///
/// The ownership tie-break falls back to the order rank, and equal-cscl diff
/// sequences follow it — so cell order is part of the artifact's identity even
/// though the v4 digests deliberately hash (date, name) instead of the rank.
/// Uncanonicalized, the sidecar depended on the CALLER: `tile57 bake` sorted its
/// archive paths, while a host that walked a directory handed them over in
/// readdir order, and the two disagreed — every open rebuilt an identical
/// partition from scratch.
///
/// Sorting on the coverage NAME (the file basename stem — already the ownership
/// tie-break name) rather than on the path makes this independent of the caller's
/// order AND of the directory layout, so a flat `<out>/tiles/*.pmtiles` bake and a
/// host mirroring `d1/`, `d5/` subdirs produce the same key. `date` breaks ties
/// between two archives of the same cell.
///
/// readers/maps/shims are index-aligned (cell index == reader index, relied on by
/// composeTile), so all three are permuted together. maps is empty when the
/// archives are borrowed from open charts.
fn canonicalizeCellOrder(
    gpa: std.mem.Allocator,
    readers: []const *pmtiles.Reader,
    maps: []const []align(std.heap.page_size_min) const u8,
    shims: []const LoadedCov,
) !void {
    const n = shims.len;
    if (n < 2) return;
    // Sort the numbers of the charts, and then move each chart one time. The work
    // must stay near n log n: a folder gives its files in any order, and the world
    // has 50,000 charts. The sort is stable, so equal (name, date) keeps arrival
    // order rather than shuffling.
    const order = try gpa.alloc(u32, n);
    defer gpa.free(order);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.mem.sort(u32, order, shims, struct {
        fn lt(ss: []const LoadedCov, x: u32, y: u32) bool {
            return cellOrderLt(ss[x], ss[y]);
        }
    }.lt);
    // Each copy is made before the first chart moves, so a failed allocation
    // leaves the three arrays as they were.
    const rs = try gpa.dupe(*pmtiles.Reader, readers);
    defer gpa.free(rs);
    const ms = try gpa.dupe([]align(std.heap.page_size_min) const u8, if (maps.len == n) maps else &.{});
    defer gpa.free(ms);
    const ss = try gpa.dupe(LoadedCov, shims);
    defer gpa.free(ss);
    for (order, 0..) |from, to| {
        @constCast(&shims[to]).* = ss[from];
        @constCast(&readers[to]).* = rs[from];
        if (ms.len == n) @constCast(&maps[to]).* = ms[from];
    }
}

/// The comparisons of cellOrderLt, for the test that counts them. Only a test
/// build counts.
var cell_order_compares: usize = 0;

fn cellOrderLt(x: LoadedCov, y: LoadedCov) bool {
    if (builtin.is_test) cell_order_compares += 1;
    return switch (std.mem.order(u8, x.name, y.name)) {
        .lt => true,
        .gt => false,
        .eq => std.mem.order(u8, x.date, y.date) == .lt,
    };
}

/// True when archive `x` serves strictly better than `y` for the SAME cell
/// edition: wider zoom span first (an old bake predating fill-down/fill-up
/// carries a narrower window — the classic stale twin), then more addressed
/// tiles, then more tile bytes. All read from the PMTiles header, so the
/// choice is a property of the archives — never of discovery order.
fn servesBetter(x: *const pmtiles.Reader, y: *const pmtiles.Reader) bool {
    if (x.header.min_zoom != y.header.min_zoom) return x.header.min_zoom < y.header.min_zoom;
    if (x.header.max_zoom != y.header.max_zoom) return x.header.max_zoom > y.header.max_zoom;
    if (x.header.num_addressed_tiles != y.header.num_addressed_tiles) return x.header.num_addressed_tiles > y.header.num_addressed_tiles;
    return x.header.tile_data_length > y.header.tile_data_length;
}

/// Collapse SAME-(name, date) twin archives to ONE — the most capable. Two
/// bakes of one cell edition carry the same DSID name+date (the date is the
/// cell's, not the bake's), so the ownership tie-break cannot order them.
/// Input order must not decide: it comes from the host's directory
/// enumeration, and one library must render the same on every machine. Twins are adjacent after
/// canonicalizeCellOrder; the arrays are compacted in place and the kept
/// length returned. Distinct DATES are NOT collapsed: those are different
/// editions, and the newer-date-first clip order already supersedes cleanly.
fn dedupTwinArchives(
    readers: []const *pmtiles.Reader,
    maps: []const []align(std.heap.page_size_min) const u8,
    shims: []const LoadedCov,
    owns_archives: bool,
) usize {
    const n = shims.len;
    if (n < 2) return n;
    const rs = @constCast(readers);
    const ms = @constCast(maps);
    const ss = @constCast(shims);
    var w: usize = 0;
    var i: usize = 0;
    var dropped: usize = 0;
    while (i < n) {
        var best = i;
        var j = i + 1;
        while (j < n and std.mem.eql(u8, ss[j].name, ss[i].name) and std.mem.eql(u8, ss[j].date, ss[i].date)) : (j += 1) {
            if (servesBetter(rs[j], rs[best])) best = j;
        }
        for (i..j) |k| {
            if (k == best) continue;
            dropped += 1;
            if (owns_archives) {
                rs[k].deinit();
                filemap.unmap(ms[k]);
            }
        }
        rs[w] = rs[best];
        ss[w] = ss[best];
        if (ms.len == n) ms[w] = ms[best];
        w += 1;
        i = j;
    }
    if (dropped > 0) note("compose: {d} twin archive(s) of already-present cell editions dropped (kept the widest-serving)\n", .{dropped});
    return w;
}

fn finishOpen(
    memory: heap.Watch,
    gpa: std.mem.Allocator,
    src: *ComposeSource,
    readers_in: []const *pmtiles.Reader,
    maps_in: []const []align(std.heap.page_size_min) const u8,
    shims_in: []const LoadedCov,
    load_partition: ?[]const u8,
    owns_archives: bool,
) !*ComposeSource {
    const a = src.arena.allocator();
    try canonicalizeCellOrder(gpa, readers_in, maps_in, shims_in);
    const kept = dedupTwinArchives(readers_in, maps_in, shims_in, owns_archives);
    const readers = readers_in[0..kept];
    const maps = if (maps_in.len == shims_in.len) maps_in[0..kept] else maps_in;
    const shims = shims_in[0..kept];
    var minz: u8 = 255;
    var maxz: u8 = 0;
    var ubox = [4]f64{ 1e9, 1e9, -1e9, -1e9 }; // union coverage [w, s, e, n]
    var run: s57.LonRun = .{};
    // The floor is what the archives actually carry (a fill-up bake starts at z0;
    // an archive baked before fill-up starts at its band floor), not the band model.
    for (readers) |rp| minz = @min(minz, rp.header.min_zoom);
    for (shims) |sh| {
        const bz = band.bandZooms(band.bandOf(sh.cscl));
        minz = @min(minz, bz.min);
        maxz = @max(maxz, bz.max);
        run.addBox(sh.bounds[0], sh.bounds[2]);
        ubox[1] = @min(ubox[1], sh.bounds[1]);
        ubox[3] = @max(ubox[3], sh.bounds[3]);
    }

    if (run.ends()) |e| {
        ubox[0] = e[0];
        ubox[2] = e[1];
    }

    // The composition-set facts, printed so a field report never has to be
    // inferred: how many archives, how many DISTINCT cells (adjacent after the
    // canonical name+date sort), how many names carry multiple editions, and
    // how many archives start above z0 (a pre-fill-down bake — such an archive
    // serves nothing at coarse zooms). Names of multi-edition groups follow,
    // capped, so the claim is checkable against the actual files.
    {
        var distinct: usize = 0;
        var multi: usize = 0;
        var floored: usize = 0;
        var i: usize = 0;
        while (i < shims.len) {
            var j = i + 1;
            while (j < shims.len and std.mem.eql(u8, shims[j].name, shims[i].name)) : (j += 1) {}
            distinct += 1;
            if (j - i > 1) {
                multi += 1;
                if (multi <= 12) {
                    note("compose:   editions of {s}:", .{shims[i].name});
                    for (i..j) |k| note(" {s}(z{d}..{d})", .{ shims[k].date, readers[k].header.min_zoom, readers[k].header.max_zoom });
                    note("\n", .{});
                }
            }
            i = j;
        }
        for (readers) |rp| floored += @intFromBool(rp.header.min_zoom > 0);
        note("compose: {d} archives, {d} distinct cells, {d} with multiple editions, {d} archives starting above z0\n", .{ shims.len, distinct, multi, floored });
    }

    const cells = try toPlaneCells(a, shims);
    // How deep each chart can serve. A vector chart's band ladder says; a raster
    // chart's ARCHIVE says, because the KAP bake stops at the sheet's own
    // resolution and no band model can know where that fell.
    const reach = try a.alloc(u8, cells.len);
    for (cells, readers, reach) |*c, rp, *deep| {
        if (src.kind == .raster) {
            // The scales of S-101 are those of a chart with objects. A sheet has the zooms
            // of its band, and past the last one it leaves its ground.
            deep.* = raster.reach(rp);
            c.reach = deep.*;
            c.last = std.math.maxInt(u8);
            c.band_floor = band.bandZooms(band.bandOf(c.cscl)).min;
        } else deep.* = @max(band.reach(c.cscl), rp.header.max_zoom);
    }

    const ids = try a.alloc(geometry.partition.CellId, shims.len);
    for (ids, shims) |*id, sh| id.* = .{ .name = sh.name, .date = sh.date };
    const res = blk: {
        if (load_partition) |bytes| {
            if (geometry.partition.buildIncremental(gpa, cells, ids, bytes)) |r|
                break :blk r
            else |err|
                note("  partition sidecar unusable ({s}); building fresh\n", .{@errorName(err)});
        }
        break :blk try geometry.partition.buildIncremental(gpa, cells, ids, null);
    };
    src.part = res.part;
    errdefer src.part.deinit();
    // The partition borrows `cells` in order, so the index lines up with part.cells.
    const mzi = try buildMaxZoomIndex(a, cells, reach);
    src.mz_reach = reach;
    src.mz_order = mzi.order;
    src.mz_bbox = mzi.bbox;
    // Nothing swept ⇒ the sidecar already IS this partition; anything swept ⇒
    // the C layer refreshes the file so the next open adopts everything.
    src.part_loaded = res.swept == 0;
    note("compose: partition {d} face slots adopted, {d} swept\n", .{ res.adopted, res.swept });
    // Decoder ring for the stats harness's cell[<index>] lines.
    if (std.c.getenv("TILE57_PARTITION_STATS") != null) {
        for (shims, 0..) |sh, i| note("cell[{d}] {s} {s} cscl={d} floor={d} reach={d}\n", .{
            i, sh.name, sh.date, cells[i].cscl, cells[i].band_floor, reach[i],
        });
    }

    const names = try a.alloc([]const u8, shims.len);
    for (shims, 0..) |sh, i| names[i] = sh.name;
    const dates = try a.alloc([]const u8, shims.len);
    for (shims, 0..) |sh, i| dates[i] = sh.date;

    // A RASTER chart's zoom window is the ARCHIVE's, not the band model's: the
    // KAP bake stops at the sheet's own pixel resolution, which is a property of
    // the paper it was scanned from and no compilation scale can predict.
    if (src.kind == .raster) {
        maxz = 0;
        for (readers) |rp| maxz = @max(maxz, rp.header.max_zoom);
    }
    const fill_max = if (src.kind == .raster)
        maxz +| raster.OVERSCALE_DZ
    else
        @min(maxz + band.FILLUP_DZ, band.FILLUP_CEIL);
    src.maps = maps;
    src.readers = readers;
    src.names = names;
    src.dates = dates;
    src.owns_archives = owns_archives;
    src.minz = minz;
    src.maxz = maxz;
    src.loop_max = @max(maxz, fill_max);
    if (src.kind == .vector) src.signs = try movesigns.Signs.init(a, gpa, &src.part, readers, mzi.bbox);
    errdefer if (src.signs) |*sg| sg.deinit();
    src.bounds = ubox;
    try memory.check(); // a chart too few in the library, or its ground without an owner
    return src;
}

// The output-layer slot for a decoded layer name (one of mvt.VECTOR_LAYERS), or null to drop.
fn layerIndex(name: []const u8) ?usize {
    for (mvt.VECTOR_LAYERS, 0..) |ln, i| {
        if (std.mem.eql(u8, ln, name)) return i;
    }
    return null;
}

// Decode a per-cell tile by its stored type (.mlt for our bakes, .mvt otherwise).
fn decodeTile(a: std.mem.Allocator, tt: pmtiles.TileType, raw: []const u8, far: bool) ![]mvt.DecodedLayer {
    return switch (tt) {
        .mlt => mlt.decodeFor(a, raw, far),
        else => mvt.decode(a, raw),
    };
}

// The decoded layers cell `r` contributes at (z,tx,ty): its native tile if it has one, else —
// when z is within the fill-up window just past the cell's band native max — its deepest native
// ancestor tile with the features scaled up into this descendant (overscale). null = nothing
// reachable (below native, or a coarse-only zoom beyond the fill-up window, where the client
// camera + MapLibre overzoom take over). Everything is arena-allocated in `a`.
/// `deep_overscale` widens the ancestor window from the band fill-up (+1 zoom)
/// to DEEP_OVERSCALE_DZ — the cross-BAND compose fallback: where the governing
/// band has no data at all, the best coarser chart serves scaled up (the
/// paper-chart / ECDIS overscale behaviour) instead of a void. So the window goes from the
/// last level of an overview chart to the deepest one that a view has.
const DEEP_OVERSCALE_DZ: u8 = tile.MAX_VIEW_LEVEL - band.bandZooms(.overview).max;

fn ownerTile(a: std.mem.Allocator, r: *pmtiles.Reader, cscl: i32, z: u8, tx: u32, ty: u32, deep_overscale: bool, far: bool) !?[]mvt.DecodedLayer {
    const tt = r.header.tile_type;
    if (try r.getTile(a, z, tx, ty)) |raw| return try decodeTile(a, tt, raw, far);

    const nmax = band.bandZooms(band.bandOf(cscl)).max;
    const max_serve: u8 = if (deep_overscale) nmax +| DEEP_OVERSCALE_DZ else @min(nmax + band.FILLUP_DZ, band.FILLUP_CEIL);
    if (z <= nmax or z > max_serve) return null;
    const shift: u5 = @intCast(z - nmax);
    const anc = (try r.getTile(a, nmax, tx >> shift, ty >> shift)) orelse return null;
    const layers = try decodeTile(a, tt, anc, far);
    scaleUpTile(layers, shift, tx, ty);
    return layers;
}

// Cheap existence mirror of `ownerTile` (directory probes only — no decompress, no decode):
// would it return content for cell `r` at (z,tx,ty)? Must stay in lockstep with it — the
// tile-major compositor's discovery pass uses this to reproduce the compose predicate, and
// the two passes must agree on which tiles compose.
fn ownerHasTile(r: *pmtiles.Reader, cscl: i32, z: u8, tx: u32, ty: u32) !bool {
    return ownerHasTileDeep(r, cscl, z, tx, ty, false);
}
fn ownerHasTileDeep(r: *pmtiles.Reader, cscl: i32, z: u8, tx: u32, ty: u32, deep_overscale: bool) !bool {
    if (try r.hasTile(z, tx, ty)) return true;
    const nmax = band.bandZooms(band.bandOf(cscl)).max;
    const max_serve: u8 = if (deep_overscale) nmax +| DEEP_OVERSCALE_DZ else @min(nmax + band.FILLUP_DZ, band.FILLUP_CEIL);
    if (z <= nmax or z > max_serve) return false;
    const shift: u5 = @intCast(z - nmax);
    return r.hasTile(nmax, tx >> shift, ty >> shift);
}

// Scale an ancestor tile's features up into descendant (tx,ty) — the sub-cell `shift` levels
// finer: pixel (px,py) → (px<<shift − sx·EXTENT, py<<shift − sy·EXTENT), where (sx,sy) is the
// descendant's position in the ancestor's 2^shift grid. Out-of-sub-cell geometry lands outside
// the tile box and is dropped by the later clip-to-owned-face. In place; `shift` is at most
// DEEP_OVERSCALE_DZ, so a coordinate near its tile stays far below 2^30. One far outside
// of its tile ends there.
fn scaleUpTile(layers: []mvt.DecodedLayer, shift: u5, tx: u32, ty: u32) void {
    const E: i64 = tile.EXTENT;
    const far: i64 = 1 << 30;
    const scale: i64 = @as(i64, 1) << @as(u6, shift);
    const mask: u32 = (@as(u32, 1) << shift) - 1;
    const sx: i64 = @intCast(tx & mask);
    const sy: i64 = @intCast(ty & mask);
    for (layers) |layer| for (layer.features) |feat| for (feat.parts) |part| for (part) |*p| {
        p.x = @intCast(std.math.clamp(@as(i64, p.x) * scale - sx * E, -far, far));
        p.y = @intCast(std.math.clamp(@as(i64, p.y) * scale - sy * E, -far, far));
    };
}

/// The part of a tile that lies in its descendant (tx, ty), `shift` levels deeper, as a tile
/// of that level has it: areas and lines to the buffer of the tile, and a point in the one
/// tile that holds it. The result lives in `a` and borrows nothing from `layers`.
pub fn descendantTile(a: std.mem.Allocator, layers: []const mvt.DecodedLayer, shift: u5, tx: u32, ty: u32) ![]mvt.DecodedLayer {
    const E = tile.EXTENT;
    const box = tile.Box.default(E, tile.BUFFER);
    var scratch = std.heap.ArenaAllocator.init(a);
    defer scratch.deinit();
    var copies: Copies = .{ .a = a };
    const out = try a.alloc(mvt.DecodedLayer, layers.len);
    for (layers, out) |layer, *to| {
        var feats = std.ArrayList(mvt.DecodedFeature).empty;
        for (layer.features) |feat| {
            _ = scratch.reset(.retain_capacity);
            const sa = scratch.allocator();
            const parts = try sa.alloc([]mvt.Point, feat.parts.len);
            for (feat.parts, parts) |part, *p| p.* = try sa.dupe(mvt.Point, part);
            var one = [_]mvt.DecodedFeature{.{ .geom_type = feat.geom_type, .parts = parts, .properties = feat.properties }};
            var larger = [_]mvt.DecodedLayer{.{ .name = layer.name, .extent = layer.extent, .features = &one }};
            scaleUpTile(&larger, shift, tx, ty);
            var kept = std.ArrayList([]mvt.Point).empty;
            for (parts) |part| switch (feat.geom_type) {
                .polygon => {
                    const ring = try tile.clipPolygon(sa, part, box);
                    if (ring.len >= 3) try kept.append(a, try a.dupe(mvt.Point, ring));
                },
                .linestring => for (try tile.clipLine(sa, part, box)) |run| try kept.append(a, try a.dupe(mvt.Point, run)),
                .point => {
                    var inside = std.ArrayList(mvt.Point).empty;
                    for (part) |p| if (p.x >= 0 and p.x < E and p.y >= 0 and p.y < E) try inside.append(a, p);
                    if (inside.items.len > 0) try kept.append(a, inside.items);
                },
                .unknown => {},
            };
            if (kept.items.len > 0) try feats.append(a, .{ .geom_type = feat.geom_type, .parts = kept.items, .properties = try copies.props(feat.properties) });
        }
        to.* = .{ .name = try a.dupe(u8, layer.name), .extent = layer.extent, .features = feats.items };
    }
    return out;
}

test "a descendant tile has the areas and lines to its buffer, and each point is in one tile" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ring = [_]mvt.Point{ .{ .x = 0, .y = 0 }, .{ .x = 4096, .y = 0 }, .{ .x = 4096, .y = 4096 }, .{ .x = 0, .y = 4096 }, .{ .x = 0, .y = 0 } };
    var line = [_]mvt.Point{ .{ .x = 0, .y = 2050 }, .{ .x = 4096, .y = 2050 } };
    var at = [_]mvt.Point{.{ .x = 2048, .y = 2050 }};
    var rings = [_][]mvt.Point{&ring};
    var lines = [_][]mvt.Point{&line};
    var points = [_][]mvt.Point{&at};
    var feats = [_]mvt.DecodedFeature{
        .{ .geom_type = .polygon, .parts = &rings, .properties = &.{} },
        .{ .geom_type = .linestring, .parts = &lines, .properties = &.{} },
        .{ .geom_type = .point, .parts = &points, .properties = &.{} },
    };
    const layers = [_]mvt.DecodedLayer{.{ .name = "areas", .extent = 4096, .features = &feats }};
    // 512 times larger, the line and the point are in the tile (256, 256) at y = 1024.
    var with_point: usize = 0;
    for (255..258) |x| for (255..258) |y| {
        const got = (try descendantTile(a, &layers, 9, @intCast(x), @intCast(y)))[0].features;
        try t.expectEqual(mvt.GeomType.polygon, got[0].geom_type);
        for (got[0].parts[0]) |p| try t.expect(@min(p.x, p.y) == -64 and (@max(p.x, p.y) == -64 or @max(p.x, p.y) == 4160) or p.x == 4160 and p.y == 4160);
        try t.expectEqual(@as(usize, if (y != 256) 1 else if (x == 256) 3 else 2), got.len);
        if (y == 256) try t.expectEqualSlices(mvt.Point, &.{ .{ .x = -64, .y = 1024 }, .{ .x = 4160, .y = 1024 } }, got[1].parts[0]);
        if (got.len == 3) {
            with_point += 1;
            try t.expectEqual(mvt.Point{ .x = 0, .y = 1024 }, got[2].parts[0][0]);
        }
    };
    try t.expectEqual(@as(usize, 1), with_point);
    try t.expectEqual(mvt.Point{ .x = 2048, .y = 2050 }, at[0]);
}

// Re-orient each polygon feature's rings (the sole MVT winding authority). Non-area features
// pass through; the input `properties` are borrowed unchanged (display_priority et al. survive).
// A polygon whose rings enclose no area is dropped.
fn orientPolys(a: std.mem.Allocator, feats: []const mvt.Feature) ![]const mvt.Feature {
    var out = try std.ArrayList(mvt.Feature).initCapacity(a, feats.len);
    for (feats) |f| {
        if (f.geom_type != .polygon) {
            out.appendAssumeCapacity(f);
            continue;
        }
        const parts = try mvt.orientAreaRings(a, f.parts);
        if (parts.len == 0) continue;
        out.appendAssumeCapacity(.{ .id = f.id, .geom_type = .polygon, .parts = parts, .properties = f.properties });
    }
    return out.items;
}

// The metadata JSON of an archive (decompressed), borrowed from the reader (or `a` if gzipped),
// or null if absent/unreadable.
fn readMetaJson(a: std.mem.Allocator, r: *pmtiles.Reader) ?[]const u8 {
    const meta = (r.metadataJson(a) catch return null) orelse return null;
    return meta.text;
}

// A one-tile in-memory archive carrying `feats` in `point_symbols` at (z,tx,ty) —
// the fixture the SCAMIN passthrough test composes over. gpa-owned bytes.
fn testArchiveBytes(gpa: std.mem.Allocator, z: u8, tx: u32, ty: u32, feats: []const mvt.Feature) ![]u8 {
    const layers = [_]mvt.Layer{.{ .name = "point_symbols", .features = feats }};
    const enc = try mlt.encode(gpa, .{ .layers = &layers });
    defer gpa.free(enc);
    var w = pmtiles.StreamWriter.init(gpa);
    defer w.deinit();
    try w.add(z, tx, ty, enc);
    return w.finishBytes(.{ .tile_type = .mlt });
}

// A rectangular CATCOV=1 coverage feature (one ring) over [w,s]..[e,n] degrees.
fn testCovRect(a: std.mem.Allocator, w: f64, s: f64, e: f64, n: f64) ![]const []const []const s57.LonLat {
    const ring = try a.alloc(s57.LonLat, 5);
    const corners = [5][2]f64{ .{ w, s }, .{ e, s }, .{ e, n }, .{ w, n }, .{ w, s } };
    for (corners, 0..) |c, i| ring[i] = .{
        .lon_e7 = @intFromFloat(@round(c[0] * 1e7)),
        .lat_e7 = @intFromFloat(@round(c[1] * 1e7)),
    };
    const rings = try a.alloc([]const s57.LonLat, 1);
    rings[0] = ring;
    const feat = try a.alloc([]const []const s57.LonLat, 1);
    feat[0] = rings;
    return feat;
}

// A composed tile must carry the per-feature `scamin` property through UNCHANGED.
// SCAMIN is a plain per-feature MVT/MLT property (scene.zig emits it; replay.zig
// reads it back as FeatureMeta.scamin), NOT something encoded in the layer name —
// the scamin BUCKET layers are folded into the base layers at emit, so the layer
// name carries nothing and the property is the only channel. The compositor is
// therefore only correct if decode -> clip -> re-encode is property-transparent:
// drop it and every scale-based thinning downstream (geometry cull AND label
// declutter, which gates candidates on it before the collision pool) silently
// stops working, with no error anywhere. Two cells split this tile, so the
// VERBATIM byte-copy fast path cannot fire and the real seam path runs.
test {
    _ = boundary;
    _ = clip;
    _ = movesigns;
    _ = viewsigns;
    _ = raster;
}

/// Fails one allocation and gives all others.
const FailsOnce = struct {
    at: usize,
    count: usize = 0,

    fn allocator(self: *FailsOnce) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = std.mem.Allocator.noResize, .remap = std.mem.Allocator.noRemap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const self: *FailsOnce = @ptrCast(@alignCast(ctx));
        defer self.count += 1;
        return if (self.count == self.at) null else std.testing.allocator.rawAlloc(len, alignment, ret);
    }

    fn free(_: *anyopaque, block: []u8, alignment: std.mem.Alignment, ret: usize) void {
        std.testing.allocator.rawFree(block, alignment, ret);
    }
};

test "composeTile carries per-feature SCAMIN through the seam clip + re-encode" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    const z: u8 = 13; // harbor band (cscl 20k) native window is z13..16
    const tx: u32 = 2355;
    const ty: u32 = 3131;
    const cscl: i32 = 20_000;

    // The tile's ground box, and its mid meridian: cell A owns the west half,
    // cell B the east. Mercator x is linear in lon, so a tile-pixel x of 1000 /
    // 3000 (of EXTENT 4096) lands west / east of the split.
    const tb = tile.tileBoundsLonLat(z, tx, ty); // [min_lon, min_lat, max_lon, max_lat]
    const mid_lon = (tb[0] + tb[2]) / 2;
    const pad = (tb[3] - tb[1]) * 0.25; // latitude margin so the faces span the tile

    // One point per cell, each well inside its owner's half, each carrying a
    // DISTINCT scamin the assertions below match by geometry.
    const west_pt = [_]mvt.Point{.{ .x = 1000, .y = 2000 }};
    const east_pt = [_]mvt.Point{.{ .x = 3000, .y = 2000 }};
    const west_parts = [_][]const mvt.Point{&west_pt};
    const east_parts = [_][]const mvt.Point{&east_pt};
    const west_props = [_]mvt.Prop{
        .{ .key = "class", .value = .{ .string = "BOYLAT" } },
        .{ .key = "scamin", .value = .{ .int = 22_000 } },
    };
    const east_props = [_]mvt.Prop{
        .{ .key = "class", .value = .{ .string = "BCNLAT" } },
        .{ .key = "scamin", .value = .{ .int = 45_000 } },
    };
    const west_feat = [_]mvt.Feature{.{ .geom_type = .point, .parts = &west_parts, .properties = &west_props }};
    const east_feat = [_]mvt.Feature{.{ .geom_type = .point, .parts = &east_parts, .properties = &east_props }};

    const arc_w = try testArchiveBytes(gpa, z, tx, ty, &west_feat);
    defer gpa.free(arc_w);
    const arc_e = try testArchiveBytes(gpa, z, tx, ty, &east_feat);
    defer gpa.free(arc_e);

    var rd_w = try pmtiles.Reader.init(gpa, arc_w);
    defer rd_w.deinit();
    var rd_e = try pmtiles.Reader.init(gpa, arc_e);
    defer rd_e.deinit();
    const readers = [_]*pmtiles.Reader{ &rd_w, &rd_e };

    const loaded = [_]LoadedCov{
        .{
            .name = "TESTW",
            .date = "20240101",
            .cscl = cscl,
            .coverage = try testCovRect(a, tb[0], tb[1] - pad, mid_lon, tb[3] + pad),
            .bounds = .{ tb[0], tb[1] - pad, mid_lon, tb[3] + pad },
        },
        .{
            .name = "TESTE",
            .date = "20240101",
            .cscl = cscl,
            .coverage = try testCovRect(a, mid_lon, tb[1] - pad, tb[2], tb[3] + pad),
            .bounds = .{ mid_lon, tb[1] - pad, tb[2], tb[3] + pad },
        },
    };
    const cells = try toPlaneCells(a, &loaded);
    var part = try geometry.partition.build(gpa, cells);
    defer part.deinit();

    const res = try composeTile(gpa, &part, &readers, band.LAST_STEP, z, tx, ty, false);
    const bytes = res.tile orelse return error.NothingComposed;
    defer gpa.free(bytes);
    try std.testing.expect(res.owned);

    // The allocator of a caller that fails once: an error, and never a chart less.
    var n: usize = 0;
    while (true) : (n += 1) {
        var once: FailsOnce = .{ .at = n };
        const got = composeTile(once.allocator(), &part, &readers, band.LAST_STEP, z, tx, ty, false) catch |e| {
            try std.testing.expectEqual(error.OutOfMemory, e);
            continue;
        };
        defer gpa.free(got.tile.?);
        try std.testing.expectEqualSlices(u8, bytes, got.tile.?);
        if (once.count <= n) break;
    }
    try std.testing.expect(n > 5);

    // Both cells' points must be in the composed tile, each still carrying ITS
    // OWN scamin — the property survives the clip AND the concat/re-encode.
    const out = try mlt.decode(a, bytes);
    var seen_west = false;
    var seen_east = false;
    for (out) |layer| {
        if (!std.mem.eql(u8, layer.name, "point_symbols")) continue;
        for (layer.features) |f| {
            try std.testing.expect(f.parts.len == 1 and f.parts[0].len == 1);
            const sc = propInt(f.properties, "scamin") orelse return error.ScaminDropped;
            if (f.parts[0][0].x == 1000) {
                try std.testing.expectEqual(@as(i64, 22_000), sc);
                seen_west = true;
            } else if (f.parts[0][0].x == 3000) {
                try std.testing.expectEqual(@as(i64, 45_000), sc);
                seen_east = true;
            }
        }
    }
    try std.testing.expect(seen_west);
    try std.testing.expect(seen_east);
}

test "a composed tile has the overscale pattern on the coarser ground near a finer chart" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    // The west half of tile (2355, 3131) is a harbor chart of 1:12,000. A chart of
    // 1:45,000 has the ground from there to 50 tiles east. At zoom 13 a display
    // goes to 1:13,000 here, so the coarse chart gets to more than twice its scale.
    const z: u8 = 13;
    const ty: u32 = 3131;

    const pt = [_]mvt.Point{.{ .x = 3000, .y = 2000 }};
    const west_pt = [_]mvt.Point{.{ .x = 1000, .y = 2000 }};
    const props = [_]mvt.Prop{.{ .key = "class", .value = .{ .string = "BOYLAT" } }};
    const coarse_feat = [_]mvt.Feature{.{ .geom_type = .point, .parts = &.{&pt}, .properties = &props }};
    const fine_feat = [_]mvt.Feature{.{ .geom_type = .point, .parts = &.{&west_pt}, .properties = &props }};

    const Case = struct { tx: u32 = 2355, dx: u32, scales: [2]i32, pattern: bool };
    for ([_]Case{
        // The tile with both charts, and a tile of the coarse chart 3 tiles away:
        // both are on one display.
        .{ .dx = 0, .scales = .{ 12_000, 45_000 }, .pattern = true },
        .{ .dx = 3, .scales = .{ 12_000, 45_000 }, .pattern = true },
        // A display of 3,840 pixels, with tiles of 181 pixels.
        .{ .dx = 21, .scales = .{ 12_000, 45_000 }, .pattern = true },
        // The harbor is at the east end of the map, and the coarse chart goes on
        // past 180 degrees, at the west end.
        .{ .tx = 8191, .dx = 2, .scales = .{ 12_000, 45_000 }, .pattern = true },
        // Too far away for one display.
        .{ .dx = 40, .scales = .{ 12_000, 45_000 }, .pattern = false },
        // No chart is coarser than the other one.
        .{ .dx = 0, .scales = .{ 45_000, 45_000 }, .pattern = false },
        // One purpose, and a small difference in scale.
        .{ .dx = 0, .scales = .{ 40_000, 45_000 }, .pattern = false },
    }) |c| {
        const tx = c.tx;
        const cx = (tx + c.dx) % 8192;
        const tb = tile.tileBoundsLonLat(z, tx, ty);
        const mid_lon = (tb[0] + tb[2]) / 2;
        const pad = (tb[3] - tb[1]) * 0.25;
        const west_lon = if (cx < tx) -180 else mid_lon;
        const east_lon = tile.tileBoundsLonLat(z, if (cx < tx) 10 else tx + 50, ty)[2];
        const arc_f = try testArchiveBytes(gpa, z, tx, ty, &fine_feat);
        defer gpa.free(arc_f);
        const arc_c = try testArchiveBytes(gpa, z, cx, ty, &coarse_feat);
        defer gpa.free(arc_c);
        var rd_f = try pmtiles.Reader.init(gpa, arc_f);
        defer rd_f.deinit();
        var rd_c = try pmtiles.Reader.init(gpa, arc_c);
        defer rd_c.deinit();
        const readers = [_]*pmtiles.Reader{ &rd_f, &rd_c };
        const loaded = [_]LoadedCov{
            .{
                .name = "FINE",
                .date = "20240101",
                .cscl = c.scales[0],
                .coverage = try testCovRect(a, tb[0], tb[1] - pad, mid_lon, tb[3] + pad),
                .bounds = .{ tb[0], tb[1] - pad, mid_lon, tb[3] + pad },
            },
            .{
                .name = "COARSE",
                .date = "20240101",
                .cscl = c.scales[1],
                .coverage = try testCovRect(a, west_lon, tb[1] - pad, east_lon, tb[3] + pad),
                .bounds = .{ west_lon, tb[1] - pad, east_lon, tb[3] + pad },
            },
        };
        const cells = try toPlaneCells(a, &loaded);
        var part = try geometry.partition.build(gpa, cells);
        defer part.deinit();

        const res = try composeTile(gpa, &part, &readers, band.LAST_STEP, z, cx, ty, false);
        const bytes = res.tile orelse return error.NothingComposed;
        defer gpa.free(bytes);
        var found: usize = 0;
        for (try mlt.decode(a, bytes)) |layer| {
            if (!std.mem.eql(u8, layer.name, "area_patterns")) continue;
            for (layer.features) |f| {
                found += 1;
                try std.testing.expectEqual(@as(?i64, 22_500), propInt(f.properties, "oscl"));
                try std.testing.expectEqual(@as(?i64, 21030), propInt(f.properties, "vg"));
                // Only the ground of the coarse chart: x starts at the middle of
                // the first tile, and at the edge of each other one.
                const west: i32 = if (c.dx == 0) tile.EXTENT / 2 - 1 else -@as(i32, tile.BUFFER);
                for (f.parts) |ring| for (ring) |p| try std.testing.expect(p.x >= west);
            }
        }
        try std.testing.expectEqual(@as(usize, @intFromBool(c.pattern)), found);
    }
}

test "a line shows where the purpose of the charts changes, and not over a better chart" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const z: u8 = 13;
    const tx: u32 = 2355;
    const ty: u32 = 3131;
    const tb = tile.tileBoundsLonLat(z, tx, ty);
    const w = tb[2] - tb[0];
    const h = tb[3] - tb[1];
    const mid = tb[0] + w / 2;
    const pt = [_]mvt.Point{.{ .x = 2048, .y = 2000 }};
    const feat = [_]mvt.Feature{.{ .geom_type = .point, .parts = &.{&pt}, .properties = &.{.{ .key = "class", .value = .{ .string = "BOYLAT" } }} }};
    const arc = try testArchiveBytes(gpa, z, tx, ty, &feat);
    defer gpa.free(arc);
    var rds: [2]pmtiles.Reader = undefined;
    for (&rds) |*r| r.* = try pmtiles.Reader.init(gpa, arc);
    defer for (&rds) |*r| r.deinit();

    const Case = struct { names: [2][]const u8, scales: [2]i32 = .{ 12_000, 45_000 }, line: bool };
    for ([_]Case{
        .{ .names = .{ "US5AAAAA", "US4AAAAA" }, .line = true },
        // A large step of the scale, and the same purpose.
        .{ .names = .{ "US5AAAAA", "US5BBBBB" }, .line = false },
        // Two steps of S-98, for two charts of S-101, and then four.
        .{ .names = .{ "101AA005AAAAA", "101AA004AAAAA" }, .line = false },
        .{ .names = .{ "101AA005AAAAA", "101AA004AAAAA" }, .scales = .{ 4_000, 45_000 }, .line = true },
    }) |c| {
        // The fine chart has the ground west of the middle. The coarse one covers all,
        // so its own limit in the west lies under the fine one.
        const loaded = [_]LoadedCov{
            .{ .name = c.names[0], .date = "20240101", .cscl = c.scales[0], .coverage = try testCovRect(a, tb[0] - w, tb[1] - h, mid, tb[3] + h), .bounds = .{ tb[0] - w, tb[1] - h, mid, tb[3] + h } },
            .{ .name = c.names[1], .date = "20240101", .cscl = c.scales[1], .coverage = try testCovRect(a, tb[0] + w / 4, tb[1] - h, tb[2] + w, tb[3] + h), .bounds = .{ tb[0] + w / 4, tb[1] - h, tb[2] + w, tb[3] + h } },
        };
        const cells = try toPlaneCells(a, &loaded);
        // Both charts have a tile here, whatever their band is.
        for (cells) |*cell| cell.band_floor = 0;
        var part = try geometry.partition.build(gpa, cells);
        defer part.deinit();
        const res = try composeTile(gpa, &part, &.{ &rds[0], &rds[1] }, band.LAST_STEP, z, tx, ty, false);
        const bytes = res.tile orelse return error.NothingComposed;
        defer gpa.free(bytes);
        var found: usize = 0;
        for (try mlt.decode(a, bytes)) |layer| {
            if (!std.mem.eql(u8, layer.name, "lines")) continue;
            for (layer.features) |f| {
                found += 1;
                try std.testing.expectEqual(@as(?i64, 21030), propInt(f.properties, "vg"));
                try std.testing.expectEqual(1, f.parts.len);
                // From one end of the tile to the other, at its middle alone.
                for (f.parts[0]) |p| try std.testing.expect(@abs(p.x - 2048) <= 1);
                const ys = [_]i32{ f.parts[0][0].y, f.parts[0][f.parts[0].len - 1].y };
                try std.testing.expect(@min(ys[0], ys[1]) <= 0 and @max(ys[0], ys[1]) >= tile.EXTENT);
            }
        }
        try std.testing.expectEqual(@as(usize, @intFromBool(c.line)), found);
    }
}

test "a light figure follows its light through a compose" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const z: u8 = 13;
    const tx: u32 = 2355;
    const ty: u32 = 3131;
    const cscl: i32 = 20_000;
    const tb = tile.tileBoundsLonLat(z, tx, ty);
    const w = tb[2] - tb[0];
    const h = tb[3] - tb[1];
    const mid = tb[0] + w / 2;

    // Each chart says that it has a light at each of these places. The west
    // chart has the ground up to the middle of the tile, and the east chart
    // has the rest of it and the next tile.
    const places = [_]mvt.Point{ .{ .x = 1000, .y = 2000 }, .{ .x = 3000, .y = 2000 }, .{ .x = -300, .y = 2000 }, .{ .x = 4400, .y = 2000 }, .{ .x = 9000, .y = 2000 } };
    var arcs: [2][]u8 = undefined;
    for (&arcs, [_]i64{ 1, 2 }) |*arc, id| {
        const props = try a.dupe(mvt.Prop, &.{ .{ .key = "class", .value = .{ .string = "LIGHTS" } }, .{ .key = "id", .value = .{ .int = id } } });
        const feats = try a.alloc(mvt.Feature, places.len);
        for (feats, places) |*f, p| f.* = .{ .geom_type = .point, .parts = try a.dupe([]const mvt.Point, &.{try a.dupe(mvt.Point, &.{p})}), .properties = props };
        const enc = try mlt.encode(a, .{ .layers = &.{.{ .name = "light_figures", .features = feats }} });
        var sw = pmtiles.StreamWriter.init(a);
        try sw.add(z, tx, ty, enc);
        arc.* = try sw.finishBytes(.{ .tile_type = .mlt });
    }
    var rd_w = try pmtiles.Reader.init(gpa, arcs[0]);
    defer rd_w.deinit();
    var rd_e = try pmtiles.Reader.init(gpa, arcs[1]);
    defer rd_e.deinit();
    const loaded = [_]LoadedCov{
        .{ .name = "TESTW", .date = "20240101", .cscl = cscl, .coverage = try testCovRect(a, tb[0] - w, tb[1] - h, mid, tb[3] + h), .bounds = .{ tb[0] - w, tb[1] - h, mid, tb[3] + h } },
        .{ .name = "TESTE", .date = "20240101", .cscl = cscl, .coverage = try testCovRect(a, mid, tb[1] - h, tb[2] + 2 * w, tb[3] + h), .bounds = .{ mid, tb[1] - h, tb[2] + 2 * w, tb[3] + h } },
    };
    const cells = try toPlaneCells(a, &loaded);
    var part = try geometry.partition.build(gpa, cells);
    defer part.deinit();

    const res = try composeTile(gpa, &part, &.{ &rd_w, &rd_e }, band.LAST_STEP, z, tx, ty, false);
    const bytes = res.tile orelse return error.NothingComposed;
    defer gpa.free(bytes);
    // One figure for each light, from the chart that shows its ground. The
    // light that is two tiles away has none here.
    var got = std.AutoArrayHashMapUnmanaged(i32, i64).empty;
    for (try mlt.decode(a, bytes)) |layer| for (layer.features) |f| {
        try std.testing.expectEqualStrings("light_figures", layer.name);
        try got.putNoClobber(a, f.parts[0][0].x, propInt(f.properties, "id").?);
    };
    try std.testing.expectEqual(@as(usize, 4), got.count());
    for ([_]i32{ 1000, 3000, -300, 4400 }, [_]i64{ 1, 2, 1, 2 }) |x, id| try std.testing.expectEqual(id, got.get(x));
}

test "maxZoomAt: indexed walk matches the exhaustive one" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    // A square ring [x0,x0+w] x [y0,y0+w] as one single-ring coverage feature.
    const sq = struct {
        fn f(al: std.mem.Allocator, x0: i64, y0: i64, w: i64) ![]const geometry.plane.Poly {
            const P = geometry.plane.Pt;
            const ring = try al.dupe(P, &.{
                .{ .x = x0, .y = y0 },         .{ .x = x0 + w, .y = y0 },
                .{ .x = x0 + w, .y = y0 + w }, .{ .x = x0, .y = y0 + w },
            });
            const rings = try al.dupe([]const P, &.{ring});
            return try al.dupe(geometry.plane.Poly, &.{rings});
        }
    }.f;

    // Overlapping cells of differing reach, deliberately NOT in reach order, plus
    // a degenerate one (2-point ring: the ray cast skips it, so must the bbox).
    const cells = try a.dupe(geometry.plane.Cell, &.{
        .{ .cscl = 1, .band_floor = 0, .order = 0, .cov1 = try sq(a, 0, 0, 100_000) },
        .{ .cscl = 2, .band_floor = 0, .order = 1, .cov1 = try sq(a, 20_000, 20_000, 30_000) },
        .{ .cscl = 3, .band_floor = 0, .order = 2, .cov1 = try sq(a, 10_000, 10_000, 80_000) },
        .{ .cscl = 4, .band_floor = 0, .order = 3, .cov1 = try sq(a, 0, 0, 100_000) },
        .{ .cscl = 5, .band_floor = 0, .order = 4, .cov1 = &.{} },
    });

    const reach = [_]u8{ 9, 14, 11, 0, 20 };
    const mzi = try buildMaxZoomIndex(a, cells, &reach);
    var src: ComposeSource = .{
        .gpa = gpa,
        .arena = std.heap.ArenaAllocator.init(gpa),
        .maps = &.{},
        .readers = &.{},
        .part = .{ .gpa = gpa, .cells = cells, .tiers = &.{}, .maps = &.{} },
        .mz_reach = &reach,
        .mz_order = mzi.order,
        .mz_bbox = mzi.bbox,
        .minz = 0,
        .maxz = 0,
        .loop_max = 7,
        .bounds = .{ 0, 0, 0, 0 },
    };
    defer src.arena.deinit();

    // The pre-index implementation, kept here as the oracle.
    const exhaustive = struct {
        fn f(s: *const ComposeSource, px: i64, py: i64) u8 {
            var best: u8 = 0;
            for (s.part.cells, s.mz_reach) |c, deep| {
                if (deep <= best) continue;
                if (pointInCoverage(px, py, c.cov1)) best = deep;
            }
            return if (best == 0) s.loop_max else best;
        }
    }.f;

    // Deepest cell, mid cell, coarse-only ground, and off-coverage (-> loop_max).
    const probes = [_][2]i64{
        .{ 30_000, 30_000 }, .{ 60_000, 60_000 },   .{ 5_000, 5_000 },
        .{ 95_000, 95_000 }, .{ 200_000, 200_000 }, .{ -5_000, 50_000 },
    };
    for (probes) |p| {
        const lon = @as(f64, @floatFromInt(p[0])) / 1e7;
        const lat = @as(f64, @floatFromInt(p[1])) / 1e7;
        try std.testing.expectEqual(exhaustive(&src, p[0], p[1]), src.maxZoomAt(lon, lat));
    }
    try std.testing.expectEqual(@as(u8, 14), src.maxZoomAt(3e-3, 3e-3)); // inside the reach-14 square
    try std.testing.expectEqual(@as(u8, 7), src.maxZoomAt(2e-2, 2e-2)); // outside every cell -> loop_max
}

// The integer value of `key` on a decoded feature, or null if absent.
fn propInt(props: []const mvt.Prop, key: []const u8) ?i64 {
    for (props) |p| if (std.mem.eql(u8, p.key, key)) return switch (p.value) {
        .int => |v| v,
        // A uint past i64 reads as absent: the properties come from the tile.
        .uint => |v| @import("tiles").numcast.intCast(i64, v),
        else => null,
    };
    return null;
}

test "canonicalizeCellOrder: the work stays near n log n, and the charts stay aligned" {
    const gpa = std.testing.allocator;
    const n = 4096;
    const Order = enum { sorted, reversed, mixed };
    const page = try gpa.alignedAlloc(u8, .fromByteUnits(std.heap.page_size_min), n);
    defer gpa.free(page);
    const names = try gpa.alloc([8]u8, n);
    defer gpa.free(names);
    const readers = try gpa.alloc(pmtiles.Reader, n);
    defer gpa.free(readers);
    const rs = try gpa.alloc(*pmtiles.Reader, n);
    defer gpa.free(rs);
    const ms = try gpa.alloc([]align(std.heap.page_size_min) const u8, n);
    defer gpa.free(ms);
    const ss = try gpa.alloc(LoadedCov, n);
    defer gpa.free(ss);

    for ([_]Order{ .sorted, .reversed, .mixed }) |arrival| for ([_]bool{ true, false }) |owned| {
        for (0..n) |i| {
            const id = switch (arrival) {
                .sorted => i,
                .reversed => n - 1 - i,
                .mixed => i * 1021 % n,
            };
            // Four charts have one name: two dates, and two copies of each date.
            _ = try std.fmt.bufPrint(&names[i], "US5{d:0>5}", .{id / 4});
            ss[i] = .{
                .name = &names[i],
                .date = if (id % 2 == 0) "20250101" else "20240101",
                .cscl = @intCast(i), // the number at arrival
                .coverage = &.{},
                .bounds = .{ 0, 0, 0, 0 },
            };
            rs[i] = &readers[i];
            ms[i] = page[0..i];
        }
        cell_order_compares = 0;
        try canonicalizeCellOrder(gpa, rs, if (owned) ms else &.{}, ss);
        // n log2 n is 49,152 here. A sort that compares each chart with each
        // earlier one takes up to 8,386,560.
        // The sort of a debug build asks each comparison two times, to check
        // the order.
        const asks: usize = if (builtin.mode == .debug) 2 else 1;
        try std.testing.expect(cell_order_compares <= asks * 2 * n * @as(usize, std.math.log2_int(usize, n)));

        for (ss, rs, ms, 0..) |s, r, m, i| {
            const at: usize = @intCast(s.cscl);
            try std.testing.expectEqual(&readers[at], r);
            try std.testing.expectEqual(if (owned) at else i, m.len);
            if (i == 0) continue;
            const p = ss[i - 1];
            try std.testing.expect(!cellOrderLt(s, p));
            // Two copies of one chart keep the order of their arrival.
            if (!cellOrderLt(p, s)) try std.testing.expect(p.cscl < s.cscl);
        }
    };
}

test "worldAxisToTile keeps NaN and infinity on the grid" {
    try std.testing.expectEqual(@as(u32, 0), worldAxisToTile(std.math.nan(f64), 1024));
    try std.testing.expectEqual(@as(u32, 0), worldAxisToTile(-std.math.inf(f64), 1024));
    try std.testing.expectEqual(@as(u32, 1023), worldAxisToTile(std.math.inf(f64), 1024));
    try std.testing.expectEqual(@as(u32, 1023), worldAxisToTile(1e300, 1024));
    // Good controls.
    try std.testing.expectEqual(@as(u32, 0), worldAxisToTile(-0.0, 1024));
    try std.testing.expectEqual(@as(u32, 512), worldAxisToTile(0.5, 1024));
}

/// Prints a progress or diagnostic line to stderr. A test binary prints
/// nothing, so a test run that passes has no stderr output.
fn note(comptime fmt: []const u8, args: anytype) void {
    if (builtin.is_test) return;
    // The tests of the C API run the library as it is (build.zig).
    if (builtin.link_libc and std.c.getenv("TILE57_QUIET") != null) return;
    std.debug.print(fmt, args);
}

test "a light keeps its figure in the next tile when a fine map leaves its chart out" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const z: u8 = 14;
    const tx: u32 = 4711;
    const ty: u32 = 6263;
    const tb = tile.tileBoundsLonLat(z, tx, ty);
    const w = tb[2] - tb[0];
    const h = tb[3] - tb[1];
    const edge = tb[0] - 0.2 * w; // the harbor begins here, so the wide one has no ground in the tile
    var arcs: [2][]u8 = undefined;
    for (&arcs, [_]u8{ 13, 14 }, [_]u32{ tx / 2, tx }, [_]u32{ ty / 2, ty }, [_]i32{ 1434, 2000 }, [_][]const u8{ "light_figures", "soundings" }, [_]i64{ 1, 2 }) |*arc, az, ax, ay, x, name, id| {
        const props = try a.dupe(mvt.Prop, &.{ .{ .key = "class", .value = .{ .string = "LIGHTS" } }, .{ .key = "id", .value = .{ .int = id } } });
        const feats = try a.dupe(mvt.Feature, &.{.{ .geom_type = .point, .parts = try a.dupe([]const mvt.Point, &.{try a.dupe(mvt.Point, &.{.{ .x = x, .y = 3000 }})}), .properties = props }});
        const enc = try mlt.encode(a, .{ .layers = &.{.{ .name = name, .features = feats }} });
        var sw = pmtiles.StreamWriter.init(a);
        try sw.add(az, ax, ay, enc);
        arc.* = try sw.finishBytes(.{ .tile_type = .mlt });
    }
    var rw = try pmtiles.Reader.init(gpa, arcs[0]);
    defer rw.deinit();
    var rf = try pmtiles.Reader.init(gpa, arcs[1]);
    defer rf.deinit();
    const wb = [4]f64{ tb[0] - 3 * w, tb[1] - 2 * h, edge, tb[3] + 2 * h };
    const fb = [4]f64{ edge, tb[1] - 2 * h, tb[2] + 2 * w, tb[3] + 2 * h };
    const loaded = [_]LoadedCov{
        .{ .name = "US4WIDE", .date = "20240101", .cscl = 80_000, .coverage = try testCovRect(a, wb[0], wb[1], wb[2], wb[3]), .bounds = wb },
        .{ .name = "US5FINE", .date = "20240101", .cscl = 8_000, .coverage = try testCovRect(a, fb[0], fb[1], fb[2], fb[3]), .bounds = fb },
    };
    const lat = (tb[1] + tb[3]) / 2;
    const lx = tb[0] - 0.3 * w;
    for ([_]bool{ false, true }) |cut| {
        const cells = try toPlaneCells(a, &loaded);
        cells[0].light_bbox = .{ lx, lat, lx, lat };
        cells[0].light_range_m = 9 * 1852;
        if (!cut) cells[0].last = 255;
        var part = try geometry.partition.build(gpa, cells);
        defer part.deinit();
        for ([_]u32{ 22_000, 12_000, 10_000, 8_000 }) |d| {
            const step = band.stepOf(@floatFromInt(d));
            const res = try composeTile(gpa, &part, &.{ &rw, &rf }, step, z, tx, ty, false);
            var n: usize = 0;
            if (res.tile) |b| {
                defer gpa.free(b);
                for (try mlt.decode(a, b)) |l| if (std.mem.eql(u8, l.name, "light_figures")) {
                    n += l.features.len;
                };
            }
            try std.testing.expectEqual(@as(usize, 1), n);
        }
    }
}

test "a light keeps its figure in the next tile far past the last tiles of its chart" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const z: u8 = 15; // two levels past the last tiles of the wide chart
    const tx: u32 = 9423;
    const ty: u32 = 12527;
    const tb = tile.tileBoundsLonLat(z, tx, ty);
    const w = tb[2] - tb[0];
    const h = tb[3] - tb[1];
    const edge = tb[0] - 0.2 * w; // the harbor begins here, so the wide one has no ground in the tile
    var arcs: [2][]u8 = undefined;
    for (&arcs, [_]u8{ 13, 15 }, [_]u32{ tx / 4, tx }, [_]u32{ ty / 4, ty }, [_]i32{ 2765, 2000 }, [_][]const u8{ "light_figures", "soundings" }, [_]i64{ 1, 2 }) |*arc, az, ax, ay, x, name, id| {
        const props = try a.dupe(mvt.Prop, &.{
            .{ .key = "class", .value = .{ .string = "LIGHTS" } },
            .{ .key = "id", .value = .{ .int = id } },
            .{ .key = "scamin", .value = .{ .int = 50_000 } },
            .{ .key = "width_mm", .value = .{ .double = 0.32 } },
            .{ .key = "radius_mm", .value = .{ .double = 50 } },
            .{ .key = "start_deg", .value = .{ .double = 0 } },
            .{ .key = "sweep_deg", .value = .{ .double = 360 } },
        });
        const feats = try a.dupe(mvt.Feature, &.{.{ .geom_type = .point, .parts = try a.dupe([]const mvt.Point, &.{try a.dupe(mvt.Point, &.{.{ .x = x, .y = 3584 }})}), .properties = props }});
        // The line of the same figure, as the bake makes it for this tile.
        const line = try a.dupe(mvt.Feature, &.{.{ .geom_type = .linestring, .parts = &.{&.{ .{ .x = x, .y = 2072 }, .{ .x = x + 1512, .y = 3584 } }}, .properties = &.{
            .{ .key = "class", .value = .{ .string = "LIGHTS" } },
            .{ .key = "figure", .value = .{ .int = 1 } },
        } }});
        const both = [_]mvt.Layer{ .{ .name = name, .features = feats }, .{ .name = "lines", .features = line } };
        const enc = try mlt.encode(a, .{ .layers = both[0..if (id == 1) 2 else 1] });
        var sw = pmtiles.StreamWriter.init(a);
        try sw.add(az, ax, ay, enc);
        arc.* = try sw.finishBytes(.{ .tile_type = .mlt });
    }
    var rw = try pmtiles.Reader.init(gpa, arcs[0]);
    defer rw.deinit();
    var rf = try pmtiles.Reader.init(gpa, arcs[1]);
    defer rf.deinit();
    const wb = [4]f64{ tb[0] - 3 * w, tb[1] - 2 * h, edge, tb[3] + 2 * h };
    const fb = [4]f64{ edge, tb[1] - 2 * h, tb[2] + 2 * w, tb[3] + 2 * h };
    const loaded = [_]LoadedCov{
        .{ .name = "US4WIDE", .date = "20240101", .cscl = 80_000, .coverage = try testCovRect(a, wb[0], wb[1], wb[2], wb[3]), .bounds = wb },
        .{ .name = "US5FINE", .date = "20240101", .cscl = 8_000, .coverage = try testCovRect(a, fb[0], fb[1], fb[2], fb[3]), .bounds = fb },
    };
    const lat = (tb[1] + tb[3]) / 2;
    const lx = tb[0] - 0.3 * w;
    const light_y: f64 = 3584 * 4 - @as(f64, @floatFromInt(ty % 4)) * 4096;
    for ([_]bool{ false, true }) |cut| {
        const cells = try toPlaneCells(a, &loaded);
        cells[0].light_bbox = .{ lx, lat, lx, lat };
        cells[0].light_range_m = 9 * 1852;
        if (!cut) cells[0].last = 255;
        var part = try geometry.partition.build(gpa, cells);
        defer part.deinit();
        for ([_]u32{ 22_000, 12_000, 10_000, 8_000 }) |d| {
            const step = band.stepOf(@floatFromInt(d));
            const res = try composeTile(gpa, &part, &.{ &rw, &rf }, step, z, tx, ty, false);
            var n: usize = 0;
            var lines: usize = 0;
            if (res.tile) |b| {
                defer gpa.free(b);
                for (try mlt.decode(a, b)) |l| {
                    if (std.mem.eql(u8, l.name, "light_figures")) n += l.features.len;
                    if (!std.mem.eql(u8, l.name, "lines")) continue;
                    lines += l.features.len;
                    // The ring keeps its size: each point is 50 mm from the light.
                    for (l.features) |f| {
                        try std.testing.expect(isFigureLine(f));
                        try std.testing.expect(propNumber(f.properties, "vz") != null);
                        for (f.parts) |part_of| for (part_of) |q| {
                            const from = std.math.hypot(@as(f64, @floatFromInt(q.x + 1228)), @as(f64, @floatFromInt(q.y)) - light_y);
                            try std.testing.expectApproxEqAbs(@as(f64, 400.0 / 0.26458), from, 3);
                        };
                    }
                }
            }
            try std.testing.expectEqual(@as(usize, 1), n);
            try std.testing.expectEqual(@as(usize, 1), lines);
        }
    }
}

test "the points of an object come in the order of the tile" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const T = struct {
        fn feat(al: std.mem.Allocator, kind: mvt.GeomType, object: ?mvt.Value) !mvt.DecodedFeature {
            const props = try al.alloc(mvt.Prop, if (object == null) 0 else 1);
            if (object) |o| props[0] = .{ .key = "object", .value = o };
            return .{ .geom_type = kind, .parts = &.{}, .properties = props };
        }
    };
    var first = [_]mvt.DecodedFeature{
        try T.feat(a, .point, .{ .int = 7 }),
        try T.feat(a, .linestring, .{ .int = 7 }),
        try T.feat(a, .point, .{ .double = 2 }),
        try T.feat(a, .point, .{ .uint = 7 }),
        try T.feat(a, .point, null),
        try T.feat(a, .point, .{ .double = 7.5 }),
        try T.feat(a, .point, .{ .int = -7 }),
        try T.feat(a, .point, .{ .double = std.math.nan(f64) }),
    };
    var second = [_]mvt.DecodedFeature{ try T.feat(a, .point, .{ .int = 7 }), try T.feat(a, .point, .{ .uint = std.math.maxInt(u32) }) };
    const points = try PointsOfTile.of(a, &.{
        .{ .name = "point_symbols", .extent = 4096, .features = &first },
        .{ .name = "light_figures", .extent = 4096, .features = &first },
        .{ .name = "text", .extent = 4096, .features = &second },
    });
    const P = PointsOfTile.Place;
    try std.testing.expectEqualSlices(P, &.{
        .{ .object = 7, .layer = 0, .feature = 0 },
        .{ .object = 7, .layer = 0, .feature = 3 },
        .{ .object = 7, .layer = 2, .feature = 0 },
    }, points.ofObject(7));
    try std.testing.expectEqual(1, points.ofObject(2).len);
    try std.testing.expectEqual(1, points.ofObject(std.math.maxInt(u32)).len);
    try std.testing.expectEqual(0, points.ofObject(8).len);
}
