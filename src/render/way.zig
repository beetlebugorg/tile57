//! What lies in the way of a vessel: along a line, in a strip with a width on each
//! side. The look ahead of an app and the check of a route ask it.
//!
//! `Leg` is one straight piece of the way. The deepest tiles of the chart go through
//! `WaySurface`, which finds each object in the strip, as S-52 PresLib 10.5.9, 10.5.10,
//! and 10.5.12 list them. It takes what the chart has, and not what a view shows: no
//! SCAMIN and no setting of the mariner hides an object.
//!
//! It also paints the ground that it knows into a mask. What is left over at the end
//! is a find too: nobody can say what is there.
const std = @import("std");
const rs = @import("surface.zig");
const tile = @import("tiles").tile;

pub const Kind = enum(c_int) {
    /// Water that is less deep than the safety contour, or that can be.
    shoal = 1,
    /// Land, or a structure that a vessel can not cross, such as a pontoon.
    land = 2,
    /// A rock, a wreck, or another danger that is not deeper than the safety contour.
    danger = 3,
    /// An object that stands or floats in the water, such as a platform or a pile.
    object = 4,
    /// A bridge or a cable over the water that is too low, or whose height is not known.
    overhead = 5,
    /// A buoy, a beacon, or another aid to navigation.
    aid = 6,
    /// An area with a rule or a caution.
    area = 7,
    /// Water that nobody surveyed.
    no_survey = 8,
    /// No chart says what is there.
    no_chart = 9,
    /// Only a chart whose scale is too small for the width of the strip.
    coarse = 10,

    /// The parts of one stretch of such ground are one find, whatever object they are of.
    fn ground(k: Kind) bool {
        return switch (k) {
            .shoal, .no_survey, .no_chart, .coarse => true,
            else => false,
        };
    }
};

pub const Vessel = struct {
    /// Water that is less deep is not safe, in meters.
    safety_contour: f64,
    /// The height over the water, in meters. Null: each bridge and cable is a find.
    height: ?f64 = null,
};

pub const Find = struct {
    kind: Kind,
    /// The first place of it in the strip, in meters along the way.
    along: f64,
    /// The last place.
    until: f64,
    /// The distance of the first place from the line, in meters: more than 0 to starboard.
    beside: f64,
    /// The smallest distance from the line. 0 when the line goes over it.
    near: f64,
    lon: f64,
    lat: f64,
    /// The least depth, or the clearance of an overhead, in meters. For `coarse` the N of
    /// the scale 1:N. NaN when the chart does not say it.
    value: f64 = std.math.nan(f64),
    class: []const u8 = "",
    s57_json: []const u8 = "",
    cell: []const u8 = "",
};

/// The error on the ground of a line of 0.5 mm on the chart. A strip that is narrower on
/// one side than that is finer than the chart.
const LINE_ON_CHART_M = 0.0005;
/// Parts of one object that are nearer than this are one find.
const JOIN_M = 5.0;
/// A line of the chart that only touches the strip is in it.
const EPS = 1e-6;
/// The circle of the world of Web Mercator, in meters.
const WORLD_M = 2 * std.math.pi * 6378137.0;

/// A straight piece of the way, in the plane of Web Mercator, where a line of one course
/// is straight. `ground` gives the meters at its middle latitude, so a piece is short.
pub const Leg = struct {
    /// The start, in the world of Web Mercator: 0 to 1, y down. x can go past 0 and 1.
    from: [2]f64,
    /// The direction, and starboard of it.
    dir: [2]f64,
    /// Meters in one width of the world at the middle latitude.
    ground: f64,
    length: f64,
    port: f64,
    starboard: f64,
    /// How far the strip begins before the start, and ends after the end. At a turn the
    /// outer side has a gap between the strips of two legs, and this fills it.
    before: f64 = 0,
    after: f64 = 0,

    pub fn init(a: [2]f64, b: [2]f64, port: f64, starboard: f64) Leg {
        const d = [2]f64{ b[0] - a[0], b[1] - a[1] };
        const len = @sqrt(d[0] * d[0] + d[1] * d[1]);
        const ground = WORLD_M * cosLat((a[1] + b[1]) / 2);
        return .{
            .from = a,
            .dir = if (len > 0) .{ d[0] / len, d[1] / len } else .{ 0, -1 },
            .ground = ground,
            .length = len * ground,
            .port = port,
            .starboard = starboard,
        };
    }

    /// Meters along the leg, and across it to starboard.
    pub fn toLeg(self: *const Leg, w: [2]f64) [2]f64 {
        const x = (w[0] - self.from[0]) * self.ground;
        const y = (w[1] - self.from[1]) * self.ground;
        return .{ x * self.dir[0] + y * self.dir[1], y * self.dir[0] - x * self.dir[1] };
    }

    pub fn toWorld(self: *const Leg, p: [2]f64) [2]f64 {
        const x = p[0] * self.dir[0] - p[1] * self.dir[1];
        const y = p[0] * self.dir[1] + p[1] * self.dir[0];
        return .{ self.from[0] + x / self.ground, self.from[1] + y / self.ground };
    }

    fn box(self: *const Leg) Box {
        return .{ .x0 = -self.before, .x1 = self.length + self.after, .y0 = -self.port, .y1 = self.starboard };
    }

    /// The box around the strip in the world: west, north, east, south.
    pub fn bounds(self: *const Leg) [4]f64 {
        const b = self.box();
        var out = [4]f64{ std.math.inf(f64), std.math.inf(f64), -std.math.inf(f64), -std.math.inf(f64) };
        for ([_][2]f64{ .{ b.x0, b.y0 }, .{ b.x1, b.y0 }, .{ b.x1, b.y1 }, .{ b.x0, b.y1 } }) |c| {
            const w = self.toWorld(c);
            out = .{ @min(out[0], w[0]), @min(out[1], w[1]), @max(out[2], w[0]), @max(out[3], w[1]) };
        }
        return out;
    }

    /// The square with its corner (x,y) and this side, in the world, can be in the strip.
    pub fn meets(self: *const Leg, x: f64, y: f64, side: f64) bool {
        const b = self.box();
        var lo = [2]f64{ std.math.inf(f64), std.math.inf(f64) };
        var hi = [2]f64{ -std.math.inf(f64), -std.math.inf(f64) };
        for ([_][2]f64{ .{ x, y }, .{ x + side, y }, .{ x + side, y + side }, .{ x, y + side } }) |c| {
            const p = self.toLeg(c);
            for (0..2) |i| {
                lo[i] = @min(lo[i], p[i]);
                hi[i] = @max(hi[i], p[i]);
            }
        }
        return lo[0] <= b.x1 and hi[0] >= b.x0 and lo[1] <= b.y1 and hi[1] >= b.y0;
    }
};

/// The cosine of the latitude of a place in the world of Web Mercator.
fn cosLat(y: f64) f64 {
    return 1 / std.math.cosh(std.math.pi * (1 - 2 * y));
}

pub fn lonLat(w: [2]f64) [2]f64 {
    const x = w[0] - @floor(w[0]);
    return .{ x * 360 - 180, std.math.radiansToDegrees(std.math.atan(std.math.sinh(std.math.pi * (1 - 2 * w[1])))) };
}

/// A point of a way, and the strip of the leg that begins at it.
pub const Point = extern struct {
    lon: f64,
    lat: f64,
    /// How far the vessel can be from the leg on each side, in meters.
    port_m: f64,
    starboard_m: f64,
};

/// The most points of a way, and the widest side of a strip.
pub const MAX_POINTS = 4096;
pub const MAX_SIDE_M = 20_000;

/// The legs of a way, in pieces that are short enough for one scale of Mercator. Null
/// for a way that is no way: a number that is not finite, a pole, a strip with no width,
/// fewer than two points, or two points at one place and no others.
pub const Legs = struct {
    points: []const Point,
    /// The leg, and the piece of it that `next` gives.
    i: usize = 0,
    piece: usize = 0,

    /// 5 miles. At 60 degrees the scale changes by 0.13 % from its middle to its end.
    const PIECE_M = 9260;

    pub fn init(points: []const Point) ?Legs {
        if (points.len < 2 or points.len > MAX_POINTS) return null;
        for (points, 0..) |p, i| {
            if (!(@abs(p.lon) <= tile.MAX_ABS_LON and @abs(p.lat) <= 85)) return null;
            if (i + 1 == points.len) break; // no leg begins at the last one
            if (!(p.port_m > 0 and p.port_m <= MAX_SIDE_M and p.starboard_m > 0 and p.starboard_m <= MAX_SIDE_M)) return null;
        }
        return .{ .points = points };
    }

    /// The ends of a leg in the world. It goes the shorter way around it.
    fn ends(self: *const Legs, i: usize) [2][2]f64 {
        const a = tile.lonLatToWorld(self.points[i].lon, self.points[i].lat);
        var b = tile.lonLatToWorld(self.points[i + 1].lon, self.points[i + 1].lat);
        b[0] -= @round(b[0] - a[0]);
        return .{ a, b };
    }

    /// How far the strip goes on past the turn between two legs, so that the outer side
    /// has no gap. At a sharp turn it is not more than the width.
    fn past(self: *const Legs, i: usize) f64 {
        const a = self.points[i];
        const b = self.points[i + 1];
        const from = self.ends(i);
        const to = self.ends(i + 1);
        const one = std.math.atan2(from[1][1] - from[0][1], from[1][0] - from[0][0]);
        const two = std.math.atan2(to[1][1] - to[0][1], to[1][0] - to[0][0]);
        const turn = @abs(std.math.wrap(two - one, std.math.pi));
        const wide = @max(@max(a.port_m, a.starboard_m), @max(b.port_m, b.starboard_m));
        return wide * @min(1, @tan(@min(turn, std.math.pi / 2.0) / 2));
    }

    pub fn next(self: *Legs) ?Leg {
        while (self.i + 1 < self.points.len) {
            const p = self.points[self.i];
            const e = self.ends(self.i);
            const whole: Leg = .init(e[0], e[1], p.port_m, p.starboard_m);
            if (whole.length <= 0) {
                self.i += 1;
                continue;
            }
            const n = @max(1, @ceil(whole.length / PIECE_M));
            const k: f64 = @floatFromInt(self.piece);
            var leg: Leg = .init(mix(e, k / n), mix(e, (k + 1) / n), p.port_m, p.starboard_m);
            if (self.piece == 0 and self.i > 0) leg.before = self.past(self.i - 1);
            self.piece += 1;
            if (k + 1 >= n) {
                if (self.i + 2 < self.points.len) leg.after = self.past(self.i);
                self.i += 1;
                self.piece = 0;
            }
            return leg;
        }
        return null;
    }

    fn mix(e: [2][2]f64, part: f64) [2]f64 {
        if (part >= 1) return e[1];
        return .{ e[0][0] + (e[1][0] - e[0][0]) * part, e[0][1] + (e[1][1] - e[0][1]) * part };
    }
};

const Box = struct {
    x0: f64,
    x1: f64,
    y0: f64,
    y1: f64,

    fn has(b: Box, p: [2]f64) bool {
        return p[0] >= b.x0 - EPS and p[0] <= b.x1 + EPS and p[1] >= b.y0 - EPS and p[1] <= b.y1 + EPS;
    }

    /// The part of a line in the box (Liang and Barsky), or null.
    fn cut(b: Box, p: [2]f64, q: [2]f64) ?[2][2]f64 {
        const d = [2]f64{ q[0] - p[0], q[1] - p[1] };
        var t0: f64 = 0;
        var t1: f64 = 1;
        for ([_][2]f64{ .{ -d[0], p[0] - b.x0 }, .{ d[0], b.x1 - p[0] }, .{ -d[1], p[1] - b.y0 }, .{ d[1], b.y1 - p[1] } }) |e| {
            if (e[0] == 0) {
                if (e[1] < -EPS) return null;
                continue;
            }
            const t = e[1] / e[0];
            if (e[0] < 0) t0 = @max(t0, t) else t1 = @min(t1, t);
        }
        if (t0 > t1) return null;
        return .{ .{ p[0] + t0 * d[0], p[1] + t0 * d[1] }, .{ p[0] + t1 * d[0], p[1] + t1 * d[1] } };
    }
};

/// The part of an object that is in the strip.
const Reach = struct {
    first: [2]f64 = .{ std.math.inf(f64), 0 },
    until: f64 = -std.math.inf(f64),
    near: f64 = std.math.inf(f64),

    fn any(r: Reach) bool {
        return r.until >= r.first[0];
    }
    fn point(r: *Reach, p: [2]f64) void {
        // Of two first places, the one that is nearer to the line.
        if (p[0] < r.first[0] - EPS or (p[0] <= r.first[0] + EPS and @abs(p[1]) < @abs(r.first[1]))) r.first = p;
        r.until = @max(r.until, p[0]);
        r.near = @min(r.near, @abs(p[1]));
    }
    fn line(r: *Reach, s: [2][2]f64) void {
        r.point(s[0]);
        r.point(s[1]);
        if ((s[0][1] < 0) != (s[1][1] < 0)) r.near = 0;
    }
};

/// The ground of a leg in cells: `known` when a chart says what is there.
const Mask = struct {
    cols: usize,
    rows: usize,
    size: [2]f64,
    box: Box,
    known: std.DynamicBitSetUnmanaged,

    /// A small gap between two areas is no hole in the chart, so a cell is not finer.
    const MIN_M = 5.0;
    const MAX_ROWS = 64;
    const MAX_COLS = 4096;

    fn init(a: std.mem.Allocator, box: Box) !Mask {
        const wide = box.y1 - box.y0;
        const long = box.x1 - box.x0;
        const rows = count(wide, MIN_M, MAX_ROWS);
        const cols = count(long, @max(MIN_M, wide / @as(f64, @floatFromInt(rows))), MAX_COLS);
        return .{
            .cols = cols,
            .rows = rows,
            .size = .{ long / @as(f64, @floatFromInt(cols)), wide / @as(f64, @floatFromInt(rows)) },
            .box = box,
            .known = try .initEmpty(a, cols * rows),
        };
    }

    fn count(length: f64, step: f64, most: usize) usize {
        return @intFromFloat(std.math.clamp(@ceil(length / step), 3, @as(f64, @floatFromInt(most))));
    }

    fn middle(m: *const Mask, col: usize, row: usize) [2]f64 {
        return .{
            m.box.x0 + (@as(f64, @floatFromInt(col)) + 0.5) * m.size[0],
            m.box.y0 + (@as(f64, @floatFromInt(row)) + 0.5) * m.size[1],
        };
    }

    /// Sets the cells with their middle in the rings, by the even-odd rule.
    fn paint(m: *Mask, a: std.mem.Allocator, rings: []const []const [2]f64) !void {
        var turns: std.ArrayList(f64) = .empty;
        defer turns.deinit(a);
        for (0..m.rows) |row| {
            const y = m.middle(0, row)[1];
            turns.clearRetainingCapacity();
            for (rings) |ring| {
                if (ring.len < 3) continue;
                var p = ring[ring.len - 1];
                for (ring) |q| {
                    defer p = q;
                    if ((p[1] > y) == (q[1] > y)) continue;
                    try turns.append(a, p[0] + (q[0] - p[0]) * (y - p[1]) / (q[1] - p[1]));
                }
            }
            std.mem.sort(f64, turns.items, {}, std.sort.asc(f64));
            var i: usize = 0;
            while (i + 1 < turns.items.len) : (i += 2) {
                const from = m.column(turns.items[i]);
                const to = m.column(turns.items[i + 1]);
                if (to > from) m.known.setRangeValue(.{ .start = row * m.cols + from, .end = row * m.cols + to }, true);
            }
        }
    }

    /// The first column with its middle at x or after it.
    fn column(m: *const Mask, x: f64) usize {
        return @intFromFloat(std.math.clamp(@ceil((x - m.box.x0) / m.size[0] - 0.5), 0, @as(f64, @floatFromInt(m.cols))));
    }

    /// The tile rounds each area by itself, so two areas with one border can leave a gap.
    /// A cell with known ground on two opposite sides lies in such a gap.
    fn isKnown(m: *const Mask, col: usize, row: usize) bool {
        const at = row * m.cols + col;
        if (m.known.isSet(at)) return true;
        const along = col > 0 and col + 1 < m.cols and m.known.isSet(at - 1) and m.known.isSet(at + 1);
        const across = row > 0 and row + 1 < m.rows and m.known.isSet(at - m.cols) and m.known.isSet(at + m.cols);
        return along or across;
    }
};

pub const WaySurface = struct {
    /// For the mask and the work of one leg.
    a: std.mem.Allocator,
    /// The finds of all legs, and where their texts go.
    finds: *std.ArrayList(Find),
    keep_in: std.mem.Allocator,
    leg: Leg,
    vessel: Vessel,
    /// The meters of the way before this leg.
    start: f64,
    mask: Mask,
    /// The place of the tile that goes through, in the world, and the size of one unit.
    tile_at: [2]f64 = .{ 0, 0 },
    unit: f64 = 1,
    cur: rs.FeatureMeta = .{},
    /// A surface can not give the error of `endFeature`, so it stays here.
    failed: ?rs.Error = null,

    const vtable = rs.Surface.VTable{
        .beginScene = beginScene,
        .beginFeature = beginFeature,
        .fillArea = fillArea,
        .fillPattern = fillPattern,
        .strokeLine = strokeLine,
        .drawSymbol = drawSymbol,
        .drawSounding = drawSounding,
        .drawText = drawText,
        .endFeature = endFeature,
        .endScene = endScene,
        .pick_area = pickArea,
        .store_complex_run = complexRun,
        .wants_far = wantsFar,
    };

    pub fn init(a: std.mem.Allocator, keep_in: std.mem.Allocator, finds: *std.ArrayList(Find), leg: Leg, vessel: Vessel, start: f64) !WaySurface {
        return .{ .a = a, .finds = finds, .keep_in = keep_in, .leg = leg, .vessel = vessel, .start = start, .mask = try .init(a, leg.box()) };
    }

    pub fn asSurface(self: *WaySurface) rs.Surface {
        return .{ .ptr = self, .vtable = &vtable };
    }

    /// The tile that comes next. `tx` can be past the end of the world, as the leg can.
    pub fn at(self: *WaySurface, z: u8, tx: i64, ty: u32) void {
        const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));
        self.tile_at = .{ @as(f64, @floatFromInt(tx)) / n, @as(f64, @floatFromInt(ty)) / n };
        self.unit = 1 / (n * @as(f64, @floatFromInt(tile.EXTENT)));
    }

    /// Adds the ground that no tile told of. Call it after the last tile.
    pub fn finish(self: *WaySurface) rs.Error!void {
        if (self.failed) |e| return e;
        const m = &self.mask;
        var run: ?Reach = null;
        for (0..m.cols + 1) |col| {
            var here: Reach = .{};
            if (col < m.cols) for (0..m.rows) |row| {
                if (m.isKnown(col, row)) continue;
                const p = m.middle(col, row);
                here.point(.{ p[0] - m.size[0] / 2, if (@abs(p[1]) <= m.size[1] / 2) 0 else p[1] });
                here.until = p[0] + m.size[0] / 2;
            };
            if (here.any()) {
                if (run) |*r| {
                    r.until = here.until;
                    r.near = @min(r.near, here.near);
                } else run = here;
            } else if (run) |r| {
                try self.add(.no_chart, r, std.math.nan(f64), .{});
                run = null;
            }
        }
    }

    // ---- what counts --------------------------------------------------------

    /// The kind of an object by its class, with no look at its depth. Null for each other
    /// object. The table of S-52 PresLib 10.5.9, 10.5.10, and 10.5.12, and what can
    /// be only a line in the water: a pier, a dam, a gate, and a causeway.
    /// Breakers and overfalls (WATTUR) count as an area: they can turn over a small boat.
    pub fn kindOf(class: []const u8) ?Kind {
        const map = std.StaticStringMap(Kind).initComptime(.{
            .{ "DEPARE", .shoal },    .{ "DRGARE", .shoal },    .{ "UNSARE", .no_survey },
            .{ "LNDARE", .land },     .{ "FLODOC", .land },     .{ "HULKES", .land },
            .{ "PONTON", .land },     .{ "SLCONS", .land },     .{ "OBSTRN", .danger },
            .{ "UWTROC", .danger },   .{ "WRECKS", .danger },   .{ "SOUNDG", .danger },
            .{ "MORFAC", .object },   .{ "FSHFAC", .object },   .{ "ICEARE", .object },
            .{ "LOGPON", .object },   .{ "OFSPLF", .object },   .{ "OILBAR", .object },
            .{ "PILPNT", .object },   .{ "PYLONS", .object },   .{ "BRIDGE", .overhead },
            .{ "CBLOHD", .overhead }, .{ "PIPOHD", .overhead }, .{ "CONVYR", .overhead },
            .{ "BCNCAR", .aid },      .{ "BCNISD", .aid },      .{ "BCNLAT", .aid },
            .{ "BCNSAW", .aid },      .{ "BCNSPP", .aid },      .{ "BOYCAR", .aid },
            .{ "BOYINB", .aid },      .{ "BOYISD", .aid },      .{ "BOYLAT", .aid },
            .{ "BOYSAW", .aid },      .{ "BOYSPP", .aid },      .{ "DAYMAR", .aid },
            .{ "LITFLT", .aid },      .{ "LITVES", .aid },      .{ "NEWOBJ", .aid },
            .{ "TSEZNE", .area },     .{ "ISTZNE", .area },     .{ "RESARE", .area },
            .{ "CTNARE", .area },     .{ "OSPARE", .area },     .{ "MIPARE", .area },
            .{ "SPLARE", .area },     .{ "SUBTLN", .area },     .{ "ACHARE", .area },
            .{ "MARCUL", .area },     .{ "DAMCON", .land },     .{ "GATCON", .land },
            .{ "CAUSWY", .land },     .{ "WATTUR", .area },
        });
        return map.get(class);
    }

    const Judged = struct { kind: Kind, value: f64 = std.math.nan(f64) };

    /// What the current object is to the vessel, or null when it is nothing.
    fn judge(self: *const WaySurface, depth: ?f64) ?Judged {
        const m = &self.cur;
        if (m.cancelled or m.overscale or m.safety != null) return null;
        const kind = kindOf(m.class) orelse return null;
        switch (kind) {
            .shoal => {
                // With no depth the ground is not known, and the mask says it.
                const d = depth orelse return null;
                return if (self.shallower(d)) .{ .kind = kind, .value = depthOf(d) } else null;
            },
            .danger => {
                if (std.mem.eql(u8, m.class, "SOUNDG")) {
                    // A sounding that is less deep than the water around it.
                    const d = depth orelse return null;
                    if (self.number("EXPSOU") != 2 or !self.shallower(d)) return null;
                    return .{ .kind = kind, .value = depthOf(d) };
                }
                // With no depth in the tile the object counts, as nobody knows better.
                const d = if (m.danger) |x| x.depth else -std.math.inf(f64);
                if (d > self.vessel.safety_contour) return null;
                return .{ .kind = kind, .value = if (std.math.isFinite(d)) d else std.math.nan(f64) };
            },
            .overhead => {
                // A bridge that opens has a clearance for each of its two states. The
                // smallest one counts, as it can be closed.
                var least = std.math.inf(f64);
                for ([_][]const u8{ "VERCLR", "VERCCL", "VERCSA" }) |name| if (self.number(name)) |v| {
                    least = @min(least, v);
                };
                if (!std.math.isFinite(least)) return .{ .kind = kind };
                if (self.vessel.height) |h| if (least > h) return null;
                return .{ .kind = kind, .value = least };
            },
            .aid => {
                if (std.mem.eql(u8, m.class, "NEWOBJ") and std.ascii.findIgnoreCase(m.s57_json, "virtual aton") == null) return null;
                return .{ .kind = kind };
            },
            else => return .{ .kind = kind },
        }
    }

    /// If a depth of the tile is less than the safety contour. The tile has it with 32
    /// bits, and 1.8 m is then 1.79999995: with 64 bits, all water that begins at the
    /// contour would be less deep than it.
    fn shallower(self: *const WaySurface, d: f64) bool {
        return @as(f32, @floatCast(d)) < @as(f32, @floatCast(self.vessel.safety_contour));
    }

    /// A depth of 32 bits as the chart has it: in centimeters.
    fn depthOf(d: f64) f64 {
        return @round(d * 100) / 100;
    }

    /// A number of the S-57 attributes, which are texts in a JSON object: `"VERCLR":"12.5"`.
    fn number(self: *const WaySurface, name: []const u8) ?f64 {
        const json = self.cur.s57_json;
        var from: usize = 0;
        while (std.mem.indexOfPos(u8, json, from, name)) |i| : (from = i + name.len) {
            if (i == 0 or json[i - 1] != '"') continue;
            const rest = json[i + name.len ..];
            if (!std.mem.startsWith(u8, rest, "\":")) continue;
            const text = std.mem.trimStart(u8, rest[2..], " \"");
            const end = std.mem.indexOfAny(u8, text, "\",} ") orelse text.len;
            const v = std.fmt.parseFloat(f64, text[0..end]) catch return null;
            return if (std.math.isFinite(v)) v else null;
        }
        return null;
    }

    // ---- the finds ----------------------------------------------------------

    const About = struct { class: []const u8 = "", s57_json: []const u8 = "", cell: []const u8 = "" };

    fn about(self: *const WaySurface) About {
        return .{ .class = self.cur.class, .s57_json = self.cur.s57_json, .cell = self.cur.cell_name };
    }

    fn add(self: *WaySurface, kind: Kind, r: Reach, value: f64, of: About) rs.Error!void {
        const from = std.math.clamp(r.first[0], 0, self.leg.length);
        const ll = lonLat(self.leg.toWorld(r.first));
        try join(self.keep_in, self.finds, .{
            .kind = kind,
            .along = self.start + from,
            .until = self.start + std.math.clamp(r.until, from, self.leg.length),
            .beside = r.first[1],
            .near = r.near,
            .lon = ll[0],
            .lat = ll[1],
            .value = value,
            .class = of.class,
            .s57_json = of.s57_json,
            .cell = of.cell,
        });
    }

    fn keep(self: *WaySurface, e: rs.Error!void) void {
        e catch |err| if (self.failed == null) {
            self.failed = err;
        };
    }

    // ---- the shapes of an object --------------------------------------------

    fn place(self: *const WaySurface, p: rs.TilePoint) [2]f64 {
        return self.leg.toLeg(.{
            self.tile_at[0] + @as(f64, @floatFromInt(p.x)) * self.unit,
            self.tile_at[1] + @as(f64, @floatFromInt(p.y)) * self.unit,
        });
    }

    fn area(self: *WaySurface, rings: []const []const rs.TilePoint, depth: ?rs.DepthRange) rs.Error!void {
        const kind = kindOf(self.cur.class) orelse return;
        if (self.cur.cancelled or self.cur.overscale) return;
        const legs = try self.a.alloc([][2]f64, rings.len);
        defer self.a.free(legs);
        var done: usize = 0;
        defer for (legs[0..done]) |l| self.a.free(l);
        for (rings, legs) |ring, *out| {
            out.* = try self.a.alloc([2]f64, ring.len);
            done += 1;
            for (ring, out.*) |p, *q| q.* = self.place(p);
        }
        // The next lines need the part in the strip only.
        const box = self.leg.box();
        var r: Reach = .{};
        for (legs) |ring| {
            if (ring.len < 2) continue;
            var p = ring[ring.len - 1];
            for (ring) |q| {
                if (box.cut(p, q)) |s| r.line(s);
                p = q;
            }
        }
        for ([_]f64{ box.x0, box.x1 }) |x| if (inside(legs, .{ x, 0 })) r.point(.{ x, 0 });
        // An area that has the whole strip in it has each corner, and so the line.
        if (!r.any()) return;

        const ground = switch (kind) {
            .shoal => depth != null,
            .no_survey, .land => true,
            else => false,
        };
        if (ground) {
            try self.mask.paint(self.a, legs);
            // The tile has half of the N of the scale, for the overscale pattern.
            const n = @as(f64, @floatFromInt(self.cur.oscl)) * @import("tiles").band.OVERSCALE_FACTOR;
            if (n * LINE_ON_CHART_M > @min(self.leg.port, self.leg.starboard)) try self.add(.coarse, r, n, .{ .cell = self.cur.cell_name });
        }
        const j = self.judge(if (depth) |d| d.d1 else null) orelse return;
        try self.add(j.kind, r, j.value, self.about());
    }

    fn lines(self: *WaySurface, parts: []const []const rs.TilePoint) rs.Error!void {
        // The line of a depth area is not the water, and the fill says it all.
        const kind = kindOf(self.cur.class) orelse return;
        if (kind == .shoal) return;
        const j = self.judge(null) orelse return;
        const box = self.leg.box();
        var r: Reach = .{};
        for (parts) |part| {
            if (part.len == 0) continue;
            var p = self.place(part[0]);
            for (part[1..]) |point| {
                const q = self.place(point);
                if (box.cut(p, q)) |s| r.line(s);
                p = q;
            }
        }
        if (r.any()) try self.add(j.kind, r, j.value, self.about());
    }

    fn sign(self: *WaySurface, point: rs.TilePoint, depth: ?f64) rs.Error!void {
        const j = self.judge(depth) orelse return;
        const p = self.place(point);
        if (!self.leg.box().has(p)) return;
        var r: Reach = .{};
        r.point(p);
        try self.add(j.kind, r, j.value, self.about());
    }

    fn inside(rings: []const []const [2]f64, at_: [2]f64) bool {
        var in = false;
        for (rings) |ring| {
            if (ring.len < 3) continue;
            var p = ring[ring.len - 1];
            for (ring) |q| {
                defer p = q;
                if ((p[1] > at_[1]) == (q[1] > at_[1])) continue;
                if (at_[0] < p[0] + (q[0] - p[0]) * (at_[1] - p[1]) / (q[1] - p[1])) in = !in;
            }
        }
        return in;
    }

    // ---- the surface --------------------------------------------------------

    fn sp(ctx: *anyopaque) *WaySurface {
        return @ptrCast(@alignCast(ctx));
    }
    fn beginFeature(ctx: *anyopaque, meta: *const rs.FeatureMeta) rs.Error!void {
        sp(ctx).cur = meta.*;
    }
    fn fillArea(ctx: *anyopaque, _: rs.ColorToken, rings: []const []const rs.TilePoint, depth: ?rs.DepthRange) rs.Error!void {
        sp(ctx).keep(sp(ctx).area(rings, depth));
    }
    fn fillPattern(ctx: *anyopaque, _: rs.SymbolName, rings: []const []const rs.TilePoint) rs.Error!void {
        sp(ctx).keep(sp(ctx).area(rings, null));
    }
    fn pickArea(ctx: *anyopaque, rings: []const []const rs.TilePoint) rs.Error!void {
        sp(ctx).keep(sp(ctx).area(rings, null));
    }
    fn strokeLine(ctx: *anyopaque, _: rs.ColorToken, _: f64, _: rs.Dash, parts: []const []const rs.TilePoint, _: ?f64) rs.Error!void {
        sp(ctx).keep(sp(ctx).lines(parts));
    }
    fn complexRun(ctx: *anyopaque, _: []const u8, _: rs.ColorToken, _: f64, _: f64, run: []const rs.TilePoint) rs.Error!void {
        sp(ctx).keep(sp(ctx).lines(&.{run}));
    }
    fn drawSymbol(ctx: *anyopaque, _: rs.SymbolName, point: rs.TilePoint, _: f64, _: f64, _: bool, placement: rs.SymbolPlacement, _: ?f64) rs.Error!void {
        if (placement == .point) sp(ctx).keep(sp(ctx).sign(point, null));
    }
    fn drawSounding(ctx: *anyopaque, depth_m: f64, _: bool, _: bool, point: rs.TilePoint) rs.Error!void {
        sp(ctx).keep(sp(ctx).sign(point, depth_m));
    }
    fn wantsFar(_: *anyopaque) bool {
        return true;
    }
    fn beginScene(_: *anyopaque, _: u8) rs.Error!void {}
    fn drawText(_: *anyopaque, _: []const u8, _: *const rs.TextStyle, _: rs.TilePoint) rs.Error!void {}
    fn endFeature(_: *anyopaque) rs.Error!void {}
    fn endScene(_: *anyopaque, out: std.mem.Allocator) rs.Error![]u8 {
        return out.alloc(u8, 0);
    }
};

/// Adds a find, or makes the one longer that it is a part of: an object comes in a piece
/// for each tile, and with a line, a fill, and a sign. The texts are copies in `a`.
pub fn join(a: std.mem.Allocator, finds: *std.ArrayList(Find), new: Find) error{OutOfMemory}!void {
    var n = new;
    // True while the texts are those of the new one, and no copies.
    var loan = true;
    // One that closes the gap between two others joins them, so it goes on looking.
    var i: usize = 0;
    var mine: ?usize = null;
    while (i < finds.items.len) {
        const f = finds.items[i];
        const same = f.kind == n.kind and (f.kind.ground() or (std.mem.eql(u8, f.class, n.class) and std.mem.eql(u8, f.s57_json, n.s57_json)));
        if (!same or n.along > f.until + JOIN_M or f.along > n.until + JOIN_M) {
            i += 1;
            continue;
        }
        const newer = n.along < f.along or (n.along == f.along and @abs(n.beside) < @abs(f.beside));
        if (!newer) loan = false;
        var both = if (newer) n else f;
        both.until = @max(n.until, f.until);
        both.near = @min(n.near, f.near);
        // The least depth and the lowest bridge, and the coarsest chart. NaN is not known.
        both.value = if (std.math.isNan(n.value)) f.value else if (std.math.isNan(f.value)) n.value else if (f.kind == .coarse) @max(n.value, f.value) else @min(n.value, f.value);
        n = both;
        if (mine) |k| {
            finds.items[k] = n;
            _ = finds.orderedRemove(i);
        } else {
            finds.items[i] = n;
            mine = i;
            i += 1;
        }
    }
    if (mine) |k| {
        if (loan) finds.items[k] = try owned(a, n);
        return;
    }
    try finds.append(a, try owned(a, n));
}

fn owned(a: std.mem.Allocator, f: Find) !Find {
    var o = f;
    o.class = try a.dupe(u8, f.class);
    o.s57_json = try a.dupe(u8, f.s57_json);
    o.cell = try a.dupe(u8, f.cell);
    return o;
}

pub fn before(_: void, a: Find, b: Find) bool {
    if (a.along != b.along) return a.along < b.along;
    return a.near < b.near;
}

// ---- tests ------------------------------------------------------------------

const testing = std.testing;

/// A leg of 1000 m to the north at the equator, 100 m wide on each side, in one tile
/// whose corner is 2000 m west and 2000 m north of the start. One unit is one meter.
const Try = struct {
    arena: std.heap.ArenaAllocator,
    finds: std.ArrayList(Find) = .empty,
    s: WaySurface,

    fn init(x: *Try, vessel: Vessel) !void {
        x.* = .{ .arena = .init(testing.allocator), .s = undefined };
        const a = x.arena.allocator();
        const leg: Leg = .init(.{ 0.5, 0.5 }, .{ 0.5, 0.5 - 1000.0 / WORLD_M }, 100, 100);
        x.s = try .init(a, a, &x.finds, leg, vessel, 0);
        x.s.unit = 1 / x.s.leg.ground;
        x.s.tile_at = .{ 0.5 - 2000 * x.s.unit, 0.5 - 2000 * x.s.unit };
    }
    fn deinit(x: *Try) void {
        x.arena.deinit();
    }
    /// A place in meters: along the leg, and to starboard.
    fn p(along: i32, beside: i32) rs.TilePoint {
        return .{ .x = 2000 + beside, .y = 2000 - along };
    }
    fn rect(from: i32, to: i32, port: i32, starboard: i32) [4]rs.TilePoint {
        return .{ p(from, port), p(from, starboard), p(to, starboard), p(to, port) };
    }
    fn feature(x: *Try, meta: rs.FeatureMeta) !rs.Surface {
        const s = x.s.asSurface();
        try s.beginFeature(&meta);
        return s;
    }
    fn water(x: *Try, ring: [4]rs.TilePoint, d1: f32) !void {
        const s = try x.feature(.{ .class = "DEPARE" });
        try s.fillArea("DEPDW", &.{&ring}, .{ .d1 = d1, .d2 = d1 + 5 });
    }
    fn done(x: *Try) ![]Find {
        try x.s.finish();
        std.mem.sort(Find, x.finds.items, {}, before);
        return x.finds.items;
    }
};

test "deep water along the whole way is no find, and a way with no chart is one" {
    var x: Try = undefined;
    try x.init(.{ .safety_contour = 5 });
    defer x.deinit();
    // Two areas with a gap of one meter between them, as the rounding of a tile gives.
    try x.water(Try.rect(-50, 500, -200, 200), 10);
    try x.water(Try.rect(501, 1100, -200, 200), 20);
    try testing.expectEqual(0, (try x.done()).len);

    var y: Try = undefined;
    try y.init(.{ .safety_contour = 5 });
    defer y.deinit();
    try y.water(Try.rect(-50, 600, -200, 200), 10);
    const f = try y.done();
    try testing.expectEqual(1, f.len);
    try testing.expectEqual(Kind.no_chart, f[0].kind);
    try testing.expectApproxEqAbs(600, f[0].along, 10);
    try testing.expectApproxEqAbs(1000, f[0].until, 1);
    try testing.expectEqual(0, f[0].near);
}

test "shallow water: where it begins, on which side, how near, and its least depth" {
    var x: Try = undefined;
    try x.init(.{ .safety_contour = 5 });
    defer x.deinit();
    try x.water(Try.rect(-50, 1100, -200, 200), 10);
    // To starboard, 60 m off, and then with a piece that comes to 20 m of the line.
    try x.water(Try.rect(300, 400, 60, 200), 3);
    try x.water(Try.rect(400, 500, 20, 200), 2);
    // 150 m to port, so out of the strip. And a depth of the contour itself is safe.
    try x.water(Try.rect(700, 800, -200, -150), 0);
    try x.water(Try.rect(850, 900, -50, 50), 5);
    const f = try x.done();
    try testing.expectEqual(1, f.len);
    try testing.expectEqual(Kind.shoal, f[0].kind);
    try testing.expectApproxEqAbs(300, f[0].along, 1);
    try testing.expectApproxEqAbs(500, f[0].until, 1);
    try testing.expectApproxEqAbs(60, f[0].beside, 1);
    try testing.expectApproxEqAbs(20, f[0].near, 1);
    try testing.expectEqual(2, f[0].value);
    try testing.expectApproxEqAbs(300.0 / 111319.5, f[0].lat, 1e-4);
    try testing.expect(f[0].lon > 0);
}

test "a danger counts up to the safety contour, and one with no depth counts always" {
    var x: Try = undefined;
    try x.init(.{ .safety_contour = 5 });
    defer x.deinit();
    try x.water(Try.rect(-50, 1100, -200, 200), 10);
    for ([_]?f64{ 1.2, 5, 5.1, null }, 1..) |depth, i| {
        const s = try x.feature(.{ .class = "UWTROC", .danger = if (depth) |d| .{ .depth = d } else null });
        try s.drawSymbol("DANGER01", Try.p(@intCast(i * 200), -30), 0, 1, false, .point, depth);
    }
    // The same rock again, from the tile beside it.
    const again = try x.feature(.{ .class = "UWTROC", .danger = .{ .depth = 1.2 } });
    try again.drawSymbol("DANGER01", Try.p(200, -30), 0, 1, false, .point, 1.2);
    const f = try x.done();
    try testing.expectEqual(3, f.len);
    for ([_]f64{ 200, 400, 800 }, f) |along, one| {
        try testing.expectEqual(Kind.danger, one.kind);
        try testing.expectApproxEqAbs(along, one.along, 1);
        try testing.expectApproxEqAbs(-30, one.beside, 1);
    }
    try testing.expect(std.math.isNan(f[2].value));
}

test "a sounding counts only as a lone one that is less deep than its area" {
    var x: Try = undefined;
    try x.init(.{ .safety_contour = 5 });
    defer x.deinit();
    try x.water(Try.rect(-50, 1100, -200, 200), 10);
    var s = try x.feature(.{ .class = "SOUNDG" });
    try s.drawSounding(2, false, false, Try.p(100, 0));
    s = try x.feature(.{ .class = "SOUNDG", .s57_json = "{\"EXPSOU\":\"2\"}" });
    try s.drawSounding(7, false, false, Try.p(200, 0));
    try s.drawSounding(2, false, false, Try.p(300, 0));
    const f = try x.done();
    try testing.expectEqual(1, f.len);
    try testing.expectEqual(Kind.danger, f[0].kind);
    try testing.expectApproxEqAbs(300, f[0].along, 1);
}

test "a bridge counts when it is too low, and when nobody says its height" {
    const Case = struct { json: []const u8, height: ?f64, finds: usize };
    for ([_]Case{
        .{ .json = "{\"VERCLR\":\"12.5\"}", .height = 15, .finds = 1 },
        .{ .json = "{\"VERCLR\":\"12.5\"}", .height = 12.5, .finds = 1 },
        .{ .json = "{\"VERCLR\":\"12.5\"}", .height = 10, .finds = 0 },
        .{ .json = "{\"VERCLR\":\"12.5\"}", .height = null, .finds = 1 },
        .{ .json = "{\"VERCOP\":\"40\",\"VERCCL\":\"3\"}", .height = 10, .finds = 1 },
        .{ .json = "", .height = 10, .finds = 1 },
    }) |c| {
        var x: Try = undefined;
        try x.init(.{ .safety_contour = 5, .height = c.height });
        defer x.deinit();
        try x.water(Try.rect(-50, 1100, -200, 200), 10);
        const s = try x.feature(.{ .class = "BRIDGE", .s57_json = c.json });
        try s.strokeLine("CHGRD", 1, .solid, &.{&.{ Try.p(500, -300), Try.p(500, 300) }}, null);
        const f = try x.done();
        try testing.expectEqual(c.finds, f.len);
        if (f.len == 0) continue;
        try testing.expectEqual(Kind.overhead, f[0].kind);
        try testing.expectApproxEqAbs(500, f[0].along, 1);
        try testing.expectEqual(0, f[0].near);
    }
}

test "land, an area with a rule, water with no survey, and a chart that is too coarse" {
    var x: Try = undefined;
    try x.init(.{ .safety_contour = 5 });
    defer x.deinit();
    try x.water(Try.rect(-50, 600, -200, 200), 10);
    var s = try x.feature(.{ .class = "LNDARE", .cell_name = "A" });
    try s.fillArea("LANDA", &.{&Try.rect(100, 150, 50, 200)}, null);
    s = try x.feature(.{ .class = "RESARE" });
    try s.strokeLine("CHMGD", 1, .dashed, &.{&Try.rect(200, 300, -300, 300)}, null);
    s = try x.feature(.{ .class = "UNSARE" });
    try s.fillArea("NODTA", &.{&Try.rect(600, 800, -200, 200)}, null);
    // 1:400,000: half a millimeter on it is 200 m.
    s = try x.feature(.{ .class = "DEPARE", .oscl = 200_000 });
    try s.fillArea("DEPDW", &.{&Try.rect(800, 1100, -200, 200)}, .{ .d1 = 50, .d2 = 100 });
    // Nothing of these: a building, a chart that its producer withdrew.
    s = try x.feature(.{ .class = "BUISGL" });
    try s.drawSymbol("BUISGL01", Try.p(400, 0), 0, 1, false, .point, null);
    s = try x.feature(.{ .class = "LNDARE", .cancelled = true });
    try s.fillArea("LANDA", &.{&Try.rect(400, 450, -200, 200)}, null);
    const f = try x.done();
    try testing.expectEqual(4, f.len);
    for ([_]Kind{ .land, .area, .no_survey, .coarse }, [_]f64{ 100, 200, 600, 800 }, f) |kind, along, one| {
        try testing.expectEqual(kind, one.kind);
        try testing.expectApproxEqAbs(along, one.along, 6);
    }
    try testing.expectEqual(400_000, f[3].value);
    try testing.expectEqualStrings("A", f[0].cell);
}

test "an error in a tile is not lost" {
    var x: Try = undefined;
    try x.init(.{ .safety_contour = 5 });
    defer x.deinit();
    var small: [16]u8 = undefined;
    var none: std.heap.FixedBufferAllocator = .init(&small);
    x.s.a = none.allocator();
    try x.water(Try.rect(-50, 1100, -200, 200), 10);
    try testing.expectError(error.OutOfMemory, x.s.finish());
}

test "a long leg goes in pieces, the short way around the world, and fills the outer side of a turn" {
    const side: Point = .{ .lon = 0, .lat = 0, .port_m = 50, .starboard_m = 80 };
    var points = [_]Point{ side, side, side };
    // 60 miles to the east over the 180th meridian, then to the north.
    points[0].lon = 179.5;
    points[1].lon = -179.5;
    points[2].lon = -179.5;
    points[2].lat = 0.05;
    var legs = Legs.init(&points).?;
    var n: usize = 0;
    var length: f64 = 0;
    var last: Leg = undefined;
    while (legs.next()) |leg| : (n += 1) {
        try testing.expect(leg.length <= Legs.PIECE_M + 1);
        if (n > 0) {
            const end = last.toWorld(.{ last.length, 0 });
            // The leg after the meridian can begin at the other end of the world.
            const x = leg.from[0] - end[0];
            try testing.expectApproxEqAbs(@as(f64, 0), std.math.hypot(x - @round(x), leg.from[1] - end[1]) * WORLD_M, 0.01);
        }
        // Only the turn has more, and 80 m at a right angle.
        try testing.expectApproxEqAbs(@as(f64, if (n == 12) 80 else 0), leg.after, 0.1);
        try testing.expectApproxEqAbs(@as(f64, if (n == 13) 80 else 0), leg.before, 0.1);
        length += leg.length;
        last = leg;
    }
    try testing.expectEqual(14, n);
    try testing.expectApproxEqAbs(1.05 * WORLD_M / 360.0, length, 1);

    for ([_]Point{
        .{ .lon = std.math.nan(f64), .lat = 0, .port_m = 50, .starboard_m = 50 },
        .{ .lon = 0, .lat = 89, .port_m = 50, .starboard_m = 50 },
        .{ .lon = 0, .lat = 0, .port_m = 0, .starboard_m = 50 },
        .{ .lon = 0, .lat = 0, .port_m = 50, .starboard_m = std.math.inf(f64) },
    }) |bad| try testing.expect(Legs.init(&.{ bad, side }) == null);
    try testing.expect(Legs.init(&.{side}) == null);
    // Two points at one place have no leg between them.
    var still = Legs.init(&.{ side, side }).?;
    try testing.expect(still.next() == null);
}
