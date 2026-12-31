//! S-101 Feature Catalogue loader. The compact, committed catalogue.json
//! (vendor/s101/catalogue.json; distilled from the vendored FeatureCatalogue.xml)
//! is embedded and parsed once; C-ABI accessors (tgc_*) let lua_shim.c build the Lua tables
//! the Host*TypeInfo/TypeCodes callbacks return, and resolve S-57 aliases ->
//! S-101 codes for the adaptation.

const std = @import("std");
const Once = @import("once.zig").Once;

// Provided via build.zig addAnonymousImport (the file lives under vendor/,
// outside the module's src/ root, so it can't be embedded by relative path).
const json_bytes = @embedFile("catalogue_json");
const s57codes_bytes = @embedFile("s57codes_json"); // {obj:{code:acronym}, attr:{code:acronym}}
// Per-feature-class permitted enumerate values, distilled from the FeatureCatalogue
// attributeBinding <permittedValues> (S-65 Table A-2 "restricted allowable values").
// {className: {attrName: [values]}}; a present list means the adapter drops S-57
// values off it before portrayal.
const permitted_bytes = @embedFile("permitted_json");

pub const Binding = struct { ref: []const u8, lower: i32, upper: i32 };

const Catalogue = struct {
    parsed: std.json.Parsed(std.json.Value),
    codes_parsed: ?std.json.Parsed(std.json.Value) = null,
    feature_codes: [][]const u8,
    simple_codes: [][]const u8,
    complex_codes: [][]const u8,
    info_codes: [][]const u8,
    // Association/role metadata (FeatureCatalogue S100_FC_Roles / *Associations).
    // Only the code lists are consumed — S100Scripting.lua GetTypeInfo builds the
    // Role/FeatureAssociation/InformationAssociation Infos inline from these codes.
    role_codes: [][]const u8,
    feature_assoc_codes: [][]const u8,
    info_assoc_codes: [][]const u8,
    feature_bindings: std.StringHashMap([]Binding),
    complex_bindings: std.StringHashMap([]Binding),
    info_bindings: std.StringHashMap([]Binding),
    simple_valuetype: std.StringHashMap([]const u8),
    feature_alias: std.StringHashMap([]const u8), // UPPER(S-57 acronym) -> S-101 code
    attr_alias: std.StringHashMap([]const u8),
    obj_acronym: std.AutoHashMap(u16, []const u8), // S-57 OBJL -> acronym
    attr_acronym: std.AutoHashMap(u16, []const u8), // S-57 ATTL -> acronym
    permitted_parsed: ?std.json.Parsed(std.json.Value) = null,
    permitted: std.StringHashMap(std.StringHashMap([]const i64)), // class -> attr -> permitted enum values
};

var g_cat: ?Catalogue = null;
var g_once: Once = .{};

fn upper(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    const out = try a.alloc(u8, s.len);
    for (s, 0..) |c, i| out[i] = std.ascii.toUpper(c);
    return out;
}

fn parseBindings(a: std.mem.Allocator, v: std.json.Value) ![]Binding {
    const arr = switch (v) {
        .array => |x| x,
        else => return &.{},
    };
    var list = std.ArrayList(Binding).empty;
    for (arr.items) |item| {
        const t = switch (item) {
            .array => |x| x,
            else => continue,
        };
        if (t.items.len < 3) continue;
        const ref = switch (t.items[0]) {
            .string => |s| s,
            else => continue,
        };
        const lo: i32 = switch (t.items[1]) {
            .integer => |n| @intCast(n),
            else => 0,
        };
        const up: i32 = switch (t.items[2]) {
            .integer => |n| @intCast(n),
            else => 1,
        };
        try list.append(a, .{ .ref = ref, .lower = lo, .upper = up });
    }
    return list.items;
}

/// Parse + cache the embedded catalogue now (idempotent). Any thread can call it,
/// and each accessor does. A host calls it early to have the wait at its start.
pub fn warmUp() error{OutOfMemory}!void {
    ensureLoaded();
    if (g_cat == null) return error.OutOfMemory;
}

fn ensureLoaded() void {
    if (!g_once.begin()) return;
    defer g_once.end(g_cat != null);
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    // It lives as long as the process. A part of it is worse than none: a class with no
    // name has no signs. So the next caller begins again.
    g_cat = load(arena.allocator()) catch {
        arena.deinit();
        return;
    };
}

/// The class of an S-57 acronym that the catalogue gives to two classes, where
/// the adapter makes no choice between them. The last class of the catalogue
/// has the acronym otherwise, and for UNSARE that one is a line only.
const class_of_acronym = [_]struct { []const u8, []const u8 }{
    .{ "UNSARE", "UnsurveyedArea" },
};

fn load(a: std.mem.Allocator) !Catalogue {
    const parsed = try std.json.parseFromSlice(std.json.Value, a, json_bytes, .{});
    const root = parsed.value.object;

    var cat = Catalogue{
        .parsed = parsed,
        .feature_codes = &.{},
        .simple_codes = &.{},
        .complex_codes = &.{},
        .info_codes = &.{},
        .role_codes = &.{},
        .feature_assoc_codes = &.{},
        .info_assoc_codes = &.{},
        .feature_bindings = std.StringHashMap([]Binding).init(a),
        .complex_bindings = std.StringHashMap([]Binding).init(a),
        .info_bindings = std.StringHashMap([]Binding).init(a),
        .simple_valuetype = std.StringHashMap([]const u8).init(a),
        .feature_alias = std.StringHashMap([]const u8).init(a),
        .attr_alias = std.StringHashMap([]const u8).init(a),
        .obj_acronym = std.AutoHashMap(u16, []const u8).init(a),
        .attr_acronym = std.AutoHashMap(u16, []const u8).init(a),
        .permitted = std.StringHashMap(std.StringHashMap([]const i64)).init(a),
    };

    // featureTypes
    if (root.get("featureTypes")) |ftv| if (ftv == .object) {
        const ft = ftv.object;
        var codes = std.ArrayList([]const u8).empty;
        for (ft.keys()) |code| {
            const entry = ft.get(code).?.object;
            try codes.append(a, code);
            try cat.feature_bindings.put(code, try parseBindings(a, entry.get("bindings") orelse .null));
            if (entry.get("alias")) |al| if (al == .array) for (al.array.items) |av| {
                if (av == .string) try cat.feature_alias.put(try upper(a, av.string), code);
            };
        }
        cat.feature_codes = codes.items;
        for (class_of_acronym) |c| if (ft.contains(c[1])) try cat.feature_alias.put(c[0], c[1]);
    };
    // simpleAttrs
    if (root.get("simpleAttrs")) |sav| if (sav == .object) {
        const sa = sav.object;
        var codes = std.ArrayList([]const u8).empty;
        for (sa.keys()) |code| {
            const entry = sa.get(code).?.object;
            try codes.append(a, code);
            if (entry.get("valueType")) |vt| if (vt == .string) try cat.simple_valuetype.put(code, vt.string);
            if (entry.get("alias")) |al| if (al == .array) for (al.array.items) |av| {
                if (av == .string) try cat.attr_alias.put(try upper(a, av.string), code);
            };
        }
        cat.simple_codes = codes.items;
    };
    // complexAttrs
    if (root.get("complexAttrs")) |cav| if (cav == .object) {
        const ca = cav.object;
        var codes = std.ArrayList([]const u8).empty;
        for (ca.keys()) |code| {
            const entry = ca.get(code).?.object;
            try codes.append(a, code);
            try cat.complex_bindings.put(code, try parseBindings(a, entry.get("bindings") orelse .null));
            if (entry.get("alias")) |al| if (al == .array) for (al.array.items) |av| {
                if (av == .string) try cat.attr_alias.put(try upper(a, av.string), code);
            };
        }
        cat.complex_codes = codes.items;
    };
    // informationTypes (SpatialQuality etc.) — served to the Lua framework so
    // spatial-quality information associations resolve (S-65 §2.2.3, Gap D).
    if (root.get("informationTypes")) |itv| if (itv == .object) {
        const it = itv.object;
        var codes = std.ArrayList([]const u8).empty;
        for (it.keys()) |code| {
            const entry = it.get(code).?.object;
            try codes.append(a, code);
            try cat.info_bindings.put(code, try parseBindings(a, entry.get("bindings") orelse .null));
        }
        cat.info_codes = codes.items;
    };
    // roles / feature-associations / information-associations: only the code KEYS
    // are served (to S100Scripting.lua GetTypeInfo), so just collect the keys.
    for ([_]struct { key: []const u8, dst: *[][]const u8 }{
        .{ .key = "roles", .dst = &cat.role_codes },
        .{ .key = "featureAssociations", .dst = &cat.feature_assoc_codes },
        .{ .key = "informationAssociations", .dst = &cat.info_assoc_codes },
    }) |kv| {
        if (root.get(kv.key)) |v| if (v == .object) {
            var codes = std.ArrayList([]const u8).empty;
            for (v.object.keys()) |code| try codes.append(a, code);
            kv.dst.* = codes.items;
        };
    }

    // S-57 numeric code -> acronym tables.
    {
        const cp = try std.json.parseFromSlice(std.json.Value, a, s57codes_bytes, .{});
        cat.codes_parsed = cp;
        if (cp.value == .object) {
            const co = cp.value.object;
            if (co.get("obj")) |ov| if (ov == .object) {
                for (ov.object.keys()) |k| {
                    const code = std.fmt.parseInt(u16, k, 10) catch continue;
                    if (ov.object.get(k).? == .string)
                        try cat.obj_acronym.put(code, ov.object.get(k).?.string);
                }
            };
            if (co.get("attr")) |av| if (av == .object) {
                for (av.object.keys()) |k| {
                    const code = std.fmt.parseInt(u16, k, 10) catch continue;
                    if (av.object.get(k).? == .string)
                        try cat.attr_acronym.put(code, av.object.get(k).?.string);
                }
            };
        }
    }

    // Per-class permitted enumerate values: {class:{attr:[ints]}}.
    {
        const pp = try std.json.parseFromSlice(std.json.Value, a, permitted_bytes, .{});
        cat.permitted_parsed = pp;
        if (pp.value == .object) {
            for (pp.value.object.keys()) |cls| {
                const av = pp.value.object.get(cls).?;
                if (av != .object) continue;
                var attrs = std.StringHashMap([]const i64).init(a);
                for (av.object.keys()) |attr| {
                    const arr = av.object.get(attr).?;
                    if (arr != .array) continue;
                    var vals = std.ArrayList(i64).empty;
                    for (arr.array.items) |x| if (x == .integer) try vals.append(a, x.integer);
                    try attrs.put(attr, vals.items);
                }
                try cat.permitted.put(cls, attrs);
            }
        }
    }

    return cat;
}

/// The S-101 permitted enumerate values for `attr` on feature class `class`
/// (FeatureCatalogue attributeBinding <permittedValues>), or null when the binding
/// places no restriction. A forwarded S-57 value outside this list "will not
/// convert" (S-65 Table A-2) and the adapter drops it.
pub fn permittedValues(class: []const u8, attr: []const u8) ?[]const i64 {
    ensureLoaded();
    const c = &(g_cat orelse return null);
    const attrs = c.permitted.getPtr(class) orelse return null;
    return attrs.get(attr);
}

/// S-57 OBJL (numeric) -> S-101 feature class code, via acronym.
pub fn resolveFeatureByObjl(objl: u16) ?[]const u8 {
    ensureLoaded();
    const c = &(g_cat orelse return null);
    const acr = c.obj_acronym.get(objl) orelse return null;
    return resolveFeature(acr);
}

/// S-57 OBJL (numeric) -> S-57 acronym (e.g. 75 -> "LIGHTS", 308 -> "M_QUAL").
/// Used to tag MVT features with `class` so the client's S-52 portrayal filters
/// (data quality, meta boundaries, light text) can select by object class. The
/// s57codes table omits the meta object classes (M_*, OBJL >= 300), so fall back
/// to a small table of the ones the client filters on.
pub fn acronymByObjl(objl: u16) ?[]const u8 {
    ensureLoaded();
    if (g_cat) |*c| if (c.obj_acronym.get(objl)) |acr| return acr;
    return switch (objl) {
        300 => "M_ACCY",
        301 => "M_CSCL",
        302 => "M_COVR",
        303 => "M_HDAT",
        304 => "M_HOPA",
        305 => "M_NPUB",
        306 => "M_NSYS",
        307 => "M_PROD",
        308 => "M_QUAL",
        309 => "M_SDAT",
        310 => "M_SREL",
        311 => "M_UNIT",
        312 => "M_VDAT",
        else => null,
    };
}

/// S-57 ATTL (numeric) -> S-101 attribute code, via acronym.
pub fn resolveAttrByCode(attl: u16) ?[]const u8 {
    ensureLoaded();
    const c = &(g_cat orelse return null);
    const acr = c.attr_acronym.get(attl) orelse return null;
    return resolveAttr(acr);
}

/// S-57 ATTL (numeric) -> S-57 acronym (e.g. 116 -> "OBJNAM"). Used to resolve a
/// SYMINS TX/TE attribute reference (given by acronym) back to a feature attr code.
pub fn attrAcronym(attl: u16) ?[]const u8 {
    ensureLoaded();
    const c = &(g_cat orelse return null);
    return c.attr_acronym.get(attl);
}

/// The name of an attribute for a report: its acronym, or "ATTR" and the code for one
/// that the catalogue does not know. S-52 PresLib 10.8.6 keeps the value of an unknown
/// attribute for the cursor pick. `buf` holds the name of an unknown one.
pub fn attrName(buf: *[9]u8, attl: u16) []const u8 {
    return attrAcronym(attl) orelse std.fmt.bufPrint(buf, "ATTR{d}", .{attl}) catch unreachable;
}

test "an attribute that the catalogue does not know has its code as the name" {
    var buf: [9]u8 = undefined;
    try std.testing.expectEqualStrings("VALSOU", attrName(&buf, 179));
    try std.testing.expectEqualStrings("ATTR777", attrName(&buf, 777));
    try std.testing.expectEqualStrings("ATTR65535", attrName(&buf, 65535));
}

// ---- Zig-side lookups (for the S-101 adapter) ----------------------------

pub fn resolveFeature(s57_acronym: []const u8) ?[]const u8 {
    ensureLoaded();
    const c = &(g_cat orelse return null);
    var buf: [64]u8 = undefined;
    if (s57_acronym.len > buf.len) return null;
    for (s57_acronym, 0..) |ch, i| buf[i] = std.ascii.toUpper(ch);
    return c.feature_alias.get(buf[0..s57_acronym.len]);
}

pub fn resolveAttr(s57_acronym: []const u8) ?[]const u8 {
    ensureLoaded();
    const c = &(g_cat orelse return null);
    var buf: [64]u8 = undefined;
    if (s57_acronym.len > buf.len) return null;
    for (s57_acronym, 0..) |ch, i| buf[i] = std.ascii.toUpper(ch);
    return c.attr_alias.get(buf[0..s57_acronym.len]);
}

pub fn isComplex(code: []const u8) bool {
    ensureLoaded();
    const c = &(g_cat orelse return false);
    return c.complex_bindings.contains(code);
}

/// True when `code` is a feature class in the catalogue (mirrors Go's
/// `e.cat.FeatureTypes[code]` existence check). Every featureType is registered
/// in feature_bindings during load, so membership there is the class set.
pub fn hasFeature(code: []const u8) bool {
    ensureLoaded();
    const c = &(g_cat orelse return false);
    return c.feature_bindings.contains(code);
}

// ---- Zig-side lists (for the attribute schema) -----------------------------

/// The codes of the feature classes, in catalogue order.
pub fn featureCodes() []const []const u8 {
    ensureLoaded();
    return if (g_cat) |c| c.feature_codes else &.{};
}

/// The codes of the simple attributes, in catalogue order.
pub fn simpleCodes() []const []const u8 {
    ensureLoaded();
    return if (g_cat) |c| c.simple_codes else &.{};
}

/// The attributes that a feature class or a complex attribute binds.
pub fn bindings(code: []const u8) []const Binding {
    ensureLoaded();
    const c = &(g_cat orelse return &.{});
    return c.feature_bindings.get(code) orelse c.complex_bindings.get(code) orelse &.{};
}

/// True when the feature class `code` has the attribute `ref`.
pub fn classHasAttr(code: []const u8, ref: []const u8) bool {
    for (bindings(code)) |b| if (std.mem.eql(u8, b.ref, ref)) return true;
    return false;
}

/// True when a class or a complex attribute binds `ref` more than one time.
pub fn isRepeated(ref: []const u8) bool {
    ensureLoaded();
    const c = &(g_cat orelse return false);
    for ([_]*std.StringHashMap([]Binding){ &c.feature_bindings, &c.complex_bindings }) |map| {
        var it = map.valueIterator();
        while (it.next()) |list| for (list.*) |b| {
            if (b.upper != 1 and std.mem.eql(u8, b.ref, ref)) return true;
        };
    }
    return false;
}

/// The value type of a simple attribute, for example "real", or null.
pub fn valueType(code: []const u8) ?[]const u8 {
    ensureLoaded();
    const c = &(g_cat orelse return null);
    return c.simple_valuetype.get(code);
}

/// The aliases of a feature class, a simple attribute, or a complex
/// attribute, as the catalogue spells them. An alias is an S-57 acronym or
/// another name of the same thing ("Sector Light"). `section` is
/// "featureTypes", "simpleAttrs", or "complexAttrs".
pub fn aliases(section: []const u8, code: []const u8) []const std.json.Value {
    ensureLoaded();
    const c = &(g_cat orelse return &.{});
    const s = c.parsed.value.object.get(section) orelse return &.{};
    const entry = s.object.get(code) orelse return &.{};
    const list = entry.object.get("alias") orelse return &.{};
    return if (list == .array) list.array.items else &.{};
}

/// True for the acronym of an S-57 object class with a code in the table.
/// The meta and collection classes are not in the table.
pub fn isObjectAcronym(acronym: []const u8) bool {
    ensureLoaded();
    const c = &(g_cat orelse return false);
    return hasValue(&c.obj_acronym, acronym);
}

/// True for the acronym of an S-57 attribute.
pub fn isAttrAcronym(acronym: []const u8) bool {
    ensureLoaded();
    const c = &(g_cat orelse return false);
    return hasValue(&c.attr_acronym, acronym);
}

fn hasValue(map: *const std.AutoHashMap(u16, []const u8), s: []const u8) bool {
    var it = map.valueIterator();
    while (it.next()) |v| if (std.mem.eql(u8, v.*, s)) return true;
    return false;
}

// ---- C-ABI accessors (for lua_shim.c) ------------------------------------

fn tgc_loaded() callconv(.c) bool {
    ensureLoaded();
    return g_cat != null;
}

fn tgc_feature_count() callconv(.c) usize {
    ensureLoaded();
    return if (g_cat) |c| c.feature_codes.len else 0;
}
fn tgc_feature_code(i: usize, out_len: *usize) callconv(.c) [*]const u8 {
    const s = g_cat.?.feature_codes[i];
    out_len.* = s.len;
    return s.ptr;
}
fn tgc_simple_count() callconv(.c) usize {
    ensureLoaded();
    return if (g_cat) |c| c.simple_codes.len else 0;
}
fn tgc_simple_code(i: usize, out_len: *usize) callconv(.c) [*]const u8 {
    const s = g_cat.?.simple_codes[i];
    out_len.* = s.len;
    return s.ptr;
}
fn tgc_complex_count() callconv(.c) usize {
    ensureLoaded();
    return if (g_cat) |c| c.complex_codes.len else 0;
}
fn tgc_complex_code(i: usize, out_len: *usize) callconv(.c) [*]const u8 {
    const s = g_cat.?.complex_codes[i];
    out_len.* = s.len;
    return s.ptr;
}

fn tgc_info_count() callconv(.c) usize {
    ensureLoaded();
    return if (g_cat) |c| c.info_codes.len else 0;
}
fn tgc_info_code(i: usize, out_len: *usize) callconv(.c) [*]const u8 {
    const s = g_cat.?.info_codes[i];
    out_len.* = s.len;
    return s.ptr;
}

fn tgc_role_count() callconv(.c) usize {
    ensureLoaded();
    return if (g_cat) |c| c.role_codes.len else 0;
}
fn tgc_role_code(i: usize, out_len: *usize) callconv(.c) [*]const u8 {
    const s = g_cat.?.role_codes[i];
    out_len.* = s.len;
    return s.ptr;
}
fn tgc_feature_assoc_count() callconv(.c) usize {
    ensureLoaded();
    return if (g_cat) |c| c.feature_assoc_codes.len else 0;
}
fn tgc_feature_assoc_code(i: usize, out_len: *usize) callconv(.c) [*]const u8 {
    const s = g_cat.?.feature_assoc_codes[i];
    out_len.* = s.len;
    return s.ptr;
}
fn tgc_info_assoc_count() callconv(.c) usize {
    ensureLoaded();
    return if (g_cat) |c| c.info_assoc_codes.len else 0;
}
fn tgc_info_assoc_code(i: usize, out_len: *usize) callconv(.c) [*]const u8 {
    const s = g_cat.?.info_assoc_codes[i];
    out_len.* = s.len;
    return s.ptr;
}

fn bindingsOf(map: *std.StringHashMap([]Binding), code: []const u8) []Binding {
    return map.get(code) orelse &.{};
}

fn tgc_info_binding_count(code_ptr: [*]const u8, code_len: usize) callconv(.c) usize {
    const c = &(g_cat orelse return 0);
    return bindingsOf(&c.info_bindings, code_ptr[0..code_len]).len;
}

fn tgc_feature_binding_count(code_ptr: [*]const u8, code_len: usize) callconv(.c) usize {
    const c = &(g_cat orelse return 0);
    return bindingsOf(&c.feature_bindings, code_ptr[0..code_len]).len;
}
fn tgc_complex_binding_count(code_ptr: [*]const u8, code_len: usize) callconv(.c) usize {
    const c = &(g_cat orelse return 0);
    return bindingsOf(&c.complex_bindings, code_ptr[0..code_len]).len;
}

/// Fill ref/lower/upper for binding j of `code`. kind 0=feature, 1=complex, 2=information type.
fn tgc_binding(kind: u8, code_ptr: [*]const u8, code_len: usize, j: usize, ref_out: *[*]const u8, ref_len: *usize, lower: *i32, upper_out: *i32) callconv(.c) void {
    const c = &(g_cat orelse return);
    const code = code_ptr[0..code_len];
    const b = switch (kind) {
        0 => bindingsOf(&c.feature_bindings, code),
        1 => bindingsOf(&c.complex_bindings, code),
        else => bindingsOf(&c.info_bindings, code),
    };
    if (j >= b.len) return;
    ref_out.* = b[j].ref.ptr;
    ref_len.* = b[j].ref.len;
    lower.* = b[j].lower;
    upper_out.* = b[j].upper;
}

fn tgc_simple_valuetype(code_ptr: [*]const u8, code_len: usize, out_len: *usize) callconv(.c) [*]const u8 {
    const c = &(g_cat orelse {
        out_len.* = 4;
        return "text";
    });
    const vt = c.simple_valuetype.get(code_ptr[0..code_len]) orelse "text";
    out_len.* = vt.len;
    return vt.ptr;
}

/// True when a rule reads the values of simple attribute `code` as a list. The
/// reader joins them with commas. A number has one value, but a radio calling-in
/// point can have two directions.
fn tgc_simple_is_list(code_ptr: [*]const u8, code_len: usize) callconv(.c) bool {
    var len: usize = 0;
    const vt = tgc_simple_valuetype(code_ptr, code_len, &len)[0..len];
    return std.mem.eql(u8, vt, "enumeration") or std.mem.eql(u8, vt, "integer") or
        std.mem.eql(u8, code_ptr[0..code_len], repeated_number);
}
const repeated_number = "orientationValue";

test "one number of the catalogue has more than one value" {
    ensureLoaded();
    const c = &g_cat.?;
    var it = c.simple_valuetype.iterator();
    while (it.next()) |e| if (std.mem.eql(u8, e.value_ptr.*, "real"))
        try std.testing.expectEqual(std.mem.eql(u8, e.key_ptr.*, repeated_number), isRepeated(e.key_ptr.*));
}

test "catalogue loads + resolves aliases + bindings" {
    try std.testing.expect(tgc_loaded());
    try std.testing.expect(tgc_feature_count() > 100);
    try std.testing.expectEqualStrings("DepthArea", resolveFeature("DEPARE").?);
    try std.testing.expectEqualStrings("depthRangeMinimumValue", resolveAttr("DRVAL1").?);
    try std.testing.expect(isComplex("featureName"));
    // DepthArea binds depthRangeMinimumValue.
    var found = false;
    const c = &g_cat.?;
    for (c.feature_bindings.get("DepthArea").?) |b| {
        if (std.mem.eql(u8, b.ref, "depthRangeMinimumValue")) found = true;
    }
    try std.testing.expect(found);
}

test "role + association code lists load from the catalogue" {
    try std.testing.expect(tgc_loaded());
    // 14 roles, 18 feature-associations, 3 information-associations (FeatureCatalogue.xml).
    try std.testing.expectEqual(@as(usize, 14), tgc_role_count());
    try std.testing.expectEqual(@as(usize, 18), tgc_feature_assoc_count());
    try std.testing.expectEqual(@as(usize, 3), tgc_info_assoc_count());
    // StructureEquipment (DistanceMark) is present among the feature associations.
    var found = false;
    var i: usize = 0;
    while (i < tgc_feature_assoc_count()) : (i += 1) {
        var len: usize = 0;
        const c = tgc_feature_assoc_code(i, &len);
        if (std.mem.eql(u8, c[0..len], "StructureEquipment")) found = true;
    }
    try std.testing.expect(found);
}

test "permitted enumerate values load from the FC binding lists" {
    // CableArea restricts categoryOfCable to {1,10} (S-101 2.1.0).
    const cbl = permittedValues("CableArea", "categoryOfCable").?;
    try std.testing.expectEqualSlices(i64, &.{ 1, 10 }, cbl);
    // UnderwaterAwashRock restricts status to {18} only.
    try std.testing.expectEqualSlices(i64, &.{18}, permittedValues("UnderwaterAwashRock", "status").?);
    // An unrestricted (class, attr) pair returns null (no filtering).
    try std.testing.expect(permittedValues("DepthArea", "depthRangeMinimumValue") == null);
}

// The C of the embedded Lua (lua_shim.c) calls these. They are hidden, so a
// shared library exports only the API of include/tile57.h (tile57#94).
comptime {
    for ([_][]const u8{
        "tgc_loaded",
        "tgc_feature_count",
        "tgc_feature_code",
        "tgc_simple_count",
        "tgc_simple_code",
        "tgc_complex_count",
        "tgc_complex_code",
        "tgc_info_count",
        "tgc_info_code",
        "tgc_role_count",
        "tgc_role_code",
        "tgc_feature_assoc_count",
        "tgc_feature_assoc_code",
        "tgc_info_assoc_count",
        "tgc_info_assoc_code",
        "tgc_info_binding_count",
        "tgc_feature_binding_count",
        "tgc_complex_binding_count",
        "tgc_binding",
        "tgc_simple_valuetype",
        "tgc_simple_is_list",
    }) |name| @export(&@field(@This(), name), .{ .name = name, .visibility = .hidden });
}

/// Fails one allocation and gives all others, so that a step that goes on without its
/// memory comes to the end of the work.
const FailsOnce = struct {
    in: std.mem.Allocator,
    at: usize,
    count: usize = 0,

    fn allocator(self: *FailsOnce) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = std.mem.Allocator.noResize, .remap = std.mem.Allocator.noRemap, .free = std.mem.Allocator.noFree } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const self: *FailsOnce = @ptrCast(@alignCast(ctx));
        defer self.count += 1;
        return if (self.count == self.at) null else self.in.rawAlloc(len, alignment, ret);
    }
};

test "a catalogue that had too little memory is an error, and never a part of it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var all: FailsOnce = .{ .in = arena.allocator(), .at = std.math.maxInt(usize) };
    _ = try load(all.allocator());
    try std.testing.expect(all.count > 1000);
    var n: usize = 0;
    while (n < all.count) : (n += 1) {
        _ = arena.reset(.retain_capacity);
        var once: FailsOnce = .{ .in = arena.allocator(), .at = n };
        if (load(once.allocator())) |_| return error.CatalogueWithAHole else |e| try std.testing.expectEqual(error.OutOfMemory, e);
    }
}
