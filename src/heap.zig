//! The allocator of the charts: the C heap, with a count of what it could not give.
//!
//! Many steps of a bake go on without a part that fails: a feature, a cache, a sign.
//! That is right for a fault in the data, which is in the report of the chart. It is
//! wrong for a lack of memory: the archive would look whole and lack a danger. So a
//! bake asks at its end if an allocation failed since its start, and is an error then.

const std = @import("std");
const builtin = @import("builtin");

const c = std.heap.c_allocator;

var failed = std.atomic.Value(usize).init(0);

/// For the tests: the allocations so far, the blocks in use, and the one that fails.
pub const Test = struct {
    pub var count = std.atomic.Value(usize).init(0);
    pub var live = std.atomic.Value(i64).init(0);
    pub var fails = std.atomic.Value(usize).init(std.math.maxInt(usize));
};

/// The C heap. A resize that finds no room in place is no failure: the caller moves
/// the block, and the new block comes from `alloc`.
pub const allocator: std.mem.Allocator = .{ .ptr = undefined, .vtable = &.{
    .alloc = alloc,
    .resize = c.vtable.resize,
    .remap = c.vtable.remap,
    .free = if (builtin.is_test) testFree else c.vtable.free,
} };

fn alloc(_: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
    if (builtin.is_test and Test.count.fetchAdd(1, .monotonic) == Test.fails.load(.monotonic)) {
        fail();
        return null;
    }
    const block = c.vtable.alloc(c.ptr, len, alignment, ret) orelse {
        fail();
        return null;
    };
    if (builtin.is_test) _ = Test.live.fetchAdd(1, .monotonic);
    return block;
}

fn testFree(_: *anyopaque, block: []u8, alignment: std.mem.Alignment, ret: usize) void {
    _ = Test.live.fetchSub(1, .monotonic);
    c.vtable.free(c.ptr, block, alignment, ret);
}

/// Counts the failures of the allocator of a caller, so that a `Watch` sees them too.
pub const Counted = struct {
    in: std.mem.Allocator,

    pub fn allocator(self: *Counted) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = take, .resize = resize, .remap = remap, .free = free } };
    }

    fn of(ctx: *anyopaque) std.mem.Allocator {
        const self: *Counted = @ptrCast(@alignCast(ctx));
        return self.in;
    }

    fn take(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        return of(ctx).rawAlloc(len, alignment, ret) orelse {
            fail();
            return null;
        };
    }

    fn resize(ctx: *anyopaque, block: []u8, alignment: std.mem.Alignment, len: usize, ret: usize) bool {
        return of(ctx).rawResize(block, alignment, len, ret);
    }

    fn remap(ctx: *anyopaque, block: []u8, alignment: std.mem.Alignment, len: usize, ret: usize) ?[*]u8 {
        return of(ctx).rawRemap(block, alignment, len, ret);
    }

    fn free(ctx: *anyopaque, block: []u8, alignment: std.mem.Alignment, ret: usize) void {
        of(ctx).rawFree(block, alignment, ret);
    }
};

/// Counts a lack of memory that came from another allocator, such as that of the rules.
pub fn fail() void {
    _ = failed.fetchAdd(1, .monotonic);
}

/// A piece of work that must be whole. The count is of the process, so a lack of memory
/// in another thread ends this work too: at that moment, no result is safe.
pub const Watch = struct {
    at: usize,

    pub fn start() Watch {
        return .{ .at = failed.load(.monotonic) };
    }

    /// An error if an allocation failed since the start.
    pub fn check(self: Watch) error{OutOfMemory}!void {
        if (failed.load(.monotonic) != self.at) return error.OutOfMemory;
    }
};

test "a failed allocation is an error at the end of the work, also when a step went on" {
    const before = Watch.start();
    try before.check();
    allocator.free(try allocator.alloc(u8, 100));
    try before.check();
    Test.fails.store(Test.count.load(.monotonic), .monotonic);
    defer Test.fails.store(std.math.maxInt(usize), .monotonic);
    const none: []u8 = allocator.alloc(u8, 100) catch &.{};
    try std.testing.expectEqual(0, none.len);
    try std.testing.expectError(error.OutOfMemory, before.check());
    // Work that starts later is not touched.
    try Watch.start().check();
}
