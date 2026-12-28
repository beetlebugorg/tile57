//! Variation labels keep the chart precision at a point. Lines show
//! hundredths of a degree and local anomalies show whole degrees.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT

const std = @import("std");
const c = @import("common.zig");
const decimal = @import("decimal.zig");
const Str = []const u8;
const Shape = enum { Point, Curve, Surface };
const label_start = "ViewingGroup:27,31080;DrawingPriority:24";
const label_end = "ViewingGroup:31080;DrawingPriority:12";

fn variation(out: *c.Stream, shape: Shape, a: anytype) c.Error!void {
    try c.checkFor("MagneticVariation", a, &.{"valueOfMagneticVariation"});
    if (shape == .Curve) try out.add("LineStyle:_simple_,,0.64,CHMGF;LineInstruction:_simple_");
    try out.add(if (shape == .Point) "PointInstruction:MAGVAR01" else "PointInstruction:MAGVAR51");
    if (shape == .Surface) return;
    try out.add("LocalOffset:3.51,3.51;FontSize:10;FontColor:CHBLK");
    const raw = c.value(a, "valueOfMagneticVariation") orelse return;
    try out.add(label_start);
    var buf: [32]u8 = undefined;
    if (shape == .Curve) {
        try out.print("TextInstruction:varn {s}", .{try decimal.fixed(&buf, raw, 2, 0)});
    } else try out.textInstruction(try decimal.label(&buf, raw, false));
    try out.add(label_end);
}

fn anomaly(out: *c.Stream, shape: Shape, root: anytype, plain: bool) c.Error!void {
    try c.checkFor("LocalMagneticAnomaly", root.simple, &.{});
    if (shape == .Surface) {
        try out.add("PointInstruction:LOCMAG51");
        try out.add(if (plain) "Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHMGD;LineInstruction:_simple_" else "LineInstruction:CTYARE51");
        try out.add("LocalOffset:3.51,-22.64;FontSize:10;FontColor:CHBLK");
    } else {
        if (shape == .Curve) try out.add("Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHMGF;LineInstruction:_simple_");
        try out.add("PointInstruction:LOCMAG01;LocalOffset:3.51,3.51;FontSize:10;FontColor:CHBLK");
    }
    var found = false;
    for (root.children) |child| {
        if (!c.eq(child.code, "valueOfLocalMagneticAnomaly")) continue;
        if (found or child.nodes.len == 0 or child.nodes.len > 2) return error.Unsupported;
        found = true;
        try out.add(label_start);
        try out.add("TextInstruction:(");
        for (child.nodes, 0..) |node, i| {
            try c.check(node.simple, &.{"magneticAnomalyValue"});
            const raw = c.value(node.simple, "magneticAnomalyValue") orelse return error.Unsupported;
            if (i != 0) try out.append("/");
            var buf: [32]u8 = undefined;
            try out.append(try decimal.fixed(&buf, raw, 0, 0));
            try out.append("°");
        }
        try out.append(")");
        try out.add(label_end);
    }
}

pub fn draw(out: *c.Stream, row: anytype, s: c.Settings) c.Error!void {
    const shape = std.meta.stringToEnum(Shape, row.primitive) orelse return error.Unsupported;
    const local = c.eq(row.code, "LocalMagneticAnomaly");
    const notes = try c.Annotations.read(row.root.children, s.preferred_language, if (local) &.{"valueOfLocalMagneticAnomaly"} else &.{});
    try out.scale(row.root.simple, s);
    try out.start("31080", 12, if (shape == .Surface or (local and shape == .Curve)) "UnderRadar" else s.plane());
    if (local) {
        try anomaly(out, shape, row.root, s.plain_boundaries);
        if (notes.name) |name| try out.pointName(name, "31080");
    } else try variation(out, shape, row.root.simple);
    try out.information("31080", s, notes);
}

test "degree labels round half to even and preserve the sign near zero" {
    const t = std.testing;
    var buf: [32]u8 = undefined;
    try t.expectEqualStrings("-0", try decimal.fixed(&buf, "-0.5", 0, 0));
    try t.expectEqualStrings("2", try decimal.fixed(&buf, "1.5", 0, 0));
    try t.expectEqualStrings("2", try decimal.fixed(&buf, "2.5", 0, 0));
    try t.expectEqualStrings("1.12", try decimal.fixed(&buf, "1.125", 2, 0));
}
