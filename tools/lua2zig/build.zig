//! Build the standalone rule tests without resolving the portrayal catalogue.
const std = @import("std");

pub fn add(b: *std.Build) void {
    const optimize = b.option(std.builtin.Optimize, "optimize", "Optimization mode") orelse .fast;
    const rules = b.createModule(.{
        .root_source_file = b.path("src/portray/native.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    rules.addImport("clearance", b.createModule(.{ .root_source_file = b.path("src/clearance.zig") }));
    const tests = b.addTest(.{ .root_module = rules });
    const step = b.step("test", "Test native rules and the frame lifecycle");
    step.dependOn(&b.addRunArtifact(tests).step);
    for ([_][]const u8{ "src/clearance.zig", "src/portray/emissions.zig", "src/live/frame.zig" }) |path| {
        const mod = b.createModule(.{ .root_source_file = b.path(path), .target = b.graph.host, .optimize = optimize });
        step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = mod })).step);
    }

    const library = b.option([]const u8, "reference-dir", "Directory containing the test oracle libreference.so") orelse return;
    const exe = b.addExecutable(.{
        .name = "rule-compare",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/lua2zig/bench.zig"),
            .target = b.graph.host,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "rules", .module = rules }},
        }),
    });
    exe.rdynamic = true;
    const path: std.Build.LazyPath = .{ .cwd_relative = library };
    exe.root_module.addLibraryPath(path);
    exe.root_module.addRPath(path);
    exe.root_module.linkSystemLibrary("reference", .{ .use_pkg_config = .no });
    b.step("bench", "Build the differential rule benchmark").dependOn(&b.addInstallArtifact(exe, .{}).step);
}
