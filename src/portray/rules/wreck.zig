//! Wrecks and foul ground. Keep a reported sounding separate from
//! the fallback clearance used when deciding whether to raise an alert.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const c = @import("common.zig");
const sounding = @import("sounding.zig");
const Danger = @import("rock.zig").Danger;
const Str = []const u8;
const simple = "LineInstruction:_simple_";

fn point(out: *c.Stream, d: Danger, category: u16, safety: f64) c.Error!void {
    if (d.sounding) |v| return out.add(if (v <= safety) "PointInstruction:DANGER01" else "PointInstruction:DANGER02");
    if (category == 4 or category == 5 or (category != 0 and (d.exposed() or d.level == 4))) return out.add("PointInstruction:WRECKS01");
    try out.add(if (category == 1 and d.level == 3) "PointInstruction:WRECKS04" else "PointInstruction:WRECKS05");
}

fn area(out: *c.Stream, id: usize, d: Danger, low: bool, isolated: bool, safety: f64) c.Error!void {
    try out.print("SpatialReference:{d}#exterior", .{id});
    if (low) {
        try out.add("LineInstruction:LOWACC41");
    } else if (isolated or d.sounding != null) {
        try out.add(if (isolated or d.sounding.? <= safety) "Dash:0,0.6;LineStyle:_simple_,1.8,0.64,CHBLK;" ++ simple else "Dash:0,3.6;LineStyle:_simple_,5.4,0.64,CHBLK;" ++ simple);
    } else {
        try out.add(switch (d.level) {
            1, 2 => "LineStyle:_simple_,,0.64,CSTLN;" ++ simple,
            4 => "Dash:0,3.6;LineStyle:_simple_,5.4,0.64,CSTLN;" ++ simple,
            else => "Dash:0,0.6;LineStyle:_simple_,1.8,0.64,CSTLN;" ++ simple,
        });
    }
    try out.add("ClearGeometry");
    if (d.sounding == null) try out.add(switch (d.level) {
        1, 2 => "ColorFill:CHBRN",
        4 => "ColorFill:DEPIT",
        else => "ColorFill:DEPVS",
    });
}

pub fn draw(out: *c.Stream, id: usize, row: anytype, ctx: c.Settings) c.Error!void {
    const surface = c.eq(row.primitive, "Surface");
    if (!surface and !c.eq(row.primitive, "Point")) return error.Unsupported;
    const a = row.root.simple;
    try c.checkFor("Wreck", a, &.{ "categoryOfWreck", "waterLevelEffect", "valueOfSounding", "defaultClearanceDepth", "surroundingDepth", "expositionOfSounding", "qualityOfHorizontalMeasurement", "qualityOfVerticalMeasurement", "techniqueOfVerticalMeasurement" });
    const notes = try c.Annotations.read(row.root.children, ctx.preferred_language, &.{});
    const cat = try c.code(a, "categoryOfWreck") orelse 0;
    if (cat > 5) return error.Unsupported;
    const measured = c.value(a, "valueOfSounding") != null;
    const plane: Str = if (surface) "UnderRadar" else ctx.plane();
    var group: Str = "34050";
    if (cat == 3) {
        if (measured) group = "34051";
        try out.scale(a, ctx);
        try out.start(group, 12, plane);
        if (!surface) try out.add("PointInstruction:FOULGND1") else try out.add(if (ctx.plain_boundaries) "Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHBLK;" ++ simple else "LineInstruction:NAVARE51");
    } else {
        const d = try Danger.read("Wreck", a);
        if (d.level > 7) return error.Unsupported;
        const q = try sounding.Quality.fromAttributes(a);
        try out.scale(a, ctx);
        try out.start(group, 12, plane);
        const alert = try d.beginAlert(out, ctx);
        if (alert) |g| group = g;
        const isolated = alert != null and !d.exposed();
        if (surface) try area(out, id, d, q.approximate, isolated, ctx.safety_depth) else if (!isolated) try point(out, d, cat, ctx.safety_depth);
        if (isolated) try out.add("PointInstruction:ISODGR01") else if (d.sounding) |v| try sounding.draw(out, v, ctx.safety_depth, q);
        if (q.approximate) try out.print("ViewingGroup:{s},90011;PointInstruction:LOWACC01", .{group});
    }
    if (notes.name) |name| try out.pointName(name, group);
    try out.information(group, ctx, notes);
}
