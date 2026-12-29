//! Small made-up charts with updates, in both formats, for the tests of each
//! layer. A chart is one square of water with its coverage. Update N adds one
//! obstruction with a depth of N metres, so a test can see from the
//! obstructions which updates are in a chart.

const std = @import("std");
const Allocator = std.mem.Allocator;
const s57 = @import("s57");
const iso = s57.iso8211;

const west = -76.5;
const east = -76.4;
const south = 38.9;
const north = 39.0;

/// The position of the obstruction of update `n`.
pub fn obstruction(n: u32) struct { lon: f64, lat: f64 } {
    return .{ .lon = west + 0.02 * @as(f64, @floatFromInt(n)), .lat = 38.95 };
}

pub const Id = struct {
    /// The name with no extension.
    stem: []const u8 = "TS5TEST1",
    edition: []const u8 = "2",
    /// The update number: 0 for a base, or the last update of a re-issued base.
    update: u32 = 0,
    /// The issue date of an update, YYYYMMDD. A base has 20261221.
    date: []const u8 = "20261222",
    /// The text file that an update names: TXTDSC of its obstruction, or
    /// fileReference of an information record in S-101.
    note: []const u8 = "",
};

fn le(comptime T: type, v: T) [@sizeOf(T)]u8 {
    var b: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &b, v, .little);
    return b;
}

fn e7(v: f64) [4]u8 {
    return le(i32, @intFromFloat(@round(v * 1e7)));
}

fn ddr(a: Allocator, out: *std.ArrayList(u8), tag: []const u8) !void {
    try iso.writeRecord(a, out, 'L', &.{.{ .tag = tag, .data = "0000;&   " }});
}

/// An S-57 base chart. `water` false leaves the depth area out: a chart with
/// its coverage only.
pub fn s57Base(a: Allocator, id: Id, water: bool) ![]u8 {
    var updn: [10]u8 = undefined;
    const dsnm = try std.fmt.allocPrint(a, "{s}.000", .{id.stem});
    defer a.free(dsnm);
    var b = try s57.write.Builder.init(a, .{
        .dsnm = dsnm,
        .edtn = id.edition,
        .updn = try std.fmt.bufPrint(&updn, "{d}", .{id.update}),
        .isdt = "20261221",
        .params = .{ .cscl = 12000 },
    });
    defer b.deinit();
    const ring = [_]s57.write.Point{
        .{ .lon = west, .lat = south }, .{ .lon = east, .lat = south }, .{ .lon = east, .lat = north },
        .{ .lon = west, .lat = north }, .{ .lon = west, .lat = south },
    };
    _ = try b.area(try b.objectCode("M_COVR"), &.{&ring}, &.{.{ .code = try b.attributeCode("CATCOV"), .value = "1" }});
    if (water) _ = try b.area(try b.objectCode("DEPARE"), &.{&ring}, &.{
        .{ .code = s57.ATTR_DRVAL1, .value = "20" }, .{ .code = s57.ATTR_DRVAL2, .value = "30" },
    });
    return b.write(a, null);
}

/// A CATALOG.031 that gives the CRC of one file.
pub fn catalog(a: Allocator, path: []const u8, crc: u32) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try ddr(a, &out, "CATD");
    const field = try std.fmt.allocPrint(a, "CD00001{s}\x1f\x1f\x1fBIN\x1f\x1f\x1f\x1f{X:0>8}\x1f", .{ path, crc });
    defer a.free(field);
    try iso.writeRecord(a, &out, 'D', &.{.{ .tag = "CATD", .data = field }});
    return out.toOwnedSlice(a);
}

pub const Body = enum {
    /// One new obstruction.
    adds,
    /// A change of a record that the chart does not have.
    damaged,
    /// Only the DSID, as a cancellation has.
    none,
};

fn s57Dsid(a: Allocator, out: *std.ArrayList(u8), id: Id, profile: u8) !void {
    var d = std.ArrayList(u8).empty;
    defer d.deinit(a);
    try d.appendSlice(a, &.{ 10, 1, 0, 0, 0, profile, 5 });
    try d.print(a, "{s}.{d:0>3}\x1f{s}\x1f{d}\x1f        {s}", .{ id.stem, if (profile == 2) id.update else 0, id.edition, id.update, id.date });
    try d.appendSlice(a, "03.1" ++ .{1} ++ "\x1f" ++ "2.0\x1f" ++ .{profile} ++ le(u16, 550) ++ "\x1f");
    try iso.writeRecord(a, out, 'D', &.{.{ .tag = "DSID", .data = d.items }});
}

/// Update `id.update` of an S-57 chart.
pub fn s57Update(a: Allocator, id: Id, body: Body) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(a);
    try ddr(a, &out, "0000");
    try s57Dsid(a, &out, id, 2);
    if (body == .none) return out.toOwnedSlice(a);
    const rcid = le(u32, 9000 + id.update);
    const ruin: u8 = if (body == .damaged) 3 else 1;
    const frid = [_]u8{100} ++ rcid ++ .{ 1, 2, 86, 0, 1, 0, ruin }; // OBSTRN
    if (body == .adds) {
        const at = obstruction(id.update);
        const vrid = [_]u8{s57.RCNM_VI} ++ rcid ++ .{ 1, 0, 1 };
        const sg2d = e7(at.lat) ++ e7(at.lon);
        try iso.writeRecord(a, &out, 'D', &.{ .{ .tag = "VRID", .data = &vrid }, .{ .tag = "SG2D", .data = &sg2d } });
    }
    const foid = le(u16, 550) ++ rcid ++ le(u16, 1);
    const fspt = [_]u8{s57.RCNM_VI} ++ rcid ++ .{ 255, 255, 255 };
    var attf = std.ArrayList(u8).empty;
    defer attf.deinit(a);
    try attf.appendSlice(a, &le(u16, s57.ATTR_VALSOU));
    try attf.print(a, "{d}\x1f", .{id.update});
    if (id.note.len > 0) {
        try attf.appendSlice(a, &le(u16, s57.ATTR_TXTDSC));
        try attf.print(a, "{s}\x1f", .{id.note});
    }
    try attf.appendSlice(a, &(le(u16, 187) ++ "3\x1f".*)); // WATLEV
    try iso.writeRecord(a, &out, 'D', &.{
        .{ .tag = "FRID", .data = &frid },      .{ .tag = "FOID", .data = &foid },
        .{ .tag = "ATTF", .data = attf.items }, .{ .tag = "FSPT", .data = &fspt },
    });
    return out.toOwnedSlice(a);
}

/// An S-57 base with a DSID and no other record.
pub fn s57Empty(a: Allocator, id: Id) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(a);
    try ddr(a, &out, "0000");
    try s57Dsid(a, &out, id, 1);
    return out.toOwnedSlice(a);
}

fn table(comptime names: []const []const u8) []const u8 {
    comptime {
        var s: []const u8 = "";
        for (names, 1..) |n, i| s = s ++ n ++ .{ 0x1f, i, 0 };
        return s;
    }
}

const classes = table(&.{ "DataCoverage", "DepthArea", "Obstruction", "Wreck", "UnderwaterAwashRock", "Pile" });
const attributes = table(&.{ "optimumDisplayScale", "depthRangeMinimumValue", "depthRangeMaximumValue", "valueOfSounding", "waterLevelEffect", "fileReference", "categoryOfWreck", "surroundingDepth", "scaleMinimum" });
const informations = table(&.{"NauticalInformation"});

fn s101Dsid(a: Allocator, out: *std.ArrayList(u8), id: Id, n: u32, counts: [7]u32) !void {
    var d = std.ArrayList(u8).empty;
    defer d.deinit(a);
    try d.appendSlice(a, &.{ 10, 1, 0, 0, 0 });
    try d.print(a, "S-100 Part 10a\x1f5.2\x1fINT.IHO.S-101.2.1\x1f2.1\x1f{d}\x1f{s}.{d:0>3}\x1f\x1f{s}EN\x1f\x1f{s}\x1f", .{ @as(u8, if (n > 0) 2 else 1), id.stem, n, if (n > 0) id.date else "20261221", id.edition });
    var s: [64]u8 = @splat(0);
    // The updates of S-164 have another factor for the depths than their base.
    for ([3]u32{ 10_000_000, 10_000_000, if (n > 0) 100 else 10 }, 0..) |v, i| s[24 + 4 * i ..][0..4].* = le(u32, v);
    for (counts, 0..) |v, i| s[36 + 4 * i ..][0..4].* = le(u32, v);
    try iso.writeRecord(a, out, 'D', &.{
        .{ .tag = "DSID", .data = d.items },      .{ .tag = "DSSI", .data = &s },
        .{ .tag = "ATCS", .data = attributes },   .{ .tag = "FTCS", .data = classes },
        .{ .tag = "ITCS", .data = informations },
    });
}

fn s101Feature(a: Allocator, out: *std.ArrayList(u8), rcid: u32, class: u16, spatial: u8, spatial_id: u32, attrs: []const struct { u16, []const u8 }) !void {
    var at = std.ArrayList(u8).empty;
    defer at.deinit(a);
    for (attrs) |v| {
        try at.appendSlice(a, &(le(u16, v[0]) ++ le(u16, 1) ++ le(u16, 0) ++ .{1}));
        try at.appendSlice(a, v[1]);
        try at.append(a, 0x1f);
    }
    const frid = [_]u8{100} ++ le(u32, rcid) ++ le(u16, class) ++ le(u16, 1) ++ .{1};
    const foid = le(u16, 550) ++ le(u32, rcid) ++ le(u16, 1);
    const spas = [_]u8{spatial} ++ le(u32, spatial_id) ++ .{1} ++ le(u32, 0) ++ le(u32, 0) ++ .{1};
    try iso.writeRecord(a, out, 'D', &.{
        .{ .tag = "FRID", .data = &frid },    .{ .tag = "FOID", .data = &foid },
        .{ .tag = "ATTR", .data = at.items }, .{ .tag = "SPAS", .data = &spas },
    });
}

/// A native S-101 base chart: the same water as `s57Base`. `id.edition` is the
/// text of DSED: "2.0", or "2.3" for a base re-issued at update 3.
pub fn s101Base(a: Allocator, id: Id) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(a);
    try ddr(a, &out, "FTCS");
    try s101Dsid(a, &out, id, 0, .{ 0, 1, 0, 1, 0, 1, 2 });
    const corner = e7(south) ++ e7(west);
    try iso.writeRecord(a, &out, 'D', &.{ .{ .tag = "PRID", .data = &.{ 110, 1, 0, 0, 0, 1, 0, 1 } }, .{ .tag = "C2IT", .data = &corner } });
    const line = e7(south) ++ e7(east) ++ e7(north) ++ e7(east) ++ e7(north) ++ e7(west);
    try iso.writeRecord(a, &out, 'D', &.{
        .{ .tag = "CRID", .data = &.{ 120, 1, 0, 0, 0, 1, 0, 1 } },
        .{ .tag = "PTAS", .data = &.{ 110, 1, 0, 0, 0, 1, 110, 1, 0, 0, 0, 2 } },
        .{ .tag = "C2IL", .data = &line },
    });
    try iso.writeRecord(a, &out, 'D', &.{
        .{ .tag = "SRID", .data = &.{ 130, 1, 0, 0, 0, 1, 0, 1 } },
        .{ .tag = "RIAS", .data = &.{ 120, 1, 0, 0, 0, 1, 1, 1 } },
    });
    try s101Feature(a, &out, 1, 1, 130, 1, &.{.{ 1, "12000" }});
    try s101Feature(a, &out, 2, 2, 130, 1, &.{ .{ 2, "20" }, .{ 3, "30" } });
    return out.toOwnedSlice(a);
}

/// A danger at a point of a native chart: the code of its class in `classes`, and its
/// attributes by their code in `attributes`.
pub const Danger = struct {
    class: Class,
    /// Empty when the chart does not say it, as `category`
    water_level: []const u8 = "",
    category: []const u8 = "",
    surrounding: []const u8 = "20",

    pub const Class = enum(u16) { obstruction = 3, wreck = 4, rock = 5 };
};

/// The base chart with dangers of which it gives no depth. Number n, from 0, lies at
/// `obstruction(n)`.
pub fn s101Dangers(a: Allocator, dangers: []const Danger) ![]u8 {
    const base = try s101Base(a, .{ .edition = "2.0" });
    defer a.free(base);
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(a);
    try out.appendSlice(a, base);
    for (dangers, 0..) |d, i| {
        const n: u32 = @intCast(i);
        const at = obstruction(n);
        const prid = [_]u8{110} ++ le(u32, 9000 + n) ++ .{ 1, 0, 1 };
        try iso.writeRecord(a, &out, 'D', &.{ .{ .tag = "PRID", .data = &prid }, .{ .tag = "C2IT", .data = &(e7(at.lat) ++ e7(at.lon)) } });
        // A blank value of an attribute means "absent".
        try s101Feature(a, &out, 9000 + n, @backingInt(d.class), 110, 9000 + n, &.{
            .{ 5, d.water_level }, .{ 7, d.category }, .{ 8, d.surrounding },
        });
    }
    return out.toOwnedSlice(a);
}

/// The base chart with a pile at `obstruction(0)` that shows down to the scale
/// `scale_minimum`. A pile has no S-57 code in a native chart.
pub fn s101Pile(a: Allocator, scale_minimum: []const u8) ![]u8 {
    const base = try s101Base(a, .{ .edition = "2.0" });
    defer a.free(base);
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(a);
    try out.appendSlice(a, base);
    const at = obstruction(0);
    const prid = [_]u8{110} ++ le(u32, 9000) ++ .{ 1, 0, 1 };
    try iso.writeRecord(a, &out, 'D', &.{ .{ .tag = "PRID", .data = &prid }, .{ .tag = "C2IT", .data = &(e7(at.lat) ++ e7(at.lon)) } });
    try s101Feature(a, &out, 9000, 6, 110, 9000, &.{.{ 9, scale_minimum }});
    return out.toOwnedSlice(a);
}

/// The base chart with an area whose surface has `rings` rings. Each ring is one composite
/// of 160 times one curve with 120 points, so few bytes ask for many points.
pub fn s101Repeated(a: Allocator, rings: usize) ![]u8 {
    const base = try s101Base(a, .{ .edition = "2.0" });
    defer a.free(base);
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(a);
    try out.appendSlice(a, base);
    var line: [120][8]u8 = undefined;
    for (&line, 0..) |*p, i| p.* = e7(south + 0.0005 * @as(f64, @floatFromInt(i))) ++ e7(east);
    const curve = [_]u8{120} ++ le(u32, 500);
    try iso.writeRecord(a, &out, 'D', &.{ .{ .tag = "CRID", .data = &(curve ++ .{ 1, 0, 1 }) }, .{ .tag = "C2IL", .data = @ptrCast(&line) } });
    const members: [160][6]u8 = @splat(curve ++ .{1});
    const composite = [_]u8{125} ++ le(u32, 501);
    try iso.writeRecord(a, &out, 'D', &.{ .{ .tag = "CCID", .data = &(composite ++ .{ 1, 0, 1 }) }, .{ .tag = "CUCO", .data = @ptrCast(&members) } });
    const ring: [120][8]u8 = @splat(composite ++ .{ 1, 1, 1 });
    try iso.writeRecord(a, &out, 'D', &.{ .{ .tag = "SRID", .data = &([_]u8{130} ++ le(u32, 502) ++ .{ 1, 0, 1 }) }, .{ .tag = "RIAS", .data = @ptrCast(ring[0..rings]) } });
    try s101Feature(a, &out, 9000, 2, 130, 502, &.{});
    return out.toOwnedSlice(a);
}

/// Update `id.update` of a native chart.
pub fn s101Update(a: Allocator, id: Id, body: Body) ![]u8 {
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(a);
    try ddr(a, &out, "FTCS");
    try s101Dsid(a, &out, id, id.update, @splat(0));
    if (body == .none) return out.toOwnedSlice(a);
    if (body == .damaged) {
        try iso.writeRecord(a, &out, 'D', &.{.{ .tag = "FRID", .data = "" }});
        // A record with a length past the end of the file.
        try out.appendSlice(a, "09999 D     00035   3404FRID0040000\x1e");
        return out.toOwnedSlice(a);
    }
    if (id.note.len > 0) {
        const irid = [_]u8{150} ++ le(u32, 9000 + id.update) ++ .{ 1, 0, 1, 0, 1 };
        const attr = try std.mem.concat(a, u8, &.{ &.{ 6, 0, 1, 0, 0, 0, 1 }, id.note, "\x1f" });
        defer a.free(attr);
        try iso.writeRecord(a, &out, 'D', &.{ .{ .tag = "IRID", .data = &irid }, .{ .tag = "ATTR", .data = attr } });
    }
    const at = obstruction(id.update);
    const place = e7(at.lat) ++ e7(at.lon);
    const prid = [_]u8{110} ++ le(u32, 9000 + id.update) ++ .{ 1, 0, 1 };
    try iso.writeRecord(a, &out, 'D', &.{ .{ .tag = "PRID", .data = &prid }, .{ .tag = "C2IT", .data = &place } });
    var depth: [10]u8 = undefined;
    try s101Feature(a, &out, 9000 + id.update, 3, 110, 9000 + id.update, &.{
        .{ 4, try std.fmt.bufPrint(&depth, "{d}", .{id.update}) }, .{ 5, "3" },
    });
    return out.toOwnedSlice(a);
}

pub const File = struct { name: []const u8, data: []const u8 };

/// Writes files into the folder `dir`, which must be there.
pub fn write(io: std.Io, dir: std.Io.Dir, files: []const File) !void {
    for (files) |f| try dir.writeFile(io, .{ .sub_path = f.name, .data = f.data });
}
