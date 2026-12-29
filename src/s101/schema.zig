//! The attributes of an S-57 object class, with types, units, and values:
//! the data of a form that edits a feature.
//!
//! The source of the class lists is the vendored S-101 feature catalogue
//! (catalogue.zig), read through its S-57 aliases: LIGHTS is the alias of
//! LightAllAround, and COLOUR is the alias of its attribute `colour`. The
//! names and the enumerated values come from the S-57 attribute catalogue
//! (s57 catalog.zig), and the units from the S-101 feature catalogue.
//!
//! The source is not the S-57 object catalogue, so the list of a class has
//! two differences from S-57 Appendix A:
//!
//!   - An S-57 attribute that S-101 does not bind is not in the list: SORIND
//!     of each class, MLTYLT of LIGHTS, VERDAT of a beacon.
//!   - An attribute that S-101 adds to the class is in the list: SIGGEN of
//!     LIGHTS.
//!
//! A caller lets a person add any other attribute, with `attributeInfo` for
//! its description.
//!
//! The first call loads the catalogue. It is not thread-safe until
//! `catalogue.warmUp` ran.

const std = @import("std");
const s57 = @import("s57");
const catalogue = @import("catalogue.zig");
const adapter = @import("adapter.zig");
const Allocator = std.mem.Allocator;

pub const Type = enum {
    /// One code of `values`.
    @"enum",
    /// Codes of `values`, with commas between them.
    list,
    integer,
    float,
    string,
    /// The source has no type for the attribute.
    unknown,
};

pub const Source = enum {
    /// The S-101 feature catalogue binds the attribute.
    catalogue,
    /// The catalogue has no alias for it. The S-57 to S-101 adapter reads it.
    adapter,
    /// S-65 Annex B does not convert the attribute for this class. A value
    /// does not change the portrayal.
    dropped,
    /// The source does not describe the attribute.
    none,
};

pub const Value = struct { code: u16, name: []const u8 };

pub const AttrInfo = struct {
    /// The S-57 acronym, for example "COLOUR".
    acronym: []const u8,
    /// The S-57 name, or the acronym when there is none.
    name: []const u8,
    type: Type,
    /// The symbol of the unit: "m", "M" (nautical mile), "s", "°", or "".
    unit: []const u8,
    /// The enumerated values in the order of the codes. Empty for a type
    /// other than `enum` and `list`.
    values: []const Value,
    source: Source,
    /// The S-101 attributes that hold the value, as paths with dots:
    /// "sectorCharacteristics.lightSector.colour".
    s101: []const []const u8,
};

pub const ClassInfo = struct {
    /// The S-57 acronym, for example "LIGHTS".
    class: []const u8,
    /// The name of the class, or the acronym when there is none.
    name: []const u8,
    /// The S-101 classes that the list comes from. Empty when the source has
    /// no entry for the class. `attributes` is then empty too.
    s101: []const []const u8,
    /// The attributes in the order of the acronyms.
    attributes: []const AttrInfo,
};

pub const Error = error{ UnknownObjectClass, UnknownAttribute, OutOfMemory };

/// The S-101 classes of the S-57 classes that are no alias in the catalogue.
/// The adapter gives these classes (`adapter.resolveClass`). The adapter
/// puts a TOPMAR in the complex attribute `topmark` of the buoy or beacon, and
/// makes a Daymark of it where there is none.
const routes = [_]struct { []const u8, []const []const u8 }{
    .{ "CTRPNT", &.{"Landmark"} },
    .{ "MORFAC", &.{ "Dolphin", "Bollard", "MooringTrot", "MooringBuoy", "Pile" } },
    .{ "TOPMAR", &.{topmark} },
    .{ "TSELNE", &.{"SeparationZoneOrLine"} },
    .{ "TSEZNE", &.{"SeparationZoneOrLine"} },
};
const topmark = "topmark";

/// The attributes that the adapter reads by their S-57 code. The catalogue
/// has no alias for them.
const adapted = [_]struct { class: []const u8, acronym: []const u8, path: []const u8 }{
    .{ .class = "GATCON", .acronym = "VERCLR", .path = "verticalClearanceOpen.verticalClearanceValue" },
    .{ .class = "CTRPNT", .acronym = "CATCTR", .path = "categoryOfLandmark" },
    .{ .class = "MORFAC", .acronym = "CATMOR", .path = "categoryOfDolphin" },
    .{ .class = "M_QUAL", .acronym = "POSACC", .path = "zoneOfConfidence.horizontalPositionUncertainty.uncertaintyFixed" },
};

/// The S-57 attribute of a part of a complex attribute, where the aliases of
/// the part name more than one (dateStart: DATSTA, PERSTA, and SURSTA) or
/// none. The complex attribute decides.
const parts = [_]struct { complex: []const u8, part: []const u8, acronym: []const u8 }{
    .{ .complex = "fixedDateRange", .part = "dateStart", .acronym = "DATSTA" },
    .{ .complex = "fixedDateRange", .part = "dateEnd", .acronym = "DATEND" },
    .{ .complex = "periodicDateRange", .part = "dateStart", .acronym = "PERSTA" },
    .{ .complex = "periodicDateRange", .part = "dateEnd", .acronym = "PEREND" },
    .{ .complex = "surveyDateRange", .part = "dateStart", .acronym = "SURSTA" },
    .{ .complex = "surveyDateRange", .part = "dateEnd", .acronym = "SUREND" },
    .{ .complex = "sectorLimitOne", .part = "sectorBearing", .acronym = "SECTR1" },
    .{ .complex = "sectorLimitTwo", .part = "sectorBearing", .acronym = "SECTR2" },
    .{ .complex = "verticalClearanceClosed", .part = "verticalClearanceValue", .acronym = "VERCCL" },
    .{ .complex = "verticalClearanceFixed", .part = "verticalClearanceValue", .acronym = "VERCLR" },
    .{ .complex = "verticalClearanceOpen", .part = "verticalClearanceValue", .acronym = "VERCOP" },
    .{ .complex = "verticalClearanceSafe", .part = "verticalClearanceValue", .acronym = "VERCSA" },
    .{ .complex = "verticalUncertainty", .part = "uncertaintyFixed", .acronym = "SOUACC" },
    .{ .complex = "verticalUncertainty", .part = "uncertaintyFixed", .acronym = "VERACC" },
};

/// The S-57 types (Appendix A, chapter 2: E or L) of the attributes where
/// S-101 has another multiplicity, or no alias.
const s57_types = [_]struct { []const u8, Type }{
    .{ "CATCBL", .@"enum" },
    .{ "CATCTR", .@"enum" },
    .{ "CATFRY", .@"enum" },
    .{ "CATMOR", .@"enum" },
    .{ "CATOFP", .list },
    .{ "CATRAS", .@"enum" },
    .{ "CATVEG", .list },
    .{ "COLPAT", .list },
};

/// The attributes of the S-57 object class `class`, an acronym in upper case.
/// `error.UnknownObjectClass` for an acronym that S-57 does not have. A class
/// that the source has no entry for gives an empty `s101` and no attributes.
/// The memory comes from `arena`.
pub fn classAttributes(arena: Allocator, class: []const u8) Error!ClassInfo {
    if (!isClass(class)) return error.UnknownObjectClass;
    var classes = std.ArrayList([]const u8).empty;
    for (catalogue.featureCodes()) |code| {
        if (isAliasOf("featureTypes", code, class)) try classes.append(arena, code);
    }
    if (classes.items.len == 0) for (routes) |r| {
        if (std.mem.eql(u8, r[0], class)) try classes.appendSlice(arena, r[1]);
    };

    var hits = std.ArrayList(Hit).empty;
    for (classes.items) |code| try walk(arena, &hits, code, "", "");

    var out = std.ArrayList(AttrInfo).empty;
    for (hits.items) |h| {
        if (find(out.items, h.acronym) != null) continue;
        try out.append(arena, try describe(arena, h.acronym, .catalogue, try pathsOf(arena, hits.items, h.acronym)));
    }
    for (adapted) |x| if (std.mem.eql(u8, x.class, class)) {
        try out.append(arena, try describe(arena, x.acronym, .adapter, try arena.dupe([]const u8, &.{x.path})));
    };
    for (adapter.DROP_ATTRS) |d| if (std.mem.eql(u8, d.obj, class)) {
        if (find(out.items, d.acr)) |i| {
            out.items[i].source = .dropped;
        } else try out.append(arena, try describe(arena, d.acr, .dropped, &.{}));
    };
    std.mem.sort(AttrInfo, out.items, {}, struct {
        fn lt(_: void, a: AttrInfo, b: AttrInfo) bool {
            return std.mem.lessThan(u8, a.acronym, b.acronym);
        }
    }.lt);
    return .{
        .class = try arena.dupe(u8, class),
        .name = s57.decode.className(try arena.dupe(u8, class)),
        .s101 = classes.items,
        .attributes = out.items,
    };
}

/// The S-57 attribute `acronym`, with the S-101 paths of all the classes.
/// `error.UnknownAttribute` for an acronym that S-57 does not have. The
/// source is `none` when the S-101 catalogue has no alias for it: the type is
/// then `enum` or `unknown`. The memory comes from `arena`.
pub fn attributeInfo(arena: Allocator, acronym: []const u8) Error!AttrInfo {
    if (!catalogue.isAttrAcronym(acronym)) return error.UnknownAttribute;
    const key = try arena.dupe(u8, acronym);
    var hits = std.ArrayList(Hit).empty;
    for (catalogue.featureCodes()) |code| try walk(arena, &hits, code, "", "");
    const paths = try pathsOf(arena, hits.items, key);
    if (paths.len > 0) return describe(arena, key, .catalogue, paths);
    for (adapted) |x| if (std.mem.eql(u8, x.acronym, key))
        return describe(arena, key, .adapter, try arena.dupe([]const u8, &.{x.path}));
    return describe(arena, key, .none, &.{});
}

/// One place of an S-57 attribute in the tree of an S-101 class.
const Hit = struct { acronym: []const u8, path: []const u8 };

/// Append a hit for each S-57 attribute below the class or the complex
/// attribute `code`. `complex` is `code` for a complex attribute, else "".
fn walk(a: Allocator, hits: *std.ArrayList(Hit), code: []const u8, complex: []const u8, prefix: []const u8) Allocator.Error!void {
    for (catalogue.bindings(code)) |b| {
        const path = if (prefix.len == 0) b.ref else try std.fmt.allocPrint(a, "{s}.{s}", .{ prefix, b.ref });
        if (!catalogue.isComplex(b.ref)) {
            if (fixedPart(complex, b.ref)) {
                for (parts) |p| if (std.mem.eql(u8, p.complex, complex) and std.mem.eql(u8, p.part, b.ref))
                    try hits.append(a, .{ .acronym = p.acronym, .path = path });
            } else for (catalogue.aliases("simpleAttrs", b.ref)) |al| {
                if (al == .string and catalogue.isAttrAcronym(al.string)) try hits.append(a, .{ .acronym = al.string, .path = path });
            }
            continue;
        }
        // The topmark of a buoy or a beacon is a TOPMAR feature in S-57.
        if (std.mem.eql(u8, b.ref, topmark)) continue;
        const from = hits.items.len;
        try walk(a, hits, b.ref, b.ref, path);
        // The alias of the complex attribute, when none of its parts has it:
        // SIGSEQ of signalSequence.
        for (catalogue.aliases("complexAttrs", b.ref)) |al| {
            if (al != .string or !catalogue.isAttrAcronym(al.string)) continue;
            for (hits.items[from..]) |h| {
                if (std.mem.eql(u8, h.acronym, al.string)) break;
            } else try hits.append(a, .{ .acronym = al.string, .path = path });
        }
    }
}

fn fixedPart(complex: []const u8, part: []const u8) bool {
    for (parts) |p| if (std.mem.eql(u8, p.complex, complex) and std.mem.eql(u8, p.part, part)) return true;
    return false;
}

/// The different paths of an attribute, in the order of the hits.
fn pathsOf(a: Allocator, hits: []const Hit, acronym: []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    outer: for (hits) |h| {
        if (!std.mem.eql(u8, h.acronym, acronym)) continue;
        for (out.items) |p| if (std.mem.eql(u8, p, h.path)) continue :outer;
        try out.append(a, h.path);
    }
    return out.items;
}

fn find(list: []const AttrInfo, acronym: []const u8) ?usize {
    for (list, 0..) |x, i| if (std.mem.eql(u8, x.acronym, acronym)) return i;
    return null;
}

/// The description of an attribute. The type and the unit belong to the
/// attribute, so they are the same for each class.
fn describe(a: Allocator, acronym: []const u8, source: Source, paths: []const []const u8) !AttrInfo {
    var values = std.ArrayList(Value).empty;
    for (s57.catalog.enum_values) |e| if (std.mem.eql(u8, e.acronym, acronym))
        try values.append(a, .{ .code = e.code, .name = e.value });

    var t: Type = .unknown;
    var unit: []const u8 = "";
    for (catalogue.simpleCodes()) |code| {
        if (!isAliasOf("simpleAttrs", code, acronym) and !isPartOf(code, acronym)) continue;
        const vt = catalogue.valueType(code) orelse continue;
        // S-101 has a boolean for some S-57 enumerations (CONRAD).
        const coded = std.mem.eql(u8, vt, "enumeration") or std.mem.eql(u8, vt, "boolean");
        if (coded) {
            if (t != .list) t = if (catalogue.isRepeated(code)) .list else .@"enum";
            // The S-57 catalogue has no values for EXPSOU. S-101 lists them.
            if (values.items.len == 0) for (s57.catalog_s101.enum_values) |e| if (std.mem.eql(u8, e.acronym, code))
                try values.append(a, .{ .code = e.code, .name = e.value });
        } else if (std.mem.eql(u8, vt, "integer")) {
            t = .integer;
        } else if (std.mem.eql(u8, vt, "real")) {
            t = .float;
        } else t = .string;
        for (s57.catalog_s101.units) |u| {
            if (std.mem.eql(u8, u.acronym, code)) unit = u.unit;
        }
    }
    // An alias of a complex attribute with no part for the value: SIGSEQ is
    // one string in S-57.
    if (t == .unknown and paths.len > 0) t = .string;
    if (t == .unknown and values.items.len > 0) t = .@"enum";
    for (s57_types) |x| {
        if (std.mem.eql(u8, x[0], acronym)) t = x[1];
    }

    return .{
        .acronym = acronym,
        .name = nameOf(acronym),
        .type = t,
        .unit = unit,
        .values = if (t == .@"enum" or t == .list) values.items else &.{},
        .source = source,
        .s101 = paths,
    };
}

/// True when the simple attribute `code` holds the value of `acronym` as a
/// part of a complex attribute.
fn isPartOf(code: []const u8, acronym: []const u8) bool {
    for (parts) |p| if (std.mem.eql(u8, p.part, code) and std.mem.eql(u8, p.acronym, acronym)) return true;
    for (adapted) |x| {
        const dot = std.mem.lastIndexOfScalar(u8, x.path, '.') orelse continue;
        if (std.mem.eql(u8, x.path[dot + 1 ..], code) and std.mem.eql(u8, x.acronym, acronym)) return true;
    }
    return false;
}

fn nameOf(acronym: []const u8) []const u8 {
    for (s57.catalog.attribute_names) |e| if (std.mem.eql(u8, e.acronym, acronym)) return e.name;
    return acronym;
}

/// True when an alias of `code` names `acronym`. An alias can have a
/// condition after the acronym: "OBSTRN (CATOBS = 7)".
fn isAliasOf(section: []const u8, code: []const u8, acronym: []const u8) bool {
    for (catalogue.aliases(section, code)) |al| {
        if (al != .string or !std.mem.startsWith(u8, al.string, acronym)) continue;
        const rest = al.string[acronym.len..];
        if (rest.len == 0 or std.mem.startsWith(u8, rest, " (")) return true;
    }
    return false;
}

fn isClass(acronym: []const u8) bool {
    if (catalogue.isObjectAcronym(acronym)) return true;
    for (s57.write.extra_objects) |e| if (std.mem.eql(u8, e[1], acronym)) return true;
    return false;
}

// ---- tests --------------------------------------------------------------------

const testing = std.testing;

fn expectList(a: Allocator, class: []const u8, s101: []const u8, want: []const u8) !void {
    const info = try classAttributes(a, class);
    try testing.expectEqualStrings(s101, try std.mem.join(a, " ", info.s101));
    var got = std.ArrayList([]const u8).empty;
    for (info.attributes) |x| try got.append(a, x.acronym);
    try testing.expectEqualStrings(want, try std.mem.join(a, " ", got.items));
}

test "the attributes of the lights, the marks, and the topmark" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The expected lists come from a separate walk of the bindings in
    // vendor/s101/catalogue.json, down through the complex attributes.
    try expectList(a, "LIGHTS", "LightAllAround LightSectored LightAirObstruction", "CATLIT COLOUR DATEND DATSTA EXCLIT HEIGHT INFORM LITCHR LITVIS MARSYS NINFOM " ++
        "NOBJNM NTXTDS OBJNAM ORIENT PEREND PERSTA SCAMIN SECTR1 SECTR2 SIGGEN SIGGRP SIGPER SIGSEQ STATUS TXTDSC VALNMR VERDAT VERLEN");
    try expectList(a, "BOYLAT", "LateralBuoy", "BOYSHP CATLAM COLOUR COLPAT CONRAD DATEND DATSTA INFORM MARSYS NATCON NINFOM " ++
        "NOBJNM NTXTDS OBJNAM PEREND PERSTA PICREP SCAMIN STATUS TXTDSC VERLEN");
    try expectList(a, "BCNLAT", "LateralBeacon", "BCNSHP CATLAM COLOUR COLPAT CONDTN CONRAD CONVIS DATEND DATSTA ELEVAT HEIGHT INFORM MARSYS NATCON NINFOM " ++
        "NOBJNM NTXTDS OBJNAM PEREND PERSTA PICREP SCAMIN SORDAT STATUS TXTDSC VERLEN");
    try expectList(a, "BCNCAR", "CardinalBeacon", "BCNSHP CATCAM COLOUR COLPAT CONDTN CONRAD CONVIS DATEND DATSTA ELEVAT HEIGHT INFORM MARSYS NATCON NINFOM " ++
        "NOBJNM NTXTDS OBJNAM PEREND PERSTA PICREP SCAMIN SORDAT STATUS TXTDSC VERLEN");
    try expectList(a, "TOPMAR", "topmark", "COLOUR COLPAT INFORM NINFOM TOPSHP");
}

test "each class: the enumerations have names, and the adapter classes are in the list" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var codes = try s57.write.Codes.init(testing.allocator);
    defer codes.deinit();
    var empty = std.ArrayList([]const u8).empty;
    var it = codes.objects.iterator();
    while (it.next()) |e| {
        const class = e.value_ptr.*;
        const info = try classAttributes(a, class);
        if (info.s101.len == 0) {
            try testing.expectEqual(0, info.attributes.len);
            try empty.append(a, class);
        }
        for (info.attributes) |x| {
            errdefer std.debug.print("{s} {s}\n", .{ class, x.acronym });
            try testing.expect(x.type != .unknown);
            try testing.expect(x.name.len > 0 and !std.mem.eql(u8, x.name, x.acronym));
            try testing.expectEqual(x.type == .@"enum" or x.type == .list, x.values.len > 0);
            for (x.values) |v| try testing.expect(v.name.len > 0);
            try testing.expectEqual(x.source == .dropped, x.s101.len == 0);
        }
        // The class that the adapter gives a point feature with no
        // attributes. A point BRIDGE or DAMCON becomes a Landmark, and a point
        // PIPSOL an Obstruction or a Landmark. They are no aliases of these.
        if (std.mem.eql(u8, class, "BRIDGE") or std.mem.eql(u8, class, "DAMCON") or std.mem.eql(u8, class, "PIPSOL")) continue;
        const code = adapter.resolveClass(.{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = e.key_ptr.* }) orelse continue;
        for (info.s101) |c| {
            if (std.mem.eql(u8, c, code)) break;
        } else {
            std.debug.print("{s}: the adapter gives {s}\n", .{ class, code });
            return error.ClassNotInList;
        }
    }
    std.mem.sort([]const u8, empty.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    // The classes that the S-101 catalogue does not name.
    try testing.expectEqualStrings("CANBNK C_ASSO C_STAC ICNARE LAKSHR M_HDAT M_HOPA M_PROD M_UNIT RIVBNK SQUARE TS_PNH TS_PRH TS_TIS T_HMON T_NHMN T_TIMS", try std.mem.join(a, " ", empty.items));
}

test "the type, the unit, the values, and the paths of an attribute" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lights = (try classAttributes(a, "LIGHTS")).attributes;
    const colour = lights[find(lights, "COLOUR").?];
    try testing.expectEqual(Type.list, colour.type);
    try testing.expectEqualStrings("Colour", colour.name);
    try testing.expectEqual(3, colour.values[2].code);
    try testing.expectEqualStrings("Red", colour.values[2].name);
    try testing.expectEqual(2, colour.s101.len);
    try testing.expectEqualStrings("colour", colour.s101[0]);
    try testing.expectEqualStrings("sectorCharacteristics.lightSector.colour", colour.s101[1]);

    const Row = struct { []const u8, Type, []const u8, Source };
    for ([_]Row{
        .{ "LITCHR", .@"enum", "", .catalogue },
        .{ "LITVIS", .list, "", .catalogue },
        .{ "SECTR1", .float, "°", .catalogue },
        .{ "SIGPER", .float, "s", .catalogue },
        .{ "SIGSEQ", .string, "", .catalogue },
        .{ "HEIGHT", .float, "m", .catalogue },
        .{ "VALNMR", .float, "M", .catalogue },
        .{ "SCAMIN", .integer, "", .catalogue },
        .{ "DATSTA", .string, "", .catalogue },
        .{ "CONRAD", .@"enum", "", .catalogue },
        .{ "COLPAT", .list, "", .catalogue },
        .{ "VERCLR", .float, "m", .catalogue },
        .{ "SOUACC", .float, "m", .catalogue },
        .{ "EXPSOU", .@"enum", "", .catalogue },
        .{ "CATMOR", .@"enum", "", .adapter },
        .{ "POSACC", .float, "m", .adapter },
        .{ "CATQUA", .@"enum", "", .none },
        .{ "SORIND", .unknown, "", .none },
        .{ "MLTYLT", .unknown, "", .none },
    }) |r| {
        errdefer std.debug.print("{s}\n", .{r[0]});
        const x = try attributeInfo(a, r[0]);
        try testing.expectEqual(r[1], x.type);
        try testing.expectEqualStrings(r[2], x.unit);
        try testing.expectEqual(r[3], x.source);
    }
}

test "an attribute that S-65 does not convert, and an unknown acronym" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const depare = (try classAttributes(a, "DEPARE")).attributes;
    try testing.expectEqual(Source.dropped, depare[find(depare, "QUASOU").?].source);
    try testing.expectEqual(Source.catalogue, depare[find(depare, "DRVAL1").?].source);
    try testing.expectError(error.UnknownObjectClass, classAttributes(a, "NOSUCH"));
    try testing.expectError(error.UnknownObjectClass, classAttributes(a, "lights"));
    try testing.expectError(error.UnknownObjectClass, classAttributes(a, ""));
    try testing.expectError(error.UnknownAttribute, attributeInfo(a, "NOSUCH"));
}

test "the types agree with the S-57 attribute list" {
    // s57attributes.csv ships with the spec, outside this repo, so the path
    // comes from the environment and the test skips without it.
    //   TILE57_S57_ATTRIBUTES=<path>/s57attributes.csv zig build test
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // getAlloc reads the environment on each system: getPosix does not
    // build on Windows.
    const path = testing.environ.getAlloc(a, "TILE57_S57_ATTRIBUTES") catch |e| switch (e) {
        error.EnvironmentVariableMissing => return error.SkipZigTest,
        else => return e,
    };
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .limited(4 << 20));
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        // The last fields are the acronym, the type, and the class. A comma
        // in the name does not change their places from the end.
        var it = std.mem.splitBackwardsScalar(u8, std.mem.trim(u8, line, "\r"), ',');
        _ = it.next();
        const kind = it.next() orelse continue;
        const acronym = it.next() orelse continue;
        if (kind.len != 1) continue;
        const x = attributeInfo(a, acronym) catch continue;
        if (x.type == .unknown) continue;
        const want: Type = switch (kind[0]) {
            'E' => .@"enum",
            'L' => .list,
            'I' => .integer,
            'F' => .float,
            else => .string,
        };
        errdefer std.debug.print("{s}: {s}\n", .{ acronym, @tagName(x.type) });
        try testing.expectEqual(want, x.type);
        n += 1;
    }
    try testing.expect(n > 100);
}
