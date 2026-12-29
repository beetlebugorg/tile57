//! The per-band ownership partition — a stack of planar maps, one per tier (`tiersOf`:
//! where a cell begins, and where the reach of a wide one ends), each assigning every point to the cell that renders it there. Built from a set of
//! `plane.Cell` via `plane.ownedAtTierIndexed`: a finer cell's face is its coverage
//! minus the finer coverage, and two abutting same-band cells split at their shared
//! border by the DSID tie-break (so the internal border dissolves). This is the
//! artifact the compositor queries to clip each cell's tiles to the ground it owns, and
//! the debug view renders directly.
//!
//! A cell appears in the map of its native band with its full coverage, and in
//! coarser bands only where no coarser cell covers (a gap-filler); it is absent
//! from finer bands. So a "gap" in one band's map is not a bug — the ground is
//! owned by a coarser band, reached by querying that band's map. Pure geometry: no
//! S-57, no streaming, no allocator policy beyond a passed-in `gpa`.

const std = @import("std");
const plane = @import("plane.zig");
const boolean = @import("boolean.zig");

/// Whether (date da, name na) orders strictly before (db, nb) in the equal-scale
/// clip order: newer DSID issue/update date first (YYYYMMDD compares lexically; a
/// dated cell orders before an undated one), then cell name ascending — total and
/// deterministic for distinct cells, so bake output is byte-stable. The baker and
/// this partition use the same tie-break so they pick the same ownership winner.
pub fn ordersBeforeKeys(da: []const u8, na: []const u8, db: []const u8, nb: []const u8) bool {
    if (!std.mem.eql(u8, da, db)) return std.mem.lessThan(u8, db, da); // newer first
    return std.mem.lessThan(u8, na, nb);
}

pub const BandMap = struct {
    /// The first tier of this map: where a cell begins, or the one after the reach of
    /// a wide cell.
    tier: u8,
    /// One face per cell owning ground at this band; `face.index` indexes
    /// `Partition.cells`. `gpa`-owned.
    faces: []plane.OwnedCell,
    /// `n_cells`-long: global cell index → its slot in `faces`, or -1 if the cell
    /// owns nothing at this band. Lets the compositor fetch a cell's face in O(1).
    pos: []i32,
    /// Parallel to `faces`: each face's lon/lat bbox `{min_lon, min_lat, max_lon,
    /// max_lat}`, computed ONCE here. The compositor culls candidate faces by this
    /// box on every tile of every build, and deriving it walks every point of every
    /// ring — at 35 tiles per build against every face of every coarser map that
    /// re-walk was 3% of all native time on device. The rings never change, so it
    /// is a property of the map, not of the tile being served.
    bbox: [][4]f64,
};

/// `{min_lon, min_lat, max_lon, max_lat}` over every point of every ring.
fn faceLonLatBBox(face: plane.OwnedCell) [4]f64 {
    var b = [4]f64{ 1e9, 1e9, -1e9, -1e9 };
    for (face.owned) |ring| for (ring) |p| {
        const lon = @as(f64, @floatFromInt(p.x)) / 1e7;
        const lat = @as(f64, @floatFromInt(p.y)) / 1e7;
        b[0] = @min(b[0], lon);
        b[1] = @min(b[1], lat);
        b[2] = @max(b[2], lon);
        b[3] = @max(b[3], lat);
    };
    return b;
}

pub const Partition = struct {
    gpa: std.mem.Allocator,
    /// Borrowed — the caller keeps the cells (and their coverage) alive.
    cells: []const plane.Cell,
    /// The tiers (`tiersOf`), DESCENDING: `maps[0]` is the finest one, `maps[len-1]`
    /// the coarsest.
    tiers: []u8,
    maps: []BandMap,

    pub fn deinit(self: *Partition) void {
        for (self.maps) |m| {
            plane.freeOwned(self.gpa, m.faces);
            self.gpa.free(m.pos);
            self.gpa.free(m.bbox);
        }
        self.gpa.free(self.maps);
        self.gpa.free(self.tiers);
    }

    /// The map that governs zoom `z`: the finest one whose tier is ≤ z (i.e. the
    /// largest tier ≤ z). A zoom below every floor resolves to the coarsest map, so
    /// zooming out never falls off the bottom. null only if the partition is empty.
    pub fn mapForZoom(self: *const Partition, z: u8) ?*const BandMap {
        for (self.maps) |*m| {
            if (m.tier <= z) return m; // tiers descending → first hit is finest applicable
        }
        if (self.maps.len > 0) return &self.maps[self.maps.len - 1];
        return null;
    }

    /// The cell index that owns (x,y) at zoom `z`, or null — a true gap in this
    /// band's map (the ground is owned by a coarser band). Coordinates are integers
    /// (degrees × 10⁷). On-border results are even-odd-ambiguous; sample off edges.
    pub fn ownerAt(self: *const Partition, z: u8, x: i64, y: i64) ?usize {
        const m = self.mapForZoom(z) orelse return null;
        for (m.faces) |f| {
            if (boolean.pointInEvenOdd(f.owned, x, y)) return f.index;
        }
        return null;
    }

    /// The cell that shows the ground at (x,y) at zoom `z`: its owner in the band
    /// of the zoom, or in the next coarser band that has the ground. Null where
    /// no cell has it.
    pub fn shownAt(self: *const Partition, z: u8, x: i64, y: i64) ?usize {
        const governing = self.mapForZoom(z) orelse return null;
        const lon = @as(f64, @floatFromInt(x)) / 1e7;
        const lat = @as(f64, @floatFromInt(y)) / 1e7;
        for (self.maps) |*m| {
            if (m.tier > governing.tier) continue;
            for (m.faces, m.bbox) |f, bb| {
                if (lon < bb[0] or lon > bb[2] or lat < bb[1] or lat > bb[3]) continue;
                if (boolean.pointInEvenOdd(f.owned, x, y)) return f.index;
            }
        }
        return null;
    }

    /// The coarsest compilation scale among the cells that show ground in a view at
    /// zoom `z`, or 0 where no cell shows any. The view goes from `west` to `east`,
    /// in degrees, and over the 180th meridian when `east` is less than `west`.
    ///
    /// It looks at 16 by 16 places of the view, and `shownAt` says for each one
    /// which cell has it. So a strip of another cell that is only some pixels wide,
    /// as at the edge between two charts, has no say in it. Each edge of a face
    /// is read once and changes the places east of it in the rows that it crosses.
    pub fn coarsestScale(self: *const Partition, west: f64, south: f64, east: f64, north: f64, z: u8) i32 {
        const n = 16;
        for ([_]f64{ west, south, east, north }) |v| if (!(@abs(v) <= 360)) return 0;
        const wide = if (east < west) east + 360 - west else east - west;
        if (!(north >= south) or wide < 0 or wide > 360) return 0;
        const governing = self.mapForZoom(z) orelse return 0;
        var xs: [n]i64 = undefined;
        for (&xs, 0..) |*x, i| {
            const lon = west + wide * (@as(f64, @floatFromInt(i)) + 0.5) / n;
            x.* = @intFromFloat((lon - 360 * @floor((lon + 180) / 360)) * 1e7);
        }
        var ys: [n]i64 = undefined;
        for (&ys, 0..) |*y, i| y.* = @intFromFloat((south + (north - south) * (@as(f64, @floatFromInt(i)) + 0.5) / n) * 1e7);

        // The places that have no cell yet, one bit for each column.
        var free: [n]u16 = @splat(std.math.maxInt(u16));
        var left: usize = n * n;
        var coarsest: i32 = 0;
        for (self.maps) |*m| {
            if (m.tier > governing.tier) continue;
            for (m.faces, m.bbox) |f, bb| {
                if (bb[1] > north or bb[3] < south) continue;
                var columns: u16 = 0;
                for (xs, 0..) |x, i| {
                    const lon = @as(f64, @floatFromInt(x)) / 1e7;
                    if (lon >= bb[0] and lon <= bb[2]) columns |= @as(u16, 1) << @intCast(i);
                }
                if (columns == 0) continue;
                var inside: [n]u16 = @splat(0);
                for (f.owned) |ring| for (ring, 0..) |a, i| {
                    const b = ring[if (i + 1 == ring.len) 0 else i + 1];
                    const lo = @min(a.y, b.y);
                    const hi = @max(a.y, b.y);
                    if (lo > ys[n - 1] or hi <= ys[0]) continue;
                    for (ys, &inside) |y, *row| {
                        if (y < lo or y >= hi) continue;
                        // Where the edge is at this row, without a division.
                        const dy: i128 = b.y - a.y;
                        const at: i128 = @as(i128, b.x - a.x) * (y - a.y);
                        for (xs, 0..) |x, c| {
                            const d = @as(i128, x - a.x) * dy - at;
                            if (if (dy > 0) d > 0 else d < 0) row.* ^= @as(u16, 1) << @intCast(c);
                        }
                    }
                };
                for (&free, inside) |*row, in| {
                    const got = row.* & in & columns;
                    if (got == 0) continue;
                    row.* &= ~got;
                    left -= @popCount(got);
                    coarsest = @max(coarsest, self.cells[f.index].cscl);
                }
                if (left == 0) return coarsest;
            }
        }
        return coarsest;
    }

    fn apart(a: [4]f64, b: [4]f64) bool {
        return a[0] > b[2] or a[2] < b[0] or a[1] > b[3] or a[3] < b[1];
    }

    /// A cell that waits: it has the ground at (x, y) from the tier `zoom` on, and until
    /// then a wider cell shows it.
    pub const Held = struct { x: i64, y: i64, zoom: u8, cell: usize };

    /// The first finer cell that takes ground in a view, past zoom `z`, where a wider one
    /// is now larger than its own scale. Null when there is none. `denom` is 1:N of the
    /// display at the equator. The view is that of `coarsestScale`, and this looks at the
    /// same places. Of those that change first it gives the one nearest to the middle.
    pub fn heldIn(self: *const Partition, west: f64, south: f64, east: f64, north: f64, z: u8, denom: f64) ?Held {
        const n = 16;
        for ([_]f64{ west, south, east, north, denom }) |v| if (!std.math.isFinite(v)) return null;
        for ([_]f64{ west, south, east, north }) |v| if (@abs(v) > 360) return null;
        const wide = if (east < west) east + 360 - west else east - west;
        if (!(north >= south) or wide > 360) return null;
        const governing = self.mapForZoom(z) orelse return null;

        const Place = struct { x: i64, y: i64, lon: f64, lat: f64, cscl: i32 = 0 };
        var places: [n * n]Place = undefined;
        // The box of all places. Past the 180th meridian it is the whole way around.
        var box = [4]f64{ 180, 90, -180, -90 };
        for (0..n) |i| for (0..n) |j| {
            const lon = west + wide * (@as(f64, @floatFromInt(i)) + 0.5) / n;
            const lat = south + (north - south) * (@as(f64, @floatFromInt(j)) + 0.5) / n;
            const at = lon - 360 * @floor((lon + 180) / 360);
            places[i * n + j] = .{ .x = @intFromFloat(at * 1e7), .y = @intFromFloat(lat * 1e7), .lon = at, .lat = lat };
            box = .{ @min(box[0], at), @min(box[1], lat), @max(box[2], at), @max(box[3], lat) };
        };
        // Which cell each place shows (as in shownAt). A library has thousands of cells, and
        // few of them touch the view.
        var open: usize = n * n;
        for (self.maps) |*m| {
            if (m.tier > governing.tier) continue;
            for (m.faces, m.bbox) |f, bb| {
                if (apart(box, bb)) continue;
                for (&places) |*p| {
                    if (p.cscl != 0 or p.lon < bb[0] or p.lon > bb[2] or p.lat < bb[1] or p.lat > bb[3]) continue;
                    if (!boolean.pointInEvenOdd(f.owned, p.x, p.y)) continue;
                    p.cscl = @max(1, self.cells[f.index].cscl);
                    open -= 1;
                }
            }
            if (open == 0) break;
        }
        var count: usize = 0;
        for (places) |p| {
            if (denom * @cos(std.math.degreesToRadians(p.lat)) >= @as(f64, @floatFromInt(p.cscl))) continue;
            places[count] = p;
            count += 1;
        }
        // The nearest one to the middle comes first.
        const middle = [2]f64{ west + wide / 2, (south + north) / 2 };
        std.mem.sort(Place, places[0..count], middle, struct {
            fn off(m: [2]f64, p: Place) f64 {
                const d = p.lon - m[0];
                const dx = (d - 360 * @round(d / 360)) * @cos(std.math.degreesToRadians(m[1]));
                return dx * dx + (p.lat - m[1]) * (p.lat - m[1]);
            }
            fn lt(m: [2]f64, a: Place, b: Place) bool {
                return off(m, a) < off(m, b);
            }
        }.lt);
        if (count == 0) return null;

        var i = self.maps.len;
        while (i > 0) {
            i -= 1;
            const m = &self.maps[i];
            if (m.tier <= governing.tier or m.tier <= z) continue;
            var best: ?Held = null;
            var left = count;
            for (m.faces, m.bbox) |f, bb| {
                if (apart(box, bb)) continue;
                const cscl = self.cells[f.index].cscl;
                for (places[0..left], 0..) |p, k| {
                    if (cscl >= p.cscl or p.lon < bb[0] or p.lon > bb[2] or p.lat < bb[1] or p.lat > bb[3]) continue;
                    if (!boolean.pointInEvenOdd(f.owned, p.x, p.y)) continue;
                    best = .{ .x = p.x, .y = p.y, .zoom = m.tier, .cell = f.index };
                    left = k; // another face counts only when it is nearer
                    break;
                }
            }
            if (best) |b| return b;
        }
        return null;
    }

    /// Cell `ci`'s owned face at the band governing zoom `z` — the rings (integer
    /// lon/lat, degrees × 10⁷) of the ground it renders there, or null if it owns
    /// nothing at that band. This is the region the compositor clips cell `ci`'s
    /// features to before merging.
    pub fn ownedFace(self: *const Partition, ci: usize, z: u8) ?[]const []const plane.Pt {
        const m = self.mapForZoom(z) orelse return null;
        if (ci >= m.pos.len) return null;
        const slot = m.pos[ci];
        if (slot < 0) return null;
        return m.faces[@intCast(slot)].owned;
    }
};

/// The tiers of `cells`, DESCENDING: each one at which a cell begins, tier 0 (before the
/// first cell begins the coarsest one has the ground), and each one after the reach of a
/// cell while a finer one still has to begin. After its reach a cell can draw no tile, and
/// without a tier there it would keep the ground that a finer chart covers (tile57#147).
/// `last` needs no tier, as it changes no answer. `gpa`-owned.
pub fn tiersOf(gpa: std.mem.Allocator, cells: []const plane.Cell) ![]u8 {
    var is_tier: [256]bool = @splat(false);
    var finest: u8 = 0;
    for (cells) |c| {
        is_tier[c.band_floor] = true;
        finest = @max(finest, c.band_floor);
        is_tier[0] = true;
    }
    for (cells) |c| if (c.reach < finest) {
        is_tier[c.reach + 1] = true;
    };
    var tiers = std.ArrayList(u8).empty;
    errdefer tiers.deinit(gpa);
    var z: usize = is_tier.len;
    while (z > 0) {
        z -= 1;
        if (is_tier[z]) try tiers.append(gpa, @intCast(z));
    }
    return tiers.toOwnedSlice(gpa);
}

/// Build the per-band ownership stack over `cells` (borrowed). One indexed partition
/// per tier (`tiersOf`). All face geometry is freshly allocated in `gpa`; free
/// with `Partition.deinit`.
pub fn build(gpa: std.mem.Allocator, cells: []const plane.Cell) !Partition {
    return buildWith(gpa, cells, null);
}

fn buildWith(gpa: std.mem.Allocator, cells: []const plane.Cell, adopt: ?*plane.AdoptCtx) !Partition {
    const tiers = try tiersOf(gpa, cells);
    errdefer gpa.free(tiers);

    const maps = try gpa.alloc(BandMap, tiers.len);
    errdefer gpa.free(maps);

    // One coverage index for every tier: coverage is tier-invariant, and it is
    // also what makes a face a pure function of its subtrahend index list —
    // the invariant ownedTiers' cross-tier reuse rides on.
    var cov_idx = try plane.buildCoverageIndex(gpa, cells);
    defer cov_idx.deinit(gpa);

    const tier_faces = try plane.ownedTiersAdopt(gpa, cells, tiers, &cov_idx, adopt);
    defer gpa.free(tier_faces);
    var built: usize = 0;
    errdefer {
        for (maps[0..built]) |m| {
            plane.freeOwned(gpa, m.faces);
            gpa.free(m.pos);
            gpa.free(m.bbox);
        }
        for (tier_faces[built..]) |faces| plane.freeOwned(gpa, faces);
    }
    for (tiers, 0..) |t, i| {
        const pos = try gpa.alloc(i32, cells.len);
        errdefer gpa.free(pos);
        @memset(pos, -1);
        for (tier_faces[i], 0..) |f, slot| pos[f.index] = @intCast(slot);
        const bbox = try gpa.alloc([4]f64, tier_faces[i].len);
        for (tier_faces[i], 0..) |f, slot| bbox[slot] = faceLonLatBBox(f);
        maps[i] = .{ .tier = t, .faces = tier_faces[i], .pos = pos, .bbox = bbox };
        built = i + 1;
    }

    return .{ .gpa = gpa, .cells = cells, .tiers = tiers, .maps = maps };
}

// ===========================================================================
// Serialization — a precomputed partition as a self-contained sidecar (v4).
// ===========================================================================
//
// v4 makes staleness PER-FACE instead of all-or-nothing. Every face is stamped
// with a digest of everything its diff chain read: the owning cell's content
// and every subtrahend's, in application order (plane.faceInputDigest over
// contentDigest values). A loader recomputes current digests from the cells it
// holds and ADOPTS every stored face whose stamp still matches — that geometry
// is exactly what the sweep would recompute — sweeping only the rest. Adding,
// removing or updating cells therefore recomputes only the changed
// neighborhood, and a sidecar built over one cell set seeds a build over a
// larger one (the chart-pack merge case).
//
// Cells are identified by (name, date), never by index or rank: the `order`
// rank shifts when cells come and go, while the strings it derives from do
// not. Multiple editions of one name coexist (distinct dates); the digest
// disambiguates the rest.
//
// Format (little-endian, length-prefixed):
//   magic "T57P" | version u32 | n_ids u32 | n_maps u32
//   per id:   name_len u16 | name | date_len u16 | date | digest u64
//   per map:  tier u8 | n_faces u32 | n_empty u32
//     per face:  id_ref u32 | fdig u64 | n_rings u32
//       per ring:  n_pts u32 | pts (x i64, y i64)…
//     per empty: id_ref u32 | fdig u64
//   (an "empty" is a dropped gap-filler face — recorded so a clean reload
//    adopts the emptiness instead of re-running the diff chain that proved it)
//   checksum u64, of all the bytes before it

pub const MAGIC = [4]u8{ 'T', '5', '7', 'P' };
// The version is the ALGORITHM generation, not just the byte layout: a sidecar
// carries the bake-time partition VERBATIM, and the digests validate only the
// input cells — never the faces. Faces computed by an older, buggier build
// otherwise outlive every fix (a field device rendered a Great Lakes cell
// owning Gulf-of-Mexico ground from exactly such a sidecar). Bump on ANY
// change to the owned-face computation.
// 4: per-face input digests + (name,date) identity — incremental adoption
// 5: the checksum at the end
// 6: a map from zoom 0 on
// 7: the ownership by snap rounding (boolean.zig): no piece of a chart is missing
pub const FORMAT_VERSION: u32 = 7;

pub const LoadError = error{
    BadMagic,
    UnsupportedVersion, // an older generation: rebuild fresh
    /// The bytes are not the ones that `serialize` wrote.
    BadChecksum,
    Truncated,
    /// A count over the caps below.
    TooLarge,
    OutOfMemory,
};

/// The largest sidecar that a reader loads, in bytes.
pub const MAX_SIDECAR_BYTES: usize = 256 * 1024 * 1024;
/// The most cell ids and band maps that a sidecar can hold.
const MAX_IDS: u32 = 1 << 20;
const MAX_MAPS: u32 = 256;
/// The fewest bytes that one entry of each kind takes in a sidecar. A count is
/// checked against the bytes that are left before the reader allocates for it.
const ID_MIN = 2 + 2 + 8;
const MAP_MIN = 1 + 4 + 4;
const FACE_MIN = 4 + 8 + 4;
const EMPTY_MIN = 4 + 8;
const RING_MIN = 4;
const PT_SIZE = 8 + 8;
/// The checksum at the end.
const CHECKSUM_SIZE = 8;

fn checksum(bytes: []const u8) u64 {
    return std.hash.Wyhash.hash(0x5457_3537_5355_4d35, bytes); // "TW57SUM5"
}

/// The identity a face reference survives cell-set changes through. Borrowed;
/// the compositor's shims own the strings.
pub const CellId = struct { name: []const u8, date: []const u8 };

fn hashPolyPoints(h: *std.hash.Wyhash, poly: plane.Poly) void {
    for (poly) |ring| {
        const n: u32 = @intCast(ring.len);
        h.update(std.mem.asBytes(&n));
        h.update(std.mem.sliceAsBytes(ring)); // ring is []const Pt — real coordinate bytes
    }
}

/// Identity-stable content digest of one cell: everything a face computation
/// reads from it EXCEPT the order rank — the rank shifts when cells are added
/// or removed, while (date, name), which it encodes, does not. Coverage points
/// are hashed as raw bytes; both shipped targets are little-endian, and a
/// false mismatch only forces a (safe) recompute of that neighborhood.
pub fn contentDigest(cell: plane.Cell, id: CellId) u64 {
    var h = std.hash.Wyhash.init(0x5457_3537_4644_3454); // "TW57FD4T"
    h.update(std.mem.asBytes(&cell.cscl));
    h.update(std.mem.asBytes(&cell.band_floor));
    h.update(std.mem.asBytes(&cell.reach));
    h.update(std.mem.asBytes(&cell.last));
    h.update(id.name);
    h.update(&[_]u8{0});
    h.update(id.date);
    h.update(&[_]u8{0});
    for (cell.cov1) |poly| hashPolyPoints(&h, poly);
    h.update(&[_]u8{0xff}); // cov1/cov2 boundary marker
    for (cell.cov2) |poly| hashPolyPoints(&h, poly);
    return h.final();
}

fn contentDigests(a: std.mem.Allocator, cells: []const plane.Cell, ids: []const CellId) ![]u64 {
    std.debug.assert(ids.len == cells.len);
    const out = try a.alloc(u64, cells.len);
    for (cells, ids, out) |c, id, *d| d.* = contentDigest(c, id);
    return out;
}

fn putInt(gpa: std.mem.Allocator, buf: *std.ArrayList(u8), comptime T: type, v: T) !void {
    var tmp: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &tmp, v, .little);
    try buf.appendSlice(gpa, &tmp);
}

/// Encode `part` to a fresh `gpa`-owned byte slice (free with `gpa.free`).
/// `ids[i]` identifies `part.cells[i]`. Face digests are re-derived through the
/// same tier walk the build used, so a loader holding the same cells computes
/// the same stamps.
pub fn serialize(gpa: std.mem.Allocator, part: *const Partition, ids: []const CellId) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const sa = arena.allocator();

    const digests = try contentDigests(sa, part.cells, ids);

    var buf = std.ArrayList(u8).empty;
    errdefer buf.deinit(gpa);
    try buf.appendSlice(gpa, &MAGIC);
    try putInt(gpa, &buf, u32, FORMAT_VERSION);
    try putInt(gpa, &buf, u32, @intCast(part.cells.len));
    try putInt(gpa, &buf, u32, @intCast(part.maps.len));
    for (ids, digests) |id, d| {
        try putInt(gpa, &buf, u16, @intCast(id.name.len));
        try buf.appendSlice(gpa, id.name);
        try putInt(gpa, &buf, u16, @intCast(id.date.len));
        try buf.appendSlice(gpa, id.date);
        try putInt(gpa, &buf, u64, d);
    }

    var idx = try plane.buildCoverageIndex(sa, part.cells);
    defer idx.deinit(sa);

    for (part.maps) |m| {
        const walk = try plane.tierWalk(sa, part.cells, m.tier);
        const bbs = try sa.alloc([4]i64, walk.order.len);
        for (walk.order, 0..) |ci, k| bbs[k] = idx.bbs[ci];
        const lists = try plane.subtrahendLists(sa, bbs);
        const fdig = try sa.alloc(u64, walk.order.len);
        var gl = std.ArrayList(u32).empty;
        for (walk.order, 0..) |ci, k| {
            gl.clearRetainingCapacity();
            for (lists[k]) |j| try gl.append(sa, @intCast(walk.order[j]));
            fdig[k] = plane.faceInputDigest(digests, ci, gl.items);
        }

        try putInt(gpa, &buf, u8, m.tier);
        try putInt(gpa, &buf, u32, @intCast(m.faces.len));
        try putInt(gpa, &buf, u32, @intCast(walk.order.len - m.faces.len));
        // Faces land in walk order (assembly appends walking it), so emitting
        // by walk keeps face order identical to the resident partition's.
        for (walk.order, 0..) |ci, k| {
            const slot = m.pos[ci];
            if (slot < 0) continue;
            const f = m.faces[@intCast(slot)];
            try putInt(gpa, &buf, u32, @intCast(ci));
            try putInt(gpa, &buf, u64, fdig[k]);
            try putInt(gpa, &buf, u32, @intCast(f.owned.len));
            for (f.owned) |ring| {
                try putInt(gpa, &buf, u32, @intCast(ring.len));
                for (ring) |p| {
                    try putInt(gpa, &buf, i64, p.x);
                    try putInt(gpa, &buf, i64, p.y);
                }
            }
        }
        for (walk.order, 0..) |ci, k| {
            if (m.pos[ci] >= 0) continue;
            try putInt(gpa, &buf, u32, @intCast(ci));
            try putInt(gpa, &buf, u64, fdig[k]);
        }
    }
    try putInt(gpa, &buf, u64, checksum(buf.items));
    return buf.toOwnedSlice(gpa);
}

/// The bytes of a sidecar without its checksum, when that one is right. The
/// digests say only that a face fits the charts of now. They say nothing about its
/// points, and one damaged byte there gives the ground of a harbor chart to a
/// coarser one with no word. A sidecar stays on one card for years, so its bytes
/// are looked at before the first face is taken.
fn checked(bytes: []const u8) LoadError![]const u8 {
    if (bytes.len > MAX_SIDECAR_BYTES) return error.TooLarge;
    if (bytes.len < MAGIC.len or !std.mem.eql(u8, bytes[0..MAGIC.len], &MAGIC)) return error.BadMagic;
    if (bytes.len < MAGIC.len + 4 + CHECKSUM_SIZE) return error.Truncated;
    if (std.mem.readInt(u32, bytes[MAGIC.len..][0..4], .little) != FORMAT_VERSION) return error.UnsupportedVersion;
    const body = bytes[0 .. bytes.len - CHECKSUM_SIZE];
    if (std.mem.readInt(u64, bytes[body.len..][0..CHECKSUM_SIZE], .little) != checksum(body)) return error.BadChecksum;
    return body;
}

const Cursor = struct {
    bytes: []const u8,
    pos: usize = 0,
    fn left(self: Cursor) usize {
        return self.bytes.len - self.pos;
    }
    /// Fails unless `count` entries of at least `size` bytes each fit in the
    /// bytes that are left. The product is u64, so it cannot overflow.
    fn fits(self: Cursor, count: u32, size: usize) !void {
        if (@as(u64, count) * size > self.left()) return error.Truncated;
    }
    fn getInt(self: *Cursor, comptime T: type) !T {
        const n = @sizeOf(T);
        if (n > self.left()) return error.Truncated;
        const v = std.mem.readInt(T, self.bytes[self.pos..][0..n], .little);
        self.pos += n;
        return v;
    }
    fn getBytes(self: *Cursor, n: usize) ![]const u8 {
        if (n > self.left()) return error.Truncated;
        defer self.pos += n;
        return self.bytes[self.pos..][0..n];
    }
};

/// Parse the bytes that `checked` gives into an adoption pool: every stored face whose cell
/// resolves by (name, date, digest) lands under (current index, face digest).
/// Unresolvable faces are skipped — their ground's owner changed, so the build
/// recomputes them. Geometry is decoded into `pa` (an arena the caller frees
/// after the build; adopted faces are duped out on assembly).
fn fillAdoptPool(
    pa: std.mem.Allocator,
    bytes: []const u8,
    ids: []const CellId,
    digests: []const u64,
    pool: *std.AutoHashMap(plane.AdoptCtx.PoolKey, plane.Poly),
) LoadError!void {
    if (bytes.len > MAX_SIDECAR_BYTES) return error.TooLarge;
    if (bytes.len < MAGIC.len or !std.mem.eql(u8, bytes[0..MAGIC.len], &MAGIC)) return error.BadMagic;
    var cur = Cursor{ .bytes = bytes, .pos = MAGIC.len };
    if (try cur.getInt(u32) != FORMAT_VERSION) return error.UnsupportedVersion;
    const n_ids = try cur.getInt(u32);
    const n_maps = try cur.getInt(u32);
    if (n_ids > MAX_IDS or n_maps > MAX_MAPS) return error.TooLarge;
    try cur.fits(n_ids, ID_MIN);

    // (name ++ 0 ++ date) → current indices; digest picks among duplicates.
    var by_key = std.StringHashMap(std.ArrayList(u32)).init(pa);
    for (ids, 0..) |id, i| {
        const key = try std.mem.concat(pa, u8, &.{ id.name, "\x00", id.date });
        const gop = try by_key.getOrPut(key);
        if (!gop.found_existing) gop.value_ptr.* = std.ArrayList(u32).empty;
        try gop.value_ptr.append(pa, @intCast(i));
    }
    const resolve = try pa.alloc(?u32, n_ids);
    for (resolve) |*r| {
        const name = try cur.getBytes(try cur.getInt(u16));
        const date = try cur.getBytes(try cur.getInt(u16));
        const dig = try cur.getInt(u64);
        r.* = null;
        const key = try std.mem.concat(pa, u8, &.{ name, "\x00", date });
        if (by_key.get(key)) |list| for (list.items) |ci| {
            if (digests[ci] == dig) {
                r.* = ci;
                break;
            }
        };
    }

    try cur.fits(n_maps, MAP_MIN);
    for (0..n_maps) |_| {
        _ = try cur.getInt(u8); // tier — adoption is digest-keyed, tier-agnostic
        const n_faces = try cur.getInt(u32);
        const n_empty = try cur.getInt(u32);
        if (@as(u64, n_faces) * FACE_MIN + @as(u64, n_empty) * EMPTY_MIN > cur.left()) return error.Truncated;
        for (0..n_faces) |_| {
            const id_ref = try cur.getInt(u32);
            if (id_ref >= n_ids) return error.Truncated;
            const fdig = try cur.getInt(u64);
            const n_rings = try cur.getInt(u32);
            try cur.fits(n_rings, RING_MIN);
            const rings = try pa.alloc([]const plane.Pt, n_rings);
            for (rings) |*ring| {
                const n_pts = try cur.getInt(u32);
                try cur.fits(n_pts, PT_SIZE);
                const pts = try pa.alloc(plane.Pt, n_pts);
                for (pts) |*p| p.* = .{ .x = try cur.getInt(i64), .y = try cur.getInt(i64) };
                ring.* = pts;
            }
            if (resolve[id_ref]) |ci| try pool.put(.{ .ci = ci, .fdig = fdig }, rings);
        }
        for (0..n_empty) |_| {
            const id_ref = try cur.getInt(u32);
            if (id_ref >= n_ids) return error.Truncated;
            const fdig = try cur.getInt(u64);
            if (resolve[id_ref]) |ci| try pool.put(.{ .ci = ci, .fdig = fdig }, &.{});
        }
    }
}

pub const IncrementalResult = struct {
    part: Partition,
    /// Face slots adopted verbatim from the sidecar (including empty markers).
    adopted: u64,
    /// Face slots that ran a diff chain. Zero ⇒ the sidecar already IS this
    /// partition (slots neither adopted nor swept were tier-reuse dupes).
    swept: u64,
};

/// Build over `cells`, adopting from a sidecar every face whose input
/// digest still matches — same result bytes as `build`, only the changed
/// neighborhood is recomputed. `sidecar == null` builds fresh. A malformed or
/// damaged or older sidecar errors; the caller falls back to `buildIncremental(.., null)`.
pub fn buildIncremental(
    gpa: std.mem.Allocator,
    cells: []const plane.Cell,
    ids: []const CellId,
    sidecar: ?[]const u8,
) !IncrementalResult {
    var pool_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer pool_arena.deinit();
    const pa = pool_arena.allocator();

    var adopt = plane.AdoptCtx{
        .digests = try contentDigests(pa, cells, ids),
        .pool = std.AutoHashMap(plane.AdoptCtx.PoolKey, plane.Poly).init(pa),
    };
    if (sidecar) |bytes| try fillAdoptPool(pa, try checked(bytes), ids, adopt.digests, &adopt.pool);

    const part = try buildWith(gpa, cells, &adopt);
    return .{ .part = part, .adopted = adopt.adopted, .swept = adopt.swept };
}

// ===========================================================================
// Tests
// ===========================================================================

const testing = std.testing;

fn boxPoly(a: std.mem.Allocator, x0: i64, y0: i64, x1: i64, y1: i64) !plane.Poly {
    const ring = try a.alloc(plane.Pt, 4);
    ring[0] = .{ .x = x0, .y = y0 };
    ring[1] = .{ .x = x1, .y = y0 };
    ring[2] = .{ .x = x1, .y = y1 };
    ring[3] = .{ .x = x0, .y = y1 };
    const rings = try a.alloc([]const plane.Pt, 1);
    rings[0] = ring;
    return rings;
}

test "partition band-stack: tiers descending, mapForZoom + ownerAt resolve per band" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Coarse [0,100]² at band floor 9 (coastal); harbor [40,60]² at floor 13 nested
    // inside it.
    const coarse = try boxPoly(a, 0, 0, 100, 100);
    const harbor = try boxPoly(a, 40, 40, 60, 60);
    const cells = [_]plane.Cell{
        .{ .cscl = 100_000, .band_floor = 9, .order = 0, .cov1 = &.{coarse} },
        .{ .cscl = 20_000, .band_floor = 13, .order = 0, .cov1 = &.{harbor} },
    };

    var part = try build(testing.allocator, &cells);
    defer part.deinit();

    // The finest (highest floor) first.
    try testing.expectEqualSlices(u8, &.{ 13, 9, 0 }, part.tiers);

    // z14 → harbor band: harbor owns its box, coarse owns the surrounding ground.
    try testing.expectEqual(@as(?usize, 1), part.ownerAt(14, 50, 50));
    try testing.expectEqual(@as(?usize, 0), part.ownerAt(14, 10, 10));
    // z10 → harbor is below its floor, so the coarse cell owns the whole basin.
    try testing.expectEqual(@as(?usize, 0), part.ownerAt(10, 50, 50));
    // z3 → below every floor: resolves to the coarsest map, coarse still owns.
    try testing.expectEqual(@as(?usize, 0), part.ownerAt(3, 50, 50));
    // Outside all coverage: a true gap.
    try testing.expectEqual(@as(?usize, null), part.ownerAt(14, 200, 200));

    // ownedFace hands the compositor a cell's owned geometry to clip against.
    const hf = part.ownedFace(1, 14) orelse return error.TestUnexpectedResult;
    try testing.expect(boolean.pointInEvenOdd(hf, 50, 50)); // harbor owns its box
    const cf = part.ownedFace(0, 14) orelse return error.TestUnexpectedResult;
    try testing.expect(boolean.pointInEvenOdd(cf, 10, 10)); // coarse owns the surround
    try testing.expect(!boolean.pointInEvenOdd(cf, 50, 50)); // ...but NOT the harbor hole
    try testing.expect(part.ownedFace(1, 10) == null); // harbor below its floor: owns nothing
    try testing.expect(part.ownedFace(99, 14) == null); // out of range
}

test "a wide chart that ends before a finer band begins gives the ground away there" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const wide = [_]plane.Poly{try boxPoly(a, 0, 0, 100, 100)};
    const fine = [_]plane.Poly{try boxPoly(a, 40, 40, 60, 60)};
    const berth = plane.Cell{ .cscl = 5_000, .band_floor = 16, .order = 0, .reach = 18, .cov1 = &fine };
    const approach = plane.Cell{ .cscl = 80_000, .band_floor = 11, .order = 1, .reach = 14, .cov1 = &wide };
    var part = try build(testing.allocator, &.{ berth, approach });
    defer part.deinit();
    try testing.expectEqualSlices(u8, &.{ 16, 15, 11, 0 }, part.tiers);
    for ([_]u8{ 11, 14, 15, 16, 18 }, [_]usize{ 1, 1, 0, 0, 0 }) |z, owner| {
        try testing.expectEqual(@as(?usize, owner), part.shownAt(z, 50, 50));
        // The wide chart keeps the ground that no other chart covers.
        try testing.expectEqual(@as(?usize, 1), part.shownAt(z, 10, 10));
    }
    // No tier more where the bands meet, or where nothing finer begins later.
    const harbor = plane.Cell{ .cscl = 20_000, .band_floor = 13, .order = 0, .reach = 16, .cov1 = &fine };
    const tiers = try tiersOf(testing.allocator, &.{ harbor, approach });
    defer testing.allocator.free(tiers);
    try testing.expectEqualSlices(u8, &.{ 13, 11, 0 }, tiers);
}

test "fill-up: finer cells own coarse-tier ground only where nothing coarser covers" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // A coastal cell [0,100]² (floor 9) and two finer cells: a harbor [40,60]²
    // (floor 13) inside the coastal coverage, and a harbor [200,220]² (floor 13)
    // over ground NOTHING coarser covers.
    const coastal = try boxPoly(a, 0, 0, 100, 100);
    const harbor_in = try boxPoly(a, 40, 40, 60, 60);
    const harbor_out = try boxPoly(a, 200, 200, 220, 220);
    const cells = [_]plane.Cell{
        .{ .cscl = 100_000, .band_floor = 9, .order = 0, .cov1 = &.{coastal} },
        .{ .cscl = 20_000, .band_floor = 13, .order = 0, .cov1 = &.{harbor_in} },
        .{ .cscl = 20_000, .band_floor = 13, .order = 1, .cov1 = &.{harbor_out} },
    };

    var part = try build(testing.allocator, &cells);
    defer part.deinit();

    // z4 → the coarsest map (tier 9). The coastal cell keeps every point it
    // covers — the nested harbor is a gap-filler and takes NOTHING from it —
    // while the uncovered harbor owns its own ground instead of a blank.
    try testing.expectEqual(@as(?usize, 0), part.ownerAt(4, 50, 50));
    try testing.expectEqual(@as(?usize, 0), part.ownerAt(4, 10, 10));
    try testing.expectEqual(@as(?usize, 2), part.ownerAt(4, 210, 210));
    try testing.expectEqual(@as(?usize, null), part.ownerAt(4, 400, 400));

    // At the harbor band the nested harbor owns its box as before.
    try testing.expectEqual(@as(?usize, 1), part.ownerAt(14, 50, 50));
}

test "v4 sidecar: clean reload adopts every face slot and round-trips bytes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const coarse = try boxPoly(a, 0, 0, 100, 100);
    const harbor = try boxPoly(a, 40, 40, 60, 60);
    const cells = [_]plane.Cell{
        .{ .cscl = 100_000, .band_floor = 9, .order = 0, .cov1 = &.{coarse} },
        .{ .cscl = 20_000, .band_floor = 13, .order = 1, .cov1 = &.{harbor} },
    };
    const ids = [_]CellId{
        .{ .name = "US4COARSE", .date = "20250101" },
        .{ .name = "US5HARBR", .date = "20250202" },
    };

    var part = try build(testing.allocator, &cells);
    defer part.deinit();
    const bytes = try serialize(testing.allocator, &part, &ids);
    defer testing.allocator.free(bytes);

    var res = try buildIncremental(testing.allocator, &cells, &ids, bytes);
    defer res.part.deinit();
    try testing.expectEqual(@as(u64, 0), res.swept); // nothing recomputed
    try testing.expect(res.adopted > 0);
    const got = &res.part;

    // Structural equality: tiers, per-map faces (IN ORDER — the compositor's tile
    // iteration order rides on it), owned rings and their points.
    try testing.expectEqualSlices(u8, part.tiers, got.tiers);
    try testing.expectEqual(part.maps.len, got.maps.len);
    for (part.maps, got.maps) |m0, m1| {
        try testing.expectEqual(m0.tier, m1.tier);
        try testing.expectEqualSlices(i32, m0.pos, m1.pos);
        try testing.expectEqual(m0.faces.len, m1.faces.len);
        for (m0.faces, m1.faces) |f0, f1| {
            try testing.expectEqual(f0.index, f1.index);
            try testing.expectEqual(f0.owned.len, f1.owned.len);
            for (f0.owned, f1.owned) |r0, r1| {
                try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(r0), std.mem.sliceAsBytes(r1));
            }
        }
    }

    // Re-serializing the adopted partition yields the identical bytes.
    const bytes2 = try serialize(testing.allocator, got, &ids);
    defer testing.allocator.free(bytes2);
    try testing.expectEqualSlices(u8, bytes, bytes2);

    // Ownership queries agree with the freshly-built partition.
    try testing.expectEqual(part.ownerAt(14, 50, 50), got.ownerAt(14, 50, 50));
    try testing.expectEqual(part.ownerAt(14, 10, 10), got.ownerAt(14, 10, 10));
    try testing.expectEqual(part.ownerAt(10, 50, 50), got.ownerAt(10, 50, 50));
}

test "v4 sidecar: a changed cell recomputes only its neighborhood; corrupt blobs rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const coarse = try boxPoly(a, 0, 0, 100, 100);
    const harbor = try boxPoly(a, 40, 40, 60, 60);
    const far = try boxPoly(a, 500, 500, 600, 600); // disjoint from the change
    const cells = [_]plane.Cell{
        .{ .cscl = 100_000, .band_floor = 9, .order = 0, .cov1 = &.{coarse} },
        .{ .cscl = 20_000, .band_floor = 13, .order = 1, .cov1 = &.{harbor} },
        .{ .cscl = 20_000, .band_floor = 13, .order = 2, .cov1 = &.{far} },
    };
    const ids = [_]CellId{
        .{ .name = "US4COARSE", .date = "20250101" },
        .{ .name = "US5HARBR", .date = "20250202" },
        .{ .name = "US5FARAWY", .date = "20250303" },
    };
    var part = try build(testing.allocator, &cells);
    defer part.deinit();
    const bytes = try serialize(testing.allocator, &part, &ids);
    defer testing.allocator.free(bytes);

    // One harbor vertex moves (a chart update). The incremental build over the
    // new cells must byte-equal a fresh build — and the far cell must adopt.
    const harbor2 = try boxPoly(a, 41, 40, 60, 60);
    const cells2 = [_]plane.Cell{
        .{ .cscl = 100_000, .band_floor = 9, .order = 0, .cov1 = &.{coarse} },
        .{ .cscl = 20_000, .band_floor = 13, .order = 1, .cov1 = &.{harbor2} },
        .{ .cscl = 20_000, .band_floor = 13, .order = 2, .cov1 = &.{far} },
    };
    var fresh = try build(testing.allocator, &cells2);
    defer fresh.deinit();
    const want = try serialize(testing.allocator, &fresh, &ids);
    defer testing.allocator.free(want);

    var res = try buildIncremental(testing.allocator, &cells2, &ids, bytes);
    defer res.part.deinit();
    const got = try serialize(testing.allocator, &res.part, &ids);
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, want, got);
    try testing.expect(res.adopted > 0); // the far cell's slots adopted
    try testing.expect(res.swept > 0); // the changed neighborhood recomputed

    // A truncated blob, a bad magic, and an older version are caught, not UB.
    try testing.expectError(error.BadChecksum, buildIncremental(testing.allocator, &cells, &ids, bytes[0 .. bytes.len - 4]));
    try testing.expectError(error.Truncated, buildIncremental(testing.allocator, &cells, &ids, bytes[0..12]));
    const bad: [8]u8 = @splat(0);
    try testing.expectError(error.BadMagic, buildIncremental(testing.allocator, &cells, &ids, &bad));
    const old = try testing.allocator.dupe(u8, bytes);
    defer testing.allocator.free(old);
    std.mem.writeInt(u32, old[4..8], FORMAT_VERSION - 1, .little);
    try testing.expectError(error.UnsupportedVersion, buildIncremental(testing.allocator, &cells, &ids, old));
}

test "sidecar: each damaged byte is an error, and never another border" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cells = [_]plane.Cell{
        .{ .cscl = 100_000, .band_floor = 9, .order = 0, .cov1 = &.{try boxPoly(a, 0, 0, 100_000, 100_000)} },
        .{ .cscl = 20_000, .band_floor = 13, .order = 1, .cov1 = &.{try boxPoly(a, 40_000, 40_000, 60_000, 60_000)} },
    };
    const ids = [_]CellId{ .{ .name = "US4COARSE", .date = "1" }, .{ .name = "US5HARBR", .date = "1" } };
    var part = try build(testing.allocator, &cells);
    defer part.deinit();
    const good = try serialize(testing.allocator, &part, &ids);
    defer testing.allocator.free(good);

    var res = try buildIncremental(testing.allocator, &cells, &ids, good);
    defer res.part.deinit();
    try testing.expectEqual(0, res.swept); // the good control
    try testing.expectEqual(1, res.part.ownerAt(14, 50_000, 50_000));

    const bad = try a.dupe(u8, good);
    for (bad, 0..) |*b, i| {
        for ([_]u8{ 0x01, 0x40 }) |bit| {
            b.* ^= bit;
            defer b.* ^= bit;
            const want: LoadError = if (i < 4) error.BadMagic else if (i < 8) error.UnsupportedVersion else error.BadChecksum;
            try testing.expectError(want, buildIncremental(testing.allocator, &cells, &ids, bad));
        }
    }
}

/// A sidecar of one cell ("A", "1") with one box, for the tests of the reader.
/// The header is 16 bytes and the id 14, so the one band map starts at 30:
/// tier @30, n_faces @31, n_empty @35, then the first face: id_ref @39,
/// digest @43, n_rings @51, and n_pts of its first ring @55.
fn testSidecar(gpa: std.mem.Allocator, a: std.mem.Allocator) ![]u8 {
    const cells = [_]plane.Cell{.{ .cscl = 20_000, .band_floor = 13, .order = 0, .cov1 = &.{try boxPoly(a, 0, 0, 10, 10)} }};
    var part = try build(gpa, &cells);
    defer part.deinit();
    return serialize(gpa, &part, &.{.{ .name = "A", .date = "1" }});
}

fn readTestSidecar(a: std.mem.Allocator, bytes: []const u8) LoadError!usize {
    var pool = std.AutoHashMap(plane.AdoptCtx.PoolKey, plane.Poly).init(a);
    const ids = [_]CellId{.{ .name = "A", .date = "1" }};
    const digests = [_]u64{std.mem.readInt(u64, bytes[22..30], .little)};
    try fillAdoptPool(a, bytes, &ids, &digests, &pool);
    return pool.count();
}

test "sidecar reader: counts, offsets, and sizes are checked before allocation" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = try testSidecar(testing.allocator, a);
    defer testing.allocator.free(good);
    try testing.expectEqual(@as(usize, 30), 16 + 2 + 1 + 2 + 1 + 8);
    try testing.expect(try readTestSidecar(a, good) > 0); // the good control

    const bad = try a.dupe(u8, good);
    const Case = struct { at: usize, v: u32, want: LoadError };
    for ([_]Case{
        .{ .at = 8, .v = 0xffff_ffff, .want = error.TooLarge }, // n_ids
        .{ .at = 8, .v = 1000, .want = error.Truncated }, // n_ids past the bytes
        .{ .at = 12, .v = 0xffff_ffff, .want = error.TooLarge }, // n_maps
        .{ .at = 12, .v = 200, .want = error.Truncated },
        .{ .at = 31, .v = 0xffff_ffff, .want = error.Truncated }, // n_faces
        .{ .at = 35, .v = 0xffff_ffff, .want = error.Truncated }, // n_empty
        .{ .at = 39, .v = 7, .want = error.Truncated }, // id_ref out of range
        .{ .at = 51, .v = 0xffff_ffff, .want = error.Truncated }, // n_rings
        .{ .at = 55, .v = 0xffff_ffff, .want = error.Truncated }, // n_pts
    }) |c| {
        @memcpy(bad, good);
        std.mem.writeInt(u32, bad[c.at..][0..4], c.v, .little);
        try testing.expectError(c.want, readTestSidecar(a, bad));
    }
    // A name length past the end of the bytes.
    @memcpy(bad, good);
    std.mem.writeInt(u16, bad[16..18], 0xffff, .little);
    try testing.expectError(error.Truncated, readTestSidecar(a, bad));

    // A sidecar over the size cap is refused before any count is read. The
    // pages past the header are never touched, so the test maps no memory.
    const big = try std.heap.page_allocator.alloc(u8, MAX_SIDECAR_BYTES + 1);
    defer std.heap.page_allocator.free(big);
    @memcpy(big[0..good.len], good);
    try testing.expectError(error.TooLarge, readTestSidecar(a, big));
}

test "sidecar reader: each truncation and random byte changes fail cleanly" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const good = try testSidecar(testing.allocator, arena.allocator());
    defer testing.allocator.free(good);
    for (30..good.len) |n| {
        _ = arena.reset(.retain_capacity);
        _ = readTestSidecar(arena.allocator(), good[0..n]) catch {};
    }
    var prng = std.Random.DefaultPrng.init(0x51de_0607);
    const r = prng.random();
    const buf = try testing.allocator.alloc(u8, good.len);
    defer testing.allocator.free(buf);
    for (0..4000) |_| {
        _ = arena.reset(.retain_capacity);
        @memcpy(buf, good);
        const k = r.intRangeAtMost(usize, 1, 4);
        for (0..k) |_| buf[r.uintLessThan(usize, buf.len)] = r.int(u8);
        const n = r.intRangeAtMost(usize, 30, buf.len);
        _ = readTestSidecar(arena.allocator(), buf[0..n]) catch {};
    }
}

test "coarsestScale: the coarsest cell of the places in a view, also over the 180th meridian" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const deg = 10_000_000;

    // A harbor chart of 1:12,000 beside a coast chart of 1:45,000, and one of
    // 1:90,000 on both sides of the 180th meridian.
    const cells = [_]plane.Cell{
        .{ .cscl = 12_000, .band_floor = 13, .order = 0, .cov1 = &.{try boxPoly(a, 0, 0, deg, deg)} },
        .{ .cscl = 45_000, .band_floor = 11, .order = 1, .cov1 = &.{try boxPoly(a, 0, 0, 2 * deg, deg)} },
        .{ .cscl = 90_000, .band_floor = 9, .order = 2, .cov1 = &.{ try boxPoly(a, 179 * deg, 0, 180 * deg, deg), try boxPoly(a, -180 * deg, 0, -179 * deg, deg) } },
    };
    var part = try build(testing.allocator, &cells);
    defer part.deinit();
    try testing.expectEqual(@as(i32, 12_000), part.coarsestScale(0.1, 0.1, 0.9, 0.9, 14));
    // The middle of the view is on the harbor chart, and its edge on the other one.
    try testing.expectEqual(@as(i32, 45_000), part.coarsestScale(0.3, 0.1, 1.2, 0.9, 14));
    // Below the band of the harbor chart the coast chart has all the ground.
    try testing.expectEqual(@as(i32, 45_000), part.coarsestScale(0.1, 0.1, 0.9, 0.9, 12));
    // A strip of a hundredth of the view has no say.
    try testing.expectEqual(@as(i32, 12_000), part.coarsestScale(0, 0.1, 1.01, 0.9, 14));
    try testing.expectEqual(@as(i32, 90_000), part.coarsestScale(179.5, 0.1, -179.5, 0.9, 14));
    try testing.expectEqual(@as(i32, 0), part.coarsestScale(50, 50, 51, 51, 14));
    for ([_]f64{ std.math.nan(f64), std.math.inf(f64), 1e300 }) |bad|
        try testing.expectEqual(@as(i32, 0), part.coarsestScale(bad, 0.1, 0.9, 0.9, 14));
    try testing.expectEqual(@as(i32, 0), part.coarsestScale(0.1, 0.9, 0.9, 0.1, 14));
    // The east side stays west of the west side, also one turn of the world later.
    try testing.expectEqual(@as(i32, 0), part.coarsestScale(360.9, 0.1, 0.1, 0.9, 14));
}

test "coarsestScale: the same as shownAt for each place, with random charts and views" {
    var prng = std.Random.DefaultPrng.init(124);
    const r = prng.random();
    for (0..60) |_| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var cells: [7]plane.Cell = undefined;
        for (&cells, 0..) |*c, k| {
            // Triangles have edges in each direction.
            const ring = try a.alloc(plane.Pt, 3);
            for (ring) |*p| p.* = .{ .x = r.intRangeAtMost(i64, -9_000_000, 9_000_000), .y = r.intRangeAtMost(i64, -9_000_000, 9_000_000) };
            const rings = try a.dupe([]const plane.Pt, &.{ring});
            c.* = .{ .cscl = @intCast(1000 + r.uintLessThan(u16, 9000)), .band_floor = r.intRangeAtMost(u8, 6, 13), .order = k, .cov1 = try a.dupe(plane.Poly, &.{rings}) };
        }
        var part = try build(testing.allocator, &cells);
        defer part.deinit();
        for (0..30) |_| {
            const west = r.float(f64) * 2 - 1;
            const south = r.float(f64) * 2 - 1;
            const wide = r.float(f64);
            const high = r.float(f64);
            const z = r.intRangeAtMost(u8, 4, 15);
            var want: i32 = 0;
            for (0..16) |i| for (0..16) |j| {
                const x: i64 = @intFromFloat((west + wide * (@as(f64, @floatFromInt(i)) + 0.5) / 16) * 1e7);
                const y: i64 = @intFromFloat((south + high * (@as(f64, @floatFromInt(j)) + 0.5) / 16) * 1e7);
                if (part.shownAt(z, x, y)) |ci| want = @max(want, cells[ci].cscl);
            };
            try testing.expectEqual(want, part.coarsestScale(west, south, west + wide, south + high, z));
        }
    }
}

test "fuzz: incremental build over a mutated set == fresh build, byte for byte" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var prng = std.Random.DefaultPrng.init(0x14C4E4E7);
    const rnd = prng.random();
    const grid: i64 = 64;

    const Gen = struct {
        fn cell(aa: std.mem.Allocator, r: std.Random, k: usize) !struct { c: plane.Cell, id: CellId } {
            const x0 = r.intRangeAtMost(i64, -6, 4) * grid;
            const y0 = r.intRangeAtMost(i64, -6, 4) * grid;
            const w = r.intRangeAtMost(i64, 1, 6) * grid;
            const h = r.intRangeAtMost(i64, 1, 6) * grid;
            const cov = try boxPoly(aa, x0, y0, x0 + w, y0 + h);
            const covs = try aa.alloc(plane.Poly, 1);
            covs[0] = cov;
            return .{
                .c = .{
                    .cscl = @intCast(1000 + k * 100),
                    .band_floor = r.intRangeAtMost(u8, 0, 13),
                    .order = k,
                    .reach = if (r.uintLessThan(u8, 4) == 0) r.intRangeAtMost(u8, 5, 13) else 255,
                    .cov1 = covs,
                },
                .id = .{
                    .name = try std.fmt.allocPrint(aa, "C{d}", .{k}),
                    .date = try std.fmt.allocPrint(aa, "202501{d:0>2}", .{(k % 28) + 1}),
                },
            };
        }
    };

    var trial: usize = 0;
    while (trial < 40) : (trial += 1) {
        const n = rnd.intRangeAtMost(usize, 2, 8);
        var cells_a = std.ArrayList(plane.Cell).empty;
        var ids_a = std.ArrayList(CellId).empty;
        for (0..n) |k| {
            const g = try Gen.cell(a, rnd, k);
            try cells_a.append(a, g.c);
            try ids_a.append(a, g.id);
        }
        var part_a = try build(testing.allocator, cells_a.items);
        const sc = try serialize(testing.allocator, &part_a, ids_a.items);
        part_a.deinit();
        defer testing.allocator.free(sc);

        // Mutate into set B: remove one, add one, or update one in place.
        var cells_b = std.ArrayList(plane.Cell).empty;
        try cells_b.appendSlice(a, cells_a.items);
        var ids_b = std.ArrayList(CellId).empty;
        try ids_b.appendSlice(a, ids_a.items);
        switch (rnd.uintLessThan(u8, 3)) {
            0 => { // remove a random cell (ranks recompute below)
                const victim = rnd.uintLessThan(usize, cells_b.items.len);
                _ = cells_b.orderedRemove(victim);
                _ = ids_b.orderedRemove(victim);
            },
            1 => { // add a new cell
                const g = try Gen.cell(a, rnd, n);
                try cells_b.append(a, g.c);
                try ids_b.append(a, g.id);
            },
            else => { // a chart update: new coverage, new date
                const victim = rnd.uintLessThan(usize, cells_b.items.len);
                const g = try Gen.cell(a, rnd, n + 1);
                cells_b.items[victim].cov1 = g.c.cov1;
                ids_b.items[victim].date = "20260101";
            },
        }
        // Re-rank order by (date, name) exactly as toPlaneCells does — order is
        // a derived rank, so a membership change reassigns it.
        const rank = try a.alloc(usize, cells_b.items.len);
        for (rank, 0..) |*v, i| v.* = i;
        std.mem.sort(usize, rank, ids_b.items, struct {
            fn lt(ids: []const CellId, x: usize, y: usize) bool {
                return ordersBeforeKeys(ids[x].date, ids[x].name, ids[y].date, ids[y].name);
            }
        }.lt);
        for (rank, 0..) |ci, r| cells_b.items[ci].order = r;

        var fresh = try build(testing.allocator, cells_b.items);
        const want = try serialize(testing.allocator, &fresh, ids_b.items);
        fresh.deinit();
        defer testing.allocator.free(want);

        var res = try buildIncremental(testing.allocator, cells_b.items, ids_b.items, sc);
        const got = try serialize(testing.allocator, &res.part, ids_b.items);
        res.part.deinit();
        defer testing.allocator.free(got);

        try testing.expectEqualSlices(u8, want, got);
        _ = arena.reset(.retain_capacity);
    }
}

test "merge: a one-pack sidecar seeds the union build; distant faces adopt" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Pack A around the origin, pack B far east — disjoint ground.
    const a_coarse = try boxPoly(a, 0, 0, 200, 200);
    const a_fine = try boxPoly(a, 50, 50, 100, 100);
    const b_coarse = try boxPoly(a, 5000, 0, 5200, 200);
    const b_fine = try boxPoly(a, 5050, 50, 5100, 100);

    const cells_a = [_]plane.Cell{
        .{ .cscl = 100_000, .band_floor = 9, .order = 0, .cov1 = &.{a_coarse} },
        .{ .cscl = 20_000, .band_floor = 13, .order = 1, .cov1 = &.{a_fine} },
    };
    const ids_a = [_]CellId{
        .{ .name = "US4WEST", .date = "20250101" },
        .{ .name = "US5WEST", .date = "20250102" },
    };
    var part_a = try build(testing.allocator, &cells_a);
    defer part_a.deinit();
    const sc = try serialize(testing.allocator, &part_a, &ids_a);
    defer testing.allocator.free(sc);

    // The union: A's cells keep their relative order; B appends after.
    const cells_u = [_]plane.Cell{
        .{ .cscl = 100_000, .band_floor = 9, .order = 0, .cov1 = &.{a_coarse} },
        .{ .cscl = 20_000, .band_floor = 13, .order = 1, .cov1 = &.{a_fine} },
        .{ .cscl = 100_000, .band_floor = 9, .order = 2, .cov1 = &.{b_coarse} },
        .{ .cscl = 20_000, .band_floor = 13, .order = 3, .cov1 = &.{b_fine} },
    };
    const ids_u = [_]CellId{
        .{ .name = "US4WEST", .date = "20250101" },
        .{ .name = "US5WEST", .date = "20250102" },
        .{ .name = "US4EAST", .date = "20250201" },
        .{ .name = "US5EAST", .date = "20250202" },
    };

    var fresh = try build(testing.allocator, &cells_u);
    defer fresh.deinit();
    const want = try serialize(testing.allocator, &fresh, &ids_u);
    defer testing.allocator.free(want);

    var res = try buildIncremental(testing.allocator, &cells_u, &ids_u, sc);
    defer res.part.deinit();
    const got = try serialize(testing.allocator, &res.part, &ids_u);
    defer testing.allocator.free(got);

    try testing.expectEqualSlices(u8, want, got);
    try testing.expect(res.adopted > 0); // A's ground, untouched by B, seeded the union
}

test "heldIn: the finer cell that waits, from the scale of the wider one on" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const deg = 10_000_000;
    const cells = [_]plane.Cell{
        .{ .cscl = 12_000, .band_floor = 13, .order = 0, .cov1 = &.{try boxPoly(a, 0, 0, deg, deg)} },
        .{ .cscl = 45_000, .band_floor = 11, .order = 1, .cov1 = &.{try boxPoly(a, 0, 0, 2 * deg, deg)} },
        // It is alone, so nothing waits for it.
        .{ .cscl = 12_000, .band_floor = 13, .order = 2, .cov1 = &.{try boxPoly(a, 10 * deg, 0, 11 * deg, deg)} },
        // On both sides of the 180th meridian.
        .{ .cscl = 90_000, .band_floor = 9, .order = 3, .cov1 = &.{ try boxPoly(a, 179 * deg, 0, 180 * deg, deg), try boxPoly(a, -180 * deg, 0, -179 * deg, deg) } },
        .{ .cscl = 22_000, .band_floor = 13, .order = 4, .cov1 = &.{try boxPoly(a, -180 * deg, 0, -179 * deg, deg)} },
    };
    var part = try build(testing.allocator, &cells);
    defer part.deinit();

    const h = part.heldIn(0, 0, 1, 1, 12, 40_000).?;
    try testing.expectEqual(@as(usize, 0), h.cell);
    try testing.expectEqual(@as(u8, 13), h.zoom);
    // The one of the middle, to the half of a step.
    try testing.expect(@abs(h.x - deg / 2) <= deg / 16 and @abs(h.y - deg / 2) <= deg / 16);
    // The wide chart is not larger than its scale.
    try testing.expectEqual(null, part.heldIn(0, 0, 1, 1, 12, 46_000));
    // The finer chart shows.
    try testing.expectEqual(null, part.heldIn(0, 0, 1, 1, 13, 20_000));
    // The view has only the wide chart.
    try testing.expectEqual(null, part.heldIn(1.1, 0, 1.9, 1, 12, 40_000));
    // No wider chart is there.
    try testing.expectEqual(null, part.heldIn(10, 0, 11, 1, 12, 5_000));
    const over = part.heldIn(179.5, 0, -179.5, 1, 11, 80_000).?;
    try testing.expectEqual(@as(usize, 4), over.cell);
    try testing.expect(over.x < 0);
    for ([_]f64{ std.math.nan(f64), std.math.inf(f64), 1e300 }) |bad| {
        try testing.expectEqual(null, part.heldIn(bad, 0, 1, 1, 12, 40_000));
        try testing.expectEqual(null, part.heldIn(0, 0, 1, 1, 12, if (bad == 1e300) std.math.nan(f64) else bad));
    }
}

test "heldIn: the same as shownAt for each place and zoom, with random charts and views" {
    var prng = std.Random.DefaultPrng.init(159);
    const r = prng.random();
    var found: usize = 0;
    for (0..60) |_| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var cells: [7]plane.Cell = undefined;
        for (&cells, 0..) |*c, k| {
            const ring = try a.alloc(plane.Pt, 3);
            for (ring) |*p| p.* = .{ .x = r.intRangeAtMost(i64, -9_000_000, 9_000_000), .y = r.intRangeAtMost(i64, -9_000_000, 9_000_000) };
            const rings = try a.dupe([]const plane.Pt, &.{ring});
            // A finer chart begins later, as with bands.
            c.* = .{ .cscl = @intCast(9000 - 1000 * k), .band_floor = @intCast(6 + k), .order = k, .cov1 = try a.dupe(plane.Poly, &.{rings}) };
        }
        var part = try build(testing.allocator, &cells);
        defer part.deinit();
        for (0..30) |_| {
            const west = r.float(f64) - 1;
            const south = r.float(f64) - 1;
            const wide = r.float(f64);
            const z = r.intRangeAtMost(u8, 5, 12);
            const denom = r.float(f64) * 9000;
            var want: ?u8 = null;
            for (0..16) |i| for (0..16) |j| {
                const lat = south + wide * (@as(f64, @floatFromInt(j)) + 0.5) / 16;
                const x: i64 = @intFromFloat((west + wide * (@as(f64, @floatFromInt(i)) + 0.5) / 16) * 1e7);
                const y: i64 = @intFromFloat(lat * 1e7);
                const now = part.shownAt(z, x, y) orelse continue;
                if (denom * @cos(std.math.degreesToRadians(lat)) >= @as(f64, @floatFromInt(cells[now].cscl))) continue;
                for (z + 1..16) |later| {
                    const ci = part.shownAt(@intCast(later), x, y).?;
                    if (cells[ci].cscl < cells[now].cscl) {
                        want = @min(want orelse 255, @as(u8, @intCast(later)));
                        break;
                    }
                }
            };
            const got = part.heldIn(west, south, west + wide, south + wide, z, denom);
            try testing.expectEqual(want, if (got) |g| g.zoom else null);
            if (got) |g| {
                found += 1;
                try testing.expectEqual(g.cell, part.shownAt(g.zoom, g.x, g.y).?);
            }
        }
    }
    try testing.expect(found > 100);
}

// `last` leaves a wide cell out of the fine maps. It may change no answer: neither who
// shows a place, nor the ground that a fill takes from the coarser maps, nor what waits.
test "a cell that a fine map leaves out keeps its ground" {
    var prng = std.Random.DefaultPrng.init(0x1a57);
    const r = prng.random();
    var left_out: usize = 0;
    for (0..60) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const with = try a.alloc(plane.Cell, 14);
        for (with, 0..) |*c, i| {
            const k = r.uintLessThan(u5, 6);
            // The coordinates are odd, and the places below are even.
            const x = 2 * r.intRangeAtMost(i64, -40, 40) + 1;
            const y = 2 * r.intRangeAtMost(i64, -40, 40) + 1;
            const size = 2 * r.intRangeAtMost(i64, 1, @as(i64, 6) + 8 * @as(i64, k));
            const cov = try a.alloc(plane.Poly, 1);
            cov[0] = try boxPoly(a, x, y, x + size, y + size);
            c.* = .{ .cscl = @as(i32, 1000) << k, .band_floor = 10 - 2 * @as(u8, k), .last = 11 - 2 * @as(u8, k) + r.uintLessThan(u8, 3), .order = i, .cov1 = cov };
        }
        const without = try a.dupe(plane.Cell, with);
        for (without) |*c| c.last = 255;
        var short = try build(testing.allocator, with);
        defer short.deinit();
        var full = try build(testing.allocator, without);
        defer full.deinit();
        for (full.maps, short.maps) |m, s| left_out += m.faces.len - s.faces.len;
        for (0..13) |tier| for (0..200) |_| {
            const x = 2 * r.intRangeAtMost(i64, -50, 80);
            const y = 2 * r.intRangeAtMost(i64, -50, 80);
            errdefer std.debug.print("tier {d} at {d} {d}\n", .{ tier, x, y });
            const t: u8 = @intCast(tier);
            try testing.expectEqual(full.shownAt(t, x, y), short.shownAt(t, x, y));
            const lon = @as(f64, @floatFromInt(x)) / 1e7;
            const lat = @as(f64, @floatFromInt(y)) / 1e7;
            const waits = [2]?Partition.Held{ full.heldIn(lon, lat, lon, lat, t, 1), short.heldIn(lon, lat, lon, lat, t, 1) };
            try testing.expectEqual(waits[0], waits[1]);
        };
    }
    try testing.expect(left_out > 1000);
}
