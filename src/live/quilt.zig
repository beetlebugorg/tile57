//! Compose source cells in the coordinate system of each view tile.
//! The index only shortlists cells. The archive builder's exact coverage
//! test still decides ownership, including holes and equal-scale seams.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT

const std = @import("std");
const scene = @import("scene");
const bake = scene.bake_enc;
const s57 = @import("s57");
const signs = @import("signs.zig");
const tile = @import("tiles").tile;
const spatial = @import("tiles").spatial;
const band = @import("tiles").band;
const mvt = @import("tiles").mvt;
const Allocator = std.mem.Allocator;
const Box = spatial.Box;
const all = Box{ -540, -90, 540, 90 };

pub const Member = struct {
    cell: *const s57.Cell,
    extent: ?Box,
    coverage: []const []const []const s57.LonLat,
    lights: bool,
    /// How far the lights reach, in tiles of the view (see reachOf). null means
    /// that a fresh pass must find it.
    reach: ?f64 = null,
    ready: ?scene.CellRef = null,

    fn resolve(self: *Member, provider: anytype, i: u32, z: u8) !scene.CellRef {
        if (self.ready) |r| return r;
        const r = try provider.get(i);
        self.ready = r;
        self.reach = reachOf(r, z);
        return r;
    }

    fn intersects(self: *const Member, t: scene.ViewTiles.Tile, reach: ?f64) bool {
        const b = self.extent orelse return true;
        var cols: [2]u32 = undefined;
        for (scene.columns(self.cell, t.z, t.x, &cols)) |x| {
            const tb = tile.tileBoundsLonLat(t.z, x, t.y);
            const q = if (reach) |r| tile.lightSearchBounds(tb, r) else scene.bufferedBounds(tb);
            if (tile.touches(b, q)) return true;
        }
        return false;
    }
};

/// The map stretches a leg by the latitude of its light. A tile at the end of a
/// leg has another latitude, and cannot tell how far to search.
pub fn reachOf(ref: scene.CellRef, z: u8) f64 {
    return scene.lightReachTiles(ref.light_range_m, z, ref.light_latitude);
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

    pub fn date(c: Coverage, i: u32) []const u8 {
        return c.members[i].cell.dsid.isdt;
    }
};

/// The provider supplies the current portrayal on demand. Until a light's
/// range is known, include the chart in the wider query. A light can be
/// visible beyond the chart boundary, but its chart must not take ground
/// away from a chart underneath it on those tiles. The result is the charts
/// with ground in the view. The caller adds their signs and ends the scene. `step` is that
/// of the scale of the view (band.stepOf).
pub fn draw(a: Allocator, members: []Member, provider: anytype, ps: anytype, tiles: scene.ViewTiles, step: u8) ![]const signs.Shown {
    if (members.len == 0 or members.len > std.math.maxInt(u32)) return error.InvalidView;
    const ctx = Coverage{ .members = members };
    var names = std.StringHashMapUnmanaged(void).empty;
    const order = try a.alloc(u32, members.len);
    try bake.livePaintOrder(a, ctx, order, step);
    var index = try spatial.Index.init(a, members.len, .{ -180, -90, 180, 90 });
    var max_reach: ?f64 = 0;
    for (order, 0..) |id_index, i| {
        const m = members[id_index];
        const id = if (m.cell.dsid.dsnm.len != 0) m.cell.dsid.dsnm else m.cell.name;
        if (id.len != 0 and (try names.getOrPut(a, id)).found_existing) return error.DuplicateSource;
        // Test unrolled cells with their actual column below.
        const grid: ?Box = if (m.extent) |b| (if (b[2] > 180 or b[0] < -180) null else b) else null;
        index.add(i, grid, m.lights);
        if (m.lights and max_reach != null) {
            max_reach = if (m.reach) |r| @max(max_reach.?, r) else null;
        }
    }
    index.finish();
    const ids = try a.alloc(u32, members.len);
    const reach = try a.alloc(bool, members.len);
    const shown = try a.alloc(bool, members.len);
    @memset(shown, false);
    const box = tile.Box.default(tile.EXTENT, tile.BUFFER);
    var pieces = std.ArrayList(Piece).empty;
    var vt = tiles;
    ps.world_origin = vt.worldOrigin();
    const surf = ps.asSurface();
    try surf.beginScene(vt.z);
    // First find who owns the ground of each tile. The overscale pattern
    // needs the scales of the whole display before the first chart draws.
    while (vt.next()) |t| {
        const tb = tile.tileBoundsLonLat(t.z, t.x, t.y);
        var hits = index.query(scene.bufferedBounds(tb), if (max_reach) |r| tile.lightSearchBounds(tb, r) else all);
        var n: usize = 0;
        while (hits.next()) |slot| {
            const i = order[slot];
            const m = &members[i];
            const ground = m.intersects(t, null);
            if (!ground) {
                if (!m.lights) continue;
                if (m.reach == null) _ = try m.resolve(provider, i, tiles.z);
                if (!m.intersects(t, m.reach)) continue;
            }
            ids[n] = i;
            reach[n] = !ground;
            n += 1;
        }
        const screen = visiblePart(t, vt.pt, ps.w_px, ps.h_px);
        for (ids[0..n], 0..) |i, j| {
            var cols: [2]u32 = undefined;
            for (scene.columns(members[i].cell, t.z, t.x, &cols)) |x| {
                // The spatial index visits the slots in paint order.
                // Only earlier charts can take ground from this one.
                const clip = try bake.coverClipAbove(a, ctx, ids[0..j], reach[0..j], t.z, x, t.y, box);
                if (clip == .full) continue;
                try pieces.append(a, .{ .t = t, .x = x, .id = i, .reach = reach[j], .clip = if (clip == .rings) clip.rings else null });
                if (reach[j] or shown[i]) continue;
                const nw = tile.tileToLonLat(screen[0], screen[1], t.z, x, t.y, tile.EXTENT);
                const se = tile.tileToLonLat(screen[2], screen[3], t.z, x, t.y, tile.EXTENT);
                shown[i] = bake.coverageInRect(ctx.coverage(i), .{ nw[0], se[1], se[0], nw[1] });
            }
        }
    }
    for (pieces.items) |p| {
        var ref = try members[p.id].resolve(provider, p.id, tiles.z);
        ref.cover_clip = p.clip;
        const cs = ctx.cscl(p.id);
        ref.band = @backingInt(bake.bandOf(cs));
        ref.oscl = bake.overscaleGateDenom(cs);
        ref.overscale_hatch = !p.reach and finerShown(ctx, shown, cs) and
            (p.clip == null or !try bake.tileFullyCovered(a, p.clip.?, box));
        ps.setOrigin(p.t.origin_x, p.t.origin_y);
        try scene.appendColumn(surf, a, ref, p.t.z, p.x, p.t.y, false);
    }
    var out = std.ArrayList(signs.Shown).empty;
    for (order) |i| if (shown[i]) {
        try out.append(a, .{ .ref = members[i].ready.?, .name = ctx.name(i), .date = ctx.date(i), .covered = ctx.coverage(i) });
    };
    return out.items;
}

/// The ground of one chart in one tile column of the view.
const Piece = struct {
    t: scene.ViewTiles.Tile,
    x: u32,
    id: u32,
    reach: bool,
    clip: ?[]const []const mvt.Point,
};

/// The part of a tile on the screen, in tile units: left, top, right, bottom.
fn visiblePart(t: scene.ViewTiles.Tile, pt: f64, w: u32, h: u32) [4]f64 {
    const ext: f64 = @floatFromInt(tile.EXTENT);
    const side = [2]u32{ w, h };
    var r: [4]f64 = undefined;
    for ([_]f64{ t.origin_x, t.origin_y }, side, 0..) |origin, px, i| {
        r[i] = std.math.clamp(-origin / pt, 0, 1) * ext;
        r[i + 2] = std.math.clamp((@as(f64, @floatFromInt(px)) - origin) / pt, 0, 1) * ext;
    }
    return r;
}

/// S-52 PresLib e4.0.0 Part I §10.1.10.2 speaks of charts of two scales on one
/// display. A rule for the tile alone would end the pattern at the edge of a
/// tile, in open water. A chart that lies in a tile of the view but outside
/// the screen does not count.
fn finerShown(ctx: Coverage, shown: []const bool, cscl: i32) bool {
    for (shown, 0..) |on, i| if (on and band.isFinerScale(ctx.cscl(@intCast(i)), cscl)) return true;
    return false;
}
