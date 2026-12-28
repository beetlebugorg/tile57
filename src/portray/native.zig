//! Native equivalents of complete portrayal rules. Returning null leaves a
//! feature to the reference engine before anything is drawn for it.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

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
const simple = @import("rules/simple.zig");
const harbour = @import("rules/harbour.zig");
const traffic = @import("rules/traffic.zig");
const structures = @import("rules/structures.zig");
const places = @import("rules/places.zig");
const aids = @import("rules/aids.zig");
const placement = @import("rules/placement.zig");
const lights = @import("rules/lights.zig");
const coast = @import("rules/coast.zig");
const land = @import("rules/land.zig");
const seabed = @import("rules/seabed.zig");
const landmarks = @import("rules/landmarks.zig");
const magnetic = @import("rules/magnetic.zig");
const zones = @import("rules/zones.zig");
const utilities = @import("rules/utilities.zig");
pub const Settings = common.Settings;
pub const Stream = common.Stream;

/// A rule may return static instructions or a view into scratch. Callers
/// keep the latter only for the lifetime of the cell.
pub fn render(scratch: *Stream, id: usize, row: anytype, settings: Settings) common.Error![]const u8 {
    return renderAt(scratch, id, row, settings, .{});
}

fn renderAt(scratch: *Stream, id: usize, row: anytype, settings: Settings, place: lights.Placement) common.Error![]const u8 {
    scratch.len = 0;
    try scratch.dates(row.root.children);
    if (!common.accepts(row.code, row.primitive)) {
        try common.unknown(scratch, row, settings);
        return scratch.slice();
    }
    if (common.eq(row.code, "DepthArea")) {
        const attributes = row.root.simple;
        try common.checkFor(row.code, attributes, &.{ "depthRangeMinimumValue", "depthRangeMaximumValue", "qualityOfHorizontalMeasurement" });
        const notes = try common.Annotations.read(row.code, row.root, settings.preferred_language, &.{});
        const range = depth_area.Range{
            .minimum = try common.number(attributes, "depthRangeMinimumValue"),
            .maximum = try common.number(attributes, "depthRangeMaximumValue"),
        };
        try scratch.add(depth_area.portray(range, settings.contours));
        if (settings.shared_edges and (range.minimum != null or range.maximum != null)) try @import("rules/depth_edges.zig").draw(scratch, row, range.minimum, settings);
        if (notes.name) |name| try scratch.pointName(name, "13030");
        try scratch.information("13030", settings, notes);
        return scratch.slice();
    }
    if (common.eq(row.code, "QualityOfBathymetricData")) {
        try survey.quality(scratch, row, settings);
        return scratch.slice();
    }
    if (common.eq(row.code, "DredgedArea")) {
        try survey.dredged(scratch, row, settings);
        return scratch.slice();
    }
    if (common.eq(row.code, "HighConfidenceDepthArea")) {
        try survey.swept(scratch, row, settings);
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
    if (common.eq(row.code, "Landmark") or common.eq(row.code, "SiloTank")) {
        try landmarks.draw(scratch, row, settings);
        return scratch.slice();
    }
    if (common.eq(row.code, "SpanFixed") or common.eq(row.code, "SpanOpening")) {
        try @import("rules/span.zig").draw(scratch, row, settings);
        return scratch.slice();
    }
    if (common.eq(row.code, "Bridge")) {
        try landmarks.bridge(scratch, row, settings);
        return scratch.slice();
    }
    if (common.eq(row.code, "MagneticVariation") or common.eq(row.code, "LocalMagneticAnomaly")) {
        try magnetic.draw(scratch, row, settings);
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
    if (std.meta.stringToEnum(simple.Kind, row.code)) |kind| {
        try simple.draw(scratch, kind, row, settings);
        return scratch.slice();
    }
    if (std.meta.stringToEnum(structures.Kind, row.code)) |kind| {
        try structures.draw(scratch, kind, row, settings);
        return scratch.slice();
    }
    if (std.meta.stringToEnum(places.Kind, row.code)) |kind| {
        try places.draw(scratch, kind, row, settings);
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
    if (std.meta.stringToEnum(zones.Kind, row.code)) |kind| {
        try zones.draw(scratch, kind, row, settings);
        return scratch.slice();
    }
    if (std.meta.stringToEnum(utilities.Kind, row.code)) |kind| {
        try utilities.draw(scratch, kind, row, settings);
        return scratch.slice();
    }
    return error.Unsupported;
}

fn forCell(arena: std.mem.Allocator, id: usize, row: anytype, settings: Settings, place: lights.Placement) !?[]const u8 {
    var scratch = Stream{ .arena = arena };
    const result = renderAt(&scratch, id, row, settings, place) catch |e| switch (e) {
        error.OutOfMemory => return e,
        error.Unsupported => return null,
    };
    if (scratch.len == 0) return result;
    return try arena.dupe(u8, result);
}

/// Which original feature IDs the Lua pass still needs to draw. The ID of
/// an association or a shared edge must not change in a mixed cell.
pub const Remaining = union(enum) {
    all,
    none,
    subset: []const usize,
};

/// Compare each original ID before the streams of a feature are joined.
/// A rule that declined the input has no bytes to compare, even when
/// the reference happens to draw nothing.
pub const Comparison = struct {
    missing: usize = 0,
    different: usize = 0,
    first_missing: ?usize = null,
    first_difference: ?usize = null,
    offset: usize = 0,

    pub fn check(reference: []const []const u8, actual: []const []const u8) Comparison {
        std.debug.assert(reference.len == actual.len);
        var result: Comparison = .{};
        for (reference, actual, 0..) |want, got, id| {
            if (got.len == 0) {
                if (result.missing == 0) result.first_missing = id;
                result.missing += 1;
            } else if (!std.mem.eql(u8, want, got)) {
                if (result.different == 0) {
                    result.first_difference = id;
                    while (result.offset < @min(want.len, got.len) and want[result.offset] == got[result.offset])
                        result.offset += 1;
                }
                result.different += 1;
            }
        }
        return result;
    }

    pub fn requireMatch(c: Comparison) !void {
        if (c.different != 0) return error.PortrayalMismatch;
        if (c.missing != 0) return error.UnsupportedPortrayalRule;
    }
};

test "the reference comparison counts unhandled inputs and byte differences separately" {
    const t = std.testing;
    const reference = [_][]const u8{ "NullInstruction", "abc", "def", "xy" };
    try Comparison.check(&reference, &reference).requireMatch();
    const missing = Comparison.check(&.{""}, &.{""});
    try t.expectError(error.UnsupportedPortrayalRule, missing.requireMatch());
    const changed = Comparison.check(&reference, &.{ "", "abc", "de", "xyz" });
    try t.expectEqual(1, changed.missing);
    try t.expectEqual(2, changed.different);
    try t.expectEqual(0, changed.first_missing.?);
    try t.expectEqual(2, changed.first_difference.?);
    try t.expectEqual(2, changed.offset);
    try t.expectError(error.PortrayalMismatch, changed.requireMatch());
    try t.expectError(error.PortrayalMismatch, Comparison.check(&.{ "a", "b" }, &.{ "b", "a" }).requireMatch());
}

pub const DangerSettings = struct {
    safety_contour: f64,
    safety_depth: f64,
    shallow_water_dangers: bool,
};

pub fn prepare(arena: std.mem.Allocator, rows: anytype, by_edge: []const bool, results: [][]const u8, settings: Settings) !Remaining {
    return prepareWithDangers(arena, rows, by_edge, results, settings, &.{});
}

/// The stream of each row, with no other engine behind this one. A row that a
/// rule cannot read gets the mark of an unknown object, so the rest of the
/// chart is still drawn. The IDs of these rows come back.
pub fn drawAll(arena: std.mem.Allocator, rows: anytype, by_edge: []const bool, results: [][]const u8, settings: Settings) ![]const usize {
    var unread: std.ArrayList(usize) = .empty;
    const index = try placement.Index.init(arena, rows);
    defer index.deinit(arena);
    for (rows, by_edge, results, 0..) |row, reads_edges, *out, id| {
        var own = settings;
        const known = !reads_edges or mixed(row, &own);
        const place = index.placement(rows, id, results[0..id], null).?;
        const stream = if (known) try forCell(arena, id, row, own, place) else null;
        if (stream) |s| if (s.len != 0) {
            out.* = s;
            continue;
        };
        out.* = try mark(arena, row, settings);
        try unread.append(arena, id);
    }
    return unread.items;
}

/// The mark of an object that a rule cannot read, with its dates and its
/// notes when these can be read.
pub fn mark(arena: std.mem.Allocator, row: anytype, settings: Settings) ![]const u8 {
    var scratch = Stream{ .arena = arena };
    scratch.dates(row.root.children) catch |e| switch (e) {
        error.OutOfMemory => return e,
        error.Unsupported => scratch.len = 0,
    };
    const start = scratch.len;
    common.unknown(&scratch, row, settings) catch |e| switch (e) {
        error.OutOfMemory => return e,
        error.Unsupported => {
            scratch.len = start;
            try common.question(&scratch, row, settings);
        },
    };
    return arena.dupe(u8, scratch.slice());
}

/// Sets the settings of a row of mixed quality. False when no rule reads the
/// edges of this row.
fn mixed(row: anytype, settings: *Settings) bool {
    const area = common.eq(row.primitive, "Surface") and common.oneOf(row.code, &.{ "LandArea", "Obstruction" });
    const shore = common.oneOf(row.code, &.{ "ShorelineConstruction", "Coastline" }) and !common.eq(row.primitive, "Point");
    const line = common.eq(row.code, "LandArea") and common.eq(row.primitive, "Curve");
    const each = (common.oneOf(row.code, &.{ "Obstruction", "DepthContour" }) and common.eq(row.primitive, "Curve")) or (common.eq(row.code, "Wreck") and common.eq(row.primitive, "Surface"));
    // A class on a shape that it does not have shows only its mark.
    if (common.accepts(row.code, row.primitive) and !area) {
        if (!shore and !line and !each) return false;
        if (!@hasField(@TypeOf(row), "boundary") or row.boundary.len == 0) return false;
    }
    settings.mixed_accuracy = true;
    return true;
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
        var settings = base;
        if (reads_edges and !mixed(row, &settings)) continue;
        if (overrides.len != 0) {
            const d = overrides[id];
            settings.contours.safety = common.digits(d.safety_contour, 10);
            settings.safety_depth = common.digits(d.safety_depth, 10);
            settings.shallow_water_dangers = d.shallow_water_dangers;
        }
        const place = index.placement(rows, id, results[0..id], 64) orelse continue;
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
    const rows = [_]Row{ .{}, .{ .code = "UnregisteredFeature" }, .{}, .{ .root = .{ .simple = &.{.{ .name = "depthRangeMinimumValue", .value = "?" }} } }, .{} };
    const edges = [_]bool{ false, false, true, false, false };
    var out: [rows.len][]const u8 = undefined;
    const s = Settings{ .shared_edges = false, .contours = .{ .shallow = 2, .safety = 10, .deep = 30, .four_shades = true } };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var scratch: Stream = .{};
    const danger = try render(&scratch, 1, Row{ .code = "Wreck", .root = .{ .simple = &.{.{ .name = "waterLevelEffect", .value = "3" }} } }, s);
    try std.testing.expect(std.mem.indexOf(u8, danger, "AlertReference:NavHazard") != null);
    try std.testing.expect(std.mem.indexOf(u8, danger, "PointInstruction:ISODGR01") != null);
    try std.testing.expect(std.mem.indexOf(u8, danger, "QUESMRK1") == null);
    const rest = try prepare(a, &rows, &edges, &out, s);
    try std.testing.expect(rest == .subset);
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

test "only navigation line categories one and two draw the bearing" {
    const t = std.testing;
    const angle: Case.Node = .{ .simple = &.{.{ .name = "orientationValue", .value = "86" }} };
    var scratch: Stream = .{};
    for ([_][]const u8{ "1", "2", "3", "" }) |cat| {
        const has_course = common.eq(cat, "1") or common.eq(cat, "2");
        const values = [_]Case.Pair{.{ .name = "categoryOfNavigationLine", .value = cat }};
        var row = Case{ .code = "NavigationLine", .primitive = "Curve", .root = .{
            .simple = if (cat.len != 0) &values else &.{},
            .children = &.{.{ .code = "orientation", .nodes = &.{angle} }},
        } };
        const stream = try render(&scratch, 1, row, Case.settings);
        try t.expectEqual(has_course, std.mem.indexOf(u8, stream, "TextInstruction:086 deg") != null);
        try t.expectEqual(has_course, std.mem.indexOf(u8, stream, "TextInstruction:") != null);
        row.root.children = &.{};
        const missing = try render(&scratch, 1, row, Case.settings);
        try t.expectEqual(has_course, std.mem.indexOf(u8, missing, "LineInstruction:QUESMRK1") != null);
    }
}

test "a submarine cable out of use keeps that line for each cable category" {
    var out: Stream = .{};
    for ([_][]const u8{ "1", "6", "10" }) |category| {
        const pairs = [_]Case.Pair{
            .{ .name = "categoryOfCable", .value = category },
            .{ .name = "status", .value = "1,4" },
        };
        var row = Case{ .code = "CableSubmarine", .primitive = "Curve", .root = .{ .simple = &pairs } };
        const disused = try render(&out, 0, row, Case.settings);
        try std.testing.expect(std.mem.endsWith(u8, disused, "ViewingGroup:34070;DrawingPriority:9;LineInstruction:CBLSUB08"));
        row.root.simple = pairs[0..1];
        const active = try render(&out, 0, row, Case.settings);
        const line: []const u8 = if (common.eq(category, "6")) "_simple_" else if (common.eq(category, "10")) "CBLSUB07" else "CBLSUB06";
        try std.testing.expect(std.mem.endsWith(u8, active, line));
    }
}

test "a submerged slope keeps its line, label and information in Display Other" {
    const row = Case{ .code = "SlopeTopline", .primitive = "Curve", .root = .{
        .simple = &.{.{ .name = "inTheWater", .value = "true" }},
        .children = &.{
            .{ .code = "featureName", .nodes = &.{.{ .simple = &.{
                .{ .name = "name", .value = "Cliff" }, .{ .name = "language", .value = "eng" }, .{ .name = "nameUsage", .value = "1" },
            } }} },
            .{ .code = "information", .nodes = &.{.{ .simple = &.{.{ .name = "text", .value = "Note" }} }} },
        },
    } };
    var out: Stream = .{};
    const stream = try render(&out, 0, row, Case.settings);
    try std.testing.expect(std.mem.startsWith(u8, stream, "ViewingGroup:33020;DrawingPriority:12;DisplayPlane:UnderRadar;LineInstruction:CLIFFSUB2"));
    try std.testing.expect(std.mem.indexOf(u8, stream, "ViewingGroup:32,33020;DrawingPriority:24;TextInstruction:Cliff") != null);
    try std.testing.expect(std.mem.indexOf(u8, stream, "ViewingGroup:33020,90020") != null);
}

test "a dredged depth can have a date, a date by itself gives no depth" {
    const pairs = [_]Case.Pair{
        .{ .name = "depthRangeMinimumValue", .value = "8" },
        .{ .name = "dredgedDate", .value = "202403--" },
    };
    var row = Case{ .code = "DredgedArea", .primitive = "Surface", .root = .{ .simple = &pairs } };
    var out: Stream = .{};
    const dated = try render(&out, 0, row, Case.settings);
    try std.testing.expect(std.mem.indexOf(u8, dated, "TextInstruction:8m (202403--);") != null);
    row.root.simple = pairs[1..];
    const missing = try render(&out, 0, row, Case.settings);
    try std.testing.expect(std.mem.indexOf(u8, missing, "TextInstruction:") == null);
    row.root.simple = pairs[0..1];
    const undated = try render(&out, 0, row, Case.settings);
    try std.testing.expect(std.mem.indexOf(u8, undated, "TextInstruction:8m;") != null);
}

test "an anchorage name moves with its boundary and occurs only once" {
    const row = Case{ .code = "AnchorageArea", .primitive = "Surface", .root = .{
        .children = &.{.{ .code = "featureName", .nodes = &.{.{ .simple = &.{
            .{ .name = "name", .value = "East" }, .{ .name = "language", .value = "eng" }, .{ .name = "nameUsage", .value = "1" },
        } }} }},
    } };
    var out: Stream = .{};
    var s = Case.settings;
    for ([_]bool{ false, true }) |plain| {
        s.plain_boundaries = plain;
        const text = try render(&out, 0, row, s);
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, text, "TextInstruction:East;"));
        const offset: []const u8 = if (plain) "LocalOffset:-3.51,-7.02;TextAlignHorizontal:End" else "LineInstruction:ACHARE51;LocalOffset:-3.51,7.02";
        try std.testing.expect(std.mem.indexOf(u8, text, offset) != null);
    }
}

test "an object that a rule cannot read gets the mark of an unknown object" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const bad = Case{ .code = "Wreck", .root = .{ .simple = &.{.{ .name = "valueOfSounding", .value = "?" }} } };
    // Not even the dates of this one can be read.
    const dated = Case{ .code = "Wreck", .root = .{
        .simple = &.{.{ .name = "valueOfSounding", .value = "?" }},
        .children = &.{.{ .code = "fixedDateRange", .nodes = &.{.{}} }},
    } };
    const rows = [_]Case{ .{ .code = "Wreck" }, bad, dated, .{ .code = "Wreck" } };
    var streams: [rows.len][]const u8 = undefined;
    const unread = try drawAll(arena.allocator(), &rows, &.{ false, false, false, false }, &streams, Case.settings);
    try t.expectEqualSlices(usize, &.{ 1, 2 }, unread);
    for (streams, 0..) |s, i| {
        const unknown = std.mem.indexOf(u8, s, "PointInstruction:QUESMRK1") != null;
        try t.expectEqual(i == 1 or i == 2, unknown);
        try t.expect(s.len != 0);
    }
}

test "a ferry route and a dolphin can have two categories" {
    const t = std.testing;
    var out: Stream = .{};
    const Shown = struct { code: []const u8, primitive: []const u8 = "Point", key: []const u8, value: []const u8, want: []const u8 };
    for ([_]Shown{
        .{ .code = "FerryRoute", .primitive = "Curve", .key = "categoryOfFerry", .value = "2,5", .want = "FERYRT01" },
        .{ .code = "FerryRoute", .primitive = "Curve", .key = "categoryOfFerry", .value = "2,3", .want = "FERYRT02" },
        .{ .code = "FerryRoute", .primitive = "Surface", .key = "categoryOfFerry", .value = "1,2", .want = "FRYARE52" },
        .{ .code = "Dolphin", .key = "categoryOfDolphin", .value = "1,2", .want = "MORFAC04" },
        .{ .code = "Dolphin", .key = "categoryOfDolphin", .value = "1", .want = "MORFAC03" },
    }) |w| {
        const row = Case{ .code = w.code, .primitive = w.primitive, .root = .{ .simple = &.{.{ .name = w.key, .value = w.value }} } };
        const stream = try render(&out, 0, row, Case.settings);
        try t.expect(std.mem.indexOf(u8, stream, w.want) != null);
    }
}

test "a mixed danger pass leaves only the unhandled feature for Lua" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const native_wreck = Case{ .code = "Wreck" };
    const fallback = Case{ .code = "Wreck", .root = .{ .simple = &.{.{ .name = "valueOfSounding", .value = "?" }} } };
    const danger = DangerSettings{ .safety_contour = 10, .safety_depth = 10, .shallow_water_dangers = true };
    const rows = [_]Case{ native_wreck, fallback, native_wreck };
    var streams: [3][]const u8 = undefined;
    const rest = try prepareWithDangers(arena.allocator(), &rows, &.{ false, false, false }, &streams, Case.settings, &.{ danger, danger, danger });
    try std.testing.expect(rest == .subset);
    try std.testing.expectEqualSlices(usize, &.{1}, rest.subset);
    try std.testing.expect(streams[0].len > 0 and streams[1].len == 0 and streams[2].len > 0);
}
