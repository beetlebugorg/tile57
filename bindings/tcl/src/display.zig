//! The display items at a point of a cell: `$c display LON LAT ZOOM`. Each
//! item is a dict with the keys kind, id, color, viewing_group, viewing_groups,
//! priority, plane, class, and feature (the index).
//!
//! The items come from the instruction stream of each feature that the view
//! shows at the point, with the settings of the chart. At an edge of an area,
//! a line is there only when the view draws it on that edge. The view draws some
//! things in its own way, so those items come from the code of the view: the
//! digits of the soundings (`render.sndfrm`), the text of the labels
//! (`scene.labelText`), a new object with its own symbol instruction
//! (`scene.newObjectDrawing`), and the order (`render.paint`).

const std = @import("std");
const ztcl = @import("ztcl");
const tile57 = @import("tile57");
const binding = @import("binding.zig");

const Interp = ztcl.interp.Interp;
const Value = ztcl.value.Value;
const Error = ztcl.interp.Error;
const Item = tile57.portray.Item;
const Context = tile57.portray.Context;
const Hit = tile57.Chart.QueryHit;
const paint = tile57.render.paint;
const s57 = tile57.formats.s57;
const band = tile57.band;

/// The viewing group of the safety contour, which the view draws as its own
/// line.
const SAFETY_CONTOUR_VG = "13010";

const Row = struct {
    item: Item,
    class: []const u8,
    feature: u32,
    key: u32,

    fn before(_: void, x: Row, y: Row) bool {
        return x.key < y.key;
    }
};

const List = struct {
    a: std.mem.Allocator,
    ctx: Context,
    official: bool = false,
    rows: std.ArrayList(Row) = .empty,

    fn add(l: *List, layer: paint.Layer, item: Item, class: []const u8, feature: u32, priority: i64, plane: i64) !void {
        try l.rows.append(l.a, .{
            .item = item,
            .class = class,
            .feature = feature,
            .key = paint.key(layer, priority, plane, l.ctx.radar_overlay),
        });
    }

    /// One symbol item for each digit and mark of a sounding, as `like`.
    fn sounding(l: *List, s: tile57.render.query.Sounding, like: Item, class: []const u8, feature: u32, priority: i64, plane: i64) !void {
        const prefix: []const u8 = if (s.depth_m <= l.ctx.safety_depth) "SOUNDS" else "SOUNDG";
        var names = std.mem.tokenizeScalar(u8, try tile57.render.sndfrm.syms(l.a, prefix, s.depth_m, s.swept, s.low_acc, false), ',');
        while (names.next()) |name| {
            var item = like;
            item.id = name;
            try l.add(.sounding, item, class, feature, priority, plane);
        }
    }

    /// The item of a hit that is about the chart, and no object of it: the
    /// overscale pattern, the limit of a scale, or that of an unofficial chart.
    fn aboutChart(l: *List, hit: Hit) !void {
        if (hit.class.len != 0 or !hit.parts.drawn) return;
        const vg = try std.fmt.allocPrint(l.a, "{d}", .{hit.vg});
        var item = Item{
            .kind = .line,
            .id = "simple",
            .color = "",
            .viewing_group = vg,
            .viewing_groups = vg,
            .priority = std.math.lossyCast(i32, hit.display_priority),
            .plane = if (hit.display_plane == 0) "UnderRadar" else "OverRadar",
            .instruction = 0,
        };
        switch (hit.vg) {
            band.OVERSCALE_VIEWING_GROUP => if (hit.parts.line) {
                item.color = "CHGRD";
            } else if (hit.parts.inside) {
                item.kind = .pattern;
                item.id = "OVERSC01";
            } else return,
            band.UNOFFICIAL_VIEWING_GROUP => if (hit.parts.line) {
                item.id = "NONHODAT";
            } else return,
            else => return,
        }
        const layer: paint.Layer = if (item.kind == .line) .line else .pattern;
        try l.add(layer, item, "", 0, hit.display_priority, hit.display_plane);
    }

    /// The items `list` of a feature.
    fn drawn(l: *List, list: []const Item, hit: Hit, class: []const u8, feature: u32, prim: u8) !void {
        var digits = false;
        for (list) |x| {
            var item = x;
            const safety = std.mem.eql(u8, item.viewing_group, SAFETY_CONTOUR_VG);
            const priority = item.priority;
            const plane = @intFromBool(std.mem.eql(u8, item.plane, "OverRadar"));
            const layer: paint.Layer = switch (item.kind) {
                .fill => .area,
                .pattern => .pattern,
                .line => .line,
                .symbol => .symbol,
                .text => .text,
            };
            if (item.kind == .text and !l.official) {
                item.id = try tile57.scene.labelText(l.a, class, item.id);
            }
            if (item.kind == .text and item.id.len == 0) continue;
            // An area is at the point only when the point is inside it.
            if ((item.kind == .fill or item.kind == .pattern) and !hit.parts.inside) continue;
            // The view leaves the limit of an area out on some edges, and it
            // draws the safety contour only between safe and unsafe water.
            if (item.kind == .line and !hit.parts.drawn) continue;
            // The number of a depth contour can be at the point without its line.
            if (item.kind == .line and prim == 2 and !safety and !hit.parts.line) continue;
            if (item.kind == .line and (if (safety) !hit.parts.safety else hit.parts.bareEdge())) continue;
            // The view composes the digits of a danger from its depth.
            if (item.kind == .symbol and isDigit(item.id)) {
                if (hit.soundings.len > 0) {
                    if (!digits) try l.sounding(hit.soundings[0], item, class, feature, priority, plane);
                    digits = true;
                    continue;
                }
                try l.add(.sounding, item, class, feature, priority, plane);
                continue;
            }
            try l.add(layer, item, class, feature, priority, plane);
        }
    }
};

const Scale = tile57.render.resolve.Scale;

fn isDigit(symbol: []const u8) bool {
    return std.mem.startsWith(u8, symbol, "SOUNDS") or std.mem.startsWith(u8, symbol, "SOUNDG");
}

/// `list` with no sign that the view leaves out because it lies outside of its
/// area at the scale.
fn shownSigns(a: std.mem.Allocator, cell: *const s57.Cell, fi: u32, raw: []const u8, list: []const Item, scale: ?Scale) ![]const Item {
    const s = scale orelse return list;
    const points = (try tile57.formats.s101.instructions.parse(a, raw)).points;
    var out = std.ArrayList(Item).empty;
    for (list) |item| {
        if (item.kind == .symbol and !try tile57.scene.signShows(a, cell.*, fi, points, item.id, s)) continue;
        try out.append(a, item);
    }
    return out.items;
}

/// The items of a new object that has its own symbol instruction.
fn newObject(a: std.mem.Allocator, p: tile57.formats.s101.instructions.Portrayal) ![]const Item {
    const vg = try std.fmt.allocPrint(a, "{d}", .{p.vg});
    const like = Item{
        .kind = .symbol,
        .id = "",
        .color = "",
        .viewing_group = vg,
        .viewing_groups = vg,
        .priority = std.math.lossyCast(i32, p.display_priority),
        .plane = if (p.plane == 0) "UnderRadar" else "OverRadar",
        .instruction = 0,
    };
    var out = std.ArrayList(Item).empty;
    if (p.fill_token) |color| {
        var item = like;
        item.kind = .fill;
        item.color = color;
        if (p.fill_paint) |own| item.priority = std.math.lossyCast(i32, own.priority);
        try out.append(a, item);
    }
    for (p.patterns) |name| {
        var item = like;
        item.kind = .pattern;
        item.id = name;
        try out.append(a, item);
    }
    for (p.lines) |line| {
        var item = like;
        item.kind = .line;
        const simple = for ([_][]const u8{ "solid", "dashed", "dotted" }) |s| {
            if (std.mem.eql(u8, line.style, s)) break true;
        } else false;
        item.id = if (simple) "simple" else line.style;
        if (simple) item.color = line.color;
        try out.append(a, item);
    }
    for (p.points) |point| {
        var item = like;
        item.id = point.symbol;
        try out.append(a, item);
    }
    for (p.texts) |text| {
        var item = like;
        item.kind = .text;
        item.id = text.text;
        item.color = text.color;
        if (text.group != 0) {
            // As in a rule: the group of the text, then the group of the object.
            item.viewing_group = try std.fmt.allocPrint(a, "{d}", .{text.group});
            item.viewing_groups = try std.fmt.allocPrint(a, "{d},{s}", .{ text.group, vg });
        }
        try out.append(a, item);
    }
    return out.items;
}

/// The items of `hits` in drawing order. `streams` has the instruction stream
/// of each feature of `cell`, for the settings `ctx`. `official` is the setting
/// official_text of the mariner. `scale` is that of the view, or null for the
/// signs of each scale.
pub fn items(it: *Interp, cell: *const s57.Cell, streams: []const ?[]const u8, hits: []const Hit, ctx: Context, official: bool, scale: ?Scale) Error!Value {
    var l = List{ .a = it.alloc(), .ctx = ctx, .official = official };
    for (hits) |hit| {
        const fi = hit.feature orelse {
            l.aboutChart(hit) catch return error.OutOfMemory;
            continue;
        };
        if (fi >= cell.features.len) continue;
        const f = cell.features[fi];
        const class = try binding.classOf(it, cell, fi);
        if (f.objl == binding.objl_soundg) {
            // No rule portrays SOUNDG: the view draws its depths by itself.
            const group: []const u8 = if (hit.vg == 0) "" else try std.fmt.allocPrint(l.a, "{d}", .{hit.vg});
            const like = Item{
                .kind = .symbol,
                .id = "",
                .color = "",
                .viewing_group = group,
                .viewing_groups = group,
                .priority = std.math.lossyCast(i32, hit.display_priority),
                // The tile says "over" always. Sounding.lua says it only with
                // the radar setting on.
                .plane = if (hit.display_plane == 0 or !ctx.radar_overlay) "UnderRadar" else "OverRadar",
                .instruction = 0,
            };
            for (hit.soundings) |s| if (s.hit)
                l.sounding(s, like, class, fi, hit.display_priority, hit.display_plane) catch return error.OutOfMemory;
            continue;
        }
        if (tile57.scene.newObjectDrawing(l.a, f) catch return error.OutOfMemory) |p| {
            l.drawn(newObject(l.a, p) catch return error.OutOfMemory, hit, class, fi, f.prim) catch return error.OutOfMemory;
            continue;
        }
        const raw = (if (fi < streams.len) streams[fi] else null) orelse continue;
        const all = tile57.portray.items(l.a, raw) catch return error.OutOfMemory;
        const shown = shownSigns(l.a, cell, fi, raw, all, scale) catch return error.OutOfMemory;
        l.drawn(shown, hit, class, fi, f.prim) catch return error.OutOfMemory;
    }
    // The sort is stable: equal keys keep the order of the features.
    std.mem.sort(Row, l.rows.items, {}, Row.before);
    const out = try l.a.alloc(Value, l.rows.items.len);
    for (l.rows.items, out) |r, *o| o.* = try binding.listVal(it, &.{
        try binding.strVal(it, "kind"),           try binding.strVal(it, @tagName(r.item.kind)),
        try binding.strVal(it, "id"),             try binding.strVal(it, r.item.id),
        try binding.strVal(it, "color"),          try binding.strVal(it, r.item.color),
        try binding.strVal(it, "viewing_group"),  try binding.strVal(it, r.item.viewing_group),
        try binding.strVal(it, "viewing_groups"), try binding.strVal(it, r.item.viewing_groups),
        try binding.strVal(it, "priority"),       .{ .int = r.item.priority },
        try binding.strVal(it, "plane"),          try binding.strVal(it, r.item.plane),
        try binding.strVal(it, "class"),          try binding.strVal(it, r.class),
        try binding.strVal(it, "feature"),        .{ .int = r.feature },
    });
    return binding.listVal(it, out);
}
