//! Depth used for portrayal when a danger has no measured depth. A pick
//! reports the source attributes. Never add this estimate to them.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");

/// What a chart says about a danger with no depth. The numbers of the values are the
/// same in S-57 and in S-101.
pub const DangerFacts = struct {
    /// 0 when the chart does not say it, as `exposition`
    water_level: i64,
    exposition: i64,
    category: ?i64,
};

pub fn carefulDepth(code: []const u8, facts: DangerFacts, least_depth: ?f64) f64 {
    const watlev = facts.water_level;
    if (least_depth) |d| {
        if (watlev == 3 and (facts.exposition == 1 or facts.exposition == 3)) return d;
    }

    if (std.mem.eql(u8, code, "Wreck")) {
        const category = facts.category orelse return if (watlev == 3 or watlev == 5) 0 else -15;
        if (category != 1) return -15;
        // The wreck is not dangerous. In deep water it can rise 66 m from the seabed.
        const over_wreck = (least_depth orelse 0) - 66;
        return @max(20.1, @round(over_wreck * 100) / 100);
    }

    const foul_area = std.mem.eql(u8, code, "Obstruction") and facts.category == 6;
    if (foul_area or watlev == 3) return 0.1;
    return if (watlev == 5) 0 else -15;
}

test "a missing depth is not a reported zero" {
    const t = std.testing;
    const facts = DangerFacts{ .category = 1, .water_level = 3, .exposition = 0 };
    try t.expectEqual(@as(f64, 34), carefulDepth("Wreck", facts, 100));
    try t.expectEqual(@as(f64, 20.1), carefulDepth("Wreck", facts, null));
    try t.expectEqual(@as(f64, 0.1), carefulDepth("Obstruction", facts, 100));
    try t.expectEqual(@as(f64, 100), carefulDepth("Obstruction", .{ .category = null, .water_level = 3, .exposition = 1 }, 100));
}
