//! The display items of an instruction stream: each drawing instruction gives
//! one item with the state of the stream at that instruction.

const std = @import("std");
const portray = @import("portray");

const Item = portray.Item;

const Case = struct {
    name: []const u8,
    raw: []const u8,
    want: []const Item,
};

const cases = [_]Case{
    .{
        .name = "a fill has the first part of ColorFill as its colour",
        .raw = "ViewingGroup:13030;DrawingPriority:3;DisplayPlane:UnderRadar;ColorFill:DEPMS,0.5",
        .want = &.{.{ .kind = .fill, .id = "", .color = "DEPMS", .viewing_group = "13030", .priority = 3, .plane = "UnderRadar", .instruction = 3 }},
    },
    .{
        .name = "a pattern has its id and no colour",
        .raw = "ViewingGroup:90000;DrawingPriority:9;DisplayPlane:UnderRadar;AreaFillReference:DIAMOND1",
        .want = &.{.{ .kind = .pattern, .id = "DIAMOND1", .color = "", .viewing_group = "90000", .priority = 9, .plane = "UnderRadar", .instruction = 3 }},
    },
    .{
        .name = "a symbol has its id and the first viewing group of the list",
        .raw = "AlertReference:NavHazard;Hover:true;ViewingGroup:27010,21;DrawingPriority:24;DisplayPlane:OverRadar;PointInstruction:BOYCAN11",
        .want = &.{.{ .kind = .symbol, .id = "BOYCAN11", .color = "", .viewing_group = "27010", .priority = 24, .plane = "OverRadar", .instruction = 5 }},
    },
    .{
        .name = "a _simple_ line has the id simple and the last part of LineStyle",
        .raw = "ViewingGroup:13010;DrawingPriority:24;LineStyle:_simple_,,0.64,DEPSC;LineInstruction:_simple_",
        .want = &.{.{ .kind = .line, .id = "simple", .color = "DEPSC", .viewing_group = "13010", .priority = 24, .plane = "", .instruction = 3 }},
    },
    .{
        .name = "a complex line has its style and no colour",
        .raw = "LineStyle:_simple_,,0.32,CHMGD;ViewingGroup:26050;LineInstruction:CTNARE51",
        .want = &.{.{ .kind = .line, .id = "CTNARE51", .color = "", .viewing_group = "26050", .priority = 0, .plane = "", .instruction = 2 }},
    },
    .{
        .name = "a text has the colour of the last FontColor",
        .raw = "ViewingGroup:21;DrawingPriority:24;FontColor:CHBLK;TextInstruction:by 7,21,24",
        .want = &.{.{ .kind = .text, .id = "by 7,21,24", .color = "CHBLK", .viewing_group = "21", .priority = 24, .plane = "", .instruction = 3 }},
    },
    .{
        .name = "a text has its characters, and no escapes",
        .raw = "FontColor:CHBLK;TextInstruction:Fort&m No&c 4&s &as",
        .want = &.{.{ .kind = .text, .id = "Fort, No: 4; &s", .color = "CHBLK", .viewing_group = "", .priority = 0, .plane = "", .instruction = 1 }},
    },
    .{
        .name = "empty instructions do not count, and colon-less ones do",
        .raw = ";;ClearGeometry;;PointInstruction:QUESMRK1;",
        .want = &.{.{ .kind = .symbol, .id = "QUESMRK1", .color = "", .viewing_group = "", .priority = 0, .plane = "", .instruction = 1 }},
    },
    .{
        .name = "the state changes between the items of one stream",
        .raw = "ViewingGroup:13030;DrawingPriority:3;DisplayPlane:UnderRadar;AlertReference:SafetyContour;ColorFill:DEPMS;" ++
            "ViewingGroup:90000;DrawingPriority:9;DisplayPlane:UnderRadar;AreaFillReference:DIAMOND1;" ++
            "ViewingGroup:13030;DrawingPriority:3;DisplayPlane:UnderRadar;AlertReference",
        .want = &.{
            .{ .kind = .fill, .id = "", .color = "DEPMS", .viewing_group = "13030", .priority = 3, .plane = "UnderRadar", .instruction = 4 },
            .{ .kind = .pattern, .id = "DIAMOND1", .color = "", .viewing_group = "90000", .priority = 9, .plane = "UnderRadar", .instruction = 8 },
        },
    },
    .{
        .name = "a stream with no drawing instruction gives no items",
        .raw = "ViewingGroup:13030;DrawingPriority:3",
        .want = &.{},
    },
    .{
        .name = "an empty stream gives no items",
        .raw = "",
        .want = &.{},
    },
};

test "portray.items gives the item fields of each instruction kind" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for (cases) |c| {
        const got = try portray.items(arena.allocator(), c.raw);
        errdefer std.debug.print("case: {s}\n", .{c.name});
        try std.testing.expectEqual(c.want.len, got.len);
        for (c.want, got) |w, g| {
            try std.testing.expectEqual(w.kind, g.kind);
            try std.testing.expectEqualStrings(w.id, g.id);
            try std.testing.expectEqualStrings(w.color, g.color);
            try std.testing.expectEqualStrings(w.viewing_group, g.viewing_group);
            try std.testing.expectEqual(w.priority, g.priority);
            try std.testing.expectEqualStrings(w.plane, g.plane);
            try std.testing.expectEqual(w.instruction, g.instruction);
        }
    }
}

test "an item keeps each viewing group of its instruction" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const got = try portray.items(arena.allocator(), "ViewingGroup:27010;PointInstruction:BOYCAN01;ViewingGroup:27010,27050;PointInstruction:TOPMAR13");
    try std.testing.expectEqualStrings("27010", got[0].viewing_groups);
    try std.testing.expectEqualStrings("27010", got[1].viewing_group);
    try std.testing.expectEqualStrings("27010,27050", got[1].viewing_groups);
}

test "the instruction index of an item points at its source instruction" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const raw = "ViewingGroup:27010;DrawingPriority:24;PointInstruction:BOYCAN11;;LineStyle:_simple_,,0.64,CHBLK;" ++
        "LineInstruction:_simple_;FontColor:CHBLK;TextInstruction:by 7;ColorFill:DEPVS;AreaFillReference:DIAMOND1";
    var parts = std.ArrayList([]const u8).empty;
    var it = std.mem.splitScalar(u8, raw, ';');
    while (it.next()) |p| if (p.len > 0) try parts.append(arena.allocator(), p);
    const got = try portray.items(arena.allocator(), raw);
    const prefix = [_][]const u8{ "PointInstruction:", "LineInstruction:", "TextInstruction:", "ColorFill:", "AreaFillReference:" };
    try std.testing.expectEqual(prefix.len, got.len);
    for (prefix, got) |p, g| try std.testing.expect(std.mem.startsWith(u8, parts.items[g.instruction], p));
}
