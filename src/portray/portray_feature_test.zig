//! The portrayal of a described chart. The expected values come from the
//! rule files of the embedded catalogue: LateralBuoy.lua (viewing group
//! 27010, drawing priority 24, BOYCAN11 for a green can buoy, BOYLAT23 with
//! simplified symbols) and DepthArea.lua with SEABED01.lua (viewing group
//! 13030, drawing priority 3, the four-shade colours).

const std = @import("std");
const s57 = @import("s57");
const portray = @import("portray");

const write = s57.write;

/// A depth area DRVAL1 3, DRVAL2 5 and a green can buoy (BOYSHP 2, COLOUR
/// 4, CATLAM 2) inside it.
fn buoyChart(gpa: std.mem.Allocator) !write.Builder {
    var b = try write.Builder.init(gpa, .{ .dsnm = "TEST01.000", .isdt = "20261221", .params = .{ .cscl = 12000 } });
    errdefer b.deinit();
    _ = try b.area(try b.objectCode("DEPARE"), &.{&.{
        .{ .lon = -76.48, .lat = 38.94 },
        .{ .lon = -76.46, .lat = 38.94 },
        .{ .lon = -76.46, .lat = 38.96 },
        .{ .lon = -76.48, .lat = 38.96 },
        .{ .lon = -76.48, .lat = 38.94 },
    }}, &.{
        .{ .code = try b.attributeCode("DRVAL1"), .value = "3" },
        .{ .code = try b.attributeCode("DRVAL2"), .value = "5" },
    });
    _ = try b.point(try b.objectCode("BOYLAT"), .{ .lon = -76.47, .lat = 38.95 }, &.{
        .{ .code = try b.attributeCode("BOYSHP"), .value = "2" },
        .{ .code = try b.attributeCode("COLOUR"), .value = "4" },
        .{ .code = try b.attributeCode("CATLAM"), .value = "2" },
    });
    return b;
}

fn only(items: []const portray.Item, kind: portray.Item.Kind) !portray.Item {
    var found: ?portray.Item = null;
    for (items) |it| if (it.kind == kind) {
        if (found != null) return error.MoreThanOne;
        found = it;
    };
    return found orelse error.NoItem;
}

test "a lateral buoy shows the can buoy symbol of the rule file" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try buoyChart(std.testing.allocator);
    defer b.deinit();

    const paper = try portray.feature(a, b.cell(), .{}, .{});
    try std.testing.expectEqual(@as(usize, 2), paper.features.len);
    try std.testing.expectEqualStrings("DepthArea", paper.features[0].s101_class);
    try std.testing.expectEqualStrings("LateralBuoy", paper.features[1].s101_class);
    const sym = try only(paper.features[1].items, .symbol);
    try std.testing.expectEqualStrings("BOYCAN11", sym.id);
    try std.testing.expectEqualStrings("27010", sym.viewing_group);
    try std.testing.expectEqual(@as(i32, 24), sym.priority);
    try std.testing.expectEqualStrings("UnderRadar", sym.plane);

    const simple = try portray.feature(a, b.cell(), .{ .simplified_symbols = true }, .{});
    const ssym = try only(simple.features[1].items, .symbol);
    try std.testing.expectEqualStrings("BOYLAT23", ssym.id);
    try std.testing.expectEqualStrings("27010", ssym.viewing_group);
    try std.testing.expectEqual(@as(i32, 24), ssym.priority);
}

test "the fill of a depth area follows the safety contour" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try buoyChart(std.testing.allocator);
    defer b.deinit();

    // Four shades, ShallowContour 2. A safety contour above DRVAL2 makes the
    // area shallow: DEPMS, and the pattern DIAMOND1 in viewing group 90000.
    const above = try portray.feature(a, b.cell(), .{ .four_shades = true, .safety_contour = 10, .shallow_contour = 2, .deep_contour = 30 }, .{});
    const f1 = try only(above.features[0].items, .fill);
    try std.testing.expectEqualStrings("DEPMS", f1.color);
    try std.testing.expectEqualStrings("13030", f1.viewing_group);
    try std.testing.expectEqual(@as(i32, 3), f1.priority);
    const pat = try only(above.features[0].items, .pattern);
    try std.testing.expectEqualStrings("DIAMOND1", pat.id);
    try std.testing.expectEqualStrings("90000", pat.viewing_group);
    try std.testing.expectEqual(@as(i32, 9), pat.priority);

    // A safety contour below DRVAL1 makes the area safe: DEPMD, no pattern.
    const below = try portray.feature(a, b.cell(), .{ .four_shades = true, .safety_contour = 2.5, .shallow_contour = 2, .deep_contour = 30 }, .{});
    const f2 = try only(below.features[0].items, .fill);
    try std.testing.expectEqualStrings("DEPMD", f2.color);
    try std.testing.expectError(error.NoItem, only(below.features[0].items, .pattern));
}

test "portray.feature gives the instructions of portray.cell over the written chart" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try buoyChart(std.testing.allocator);
    defer b.deinit();

    for ([_]portray.Context{ .{}, .{ .safety_contour = 10, .shallow_contour = 2 }, .{ .simplified_symbols = true } }) |ctx| {
        const r = try portray.feature(a, b.cell(), ctx, .{});
        const parsed = try s57.parseCell(a, try write.writeCell(a, b.cell(), null));
        const streams = try portray.portrayCellWith(a, &parsed, "", ctx);
        try std.testing.expectEqual(b.cell().features.len, parsed.features.len);
        for (b.cell().features, parsed.features, 0..) |want, got, i| {
            try std.testing.expectEqual(want.rcid, got.rcid);
            const s = streams[i] orelse return error.NoStream;
            const fi = r.features[i].instructions orelse return error.NoStream;
            try std.testing.expectEqualStrings(s, fi);
        }
    }
}

test "the timings of portray.feature" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var b = try buoyChart(std.testing.allocator);
    defer b.deinit();

    // The first call loads the rules. The second call is the cost of an edit.
    _ = try portray.feature(arena.allocator(), b.cell(), .{}, .{});
    const t = (try portray.feature(arena.allocator(), b.cell(), .{}, .{})).timings;
    try std.testing.expect(t.write_ns > 0);
    try std.testing.expect(t.parse_ns > 0);
    try std.testing.expect(t.adapt_ns > 0);
    try std.testing.expect(t.rules_ns > 0);
    try std.testing.expect(t.total_ns > 0);
    try std.testing.expect(t.total_ns >= t.write_ns + t.parse_ns + t.adapt_ns + t.rules_ns);
    // A passing test binary has no stderr output. Set TILE57_TIMINGS to print the cost.
    if (std.c.getenv("TILE57_TIMINGS") != null)
        std.debug.print("portray.feature, 2 features: write {d} ns, parse {d} ns, adapt {d} ns, rules {d} ns, total {d} ns\n", .{ t.write_ns, t.parse_ns, t.adapt_ns, t.rules_ns, t.total_ns });
}

test "an unknown object class gives the error of the writer" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try buoyChart(std.testing.allocator);
    defer b.deinit();

    const feats = try a.dupe(s57.Feature, b.cell().features);
    feats[1].objl = 9999;
    var cell = b.cell();
    cell.features = feats;
    try std.testing.expectError(error.UnknownObjectClass, portray.feature(a, cell, .{}, .{}));
}

/// The events of `kind` in `events`.
fn count(events: []const portray.TraceEvent, kind: std.meta.Tag(portray.TraceEvent)) usize {
    var n: usize = 0;
    for (events) |ev| {
        if (ev == kind) n += 1;
    }
    return n;
}

test "the trace option gives the rule trace of each feature" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try buoyChart(std.testing.allocator);
    defer b.deinit();

    const r = try portray.feature(a, b.cell(), .{}, .{ .trace = true });
    const buoy = r.features[1];
    try std.testing.expectEqualStrings("LateralBuoy", buoy.s101_class);
    try std.testing.expectEqualStrings("BOYCAN11", (try only(buoy.items, .symbol)).id);
    const ev = buoy.trace;
    try std.testing.expectEqualStrings("LateralBuoy", ev[0].rule.name);
    try std.testing.expect(std.mem.endsWith(u8, ev[0].rule.source, "LateralBuoy.lua"));
    try std.testing.expectEqual(@as(usize, 1), count(ev, .rule));
    try std.testing.expect(count(ev, .attr) >= 1);
    try std.testing.expectEqual(@as(usize, 0), count(ev, .err));
    // The rule reads the shape of the buoy.
    var shape = false;
    for (ev) |e| if (e == .attr and std.mem.eql(u8, e.attr.code, "buoyShape")) {
        try std.testing.expectEqualStrings("2", e.attr.value.?);
        shape = true;
    };
    try std.testing.expect(shape);
    // One emit event: the instruction text of the feature.
    try std.testing.expectEqual(@as(usize, 1), count(ev, .emit));
    for (ev) |e| if (e == .emit) try std.testing.expectEqualStrings(buoy.instructions.?, e.emit.text);
    // The depth area has its own trace.
    try std.testing.expectEqualStrings("DepthArea", r.features[0].trace[0].rule.name);
    for (r.features[0].trace) |e| if (e == .emit) try std.testing.expectEqualStrings(r.features[0].instructions.?, e.emit.text);
}

test "without the trace option the result has no trace and the same instructions" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try buoyChart(std.testing.allocator);
    defer b.deinit();

    for ([_]portray.Context{ .{}, .{ .safety_contour = 10, .shallow_contour = 2 }, .{ .simplified_symbols = true } }) |ctx| {
        const off = try portray.feature(a, b.cell(), ctx, .{});
        const on = try portray.feature(a, b.cell(), ctx, .{ .trace = true });
        try std.testing.expectEqual(off.features.len, on.features.len);
        for (off.features, on.features) |x, y| {
            try std.testing.expectEqual(@as(usize, 0), x.trace.len);
            try std.testing.expect(y.trace.len > 0);
            try std.testing.expectEqualStrings(x.s101_class, y.s101_class);
            try std.testing.expectEqualStrings(x.instructions.?, y.instructions.?);
        }
    }
}

/// A named lateral buoy (red-green-red can, BOYSHP 2) with a topmark and a
/// light at the same point. With `related`, the buoy points at both, in the
/// NOAA form: the FFPT is on the aid, RIND slave.
fn aidChart(gpa: std.mem.Allocator, related: bool) !write.Builder {
    var b = try write.Builder.init(gpa, .{ .dsnm = "TEST02.000", .isdt = "20261221", .params = .{ .cscl = 12000 } });
    errdefer b.deinit();
    const at: write.Point = .{ .lon = -76.47, .lat = 38.95 };
    const colour = try b.attributeCode("COLOUR");
    const buoy = try b.point(try b.objectCode("BOYLAT"), at, &.{
        .{ .code = try b.attributeCode("BOYSHP"), .value = "2" },
        .{ .code = colour, .value = "3,4,3" },
        .{ .code = try b.attributeCode("CATLAM"), .value = "3" },
        .{ .code = try b.attributeCode("OBJNAM"), .value = "R 2" },
    });
    const topmark = try b.point(try b.objectCode("TOPMAR"), at, &.{
        .{ .code = try b.attributeCode("TOPSHP"), .value = "2" },
        .{ .code = colour, .value = "3" },
    });
    const light = try b.point(try b.objectCode("LIGHTS"), at, &.{
        .{ .code = colour, .value = "3" },
        .{ .code = try b.attributeCode("LITCHR"), .value = "2" },
        .{ .code = try b.attributeCode("SIGPER"), .value = "4" },
    });
    if (related) {
        try b.relate(buoy, topmark, .slave);
        try b.relate(buoy, light, .slave);
    }
    return b;
}

/// The count of the "assoc" spatial queries of `events`, summed.
fn assocFound(events: []const portray.TraceEvent) u32 {
    var n: u32 = 0;
    for (events) |e| if (e == .spatial and std.mem.eql(u8, e.spatial.kind, "assoc")) {
        n += e.spatial.count;
    };
    return n;
}

test "a buoy with a related topmark and light: each feature as portray.cell gives it" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try aidChart(std.testing.allocator, true);
    defer b.deinit();

    const parsed = try s57.parseCell(a, try write.writeCell(a, b.cell(), null));
    try std.testing.expectEqual(@as(usize, 2), parsed.features[0].frefs.len);
    for ([_]portray.Context{ .{}, .{ .simplified_symbols = true } }) |ctx| {
        const streams = try portray.portrayCellWith(a, &parsed, "", ctx);
        for ([_]bool{ false, true }) |traced| {
            const r = try portray.feature(a, b.cell(), ctx, .{ .trace = traced });
            try std.testing.expectEqual(@as(usize, 3), r.features.len);
            for (b.cell().features, parsed.features, r.features, 0..) |want, got, fr, i| {
                try std.testing.expectEqual(want.rcid, got.rcid);
                if (streams[i]) |s| {
                    try std.testing.expectEqualStrings(s, fr.instructions orelse return error.NoStream);
                } else try std.testing.expect(fr.instructions == null);
            }
        }
    }

    // The rules see the links: the text placement of the named buoy asks
    // for its equipment, and finds the light. With no links it finds none.
    const linked = try portray.feature(a, b.cell(), .{}, .{ .trace = true });
    try std.testing.expectEqualStrings("LateralBuoy", linked.features[0].s101_class);
    try std.testing.expect(assocFound(linked.features[0].trace) >= 1);
    var u = try aidChart(std.testing.allocator, false);
    defer u.deinit();
    const loose = try portray.feature(a, u.cell(), .{}, .{ .trace = true });
    try std.testing.expectEqual(@as(u32, 0), assocFound(loose.features[0].trace));
}

fn attribute(attrs: []const portray.Attribute, code: []const u8) !portray.Attribute {
    for (attrs) |at| if (std.mem.eql(u8, at.code, code)) return at;
    return error.NoAttribute;
}

test "the S-101 view of a buoy: the class and the attribute tree" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try aidChart(std.testing.allocator, true);
    defer b.deinit();

    const r = try portray.feature(a, b.cell(), .{}, .{});
    const buoy = r.features[0];
    try std.testing.expectEqualStrings("LateralBuoy", buoy.s101_class);
    // A list attribute: one value for each item, as the rules read it.
    const colour = try attribute(buoy.s101_attrs, "colour");
    try std.testing.expect(!colour.complex);
    try std.testing.expectEqual(@as(usize, 3), colour.values.len);
    for (colour.values, [_][]const u8{ "3", "4", "3" }) |got, want| try std.testing.expectEqualStrings(want, got);
    try std.testing.expectEqualStrings("2", (try attribute(buoy.s101_attrs, "buoyShape")).values[0]);
    // A complex attribute: the topmark at the same point, one instance with
    // its shape and colour.
    const topmark = try attribute(buoy.s101_attrs, "topmark");
    try std.testing.expect(topmark.complex);
    try std.testing.expectEqual(@as(usize, 0), topmark.values.len);
    try std.testing.expectEqual(@as(usize, 1), topmark.instances.len);
    try std.testing.expectEqualStrings("2", (try attribute(topmark.instances[0], "topmarkDaymarkShape")).values[0]);
    try std.testing.expectEqualStrings("3", (try attribute(topmark.instances[0], "colour")).values[0]);
    // A text value stays whole.
    const name = try attribute(buoy.s101_attrs, "featureName");
    try std.testing.expect(name.complex);
    try std.testing.expectEqualStrings("R 2", (try attribute(name.instances[0], "name")).values[0]);

    // The topmark has no S-101 class of its own: no view.
    try std.testing.expectEqualStrings("", r.features[1].s101_class);
    try std.testing.expectEqual(@as(usize, 0), r.features[1].s101_attrs.len);
}

test "the timings of portray.feature with the trace off and on" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var b = try aidChart(std.testing.allocator, true);
    defer b.deinit();

    // The first call loads the rules. Take the best of 5 calls of each.
    _ = try portray.feature(arena.allocator(), b.cell(), .{}, .{});
    var off: u64 = std.math.maxInt(u64);
    var on: u64 = std.math.maxInt(u64);
    for (0..5) |_| {
        off = @min(off, (try portray.feature(arena.allocator(), b.cell(), .{}, .{})).timings.total_ns);
        on = @min(on, (try portray.feature(arena.allocator(), b.cell(), .{}, .{ .trace = true })).timings.total_ns);
    }
    try std.testing.expect(off > 0 and on > 0);
    // A passing test binary has no stderr output. Set TILE57_TIMINGS to print the cost.
    if (std.c.getenv("TILE57_TIMINGS") != null)
        std.debug.print("portray.feature, 3 features: total {d} ns with the trace off, {d} ns with the trace on\n", .{ off, on });
}

test "cellFeatures gives the features of a parsed chart, in the order of the indexes" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try aidChart(std.testing.allocator, true);
    defer b.deinit();

    const parsed = try s57.parseCell(a, try write.writeCell(a, b.cell(), null));
    const ctx: portray.Context = .{ .simplified_symbols = true };
    const want = try portray.feature(a, b.cell(), ctx, .{});
    const streams = try portray.portrayCellWith(a, &parsed, "", ctx);
    for ([_]bool{ false, true }) |traced| {
        const r = try portray.cellFeatures(a, &parsed, &.{ 2, 0 }, ctx, .{ .trace = traced });
        try std.testing.expectEqual(@as(usize, 2), r.features.len);
        for (r.features, [_]usize{ 2, 0 }) |got, fi| {
            try std.testing.expectEqualStrings(want.features[fi].s101_class, got.s101_class);
            try std.testing.expectEqualStrings(streams[fi].?, got.instructions.?);
            try std.testing.expectEqual(want.features[fi].items.len, got.items.len);
            try std.testing.expectEqual(traced, got.trace.len > 0);
        }
        try std.testing.expect(!std.mem.eql(u8, r.features[0].s101_class, r.features[1].s101_class));
        try std.testing.expectEqual(@as(u64, 0), r.timings.write_ns);
    }
    try std.testing.expectError(error.NoFeature, portray.cellFeatures(a, &parsed, &.{3}, ctx, .{}));
}

fn has(stream: ?[]const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, stream orelse return false, needle) != null;
}

const Prim = enum { point, line, area };

/// The stream of one feature of class `obj` with `attrs`.
fn streamOf(arena: std.mem.Allocator, obj: []const u8, prim: Prim, attrs: []const [2][]const u8) ![]const u8 {
    const gpa = std.testing.allocator;
    var b = try write.Builder.init(gpa, .{ .dsnm = "TEST02.000", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    var list = std.ArrayList(s57.Attr).empty;
    for (attrs) |at| try list.append(arena, .{ .code = try b.attributeCode(at[0]), .value = at[1] });
    const ring = [_]write.Point{
        .{ .lon = -76.48, .lat = 38.94 }, .{ .lon = -76.46, .lat = 38.94 },
        .{ .lon = -76.46, .lat = 38.96 }, .{ .lon = -76.48, .lat = 38.94 },
    };
    const code = try b.objectCode(obj);
    _ = switch (prim) {
        .point => try b.point(code, ring[0], list.items),
        .line => try b.line(code, ring[0..3], list.items),
        .area => try b.area(code, &.{&ring}, list.items),
    };
    const bytes = try b.write(gpa, null);
    defer gpa.free(bytes);
    var cell = try s57.parseCell(gpa, bytes);
    defer cell.deinit();
    portray.setQuiet(true);
    const streams = try portray.portrayCell(arena, &cell, "");
    return arena.dupe(u8, streams[0] orelse return error.NoStream);
}

test "the safe clearance of an overhead cable is its text, before the fixed clearance" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const safe = try streamOf(a, "CBLOHD", .line, &.{ .{ "CATCBL", "3" }, .{ "VERCSA", "38.5" } });
    try std.testing.expect(has(safe, "LineInstruction:CBLOHD01"));
    try std.testing.expect(has(safe, "TextInstruction:sf clr 38.5"));
    const both = try streamOf(a, "CBLOHD", .line, &.{ .{ "VERCLR", "45" }, .{ "VERCSA", "38.5" } });
    try std.testing.expect(has(both, "TextInstruction:sf clr 38.5"));
    try std.testing.expect(!has(both, "clr 45"));
    // Control: the fixed clearance alone.
    const fixed = try streamOf(a, "CBLOHD", .line, &.{.{ "VERCLR", "45" }});
    try std.testing.expect(has(fixed, "TextInstruction:clr 45.0"));
}

test "a feature with a radar reflector is radar conspicuous" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "1", "2", "3" }, [_]bool{ true, false, true }) |conrad, want| {
        const coast = try streamOf(a, "COALNE", .line, &.{.{ "CONRAD", conrad }});
        try std.testing.expectEqual(want, has(coast, "LineStyle:_simple_,,0.96,CHMGF"));
        const cable = try streamOf(a, "CBLOHD", .line, &.{.{ "CONRAD", conrad }});
        try std.testing.expectEqual(want, has(cable, "PointInstruction:RACNSP01"));
    }
}

test "a telephone cable and a telegraph cable are telecommunications cables" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "1", "4", "5" }, [_][]const u8{ "CBLSUB06", "CBLSUB07", "CBLSUB07" }) |catcbl, line| {
        const stream = try streamOf(a, "CBLSUB", .line, &.{.{ "CATCBL", catcbl }});
        try std.testing.expect(has(stream, try std.fmt.allocPrint(a, "LineInstruction:{s}", .{line})));
    }
}

test "an offshore production area has the symbol of what it produces" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "9", "8", "1" }, [_][]const u8{ "WNDFRM52", "TNKFRM", "CTYARE51" }) |catpra, symbol| {
        const stream = try streamOf(a, "OSPARE", .area, &.{.{ "CATPRA", catpra }});
        try std.testing.expect(has(stream, try std.fmt.allocPrint(a, "PointInstruction:{s}", .{symbol})));
        // The category of a production area on land is not one of its attributes.
        const land = try streamOf(a, "PRDARE", .area, &.{.{ "CATPRA", catpra }});
        try std.testing.expect(!has(land, "CTYARE51"));
    }
}

test "the bake keeps a data-quality zone of each depth range" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The safety contour of the bake is 30 m, and the zone ends at 10 m.
    const attrs = [_]s57.Attr{ .{ .code = s57.ATTR_CATZOC, .value = "2" }, .{ .code = s57.ATTR_DRVAL1, .value = "0" }, .{ .code = s57.ATTR_DRVAL2, .value = "10" } };
    const feats = [_]s57.Feature{.{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 308, .attrs = &attrs }};
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
    defer cell.arena.deinit();
    portray.setQuiet(true);
    const baked = try portray.portrayCellVariants(a, &cell, "");
    try std.testing.expect(has(baked.base[0], "AreaFillReference:DQUALA21"));
    // A view has the settings of the mariner, so its rule keeps the range.
    try std.testing.expect(!has((try portray.portrayCell(a, &cell, ""))[0], "DQUALA21"));
    try std.testing.expect(has((try portray.portrayCellWith(a, &cell, "", .{ .safety_contour = 10 }))[0], "DQUALA21"));
}

test "each rhythm of a light has its own signal group" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The combinations and the groups are the examples of S-57 Appendix A,
    // chapter 2, attribute SIGGRP. LITDSN02.lua leaves out () and (1).
    const rows = [_]struct { litchr: []const u8, siggrp: []const u8, text: []const u8, n: usize }{
        .{ .litchr = "25", .siggrp = "(6)(1)", .text = "Q(6)+LFl", .n = 2 },
        .{ .litchr = "14", .siggrp = "(2)(3)", .text = "Fl(2)+LFl(3)", .n = 2 },
        .{ .litchr = "2", .siggrp = "(2+1)", .text = "Fl(2+1)", .n = 1 },
        .{ .litchr = "2", .siggrp = "(2)", .text = "Fl(2)", .n = 1 },
    };
    for (rows) |row| {
        var b = try write.Builder.init(std.testing.allocator, .{ .dsnm = "TEST03.000", .isdt = "20261221", .params = .{ .cscl = 12000 } });
        defer b.deinit();
        _ = try b.point(try b.objectCode("LIGHTS"), .{ .lon = -76.47, .lat = 38.95 }, &.{
            .{ .code = try b.attributeCode("COLOUR"), .value = "1" },
            .{ .code = try b.attributeCode("LITCHR"), .value = row.litchr },
            .{ .code = try b.attributeCode("SIGGRP"), .value = row.siggrp },
            .{ .code = try b.attributeCode("SIGPER"), .value = "15" },
        });
        const r = try portray.feature(a, b.cell(), .{}, .{});
        const rhythm = try attribute(r.features[0].s101_attrs, "rhythmOfLight");
        try std.testing.expectEqual(row.n, (try attribute(rhythm.instances[0], "signalGroup")).values.len);
        try std.testing.expectEqualStrings(
            try std.fmt.allocPrint(a, "{s} W 15s", .{row.text}),
            (try only(r.features[0].items, .text)).id,
        );
    }
}

/// The portrayal of lights at one point, one light for each entry of `lights`.
/// An entry has pairs of an attribute acronym and its value.
fn lightsAtOnePoint(a: std.mem.Allocator, lights: []const []const [2][]const u8) !portray.Result {
    portray.setQuiet(true);
    var b = try write.Builder.init(std.testing.allocator, .{ .dsnm = "TEST04.000", .isdt = "20261222", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    for (lights) |pairs| {
        const attrs = try a.alloc(s57.Attr, pairs.len);
        for (pairs, attrs) |p, *at| at.* = .{ .code = try b.attributeCode(p[0]), .value = p[1] };
        _ = try b.point(try b.objectCode("LIGHTS"), .{ .lon = -76.47, .lat = 38.95 }, attrs);
    }
    return portray.feature(a, b.cell(), .{}, .{});
}

/// Whether the instruction stream of `f` has the text `want`.
fn draws(f: anytype, want: []const u8) !bool {
    return std.mem.indexOf(u8, f.instructions orelse return error.NoStream, want) != null;
}

test "a directional light with no ORIENT shows the question mark" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const r = try lightsAtOnePoint(arena.allocator(), &.{
        &.{ .{ "CATLIT", "1" }, .{ "COLOUR", "1" }, .{ "LITCHR", "1" }, .{ "VALNMR", "5" } },
    });
    try std.testing.expectEqualStrings("LightSectored", r.features[0].s101_class);
    try std.testing.expectEqualStrings("QUESMRK1", (try only(r.features[0].items, .symbol)).id);
    try std.testing.expectEqualStrings("F W 5M", (try only(r.features[0].items, .text)).id);
    try std.testing.expect(!try draws(r.features[0], "AugmentedRay:"));
}

test "a light whose limits make no sector shows as an all-round light" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const limits = [_][2][]const u8{ .{ "0", "360" }, .{ "360", "0" }, .{ "45", "45" }, .{ "45.50", "45.5" }, .{ "45", "" } };
    for (limits) |l| {
        const r = try lightsAtOnePoint(a, &.{
            &.{ .{ "SECTR1", l[0] }, .{ "SECTR2", l[1] }, .{ "COLOUR", "3" }, .{ "LITCHR", "7" }, .{ "VALNMR", "8" } },
            &.{ .{ "SECTR1", l[0] }, .{ "SECTR2", l[1] }, .{ "COLOUR", "3" }, .{ "LITCHR", "7" }, .{ "VALNMR", "18" } },
        });
        for (r.features) |f| {
            try std.testing.expectEqualStrings("LightAllAround", f.s101_class);
            try std.testing.expect(!try draws(f, "AugmentedRay:"));
        }
        // Below 10 M the light has the flare. From 10 M it has the full ring.
        try std.testing.expectEqualStrings("LIGHTS11", (try only(r.features[0].items, .symbol)).id);
        try std.testing.expect(!try draws(r.features[0], "ArcByRadius:"));
        try std.testing.expect(try draws(r.features[1], "ArcByRadius:0,0,26,0,360"));
    }
    // A narrow sector and a sector of nearly a full circle are sectors.
    for ([_][2][]const u8{ .{ "41.5", "41.51" }, .{ "0", "359.99" }, .{ "350", "10" } }) |l| {
        const r = try lightsAtOnePoint(a, &.{&.{ .{ "SECTR1", l[0] }, .{ "SECTR2", l[1] }, .{ "COLOUR", "3" }, .{ "LITCHR", "7" } }});
        try std.testing.expectEqualStrings("LightSectored", r.features[0].s101_class);
        try std.testing.expect(try draws(r.features[0], "ArcByRadius:0,0,20,"));
    }
}

test "a moire effect light shows its line, its bearing, and the moire symbol" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try lightsAtOnePoint(a, &.{
        &.{ .{ "CATLIT", "16" }, .{ "ORIENT", "45" }, .{ "COLOUR", "6" }, .{ "LITCHR", "1" }, .{ "VALNMR", "1" } },
        &.{ .{ "CATLIT", "16" }, .{ "COLOUR", "6" }, .{ "LITCHR", "1" }, .{ "VALNMR", "1" } },
        &.{ .{ "CATLIT", "1" }, .{ "ORIENT", "45" }, .{ "COLOUR", "6" }, .{ "LITCHR", "1" }, .{ "VALNMR", "1" } },
    });
    // ORIENT is from seaward, so the line and the flare point to 225.
    const moire = r.features[0];
    try std.testing.expectEqualStrings("LightSectored", moire.s101_class);
    try std.testing.expect(try draws(moire, "AugmentedRay:GeographicCRS,225"));
    try std.testing.expect(try draws(moire, "PointInstruction:LIGHTS13"));
    try std.testing.expect(try draws(moire, "PointInstruction:MOIRE01"));
    try std.testing.expect(try draws(moire, "045 deg"));
    // With no ORIENT it has the question mark and the moire symbol.
    try std.testing.expect(try draws(r.features[1], "PointInstruction:QUESMRK1"));
    try std.testing.expect(try draws(r.features[1], "PointInstruction:MOIRE01"));
    // A directional light has no moire symbol.
    try std.testing.expect(!try draws(r.features[2], "MOIRE01"));
}

test "the arc of the narrower of two sectors that overlap has a radius of 25 mm" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Two sectors at one point, as SECTR1 and SECTR2, and the radius of each.
    const rows = [_]struct { one: [2][]const u8, two: [2][]const u8, r1: []const u8, r2: []const u8 }{
        .{ .one = .{ "10", "190" }, .two = .{ "60", "80" }, .r1 = "20", .r2 = "25" }, // inside
        .{ .one = .{ "10", "100" }, .two = .{ "90", "110" }, .r1 = "20", .r2 = "25" }, // across one limit
        .{ .one = .{ "350", "10" }, .two = .{ "300", "60" }, .r1 = "25", .r2 = "20" }, // across north
        .{ .one = .{ "10", "190" }, .two = .{ "10", "20" }, .r1 = "20", .r2 = "25" }, // one limit in common, inside
        .{ .one = .{ "10", "100.1" }, .two = .{ "100.1", "130" }, .r1 = "20", .r2 = "20" }, // side by side
        .{ .one = .{ "270", "360" }, .two = .{ "0", "30" }, .r1 = "20", .r2 = "20" }, // side by side at north
        .{ .one = .{ "10", "100" }, .two = .{ "10", "100" }, .r1 = "20", .r2 = "20" }, // the same sector
        .{ .one = .{ "0", "360" }, .two = .{ "10", "100" }, .r1 = "26", .r2 = "20" }, // an all-round light
    };
    for (rows) |row| {
        const r = try lightsAtOnePoint(a, &.{
            &.{ .{ "SECTR1", row.one[0] }, .{ "SECTR2", row.one[1] }, .{ "COLOUR", "3" }, .{ "LITCHR", "7" }, .{ "VALNMR", "12" } },
            &.{ .{ "SECTR1", row.two[0] }, .{ "SECTR2", row.two[1] }, .{ "COLOUR", "1" }, .{ "LITCHR", "7" }, .{ "VALNMR", "12" } },
        });
        for (r.features, [_][]const u8{ row.r1, row.r2 }) |f, radius|
            try std.testing.expect(try draws(f, try std.fmt.allocPrint(a, "ArcByRadius:0,0,{s},", .{radius})));
    }

    // A wider sector at another point has no effect.
    portray.setQuiet(true);
    var b = try write.Builder.init(std.testing.allocator, .{ .dsnm = "TEST05.000", .isdt = "20261222", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    for ([_][3][]const u8{ .{ "10", "190", "3" }, .{ "60", "80", "1" } }, [_]f64{ -76.47, -76.46 }) |l, lon|
        _ = try b.point(try b.objectCode("LIGHTS"), .{ .lon = lon, .lat = 38.95 }, &.{
            .{ .code = try b.attributeCode("SECTR1"), .value = l[0] },
            .{ .code = try b.attributeCode("SECTR2"), .value = l[1] },
            .{ .code = try b.attributeCode("COLOUR"), .value = l[2] },
        });
    const apart = try portray.feature(a, b.cell(), .{}, .{});
    for (apart.features) |f| try std.testing.expect(try draws(f, "ArcByRadius:0,0,20,"));
}

const Shown = struct { class: []const u8, symbols: []const u8, texts: []const u8, lines: usize };

/// The S-101 class, the symbols, the texts, and the number of lines of one
/// feature. `prim` is 1, 2, or 3, and `attrs` is "ACRONYM=value ...".
fn resultOf(a: std.mem.Allocator, class: []const u8, prim: u8, attrs: []const u8, ctx: portray.Context) !portray.FeatureResult {
    var b = try write.Builder.init(a, .{ .dsnm = "TEST01.000", .isdt = "20261221", .params = .{ .cscl = 12000 } });
    var list = std.ArrayList(s57.Attr).empty;
    var it = std.mem.tokenizeScalar(u8, attrs, ' ');
    while (it.next()) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=').?;
        try list.append(a, .{ .code = try b.attributeCode(pair[0..eq]), .value = pair[eq + 1 ..] });
    }
    const objl = try b.objectCode(class);
    _ = switch (prim) {
        1 => try b.point(objl, .{ .lon = -76.47, .lat = 38.95 }, list.items),
        2 => try b.line(objl, &.{ .{ .lon = -76.48, .lat = 38.95 }, .{ .lon = -76.46, .lat = 38.95 } }, list.items),
        else => try b.area(objl, &.{&.{
            .{ .lon = -76.48, .lat = 38.94 },
            .{ .lon = -76.46, .lat = 38.94 },
            .{ .lon = -76.46, .lat = 38.96 },
            .{ .lon = -76.48, .lat = 38.94 },
        }}, list.items),
    };
    portray.setQuiet(true);
    const r = try portray.feature(a, b.cell(), ctx, .{});
    return r.features[0];
}

fn shownOf(a: std.mem.Allocator, class: []const u8, prim: u8, attrs: []const u8, ctx: portray.Context) !Shown {
    return shown(a, try resultOf(a, class, prim, attrs, ctx));
}

fn shown(a: std.mem.Allocator, f: anytype) !Shown {
    var symbols = std.ArrayList(u8).empty;
    var texts = std.ArrayList(u8).empty;
    var lines: usize = 0;
    for (f.items) |i| switch (i.kind) {
        .symbol => {
            if (symbols.items.len > 0) try symbols.append(a, ' ');
            try symbols.appendSlice(a, i.id);
        },
        .text => {
            if (texts.items.len > 0) try texts.append(a, '|');
            try texts.appendSlice(a, i.id);
        },
        .line => lines += 1,
        else => {},
    };
    return .{ .class = f.s101_class, .symbols = symbols.items, .texts = texts.items, .lines = lines };
}

const Row = struct { []const u8, u8, []const u8, []const u8, []const u8 };

fn expectClasses(rows: []const Row) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for (rows) |r| {
        errdefer std.debug.print("{s} prim {d} {s}\n", .{ r[0], r[1], r[2] });
        const got = try shownOf(arena.allocator(), r[0], r[1], r[2], .{});
        try std.testing.expectEqualStrings(r[3], got.class);
        try std.testing.expectEqualStrings(r[4], got.symbols);
    }
}

test "OBSTRN with CATOBS 7 is a foul ground, but a line of it stays an obstruction" {
    try expectClasses(&.{
        .{ "OBSTRN", 1, "CATOBS=7", "FoulGround", "FOULGND1" },
        .{ "OBSTRN", 1, "CATOBS=7 VALSOU=14.2", "FoulGround", "FOULGND1" },
        .{ "OBSTRN", 3, "CATOBS=7", "FoulGround", "FOULGD51" },
    });
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for ([_]struct { u8, []const u8 }{ .{ 2, "CATOBS=7" }, .{ 1, "CATOBS=6 VALSOU=3" } }) |r| {
        const got = try shownOf(arena.allocator(), "OBSTRN", r[0], r[1], .{});
        try std.testing.expectEqualStrings("Obstruction", got.class);
    }
}

test "a point LNDMRK with CATLMK 19 is a wind turbine" {
    try expectClasses(&.{
        .{ "LNDMRK", 1, "CATLMK=19", "WindTurbine", "WIMCON01" },
        .{ "LNDMRK", 1, "CATLMK=19 CONVIS=1", "WindTurbine", "WIMCON11" },
    });
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for ([_]struct { u8, []const u8 }{ .{ 3, "CATLMK=19" }, .{ 1, "CATLMK=18" }, .{ 1, "CATLMK=17,19" } }) |r| {
        const got = try shownOf(arena.allocator(), "LNDMRK", r[0], r[1], .{});
        try std.testing.expectEqualStrings("Landmark", got.class);
    }
}

test "WEDKLP with CATWED 3 is sea grass" {
    try expectClasses(&.{
        .{ "WEDKLP", 1, "CATWED=3", "Seagrass", "SEAGRASS" },
        .{ "WEDKLP", 3, "CATWED=3", "Seagrass", "SEAGRASS" },
        .{ "WEDKLP", 1, "CATWED=1", "WeedKelp", "WEDKLP03" },
    });
}

test "a blue and yellow striped warning buoy marks a new wreck" {
    try expectClasses(&.{
        .{ "BOYSPP", 1, "BOYSHP=4 CATSPM=27 COLOUR=5,6 COLPAT=2", "EmergencyWreckMarkingBuoy", "BOYPIL60" },
        .{ "BOYSPP", 1, "BOYSHP=4 CATSPM=27 COLOUR=6,5 COLPAT=2", "EmergencyWreckMarkingBuoy", "BOYPIL60" },
        .{ "BOYSPP", 1, "BOYSHP=5 CATSPM=27 COLOUR=5,6 COLPAT=2", "EmergencyWreckMarkingBuoy", "BOYSPR60" },
        .{ "BOYSPP", 1, "BOYSHP=1 CATSPM=27 COLOUR=5,6 COLPAT=2", "EmergencyWreckMarkingBuoy", "BOYGEN03" },
    });
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{
        "BOYSHP=4 CATSPM=27 COLOUR=5,6 COLPAT=1", // bands
        "BOYSHP=4 CATSPM=27 COLOUR=5,6,5 COLPAT=2",
        "BOYSHP=4 CATSPM=27 COLOUR=6 COLPAT=2",
        "BOYSHP=4 CATSPM=1 COLOUR=5,6 COLPAT=2",
        "BOYSHP=7 CATSPM=27 COLOUR=5,6 COLPAT=2", // a super-buoy
        "CATSPM=27 COLOUR=5,6 COLPAT=2",
    }) |attrs| {
        const got = try shownOf(arena.allocator(), "BOYSPP", 1, attrs, .{});
        try std.testing.expectEqualStrings("SpecialPurposeGeneralBuoy", got.class);
    }
}

test "a distance mark is visible for each CATDIS but 1" {
    try expectClasses(&.{
        .{ "DISMAR", 1, "", "DistanceMark", "DISMAR06" },
        .{ "DISMAR", 1, "CATDIS=1", "DistanceMark", "DISMAR06" },
        .{ "DISMAR", 1, "CATDIS=2", "DistanceMark", "DISMAR07" },
        .{ "DISMAR", 1, "CATDIS=3", "DistanceMark", "DISMAR07" },
        .{ "DISMAR", 1, "CATDIS=4", "DistanceMark", "DISMAR07" },
    });
}

test "a distance mark on a structure has no symbol of its own" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    portray.setQuiet(true);
    var b = try write.Builder.init(a, .{ .dsnm = "TEST01.000", .isdt = "20261221", .params = .{ .cscl = 12000 } });
    const at: write.Point = .{ .lon = -76.47, .lat = 38.95 };
    const catdis = [_]s57.Attr{.{ .code = try b.attributeCode("CATDIS"), .value = "3" }};
    const beacon = try b.point(try b.objectCode("BCNSPP"), at, &.{.{ .code = try b.attributeCode("BCNSHP"), .value = "5" }});
    const on_beacon = try b.point(try b.objectCode("DISMAR"), at, &catdis);
    const pier = try b.line(try b.objectCode("SLCONS"), &.{ at, .{ .lon = -76.46, .lat = 38.95 } }, &.{});
    const on_pier = try b.point(try b.objectCode("DISMAR"), at, &catdis);
    const alone = try b.point(try b.objectCode("DISMAR"), at, &catdis);
    try b.relate(beacon, on_beacon, .slave);
    try b.relate(pier, on_pier, .slave);

    const r = try portray.feature(a, b.cell(), .{}, .{});
    try std.testing.expect((try shown(a, r.features[beacon - 1])).symbols.len > 0);
    try std.testing.expectEqualStrings("", (try shown(a, r.features[on_beacon - 1])).symbols);
    try std.testing.expectEqualStrings("", (try shown(a, r.features[on_pier - 1])).symbols);
    try std.testing.expectEqualStrings("DISMAR07", (try shown(a, r.features[alone - 1])).symbols);

    // The pass with simplified symbols has the points only. The pier is not in
    // its result, and its distance mark still has no symbol.
    const parsed = try s57.parseCell(a, try write.writeCell(a, b.cell(), null));
    const v = (try portray.portrayCellVariants(a, &parsed, "")).simplified.?;
    for (parsed.features, v) |f, stream| {
        if (f.rcid == pier) try std.testing.expectEqual(null, stream);
        if (f.rcid == on_pier) try std.testing.expect(std.mem.indexOf(u8, stream.?, "PointInstruction") == null);
    }
}

test "a bridge shows its clearances, its name, and one symbol when it opens" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The attributes, the class, the symbols, and the texts.
    const rows = [_][4][]const u8{
        .{ "CATBRG=1 VERCLR=26", "SpanFixed", "", "V.clr 26.0" },
        .{ "CATBRG=1 VERCLR=26 HORCLR=60", "SpanFixed", "", "V.clr 26.0|H.clr 60.0" },
        .{ "CATBRG=1 VERCLR=26 OBJNAM=Bay", "SpanFixed", "", "Bay|V.clr 26.0" },
        .{ "CATBRG=1 HORCLR=60", "SpanFixed", "", "H.clr 60.0" },
        .{ "CATBRG=1", "Bridge", "", "" },
        .{ "CATBRG=1 OBJNAM=Bay", "Bridge", "", "Bay" },
        .{ "CATBRG=5 VERCCL=5 VERCOP=38", "SpanOpening", "BRIDGE01", "V.clr cl  5.0|V.clr op 38.0" },
        .{ "CATBRG=9,4 VERCCL=5 VERCOP=38 OBJNAM=Bay", "SpanOpening", "BRIDGE01", "Bay|V.clr cl  5.0|V.clr op 38.0" },
        // With no VERCOP, the open bridge has no height limit.
        .{ "CATBRG=5 VERCCL=5", "SpanOpening", "BRIDGE01", "V.clr cl  5.0|V.clr op ∞" },
        // The one clearance of an opening bridge is of a fixed span.
        .{ "CATBRG=5 VERCLR=12", "SpanFixed", "BRIDGE01", "V.clr 12.0" },
        .{ "CATBRG=5", "Bridge", "BRIDGE01", "" },
        // A pontoon bridge and a transporter bridge open only when the list says so.
        .{ "CATBRG=6 VERCLR=3", "SpanFixed", "", "V.clr  3.0" },
        .{ "CATBRG=8", "Bridge", "", "" },
        .{ "CATBRG=2,6", "Bridge", "BRIDGE01", "" },
    };
    for (rows) |r| for ([_]u8{ 2, 3 }) |prim| {
        errdefer std.debug.print("prim {d} {s}\n", .{ prim, r[0] });
        const got = try shownOf(a, "BRIDGE", prim, r[0], .{});
        try std.testing.expectEqualStrings(r[1], got.class);
        try std.testing.expectEqualStrings(r[2], got.symbols);
        try std.testing.expectEqualStrings(r[3], got.texts);
        try std.testing.expectEqual(@as(usize, 1), got.lines);
    };
    // A height at or below the safety height gives an alert, and the alert comes
    // before the one line of the bridge, also when the bridge has a name.
    for ([_][]const u8{ "CATBRG=1 VERCLR=26", "CATBRG=1 VERCLR=26 OBJNAM=Bay", "CATBRG=5 VERCCL=26 OBJNAM=Bay" }) |attrs| for ([_]u8{ 2, 3 }) |prim| {
        errdefer std.debug.print("prim {d} {s}\n", .{ prim, attrs });
        const low = (try resultOf(a, "BRIDGE", prim, attrs, .{ .safety_height = 30 })).instructions.?;
        const alert = std.mem.indexOf(u8, low, "AlertReference:NavHazard").?;
        try std.testing.expect(alert < std.mem.indexOf(u8, low, "LineInstruction:").?);
        const high = (try resultOf(a, "BRIDGE", prim, attrs, .{ .safety_height = 20 })).instructions.?;
        try std.testing.expect(std.mem.indexOf(u8, high, "AlertReference") == null);
    };
    // A point bridge has no span.
    try std.testing.expectEqualStrings("Landmark", (try shownOf(a, "BRIDGE", 1, "VERCLR=26", .{})).class);
}

test "the report of a bridge has its construction and its use, also with a clearance" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const names = [_][]const u8{ "bridgeConstruction", "bridgeFunction", "categoryOfOpeningBridge", "openingBridge" };
    // The attributes, the class, and the value of each of the names.
    const Kind = struct { []const u8, []const u8, [names.len]?[]const u8 };
    for ([_]Kind{
        .{ "CATBRG=12", "Bridge", .{ "4", null, null, "false" } },
        .{ "CATBRG=12 VERCLR=26", "SpanFixed", .{ "4", null, null, "false" } },
        .{ "CATBRG=12 VERCLR=26 OBJNAM=Bay", "SpanFixed", .{ "4", null, null, "false" } },
        .{ "CATBRG=10 HORCLR=60", "SpanFixed", .{ "2", null, null, "false" } },
        .{ "CATBRG=11 VERCLR=26", "SpanFixed", .{ null, "4", null, "false" } },
        .{ "CATBRG=2,9 VERCLR=20 HORCLR=50", "SpanFixed", .{ null, "3", "3", "true" } },
        .{ "CATBRG=9,4 VERCCL=5 VERCOP=38", "SpanOpening", .{ null, "3", "4", "true" } },
        .{ "CATBRG=1 VERCLR=26", "SpanFixed", .{ null, null, null, "false" } },
        // The order of a list makes no difference, and only a kind that opens is a category.
        .{ "CATBRG=6,9 VERCLR=7.6 NOBJNM=Bay", "SpanFixed", .{ "3", "3", null, "false" } },
        .{ "CATBRG=9,6 VERCLR=7.6 NOBJNM=Bay", "SpanFixed", .{ "3", "3", null, "false" } },
        .{ "CATBRG=9,6 VERCLR=7.6", "SpanFixed", .{ "3", "3", null, "false" } },
        .{ "CATBRG=3,12 VERCLR=7.6", "SpanFixed", .{ "4", null, "3", "true" } },
    }) |r| for ([_]u8{ 2, 3 }) |prim| {
        errdefer std.debug.print("{s}\n", .{r[0]});
        const got = try resultOf(a, "BRIDGE", prim, r[0], .{});
        try std.testing.expectEqualStrings(r[1], got.s101_class);
        // A span has no construction and no use. Its bridge is a feature of its own.
        const alone = std.mem.eql(u8, r[1], "Bridge");
        try std.testing.expectEqual(@as(usize, if (alone) 0 else 1), got.s101_others.len);
        if (!alone) try std.testing.expectEqualStrings("Bridge", got.s101_others[0].class);
        const attrs = if (alone) got.s101_attrs else got.s101_others[0].attrs;
        for (names, r[2]) |name, want| {
            const at: ?portray.Attribute = attribute(attrs, name) catch null;
            if (want) |w| try std.testing.expectEqualStrings(w, (at orelse return error.NoAttribute).values[0]) else try std.testing.expect(at == null);
        }
        // Each attribute is there one time.
        for (attrs, 0..) |x, i| for (attrs[i + 1 ..]) |y| try std.testing.expect(!std.mem.eql(u8, x.code, y.code));
    };
}

test "a buoy with instruments has the symbol of a large buoy" {
    try expectClasses(&.{
        .{ "BOYSPP", 1, "BOYSHP=4 COLOUR=3 CATSPM=9", "SpecialPurposeGeneralBuoy", "BOYSUP01" },
        .{ "BOYSPP", 1, "BOYSHP=4 COLOUR=3 CATSPM=10", "SpecialPurposeGeneralBuoy", "BOYPIL01" },
    });
}

test "a gate shows the height and the width of its open passage" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for ([_]u8{ 1, 2, 3 }) |prim| {
        const got = try shownOf(arena.allocator(), "GATCON", prim, "CATGAT=2 VERCLR=21.5 HORCLR=24", .{});
        try std.testing.expectEqualStrings("Gate", got.class);
        try std.testing.expectEqualStrings("V.clr op 21.5|H.clr op 24.0", got.texts);
    }
}

test "an anchorage or an anchor berth with CATACH 8 is a mooring area for small craft" {
    try expectClasses(&.{
        .{ "ACHARE", 1, "CATACH=8", "MooringArea", "BOYMOR02" },
        .{ "ACHARE", 3, "CATACH=8", "MooringArea", "BOYMOR51" },
        .{ "ACHBRT", 3, "CATACH=8", "MooringArea", "BOYMOR51" },
        .{ "ACHARE", 3, "CATACH=7", "AnchorageArea", "ACHARE51" },
        .{ "ACHARE", 3, "", "AnchorageArea", "ACHARE51" },
    });
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const berth = try shownOf(arena.allocator(), "ACHBRT", 1, "CATACH=7", .{});
    try std.testing.expectEqualStrings("AnchorBerth", berth.class);
}

test "an archipelagic sea lane and its axis draw their lines" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const lane = try shownOf(arena.allocator(), "ARCSLN", 3, "", .{});
    try std.testing.expectEqualStrings("ArchipelagicSeaLaneArea", lane.class);
    try std.testing.expectEqual(@as(usize, 1), lane.lines);
    const axis = try shownOf(arena.allocator(), "ASLXIS", 2, "", .{});
    try std.testing.expectEqualStrings("ArchipelagicSeaLaneAxis", axis.class);
    try std.testing.expectEqual(@as(usize, 1), axis.lines);
}

test "the classes of the tides and the tidal streams have their S-57 codes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try write.Builder.init(a, .{ .dsnm = "TEST01.000", .isdt = "20261221", .params = .{ .cscl = 12000 } });
    const classes = [_]struct { []const u8, u16 }{
        .{ "TS_PRH", 136 }, .{ "TS_PNH", 137 }, .{ "TS_PAD", 138 }, .{ "TS_TIS", 139 },
        .{ "T_HMON", 140 }, .{ "T_NHMN", 141 }, .{ "T_TIMS", 142 },
    };
    for (classes) |c| try std.testing.expectEqual(c[1], try b.objectCode(c[0]));
    // S-101 has a class for the panel of a tidal stream only.
    try expectClasses(&.{
        .{ "TS_PAD", 1, "", "TidalStreamPanelData", "TIDSTR01" },
        .{ "TS_PAD", 3, "", "TidalStreamPanelData", "TIDSTR01" },
    });
}

test "an object with dates has the date mark and its symbol" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Date = struct { acronym: []const u8, value: []const u8 };
    const rows = [_]struct { dates: []const Date, instruction: ?[]const u8, marks: usize }{
        .{ .dates = &.{}, .instruction = null, .marks = 0 },
        .{ .dates = &.{ .{ .acronym = "DATSTA", .value = "20270401" }, .{ .acronym = "DATEND", .value = "20271031" } }, .instruction = "Date:20270401,20271031;TimeValid:closedInterval;", .marks = 1 },
        .{ .dates = &.{.{ .acronym = "DATSTA", .value = "20270401" }}, .instruction = "Date:20270401;TimeValid:geSemiInterval;", .marks = 1 },
        .{ .dates = &.{.{ .acronym = "DATEND", .value = "20271031" }}, .instruction = "Date:,20271031;TimeValid:leSemiInterval;", .marks = 1 },
        .{ .dates = &.{ .{ .acronym = "PERSTA", .value = "--04" }, .{ .acronym = "PEREND", .value = "--1031" } }, .instruction = "Date:----04--,----1031;TimeValid:closedInterval;", .marks = 1 },
        // One end of a season gives no range, and the mark.
        .{ .dates = &.{.{ .acronym = "PERSTA", .value = "--0401" }}, .instruction = null, .marks = 1 },
    };
    for (rows) |row| {
        var b = try write.Builder.init(std.testing.allocator, .{ .dsnm = "TEST04.000", .isdt = "20261221", .params = .{ .cscl = 12000 } });
        defer b.deinit();
        var attrs = std.ArrayList(s57.Attr).empty;
        try attrs.appendSlice(a, &.{
            .{ .code = try b.attributeCode("BOYSHP"), .value = "2" },
            .{ .code = try b.attributeCode("COLOUR"), .value = "4" },
        });
        for (row.dates) |d| try attrs.append(a, .{ .code = try b.attributeCode(d.acronym), .value = d.value });
        _ = try b.point(try b.objectCode("BOYLAT"), .{ .lon = -76.47, .lat = 38.95 }, attrs.items);
        const r = try portray.feature(a, b.cell(), .{}, .{});
        var marks: usize = 0;
        var buoys: usize = 0;
        for (r.features[0].items) |it| if (it.kind == .symbol) {
            if (std.mem.eql(u8, it.id, "CHDATD01")) marks += 1 else buoys += 1;
        };
        try std.testing.expectEqual(row.marks, marks);
        try std.testing.expectEqual(@as(usize, 1), buoys);
        const raw = r.features[0].instructions.?;
        if (row.instruction) |want| {
            try std.testing.expect(std.mem.indexOf(u8, raw, want) != null);
        } else try std.testing.expect(std.mem.indexOf(u8, raw, "TimeValid:") == null);
    }
}

test "a danger over water of unknown depth is an isolated danger with each safety contour" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Square = struct {
        fn ring(west: f64, east: f64) [5]write.Point {
            return .{
                .{ .lon = west, .lat = 38.90 }, .{ .lon = east, .lat = 38.90 }, .{ .lon = east, .lat = 38.92 },
                .{ .lon = west, .lat = 38.92 }, .{ .lon = west, .lat = 38.90 },
            };
        }
    };
    var b = try write.Builder.init(a, .{ .dsnm = "TEST06.000", .isdt = "20261222", .params = .{ .cscl = 12000 } });
    // An unsurveyed area, a drying area with DRVAL2 0 and no DRVAL1, and water from 2 m.
    _ = try b.area(try b.objectCode("UNSARE"), &.{&Square.ring(-76.50, -76.48)}, &.{});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&Square.ring(-76.48, -76.46)}, &.{.{ .code = try b.attributeCode("DRVAL2"), .value = "0" }});
    _ = try b.area(try b.objectCode("DEPARE"), &.{&Square.ring(-76.46, -76.44)}, &.{
        .{ .code = try b.attributeCode("DRVAL1"), .value = "2" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "5" },
    });
    const wreck = [_]s57.Attr{
        .{ .code = try b.attributeCode("CATWRK"), .value = "2" },
        .{ .code = try b.attributeCode("WATLEV"), .value = "3" },
        .{ .code = try b.attributeCode("SCAMIN"), .value = "21999" },
    };
    const sounding = [_]s57.Attr{.{ .code = try b.attributeCode("VALSOU"), .value = "1.5" }};
    // In each unknown water, on the line between them, and across it and the known
    // shallow water, with a sounding and with none.
    const first = b.cell().features.len;
    for ([_]f64{ -76.49, -76.47, -76.48 }) |lon| {
        _ = try b.point(try b.objectCode("WRECKS"), .{ .lon = lon, .lat = 38.91 }, &wreck);
        _ = try b.point(try b.objectCode("WRECKS"), .{ .lon = lon, .lat = 38.915 }, &(wreck ++ sounding));
    }
    for ([_][2]f64{ .{ -76.485, -76.475 }, .{ -76.465, -76.455 } }) |x| {
        _ = try b.area(try b.objectCode("OBSTRN"), &.{&.{
            .{ .lon = x[0], .lat = 38.903 }, .{ .lon = x[1], .lat = 38.903 }, .{ .lon = x[1], .lat = 38.905 }, .{ .lon = x[0], .lat = 38.903 },
        }}, &(wreck[1..].* ++ sounding));
    }
    // Control: a danger in the known shallow water alone.
    _ = try b.point(try b.objectCode("WRECKS"), .{ .lon = -76.45, .lat = 38.91 }, &(wreck ++ sounding));
    const cell = try s57.parseCell(a, try b.write(a, null));
    const control = cell.features.len - 1;

    // The view of a chart, and the choice that a baked archive has.
    const baked = (try portray.portrayCellVariants(a, &cell, "")).dangers.?;
    for ([_]f64{ 5, 10, 30 }) |contour| {
        const streams = try portray.portrayCellWith(a, &cell, "", .{ .safety_contour = contour, .shallow_water_dangers = false });
        for (first..control) |i| {
            errdefer std.debug.print("contour {d}, feature {d}\n", .{ contour, i });
            try std.testing.expect(has(streams[i], "ViewingGroup:14010;"));
            try std.testing.expect(has(streams[i], "ScaleMinimum:2147483647;"));
            try std.testing.expect(has(streams[i], "PointInstruction:ISODGR01"));
            try std.testing.expectEqual(null, baked[i].choice.water);
            try std.testing.expect(baked[i].choice.depth <= contour);
        }
        try std.testing.expect(!has(streams[control], "ISODGR01"));
        try std.testing.expectEqual(2, baked[control].choice.water.?);
    }
}

test "a danger of known depth partly in unsurveyed water follows the water with a survey" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try write.Builder.init(a, .{ .dsnm = "TEST07.000", .isdt = "20261222", .params = .{ .cscl = 12000 } });
    // Water from 5 m, an unsurveyed area, water from 20 m, an unsurveyed area, and
    // ground that dries 2 m, from west to east.
    for ([_]struct { []const u8, f64, []const u8 }{ .{ "DEPARE", -76.50, "5" }, .{ "UNSARE", -76.48, "" }, .{ "DEPARE", -76.46, "20" }, .{ "UNSARE", -76.44, "" }, .{ "DEPARE", -76.42, "-2" } }) |w| {
        const depth = [_]s57.Attr{ .{ .code = try b.attributeCode("DRVAL1"), .value = w[2] }, .{ .code = try b.attributeCode("DRVAL2"), .value = "30" } };
        _ = try b.area(try b.objectCode(w[0]), &.{&.{
            .{ .lon = w[1], .lat = 38.90 }, .{ .lon = w[1] + 0.02, .lat = 38.90 }, .{ .lon = w[1] + 0.02, .lat = 38.92 },
            .{ .lon = w[1], .lat = 38.92 }, .{ .lon = w[1], .lat = 38.90 },
        }}, if (w[2].len > 0) &depth else &.{});
    }
    const obstrn = try b.objectCode("OBSTRN");
    const first = b.cell().features.len;
    // Lines of 9 m: across the 5 m water and the unsurveyed area, in the unsurveyed
    // area alone, and across the unsurveyed area and the 20 m water. Then the first
    // one with no known depth, and one of 9 m across the unsurveyed area and the ground
    // that dries.
    for ([_]struct { f64, []const u8 }{ .{ -76.48, "9" }, .{ -76.47, "9" }, .{ -76.46, "9" }, .{ -76.48, "" }, .{ -76.42, "9" } }) |d| {
        const attrs = [_]s57.Attr{ .{ .code = try b.attributeCode("WATLEV"), .value = "3" }, .{ .code = try b.attributeCode("VALSOU"), .value = d[1] } };
        _ = try b.line(obstrn, &.{ .{ .lon = d[0] - 0.005, .lat = 38.91 }, .{ .lon = d[0] + 0.005, .lat = 38.91 } }, attrs[0..if (d[1].len > 0) 2 else 1]);
    }
    const cell = try s57.parseCell(a, try b.write(a, null));
    // The contour of 10 m is between the two waters. At 30 m both are unsafe.
    for ([_]f64{ 10, 30 }, [_][5]bool{ .{ false, true, true, true, false }, .{ false, true, false, true, false } }) |contour, marks| {
        for ([_]bool{ false, true }) |shallow| {
            const streams = try portray.portrayCellWith(a, &cell, "", .{ .safety_contour = contour, .shallow_water_dangers = shallow });
            for (marks, streams[first..], 0..) |mark, s, i| {
                errdefer std.debug.print("contour {d}, line {d}: {s}\n", .{ contour, i, s orelse "-" });
                try std.testing.expectEqual(mark, has(s, "ViewingGroup:14010;"));
                // With the dangers in shallow water on, each one has the mark.
                try std.testing.expectEqual(mark or shallow, has(s, "ISODGR01"));
                if (!mark and shallow) try std.testing.expect(has(s, "ViewingGroup:24020;"));
            }
        }
    }
}

test "a submarine cable that is out of use has the line of a disused cable" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // STATUS is a list, and 4 is "not in use". The category does not matter then.
    const rows = [_]struct { catcbl: []const u8, status: []const u8, line: []const u8 }{
        .{ .catcbl = "1", .status = "4", .line = "CBLSUB08" },
        .{ .catcbl = "4", .status = "4", .line = "CBLSUB08" },
        .{ .catcbl = "6", .status = "4", .line = "CBLSUB08" },
        .{ .catcbl = "1", .status = "1,4", .line = "CBLSUB08" },
        .{ .catcbl = "1", .status = "1", .line = "CBLSUB06" },
        .{ .catcbl = "4", .status = "1", .line = "CBLSUB07" },
    };
    for (rows) |row| {
        const stream = try streamOf(a, "CBLSUB", .line, &.{ .{ "CATCBL", row.catcbl }, .{ "STATUS", row.status } });
        errdefer std.debug.print("CATCBL {s} STATUS {s}: {s}\n", .{ row.catcbl, row.status, stream });
        try std.testing.expect(has(stream, try std.fmt.allocPrint(a, "ViewingGroup:34070;DrawingPriority:9;LineInstruction:{s}", .{row.line})));
        try std.testing.expect(!has(stream, "QUESMRK1"));
    }
}

test "a cable area for telephone or telegraph cables has the symbol of each cable area" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // CableArea.lua has the symbol CBLARE52A for telecommunications (10), and compares the
    // list categoryOfCable with a number, so the symbol never draws. This test fails when a
    // later release of the catalogue has the fix.
    for ([_][]const u8{ "1", "4", "5" }) |catcbl| {
        const stream = try streamOf(a, "CBLARE", .area, &.{.{ "CATCBL", catcbl }});
        try std.testing.expect(has(stream, "PointInstruction:CBLARE51;"));
    }
}

test "the clearance text of an overhead cable has the viewing group 15110" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 11 is the group of important text. 15110 is in Display Base, as the cable (12210) is.
    const fixed = try streamOf(a, "CBLOHD", .line, &.{.{ "VERCLR", "45" }});
    try std.testing.expect(has(fixed, "ViewingGroup:11,15110;DrawingPriority:24;TextInstruction:clr 45.0"));
    const safe = try streamOf(a, "CBLOHD", .line, &.{.{ "VERCSA", "38.5" }});
    try std.testing.expect(has(safe, "ViewingGroup:11,15110;DrawingPriority:24;TextInstruction:sf clr 38.5"));
}

test "the text of a light names each of its categories" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_]struct { attrs: []const [2][]const u8, text: []const u8 }{
        // Aeronautical (5) has a text, and leading (4) has none.
        .{ .attrs = &.{ .{ "CATLIT", "4,5" }, .{ "COLOUR", "1" }, .{ "LITCHR", "2" } }, .text = "Aero Fl W" },
        .{ .attrs = &.{ .{ "CATLIT", "5" }, .{ "COLOUR", "1" }, .{ "LITCHR", "2" } }, .text = "Aero Fl W" },
        // LITDSN02 has "Dir " for a directional light (1), but the S-101 Feature Catalogue
        // has no value 1, so no S-101 light has it.
        .{ .attrs = &.{ .{ "CATLIT", "1,5" }, .{ "ORIENT", "90" }, .{ "COLOUR", "1" }, .{ "LITCHR", "2" } }, .text = "Aero Fl W" },
        .{ .attrs = &.{ .{ "CATLIT", "4" }, .{ "COLOUR", "1" }, .{ "LITCHR", "2" } }, .text = "Fl W" },
        .{ .attrs = &.{ .{ "COLOUR", "1" }, .{ "LITCHR", "2" } }, .text = "Fl W" },
    };
    for (rows) |row| {
        const r = try lightsAtOnePoint(a, &.{row.attrs});
        const f = r.features[0];
        errdefer std.debug.print("want {s}: {s}\n", .{ row.text, f.instructions orelse "-" });
        try std.testing.expect(try draws(f, try std.fmt.allocPrint(a, "TextInstruction:{s}", .{row.text})));
    }
}

test "the preferred language can be a list, and the first language with a name wins" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try write.Builder.init(a, .{ .dsnm = "TEST07.000", .isdt = "20261222", .params = .{ .cscl = 12000 } });
    // OBJNAM is the name in English, and NOBJNM has the language "und".
    // One language that the chart does not state gives the national name, as on the
    // chart. A list has only the languages that it names.
    _ = try b.point(try b.objectCode("BOYSPP"), .{ .lon = -76.47, .lat = 38.95 }, &.{
        .{ .code = try b.attributeCode("BOYSHP"), .value = "4" },
        .{ .code = try b.attributeCode("OBJNAM"), .value = "South" },
        .{ .code = try b.attributeCode("NOBJNM"), .value = "Zuid" },
    });
    for ([_][:0]const u8{ "eng", "und", "nld,und,eng", "nld, eng,und", "nld" }, [_][]const u8{ "South", "Zuid", "Zuid", "South", "Zuid" }) |languages, name| {
        const r = try portray.feature(a, b.cell(), .{ .preferred_language = languages }, .{});
        errdefer std.debug.print("{s}: {s}\n", .{ languages, r.features[0].instructions orelse "-" });
        try std.testing.expect(std.mem.endsWith(u8, (try only(r.features[0].items, .text)).id, name));
    }
}

test "the radar setting changes only the display plane of the marks" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The tiles have the planes with the radar on, and serve a view with no radar too.
    // So no rule may give another symbol, priority, or group for the radar.
    var cell = try s57.parseCell(std.testing.allocator, @embedFile("sample_chart"));
    defer cell.deinit();
    const on = try portray.portrayCellWith(a, &cell, "", .{ .radar_overlay = true });
    const off = try portray.portrayCellWith(a, &cell, "", .{});
    var over: usize = 0;
    for (on, off) |x, y| {
        const stream = x orelse {
            try std.testing.expectEqual(null, y);
            continue;
        };
        over += @intFromBool(has(stream, "DisplayPlane:OverRadar"));
        const under = try std.mem.replaceOwned(u8, a, stream, "DisplayPlane:OverRadar", "DisplayPlane:UnderRadar");
        try std.testing.expectEqualStrings(y orelse return error.NoStream, under);
        try std.testing.expect(!has(y, "DisplayPlane:OverRadar"));
    }
    try std.testing.expect(over > 100);
}

test "the top of a slope that is in the water is in Display Other" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Display Other is each group from 30000 on. The slope on land has 32010.
    for ([_][]const u8{ "DEPARE", "LNDARE" }, [_][]const u8{ "ViewingGroup:33020;", "ViewingGroup:32010;" }) |ground, group| {
        var b = try write.Builder.init(a, .{ .dsnm = "TEST08.000", .isdt = "20261222", .params = .{ .cscl = 12000 } });
        _ = try b.area(try b.objectCode(ground), &.{&.{
            .{ .lon = -76.48, .lat = 38.94 }, .{ .lon = -76.46, .lat = 38.94 }, .{ .lon = -76.46, .lat = 38.96 },
            .{ .lon = -76.48, .lat = 38.96 }, .{ .lon = -76.48, .lat = 38.94 },
        }}, &.{});
        _ = try b.line(try b.objectCode("SLOTOP"), &.{ .{ .lon = -76.475, .lat = 38.95 }, .{ .lon = -76.47, .lat = 38.95 }, .{ .lon = -76.465, .lat = 38.95 } }, &.{});
        const f = (try portray.feature(a, b.cell(), .{}, .{})).features[1];
        errdefer std.debug.print("{s}: {s}\n", .{ ground, f.instructions orelse "-" });
        try std.testing.expect(try draws(f, group));
        try std.testing.expectEqual(std.mem.eql(u8, ground, "DEPARE"), try draws(f, "LineInstruction:CLIFFSUB2"));
    }
}

test "a note of S-65 gives an object its class of S-101" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]struct { obj: []const u8, prim: Prim, note: []const u8, yes: []const u8, no: []const u8 }{
        .{ .obj = "OBSTRN", .prim = .line, .note = "Submerged weir", .yes = "ViewingGroup:22010;", .no = "ISODGR01" },
        .{ .obj = "OBSTRN", .prim = .area, .note = "submerged weir", .yes = "ColorFill:CHBRN", .no = "ISODGR01" },
        .{ .obj = "OBSTRN", .prim = .point, .note = "Active submarine volcano", .yes = "VOLCANO01", .no = "ISODGR01" },
        .{ .obj = "CTNARE", .prim = .area, .note = "Discoloured water", .yes = "DSCWTR51", .no = "CTNARE51" },
        // S-65 §5.8.1: the place between two surveys is a line, with no unsurveyed fill.
        .{ .obj = "UNSARE", .prim = .area, .note = "Depth discontinuity", .yes = "ViewingGroup:33020;", .no = "ColorFill:NODTA" },
        // Each other text leaves the object as it is.
        .{ .obj = "OBSTRN", .prim = .line, .note = "Submerged weir removed", .yes = "ISODGR01", .no = "ViewingGroup:22010;" },
        .{ .obj = "OBSTRN", .prim = .point, .note = "No active submarine volcano", .yes = "ISODGR01", .no = "VOLCANO01" },
        // The rule has no volcano of an area, and the danger must not go.
        .{ .obj = "OBSTRN", .prim = .area, .note = "Active submarine volcano", .yes = "ISODGR01", .no = "VOLCANO01" },
        .{ .obj = "CTNARE", .prim = .area, .note = "Races", .yes = "CTNARE51", .no = "DSCWTR51" },
        .{ .obj = "UNSARE", .prim = .area, .note = "", .yes = "ColorFill:NODTA", .no = "ViewingGroup:33020;" },
    }) |row| {
        const s = try streamOf(a, row.obj, row.prim, &.{ .{ "INFORM", row.note }, .{ "WATLEV", "3" } });
        errdefer std.debug.print("{s} {s}: {s}\n", .{ row.obj, row.note, s });
        try std.testing.expect(!has(s, "QUESMRK1"));
        try std.testing.expect(has(s, row.yes));
        try std.testing.expect(!has(s, row.no));
    }
}

test "a dredged area shows the source date after its depth" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][2][]const u8{ .{ "20240315", "8m (20240315)" }, .{ "202403", "8m (202403--)" }, .{ "2024", "8m (2024----)" }, .{ "", "8m" }, .{ "soon", "8m" } }) |row| {
        const s = try streamOf(a, "DRGARE", .area, &.{ .{ "DRVAL1", "8" }, .{ "DRVAL2", "12" }, .{ "SORDAT", row[0] } });
        errdefer std.debug.print("{s}: {s}\n", .{ row[0], s });
        try std.testing.expect(has(s, row[1]));
        try std.testing.expectEqual(std.mem.indexOfScalar(u8, row[1], '(') != null, has(s, "8m ("));
    }
}

test "a danger of an S-101 chart with no depth attribute gets its depth from the rules" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The converter gives each danger of an S-57 chart a defaultClearanceDepth, so DEPVAL02
    // runs only for an S-101 chart that has none. S-101 DCEG 30.1 does not permit such a chart.
    var b = try write.Builder.init(a, .{ .dsnm = "TEST09.000", .isdt = "20261222", .params = .{ .cscl = 12000 } });
    _ = try b.point(try b.objectCode("WRECKS"), .{ .lon = -76.47, .lat = 38.95 }, &.{});
    const cell = try s57.parseCell(a, try b.write(a, null));
    const rows = [_]struct { code: []const u8, watlev: []const u8, category: ?[]const u8 = null, exposition: []const u8 = "", danger: bool }{
        .{ .code = "Obstruction", .watlev = "3", .danger = true },
        .{ .code = "Obstruction", .watlev = "3", .exposition = "1", .danger = false }, // in 100 m of water
        .{ .code = "UnderwaterAwashRock", .watlev = "5", .danger = true },
        .{ .code = "Wreck", .watlev = "3", .category = "2", .danger = true },
        .{ .code = "Wreck", .watlev = "4", .danger = true },
        .{ .code = "Wreck", .watlev = "3", .category = "1", .danger = false }, // 34 m over it
    };
    for (rows) |row| {
        var simple = std.ArrayList(@typeInfo(@FieldType(@FieldType(portray.Adapted, "root"), "simple")).pointer.child).empty;
        try simple.append(a, .{ .name = "waterLevelEffect", .value = row.watlev });
        try simple.append(a, .{ .name = "surroundingDepth", .value = "100" });
        if (row.category) |c| try simple.append(a, .{ .name = "categoryOfWreck", .value = c });
        if (row.exposition.len > 0) try simple.append(a, .{ .name = "expositionOfSounding", .value = row.exposition });
        const adapted = [_]portray.Adapted{.{
            .feature_index = 0,
            .code = row.code,
            .primitive = "Point",
            .root = .{ .simple = simple.items },
            .points = &.{.{ -76.47, 38.95, 0 }},
        }};
        const stream = (try portray.portrayCellWithAdapted(a, &cell, &adapted, "", .{ .safety_contour = 30 }))[0];
        errdefer std.debug.print("{s} {s}: {s}\n", .{ row.code, row.watlev, stream orelse "-" });
        try std.testing.expect(!has(stream, "QUESMRK1"));
        try std.testing.expectEqual(row.danger, has(stream, "PointInstruction:ISODGR01"));
        // The bake has no depth to compare, so no setting of the mariner hides the danger.
        const baked = try portray.portrayCellVariantsAdapted(a, &cell, &adapted, "");
        try std.testing.expect(baked.dangers.?[0] == .unknown);
    }
}

test "a danger of a native chart with no depth and no water level is a danger" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s101 = @import("s101");
    const Case = struct { danger: s101.testchart.Danger, sign: bool, base: bool };
    // The water is 20 m deep, and the safety contour is 10 m.
    const rows = [_]Case{
        .{ .danger = .{ .class = .wreck }, .sign = true, .base = true },
        .{ .danger = .{ .class = .wreck, .category = "2" }, .sign = true, .base = true },
        .{ .danger = .{ .class = .wreck, .surrounding = "" }, .sign = true, .base = true },
        // A wreck that is not dangerous has 20.1 m of water over it.
        .{ .danger = .{ .class = .wreck, .category = "1" }, .sign = false, .base = false },
        // The same with a depth of the water that is no number.
        .{ .danger = .{ .class = .wreck, .category = "1", .surrounding = "1e999" }, .sign = false, .base = false },
        // In water that is not safe, the switch for shallow dangers gives the sign.
        .{ .danger = .{ .class = .wreck, .surrounding = "5" }, .sign = true, .base = false },
        // A danger that shows above the water keeps its symbol, in the display base.
        .{ .danger = .{ .class = .wreck, .water_level = "2" }, .sign = false, .base = true },
        .{ .danger = .{ .class = .obstruction, .water_level = "1" }, .sign = false, .base = true },
        .{ .danger = .{ .class = .obstruction, .water_level = "6" }, .sign = true, .base = true },
        .{ .danger = .{ .class = .rock, .water_level = "2" }, .sign = false, .base = true },
        // The rules find the depth of these.
        .{ .danger = .{ .class = .wreck, .water_level = "3" }, .sign = true, .base = true },
        .{ .danger = .{ .class = .obstruction }, .sign = true, .base = true },
        .{ .danger = .{ .class = .rock }, .sign = true, .base = true },
        .{ .danger = .{ .class = .wreck, .water_level = "4" }, .sign = true, .base = true },
        .{ .danger = .{ .class = .wreck, .water_level = "3", .category = "1" }, .sign = false, .base = false },
        .{ .danger = .{ .class = .obstruction, .water_level = "3" }, .sign = true, .base = true },
        .{ .danger = .{ .class = .rock, .water_level = "5", .surrounding = "5" }, .sign = true, .base = false },
    };
    var dangers: [rows.len]s101.testchart.Danger = undefined;
    for (rows, &dangers) |row, *d| d.* = row.danger;
    var loaded = try s101.native.parseDataset(std.testing.allocator, try s101.testchart.s101Dangers(a, &dangers), &.{});
    defer loaded.cell.deinit();
    const streams = try portray.portrayCellWithAdapted(a, &loaded.cell, loaded.adapted, "", .{ .safety_contour = 10 });
    const baked = try portray.portrayCellVariantsAdapted(a, &loaded.cell, loaded.adapted, "");
    try std.testing.expectEqual(rows.len + 2, streams.len);
    for (rows, streams[2..], baked.dangers.?[2..], loaded.cell.pick_json.?[2..], 0..) |row, stream, entry, json, i| {
        errdefer std.debug.print("row {d}: {s}\n", .{ i, stream orelse "-" });
        try std.testing.expectEqual(row.sign, has(stream, "PointInstruction:ISODGR01"));
        try std.testing.expectEqual(row.base, has(stream, "ViewingGroup:140"));
        // The answer of a query has only what the chart says.
        try std.testing.expect(std.mem.indexOf(u8, json, "defaultClearanceDepth") == null);
        try std.testing.expect(!has(stream, "QUESMRK1"));
        // The bake knows the depth of each one, so the archive has the sign too.
        try std.testing.expect(entry == .choice);
        const c = entry.choice;
        const outcome: s57.danger.Outcome = if (c.depth > 10) .normal else if (c.water == null or c.water.? >= 10) .isolated else .shallow;
        try std.testing.expectEqual(row.sign, has(c.shoal[@backingInt(outcome)], "PointInstruction:ISODGR01"));
    }
}

test "one value that a rule cannot read leaves the rest of the chart" {
    // A comparison is strict: it stops at such a value.
    if (portray.engine == .compare) return error.SkipZigTest;
    portray.setQuiet(true);
    std.testing.log_level = .err; // the mark has a warning
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s101 = @import("s101");
    const dangers = [_]s101.testchart.Danger{
        .{ .class = .wreck, .water_level = "3" },
        .{ .class = .wreck, .water_level = "3", .category = "x" },
        .{ .class = .rock, .water_level = "3" },
    };
    var loaded = try s101.native.parseDataset(std.testing.allocator, try s101.testchart.s101Dangers(a, &dangers), &.{});
    defer loaded.cell.deinit();
    const streams = try portray.portrayCellWithAdapted(a, &loaded.cell, loaded.adapted, "", .{ .safety_contour = 10 });
    for (streams[2..], 0..) |stream, i| {
        errdefer std.debug.print("row {d}: {s}\n", .{ i, stream orelse "-" });
        try std.testing.expect(has(stream, "PointInstruction:"));
        try std.testing.expectEqual(i == 1 and portray.engine == .zig, has(stream, "PointInstruction:QUESMRK1"));
    }
    // The danger pass of the bake reads the same value.
    const baked = try portray.portrayCellVariantsAdapted(a, &loaded.cell, loaded.adapted, "");
    try std.testing.expectEqual(streams.len, baked.dangers.?.len);
}

// The bake gives a danger with no depth the depth of `missingClearanceDepth`. Where the
// rules find a depth by themselves, both must give the same picture.
test "the careful depth of a danger gives what the rules give without it" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const adapter = @import("s101").adapter;
    const Pair = @typeInfo(@FieldType(@FieldType(portray.Adapted, "root"), "simple")).pointer.child;
    var b = try write.Builder.init(a, .{ .dsnm = "TEST10.000", .isdt = "20261226", .params = .{ .cscl = 12000 } });
    var bare = std.ArrayList(portray.Adapted).empty;
    var given = std.ArrayList(portray.Adapted).empty;
    for ([_][]const u8{ "Wreck", "Obstruction", "UnderwaterAwashRock" }) |code| {
        const wreck = std.mem.eql(u8, code, "Wreck");
        for ([_][]const u8{ "", "3", "4", "5" }) |level| for ([_][]const u8{ "", "1", "2", "6" }) |category| {
            for ([_][]const u8{ "", "1", "2", "3" }) |exposition| for ([_][]const u8{ "", "-3", "0", "5", "20", "87" }) |water| {
                if (wreck and level.len == 0) continue; // the rules find no depth
                if (category.len > 0 and std.mem.eql(u8, code, "UnderwaterAwashRock")) continue;
                const i = bare.items.len;
                const at = [3]f64{ -76.47 + @as(f64, @floatFromInt(i)) * 0.0001, 38.95, 0 };
                _ = try b.point(try b.objectCode("WRECKS"), .{ .lon = at[0], .lat = at[1] }, &.{});
                var simple = std.ArrayList(Pair).empty;
                for ([_]Pair{
                    .{ .name = "waterLevelEffect", .value = level },
                    .{ .name = if (wreck) "categoryOfWreck" else "categoryOfObstruction", .value = category },
                    .{ .name = "expositionOfSounding", .value = exposition },
                    .{ .name = "surroundingDepth", .value = water },
                }) |pair| if (pair.value.len > 0) try simple.append(a, pair);
                var row = portray.Adapted{
                    .feature_index = @intCast(i),
                    .code = code,
                    .primitive = "Point",
                    .root = .{ .simple = try a.dupe(Pair, simple.items) },
                    .points = try a.dupe([3]f64, &.{at}),
                };
                try bare.append(a, row);
                const depth = adapter.missingClearanceDepth(code, row.root) orelse return error.NoDepth;
                try simple.append(a, .{ .name = "defaultClearanceDepth", .value = try adapter.fmtFloat(a, depth) });
                row.root = .{ .simple = simple.items };
                try given.append(a, row);
            };
        };
    }
    const cell = try s57.parseCell(a, try b.write(a, null));
    for ([_]f64{ 0, 10, 20.1, 30 }) |contour| for ([_]bool{ false, true }) |shallow| {
        const ctx = portray.Context{ .safety_contour = contour, .shallow_water_dangers = shallow };
        const want = try portray.portrayCellWithAdapted(a, &cell, bare.items, "", ctx);
        const got = try portray.portrayCellWithAdapted(a, &cell, given.items, "", ctx);
        for (bare.items, 0..) |row, i| {
            errdefer std.debug.print("{s} {any} at {d} m\n", .{ row.code, row.root.simple, contour });
            try std.testing.expectEqualStrings(want[i].?, got[i].?);
        }
    };
}

test "the top of a slope that bends around water is on land" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Box = struct {
        fn ring(w: f64, s: f64, e: f64, n: f64) [5]write.Point {
            return .{ .{ .lon = w, .lat = s }, .{ .lon = e, .lat = s }, .{ .lon = e, .lat = n }, .{ .lon = w, .lat = n }, .{ .lon = w, .lat = s } };
        }
    };
    // Water in the south, land in the north. The slope goes along the bank, and the space
    // between its ends is water.
    var b = try write.Builder.init(a, .{ .dsnm = "TEST10.000", .isdt = "20261222", .params = .{ .cscl = 12000 } });
    _ = try b.area(try b.objectCode("DEPARE"), &.{&Box.ring(-76.48, 38.90, -76.46, 38.95)}, &.{});
    _ = try b.area(try b.objectCode("LNDARE"), &.{&Box.ring(-76.48, 38.95, -76.46, 38.96)}, &.{});
    _ = try b.area(try b.objectCode("LNDARE"), &.{&Box.ring(-76.49, 38.90, -76.48, 38.96)}, &.{});
    _ = try b.area(try b.objectCode("LNDARE"), &.{&Box.ring(-76.46, 38.90, -76.45, 38.96)}, &.{});
    _ = try b.line(try b.objectCode("SLOTOP"), &.{
        .{ .lon = -76.481, .lat = 38.91 }, .{ .lon = -76.481, .lat = 38.951 }, .{ .lon = -76.459, .lat = 38.951 }, .{ .lon = -76.459, .lat = 38.91 },
    }, &.{});
    const f = (try portray.feature(a, b.cell(), .{}, .{})).features[4];
    errdefer std.debug.print("{s}\n", .{f.instructions orelse "-"});
    try std.testing.expect(try draws(f, "ViewingGroup:32010;"));
    try std.testing.expect(!try draws(f, "CLIFFSUB2"));
}

test "a local magnetic anomaly shows its degrees, and no number when the value is unknown" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    inline for (.{ .line, .area }) |prim| {
        const two = try streamOf(a, "LOCMAG", prim, &.{.{ "VALLMA", "120" }});
        try std.testing.expect(has(two, "TextInstruction:(2°)"));
        for ([_][]const [2][]const u8{ &.{.{ "VALLMA", "" }}, &.{} }) |none| {
            const s = try streamOf(a, "LOCMAG", prim, none);
            // The rule has the text "Local Magnetic Anomaly" for it, but the framework
            // gives nil for an unknown value, so the rule writes no text.
            try std.testing.expect(has(s, "LOCMAG"));
            try std.testing.expect(!has(s, "TextInstruction"));
            try std.testing.expect(!has(s, "QUESMRK1"));
        }
    }
}

test "a tidal stream with no speed has its arrow and no text" {
    try expectClasses(&.{
        .{ "TS_FEB", 1, "CAT_TS=1 ORIENT=90", "TidalStreamFloodEbb", "FLDSTR01" },
        .{ "TS_FEB", 1, "CAT_TS=2 ORIENT=90", "TidalStreamFloodEbb", "EBBSTR01" },
        .{ "TS_FEB", 3, "CAT_TS=3 ORIENT=90", "TidalStreamFloodEbb", "CURENT01" },
        .{ "TS_FEB", 1, "", "TidalStreamFloodEbb", "CURDEF01" },
    });
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const flood = [_][2][]const u8{ .{ "CAT_TS", "1" }, .{ "ORIENT", "90" } };
    try std.testing.expect(!has(try streamOf(a, "TS_FEB", .area, &flood), "TextInstruction"));
    try std.testing.expect(has(try streamOf(a, "TS_FEB", .area, &(flood ++ [_][2][]const u8{.{ "CURVEL", "1.5" }})), "TextInstruction: 1.5 kn"));
}

test "a tie-up wall is a shore work, and a mooring chain is a junction cable" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("ShorelineConstruction", (try shownOf(a, "MORFAC", 2, "CATMOR=4", .{})).class);
    const wall = try streamOf(a, "MORFAC", .line, &.{.{ "CATMOR", "4" }});
    try std.testing.expect(has(wall, "ViewingGroup:12410") and has(wall, "CSTLN;LineInstruction:_simple_"));
    try std.testing.expectEqualStrings("CableSubmarine", (try shownOf(a, "MORFAC", 2, "CATMOR=6", .{})).class);
    const chain = try streamOf(a, "MORFAC", .line, &.{.{ "CATMOR", "6" }});
    try std.testing.expect(has(chain, "ViewingGroup:34070;DrawingPriority:9;LineInstruction:CBLSUB06"));
    // The other kinds stay.
    try expectClasses(&.{
        .{ "MORFAC", 1, "CATMOR=5", "Pile", "PILPNT02" },
    });
}

test "mangroves are an obstruction, and another plant is vegetation" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectClasses(&.{
        .{ "VEGATN", 1, "CATVEG=7", "Obstruction", "VEGATN04P" },
        .{ "VEGATN", 1, "CATVEG=21", "Obstruction", "VEGATN04P" },
    });
    for ([_][]const u8{ "7", "21", "6,7" }) |plants| {
        const s = try streamOf(a, "VEGATN", .area, &.{.{ "CATVEG", plants }});
        errdefer std.debug.print("CATVEG {s}: {s}\n", .{ plants, s });
        try std.testing.expect(has(s, "ViewingGroup:12410") and has(s, "AreaFillReference:VEGATN04"));
        try std.testing.expect(!has(s, "ISODGR01"));
    }
    try std.testing.expectEqualStrings("Vegetation", (try shownOf(a, "VEGATN", 3, "CATVEG=6", .{})).class);
    try std.testing.expectEqualStrings("Vegetation", (try shownOf(a, "VEGATN", 2, "CATVEG=7", .{})).class);
}

/// The instructions of an object of class `objl` in each pass of a bake.
fn expectStreams(objl: u16, prim: u8, base: []const u8, plain: ?[]const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try write.Builder.init(a, .{ .dsnm = "TEST05.000", .params = .{ .cscl = 12000 } });
    const ring = [_]write.Point{
        .{ .lon = -76.48, .lat = 38.94 }, .{ .lon = -76.46, .lat = 38.94 },
        .{ .lon = -76.46, .lat = 38.96 }, .{ .lon = -76.48, .lat = 38.94 },
    };
    // The writer takes known classes only, so the object gets its class after it is read.
    const any = try b.objectCode("BOYLAT");
    _ = switch (prim) {
        1 => try b.point(any, ring[0], &.{}),
        2 => try b.line(any, ring[0..3], &.{}),
        else => try b.area(any, &.{&ring}, &.{}),
    };
    errdefer std.debug.print("class {d} prim {d}\n", .{ objl, prim });
    var parsed = try s57.parseCell(a, try write.writeCell(a, b.cell(), null));
    var object = parsed.features[0];
    object.objl = objl;
    parsed.features = &.{object};
    // The tiles have the planes with the radar on. With it off, all is under.
    const one = try portray.cellFeatures(a, &parsed, &.{0}, .{ .plain_boundaries = false, .radar_overlay = true }, .{});
    try std.testing.expectEqualStrings(base, one.features[0].instructions.?);
    const off = try portray.cellFeatures(a, &parsed, &.{0}, .{ .plain_boundaries = false }, .{});
    const under = try std.mem.replaceOwned(u8, a, base, "DisplayPlane:OverRadar", "DisplayPlane:UnderRadar");
    try std.testing.expectEqualStrings(under, off.features[0].instructions.?);
    const all = try portray.portrayCellVariants(a, &parsed, "");
    try std.testing.expectEqualStrings(base, all.base[0].?);
    if (plain) |want| {
        try std.testing.expectEqualStrings(want, all.plain.?[0].?);
        const p = try portray.cellFeatures(a, &parsed, &.{0}, .{ .plain_boundaries = true, .radar_overlay = true }, .{});
        try std.testing.expectEqualStrings(want, p.features[0].instructions.?);
    } else try std.testing.expect(all.plain == null);
}

test "an object of an unknown class has the question mark, its line, and its edge" {
    // The class 999 is in no catalogue. Default.lua has these instructions: a point
    // and a line are over the radar, and an area is under it.
    const over = "ViewingGroup:21010;DrawingPriority:15;DisplayPlane:OverRadar;";
    const head = "ViewingGroup:21010;DrawingPriority:15;DisplayPlane:UnderRadar;";
    try expectStreams(999, 1, over ++ "PointInstruction:QUESMRK1", null);
    try expectStreams(999, 2, over ++ "LineInstruction:QUESMRK1", null);
    try expectStreams(999, 3, head ++ "PointInstruction:QUESMRK1;LineInstruction:QUESMRK1", head ++ "PointInstruction:QUESMRK1;Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHMGD;LineInstruction:_simple_");
}

test "a tide table, a tidal stream table, and an incineration area have their symbols" {
    const Class = struct { u16, []const u8, []const u8, []const u8, []const u8, []const u8, []const u8 };
    inline for ([_]Class{
        .{ 67, "26250", "9", "CHINFO07", "INFARE51", "CTYARE51", "CHMGF" },
        .{ 136, "33060", "6", "TIDSTR01", "TIDSTR01", "TIDINF51", "CHGRD" },
        .{ 137, "33060", "6", "TIDSTR01", "TIDSTR01", "TIDINF51", "CHGRD" },
        .{ 139, "33060", "6", "TIDSTR01", "TIDSTR01", "TIDINF51", "CHGRD" },
        .{ 140, "33050", "6", "TIDEHT01", "TIDEHT01", "TIDINF51", "CHGRD" },
        .{ 141, "33050", "6", "TIDEHT01", "TIDEHT01", "TIDINF51", "CHGRD" },
        .{ 142, "33050", "6", "TIDEHT01", "TIDEHT01", "TIDINF51", "CHGRD" },
    }) |c| {
        try expectStreams(c[0], 1, "ViewingGroup:" ++ c[1] ++ ";DrawingPriority:12;DisplayPlane:OverRadar;PointInstruction:" ++ c[3], null);
        const head = "ViewingGroup:" ++ c[1] ++ ";DrawingPriority:" ++ c[2] ++ ";DisplayPlane:UnderRadar;PointInstruction:" ++ c[4];
        try expectStreams(c[0], 3, head ++ ";LineInstruction:" ++ c[5], head ++ ";Dash:0,3.6;LineStyle:_simple_,5.4,0.32," ++ c[6] ++ ";LineInstruction:_simple_");
    }
}

/// The outcomes of the dangers of a chart of twelve rocks that differ in one
/// thing each, and with `twin` one more that is equal to the second, the one
/// with the other sounding. `runs` gets the count of runs of the rules.
fn rocksOutcomes(a: std.mem.Allocator, twin: bool, share: bool, runs: *usize) ![]const s57.danger.Entry {
    var b = try write.Builder.init(a, .{ .dsnm = "TEST08.000", .isdt = "20261226", .params = .{ .cscl = 12000 } });
    // Water from 2 m in the west and from 10 m in the east.
    for ([_]struct { f64, []const u8, []const u8 }{ .{ -76.50, "2", "5" }, .{ -76.46, "10", "20" } }) |w| {
        _ = try b.area(try b.objectCode("DEPARE"), &.{&.{
            .{ .lon = w[0], .lat = 38.90 }, .{ .lon = w[0] + 0.04, .lat = 38.90 }, .{ .lon = w[0] + 0.04, .lat = 38.92 },
            .{ .lon = w[0], .lat = 38.92 }, .{ .lon = w[0], .lat = 38.90 },
        }}, &.{ .{ .code = try b.attributeCode("DRVAL1"), .value = w[1] }, .{ .code = try b.attributeCode("DRVAL2"), .value = w[2] } });
    }
    const Change = struct { attr: []const u8 = "", value: []const u8 = "", east: bool = false, quapos: u8 = 0 };
    const changes = [_]Change{
        .{}, // the rock that the others differ from
        .{ .attr = "VALSOU", .value = "2.5" }, // sounding
        .{ .east = true }, // water around it
        .{ .attr = "WATLEV", .value = "5" }, // water level
        .{ .attr = "EXPSOU", .value = "2" }, // exposition
        .{ .attr = "TECSOU", .value = "1" }, // technique
        .{ .attr = "QUASOU", .value = "6" }, // quality of the sounding
        .{ .quapos = 4 }, // quality of the position
        .{ .attr = "STATUS", .value = "18" }, // status
        .{ .attr = "SCAMIN", .value = "44999" }, // scale minimum
        .{ .attr = "OBJNAM", .value = "Old Rock" }, // name
        .{ .attr = "SORDAT", .value = "20200101" }, // a date
    };
    const rock = try b.objectCode("UWTROC");
    for (changes, 0..) |c, i| {
        var attrs = std.ArrayList(s57.Attr).empty;
        for ([_][2][]const u8{ .{ "VALSOU", "1.5" }, .{ "WATLEV", "3" }, .{ "SCAMIN", "21999" } }) |base| {
            const v = if (std.mem.eql(u8, base[0], c.attr)) c.value else base[1];
            try attrs.append(a, .{ .code = try b.attributeCode(base[0]), .value = v });
        }
        const known = for ([_][]const u8{ "VALSOU", "WATLEV", "SCAMIN", "" }) |n| {
            if (std.mem.eql(u8, n, c.attr)) break true;
        } else false;
        if (!known) try attrs.append(a, .{ .code = try b.attributeCode(c.attr), .value = c.value });
        const lon = (if (c.east) @as(f64, -76.455) else -76.495) + 0.002 * @as(f64, @floatFromInt(i));
        _ = try b.point(rock, .{ .lon = lon, .lat = 38.91 }, attrs.items);
        if (c.quapos != 0) b.vectors.items[b.vectors.items.len - 1].quapos = c.quapos;
    }
    if (twin) _ = try b.point(rock, .{ .lon = -76.47, .lat = 38.915 }, &.{
        .{ .code = try b.attributeCode("VALSOU"), .value = "2.5" },
        .{ .code = try b.attributeCode("WATLEV"), .value = "3" },
        .{ .code = try b.attributeCode("SCAMIN"), .value = "21999" },
    });
    const cell = try s57.parseCell(a, try b.write(a, null));
    portray.danger_test.share_kinds = share;
    defer portray.danger_test.share_kinds = true;
    const out = (try portray.portrayCellVariants(a, &cell, "")).dangers.?;
    runs.* = portray.danger_test.runs;
    return out[cell.features.len - changes.len - @intFromBool(twin) ..];
}

fn expectSameOutcomes(want: []const s57.danger.Entry, got: []const s57.danger.Entry) !void {
    try std.testing.expectEqual(want.len, got.len);
    for (want, got, 0..) |w, g, i| {
        errdefer std.debug.print("rock {d}\n", .{i});
        try std.testing.expectEqual(std.meta.activeTag(w), std.meta.activeTag(g));
        if (w != .choice) continue;
        try std.testing.expectEqual(w.choice.depth, g.choice.depth);
        try std.testing.expectEqual(w.choice.water, g.choice.water);
        try std.testing.expectEqual(w.choice.sounding, g.choice.sounding);
        for ([_][2][]const ?[]const u8{ .{ &w.choice.shoal, &g.choice.shoal }, .{ &w.choice.deep, &g.choice.deep } }) |pair| {
            for (pair[0], pair[1]) |ws, gs| {
                try std.testing.expectEqual(ws == null, gs == null);
                if (ws) |text| try std.testing.expectEqualStrings(text, gs.?);
            }
        }
    }
}

test "dangers of one kind ask the rules one time, and a danger that differs in one thing asks for itself" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var each: usize = 0;
    var shared: usize = 0;
    var each_twin: usize = 0;
    var shared_twin: usize = 0;
    const want = try rocksOutcomes(a, false, false, &each);
    const got = try rocksOutcomes(a, false, true, &shared);
    const want_twin = try rocksOutcomes(a, true, false, &each_twin);
    const got_twin = try rocksOutcomes(a, true, true, &shared_twin);
    // The rules give a choice for these rocks, or the test proves nothing.
    try std.testing.expect(want[0] == .choice);
    try std.testing.expect(each > 0);
    // Twelve rocks that differ: none shares a run, and each has its own answers.
    try std.testing.expectEqual(each, shared);
    try expectSameOutcomes(want, got);
    // The twin costs no run, and has the answers of a run of its own.
    try std.testing.expect(each_twin > each);
    try std.testing.expectEqual(shared, shared_twin);
    try expectSameOutcomes(want_twin, got_twin);
    try expectSameOutcomes(want_twin[1..2], got_twin[got_twin.len - 1 ..]);
    // The answers of the twin are not those of the first rock, so a twin with
    // the runs of a wrong rock fails above.
    const first = want_twin[0].choice.shoal[0] orelse want_twin[0].choice.shoal[1].?;
    const second = want_twin[1].choice.shoal[0] orelse want_twin[1].choice.shoal[1].?;
    try std.testing.expect(!std.mem.eql(u8, first, second));
}

/// The outcomes of a rock, a wreck, and an obstruction with the same water
/// level, each `each` times. The rock and the obstruction have the same
/// sounding too. `runs` gets the count of
/// runs of the rules.
fn kindsOutcomes(a: std.mem.Allocator, each: usize, share: bool, runs: *usize) ![]const s57.danger.Entry {
    var b = try write.Builder.init(a, .{ .dsnm = "TEST09.000", .isdt = "20261226", .params = .{ .cscl = 12000 } });
    _ = try b.area(try b.objectCode("DEPARE"), &.{&.{
        .{ .lon = -76.50, .lat = 38.90 }, .{ .lon = -76.46, .lat = 38.90 }, .{ .lon = -76.46, .lat = 38.92 },
        .{ .lon = -76.50, .lat = 38.92 }, .{ .lon = -76.50, .lat = 38.90 },
    }}, &.{ .{ .code = try b.attributeCode("DRVAL1"), .value = "2" }, .{ .code = try b.attributeCode("DRVAL2"), .value = "5" } });
    const depth = [_]s57.Attr{
        .{ .code = try b.attributeCode("VALSOU"), .value = "1.5" },
        .{ .code = try b.attributeCode("WATLEV"), .value = "3" },
    };
    // A dangerous wreck with no sounding: it draws in its own way. With the
    // sounding of the rock it would draw as the rock does.
    const wreck = [_]s57.Attr{
        .{ .code = try b.attributeCode("CATWRK"), .value = "2" },
        .{ .code = try b.attributeCode("WATLEV"), .value = "3" },
    };
    var n: usize = 0;
    for (0..each) |_| {
        for ([_]struct { []const u8, []const s57.Attr }{ .{ "UWTROC", &depth }, .{ "WRECKS", &wreck }, .{ "OBSTRN", &depth } }) |kind| {
            const lon = -76.495 + 0.002 * @as(f64, @floatFromInt(n));
            _ = try b.point(try b.objectCode(kind[0]), .{ .lon = lon, .lat = 38.91 }, kind[1]);
            n += 1;
        }
    }
    const cell = try s57.parseCell(a, try b.write(a, null));
    portray.danger_test.share_kinds = share;
    defer portray.danger_test.share_kinds = true;
    const out = (try portray.portrayCellVariants(a, &cell, "")).dangers.?;
    runs.* = portray.danger_test.runs;
    return out[cell.features.len - n ..];
}

test "a rock, a wreck, and an obstruction are three kinds, and two of each kind ask the rules one time" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var one: usize = 0;
    var two: usize = 0;
    var two_each: usize = 0;
    _ = try kindsOutcomes(a, 1, true, &one);
    const got = try kindsOutcomes(a, 2, true, &two);
    const want = try kindsOutcomes(a, 2, false, &two_each);
    // Each of the three has a choice, or the test proves nothing.
    for (want[0..3]) |e| try std.testing.expect(e == .choice);
    // The second of each kind costs no run, and no class takes the runs of
    // another one: three kinds have the runs of three dangers.
    try std.testing.expectEqual(one, two);
    try std.testing.expectEqual(2 * one, two_each);
    var alone: usize = 0;
    _ = try kindsOutcomes(a, 1, false, &alone);
    try std.testing.expectEqual(alone, one);
    try expectSameOutcomes(want, got);
    // The wreck does not look like the rock, so a wreck with the runs of a
    // rock fails above.
    const rock = want[0].choice.shoal[0] orelse want[0].choice.shoal[1].?;
    const wreck = want[1].choice.shoal[0] orelse want[1].choice.shoal[1].?;
    try std.testing.expect(!std.mem.eql(u8, rock, wreck));
}

// Only an S-101 chart can state two directions. Its reader joins them with a comma.
test "a radio calling-in point shows a mark for each of its two directions" {
    portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Case = struct { flow: []const u8, bearing: []const u8, marks: []const u8 };
    const one = "Rotation:GeographicCRS,45;PointInstruction:RDOCAL02";
    const rows = [_]Case{
        .{ .flow = "4", .bearing = "45,225", .marks = one ++ ";Rotation:GeographicCRS,225;PointInstruction:RDOCAL02;Rotation:PortrayalCRS,0" },
        .{ .flow = "4", .bearing = "45", .marks = "Rotation:GeographicCRS,45;PointInstruction:RDOCAL03;Rotation:PortrayalCRS,0" },
        .{ .flow = "1", .bearing = "45", .marks = one },
        // Traffic in one direction has one mark, with the first of the two.
        .{ .flow = "1", .bearing = "45,225", .marks = one },
    };
    var b = try write.Builder.init(a, .{ .dsnm = "TEST11.000", .isdt = "20261228", .params = .{ .cscl = 12000 } });
    var adapted: [rows.len]portray.Adapted = undefined;
    for (rows, &adapted, 0..) |row, *to, i| {
        const at = [3]f64{ -76.47 + @as(f64, @floatFromInt(i)) * 0.01, 38.95, 0 };
        _ = try b.point(try b.objectCode("RDOCAL"), .{ .lon = at[0], .lat = at[1] }, &.{});
        to.* = .{
            .feature_index = @intCast(i),
            .code = "RadioCallingInPoint",
            .primitive = "Point",
            .root = .{ .simple = try a.dupe(@typeInfo(@FieldType(@FieldType(portray.Adapted, "root"), "simple")).pointer.child, &.{
                .{ .name = "trafficFlow", .value = row.flow },
                .{ .name = "orientationValue", .value = row.bearing },
            }) },
            .points = try a.dupe([3]f64, &.{at}),
        };
    }
    const cell = try s57.parseCell(a, try b.write(a, null));
    for (rows, try portray.portrayCellWithAdapted(a, &cell, &adapted, "", .{})) |row, stream| {
        errdefer std.debug.print("{s} {s}: {s}\n", .{ row.flow, row.bearing, stream orelse "-" });
        try std.testing.expect(has(stream, row.marks));
        try std.testing.expectEqual(std.mem.count(u8, row.marks, "PointInstruction"), std.mem.count(u8, stream.?, "PointInstruction"));
    }
}
