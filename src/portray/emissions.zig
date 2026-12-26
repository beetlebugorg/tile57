//! Check coverage at the rule boundary, before joining streams by feature.
//! A rule may explicitly produce no instructions. A missing callback is
//! different. A split bridge has two IDs and must account for both.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Emissions = struct {
    expected: []bool,
    left: usize,

    pub fn init(a: Allocator, count: usize, pending: ?[]const usize) !Emissions {
        const slots = try a.alloc(bool, count);
        errdefer a.free(slots);
        @memset(slots, pending == null);
        if (pending) |ids| for (ids) |id| {
            if (id >= count or slots[id]) return error.PortrayalFailed;
            slots[id] = true;
        };
        return .{ .expected = slots, .left = if (pending) |ids| ids.len else count };
    }

    pub fn record(self: *Emissions, id: usize) !void {
        if (id >= self.expected.len or !self.expected[id]) return error.PortrayalFailed;
        self.expected[id] = false;
        self.left -= 1;
    }

    pub fn finish(self: Emissions, status: c_int) !void {
        if (status == -100) return error.OutOfMemory;
        if (status != 0 or self.left != 0) return error.PortrayalFailed;
    }
};

test "all IDs must report an outcome even on a successful dispatch" {
    const t = std.testing;
    var e = try Emissions.init(t.allocator, 2, null);
    defer t.allocator.free(e.expected);
    try e.record(1);
    try t.expectError(error.PortrayalFailed, e.finish(0));
    try t.expectError(error.PortrayalFailed, e.record(1));
    try t.expectError(error.PortrayalFailed, e.record(2));
    try e.record(0);
    try e.finish(0);
    try t.expectError(error.PortrayalFailed, e.finish(-4));
    try t.expectError(error.OutOfMemory, e.finish(-100));
}

test "a mixed pass expects only its remaining original IDs" {
    const t = std.testing;
    var e = try Emissions.init(t.allocator, 6, &.{ 3, 5 });
    defer t.allocator.free(e.expected);
    try t.expectError(error.PortrayalFailed, e.record(4));
    try e.record(5);
    try e.record(3);
    try e.finish(0);
    try t.expectError(error.PortrayalFailed, Emissions.init(t.allocator, 6, &.{ 4, 4 }));
    try t.expectError(error.PortrayalFailed, Emissions.init(t.allocator, 6, &.{6}));
}
