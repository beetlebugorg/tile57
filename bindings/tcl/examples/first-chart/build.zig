//! The build of the example program tile57-tcl.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });

    // The binding takes the ztcl of the program, so that the two have one.
    const tcl = b.dependency("tile57_tcl", .{ .target = target, .optimize = optimize }).module("tile57_tcl");
    const ztcl = b.dependency("ztcl", .{ .target = target, .optimize = optimize }).module("ztcl");
    tcl.addImport("ztcl", ztcl);

    b.installArtifact(b.addExecutable(.{
        .name = "tile57-tcl",
        .root_module = b.createModule(.{
            .root_source_file = b.path("main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "ztcl", .module = ztcl },
                .{ .name = "tile57_tcl", .module = tcl },
            },
        }),
    }));
}
