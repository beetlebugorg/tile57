//! S-57 model (geometry foundation). Interprets ISO 8211 records into dataset
//! parameters, vector (spatial) records with real lon/lat, and feature record
//! metadata. Port of the core of internal/s57/parser.
//!
//! This is the M6b foundation: DSPM coordinate factors, VRID/SG2D/SG3D
//! coordinates, and FRID feature headers (object class). Topological assembly
//! (features -> edges -> rings) and attributes come next.
//!
//! Spec: IHO S-57 Part 3 (31Main.pdf).

const std = @import("std");
const Allocator = std.mem.Allocator;
/// The ISO/IEC 8211 container reader S-57 rides on, re-exported for consumers
/// that want the raw records. It is its own module (`@import("iso8211")`), so a
/// caller can depend on the 8211 layer without pulling in S-57 semantics.
pub const iso8211 = @import("iso8211");
/// Size and depth limits for JSON from outside the library.
pub const jsonlimit = @import("jsonlimit");
/// Checked float and integer conversions for values from files.
pub const numcast = @import("numcast");
/// The attribute catalogues as data, and the pick-report decode over
/// them. Every shell reads the same decode.
pub const catalog = @import("catalog.zig");
pub const catalog_s101 = @import("catalog_s101.zig");
pub const decode = @import("decode.zig");
/// The writer of base cells: the inverse of `parseCell`.
pub const write = @import("write.zig");
/// The cell description: a small chart in JSON, written as a base cell.
pub const describe = @import("describe.zig");
pub const safety = @import("safety.zig");
pub const charted_feet = @import("charted_feet.zig");
pub const danger = @import("danger.zig");
const iso = iso8211;

// Geographic coordinate stored in S-57's native integer ×1e7 units (lon ±1.8e9,
// lat ±9e8 both fit i32) — 8 bytes/point vs 16 for an f64 pair, lossless for the
// standard comf=1e7. Degrees are derived on access via lon()/lat().
pub const E7: f64 = 1e7;
pub const LonLat = struct {
    lon_e7: i32,
    lat_e7: i32,

    pub inline fn lon(self: LonLat) f64 {
        return @as(f64, @floatFromInt(self.lon_e7)) / E7;
    }
    pub inline fn lat(self: LonLat) f64 {
        return @as(f64, @floatFromInt(self.lat_e7)) / E7;
    }
    /// From degrees.
    pub inline fn init(lon_deg: f64, lat_deg: f64) LonLat {
        return .{ .lon_e7 = degToE7(lon_deg), .lat_e7 = degToE7(lat_deg) };
    }
};
/// One area feature's DRAWN boundary: the parts left after §8.6.2 masking drops the
/// masked / data-limit / coast-coincident edges (`Cell.drawableLineParts`), together
/// with each vertex's precomputed normalised web-mercator world coordinate parallel to
/// `parts` (`world[i].pts.len == parts[i].len`). The baker fills `world` once per cell
/// (scene.buildDrawnBoundary via `tile.lonLatToWorld`) so the per-tile stroke path
/// reprojects with a linear `worldToTile` instead of the transcendental projection. The
/// coords are opaque f64 pairs to the Cell — only the renderer interprets them; the pair
/// is exactly what `tile.project` would recompute inline, so the cache stays byte-identical.
pub const DrawnBoundary = struct {
    parts: [][]LonLat,
    world: []WorldPart,
};
/// The points of one line or ring in normalised web-mercator (scene.WPart): the
/// bbox in degrees, the bbox in world coords, and the world bbox of each short
/// run of points. Only the renderer makes and reads one.
pub const WorldPart = struct {
    pts: [][2]f64,
    bbox: [4]f64,
    wbbox: [4]f64,
    boxes: [][4]f64,
    /// The rank of each point (tile.edgeRanks), or empty when each tile keeps
    /// each point.
    ranks: []const u8 = &.{},
};
pub const Sounding = struct {
    lon_e7: i32,
    lat_e7: i32,
    depth: f64,

    pub inline fn lon(self: Sounding) f64 {
        return @as(f64, @floatFromInt(self.lon_e7)) / E7;
    }
    pub inline fn lat(self: Sounding) f64 {
        return @as(f64, @floatFromInt(self.lat_e7)) / E7;
    }
    pub inline fn init(lon_deg: f64, lat_deg: f64, depth: f64) Sounding {
        return .{ .lon_e7 = degToE7(lon_deg), .lat_e7 = degToE7(lat_deg), .depth = depth };
    }
};
/// Degrees → ×1e7 integer, clamped to i32 (defends against corrupt out-of-range
/// coords). NaN gives 0, so it never reaches the cast.
pub inline fn degToE7(deg: f64) i32 {
    // The NaN test reads the bits, so no float mode can fold it away.
    const bits: u64 = @bitCast(deg);
    if (bits & 0x7ff0_0000_0000_0000 == 0x7ff0_0000_0000_0000 and bits & 0x000f_ffff_ffff_ffff != 0) return 0;
    const v = @round(deg * E7);
    if (v >= 2147483647.0) return 2147483647;
    if (v <= -2147483648.0) return -2147483648;
    return @intFromFloat(v);
}

/// The least run of longitudes with some points or boxes in it. It goes over the 180th
/// meridian when that is shorter. The west end is less than the east end and in -180 to
/// 180, so a run over the meridian is 179.95 to 180.05, for example.
pub const LonRun = struct {
    /// The least and the greatest longitude below 0, and from 0.
    west: [2]f64 = .{ std.math.inf(f64), -std.math.inf(f64) },
    east: [2]f64 = .{ std.math.inf(f64), -std.math.inf(f64) },
    /// A box has 0, or 180, inside of it.
    over_0: bool = false,
    over_180: bool = false,

    pub fn add(r: *LonRun, lon: f64) void {
        const side = if (lon < 0) &r.west else &r.east;
        side.* = .{ @min(side[0], lon), @max(side[1], lon) };
    }

    pub fn addBox(r: *LonRun, west: f64, east: f64) void {
        const turn: f64 = if (west >= 180) 360 else 0;
        r.over_0 = r.over_0 or (west < 0 and east > 0);
        r.over_180 = r.over_180 or (west < 180 and east > 180);
        r.add(west - turn);
        r.add(if (east > 180) east - 360 else east);
    }

    /// True when the run goes over the 180th meridian.
    pub fn turns(r: LonRun) bool {
        if (r.over_0 or r.west[0] > r.west[1] or r.east[0] > r.east[1]) return false;
        const width = r.west[1] + 360 - r.east[0];
        return width < 180 and width < r.east[1] - r.west[0];
    }

    /// The west and the east end, or null with no point.
    pub fn ends(r: LonRun) ?[2]f64 {
        if (r.turns()) return .{ r.east[0], r.west[1] + 360 };
        if (r.over_180) return .{ -180, 180 };
        const all = [2]f64{ @min(r.west[0], r.east[0]), @max(r.west[1], r.east[1]) };
        return if (all[0] > all[1]) null else all;
    }
};

/// Even-odd ray-cast: is (lon,lat) inside the polygon defined by `rings` (one
/// outer ring plus any holes, all in lon/lat)? A point inside a hole counts as
/// outside (the rings share one even-odd accumulator). Used for M_COVR
/// data-coverage containment in best-band suppression (mirrors Go pointInRings).
pub fn pointInRings(rings: []const []const LonLat, lon: f64, lat: f64) bool {
    var inside = false;
    for (rings) |ring| {
        if (ring.len < 3) continue;
        var j: usize = ring.len - 1;
        for (ring, 0..) |p, i| {
            const q = ring[j];
            if ((p.lat() > lat) != (q.lat() > lat) and
                lon < (q.lon() - p.lon()) * (lat - p.lat()) / (q.lat() - p.lat()) + p.lon())
            {
                inside = !inside;
            }
            j = i;
        }
    }
    return inside;
}

/// True if (lon,lat) is inside any of `polys` (each a feature's rings). Used for the
/// per-cell M_COVR coverage test in best-band / per-scale cell quilting.
pub fn coverageContains(polys: []const []const []const LonLat, lon: f64, lat: f64) bool {
    for (polys) |rings| if (pointInRings(rings, lon, lat)) return true;
    return false;
}

// --- Polygon geometry helpers (shared by MVT emission + portrayal) ----------

/// Area centroid (centre of gravity) of a single ring via the shoelace formula;
/// null for a degenerate (zero-area) ring. Raw lon/lat — the cos(lat) skew is
/// immaterial for a centring point over a chart-sized area. Edges wrap, so the
/// ring may be open or closed. The sums are relative to the first vertex: with
/// full positions each product is near 2000 and the area of a 30 m box near
/// 1e-7, so the rounding of the products moves the centroid by a part of the box.
pub fn ringCentroid(ring: []const LonLat) ?LonLat {
    if (ring.len < 3) return null;
    const ox = ring[0].lon();
    const oy = ring[0].lat();
    var area2: f64 = 0;
    var cx: f64 = 0;
    var cy: f64 = 0;
    for (ring, 0..) |p, i| {
        const q = ring[(i + 1) % ring.len];
        const px = p.lon() - ox;
        const py = p.lat() - oy;
        const qx = q.lon() - ox;
        const qy = q.lat() - oy;
        const cross = px * qy - qx * py;
        area2 += cross;
        cx += (px + qx) * cross;
        cy += (py + qy) * cross;
    }
    if (@abs(area2) < 1e-12) return null;
    const a6 = 3.0 * area2; // 6 * (signed area = area2 / 2)
    return LonLat.init(ox + cx / a6, oy + cy / a6);
}

/// Even-odd point-in-polygon over the union of rings (exterior boundary + holes):
/// inside the exterior AND outside every hole.
pub fn pointInRingsEvenOdd(lon: f64, lat: f64, rings: []const []LonLat) bool {
    var inside = false;
    for (rings) |ring| {
        if (ring.len < 2) continue;
        var j: usize = ring.len - 1;
        var i: usize = 0;
        while (i < ring.len) : (i += 1) {
            const a = ring[i];
            const b = ring[j];
            if ((a.lat() > lat) != (b.lat() > lat) and
                lon < (b.lon() - a.lon()) * (lat - a.lat()) / (b.lat() - a.lat()) + a.lon())
            {
                inside = !inside;
            }
            j = i;
        }
    }
    return inside;
}

// The pole-of-inaccessibility search below (areaRepresentativePoint and its PlCell
// quad-tree refinement) is a port of the Mapbox "polylabel" algorithm
// (https://github.com/mapbox/polylabel), ISC-licensed — see THIRD_PARTY_LICENSES.md.

/// One square candidate region in the polylabel search (longitude pre-scaled by kx).
const PlCell = struct {
    x: f64,
    y: f64,
    half: f64,
    d: f64, // signed distance from centre to the polygon (+ inside)
    max: f64, // upper bound on d anywhere in the cell (d + half*√2)
};

/// Max-heap order on PlCell.max — the most-promising cell pops first.
fn plCellOrder(_: void, a: PlCell, b: PlCell) std.math.Order {
    return std.math.order(b.max, a.max);
}

/// Euclidean distance from point (px,py) to segment a–b.
fn segDist(px: f64, py: f64, ax0: f64, ay0: f64, bx: f64, by: f64) f64 {
    var ax = ax0;
    var ay = ay0;
    const ex = bx - ax;
    const ey = by - ay;
    if (ex != 0 or ey != 0) {
        const t = ((px - ax) * ex + (py - ay) * ey) / (ex * ex + ey * ey);
        if (t > 1) {
            ax = bx;
            ay = by;
        } else if (t > 0) {
            ax += ex * t;
            ay += ey * t;
        }
    }
    const dx = px - ax;
    const dy = py - ay;
    return @sqrt(dx * dx + dy * dy);
}

/// Signed distance (positive inside) from scaled point (px,py) to the polygon: the
/// min distance to any edge of any ring, with the sign from even-odd inclusion.
/// Longitudes are pre-scaled by kx so distances are in roughly equal ground units.
///
/// Hot path of the pole-of-inaccessibility search (~60% of the bake): the same rings
/// are evaluated at thousands of candidate points, and `segDist`'s `divsd`/`sqrtsd`
/// dominate. Edges are processed `W` at a time with `@Vector` so those land as packed
/// `divpd`/`sqrtpd`. Output is bit-for-bit identical to the scalar form:
///   - `best` is a float-min reduction; `segDist` returns `@sqrt` of a finite
///     non-negative sum, never NaN, so min is order-independent and exact.
///   - `inside` is an even-odd parity (XOR) over crossing edges, order-independent.
///   - each lane reproduces the scalar op sequence exactly. The branchless `segDist`
///     matches the branched scalar one in every case: when `ex==ey==0` the scalar
///     skips `t` and clamps to `a`; here `t = 0/0 = NaN`, and `t>0`/`t>1` are both
///     false (NaN compares false), so the same `a` is selected. Divisions in masked-
///     off lanes can produce inf/NaN but are discarded (SSE2 masks FP exceptions).
/// `@Vector` lowers to scalar on targets without SIMD (e.g. WASM), so this is portable.
fn polySignedDist(rings: []const []LonLat, kx: f64, px: f64, py: f64) f64 {
    const W = 4;
    const VF = @Vector(W, f64);
    const VI = @Vector(W, i32);
    var inside = false;
    var best: f64 = std.math.inf(f64);

    const pxv: VF = @splat(px);
    const pyv: VF = @splat(py);
    const kxv: VF = @splat(kx);
    const e7v: VF = @splat(E7);
    const zero: VF = @splat(0.0);
    const one: VF = @splat(1.0);
    var bestv: VF = @splat(std.math.inf(f64));
    var parityv: @Vector(W, u1) = @splat(0);

    for (rings) |ring| {
        const n = ring.len;
        if (n == 0) continue;
        var i: usize = 0;
        // Vectorised body: process W edges (a=ring[i+k], b=previous vertex) at once.
        while (i + W <= n) : (i += W) {
            var alon: [W]i32 = undefined;
            var alat: [W]i32 = undefined;
            var blon: [W]i32 = undefined;
            var blat: [W]i32 = undefined;
            inline for (0..W) |k| {
                const ii = i + k;
                const jj = if (ii == 0) n - 1 else ii - 1;
                alon[k] = ring[ii].lon_e7;
                alat[k] = ring[ii].lat_e7;
                blon[k] = ring[jj].lon_e7;
                blat[k] = ring[jj].lat_e7;
            }
            // Scaled coords: per lane (f64(lon_e7)/E7)*kx and f64(lat_e7)/E7 — the
            // exact op order of LonLat.lon()/lat() and the *kx pre-scale.
            const ax = (@as(VF, @floatFromInt(@as(VI, alon))) / e7v) * kxv;
            const ay = @as(VF, @floatFromInt(@as(VI, alat))) / e7v;
            const bx = (@as(VF, @floatFromInt(@as(VI, blon))) / e7v) * kxv;
            const by = @as(VF, @floatFromInt(@as(VI, blat))) / e7v;

            // Even-odd crossing: c1 && c2, accumulated as parity (XOR).
            const c1 = (ay > pyv) != (by > pyv);
            const val = (bx - ax) * (pyv - ay) / (by - ay) + ax;
            const c2 = pxv < val;
            const crossing = @select(bool, c1, c2, @as(@Vector(W, bool), @splat(false)));
            parityv ^= @select(u1, crossing, @as(@Vector(W, u1), @splat(1)), @as(@Vector(W, u1), @splat(0)));

            // Branchless segDist (point-to-segment), per-lane identical to scalar.
            const ex = bx - ax;
            const ey = by - ay;
            const t = ((pxv - ax) * ex + (pyv - ay) * ey) / (ex * ex + ey * ey);
            const projx = ax + ex * t;
            const projy = ay + ey * t;
            const cx = @select(f64, t > one, bx, @select(f64, t > zero, projx, ax));
            const cy = @select(f64, t > one, by, @select(f64, t > zero, projy, ay));
            const dx = pxv - cx;
            const dy = pyv - cy;
            bestv = @min(bestv, @sqrt(dx * dx + dy * dy));
        }
        // Scalar remainder (and whole ring when n < W): original code, edge by edge.
        var j: usize = if (i == 0) n - 1 else i - 1;
        while (i < n) : (i += 1) {
            const ax = ring[i].lon() * kx;
            const ay = ring[i].lat();
            const bx = ring[j].lon() * kx;
            const by = ring[j].lat();
            if ((ay > py) != (by > py) and px < (bx - ax) * (py - ay) / (by - ay) + ax) {
                inside = !inside;
            }
            const d = segDist(px, py, ax, ay, bx, by);
            if (d < best) best = d;
            j = i;
        }
    }
    best = @min(best, @reduce(.Min, bestv));
    if (@reduce(.Xor, parityv) == 1) inside = !inside;
    return if (inside) best else -best;
}

/// The edges of an area in bands of latitude, for many calls of polySignedDist on
/// one area. A call then looks at the edges of the bands near the point, and not at
/// all of them. The number that it gives is the one of polySignedDist, bit for bit:
///   - An edge crosses the line of the point only when the point is between its two
///     latitudes. Such an edge is in the band of the point.
///   - The least distance is a minimum, so it does not depend on the order, and an
///     edge that is counted twice changes nothing. The search goes band by band away
///     from the point, and ends when all edges that it has not seen are farther than
///     the best one. It keeps one band of reserve for the last digit of a boundary.
///   - Each edge has the arithmetic of the scalar form.
const PlIndex = struct {
    y0: f64,
    bh: f64,
    /// off[b]..off[b + 1] are the edges of band b in `e`. An edge is in each band
    /// that its latitudes touch.
    off: []u32,
    /// ax, ay, bx, by of an edge, scaled as in polySignedDist.
    e: [][4]f64,

    /// Fewer edges than this: the plain form is as fast.
    const MIN_EDGES = 48;

    fn band(ix: *const PlIndex, y: f64) usize {
        const nb = ix.off.len - 1;
        const f = (y - ix.y0) / ix.bh;
        if (!(f > 0)) return 0;
        if (f >= @as(f64, @floatFromInt(nb))) return nb - 1;
        return @intFromFloat(f);
    }

    /// Null: the area is small, or there is no memory. The caller then uses
    /// polySignedDist.
    fn init(a: std.mem.Allocator, rings: []const []LonLat, kx: f64) ?PlIndex {
        var n: usize = 0;
        var lo = std.math.inf(f64);
        var hi = -std.math.inf(f64);
        for (rings) |ring| {
            n += ring.len;
            for (ring) |p| {
                lo = @min(lo, p.lat());
                hi = @max(hi, p.lat());
            }
        }
        if (n < MIN_EDGES or !(hi > lo) or n > std.math.maxInt(u32) / 8) return null;
        var nb: usize = @min(n / 4, 8192);
        while (true) {
            var ix: PlIndex = .{ .y0 = lo, .bh = (hi - lo) / @as(f64, @floatFromInt(nb)), .off = &.{}, .e = &.{} };
            if (!(ix.bh > 0)) return null;
            const off = a.alloc(u32, nb + 1) catch return null;
            ix.off = off;
            @memset(off, 0);
            // Count the edges of each band. An area with long edges has too many
            // places with thin bands: then take wider bands.
            var total: usize = 0;
            for (rings) |ring| {
                for (ring, 0..) |p, i| {
                    const q = ring[if (i == 0) ring.len - 1 else i - 1];
                    const b0 = ix.band(@min(p.lat(), q.lat()));
                    const b1 = ix.band(@max(p.lat(), q.lat()));
                    total += b1 - b0 + 1;
                    for (b0..b1 + 1) |b| off[b + 1] += 1;
                }
            }
            if (total > 6 * n and nb > 1) {
                a.free(off);
                nb /= 2;
                continue;
            }
            for (1..nb + 1) |b| off[b] += off[b - 1];
            const e = a.alloc([4]f64, total) catch {
                a.free(off);
                return null;
            };
            ix.e = e;
            // Fill from the end of each band, so that `off` is right at the end.
            const at = a.alloc(u32, nb) catch {
                a.free(e);
                a.free(off);
                return null;
            };
            defer a.free(at);
            @memcpy(at, off[0..nb]);
            for (rings) |ring| {
                for (ring, 0..) |p, i| {
                    const q = ring[if (i == 0) ring.len - 1 else i - 1];
                    const edge: [4]f64 = .{ p.lon() * kx, p.lat(), q.lon() * kx, q.lat() };
                    const b0 = ix.band(@min(p.lat(), q.lat()));
                    const b1 = ix.band(@max(p.lat(), q.lat()));
                    for (b0..b1 + 1) |b| {
                        e[at[b]] = edge;
                        at[b] += 1;
                    }
                }
            }
            return ix;
        }
    }

    fn deinit(ix: *const PlIndex, a: std.mem.Allocator) void {
        a.free(ix.e);
        a.free(ix.off);
    }

    fn least(ix: *const PlIndex, b: usize, px: f64, py: f64, best0: f64) f64 {
        var best = best0;
        for (ix.e[ix.off[b]..ix.off[b + 1]]) |g| {
            const d = segDist(px, py, g[0], g[1], g[2], g[3]);
            if (d < best) best = d;
        }
        return best;
    }

    fn dist(ix: *const PlIndex, px: f64, py: f64) f64 {
        const nb = ix.off.len - 1;
        const c = ix.band(py);
        var inside = false;
        var best: f64 = std.math.inf(f64);
        for (ix.e[ix.off[c]..ix.off[c + 1]]) |g| {
            const ax = g[0];
            const ay = g[1];
            const bx = g[2];
            const by = g[3];
            if ((ay > py) != (by > py) and px < (bx - ax) * (py - ay) / (by - ay) + ax) inside = !inside;
            const d = segDist(px, py, ax, ay, bx, by);
            if (d < best) best = d;
        }
        var k: usize = 1;
        while (k <= c or c + k < nb) : (k += 1) {
            // The edges not seen yet are k - 1 whole bands away, at least.
            if (@as(f64, @floatFromInt(k - 1)) * ix.bh * 0.999999 > best) break;
            if (k <= c) best = ix.least(c - k, px, py, best);
            if (c + k < nb) best = ix.least(c + k, px, py, best);
        }
        return if (inside) best else -best;
    }
};

fn plMkCell(ix: ?*const PlIndex, rings: []const []LonLat, kx: f64, x: f64, y: f64, half: f64) PlCell {
    const SQRT2: f64 = 1.4142135623730951;
    const d = if (ix) |i| i.dist(x, y) else polySignedDist(rings, kx, x, y);
    return .{ .x = x, .y = y, .half = half, .d = d, .max = d + half * SQRT2 };
}

/// The middle of the longest part of a line, by length in degrees with the longitude
/// scaled to the latitude.
pub fn middleOfLine(parts: []const []const LonLat) ?LonLat {
    var longest: []const LonLat = &.{};
    var length: f64 = 0;
    for (parts) |part| {
        var l: f64 = 0;
        for (part[@min(1, part.len)..], 0..) |q, i| l += segmentLength(part[i], q);
        if (longest.len == 0 or l > length) {
            longest = part;
            length = l;
        }
    }
    if (longest.len == 0) return null;
    var left = length / 2;
    for (longest[1..], 0..) |q, i| {
        const p = longest[i];
        const l = segmentLength(p, q);
        if (l > 0 and l >= left) {
            const t = left / l;
            return LonLat.init(p.lon() + (q.lon() - p.lon()) * t, p.lat() + (q.lat() - p.lat()) * t);
        }
        left -= l;
    }
    return longest[longest.len - 1];
}

fn segmentLength(p: LonLat, q: LonLat) f64 {
    return std.math.hypot((q.lon() - p.lon()) * @cos(p.lat() * std.math.pi / 180.0), q.lat() - p.lat());
}

/// The representative point for an area's parts. S-52 PresLib §8.5.3: the centre of
/// gravity when it lies inside the area; otherwise (concave / holed shapes) the
/// "pole of inaccessibility" — the interior point farthest from any edge (the Mapbox
/// polylabel algorithm), so a centred symbol/label never lands outside the area or on
/// a hole. rings[0] is the exterior; rings[1:] are holes (even-odd containment over
/// all). Falls back to the vertex average for a degenerate ring or on OOM. Null with
/// no usable vertices.
pub fn areaRepresentativePoint(a: std.mem.Allocator, rings: []const []LonLat) ?LonLat {
    if (rings.len == 0 or rings[0].len == 0) return null;
    const ext = rings[0];
    if (ringCentroid(ext)) |c| {
        if (pointInRingsEvenOdd(c.lon(), c.lat(), rings)) return c;
    }

    var min_lat: f64 = std.math.inf(f64);
    var min_lon: f64 = std.math.inf(f64);
    var max_lat: f64 = -std.math.inf(f64);
    var max_lon: f64 = -std.math.inf(f64);
    var sum_lat: f64 = 0;
    var sum_lon: f64 = 0;
    for (ext) |p| {
        min_lat = @min(min_lat, p.lat());
        max_lat = @max(max_lat, p.lat());
        min_lon = @min(min_lon, p.lon());
        max_lon = @max(max_lon, p.lon());
        sum_lat += p.lat();
        sum_lon += p.lon();
    }
    const nf: f64 = @floatFromInt(ext.len);
    const mean = LonLat.init(sum_lon / nf, sum_lat / nf);

    var kx = @cos((min_lat + max_lat) / 2 * std.math.pi / 180.0);
    if (kx < 1e-9) kx = 1; // near-polar guard; charts don't reach here
    const x_min = min_lon * kx;
    const x_max = max_lon * kx;
    const w = x_max - x_min;
    const h = max_lat - min_lat;
    const cell_size = @min(w, h);
    if (cell_size <= 0) return mean; // zero-area / degenerate ring

    const precision = @max(w, h) / 200.0; // ~0.5% of the span
    const half = cell_size / 2.0;

    const index = PlIndex.init(a, rings, kx);
    defer if (index) |*i| i.deinit(a);
    const ix: ?*const PlIndex = if (index) |*i| i else null;
    var best = plMkCell(ix, rings, kx, (x_min + x_max) / 2, (min_lat + max_lat) / 2, 0);
    var pq = std.PriorityQueue(PlCell, void, plCellOrder).initContext({});
    defer pq.deinit(a);
    {
        var x = x_min;
        while (x < x_max) : (x += cell_size) {
            var y = min_lat;
            while (y < max_lat) : (y += cell_size) {
                pq.push(a, plMkCell(ix, rings, kx, x + half, y + half, half)) catch return mean;
            }
        }
    }
    const max_cells = 20000; // safety cap for very large / high-vertex rings
    var processed: usize = 0;
    while (pq.pop()) |c| : (processed += 1) {
        if (c.d > best.d) best = c;
        if (c.max - best.d <= precision or processed >= max_cells) continue;
        const hh = c.half / 2;
        pq.push(a, plMkCell(ix, rings, kx, c.x - hh, c.y - hh, hh)) catch break;
        pq.push(a, plMkCell(ix, rings, kx, c.x + hh, c.y - hh, hh)) catch break;
        pq.push(a, plMkCell(ix, rings, kx, c.x - hh, c.y + hh, hh)) catch break;
        pq.push(a, plMkCell(ix, rings, kx, c.x + hh, c.y + hh, hh)) catch break;
    }
    return LonLat.init(best.x / kx, best.y);
}

fn polySignedDistRef(rings: []const []LonLat, kx: f64, px: f64, py: f64) f64 {
    var inside = false;
    var best: f64 = std.math.inf(f64);
    for (rings) |ring| {
        const n = ring.len;
        if (n == 0) continue;
        var j: usize = n - 1;
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const ax = ring[i].lon() * kx;
            const ay = ring[i].lat();
            const bx = ring[j].lon() * kx;
            const by = ring[j].lat();
            if ((ay > py) != (by > py) and px < (bx - ax) * (py - ay) / (by - ay) + ax) {
                inside = !inside;
            }
            const d = segDist(px, py, ax, ay, bx, by);
            if (d < best) best = d;
            j = i;
        }
    }
    return if (inside) best else -best;
}

test "vectorised polySignedDist is bit-identical to the scalar reference" {
    const t = std.testing;
    var prng = std.Random.DefaultPrng.init(0xC0FFEE);
    const rnd = prng.random();
    var buf: [40]LonLat = undefined;
    var trial: usize = 0;
    while (trial < 5000) : (trial += 1) {
        const n = rnd.intRangeAtMost(usize, 1, buf.len); // exercise all W-remainder splits
        for (0..n) |k| buf[k] = .{ .lon_e7 = rnd.int(i32), .lat_e7 = rnd.int(i32) };
        var rings = [_][]LonLat{buf[0..n]};
        const kx = rnd.float(f64);
        const px = (rnd.float(f64) - 0.5) * 400.0;
        const py = (rnd.float(f64) - 0.5) * 200.0;
        const got = polySignedDist(rings[0..], kx, px, py);
        const ref = polySignedDistRef(rings[0..], kx, px, py);
        try t.expectEqual(@as(u64, @bitCast(ref)), @as(u64, @bitCast(got)));
    }
}

test "the bands of an area give the distance of the plain form, bit for bit" {
    const t = std.testing;
    var prng = std.Random.DefaultPrng.init(0xBA2D5);
    const rnd = prng.random();
    var buf: [900]LonLat = undefined;
    var trial: usize = 0;
    var with_index: usize = 0;
    while (trial < 300) : (trial += 1) {
        // One to three rings. Even trials: any place of the world, with long edges.
        // Odd trials: a small area with short edges, as a chart has them.
        const n = rnd.intRangeAtMost(usize, 1, buf.len);
        const small = trial % 2 == 1;
        for (0..n) |k| buf[k] = if (small)
            .{ .lon_e7 = -764000000 + rnd.intRangeAtMost(i32, 0, 2000000), .lat_e7 = 389000000 + @as(i32, @intCast(k / 3)) * 1000 + rnd.intRangeAtMost(i32, 0, 5000) }
        else
            .{ .lon_e7 = rnd.int(i32), .lat_e7 = rnd.int(i32) };
        const cut1 = rnd.intRangeAtMost(usize, 0, n);
        const cut2 = rnd.intRangeAtMost(usize, cut1, n);
        var rings = [_][]LonLat{ buf[0..cut1], buf[cut1..cut2], buf[cut2..n] };
        const kx = 0.1 + rnd.float(f64) * 0.9;
        const ix = PlIndex.init(t.allocator, rings[0..], kx) orelse continue;
        defer ix.deinit(t.allocator);
        with_index += 1;
        for (0..40) |_| {
            const px = if (small) (-76.4 + rnd.float(f64) * 0.25 - 0.02) * kx else (rnd.float(f64) - 0.5) * 500.0;
            const py = if (small) 38.9 + rnd.float(f64) * 0.04 - 0.005 else (rnd.float(f64) - 0.5) * 500.0;
            const ref = polySignedDistRef(rings[0..], kx, px, py);
            try t.expectEqual(@as(u64, @bitCast(ref)), @as(u64, @bitCast(ix.dist(px, py))));
        }
    }
    try t.expect(with_index > 200);
}

test "area representative point centres on the centroid when inside" {
    const t = std.testing;
    // A wide rectangle (0,0)-(10,2): the centre of gravity is dead-centre.
    var rect = [_]LonLat{
        LonLat.init(0, 0),  LonLat.init(10, 0),
        LonLat.init(10, 2), LonLat.init(0, 2),
    };
    var parts = [_][]LonLat{rect[0..]};
    const rp = areaRepresentativePoint(t.allocator, parts[0..]).?;
    try t.expectApproxEqAbs(@as(f64, 5), rp.lon(), 1e-9);
    try t.expectApproxEqAbs(@as(f64, 1), rp.lat(), 1e-9);

    // Even-odd containment: centre inside, far point outside.
    try t.expect(pointInRingsEvenOdd(5, 1, parts[0..]));
    try t.expect(!pointInRingsEvenOdd(20, 1, parts[0..]));

    // A triangle's centroid is the mean of its three vertices.
    var tri = [_]LonLat{ LonLat.init(0, 0), LonLat.init(6, 0), LonLat.init(0, 6) };
    const c = ringCentroid(tri[0..]).?;
    try t.expectApproxEqAbs(@as(f64, 2), c.lon(), 1e-9);
    try t.expectApproxEqAbs(@as(f64, 2), c.lat(), 1e-9);

    // A degenerate (collinear / 2-point) ring has no centroid.
    var deg = [_]LonLat{ LonLat.init(0, 0), LonLat.init(1, 1) };
    try t.expect(ringCentroid(deg[0..]) == null);
}

test "area representative point uses polylabel when the centroid falls outside" {
    const t = std.testing;
    // A "U" / C-shaped ring: the centre of gravity sits in the notch, OUTSIDE the
    // area, so the naive centroid (and a vertex average) would place a symbol off the
    // polygon. The polylabel pole of inaccessibility must land strictly inside.
    var u = [_]LonLat{
        LonLat.init(0, 0), LonLat.init(10, 0), LonLat.init(10, 3),  LonLat.init(3, 3),
        LonLat.init(3, 7), LonLat.init(10, 7), LonLat.init(10, 10), LonLat.init(0, 10),
    };
    var parts = [_][]LonLat{u[0..]};
    const cen = ringCentroid(u[0..]).?;
    try t.expect(!pointInRingsEvenOdd(cen.lon(), cen.lat(), parts[0..])); // centroid is outside
    const rp = areaRepresentativePoint(t.allocator, parts[0..]).?;
    try t.expect(pointInRingsEvenOdd(rp.lon(), rp.lat(), parts[0..])); // chosen point is inside

    // A square with a central hole: the point must avoid the hole.
    var outer = [_]LonLat{ LonLat.init(0, 0), LonLat.init(20, 0), LonLat.init(20, 20), LonLat.init(0, 20) };
    var hole = [_]LonLat{ LonLat.init(7, 7), LonLat.init(13, 7), LonLat.init(13, 13), LonLat.init(7, 13) };
    var holed = [_][]LonLat{ outer[0..], hole[0..] };
    const hp = areaRepresentativePoint(t.allocator, holed[0..]).?;
    try t.expect(pointInRingsEvenOdd(hp.lon(), hp.lat(), holed[0..])); // inside outer, outside hole
}

// S-57 vector record names (RCNM).
pub const RCNM_VI: u8 = 110; // isolated node
pub const RCNM_VC: u8 = 120; // connected node
pub const RCNM_VE: u8 = 130; // edge
pub const RCNM_VF: u8 = 140; // face

pub const DatasetParams = struct {
    // S-57 7.3.2.1 table 7.6 types all three as b14, which 7.2.2.1 table 7.2
    // defines as a 4-byte UNSIGNED integer. comf and somf are held wide enough
    // for the whole domain. cscl stays i32 because the band mapping and the
    // chart metadata carry it as one, and a compilation scale above 2^31-1
    // reads as unknown.
    comf: i64 = 10_000_000, // coordinate multiplication factor (1e7)
    somf: i64 = 10, // sounding multiplication factor
    cscl: i32 = 0, // compilation scale (1:N)
};

pub const Name = struct { rcnm: u8, rcid: u32 };

pub const SpatialRef = struct {
    name: Name,
    ornt: u8, // 1=forward, 2=reverse, 255=null (FSPT)
    usag: u8 = 0, // USAG masking usage: 1=exterior, 2=interior, 3=exterior boundary truncated by data limit
    mask: u8 = 0, // MASK: 1=mask (edge not drawn), 2=show, 255=null
};

/// One FFPT pointer — a feature-to-feature object reference (S-57 App. B.1, the
/// feature-record analogue of FSPT). `lnam` is the referenced feature's LNAM =
/// AGEN(2)+FIDN(4)+FIDS(2), packed identically to `Feature.foid` (via foidKey) so
/// it joins straight against the cell's FOID index (Cell.featureIndexByFoid). RIND
/// is the relationship indicator: 1=master, 2=slave, 3=peer.
pub const FeatureRef = struct {
    lnam: u64, // referenced feature's FOID composite key (foidKey packing)
    rind: u8, // 1=master, 2=slave, 3=peer
    comt: []const u8 = "", // FFPT COMT free-text comment
};

/// A long name (LNAM = AGEN+FIDN+FIDS, in the foidKey packing) as GDAL's
/// S-57 driver writes it: 16 upper-case hex digits, AGEN(4) FIDN(8) FIDS(4).
pub fn lnamHex(key: u64) [16]u8 {
    var buf: [16]u8 = undefined;
    _ = std.fmt.bufPrint(&buf, "{X:0>4}{X:0>8}{X:0>4}", .{ key >> 48, (key >> 16) & 0xffff_ffff, key & 0xffff }) catch unreachable;
    return buf;
}

test "lnamHex matches the GDAL form" {
    // AGEN 550 (0x0226), FIDN 0x000263DC, FIDS 1, as US5MD1MC carries them.
    const key = (@as(u64, 0x0226) << 48) | (@as(u64, 0x000263DC) << 16) | 1;
    try std.testing.expectEqualStrings("0226000263DC0001", &lnamHex(key));
    try std.testing.expectEqualStrings("0000000000000000", &lnamHex(0));
}

/// One VRPT pointer. The full list is retained so a VRPC-controlled partial modify
/// (.001+ update) is an indexed insert/delete/modify, not a wholesale replace.
fn isNode(rcnm: u8) bool {
    return rcnm == RCNM_VI or rcnm == RCNM_VC;
}

pub const VPtr = struct { rcid: u32, topi: u8 }; // TOPI 1=begin, 2=end, 3=left, 4=right

pub const VectorRecord = struct {
    rcnm: u8,
    rcid: u32,
    points: []LonLat, // SG2D coordinates (node = 1 point; edge = interior chain)
    soundings: []Sounding, // SG3D (sounding nodes)
    begin_node: u32 = 0, // VRPT TOPI=1 (edges) — connected-node RCID (derived from vptrs)
    end_node: u32 = 0, // VRPT TOPI=2 (edges)
    vptrs: []const VPtr = &.{}, // full VRPT pointer list (for VRPC indexed edits)
    quapos: i32 = 0, // QUAPOS quality of position (S-57 spatial-level ATTV); 0 if absent
};

// S-57 attribute codes (Appendix A) used by portrayal.
pub const ATTR_DRVAL1: u16 = 87;
pub const ATTR_DRVAL2: u16 = 88;
pub const ATTR_VALSOU: u16 = 179;
pub const ATTR_CATWRK: u16 = 71; // category of wreck (1 non-dangerous) -> defaultClearanceDepth
pub const ATTR_EXPSOU: u16 = 93; // exposition of sounding against the depth area -> defaultClearanceDepth
pub const ATTR_WATLEV: u16 = 187; // water level effect -> defaultClearanceDepth
pub const ATTR_VALDCO: u16 = 174;
pub const ATTR_QUASOU: u16 = 125; // quality of sounding measurement -> SNDFRM04 low-accuracy ring (3,4,5,8,9)
pub const ATTR_TECSOU: u16 = 156; // technique of sounding measurement -> SNDFRM04 swept B1 (4,18)
pub const ATTR_STATUS: u16 = 149; // status -> SNDFRM04 low-accuracy ring when existence-doubtful (18)
pub const ATTR_OBJNAM: u16 = 116;
pub const ATTR_NOBJNM: u16 = 301; // object name in national language (NATF)
pub const ATTR_NINFOM: u16 = 300; // information text in national language (NATF)
pub const ATTR_NTXTDS: u16 = 304; // external text-file name in national language (NATF)
pub const ATTR_INFORM: u16 = 102; // information text -> `information` complex .text (ProcessNauticalInformation VG 90020)
pub const ATTR_TXTDSC: u16 = 158; // external text-file name -> `information` complex .fileReference (VG 90021)
pub const ATTR_CATZOC: u16 = 72; // M_QUAL category of zone of confidence
pub const ATTR_SOUACC: u16 = 144; // sounding accuracy -> M_QUAL verticalUncertainty override (S-65 §2.2.3.1)
pub const ATTR_DATEND: u16 = 85; // date end -> fixedDateRange.dateEnd
pub const ATTR_DATSTA: u16 = 86; // date start -> fixedDateRange.dateStart
pub const ATTR_PEREND: u16 = 118; // periodic date end -> periodicDateRange.dateEnd
pub const ATTR_PERSTA: u16 = 119; // periodic date start -> periodicDateRange.dateStart
pub const ATTR_SUREND: u16 = 151; // survey date end -> surveyDateRange.dateEnd
pub const ATTR_SURSTA: u16 = 152; // survey date start -> surveyDateRange.dateStart
pub const ATTR_POSACC: u16 = 401; // positional accuracy -> M_QUAL horizontalPositionUncertainty override
pub const ATTR_QUAPOS: u16 = 402; // spatial-level quality of position (ATTV on edges/nodes)
pub const ATTR_ORIENT: u16 = 117; // orientation -> S-101 complex `orientation`
pub const ATTR_HORCLR: u16 = 98; // horizontal clearance -> horizontalClearanceFixed
pub const ATTR_VERCLR: u16 = 181; // vertical clearance -> verticalClearanceFixed
pub const ATTR_VERCCL: u16 = 182; // vertical clearance closed -> verticalClearanceClosed
pub const ATTR_VERCOP: u16 = 183; // vertical clearance open -> verticalClearanceOpen
pub const ATTR_VERCSA: u16 = 184; // safe vertical clearance -> verticalClearanceSafe
pub const ATTR_TOPSHP: u16 = 171; // topmark/daymark shape -> topmark.topmarkDaymarkShape
pub const ATTR_COLOUR: u16 = 75; // colour -> topmark.colour (and the simple `colour`)
pub const ATTR_CATLIT: u16 = 37; // category of light (1 directional, 6 air obstruction, 7 fog detector)
pub const ATTR_CATMOR: u16 = 40; // category of mooring/warping facility -> MORFAC class routing
pub const ATTR_CATCBL: u16 = 11; // category of cable -> categoryOfCable (4, 5 -> 10)
pub const ATTR_CATPRA: u16 = 48; // category of production area -> also categoryOfOffshoreProductionArea
pub const ATTR_CONRAD: u16 = 82; // radar conspicuous -> the boolean radarConspicuous
pub const ATTR_CURVEL: u16 = 84; // current velocity (knots) -> speed.speedMaximum
pub const ATTR_NATSUR: u16 = 113; // nature of surface (list) -> surfaceCharacteristics[].natureOfSurface
pub const ATTR_NATQUA: u16 = 114; // terms for the nature of surface (list, by the same places)
pub const ATTR_VALLMA: u16 = 175; // value of local magnetic anomaly (minutes; S-101 has degrees) -> valueOfLocalMagneticAnomaly.magneticAnomalyValue
pub const ATTR_SECTR1: u16 = 136; // sector limit one -> sectorLimitOne.sectorBearing
pub const ATTR_SECTR2: u16 = 137; // sector limit two -> sectorLimitTwo.sectorBearing
pub const ATTR_LITCHR: u16 = 107; // light characteristic -> lightCharacteristic
pub const ATTR_LITVIS: u16 = 108; // light visibility -> lightVisibility
pub const ATTR_SIGGRP: u16 = 141; // signal group -> signalGroup
pub const ATTR_SIGPER: u16 = 142; // signal period -> signalPeriod
pub const ATTR_VALNMR: u16 = 178; // value of nominal range -> valueOfNominalRange
pub const ATTR_CATCTR: u16 = 16; // category of control point -> categoryOfLandmark (S-65 §4.3: 1->22, 5->23)
pub const ATTR_CATBRG: u16 = 9; // category of bridge -> openingBridge (2, 3, 4, 5, 7 = opening) + categoryOfOpeningBridge
pub const ATTR_BOYSHP: u16 = 4; // buoy shape
pub const ATTR_CATACH: u16 = 8; // category of anchorage (8 = small craft mooring -> MooringArea)
pub const ATTR_CATDIS: u16 = 21; // category of distance mark -> distanceMarkVisible
pub const ATTR_CATLMK: u16 = 35; // category of landmark (19 = windmotor -> WindTurbine)
pub const ATTR_CATOBS: u16 = 42; // category of obstruction (6 = foul area -> defaultClearanceDepth, 7 = foul ground -> FoulGround)
pub const ATTR_CATSPM: u16 = 66; // category of special purpose mark
pub const ATTR_CATWED: u16 = 70; // category of weed/kelp (3 = sea grass -> Seagrass)
pub const ATTR_COLPAT: u16 = 76; // colour pattern

pub const OBJL_ADMARE: u16 = 1; // ADMARE: administration area
pub const OBJL_ACHBRT: u16 = 3; // ACHBRT: -> AnchorBerth / MooringArea (CATACH 8)
pub const OBJL_ACHARE: u16 = 4; // ACHARE: -> AnchorageArea / MooringArea (CATACH 8)
pub const OBJL_CTRPNT: u16 = 33; // CTRPNT: control point -> Landmark (S-65 §4.3)
pub const OBJL_BOYSPP: u16 = 19; // BOYSPP: -> SpecialPurposeGeneralBuoy / EmergencyWreckMarkingBuoy
pub const OBJL_BRIDGE: u16 = 11; // BRIDGE: -> Bridge (line/area) / Landmark (point); openingBridge from CATBRG
pub const OBJL_DAMCON: u16 = 38; // DAMCON: dam -> Dam (line/area) / Landmark (point, S-65 §4.8.15)
pub const OBJL_DISMAR: u16 = 44; // DISMAR: distance mark
pub const OBJL_LNDARE: u16 = 71; // LNDARE: land area (inTheWater land/water test)
pub const OBJL_LIGHTS: u16 = 75; // LIGHTS: attribute-dependent class routing
pub const OBJL_LNDMRK: u16 = 74; // LNDMRK: -> Landmark / WindTurbine (CATLMK 19)
pub const OBJL_OBSTRN: u16 = 86; // OBSTRN: -> Obstruction / FoulGround (CATOBS 7)
pub const OBJL_WEDKLP: u16 = 158; // WEDKLP: -> WeedKelp / Seagrass (CATWED 3)
pub const OBJL_MORFAC: u16 = 84; // MORFAC: mooring/warping facility (CATMOR-routed)
pub const OBJL_TOPMAR: u16 = 144; // TOPMAR: folded into its co-located buoy/beacon
pub const OBJL_TSELNE: u16 = 145; // TSELNE: traffic separation line -> SeparationZoneOrLine
pub const OBJL_TSEZNE: u16 = 150; // TSEZNE: traffic separation zone -> SeparationZoneOrLine

/// True for a QUAPOS that means "low accuracy" — S-52 draws such geometry DASHED
/// (approximate-position line style). I.e. present and not surveyed (1), precisely
/// known (10) or calculated (11). 0 means the attribute was absent.
pub fn isLowAccuracyQuapos(q: i32) bool {
    return q != 0 and q != 1 and q != 10 and q != 11;
}

pub const NodeQuapos = std.AutoHashMapUnmanaged(u64, i32);

/// The QUAPOS of each node of `vectors` that has one, for Cell.node_quapos.
pub fn nodeQuapos(a: Allocator, vectors: []const VectorRecord) !NodeQuapos {
    var out: NodeQuapos = .empty;
    for (vectors) |v| {
        if (v.quapos == 0 or (v.rcnm != RCNM_VI and v.rcnm != RCNM_VC)) continue;
        try out.put(a, vkey.of(v.rcnm, v.rcid), v.quapos);
    }
    return out;
}

/// True when any FSPT edge ref carries MASK/USAG masking info (S-52 §8.6.2). When
/// false the drawn geometry equals the full geometry, so callers keep the fast path
/// (the precomputed/full parts) instead of re-assembling a drawable subset.
pub fn hasBoundaryMaskInfo(f: Feature) bool {
    for (f.refs) |ref| {
        if (ref.name.rcnm != RCNM_VE) continue;
        if (ref.mask != 0 or ref.usag != 0) return true;
    }
    return false;
}

/// COALNE (30) / LNDARE (71) / SLCONS (122): the classes whose edges define the
/// coastline. Their own boundaries are drawn; OTHER area features that share one of
/// their edges suppress that edge (derived coast-coincident masking, see Cell.coast_edges).
pub fn isCoastDefiner(objl: u16) bool {
    return objl == 30 or objl == 71 or objl == 122;
}

pub const Attr = struct { code: u16, value: []const u8 };

pub const Feature = struct {
    rcnm: u8,
    rcid: u32,
    prim: u8, // 1=point, 2=line, 3=area, 255=none
    objl: u16, // S-57 object class code
    /// FOID composite key (AGEN<<48 | FIDN<<32-ish, see foidKey) — the world-wide
    /// unique feature-object identity (S-57 §7.6.2). The SAME real-world object
    /// charted in several cells (US3/US4/US5 copies) carries the SAME FOID, so
    /// cross-cell object matching keys on it. 0 = record had no/short FOID field.
    foid: u64 = 0,
    refs: []const SpatialRef = &.{}, // FSPT spatial pointers
    attrs: []const Attr = &.{}, // ATTF attributes
    /// The attributes that the record names with no value: the value is not known
    /// (S-57 Part 3, 2.1). They are not in `attrs`, so attr() reads them as absent.
    unknown: []const u16 = &.{},
    /// The attributes as the cell states them, when `charted_feet` changed `attrs`. A
    /// report of the object shows these.
    stated: ?[]const Attr = null,
    frefs: []const FeatureRef = &.{}, // FFPT feature-to-feature object pointers

    pub fn attr(self: Feature, code: u16) ?[]const u8 {
        for (self.attrs) |x| if (x.code == code) return x.value;
        return null;
    }

    pub fn attrFloat(self: Feature, code: u16) ?f64 {
        const v = self.attr(code) orelse return null;
        return finite(std.fmt.parseFloat(f64, std.mem.trim(u8, v, FLOAT_WS)) catch null);
    }
};

/// A NaN or an infinity in an attribute or a catalog field is not a value:
/// it reads as absent.
fn finite(v: ?f64) ?f64 {
    const x = v orelse return null;
    return if (std.math.isFinite(x)) x else null;
}

/// One slot of Cell.sign_fits: what the fit was asked for, and the fit.
pub const SignFit = struct {
    set: bool = false,
    name: [16]u8 = undefined,
    name_len: u8 = 0,
    rotation: f64 = 0,
    north: bool = false,
    pivot: LonLat = .{ .lon_e7 = 0, .lat_e7 = 0 },
    north_up: ?i64 = null,
    turned: ?i64 = null,
};

/// The coordinates of an edge, borrowing the interior points from the cell.
/// The begin or end node can be absent, including on partial updates.
pub const EdgePath = struct {
    begin: ?LonLat = null,
    interior: []const LonLat = &.{},
    end: ?LonLat = null,

    pub fn len(self: EdgePath) usize {
        return self.interior.len + @intFromBool(self.begin != null) + @intFromBool(self.end != null);
    }

    /// The endpoint of a nonempty edge, in the requested direction.
    pub fn first(self: EdgePath, reverse: bool) LonLat {
        if (reverse) return self.end orelse if (self.interior.len != 0) self.interior[self.interior.len - 1] else self.begin.?;
        return self.begin orelse if (self.interior.len != 0) self.interior[0] else self.end.?;
    }

    /// Append directly to the final line. A join shares the first point with
    /// the line, even if that point comes from the interior of the edge.
    pub fn append(self: EdgePath, a: Allocator, out: *std.ArrayList(LonLat), reverse: bool, join: bool) !void {
        const n = self.len();
        const skip: usize = @intFromBool(join);
        if (n <= skip) return;
        const dest = try out.addManyAsSlice(a, n - skip);
        self.write(dest, reverse, join);
    }

    fn write(self: EdgePath, dest: []LonLat, reverse: bool, join: bool) void {
        const start = if (reverse) self.end else self.begin;
        const finish = if (reverse) self.begin else self.end;
        var i: usize = 0;
        if (!join) {
            if (start) |p| {
                dest[0] = p;
                i = 1;
            }
        }
        const skip: usize = @intFromBool(join and start == null);
        const count = self.interior.len - skip;
        if (reverse) {
            for (dest[i..][0..count], 0..) |*d, k| d.* = self.interior[count - 1 - k];
        } else {
            @memcpy(dest[i..][0..count], self.interior[skip..]);
        }
        if (finish) |p| dest[i + count] = p;
    }
};

pub const Cell = struct {
    params: DatasetParams,
    /// DSID identification after the applied update chain (strings arena-owned).
    dsid: Dsid = .{},
    /// Source ENC cell name (dataset name, e.g. "US4MD81M") for the cursor-pick
    /// report's "source cell" badge. Set by the loader from the filename stem after
    /// parse (the parser sees only bytes); "" when unknown (the `cell` prop is omitted).
    name: []const u8 = "",
    /// The attribute values of a native S-101 chart that end as a file name does,
    /// also those of its information records, which are no features. Empty for an
    /// S-57 chart, whose features have all of them.
    file_names: []const []const u8 = &.{},
    /// Update files applied whole. Short of the chain supplied when one failed
    /// to merge, which stops the chain and keeps the cell.
    updates_applied: usize = 0,
    /// The producer cancelled the chart (S-57 Appendix B.1, 5.7): an update
    /// with edition 0 and no record beside its DSID. The features are those of
    /// the chart before it, so a caller has to say that the chart is withdrawn.
    cancelled: bool = false,
    /// The records that the base states in DSSI and does not have: a file that
    /// was cut between two records. 0 when all are there, or when DSSI states
    /// no counts.
    missing_records: u32 = 0,
    vectors: []VectorRecord,
    features: []const Feature,
    nodes: std.AutoHashMap(u64, LonLat), // (rcnm<<32|rcid) -> point (VI/VC)
    edges: std.AutoHashMap(u32, usize), // edge rcid -> index into vectors
    /// The QUAPOS of each node that has one, by the key of `nodes`. Arena-backed.
    node_quapos: NodeQuapos = .empty,
    sounding_vecs: std.AutoHashMap(u64, usize), // (rcnm<<32|rcid) -> vector idx (SG3D nodes)
    /// Edge RCIDs referenced by any coast-definer (COALNE/LNDARE/SLCONS). A non-coast-
    /// definer area's boundary edge that's in here IS the coastline, so it's dropped
    /// from that area's DRAWN boundary (the COALNE/SLCONS line already strokes it) —
    /// S-57 App. B.1 Annex A §17 scn 2. Arena-backed (freed with the cell); empty for
    /// cells with no coast.
    coast_edges: std.AutoHashMapUnmanaged(u32, void) = .{},
    /// The depth area edges that are the safety contour for some value of the
    /// mariner, by edge RCID. Arena-backed.
    safety_edges: safety.Edges = .empty,
    /// The lines of `safety_edges` for each feature index, built once by the
    /// baker (scene.buildSafetyRuns). null = assembled for each tile.
    safety_runs: ?[]const []const safety.Run = null,
    /// FOID (LNAM composite key) -> index into `features`, built once from the
    /// flattened features. Resolves an FFPT feature-to-feature pointer's LNAM to the
    /// feature it references (Cell.featureIndexByFoid). Arena-backed (freed with the
    /// cell); empty for cells whose features carry no FOID. Last-wins on duplicate FOID,
    /// matching the update-merge index.
    foid_index: std.AutoHashMapUnmanaged(u64, usize) = .{},
    /// Per-feature anchor, indexed by feature index: the representative (label) point
    /// of an area, or the middle of a line. Built
    /// once per cell by the baker (scene.buildLabelCache) so the per-tile emit reuses
    /// it instead of re-running the pole-of-inaccessibility (polylabel) search for every
    /// tile a feature touches — the dominant bake cost. null = not built (the live
    /// single-tile path falls back to an on-demand search). Allocated in the baker's
    /// geometry arena, not the cell arena.
    label_cache: ?[]const ?LonLat = null,
    /// The same for a live view, which fills a slot when it first needs one. Only one
    /// thread draws a live chart.
    anchors: ?[]?LonLat = null,
    /// What `readCoverage` gave before, for a live view.
    covered: ?[]const []const []const LonLat = null,
    /// Per-feature rings in which a sign beside its pivot must lie, indexed by feature
    /// index (scene.buildSignGround). No rings: all of the area. A null slot is not
    /// worked out, and the emit does it itself.
    sign_ground: ?[]const ?[]const []const LonLat = null,
    /// The last fit of a sign beside the pivot of each area, by feature index
    /// (scene.signFit). The fit is the same in each tile, and it reads each edge of
    /// the area. More than one thread reads and writes a slot, under the lock of
    /// the scene.
    sign_fits: ?[]SignFit = null,
    /// The least and the greatest longitude of the points, in degrees (`unfold`).
    span: [2]f64 = .{ 0, 0 },
    /// The least and the greatest latitude of the points, in degrees.
    span_lat: [2]f64 = .{ 0, 0 },
    /// Per-feature DRAWN-boundary cache (area features whose stroked boundary differs
    /// from the full fill ring — `needsDrawableBoundary`), built once per cell by the
    /// baker (scene.buildDrawnBoundary). A null slot means "stroke the full ring" (no
    /// masked/coast edges to drop). See `DrawnBoundary`: it carries the drawn parts plus
    /// each vertex's precomputed web-mercator world coord, so the per-tile emit reprojects
    /// the boundary with a cheap linear map instead of the transcendental projection on
    /// every tile the area spans — the dominant cost on Inland-ENC cells whose fairway /
    /// depth areas share long coast boundaries. Allocated in the baker's geometry arena,
    /// not the cell arena; null = not built (the live single-tile path reconstructs +
    /// projects on demand, byte-identical).
    drawn_boundary: ?[]const ?DrawnBoundary = null,
    /// Per feature: a solid line of it has dashes, for a position of low accuracy
    /// (scene.buildLowAccuracy). null: looked up for each tile.
    low_accuracy: ?[]const bool = null,
    /// True when this cell was assembled from a NATIVE S-101 dataset (s101.native)
    /// rather than parsed from an S-57 source. It carries the S-57 geometry model
    /// but its features draw their portrayal from S-101-native `adapter.Adapted`
    /// (`native_adapted`), so an `objl` may be a surrogate or 0 even though the
    /// feature has a valid S-101 class. Downstream code that would treat "no S-57
    /// class" as "unknown feature" must exempt native cells.
    native: bool = false,
    /// Native S-101 pick-report data, indexed by feature index (native cells only;
    /// null otherwise): the feature's S-101 class name and a JSON object of its
    /// S-101 attributes (the CNode tree, UTF-8 preserved). The cursor-pick report
    /// serves these for a native cell in place of the S-57 acronym + `encodeS57Attrs`,
    /// which would report only the surrogate attributes. Arena-backed (freed with the cell).
    pick_class: ?[]const []const u8 = null,
    pick_json: ?[]const []const u8 = null,
    /// The portrayal records of a native chart: a `*const []s101.adapter.Adapted`
    /// in the arena. `adapter.adaptCell` gives them, so that no caller converts a
    /// native chart as an S-57 one.
    native_adapted: ?*const anyopaque = null,
    arena: std.heap.ArenaAllocator,

    pub fn deinit(self: *Cell) void {
        self.nodes.deinit();
        self.edges.deinit();
        self.sounding_vecs.deinit();
        self.arena.deinit();
    }

    /// Index into `features` of the feature identified by FFPT LNAM / FOID composite
    /// key `foid`, or null when the cell carries no such feature. Backs feature-to-
    /// feature association resolution (portray HostFeatureGetAssociatedFeatureIDs).
    pub fn featureIndexByFoid(self: *const Cell, foid: u64) ?usize {
        if (foid == 0) return null;
        return self.foid_index.get(foid);
    }

    /// All soundings (lon/lat/depth) carried by a multipoint feature's
    /// referenced VI vector records (SG3D). Used for SOUNDG portrayal.
    pub fn soundingsFor(self: Cell, a: Allocator, f: Feature) ![]Sounding {
        var out = std.ArrayList(Sounding).empty;
        for (f.refs) |ref| try out.appendSlice(a, self.soundingsAt(ref.name));
        return out.items;
    }

    /// The soundings of one vector record, or none.
    pub fn soundingsAt(self: *const Cell, name: Name) []Sounding {
        const idx = self.sounding_vecs.get((@as(u64, name.rcnm) << 32) | name.rcid) orelse return &.{};
        return self.vectors[idx].soundings;
    }

    fn nodeCoord(self: Cell, rcid: u32) ?LonLat {
        const key_vc = (@as(u64, RCNM_VC) << 32) | rcid;
        if (self.nodes.get(key_vc)) |p| return p;
        const key_vi = (@as(u64, RCNM_VI) << 32) | rcid;
        return self.nodes.get(key_vi);
    }

    fn edgePathFor(self: *const Cell, e: *const VectorRecord) EdgePath {
        return .{
            .begin = if (e.begin_node == 0) null else self.nodeCoord(e.begin_node),
            .interior = e.points,
            .end = if (e.end_node == 0) null else self.nodeCoord(e.end_node),
        };
    }

    /// Borrow an edge in storage order. A missing reference has no points.
    pub fn edgePath(self: *const Cell, rcid: u32) EdgePath {
        const idx = self.edges.get(rcid) orelse return .{};
        return self.edgePathFor(&self.vectors[idx]);
    }

    /// One edge's full coordinates: begin node + interior SG2D + end node,
    /// reversed if ornt==2. Returns a fresh slice (caller arena).
    pub fn edgeCoordsRaw(self: Cell, a: Allocator, edge_rcid: u32, ornt: u8) ![]LonLat {
        const path = self.edgePath(edge_rcid);
        const out = try a.alloc(LonLat, path.len());
        path.write(out, ornt == 2, false);
        return out;
    }

    const Edges = enum { all, drawn, masked };

    /// Keep FSPT order. In a filtered line a dropped or unresolved edge
    /// also breaks the current part. An unfiltered line skips missing edges.
    fn chain(self: *const Cell, a: Allocator, f: Feature, comptime which: Edges) ![][]LonLat {
        const mask_coast = f.prim == 3 and !isCoastDefiner(f.objl);
        var parts = std.ArrayList([]LonLat).empty;
        var cur = std.ArrayList(LonLat).empty;
        for (f.refs) |ref| {
            if (ref.name.rcnm != RCNM_VE) continue;
            const masked = which != .all and (ref.mask == 1 or ref.usag == 3 or
                (mask_coast and self.coast_edges.contains(ref.name.rcid)));
            const take = which == .all or masked == (which == .masked);
            const edge: EdgePath = if (take) self.edgePath(ref.name.rcid) else .{};
            if (edge.len() == 0) {
                if (which != .all and cur.items.len != 0) {
                    try parts.append(a, cur.items);
                    cur = .empty;
                }
                continue;
            }
            var rev = ref.ornt == 2;
            if (cur.items.len != 0) {
                const tail = coordKey(cur.items[cur.items.len - 1]);
                if (tail != coordKey(edge.first(rev))) {
                    if (tail == coordKey(edge.first(!rev))) {
                        rev = !rev;
                    } else {
                        try parts.append(a, cur.items);
                        cur = .empty;
                    }
                }
            }
            try edge.append(a, &cur, rev, cur.items.len != 0);
        }
        if (cur.items.len != 0) try parts.append(a, cur.items);
        return parts.items;
    }

    /// Assemble a feature's line/area geometry into one or more connected parts.
    /// Edges are taken in FSPT order; a part is extended while each edge's start
    /// touches the current tail (the shared node is dropped), and a NEW part is
    /// started at any discontinuity. This keeps disjoint rings / multi-part
    /// geometry separate instead of joining them with a spurious straight jump
    /// across the cell (the cause of long crossing lines on areas like CTNARE).
    pub fn lineGeometryParts(self: Cell, a: Allocator, f: Feature) ![][]LonLat {
        return self.chain(a, f, .all);
    }

    /// The cell's M_COVR (objl 302) data-coverage polygons with CATCOV(attr 18)==1,
    /// for per-scale cell quilting — the finer cell (smaller CSCL) owns the area its
    /// coverage contains, suppressing a coarser cell there. Each entry is one M_COVR
    /// feature's rings. Allocated in `a` (assemble once per cell, reuse per tile).
    pub fn mcovrCoverage(self: Cell, a: Allocator) []const []const []const LonLat {
        return self.readCoverage(a) catch &.{};
    }

    /// A live chart must distinguish absent coverage from a failed read.
    pub fn readCoverage(self: Cell, a: Allocator) ![]const []const []const LonLat {
        if (self.covered) |c| return c;
        var polys = std.ArrayList([]const []const LonLat).empty;
        for (self.features) |f| {
            if (f.objl != 302) continue; // M_COVR
            const cv = f.attr(18) orelse continue; // CATCOV (S-57 attr 18)
            const n = std.fmt.parseInt(i64, std.mem.trim(u8, cv, " "), 10) catch continue;
            if (n != 1) continue; // 1 = coverage available (2 = no coverage)
            const rings = try self.lineGeometryParts(a, f);
            if (rings.len > 0) try polys.append(a, rings);
        }
        return polys.items;
    }

    /// The box of each M_COVR of the cell, with data (CATCOV 1) and without (2):
    /// the limit of the chart. Its min is above its max when there is none.
    pub fn coverageBounds(self: Cell, a: Allocator) [4]f64 {
        var b = [4]f64{ 1e9, 1e9, -1e9, -1e9 };
        for (self.features) |f| {
            if (f.objl != 302) continue; // M_COVR
            for (self.lineGeometryParts(a, f) catch continue) |ring| for (ring) |p| {
                b[0] = @min(b[0], p.lon());
                b[1] = @min(b[1], p.lat());
                b[2] = @max(b[2], p.lon());
                b[3] = @max(b[3], p.lat());
            };
        }
        return b;
    }

    /// Legacy single-chain assembly (concatenate all FSPT edges). Prefer
    /// lineGeometryParts; kept for callers/tests that want one flat chain.
    pub fn lineGeometry(self: Cell, a: Allocator, f: Feature) ![]LonLat {
        var out = std.ArrayList(LonLat).empty;
        for (try self.lineGeometryParts(a, f)) |part| {
            var items = part;
            if (out.items.len > 0 and items.len > 0) {
                const tail = out.items[out.items.len - 1];
                if (tail.lon_e7 == items[0].lon_e7 and tail.lat_e7 == items[0].lat_e7) items = items[1..];
            }
            try out.appendSlice(a, items);
        }
        return out.items;
    }

    fn coordKey(p: LonLat) u64 {
        return (@as(u64, @as(u32, @bitCast(p.lon_e7))) << 32) | @as(u64, @as(u32, @bitCast(p.lat_e7)));
    }

    /// A ring normally follows the references in order. If the first
    /// unused segment touches the tail, it wins even at a junction. Build
    /// an index only after a gap in that order, then keep the same rule
    /// for ties. Leave the spans in the chart and copy each point once.
    pub fn areaGeometryParts(self: Cell, a: Allocator, f: Feature) ![][]LonLat {
        const Segment = struct {
            path: EdgePath,
            rev: bool,
            used: bool = false,

            fn start(s: *const @This()) u64 {
                return coordKey(s.path.first(s.rev));
            }

            fn end(s: *const @This()) u64 {
                return coordKey(s.path.first(!s.rev));
            }
        };
        const storage = try a.alloc(Segment, f.refs.len);
        var n: usize = 0;
        for (f.refs) |ref| {
            if (ref.name.rcnm != RCNM_VE) continue;
            const path = self.edgePath(ref.name.rcid);
            if (path.len() < 2) continue;
            storage[n] = .{ .path = path, .rev = ref.ornt == 2 };
            n += 1;
        }
        if (n == 0) return &.{};
        const segs = storage[0..n];
        var endpoints = std.AutoHashMap(u64, std.ArrayList(usize)).init(a);
        var parts = std.ArrayList([]LonLat).empty;
        var next: usize = 0;
        // Store the traversal order before allocating the points. A
        // growing array in an arena would also keep each shorter line.
        const order = try a.alloc(usize, n);
        while (next < n) {
            var current = next;
            var length = segs[next].path.len();
            var count: usize = 0;
            const start = segs[next].start();
            var tail = start;
            while (true) {
                const seg = &segs[current];
                seg.used = true;
                if (count != 0) {
                    if (seg.start() != tail) seg.rev = !seg.rev;
                    length = std.math.add(usize, length, seg.path.len() - 1) catch return error.OutOfMemory;
                }
                order[count] = current;
                count += 1;
                tail = seg.end();
                while (next < n and segs[next].used) next += 1;
                if (tail == start or next == n) break;
                if (segs[next].start() == tail or segs[next].end() == tail) {
                    current = next;
                    continue;
                }

                // A gap. Index just the remaining endpoints in FSPT order.
                if (endpoints.count() == 0) {
                    for (segs[next..], next..) |*s, i| {
                        if (s.used) continue;
                        const ends = [2]u64{ s.start(), s.end() };
                        for (ends, 0..) |key, k| {
                            if (k == 1 and key == ends[0]) continue;
                            const slot = try endpoints.getOrPut(key);
                            if (!slot.found_existing) slot.value_ptr.* = .empty;
                            try slot.value_ptr.append(a, i);
                        }
                    }
                }
                const choices = endpoints.get(tail) orelse break;
                current = for (choices.items) |i| {
                    if (!segs[i].used) break i;
                } else break;
            }
            // Close dead ends and omit a two-point loop just as before.
            if (tail != start) length = std.math.add(usize, length, 1) catch return error.OutOfMemory;
            if (length < 3) continue;
            var ring = try std.ArrayList(LonLat).initCapacity(a, length);
            for (order[0..count]) |i| {
                const s = &segs[i];
                try s.path.append(a, &ring, s.rev, ring.items.len != 0);
            }
            if (tail != start) ring.appendAssumeCapacity(ring.items[0]);
            try parts.append(a, ring.items);
        }
        return parts.items;
    }
    /// Geometry assembly dispatched by primitive: areas (prim 3) reassemble rings by
    /// topology (areaGeometryParts), lines (prim 2) chain in FSPT order
    /// (lineGeometryParts) — mirroring the oracle's polygon vs line-string builders.
    pub fn geometryParts(self: Cell, a: Allocator, f: Feature) ![][]LonLat {
        return if (f.prim == 3) self.areaGeometryParts(a, f) else self.lineGeometryParts(a, f);
    }

    /// Like lineGeometryParts but for the DRAWN boundary/line geometry (S-52 §8.6.2):
    /// edges flagged MASK==1 (masked) or USAG==3 (exterior boundary truncated by the
    /// data limit) are dropped, so they don't stroke as spurious boundary lines. A
    /// dropped (or degenerate) edge breaks continuity, so the next drawn edge starts a
    /// fresh part. The FILL geometry (lineGeometryParts) is deliberately untouched —
    /// the fill still uses complete rings. Only meaningful when hasBoundaryMaskInfo(f).
    pub fn drawableLineParts(self: Cell, a: Allocator, f: Feature) ![][]LonLat {
        return self.chain(a, f, .drawn);
    }

    /// The complement of drawableLineParts: ONLY the edges §8.6.2 masking drops —
    /// MASK==1, USAG==3, or coast-coincident on a non-coast-definer area. These are
    /// the cell-limit stretches of a boundary; the meta-bounds inspection view bakes
    /// them (tagged) so a meta object can be outlined even where its whole boundary
    /// is the cell limit. Kept edges are chained into continuous parts like the
    /// drawable walk; a drawn (or degenerate) edge breaks the chain.
    pub fn maskedLineParts(self: Cell, a: Allocator, f: Feature) ![][]LonLat {
        return self.chain(a, f, .masked);
    }

    /// True when a feature's DRAWN boundary differs from its full geometry — so the
    /// caller must take the drawableLineParts subset instead of stroking the full
    /// ring. Either it carries explicit MASK/USAG edge flags, OR derived coast masking
    /// will drop a coast-coincident edge from a non-coast-definer area's boundary.
    pub fn needsDrawableBoundary(self: Cell, f: Feature) bool {
        if (hasBoundaryMaskInfo(f)) return true;
        if (f.prim != 3 or isCoastDefiner(f.objl)) return false;
        for (f.refs) |ref| {
            if (ref.name.rcnm == RCNM_VE and self.coast_edges.contains(ref.name.rcid)) return true;
        }
        return false;
    }

    /// A point feature's coordinate (its isolated/connected node).
    pub fn pointGeometry(self: Cell, f: Feature) ?LonLat {
        for (f.refs) |ref| {
            const key = (@as(u64, ref.name.rcnm) << 32) | ref.name.rcid;
            if (self.nodes.get(key)) |p| return p; // exact (RCNM,RCID) match
            // A pointer that names a kind of node means that node only. The number of a
            // node is its own for each kind, so the other kind is another place.
            if (isNode(ref.name.rcnm)) continue;
            // RCID fallback (the pointer names no kind of node): isolated node (VI) FIRST,
            // then connected (VC) — matching the oracle's getNode order, since an
            // isolated node holds the SG3D for a multipoint SOUNDG. nodeCoord() is
            // VC-first (edge endpoints are connected nodes), so the point path can't
            // reuse it without inverting the priority.
            const key_vi = (@as(u64, RCNM_VI) << 32) | ref.name.rcid;
            if (self.nodes.get(key_vi)) |p| return p;
            const key_vc = (@as(u64, RCNM_VC) << 32) | ref.name.rcid;
            if (self.nodes.get(key_vc)) |p| return p;
        }
        return null;
    }

    /// QUAPOS of the node that gives point feature `f` its position (pointGeometry),
    /// or 0 when the node has none.
    pub fn pointQuapos(self: Cell, f: Feature) i32 {
        if (self.node_quapos.count() == 0) return 0;
        for (f.refs) |ref| {
            const kinds = [_]u8{ ref.name.rcnm, RCNM_VI, RCNM_VC };
            for (kinds[0..if (isNode(ref.name.rcnm)) 1 else 3]) |rcnm| {
                const key = vkey.of(rcnm, ref.name.rcid);
                if (self.nodes.contains(key)) return self.node_quapos.get(key) orelse 0;
            }
        }
        return 0;
    }

    /// Effective QUAPOS (quality of position) over a feature's DRAWN edges: the
    /// low-accuracy value held by the MAJORITY of its drawn VE edges, else 0.
    /// QUAPOS is an S-57 spatial-level attribute on the edge records (not a feature
    /// attribute); S-52 draws low-accuracy geometry dashed. Mirrors the Go
    /// constructLineStringGeometry / boundaryQuapos aggregate: masked (MASK==1) and
    /// truncated (USAG==3) edges are not drawn and don't count.
    pub fn featureQuapos(self: Cell, f: Feature) i32 {
        const mask_coast = f.prim == 3 and !isCoastDefiner(f.objl);
        var total: usize = 0;
        var low: usize = 0;
        var low_val: i32 = 0;
        for (f.refs) |ref| {
            if (ref.name.rcnm != RCNM_VE) continue;
            if (ref.mask == 1 or ref.usag == 3) continue; // not drawn
            if (mask_coast and self.coast_edges.contains(ref.name.rcid)) continue; // coast-coincident: not drawn
            const idx = self.edges.get(ref.name.rcid) orelse continue;
            total += 1;
            const q = self.vectors[idx].quapos;
            if (isLowAccuracyQuapos(q)) {
                low += 1;
                low_val = q;
            }
        }
        if (total > 0 and low * 2 > total) return low_val;
        return 0;
    }

    /// True when the drawn edges of a line or an area have both a low-accuracy
    /// QUAPOS and another one, so no value of `featureQuapos` is right for the
    /// whole feature.
    pub fn mixedQuapos(self: Cell, f: Feature) bool {
        if (f.prim == 1) return false;
        var low = false;
        var other = false;
        for (f.refs) |ref| {
            if (ref.name.rcnm != RCNM_VE or ref.mask == 1 or ref.usag == 3) continue;
            const idx = self.edges.get(ref.name.rcid) orelse continue;
            if (isLowAccuracyQuapos(self.vectors[idx].quapos)) low = true else other = true;
            if (low and other) return true;
        }
        return false;
    }

    /// Puts a chart that goes over the 180th meridian on one run of longitudes, for
    /// example 179.95 to 180.05: its points east of the meridian get 360 degrees more.
    /// Without this each of its lines goes the long way around the world. With `near`,
    /// in degrees, it also moves a chart that lies wholly east of the meridian and at
    /// most `near` from it. A chart that goes on past 145.3 W stays as it is, as its
    /// longitudes have no place in an i32. So does one with a point west of 180 W, which
    /// is damaged.
    pub fn unfold(self: *Cell, near: ?f64) void {
        var run: LonRun = .{};
        for (self.vectors) |v| {
            for (v.points) |p| run.add(p.lon());
            for (v.soundings) |p| run.add(p.lon());
        }
        const beside = run.east[0] > run.east[1] and run.west[0] >= -180 and run.west[0] + 180 <= near orelse -1;
        if ((run.turns() or beside) and (run.west[1] + 360) * E7 <= std.math.maxInt(i32)) {
            for (self.vectors) |v| {
                for (v.points) |*p| p.lon_e7 = turned(p.lon_e7);
                for (v.soundings) |*p| p.lon_e7 = turned(p.lon_e7);
            }
            var nodes = self.nodes.valueIterator();
            while (nodes.next()) |p| p.lon_e7 = turned(p.lon_e7);
        }
        self.measure();
    }

    /// Sets `span` and `span_lat` from the points.
    pub fn measure(self: *Cell) void {
        const b = self.bounds() orelse return;
        self.span = .{ b[0], b[2] };
        self.span_lat = .{ b[1], b[3] };
    }

    fn turned(lon_e7: i32) i32 {
        return if (lon_e7 < 0) @intCast(@as(i64, lon_e7) + 3_600_000_000) else lon_e7;
    }

    /// Bounding box of all vector coordinates (lon/lat). Returns null if empty.
    pub fn bounds(self: Cell) ?[4]f64 {
        var min_lon: f64 = 1e9;
        var min_lat: f64 = 1e9;
        var max_lon: f64 = -1e9;
        var max_lat: f64 = -1e9;
        var any = false;
        for (self.vectors) |v| {
            for (v.points) |p| {
                any = true;
                min_lon = @min(min_lon, p.lon());
                min_lat = @min(min_lat, p.lat());
                max_lon = @max(max_lon, p.lon());
                max_lat = @max(max_lat, p.lat());
            }
            // A SOUNDG node has SG3D and no SG2D, so its coordinates live
            // in `soundings`. Leaving them out put a sounding beyond the SG2D
            // hull outside the baked extent, and made a cell whose only vector
            // records are sounding nodes return null.
            for (v.soundings) |snd| {
                any = true;
                min_lon = @min(min_lon, snd.lon());
                min_lat = @min(min_lat, snd.lat());
                max_lon = @max(max_lon, snd.lon());
                max_lat = @max(max_lat, snd.lat());
            }
        }
        return if (any) .{ min_lon, min_lat, max_lon, max_lat } else null;
    }
};

fn i32le(b: []const u8, o: usize) i32 {
    return std.mem.readInt(i32, b[o..][0..4], .little);
}
fn u32le(b: []const u8, o: usize) u32 {
    return std.mem.readInt(u32, b[o..][0..4], .little);
}
fn u16le(b: []const u8, o: usize) u16 {
    return std.mem.readInt(u16, b[o..][0..2], .little);
}

fn parseDSPM(data: []const u8) DatasetParams {
    var p = DatasetParams{};
    if (data.len < 24 or data[0] != 20) return p;
    // RCNM(1) RCID(4) HDAT(1) VDAT(1) SDAT(1) CSCL(4)@8 DUNI(1) HUNI(1) PUNI(1) COUN(1) COMF(4)@16 SOMF(4)@20
    const cscl_u = u32le(data, 8);
    p.cscl = if (cscl_u <= std.math.maxInt(i32)) @intCast(cscl_u) else 0;
    p.comf = u32le(data, 16);
    p.somf = u32le(data, 20);
    // §7.3.2.1 requires a positive multiplier, so a zero factor falls back to
    // the standard default. Reading these signed made every value above
    // 2^31-1 negative, and this guard then substituted the default for a
    // factor the cell had given.
    if (p.comf == 0) p.comf = 10_000_000;
    if (p.somf == 0) p.somf = 10;
    return p;
}

fn parseSG2D(a: Allocator, data: []const u8, comf: f64) ![]LonLat {
    const n = data.len / 8;
    const pts = try a.alloc(LonLat, n);
    if (comf == E7) {
        // COMF == 1e7 (every NOAA cell): degToE7(x / 1e7) == x exactly — the
        // f64 divide/multiply round-trip error on an i32 is < 2^-20, far below
        // the 0.5 rounding threshold, and the ±2^31 clamp can't engage — so
        // the decode is a straight raw-int copy with the Y/X order swap.
        for (pts, 0..) |*p, i| {
            p.* = .{ .lon_e7 = i32le(data, i * 8 + 4), .lat_e7 = i32le(data, i * 8) };
        }
        return pts;
    }
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const y = i32le(data, i * 8); // YCOO = latitude
        const x = i32le(data, i * 8 + 4); // XCOO = longitude
        pts[i] = LonLat.init(@as(f64, @floatFromInt(x)) / comf, @as(f64, @floatFromInt(y)) / comf);
    }
    return pts;
}

/// Set begin/end connected-node RCIDs from the VRPT pointer list (TOPI 1=begin,
/// 2=end). Re-run after any VRPC edit so the edge's endpoints track the list.
fn deriveEndpoints(v: *VectorRecord) void {
    v.begin_node = 0;
    v.end_node = 0;
    for (v.vptrs) |p| {
        if (p.topi == 1) v.begin_node = p.rcid else if (p.topi == 2) v.end_node = p.rcid;
    }
}

/// VRPT: repeated 9-byte entries NAME(5)+ORNT(1)+USAG(1)+TOPI(1)+MASK(1). Retains
/// the full pointer list (for VRPC indexed modifies) and derives begin/end nodes.
fn parseVRPT(a: Allocator, v: *VectorRecord, data: []const u8) !void {
    // Every other field parser reports its allocation failure. This one
    // returned void, so a failed alloc left vptrs empty, and the MODIFY path
    // reads an empty list as a deliberate replacement and clears the edge's
    // begin and end nodes.
    const list = try a.alloc(VPtr, data.len / 9);
    var cnt: usize = 0;
    var off: usize = 0;
    while (off + 9 <= data.len) : (off += 9) {
        list[cnt] = .{ .rcid = u32le(data, off + 1), .topi = data[off + 7] };
        cnt += 1;
    }
    v.vptrs = list[0..cnt];
    deriveEndpoints(v);
}

/// The S-57 attribute-delete marker: an ATVL consisting solely of the DEL character
/// (0x7F). An update record (RUIN = modify) sets an attribute's value to a lone DEL to
/// DELETE that attribute (S-57 Ed 3.1 §8.4.2.2). DEL never occurs inside a real ATVL, so
/// an all-DEL value means "attribute removed" — equivalent to absent.
fn isDelMarker(v: []const u8) bool {
    if (v.len == 0) return false;
    // S-57 8.4.2.2 a, table 8.1: the delete character is (7/15) at lexical
    // levels 0 and 1, and (0/0)(7/15) at level 2.
    //
    // At level 2 the unit terminator is two bytes as well, and the field scan
    // that produced this value split on the single byte that ends it. A level-2
    // value therefore includes the terminator's other half, a trailing NUL
    // outside any character. Drop it before pairing up.
    var s = v;
    if (s.len % 2 == 1 and s[s.len - 1] == 0x00) s = s[0 .. s.len - 1];
    // 7.2.2.1 orders multi-byte codes least significant byte first while the
    // Annex A examples write the NUL first, so accept the pair either way
    // rather than reading one producer's order as a name.
    if (s.len >= 2 and s.len % 2 == 0) {
        var i: usize = 0;
        var all_l2 = true;
        while (i + 1 < s.len) : (i += 2) {
            const hi = s[i];
            const lo = s[i + 1];
            if (!((hi == 0x00 and lo == 0x7f) or (hi == 0x7f and lo == 0x00))) all_l2 = false;
        }
        if (all_l2) return true;
    }
    for (v) |c| if (c != 0x7f) return false;
    return true;
}

/// S-57 attribute text is ISO 8859-1 (Latin-1) at the standard lexical level — a
/// French chart's "La Crabière Est" carries a lone 0xE8 for 'è'. Everything
/// downstream (tiles, pick report, rendered labels) is UTF-8, so passing those bytes
/// through verbatim yields invalid UTF-8 (the renderer shows the replacement char).
/// Transcode here: a value already valid UTF-8 (ASCII, or a producer that emitted
/// UTF-8) is duped unchanged; otherwise each byte is taken as a Latin-1 codepoint and
/// UTF-8-encoded (0xE8 -> C3 A8). (UCS-2 lexical level 2 is rare in ENC; not handled.)
fn toUtf8(a: Allocator, s: []const u8) ![]const u8 {
    if (std.unicode.utf8ValidateSlice(s)) return a.dupe(u8, s);
    var out = std.ArrayList(u8).empty;
    for (s) |c| {
        if (c < 0x80) {
            try out.append(a, c);
        } else {
            try out.append(a, 0xC0 | (c >> 6));
            try out.append(a, 0x80 | (c & 0x3F));
        }
    }
    return out.items;
}

/// ATTF/NATF: repeated [ATTL(2 LE), ATVL(ASCII, UT-terminated)]. Values are copied
/// into `a` (the source field bytes are not retained) and transcoded to UTF-8.
fn parseATTF(a: Allocator, data: []const u8) ![]Attr {
    return parseAttrs(a, data, false, null);
}

/// parseATTF with the DEL (0x7F) tombstones KEPT — only for an update MODIFY's
/// attribute delta, where a lone-DEL ATVL means "remove this attribute from the
/// base record" and the merge must see it (parseATTF drops it as absent).
fn parseAttrsKeepDel(a: Allocator, data: []const u8) ![]Attr {
    return parseAttrs(a, data, true, null);
}

/// True when an ATTF/NATF field holds two bytes per character.
///
/// S-57 clause 2.4 puts general text at lexical level 0, 1 or 2, and level 2 is
/// UCS-2. At that level the unit terminator is the code unit 0x001F, stored as
/// the bytes `1F 00`, and it starts at an even distance from the start of the
/// value. One byte 1F is half of a letter: U+011F, U+4E1F, U+1F00.
///
/// DSSI states the level in NALL. A producer writing UCS-2 while leaving NALL
/// at 0 has been reported, so the encoding comes from the field's own shape:
/// each value ends at a two-byte terminator, and the last one ends the field.
/// No byte is left after the last one. A single-byte field has no NUL in its
/// text, and its last byte is a terminator, so it does not have this shape:
/// the bytes `1F 00` are in it only as the attribute code 31.
fn isDoubleByteField(data: []const u8) bool {
    // Every complete two-byte field ends in UT 00 or FT 00. Most fields
    // are single byte and need no speculative walk as UCS-2.
    if (data.len < 4 or data.len % 2 != 0 or data[data.len - 1] != 0) return false;
    var off: usize = 0;
    var values: usize = 0;
    while (off < data.len) {
        if (isUcs2FieldEnd(data, off)) break;
        if (off + 2 > data.len) return false;
        off += 2; // ATTL
        const end = ucs2ValueEnd(data, off) orelse return false;
        values += 1;
        off = end + 2;
    }
    return values > 0;
}

/// The offset of the two-byte unit terminator that ends the UCS-2 value at
/// `start`, or null when the value has none.
fn ucs2ValueEnd(data: []const u8, start: usize) ?usize {
    var i = start;
    while (i + 2 <= data.len) : (i += 2) {
        if (data[i] == iso.UT and data[i + 1] == 0x00) return i;
    }
    return null;
}

/// True at the two-byte field terminator `1E 00`. The ISO 8211 layer strips a
/// single-byte terminator only, so these bytes are still in the field. They
/// are the last bytes of it: anywhere else they are the attribute code 30.
fn isUcs2FieldEnd(data: []const u8, off: usize) bool {
    return off + 2 == data.len and data[off] == iso.FT and data[off + 1] == 0x00;
}

/// UCS-2 (lexical level 2) attribute text as UTF-8. An unpaired surrogate or an
/// odd trailing byte reads as U+FFFD rather than failing the cell.
fn ucs2ToUtf8(a: Allocator, s: []const u8) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;
    while (i + 1 < s.len) : (i += 2) {
        const u = @as(u21, s[i]) | (@as(u21, s[i + 1]) << 8);
        const cp: u21 = if (u >= 0xD800 and u <= 0xDFFF) 0xFFFD else u;
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(cp, &buf) catch {
            try out.appendSlice(a, "\u{FFFD}");
            continue;
        };
        try out.appendSlice(a, buf[0..n]);
    }
    return out.items;
}

fn parseAttrs(a: Allocator, data: []const u8, keep_del: bool, has_empty: ?*bool) ![]Attr {
    var list = std.ArrayList(Attr).empty;
    // One attribute per UT terminator, so size the list once up front (absent /
    // DEL-marker values are skipped below, making this an upper bound) instead
    // of growth-reallocating inside the arena.
    try list.ensureTotalCapacity(a, std.mem.count(u8, data, &[_]u8{iso.UT}));
    if (isDoubleByteField(data)) {
        var off2: usize = 0;
        while (off2 + 2 <= data.len) {
            if (isUcs2FieldEnd(data, off2)) break;
            const code = u16le(data, off2);
            off2 += 2;
            const end = ucs2ValueEnd(data, off2) orelse break;
            const val = data[off2..end];
            if (val.len == 0) if (has_empty) |flag| {
                flag.* = true;
            };
            if (val.len > 0 and (keep_del or !isDelMarker(val)))
                try list.append(a, .{ .code = code, .value = try ucs2ToUtf8(a, val) });
            off2 = end + 2; // UT is two bytes at this level
        }
        return list.items;
    }
    // Attribute codes are binary, even when the values are ASCII. Copy
    // the field once and inspect only values while finding their ends.
    // A high byte of a code (e.g. SCAMIN) never forces per-value copies.
    const copy = try a.dupe(u8, data);
    var off: usize = 0;
    while (off + 2 <= copy.len) {
        const code = u16le(copy, off);
        off += 2;
        var high: u8 = 0;
        var end = off;
        while (end < copy.len and copy[end] != iso.UT) : (end += 1) high |= copy[end];
        const val = copy[off..end];
        if (val.len == 0) {
            if (end < copy.len) if (has_empty) |flag| {
                flag.* = true;
            };
        } else if (keep_del or !isDelMarker(val)) {
            try list.append(a, .{ .code = code, .value = if (high < 0x80) val else try toUtf8(a, val) });
        }
        off = end + 1;
    }
    return list.items;
}

/// Merge NATF (Feature Record National Attribute) into an already-parsed ATTF list.
/// NATF carries the national-language attributes (NOBJNM=301, NINFOM=300, NTXTDS=304,
/// …) in the identical repeating ATTL(2)+ATVL+UT layout as ATTF and shares the same
/// attribute code space (S-57 §7.6.4). ATTF is parsed first and wins on any code
/// overlap, so only NATF codes not already present are appended — matching the
/// oracle's map merge (feature.go:125-131). attr() scans in order, so keeping the
/// ATTF entries ahead of the NATF-only ones preserves that precedence.
fn mergeNatf(a: Allocator, attf: []const Attr, natf_data: []const u8) ![]Attr {
    const natf = try parseATTF(a, natf_data);
    var list = std.ArrayList(Attr).empty;
    try list.appendSlice(a, attf);
    outer: for (natf) |n| {
        for (attf) |x| {
            if (x.code == n.code) continue :outer;
        }
        try list.append(a, n);
    }
    return list.items;
}

/// The attribute DELTA an update's MODIFY carries: ATTF + NATF parsed with the
/// DEL (0x7F) tombstones kept, so mergeAttrDelta can see deletions. ATTF wins
/// on a code NATF repeats, like mergeNatf. An empty ATVL is not in the delta:
/// unknownAttrs gives it.
fn parseAttrDelta(a: Allocator, attf: ?[]const u8, natf: ?[]const u8) ![]Attr {
    const at: []Attr = if (attf) |d| try parseAttrsKeepDel(a, d) else &.{};
    const nd = natf orelse return at;
    const nt = try parseAttrsKeepDel(a, nd);
    var list = std.ArrayList(Attr).empty;
    try list.appendSlice(a, at);
    outer: for (nt) |n| {
        for (at) |x| {
            if (x.code == n.code) continue :outer;
        }
        try list.append(a, n);
    }
    return list.items;
}

/// Apply a MODIFY's attribute delta ONTO the base set (S-57 §8.4.2.1: the
/// update carries only the changed attributes; the rest remain). A delta code
/// replaces the base value, a DEL-valued one removes it, and base attributes
/// the delta never names pass through untouched.
fn mergeAttrDelta(a: Allocator, base: []const Attr, delta: []const Attr) ![]Attr {
    var list = std.ArrayList(Attr).empty;
    try list.ensureTotalCapacity(a, base.len + delta.len);
    outer: for (base) |b| {
        for (delta) |d| {
            if (d.code == b.code) continue :outer; // superseded: re-added or deleted below
        }
        list.appendAssumeCapacity(b);
    }
    for (delta) |d| {
        if (!isDelMarker(d.value))
            list.appendAssumeCapacity(d);
    }
    return list.items;
}

/// The codes of the attributes that `fields` (ATTF and NATF) name with no value,
/// without those of `attrs`: a code can repeat with a value.
fn unknownAttrs(a: Allocator, fields: [2]?[]const u8, attrs: []const Attr) ![]const u16 {
    var list = std.ArrayList(u16).empty;
    for (fields) |field| {
        const data = field orelse continue;
        const two = isDoubleByteField(data);
        var off: usize = 0;
        while (off + 2 <= data.len) {
            if (two and isUcs2FieldEnd(data, off)) break;
            const code = u16le(data, off);
            off += 2;
            const end = (if (two) ucs2ValueEnd(data, off) else std.mem.indexOfScalarPos(u8, data, off, iso.UT)) orelse break;
            if (end == off and !hasCode(attrs, code) and std.mem.indexOfScalar(u16, list.items, code) == null)
                try list.append(a, code);
            off = end + @as(usize, if (two) 2 else 1);
        }
    }
    return list.items;
}

fn hasCode(attrs: []const Attr, code: u16) bool {
    for (attrs) |at| if (at.code == code) return true;
    return false;
}

/// Apply the attributes of a MODIFY to a feature (S-57 8.4.2.2 a). An attribute
/// with no value in the update replaces the old value too: it is not known from
/// there on.
fn applyAttrs(a: Allocator, ex: *Feature, attf: ?[]const u8, natf: ?[]const u8) !void {
    const delta = try parseAttrDelta(a, attf, natf);
    const unknown = try unknownAttrs(a, .{ attf, natf }, delta);
    if (delta.len == 0 and unknown.len == 0) return;
    var kept = std.ArrayList(u16).empty;
    for (ex.unknown) |code| {
        if (!hasCode(delta, code) and std.mem.indexOfScalar(u16, unknown, code) == null) try kept.append(a, code);
    }
    try kept.appendSlice(a, unknown);
    var base = std.ArrayList(Attr).empty;
    for (ex.attrs) |at| {
        if (std.mem.indexOfScalar(u16, unknown, at.code) == null) try base.append(a, at);
    }
    ex.attrs = try mergeAttrDelta(a, base.items, delta);
    ex.unknown = kept.items;
}

/// ATTV holds the spatial-level attributes. Quality of position lives on the
/// edge/node records rather than on the feature. ATTV shares the ATTL(2)+ATVL
/// layout of a feature's ATTF, so reuse the ATTF parse and pull out QUAPOS.
///
/// Null means the ATTV has no QUAPOS. POSACC and QUAPOS are both spatial, so
/// an ATTV may hold POSACC alone, and under S-57 8.4.3.2 a an attribute the
/// update omits is left as it was. A missing QUAPOS is therefore unknown here,
/// and 0 is a value the caller writes. The DEL tombstone is different: it
/// removes the attribute, and an absent QUAPOS reads as 0.
fn quaposFromAttv(a: Allocator, data: []const u8) ?i32 {
    const attrs = parseAttrsKeepDel(a, data) catch return null;
    for (attrs) |at| {
        if (at.code == ATTR_QUAPOS) {
            if (isDelMarker(at.value)) return 0;
            return std.fmt.parseInt(i32, std.mem.trim(u8, at.value, " "), 10) catch 0;
        }
    }
    return null;
}

/// FSPT: repeated 8-byte entries NAME(5)+ORNT(1)+USAG(1)+MASK(1).
fn parseFSPT(a: Allocator, data: []const u8) ![]SpatialRef {
    const n = data.len / 8;
    const refs = try a.alloc(SpatialRef, n);
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const o = i * 8;
        refs[i] = .{ .name = .{ .rcnm = data[o], .rcid = u32le(data, o + 1) }, .ornt = data[o + 5], .usag = data[o + 6], .mask = data[o + 7] };
    }
    return refs;
}

/// FFPT (feature-to-feature pointer): repeated entries of LNAM(8 = the referenced
/// feature's AGEN+FIDN+FIDS) + RIND(1) + COMT(ASCII, UT-terminated). The fixed 9-byte
/// binary prefix is followed by the variable comment, exactly like parseATTF's UT scan
/// but with a binary head. LNAM packs through foidKey (identical to FOID) so it resolves
/// against Cell.featureIndexByFoid. Values are copied into `a`.
fn parseFFPT(a: Allocator, data: []const u8) ![]FeatureRef {
    var list = std.ArrayList(FeatureRef).empty;
    var off: usize = 0;
    while (off + 9 <= data.len) {
        const lnam = foidKey(data[off .. off + 8]);
        const rind = data[off + 8];
        off += 9;
        var end = off;
        while (end < data.len and data[end] != iso.UT) end += 1;
        try list.append(a, .{ .lnam = lnam, .rind = rind, .comt = try a.dupe(u8, data[off..end]) });
        off = end + 1; // skip UT
    }
    return list.items;
}

fn parseSG3D(a: Allocator, data: []const u8, comf: f64, somf: f64) ![]Sounding {
    const n = data.len / 12;
    const out = try a.alloc(Sounding, n);
    if (comf == E7) {
        // See parseSG2D: COMF == 1e7 makes the lon/lat round-trip an identity.
        // The depth stays the same f64 division as the general path.
        for (out, 0..) |*s, i| {
            s.* = .{
                .lon_e7 = i32le(data, i * 12 + 4),
                .lat_e7 = i32le(data, i * 12),
                .depth = @as(f64, @floatFromInt(i32le(data, i * 12 + 8))) / somf,
            };
        }
        return out;
    }
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const y = i32le(data, i * 12);
        const x = i32le(data, i * 12 + 4);
        const z = i32le(data, i * 12 + 8);
        out[i] = Sounding.init(
            @as(f64, @floatFromInt(x)) / comf,
            @as(f64, @floatFromInt(y)) / comf,
            @as(f64, @floatFromInt(z)) / somf,
        );
    }
    return out;
}

/// Parse an S-57 cell from raw bytes (does the ISO 8211 decode internally).
/// Parse a single S-57 base cell (no updates).
pub fn parseCell(gpa: Allocator, bytes: []const u8) !Cell {
    return parseCellWithUpdates(gpa, bytes, &.{});
}

/// Cheaply read a cell's compilation scale (CSCL, 1:N) without assembling any
/// geometry — just the ISO-8211 records and the DSPM field. Used to band cells for
/// the streaming baker so it can group them before the expensive full parse +
/// portrayal. Returns null if the scale is absent/unparseable.
pub fn peekScale(_: Allocator, bytes: []const u8) ?i32 {
    // Allocation-free: walk records in place and read just DSPM. No arena, no
    // per-field model -- the ENC_ROOT index scans thousands of cells for scale.
    var it = iso.iterate(bytes);
    while (it.next()) |rec| {
        if (rec.leader.leader_id != 'D') continue; // skip the DDR (schema) record
        if (rec.field("DSPM")) |dspm| {
            const p = parseDSPM(dspm);
            if (p.cscl != 0) return p.cscl;
        }
    }
    return null;
}

pub const CellMeta = struct { cscl: i32 = 0, bounds: ?[4]f64 = null };

/// Cheaply read a cell's compilation scale + coordinate bounding box
/// ([west, south, east, north], see LonRun) WITHOUT assembling topology — just the ISO-8211
/// records, DSPM, and the raw SG2D coordinates. For the lazy ENC_ROOT index
/// (band + bbox per cell), so the source can decide which cells a tile needs
/// before paying for a full parse + portrayal. Returns null if unparseable.
pub fn peekMeta(_: Allocator, bytes: []const u8) ?CellMeta {
    // Allocation-free twin of the eager path: two lazy passes (DSPM, then SG2D
    // bounds) straight over the bytes -- no arena, no per-field model.
    var m = CellMeta{};
    var comf: f64 = 10_000_000;
    var it = iso.iterate(bytes);
    while (it.next()) |rec| {
        if (rec.leader.leader_id != 'D') continue;
        if (rec.field("DSPM")) |dspm| {
            const p = parseDSPM(dspm);
            m.cscl = p.cscl;
            comf = @floatFromInt(p.comf);
            break;
        }
    }
    var run: LonRun = .{};
    var s: f64 = 1e18;
    var n: f64 = -1e18;
    var have = false;
    var it2 = iso.iterate(bytes);
    while (it2.next()) |rec| {
        if (rec.leader.leader_id != 'D') continue;
        if (rec.field("SG2D")) |sg| {
            const cnt = sg.len / 8;
            var i: usize = 0;
            while (i < cnt) : (i += 1) {
                const lat = @as(f64, @floatFromInt(i32le(sg, i * 8))) / comf;
                const lon = @as(f64, @floatFromInt(i32le(sg, i * 8 + 4))) / comf;
                run.add(lon);
                s = @min(s, lat);
                n = @max(n, lat);
                have = true;
            }
        }
        // A SOUNDG node has SG3D (5.1.4.1: Y, X, depth triplets) and no
        // SG2D, so a cell indexed on SG2D alone reported an extent that left
        // its soundings out.
        if (rec.field("SG3D")) |sg| {
            const cnt = sg.len / 12;
            var i: usize = 0;
            while (i < cnt) : (i += 1) {
                const lat = @as(f64, @floatFromInt(i32le(sg, i * 12))) / comf;
                const lon = @as(f64, @floatFromInt(i32le(sg, i * 12 + 4))) / comf;
                run.add(lon);
                s = @min(s, lat);
                n = @max(n, lat);
                have = true;
            }
        }
    }
    if (have) {
        const lon = run.ends().?;
        m.bounds = .{ lon[0], s, lon[1], n };
    }
    return m;
}

/// DSID dataset-identification strings + producing agency, as recorded in a
/// cell (or update) file. Layout per S-57 §7.3.1.1: RCNM(1) RCID(4) EXPP(1)
/// INTU(1), then UT-terminated DSNM/EDTN/UPDN, fixed UADT(8) ISDT(8) STED(4),
/// PRSP(1), UT-terminated PSDN/PRED, PROF(1), AGEN(2 LE), COMT.
pub const Dsid = struct {
    dsnm: []const u8 = "",
    edtn: []const u8 = "",
    updn: []const u8 = "",
    isdt: []const u8 = "",
    agen: u16 = 0,
    /// PROF, the application profile: 1 a base chart (EN), 2 an update (ER),
    /// 0 when the record ends before it.
    prof: u8 = 0,
};

fn parseDSID(a: Allocator, data: []const u8) ?Dsid {
    if (data.len < 7) return null;
    var d = Dsid{};
    var off: usize = 7; // RCNM+RCID+EXPP+INTU
    const ascii = struct {
        fn next(buf: []const u8, o: *usize) []const u8 {
            // The fixed-width skips below move `off` past the end on a
            // truncated DSID. Clamp before slicing. A short field reads as
            // empty and the caller keeps what it parsed.
            if (o.* >= buf.len) {
                o.* = buf.len;
                return buf[buf.len..];
            }
            const start = o.*;
            while (o.* < buf.len and buf[o.*] != 0x1f) o.* += 1;
            const s = buf[start..o.*];
            if (o.* < buf.len) o.* += 1; // skip UT
            return s;
        }
    }.next;
    d.dsnm = a.dupe(u8, ascii(data, &off)) catch return null;
    d.edtn = a.dupe(u8, ascii(data, &off)) catch return null;
    d.updn = a.dupe(u8, ascii(data, &off)) catch return null;
    off += 8; // UADT A(8), fixed
    if (off + 8 <= data.len) {
        d.isdt = a.dupe(u8, std.mem.trimEnd(u8, data[off .. off + 8], "\x00 ")) catch return null;
        off += 8;
    }
    off += 4; // STED R(4), fixed
    off += 1; // PRSP
    _ = ascii(data, &off); // PSDN
    _ = ascii(data, &off); // PRED
    if (off < data.len) d.prof = data[off];
    off += 1; // PROF
    if (off + 2 <= data.len) d.agen = u16le(data, off);
    return d;
}

/// A cell's identity + coverage, cheaply peeked (no topology): DSID after the
/// update chain, DSPM scale, and the geometry bounding box. The edition comes
/// from the base. The update number and the issue date come from the last
/// update that gives them. An update does not change the edition. Strings are allocator-owned. Null if
/// unparseable.
pub const CellInfo = struct {
    name: []const u8 = "", // DSNM stem (extension trimmed)
    edition: []const u8 = "",
    update: []const u8 = "",
    issue_date: []const u8 = "",
    agency: u16 = 0,
    scale: i32 = 0,
    bounds: ?[4]f64 = null,
};

pub fn peekCellInfo(a: Allocator, base: []const u8, updates: []const []const u8) ?CellInfo {
    const m = peekMeta(a, base) orelse return null;
    var info = CellInfo{ .scale = m.cscl, .bounds = m.bounds };
    {
        // Lazy: locate DSID without a full parse. parseDSID still owns its
        // strings (a), but no per-record model is built.
        var it = iso.iterate(base);
        while (it.next()) |rec| {
            if (rec.leader.leader_id != 'D') continue;
            if (rec.field("DSID")) |raw| {
                if (parseDSID(a, raw)) |d| {
                    const ext = std.fs.path.extension(d.dsnm);
                    info.name = d.dsnm[0 .. d.dsnm.len - ext.len];
                    info.edition = d.edtn;
                    info.update = d.updn;
                    info.issue_date = d.isdt;
                    info.agency = d.agen;
                }
                break;
            }
        }
    }
    for (updates) |ub| {
        var it = iso.iterate(ub);
        while (it.next()) |rec| {
            if (rec.leader.leader_id != 'D') continue;
            if (rec.field("DSID")) |raw| {
                if (parseDSID(a, raw)) |d| {
                    if (d.updn.len > 0) info.update = d.updn;
                    if (d.isdt.len > 0) info.issue_date = d.isdt;
                }
                break;
            }
        }
    }
    return info;
}

/// One CATD (catalogue-directory) record from an exchange-set catalogue.
pub const CatalogEntry = struct {
    stem: []const u8, // cell name without extension (e.g. "US5MD1MC"); allocator-owned
    path: []const u8, // ENC_ROOT-relative path, '/'-normalised; allocator-owned
    long_name: []const u8, // LFIL — the human chart title ("" when absent); allocator-owned
    impl: []const u8, // "BIN" (a cell) / "ASC" / "TXT" ("" when absent); allocator-owned
    bbox: ?[4]f64, // [west, south, east, north]; null for non-cell / no coverage
    is_cell: bool, // BIN .000 base cell
    /// The CRC the catalogue gives for the file (S-57 Part 3 3.4, the CATD
    /// CRCS subfield), as the hex string the field holds. "" when the producer
    /// gave none, which the spec permits.
    crcs: []const u8,
};

/// The CRC32 in a CATD CRCS subfield, or null when it has none or the
/// text is not eight hex digits. S-57 Part 3 7.4.1 table 7.11 types CRCS as
/// `A( )` holding hex, and every producer seen writes it big-endian-first.
pub fn catalogCrc(crcs: []const u8) ?u32 {
    const t = std.mem.trim(u8, crcs, " ");
    if (t.len != 8) return null;
    return std.fmt.parseInt(u32, t, 16) catch null;
}

/// ASCII whitespace set matching Go's strings.TrimSpace over byte data: space,
/// tab, LF, VT, FF, CR. The oracle TrimSpace-es every attribute value before
/// strconv.ParseFloat (pkg/s57 parseFloat + the portrayal/bake float parses), so
/// the engine trims the same set wherever it parses a float from an S-57 string,
/// so a tab- or newline-padded numeric parses.
const FLOAT_WS = " \t\n\x0b\x0c\r";

fn parseFloatOpt(s_in: []const u8) ?f64 {
    const s = std.mem.trim(u8, s_in, FLOAT_WS);
    if (s.len == 0) return null;
    return finite(std.fmt.parseFloat(f64, s) catch null);
}

// Decode one CATD field (S-57 App. B.1). ASCII, unit-terminator (0x1f) delimited:
//   [0] RCNM(2 "CD") + RCID(digits) + FILE   [1] LFIL  [2] VOLM
//   [3] IMPL(3 BIN/ASC/TXT) + SLAT  [4] WLON  [5] NLAT  [6] ELON  [7] CRCS  [8] COMT
/// True when a CATALOG.031 FILE name is usable as a path relative to the
/// exchange-set root. The catalogue is part of the chart data, so the name is
/// third party input, and `chart.addPathCell` opens whatever it holds. Call
/// after folding backslashes, so only '/' separates.
///
/// `zipsrc.isSafeEntryName` applies the same rule to archive entry names. The
/// two are separate because s57 sits below the archive reader.
fn safeCatalogPath(name: []const u8) bool {
    if (name.len == 0) return false;
    if (name[0] == '/') return false;
    if (name.len >= 2 and name[1] == ':') return false; // "C:..."
    // NUL and the other control characters name no file of an exchange set.
    for (name) |c| if (c < 0x20 or c == 0x7f) return false;
    var it = std.mem.splitScalar(u8, name, '/');
    while (it.next()) |seg| if (std.mem.eql(u8, seg, "..")) return false;
    return true;
}

fn decodeCATD(a: Allocator, raw_in: []const u8) ?CatalogEntry {
    var end = raw_in.len;
    while (end > 0 and raw_in[end - 1] == 0x1e) end -= 1; // drop trailing field terminator(s)
    const raw = raw_in[0..end];
    var parts: [9][]const u8 = @splat("");
    var np: usize = 0;
    var it = std.mem.splitScalar(u8, raw, 0x1f);
    while (it.next()) |p| : (np += 1) {
        if (np >= parts.len) break;
        parts[np] = p;
    }
    if (np < 4) return null;
    const head = parts[0];
    if (head.len < 2) return null;
    var i: usize = 2; // drop RCNM ("CD")
    while (i < head.len and head[i] >= '0' and head[i] <= '9') : (i += 1) {} // RCID digits
    if (i >= head.len) return null;
    const norm = a.dupe(u8, head[i..]) catch return null; // FILE
    for (norm) |*c| {
        if (c.* == '\\') c.* = '/';
    }
    if (!safeCatalogPath(norm)) return null;
    const base = std.fs.path.basename(norm);
    const ext = std.fs.path.extension(base);
    const stem = a.dupe(u8, base[0 .. base.len - ext.len]) catch return null;

    var bbox: ?[4]f64 = null;
    var is_cell = false;
    var impl: []const u8 = "";
    if (parts[3].len >= 3) {
        impl = a.dupe(u8, parts[3][0..3]) catch return null;
        is_cell = std.mem.eql(u8, impl, "BIN") and std.mem.endsWith(u8, base, ".000");
        if (parseFloatOpt(parts[3][3..])) |s|
            if (parseFloatOpt(parts[4])) |w|
                if (parseFloatOpt(parts[5])) |n|
                    if (parseFloatOpt(parts[6])) |e2| {
                        bbox = .{ w, s, e2, n };
                    };
    }
    const long_name = a.dupe(u8, parts[1]) catch return null;
    const crcs = a.dupe(u8, parts[7]) catch return null;
    return .{ .stem = stem, .path = norm, .long_name = long_name, .impl = impl, .bbox = bbox, .is_cell = is_cell, .crcs = crcs };
}

/// Parse an S-57 exchange-set catalogue (CATALOG.031): one CATD record per file,
/// giving its path and — for base cells — coverage bbox. Lets a baker learn the
/// whole set's inventory + per-cell extents from this ONE file instead of parsing
/// every cell. Entries + their strings are allocated in `a`; null if unparseable.
pub fn parseCatalog(a: Allocator, bytes: []const u8) ?[]CatalogEntry {
    // Lazy: a catalogue has one CATD data record per cell -- read them straight
    // out of the bytes instead of building the whole file's field model. Only
    // the kept entries' strings are allocated (in `a`), by decodeCATD. The
    // strict walk rejects the same files as a full parse: bytes that are not
    // ISO 8211, a first record that is not the DDR, or a malformed record.
    var out = std.ArrayList(CatalogEntry).empty;
    var it = iso.iterateStrict(bytes);
    const ddr = (it.next() catch return null) orelse return null;
    if (ddr.leader.leader_id != 'L') return null;
    while (it.next() catch return null) |rec| {
        if (rec.leader.leader_id != 'D') continue;
        const raw = rec.field("CATD") orelse continue;
        if (decodeCATD(a, raw)) |e| out.append(a, e) catch {};
    }
    return out.toOwnedSlice(a) catch null;
}

/// The update control field (SGCC, VRPC, FSPC, or FFPC) of an update record,
/// or null when the record has none. A field shorter than its 5 bytes of
/// instruction, index, and count is treated as absent.
fn updateControl(field: ?[]const u8) ?[]const u8 {
    const f = field orelse return null;
    return if (f.len >= 5) f else null;
}

const vkey = struct {
    fn of(rcnm: u8, rcid: u32) u64 {
        return (@as(u64, rcnm) << 32) | rcid;
    }
};

// FOID composite key (AGEN, FIDN, FIDS) — the stable feature identity across
// updates (RCID alone is not unique; S-57 §7.6.2). FOID = AGEN(2) FIDN(4) FIDS(2).
fn foidKey(fo: []const u8) u64 {
    if (fo.len < 8) return 0;
    return (@as(u64, u16le(fo, 0)) << 48) | (@as(u64, u32le(fo, 2)) << 16) | u16le(fo, 6);
}

// Apply an S-57 update-control field (SGCC for coordinates §8.4.3.2, FSPC for
// feature-spatial pointers §8.4.2.2 — identical structure) to `existing`. The
// control is repeating 5-byte entries: UI(1) (1=insert,2=delete,3=modify),
// IX(2, 1-based), NC(2, count). Insert/modify consume items from `upd` in order;
// delete consumes none. Applied in sequence so a small edit touches only its
// indexed entries and keeps the rest of the base list intact. Allocates in `a`.
fn applyControl(a: Allocator, comptime T: type, existing: []const T, upd: []const T, ctrl: []const u8) ![]T {
    var out = std.ArrayList(T).empty;
    try out.appendSlice(a, existing);
    var ui: usize = 0;
    var off: usize = 0;
    while (off + 5 <= ctrl.len) : (off += 5) {
        const instr = ctrl[off];
        const raw = u16le(ctrl, off + 1);
        var idx: usize = if (raw == 0) 0 else raw - 1;
        const nc: usize = u16le(ctrl, off + 3);
        switch (instr) {
            1 => { // insert nc items before idx
                const end = @min(ui + nc, upd.len);
                const ins = upd[ui..end];
                ui = end;
                if (idx > out.items.len) idx = out.items.len;
                try out.insertSlice(a, idx, ins);
            },
            2 => { // delete nc items starting at idx
                const endd = @min(idx + nc, out.items.len);
                if (idx < out.items.len and idx < endd) try out.replaceRange(a, idx, endd - idx, &.{});
            },
            3 => { // modify nc items starting at idx (replace with new ones)
                const end = @min(ui + nc, upd.len);
                const repl = upd[ui..end];
                ui = end;
                var k: usize = 0;
                while (k < repl.len and idx + k < out.items.len) : (k += 1) out.items[idx + k] = repl[k];
            },
            else => {},
        }
    }
    return out.items;
}

/// An S-57 field tag as one little-endian u32 word (tags are always 4 chars,
/// §7.4), so the merge's per-record tag dispatch is one integer compare per
/// directory entry instead of a byte-wise name match.
inline fn tagWord(tag: *const [4]u8) u32 {
    return std.mem.readInt(u32, tag, .little);
}

/// The fields the record-level merge reads from one data record, collected in
/// a single directory walk (null = tag absent, last match wins — the same
/// semantics as calling RecordView.field per tag, without re-walking the
/// directory for each of the up-to-9 tags a record is asked for).
const MergeFields = struct {
    vrid: ?[]const u8 = null,
    frid: ?[]const u8 = null,
    sg2d: ?[]const u8 = null,
    sg3d: ?[]const u8 = null,
    vrpt: ?[]const u8 = null,
    attv: ?[]const u8 = null,
    sgcc: ?[]const u8 = null,
    vrpc: ?[]const u8 = null,
    foid: ?[]const u8 = null,
    fspt: ?[]const u8 = null,
    ffpt: ?[]const u8 = null,
    attf: ?[]const u8 = null,
    natf: ?[]const u8 = null,
    fspc: ?[]const u8 = null,
    ffpc: ?[]const u8 = null,

    fn collect(self: *MergeFields, fld: iso.Field) void {
        if (fld.tag.len != 4) return; // a non-4 tag size can't match an S-57 tag
        switch (tagWord(fld.tag[0..4])) {
            tagWord("VRID") => self.vrid = fld.data,
            tagWord("FRID") => self.frid = fld.data,
            tagWord("SG2D") => self.sg2d = fld.data,
            tagWord("SG3D") => self.sg3d = fld.data,
            tagWord("VRPT") => self.vrpt = fld.data,
            tagWord("ATTV") => self.attv = fld.data,
            tagWord("SGCC") => self.sgcc = fld.data,
            tagWord("VRPC") => self.vrpc = fld.data,
            tagWord("FOID") => self.foid = fld.data,
            tagWord("FSPT") => self.fspt = fld.data,
            tagWord("FFPT") => self.ffpt = fld.data,
            tagWord("ATTF") => self.attf = fld.data,
            tagWord("NATF") => self.natf = fld.data,
            tagWord("FSPC") => self.fspc = fld.data,
            tagWord("FFPC") => self.ffpc = fld.data,
            else => {},
        }
    }
};

/// Keep the final element layout throughout the merge. Deletion removes
/// the key from the live index straight away, but only the row number is
/// recorded. No slot changes before the last update. Most charts need
/// no compaction at all, and no chart needs two copies of every record.
fn Records(comptime T: type) type {
    return struct {
        rows: std.ArrayList(T) = .empty,
        deleted: std.ArrayList(usize) = .empty,

        /// After the last merge only. Indices no longer apply.
        fn finish(self: *@This()) []T {
            if (self.deleted.items.len != 0) {
                std.mem.sortUnstable(usize, self.deleted.items, {}, std.sort.asc(usize));
                self.rows.orderedRemoveMany(self.deleted.items);
                self.deleted.clearRetainingCapacity();
            }
            return self.rows.items;
        }
    };
}

/// All edits replace record fields and slices, never the backing data. Save
/// just the records an update names. Undoing them in reverse also restores
/// last-wins indices when a key was deleted and inserted again in one file.
/// The lists and indices keep their capacity, so rollback cannot allocate.
fn Undo(comptime T: type) type {
    return struct {
        const Self = @This();
        const Change = struct { key: u64, slot: usize, before: ?T };
        records: *Records(T),
        index: *std.AutoHashMap(u64, usize),
        len: usize,
        deleted_len: usize,
        log: std.ArrayList(Change) = .empty,

        fn init(records: *Records(T), index: *std.AutoHashMap(u64, usize)) Self {
            return .{ .records = records, .index = index, .len = records.rows.items.len, .deleted_len = records.deleted.items.len };
        }
        fn deinit(self: *Self) void {
            self.log.deinit(self.index.allocator);
        }
        fn save(self: *Self, key: u64) !void {
            const i = self.index.get(key);
            try self.log.append(self.index.allocator, .{
                .key = key,
                .slot = i orelse self.records.rows.items.len,
                .before = if (i) |slot| self.records.rows.items[slot] else null,
            });
        }
        fn rollback(self: *Self) void {
            while (self.log.pop()) |change| {
                if (change.before) |old| {
                    self.records.rows.items[change.slot] = old;
                    self.index.putAssumeCapacity(change.key, change.slot);
                } else {
                    _ = self.index.remove(change.key);
                }
            }
            self.records.rows.shrinkRetainingCapacity(self.len);
            self.records.deleted.shrinkRetainingCapacity(self.deleted_len);
        }
    };
}

// Merge one ISO 8211 file (base or update) into the record lists. Each
// (RCNM, RCID) points to its latest slot. Insertion order is preserved,
// with a tombstone at a deleted slot.
fn mergeFile(
    a: Allocator,
    feats: *Records(Feature),
    fidx: *std.AutoHashMap(u64, usize),
    vecs: *Records(VectorRecord),
    vidx: *std.AutoHashMap(u64, usize),
    bytes: []const u8,
    comf: f64,
    somf: f64,
    is_update: bool,
    /// Spatial records that an update deleted below an object that stays (`keepInUse`).
    kept: *std.AutoHashMap(u64, void),
) !void {
    var fu = Undo(Feature).init(feats, fidx);
    var vu = Undo(VectorRecord).init(vecs, vidx);
    defer fu.deinit();
    defer vu.deinit();
    errdefer if (is_update) {
        fu.rollback();
        vu.rollback();
    };
    // Lazy strict walk: same records and same accept/reject behaviour as the
    // eager `iso.parse` (a malformed record still fails the whole file, which
    // drops the cell), but no arena and no per-record field model — fields are
    // resolved on demand out of `bytes`; kept data is copied into arena `a`.
    var it = iso.iterateStrict(bytes);
    const ddr = (try it.next()) orelse return error.NotADDR;
    if (ddr.leader.leader_id != 'L') return error.NotADDR;

    // The spatial records that this file deletes, with their slots.
    var gone = std.AutoHashMap(u64, usize).init(vidx.allocator);
    defer gone.deinit();
    // The records to which this file gives a place, when a kept one is there.
    var placed = std.AutoHashMap(u64, void).init(vidx.allocator);
    defer placed.deinit();

    var fbuf: iso.FieldBuf = .{};
    while (try it.nextFields(&fbuf)) |rec| {
        var flds: MergeFields = .{};
        if (fbuf.truncated) {
            // More fields than the buffer holds (never on real S-57 data):
            // the per-record re-walk keeps exact last-match-wins semantics.
            var fit = rec.fields();
            while (fit.next()) |fld| flds.collect(fld);
        } else {
            for (fbuf.entries[0..fbuf.len]) |fld| flds.collect(fld);
        }
        if (flds.vrid) |vrid| {
            if (vrid.len < 8) continue;
            const rcnm = vrid[0];
            const rcid = u32le(vrid, 1);
            const ruin: u8 = if (is_update) vrid[7] else 1;
            const key = vkey.of(rcnm, rcid);
            if (is_update) try vu.save(key);
            if (kept.count() > 0 and (ruin == 1 or flds.vrpt != null)) try placed.put(key, {});

            if (ruin == 2) { // delete
                // Drop the index entry too (not just tombstone the slot): the oracle
                // removes the record from its map, so a later re-INSERT of the same key
                // appends a fresh record at the end (rather than reviving this slot in
                // place) and a MODIFY-after-delete finds nothing.
                if (vidx.fetchRemove(key)) |kv| {
                    try vecs.deleted.append(a, kv.value);
                    if (is_update) try gone.put(key, kv.value);
                }
                continue;
            }
            var v = VectorRecord{ .rcnm = rcnm, .rcid = rcid, .points = &.{}, .soundings = &.{} };
            if (flds.sg2d) |sg| v.points = try parseSG2D(a, sg, comf);
            if (flds.sg3d) |sg| v.soundings = try parseSG3D(a, sg, comf, somf);
            if (flds.vrpt) |vp| try parseVRPT(a, &v, vp);
            const attv_quapos: ?i32 = if (flds.attv) |av| quaposFromAttv(a, av) else null;
            if (attv_quapos) |q| v.quapos = q;

            if (ruin == 3) { // modify in place
                // The oracle errors on a MODIFY whose target is absent (updates.go:291),
                // which drops the whole cell via the baker's parse-error skip. Match it.
                const i = vidx.get(key) orelse return error.ModifyMissingSpatial;
                const ex = &vecs.rows.items[i];
                // SGCC (coordinate control) edits whichever coordinate list this
                // record carries. The oracle keeps both 2D and 3D in one
                // `Coordinates` slice, so SGCC applies to either; here they're split
                // into `points` (SG2D edges/nodes) and `soundings` (SG3D sounding
                // nodes), so route the control to the SG3D list for a sounding record
                // and the SG2D list otherwise (a coordinate DELETE ships SGCC with no
                // SG2D/SG3D, so fall back to whichever existing list is populated). A
                // bare SG2D/SG3D with no SGCC is a full replacement.
                if (updateControl(flds.sgcc)) |sgcc| {
                    if (flds.sg3d != null or (flds.sg2d == null and ex.soundings.len > 0)) {
                        ex.soundings = try applyControl(a, Sounding, ex.soundings, v.soundings, sgcc);
                    } else {
                        ex.points = try applyControl(a, LonLat, ex.points, v.points, sgcc);
                    }
                } else if (flds.sg2d != null) {
                    ex.points = v.points;
                } else if (flds.sg3d != null) {
                    ex.soundings = v.soundings;
                }
                // VRPC = indexed insert/delete/modify of the VRPT list (§8.4.3.2):
                // a single-endpoint modify ships VRPC{modify,idx,count=1} + ONE
                // VRPT, so editing the list (not replacing it) preserves the other
                // endpoint. A bare VRPT with no VRPC is a full replace.
                if (updateControl(flds.vrpc)) |vrpc| {
                    ex.vptrs = try applyControl(a, VPtr, ex.vptrs, v.vptrs, vrpc);
                    deriveEndpoints(ex);
                } else if (flds.vrpt != null) {
                    ex.vptrs = v.vptrs;
                    deriveEndpoints(ex);
                }
                // S-57 8.4.3.2 a: an ATTV in an update record inserts the
                // attribute when the target lacks it and replaces the value
                // when the target has it. QUAPOS drives the S-52 low
                // accuracy line style, so an update downgrading a survey
                // has to reach the target record. An ATTV holding only
                // some other spatial attribute leaves QUAPOS as it was.
                if (attv_quapos) |q| ex.quapos = q;
                continue;
            }
            // insert (1) — upsert. RUIN values other than insert/delete/modify are
            // invalid; the oracle errors (updates.go:351), dropping the cell.
            if (is_update and ruin != 1) return error.UnknownRUIN;
            const gop = try vidx.getOrPut(key);
            if (gop.found_existing) {
                vecs.rows.items[gop.value_ptr.*] = v;
            } else {
                try vecs.rows.append(a, v);
                gop.value_ptr.* = vecs.rows.items.len - 1;
            }
        } else if (flds.frid) |frid| {
            if (frid.len < 12) continue;
            // RCNM(1) RCID(4) PRIM(1)@5 GRUP(1)@6 OBJL(2)@7 RVER(2)@9 RUIN(1)@11
            // FRID byte[0] (RCNM) must be 100 for a feature record (§7.6.1). The oracle
            // skips a non-100 record in the base (parseFeatureRecord -> nil) and errors
            // on one in an update (applyFeatureUpdate -> "failed to parse feature record").
            if (frid[0] != 100) {
                if (is_update) return error.BadFeatureRecord;
                continue;
            }
            const ruin: u8 = if (is_update) frid[11] else 1;
            var f = Feature{ .rcnm = frid[0], .rcid = u32le(frid, 1), .prim = frid[5], .objl = u16le(frid, 7) };
            // Merge key: (RCNM,RCID), exactly like vector records. S-57 §8.4.2
            // updates address feature RECORDS by RCID — NOAA feature DELETEs ship a
            // bare FRID with RUIN=2 and NO FOID (US4MA1GF.001 drops 4 BOYSPP +
            // 4 LIGHTS that way). A FOID-first key misses such a delete: the aid
            // survives, and once the update's spatial half lands its FSPT
            // dangles → a stale symbol at a corrupted position. FOID stays
            // on the record as the OBJECT identity (LNAM/FFPT resolve post-flatten)
            // but never keys the update index.
            const key = vkey.of(f.rcnm, f.rcid);
            if (is_update) try fu.save(key);
            if (kept.count() > 0 and (ruin == 1 or flds.fspt != null)) try placed.put(key, {});
            if (flds.foid) |fo| f.foid = foidKey(fo);

            if (ruin == 2) {
                // See the spatial-delete note: drop the index entry so re-INSERT
                // appends and MODIFY-after-delete is treated as missing.
                if (fidx.fetchRemove(key)) |kv| try feats.deleted.append(a, kv.value);
                continue;
            }
            if (flds.fspt) |fp| f.refs = try parseFSPT(a, fp);
            if (flds.ffpt) |ff| f.frefs = try parseFFPT(a, ff);
            if (ruin == 3) {
                // MODIFY of an absent feature errors (updates.go:202) -> cell dropped.
                const i = fidx.get(key) orelse return error.ModifyMissingFeature;
                const ex = &feats.rows.items[i];
                if (updateControl(flds.fspc)) |fspc| {
                    ex.refs = try applyControl(a, SpatialRef, ex.refs, f.refs, fspc);
                } else if (flds.fspt != null) {
                    ex.refs = f.refs;
                }
                // FFPC = indexed insert/delete/modify of the FFPT list (§8.4.2.2,
                // identical structure to FSPC); a bare FFPT with no FFPC is a full
                // replace of the feature-to-feature pointers.
                if (updateControl(flds.ffpc)) |ffpc| {
                    ex.frefs = try applyControl(a, FeatureRef, ex.frefs, f.frefs, ffpc);
                } else if (flds.ffpt != null) {
                    ex.frefs = f.frefs;
                }
                // §8.4.2.1: a MODIFY's ATTF/NATF carry ONLY the changed
                // attributes — merge them ONTO the base set (a code upserts;
                // a lone-DEL (0x7F) ATVL removes; the rest survive). The old
                // whole-set replace (oracle updates.go:228 parity) stripped
                // every attribute an update didn't restate: an LNM buoy
                // reposition kept OBJNAM/SORDAT/SORIND/STATUS, lost
                // BOYSHP/COLOUR/SCAMIN, and portrayed as QUESMRK1 for good.
                try applyAttrs(a, ex, flds.attf, flds.natf);
                continue;
            }
            // insert (1). See the spatial branch: unknown RUIN errors.
            if (is_update and ruin != 1) return error.UnknownRUIN;
            // A MODIFY has already applied its deltas above. The list of
            // unknown attributes is needed only when a value was empty.
            var has_empty = false;
            if (flds.attf) |at| f.attrs = try parseAttrs(a, at, false, &has_empty);
            if (flds.natf) |nt| f.attrs = try mergeNatf(a, f.attrs, nt);
            if (has_empty or flds.natf != null) f.unknown = try unknownAttrs(a, .{ flds.attf, flds.natf }, f.attrs);
            // BASE pass appends EVERY parseable feature (no FOID dedup) with a
            // last-wins index, matching the oracle parseBaseFile: its `features`
            // slice keeps duplicate-FOID base records (both rendered) while
            // `featuresByID` indexes the last for updates. UPDATE INSERT upserts
            // (replace the indexed record in place, else append — updates.go:170).
            if (!is_update) {
                try feats.rows.append(a, f);
                try fidx.put(key, feats.rows.items.len - 1);
            } else {
                const gop = try fidx.getOrPut(key);
                if (gop.found_existing) {
                    feats.rows.items[gop.value_ptr.*] = f;
                } else {
                    try feats.rows.append(a, f);
                    gop.value_ptr.* = feats.rows.items.len - 1;
                }
            }
        }
    }
    if (placed.count() > 0) try checkKept(kept, &placed, feats, vecs, vidx);
    if (gone.count() > 0) try keepInUse(&gone, kept, feats, vecs, vidx);
}

/// An update can delete the geometry of an object and keep the object. The object then
/// stays at its last place: without this a danger went off the chart with no word.
/// S-64 2.2.3 has such an update, and wants its other changes in the chart.
/// `gone` has the spatial records that the update deletes. Its other changes are done.
fn keepInUse(gone: *const std.AutoHashMap(u64, usize), kept: *std.AutoHashMap(u64, void), feats: *const Records(Feature), vecs: *Records(VectorRecord), vidx: *std.AutoHashMap(u64, usize)) !void {
    const gpa = gone.allocator;
    var back = std.ArrayList(u64).empty;
    defer back.deinit(gpa);

    var dead = std.AutoHashMap(usize, void).init(gpa);
    defer dead.deinit();
    for (feats.deleted.items) |i| try dead.put(i, {});
    for (feats.rows.items, 0..) |f, i| {
        if (dead.contains(i)) continue;
        for (f.refs) |ref| {
            const key = vkey.of(ref.name.rcnm, ref.name.rcid);
            // A record that the update put in again is not gone.
            if (gone.contains(key) and !vidx.contains(key)) try back.append(gpa, key);
        }
    }
    try restore(back.items, gone, kept, vecs, vidx);

    // An edge keeps its ends. The pointer of an edge has no kind here: nodeCoord takes a
    // connected node first.
    back.clearRetainingCapacity();
    var live = vidx.valueIterator();
    while (live.next()) |slot| {
        const v = vecs.rows.items[slot.*];
        if (v.rcnm != RCNM_VE) continue;
        for ([_]u32{ v.begin_node, v.end_node }) |n| {
            if (n == 0 or vidx.contains(vkey.of(RCNM_VC, n))) continue;
            if (gone.contains(vkey.of(RCNM_VC, n))) {
                try back.append(gpa, vkey.of(RCNM_VC, n));
            } else if (gone.contains(vkey.of(RCNM_VI, n)) and !vidx.contains(vkey.of(RCNM_VI, n))) {
                try back.append(gpa, vkey.of(RCNM_VI, n));
            }
        }
    }
    try restore(back.items, gone, kept, vecs, vidx);
}

/// Take back the deletion of these records. A key can be there twice.
fn restore(keys: []const u64, gone: *const std.AutoHashMap(u64, usize), kept: *std.AutoHashMap(u64, void), vecs: *Records(VectorRecord), vidx: *std.AutoHashMap(u64, usize)) !void {
    for (keys) |key| {
        if (vidx.contains(key)) continue;
        const slot = gone.get(key).?;
        try vidx.put(key, slot);
        try kept.put(key, {});
        // This file deleted the record, so its slot is near the end.
        var i = vecs.deleted.items.len;
        while (i > 0) {
            i -= 1;
            if (vecs.deleted.items[i] == slot) break;
        }
        _ = vecs.deleted.orderedRemove(i);
    }
}

/// A new record can take the number of a kept one. An object that had the kept one, and
/// gets no place from the update, would then move to the place of another object.
/// `placed` has the records that the update puts in, or to which it gives pointers.
fn checkKept(kept: *std.AutoHashMap(u64, void), placed: *const std.AutoHashMap(u64, void), feats: *const Records(Feature), vecs: *const Records(VectorRecord), vidx: *const std.AutoHashMap(u64, usize)) !void {
    const gpa = placed.allocator;
    var again = std.AutoHashMap(u64, void).init(gpa);
    defer again.deinit();
    var keys = kept.keyIterator();
    while (keys.next()) |k| if (placed.contains(k.*)) try again.put(k.*, {});
    if (again.count() == 0) return;

    var live = vidx.iterator();
    while (live.next()) |e| {
        const v = vecs.rows.items[e.value_ptr.*];
        if (v.rcnm != RCNM_VE or placed.contains(e.key_ptr.*)) continue;
        for ([_]u32{ v.begin_node, v.end_node }) |n| {
            const node = vkey.of(RCNM_VC, n);
            if (n != 0 and again.contains(if (vidx.contains(node)) node else vkey.of(RCNM_VI, n))) return error.PlaceOfAnotherObject;
        }
    }
    var dead = std.AutoHashMap(usize, void).init(gpa);
    defer dead.deinit();
    for (feats.deleted.items) |i| try dead.put(i, {});
    for (feats.rows.items, 0..) |f, i| {
        if (dead.contains(i) or placed.contains(vkey.of(f.rcnm, f.rcid))) continue;
        for (f.refs) |ref| if (again.contains(vkey.of(ref.name.rcnm, ref.name.rcid))) return error.PlaceOfAnotherObject;
    }
    keys = again.keyIterator();
    while (keys.next()) |k| _ = kept.remove(k.*);
}

/// The identity and coordinate factors an update file declares, read before it
/// is applied. S-57 3.2.1 and 3.3 scope COMF and SOMF to the data set, and an
/// update file is its own data set, so its coordinates are only decodable with
/// its own factors.
const UpdateHeader = struct {
    edtn: []const u8 = "",
    updn: []const u8 = "",
    isdt: []const u8 = "",
    params: ?DatasetParams = null,
    /// The records after the DSID, up to the first: 0 in a file that has none.
    records: usize = 0,
};

/// True for the edition 0, which only a cancellation has.
fn editionZero(edtn: []const u8) bool {
    const n = std.fmt.parseInt(u32, std.mem.trim(u8, edtn, " "), 10) catch return false;
    return n == 0;
}

/// True when both are dates (YYYYMMDD) and `d` is the earlier one.
pub fn dateBefore(d: []const u8, than: []const u8) bool {
    const x = std.fmt.parseInt(u32, std.mem.trim(u8, d, " "), 10) catch return false;
    const y = std.fmt.parseInt(u32, std.mem.trim(u8, than, " "), 10) catch return false;
    return x < y;
}

fn peekUpdateHeader(a: Allocator, bytes: []const u8) UpdateHeader {
    var h = UpdateHeader{};
    var seen_dsid = false;
    var it = iso.iterate(bytes);
    _ = it.next(); // skip the DDR
    while (it.next()) |rec| {
        if (h.params == null) {
            if (rec.field("DSPM")) |d| h.params = parseDSPM(d);
        }
        if (h.records == 0 and (rec.field("FRID") != null or rec.field("VRID") != null)) h.records = 1;
        if (!seen_dsid) {
            if (rec.field("DSID")) |d| {
                seen_dsid = true;
                if (parseDSID(a, d)) |pd| {
                    h.edtn = pd.edtn;
                    h.updn = pd.updn;
                    h.isdt = pd.isdt;
                }
            }
        }
        if (h.params != null and seen_dsid and h.records > 0) break;
    }
    return h;
}

/// The number that an update file states in UPDN, 0 when it states none.
pub fn peekUpdateNumber(bytes: []const u8) u32 {
    var buf: [256]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&buf);
    const h = peekUpdateHeader(fixed.allocator(), bytes);
    return std.fmt.parseInt(u32, std.mem.trim(u8, h.updn, " "), 10) catch 0;
}

/// The edition that a base or an update states in EDTN, or null.
pub fn peekEdition(bytes: []const u8) ?u32 {
    var buf: [256]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&buf);
    const h = peekUpdateHeader(fixed.allocator(), bytes);
    return std.fmt.parseInt(u32, std.mem.trim(u8, h.edtn, " "), 10) catch null;
}

/// True when a base and an update name different editions, so the update was
/// written against other data.
///
/// Edition 0 is the cancellation of the chart, whatever its edition, and a
/// blank one names none. Only two stated editions can disagree. The compare is
/// numeric, so a producer padding the field does not read as a different edition.
fn edtnDiffers(base_edtn: []const u8, upd_edtn: []const u8) bool {
    const b = std.mem.trim(u8, base_edtn, " ");
    const u = std.mem.trim(u8, upd_edtn, " ");
    if (b.len == 0 or u.len == 0) return false;
    const bn = std.fmt.parseInt(u32, b, 10) catch return !std.mem.eql(u8, b, u);
    const un = std.fmt.parseInt(u32, u, 10) catch return !std.mem.eql(u8, b, u);
    if (un == 0) return false; // the cancellation
    return bn != un;
}

/// What the reader did with one update file.
pub const UpdateResult = enum {
    applied,
    /// The base has this update: it is a re-issue, which has the number of the
    /// last update in it (S-57 Appendix B.1, 5.7).
    in_base,
    /// An update before it is missing or did not apply.
    gap,
    /// The update is of another edition than the base.
    other_edition,
    /// The update is of a chart with another name.
    other_chart,
    /// The update has other coordinate factors than the base. Only in S-57: a
    /// native S-101 file is decoded with its own.
    other_factors,
    /// The file does not read as an update of this chart.
    damaged,
};

/// Parse an S-57 base cell and apply its sequential update files (.001, .002, …
/// in order). Updates are merged at the record level (S-57 §8.4): insert / delete
/// / modify by (RCNM,RCID) for features and vectors alike, with SGCC/FSPC control
/// fields for indexed coordinate/pointer edits. Pass an empty `updates` for a
/// plain base cell.
pub fn parseCellWithUpdates(gpa: Allocator, base_bytes: []const u8, updates: []const []const u8) !Cell {
    return parseCellResults(gpa, base_bytes, updates, null);
}

/// parseCellWithUpdates, with the result of each update in `results`, which
/// has the length of `updates`.
///
/// A base with no feature record is `error.NoFeatures`: a chart has at least
/// the feature of its coverage, and an empty chart reads as open water. The
/// one exception is a base that is itself a cancellation: edition 0 and no
/// record. An update in the place of the base is `error.UpdateAsBase`.
pub fn parseCellResults(gpa: Allocator, base_bytes: []const u8, updates: []const []const u8, results: ?[]UpdateResult) !Cell {
    if (results) |rs| std.debug.assert(rs.len == updates.len);
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();

    // DSPM (coordinate factors) + DSID (identity) from the base cell; each
    // update's DSID revises the non-empty identity fields below.
    var params = DatasetParams{};
    var dsid = Dsid{};
    var nfeat_hint: usize = 0; // DSSI record counts, to pre-size the merge indices
    var nvec_hint: usize = 0;
    var stated: u64 = 0; // the records that DSSI states
    {
        // Lazy: DSPM + DSID sit in the first data records, so walk them in
        // place instead of arena-building the whole record model. Strict walk
        // (eager error surface) so a malformed base still fails the cell —
        // though mergeFile below strict-walks the same bytes and would too.
        var it = iso.iterateStrict(base_bytes);
        const ddr = (try it.next()) orelse return error.NotADDR;
        if (ddr.leader.leader_id != 'L') return error.NotADDR;
        while (try it.next()) |rec| {
            if (rec.field("DSPM")) |d| {
                params = parseDSPM(d);
                break; // use the FIRST DSPM found (oracle extractDatasetParams)
            }
        }
        var it2 = iso.iterateStrict(base_bytes);
        _ = try it2.next(); // skip the DDR (its directory carries a DSID schema entry)
        while (try it2.next()) |rec| {
            if (rec.field("DSID")) |d| {
                if (parseDSID(a, d)) |pd| dsid = pd;
                // DSSI (same record, §7.3.1.2) carries the record counts:
                // DSTR AALL NALL then NOMR NOCR NOGR NOLR (feature records)
                // and NOIN NOCN NOED NOFA (spatial records), b14 each. Use
                // them as sizing HINTS for the merge indices — clamped by the
                // 24-byte-per-record floor so a corrupt count can't balloon
                // the allocation, and correctness never depends on them.
                if (rec.field("DSSI")) |ds| {
                    if (ds.len >= 35) {
                        // The sums are u64, so four u32 counts cannot overflow
                        // on a 32-bit target before the clamp.
                        const cap: u64 = base_bytes.len / 24;
                        for (0..8) |k| stated += u32le(ds, 3 + 4 * k);
                        nfeat_hint = @intCast(@min(@as(u64, u32le(ds, 3)) + u32le(ds, 7) + u32le(ds, 11) + u32le(ds, 15), cap));
                        nvec_hint = @intCast(@min(@as(u64, u32le(ds, 19)) + u32le(ds, 23) + u32le(ds, 27) + u32le(ds, 31), cap));
                    }
                }
                break;
            }
        }
    }
    const comf: f64 = @floatFromInt(params.comf);
    const somf: f64 = @floatFromInt(params.somf);

    // Record lists (insertion order) + FOID/(RCNM,RCID) indices for the merge,
    // pre-sized from the DSSI counts so the base pass never growth-rehashes.
    var feats: Records(Feature) = .{};
    var vecs: Records(VectorRecord) = .{};
    var fidx = std.AutoHashMap(u64, usize).init(gpa);
    defer fidx.deinit();
    var vidx = std.AutoHashMap(u64, usize).init(gpa);
    defer vidx.deinit();
    var kept = std.AutoHashMap(u64, void).init(gpa);
    defer kept.deinit();
    if (nfeat_hint > 0) {
        try fidx.ensureTotalCapacity(@intCast(nfeat_hint));
        try feats.rows.ensureTotalCapacity(a, nfeat_hint);
    }
    if (nvec_hint > 0) {
        try vidx.ensureTotalCapacity(@intCast(nvec_hint));
        try vecs.rows.ensureTotalCapacity(a, nvec_hint);
    }

    if (dsid.prof == 2) return error.UpdateAsBase;
    try mergeFile(a, &feats, &fidx, &vecs, &vidx, base_bytes, comf, somf, false, &kept);
    var cancelled = editionZero(dsid.edtn) and feats.rows.items.len == 0 and vecs.rows.items.len == 0;
    if (feats.rows.items.len == 0 and !cancelled) return error.NoFeatures;
    const missing_records = std.math.lossyCast(u32, stated -| (feats.rows.items.len + vecs.rows.items.len));

    // A broken update ends the sequence and keeps the cell. A cell applied
    // through update 3 is a chart, and dropping it because update 4 is corrupt
    // leaves the mariner with none. s101.source.read applies the same
    // policy for the read; this is the parse.
    //
    // mergeFile edits feats and vecs in place, so a file that fails part way
    // through has already modified records. Undo restores those records and
    // both indices on failure, leaving the last update that applied whole.
    var applied: usize = 0;
    var stopped = false; // a file before this one did not apply
    // The update number the chain has reached. S-57 8.4.2.1 applies updates in
    // sequence, so the next file has one higher.
    var last_updn: u32 = std.fmt.parseInt(u32, std.mem.trim(u8, dsid.updn, " "), 10) catch 0;
    const base_edtn = dsid.edtn;
    const base_isdt = dsid.isdt;
    for (updates, 0..) |u, ui| {
        var result: UpdateResult = .damaged;
        defer if (results) |rs| {
            rs[ui] = result;
        };
        // Read what the file says about itself before applying any of it. A
        // file that does not follow is passed over, and the chart stays at the
        // last update that applied. `last_updn` stays too, so the next file
        // applies only when it is the one that follows.
        const uh = peekUpdateHeader(a, u);
        if (uh.params) |up| {
            // Decoding this file's coordinates with the base factors scales
            // them wrong, and degToE7 clamps the extreme case rather than
            // failing, so the error reads as a plausible position.
            if (up.comf != params.comf or up.somf != params.somf) {
                result = .other_factors;
                stopped = true;
                continue;
            }
        }
        if (edtnDiffers(base_edtn, uh.edtn)) {
            result = .other_edition;
            stopped = true;
            continue;
        }
        var number = last_updn;
        const updn = std.mem.trim(u8, uh.updn, " ");
        if (updn.len > 0) {
            number = std.fmt.parseInt(u32, updn, 10) catch {
                stopped = true;
                continue;
            };
            if (number <= last_updn) {
                result = .in_base;
                continue;
            }
        }
        // A cancellation states the edition 0 and not the one that it ends, so
        // only its date tells whose it is. One of an earlier edition can stay
        // in the folder of a new base, which then has the later date.
        if (editionZero(uh.edtn) and dateBefore(uh.isdt, base_isdt)) {
            result = .other_edition;
            stopped = true;
            continue;
        }
        if (updn.len > 0) {
            // `last_updn` is below `number` here, so the add cannot overflow.
            if (number != last_updn + 1) {
                // The chart is withdrawn whatever the files before this one say.
                if (editionZero(uh.edtn)) cancelled = true;
                result = .gap;
                stopped = true;
                continue;
            }
        } else if (stopped) {
            // The file states no number, so nothing shows that it follows.
            result = .gap;
            continue;
        }

        // Edition 0 only cancels a chart (S-57 Appendix B.1, 5.7), and such a
        // file has no records. One that has some cancels the chart too. Its
        // records stay out, so the chart keeps its last features.
        if (editionZero(uh.edtn) and uh.records > 0) {
            cancelled = true;
            applied += 1;
            last_updn = number;
            result = .applied;
            if (uh.updn.len > 0) dsid.updn = uh.updn;
            if (uh.isdt.len > 0) dsid.isdt = uh.isdt;
            continue;
        }

        mergeFile(a, &feats, &fidx, &vecs, &vidx, u, comf, somf, true, &kept) catch {
            stopped = true;
            continue;
        };
        applied += 1;
        last_updn = number;
        result = .applied;
        if (uh.records == 0 and editionZero(uh.edtn)) cancelled = true;

        // Merge the update's DSID: a non-empty UPDN or ISDT revises the base.
        // The edition stays the base's: EDTN 0 is a cancellation, and
        // edtnDiffers passed over any update of another edition.
        // The update just strict-parsed cleanly in mergeFile, so the tolerant
        // walk here sees the same records.
        var uit = iso.iterate(u);
        _ = uit.next(); // skip the DDR (its directory carries a DSID schema entry)
        while (uit.next()) |rec| {
            if (rec.field("DSID")) |d| {
                if (parseDSID(a, d)) |pd| {
                    if (pd.updn.len > 0) dsid.updn = pd.updn;
                    if (pd.isdt.len > 0) dsid.isdt = pd.isdt;
                }
                break;
            }
        }
    }

    return assemble(gpa, &arena, .{
        .params = params,
        .dsid = dsid,
        .applied = applied,
        .cancelled = cancelled,
        .missing_records = missing_records,
        .vectors = vecs.finish(),
        .features = feats.finish(),
    });
}

/// A cell after all record updates. Both the exchange format and a
/// validated local cache reach the same topology and safety checks here.
pub const ResolvedRecords = struct {
    params: DatasetParams,
    dsid: Dsid,
    applied: usize,
    cancelled: bool = false,
    missing_records: u32 = 0,
    vectors: []VectorRecord,
    features: []const Feature,
};

/// The points that the features of any chart may take together, and for a large chart
/// how often they may take each stored point. Charts of NOAA and the test charts of the
/// IHO take one 4 times in the mean at most.
const FREE_USE = 2_000_000;
const MAX_USE = 16;

/// Each feature copies the points of the edges that it names. So a small file, where many
/// names are of one long edge, could fill the memory. Such a chart is error.TooLarge.
pub fn checkUse(vectors: []const VectorRecord, features: []const Feature, edges: *const std.AutoHashMap(u32, usize), soundings: *const std.AutoHashMap(u64, usize)) !void {
    var stored: u64 = 0;
    for (vectors) |v| stored += v.points.len + v.soundings.len;
    const most = FREE_USE + MAX_USE * stored;
    var used: u64 = 0;
    for (features) |f| for (f.refs) |ref| {
        // The two nodes at the ends of an edge count too.
        if (ref.name.rcnm == RCNM_VE) {
            if (edges.get(ref.name.rcid)) |i| used += vectors[i].points.len + 2;
        } else if (soundings.get(vkey.of(ref.name.rcnm, ref.name.rcid))) |i| used += vectors[i].soundings.len;
        if (used > most) return error.TooLarge;
    };
}

test "a small chart cannot take its points without a limit" {
    const a = std.testing.allocator;
    const points = try a.alloc(LonLat, 1000);
    defer a.free(points);
    @memset(points, .init(1, 1));
    const vectors = [_]VectorRecord{.{ .rcnm = RCNM_VE, .rcid = 7, .points = points, .soundings = &.{} }};
    var edges = std.AutoHashMap(u32, usize).init(a);
    defer edges.deinit();
    try edges.put(7, 0);
    var soundings = std.AutoHashMap(u64, usize).init(a);
    defer soundings.deinit();
    const refs = try a.alloc(SpatialRef, 1000);
    defer a.free(refs);
    @memset(refs, .{ .name = .{ .rcnm = RCNM_VE, .rcid = 7 }, .ornt = 1 });
    const one: Feature = .{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 42, .refs = refs };
    // 1,000 names of 1,002 points each: two such features are over the limit.
    try checkUse(&vectors, &.{one}, &edges, &soundings);
    try std.testing.expectError(error.TooLarge, checkUse(&vectors, &.{ one, one, one }, &edges, &soundings));
}

/// On success the cell takes ownership of the arena and its records.
/// On error the caller still owns the arena and the records.
pub fn assemble(gpa: Allocator, storage: *std.heap.ArenaAllocator, records: ResolvedRecords) !Cell {
    const a = storage.allocator();
    const vectors = records.vectors;
    const features = records.features;

    // Build node + edge indices for topology assembly, plus an index of the
    // VI records that carry SG3D soundings (multipoint geometry for SOUNDG).
    // Counted first and sized exactly: the maps are retained for the chart's
    // lifetime, so neither growth-rehashing nor over-allocation is welcome.
    var n_nodes: u32 = 0;
    var n_edges: u32 = 0;
    var n_snds: u32 = 0;
    for (vectors) |v| {
        if ((v.rcnm == RCNM_VI or v.rcnm == RCNM_VC) and v.points.len > 0) n_nodes += 1 else if (v.rcnm == RCNM_VE) n_edges += 1;
        if (v.soundings.len > 0) n_snds += 1;
    }
    var nodes = std.AutoHashMap(u64, LonLat).init(gpa);
    errdefer nodes.deinit();
    var edges = std.AutoHashMap(u32, usize).init(gpa);
    errdefer edges.deinit();
    var sounding_vecs = std.AutoHashMap(u64, usize).init(gpa);
    errdefer sounding_vecs.deinit();
    try nodes.ensureTotalCapacity(n_nodes);
    try edges.ensureTotalCapacity(n_edges);
    try sounding_vecs.ensureTotalCapacity(n_snds);
    for (vectors, 0..) |v, i| {
        if ((v.rcnm == RCNM_VI or v.rcnm == RCNM_VC) and v.points.len > 0) {
            try nodes.put(vkey.of(v.rcnm, v.rcid), v.points[0]);
        } else if (v.rcnm == RCNM_VE) {
            try edges.put(v.rcid, i);
        }
        if (v.soundings.len > 0) {
            try sounding_vecs.put(vkey.of(v.rcnm, v.rcid), i);
        }
    }

    try checkUse(vectors, features, &edges, &sounding_vecs);

    // Coast-coincident boundary masking set (S-57 App. B.1 Annex A §17 scn 2): the
    // edge RCIDs used by any COALNE/LNDARE/SLCONS feature. A non-coast-definer area's
    // boundary edge in this set is the coastline itself and is dropped from its DRAWN
    // boundary (drawableLineParts / featureQuapos). Arena-backed; freed with the cell.
    var coast_edges: std.AutoHashMapUnmanaged(u32, void) = .{};
    for (features) |f| {
        if (!isCoastDefiner(f.objl)) continue;
        for (f.refs) |ref| if (ref.name.rcnm == RCNM_VE) try coast_edges.put(a, ref.name.rcid, {});
    }

    // FOID -> flat feature index, so FFPT feature-to-feature pointers resolve to the
    // features they reference (post-flatten indices differ from the merge-time fidx).
    var n_foids: u32 = 0;
    for (features) |f| n_foids += @intFromBool(f.foid != 0);
    var foid_index: std.AutoHashMapUnmanaged(u64, usize) = .{};
    try foid_index.ensureTotalCapacity(a, n_foids);
    for (features, 0..) |f, i| {
        if (f.foid != 0) try foid_index.put(a, f.foid, i);
    }

    const node_quapos = try nodeQuapos(a, vectors);
    const edges_for_safety = try safety.edges(a, gpa, features, null);
    return .{
        .params = records.params,
        .dsid = records.dsid,
        .updates_applied = records.applied,
        .cancelled = records.cancelled,
        .missing_records = records.missing_records,
        .vectors = vectors,
        .features = features,
        .nodes = nodes,
        .edges = edges,
        .node_quapos = node_quapos,
        .sounding_vecs = sounding_vecs,
        .coast_edges = coast_edges,
        .safety_edges = edges_for_safety,
        .foid_index = foid_index,
        .arena = storage.*,
    };
}

// ---- tests --------------------------------------------------------------

test "a DSID truncated after UPDN parses what it has" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // RCNM+RCID+EXPP+INTU, then DSNM, EDTN, UPDN. The UADT, STED and PRSP
    // skips that follow move `off` past the end. The reads after them return
    // empty instead of slicing start > end.
    const data = [_]u8{ 10, 1, 0, 0, 0, 1, 1 } ++ "AB" ++ [_]u8{0x1f} ++ "3" ++ [_]u8{0x1f} ++ "2" ++ [_]u8{0x1f};
    const d = parseDSID(a, data).?;
    try std.testing.expectEqualStrings("AB", d.dsnm);
    try std.testing.expectEqualStrings("3", d.edtn);
    try std.testing.expectEqualStrings("2", d.updn);

    // Every prefix of a well-formed DSID parses. A truncated file has this
    // shape.
    var i: usize = 0;
    while (i <= data.len) : (i += 1) _ = parseDSID(a, data[0..i]);
}

test "parse DSPM coordinate factors" {
    var data: [24]u8 = undefined;
    @memset(&data, 0);
    data[0] = 20; // RCNM = DSPM
    std.mem.writeInt(i32, data[8..12], 25000, .little); // CSCL 1:25000
    std.mem.writeInt(i32, data[16..20], 10_000_000, .little); // COMF
    std.mem.writeInt(i32, data[20..24], 10, .little); // SOMF
    const p = parseDSPM(&data);
    try std.testing.expectEqual(@as(i64, 10_000_000), p.comf);
    try std.testing.expectEqual(@as(i64, 10), p.somf);
    try std.testing.expectEqual(@as(i32, 25000), p.cscl);

    // A zero factor falls back to the standard default (§7.3.2.1).
    std.mem.writeInt(u32, data[16..20], 0, .little);
    std.mem.writeInt(u32, data[20..24], 0, .little);
    const pz = parseDSPM(&data);
    try std.testing.expectEqual(@as(i64, 10_000_000), pz.comf);
    try std.testing.expectEqual(@as(i64, 10), pz.somf);

    // b14 is unsigned (§7.2.2.1 table 7.2), so a factor with the top bit set is
    // a large multiplier, and the cell is decoded by its own factor. Reading it
    // signed made it negative and substituted the default, which drew the cell
    // at plausible looking wrong positions instead.
    std.mem.writeInt(u32, data[16..20], 0xFFFFFFFB, .little);
    const pu = parseDSPM(&data);
    try std.testing.expectEqual(@as(i64, 4_294_967_291), pu.comf);

    // A compilation scale that cannot be held reads as unknown, the same way
    // the band mapping already treats a missing CSCL.
    std.mem.writeInt(u32, data[8..12], 0xFFFFFFFF, .little);
    try std.testing.expectEqual(@as(i32, 0), parseDSPM(&data).cscl);
}

test "parseFFPT decodes LNAM + RIND + COMT feature-to-feature pointers" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var buf = std.ArrayList(u8).empty;
    // entry 1: AGEN=2, FIDN=0x11223344, FIDS=5, RIND=2 (slave), COMT="hi"
    try buf.appendSlice(a, &[_]u8{ 2, 0, 0x44, 0x33, 0x22, 0x11, 5, 0 });
    try buf.append(a, 2);
    try buf.appendSlice(a, "hi");
    try buf.append(a, iso.UT);
    // entry 2: AGEN=7, FIDN=9, FIDS=0, RIND=1 (master), empty COMT
    try buf.appendSlice(a, &[_]u8{ 7, 0, 9, 0, 0, 0, 0, 0 });
    try buf.append(a, 1);
    try buf.append(a, iso.UT);

    const refs = try parseFFPT(a, buf.items);
    try std.testing.expectEqual(@as(usize, 2), refs.len);
    try std.testing.expectEqual(foidKey(&[_]u8{ 2, 0, 0x44, 0x33, 0x22, 0x11, 5, 0 }), refs[0].lnam);
    try std.testing.expectEqual(@as(u8, 2), refs[0].rind);
    try std.testing.expectEqualStrings("hi", refs[0].comt);
    try std.testing.expectEqual(foidKey(&[_]u8{ 7, 0, 9, 0, 0, 0, 0, 0 }), refs[1].lnam);
    try std.testing.expectEqual(@as(u8, 1), refs[1].rind);
    try std.testing.expectEqualStrings("", refs[1].comt);
}

test "degToE7 gives 0 for NaN and clamps infinity and huge values" {
    try std.testing.expectEqual(@as(i32, 0), degToE7(std.math.nan(f64)));
    try std.testing.expectEqual(@as(i32, std.math.maxInt(i32)), degToE7(std.math.inf(f64)));
    try std.testing.expectEqual(@as(i32, std.math.minInt(i32)), degToE7(-std.math.inf(f64)));
    try std.testing.expectEqual(@as(i32, std.math.maxInt(i32)), degToE7(1e300));
    try std.testing.expectEqual(@as(i32, 389_784_000), degToE7(38.9784));
}

test "COMF 0 reads as the default, and a huge COMF gives finite coordinates" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var dspm: [24]u8 = @splat(0);
    dspm[0] = 20;
    try std.testing.expectEqual(@as(i64, 10_000_000), parseDSPM(&dspm).comf);
    try std.testing.expectEqual(@as(i64, 10), parseDSPM(&dspm).somf);
    std.mem.writeInt(u32, dspm[16..20], 0xFFFF_FFFF, .little);
    try std.testing.expectEqual(@as(i64, 0xFFFF_FFFF), parseDSPM(&dspm).comf);

    var sg: [8]u8 = undefined;
    std.mem.writeInt(i32, sg[0..4], std.math.maxInt(i32), .little);
    std.mem.writeInt(i32, sg[4..8], std.math.minInt(i32), .little);
    for ([_]f64{ 0xFFFF_FFFF, 1, E7 }) |comf| {
        const pts = try parseSG2D(a, &sg, comf);
        try std.testing.expect(std.math.isFinite(pts[0].lon()) and std.math.isFinite(pts[0].lat()));
    }
    // COMF 1 makes 2^31 degrees: the coordinate clamps instead of overflowing.
    const big = try parseSG2D(a, &sg, 1);
    try std.testing.expectEqual(@as(i32, std.math.maxInt(i32)), big[0].lat_e7);
    const sounds = try parseSG3D(a, &(sg ++ sg[0..4].*), 1, 0xFFFF_FFFF);
    try std.testing.expect(std.math.isFinite(sounds[0].depth));
}

test "a NaN or an infinite attribute reads as absent" {
    const attrs = [_]Attr{ .{ .code = 1, .value = "nan" }, .{ .code = 2, .value = "-inf" }, .{ .code = 3, .value = " 3.5 " } };
    const f = Feature{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 1, .attrs = &attrs };
    try std.testing.expectEqual(@as(?f64, null), f.attrFloat(1));
    try std.testing.expectEqual(@as(?f64, null), f.attrFloat(2));
    try std.testing.expectEqual(@as(?f64, 3.5), f.attrFloat(3));
    try std.testing.expectEqual(@as(?f64, null), parseFloatOpt("NaN"));
    try std.testing.expectEqual(@as(?f64, 2.0), parseFloatOpt("2"));
}

test "a catalog path with a NUL or a control character is refused" {
    try std.testing.expect(!safeCatalogPath("US5MD1MB\x00.000"));
    try std.testing.expect(!safeCatalogPath("ENC_ROOT/US5\nMD.000"));
    try std.testing.expect(!safeCatalogPath("a/\x7f"));
    try std.testing.expect(safeCatalogPath("US5MD1MB/US5MD1MB.000"));
}

test "update controls with out-of-range indices and counts change nothing past the list" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const base = [_]VPtr{ .{ .rcid = 1, .topi = 1 }, .{ .rcid = 2, .topi = 2 } };
    const upd = [_]VPtr{.{ .rcid = 9, .topi = 2 }};
    // Modify and delete past the end, with the largest index and count.
    for ([_][5]u8{ .{ 3, 0xff, 0xff, 0xff, 0xff }, .{ 2, 0xff, 0xff, 0xff, 0xff }, .{ 7, 1, 0, 1, 0 } }) |ctrl| {
        const out = try applyControl(a, VPtr, &base, &upd, &ctrl);
        try std.testing.expectEqualSlices(VPtr, &base, out);
    }
    // An insert past the end appends only what the update has.
    const ins = try applyControl(a, VPtr, &base, &upd, &[_]u8{ 1, 0xff, 0xff, 0xff, 0xff });
    try std.testing.expectEqual(@as(usize, 3), ins.len);
    try std.testing.expectEqual(@as(u32, 9), ins[2].rcid);
    // A delete of a count past the end stops at the end.
    const del = try applyControl(a, VPtr, &base, &upd, &[_]u8{ 2, 2, 0, 0xff, 0xff });
    try std.testing.expectEqual(@as(usize, 1), del.len);
}

/// A small valid cell: DSID with DSSI counts, DSPM, one isolated node, and one
/// point feature on it with one attribute. Test inputs only.
fn testCell(a: Allocator, dssi_count: u32) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(a);
    var dsid: [8]u8 = @splat(0);
    dsid[0] = 10;
    var dssi: [35]u8 = @splat(0);
    var k: usize = 3;
    while (k + 4 <= 35) : (k += 4) std.mem.writeInt(u32, dssi[k..][0..4], dssi_count, .little);
    var dspm: [24]u8 = @splat(0);
    dspm[0] = 20;
    std.mem.writeInt(u32, dspm[8..12], 12_000, .little);
    std.mem.writeInt(u32, dspm[16..20], 10_000_000, .little);
    std.mem.writeInt(u32, dspm[20..24], 10, .little);
    const vrid = [_]u8{ RCNM_VI, 5, 0, 0, 0, 1, 0, 1 };
    var sg2d: [8]u8 = undefined;
    std.mem.writeInt(i32, sg2d[0..4], 389_784_000, .little);
    std.mem.writeInt(i32, sg2d[4..8], -764_820_000, .little);
    const frid = [_]u8{ 100, 7, 0, 0, 0, 1, 2, 75, 0, 1, 0, 1 };
    const foid = [_]u8{ 1, 0, 7, 0, 0, 0, 1, 0 };
    const fspt = [_]u8{ RCNM_VI, 5, 0, 0, 0, 255, 255, 255 };
    const attf = [_]u8{ 133, 0 } ++ "12.5".* ++ [_]u8{iso.UT};
    try iso.writeRecord(a, &out, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(a, &out, 'D', &.{ .{ .tag = "DSID", .data = &dsid }, .{ .tag = "DSSI", .data = &dssi } });
    try iso.writeRecord(a, &out, 'D', &.{.{ .tag = "DSPM", .data = &dspm }});
    try iso.writeRecord(a, &out, 'D', &.{ .{ .tag = "VRID", .data = &vrid }, .{ .tag = "SG2D", .data = &sg2d } });
    try iso.writeRecord(a, &out, 'D', &.{ .{ .tag = "FRID", .data = &frid }, .{ .tag = "FOID", .data = &foid }, .{ .tag = "FSPT", .data = &fspt }, .{ .tag = "ATTF", .data = &attf } });
    return out.toOwnedSlice(a);
}

test "the small test cell parses, also with DSSI counts at their maximum" {
    const gpa = std.testing.allocator;
    for ([_]u32{ 1, 0xFFFF_FFFF }) |n| {
        const bytes = try testCell(gpa, n);
        defer gpa.free(bytes);
        var cell = try parseCell(gpa, bytes);
        defer cell.deinit();
        try std.testing.expectEqual(@as(usize, 1), cell.features.len);
        try std.testing.expectEqual(@as(i32, 12_000), cell.params.cscl);
    }
}

test "parseCell fails cleanly on each truncation and on random byte changes" {
    const gpa = std.testing.allocator;
    const good = try testCell(gpa, 1);
    defer gpa.free(good);
    for (0..good.len) |n| {
        if (parseCell(gpa, good[0..n])) |c| {
            var cc = c;
            cc.deinit();
        } else |_| {}
    }
    var prng = std.Random.DefaultPrng.init(0x5570_0607);
    const r = prng.random();
    const buf = try gpa.alloc(u8, good.len);
    defer gpa.free(buf);
    for (0..3000) |_| {
        @memcpy(buf, good);
        const k = r.intRangeAtMost(usize, 1, 4);
        for (0..k) |_| buf[r.uintLessThan(usize, buf.len)] = r.int(u8);
        const n = r.uintAtMost(usize, buf.len);
        // The same bytes as a base and as an update of the good cell.
        if (parseCell(gpa, buf[0..n])) |c| {
            var cc = c;
            cc.deinit();
        } else |_| {}
        if (parseCellWithUpdates(gpa, good, &.{buf[0..n]})) |c| {
            var cc = c;
            cc.deinit();
        } else |_| {}
    }
}

test "VRPC partial VRPT modify preserves the unmodified endpoint" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // edge with begin=100 (TOPI 1), end=200 (TOPI 2)
    var v = VectorRecord{ .rcnm = RCNM_VE, .rcid = 1, .points = &.{}, .soundings = &.{} };
    v.vptrs = &.{ .{ .rcid = 100, .topi = 1 }, .{ .rcid = 200, .topi = 2 } };
    deriveEndpoints(&v);
    try std.testing.expectEqual(@as(u32, 100), v.begin_node);
    try std.testing.expectEqual(@as(u32, 200), v.end_node);
    // an update that modifies ONLY the end pointer: VRPC{modify, idx=2 (1-based), count=1}
    // + one new VRPT (TOPI 2). The begin pointer must survive (was clobbered to 0 before).
    const upd = [_]VPtr{.{ .rcid = 300, .topi = 2 }};
    const ctrl = [_]u8{ 3, 2, 0, 1, 0 }; // instr=modify, IX=2 LE, NC=1 LE
    v.vptrs = try applyControl(a, VPtr, v.vptrs, &upd, &ctrl);
    deriveEndpoints(&v);
    try std.testing.expectEqual(@as(u32, 100), v.begin_node); // preserved
    try std.testing.expectEqual(@as(u32, 300), v.end_node); // updated
}

test "SGCC modify of one sounding preserves the rest (SG3D list)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A 3-point sounding node; an SGCC{modify, idx=2 (1-based), count=1} edit ships
    // ONE replacement sounding. The other two must survive (a wholesale replace would
    // collapse the node to a single point — the SG2D bug this routing fix mirrors).
    const base = [_]Sounding{ Sounding.init(0, 0, 1), Sounding.init(1, 1, 2), Sounding.init(2, 2, 3) };
    const upd = [_]Sounding{Sounding.init(5, 5, 9)};
    const ctrl = [_]u8{ 3, 2, 0, 1, 0 }; // modify, IX=2 LE, NC=1 LE
    const out = try applyControl(a, Sounding, &base, &upd, &ctrl);
    try std.testing.expectEqual(@as(usize, 3), out.len);
    try std.testing.expectEqual(@as(f64, 1), out[0].depth); // preserved
    try std.testing.expectEqual(@as(f64, 9), out[1].depth); // modified
    try std.testing.expectEqual(@as(f64, 3), out[2].depth); // preserved
}

test "update DELETE by bare FRID (no FOID) removes the base feature" {
    // The NOAA delete shape (US4MA1GF.001): a feature delete is a lone FRID with
    // RUIN=2 and NO FOID — updates address feature records by (RCNM,RCID). The old
    // FOID-first merge key missed these (base indexed under FOID, delete keyed by
    // RCID), so the deleted aid survived with dangling geometry.
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    // FRID: RCNM=100 RCID=7 PRIM=1 GRUP=2 OBJL=19(BOYSPP) RVER RUIN
    const frid_base = [_]u8{ 100, 7, 0, 0, 0, 1, 2, 19, 0, 1, 0, 1 }; // RUIN=insert
    const frid_del = [_]u8{ 100, 7, 0, 0, 0, 1, 2, 19, 0, 2, 0, 2 }; // RUIN=delete, no FOID
    const foid = [_]u8{ 0x26, 0x02, 4, 0, 0, 0, 2, 0 }; // AGEN=550 FIDN=4 FIDS=2

    var base = std.ArrayList(u8).empty;
    defer base.deinit(gpa);
    try iso.writeRecord(gpa, &base, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &base, 'D', &.{ .{ .tag = "FRID", .data = &frid_base }, .{ .tag = "FOID", .data = &foid } });
    var upd = std.ArrayList(u8).empty;
    defer upd.deinit(gpa);
    try iso.writeRecord(gpa, &upd, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &upd, 'D', &.{.{ .tag = "FRID", .data = &frid_del }});

    var feats: Records(Feature) = .{};
    var fidx = std.AutoHashMap(u64, usize).init(gpa);
    defer fidx.deinit();
    var vecs: Records(VectorRecord) = .{};
    var vidx = std.AutoHashMap(u64, usize).init(gpa);
    defer vidx.deinit();
    var kept = std.AutoHashMap(u64, void).init(gpa);
    defer kept.deinit();

    try mergeFile(a, &feats, &fidx, &vecs, &vidx, base.items, 1, 1, false, &kept);
    try std.testing.expectEqual(@as(usize, 1), feats.rows.items.len);
    try std.testing.expectEqual(0, feats.deleted.items.len);

    try mergeFile(a, &feats, &fidx, &vecs, &vidx, upd.items, 1, 1, true, &kept);
    try std.testing.expectEqual(0, feats.finish().len); // deleted — must not survive
}

test "update MODIFY merges the attribute delta onto the base set" {
    // The LNM shape that stripped NOAA aids (US5MD1MC.004 "Lighted Buoy 9"):
    // the base BOYLAT carries shape/colour/SCAMIN; the reposition update's
    // MODIFY restates only OBJNAM + STATUS. §8.4.2.1: attributes the update
    // does not name remain — replacing the whole set left the buoy shapeless
    // and it portrayed as the QUESMRK1 "?" from then on. A DEL(0x7F) ATVL
    // must still remove exactly its attribute.
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    // FRID: RCNM=100 RCID=9 PRIM=1 GRUP=2 OBJL=17(BOYLAT) RVER RUIN
    const frid_base = [_]u8{ 100, 9, 0, 0, 0, 1, 2, 17, 0, 1, 0, 1 }; // RUIN=insert
    const frid_mod = [_]u8{ 100, 9, 0, 0, 0, 1, 2, 17, 0, 2, 0, 3 }; // RUIN=modify
    // Base ATTF: BOYSHP(4)="1", COLOUR(75)="3", SCAMIN(133)="29999", OBJNAM(116)="Buoy 9".
    const attf_base = [_]u8{ 4, 0 } ++ "1".* ++ [_]u8{iso.UT} ++
        [_]u8{ 75, 0 } ++ "3".* ++ [_]u8{iso.UT} ++
        [_]u8{ 133, 0 } ++ "29999".* ++ [_]u8{iso.UT} ++
        [_]u8{ 116, 0 } ++ "Buoy 9".* ++ [_]u8{iso.UT};
    // Update ATTF: OBJNAM(116)="Lighted Buoy 9", STATUS(149)="1", COLOUR(75)=DEL.
    const attf_mod = [_]u8{ 116, 0 } ++ "Lighted Buoy 9".* ++ [_]u8{iso.UT} ++
        [_]u8{ 149, 0 } ++ "1".* ++ [_]u8{iso.UT} ++
        [_]u8{ 75, 0, 0x7f, iso.UT };

    var base = std.ArrayList(u8).empty;
    defer base.deinit(gpa);
    try iso.writeRecord(gpa, &base, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &base, 'D', &.{ .{ .tag = "FRID", .data = &frid_base }, .{ .tag = "ATTF", .data = &attf_base } });
    var upd = std.ArrayList(u8).empty;
    defer upd.deinit(gpa);
    try iso.writeRecord(gpa, &upd, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &upd, 'D', &.{ .{ .tag = "FRID", .data = &frid_mod }, .{ .tag = "ATTF", .data = &attf_mod } });

    var feats: Records(Feature) = .{};
    var fidx = std.AutoHashMap(u64, usize).init(gpa);
    defer fidx.deinit();
    var vecs: Records(VectorRecord) = .{};
    var vidx = std.AutoHashMap(u64, usize).init(gpa);
    defer vidx.deinit();
    var kept = std.AutoHashMap(u64, void).init(gpa);
    defer kept.deinit();

    try mergeFile(a, &feats, &fidx, &vecs, &vidx, base.items, 1, 1, false, &kept);
    try mergeFile(a, &feats, &fidx, &vecs, &vidx, upd.items, 1, 1, true, &kept);

    const f = feats.rows.items[0];
    try std.testing.expectEqualStrings("1", f.attr(4).?); // BOYSHP survives the update
    try std.testing.expectEqualStrings("29999", f.attr(133).?); // SCAMIN survives
    try std.testing.expectEqualStrings("Lighted Buoy 9", f.attr(116).?); // OBJNAM updated
    try std.testing.expectEqualStrings("1", f.attr(149).?); // STATUS added
    try std.testing.expectEqual(@as(?[]const u8, null), f.attr(75)); // COLOUR DEL'd
}

test "mergeNatf appends national attrs, ATTF wins on code overlap" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // ATTF: OBJNAM(116)="Pier A", DRVAL1(87)="x" — each ATTL(2 LE)+ATVL+UT.
    const attf_bytes = [_]u8{ 116, 0 } ++ "Pier A".* ++ [_]u8{iso.UT} ++ [_]u8{ 87, 0 } ++ "x".* ++ [_]u8{iso.UT};
    // NATF: NOBJNM(301=0x012D)="Muelle A", and OBJNAM(116) again to prove ATTF wins.
    const natf_bytes = [_]u8{ 0x2D, 0x01 } ++ "Muelle A".* ++ [_]u8{iso.UT} ++ [_]u8{ 116, 0 } ++ "LOSE".* ++ [_]u8{iso.UT};
    const attf = try parseATTF(a, &attf_bytes);
    const merged = try mergeNatf(a, attf, &natf_bytes);
    const f = Feature{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 0, .attrs = merged };
    try std.testing.expectEqual(@as(usize, 3), merged.len); // no duplicate 116
    try std.testing.expectEqualStrings("Pier A", f.attr(116).?); // ATTF wins
    try std.testing.expectEqualStrings("x", f.attr(87).?);
    try std.testing.expectEqualStrings("Muelle A", f.attr(301).?); // NATF national name
}

test "parseATTF drops an empty ATVL (matches oracle valueEnd > offset)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // OBJNAM(116)="" (UT right after the code), DRVAL1(87)="5" — the empty value is
    // dropped, so only DRVAL1 survives and attr(116) is absent (not present-but-empty).
    const bytes = [_]u8{ 116, 0, iso.UT } ++ [_]u8{ 87, 0 } ++ "5".* ++ [_]u8{iso.UT};
    const attrs = try parseATTF(a, &bytes);
    try std.testing.expectEqual(@as(usize, 1), attrs.len);
    const f = Feature{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 0, .attrs = attrs };
    try std.testing.expectEqual(@as(?[]const u8, null), f.attr(116));
    try std.testing.expectEqualStrings("5", f.attr(87).?);
}

test "an attribute with no value is unknown, and an update can make it so" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // VALSOU (179) and OBJNAM (116) have no value, DRVAL1 (87) has one.
    const attf = [_]u8{ 179, 0, iso.UT, 87, 0, '5', iso.UT, 116, 0, iso.UT };
    // NATF at lexical level 2: NOBJNM (301) has no value, NINFOM (300) has "a".
    const natf = [_]u8{ 0x2D, 1, iso.UT, 0, 0x2C, 1, 'a', 0, iso.UT, 0 };
    var f = Feature{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 0 };
    f.attrs = try mergeNatf(a, try parseATTF(a, &attf), &natf);
    f.unknown = try unknownAttrs(a, .{ &attf, &natf }, f.attrs);
    try std.testing.expectEqualSlices(u16, &.{ 179, 116, 301 }, f.unknown);
    try std.testing.expectEqualStrings("a", f.attr(300).?);

    // The update gives VALSOU a value, takes the value of DRVAL1, deletes
    // OBJNAM, and says nothing about NOBJNM.
    const update = [_]u8{ 179, 0, '7', iso.UT, 87, 0, iso.UT, 116, 0, 0x7F, iso.UT };
    try applyAttrs(a, &f, &update, null);
    try std.testing.expectEqualSlices(u16, &.{ 301, 87 }, f.unknown);
    try std.testing.expectEqualStrings("7", f.attr(179).?);
    try std.testing.expect(f.attr(87) == null and f.attr(116) == null);
}

test "parseATTF drops an S-57 DEL (0x7F) attribute-delete marker" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // An update writes SECTR1(136)=DEL to REMOVE the sector bearing (a light demoted from
    // sectored). The lone 0x7F must drop like an empty ATVL — storing it made the S-101
    // framework build a malformed ScaledDecimal{Value=nil} and crash the rule (QUESMRK1
    // on US4VA1DE/US5VA1QV). SECTR2(137)="90" survives to prove only the DEL-valued
    // attribute is removed.
    const bytes = [_]u8{ 136, 0, 0x7f, iso.UT } ++ [_]u8{ 137, 0 } ++ "90".* ++ [_]u8{iso.UT};
    const attrs = try parseATTF(a, &bytes);
    try std.testing.expectEqual(@as(usize, 1), attrs.len);
    const f = Feature{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 75, .attrs = attrs };
    try std.testing.expectEqual(@as(?[]const u8, null), f.attr(136)); // deleted
    try std.testing.expectEqualStrings("90", f.attr(137).?);
    try std.testing.expect(isDelMarker("\x7f"));
    try std.testing.expect(isDelMarker("\x7f\x7f"));
    try std.testing.expect(!isDelMarker(""));
    try std.testing.expect(!isDelMarker("90"));
    // Lexical level 2 spells the delete character (0/0)(7/15).
    try std.testing.expect(isDelMarker("\x00\x7f"));
    try std.testing.expect(isDelMarker("\x00\x7f\x00\x7f"));
    try std.testing.expect(!isDelMarker("\x00"));
    try std.testing.expect(!isDelMarker("\x00\x7fA"));
    try std.testing.expect(!isDelMarker("\x00A"));

    // Through a real level-2 field, where the terminator is two bytes as well.
    // The value the field scan produces includes the terminator's other half,
    // so a check written against the bare character alone never matches the
    // bytes of an update file. Both byte orders the spec leaves open are
    // exercised: NUL first, and least significant byte first.
    const nul_first = [_]u8{ 45, 1, 0x00, 0x7f, 0x00, iso.UT } ++ [_]u8{ 137, 0 } ++ "90".* ++ [_]u8{iso.UT};
    const kept_nf = try parseAttrsKeepDel(a, &nul_first);
    try std.testing.expectEqual(@as(usize, 2), kept_nf.len);
    try std.testing.expect(isDelMarker(kept_nf[0].value));
    try std.testing.expect(!isDelMarker(kept_nf[1].value));

    const lsb_first = [_]u8{ 45, 1, 0x7f, 0x00, iso.UT, 0x00 } ++ [_]u8{ 137, 0 } ++ "90".* ++ [_]u8{iso.UT};
    const kept_lf = try parseAttrsKeepDel(a, &lsb_first);
    try std.testing.expect(isDelMarker(kept_lf[0].value));

    // The tombstone still has to be distinguishable from a level-2 name, so a
    // value that merely ends in a NUL is not one.
    try std.testing.expect(!isDelMarker("\x00A\x00"));
}

test "attrFloat / parseFloatOpt trim full ASCII whitespace (oracle TrimSpace)" {
    // Tab/newline-padded numerics parse (the oracle TrimSpace-es before ParseFloat).
    const attrs = [_]Attr{.{ .code = 87, .value = "\t 12.5 \n" }};
    const f = Feature{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 0, .attrs = &attrs };
    try std.testing.expectEqual(@as(?f64, 12.5), f.attrFloat(87));
    try std.testing.expectEqual(@as(?f64, 3.0), parseFloatOpt("\t3\r"));
    try std.testing.expectEqual(@as(?f64, null), parseFloatOpt(" \t\n")); // all-whitespace -> null
}

test "featureQuapos majority-of-drawn-edges aggregate" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Three edges: two low-accuracy (QUAPOS 4 = approximate), one surveyed (1).
    const vectors = try a.alloc(VectorRecord, 3);
    vectors[0] = .{ .rcnm = RCNM_VE, .rcid = 10, .points = &.{}, .soundings = &.{}, .quapos = 4 };
    vectors[1] = .{ .rcnm = RCNM_VE, .rcid = 11, .points = &.{}, .soundings = &.{}, .quapos = 1 };
    vectors[2] = .{ .rcnm = RCNM_VE, .rcid = 12, .points = &.{}, .soundings = &.{}, .quapos = 4 };

    var edges = std.AutoHashMap(u32, usize).init(a);
    try edges.put(10, 0);
    try edges.put(11, 1);
    try edges.put(12, 2);

    var cell = Cell{
        .params = .{},
        .vectors = vectors,
        .features = &.{},
        .nodes = std.AutoHashMap(u64, LonLat).init(a),
        .edges = edges,
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();

    // 2 of 3 drawn edges low-accuracy -> majority -> returns the low value.
    const refs = [_]SpatialRef{
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 10 }, .ornt = 1 },
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 11 }, .ornt = 1 },
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 12 }, .ornt = 1 },
    };
    const f = Feature{ .rcnm = 100, .rcid = 1, .prim = 2, .objl = 30, .refs = &refs };
    try std.testing.expectEqual(@as(i32, 4), cell.featureQuapos(f));

    // Masking the low-accuracy edge 10 drops it: drawn edges 11(q=1),12(q=4) ->
    // 1 of 2 low -> not a majority -> 0 (drawn solid).
    const refs2 = [_]SpatialRef{
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 10 }, .ornt = 1, .mask = 1 },
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 11 }, .ornt = 1 },
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 12 }, .ornt = 1 },
    };
    const f2 = Feature{ .rcnm = 100, .rcid = 2, .prim = 2, .objl = 30, .refs = &refs2 };
    try std.testing.expectEqual(@as(i32, 0), cell.featureQuapos(f2));
}

test "pointGeometry RCID fallback prefers the isolated node (oracle getNode order)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // RCID 7 exists as BOTH a connected (VC) and an isolated (VI) node, at different
    // coordinates — so the fallback's node-type priority is observable.
    var nodes = std.AutoHashMap(u64, LonLat).init(a);
    try nodes.put((@as(u64, RCNM_VC) << 32) | 7, LonLat.init(1, 10)); // connected
    try nodes.put((@as(u64, RCNM_VI) << 32) | 7, LonLat.init(2, 20)); // isolated
    var cell = Cell{
        .params = .{},
        .vectors = &.{},
        .features = &.{},
        .nodes = nodes,
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();

    // Pointer RCNM is unknown (0) -> the exact (RCNM,RCID) match misses and the
    // fallback runs; it must pick the ISOLATED node (2,20), matching the oracle.
    const refs = [_]SpatialRef{.{ .name = .{ .rcnm = 0, .rcid = 7 }, .ornt = 1 }};
    const f = Feature{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 0, .refs = &refs };
    const p = cell.pointGeometry(f).?;
    try std.testing.expectEqual(@as(f64, 2), p.lon());
    try std.testing.expectEqual(@as(f64, 20), p.lat());
}

test "areaGeometryParts reassembles an out-of-order FSPT ring (endpoint index)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Triangle A(0,0) B(10,0) C(5,10) as connected nodes; three boundary edges
    // A->B (10), B->C (11), C->A (12).
    var nodes = std.AutoHashMap(u64, LonLat).init(a);
    try nodes.put((@as(u64, RCNM_VC) << 32) | 1, LonLat.init(0, 0));
    try nodes.put((@as(u64, RCNM_VC) << 32) | 2, LonLat.init(10, 0));
    try nodes.put((@as(u64, RCNM_VC) << 32) | 3, LonLat.init(5, 10));
    const vecs = try a.alloc(VectorRecord, 3);
    vecs[0] = .{ .rcnm = RCNM_VE, .rcid = 10, .points = &.{}, .soundings = &.{}, .begin_node = 1, .end_node = 2 };
    vecs[1] = .{ .rcnm = RCNM_VE, .rcid = 11, .points = &.{}, .soundings = &.{}, .begin_node = 2, .end_node = 3 };
    vecs[2] = .{ .rcnm = RCNM_VE, .rcid = 12, .points = &.{}, .soundings = &.{}, .begin_node = 3, .end_node = 1 };
    var edges = std.AutoHashMap(u32, usize).init(a);
    try edges.put(10, 0);
    try edges.put(11, 1);
    try edges.put(12, 2);
    var cell = Cell{
        .params = .{},
        .vectors = vecs,
        .features = &.{},
        .nodes = nodes,
        .edges = edges,
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();

    // FSPT refs in a SCRAMBLED (non-connected) order: 10, 12, 11.
    const refs = [_]SpatialRef{
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 10 }, .ornt = 1 },
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 12 }, .ornt = 1 },
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 11 }, .ornt = 1 },
    };
    const f = Feature{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 42, .refs = &refs };

    // Endpoint-index assembly stitches it back into ONE closed ring (A,B,C,A).
    const ap = try cell.areaGeometryParts(a, f);
    try std.testing.expectEqual(@as(usize, 1), ap.len);
    try std.testing.expectEqual(@as(usize, 4), ap[0].len);
    try std.testing.expect(ap[0][0].lon_e7 == ap[0][3].lon_e7 and ap[0][0].lat_e7 == ap[0][3].lat_e7);

    // The FSPT-order walk fragments the same input into multiple parts.
    const lp = try cell.lineGeometryParts(a, f);
    try std.testing.expect(lp.len > 1);
}

test "drawableLineParts drops MASK/USAG edges and breaks the chain" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();

    // Three collinear edges that join tail-to-head into one chain (0,0)->(3,0).
    const vectors = try aa.alloc(VectorRecord, 3);
    vectors[0] = .{ .rcnm = RCNM_VE, .rcid = 10, .points = try aa.dupe(LonLat, &.{ LonLat.init(0, 0), LonLat.init(1, 0) }), .soundings = &.{} };
    vectors[1] = .{ .rcnm = RCNM_VE, .rcid = 11, .points = try aa.dupe(LonLat, &.{ LonLat.init(1, 0), LonLat.init(2, 0) }), .soundings = &.{} };
    vectors[2] = .{ .rcnm = RCNM_VE, .rcid = 12, .points = try aa.dupe(LonLat, &.{ LonLat.init(2, 0), LonLat.init(3, 0) }), .soundings = &.{} };

    var edges = std.AutoHashMap(u32, usize).init(aa);
    try edges.put(10, 0);
    try edges.put(11, 1);
    try edges.put(12, 2);

    var cell = Cell{
        .params = .{},
        .vectors = vectors,
        .features = &.{},
        .nodes = std.AutoHashMap(u64, LonLat).init(aa),
        .edges = edges,
        .sounding_vecs = std.AutoHashMap(u64, usize).init(aa),
        .arena = std.heap.ArenaAllocator.init(a),
    };
    defer cell.arena.deinit();

    // No mask info -> full geometry; gate is false, drawable == full (one chain).
    const refs_full = [_]SpatialRef{
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 10 }, .ornt = 1 },
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 11 }, .ornt = 1 },
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 12 }, .ornt = 1 },
    };
    const f_full = Feature{ .rcnm = 100, .rcid = 1, .prim = 2, .objl = 30, .refs = &refs_full };
    try std.testing.expect(!hasBoundaryMaskInfo(f_full));
    try std.testing.expectEqual(@as(usize, 1), (try cell.lineGeometryParts(aa, f_full)).len);
    try std.testing.expectEqual(@as(usize, 1), (try cell.drawableLineParts(aa, f_full)).len);

    // Mask the middle edge: fill still one ring, drawn boundary splits into two parts
    // with the masked segment removed.
    const refs_masked = [_]SpatialRef{
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 10 }, .ornt = 1 },
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 11 }, .ornt = 1, .mask = 1 },
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 12 }, .ornt = 1 },
    };
    const f_masked = Feature{ .rcnm = 100, .rcid = 2, .prim = 2, .objl = 30, .refs = &refs_masked };
    try std.testing.expect(hasBoundaryMaskInfo(f_masked));
    try std.testing.expectEqual(@as(usize, 1), (try cell.lineGeometryParts(aa, f_masked)).len); // fill untouched
    const drawn = try cell.drawableLineParts(aa, f_masked);
    try std.testing.expectEqual(@as(usize, 2), drawn.len);
    try std.testing.expectEqual(@as(usize, 2), drawn[0].len); // (0,0)-(1,0)
    try std.testing.expectEqual(@as(usize, 2), drawn[1].len); // (2,0)-(3,0)

    // USAG==3 (data-limit) is dropped the same way.
    const refs_usag = [_]SpatialRef{
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 10 }, .ornt = 1 },
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 11 }, .ornt = 1, .usag = 3 },
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 12 }, .ornt = 1 },
    };
    const f_usag = Feature{ .rcnm = 100, .rcid = 3, .prim = 2, .objl = 30, .refs = &refs_usag };
    try std.testing.expectEqual(@as(usize, 2), (try cell.drawableLineParts(aa, f_usag)).len);
}

test "drawableLineParts: derived coast masking drops coast-coincident area edges" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();

    // Three collinear edges joining (0,0)->(3,0); edge 11 is the coast edge.
    const vectors = try aa.alloc(VectorRecord, 3);
    vectors[0] = .{ .rcnm = RCNM_VE, .rcid = 10, .points = try aa.dupe(LonLat, &.{ LonLat.init(0, 0), LonLat.init(1, 0) }), .soundings = &.{} };
    vectors[1] = .{ .rcnm = RCNM_VE, .rcid = 11, .points = try aa.dupe(LonLat, &.{ LonLat.init(1, 0), LonLat.init(2, 0) }), .soundings = &.{} };
    vectors[2] = .{ .rcnm = RCNM_VE, .rcid = 12, .points = try aa.dupe(LonLat, &.{ LonLat.init(2, 0), LonLat.init(3, 0) }), .soundings = &.{} };
    var edges = std.AutoHashMap(u32, usize).init(aa);
    try edges.put(10, 0);
    try edges.put(11, 1);
    try edges.put(12, 2);

    var coast: std.AutoHashMapUnmanaged(u32, void) = .{};
    try coast.put(aa, 11, {}); // edge 11 belongs to a COALNE/LNDARE/SLCONS feature

    var cell = Cell{
        .params = .{},
        .vectors = vectors,
        .features = &.{},
        .nodes = std.AutoHashMap(u64, LonLat).init(aa),
        .edges = edges,
        .sounding_vecs = std.AutoHashMap(u64, usize).init(aa),
        .coast_edges = coast,
        .arena = std.heap.ArenaAllocator.init(a),
    };
    defer cell.arena.deinit();

    const refs = [_]SpatialRef{
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 10 }, .ornt = 1 },
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 11 }, .ornt = 1 },
        .{ .name = .{ .rcnm = RCNM_VE, .rcid = 12 }, .ornt = 1 },
    };

    // Non-coast-definer AREA (DEPARE, objl 42, prim 3): the shared coast edge 11 is
    // dropped from the DRAWN boundary -> two parts; fill ring stays whole.
    const f_area = Feature{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 42, .refs = &refs };
    try std.testing.expect(cell.needsDrawableBoundary(f_area)); // no MASK flags, but coast-coincident
    try std.testing.expectEqual(@as(usize, 1), (try cell.lineGeometryParts(aa, f_area)).len); // fill untouched
    try std.testing.expectEqual(@as(usize, 2), (try cell.drawableLineParts(aa, f_area)).len);

    // A coast-definer AREA (LNDARE, objl 71) is exempt: it draws its own coast -> one chain.
    const f_lndare = Feature{ .rcnm = 100, .rcid = 2, .prim = 3, .objl = 71, .refs = &refs };
    try std.testing.expect(!cell.needsDrawableBoundary(f_lndare));
    try std.testing.expectEqual(@as(usize, 1), (try cell.drawableLineParts(aa, f_lndare)).len);

    // A LINE feature (prim 2) is never coast-masked -> one chain.
    const f_line = Feature{ .rcnm = 100, .rcid = 3, .prim = 2, .objl = 42, .refs = &refs };
    try std.testing.expect(!cell.needsDrawableBoundary(f_line));
    try std.testing.expectEqual(@as(usize, 1), (try cell.drawableLineParts(aa, f_line)).len);
}

test "parse SG2D coordinates to lon/lat" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    // Two points: (lat 38.9784000, lon -76.4820000) at COMF 1e7.
    var data: [16]u8 = undefined;
    std.mem.writeInt(i32, data[0..4], @as(i32, @intFromFloat(38.9784 * 1e7)), .little);
    std.mem.writeInt(i32, data[4..8], @as(i32, @intFromFloat(-76.4820 * 1e7)), .little);
    std.mem.writeInt(i32, data[8..12], @as(i32, @intFromFloat(39.0 * 1e7)), .little);
    std.mem.writeInt(i32, data[12..16], @as(i32, @intFromFloat(-76.5 * 1e7)), .little);
    const pts = try parseSG2D(arena.allocator(), &data, 1e7);
    try std.testing.expectEqual(@as(usize, 2), pts.len);
    try std.testing.expectApproxEqAbs(@as(f64, 38.9784), pts[0].lat(), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, -76.4820), pts[0].lon(), 1e-6);
}

test "pointInRings: inside, outside, and inside a hole" {
    // A 0..10 square (outer) with a 4..6 square hole.
    const outer = [_]LonLat{ LonLat.init(0, 0), LonLat.init(10, 0), LonLat.init(10, 10), LonLat.init(0, 10) };
    const hole = [_]LonLat{ LonLat.init(4, 4), LonLat.init(6, 4), LonLat.init(6, 6), LonLat.init(4, 6) };
    const rings = [_][]const LonLat{ outer[0..], hole[0..] };
    try std.testing.expect(pointInRings(&rings, 1, 1)); // inside outer, outside hole
    try std.testing.expect(!pointInRings(&rings, 5, 5)); // inside the hole -> outside
    try std.testing.expect(!pointInRings(&rings, 20, 20)); // far outside
    // A lone ring with no hole.
    const just_outer = [_][]const LonLat{outer[0..]};
    try std.testing.expect(pointInRings(&just_outer, 5, 5));
}

test {
    _ = iso8211;
    _ = decode;
    _ = write;
    _ = describe;
}

test "a catalogue entry naming a file outside the exchange set is dropped" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // CATD subfields: RCNM+RCID+FILE, LNAM, IMPL+SLAT, WLON, NLAT, ELON.
    // chart.addPathCell opens whatever FILE holds, so a traversing name is
    // refused at decode.
    const esc = "CD1..\\..\\..\\etc\\shadow.000" ++ [_]u8{0x1f} ++ "long" ++ [_]u8{0x1f} ++
        "x" ++ [_]u8{0x1f} ++ "BIN0" ++ [_]u8{0x1f} ++ "0" ++ [_]u8{0x1f} ++ "0" ++ [_]u8{0x1f} ++ "0";
    try std.testing.expect(decodeCATD(a, esc) == null);

    const abs = "CD1/etc/shadow.000" ++ [_]u8{0x1f} ++ "long" ++ [_]u8{0x1f} ++
        "x" ++ [_]u8{0x1f} ++ "BIN0" ++ [_]u8{0x1f} ++ "0" ++ [_]u8{0x1f} ++ "0" ++ [_]u8{0x1f} ++ "0";
    try std.testing.expect(decodeCATD(a, abs) == null);

    // The shape a real catalogue uses still decodes.
    const ok = "CD1ENC_ROOT/US5MD12M/US5MD12M.000" ++ [_]u8{0x1f} ++ "long" ++ [_]u8{0x1f} ++
        "x" ++ [_]u8{0x1f} ++ "BIN0" ++ [_]u8{0x1f} ++ "0" ++ [_]u8{0x1f} ++ "0" ++ [_]u8{0x1f} ++ "0";
    const e = decodeCATD(a, ok).?;
    try std.testing.expectEqualStrings("ENC_ROOT/US5MD12M/US5MD12M.000", e.path);
    try std.testing.expectEqualStrings("US5MD12M", e.stem);
    try std.testing.expect(e.is_cell);

    // The CRC the catalogue gives for the file (S-57 Part 3 3.4).
    try std.testing.expectEqual(@as(?u32, 0x1A2B3C4D), catalogCrc("1A2B3C4D"));
    try std.testing.expectEqual(@as(?u32, 0x1A2B3C4D), catalogCrc(" 1a2b3c4d "));
    try std.testing.expectEqual(@as(?u32, null), catalogCrc("")); // producers may omit it
    try std.testing.expectEqual(@as(?u32, null), catalogCrc("1A2B"));
    try std.testing.expectEqual(@as(?u32, null), catalogCrc("ZZZZZZZZ"));

    try std.testing.expect(safeCatalogPath("ENC_ROOT/A/B.000"));
    try std.testing.expect(safeCatalogPath("..a/B.000"));
    try std.testing.expect(!safeCatalogPath("../B.000"));
    try std.testing.expect(!safeCatalogPath("A/../../B.000"));
    try std.testing.expect(!safeCatalogPath(""));
}

test "a spatial MODIFY carrying ATTV updates QUAPOS" {
    // A resurvey downgrading a stretch of coastline ships VRID{RUIN=modify}
    // with ATTV{QUAPOS=4} and no coordinates. S-57 8.4.3.2 a replaces the
    // value on the target record. Keeping the base value drew an approximate
    // position as a confident solid line.
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    // VRID: RCNM=130(VE) RCID=4471 RVER RUIN
    const vrid_base = [_]u8{ 130, 0x77, 0x11, 0, 0, 1, 0, 1 }; // RUIN=insert
    const vrid_mod = [_]u8{ 130, 0x77, 0x11, 0, 0, 2, 0, 3 }; // RUIN=modify
    const attv_base = [_]u8{ 146, 1 } ++ "1".* ++ [_]u8{iso.UT}; // QUAPOS(402)=1 surveyed
    const attv_mod = [_]u8{ 146, 1 } ++ "4".* ++ [_]u8{iso.UT}; // QUAPOS(402)=4 approximate

    var base = std.ArrayList(u8).empty;
    defer base.deinit(gpa);
    try iso.writeRecord(gpa, &base, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &base, 'D', &.{ .{ .tag = "VRID", .data = &vrid_base }, .{ .tag = "ATTV", .data = &attv_base } });
    var upd = std.ArrayList(u8).empty;
    defer upd.deinit(gpa);
    try iso.writeRecord(gpa, &upd, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &upd, 'D', &.{ .{ .tag = "VRID", .data = &vrid_mod }, .{ .tag = "ATTV", .data = &attv_mod } });

    var feats: Records(Feature) = .{};
    var fidx = std.AutoHashMap(u64, usize).init(gpa);
    defer fidx.deinit();
    var vecs: Records(VectorRecord) = .{};
    var vidx = std.AutoHashMap(u64, usize).init(gpa);
    defer vidx.deinit();
    var kept = std.AutoHashMap(u64, void).init(gpa);
    defer kept.deinit();

    try mergeFile(a, &feats, &fidx, &vecs, &vidx, base.items, 1, 1, false, &kept);
    try std.testing.expectEqual(@as(i32, 1), vecs.rows.items[0].quapos);

    try mergeFile(a, &feats, &fidx, &vecs, &vidx, upd.items, 1, 1, true, &kept);
    try std.testing.expectEqual(@as(i32, 4), vecs.rows.items[0].quapos);

    // An update with no ATTV leaves the value alone.
    var upd2 = std.ArrayList(u8).empty;
    defer upd2.deinit(gpa);
    const vrid_mod2 = [_]u8{ 130, 0x77, 0x11, 0, 0, 3, 0, 3 };
    try iso.writeRecord(gpa, &upd2, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &upd2, 'D', &.{.{ .tag = "VRID", .data = &vrid_mod2 }});
    try mergeFile(a, &feats, &fidx, &vecs, &vidx, upd2.items, 1, 1, true, &kept);
    try std.testing.expectEqual(@as(i32, 4), vecs.rows.items[0].quapos);

    // An ATTV holding only POSACC(401) revises positional accuracy and omits
    // QUAPOS, so the approximate reading survives.
    var upd3 = std.ArrayList(u8).empty;
    defer upd3.deinit(gpa);
    const vrid_mod3 = [_]u8{ 130, 0x77, 0x11, 0, 0, 4, 0, 3 };
    const attv_posacc = [_]u8{ 145, 1 } ++ "10".* ++ [_]u8{iso.UT};
    try iso.writeRecord(gpa, &upd3, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &upd3, 'D', &.{ .{ .tag = "VRID", .data = &vrid_mod3 }, .{ .tag = "ATTV", .data = &attv_posacc } });
    try mergeFile(a, &feats, &fidx, &vecs, &vidx, upd3.items, 1, 1, true, &kept);
    try std.testing.expectEqual(@as(i32, 4), vecs.rows.items[0].quapos);

    // QUAPOS with the DEL tombstone removes the attribute. An absent QUAPOS
    // reads as 0, the same as a record that never had one.
    var upd4 = std.ArrayList(u8).empty;
    defer upd4.deinit(gpa);
    const vrid_mod4 = [_]u8{ 130, 0x77, 0x11, 0, 0, 5, 0, 3 };
    const attv_del = [_]u8{ 146, 1, 0x7f, iso.UT };
    try iso.writeRecord(gpa, &upd4, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &upd4, 'D', &.{ .{ .tag = "VRID", .data = &vrid_mod4 }, .{ .tag = "ATTV", .data = &attv_del } });
    try mergeFile(a, &feats, &fidx, &vecs, &vidx, upd4.items, 1, 1, true, &kept);
    try std.testing.expectEqual(@as(i32, 0), vecs.rows.items[0].quapos);
}

test "a broken update stops the chain and keeps the cell" {
    // s101.source.read sets the policy for the read: an ENC applied
    // through update 3 is a chart. The parse dropped the whole cell instead,
    // base included, when a later update failed to merge.
    const gpa = std.testing.allocator;

    // FRID: RCNM=100 RCID=9 PRIM=1 GRUP=2 OBJL=17(BOYLAT) RVER RUIN
    const frid_base = [_]u8{ 100, 9, 0, 0, 0, 1, 2, 17, 0, 1, 0, 1 }; // insert
    const frid_mod = [_]u8{ 100, 9, 0, 0, 0, 1, 2, 17, 0, 2, 0, 3 }; // modify
    const frid_ghost = [_]u8{ 100, 77, 0, 0, 0, 1, 2, 17, 0, 2, 0, 3 }; // modify a record that is absent
    const attf_base = [_]u8{ 116, 0 } ++ "Base".* ++ [_]u8{iso.UT}; // OBJNAM
    const attf_upd = [_]u8{ 116, 0 } ++ "Update one".* ++ [_]u8{iso.UT};

    var base = std.ArrayList(u8).empty;
    defer base.deinit(gpa);
    try iso.writeRecord(gpa, &base, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &base, 'D', &.{ .{ .tag = "FRID", .data = &frid_base }, .{ .tag = "ATTF", .data = &attf_base } });

    var up1 = std.ArrayList(u8).empty;
    defer up1.deinit(gpa);
    try iso.writeRecord(gpa, &up1, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &up1, 'D', &.{ .{ .tag = "FRID", .data = &frid_mod }, .{ .tag = "ATTF", .data = &attf_upd } });

    var up2 = std.ArrayList(u8).empty;
    defer up2.deinit(gpa);
    try iso.writeRecord(gpa, &up2, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &up2, 'D', &.{.{ .tag = "FRID", .data = &frid_ghost }});

    var cell = try parseCellWithUpdates(gpa, base.items, &.{ up1.items, up2.items });
    defer cell.deinit();

    try std.testing.expectEqual(@as(usize, 1), cell.updates_applied);
    try std.testing.expectEqual(@as(usize, 1), cell.features.len);
    var name: []const u8 = "";
    for (cell.features[0].attrs) |at| if (at.code == 116) {
        name = at.value;
    };
    try std.testing.expectEqualStrings("Update one", name);

    // The whole chain applies when every file merges.
    var ok = try parseCellWithUpdates(gpa, base.items, &.{up1.items});
    defer ok.deinit();
    try std.testing.expectEqual(@as(usize, 1), ok.updates_applied);
}

test "an object that stays keeps its place when an update deletes it" {
    const gpa = std.testing.allocator;
    const File = struct {
        bytes: std.ArrayList(u8) = .empty,

        const Rec = struct { vector: ?[2]u8 = null, feature: ?u8 = null, ruin: u8 = 1, at: ?i32 = null, ends: ?[2]u8 = null, to: ?[2]u8 = null };

        fn of(recs: []const Rec) !@This() {
            var f: @This() = .{};
            const g = std.testing.allocator;
            errdefer f.bytes.deinit(g);
            try iso.writeRecord(g, &f.bytes, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
            for (recs) |r| {
                var fields = std.ArrayList(iso.Field).empty;
                defer fields.deinit(g);
                const id = r.vector orelse [2]u8{ 100, r.feature.? };
                const vrid = [_]u8{ id[0], id[1], 0, 0, 0, 1, 0, r.ruin };
                const frid = [_]u8{ 100, id[1], 0, 0, 0, 1, 2, 86, 0, 1, 0, r.ruin }; // OBSTRN
                try fields.append(g, if (r.vector != null) .{ .tag = "VRID", .data = &vrid } else .{ .tag = "FRID", .data = &frid });
                var sg: [8]u8 = undefined;
                if (r.at) |v| {
                    std.mem.writeInt(i32, sg[0..4], v, .little);
                    std.mem.writeInt(i32, sg[4..8], v, .little);
                    try fields.append(g, .{ .tag = "SG2D", .data = &sg });
                }
                var vrpt: [18]u8 = undefined;
                if (r.ends) |e| {
                    vrpt = .{ RCNM_VC, e[0], 0, 0, 0, 255, 255, 1, 255, RCNM_VC, e[1], 0, 0, 0, 255, 255, 2, 255 };
                    try fields.append(g, .{ .tag = "VRPT", .data = &vrpt });
                }
                var fspt: [8]u8 = undefined;
                if (r.to) |n| {
                    fspt = .{ n[0], n[1], 0, 0, 0, 255, 255, 255 };
                    try fields.append(g, .{ .tag = "FSPT", .data = &fspt });
                }
                try iso.writeRecord(g, &f.bytes, 'D', fields.items);
            }
            return f;
        }
    };
    const VI = RCNM_VI;
    const VC = RCNM_VC;
    const VE = RCNM_VE;
    // Isolated node 1 and connected node 1 are two places. A danger is on the first.
    // Feature 2 has edge 5, from connected node 1 to 2. Edge 6 belongs to nothing.
    var base = try File.of(&.{
        .{ .vector = .{ VI, 1 }, .at = 100 },
        .{ .vector = .{ VC, 1 }, .at = 900 },
        .{ .vector = .{ VC, 2 }, .at = 950 },
        .{ .vector = .{ VC, 3 }, .at = 970 },
        .{ .vector = .{ VE, 5 }, .ends = .{ 1, 2 } },
        .{ .vector = .{ VE, 6 }, .ends = .{ 2, 3 } },
        .{ .feature = 1, .to = .{ VI, 1 } },
        .{ .feature = 2, .to = .{ VE, 5 } },
    });
    defer base.bytes.deinit(gpa);

    const Case = struct { ups: []const []const File.Rec, results: []const UpdateResult, vectors: usize, features: usize = 2, at: ?f64 = null };
    const cases = [_]Case{
        // The object stays, and so does the record that it has. An edge keeps its end.
        .{ .ups = &.{&.{.{ .vector = .{ VI, 1 }, .ruin = 2 }}}, .results = &.{.applied}, .vectors = 6, .at = 100 },
        .{ .ups = &.{&.{ .{ .vector = .{ VE, 5 }, .ruin = 2 }, .{ .vector = .{ VC, 1 }, .ruin = 2 } }}, .results = &.{.applied}, .vectors = 6, .at = 100 },
        .{ .ups = &.{&.{.{ .vector = .{ VC, 2 }, .ruin = 2 }}}, .results = &.{.applied}, .vectors = 6, .at = 100 },
        // The object goes too, in this order or in the other one.
        .{ .ups = &.{&.{ .{ .vector = .{ VI, 1 }, .ruin = 2 }, .{ .feature = 1, .ruin = 2 } }}, .results = &.{.applied}, .vectors = 5, .features = 1 },
        .{ .ups = &.{&.{ .{ .feature = 1, .ruin = 2 }, .{ .vector = .{ VI, 1 }, .ruin = 2 } }}, .results = &.{.applied}, .vectors = 5, .features = 1 },
        // The object gets another place, or the place comes back.
        .{ .ups = &.{&.{ .{ .vector = .{ VI, 1 }, .ruin = 2 }, .{ .feature = 1, .ruin = 3, .to = .{ VC, 2 } } }}, .results = &.{.applied}, .vectors = 5, .at = 950 },
        .{ .ups = &.{&.{ .{ .vector = .{ VI, 1 }, .ruin = 2 }, .{ .vector = .{ VI, 1 }, .at = 120 } }}, .results = &.{.applied}, .vectors = 6, .at = 120 },
        // A later update uses the number for another place. The object does not go there.
        .{ .ups = &.{ &.{.{ .vector = .{ VI, 1 }, .ruin = 2 }}, &.{.{ .vector = .{ VI, 1 }, .at = 500 }} }, .results = &.{ .applied, .damaged }, .vectors = 6, .at = 100 },
        .{ .ups = &.{ &.{.{ .vector = .{ VC, 2 }, .ruin = 2 }}, &.{.{ .vector = .{ VC, 2 }, .at = 500 }} }, .results = &.{ .applied, .damaged }, .vectors = 6, .at = 100 },
        // It may use it when the object goes, or when the update gives the object its place.
        .{ .ups = &.{ &.{.{ .vector = .{ VI, 1 }, .ruin = 2 }}, &.{ .{ .vector = .{ VI, 1 }, .at = 500 }, .{ .feature = 1, .ruin = 2 } } }, .results = &.{ .applied, .applied }, .vectors = 6, .features = 1 },
        .{ .ups = &.{ &.{.{ .vector = .{ VI, 1 }, .ruin = 2 }}, &.{ .{ .vector = .{ VI, 1 }, .at = 500 }, .{ .feature = 1, .ruin = 3, .to = .{ VI, 1 } } } }, .results = &.{ .applied, .applied }, .vectors = 6, .at = 500 },
        // An update that fails takes its deletions back.
        .{ .ups = &.{&.{ .{ .vector = .{ VI, 1 }, .ruin = 2 }, .{ .feature = 9, .ruin = 3 } }}, .results = &.{.damaged}, .vectors = 6, .at = 100 },
    };
    for (cases) |c| {
        var files: [2]File = undefined;
        var ups: [2][]const u8 = undefined;
        var n: usize = 0;
        defer for (files[0..n]) |*f| f.bytes.deinit(gpa);
        for (c.ups) |recs| {
            files[n] = try File.of(recs);
            ups[n] = files[n].bytes.items;
            n += 1;
        }
        var results: [2]UpdateResult = undefined;
        var cell = try parseCellResults(gpa, base.bytes.items, ups[0..n], results[0..n]);
        defer cell.deinit();
        try std.testing.expectEqualSlices(UpdateResult, c.results, results[0..n]);
        try std.testing.expectEqual(c.vectors, cell.vectors.len);
        try std.testing.expectEqual(c.features, cell.features.len);
        // The coordinates of the files are in their own units.
        if (c.at) |at| try std.testing.expectApproxEqAbs(at, cell.pointGeometry(cell.features[0]).?.lat() * @as(f64, @floatFromInt(cell.params.comf)), 1e-3);
    }
}

test "a point whose node is absent does not go to the other node with its number" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var nodes = std.AutoHashMap(u64, LonLat).init(a);
    try nodes.put(vkey.of(RCNM_VC, 7), LonLat.init(1, 10));
    var quapos: @FieldType(Cell, "node_quapos") = .{};
    try quapos.put(a, vkey.of(RCNM_VC, 7), 4);
    const cell = Cell{
        .params = .{},
        .vectors = &.{},
        .features = &.{},
        .nodes = nodes,
        .edges = std.AutoHashMap(u32, usize).init(a),
        .node_quapos = quapos,
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(a),
    };
    const refs = [_]SpatialRef{.{ .name = .{ .rcnm = RCNM_VI, .rcid = 7 }, .ornt = 1 }};
    const f = Feature{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 86, .refs = &refs };
    try std.testing.expectEqual(null, cell.pointGeometry(f));
    try std.testing.expectEqual(0, cell.pointQuapos(f));
    const other = [_]SpatialRef{.{ .name = .{ .rcnm = 0, .rcid = 7 }, .ornt = 1 }};
    const g = Feature{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 86, .refs = &other };
    try std.testing.expectEqual(10, cell.pointGeometry(g).?.lat());
    try std.testing.expectEqual(4, cell.pointQuapos(g));
}

test "an update out of sequence or against another edition stops the chain" {
    const gpa = std.testing.allocator;

    // DSID: RCNM+RCID+EXPP+INTU, then DSNM, EDTN, UPDN.
    const dsidFor = struct {
        fn make(edtn: []const u8, updn: []const u8, buf: *[64]u8) []const u8 {
            const head = [_]u8{ 10, 1, 0, 0, 0, 1, 1 } ++ "T".* ++ [_]u8{iso.UT};
            var n: usize = 0;
            @memcpy(buf[n..][0..head.len], &head);
            n += head.len;
            @memcpy(buf[n..][0..edtn.len], edtn);
            n += edtn.len;
            buf[n] = iso.UT;
            n += 1;
            @memcpy(buf[n..][0..updn.len], updn);
            n += updn.len;
            buf[n] = iso.UT;
            n += 1;
            return buf[0..n];
        }
    }.make;

    const frid_base = [_]u8{ 100, 9, 0, 0, 0, 1, 2, 17, 0, 1, 0, 1 }; // insert
    const frid_mod = [_]u8{ 100, 9, 0, 0, 0, 1, 2, 17, 0, 2, 0, 3 }; // modify
    const attf_base = [_]u8{ 116, 0 } ++ "Base".* ++ [_]u8{iso.UT};
    const attf_upd = [_]u8{ 116, 0 } ++ "Applied".* ++ [_]u8{iso.UT};

    var b1: [64]u8 = undefined;
    var b2: [64]u8 = undefined;
    var base = std.ArrayList(u8).empty;
    defer base.deinit(gpa);
    try iso.writeRecord(gpa, &base, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &base, 'D', &.{.{ .tag = "DSID", .data = dsidFor("2", "0", &b1) }});
    try iso.writeRecord(gpa, &base, 'D', &.{ .{ .tag = "FRID", .data = &frid_base }, .{ .tag = "ATTF", .data = &attf_base } });

    // An update giving update 1 of edition 2 applies.
    var ok_u = std.ArrayList(u8).empty;
    defer ok_u.deinit(gpa);
    try iso.writeRecord(gpa, &ok_u, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &ok_u, 'D', &.{.{ .tag = "DSID", .data = dsidFor("2", "1", &b2) }});
    try iso.writeRecord(gpa, &ok_u, 'D', &.{ .{ .tag = "FRID", .data = &frid_mod }, .{ .tag = "ATTF", .data = &attf_upd } });

    var applied_cell = try parseCellWithUpdates(gpa, base.items, &.{ok_u.items});
    defer applied_cell.deinit();
    try std.testing.expectEqual(@as(usize, 1), applied_cell.updates_applied);

    // The same file twice: the second gives update 1 again, so it is not used
    // and its edits do not run a second time.
    var twice = try parseCellWithUpdates(gpa, base.items, &.{ ok_u.items, ok_u.items });
    defer twice.deinit();
    try std.testing.expectEqual(@as(usize, 1), twice.updates_applied);

    // An update issued against edition 3 does not apply to an edition 2 base.
    var wrong_edtn = std.ArrayList(u8).empty;
    defer wrong_edtn.deinit(gpa);
    var b3: [64]u8 = undefined;
    try iso.writeRecord(gpa, &wrong_edtn, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &wrong_edtn, 'D', &.{.{ .tag = "DSID", .data = dsidFor("3", "1", &b3) }});
    try iso.writeRecord(gpa, &wrong_edtn, 'D', &.{ .{ .tag = "FRID", .data = &frid_mod }, .{ .tag = "ATTF", .data = &attf_upd } });

    var other_edition = try parseCellWithUpdates(gpa, base.items, &.{wrong_edtn.items});
    defer other_edition.deinit();
    try std.testing.expectEqual(@as(usize, 0), other_edition.updates_applied);

    // An update with edition 0 applies: the 0 is not another edition.
    var edtn_zero = std.ArrayList(u8).empty;
    defer edtn_zero.deinit(gpa);
    var b4: [64]u8 = undefined;
    try iso.writeRecord(gpa, &edtn_zero, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &edtn_zero, 'D', &.{.{ .tag = "DSID", .data = dsidFor("0", "1", &b4) }});
    try iso.writeRecord(gpa, &edtn_zero, 'D', &.{ .{ .tag = "FRID", .data = &frid_mod }, .{ .tag = "ATTF", .data = &attf_upd } });

    var unstated = try parseCellWithUpdates(gpa, base.items, &.{edtn_zero.items});
    defer unstated.deinit();
    try std.testing.expectEqual(@as(usize, 1), unstated.updates_applied);
    // The edition stays the base's, and the update number is the update's.
    try std.testing.expectEqualStrings("2", unstated.dsid.edtn);
    try std.testing.expectEqualStrings("1", unstated.dsid.updn);
    {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const info = peekCellInfo(arena.allocator(), base.items, &.{edtn_zero.items}) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqualStrings("2", info.edition);
        try std.testing.expectEqualStrings("1", info.update);
    }

    // A padded edition is the same edition.
    try std.testing.expect(!edtnDiffers("2", " 2 "));
    try std.testing.expect(!edtnDiffers("2", "02"));
    try std.testing.expect(!edtnDiffers("10", "0"));
    try std.testing.expect(!edtnDiffers("", "3"));
    try std.testing.expect(edtnDiffers("2", "3"));
}

test "an update declaring other coordinate factors stops the chain" {
    const gpa = std.testing.allocator;

    const dspm = struct {
        fn make(comf: i32, buf: *[24]u8) []const u8 {
            @memset(buf, 0);
            buf[0] = 20; // RCNM = DSPM
            std.mem.writeInt(i32, buf[8..12], 25000, .little); // CSCL
            std.mem.writeInt(i32, buf[16..20], comf, .little);
            std.mem.writeInt(i32, buf[20..24], 10, .little); // SOMF
            return buf[0..];
        }
    }.make;

    const frid_base = [_]u8{ 100, 9, 0, 0, 0, 1, 2, 17, 0, 1, 0, 1 };
    const frid_mod = [_]u8{ 100, 9, 0, 0, 0, 1, 2, 17, 0, 2, 0, 3 };
    const attf = [_]u8{ 116, 0 } ++ "X".* ++ [_]u8{iso.UT};

    var d1: [24]u8 = undefined;
    var d2: [24]u8 = undefined;
    var base = std.ArrayList(u8).empty;
    defer base.deinit(gpa);
    try iso.writeRecord(gpa, &base, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &base, 'D', &.{.{ .tag = "DSPM", .data = dspm(10_000_000, &d1) }});
    try iso.writeRecord(gpa, &base, 'D', &.{ .{ .tag = "FRID", .data = &frid_base }, .{ .tag = "ATTF", .data = &attf } });

    // Same shape, a tenth of the base's COMF. Applying it with the base factors
    // decodes every coordinate this file inserts ten times too large.
    var upd = std.ArrayList(u8).empty;
    defer upd.deinit(gpa);
    try iso.writeRecord(gpa, &upd, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &upd, 'D', &.{.{ .tag = "DSPM", .data = dspm(1_000_000, &d2) }});
    try iso.writeRecord(gpa, &upd, 'D', &.{ .{ .tag = "FRID", .data = &frid_mod }, .{ .tag = "ATTF", .data = &attf } });

    var cell = try parseCellWithUpdates(gpa, base.items, &.{upd.items});
    defer cell.deinit();
    try std.testing.expectEqual(@as(usize, 0), cell.updates_applied);

    // The same factors apply.
    var same = std.ArrayList(u8).empty;
    defer same.deinit(gpa);
    var d3: [24]u8 = undefined;
    try iso.writeRecord(gpa, &same, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &same, 'D', &.{.{ .tag = "DSPM", .data = dspm(10_000_000, &d3) }});
    try iso.writeRecord(gpa, &same, 'D', &.{ .{ .tag = "FRID", .data = &frid_mod }, .{ .tag = "ATTF", .data = &attf } });

    var ok = try parseCellWithUpdates(gpa, base.items, &.{same.items});
    defer ok.deinit();
    try std.testing.expectEqual(@as(usize, 1), ok.updates_applied);
}

test "a sounding-only cell reports an extent" {
    const gpa = std.testing.allocator;

    // One VI record with SG3D and no SG2D, the encoding of a SOUNDG node. The
    // extent came back null before, so the bake skipped the cell.
    var sg3d: [24]u8 = undefined;
    std.mem.writeInt(i32, sg3d[0..4], 385000000, .little); // lat 38.5
    std.mem.writeInt(i32, sg3d[4..8], -764000000, .little); // lon -76.4
    std.mem.writeInt(i32, sg3d[8..12], 51, .little); // depth 5.1
    std.mem.writeInt(i32, sg3d[12..16], 386000000, .little); // lat 38.6
    std.mem.writeInt(i32, sg3d[16..20], -763000000, .little); // lon -76.3
    std.mem.writeInt(i32, sg3d[20..24], 74, .little);
    const vrid = [_]u8{ 110, 1, 0, 0, 0, 1, 0, 1 }; // RCNM=VI RCID=1 insert
    const frid = [_]u8{ 100, 9, 0, 0, 0, 1, 2, 129, 0, 1, 0, 1 }; // SOUNDG

    var base = std.ArrayList(u8).empty;
    defer base.deinit(gpa);
    try iso.writeRecord(gpa, &base, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(gpa, &base, 'D', &.{ .{ .tag = "VRID", .data = &vrid }, .{ .tag = "SG3D", .data = &sg3d } });
    try iso.writeRecord(gpa, &base, 'D', &.{.{ .tag = "FRID", .data = &frid }});

    var cell = try parseCellWithUpdates(gpa, base.items, &.{});
    defer cell.deinit();
    const b = cell.bounds().?;
    try std.testing.expectApproxEqAbs(@as(f64, -76.4), b[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 38.5), b[1], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, -76.3), b[2], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 38.6), b[3], 1e-6);

    // peekMeta indexes an ENC_ROOT without assembling topology and must agree.
    const m = peekMeta(gpa, base.items).?;
    const pb = m.bounds.?;
    try std.testing.expectApproxEqAbs(b[0], pb[0], 1e-6);
    try std.testing.expectApproxEqAbs(b[1], pb[1], 1e-6);
    try std.testing.expectApproxEqAbs(b[2], pb[2], 1e-6);
    try std.testing.expectApproxEqAbs(b[3], pb[3], 1e-6);
}

test "a UCS-2 attribute field is framed and decoded two bytes per character" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // NOBJNM(301) = 上海, then OBJNAM(116) = Bay, both UCS-2 with the two-byte
    // unit terminator. A producer stating NALL 0 while writing this has been
    // reported, so the framing comes from the field.
    const ucs2 = [_]u8{ 0x2D, 0x01, 0x0A, 0x4E, 0x77, 0x6D, iso.UT, 0x00 } ++
        [_]u8{ 0x74, 0x00, 'B', 0x00, 'a', 0x00, 'y', 0x00, iso.UT, 0x00 };
    try std.testing.expect(isDoubleByteField(&ucs2));
    const attrs = try parseATTF(a, &ucs2);
    try std.testing.expectEqual(@as(usize, 2), attrs.len);
    try std.testing.expectEqual(@as(u16, 301), attrs[0].code);
    try std.testing.expectEqualStrings("\u{4E0A}\u{6D77}", attrs[0].value);
    try std.testing.expectEqual(@as(u16, 116), attrs[1].code);
    try std.testing.expectEqualStrings("Bay", attrs[1].value);

    // Latin text in UCS-2 is all bytes under 0x80, so the ASCII fast path would
    // read it one byte at a time.
    const latin = [_]u8{ 0x2D, 0x01, 'A', 0x00, 'B', 0x00, iso.UT, 0x00 };
    const la = try parseATTF(a, &latin);
    try std.testing.expectEqual(@as(usize, 1), la.len);
    try std.testing.expectEqualStrings("AB", la[0].value);
}

test "a single-byte attribute field is left alone" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // One Latin-1 value of even length ending at the field's terminator. The
    // shape a UCS-2 field has is a NUL after the terminator, which this lacks.
    const one = [_]u8{ 0x2D, 0x01 } ++ "R\xF6ssett Inseln".* ++ [_]u8{iso.UT};
    try std.testing.expect(!isDoubleByteField(&one));
    const attrs = try parseATTF(a, &one);
    try std.testing.expectEqual(@as(usize, 1), attrs.len);
    try std.testing.expectEqualStrings("R\u{00F6}ssett Inseln", attrs[0].value);

    // Two ASCII values, the everyday shape.
    const two = [_]u8{ 116, 0 } ++ "Bay".* ++ [_]u8{iso.UT} ++ [_]u8{ 75, 0 } ++ "3".* ++ [_]u8{iso.UT};
    try std.testing.expect(!isDoubleByteField(&two));
    const ta = try parseATTF(a, &two);
    try std.testing.expectEqual(@as(usize, 2), ta.len);
    try std.testing.expectEqualStrings("Bay", ta[0].value);
    try std.testing.expectEqualStrings("3", ta[1].value);

    // The attribute code 31 has the bytes of a two-byte terminator. Here it
    // has no value, after a value of odd length.
    const hulk = [_]u8{ 75, 0, '3', iso.UT, 31, 0, iso.UT };
    try std.testing.expect(!isDoubleByteField(&hulk));
    const ha = try parseATTF(a, &hulk);
    try std.testing.expectEqual(@as(usize, 1), ha.len);
    try std.testing.expectEqualStrings("3", ha[0].value);
    try std.testing.expectEqualSlices(u16, &.{31}, try unknownAttrs(a, .{ &hulk, null }, ha));
}

test "a UCS-2 field keeps its two-byte field terminator" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // The shape a real level 2 NATF has: the value, the two-byte UT, then the
    // two-byte FT. parseFields strips a single-byte FT, so 1E 00 is still here.
    const field = [_]u8{ 0x2C, 0x01, 0x2A, 0x6A, 0x99, 0x6C, 0x1A, 0x95, 0x30, 0x57, 0x7F, 0x89, 0x3A, 0x53, iso.UT, 0x00, iso.FT, 0x00 };
    try std.testing.expect(isDoubleByteField(&field));
    const attrs = try parseATTF(a, &field);
    try std.testing.expectEqual(@as(usize, 1), attrs.len);
    try std.testing.expectEqual(@as(u16, 300), attrs[0].code);
    try std.testing.expectEqualStrings("\u{6A2A}\u{6C99}\u{951A}\u{5730}\u{897F}\u{533A}", attrs[0].value);
}

test "a UCS-2 letter with the byte of a terminator does not end its value" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // The letters hold the byte 1F or 1E in the low half (U+011F, U+4E1F,
    // U+041E) or in the high half (U+1F00, U+1E00), next to a 00 in the last.
    const names = [_][]const u8{ "Bo\u{11F}az", "\u{4E1F}\u{5931}", "\u{41E} \u{41E}", "\u{1F00}", "\u{1E00}\u{1F00}a" };
    for (names) |name| {
        var field = std.ArrayList(u8).empty;
        for ([_]u16{ ATTR_NOBJNM, 300 }) |code| {
            try field.appendSlice(a, &.{ @truncate(code), @truncate(code >> 8) });
            var it = (try std.unicode.Utf8View.init(name)).iterator();
            while (it.nextCodepoint()) |cp| try field.appendSlice(a, &.{ @truncate(cp), @truncate(cp >> 8) });
            try field.appendSlice(a, &.{ iso.UT, 0 });
        }
        for (0..2) |k| { // with no field terminator, then with one
            if (k == 1) try field.appendSlice(a, &.{ iso.FT, 0 });
            const attrs = try parseATTF(a, field.items);
            try std.testing.expectEqual(@as(usize, 2), attrs.len);
            for (attrs, [_]u16{ ATTR_NOBJNM, 300 }) |at, code| {
                try std.testing.expectEqual(code, at.code);
                try std.testing.expectEqualStrings(name, at.value);
            }
        }
    }
}

test "parseCatalog rejects bytes that are not a catalogue" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expect(parseCatalog(arena.allocator(), "not a catalogue") == null);
    try std.testing.expect(parseCatalog(arena.allocator(), "") == null);
}

test "Undo restores both indices and original order on a late failure" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const f1 = [_]u8{ 100, 1, 0, 0, 0, 1, 2, 17, 0, 1, 0, 1 };
    var dup = f1;
    dup[7] = 19;
    var upd = f1;
    upd[11] = 3;
    var del = f1;
    del[11] = 2;
    const vi = [_]u8{ 110, 4, 0, 0, 0, 1, 0, 1 };
    var vd = vi;
    vd[7] = 2;
    var vm = vi;
    vm[7] = 3;
    const surveyed = [_]u8{ 146, 1, '1', iso.UT };
    const approx = [_]u8{ 146, 1, '4', iso.UT };
    const old = [_]u8{ 116, 0, 'A', iso.UT };
    const new = [_]u8{ 116, 0, 'B', iso.UT };
    var base = std.ArrayList(u8).empty;
    try iso.writeRecord(a, &base, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(a, &base, 'D', &.{.{ .tag = "FRID", .data = &f1 }});
    try iso.writeRecord(a, &base, 'D', &.{ .{ .tag = "FRID", .data = &dup }, .{ .tag = "ATTF", .data = &old } });
    try iso.writeRecord(a, &base, 'D', &.{ .{ .tag = "VRID", .data = &vi }, .{ .tag = "ATTV", .data = &surveyed } });
    var edits = std.ArrayList(u8).empty;
    try iso.writeRecord(a, &edits, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try iso.writeRecord(a, &edits, 'D', &.{ .{ .tag = "FRID", .data = &upd }, .{ .tag = "ATTF", .data = &new } });
    try iso.writeRecord(a, &edits, 'D', &.{ .{ .tag = "VRID", .data = &vm }, .{ .tag = "ATTV", .data = &approx } });
    const good = edits.items.len;
    try iso.writeRecord(a, &edits, 'D', &.{.{ .tag = "FRID", .data = &del }});
    try iso.writeRecord(a, &edits, 'D', &.{.{ .tag = "VRID", .data = &vd }});
    try iso.writeRecord(a, &edits, 'D', &.{.{ .tag = "FRID", .data = &f1 }});
    try iso.writeRecord(a, &edits, 'D', &.{.{ .tag = "VRID", .data = &vi }});
    // Enough inserts to grow both lists and rehash both maps.
    for (5..105) |id| {
        var f = f1;
        f[1] = @intCast(id);
        var v = vi;
        v[1] = @intCast(id);
        try iso.writeRecord(a, &edits, 'D', &.{.{ .tag = "FRID", .data = &f }});
        try iso.writeRecord(a, &edits, 'D', &.{.{ .tag = "VRID", .data = &v }});
    }
    var missing = upd;
    missing[1] = 201;
    try iso.writeRecord(a, &edits, 'D', &.{.{ .tag = "FRID", .data = &missing }});
    var feats: Records(Feature) = .{};
    var vecs: Records(VectorRecord) = .{};
    var fidx = std.AutoHashMap(u64, usize).init(gpa);
    defer fidx.deinit();
    var vidx = std.AutoHashMap(u64, usize).init(gpa);
    defer vidx.deinit();
    var kept = std.AutoHashMap(u64, void).init(gpa);
    defer kept.deinit();
    try mergeFile(a, &feats, &fidx, &vecs, &vidx, base.items, 1, 1, false, &kept);
    try std.testing.expectError(error.ModifyMissingFeature, mergeFile(a, &feats, &fidx, &vecs, &vidx, edits.items, 1, 1, true, &kept));
    try std.testing.expectEqual(2, feats.rows.items.len);
    try std.testing.expectEqual(1, vecs.rows.items.len);
    try std.testing.expectEqual(0, feats.deleted.items.len);
    try std.testing.expectEqual(0, vecs.deleted.items.len);
    try std.testing.expectEqual(1, fidx.count());
    try std.testing.expectEqual(1, vidx.count());
    try std.testing.expectEqual(1, fidx.get(vkey.of(100, 1)).?);
    try std.testing.expectEqual(0, vidx.get(vkey.of(110, 4)).?);
    try std.testing.expectEqual(17, feats.rows.items[0].objl);
    try std.testing.expectEqual(19, feats.rows.items[1].objl);
    try std.testing.expectEqualStrings("A", feats.rows.items[1].attr(116).?);
    try std.testing.expectEqual(1, vecs.rows.items[0].quapos);
    // A later valid file still finds the last of the two base records.
    try mergeFile(a, &feats, &fidx, &vecs, &vidx, edits.items[0..good], 1, 1, true, &kept);
    try std.testing.expectEqual(null, feats.rows.items[0].attr(116));
    try std.testing.expectEqualStrings("B", feats.rows.items[1].attr(116).?);
    try std.testing.expectEqual(4, vecs.rows.items[0].quapos);
}

test "value bytes of binary attribute codes need no extra transcoding" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A binary code with bit 7 set, a value in Latin-1, one in UTF-8,
    // a DEL and an empty field, and a value with no final terminator.
    var row = [_]u8{ 133, 0, '1', '2', '3', iso.UT, 116, 0, 0xe9, iso.UT, 117, 0, 0xc3, 0xa9, iso.UT, 118, 0, 0x7f, iso.UT, 119, 0, iso.UT, 120, 0, 'Z' };
    var empty = false;
    const attrs = try parseAttrs(a, &row, false, &empty);
    try std.testing.expect(empty);
    try std.testing.expectEqual(4, attrs.len);
    try std.testing.expectEqualSlices(u16, &.{119}, try unknownAttrs(a, .{ &row, null }, attrs));
    @memset(&row, 0);
    try std.testing.expectEqual(133, attrs[0].code);
    try std.testing.expectEqualStrings("123", attrs[0].value);
    try std.testing.expectEqualStrings("é", attrs[1].value);
    try std.testing.expectEqualStrings("é", attrs[2].value);
    try std.testing.expectEqualStrings("Z", attrs[3].value);
}

test "Records preserves insertion order across sparse and consecutive deletes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var r: Records(u32) = .{};
    try r.rows.appendSlice(a, &.{ 90, 10, 50, 20, 60, 30, 70, 40 });
    try r.deleted.appendSlice(a, &.{ 5, 2, 0, 7, 3 });
    const start = r.rows.items.ptr;
    const result = r.finish();
    try std.testing.expectEqualSlices(u32, &.{ 10, 60, 70 }, result);
    try std.testing.expectEqual(start, result.ptr);
}
