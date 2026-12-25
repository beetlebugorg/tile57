//! A table of the process that the first caller fills.

const std = @import("std");
const builtin = @import("builtin");

/// Lets one thread fill a table, while the others wait until it is full:
///
///     if (!once.begin()) return;
///     defer once.end(table.count() > 0);
///     ... fill the table ...
///
/// After that, `begin` costs one load, and the table is only read.
pub const Once = struct {
    state: std.atomic.Value(u8) = .init(empty),

    const empty = 0;
    const filling = 1;
    const full = 2;

    /// True for the thread that must fill the table. It must then call `end`.
    pub fn begin(self: *Once) bool {
        while (true) {
            if (self.state.load(.acquire) == full) return false;
            if (self.state.cmpxchgStrong(empty, filling, .acquire, .acquire) == null) return true;
            if (builtin.single_threaded) unreachable; // the table asks for itself
            std.Thread.yield() catch std.atomic.spinLoopHint();
        }
    }

    /// `ok` is false when there was no memory: then the next caller tries again.
    pub fn end(self: *Once, ok: bool) void {
        self.state.store(if (ok) full else empty, .release);
    }
};

test "one thread fills a table, and each other one sees it full" {
    const Table = struct {
        once: Once = .{},
        fills: usize = 0,
        values: [512]u32 = @splat(0),
        go: std.atomic.Value(bool) = .init(false),
        bad: std.atomic.Value(usize) = .init(0),

        fn ask(t: *@This()) void {
            while (!t.go.load(.acquire)) std.atomic.spinLoopHint();
            if (t.once.begin()) {
                t.fills += 1;
                for (&t.values) |*v| {
                    v.* += 1;
                    std.Thread.yield() catch {};
                }
                // The first one has no memory.
                t.once.end(t.fills > 1);
                if (t.fills == 1) return;
            }
            for (t.values) |v| if (v != 2) {
                _ = t.bad.fetchAdd(1, .monotonic);
                return;
            };
        }
    };
    for (0..20) |_| {
        var table = Table{};
        var threads: [8]std.Thread = undefined;
        for (&threads) |*t| t.* = try .spawn(.{}, Table.ask, .{&table});
        table.go.store(true, .release);
        for (threads) |t| t.join();
        try std.testing.expectEqual(2, table.fills);
        try std.testing.expectEqual(0, table.bad.load(.monotonic));
    }
}
