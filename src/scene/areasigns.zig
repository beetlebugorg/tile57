//! The signs of a small area. The signs of a pattern stand on a wide grid, up to
//! 40 mm apart, so a small or thin area can lie between them and show none. S-52
//! PresLib 8.5.4 wants the signs of such an area closer together.
//!
//! Only the bake has the whole area, as a tile has a part of it. So the bake
//! looks at each area with a pattern. Where the grid of a pattern starts depends
//! on the program that draws it, its scale, and its pixels. An area with room for
//! a box of one step and one sign shows a whole sign with each start, so it keeps
//! the pattern. Each other area gets its signs as points: on a grid of its own,
//! else on one with half its step, else with a quarter, else one in the middle of
//! the area.
//!
//! A view draws the tiles of a level from 512 to 1024 px wide. The points go apart
//! with it, and a pattern does not. The own grid begins with 0.7 of the step, so
//! its signs are 0.7 to 1.4 steps apart. The last level of a chart has no end to
//! its scales, so its grid begins with half a step.
//!
//! The places come from the whole area. When a chart of a larger scale covers a
//! part of it, the signs in that part go, and the rest can end with no sign.

const std = @import("std");
const Allocator = std.mem.Allocator;
const PX_PER_MM = @import("linestyle.zig").LINESTYLE_PX_PER_MM;

/// The px of a tile at the smallest scale that shows its level (tile.viewTilePx).
/// A sign that is whole at this scale is whole at each scale of the level.
pub const TILE_PX: f64 = 512;

/// The largest width or height in px of an area that gets its own signs. A
/// larger one keeps the pattern, so that a tile costs little.
pub const MAX_PX: f64 = 4096;

/// A place in px at the zoom of the tile, from the corner of the world.
pub const Point = struct { x: f64, y: f64 };

/// One pattern in px.
pub const Info = struct {
    symbol: []const u8,
    /// The step between two signs of a row, and between two rows.
    step: Point,
    /// Each second row starts half a step later.
    staggered: bool,
    /// The drawing of the sign, from its pivot.
    min: Point,
    max: Point,

    fn half(self: Info) Point {
        return .{ .x = (self.max.x - self.min.x) / 2, .y = (self.max.y - self.min.y) / 2 };
    }
};

// Set one time before the first tile, then only read, as the line styles are.
var g_patterns: std.StringHashMapUnmanaged(Info) = .empty;

/// Registers the pattern `id`. `id` and `info.symbol` must outlive each tile.
pub fn register(gpa: Allocator, id: []const u8, info: Info) !void {
    try g_patterns.put(gpa, id, info);
}

/// Registers the pattern `id` from its AreaFills XML and the SVG of its symbol,
/// both in mm. `id` and `xml` must outlive each tile.
pub fn registerXml(gpa: Allocator, id: []const u8, xml: []const u8, svg: []const u8) !void {
    const symbol = symbolOf(xml) orelse return;
    const row = between(xml, "<v1>", "</v1>") orelse return;
    const next = between(xml, "<v2>", "</v2>") orelse return;
    var box: [4]f64 = undefined; // left, top, width, and height, from the pivot
    var words = std.mem.tokenizeAny(u8, between(svg, "viewBox=\"", "\"") orelse return, " ,\t\r\n");
    for (&box) |*v| v.* = std.fmt.parseFloat(f64, words.next() orelse return) catch return;
    try register(gpa, id, .{
        .symbol = symbol,
        .step = .{ .x = number(row, "<x>") * PX_PER_MM, .y = number(next, "<y>") * PX_PER_MM },
        .staggered = @abs(number(next, "<x>")) > 1e-6,
        .min = .{ .x = box[0] * PX_PER_MM, .y = box[1] * PX_PER_MM },
        .max = .{ .x = (box[0] + box[2]) * PX_PER_MM, .y = (box[1] + box[3]) * PX_PER_MM },
    });
}

/// The name of the symbol of an AreaFills XML.
pub fn symbolOf(xml: []const u8) ?[]const u8 {
    const at = std.mem.indexOf(u8, xml, "<symbol") orelse return null;
    return between(xml[at..], "reference=\"", "\"");
}

fn between(s: []const u8, open: []const u8, close: []const u8) ?[]const u8 {
    const from = (std.mem.indexOf(u8, s, open) orelse return null) + open.len;
    const len = std.mem.indexOf(u8, s[from..], close) orelse return null;
    return s[from..][0..len];
}

/// The number in an element, or 0, which gives a pattern no signs of its own.
fn number(s: []const u8, open: []const u8) f64 {
    const text = between(s, open, "</") orelse return 0;
    return std.fmt.parseFloat(f64, std.mem.trim(u8, text, " \t\r\n")) catch 0;
}

pub fn count() usize {
    return g_patterns.count();
}

pub fn lookup(id: []const u8) ?Info {
    return g_patterns.get(id);
}

/// True for an area of `width` by `height` px that can get signs of its own.
pub fn takes(info: Info, width: f64, height: f64) bool {
    const w = info.max.x - info.min.x;
    const h = info.max.y - info.min.y;
    if (w >= info.step.x and h >= info.step.y) return false;
    return width >= w and height >= h and @max(width, height) <= MAX_PX;
}

/// The places for the pivots of the signs of an area. Null when the area has room
/// for the pattern, or when it is smaller than a sign. Null also for a texture,
/// whose drawings touch, as each area shows a part. `rings` has the outer rings
/// and the holes in any order. `last` is for the last level of the chart.
pub fn place(a: Allocator, rings: []const []const Point, info: Info, last: bool) !?[]const Point {
    if (!(info.step.x > 0 and info.step.y > 0)) return null;
    const half = info.half();
    const box = bounds(rings) orelse return null;
    if (!takes(info, box.max.x - box.min.x, box.max.y - box.min.y)) return null;
    if (surface(rings) < 4 * half.x * half.y) return null;
    const room: Point = .{ .x = info.step.x / 2 + half.x, .y = info.step.y / 2 + half.y };
    if (try onGrid(a, rings, box, info, room, 2, null)) return null;

    var out: std.ArrayList(Point) = .empty;
    const first: f64 = if (last) 2 else @sqrt(2.0);
    for ([_]f64{ 1, 2, 4 }) |parts| {
        if (try onGrid(a, rings, box, info, half, first * parts, &out)) break;
    } else try out.append(a, try middle(a, rings, box) orelse return null);
    // The places are for the middle of the drawing.
    for (out.items) |*p| p.* = .{ .x = p.x - (info.max.x + info.min.x) / 2, .y = p.y - (info.max.y + info.min.y) / 2 };
    return out.items;
}

/// The middle of the area: that of the widest part of some lines over it. Of two
/// with one width, the line nearer to the middle of the box counts.
fn middle(a: Allocator, rings: []const []const Point, box: Box) !?Point {
    const lines = 15; // an odd number, so one goes over the middle
    var best: ?Point = null;
    var most: f64 = 0;
    var over: std.ArrayList(f64) = .empty;
    defer over.deinit(a);
    for (0..lines) |i| {
        const away: f64 = @as(f64, @floatFromInt((i + 1) / 2)) / lines;
        const part = if (i % 2 == 1) 0.5 - away else 0.5 + away;
        const y = box.min.y + (box.max.y - box.min.y) * part;
        over.clearRetainingCapacity();
        for (rings) |ring| for (ring, 0..) |p, k| {
            const q = ring[(k + 1) % ring.len];
            if ((p.y > y) != (q.y > y)) try over.append(a, p.x + (y - p.y) / (q.y - p.y) * (q.x - p.x));
        };
        std.mem.sortUnstable(f64, over.items, {}, std.sort.asc(f64));
        var k: usize = 0;
        while (k + 1 < over.items.len) : (k += 2) {
            const width = over.items[k + 1] - over.items[k];
            if (width <= most) continue;
            most = width;
            best = .{ .x = (over.items[k] + over.items[k + 1]) / 2, .y = y };
        }
    }
    return best;
}

const Box = struct { min: Point, max: Point };

fn bounds(rings: []const []const Point) ?Box {
    var b: ?Box = null;
    for (rings) |ring| for (ring) |p| {
        if (b) |*o| {
            o.min = .{ .x = @min(o.min.x, p.x), .y = @min(o.min.y, p.y) };
            o.max = .{ .x = @max(o.max.x, p.x), .y = @max(o.max.y, p.y) };
        } else b = .{ .min = p, .max = p };
    };
    return b;
}

/// The px² of the area: the largest ring less the others that lie in it. The
/// holes of a chart have the other direction or the same, so the sign of a ring
/// says nothing, and the sum by the even-odd rule is not needed here: more
/// outer rings only make the area larger.
fn surface(rings: []const []const Point) f64 {
    var most: f64 = 0;
    for (rings) |ring| {
        var twice: f64 = 0;
        for (ring, 0..) |p, i| {
            const q = ring[(i + 1) % ring.len];
            twice += p.x * q.y - q.x * p.y;
        }
        most = @max(most, @abs(twice) / 2);
    }
    return most;
}

/// What a line of edges of the area takes of the band of a row.
const Taken = struct {
    row: i32,
    from: f64,
    to: f64,
    /// The line goes over the middle of the band, so the area begins or ends here.
    over: bool,

    fn less(_: void, l: Taken, r: Taken) bool {
        return if (l.row != r.row) l.row < r.row else l.from < r.from;
    }
};

/// Looks at each place of the grid with `1 / parts` of the step. A sign takes
/// `half` to each side of the place. With `out` it adds the middle of each whole
/// sign that touches no other, and without it stops at the first one. Gives
/// whether there is one.
fn onGrid(a: Allocator, rings: []const []const Point, box: Box, info: Info, half: Point, parts: f64, out: ?*std.ArrayList(Point)) !bool {
    const step: Point = .{ .x = info.step.x / parts, .y = info.step.y / parts };
    const first = @ceil((box.min.y + half.y) / step.y - 0.5);
    const last = @floor((box.max.y - half.y) / step.y - 0.5);
    if (last < first) return false;
    // Each edge goes to the rows that it touches. A row counts from `first`. A line
    // of short edges in one row is one entry.
    const Last = struct { entry: usize, ring: usize, edge: usize };
    const latest = try a.alloc(?Last, @intFromFloat(last - first + 1));
    defer a.free(latest);
    @memset(latest, null);
    const y0 = (first + 0.5) * step.y;
    var edges: std.ArrayList(Taken) = .empty;
    defer edges.deinit(a);
    for (rings, 0..) |ring, ri| for (ring, 0..) |p, i| {
        const q = ring[(i + 1) % ring.len];
        const lo = @max(@ceil((@min(p.y, q.y) - half.y - y0) / step.y), 0);
        const hi = @min(@floor((@max(p.y, q.y) + half.y - y0) / step.y), last - first);
        var row = lo;
        while (row <= hi) : (row += 1) {
            const y = y0 + row * step.y;
            const s = span(p, q, y - half.y, y + half.y) orelse continue;
            const over = (p.y > y) != (q.y > y);
            const l = &latest[@intFromFloat(row)];
            if (l.*) |*before| if (before.ring == ri and before.edge + 1 == i and @abs(p.y - y) <= half.y) {
                const e = &edges.items[before.entry];
                e.from = @min(e.from, s[0]);
                e.to = @max(e.to, s[1]);
                if (over) e.over = !e.over;
                before.edge = i;
                continue;
            };
            l.* = .{ .entry = edges.items.len, .ring = ri, .edge = i };
            try edges.append(a, .{ .row = @intFromFloat(row), .from = s[0], .to = s[1], .over = over });
        }
    };
    std.mem.sortUnstable(Taken, edges.items, {}, Taken.less);

    var any = false;
    var last_y = -std.math.inf(f64);
    var i: usize = 0;
    while (i < edges.items.len) {
        const row: f64 = @floatFromInt(edges.items[i].row);
        const y = y0 + row * step.y;
        const shift: f64 = if (info.staggered and @mod(first + row, 2) == 1) 1 else 0.5;
        const skip = y - last_y < 2 * half.y;
        // Between two edges with room for a sign, all is inside or all outside.
        var from = -std.math.inf(f64);
        var last_x = from;
        var inside = false;
        const start = i;
        while (i < edges.items.len and edges.items[i].row == edges.items[start].row) : (i += 1) {
            const e = edges.items[i];
            defer {
                from = @max(from, e.to);
                if (e.over) inside = !inside;
            }
            if (skip or !inside or e.from - from < 2 * half.x) continue;
            var col = @ceil((from + half.x) / step.x - shift);
            while (true) : (col += 1) {
                const x = (col + shift) * step.x;
                if (x + half.x > e.from) break;
                if (x - last_x < 2 * half.x) continue;
                last_x = x;
                last_y = y;
                any = true;
                const list = out orelse return true;
                try list.append(a, .{ .x = x, .y = y });
            }
        }
    }
    return any;
}

/// The part of the line in the band, from left to right. Null outside the band.
fn span(p: Point, q: Point, top: f64, bottom: f64) ?[2]f64 {
    const lo, const hi = if (p.y <= q.y) .{ p, q } else .{ q, p };
    if (hi.y < top or lo.y > bottom) return null;
    if (hi.y == lo.y) return .{ @min(p.x, q.x), @max(p.x, q.x) };
    const slope = (hi.x - lo.x) / (hi.y - lo.y);
    const a = lo.x + slope * (@max(top, lo.y) - lo.y);
    const b = lo.x + slope * (@min(bottom, hi.y) - lo.y);
    return .{ @min(a, b), @max(a, b) };
}

const testing = std.testing;

/// A pattern with a sign of 10 by 4 px each 40 by 30 px. The pivot is the lower
/// right corner of the sign.
const test_info: Info = .{
    .symbol = "TEST01P",
    .step = .{ .x = 40, .y = 30 },
    .staggered = true,
    .min = .{ .x = -10, .y = -4 },
    .max = .{ .x = 0, .y = 0 },
};

fn rect(x0: f64, y0: f64, x1: f64, y1: f64) [4]Point {
    return .{ .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y0 }, .{ .x = x1, .y = y1 }, .{ .x = x0, .y = y1 } };
}

fn testPlace(a: Allocator, rings: []const []const Point) !?[]const Point {
    return place(a, rings, test_info, false);
}

test "a large area keeps its pattern" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var i: f64 = 0;
    while (i < 40) : (i += 1) {
        const r = rect(i, i * 2, i + 70, i * 2 + 50);
        try testing.expectEqual(null, try testPlace(a, &.{&r}));
    }
}

test "an area with its pattern has a whole sign with each start of the grid" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var kept: usize = 0;
    var own: usize = 0;
    var w: f64 = 12;
    while (w < 100) : (w += 9) {
        var h: f64 = 9;
        while (h < 90) : (h += 7) {
            // An area with a slope, so that no two rows have the same room. The
            // move of the area is the start of the grid.
            for (0..12) |sy| for (0..8) |sx| {
                const x: f64 = @floatFromInt(5 * sx);
                const y: f64 = @floatFromInt(5 * sy);
                const r = [_]Point{ .{ .x = x, .y = y }, .{ .x = x + w, .y = y + 2 }, .{ .x = x + w + 3, .y = y + h }, .{ .x = x + 2, .y = y + h - 2 } };
                if (try testPlace(a, &.{&r}) != null) {
                    own += 1;
                    continue;
                }
                kept += 1;
                try testing.expect(try onGrid(a, &.{&r}, bounds(&.{&r}).?, test_info, test_info.half(), 1, null));
            };
        }
    }
    try testing.expect(kept > 100 and own > 100);
}

test "a small area gets its own signs, each whole and on the grid" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = rect(3, 5, 90, 30);
    // A level of the chart, and the last one, which has more signs.
    var before: usize = 1;
    for ([_]bool{ false, true }, [_]f64{ @sqrt(2.0), 2 }) |last, parts| {
        const signs = (try place(a, &.{&r}, test_info, last)).?;
        try testing.expect(signs.len > before);
        before = signs.len;
        for (signs) |p| {
            try testing.expect(p.x - 10 >= 3 and p.x <= 90 and p.y - 4 >= 5 and p.y <= 30);
            const row = (p.y - 2) / (30 / parts) - 0.5;
            try testing.expectApproxEqAbs(@round(row), row, 1e-9);
            const col = (p.x - 5) / (40 / parts) - @as(f64, if (@mod(@round(row), 2) == 1) 1 else 0.5);
            try testing.expectApproxEqAbs(@round(col), col, 1e-9);
        }
    }
}

test "an area with room for one sign off the grid has it in the middle" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The closest grid has the middle of a sign at y 7.95 and 13.26, and this area
    // has room for one from 10.5 to 11.
    const r = rect(100, 8.5, 112, 13);
    const signs = (try testPlace(a, &.{&r})).?;
    try testing.expectEqualSlices(Point, &.{.{ .x = 111, .y = 12.75 }}, signs);
}

test "an area smaller than its sign has none, and keeps what it has" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const low = rect(100, 5, 190, 8);
    try testing.expectEqual(null, try testPlace(a, &.{&low}));
    // Larger than the sign in both directions, and with less surface.
    const thin = [_]Point{ .{ .x = 100, .y = 5 }, .{ .x = 101, .y = 5 }, .{ .x = 121, .y = 12 }, .{ .x = 120, .y = 12 } };
    try testing.expectEqual(null, try testPlace(a, &.{&thin}));
    try testing.expectEqual(null, try testPlace(a, &.{}));
}

test "no sign stands in a hole" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = rect(3, 18, 90, 42);
    const all = (try testPlace(a, &.{&r})).?;
    // A hole at the first sign takes this one alone.
    const p = all[0];
    const hole = rect(p.x - 6, p.y - 3, p.x - 4, p.y - 1);
    for ([_][]const []const Point{ &.{ &r, &hole }, &.{ &hole, &r } }) |rings| {
        const signs = (try testPlace(a, rings)).?;
        try testing.expectEqualSlices(Point, all[1..], signs);
    }
}

test "signs that are wider than half a step do not touch" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var wide = test_info;
    wide.min.x = -25;
    const r = rect(3, 16, 190, 40);
    const signs = (try place(a, &.{&r}, wide, false)).?;
    try testing.expect(signs.len > 1);
    for (signs, 0..) |p, i| for (signs[i + 1 ..]) |q|
        try testing.expect(@abs(p.x - q.x) >= 25 or @abs(p.y - q.y) >= 4);
}

test "a texture keeps its pattern in each area" {
    var texture = test_info;
    texture.min = .{ .x = -41, .y = -31 };
    const r = rect(0, 0, 60, 35);
    try testing.expectEqual(null, try place(testing.allocator, &.{&r}, texture, false));
}

test "a coast of short edges gives the signs of the same coast in long ones" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A bent band with a hole, thin enough for signs of its own.
    const long = [_]Point{ .{ .x = 3, .y = 2 }, .{ .x = 90, .y = 31 }, .{ .x = 170, .y = 8 }, .{ .x = 172, .y = 36 }, .{ .x = 92, .y = 62 }, .{ .x = 1, .y = 34 } };
    const hole = rect(100, 32, 108, 40);
    var short: std.ArrayList(Point) = .empty;
    for (long, 0..) |p, i| {
        const q = long[(i + 1) % long.len];
        for (0..64) |k| {
            const t = @as(f64, @floatFromInt(k)) / 64;
            try short.append(a, .{ .x = p.x + t * (q.x - p.x), .y = p.y + t * (q.y - p.y) });
        }
    }
    const want = (try testPlace(a, &.{ &long, &hole })).?;
    try testing.expect(want.len > 1);
    try testing.expectEqualSlices(Point, want, (try testPlace(a, &.{ short.items, &hole })).?);
}
