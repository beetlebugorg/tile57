//! One draw with `render.vector.ColorRows` gives the calls and the colors of three
//! draws, one for each palette, on the sample chart.

const std = @import("std");
const s57 = @import("s57");
const portray = @import("portray");
const scene = @import("scene");
const render = @import("render");
const tiles = @import("tiles");
const colorprofile_registry = @import("colorprofile_registry");

const vector = render.vector;

/// A sign has no color of its own.
const no_color = 0;

/// One color of a call, and a hash of all else in the call
const Call = struct { rest: u64, color: vector.CColor };

const Recorder = struct {
    a: std.mem.Allocator,
    calls: std.ArrayList(Call) = .empty,
    failed: bool = false,

    fn add(ctx: ?*anyopaque, kind: u8, color: vector.CColor, parts: []const []const u8) void {
        const r: *Recorder = @ptrCast(@alignCast(ctx.?));
        var h = std.hash.Wyhash.init(kind);
        for (parts) |p| h.update(p);
        r.calls.append(r.a, .{ .rest = h.final(), .color = color }) catch {
            r.failed = true;
        };
    }
    fn world(rings: *const vector.CWorldRings) []const u8 {
        return std.mem.sliceAsBytes(rings.pts[0..rings.n]);
    }
    fn fillArea(ctx: ?*anyopaque, _: *const vector.CFeature, rings: *const vector.CWorldRings, color: vector.CColor, _: c_int) callconv(.c) void {
        add(ctx, 0, color, &.{world(rings)});
    }
    fn strokeLine(ctx: ?*anyopaque, _: *const vector.CFeature, rings: *const vector.CWorldRings, w: f32, on: f32, off: f32, color: vector.CColor) callconv(.c) void {
        add(ctx, 1, color, &.{ world(rings), std.mem.asBytes(&[3]f32{ w, on, off }) });
    }
    fn drawSymbol(ctx: ?*anyopaque, _: *const vector.CFeature, at: vector.CWorldPt, rings: *const vector.CLocalRings, color: vector.CColor, _: c_int, _: f32, _: vector.CRotAlign) callconv(.c) void {
        add(ctx, 2, color, &.{ std.mem.asBytes(&[2]f64{ at.x, at.y }), std.mem.sliceAsBytes(rings.pts[0..rings.n]) });
    }
    fn drawSprite(ctx: ?*anyopaque, _: *const vector.CFeature, name: [*]const u8, len: usize, at: vector.CWorldPt, _: f32, _: vector.CRotAlign, _: f32, _: f32) callconv(.c) void {
        add(ctx, 4, no_color, &.{ std.mem.asBytes(&[2]f64{ at.x, at.y }), name[0..len] });
    }
    fn drawText(_: ?*anyopaque, _: *const vector.CFeature, _: vector.CWorldPt, _: *const vector.CLocalRings, _: vector.CColor, _: vector.CColor, _: f32, _: vector.CRotAlign, _: i32) callconv(.c) void {}
    fn drawTextStr(ctx: ?*anyopaque, _: *const vector.CFeature, at: vector.CWorldPt, _: f32, _: f32, text: [*]const u8, len: usize, _: f32, _: f32, _: vector.CRotAlign, color: vector.CColor, _: vector.CColor, _: i32, _: i32) callconv(.c) void {
        add(ctx, 3, color, &.{ std.mem.asBytes(&[2]f64{ at.x, at.y }), text[0..len] });
    }
};

test "one draw with color rows has the calls and the colors of a draw for each palette" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = try s57.parseCell(std.testing.allocator, @embedFile("sample_chart"));
    defer cell.deinit();
    const streams = try portray.portrayCellWith(a, &cell, "", .{});
    var colors = try render.resolve.Colors.init(a, colorprofile_registry.entries[0].bytes);
    const settings: render.resolve.Settings = .{ .display_other = true };
    const zoom = 14;
    const t = tiles.tile.tileAt(-76.4767, 38.9763, zoom);

    var color_rows: vector.ColorRows = .{ .a = a };
    var recs: [4]Recorder = @splat(.{ .a = a });
    for (&recs, [_]render.resolve.PaletteId{ .day, .dusk, .night, .day }, 0..) |*r, palette, k| {
        const cb: vector.CSurface = .{ .ctx = r, .fill_area = Recorder.fillArea, .stroke_line = Recorder.strokeLine, .draw_symbol = Recorder.drawSymbol, .draw_text = Recorder.drawText, .draw_text_str = Recorder.drawTextStr, .draw_sprite = Recorder.drawSprite };
        var vs = vector.VectorSurface.init(a, &colors, palette, &settings, &cb);
        vs.view_zoom = zoom;
        if (k == 3) vs.color_rows = &color_rows;
        const surf = vs.asSurface();
        try surf.beginScene(zoom);
        vs.setTile(zoom, t.x, t.y);
        try scene.appendTile(surf, a, &.{.{ .cell = &cell, .portrayal = streams }}, zoom, t.x, t.y, false);
        _ = try surf.endScene(a);
        try std.testing.expect(!r.failed);
    }
    try std.testing.expect(!color_rows.failed);
    const one = recs[3].calls.items;
    var kinds: usize = 0;
    for (recs[0..3], 0..) |r, k| {
        try std.testing.expectEqual(one.len, r.calls.items.len);
        for (one, r.calls.items) |m, c| {
            try std.testing.expectEqual(c.rest, m.rest);
            if (c.color == no_color) {
                try std.testing.expectEqual(c.color, m.color);
                continue;
            }
            try std.testing.expectEqual(c.color, color_rows.colorsOf(m.color)[k]);
            if (k == 1 and c.color != color_rows.colorsOf(m.color)[0]) kinds += 1;
        }
    }
    // Control: there are many calls, and dusk has colors of its own.
    try std.testing.expect(one.len > 200 and kinds > 100);
}
