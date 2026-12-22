//! The cell description: a small chart in JSON, and the writer of its
//! base cell (.000).
//!
//! A description names the chart, its compilation scale, its features in
//! file order, and the relations between them:
//!
//!     {"description":1,"name":"TS5BUOY1","scale":12000,
//!      "features":[{"id":"b7","class":"BOYLAT","prim":"point",
//!                   "geometry":[[-76.49,38.905]],"attrs":{"BOYSHP":"2"}},
//!                  {"id":"l7","class":"LIGHTS","prim":"point",
//!                   "geometry":[[-76.49,38.905]],"attrs":{"COLOUR":"4"}}],
//!      "relations":[{"master":"b7","slave":"l7"}]}
//!
//! 1. `description` is the version of the format: 1.
//! 2. `name` is 8 characters of A-Z and 0-9. The third character, when it
//!    is 1 to 6, is the navigational purpose (INTU), as in an ENC name.
//! 3. `id` is unique in the chart. `class` and the `attrs` keys are S-57
//!    acronyms. Each attribute value is text in the S-57 encoding: a list
//!    is "1,3".
//! 4. `prim` is point, line, area, soundings, or none. The geometry of a
//!    point is a list of one [lon,lat]. A line has 2 or more points. An area
//!    is a list of closed rings, the outer ring first. Soundings are
//!    [lon,lat,depth] in metres, for the class SOUNDG. A feature with no
//!    geometry has [].
//! 5. Coordinates are degrees, WGS 84.
//! 6. A relation puts a feature pointer (FFPT) on the master that points
//!    at the slave, with RIND slave. NOAA cells link an aid to navigation to
//!    its light and its topmark in this form. A feature cannot be its own
//!    slave.

const std = @import("std");
const Allocator = std.mem.Allocator;
const jsonlimit = @import("jsonlimit");
const writer = @import("write.zig");
const s57 = @import("s57.zig");

const Builder = writer.Builder;
const Detail = writer.Detail;
const Point = writer.Point;

/// The object class code of SOUNDG.
const objl_soundg: u16 = 129;

/// The version of the description format that `Description.parse` reads.
pub const version = 1;

/// The errors of a description that does not have the form of the format.
pub const ParseError = error{
    BadDescription,
    UnknownDescriptionVersion,
    BadName,
    DuplicateId,
    UnknownPrimitive,
    BadGeometry,
    UnknownRelationId,
    SelfRelation,
};

pub const Prim = enum { point, line, area, soundings, none };

/// The geometry of a feature, by primitive.
pub const Geometry = union(Prim) {
    point: Point,
    line: []const Point,
    /// The closed rings, the outer ring first.
    area: []const []const Point,
    /// [lon, lat, depth in metres] for each sounding.
    soundings: []const [3]f64,
    none,
};

/// One attribute by its S-57 acronym, with its value as text.
pub const Attr = struct { acronym: []const u8, value: []const u8 };

pub const Feature = struct {
    id: []const u8,
    class: []const u8,
    geometry: Geometry,
    attrs: []const Attr,

    pub fn prim(self: Feature) Prim {
        return self.geometry;
    }
};

/// A master and its slave, by feature id.
pub const Relation = struct { master: []const u8, slave: []const u8 };

pub const Description = struct {
    name: []const u8,
    scale: u32,
    features: []const Feature,
    relations: []const Relation,

    /// Parse a description. The result is in `arena` and does not refer to
    /// `json_text`. On an error, `detail` (when given) names the fault.
    pub fn parse(arena: Allocator, json_text: []const u8, detail: ?*Detail) !Description {
        jsonlimit.checkLimit(json_text, 16 << 20) catch |e|
            return fail(detail, "description: {s}", .{@errorName(e)}, error.BadDescription);
        const root = std.json.parseFromSliceLeaky(std.json.Value, arena, json_text, .{ .allocate = .alloc_always }) catch |e|
            return fail(detail, "description: not JSON ({s})", .{@errorName(e)}, error.BadDescription);
        const top = try object(root, detail, "description");
        try onlyKeys(top, &.{ "description", "name", "scale", "features", "relations" }, detail, "description");

        const v = top.get("description") orelse return fail(detail, "description: no version", .{}, error.UnknownDescriptionVersion);
        if (v != .integer or v.integer != version)
            return fail(detail, "description: unknown version, the writer reads version {d}", .{version}, error.UnknownDescriptionVersion);

        const name = try string(top.get("name"), detail, "description: name");
        if (name.len != 8) return fail(detail, "bad name \"{s}\": 8 characters of A-Z 0-9", .{name}, error.BadName);
        for (name) |c| if (!(std.ascii.isUpper(c) or std.ascii.isDigit(c)))
            return fail(detail, "bad name \"{s}\": 8 characters of A-Z 0-9", .{name}, error.BadName);

        const sv = top.get("scale") orelse return fail(detail, "description: no scale", .{}, error.BadDescription);
        if (sv != .integer or sv.integer < 1 or sv.integer > std.math.maxInt(i32))
            return fail(detail, "description: the scale is not a positive integer", .{}, error.BadDescription);

        const fv = top.get("features") orelse return fail(detail, "description: no features", .{}, error.BadDescription);
        if (fv != .array) return fail(detail, "description: features is not a list", .{}, error.BadDescription);
        const features = try arena.alloc(Feature, fv.array.items.len);
        var ids = std.StringHashMapUnmanaged(void){};
        for (fv.array.items, features, 1..) |item, *f, n| {
            const o = try object(item, detail, "feature");
            try onlyKeys(o, &.{ "id", "class", "prim", "geometry", "attrs" }, detail, "feature");
            const id = try string(o.get("id"), detail, "feature: id");
            if (id.len == 0) return fail(detail, "feature {d}: empty id", .{n}, error.BadDescription);
            if ((try ids.getOrPut(arena, id)).found_existing) return fail(detail, "feature {s}: two features with this id", .{id}, error.DuplicateId);
            const class = try string(o.get("class"), detail, "feature: class");
            const prim_text = try string(o.get("prim"), detail, "feature: prim");
            const p = std.meta.stringToEnum(Prim, prim_text) orelse
                return fail(detail, "feature {s}: unknown primitive \"{s}\"", .{ id, prim_text }, error.UnknownPrimitive);
            const g = o.get("geometry") orelse return fail(detail, "feature {s}: no geometry", .{id}, error.BadGeometry);
            var attrs = std.ArrayList(Attr).empty;
            if (o.get("attrs")) |av| {
                if (av != .object) return fail(detail, "feature {s}: attrs is not an object", .{id}, error.BadDescription);
                var it = av.object.iterator();
                while (it.next()) |e| {
                    if (e.value_ptr.* != .string) return fail(detail, "feature {s}: the value of {s} is not text", .{ id, e.key_ptr.* }, error.BadDescription);
                    try attrs.append(arena, .{ .acronym = e.key_ptr.*, .value = e.value_ptr.string });
                }
            }
            const geom = try geometry(arena, p, g) orelse
                return fail(detail, "feature {s}: bad geometry for the primitive {s}", .{ id, prim_text }, error.BadGeometry);
            f.* = .{ .id = id, .class = class, .geometry = geom, .attrs = attrs.items };
        }

        var relations = std.ArrayList(Relation).empty;
        if (top.get("relations")) |rv| {
            if (rv != .array) return fail(detail, "description: relations is not a list", .{}, error.BadDescription);
            for (rv.array.items, 1..) |item, n| {
                const o = try object(item, detail, "relation");
                try onlyKeys(o, &.{ "master", "slave" }, detail, "relation");
                const r: Relation = .{
                    .master = try string(o.get("master"), detail, "relation: master"),
                    .slave = try string(o.get("slave"), detail, "relation: slave"),
                };
                for ([_][]const u8{ r.master, r.slave }) |id| if (!ids.contains(id))
                    return fail(detail, "relation {d}: no feature \"{s}\"", .{ n, id }, error.UnknownRelationId);
                if (std.mem.eql(u8, r.master, r.slave))
                    return fail(detail, "relation {d}: a feature cannot be its own slave", .{n}, error.SelfRelation);
                try relations.append(arena, r);
            }
        }
        return .{ .name = name, .scale = @intCast(sv.integer), .features = features, .relations = relations.items };
    }

    /// A Builder with the features and the relations of the description.
    /// The caller deinits it. On an error, `detail` (when given) names the
    /// feature by its id.
    pub fn builder(self: Description, gpa: Allocator, detail: ?*Detail) !Builder {
        var b = try Builder.init(gpa, .{
            .dsnm = "",
            .intu = if (self.name.len == 8 and self.name[2] >= '1' and self.name[2] <= '6') self.name[2] - '0' else 5,
            .params = .{ .cscl = @intCast(self.scale) },
        });
        errdefer b.deinit();
        const a = b.arena.allocator();
        b.dataset.dsnm = try std.fmt.allocPrint(a, "{s}.000", .{self.name});

        var rcids = std.StringHashMapUnmanaged(u32){};
        var attrs = std.ArrayList(writer.Attr).empty;
        for (self.features) |f| {
            const objl = b.objectCode(f.class) catch
                return fail(detail, "feature {s}: unknown object class \"{s}\"", .{ f.id, f.class }, error.UnknownObjectClass);
            attrs.clearRetainingCapacity();
            for (f.attrs) |at| {
                const code = b.attributeCode(at.acronym) catch
                    return fail(detail, "feature {s}: unknown attribute \"{s}\"", .{ f.id, at.acronym }, error.UnknownAttribute);
                if (std.mem.indexOfAny(u8, at.value, &.{ s57.iso8211.UT, s57.iso8211.FT }) != null or !std.unicode.utf8ValidateSlice(at.value))
                    return fail(detail, "feature {s}: bad value of attribute {s}", .{ f.id, at.acronym }, error.BadAttributeValue);
                try attrs.append(a, .{ .code = code, .value = at.value });
            }
            const rcid = switch (f.geometry) {
                .point => |p| b.point(objl, p, attrs.items),
                .line => |pts| b.line(objl, pts, attrs.items),
                .area => |rings| b.area(objl, rings, attrs.items),
                .soundings => |s| if (objl == objl_soundg)
                    b.soundings(s, attrs.items)
                else
                    return fail(detail, "feature {s}: soundings are for the class SOUNDG", .{f.id}, error.BadPrimitive),
                .none => b.noGeometry(objl, attrs.items),
            } catch |e| return switch (e) {
                error.OpenRing => fail(detail, "feature {s}: a ring is not closed", .{f.id}, e),
                error.CoordinateRange => fail(detail, "feature {s}: a coordinate is out of range", .{f.id}, e),
                error.NoPoints => fail(detail, "feature {s}: too few points", .{f.id}, e),
                else => e,
            };
            try rcids.put(a, f.id, rcid);
        }
        for (self.relations, 1..) |r, n| {
            const from = rcids.get(r.master) orelse return fail(detail, "relation {d}: no feature \"{s}\"", .{ n, r.master }, error.UnknownRelationId);
            const to = rcids.get(r.slave) orelse return fail(detail, "relation {d}: no feature \"{s}\"", .{ n, r.slave }, error.UnknownRelationId);
            b.relate(from, to, .slave) catch |e| return switch (e) {
                error.SelfRelation => fail(detail, "relation {d}: a feature cannot be its own slave", .{n}, e),
                else => e,
            };
        }
        return b;
    }

    /// The bytes of the base cell (.000). The caller owns them.
    pub fn write(self: Description, gpa: Allocator, detail: ?*Detail) ![]u8 {
        var b = try self.builder(gpa, detail);
        defer b.deinit();
        return b.write(gpa, detail);
    }
};

/// Set the text of `detail`, cut to its buffer, and give `e`.
fn fail(detail: ?*Detail, comptime fmt: []const u8, args: anytype, e: anytype) @TypeOf(e) {
    if (detail) |d| {
        var wr = std.Io.Writer.fixed(&d.buf);
        wr.print(fmt, args) catch {};
        d.text = wr.buffered();
    }
    return e;
}

fn object(v: std.json.Value, detail: ?*Detail, what: []const u8) ParseError!std.json.ObjectMap {
    if (v != .object) return fail(detail, "{s}: not an object", .{what}, error.BadDescription);
    return v.object;
}

fn onlyKeys(o: std.json.ObjectMap, keys: []const []const u8, detail: ?*Detail, what: []const u8) ParseError!void {
    var it = o.iterator();
    next: while (it.next()) |e| {
        for (keys) |k| if (std.mem.eql(u8, k, e.key_ptr.*)) continue :next;
        return fail(detail, "{s}: unknown key \"{s}\"", .{ what, e.key_ptr.* }, error.BadDescription);
    }
}

fn string(v: ?std.json.Value, detail: ?*Detail, what: []const u8) ParseError![]const u8 {
    const x = v orelse return fail(detail, "{s} is missing", .{what}, error.BadDescription);
    if (x != .string) return fail(detail, "{s} is not text", .{what}, error.BadDescription);
    return x.string;
}

fn number(v: std.json.Value) ?f64 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => null,
    };
}

/// [lon, lat] or, with `n` 3, [lon, lat, depth].
fn coords(v: std.json.Value, comptime n: usize) ?[n]f64 {
    if (v != .array or v.array.items.len != n) return null;
    var out: [n]f64 = undefined;
    for (v.array.items, &out) |x, *o| o.* = number(x) orelse return null;
    return out;
}

fn points(a: Allocator, v: std.json.Value) !?[]Point {
    if (v != .array) return null;
    const out = try a.alloc(Point, v.array.items.len);
    for (v.array.items, out) |x, *p| {
        const c = coords(x, 2) orelse return null;
        p.* = .{ .lon = c[0], .lat = c[1] };
    }
    return out;
}

/// The geometry of primitive `p` from `v`, or null when `v` does not have
/// the form of `p`.
fn geometry(a: Allocator, p: Prim, v: std.json.Value) !?Geometry {
    if (v != .array) return null;
    switch (p) {
        .point => {
            const pts = try points(a, v) orelse return null;
            if (pts.len != 1) return null;
            return .{ .point = pts[0] };
        },
        .line => {
            const pts = try points(a, v) orelse return null;
            if (pts.len < 2) return null;
            return .{ .line = pts };
        },
        .area => {
            if (v.array.items.len == 0) return null;
            const rings = try a.alloc([]const Point, v.array.items.len);
            for (v.array.items, rings) |r, *ring| ring.* = try points(a, r) orelse return null;
            return .{ .area = rings };
        },
        .soundings => {
            if (v.array.items.len == 0) return null;
            const s = try a.alloc([3]f64, v.array.items.len);
            for (v.array.items, s) |x, *o| o.* = coords(x, 3) orelse return null;
            return .{ .soundings = s };
        },
        .none => return if (v.array.items.len == 0) .none else null,
    }
}

const example =
    \\{"description":1,"name":"TS5BUOY1","scale":12000,
    \\ "features":[
    \\  {"id":"d1","class":"DEPARE","prim":"area","geometry":[[[-76.5,38.9],[-76.48,38.9],[-76.48,38.92],[-76.5,38.9]],[[-76.484,38.902],[-76.482,38.902],[-76.482,38.904],[-76.484,38.904],[-76.484,38.902]]],"attrs":{"DRVAL1":"3","DRVAL2":"5"}},
    \\  {"id":"b7","class":"BOYLAT","prim":"point","geometry":[[-76.49,38.905]],"attrs":{"BOYSHP":"2","COLOUR":"4","CATLAM":"2"}},
    \\  {"id":"t7","class":"TOPMAR","prim":"point","geometry":[[-76.49,38.905]],"attrs":{"TOPSHP":"2","COLOUR":"4"}},
    \\  {"id":"c1","class":"DEPCNT","prim":"line","geometry":[[-76.5,38.9],[-76.48,38.9]],"attrs":{"VALDCO":"5"}},
    \\  {"id":"s1","class":"SOUNDG","prim":"soundings","geometry":[[-76.49,38.91,4.2]],"attrs":{}}],
    \\ "relations":[{"master":"b7","slave":"t7"}]}
;

test "a description writes a cell with its features in order" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const d = try Description.parse(arena.allocator(), example, null);
    try std.testing.expectEqualStrings("TS5BUOY1", d.name);
    const bytes = try d.write(a, null);
    defer a.free(bytes);

    var c = try s57.parseCell(a, bytes);
    defer c.deinit();
    try std.testing.expectEqualStrings("TS5BUOY1.000", c.dsid.dsnm);
    try std.testing.expectEqual(@as(i32, 12000), c.params.cscl);
    try std.testing.expectEqual(@as(usize, 5), c.features.len);
    var codes = try writer.Codes.init(a);
    defer codes.deinit();
    const prims = [_]u8{ 3, 1, 1, 2, 1 };
    for (d.features, c.features, prims) |want, got, p| {
        try std.testing.expectEqualStrings(want.class, codes.objects.get(got.objl).?);
        try std.testing.expectEqual(p, got.prim);
        try std.testing.expectEqual(want.attrs.len, got.attrs.len);
        for (want.attrs) |at| try std.testing.expectEqualStrings(at.value, got.attr(codes.attributeCode(at.acronym).?).?);
    }
    // The area keeps its hole: an exterior ring and an interior ring.
    const area = c.features[0];
    try std.testing.expectEqual(@as(usize, 2), area.refs.len);
    try std.testing.expectEqual(@as(u8, 1), area.refs[0].usag);
    try std.testing.expectEqual(@as(u8, 2), area.refs[1].usag);
    // The buoy points at its topmark.
    try std.testing.expectEqual(@as(usize, 1), c.features[1].frefs.len);
    try std.testing.expectEqual(c.features[2].foid, c.features[1].frefs[0].lnam);
    try std.testing.expectEqual(@as(u8, 2), c.features[1].frefs[0].rind);
    // The sounding keeps its depth.
    const sv = c.vectors[c.vectors.len - 1];
    try std.testing.expectApproxEqAbs(@as(f64, 4.2), sv.soundings[0].depth, 0.1);
}

fn expectBad(want: anyerror, json: []const u8, text: []const u8) !void {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var d: Detail = .{};
    const got = if (Description.parse(arena.allocator(), json, &d)) |desc|
        if (desc.write(a, &d)) |bytes| {
            a.free(bytes);
            return error.TestExpectedError;
        } else |e| e
    else |e|
        e;
    try std.testing.expectEqual(want, got);
    try std.testing.expectEqualStrings(text, d.text);
}

test "each bad description gives its own error" {
    try expectBad(error.BadName,
        \\{"description":1,"name":"ts5buoy1","scale":12000,"features":[],"relations":[]}
    , "bad name \"ts5buoy1\": 8 characters of A-Z 0-9");
    try expectBad(error.DuplicateId,
        \\{"description":1,"name":"TS5BUOY1","scale":12000,"features":[
        \\{"id":"b7","class":"BOYLAT","prim":"point","geometry":[[-76.49,38.905]],"attrs":{}},
        \\{"id":"b7","class":"BOYLAT","prim":"point","geometry":[[-76.49,38.905]],"attrs":{}}],"relations":[]}
    , "feature b7: two features with this id");
    try expectBad(error.UnknownObjectClass,
        \\{"description":1,"name":"TS5BUOY1","scale":12000,"features":[
        \\{"id":"b7","class":"NOSUCH","prim":"point","geometry":[[-76.49,38.905]],"attrs":{}}],"relations":[]}
    , "feature b7: unknown object class \"NOSUCH\"");
    try expectBad(error.UnknownAttribute,
        \\{"description":1,"name":"TS5BUOY1","scale":12000,"features":[
        \\{"id":"b7","class":"BOYLAT","prim":"point","geometry":[[-76.49,38.905]],"attrs":{"NOSUCH":"1"}}],"relations":[]}
    , "feature b7: unknown attribute \"NOSUCH\"");
    try expectBad(error.OpenRing,
        \\{"description":1,"name":"TS5BUOY1","scale":12000,"features":[
        \\{"id":"d1","class":"DEPARE","prim":"area","geometry":[[[-76.5,38.9],[-76.48,38.9],[-76.48,38.92],[-76.5,38.91]]],"attrs":{}}],"relations":[]}
    , "feature d1: a ring is not closed");
    try expectBad(error.UnknownRelationId,
        \\{"description":1,"name":"TS5BUOY1","scale":12000,"features":[
        \\{"id":"b7","class":"BOYLAT","prim":"point","geometry":[[-76.49,38.905]],"attrs":{}}],"relations":[{"master":"b7","slave":"t7"}]}
    , "relation 1: no feature \"t7\"");
    try expectBad(error.SelfRelation,
        \\{"description":1,"name":"TS5BUOY1","scale":12000,"features":[
        \\{"id":"b7","class":"BOYLAT","prim":"point","geometry":[[-76.49,38.905]],"attrs":{}}],"relations":[{"master":"b7","slave":"b7"}]}
    , "relation 1: a feature cannot be its own slave");
    try expectBad(error.UnknownDescriptionVersion,
        \\{"description":2,"name":"TS5BUOY1","scale":12000,"features":[],"relations":[]}
    , "description: unknown version, the writer reads version 1");
    try expectBad(error.UnknownPrimitive,
        \\{"description":1,"name":"TS5BUOY1","scale":12000,"features":[
        \\{"id":"b7","class":"BOYLAT","prim":"blob","geometry":[[-76.49,38.905]],"attrs":{}}],"relations":[]}
    , "feature b7: unknown primitive \"blob\"");
    try expectBad(error.CoordinateRange,
        \\{"description":1,"name":"TS5BUOY1","scale":12000,"features":[
        \\{"id":"b7","class":"BOYLAT","prim":"point","geometry":[[-276.49,38.905]],"attrs":{}}],"relations":[]}
    , "feature b7: a coordinate is out of range");
    try expectBad(error.BadGeometry,
        \\{"description":1,"name":"TS5BUOY1","scale":12000,"features":[
        \\{"id":"c1","class":"DEPCNT","prim":"line","geometry":[[-76.49,38.905]],"attrs":{}}],"relations":[]}
    , "feature c1: bad geometry for the primitive line");
    try expectBad(error.BadDescription, "{\"description\":1,", "description: not JSON (UnexpectedEndOfInput)");
}

test "a description that is not parsed also refuses a feature as its own slave" {
    const a = std.testing.allocator;
    const d: Description = .{
        .name = "TS5BUOY1",
        .scale = 12000,
        .features = &.{
            .{ .id = "b7", .class = "BOYLAT", .geometry = .{ .point = .{ .lon = -76.49, .lat = 38.905 } }, .attrs = &.{} },
            .{ .id = "l7", .class = "LIGHTS", .geometry = .{ .point = .{ .lon = -76.49, .lat = 38.905 } }, .attrs = &.{} },
        },
        .relations = &.{ .{ .master = "b7", .slave = "l7" }, .{ .master = "l7", .slave = "l7" } },
    };
    var detail: Detail = .{};
    try std.testing.expectError(error.SelfRelation, d.write(a, &detail));
    try std.testing.expectEqualStrings("relation 2: a feature cannot be its own slave", detail.text);
}
