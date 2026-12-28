//! The signs and names of areas that a live view cuts, and of areas with a finer chart
//! over their middle. The rules are those of an archive (compose/viewsigns.zig and
//! compose/movesigns.zig). Here the areas come from the chart itself, and only those
//! that the view meets.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT

const std = @import("std");
const compose = @import("compose");
const coverage = @import("coverage");
const scene = @import("scene");
const s57 = @import("s57");
const tile = @import("tiles").tile;
const mlt = @import("tiles").mlt;
const mvt = @import("tiles").mvt;
const viewsigns = compose.viewsigns;
const movesigns = compose.movesigns;
const Allocator = std.mem.Allocator;
const Rings = []const []const []const s57.LonLat;

/// One chart with ground in the view, with its portrayal.
pub const Shown = struct {
    ref: scene.CellRef,
    name: []const u8,
    date: []const u8,
    covered: Rings,
};

/// A tile with one object, made from the chart. It holds the object as a tile of the
/// archive has it.
const LiveTiles = struct {
    ref: scene.CellRef,

    pub fn tileOf(t: LiveTiles, a: Allocator, _: i32, z: u8, at: [2]u32, object: u32, far: bool) ![]const mvt.DecodedLayer {
        var ref = t.ref;
        ref.only_fi = object;
        ref.cover_clip = null;
        ref.overscale_hatch = false;
        ref.suppress_fills = true;
        ref.suppress_patterns = true;
        ref.suppress_lines = true;
        ref.signs_only = true;
        const bytes = try scene.encodeTile(a, a, &.{ref}, z, at[0], at[1], .mlt, false);
        return if (bytes.len == 0) &.{} else mlt.decodeFor(a, bytes, far);
    }
};

/// The signs for the areas with none in the view, by tile. `charts` are in paint order.
/// `last` keeps the places for a
/// host that draws again and again, and is null for one picture.
pub fn find(a: Allocator, charts: []const Shown, view: viewsigns.View, z: u8, far: bool, last: ?*viewsigns.Last) ![]const compose.TileSigns {
    defer if (last) |l| l.end();
    var taken = viewsigns.Taken.empty;
    const several = charts.len > 1;
    if (!several) {
        const c = &charts[0];
        var source = sourceOf(a, c, z, far);
        const areas = try viewsigns.Area.list(a, try signsIn(a, c, view, several));
        return source.tiles(a, try viewsigns.find(a, view, areas, &.{}, viewsigns.Covered{ .rings = c.covered }, &source, last, 0, &taken));
    }
    var out = std.ArrayList(compose.TileSigns).empty;
    const loaded = try a.alloc(compose.LoadedCov, charts.len);
    for (charts, loaded) |c, *l| l.* = .{ .name = c.name, .date = c.date, .cscl = c.ref.cell.params.cscl, .coverage = c.covered, .bounds = .{ -180, -90, 180, 90 } };
    const part = try compose.partitionInOrder(a, a, loaded);
    for (try compose.shownIn(a, &part, view, 0)) |ci| {
        const c = &charts[ci];
        const above = try a.alloc(u32, ci);
        for (above, 0..) |*o, i| o.* = @intCast(i);
        const signs = try signsIn(a, c, view, several);
        var moves = std.ArrayList(movesigns.Move).empty;
        var new = std.ArrayList(movesigns.Move).empty;
        var partly = std.ArrayList(coverage.signs.AreaSign).empty;
        for (signs) |s| {
            if (!try movesigns.isWhole(a, &part, ci, 0, s)) try partly.append(a, s);
        }
        const shown = try movesigns.groundOf(a, &part, above, ci, 0, partly.items);
        for (partly.items) |s| {
            const all = try movesigns.movesOf(a, &part, above, shown, ci, 0, s);
            // The chart draws the sign at its old place where the view shows that place.
            // So the part with the old place needs no second sign.
            const drawn = for (all) |m| {
                if (m.gone or m.stays()) break true;
            } else false;
            for (all) |m| {
                if (m.gone) continue;
                var keep = m;
                if (drawn and !s.line and viewsigns.contains(m.part, .{ s.at[0], s.at[1] })) {
                    keep.to = keep.from;
                } else try new.append(a, m);
                try moves.append(a, keep);
            }
        }
        var source = sourceOf(a, c, z, far);
        try out.appendSlice(a, try source.tiles(a, new.items));
        const ground = compose.Ground{ .part = &part, .tier = 0, .ci = ci };
        const cut = try viewsigns.find(a, view, try viewsigns.Area.list(a, signs), moves.items, ground, &source, last, ci, &taken);
        try out.appendSlice(a, try source.tiles(a, cut));
    }
    return out.items;
}

fn sourceOf(a: Allocator, c: *const Shown, z: u8, far: bool) compose.SignsFrom(LiveTiles) {
    return .{ .a = a, .from = .{ .ref = c.ref }, .cscl = c.ref.cell.params.cscl, .z = z, .far = far };
}

/// The areas with a sign or a text that the box around the view meets, and with `lines` the
/// lines too. Only another chart hides the number of a line.
fn signsIn(a: Allocator, c: *const Shown, view: viewsigns.View, lines: bool) ![]const coverage.signs.AreaSign {
    const reach = view.reach();
    const nw = tile.tileToLonLat(view.center[0] - reach[0], view.center[1] - reach[1], 0, 0, 0, 1);
    const se = tile.tileToLonLat(view.center[0] + reach[0], view.center[1] + reach[1], 0, 0, 0, 1);
    const cell = c.ref.cell;
    const streams = c.ref.portrayal orelse return &.{};
    const bounds = c.ref.feat_bbox orelse return &.{};
    var tmp = std.heap.ArenaAllocator.init(a);
    defer tmp.deinit();
    var out = std.ArrayList(coverage.signs.AreaSign).empty;
    for (cell.features, streams, bounds, 0..) |f, stream, box, i| {
        if ((f.prim != 3 and !(lines and f.prim == 2)) or stream == null) continue;
        // A chart over the 180th meridian goes on past 180 degrees.
        const meets = if (box) |b| for ([_]f64{ 0, 360, -360 }) |turn| {
            if (b[0] <= se[0] + turn and b[2] >= nw[0] + turn and b[1] <= nw[1] and b[3] >= se[1]) break true;
        } else false else true;
        if (!meets) continue;
        defer _ = tmp.reset(.retain_capacity);
        if (c.ref.lazy_geometry) |g| {
            if (try g.signOf(cell, i, stream.?)) |s| try out.append(a, s);
        } else if (try scene.signOf(a, tmp.allocator(), cell, c.ref.geo, i, stream.?)) |s| try out.append(a, s);
    }
    return out.items;
}
