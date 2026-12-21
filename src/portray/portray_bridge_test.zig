//! The boundary between the S-101 Lua rules and the host. The rules path goes
//! into package.path as data, and the bridge accessors check every feature ID
//! that comes from Lua. These tests drive the C shim with hostile values.

const std = @import("std");
const s57 = @import("s57");
const portray = @import("portray");

extern fn tg_rules_path_probe(dir: [*]const u8, len: usize) callconv(.c) c_int;

fn probe(dir: []const u8) c_int {
    return tg_rules_path_probe(dir.ptr, dir.len);
}

test "the rules path goes into package.path byte for byte" {
    // Quotes, a long-bracket close, a newline, and ".." stay data.
    try std.testing.expectEqual(@as(c_int, 0), probe("/tmp/r'u\"l]]e\ns/../x"));
    try std.testing.expectEqual(@as(c_int, 0), probe("/opt/s101/Rules"));
    // An attempt to close the old string literal and run code runs nothing.
    try std.testing.expectEqual(@as(c_int, 0), probe("x' T57_HIT = 1 --"));
    try std.testing.expectEqual(@as(c_int, 0), probe("x]] T57_HIT = 1 --[["));
    try std.testing.expectEqual(@as(c_int, 0), probe("x'\nT57_HIT = 1\n--"));
}

test "a rules path with a NUL, ';', or '?' is rejected" {
    try std.testing.expectEqual(@as(c_int, -1), probe("/opt/a\x00b"));
    try std.testing.expectEqual(@as(c_int, -1), probe("/opt/a;/evil"));
    try std.testing.expectEqual(@as(c_int, -1), probe("/opt/a?"));
    try std.testing.expectEqual(@as(c_int, -1), probe(""));
}

fn depthCell(a: std.mem.Allocator, feats: []const s57.Feature) s57.Cell {
    return .{
        .params = .{},
        .vectors = &.{},
        .features = feats,
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(std.testing.allocator),
    };
}

test "a hostile rules path that does not exist falls back to the embedded rules" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const attrs = [_]s57.Attr{
        .{ .code = s57.ATTR_DRVAL1, .value = "5" },
        .{ .code = s57.ATTR_DRVAL2, .value = "10" },
    };
    const feats = [_]s57.Feature{.{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 42, .attrs = &attrs }};
    var cell = depthCell(a, &feats);
    defer cell.arena.deinit();
    portray.setQuiet(true);
    // With the path in Lua source, this path stopped the load. As data, it is
    // a folder with no rules in it, so the embedded rules run.
    const streams = try portray.portrayCell(a, &cell, "/nonexistent/x' .. error('injected') .. '");
    try std.testing.expectEqual(@as(usize, 1), streams.len);
    const s = streams[0] orelse return error.NoStream;
    try std.testing.expect(std.mem.indexOf(u8, s, "ColorFill:") != null);
}

fn runChunk(chunk: []const u8) !c_int {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const feats = [_]s57.Feature{.{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 75, .attrs = &.{} }};
    var cell = depthCell(a, &feats);
    defer cell.arena.deinit();
    const pts = [_][3]f64{.{ -76.5, 38.9, 0 }};
    var adapted = [_]portray.Adapted{.{ .feature_index = 0, .code = "LightAllAround", .primitive = "Point", .points = &pts }};
    return portray.probeBridge(a, &cell, &adapted, chunk);
}

test "the bridge serves a good feature ID" {
    try std.testing.expectEqual(@as(c_int, 0), try runChunk(
        \\local ids = HostGetFeatureIDs()
        \\assert(#ids == 1 and ids[1] == "0")
        \\assert(HostFeatureGetCode("0") == "LightAllAround")
        \\assert(HostFeatureGetCode(0) == "LightAllAround")
        \\assert(_HostFeaturePrimitive("0") == "Point")
        \\local p = _HostFeaturePoints("0")
        \\assert(#p == 1 and tonumber(p[1][1]) == -76.5)
        \\assert(#HostSpatialGetAssociatedFeatureIDs("0#P") == 0)
        \\assert(HostFeatureGetComplexAttributeCount("0", "", "featureName") == 0)
        \\assert(#HostFeatureGetSimpleAttribute("0", "", "colour") == 0)
        \\assert(#HostFeatureGetAssociatedFeatureIDs("0", "StructureEquipment") == 0)
        \\tg_store(0, "x")
    ));
}

test "the bridge gives a Lua error for a bad feature ID" {
    const bad = [_][]const u8{
        "HostFeatureGetCode('1')", // one past the end
        "HostFeatureGetCode('-1')",
        "HostFeatureGetCode('18446744073709551615')",
        "HostFeatureGetCode('99999999999999999999999')",
        "HostFeatureGetCode('0x0')",
        "HostFeatureGetCode(' 0')",
        "HostFeatureGetCode('')",
        "HostFeatureGetCode(-1)",
        "HostFeatureGetCode(1)",
        "HostFeatureGetCode(0.5)",
        "HostFeatureGetCode({})",
        "HostFeatureGetCode(nil)",
        "_HostFeaturePrimitive('7')",
        "_HostFeaturePoints('4294967296')",
        "HostFeatureGetSimpleAttribute('2', '', 'colour')",
        "HostFeatureGetComplexAttributeCount('-5', '', 'featureName')",
        "HostFeatureGetAssociatedFeatureIDs('9', 'StructureEquipment')",
        "HostSpatialGetAssociatedFeatureIDs('3#P')",
        "HostSpatialGetAssociatedFeatureIDs('-1#P')",
        "tg_store(1, 'x')",
        "tg_store(-1, 'x')",
        "tg_store(math.maxinteger, 'x')",
    };
    for (bad) |chunk| {
        std.testing.expectEqual(@as(c_int, 1), try runChunk(chunk)) catch |e| {
            std.debug.print("chunk did not fail: {s}\n", .{chunk});
            return e;
        };
    }
}

extern fn tg_embedded_lua(name_ptr: [*]const u8, name_len: usize, out_len: *usize) callconv(.c) ?[*]const u8;

/// Portray one DepthArea with the rules dir `dir`. Returns the stream, or null
/// when the portrayal fails or gives no stream.
fn portrayDepthArea(a: std.mem.Allocator, dir: []const u8) ?[]const u8 {
    const attrs = [_]s57.Attr{
        .{ .code = s57.ATTR_DRVAL1, .value = "5" },
        .{ .code = s57.ATTR_DRVAL2, .value = "10" },
    };
    const feats = [_]s57.Feature{.{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 42, .attrs = &attrs }};
    var cell = depthCell(a, &feats);
    defer cell.arena.deinit();
    portray.setQuiet(true);
    const streams = portray.portrayCell(a, &cell, dir) catch return null;
    if (streams.len != 1) return null;
    return streams[0];
}

/// Write `prefix` then the embedded DepthArea rule as DepthArea.lua in a new
/// temporary rules dir, and portray one DepthArea with it.
fn portrayWithRule(a: std.mem.Allocator, prefix: []const u8, marker: *bool) !?[]const u8 {
    var len: usize = 0;
    const src = tg_embedded_lua("DepthArea", "DepthArea".len, &len) orelse return error.NoEmbeddedRule;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const rule = try std.mem.concat(a, u8, &.{ prefix, "\n", src[0..len] });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "DepthArea.lua", .data = rule });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "payload.lua", .data = "T57_PAYLOAD = true" });
    const out = portrayDepthArea(a, dir);
    marker.* = if (tmp.dir.access(std.testing.io, "MARK", .{})) |_| true else |_| false;
    return out;
}

fn hasFill(s: ?[]const u8) bool {
    const v = s orelse return false;
    return std.mem.indexOf(u8, v, "ColorFill:") != null;
}

test "the rules portray a DepthArea from the embedded rules and from a rules dir" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The embedded rules, with no rules dir.
    try std.testing.expect(hasFill(portrayDepthArea(a, "")));
    // A rules dir that holds a copy of the vendored DepthArea rule.
    var mark = false;
    try std.testing.expect(hasFill(try portrayWithRule(a, "-- copy", &mark)));
    try std.testing.expect(!mark);
}

test "a rule that reaches for io, os, debug, or code loading runs nothing" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const hostile = [_][]const u8{
        "io.open(MARK_PATH, 'w'):close()",
        "os.execute('touch ' .. MARK_PATH)",
        "local x = require 'io'; x.open(MARK_PATH, 'w'):close()",
        "package.loadlib('libc.so.6', 'system')",
        "dofile(RULES .. '/payload.lua')",
        "loadfile(RULES .. '/payload.lua')()",
        "load('T57_PAYLOAD = true')()",
        "assert(debug.getinfo(1))",
    };
    for (hostile) |h| {
        // The rule finds its own dir in package.path, where the marker goes.
        const prefix = try std.fmt.allocPrint(a,
            \\local RULES = package.path:match('^([^;]*)/%?%.lua;')
            \\local MARK_PATH = RULES .. '/MARK'
            \\{s}
        , .{h});
        var mark = false;
        const out = try portrayWithRule(a, prefix, &mark);
        if (hasFill(out)) {
            std.debug.print("hostile rule ran: {s}\n", .{h});
            return error.TestUnexpectedResult;
        }
        try std.testing.expect(!mark);
    }
}
