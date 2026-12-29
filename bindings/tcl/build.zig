//! The Tcl binding of tile57: the `tile57::` commands of the ztcl
//! interpreter, on the Zig API of src/tile57.zig.
//!
//! It is a package of its own, so that only a program that uses it fetches
//! ztcl. The build of tile57 never reads this file. A program imports the
//! module `tile57_tcl` and `tile57` of this package, and gives the module
//! its own ztcl:
//!
//!     const tcl = dep.module("tile57_tcl");
//!     tcl.addImport("ztcl", ztcl_module);
//!
//! So the binding and the program (ztk, the spec runner) share one ztcl.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const lua_rules = b.option(bool, "lua-rules", "Keep the Lua rules in tile57 too, for the rule trace (default: as tile57 decides)");

    const tile57_mod = (if (lua_rules) |keep|
        b.dependency("tile57", .{ .target = target, .optimize = optimize, .@"lua-rules" = keep })
    else
        b.dependency("tile57", .{ .target = target, .optimize = optimize })).module("tile57");
    // No ztcl import: the program adds its own.
    _ = b.addModule("tile57_tcl", .{
        .root_source_file = b.path("src/binding.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "tile57", .module = tile57_mod }},
    });
    // The program takes tile57 from this package.
    b.modules.put(b.graph.arena, "tile57", tile57_mod) catch @panic("OOM");

    // The tests fetch ztcl only when they run.
    const test_step = b.step("test", "Run the tests of the binding");
    const ztcl_dep = b.lazyDependency("ztcl", .{ .target = target, .optimize = optimize }) orelse return;
    const ztcl_mod = ztcl_dep.module("ztcl");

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
    const run = b.addRunArtifact(tests);
    // The tests read the sample chart below the repo root.
    run.setCwd(b.path("../.."));
    test_step.dependOn(&run.step);

    // The program of `zig build tcl` (src/main.zig). It has the binding as a
    // module, and gives it the same ztcl.
    const own = b.createModule(.{
        .root_source_file = b.path("src/binding.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{ .{ .name = "tile57", .module = tile57_mod }, .{ .name = "ztcl", .module = ztcl_mod } },
    });
    const exe = b.addExecutable(.{ .name = "tile57-tcl", .root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{ .{ .name = "ztcl", .module = ztcl_mod }, .{ .name = "tile57_tcl", .module = own } },
    }) });
    const script = b.addRunArtifact(exe);
    script.setCwd(b.path("../.."));
    script.addPassthruArgs();
    b.step("run", "Run a Tcl script with the tile57:: commands").dependOn(&script.step);
}
