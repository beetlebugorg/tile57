//! Bridge spans carry their own clearance labels. The parent bridge
//! supplies the name and the shared geometry in the joined result.
const std = @import("std");
const c = @import("common.zig");
const fixed = @import("decimal.zig").fixed;
const Str = []const u8;

const Marker = struct {
    name: Str,
    attribute: Str,
    prefix: Str,
};
const spans = [_]Marker{
    .{ .name = "verticalClearanceFixed", .attribute = "verticalClearanceValue", .prefix = "V.clr " },
    .{ .name = "verticalClearanceClosed", .attribute = "verticalClearanceValue", .prefix = "V.clr cl " },
    .{ .name = "verticalClearanceOpen", .attribute = "verticalClearanceValue", .prefix = "V.clr op " },
    .{ .name = "horizontalClearanceFixed", .attribute = "horizontalClearanceValue", .prefix = "H.clr " },
};

pub fn draw(out: *c.Stream, row: anytype, settings: c.Settings) c.Error!void {
    const area = c.eq(row.primitive, "Surface");
    if (!area and !c.eq(row.primitive, "Curve")) return error.Unsupported;
    const attrs = row.root.simple;
    const opens = c.eq(row.code, "SpanOpening");
    try c.checkFor(row.code, attrs, &.{ "verticalClearanceFixed", "verticalClearanceClosed", "verticalClearanceOpen", "horizontalClearanceValue", "categoryOfOpeningBridge", "openingBridge" });
    const notes = try c.Annotations.read(row.root.children, settings.preferred_language, &.{ "verticalClearanceFixed", "verticalClearanceOpen", "verticalClearanceClosed", "horizontalClearanceFixed" });
    try out.scale(attrs, settings);
    try out.start("12210", 24, settings.plane());
    try out.add(if (area) "LineStyle:_simple_,,1.28,CHGRD;LineInstruction:_simple_" else "LineStyle:_simple_,,1.6,CHGRD;LineInstruction:_simple_");
    if (opens) try out.add("PointInstruction:BRIDGE01");
    try out.add("TextAlignHorizontal:Center");
    if (!area) try out.add("TextAlignVertical:Center");
    var num: usize = 0;
    const offsets = [_]Str{ "0,0", "0,-3.51", "0,-7.02", "0,-10.53" };
    for (spans, 0..) |item, i| {
        if ((i == 0 and opens) or ((i == 1 or i == 2) and !opens)) continue;
        const node = try c.single(row.root.children, item.name) orelse continue;
        try c.check(node.simple, &.{item.attribute});
        const raw = c.value(node.simple, item.attribute) orelse continue;
        const offset = offsets[num + @as(usize, @intFromBool(!area))];
        try out.print("LocalOffset:{s}", .{offset});
        if (num == 0) try out.add("FontColor:CHBLK");
        try out.add("ViewingGroup:11,12210;DrawingPriority:24");
        var buf: [32]u8 = undefined;
        try out.print("TextInstruction:{s}{s}", .{ item.prefix, try fixed(&buf, raw, 1, 4) });
        try out.add("ViewingGroup:12210;DrawingPriority:24");
        num += 1;
    }
    if (num == 0) return error.Unsupported;
    try out.information("12210", settings, notes);
}
