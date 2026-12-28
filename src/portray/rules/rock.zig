//! Isolated and ordinary underwater rocks. The safety contour determines
//! the alert. The safety depth determines the appearance of a sounding.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const common = @import("common.zig");
const sounding = @import("sounding.zig");

pub const Danger = struct {
    level: u16,
    /// None if the standard gives no estimate. No alert follows.
    depth: ?f64,
    sounding: ?f64,
    surrounding: ?f64,

    /// The depth over a danger that the chart gives no depth for. It
    /// decides the alert only, and no number goes on the chart.
    fn assumed(code: []const u8, attrs: anytype, level: ?u16, water: ?f64) common.Error!?f64 {
        const wreck = common.eq(code, "Wreck");
        switch (level orelse if (wreck) return null else 4) {
            3, 4, 5 => {},
            else => return null,
        }
        const exposition = try common.code(attrs, "expositionOfSounding") orelse 0;
        if (water != null and level == 3 and (exposition == 1 or exposition == 3)) return water;
        if (wreck and (try common.code(attrs, "categoryOfWreck") orelse 0) == 1) return @max(20.1, (water orelse 0) - 66);
        if (level == 3) return if (wreck) 0 else 0.01;
        if (!wreck and (try common.code(attrs, "categoryOfObstruction") orelse 0) == 6) return 0.01;
        return if (level == 5) 0 else -15;
    }

    pub fn read(code: []const u8, attrs: anytype) common.Error!Danger {
        const measured = try common.number(attrs, "valueOfSounding");
        const level = try common.code(attrs, "waterLevelEffect");
        const water = common.number(attrs, "surroundingDepth") catch null;
        const depth = measured orelse try common.number(attrs, "defaultClearanceDepth") orelse try assumed(code, attrs, level, water);
        return .{
            .level = level orelse 0,
            .depth = depth,
            .sounding = measured,
            .surrounding = water,
        };
    }

    pub fn exposed(d: Danger) bool {
        return d.level == 1 or d.level == 2;
    }

    fn shallow(d: Danger, ctx: common.Settings) bool {
        return d.depth != null and d.depth.? <= ctx.contours.safety;
    }

    fn isolatedGroup(d: Danger, ctx: common.Settings) ?[]const u8 {
        if (!d.shallow(ctx)) return null;
        if (d.surrounding == null or d.surrounding.? >= ctx.contours.safety) return "14010";
        if (ctx.shallow_water_dangers and d.surrounding.? >= 0) return "24020";
        return null;
    }

    pub fn beginAlert(d: Danger, out: *common.Stream, ctx: common.Settings) common.Error!?[]const u8 {
        if (d.shallow(ctx)) try out.add("AlertReference:NavHazard");
        const group = d.isolatedGroup(ctx) orelse return null;
        if (d.exposed()) {
            const dry = if (common.eq(group, "14010")) @as([]const u8, "14050") else "24050";
            try out.print("ViewingGroup:{s};DrawingPriority:24", .{dry});
            return dry;
        }
        try out.start(group, 24, ctx.plane());
        if (common.eq(group, "14010")) try out.add("ScaleMinimum:2147483647");
        return group;
    }

    pub fn drawAlert(d: Danger, out: *common.Stream, ctx: common.Settings) common.Error!?[]const u8 {
        const group = try d.beginAlert(out, ctx) orelse return null;
        if (!d.exposed()) try out.add("PointInstruction:ISODGR01");
        return group;
    }
};

pub fn draw(out: *common.Stream, root: anytype, ctx: common.Settings) common.Error!void {
    const attrs = root.simple;
    try common.checkFor("UnderwaterAwashRock", attrs, &.{ "waterLevelEffect", "valueOfSounding", "defaultClearanceDepth", "surroundingDepth", "expositionOfSounding", "qualityOfHorizontalMeasurement", "qualityOfVerticalMeasurement", "techniqueOfVerticalMeasurement", "status" });
    const notes = try common.Annotations.read("UnderwaterAwashRock", root, ctx.preferred_language, &.{});
    if (!std.math.isFinite(ctx.safety_depth) or !std.math.isFinite(ctx.contours.safety)) return error.Unsupported;
    const rock = try Danger.read("UnderwaterAwashRock", attrs);
    const quality = try sounding.Quality.fromAttributes(attrs);
    try out.scale(attrs, ctx);
    try out.start("34050", 12, ctx.plane());
    const isolated = try rock.drawAlert(out, ctx);
    const group = isolated orelse "34050";
    if (isolated == null or rock.exposed()) {
        if (rock.sounding) |depth| {
            const shallow = depth <= ctx.safety_depth;
            if (shallow and (rock.level == 4 or rock.level == 5)) {
                try out.add("PointInstruction:UWTROC04");
            } else {
                try out.add(if (shallow) "PointInstruction:DANGER01" else "PointInstruction:DANGER02");
                try sounding.draw(out, depth, ctx.safety_depth, quality);
            }
        } else {
            try out.add(if (rock.level == 3) "PointInstruction:UWTROC03" else "PointInstruction:UWTROC04");
        }
    }
    if (quality.approximate) try out.print("ViewingGroup:{s},90011;PointInstruction:LOWACC01", .{group});
    if (notes.name) |name| try out.pointName(name, group);
    try out.information(group, ctx, notes);
}

test "a rock that covers and uncovers can be isolated, a dry rock retains its own symbol" {
    const t = std.testing;
    var ctx = common.Settings{ .contours = .{ .shallow = 2, .safety = 10, .deep = 30, .four_shades = true }, .shared_edges = false };
    var out = common.Stream{};
    var d = Danger{ .level = 2, .depth = 5, .sounding = 5, .surrounding = 10 };
    try t.expectEqualStrings("14050", (try d.drawAlert(&out, ctx)).?);
    try t.expectEqualStrings("AlertReference:NavHazard;ViewingGroup:14050;DrawingPriority:24", out.slice());
    out.len = 0;
    d.surrounding = 4;
    try t.expectEqualStrings("24050", (try d.drawAlert(&out, ctx)).?);
    try t.expectEqualStrings("AlertReference:NavHazard;ViewingGroup:24050;DrawingPriority:24", out.slice());
    out.len = 0;
    d.level = 4;
    try t.expectEqualStrings("24020", (try d.drawAlert(&out, ctx)).?);
    try t.expect(std.mem.endsWith(u8, out.slice(), "PointInstruction:ISODGR01"));
    out.len = 0;
    ctx.shallow_water_dangers = false;
    try t.expect(try d.drawAlert(&out, ctx) == null);
    try t.expectEqualStrings("AlertReference:NavHazard", out.slice());
}
