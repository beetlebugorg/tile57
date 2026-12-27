//! Streaming banded baker: turn an ENC_ROOT (many S-57 cells) into one PMTiles
//! archive. Each cell is baked only at the Web-Mercator zooms that match its
//! compilation scale (its navigational-purpose "band"), and bands are processed
//! finest → coarsest: a tile a finer band already produced is skipped, so the
//! best-available scale wins per tile (S-52 best-band display). Mirrors the Go
//! reference's bake.BandForScale / Band.ZoomRange + BakeToPMTilesBandsStreaming.
//!
//! Band handoff: a band's FLOOR-zoom tiles (the zoom it shares with the
//! next-coarser band) are NOT baked in its own pass — they are deferred into the
//! coarser band's pass, which bakes them with BOTH bands' cells alive, carrying
//! the coarser band down (retired — the coverage-clipped composite owns the
//! no blank window while the finer band's SCAMIN-gated bulk is still hidden.
//!
//! Pure engine code (no Lua): the caller parses + portrays one band's cells, calls
//! Baker.bakeBand, and frees them after the NEXT-coarser band's pass (the carry) —
//! so peak memory tracks the two largest adjacent bands, not the whole catalogue.
//! encodeTile encodes each tile immediately, so the accumulated tiles never
//! reference cell memory.

const std = @import("std");
const rank = @import("rank");
const s57 = @import("s57");
const numcast = s57.numcast;
const scene = @import("scene.zig");
const pmtiles = @import("tiles").pmtiles;
const tile = @import("tiles").tile;
const style = @import("style"); // displayDenomZ: the physical display-scale formula
const geometry = @import("geometry"); // the polygon operations for the coverage-clipped composite

/// A parsed + portrayed cell ready to bake. `portrayal` is the per-feature S-101
/// instruction stream (null = bake with the classify() fallback); `bounds` is
/// [west, south, east, north] degrees.
pub const Backend = struct {
    cell: s57.Cell,
    portrayal: ?[]const ?[]const u8 = null,
    portrayal_plain: ?[]const ?[]const u8 = null, // PlainBoundaries variant (areas)
    portrayal_simplified: ?[]const ?[]const u8 = null, // SimplifiedSymbols variant (points)
    portrayal_lights: ?[]const ?[]const u8 = null, // FullLightLines variant (sectored lights)
    dangers: ?[]const s57.danger.Entry = null, // the results of the danger rules
    line_cuts: ?scene.shared_edges.Cuts = null, // lines under another line on a shared edge
    portrayal_national: []const scene.LangStreams = &.{}, // one pass per national language
    geo: ?scene.GeoParts = null, // line/area geometry assembled once (buildGeoCache)
    geo_world: ?scene.GeoWorld = null, // world coords parallel to geo (cheap reprojection)
    feat_bbox: ?[]const ?[4]f64 = null, // per-feature bbox for the per-tile spatial cull
    parsed: ?scene.ParsedFeatures = null, // the rules of each feature (scene.buildParsed)
    bounds: [4]f64,
    cscl: i32 = 0, // compilation-scale denominator (1:N); 0 = unknown
    // M_COVR(CATCOV=1) coverage polygons (cell.mcovrCoverage), for per-scale cell
    // quilting: where a strictly-finer-CSCL cell's coverage contains a location, the
    // coarser cell is suppressed there (the finer owns it; coarse only fills holes).
    coverage: []const []const []const s57.LonLat = &.{},
    // The cell's distinct SCAMIN denominators, ascending (collectScamins) — the
    // tilejson scamin ladder's per-cell slice (client filter-gate crossings).
    scamins: []const u32 = &.{},
    // Sector-figure reach (scene.LightReach / collectLightReach): bbox of the
    // features whose portrayal constructs light-sector legs/arcs (null = none)
    // and the max ground-distance leg length. Figures extend beyond their anchors
    // — up to LIGHT_AUG_REACH_TILES tiles for display-mm figures plus the ground
    // legs' per-zoom span — so buildTileMap must address the neighbouring tiles
    // they cross (else legs/arcs clip exactly at the cell-bbox tile boundary).
    light_bbox: ?[4]f64 = null,
    light_range_m: f64 = 0,
    // The areas with a sign at their middle, for the metadata (scene.collectSigns).
    signs: []const scene.coverage.signs.AreaSign = &.{},
};

/// One cell's tile-addressing span for a bake pass: its raw bounds plus the
/// sector-figure reach summary (see Backend.light_bbox). buildTileMap addresses
/// the raw-bbox tile range as before, PLUS a reach ring around light_bbox whose
/// members are tagged REACH_FLAG — the cell rides those tiles for its figures
/// only (excluded from the tile-level quilting ladder / overscale scale).
pub const CellSpan = struct {
    bounds: [4]f64,
    light_bbox: ?[4]f64 = null,
    light_range_m: f64 = 0,
};

/// Tag bit on a buildTileMap contributor index: the cell joined this tile only
/// through its sector-figure reach ring (its raw bbox misses the tile). The
/// tile generator masks it off for the Backend index and excludes such cells
/// from tile-level decisions (scamin ladders, the overscale finest-scale scan)
/// so a reach-only neighbour can't perturb tiles it has no real coverage in.
pub const REACH_FLAG: u32 = 1 << 31;

/// Tag bit on a buildTileMap contributor index: this carry (finer-band) cell rode
/// a coarser band's BELOW-window extend tile (.extend_min pass) as a cross-band
/// HOLE-FILL candidate. Its bbox reaches the tile, but it must only actually
/// contribute where the in-window band leaves an M_COVR hole — TileGenCtx.make
/// keeps it iff a sampled tile point is uncovered by the non-hole-fill cells,
/// else drops it (the tile then bakes byte-identically to the pre-hole-fill baker).
pub const HOLEFILL_FLAG: u32 = 1 << 30;

// The cross-band coverage oracle, ONCE. A second copy on the live path is the
// largest bake-vs-live drift source, so the bake and the live path both
// call these generics with a small duck-typed accessor (`ctx`) that exposes the
// only things that differed: `cscl(i) i32`, `coverage(i) []const []const []const
// s57.LonLat`, `bounds(i) [4]f64`.

/// The finest (smallest 1:N) compilation scale among `idxs` whose coverage
/// contains (lon,lat); `maxInt` when none — so `finestCsclAtCtx(...) < my_cscl`
/// means "a strictly finer cell covers this point" (a cell never undercuts
/// itself: its own cscl isn't < its own cscl). A cell with no M_COVR uses its
/// bbox as coverage only when `include_derived` (the Go rule: derived extents
/// count for points/lines, never fills). cscl<=0 (unknown) can't be a finer owner.
pub fn finestCsclAtCtx(ctx: anytype, idxs: []const u32, lon: f64, lat: f64, include_derived: bool) i32 {
    var best: i32 = std.math.maxInt(i32);
    for (idxs) |i| {
        const cscl = ctx.cscl(i);
        if (cscl <= 0 or cscl >= best) continue;
        const cov = ctx.coverage(i);
        const covered = if (cov.len > 0)
            s57.coverageContains(cov, lon, lat)
        else dv: {
            const bb = ctx.bounds(i);
            break :dv include_derived and (lon >= bb[0] and lon <= bb[2] and lat >= bb[1] and lat <= bb[3]);
        };
        if (covered) best = cscl;
    }
    return best;
}

/// Whether ANY cell in `idxs` covers (lon,lat): real M_COVR containment, or the
/// cell's bbox when it has no M_COVR. Unlike finestCsclAtCtx this also counts
/// cscl<=0 cells — a coverage-hole test must treat any present data as coverage
/// (an unknown-scale cell still fills the ground). Used by the cross-band
/// hole-fill admission: a coarser in-window band leaves a HOLE at a sampled point
/// none of its cells cover, and a finer out-of-window cell that DOES cover there
/// is admitted to fill it (see TileGenCtx.make / chart.zig tileRefs).
pub fn coversAnyCtx(ctx: anytype, idxs: []const u32, lon: f64, lat: f64) bool {
    for (idxs) |i| {
        const cov = ctx.coverage(i);
        const covered = if (cov.len > 0)
            s57.coverageContains(cov, lon, lat)
        else dv: {
            const bb = ctx.bounds(i);
            break :dv (lon >= bb[0] and lon <= bb[2] and lat >= bb[1] and lat <= bb[3]);
        };
        if (covered) return true;
    }
    return false;
}

/// The baker's own-cell accessor for the shared oracle above.
const BackendCov = struct {
    backends: []const Backend,
    pub inline fn cscl(self: BackendCov, i: u32) i32 {
        return self.backends[i].cscl;
    }
    pub inline fn coverage(self: BackendCov, i: u32) []const []const []const s57.LonLat {
        return self.backends[i].coverage;
    }
    pub inline fn bounds(self: BackendCov, i: u32) [4]f64 {
        return self.backends[i].bounds;
    }
    pub inline fn name(self: BackendCov, i: u32) []const u8 {
        return self.backends[i].cell.name;
    }
    pub inline fn date(self: BackendCov, i: u32) []const u8 {
        return self.backends[i].cell.dsid.isdt;
    }
};

fn finestCsclAt(backends: []const Backend, idxs: []const u32, lon: f64, lat: f64, include_derived: bool) i32 {
    return finestCsclAtCtx(BackendCov{ .backends = backends }, idxs, lon, lat, include_derived);
}

fn coversAny(backends: []const Backend, idxs: []const u32, lon: f64, lat: f64) bool {
    return coversAnyCtx(BackendCov{ .backends = backends }, idxs, lon, lat);
}

// The equal-scale clip-order tiebreak (newer date, then name) lives in
// geometry.partition, so the baker and the ownership partition pick the same
// winner. Re-exported here for this module's callers.
pub const ordersBeforeKeys = geometry.partition.ordersBeforeKeys;

fn ordersBefore(ctx: anytype, a_idx: u32, b_idx: u32) bool {
    return ordersBeforeKeys(ctx.date(a_idx), ctx.name(a_idx), ctx.date(b_idx), ctx.name(b_idx));
}

/// Use the compositor's ownership walk without building an archive or
/// a partition. A source has all its points at every zoom. Charts above
/// the governing band fill holes after the charts in that band. A chart far
/// past its scale comes last, the finest one first. There a finer chart has the
/// ground, also before its band begins, and the coarse one fills the holes.
pub fn livePaintOrder(a: std.mem.Allocator, ctx: anytype, order: []u32, z: u8) !void {
    const cells = try a.alloc(geometry.plane.Cell, order.len);
    for (order, 0..) |*id, i| id.* = @intCast(i);
    std.mem.sort(u32, order, ctx, struct {
        fn first(c: @TypeOf(ctx), i: u32, j: u32) bool {
            return ordersBefore(c, i, j);
        }
    }.first);
    var floor: u8 = 255;
    for (order, 0..) |id, position| {
        const cscl = ctx.cscl(id);
        const low = bandZooms(bandOf(cscl)).min;
        floor = @min(floor, low);
        cells[id] = .{
            .cscl = if (cscl > 0) cscl else 50_000,
            .band_floor = low,
            .order = position,
            .reach = @import("tiles").band.reach(cscl),
            .cov1 = &.{},
        };
    }
    // Below every band, mapForZoom selects the lowest available one.
    const walk = try geometry.plane.tierWalk(a, cells, @max(z, floor));
    // The archive compositor paints faces in ownership order. Clipped
    // neighbours share partially covered pixels, so order matters.
    for (walk.order, 0..) |id, i| order[i] = @intCast(id);
    const in_reach = try a.alloc(bool, cells.len);
    @memset(in_reach, false);
    for (walk.order) |id| in_reach[id] = true;
    var n = walk.order.len;
    for (in_reach, 0..) |in, i| if (!in) {
        order[n] = @intCast(i);
        n += 1;
    };
    std.mem.sort(u32, order[walk.order.len..], cells, struct {
        fn finer(cs: []const geometry.plane.Cell, i: u32, j: u32) bool {
            return if (cs[i].cscl != cs[j].cscl) cs[i].cscl < cs[j].cscl else cs[i].order < cs[j].order;
        }
    }.finer);
}

/// coverClipForCell's per-tile verdict — the cheap FULL/EMPTY/SEAM classifier
/// (spec §2.2) in front of geometry.boolean:
///   .none  — no finer/earlier coverage touches this tile: emit unclipped (the
///            overwhelmingly common case; zero geometry cost).
///   .full  — some one covering cell's coverage contains the WHOLE tile: the
///            cell contributes nothing here, skip it entirely.
///   .rings — a coverage EDGE crosses the tile (a true seam): the exact
///            projected+unioned subtrahend, geometry.boolean runs only here.
pub const CoverClip = union(enum) { none, full, rings: []const []const mvt.Point };

// Does segment a-b intersect the axis-aligned lon/lat rect [w,s,e,n]?
// Conservative-fast: endpoint-in-rect, else standard slab rejection + a
// crossing test against each rect edge via orientation signs.
fn segTouchesRect(ax: f64, ay: f64, bx: f64, by: f64, w: f64, so: f64, e: f64, n: f64) bool {
    if (ax >= w and ax <= e and ay >= so and ay <= n) return true;
    if (bx >= w and bx <= e and by >= so and by <= n) return true;
    if (@max(ax, bx) < w or @min(ax, bx) > e or @max(ay, by) < so or @min(ay, by) > n) return false;
    // The segment's bbox overlaps the rect but no endpoint is inside: it crosses
    // iff the rect's corners are not all on one side of the segment line.
    const dx = bx - ax;
    const dy = by - ay;
    const s1 = dx * (so - ay) - dy * (w - ax);
    const s2 = dx * (so - ay) - dy * (e - ax);
    const s3 = dx * (n - ay) - dy * (e - ax);
    const s4 = dx * (n - ay) - dy * (w - ax);
    const any_pos = s1 > 0 or s2 > 0 or s3 > 0 or s4 > 0;
    const any_neg = s1 < 0 or s2 < 0 or s3 < 0 or s4 < 0;
    return any_pos and any_neg;
}

// Does any edge of `rings` touch the lon/lat rect?
fn ringsTouchRect(rings: []const []const s57.LonLat, w: f64, so: f64, e: f64, n: f64) bool {
    for (rings) |ring| {
        if (ring.len < 2) continue;
        var j = ring.len - 1;
        for (ring, 0..) |p, k| {
            const q = ring[j];
            j = k;
            if (segTouchesRect(p.lon(), p.lat(), q.lon(), q.lat(), w, so, e, n)) return true;
        }
    }
    return false;
}

/// True when a coverage has ground in the lon/lat rect [w, s, e, n].
pub fn coverageInRect(coverage: []const []const []const s57.LonLat, r: [4]f64) bool {
    for (coverage) |rings| {
        if (ringsTouchRect(rings, r[0], r[1], r[2], r[3])) return true;
        if (s57.pointInRings(rings, (r[0] + r[2]) * 0.5, (r[1] + r[3]) * 0.5)) return true;
    }
    return false;
}

/// The finer-scale coverage to subtract from cell `cscl_self`'s fills in tile
/// (z,x,y): the union of every strictly-finer cell's M_COVR (CATCOV=1), projected
/// into the tile's i32 space and box-clipped, as a clean ring set. This is the
/// coverage-clipped best-available composite's exact subtrahend — it uses true
/// geometry rather than a point-sampled whole-tile flag, so a coarse fill is cut exactly
/// where a finer cell owns the ground (no seam double-draw) and kept everywhere
/// else, including inside a finer no-data hole (no blank). null = nothing finer
/// covers this tile (the cell is finest here → draw everything). Allocated in `a`
/// (the per-tile scratch), so it lives exactly as long as the tile.
pub fn coverClipForCell(a: std.mem.Allocator, ctx: anytype, idxs: []const u32, reach_only: ?[]const bool, self_idx: u32, z: u8, x: u32, y: u32, box: tile.Box) !CoverClip {
    return clipForCell(a, ctx, idxs, reach_only, self_idx, z, x, y, box);
}

/// The prefix of livePaintOrder contains only cells above the one being
/// drawn. Apply that same filter in both the quick and the exact test.
pub fn coverClipAbove(a: std.mem.Allocator, ctx: anytype, above: []const u32, reach_only: []const bool, z: u8, x: u32, y: u32, box: tile.Box) !CoverClip {
    return clipForCell(a, ctx, above, reach_only, null, z, x, y, box);
}

fn coversCell(ctx: anytype, idx: u32, self: ?u32) bool {
    // No-M_COVR / unknown-scale cells (cscl <= 0) follow the asymmetric rule
    // (spec §2.1/Q1): they render their own content but ARE clipped by finer
    // real coverage — at bandOf's default scale, the same one their band floor
    // uses — while never clipping others (the `cscl <= 0` skip below: a derived
    // bbox must not cut coarser cells across its empty corners).
    // In paint order the coverage is the real M_COVR, so there each chart clips.
    const self_idx = self orelse return true;
    const cscl = ctx.cscl(idx);
    if (cscl <= 0) return false;
    if (idx == self_idx) return false;
    const raw_self = ctx.cscl(self_idx);
    const cscl_self: i32 = if (raw_self > 0) raw_self else 50_000;
    // Strictly finer coverage always clips. EQUAL-scale neighbours clip by a
    // deterministic total order — NEWER compilation first (DSID issue date,
    // refreshed by each applied update), cell name as the final tie — so two
    // adjacent same-band cells that both chart a seam object emit exactly one
    // copy AND the newer survey wins the double-owned strip (spec §2.1/Q4:
    // F(cell c) = union of M_COVR of all cells ordered strictly before c).
    return cscl < cscl_self or (cscl == cscl_self and ordersBefore(ctx, idx, self_idx));
}

fn clipForCell(a: std.mem.Allocator, ctx: anytype, idxs: []const u32, reach_only: ?[]const bool, self_idx: ?u32, z: u8, x: u32, y: u32, box: tile.Box) !CoverClip {
    // Cheap FULL/EMPTY/SEAM classification in lon/lat BEFORE any projection or
    // boolean: most tiles are either fully inside one covering cell (drop the
    // whole cell) or touched by no covering edge (emit unclipped) — a rider
    // deep inside or far outside the finer coverage costs a few segment/rect
    // tests instead of a union for each tile.
    const tbll = tile.tileBoundsLonLat(z, x, y);
    // Pad by the tile buffer so the box-clipped operands the SEAM path builds
    // agree with the classification (BUFFER/EXTENT of the tile span per side).
    const pad_x = (tbll[2] - tbll[0]) * (@as(f64, @floatFromInt(tile.BUFFER)) / @as(f64, @floatFromInt(tile.EXTENT)));
    const pad_y = (tbll[3] - tbll[1]) * (@as(f64, @floatFromInt(tile.BUFFER)) / @as(f64, @floatFromInt(tile.EXTENT)));
    const w = tbll[0] - pad_x;
    const so = tbll[1] - pad_y;
    const e = tbll[2] + pad_x;
    const n = tbll[3] + pad_y;
    const cx = (tbll[0] + tbll[2]) * 0.5;
    const cy = (tbll[1] + tbll[3]) * 0.5;
    var any_seam = false;
    for (idxs, 0..) |idx, j| {
        if (reach_only) |ro| if (ro[j]) continue;
        if (!coversCell(ctx, idx, self_idx)) continue;
        const b = ctx.bounds(idx);
        if (b[0] > e or b[2] < w or b[1] > n or b[3] < so) continue;
        for (ctx.coverage(idx)) |rings| {
            if (ringsTouchRect(rings, w, so, e, n)) {
                any_seam = true;
            } else if (s57.pointInRings(rings, cx, cy)) {
                // No edge in the (padded) tile and the centre is inside: the
                // whole tile is covered by this cell — nothing of self survives.
                return .full;
            }
        }
        if (any_seam) break;
    }
    if (!any_seam) return .none;

    var covers = std.ArrayList(geometry.boolean.Polygon).empty;
    for (idxs, 0..) |idx, j| {
        if (reach_only) |ro| if (ro[j]) continue;
        if (!coversCell(ctx, idx, self_idx)) continue;
        for (ctx.coverage(idx)) |rings| {
            var poly = std.ArrayList([]const geometry.boolean.Pt).empty;
            for (rings) |ring| {
                if (ring.len < 3) continue;
                const proj = try a.alloc(mvt.Point, ring.len);
                for (ring, 0..) |pt, k| proj[k] = tile.project(pt.lon(), pt.lat(), z, x, y, tile.EXTENT);
                const clipped = try tile.clipPolygon(a, proj, box);
                if (clipped.len < 3) continue;
                const bring = try a.alloc(geometry.boolean.Pt, clipped.len);
                for (clipped, 0..) |cp, k| bring[k] = .{ .x = cp.x, .y = cp.y };
                try poly.append(a, bring);
            }
            if (poly.items.len > 0) try covers.append(a, poly.items);
        }
    }
    if (covers.items.len == 0) return .none;
    // With no cut, the coarser chart shows below the finer one.
    const uni = geometry.boolean.unionAll(a, covers.items) catch |err| return if (err == error.TooComplex) .none else err;
    if (uni.len == 0) return .none;
    const out = try a.alloc([]const mvt.Point, uni.len);
    for (uni, 0..) |r, i| {
        const mr = try a.alloc(mvt.Point, r.len);
        for (r, 0..) |bp, k| mr[k] = .{ .x = @intCast(bp.x), .y = @intCast(bp.y) };
        out[i] = mr;
    }
    return .{ .rings = out };
}

/// Whether the finer coverage `cover_clip` covers the ENTIRE tile box — i.e. this
/// coarser cell owns none of it (box minus coverage is empty). Used only for the
/// overscale-hatch "wins somewhere" gate.
pub fn tileFullyCovered(a: std.mem.Allocator, cover_clip: []const []const mvt.Point, box: tile.Box) !bool {
    const boxring = [_]geometry.boolean.Pt{
        .{ .x = box.min, .y = box.min }, .{ .x = box.max, .y = box.min },
        .{ .x = box.max, .y = box.max }, .{ .x = box.min, .y = box.max },
    };
    const subj = [_][]const geometry.boolean.Pt{&boxring};
    var clip = std.ArrayList([]const geometry.boolean.Pt).empty;
    for (cover_clip) |r| {
        const br = try a.alloc(geometry.boolean.Pt, r.len);
        for (r, 0..) |p, k| br[k] = .{ .x = p.x, .y = p.y };
        try clip.append(a, br);
    }
    const rem = try geometry.boolean.computeOr(a, &subj, clip.items, .diff, &subj);
    return rem.len == 0;
}

/// A read-only coverage participant from ANOTHER pack (bake --existing): its real
/// M_COVR coverage + compilation scale, folded into the finest-cscl suppression
/// scan so THIS pack's coarser cells defer to the peer pack where it is finer
/// (cross-pack best-available). The peer emits nothing here and never rides the
/// tilemap — it only prevents this pack's overview from painting over the peer's
/// finer data (e.g. clipping its light sectors). M_COVR only (no derived bbox),
/// the conservative fills/points rule.
pub const ContextCell = struct {
    coverage: []const []const []const s57.LonLat = &.{},
    bounds: [4]f64 = .{ 1e9, 1e9, -1e9, -1e9 }, // bbox over the coverage rings
    cscl: i32 = 0,
};

/// Lower `best` to a peer ContextCell's cscl where one strictly finer covers
/// (lon,lat) — the cross-pack extension of finestCsclAt. `best` is the finest
/// cscl from this pack's own cells; the result folds the peer packs in.
fn finestCsclCtx(context: []const ContextCell, lon: f64, lat: f64, best_in: i32) i32 {
    var best = best_in;
    for (context) |*c| {
        if (c.cscl <= 0 or c.cscl >= best) continue;
        if (lon < c.bounds[0] or lon > c.bounds[2] or lat < c.bounds[1] or lat > c.bounds[3]) continue;
        if (c.coverage.len > 0 and s57.coverageContains(c.coverage, lon, lat)) best = c.cscl;
    }
    return best;
}

/// A parsed cell's distinct SCAMIN denominators, sorted ascending — its slice of
/// the archive's scamin ladder, kept per Backend/cell so the band-handoff can
/// feed the tilejson scamin ladder (client filter-gate crossings). Allocated
/// in `a` (callers use the cell's own arena so the list lives exactly as long as
/// the cell).
pub fn collectScamins(a: std.mem.Allocator, cell: *const s57.Cell) ![]const u32 {
    var vals = std.ArrayList(u32).empty;
    for (cell.features) |f| {
        const sc = scene.featureScamin(f) orelse continue;
        // A SCAMIN past u32 comes from a malformed cell and is left out.
        const v: u32 = numcast.intCast(u32, sc) orelse continue;
        // Features repeat the same handful of denominators; a linear dedup over the
        // small distinct set beats hashing per feature.
        if (std.mem.indexOfScalar(u32, vals.items, v) == null) try vals.append(a, v);
    }
    std.mem.sort(u32, vals.items, {}, std.sort.asc(u32));
    return vals.toOwnedSlice(a);
}

/// S-52 overscale factor at/above which AP(OVERSC01) marks a scale boundary.
///
pub const OVERSCALE_FACTOR = @import("tiles").band.OVERSCALE_FACTOR;
pub const overscaleGateDenom = @import("tiles").band.overscaleGateDenom;

/// The effScamin floor for a cell (spec §4): the display denominator of the
/// cell's band-floor zoom under the client's static gate constant
/// (style.scaminGateK at the equator — the largest K over all latitudes, so
/// the clamp holds everywhere). A feature's emitted `scamin` is floored here so
/// an aggressive SCAMIN cannot blank a point between the cell's floor tier and
/// its own activation zoom — the finer cell owns that ground geometrically, so
/// nothing else can show there. Tiles below the floor don't exist, so lifting a
/// smaller scamin up to the floor denominator changes nothing below it.
pub fn effScaminFloor(cscl: i32) i64 {
    // cscl <= 0 (no M_COVR / unknown scale) uses bandOf's same 1:50k default —
    // such a cell is now clipped by finer coverage (asymmetric rule, Q1), so
    // the band-floor visibility clamp applies to it identically.
    const floor_z = bandZooms(bandOf(cscl)).min;
    // The coarsest band has no coarser copy to hand off from, so no blank
    // window can open — leave its SCAMINs raw (a z0 clamp would disable
    // decluttering at world view entirely).
    if (floor_z == 0) return 0;
    const k = style.scaminGateK(0);
    return @intFromFloat(@ceil(k / @as(f64, @floatFromInt(@as(u64, 1) << @intCast(floor_z)))));
}

// The navigational-band / scale->zoom mapping lives in tiles.band (a pure leaf
// both the baker and the compositor share). Re-exported here so this module's
// callers (chart, coverage) keep reaching it through bake_enc. (Inline @import
// rather than a `band` binding, so the many `band: Band` parameters below don't
// shadow it.)
pub const ZoomRange = @import("tiles").band.ZoomRange;
pub const Band = @import("tiles").band.Band;
pub const bands_fine_to_coarse = @import("tiles").band.bands_fine_to_coarse;
pub const bandOf = @import("tiles").band.bandOf;
pub const FILLUP_DZ = @import("tiles").band.FILLUP_DZ;
pub const FILLUP_CEIL = @import("tiles").band.FILLUP_CEIL;
pub const bandZooms = @import("tiles").band.bandZooms;

/// Restricts a bakeBand pass to the tiles under one "super-tile" (a tile at the
/// coarser zoom `zs`): only (z,x,y) with z >= zs whose ancestor at zs is (sx,sy)
/// are generated. Lets the lazy baker process a band one spatial super-tile at a
/// time — loading only the cells overlapping it — instead of the whole band.
pub const TileClip = struct { zs: u8, sx: u32, sy: u32 };

/// The live-path fallback band for a tile whose zoom sits OUTSIDE every
/// overlapping cell's native window (chart.zig tileRefs). ABOVE every window
/// (z > the finest band's max — band maxima are monotonic in fineness, so the
/// finest band's max IS the highest window top) the FINEST band wins: its
/// content is the best available there, where the coarsest would render a
/// near-blank sliver of general/overview data beside finer coverage. Anywhere
/// else (below every window, or a gap between non-adjacent bands) the coarsest
/// fills — the baker's extend_min low-zoom fallback, which only ever extends
/// DOWNWARD.
pub fn fallbackBand(finest: Band, coarsest: Band, z: u8) Band {
    if (z > bandZooms(finest).max) return finest;
    return coarsest;
}

/// What a band's pass does with its own FLOOR zoom (bandZooms(band).min — the
/// zoom it shares with the next-coarser band):
///   .defer_down — skip it: the caller runs the next-coarser band's pass with
///     this band's cells still alive (its carry slice, bakeBand `own_len`), so
///     the floor tiles bake there with BOTH bands' cells and the coarser band
///     carries down scamin-aware (the band handoff). No-op when the floor sits
///     outside the archive's zoom clamp (nothing here bakes it).
///   .extend_min — the other end of the ladder: this is the archive's COARSEST
///     populated band, no coarser pass exists to defer into, so it keeps its
///     floor AND fills every zoom down to Baker.minzoom (the live tileRefs
///     coarsest-band fallback — a pack without overview cells still gets
///     low-zoom tiles instead of blank basemap).
pub const FloorMode = enum { defer_down, extend_min };

/// Whether a .defer_down band's floor tiles actually land in the next-coarser
/// pass — i.e. the floor zoom survives the archive clamp. When true the caller
/// must keep this band's cells alive as the next pass's carry slice; when false
/// nothing was deferred and the cells can be freed at the end of their own pass.
pub fn floorDeferred(band: Band, minzoom: u8, maxzoom: u8) bool {
    const f = bandZooms(band).min;
    return f >= minzoom and f <= maxzoom;
}

/// Whether a band's pass has any zoom to bake under the archive clamp: its own
/// (floor-adjusted) range, or the deferred floor tiles its carry cells bring in.
/// The caller-side guard for running (and progress-labelling) a pass — a band
/// with no own cells still runs when the finer band deferred its floor here.
pub fn passHasWork(band: Band, minzoom: u8, maxzoom: u8, own_n: usize, carry_n: usize, floor: FloorMode) bool {
    const zr = bandZooms(band);
    if (own_n > 0) {
        var zlo = @max(minzoom, zr.min);
        const zhi = @min(maxzoom, zr.max);
        switch (floor) {
            .defer_down => if (zlo == zr.min and zlo <= zhi) {
                zlo += 1;
            },
            .extend_min => zlo = minzoom,
        }
        if (zlo <= zhi) return true;
    }
    return carry_n > 0 and zr.max >= minzoom and zr.max <= maxzoom;
}

/// Whether a chart is damaged so that its bake would not end: one wrong point
/// can be on the other side of the earth, and the bake goes through each tile of
/// the box of the data. `cover` is the box of the coverage (M_COVR), whose min is
/// above its max when there is none.
pub const Span = enum {
    good,
    /// The data goes far from the coverage, over very many tiles.
    far_data,
    /// More tiles than any real chart has. The coverage, or the range of a
    /// light, is wrong too.
    too_large,

    /// The scale of a chart sets its zooms, so a real chart stays far below.
    const max_tiles: u64 = 1 << 20;
    /// With data far from the coverage. A damaged chart below the limits can take
    /// more than a minute, but it ends.
    const max_far_tiles: u64 = 1 << 16;

    pub fn of(b: [4]f64, cover: [4]f64, light_bbox: ?[4]f64, light_range_m: f64, cscl: i32, minzoom: u8, maxzoom: u8) Span {
        const n = chartTiles(b, light_bbox, light_range_m, cscl, minzoom, maxzoom);
        if (n > max_far_tiles and isFar(b, cover)) return .far_data;
        return if (n > max_tiles) .too_large else .good;
    }

    /// The data is further from the coverage than the size of the coverage.
    fn isFar(b: [4]f64, cover: [4]f64) bool {
        if (cover[0] > cover[2] or cover[1] > cover[3]) return false;
        const lon = @max(cover[2] - cover[0], 0.05);
        const lat = @max(cover[3] - cover[1], 0.05);
        return b[0] < cover[0] - lon or b[1] < cover[1] - lat or b[2] > cover[2] + lon or b[3] > cover[3] + lat;
    }
};

/// The tiles that buildTileMap goes through for one chart, from zoom `minzoom`
/// to the deepest zoom of its band: those of the box, and those that the figures
/// of its lights reach.
fn chartTiles(b: [4]f64, light_bbox: ?[4]f64, light_range_m: f64, cscl: i32, minzoom: u8, maxzoom: u8) u64 {
    const deepest = bandZooms(bandOf(cscl)).max;
    var n: u64 = 0;
    var z = minzoom;
    while (z <= @min(maxzoom, deepest)) : (z += 1) {
        n +|= tilesOf(b, z, 0);
        if (light_bbox) |lb| n +|= tilesOf(lb, z, @ceil(tile.lightBoxReachTiles(light_range_m, z, lb)));
    }
    return n;
}

fn tilesOf(b: [4]f64, z: u8, reach: f64) u64 {
    const nw = lonLatToTile(b[0], b[3], z);
    const se = lonLatToTile(b[2], b[1], z);
    const side: u64 = @as(u64, 1) << @intCast(z);
    const m = numcast.satInt(u32, reach);
    const w = @min(@as(u64, se[0] -| nw[0]) + 1 + 2 * @as(u64, m), side);
    const h = @min(@as(u64, se[1] -| nw[1]) + 1 + 2 * @as(u64, m), side);
    return w * h;
}

test "Span: a wrong point, a wrong coverage, and a wrong light" {
    const cover = [4]f64{ -76.5, 38.9, -76.4, 39.0 };
    const none = [4]f64{ 1e9, 1e9, -1e9, -1e9 };
    const of = struct {
        fn of(b: [4]f64, c: [4]f64, range_m: f64) Span {
            return .of(b, c, b, range_m, 12_000, 0, 18);
        }
    }.of;
    try std.testing.expectEqual(.good, of(cover, cover, 0));
    try std.testing.expectEqual(.good, of(cover, none, 0));
    // A real chart can have data outside its coverage.
    try std.testing.expectEqual(.good, of(.{ -76.7, 38.9, -76.4, 39.2 }, cover, 0));
    // One point at the date line, and one at the pole.
    const far = [4]f64{ -76.5, 38.9, 180, 39.0 };
    try std.testing.expectEqual(.far_data, of(far, cover, 0));
    try std.testing.expectEqual(.far_data, of(.{ -76.5, 38.9, 180, 90 }, cover, 0));
    try std.testing.expectEqual(.too_large, of(.{ -76.5, 38.9, 180, 90 }, none, 0));
    try std.testing.expectEqual(.too_large, of(.{ -76.5, 38.9, 180, 90 }, .{ -76.5, 38.9, 180, 90 }, 0));
    try std.testing.expectEqual(.too_large, of(cover, cover, 1e30));
    // An overview of the whole earth is a real chart.
    const earth = [4]f64{ -180, -85, 180, 85 };
    try std.testing.expectEqual(.good, Span.of(earth, cover, null, 0, 10_000_000, 0, 18));
}

/// Whether to cache assembled geometry for a band. The fine bands have many small
/// cells that each span several tiles (big reuse, modest memory); the coarse bands
/// (general/overview) have few but huge cells (little reuse, large memory), so skip
/// caching there to keep peak memory bounded.
pub fn cacheGeoForBand(band: Band) bool {
    return @backingInt(band) <= @backingInt(Band.coastal);
}

/// Progress callback. stage 0 = loading/portraying cells (driven by the caller),
/// stage 1 = baking tiles (driven by Baker). For stage 1 `done`/`total` are PER BAND
/// (reset each band): done = tiles baked in the current band, total = the band's
/// planned tile count when the caller set Baker.band_total (else 0 = "unknown", the
/// pre-host-§3 behaviour). The caller (bundle bake-root) sets band_base/band_total
/// per band so a host import UI can show a per-band percentage.
///
/// `band_index`/`band_count` (host §3 band label) locate the current band among the
/// bands actually being baked (0-based index, count = how many bands have cells), so
/// the host can show "band 3/6"; `band_name` is its navigational-purpose name
/// ("berthing"…"overview", a static NUL-terminated string), or null for stage 0
/// (loading spans all bands). The caller sets Baker.band_index/band_count per band.
/// C ABI safe.
pub const Progress = ?*const fn (ctx: ?*anyopaque, stage: u8, done: usize, total: usize, band_index: u8, band_count: u8, band_name: ?[*:0]const u8) callconv(.c) void;

fn lonLatToTile(lon: f64, lat: f64, z: u8) [2]u32 {
    const w = tile.lonLatToWorld(lon, lat); // normalised [0,1], y down
    const scale: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));
    const max_idx: f64 = scale - 1.0;
    // A chart over the 180th meridian goes on past the end of the grid
    // (s57.Cell.unfold). Tile 2^z there is tile 0 (tileKey).
    const fx = std.math.clamp(@floor(w[0] * scale), 0.0, scale + max_idx);
    const fy = std.math.clamp(@floor(w[1] * scale), 0.0, max_idx);
    return .{ @intFromFloat(fx), @intFromFloat(fy) };
}

fn toE7(v: f64) i32 {
    return @intFromFloat(@round(v * 1e7));
}

/// Adds chart `i` to a tile. At zoom 0 both sides of the 180th meridian are in one
/// tile, and the chart is in it one time.
fn addOnce(gpa: std.mem.Allocator, list: *std.ArrayList(u32), i: u32, tag: u32) !void {
    if (list.getLastOrNull()) |v| if (v & ~(REACH_FLAG | HOLEFILL_FLAG) == i) return;
    try list.append(gpa, i | tag);
}

/// `x` can be one turn past the end of the grid.
pub fn tileKey(z: u8, x: u32, y: u32) u64 {
    const side = @as(u32, 1) << @intCast(z);
    return (@as(u64, z) << 48) | (@as(u64, x & (side - 1)) << 24) | @as(u64, y);
}

/// How near the 180th meridian a chart has to be, in degrees, to have figures of
/// lights on its other side. The leg of a light is as long as its range: 3 degrees are
/// 90 NM at 60 N. They are more than one tile too, from zoom 7, where the arcs end.
pub const NEAR_MERIDIAN: f64 = 3;

/// The most threads beside the caller that make the tiles of one chart.
pub const MAX_TILE_THREADS: usize = 15;

/// How many threads the bakers that this thread makes can use for their tiles.
/// A worker of a bake sets it before it bakes a chart: with W workers for fewer
/// than W charts, each chart gets the workers that would have no chart.
pub threadlocal var tile_threads: usize = 1;

/// The workers of a bake that have no chart any more, or null with no such bake.
/// A worker sets it for its thread, and adds its own threads when it ends. A
/// chart that is still in work takes some for one batch of tiles, or for the
/// passes of its rules, and gives them back. So the count of threads that work
/// stays that of the workers.
pub threadlocal var spare: ?*std.atomic.Value(usize) = null;

/// Takes `most` spare workers at most, and gives the count. `giveSpare` gives
/// them back.
pub fn takeSpare(most: usize) usize {
    const pool = spare orelse return 0;
    var have = pool.load(.monotonic);
    while (have > 0 and most > 0) {
        const n = @min(have, most);
        have = pool.cmpxchgWeak(have, have - n, .monotonic, .monotonic) orelse return n;
    }
    return 0;
}

pub fn giveSpare(n: usize) void {
    if (n > 0) _ = spare.?.fetchAdd(n, .monotonic);
}

const ParCtx = struct {
    next: std.atomic.Value(usize),
    n: usize,
    user: *anyopaque,
    func: *const fn (*anyopaque, usize, std.mem.Allocator) void,
    gpa: std.mem.Allocator,
};

// Each worker owns ONE scratch arena, reset (capacity retained) after every item,
// so per-item working memory reuses the same pages instead of re-mmaping a fresh
// arena per call — the bake's per-tile allocations were churning millions of page
// faults. The callee must not retain anything from `scratch` past its own return.
fn parWorker(pc: *ParCtx) void {
    var arena = std.heap.ArenaAllocator.init(pc.gpa);
    defer arena.deinit();
    const scratch = arena.allocator();
    while (true) {
        const i = pc.next.fetchAdd(1, .monotonic);
        if (i >= pc.n) return;
        pc.func(pc.user, i, scratch);
        _ = arena.reset(.retain_capacity);
    }
}

/// Run func(user, i, scratch) for every i in [0, n) across the CPU threads. func
/// must be safe to call concurrently for distinct i (no shared mutable state).
/// `scratch` is a per-thread arena reset between items — use it for transient
/// per-item memory; copy anything that must outlive the call into a real
/// allocator. `gpa` backs those scratch arenas. Falls back to serial when there's
/// one CPU or one item.
pub fn parallelFor(gpa: std.mem.Allocator, n: usize, user: *anyopaque, func: *const fn (*anyopaque, usize, std.mem.Allocator) void) void {
    if (n == 0) return;
    var pc = ParCtx{ .next = std.atomic.Value(usize).init(0), .n = n, .user = user, .func = func, .gpa = gpa };
    // Single-threaded build (wasm): spawn is a compile error, so the whole
    // fan-out is comptime-gated and every item runs on the calling thread.
    if (@import("builtin").single_threaded) return parWorker(&pc);
    const cpus = std.Thread.getCpuCount() catch 1;
    var nthreads = @min(@max(cpus, 1), n);
    if (nthreads > 64) nthreads = 64;
    if (nthreads <= 1) return parWorker(&pc);

    var threads: [64]std.Thread = undefined;
    var spawned: usize = 0;
    while (spawned < nthreads - 1) : (spawned += 1) {
        threads[spawned] = rank.spawn(.{}, parWorker, .{&pc}) catch break;
    }
    parWorker(&pc); // this thread participates too
    for (threads[0..spawned]) |t| t.join();
}

// The context of the tiles of one band. `make` makes the tile of one index and `put`
// writes it. `run` does both for all of them, with one thread or with many.
const TileGenCtx = struct {
    keys: []const u64,
    idx_lists: []const []const u32,
    baker: *Baker,
    /// The first error of a tile or of the sink. No tile is made after it.
    failed: anyerror!void = {},
    backends: []Backend,
    gpa: std.mem.Allocator,
    /// scene.CellOpts.lines
    lines: std.heap.ArenaAllocator,
    format: scene.TileFormat = .mvt,
    pick_attrs: bool = true, // emit the per-feature pick-report attrs (s57/cell); off = lean tiles
    feature_links: bool = false, // write LNAM / LNAM_REFS (the S-57 feature links)
    // Cross-pack best-available (Baker.context): peer packs' coverage folded into
    // the finest-scale suppression scan so this pack's coarser cells defer where a
    // peer is finer. Read-only; emits nothing.
    context: []const ContextCell = &.{},
    // Live progress emitted from inside the parallel batch (so a big super-tile
    // shows tiles flowing rather than appearing hung). `done` counts processed
    // tiles; `base` is the emitted count before this batch.
    progress: Progress = null,
    pctx: ?*anyopaque = null,
    base: usize = 0, // self.count at this super-tile's start (cumulative)
    band_base: usize = 0, // self.count at the band's start (for the per-band done)
    band_total: usize = 0, // the band's planned tile total (0 = unknown)
    band_index: u8 = 0, // 0-based ordinal of the current band among baking bands
    band_count: u8 = 0, // number of bands being baked (for "band i/n")
    band_name: ?[*:0]const u8 = null, // the band's navigational-purpose name
    done: ?*std.atomic.Value(usize) = null,

    /// Makes the tile of index `i` and compresses it: all of the work of a tile that
    /// needs no order. More than one thread can run it at a time, each with its own
    /// `lines` and `scratch`. Null: the place has no tile. An error ends the bake of
    /// the chart: a tile that is left out reads as empty water. The bytes are of `c.gpa`.
    fn make(c: *TileGenCtx, lines: *std.heap.ArenaAllocator, i: usize, scratch: std.mem.Allocator) !?[]u8 {
        const bytes = try c.encode(lines, i, scratch);
        return if (bytes.len == 0) null else try pmtiles.StreamWriter.gzipTile(c.gpa, bytes);
    }

    /// The tile of index `i` before its compression, in `scratch`. Empty: no tile.
    fn encode(c: *TileGenCtx, lines: *std.heap.ArenaAllocator, i: usize, scratch: std.mem.Allocator) ![]u8 {
        const key = c.keys[i];
        const z: u8 = @intCast(key >> 48);
        const x: u32 = @intCast((key >> 24) & 0xFFFFFF);
        const y: u32 = @intCast(key & 0xFFFFFF);
        // Decode the REACH_FLAG tags (buildTileMap): a reach-only cell rides this
        // tile for its sector figures alone — it joins the refs (so its legs/arcs
        // draw across the boundary) but stays out of the tile-level decisions
        // below (scamin ladders, the overscale finest-contributor scan).
        const raw_idxs = c.idx_lists[i];
        var idxs = try scratch.alloc(u32, raw_idxs.len);
        var reach_only = try scratch.alloc(bool, raw_idxs.len);
        var holefill = try scratch.alloc(bool, raw_idxs.len);
        for (raw_idxs, 0..) |v, j| {
            idxs[j] = v & ~(REACH_FLAG | HOLEFILL_FLAG);
            reach_only[j] = (v & REACH_FLAG) != 0;
            holefill[j] = (v & HOLEFILL_FLAG) != 0;
        }
        // Per-scale cell quilting: where a strictly-finer-CSCL cell's M_COVR coverage
        const tbll = tile.tileBoundsLonLat(z, x, y); // [minlon, minlat, maxlon, maxlat]
        const box = tile.Box.default(tile.EXTENT, tile.BUFFER); // tile-space clip box (coverage projection)
        const clon = (tbll[0] + tbll[2]) * 0.5;
        const clat = (tbll[1] + tbll[3]) * 0.5;
        // Cross-band hole-fill (buildTileMap HOLEFILL_FLAG, .extend_min pass): a
        // finer carry cell rode this below-window tile as a hole-fill candidate.
        // Keep it ONLY where the in-window band leaves an M_COVR hole at a sampled
        // point (centre + 4 corners); else drop it so the tile bakes exactly as it
        // did before hole-fill existed (byte-identical off the hole path).
        {
            var any_hf = false;
            for (holefill) |hf| if (hf) {
                any_hf = true;
                break;
            };
            if (any_hf) {
                // In-window coverage = admitted cells that are neither hole-fillers
                // nor reach-only riders (neither actually covers the tile ground).
                const own = try scratch.alloc(u32, idxs.len);
                var own_n: usize = 0;
                for (idxs, 0..) |ix, j| {
                    if (!holefill[j] and !reach_only[j]) {
                        own[own_n] = ix;
                        own_n += 1;
                    }
                }
                const samples = [_][2]f64{
                    .{ clon, clat },
                    .{ tbll[0], tbll[1] },
                    .{ tbll[2], tbll[1] },
                    .{ tbll[0], tbll[3] },
                    .{ tbll[2], tbll[3] },
                };
                var hole = false;
                for (samples) |p| {
                    if (!coversAny(c.backends, own[0..own_n], p[0], p[1])) {
                        hole = true;
                        break;
                    }
                }
                if (!hole) {
                    // No hole here: compact the hole-fillers out; the rest of gen
                    // runs over the in-window set, byte-identical to before.
                    var n: usize = 0;
                    for (idxs, 0..) |ix, j| {
                        if (holefill[j]) continue;
                        idxs[n] = ix;
                        reach_only[n] = reach_only[j];
                        holefill[n] = holefill[j];
                        n += 1;
                    }
                    idxs = idxs[0..n];
                    reach_only = reach_only[0..n];
                    holefill = holefill[0..n];
                }
            }
        }
        // The point-sampled cross-band quilting (finestCsclAt over centre+corners
        // → carryGate → suppress_whole/centre/smax) is GONE — the coverage-clipped
        // composite (coverClipForCell + subtractCoverage + coveredByFiner) does it
        // exactly per-feature. All that remains here is the overscale scale-boundary
        // scan: the finest compilation scale CONTRIBUTING to this tile.
        // Scale-boundary overscale refinement: the finest
        // compilation scale CONTRIBUTING to this tile — over the quilting's own
        // participant list (any overlapping cell, reach-only riders excluded),
        // not point-sampled coverage. A cell hatches its OVERSC01 coverage only
        // when a strictly-finer cell also rides this tile (gf_tile < its cscl);
        // whole-view overscale (no finer data anywhere in the tile) emits no
        // hatch — the HUD readout's job. Hole-fill riders are excluded too: they
        // are finer than the in-window (coarsest-band) cell but supplement it in
        // its coverage holes at overview zoom, where it is NOT overscale — counting
        // them would stamp a spurious OVERSC01 over the overview's own areas.
        var gf_tile: i32 = std.math.maxInt(i32);
        for (idxs, 0..) |idx, j| {
            if (reach_only[j] or holefill[j]) continue;
            const cs = c.backends[idx].cscl;
            if (cs > 0 and cs < gf_tile) gf_tile = cs;
        }

        // refs + the encoded tile are transient (gzipped right below), so they ride
        // the per-thread scratch arena — reset after this tile, no per-tile mmap.
        const refs = try scratch.alloc(scene.CellRef, idxs.len);
        var nrefs: usize = 0;
        for (idxs, 0..) |idx, j| {
            const be = &c.backends[idx];
            // The exact best-available composite: subtract the finer cells' M_COVR
            // from this cell's fills/patterns, and (in scene.appendCellFeatures) drop
            // its points/strokes wherever a finer cell owns the ground. cover_clip is
            // the ONE cross-band mechanism — no carryGate / suppress_whole / smax.
            // The FULL/EMPTY/SEAM classifier keeps the common cases free: .full
            // (a covering cell owns the whole tile) skips the cell entirely,
            // .none emits it unclipped, and only true seam tiles run geometry.boolean.
            const clip = try coverClipForCell(scratch, BackendCov{ .backends = c.backends }, idxs, reach_only, idx, z, x, y, box);
            if (clip == .full) continue;
            const cover_clip: ?[]const []const mvt.Point = switch (clip) {
                .rings => |r| r,
                else => null,
            };
            // Overscale (S-52 §10.1.10.2): the X2 gate denominator. Hatch this cell's
            // OVERSC01 coverage only where it is the DISPLAYED data AT a scale boundary
            // — a strictly-finer cell rides the tile (gf_tile < cscl) AND this cell
            // still owns some of it (its fills aren't fully clipped away).
            const oscl: i64 = overscaleGateDenom(be.cscl);
            const wins_somewhere = cover_clip == null or !(try tileFullyCovered(scratch, cover_clip.?, box));
            // The band comes from THIS cell's own compilation scale, not from the
            // pass band: a quilted tile carries cells from several bands (carry
            // riders, hole-fill). The archive is replayed without the cell
            // (scene/replay.zig), so the band must ride on the feature as a tile
            // property — the renderer gates symbol declutter on it (render/gpu.zig
            // belowBandWindow). A cell with no compilation scale gets bandOf's 1:50k
            // default, the same default effScaminFloor uses above.
            refs[nrefs] = .{ .cell = &be.cell, .cscl = be.cscl, .feature_links = c.feature_links, .portrayal = be.portrayal, .portrayal_plain = be.portrayal_plain, .portrayal_simplified = be.portrayal_simplified, .portrayal_lights = be.portrayal_lights, .dangers = be.dangers, .line_cuts = if (be.line_cuts) |*lc| lc else null, .portrayal_national = be.portrayal_national, .geo = be.geo, .geo_world = be.geo_world, .feat_bbox = be.feat_bbox, .parsed = be.parsed, .band = @backingInt(bandOf(be.cscl)), .suppress_fills = false, .suppress_patterns = false, .cover_clip = cover_clip, .suppress_lines = false, .suppress_points = false, .oscl = oscl, .overscale_hatch = !reach_only[j] and !holefill[j] and be.cscl > 0 and gf_tile < be.cscl and wins_somewhere, .eff_scamin_floor = effScaminFloor(be.cscl), .sounding_scamin = scene.soundingScamin(be.cscl), .light_range_m = be.light_range_m, .light_latitude = tile.lightLatitude(be.light_bbox) };
            nrefs += 1;
        }
        return scene.encodeTileWith(lines, scratch, scratch, refs[0..nrefs], z, x, y, c.format, c.pick_attrs);
    }

    /// Writes the tile of index `i` at once, so that the bake does not hold all tiles
    /// of a band beside the archive. The tiles come in the order of their index, from
    /// one thread, so the archive has the same bytes with one thread and with many.
    /// The error of the tile or of the sink ends the bake.
    fn put(c: *TileGenCtx, i: usize, made: anyerror!?[]u8) void {
        const tile_bytes = made catch |e| {
            c.failed catch return; // the first error stays
            c.failed = e;
            return;
        };
        if (tile_bytes) |comp| {
            defer c.gpa.free(comp);
            const b = c.baker;
            const key = c.keys[i];
            c.failed catch return;
            c.failed = b.sink.func(b.sink.ctx, @intCast(key >> 48), @intCast((key >> 24) & 0xFFFFFF), @intCast(key & 0xFFFFFF), comp);
            c.failed catch return;
            b.emitted.put(key, {}) catch |e| {
                c.failed = e;
                return;
            };
            b.count += 1;
        }
        if (c.done) |d| {
            const n = d.fetchAdd(1, .monotonic) + 1;
            // Per-band tile bar: done = tiles done in this band so far, total = the
            // band's planned tile count (host §3).
            if (c.progress) |cb| if (n % 1024 == 0) cb(c.pctx, 1, (c.base - c.band_base) + n, c.band_total, c.band_index, c.band_count, c.band_name);
        }
    }

    /// The tiles that wait for their turn in the archive, at most. It bounds the
    /// memory of the tiles that are made and not yet written.
    const BATCH: usize = 256;

    const Par = struct {
        c: *TileGenCtx,
        next: std.atomic.Value(usize),
        lo: usize,
        hi: usize,
        made: []anyerror!?[]u8,
    };

    /// A thread beside the caller, for one batch.
    fn parWork(p: *Par) void {
        var scratch = std.heap.ArenaAllocator.init(p.c.gpa);
        defer scratch.deinit();
        var lines = std.heap.ArenaAllocator.init(p.c.gpa);
        defer lines.deinit();
        parTake(p, &lines, &scratch);
    }

    fn parTake(p: *Par, lines: *std.heap.ArenaAllocator, scratch: *std.heap.ArenaAllocator) void {
        while (true) {
            const i = p.next.fetchAdd(1, .monotonic);
            if (i >= p.hi) return;
            p.made[i - p.lo] = p.c.make(lines, i, scratch.allocator());
            _ = scratch.reset(.retain_capacity);
        }
    }

    /// Makes and writes the tiles of all `n` indexes. With `threads` above 1, that
    /// many threads make the tiles of a batch side by side, and this thread writes
    /// them in the order of their index.
    fn run(c: *TileGenCtx, n: usize, threads: usize) void {
        if (@import("builtin").single_threaded or (threads <= 1 and spare == null) or n < 2) {
            var scratch = std.heap.ArenaAllocator.init(c.gpa);
            defer scratch.deinit();
            for (0..n) |i| {
                c.failed catch return;
                c.put(i, c.make(&c.lines, i, scratch.allocator()));
                _ = scratch.reset(.retain_capacity);
            }
            return;
        }
        const made = c.gpa.alloc(anyerror!?[]u8, @min(n, BATCH)) catch {
            c.failed = error.OutOfMemory;
            return;
        };
        defer c.gpa.free(made);
        // This thread keeps its memory from batch to batch, as with one thread.
        var scratch = std.heap.ArenaAllocator.init(c.gpa);
        defer scratch.deinit();
        var lo: usize = 0;
        while (lo < n) : (lo += BATCH) {
            c.failed catch return;
            const hi = @min(n, lo + BATCH);
            @memset(made[0 .. hi - lo], null);
            var p = Par{ .c = c, .next = .init(lo), .lo = lo, .hi = hi, .made = made };
            var pool: [MAX_TILE_THREADS]std.Thread = undefined;
            var spawned: usize = 0;
            // The workers that have no chart any more help with this batch.
            const own = @min(@max(threads, 1), hi - lo, MAX_TILE_THREADS + 1);
            const lent = takeSpare(@min(hi - lo, MAX_TILE_THREADS + 1) - own);
            const want = own + lent;
            while (spawned + 1 < want) : (spawned += 1) pool[spawned] = rank.spawn(.{}, parWork, .{&p}) catch break;
            parTake(&p, &c.lines, &scratch); // this thread makes tiles too
            for (pool[0..spawned]) |t| t.join();
            giveSpare(lent);
            for (lo..hi) |i| c.put(i, made[i - lo]);
        }
    }
};

/// Accumulates the baked tiles across bands and writes the final PMTiles archive.
///
/// `gpa` MUST be a real freeing allocator (e.g. page_allocator), NOT an arena:
/// encodeTile creates and frees a child arena per tile, which an arena
/// backing would turn into a leak of every tile's working set.
/// Receives each baked tile as it is produced. The Baker frees `mvt` right after
/// the call, so the sink must consume/copy what it keeps. This keeps the bake
/// streaming — tiles never accumulate in the Baker — so a low-memory consumer can
/// write tile data straight to disk (see the CLI), while an in-RAM consumer can
/// still collect them (see the C ABI bake). bake_enc stays pure (no fs); the sink
/// owns any I/O.
pub const TileSink = struct {
    ctx: ?*anyopaque,
    func: *const fn (ctx: ?*anyopaque, z: u8, x: u32, y: u32, mvt: []const u8) anyerror!void,
};

pub const Baker = struct {
    gpa: std.mem.Allocator,
    /// The threads that make the tiles of this bake. 1 when each worker of a bake
    /// has a chart of its own. A bake of fewer charts than workers gives the rest
    /// to the tiles (`tile_threads` of the thread that makes the baker).
    tile_threads: usize = 1,
    minzoom: u8,
    maxzoom: u8,
    emitted: std.AutoHashMap(u64, void),
    sink: TileSink,
    // Coarse riders for the NEXT bakeBand call: backends[rider_start..] are
    // strictly-coarser cells that JOIN the pass's tiles wherever their bbox
    // overlaps — the composite clips them to the ground finer coverage leaves —
    // but never enumerate tiles of their own. Set by the driver before
    // bakeBand; consumed (reset to null) by it. null = no riders.
    rider_start: ?usize = null,
    // Overscale fill-up depth for this bake (see FILLUP_DZ; drivers may override
    // from TILE57_FILLUP_DZ).
    fillup_dz: u8 = FILLUP_DZ,
    count: usize = 0, // tiles handed to the sink (cumulative across bands)
    union_b: [4]f64 = .{ 1e9, 1e9, -1e9, -1e9 }, // w, s, e, n
    format: scene.TileFormat = .mvt, // output tile encoding (mvt default; mlt optional)
    pick_attrs: bool = true, // emit per-feature pick-report attrs (s57/cell); off = lean tiles
    feature_links: bool = false, // write LNAM / LNAM_REFS (the S-57 feature links)
    // Cross-pack best-available (bake --existing / tile57_bake_pmtiles context cells):
    // peer packs' M_COVR coverage + cscl, set ONCE by the driver. Folded into the
    // per-tile finest-scale suppression so this pack's overview defers where a peer
    // pack is finer (stops it painting over the peer's sectors). Emits nothing.
    context: []const ContextCell = &.{},
    // Progress denominator (host §3): the caller sets these PER BAND before baking it
    // so the tiles-stage callback can report `done`/`total` as a per-band tile bar
    // (done = self.count - band_base; total = band_total, a planned estimate from
    // plannedTiles). band_total 0 => "unknown" (callback reports total 0, as before).
    band_base: usize = 0,
    band_total: usize = 0,
    // Band label (host §3): the caller sets these per band so the progress callback
    // can report "band <index+1>/<count> <name>". band_name comes from @tagName(band)
    // inside bakeBand; index/count are the ordinal among bands that actually bake.
    band_index: u8 = 0,
    band_count: u8 = 0,

    pub fn init(gpa: std.mem.Allocator, minzoom: u8, maxzoom: u8, sink: TileSink) Baker {
        return .{
            .gpa = gpa,
            .tile_threads = @max(tile_threads, 1),
            .minzoom = minzoom,
            .maxzoom = maxzoom,
            .emitted = std.AutoHashMap(u64, void).init(gpa),
            .sink = sink,
        };
    }

    pub fn deinit(self: *Baker) void {
        self.emitted.deinit();
    }

    /// Union bbox of the baked cells (w, s, e, n) — for the archive header.
    pub fn unionBounds(self: *const Baker) [4]f64 {
        return self.union_b;
    }

    /// Build the tile→contributing-bounds-index map for one band's pass: every
    /// not-yet-emitted (z,x,y) over [minzoom..maxzoom]∩band, clipped to the
    /// super-tile when `clip` is set. Shared by bakeBand (to bake) and plannedTiles
    /// (to count) so the progress denominator can't drift from what's actually
    /// baked. `bounds[i]` = [w,s,e,n]; the map values index into it.
    ///
    /// Band handoff: `spans[own_len..]` are the next-FINER band's carry cells —
    /// they contribute ONLY at this band's max zoom (the finer band's deferred
    /// floor tiles, which this pass bakes with both bands' cells). The own cells'
    /// floor zoom is skipped (.defer_down — the next-coarser pass bakes it the
    /// same way) or the range is extended down to Baker.minzoom (.extend_min, the
    /// coarsest populated band). Caller frees the value lists + the map.
    ///
    /// Sector-figure reach: a cell with light figures (span.light_bbox) also
    /// joins a ring of ceil(lightReachTiles) tiles around that bbox, tagged
    /// REACH_FLAG — legs/arcs generated per tile (emitAugFigures) cross into
    /// neighbouring tiles the raw bbox never touches, and without the ring the
    /// geometry clips exactly at the cell-bbox tile boundary.
    fn buildTileMap(self: *Baker, band: Band, spans: []const CellSpan, own_len: usize, floor: FloorMode, clip: ?TileClip) !std.AutoHashMap(u64, std.ArrayList(u32)) {
        const zr = bandZooms(band);
        var zlo = @max(self.minzoom, zr.min);
        const zhi = @min(self.maxzoom, zr.max);
        // Capped overscale fill-up (spec §3, bounded): a band's OWN cells also
        // enumerate FILLUP_DZ zooms past the band's native max. Finest bakes
        // first + emitted-skip, so the extension lands only on coarse-only
        // ground — rendered overscaled (~X4 at +2, the client HUD warns) instead
        // of the single-source deep-zoom hole (blank water past a band's window
        // wherever nothing finer covers). Past the cap the server 404s absent
        // tiles and MapLibre stretches the deepest ancestor.
        const zext: u8 = @min(self.maxzoom, @max(zr.max, @min(zr.max +| self.fillup_dz, FILLUP_CEIL)));
        switch (floor) {
            // Defer the band's own floor tiles to the next-coarser pass — but only
            // when this pass would otherwise bake them (zlo == the real floor).
            .defer_down => if (zlo == zr.min and zlo <= zhi) {
                zlo += 1;
            },
            .extend_min => zlo = self.minzoom,
        }
        // The deferred-floor zoom the carry cells (bounds[own_len..]) bake at: the
        // band's max — present only when it survives the archive's zoom clamp.
        const carry_z: ?u8 = if (zr.max >= self.minzoom and zr.max <= self.maxzoom) zr.max else null;
        var tilemap = std.AutoHashMap(u64, std.ArrayList(u32)).init(self.gpa);
        errdefer {
            var vit = tilemap.valueIterator();
            while (vit.next()) |v| v.deinit(self.gpa);
            tilemap.deinit();
        }
        const rider_lo = @min(self.rider_start orelse spans.len, spans.len);
        for (spans[0..rider_lo], 0..) |sp, i| {
            const b = sp.bounds;
            var z = zlo;
            var zend = zext;
            // Carry (finer-band) cells normally contribute only at the deferred
            // floor (carry_z = this band's max). In the coarsest (.extend_min) pass
            // they ALSO ride the below-window extend zooms [zlo..carry_z-1] as
            // cross-band HOLE-FILL candidates (tagged HOLEFILL_FLAG; gen keeps them
            // only where the in-window band leaves an M_COVR hole). Other passes
            // keep the floor-only behaviour.
            var holefill_top: ?u8 = null;
            if (i >= own_len) {
                const cz = carry_z orelse continue;
                zend = cz;
                if (floor == .extend_min) {
                    z = zlo;
                    holefill_top = cz;
                } else {
                    z = cz;
                }
            } else if (zlo > zext) continue;
            while (z <= zend) : (z += 1) {
                const holefill_z = if (holefill_top) |top| z < top else false;
                const tag: u32 = if (holefill_z) HOLEFILL_FLAG else 0;
                const nw = lonLatToTile(b[0], b[3], z);
                const se = lonLatToTile(b[2], b[1], z);
                // Clamp the cell's tile span to the super-tile's tile range at z
                // (clip.zs <= zlo <= z, so the shift is non-negative).
                var xlo = nw[0];
                var xhi = se[0];
                var ylo = nw[1];
                var yhi = se[1];
                if (clip) |cl| {
                    const shift: u5 = @intCast(z - cl.zs);
                    xlo = @max(xlo, cl.sx << shift);
                    xhi = @min(xhi, ((cl.sx + 1) << shift) - 1);
                    ylo = @max(ylo, cl.sy << shift);
                    yhi = @min(yhi, ((cl.sy + 1) << shift) - 1);
                }
                var ty = ylo;
                while (ty <= yhi) : (ty += 1) {
                    var tx = xlo;
                    while (tx <= xhi) : (tx += 1) {
                        const key = tileKey(z, tx, ty);
                        if (self.emitted.contains(key)) continue; // a finer band has it
                        const gop = try tilemap.getOrPut(key);
                        if (!gop.found_existing) gop.value_ptr.* = std.ArrayList(u32).empty;
                        try addOnce(self.gpa, gop.value_ptr, @intCast(i), tag);
                    }
                }
                // Sector-figure reach ring: the tiles within ceil(reach) of the
                // cell's light bbox that the raw span above did NOT address. The
                // cell rides them tagged REACH_FLAG (figures only) so its legs/
                // arcs continue across the bbox tile boundary. Skipped for a
                // below-window hole-fill rider (it contributes fills only where
                // there's a coverage hole, not stray light figures at overview zoom).
                if (holefill_z) continue;
                const lb = sp.light_bbox orelse continue;
                const reach = tile.lightBoxReachTiles(sp.light_range_m, z, lb);
                // Saturating: the range comes from a light's attributes, and
                // the box below clamps to the tile grid.
                const m: u32 = numcast.satInt(u32, @ceil(reach));
                const max_idx: u32 = @intCast((@as(u64, 2) << @intCast(z)) - 1);
                const lnw = lonLatToTile(lb[0], lb[3], z);
                const lse = lonLatToTile(lb[2], lb[1], z);
                var rxlo = lnw[0] -| m;
                var rxhi = @min(lse[0] +| m, max_idx);
                var rylo = lnw[1] -| m;
                var ryhi = @min(lse[1] +| m, max_idx);
                if (clip) |cl| {
                    const shift: u5 = @intCast(z - cl.zs);
                    rxlo = @max(rxlo, cl.sx << shift);
                    rxhi = @min(rxhi, ((cl.sx + 1) << shift) - 1);
                    rylo = @max(rylo, cl.sy << shift);
                    ryhi = @min(ryhi, ((cl.sy + 1) << shift) - 1);
                }
                var ry = rylo;
                while (ry <= ryhi) : (ry += 1) {
                    var rx = rxlo;
                    while (rx <= rxhi) : (rx += 1) {
                        if (rx >= xlo and rx <= xhi and ry >= ylo and ry <= yhi) continue; // raw span has it
                        const key = tileKey(z, rx, ry);
                        if (self.emitted.contains(key)) continue; // a finer band has it
                        const gop = try tilemap.getOrPut(key);
                        if (!gop.found_existing) gop.value_ptr.* = std.ArrayList(u32).empty;
                        try addOnce(self.gpa, gop.value_ptr, @intCast(i), REACH_FLAG);
                    }
                }
            }
        }
        // Coarse riders (spans[rider_lo..]): join every ALREADY-mapped tile their
        // bbox overlaps as extra contributors. The composite clips them to the
        // ground the finer coverage leaves (the finer-band bbox-edge tiles
        // need the coarser neighbour's content), and a rider that wins a
        // hole beyond X2 hatches OVERSC01 like any overscale-displayed cell.
        if (rider_lo < spans.len) {
            var rit = tilemap.iterator();
            while (rit.next()) |e| {
                const key = e.key_ptr.*;
                const tz: u8 = @intCast(key >> 48);
                const tx: u32 = @intCast((key >> 24) & 0xFFFFFF);
                const ty: u32 = @intCast(key & 0xFFFFFF);
                const tbll = tile.tileBoundsLonLat(tz, tx, ty);
                for (spans[rider_lo..], rider_lo..) |sp, i| {
                    const b = sp.bounds;
                    if (b[0] > tbll[2] or b[2] < tbll[0] or b[1] > tbll[3] or b[3] < tbll[1]) continue;
                    try e.value_ptr.append(self.gpa, @intCast(i));
                }
            }
        }
        return tilemap;
    }

    /// One tile of the bake of one chart from zoom 0 to the last zoom of its band, before
    /// its compression, in `gpa`. Null: the archive has no tile there.
    pub fn oneTile(gpa: std.mem.Allocator, be: *Backend, format: scene.TileFormat, z: u8, x: u32, y: u32) !?[]u8 {
        const band = bandOf(be.cscl);
        if (z > bandZooms(band).max) return null;
        var baker = Baker.init(gpa, z, z, .{ .ctx = null, .func = undefined });
        defer baker.deinit();
        const span = CellSpan{ .bounds = be.bounds, .light_bbox = be.light_bbox, .light_range_m = be.light_range_m };
        const key = tileKey(z, x, y);
        // A chart over the 180th meridian has the tile one turn past the end of the grid.
        var rides: ?u32 = null;
        for ([_]u32{ x, x + (@as(u32, 1) << @intCast(z)) }) |column| {
            var tilemap = try baker.buildTileMap(band, &.{span}, 1, .extend_min, .{ .zs = z, .sx = column, .sy = y });
            defer {
                var vit = tilemap.valueIterator();
                while (vit.next()) |v| v.deinit(gpa);
                tilemap.deinit();
            }
            const list = tilemap.get(key) orelse continue;
            // The ground of the chart goes before the reach of its lights.
            rides = @min(rides orelse list.items[0], list.items[0]);
        }
        const rider = rides orelse return null;
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        var c = TileGenCtx{ .keys = &.{key}, .idx_lists = &.{&.{rider}}, .baker = &baker, .backends = be[0..1], .gpa = gpa, .lines = .init(gpa), .format = format };
        defer c.lines.deinit();
        const bytes = try c.encode(&c.lines, 0, arena.allocator());
        return if (bytes.len == 0) null else try gpa.dupe(u8, bytes);
    }

    /// Planned tile count for a band's pass (host §3 progress denominator): the
    /// distinct not-yet-emitted tiles their spans cover. A planned ESTIMATE — the
    /// caller may pass cheap peek-bboxes (+ attr-scan light reach) while the real
    /// bake uses slightly tighter loaded bounds — matching the Go baker's up-front
    /// planned count. `own_len` / `floor` mirror bakeBand (spans[own_len..] = the
    /// carry cells). 0 on OOM.
    pub fn plannedTiles(self: *Baker, band: Band, spans: []const CellSpan, own_len: usize, floor: FloorMode, clip: ?TileClip) usize {
        var tm = self.buildTileMap(band, spans, own_len, floor, clip) catch return 0;
        defer {
            var vit = tm.valueIterator();
            while (vit.next()) |v| v.deinit(self.gpa);
            tm.deinit();
        }
        return tm.count();
    }

    /// Bake one band's pass. `backends[0..own_len]` are the band's own already-
    /// parsed+portrayed cells; `backends[own_len..]` are the next-FINER band's
    /// cells, still alive from the previous pass, contributing only at this band's
    /// max zoom — the finer band's DEFERRED floor tiles, baked here with both
    /// bands' cells so the coarser band carries down scamin-aware (band handoff).
    /// Tiles a finer band already emitted are skipped (call bands finest →
    /// coarsest). All cells must stay valid for the duration of this call; the
    /// caller may free the own cells after the NEXT-coarser pass (or now, when
    /// `floor` is .extend_min — nothing was deferred).
    pub fn bakeBand(self: *Baker, band: Band, backends: []Backend, own_len: usize, floor: FloorMode, clip: ?TileClip, progress: Progress, ctx: ?*anyopaque) !void {
        defer self.rider_start = null; // one-shot (see the field)
        if (backends.len == 0) return;

        // Cell spans (drive the tile map: bounds + light-figure reach) + the
        // running union bbox for the header.
        const spans = try self.gpa.alloc(CellSpan, backends.len);
        defer self.gpa.free(spans);
        for (backends, 0..) |be, i| {
            spans[i] = .{ .bounds = be.bounds, .light_bbox = be.light_bbox, .light_range_m = be.light_range_m };
            self.union_b[0] = @min(self.union_b[0], be.bounds[0]);
            self.union_b[1] = @min(self.union_b[1], be.bounds[1]);
            self.union_b[2] = @max(self.union_b[2], be.bounds[2]);
            self.union_b[3] = @max(self.union_b[3], be.bounds[3]);
        }

        // Map this pass's not-yet-emitted tiles -> contributing cell indices.
        var tilemap = try self.buildTileMap(band, spans, own_len, floor, clip);
        defer {
            var vit = tilemap.valueIterator();
            while (vit.next()) |v| v.deinit(self.gpa);
            tilemap.deinit();
        }

        // Generate this band's tiles, and write each one when it is done.
        const n = tilemap.count();
        const keys = try self.gpa.alloc(u64, n);
        defer self.gpa.free(keys);
        const idx_lists = try self.gpa.alloc([]const u32, n);
        defer self.gpa.free(idx_lists);
        {
            var it = tilemap.iterator();
            var j: usize = 0;
            while (it.next()) |e| : (j += 1) {
                keys[j] = e.key_ptr.*;
                idx_lists[j] = e.value_ptr.items;
            }
        }

        // The band's navigational-purpose name for the progress label (static,
        // NUL-terminated — @tagName is a comptime string literal, safe across the ABI).
        const bname: [*:0]const u8 = @tagName(band).ptr;
        var done = std.atomic.Value(usize).init(0);
        var tg = TileGenCtx{ .keys = keys, .idx_lists = idx_lists, .baker = self, .backends = backends, .gpa = self.gpa, .lines = .init(self.gpa), .format = self.format, .pick_attrs = self.pick_attrs, .feature_links = self.feature_links, .context = self.context, .progress = progress, .pctx = ctx, .base = self.count, .band_base = self.band_base, .band_total = self.band_total, .band_index = self.band_index, .band_count = self.band_count, .band_name = bname, .done = &done };
        defer tg.lines.deinit();
        tg.run(n, self.tile_threads);
        try tg.failed;

        if (progress) |cb| cb(ctx, 1, self.count - self.band_base, self.band_total, self.band_index, self.band_count, bname);
    }

    /// Bake a band's FILL-DOWN tiles: the zooms BELOW its native window
    /// (bandZooms(band).min) at the areas where it is the coarsest band covering
    /// the ground. `extend_min` gives the *globally* coarsest populated band a
    /// fill to minzoom, but a location covered only by bands FINER than that one
    /// (e.g. a bay charted just by coastal/approach cells while the pack's only
    /// overview cells lie elsewhere) gets no low-zoom tiles — the district-pack
    /// "empty z6–z8 hole". The live tileRefs path fills such a tile from the
    /// coarsest cell whose bbox overlaps it (fallbackBand); this mirrors that in
    /// the banded bake so a bundle bake matches the live oracle.
    ///
    /// `coarser` = the footprints of every strictly-coarser populated band's
    /// cells (bbox + that band's max zoom). A fill-down tile is skipped where any
    /// such box with `max_z >= z` overlaps it — that coarser band produces the
    /// tile (natively or via its own fill), so it owns it (coarsest-covering
    /// wins). `backends` should already be filtered by the caller to the cells
    /// not wholly blanketed by a coarser band (coveredByCoarser) so no work is
    /// wasted loading fully-covered cells. Call AFTER the band's bakeBand pass
    /// (finest→coarsest), with the same overlay/emitted state.
    pub fn bakeFillDown(self: *Baker, band: Band, backends: []Backend, coarser: []const CoarserBox, progress: Progress, ctx: ?*anyopaque) !void {
        if (backends.len == 0) return;
        if (fillDownZooms(band, self.minzoom, self.maxzoom) == null) return;

        const spans = try self.gpa.alloc(CellSpan, backends.len);
        defer self.gpa.free(spans);
        for (backends, 0..) |be, i| {
            // These cells were already union'd into the header by their bakeBand
            // pass; re-min/max is idempotent, so union stays correct even for a
            // cell that only ever contributes fill-down tiles.
            spans[i] = .{ .bounds = be.bounds, .light_bbox = be.light_bbox, .light_range_m = be.light_range_m };
            self.union_b[0] = @min(self.union_b[0], be.bounds[0]);
            self.union_b[1] = @min(self.union_b[1], be.bounds[1]);
            self.union_b[2] = @max(self.union_b[2], be.bounds[2]);
            self.union_b[3] = @max(self.union_b[3], be.bounds[3]);
        }

        var tilemap = try self.buildFillDownMap(band, spans, coarser);
        defer {
            var vit = tilemap.valueIterator();
            while (vit.next()) |v| v.deinit(self.gpa);
            tilemap.deinit();
        }

        // Generate + collect exactly like bakeBand (kept separate so bakeBand
        // stays byte-identical; fill-down tiles are below the band's window so no
        // finer cell rides them — the overscale-hatch default of "off" is right).
        const n = tilemap.count();
        if (n == 0) return;
        const keys = try self.gpa.alloc(u64, n);
        defer self.gpa.free(keys);
        const idx_lists = try self.gpa.alloc([]const u32, n);
        defer self.gpa.free(idx_lists);
        {
            var it = tilemap.iterator();
            var j: usize = 0;
            while (it.next()) |e| : (j += 1) {
                keys[j] = e.key_ptr.*;
                idx_lists[j] = e.value_ptr.items;
            }
        }

        const bname: [*:0]const u8 = @tagName(band).ptr;
        var done = std.atomic.Value(usize).init(0);
        var tg = TileGenCtx{ .keys = keys, .idx_lists = idx_lists, .baker = self, .backends = backends, .gpa = self.gpa, .lines = .init(self.gpa), .format = self.format, .pick_attrs = self.pick_attrs, .feature_links = self.feature_links, .context = self.context, .progress = progress, .pctx = ctx, .base = self.count, .band_base = self.band_base, .band_total = self.band_total, .band_index = self.band_index, .band_count = self.band_count, .band_name = bname, .done = &done };
        defer tg.lines.deinit();
        tg.run(n, self.tile_threads);
        try tg.failed;

        if (progress) |cb| cb(ctx, 1, self.count - self.band_base, self.band_total, self.band_index, self.band_count, bname);
    }

    /// Build the fill-down tile→contributor map (see bakeFillDown): every
    /// not-yet-emitted (z,x,y) with z in [minzoom .. band.min-1] a cell's bbox
    /// covers, EXCEPT those a strictly-coarser producing band already owns.
    fn buildFillDownMap(self: *Baker, band: Band, spans: []const CellSpan, coarser: []const CoarserBox) !std.AutoHashMap(u64, std.ArrayList(u32)) {
        var tilemap = std.AutoHashMap(u64, std.ArrayList(u32)).init(self.gpa);
        errdefer {
            var vit = tilemap.valueIterator();
            while (vit.next()) |v| v.deinit(self.gpa);
            tilemap.deinit();
        }
        const fz = fillDownZooms(band, self.minzoom, self.maxzoom) orelse return tilemap;
        for (spans, 0..) |sp, i| {
            const b = sp.bounds;
            var z = fz.min;
            while (z <= fz.max) : (z += 1) {
                const nw = lonLatToTile(b[0], b[3], z);
                const se = lonLatToTile(b[2], b[1], z);
                var ty = nw[1];
                while (ty <= se[1]) : (ty += 1) {
                    var tx = nw[0];
                    while (tx <= se[0]) : (tx += 1) {
                        const key = tileKey(z, tx, ty);
                        if (self.emitted.contains(key)) continue; // a finer/coarser band has it
                        const tb = tile.tileBoundsLonLat(z, tx, ty); // [w,s,e,n]
                        var gated = false;
                        for (coarser) |cb| {
                            if (cb.max_z >= z and bboxOverlap(cb.bbox, tb)) {
                                gated = true;
                                break;
                            }
                        }
                        if (gated) continue; // the coarser band owns this tile
                        const gop = try tilemap.getOrPut(key);
                        if (!gop.found_existing) gop.value_ptr.* = std.ArrayList(u32).empty;
                        try addOnce(self.gpa, gop.value_ptr, @intCast(i), 0);
                    }
                }
            }
        }
        return tilemap;
    }
};

/// A strictly-coarser band's cell footprint for the fill-down gate: the cell's
/// bbox [w,s,e,n] and the max zoom its band produces tiles at
/// (bandZooms(band).max). A fill-down tile at zoom z is owned by the coarser
/// band where any such box with `max_z >= z` overlaps it (that band produces the
/// tile natively or via its own fill), matching the live fallbackBand
/// "coarsest-covering wins".
pub const CoarserBox = struct { bbox: [4]f64, max_z: u8 };

fn bboxOverlap(a: [4]f64, b: [4]f64) bool {
    return a[0] <= b[2] and a[2] >= b[0] and a[1] <= b[3] and a[3] >= b[1];
}

/// Whether a cell's bbox is wholly inside some single strictly-coarser cell's
/// bbox — the cheap driver-side pre-filter that skips loading a cell for the
/// fill-down pass when a coarser band certainly blankets it (the per-tile gate
/// would suppress all its fill-down tiles anyway). Conservative: a cell covered
/// only by a UNION of coarser boxes is still loaded, then contributes nothing.
pub fn coveredByCoarser(bbox: [4]f64, coarser: []const CoarserBox) bool {
    for (coarser) |c| {
        if (bbox[0] >= c.bbox[0] and bbox[2] <= c.bbox[2] and
            bbox[1] >= c.bbox[1] and bbox[3] <= c.bbox[3]) return true;
    }
    return false;
}

/// A band's fill-down zoom span under the archive clamp: [minzoom ..
/// min(maxzoom, band.min-1)] — the zooms below its native window it must fill
/// where it is the coarsest covering band. Null when the band is the coarsest
/// (min==0, nothing below) or the span is empty under the clamp.
pub fn fillDownZooms(band: Band, minzoom: u8, maxzoom: u8) ?ZoomRange {
    const fl = bandZooms(band).min;
    if (fl == 0) return null;
    const zhi = @min(maxzoom, fl - 1);
    if (minzoom > zhi) return null;
    return .{ .min = minzoom, .max = zhi };
}

test "floorDeferred / passHasWork: clamp-aware deferral + carry hosting" {
    // Coastal's floor (9) defers whenever 9 survives the clamp.
    try std.testing.expect(floorDeferred(.coastal, 0, 16));
    try std.testing.expect(!floorDeferred(.coastal, 10, 16)); // floor below minzoom
    try std.testing.expect(!floorDeferred(.coastal, 0, 8)); // floor above maxzoom

    // A deferring band with cells still has work above its floor…
    try std.testing.expect(passHasWork(.coastal, 0, 16, 3, 0, .defer_down));
    // …but a single-zoom clamp that IS the floor leaves it nothing of its own.
    try std.testing.expect(!passHasWork(.coastal, 9, 9, 3, 0, .defer_down));
    // A band with no own cells runs anyway when the finer band deferred into it.
    try std.testing.expect(passHasWork(.general, 9, 9, 0, 3, .defer_down));
    // Carry whose deferred floor (this band's max) is out of clamp: no work.
    try std.testing.expect(!passHasWork(.approach, 9, 9, 0, 3, .defer_down));
    // The coarsest populated band extends down to minzoom instead of deferring.
    try std.testing.expect(passHasWork(.general, 0, 6, 2, 0, .extend_min));
    try std.testing.expect(!passHasWork(.general, 0, 6, 2, 0, .defer_down));
}

// ---- band-handoff integration: deferral + carry through a real bake ---------

const gzip = @import("tiles").gzip;
const mvt = @import("tiles").mvt;

// Sink collecting every (z,x,y) + gzipped tile for the deferral test.
const CollectSink = struct {
    a: std.mem.Allocator,
    tiles: std.AutoHashMap(u64, []u8),

    fn run(ctx: ?*anyopaque, z: u8, x: u32, y: u32, bytes: []const u8) anyerror!void {
        const self: *CollectSink = @ptrCast(@alignCast(ctx.?));
        try self.tiles.put(tileKey(z, x, y), try self.a.dupe(u8, bytes));
    }
};

// A minimal synthetic cell: one isolated node at (lon,lat) + one point feature
// referencing it, carrying a SCAMIN attribute. Portrayal is supplied verbatim.
fn testCell(gpa: std.mem.Allocator, lon: f64, lat: f64, cscl: i32, feats: []const s57.Feature) !s57.Cell {
    var cell = s57.Cell{
        .params = .{ .cscl = cscl },
        .vectors = &.{},
        .features = feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(gpa),
        .edges = std.AutoHashMap(u32, usize).init(gpa),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(gpa),
        .arena = std.heap.ArenaAllocator.init(gpa),
    };
    try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(lon, lat));
    return cell;
}

fn findIntProp(props: []const mvt.Prop, key: []const u8) ?i64 {
    for (props) |pr| if (std.mem.eql(u8, pr.key, key)) return switch (pr.value) {
        .int => |v| v,
        .uint => |v| @intCast(v),
        else => null,
    };
    return null;
}

test "composite floor tile: the finer cell owns the ground (no carried smax copy)" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    // Two cells at the same location near (0.35, 0.35): a coastal 1:200k with its
    // bulk gated SCAMIN 260000, and a general 1:1.2M with SCAMIN 800000, both
    // with the SAME blanket M_COVR. Under the coverage-clipped composite the
    // fine cell owns all the ground it covers at the shared z9 floor tile: its
    // own point emits untagged, and the coarse copy is geometrically clipped
    // (coveredByFiner) — never carried with an smax handoff tag.
    const scamin_attr = [_]s57.Attr{.{ .code = 133, .value = "260000" }}; // SCAMIN
    const fine_feats = [_]s57.Feature{.{
        .rcnm = 0,
        .rcid = 1,
        .prim = 1,
        .objl = 14,
        .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }},
        .attrs = &scamin_attr,
    }};
    const coarse_attr = [_]s57.Attr{.{ .code = 133, .value = "800000" }};
    const coarse_feats = [_]s57.Feature{.{
        .rcnm = 0,
        .rcid = 1,
        .prim = 1,
        .objl = 14,
        .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }},
        .attrs = &coarse_attr,
    }};
    var fine_cell = try testCell(gpa, 0.35, 0.35, 200_000, &fine_feats);
    defer fine_cell.deinit();
    var coarse_cell = try testCell(gpa, 0.35, 0.35, 1_200_000, &coarse_feats);
    defer coarse_cell.deinit();

    const ring = [_]s57.LonLat{
        s57.LonLat.init(-2, -2), s57.LonLat.init(3, -2),
        s57.LonLat.init(3, 3),   s57.LonLat.init(-2, 3),
        s57.LonLat.init(-2, -2),
    };
    const rings = [_][]const s57.LonLat{&ring};
    const cover = [_][]const []const s57.LonLat{&rings};
    const bounds = [4]f64{ 0.2, 0.2, 0.5, 0.5 };
    const streams = [_]?[]const u8{"DrawingPriority:7;PointInstruction:BOYLAT01"};
    const fine_scamins = [_]u32{260_000};
    const coarse_scamins = [_]u32{800_000};
    // Per-feature bbox of the single point — the composite's coveredByFiner test
    // keys on it (a real bake gets this from portrayCell).
    const pt_bbox = [_]?[4]f64{.{ 0.35, 0.35, 0.35, 0.35 }};

    var fine = Backend{ .cell = fine_cell, .portrayal = &streams, .bounds = bounds, .cscl = 200_000, .coverage = &cover, .scamins = &fine_scamins, .feat_bbox = &pt_bbox };
    const coarse = Backend{ .cell = coarse_cell, .portrayal = &streams, .bounds = bounds, .cscl = 1_200_000, .coverage = &cover, .scamins = &coarse_scamins, .feat_bbox = &pt_bbox };

    var sink = CollectSink{ .a = a, .tiles = std.AutoHashMap(u64, []u8).init(a) };
    var baker = Baker.init(gpa, 7, 10, .{ .ctx = &sink, .func = CollectSink.run });
    defer baker.deinit();

    // Coastal pass (deferred floor): only z10 tiles may be emitted, never z9.
    try baker.bakeBand(.coastal, (&fine)[0..1], 1, .defer_down, null, null, null);
    var it = sink.tiles.keyIterator();
    while (it.next()) |k| try std.testing.expectEqual(@as(u64, 10), k.* >> 48);
    try std.testing.expect(sink.tiles.count() > 0);

    // General pass (coarsest populated): own cells + the coastal carry. The z9
    // floor tile exists; only the FINE cell's point survives the composite.
    var both = [_]Backend{ coarse, fine };
    try baker.bakeBand(.general, &both, 1, .extend_min, null, null, null);
    const t9 = lonLatToTile(0.35, 0.35, 9);
    const bytes = sink.tiles.get(tileKey(9, t9[0], t9[1])) orelse return error.TestUnexpectedResult;
    const raw = try gzip.decompress(a, bytes, gzip.max_tile);
    const layers = try mvt.decode(a, raw);
    var fine_pts: usize = 0;
    var coarse_pts: usize = 0;
    for (layers) |L| {
        // v2 schema: SCAMIN points fold into the merged `point_symbols` layer; the
        // scamin-prop filter below selects the SCAMIN-bearing ones.
        if (!std.mem.eql(u8, L.name, "point_symbols")) continue;
        for (L.features) |f| {
            const scamin = findIntProp(f.properties, "scamin") orelse continue;
            const smax = findIntProp(f.properties, "smax");
            if (scamin == @max(260_000, effScaminFloor(200_000))) {
                // The fine band's own point, its SCAMIN clamped to the coastal
                // floor denominator (effScamin, spec §4): it shows the moment
                // its tile exists, with no band-floor blank window. Never smax-tagged.
                try std.testing.expectEqual(@as(?i64, null), smax);
                fine_pts += 1;
            } else if (scamin == 800_000) {
                coarse_pts += 1;
            }
        }
    }
    try std.testing.expectEqual(@as(usize, 1), fine_pts);
    // The coarse copy is GEOMETRICALLY clipped (the fine cell's M_COVR contains
    // its position — coveredByFiner), not carried with an smax tag: the
    // coverage-clipped composite replaced the scamin-aware carry-down.
    try std.testing.expectEqual(@as(usize, 0), coarse_pts);

    // The extend_min pass also filled below the general floor (z7 exists via the
    // coarsest-band extension even though nothing coarser was baked).
    const t7 = lonLatToTile(0.35, 0.35, 7);
    try std.testing.expect(sink.tiles.get(tileKey(7, t7[0], t7[1])) != null);
}

test "bake stamps the cell's own navigational band on every feature" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    // Every baked feature carries a `band` tile property. scene/replay.zig reads it
    // back (the archive has no cell to ask) and render/gpu.zig belowBandWindow gates
    // symbol declutter on it. The value must be the band of the cell's OWN
    // compilation scale. CellRef.band's 0 default is the berthing band, whose zoom
    // window starts at 16, so an unstamped harbor cell loses its symbols below z16.
    const feats = [_]s57.Feature{.{
        .rcnm = 0,
        .rcid = 1,
        .prim = 1,
        .objl = 14,
        .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }},
    }};
    const ring = [_]s57.LonLat{
        s57.LonLat.init(-2, -2), s57.LonLat.init(3, -2),
        s57.LonLat.init(3, 3),   s57.LonLat.init(-2, 3),
        s57.LonLat.init(-2, -2),
    };
    const rings = [_][]const s57.LonLat{&ring};
    const cover = [_][]const []const s57.LonLat{&rings};
    const bounds = [4]f64{ 0.2, 0.2, 0.5, 0.5 };
    const streams = [_]?[]const u8{"DrawingPriority:7;PointInstruction:BOYLAT01"};

    // Two compilation scales, so a hardcoded band cannot pass: 1:12,000 is the
    // harbor band (ordinal 1) and 1:200,000 is the coastal band (ordinal 3). Each
    // bakes over one zoom inside its own band window, so the tile is singular.
    const Case = struct { cscl: i32, band: Band, z: u8 };
    const cases = [_]Case{
        .{ .cscl = 12_000, .band = .harbor, .z = 13 },
        .{ .cscl = 200_000, .band = .coastal, .z = 11 },
    };
    for (cases) |c| {
        var cell = try testCell(gpa, 0.35, 0.35, c.cscl, &feats);
        defer cell.deinit();
        var be = Backend{ .cell = cell, .portrayal = &streams, .bounds = bounds, .cscl = c.cscl, .coverage = &cover };

        var sink = CollectSink{ .a = a, .tiles = std.AutoHashMap(u64, []u8).init(a) };
        var baker = Baker.init(gpa, c.z, c.z, .{ .ctx = &sink, .func = CollectSink.run });
        defer baker.deinit();
        try baker.bakeBand(c.band, (&be)[0..1], 1, .extend_min, null, null, null);

        const t = lonLatToTile(0.35, 0.35, c.z);
        const bytes = sink.tiles.get(tileKey(c.z, t[0], t[1])) orelse return error.TestUnexpectedResult;
        const raw = try gzip.decompress(a, bytes, gzip.max_tile);
        const layers = try mvt.decode(a, raw);
        var n: usize = 0;
        for (layers) |L| {
            for (L.features) |f| {
                try std.testing.expectEqual(@as(?i64, @backingInt(c.band)), findIntProp(f.properties, "band"));
                n += 1;
            }
        }
        // An empty tile must not pass the loop above by having nothing to check.
        try std.testing.expect(n > 0);
    }
}

test "fillDownZooms / coveredByCoarser" {
    // Below-window fill span = [minzoom .. band.min-1], clamped; coarsest band and
    // clamped-out spans yield null.
    try std.testing.expectEqual(@as(?ZoomRange, .{ .min = 0, .max = 8 }), fillDownZooms(.coastal, 0, 12));
    try std.testing.expectEqual(@as(?ZoomRange, .{ .min = 3, .max = 8 }), fillDownZooms(.coastal, 3, 12));
    try std.testing.expectEqual(@as(?ZoomRange, null), fillDownZooms(.overview, 0, 12)); // coarsest: nothing below
    try std.testing.expectEqual(@as(?ZoomRange, null), fillDownZooms(.coastal, 9, 12)); // minzoom >= floor
    try std.testing.expectEqual(@as(?ZoomRange, .{ .min = 8, .max = 10 }), fillDownZooms(.approach, 8, 12)); // below approach.min=11
    try std.testing.expectEqual(@as(?ZoomRange, null), fillDownZooms(.approach, 11, 12)); // clamped out (min>=floor)

    const boxes = [_]CoarserBox{.{ .bbox = .{ -80, 30, -70, 40 }, .max_z = 7 }};
    try std.testing.expect(coveredByCoarser(.{ -76, 38, -75, 39 }, &boxes)); // inside
    try std.testing.expect(!coveredByCoarser(.{ -76, 38, -69, 39 }, &boxes)); // spills east
    try std.testing.expect(!coveredByCoarser(.{ -76, 38, -75, 39 }, &.{})); // nothing coarser
}

test "fill-down map: coastal-only area fills below its window; a covering coarser band gates it" {
    const gpa = std.testing.allocator;
    var sink = CollectSink{ .a = gpa, .tiles = std.AutoHashMap(u64, []u8).init(gpa) };
    defer sink.tiles.deinit();
    var baker = Baker.init(gpa, 0, 12, .{ .ctx = &sink, .func = CollectSink.run });
    defer baker.deinit();

    // A coastal cell over a bay (~ -76.45, 38.90). Fill-down zooms are 0..8.
    const bay = [4]f64{ -76.6, 38.8, -76.3, 39.0 };
    const spans = [_]CellSpan{.{ .bounds = bay }};
    const t8 = lonLatToTile(-76.45, 38.90, 8);
    const t6 = lonLatToTile(-76.45, 38.90, 6);

    const freeMap = struct {
        fn f(m: *std.AutoHashMap(u64, std.ArrayList(u32)), g: std.mem.Allocator) void {
            var vit = m.valueIterator();
            while (vit.next()) |v| v.deinit(g);
            m.deinit();
        }
    }.f;

    // No coarser band covers the bay: every z0..8 tile it touches fills (the fix —
    // old behavior baked none of these, leaving the district-pack z6–z8 hole).
    {
        var m = try baker.buildFillDownMap(.coastal, &spans, &.{});
        defer freeMap(&m, gpa);
        try std.testing.expect(m.count() > 0);
        try std.testing.expect(m.contains(tileKey(8, t8[0], t8[1])));
        try std.testing.expect(m.contains(tileKey(6, t6[0], t6[1])));
    }

    // An OVERVIEW cell (max zoom 7) whose bbox covers the bay owns z0..7 — but not
    // z8 (7 < 8), so the coastal cell still fills the inter-band-gap zoom.
    {
        const ov = [_]CoarserBox{.{ .bbox = .{ -78, 38, -75, 40 }, .max_z = bandZooms(.overview).max }};
        var m = try baker.buildFillDownMap(.coastal, &spans, &ov);
        defer freeMap(&m, gpa);
        try std.testing.expect(m.contains(tileKey(8, t8[0], t8[1]))); // z8: not gated
        try std.testing.expect(!m.contains(tileKey(6, t6[0], t6[1]))); // z6: overview owns it
    }

    // A GENERAL cell (max zoom 9) covering the bay produces every z0..8 tile, so
    // the coastal fill-down is fully gated — the reason a subset WITH the general
    // cell present (51-/340-cell sets) never reproduces the hole.
    {
        const gen = [_]CoarserBox{.{ .bbox = .{ -78, 38, -75, 40 }, .max_z = bandZooms(.general).max }};
        var m = try baker.buildFillDownMap(.coastal, &spans, &gen);
        defer freeMap(&m, gpa);
        try std.testing.expectEqual(@as(usize, 0), m.count());
    }

    // A tile a coarser pass already emitted is never re-baked.
    {
        try baker.emitted.put(tileKey(8, t8[0], t8[1]), {});
        var m = try baker.buildFillDownMap(.coastal, &spans, &.{});
        defer freeMap(&m, gpa);
        try std.testing.expect(!m.contains(tileKey(8, t8[0], t8[1])));
    }
}

test "fill-down bake: a coastal-only bay gets low-zoom tiles the overview extend_min misses" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    // A coastal 1:200k cell over a bay near (0.35,0.35); the pack's only OVERVIEW
    // cell sits far away (10.5,10.5) — populated (so IT is the globally-coarsest
    // band the extend_min fill rides), but it does not cover the bay. Without
    // fill-down the bay has no tiles below coastal's window (z<9): the reported
    // district-pack z6–z8 hole.
    // Two features: a SCAMIN-gated buoy (hidden below its display scale: the
    // fill-down tiles have it in a layer of its own that a display with the
    // scale minimum on does not read) and a SCAMIN-less one (land/coast in real cells) that
    // keeps the low-zoom tiles populated.
    const scamin_attr = [_]s57.Attr{.{ .code = 133, .value = "260000" }};
    const feats = [_]s57.Feature{ .{
        .rcnm = 0,
        .rcid = 1,
        .prim = 1,
        .objl = 14,
        .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }},
        .attrs = &scamin_attr,
    }, .{
        .rcnm = 0,
        .rcid = 2,
        .prim = 1,
        .objl = 14,
        .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }},
        .attrs = &.{},
    } };
    var bay_cell = try testCell(gpa, 0.35, 0.35, 200_000, &feats);
    defer bay_cell.deinit();
    var ov_cell = try testCell(gpa, 10.5, 10.5, 3_000_000, &feats);
    defer ov_cell.deinit();

    const ring = [_]s57.LonLat{
        s57.LonLat.init(-2, -2), s57.LonLat.init(3, -2),
        s57.LonLat.init(3, 3),   s57.LonLat.init(-2, 3),
        s57.LonLat.init(-2, -2),
    };
    const rings = [_][]const s57.LonLat{&ring};
    const cover = [_][]const []const s57.LonLat{&rings};
    const bay_bounds = [4]f64{ 0.2, 0.2, 0.5, 0.5 };
    const ov_bounds = [4]f64{ 10.2, 10.2, 10.8, 10.8 };
    const streams = [_]?[]const u8{ "DrawingPriority:7;PointInstruction:BOYLAT01", "DrawingPriority:7;PointInstruction:BOYLAT01" };
    const scamins = [_]u32{260_000};

    var bay = Backend{ .cell = bay_cell, .portrayal = &streams, .bounds = bay_bounds, .cscl = 200_000, .coverage = &cover, .scamins = &scamins };
    var ov = Backend{ .cell = ov_cell, .portrayal = &streams, .bounds = ov_bounds, .cscl = 3_000_000, .coverage = &cover, .scamins = &scamins };

    var sink = CollectSink{ .a = a, .tiles = std.AutoHashMap(u64, []u8).init(a) };
    var baker = Baker.init(gpa, 0, 12, .{ .ctx = &sink, .func = CollectSink.run });
    defer baker.deinit();

    // Driver order (finest→coarsest): coastal native pass, coastal fill-down gated
    // by the strictly-coarser overview footprint, then the overview extend_min pass.
    const overview_box = [_]CoarserBox{.{ .bbox = ov_bounds, .max_z = bandZooms(.overview).max }};
    try baker.bakeBand(.coastal, (&bay)[0..1], 1, .defer_down, null, null, null);
    try baker.bakeFillDown(.coastal, (&bay)[0..1], &overview_box, null, null);
    try baker.bakeBand(.overview, (&ov)[0..1], 1, .extend_min, null, null, null);

    // The bay's below-window tiles now carry content (the fix). Old behavior: none.
    for ([_]u8{ 6, 7, 8 }) |z| {
        const t = lonLatToTile(0.35, 0.35, z);
        try std.testing.expect(sink.tiles.get(tileKey(z, t[0], t[1])) != null);
    }
    // The far-away overview extend_min tiles did not spill onto the bay column.
    const ov_t6 = lonLatToTile(10.5, 10.5, 6);
    const bay_t6 = lonLatToTile(0.35, 0.35, 6);
    try std.testing.expect(sink.tiles.get(tileKey(6, ov_t6[0], ov_t6[1])) != null);
    try std.testing.expect(ov_t6[0] != bay_t6[0] or ov_t6[1] != bay_t6[1]);
}

test "overscale: a coarse cell occluded everywhere by finer coverage emits NO hatch" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    // IDENTICAL coverage: the fine 1:200k cell wins the quilt over the whole tile,
    // so the coarse 1:1.2M cell is the DISPLAYED data NOWHERE. Even though the
    // band-floor carry keeps a coarse copy alive at z9 (its SCAMIN-declutter fill),
    // S-52 §10.1.10.2 shows AP(OVERSC01) only on the smaller-scale ENC area that is
    // actually displayed — so the coarse cell must emit NO hatch, not even
    // through a gap in the finer fills. The fine cell is
    // the finest contributor, so it never hatches either.
    const scamin_attr = [_]s57.Attr{.{ .code = 133, .value = "260000" }};
    const coarse_attr = [_]s57.Attr{.{ .code = 133, .value = "800000" }};
    const catcov_attr = [_]s57.Attr{.{ .code = 18, .value = "1" }}; // CATCOV=1
    const fine_feats = [_]s57.Feature{
        .{ .rcnm = 0, .rcid = 1, .prim = 1, .objl = 14, .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }}, .attrs = &scamin_attr },
        .{ .rcnm = 100, .rcid = 2, .prim = 3, .objl = 302, .attrs = &catcov_attr },
    };
    const coarse_feats = [_]s57.Feature{
        .{ .rcnm = 0, .rcid = 1, .prim = 1, .objl = 14, .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }}, .attrs = &coarse_attr },
        .{ .rcnm = 100, .rcid = 2, .prim = 3, .objl = 302, .attrs = &catcov_attr },
    };
    var fine_cell = try testCell(gpa, 0.35, 0.35, 200_000, &fine_feats);
    defer fine_cell.deinit();
    var coarse_cell = try testCell(gpa, 0.35, 0.35, 1_200_000, &coarse_feats);
    defer coarse_cell.deinit();

    // Both cells cover the whole tile (same big ring).
    var ring = [_]s57.LonLat{ s57.LonLat.init(-2, -2), s57.LonLat.init(3, -2), s57.LonLat.init(3, 3), s57.LonLat.init(-2, 3), s57.LonLat.init(-2, -2) };
    const rings = [_][]const s57.LonLat{&ring};
    const cover = [_][]const []const s57.LonLat{&rings};
    var mparts = [_][]s57.LonLat{&ring};
    const geo = [_]?[][]s57.LonLat{ null, &mparts };
    const bounds = [4]f64{ 0.2, 0.2, 0.5, 0.5 };
    const streams = [_]?[]const u8{ "DrawingPriority:7;PointInstruction:BOYLAT01", null };
    const fine_scamins = [_]u32{260_000};
    const coarse_scamins = [_]u32{800_000};
    var fine = Backend{ .cell = fine_cell, .portrayal = &streams, .geo = &geo, .bounds = bounds, .cscl = 200_000, .coverage = &cover, .scamins = &fine_scamins };
    const coarse = Backend{ .cell = coarse_cell, .portrayal = &streams, .geo = &geo, .bounds = bounds, .cscl = 1_200_000, .coverage = &cover, .scamins = &coarse_scamins };

    var sink = CollectSink{ .a = a, .tiles = std.AutoHashMap(u64, []u8).init(a) };
    var baker = Baker.init(gpa, 7, 10, .{ .ctx = &sink, .func = CollectSink.run });
    defer baker.deinit();
    try baker.bakeBand(.coastal, (&fine)[0..1], 1, .defer_down, null, null, null);
    var both = [_]Backend{ coarse, fine };
    try baker.bakeBand(.general, &both, 1, .extend_min, null, null, null);

    // z9 (band-floor carry) and z10 (whole-view, §10.1.10.1) must BOTH be hatch-free.
    const t9 = lonLatToTile(0.35, 0.35, 9);
    try std.testing.expectEqual(@as(usize, 0), try countOverscHatches(a, &sink, 9, t9[0], t9[1]));
    const t10 = lonLatToTile(0.35, 0.35, 10);
    try std.testing.expectEqual(@as(usize, 0), try countOverscHatches(a, &sink, 10, t10[0], t10[1]));
}

test "overscale: a coarse-only patch beside finer coverage hatches at the X2 gate (S-52 §10.1.10.2)" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    // Genuine scale boundary: the fine 1:200k cell covers only the EAST of the tile
    // (lon >= 0.5); the coarse 1:1.2M cell covers all of it. Over the west/centre
    // the coarse cell WINS the quilt (it is the displayed smaller-scale data) and,
    // with a strictly-finer cell riding the tile, it hatches its coarse-only patch.
    // The hatch carries the X2 gate tag oscl = cscl/OVERSCALE_FACTOR = 600000 (never
    // 1.2M quantized-up, defect 1) and NO smax (it wins outright, not a carry). The
    // fine cell, the finest contributor, still emits no hatch.
    const scamin_attr = [_]s57.Attr{.{ .code = 133, .value = "260000" }};
    const coarse_attr = [_]s57.Attr{.{ .code = 133, .value = "800000" }};
    const catcov_attr = [_]s57.Attr{.{ .code = 18, .value = "1" }};
    const fine_feats = [_]s57.Feature{
        .{ .rcnm = 0, .rcid = 1, .prim = 1, .objl = 14, .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }}, .attrs = &scamin_attr },
        .{ .rcnm = 100, .rcid = 2, .prim = 3, .objl = 302, .attrs = &catcov_attr },
    };
    const coarse_feats = [_]s57.Feature{
        .{ .rcnm = 0, .rcid = 1, .prim = 1, .objl = 14, .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }}, .attrs = &coarse_attr },
        .{ .rcnm = 100, .rcid = 2, .prim = 3, .objl = 302, .attrs = &catcov_attr },
    };
    var fine_cell = try testCell(gpa, 0.35, 0.35, 200_000, &fine_feats);
    defer fine_cell.deinit();
    var coarse_cell = try testCell(gpa, 0.35, 0.35, 1_200_000, &coarse_feats);
    defer coarse_cell.deinit();

    // Coarse covers everything; fine covers only lon >= 0.5 (east of the ~0.35
    // tile centre) so the west + centre sample points are coarse-only.
    var big = [_]s57.LonLat{ s57.LonLat.init(-2, -2), s57.LonLat.init(3, -2), s57.LonLat.init(3, 3), s57.LonLat.init(-2, 3), s57.LonLat.init(-2, -2) };
    var east = [_]s57.LonLat{ s57.LonLat.init(0.5, -2), s57.LonLat.init(3, -2), s57.LonLat.init(3, 3), s57.LonLat.init(0.5, 3), s57.LonLat.init(0.5, -2) };
    const big_rings = [_][]const s57.LonLat{&big};
    const east_rings = [_][]const s57.LonLat{&east};
    const coarse_cover = [_][]const []const s57.LonLat{&big_rings};
    const fine_cover = [_][]const []const s57.LonLat{&east_rings};
    var big_parts = [_][]s57.LonLat{&big};
    var east_parts = [_][]s57.LonLat{&east};
    const coarse_geo = [_]?[][]s57.LonLat{ null, &big_parts };
    const fine_geo = [_]?[][]s57.LonLat{ null, &east_parts };
    const bounds = [4]f64{ 0.2, 0.2, 0.5, 0.5 };
    const streams = [_]?[]const u8{ "DrawingPriority:7;PointInstruction:BOYLAT01", null };
    const fine_scamins = [_]u32{260_000};
    const coarse_scamins = [_]u32{800_000};
    var fine = Backend{ .cell = fine_cell, .portrayal = &streams, .geo = &fine_geo, .bounds = bounds, .cscl = 200_000, .coverage = &fine_cover, .scamins = &fine_scamins };
    const coarse = Backend{ .cell = coarse_cell, .portrayal = &streams, .geo = &coarse_geo, .bounds = bounds, .cscl = 1_200_000, .coverage = &coarse_cover, .scamins = &coarse_scamins };

    var sink = CollectSink{ .a = a, .tiles = std.AutoHashMap(u64, []u8).init(a) };
    var baker = Baker.init(gpa, 7, 10, .{ .ctx = &sink, .func = CollectSink.run });
    defer baker.deinit();
    try baker.bakeBand(.coastal, (&fine)[0..1], 1, .defer_down, null, null, null);
    var both = [_]Backend{ coarse, fine };
    try baker.bakeBand(.general, &both, 1, .extend_min, null, null, null);

    const t9 = lonLatToTile(0.35, 0.35, 9);
    const bytes = sink.tiles.get(tileKey(9, t9[0], t9[1])) orelse return error.TestUnexpectedResult;
    const raw = try gzip.decompress(a, bytes, gzip.max_tile);
    const layers = try mvt.decode(a, raw);
    var fine_hatch: usize = 0;
    var coarse_hatch: usize = 0;
    for (layers) |L| {
        if (!std.mem.eql(u8, L.name, "area_patterns")) continue;
        for (L.features) |f| {
            var is_oversc = false;
            for (f.properties) |pr| if (std.mem.eql(u8, pr.key, "pattern_name")) {
                is_oversc = std.mem.eql(u8, pr.value.string, "OVERSC01");
            };
            if (!is_oversc) continue;
            const oscl = findIntProp(f.properties, "oscl") orelse return error.TestUnexpectedResult;
            const smax = findIntProp(f.properties, "smax");
            if (oscl == 100_000) { // fine 200k -> X2 gate 100000
                fine_hatch += 1;
            } else if (oscl == 600_000) { // coarse 1.2M -> X2 gate 600000
                try std.testing.expectEqual(@as(?i64, null), smax); // wins outright, not carried
                coarse_hatch += 1;
            } else return error.TestUnexpectedResult;
        }
    }
    try std.testing.expectEqual(@as(usize, 0), fine_hatch);
    try std.testing.expectEqual(@as(usize, 1), coarse_hatch);
}

// Count AP(OVERSC01) hatch features in a baked tile (0 when the tile is absent).
fn countOverscHatches(a: std.mem.Allocator, sink: *CollectSink, z: u8, x: u32, y: u32) !usize {
    const bytes = sink.tiles.get(tileKey(z, x, y)) orelse return 0;
    const raw = try gzip.decompress(a, bytes, gzip.max_tile);
    const layers = try mvt.decode(a, raw);
    var n: usize = 0;
    for (layers) |L| {
        if (!std.mem.eql(u8, L.name, "area_patterns")) continue;
        for (L.features) |f| for (f.properties) |pr| {
            if (std.mem.eql(u8, pr.key, "pattern_name") and std.mem.eql(u8, pr.value.string, "OVERSC01")) n += 1;
        };
    }
    return n;
}

test "a directional light near either pole still reaches the last tile of its leg" {
    const gpa = std.testing.allocator;
    const noop = struct {
        fn run(_: ?*anyopaque, _: u8, _: u32, _: u32, _: []const u8) anyerror!void {}
    };
    var baker = Baker.init(gpa, 16, 16, .{ .ctx = null, .func = noop.run });
    defer baker.deinit();
    // A 10 NM eastward leg at 70 degrees ends at longitude 0.486427.
    // A second light one degree closer to the equator must not shorten it.
    const Case = struct { lo: f64, hi: f64, y: u32 };
    for ([_]Case{
        .{ .lo = 69, .hi = 70, .y = 14666 },
        .{ .lo = -70, .hi = -69, .y = 50869 },
    }) |c| {
        const spans = [_]CellSpan{.{
            .bounds = .{ -0.01, c.lo - 0.01, 0.003, c.hi + 0.01 },
            .light_bbox = .{ 0, c.lo, 0, c.hi },
            .light_range_m = 18_520,
        }};
        const at_end = TileClip{ .zs = 16, .sx = 32856, .sy = c.y };
        try std.testing.expectEqual(1, baker.plannedTiles(.berthing, &spans, 1, .extend_min, at_end));
        const away = TileClip{ .zs = 16, .sx = 32858, .sy = c.y };
        try std.testing.expectEqual(0, baker.plannedTiles(.berthing, &spans, 1, .extend_min, away));
    }
}

test "buildTileMap reach ring: a light cell contributes one ring beyond its bbox" {
    const gpa = std.testing.allocator;
    const nop = struct {
        fn run(_: ?*anyopaque, _: u8, _: u32, _: u32, _: []const u8) anyerror!void {}
    };
    var baker = Baker.init(gpa, 13, 13, .{ .ctx = null, .func = nop.run });
    defer baker.deinit();

    // A cell spanning exactly one z13 tile near (0.02, 0.02).
    const t = lonLatToTile(0.02, 0.02, 13);
    const tb = tile.tileBoundsLonLat(13, t[0], t[1]);
    const inner = [4]f64{
        tb[0] + (tb[2] - tb[0]) * 0.25, tb[1] + (tb[3] - tb[1]) * 0.25,
        tb[0] + (tb[2] - tb[0]) * 0.75, tb[1] + (tb[3] - tb[1]) * 0.75,
    };

    // No light figures: exactly the one tile its bbox touches.
    const plain = [_]CellSpan{.{ .bounds = inner }};
    try std.testing.expectEqual(@as(usize, 1), baker.plannedTiles(.harbor, &plain, 1, .extend_min, null));

    // Display-mm figures (reach_tiles = 1): the bbox tile + its 3x3 ring.
    const lit = [_]CellSpan{.{ .bounds = inner, .light_bbox = inner }};
    try std.testing.expectEqual(@as(usize, 9), baker.plannedTiles(.harbor, &lit, 1, .extend_min, null));

    // The ring members carry REACH_FLAG; the home tile doesn't.
    var tm = try baker.buildTileMap(.harbor, &lit, 1, .extend_min, null);
    defer {
        var vit = tm.valueIterator();
        while (vit.next()) |v| v.deinit(gpa);
        tm.deinit();
    }
    var it = tm.iterator();
    while (it.next()) |e| {
        const k = e.key_ptr.*;
        const home = (k >> 48) == 13 and ((k >> 24) & 0xFFFFFF) == t[0] and (k & 0xFFFFFF) == t[1];
        try std.testing.expectEqual(@as(usize, 1), e.value_ptr.items.len);
        const v = e.value_ptr.items[0];
        try std.testing.expectEqual(home, (v & REACH_FLAG) == 0);
        try std.testing.expectEqual(@as(u32, 0), v & ~REACH_FLAG);
    }

    // Ground-length legs widen the ring honestly: 9 nmi at z13 near the equator
    // ≈ 3.4 tiles -> ceil 4 -> a 9x9 block around the one-tile bbox.
    const ground = [_]CellSpan{.{ .bounds = inner, .light_bbox = inner, .light_range_m = 9.0 * 1852.0 }};
    try std.testing.expectEqual(@as(usize, 9 * 9), baker.plannedTiles(.harbor, &ground, 1, .extend_min, null));
}

test "a directional light draws through the last tile towards the equator" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const feats = [_]s57.Feature{.{
        .rcnm = 100,
        .rcid = 1,
        .prim = 1,
        .objl = 75,
        .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }},
    }};
    const z = 17;
    const lon = 0.001;
    inline for (.{ 70.0, -70.0 }) |lat| {
        var cell = try testCell(gpa, lon, lat, 5_000, &feats);
        defer cell.deinit();
        const bearing = if (lat > 0) "180" else "0";
        const streams = [_]?[]const u8{
            "ViewingGroup:27070;DrawingPriority:8;LineStyle:dash,3.51,0.32,CHBLK;AugmentedRay:GeographicCRS," ++ bearing ++ ",GeographicCRS,18520;LineInstruction:_simple_;ClearGeometry",
        };
        const fbb = [_]?[4]f64{.{ lon, lat, lon, lat }};
        const lr = scene.collectLightReach(&cell, &streams);
        const home = lonLatToTile(lon, lat, z);
        var be = Backend{
            .cell = cell,
            .portrayal = &streams,
            .feat_bbox = &fbb,
            .bounds = tile.tileBoundsLonLat(z, home[0], home[1]),
            .cscl = 5_000,
            .light_bbox = lr.bbox,
            .light_range_m = lr.range_m,
        };
        // A 10 NM leg ends at latitude ±69.832966855. Limit the work
        // to the tile containing its tip, over 177 tiles from the light.
        const tx = 65536;
        const ty = if (lat > 0) 29511 else 101560;
        var sink = CollectSink{ .a = a, .tiles = std.AutoHashMap(u64, []u8).init(a) };
        var baker = Baker.init(gpa, z, z, .{ .ctx = &sink, .func = CollectSink.run });
        defer baker.deinit();
        try baker.bakeBand(.berthing, (&be)[0..1], 1, .extend_min, .{ .zs = z, .sx = tx, .sy = ty }, null, null);
        const bytes = sink.tiles.get(tileKey(z, tx, ty)) orelse return error.MissingLightTip;
        const raw = try gzip.decompress(a, bytes, gzip.max_tile);
        const layers = try mvt.decode(a, raw);
        var lines: usize = 0;
        for (layers) |layer| {
            if (std.mem.startsWith(u8, layer.name, "lines")) lines += layer.features.len;
        }
        try std.testing.expect(lines > 0);
    }
}

test "ground-length directional leg bakes across every tile it crosses" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    // A directional light at a z13 tile centre near (0.30, 0.30) whose portrayal
    // draws a 20 km GeographicCRS leg due east — ~4.1 z13-tiles, far beyond the
    // one-tile display-mm reach. Every tile the leg crosses must carry it.
    const feats = [_]s57.Feature{.{
        .rcnm = 100,
        .rcid = 1,
        .prim = 1,
        .objl = 75,
        .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }},
    }};
    const home = lonLatToTile(0.30, 0.30, 13);
    const htb = tile.tileBoundsLonLat(13, home[0], home[1]);
    const anchor_lon = (htb[0] + htb[2]) * 0.5;
    const anchor_lat = (htb[1] + htb[3]) * 0.5;
    var cell = try testCell(gpa, anchor_lon, anchor_lat, 12_000, &feats);
    defer cell.deinit();

    const streams = [_]?[]const u8{
        "ViewingGroup:27070;DrawingPriority:8;LineStyle:dash,3.51,0.32,CHBLK;AugmentedRay:GeographicCRS,90.0,GeographicCRS,20000;LineInstruction:_simple_;ClearGeometry",
    };
    const fbb = [_]?[4]f64{.{ anchor_lon, anchor_lat, anchor_lon, anchor_lat }};
    // Exact reach from the streams — what the real bake paths compute.
    const lr = scene.collectLightReach(&cell, &streams);
    try std.testing.expectEqual(@as(f64, 20_000), lr.range_m);
    const bounds = [4]f64{ htb[0], htb[1], htb[2], htb[3] }; // one-tile cell bbox
    var be = Backend{
        .cell = cell,
        .portrayal = &streams,
        .feat_bbox = &fbb,
        .bounds = bounds,
        .cscl = 12_000,
        .light_bbox = lr.bbox,
        .light_range_m = lr.range_m,
    };

    var sink = CollectSink{ .a = a, .tiles = std.AutoHashMap(u64, []u8).init(a) };
    var baker = Baker.init(gpa, 13, 13, .{ .ctx = &sink, .func = CollectSink.run });
    defer baker.deinit();
    try baker.bakeBand(.harbor, (&be)[0..1], 1, .extend_min, null, null, null);

    // 20 km at z13/lat 0.3 = 4.088 tiles from the anchor (tile centre): the leg
    // crosses the home tile + 4 eastward neighbours and stops inside the 4th.
    var dx: u32 = 0;
    while (dx <= 4) : (dx += 1) {
        const bytes = sink.tiles.get(tileKey(13, home[0] + dx, home[1])) orelse return error.TestUnexpectedResult;
        const raw = try gzip.decompress(a, bytes, gzip.max_tile);
        const layers = try mvt.decode(a, raw);
        var legs: usize = 0;
        for (layers) |L| {
            if (std.mem.startsWith(u8, L.name, "lines")) legs += L.features.len;
        }
        try std.testing.expect(legs > 0);
    }
    // One tile past the leg's end: addressed by the ceil(4.088)=5 ring but the
    // clipped geometry is empty, so no tile is emitted.
    try std.testing.expect(sink.tiles.get(tileKey(13, home[0] + 5, home[1])) == null);
}

test "lightReachTiles: ground-leg tile spans at z13/z16" {
    // 9 nmi = 16668 m at lat 39.2: ~4.4 tiles at z13, ~35 tiles at z16 (the
    // proven US4MD1EC directional-leg reach), and never below the 1-tile
    // display-mm floor.
    const m = 9.0 * 1852.0;
    try std.testing.expectApproxEqAbs(@as(f64, 4.397), scene.lightReachTiles(m, 13, 39.2), 0.05);
    try std.testing.expectApproxEqAbs(@as(f64, 35.18), scene.lightReachTiles(m, 16, 39.2), 0.4);
    try std.testing.expectEqual(@as(f64, 1.0), scene.lightReachTiles(0, 16, 39.2));
    try std.testing.expectEqual(@as(f64, 1.0), scene.lightReachTiles(100.0, 8, 39.2)); // tiny leg: mm floor wins
}

test "fallbackBand: finest above all windows, coarsest below / in gaps" {
    // The defect-3 scenario: approach (11-13) + general (7-9) coverage, z14 —
    // above every window, the finest (approach) must win, NOT near-blank general.
    try std.testing.expectEqual(Band.approach, fallbackBand(.approach, .general, 14));
    // Below every window: the coarsest fills down (extend_min behaviour).
    try std.testing.expectEqual(Band.general, fallbackBand(.approach, .general, 3));
    // A gap between non-adjacent bands (approach 11-13 vs berthing 16-18, z14):
    // not above the finest window, so the coarsest still fills.
    try std.testing.expectEqual(Band.approach, fallbackBand(.berthing, .approach, 14));
    // Above even berthing's top: finest.
    try std.testing.expectEqual(Band.berthing, fallbackBand(.berthing, .approach, 19));
}

test "bandOf / bandZooms match the Go reference bands" {
    try std.testing.expectEqual(Band.harbor, bandOf(12_000)); // [13,16]
    try std.testing.expectEqual(@as(u8, 13), bandZooms(bandOf(12_000)).min);
    try std.testing.expectEqual(Band.overview, bandOf(3_000_000)); // [0,7]
    try std.testing.expectEqual(Band.approach, bandOf(80_000)); // [11,13]
    try std.testing.expectEqual(Band.approach, bandOf(0)); // CSCL 0 -> 50k -> approach
    try std.testing.expectEqual(Band.coastal, bandOf(200_000)); // [9,11]
}

test "ordersBefore: newer DSID date first, name breaks ties, dated beats undated" {
    const Ctx = struct {
        dates: []const []const u8,
        names: []const []const u8,
        pub fn date(self: @This(), i: u32) []const u8 {
            return self.dates[i];
        }
        pub fn name(self: @This(), i: u32) []const u8 {
            return self.names[i];
        }
    };
    const ctx = Ctx{
        .dates = &.{ "20240101", "20250601", "20250601", "" },
        .names = &.{ "US5AAAAA", "US5BBBBB", "US5CCCCC", "US5DDDDD" },
    };
    try std.testing.expect(ordersBefore(ctx, 1, 0)); // newer date wins
    try std.testing.expect(!ordersBefore(ctx, 0, 1));
    try std.testing.expect(ordersBefore(ctx, 1, 2)); // same date -> name asc
    try std.testing.expect(!ordersBefore(ctx, 2, 1));
    try std.testing.expect(ordersBefore(ctx, 0, 3)); // dated beats undated
}

test "coarse rider fills a finer pass's tile beyond the fine coverage" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    // A harbor cell whose M_COVR covers only lon < 0.4, and a coarser approach
    // cell charted at 0.45 — inside the harbor cell's BBOX (so the harbor pass
    // enumerates the tile) but outside its coverage. As a rider the approach
    // point must appear in the harbor pass's tile (the finer-band bbox-edge
    // hole); the harbor's own point emits as usual.
    const fine_feats = [_]s57.Feature{.{
        .rcnm = 0,
        .rcid = 1,
        .prim = 1,
        .objl = 14,
        .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }},
    }};
    const coarse_feats = [_]s57.Feature{.{
        .rcnm = 0,
        .rcid = 1,
        .prim = 1,
        .objl = 14,
        .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }},
    }};
    var fine_cell = try testCell(gpa, 0.3, 0.35, 20_000, &fine_feats);
    defer fine_cell.deinit();
    var coarse_cell = try testCell(gpa, 0.45, 0.35, 80_000, &coarse_feats);
    defer coarse_cell.deinit();

    const fine_ring = [_]s57.LonLat{
        s57.LonLat.init(-2, -2), s57.LonLat.init(0.4, -2),
        s57.LonLat.init(0.4, 3), s57.LonLat.init(-2, 3),
        s57.LonLat.init(-2, -2),
    };
    const fine_rings = [_][]const s57.LonLat{&fine_ring};
    const fine_cover = [_][]const []const s57.LonLat{&fine_rings};
    const ring = [_]s57.LonLat{
        s57.LonLat.init(-2, -2), s57.LonLat.init(3, -2),
        s57.LonLat.init(3, 3),   s57.LonLat.init(-2, 3),
        s57.LonLat.init(-2, -2),
    };
    const rings = [_][]const s57.LonLat{&ring};
    const coarse_cover = [_][]const []const s57.LonLat{&rings};
    const bounds = [4]f64{ 0.2, 0.2, 0.5, 0.5 };
    const streams = [_]?[]const u8{"DrawingPriority:7;PointInstruction:BOYLAT01"};
    const fine_bbox = [_]?[4]f64{.{ 0.3, 0.35, 0.3, 0.35 }};
    const coarse_bbox = [_]?[4]f64{.{ 0.45, 0.35, 0.45, 0.35 }};

    var backs = [_]Backend{
        .{ .cell = fine_cell, .portrayal = &streams, .bounds = bounds, .cscl = 20_000, .coverage = &fine_cover, .feat_bbox = &fine_bbox },
        .{ .cell = coarse_cell, .portrayal = &streams, .bounds = bounds, .cscl = 80_000, .coverage = &coarse_cover, .feat_bbox = &coarse_bbox },
    };

    var sink = CollectSink{ .a = a, .tiles = std.AutoHashMap(u64, []u8).init(a) };
    var baker = Baker.init(gpa, 13, 13, .{ .ctx = &sink, .func = CollectSink.run });
    defer baker.deinit();
    baker.rider_start = 1; // backs[1..] = the coarse rider
    try baker.bakeBand(.harbor, &backs, 1, .extend_min, null, null, null);

    // The rider's point tile (lon 0.45) is enumerated by the FINE cell's bbox and
    // must carry the coarse point; the fine point's own tile carries the fine one.
    var fine_pt: usize = 0;
    var coarse_pt: usize = 0;
    var it = sink.tiles.iterator();
    while (it.next()) |e| {
        const raw = try gzip.decompress(a, e.value_ptr.*, gzip.max_tile);
        const layers = try mvt.decode(a, raw);
        for (layers) |L| {
            if (!std.mem.eql(u8, L.name, "point_symbols")) continue;
            for (L.features) |f| {
                _ = f;
                const z: u8 = @intCast(e.key_ptr.* >> 48);
                const x: u32 = @intCast((e.key_ptr.* >> 24) & 0xFFFFFF);
                _ = z;
                // lon 0.3 → x 4102, lon 0.45 → x 4106 at z13
                if (x <= 4104) fine_pt += 1 else coarse_pt += 1;
            }
        }
    }
    try std.testing.expect(fine_pt >= 1);
    // The bbox-edge hole: without riders this is 0 — the approach content was
    // simply absent from the harbor pass's tiles beyond the fine coverage.
    try std.testing.expect(coarse_pt >= 1);
}
