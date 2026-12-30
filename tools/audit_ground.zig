//! `audit-ground DIR [POINTS]`: does each place of a library belong to the right chart?
//!
//! For each map of the ownership, the right chart at a place is the first one, in the order
//! of the map, whose coverage has the place. The command asks that at POINTS places of each
//! chart, half of them close to a corner of its border, and compares it with the faces of
//! the map. A place within ROOM of a border is left out, as a border can move by some units.

const std = @import("std");
const engine = @import("engine");
const compose = @import("compose");
const common = @import("common.zig");

const plane = engine.geometry.plane;
const Pt = engine.geometry.boolean.Pt;
const pointInEvenOdd = engine.geometry.boolean.pointInEvenOdd;

/// About 2 m, in degrees times 10,000,000.
const ROOM = 200;
const Box = [4]i64;

const Count = struct { places: usize = 0, none: usize = 0, other: usize = 0, two: usize = 0 };

pub fn run(io: std.Io, a: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len < 3 or args.len > 4) {
        std.debug.print("usage: tile57 audit-ground <dir> [points]\n", .{});
        std.process.exit(2);
    }
    const points = if (args.len == 4) std.fmt.parseInt(usize, args[3], 10) catch return common.usageErr("bad count of points") else 200;

    var paths = std.ArrayList([]const u8).empty;
    var d = std.Io.Dir.cwd().openDir(io, args[2], .{ .iterate = true }) catch return common.usageErr("cannot open the folder");
    defer d.close(io);
    var walker = try d.walk(a);
    while (try walker.next(io)) |e| {
        if (e.kind == .file and std.mem.endsWith(u8, e.path, ".pmtiles")) try paths.append(a, try std.fs.path.join(a, &.{ args[2], e.path }));
    }
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    // No sidecar: the ownership is the one that this program makes.
    const src = (try compose.ComposeSource.openFiles(io, a, paths.items, null)) orelse return common.usageErr("no chart with a coverage");
    defer src.deinit();
    const cells = src.part.cells;

    const boxes = try a.alloc(Box, cells.len);
    for (cells, boxes) |c, *b| {
        b.* = NO_BOX;
        for (c.cov1) |rings| grow(b, rings);
    }
    var prng = std.Random.DefaultPrng.init(57);
    const r = prng.random();
    var all: Count = .{};
    var shown: usize = 0;
    for (src.part.maps) |map| {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const m = arena.allocator();
        const walk = try plane.tierWalk(m, cells, map.tier);
        const covers = try m.alloc(Box, walk.order.len);
        for (walk.order, covers) |ci, *b| b.* = boxes[ci];
        const faces = try m.alloc(Box, map.faces.len);
        for (map.faces, faces) |f, *b| {
            b.* = NO_BOX;
            grow(b, f.owned);
        }
        const by_cover = try Grid.init(m, covers);
        const by_face = try Grid.init(m, faces);

        var n: Count = .{};
        for (walk.order) |ci| for (0..points) |k| {
            const p = placeOf(r, cells[ci], boxes[ci], k % 2 == 0) orelse continue;
            // The first chart of the order that has the place, if no border is close.
            var right: ?usize = null;
            const clear = for (by_cover.at(p)) |i| {
                const c = cells[walk.order[i]];
                if (!has(covers[i], p, ROOM)) continue;
                if (nearBorder(c, p)) break false;
                if (right == null and covered(c, p)) right = walk.order[i];
            } else true;
            if (!clear or right == null) continue;
            n.places += 1;
            var owners: usize = 0;
            var owner: usize = undefined;
            for (by_face.at(p)) |i| {
                if (!has(faces[i], p, 0) or !pointInEvenOdd(map.faces[i].owned, p.x, p.y)) continue;
                owners += 1;
                if (owners == 1 or map.faces[i].index != right.?) owner = map.faces[i].index;
            }
            if (owners == 1 and owner == right.?) continue;
            if (owners == 0) n.none += 1 else if (owners > 1) n.two += 1 else n.other += 1;
            shown += 1;
            if (shown <= 40) std.debug.print("  zoom {d}, {d:.7} {d:.7}: {s} is right, {s}\n", .{
                map.tier,                                                       @as(f64, @floatFromInt(p.x)) / 1e7, @as(f64, @floatFromInt(p.y)) / 1e7, nameOf(src, right.?),
                if (owners == 0) "and no chart has it" else nameOf(src, owner),
            });
        };
        std.debug.print("from zoom {d}: {d} charts, {d} places, {d} with no chart, {d} with another chart, {d} with two charts\n", .{ map.tier, walk.order.len, n.places, n.none, n.other, n.two });
        all.places += n.places;
        all.none += n.none;
        all.other += n.other;
        all.two += n.two;
    }
    std.debug.print("TOTAL: {d} places, {d} with no chart, {d} with another chart, {d} with two charts\n", .{ all.places, all.none, all.other, all.two });
}

fn nameOf(src: *compose.ComposeSource, ci: usize) []const u8 {
    return if (ci < src.names.len) src.names[ci] else "?";
}

/// A place in the box of the chart, or 4 m to 2 km from a corner of its border.
fn placeOf(r: std.Random, c: plane.Cell, b: Box, corner: bool) ?Pt {
    if (b[0] >= b[2] or b[1] >= b[3]) return null;
    if (!corner) return .{ .x = r.intRangeAtMost(i64, b[0], b[2]), .y = r.intRangeAtMost(i64, b[1], b[3]) };
    const rings = c.cov1[r.uintLessThan(usize, c.cov1.len)];
    if (rings.len == 0) return null;
    const ring = rings[r.uintLessThan(usize, rings.len)];
    if (ring.len == 0) return null;
    const p = ring[r.uintLessThan(usize, ring.len)];
    const far = 400 * std.math.pow(f64, 500, r.float(f64));
    const turn = std.math.tau * r.float(f64);
    return .{ .x = p.x + @as(i64, @intFromFloat(far * @cos(turn))), .y = p.y + @as(i64, @intFromFloat(far * @sin(turn))) };
}

fn covered(c: plane.Cell, p: Pt) bool {
    for (c.cov2) |rings| if (pointInEvenOdd(rings, p.x, p.y)) return false;
    for (c.cov1) |rings| if (pointInEvenOdd(rings, p.x, p.y)) return true;
    return false;
}

fn nearBorder(c: plane.Cell, p: Pt) bool {
    for ([_][]const plane.Poly{ c.cov1, c.cov2 }) |polys| for (polys) |rings| for (rings) |ring| {
        if (ring.len == 0) continue;
        var u = ring[ring.len - 1];
        for (ring) |v| {
            defer u = v;
            if (p.y < @min(u.y, v.y) - ROOM or p.y > @max(u.y, v.y) + ROOM or p.x < @min(u.x, v.x) - ROOM or p.x > @max(u.x, v.x) + ROOM) continue;
            const dx: f64 = @floatFromInt(v.x - u.x);
            const dy: f64 = @floatFromInt(v.y - u.y);
            const cross = @as(f64, @floatFromInt(p.x - u.x)) * dy - @as(f64, @floatFromInt(p.y - u.y)) * dx;
            if (@abs(cross) <= ROOM * std.math.hypot(dx, dy)) return true;
        }
    };
    return false;
}

const NO_BOX: Box = .{ std.math.maxInt(i64), std.math.maxInt(i64), std.math.minInt(i64), std.math.minInt(i64) };

fn grow(b: *Box, rings: plane.Poly) void {
    for (rings) |ring| for (ring) |p| {
        b.* = .{ @min(b[0], p.x), @min(b[1], p.y), @max(b[2], p.x), @max(b[3], p.y) };
    };
}

fn has(b: Box, p: Pt, room: i64) bool {
    return p.x >= b[0] - room and p.x <= b[2] + room and p.y >= b[1] - room and p.y <= b[3] + room;
}

/// The boxes by squares of one degree, so that a place asks only the ones around it. The
/// numbers of a square go up, as the order of the charts does.
const Grid = struct {
    squares: std.AutoHashMap([2]i32, std.ArrayList(u32)),

    fn init(a: std.mem.Allocator, boxes: []const Box) !Grid {
        var g: Grid = .{ .squares = .init(a) };
        for (boxes, 0..) |b, i| {
            if (b[0] > b[2]) continue;
            const from = square(.{ .x = b[0] - ROOM, .y = b[1] - ROOM });
            const to = square(.{ .x = b[2] + ROOM, .y = b[3] + ROOM });
            var x = from[0];
            while (x <= to[0]) : (x += 1) {
                var y = from[1];
                while (y <= to[1]) : (y += 1) {
                    const got = try g.squares.getOrPut(.{ x, y });
                    if (!got.found_existing) got.value_ptr.* = .empty;
                    try got.value_ptr.append(a, @intCast(i));
                }
            }
        }
        return g;
    }

    fn square(p: Pt) [2]i32 {
        return .{ @intCast(@divFloor(p.x, 10_000_000)), @intCast(@divFloor(p.y, 10_000_000)) };
    }

    fn at(g: *const Grid, p: Pt) []const u32 {
        return if (g.squares.get(square(p))) |l| l.items else &.{};
    }
};
