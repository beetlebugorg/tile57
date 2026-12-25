//! Which texts of a drawing have room, at which scales, and where.
//!
//! A reader shows a level of a drawing file over a range of zooms. The places
//! move together or apart, and the texts and the signs keep their size. So two
//! texts that are free of one another at the zoom of the level can meet between
//! two levels. This module finds the scales where they meet exactly, and gives
//! each text a scale limit: a text with no room shows only from the scale where
//! it has room. A reader needs nothing new for that.
//!
//! `render.declutter` chooses the texts of a view at one scale, and between
//! texts only. The texts that come here went through it.
//!
//! Each sign stays, as in S-52. Between texts, the lower `Rank` keeps its place.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// What keeps its place before what.
pub const Rank = enum(u8) {
    /// A clearance, the bearing of a leading line, a pilot station, and the
    /// depth of a dredged area.
    clearance,
    /// The description of a light.
    light,
    /// The number of a contour. S-52 keeps it. Here it may go.
    contour,
    /// The name of a light, a buoy, a beacon, or a wreck.
    aid,
    /// The name of a water area, and the kind of the seabed.
    water,
    /// A name on land.
    land,

    /// A text of one of these ranks stays where it covers a sounding.
    pub fn stays(r: Rank) bool {
        return r == .clearance or r == .light;
    }

    /// From the class of the object and the S-52 text group.
    pub fn of(class: []const u8, group: i64) Rank {
        if (among(class, &.{ "DEPCNT", "DepthContour" })) return .contour;
        if (isDanger(class)) return .aid;
        if (group >= 10 and group < 20) return .clearance;
        if (among(class, &.{ "DRGARE", "SWPARE", "PILBOP", "DredgedArea", "SweptArea", "PilotBoardingPlace" })) return .clearance;
        if (group == 23) return .light;
        if (group == 21 or isAid(class)) return .aid;
        if (group == 28 or among(class, &.{ "LNDRGN", "LNDARE", "LNDMRK", "LNDELV", "BUAARE", "BUISGL", "SLCONS", "LandRegion", "LandArea", "Landmark", "LandElevation", "BuiltUpArea", "Building", "ShorelineConstruction" })) return .land;
        return .water;
    }
};

fn among(class: []const u8, list: []const []const u8) bool {
    for (list) |c| if (std.mem.eql(u8, class, c)) return true;
    return false;
}

fn isDanger(class: []const u8) bool {
    return @import("render").surface.Danger.isClass(class);
}

fn isAid(class: []const u8) bool {
    for ([_][]const u8{ "BOY", "BCN", "LIT", "Light", "Daymark", "FogSignal" }) |p| if (std.mem.startsWith(u8, class, p)) return true;
    for ([_][]const u8{ "Buoy", "Beacon" }) |p| if (std.mem.endsWith(u8, class, p)) return true;
    return among(class, &.{ "LIGHTS", "DAYMAR", "TOPMAR", "FOGSIG", "RTPBCN", "RDOSTA", "RADSTA", "VirtualAISAidToNavigation" });
}

/// The sides of a box: left, top, right, bottom.
pub const Box = [4]f64;

/// A sign at its place in pixels of the level. Its box is from the place. `from`
/// is the size of the level where it begins to show: 1 is the zoom of the level,
/// and 0.5 is one zoom out.
pub const Sign = struct {
    at: [2]f64,
    box: Box,
    from: f64 = 0,
    kind: Kind = .sounding,

    pub const Kind = enum {
        /// No text covers it.
        danger,
        /// Only a text that `stays` covers it: a depth or an aid to navigation.
        sounding,
        /// Each text can cover it.
        other,

        pub fn of(class: []const u8) Kind {
            if (isDanger(class)) return .danger;
            return if (isAid(class) or among(class, &.{ "SOUNDG", "DEPCNT", "Sounding", "DepthContour" })) .sounding else .other;
        }
    };
};

pub const Text = struct {
    at: [2]f64,
    /// The ink of the text, from its place.
    box: Box,
    rank: Rank,
    from: f64 = 0,
    size: f64 = 10,
    /// It can go to another side of the sign at its own place.
    moves: bool = false,
    /// More places for the middle of the text, such as those in a dredged area.
    /// The first ones are better.
    places: []const [2]f64 = &.{},

    // The answer.
    /// How far the text goes from its place.
    move: [2]f64 = .{ 0, 0 },
    /// False when the text has no room at the largest size of the level.
    fits: bool = true,
    /// The place of a sign that the text covers.
    over: ?[2]f64 = null,
};

/// The clear space around the ink of a text: the halo and a little more.
pub const pad = 1.75;
/// The space between a sign and a text that moves beside it.
const beside = 3;

/// The sizes of the level where the boxes P at A and Q at B meet, as from and to.
fn meet(a: [2]f64, p: Box, b: [2]f64, q: Box) ?[2]f64 {
    var lo: f64 = 0;
    var hi: f64 = std.math.inf(f64);
    for (0..2) |k| {
        // P is right of Q by more than its width, or left of it, else they meet:
        // d·f < q1 - p0 and d·f > q0 - p1.
        const d = a[k] - b[k];
        const under = q[k + 2] - p[k];
        const over = q[k] - p[k + 2];
        if (@abs(d) < 1e-9) {
            if (under <= 0 or over >= 0) return null;
        } else if (d > 0) {
            lo = @max(lo, over / d);
            hi = @min(hi, under / d);
        } else {
            lo = @max(lo, under / d);
            hi = @min(hi, over / d);
        }
    }
    return if (lo < hi) .{ lo, hi } else null;
}

fn grow(b: Box, by: f64) Box {
    return .{ b[0] - by, b[1] - by, b[2] + by, b[3] + by };
}
fn shift(b: Box, by: [2]f64) Box {
    return .{ b[0] + by[0], b[1] + by[1], b[2] + by[0], b[3] + by[1] };
}

/// Finds things by their place.
const Grid = struct {
    const side = 128;
    cells: std.AutoHashMapUnmanaged([2]i32, std.ArrayList(u32)) = .empty,
    reach: f64 = 0, // of the largest box, from its place

    fn cell(v: f64) i32 {
        return @intFromFloat(@floor(v / side));
    }
    fn add(g: *Grid, a: Allocator, at: [2]f64, box: Box, i: usize) !void {
        const e = try g.cells.getOrPutValue(a, .{ cell(at[0]), cell(at[1]) }, .empty);
        try e.value_ptr.append(a, @intCast(i));
        for (box) |v| g.reach = @max(g.reach, @abs(v));
    }
    /// The things that BOX at AT can meet at the size `least` or a larger one.
    /// The way to them is the longest at `least`. A box that is all on one side
    /// of its place comes nearer to the place with each larger size, so the
    /// search begins at the place itself.
    fn near(g: *const Grid, a: Allocator, at: [2]f64, box: Box, least: f64, out: *std.ArrayList(u32)) !void {
        out.clearRetainingCapacity();
        const x0 = cell(at[0] + @min(0, box[0] - g.reach) / least);
        const x1 = cell(at[0] + @max(0, box[2] + g.reach) / least);
        var y = cell(at[1] + @min(0, box[1] - g.reach) / least);
        const y1 = cell(at[1] + @max(0, box[3] + g.reach) / least);
        while (y <= y1) : (y += 1) {
            var x = x0;
            while (x <= x1) : (x += 1) {
                if (g.cells.get(.{ x, y })) |l| try out.appendSlice(a, l.items);
            }
        }
    }
};

/// Fills the answer of each text, for a level that shows at the sizes from
/// `range[0]` to `range[1]`. Of two texts with one rank, the first one stays.
pub fn resolve(a: Allocator, texts: []Text, signs: []const Sign, range: [2]f64) !void {
    var sign_grid: Grid = .{};
    for (signs, 0..) |s, i| try sign_grid.add(a, s.at, s.box, i);
    var placed: Grid = .{};
    const order = try a.alloc(u32, texts.len);
    for (order, 0..) |*o, i| o.* = @intCast(i);
    std.mem.sort(u32, order, texts, struct {
        fn less(ts: []Text, x: u32, y: u32) bool {
            return if (ts[x].rank != ts[y].rank) @backingInt(ts[x].rank) < @backingInt(ts[y].rank) else x < y;
        }
    }.less);
    var hits: std.ArrayList(u32) = .empty;
    for (order) |n| {
        const t = &texts[n];
        t.from = @max(t.from, range[0]);
        if (t.from > range[1]) {
            t.fits = false;
            continue;
        }
        var ways: std.ArrayList(Way) = .empty;
        try ways.append(a, .{ .at = t.at });
        if (t.moves) {
            // The sign of the text is each sign at its own place.
            var own: ?Box = null;
            try sign_grid.near(a, t.at, .{ 0, 0, 0, 0 }, range[0], &hits);
            for (hits.items) |i| {
                const s = signs[i];
                if (!same(s.at, t.at)) continue;
                own = if (own) |o| .{ @min(o[0], s.box[0]), @min(o[1], s.box[1]), @max(o[2], s.box[2]), @max(o[3], s.box[3]) } else s.box;
            }
            if (own) |o| {
                const b = t.box;
                const mid = [2]f64{ (o[0] + o[2] - b[0] - b[2]) / 2, (o[1] + o[3] - b[1] - b[3]) / 2 };
                for ([_][2]f64{
                    .{ o[2] + beside - b[0], mid[1] }, // right
                    .{ o[0] - beside - b[2], mid[1] }, // left
                    .{ mid[0], o[1] - beside - b[3] }, // above
                    .{ mid[0], o[3] + beside - b[1] }, // below
                }) |move| try ways.append(a, .{ .at = t.at, .move = move });
            }
        }
        for (t.places) |at| try ways.append(a, .{ .at = at, .move = .{ -(t.box[0] + t.box[2]) / 2, -(t.box[1] + t.box[3]) / 2 } });

        var best: struct { from: f64, over: ?[2]f64, way: Way } = .{ .from = std.math.inf(f64), .over = t.at, .way = ways.items[0] };
        for (ways.items) |way| {
            const box = grow(shift(t.box, way.move), pad);
            var from = t.from;
            try placed.near(a, way.at, box, range[0], &hits);
            for (hits.items) |i| {
                const o = texts[i];
                if (oneLabel(t.*, way, o)) continue;
                const m = meet(way.at, box, o.at, grow(shift(o.box, o.move), pad)) orelse continue;
                // A neighbor that shows only after the two have parted is no reason to wait.
                if (@max(m[0], o.from) < range[1] and m[1] > o.from) from = @max(from, m[1]);
            }
            var over: ?[2]f64 = null;
            try sign_grid.near(a, way.at, box, range[0], &hits);
            // The dangers first: they can move the size where the text begins.
            for ([_]bool{ true, false }) |blocks| for (hits.items) |i| {
                const s = signs[i];
                if (s.kind == .other or blocks != (s.kind == .danger or !t.rank.stays())) continue;
                // The rule of the catalogue puts a text beside its own sign.
                if (s.kind != .danger and same(s.at, t.at)) continue;
                const m = meet(way.at, box, s.at, s.box) orelse continue;
                if (@max(m[0], s.from) >= range[1] or m[1] <= @max(from, s.from)) continue;
                if (blocks) from = m[1] else if (over == null) over = s.at;
            };
            if (from < best.from or (from == best.from and best.over != null and over == null)) best = .{ .from = from, .over = over, .way = way };
            if (from == t.from and over == null) break;
        }
        t.fits = best.from < range[1];
        if (!t.fits) continue;
        t.from = best.from;
        t.over = best.over;
        t.at = best.way.at;
        t.move = best.way.move;
        try placed.add(a, t.at, grow(shift(t.box, t.move), pad), n);
    }
}

/// A place that a text tries, and how far the text goes from there.
const Way = struct { at: [2]f64, move: [2]f64 = .{ 0, 0 } };

fn same(p: [2]f64, q: [2]f64) bool {
    return @abs(p[0] - q[0]) < 0.01 and @abs(p[1] - q[1]) < 0.01;
}

/// Two lines of one label: a rule sets them a line apart at one place, such as
/// the height and the width of a bridge.
fn oneLabel(t: Text, way: Way, o: Text) bool {
    if (t.rank != o.rank or !same(way.at, o.at)) return false;
    return @abs(t.box[3] + way.move[1] - o.box[3] - o.move[1]) > 0.9 * @max(t.size, o.size);
}

test "two texts meet at the sizes where the way between them is shorter than the text" {
    // 20 wide each, 30 apart: they meet below the size 2/3.
    const m = meet(.{ 30, 0 }, .{ 0, 0, 20, 10 }, .{ 0, 0 }, .{ 0, 0, 20, 10 }).?;
    try std.testing.expectApproxEqAbs(@as(f64, 2.0 / 3.0), m[1], 1e-9);
    try std.testing.expectEqual(@as(f64, 0), @max(m[0], 0));
    // One above the other, never.
    try std.testing.expect(meet(.{ 0, 0 }, .{ 0, 0, 20, 10 }, .{ 0, 0 }, .{ 0, 10, 20, 20 }) == null);
    // Texts on two sides that pass one another: free, then not, then free.
    const p = meet(.{ 40, 0 }, .{ -60, 0, -40, 10 }, .{ 0, 0 }, .{ 0, 0, 20, 10 }).?;
    try std.testing.expectApproxEqAbs(@as(f64, 1), p[0], 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 2), p[1], 1e-9);
}

fn run(texts: []Text, signs: []const Sign, range: [2]f64) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try resolve(arena.allocator(), texts, signs, range);
}

test "a place on land goes before a light, whatever the order" {
    const box: Box = .{ 0, 0, 40, 10 };
    var texts = [_]Text{ .{ .at = .{ 5, 0 }, .box = box, .rank = .land }, .{ .at = .{ 0, 0 }, .box = box, .rank = .light } };
    try run(&texts, &.{}, .{ 0.7, 1.4 });
    try std.testing.expect(!texts[0].fits and texts[1].fits);
}

test "a name shows from the scale where it has room" {
    const box: Box = .{ 0, 0, 40, 10 };
    var texts = [_]Text{ .{ .at = .{ 0, 0 }, .box = box, .rank = .water }, .{ .at = .{ 40, 0 }, .box = box, .rank = .water } };
    try run(&texts, &.{}, .{ 0.7, 1.4 });
    try std.testing.expect(texts[1].fits);
    try std.testing.expectApproxEqAbs((40 + 2 * pad) / 40.0, texts[1].from, 1e-9);
}

test "a text far beside its place still sees a danger at a larger size" {
    // At the size 1.4 the danger is at 156.8 and the text begins at 160.
    const signs = [_]Sign{.{ .at = .{ 112, 0 }, .box = .{ -4, -4, 4, 4 }, .kind = .danger }};
    for ([_]f64{ 1, -1 }) |side| {
        var flipped = signs;
        flipped[0].at[0] *= side;
        var texts = [_]Text{.{ .at = .{ 50 * side, 0 }, .box = if (side > 0) .{ 90, -5, 130, 5 } else .{ -130, -5, -90, 5 }, .rank = .light }};
        try run(&texts, &flipped, .{ 0.7, 1.4 });
        try std.testing.expect(!texts[0].fits);
    }
}

test "no text lies on a danger, at any size, in 300 random views" {
    var prng = std.Random.DefaultPrng.init(57);
    const r = prng.random();
    const range = [2]f64{ 0.7, 1.4 };
    var shown: usize = 0;
    for (0..300) |_| {
        var signs: [40]Sign = undefined;
        for (&signs) |*s| s.* = .{ .at = .{ r.float(f64) * 800, r.float(f64) * 450 }, .box = .{ -4, -4, 4, 4 }, .kind = .danger, .from = r.float(f64) * 1.4 };
        var texts: [40]Text = undefined;
        for (&texts) |*t| {
            // Some stand far beside their place, as the second line of a bridge.
            const x = r.float(f64) * 260 - 130;
            const y = r.float(f64) * 120 - 60;
            t.* = .{ .at = .{ r.float(f64) * 800, r.float(f64) * 450 }, .box = .{ x, y, x + 20 + r.float(f64) * 60, y + 10 }, .rank = r.enumValue(Rank), .moves = r.boolean() };
        }
        try run(&texts, &signs, range);
        for (texts) |t| {
            if (!t.fits) continue;
            shown += 1;
            const box = shift(t.box, t.move);
            for (0..9) |k| {
                const size = t.from + (range[1] - t.from) * @as(f64, @floatFromInt(k)) / 8 * 0.999;
                for (signs) |s| {
                    if (size < s.from) continue;
                    const d = [2]f64{ (s.at[0] - t.at[0]) * size, (s.at[1] - t.at[1]) * size };
                    const apart = d[0] + s.box[2] <= box[0] or d[0] + s.box[0] >= box[2] or d[1] + s.box[3] <= box[1] or d[1] + s.box[1] >= box[3];
                    try std.testing.expect(apart);
                }
            }
        }
    }
    try std.testing.expect(shown > 3000);
}

test "a text does not wait for a neighbor that shows only after the two have parted" {
    const box: Box = .{ 0, 0, 40, 10 };
    var signs = [_]Sign{.{ .at = .{ 45, 5 }, .box = .{ -4, -4, 4, 4 }, .kind = .danger }};
    var texts = [_]Text{.{ .at = .{ 0, 0 }, .box = box, .rank = .water }};
    try run(&texts, &signs, .{ 0.7, 1.4 });
    try std.testing.expect(texts[0].fits and texts[0].from > 0.9);
    signs[0].from = 1.3;
    texts = .{.{ .at = .{ 0, 0 }, .box = box, .rank = .water }};
    try run(&texts, &signs, .{ 0.7, 1.4 });
    try std.testing.expect(texts[0].fits and texts[0].from <= 0.7);
}

test "a name goes for a sounding, a light stays on it, and nothing stays on a danger" {
    const box: Box = .{ 0, 0, 40, 10 };
    var signs = [_]Sign{.{ .at = .{ 10, 5 }, .box = .{ -4, -4, 4, 4 } }};
    var texts = [_]Text{ .{ .at = .{ 0, 0 }, .box = box, .rank = .contour }, .{ .at = .{ 1, 0 }, .box = box, .rank = .light } };
    try run(&texts, &signs, .{ 0.7, 1.4 });
    try std.testing.expect(!texts[0].fits and texts[1].fits);
    try std.testing.expectEqual([2]f64{ 10, 5 }, texts[1].over.?);
    signs[0].kind = .danger;
    texts[1] = .{ .at = .{ 1, 0 }, .box = box, .rank = .clearance };
    try run(&texts, &signs, .{ 0.7, 1.4 });
    try std.testing.expect(!texts[1].fits);
}

test "the depth of a dredged area goes to a free place of the area" {
    const signs = [_]Sign{.{ .at = .{ 3, 0 }, .box = .{ -4, -4, 4, 4 } }};
    var texts = [_]Text{.{ .at = .{ 0, 0 }, .box = .{ -20, -5, 20, 5 }, .rank = .clearance, .places = &.{ .{ 10, 0 }, .{ 60, 0 }, .{ 90, 0 } } }};
    try run(&texts, &signs, .{ 0.7, 1.4 });
    try std.testing.expect(texts[0].fits and texts[0].over == null);
    try std.testing.expectEqual([2]f64{ 60, 0 }, texts[0].at);
}

test "a light tries the other sides of its sign first" {
    const signs = [_]Sign{ .{ .at = .{ 0, 0 }, .box = .{ -4, -4, 4, 4 } }, .{ .at = .{ 20, 0 }, .box = .{ -4, -4, 4, 4 } } };
    var texts = [_]Text{.{ .at = .{ 0, 0 }, .box = .{ 10, -5, 50, 5 }, .rank = .light, .moves = true }};
    try run(&texts, &signs, .{ 0.7, 1.4 });
    try std.testing.expect(texts[0].fits and texts[0].over == null);
    try std.testing.expectEqual(@as(f64, -4 - beside), texts[0].box[2] + texts[0].move[0]);
}

test "the two lines of a bridge stay together" {
    var texts = [_]Text{ .{ .at = .{ 0, 0 }, .box = .{ 0, -9, 40, 0 }, .rank = .light, .size = 12 }, .{ .at = .{ 0, 0 }, .box = .{ 0, 2, 40, 13 }, .rank = .light, .size = 12 } };
    try run(&texts, &.{}, .{ 0.7, 1.4 });
    try std.testing.expect(texts[0].fits and texts[1].fits and texts[1].from == 0.7);
}

test "the rank of a text and the kind of a sign" {
    for ([_]struct { Rank, []const u8, i64 }{
        .{ .clearance, "DRGARE", 11 }, .{ .clearance, "BRIDGE", 11 }, .{ .clearance, "NAVLNE", 11 }, .{ .clearance, "PILBOP", 21 },
        .{ .light, "LIGHTS", 23 },     .{ .contour, "DEPCNT", 0 },    .{ .aid, "BOYLAT", 21 },       .{ .aid, "WRECKS", 26 },
        .{ .water, "SEAARE", 26 },     .{ .water, "SBDARE", 25 },     .{ .land, "BUAARE", 26 },
    }) |c| try std.testing.expectEqual(c[0], Rank.of(c[1], c[2]));
    try std.testing.expectEqual(Sign.Kind.danger, Sign.Kind.of("WRECKS"));
    try std.testing.expectEqual(Sign.Kind.sounding, Sign.Kind.of("SOUNDG"));
    try std.testing.expectEqual(Sign.Kind.sounding, Sign.Kind.of("BOYLAT"));
    try std.testing.expectEqual(Sign.Kind.other, Sign.Kind.of("PILPNT"));
}
