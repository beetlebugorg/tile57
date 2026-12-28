//! The points of S-65 Annex B, the guide that turns an S-57 chart into S-101. Each
//! test names its clause. The edition is 2.1.0.

const std = @import("std");
const s57 = @import("s57");
const adapter = @import("adapter.zig");

const t = std.testing;

const BOYINB: u16 = 15;
const BOYLAT: u16 = 17;
const DEPARE: u16 = 42;
const BOYSPP: u16 = 19;
const LITVES: u16 = 77;
const MORFAC: u16 = 84;
const PILPNT: u16 = 90;
const PIPSOL: u16 = 94;
const SBDARE: u16 = 121;
const TOPMAR: u16 = 144;
const UWTROC: u16 = 153;
const WRECKS: u16 = 159;

const CATMOR: u16 = 40;

const Object = struct { objl: u16, prim: u8 = 1, node: u32 = 1, attrs: []const s57.Attr = &.{} };

/// The S-101 features of a chart with `objects`. The node 1 is at 39°N 76.5°W, and
/// each next node is one degree farther north.
fn convert(a: std.mem.Allocator, objects: []const Object) ![]adapter.Adapted {
    const features = try a.alloc(s57.Feature, objects.len);
    const cell = try a.create(s57.Cell);
    cell.* = .{
        .params = .{},
        .vectors = &.{},
        .features = features,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(a),
    };
    for (objects, features, 1..) |o, *f, id| {
        const refs = try a.alloc(s57.SpatialRef, 1);
        refs[0] = .{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = o.node }, .ornt = 255 };
        f.* = .{ .rcnm = 100, .rcid = @intCast(id), .prim = o.prim, .objl = o.objl, .attrs = o.attrs, .refs = if (o.prim == 1) refs else &.{} };
        try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | o.node, s57.LonLat.init(-76.5, 38.0 + @as(f64, @floatFromInt(o.node))));
    }
    return adapter.adaptCell(a, cell);
}

const topmark_attrs = [_]s57.Attr{
    .{ .code = s57.ATTR_TOPSHP, .value = "24" },
    .{ .code = s57.ATTR_COLOUR, .value = "3" },
};

test "S-65 12.6: a topmark on a light vessel or a pile is a daymark" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_]u16{ LITVES, PILPNT }) |host| {
        const out = try convert(arena.allocator(), &.{
            .{ .objl = host },
            .{ .objl = TOPMAR, .attrs = &topmark_attrs },
            // The topmark of the buoy at the next place stays a part of the buoy.
            .{ .objl = BOYLAT, .node = 2 },
            .{ .objl = TOPMAR, .node = 2, .attrs = &topmark_attrs },
        });
        try t.expectEqual(3, out.len);
        try t.expectEqualStrings("Daymark", out[1].code);
        try t.expectEqualStrings("24", out[1].root.simpleValue("topmarkDaymarkShape").?);
        try t.expectEqualStrings("3", out[1].root.simpleValue("colour").?);
        try t.expectEqual(1, out[1].feature_index);
        try t.expectEqual(1, out[2].root.childCount("topmark"));
    }
}

test "S-65 4.6.7.1: a mooring buoy keeps its topmark" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const out = try convert(arena.allocator(), &.{
        .{ .objl = MORFAC, .attrs = &.{.{ .code = CATMOR, .value = "7" }} },
        .{ .objl = TOPMAR, .attrs = &topmark_attrs },
    });
    try t.expectEqual(1, out.len);
    try t.expectEqualStrings("MooringBuoy", out[0].code);
    try t.expectEqualStrings("24", out[0].root.resolve("topmark:1").?.simpleValue("topmarkDaymarkShape").?);
}

test "S-65 12.4.1: an installation buoy has no topmark" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const out = try convert(arena.allocator(), &.{
        .{ .objl = BOYINB },
        .{ .objl = TOPMAR, .attrs = &topmark_attrs },
    });
    try t.expectEqual(1, out.len);
    try t.expectEqual(0, out[0].root.childCount("topmark"));
}

test "S-65 11.6.1: the end of a pipe is an obstruction, and on land a landmark" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cell = try adapter.squaresCell(a, &.{
        .{ .objl = DEPARE, .x = 0, .y = 0, .size = 4 },
        .{ .objl = s57.OBJL_LNDARE, .x = 4, .y = 0, .size = 4 },
        .{ .objl = PIPSOL, .x = 2, .y = 2 },
        .{ .objl = PIPSOL, .x = 6, .y = 2 },
        // No area below it: the careful one of the two.
        .{ .objl = PIPSOL, .x = 20, .y = 20 },
    });
    const out = try adapter.adaptCell(a, &cell);
    try t.expectEqual(5, out.len);
    try t.expectEqualStrings("Obstruction", out[2].code);
    // Its depth is unknown, so it is a danger for each safety contour.
    try t.expect(try std.fmt.parseFloat(f64, out[2].root.simpleValue("defaultClearanceDepth").?) <= 0.1);
    try t.expectEqualStrings("Landmark", out[3].code);
    try t.expectEqualStrings("Obstruction", out[4].code);
}

test "S-65 12.4.1.1: the buoy at a new wreck has its class for each order of the colours" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_]struct { []const u8, []const u8 }{
        .{ "5,6", "EmergencyWreckMarkingBuoy" },
        .{ "6,5", "EmergencyWreckMarkingBuoy" },
        .{ "3,6", "SpecialPurposeGeneralBuoy" },
        .{ "5,6,5", "SpecialPurposeGeneralBuoy" },
    }) |c| {
        const out = try convert(arena.allocator(), &.{.{ .objl = BOYSPP, .attrs = &.{
            .{ .code = s57.ATTR_BOYSHP, .value = "4" },
            .{ .code = s57.ATTR_CATSPM, .value = "27" },
            .{ .code = s57.ATTR_COLPAT, .value = "2" },
            .{ .code = s57.ATTR_COLOUR, .value = c[0] },
        } }});
        try t.expectEqualStrings(c[1], out[0].code);
    }
}

test "S-65 6.2.1: a wreck has its depth, or its category when the depth is unknown" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const category: s57.Attr = .{ .code = s57.ATTR_CATWRK, .value = "3" };
    for ([_]struct { []const s57.Attr, ?[]const u8 }{
        .{ &.{ category, .{ .code = s57.ATTR_VALSOU, .value = "2.4" } }, null },
        .{ &.{category}, "3" },
        .{ &.{ category, .{ .code = s57.ATTR_VALSOU, .value = "" } }, "3" },
    }) |c| {
        const out = try convert(arena.allocator(), &.{.{ .objl = WRECKS, .attrs = c[0] }});
        try t.expectEqualDeep(c[1], out[0].root.simpleValue("categoryOfWreck"));
        try t.expectEqual(c[1] == null, out[0].root.simpleValue("valueOfSounding") != null);
    }
}

test "S-65 2.2.3.5: a depth that was swept by a wire or found by a laser keeps its method" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_][2][]const u8{ .{ "6", "18" }, .{ "7", "15" }, .{ "14", "17" } }) |c| {
        const out = try convert(arena.allocator(), &.{.{ .objl = UWTROC, .attrs = &.{
            .{ .code = s57.ATTR_VALSOU, .value = "2.4" },
            .{ .code = s57.ATTR_TECSOU, .value = c[0] },
        } }});
        try t.expectEqualStrings(c[1], out[0].root.simpleValue("techniqueOfVerticalMeasurement").?);
    }
}

test "S-65 7.1: a seabed keeps the layers below its surface" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const out = try convert(arena.allocator(), &.{.{ .objl = SBDARE, .attrs = &.{
        .{ .code = s57.ATTR_NATSUR, .value = "4,1/9" },
        .{ .code = s57.ATTR_NATQUA, .value = "1,/" },
    } }});
    // The nature, its term, and the layer.
    const rows = [_]struct { []const u8, ?[]const u8, []const u8 }{ .{ "4", "1", "0" }, .{ "1", null, "0" }, .{ "9", null, "1" } };
    try t.expectEqual(rows.len, out[0].root.childCount("surfaceCharacteristics"));
    for (rows, 1..) |r, i| {
        var path: [40]u8 = undefined;
        const c = out[0].root.resolve(try std.fmt.bufPrint(&path, "surfaceCharacteristics:{d}", .{i})).?;
        try t.expectEqualStrings(r[0], c.simpleValue("natureOfSurface").?);
        try t.expectEqualDeep(r[1], c.simpleValue("natureOfSurfaceQualifyingTerms"));
        try t.expectEqualStrings(r[2], c.simpleValue("underlyingLayer").?);
    }
}
test "S-65 7.1: a long list of natures ends, and a term is one of the ten" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var long: [2000]u8 = undefined;
    for (&long, 0..) |*c, i| c.* = if (i % 2 == 0) '4' else '/';
    var deep: [301]u8 = @splat('/');
    deep[300] = '4';
    const out = try convert(arena.allocator(), &.{
        .{ .objl = SBDARE, .attrs = &.{.{ .code = s57.ATTR_NATSUR, .value = &long }} },
        .{ .objl = SBDARE, .attrs = &.{.{ .code = s57.ATTR_NATSUR, .value = &deep }} },
        .{ .objl = SBDARE, .attrs = &.{ .{ .code = s57.ATTR_NATSUR, .value = "4,4,4" }, .{ .code = s57.ATTR_NATQUA, .value = "x,99,10" } } },
    });
    try t.expectEqual(32, out[0].root.childCount("surfaceCharacteristics"));
    try t.expectEqualStrings("300", out[1].root.resolve("surfaceCharacteristics:1").?.simpleValue("underlyingLayer").?);
    for ([_]?[]const u8{ null, null, "10" }, [_][]const u8{ "surfaceCharacteristics:1", "surfaceCharacteristics:2", "surfaceCharacteristics:3" }) |want, path| {
        const term = out[2].root.resolve(path).?.simpleValue("natureOfSurfaceQualifyingTerms");
        if (want) |w| try t.expectEqualStrings(w, term.?) else try t.expectEqual(null, term);
    }
}
