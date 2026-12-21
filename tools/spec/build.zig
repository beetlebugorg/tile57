//! The build of the spec runner. The root build.zig runs it for
//! `zig build spec -- [FILE|DIR]... [--json]`.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });
    const run_step = b.step("run", "Run the spec cases");

    const tile57_dep = b.dependency("tile57", .{ .target = target, .optimize = optimize });
    const ztcl_dep = b.lazyDependency("ztcl", .{ .target = target, .optimize = optimize }) orelse return;

    const exe = b.addExecutable(.{
        .name = "tile57-spec",
        .root_module = b.createModule(.{
            .root_source_file = b.path("main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "tile57", .module = tile57_dep.module("tile57") },
                .{ .name = "ztcl", .module = ztcl_dep.module("ztcl") },
            },
        }),
    });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    // The cases, the cell folders, and the DSL are below the repo root.
    run.setCwd(b.path("../.."));
    run.addPassthruArgs();
    run_step.dependOn(&run.step);
}
