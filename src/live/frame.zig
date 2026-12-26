//! Lifetime of one live portrayal. A view may change the settings of a
//! rule, but a failed pass must never replace a good set of instructions.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;
const Str = []const u8;

/// A chart with a broken update chain can still be inspected through
/// the source report. Do not open it as a current live chart.
pub fn requireCurrent(report: anytype) !void {
    if (report.cancelled) return error.ChartCancelled;
    if (!report.complete()) return error.IncompleteUpdates;
}

/// These are rule inputs. Palette, text visibility and date filters are
/// renderer inputs. They must still be read each time the view is drawn.
pub fn context(comptime C: type, settings: anytype, language: [:0]const u8) !C {
    inline for (.{ settings.safety_contour, settings.safety_depth, settings.shallow_contour, settings.deep_contour }) |d| {
        if (!std.math.isFinite(d)) return error.InvalidView;
    }
    if (std.mem.indexOfScalar(u8, language, 0) != null) return error.InvalidView;
    return .{
        .plain_boundaries = settings.boundary_style == .plain,
        .simplified_symbols = settings.simplified_points,
        .radar_overlay = settings.radar_overlay,
        .four_shades = settings.four_shade_water,
        .full_light_lines = settings.show_full_sector_lines,
        .ignore_scale_minimum = settings.ignore_scamin,
        .shallow_water_dangers = settings.show_isolated_dangers_shallow,
        .safety_contour = settings.safety_contour,
        .safety_depth = settings.safety_depth,
        // Match the depth bands in resolve.seabedToken when the mariner
        // moves the safety contour beyond one of the other contours.
        .shallow_contour = @min(settings.shallow_contour, settings.safety_contour),
        .deep_contour = @max(settings.deep_contour, settings.safety_contour),
        .preferred_language = language,
        // The scene draws the boundaries between adjacent depth areas
        // from the shared edges. A second copy would double the stroke.
        .shared_edges = false,
    };
}

pub fn checkStreams(streams: []const ?Str, feature_count: usize) !void {
    if (streams.len != feature_count) return error.PortrayalFailed;
    for (streams) |entry| {
        const stream = entry orelse continue;
        if (std.mem.startsWith(u8, stream, "ERROR:") or std.mem.indexOf(u8, stream, ";ERROR:") != null)
            return error.PortrayalFailed;
    }
}

fn equal(a: anytype, b: @TypeOf(a)) bool {
    inline for (comptime std.meta.fieldNames(@TypeOf(a))) |f| {
        const left = @field(a, f);
        const right = @field(b, f);
        if (comptime std.mem.eql(u8, f, "preferred_language")) {
            if (!std.mem.eql(u8, left, right)) return false;
        } else if (!std.meta.eql(left, right)) return false;
    }
    return true;
}

/// Keep the cell and its geometry outside this arena. All data that can
/// change with the settings is in the arena, including the cuts of lines
/// along shared edges. No reference into an old frame survives publication.
pub fn Frames(comptime C: type, comptime Payload: type) type {
    return struct {
        const Self = @This();
        pub const Frame = struct {
            arena: std.heap.ArenaAllocator,
            inputs: C,
            data: Payload,

            fn destroy(frame: *Frame, a: Allocator) void {
                frame.arena.deinit();
                a.destroy(frame);
            }
        };
        current: ?*Frame = null,

        pub fn deinit(self: *Self, a: Allocator) void {
            if (self.current) |old| old.destroy(a);
            self.* = .{};
        }

        pub fn matches(self: *const Self, inputs: C) bool {
            const old = self.current orelse return false;
            return equal(old.inputs, inputs);
        }

        /// Return true only after a new frame has been installed.
        pub fn prepare(self: *Self, a: Allocator, inputs: C, src: anytype, comptime build: anytype) !bool {
            if (self.matches(inputs)) return false;
            const f = try a.create(Frame);
            f.arena = .init(a);
            errdefer f.destroy(a);
            const store = f.arena.allocator();
            f.inputs = inputs;
            f.inputs.preferred_language = try store.dupeSentinel(u8, inputs.preferred_language, 0);
            f.data = try build(src, store, f.inputs);
            const old = self.current;
            self.current = f;
            if (old) |previous| previous.destroy(a);
            return true;
        }
    };
}

const t = std.testing;
const Trial = struct {
    const Inputs = struct { depth: f64, preferred_language: [:0]const u8 = "eng" };
    const State = Frames(Inputs, []const u8);
    fail: bool = false,
    calls: usize = 0,

    fn compute(self: *Trial, a: Allocator, in: Inputs) ![]const u8 {
        self.calls += 1;
        const s = try std.fmt.allocPrint(a, "{s} {d}", .{ in.preferred_language, in.depth });
        if (self.fail) return error.PortrayalFailed;
        return s;
    }
};

test "changing a setting is atomic even when the replacement fails" {
    var live = Trial.State{};
    const a = t.allocator;
    defer live.deinit(a);
    var scene = Trial{};
    var buf = [_:0]u8{ 's', 'p', 'a' };
    const settings = Trial.Inputs{ .depth = 5, .preferred_language = &buf };
    try t.expect(try live.prepare(a, settings, &scene, Trial.compute));
    buf[0] = 'x';
    try t.expectEqualStrings("spa", live.current.?.inputs.preferred_language);
    try t.expect(!try live.prepare(a, .{ .depth = 5, .preferred_language = "spa" }, &scene, Trial.compute));
    try t.expectEqual(@as(usize, 1), scene.calls);
    scene.fail = true;
    try t.expectError(error.PortrayalFailed, live.prepare(a, .{ .depth = 10 }, &scene, Trial.compute));
    try t.expectEqualStrings("spa 5", live.current.?.data);
    scene.fail = false;
    try t.expect(try live.prepare(a, .{ .depth = 10 }, &scene, Trial.compute));
    try t.expectEqualStrings("eng 10", live.current.?.data);
    try t.expect(try live.prepare(a, .{ .depth = 10, .preferred_language = "fra" }, &scene, Trial.compute));
    try t.expectEqualStrings("fra 10", live.current.?.data);
}

fn allocationTest(a: Allocator) !void {
    var live = Trial.State{};
    defer live.deinit(a);
    var scene = Trial{};
    _ = try live.prepare(a, .{ .depth = 2 }, &scene, Trial.compute);
    _ = live.prepare(a, .{ .depth = 12 }, &scene, Trial.compute) catch |e| {
        try t.expectEqualStrings("eng 2", live.current.?.data);
        return e;
    };
}

test "allocation failures retain the preceding frame and free the candidate" {
    try t.checkAllAllocationFailures(t.allocator, allocationTest, .{});
}

test "errors in any part of a joined feature fail the frame" {
    try checkStreams(&.{ null, "NullInstruction", "TextInstruction:ERROR&c" }, 3);
    try t.expectError(error.PortrayalFailed, checkStreams(&.{"ERROR:no rule"}, 1));
    try t.expectError(error.PortrayalFailed, checkStreams(&.{"NullInstruction;ERROR:span"}, 1));
    try t.expectError(error.PortrayalFailed, checkStreams(&.{null}, 2));
}
