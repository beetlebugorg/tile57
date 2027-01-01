//! The points of S-65 Annex B, the guide that turns an S-57 chart into S-101. Each
//! test names its clause. The edition is 2.1.0, as the feature catalogue and the
//! drawing rules are.

const std = @import("std");
const s57 = @import("s57");
const adapter = @import("adapter.zig");
const catalogue = @import("catalogue.zig");

const t = std.testing;

const ACHARE: u16 = 4;
const ACHBRT: u16 = 3;
const ADMARE: u16 = 1;
const BOYINB: u16 = 15;
const BUISGL: u16 = 12;
const CGUSTA: u16 = 29;
const CTNARE: u16 = 27;
const DISMAR: u16 = 44;
const LIGHTS: u16 = 75;
const NAVLNE: u16 = 85;
const M_SDAT: u16 = 309;
const M_VDAT: u16 = 312;
const SWPARE: u16 = 134;
const SORDAT: u16 = 147;
const BRIDGE: u16 = 11;
const BOYLAT: u16 = 17;
const COALNE: u16 = 30;
const DEPARE: u16 = 42;
const BOYSPP: u16 = 19;
const GRIDRN: u16 = 62;
const HULKES: u16 = 65;
const LITVES: u16 = 77;
const MORFAC: u16 = 84;
const OBSTRN: u16 = 86;
const PILPNT: u16 = 90;
const PIPSOL: u16 = 94;
const RAPIDS: u16 = 107;
const RESARE: u16 = 112;
const ROADWY: u16 = 116;
const RUNWAY: u16 = 117;
const SBDARE: u16 = 121;
const TS_FEB: u16 = 160;
const TOPMAR: u16 = 144;
const TUNNEL: u16 = 151;
const UWTROC: u16 = 153;
const UNSARE: u16 = 154;
const WRECKS: u16 = 159;

const CATCOA: u16 = 15;
const CATMOR: u16 = 40;
const CATREA: u16 = 56;
const CATRUN: u16 = 58;
const HORACC: u16 = 97;
const VERACC: u16 = 180;
const BERTHS: u16 = 10;
const CTRPNT: u16 = 33;
const DRYDOC: u16 = 47;
const FOGSIG: u16 = 58;
const GATCON: u16 = 61;
const LNDMRK: u16 = 74;
const LNDRGN: u16 = 73;
const M_NSYS: u16 = 306;
const SEAARE: u16 = 119;
const SMCFAC: u16 = 128;
const VEGATN: u16 = 155;
const NEWOBJ: u16 = 163;

const Object = struct { objl: u16, prim: u8 = 1, node: u32 = 1, attrs: []const s57.Attr = &.{}, unknown: []const u16 = &.{}, equipment: []const s57.FeatureRef = &.{} };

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
        f.* = .{ .rcnm = 100, .rcid = @intCast(id), .prim = o.prim, .objl = o.objl, .attrs = o.attrs, .unknown = o.unknown, .refs = if (o.prim == 1) refs else &.{}, .frefs = o.equipment };
        try cell.foid_index.put(a, id, id - 1);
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

/// The first S-101 feature of one object.
fn convertOne(a: std.mem.Allocator, objl: u16, prim: u8, attrs: []const s57.Attr) !adapter.Adapted {
    return (try convert(a, &.{.{ .objl = objl, .prim = prim, .attrs = attrs }}))[0];
}

test "S-65: a category with another number in S-101 changes to it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const Row = struct { u16, u8, u16, []const u8, []const u8, []const u8, []const u8 };
    // The object, its primitive, the attribute with its value, the class, and the S-101 value.
    for ([_]Row{
        .{ 4, 3, 8, "9", "AnchorageArea", "categoryOfAnchorage", "10" }, // 9.2.1: up to 24 hours
        .{ 4, 3, 8, "4", "AnchorageArea", "categoryOfCargo", "7" }, // 9.2.1: explosives
        .{ 3, 1, 8, "4", "AnchorBerth", "categoryOfCargo", "7" }, // 9.2.2: explosives
        .{ 112, 3, 56, "26", "RestrictedArea", "categoryOfRestrictedArea", "32" }, // 11.1: water skiing
        .{ 94, 2, 47, "5", "PipelineSubmarineOnLand", "categoryOfPipelinePipe", "7" }, // 11.6.1: bubbles
        .{ 92, 3, 47, "5", "SubmarinePipelineArea", "categoryOfPipelinePipe", "5" }, // 11.6.4: an area keeps it
        .{ 92, 3, 47, "2,5", "SubmarinePipelineArea", "categoryOfPipelinePipe", "2,5" },
        .{ 9, 1, 66, "9", "SpecialPurposeGeneralBeacon", "categoryOfSpecialPurposeMark", "10" }, // 12.3.1: ODAS
        .{ 19, 1, 66, "9", "SpecialPurposeGeneralBuoy", "categoryOfSpecialPurposeMark", "9" }, // a buoy keeps it
        .{ 19, 1, 66, "9,27", "SpecialPurposeGeneralBuoy", "categoryOfSpecialPurposeMark", "9,27" },
        .{ 19, 1, 66, "27,9", "SpecialPurposeGeneralBuoy", "categoryOfSpecialPurposeMark", "27,9" },
        .{ 84, 1, 40, "5", "Pile", "categoryOfPile", "8" }, // 4.6.7.1: a mooring post
        .{ 38, 1, 20, "1", "Landmark", "categoryOfLandmark", "27" }, // 4.8.5: a point dam
        .{ 38, 1, 20, "1", "Landmark", "visualProminence", "2" },
        .{ 33, 1, 16, "1", "Landmark", "visualProminence", "2" }, // 4.3: a control point
        .{ 11, 1, 9, "1", "Landmark", "categoryOfLandmark", "26" }, // 4.8.10: a point bridge
    }) |r| {
        errdefer std.debug.print("object {d}: {s}\n", .{ r[0], r[5] });
        const out = try convertOne(arena.allocator(), r[0], r[1], &.{.{ .code = r[2], .value = r[3] }});
        try t.expectEqualStrings(r[4], out.code);
        try t.expectEqualStrings(r[6], out.root.simpleValue(r[5]).?);
    }
}

test "a daymark has no category for ODAS in S-101, so it goes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const DAYMAR: u16 = 39;
    for ([_][]const u8{ "9", "10" }, [_]?[]const u8{ null, "10" }) |value, want| {
        const out = try convertOne(arena.allocator(), DAYMAR, 1, &.{.{ .code = s57.ATTR_CATSPM, .value = value }});
        try t.expectEqualStrings("Daymark", out.code);
        const got = out.root.simpleValue("categoryOfSpecialPurposeMark");
        if (want) |w| try t.expectEqualStrings(w, got orelse return error.NoValue) else try t.expectEqual(null, got);
    }
}

test "S-65 6.2.2 and 11.7.4: a fixed note gives the category that S-57 does not have" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const INFORM: u16 = 102;
    const CATOBS: u16 = 42;
    const Row = struct { u16, u8, []const u8, []const u8, []const u8 };
    for ([_]Row{
        .{ 86, 1, "Wave energy device", "categoryOfObstruction", "12" },
        .{ 86, 1, "Underwater turbine", "categoryOfObstruction", "20" },
        .{ 88, 3, "Wave farm", "categoryOfOffshoreProductionArea", "2" },
        .{ 88, 3, "Current farm", "categoryOfOffshoreProductionArea", "3" },
    }) |r| {
        const out = try convertOne(arena.allocator(), r[0], r[1], &.{.{ .code = INFORM, .value = r[2] }});
        try t.expectEqualStrings(r[4], out.root.simpleValue(r[3]).?);
        // A longer note can say the opposite.
        const longer = try std.fmt.allocPrint(arena.allocator(), "{s} removed", .{r[2]});
        const other = try convertOne(arena.allocator(), r[0], r[1], &.{.{ .code = INFORM, .value = longer }});
        try t.expectEqual(null, other.root.simpleValue(r[3]));
    }
    // A foul area stays foul.
    const foul = try convertOne(arena.allocator(), 86, 3, &.{ .{ .code = CATOBS, .value = "6" }, .{ .code = INFORM, .value = "Underwater turbine" } });
    try t.expectEqualStrings("6", foul.root.simpleValue("categoryOfObstruction").?);
}

test "the feature catalogue is of the edition of the drawing rules" {
    // Each of these has a rule, and S-101 2.0.0 has no such class.
    try t.expect(catalogue.hasFeature("DepthDiscontinuity"));
    try t.expect(catalogue.hasFeature("CollisionRegulations"));
    try t.expect(!catalogue.hasFeature("CollisionRegulationsLimit"));
    const topmark = for (catalogue.bindings("MooringBuoy")) |b| {
        if (std.mem.eql(u8, b.ref, "topmark")) break true;
    } else false;
    try t.expect(topmark);
}

test "an unsurveyed area stays an area" {
    // S-101 2.1.0 gives UNSARE two classes. The second one is a line only.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const out = try convert(arena.allocator(), &.{.{ .objl = UNSARE, .prim = 3 }});
    try t.expectEqual(1, out.len);
    try t.expectEqualStrings("UnsurveyedArea", out[0].code);
}

test "S-65: a note gives the longest time at an anchorage, and a speed limit" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const rows = [_]struct { u16, u8, u16, []const u8, []const u8, []const u8, ?[]const u8 }{
        .{ ACHARE, 3, s57.ATTR_CATACH, "9", "", "maximumAnchorageTime", "24" }, // 9.2.1
        .{ ACHARE, 3, s57.ATTR_CATACH, "9", "Anchorage limited to 72 hours", "maximumAnchorageTime", "72" },
        .{ ACHBRT, 1, s57.ATTR_CATACH, "1", "Anchorage limited to 48 hours", "maximumAnchorageTime", "48" }, // 9.2.2
        .{ ACHARE, 3, s57.ATTR_CATACH, "1", "Anchorage limited to some hours", "maximumAnchorageTime", null },
        .{ ACHARE, 1, 0, "", "Reported anchorage", "categoryOfAnchorage", "15" },
        .{ ACHARE, 3, 0, "", "Reported anchorage", "categoryOfAnchorage", null }, // a point only
        .{ OBSTRN, 1, 0, "", "Decommissioned platform jacket", "categoryOfObstruction", "24" }, // 6.2.2
        .{ RESARE, 3, 0, "", "Speed limit is 5 knots", "vesselSpeedLimit", "5 4" }, // 9.1.2
        .{ RESARE, 3, 0, "", "Speed limit is 12.5 km/h", "vesselSpeedLimit", "12.5 2" },
        .{ RESARE, 3, 0, "", "Speed limit is 5 knots at night", "vesselSpeedLimit", null },
        .{ RESARE, 3, CATREA, "21", "", "categoryOfOffshoreProductionArea", "5" }, // 11.1
        .{ RESARE, 3, CATREA, "7,21", "", "categoryOfOffshoreProductionArea", null },
    };
    for (rows) |r| {
        errdefer std.debug.print("object {d} category {s} note {s}\n", .{ r[0], r[3], r[4] });
        const f = (try convert(arena.allocator(), &.{.{ .objl = r[0], .prim = r[1], .attrs = &.{
            .{ .code = r[2], .value = r[3] }, .{ .code = s57.ATTR_INFORM, .value = r[4] },
        } }}))[0];
        const got = if (f.root.resolve("vesselSpeedLimit:1")) |l|
            try std.mem.concat(arena.allocator(), u8, &.{ l.simpleValue("speedLimit").?, " ", l.simpleValue("speedUnits").? })
        else
            f.root.simpleValue(r[5]);
        if (r[6]) |want| try t.expectEqualStrings(want, got orelse return error.NoValue) else try t.expectEqual(null, got);
    }
}

test "S-65 4.8.10: a bridge has its construction and its use" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_]struct { []const u8, ?[]const u8, ?[]const u8, ?[]const u8 }{
        .{ "1", null, null, null },
        .{ "2", null, null, null },
        .{ "5", null, null, "5" },
        .{ "6", "3", null, null },
        .{ "8", "5", null, null },
        .{ "10", "2", null, null },
        .{ "12", "4", null, null },
        .{ "11", null, "4", null },
        .{ "2,6", "3", null, "3" },
        .{ "2,9", null, "3", "3" },
        .{ "9,4", null, "3", "4" },
    }) |r| {
        errdefer std.debug.print("CATBRG {s}\n", .{r[0]});
        const out = try convert(arena.allocator(), &.{.{ .objl = BRIDGE, .prim = 2, .attrs = &.{.{ .code = s57.ATTR_CATBRG, .value = r[0] }} }});
        const opens = std.mem.indexOfAny(u8, r[0], "2457") != null and !std.mem.eql(u8, r[0], "12");
        try t.expectEqualStrings(if (opens) "true" else "false", out[0].root.simpleValue("openingBridge").?);
        for ([_][]const u8{ "bridgeConstruction", "bridgeFunction", "categoryOfOpeningBridge" }, [_]?[]const u8{ r[1], r[2], r[3] }) |name, want| {
            const got = out[0].root.simpleValue(name);
            if (want) |w| try t.expectEqualStrings(w, got orelse return error.NoValue) else try t.expectEqual(null, got);
        }
    }
}

test "S-65: a point of a road, a tunnel, rapids, or a gridiron does not convert" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_]u16{ GRIDRN, RAPIDS, ROADWY, TUNNEL }) |objl| {
        errdefer std.debug.print("object {d}\n", .{objl});
        const out = try convert(arena.allocator(), &.{ .{ .objl = objl }, .{ .objl = objl, .prim = 3 } });
        try t.expectEqual(1, out.len);
        try t.expectEqualStrings("Surface", out[0].primitive);
    }
}

test "S-65 4.8.10: an open bridge has no height limit only when the chart gives no VERCOP" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const swing: s57.Attr = .{ .code = s57.ATTR_CATBRG, .value = "3" };
    const closed: s57.Attr = .{ .code = s57.ATTR_VERCCL, .value = "5" };
    const out = try convert(arena.allocator(), &.{
        .{ .objl = BRIDGE, .prim = 2, .attrs = &.{ swing, closed } },
        .{ .objl = BRIDGE, .prim = 2, .attrs = &.{ swing, closed }, .unknown = &.{s57.ATTR_VERCOP} },
        .{ .objl = BRIDGE, .prim = 2, .attrs = &.{ swing, closed, .{ .code = s57.ATTR_VERCOP, .value = "38" } } },
        .{ .objl = BRIDGE, .prim = 2, .attrs = &.{ swing, closed, .{ .code = s57.ATTR_VERCOP, .value = " " } } },
    });
    for (out, [_][]const u8{ "true", "false", "false", "false" }, [_]?[]const u8{ null, null, "38", null }) |o, unlimited, height| {
        try t.expectEqualStrings("SpanOpening", o.code);
        const open = o.root.resolve("verticalClearanceOpen:1") orelse return error.NoOpenHeight;
        try t.expectEqualStrings(unlimited, open.simpleValue("verticalClearanceUnlimited").?);
        const value = open.simpleValue("verticalClearanceValue");
        if (height) |h| try t.expectEqualStrings(h, value.?) else try t.expectEqual(null, value);
    }
}

test "S-65 5.8.1: the note of a sudden change of depth makes a line of the area" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const out = try convert(arena.allocator(), &.{
        .{ .objl = UNSARE, .prim = 3, .attrs = &.{.{ .code = s57.ATTR_INFORM, .value = "Depth discontinuity" }} },
        .{ .objl = UNSARE, .prim = 3, .attrs = &.{.{ .code = s57.ATTR_INFORM, .value = "No depth discontinuity is known" }} },
    });
    try t.expectEqualStrings("DepthDiscontinuity", out[0].code);
    try t.expectEqualStrings("Curve", out[0].primitive);
    try t.expectEqualStrings("UnsurveyedArea", out[1].code);
    try t.expectEqualStrings("Surface", out[1].primitive);
}

test "S-65 6.1: a rock deeper than the water around it keeps that" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const out = try convert(arena.allocator(), &.{
        .{ .objl = UWTROC, .attrs = &.{.{ .code = s57.ATTR_EXPSOU, .value = "3" }} },
    });
    try t.expectEqualStrings("3", out[0].root.simpleValue("expositionOfSounding").?);
}

test "S-65: an attribute that the S-101 class does not have is not in the feature" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const Row = struct { from: Object, code: []const u8, gone: s57.Attr, kept: s57.Attr };
    for ([_]Row{
        // 6.1, 7.1
        .{ .from = .{ .objl = UWTROC }, .code = "UnderwaterAwashRock", .gone = .{ .code = s57.ATTR_NATQUA, .value = "6" }, .kept = .{ .code = s57.ATTR_WATLEV, .value = "4" } },
        .{ .from = .{ .objl = SBDARE }, .code = "SeabedArea", .gone = .{ .code = s57.ATTR_COLOUR, .value = "4" }, .kept = .{ .code = s57.ATTR_WATLEV, .value = "4" } },
        // 2.2.4.2
        .{ .from = .{ .objl = HULKES }, .code = "Hulk", .gone = .{ .code = HORACC, .value = "0.5" }, .kept = .{ .code = s57.ATTR_COLOUR, .value = "8" } },
        // 6.2.2: a foul ground, and a weir under water
        .{ .from = .{ .objl = OBSTRN, .attrs = &.{.{ .code = s57.ATTR_CATOBS, .value = "7" }} }, .code = "FoulGround", .gone = .{ .code = s57.ATTR_WATLEV, .value = "3" }, .kept = .{ .code = s57.ATTR_VALSOU, .value = "4.5" } },
        .{ .from = .{ .objl = OBSTRN, .prim = 3, .attrs = &.{.{ .code = s57.ATTR_INFORM, .value = "Submerged weir" }} }, .code = "Dam", .gone = .{ .code = s57.ATTR_VALSOU, .value = "4.5" }, .kept = .{ .code = s57.ATTR_WATLEV, .value = "3" } },
    }) |row| {
        var attrs = std.ArrayList(s57.Attr).empty;
        try attrs.appendSlice(arena.allocator(), row.from.attrs);
        try attrs.append(arena.allocator(), row.gone);
        try attrs.append(arena.allocator(), row.kept);
        var object = row.from;
        object.attrs = attrs.items;
        const out = try convert(arena.allocator(), &.{object});
        try t.expectEqualStrings(row.code, out[0].code);
        try t.expectEqual(null, out[0].root.simpleValue(catalogue.resolveAttrByCode(row.gone.code).?));
        try t.expectEqualStrings(row.kept.value, out[0].root.simpleValue(catalogue.resolveAttrByCode(row.kept.code).?).?);
    }
}

test "S-65 8: a tidal stream has no season" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const season = [_]s57.Attr{ .{ .code = s57.ATTR_PERSTA, .value = "--0401" }, .{ .code = s57.ATTR_PEREND, .value = "--0930" } };
    const out = try convert(arena.allocator(), &.{ .{ .objl = TS_FEB, .attrs = &season }, .{ .objl = HULKES, .attrs = &season } });
    try t.expectEqual(0, out[0].root.childCount("periodicDateRange"));
    try t.expectEqual(1, out[1].root.childCount("periodicDateRange"));
}

test "S-65 4.8.12: a helicopter pad has its own class, and no other runway is a point" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const pad = [_]s57.Attr{.{ .code = CATRUN, .value = "2" }};
    const out = try convert(arena.allocator(), &.{
        .{ .objl = RUNWAY, .attrs = &pad },
        .{ .objl = RUNWAY, .attrs = &.{.{ .code = CATRUN, .value = "1" }} },
        .{ .objl = RUNWAY },
        .{ .objl = RUNWAY, .prim = 3, .attrs = &pad },
    });
    try t.expectEqual(2, out.len);
    try t.expectEqualStrings("Helipad", out[0].code);
    try t.expectEqualStrings("Runway", out[1].code);
}

test "S-65 4.5.1: the kind of a shore is its material" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_][2]?[]const u8{ .{ "3", "4" }, .{ "4", "5" }, .{ "5", "7" }, .{ "9", "14" }, .{ "11", "17" }, .{ "1", null }, .{ "7", null } }) |row| {
        const out = try convert(arena.allocator(), &.{
            .{ .objl = COALNE, .prim = 2, .attrs = &.{.{ .code = CATCOA, .value = row[0].? }} },
        });
        const root = out[0].root;
        const surface = root.simpleValue("natureOfSurface");
        if (row[1]) |v| {
            try t.expectEqualStrings(v, surface.?);
            try t.expectEqual(null, root.simpleValue("categoryOfCoastline"));
        } else {
            try t.expectEqual(null, surface);
            try t.expectEqualStrings(row[0].?, root.simpleValue("categoryOfCoastline").?);
        }
    }
}

test "S-65: a note gives a district its class" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const rows = [_]struct { objl: u16, prim: u8 = 3, note: []const u8, code: []const u8 }{
        .{ .objl = ADMARE, .note = "Marine pollution regulations area", .code = "MarinePollutionRegulationsArea" },
        .{ .objl = ADMARE, .note = "Vessel traffic service area", .code = "VesselTrafficServiceArea" },
        .{ .objl = ADMARE, .note = "Pilotage district", .code = "PilotageDistrict" },
        .{ .objl = ADMARE, .note = "No pilotage district", .code = "AdministrationArea" },
        .{ .objl = CTNARE, .note = "Collision regulations", .code = "CollisionRegulations" },
        .{ .objl = LNDRGN, .note = "Island group", .code = "IslandGroup" },
        .{ .objl = LNDRGN, .prim = 1, .note = "Island group", .code = "LandRegion" },
        .{ .objl = SEAARE, .note = "Traffic separation scheme", .code = "TrafficSeparationScheme" },
        .{ .objl = SEAARE, .note = "Archipelagic sea lane", .code = "ArchipelagicSeaLane" },
        .{ .objl = SEAARE, .note = "No traffic separation scheme", .code = "SeaAreaNamedWaterArea" },
        .{ .objl = CTNARE, .prim = 1, .note = "Collision regulations", .code = "CautionArea" },
    };
    for (rows) |row| {
        const note = [_]s57.Attr{.{ .code = s57.ATTR_INFORM, .value = row.note }};
        const out = try convertOne(arena.allocator(), row.objl, row.prim, &note);
        try t.expectEqualStrings(row.code, out.code);
        // The words stay on the object, for the mariner who opens it.
        try t.expectEqual(1, out.root.childCount("information"));
    }
}

test "S-65: a note is a value of the object" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const rows = [_]struct { objl: u16, prim: u8 = 1, note: []const u8, name: []const u8, value: ?[]const u8 }{
        .{ .objl = BUISGL, .note = "Boathouse", .name = "function", .value = "47" },
        .{ .objl = BUISGL, .note = "Boatshed", .name = "function", .value = "47" },
        .{ .objl = CGUSTA, .note = "Maritime Rescue and Coordination Centre", .name = "isMRCC", .value = "true" },
        .{ .objl = M_VDAT, .prim = 3, .note = "Baltic Sea chart datum 2000", .name = "verticalDatum", .value = "44" },
        .{ .objl = M_SDAT, .prim = 3, .note = "Baltic Sea chart datum 2000", .name = "verticalDatum", .value = "44" },
        .{ .objl = M_SDAT, .prim = 3, .note = "National low water datum", .name = "verticalDatum", .value = "50" },
        .{ .objl = CGUSTA, .note = "Closed", .name = "isMRCC", .value = null },
        .{ .objl = BERTHS, .note = "Dangerous or hazardous cargo", .name = "categoryOfCargo", .value = "7" },
        .{ .objl = BERTHS, .note = "Maximum draught permitted = 7.5 metres", .name = "maximumPermittedDraught", .value = "7.5" },
        .{ .objl = BERTHS, .note = "Maximum draught permitted = some metres", .name = "maximumPermittedDraught", .value = null },
        .{ .objl = FOGSIG, .note = "Radio activated", .name = "signalGeneration", .value = "5" },
        .{ .objl = FOGSIG, .note = "Call activated", .name = "signalGeneration", .value = "6" },
        .{ .objl = LIGHTS, .note = "Radio activated light", .name = "signalGeneration", .value = "5" },
        .{ .objl = LIGHTS, .note = "Call activated light", .name = "signalGeneration", .value = "6" },
        .{ .objl = LIGHTS, .note = "Height of light 12.5 metres", .name = "verticalLength", .value = "12.5" },
        .{ .objl = LIGHTS, .note = "Height of light low metres", .name = "verticalLength", .value = null },
        .{ .objl = NAVLNE, .prim = 2, .note = "Measured distance = 1852 metres", .name = "measuredDistance", .value = "1852" },
        .{ .objl = NAVLNE, .prim = 2, .note = "Measured distance = -5 metres", .name = "measuredDistance", .value = null },
    };
    for (rows) |row| {
        const note = [_]s57.Attr{.{ .code = s57.ATTR_INFORM, .value = row.note }};
        const got = (try convertOne(arena.allocator(), row.objl, row.prim, &note)).root.simpleValue(row.name);
        if (row.value) |v| try t.expectEqualStrings(v, got orelse return error.NoValue) else try t.expectEqual(null, got);
    }
}

test "S-65 2.2.5.1: the source date is the date of a report or of a sweep" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const date = [_]s57.Attr{.{ .code = SORDAT, .value = "20190412" }};
    const wreck = (try convertOne(arena.allocator(), WRECKS, 1, &date)).root;
    try t.expectEqualStrings("20190412", wreck.simpleValue("reportedDate").?);
    const swept = (try convertOne(arena.allocator(), SWPARE, 3, &date)).root;
    try t.expectEqualStrings("20190412", swept.simpleValue("sweptDate").?);
    // Each date is there one time.
    for ([_]@TypeOf(wreck){ wreck, swept }) |f| {
        var n: usize = 0;
        for (f.simple) |at| n += @intFromBool(std.mem.endsWith(u8, at.name, "Date"));
        try t.expectEqual(1, n);
    }
    // A buoy has no such date in S-101.
    const buoy = (try convertOne(arena.allocator(), BOYSPP, 1, &date)).root;
    try t.expectEqual(null, buoy.simpleValue("reportedDate"));
}

test "S-65 4.4: the note of a distance mark is its distance" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const rows = [_]struct { []const u8, ?[2][]const u8 }{
        .{ "Waterway distance = 300 metres", .{ "300", "1" } },
        .{ "Waterway distance = 7.5 kilometres", .{ "7.5", "3" } },
        .{ "Waterway distance = 12 statute miles", .{ "12", "4" } },
        .{ "Waterway distance = 12 nautical miles", .{ "12", "5" } },
        .{ "Waterway distance = 12 miles", null },
        .{ "Waterway distance = about 12 metres", null },
    };
    for (rows) |row| {
        const note = [_]s57.Attr{.{ .code = s57.ATTR_INFORM, .value = row[0] }};
        const root = (try convertOne(arena.allocator(), DISMAR, 1, &note)).root;
        const want = row[1] orelse {
            try t.expectEqual(0, root.childCount("measuredDistanceValue"));
            continue;
        };
        const got = root.childList("measuredDistanceValue").?[0];
        try t.expectEqualStrings(want[0], got.simpleValue("waterwayDistance").?);
        try t.expectEqualStrings(want[1], got.simpleValue("distanceUnitOfMeasurement").?);
    }
}

test "S-65 12.6: the note of a topmark is about its shape" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const out = try convert(arena.allocator(), &.{
        .{ .objl = BOYSPP },
        .{ .objl = TOPMAR, .attrs = &.{ .{ .code = s57.ATTR_TOPSHP, .value = "33" }, .{ .code = s57.ATTR_INFORM, .value = "Fish" } } },
    });
    try t.expectEqual(1, out.len);
    const mark = out[0].root.childList("topmark").?[0];
    try t.expectEqualStrings("Fish", mark.childList("shapeInformation").?[0].simpleValue("text").?);
}

test "S-65 2.2.3.4, 2.2.4.2, and 2.2.4.3: an accuracy is beside its value" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const out = try convert(a, &.{
        .{ .objl = BRIDGE, .prim = 2, .attrs = &.{ .{ .code = s57.ATTR_VERCLR, .value = "20" }, .{ .code = s57.ATTR_HORCLR, .value = "50" }, .{ .code = HORACC, .value = "0.5" }, .{ .code = VERACC, .value = "0.25" } } },
        .{ .objl = DRYDOC, .prim = 3, .attrs = &.{ .{ .code = s57.ATTR_HORCLR, .value = "50" }, .{ .code = HORACC, .value = "0.5" } } },
        .{ .objl = UWTROC, .attrs = &.{.{ .code = s57.ATTR_SOUACC, .value = "0.4" }} },
        .{ .objl = SWPARE, .prim = 3, .attrs = &.{.{ .code = s57.ATTR_SOUACC, .value = "0.4" }} },
    });
    const span = out[out.len - 4].root;
    try t.expectEqualStrings("0.5", span.childList("horizontalClearanceFixed").?[0].simpleValue("horizontalDistanceUncertainty").?);
    const up = span.childList("verticalClearanceFixed").?[0];
    try t.expectEqualStrings("20", up.simpleValue("verticalClearanceValue").?);
    try t.expectEqualStrings("0.25", up.childList("verticalUncertainty").?[0].simpleValue("uncertaintyFixed").?);
    if (out[out.len - 3].root.childList("horizontalClearanceFixed")) |across| try t.expectEqual(null, across[0].simpleValue("horizontalDistanceUncertainty"));
    try t.expectEqualStrings("0.4", out[out.len - 2].root.childList("verticalUncertainty").?[0].simpleValue("uncertaintyFixed").?);
    try t.expectEqual(null, out[out.len - 1].root.childList("verticalUncertainty"));
}

test "S-65 12.8.1: a rhythm that S-101 does not have goes away, and the light stays" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_]struct { []const u8, ?[]const u8 }{ .{ "2", "2" }, .{ "9", null }, .{ "10", null }, .{ "20", null }, .{ "25", "25" } }) |r| {
        const out = try convertOne(arena.allocator(), LIGHTS, 1, &.{ .{ .code = s57.ATTR_LITCHR, .value = r[0] }, .{ .code = s57.ATTR_SIGPER, .value = "5" } });
        const got = out.root.childList("rhythmOfLight").?[0].simpleValue("lightCharacteristic");
        if (r[1]) |w| try t.expectEqualStrings(w, got orelse return error.NoValue) else try t.expectEqual(null, got);
    }
}

test "S-65 4.3, 12.8.6.1: a control point with no mark and an obscured light do not convert" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]struct { u16, u16, []const u8, usize }{
        .{ CTRPNT, 33, "", 0 },
        .{ LIGHTS, s57.ATTR_LITVIS, "7", 0 },
        .{ LIGHTS, s57.ATTR_LITVIS, "3", 1 },
    }) |r| try t.expectEqual(r[3], (try convert(a, &.{.{ .objl = r[0], .attrs = &.{.{ .code = r[1], .value = r[2] }} }})).len);
}

test "S-65 4.6.5: a mooring for visitors is a mooring buoy" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const buoy = try convertOne(a, SMCFAC, 1, &.{.{ .code = 65, .value = "29" }});
    try t.expectEqualStrings("MooringBuoy", buoy.code);
    try t.expectEqualStrings("3", buoy.root.simpleValue("buoyShape").?);
    try t.expectEqualStrings("true", buoy.root.simpleValue("visitorsMooring").?);
    try t.expectEqualStrings("SmallCraftFacility", (try convertOne(a, SMCFAC, 1, &.{.{ .code = 65, .value = "5" }})).code);
    const own = try convertOne(a, MORFAC, 1, &.{ .{ .code = CATMOR, .value = "7" }, .{ .code = s57.ATTR_BOYSHP, .value = "6" } });
    try t.expectEqualStrings("6", own.root.simpleValue("buoyShape").?);
    try t.expectEqual(null, own.root.simpleValue("visitorsMooring"));
}

test "S-65 12.2: an area with a direction of buoyage is another class than its system" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("NavigationalSystemOfMarks", (try convertOne(a, M_NSYS, 3, &.{})).code);
    try t.expectEqualStrings("LocalDirectionOfBuoyage", (try convertOne(a, M_NSYS, 3, &.{.{ .code = s57.ATTR_ORIENT, .value = "90" }})).code);
}

test "S-65 12.14.1: a buoy that sends an AIS signal also is an aid of the AIS" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const note = "Automatic Identification System (AIS) aid to navigation";
    const out = try convert(a, &.{.{ .objl = BOYSPP, .attrs = &.{.{ .code = s57.ATTR_INFORM, .value = note }} }});
    try t.expectEqual(2, out.len);
    try t.expectEqualStrings("PhysicalAISAidToNavigation", out[0].code);
    try t.expectEqualStrings("SpecialPurposeGeneralBuoy", out[1].code);
    try t.expectEqual(1, (try convert(a, &.{.{ .objl = BOYSPP, .attrs = &.{.{ .code = s57.ATTR_INFORM, .value = "No AIS" }} }})).len);
}

test "S-65 12.8.6.1: the sectors of one light are one sectored light" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Light = struct {
        fn of(comptime colour: []const u8, comptime one: []const u8, comptime two: []const u8, comptime period: []const u8, comptime height: []const u8) Object {
            return .{ .objl = LIGHTS, .attrs = &.{
                .{ .code = s57.ATTR_COLOUR, .value = colour }, .{ .code = s57.ATTR_SECTR1, .value = one }, .{ .code = s57.ATTR_SECTR2, .value = two },
                .{ .code = s57.ATTR_SIGPER, .value = period }, .{ .code = 95, .value = height },
            } };
        }
    };
    const lights = [_]Object{
        Light.of("1", "10", "90", "5", "12"),
        Light.of("3", "90", "170", "5", "12"),
        Light.of("4", "170", "200", "8", "12"), // another rhythm
        Light.of("1", "10", "90", "5", "30"), // another height: another light
    };
    // The objects 2 to 5 are the equipment of the pile.
    const equipment = [_]s57.FeatureRef{ .{ .lnam = 2, .rind = 2 }, .{ .lnam = 3, .rind = 2 }, .{ .lnam = 4, .rind = 2 }, .{ .lnam = 5, .rind = 2 } };
    const out = try convert(a, &.{ .{ .objl = PILPNT, .equipment = &equipment }, lights[0], lights[1], lights[2], lights[3] });
    try t.expectEqual(3, out.len);
    const rhythms = out[1].root.childList("sectorCharacteristics").?;
    try t.expectEqual(2, rhythms.len);
    const sectors = rhythms[0].childList("lightSector").?;
    try t.expectEqual(2, sectors.len);
    try t.expectEqualStrings("1", sectors[0].simpleValue("colour").?);
    try t.expectEqualStrings("3", sectors[1].simpleValue("colour").?);
    try t.expectEqualStrings("4", rhythms[1].childList("lightSector").?[0].simpleValue("colour").?);
    try t.expectEqualStrings("30", out[2].root.simpleValue("height").?);
    // With no structure, nothing says that they are one light.
    try t.expectEqual(4, (try convert(a, &lights)).len);
}

test "each acronym with two classes has a choice" {
    // A new edition of the catalogue can give an acronym to a second class, and the
    // objects of it would change their class with no other sign. When this test
    // fails, find the class of that acronym first (S-65 Annex B), and add it here.
    const known = [_][]const u8{ "ADMARE", "BRIDGE", "CTNARE", "C_AGGR", "LIGHTS", "M_NSYS", "UNSARE", "FISHING ZONE" };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var seen = std.StringHashMap(void).init(arena.allocator());
    for (catalogue.featureCodes()) |code| for (catalogue.aliases("featureTypes", code)) |alias| {
        const acronym = try std.ascii.allocUpperString(arena.allocator(), alias.string);
        if (!(try seen.getOrPut(acronym)).found_existing) continue;
        for (known) |k| {
            if (std.mem.eql(u8, k, acronym)) break;
        } else {
            std.debug.print("two classes for {s}, and one of them is {s}\n", .{ acronym, code });
            return error.TwoClasses;
        }
    };
}
