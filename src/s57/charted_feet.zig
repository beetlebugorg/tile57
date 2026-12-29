//! The depths of a chart that NOAA draws in whole feet.
//!
//! The paper chart has a contour of 12 ft, which is 3.6576 m. The cell holds it as 3.6:
//! meters, cut off after one decimal. A mariner who sets 12 ft then gets the next deeper
//! contour, and the label reads 11. A sounding of 12 ft reads 11 too. Depths that pass a
//! test below get the full foot back, so the lines, the shades, the labels, the soundings,
//! and the dangers on a way all have the depth of the paper chart.
//!
//! The producer alone does not say it: many cells of NOAA hold true meters. About one of
//! three such values is a whole foot by chance, so all depths of a group must be one. The
//! contours of a chart are a group, and the soundings of each survey are one: a chart can
//! have a new survey in meters beside an old one in feet.

const std = @import("std");
const s57 = @import("s57.zig");

const NOAA = 550;
const DEPARE = 42;
const DEPCNT = 43;
const SOUNDG = 129;
const ATTR_SORDAT = 147;
const ATTR_SORIND = 148;
/// With fewer different depths, chance can make a chart in meters look like one in feet.
const LEAST_CONTOURS = 3;
/// There are thousands of surveys, so chance has more tries.
const LEAST_SOUNDINGS = 8;
/// Up to here a chart in feet can have half feet, which no test of whole feet passes.
const HALF_FEET = 2;
pub const FOOT = 0.3048;
/// The member of the attribute JSON that has the foot of a depth: `DRVAL1_FT`.
pub const SUFFIX = "_FT";

const contour_attrs = [_]u16{ s57.ATTR_DRVAL1, s57.ATTR_DRVAL2, s57.ATTR_VALDCO };

/// The meters of the whole foot that `metres` is cut off from, or null when there is none.
pub fn whole(metres: f64) ?f64 {
    if (!(metres > 0 and metres < 20_000)) return null;
    // 1e-6: a value of exactly 0.1 m more is the next decimal of the chart.
    const foot = @ceil(metres / FOOT - 1e-6) * FOOT;
    if (foot >= metres + 0.1 - 1e-6) return null;
    // A whole foot has four decimals at most. The product can have more: 360 ft gives
    // 109.72800000000001, and the rule for the label draws nothing for so many.
    return @round(foot * 10_000) / 10_000;
}

/// The depths of one group, as they come.
fn Depths(comptime least: usize) type {
    return struct {
        const Self = @This();
        seen: [least]f64 = undefined,
        n: usize = 0,
        /// One depth is no whole foot.
        other: bool = false,
        /// One depth is no whole meter.
        parted: bool = false,

        fn add(self: *Self, metres: f64) void {
            if (metres <= 0) return;
            if (whole(metres) == null) self.other = true;
            if (metres != @round(metres)) self.parted = true;
            if (self.n < least and std.mem.findScalar(f64, self.seen[0..self.n], metres) == null) {
                self.seen[self.n] = metres;
                self.n += 1;
            }
        }

        /// Each one is a whole foot, and there are enough. With only whole meters the chart is
        /// one in meters: 3, 6, and 10 m are 10, 20, and 33 ft by chance.
        fn inFeet(self: Self) bool {
            return !self.other and self.parted and self.n == least;
        }
    };
}

fn contoursInFeet(cell: *const s57.Cell) bool {
    var contours: Depths(LEAST_CONTOURS) = .{};
    for (cell.features) |f| {
        if (f.objl != DEPARE and f.objl != DEPCNT) continue;
        for (contour_attrs) |code| contours.add(f.attrFloat(code) orelse continue);
    }
    return contours.inFeet();
}

/// Gives the depths of a chart of NOAA their full foot, where they were made in feet. Call
/// it after the updates.
pub fn restore(cell: *s57.Cell) !void {
    if (cell.dsid.agen != NOAA) return;
    try restoreContours(cell);
    try restoreSoundings(cell);
}

/// The source and its date name the survey. A sounding with neither has no survey.
fn surveyOf(buf: *std.ArrayList(u8), a: std.mem.Allocator, f: s57.Feature) !?[]const u8 {
    if (f.objl != SOUNDG) return null;
    const date = f.attr(ATTR_SORDAT) orelse "";
    const source = f.attr(ATTR_SORIND) orelse "";
    if (date.len + source.len == 0) return null;
    buf.clearRetainingCapacity();
    try buf.print(a, "{s}\x1f{s}", .{ date, source });
    return buf.items;
}

/// Gives each sounding of a survey in feet its full foot. The other surveys stay.
fn restoreSoundings(cell: *s57.Cell) !void {
    var scratch = std.heap.ArenaAllocator.init(cell.nodes.allocator);
    defer scratch.deinit();
    const a = scratch.allocator();
    var surveys: std.StringHashMapUnmanaged(Depths(LEAST_SOUNDINGS)) = .empty;
    var name: std.ArrayList(u8) = .empty;
    for (cell.features) |f| {
        const key = try surveyOf(&name, a, f) orelse continue;
        const got = try surveys.getOrPut(a, key);
        if (!got.found_existing) {
            got.key_ptr.* = try a.dupe(u8, key);
            got.value_ptr.* = .{};
        }
        for (f.refs) |ref| for (cell.soundingsAt(ref.name)) |s| {
            // A height that dries is negative, and is cut off toward zero too.
            if (@abs(s.depth) > HALF_FEET) got.value_ptr.add(@abs(s.depth));
        };
    }
    for (cell.features) |f| {
        const key = try surveyOf(&name, a, f) orelse continue;
        if (!surveys.get(key).?.inFeet()) continue;
        for (f.refs) |ref| for (cell.soundingsAt(ref.name)) |*s| {
            const foot = whole(@abs(s.depth)) orelse continue;
            s.depth = std.math.copysign(foot, s.depth);
        };
    }
}

/// Gives the contours and the depth areas of a chart in feet their full foot. What the cell
/// states stays in `Feature.stated`.
fn restoreContours(cell: *s57.Cell) !void {
    if (!contoursInFeet(cell)) return;
    const a = cell.arena.allocator();
    const features = try a.dupe(s57.Feature, cell.features);
    for (features) |*f| {
        if (f.objl != DEPARE and f.objl != DEPCNT) continue;
        const attrs = try a.dupe(s57.Attr, f.attrs);
        for (attrs) |*at| {
            if (std.mem.findScalar(u16, &contour_attrs, at.code) == null) continue;
            const foot = whole(f.attrFloat(at.code) orelse continue) orelse continue;
            at.value = try std.fmt.allocPrint(a, "{d}", .{foot});
        }
        f.stated = f.attrs;
        f.attrs = attrs;
    }
    cell.features = features;
    // The thick line of the safety contour comes from the same depths.
    cell.safety_edges = try s57.safety.edges(a, cell.nodes.allocator, features, null);
}

test "whole gives back each foot, and no other depth" {
    var foot: f64 = 1;
    while (foot <= 6000) : (foot += 1) {
        const got = whole(@floor(foot * FOOT * 10 + 1e-6) / 10) orelse return error.NoFoot;
        try std.testing.expectApproxEqAbs(foot * FOOT, got, 1e-9);
        var buf: [32]u8 = undefined;
        const text = try std.fmt.bufPrint(&buf, "{d}", .{got});
        const point = std.mem.findScalar(u8, text, '.') orelse continue;
        try std.testing.expect(text.len - point <= 5);
    }
    // The usual contours in meters. 10 m is 33 ft cut off, by chance.
    for ([_]f64{ 2, 5, 20, 30, 0, -0.5, std.math.nan(f64) }) |v| try std.testing.expectEqual(null, whole(v));
    try std.testing.expect(whole(10) != null);
}

test "a chart is in feet when each contour is a whole foot and one is no whole meter" {
    const Case = struct { contours: []const f64, feet: bool };
    for ([_]Case{
        .{ .contours = &.{ 0, 1.8, 3.6, 5.4 }, .feet = true },
        // 10, 20, and 30 ft: two of them are whole meters.
        .{ .contours = &.{ 3, 6, 9.1 }, .feet = true },
        // Meters that are 10, 20, and 33 ft by chance
        .{ .contours = &.{ 3, 6, 10 }, .feet = false },
        .{ .contours = &.{ 7, 14, 17, 21, 24 }, .feet = false },
        // One is no whole foot.
        .{ .contours = &.{ 1.8, 2, 3.6, 5.4 }, .feet = false },
        // Two are too few, also when one comes again.
        .{ .contours = &.{ 1.8, 3.6, 3.6, 0 }, .feet = false },
        .{ .contours = &.{}, .feet = false },
    }) |c| {
        var contours: Depths(LEAST_CONTOURS) = .{};
        for (c.contours) |v| contours.add(v);
        errdefer std.debug.print("contours {any}\n", .{c.contours});
        try std.testing.expectEqual(c.feet, contours.inFeet());
    }
}
