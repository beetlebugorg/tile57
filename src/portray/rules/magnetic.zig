//! Variation labels keep the chart precision at a point. Lines show
//! hundredths of a degree and local anomalies show whole degrees.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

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

fn known(node: anytype) bool {
    return if (c.value(node.simple, "magneticAnomalyValue")) |v| v.len != 0 else false;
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
        if (found) return error.Unsupported;
        found = true;
        // One value, or the two ends of a range. A value can be unknown.
        const nodes = child.nodes;
        if (nodes.len == 0 or nodes.len > 2) continue;
        var directed = true;
        var complete = true;
        for (nodes) |node| {
            try c.checkFor("LocalMagneticAnomaly", node.simple, &.{ "magneticAnomalyValue", "referenceDirection" });
            if (!known(node)) complete = false;
            if (try c.code(node.simple, "referenceDirection") == null) directed = false;
        }
        if (!complete) continue;
        const only = if (directed and nodes.len == 1) try c.code(nodes[0].simple, "referenceDirection") else null;
        if (only) |way| if (way != 5 and way != 13) continue;
        try out.add(label_start);
        try out.add("TextInstruction:(");
        for (nodes, 0..) |node, i| {
            if (i != 0) try out.append("/");
            var buf: [32]u8 = undefined;
            try out.append(try decimal.fixed(&buf, c.value(node.simple, "magneticAnomalyValue").?, 0, 0));
            try out.append("°");
            if (directed) try out.append(switch (try c.code(node.simple, "referenceDirection") orelse 0) {
                5 => "E",
                13 => "W",
                else => "",
            });
        }
        try out.append(")");
        try out.add(label_end);
    }
}

pub fn draw(out: *c.Stream, row: anytype, s: c.Settings) c.Error!void {
    const shape = std.meta.stringToEnum(Shape, row.primitive) orelse return error.Unsupported;
    const local = c.eq(row.code, "LocalMagneticAnomaly");
    const notes = try c.Annotations.read(row.code, row.root, s.preferred_language, if (local) &.{"valueOfLocalMagneticAnomaly"} else &.{});
    // A range without both values fails the rule of the catalogue.
    if (local) for (row.root.children) |child| {
        if (!c.eq(child.code, "valueOfLocalMagneticAnomaly") or child.nodes.len != 2) continue;
        if (!known(child.nodes[0]) or !known(child.nodes[1])) return c.unknown(out, row, s);
    };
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
