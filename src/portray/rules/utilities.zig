//! Overhead and submarine cables and pipelines. A safe clearance
//! belongs to the cable. A pipe uses its fixed clearance.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const c = @import("common.zig");
const decimal = @import("decimal.zig");
const Str = []const u8;

pub const Kind = enum { CableOverhead, PipelineOverhead, CableSubmarine, PipelineSubmarineOnLand };

fn clearance(class: Str, children: anytype, field: Str) c.Error!?Str {
    const child = try c.single(children, field) orelse return null;
    try c.checkFor(class, child.simple, &.{"verticalClearanceValue"});
    return c.value(child.simple, "verticalClearanceValue");
}

fn overhead(out: *c.Stream, class: Str, cable: bool, category: u16, conspicuous: bool, children: anytype, s: c.Settings) c.Error!void {
    const safe = if (cable) try clearance(class, children, "verticalClearanceSafe") else null;
    const height = safe orelse try clearance(class, children, "verticalClearanceFixed");
    const marked = (height != null or (cable and conspicuous)) and (category == 1 or category == 3);
    try out.add("AlertReference:NavHazard");
    try out.start("12210", 24, s.plane());
    try out.add(if (marked)
        "LineInstruction:CBLOHD01"
    else if (cable)
        "Dash:0,3.6;LineStyle:_simple_,5.4,1.28,CHGRD;LineInstruction:_simple_"
    else
        "LineStyle:_simple_,,0.96,CHGRD;LineInstruction:_simple_");
    if (conspicuous) try out.add("PointInstruction:RACNSP01");
    const raw = height orelse return;
    const group: Str = if (cable and (!marked or conspicuous or safe != null)) "15110" else "12210";
    var buf: [32]u8 = undefined;
    try out.add("LocalOffset:3.51,3.51");
    if (!cable) try out.add("FontSize:10");
    try out.print("FontColor:CHBLK;ViewingGroup:11,{s};DrawingPriority:24", .{group});
    try out.print("TextInstruction:{s}clr {s}", .{ if (safe != null) "sf " else "", try decimal.fixed(&buf, raw, 1, 4) });
    try out.print("ViewingGroup:{s};DrawingPriority:24", .{group});
}

pub fn draw(out: *c.Stream, kind: Kind, row: anytype, s: c.Settings) c.Error!void {
    if (!c.eq(row.primitive, "Curve")) return error.Unsupported;
    const a = row.root.simple;
    const cable = kind == .CableOverhead or kind == .CableSubmarine;
    const elevated = kind == .CableOverhead or kind == .PipelineOverhead;
    // S-57 can also leave a scalar beside the normalized clearance.
    try c.checkFor(@tagName(kind), a, if (kind == .CableOverhead) &.{ "categoryOfCable", "status", "radarConspicuous", "verticalClearanceFixed", "verticalClearanceSafe" } else if (cable) &.{ "categoryOfCable", "status", "radarConspicuous" } else &.{ "categoryOfPipelinePipe", "product", "status", "radarConspicuous", "verticalClearanceFixed", "verticalClearanceSafe" });
    const children = row.root.children;
    const notes = try c.Annotations.read(row.code, row.root, s.preferred_language, if (elevated) &.{ "verticalClearanceFixed", "verticalClearanceSafe" } else &.{});
    var group: Str = "34070";
    try out.scale(a, s);
    switch (kind) {
        .CableOverhead, .PipelineOverhead => {
            group = "12210";
            try overhead(out, row.code, cable, try c.code(a, "categoryOfCable") orelse 0, try c.flag(a, "radarConspicuous"), children, s);
        },
        .CableSubmarine => {
            const category = try c.code(a, "categoryOfCable") orelse 0;
            const disused = (try c.codes(5, a, "status")).isSet(4);
            try out.print("DisplayPlane:{s}", .{s.plane()});
            if (!disused and category == 6) {
                group = "24010";
                try out.add("ViewingGroup:24010;DrawingPriority:18;Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHMGD;LineInstruction:_simple_");
            } else {
                const line: Str = if (disused) "CBLSUB08" else if (category == 10) "CBLSUB07" else "CBLSUB06";
                try out.print("ViewingGroup:34070;DrawingPriority:9;LineInstruction:{s}", .{line});
            }
        },
        .PipelineSubmarineOnLand => {
            const categories = try c.codes(8, a, "categoryOfPipelinePipe");
            const product = try c.codes(4, a, "product");
            const pipe = categories.isSet(2) or categories.isSet(3) or categories.isSet(4) or categories.isSet(5) or categories.isSet(7);
            try out.start(group, 18, s.plane());
            try out.add(if (pipe or product.isSet(3)) "LineInstruction:PIPSOL06" else "LineInstruction:PIPSOL05");
        },
    }
    if (notes.name) |name| try out.pointName(name, group);
    try out.information(group, s, notes);
}

test "when both clearances are given the cable marks the safe one" {
    const Pair = struct { name: Str, value: Str };
    const Node = struct { simple: []const Pair };
    const Child = struct { code: Str, nodes: []const Node };
    const children = [_]Child{
        .{ .code = "verticalClearanceFixed", .nodes = &.{.{ .simple = &.{.{ .name = "verticalClearanceValue", .value = "12.4" }} }} },
        .{ .code = "verticalClearanceSafe", .nodes = &.{.{ .simple = &.{.{ .name = "verticalClearanceValue", .value = "8.7" }} }} },
    };
    const s = c.Settings{ .shared_edges = false, .contours = .{ .shallow = 2, .safety = 10, .deep = 30, .four_shades = true } };
    var out = c.Stream{};
    try overhead(&out, "CableOverhead", true, 1, false, &children, s);
    const std = @import("std");
    try std.testing.expect(std.mem.indexOf(u8, out.slice(), "LineInstruction:CBLOHD01;") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.slice(), "ViewingGroup:11,15110;") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.slice(), "TextInstruction:sf clr  8.7;") != null);
    out.len = 0;
    try overhead(&out, "CableOverhead", true, 3, false, children[0..1], s);
    try std.testing.expect(std.mem.indexOf(u8, out.slice(), "ViewingGroup:11,12210;") != null);
    out.len = 0;
    try overhead(&out, "CableOverhead", true, 1, false, @as([]const Child, &.{}), s);
    try std.testing.expect(std.mem.indexOf(u8, out.slice(), "CBLOHD01") == null);
    try std.testing.expect(std.mem.indexOf(u8, out.slice(), "TextInstruction:") == null);
    out.len = 0;
    try overhead(&out, "PipelineOverhead", false, 0, false, &children, s);
    try std.testing.expect(std.mem.indexOf(u8, out.slice(), "TextInstruction:clr 12.4;") != null);
}
