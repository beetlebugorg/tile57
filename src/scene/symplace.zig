//! The place of the symbol of an area.
//!
//! A symbol of an area is at the representative point of the area (S-52 PresLib
//! 8.5.1). Two cases put it on ground that the chart does not cover:
//!
//! - The area goes past the coverage of the chart (M_COVR), and its
//!   representative point is out there. `areaPoint` gives the representative
//!   point of the covered part.
//! - The point is on covered ground, and the symbol is not. Many symbols of
//!   areas have their pivot outside of the drawing, so that two of them at one
//!   point do not cover each other: CTNARE51 is 17 mm away from its pivot. Near
//!   the limit of the chart the drawing is then on the ground with no data.
//!   `pivot` gives the nearest pivot with the pivot and the middle of the
//!   symbol on covered ground.
//!
//! No symbol is removed: with no such place, it stays where it is.
//!
//! The distance from the pivot to the drawing has a fixed size on the display,
//! so the move depends on the zoom of the tile. All positions here are in the
//! web-mercator square of tile.lonLatToWorld.
//!
//! The box of a symbol is the `symbolBox` of its SVG in the portrayal catalogue.

const std = @import("std");
const Allocator = std.mem.Allocator;
const s57 = @import("s57");
const tile = @import("tiles").tile;
const geometry = @import("geometry");
const symbols = @import("catalog").symbols;
const SYMBOL_SCALE: f64 = @import("render").sndfrm.SYMBOL_SCALE;

pub const Coverage = []const []const []const s57.LonLat;

/// The drawing of a tile is from 0.71 to 1.41 times its own size in a view, and
/// a map shows a tile up to one zoom deeper. The middle of the symbol is on
/// covered ground for each of these.
const STRETCHES = [_]f64{ 0.5, std.math.sqrt1_2, 1, std.math.sqrt2 };

/// The longest move of a pivot, for each mm from the pivot to the middle.
const MAX_MOVE = 2.0;

/// The longest distance in mm from the pivot of a symbol to its middle. The
/// test of the catalogue below checks it.
pub const MAX_OFFSET_MM = 31.0;

/// The drawing of a symbol with a shorter distance is around its pivot.
const MIN_OFFSET_MM = 1.0;

/// One mm on the display, in tiles of 256 reference px.
const TILES_PER_MM = 100.0 * SYMBOL_SCALE / 256.0;

/// The representative point of the part of an area that the chart covers. The
/// representative point of the full area when the chart has no coverage, or
/// when no part of the area is covered.
pub fn areaPoint(a: Allocator, parts: []const []s57.LonLat, coverage: Coverage) ?s57.LonLat {
    const full = s57.areaRepresentativePoint(a, parts) orelse return null;
    if (coverage.len == 0 or s57.coverageContains(coverage, full.lon(), full.lat())) return full;
    var best: ?s57.LonLat = null;
    var best_area: f64 = 0;
    const subject = toPts(a, parts) catch return full;
    for (coverage) |poly| {
        const clip = toPts(a, poly) catch return full;
        const rings = geometry.boolean.compute(a, subject, clip, .intersect) catch continue;
        // areaRepresentativePoint searches in the box of the first ring, and
        // tests all rings, so the largest ring goes first.
        var largest: usize = 0;
        var area: f64 = 0;
        for (rings, 0..) |r, i| if (ringArea(r) > area) {
            area = ringArea(r);
            largest = i;
        };
        if (area <= best_area) continue;
        const out = a.alloc([]s57.LonLat, rings.len) catch return full;
        for (rings, out) |r, *o| {
            o.* = a.alloc(s57.LonLat, r.len) catch return full;
            for (r, o.*) |p, *q| q.* = .{ .lon_e7 = @intCast(p.x), .lat_e7 = @intCast(p.y) };
        }
        std.mem.swap([]s57.LonLat, &out[0], &out[largest]);
        if (s57.areaRepresentativePoint(a, out)) |p| {
            best = p;
            best_area = area;
        }
    }
    return best orelse full;
}

fn toPts(a: Allocator, rings: []const []const s57.LonLat) ![]const []const geometry.boolean.Pt {
    const out = try a.alloc([]const geometry.boolean.Pt, rings.len);
    for (rings, out) |ring, *o| {
        const pts = try a.alloc(geometry.boolean.Pt, ring.len);
        for (ring, pts) |p, *q| q.* = .{ .x = p.lon_e7, .y = p.lat_e7 };
        o.* = pts;
    }
    return out;
}

/// Twice the size of a ring, with no sign.
fn ringArea(ring: []const geometry.boolean.Pt) f64 {
    if (ring.len == 0) return 0;
    var sum: f64 = 0;
    var prev = ring[ring.len - 1];
    for (ring) |p| {
        sum += @as(f64, @floatFromInt(prev.x - ring[0].x)) * @as(f64, @floatFromInt(p.y - ring[0].y)) -
            @as(f64, @floatFromInt(p.x - ring[0].x)) * @as(f64, @floatFromInt(prev.y - ring[0].y));
        prev = p;
    }
    return @abs(sum);
}

/// The middle of the box of a symbol, in mm from its pivot (x right, y down).
/// Null for a name that the catalogue does not have.
fn middle(name: []const u8) ?[2]f64 {
    var lo: usize = 0;
    var hi: usize = symbols.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        switch (std.mem.order(u8, symbols[mid].name, name)) {
            .eq => return middleOfSvg(symbols[mid].bytes),
            .lt => lo = mid + 1,
            .gt => hi = mid,
        }
    }
    return null;
}

fn middleOfSvg(svg: []const u8) ?[2]f64 {
    const at = std.mem.indexOf(u8, svg, "class=\"symbolBox") orelse return null;
    const start = std.mem.lastIndexOfScalar(u8, svg[0..at], '<') orelse return null;
    const end = std.mem.indexOfScalarPos(u8, svg, at, '>') orelse return null;
    const tag = svg[start..end];
    const x = attr(tag, " x=\"") orelse return null;
    const y = attr(tag, " y=\"") orelse return null;
    const w = attr(tag, " width=\"") orelse return null;
    const h = attr(tag, " height=\"") orelse return null;
    return .{ x + w / 2, y + h / 2 };
}

fn attr(tag: []const u8, comptime key: []const u8) ?f64 {
    const at = (std.mem.indexOf(u8, tag, key) orelse return null) + key.len;
    const end = std.mem.indexOfScalarPos(u8, tag, at, '"') orelse return null;
    const v = std.fmt.parseFloat(f64, tag[at..end]) catch return null;
    return if (std.math.isFinite(v)) v else null;
}

/// Where the pivot of symbol `name` goes in the tiles of zoom `z`, for an area
/// with its representative point at `at`. This is `at` when the drawing is on
/// covered ground, when the chart has no coverage, and when no place near the
/// area is better. It is `at` too when the pivot cannot be in the tile `tb`
/// ([w, s, e, n]): then the caller does not draw it there.
pub fn pivot(coverage: Coverage, at: s57.LonLat, name: []const u8, rotation_deg: f64, z: u8, tb: [4]f64) s57.LonLat {
    if (coverage.len == 0) return at;
    const mm = middle(name) orelse return at;
    const len_mm = @min(std.math.hypot(mm[0], mm[1]), MAX_OFFSET_MM);
    if (len_mm < MIN_OFFSET_MM or !canReach(at, len_mm, tb)) return at;
    const unit = TILES_PER_MM / @as(f64, @floatFromInt(@as(u32, 1) << @intCast(@min(z, 31))));
    const r = if (std.math.isFinite(rotation_deg)) std.math.degreesToRadians(rotation_deg) else 0;
    const offset = [2]f64{ (mm[0] * @cos(r) - mm[1] * @sin(r)) * unit, (mm[0] * @sin(r) + mm[1] * @cos(r)) * unit };
    const p = tile.lonLatToWorld(at.lon(), at.lat());
    // Off the coverage there is no covered part of the area (areaPoint).
    if (onCoverage(coverage, p, offset) or !s57.coverageContains(coverage, at.lon(), at.lat())) return at;

    const box = worldBox(coverage);
    // The first fit on circles that grow, so the pivot stays near the area.
    const STEPS = 24;
    const DIRECTIONS = 16;
    for (1..STEPS + 1) |i| {
        const radius = len_mm * unit * MAX_MOVE * @as(f64, @floatFromInt(i)) / STEPS;
        for (0..DIRECTIONS) |d| {
            const t = 2 * std.math.pi * @as(f64, @floatFromInt(d)) / DIRECTIONS;
            const q = [2]f64{ p[0] + radius * @cos(t), p[1] + radius * @sin(t) };
            // The box rejects most of the places with no look at each edge.
            if (!inBox(box, q) or !inBox(box, .{ q[0] + offset[0], q[1] + offset[1] })) continue;
            if (onCoverage(coverage, q, offset)) return lonLat(q);
        }
    }
    return at;
}

/// The box of the coverage: [min x, min y, max x, max y].
fn worldBox(coverage: Coverage) [4]f64 {
    var b = [4]f64{ 180, 90, -180, -90 };
    for (coverage) |poly| for (poly) |ring| for (ring) |p| {
        b = .{ @min(b[0], p.lon()), @min(b[1], p.lat()), @max(b[2], p.lon()), @max(b[3], p.lat()) };
    };
    const nw = tile.lonLatToWorld(b[0], b[3]);
    const se = tile.lonLatToWorld(b[2], b[1]);
    return .{ nw[0], nw[1], se[0], se[1] };
}

fn inBox(b: [4]f64, p: [2]f64) bool {
    return p[0] >= b[0] and p[0] <= b[2] and p[1] >= b[1] and p[1] <= b[3];
}

/// True when a pivot and the middle of its symbol are on covered ground.
fn onCoverage(coverage: Coverage, p: [2]f64, offset: [2]f64) bool {
    if (!covered(coverage, p)) return false;
    for (STRETCHES) |k| if (!covered(coverage, .{ p[0] + k * offset[0], p[1] + k * offset[1] })) return false;
    return true;
}

fn covered(coverage: Coverage, w: [2]f64) bool {
    if (!(w[0] >= 0 and w[0] <= 1 and w[1] >= 0 and w[1] <= 1)) return false;
    const p = lonLat(w);
    return s57.coverageContains(coverage, p.lon(), p.lat());
}

fn lonLat(w: [2]f64) s57.LonLat {
    const lat = std.math.atan(std.math.sinh(std.math.pi * (1 - 2 * w[1])));
    return s57.LonLat.init(w[0] * 360 - 180, std.math.radiansToDegrees(lat));
}

/// True when the limit of the coverage is so near to the tile `tb` that the
/// pivot of a symbol can move into the tile or out of it.
pub fn nearLimit(coverage: Coverage, tb: [4]f64) bool {
    // The pivot moves up to MAX_MOVE, and the drawing goes past the limit.
    return limitIn(coverage, widened(tb, (MAX_MOVE + std.math.sqrt2) * MAX_OFFSET_MM * TILES_PER_MM));
}

/// True when the pivot of a symbol can move from `at` into the tile `tb`: the
/// tile and the limit of the coverage are near. `mm` is the distance from the
/// pivot to the middle of the symbol.
pub fn movesInto(coverage: Coverage, at: s57.LonLat, mm: f64, tb: [4]f64) bool {
    if (mm < MIN_OFFSET_MM or !canReach(at, mm, tb)) return false;
    const w = (tb[2] - tb[0]) * std.math.sqrt2 * mm * TILES_PER_MM;
    const h = (tb[3] - tb[1]) * std.math.sqrt2 * mm * TILES_PER_MM;
    return limitIn(coverage, .{ at.lon() - w, at.lat() - h, at.lon() + w, at.lat() + h });
}

/// movesInto for an area with the box `area` ([w, s, e, n]) and any symbol.
pub fn mayMoveInto(area: [4]f64, tb: [4]f64) bool {
    const b = widened(tb, MAX_MOVE * MAX_OFFSET_MM * TILES_PER_MM);
    return area[0] <= b[2] and area[2] >= b[0] and area[1] <= b[3] and area[3] >= b[1];
}

fn canReach(p: s57.LonLat, mm: f64, tb: [4]f64) bool {
    const b = widened(tb, MAX_MOVE * mm * TILES_PER_MM);
    return p.lon() >= b[0] and p.lon() <= b[2] and p.lat() >= b[1] and p.lat() <= b[3];
}

/// The tile `tb` with a border of `tiles` tiles.
fn widened(tb: [4]f64, tiles: f64) [4]f64 {
    const mx = (tb[2] - tb[0]) * tiles;
    const my = (tb[3] - tb[1]) * tiles;
    return .{ tb[0] - mx, tb[1] - my, tb[2] + mx, tb[3] + my };
}

/// True when an edge of the coverage is in a box. It tests the box of the
/// edge: a slanted edge can pass by, and that costs only time.
fn limitIn(coverage: Coverage, box: [4]f64) bool {
    for (coverage) |poly| for (poly) |ring| {
        if (ring.len == 0) continue;
        var prev = ring[ring.len - 1];
        for (ring) |p| {
            if (@max(prev.lon(), p.lon()) >= box[0] and @min(prev.lon(), p.lon()) <= box[2] and
                @max(prev.lat(), p.lat()) >= box[1] and @min(prev.lat(), p.lat()) <= box[3]) return true;
            prev = p;
        }
    };
    return false;
}

/// The longest distance in mm from the pivot to the middle, of the symbols in
/// an instruction stream.
pub fn longestOffset(stream: []const u8) f32 {
    const KEY = "PointInstruction:";
    var longest: f64 = 0;
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, stream, at, KEY)) |i| {
        const start = i + KEY.len;
        at = std.mem.indexOfScalarPos(u8, stream, start, ';') orelse stream.len;
        longest = @max(longest, offsetOf(stream[start..at]));
    }
    return @floatCast(longest);
}

/// The distance in mm from the pivot of a symbol to its middle.
pub fn offsetOf(name: []const u8) f64 {
    const mm = middle(name) orelse return 0;
    return @min(std.math.hypot(mm[0], mm[1]), MAX_OFFSET_MM);
}

test "middle: finds the box of each symbol of the catalogue" {
    var boxes: usize = 0;
    for (symbols) |s| {
        const mm = middle(s.name) orelse continue;
        boxes += 1;
        // The move of a pivot has this limit.
        try std.testing.expect(std.math.hypot(mm[0], mm[1]) < MAX_OFFSET_MM);
    }
    // A few symbols have no box. A search that finds none fails here.
    try std.testing.expect(boxes * 10 > symbols.len * 9);
    const caution = middle("CTNARE51").?;
    try std.testing.expectApproxEqAbs(-12.88, caution[0], 0.01);
    try std.testing.expectApproxEqAbs(10.97, caution[1], 0.01);
    try std.testing.expect(middle("NOSUCH99") == null);
}

test "areaPoint: an area past the coverage has its point in the covered part" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const box = struct {
        fn of(al: Allocator, w: f64, s: f64, e: f64, n: f64) ![]s57.LonLat {
            return al.dupe(s57.LonLat, &.{
                s57.LonLat.init(w, s), s57.LonLat.init(e, s), s57.LonLat.init(e, n), s57.LonLat.init(w, n), s57.LonLat.init(w, s),
            });
        }
    }.of;
    const rings = [_][]const s57.LonLat{try box(a, 0, 0, 1, 1)};
    const coverage = [_][]const []const s57.LonLat{&rings};

    // Most of the area is south of the chart.
    const past = [_][]s57.LonLat{try box(a, 0.2, -3, 0.6, 0.2)};
    const p = areaPoint(a, &past, &coverage).?;
    try std.testing.expectApproxEqAbs(0.4, p.lon(), 1e-6);
    try std.testing.expectApproxEqAbs(0.1, p.lat(), 1e-6);
    // An area in the chart, and an area with no covered part, keep their point.
    const within = [_][]s57.LonLat{try box(a, 0.2, 0.2, 0.4, 0.4)};
    try std.testing.expectEqual(s57.areaRepresentativePoint(a, &within).?, areaPoint(a, &within, &coverage).?);
    const off = [_][]s57.LonLat{try box(a, 3, 3, 4, 4)};
    try std.testing.expectEqual(s57.areaRepresentativePoint(a, &off).?, areaPoint(a, &off, &coverage).?);
    try std.testing.expectEqual(s57.areaRepresentativePoint(a, &past).?, areaPoint(a, &past, &.{}).?);
}
