//! The rank of a worker thread. A host that prepares charts behind its
//! window lowers the rank of the thread that calls the engine, and the
//! workers must follow. On Linux they do: a new thread inherits the nice
//! value. On macOS a new thread starts with the default QoS class, and on
//! Windows with the normal priority, so `spawn` hands the rank on there.

const std = @import("std");
const builtin = @import("builtin");
const darwin = builtin.os.tag.isDarwin();
const windows = builtin.os.tag == .windows;

const c = struct {
    extern "c" fn pthread_self() ?*anyopaque;
    extern "c" fn pthread_get_qos_class_np(thread: ?*anyopaque, class: *c_uint, relative: *c_int) c_int;
    extern "c" fn pthread_set_qos_class_self_np(class: c_uint, relative: c_int) c_int;
    extern "kernel32" fn GetCurrentThread() callconv(.winapi) *anyopaque;
    extern "kernel32" fn GetThreadPriority(thread: *anyopaque) callconv(.winapi) c_int;
    extern "kernel32" fn SetThreadPriority(thread: *anyopaque, priority: c_int) callconv(.winapi) c_int;
    /// `GetThreadPriority` failed.
    const no_priority: c_int = std.math.maxInt(c_int);
};

/// macOS: the QoS class, and the place in it from -15 to 0. Windows: the
/// priority. 0 is "none to hand on".
pub const Rank = struct { class: c_uint = 0, place: c_int = 0 };

/// The rank of the calling thread, for `take`.
pub fn own() Rank {
    var r: Rank = .{};
    if (comptime darwin) {
        if (c.pthread_get_qos_class_np(c.pthread_self(), &r.class, &r.place) != 0) return .{};
    }
    if (comptime windows) {
        const p = c.GetThreadPriority(c.GetCurrentThread());
        if (p != c.no_priority) r.place = p;
    }
    return r;
}

/// Gives the calling thread the rank `r` of `own`.
pub fn take(r: Rank) void {
    if (comptime darwin) if (r.class != 0) {
        _ = c.pthread_set_qos_class_self_np(r.class, r.place);
    };
    if (comptime windows) if (r.place != 0) {
        _ = c.SetThreadPriority(c.GetCurrentThread(), r.place);
    };
}

/// `std.Thread.spawn` for a worker that has the rank of the caller.
pub fn spawn(config: std.Thread.SpawnConfig, comptime f: anytype, args: anytype) std.Thread.SpawnError!std.Thread {
    const Start = struct {
        fn run(r: Rank, a: @TypeOf(args)) void {
            take(r);
            _ = @call(.auto, f, a);
        }
    };
    return std.Thread.spawn(config, Start.run, .{ own(), args });
}

test "a worker has the rank of the thread that starts it" {
    if (comptime !darwin or builtin.single_threaded) return error.SkipZigTest;
    const S = struct {
        var worker: Rank = .{};
        fn leaf() void {
            worker = own();
        }
        fn job() void {
            _ = c.pthread_set_qos_class_self_np(0x15, -15);
            const t = spawn(.{}, leaf, .{}) catch return;
            t.join();
        }
    };
    const t = try std.Thread.spawn(.{}, S.job, .{});
    t.join();
    try std.testing.expectEqual(Rank{ .class = 0x15, .place = -15 }, S.worker);
}
