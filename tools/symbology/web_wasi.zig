//! The WASI calls of the libc and of the Zig library, answered inside the
//! module of the web build. The engine needs a libc, so the module is a
//! wasm32-wasi one, and the page module of ztk gives no WASI import.
//!
//! An undefined WASI function has a name in the objects before it becomes
//! an import: `__imported_wasi_snapshot_preview1_NAME` from wasi-libc, and
//! `NAME|wasi_snapshot_preview1` from std.os.wasi. A function with that
//! name takes its place at the link, and no import is left. The file is an
//! object of its own: its functions have the names of undefined functions
//! of the module.
//!
//! The answers are those of a program with no file, no argument, and no
//! environment. stdout and stderr go to the page. The random bytes come
//! from the clock of the page: they are not for a secret.

const std = @import("std");

/// The panic of the library writes with a WASI call.
pub const panic = std.debug.no_panic;

const w = std.os.wasi;

const success: i32 = @backingInt(w.errno_t.SUCCESS);
const badf: i32 = @backingInt(w.errno_t.BADF);
const noent: i32 = @backingInt(w.errno_t.NOENT);
const nosys: i32 = @backingInt(w.errno_t.NOSYS);

extern "env" fn ztk_now_ms() f64;
extern "env" fn ztk_print(ptr: [*]const u8, len: usize) void;

comptime {
    answer("args_get", ok2);
    answer("args_sizes_get", twoZeros);
    answer("environ_get", ok2);
    answer("environ_sizes_get", twoZeros);
    answer("clock_res_get", clockRes);
    answer("clock_time_get", clockTime);
    answer("random_get", random);
    answer("proc_exit", exit);
    answer("sched_yield", ok0);
    answer("poll_oneoff", nosys4);
    answer("fd_write", write);
    answer("fd_fdstat_get", fdstat);
    answer("fd_prestat_get", badf2);
    answer("fd_prestat_dir_name", badf3);
    answer("fd_close", badf1);
    answer("fd_sync", badf1);
    answer("fd_datasync", badf1);
    answer("fd_read", badf4);
    answer("fd_pread", badfAt);
    answer("fd_pwrite", badfAt);
    answer("fd_seek", badfSeek);
    answer("fd_tell", badf2);
    answer("fd_renumber", badf2);
    answer("fd_readdir", badfReaddir);
    answer("fd_advise", badfAdvise);
    answer("fd_allocate", badfAllocate);
    answer("fd_filestat_get", badf2);
    answer("fd_filestat_set_size", badfSize);
    answer("fd_filestat_set_times", badfTimes);
    answer("fd_fdstat_set_flags", badf2);
    answer("fd_fdstat_set_rights", badfAllocate);
    answer("path_open", pathOpen);
    answer("path_filestat_get", noent5);
    answer("path_filestat_set_times", pathTimes);
    answer("path_create_directory", noent3);
    answer("path_remove_directory", noent3);
    answer("path_unlink_file", noent3);
    answer("path_rename", noent6);
    answer("path_link", noent7);
    answer("path_symlink", noent5);
    answer("path_readlink", noent6);
    answer("sock_accept", badf3);
    answer("sock_recv", badf6);
    answer("sock_send", badf5);
    answer("sock_shutdown", badf2);
}

fn answer(comptime name: []const u8, comptime f: anytype) void {
    @export(&f, .{ .name = "__imported_wasi_snapshot_preview1_" ++ name, .visibility = .hidden });
    @export(&f, .{ .name = name ++ "|wasi_snapshot_preview1", .visibility = .hidden });
}

fn ok0() callconv(.c) i32 {
    return success;
}

fn ok2(_: i32, _: i32) callconv(.c) i32 {
    return success;
}

/// No argument and no variable of an environment.
fn twoZeros(count: *u32, size: *u32) callconv(.c) i32 {
    count.* = 0;
    size.* = 0;
    return success;
}

fn clockRes(_: i32, out: *u64) callconv(.c) i32 {
    out.* = std.time.ns_per_us;
    return success;
}

/// Each clock is the monotonic clock of the page.
fn clockTime(_: i32, _: i64, out: *u64) callconv(.c) i32 {
    out.* = @intFromFloat(@max(0, ztk_now_ms()) * std.time.ns_per_ms);
    return success;
}

var prng: ?std.Random.DefaultPrng = null;

fn random(buf: [*]u8, len: usize) callconv(.c) i32 {
    if (prng == null) prng = .init(@bitCast(ztk_now_ms()));
    prng.?.random().bytes(buf[0..len]);
    return success;
}

fn exit(_: i32) callconv(.c) noreturn {
    @trap();
}

fn write(fd: i32, iovs: [*]const w.ciovec_t, n: usize, written: *usize) callconv(.c) i32 {
    if (fd != 1 and fd != 2) return badf;
    var total: usize = 0;
    for (iovs[0..n]) |v| {
        if (v.len > 0) ztk_print(v.base, v.len);
        total += v.len;
    }
    written.* = total;
    return success;
}

/// 1 and 2 are character devices. No other descriptor is open.
fn fdstat(fd: i32, out: *w.fdstat_t) callconv(.c) i32 {
    if (fd != 1 and fd != 2) return badf;
    out.* = std.mem.zeroes(w.fdstat_t);
    out.fs_filetype = .CHARACTER_DEVICE;
    out.fs_rights_base.FD_WRITE = true;
    return success;
}

fn badf1(_: i32) callconv(.c) i32 {
    return badf;
}
fn badf2(_: i32, _: i32) callconv(.c) i32 {
    return badf;
}
fn badf3(_: i32, _: i32, _: i32) callconv(.c) i32 {
    return badf;
}
fn badf4(_: i32, _: i32, _: i32, _: i32) callconv(.c) i32 {
    return badf;
}
fn badf5(_: i32, _: i32, _: i32, _: i32, _: i32) callconv(.c) i32 {
    return badf;
}
fn badf6(_: i32, _: i32, _: i32, _: i32, _: i32, _: i32) callconv(.c) i32 {
    return badf;
}
fn badfAt(_: i32, _: i32, _: i32, _: i64, _: i32) callconv(.c) i32 {
    return badf;
}
fn badfSeek(_: i32, _: i64, _: i32, _: i32) callconv(.c) i32 {
    return badf;
}
fn badfReaddir(_: i32, _: i32, _: i32, _: i64, _: i32) callconv(.c) i32 {
    return badf;
}
fn badfAdvise(_: i32, _: i64, _: i64, _: i32) callconv(.c) i32 {
    return badf;
}
fn badfAllocate(_: i32, _: i64, _: i64) callconv(.c) i32 {
    return badf;
}
fn badfSize(_: i32, _: i64) callconv(.c) i32 {
    return badf;
}
fn badfTimes(_: i32, _: i64, _: i64, _: i32) callconv(.c) i32 {
    return badf;
}
fn nosys4(_: i32, _: i32, _: i32, _: i32) callconv(.c) i32 {
    return nosys;
}

fn noent3(_: i32, _: i32, _: i32) callconv(.c) i32 {
    return noent;
}
fn noent5(_: i32, _: i32, _: i32, _: i32, _: i32) callconv(.c) i32 {
    return noent;
}
fn noent6(_: i32, _: i32, _: i32, _: i32, _: i32, _: i32) callconv(.c) i32 {
    return noent;
}
fn noent7(_: i32, _: i32, _: i32, _: i32, _: i32, _: i32, _: i32) callconv(.c) i32 {
    return noent;
}
fn pathOpen(_: i32, _: i32, _: i32, _: i32, _: i32, _: i64, _: i64, _: i32, _: i32) callconv(.c) i32 {
    return noent;
}
fn pathTimes(_: i32, _: i32, _: i32, _: i32, _: i64, _: i64, _: i32) callconv(.c) i32 {
    return noent;
}
