//! Compose source cells in the coordinate system of each view tile.
//! The index only shortlists cells. The archive builder's exact coverage
//! test still decides ownership, including holes and equal-scale seams.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const scene = @import("scene");
const bake = scene.bake_enc;
const s57 = @import("s57");
const tile = @import("tiles").tile;
const spatial = @import("tiles").spatial;
const Allocator = std.mem.Allocator;
const Box = spatial.Box;
const all = Box{ -540, -90, 540, 90 };

pub const Member = struct {
    cell: *const s57.Cell,
    extent: ?Box,
    coverage: []const []const []const s57.LonLat,
    lights: bool,
    /// null means that a fresh pass must establish the ground reach.
    range: ?f64 = null,
    ready: ?scene.CellRef = null,

    fn resolve(self: *Member, provider: anytype, i: u32) !scene.CellRef {
        if (self.ready) |r| return r;
        const r = try provider.get(i);
        self.ready = r;
        self.range = r.light_range_m;
        return r;
    }

    fn intersects(self: *const Member, t: scene.ViewTiles.Tile, range: ?f64) bool {
        const b = self.extent orelse return true;
        var cols: [2]u32 = undefined;
        for (scene.columns(self.cell, t.z, t.x, &cols)) |x| {
            const tb = tile.tileBoundsLonLat(t.z, x, t.y);
            const q = if (range) |m| extended(tb, t.z, m) else scene.bufferedBounds(tb);
            if (tile.touches(b, q)) return true;
        }
        return false;
    }
};

fn extended(b: Box, z: u8, range_m: f64) Box {
    return scene.lightBounds(b, scene.lightReachTiles(range_m, z, (b[1] + b[3]) * 0.5));
}

const Coverage = struct {
    members: []const Member,
    pub fn cscl(c: Coverage, i: u32) i32 {
        return c.members[i].cell.params.cscl;
    }
    pub fn coverage(c: Coverage, i: u32) []const []const []const s57.LonLat {
        return c.members[i].coverage;
    }
    pub fn bounds(c: Coverage, i: u32) Box {
        return c.members[i].extent orelse all;
    }
    pub fn name(c: Coverage, i: u32) []const u8 {
        const cell = c.members[i].cell;
        return if (cell.name.len != 0) cell.name else cell.dsid.dsnm;
    }
    // Shared, partially covered pixels must have the same paint order
    // regardless of the order in which the host opened the charts.
    fn paintFirst(c: Coverage, i: u32, j: u32) bool {
        const left = if (c.cscl(i) > 0) c.cscl(i) else std.math.maxInt(i32);
        const right = if (c.cscl(j) > 0) c.cscl(j) else std.math.maxInt(i32);
        if (left != right) return left > right;
        return bake.ordersBeforeKeys(c.date(j), c.name(j), c.date(i), c.name(i));
    }

    pub fn date(c: Coverage, i: u32) []const u8 {
        return c.members[i].cell.dsid.isdt;
    }
};

/// The provider supplies the current portrayal on demand. Until a light's
/// range is known, include the chart in the wider query. A light can be
/// visible beyond the chart boundary, but its chart must not take ground
/// away from a chart underneath it on those tiles.
pub fn draw(a: Allocator, members: []Member, provider: anytype, ps: anytype, tiles: scene.ViewTiles) !void {
    if (members.len == 0 or members.len > std.math.maxInt(u32)) return error.InvalidView;
    const ctx = Coverage{ .members = members };
    var names = std.StringHashMapUnmanaged(void).empty;
    const order = try a.alloc(u32, members.len);
    for (order, 0..) |*item, i| item.* = @intCast(i);
    std.mem.sort(u32, order, ctx, Coverage.paintFirst);
    var index = try spatial.Index.init(a, members.len, .{ -180, -90, 180, 90 });
    var max_range: ?f64 = 0;
    for (order, 0..) |id_index, i| {
        const m = members[id_index];
        const id = if (m.cell.dsid.dsnm.len != 0) m.cell.dsid.dsnm else m.cell.name;
        if (id.len != 0 and (try names.getOrPut(a, id)).found_existing) return error.DuplicateSource;
        // Test unrolled cells with their actual column below.
        const grid: ?Box = if (m.extent) |b| (if (b[2] > 180 or b[0] < -180) null else b) else null;
        index.add(i, grid, m.lights);
        if (m.lights and max_range != null) {
            max_range = if (m.range) |r| @max(max_range.?, r) else null;
        }
    }
    index.finish();
    const ids = try a.alloc(u32, members.len);
    const reach = try a.alloc(bool, members.len);
    const box = tile.Box.default(tile.EXTENT, tile.BUFFER);
    var vt = tiles;
    ps.world_origin = vt.worldOrigin();
    const surf = ps.asSurface();
    try surf.beginScene(vt.z);
    while (vt.next()) |t| {
        const tb = tile.tileBoundsLonLat(t.z, t.x, t.y);
        var hits = index.query(scene.bufferedBounds(tb), if (max_range) |r| extended(tb, t.z, r) else all);
        var n: usize = 0;
        var finest: i32 = std.math.maxInt(i32);
        while (hits.next()) |slot| {
            const i = order[slot];
            const m = &members[i];
            const ground = m.intersects(t, null);
            if (!ground) {
                if (!m.lights) continue;
                if (m.range == null) _ = try m.resolve(provider, i);
                if (!m.intersects(t, m.range)) continue;
            } else if (ctx.cscl(i) > 0) {
                finest = @min(finest, ctx.cscl(i));
            }
            ids[n] = i;
            reach[n] = !ground;
            n += 1;
        }
        ps.setOrigin(t.origin_x, t.origin_y);
        for (ids[0..n], 0..) |i, j| {
            const member = &members[i];
            var cols: [2]u32 = undefined;
            for (scene.columns(member.cell, t.z, t.x, &cols)) |x| {
                const clip = try bake.coverClipForCellChecked(a, ctx, ids[0..n], reach[0..n], i, t.z, x, t.y, box);
                if (clip == .full) continue;
                var ref = try member.resolve(provider, i);
                ref.cover_clip = if (clip == .rings) clip.rings else null;
                const cs = ctx.cscl(i);
                ref.band = @backingInt(bake.bandOf(cs));
                ref.oscl = bake.overscaleGateDenom(cs);
                ref.overscale_hatch = !reach[j] and cs > 0 and finest < cs and
                    (ref.cover_clip == null or !try bake.tileFullyCoveredChecked(a, ref.cover_clip.?, box));
                try scene.appendColumn(surf, a, ref, t.z, x, t.y, false);
            }
        }
    }
    _ = try surf.endScene(a);
}
