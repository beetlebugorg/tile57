//! RasterCanvas: a scanline anti-aliased software rasterizer over an RGBA8
//! buffer, implementing the Canvas primitive seam. Nonzero-winding polygon
//! fill with 4x vertical subsampling + fractional horizontal coverage
//! (nanosvgrast is the prior art); strokes flatten to polygons (a quad per
//! segment + a disc per vertex = round joins AND round caps) and go through
//! the same fill, so one code path owns all coverage math.
//!
//! Pure std — no libc; testable everywhere.

const std = @import("std");
const Allocator = std.mem.Allocator;
const cv = @import("canvas.zig");

const SUBSAMPLES = 4;
const SUB_WEIGHT: f32 = 1.0 / @as(f32, SUBSAMPLES);
/// A shorter run of whole pixels goes the way of the other pixels.
const min_run = 8;

// One polygon edge, normalized so y0 < y1; `dir` keeps the original
// orientation (+1 downward, -1 upward) for the winding count. Horizontal
// edges contribute nothing to scanline crossings and are dropped at build.
pub const Edge = struct { x0: f32, y0: f32, x1: f32, y1: f32, dir: i32 };

const Crossing = struct { x: f32, dir: i32 };

/// Most rows cross a few edges, and there a sort with no set-up is fastest.
fn sortCrossings(items: []Crossing) void {
    const byX = struct {
        fn lt(_: void, l: Crossing, r: Crossing) bool {
            return l.x < r.x;
        }
    }.lt;
    if (items.len <= 24) std.sort.insertion(Crossing, items, {}, byX) else std.mem.sort(Crossing, items, {}, byX);
}

pub const RasterCanvas = struct {
    a: Allocator,
    w: u32,
    h: u32,
    /// Straight-alpha RGBA8, row-major, y down. init() leaves it transparent
    /// black; clear() floods an opaque background (NODTA for chart scenes).
    px: []u8,
    // A patch uses absolute pixel coordinates until the final store.
    // Shifting the edges before the sweep can change antialiasing.
    left: u32 = 0,
    top: u32 = 0,
    record: ?Recorder = null,

    // Reuse untranslated offsets while the join radius stays the same.
    disc_radius: ?f32 = null,
    disc_offsets: [64]cv.Point = undefined,

    // Per-draw scratch, reused across calls.
    edges: std.ArrayList(Edge) = .empty,
    active: std.ArrayList(Edge) = .empty,
    crossings: std.ArrayList(Crossing) = .empty,
    spans: std.ArrayList(Span) = .empty,
    runs: std.ArrayList([2]usize) = .empty,
    sorted: std.ArrayList(Edge) = .empty,
    ends: std.ArrayList(u32) = .empty,
    masks: std.ArrayList(f32) = .empty,
    /// The coverage of the pixels of one row. Zero outside of a row.
    cov: []f32,
    /// The part of `cov` that the row touched. A chart is thousands of small
    /// shapes, so a step over the whole width for each of their rows would
    /// be most of the time of a picture.
    cov_lo: usize = std.math.maxInt(usize),
    cov_hi: usize = 0,

    pub const Recorder = struct {
        ptr: *anyopaque,
        // True when the receiver has kept the whole stroke.
        direct: ?*const fn (*anyopaque, *RasterCanvas, []const cv.Point, f32, Paint) cv.Error!bool = null,
        fast: ?*const fn (*anyopaque, []const Edge, Paint, cv.FillRule, f32, f32) cv.Error!bool = null,
        add: *const fn (*anyopaque, []const Edge, Paint, cv.FillRule, f32, f32) cv.Error!void,
    };

    /// Feed sorted edges to the owner of a retained view. No pixels are
    /// allocated. The recorder copies everything that it will need later.
    pub fn recording(a: Allocator, w: u32, h: u32, recorder: Recorder) RasterCanvas {
        return .{ .a = a, .w = w, .h = h, .px = &.{}, .cov = &.{}, .record = recorder };
    }

    const vtable = cv.Canvas.VTable{
        .fillPath = fillPathImpl,
        .fillPattern = fillPatternImpl,
        .strokePath = strokePathImpl,
        .drawGlyphRun = drawGlyphRunImpl,
    };

    pub fn init(a: Allocator, w: u32, h: u32) !RasterCanvas {
        return initWindow(a, 0, 0, w, h);
    }

    pub fn initWindow(a: Allocator, x: u32, y: u32, w: u32, h: u32) !RasterCanvas {
        const right = std.math.add(u32, x, w) catch return error.OutOfMemory;
        _ = std.math.add(u32, y, h) catch return error.OutOfMemory;
        const count = std.math.mul(usize, w, h) catch return error.OutOfMemory;
        const px = try a.alloc(u8, std.math.mul(usize, count, 4) catch return error.OutOfMemory);
        errdefer a.free(px);
        @memset(px, 0);
        const cov = try a.alloc(f32, right);
        @memset(cov, 0);
        return .{ .a = a, .w = w, .h = h, .px = px, .cov = cov, .left = x, .top = y };
    }

    pub fn deinit(self: *RasterCanvas) void {
        self.a.free(self.px);
        self.a.free(self.cov);
        self.edges.deinit(self.a);
        self.active.deinit(self.a);
        self.crossings.deinit(self.a);
        self.spans.deinit(self.a);
        self.runs.deinit(self.a);
        self.sorted.deinit(self.a);
        self.ends.deinit(self.a);
        self.masks.deinit(self.a);
    }

    pub fn asCanvas(self: *RasterCanvas) cv.Canvas {
        return .{ .ptr = self, .vtable = &vtable };
    }

    /// Flood the whole buffer with an opaque color (the scene background).
    pub fn clear(self: *RasterCanvas, color: cv.Color) void {
        var i: usize = 0;
        while (i < self.px.len) : (i += 4) {
            self.px[i] = color.r;
            self.px[i + 1] = color.g;
            self.px[i + 2] = color.b;
            self.px[i + 3] = 255;
        }
    }

    fn sp(ctx: *anyopaque) *RasterCanvas {
        return @ptrCast(@alignCast(ctx));
    }

    // ---- Canvas impl --------------------------------------------------------

    fn fillPathImpl(ctx: *anyopaque, rings: []const []const cv.Point, color: cv.Color, rule: cv.FillRule) cv.Error!void {
        const self = sp(ctx);
        self.edges.clearRetainingCapacity();
        for (rings) |ring| try self.addRing(ring);
        try self.rasterize(.{ .solid = color }, rule);
    }

    fn fillPatternImpl(ctx: *anyopaque, rings: []const []const cv.Point, pattern: *const cv.Pattern) cv.Error!void {
        const self = sp(ctx);
        if (pattern.w == 0 or pattern.h == 0) return;
        self.edges.clearRetainingCapacity();
        for (rings) |ring| try self.addRing(ring);
        try self.rasterize(.{ .pattern = pattern }, .nonzero);
    }

    fn strokePathImpl(ctx: *anyopaque, lines: []const []const cv.Point, width_px: f32, dash: ?[2]f32, color: cv.Color) cv.Error!void {
        const self = sp(ctx);
        if (!(width_px > 0)) return;
        if (color.a != 0 and lines.len == 1 and dash == null) {
            if (self.record) |sink| {
                if (sink.direct) |direct| if (try direct(sink.ptr, self, lines[0], width_px / 2, .{ .solid = color })) return;
            } else if (self.left == 0 and self.top == 0) {
                var bounds: [4]f32 = undefined;
                if (try self.lineMask(try self.maskMemory(@as(usize, @min(lines[0].len, 512)) * 16), lines[0], width_px / 2, &bounds)) |m| return self.shade(m, .{ .solid = color });
            }
        }
        self.edges.clearRetainingCapacity();
        for (lines) |line| {
            if (dash) |d| {
                try self.strokeDashed(line, width_px, d);
            } else {
                try self.strokeRun(line, width_px, .round);
            }
        }
        try self.rasterize(.{ .solid = color }, .nonzero);
    }

    // A raster canvas paints the run's pre-flattened outlines: halo as an
    // under-stroke, glyph bodies as nonzero fills.
    fn drawGlyphRunImpl(ctx: *anyopaque, run: *const cv.GlyphRun) cv.Error!void {
        if (run.halo) |hc| try strokePathImpl(ctx, run.rings, run.halo_w * 2, null, hc);
        try fillPathImpl(ctx, run.rings, run.color, .nonzero);
    }

    // ---- edge building ------------------------------------------------------

    fn addEdge(self: *RasterCanvas, p: cv.Point, q: cv.Point) !void {
        if (p.y == q.y) return; // horizontal: no crossings
        if (p.y < q.y) {
            try self.edges.append(self.a, .{ .x0 = p.x, .y0 = p.y, .x1 = q.x, .y1 = q.y, .dir = 1 });
        } else {
            try self.edges.append(self.a, .{ .x0 = q.x, .y0 = q.y, .x1 = p.x, .y1 = p.y, .dir = -1 });
        }
    }

    // A closed ring (last->first edge added implicitly if not explicit).
    fn addRing(self: *RasterCanvas, ring: []const cv.Point) !void {
        if (ring.len < 3) return;
        var i: usize = 0;
        while (i + 1 < ring.len) : (i += 1) try self.addEdge(ring[i], ring[i + 1]);
        const first = ring[0];
        const last = ring[ring.len - 1];
        if (first.x != last.x or first.y != last.y) try self.addEdge(last, first);
    }

    // ---- stroke flattening ----------------------------------------------------

    // One solid run: a quad per segment + a disc per vertex (round joins/caps).
    // Both are emitted CLOCKWISE (negative shoelace, y down) so overlapping
    // pieces reinforce under nonzero winding instead of cancelling.
    fn strokeRun(self: *RasterCanvas, line: []const cv.Point, width_px: f32, cap: enum { round, butt }) !void {
        if (line.len == 0) return;
        const r = width_px / 2;
        var any = false;
        for (0..line.len - 1) |i| {
            const p = line[i];
            const q = line[i + 1];
            const dx = q.x - p.x;
            const dy = q.y - p.y;
            const len = @sqrt(dx * dx + dy * dy);
            if (len < 1e-6) continue;
            any = true;
            if (self.outside(@min(p.x, q.x) - r, @min(p.y, q.y) - r, @max(p.x, q.x) + r, @max(p.y, q.y) + r)) continue;
            // Unit normal r-scaled; ring p+n, q+n, q-n, p-n is CW for any
            // segment direction (n is d rotated by a fixed 90°).
            const nx = -dy / len * r;
            const ny = dx / len * r;
            try self.addEdge(.{ .x = p.x + nx, .y = p.y + ny }, .{ .x = q.x + nx, .y = q.y + ny });
            try self.addEdge(.{ .x = q.x + nx, .y = q.y + ny }, .{ .x = q.x - nx, .y = q.y - ny });
            try self.addEdge(.{ .x = q.x - nx, .y = q.y - ny }, .{ .x = p.x - nx, .y = p.y - ny });
            try self.addEdge(.{ .x = p.x - nx, .y = p.y - ny }, .{ .x = p.x + nx, .y = p.y + ny });
        }
        if (!any) return;
        // A mark of a dashed line ends at its length: a round cap would add the
        // width of the line to it.
        const discs = if (cap == .round) line else line[1 .. line.len - 1];
        for (discs) |v| if (!self.outside(v.x - r, v.y - r, v.x + r, v.y + r)) try self.addDisc(v, r);
    }

    /// True for a box with no pixel of the canvas, with a pixel to spare for
    /// the rounding. A closed piece of a stroke there changes no winding
    /// inside the canvas.
    fn outside(self: *const RasterCanvas, x0: f32, y0: f32, x1: f32, y1: f32) bool {
        return x1 < -1 or y1 < -1 or x0 > @as(f32, @floatFromInt(self.w)) + 1 or y0 > @as(f32, @floatFromInt(self.h)) + 1;
    }

    // Clockwise (y-down) disc approximation; segment count scales with radius
    // (deterministic formula) so joins stay round at chart line widths.
    fn ensureOffsets(self: *RasterCanvas, n: usize, r: f32) void {
        if (self.disc_radius == null or self.disc_radius.? != r) {
            for (1..n) |i| {
                const t = -2.0 * std.math.pi * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
                self.disc_offsets[i - 1] = .{ .x = r * @cos(t), .y = r * @sin(t) };
            }
            self.disc_radius = r;
        }
    }

    fn addDisc(self: *RasterCanvas, c: cv.Point, r: f32) !void {
        const n: usize = @intFromFloat(@max(8, @min(64, @ceil(r * 4))));
        self.ensureOffsets(n, r);
        const first = cv.Point{ .x = c.x + r, .y = c.y };
        var prev = first;
        for (self.disc_offsets[0 .. n - 1]) |offset| {
            const pt = cv.Point{ .x = c.x + offset.x, .y = c.y + offset.y };
            try self.addEdge(prev, pt);
            prev = pt;
        }
        // Rounding sin(-2*pi) can leave a gap through a subsample row.
        try self.addEdge(prev, first);
    }

    // Cut a polyline into on-runs of the [on, off] dash pattern (anchored at
    // the line start, starting ON) and stroke each run.
    fn strokeDashed(self: *RasterCanvas, line: []const cv.Point, width_px: f32, dash: [2]f32) !void {
        const on = dash[0];
        const off = dash[1];
        if (!(on > 0) or !(off > 0)) return self.strokeRun(line, width_px, .round);
        var run = std.ArrayList(cv.Point).empty;
        defer run.deinit(self.a);
        var drawing = true;
        var remain = on; // distance left in the current on/off phase
        if (line.len > 0) try run.append(self.a, line[0]);
        for (0..line.len -| 1) |i| {
            var p = line[i];
            const q = line[i + 1];
            var seg = std.math.hypot(q.x - p.x, q.y - p.y);
            while (seg >= remain and seg > 1e-6) {
                const t = remain / seg;
                const m = cv.Point{ .x = p.x + (q.x - p.x) * t, .y = p.y + (q.y - p.y) * t };
                if (drawing) {
                    try run.append(self.a, m);
                    try self.strokeRun(run.items, width_px, .butt);
                    run.clearRetainingCapacity();
                } else {
                    try run.append(self.a, m);
                }
                drawing = !drawing;
                if (!drawing) run.clearRetainingCapacity();
                p = m;
                seg -= remain;
                remain = if (drawing) on else off;
            }
            remain -= seg;
            if (drawing) try run.append(self.a, q);
        }
        if (drawing and run.items.len >= 2) try self.strokeRun(run.items, width_px, .butt);
    }

    // ---- scanline rasterization ----------------------------------------------

    pub const Paint = union(enum) { solid: cv.Color, pattern: *const cv.Pattern };

    // For a small stroke the quad and each round join give one positive
    // interval per sample. Accept that shortcut only if the crossings prove it.
    const Interval = struct { lo: f32, hi: f32 };
    const Band = struct {
        open: f32 = undefined,
        dir: i32 = 0,
        len: usize = 0,
        parts: [14]Interval = undefined,

        fn cross(b: *Band, x: f32, dir: i32) bool {
            if (b.dir == 0) {
                b.dir = dir;
                b.open = x;
                return true;
            }
            if (b.dir != -dir) return false;
            b.dir = 0;
            return b.put(if (dir < 0) b.open else x, if (dir < 0) x else b.open);
        }
        inline fn put(b: *Band, a: f32, z: f32) bool {
            var lo = a;
            var hi = z;
            if (lo > hi or !std.math.isFinite(lo) or !std.math.isFinite(hi)) return false;
            if (lo == hi) return true;
            var k: usize = 0;
            while (k < b.len) {
                const p = b.parts[k];
                if (hi < p.lo or lo > p.hi) {
                    k += 1;
                    continue;
                }
                if (lo >= p.lo and hi <= p.hi) return true;
                lo = @min(lo, p.lo);
                hi = @max(hi, p.hi);
                b.len -= 1;
                b.parts[k] = b.parts[b.len];
            }
            if (b.len == b.parts.len) return false;
            b.parts[b.len] = .{ .lo = lo, .hi = hi };
            b.len += 1;
            return true;
        }
    };

    // Find the same half-open sample rows as the edge sweep.
    inline fn atRow(y: f32) u32 {
        return @intFromFloat(@ceil(y * SUBSAMPLES - 0.5));
    }
    inline fn atMid(i: u32) f32 {
        return (@as(f32, @floatFromInt(i)) + 0.5) * SUB_WEIGHT;
    }
    inline fn plusXY(c: cv.Point, d: cv.Point) cv.Point {
        return .{ .x = c.x + d.x, .y = c.y + d.y };
    }
    inline fn axisCross(p: cv.Point, q: cv.Point, sy: f32) f32 {
        return p.x + (sy - p.y) * (q.x - p.x) / (q.y - p.y);
    }
    // One side of an eight-sided disc, from top to bottom. Visit each
    // piece in the same direction as addEdge, even if it winds upward.
    inline fn arcCross(v0: cv.Point, v1: cv.Point, v2: cv.Point, v3: cv.Point, v4: cv.Point, sy: f32) f32 {
        return if (sy < v2.y)
            if (sy < v1.y) axisCross(v0, v1, sy) else axisCross(v1, v2, sy)
        else if (sy < v3.y) axisCross(v2, v3, sy) else axisCross(v3, v4, sy);
    }
    inline fn join8(self: *RasterCanvas, c: cv.Point, r: f32, start: u32, rows: []Band) bool {
        const d = &self.disc_offsets;
        const v0 = cv.Point{ .x = c.x + r, .y = c.y };
        const v1 = plusXY(c, d[0]);
        const v2 = plusXY(c, d[1]);
        const v3 = plusXY(c, d[2]);
        const v4 = plusXY(c, d[3]);
        const v5 = plusXY(c, d[4]);
        const v6 = plusXY(c, d[5]);
        const v7 = plusXY(c, d[6]);
        const low = atRow(v2.y);
        const end = atRow(v6.y);
        if (low < start or end > start + rows.len) return false;
        var i = low;
        while (i < end) : (i += 1) {
            const y = atMid(i);
            const lo = arcCross(v2, v3, v4, v5, v6, y);
            const hi = arcCross(v2, v1, v0, v7, v6, y);
            if (!rows[i - start].put(lo, hi)) return false;
        }
        return true;
    }
    // Begin at a top corner. A row cuts the two chains to the opposite
    // corner once each. Reject a fold caused by rounding.
    inline fn quad(v0: cv.Point, v1: cv.Point, v2: cv.Point, v3: cv.Point, start: u32, rows: []Band) bool {
        const ps = [4]cv.Point{ v0, v1, v2, v3 };
        var m: u2 = 0;
        inline for (1..4) |t| if (ps[t].y < ps[m].y) {
            m = t;
        };
        const top = ps[m];
        const left = ps[m +% 1];
        const bottom = ps[m +% 2];
        const right = ps[m +% 3];
        if (left.y > bottom.y or right.y > bottom.y) return false;
        const low = atRow(top.y);
        const end = atRow(bottom.y);
        if (low < start or end > start + rows.len) return false;
        var i = low;
        while (i < end) : (i += 1) {
            const y = atMid(i);
            const lo = if (y < left.y) axisCross(top, left, y) else axisCross(left, bottom, y);
            const hi = if (y < right.y) axisCross(top, right, y) else axisCross(right, bottom, y);
            if (!rows[i - start].put(lo, hi)) return false;
        }
        return true;
    }

    /// Short solid line, radius up to two pixels. Use the original octagons
    /// and rectangles. Take their spans in pairs without writing an edge list.
    /// Returning null leaves the recorder free to use the ordinary stroke.
    pub noinline fn lineMask(self: *RasterCanvas, memory: anytype, line: []const cv.Point, r: f32, bounds: *[4]f32) !?Mask {
        if (line.len < 3 or line.len > 512 or r < 0.125 or !(r <= 2) or SUBSAMPLES != 4) return null;
        var left = line[0].x;
        var right = left;
        var top = line[0].y;
        var bottom = top;
        for (line) |pt| {
            if (!std.math.isFinite(pt.x) or !std.math.isFinite(pt.y)) return null;
            left = @min(left, pt.x);
            right = @max(right, pt.x);
            top = @min(top, pt.y);
            bottom = @max(bottom, pt.y);
        }
        if (left - r < 4 or right + r >= @as(f32, @floatFromInt(self.w)) - 1 or top - r < 2 or bottom + r >= @as(f32, @floatFromInt(self.h)) - 1 or @max(right, bottom) > 262144) return null;
        // Match the rectangle in horizontal, including its rounding
        // margin. A small repaint must select the same draws as a full one.
        const margin = 1 + 8 * std.math.floatEps(f32) * (right + r);
        bounds.* = .{ left - r - margin, top - r, right + r + margin, bottom + r };
        const x: u32 = @intFromFloat(@floor(bounds[0]));
        const y: u32 = @intFromFloat(@floor(top - r));
        const w = @min(self.w, @as(u32, @intFromFloat(@ceil(bounds[2])))) - x;
        const h = @as(u32, @intFromFloat(@ceil(bottom + r))) - y;
        if (w == 0 or w > 256 or h == 0 or h > 64 or w * h > line.len * 16) return null;
        var storage: [256]Band align(64) = undefined;
        const rows = storage[0 .. h * SUBSAMPLES];
        const start = y * SUBSAMPLES;
        for (rows) |*row| {
            row.dir = 0;
            row.len = 0;
        }
        self.ensureOffsets(8, r);
        var i = line.len;
        while (i != 0) {
            i -= 1;
            const c = line[i];
            if (!self.join8(c, r, start, rows)) return null;
        }
        i = line.len - 1;
        var any = false;
        while (i != 0) {
            i -= 1;
            const p = line[i];
            const q = line[i + 1];
            const dx = q.x - p.x;
            const dy = q.y - p.y;
            const len = @sqrt(dx * dx + dy * dy);
            if (len < 1e-6) continue;
            any = true;
            const nx = -dy / len * r;
            const ny = dx / len * r;
            if (@abs(nx) > r or @abs(ny) > r) return null;
            if (!quad(.{ .x = p.x + nx, .y = p.y + ny }, .{ .x = q.x + nx, .y = q.y + ny }, .{ .x = q.x - nx, .y = q.y - ny }, .{ .x = p.x - nx, .y = p.y - ny }, start, rows)) return null;
        }
        if (!any) return null;
        return finishBands(memory, rows, x, y, w, h, self.w);
    }

    // Keep the ordinary path when pixels to the left of x=2 are touched.
    // For x>=2 every f32 endpoint is on a 2^-22 or coarser grid. With a
    // quarter weight the sums up to 1 remain exact in any interval order.
    noinline fn compact(memory: anytype, edges: []const Edge, x: u32, y: u32, w: u32, h: u32, width: u32) !?Mask {
        if (SUBSAMPLES != 4 or x < 2 or w == 0 or h == 0 or h > 64 or y + h > 1 << 20) return null;
        const n = std.math.mul(usize, w, h) catch return null;
        // A retained sample uses 4 bytes. Keep a useful margin below 20 bytes per edge.
        if (n > edges.len * 2) return null;
        var storage: [256]Band align(64) = undefined;
        const rows = storage[0 .. h * SUBSAMPLES];
        for (rows) |*row| {
            row.dir = 0;
            row.len = 0;
        }
        const first = y * SUBSAMPLES;
        const start: f32 = @floatFromInt(first);
        const end: f32 = @floatFromInt(first + rows.len);
        // Round joins coalesce many short spans. Visit the discs before the quads.
        var i = edges.len;
        while (i > 0) {
            i -= 1;
            const e = edges[i];
            const low: u32 = @intFromFloat(@min(end, @max(start, @ceil(e.y0 * SUBSAMPLES - 0.5))));
            const high: u32 = @intFromFloat(@max(start, @min(end, @ceil(e.y1 * SUBSAMPLES - 0.5))));
            var q = low;
            while (q < high) : (q += 1) {
                const sy = (@as(f32, @floatFromInt(q)) + 0.5) * SUB_WEIGHT;
                const at = e.x0 + (sy - e.y0) * (e.x1 - e.x0) / (e.y1 - e.y0);
                if (!rows[q - first].cross(at, e.dir)) return null;
            }
        }
        return finishBands(memory, rows, x, y, w, h, width);
    }

    /// `memory` is an allocator, or a slice of numbers that is large enough.
    fn finishBands(memory: anytype, rows: []Band, x: u32, y: u32, w: u32, h: u32, width: u32) !?Mask {
        const n: usize = @as(usize, w) * h;
        for (rows) |*row| if (row.dir != 0) return null;
        const owned = @TypeOf(memory) == Allocator;
        const values = if (owned) try memory.alloc(f32, n) else memory[0..n];
        @memset(values, 0);
        const wf: f32 = @floatFromInt(width);
        for (0..h) |j| {
            const dst = values[j * w ..][0..w];
            for (rows[j * SUBSAMPLES ..][0..SUBSAMPLES]) |*row| for (row.parts[0..row.len]) |span| {
                const xa = span.lo;
                const xb = @min(span.hi, wf);
                if (xa >= xb) continue;
                if (xa < @as(f32, @floatFromInt(x)) or xb > @as(f32, @floatFromInt(x + w))) {
                    if (owned) memory.free(values);
                    return null;
                }
                accumulate(dst, x, @intFromFloat(@floor(xa)), @intFromFloat(@floor(xb)), xa, xb);
            };
        }
        return .{ .x = x, .y = y, .w = w, .h = h, .values = values };
    }

    pub const Mask = struct {
        x: u32,
        y: u32,
        w: u32,
        h: u32,
        values: []f32,
    };

    fn rasterize(self: *RasterCanvas, paint: Paint, rule: cv.FillRule) !void {
        if (self.edges.items.len == 0) return;
        if (paint == .solid and paint.solid.a == 0) return;
        const hf: f32 = @floatFromInt(self.top + self.h);

        // Cull + find the y range touched.
        var ymin: f32 = hf;
        var ymax: f32 = 0;
        for (self.edges.items) |e| {
            ymin = @min(ymin, e.y0);
            ymax = @max(ymax, e.y1);
        }
        if (ymax <= 0 or ymin >= hf) return;

        if (self.record) |sink| if (sink.fast) |fast| if (try fast(sink.ptr, self.edges.items, paint, rule, ymin, ymax)) return;
        if (self.record == null and self.left == 0 and self.top == 0) {
            const edges = self.edges.items;
            if (try denseMask(try self.maskMemory(edges.len * 2), edges, paint, rule, ymin, ymax, horizontal(edges), self.w, self.h)) |m| return self.shade(m, paint);
        }
        const edges = try self.sortRows(@max(0, ymin), @min(hf, ymax));
        if (self.record) |sink| return sink.add(sink.ptr, edges, paint, rule, ymin, ymax);
        return self.sweep(edges, paint, rule, ymin, ymax);
    }

    /// The memory of the next mask, for up to `n` samples. It is good until the
    /// next call.
    fn maskMemory(self: *RasterCanvas, n: usize) ![]f32 {
        self.masks.clearRetainingCapacity();
        try self.masks.ensureTotalCapacity(self.a, n);
        return self.masks.allocatedSlice();
    }

    /// The left and the right side of the edges, with a margin.
    pub fn horizontal(edges: []const Edge) [2]f32 {
        var left: f32 = std.math.floatMax(f32);
        var right: f32 = -std.math.floatMax(f32);
        for (edges) |e| {
            left = @min(left, e.x0, e.x1);
            right = @max(right, e.x0, e.x1);
        }
        // Include fractional coverage at a crossing rounded to a pixel
        // boundary. A segment may span the view without an endpoint in it.
        const margin = 1 + 8 * std.math.floatEps(f32) * @max(@abs(left), @abs(right));
        return .{ left - margin, right + margin };
    }

    /// The mask of a dense outline, which can cost more in edges than in exact
    /// coverage of each pixel. Null sends the outline the ordinary way.
    pub fn denseMask(memory: anytype, edges: []const Edge, paint: Paint, rule: cv.FillRule, ymin: f32, ymax: f32, sides: [2]f32, w: u32, h: u32) !?Mask {
        if (paint != .solid or rule != .nonzero or edges.len < 24) return null;
        const y: u32 = @intFromFloat(@max(0, @floor(ymin)));
        const y1: u32 = @intFromFloat(@min(@as(f32, @floatFromInt(h)), @ceil(ymax)));
        if (y1 <= y or y1 - y > 64) return null;
        const wf: f32 = @floatFromInt(w);
        if (sides[0] < 2 or sides[0] >= wf) return null;
        const x: u32 = @intFromFloat(@floor(sides[0]));
        const x1: u32 = @intFromFloat(@min(wf, @ceil(sides[1])));
        return compact(memory, edges, x, y, x1 - x, y1 - y, w);
    }

    /// The edges in the order of the pixel row of their top. The order in a row
    /// is free: the crossings of a row are put in the order of x.
    fn sortRows(self: *RasterCanvas, low: f32, high: f32) ![]const Edge {
        const edges = self.edges.items;
        const first: u32 = @intFromFloat(@floor(low));
        const rows = @as(u32, @intFromFloat(@ceil(high))) - first;
        if (edges.len <= 16 or rows > edges.len * 4) {
            std.sort.pdq(Edge, edges, {}, struct {
                fn lt(_: void, l: Edge, r: Edge) bool {
                    return l.y0 < r.y0;
                }
            }.lt);
            return edges;
        }
        // An edge below the last row is after the others.
        try self.ends.resize(self.a, rows + 1);
        const ends = self.ends.items;
        @memset(ends, 0);
        const row = struct {
            fn of(e: Edge, from: f32, to: f32, start: u32) u32 {
                return @as(u32, @intFromFloat(@min(to, @max(from, e.y0)))) - start;
            }
        }.of;
        const to: f32 = @floatFromInt(first + rows);
        for (edges) |e| ends[row(e, low, to, first)] += 1;
        var sum: u32 = 0;
        for (ends) |*end| {
            const n = end.*;
            end.* = sum;
            sum += n;
        }
        try self.sorted.resize(self.a, edges.len);
        for (edges) |e| {
            const at = &ends[row(e, low, to, first)];
            self.sorted.items[at.*] = e;
            at.* += 1;
        }
        return self.sorted.items;
    }

    /// Rasterize a retained operation. Edges are in the order of the pixel row
    /// of their top.
    /// Keep both crossings of every span even when they straddle the
    /// damage rectangle. Clip the span only after applying the fill rule.
    pub fn sweep(self: *RasterCanvas, edges: []const Edge, paint: Paint, rule: cv.FillRule, ymin: f32, ymax: f32) !void {
        const wf: f32 = @floatFromInt(self.left + self.w);
        const hf: f32 = @floatFromInt(self.top + self.h);
        const y0: f32 = @floatFromInt(self.top);
        if (ymax <= y0 or ymin >= hf) return;
        const y_start: u32 = @intFromFloat(@max(y0, @floor(ymin)));
        const y_end: u32 = @intFromFloat(@min(hf, @ceil(ymax)));
        self.active.clearRetainingCapacity();
        var next: usize = 0;

        var y = y_start;
        while (y < y_end) : (y += 1) {
            const row_top: f32 = @floatFromInt(y);
            const row_bot = row_top + 1;
            while (next < edges.len and edges[next].y0 < row_bot) : (next += 1) {
                try self.active.append(self.a, edges[next]);
            }
            // Prune edges fully above this row.
            var k: usize = 0;
            while (k < self.active.items.len) {
                if (self.active.items[k].y1 <= row_top) {
                    _ = self.active.swapRemove(k);
                } else k += 1;
            }
            if (self.active.items.len == 0) continue;

            self.spans.clearRetainingCapacity();
            var ends: [SUBSAMPLES]usize = undefined;
            var s: u32 = 0;
            while (s < SUBSAMPLES) : (s += 1) {
                defer ends[s] = self.spans.items.len;
                const sy = row_top + (@as(f32, @floatFromInt(s)) + 0.5) * SUB_WEIGHT;
                self.crossings.clearRetainingCapacity();
                try self.crossings.ensureTotalCapacity(self.a, self.active.items.len);
                for (self.active.items) |e| {
                    if (sy < e.y0 or sy >= e.y1) continue;
                    const x = e.x0 + (sy - e.y0) * (e.x1 - e.x0) / (e.y1 - e.y0);
                    self.crossings.appendAssumeCapacity(.{ .x = x, .dir = e.dir });
                }
                if (self.crossings.items.len < 2) continue;
                sortCrossings(self.crossings.items);
                var winding: i32 = 0;
                var span_start: f32 = 0;
                for (self.crossings.items) |c| {
                    const was_in = switch (rule) {
                        .nonzero => winding != 0,
                        .even_odd => @mod(winding, 2) != 0,
                    };
                    winding += switch (rule) {
                        .nonzero => c.dir,
                        .even_odd => 1, // parity: direction irrelevant
                    };
                    const is_in = switch (rule) {
                        .nonzero => winding != 0,
                        .even_odd => @mod(winding, 2) != 0,
                    };
                    if (!was_in and is_in) {
                        span_start = c.x;
                    } else if (was_in and !is_in) {
                        if (self.clipSpan(span_start, c.x, wf)) |span| try self.spans.append(self.a, span);
                    }
                }
            }
            try self.findRuns(ends);
            if (self.runs.items.len == 0) {
                for (self.spans.items) |span| self.addSpan(span);
            } else {
                var start: usize = 0;
                for (ends) |end| {
                    for (self.spans.items[start..end], self.runs.items) |span, run| self.addSpanAround(span, run);
                    start = end;
                }
            }
            if (self.cov_lo >= self.cov_hi) continue;
            var from = self.cov_lo;
            for (self.runs.items) |run| if (run[0] < run[1]) {
                self.compositeRow(y, paint, self.cov[from..run[0]], from);
                self.fillRow(y, paint, run);
                from = run[1];
            };
            self.compositeRow(y, paint, self.cov[from..self.cov_hi], from);
            @memset(self.cov[self.cov_lo..self.cov_hi], 0);
            self.cov_lo = std.math.maxInt(usize);
            self.cov_hi = 0;
        }
    }

    /// A span of one subsample row, and the pixels of its two ends.
    const Span = struct { xa: f32, xb: f32, first: usize, last: usize };

    /// The part of the span [xa, xb) that is in the window.
    fn clipSpan(self: *const RasterCanvas, xa_in: f32, xb_in: f32, wf: f32) ?Span {
        const left: f32 = @floatFromInt(self.left);
        if (xb_in <= left or xa_in >= wf) return null;
        const xa = @max(xa_in, left);
        const xb = @min(xb_in, wf);
        if (xb <= xa) return null;
        return .{ .xa = xa, .xb = xb, .first = @intFromFloat(@floor(xa)), .last = @intFromFloat(@floor(xb)) };
    }

    // Accumulate one subsample span into the row coverage with
    // fractional end pixels.
    fn addSpan(self: *RasterCanvas, span: Span) void {
        self.cov_lo = @min(self.cov_lo, span.first);
        self.cov_hi = @max(self.cov_hi, @min(span.last + 1, self.cov.len));
        accumulate(self.cov, 0, span.first, span.last, span.xa, span.xb);
    }

    /// The runs of pixels that a shape covers in full, for a row with the same
    /// number of spans in each subsample row: run N is where span N covers each
    /// pixel in all of them. No other span reaches these pixels, as the spans of
    /// a subsample row are apart. The list is empty when no run is worth it.
    fn findRuns(self: *RasterCanvas, ends: [SUBSAMPLES]usize) !void {
        self.runs.clearRetainingCapacity();
        const n = ends[0];
        for (ends, 1..) |end, k| if (end != k * n) return;
        var found = false;
        for (0..n) |i| {
            var run: [2]usize = .{ 0, std.math.maxInt(usize) };
            for (0..SUBSAMPLES) |k| {
                const span = self.spans.items[k * n + i];
                run = .{ @max(run[0], span.first + 1), @min(run[1], span.last) };
            }
            if (run[0] + min_run > run[1]) run = .{ 0, 0 } else found = true;
            try self.runs.append(self.a, run);
        }
        if (!found) self.runs.clearRetainingCapacity();
    }

    /// As `addSpan`, with no coverage for the pixels of `run`.
    fn addSpanAround(self: *RasterCanvas, span: Span, run: [2]usize) void {
        if (run[0] == run[1]) return self.addSpan(span);
        self.cov_lo = @min(self.cov_lo, span.first);
        self.cov_hi = @max(self.cov_hi, @min(span.last + 1, self.cov.len));
        self.cov[span.first] += (@as(f32, @floatFromInt(span.first + 1)) - span.xa) * SUB_WEIGHT;
        for (self.cov[span.first + 1 .. run[0]]) |*c| c.* += SUB_WEIGHT;
        for (self.cov[run[1]..span.last]) |*c| c.* += SUB_WEIGHT;
        if (span.last < self.cov.len) self.cov[span.last] += (span.xb - @as(f32, @floatFromInt(span.last))) * SUB_WEIGHT;
    }

    /// Paints pixels that a shape covers in full.
    fn fillRow(self: *RasterCanvas, y: u32, paint: Paint, run: [2]usize) void {
        if (paint == .solid and paint.solid.a == 255) {
            const k = paint.solid;
            const row = self.px[@as(usize, y - self.top) * self.w * 4 ..][(run[0] - self.left) * 4 .. (run[1] - self.left) * 4];
            const pixels: [][4]u8 = @ptrCast(row);
            @memset(pixels, .{ k.r, k.g, k.b, 255 });
            return;
        }
        const cov = self.cov[run[0]..run[1]];
        @memset(cov, 1);
        self.compositeRow(y, paint, cov, run[0]);
        @memset(cov, 0);
    }

    fn accumulate(cov: []f32, origin: usize, first: usize, last: usize, xa: f32, xb: f32) void {
        if (first == last) {
            cov[first - origin] += (xb - xa) * SUB_WEIGHT;
            return;
        }
        cov[first - origin] += (@as(f32, @floatFromInt(first + 1)) - xa) * SUB_WEIGHT;
        var i = first + 1;
        while (i < last) : (i += 1) cov[i - origin] += SUB_WEIGHT;
        if (last - origin < cov.len) cov[last - origin] += (xb - @as(f32, @floatFromInt(last))) * SUB_WEIGHT;
    }

    /// Paint only the intersection of the cached mask and this window.
    pub fn shade(self: *RasterCanvas, m: Mask, paint: Paint) void {
        const x0 = @max(self.left, m.x);
        const x1 = @min(self.left + self.w, m.x + m.w);
        if (x1 <= x0) return;
        const y0 = @max(self.top, m.y);
        const y1 = @min(self.top + self.h, m.y + m.h);
        var y = y0;
        while (y < y1) : (y += 1) {
            const offset = @as(usize, y - m.y) * m.w + (x0 - m.x);
            self.compositeRow(y, paint, m.values[offset..][0 .. x1 - x0], x0);
        }
    }

    // Straight-alpha src-over of the row's accumulated coverage. Solid paint
    // uses one color; pattern paint samples the repeat cell at (x mod w,
    // y mod h) — the phase is canvas-anchored so adjacent fills tile as one.
    fn compositeRow(self: *RasterCanvas, y: u32, paint: Paint, coverage: []const f32, from: usize) void {
        const start = (@as(usize, y - self.top) * self.w + (from - self.left)) * 4;
        const row: [][4]u8 = @ptrCast(self.px[start..][0 .. coverage.len * 4]);
        switch (paint) {
            .solid => |k| {
                const color: [4]u8 = .{ k.r, k.g, k.b, k.a };
                for (coverage, row) |c, *p| if (c > 0) blend(p, color, c);
            },
            .pattern => |pat| {
                const cell: []const [4]u8 = @ptrCast(pat.rgba[0 .. @as(usize, pat.w) * pat.h * 4]);
                const py: usize = @intCast(@mod(@as(i64, y) - pat.oy, @as(i64, pat.h)));
                const line = cell[py * pat.w ..][0..pat.w];
                // Most of a pattern is empty. A long row visits only the part
                // of each repeat that has a mark.
                var lo: usize = 0;
                var hi = line.len;
                if (coverage.len > line.len) {
                    while (lo < hi and line[lo][3] == 0) lo += 1;
                    while (hi > lo and line[hi - 1][3] == 0) hi -= 1;
                    if (lo == hi) return;
                }
                var px: usize = @intCast(@mod(@as(i64, @intCast(from)) - pat.ox, @as(i64, pat.w)));
                var i: usize = 0;
                while (i < coverage.len) {
                    const first = @max(px, lo);
                    const end = @min(hi, px + (coverage.len - i));
                    if (first < end) {
                        const at = i + (first - px);
                        const n = end - first;
                        for (line[first..end], coverage[at..][0..n], row[at..][0..n]) |src, c, *p| {
                            if (src[3] != 0 and c > 0) blend(p, src, c);
                        }
                    }
                    i += line.len - px;
                    px = 0;
                }
            },
        }
    }

    /// Paints one pixel with `src`, where the shape covers the part `c` of it.
    inline fn blend(p: *[4]u8, src: [4]u8, c: f32) void {
        // The blend below gives the paint itself here.
        if (c >= 1 and src[3] == 255) {
            p.* = src;
            return;
        }
        const sa: f32 = @as(f32, @floatFromInt(src[3])) / 255.0;
        const ca = if (c < 1) c * sa else sa;
        if (ca <= 0) return;
        // Opaque destination. Alpha stays one. Colour channels are
        // nonnegative. Compare the fraction before adding one to keep
        // numbers immediately below a half from rounding up.
        if (p[3] == 255) {
            const Float = @Vector(4, f32);
            const a0: Float = @splat(ca);
            const a1: Float = @splat(1 - ca);
            const sc: Float = @floatFromInt(@as(@Vector(4, u8), .{ src[0], src[1], src[2], 255 }));
            const dc: Float = @floatFromInt(@as(@Vector(4, u8), p.*));
            const sum = sc * a0 + dc * a1;
            const whole = @trunc(sum);
            const plus = @select(f32, sum - whole >= @as(Float, @splat(0.5)), @as(Float, @splat(1)), @as(Float, @splat(0)));
            p.* = @as(@Vector(4, u8), @intFromFloat(whole + plus));
            return;
        }
        const da: f32 = @as(f32, @floatFromInt(p[3])) / 255.0;
        const oa = ca + da * (1 - ca);
        if (oa <= 0) return;
        inline for (0..3) |ch| {
            const sc: f32 = @floatFromInt(src[ch]);
            const dc: f32 = @floatFromInt(p[ch]);
            p[ch] = @intFromFloat(@round((sc * ca + dc * da * (1 - ca)) / oa));
        }
        p[3] = @intFromFloat(@round(oa * 255));
    }
};

// ---- tests -------------------------------------------------------------------

fn pxAt(rc: *const RasterCanvas, x: u32, y: u32) [4]u8 {
    const i = (@as(usize, y) * rc.w + x) * 4;
    return rc.px[i..][0..4].*;
}

test "fill: axis-aligned rect covers fully, half-pixel edge blends ~50%" {
    const a = std.testing.allocator;
    var rc = try RasterCanvas.init(a, 16, 16);
    defer rc.deinit();
    rc.clear(.{ .r = 0, .g = 0, .b = 0 });
    const ring = [_]cv.Point{ .{ .x = 2, .y = 2 }, .{ .x = 10.5, .y = 2 }, .{ .x = 10.5, .y = 10 }, .{ .x = 2, .y = 10 } };
    const rings = [_][]const cv.Point{&ring};
    try rc.asCanvas().fillPath(&rings, .{ .r = 255, .g = 255, .b = 255 }, .nonzero);
    try std.testing.expectEqual([4]u8{ 255, 255, 255, 255 }, pxAt(&rc, 5, 5)); // interior
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pxAt(&rc, 12, 5)); // outside
    const edge = pxAt(&rc, 10, 5); // x in [10,10.5): half covered
    try std.testing.expect(edge[0] > 100 and edge[0] < 155);
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pxAt(&rc, 5, 12)); // below
}

test "fill: nonzero winding — overlapping same-direction rings fill uniformly" {
    const a = std.testing.allocator;
    var rc = try RasterCanvas.init(a, 16, 16);
    defer rc.deinit();
    rc.clear(.{ .r = 0, .g = 0, .b = 0 });
    const r1 = [_]cv.Point{ .{ .x = 2, .y = 2 }, .{ .x = 10, .y = 2 }, .{ .x = 10, .y = 10 }, .{ .x = 2, .y = 10 } };
    const r2 = [_]cv.Point{ .{ .x = 6, .y = 6 }, .{ .x = 14, .y = 6 }, .{ .x = 14, .y = 14 }, .{ .x = 6, .y = 14 } };
    const rings = [_][]const cv.Point{ &r1, &r2 };
    try rc.asCanvas().fillPath(&rings, .{ .r = 200, .g = 0, .b = 0, .a = 128 }, .nonzero);
    // The overlap zone composites ONCE (winding 2 == winding 1 coverage).
    try std.testing.expectEqual(pxAt(&rc, 4, 4), pxAt(&rc, 8, 8));
}

test "fill: counter-oriented inner ring is a hole" {
    const a = std.testing.allocator;
    var rc = try RasterCanvas.init(a, 16, 16);
    defer rc.deinit();
    rc.clear(.{ .r = 0, .g = 0, .b = 0 });
    const outer = [_]cv.Point{ .{ .x = 2, .y = 2 }, .{ .x = 14, .y = 2 }, .{ .x = 14, .y = 14 }, .{ .x = 2, .y = 14 } };
    const hole = [_]cv.Point{ .{ .x = 6, .y = 6 }, .{ .x = 6, .y = 10 }, .{ .x = 10, .y = 10 }, .{ .x = 10, .y = 6 } }; // reversed
    const rings = [_][]const cv.Point{ &outer, &hole };
    try rc.asCanvas().fillPath(&rings, .{ .r = 255, .g = 255, .b = 255 }, .nonzero);
    try std.testing.expectEqual([4]u8{ 255, 255, 255, 255 }, pxAt(&rc, 4, 8)); // rim
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pxAt(&rc, 8, 8)); // hole
}

test "stroke: width covers, round cap extends past the endpoint, join uniform" {
    const a = std.testing.allocator;
    var rc = try RasterCanvas.init(a, 32, 32);
    defer rc.deinit();
    rc.clear(.{ .r = 0, .g = 0, .b = 0 });
    // L-shaped polyline: horizontal then vertical, width 4.
    const line = [_]cv.Point{ .{ .x = 6, .y = 8 }, .{ .x = 20, .y = 8 }, .{ .x = 20, .y = 22 } };
    const lines = [_][]const cv.Point{&line};
    try rc.asCanvas().strokePath(&lines, 4, null, .{ .r = 0, .g = 200, .b = 0, .a = 128 });
    try std.testing.expectEqual(pxAt(&rc, 12, 8)[1], pxAt(&rc, 12, 7)[1]); // 4px band around y=8
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pxAt(&rc, 12, 12)); // clear of the band
    // Round cap: the disc reaches ~2px left of the start vertex.
    try std.testing.expect(pxAt(&rc, 5, 8)[1] > 0);
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pxAt(&rc, 2, 8));
    // The elbow (overlap of both segments + disc) composites exactly once:
    // same color as mid-segment despite the 50% alpha paint.
    try std.testing.expectEqual(pxAt(&rc, 12, 8), pxAt(&rc, 20, 8));
}

test "stroke: dash [4,3] alternates on/off along the run" {
    const a = std.testing.allocator;
    var rc = try RasterCanvas.init(a, 40, 8);
    defer rc.deinit();
    rc.clear(.{ .r = 0, .g = 0, .b = 0 });
    const line = [_]cv.Point{ .{ .x = 2, .y = 4 }, .{ .x = 38, .y = 4 } };
    const lines = [_][]const cv.Point{&line};
    try rc.asCanvas().strokePath(&lines, 2, .{ 4, 3 }, .{ .r = 255, .g = 255, .b = 255 });
    // The marks are [2,6) and [9,13), with no cap in the gap between them.
    for (2..13) |x| {
        const mark = x < 6 or x >= 9;
        try std.testing.expectEqual(@as(u8, if (mark) 255 else 0), pxAt(&rc, @intCast(x), 4)[0]);
    }
}

test "determinism: identical scene twice -> identical buffers" {
    const a = std.testing.allocator;
    var bufs: [2]u64 = undefined;
    for (0..2) |n| {
        var rc = try RasterCanvas.init(a, 64, 64);
        defer rc.deinit();
        rc.clear(.{ .r = 10, .g = 20, .b = 30 });
        const tri = [_]cv.Point{ .{ .x = 3.2, .y = 5.1 }, .{ .x = 60.7, .y = 12.9 }, .{ .x = 31.5, .y = 58.4 } };
        const rings = [_][]const cv.Point{&tri};
        try rc.asCanvas().fillPath(&rings, .{ .r = 120, .g = 40, .b = 200, .a = 180 }, .nonzero);
        const line = [_]cv.Point{ .{ .x = 5, .y = 60 }, .{ .x = 55, .y = 30 }, .{ .x = 60, .y = 5 } };
        const lines = [_][]const cv.Point{&line};
        try rc.asCanvas().strokePath(&lines, 3, .{ 4, 3 }, .{ .r = 255, .g = 255, .b = 0, .a = 200 });
        bufs[n] = std.hash.Wyhash.hash(0, rc.px);
    }
    try std.testing.expectEqual(bufs[0], bufs[1]);
}

test "fillPattern: canvas-anchored repeat, clipped to the polygon" {
    const a = std.testing.allocator;
    var rc = try RasterCanvas.init(a, 16, 16);
    defer rc.deinit();
    rc.clear(.{ .r = 0, .g = 0, .b = 0 });
    // 2x2 checker: (0,0) red opaque, others transparent.
    const cell = [_]u8{ 255, 0, 0, 255 } ++ @as([12]u8, @splat(0));
    const pat = cv.Pattern{ .w = 2, .h = 2, .rgba = &cell };
    const ring = [_]cv.Point{ .{ .x = 4, .y = 4 }, .{ .x = 12, .y = 4 }, .{ .x = 12, .y = 12 }, .{ .x = 4, .y = 12 } };
    const rings = [_][]const cv.Point{&ring};
    try rc.asCanvas().fillPattern(&rings, &pat);
    // Inside: even/even canvas coords are red, odd are background.
    try std.testing.expectEqual([4]u8{ 255, 0, 0, 255 }, pxAt(&rc, 6, 6));
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pxAt(&rc, 7, 6));
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pxAt(&rc, 6, 7));
    // Outside the polygon: untouched even at even/even coords.
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pxAt(&rc, 2, 2));
}

test "fillPattern: the phase (ox, oy) moves the repeat" {
    const a = std.testing.allocator;
    var rc = try RasterCanvas.init(a, 16, 16);
    defer rc.deinit();
    rc.clear(.{ .r = 0, .g = 0, .b = 0 });
    const cell = [_]u8{ 255, 0, 0, 255 } ++ @as([12]u8, @splat(0));
    const pat = cv.Pattern{ .w = 2, .h = 2, .rgba = &cell, .ox = 1, .oy = 1 };
    const ring = [_]cv.Point{ .{ .x = 4, .y = 4 }, .{ .x = 12, .y = 4 }, .{ .x = 12, .y = 12 }, .{ .x = 4, .y = 12 } };
    const rings = [_][]const cv.Point{&ring};
    try rc.asCanvas().fillPattern(&rings, &pat);
    // Odd/odd canvas coords are now red, even/even are background.
    try std.testing.expectEqual([4]u8{ 255, 0, 0, 255 }, pxAt(&rc, 7, 7));
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pxAt(&rc, 6, 6));
}

test "stroke: a line far past the canvas paints the same pixels as its visible part" {
    const a = std.testing.allocator;
    var bufs: [2]u64 = undefined;
    // The same straight line, with its far ends 4000 px or 40 px outside.
    for ([_]f32{ 4000, 40 }, 0..) |far, n| {
        var rc = try RasterCanvas.init(a, 32, 32);
        defer rc.deinit();
        rc.clear(.{ .r = 0, .g = 0, .b = 0 });
        const line = [_]cv.Point{ .{ .x = -far, .y = 9 }, .{ .x = 16, .y = 9 }, .{ .x = 32 + far, .y = 9 } };
        const lines = [_][]const cv.Point{&line};
        try rc.asCanvas().strokePath(&lines, 5, null, .{ .r = 0, .g = 200, .b = 0, .a = 128 });
        try std.testing.expect(pxAt(&rc, 0, 9)[1] > 0 and pxAt(&rc, 31, 9)[1] > 0);
        bufs[n] = std.hash.Wyhash.hash(0, rc.px);
    }
    try std.testing.expectEqual(bufs[0], bufs[1]);
}

test "fill: a row with no coverage left over from the row of another shape" {
    const a = std.testing.allocator;
    var rc = try RasterCanvas.init(a, 32, 8);
    defer rc.deinit();
    rc.clear(.{ .r = 0, .g = 0, .b = 0 });
    const left = [_]cv.Point{ .{ .x = 1, .y = 2 }, .{ .x = 6, .y = 2 }, .{ .x = 6, .y = 6 }, .{ .x = 1, .y = 6 } };
    const right = [_]cv.Point{ .{ .x = 20, .y = 2 }, .{ .x = 32, .y = 2 }, .{ .x = 32, .y = 6 }, .{ .x = 20, .y = 6 } };
    try rc.asCanvas().fillPath(&.{&left}, .{ .r = 255, .g = 0, .b = 0 }, .nonzero);
    try rc.asCanvas().fillPath(&.{&right}, .{ .r = 0, .g = 255, .b = 0 }, .nonzero);
    try std.testing.expectEqual([4]u8{ 255, 0, 0, 255 }, pxAt(&rc, 3, 3));
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pxAt(&rc, 12, 3));
    try std.testing.expectEqual([4]u8{ 0, 255, 0, 255 }, pxAt(&rc, 31, 3));
}

test "the round caps close on a subsample row" {
    const a = std.testing.allocator;
    var rc = try RasterCanvas.init(a, 32, 6);
    defer rc.deinit();
    const line = [_]cv.Point{ .{ .x = 5, .y = 2.8750002 }, .{ .x = 25, .y = 2.8750002 } };
    rc.clear(.{ .r = 0, .g = 0, .b = 0 });
    try rc.asCanvas().strokePath(&.{&line}, 2, null, .{ .r = 255, .g = 255, .b = 255 });
    try std.testing.expectEqual([4]u8{ 255, 255, 255, 255 }, pxAt(&rc, 10, 2));
}

test "the four channels over an opaque pixel round half up" {
    var rc = try RasterCanvas.init(std.testing.allocator, 1, 1);
    defer rc.deinit();
    for ([_]f32{ 0.0, 0.001953125, 0.0625, 0.49999997, 0.5, 0.50000006, 0.75, 0.99999994, 1, 1.05 }) |coverage| {
        for ([_]u8{ 1, 63, 127, 128, 200, 255 }) |alpha| {
            const bg = cv.Color{ .r = 17, .g = 128, .b = 255 };
            const fg = cv.Color{ .r = 240, .g = 149, .b = 0, .a = alpha };
            rc.clear(bg);
            rc.compositeRow(0, .{ .solid = fg }, &.{coverage}, 0);
            const ca = @min(coverage, 1) * (@as(f32, @floatFromInt(alpha)) / 255.0);
            const src = [3]u8{ fg.r, fg.g, fg.b };
            const old = [3]u8{ bg.r, bg.g, bg.b };
            for (0..3) |i| {
                const s: f32 = @floatFromInt(src[i]);
                const d: f32 = @floatFromInt(old[i]);
                const v: u8 = @intFromFloat(@round(s * ca + d * (1 - ca)));
                try std.testing.expectEqual(v, rc.px[i]);
            }
            try std.testing.expectEqual(@as(u8, 255), rc.px[3]);
        }
    }
}

test "a row with whole runs has the pixels of the row pixel by pixel" {
    const a = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(57);
    const r = prng.random();
    var cell: [5 * 3 * 4]u8 = undefined;
    r.bytes(&cell);
    const pattern: cv.Pattern = .{ .rgba = &cell, .w = 5, .h = 3 };
    for (0..200) |n| {
        // The second canvas is in windows of 7 pixels: no run is long enough.
        var whole = try RasterCanvas.init(a, 96, 24);
        defer whole.deinit();
        whole.clear(.{ .r = 9, .g = 80, .b = 200, .a = 255 });
        var points: [3][9]cv.Point = undefined;
        var rings: [3][]const cv.Point = undefined;
        for (&points, &rings) |*ring, *of| {
            for (ring) |*p| p.* = .{ .x = r.float(f32) * 130 - 15, .y = r.float(f32) * 40 - 8 };
            // Some corners are on whole pixels.
            if (n % 3 == 0) for (ring) |*p| {
                p.* = .{ .x = @round(p.x), .y = @round(p.y) };
            };
            of.* = ring[0 .. 3 + r.uintLessThan(usize, 7)];
        }
        const color: cv.Color = .{ .r = r.int(u8), .g = r.int(u8), .b = r.int(u8), .a = if (n % 2 == 0) 255 else r.int(u8) };
        const rule: cv.FillRule = if (r.boolean()) .nonzero else .even_odd;
        const used = rings[0 .. 1 + n % 3];
        const patterned = n % 5 == 0;
        if (patterned) try whole.asCanvas().fillPattern(used, &pattern) else try whole.asCanvas().fillPath(used, color, rule);
        var x: u32 = 0;
        while (x < 96) : (x += 7) {
            const w: u32 = @min(7, 96 - x);
            var part = try RasterCanvas.initWindow(a, x, 0, w, 24);
            defer part.deinit();
            part.clear(.{ .r = 9, .g = 80, .b = 200, .a = 255 });
            if (patterned) try part.asCanvas().fillPattern(used, &pattern) else try part.asCanvas().fillPath(used, color, rule);
            for (0..24) |y| try std.testing.expectEqualSlices(u8, part.px[y * w * 4 ..][0 .. w * 4], whole.px[(y * 96 + x) * 4 ..][0 .. w * 4]);
        }
    }
}

test "a pattern with empty parts has the pixels of the pattern pixel by pixel" {
    const a = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(58);
    const r = prng.random();
    const back: cv.Color = .{ .r = 9, .g = 80, .b = 200, .a = 255 };
    for (0..60) |n| {
        // 9 by 4 pixels, with marks only in some columns. The last row is empty.
        var cell: [9 * 4][4]u8 = @splat(@splat(0));
        const lo = r.uintLessThan(usize, 9);
        const hi = lo + r.uintLessThan(usize, 9 - lo) + 1;
        for (0..3) |y| for (lo..hi) |x| {
            if (r.boolean()) cell[y * 9 + x] = .{ r.int(u8), r.int(u8), r.int(u8), if (r.boolean()) 255 else r.int(u8) };
        };
        const pattern: cv.Pattern = .{ .rgba = std.mem.sliceAsBytes(&cell), .w = 9, .h = 4, .ox = r.intRangeAtMost(i32, -20, 20), .oy = r.intRangeAtMost(i32, -20, 20) };
        // On whole pixels each one has all of the pattern or nothing.
        const x0 = r.uintLessThan(u32, 40);
        const x1 = x0 + 1 + r.uintLessThan(u32, 60 - x0);
        const f = struct {
            fn f(v: u32) f32 {
                return @floatFromInt(v);
            }
        }.f;
        const ring = [_]cv.Point{ .{ .x = f(x0), .y = 3 }, .{ .x = f(x1), .y = 3 }, .{ .x = f(x1), .y = 14 }, .{ .x = f(x0), .y = 14 } };
        var rc = try RasterCanvas.init(a, 64, 16);
        defer rc.deinit();
        rc.clear(back);
        try rc.asCanvas().fillPattern(&.{&ring}, &pattern);
        for (0..16) |y| for (0..64) |x| {
            errdefer std.debug.print("pattern {d}, pixel {d},{d}\n", .{ n, x, y });
            var want = [4]u8{ back.r, back.g, back.b, 255 };
            if (x >= x0 and x < x1 and y >= 3 and y < 14) {
                const cx: usize = @intCast(@mod(@as(i64, @intCast(x)) - pattern.ox, 9));
                const cy: usize = @intCast(@mod(@as(i64, @intCast(y)) - pattern.oy, 4));
                RasterCanvas.blend(&want, cell[cy * 9 + cx], 1);
            }
            try std.testing.expectEqual(want, pxAt(&rc, @intCast(x), @intCast(y)));
        };
    }
}

test "a small dense shape has the same pixels from its mask as from its rows" {
    const a = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(28);
    const r = prng.random();
    var masks: usize = 0;
    for (0..600) |n| {
        // The second canvas does not begin at 0, and so it makes no masks.
        var whole = try RasterCanvas.init(a, 96, 80);
        defer whole.deinit();
        var part = try RasterCanvas.initWindow(a, 1, 0, 95, 80);
        defer part.deinit();
        for ([_]*RasterCanvas{ &whole, &part }) |rc| rc.clear(.{ .r = 9, .g = 80, .b = 200, .a = 255 });
        var points: [80]cv.Point = undefined;
        const line = points[0 .. 3 + r.uintLessThan(usize, 77)];
        var at: cv.Point = .{ .x = r.float(f32) * 96, .y = r.float(f32) * 80 };
        for (line) |*p| {
            at = .{ .x = at.x + r.float(f32) * 3 - 1, .y = at.y + r.float(f32) * 3 - 1.5 };
            p.* = if (n % 3 == 0) .{ .x = @round(at.x), .y = @round(at.y) } else at;
        }
        const color: cv.Color = .{ .r = 200, .g = 30, .b = 7, .a = if (n % 2 == 0) 255 else 120 };
        const width = 0.3 + r.float(f32) * 5;
        whole.masks.clearRetainingCapacity();
        for ([_]*RasterCanvas{ &whole, &part }) |rc| {
            // Lines alone, more than one line, dashes, and a filled outline.
            switch (n % 4) {
                0, 1 => try rc.asCanvas().strokePath(&.{line}, width, null, color),
                2 => try rc.asCanvas().strokePath(&.{ line, line[0 .. line.len / 2] }, width, .{ 4, 3 }, color),
                else => try rc.asCanvas().fillPath(&.{line}, color, .nonzero),
            }
        }
        masks += @intFromBool(whole.active.capacity == 0);
        for (0..80) |y| try std.testing.expectEqualSlices(u8, part.px[y * 95 * 4 ..][0 .. 95 * 4], whole.px[(y * 96 + 1) * 4 ..][0 .. 95 * 4]);
    }
    // Enough of the shapes went the way of a mask.
    try std.testing.expect(masks > 100);
}

test "the edges of a shape are in the order of their pixel rows" {
    const a = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(9);
    const r = prng.random();
    var rc = try RasterCanvas.init(a, 20, 20);
    defer rc.deinit();
    for (0..400) |_| {
        rc.edges.clearRetainingCapacity();
        var low: f32 = 20;
        var high: f32 = 0;
        for (0..1 + r.uintLessThan(usize, 90)) |i| {
            const y = r.float(f32) * 50 - 15;
            const e: Edge = .{ .x0 = @floatFromInt(i), .y0 = y, .x1 = 3, .y1 = y + 0.1 + r.float(f32) * 9, .dir = 1 };
            low = @min(low, e.y0);
            high = @max(high, e.y1);
            try rc.edges.append(a, e);
        }
        if (high <= 0 or low >= 20) continue;
        var sum: f32 = 0;
        for (rc.edges.items) |e| sum += e.x0;
        const n = rc.edges.items.len;
        const got = try rc.sortRows(@max(0, low), @min(20, high));
        try std.testing.expectEqual(n, got.len);
        var row: f32 = 0;
        for (got) |e| {
            const next = std.math.clamp(@floor(e.y0), 0, @ceil(@min(20, high)));
            try std.testing.expect(next >= row);
            row = next;
            sum -= e.x0;
        }
        try std.testing.expectEqual(0, sum);
    }
}
