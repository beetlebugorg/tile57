//! A retained drawing of one resolved view. Record after symbol layout,
//! line dashing and label selection, so a damaged strip cannot move a
//! label, restart a dash, or hide a light whose origin is outside it.
//! Coordinates, pattern phase and winding stay in the original frame.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT

const std = @import("std");
const spatial = @import("tiles").spatial;
const cv = @import("canvas.zig");
const raster = @import("raster.zig");
const Raster = raster.RasterCanvas;
const Allocator = std.mem.Allocator;

pub const Rect = struct {
    x: u32,
    y: u32,
    w: u32,
    h: u32,

    pub fn valid(r: Rect, w: u32, h: u32) bool {
        return r.w > 0 and r.h > 0 and r.x < w and r.y < h and r.w <= w - r.x and r.h <= h - r.y;
    }

    fn box(r: Rect) spatial.Box {
        return .{ @floatFromInt(r.x), @floatFromInt(r.y), @floatFromInt(r.x + r.w), @floatFromInt(r.y + r.h) };
    }
};

const Draw = struct {
    edges: []const raster.Edge,
    mask: ?Raster.Mask = null,
    paint: Raster.Paint,
    rule: cv.FillRule,
    bounds: [4]f32,
};

pub const Patch = struct {
    /// Straight-alpha RGBA8. Rows have rect.w * 4 bytes.
    pixels: []u8,
    rect: Rect,
    draws: usize,

    pub fn deinit(patch: Patch, a: Allocator) void {
        a.free(patch.pixels);
    }
};

pub const Frame = struct {
    arena: std.heap.ArenaAllocator,
    w: u32,
    h: u32,
    background: cv.Color,
    draws: std.ArrayList(Draw) = .empty,
    patterns: std.AutoHashMapUnmanaged(usize, *const cv.Pattern) = .empty,
    index: ?spatial.Index = null,

    pub fn init(a: Allocator, w: u32, h: u32, bg: cv.Color) !Frame {
        // Every integer pixel boundary must be distinct in f32.
        if (w == 0 or h == 0 or w > 1 << 24 or h > 1 << 24) return error.InvalidView;
        return .{ .arena = .init(a), .w = w, .h = h, .background = bg };
    }

    pub fn deinit(f: *Frame) void {
        f.arena.deinit();
        f.* = undefined;
    }

    /// The recording canvas uses scratch for one draw at a time. End the
    /// recording with finish. A published frame owns all the data needed
    /// by paint, even if the chart or its symbols have since been freed.
    pub fn recorder(f: *Frame, scratch: Allocator) Raster {
        std.debug.assert(f.index == null);
        return Raster.recording(scratch, f.w, f.h, .{ .ptr = f, .add = add, .fast = fastMask, .direct = directLine });
    }

    fn copyPattern(f: *Frame, src: *const cv.Pattern) !*const cv.Pattern {
        const a = f.arena.allocator();
        const entry = try f.patterns.getOrPut(a, @intFromPtr(src.rgba.ptr));
        var pixels: ?[]const u8 = null;
        if (entry.found_existing) {
            const prev = entry.value_ptr.*;
            if (std.mem.eql(u8, prev.rgba, src.rgba)) {
                if (prev.w == src.w and prev.h == src.h and prev.ox == src.ox and prev.oy == src.oy) return prev;
                pixels = prev.rgba;
            }
        }
        const copy = try a.create(cv.Pattern);
        copy.* = src.*;
        copy.rgba = pixels orelse try a.dupe(u8, src.rgba);
        entry.value_ptr.* = copy;
        return copy;
    }

    fn horizontal(edges: []const raster.Edge) [2]f32 {
        var left: f32 = std.math.floatMax(f32);
        var right: f32 = -std.math.floatMax(f32);
        for (edges) |e| {
            left = @min(left, e.x0, e.x1);
            right = @max(right, e.x0, e.x1);
        }
        // Include fractional coverage at a crossing rounded to a pixel
        // boundary. A segment may span the view without an endpoint in it.
        const margin = 1 + 8 * std.math.floatEps(f32) * @max(@abs(left), @abs(right));
        left -= margin;
        right += margin;
        return .{ left, right };
    }

    fn directLine(ctx: *anyopaque, rc: *Raster, line: []const cv.Point, radius: f32, paint: Raster.Paint) cv.Error!bool {
        const f: *Frame = @ptrCast(@alignCast(ctx));
        std.debug.assert(f.index == null);
        var bounds: [4]f32 = undefined;
        const mask = (try rc.lineMask(f.arena.allocator(), line, radius, &bounds)) orelse return false;
        try f.draws.append(f.arena.allocator(), .{
            .mask = mask,
            .edges = &.{},
            .paint = paint,
            .rule = .nonzero,
            .bounds = bounds,
        });
        return true;
    }

    // Dense nonzero outlines can cost more in edges than in exact per-pixel coverage.
    fn fastMask(ctx: *anyopaque, edges: []const raster.Edge, paint: Raster.Paint, rule: cv.FillRule, ymin: f32, ymax: f32) cv.Error!bool {
        if (paint != .solid or rule != .nonzero or edges.len < 24) return false;
        const f: *Frame = @ptrCast(@alignCast(ctx));
        std.debug.assert(f.index == null);
        const y: u32 = @intFromFloat(@max(0, @floor(ymin)));
        const y1: u32 = @intFromFloat(@min(@as(f32, @floatFromInt(f.h)), @ceil(ymax)));
        if (y1 <= y or y1 - y > 64) return false;
        const left, const right = horizontal(edges);
        const wf: f32 = @floatFromInt(f.w);
        if (left < 2 or left >= wf) return false;
        const x: u32 = @intFromFloat(@floor(left));
        const x1: u32 = @intFromFloat(@min(wf, @ceil(right)));
        const a = f.arena.allocator();
        const mask = try Raster.compact(a, edges, x, y, x1 - x, y1 - y, f.w) orelse return false;
        try f.draws.append(a, .{ .edges = &.{}, .mask = mask, .paint = paint, .rule = rule, .bounds = .{ left, ymin, right, ymax } });
        return true;
    }

    fn add(ctx: *anyopaque, edges: []const raster.Edge, paint: Raster.Paint, rule: cv.FillRule, ymin: f32, ymax: f32) cv.Error!void {
        const f: *Frame = @ptrCast(@alignCast(ctx));
        std.debug.assert(f.index == null);
        const a = f.arena.allocator();
        const left, const right = horizontal(edges);
        if (right <= 0 or left >= @as(f32, @floatFromInt(f.w))) return;
        const owned: Raster.Paint = switch (paint) {
            .solid => paint,
            .pattern => |p| .{ .pattern = try f.copyPattern(p) },
        };
        try f.draws.append(a, .{
            .edges = try a.dupe(raster.Edge, edges),
            .paint = owned,
            .rule = rule,
            .bounds = .{ left, ymin, right, ymax },
        });
    }

    pub fn finish(f: *Frame) !void {
        if (f.index != null) return error.AlreadyFinished;
        const full = f.fullRect();
        var index = try spatial.Index.init(f.arena.allocator(), f.draws.items.len, full.box());
        for (f.draws.items, 0..) |op, i| {
            const b = op.bounds;
            index.add(i, .{ b[0], b[1], b[2], b[3] }, false);
        }
        index.finish();
        f.index = index;
    }

    pub fn fullRect(f: *const Frame) Rect {
        return .{ .x = 0, .y = 0, .w = f.w, .h = f.h };
    }

    pub fn count(f: *const Frame) usize {
        return f.draws.items.len;
    }

    pub fn paintRect(f: *const Frame, a: Allocator, r: Rect) !Patch {
        const index = if (f.index) |*ix| ix else return error.UnfinishedFrame;
        if (!r.valid(f.w, f.h)) return error.InvalidView;
        var rc = try Raster.initWindow(a, r.x, r.y, r.w, r.h);
        defer rc.deinit();
        rc.clear(f.background);
        const q = r.box();
        var hit = index.query(q, null);
        var painted: usize = 0;
        while (hit.next()) |i| {
            const op = &f.draws.items[i];
            const b = op.bounds;
            if (b[0] >= q[2] or b[1] >= q[3] or b[2] <= q[0] or b[3] <= q[1]) continue;
            if (op.mask) |m| rc.shade(m, op.paint) else try rc.sweep(op.edges, op.paint, op.rule, b[1], b[3]);
            painted += 1;
        }
        const pixels = rc.px;
        rc.px = &.{};
        return .{ .pixels = pixels, .rect = r, .draws = painted };
    }
};

const t = std.testing;

fn expectPatch(rc: *const Raster, frame: *const Frame, r: Rect) !void {
    const patch = try frame.paintRect(t.allocator, r);
    defer patch.deinit(t.allocator);
    const bytes = @as(usize, r.w) * 4;
    for (0..r.h) |y| {
        const start = ((r.y + y) * rc.w + r.x) * 4;
        try t.expectEqualSlices(u8, rc.px[start..][0..bytes], patch.pixels[y * bytes ..][0..bytes]);
    }
}

fn draw(canvas: cv.Canvas, pat: *const cv.Pattern) !void {
    const path = [_]cv.Point{
        .{ .x = -34.15, .y = 3.5 },     .{ .x = 173.375, .y = -7.5 },
        .{ .x = 132.875, .y = 119.75 }, .{ .x = -90.1875, .y = 78.75 },
    };
    const inner = [_]cv.Point{
        .{ .x = 18.125, .y = 18.25 }, .{ .x = 49.125, .y = 72.5 },
        .{ .x = 98.125, .y = 24.25 }, .{ .x = 18.125, .y = 18.25 },
    };
    const blue = cv.Color{ .r = 32, .g = 40, .b = 197, .a = 127 };
    const paper = cv.Color{ .r = 224, .g = 230, .b = 240 };
    try canvas.fillPath(&.{ &path, &inner }, blue, .even_odd);
    try canvas.fillPattern(&.{&path}, pat);
    try canvas.strokePath(&.{&inner}, 4.75, .{ 9.25, 2.5 }, paper);
    try canvas.drawGlyphRun(&.{
        .rings = &.{&inner},
        .glyphs = &.{},
        .text = "X",
        .size = 14,
        .origin = inner[0],
        .color = blue,
        .halo = paper,
        .halo_w = 1.75,
    });
}

test "damage matches the original canvas pixel for pixel, including holes, phase, dash and halo" {
    const a = t.allocator;
    const bg = cv.Color{ .r = 115, .g = 138, .b = 120 };
    var frame = try Frame.init(a, 128, 96, bg);
    defer frame.deinit();
    try t.expectError(error.UnfinishedFrame, frame.paintRect(a, frame.fullRect()));
    var rc = try Raster.init(a, 128, 96);
    defer rc.deinit();
    rc.clear(bg);
    var pattern = [_]u8{ 1, 2, 3, 255, 4, 5, 6, 0, 7, 8, 9, 156, 11, 12, 13, 200 };
    const p = cv.Pattern{ .w = 2, .h = 2, .ox = -3, .oy = 11, .rgba = &pattern };
    try draw(rc.asCanvas(), &p);
    {
        var save = frame.recorder(a);
        defer save.deinit();
        try draw(save.asCanvas(), &p);
    }
    @memset(&pattern, 0);
    try frame.finish();
    try t.expectError(error.AlreadyFinished, frame.finish());
    try t.expectError(error.InvalidView, frame.paintRect(a, .{ .x = 1, .y = 0, .w = 0, .h = 1 }));
    try t.expectError(error.InvalidView, frame.paintRect(a, .{ .x = 1, .y = 0, .w = 0xffffffff, .h = 1 }));
    try expectPatch(&rc, &frame, frame.fullRect());
    var rng = std.Random.DefaultPrng.init(7319);
    const rand = rng.random();
    for (0..120) |_| {
        const x = rand.uintLessThan(u32, rc.w);
        const y = rand.uintLessThan(u32, rc.h);
        try expectPatch(&rc, &frame, .{ .x = x, .y = y, .w = 1 + rand.uintLessThan(u32, rc.w - x), .h = 1 + rand.uintLessThan(u32, rc.h - y) });
    }
    try expectPatch(&rc, &frame, .{ .x = 127, .y = 95, .w = 1, .h = 1 });
}

test "only overlapping operations reach the sweep" {
    const a = t.allocator;
    var frame = try Frame.init(a, 2048, 80, .{ .r = 32, .g = 40, .b = 197 });
    defer frame.deinit();
    var save = frame.recorder(a);
    defer save.deinit();
    for (0..256) |i| {
        const x: f32 = @floatFromInt(i * 8);
        try save.asCanvas().fillPath(&.{&.{
            .{ .x = x, .y = 0 }, .{ .x = x + 3, .y = 0 }, .{ .x = x + 1, .y = 3 },
        }}, .{ .r = 255, .g = 255, .b = 255 }, .nonzero);
    }
    try frame.finish();
    const spot = try frame.paintRect(a, .{ .x = 1024, .y = 1, .w = 1, .h = 1 });
    defer spot.deinit(a);
    try t.expectEqual(@as(usize, 1), spot.draws);
    const empty = try frame.paintRect(a, .{ .x = 1024, .y = 12, .w = 32, .h = 32 });
    defer empty.deinit(a);
    try t.expectEqual(@as(usize, 0), empty.draws);
    try t.expectEqualSlices(u8, &.{ 32, 40, 197, 255 }, empty.pixels[0..4]);
}

test "a dense stroke keeps its coverage for clipped and translucent paint" {
    const a = t.allocator;
    const bg = cv.Color{ .r = 77, .g = 101, .b = 18, .a = 91 };
    const ink = cv.Color{ .r = 220, .g = 79, .b = 88, .a = 133 };
    var frame = try Frame.init(a, 24, 15, bg);
    defer frame.deinit();
    var rc = try Raster.init(a, 24, 15);
    defer rc.deinit();
    rc.clear(bg);
    var save = frame.recorder(a);
    defer save.deinit();
    var line: [25]cv.Point = undefined;
    for (&line, 0..) |*p, i| p.* = .{
        .x = 6.25 + @as(f32, @floatFromInt(i)) * 0.5,
        .y = if (i % 2 == 0) 7.125 else 8.625,
    };
    for ([_]f32{ 0, -6 }) |offset| {
        for (&line) |*p| p.x += offset;
        try rc.asCanvas().strokePath(&.{&line}, 2.75, null, ink);
        try save.asCanvas().strokePath(&.{&line}, 2.75, null, ink);
    }
    try frame.finish();
    try t.expectEqual(@as(usize, 2), frame.count());
    try t.expect(frame.draws.items[0].mask != null);
    try t.expect(frame.draws.items[1].mask == null);
    try expectPatch(&rc, &frame, frame.fullRect());
    for (0..15) |y| try expectPatch(&rc, &frame, .{ .x = 9, .y = @intCast(y), .w = 6, .h = 1 });
}

test "the outline and the short path agree at the ends, at a repeated point and on sample rows" {
    const a = t.allocator;
    const ink = cv.Color{ .r = 128, .g = 199, .b = 3, .a = 147 };
    const line = [_]cv.Point{
        .{ .x = 8.0, .y = 8.125 },
        .{ .x = 8.0, .y = 8.125 },
        .{ .x = 9.5, .y = 8.125 },
        .{ .x = 10.0, .y = 7.875 },
        .{ .x = 10.0, .y = 11.875 },
        .{ .x = 10.000001, .y = 8.125001 },
        .{ .x = 8.0, .y = 8.125 },
    };
    for ([_]f32{ 0.25, 1.209375, 3.628, 4 }) |width| {
        const bg = cv.Color{ .r = 84, .g = 110, .b = 229 };
        var frame = try Frame.init(a, 24, 17, bg);
        defer frame.deinit();
        var rc = try Raster.init(a, 24, 17);
        defer rc.deinit();
        rc.clear(bg);
        var recorder = frame.recorder(a);
        defer recorder.deinit();
        try rc.asCanvas().strokePath(&.{&line}, width, null, ink);
        try recorder.asCanvas().strokePath(&.{&line}, width, null, ink);
        try t.expectEqual(@as(usize, 0), recorder.edges.items.len);
        try frame.finish();
        try t.expectEqual(@as(usize, 1), frame.count());
        try t.expect(frame.draws.items[0].mask != null);
        try expectPatch(&rc, &frame, frame.fullRect());
        for (0..17) |y| try expectPatch(&rc, &frame, .{ .x = 6, .y = @intCast(y), .w = 7, .h = 1 });
    }
}
