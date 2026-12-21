//! The Tcl binding of tile57: the `tile57::` commands of the ztcl
//! interpreter, on the Zig API of src/tile57.zig.
//!
//! It is a package of its own, so that only a program that uses it fetches
//! ztcl. The build of tile57 never reads this file. A program imports the
//! module `tile57_tcl`, and takes `tile57` and `ztcl` from this package too,
//! so that each type is the same in the binding and in the program.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const tile57_mod = b.dependency("tile57", .{ .target = target, .optimize = optimize }).module("tile57");
    const ztcl_dep = b.lazyDependency("ztcl", .{ .target = target, .optimize = optimize }) orelse return;
    const ztcl_mod = ztcl_dep.module("ztcl");

    const mod = b.addModule("tile57_tcl", .{
        .root_source_file = b.path("src/binding.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "tile57", .module = tile57_mod },
            .{ .name = "ztcl", .module = ztcl_mod },
        },
    });
    // The program takes these two from this package.
    b.modules.put(b.graph.arena, "tile57", tile57_mod) catch @panic("OOM");
    b.modules.put(b.graph.arena, "ztcl", ztcl_mod) catch @panic("OOM");

    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/binding.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "tile57", .module = tile57_mod },
            .{ .name = "ztcl", .module = ztcl_mod },
        },
    }) });
    _ = mod;
    const run = b.addRunArtifact(tests);
    // The tests read the sample chart below the repo root.
    run.setCwd(b.path("../.."));
    b.step("test", "Run the tests of the binding").dependOn(&run.step);
}
