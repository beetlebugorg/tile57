//! Lines on a shared edge (S-52 PresLib 10.3.4.1): where two objects have a
//! line on the same edge, only the line of the higher display priority draws.
//! Two lines of equal priority both draw. Points, patterns, and text take no
//! part.
//!
//! `build` runs one time for a cell. It lists each segment of each line, sorts
//! the list by the two ends of the segment, and reads each group of equal
//! segments. It compares positions, not edge records, because two features can
//! have the same line in two records. The result has the parts that stay of
//! each line that loses a segment. A line that loses none is not in it, so the
//! tiles of such a line cost no more than before.
//!
//! A tile serves each selection of the mariner. A line thus hides another one
//! only when it shows each time that the other one shows, and on top of it: to the
//! same or a smaller scale, with no dates, and with the same style of the boundaries.
//! A line under the radar hides one over it too, while no radar is there. The mariner
//! can still turn off each viewing group and each display category. So a hidden part
//! stays in the tile with the group of the higher line, and with its category when that
//! one can be off alone. It shows while one of the two is off, and a pick finds it each
//! time: the picture hides the line, and not the fact.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const s57 = @import("s57");
const s101 = @import("s101");
const scene = @import("scene.zig");
const instructions = s101.instructions;
const symins = @import("symins.zig");
const mariner = @import("style").mariner;
const rs = @import("render").surface;

const Allocator = std.mem.Allocator;

/// One line of one feature in one pass: the index in `Portrayal.lines`, and
/// true for the pass with plain boundaries.
pub const Key = struct { feature: u32, line: u32, plain: bool = false };

/// A line with a hidden segment. `kept` are the parts that no line hides. Each entry
/// of `under` has the parts below a line of `over`: they show only while the mariner
/// has that one off.
pub const Cut = struct {
    kept: s57.DrawnBoundary,
    under: []const Under = &.{},

    pub const Under = struct { over: Over, parts: s57.DrawnBoundary };
};

/// What can turn a line off that hides another one: its viewing group, and its display
/// category when the one below shows in a selection without it. `radar` is true for a line
/// under the radar over one that is over it: with a picture of the radar, or of another
/// image, the two stand on two sides of it and both show.
pub const Over = struct {
    vg: i64,
    category: ?i64 = null,
    radar: bool = false,
    /// The safety contour on the same edge. It shows for some safety contours of the
    /// mariner, and it hides the line then. With `vg` 0, no other line hides it.
    safety: ?Safety = null,

    /// Greater for a line that is off in more selections
    fn often(o: Over) i64 {
        return (o.category orelse 0) + @as(i64, if (o.radar) 4 else 0);
    }
};

/// The two depths of a safety contour line (s57.safety.Edge) and the value of the depth
/// contour on it, as bits: a table can have them as a key.
pub const Safety = struct {
    lo: u64,
    hi: u64,
    valdco: ?u64,

    fn of(run: s57.safety.Run) Safety {
        return .{ .lo = @bitCast(run.lo), .hi = @bitCast(run.hi), .valdco = if (run.valdco) |v| @bitCast(v) else null };
    }
    pub fn edge(s: Safety) rs.SafetyEdge {
        return .{ .lo = @bitCast(s.lo), .hi = @bitCast(s.hi), .valdco = if (s.valdco) |v| @bitCast(v) else null };
    }
};

/// The lines with a hidden segment.
pub const Cuts = std.AutoHashMapUnmanaged(Key, Cut);

/// What `build` reads beside the cell. See scene.CellRef.
pub const Streams = struct {
    base: []const ?[]const u8,
    plain: ?[]const ?[]const u8 = null,
    dangers: ?[]const s57.danger.Entry = null,
    /// The assembled geometry of each feature (scene.GeoParts), or null.
    geo: ?[]const ?[][]s57.LonLat = null,
    /// The points that a tile keeps, as for the areas on the same edges.
    ranks: ?*const scene.PointRanks = null,
    /// Parsed from these exact base streams for this portrayal pass.
    prepared: ?scene.ParsedFeatures = null,
};

/// The two passes of the boundaries, as bits.
const SYMBOLIZED: u2 = 1;
const PLAIN: u2 = 2;

const Use = struct {
    key: Key,
    passes: u2,
    priority: i64,
    plane: i64,
    category: i64,
    vg: i64,
    /// Null for a line that shows at each scale.
    scamin: ?i64,
    /// False for a line that can be off while a line below it shows.
    hides: bool,
    parts: []const []s57.LonLat,

    fn over(w: Use, l: Use) bool {
        if (!w.hides or w.key.feature == l.key.feature) return false;
        if (w.priority <= l.priority) return false;
        const most = w.scamin orelse return true;
        return if (l.scamin) |s| most >= s else false;
    }

    /// What turns `w` off while `l` shows.
    fn off(w: Use, l: Use) Over {
        // The switches of Standard and Other are apart: Other can show with Standard off.
        const alone = (w.category != 0 and w.category != l.category) or for (mariner.VG_SHALLOW_DANGERS) |vg| {
            // Such a danger shows with the Standard display off too (resolve.liveCategory).
            if (l.vg == vg) break w.category != 0;
        } else false;
        return .{ .vg = w.vg, .category = if (alone) w.category else null, .radar = w.plane < l.plane };
    }
};

/// Each hidden segment of a line, with what turns off the line above it.
const Hidden = std.AutoHashMapUnmanaged(Segment, Over);

const Segment = struct {
    ends: [4]i32,
    use: u32,

    fn of(p: s57.LonLat, q: s57.LonLat, use: u32) Segment {
        const a = [2]i32{ p.lon_e7, p.lat_e7 };
        const b = [2]i32{ q.lon_e7, q.lat_e7 };
        const first = a[0] < b[0] or (a[0] == b[0] and a[1] <= b[1]);
        return .{ .ends = if (first) a ++ b else b ++ a, .use = use };
    }

    fn less(_: void, x: Segment, y: Segment) bool {
        for (x.ends, y.ends) |i, j| if (i != j) return i < j;
        return x.use < y.use;
    }
};

// Sort by the first longitude in small, sequential passes. All ties
// still use the full comparator so that grouping, winner selection and
// the order of cuts are identical for reversed and repeated segments.
fn ordered(coord: i32) u32 {
    return @as(u32, @bitCast(coord)) ^ 0x8000_0000;
}
fn sortSegments(a: Allocator, rows: []Segment) void {
    if (rows.len < 1024 or rows.len > std.math.maxInt(u32))
        return std.mem.sortUnstable(Segment, rows, {}, Segment.less);
    for (rows[1..]) |v| {
        if (v.ends[0] != rows[0].ends[0]) return bucketFirst(0, a, rows);
    }
    // A vertical run has a constant longitude. Latitude is then the
    // first field that can distinguish two rows.
    return bucketFirst(1, a, rows);
}
fn bucketFirst(comptime axis: usize, a: Allocator, rows: []Segment) void {
    var hist: [4][256]u32 = @splat(@splat(0));
    for (rows) |r| {
        const x = ordered(r.ends[axis]);
        inline for (0..4) |i| hist[i][(x >> (8 * i)) & 255] += 1;
    }
    var start: usize = 0;
    while (start < 4 and hist[start][(ordered(rows[0].ends[axis]) >> @intCast(8 * start)) & 255] == rows.len) : (start += 1) {}
    if (start == 4) return std.mem.sortUnstable(Segment, rows, {}, Segment.less);
    const scratch = a.alloc(Segment, rows.len) catch return std.mem.sortUnstable(Segment, rows, {}, Segment.less);
    defer a.free(scratch);
    var src = rows;
    var out = scratch;
    inline for (0..4) |i| {
        const h = &hist[i];
        if (h[(ordered(src[0].ends[axis]) >> (8 * i)) & 255] != src.len) {
            var pos: u32 = 0;
            for (h) |*v| {
                const count = v.*;
                v.* = pos;
                pos += count;
            }
            for (src) |r| {
                const p = &h[(ordered(r.ends[axis]) >> (8 * i)) & 255];
                out[p.*] = r;
                p.* += 1;
            }
            const t = out;
            out = src;
            src = t;
        }
    }
    if (src.ptr != rows.ptr) @memcpy(rows, src);
    var i: usize = 0;
    while (i < rows.len) {
        const lo = i;
        i += 1;
        while (i < rows.len and rows[i].ends[axis] == rows[lo].ends[axis]) i += 1;
        const n = i - lo;
        if (n > 2) {
            std.mem.sortUnstable(Segment, rows[lo..i], {}, Segment.less);
        } else if (n == 2 and Segment.less({}, rows[lo + 1], rows[lo])) {
            std.mem.swap(Segment, &rows[lo], &rows[lo + 1]);
        }
    }
}

/// Finds the hidden segments of `cell`. The result is in `out`, and the work
/// memory is free at the return.
pub fn build(out: Allocator, cell: *const s57.Cell, streams: Streams) !Cuts {
    return buildWithScratch(out, out, cell, streams);
}

/// The sort and the table of hidden segments are temporary. When the output
/// lives in a chart arena, use its backing allocator for the work arena so
/// these allocations can actually be returned before the chart is evicted.
pub fn buildWithScratch(out: Allocator, scratch: Allocator, cell: *const s57.Cell, streams: Streams) !Cuts {
    var arena = std.heap.ArenaAllocator.init(scratch);
    defer arena.deinit();
    const a = arena.allocator();

    var uses = std.ArrayList(Use).empty;
    for (cell.features, 0..) |f, fi| {
        if (f.prim != 2 and f.prim != 3) continue;
        const base = (if (fi < streams.base.len) streams.base[fi] else null) orelse continue;
        // The marks of such a danger follow the settings of the mariner.
        if (f.objl == 86 or f.objl == 153 or f.objl == 159) if (streams.dangers) |d| {
            if (fi >= d.len or d[fi] != .fixed) continue;
        };
        const plain: ?[]const u8 = if (f.prim == 3) (if (streams.plain) |p| (if (fi < p.len) p[fi] else null) else null) else null;
        const two = if (plain) |p| !std.mem.eql(u8, base, p) else false;
        const own = if (f.objl == 163) try symins.buildSyminsPortrayal(a, f) else null;
        const ready = if (streams.prepared) |all| (if (fi < all.len) all[fi] else null) else null;
        const drawing = own orelse if (ready) |parsed| parsed.base else try instructions.parse(a, base);
        try addUses(a, &uses, cell, streams.geo, fi, drawing, if (two and own == null) SYMBOLIZED else SYMBOLIZED | PLAIN);
        if (two and own == null) try addUses(a, &uses, cell, streams.geo, fi, try instructions.parse(a, plain.?), PLAIN);
    }

    var segments = std.ArrayList(Segment).empty;
    for (uses.items, 0..) |u, i| for (u.parts) |part| {
        if (part.len < 2) continue;
        for (part[0 .. part.len - 1], part[1..]) |p, q| try segments.append(a, .of(p, q, @intCast(i)));
    };
    sortSegments(a, segments.items);

    // The safety contour is no line of the portrayal: the tile has it for each value.
    var contours: std.AutoHashMapUnmanaged([4]i32, Safety) = .empty;
    if (cell.safety_edges.size > 0) for (cell.features, 0..) |f, fi| {
        if (f.prim != 3 or fi >= streams.base.len or streams.base[fi] == null) continue;
        for (if (cell.safety_runs) |all| all[fi] else try s57.safety.runs(a, cell.*, fi)) |run| {
            if (run.points.len < 2) continue;
            for (run.points[0 .. run.points.len - 1], run.points[1..]) |p, q| try contours.put(a, Segment.of(p, q, 0).ends, .of(run));
        }
    };

    var hidden: Hidden = .empty;
    var losers: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    var at: usize = 0;
    while (at < segments.items.len) {
        const start = at;
        while (at < segments.items.len and std.mem.eql(i32, &segments.items[at].ends, &segments.items[start].ends)) at += 1;
        const group = segments.items[start..at];
        const safety = contours.get(group[0].ends);
        if (group.len < 2 and safety == null) continue;
        for (group) |low| {
            const l = uses.items[low.use];
            // One viewing group must hide the line in each of its passes. With two
            // groups, the mariner could turn off one, and that pass had no line.
            // Of two, the one that is off less often hides it: with Other off, a line of
            // Standard must hide the one below as if the line of Other was not there.
            var top: ?Use = null;
            for (group) |high| {
                const w = uses.items[high.use];
                if (!w.over(l)) continue;
                const over_l = w.off(l);
                if (top) |now| {
                    const a_off, const b_off = .{ over_l.often(), now.off(l).often() };
                    if (a_off > b_off or (a_off == b_off and now.priority >= w.priority)) continue;
                }
                var passes: u2 = 0;
                for (group) |other| {
                    const o = uses.items[other.use];
                    if (o.over(l) and std.meta.eql(o.off(l), over_l)) passes |= o.passes;
                }
                if (passes & l.passes == l.passes) top = w;
            }
            var by: Over = if (top) |w| w.off(l) else .{ .vg = 0 };
            if (l.priority < scene.SAFETY_CONTOUR_PRIORITY) by.safety = safety;
            if (by.vg == 0 and by.safety == null) continue;
            try hidden.put(a, low, by);
            try losers.put(a, low.use, {});
        }
    }

    var cuts: Cuts = .empty;
    for (losers.keys()) |i| {
        const u = uses.items[i];
        var groups: std.AutoArrayHashMapUnmanaged(Over, void) = .empty;
        for (u.parts) |part| {
            if (part.len < 2) continue;
            for (part[0 .. part.len - 1], part[1..]) |p, q| if (hidden.get(.of(p, q, i))) |by| try groups.put(a, by, {});
        }
        const below = try out.alloc(Cut.Under, groups.count());
        for (groups.keys(), below) |by, *to| to.* = .{ .over = by, .parts = try runs(out, u.parts, i, &hidden, by, streams.ranks) };
        try cuts.put(out, u.key, .{ .kept = try runs(out, u.parts, i, &hidden, null, streams.ranks), .under = below });
    }
    return cuts;
}

fn addUses(a: Allocator, uses: *std.ArrayList(Use), cell: *const s57.Cell, geo: ?[]const ?[][]s57.LonLat, fi: usize, p: instructions.Portrayal, passes: u2) !void {
    if (p.lines.len == 0) return;
    const f = cell.features[fi];
    const scamin = if (p.no_scale_minimum) null else scene.featureScamin(f);
    var whole: ?[]const []s57.LonLat = null;
    for (p.lines, 0..) |ln, i| {
        const parts = if (ln.edges.len > 0)
            try cell.drawableLineParts(a, try onEdges(a, f, ln.edges))
        else
            whole orelse blk: {
                const kept: ?[][]s57.LonLat = if (geo) |g| (if (fi < g.len) g[fi] else null) else null;
                whole = if (cell.needsDrawableBoundary(f)) try cell.drawableLineParts(a, f) else kept orelse try cell.geometryParts(a, f);
                break :blk whole.?;
            };
        // A correction line marks the line below it, and the two draw (S-52
        // PresLib 13.2.18). The meta classes and the dates have selections of
        // their own.
        const correction = std.mem.startsWith(u8, ln.style, "CHCR");
        const meta = std.mem.startsWith(u8, scene.pickClass(cell.*, f, fi), "M_");
        const dated = p.date_start.len > 0 or p.date_end.len > 0;
        const vg = if (ln.paint) |x| (if (x.vg != 0) x.vg else p.vg) else p.vg;
        try uses.append(a, .{
            .key = .{ .feature = @intCast(fi), .line = @intCast(i), .plain = passes == PLAIN },
            .passes = passes,
            .priority = if (ln.paint) |x| x.priority else p.display_priority,
            .plane = if (ln.paint) |x| x.plane else p.plane,
            .category = if (ln.paint) |x| x.cat orelse p.cat else p.cat,
            .vg = vg,
            .scamin = scamin,
            .hides = !(correction or meta or dated or ln.unsuppressed or vg == 0),
            .parts = if (ln.unsuppressed) &.{} else parts,
        });
    }
}

/// The feature with only its references to `edges`.
fn onEdges(a: Allocator, f: s57.Feature, edges: []const u32) !s57.Feature {
    var on: std.AutoHashMapUnmanaged(u32, void) = .empty;
    for (edges) |rcid| try on.put(a, rcid, {});
    var refs = std.ArrayList(s57.SpatialRef).empty;
    for (f.refs) |ref| if (ref.name.rcnm == s57.RCNM_VE and on.contains(ref.name.rcid)) try refs.append(a, ref);
    var part_of = f;
    part_of.refs = refs.items;
    return part_of;
}

/// Copies the runs of `parts` whose segments have the value `want` in `hidden`:
/// null for the segments that no line hides.
fn runs(out: Allocator, parts: []const []s57.LonLat, use: u32, hidden: *const Hidden, want: ?Over, ranks: ?*const scene.PointRanks) !s57.DrawnBoundary {
    var kept = std.ArrayList([]s57.LonLat).empty;
    var world = std.ArrayList(scene.WPart).empty;
    for (parts) |part| {
        if (part.len < 2) continue;
        var from: usize = 0;
        for (1..part.len + 1) |i| {
            if (i < part.len and std.meta.eql(hidden.get(.of(part[i - 1], part[i], use)), want)) continue;
            if (i - from >= 2) {
                const run = try out.dupe(s57.LonLat, part[from..i]);
                try kept.append(out, run);
                try world.append(out, try scene.makeWorldPart(out, run, ranks));
            }
            from = i;
        }
    }
    return .{ .parts = kept.items, .world = world.items };
}

/// A cell with an area and a line on its north side, and the area with the
/// ring in one edge record.
const test_chart =
    \\{"description":1,"name":"TS5EDGE1","scale":12000,"features":[
    \\{"id":"anch","class":"ACHARE","prim":"area","geometry":[[[0,0],[0.01,0],[0.01,0.01],[0,0.01],[0,0]]],"attrs":{}},
    \\{"id":"coast","class":"COALNE","prim":"line","geometry":[[0,0.01],[0.01,0.01]],"attrs":{SCAMIN}}],"relations":[]}
;

fn testCuts(a: Allocator, coast_scamin: []const u8, anch: []const u8, anch_plain: ?[]const u8, coast: []const u8) !Cuts {
    return testCutsWith(a, coast_scamin, anch, anch_plain, coast, null);
}

/// With `safety`, the north side of the area is the safety contour of that run.
fn testCutsWith(a: Allocator, coast_scamin: []const u8, anch: []const u8, anch_plain: ?[]const u8, coast: []const u8, safety: ?s57.safety.Run) !Cuts {
    const json = try std.mem.replaceOwned(u8, a, test_chart, "SCAMIN", coast_scamin);
    const desc = try s57.describe.Description.parse(a, json, null);
    const bytes = try desc.write(a, null);
    const cell = try a.create(s57.Cell);
    cell.* = try s57.parseCell(a, bytes);
    var area: usize = 0;
    var line: usize = 0;
    for (cell.features, 0..) |f, i| if (f.prim == 3) {
        area = i;
    } else {
        line = i;
    };
    const base = try a.alloc(?[]const u8, cell.features.len);
    const plain = try a.alloc(?[]const u8, cell.features.len);
    base[area] = anch;
    base[line] = coast;
    @memset(plain, null);
    plain[area] = anch_plain;
    if (safety) |run| {
        const all = try a.alloc([]const s57.safety.Run, cell.features.len);
        @memset(all, &.{});
        var north = run;
        north.points = (try cell.geometryParts(a, cell.features[line]))[0];
        all[area] = try a.dupe(s57.safety.Run, &.{north});
        cell.safety_runs = all;
        try cell.safety_edges.put(a, 1, .{ .lo = run.lo, .hi = run.hi, .valdco = run.valdco, .owner = area });
    }
    // The assertions on the result run after the work arena has gone.
    return buildWithScratch(a, std.testing.allocator, cell, .{ .base = base, .plain = plain });
}

const under = "ViewingGroup:26220;DrawingPriority:9;DisplayPlane:UnderRadar;LineInstruction:ACHARE51";
const under_plain = "ViewingGroup:26220;DrawingPriority:9;DisplayPlane:UnderRadar;LineStyle:_simple_,5.4,0.64,CHMGF;LineInstruction:_simple_";
const over = "ViewingGroup:12410;DrawingPriority:21;DisplayPlane:UnderRadar;LineStyle:_simple_,,0.64,CSTLN;LineInstruction:_simple_";

test "shared edge: the line of the higher priority hides the other one in each boundary pass" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const cuts = try testCuts(arena.allocator(), "", under, under_plain, over);
    try std.testing.expectEqual(2, cuts.count());
    var it = cuts.iterator();
    while (it.next()) |e| {
        // Three sides of the ring stay, and none has the two ends of the coast.
        var n: usize = 0;
        try std.testing.expectEqual(1, e.value_ptr.under.len);
        try std.testing.expectEqual(12410, e.value_ptr.under[0].over.vg);
        for (e.value_ptr.kept.parts, e.value_ptr.kept.world) |part, world| {
            try std.testing.expectEqual(part.len, world.pts.len);
            for (part[0 .. part.len - 1], part[1..]) |p, q| {
                n += 1;
                try std.testing.expect(!(p.lat() > 0.005 and q.lat() > 0.005));
            }
        }
        try std.testing.expectEqual(3, n);
    }
}

test "shared edge: the safety contour hides a line of a lower priority on its edge only" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const run = s57.safety.Run{ .lo = 5, .hi = 10, .valdco = 10, .low_accuracy = false, .points = &.{} };
    const area = "ViewingGroup:13030;DrawingPriority:3;ColorFill:DEPDW";
    const contour = "ViewingGroup:33020;DrawingPriority:15;LineStyle:_simple_,,0.32,DEPCN;LineInstruction:_simple_";
    const above = "ViewingGroup:33020;DrawingPriority:24;LineStyle:_simple_,,0.32,DEPCN;LineInstruction:_simple_";
    try std.testing.expectEqual(0, (try testCuts(a, "", area, null, contour)).count());
    try std.testing.expectEqual(0, (try testCutsWith(a, "", area, null, above, run)).count());
    var it = (try testCutsWith(a, "", area, null, contour, run)).valueIterator();
    const cut = it.next().?;
    try std.testing.expectEqual(0, cut.kept.parts.len);
    try std.testing.expectEqual(1, cut.under.len);
    // No line of an object hides it, and the settings of the mariner decide.
    try std.testing.expectEqual(0, cut.under[0].over.vg);
    const edge = cut.under[0].over.safety.?.edge();
    try std.testing.expect(edge.shows(8) and edge.shows(10) and !edge.shows(5) and !edge.shows(12));
    // Three sides of a limit on the same area are not on the safety contour.
    it = (try testCutsWith(a, "", under, null, contour, run)).valueIterator();
    var sides: usize = 0;
    while (it.next()) |c| for (c.kept.parts) |part| {
        sides += part.len - 1;
    };
    try std.testing.expectEqual(3, sides);
}

test "shared edge: a part below a line that the mariner can turn off comes back with it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lane = "ViewingGroup:25010;DrawingPriority:21;LineStyle:_simple_,,0.64,TRFCD;LineInstruction:_simple_";
    var it = (try testCuts(a, "", under, under_plain, lane)).valueIterator();
    var n: usize = 0;
    while (it.next()) |cut| : (n += 1) {
        try std.testing.expectEqual(1, cut.under.len);
        try std.testing.expectEqual(25010, cut.under[0].over.vg);
        const parts = cut.under[0].parts.parts;
        try std.testing.expectEqual(1, parts.len);
        try std.testing.expectEqual(2, parts[0].len);
        for (parts[0]) |p| try std.testing.expect(p.lat() > 0.005);
    }
    try std.testing.expectEqual(2, n);
    // In the group of the line itself the two go off together: the renderers hide the
    // part while the group is on, and the whole line while it is off.
    const own = "ViewingGroup:26220;DrawingPriority:21;LineStyle:_simple_,,0.64,CHMGD;LineInstruction:_simple_";
    it = (try testCuts(a, "", under, under_plain, own)).valueIterator();
    while (it.next()) |cut| try std.testing.expectEqual(26220, cut.under[0].over.vg);
}

test "shared edge: one group must hide a line in both passes of the boundaries" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const line = "ViewingGroup:26220;DrawingPriority:9;LineStyle:_simple_,,0.64,CHMGD;LineInstruction:_simple_";
    const lane = "ViewingGroup:25010;DrawingPriority:21;LineInstruction:ACHARE51";
    const base = "ViewingGroup:12410;DrawingPriority:21;LineInstruction:ACHARE51";
    const plain = "ViewingGroup:26010;DrawingPriority:15;LineStyle:_simple_,,0.64,CHMGF;LineInstruction:_simple_";
    const same = "ViewingGroup:25010;DrawingPriority:15;LineStyle:_simple_,,0.64,CHMGF;LineInstruction:_simple_";
    // With 25010 off, the line below the symbolized limit has nothing above it.
    try std.testing.expectEqual(0, (try testCuts(a, "", lane, plain, line)).count());
    try std.testing.expectEqual(0, (try testCuts(a, "", base, plain, line)).count());
    var it = (try testCuts(a, "", lane, same, line)).valueIterator();
    const cut = it.next().?;
    try std.testing.expectEqual(0, cut.kept.parts.len);
    try std.testing.expectEqual(25010, cut.under[0].over.vg);
}

test "shared edge: a line below one of another display category comes back with that category" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const danger = "ViewingGroup:24020;DrawingPriority:9;LineStyle:_simple_,,0.64,CHBLK;LineInstruction:_simple_";
    const lane = "ViewingGroup:25010;DrawingPriority:21;LineStyle:_simple_,,0.64,TRFCD;LineInstruction:_simple_";
    const other = "ViewingGroup:32410;DrawingPriority:21;LineStyle:_simple_,,0.64,CSTLN;LineInstruction:_simple_";
    const low_other = "ViewingGroup:32410;DrawingPriority:3;LineStyle:_simple_,,0.32,CHGRD;LineInstruction:_simple_";
    const Row = struct { low: []const u8, high: []const u8, category: ?i64 };
    for ([_]Row{
        // The danger in unsafe water has a switch of its own, beside the Standard display.
        .{ .low = danger, .high = lane, .category = 1 },
        .{ .low = danger, .high = over, .category = null },
        .{ .low = under_plain, .high = other, .category = 2 },
        .{ .low = under_plain, .high = lane, .category = null },
        .{ .low = low_other, .high = lane, .category = 1 },
        .{ .low = low_other, .high = other, .category = null },
    }) |c| {
        const cuts = try testCuts(a, "", c.low, null, c.high);
        try std.testing.expectEqual(1, cuts.count());
        var it = cuts.valueIterator();
        try std.testing.expectEqual(c.category, it.next().?.under[0].over.category);
    }
}

test "shared edge: a line that can be off hides nothing" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { scamin: []const u8 = "", coast: []const u8 }{
        // Equal priority, or the lower one.
        .{ .coast = "ViewingGroup:12410;DrawingPriority:9;LineStyle:_simple_,,0.64,CSTLN;LineInstruction:_simple_" },
        // A date.
        .{ .coast = "Date:20260101,20260201;" ++ over },
        // A SCAMIN, where the other line has none.
        .{ .scamin = "\"SCAMIN\":\"20000\"", .coast = over },
        // A line that marks the one below it.
        .{ .coast = "ViewingGroup:12410;DrawingPriority:21;LineInstruction:CHCRID01" },
    };
    for (cases) |c| try std.testing.expectEqual(0, (try testCuts(a, c.scamin, under, under_plain, c.coast)).count());
    // Over and under the radar, each one hides the other. Only the picture of a radar would
    // cover the line that is under it, so there the one below shows too.
    const above = "ViewingGroup:12410;DrawingPriority:21;DisplayPlane:OverRadar;LineStyle:_simple_,,0.64,CSTLN;LineInstruction:_simple_";
    const radar = "ViewingGroup:26220;DrawingPriority:9;DisplayPlane:OverRadar;LineStyle:_simple_,,0.64,CHMGD;LineInstruction:_simple_";
    for ([_][3]?[]const u8{ .{ under, under_plain, above }, .{ radar, null, over } }, [_]bool{ false, true }) |c, with_radar| {
        const cuts = try testCuts(a, "", c[0].?, c[1], c[2].?);
        try std.testing.expectEqual(@as(usize, if (c[1] == null) 1 else 2), cuts.count());
        var it = cuts.valueIterator();
        while (it.next()) |cut| try std.testing.expectEqual(with_radar, cut.under[0].over.radar);
    }
    // An unsuppressed line stays under a higher one.
    const kept = "ViewingGroup:26220;DrawingPriority:9;LineStyle:_simple_,,0.64,CHRVID02;LineInstructionUnsuppressed:_simple_";
    try std.testing.expectEqual(0, (try testCuts(a, "", kept, null, over)).count());
}

test "signed longitude buckets keep the original total order on ties and extremes" {
    const t = std.testing;
    var random = std.Random.DefaultPrng.init(22);
    const rng = random.random();
    for ([_]usize{ 0, 1, 2, 33, 1023, 1024, 1025, 4096, 16385 }) |n| {
        const rows = try t.allocator.alloc(Segment, n);
        defer t.allocator.free(rows);
        const ref = try t.allocator.alloc(Segment, n);
        defer t.allocator.free(ref);
        for (0..10) |kind| {
            for (rows, 0..) |*r, i| {
                const x: i32 = switch (kind) {
                    0 => rng.int(i32),
                    1 => 0,
                    2 => if (i % 2 == 0) std.math.minInt(i32) else std.math.maxInt(i32),
                    3 => @as(i32, rng.int(i8)) * 65536,
                    4 => @as(i32, rng.int(u8)) - 128,
                    5 => @as(i32, rng.int(u16)) * 64 - 1234567890,
                    6 => if (i == n - 1) 1 else -1,
                    7 => @intCast(n - i),
                    8 => @intCast(i),
                    else => @as(i32, rng.int(u8)) * 256,
                };
                r.* = .{ .ends = .{ x, rng.int(i32), rng.int(i32), rng.int(i32) }, .use = @intCast(i) };
                if (i >= 3 and i % 3 == 0) r.ends = rows[i - 3].ends;
                if (i >= 5 and i % 5 == 0) r.* = rows[i - 5];
            }
            @memcpy(ref, rows);
            std.mem.sortUnstable(Segment, ref, {}, Segment.less);
            sortSegments(t.allocator, rows);
            try t.expectEqualSlices(Segment, ref, rows);
        }
    }
}
