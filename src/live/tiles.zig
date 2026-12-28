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
    archive: Archived,

    /// A chart in an archive that some charts have in common. `read` gives its files
    /// with the allocator of the chart, and `release` ends the share of this chart.
    pub const Archived = struct {
        ctx: *anyopaque,
        entry: usize,
        name: []const u8,
        read: *const fn (ctx: *anyopaque, entry: usize) anyerror!source.Files,
        release: *const fn (ctx: *anyopaque) void,
    };

    pub fn name(f: From) []const u8 {
        return switch (f) {
            .file => |x| x.path,
            .memory => |x| x.name,
            .archive => |x| x.name,
        };
    }

    pub fn deinit(f: *From, gpa: Allocator) void {
        switch (f.*) {
            .file => |x| gpa.free(x.path),
            .memory => |*x| {
                x.files.deinit(gpa);
                gpa.free(x.name);
            },
            .archive => |x| {
                gpa.free(x.name);
                x.release(x.ctx);
            },
        }
    }

    /// The files again, for a chart that keeps none of them.
    fn read(f: From, gpa: Allocator) anyerror!source.Files {
        return switch (f) {
            .file => |x| source.read(x.io, gpa, std.Io.Dir.cwd(), x.path, null),
            .archive => |x| x.read(x.ctx, x.entry),
            .memory => unreachable,
        };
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

/// Drop prepared charts first, then the encoded symbol lists. Keep tiles longest
/// when the budget is tight. Drop the largest lists first to keep more charts.
fn trimTo(limit: usize) void {
    const Kind = enum { prepared, symbols, tiles };
    for ([_]Kind{ .prepared, .symbols, .tiles }) |kind| while (true) {
        shelf.lock.lock();
        if (shelf.size <= limit) {
            shelf.lock.unlock();
            return;
        }
        var old: ?*Tiles = null;
        for (shelf.charts.items) |t| {
            if (t.users != 0) continue;
            const has_entry = switch (kind) {
                .prepared => t.ready != null,
                .symbols => t.area_bytes != null,
                .tiles => t.ready != null or t.made.count() != 0,
            };
            if (!has_entry) continue;
            if (old) |previous| {
                if (kind == .symbols) {
                    if (t.area_bytes.?.len <= previous.area_bytes.?.len) continue;
                } else if (t.used >= previous.used) continue;
            }
            old = t;
        }
        const t = old orelse {
            shelf.lock.unlock();
            break;
        };
        if (kind == .symbols) {
            const bytes = t.area_bytes.?;
            t.area_bytes = null;
            t.tile_size -= bytes.len;
            t.size -= bytes.len;
            shelf.size -= bytes.len;
            const gpa = t.gpa;
            shelf.lock.unlock();
            gpa.free(bytes);
            continue;
        }
        var ready = t.ready;
        t.ready = null;
        shelf.size -= t.size;
        t.size = 0;
        if (kind == .tiles) {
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
    area_bytes: ?[]u8 = null,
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
        if (t.area_bytes) |b| t.gpa.free(b);
        t.area_bytes = null;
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
        // Encode away from the lock. A missing list can always be read from Ready.
        shelf.lock.lock();
        const keep = t.area_bytes == null and shelf.limit != 0;
        shelf.lock.unlock();
        const packed_areas = if (keep) coverage.signs.encode(t.gpa, ready.chart.signs) catch null else null;

        shelf.lock.lock();
        defer shelf.lock.unlock();
        if (packed_areas) |b| {
            t.area_bytes = b;
            t.tile_size += b.len;
            t.size += b.len;
            shelf.size += b.len;
        }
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

    /// Recheck the edition on a cold disk hit as on any other reload.
    fn readChecked(t: *Tiles) Error!source.Files {
        var files = t.from.read(t.gpa) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.FileNotFound => error.FileNotFound,
            error.AccessDenied => error.AccessDenied,
            else => error.ReadFailed,
        };
        errdefer files.deinit(t.gpa);
        if (revisionOf(files) != t.revision) return error.SourceChanged;
        return files;
    }

    fn load(t: *Tiles) Error!Ready {
        switch (t.from) {
            .memory => |m| return t.prepare(&m.files, m.name),
            .file, .archive => {
                var files = try t.readChecked();
                defer files.deinit(t.gpa);
                return t.prepare(&files, t.from.name());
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

    /// Encoded symbol lists share the tile budget.
    /// Pin the bytes while copying. No I/O or encoding under the shelf lock.
    fn savedSigns(t: *Tiles, a: Allocator) Error!?[]u8 {
        shelf.lock.lock();
        const bytes = (if (t.failed == null) t.area_bytes else null) orelse {
            shelf.lock.unlock();
            return null;
        };
        const check = t.ready == null and t.from != .memory;
        t.users += 1;
        shelf.clock += 1;
        t.used = shelf.clock;
        shelf.lock.unlock();
        defer t.release();
        if (check) {
            t.preparing.lock();
            defer t.preparing.unlock();
            // A worker ahead of us may have prepared this chart while we waited.
            shelf.lock.lock();
            const loaded = t.ready != null;
            const failed = t.failed != null;
            shelf.lock.unlock();
            if (failed) return null;
            if (loaded) return try a.dupe(u8, bytes);
            var files = t.readChecked() catch |e| {
                shelf.lock.lock();
                defer shelf.lock.unlock();
                t.failed = e;
                return e;
            };
            files.deinit(t.gpa);
        }
        return try a.dupe(u8, bytes);
    }

    fn signs(ctx: *anyopaque, a: Allocator) Error![]u8 {
        const t = of(ctx);
        if (try t.savedSigns(a)) |bytes| return bytes;
        const r = try t.hold();
        defer t.release();
        if (t.area_bytes) |bytes| return a.dupe(u8, bytes);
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
