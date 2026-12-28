//! Where the sign of an area goes when a finer chart covers its middle.
//!
//! A bake puts the sign and the name of an area at one point, the middle of the
//! area in that chart. A chart in a compositor shows only a part of its ground,
//! and the middle can lie under another chart. Without this file, the part that is
//! still seen is a border that does not say what it forbids.
//!
//! S-52 PresLib e4.0.0 Part I §8.4 and §8.5.1, and S-100 9-12.3.1.6, ask for a
//! sign in each part of an area that is seen. So for each area of the list in the
//! archive (coverage.signs), `Signs` finds the middle of each part, and `Move` puts
//! the sign there. It takes the finished features from the tile of the old place:
//! the color, the text, the scale minimum, and the data of a tap are the same.
//!
//! The number of a depth contour, and the name of another line, are the same: each
//! stretch that is seen has one.
//!
//! The search runs for one chart and one map of the partition, when they are first
//! in a tile. A library has thousands of charts, and a session shows a few of them.

const std = @import("std");
const geometry = @import("geometry");
const tiles = @import("tiles");
const coverage = @import("coverage");
const s57 = @import("s57");
const viewsigns = @import("viewsigns.zig");
const mvt = tiles.mvt;
const tile = tiles.tile;
const pmtiles = tiles.pmtiles;
const sign_fit = coverage.sign_fit;
const Pt = geometry.plane.Pt;
const Partition = geometry.partition.Partition;

/// A part of an area that is narrower than this on the paper chart gets no sign.
/// Two charts that meet do not end an area at the same metre, and such a strip
/// would get a sign beside the sign of the other chart.
const NARROW_M: f64 = 0.001;

/// The metres of one unit of latitude (1e-7 degrees).
const METRES: f64 = 1e-7 * 60 * 1852;

/// One turn of the world, in units of longitude. An area over the 180th meridian goes
/// on past 180 degrees, and the partition does not: it has such ground at both ends.
const TURN: i64 = 3_600_000_000;

pub const Move = struct {
    /// The index of the object in its chart.
    object: u32,
    /// The old and the new place, in the world of web-mercator from 0 to 1.
    from: [2]f64,
    to: [2]f64,
    /// The part of the area that has the sign. Empty for a line.
    part: []const []const s57.LonLat,
    at: s57.LonLat,
    /// True for the old place of a sign that is still seen, but is no longer the
    /// middle of its part. The sign there goes.
    gone: bool = false,
    /// True when the sign lies in its part at the scale of the view, so it needs no
    /// scale from which it does (viewsigns.zig).
    fits: bool = false,

    fn tileOf(p: [2]f64, z: u8) [2]u32 {
        const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));
        return .{ @intFromFloat(std.math.clamp(@floor(p[0] * n), 0, n - 1)), @intFromFloat(std.math.clamp(@floor(p[1] * n), 0, n - 1)) };
    }

    fn pixel(p: [2]f64, z: u8, t: [2]u32) [2]f64 {
        const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));
        var x = p[0] * n - @as(f64, @floatFromInt(t[0]));
        // The first and the last column of tiles are neighbors.
        if (x < -0.5) x += n else if (x > 1.5) x -= n;
        return .{ x * tile.EXTENT, (p[1] * n - @as(f64, @floatFromInt(t[1]))) * tile.EXTENT };
    }

    /// The tile that has the sign in the archive of the chart.
    pub fn source(m: Move, z: u8) [2]u32 {
        return tileOf(m.from, z);
    }

    /// The tile of the new place.
    pub fn target(m: Move, z: u8) [2]u32 {
        return tileOf(m.to, z);
    }

    /// True when the tile has the sign. A sign that stays can be on the edge of two
    /// tiles, and it is then in both.
    pub fn isIn(m: Move, z: u8, tx: u32, ty: u32) bool {
        if (m.stays()) {
            const p = pixel(m.from, z, .{ tx, ty });
            const near = tile.EXTENT / 8;
            return p[0] >= -near and p[0] <= tile.EXTENT + near and p[1] >= -near and p[1] <= tile.EXTENT + near;
        }
        const t = tileOf(m.to, z);
        return t[0] == tx and t[1] == ty;
    }

    /// True for a sign at its old place, in an area of which a part is covered. It
    /// has only its scales anew, or it goes.
    pub fn stays(m: Move) bool {
        return m.from[0] == m.to[0] and m.from[1] == m.to[1];
    }

    /// True for a feature of this sign. `feat` is from the tile `t`. `slack` is
    /// the largest distance in tile units at which it is at the old place: a tile
    /// that is scaled up from an ancestor has coarser points.
    pub fn has(m: Move, feat: anytype, z: u8, t: [2]u32, slack: f64) bool {
        if (feat.geom_type != .point) return false;
        // Two areas can have one middle, so the place alone does not say which it is.
        const mine = for (feat.properties) |p| {
            if (std.mem.eql(u8, p.key, "object")) break number(p.value) == @as(f64, @floatFromInt(m.object));
        } else false;
        if (!mine) return false;
        const old = pixel(m.from, z, t);
        return for (feat.parts) |part| {
            if (part.len == 0) continue;
            const dx = @as(f64, @floatFromInt(part[0].x)) - old[0];
            const dy = @as(f64, @floatFromInt(part[0].y)) - old[1];
            if (@abs(dx) <= slack and @abs(dy) <= slack) break true;
        } else false;
    }

    /// A feature of this sign at its new place. `gate_lat` is the latitude of the
    /// tile, for the zoom of a scale.
    pub fn moved(m: Move, a: std.mem.Allocator, feat: anytype, z: u8, gate_lat: f64) !mvt.Feature {
        const new = pixel(m.to, z, tileOf(m.to, z));
        const pts = try a.alloc(mvt.Point, 1);
        pts[0] = .{ .x = @intFromFloat(@round(new[0])), .y = @intFromFloat(@round(new[1])) };
        const parts = try a.alloc([]const mvt.Point, 1);
        parts[0] = pts;
        return .{ .geom_type = .point, .parts = parts, .properties = try m.scales(a, feat.properties, gate_lat) };
    }

    /// The properties with the scales from which an offset sign lies in this part.
    /// Those of the bake are for the whole area.
    pub fn scales(m: Move, a: std.mem.Allocator, props: []mvt.Prop, gate_lat: f64) ![]mvt.Prop {
        var name: []const u8 = "";
        var rotation: f64 = 0;
        var turns = false;
        for (props) |p| {
            if (std.mem.eql(u8, p.key, "symbol_name")) name = if (p.value == .string) p.value.string else "";
            if (std.mem.eql(u8, p.key, "rotation_deg")) rotation = number(p.value);
            if (std.mem.eql(u8, p.key, "rot_north")) turns = number(p.value) != 0;
        }
        if (m.part.len == 0 or !sign_fit.isOffset(name)) return props;
        const fit: sign_fit.Fit = if (m.fits) .{} else sign_fit.fitOf(m.part, m.at, name, rotation, turns);
        var next = std.ArrayList(mvt.Prop).empty;
        for (props) |p| {
            const old = for ([_][]const u8{ "fit_scale", "fit_scale_turned", "fz", "fzt" }) |k| {
                if (std.mem.eql(u8, p.key, k)) break true;
            } else false;
            if (!old) try next.append(a, p);
        }
        if (fit.north_up) |n| try next.appendSlice(a, &.{
            .{ .key = "fit_scale", .value = .{ .int = n } },
            .{ .key = "fz", .value = .{ .float = sign_fit.zoomOf(n, gate_lat) } },
        });
        if (fit.turned) |n| try next.appendSlice(a, &.{
            .{ .key = "fit_scale_turned", .value = .{ .int = n } },
            .{ .key = "fzt", .value = .{ .float = sign_fit.zoomOf(n, gate_lat) } },
        });
        return next.items;
    }

    pub fn number(v: mvt.Value) f64 {
        return switch (v) {
            .int => |n| @floatFromInt(n),
            .uint => |n| @floatFromInt(n),
            .float => |n| n,
            .double => |n| n,
            else => 0,
        };
    }
};

/// The signs of a set of charts. Any thread can ask.
pub const Signs = struct {
    part: *const Partition,
    readers: []const *pmtiles.Reader,
    /// The box of the coverage of each chart.
    boxes: []const [4]i64,
    /// The charts by the degree of longitude, so that a search does not look at
    /// each chart of the library.
    columns: []const []const u32,
    charts: []Chart,
    /// The memory of the moves. Only under `lock`.
    arena: std.heap.ArenaAllocator,
    lock: pmtiles.Lock = .{},

    const Chart = struct {
        /// A bit for each map of the partition whose moves are there. There are no more
        /// maps than steps of the scale, or zooms, so 32 bits are enough, and wasm32 has
        /// no wider atomic.
        ready: std.atomic.Value(u32) = .init(0),
        /// The moves for each map, in the order of the partition.
        moves: [][]const Move = &.{},
        /// Each area with a sign, for a view of a part of it (viewsigns.zig).
        areas: ?[]const viewsigns.Area = null,
        /// One thread searches a chart, and others search their own.
        lock: pmtiles.Lock = .{},
    };

    const COLUMNS = 361;

    fn column(x: i64) usize {
        return @intCast(std.math.clamp(@divFloor(x, 10_000_000) + 180, 0, COLUMNS - 1));
    }

    /// `a` keeps the tables, and `gpa` the moves. `part`, `readers`, and `boxes`
    /// must stay until `deinit`.
    pub fn init(a: std.mem.Allocator, gpa: std.mem.Allocator, part: *const Partition, readers: []const *pmtiles.Reader, boxes: []const [4]i64) !Signs {
        const lists = try a.alloc(std.ArrayList(u32), COLUMNS);
        for (lists) |*l| l.* = .empty;
        for (boxes, 0..) |b, i| {
            if (b[0] > b[2]) continue;
            for (column(b[0])..column(b[2]) + 1) |x| try lists[x].append(a, @intCast(i));
        }
        const columns = try a.alloc([]const u32, COLUMNS);
        for (lists, columns) |l, *c| c.* = l.items;
        const charts = try a.alloc(Chart, readers.len);
        for (charts) |*c| c.* = .{};
        return .{ .part = part, .readers = readers, .boxes = boxes, .columns = columns, .charts = charts, .arena = .init(gpa) };
    }

    pub fn deinit(self: *Signs) void {
        self.arena.deinit();
    }

    /// The moves of chart `ci` at a tier of the partition.
    pub fn of(self: *Signs, ci: usize, tier: u8) ![]const Move {
        const map = self.part.mapForZoom(tier) orelse return &.{};
        const first = for (self.part.maps, 0..) |*m, i| {
            if (m == map) break i;
        } else return &.{};
        if (first >= 32) return &.{};
        const bit = @as(u32, 1) << @intCast(first);
        const chart = &self.charts[ci];
        if (chart.ready.load(.acquire) & bit == 0) {
            chart.lock.lock();
            defer chart.lock.unlock();
            if (chart.ready.load(.monotonic) & bit == 0) {
                const moves = try self.find(ci, first);
                if (chart.moves.len == 0) {
                    self.lock.lock();
                    defer self.lock.unlock();
                    chart.moves = try self.arena.allocator().alloc([]const Move, self.part.maps.len);
                }
                chart.moves[first] = moves;
                _ = chart.ready.fetchOr(bit, .release);
            }
        }
        return chart.moves[first];
    }

    /// The areas of chart `ci` that have a sign.
    pub fn areasOf(self: *Signs, ci: usize) ![]const viewsigns.Area {
        const chart = &self.charts[ci];
        chart.lock.lock();
        defer chart.lock.unlock();
        if (chart.areas) |l| return l;
        self.lock.lock();
        defer self.lock.unlock();
        const a = self.arena.allocator();
        const signs: []const coverage.signs.AreaSign = self.list(a, ci) catch |e| switch (e) {
            error.OutOfMemory => return e,
            else => if (self.readers[ci].maker != null) return e else &.{},
        };
        chart.areas = try viewsigns.Area.list(a, signs);
        return chart.areas.?;
    }

    /// The charts that can cover chart `ci` and whose box overlaps `b`. A chart of a
    /// smaller scale never takes ground from it.
    fn near(self: *const Signs, a: std.mem.Allocator, ci: usize, b: [4]i64) ![]const u32 {
        var out = std.ArrayList(u32).empty;
        if (b[0] > b[2]) return out.items;
        for (turnsOf(b[2])) |turn| {
            const c = [4]i64{ b[0] - turn, b[1], b[2] - turn, b[3] };
            for (column(c[0])..column(c[2]) + 1) |x| for (self.columns[x]) |cj| {
                const o = self.boxes[cj];
                if (cj == ci or self.part.cells[cj].cscl > self.part.cells[ci].cscl or !(c[0] < o[2] and o[0] < c[2] and c[1] < o[3] and o[1] < c[3])) continue;
                // A wide chart is in more columns: take it in the first common one.
                if (x != @max(column(c[0]), column(o[0]))) continue;
                // A chart over the 180th meridian is there in both turns.
                if (turn != 0 and std.mem.indexOfScalar(u32, out.items, cj) != null) continue;
                try out.append(a, cj);
            };
        }
        return out.items;
    }

    /// The moves of chart `ci` at the zooms of map `first`.
    fn find(self: *Signs, ci: usize, first: usize) ![]const Move {
        const part = self.part;
        var scratch = std.heap.ArenaAllocator.init(self.arena.child_allocator);
        defer scratch.deinit();
        const sa = scratch.allocator();
        const areas = self.list(sa, ci) catch |e| switch (e) {
            error.OutOfMemory => return e,
            // A chart that makes its tiles has a reason, and the next call can have more luck.
            else => return if (self.readers[ci].maker != null) e else &.{},
        };
        var cut = std.ArrayList(coverage.signs.AreaSign).empty;
        for (areas) |area| {
            if (!try isWhole(sa, part, ci, first, area)) try cut.append(sa, area);
        }
        const ground = try groundOf(sa, part, try self.near(sa, ci, boxOfAll(cut.items)), ci, first, cut.items);
        var moves = std.ArrayList(Move).empty;
        for (cut.items) |area| {
            const others = try self.near(sa, ci, boxOf(area));
            try moves.appendSlice(sa, try movesOf(sa, part, others, ground, ci, first, area));
        }
        self.lock.lock();
        defer self.lock.unlock();
        const a = self.arena.allocator();
        const kept = try a.dupe(Move, moves.items);
        for (kept) |*m| {
            const rings = try a.alloc([]const s57.LonLat, m.part.len);
            for (m.part, rings) |r, *q| q.* = try a.dupe(s57.LonLat, r);
            m.part = rings;
        }
        return kept;
    }

    /// The areas with a sign of chart `ci`, from its archive.
    fn list(self: *const Signs, a: std.mem.Allocator, ci: usize) ![]const coverage.signs.AreaSign {
        return signsOf(a, a, self.readers[ci]);
    }
};

/// The areas with a sign of an archive. An archive of an older bake has no list, and
/// then there are none.
pub fn signsOf(keep: std.mem.Allocator, a: std.mem.Allocator, r: *const pmtiles.Reader) ![]const coverage.signs.AreaSign {
    if (r.maker) |m| return coverage.signs.decode(keep, try m.signs(m.ctx, a));
    const meta = (try r.metadataJson(a)) orelse return &.{};
    const place = coverage.signs.placeFromMetadata(a, meta.text) orelse return &.{};
    return coverage.signs.decode(keep, try r.block(a, place));
}

const EMPTY = [4]i64{ std.math.maxInt(i64), std.math.maxInt(i64), std.math.minInt(i64), std.math.minInt(i64) };

fn growTo(b: *[4]i64, x: i64, y: i64) void {
    b[0] = @min(b[0], x);
    b[1] = @min(b[1], y);
    b[2] = @max(b[2], x);
    b[3] = @max(b[3], y);
}

fn boxOf(area: coverage.signs.AreaSign) [4]i64 {
    var b = EMPTY;
    for (area.rings) |ring| for (ring) |p| growTo(&b, p[0], p[1]);
    return b;
}

/// The box of all areas that are no line.
fn boxOfAll(areas: []const coverage.signs.AreaSign) [4]i64 {
    var b = EMPTY;
    for (areas) |area| {
        if (area.line) continue;
        const one = boxOf(area);
        growTo(&b, one[0], one[1]);
        growTo(&b, one[2], one[3]);
    }
    return b;
}

/// True when map `first` cuts nothing off the area, so that it has no moves.
pub fn isWhole(a: std.mem.Allocator, part: *const Partition, ci: usize, first: usize, area: coverage.signs.AreaSign) !bool {
    return whole(a, part, ci, first, boxOf(area));
}

/// The moves for one area or line of chart `ci` when map `first` governs. `others` are
/// the charts that can cover it. `ground` is the `groundOf` of a list with this area.
/// The caller asks `isWhole` first.
pub fn movesOf(a: std.mem.Allocator, part: *const Partition, others: []const u32, ground: []const []const Pt, ci: usize, first: usize, area: coverage.signs.AreaSign) ![]const Move {
    var moves = std.ArrayList(Move).empty;
    const from = world(area.at);
    const places = if (area.line) try linePlaces(a, part, others, ci, first, area) else try newPlaces(a, part, others, ground, ci, first, area, part.cells[ci].cscl);
    const old = s57.LonLat{ .lon_e7 = area.at[0], .lat_e7 = area.at[1] };
    // An offset sign would lie on the finer chart when its place is beside
    // the edge, so a part that is cut has its sign in its own middle.
    if (!area.line and places.len > 0 and shows(part, others, ci, first, .{ .x = old.lon_e7, .y = old.lat_e7 })) {
        const kept = for (places) |p| {
            if (std.meta.eql(p.at, old)) break true;
        } else false;
        if (!kept) try moves.append(a, .{ .object = area.object, .from = from, .to = from, .part = &.{}, .at = old, .gone = true });
    }
    for (places) |p| {
        try moves.append(a, .{ .object = area.object, .from = from, .to = world(.{ p.at.lon_e7, p.at.lat_e7 }), .part = p.part, .at = p.at });
    }
    return moves.items;
}

/// True when chart `ci` has all the ground of box `b` in map `first`, so that the
/// map cuts nothing off. The limit of its own coverage can cut an area too.
fn whole(a: std.mem.Allocator, part: *const Partition, ci: usize, first: usize, b: [4]i64) !bool {
    // The box of a line that runs exactly along a meridian or a parallel has no size.
    const box = geometry.plane.Box{ .min_x = b[0], .min_y = b[1], .max_x = @max(b[2], b[0] + 1), .max_y = @max(b[3], b[1] + 1) };
    const all = @as(f64, @floatFromInt(box.max_x - box.min_x)) * @as(f64, @floatFromInt(box.max_y - box.min_y));
    const own = try faceIn(a, part.maps[first], ci, box);
    return own.len == 1 and @abs(ringArea(own[0])) >= all * (1 - 1e-9);
}

/// A part of an area, and the place of its sign.
const Place = struct { part: []const []const s57.LonLat, at: s57.LonLat };

/// The places in each part of an area that chart `ci` shows. None for an area that is
/// not cut. A narrow part with the sign of the bake keeps it.
fn newPlaces(a: std.mem.Allocator, part: *const Partition, others: []const u32, ground: []const []const Pt, ci: usize, first: usize, area: coverage.signs.AreaSign, cscl: i32) ![]const Place {
    const old = Pt{ .x = area.at[0], .y = area.at[1] };
    const at = s57.LonLat{ .lon_e7 = area.at[0], .lat_e7 = area.at[1] };
    const stays = shows(part, others, ci, first, old);
    const all = try points(a, area.rings);
    const near = try geometry.plane.rectClipRings(a, ground, around(boxOf(area)));
    const seen = geometry.boolean.compute(a, all, near, .intersect) catch |e| switch (e) {
        // A damaged chart. Its sign stays where the bake has it.
        error.TooComplex => return &.{},
        else => return e,
    };
    // Parts can touch at a corner, and one ring can go around several of them.
    const seen_parts = try geometry.faces.parts(a, try geometry.faces.split(a, seen));
    // The sign of the bake is right for an area with no part covered.
    var ground_seen: f64 = 0;
    for (seen_parts) |piece| for (piece, 0..) |ring, i| {
        ground_seen += if (i == 0) @abs(ringArea(ring)) else -@abs(ringArea(ring));
    };
    if (stays and ground_seen > size(all) * (1 - 1e-6)) return &.{};
    var out = std.ArrayList(Place).empty;
    for (seen_parts) |piece| {
        const in = geometry.boolean.pointInEvenOdd(piece, old.x, old.y);
        const parts = try a.alloc([]s57.LonLat, piece.len);
        for (piece, parts) |ring, *q| q.* = try lonLats(a, ring);
        const p = middle(a, parts, cscl) orelse if (in) at else continue;
        try out.append(a, .{ .part = parts, .at = p });
    }
    return out.items;
}

/// The places of the number of a line: one in the middle of each stretch that chart
/// `ci` shows. The stretch with the number of the bake keeps it.
fn linePlaces(a: std.mem.Allocator, part: *const Partition, others: []const u32, ci: usize, first: usize, line: coverage.signs.AreaSign) ![]const Place {
    var out = std.ArrayList(Place).empty;
    const all = line.rings[0];
    var from: usize = 0;
    for (0..all.len + 1) |i| {
        if (i < all.len and shows(part, others, ci, first, .{ .x = all[i][0], .y = all[i][1] })) continue;
        // The middle of the list is the place of the bake.
        const stretch = [2]usize{ from, i };
        from = i + 1;
        if (stretch[0] == i or (stretch[0] <= all.len / 2 and all.len / 2 < i)) continue;
        const p = all[(stretch[0] + i) / 2];
        try out.append(a, .{ .part = &.{}, .at = .{ .lon_e7 = p[0], .lat_e7 = p[1] } });
    }
    return out.items;
}

/// The size of an even-odd area, in square units.
fn size(rings: []const []const Pt) f64 {
    var sum: f64 = 0;
    for (rings, 0..) |ring, i| {
        if (ring.len >= 3) sum += if (depth(rings, i) % 2 == 0) @abs(ringArea(ring)) else -@abs(ringArea(ring));
    }
    return sum;
}

fn points(a: std.mem.Allocator, rings: []const []const [2]i32) ![]const []const Pt {
    const out = try a.alloc([]const Pt, rings.len);
    for (rings, out) |ring, *q| {
        const pts = try a.alloc(Pt, ring.len);
        for (ring, pts) |p, *t| t.* = .{ .x = p[0], .y = p[1] };
        q.* = pts;
    }
    return out;
}

/// How many rings are around ring `i`.
fn depth(rings: []const []const Pt, i: usize) usize {
    var n: usize = 0;
    for (rings, 0..) |ring, j| {
        if (j != i and ring.len >= 3 and geometry.boolean.pointInEvenOdd(&.{ring}, rings[i][0].x, rings[i][0].y)) n += 1;
    }
    return n;
}

/// A place in the world from 0 to 1, also for a longitude past 180 degrees.
fn world(p: [2]i32) [2]f64 {
    const w = tile.lonLatToWorld(@as(f64, @floatFromInt(p[0])) / 1e7, @as(f64, @floatFromInt(p[1])) / 1e7);
    return .{ if (w[0] >= 1) w[0] - 1 else w[0], w[1] };
}

/// The turns of the world in which ground with this east end lies.
fn turnsOf(east: i64) []const i64 {
    return if (east > TURN / 2) &.{ 0, TURN } else &.{0};
}

/// The part of the ground of chart `ci` in `rect`, which can go on past 180 degrees.
fn faceIn(a: std.mem.Allocator, map: geometry.partition.BandMap, ci: usize, rect: geometry.plane.Box) ![]const []const Pt {
    const face = faceOf(map, ci) orelse return &.{};
    var out: []const []const Pt = &.{};
    for (turnsOf(rect.max_x)) |turn| {
        const rings = try geometry.plane.rectClipRings(a, face, .{ .min_x = rect.min_x - turn, .min_y = rect.min_y, .max_x = rect.max_x - turn, .max_y = rect.max_y });
        if (turn != 0) for (rings) |ring| for (ring) |*p| {
            p.x += turn;
        };
        if (rings.len > 0) out = if (out.len == 0) rings else try geometry.boolean.computeOr(a, out, rings, .unite, out);
    }
    return out;
}

fn faceOf(map: geometry.partition.BandMap, ci: usize) ?[]const []const Pt {
    const slot = map.pos[ci];
    return if (slot < 0) null else map.faces[@intCast(slot)].owned;
}

/// True when chart `ci` shows the ground at `p`, as `Partition.shownAt` says it,
/// with only the charts that can be there.
fn shows(part: *const Partition, near: []const u32, ci: usize, first: usize, place: Pt) bool {
    const p = Pt{ .x = if (place.x > TURN / 2) place.x - TURN else place.x, .y = place.y };
    for (part.maps[first..]) |map| {
        if (faceOf(map, ci)) |f| if (geometry.boolean.pointInEvenOdd(f, p.x, p.y)) return true;
        for (near) |cj| if (faceOf(map, cj)) |f| if (geometry.boolean.pointInEvenOdd(f, p.x, p.y)) return false;
    }
    return false;
}

/// A box with a little room, so that its sides do not lie on those of an area.
fn around(b: [4]i64) geometry.plane.Box {
    return .{ .min_x = b[0] - 10, .min_y = b[1] - 10, .max_x = b[2] + 10, .max_y = b[3] + 10 };
}

/// The ground that chart `ci` shows when map `first` governs, in the box of `areas`.
/// `near` are the charts that can cover it. The compositor fills the ground that a map
/// leaves open from the next one, and so does this function. All areas of a chart share
/// it, as hundreds of finer charts can lie on one chart.
pub fn groundOf(a: std.mem.Allocator, part: *const Partition, near: []const u32, ci: usize, first: usize, areas: []const coverage.signs.AreaSign) ![]const []const Pt {
    const b = boxOfAll(areas);
    if (b[0] > b[2]) return &.{};
    const rect = around(b);
    var rest: []const []const Pt = &.{try a.dupe(Pt, &.{
        .{ .x = rect.min_x, .y = rect.min_y },
        .{ .x = rect.max_x, .y = rect.min_y },
        .{ .x = rect.max_x, .y = rect.max_y },
        .{ .x = rect.min_x, .y = rect.max_y },
    })};
    var seen: []const []const Pt = &.{};
    for (part.maps[first..]) |map| {
        if (rest.len == 0) break;
        // The faces of one map do not overlap, so their rings are one even-odd area.
        var others = std.ArrayList([]const Pt).empty;
        for (near) |cj| try others.appendSlice(a, try faceIn(a, map, cj, rect));
        const own = try faceIn(a, map, ci, rect);
        if (own.len > 0) {
            const more = try geometry.boolean.computeOr(a, rest, own, .intersect, rest);
            // One part can have its ground from two maps.
            seen = if (seen.len == 0) more else if (more.len == 0) seen else try geometry.boolean.computeOr(a, seen, more, .unite, seen);
            try others.appendSlice(a, own);
        }
        if (others.items.len > 0) rest = try geometry.boolean.computeOr(a, rest, others.items, .diff, rest);
    }
    return seen;
}

/// The middle of a part, as a bake finds the middle of an area. Null for a part
/// that is narrower than `NARROW_M`.
fn middle(a: std.mem.Allocator, parts: []const []s57.LonLat, cscl: i32) ?s57.LonLat {
    const p = s57.areaRepresentativePoint(a, parts) orelse return null;
    const narrow = NARROW_M * @as(f64, @floatFromInt(@max(cscl, 1))) / METRES / 2;
    const kx = @cos(std.math.degreesToRadians(p.lat()));
    for (parts) |ring| for (0..ring.len) |i| {
        if (edgeDistance(p, ring[i], ring[(i + 1) % ring.len], kx) < narrow) return null;
    };
    return p;
}

/// The area of a ring, in square units, with a sign for its direction.
fn ringArea(ring: []const Pt) f64 {
    var sum: f64 = 0;
    for (ring, 0..) |p, i| {
        const q = ring[(i + 1) % ring.len];
        sum += @as(f64, @floatFromInt(p.x - ring[0].x)) * @as(f64, @floatFromInt(q.y - ring[0].y)) -
            @as(f64, @floatFromInt(q.x - ring[0].x)) * @as(f64, @floatFromInt(p.y - ring[0].y));
    }
    return sum / 2;
}

fn lonLats(a: std.mem.Allocator, ring: []const Pt) ![]s57.LonLat {
    const out = try a.alloc(s57.LonLat, ring.len);
    for (ring, out) |p, *q| q.* = .{ .lon_e7 = @intCast(p.x), .lat_e7 = @intCast(p.y) };
    return out;
}

/// The distance of `p` from an edge, in units of latitude.
fn edgeDistance(p: s57.LonLat, u: s57.LonLat, v: s57.LonLat, kx: f64) f64 {
    const f = struct {
        fn f(x: i32, y: i32) f64 {
            return @floatFromInt(@as(i64, x) - y);
        }
    }.f;
    const dx = f(v.lon_e7, u.lon_e7) * kx;
    const dy = f(v.lat_e7, u.lat_e7);
    const px = f(p.lon_e7, u.lon_e7) * kx;
    const py = f(p.lat_e7, u.lat_e7);
    const len2 = dx * dx + dy * dy;
    const t = if (len2 > 0) std.math.clamp((px * dx + py * dy) / len2, 0, 1) else 0;
    return std.math.hypot(px - t * dx, py - t * dy);
}

test "a line along a parallel or a meridian is whole only when no finer chart cuts it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const box = struct {
        fn f(comptime w: i64, comptime s: i64, comptime e: i64, comptime n: i64) []const []const Pt {
            return &.{&.{ .{ .x = w, .y = s }, .{ .x = e, .y = s }, .{ .x = e, .y = n }, .{ .x = w, .y = n } }};
        }
    }.f;
    // The finer chart has the east of the coarser one.
    var part = try geometry.partition.build(std.testing.allocator, &.{
        .{ .cscl = 100_000, .band_floor = 9, .order = 0, .cov1 = &.{box(0, 0, 1000, 1000)} },
        .{ .cscl = 20_000, .band_floor = 13, .order = 0, .cov1 = &.{box(600, 0, 1000, 1000)} },
    });
    defer part.deinit();
    for ([_]struct { b: [4]i64, whole: bool }{
        .{ .b = .{ 100, 500, 500, 500 }, .whole = true },
        .{ .b = .{ 100, 500, 900, 500 }, .whole = false },
        .{ .b = .{ 300, 100, 300, 900 }, .whole = true },
        .{ .b = .{ 700, 100, 700, 900 }, .whole = false },
        .{ .b = .{ 100, 100, 900, 900 }, .whole = false },
    }) |c| {
        errdefer std.debug.print("{any}\n", .{c.b});
        try std.testing.expectEqual(c.whole, try whole(a, &part, 0, 0, c.b));
    }
}

test "the ground of a chart is where the maps show it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rng = std.Random.DefaultPrng.init(7);
    const rand = rng.random();
    // Under twelve finer charts of two scales, which overlap.
    var inputs: [13]geometry.plane.Cell = undefined;
    for (&inputs, 0..) |*c, i| {
        const w: i64 = if (i == 0) 1000 else 50 + rand.intRangeAtMost(i64, 0, 250);
        const x: i64 = if (i == 0) 0 else rand.intRangeAtMost(i64, -100, 900);
        const y: i64 = if (i == 0) 0 else rand.intRangeAtMost(i64, -100, 900);
        const ring = try a.dupe(Pt, &.{ .{ .x = x, .y = y }, .{ .x = x + w, .y = y + @divTrunc(w, 9) }, .{ .x = x + w, .y = y + w }, .{ .x = x, .y = y + w } });
        const poly = try a.dupe([]const Pt, &.{ring});
        c.* = .{ .cscl = if (i == 0) 100_000 else if (i % 2 == 0) 40_000 else 12_000, .band_floor = if (i == 0) 9 else if (i % 2 == 0) 11 else 13, .order = @intCast(i), .cov1 = try a.dupe([]const []const Pt, &.{poly}) };
    }
    var part = try geometry.partition.build(std.testing.allocator, &inputs);
    defer part.deinit();
    const near = [_]u32{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12 };
    const area = coverage.signs.AreaSign{ .object = 1, .at = .{ 500, 500 }, .rings = &.{&.{ .{ 0, 0 }, .{ 1000, 0 }, .{ 1000, 1000 }, .{ 0, 1000 } }} };
    for (0..part.maps.len) |first| {
        const ground = try groundOf(a, &part, &near, 0, first, &.{area});
        var seen: usize = 0;
        var bad: usize = 0;
        for (0..4000) |_| {
            const p = Pt{ .x = rand.intRangeAtMost(i64, 0, 1000), .y = rand.intRangeAtMost(i64, 0, 1000) };
            const is = shows(&part, &near, 0, first, p);
            if (is) seen += 1;
            if (geometry.boolean.pointInEvenOdd(ground, p.x, p.y) != is) bad += 1;
        }
        // A corner goes to a whole unit, so a point beside an edge can differ.
        try std.testing.expect(seen > 1000);
        try std.testing.expect(bad < 80);
    }
}

test "the sign of an area that is too complex to cut stays in its place" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The teeth of the area cross the teeth of the ground.
    const n = 3000;
    const area = try a.alloc([2]i32, 2 * n + 1);
    const ground = try a.alloc(Pt, area.len);
    for (area, ground, 0..) |*p, *q, i| {
        const at: [2]i32 = if (i == 2 * n) .{ 80 * n, -40 } else .{ @intCast(i * 40), if (i % 2 == 0) 0 else 80 * n };
        p.* = at;
        q.* = .{ .x = at[1], .y = at[0] };
    }
    var part = try geometry.partition.build(std.testing.allocator, &.{
        .{ .cscl = 100_000, .band_floor = 9, .order = 0, .cov1 = &.{&.{&.{ .{ .x = -100, .y = -100 }, .{ .x = 90 * n, .y = -100 }, .{ .x = 90 * n, .y = 90 * n }, .{ .x = -100, .y = 90 * n } }}} },
    });
    defer part.deinit();
    const moves = try movesOf(a, &part, &.{}, &.{ground}, 0, 0, .{ .object = 1, .at = .{ 40, 100 }, .rings = &.{area} });
    try std.testing.expectEqual(0, moves.len);
}
