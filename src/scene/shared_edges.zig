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
//! only when it shows each time that the other one shows, and on top of it: at the
//! same display plane or over the radar, in the same or a lower display category, to the same or a smaller
//! scale, with no dates, and with the same style of the boundaries. The mariner
//! can still turn off each viewing group. So a hidden part stays in the tile with
//! the group of the higher line. It shows while that group is off, and a pick finds
//! it each time: the picture hides the line, and not the fact.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const s57 = @import("s57");
const s101 = @import("s101");
const scene = @import("scene.zig");
const instructions = s101.instructions;
const symins = @import("symins.zig");
const mariner = @import("style").mariner;

const Allocator = std.mem.Allocator;

/// One line of one feature in one pass: the index in `Portrayal.lines`, and
/// true for the pass with plain boundaries.
pub const Key = struct { feature: u32, line: u32, plain: bool = false };

/// A line with a hidden segment. `kept` are the parts that no line hides. Each entry
/// of `under` has the parts below a line of viewing group `vg`: they show only while
/// the mariner has that group off.
pub const Cut = struct {
    kept: s57.DrawnBoundary,
    under: []const Under = &.{},

    pub const Under = struct { vg: i64, parts: s57.DrawnBoundary };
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
        if (w.priority <= l.priority or w.plane < l.plane or w.category > l.category) return false;
        // Such a danger shows with the Standard display off too (resolve.liveCategory).
        if (w.category != 0) for (mariner.VG_SHALLOW_DANGERS) |vg| if (l.vg == vg) return false;
        const most = w.scamin orelse return true;
        return if (l.scamin) |s| most >= s else false;
    }
};

/// Each hidden segment of a line, with the viewing group of the line above it.
const Hidden = std.AutoHashMapUnmanaged(Segment, i64);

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

/// Finds the hidden segments of `cell`. The result is in `out`, and the work
/// memory is free at the return.
pub fn build(out: Allocator, cell: *const s57.Cell, streams: Streams) !Cuts {
    var arena = std.heap.ArenaAllocator.init(out);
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
        try addUses(a, &uses, cell, streams.geo, fi, own orelse try instructions.parse(a, base), if (two and own == null) SYMBOLIZED else SYMBOLIZED | PLAIN);
        if (two and own == null) try addUses(a, &uses, cell, streams.geo, fi, try instructions.parse(a, plain.?), PLAIN);
    }

    var segments = std.ArrayList(Segment).empty;
    for (uses.items, 0..) |u, i| for (u.parts) |part| {
        if (part.len < 2) continue;
        for (part[0 .. part.len - 1], part[1..]) |p, q| try segments.append(a, .of(p, q, @intCast(i)));
    };
    std.mem.sortUnstable(Segment, segments.items, {}, Segment.less);

    var hidden: Hidden = .empty;
    var losers: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    var at: usize = 0;
    while (at < segments.items.len) {
        const start = at;
        while (at < segments.items.len and std.mem.eql(i32, &segments.items[at].ends, &segments.items[start].ends)) at += 1;
        const group = segments.items[start..at];
        if (group.len < 2) continue;
        for (group) |low| {
            const l = uses.items[low.use];
            // One viewing group must hide the line in each of its passes. With two
            // groups, the mariner could turn off one, and that pass had no line.
            var top: ?Use = null;
            for (group) |high| {
                const w = uses.items[high.use];
                if (!w.over(l) or (top != null and top.?.priority >= w.priority)) continue;
                var passes: u2 = 0;
                for (group) |other| {
                    const o = uses.items[other.use];
                    if (o.vg == w.vg and o.over(l)) passes |= o.passes;
                }
                if (passes & l.passes == l.passes) top = w;
            }
            try hidden.put(a, low, (top orelse continue).vg);
            try losers.put(a, low.use, {});
        }
    }

    var cuts: Cuts = .empty;
    for (losers.keys()) |i| {
        const u = uses.items[i];
        var groups: std.AutoArrayHashMapUnmanaged(i64, void) = .empty;
        for (u.parts) |part| {
            if (part.len < 2) continue;
            for (part[0 .. part.len - 1], part[1..]) |p, q| if (hidden.get(.of(p, q, i))) |vg| try groups.put(a, vg, {});
        }
        const below = try out.alloc(Cut.Under, groups.count());
        for (groups.keys(), below) |vg, *to| to.* = .{ .vg = vg, .parts = try runs(out, u.parts, i, &hidden, vg, streams.ranks) };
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
fn runs(out: Allocator, parts: []const []s57.LonLat, use: u32, hidden: *const Hidden, want: ?i64, ranks: ?*const scene.PointRanks) !s57.DrawnBoundary {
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
    return build(a, cell, .{ .base = base, .plain = plain });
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
        try std.testing.expectEqual(12410, e.value_ptr.under[0].vg);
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

test "shared edge: a part below a line that the mariner can turn off comes back with it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lane = "ViewingGroup:25010;DrawingPriority:21;LineStyle:_simple_,,0.64,TRFCD;LineInstruction:_simple_";
    var it = (try testCuts(a, "", under, under_plain, lane)).valueIterator();
    var n: usize = 0;
    while (it.next()) |cut| : (n += 1) {
        try std.testing.expectEqual(1, cut.under.len);
        try std.testing.expectEqual(25010, cut.under[0].vg);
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
    while (it.next()) |cut| try std.testing.expectEqual(26220, cut.under[0].vg);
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
    try std.testing.expectEqual(25010, cut.under[0].vg);
}

test "shared edge: a danger in unsafe water keeps its line below one that is not in Display Base" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const danger = "ViewingGroup:24020;DrawingPriority:9;LineStyle:_simple_,,0.64,CHBLK;LineInstruction:_simple_";
    const lane = "ViewingGroup:25010;DrawingPriority:21;LineStyle:_simple_,,0.64,TRFCD;LineInstruction:_simple_";
    try std.testing.expectEqual(0, (try testCuts(a, "", danger, null, lane)).count());
    try std.testing.expectEqual(1, (try testCuts(a, "", danger, null, over)).count());
}

test "shared edge: a line that can be off hides nothing" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { scamin: []const u8 = "", coast: []const u8 }{
        // Equal priority, or the lower one.
        .{ .coast = "ViewingGroup:12410;DrawingPriority:9;LineStyle:_simple_,,0.64,CSTLN;LineInstruction:_simple_" },
        // The display category Other over Standard.
        .{ .coast = "ViewingGroup:32410;DrawingPriority:21;LineStyle:_simple_,,0.64,CSTLN;LineInstruction:_simple_" },
        // A date.
        .{ .coast = "Date:20260101,20260201;" ++ over },
        // A SCAMIN, where the other line has none.
        .{ .scamin = "\"SCAMIN\":\"20000\"", .coast = over },
        // A line that marks the one below it.
        .{ .coast = "ViewingGroup:12410;DrawingPriority:21;LineInstruction:CHCRID01" },
    };
    for (cases) |c| try std.testing.expectEqual(0, (try testCuts(a, c.scamin, under, under_plain, c.coast)).count());
    // A line over the radar hides one under it, and not the other way round: the picture
    // of the radar would cover the only line.
    const above = "ViewingGroup:12410;DrawingPriority:21;DisplayPlane:OverRadar;LineStyle:_simple_,,0.64,CSTLN;LineInstruction:_simple_";
    const radar = "ViewingGroup:26220;DrawingPriority:9;DisplayPlane:OverRadar;LineStyle:_simple_,,0.64,CHMGD;LineInstruction:_simple_";
    try std.testing.expectEqual(2, (try testCuts(a, "", under, under_plain, above)).count());
    try std.testing.expectEqual(0, (try testCuts(a, "", radar, null, over)).count());
    // An unsuppressed line stays under a higher one.
    const kept = "ViewingGroup:26220;DrawingPriority:9;LineStyle:_simple_,,0.64,CHRVID02;LineInstructionUnsuppressed:_simple_";
    try std.testing.expectEqual(0, (try testCuts(a, "", kept, null, over)).count());
}
