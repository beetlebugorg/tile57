//! Native equivalents of complete portrayal rules. Returning null leaves a
//! feature to the reference engine before anything is drawn for it.
const std = @import("std");
pub const depth_area = @import("rules/depth_area.zig");

const common = @import("rules/common.zig");
const marks = @import("rules/marks.zig");
const survey = @import("rules/survey.zig");
const obstruction = @import("rules/obstruction.zig");
const rock = @import("rules/rock.zig");
const contour = @import("rules/contour.zig");
const wreck = @import("rules/wreck.zig");
const restricted = @import("rules/restricted.zig");
const harbour = @import("rules/harbour.zig");
const traffic = @import("rules/traffic.zig");
const aids = @import("rules/aids.zig");
const placement = @import("rules/placement.zig");
const lights = @import("rules/lights.zig");
const coast = @import("rules/coast.zig");
const land = @import("rules/land.zig");
const seabed = @import("rules/seabed.zig");
pub const Settings = common.Settings;
pub const Stream = common.Stream;

/// A rule may return static instructions or a view into scratch. Callers
/// keep the latter only for the lifetime of the cell.
pub fn render(scratch: *Stream, id: usize, row: anytype, settings: Settings) common.Error![]const u8 {
    return renderAt(scratch, id, row, settings, .{});
}

fn renderAt(scratch: *Stream, id: usize, row: anytype, settings: Settings, place: lights.Placement) common.Error![]const u8 {
    scratch.len = 0;
    if (common.eq(row.code, "QualityOfBathymetricData")) {
        try survey.quality(scratch, row, settings);
        return scratch.slice();
    }
    if (common.eq(row.code, "Daymark")) {
        try marks.daymark(scratch, row, settings);
        return scratch.slice();
    }
    if (common.eq(row.code, "Building")) {
        try land.building(scratch, row, settings);
        return scratch.slice();
    }
    if (common.eq(row.code, "SeabedArea")) {
        try seabed.draw(scratch, row, settings);
        return scratch.slice();
    }
    if (common.eq(row.code, "DepthContour")) {
        try contour.draw(scratch, id, row, settings);
        return scratch.slice();
    }
    if (common.eq(row.code, "Wreck")) {
        try wreck.draw(scratch, id, row, settings);
        return scratch.slice();
    }
    if (common.eq(row.code, "RestrictedArea")) {
        try restricted.draw(scratch, id, row, settings);
        return scratch.slice();
    }
    if (common.eq(row.code, "Obstruction")) {
        try obstruction.draw(scratch, id, row, settings);
        return scratch.slice();
    }
    if (common.eq(row.code, "UnderwaterAwashRock") and common.eq(row.primitive, "Point")) {
        try rock.draw(scratch, row.root, settings);
        return scratch.slice();
    }
    if (std.meta.stringToEnum(harbour.Kind, row.code)) |kind| {
        try harbour.draw(scratch, kind, id, row, settings);
        return scratch.slice();
    }
    if (std.meta.stringToEnum(traffic.Kind, row.code)) |kind| {
        try traffic.draw(scratch, kind, id, row, settings);
        return scratch.slice();
    }
    if (std.meta.stringToEnum(aids.Kind, row.code)) |kind| {
        try aids.draw(scratch, kind, id, row, settings);
        return scratch.slice();
    }
    if (std.meta.stringToEnum(lights.Kind, row.code)) |kind| {
        try lights.draw(scratch, kind, place, row, settings);
        return scratch.slice();
    }
    if (std.meta.stringToEnum(coast.Kind, row.code)) |kind| {
        try coast.draw(scratch, kind, id, row, settings);
        return scratch.slice();
    }
    if (std.meta.stringToEnum(land.Kind, row.code)) |kind| {
        try land.draw(scratch, kind, id, row, settings);
        return scratch.slice();
    }
    if (row.root.children.len != 0) return error.Unsupported;
    return draw(row.code, row.primitive, row.root.simple, settings) orelse error.Unsupported;
}

fn forCell(arena: std.mem.Allocator, id: usize, row: anytype, settings: Settings, place: lights.Placement) !?[]const u8 {
    var scratch = Stream{};
    const result = renderAt(&scratch, id, row, settings, place) catch return null;
    if (scratch.len == 0) return result;
    return try arena.dupe(u8, result);
}

/// Input names and values are the same ones exposed to the Lua host.
pub fn draw(code: []const u8, primitive: []const u8, attributes: anytype, settings: Settings) ?[]const u8 {
    if (std.mem.eql(u8, code, "DepthArea")) {
        if (settings.shared_edges or !settings.contours.valid()) return null;
        if (!std.mem.eql(u8, primitive, "Surface")) return null;
        const range = depth_area.Range.fromAttributes(attributes) orelse return null;
        return depth_area.portray(range, settings.contours);
    }
    return null;
}

test "decline an unsupported input before producing a stream" {
    const Pair = struct { name: []const u8, value: []const u8 };
    const attrs = [_]Pair{.{ .name = "depthRangeMinimumValue", .value = "14" }};
    var s = Settings{ .shared_edges = false, .contours = .{ .shallow = 2, .safety = 10, .deep = 30, .four_shades = true } };
    try std.testing.expectEqualStrings("ViewingGroup:13030;DrawingPriority:3;DisplayPlane:UnderRadar;ColorFill:DEPMD", draw("DepthArea", "Surface", &attrs, s).?);
    try std.testing.expect(draw("DepthArea", "Curve", &attrs, s) == null);
    try std.testing.expect(draw("DredgedArea", "Surface", &attrs, s) == null);
    s.shared_edges = true;
    try std.testing.expect(draw("DepthArea", "Surface", &attrs, s) == null);
    s.shared_edges = false;
    s.contours.deep = 5;
    try std.testing.expect(draw("DepthArea", "Surface", &attrs, s) == null);
}

/// Which original feature IDs the Lua pass still needs to draw. The ID of
/// an association or a shared edge must not change in a mixed cell.
pub const Remaining = union(enum) {
    all,
    none,
    subset: []const usize,
};

pub const DangerSettings = struct {
    safety_contour: f64,
    safety_depth: f64,
    shallow_water_dangers: bool,
};

pub fn prepare(arena: std.mem.Allocator, rows: anytype, by_edge: []const bool, results: [][]const u8, settings: Settings) !Remaining {
    return prepareWithDangers(arena, rows, by_edge, results, settings, &.{});
}

/// The alternate danger streams share a context but vary the three
/// settings below for each original ID. A fallback keeps that same ID.
pub fn prepareWithDangers(arena: std.mem.Allocator, rows: anytype, by_edge: []const bool, results: [][]const u8, base: Settings, overrides: []const DangerSettings) !Remaining {
    std.debug.assert(overrides.len == 0 or overrides.len == rows.len);
    const index = try placement.Index.init(arena, rows);
    defer index.deinit(arena);
    var handled: usize = 0;
    for (rows, by_edge, results, 0..) |row, reads_edges, *out, id| {
        out.* = "";
        if (reads_edges) continue;
        var settings = base;
        if (overrides.len != 0) {
            const d = overrides[id];
            settings.contours.safety = d.safety_contour;
            settings.safety_depth = d.safety_depth;
            settings.shallow_water_dangers = d.shallow_water_dangers;
        }
        const place = index.placement(rows, id, results[0..id]) orelse continue;
        out.* = try forCell(arena, id, row, settings, place) orelse continue;
        if (out.len == 0) continue;
        handled += 1;
    }
    if (handled == rows.len) return .none;
    handled -= index.keepTogether(rows, results);
    if (handled == 0) return .all;
    const pending = try arena.alloc(usize, rows.len - handled);
    var next: usize = 0;
    for (results, 0..) |s, i| {
        if (s.len != 0) continue;
        pending[next] = i;
        next += 1;
    }
    return .{ .subset = pending };
}

test "a mixed pass keeps IDs and never dispatches a feature twice" {
    const Node = struct { simple: []const struct { name: []const u8, value: []const u8 } = &.{} };
    const Root = struct {
        simple: []const struct { name: []const u8, value: []const u8 } = &.{},
        children: []const struct { code: []const u8, nodes: []const Node = &.{} } = &.{},
    };
    const Row = struct { code: []const u8 = "DepthArea", primitive: []const u8 = "Surface", root: Root = .{} };
    const rows = [_]Row{ .{}, .{ .code = "UnregisteredFeature" }, .{}, .{ .root = .{ .children = &.{.{ .code = "complex" }} } }, .{} };
    const edges = [_]bool{ false, false, true, false, false };
    var out: [rows.len][]const u8 = undefined;
    const s = Settings{ .shared_edges = false, .contours = .{ .shallow = 2, .safety = 10, .deep = 30, .four_shades = true } };
    const a = std.testing.allocator;
    var scratch: Stream = .{};
    const danger = try render(&scratch, 1, Row{ .code = "Wreck" }, s);
    try std.testing.expect(std.mem.indexOf(u8, danger, "AlertReference:NavHazard") != null);
    try std.testing.expect(std.mem.indexOf(u8, danger, "PointInstruction:ISODGR01") != null);
    try std.testing.expect(std.mem.indexOf(u8, danger, "QUESMRK1") == null);
    const rest = try prepare(a, &rows, &edges, &out, s);
    try std.testing.expect(rest == .subset);
    defer a.free(rest.subset);
    try std.testing.expectEqualSlices(usize, &.{ 1, 2, 3 }, rest.subset);
    for (out, 0..) |stream, i| try std.testing.expectEqual(i == 0 or i == 4, stream.len != 0);
    try std.testing.expect(try prepare(a, rows[1..4], edges[1..4], out[1..4], s) == .all);
    try std.testing.expect(try prepare(a, rows[0..1], edges[0..1], out[0..1], s) == .none);
}

// Real nested inputs for the native pass without a chart or symbol catalogue.
const Case = struct {
    const Pair = struct { name: []const u8, value: []const u8 };
    const Node = struct {
        simple: []const Pair = &.{},
        children: []const struct { code: []const u8, nodes: []const Node } = &.{},
    };
    const settings = Settings{ .shared_edges = false, .contours = .{ .shallow = 2, .safety = 10, .deep = 30, .four_shades = true } };
    code: []const u8,
    primitive: []const u8 = "Point",
    points: []const [3]f64 = &.{.{ 0, 0, 0 }},
    root: Node = .{},

    fn light(colour: []const u8) Case {
        return if (common.eq(colour, "1")) .{ .code = "LightAllAround", .root = .{ .simple = &.{.{ .name = "colour", .value = "1" }} } } else .{ .code = "LightAllAround", .root = .{ .simple = &.{.{ .name = "colour", .value = "3" }} } };
    }
};

test "a named buoy and two lights share their labels in feature order" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const buoy = Case{ .code = "LateralBuoy", .root = .{ .children = &.{.{ .code = "featureName", .nodes = &.{.{ .simple = &.{
        .{ .name = "name", .value = "Mark E" }, .{ .name = "language", .value = "eng" }, .{ .name = "nameUsage", .value = "1" },
    } }} }} } };
    var rows = [_]Case{ buoy, Case.light("1"), Case.light("3"), Case.light("1") };
    rows[3].points = &.{.{ 1.01e-7, 0, 0 }};
    var out: [4][]const u8 = undefined;
    const edges = [_]bool{ false, false, false, false };
    const rest = try prepare(arena.allocator(), &rows, &edges, &out, Case.settings);
    try t.expect(rest == .none);
    try t.expect(std.mem.indexOf(u8, out[0], "TextInstruction:by Mark E") != null);
    try t.expect(std.mem.indexOf(u8, out[1], "Rotation:PortrayalCRS,45;PointInstruction:LIGHTS13") != null);
    try t.expect(std.mem.indexOf(u8, out[1], "TextAlignVertical:Bottom;TextVerticalOffset:-3.51") != null);
    try t.expect(std.mem.indexOf(u8, out[2], "TextVerticalOffset:-7.02") != null);
    try t.expect(std.mem.indexOf(u8, out[3], "Rotation:PortrayalCRS,135") != null);
    try t.expect(std.mem.indexOf(u8, out[3], "TextVerticalOffset") == null);
}

test "an unsupported item returns the whole dependent neighbourhood to the reference pass" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var rows = [_]Case{ Case.light("1"), Case.light("3"), .{ .code = "UnregisteredFeature" }, Case.light("1") };
    rows[1].points = &.{.{ 0, 1e-7, 0 }};
    rows[2].points = &.{.{ 0, 2e-7, 0 }};
    rows[3].points = &.{.{ 1, 1, 0 }};
    var out: [4][]const u8 = undefined;
    const edges = [_]bool{ false, false, false, false };
    const rest = try prepare(arena.allocator(), &rows, &edges, &out, Case.settings);
    try t.expect(rest == .subset);
    try t.expectEqualSlices(usize, &.{ 0, 1, 2 }, rest.subset);
    for (out[0..3]) |v| try t.expect(v.len == 0);
    try t.expect(out[3].len > 0);
}

test "full range is a portrayal setting and does not change the light description" {
    const t = std.testing;
    const limits = Case.Node{ .children = &.{
        .{ .code = "sectorLimitOne", .nodes = &.{.{ .simple = &.{.{ .name = "sectorBearing", .value = "330" }} }} },
        .{ .code = "sectorLimitTwo", .nodes = &.{.{ .simple = &.{.{ .name = "sectorBearing", .value = "174" }} }} },
    } };
    const sector = Case.Node{ .simple = &.{ .{ .name = "colour", .value = "3" }, .{ .name = "valueOfNominalRange", .value = "6" } }, .children = &.{.{ .code = "sectorLimit", .nodes = &.{limits} }} };
    const characteristics = Case.Node{ .simple = &.{ .{ .name = "lightCharacteristic", .value = "2" }, .{ .name = "signalPeriod", .value = "4" } }, .children = &.{.{ .code = "lightSector", .nodes = &.{sector} }} };
    const row = Case{ .code = "LightSectored", .root = .{ .children = &.{.{ .code = "sectorCharacteristics", .nodes = &.{characteristics} }} } };
    var out = Stream{};
    var s = Case.settings;
    for ([_]bool{ false, true }) |full| {
        s.full_light_lines = full;
        const text = try render(&out, 0, row, s);
        try t.expect(std.mem.indexOf(u8, text, if (full) "150.0,GeographicCRS,11112.0" else "150.0,LocalCRS,25.0") != null);
        try t.expect(std.mem.indexOf(u8, text, "ArcByRadius:0,0,20,150.0,204.0") != null);
        try t.expect(std.mem.indexOf(u8, text, "TextInstruction:Fl R 4s6M") != null);
    }
}
