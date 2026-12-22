//! The build of the spec runner. The root build.zig runs it for
//! `zig build spec -- [--suite DIR] [--cells DIR]... [FILE|DIR]... [--json]`.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });
    const run_step = b.step("run", "Run the spec cases");

    // tile57 comes from the binding, and the binding takes the ztcl of the
    // runner, so that each type is the same in the binding and the runner.
    const tcl_dep = b.dependency("tile57_tcl", .{ .target = target, .optimize = optimize });
    const tcl_mod = tcl_dep.module("tile57_tcl");
    const ztcl_mod = b.dependency("ztcl", .{ .target = target, .optimize = optimize }).module("ztcl");
    tcl_mod.addImport("ztcl", ztcl_mod);
    // The MapLibre adapter reads the output with charttable (its style,
    // source, and query modules: no map and no GPU). Only -Dmaplibre
    // fetches it.
    const with_ml = b.option(bool, "maplibre", "Build the MapLibre adapter (fetches charttable)") orelse false;
    const opts = b.addOptions();
    opts.addOption(bool, "maplibre", with_ml);

    const exe = b.addExecutable(.{
        .name = "tile57-spec",
        .root_module = b.createModule(.{
            .root_source_file = b.path("main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "tile57", .module = tcl_dep.module("tile57") },
                .{ .name = "ztcl", .module = ztcl_mod },
                .{ .name = "tile57_tcl", .module = tcl_mod },
                .{ .name = "spec_options", .module = opts.createModule() },
            },
        }),
    });
    if (with_ml) {
        const ct_dep = b.lazyDependency("charttable", .{ .target = target, .optimize = optimize }) orelse return;
        // A root of our own over the sources of charttable, for its pure
        // modules: query, style, coord, mvt, mlt, pmtiles, and value. The
        // root of charttable exports its C API, which needs the GPU build
        // options; this root never names the map or the GPU backends, so
        // nothing links a GPU library.
        const wf = b.addWriteFiles();
        _ = wf.addCopyDirectory(ct_dep.path("src"), "src", .{});
        const root = wf.add("src/spec_root.zig",
            \\pub const query = @import("query.zig");
            \\pub const style = @import("style/style.zig");
            \\pub const value = @import("style/value.zig");
            \\pub const coord = @import("source/coord.zig");
            \\pub const mvt = @import("source/mvt.zig");
            \\pub const mlt = @import("source/mlt.zig");
            \\pub const pmtiles = @import("source/pmtiles.zig");
            \\
        );
        const ct = b.createModule(.{
            .root_source_file = root,
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        exe.root_module.addImport("charttable", ct);
    }
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    // The runner works from the repo root: the adapter files are below
    // tools/spec/, and the default suite is ./spec-suite.
    run.setCwd(b.path("../.."));
    run.addPassthruArgs();
    run_step.dependOn(&run.step);
}
