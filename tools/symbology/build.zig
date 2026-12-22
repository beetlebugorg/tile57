//! The build of the symbology view. The root build.zig runs it for
//! `zig build symbology -- [ARGS]`.
//!
//! -Dheadless=true builds ztk with the headless backend only and no
//! Vulkan, so the build needs no system GUI library.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });
    const headless = b.option(bool, "headless", "Build ztk with the headless backend only and no Vulkan") orelse false;
    const run_step = b.step("run", "Run the symbology view");

    const ztk_dep = (if (headless)
        b.lazyDependency("ztk", .{ .target = target, .optimize = optimize, .backends = @as([]const u8, "headless"), .vulkan = false })
    else
        b.lazyDependency("ztk", .{ .target = target, .optimize = optimize })) orelse return;
    // The ztcl of ztk, with the options that ztk gives it, so that the
    // host and ztk share one ztcl module.
    const ztcl_mod = ztk_dep.builder.dependency("ztcl", .{ .target = target, .optimize = optimize, .drop = @as([]const u8, "") }).module("ztcl");
    // The tile57:: commands, on the same ztcl.
    const tcl_mod = b.dependency("tile57_tcl", .{ .target = target, .optimize = optimize }).module("tile57_tcl");
    tcl_mod.addImport("ztcl", ztcl_mod);

    // The files of app/ go into the program with @embedFile. The list of
    // names comes from the folder at build time.
    const opts = b.addOptions();
    opts.addOption([]const []const u8, "app_files", appFiles(b));

    const exe = b.addExecutable(.{
        .name = "tile57-symbology",
        .root_module = b.createModule(.{
            .root_source_file = b.path("main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "tile57_tcl", .module = tcl_mod },
                .{ .name = "ztk", .module = ztk_dep.module("ztk") },
                .{ .name = "ztcl", .module = ztcl_mod },
                .{ .name = "symbology_options", .module = opts.createModule() },
            },
        }),
    });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    // The default paths (docs/catalogue/ground.json, zig-out/catalogue) are
    // below the repo root.
    run.setCwd(b.path("../.."));
    run.addPassthruArgs();
    run_step.dependOn(&run.step);
}

/// The names of the files of app/, sorted.
fn appFiles(b: *std.Build) []const []const u8 {
    const io = b.graph.io;
    // A new or removed file runs the configure step again.
    b.dependOnDirectoryMetadata(b.path("app"));
    var dir = b.root.openDir(io, "app", .{ .iterate = true }) catch @panic("tools/symbology/app is missing");
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch @panic("cannot read tools/symbology/app")) |e| {
        if (e.kind != .file) continue;
        names.append(b.allocator, b.dupe(e.name)) catch @panic("OOM");
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    return names.items;
}
