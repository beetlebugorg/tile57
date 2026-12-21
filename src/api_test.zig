//! Tests of the public Zig API (`@import("tile57")`) for the functions that
//! the C API wraps. Each case has a good control beside it.

const std = @import("std");
const tile57 = @import("tile57");
const zipsrc = @import("zipsrc"); // the test archive writer
const testing = std.testing;

const sample = "bindings/go/testdata/US5MD1MC.000";

fn testIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

/// tmpDir lives under the build root's .zig-cache; the calls take paths.
fn tmpPath(a: std.mem.Allocator, tmp: *std.testing.TmpDir) ![]u8 {
    return std.fs.path.join(a, &.{ ".zig-cache", "tmp", &tmp.sub_path });
}

fn exists(io: std.Io, path: []const u8) bool {
    std.Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}

