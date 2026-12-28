//! Shared parts of the native portrayal rules. Each feature builds its
//! instructions privately, committing them only when the whole rule succeeds.
const std = @import("std");
const depth = @import("depth_area.zig");

pub const Error = error{Unsupported};

pub const Settings = struct {
    contours: depth.Contours,
    shared_edges: bool,
    safety_depth: f64 = 10,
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
            .safety_depth = ctx.safety_depth,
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
    // A longer stream belongs on the reference path. Never truncate one.
    buffer: [4096]u8 = undefined,
    len: usize = 0,

    pub fn slice(self: *const Stream) []const u8 {
        return self.buffer[0..self.len];
    }

    pub fn append(self: *Stream, text: []const u8) Error!void {
        if (text.len > self.buffer.len - self.len) return error.Unsupported;
        @memcpy(self.buffer[self.len..][0..text.len], text);
        self.len += text.len;
    }

    pub fn add(self: *Stream, instruction: []const u8) Error!void {
        if (self.len != 0) try self.append(";");
        try self.append(instruction);
    }

    pub fn print(self: *Stream, comptime fmt: []const u8, args: anytype) Error!void {
        if (self.len != 0) try self.append(";");
        const added = std.fmt.bufPrint(self.buffer[self.len..], fmt, args) catch return error.Unsupported;
        self.len += added.len;
    }

    pub fn start(self: *Stream, group: []const u8, priority: u8, plane: []const u8) Error!void {
        try self.print("ViewingGroup:{s};DrawingPriority:{d};DisplayPlane:{s}", .{ group, priority, plane });
    }

    pub fn scale(self: *Stream, attrs: anytype, s: Settings) Error!void {
        if (s.ignore_scale_minimum) return;
        const raw = value(attrs, "scaleMinimum") orelse return;
        const minimum = std.fmt.parseInt(u31, raw, 10) catch return error.Unsupported;
        try self.print("ScaleMinimum:{d}", .{minimum});
    }

    /// Quote instruction separators in a single pass. An ampersand in
    /// the name must survive even when the next letter is an escape.
    pub fn textInstruction(self: *Stream, text: []const u8) Error!void {
        try self.add("TextInstruction:");
        try self.escaped(text);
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
        try self.add("TextAlignHorizontal:Center;TextAlignVertical:Top;LocalOffset:0,-3.51;FontColor:CHBLK");
        try self.print("ViewingGroup:32,{s};DrawingPriority:24", .{group});
        try self.textInstruction(name);
        try self.print("ViewingGroup:{s}", .{group});
    }

    pub fn information(self: *Stream, group: []const u8, s: Settings, notes: Annotations) Error!void {
        if (!notes.has_text and !notes.has_file) return;
        try self.add("LocalOffset:0,0;LinePlacement:Relative,0.5;AreaPlacement:VisibleParts;AreaCRS:GlobalGeometry;Rotation:PortrayalCRS,0;ScaleFactor:1;ClearGeometry;Hover:true");
        if (notes.has_text) try self.print("DisplayPlane:{s};ViewingGroup:{s},90020;DrawingPriority:24;PointInstruction:INFORM01", .{ s.plane(), group });
        if (notes.has_file) try self.print("DisplayPlane:{s};ViewingGroup:{s},90021;DrawingPriority:24;PointInstruction:INFORM01", .{ s.plane(), group });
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

pub fn code(attrs: anytype, key: []const u8) Error!?u16 {
    const v = value(attrs, key) orelse return null;
    return std.fmt.parseInt(u16, v, 10) catch error.Unsupported;
}

pub fn flag(attrs: anytype, key: []const u8) Error!bool {
    const text = value(attrs, key) orelse return false;
    if (eq(text, "1") or eq(text, "true")) return true;
    if (eq(text, "0") or eq(text, "false")) return false;
    return error.Unsupported;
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

pub fn check(attrs: anytype, allowed: []const []const u8) Error!void {
    for (attrs, 0..) |attr, i| {
        if (!eq(attr.name, "scaleMinimum") and !oneOf(attr.name, allowed)) return error.Unsupported;
        if (value(attrs[0..i], attr.name) != null) return error.Unsupported;
    }
}

pub const Annotations = struct {
    name: ?[]const u8 = null,
    has_text: bool = false,
    has_file: bool = false,

    pub fn read(children: anytype, lang: []const u8, other: []const []const u8) Error!Annotations {
        var result = Annotations{};
        var fallback: ?[]const u8 = null;
        for (children) |child| {
            if (eq(child.code, "featureName")) {
                for (child.nodes) |node| {
                    // The first match for the preferred language wins.
                    // Later alternatives need not even have been fetched.
                    if (result.name != null) break;
                    const name = value(node.simple, "name") orelse return error.Unsupported;
                    if (name.len == 0 or std.mem.indexOfAny(u8, name, "\r\n\x00") != null) return error.Unsupported;
                    if (eq(value(node.simple, "language") orelse "", lang)) result.name = name;
                    if (eq(value(node.simple, "nameUsage") orelse "", "1") and fallback == null) fallback = name;
                }
            } else if (eq(child.code, "information")) {
                if (child.nodes.len == 0) return error.Unsupported;
                for (child.nodes) |node| {
                    const text = value(node.simple, "text") != null;
                    const file = value(node.simple, "fileReference") != null;
                    if (!text and !file) return error.Unsupported;
                    result.has_text = result.has_text or text;
                    result.has_file = result.has_file or file;
                }
            } else if (!oneOf(child.code, other)) return error.Unsupported;
        }
        if (result.name == null) result.name = fallback;
        return result;
    }
};

test "names escape separators once" {
    var out = Stream{};
    try out.textInstruction("Fort, No: 4; &s");
    try std.testing.expectEqualStrings("TextInstruction:Fort&m No&c 4&s &as", out.slice());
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
