//! Count callbacks while timing the view. In a separate untimed pass
//! fingerprint their contents, including paint order and pattern pixels.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const cb = @import("tile57").render.cb_canvas;

pub const Counts = struct {
    fills: u64 = 0,
    strokes: u64 = 0,
    patterns: u64 = 0,
    glyphs: u64 = 0,
    vertices: u64 = 0,
    invalid: bool = false,
    fingerprint: ?u64 = null,

    fn bytes(self: *Counts, value: []const u8) void {
        self.fingerprint = std.hash.Wyhash.hash(self.fingerprint.?, value);
    }

    fn account(ctx: ?*anyopaque, r: *const cb.CRings, op: u8, params: anytype) *Counts {
        const self: *Counts = @ptrCast(@alignCast(ctx.?));
        self.vertices += r.n;
        if (self.fingerprint == null) return self;
        if (r.ring_count != 0 and r.ring_starts[0] != 0) self.invalid = true;
        var first: u32 = 0;
        const starts = r.ring_starts[0..r.ring_count];
        for (starts) |at| {
            if (at < first or at > r.n) self.invalid = true;
            first = at;
        }
        const pts = r.pts[0..r.n];
        for (pts) |pt| if (!std.math.isFinite(pt.x) or !std.math.isFinite(pt.y)) {
            self.invalid = true;
            break;
        };
        self.bytes(&.{op});
        inline for (params) |p| self.bytes(std.mem.asBytes(&p));
        self.bytes(std.mem.sliceAsBytes(starts));
        self.bytes(std.mem.sliceAsBytes(pts));
        return self;
    }

    fn fill(ctx: ?*anyopaque, r: *const cb.CRings, color: cb.CColor, even: c_int) callconv(.c) void {
        account(ctx, r, 'F', .{ color, even }).fills += 1;
    }

    fn stroke(ctx: ?*anyopaque, r: *const cb.CRings, width: f32, on: f32, off: f32, color: cb.CColor) callconv(.c) void {
        const self = account(ctx, r, 'S', .{ color, width, on, off });
        self.strokes += 1;
        if (!std.math.isFinite(width) or !std.math.isFinite(on) or !std.math.isFinite(off)) self.invalid = true;
    }

    fn pattern(ctx: ?*anyopaque, r: *const cb.CRings, w: u32, h: u32, rgba: [*]const u8) callconv(.c) void {
        const self = account(ctx, r, 'P', .{ w, h });
        self.patterns += 1;
        if (w == 0 or h == 0) self.invalid = true;
        if (self.fingerprint != null) self.bytes(rgba[0 .. @as(usize, w) * h * 4]);
    }

    fn glyphsDrawn(ctx: ?*anyopaque, r: *const cb.CRings, color: cb.CColor, outline: cb.CColor, halo: f32) callconv(.c) void {
        const self = account(ctx, r, 'G', .{ color, outline, halo });
        self.glyphs += 1;
        if (!std.math.isFinite(halo)) self.invalid = true;
    }

    pub fn table(self: *Counts) cb.CCanvas {
        return .{ .ctx = self, .fill_path = fill, .stroke_path = stroke, .fill_pattern = pattern, .draw_glyphs = glyphsDrawn };
    }
};

test "the same counts can describe different drawings" {
    const t = std.testing;
    const p = [_]cb.CPoint{ .{ .x = 0, .y = 1 }, .{ .x = 2, .y = 3 } };
    const r = cb.CRings{ .pts = &p, .n = 2, .ring_starts = &.{0}, .ring_count = 1 };
    var a = Counts{ .fingerprint = 0 };
    var b = a;
    var c = a;
    Counts.fill(&a, &r, 1, 0);
    Counts.stroke(&a, &r, 1, 0, 0, 2);
    Counts.stroke(&b, &r, 1, 0, 0, 2);
    Counts.fill(&b, &r, 1, 0);
    Counts.fill(&c, &r, 5, 0);
    Counts.stroke(&c, &r, 1, 0, 0, 2);
    try t.expectEqual(a.vertices, b.vertices);
    try t.expect(a.fingerprint != b.fingerprint);
    try t.expect(a.fingerprint != c.fingerprint);
}
