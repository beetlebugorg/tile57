//! The safety contour on depth area edges: the stream of DEPARE03 on the sample
//! chart, and s57.safety, which gives the same edges to the tiles.

const std = @import("std");
const portray = @import("portray");
const s57 = @import("s57");

/// Edge RCID -> true when the rule draws the line dashed.
const Drawn = std.AutoHashMap(u32, bool);

/// The edges with a safety contour section in `streams`.
fn ruleEdges(a: std.mem.Allocator, streams: []const ?[]const u8) !Drawn {
    var out = Drawn.init(a);
    for (streams) |stream| {
        var sections = std.mem.splitSequence(u8, stream orelse continue, "ViewingGroup:13010;");
        _ = sections.next();
        while (sections.next()) |s| {
            const section = s[0 .. std.mem.indexOf(u8, s, "ClearGeometry") orelse return error.OpenSection];
            const at = (std.mem.indexOf(u8, section, "SpatialReference:") orelse return error.NoEdge) + "SpatialReference:".len;
            const end = std.mem.indexOfPos(u8, section, at, "#E") orelse return error.NoEdge;
            try std.testing.expect(std.mem.indexOf(u8, section, "0.64,DEPSC;LineInstruction:_simple_") != null);
            try out.put(try std.fmt.parseInt(u32, section[at..end], 10), std.mem.indexOf(u8, section, "Dash:0,3.6") != null);
        }
    }
    return out;
}

test "the tiles and DEPARE03 agree on the edges of the safety contour" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = try s57.parseCell(std.testing.allocator, @embedFile("sample_chart"));
    defer cell.deinit();
    portray.setQuiet(true);

    var total: usize = 0;
    for ([_]f64{ 0, 0.5, 1.8, 3, 3.6, 5.4, 7, 9.1, 10, 40 }) |safety| {
        const streams = try portray.portrayCellWith(a, &cell, "", .{ .safety_contour = safety });
        const rule = try ruleEdges(a, streams);
        total += rule.count();
        var shown: usize = 0;
        var it = cell.safety_edges.iterator();
        while (it.next()) |e| {
            const v = e.value_ptr.*;
            const shows = v.valdco == safety or (v.lo < safety and safety <= v.hi);
            try std.testing.expectEqual(shows, rule.contains(e.key_ptr.*));
            if (!shows) continue;
            shown += 1;
            const quapos = cell.vectors[cell.edges.get(e.key_ptr.*).?].quapos;
            try std.testing.expectEqual(s57.isLowAccuracyQuapos(quapos), rule.get(e.key_ptr.*).?);
        }
        try std.testing.expectEqual(rule.count(), shown);
    }
    // Control: the rule draws edges, so the comparison has data.
    try std.testing.expect(total > 0);
}

test "a pass with no shared edges has no safety contour section" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = try s57.parseCell(std.testing.allocator, @embedFile("sample_chart"));
    defer cell.deinit();
    portray.setQuiet(true);
    const on = try ruleEdges(a, try portray.portrayCellWith(a, &cell, "", .{ .safety_contour = 9.1 }));
    try std.testing.expect(on.count() > 0);
    const off = try ruleEdges(a, try portray.portrayCellWith(a, &cell, "", .{ .safety_contour = 9.1, .shared_edges = false }));
    try std.testing.expectEqual(@as(u32, 0), off.count());
    // The bake portrays with no shared edges: its safety contour is fixed.
    const baked = try ruleEdges(a, (try portray.portrayCellVariants(a, &cell, "")).base);
    try std.testing.expectEqual(@as(u32, 0), baked.count());
}

test "each edge of the safety contour is in one run of one feature" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = try s57.parseCell(std.testing.allocator, @embedFile("sample_chart"));
    defer cell.deinit();

    // Each segment of the chart's safety edges comes out one time.
    const Segment = [2]s57.LonLat;
    var seen = std.AutoHashMap(Segment, void).init(a);
    for (0..cell.features.len) |fi| for (try s57.safety.runs(a, cell, fi)) |run| {
        for (run.points[0 .. run.points.len - 1], run.points[1..]) |p, q| {
            const forward = p.lon_e7 < q.lon_e7 or (p.lon_e7 == q.lon_e7 and p.lat_e7 < q.lat_e7);
            const g = try seen.getOrPut(if (forward) .{ p, q } else .{ q, p });
            try std.testing.expect(!g.found_existing);
        }
    };
    var want: usize = 0;
    var it = cell.safety_edges.keyIterator();
    while (it.next()) |rcid| want += (try cell.edgeCoordsRaw(a, rcid.*, 1)).len - 1;
    try std.testing.expect(want > 0);
    try std.testing.expectEqual(want, seen.count());
}

test "a line and an area with edges of two qualities draw each edge by its own quality" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Edge 10 is approximate, 20 and 40 are surveyed, 30 is unsurveyed, and 50
    // is calculated, which is not a low accuracy.
    const rcids = [_]u32{ 10, 20, 30, 40, 50 };
    var vectors: [5]s57.VectorRecord = undefined;
    var edges = std.AutoHashMap(u32, usize).init(a);
    for (rcids, [_]i32{ 4, 1, 2, 0, 11 }, 0..) |rcid, quapos, i| {
        vectors[i] = .{ .rcnm = s57.RCNM_VE, .rcid = rcid, .points = &.{}, .soundings = &.{}, .quapos = quapos };
        try edges.put(rcid, i);
    }
    var refs: [5]s57.SpatialRef = undefined;
    for (rcids, &refs) |rcid, *r| r.* = .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = rcid }, .ornt = 1 };
    const Case = struct { objl: u16, prim: u8, low: []const u8, other: []const u8 };
    const cases = [_]Case{
        .{ .objl = 122, .prim = 3, .low = "LineInstruction:LOWACC21", .other = "0.64,CSTLN;LineInstruction:_simple_" }, // SLCONS
        .{ .objl = 71, .prim = 2, .low = "LineInstruction:LOWACC21", .other = "0.32,CSTLN;LineInstruction:_simple_" }, // LNDARE
        .{ .objl = 30, .prim = 2, .low = "LineInstruction:LOWACC21", .other = "0.32,CSTLN;LineInstruction:_simple_" }, // COALNE
    };
    var feats: [cases.len + 2]s57.Feature = undefined;
    for (cases, 0..) |c, i| feats[i] = .{ .rcnm = 100, .rcid = @intCast(i + 1), .prim = c.prim, .objl = c.objl, .refs = &refs };
    // DEPCNT, whose rule names all the edges of one look together, and a coast
    // with one quality.
    feats[3] = .{ .rcnm = 100, .rcid = 8, .prim = 2, .objl = 43, .refs = &refs };
    feats[4] = .{ .rcnm = 100, .rcid = 9, .prim = 2, .objl = 30, .refs = refs[0..1] };
    var cell = s57.Cell{
        .params = .{},
        .vectors = &vectors,
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = edges,
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();
    portray.setQuiet(true);
    // The bake pass and the pass of a view give the same edges.
    for ([_][]const ?[]const u8{ (try portray.portrayCellVariants(a, &cell, "")).base, try portray.portrayCell(a, &cell, "") }) |streams| {
        for (cases, 0..) |c, i| {
            var sections = std.mem.splitSequence(u8, streams[i].?, "SpatialReference:");
            _ = sections.next();
            for (rcids, [_]bool{ true, false, true, false, false }) |rcid, low| {
                const s = sections.next() orelse return error.TooFewEdges;
                try std.testing.expect(std.mem.startsWith(u8, s, try std.fmt.allocPrint(a, "{d}#E;", .{rcid})));
                try std.testing.expect(std.mem.indexOf(u8, s, if (low) c.low else c.other) != null);
            }
            try std.testing.expect(sections.next() == null);
        }
        const contour = streams[3].?;
        try std.testing.expect(std.mem.indexOf(u8, contour, "_simple_,5.4,0.32,DEPCN;SpatialReference:10#E;SpatialReference:30#E;LineInstruction") != null);
        try std.testing.expect(std.mem.indexOf(u8, contour, "_simple_,,0.32,DEPCN;SpatialReference:20#E;SpatialReference:40#E;SpatialReference:50#E;LineInstruction") != null);
        try std.testing.expect(std.mem.indexOf(u8, streams[4].?, "#E") == null);
        try std.testing.expect(std.mem.indexOf(u8, streams[4].?, "LOWACC21") != null);
    }
}

test "damaged values and lines cost only the objects that have them" {
    // The comparison build refuses a row that a rule cannot read.
    if (portray.engine != .zig) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = try s57.parseCell(std.testing.allocator, @embedFile("sample_chart"));
    defer cell.deinit();
    portray.setQuiet(true);
    std.testing.log_level = .err; // each mark has a warning
    const whole = cell.features;
    defer cell.features = whole;
    const good = try portray.portrayCell(a, &cell, "");
    const junk = [_][]const u8{ "", "?", "-", "nan", "inf", "-1", "1e400", "99999999999999999999", "1,,2", "0", " 7", "\xff\xfe", "1;2", "20261399" };
    var random = std.Random.DefaultPrng.init(57);
    const r = random.random();
    var pass = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer pass.deinit();
    var marked: usize = 0;
    for (0..60) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        _ = pass.reset(.retain_capacity);
        const p = pass.allocator();
        const features = try p.dupe(s57.Feature, whole);
        const damaged = try p.alloc(bool, whole.len);
        for (features, damaged) |*f, *bad| {
            bad.* = r.uintLessThan(u8, 20) == 0;
            if (!bad.*) continue;
            if (f.refs.len != 0 and r.boolean()) {
                const refs = try p.dupe(s57.SpatialRef, f.refs);
                refs[r.uintLessThan(usize, refs.len)].name.rcid = 4_000_000_000;
                f.refs = refs;
            } else if (f.attrs.len != 0) {
                const attrs = try p.dupe(s57.Attr, f.attrs);
                attrs[r.uintLessThan(usize, attrs.len)].value = junk[r.uintLessThan(usize, junk.len)];
                f.attrs = attrs;
            }
        }
        cell.features = features;
        const views = try portray.portrayCellVariants(p, &cell, "");
        for ([_][]const ?[]const u8{ try portray.portrayCell(p, &cell, ""), views.base }, 0..) |streams, k| {
            for (good, streams, damaged, 0..) |want, got, bad, i| {
                const w = want orelse continue;
                errdefer std.debug.print("pass {d}, feature {d}: {?s}\n", .{ k, i, got });
                // An object with no damage has no mark, and the other ones are not gone.
                const mark = std.mem.indexOf(u8, got orelse return error.Lost, "QUESMRK1") != null;
                if (!bad) try std.testing.expectEqual(std.mem.indexOf(u8, w, "QUESMRK1") != null, mark);
                if (bad and mark) marked += 1;
            }
        }
    }
    // Control: some of the damage is seen.
    try std.testing.expect(marked > 1000);
}

test "a light keeps its symbol and its arc, whatever its other values say" {
    if (portray.engine != .zig) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = try s57.parseCell(std.testing.allocator, @embedFile("sample_chart"));
    defer cell.deinit();
    const whole = cell.features;
    defer cell.features = whole;
    var lights: std.ArrayList(s57.Feature) = .empty;
    var good: std.ArrayList(?[]const u8) = .empty;
    const all = try portray.portrayCell(a, &cell, "");
    for (whole, all) |f, stream| if (f.objl == 75) {
        if (stream == null or std.mem.indexOf(u8, stream.?, "QUESMRK1") != null) continue;
        try lights.append(a, f);
        try good.append(a, stream);
    };
    try std.testing.expect(lights.items.len > 10);
    var arcs: usize = 0;
    const junk = [_][]const u8{ "?", "2", "(", ")(", "nan", "-1", "1e400", "99999999999999999999", "1,,2", "0.0000001", "\xff\xfe", "1;2", "20261399" };
    // 95 is the height, and 133 is the least scale.
    for ([_]u16{ s57.ATTR_SIGGRP, s57.ATTR_SIGPER, 95, s57.ATTR_VALNMR, s57.ATTR_STATUS, s57.ATTR_LITVIS, s57.ATTR_CATLIT, s57.ATTR_LITCHR, s57.ATTR_COLOUR, 133, s57.ATTR_DATSTA, s57.ATTR_DATEND }) |code| for (junk) |value| {
        // A directional light with no bearing has the mark by its own rule.
        if (code == s57.ATTR_CATLIT and value[0] == '1') continue;
        errdefer std.debug.print("attribute {d}: {s}\n", .{ code, value });
        const features = try a.dupe(s57.Feature, lights.items);
        for (features) |*f| {
            var attrs: std.ArrayList(s57.Attr) = .empty;
            for (f.attrs) |attr| if (attr.code != code) try attrs.append(a, attr);
            try attrs.append(a, .{ .code = code, .value = value });
            f.attrs = attrs.items;
        }
        cell.features = features;
        for (try portray.portrayCell(a, &cell, ""), good.items) |stream, want| {
            try std.testing.expect(std.mem.indexOf(u8, stream.?, "QUESMRK1") == null);
            if (std.mem.indexOf(u8, want.?, "ArcByRadius:0,0,2") == null) continue;
            if (code == s57.ATTR_CATLIT) continue; // a flood light has no arc
            arcs += 1;
            try std.testing.expect(std.mem.indexOf(u8, stream.?, "ArcByRadius:0,0,2") != null);
        }
    };
    // Control: the chart has lights with sectors.
    try std.testing.expect(arcs > 100);
}

test "a depth contour or a depth area with no number leaves the edges of its neighbour" {
    if (portray.engine != .zig) return error.SkipZigTest;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var vectors = [_]s57.VectorRecord{.{ .rcnm = s57.RCNM_VE, .rcid = 10, .points = &.{}, .soundings = &.{} }};
    var edges = std.AutoHashMap(u32, usize).init(a);
    try edges.put(10, 0);
    const refs = [_]s57.SpatialRef{.{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = 10 }, .ornt = 1, .usag = 1, .mask = 2 }};
    const deep = [_]s57.Attr{ .{ .code = s57.ATTR_DRVAL1, .value = "30" }, .{ .code = s57.ATTR_DRVAL2, .value = "50" } };
    for ([_]s57.Feature{
        .{ .rcnm = 100, .rcid = 2, .prim = 3, .objl = 42, .refs = &refs, .attrs = &.{.{ .code = s57.ATTR_DRVAL1, .value = "?" }} },
        .{ .rcnm = 100, .rcid = 2, .prim = 2, .objl = 43, .refs = &refs, .attrs = &.{.{ .code = s57.ATTR_VALDCO, .value = "?" }} },
    }, [_]bool{ true, false }) |damaged, line| {
        const feats = [_]s57.Feature{ .{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 42, .refs = &refs, .attrs = &deep }, damaged };
        var cell = s57.Cell{
            .params = .{},
            .vectors = &vectors,
            .features = &feats,
            .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
            .edges = edges,
            .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
            .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
        };
        defer cell.arena.deinit();
        portray.setQuiet(true);
        const streams = try portray.portrayCell(a, &cell, "");
        // Water of a depth that nobody can read is not safe water.
        try std.testing.expectEqual(line, std.mem.indexOf(u8, streams[0].?, "0.64,DEPSC") != null);
        try std.testing.expect(std.mem.indexOf(u8, streams[0].?, "90030") == null);
        try std.testing.expect(std.mem.indexOf(u8, streams[1].?, "QUESMRK1") != null);
    }
}
