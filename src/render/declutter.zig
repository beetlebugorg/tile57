//! Label declutter — the ONE collision authority.
//!
//! Every surface (pixel, ascii, vector) resolves a crowded chart through this
//! module, and the tile style's collision keys are generated from the same
//! ladder, so a chart declutters the same way whichever backend draws it.
//!
//! The S-52 model this encodes:
//!
//!   * ONLY TEXT COMPETES — at chart scale. A sounding is a SYMBOL — the
//!     Presentation Library draws soundings as symbol glyphs precisely so they
//!     stay legible and correctly located — and every symbol must be drawn:
//!     S-52 defines suppression only for coincident LINES and area boundaries,
//!     never for symbols. So a symbol (sounding included) neither drops a
//!     label nor is dropped by one; text is drawn last, on top of it. That
//!     rule is scoped to content displayed WITHIN its usage band's window,
//!     which is the only display S-52 governs. Below the window — a
//!     harbour-band symbol overscaled to an overview zoom, ground S-52 would
//!     never put it on — unmanaged overplot buries the chart, so FILL-DOWN
//!     symbols enter a pool of their own (addSymbol): they compete only with
//!     each other, never with or against text, display base never enters at
//!     all, and an uncontested symbol always draws.
//!
//!   * RANK. S-52 draws all text last, at one priority, and gives no order for
//!     two texts that want one place. So the order is our own choice (`Rank`):
//!     the important text (10-19) first, such as the height of a bridge; then
//!     the text of a light; then the bearing of a line; then all other text.
//!     The bearing is in an important group too. But its line still shows, and
//!     a light at night is known by its rhythm alone.
//!
//!     The draw priority of the object is no part of the order: S-52 makes the
//!     priority of a text "independent of the object it applies to".
//!
//!   * TIES. Two labels of one rank are peers. As S-52 does for signs, "the
//!     given sequence in the data structure of the SENC" settles them: the
//!     earlier-emitted label wins, the engine's emission order being that
//!     sequence.
//!
//! The pool also settles REPETITION, which collision alone cannot. A chart can
//! have one island, one sea area, or one depth contour as several features, and
//! each of them carries the same text. Their labels stand apart, so a collision
//! test keeps them all: "Rhode Island" six times, the 9 m contour forty-eight
//! times. So a NAME or the value of a CONTOUR also loses if the SAME text is
//! already placed within `repeat_px` of it. A long contour still carries its
//! value again further along, which is what a chart wants.
//!
//! Each other text says something about its own object: the clearance of a cable,
//! the rhythm of a light, the number of a berth, the nature of the seabed. Two
//! objects can say the same, and each of them keeps its text. S-52 lets a text go
//! for want of space, and has no rule that lets it go because of another object.
//!
//! THE LINES OF ONE LABEL do not compete. A rule sets the texts of a feature
//! below each other at one anchor, one line height apart: the two heights and
//! the width of a bridge. A line box is higher than that, so the first line
//! would drop each line below it, and a bridge would show its height and not
//! its width. Two texts of one class at one anchor and in one column whose offsets are a line
//! apart are lines of one label (Line), and one never drops the other.
//!
//! What the pool deliberately does NOT do is let placement fall out of the
//! order the engine happened to walk the cell. Every candidate is RANKED
//! before any of them claims space. That is the whole point: a light
//! description must not vanish because some other feature — a sounding, a
//! buoy name — was encoded ahead of it, and toggling an unrelated display
//! setting must never change which labels survive.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// An axis-aligned label box, in whatever pixel space the surface draws in
/// (canvas px for the raster, screen px for the GPU stream, character cells
/// for the text grid). The pool never converts between spaces — it only ever
/// compares boxes with boxes from the same surface.
pub const Box = struct {
    x0: f64,
    y0: f64,
    x1: f64,
    y1: f64,

    pub fn overlaps(self: Box, o: Box) bool {
        return self.x0 <= o.x1 and self.x1 >= o.x0 and self.y0 <= o.y1 and self.y1 >= o.y0;
    }
};

/// The default repeat spacing for a pixel surface, in reference px: below this,
/// a second copy of the same name tells the mariner nothing. A long contour still
/// states its value again beyond it. It is one and a half tiles of 256 px.
pub const REPEAT_PX: f64 = 384.0;

/// Which text claims its place first. The style has one text layer for each of
/// these (textLayers in src/style/maplibre.zig), so a browser does the same.
pub const Rank = enum(u8) { important, light, bearing, other };

const BEARING_CLASSES = @import("style").BEARING_CLASSES;

/// Group 0 (a label the portrayal gave no group) is other text.
pub fn rank(group: i64, class: []const u8) Rank {
    if (group == 23) return .light;
    if (group < 10 or group > 19) return .other;
    for (BEARING_CLASSES) |c| if (std.mem.eql(u8, c, class)) return .bearing;
    return .important;
}

/// Whether a text of this group loses to the same text near it: the names (26
/// and 32), and the texts with no group, which are the values of the contours.
fn isRepeat(group: i64) bool {
    return group == 0 or group == 26 or group == 32;
}

/// Where a rule puts a text: the anchor in the units of the box, and how far
/// the text is below it in mm (S-101 LocalOffset). `column` is the value of
/// `column()`: only the texts of one column are lines of one label.
pub const Line = struct { x: f64, y: f64, dy_mm: f64, column: u64 };

/// The column of a text at its anchor: the offset to the side and the two
/// alignments. The name of a light and its description have one anchor, and
/// they stand beside each other in two columns, so they compete.
pub fn column(halign: []const u8, valign: []const u8, ox_mm: f32) u64 {
    var h = std.hash.Wyhash.init(0);
    h.update(halign);
    h.update(",");
    h.update(valign);
    // -0 and 0 are one place.
    const ox = ox_mm + 0.0;
    h.update(std.mem.asBytes(&ox));
    return h.final();
}

/// The rules set lines 3.51 mm apart, the body of a text of 10 pt. The margin
/// is for an offset that went through the numbers of a tile.
const LINE_MM: f64 = 3.4;

/// One candidate label. `id` is the caller's handle (an op index, a buffered
/// item index — the pool just hands it back); `seq` is the emission sequence,
/// assigned by the pool on `add`.
const Candidate = struct {
    id: usize,
    tier: u8,
    seq: usize,
    box: Box,
    /// What the label SAYS, hashed (class + text): of two candidates with the same
    /// key near each other, the later one goes. Null: the text always stays.
    key: ?u64,
    /// The label that this text is a line of (class + anchor + column), and its offset.
    /// 0 = a text of its own.
    label: u64 = 0,
    dy_mm: f64 = 0,
};

/// The order of `Rank`, then the earlier-emitted label. A total
/// order — no two candidates ever compare equal (seq is unique), so the
/// outcome never depends on the sort's stability.
fn ranks(_: void, l: Candidate, r: Candidate) bool {
    if (l.tier != r.tier) return l.tier < r.tier;
    return l.seq < r.seq;
}

/// Whether two texts are two lines of one label.
fn sameLabel(l: Candidate, r: Candidate) bool {
    return l.label != 0 and l.label == r.label and @abs(l.dy_mm - r.dy_mm) > LINE_MM;
}

/// The labels that survived, by caller id.
pub const Kept = struct {
    ids: std.AutoHashMapUnmanaged(usize, void) = .empty,

    pub fn has(self: *const Kept, id: usize) bool {
        return self.ids.contains(id);
    }

    pub fn deinit(self: *Kept, a: Allocator) void {
        self.ids.deinit(a);
    }
};

/// The collision pool: collect every candidate label in a scene, then resolve
/// the whole set at once.
pub const Pool = struct {
    cands: std.ArrayListUnmanaged(Candidate) = .empty,

    pub fn deinit(self: *Pool, a: Allocator) void {
        self.cands.deinit(a);
    }

    /// `class` + `text` identify the label for the repeat rule (see the header).
    pub fn add(self: *Pool, a: Allocator, id: usize, group: i64, class: []const u8, text: []const u8, box: Box) !void {
        return self.addLine(a, id, group, class, text, box, null);
    }

    /// `add` for a text that can be one line of a label (see the header).
    pub fn addLine(self: *Pool, a: Allocator, id: usize, group: i64, class: []const u8, text: []const u8, box: Box, line: ?Line) !void {
        var h = std.hash.Wyhash.init(0);
        h.update(class);
        var label: u64 = 0;
        if (line) |l| {
            var at = h;
            at.update(std.mem.asBytes(&[2]f64{ l.x, l.y }));
            at.update(std.mem.asBytes(&l.column));
            label = at.final() | 1;
        }
        h.update(text);
        try self.cands.append(a, .{
            .id = id,
            .tier = @backingInt(rank(group, class)),
            .seq = self.cands.items.len,
            .box = box,
            .key = if (isRepeat(group)) h.final() else null,
            .label = label,
            .dy_mm = if (line) |l| l.dy_mm else 0,
        });
    }

    /// A fill-down symbol (see the header): competes only inside a symbol
    /// pool, ranked by S-52 display priority — higher claims space first —
    /// then emission order. It has no `key`, and the caller resolves with
    /// repeat 0, so only true overlap ever suppresses; an isolated symbol is
    /// uncontested by construction and always survives.
    pub fn addSymbol(self: *Pool, a: Allocator, id: usize, display_priority: i64, box: Box) !void {
        try self.cands.append(a, .{
            .id = id,
            // S-52 has the priorities 0 to 9, and S-101 goes up to 30 and more.
            .tier = @intCast(255 - std.math.clamp(display_priority, 0, 255)),
            .seq = self.cands.items.len,
            .box = box,
            .key = null,
        });
    }

    /// Rank the pool, then claim space from the top down. A label loses if it
    /// OVERLAPS one already placed, or if it REPEATS one already placed within
    /// `repeat_px` (0 = allow every repeat). Distances are in the surface's own
    /// units — canvas px, screen px, character cells. Returns the survivors.
    pub fn resolve(self: *Pool, a: Allocator, repeat_px: f64) !Kept {
        std.mem.sort(Candidate, self.cands.items, {}, ranks);

        var grid = Occupancy{};
        defer grid.deinit(a);
        // Where each distinct label text has already been placed.
        var placed = std.AutoHashMapUnmanaged(u64, std.ArrayListUnmanaged([2]f64)){};
        defer {
            var vit = placed.valueIterator();
            while (vit.next()) |v| v.deinit(a);
            placed.deinit(a);
        }
        var kept = Kept{};
        errdefer kept.deinit(a);

        for (self.cands.items) |c| {
            if (grid.hits(c)) continue;
            const cx = (c.box.x0 + c.box.x1) * 0.5;
            const cy = (c.box.y0 + c.box.y1) * 0.5;
            const key = if (repeat_px > 0) c.key else null;
            if (key) |k| if (placed.get(k)) |spots| {
                var repeats = spots.items.len > grid.left;
                grid.left -|= spots.items.len;
                for (spots.items) |s| {
                    const dx = s[0] - cx;
                    const dy = s[1] - cy;
                    if (dx * dx + dy * dy < repeat_px * repeat_px) {
                        repeats = true;
                        break;
                    }
                }
                if (repeats) continue;
            };
            try grid.claim(a, c);
            try kept.ids.put(a, c.id, {});
            if (key) |k| {
                const gop = try placed.getOrPut(a, k);
                if (!gop.found_existing) gop.value_ptr.* = .empty;
                try gop.value_ptr.append(a, .{ cx, cy });
            }
        }
        return kept;
    }
};

/// Claimed space: exact box overlap, bucketed on a uniform grid so a dense
/// scene stays linear-ish instead of testing every kept box every time. The
/// bucket size only affects speed — the overlap test itself is exact, so
/// every surface resolves identically whatever its scale.
const Occupancy = struct {
    const BUCKET: f64 = 64.0;

    /// bucket (col,row) packed into a key -> the labels that claimed it.
    cells: std.AutoHashMapUnmanaged(u64, std.MultiArrayList(Candidate)) = .empty,
    /// Each label that claimed space, and those of them that are not in the buckets.
    all: std.MultiArrayList(Candidate) = .empty,
    large: std.MultiArrayList(Candidate) = .empty,
    /// The places in buckets that are still free, for all labels together.
    places: usize = 200_000,
    /// The comparisons that are still allowed. Labels that pile up in one place, or
    /// many large ones, are compared each with each. A true picture needs a few million.
    left: usize = 1_000_000_000,

    /// The most buckets of one label: a text of 4096 px. A damaged size covers up to
    /// 10^12 of them.
    const MAX_BUCKETS: i64 = 64;

    fn buckets(s: [4]i32) i64 {
        return @max(0, @as(i64, s[2]) - s[0] + 1) * @max(0, @as(i64, s[3]) - s[1] + 1);
    }

    /// Whether one of `others` takes the space of `c`. With no comparison left there is
    /// no room for it either: the picture ends, and the important text came first.
    fn takes(self: *Occupancy, c: Candidate, others: *const std.MultiArrayList(Candidate)) bool {
        if (others.len > self.left) return true;
        self.left -= others.len;
        for (others.items(.box), 0..) |b, i| if (c.box.overlaps(b) and !sameLabel(c, others.get(i))) return true;
        return false;
    }

    fn key(cx: i32, cy: i32) u64 {
        return (@as(u64, @as(u32, @bitCast(cx))) << 32) | @as(u64, @as(u32, @bitCast(cy)));
    }

    /// The bucket range a box spans. Clamped: a wildly out-of-range box (a
    /// label projected far off-canvas) must not overflow the cast.
    fn span(b: Box) [4]i32 {
        const lim = 1 << 20;
        const c = struct {
            fn f(v: f64) i32 {
                return @intFromFloat(std.math.clamp(@floor(v / BUCKET), -lim, lim));
            }
        };
        return .{ c.f(b.x0), c.f(b.y0), c.f(b.x1), c.f(b.y1) };
    }

    fn hits(self: *Occupancy, c: Candidate) bool {
        const s = span(c.box);
        if (buckets(s) > MAX_BUCKETS) return self.takes(c, &self.all);
        if (self.takes(c, &self.large)) return true;
        var cy = s[1];
        while (cy <= s[3]) : (cy += 1) {
            var cx = s[0];
            while (cx <= s[2]) : (cx += 1) {
                const bucket = self.cells.getPtr(key(cx, cy)) orelse continue;
                if (self.takes(c, bucket)) return true;
            }
        }
        return false;
    }

    fn claim(self: *Occupancy, a: Allocator, c: Candidate) !void {
        const s = span(c.box);
        try self.all.append(a, c);
        const n = buckets(s);
        if (n > MAX_BUCKETS or n > self.places) return self.large.append(a, c);
        self.places -= @intCast(n);
        var cy = s[1];
        while (cy <= s[3]) : (cy += 1) {
            var cx = s[0];
            while (cx <= s[2]) : (cx += 1) {
                const gop = try self.cells.getOrPut(a, key(cx, cy));
                if (!gop.found_existing) gop.value_ptr.* = .empty;
                try gop.value_ptr.append(a, c);
            }
        }
    }

    fn deinit(self: *Occupancy, a: Allocator) void {
        var it = self.cells.valueIterator();
        while (it.next()) |v| v.deinit(a);
        self.cells.deinit(a);
        self.all.deinit(a);
        self.large.deinit(a);
    }
};

// ---- tests ------------------------------------------------------------------

const t = std.testing;

fn bx(x0: f64, y0: f64, x1: f64, y1: f64) Box {
    return .{ .x0 = x0, .y0 = y0, .x1 = x1, .y1 = y1 };
}

test "many labels of a damaged size end, and they use little memory" {
    // 63 by 63 buckets each, and no label touches another one.
    var p = Pool{};
    defer p.deinit(t.allocator);
    for (0..20_000) |i| {
        const x: f64 = @floatFromInt(i % 100 * 5000);
        const y: f64 = @floatFromInt(i / 100 * 5000);
        try p.add(t.allocator, i, 26, "CLS", "a", bx(x, y, x + 4000, y + 4000));
    }
    var budget = std.testing.FailingAllocator.init(t.allocator, .{});
    var kept = try p.resolve(budget.allocator(), 0);
    defer kept.deinit(budget.allocator());
    try t.expectEqual(@as(usize, 20_000), kept.ids.count());
    try t.expect(budget.allocated_bytes < 40 << 20);
}

test "labels past the last comparison have no room" {
    var grid = Occupancy{ .left = 3 };
    defer grid.deinit(t.allocator);
    for (0..4, [_]bool{ false, false, false, true }) |i, full| {
        const x: f64 = @floatFromInt(i);
        const c = Candidate{ .id = i, .tier = 0, .seq = i, .box = bx(x, 0, x + 0.5, 1), .key = null };
        try t.expectEqual(full, grid.hits(c));
        try grid.claim(t.allocator, c);
    }
}

test "important text claims space over other text, whatever the emission order" {
    var p = Pool{};
    defer p.deinit(t.allocator);
    // The OTHER-text label is emitted FIRST (the cell encoded it first) and the
    // important one second, on the same spot. Rank, not order, must decide.
    try p.add(t.allocator, 1, 26, "CLS", "t1", bx(0, 0, 40, 10)); // geographic name
    try p.add(t.allocator, 2, 11, "CLS", "t2", bx(5, 0, 45, 10)); // vertical clearance

    var kept = try p.resolve(t.allocator, 0);
    defer kept.deinit(t.allocator);
    try t.expect(kept.has(2));
    try t.expect(!kept.has(1));
}

test "the name of a light and its description compete, since they stand in two columns" {
    var p = Pool{};
    defer p.deinit(t.allocator);
    const right = column("left", "middle", 7.02);
    try p.addLine(t.allocator, 1, 11, "LIGHTS", "Fl(2) W 6s12m9M", bx(120, 40, 220, 54), .{ .x = 100, .y = 50, .dy_mm = 0, .column = right });
    try p.addLine(t.allocator, 2, 26, "LIGHTS", "Outer Light", bx(80, 44, 130, 58), .{ .x = 100, .y = 50, .dy_mm = 3.51, .column = column("center", "middle", 0) });
    try t.expectEqual(column("left", "top", 0.0), column("left", "top", -0.0));
    // A second line below the description stays.
    try p.addLine(t.allocator, 3, 11, "LIGHTS", "Q R 9m", bx(120, 53, 180, 67), .{ .x = 100, .y = 50, .dy_mm = 3.51, .column = right });
    var kept = try p.resolve(t.allocator, 0);
    defer kept.deinit(t.allocator);
    for ([_]bool{ true, false, true }, 1..) |want, id| try t.expectEqual(want, kept.has(id));
}

test "the lines of one label do not drop each other, and each other text still competes" {
    var p = Pool{};
    defer p.deinit(t.allocator);
    const at = Line{ .x = 100, .y = 50, .dy_mm = 0, .column = 1 };
    const below = Line{ .x = 100, .y = 50, .dy_mm = 3.51, .column = 1 };
    try p.addLine(t.allocator, 1, 11, "BRIDGE", "V.clr 7.3", bx(100, 40, 140, 54), at);
    try p.addLine(t.allocator, 2, 11, "BRIDGE", "H.clr 18.2", bx(100, 53, 140, 67), below);
    // The same line of a second bridge at the place, another class, and a text
    // with another anchor.
    try p.addLine(t.allocator, 3, 11, "BRIDGE", "V.clr 9.9", bx(100, 40, 140, 54), at);
    try p.addLine(t.allocator, 4, 11, "GATCON", "H.clr 5", bx(100, 53, 140, 67), below);
    try p.addLine(t.allocator, 5, 11, "BRIDGE", "H.clr 6", bx(101, 53, 141, 67), .{ .x = 101, .y = 50, .dy_mm = 3.51, .column = 1 });
    var kept = try p.resolve(t.allocator, 0);
    defer kept.deinit(t.allocator);
    for ([_]bool{ true, true, false, false, false }, 1..) |want, id| try t.expectEqual(want, kept.has(id));
}

test "peers within a tier fall to the SENC sequence — the first label wins" {
    var p = Pool{};
    defer p.deinit(t.allocator);
    // The name of a buoy and a geographic name are both other text: peers. The
    // engine's emission order settles it, and nothing else may.
    try p.add(t.allocator, 1, 26, "CLS", "t1", bx(0, 0, 40, 10));
    try p.add(t.allocator, 2, 21, "CLS", "t2", bx(5, 0, 45, 10));
    var kept = try p.resolve(t.allocator, 0);
    defer kept.deinit(t.allocator);
    try t.expect(kept.has(1));
    try t.expect(!kept.has(2));
}

test "a dropped label claims nothing: it never blocks a label it lost to" {
    var p = Pool{};
    defer p.deinit(t.allocator);
    try p.add(t.allocator, 1, 26, "CLS", "t1", bx(0, 0, 200, 10)); // wide Other-text banner
    try p.add(t.allocator, 2, 11, "CLS", "t2", bx(0, 0, 20, 10)); // important, both ends
    try p.add(t.allocator, 3, 11, "CLS", "t3", bx(180, 0, 200, 10));
    var kept = try p.resolve(t.allocator, 0);
    defer kept.deinit(t.allocator);
    try t.expect(kept.has(2));
    try t.expect(kept.has(3));
    try t.expect(!kept.has(1)); // the banner lost to BOTH; it claims nothing
}

test "non-overlapping labels all survive, and boxes are exact (bucket-independent)" {
    var p = Pool{};
    defer p.deinit(t.allocator);
    // Adjacent-but-disjoint boxes inside ONE bucket, and a pair straddling a
    // bucket seam: all must survive — the bucket grid is an index, not the test.
    try p.add(t.allocator, 1, 26, "CLS", "t1", bx(0, 0, 10, 10));
    try p.add(t.allocator, 2, 26, "CLS", "t2", bx(11, 0, 20, 10));
    try p.add(t.allocator, 3, 26, "CLS", "t3", bx(60, 0, 63, 10)); // left of the seam at 64
    try p.add(t.allocator, 4, 26, "CLS", "t4", bx(65, 0, 80, 10)); // right of it
    var kept = try p.resolve(t.allocator, 0);
    defer kept.deinit(t.allocator);
    try t.expectEqual(@as(usize, 4), kept.ids.count());
}

test "the rank of a text: important, light, bearing, other" {
    try t.expectEqual(Rank.important, rank(11, "BRIDGE")); // vertical clearance
    try t.expectEqual(Rank.light, rank(23, "LIGHTS"));
    for (BEARING_CLASSES) |c| try t.expectEqual(Rank.bearing, rank(11, c));
    try t.expectEqual(Rank.other, rank(26, "NAVLNE")); // its name
    try t.expectEqual(Rank.other, rank(21, "BOYLAT"));
    try t.expectEqual(Rank.other, rank(0, "DEPCNT"));
}

test "a light keeps its text beside a bearing and a name, and gives way to a clearance" {
    // The other text comes first in the chart each time.
    for ([_]struct { group: i64, class: []const u8, light: bool }{
        .{ .group = 11, .class = "NAVLNE", .light = true },
        .{ .group = 11, .class = "RECTRC", .light = true },
        .{ .group = 11, .class = "RCRTCL", .light = true },
        .{ .group = 11, .class = "DWRTCL", .light = true },
        .{ .group = 11, .class = "RADLNE", .light = true },
        .{ .group = 11, .class = "NavigationLine", .light = true },
        .{ .group = 11, .class = "RecommendedTrack", .light = true },
        .{ .group = 11, .class = "RecommendedRouteCentreline", .light = true },
        .{ .group = 11, .class = "DeepWaterRouteCentreline", .light = true },
        .{ .group = 11, .class = "RadarLine", .light = true },
        .{ .group = 26, .class = "LNDARE", .light = true },
        .{ .group = 11, .class = "BRIDGE", .light = false },
    }) |c| {
        var p = Pool{};
        defer p.deinit(t.allocator);
        try p.add(t.allocator, 1, c.group, c.class, "a text", bx(0, 0, 40, 10));
        try p.add(t.allocator, 2, 23, "LIGHTS", "Fl Y 2.5s4.5m4M", bx(5, 0, 45, 10));
        var kept = try p.resolve(t.allocator, 0);
        defer kept.deinit(t.allocator);
        try t.expectEqual(c.light, kept.has(2));
        try t.expectEqual(!c.light, kept.has(1));
    }
}

test "the same name near by is placed once, and a repeat further off survives" {
    var p = Pool{};
    defer p.deinit(t.allocator);
    // One island as three features: three copies of the same name, and none of
    // them overlap. Collision cannot see the problem, so the repeat rule must.
    try p.add(t.allocator, 1, 26, "LNDARE", "Rhode Island", bx(0, 0, 80, 12));
    try p.add(t.allocator, 2, 26, "LNDARE", "Rhode Island", bx(200, 0, 280, 12));
    try p.add(t.allocator, 3, 26, "LNDARE", "Rhode Island", bx(0, 200, 80, 212));
    // A DIFFERENT feature that happens to sit close by keeps its own label...
    try p.add(t.allocator, 4, 26, "SEAARE", "Mount Hope Bay", bx(200, 200, 280, 212));
    // ...and the same text far away is a second thing worth reading, not a repeat.
    try p.add(t.allocator, 5, 26, "LNDARE", "Rhode Island", bx(900, 900, 980, 912));

    var kept = try p.resolve(t.allocator, REPEAT_PX);
    defer kept.deinit(t.allocator);
    try t.expect(kept.has(1)); // the first copy wins the name
    try t.expect(!kept.has(2)); // the other two do not
    try t.expect(!kept.has(3));
    try t.expect(kept.has(4)); // a different label is untouched
    try t.expect(kept.has(5)); // beyond the spacing, a repeat is informative again
}

test "two objects near each other that say the same keep their texts" {
    var p = Pool{};
    defer p.deinit(t.allocator);
    const texts = [_]struct { i64, []const u8, []const u8 }{
        .{ 11, "CBLOHD", "sf clr 38.5" },
        .{ 23, "LIGHTS", "Fl R 4s" },
        .{ 25, "SBDARE", "rock" },
        .{ 29, "BERTHS", "Nr 4" },
    };
    for (texts, 0..) |x, i| {
        const y: f64 = @floatFromInt(i * 40);
        try p.add(t.allocator, i * 3, x[0], x[1], x[2], bx(0, y, 60, y + 12));
        try p.add(t.allocator, i * 3 + 1, x[0], x[1], x[2], bx(100, y, 160, y + 12));
        // A text with no space goes, whatever it says.
        try p.add(t.allocator, i * 3 + 2, x[0], x[1], x[2], bx(120, y, 180, y + 12));
    }
    var kept = try p.resolve(t.allocator, REPEAT_PX);
    defer kept.deinit(t.allocator);
    for (0..texts.len) |i| {
        try t.expect(kept.has(i * 3) and kept.has(i * 3 + 1));
        try t.expect(!kept.has(i * 3 + 2));
    }
}

test "repeat_px 0 keeps every repeat (the rule is opt-in)" {
    var p = Pool{};
    defer p.deinit(t.allocator);
    try p.add(t.allocator, 1, 26, "LNDARE", "Maryland", bx(0, 0, 80, 12));
    try p.add(t.allocator, 2, 26, "LNDARE", "Maryland", bx(100, 0, 180, 12));
    var kept = try p.resolve(t.allocator, 0);
    defer kept.deinit(t.allocator);
    try t.expectEqual(@as(usize, 2), kept.ids.count());
}

test "a label of a damaged size ends, and it still takes its space" {
    const huge = 1e30;
    // The large one ranks first: it takes the space of the small one below it.
    {
        var p = Pool{};
        defer p.deinit(t.allocator);
        try p.add(t.allocator, 1, 11, "CLS", "large", bx(-huge, -huge, huge, huge));
        try p.add(t.allocator, 2, 26, "CLS", "small", bx(0, 0, 40, 10));
        var kept = try p.resolve(t.allocator, 0);
        defer kept.deinit(t.allocator);
        try t.expect(kept.has(1) and !kept.has(2));
    }
    // The small one ranks first, and one beside the large one stays too.
    {
        var p = Pool{};
        defer p.deinit(t.allocator);
        try p.add(t.allocator, 1, 26, "CLS", "large", bx(100, 100, huge, huge));
        try p.add(t.allocator, 2, 11, "CLS", "small", bx(200, 200, 240, 210));
        try p.add(t.allocator, 3, 26, "CLS", "beside", bx(0, 0, 40, 10));
        try p.add(t.allocator, 4, 26, "CLS", "free", bx(300, 300, 340, 310));
        var kept = try p.resolve(t.allocator, 0);
        defer kept.deinit(t.allocator);
        try t.expect(!kept.has(1) and kept.has(2) and kept.has(3) and kept.has(4));
    }
}
