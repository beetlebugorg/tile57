//! Light characteristics, colours and placement of flares.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const c = @import("common.zig");
const Stream = c.Stream;
const Error = c.Error;
const Str = []const u8;

pub const Kind = enum { LightAllAround, LightAirObstruction, LightFogDetector, LightSectored };

pub const Placement = struct {
    prior_labels: usize = 0,
    another_flare: bool = false,
};

// A value that a rule cannot read costs only its own part of the text. The
// light keeps its symbol, its arc and its colour. Only a sector with no known
// direction has none to draw.

const Colour = struct {
    first: u16 = 0,
    second: u16 = 0,
    text: [40]u8 = undefined,
    len: usize = 0,

    fn parse(raw: ?Str) Error!Colour {
        return read(raw, false);
    }

    /// The colours of a light with sectors. Its label names each colour once,
    /// and other lights repeat one that comes back after another.
    fn parseOnce(raw: ?Str) Error!Colour {
        return read(raw, true);
    }

    fn read(raw: ?Str, once: bool) Error!Colour {
        var seen = std.StaticBitSet(14).empty;
        var colours = Colour{};
        var it = std.mem.splitScalar(u8, raw orelse return colours, ',');
        const names = [_]Str{ "", "W", "B", "R", "G", "Bu", "Y", "Gy", "Br", "Y", "Vi", "Y", "Mag", "R" };
        var previous: Str = "";
        var n: usize = 0;
        while (it.next()) |part| {
            const code = std.fmt.parseInt(u16, part, 10) catch 0;
            if (n == 0) colours.first = code;
            if (n == 1) colours.second = code;
            n += 1;
            // A colour that the rules do not know has no letter.
            if (code >= names.len or code == 0) continue;
            // Several numbers share a letter, so the number counts here.
            if (once and seen.isSet(code)) continue;
            seen.set(code);
            const name = names[code];
            if (c.eq(name, previous)) continue;
            if (name.len > colours.text.len - colours.len) break;
            @memcpy(colours.text[colours.len..][0..name.len], name);
            colours.len += name.len;
            previous = name;
        }
        return colours;
    }

    fn main(self: Colour) u16 {
        return if (self.first == 1 and (self.second == 3 or self.second == 4)) self.second else self.first;
    }

    fn flare(self: Colour) Str {
        return switch (self.main()) {
            1, 6, 11 => "LIGHTS13",
            3 => "LIGHTS11",
            4 => "LIGHTS12",
            5 => "LIGHTS14",
            else => "LITDEF11",
        };
    }

    fn line(self: Colour) Str {
        return switch (self.main()) {
            1, 6, 11 => "LITYW",
            3 => "LITRD",
            4 => "LITGN",
            else => "CHMGD",
        };
    }

    /// The ring of a major all-round light shows an amber part when the
    /// main colour has none of its own. An arc of a sector does not.
    fn ring(self: Colour) Str {
        return if (self.first == 5 and self.second == 6) "LITYW" else self.line();
    }
};

const Category = struct {
    aero: bool = false,
    special: ?Str = null,
    /// The words before the characteristic, one per category that has
    /// one, in the order of the list of the chart.
    words: [40]u8 = undefined,
    len: usize = 0,

    fn say(cat: *Category, word: Str) void {
        if (word.len > cat.words.len - cat.len) return;
        @memcpy(cat.words[cat.len..][0..word.len], word);
        cat.len += word.len;
    }

    fn parse(raw: ?Str) Error!Category {
        var cat = Category{};
        var it = std.mem.splitScalar(u8, raw orelse return cat, ',');
        while (it.next()) |part| {
            const v = std.fmt.parseInt(u16, part, 10) catch continue;
            switch (v) {
                1 => cat.say("Dir "),
                5 => {
                    cat.aero = true;
                    cat.say("Aero ");
                },
                7 => cat.say("Fog Det Lt "),
                8, 11 => cat.special = "LIGHTS82",
                9 => if (cat.special == null) {
                    cat.special = "LIGHTS81";
                },
                else => {},
            }
        }
        return cat;
    }
};

const Rhythm = struct {
    characteristic: u16 = 0,
    group: Str = "",
    period: ?f64 = null,

    fn read(a: anytype) Error!Rhythm {
        return .{
            .characteristic = std.fmt.parseInt(u16, c.value(a, "lightCharacteristic") orelse "", 10) catch 0,
            .group = c.value(a, "signalGroup") orelse "",
            .period = c.numberIf(a, "signalPeriod"),
        };
    }
};

/// One parenthesized signal group belongs to one part of the light.
/// A plus inside parentheses belongs to that group. A chart can give a group
/// with no parentheses, and the label shows it as it is.
fn nextGroup(out: *Stream, rest: *Str) Error!void {
    const s = rest.*;
    if (s.len == 0) return;
    const end = if (std.mem.indexOfScalar(u8, s, ')')) |close| close + 1 else s.len;
    const group = s[0..end];
    rest.* = s[end..];
    for (group) |ch| if (std.ascii.isControl(ch)) return;
    if (!std.unicode.utf8ValidateSlice(group)) return;
    if (!c.oneOf(group, &.{ "()", "(1)" })) try out.escaped(group);
}
const Description = struct {
    category: Category,
    colours: Colour,
    rhythm: Rhythm,
    height: ?f64,
    range: ?f64,
    /// The least range of the sectors, when they have more than one.
    least: ?Least = null,
    status: ?Str,
    /// A person works the light.
    manual: bool = false,

    /// Two ranges have a slash between them, and more than two have a dash.
    const Least = struct { range: f64, only_two: bool };

    fn write(d: Description, out: *Stream) Error!void {
        const abbr = [_]Str{
            "", "F", "Fl", "LFl", "Q", "VQ", "UQ", "Iso", "Oc", "IQ", "IVQ", "IUQ", "Mo", "FFl", "Fl", "OcFl", "FLFl", "AlOc", "AlLFl", "AlFl", "Al", "", "", "", "", "Q", "VQ", "UQ", "Al", "AlF Fl",
        };
        try out.append(d.category.words[0..d.category.len]);
        const r = d.rhythm;
        const name = if (r.characteristic < abbr.len) abbr[r.characteristic] else "";
        if (name.len > 0) {
            try out.append(name);
            var rest = r.group;
            try nextGroup(out, &rest);
            switch (r.characteristic) {
                14, 25, 26, 27 => {
                    try out.append("+LFl");
                    try nextGroup(out, &rest);
                },
                else => {},
            }
            // The chart can give more groups than the characteristic has
            // parts. The label shows the group of each part and no other.
        }
        if (d.colours.len > 0) {
            try out.append(" ");
            try out.append(d.colours.text[0..d.colours.len]);
        }
        const numbers = [_]?f64{ shown(r.period), shown(d.height), shown(d.range) };
        for (numbers) |v| if (v != null) break try out.append(" ");
        inline for (numbers, .{ "s", "m", "M" }) |val, unit| {
            if (val) |v| {
                var buf: [72]u8 = undefined;
                const least = if (d.least) |l| shown(l.range) else null;
                const text = if (unit[0] == 'M' and least != null and least.? != v)
                    std.fmt.bufPrint(&buf, "{d}{s}{d}M", .{ v, if (d.least.?.only_two) "/" else "-", least.? })
                else
                    std.fmt.bufPrint(&buf, "{d}" ++ unit, .{v});
                try out.append(text catch return error.Unsupported);
            }
        }
        var it = std.mem.splitScalar(u8, d.status orelse "", ',');
        while (it.next()) |part| {
            if (part.len == 0) continue;
            const status = std.fmt.parseInt(u16, part, 10) catch continue;
            try out.append(switch (status) {
                2 => "(occas)",
                7 => "(temp)",
                8 => "(priv)",
                11 => "(exting)",
                17 => "(U)",
                else => "",
            });
        }
        if (d.manual) try out.append("(man)");
    }

    /// A number that a label has room for.
    fn shown(value: ?f64) ?f64 {
        const v = value orelse return null;
        return if (@abs(v) > 1e6 or (v != 0 and @abs(v) < 1e-4)) null else v;
    }

    fn label(d: Description, out: *Stream, placement: Placement, priority: u8, above: bool) Error!void {
        try out.add(if (above) "FontColor:CHBLK;LocalOffset:7.02,3.51;TextAlignHorizontal:Start;TextAlignVertical:Bottom" else "FontColor:CHBLK;LocalOffset:7.02,0;TextAlignHorizontal:Start;TextAlignVertical:Center");
        if (placement.prior_labels != 0) {
            const shift = placement.prior_labels * 351;
            if (shift % 100 == 0) try out.print("TextVerticalOffset:-{d}", .{shift / 100}) else if (shift % 10 == 0) try out.print("TextVerticalOffset:-{d}.{d}", .{ shift / 100, shift % 100 / 10 }) else try out.print("TextVerticalOffset:-{d}.{d:0>2}", .{ shift / 100, shift % 100 });
        }
        // The offset stays for a name after it, also when this light has no text.
        const before = out.len;
        try out.add("ViewingGroup:23,27070;DrawingPriority:24;TextInstruction:");
        const start = out.len;
        try d.write(out);
        if (out.len == start) {
            out.len = before;
            return;
        }
        try out.print("ViewingGroup:27070;DrawingPriority:{d}", .{priority});
    }
};

fn arcStyle(out: *Stream, token: Str) Error!void {
    try out.add("LineStyle:_simple_,,1.28,CHBLK;LineInstruction:_simple_");
    try out.print("LineStyle:_simple_,,0.64,{s};LineInstruction:_simple_;ClearGeometry", .{token});
}

pub fn draw(out: *Stream, kind: Kind, place: Placement, row: anytype, s: c.Settings) Error!void {
    const point = c.eq(row.primitive, "Point");
    const a = row.root.simple;
    // Flat S-57 attributes may be retained beside the normalized light.
    // Only accept those copies when the corresponding node is present.
    const fields = [_][]const u8{ "categoryOfLight", "colour", "majorLight", "height", "valueOfNominalRange", "status", "signalGeneration", "flareBearing" };
    const rhythm_fields = fields ++ [_][]const u8{ "lightCharacteristic", "signalGroup", "signalPeriod" };
    const sector_fields = rhythm_fields ++ [_][]const u8{ "lightVisibility", "sectorArcExtension", "sectorLimitOne", "sectorLimitTwo", "orientationValue" };
    const rhythm_node = try c.single(row.root.children, "rhythmOfLight");
    const has_sectors = (try c.each(row.root.children, "sectorCharacteristics")).len != 0;
    try c.checkFor(@tagName(kind), a, if (kind == .LightSectored and has_sectors) &sector_fields else if (kind != .LightSectored and rhythm_node != null) &rhythm_fields else &fields);
    const notes = try c.Annotations.read(row.code, row.root, s.preferred_language, &.{ "rhythmOfLight", "sectorCharacteristics", "orientation" });
    // A flare belongs to a point. The ring of a major light and the marks of
    // a flood light and a strip light have no such condition.
    if (!point) {
        const category = try Category.parse(if (kind == .LightAllAround) c.value(a, "categoryOfLight") else null);
        const rhythm = if (rhythm_node) |node| c.value(node.simple, "lightCharacteristic") else null;
        const morse = if (rhythm) |v| c.eq(v, "12") else false;
        const ring = kind == .LightAllAround and !category.aero and !morse and c.oneOf(c.value(a, "majorLight") orelse "", &.{ "true", "1" });
        if (category.special == null and !ring) return c.unknown(out, row, s);
    }
    try out.scale(a, s);
    try out.start("27070", 24, s.plane());
    try out.add("Hover:true");
    if (kind == .LightSectored) {
        try sector(out, place, row, s);
        if (notes.name) |name| try out.pointName(name, "27070");
        return out.information("27070", s, notes);
    }
    const air = kind != .LightAllAround;
    const category = try Category.parse(if (air) null else c.value(a, "categoryOfLight"));
    if (category.special) |symbol| {
        try out.print("PointInstruction:{s}", .{symbol});
        if (notes.name) |name| try out.pointName(name, "27070");
        return out.information("27070", s, notes);
    }
    const colours = try Colour.parse(c.value(a, "colour"));
    const major = try c.flag(a, "majorLight");
    const rhythm = if (rhythm_node) |node| blk: {
        try c.checkNode(row.code, node, &.{ "lightCharacteristic", "signalGroup", "signalPeriod" }, &.{});
        break :blk try Rhythm.read(node.simple);
    } else Rhythm{};
    const generation = c.codes(8, a, "signalGeneration") catch std.StaticBitSet(8).empty;
    var manual = generation.isSet(5) or generation.isSet(6);
    var offset = false;
    if (!air and rhythm.characteristic != 12 and !category.aero and major) {
        try out.add("ArcByRadius:0,0,26,0,360;AugmentedPath:LocalCRS,LocalCRS,LocalCRS");
        try arcStyle(out, colours.ring());
    } else {
        manual = manual or generation.isSet(3);
        const bearing = c.numberIf(a, "flareBearing");
        offset = if (bearing) |v| v == 45 else place.another_flare and switch (colours.first) {
            1, 6, 11 => true,
            else => false,
        };
        const angle: Str = if (bearing != null) c.value(a, "flareBearing").? else if (offset) "45" else "135";
        try out.print("Rotation:PortrayalCRS,{s};PointInstruction:{s};Rotation:PortrayalCRS,0", .{ angle, colours.flare() });
    }
    const description = Description{
        .category = category,
        .rhythm = rhythm,
        .colours = colours,
        .range = c.numberIf(a, "valueOfNominalRange"),
        .height = c.numberIf(a, "height"),
        .status = c.value(a, "status"),
        .manual = manual,
    };
    try description.label(out, place, if (air) 24 else 21, offset);
    if (notes.name) |name| try out.pointName(name, "27070");
    try out.information("27070", s, notes);
}

test "a compound light group retains units and escapes punctuation" {
    var out = Stream{};
    const d = Description{ .category = .{}, .colours = try Colour.parse("1,3,3"), .rhythm = .{ .characteristic = 25, .group = "(6)(1)", .period = 15 }, .height = 6.7, .range = 9, .status = "8" };
    try d.write(&out);
    try std.testing.expectEqualStrings("Q(6)+LFl WR 15s6.7m9M(priv)", out.slice());
}

const scaled = @import("decimal.zig").scaled;
const geographic = @import("decimal.zig").geographic;
const rayStyle = "Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHBLK;LineInstruction:_simple_";

fn opposite(a: f64) Error!f64 {
    if (a < 0 or a > 360) return error.Unsupported;
    return if (a < 180) a + 180 else a - 180;
}

fn drawRay(out: *Stream, angle: Str, range: ?f64, first: bool) Error!void {
    var b: [32]u8 = undefined;
    if (range) |r| {
        try out.print("AugmentedRay:GeographicCRS,{s},GeographicCRS,{s}", .{ angle, try geographic(&b, r * 1852) });
    } else {
        try out.print("AugmentedRay:GeographicCRS,{s},LocalCRS,25.0", .{angle});
    }
    try out.add(if (first) rayStyle else "LineInstruction:_simple_");
}

fn directional(out: *Stream, orientation: ?f64, moire: bool, range: f64, d: Description) Error!void {
    var b: [32]u8 = undefined;
    // The chart gives the bearing from seaward. The light points back.
    const angle: ?Str = if (orientation) |v| try geographic(&b, try opposite(v)) else null;
    if (angle) |to| {
        try drawRay(out, to, range, true);
        try out.add("ClearGeometry");
    }
    if (range >= 10 and !d.category.aero and d.rhythm.characteristic != 12) {
        try out.add("ArcByRadius:0,0,25,0,360;AugmentedPath:LocalCRS,LocalCRS,LocalCRS");
        try arcStyle(out, d.colours.line());
    } else if (angle) |to| {
        try out.print("Rotation:GeographicCRS,{s};PointInstruction:{s};Rotation:PortrayalCRS,0", .{ to, if (d.colours.main() == 5) "LITDEF11" else d.colours.flare() });
    } else {
        try out.add("PointInstruction:QUESMRK1");
    }
    try out.add("LocalOffset:10.53,-3.51;FontColor:CHBLK");
    if (orientation) |v| {
        const whole: u16 = @intFromFloat(v);
        const fraction = v - @as(f64, @floatFromInt(whole));
        const degrees = whole + @as(u16, @intFromBool(fraction > 0.5 or (fraction == 0.5 and whole & 1 != 0)));
        try out.print("TextAlignVertical:Top;ViewingGroup:23,27070;DrawingPriority:24;TextInstruction:{d:0>3} deg;ViewingGroup:27070;DrawingPriority:24", .{degrees});
    }
    try out.add("TextAlignVertical:Bottom");
    if (!moire) return;
    if (angle) |to| {
        try out.print("Rotation:GeographicCRS,{s};LocalOffset:0,0;PointInstruction:MOIRE01;Rotation:PortrayalCRS,0", .{to});
    } else {
        try out.add("LocalOffset:0,0;PointInstruction:MOIRE01");
    }
}

fn obscured(raw: ?Str) Error!bool {
    var it = std.mem.splitScalar(u8, raw orelse return false, ',');
    while (it.next()) |part| {
        const code = std.fmt.parseInt(u16, part, 10) catch continue;
        if (code == 3 or code == 7 or code == 8) return true;
    }
    return false;
}

fn arc(out: *Stream, start: f64, end: f64, ranges: [2]?f64, colour: Colour, hidden: bool, extended: bool) Error!void {
    const a = try opposite(start);
    var b = try opposite(end);
    if (b < a) b += 360;
    var xbuf: [32]u8 = undefined;
    var ybuf: [32]u8 = undefined;
    var dbuf: [32]u8 = undefined;
    const x = try geographic(&xbuf, a);
    const y = try geographic(&ybuf, b);
    try drawRay(out, x, ranges[0], true);
    try drawRay(out, y, ranges[1], false);
    try out.print("ArcByRadius:0,0,{d},{s},{s};AugmentedPath:LocalCRS,GeographicCRS,LocalCRS", .{ @as(u8, if (extended) 25 else 20), x, try geographic(&dbuf, b - a) });
    if (hidden) try out.add("LineInstruction:_simple_;ClearGeometry") else try arcStyle(out, colour.line());
}

/// A light can have more than one rhythm, and each rhythm can have many sectors. Each
/// rhythm has one label, which names the colours in the order of their ranges.
fn sector(out: *Stream, place: Placement, row: anytype, s: c.Settings) Error!void {
    const rhythms = try c.each(row.root.children, "sectorCharacteristics");
    var noted = false;
    for (rhythms, 0..) |*sc, n| {
        if (comptime !@hasField(@TypeOf(sc.*), "children")) return error.Unsupported;
        try c.checkNodeWith(row.code, sc, &.{ "lightCharacteristic", "signalGroup", "signalPeriod" }, &.{}, &.{"lightSector"});
        const sectors = try c.each(sc.children, "lightSector");
        if (sectors.len == 0) return error.Unsupported;
        const a = row.root.simple;
        var desc = Description{
            .category = try Category.parse(c.value(a, "categoryOfLight")),
            .colours = .{},
            .height = c.numberIf(a, "height"),
            .status = c.value(a, "status"),
            .rhythm = try Rhythm.read(sc.simple),
            .range = null,
        };
        var ranges = Ranges{};
        for (sectors) |*ls| {
            const one = try oneSector(out, row, s, ls, desc);
            ranges.add(one);
            for (ls.children) |child| noted = noted or (c.eq(child.code, "sectorInformation") and child.nodes.len != 0);
        }
        try out.add("ClearGeometry");
        try ranges.describe(&desc);
        var at = place;
        at.prior_labels += n;
        try desc.label(out, at, 24, false);
    }
    if (noted) try out.add("LocalOffset:0,0;ViewingGroup:27070,90020;DrawingPriority:24;PointInstruction:INFORM01");
}

/// The ranges and the colours of the sectors of one rhythm, the longest range first.
const Ranges = struct {
    const Entry = struct {
        /// The range that counts for the order: 9 miles when the chart gives none.
        miles: f64,
        given: ?f64,
        colour: ?Str,
    };
    entries: [64]Entry = undefined,
    len: usize = 0,

    /// The label names each range and colour once, so a second equal one says nothing.
    /// A light with more than 64 that differ keeps its sectors, and its label has the first 64.
    fn add(self: *Ranges, entry: Entry) void {
        for (self.entries[0..self.len]) |had| {
            if (had.miles == entry.miles and std.meta.eql(had.given, entry.given) and c.eq(had.colour orelse "", entry.colour orelse "")) return;
        }
        if (self.len == self.entries.len) return;
        var at = self.len;
        while (at > 0 and self.entries[at - 1].miles < entry.miles) : (at -= 1) self.entries[at] = self.entries[at - 1];
        self.entries[at] = entry;
        self.len += 1;
    }

    fn describe(self: *const Ranges, d: *Description) Error!void {
        const entries = self.entries[0..self.len];
        var text: [512]u8 = undefined;
        var n: usize = 0;
        var count: usize = 1;
        for (entries, 0..) |entry, i| {
            if (i > 0 and entry.miles != entries[i - 1].miles) count += 1;
            const colour = entry.colour orelse continue;
            if (n + colour.len + 1 > text.len) break;
            if (n > 0) {
                text[n] = ',';
                n += 1;
            }
            @memcpy(text[n..][0..colour.len], colour);
            n += colour.len;
        }
        d.colours = try Colour.parseOnce(text[0..n]);
        d.range = entries[0].given;
        if (entries[entries.len - 1].given) |low| d.least = .{ .range = low, .only_two = count == 2 };
    }
};

/// Draw the lines and the arc of one sector, or the symbol of one direction.
fn oneSector(out: *Stream, row: anytype, s: c.Settings, ls: anytype, light: Description) Error!Ranges.Entry {
    try c.checkNodeWith(row.code, ls, &.{ "colour", "valueOfNominalRange", "lightVisibility", "sectorArcExtension" }, &.{ "sectorLimit", "directionalCharacter" }, &.{"sectorInformation"});
    var desc = light;
    desc.colours = try Colour.parseOnce(c.value(ls.simple, "colour"));
    desc.range = c.numberIf(ls.simple, "valueOfNominalRange");
    const miles = Description.shown(desc.range) orelse 9;
    const range = if (miles < 0) 9 else miles;
    if (try c.single(ls.children, "sectorLimit")) |limits| {
        try c.checkNode(row.code, limits, &.{}, &.{ "sectorLimitOne", "sectorLimitTwo" });
        const first = try c.single(limits.children, "sectorLimitOne") orelse return error.Unsupported;
        const second = try c.single(limits.children, "sectorLimitTwo") orelse return error.Unsupported;
        try c.checkNode(row.code, first, &.{ "sectorBearing", "sectorLineLength" }, &.{});
        try c.checkNode(row.code, second, &.{ "sectorBearing", "sectorLineLength" }, &.{});
        const a1 = try scaled(c.value(first.simple, "sectorBearing") orelse return error.Unsupported);
        const a2 = try scaled(c.value(second.simple, "sectorBearing") orelse return error.Unsupported);
        // The chart can give each line its length. The second one is as long as
        // the first without its own.
        const one = if (s.full_light_lines) range else c.numberIf(first.simple, "sectorLineLength");
        const two = if (s.full_light_lines) range else c.numberIf(second.simple, "sectorLineLength") orelse one;
        try arc(out, a1, a2, .{ one, two }, desc.colours, try obscured(c.value(ls.simple, "lightVisibility")), try c.flag(ls.simple, "sectorArcExtension"));
    } else if (try c.single(ls.children, "directionalCharacter")) |dir| {
        try c.checkNode(row.code, dir, &.{"moireEffect"}, &.{"orientation"});
        const node = try c.single(dir.children, "orientation") orelse return error.Unsupported;
        try c.checkNode(row.code, node, &.{"orientationValue"}, &.{});
        const angle = if (c.value(node.simple, "orientationValue")) |raw| try scaled(raw) else null;
        try directional(out, angle, try c.flag(dir.simple, "moireEffect"), range, desc);
    } else {
        try out.add("PointInstruction:QUESMRK1");
    }
    return .{ .miles = miles, .given = desc.range, .colour = c.value(ls.simple, "colour") };
}

test "a light with very many sectors keeps its label" {
    var ranges = Ranges{};
    for (0..200) |_| ranges.add(.{ .miles = 9, .given = 9, .colour = "3" });
    ranges.add(.{ .miles = 12, .given = 12, .colour = "1" });
    try std.testing.expectEqual(2, ranges.len);
    try std.testing.expectEqual(12, ranges.entries[0].miles);
    for (0..200) |i| ranges.add(.{ .miles = 1, .given = @floatFromInt(i), .colour = "4" });
    try std.testing.expectEqual(64, ranges.len);
}

test "a sector crosses north and a narrow arc survives a decimal reciprocal" {
    var out = Stream{};
    const red = try Colour.parse("3");
    try arc(&out, 179.9, 180.1, .{ 6, 6 }, red, false, false);
    try std.testing.expect(std.mem.indexOf(u8, out.slice(), "359.9,GeographicCRS,11112.0") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.slice(), "360.1,GeographicCRS,11112.0") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.slice(), "ArcByRadius:0,0,20,359.9,0.20000000000005") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.slice(), "LITRD") != null);
    out.len = 0;
    try arc(&out, try scaled("180.931"), 359.5, .{ null, null }, red, true, false);
    try std.testing.expect(std.mem.indexOf(u8, out.slice(), "ArcByRadius:0,0,20,0.93099999999998,178.569") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.slice(), "LITRD") == null);
}

test "light labels consume one signal group per part, including omitted ones" {
    const Label = struct { category: ?Str = null, light: u16 = 2, groups: Str = "", expected: Str };
    for ([_]Label{
        .{ .light = 14, .groups = "(2)(3)", .expected = "Fl(2)+LFl(3)" },
        .{ .light = 25, .groups = "(6)(1)", .expected = "Q(6)+LFl" },
        .{ .light = 26, .groups = "()(3)", .expected = "VQ+LFl(3)" },
        .{ .groups = "(2+1)", .expected = "Fl(2+1)" },
        .{ .category = "1", .expected = "Dir Fl" },
        .{ .category = "5", .expected = "Aero Fl" },
        .{ .category = "7", .expected = "Fog Det Lt Fl" },
        .{ .category = "5,1", .expected = "Aero Dir Fl" },
        .{ .category = "1,4,7", .expected = "Dir Fog Det Lt Fl" },
        .{ .light = 13, .groups = "(1)(3)", .expected = "FFl" },
        .{ .groups = "2", .expected = "Fl2" },
        .{ .light = 25, .groups = "(6", .expected = "Q(6+LFl" },
        .{ .light = 25, .groups = "6)(1)", .expected = "Q6)+LFl" },
        .{ .groups = "2;3", .expected = "Fl2&s3" },
        .{ .groups = "\n(2)", .expected = "Fl" },
        .{ .category = "?,1", .expected = "Dir Fl" },
        .{ .light = 29, .groups = "(2)(3)(4)", .expected = "AlF Fl(2)" },
    }) |entry| {
        var out = Stream{};
        const d = Description{ .category = try Category.parse(entry.category), .colours = .{}, .rhythm = .{ .characteristic = entry.light, .group = entry.groups }, .height = null, .range = null, .status = null };
        try d.write(&out);
        try std.testing.expectEqualStrings(entry.expected, out.slice());
    }
}

test "a directional light with no bearing has no ray, and a moire light keeps its symbol" {
    const t = std.testing;
    const Case = struct { bearing: ?f64, moire: bool, range: f64, has: []const Str, not: []const Str };
    for ([_]Case{
        .{ .bearing = 45, .moire = true, .range = 1, .has = &.{ "AugmentedRay:GeographicCRS,225.0,", "PointInstruction:LIGHTS13", "TextInstruction:045 deg", "TextAlignVertical:Bottom;Rotation:GeographicCRS,225.0;LocalOffset:0,0;PointInstruction:MOIRE01;Rotation:PortrayalCRS,0" }, .not = &.{"QUESMRK1"} },
        .{ .bearing = null, .moire = true, .range = 1, .has = &.{"PointInstruction:QUESMRK1;LocalOffset:10.53,-3.51;FontColor:CHBLK;TextAlignVertical:Bottom;LocalOffset:0,0;PointInstruction:MOIRE01"}, .not = &.{ "Augmented", " deg", "Rotation:" } },
        .{ .bearing = null, .moire = false, .range = 10, .has = &.{ "ArcByRadius:0,0,25,0,360", "LITYW", "FontColor:CHBLK;TextAlignVertical:Bottom" }, .not = &.{ "QUESMRK1", "MOIRE01", "AugmentedRay" } },
    }) |case| {
        var out = Stream{};
        const d = Description{ .category = .{}, .colours = try Colour.parse("6"), .rhythm = .{ .characteristic = 1 }, .height = null, .range = case.range, .status = null };
        try directional(&out, case.bearing, case.moire, case.range, d);
        for (case.has) |part| try t.expect(std.mem.indexOf(u8, out.slice(), part) != null);
        for (case.not) |part| try t.expect(std.mem.indexOf(u8, out.slice(), part) == null);
    }
}

test "only the label of a light with sectors names each colour once" {
    const cases = [_][3]Str{ .{ "1,3", "WR", "WR" }, .{ "1,3,1", "WR", "WRW" }, .{ "3,1,3", "RW", "RWR" }, .{ "3,3,1", "RW", "RW" }, .{ "6,1,11", "YWY", "YWY" } };
    for (cases) |case| {
        const once = try Colour.parseOnce(case[0]);
        const all = try Colour.parse(case[0]);
        try std.testing.expectEqualStrings(case[1], once.text[0..once.len]);
        try std.testing.expectEqualStrings(case[2], all.text[0..all.len]);
        try std.testing.expectEqualStrings(once.line(), all.line());
    }
}

test "blue with amber makes an amber ring but no amber arc" {
    const both = try Colour.parse("5,6");
    try std.testing.expectEqualStrings("LITYW", both.ring());
    try std.testing.expectEqualStrings("CHMGD", both.line());
    try std.testing.expectEqualStrings("CHMGD", (try Colour.parse("5")).ring());
    try std.testing.expectEqualStrings("CHMGD", (try Colour.parse("5,1")).ring());
    try std.testing.expectEqualStrings("LITRD", (try Colour.parse("1,3")).ring());
}
