//! The check of a strict rule pass: each feature of the pass gives its outcome
//! one time. A rule may give no instructions. A feature that the rules never
//! gave back is a fault, and the picture would lack it with no sign.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Emissions = struct {
    expected: []bool,
    left: usize,
    bad: bool = false,

    pub fn init(a: Allocator, count: usize) !Emissions {
        const slots = try a.alloc(bool, count);
        @memset(slots, true);
        return .{ .expected = slots, .left = count };
    }

    /// The outcome of feature `id` of the pass. The driver of the rules writes
    /// `ERROR:` for a feature that it cannot portray.
    pub fn record(self: *Emissions, id: usize, stream: []const u8) void {
        if (id >= self.expected.len or !self.expected[id] or hasError(stream)) {
            self.bad = true;
            return;
        }
        self.expected[id] = false;
        self.left -= 1;
    }

    pub fn finish(self: Emissions, status: c_int) error{PortrayalFailed}!void {
        if (status != 0 or self.bad or self.left != 0) return error.PortrayalFailed;
    }
};

pub fn hasError(stream: []const u8) bool {
    return std.mem.startsWith(u8, stream, "ERROR:") or std.mem.indexOf(u8, stream, ";ERROR:") != null;
}

test "each feature must give one outcome, also when the pass ends well" {
    const t = std.testing;
    var e = try Emissions.init(t.allocator, 2);
    defer t.allocator.free(e.expected);
    e.record(1, "");
    try t.expectError(error.PortrayalFailed, e.finish(0));
    e.record(0, "TextInstruction:ERROR&c");
    try e.finish(0);
    try t.expectError(error.PortrayalFailed, e.finish(-4));
}

test "a second outcome, an unknown feature, and an error fail the pass" {
    const t = std.testing;
    for ([_]struct { usize, []const u8 }{ .{ 0, "" }, .{ 2, "" }, .{ 1, "ERROR:no rule" }, .{ 1, "NullInstruction;ERROR:span" } }) |bad| {
        var e = try Emissions.init(t.allocator, 2);
        defer t.allocator.free(e.expected);
        e.record(0, "");
        e.record(bad[0], bad[1]);
        e.record(1, "");
        try t.expectError(error.PortrayalFailed, e.finish(0));
    }
}
