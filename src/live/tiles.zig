//! The tiles of a chart that is open from its files. A compositor sees an archive. Each
//! tile is made when it is asked for, by the code of the bake, so it is the same tile.
//!
//! A library has thousands of charts, and a chart with its rules run has about 14 MB. So
//! a chart is made ready at its first tile, and the ones that were not used for the
//! longest time go when all together are over the limit.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT

const std = @import("std");
const scene = @import("scene");
const coverage = @import("coverage");
const source = @import("s101").source;
const pmtiles = @import("tiles").pmtiles;
const bake = scene.bake_enc;
const Allocator = std.mem.Allocator;
const Error = pmtiles.Reader.Maker.Error;

/// A chart after its rules ran, and before its first tile.
pub const Ready = struct {
    chart: bake.Backend,
    arena: ?*std.heap.ArenaAllocator,

    pub fn deinit(r: *Ready, gpa: Allocator) void {
        r.chart.cell.deinit();
        if (r.arena) |a| {
            a.deinit();
            gpa.destroy(a);
        }
    }

    fn size(r: *const Ready) usize {
        return r.chart.cell.arena.queryCapacity() + if (r.arena) |a| a.queryCapacity() else 0;
    }
};

/// Where the files are, each time that the chart is made ready.
pub const From = union(enum) {
    file: struct { io: std.Io, path: []const u8 },
    memory: struct { files: source.Files, name: []const u8 },

    pub fn name(f: From) []const u8 {
        return switch (f) {
            .file => |x| x.path,
            .memory => |x| x.name,
        };
    }

    pub fn deinit(f: *From, gpa: Allocator) void {
        switch (f.*) {
            .file => |x| gpa.free(x.path),
            .memory => |*x| {
                x.files.deinit(gpa);
                gpa.free(x.name);
            },
        }
    }
};

pub fn copyOf(gpa: Allocator, files: source.Files) !source.Files {
    const base = try gpa.dupe(u8, files.base);
    errdefer gpa.free(base);
    const name = try gpa.dupe(u8, files.name);
    errdefer gpa.free(name);
    const updates = try gpa.alloc(@TypeOf(files.updates[0]), files.updates.len);
    errdefer gpa.free(updates);
    var n: usize = 0;
    errdefer for (updates[0..n]) |u| {
        gpa.free(u.name);
        if (u.bytes) |b| gpa.free(b);
    };
    for (updates, files.updates) |*to, u| {
        to.* = u;
        to.name = try gpa.dupe(u8, u.name);
        errdefer gpa.free(to.name);
        to.bytes = if (u.bytes) |b| try gpa.dupe(u8, b) else null;
        n += 1;
    }
    return .{ .name = name, .base = base, .updates = updates, .looked = files.looked };
}

/// Tells the files of a chart from those of its next update.
pub fn revisionOf(files: source.Files) u64 {
    var h = std.hash.Wyhash.init(0);
    h.update(files.base);
    for (files.updates) |u| {
        h.update(std.mem.asBytes(&[2]usize{ u.number, if (u.bytes) |b| b.len else std.math.maxInt(usize) }));
        h.update(u.bytes orelse "");
    }
    return h.final();
}

/// The charts with something in memory. `lock` is for these fields, and for `ready`,
/// `users`, `made`, `size`, and `used` of each chart.
const Shelf = struct {
    lock: pmtiles.Lock = .{},
    charts: std.ArrayList(*Tiles) = .empty,
    size: usize = 0,
    limit: usize = if (@sizeOf(usize) == 4) 256 << 20 else 768 << 20,
    clock: u64 = 0,
};
var shelf: Shelf = .{};

/// How many bytes the charts from openTiles have in memory, together. A chart in use
/// stays, so a picture of many charts can take more for a moment.
pub fn setLimit(bytes: usize) void {
    shelf.lock.lock();
    shelf.limit = bytes;
    shelf.lock.unlock();
    trim();
}

pub fn inMemory() usize {
    shelf.lock.lock();
    defer shelf.lock.unlock();
    return shelf.size;
}

/// Lets all go that is not in use.
pub fn drop() void {
    trimTo(0);
}

fn trim() void {
    shelf.lock.lock();
    const limit = shelf.limit;
    shelf.lock.unlock();
    trimTo(limit);
}

/// Lets charts go until the rest is in the limit: first what the rules made, the oldest
/// first, and then their tiles, which are small and take long to make again.
fn trimTo(limit: usize) void {
    for ([_]bool{ false, true }) |tiles_too| while (true) {
        shelf.lock.lock();
        var old: ?*Tiles = null;
        if (shelf.size > limit) for (shelf.charts.items) |t| {
            if (t.users != 0 or !(t.ready != null or (tiles_too and t.made.count() != 0))) continue;
            if (old == null or t.used < old.?.used) old = t;
        };
        const t = old orelse {
            shelf.lock.unlock();
            break;
        };
        var ready = t.ready;
        t.ready = null;
        shelf.size -= t.size;
        t.size = 0;
        if (tiles_too) {
            t.freeTiles();
        } else {
            t.size = t.tile_size;
            shelf.size += t.size;
        }
        const gpa = t.gpa;
        shelf.lock.unlock();
        if (ready) |*r| r.deinit(gpa);
    };
}

pub const Tiles = struct {
    gpa: Allocator,
    from: From,
    revision: u64,
    max_zoom: u8,
    prepare: *const fn (files: *const source.Files, name: []const u8) error{ OutOfMemory, PortrayalFailed }!Ready,
    /// One thread runs the rules, and the others wait for it.
    preparing: pmtiles.Lock = .{},
    ready: ?Ready = null,
    users: usize = 0,
    /// Each tile that was asked for, also a place with none.
    made: std.AutoHashMapUnmanaged(u64, ?[]u8) = .empty,
    size: usize = 0,
    tile_size: usize = 0,
    used: u64 = 0,
    failed: ?Error = null,
    /// How many times the rules ran.
    runs: usize = 0,

    /// Takes `from`. An error leaves it with the caller.
    pub fn create(gpa: Allocator, from: From, revision: u64, cscl: i32, prepare: @FieldType(Tiles, "prepare")) !*Tiles {
        const t = try gpa.create(Tiles);
        errdefer gpa.destroy(t);
        t.* = .{ .gpa = gpa, .from = from, .revision = revision, .max_zoom = bake.bandZooms(bake.bandOf(cscl)).max, .prepare = prepare };
        shelf.lock.lock();
        defer shelf.lock.unlock();
        try shelf.charts.append(gpa, t);
        return t;
    }

    pub fn destroy(t: *Tiles) void {
        const gpa = t.gpa;
        shelf.lock.lock();
        for (shelf.charts.items, 0..) |o, i| if (o == t) {
            _ = shelf.charts.swapRemove(i);
            break;
        };
        shelf.size -= t.size;
        if (shelf.charts.items.len == 0) shelf.charts.clearAndFree(gpa);
        shelf.lock.unlock();
        t.freeTiles();
        if (t.ready) |*r| r.deinit(gpa);
        t.from.deinit(gpa);
        gpa.destroy(t);
    }

    fn freeTiles(t: *Tiles) void {
        var it = t.made.valueIterator();
        while (it.next()) |v| if (v.*) |b| t.gpa.free(b);
        t.made.clearAndFree(t.gpa);
        t.tile_size = 0;
    }

    pub fn attach(t: *Tiles, r: *pmtiles.Reader) void {
        r.maker = .{ .ctx = t, .tile = tile, .has = has, .signs = signs };
        r.header.min_zoom = 0;
        r.header.max_zoom = t.max_zoom;
    }

    pub fn failure(t: *Tiles) ?Error {
        shelf.lock.lock();
        defer shelf.lock.unlock();
        return t.failed;
    }

    /// The chart with its rules run. It stays until `release`.
    fn hold(t: *Tiles) Error!*Ready {
        if (t.take()) |r| return r;
        t.preparing.lock();
        defer t.preparing.unlock();
        if (t.take()) |r| return r;
        // The same files give the same end again, after a second of work for each tile.
        if (t.failure()) |e| if (e == error.PortrayalFailed) return e;
        var ready = t.load() catch |e| {
            shelf.lock.lock();
            defer shelf.lock.unlock();
            t.failed = e;
            return e;
        };
        errdefer ready.deinit(t.gpa);
        shelf.lock.lock();
        defer shelf.lock.unlock();
        const size = ready.size();
        t.ready = ready;
        t.failed = null;
        t.runs += 1;
        t.size += size;
        shelf.size += size;
        t.users += 1;
        shelf.clock += 1;
        t.used = shelf.clock;
        return &t.ready.?;
    }

    fn take(t: *Tiles) ?*Ready {
        shelf.lock.lock();
        defer shelf.lock.unlock();
        if (t.ready == null) return null;
        t.users += 1;
        shelf.clock += 1;
        t.used = shelf.clock;
        return &t.ready.?;
    }

    fn release(t: *Tiles) void {
        shelf.lock.lock();
        t.users -= 1;
        shelf.lock.unlock();
        trim();
    }

    fn load(t: *Tiles) Error!Ready {
        switch (t.from) {
            .memory => |m| return t.prepare(&m.files, m.name),
            .file => |f| {
                var files = source.read(f.io, t.gpa, std.Io.Dir.cwd(), f.path, null) catch |e| return switch (e) {
                    error.OutOfMemory => error.OutOfMemory,
                    error.FileNotFound => error.FileNotFound,
                    error.AccessDenied => error.AccessDenied,
                    else => error.ReadFailed,
                };
                defer files.deinit(t.gpa);
                // The outline and the tiles are of one edition.
                if (revisionOf(files) != t.revision) return error.SourceChanged;
                return t.prepare(&files, f.path);
            },
        }
    }

    fn of(ctx: *anyopaque) *Tiles {
        return @ptrCast(@alignCast(ctx));
    }

    fn tile(ctx: *anyopaque, a: Allocator, z: u8, x: u32, y: u32) Error!?[]u8 {
        const t = of(ctx);
        return switch (try t.known(a, z, x, y)) {
            .new => t.make(a, z, x, y),
            .none => null,
            .bytes => |b| b,
        };
    }

    fn has(ctx: *anyopaque, z: u8, x: u32, y: u32) Error!bool {
        const t = of(ctx);
        switch (try t.known(null, z, x, y)) {
            .new => {},
            .none => return false,
            .bytes => return true,
        }
        const b = (try t.make(t.gpa, z, x, y)) orelse return false;
        t.gpa.free(b);
        return true;
    }

    fn signs(ctx: *anyopaque, a: Allocator) Error![]u8 {
        const t = of(ctx);
        const r = try t.hold();
        defer t.release();
        return coverage.signs.encode(a, r.chart.signs) catch |e| if (e == error.OutOfMemory) error.OutOfMemory else error.TileGen;
    }

    /// With no `a` the bytes are empty.
    fn known(t: *Tiles, a: ?Allocator, z: u8, x: u32, y: u32) !union(enum) { new, none, bytes: []u8 } {
        // An address outside of the grid is a place with no tile.
        if (z > t.max_zoom or x >> @intCast(z) != 0 or y >> @intCast(z) != 0) return .none;
        shelf.lock.lock();
        defer shelf.lock.unlock();
        const slot = t.made.get(bake.tileKey(z, x, y)) orelse return .new;
        shelf.clock += 1;
        t.used = shelf.clock;
        const bytes = slot orelse return .none;
        return .{ .bytes = if (a) |to| try to.dupe(u8, bytes) else &.{} };
    }

    fn make(t: *Tiles, a: Allocator, z: u8, x: u32, y: u32) Error!?[]u8 {
        const r = try t.hold();
        defer t.release();
        const bytes = bake.Baker.oneTile(t.gpa, &r.chart, .mlt, z, x, y) catch |cause| {
            const e: Error = if (cause == error.OutOfMemory) error.OutOfMemory else error.TileGen;
            shelf.lock.lock();
            defer shelf.lock.unlock();
            t.failed = e;
            return e;
        };
        var kept = false;
        defer if (!kept) if (bytes) |b| t.gpa.free(b);
        const out = if (bytes) |b| try a.dupe(u8, b) else null;
        shelf.lock.lock();
        defer shelf.lock.unlock();
        t.failed = null;
        // Without memory for it the tile is made again the next time.
        const slot = t.made.getOrPut(t.gpa, bake.tileKey(z, x, y)) catch return out;
        if (slot.found_existing) return out;
        slot.value_ptr.* = bytes;
        kept = true;
        if (bytes) |b| {
            t.tile_size += b.len;
            t.size += b.len;
            shelf.size += b.len;
        }
        return out;
    }
};
