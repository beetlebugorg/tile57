//! The build of the symbology view. The root build.zig runs it for
//! `zig build symbology -- [ARGS]`.
//!
//! -Dheadless=true builds ztk with the headless backend only and no
//! Vulkan, so the build needs no system GUI library.
//!
//! `zig build web` (zig build symbology-web at the root) builds the same
//! app for a browser into zig-out/symbology-web: ztk.wasm with the
//! tile57:: and app:: commands and the files of app/ inside, the page
//! module of ztk, the fonts, and the page of web/.

const std = @import("std");

/// The features of ztcl that the app leaves out: commands that no script of
/// the app, of its tests, or of ztk calls here. A script that calls one gets
/// an error with the name of the feature. `exec` and `socket` stay, so
/// that the test host-7.1 still proves that the app gives neither.
const dropped_ztcl = "launch,thread,vm,meter,linux,screen,notify,device,location,motion,audio,mic,tui,sysinfo,signal,watch,appdata,filesync,registry,credential,folder,keychain,defaults,hello,vt,probe,disasm,tls";
/// The same for ztk, which gives the names of ztcl on to its ztcl.
const dropped = "terminal,webview," ++ dropped_ztcl;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });
    const headless = b.option(bool, "headless", "Build ztk with the headless backend only and no Vulkan") orelse false;
    // With -Ddev the program has no file of app/ inside. It reads them from
    // the disk with its flag --dev, so a change of Tcl compiles nothing. The
    // tests use it.
    const dev = b.option(bool, "dev", "Put no file of app/ into the program: run it with --dev") orelse false;
    const run_step = b.step("run", "Run the symbology view");
    const web_step = b.step("web", "Build the symbology view for a browser into zig-out/symbology-web");

    const test_step = b.step("test", "Run the tests of the host");

    const ztk_dep = (if (headless)
        b.lazyDependency("ztk", .{ .target = target, .optimize = optimize, .drop = dropped, .backends = @as([]const u8, "headless"), .vulkan = false })
    else
        b.lazyDependency("ztk", .{ .target = target, .optimize = optimize, .drop = dropped })) orelse return;
    // One ztcl for the app, ztk, and the tile57:: commands. ztk has no
    // option for the modules, so its import of ztcl changes here.
    const ztk_mod = ztk_dep.module("ztk");
    const ztcl_mod = smallZtcl(b, ztk_dep, target, optimize, false);
    ztk_mod.addImport("ztcl", ztcl_mod);
    // prim-gen writes the pixel loops of ztk. ztk builds it with the full
    // ztcl, so this is the same program with the small one.
    const gen = b.addExecutable(.{ .name = "prim-gen", .root_module = b.createModule(.{
        .root_source_file = ztk_dep.path("tools/prim-gen/main.zig"),
        .target = b.graph.host,
        .optimize = .debug,
        .imports = &.{.{ .name = "ztcl", .module = smallZtcl(b, ztk_dep, b.graph.host, .debug, false) }},
    }) });
    const gen_run = b.addRunArtifact(gen);
    const prim_lanes = gen_run.addOutputFileArg("prim_lanes.zig");
    gen_run.addDirectoryArg(ztk_dep.path("src/render/raster/shaders"));
    ztk_mod.import_table.get("raster").?.addImport("prim_lanes", b.createModule(.{ .root_source_file = prim_lanes, .target = target, .optimize = optimize }));

    // The tile57:: commands, on the same ztcl. The view shows the steps of a
    // rule, and only the Lua rules have a trace.
    const tcl_mod = b.dependency("tile57_tcl", .{ .target = target, .optimize = optimize, .@"lua-rules" = true }).module("tile57_tcl");
    tcl_mod.addImport("ztcl", ztcl_mod);

    // The files of app/ go into the program with @embedFile. The list of
    // names comes from the folder at build time.
    const opts = b.addOptions();
    opts.addOption([]const []const u8, "app_files", if (dev) &.{} else appFiles(b));

    const exe = b.addExecutable(.{
        .name = "tile57-symbology",
        .root_module = b.createModule(.{
            .root_source_file = b.path("main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "tile57_tcl", .module = tcl_mod },
                .{ .name = "ztk", .module = ztk_mod },
                .{ .name = "ztcl", .module = ztcl_mod },
                .{ .name = "symbology_options", .module = opts.createModule() },
            },
        }),
    });
    // The headless backend of ztk links no framework of macOS, but its
    // webview code calls the Objective-C runtime.
    if (headless and target.result.os.tag == .macos) exe.root_module.linkSystemLibrary("objc", .{});
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    // The default paths (docs/catalogue/ground.json, zig-out/catalogue) are
    // below the repo root.
    run.setCwd(b.path("../.."));
    run.addPassthruArgs();
    run_step.dependOn(&run.step);

    // The tests of the commands of the host, and of the loader of charts.
    const unit = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("app_host.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "ztcl", .module = ztcl_mod }},
    }) });
    test_step.dependOn(&b.addRunArtifact(unit).step);

    web(b, web_step, ztk_dep, opts);
}

/// The ztcl of ztk with no feature of `dropped_ztcl` and with the module json
/// only. With `memfs` the root folder is in memory, as a page needs it.
fn smallZtcl(b: *std.Build, ztk_dep: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, memfs: bool) *std.Build.Module {
    const mod = ztk_dep.builder.dependency("ztcl", .{ .target = target, .optimize = optimize, .drop = dropped_ztcl, .batteries = .core, .@"mod-json" = true, .memfs = memfs }).module("ztcl");
    // ztcl adds the terminal of ghostty to each build, and only the feature vt
    // reads it. An empty module in its place saves the tools of ghostty, more
    // than a minute before the compile of the app can start.
    mod.addImport("ghostty-vt", b.createModule(.{ .root_source_file = b.addWriteFiles().add("no-ghostty.zig", "") }));
    return mod;
}

/// The build for a browser. The engine needs a libc (Lua, libtess2,
/// SQLite, nanosvg), and ztk has its web code for a freestanding target
/// only. Zig gives each module its own target: the program and the engine
/// are wasm32-wasi, and ztk and ztcl stay freestanding, as in the web build
/// of ztk. web_wasi.zig answers each WASI call inside the module, because
/// the page module of ztk (ztk.js) gives no WASI import.
fn web(b: *std.Build, step: *std.Build.Step, ztk_dep: *std.Build.Dependency, opts: *std.Build.Step.Options) void {
    // The functions of build.zig of ztk, with no fetch in another build.
    const ztk = b.lazyImport(@This(), "ztk") orelse return;
    // No LTO: the sjlj lowering of Lua and libtess2 is a flag of the
    // compile of each C file, and LTO moves that step to the linker.
    var base = ztk.webBase(ztk_dep.builder, .{ .lto = false });
    // The small ztcl of the app, in place of the full one of ztk: the page
    // loads less.
    base.ztcl = smallZtcl(b, ztk_dep, base.target, base.optimize, true);
    // The engine draws the picture of the Inspector at each move. The parts that draw
    // are built for speed, and the others are small, as ztk and ztcl are. The page has
    // a limit of its size (test/web-smoke.mjs).
    const engine: std.builtin.OptimizeMode = if (base.optimize == .debug) .debug else .fast;
    const wasi = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .wasi, .abi = .musl });

    const tcl_mod = b.dependency("tile57_tcl", .{ .target = wasi, .optimize = engine, .@"lua-rules" = true }).module("tile57_tcl");
    if (engine != .debug) small(b, tcl_mod, base.optimize);
    tcl_mod.addImport("ztcl", base.ztcl);
    const commands = b.createModule(.{
        .root_source_file = b.path("web.zig"),
        .target = wasi,
        .optimize = base.optimize,
        .imports = &.{
            .{ .name = "tile57_tcl", .module = tcl_mod },
            .{ .name = "ztcl", .module = base.ztcl },
            .{ .name = "symbology_options", .module = opts.createModule() },
        },
    });
    const wasm = b.addExecutable(.{ .name = "ztk", .root_module = b.createModule(.{
        .root_source_file = b.path("web_root.zig"),
        .target = wasi,
        .optimize = base.optimize,
        .strip = true,
        .link_libc = true,
        .imports = &.{.{ .name = "ztk_web", .module = ztk.webWasm(b, base, .{ .extensions = commands, .drop = "terminal,webview" }).root_module }},
    }) });
    wasm.root_module.addObject(b.addObject(.{ .name = "web-wasi", .root_module = b.createModule(.{
        .root_source_file = b.path("web_wasi.zig"),
        .target = base.target,
        .optimize = base.optimize,
        .strip = true,
    }) }));
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    wasm.wasi_exec_model = .reactor;
    // A portrayal goes down a deep call stack, as in the wasm engine.
    wasm.stack_size = 32 * 1024 * 1024;

    // The files of installWeb of ztk, with the module as the linker writes
    // it: the tool that packs the module (webPack) does not know the
    // exception instructions of the sjlj lowering.
    const into: std.Build.InstallDir = .{ .custom = "symbology-web" };
    step.dependOn(&b.addInstallFileWithDir(wasm.getEmittedBin(), into, "ztk.wasm").step);
    for ([_][]const u8{ "ztk.js", "webgpu.js" }) |name|
        step.dependOn(&b.addInstallFileWithDir(ztk_dep.path(b.fmt("web/{s}", .{name})), into, name).step);
    for ([_][]const u8{ "InterVariable.ttf", "JetBrainsMonoVariable.ttf", "LICENSE-Inter.txt", "LICENSE-JetBrainsMono.txt" }) |name|
        step.dependOn(&b.addInstallFileWithDir(ztk_dep.path(b.fmt("assets/fonts/{s}", .{name})), into, b.fmt("fonts/{s}", .{name})).step);
    step.dependOn(&b.addInstallFileWithDir(b.path("web/symbology.mjs"), into, "symbology.mjs").step);
    // The page, with the size of the module for the progress of the load.
    const page = b.addRunArtifact(b.addExecutable(.{ .name = "web-page", .root_module = b.createModule(.{
        .root_source_file = b.path("web_page.zig"),
        .target = b.graph.host,
        .optimize = .debug,
    }) }));
    page.addFileArg(b.path("web/index.html"));
    const index = page.addOutputFileArg("index.html");
    page.addPrefixedFileArg("ztk.wasm=", wasm.getEmittedBin());
    step.dependOn(&b.addInstallFileWithDir(index, into, "index.html").step);
    for ([_][]const u8{ "ground.json", "cases-manifest.json" }) |name|
        step.dependOn(&b.addInstallFileWithDir(b.path(b.fmt("../../docs/catalogue/{s}", .{name})), into, b.fmt("data/{s}", .{name})).step);
    // The chart that the Inspector shows in a build with no chart cases.
    step.dependOn(&b.addInstallFileWithDir(b.path("../../bindings/go/testdata/US5MD1MC.000"), into, "data/US5MD1MC.000").step);
}

/// Sets the build mode of the binding, and of the modules of the engine that a move
/// of the picture does not wait for: they read a file or run once for a chart.
fn small(b: *std.Build, mod: *std.Build.Module, mode: std.builtin.OptimizeMode) void {
    const once = [_][]const u8{ "portray", "s101", "s57", "iso8211", "style", "sprite", "compose", "bundle", "zipsrc", "auxfiles", "catalog", "errors", "jsonlimit", "tile57", "engine", "buildinfo" };
    mod.optimize = mode;
    var seen: std.AutoArrayHashMapUnmanaged(*std.Build.Module, void) = .empty;
    seen.put(b.allocator, mod, {}) catch @panic("OOM");
    var i: usize = 0;
    while (i < seen.count()) : (i += 1) {
        var it = seen.keys()[i].import_table.iterator();
        while (it.next()) |e| {
            for (once) |name| if (std.mem.eql(u8, name, e.key_ptr.*)) {
                e.value_ptr.*.optimize = mode;
            };
            seen.put(b.allocator, e.value_ptr.*, {}) catch @panic("OOM");
        }
    }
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
