//! Points with the same class and the same attributes share one run of their
//! rule. These tests hold the cases where they must not: a second point at the
//! place, and a rule that reads the place.

const std = @import("std");
const s57 = @import("s57");
const portray = @import("portray");

const write = s57.write;

fn chart(a: std.mem.Allocator) !write.Builder {
    return write.Builder.init(a, .{ .dsnm = "TEST01.000", .isdt = "20261221", .params = .{ .cscl = 12000 } });
}

/// Three points with the same attributes at three places.
const places = [_]write.Point{ .{ .lon = -76.47, .lat = 38.95 }, .{ .lon = -76.46, .lat = 38.95 }, .{ .lon = -76.45, .lat = 38.94 } };

fn portrayWith(a: std.mem.Allocator, b: *write.Builder, class: []const u8, rule: []const u8) !portray.CellPortrayal {
    portray.setQuiet(true);
    const parsed = try s57.parseCell(a, try write.writeCell(a, b.cell(), null));
    if (rule.len == 0) return portray.portrayCellVariants(a, &parsed, "");
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const file = try std.fmt.allocPrint(a, "{s}.lua", .{class});
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = file, .data = rule });
    return portray.portrayCellVariants(a, &parsed, try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path}));
}

fn has(stream: ?[]const u8, text: []const u8) !void {
    if (std.mem.indexOf(u8, stream orelse return error.NoStream, text) != null) return;
    std.debug.print("no '{s}' in '{s}'\n", .{ text, stream.? });
    return error.NotFound;
}

test "a white light with another one at its place has its own flare" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b = try chart(a);
    const attrs = [_]s57.Attr{
        .{ .code = try b.attributeCode("COLOUR"), .value = "1" },
        .{ .code = try b.attributeCode("LITCHR"), .value = "2" },
        .{ .code = try b.attributeCode("SIGPER"), .value = "4" },
    };
    const lights = try b.objectCode("LIGHTS");
    for (places) |p| _ = try b.point(lights, p, &attrs);
    _ = try b.point(lights, places[2], &attrs);

    const cp = try portrayWith(a, &b, "", "");
    for ([_][]const ?[]const u8{ cp.base, cp.simplified.? }) |streams| {
        try has(streams[0], "Rotation:PortrayalCRS,135");
        try std.testing.expectEqualStrings(streams[0].?, streams[1].?);
        try has(streams[2], "Rotation:PortrayalCRS,45");
        try has(streams[3], "Rotation:PortrayalCRS,45");
        // The second text at the place is one line lower.
        try has(streams[3], "TextVerticalOffset:");
    }
}

const buoy_head =
    \\function LateralBuoy(feature, featurePortrayal, contextParameters)
    \\  runs = (runs or 0) + 1
    \\
;
const buoy_tail =
    \\  return 27010
    \\end
;

fn buoys(a: std.mem.Allocator, rule: []const u8) !portray.CellPortrayal {
    var b = try chart(a);
    const attrs = [_]s57.Attr{.{ .code = try b.attributeCode("CATLAM"), .value = "2" }};
    for (places) |p| _ = try b.point(try b.objectCode("BOYLAT"), p, &attrs);
    _ = try b.point(try b.objectCode("BOYLAT"), .{ .lon = -76.44, .lat = 38.94 }, &.{.{ .code = attrs[0].code, .value = "1" }});
    return portrayWith(a, &b, "LateralBuoy", rule);
}

test "the rule of equal points runs one time" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const cp = try buoys(arena.allocator(), buoy_head ++
        "  featurePortrayal:AddInstructions('TextInstruction:run ' .. runs)\n" ++ buoy_tail);
    for (cp.base[0..3]) |s| try has(s, "TextInstruction:run 1");
    try has(cp.base[3], "TextInstruction:run 2");
}

test "a rule that reads the place of a point runs for each point" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{
        "feature.Point.X .. '/' .. feature.Point.Y",
        "feature.Spatial.Spatial.X .. '/' .. feature.Spatial.Spatial.Y",
        "feature.Point.ScaledX:ToNumber() .. '/' .. feature.Point.ScaledY:ToNumber()",
    }) |read| {
        const cp = try buoys(a, try std.mem.concat(a, u8, &.{ buoy_head, "  featurePortrayal:AddInstructions('TextInstruction:at ' .. ", read, ")\n", buoy_tail }));
        for ([_][]const ?[]const u8{ cp.base, cp.simplified.? }) |streams| {
            try has(streams[0], "TextInstruction:at -76.47/38.95");
            try has(streams[1], "TextInstruction:at -76.46/38.95");
            try has(streams[2], "TextInstruction:at -76.45/38.94");
        }
    }
    // The ID of a point is in the ID of its geometry.
    const cp = try buoys(a, buoy_head ++
        "  featurePortrayal:AddInstructions('SpatialReference:' .. InstructionSpatialReference(feature:GetSpatialAssociation()))\n" ++ buoy_tail);
    try has(cp.base[0], "SpatialReference:0#P");
    try has(cp.base[1], "SpatialReference:1#P");
    try has(cp.base[2], "SpatialReference:2#P");
    // A buoy after the equal ones has the number that it has without them. The
    // tiles compare the streams of two passes, and the number is in the text.
    try has(cp.base[3], "SpatialReference:3#P");
}

fn wrecks(a: std.mem.Allocator, rule: []const u8) !portray.CellPortrayal {
    var b = try chart(a);
    const attrs = [_]s57.Attr{
        .{ .code = try b.attributeCode("CATWRK"), .value = "2" },
        .{ .code = try b.attributeCode("VALSOU"), .value = "7.5" },
        .{ .code = try b.attributeCode("QUASOU"), .value = "6" },
        .{ .code = try b.attributeCode("WATLEV"), .value = "3" },
    };
    for (places) |p| _ = try b.point(try b.objectCode("WRECKS"), p, &attrs);
    return portrayWith(a, &b, "Wreck", rule);
}

test "equal dangers have the same results for each safety contour" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const shared = try wrecks(a, "");
    // A rule that reads the place, and then does the same: each wreck has its own run.
    const own = try wrecks(a,
        \\require 'WRECKS05'
        \\function Wreck(feature, featurePortrayal, contextParameters)
        \\  if feature.Point.X < 0 then WRECKS05(feature, featurePortrayal, contextParameters, 34050) end
        \\  return 34050
        \\end
    );
    try std.testing.expectEqualDeep(shared.dangers.?[0], shared.dangers.?[1]);
    try std.testing.expectEqualDeep(shared.dangers.?[0], shared.dangers.?[2]);
    try std.testing.expect(shared.dangers.?[0] == .choice);
    try std.testing.expectEqualDeep(own.dangers.?[0], own.dangers.?[2]);

    const at = try wrecks(a,
        \\function Wreck(feature, featurePortrayal, contextParameters)
        \\  featurePortrayal:AddInstructions('TextInstruction:' .. feature.Point.X .. '/' .. contextParameters.SafetyContour:ToNumber())
        \\  return 34050
        \\end
    );
    for (at.dangers.?, [_][]const u8{ "TextInstruction:-76.47/", "TextInstruction:-76.46/", "TextInstruction:-76.45/" }) |d, text| {
        for (d.choice.shoal) |s| if (s) |stream| try has(stream, text);
        try has(d.choice.shoal[@backingInt(s57.danger.Outcome.normal)], "/6.5");
        try has(d.choice.deep[@backingInt(s57.danger.Outcome.isolated)], "/7.5");
    }
}
