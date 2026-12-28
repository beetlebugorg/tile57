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
/// A tile with more bytes than this is made anew each time.
pub const max_bytes = 8 << 20;

pub const Key = struct { step: u8, z: u8, x: u32, y: u32, far: bool };

const Tile = struct {
    key: Key,
    arena: std.heap.ArenaAllocator,
    layers: []const mvt.DecodedLayer = &.{},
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
        const last = last: {
            self.mu.lock();
            defer self.mu.unlock();
            // Another thread can have made the same one.
            for (self.tiles) |t| if (t) |x| if (std.meta.eql(x.key, tile.key)) return;
            const last = self.tiles[most - 1];
            std.mem.copyBackwards(?*Tile, self.tiles[1..], self.tiles[0 .. most - 1]);
            self.tiles[0] = tile;
            tile.uses += 1;
            break :last last;
        };
        if (last) |x| self.drop(gpa, x);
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
            const a = t.arena.allocator();
            t.layers = switch ((try src.tileContent(a, key.step, key.z, key.x, key.y, key.far)).content) {
                .layers => |l| l,
                .bytes => |bytes| try mlt.decodeFor(a, bytes, key.far),
                .none => &.{},
            };
            _ = @atomicRmw(u32, &src.asked.made, .Add, 1, .monotonic);
            // One that lacks a part, as there was no memory for it, is not for the next question.
            if (memory.check()) |_| {
                if (t.arena.queryCapacity() <= max_bytes) src.asked.keep(src.gpa, t);
            } else |_| {}
            break :new t;
        };
        self.tiles[self.n] = t;
        self.n += 1;
        return t.layers;
    }
};
