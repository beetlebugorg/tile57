//! The native rules against the reference rules, for features that no chart
//! needs to hold: every class with a rule, each primitive, and random values
//! of the attributes that the rule reads. One feature in six has an attribute
//! that the rule does not read. The seed is fixed, so a failure repeats.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const s57 = @import("s57");
const s101 = @import("s101");
const portray = @import("portray");

const Str = []const u8;
const Node = s101.adapter.CNode;
const Pair = std.meta.Child(@FieldType(Node, "simple"));
const Child = std.meta.Child(@FieldType(Node, "children"));

const rounds = 40;
/// A rule with no native form. The renderer draws these in another way.
const elsewhere = [_]Str{ "Sounding", "DepthNoBottomFound", "LightFlareAndDescription" };

const lists = [_]Str{ "colour", "restriction", "status", "product", "function", "categoryOfHarbourFacility", "categoryOfAirportAirfield", "categoryOfRadioStation", "categoryOfCargo", "categoryOfRestrictedArea", "categoryOfAnchorage", "categoryOfLight", "categoryOfSpecialPurposeMark", "categoryOfRadarStation", "categoryOfMooringArea", "techniqueOfVerticalMeasurement", "qualityOfVerticalMeasurement" };
const flags = [_]Str{ "inTheWater", "openingBridge", "basedOnFixedMarks", "radarConspicuous", "majorLight", "distanceMarkVisible" };
const others = [_]Str{ "status", "height", "colourPattern", "natureOfConstruction", "condition", "text", "verticalLength", "radarConspicuous", "colour", "waterLevelEffect", "restriction", "visualProminence", "reportedDate", "qualityOfHorizontalMeasurement", "product", "orientationValue", "pictorialRepresentation" };

fn in(list: []const Str, name: Str) bool {
    for (list) |v| if (std.mem.eql(u8, v, name)) return true;
    return false;
}

const Maker = struct {
    a: std.mem.Allocator,
    r: std.Random,
    class: Str,

    fn pick(m: Maker, from: []const Str) Str {
        return from[m.r.uintLessThan(usize, from.len)];
    }

    fn value(m: Maker, name: Str) !Str {
        if (in(&flags, name)) return m.pick(&.{ "0", "1", "2", "false", "true" });
        if (s101.catalogue.permittedValues(m.class, name)) |all| if (all.len != 0) {
            const n: usize = if (in(&lists, name)) 1 + m.r.uintLessThan(usize, 3) else 1;
            var text: Str = "";
            for (0..n) |i| text = try std.fmt.allocPrint(m.a, "{s}{s}{d}", .{ text, if (i == 0) "" else ",", all[m.r.uintLessThan(usize, all.len)] });
            return text;
        };
        // Traffic in both directions can state each of them.
        if (std.mem.eql(u8, m.class, "RadioCallingInPoint") and std.mem.eql(u8, name, "orientationValue") and m.r.boolean()) return m.pick(&.{ "45,225", "90.5,271.5" });
        if (std.mem.startsWith(u8, name, "orientation") or std.mem.startsWith(u8, name, "flareB")) return m.pick(&.{ "0", "45", "90.5", "123.45", "271.5", "359.6", "7" });
        if (std.mem.eql(u8, name, "communicationChannel")) return m.pick(&.{ "12", "VHF0016", "a;b" });
        if (std.mem.eql(u8, name, "dredgedDate")) return m.pick(&.{ "20200131", "2019" });
        if (std.mem.eql(u8, name, "signalGroup")) return m.pick(&.{ "(1)", "(3)", "(2+1)", "()(1)" });
        if (std.mem.eql(u8, name, "reportedDate")) return "20210304";
        if (std.mem.eql(u8, name, "text") or std.mem.eql(u8, name, "pictorialRepresentation")) return "ABC123.TIF";
        if (std.mem.startsWith(u8, name, "categoryOf") or std.mem.startsWith(u8, name, "quality") or in(&.{ "status", "colour", "condition", "product", "restriction", "natureOfConstruction", "colourPattern", "waterLevelEffect", "visualProminence" }, name)) return m.pick(&.{ "1", "2", "3", "4", "5", "6", "7" });
        return m.pick(&.{ "0", "1", "1.5", "2.25", "4", "5", "9.9", "10", "12.34", "35", "-2" });
    }

    fn node(m: Maker, simple: []const [2]Str, children: []const Child) !Node {
        const s = try m.a.alloc(Pair, simple.len);
        for (s, simple) |*to, from| to.* = .{ .name = from[0], .value = from[1] };
        return .{ .simple = s, .children = try m.a.dupe(Child, children) };
    }

    fn child(m: Maker, name: Str, simple: []const [2]Str) !Child {
        const nodes = try m.a.alloc(Node, 1);
        nodes[0] = try m.node(simple, &.{});
        return .{ .code = name, .nodes = nodes };
    }

    fn settings(m: Maker, values: []const f64) f64 {
        return values[m.r.uintLessThan(usize, values.len)];
    }

    fn complex(m: Maker, name: Str) !?Child {
        const starts = std.mem.startsWith;
        if (starts(u8, name, "verticalClearance")) return try m.child(name, &.{.{ "verticalClearanceValue", m.pick(&.{ "0", "3", "12.5", "20.25", "105" }) }});
        if (starts(u8, name, "horizontalClearance")) return try m.child(name, &.{.{ "horizontalClearanceValue", m.pick(&.{ "8", "88.3" }) }});
        if (starts(u8, name, "speed")) return try m.child(name, &.{.{ "speedMaximum", m.pick(&.{ "2", "3.5", "10.25" }) }});
        if (std.mem.eql(u8, name, "orientation")) return try m.child(name, &.{.{ "orientationValue", try m.value("orientationValue") }});
        if (std.mem.eql(u8, name, "topmark")) return try m.child(name, &.{ .{ "topmarkDaymarkShape", try std.fmt.allocPrint(m.a, "{d}", .{1 + m.r.uintLessThan(usize, 34)}) }, .{ "colour", m.pick(&.{ "3", "4", "2" }) } });
        if (std.mem.eql(u8, name, "surfaceCharacteristics")) return try m.child(name, &.{.{ "natureOfSurface", m.pick(&.{ "1", "4", "9", "17" }) }});
        if (std.mem.eql(u8, name, "valueOfLocalMagneticAnomaly")) {
            const nodes = try m.a.alloc(Node, m.r.intRangeAtMost(usize, 1, 3));
            const directed = m.r.boolean();
            for (nodes) |*one| one.* = try m.node(if (directed) &.{ .{ "magneticAnomalyValue", m.pick(&.{ "5", "-2.5", "5", "" }) }, .{ "referenceDirection", m.pick(&.{ "5", "13", "9" }) } } else if (m.r.uintLessThan(u8, 5) == 0) &.{} else &.{.{ "magneticAnomalyValue", m.pick(&.{ "5", "12.4", "" }) }}, &.{});
            return .{ .code = name, .nodes = nodes };
        }
        if (std.mem.eql(u8, name, "measuredDistanceValue")) return try m.child(name, &.{ .{ "distanceUnitOfMeasurement", m.pick(&.{ "1", "2", "3", "4", "5", "9" }) }, .{ "waterwayDistance", m.pick(&.{ "3", "12.5", "0", "104.25", "7.0" }) } });
        if (std.mem.eql(u8, name, "zoneOfConfidence")) {
            const nodes = try m.a.alloc(Node, m.r.intRangeAtMost(usize, 1, 3));
            for (nodes) |*one| {
                const dates = try m.a.alloc(Child, if (m.r.uintLessThan(u8, 4) == 0) 1 else 0);
                for (dates) |*date| date.* = try m.child("fixedDateRange", if (m.r.boolean()) &.{.{ "dateStart", "20200101" }} else &.{ .{ "dateStart", "20200101" }, .{ "dateEnd", "20300101" } });
                one.* = try m.node(if (m.r.uintLessThan(u8, 3) == 0) &.{} else &.{.{ "categoryOfZoneOfConfidenceInData", m.pick(&.{ "1", "2", "3", "4", "5", "6", "7" }) }}, dates);
            }
            return .{ .code = name, .nodes = nodes };
        }
        if (std.mem.eql(u8, name, "rhythmOfLight")) return try m.child(name, &.{ .{ "lightCharacteristic", try std.fmt.allocPrint(m.a, "{d}", .{1 + m.r.uintLessThan(usize, 29)}) }, .{ "signalGroup", m.pick(&.{ "(1)", "(2)", "(6)(1)", "()(1)", "(2+1)", "(U)", "()" }) }, .{ "signalPeriod", m.pick(&.{ "10", "0.5", "1", "12.25", "7.0", "05" }) } });
        return null;
    }

    /// Up to three names. Some have no usage, or one that is not for a chart.
    fn names(m: Maker) !Child {
        const nodes = try m.a.alloc(Node, m.r.intRangeAtMost(usize, 1, 3));
        for (nodes) |*one| {
            var simple = std.ArrayList([2]Str).empty;
            if (m.r.uintLessThan(u8, 8) != 0) try simple.append(m.a, .{ "language", m.pick(&.{ "eng", "eng", "fra", "und" }) });
            if (m.r.uintLessThan(u8, 12) != 0) try simple.append(m.a, .{ "name", m.pick(&.{ "Alpha", "Bravo; 2", "C\nD", "\u{C9}lan" }) });
            if (m.r.uintLessThan(u8, 8) != 0) try simple.append(m.a, .{ "nameUsage", m.pick(&.{ "1", "1", "2", "3" }) });
            one.* = try m.node(simple.items, &.{});
        }
        return .{ .code = "featureName", .nodes = nodes };
    }

    /// The sectors of a light: one or two rhythms with one to four sectors each.
    fn sectors(m: Maker) !Child {
        const rhythms = try m.a.alloc(Node, 1 + m.r.uintLessThan(usize, 2));
        for (rhythms) |*rhythm| {
            const nodes = try m.a.alloc(Node, 1 + m.r.uintLessThan(usize, 4));
            // The sort of the reference rule has no fixed order for equal ranges, so
            // three or more sectors have a range each.
            const ranges = [_]Str{ "10", "3", "17.5", "9.5" };
            const first = m.r.uintLessThan(usize, ranges.len);
            for (nodes, 0..) |*to, i| to.* = try m.sector(if (nodes.len > 2) ranges[(first + i) % ranges.len] else if (m.r.boolean()) m.pick(&.{ "3", "9", "10", "17.5" }) else null);
            rhythm.* = try m.node(&.{ .{ "lightCharacteristic", m.pick(&.{ "1", "2", "4", "8", "25" }) }, .{ "signalGroup", m.pick(&.{ "(2)", "(1)", "(6)(1)" }) }, .{ "signalPeriod", m.pick(&.{ "10", "7.5" }) } }, &.{.{ .code = "lightSector", .nodes = nodes }});
        }
        return .{ .code = "sectorCharacteristics", .nodes = rhythms };
    }

    /// One sector or one direction of a light.
    fn sector(m: Maker, range: ?Str) !Node {
        const bearings = [_]Str{ "0", "45", "90.5", "180.931", "271.5", "359.6" };
        var kind = std.ArrayList(Child).empty;
        switch (m.r.uintLessThan(u8, 5)) {
            0, 1, 2 => {
                var limits: [2]Child = undefined;
                for (&limits, [_]Str{ "sectorLimitOne", "sectorLimitTwo" }) |*to, name| to.* = try m.child(name, &.{.{ "sectorBearing", m.pick(&bearings) }});
                const nodes = try m.a.alloc(Node, 1);
                nodes[0] = try m.node(&.{}, &limits);
                try kind.append(m.a, .{ .code = "sectorLimit", .nodes = nodes });
            },
            3 => {
                const angle = [_]Child{try m.child("orientation", &.{.{ "orientationValue", m.pick(&bearings) }})};
                const nodes = try m.a.alloc(Node, 1);
                nodes[0] = try m.node(if (m.r.boolean()) &.{.{ "moireEffect", "1" }} else &.{}, &angle);
                try kind.append(m.a, .{ .code = "directionalCharacter", .nodes = nodes });
            },
            else => {},
        }
        var simple = std.ArrayList([2]Str).empty;
        try simple.append(m.a, .{ "colour", m.pick(&.{ "1", "3", "4", "6", "5", "1,3", "1,4", "1,3,1", "3,1,3", "6,1,11" }) });
        if (range) |v| try simple.append(m.a, .{ "valueOfNominalRange", v });
        if (m.r.uintLessThan(u8, 3) == 0) try simple.append(m.a, .{ "lightVisibility", m.pick(&.{ "1", "3", "7", "8" }) });
        if (m.r.uintLessThan(u8, 3) == 0) try simple.append(m.a, .{ "sectorArcExtension", "1" });
        return m.node(simple.items, kind.items);
    }

    fn bound(m: Maker, name: Str) bool {
        // An S-57 chart has the quality of a position on the feature.
        if (std.mem.eql(u8, name, "qualityOfHorizontalMeasurement")) return true;
        for (s101.catalogue.bindings(m.class)) |b| if (std.mem.eql(u8, b.ref, name)) return true;
        return false;
    }

    fn has(simple: []const Pair, name: Str) bool {
        return for (simple) |have| {
            if (std.mem.eql(u8, have.name, name)) break true;
        } else false;
    }

    fn root(m: Maker, plain: bool) !Node {
        var simple = std.ArrayList(Pair).empty;
        var children = std.ArrayList(Child).empty;
        if (!plain) {
            var it = std.mem.tokenizeScalar(u8, portray.rule_reads.of(m.class) orelse "", ' ');
            const share = 1 + m.r.uintLessThan(u8, 4);
            while (it.next()) |name| if (m.r.uintLessThan(u8, 4) < share) {
                if (std.mem.eql(u8, name, "sectorCharacteristics")) {
                    try children.append(m.a, try m.sectors());
                } else if (try m.complex(name)) |c| {
                    try children.append(m.a, c);
                    // The adapter can leave the value of S-57 beside it.
                    if (std.mem.startsWith(u8, name, "verticalClearance") or in(&.{ "orientation", "surfaceCharacteristics" }, name)) for (c.nodes[0].simple) |one| {
                        const old = if (std.mem.eql(u8, one.name, "verticalClearanceValue")) name else one.name;
                        if (m.r.boolean() and !has(simple.items, old)) try simple.append(m.a, .{ .name = old, .value = one.value });
                    };
                } else if (!has(simple.items, name)) {
                    try simple.append(m.a, .{ .name = name, .value = try m.value(name) });
                }
            };
            if (m.r.uintLessThan(u8, 6) == 0) {
                const name = m.pick(&others);
                for (simple.items) |have| {
                    if (std.mem.eql(u8, have.name, name)) break;
                } else try simple.append(m.a, .{ .name = name, .value = try m.value(name) });
            }
        }
        if (m.r.uintLessThan(u8, 3) == 0) try simple.append(m.a, .{ .name = "scaleMinimum", .value = "45000" });
        if (m.r.boolean()) try children.append(m.a, try m.names());
        if (m.r.uintLessThan(u8, 5) == 0) try children.append(m.a, try m.child("information", &.{ .{ m.pick(&.{ "text", "fileReference" }), "A note" }, .{ "language", "eng" } }));
        switch (m.r.uintLessThan(u8, 14)) {
            3, 4 => {
                try children.append(m.a, try m.child("fixedDateRange", if (m.r.boolean()) &.{.{ "dateStart", "20200101" }} else &.{ .{ "dateStart", "20200101" }, .{ "dateEnd", "20300101" } }));
                try children.append(m.a, try m.child("periodicDateRange", if (m.r.uintLessThan(u8, 4) == 0) &.{.{ "dateStart", "----0401" }} else &.{ .{ "dateStart", "----0401" }, .{ "dateEnd", "----1031" } }));
            },
            0 => try children.append(m.a, try m.child("fixedDateRange", &.{ .{ "dateStart", "20200101" }, .{ "dateEnd", "20300101" } })),
            1 => try children.append(m.a, try m.child("periodicDateRange", &.{ .{ "dateStart", "----0401" }, .{ "dateEnd", "----1031" } })),
            2 => try children.append(m.a, try m.child("fixedDateRange", &.{.{ "dateEnd", "20300101" }})),
            else => {},
        }
        // The preparation of a chart gives each tidal stream a speed, an empty one if the
        // chart has none.
        if (std.mem.eql(u8, m.class, "TidalStreamFloodEbb")) {
            for (children.items) |ch| {
                if (std.mem.eql(u8, ch.code, "speed")) break;
            } else try children.append(m.a, try m.child("speed", &.{}));
        }
        // The catalogue says which attributes a class has. The preparation of a
        // chart drops the others.
        var n: usize = 0;
        for (simple.items) |p| if (m.bound(p.name)) {
            simple.items[n] = p;
            n += 1;
        };
        simple.items.len = n;
        n = 0;
        for (children.items) |ch| if (m.bound(ch.code)) {
            children.items[n] = ch;
            n += 1;
        };
        children.items.len = n;
        return .{ .simple = simple.items, .children = children.items };
    }
};

fn print(node: Node, deep: usize) void {
    for (node.simple) |p| std.debug.print("{s}={s} ", .{ p.name, p.value });
    for (node.children) |ch| for (ch.nodes) |n| {
        std.debug.print("{s}{{", .{ch.code});
        print(n, deep + 1);
        std.debug.print("}} ", .{});
    };
}

/// The reference draws equal features once and gives each one the same stream,
/// so an edge in it can be the edge of the first of them. The number of the
/// edge does not count here.
fn sameButPlace(got: Str, want: Str) bool {
    const key = "SpatialReference:";
    var a = got;
    var b = want;
    while (std.mem.indexOf(u8, a, key)) |i| {
        if (i > b.len or !std.mem.eql(u8, a[0..i], b[0..i])) return false;
        a = a[i..];
        b = b[i..];
        if (!std.mem.startsWith(u8, b, key)) return false;
        a = a[std.mem.indexOfScalar(u8, a, '#') orelse return false ..];
        b = b[std.mem.indexOfScalar(u8, b, '#') orelse return false ..];
    }
    return std.mem.eql(u8, a, b);
}

/// Values that a chart can have for a simple attribute: each permitted one, and for a
/// list all of them together.
fn samples(a: std.mem.Allocator, class: Str, b: s101.catalogue.Binding) ![]const Str {
    const name = b.ref;
    const kind = s101.catalogue.valueType(name) orelse "text";
    var out = std.ArrayList(Str).empty;
    if (std.mem.eql(u8, kind, "enumeration")) {
        const all = s101.catalogue.permittedValues(class, name) orelse &[_]i64{1};
        for (all) |v| try out.append(a, try std.fmt.allocPrint(a, "{d}", .{v}));
        if (b.upper != 1 and all.len > 1) try out.append(a, try std.mem.join(a, ",", out.items));
        return out.items;
    }
    if (std.mem.eql(u8, name, "signalGroup")) return a.dupe(Str, &.{ "(2)", "(2)(1)", "()(1)" });
    if (std.mem.eql(u8, kind, "boolean")) return a.dupe(Str, &.{ "true", "false" });
    if (std.mem.eql(u8, kind, "integer")) return a.dupe(Str, &.{ "0", "3" });
    if (std.mem.eql(u8, kind, "real")) return a.dupe(Str, &.{ "0", "3.5" });
    if (std.mem.indexOf(u8, kind, "ate") != null) return a.dupe(Str, &.{ "20200131", "2019----" });
    return a.dupe(Str, &.{"Alpha"});
}

/// A row for each value that one attribute of a class can have, also inside of a complex
/// attribute. `around` has the complex attributes that hold it, the outer one first.
/// Beside it are only the attributes that each of its holders must have.
fn eachAttribute(a: std.mem.Allocator, class: Str, around: []const Str, rows: *std.ArrayList(portray.Adapted)) !void {
    const holder = if (around.len == 0) class else around[around.len - 1];
    for (s101.catalogue.bindings(holder)) |b| {
        if (s101.catalogue.isComplex(b.ref)) {
            if (in(around, b.ref)) continue;
            const deeper = try std.mem.concat(a, Str, &.{ around, &.{b.ref} });
            try eachAttribute(a, class, deeper, rows);
            continue;
        }
        for (try samples(a, class, b)) |value| {
            const own = [_]Pair{.{ .name = b.ref, .value = value }};
            var node = try complete(a, class, holder, &own, &.{});
            var i = around.len;
            while (i > 0) {
                i -= 1;
                const child = [_]Child{.{ .code = around[i], .nodes = try a.dupe(Node, &.{node}) }};
                node = try complete(a, class, if (i == 0) class else around[i - 1], &.{}, &child);
            }
            for ([_]Str{ "Point", "Curve", "Surface" }) |primitive| {
                if (!portray.rule_reads.accepts(class, primitive)) continue;
                try rows.append(a, .{ .feature_index = rows.items.len, .code = class, .primitive = primitive, .root = node });
            }
        }
    }
}

/// A node with what it must have besides the given attributes.
fn complete(a: std.mem.Allocator, class: Str, holder: Str, simple: []const Pair, children: []const Child) error{OutOfMemory}!Node {
    var pairs = std.ArrayList(Pair).empty;
    var nodes = std.ArrayList(Child).empty;
    try pairs.appendSlice(a, simple);
    try nodes.appendSlice(a, children);
    for (s101.catalogue.bindings(holder)) |b| {
        if (b.lower == 0) continue;
        for (simple) |p| {
            if (std.mem.eql(u8, p.name, b.ref)) break;
        } else for (children) |ch| {
            if (std.mem.eql(u8, ch.code, b.ref)) break;
        } else if (s101.catalogue.isComplex(b.ref)) {
            const node = try complete(a, class, b.ref, &.{}, &.{});
            try nodes.append(a, .{ .code = b.ref, .nodes = try a.dupe(Node, &.{node}) });
        } else {
            const all = try samples(a, class, b);
            if (all.len != 0) try pairs.append(a, .{ .name = b.ref, .value = all[0] });
        }
    }
    return .{ .simple = pairs.items, .children = nodes.items };
}

/// A TextPlacement is only a place for the text of another object, and has no drawing.
fn drawnElsewhere(class: Str) bool {
    return in(&elsewhere, class) or std.mem.eql(u8, class, "TextPlacement");
}

test "every native rule reads each attribute that its class can have" {
    s101.catalogue.warmUp() catch return error.OutOfMemory;
    var classes: usize = 0;
    var missed: usize = 0;
    for (s101.catalogue.featureCodes()) |class| {
        if (drawnElsewhere(class)) continue;
        classes += 1;
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var rows = std.ArrayList(portray.Adapted).empty;
        try eachAttribute(a, class, &.{}, &rows);
        for (rows.items) |row| if (!try portray.readable(a, row, .{})) {
            missed += 1;
            std.debug.print("UNREAD {s} {s} ", .{ class, row.primitive });
            print(row.root, 0);
            std.debug.print("\n", .{});
        };
    }
    try std.testing.expect(classes > 150);
    try std.testing.expectEqual(0, missed);
}

test "each attribute that a class can have draws the same with the native rules" {
    if (portray.engine != .lua) return error.SkipZigTest;
    portray.setQuiet(true);
    const gpa = std.testing.allocator;
    s101.catalogue.warmUp() catch return error.OutOfMemory;
    var different: usize = 0;
    for (s101.catalogue.featureCodes()) |class| {
        if (drawnElsewhere(class)) continue;
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var rows = std.ArrayList(portray.Adapted).empty;
        try eachAttribute(a, class, &.{}, &rows);
        if (rows.items.len == 0) continue;
        var b = try s57.write.Builder.init(gpa, .{ .dsnm = "TEST01.000", .isdt = "20261221", .params = .{ .cscl = 12000 } });
        defer b.deinit();
        const code = try b.objectCode("LNDMRK");
        for (rows.items, 0..) |*row, i| {
            const at = .{ @as(f64, @floatFromInt(i)) * 0.01, 10.0 };
            _ = try b.point(code, .{ .lon = at[0], .lat = at[1] }, &.{});
            const points = try a.alloc([3]f64, 1);
            points[0] = .{ at[0], at[1], 0 };
            row.points = points;
        }
        const cell = try s57.parseCell(a, try b.write(a, null));
        for (0..4) |mode| {
            const out = try portray.bothEngines(a, &cell, rows.items, .{
                .radar_overlay = mode & 1 != 0,
                .simplified_symbols = mode & 1 != 0,
                .plain_boundaries = mode & 2 != 0,
                .full_light_lines = mode & 2 != 0,
                .shared_edges = false,
            });
            for (rows.items, out.native, out.reference) |row, got, want| {
                if (sameButPlace(got, want orelse "")) continue;
                different += 1;
                std.debug.print("ONE {s} {s} mode {d}: ", .{ class, row.primitive, mode });
                print(row.root, 0);
                std.debug.print("\n   want {s}\n   have {s}\n", .{ want orelse "", got });
            }
        }
    }
    try std.testing.expectEqual(0, different);
}

test "made-up features of every class draw the same with the native rules" {
    if (portray.engine != .lua) return error.SkipZigTest;
    const seed = 1;
    portray.setQuiet(true);
    const gpa = std.testing.allocator;
    s101.catalogue.warmUp() catch return error.OutOfMemory;
    var declined: usize = 0;
    var different: usize = 0;
    var same: usize = 0;
    for (portray.rule_reads.table.keys()) |class| {
        if (in(&elsewhere, class)) continue;
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var prng = std.Random.DefaultPrng.init(std.hash.Wyhash.hash(seed, class));
        const m = Maker{ .a = a, .r = prng.random(), .class = class };
        var b = try s57.write.Builder.init(gpa, .{ .dsnm = "TEST01.000", .isdt = "20261221", .params = .{ .cscl = 12000 } });
        defer b.deinit();
        const code = try b.objectCode("LNDMRK");
        // Two edges, and only the first one has a doubtful position.
        const ends = [_]u32{ try b.node(s57.RCNM_VC, .{ .lon = 10, .lat = 50 }), try b.node(s57.RCNM_VC, .{ .lon = 10.1, .lat = 50 }) };
        var refs: [2]s57.SpatialRef = undefined;
        for (&refs, [_]u8{ 4, 1 }, 0..) |*ref, quality, k| {
            const id = try b.edge(ends[0], ends[1], &.{.{ .lon = 10.05, .lat = 50.1 - 0.2 * @as(f64, @floatFromInt(k)) }});
            b.vectors.items[b.vectors.items.len - 1].quapos = quality;
            ref.* = .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = id }, .ornt = if (k == 0) 1 else 2, .usag = 1, .mask = 255 };
        }
        const primitives = [_]Str{ "Point", "Curve", "Surface" };
        const rows = try a.alloc(portray.Adapted, primitives.len * rounds);
        for (rows, 0..) |*row, i| {
            // Three lights share a place, so their texts move below each other.
            const light = std.mem.startsWith(u8, class, "Light") and i < rounds;
            const at = .{ @as(f64, @floatFromInt(if (light) i / 3 else i)) * 0.01, 10.0 };
            const prim = i / rounds + 1;
            _ = if (prim != 1 and m.r.uintLessThan(u8, 4) == 0) try b.feature(code, @intCast(prim), &refs, &.{}) else try b.point(code, .{ .lon = at[0], .lat = at[1] }, &.{});
            const points = try a.alloc([3]f64, 1);
            points[0] = .{ at[0], at[1], 0 };
            row.* = .{ .feature_index = i, .code = class, .primitive = primitives[i / rounds], .root = try m.root(i % rounds == 0), .points = points };
        }
        const cell = try s57.parseCell(a, try b.write(a, null));
        var shown: usize = 0;
        var bad = [2]usize{ 0, 0 };
        for (0..8) |mode| {
            const flip = m.r.int(u8); // The settings that few rules read.
            const ctx = portray.Context{
                .radar_overlay = mode & 1 != 0,
                .simplified_symbols = mode & 2 != 0,
                .plain_boundaries = mode & 4 != 0,
                .shared_edges = false,
                .preferred_language = if (mode < 4) "eng" else "nld, fra,und",
                .four_shades = flip & 1 != 0,
                .full_light_lines = flip & 2 != 0,
                .ignore_scale_minimum = flip & 4 != 0,
                .shallow_water_dangers = flip & 8 != 0,
                .safety_contour = m.settings(&.{ 10, 5.4, 30, 12.345678, 0 }),
                .safety_depth = m.settings(&.{ 10, 3.5, 30, 12.345678, 0 }),
                .shallow_contour = m.settings(&.{ 2, 0, 5.000001 }),
                .deep_contour = m.settings(&.{ 30, 12, 50.5 }),
                .safety_height = m.settings(&.{ 0, 12.5, 20.25, 40 }),
            };
            const out = try portray.bothEngines(a, &cell, rows, ctx);
            for (rows, out.native, out.reference) |row, got, want_| {
                const want = want_ orelse "";
                if (sameButPlace(got, want)) {
                    same += 1;
                    continue;
                }
                bad[@intFromBool(got.len != 0)] += 1;
                if (shown == 3) continue;
                shown += 1;
                std.debug.print("{s} {s} {s} mode {d}: ", .{ if (got.len == 0) "DECL" else "DIFF", class, row.primitive, mode });
                print(row.root, 0);
                std.debug.print("\n   want {s}\n   have {s}\n", .{ want, got });
            }
        }
        if (bad[0] + bad[1] != 0) std.debug.print("SUM {s} declined {d} different {d}\n", .{ class, bad[0], bad[1] });
        declined += bad[0];
        different += bad[1];
    }
    if (declined + different != 0) std.debug.print("TOTAL same {d} declined {d} different {d}\n", .{ same, declined, different });
    try std.testing.expectEqual(0, declined + different);
}

test "a chart with its shared edges draws the same with the native rules" {
    if (portray.engine != .lua) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    portray.setQuiet(true);
    var cell = try s57.parseCell(gpa, @embedFile("sample_chart"));
    defer cell.deinit();
    for ([_]f64{ 0, 1.8, 5.4, 9.1, 10, 40 }) |safety| for ([_]bool{ false, true }) |radar| {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const rows = try s101.adapter.adaptCell(a, &cell);
        const out = try portray.bothEngines(a, &cell, rows, .{ .safety_contour = safety, .radar_overlay = radar });
        var edges: usize = 0;
        for (out.native, rows) |got, row| {
            const want = out.reference[row.feature_index] orelse "";
            if (!sameButPlace(got, want)) {
                std.debug.print("{s} {s} safety {d}\n   want {s}\n   have {s}\n", .{ row.code, row.primitive, safety, want, got });
                return error.Different;
            }
            edges += std.mem.count(u8, got, "ViewingGroup:13010;");
        }
        if (safety == 9.1) try std.testing.expect(edges > 0);
    };
}
