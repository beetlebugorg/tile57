//! The tiles that the last questions about a place read: how far the water goes, and what
//! is under a finger. A person asks at one place again and again, and a tap asks both. To
//! compose a tile at the border of some charts can take a tenth of a second on a small
//! computer.

const std = @import("std");
const heap = @import("heap");
const pmtiles = @import("tiles").pmtiles;
const mvt = @import("tiles").mvt;
const mlt = @import("tiles").mlt;
const ComposeSource = @import("compose.zig").ComposeSource;

/// A question reads at most four tiles, those around a corner.
pub const most = 4;
/// The most that the tiles have together. One over a whole country can have 10 MB.
pub const max_bytes = 32 << 20;

pub const Key = struct { step: u8, z: u8, x: u32, y: u32, far: bool };

const Tile = struct {
    key: Key,
    arena: std.heap.ArenaAllocator,
    layers: []const mvt.DecodedLayer = &.{},
    bytes: usize = 0,
    /// The questions that read it now, and one for the list. Under `Asked.mu`.
    uses: u32 = 1,
};

pub const Asked = struct {
    mu: pmtiles.Lock = .{},
    /// The last one that a question read is the first.
    tiles: [most]?*Tile = @splat(null),
    /// How many tiles were composed
    made: u32 = 0,

    /// When no question runs any more
    pub fn deinit(self: *Asked, gpa: std.mem.Allocator) void {
        for (&self.tiles) |*t| if (t.*) |x| {
            x.arena.deinit();
            gpa.destroy(x);
            t.* = null;
        };
    }

    fn find(self: *Asked, key: Key) ?*Tile {
        self.mu.lock();
        defer self.mu.unlock();
        for (self.tiles, 0..) |t, i| {
            const x = t orelse return null;
            if (!std.meta.eql(x.key, key)) continue;
            std.mem.copyBackwards(?*Tile, self.tiles[1 .. i + 1], self.tiles[0..i]);
            self.tiles[0] = x;
            x.uses += 1;
            return x;
        }
        return null;
    }

    fn keep(self: *Asked, gpa: std.mem.Allocator, tile: *Tile) void {
        if (tile.bytes > max_bytes) return;
        var out: [most]?*Tile = @splat(null);
        {
            self.mu.lock();
            defer self.mu.unlock();
            // Another thread can have made the same one.
            for (self.tiles) |t| if (t) |x| if (std.meta.eql(x.key, tile.key)) return;
            const old = self.tiles;
            self.tiles = @splat(null);
            self.tiles[0] = tile;
            tile.uses += 1;
            // The next ones stay as long as there is room, the last question first.
            var n: usize = 1;
            var bytes = tile.bytes;
            for (old, &out) |t, *o| {
                const x = t orelse break;
                if (n < most and bytes + x.bytes <= max_bytes) {
                    self.tiles[n] = x;
                    n += 1;
                    bytes += x.bytes;
                } else o.* = x;
            }
        }
        for (out) |t| if (t) |x| self.drop(gpa, x);
    }

    fn drop(self: *Asked, gpa: std.mem.Allocator, tile: *Tile) void {
        {
            self.mu.lock();
            defer self.mu.unlock();
            tile.uses -= 1;
            if (tile.uses > 0) return;
        }
        tile.arena.deinit();
        gpa.destroy(tile);
    }
};

/// The tiles of one question. They stay until its `deinit`, as an answer can have their text.
pub const Question = struct {
    src: *ComposeSource,
    tiles: [most]*Tile = undefined,
    n: usize = 0,

    pub fn deinit(self: *Question) void {
        for (self.tiles[0..self.n]) |t| self.src.asked.drop(self.src.gpa, t);
        self.n = 0;
    }

    /// The layers of a tile as `ComposeSource.tileContent` has them, decoded, and none
    /// where no chart has a tile
    pub fn layers(self: *Question, key: Key) ![]const mvt.DecodedLayer {
        std.debug.assert(self.n < most);
        const src = self.src;
        const t = src.asked.find(key) orelse new: {
            const memory = heap.Watch.start();
            const t = try src.gpa.create(Tile);
            t.* = .{ .key = key, .arena = .init(src.gpa) };
            errdefer src.asked.drop(src.gpa, t);
            // What was needed to make the tile goes, so that more of them have room.
            var work: std.heap.ArenaAllocator = .init(src.gpa);
            defer work.deinit();
            const a = work.allocator();
            const made: []const mvt.DecodedLayer = switch ((try src.tileContent(a, key.step, key.z, key.x, key.y, key.far)).content) {
                .layers => |l| l,
                .bytes => |bytes| try mlt.decodeFor(a, bytes, key.far),
                .none => &.{},
            };
            t.layers = try copyOf(t.arena.allocator(), a, made);
            t.bytes = t.arena.queryCapacity();
            _ = @atomicRmw(u32, &src.asked.made, .Add, 1, .monotonic);
            // One that lacks a part, as there was no memory for it, is not for the next question.
            if (memory.check()) |_| {
                src.asked.keep(src.gpa, t);
            } else |_| {}
            break :new t;
        };
        self.tiles[self.n] = t;
        self.n += 1;
        return t.layers;
    }
};

/// The layers with all that they point to in `a`. `work` has room for the names of the
/// properties, as each one is in `a` one time only.
fn copyOf(a: std.mem.Allocator, work: std.mem.Allocator, from: []const mvt.DecodedLayer) ![]const mvt.DecodedLayer {
    var names: std.StringHashMapUnmanaged([]const u8) = .empty;
    const out = try a.alloc(mvt.DecodedLayer, from.len);
    for (from, out) |l, *to| {
        const features = try a.alloc(mvt.DecodedFeature, l.features.len);
        for (l.features, features) |f, *g| {
            const parts = try a.alloc([]mvt.Point, f.parts.len);
            for (f.parts, parts) |p, *q| q.* = try a.dupe(mvt.Point, p);
            const props = try a.alloc(mvt.Prop, f.properties.len);
            for (f.properties, props) |p, *q| {
                const name = try names.getOrPut(work, p.key);
                if (!name.found_existing) {
                    name.key_ptr.* = try a.dupe(u8, p.key);
                    name.value_ptr.* = name.key_ptr.*;
                }
                q.* = .{ .key = name.value_ptr.*, .value = switch (p.value) {
                    .string => |text| .{ .string = try a.dupe(u8, text) },
                    else => p.value,
                } };
            }
            g.* = .{ .geom_type = f.geom_type, .parts = parts, .properties = props };
        }
        to.* = .{ .name = try a.dupe(u8, l.name), .extent = l.extent, .features = features };
    }
    return out;
}

test "the tiles of the last questions have a limit together" {
    const gpa = std.testing.allocator;
    var asked: Asked = .{};
    defer asked.deinit(gpa);
    const add = struct {
        fn f(to: *Asked, x: u32, bytes: usize) !void {
            const t = try gpa.create(Tile);
            t.* = .{ .key = .{ .step = 0, .z = 3, .x = x, .y = 0, .far = true }, .arena = .init(gpa), .bytes = bytes };
            to.keep(gpa, t);
            to.drop(gpa, t);
        }
        fn has(to: *Asked, want: []const u32) !void {
            var n: usize = 0;
            for (to.tiles) |t| if (t) |x| {
                try std.testing.expectEqual(want[n], x.key.x);
                n += 1;
            };
            try std.testing.expectEqual(want.len, n);
        }
    };
    for (1..6) |x| try add.f(&asked, @intCast(x), max_bytes / 4);
    try add.has(&asked, &.{ 5, 4, 3, 2 });
    // One already there is not kept twice.
    try add.f(&asked, 4, 1);
    try add.has(&asked, &.{ 5, 4, 3, 2 });
    try add.f(&asked, 6, max_bytes / 2);
    try add.has(&asked, &.{ 6, 5, 4 });
    try add.f(&asked, 7, max_bytes + 1);
    try add.has(&asked, &.{ 6, 5, 4 });
    try add.f(&asked, 8, max_bytes);
    try add.has(&asked, &.{8});
}
