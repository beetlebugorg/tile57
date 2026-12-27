//! Web-mercator projection + tile clipping.
//!
//! Projects lon/lat (degrees) to per-tile MVT coordinates (0..extent, y down)
//! and clips geometry to the tile box (extended by a buffer). Mirrors
//! internal/engine/tile in the Go reference. Coordinates leaving here feed
//! mvt.zig.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const mvt = @import("mvt.zig");

pub const EXTENT: i32 = 4096;
pub const BUFFER: i32 = 64;

/// The deepest zoom of the tile id scheme.
pub const MAX_ZOOM: u8 = 30;
/// The deepest level that a view takes.
const MAX_VIEW_LEVEL = 22;

/// The level of the tiles for a view at `zoom`, whose px is 1/256 of a tile of that
/// zoom. It is the level that a map with tiles of 512 px takes at the same scale:
/// the whole part of its zoom, which is one less. The bake raises a small SCAMIN to
/// the scale at which that level begins (bake_enc.effScaminFloor). With a deeper
/// level a finer chart would take the ground from a coarser one before its own
/// buoys show, and a picture would have none of either.
pub fn viewLevel(zoom: f64) u8 {
    // The margin is for the round trip of a scale through its zoom.
    return @intFromFloat(std.math.clamp(@floor(zoom - 1 + 1e-9), 0, MAX_VIEW_LEVEL));
}

/// The width in px of a tile of `viewLevel`: from 512 to 1024 px, but for a zoom
/// past the first or the last level.
pub fn viewTilePx(zoom: f64) f64 {
    return 256 * @exp2(zoom - @as(f64, @floatFromInt(viewLevel(zoom))));
}

/// The largest |lon| a view or query accepts, in degrees: many turns of a
/// continuous pan, and far inside the exact range of f64 tile math.
pub const MAX_ABS_LON = 36000.0;
/// The largest width or height of a view, in px.
pub const MAX_VIEW_PX: u32 = 16384;
/// The deepest zoom of a picture. The symbols of a line are placed along the whole
/// line in its tile, so a deeper picture takes twice the time for each zoom, and
/// at zoom 99 it had no end. A query has no such limit.
pub const MAX_PICTURE_ZOOM = 24;

/// Checks the centre, zoom and size of a view or a query point. NaN or
/// infinity in lon, lat or zoom, an |lon| above MAX_ABS_LON, or a size of 0 or
/// above MAX_VIEW_PX gives error.InvalidView. Latitude beyond the mercator
/// limit and zoom beyond the served range clamp later, so any finite value of
/// them is good.
pub fn checkView(lon: f64, lat: f64, zoom: f64, w: u32, h: u32) error{InvalidView}!void {
    if (!std.math.isFinite(lon) or !std.math.isFinite(lat) or !std.math.isFinite(zoom)) return error.InvalidView;
    if (@abs(lon) > MAX_ABS_LON) return error.InvalidView;
    if (w == 0 or h == 0 or w > MAX_VIEW_PX or h > MAX_VIEW_PX) return error.InvalidView;
}

/// checkView for a picture, which also has a deepest zoom.
pub fn checkPicture(lon: f64, lat: f64, zoom: f64, w: u32, h: u32) error{InvalidView}!void {
    try checkView(lon, lat, zoom, w, h);
    if (zoom > MAX_PICTURE_ZOOM) return error.InvalidView;
}

/// The tile of zoom `z` that holds (lon, lat), and the longitude wrapped into
/// [-180, 180). x wraps modulo 2^z and y clamps to the grid, so the tile is
/// always in range. `lon` and `lat` must be finite (see checkView).
pub fn tileAt(lon: f64, lat: f64, z: u8) struct { x: u32, y: u32, lon: f64 } {
    const zc = @min(z, MAX_ZOOM);
    const n: u32 = @as(u32, 1) << @intCast(zc);
    const nf: f64 = @floatFromInt(n);
    const w = lonLatToWorld(lon, lat);
    const fx = w[0] - @floor(w[0]); // [0, 1)
    const fy = std.math.clamp(w[1], 0.0, 1.0);
    const x: u32 = @min(@as(u32, @intFromFloat(@floor(fx * nf))), n - 1);
    const y: u32 = @min(@as(u32, @intFromFloat(@floor(fy * nf))), n - 1);
    return .{ .x = x, .y = y, .lon = fx * 360.0 - 180.0 };
}

/// Longitude in normalized Web Mercator coordinates.
pub inline fn lonToWorld(lon: f64) f64 {
    return (lon + 180.0) / 360.0;
}

/// The latitude at which the map of web-mercator ends, to the north and to the south.
pub const max_lat = 85.05112878;

/// Normalised web-mercator: lon/lat (deg) -> (x,y) in [0,1], y down.
pub fn lonLatToWorld(lon: f64, lat: f64) [2]f64 {
    const wx = lonToWorld(lon);
    const clamped = std.math.clamp(lat, -max_lat, max_lat);
    const rad = clamped * std.math.pi / 180.0;
    const wy = (1.0 - std.math.log(f64, std.math.e, std.math.tan(rad) + 1.0 / std.math.cos(rad)) / std.math.pi) / 2.0;
    return .{ wx, wy };
}

/// Project lon/lat to tile-local MVT coordinates for tile (z,x,y) at `extent`.
/// Values are not clipped; they may fall outside [0,extent].
pub fn project(lon: f64, lat: f64, z: u8, tx: u32, ty: u32, extent: i32) mvt.Point {
    return worldToTile(lonLatToWorld(lon, lat), z, tx, ty, extent);
}

/// Inverse of `project`: tile-local coordinates (float pixels of tile z/tx/ty at
/// `extent`) back to lon/lat degrees. Used by the coverage line clip, which cuts
/// strokes in integer tile space and hands the kept runs back to the geo-space
/// complex-linestyle tessellator.
pub fn tileToLonLat(px: f64, py: f64, z: u8, tx: u32, ty: u32, extent: i32) [2]f64 {
    const scale = @as(f64, @floatFromInt(@as(u64, 1) << @intCast(z)));
    const ext: f64 = @floatFromInt(extent);
    const wx = (@as(f64, @floatFromInt(tx)) + px / ext) / scale;
    const wy = (@as(f64, @floatFromInt(ty)) + py / ext) / scale;
    const lon = wx * 360.0 - 180.0;
    const lat = std.math.atan(std.math.sinh(std.math.pi * (1.0 - 2.0 * wy))) * 180.0 / std.math.pi;
    return .{ lon, lat };
}

/// Project a normalised web-mercator world coord (`lonLatToWorld` output, [0,1])
/// to tile-local MVT coordinates — the cheap part of `project` (no transcendentals),
/// so a baker can compute world once per point and reproject it across tiles fast.
pub fn worldToTile(w: [2]f64, z: u8, tx: u32, ty: u32, extent: i32) mvt.Point {
    const scale = @as(f64, @floatFromInt(@as(u64, 1) << @intCast(z)));
    const ext: f64 = @floatFromInt(extent);
    const px = (w[0] * scale - @as(f64, @floatFromInt(tx))) * ext;
    const py = (w[1] * scale - @as(f64, @floatFromInt(ty))) * ext;
    return .{ .x = roundI32(px), .y = roundI32(py) };
}

/// worldToTile for many points at a time. It does the same steps in the same
/// order, each on its own lane, so each bit of the result is the same on each
/// processor, with SIMD instructions and without.
pub const Projector = struct {
    scale: f64,
    ext: f64,
    /// The corner of the tile: x and y in turn.
    corner: Lanes,
    z: u8,
    tx: u32,
    ty: u32,
    extent: i32,

    /// Two points: x, y, x, y.
    const Lanes = @Vector(4, f64);

    pub fn init(z: u8, tx: u32, ty: u32, extent: i32) Projector {
        const x: f64 = @floatFromInt(tx);
        const y: f64 = @floatFromInt(ty);
        return .{
            .scale = @floatFromInt(@as(u64, 1) << @intCast(z)),
            .ext = @floatFromInt(extent),
            .corner = .{ x, y, x, y },
            .z = z,
            .tx = tx,
            .ty = ty,
            .extent = extent,
        };
    }

    pub inline fn two(self: *const Projector, a: [2]f64, b: [2]f64) [2]mvt.Point {
        const w: Lanes = .{ a[0], a[1], b[0], b[1] };
        const v = (w * @as(Lanes, @splat(self.scale)) - self.corner) * @as(Lanes, @splat(self.ext));
        // Out of i32, or NaN: roundI32 saturates.
        if (!@reduce(.And, @abs(v) < @as(Lanes, @splat(2147483647.0)))) {
            @branchHint(.cold);
            return .{ self.one(a), self.one(b) };
        }
        // As roundI32: cut off the fraction, then go one away from zero when it
        // is a half or more.
        const cut: @Vector(4, i32) = @intFromFloat(v);
        const frac = v - @as(Lanes, @floatFromInt(cut));
        const zero: @Vector(4, i32) = @splat(0);
        const up = @select(i32, frac >= @as(Lanes, @splat(0.5)), @as(@Vector(4, i32), @splat(1)), zero);
        const down = @select(i32, frac <= @as(Lanes, @splat(-0.5)), @as(@Vector(4, i32), @splat(1)), zero);
        const q = cut + up - down;
        return .{ .{ .x = q[0], .y = q[1] }, .{ .x = q[2], .y = q[3] } };
    }

    pub inline fn one(self: *const Projector, w: [2]f64) mvt.Point {
        return worldToTile(w, self.z, self.tx, self.ty, self.extent);
    }

    pub fn all(self: *const Projector, pts: []const [2]f64, out: []mvt.Point) void {
        std.debug.assert(pts.len == out.len);
        var i: usize = 0;
        while (i + 2 <= pts.len) : (i += 2) out[i..][0..2].* = self.two(pts[i], pts[i + 1]);
        if (i < pts.len) out[i] = self.one(pts[i]);
    }
};

/// The points in one box of WorldBoxes.
pub const BOX_POINTS = 32;

/// The box [min_x, min_y, max_x, max_y] of each BOX_POINTS points of `pts`, the
/// last box of the rest. `worldToTiles` uses them.
pub fn worldBoxes(a: Allocator, pts: []const [2]f64) ![][4]f64 {
    const out = try a.alloc([4]f64, std.math.divCeil(usize, pts.len, BOX_POINTS) catch unreachable);
    for (out, 0..) |*b, i| {
        const run = pts[i * BOX_POINTS .. @min(pts.len, (i + 1) * BOX_POINTS)];
        b.* = .{ run[0][0], run[0][1], run[0][0], run[0][1] };
        for (run[1..]) |p| {
            b[0] = @min(b[0], p[0]);
            b[1] = @min(b[1], p[1]);
            b[2] = @max(b[2], p[0]);
            b[3] = @max(b[3], p[1]);
        }
    }
    return out;
}

/// The side of the clip box that all of a world box is beyond, or null. `above`
/// and `below` also need the world box to be between the left and the right
/// side: clipPolygon clips left and right first, and a run that crosses one of
/// these sides above the box leaves a corner in the clipped ring.
inline fn sideBeyond(wb: [4]f64, to: *const Projector, b: Box) ?Edge {
    // worldToTile is monotonic, so these are the exact bounds of the points.
    const lo, const hi = to.two(wb[0..2].*, wb[2..4].*);
    if (hi.x < b.min) return .left;
    if (lo.x > b.max) return .right;
    if (lo.x < b.min or hi.x > b.max) return null;
    if (hi.y < b.min) return .top;
    if (lo.y > b.max) return .bottom;
    return null;
}

/// Project the points of a line or a ring to the tile, for clipPolygon or
/// clipLine with the box `b`. A run of points that is beyond one side of the box
/// gives only its first and its last point: the clip drops the others, and its
/// result is the same as with each point. `boxes` is worldBoxes(pts).
pub fn worldToTiles(a: Allocator, pts: []const [2]f64, boxes: []const [4]f64, keep: ?Keep, z: u8, tx: u32, ty: u32, extent: i32, b: Box) ![]mvt.Point {
    const to = Projector.init(z, tx, ty, extent);
    var out = try std.ArrayList(mvt.Point).initCapacity(a, pts.len);
    // The last point of a run that is not in `out` yet, and the side of the run.
    var last: ?[2]f64 = null;
    var side: ?Edge = null;
    for (boxes, 0..) |wb, i| {
        var kept: [BOX_POINTS][2]f64 = undefined;
        const run = if (keep) |k| k.of(pts, i, &kept) else pts[i * BOX_POINTS .. @min(pts.len, (i + 1) * BOX_POINTS)];
        if (run.len == 0) continue;
        // At a deeper zoom, a segment from one end of a run to the other can be
        // too long for the i32 math of the clip.
        const s = if (z <= 18) sideBeyond(wb, &to, b) else null;
        if (s == null or s != side) {
            if (last) |p| out.appendAssumeCapacity(to.one(p));
            last = null;
        }
        if (s == null) {
            to.all(run, out.addManyAsSliceAssumeCapacity(run.len));
        } else if (s != side) {
            out.appendAssumeCapacity(to.one(run[0]));
            if (run.len > 1) last = run[run.len - 1];
        } else {
            last = run[run.len - 1];
        }
        side = s;
    }
    if (last) |p| out.appendAssumeCapacity(to.one(p));
    return out.items;
}

// Round to nearest, ties away from zero == Go math.Round (Quantize, tile.go:116).
// A value outside i32 saturates, and NaN gives 0. The range check is one
// predictable branch: a projected coordinate is always in range.
inline fn roundI32(v: f64) i32 {
    if (!(v >= -2147483648.0 and v <= 2147483647.0)) {
        if (v > 0) return std.math.maxInt(i32);
        if (v < 0) return std.math.minInt(i32);
        return 0;
    }
    return switch (builtin.cpu.arch) {
        // FCVTAS *is* this function: convert-to-signed, round-to-nearest ties-away,
        // saturating. Baseline ARMv8, one instruction.
        .aarch64, .aarch64_be => asm ("fcvtas %[out:w], %[in:d]"
            : [out] "=r" (-> i32),
            : [in] "w" (v),
        ),
        // No ties-away convert on x86 (ROUNDSD rounds half-to-even, and is absent
        // from the baseline musl target anyway — @round there is a libm call that
        // profiled at ~15% of the bake). Truncate with the always-available
        // CVTTSD2SI, then bump by the fractional part. The compares stay BRANCHLESS:
        // a projected coordinate's fraction is uniform, so `frac >= 0.5` is a coin
        // flip no predictor can learn, and as branches these two cost more than the
        // projection feeding them. Going through the fraction (rather than v ± 0.5)
        // also avoids double-rounding: adding 0.5 to a value just below x.5 rounds UP
        // on the ADD, diverging from math.Round for that measure-zero case.
        else => blk: {
            const ti: i64 = @intFromFloat(v);
            const frac = v - @as(f64, @floatFromInt(ti));
            const up: i64 = @intFromBool(frac >= 0.5);
            const dn: i64 = @intFromBool(frac <= -0.5);
            break :blk @intCast(ti + up - dn);
        },
    };
}

/// Geographic bounds of tile (z,x,y): [min_lon, min_lat, max_lon, max_lat].
pub fn tileBoundsLonLat(z: u8, tx: u32, ty: u32) [4]f64 {
    const n = @as(f64, @floatFromInt(@as(u64, 1) << @intCast(z)));
    const fx: f64 = @floatFromInt(tx);
    const fy: f64 = @floatFromInt(ty);
    const lon0 = fx / n * 360.0 - 180.0;
    const lon1 = (fx + 1.0) / n * 360.0 - 180.0;
    const lat = struct {
        fn at(yy: f64, nn: f64) f64 {
            const m = std.math.pi * (1.0 - 2.0 * yy / nn);
            return std.math.atan(std.math.sinh(m)) * 180.0 / std.math.pi;
        }
    };
    const lat0 = lat.at(fy + 1.0, n); // bottom (min lat)
    const lat1 = lat.at(fy, n); // top (max lat)
    return .{ lon0, lat0, lon1, lat1 };
}

// ---- light sector-figure reach --------------------------------------------
// A LIGHTS feature's constructed sector legs/arcs are FIXED display-size
// figures around the light (plus ground-length directional legs), so they can
// cross into tiles the light's cell owns no ground in. Both the baker's tile
// addressing (bake_enc buildTileMap) and the runtime compositor's reach ring
// (compose.tile) widen by the same bound so the figures survive there.

const EARTH_CIRCUM_M: f64 = 40075016.686;

/// Worst-case reach of a light's display-mm sector figures as a fraction of a
/// tile — ~constant at every zoom (offset_tiles = mm * PX_PER_MM / 512, the
/// 512-CSS-px tile the figures are sized against; S-52 legs ~25 mm / arcs
/// ~20 mm ≈ 0.2 tile; 1.0 is generous headroom).
pub const LIGHT_AUG_REACH_TILES: f64 = 1.0;

/// Worst-case tile-unit reach of sector figures at zoom z, latitude `lat`:
/// display-mm figures reach a ~constant LIGHT_AUG_REACH_TILES, ground-length
/// legs (directional lights) reach range_m metres = range_m·2^z/(cosφ·C) tiles.
/// Never below the mm bound — a cell with figures always reaches at least the
/// display-sized ones.
pub fn lightReachTiles(range_m: f64, z: u8, lat: f64) f64 {
    if (range_m <= 0) return LIGHT_AUG_REACH_TILES;
    const cos_lat = @max(@cos(lat * std.math.pi / 180.0), 1e-6);
    const scale: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));
    return @max(LIGHT_AUG_REACH_TILES, range_m * scale / (cos_lat * EARTH_CIRCUM_M));
}

/// A box in degrees: min_lon, min_lat, max_lon, max_lat.
pub const LonLatBox = [4]f64;

/// A meridional span may contain an anchor at either end. A ground
/// length projects farthest from the equator, even if the maximum range
/// and the most poleward anchor happen to belong to different lights.
pub fn lightBoxReachTiles(range_m: f64, z: u8, box: LonLatBox) f64 {
    return lightReachTiles(range_m, z, lightLatitude(box));
}

pub fn lightLatitude(box: ?LonLatBox) f64 {
    const b = box orelse return 90;
    return @max(@abs(b[1]), @abs(b[3]));
}

/// Include anchors whose figures can enter this tile. The projected
/// offset is measured at the anchor, rather than the tile it reaches.
/// Inverse Mercator changes latitude by cos(latitude) per radian of
/// projected distance. Use the largest possible derivative over the
/// search interval, including steps towards the equator.
pub fn lightSearchBounds(tb: LonLatBox, reach: f64) LonLatBox {
    const pad = @max(reach, @as(f64, @floatFromInt(BUFFER)) / @as(f64, @floatFromInt(EXTENT)));
    const lon = (tb[2] - tb[0]) * pad;
    const nearer = if (tb[1] > 0) tb[1] else if (tb[3] < 0) -tb[3] else 0;
    const lat = lon * @cos(@max(0, nearer - lon) * std.math.pi / 180.0);
    const south = tb[1] - lat;
    const north = tb[3] + lat;
    // lonLatToWorld clamps the anchors of polar lights at the map edge.
    return .{ tb[0] - lon, if (south <= -max_lat) -90 else south, tb[2] + lon, if (north >= max_lat) 90 else north };
}

test "the last tile of a light leg still finds its anchor towards the pole" {
    // Project a 10 NM leg along a meridian towards the equator. The
    // last tile is more than 177 tiles from the source at this scale.
    const z = 17;
    for ([_]f64{ 70, -70 }) |lat| {
        const lon = 0.001;
        const w = lonLatToWorld(lon, lat);
        const delta = 18520 / (@cos(lat * std.math.pi / 180) * EARTH_CIRCUM_M);
        const y = if (lat > 0) w[1] + delta else w[1] - delta;
        const tx: u32 = @intFromFloat(@floor(w[0] * (1 << z)));
        const ty: u32 = @intFromFloat(@floor(y * (1 << z)));
        const tb = tileBoundsLonLat(z, tx, ty);
        const q = lightSearchBounds(tb, lightReachTiles(18520, z, lat));
        try std.testing.expect(touches(q, .{ lon, lat, lon, lat }));
        try std.testing.expect(!touches(q, .{ lon, lat * 1.001, lon, lat * 1.001 }));
    }
}

/// True when two boxes have a point in common. One branch for the four sides,
/// as the loop over all features of a cell asks this for each tile.
pub inline fn touches(a: LonLatBox, b: LonLatBox) bool {
    const lo: @Vector(4, f64) = .{ a[0], a[1], b[0], b[1] };
    const hi: @Vector(4, f64) = .{ b[2], b[3], a[2], a[3] };
    return !@reduce(.Or, lo > hi);
}

/// Inclusive tile box used for clipping (extent +/- buffer).
pub const Box = struct {
    min: i32,
    max: i32,
    pub fn default(extent: i32, buffer: i32) Box {
        return .{ .min = -buffer, .max = extent + buffer };
    }
};

// ---- polygon clip (Sutherland-Hodgman) ----------------------------------

const Edge = enum { left, right, top, bottom };

fn inside(p: mvt.Point, edge: Edge, b: Box) bool {
    return switch (edge) {
        .left => p.x >= b.min,
        .right => p.x <= b.max,
        .top => p.y >= b.min,
        .bottom => p.y <= b.max,
    };
}

fn intersect(a: mvt.Point, c: mvt.Point, edge: Edge, b: Box) mvt.Point {
    const ax: f64 = @floatFromInt(a.x);
    const ay: f64 = @floatFromInt(a.y);
    const cx: f64 = @floatFromInt(c.x);
    const cy: f64 = @floatFromInt(c.y);
    // The clip boundary is an exact integer; use it directly (no round needed) and
    // hardware-round only the interpolated coordinate (see roundI32 — @round
    // compiled to a software routine on the baseline musl target).
    const bi: i32 = switch (edge) {
        .left, .top => b.min,
        .right, .bottom => b.max,
    };
    const bound: f64 = @floatFromInt(bi);
    return switch (edge) {
        .left, .right => blk: {
            const t = (bound - ax) / (cx - ax);
            break :blk .{ .x = bi, .y = roundI32(ay + t * (cy - ay)) };
        },
        .top, .bottom => blk: {
            const t = (bound - ay) / (cy - ay);
            break :blk .{ .x = roundI32(ax + t * (cx - ax)), .y = bi };
        },
    };
}

fn clipEdge(a: Allocator, ring: []const mvt.Point, edge: Edge, b: Box, out: *std.ArrayList(mvt.Point)) !void {
    out.clearRetainingCapacity();
    if (ring.len == 0) return;
    // Sutherland-Hodgman emits at most two vertices per input vertex (a crossing
    // intersection plus the vertex itself), so reserve the worst case once and
    // append without a per-vertex capacity check — append was ~13% of the bake.
    try out.ensureTotalCapacity(a, ring.len * 2);
    var prev = ring[ring.len - 1];
    for (ring) |cur| {
        const cur_in = inside(cur, edge, b);
        const prev_in = inside(prev, edge, b);
        if (cur_in) {
            if (!prev_in) out.appendAssumeCapacity(intersect(prev, cur, edge, b));
            out.appendAssumeCapacity(cur);
        } else if (prev_in) {
            out.appendAssumeCapacity(intersect(prev, cur, edge, b));
        }
        prev = cur;
    }
}

/// Clip a polygon ring to the tile box. Returns the clipped ring (may be empty).
/// Caller owns the result (allocate via an arena).
pub fn clipPolygon(a: Allocator, ring: []const mvt.Point, b: Box) ![]mvt.Point {
    var buf_a = std.ArrayList(mvt.Point).empty;
    var buf_b = std.ArrayList(mvt.Point).empty;
    // Clip the first edge straight from the caller's ring (no copy into a working
    // buffer first), then ping-pong the remaining three edges between buf_a/buf_b.
    try clipEdge(a, ring, .left, b, &buf_a);
    var src = &buf_a;
    var dst = &buf_b;
    for ([_]Edge{ .right, .top, .bottom }) |edge| {
        try clipEdge(a, src.items, edge, b, dst);
        const tmp = src;
        src = dst;
        dst = tmp;
    }
    return src.items;
}

// ---- line clip (Liang-Barsky, per segment) ------------------------------

/// Clip a polyline to the tile box, producing zero or more sub-lines.
/// Caller owns the result (allocate via an arena).
pub fn clipLine(a: Allocator, line: []const mvt.Point, b: Box) ![][]mvt.Point {
    var parts = std.ArrayList([]mvt.Point).empty;
    if (line.len < 2) return parts.items;
    var cur = std.ArrayList(mvt.Point).empty;
    var i: usize = 0;
    while (i + 1 < line.len) : (i += 1) {
        const seg = clipSegment(line[i], line[i + 1], b);
        if (seg) |s| {
            if (cur.items.len == 0) {
                try cur.append(a, s.a);
                try cur.append(a, s.b);
            } else if (eqPt(cur.items[cur.items.len - 1], s.a)) {
                try cur.append(a, s.b);
            } else {
                try parts.append(a, cur.items);
                cur = std.ArrayList(mvt.Point).empty;
                try cur.append(a, s.a);
                try cur.append(a, s.b);
            }
            // A segment clipped at its far end leaves the box here; close the run so a
            // poke-out/re-entry near the same boundary point isn't bridged into one run
            // (matches Go tile.ClipLine seg.exited and our own clipLinePhased).
            if (s.exited) {
                try parts.append(a, cur.items);
                cur = std.ArrayList(mvt.Point).empty;
            }
        } else if (cur.items.len > 0) {
            try parts.append(a, cur.items);
            cur = std.ArrayList(mvt.Point).empty;
        }
    }
    if (cur.items.len > 0) try parts.append(a, cur.items);
    return parts.items;
}

/// Clip a projected line to a tile box and simplify each surviving run (dropping
/// runs shorter than 2 points). The common "clip a line for this tile" composite.
pub fn clipSimplifyLine(a: Allocator, proj: []const mvt.Point, box: Box, detail: Detail) ![]const []const mvt.Point {
    const sub = try clipLine(a, proj, box);
    var out = std.ArrayList([]const mvt.Point).empty;
    for (sub) |run| {
        const s = try simplifyRing(a, run, detail);
        if (s.len >= 2) try out.append(a, s);
    }
    return out.items;
}

fn eqPt(a: mvt.Point, b: mvt.Point) bool {
    return a.x == b.x and a.y == b.y;
}

const ClippedSeg = struct { a: mvt.Point, b: mvt.Point, exited: bool };

fn clipSegment(p0: mvt.Point, p1: mvt.Point, b: Box) ?ClippedSeg {
    var t0: f64 = 0;
    var t1: f64 = 1;
    const x0: f64 = @floatFromInt(p0.x);
    const y0: f64 = @floatFromInt(p0.y);
    // A damaged tile has points whose difference is more than 32 bits.
    const dx = @as(f64, @floatFromInt(p1.x)) - x0;
    const dy = @as(f64, @floatFromInt(p1.y)) - y0;
    const lo: f64 = @floatFromInt(b.min);
    const hi: f64 = @floatFromInt(b.max);

    const checks = [_][2]f64{
        .{ -dx, x0 - lo }, // left:   x >= lo
        .{ dx, hi - x0 }, // right:  x <= hi
        .{ -dy, y0 - lo }, // top:    y >= lo
        .{ dy, hi - y0 }, // bottom: y <= hi
    };
    for (checks) |c| {
        const p = c[0];
        const q = c[1];
        if (p == 0) {
            if (q < 0) return null; // parallel & outside
        } else {
            const r = q / p;
            if (p < 0) {
                if (r > t1) return null;
                if (r > t0) t0 = r;
            } else {
                if (r < t0) return null;
                if (r < t1) t1 = r;
            }
        }
    }
    const nx0 = x0 + t0 * dx;
    const ny0 = y0 + t0 * dy;
    const nx1 = x0 + t1 * dx;
    const ny1 = y0 + t1 * dy;
    return .{
        .a = .{ .x = roundI32(nx0), .y = roundI32(ny0) },
        .b = .{ .x = roundI32(nx1), .y = roundI32(ny1) },
        .exited = t1 < 1.0, // far end was clipped -> the polyline leaves the box here
    };
}

// ---- phase-stable line clip (float; for along-line symbology) -------------
//
// Complex (symbolised) linestyles are tessellated per zoom by walking the line
// by arc length. To keep a dash/symbol pattern continuous across a tile boundary
// the clip must report, per in-box run, the cumulative arc length at the run's
// first vertex (arc0). This is the float counterpart of clipLine; emitComplexLine
// quantises the float results to mvt.Point at emit. Mirrors Go tile.ClipLinePhased.

/// A float tile-space point (unrounded), for the arc-length / phased-clip path.
pub const FPoint = struct { x: f64, y: f64 };

/// Quantise a float tile point to an integer mvt.Point (same rounding as project).
pub fn quantizeF(p: FPoint) mvt.Point {
    return .{ .x = roundI32(p.x), .y = roundI32(p.y) };
}

/// Project a normalised web-mercator world coord to UNROUNDED tile-local float
/// coordinates (the float counterpart of worldToTile).
pub fn worldToTileF(w: [2]f64, z: u8, tx: u32, ty: u32, extent: i32) FPoint {
    const scale = @as(f64, @floatFromInt(@as(u64, 1) << @intCast(z)));
    const ext: f64 = @floatFromInt(extent);
    return .{
        .x = (w[0] * scale - @as(f64, @floatFromInt(tx))) * ext,
        .y = (w[1] * scale - @as(f64, @floatFromInt(ty))) * ext,
    };
}

const ClippedSegF = struct { a: FPoint, b: FPoint, t0: f64, exited: bool };

fn clipSegmentF(a: FPoint, c: FPoint, b: Box) ?ClippedSegF {
    const dx = c.x - a.x;
    const dy = c.y - a.y;
    var t0: f64 = 0;
    var t1: f64 = 1;
    const lo: f64 = @floatFromInt(b.min);
    const hi: f64 = @floatFromInt(b.max);
    const p = [4]f64{ -dx, dx, -dy, dy };
    const q = [4]f64{ a.x - lo, hi - a.x, a.y - lo, hi - a.y };
    for (p, q) |pi, qi| {
        if (pi == 0) {
            if (qi < 0) return null; // parallel & outside
            continue;
        }
        const t = qi / pi;
        if (pi < 0) {
            if (t > t1) return null;
            if (t > t0) t0 = t;
        } else {
            if (t < t0) return null;
            if (t < t1) t1 = t;
        }
    }
    return .{
        .a = .{ .x = a.x + t0 * dx, .y = a.y + t0 * dy },
        .b = .{ .x = a.x + t1 * dx, .y = a.y + t1 * dy },
        .t0 = t0,
        .exited = t1 < 1.0,
    };
}

fn approxEqF(a: FPoint, b: FPoint) bool {
    return @abs(a.x - b.x) < 1e-6 and @abs(a.y - b.y) < 1e-6;
}

/// One clipped polyline run plus the cumulative arc length at its first vertex.
pub const PhasedRun = struct { points: []FPoint, arc0: f64 };

/// Clip a polyline to the tile box, returning the in-box runs; each run carries
/// arc0 = the arc length from the polyline's first vertex to the run's first vertex
/// (so a dash/symbol period lines up across tile boundaries). `arc[i]` is the
/// cumulative arc length at `pts[i]` and must be the same length as `pts`.
pub fn clipLinePhased(alloc: Allocator, pts: []const FPoint, arc: []const f64, b: Box) ![]PhasedRun {
    var runs = std.ArrayList(PhasedRun).empty;
    if (pts.len < 2) return runs.items;
    var cur = std.ArrayList(FPoint).empty;
    var cur_arc0: f64 = 0;
    var i: usize = 0;
    while (i + 1 < pts.len) : (i += 1) {
        const da = arc[i + 1] - arc[i];
        const seg = clipSegmentF(pts[i], pts[i + 1], b) orelse {
            if (cur.items.len > 0) {
                try runs.append(alloc, .{ .points = cur.items, .arc0 = cur_arc0 });
                cur = std.ArrayList(FPoint).empty;
            }
            continue;
        };
        const arc_a = arc[i] + seg.t0 * da;
        if (cur.items.len == 0) {
            cur_arc0 = arc_a;
            try cur.append(alloc, seg.a);
            try cur.append(alloc, seg.b);
        } else if (approxEqF(cur.items[cur.items.len - 1], seg.a)) {
            try cur.append(alloc, seg.b);
        } else {
            try runs.append(alloc, .{ .points = cur.items, .arc0 = cur_arc0 });
            cur = std.ArrayList(FPoint).empty;
            cur_arc0 = arc_a;
            try cur.append(alloc, seg.a);
            try cur.append(alloc, seg.b);
        }
        if (seg.exited) {
            try runs.append(alloc, .{ .points = cur.items, .arc0 = cur_arc0 });
            cur = std.ArrayList(FPoint).empty;
        }
    }
    if (cur.items.len > 0) try runs.append(alloc, .{ .points = cur.items, .arc0 = cur_arc0 });
    return runs.items;
}

test "roundI32 matches Go math.Round (ties away from zero, no v+0.5 FP edge)" {
    const t = std.testing;
    // Standard ties away from zero.
    try t.expectEqual(@as(i32, 1), roundI32(0.5));
    try t.expectEqual(@as(i32, -1), roundI32(-0.5));
    try t.expectEqual(@as(i32, 3), roundI32(2.5));
    try t.expectEqual(@as(i32, -3), roundI32(-2.5));
    try t.expectEqual(@as(i32, 2), roundI32(2.4));
    try t.expectEqual(@as(i32, 0), roundI32(0.0));
    try t.expectEqual(@as(i32, 7), roundI32(6.6));
    // The FP edge: the largest double below 0.5 must round to 0 (math.Round does), NOT
    // to 1 as a `v + 0.5` trick would (0.499…94 + 0.5 ties to 1.0 in double).
    const just_below_half = std.math.nextAfter(f64, 0.5, 0.0);
    try t.expectEqual(@as(i32, 0), roundI32(just_below_half));
    try t.expectEqual(@as(i32, 0), roundI32(-just_below_half));
    // The largest double below 2.5 rounds to 2 (nearest), not 3.
    try t.expectEqual(@as(i32, 2), roundI32(std.math.nextAfter(f64, 2.5, 2.0)));
}

test "clipLinePhased keeps arc phase across the box boundary" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const box = Box{ .min = 0, .max = 100 };

    // A horizontal line from x=-50 to x=250 at y=50: enters the box at x=0 (arc 50
    // from the start) and exits at x=100. One run, arc0 = 50.
    const pts = [_]FPoint{ .{ .x = -50, .y = 50 }, .{ .x = 250, .y = 50 } };
    const arc = [_]f64{ 0, 300 };
    const runs = try clipLinePhased(a, &pts, &arc, box);
    try t.expectEqual(@as(usize, 1), runs.len);
    try t.expectApproxEqAbs(@as(f64, 50), runs[0].arc0, 1e-9);
    try t.expectEqual(@as(usize, 2), runs[0].points.len);
    try t.expectApproxEqAbs(@as(f64, 0), runs[0].points[0].x, 1e-9);
    try t.expectApproxEqAbs(@as(f64, 100), runs[0].points[1].x, 1e-9);

    // A line that exits the box and re-enters yields two runs, each with its own
    // arc0: across the top (y=-50, fully outside) then back in.
    const pts2 = [_]FPoint{
        .{ .x = 10, .y = 50 }, .{ .x = 10, .y = -50 }, // up and out
        .{ .x = 90, .y = -50 }, .{ .x = 90, .y = 50 }, // across (out) and back in
    };
    // arc: 0,100,180,280
    const arc2 = [_]f64{ 0, 100, 180, 280 };
    const runs2 = try clipLinePhased(a, &pts2, &arc2, box);
    try t.expectEqual(@as(usize, 2), runs2.len);
    try t.expectApproxEqAbs(@as(f64, 0), runs2[0].arc0, 1e-9); // first run starts at the line's start
    try t.expect(runs2[1].arc0 > 180); // second run re-enters partway along the last segment
}

// ---- per-tile simplification (Go bake.go quantizeRing/douglasPeucker) ----
//
// A dense S-57 coastline can carry 100k+ vertices into one tile and blow MapLibre's
// 65535-vertex-per-fill-segment cap, so the whole polygon silently fails to render.
// Mirror the Go baker: Douglas-Peucker (½-px tolerance) then drop exact consecutive
// duplicates + collinear midpoints. Points are already on the integer MVT grid here
// (worldToTile rounds), so the math is exact integer (no separate quantize step).
//
// How hard a given tile is generalized is the caller's `Detail`: a chart's own
// band window keeps that Go-parity resolution, the fill-down zooms below it get
// a coarser one (see Detail.fill_down).

/// One display pixel in extent units, against the 512 CSS-px tile S-52 display
/// sizes are defined for: EXTENT/512 = 8. PX2 is its square, the unit for ring
/// areas. This is the tighter of the two tile sizes in play — the native pixel
/// surfaces draw 256 px/tile, where the same threshold is worth a quarter the
/// display area — so a limit stated in these units errs toward keeping geometry.
pub const PX: i32 = @divExact(EXTENT, 512);
pub const PX2: i64 = @as(i64, PX) * PX;

/// How hard a tile's geometry is generalized. Both knobs are in tile extent
/// units, so the math stays exact integer and a bake is reproducible.
pub const Detail = struct {
    /// Douglas-Peucker tolerance SQUARED (perpendicular distance^2).
    eps2: i128,
    /// Smallest |shoelace| (twice the signed area) a polygon ring may have and
    /// still be emitted. 0 keeps every ring, however small.
    min_area2: i64,
    /// The zooms by which the tolerance is coarser than that of `native`, for
    /// lines that have ranks (Keep).
    coarser: u8 = 0,

    /// The detail for a line that a rank made simple already: a second pass on
    /// the part in one tile would again drop other points on each side.
    pub fn ranked(d: Detail) Detail {
        return .{ .eps2 = 0, .min_area2 = d.min_area2, .coarser = d.coarser };
    }

    /// A tile inside its chart's own band window: Go's simplifyTolerance = 4.0
    /// (~½ display px at extent 4096), every ring kept whatever its size. What
    /// the baker has always emitted, and what it keeps emitting there.
    pub const native: Detail = .{ .eps2 = 16, .min_area2 = 0 };

    /// A tile baked BELOW its chart's band window — the fill-down zooms, where a
    /// chart is displayed at a scale it was never compiled for and carries detail
    /// two orders of magnitude past what the display resolves. One display px of
    /// DP (4x the squared tolerance) and a 2 display px^2 floor on polygon rings:
    /// under that a ring is a triangle pair covering a pixel and a half, costing
    /// a decode, a tessellation and a GPU upload to draw nothing. On a Great
    /// Lakes z4 tile the floor takes 90% of the depth-area rings.
    pub const fill_down: Detail = .{ .eps2 = 4 * 16, .min_area2 = 2 * 2 * PX2, .coarser = 1 };
};

/// Twice the signed area of a ring (shoelace). Sign follows winding; y is down,
/// so positive is clockwise (exterior) per the MVT spec. Exact in i64 — a ring
/// out of the clip box spans at most EXTENT + 2*BUFFER per axis.
pub fn ringArea2(ring: []const mvt.Point) i64 {
    if (ring.len < 3) return 0;
    var acc: i64 = 0;
    var j = ring.len - 1;
    for (ring, 0..) |p, i| {
        const q = ring[j];
        acc += @as(i64, q.x) * p.y - @as(i64, p.x) * q.y;
        j = i;
    }
    return acc;
}

/// Whether a ring is big enough to emit under `detail` — the sub-pixel cull.
/// A ring is judged only against its OWN size, which is what makes the cull safe
/// for holes: a hole is strictly smaller than the ring containing it (before the
/// clip and after, since both are cut by the same box), so an outer ring that
/// survives may lose holes, and one that is dropped takes every hole with it.
/// There is no ring order in which an orphan hole can be left behind.
pub fn ringVisible(ring: []const mvt.Point, detail: Detail) bool {
    if (detail.min_area2 == 0) return true;
    return @abs(ringArea2(ring)) >= detail.min_area2;
}

/// Drop exact consecutive duplicates and collinear midpoints (lossless at integer
/// resolution) — Go's quantizePts. Use directly as the no-DP fallback (quantizeRingExact).
pub fn dedupCollinear(a: Allocator, pts: []const mvt.Point) ![]mvt.Point {
    var out = std.ArrayList(mvt.Point).empty;
    for (pts) |q| {
        const n = out.items.len;
        if (n > 0 and out.items[n - 1].x == q.x and out.items[n - 1].y == q.y) continue;
        if (n >= 2) {
            const aa = out.items[n - 2];
            const bb = out.items[n - 1];
            const cross = @as(i64, bb.x - aa.x) * @as(i64, q.y - aa.y) - @as(i64, bb.y - aa.y) * @as(i64, q.x - aa.x);
            if (cross == 0) { // b is collinear with a->q: replace the midpoint
                out.items[n - 1] = q;
                continue;
            }
        }
        try out.append(a, q);
    }
    return out.items;
}

/// Douglas-Peucker on integer tile coords (perp dist^2 vs `eps2`), keeping the
/// first/last vertex. Iterative (explicit stack). Returns kept points.
pub fn douglasPeucker(a: Allocator, pts: []const mvt.Point, eps2: i128) ![]mvt.Point {
    const n = pts.len;
    if (n < 3) return a.dupe(mvt.Point, pts);
    const keep = try a.alloc(bool, n);
    @memset(keep, false);
    keep[0] = true;
    keep[n - 1] = true;
    var stack = std.ArrayList([2]usize).empty;
    defer stack.deinit(a);
    try stack.append(a, .{ 0, n - 1 });
    while (stack.pop()) |seg| {
        const s = seg[0];
        const e = seg[1];
        if (e <= s + 1) continue;
        const ax: i64 = pts[s].x;
        const ay: i64 = pts[s].y;
        const dx: i64 = @as(i64, pts[e].x) - ax;
        const dy: i64 = @as(i64, pts[e].y) - ay;
        const den: i128 = @as(i128, dx) * dx + @as(i128, dy) * dy; // segment length^2
        var best: i128 = -1;
        var besti: usize = s;
        var i = s + 1;
        while (i < e) : (i += 1) {
            const ex: i64 = @as(i64, pts[i].x) - ax;
            const ey: i64 = @as(i64, pts[i].y) - ay;
            // den constant within this segment, so argmax(perp dist) = argmax(num^2)
            // for den>0, or argmax(ex^2+ey^2) for a degenerate segment.
            //
            // i128 DELIBERATELY. Tracking |num| in i64 and squaring once per
            // segment is the same argmax and measurably cheaper per point — it
            // takes this loop out of compiler_rt on arm64. It was measured at
            // no wall-clock gain (1.00-1.06x over a 1,200-chart bake), and it
            // is only safe while every coordinate is tile-local: a Point is
            // i32, `project` states its output may fall outside [0,extent],
            // and ex*dy on unclipped input overflows i64 where this does not.
            // Silent geometry corruption is not worth a gain that did not show
            // up in a measurement.
            const metric: i128 = if (den == 0)
                @as(i128, ex) * ex + @as(i128, ey) * ey
            else blk: {
                const num: i128 = @as(i128, ex) * dy - @as(i128, ey) * dx;
                break :blk num * num;
            };
            if (metric > best) {
                best = metric;
                besti = i;
            }
        }
        const exceeds = if (den == 0) best > eps2 else best > eps2 * den;
        if (exceeds) {
            keep[besti] = true;
            try stack.append(a, .{ s, besti });
            try stack.append(a, .{ besti, e });
        }
    }
    // Count first, allocate once. Appending a point at a time regrew this list
    // log2(n) times per line, and a bake runs it for every line in every tile
    // of every cell. On Android that was the top of the bake profile: the
    // reallocs' memset plus malloc/free was ~8% of cycles.
    var n_keep: usize = 0;
    for (keep) |k| {
        if (k) n_keep += 1;
    }
    var out = std.ArrayList(mvt.Point).empty;
    try out.ensureTotalCapacityPrecise(a, n_keep);
    for (pts, 0..) |p, k| if (keep[k]) out.appendAssumeCapacity(p);
    return out.items;
}

// ---- the rank of a point ----------------------------------------------------
//
// Douglas-Peucker keeps the first and the last point of its input. Two areas that
// share a line start their rings at different points of it, and each tile cuts
// them at another place. So a pass for each ring in each tile keeps other points
// on each side of the line, with thin gaps and overlaps between the two areas.
//
// So the pass runs one time, on each edge of the chart from node to node, and
// gives each point the first zoom that keeps it: its rank. All areas and lines on
// the edge, in all tiles, then keep the same points.

/// The rank of a point that each tile keeps, such as a node.
pub const RANK_ALWAYS: u8 = 0;

const Farthest = struct { d2: f64 = -1, index: usize = 0 };

/// Long chains give independent distances. Compare in groups of four but
/// remember the earliest point across lanes. Equal distances must choose
/// the same split as the forward scalar walk, including a closed edge.
fn farthest(points: []const [2]f64, start: [2]f64, dx: f64, dy: f64, len2: f64) Farthest {
    var out: Farthest = .{};
    var i: usize = 0;
    if (points.len >= 16 and points.len <= std.math.maxInt(u32)) {
        const F = @Vector(4, f64);
        const I = @Vector(4, u32);
        var maxes: F = @splat(-1);
        var ids: I = @splat(0);
        const x: F = @splat(start[0]);
        const y: F = @splat(start[1]);
        const sx: F = @splat(dx);
        const sy: F = @splat(dy);
        const d: F = @splat(len2);
        while (i + 4 <= points.len) : (i += 4) {
            const xy: @Vector(8, f64) = @bitCast(points[i..][0..4].*);
            const ex = @shuffle(f64, xy, undefined, @Vector(4, i32){ 0, 2, 4, 6 }) - x;
            const ey = @shuffle(f64, xy, undefined, @Vector(4, i32){ 1, 3, 5, 7 }) - y;
            const cross = ex * sy - ey * sx;
            const d2 = if (len2 == 0) ex * ex + ey * ey else cross * cross / d;
            const better = d2 > maxes;
            const id: I = @splat(@intCast(i));
            ids = @select(u32, better, id + I{ 0, 1, 2, 3 }, ids);
            maxes = @select(f64, better, d2, maxes);
        }
        inline for (0..4) |j| {
            if (maxes[j] > out.d2 or (maxes[j] == out.d2 and ids[j] < out.index))
                out = .{ .d2 = maxes[j], .index = ids[j] };
        }
    }
    for (points[i..], i..) |p, j| {
        const ex = p[0] - start[0];
        const ey = p[1] - start[1];
        const n = ex * dy - ey * dx;
        const d2 = if (len2 == 0) ex * ex + ey * ey else n * n / len2;
        if (d2 > out.d2) out = .{ .d2 = d2, .index = j };
    }
    return out;
}

/// Gives the rank of each point of an edge in world coords. A tile of zoom z
/// keeps a point with a rank of at most z + 1 minus Detail.coarser. The tolerance
/// is that of Detail.native.
pub fn edgeRanks(a: Allocator, pts: []const [2]f64, ranks: []u8) !void {
    std.debug.assert(pts.len == ranks.len);
    if (pts.len == 0) return;
    ranks[0] = RANK_ALWAYS;
    ranks[pts.len - 1] = RANK_ALWAYS;
    if (pts.len < 3) return;
    const Part = struct { s: usize, e: usize, rank: u8 };
    var stack = std.ArrayList(Part).empty;
    defer stack.deinit(a);
    try stack.append(a, .{ .s = 0, .e = pts.len - 1, .rank = 1 });
    while (stack.pop()) |part| {
        if (part.e <= part.s + 1) continue;
        const p0 = pts[part.s];
        const dx = pts[part.e][0] - p0[0];
        const dy = pts[part.e][1] - p0[1];
        const len2 = dx * dx + dy * dy;
        const best = farthest(pts[part.s + 1 .. part.e], p0, dx, dy, len2);
        const at = part.s + 1 + best.index;
        // A point never outlives the one that split its line, so each tile has a
        // result that Douglas-Peucker gives.
        const rank = @max(part.rank, rankOf(best.d2));
        ranks[at] = rank;
        if (at > part.s + 1) try stack.append(a, .{ .s = part.s, .e = at, .rank = rank });
        if (part.e > at + 1) try stack.append(a, .{ .s = at, .e = part.e, .rank = rank });
    }
}

/// The rank for a distance (squared, in world coords) from the simpler line: 1
/// plus the first zoom where it is above the tolerance.
fn rankOf(d2: f64) u8 {
    // With a tolerance of 4 and an extent of 4096, one step in
    // zoom covers exactly two binary exponents of squared distance.
    // Near a power of two, use the original calculation: rounding the
    // square root and logarithm can put a split on the threshold.
    if (comptime EXTENT == 4096 and Detail.native.eps2 == 16) {
        const bits: u64 = @bitCast(d2);
        const fraction = bits & ((1 << 52) - 1);
        const exponent: i32 = @as(i32, @intCast(bits >> 52)) - 1023;
        if (exponent >= -560 and exponent < 0 and fraction > 1024 and fraction < (1 << 52) - 1024) {
            return @intCast(std.math.clamp(-9 - @divFloor(exponent, 2), 1, 255));
        }
    }
    return scalarRank(d2);
}

fn scalarRank(d2: f64) u8 {
    const units = @sqrt(d2) * EXTENT; // at zoom 0
    const tolerance = @sqrt(@as(f64, @floatFromInt(Detail.native.eps2)));
    if (!(units > 0)) return 255;
    const zoom = @floor(@log2(tolerance / units)) + 1;
    return @intFromFloat(std.math.clamp(zoom + 1, 1, 255));
}

/// The points of a line that a tile keeps, by their rank.
pub const Keep = struct {
    ranks: []const u8,
    /// The largest rank that stays.
    most: u8,

    pub fn init(ranks: []const u8, z: u8, detail: Detail) ?Keep {
        return if (ranks.len == 0) null else .{ .ranks = ranks, .most = z + 1 -| detail.coarser };
    }

    /// The kept points of the run `i` of BOX_POINTS points, in `out`.
    fn of(k: Keep, pts: []const [2]f64, i: usize, out: *[BOX_POINTS][2]f64) []const [2]f64 {
        const end = @min(pts.len, (i + 1) * BOX_POINTS);
        var n: usize = 0;
        for (pts[i * BOX_POINTS .. end], k.ranks[i * BOX_POINTS .. end]) |p, r| {
            out[n] = p;
            n += @intFromBool(r <= k.most);
        }
        return out[0..n];
    }
};

/// Simplify a clipped ring/line (Go quantizeRing): Douglas-Peucker at `detail`'s
/// tolerance then collinear/duplicate removal. Caller falls back to dedupCollinear
/// (quantizeRingExact) when this collapses a ring below its minimum vertex count.
///
/// The ends of the input stay, so the result depends on where the clip cut the
/// line. A line that two areas share needs ranks instead (edgeRanks).
pub fn simplifyRing(a: Allocator, pts: []const mvt.Point, detail: Detail) ![]mvt.Point {
    if (detail.eps2 == 0) return dedupCollinear(a, pts);
    return dedupCollinear(a, try douglasPeucker(a, pts, detail.eps2));
}

// ---- tests --------------------------------------------------------------

test "project Annapolis lands in the expected z14 tile" {
    // Annapolis harbour; the reference tile we use elsewhere is z14/4711/6262.
    const z: u8 = 14;
    const w = lonLatToWorld(-76.482, 38.978);
    const scale: f64 = @floatFromInt(@as(u64, 1) << z);
    const tx: u32 = @intFromFloat(@floor(w[0] * scale));
    const ty: u32 = @intFromFloat(@floor(w[1] * scale));
    try std.testing.expectEqual(@as(u32, 4711), tx);
    try std.testing.expectEqual(@as(u32, 6262), ty);

    // Local coords land inside the tile.
    const p = project(-76.482, 38.978, z, tx, ty, EXTENT);
    try std.testing.expect(p.x >= 0 and p.x <= EXTENT);
    try std.testing.expect(p.y >= 0 and p.y <= EXTENT);
}

test "polygon clip keeps an inside square and clips an overhang" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const b = Box.default(EXTENT, BUFFER);

    // Fully inside -> unchanged vertex count.
    const inside_sq = [_]mvt.Point{
        .{ .x = 100, .y = 100 }, .{ .x = 200, .y = 100 },
        .{ .x = 200, .y = 200 }, .{ .x = 100, .y = 200 },
    };
    const r1 = try clipPolygon(a, &inside_sq, b);
    try std.testing.expectEqual(@as(usize, 4), r1.len);

    // Spanning the right edge -> clipped to <= max+? all x within box.
    const overhang = [_]mvt.Point{
        .{ .x = 4000, .y = 100 }, .{ .x = 5000, .y = 100 },
        .{ .x = 5000, .y = 200 }, .{ .x = 4000, .y = 200 },
    };
    const r2 = try clipPolygon(a, &overhang, b);
    try std.testing.expect(r2.len >= 4);
    for (r2) |p| try std.testing.expect(p.x <= b.max);
}

test "line clip splits a line that exits and re-enters" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const b = Box.default(EXTENT, BUFFER);

    // In -> out -> in: should yield two sub-lines.
    const line = [_]mvt.Point{
        .{ .x = 100, .y = 100 },
        .{ .x = 9000, .y = 100 }, // way outside (right)
        .{ .x = 200, .y = 200 },
    };
    const parts = try clipLine(a, &line, b);
    try std.testing.expectEqual(@as(usize, 2), parts.len);
    for (parts) |part| for (part) |p| {
        try std.testing.expect(p.x >= b.min and p.x <= b.max);
    };
}

test "Detail.native is the Go-parity resolution: ½ px DP, no ring cull" {
    const t = std.testing;
    // The native tolerance is the one every tile inside a chart's band window has
    // always been simplified at — pin it, since a drift here re-baselines every
    // native-band tile in every archive.
    try t.expectEqual(@as(i128, 16), Detail.native.eps2);
    try t.expectEqual(@as(i64, 0), Detail.native.min_area2);
    // 1 display px = 8 extent units at the 512 CSS-px tile; fill_down's DP is one
    // full px (8^2 = 64) and its ring floor 2 px^2 (|shoelace| = 2 * 2 * 64).
    try t.expectEqual(@as(i32, 8), PX);
    try t.expectEqual(@as(i128, 64), Detail.fill_down.eps2);
    try t.expectEqual(@as(i64, 256), Detail.fill_down.min_area2);
}

test "ring cull: sub-pixel rings drop at fill_down, survive at native" {
    const t = std.testing;
    // 2 x 2 extent units = ¼ x ¼ display px: |shoelace| 8, far under the floor.
    const speck = [_]mvt.Point{
        .{ .x = 100, .y = 100 }, .{ .x = 102, .y = 100 },
        .{ .x = 102, .y = 102 }, .{ .x = 100, .y = 102 },
    };
    try t.expectEqual(@as(u64, 8), @abs(ringArea2(&speck)));
    try t.expect(!ringVisible(&speck, Detail.fill_down));
    try t.expect(ringVisible(&speck, Detail.native)); // native culls nothing

    // Exactly the 2 px^2 floor (16 x 16 extent units = 2 x 2 display px,
    // |shoelace| 512) is kept — the test is >=, so the threshold itself survives.
    const at_floor = [_]mvt.Point{
        .{ .x = 0, .y = 0 },   .{ .x = 16, .y = 0 },
        .{ .x = 16, .y = 16 }, .{ .x = 0, .y = 16 },
    };
    try t.expectEqual(@as(u64, 512), @abs(ringArea2(&at_floor)));
    try t.expect(ringVisible(&at_floor, Detail.fill_down));

    // A ring just under it (11 x 11 units, |shoelace| 242 < 256) goes.
    const under = [_]mvt.Point{
        .{ .x = 0, .y = 0 },   .{ .x = 11, .y = 0 },
        .{ .x = 11, .y = 11 }, .{ .x = 0, .y = 11 },
    };
    try t.expect(!ringVisible(&under, Detail.fill_down));

    // Winding must not matter: the same ring counter-clockwise reads the same.
    const ccw = [_]mvt.Point{
        .{ .x = 0, .y = 16 }, .{ .x = 16, .y = 16 },
        .{ .x = 16, .y = 0 }, .{ .x = 0, .y = 0 },
    };
    try t.expectEqual(-ringArea2(&at_floor), ringArea2(&ccw));
    try t.expect(ringVisible(&ccw, Detail.fill_down));

    // Degenerate rings (fewer than 3 points, zero area) are never "visible".
    const line = [_]mvt.Point{ .{ .x = 0, .y = 0 }, .{ .x = 4000, .y = 0 } };
    try t.expectEqual(@as(i64, 0), ringArea2(&line));
    try t.expect(!ringVisible(&line, Detail.fill_down));
}

test "a hole can never outlive the ring containing it" {
    const t = std.testing;
    // Any hole is strictly inside its outer ring, so |hole area| < |outer area|,
    // and the cull is monotone in |area| — hence "hole survives => outer survives"
    // holds for every threshold, and an orphan hole (which orientAreaRings would
    // re-wind into a spurious fill) is unreachable. Sweep nested square rings
    // across the whole size range against the fill_down floor.
    var outer_side: i32 = 3;
    while (outer_side <= 64) : (outer_side += 1) {
        const outer = [_]mvt.Point{
            .{ .x = 0, .y = 0 },                   .{ .x = outer_side, .y = 0 },
            .{ .x = outer_side, .y = outer_side }, .{ .x = 0, .y = outer_side },
        };
        var hole_side: i32 = 1;
        while (hole_side < outer_side) : (hole_side += 1) {
            const hole = [_]mvt.Point{
                .{ .x = 1, .y = 1 },                         .{ .x = 1 + hole_side, .y = 1 },
                .{ .x = 1 + hole_side, .y = 1 + hole_side }, .{ .x = 1, .y = 1 + hole_side },
            };
            try t.expect(@abs(ringArea2(&hole)) < @abs(ringArea2(&outer)));
            if (ringVisible(&hole, Detail.fill_down))
                try t.expect(ringVisible(&outer, Detail.fill_down));
        }
    }
}

test "coarser DP keeps the shape and drops the wiggle" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // A straight run with a 6-unit wiggle — over the ½ display px native tolerance
    // (4 units), under the 1 px fill_down one (8): native keeps the wiggle
    // vertices, fill_down flattens the run to its endpoints. Both keep the first
    // and last vertex.
    var pts = std.ArrayList(mvt.Point).empty;
    var i: i32 = 0;
    while (i <= 40) : (i += 1) {
        try pts.append(a, .{ .x = i * 20, .y = if (@mod(i, 2) == 0) @as(i32, 0) else 6 });
    }
    const nat = try simplifyRing(a, pts.items, Detail.native);
    const fd = try simplifyRing(a, pts.items, Detail.fill_down);
    try t.expect(fd.len < nat.len);
    try t.expectEqual(@as(usize, 2), fd.len); // collapsed to the endpoints
    try t.expectEqual(pts.items[0], fd[0]);
    try t.expectEqual(pts.items[pts.items.len - 1], fd[fd.len - 1]);

    // A real corner (40 units off the chord, 5 display px) survives BOTH — the
    // coarser tolerance drops noise, not shape.
    const corner = [_]mvt.Point{
        .{ .x = 0, .y = 0 }, .{ .x = 100, .y = 40 }, .{ .x = 200, .y = 0 },
    };
    try t.expectEqual(@as(usize, 3), (try simplifyRing(a, &corner, Detail.fill_down)).len);
}

test "line clip exit-split: retrace out and back yields two runs (Go ClipLine parity)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const b = Box.default(EXTENT, BUFFER);

    // In -> out -> back in along the SAME line: the exit and re-entry hit the box at
    // the identical boundary point, so without the exit-split the run would merge into
    // one [in, boundary, in] polyline. Go tile.ClipLine (and our clipLinePhased)
    // finalize the run on exit -> two runs. The clipped span is [in, boundary] both ways.
    const line = [_]mvt.Point{
        .{ .x = 100, .y = 2048 },
        .{ .x = 9000, .y = 2048 }, // out the right edge
        .{ .x = 100, .y = 2048 }, // retrace back in along the same line
    };
    const parts = try clipLine(a, &line, b);
    try std.testing.expectEqual(@as(usize, 2), parts.len);
    try std.testing.expectEqual(@as(usize, 2), parts[0].len);
    try std.testing.expectEqual(@as(usize, 2), parts[1].len);
    for (parts) |part| for (part) |p| {
        try std.testing.expect(p.x >= b.min and p.x <= b.max);
    };
}

test "a view takes the tile that a map takes at the same scale" {
    // A map with tiles of 512 px takes the whole part of its zoom, and its zoom is
    // one less than that of a view.
    for ([_]struct { zoom: f64, z: u8, px: f64 }{
        .{ .zoom = 14, .z = 13, .px = 512 },
        .{ .zoom = 13.99, .z = 12, .px = 1016.93 },
        .{ .zoom = 14.5, .z = 13, .px = 724.08 },
        .{ .zoom = 0.5, .z = 0, .px = 362.04 },
        .{ .zoom = -3, .z = 0, .px = 32 },
        .{ .zoom = 23.5, .z = 22, .px = 724.08 },
    }) |c| {
        try std.testing.expectEqual(c.z, viewLevel(c.zoom));
        try std.testing.expectApproxEqAbs(c.px, viewTilePx(c.zoom), 0.01);
    }
}

test "checkView rejects non-finite, huge and empty views" {
    try checkView(10, 50, 12, 256, 256);
    try checkView(-MAX_ABS_LON, -90, 0, 1, 1);
    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    for ([_][3]f64{ .{ nan, 0, 1 }, .{ 0, nan, 1 }, .{ 0, 0, nan }, .{ inf, 0, 1 }, .{ 0, -inf, 1 }, .{ 0, 0, inf }, .{ 1e300, 0, 1 }, .{ MAX_ABS_LON + 1, 0, 1 } }) |v|
        try std.testing.expectError(error.InvalidView, checkView(v[0], v[1], v[2], 1, 1));
    try std.testing.expectError(error.InvalidView, checkView(0, 0, 1, 0, 1));
    try std.testing.expectError(error.InvalidView, checkView(0, 0, 1, 1, MAX_VIEW_PX + 1));
}

test "tileAt wraps x, clamps y, and stays in the grid" {
    // lon 180 is the west edge of tile 0, not tile n.
    const e = tileAt(180, 0, 3);
    try std.testing.expectEqual(@as(u32, 0), e.x);
    try std.testing.expectApproxEqAbs(@as(f64, -180), e.lon, 1e-9);
    // One turn east is the same tile.
    try std.testing.expectEqual(tileAt(10, 20, 9).x, tileAt(370, 20, 9).x);
    try std.testing.expectEqual(tileAt(10, 20, 9).x, tileAt(-350, 20, 9).x);
    // The poles clamp into the grid.
    try std.testing.expectEqual(@as(u32, 0), tileAt(0, 90, 4).y);
    try std.testing.expectEqual(@as(u32, 15), tileAt(0, -90, 4).y);
    // A zoom past MAX_ZOOM shifts no further.
    try std.testing.expect(tileAt(179.9, 0, 255).x < @as(u32, 1) << MAX_ZOOM);
    // The control.
    const c = tileAt(0.1, 0.1, 1);
    try std.testing.expectEqual(@as(u32, 1), c.x);
    try std.testing.expectEqual(@as(u32, 0), c.y);
}

test "roundI32 saturates and maps NaN to 0" {
    try std.testing.expectEqual(@as(i32, 3), roundI32(2.5));
    try std.testing.expectEqual(@as(i32, -3), roundI32(-2.5));
    try std.testing.expectEqual(std.math.maxInt(i32), roundI32(1e12));
    try std.testing.expectEqual(std.math.minInt(i32), roundI32(-1e12));
    try std.testing.expectEqual(std.math.maxInt(i32), roundI32(std.math.inf(f64)));
    try std.testing.expectEqual(@as(i32, 0), roundI32(std.math.nan(f64)));
}

test "worldToTiles: the clip gives the same as with each point" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var prng = std.Random.DefaultPrng.init(57);
    const rnd = prng.random();
    const box = Box.default(EXTENT, BUFFER);
    var dropped: usize = 0;
    var kept: usize = 0;
    for (0..3000) |round| {
        _ = arena.reset(.retain_capacity);
        const a = arena.allocator();
        // A walk in steps of a part of a tile, that crosses the tile, its
        // corners, and its sides from each direction.
        const pts = try a.alloc([2]f64, rnd.intRangeAtMost(usize, 1, 600));
        const z: u8 = 14;
        const size = 1.0 / @as(f64, 1 << 14);
        const step = size * ([_]f64{ 0.01, 0.1, 0.5, 2.0 })[round % 4];
        var p = [2]f64{ 0.3 + size * (rnd.float(f64) * 4 - 2), 0.4 + size * (rnd.float(f64) * 4 - 2) };
        var dir = rnd.float(f64) * std.math.tau;
        for (pts) |*q| {
            q.* = p;
            dir += rnd.float(f64) - 0.5;
            p[0] += step * @cos(dir);
            p[1] += step * @sin(dir);
        }
        const at: [2]u32 = .{ @intFromFloat(0.3 / size), @intFromFloat(0.4 / size) };
        const full = try a.alloc(mvt.Point, pts.len);
        for (pts, full) |w, *q| q.* = worldToTile(w, z, at[0], at[1], EXTENT);
        const few = try worldToTiles(a, pts, try worldBoxes(a, pts), null, z, at[0], at[1], EXTENT, box);
        dropped += full.len - few.len;
        try std.testing.expectEqualSlices(mvt.Point, try clipPolygon(a, full, box), try clipPolygon(a, few, box));
        const want = try clipLine(a, full, box);
        const got = try clipLine(a, few, box);
        kept += want.len;
        try std.testing.expectEqual(want.len, got.len);
        for (want, got) |w, g| try std.testing.expectEqualSlices(mvt.Point, w, g);
    }
    try std.testing.expect(dropped > 100_000 and kept > 500);
}

test "Projector gives each bit of worldToTile" {
    var prng = std.Random.DefaultPrng.init(12);
    const rnd = prng.random();
    for (0..200_000) |i| {
        const z = rnd.uintAtMost(u8, 30);
        const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));
        const tx = rnd.uintLessThan(u32, @as(u32, 1) << @intCast(z));
        const ty = rnd.uintLessThan(u32, @as(u32, 1) << @intCast(z));
        const at = [2]f64{ @floatFromInt(tx), @floatFromInt(ty) };
        var p: [5][2]f64 = undefined;
        for (&p) |*q| for (q, at) |*v, t| {
            // Near the tile, exactly on a half of a unit, and anywhere at all.
            v.* = switch (i % 3) {
                0 => (t + rnd.float(f64) * 4 - 2) / n,
                1 => (t + (@as(f64, @floatFromInt(rnd.intRangeAtMost(i32, -9000, 9000))) + 0.5) / 4096.0) / n,
                else => rnd.float(f64) * 8 - 4,
            };
        };
        if (i % 1000 == 0) p[2][0] = std.math.nan(f64);
        if (i % 1000 == 1) p[3][1] = std.math.inf(f64);
        var out: [5]mvt.Point = undefined;
        Projector.init(z, tx, ty, EXTENT).all(&p, &out);
        for (p, out) |w, got| try std.testing.expectEqual(worldToTile(w, z, tx, ty, EXTENT), got);
    }
}

test "four-wide edge distances agree with a forward scan including ties" {
    var pts: [317][2]f64 = undefined;
    var random = std.Random.DefaultPrng.init(571221);
    const r = random.random();
    const origin = [2]f64{ 0.5, 0.25 };
    for (0..1024) |trial| {
        const line = pts[0 .. 1 + trial % pts.len];
        for (line) |*p| {
            if (trial % 3 == 0) {
                p.* = .{ @as(f64, @floatFromInt(r.uintLessThan(u8, 4))) / 8, 0.25 };
            } else {
                p.* = .{ r.float(f64), r.float(f64) };
            }
        }
        const dx = if (trial % 5 == 0) 0 else r.float(f64);
        const dy = if (trial % 5 == 0 or trial % 3 == 0) 0 else r.float(f64);
        const len2 = dx * dx + dy * dy;
        var want: Farthest = .{};
        for (line, 0..) |p, i| {
            const ex = p[0] - origin[0];
            const ey = p[1] - origin[1];
            const cross = ex * dy - ey * dx;
            const d = if (len2 == 0) ex * ex + ey * ey else cross * cross / len2;
            if (d > want.d2) want = .{ .d2 = d, .index = i };
        }
        try std.testing.expectEqual(want, farthest(line, origin, dx, dy, len2));
    }
    @memset(&pts, .{ 0.5, 0.25 });
    pts[3] = .{ 0.6, 0.75 };
    pts[4] = .{ 0.5, -0.25 };
    try std.testing.expectEqual(3, farthest(&pts, origin, 1, 0, 1).index);
}

test "fast ranks preserve thresholds and both representable neighbours" {
    const t = std.testing;
    for (1..1024) |e| {
        const middle = @as(u64, e) << 52;
        inline for (.{ 0, 1, 2, 256, 1023, 1024, 1025, 0x1234_5678, 0x7fff_ffff_ffff }) |delta| {
            for ([_]u64{ middle - delta, middle + delta }) |bits| {
                const x: f64 = @bitCast(bits);
                try t.expectEqual(scalarRank(x), rankOf(x));
            }
        }
    }
    var random = std.Random.DefaultPrng.init(14257);
    for (0..100000) |_| {
        const x: f64 = @bitCast(random.random().int(u64) & 0x3fff_ffff_ffff_ffff);
        try t.expectEqual(scalarRank(x), rankOf(x));
    }
}
