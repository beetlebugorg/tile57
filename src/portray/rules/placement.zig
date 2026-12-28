//! Coincident point labels are ordered by their position in a portrayal pass.
//! A mixed pass must keep a dependent light and its neighbours on one engine.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const c = @import("common.zig");
const lights = @import("lights.zig");

/// Same XY test as the host's point association. Sorting by longitude
/// gives a short candidate range while retaining original IDs for order.
const Point = struct {
    x: f64,
    y: f64,
    id: usize,
    fn before(_: void, a: Point, b: Point) bool {
        return a.x < b.x;
    }
};
const eps = 1e-7;

pub fn readsNames(code: []const u8) bool {
    return flare(code) or c.eq(code, "LightSectored");
}
fn flare(code: []const u8) bool {
    return c.oneOf(code, &.{ "LightAllAround", "LightAirObstruction", "LightFogDetector" });
}

const Neighbours = struct {
    rest: []const Point = &.{},
    id: usize = 0,
    x: f64 = 0,
    y: f64 = 0,

    fn next(self: *Neighbours) ?usize {
        while (self.rest.len != 0) {
            const q = self.rest[0];
            if (q.x - self.x > eps) return null;
            self.rest = self.rest[1..];
            if (q.id != self.id and @abs(q.x - self.x) <= eps and @abs(q.y - self.y) <= eps) return q.id;
        }
        return null;
    }
};

pub const Index = struct {
    points: []Point = &.{},

    pub fn init(a: std.mem.Allocator, rows: anytype) !Index {
        if (comptime !@hasField(@TypeOf(rows[0]), "points")) return .{};
        var n: usize = 0;
        var needed = false;
        for (rows) |row| {
            if (row.points.len == 0) continue;
            n += 1;
            needed = needed or readsNames(row.code);
        }
        if (!needed or n < 2) return .{};
        const pts = try a.alloc(Point, n);
        errdefer a.free(pts);
        var cursor: usize = 0;
        for (rows, 0..) |row, id| {
            if (row.points.len == 0) continue;
            const p = row.points[0];
            if (!std.math.isFinite(p[0]) or !std.math.isFinite(p[1])) return error.InvalidGeometry;
            pts[cursor] = .{ .x = p[0], .y = p[1], .id = id };
            cursor += 1;
        }
        std.mem.sortUnstable(Point, pts, {}, Point.before);
        return .{ .points = pts };
    }

    pub fn deinit(self: Index, a: std.mem.Allocator) void {
        a.free(self.points);
    }

    fn at(self: Index, rows: anytype, id: usize) Neighbours {
        const row = rows[id];
        if (comptime !@hasField(@TypeOf(row), "points")) return .{};
        if (self.points.len == 0 or row.points.len == 0 or !readsNames(row.code)) return .{};
        const xy = row.points[0];
        var lo: usize = 0;
        var hi: usize = self.points.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (xy[0] - self.points[mid].x > eps) lo = mid + 1 else hi = mid;
        }
        return .{ .rest = self.points[lo..], .id = id, .x = xy[0], .y = xy[1] };
    }

    const most_peers = 1000;

    pub fn placement(self: Index, rows: anytype, id: usize, previous: []const []const u8, most: ?usize) ?lights.Placement {
        var peers = self.at(rows, id);
        var result = lights.Placement{};
        var n: usize = 0;
        while (peers.next()) |other| {
            n += 1;
            // The reference host returns at most 64 point associations, so a
            // pass next to it takes no place with more.
            if (most) |m| if (n > m) return null;
            // A chart has a few objects at one place. A damaged one can have
            // thousands, and each would ask all the others.
            if (n > most_peers) break;
            if (other < id) result.prior_labels += std.mem.count(u8, previous[other], "TextInstruction:");
            if (flare(rows[other].code)) result.another_flare = true;
        }
        return result;
    }

    /// A reference rule cannot see text emitted by a skipped native rule.
    /// Propagate fallback through dependent positions, including overlapping
    /// neighbourhoods where p is near q and q near r, but p is not near r.
    pub fn keepTogether(self: Index, rows: anytype, results: [][]const u8) usize {
        if (self.points.len == 0) return 0;
        var removed: usize = 0;
        while (true) {
            const before = removed;
            for (rows, 0..) |row, i| {
                if (!readsNames(row.code)) continue;
                var peers = self.at(rows, i);
                if (results[i].len != 0) {
                    while (peers.next()) |j| {
                        if (results[j].len == 0) {
                            results[i] = "";
                            removed += 1;
                            break;
                        }
                    }
                    if (results[i].len != 0) continue;
                    peers = self.at(rows, i);
                }
                while (peers.next()) |j| if (results[j].len != 0) {
                    results[j] = "";
                    removed += 1;
                };
            }
            if (before == removed) return removed;
        }
    }
};
