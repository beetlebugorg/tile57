//! The rule trace on a real chart: `portray.traced` over the sample chart
//! bindings/go/testdata/US5MD1MC.000 (the path is relative to the build root,
//! the same as the API tests read it).

const std = @import("std");
const s57 = @import("s57");
const adapter = @import("s101").adapter;
const portray = @import("portray");
const testing = std.testing;

const sample = "bindings/go/testdata/US5MD1MC.000";

/// The embedded rule source of a module (rules_embed.zig).
extern fn tg_embedded_lua(name: [*]const u8, nlen: usize, out_len: *usize) callconv(.c) ?[*]const u8;

fn ruleSource(name: []const u8) []const u8 {
    var len: usize = 0;
    const p = tg_embedded_lua(name.ptr, name.len, &len) orelse return "";
    return p[0..len];
}

fn testIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

/// The sample chart. The file bytes come from `arena`; the chart from the
/// test allocator (free it with `deinit`).
fn loadSample(arena: std.mem.Allocator) !s57.Cell {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testIo(), sample, arena, .unlimited);
    return s57.parseCell(testing.allocator, bytes);
}

/// The chart feature indexes of the features that adapt to S-101 class `code`.
fn featuresOf(a: std.mem.Allocator, adapted: []const adapter.Adapted, code: []const u8) ![]u32 {
    var out = std.ArrayList(u32).empty;
    for (adapted) |ad| if (std.mem.eql(u8, ad.code, code)) try out.append(a, @intCast(ad.feature_index));
    return out.items;
}

fn joinEmits(a: std.mem.Allocator, events: []const portray.TraceEvent) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    for (events) |ev| switch (ev) {
        .emit => |e| try out.appendSlice(a, e.text),
        else => {},
    };
    return out.items;
}

test "a BOYLAT trace starts with its rule and reads the attributes of the rule" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = try loadSample(a);
    defer cell.deinit();
    portray.setQuiet(true);

    const adapted = try adapter.adaptCell(a, &cell);
    const buoys = try featuresOf(a, adapted, "LateralBuoy");
    try testing.expect(buoys.len > 0);
    try testing.expectEqual(@as(u16, 17), cell.features[buoys[0]].objl); // BOYLAT

    const tr = try portray.traced(a, &cell, "", .{}, buoys[0..1]);
    try testing.expectEqual(@as(usize, 1), tr.len);
    try testing.expectEqual(buoys[0], tr[0].feature);
    const ev = tr[0].events;
    try testing.expect(ev.len > 0);
    try testing.expectEqualStrings("LateralBuoy", ev[0].rule.name);
    try testing.expectEqualStrings("LateralBuoy.lua", ev[0].rule.source);

    // Each attribute read names an attribute that a chunk of the trace reads:
    // the rule file, a rule chunk it calls, or the framework that wraps the
    // rule (dates, scale, names, information). The rule file itself reads one
    // or more of them.
    const chunks = [_][]const u8{ "LateralBuoy", "PortrayalAPI", "PortrayalModel", "S100Scripting", "main" };
    var attrs: usize = 0;
    var in_rule: usize = 0;
    for (ev) |e| switch (e) {
        .attr => |at| {
            attrs += 1;
            if (std.mem.indexOf(u8, ruleSource("LateralBuoy"), at.code) != null) in_rule += 1;
            var found = false;
            for (chunks) |c| found = found or std.mem.indexOf(u8, ruleSource(c), at.code) != null;
            for (ev) |e2| switch (e2) {
                .call => |cl| found = found or std.mem.indexOf(u8, ruleSource(stem(cl.source)), at.code) != null,
                else => {},
            };
            if (!found) std.debug.print("attribute not in a chunk of the trace: {s}\n", .{at.code});
            try testing.expect(found);
        },
        else => {},
    };
    try testing.expect(attrs > 0);
    try testing.expect(in_rule > 0);
}

fn stem(source: []const u8) []const u8 {
    var s = source;
    if (std.mem.lastIndexOfScalar(u8, s, '/')) |k| s = s[k + 1 ..];
    if (std.mem.endsWith(u8, s, ".lua")) s = s[0 .. s.len - 4];
    return s;
}

test "a trace of 3 features changes no instruction text of the chart" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = try loadSample(a);
    defer cell.deinit();
    portray.setQuiet(true);

    const adapted = try adapter.adaptCell(a, &cell);
    const buoys = try featuresOf(a, adapted, "LateralBuoy");
    const areas = try featuresOf(a, adapted, "DepthArea");
    const lights = try featuresOf(a, adapted, "LightAllAround");
    try testing.expect(buoys.len > 0 and areas.len > 0 and lights.len > 0);
    const three = [_]u32{ buoys[0], areas[areas.len / 2], lights[0] };

    const plain = try portray.portrayCellWith(a, &cell, "", .{});
    const streams = try portray.tracedStreams(a, &cell, "", .{}, &three);
    try testing.expectEqual(plain.len, streams.len);
    for (plain, streams) |p, t| {
        try testing.expectEqualStrings(p orelse "", t orelse "");
        try testing.expectEqual(p == null, t == null);
    }

    // The emitted text of each traced feature, joined in order, is its
    // instruction text.
    const tr = try portray.traced(a, &cell, "", .{}, &three);
    for (tr) |ft| {
        try testing.expect(ft.instructions != null);
        try testing.expectEqualStrings(plain[ft.feature].?, ft.instructions.?);
        try testing.expectEqualStrings(ft.instructions.?, try joinEmits(a, ft.events));
    }
}

test "a DepthArea trace calls DEPARE03 at a line of its chunk" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = try loadSample(a);
    defer cell.deinit();
    portray.setQuiet(true);

    const adapted = try adapter.adaptCell(a, &cell);
    const areas = try featuresOf(a, adapted, "DepthArea");
    try testing.expect(areas.len > 0);
    const tr = try portray.traced(a, &cell, "", .{}, areas[0..1]);
    try testing.expectEqualStrings("DepthArea", tr[0].events[0].rule.name);
    var found = false;
    for (tr[0].events) |e| switch (e) {
        .call => |cl| if (std.mem.eql(u8, cl.name, "DEPARE03")) {
            try testing.expectEqualStrings("DEPARE03.lua", cl.source);
            try testing.expect(cl.line > 0);
            found = true;
        },
        else => {},
    };
    try testing.expect(found);
}

test "a light on a buoy finds its co-located or associated features" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = try loadSample(a);
    defer cell.deinit();
    portray.setQuiet(true);

    const adapted = try adapter.adaptCell(a, &cell);
    var aids = std.ArrayList(u32).empty;
    for ([_][]const u8{ "LightAllAround", "LightSectored", "LateralBuoy", "LateralBeacon" }) |code|
        try aids.appendSlice(a, try featuresOf(a, adapted, code));
    const tr = try portray.traced(a, &cell, "", .{}, aids.items);
    var colocated = false;
    var assoc = false;
    for (tr) |ft| for (ft.events) |e| switch (e) {
        .spatial => |sp| if (sp.count > 0) {
            if (std.mem.eql(u8, sp.kind, "colocated")) colocated = true;
            if (std.mem.eql(u8, sp.kind, "assoc")) assoc = true;
        },
        else => {},
    };
    try testing.expect(colocated or assoc);
}

test "a traced rule from a rules folder has no debug library" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = try loadSample(a);
    defer cell.deinit();
    portray.setQuiet(true);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try std.fs.path.join(a, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    const rule =
        \\function LateralBuoy(feature, featurePortrayal, contextParameters)
        \\  local seen = debug == nil and 'NODEBUG' or 'HASDEBUG'
        \\  featurePortrayal:AddInstructions('ViewingGroup:27010;DrawingPriority:24;DisplayPlane:UnderRadar;PointInstruction:' .. seen)
        \\  return 27010
        \\end
    ;
    try std.Io.Dir.cwd().writeFile(testIo(), .{ .sub_path = try std.fs.path.join(a, &.{ dir, "LateralBuoy.lua" }), .data = rule });

    const adapted = try adapter.adaptCell(a, &cell);
    const buoys = try featuresOf(a, adapted, "LateralBuoy");
    const tr = try portray.traced(a, &cell, dir, .{}, buoys[0..1]);
    try testing.expect(std.mem.indexOf(u8, tr[0].instructions.?, "PointInstruction:NODEBUG") != null);
    try testing.expectEqualStrings("LateralBuoy", tr[0].events[0].rule.name);
    try testing.expect(std.mem.endsWith(u8, tr[0].events[0].rule.source, "/LateralBuoy.lua"));
}
