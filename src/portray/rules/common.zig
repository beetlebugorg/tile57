//! Shared parts of the native portrayal rules. Each feature builds its
//! instructions privately, committing them only when the whole rule succeeds.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const depth = @import("depth_area.zig");
const reads = @import("reads.zig").reads;
pub const accepts = @import("reads.zig").accepts;

pub const Error = error{ Unsupported, OutOfMemory };

pub const Settings = struct {
    contours: depth.Contours,
    shared_edges: bool,
    mixed_accuracy: bool = false,
    safety_depth: f64 = 10,
    safety_height: f64 = 0,
    shallow_water_dangers: bool = true,
    radar_overlay: bool = false,
    full_light_lines: bool = false,
    simplified_symbols: bool = false,
    plain_boundaries: bool = false,
    ignore_scale_minimum: bool = false,
    preferred_language: []const u8 = "eng",

    pub fn fromContext(ctx: anytype) Settings {
        return .{
            .contours = .fromContext(ctx),
            .shared_edges = ctx.shared_edges,
            .safety_depth = digits(ctx.safety_depth, 6),
            .safety_height = digits(ctx.safety_height, 6),
            .shallow_water_dangers = ctx.shallow_water_dangers,
            .radar_overlay = ctx.radar_overlay,
            .full_light_lines = ctx.full_light_lines,
            .simplified_symbols = ctx.simplified_symbols,
            .plain_boundaries = ctx.plain_boundaries,
            .ignore_scale_minimum = ctx.ignore_scale_minimum,
            .preferred_language = ctx.preferred_language,
        };
    }
    pub fn plane(s: Settings) []const u8 {
        return if (s.radar_overlay) "OverRadar" else "UnderRadar";
    }
};

pub const Stream = struct {
    buffer: [4096]u8 = undefined,
    /// The text, if it is longer than `buffer`. An area with a long safety
    /// contour names hundreds of edges.
    more: []u8 = &.{},
    /// Takes `more`. Without it a stream that is too long is an error.
    arena: ?std.mem.Allocator = null,
    len: usize = 0,

    pub fn slice(self: *const Stream) []const u8 {
        return if (self.more.len != 0) self.more[0..self.len] else self.buffer[0..self.len];
    }

    /// The free room, of `n` bytes or more.
    fn room(self: *Stream, n: usize) Error![]u8 {
        const all: []u8 = if (self.more.len != 0) self.more else &self.buffer;
        if (n <= all.len - self.len) return all[self.len..];
        const arena = self.arena orelse return error.Unsupported;
        const more = arena.alloc(u8, 2 * (self.len + n)) catch return error.OutOfMemory;
        @memcpy(more[0..self.len], self.slice());
        self.more = more;
        return more[self.len..];
    }

    pub fn append(self: *Stream, text: []const u8) Error!void {
        @memcpy((try self.room(text.len))[0..text.len], text);
        self.len += text.len;
    }

    pub fn add(self: *Stream, instruction: []const u8) Error!void {
        if (self.len != 0) try self.append(";");
        try self.append(instruction);
    }

    pub fn print(self: *Stream, comptime fmt: []const u8, args: anytype) Error!void {
        if (self.len != 0) try self.append(";");
        const size: usize = @intCast(std.fmt.count(fmt, args));
        self.len += (std.fmt.bufPrint(try self.room(size), fmt, args) catch unreachable).len;
    }

    pub fn start(self: *Stream, group: []const u8, priority: u8, plane: []const u8) Error!void {
        try self.print("ViewingGroup:{s};DrawingPriority:{d};DisplayPlane:{s}", .{ group, priority, plane });
    }

    fn readable(date: ?[]const u8) ?[]const u8 {
        const text = date orelse return null;
        return if (text.len == 8 and std.mem.indexOfNone(u8, text, "0123456789-") == null) text else null;
    }

    /// A date that nobody can read counts as absent, so the object is shown at
    /// more times, and never at fewer.
    pub fn dates(self: *Stream, children: anytype) Error!void {
        // The reference rules write a season before a lifetime.
        for ([_][]const u8{ "periodicDateRange", "fixedDateRange" }, [_]bool{ false, true }) |name, fixed| {
            const range = try single(children, name) orelse continue;
            const attrs = range.simple;
            try checkFor("", attrs, &.{ "dateStart", "dateEnd" });
            const start_ = readable(value(attrs, "dateStart"));
            const end = readable(value(attrs, "dateEnd"));
            if (start_ == null and end == null) continue;
            if (start_ != null and end != null) {
                try self.print("Date:{s},{s};TimeValid:closedInterval", .{ start_.?, end.? });
            } else if (fixed) {
                if (start_) |first| try self.print("Date:{s};TimeValid:geSemiInterval", .{first}) else try self.print("Date:,{s};TimeValid:leSemiInterval", .{end.?});
            }
        }
    }

    pub fn scale(self: *Stream, attrs: anytype, s: Settings) Error!void {
        if (s.ignore_scale_minimum) return;
        const raw = value(attrs, "scaleMinimum") orelse return;
        // Without a scale that can be read, the object is shown at each scale.
        const minimum = std.fmt.parseInt(u31, raw, 10) catch return;
        try self.print("ScaleMinimum:{d}", .{minimum});
    }

    /// Quote instruction separators in a single pass. An ampersand in
    /// the name must survive even when the next letter is an escape.
    pub fn textInstruction(self: *Stream, text: []const u8) Error!void {
        if (text.len == 0) return;
        try self.add("TextInstruction:");
        try self.escaped(text);
    }

    /// A text in its own viewing group, then back to the group of the object.
    /// The name of an object can be empty, if it is not in the language of the
    /// mariner. Then only the position of the text remains.
    pub fn named(self: *Stream, subgroup: []const u8, group: []const u8, priority: u8, prefix: []const u8, name: []const u8) Error!void {
        if (name.len == 0) return;
        try self.print("ViewingGroup:{s},{s};DrawingPriority:24;TextInstruction:{s}", .{ subgroup, group, prefix });
        try self.escaped(name);
        try self.print("ViewingGroup:{s};DrawingPriority:{d}", .{ group, priority });
    }

    pub fn escaped(self: *Stream, text: []const u8) Error!void {
        var rest = text;
        while (std.mem.indexOfAny(u8, rest, "&;:,")) |i| {
            try self.append(rest[0..i]);
            try self.append(switch (rest[i]) {
                '&' => "&a",
                ';' => "&s",
                ':' => "&c",
                ',' => "&m",
                else => unreachable,
            });
            rest = rest[i + 1 ..];
        }
        try self.append(rest);
    }

    pub fn pointName(self: *Stream, name: []const u8, group: []const u8) Error!void {
        if (name.len == 0) return;
        try self.add("TextAlignHorizontal:Center;TextAlignVertical:Top;LocalOffset:0,-3.51;FontColor:CHBLK");
        try self.print("ViewingGroup:32,{s};DrawingPriority:24", .{group});
        try self.textInstruction(name);
        try self.print("ViewingGroup:{s}", .{group});
    }

    const reset = "LocalOffset:0,0;LinePlacement:Relative,0.5;AreaPlacement:VisibleParts;AreaCRS:GlobalGeometry;Rotation:PortrayalCRS,0;ScaleFactor:1;ClearGeometry;Hover:true";

    pub fn information(self: *Stream, group: []const u8, s: Settings, notes: Annotations) Error!void {
        if (notes.has_text or notes.has_file) {
            try self.add(reset);
            if (notes.has_text) try self.print("DisplayPlane:{s};ViewingGroup:{s},90020;DrawingPriority:24;PointInstruction:INFORM01", .{ s.plane(), group });
            if (notes.has_file) try self.print("DisplayPlane:{s};ViewingGroup:{s},90021;DrawingPriority:24;PointInstruction:INFORM01", .{ s.plane(), group });
        }
        if (notes.dated) try self.dateMark(group, s);
    }

    /// The mark of an object with dates.
    pub fn dateMark(self: *Stream, group: []const u8, s: Settings) Error!void {
        try self.add(reset);
        try self.print("DisplayPlane:{s};ViewingGroup:{s},90022;DrawingPriority:24;PointInstruction:CHDATD01", .{ s.plane(), group });
    }
};

pub fn eq(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

pub fn value(attrs: anytype, key: []const u8) ?[]const u8 {
    for (attrs) |a| if (eq(a.name, key)) return a.value;
    return null;
}

pub fn number(attrs: anytype, key: []const u8) Error!?f64 {
    const v = value(attrs, key) orelse return null;
    return depth.parseDepth(v) orelse return error.Unsupported;
}

/// The number, or none if the chart has a value that is no number.
pub fn numberIf(attrs: anytype, key: []const u8) ?f64 {
    return depth.parseDepth(value(attrs, key) orelse return null);
}

pub fn code(attrs: anytype, key: []const u8) Error!?u16 {
    const v = value(attrs, key) orelse return null;
    return std.fmt.parseInt(u16, v, 10) catch error.Unsupported;
}

/// A yes or no. Only "1" and "true" are a yes, as in the reference rules. Some
/// S-57 attributes with a list of values are a yes or no in S-101: CATTRK 2,
/// not based on fixed marks, is a no.
pub fn flag(attrs: anytype, key: []const u8) Error!bool {
    const text = value(attrs, key) orelse return false;
    return eq(text, "1") or eq(text, "true");
}

/// A setting with `n` digits that count. The rules take a setting in this form,
/// so 5.400000000000001 is the same contour as 5.4.
pub fn digits(v: f64, comptime n: comptime_int) f64 {
    if (v == 0 or !std.math.isFinite(v)) return v;
    const shift = n - 1 - @floor(@log10(@abs(v)));
    if (@abs(shift) > 22) return v;
    const scale = std.math.pow(f64, 10, @abs(shift));
    return if (shift >= 0) @round(v * scale) / scale else @round(v / scale) * scale;
}

test digits {
    for ([_][2]f64{ .{ 5.400000000000001, 5.4 }, .{ 11.499999999999998, 11.5 }, .{ -0.1 - 0.2, -0.3 }, .{ 30, 30 }, .{ 0, 0 }, .{ 1234567, 1234570 }, .{ 9.9999999, 10 } }) |pair|
        try std.testing.expectEqual(pair[1], digits(pair[0], 6));
}

/// A list of numeric codes. The rule tests membership in the set,
/// regardless of the order in which the chart gives the values.
pub fn codes(comptime n: usize, attrs: anytype, key: []const u8) Error!std.StaticBitSet(n) {
    var set = std.StaticBitSet(n).empty;
    const text = value(attrs, key) orelse return set;
    var it = std.mem.splitScalar(u8, text, ',');
    while (it.next()) |part| {
        const id = std.fmt.parseInt(u16, part, 10) catch return error.Unsupported;
        if (id < n) set.set(id);
    }
    return set;
}

pub fn oneOf(v: []const u8, names: []const []const u8) bool {
    for (names) |name| if (eq(name, v)) return true;
    return false;
}

/// S-57 keeps source metadata alongside the attributes used for portrayal.
/// Ignore an attribute only when the reference rule of this class does not
/// read it. One that it reads and this rule does not know, declines. Repeated
/// fields always fail.
pub fn checkFor(feature: []const u8, attrs: anytype, allowed: []const []const u8) Error!void {
    for (attrs, 0..) |attr, i| {
        if (!oneOf(attr.name, &.{ "scaleMinimum", "pictorialRepresentation" }) and !oneOf(attr.name, allowed) and reads(feature, attr.name)) return error.Unsupported;
        if (value(attrs[0..i], attr.name) != null) return error.Unsupported;
    }
}

pub const Annotations = struct {
    /// Empty if the object has a name, and none for the mariner.
    name: ?[]const u8 = null,
    /// Also for the note about the shape of a topmark or a daymark.
    has_text: bool = false,
    has_file: bool = false,
    dated: bool = false,

    pub fn read(feature: []const u8, root: anytype, lang: []const u8, other: []const []const u8) Error!Annotations {
        const children = root.children;
        var result = Annotations{ .has_file = value(root.simple, "pictorialRepresentation") != null };
        var named = false;
        for (children) |child| {
            if (eq(child.code, "featureName")) {
                // The rules look for a text only if the first node has a name.
                named = named or (child.nodes.len != 0 and value(child.nodes[0].simple, "name") != null);
                // The nodes of one attribute are together.
                if (result.name == null) result.name = shownName(child.nodes, lang);
            } else if (eq(child.code, "information")) {
                for (child.nodes) |node| {
                    const text = value(node.simple, "text") != null;
                    const file = value(node.simple, "fileReference") != null;
                    result.has_text = result.has_text or text;
                    result.has_file = result.has_file or file;
                }
            } else if (oneOf(child.code, &.{ "fixedDateRange", "periodicDateRange" })) {
                result.dated = true;
            } else if (eq(child.code, "shapeInformation")) {
                result.has_text = result.has_text or child.nodes.len != 0;
            } else if (feature.len != 0 and !oneOf(child.code, other) and reads(feature, child.code)) return error.Unsupported;
        }
        if (comptime @hasField(std.meta.Elem(@FieldType(std.meta.Elem(@TypeOf(children)), "nodes")), "children")) {
            for (children) |child| if (eq(child.code, "topmark")) for (child.nodes) |mark| for (mark.children) |note| {
                if (eq(note.code, "shapeInformation") and note.nodes.len != 0) result.has_text = true;
            };
        }
        if (result.name == null and named) result.name = "";
        return result;
    }
};

/// The name of an object to show. `languages` is a list, and the first
/// language with a name wins. Without one, it is the first default name of the
/// chart, with a `nameUsage` of 1. A name with no usage, or with one that is
/// not 1 or 2, is not for a chart.
fn shownName(nodes: anytype, languages: []const u8) ?[]const u8 {
    if (nodes.len == 0 or value(nodes[0].simple, "name") == null) return null;
    var default: ?[]const u8 = null;
    var it = std.mem.tokenizeAny(u8, languages, ", \t\r\n");
    while (it.next()) |language| for (nodes) |node| {
        const name = value(node.simple, "name") orelse continue;
        const usage = value(node.simple, "nameUsage") orelse continue;
        const first = eq(usage, "1");
        if ((first or eq(usage, "2")) and eq(value(node.simple, "language") orelse "", language)) return name;
        if (first and default == null) default = name;
    };
    return default;
}

test "a name needs a usage, and the languages go in their order" {
    const Attribute = struct { name: []const u8, value: []const u8 };
    const Node = struct { simple: []const Attribute };
    const make = struct {
        fn node(comptime language: []const u8, comptime usage: []const u8, comptime name: []const u8) Node {
            return .{ .simple = &.{ .{ .name = "language", .value = language }, .{ .name = "nameUsage", .value = usage }, .{ .name = "name", .value = name } } };
        }
    }.node;
    const nodes = [_]Node{ comptime make("eng", "1", "South"), comptime make("und", "2", "Zuid"), comptime make("fra", "3", "Sud") };
    for ([_][3][]const u8{ .{ "eng", "South", "" }, .{ "nld,und,eng", "Zuid", "" }, .{ "nld, eng,und", "South", "" }, .{ "fra,und", "Zuid", "" }, .{ "fra", "South", "" } }) |case|
        try std.testing.expectEqualStrings(case[1], shownName(&nodes, case[0]).?);
    try std.testing.expect(shownName(&nodes, "") == null);
    try std.testing.expect(shownName(nodes[1..], "fra") == null);
    const plain = [_]Node{.{ .simple = &.{ .{ .name = "language", .value = "eng" }, .{ .name = "name", .value = "No usage" } } }};
    try std.testing.expect(shownName(&plain, "eng") == null);
}

/// The first name of an object in any language.
pub fn firstName(children: anytype) ?[]const u8 {
    for (children) |child| if (eq(child.code, "featureName") and child.nodes.len != 0) return value(child.nodes[0].simple, "name");
    return null;
}

/// The mark of an object that the rules cannot draw, such as a class on a
/// primitive that it does not have. It has no minimum scale.
pub fn unknown(out: *Stream, row: anytype, s: Settings) Error!void {
    const notes = try Annotations.read("", row.root, s.preferred_language, &.{});
    try question(out, row, s);
    try out.information("21010", s, notes);
}

/// Only the mark of an unknown object, with no notes.
pub fn question(out: *Stream, row: anytype, s: Settings) Error!void {
    if (eq(row.primitive, "Surface")) {
        try out.start("21010", 15, "UnderRadar");
        try out.add("PointInstruction:QUESMRK1");
        try out.add(if (s.plain_boundaries) "Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHMGD;LineInstruction:_simple_" else "LineInstruction:QUESMRK1");
    } else {
        try out.print("DisplayPlane:{s};ViewingGroup:21010;DrawingPriority:15;", .{s.plane()});
        try out.append(if (eq(row.primitive, "Point")) "PointInstruction:QUESMRK1" else "LineInstruction:QUESMRK1");
    }
}

test "names escape separators once" {
    var out = Stream{};
    try out.textInstruction("Fort, No: 4; &s");
    try std.testing.expectEqualStrings("TextInstruction:Fort&m No&c 4&s &as", out.slice());
}

/// Check a nested node of a class at precisely its own level. As on the feature, a
/// field or a complex attribute that the reference rule of the class does not read
/// changes nothing, and one that it reads here has to be known.
pub fn checkNode(class: []const u8, node: anytype, fields: []const []const u8, children: []const []const u8) Error!void {
    return checkNodeWith(class, node, fields, children, &.{});
}

/// The same check of a node that can also have more than one of each part in `many`.
pub fn checkNodeWith(class: []const u8, node: anytype, fields: []const []const u8, children: []const []const u8, many: []const []const u8) Error!void {
    for (node.simple, 0..) |field, i| {
        if ((!oneOf(field.name, fields) and reads(class, field.name)) or value(node.simple[0..i], field.name) != null) return error.Unsupported;
    }
    if (comptime @hasField(@TypeOf(node.*), "children")) {
        for (node.children, 0..) |child, i| {
            if (oneOf(child.code, many)) continue;
            if (!oneOf(child.code, children)) {
                if (reads(class, child.code)) return error.Unsupported;
                continue;
            }
            if (child.nodes.len != 1) return error.Unsupported;
            for (node.children[0..i]) |earlier| if (eq(earlier.code, child.code)) return error.Unsupported;
        }
    }
}

/// Disallow ambiguous complex fields. The caller can route an unsupported
/// multi-valued field to the reference engine without selecting a first child.
pub fn single(children: anytype, name: []const u8) Error!?*const @TypeOf(children[0].nodes[0]) {
    var result: ?*const @TypeOf(children[0].nodes[0]) = null;
    for (children) |child| {
        if (!eq(child.code, name)) continue;
        if (result != null or child.nodes.len != 1) return error.Unsupported;
        result = &child.nodes[0];
    }
    return result;
}

/// Each part of the name `name`, in the order of the object.
pub fn each(children: anytype, name: []const u8) Error!@TypeOf(children[0].nodes) {
    var result: ?@TypeOf(children[0].nodes) = null;
    for (children) |child| {
        if (!eq(child.code, name)) continue;
        if (result != null) return error.Unsupported;
        result = child.nodes;
    }
    return result orelse &.{};
}

test "nested checks reject extra fields, extra children and repeats" {
    const Pair = struct { name: []const u8, value: []const u8 = "1" };
    const Child = struct { code: []const u8, nodes: []const u8 = "x" };
    const N = struct { simple: []const Pair = &.{}, children: []const Child = &.{} };
    const good = Pair{ .name = "sectorBearing" };
    for ([_]N{
        .{ .simple = &.{.{ .name = "reportedDate" }} },
        .{ .simple = &.{.{ .name = "scaleMinimum" }} },
        .{ .simple = &.{ good, good } },
        .{ .children = &.{.{ .code = "extra" }} },
        .{ .children = &.{.{ .code = "orientation", .nodes = "" }} },
        .{ .children = &.{.{ .code = "orientation", .nodes = "xy" }} },
        .{ .children = &.{ .{ .code = "orientation" }, .{ .code = "orientation" } } },
    }) |bad| try std.testing.expectError(error.Unsupported, checkNode("", &bad, &.{"sectorBearing"}, &.{"orientation"}));
    const valid = N{ .simple = &.{good}, .children = &.{.{ .code = "orientation" }} };
    try checkNode("", &valid, &.{"sectorBearing"}, &.{"orientation"});
    // The rule of the class does not read these two.
    const more = N{ .simple = &.{ good, .{ .name = "reportedDate" } }, .children = &.{.{ .code = "signalSequence" }} };
    try checkNode("LightSectored", &more, &.{"sectorBearing"}, &.{"orientation"});
}
