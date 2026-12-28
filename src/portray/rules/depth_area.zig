//! Native portrayal of a depth area without edge instructions.
//! The range and contours are in metres. An absent bound differs from zero.
const std = @import("std");

pub const Contours = struct {
    shallow: f64,
    safety: f64,
    deep: f64,
    four_shades: bool,

    pub fn fromContext(ctx: anytype) Contours {
        return .{ .shallow = ctx.shallow_contour, .safety = ctx.safety_contour, .deep = ctx.deep_contour, .four_shades = ctx.four_shades };
    }

    pub fn valid(c: Contours) bool {
        return 0 <= c.shallow and c.shallow <= c.safety and c.safety <= c.deep and std.math.isFinite(c.deep);
    }
};

pub const Range = struct {
    minimum: ?f64 = null,
    maximum: ?f64 = null,

    // A flat area at a contour belongs to the shallower band. An area
    // starting at the contour and extending below it belongs to the deeper one.
    fn below(r: Range, contour: f64) bool {
        const low = r.minimum orelse return false;
        return low >= contour and (r.maximum == null or r.maximum.? > contour);
    }

    pub fn fromAttributes(attributes: anytype) ?Range {
        var r = Range{};
        for (attributes) |attr| {
            if (std.mem.eql(u8, attr.name, "reportedDate") or std.mem.eql(u8, attr.name, "qualityOfHorizontalMeasurement")) continue;
            const dest = if (std.mem.eql(u8, attr.name, "depthRangeMinimumValue"))
                &r.minimum
            else if (std.mem.eql(u8, attr.name, "depthRangeMaximumValue"))
                &r.maximum
            else
                return null;
            if (dest.* != null) return null;
            dest.* = parseDepth(attr.value) orelse return null;
        }
        return r;
    }
};

// Only decimal chart values are eligible. Keep unknown markers and invalid
// numbers on the reference path instead of assigning a depth to them.
pub fn parseDepth(text: []const u8) ?f64 {
    for (text) |ch| switch (ch) {
        '0'...'9', '-', '.', '+' => {},
        else => return null,
    };
    const value = std.fmt.parseFloat(f64, text) catch return null;
    return if (std.math.isFinite(value)) value else null;
}

const area = "ViewingGroup:13030;DrawingPriority:3;DisplayPlane:UnderRadar;";
const shallow_pattern = ";ViewingGroup:90000;DrawingPriority:9;DisplayPlane:UnderRadar;AreaFillReference:DIAMOND1;" ++ area ++ "AlertReference";

fn shallowFill(comptime color: []const u8) []const u8 {
    return area ++ "AlertReference:SafetyContour;ColorFill:" ++ color ++ shallow_pattern;
}

/// Produce the complete Part-9 instruction stream. All six combinations
/// consist of literal instructions, so the result can outlive the cell.
pub fn portray(r: Range, contours: Contours) []const u8 {
    if (r.minimum == null and r.maximum == null)
        return area ++ "ColorFill:NODTA;AreaFillReference:PRTSUR01;LineStyle:_simple_,,0.64,CHGRD;LineInstruction:_simple_";
    return fill(r, contours);
}

/// A dredged area always uses the depth bands, including the shallow
/// pattern when the chart omits both limits.
pub fn fill(r: Range, contours: Contours) []const u8 {
    if (r.below(contours.safety)) {
        if (!contours.four_shades or r.below(contours.deep)) return area ++ "ColorFill:DEPDW";
        return area ++ "ColorFill:DEPMD";
    }
    if (contours.four_shades and r.below(contours.shallow)) return shallowFill("DEPMS");
    if (r.below(0)) return shallowFill("DEPVS");
    return shallowFill("DEPIT");
}

test "flat areas, straddling areas and a missing bound" {
    const c = Contours{ .shallow = 2, .safety = 10, .deep = 30, .four_shades = true };
    const Case = struct { lo: ?f64, hi: ?f64, color: []const u8, alert: bool };
    const cases = [_]Case{
        .{ .lo = null, .hi = null, .color = "NODTA", .alert = false },
        .{ .lo = null, .hi = 1, .color = "DEPIT", .alert = true },
        .{ .lo = 0, .hi = 0, .color = "DEPIT", .alert = true },
        .{ .lo = 0, .hi = 1, .color = "DEPVS", .alert = true },
        .{ .lo = 2, .hi = 2, .color = "DEPVS", .alert = true },
        .{ .lo = 2, .hi = 14, .color = "DEPMS", .alert = true },
        .{ .lo = 10, .hi = 10, .color = "DEPMS", .alert = true },
        .{ .lo = 10, .hi = null, .color = "DEPMD", .alert = false },
        .{ .lo = 30, .hi = 30, .color = "DEPMD", .alert = false },
        .{ .lo = 30, .hi = 31, .color = "DEPDW", .alert = false },
    };
    for (cases) |ex| {
        const s = portray(.{ .minimum = ex.lo, .maximum = ex.hi }, c);
        try std.testing.expect(std.mem.indexOf(u8, s, ex.color) != null);
        try std.testing.expectEqual(ex.alert, std.mem.indexOf(u8, s, "AlertReference:SafetyContour") != null);
        try std.testing.expectEqual(ex.alert, std.mem.indexOf(u8, s, "AreaFillReference:DIAMOND1") != null);
    }
}

test "do not reinterpret a malformed or unknown attribute" {
    const Pair = struct { name: []const u8, value: []const u8 };
    for ([_][]const u8{ "", "unknown", "?", "nan", "inf", "1_2", "2.3.4", "10m" }) |bad| {
        try std.testing.expect(Range.fromAttributes(&[_]Pair{.{ .name = "depthRangeMinimumValue", .value = bad }}) == null);
    }
    try std.testing.expect(Range.fromAttributes(&[_]Pair{.{ .name = "other", .value = "1" }}) == null);
}
