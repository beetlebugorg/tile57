//! Restricted areas. Entry, anchoring and fishing are drawn in that
//! order of precedence. Other restrictions can change the point symbol
//! without changing the boundary.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT
//! Follows the drawing rules of the IHO S-101 Portrayal Catalogue, (c) IHO.
//! See THIRD_PARTY_LICENSES.md.

const std = @import("std");
const c = @import("common.zig");
const Str = []const u8;

const Codes = struct {
    bits: u64 = 0,
    any: bool = false,

    fn read(text: ?Str) c.Error!Codes {
        var set: Codes = .{};
        var it = std.mem.splitScalar(u8, text orelse return set, ',');
        while (it.next()) |part| {
            if (part.len == 0) return error.Unsupported;
            for (part) |ch| if (!std.ascii.isDigit(ch)) return error.Unsupported;
            set.any = true;
            const code = std.fmt.parseInt(u16, part, 10) catch return error.Unsupported;
            // A code that the rules do not know changes nothing.
            if (code < 64) set.bits |= @as(u64, 1) << @intCast(code);
        }
        return set;
    }

    fn has(self: Codes, comptime codes: []const u6) bool {
        const mask = comptime blk: {
            var v: u64 = 0;
            for (codes) |code| v |= @as(u64, 1) << code;
            break :blk v;
        };
        return (self.bits & mask) != 0;
    }
};

const Symbol = struct {
    point: Str,
    line: Str = "CTYARE51",
    priority: bool = false,
};

fn primary(comptime base: Str, combined: bool, info: bool) Symbol {
    return .{
        .point = if (combined) base ++ "61" else if (info) base ++ "71" else base ++ "51",
        .line = base ++ "51",
        .priority = true,
    };
}

fn symbol(r: Codes, cat: Codes) Symbol {
    if (cat.has(&.{ 27, 28 })) return .{ .point = if (cat.has(&.{27})) "ESSARE01" else "PSSARE01", .line = "ESSARE01" };
    const entry = r.has(&.{ 7, 8, 14 });
    const anchor = r.has(&.{ 1, 2 });
    const fish = r.has(&.{ 3, 4, 5, 6, 24 });
    const other = r.has(&.{ 13, 16, 17, 23, 24, 25, 26, 27 });
    const details = r.has(&.{ 9, 10, 11, 12, 15, 18, 19, 20, 21, 22 });
    const caution = cat.has(&.{ 1, 8, 9, 12, 14, 18, 19, 21, 24, 25, 26, 29 });
    const inform = cat.has(&.{ 4, 5, 6, 7, 10, 20, 22, 23 });
    if (entry) return primary("ENTRES", anchor or fish or other or caution or r.has(&.{42}), details or inform or cat.has(&.{31}));
    if (anchor) return primary("ACHRES", fish or other or caution, details or inform);
    if (fish) return primary("FSHRES", other or caution, details or inform);
    if (other) return primary("CTYARE", false, details or inform);
    // With a restriction, the category does not choose the symbol.
    if (r.any) return .{ .point = if (details) "INFARE51" else "RSRDEF51" };
    if (caution) return .{ .point = if (inform) "CTYARE71" else "CTYARE51" };
    return .{ .point = if (inform) "INFARE51" else "RSRDEF51" };
}

pub fn draw(out: *c.Stream, _: usize, row: anytype, ctx: c.Settings) c.Error!void {
    if (!c.eq(row.primitive, "Surface")) return error.Unsupported;
    const a = row.root.simple;
    try c.checkFor("RestrictedArea", a, &.{ "categoryOfRestrictedArea", "restriction" });
    const notes = try c.Annotations.read(row.code, row.root, ctx.preferred_language, &.{});
    const r = try Codes.read(c.value(a, "restriction"));
    const cat = try Codes.read(c.value(a, "categoryOfRestrictedArea"));
    const alert: Str = if (r.has(&.{14})) "53015" else if (cat.has(&.{28})) "53016" else "53014";
    const mark = symbol(r, cat);
    try out.scale(a, ctx);
    try out.print("AlertReference:ProhAre,{s},{s}", .{ alert, alert });
    try out.start("26010", 15, "UnderRadar");
    if (mark.priority) try out.add("DrawingPriority:18");
    try out.print("PointInstruction:{s}", .{mark.point});
    if (ctx.plain_boundaries and !cat.has(&.{ 27, 28 })) {
        try out.add("Dash:0,3.6;LineStyle:_simple_,5.4,0.64,CHMGD;LineInstruction:_simple_");
    } else try out.print("LineInstruction:{s}", .{mark.line});
    if (notes.name) |name| try out.pointName(name, "26010");
    try out.information("26010", ctx, notes);
}

test "combined restrictions keep the boundary and change the central symbol" {
    const t = std.testing;
    const mark = symbol(try Codes.read("3,8,4"), .{});
    try t.expectEqualStrings("ENTRES61", mark.point);
    try t.expectEqualStrings("ENTRES51", mark.line);
    try t.expect(mark.priority);
    try t.expectEqualStrings("PSSARE01", symbol(.{}, try Codes.read("28")).point);
    // A zero before a number changes nothing, as in the other rules.
    try t.expectEqual(try Codes.read("4,28"), try Codes.read("04,028"));
    try t.expectError(error.Unsupported, Codes.read("4x"));
    try t.expectError(error.Unsupported, Codes.read("1,,2"));
    try t.expectEqualStrings("RSRDEF51", symbol(try Codes.read("42"), try Codes.read("18")).point);
    try t.expectEqualStrings("ENTRES61", symbol(try Codes.read("7,42"), .{}).point);
    try t.expectEqual(@as(u64, 0), (try Codes.read("64")).bits); // Not a code that the rules know.
}

/// A restriction inside a different feature supplies just its point symbol.
pub fn sign(out: *c.Stream, attrs: anytype) c.Error!void {
    const values = c.value(attrs, "restriction") orelse return;
    var codes = try Codes.read(values);
    codes.bits &= ~(@as(u64, 1) << 42); // Counts only for a restricted area.
    const mark = symbol(codes, .{});
    try out.print("PointInstruction:{s}", .{mark.point});
}
