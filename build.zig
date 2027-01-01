const std = @import("std");
/// Read for `.version`, the dev sentinel a source build reports. A release
/// passes the tag as `-Dversion`.
const zon = @import("build.zig.zon");

// The vendored S-101 PortrayalCatalog, relative to the engine/ build root. Its
// Rules (Lua) + Symbols/LineStyles/AreaFills/ColorProfiles (assets) are embedded
// into the binary so tile57 portrays + styles charts with no on-disk catalogue.
//
// Two sources, same upstream commit: a dev checkout has it as the git submodule
// below; a *fetched* tile57 package does not (zig's fetcher skips git
// submodules, and the package excludes it from `paths`), so build() falls back
// to the `s101_portrayal` lazy dependency in build.zig.zon. See resolveCatalog.
const PORTRAYAL_CATALOG = "vendor/S-101_Portrayal-Catalogue/PortrayalCatalog";

// Where the PortrayalCatalog actually is for THIS build: `.b` is the builder
// whose root the relative `.root` resolves under (the tile57 build itself for
// the submodule, the s101_portrayal dependency's builder for the fetched
// fallback) — embedDir walks and @embedFile's through it. Null means the lazy
// dependency fetch was just scheduled and build() must return so zig can re-run
// it with the package on disk.
// The path of a file or directory below the build root. The result is
// absolute when the build root is absolute, and relative to the cwd otherwise.
fn pathFromRoot(b: *std.Build, rel: []const u8) []const u8 {
    return b.root.joinString(b.allocator, rel) catch @panic("OOM");
}

/// The commit of a checkout of tile57, or the name and hash of the package in a
/// build that depends on it. git is asked only about this folder: a package
/// lies in the checkout of another project, whose commit says nothing about
/// tile57 and builds the whole library again after each change there.
fn ownCommit(b: *std.Build) []const u8 {
    std.Io.Dir.cwd().access(b.graph.io, pathFromRoot(b, ".git"), .{}) catch {
        const package = std.fs.path.basename(pathFromRoot(b, ""));
        return if (package.len > 1) package else "unknown";
    };
    var code: u8 = 0;
    const raw = b.runAllowFail(&.{ "git", "-C", pathFromRoot(b, ""), "describe", "--always", "--dirty" }, &code, .ignore) catch return "unknown";
    return std.mem.trim(u8, raw, " \n\r\t");
}

const Catalog = struct { b: *std.Build, root: []const u8 };
fn resolveCatalog(b: *std.Build) ?Catalog {
    // Probe a directory only an *initialized* submodule has (a plain clone
    // leaves vendor/S-101_Portrayal-Catalogue as an empty directory).
    const probe = pathFromRoot(b, PORTRAYAL_CATALOG ++ "/Rules");
    if (std.Io.Dir.cwd().openDir(b.graph.io, probe, .{})) |dir| {
        var d = dir;
        d.close(b.graph.io);
        return .{ .b = b, .root = PORTRAYAL_CATALOG };
    } else |_| {}
    const dep = b.lazyDependency("s101_portrayal", .{}) orelse return null;
    return .{ .b = dep.builder, .root = "PortrayalCatalog" };
}

// libtess2 (vendored, SGI Free Software License B — vendor/libtess2/LICENSE.txt).
// The polygon tessellator behind the GPU surface: contours in, triangles out,
// with the winding rules S-52 needs (even-odd for glyph/symbol outlines with
// counters, nonzero for area fills). Vendored as C for now; a Zig port is its
// own change, and once it lands it is also a candidate to replace the
// hand-rolled sweep in src/geometry.
const tess_sources = [_][]const u8{
    "bucketalloc.c", "dict.c", "geom.c", "mesh.c", "priorityq.c", "sweep.c", "tess.c",
};

// Cross-compiling to a non-macOS Apple target (`-Dtarget=aarch64-ios[-simulator]`)
// needs that SDK's libc headers — Zig only bundles Apple headers for macOS. Pass
// `-Dsysroot="$(xcrun --sdk iphoneos --show-sdk-path)"` and every C-compiling
// module picks the headers up here (a no-op when no sysroot is given). The
// configure phase cannot read the `--sysroot` flag of `zig build`, so the
// path comes in as a build option.
var sysroot_opt: ?[]const u8 = null;
fn addSysrootIncludes(b: *std.Build, mod: *std.Build.Module) void {
    const sysroot = sysroot_opt orelse return;
    mod.addSystemIncludePath(.{ .cwd_relative = b.pathJoin(&.{ sysroot, "usr/include" }) });
}

// setjmp/longjmp on wasm: the exception-handling feature + clang's sjlj
// lowering pass, PER FILE. wasm-use-legacy-eh=false emits the STANDARDIZED
// instructions (try_table over exnref — browsers deprecate the legacy `try`),
// which also need the reference-types feature. The raw -Xclang pairs
// re-enable both features at the cc1 level — zig appends its own disabling
// `-target-feature` flags (derived from the module target, which keeps
// default features so Zig's wasi-libc build never sees them and never
// compiles its broken sjlj runtime) after the driver-level -m flags, and the
// LAST cc1 flag wins; raw -Xclang pairs in the file flags land after zig's
// and win the features back. The driver-level -m flags still matter: they
// define __wasm_exception_handling__, which wasi's setjmp.h gates on.
const wasm_sjlj_flags = [_][]const u8{
    "-mexception-handling", "-mreference-types",
    "-mllvm",               "-wasm-enable-sjlj",
    "-mllvm",               "-wasm-use-legacy-eh=false",
    "-Xclang",              "-target-feature",
    "-Xclang",              "+exception-handling",
    "-Xclang",              "-target-feature",
    "-Xclang",              "+reference-types",
};

// `wasm`: sweep.c/tess.c bail out of the tessellation on OOM via
// setjmp/longjmp, which wasm only has through the sjlj lowering above.
fn addTess(b: *std.Build, mod: *std.Build.Module, target: std.Build.ResolvedTarget, wasm: bool) void {
    mod.link_libc = true; // libtess2 uses assert.h/stdio.h/stdlib.h
    addSysrootIncludes(b, mod);
    mod.addIncludePath(b.path("vendor/libtess2/Include"));
    mod.addIncludePath(b.path("vendor/libtess2/Source"));
    var flags = std.ArrayList([]const u8).empty;
    flags.appendSlice(b.allocator, &.{ "-std=gnu99", "-O2", "-fno-sanitize=undefined" }) catch @panic("OOM");
    if (wasm) flags.appendSlice(b.allocator, &wasm_sjlj_flags) catch @panic("OOM");
    mod.addCSourceFiles(.{
        .root = b.path("vendor/libtess2/Source"),
        .files = &tess_sources,
        .flags = flags.items,
    });
    // Its name is not tess.c: libtess2 has one, and scripts/macho-align.sh unpacks
    // all objects of the library into one folder.
    mod.addCSourceFile(.{ .file = b.path("src/render/tess_memory.c"), .flags = flags.items });
    // The Zig view of tesselator.h. The header includes no other header, so
    // translate-c needs no libc and works for every target.
    const tc = b.addTranslateC(.{
        .root_source_file = b.path("vendor/libtess2/Include/tesselator.h"),
        .target = target,
        .optimize = .fast,
        .link_libc = false,
    });
    mod.addImport("tess_c", tc.createModule());
}

// Lua 5.4 core sources (vendored from lua.org), minus the standalone mains.
const lua_sources = [_][]const u8{
    "lapi.c",    "lauxlib.c",  "lbaselib.c", "lcode.c",    "lcorolib.c", "lctype.c",
    "ldblib.c",  "ldebug.c",   "ldo.c",      "ldump.c",    "lfunc.c",    "lgc.c",
    "linit.c",   "liolib.c",   "llex.c",     "lmathlib.c", "lmem.c",     "loadlib.c",
    "lobject.c", "lopcodes.c", "loslib.c",   "lparser.c",  "lstate.c",   "lstring.c",
    "lstrlib.c", "ltable.c",   "ltablib.c",  "ltm.c",      "lundump.c",  "lutf8lib.c",
    "lvm.c",     "lzio.c",
};

// The distilled S-101 catalogue + S-57 numeric code tables, embedded. They live
// under vendor/, outside any module's src/ root, so they're added as named
// imports (catalogue.zig @embedFile's them) rather than relative @embedFile.
fn addCatalogueJson(b: *std.Build, mod: *std.Build.Module) void {
    mod.addAnonymousImport("catalogue_json", .{ .root_source_file = b.path("vendor/s101/catalogue.json") });
    mod.addAnonymousImport("s57codes_json", .{ .root_source_file = b.path("vendor/s101/s57codes.json") });
    mod.addAnonymousImport("permitted_json", .{ .root_source_file = b.path("vendor/s101/permitted.json") });
}

// Attach the embedded Lua 5.4 interpreter + the portrayal C shim to a module.
// Attached to the `portray` module — which both libtile57.a and the baker import
// — so the Lua runtime is defined once and can't drift between them.
//
// `posix`: define LUA_USE_POSIX (Unix). On Windows it must stay OFF — forcing it
// pulls in <unistd.h>/dlopen; without it luaconf.h auto-selects LUA_USE_WINDOWS
// from _WIN32. lua_shim.c is already portable (only getenv + ANSI stdio).
//
// `wasm`: Lua's error path is setjmp/longjmp, and wasm has that only through
// the exception-handling proposal. Compile every Lua object (and the vendored
// sjlj runtime, src/portray/wasm_sjlj_rt.c) with the EH feature + clang's sjlj
// lowering pass, PER FILE — the target's own feature set stays default, so
// Zig's wasi-libc build never sees the feature (enabling it target-wide makes
// zig 0.16 add wasi-libc's sjlj runtime to libc.a and crash compiling it).
// wasi has no process spawn, so l_system is stubbed exactly as on iOS.
const LuaTarget = struct { posix: bool = false, ios: bool = false, wasm: bool = false };
const rule_mode = @import("src/portray/mode.zig");

fn addRules(b: *std.Build, mod: *std.Build.Module, engine: rule_mode.Engine, lua: bool, lt: LuaTarget) void {
    const options = b.addOptions();
    options.addOption(rule_mode.Engine, "engine", engine);
    options.addOption(bool, "lua", lua);
    mod.addOptions("rule_options", options);
    addSysrootIncludes(b, mod);
    mod.addCSourceFile(.{ .file = b.path("src/portray/rule_paths.c") });
    // libtess2 and nanosvg leave with longjmp too, so the browser needs this with each engine.
    if (lt.wasm) mod.addCSourceFile(.{ .file = b.path("src/portray/wasm_sjlj_rt.c"), .flags = &wasm_sjlj_flags });
    if (!lua) return;
    mod.addIncludePath(b.path("vendor/lua/src"));
    var shim_flags = std.ArrayList([]const u8).empty;
    shim_flags.append(b.allocator, "-fno-sanitize=undefined") catch @panic("OOM");
    if (lt.posix) shim_flags.append(b.allocator, "-DLUA_USE_POSIX") catch @panic("OOM");
    mod.addCSourceFile(.{ .file = b.path("src/portray/lua_shim.c"), .flags = shim_flags.items });
    var lua_flags = std.ArrayList([]const u8).empty;
    lua_flags.appendSlice(b.allocator, &.{ "-std=gnu99", "-O2", "-fno-sanitize=undefined" }) catch @panic("OOM");
    if (lt.posix) lua_flags.append(b.allocator, "-DLUA_USE_POSIX") catch @panic("OOM");
    // iOS forbids system(3) (marked unavailable in the SDK); wasi has no
    // process spawn at all. Stub loslib's l_system hook to "no shell":
    // os.execute() reports no shell available, os.execute(cmd) fails —
    // nothing in the portrayal path shells out anyway.
    if (lt.ios or lt.wasm) lua_flags.append(b.allocator, "-Dl_system(cmd)=((cmd)==0?0:-1)") catch @panic("OOM");
    if (lt.wasm) {
        lua_flags.appendSlice(b.allocator, &wasm_sjlj_flags) catch @panic("OOM");
        // lstate.h includes <signal.h> for sig_atomic_t (the debug-hook trap
        // flags). wasi's signal.h is gated; the emulation define provides the
        // types, and nothing in the embedded Lua raises a signal.
        lua_flags.append(b.allocator, "-D_WASI_EMULATED_SIGNAL") catch @panic("OOM");
        // wasi has no tmpnam: stub loslib's hook so os.tmpname raises a clean
        // Lua error. Nothing in the portrayal path names temp files.
        lua_flags.append(b.allocator, "-DLUA_TMPNAMBUFSIZE=32") catch @panic("OOM");
        lua_flags.append(b.allocator, "-Dlua_tmpnam(b,e)={(void)(b);(e)=1;}") catch @panic("OOM");
        // os.clock uses clock(3); wasi emulates it over the wall clock. The
        // ROOT wasm module links the emulated lib (linkSystemLibrary needs a
        // module with a known target; this one is target-agnostic).
        lua_flags.append(b.allocator, "-D_WASI_EMULATED_PROCESS_CLOCKS") catch @panic("OOM");
        // Libc definitions wasi-libc declares but does not ship (tmpfile).
        mod.addCSourceFile(.{ .file = b.path("src/portray/wasi_stubs.c"), .flags = &.{"-fno-sanitize=undefined"} });
    }
    mod.addCSourceFiles(.{
        .root = b.path("vendor/lua/src"),
        .files = &lua_sources,
        .flags = lua_flags.items,
    });
}

// Attach the vendored SVG rasterizer (nanosvg) + PNG encoder (stb_image_write)
// behind svgraster.c to a module. Used by the `sprite` module (sprite/pattern
// atlas generation in the bake tool). Single-header C libs; need libc.
// `wasm`: cguard.h leaves these libraries with longjmp, as for libtess2.
fn addSvgRaster(b: *std.Build, mod: *std.Build.Module, wasm: bool) void {
    addSysrootIncludes(b, mod);
    mod.addIncludePath(b.path("vendor/nanosvg"));
    mod.addIncludePath(b.path("vendor/stb"));
    mod.addCSourceFile(.{ .file = b.path("src/sprite/svgraster.c"), .flags = if (wasm) &([_][]const u8{ "-std=gnu99", "-O2", "-fno-sanitize=undefined" } ++ wasm_sjlj_flags) else &.{ "-std=gnu99", "-O2", "-fno-sanitize=undefined" } });
    mod.addCSourceFile(.{ .file = b.path("src/sprite/png.c"), .flags = &.{ "-std=gnu99", "-O2", "-fno-sanitize=undefined" } });
}

// Attach the vendored SQLite amalgamation to a module. Used by the `raster`
// module, which reads a community raster chart where it sits — MBTiles is a
// SQLite database, and the library that reads every SQLite database reads every
// MBTiles. Read-only and trimmed: no extension loading, no shared cache, no
// deprecated surface. THREADSAFE=1 (serialized) because a host streams tiles
// from a worker while its UI thread reads metadata, and a per-call mutex is
// nothing beside a JPEG decode.
// `wasm`: SQLite carries native wasi support (SQLITE_WASI, set from __wasi__),
// but our explicit THREADSAFE=1 would override its single-thread default and
// pull in pthread symbols wasi-libc does not have — so it drops to 0 there
// (the wasm engine is single-threaded end to end).
fn addSqlite(b: *std.Build, mod: *std.Build.Module, wasm: bool) void {
    addSysrootIncludes(b, mod);
    mod.addIncludePath(b.path("vendor/sqlite"));
    mod.addCSourceFile(.{
        .file = b.path("vendor/sqlite/sqlite3.c"),
        .flags = &.{
            "-std=gnu99",
            "-O2",
            "-fno-sanitize=undefined",
            if (wasm) "-DSQLITE_THREADSAFE=0" else "-DSQLITE_THREADSAFE=1",
            "-DSQLITE_DQS=0",
            "-DSQLITE_DEFAULT_MEMSTATUS=0",
            "-DSQLITE_OMIT_LOAD_EXTENSION",
            "-DSQLITE_OMIT_DEPRECATED",
            "-DSQLITE_OMIT_SHARED_CACHE",
            "-DSQLITE_OMIT_PROGRESS_CALLBACK",
            "-DSQLITE_OMIT_AUTHORIZATION",
            "-DSQLITE_OMIT_UTF16",
        },
    });
}

// Re-import the pure packages into a consumer module (engine, libtile57.a, the
// baker). One list keeps the edge set in sync across all three.
fn addPkgs(mod: *std.Build.Module, pkgs: []const std.Build.Module.Import) void {
    for (pkgs) |p| mod.addImport(p.name, p.module);
}

// The shared MVT round-trip fixture (used by pmtiles + the mvt parity test). It
// lives under src/testdata/, outside any single module root, so it rides as an
// anonymous import rather than a relative @embedFile.
fn addMvtFixture(b: *std.Build, mod: *std.Build.Module) void {
    mod.addAnonymousImport("mvt_fixture", .{ .root_source_file = b.path("src/testdata/annapolis_z14.mvt") });
}

// Embed every `ext` file under the build-root-relative `dir_rel` into a generated
// Zig module that exposes:
//     pub const Entry = struct { name: []const u8, bytes: []const u8 };
//     pub const entries = [_]Entry{ ... };
// where `name` is the file stem (the Lua `require` name / asset id) and `bytes`
// is the file content, @embedFile'd. Each file rides as a tracked anonymous
// import, so editing or adding a resource re-triggers the build. The directory is
// walked at configure time (host fs) and the entries are sorted for a
// reproducible build. Used to bake the S-101 portrayal catalogue (Rules, Symbols,
// LineStyles, …) into the binary so tile57 needs no on-disk catalogue at runtime.
fn embedDir(b: *std.Build, registry_name: []const u8, dir_rel: []const u8, ext: []const u8) *std.Build.Module {
    const io = b.graph.io;
    const abs = pathFromRoot(b, dir_rel);
    var dir = std.Io.Dir.cwd().openDir(io, abs, .{ .iterate = true }) catch |e|
        std.debug.panic("embedDir: cannot open '{s}': {s} (run `git submodule update --init --recursive`?)", .{ abs, @errorName(e) });
    defer dir.close(io);

    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch |e| std.debug.panic("embedDir: iterate '{s}': {s}", .{ abs, @errorName(e) })) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, ext)) continue;
        names.append(b.allocator, b.dupe(entry.name)) catch @panic("OOM");
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, a: []const u8, c: []const u8) bool {
            return std.mem.lessThan(u8, a, c);
        }
    }.lt);

    var src: std.ArrayList(u8) = .empty;
    src.appendSlice(b.allocator, "pub const Entry = struct { name: []const u8, bytes: []const u8 };\n") catch @panic("OOM");
    src.appendSlice(b.allocator, "pub const entries = [_]Entry{\n") catch @panic("OOM");
    for (names.items) |fname| {
        const stem = fname[0 .. fname.len - ext.len];
        const line = b.fmt("    .{{ .name = \"{s}\", .bytes = @embedFile(\"{s}\") }},\n", .{ stem, fname });
        src.appendSlice(b.allocator, line) catch @panic("OOM");
    }
    src.appendSlice(b.allocator, "};\n") catch @panic("OOM");

    const wf = b.addWriteFiles();
    const reg_mod = b.createModule(.{ .root_source_file = wf.add(b.fmt("{s}.zig", .{registry_name}), src.items) });
    for (names.items) |fname| {
        reg_mod.addAnonymousImport(fname, .{ .root_source_file = b.path(b.pathJoin(&.{ dir_rel, fname })) });
    }
    return reg_mod;
}

// Add a `zig build test` artifact for a standalone package module. A split
// module's `test {}` blocks do NOT run via the engine test binary (importing a
// module doesn't pull its tests in), so each package is tested through its own
// root with a concrete target. `imports` wire its dependency modules (the
// target-agnostic package objects, which inherit this target). Returns the test
// module so the caller can attach extra inputs (e.g. addCatalogueJson).
fn addPkgTest(
    b: *std.Build,
    step: *std.Build.Step,
    src: []const u8,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
    imports: []const std.Build.Module.Import,
) *std.Build.Module {
    const tm = b.createModule(.{
        .root_source_file = b.path(src),
        .target = target,
        .optimize = optimize,
        .imports = imports,
    });
    step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = tm })).step);
    return tm;
}

// The NDK triple for an *-linux-android target, or null when the target isn't
// android. Drives the sysroot's arch-specific include + crt subdirs.
fn androidTriple(target: std.Build.ResolvedTarget) ?[]const u8 {
    const t = target.result;
    if (t.abi != .android and t.abi != .androideabi) return null;
    return switch (t.cpu.arch) {
        .aarch64 => "aarch64-linux-android",
        .x86_64 => "x86_64-linux-android",
        .x86 => "i686-linux-android",
        .arm, .thumb => "arm-linux-androideabi",
        else => null,
    };
}

// Generate a Zig `--libc` config for the NDK sysroot and return it as a file the
// caller pins to the android artifact via `setLibCFile`. The `asm/` arch headers
// live in the triple subdir (sys_include_dir), which a plain `--sysroot` misses.
fn ndkSysroot(b: *std.Build, ndk: []const u8) []const u8 {
    const base = b.fmt("{s}/toolchains/llvm/prebuilt", .{ndk});
    // The NDK ships one host toolchain dir. Probe the host-OS default FIRST (what
    // the NDK actually ships — e.g. darwin-x86_64 even on Apple silicon) so the
    // result is correct regardless of how accessAbsolute behaves; only fall
    // through to alternates (a future darwin-arm64 toolchain) if it's absent.
    const candidates: []const []const u8 = switch (@import("builtin").os.tag) {
        .macos => &.{ "darwin-x86_64", "darwin-arm64" },
        .windows => &.{"windows-x86_64"},
        else => &.{ "linux-x86_64", "linux-aarch64" },
    };
    for (candidates) |host| {
        const sysroot = b.fmt("{s}/{s}/sysroot", .{ base, host });
        std.Io.Dir.accessAbsolute(b.graph.io, b.fmt("{s}/usr/include", .{sysroot}), .{}) catch continue;
        return sysroot;
    }
    return b.fmt("{s}/{s}/sysroot", .{ base, candidates[0] }); // default; clear path in errors
}

fn androidLibcFile(b: *std.Build, ndk: []const u8, triple: []const u8, api: u32) std.Build.LazyPath {
    const sysroot = ndkSysroot(b, ndk);
    const content = b.fmt(
        \\include_dir={s}/usr/include
        \\sys_include_dir={s}/usr/include/{s}
        \\crt_dir={s}/usr/lib/{s}/{d}
        \\cc_dir={s}/usr/lib/{s}/{d}
        \\msvc_lib_dir=
        \\kernel32_lib_dir=
        \\darwin_sdk_dir=
        \\
    , .{ sysroot, sysroot, triple, sysroot, triple, api, sysroot, triple, api });
    return b.addWriteFiles().add(b.fmt("android-libc-{s}.txt", .{triple}), content);
}

/// Stops a build of tile57 with a Zig other than the one that
/// `.minimum_zig_version` of build.zig.zon names, which the workflows
/// install too. A project with tile57 as a package builds it with
/// the Zig of that project, so the check is for the root build alone.
fn checkZig(b: *std.Build) void {
    if (!b.isRoot()) return;
    const want = zon.minimum_zig_version;
    const have = @import("builtin").zig_version_string;
    if (!std.mem.eql(u8, have, want))
        std.process.fatal("tile57 builds with Zig {s}, and this is Zig {s}; see docs/docs/installation.md", .{ want, have });
}

pub fn build(b: *std.Build) void {
    checkZig(b);
    const requested_version = b.option([]const u8, "version", "Version the library reports (default: build.zig.zon)");
    const distribution = requested_version != null or b.graph.release_mode != .off;
    const choice = b.option(rule_mode.Engine, "rule-engine", "Rules for all outputs: zig (default), lua, compare");
    const rule_engine = rule_mode.select(distribution, choice) catch
        @panic("a distribution build uses one engine. Omit --release and -Dversion to compare both");
    const lua_rules = b.option(bool, "lua-rules", "With the Zig rules: keep the Lua rules too, for the rule trace and a folder of own rules (default: not in a distribution or for the browser)");

    // The S-101 PortrayalCatalog source (submodule, or the lazy dependency for
    // a fetched package). On the first pass of a fetch this is null — return so
    // zig downloads the package and re-runs build().
    const catalog = resolveCatalog(b) orelse return;

    const target = b.standardTargetOptions(.{});
    // Default to the fast mode: the tile57 CLI is a compute-heavy baking tool,
    // and a debug build bakes ~2.6x slower (no inlining/hoisting/vectorisation).
    // A plain `zig build` (gen-style.sh, ad-hoc bakes) gives a fast binary; pass
    // `-Doptimize=debug` (or safe) for development. zig-build-lib.sh maps the
    // CMake mode names (ReleaseFast, ...) to these names. NB: not
    // standardOptimizeOption's preferred_optimize_mode — that keeps the no-flag
    // default at debug and drops the -Doptimize option entirely.
    sysroot_opt = b.option([]const u8, "sysroot", "SDK root for the libc headers of a non-macOS Apple target");
    const optimize = b.option(std.builtin.Optimize, "optimize", "Prioritize performance, safety, or binary size") orelse .fast;

    // Cross-compiling to *-linux-android: Zig ships no bionic headers, so the C
    // deps (Lua, libtess2, nanosvg, stb) need the NDK sysroot. Pass the NDK root
    // with `-Dandroid-ndk=<path>` and this generates the Zig libc config (include
    // + arch `asm/` include + per-API crt dir) and pins it to the lib artifact
    // ONLY — a global `--libc` would break the host tools pinned to linux-musl.
    // `zig build lib -Dtarget=aarch64-linux-android -Dandroid-ndk=$ANDROID_NDK`.
    const android_ndk = b.option([]const u8, "android-ndk", "Android NDK root (enables the *-linux-android libc for the lib)");
    const android_api = b.option(u32, "android-api", "Android API level for the NDK sysroot (default 24)") orelse 24;
    const android_libc: ?std.Build.LazyPath = if (androidTriple(target)) |triple|
        (if (android_ndk) |ndk| androidLibcFile(b, ndk, triple, android_api) else null)
    else
        null;

    // Lua: POSIX feature flags on Unix; Windows lets luaconf.h auto-pick
    // LUA_USE_WINDOWS. The portray module is target-agnostic (it inherits each
    // consumer's target), but on a given host the lib + baker share this OS, so
    // gate the flag on the top-level target.
    // A program that takes the package for wasm32-wasi, such as the web
    // build of tools/symbology, gets the same C flags as the wasm engine
    // below: the sjlj lowering for Lua and libtess2, SQLite with no
    // threads, and no pic.
    const for_wasm = target.result.cpu.arch.isWasm();
    const lua_posix = target.result.os.tag != .windows and !for_wasm;

    // Foundational packages, mirroring the Go oracle's pkg layout. Pure Zig (no
    // libc/Lua) and target-agnostic: they omit target/optimize so the same module
    // objects compile under both the glibc test/lib build and the static-musl
    // baker build, inheriting each consumer's target.
    // DAG: iso8211 <- s57 <- s101; tiles (leaf) <- render <- scene.
    // The embedded catalogue JSON rides on s101 (catalogue.zig @embedFile's it).
    //
    // ISO/IEC 8211 container reader (src/iso8211/): the bottom layer, a pure
    // std-only leaf. Its own module so a consumer can decode 8211 records
    // without depending on any S-57 semantics.
    const iso8211_mod = b.addModule("iso8211", .{
        .root_source_file = b.path("src/iso8211/iso8211.zig"),
    });
    // Size and depth limits for JSON from outside the library: a pure
    // std-only leaf. s57 re-exports it for the modules built over s57.
    const jsonlimit_mod = b.addModule("jsonlimit", .{
        .root_source_file = b.path("src/jsonlimit.zig"),
    });
    // Checked float and integer conversions for values from files: a pure
    // std-only leaf. s57 and tiles re-export it for the modules above them.
    const numcast_mod = b.addModule("numcast", .{
        .root_source_file = b.path("src/numcast.zig"),
    });
    const s57_mod = b.addModule("s57", .{
        .root_source_file = b.path("src/s57/s57.zig"),
        .imports = &.{
            .{ .name = "iso8211", .module = iso8211_mod },
            .{ .name = "jsonlimit", .module = jsonlimit_mod },
            .{ .name = "numcast", .module = numcast_mod },
        },
    });
    // The writer of s57 checks object class and attribute codes against the
    // code table of the catalogue.
    s57_mod.addAnonymousImport("s57codes_json", .{ .root_source_file = b.path("vendor/s101/s57codes.json") });
    const s101_mod = b.addModule("s101", .{
        .root_source_file = b.path("src/s101/s101.zig"),
        .imports = &.{.{ .name = "s57", .module = s57_mod }},
    });
    addCatalogueJson(b, s101_mod);
    const clearance = b.addModule("clearance", .{ .root_source_file = b.path("src/clearance.zig") });
    s101_mod.addImport("clearance", clearance);

    // Tile encoding + addressing (src/tiles/): MVT + MLT encoders, gzip, the
    // PMTiles container, and web-mercator tile math. One pure leaf module
    // (mirrors the Go oracle's internal/engine/{mvt,tile,pmtiles}).
    const tiles_mod = b.addModule("tiles", .{
        .root_source_file = b.path("src/tiles/tiles.zig"),
        .imports = &.{.{ .name = "numcast", .module = numcast_mod }},
    });
    s101_mod.addImport("tiles", tiles_mod); // the window index for depth and land

    // Render engine (src/render/): the semantic Surface contract + noop
    // surface, the resolver (colors at palette, display gates), and the pixel
    // machinery (Canvas primitive seam, RasterCanvas, PNG encoder, PixelSurface).
    // One pure module; imports tiles (TilePoint alias) + style (settings model)
    // only — never s57/s101/portray. NOTE: declared before style_mod exists,
    // so that edge is attached right after style_mod below.
    const render_mod = b.addModule("render", .{
        .root_source_file = b.path("src/render/render.zig"),
        .imports = &.{.{ .name = "tiles", .module = tiles_mod }},
    });
    // The embedded label face (render/font.zig @embedFile's it; OFL 1.1 —
    // see THIRD_PARTY_LICENSES.md), without its hints and its layout tables,
    // which nothing here reads (tools/slim-font.zig).
    const slim_font = b.addExecutable(.{ .name = "slim-font", .root_module = b.createModule(.{
        .root_source_file = b.path("tools/slim-font.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    }) });
    const label_fonts = [_][2][]const u8{
        .{ "font_ttf", "Regular" }, .{ "font_ttf_bold", "Bold" }, .{ "font_ttf_italic", "Italic" },
    };
    var small_fonts: [label_fonts.len]std.Build.LazyPath = undefined;
    for (label_fonts, &small_fonts) |f, *small| {
        const run = b.addRunArtifact(slim_font);
        run.addFileArg(b.path(b.fmt("vendor/fonts/NotoSans-{s}.ttf", .{f[1]})));
        small.* = run.addOutputFileArg(b.fmt("NotoSans-{s}.ttf", .{f[1]}));
    }
    const addFont = struct {
        fn f(m: *std.Build.Module, small: []const std.Build.LazyPath) void {
            for (label_fonts, small) |font, path| m.addAnonymousImport(font[0], .{ .root_source_file = path });
        }
    }.f;
    addFont(render_mod, &small_fonts);
    addTess(b, render_mod, target, for_wasm);

    // Integer computational geometry (src/geometry/): the polygon operations +
    // the coverage-clipped best-available partition. Pure (std-only); the scene
    // engine + baker use it for the cross-band composite.
    // A worker thread with the rank of the thread that starts it.
    const rank_mod = b.addModule("rank", .{ .root_source_file = b.path("src/rank.zig") });
    const geometry_mod = b.addModule("geometry", .{ .root_source_file = b.path("src/geometry/geometry.zig") });
    geometry_mod.addImport("rank", rank_mod);
    // A zone in dispute is cut into its parts (src/s101/in_dispute.zig).
    s101_mod.addImport("geometry", geometry_mod);

    // Per-cell M_COVR coverage sidecar (src/coverage/): CellCoverage plus the
    // fromCell / encodeJson / decodeFromMetadata round-trip carried in PMTiles
    // metadata. Pure over s57 (the LonLat point type) + std.json; the baker writes
    // it and the compositor reads it.
    const coverage_mod = b.addModule("coverage", .{
        .root_source_file = b.path("src/coverage/coverage.zig"),
        .imports = &.{.{ .name = "s57", .module = s57_mod }},
    });

    // The engine error taxonomy (src/errors.zig): the error set the C ABI maps to
    // tile57_status, plus describe() for the per-call message. Pure std-only leaf.
    // The C heap with a count of what it could not give. A leaf.
    const heap_mod = b.addModule("heap", .{ .root_source_file = b.path("src/heap.zig"), .link_libc = true });
    const errors_mod = b.addModule("errors", .{ .root_source_file = b.path("src/errors.zig") });

    // The runtime tile compositor (src/compose/): serve any (z,x,y) on demand from
    // N per-cell PMTiles archives + an ownership partition. Reads baked archives
    // only — never parses S-57 or runs portrayal — so it depends solely on the
    // tile / geometry / coverage leaves (s57 rides in for the LonLat point type).
    const compose_mod = b.addModule("compose", .{
        .root_source_file = b.path("src/compose/compose.zig"),
        .imports = &.{
            .{ .name = "tiles", .module = tiles_mod },
            .{ .name = "geometry", .module = geometry_mod },
            .{ .name = "coverage", .module = coverage_mod },
            .{ .name = "s57", .module = s57_mod },
            .{ .name = "heap", .module = heap_mod },
        },
    });

    // The tile engine (src/scene/): S-57 -> tile-surface generation plus the
    // banded ENC_ROOT baker (bake_enc.zig, mirrors the Go oracle's
    // internal/engine/baker — folded in as the engine's batch driver).
    const scene_mod = b.addModule("scene", .{
        .root_source_file = b.path("src/scene/scene.zig"),
        .imports = &.{
            .{ .name = "s57", .module = s57_mod },
            .{ .name = "s101", .module = s101_mod },
            .{ .name = "tiles", .module = tiles_mod },
            .{ .name = "render", .module = render_mod },
            .{ .name = "geometry", .module = geometry_mod },
            .{ .name = "coverage", .module = coverage_mod },
        },
    });

    // The chosen engine serves both the C library and the CLI. Only
    // explicit reference builds attach the Lua runtime.
    const portray_mod = b.addModule("portray", .{
        .root_source_file = b.path("src/portray/portray.zig"),
        .link_libc = true,
        .pic = !for_wasm,
        .imports = &.{
            .{ .name = "s57", .module = s57_mod },
            .{ .name = "s101", .module = s101_mod },
            .{ .name = "rank", .module = rank_mod },
        },
    });
    portray_mod.addImport("clearance", clearance);
    const with_lua = rule_engine != .zig or (lua_rules orelse (!distribution and !for_wasm));
    addRules(b, portray_mod, rule_engine, with_lua, .{ .posix = lua_posix, .ios = target.result.os.tag == .ios, .wasm = for_wasm });
    // Only the CLI's optional cases command iterates the empty registry.
    // A Zig-only binary must not carry the reference sources.
    const rules_registry = if (!with_lua)
        b.createModule(.{ .root_source_file = b.addWriteFiles().add("no_rules.zig", "pub const entries = [_]struct { name: []const u8, bytes: []const u8 }{};\n") })
    else
        embedDir(catalog.b, "rules_registry", catalog.b.pathJoin(&.{ catalog.root, "Rules" }), ".lua");
    portray_mod.addImport("rules_registry", rules_registry);

    // MapLibre style generation (src/style/): color tables, line styles, the
    // style.json layer set (maplibre.zig), and the S-52 mariner settings model +
    // expression builders (chartstyle.zig, a Zig port of the web client's
    // s52-style.mjs builders). Consumed by the C ABI, the CLI, and the render
    // resolver's settings model. Pure + target-agnostic.
    const style_mod = b.addModule("style", .{
        .root_source_file = b.path("src/style/style.zig"),
        .imports = &.{.{ .name = "jsonlimit", .module = jsonlimit_mod }},
    });
    // The render module's settings-model edge (declared above style_mod).
    render_mod.addImport("style", style_mod);
    // The scene module's complex-linestyle XML analysis (also declared above).
    scene_mod.addImport("style", style_mod);
    scene_mod.addImport("rank", rank_mod);

    // S-101 sprite/pattern atlas builder (nanosvg + stb PNG). libc (the C libs),
    // target-less so it inherits the consumer's target (only the bake tool, which
    // already links libc for Lua). Not in pure_pkgs — the tests stay libc-free.
    const sprite_mod = b.addModule("sprite", .{
        .root_source_file = b.path("src/sprite/sprite.zig"),
        .link_libc = true,
        // render: the vector-symbol types (symbols.Symbol/SymbolStore) the
        // CatalogStore produces for the pixel path.
        .imports = &.{ .{ .name = "render", .module = render_mod }, .{ .name = "heap", .module = heap_mod } },
    });
    addSvgRaster(b, sprite_mod, for_wasm);

    // Raster charts (vendored SQLite): a chart made of pictures, read in place.
    // libc + pic like `portray`, so SQLite is encapsulated here rather than
    // spread across the lib and the baker, and the same objects link into both
    // the PIE C++ host (libtile57.a) and the static baker. Target-less so it
    // inherits the consumer's. NOT in pure_pkgs — `zig build test` stays
    // libc-free, and the `tiles` module stays pure std.
    const raster_mod = b.addModule("raster", .{
        .root_source_file = b.path("src/raster/raster.zig"),
        .link_libc = true,
        .pic = !for_wasm,
        // The RNC bake writes the same per-chart archive the ENC bake does:
        // PMTiles + PNG tiles (tiles) carrying the chart's own coverage
        // (coverage, over s57's integer lon/lat point).
        .imports = &.{
            .{ .name = "tiles", .module = tiles_mod },
            .{ .name = "coverage", .module = coverage_mod },
            .{ .name = "s57", .module = s57_mod },
        },
    });
    addSqlite(b, raster_mod, for_wasm);

    // All pure packages, imported by name into engine / libtile57.a / the baker.
    // (portray is libc, wired separately into the lib + baker only.)
    // Charts read straight out of a .zip, and the text/pictures a cell points
    // at. Both are pure std and both are needed by the engine root AND by the
    // separately-compiled chart module, so they must be modules: a relative
    // import from each would put one file in two modules.
    const zipsrc_mod = b.addModule("zipsrc", .{ .root_source_file = b.path("src/zipsrc.zig") });
    const auxfiles_mod = b.addModule("auxfiles", .{
        .root_source_file = b.path("src/auxfiles.zig"),
        .imports = &.{.{ .name = "jsonlimit", .module = jsonlimit_mod }},
    });

    const pure_pkgs = [_]std.Build.Module.Import{
        .{ .name = "zipsrc", .module = zipsrc_mod },
        .{ .name = "rank", .module = rank_mod },
        .{ .name = "auxfiles", .module = auxfiles_mod },
        .{ .name = "s57", .module = s57_mod },
        .{ .name = "s101", .module = s101_mod },
        .{ .name = "tiles", .module = tiles_mod },
        .{ .name = "scene", .module = scene_mod },
        .{ .name = "render", .module = render_mod },
        .{ .name = "style", .module = style_mod },
        .{ .name = "geometry", .module = geometry_mod },
    };

    // Full engine surface (the pure root.zig packages + the embedded-Lua `portray`
    // module) as ONE import named "engine", via bake_root.zig. Target-agnostic: it
    // inherits each consumer's target, so the static-musl baker, libtile57.a (host
    // target), and the shared bundle module below all compile it against their own
    // target over the same singleton leaf packages.
    const engine_full = b.createModule(.{
        .root_source_file = b.path("src/bake_root.zig"),
        .link_libc = true, // portray (embedded Lua) needs the C runtime
    });
    addPkgs(engine_full, &pure_pkgs);
    engine_full.addImport("portray", portray_mod);

    // The embedded S-52 colour profile. Built ONCE and shared: the C ABI imports it
    // directly (tile57_colortables_default / tile57_style_template) AND it rides on
    // catalog_embed below. A second embedDir for the same dir would create a second
    // same-named module and collide in the libtile57.a build (where both are present).
    const colorprofile_registry = embedDir(catalog.b, "colorprofile_registry", catalog.b.pathJoin(&.{ catalog.root, "ColorProfiles" }), ".xml");

    // The S-101 portrayal *assets* embedded into the binary: symbol SVGs, the palette
    // CSS, line-style + area-fill XML, and the colour profile. The bundle pipeline
    // emits colortables / sprites / patterns / style.json from these with no on-disk
    // catalogue; a --catalog / positional dir still overrides (read from disk). Shared
    // by the CLI baker AND libtile57.a (so the C ABI bake_bundle needs no catalogue).
    const catalog_embed = b.createModule(.{ .root_source_file = b.path("tools/catalog_embed.zig") });
    catalog_embed.addImport("symbols_registry", embedDir(catalog.b, "symbols_registry", catalog.b.pathJoin(&.{ catalog.root, "Symbols" }), ".svg"));
    catalog_embed.addImport("css_registry", embedDir(catalog.b, "css_registry", catalog.b.pathJoin(&.{ catalog.root, "Symbols" }), ".css"));
    catalog_embed.addImport("linestyles_registry", embedDir(catalog.b, "linestyles_registry", catalog.b.pathJoin(&.{ catalog.root, "LineStyles" }), ".xml"));
    catalog_embed.addImport("areafills_registry", embedDir(catalog.b, "areafills_registry", catalog.b.pathJoin(&.{ catalog.root, "AreaFills" }), ".xml"));
    catalog_embed.addImport("colorprofile_registry", colorprofile_registry);
    // The catalogue index: its version and its list of symbols (the sheet command).
    catalog_embed.addAnonymousImport("portrayal_catalogue_xml", .{ .root_source_file = catalog.b.path(catalog.b.pathJoin(&.{ catalog.root, "portrayal_catalogue.xml" })) });

    // The chart-bundle module: S-101 portrayal asset emission + the per-cell composite
    // (ownership partition + on-demand compositor). Target-agnostic + libc (the sprite
    // atlas builder), so the CLI baker AND libtile57.a share the SAME emitters over the
    // shared singleton packages. See src/bundle.zig.
    const bundle_mod = b.createModule(.{
        .root_source_file = b.path("src/bundle.zig"),
        .link_libc = true,
        .imports = &.{
            .{ .name = "engine", .module = engine_full },
            .{ .name = "style", .module = style_mod },
            .{ .name = "sprite", .module = sprite_mod },
            .{ .name = "catalog", .module = catalog_embed },
            .{ .name = "compose", .module = compose_mod }, // debug bake reuses LoadedCov/toPlaneCells
        },
    });

    // Pure-Zig public module (no libc). Used by the unit tests so that
    // Zig-linked test binary doesn't pull in the system crt.
    const mod = b.addModule("engine", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    addPkgs(mod, &pure_pkgs);
    addMvtFixture(b, mod); // mvt_parity_test (in the engine module) embeds it

    // Public, consumable Zig library module: `@import("tile57")` after adding this
    // package as a dependency. The curated public surface (src/tile57.zig) — the
    // full engine API (Source/bake/style), so it links libc + the Lua portrayal
    // engine like libtile57.a. (Consumers wanting only the libc-free format/encode
    // packages can import those directly.)
    const tile57_mod = b.addModule("tile57", .{
        .root_source_file = b.path("src/tile57.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    // Lua's os.clock on wasi: clock(3) is in an emulation library.
    if (for_wasm) tile57_mod.linkSystemLibrary("wasi-emulated-process-clocks", .{});
    addPkgs(tile57_mod, &pure_pkgs);
    tile57_mod.addImport("portray", portray_mod);
    tile57_mod.addImport("sprite", sprite_mod); // sprite/pattern atlas generation
    tile57_mod.addImport("coverage", coverage_mod); // per-cell coverage sidecar
    tile57_mod.addImport("compose", compose_mod); // the runtime compositor
    tile57_mod.addImport("heap", heap_mod);
    tile57_mod.addImport("errors", errors_mod); // the error taxonomy
    tile57_mod.addImport("raster", raster_mod); // raster charts (MBTiles today)
    tile57_mod.addImport("bundle", bundle_mod); // bake.assets, bake.partitionDebug, sprite.symbolRun

    // Static library (libtile57.a): C ABI + embedded Lua. Its own root so
    // the C sources / libc only land in the archive (linked by the C++ host),
    // never in a Zig-linked exe.
    const lib_mod = b.createModule(.{
        .root_source_file = b.path("src/lib_root.zig"),
        .target = target,
        .optimize = optimize,
        // iOS and visionOS: std.debug's stack-trace machinery references
        // _dyld_get_image_header_containing_address, which those libdylds do
        // not export. Strip so the panic path never pulls it in.
        .strip = target.result.os.tag == .ios or target.result.os.tag == .visionos,
        .pic = true, // links into a PIE C++ host
        .link_libc = true, // Lua needs the C runtime
    });
    addPkgs(lib_mod, &pure_pkgs);
    lib_mod.addImport("portray", portray_mod);
    lib_mod.addImport("sprite", sprite_mod); // C ABI: sprite/pattern atlas generation
    lib_mod.addImport("bundle", bundle_mod); // C ABI: portrayal-asset emitters + debug bake
    lib_mod.addImport("compose", compose_mod); // C ABI: tile57_compose_* (the runtime compositor)
    lib_mod.addImport("heap", heap_mod);
    lib_mod.addImport("coverage", coverage_mod); // the tile57 public root re-exports it
    lib_mod.addImport("errors", errors_mod); // C ABI: error taxonomy -> tile57_status
    lib_mod.addImport("raster", raster_mod); // C ABI: tile57_raster_chart_* (MBTiles)
    // The full engine surface as a NAMED import (not a root.zig file-import), so the
    // single root.zig file isn't claimed by both lib_mod and engine_full (which bundle
    // pulls in) — Zig requires each file to belong to exactly one module per artifact.
    lib_mod.addImport("engine", engine_full);
    // The S-52 colour profile (shared module, built once above) so the C ABI can
    // generate the colortables + base style template with no on-disk catalogue
    // (tile57_colortables_default / tile57_style_template).
    lib_mod.addImport("colorprofile_registry", colorprofile_registry);
    lib_mod.addImport("catalog", catalog_embed); // chart.renderView symbol/pattern store
    // The engine's own git commit, embedded so the RUNTIME can state which
    // engine a process actually linked (tile57_warmup logs it once): build
    // provenance that survives any amount of checkout / link confusion.
    // One options module, shared with the wasm engine build below.
    // The version the library reports. A release passes the tag, so no file
    // needs an edit to cut one. build.zig.zon holds the default for every
    // other build.
    const version = requested_version orelse zon.version;
    _ = std.SemanticVersion.parse(version) catch @panic("-Dversion is not a semantic version");
    const buildinfo_mod = blk: {
        const buildinfo = b.addOptions();
        buildinfo.addOption([]const u8, "commit", ownCommit(b));
        // NUL-terminated, so tile57_version() returns the pointer straight to C.
        buildinfo.addOption([:0]const u8, "version", b.allocator.dupeSentinel(u8, version, 0) catch @panic("OOM"));
        break :blk buildinfo.createModule();
    };
    lib_mod.addImport("buildinfo", buildinfo_mod);
    tile57_mod.addImport("buildinfo", buildinfo_mod); // tile57.version
    // chart.zig draws views with the embedded catalogue: without this
    // import, a Zig consumer that calls Chart.renderView does not compile.
    tile57_mod.addImport("catalog", catalog_embed);
    const shared_lib = b.option(bool, "shared", "Build libtile57 as a shared library (default: static archive)") orelse false;
    const lib = b.addLibrary(.{ .name = "tile57", .linkage = if (shared_lib) .dynamic else .static, .root_module = lib_mod });
    // Android cross-compile: point the C deps at the NDK sysroot (see -Dandroid-ndk).
    if (android_libc) |libc| lib.setLibCFile(libc);
    // The archive for zig-package consumers (lookout-core links it into its own
    // build): a named lazy path, NOT dep.artifact() — the default install step
    // installs the `tile57` CLI under the same name, and on macOS the lib
    // reaches the install step only as the repacked file below. The raw archive
    // is fine for a zig consumer; ld64/libtool consumers must still repack
    // (loose-object extract) exactly like scripts/macho-align.sh does.
    b.addNamedLazyPath("libtile57_a", lib.getEmittedBin());
    // Bundle compiler-rt INTO the static archive. A non-Zig linker (the CGO host's gcc/clang,
    // `go test`) has no access to Zig's compiler-rt, so builtins the code references — e.g.
    // `roundq` (f128 @round, pulled in by std.json's number→int coercion in coverage decode) —
    // would be undefined at link time. Static libs default to NOT bundling it; force it on so
    // libtile57.a is self-contained for C consumers.
    lib.bundle_compiler_rt = true;
    // `zig build lib` installs only libtile57.a for the resolved target. The
    // default install also builds the host-only bake CLI (which force-links
    // static musl and so can't cross-compile); an embedder cross-building the
    // library for another platform — e.g. a Qt6 viewer for the reMarkable
    // tablet (arm-linux-gnueabihf / aarch64-linux-gnu) — uses this step to get
    // just the archive without the CLI.
    const lib_only_step = b.step("lib", "Build only libtile57.a for the target");
    if (target.result.os.tag == .macos and !shared_lib) {
        // Apple's ld64 rejects 64-bit mach-o archive members whose offsets aren't
        // 8-byte aligned, and Zig's archiver doesn't align them — so the raw
        // `zig build` archive fails to link into the CGO host ("... not 8-byte
        // aligned"). Re-pack it here, as part of the build, so a plain `zig build`
        // or `zig build lib` alone emits an ld64-compatible libtile57.a (no
        // wrapper needed): scripts/macho-align.sh partial-links every member into
        // one relocatable object and re-wraps it with Apple's libtool. See the
        // script for why.
        const repack = b.addSystemCommand(&.{pathFromRoot(b, "scripts/macho-align.sh")});
        repack.setEnvironmentVariable("ZIG", b.graph.zig_exe); // `zig ar` need not be on PATH
        repack.addFileArg(lib.getEmittedBin());
        const aligned = repack.addOutputFileArg("libtile57.a");
        const install_aligned = b.addInstallLibFile(aligned, "libtile57.a");
        b.getInstallStep().dependOn(&install_aligned.step);
        lib_only_step.dependOn(&install_aligned.step);
    } else {
        b.installArtifact(lib);
        lib_only_step.dependOn(&b.addInstallArtifact(lib, .{}).step);
    }

    // The DLL for Windows: `zig build lib -Dshared=true -Dtarget=x86_64-windows-gnu`
    // installs bin/tile57.dll and its import library lib/tile57.lib. `dll-test`
    // checks that the DLL exports the functions of include/tile57.h and no other
    // name (tools/dll/exports.zig), on any host. On a Windows host of the same
    // CPU it also draws a chart with the DLL from a C program (tools/dll/draw.c).
    const dll_test_step = b.step("dll-test", "With -Dshared=true and a Windows target: check the exports of tile57.dll, and draw with it from C on Windows");
    if (target.result.os.tag == .windows and shared_lib) {
        const host = b.graph.host;
        const exports_exe = b.addExecutable(.{ .name = "dll-exports", .root_module = b.createModule(.{
            .root_source_file = b.path("tools/dll/exports.zig"),
            .target = host,
            .optimize = .Debug,
        }) });
        const check_exports = b.addRunArtifact(exports_exe);
        check_exports.addFileArg(lib.getEmittedBin());
        check_exports.addFileArg(b.path("include/tile57.h"));
        check_exports.expectExitCode(0);
        dll_test_step.dependOn(&check_exports.step);
        const draw = b.addExecutable(.{ .name = "dll-draw", .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }) });
        draw.root_module.addCSourceFile(.{ .file = b.path("tools/dll/draw.c") });
        draw.root_module.addIncludePath(b.path("include"));
        draw.root_module.linkLibrary(lib);
        if (host.result.os.tag == .windows and host.result.cpu.arch == target.result.cpu.arch) {
            const run_draw = b.addRunArtifact(draw);
            run_draw.addFileArg(b.path("bindings/go/testdata/US5MD1MC.000"));
            _ = run_draw.addOutputFileArg("draw.png");
            run_draw.expectExitCode(0);
            dll_test_step.dependOn(&run_draw.step);
        } else {
            dll_test_step.dependOn(&draw.step);
        }
    } else {
        dll_test_step.dependOn(&b.addFail("dll-test needs -Dshared=true and a Windows target, such as -Dtarget=x86_64-windows-gnu").step);
    }

    // The offline baker / inspector CLI. It runs the embedded-Lua S-101 portrayal
    // so baked tiles get full S-101 styling (not the classify() fallback), so —
    // unlike the unit tests — its engine module is bake_root.zig (root.zig +
    // portray.zig) and it links libc + the vendored Lua / shim C sources, exactly
    // like libtile57.a. root.zig stays pure for the test build.
    // On a glibc Linux host, link the baker against Zig's own static musl rather
    // than the system libc. Zig's self-hosted ELF linker can't link a modern
    // glibc's crt1.o (it carries an .sframe section with R_X86_64_PC64
    // relocations the linker rejects), and forcing LLD segfaults the compiler.
    // musl ships with Zig and links cleanly into a self-contained static binary.
    // Other hosts (e.g. macOS Mach-O) keep the requested target; the library and
    // unit tests are unaffected (libtile57.a is linked by clang++ in the C++
    // host, and the tests are pure Zig with no libc).
    // The chart layer (src/chart.zig) as a module for the CLI: streaming
    // ENC_ROOT open + band-quilted view rendering (`tile57 png|pdf <ENC_ROOT>`).
    // The lib compiles the same file relatively (capi/tile57 roots); this is a
    // separate compilation for the separate binary.
    const chart_mod = b.createModule(.{
        .root_source_file = b.path("src/chart.zig"),
        .link_libc = true, // portray (embedded Lua)
        .imports = &.{
            .{ .name = "s57", .module = s57_mod },
            .{ .name = "s101", .module = s101_mod },
            .{ .name = "tiles", .module = tiles_mod },
            .{ .name = "scene", .module = scene_mod },
            .{ .name = "render", .module = render_mod },
            .{ .name = "portray", .module = portray_mod },
            .{ .name = "sprite", .module = sprite_mod },
            .{ .name = "catalog", .module = catalog_embed },
            .{ .name = "zipsrc", .module = zipsrc_mod },
            .{ .name = "rank", .module = rank_mod },
            .{ .name = "auxfiles", .module = auxfiles_mod },
        },
    });
    chart_mod.addImport("errors", errors_mod); // the text of an open that failed
    chart_mod.addImport("style", style_mod); // linestyle XML analysis
    chart_mod.addImport("coverage", coverage_mod); // embedded-coverage attach on PMTiles opens
    chart_mod.addImport("compose", compose_mod); // compose-backed view renders
    chart_mod.addImport("heap", heap_mod);
    chart_mod.addImport("raster", raster_mod); // the inventory reads picture charts

    const bake_target = if (target.result.os.tag == .linux and target.result.abi != .musl)
        b.resolveTargetQuery(.{ .cpu_arch = target.result.cpu.arch, .os_tag = .linux, .abi = .musl })
    else
        target;

    const bake_mod = b.createModule(.{
        .root_source_file = b.path("tools/main.zig"),
        .target = bake_target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "engine", .module = engine_full },
            .{ .name = "style", .module = style_mod },
            .{ .name = "sprite", .module = sprite_mod },
            .{ .name = "catalog", .module = catalog_embed },
            .{ .name = "bundle", .module = bundle_mod },
            .{ .name = "compose", .module = compose_mod }, // compose-tile CLI
            .{ .name = "rules_registry", .module = rules_registry }, // cases ground reads the rules
            .{ .name = "geometry", .module = geometry_mod }, // compose-tile --scan reads the boolean diagnostics
            .{ .name = "render", .module = render_mod }, // renderpng pixel path
            .{ .name = "chart", .module = chart_mod }, // ENC_ROOT view renders
            .{ .name = "raster", .module = raster_mod }, // `raster info`
            .{ .name = "errors", .module = errors_mod }, // the text of an open that failed
            .{ .name = "buildinfo", .module = buildinfo_mod }, // the VERSION banner
        },
    });
    const bake = b.addExecutable(.{ .name = "tile57", .root_module = bake_mod });
    b.installArtifact(bake);

    const run_bake = b.addRunArtifact(bake);
    run_bake.addPassthruArgs();
    b.step("run", "Run the bake CLI").dependOn(&run_bake.step);

    // The real-data sweep driver: `zig build realcheck -- <kind> <path>...`.
    // The data paths come only from these arguments.
    const run_realcheck = b.addRunArtifact(bake);
    run_realcheck.addArg("realcheck");
    run_realcheck.addPassthruArgs();
    b.step("realcheck", "Decode real archives, KAP sheets, or MBTiles files, one line each").dependOn(&run_realcheck.step);

    // S-57 -> S-101 portrayal attribute-coverage check (conformance recon; see
    // conformance-testability plan). Pure std, no engine imports — it just
    // reads vendor/s101/*.json + the vendored Lua rules from disk at run time.
    // Runs from the repo root (build cwd), so its default relative paths resolve.
    const cov = b.addExecutable(.{
        .name = "s101-coverage",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/s101_coverage.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_cov = b.addRunArtifact(cov);
    run_cov.addPassthruArgs();
    b.step("s101-coverage", "Scan S-101 portrayal rules and check adapter attribute coverage").dependOn(&run_cov.step);

    // ---- JS/wasm style engine (bindings/) -----------------------------------
    //
    // A tiny entry point that compiles `chartstyle.buildStyle` to wasm so a
    // front-end can turn S-52 mariner settings into a MapLibre style.json fully
    // client-side. The MapLibre template + S-52 colortables are @embedFile'd (as
    // anonymous imports, mirroring addCatalogueJson) so the wasm needs no file
    // inputs. The shared settings parser is reused by the native parity oracle so
    // the two backends can't drift. All additive — a plain `zig build` / `zig
    // build test` is unaffected; `zig build wasm` builds the wasm.
    const style_settings_mod = b.addModule("style_settings", .{
        .root_source_file = b.path("bindings/shared/settings.zig"),
        .imports = &.{.{ .name = "style", .module = style_mod }},
    });

    // Attach the embedded template + colortables to a bindings consumer module.
    const addStyleAssets = struct {
        fn f(bb: *std.Build, m: *std.Build.Module) void {
            m.addAnonymousImport("template_json", .{ .root_source_file = bb.path("bindings/js/assets/template.json") });
            m.addAnonymousImport("colortables_json", .{ .root_source_file = bb.path("bindings/js/assets/colortables.json") });
        }
    }.f;

    const wasm_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const wasm_mod = b.createModule(.{
        .root_source_file = b.path("bindings/js/style_wasm.zig"),
        .target = wasm_target,
        .optimize = .small, // smallest wasm; this isn't a hot path
        .imports = &.{
            .{ .name = "style", .module = style_mod },
            .{ .name = "settings", .module = style_settings_mod },
        },
    });
    addStyleAssets(b, wasm_mod);
    const wasm = b.addExecutable(.{ .name = "style-engine", .root_module = wasm_mod });
    wasm.entry = .disabled; // reactor-style: no _start, just the exported fns
    wasm.rdynamic = true; // export the `export fn`s into the wasm export table
    const wasm_step = b.step("wasm", "Build the wasm style engine (bindings/)");
    wasm_step.dependOn(&b.addInstallArtifact(wasm, .{}).step);

    // ---- Full-engine wasm (wasm32-wasi reactor) -----------------------------
    //
    // The complete C ABI — bake, chart, compose, style, raster — as ONE wasm
    // module (`zig build wasm-engine`), so a browser chartplotter can bake
    // charts and serve tiles with no server. wasm32-wasi-musl: the C deps
    // (Lua, SQLite, libtess2, nanosvg/stb) need a libc, and Zig bundles
    // wasi-libc for this target; the JS host supplies the small WASI import
    // set. Reactor model: no _start — the host calls _initialize once, then
    // the tile57_* exports (rdynamic puts every `export fn` in the export
    // table). Single-threaded end to end: the thread users (bake_enc
    // parallelFor, the capi raster workers, the pmtiles reader lock) all gate
    // on builtin.single_threaded and run serial here.
    //
    // portray, raster, and render get their own module instances: their C
    // flags differ on wasm (Lua and libtess2 need the sjlj lowering, SQLite
    // drops to THREADSAFE=0), and the native portray/raster carry pic=true,
    // which wasm must not. scene + sprite fork only to point at the wasm
    // render. The pure packages and the embedded registries are the SAME
    // singletons the native artifacts use.
    const wasi_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .wasi, .abi = .musl });
    const portray_wasm = b.createModule(.{
        .root_source_file = b.path("src/portray/portray.zig"),
        .link_libc = true,
        .imports = &.{
            .{ .name = "s57", .module = s57_mod },
            .{ .name = "s101", .module = s101_mod },
            .{ .name = "rank", .module = rank_mod },
        },
    });
    portray_wasm.addImport("clearance", clearance);
    addRules(b, portray_wasm, rule_engine, rule_engine != .zig or (lua_rules orelse false), .{ .wasm = true });
    portray_wasm.addImport("rules_registry", rules_registry);

    const raster_wasm = b.createModule(.{
        .root_source_file = b.path("src/raster/raster.zig"),
        .link_libc = true,
        .imports = &.{
            .{ .name = "tiles", .module = tiles_mod },
            .{ .name = "coverage", .module = coverage_mod },
            .{ .name = "s57", .module = s57_mod },
        },
    });
    addSqlite(b, raster_wasm, true);

    const render_wasm = b.createModule(.{
        .root_source_file = b.path("src/render/render.zig"),
        .imports = &.{
            .{ .name = "tiles", .module = tiles_mod },
            .{ .name = "style", .module = style_mod },
        },
    });
    addFont(render_wasm, &small_fonts);
    addTess(b, render_wasm, wasm_target, true);

    const scene_wasm = b.createModule(.{
        .root_source_file = b.path("src/scene/scene.zig"),
        .imports = &.{
            .{ .name = "s57", .module = s57_mod },
            .{ .name = "s101", .module = s101_mod },
            .{ .name = "tiles", .module = tiles_mod },
            .{ .name = "render", .module = render_wasm },
            .{ .name = "geometry", .module = geometry_mod },
            .{ .name = "coverage", .module = coverage_mod },
            .{ .name = "style", .module = style_mod },
        },
    });
    scene_wasm.addImport("rank", rank_mod);

    const sprite_wasm = b.createModule(.{
        .root_source_file = b.path("src/sprite/sprite.zig"),
        .link_libc = true,
        .imports = &.{ .{ .name = "render", .module = render_wasm }, .{ .name = "heap", .module = heap_mod } },
    });
    addSvgRaster(b, sprite_wasm, true);

    // pure_pkgs with the render/scene edges swapped to the wasm instances.
    const pure_pkgs_wasm = [_]std.Build.Module.Import{
        .{ .name = "zipsrc", .module = zipsrc_mod },
        .{ .name = "rank", .module = rank_mod },
        .{ .name = "auxfiles", .module = auxfiles_mod },
        .{ .name = "s57", .module = s57_mod },
        .{ .name = "s101", .module = s101_mod },
        .{ .name = "tiles", .module = tiles_mod },
        .{ .name = "scene", .module = scene_wasm },
        .{ .name = "render", .module = render_wasm },
        .{ .name = "style", .module = style_mod },
        .{ .name = "geometry", .module = geometry_mod },
    };

    const engine_full_wasm = b.createModule(.{
        .root_source_file = b.path("src/bake_root.zig"),
        .link_libc = true,
    });
    addPkgs(engine_full_wasm, &pure_pkgs_wasm);
    engine_full_wasm.addImport("portray", portray_wasm);

    const bundle_wasm = b.createModule(.{
        .root_source_file = b.path("src/bundle.zig"),
        .link_libc = true,
        .imports = &.{
            .{ .name = "engine", .module = engine_full_wasm },
            .{ .name = "style", .module = style_mod },
            .{ .name = "sprite", .module = sprite_wasm },
            .{ .name = "catalog", .module = catalog_embed },
            .{ .name = "compose", .module = compose_mod },
        },
    });

    const engine_wasm_mod = b.createModule(.{
        .root_source_file = b.path("src/wasm_root.zig"),
        .target = wasi_target,
        .optimize = optimize,
        // A page loads the whole file. In a build for speed, two thirds of it are
        // notes for a debugger. A small build has none by default.
        .strip = if (optimize == .fast) true else null,
        .single_threaded = true,
        .link_libc = true,
    });
    addPkgs(engine_wasm_mod, &pure_pkgs_wasm);
    engine_wasm_mod.addImport("portray", portray_wasm);
    engine_wasm_mod.addImport("sprite", sprite_wasm);
    engine_wasm_mod.addImport("bundle", bundle_wasm);
    engine_wasm_mod.addImport("compose", compose_mod);
    engine_wasm_mod.addImport("heap", heap_mod);
    engine_wasm_mod.addImport("coverage", coverage_mod);
    engine_wasm_mod.addImport("errors", errors_mod);
    engine_wasm_mod.addImport("raster", raster_wasm);
    engine_wasm_mod.addImport("engine", engine_full_wasm);
    engine_wasm_mod.addImport("colorprofile_registry", colorprofile_registry);
    engine_wasm_mod.addImport("catalog", catalog_embed);
    engine_wasm_mod.addImport("buildinfo", buildinfo_mod);
    // Lua's os.clock: clock(3) lives in wasi-libc's emulated process-clocks
    // lib (addRules defines _WASI_EMULATED_PROCESS_CLOCKS on the Lua objects).
    if (rule_engine != .zig) engine_wasm_mod.linkSystemLibrary("wasi-emulated-process-clocks", .{});

    const engine_wasm = b.addExecutable(.{ .name = "tile57-engine", .root_module = engine_wasm_mod });
    engine_wasm.wasi_exec_model = .reactor;
    engine_wasm.rdynamic = true; // export the `export fn`s into the wasm export table
    // A chart render works down a deep call stack (portrayal -> scene ->
    // tessellation); the wasm default (1 MB) is not enough headroom.
    engine_wasm.stack_size = 32 * 1024 * 1024;
    const engine_wasm_step = b.step("wasm-engine", "Build the full-engine wasm reactor (bindings/)");
    engine_wasm_step.dependOn(&b.addInstallArtifact(engine_wasm, .{}).step);

    // Native parity oracle: same engine + same template/colortables/settings,
    // native target. `zig build style-parity` builds it; the parity script diffs
    // its output against the wasm/JS output.
    const parity_mod = b.createModule(.{
        .root_source_file = b.path("bindings/parity/parity.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "style", .module = style_mod },
            .{ .name = "settings", .module = style_settings_mod },
        },
    });
    addStyleAssets(b, parity_mod);
    const parity = b.addExecutable(.{ .name = "style-parity", .root_module = parity_mod });
    b.step("style-parity", "Build the native style-parity oracle (bindings/)")
        .dependOn(&b.addInstallArtifact(parity, .{}).step);

    // Tests. The engine module (root.zig) covers its own files — the relative-
    // imported gzip/pmtiles/tile/scene/bake_enc + the MVT parity test. Each
    // standalone package is tested through its own root (addPkgTest), since a
    // module import does NOT pull another module's `test {}` blocks in.
    // The Zig examples of the reference (docs/reference/c-*.tcl).
    // tools/ref-coverage.tcl writes them as one test file, and runs
    // `zig build ref-zig -Dref-zig=FILE`. The test compiles each example,
    // and prints the error set of each Zig function of the entries.
    if (b.option([]const u8, "ref-zig", "Zig file of the reference examples (tools/ref-coverage.tcl)")) |ref_zig| {
        const ref_mod = b.createModule(.{
            .root_source_file = .{ .cwd_relative = ref_zig },
            .target = target,
            .optimize = .Debug,
            .link_libc = true,
        });
        ref_mod.addImport("tile57", tile57_mod);
        // LLD: the linker of Zig does not take the .sframe of a host crt1.o.
        // LLD cannot link Mach-O, so macOS keeps the default linker.
        const ref_test = b.addTest(.{ .root_module = ref_mod, .use_llvm = true, .use_lld = if (target.result.os.tag == .macos) null else true });
        const ref_run = b.addRunArtifact(ref_test);
        // A run from the cache prints nothing, and the tool needs the sets.
        ref_run.has_side_effects = true;
        b.step("ref-zig", "Compile the Zig examples of the reference, and print the error sets")
            .dependOn(&ref_run.step);
    }

    // The spec cases on tile57, in the ztcl interpreter. The cases are in the
    // spec suite, a repository of its own: the runner finds it with --suite
    // DIR, TILE57_SPEC_SUITE, or ./spec-suite, and with none it prints one
    // line and exits with 0. The runner is a package of its own
    // (tools/spec/), so that only this step fetches and builds ztcl: this
    // build never names the dependency. The child build shares the cache of
    // this build.
    {
        const spec = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "run", "--release=safe" });
        spec.setCwd(b.path("tools/spec"));
        // The packages of the child go to zig-pkg/ at the repo root, beside
        // the packages of this build, and outside tools/ (zig fmt --check).
        // The path is relative: the package fetch takes no absolute one.
        spec.setEnvironmentVariable("ZIG_LOCAL_PKG_DIR", "../../zig-pkg");
        spec.addArg("--cache-dir");
        spec.addDirectoryArg(std.Build.LazyPath.cache_root);
        // -Dspec-maplibre builds the MapLibre adapter of the runner. Only
        // then does the child build fetch charttable.
        if (b.option(bool, "spec-maplibre", "Build the MapLibre adapter of the spec runner (fetches charttable)") orelse false)
            spec.addArg("-Dmaplibre=true");
        spec.addArg("--");
        spec.addPassthruArgs();
        spec.has_side_effects = true;
        b.step("spec", "Run the spec cases of a spec suite: zig build spec -- [--suite DIR] [--cells DIR]... [FILE|DIR]... [--json]").dependOn(&spec.step);
    }

    // The tests of the Tcl binding (bindings/tcl/), a package of its own for
    // the same reason as the spec runner. They read the rule trace, and only
    // the Lua rules have one.
    {
        const tcl = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "test", "--release=safe", "-Dlua-rules" });
        tcl.setCwd(b.path("bindings/tcl"));
        tcl.setEnvironmentVariable("ZIG_LOCAL_PKG_DIR", "../../zig-pkg");
        tcl.addArg("--cache-dir");
        tcl.addDirectoryArg(std.Build.LazyPath.cache_root);
        tcl.has_side_effects = true;
        b.step("test-tcl", "Run the tests of the Tcl binding (bindings/tcl)").dependOn(&tcl.step);

        const run = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "run", "--release=safe", "-Dlua-rules" });
        run.setCwd(b.path("bindings/tcl"));
        run.setEnvironmentVariable("ZIG_LOCAL_PKG_DIR", "../../zig-pkg");
        run.addArg("--cache-dir");
        run.addDirectoryArg(std.Build.LazyPath.cache_root);
        run.addArg("--");
        run.addPassthruArgs();
        run.has_side_effects = true;
        b.step("tcl", "Run a Tcl script with the tile57:: commands: zig build tcl -- SCRIPT.tcl [ARGUMENT]...").dependOn(&run.step);
    }

    // The symbology view (tools/symbology/), a ztk app. It is a package of
    // its own, so that only this step fetches and builds ztk: this build
    // never names the dependency. The child build shares the cache of this
    // build.
    {
        const sym = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "run", "--release=safe" });
        sym.setCwd(b.path("tools/symbology"));
        // The packages of the child go to zig-pkg/ at the repo root, as for
        // the spec runner.
        sym.setEnvironmentVariable("ZIG_LOCAL_PKG_DIR", "../../zig-pkg");
        sym.addArg("--cache-dir");
        sym.addDirectoryArg(std.Build.LazyPath.cache_root);
        // -Dsymbology-headless builds ztk with the headless backend only,
        // for a machine with no GUI library.
        if (b.option(bool, "symbology-headless", "Build the symbology view with the headless backend of ztk only") orelse false)
            sym.addArg("-Dheadless=true");
        sym.addArg("--");
        sym.addPassthruArgs();
        sym.has_side_effects = true;
        b.step("symbology", "Run the symbology view: zig build symbology -- [--headless] [ARGS]").dependOn(&sym.step);
    }

    // The tests of the symbology view: one program, and one process for each
    // test file, side by side (tools/symbology/test/all.tcl). The program
    // reads the Tcl files from the disk, so only a change of Zig builds it.
    // tools/zig-retry.tcl builds one more time when the compiler crashes.
    // The check of main tests the program as people get it. A land takes the
    // Debug build (-Dsymbology-debug): it compiles three times faster, its
    // tests run four times slower, and the sum is a third less. It also
    // stops at a read of freed memory that a release build does not see.
    {
        const quick = b.option(bool, "symbology-debug", "Run symbology-test on a Debug build") orelse false;
        const make = b.addSystemCommand(&.{ "tclsh", "../zig-retry.tcl", b.graph.zig_exe, "build", "install", "-Ddev=true", "-Dheadless=true" });
        if (!quick) make.addArg("--release=safe");
        make.setCwd(b.path("tools/symbology"));
        make.setEnvironmentVariable("ZIG_LOCAL_PKG_DIR", "../../zig-pkg");
        make.addArg("--cache-dir");
        make.addDirectoryArg(std.Build.LazyPath.cache_root);
        make.addArgs(&.{ "--prefix", "../../zig-out/symbology-test" });
        make.has_side_effects = true;
        const retry = b.addSystemCommand(&.{ "tclsh", "tools/test/zig-retry.tcl" });
        retry.setCwd(b.path("."));
        retry.expectExitCode(0);
        const all = b.addSystemCommand(&.{ "tclsh", "tools/symbology/test/all.tcl", "zig-out/symbology-test/bin/tile57-symbology" });
        all.setCwd(b.path("."));
        all.step.dependOn(&make.step);
        all.has_side_effects = true;
        all.step.dependOn(&retry.step);
        // The tests in Zig: the load of a chart of NOAA, with no network.
        const host = b.addSystemCommand(&.{ "tclsh", "../zig-retry.tcl", b.graph.zig_exe, "build", "test", "-Ddev=true", "-Dheadless=true" });
        if (!quick) host.addArg("--release=safe");
        host.setCwd(b.path("tools/symbology"));
        host.setEnvironmentVariable("ZIG_LOCAL_PKG_DIR", "../../zig-pkg");
        host.addArg("--cache-dir");
        host.addDirectoryArg(std.Build.LazyPath.cache_root);
        host.has_side_effects = true;
        host.step.dependOn(&make.step);
        all.step.dependOn(&host.step);
        b.step("symbology-test", "Run each test file of the symbology view, side by side").dependOn(&all.step);
    }

    // The symbology view for a browser, from the same package: the web
    // build of ztk with the tile57:: commands inside. Only this step and
    // `symbology` fetch ztk.
    {
        const web = b.addSystemCommand(&.{ "tclsh", "../zig-retry.tcl", b.graph.zig_exe, "build", "web", "--release=safe" });
        web.setCwd(b.path("tools/symbology"));
        web.setEnvironmentVariable("ZIG_LOCAL_PKG_DIR", "../../zig-pkg");
        web.addArg("--cache-dir");
        web.addDirectoryArg(std.Build.LazyPath.cache_root);
        web.addArg("--prefix");
        web.addDirectoryArg(.{ .relative = .{ .base = .install_prefix } });
        // A ztk checkout in place of the pinned ztk, to test a change of
        // ztk with this app.
        if (b.option([]const u8, "symbology-ztk", "A ztk checkout for symbology-web, in place of the pinned ztk")) |dir|
            web.addArg(b.fmt("--fork={s}", .{dir}));
        web.has_side_effects = true;
        b.step("symbology-web", "Build the symbology view for a browser into zig-out/symbology-web").dependOn(&web.step);
    }

    const test_step = b.step("test", "Run unit tests");
    _ = addPkgTest(b, test_step, "src/portray/mode.zig", target, optimize, &.{});
    _ = addPkgTest(b, test_step, "src/clearance.zig", target, optimize, &.{});
    _ = addPkgTest(b, test_step, "src/portray/native.zig", target, optimize, &.{
        .{ .name = "clearance", .module = clearance },
    });
    const views = b.step("test-live", "Check the source view and archive on the same charts");
    test_step.dependOn(views);
    for ([_][]const u8{ "src/live/verification_test.zig", "src/live/tiles_test.zig" }) |path| {
        const verification = addPkgTest(b, views, path, target, optimize, &.{
            .{ .name = "tile57", .module = tile57_mod },
            .{ .name = "zipsrc", .module = zipsrc_mod },
        });
        verification.link_libc = true;
    }
    // The counter uses only the drawing callbacks. Linking the Lua shim
    // here would require the host exports of an unused portrayal module.
    _ = addPkgTest(b, views, "tools/live/calls.zig", target, optimize, &.{
        .{ .name = "render", .module = render_mod },
    });
    for ([_][]const u8{ "src/portray/emissions.zig", "src/live/frame.zig" }) |path|
        _ = addPkgTest(b, views, path, target, optimize, &.{});
    for ([_]struct { step: []const u8, src: []const u8, help: []const u8 }{
        .{ .step = "verify-view", .src = "tools/live/verify.zig", .help = "Build the single view benchmark" },
        .{ .step = "prepare-cell", .src = "tools/live/prepare.zig", .help = "Build the S-57 preparation and verification tool" },
    }) |tool| {
        const exe = b.addExecutable(.{
            .name = b.fmt("tile57-{s}", .{tool.step}),
            .root_module = b.createModule(.{
                .root_source_file = b.path(tool.src),
                .target = target,
                .optimize = optimize,
                .link_libc = true,
                .imports = &.{
                    .{ .name = "tile57", .module = tile57_mod },
                    .{ .name = "render", .module = render_mod },
                },
            }),
        });
        const step = b.step(tool.step, tool.help);
        step.dependOn(&b.addInstallArtifact(exe, .{}).step);
    }
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = mod })).step);
    // The small label fonts draw each letter as the whole ones do.
    const slim_test = b.createModule(.{
        .root_source_file = b.path("tools/slim-font.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "render", .module = render_mod }},
    });
    for ([_][2][]const u8{ .{ "whole_regular", "Regular" }, .{ "whole_bold", "Bold" }, .{ "whole_italic", "Italic" } }) |f|
        slim_test.addAnonymousImport(f[0], .{ .root_source_file = b.path(b.fmt("vendor/fonts/NotoSans-{s}.ttf", .{f[1]})) });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = slim_test })).step);
    // The CLI's own tests. Only the executable references tools/*.zig, and an
    // executable does not collect tests, so this step runs them.
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = bake_mod })).step);
    // A wrong command line ends with the status 2, so that a script sees
    // it, and its message is on stderr. Help and the version end with 0
    // and are on stdout, with no line on stderr, so that a pipe gets them.
    for ([_]struct { []const []const u8, u8, []const u8 }{
        .{ &.{"nosuch"}, 2, "error: unknown command" },
        .{ &.{"bake"}, 2, "error: missing" },
        .{ &.{ "bake", "x.000", "-j" }, 2, "error: missing value for -j" },
        .{ &.{"png"}, 2, "usage: tile57 png" },
        // An input that does not open is named, and the status is 1.
        .{ &.{ "bake", "no-such-folder", "-o", "no-such-out" }, 1, "error: no-such-folder: file not found" },
        .{ &.{"help"}, 0, "usage:" },
        .{ &.{}, 0, "usage:" },
        .{ &.{"version"}, 0, "tile57 " },
    }) |c| {
        const run = b.addRunArtifact(bake);
        run.addArgs(c[0]);
        run.expectExitCode(c[1]);
        if (c[1] == 0) {
            run.expectStdOutMatch(c[2]);
            run.expectStdErrEqual("");
        } else run.expectStdErrMatch(c[2]);
        test_step.dependOn(&run.step);
    }
    // The sprite module (SDF glyph atlas lives here): needs the C glue
    // (stb_truetype/nanosvg) + libc + render.
    const sprite_test = addPkgTest(b, test_step, "src/sprite/sprite.zig", target, optimize, &.{
        .{ .name = "render", .module = render_mod },
        .{ .name = "heap", .module = heap_mod },
    });
    sprite_test.link_libc = true;
    addSvgRaster(b, sprite_test, false);

    // The field of a letter against stb_truetype. The product keeps the default of the compiler, which may join a product and a
    // sum in one step on ARM. The test does not, so that both sides have the same bytes.
    const field_test = addPkgTest(b, test_step, "src/sprite/glyph_field_test.zig", target, optimize, &.{});
    addFont(field_test, &small_fonts);
    field_test.link_libc = true;
    addSysrootIncludes(b, field_test);
    field_test.addIncludePath(b.path("vendor/stb"));
    field_test.addCSourceFile(.{ .file = b.path("src/sprite/glyph_field_test.c"), .flags = &.{ "-std=gnu99", "-O2", "-ffp-contract=off", "-fno-sanitize=undefined" } });
    // The PNG encoder against stb_image_write, which only this test compiles.
    const png_test = addPkgTest(b, test_step, "src/sprite/png_test.zig", target, optimize, &.{});
    png_test.link_libc = true;
    addSysrootIncludes(b, png_test);
    png_test.addIncludePath(b.path("vendor/stb"));
    png_test.addCSourceFile(.{ .file = b.path("src/sprite/png_test.c"), .flags = &.{ "-std=gnu99", "-O2", "-fno-sanitize=undefined" } });

    _ = addPkgTest(b, test_step, "src/iso8211/iso8211.zig", target, optimize, &.{});
    // catalog.zig's cross-check against the spec's attribute list reads the
    // path from the environment through libc's getenv, as every other
    // real-file test here does. Without this the module compiles for a target
    // that links libc implicitly and fails to compile for one that does not.
    const s57_test = addPkgTest(b, test_step, "src/s57/s57.zig", target, optimize, &.{
        .{ .name = "iso8211", .module = iso8211_mod },
        .{ .name = "jsonlimit", .module = jsonlimit_mod },
        .{ .name = "numcast", .module = numcast_mod },
    });
    s57_test.link_libc = true;
    s57_test.addAnonymousImport("s57codes_json", .{ .root_source_file = b.path("vendor/s101/s57codes.json") });
    const s101_test = addPkgTest(b, test_step, "src/s101/s101.zig", target, optimize, &.{
        .{ .name = "s57", .module = s57_mod },
        .{ .name = "tiles", .module = tiles_mod },
    });
    s101_test.addImport("clearance", clearance);
    s101_test.addImport("geometry", geometry_mod);
    addCatalogueJson(b, s101_test); // catalogue.zig @embedFile's the JSON
    // pmtiles.zig's reader lock drops to raw pthread on POSIX, so this needs libc too.
    const tiles_test = addPkgTest(b, test_step, "src/tiles/tiles.zig", target, optimize, &.{
        .{ .name = "numcast", .module = numcast_mod },
    });
    _ = addPkgTest(b, test_step, "src/numcast.zig", target, optimize, &.{});
    tiles_test.link_libc = true;
    addMvtFixture(b, tiles_test); // pmtiles.zig's round-trip test embeds it
    // The raster charts link the vendored SQLite. Their real-file tests skip
    // unless TILE57_MBTILES points at a chart — community files are hundreds of
    // megabytes and cannot live in the repo.
    const raster_test = addPkgTest(b, test_step, "src/raster/raster.zig", target, optimize, &.{
        .{ .name = "tiles", .module = tiles_mod },
        .{ .name = "coverage", .module = coverage_mod },
        .{ .name = "s57", .module = s57_mod },
    });
    raster_test.link_libc = true;
    addSqlite(b, raster_test, false);
    _ = addPkgTest(b, test_step, "src/scene/scene.zig", target, optimize, &.{
        .{ .name = "rank", .module = rank_mod },
        .{ .name = "s57", .module = s57_mod },
        .{ .name = "s101", .module = s101_mod },
        .{ .name = "tiles", .module = tiles_mod },
        .{ .name = "render", .module = render_mod },
        .{ .name = "style", .module = style_mod },
        .{ .name = "geometry", .module = geometry_mod },
        .{ .name = "coverage", .module = coverage_mod },
    });
    _ = addPkgTest(b, test_step, "src/style/style.zig", target, optimize, &.{
        .{ .name = "jsonlimit", .module = jsonlimit_mod },
    });
    _ = addPkgTest(b, test_step, "src/jsonlimit.zig", target, optimize, &.{});
    // The view of `tile57 png` with no --view: a file of tools/ with tests.
    _ = addPkgTest(b, test_step, "tools/fitview.zig", target, optimize, &.{.{ .name = "buildinfo", .module = buildinfo_mod }});
    _ = addPkgTest(b, test_step, "src/errors.zig", target, optimize, &.{});
    // Charts read straight out of a .zip, and the aux files that travel with
    // them: pure over std, so each tests alone.
    _ = addPkgTest(b, test_step, "src/zipsrc.zig", target, optimize, &.{});
    // src/chart.zig holds tests no other step collects: the engine imports it
    // as a module, and a module import leaves another module's test blocks out.
    // It needs libc for portray's embedded Lua.
    addPkgTest(b, test_step, "src/chart.zig", target, optimize, &.{
        .{ .name = "errors", .module = errors_mod },
        .{ .name = "s57", .module = s57_mod },
        .{ .name = "s101", .module = s101_mod },
        .{ .name = "tiles", .module = tiles_mod },
        .{ .name = "scene", .module = scene_mod },
        .{ .name = "render", .module = render_mod },
        .{ .name = "portray", .module = portray_mod },
        .{ .name = "sprite", .module = sprite_mod },
        .{ .name = "catalog", .module = catalog_embed },
        .{ .name = "zipsrc", .module = zipsrc_mod },
        .{ .name = "rank", .module = rank_mod },
        .{ .name = "auxfiles", .module = auxfiles_mod },
        .{ .name = "style", .module = style_mod },
        .{ .name = "coverage", .module = coverage_mod },
        .{ .name = "compose", .module = compose_mod },
        .{ .name = "raster", .module = raster_mod },
        .{ .name = "heap", .module = heap_mod },
    }).link_libc = true;
    addPkgTest(b, test_step, "src/heap.zig", target, optimize, &.{}).link_libc = true;
    _ = addPkgTest(b, test_step, "src/auxfiles.zig", target, optimize, &.{
        .{ .name = "jsonlimit", .module = jsonlimit_mod },
    });
    // Geometry core for the cross-band composition. No longer std-only: plane.zig
    // reads its partition tuning/stats valves via std.c.getenv, so the test binary
    // needs libc for the same reason compose's does, below.
    // The rank of a worker thread.
    addPkgTest(b, test_step, "src/rank.zig", target, optimize, &.{}).link_libc = true;
    addPkgTest(b, test_step, "src/geometry/geometry.zig", target, optimize, &.{.{ .name = "rank", .module = rank_mod }}).link_libc = true;
    // The runtime compositor + its clip core: pure over tiles + geometry + coverage.
    // Its own step for fast iteration, and part of the main suite.
    const compose_deps = [_]std.Build.Module.Import{
        .{ .name = "tiles", .module = tiles_mod },
        .{ .name = "geometry", .module = geometry_mod },
        .{ .name = "coverage", .module = coverage_mod },
        .{ .name = "s57", .module = s57_mod },
        .{ .name = "heap", .module = heap_mod },
    };
    const compose_step = b.step("compose-test", "Run the runtime compositor + clip-core tests");
    // compose.zig reads two debug-valve env vars via std.c.getenv, so the test
    // binaries need libc (the shipped lib already links it; addPkgTest omits it).
    addPkgTest(b, compose_step, "src/compose/compose.zig", target, optimize, &compose_deps).link_libc = true;
    addPkgTest(b, test_step, "src/compose/compose.zig", target, optimize, &compose_deps).link_libc = true;

    // The chart-bundle module hosts the per-cell composite (composeTile / ComposeSource). Its full
    // dep set (engine + assets/sprite/catalog) needs libc, so create the test module directly
    // rather than via addPkgTest (which omits link_libc).
    const bundle_test_mod = b.createModule(.{
        .root_source_file = b.path("src/bundle.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "engine", .module = engine_full },
            .{ .name = "style", .module = style_mod },
            .{ .name = "sprite", .module = sprite_mod },
            .{ .name = "catalog", .module = catalog_embed },
        },
    });
    // The C ABI through the static library, as a C host calls it: the test
    // links libtile57.a and takes its types from include/tile57.h.
    {
        const abi_c = b.addTranslateC(.{
            .root_source_file = b.path("include/tile57.h"),
            .target = target,
            .optimize = optimize,
        });
        const abi_mod = b.createModule(.{
            .root_source_file = b.path("src/capi_abi_test.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        abi_mod.addImport("c", abi_c.createModule());
        abi_mod.addImport("s101", s101_mod); // its made-up test charts
        abi_mod.addAnonymousImport("font_ttf", .{ .root_source_file = small_fonts[0] });
        abi_mod.addAnonymousImport("template_json", .{ .root_source_file = b.path("bindings/js/assets/template.json") });
        abi_mod.addAnonymousImport("colortables_json", .{ .root_source_file = b.path("bindings/js/assets/colortables.json") });
        abi_mod.linkLibrary(lib);
        // The library names a chart with a missing update on stderr, and
        // these tests make such charts. TILE57_QUIET keeps the run of a
        // passing test silent.
        const abi_run = b.addRunArtifact(b.addTest(.{ .root_module = abi_mod }));
        abi_run.setEnvironmentVariable("TILE57_QUIET", "1");
        test_step.dependOn(&abi_run.step);
    }
    // A process whose first call opens a compositor. The other tests bake a
    // chart first, and a bake fills the tables of the process. So the command
    // line bakes the chart of this test, and the test has a process of its own.
    {
        const baked = b.addRunArtifact(bake);
        baked.addArg("bake");
        baked.addFileArg(b.path("bindings/go/testdata/US5MD1MC.000"));
        baked.addArg("-o");
        const charts = baked.addOutputDirectoryArg("compose-first");
        // The bake says what it does, and the lander refuses a test step that writes.
        _ = baked.captureStdErr(.{});
        const first_mod = b.createModule(.{
            .root_source_file = b.path("src/compose_first_test.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        const first_c = b.addTranslateC(.{
            .root_source_file = b.path("include/tile57.h"),
            .target = target,
            .optimize = optimize,
        });
        first_mod.addImport("c", first_c.createModule());
        first_mod.linkLibrary(lib);
        const first_run = b.addRunArtifact(b.addTest(.{ .root_module = first_mod }));
        first_run.setEnvironmentVariable("TILE57_QUIET", "1");
        first_run.setCwd(charts); // the test opens the tree of its folder
        const first_step = b.step("compose-first-test", "Test a process whose first call opens a compositor");
        first_step.dependOn(&first_run.step);
        test_step.dependOn(&first_run.step);
    }
    // The public Zig API as a Zig host calls it (src/api_test.zig).
    {
        const api_mod = b.createModule(.{
            .root_source_file = b.path("src/api_test.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        api_mod.addImport("tile57", tile57_mod);
        api_mod.addImport("portray", portray_mod);
        api_mod.addImport("zipsrc", zipsrc_mod);
        api_mod.addImport("rank", rank_mod);
        api_mod.addImport("auxfiles", auxfiles_mod);
        // An import, so that a change of the page runs the test again.
        api_mod.addAnonymousImport("tile_schema_md", .{ .root_source_file = b.path("docs/docs/tile-schema.md") });
        // LLD: the linker of Zig does not take the .sframe of a host crt1.o.
        // LLD cannot link Mach-O, so macOS keeps the default linker.
        // One test takes two minutes this way, and the whole suite takes ten.
        const filter = b.option([]const u8, "test-filter", "Run only the tests of test-api whose name has this text");
        const api_test = b.addRunArtifact(b.addTest(.{
            .root_module = api_mod,
            .use_llvm = true,
            .use_lld = if (target.result.os.tag == .macos) null else true,
            .filters = if (filter) |f| b.dupeStrings(&.{f}) else &.{},
        }));
        test_step.dependOn(&api_test.step);
        b.step("test-api", "Run the tests of the public Zig API (src/api_test.zig)").dependOn(&api_test.step);
    }
    const bundle_test_step = b.step("bundle-test", "Run the bundle / per-cell composite tests");
    bundle_test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = bundle_test_mod })).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = bundle_test_mod })).step);
    // Per-cell coverage sidecar (JSON round-trip carried in PMTiles metadata): pure
    // over s57 + std.json. Part of the main suite.
    _ = addPkgTest(b, test_step, "src/coverage/coverage.zig", target, optimize, &.{
        .{ .name = "s57", .module = s57_mod },
    });
    // The render module: Surface contract + noop lifecycle smoke test (pins
    // the contract), resolver gates/colors, Canvas + RasterCanvas + PNG +
    // PixelSurface.
    const render_test = addPkgTest(b, test_step, "src/render/render.zig", target, optimize, &.{
        .{ .name = "tiles", .module = tiles_mod },
        .{ .name = "style", .module = style_mod },
    });
    addFont(render_test, &small_fonts);
    addTess(b, render_test, target, false);
    // Golden portrayal-instruction test (assertion #5): drives the real embedded Lua
    // rules end-to-end. It rides its own artifact because `portray` links libc + Lua +
    // the rule registry (those settings + C sources propagate from portray_mod), unlike
    // the libc-free pure-package tests above.
    _ = addPkgTest(b, test_step, "src/portray/portray_golden_test.zig", target, optimize, &.{
        .{ .name = "portray", .module = portray_mod },
        .{ .name = "s57", .module = s57_mod },
    });
    // The native rules against the reference rules, for made-up features.
    const rule_pairs = addPkgTest(b, test_step, "src/portray/rule_reference_test.zig", target, optimize, &.{
        .{ .name = "portray", .module = portray_mod },
        .{ .name = "s101", .module = s101_mod },
        .{ .name = "s57", .module = s57_mod },
    });
    rule_pairs.addAnonymousImport("sample_chart", .{ .root_source_file = b.path("bindings/go/testdata/US5MD1MC.000") });
    b.step("test-rules", "Compare both rule engines on made-up features").dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = rule_pairs })).step);
    // The display items of an instruction stream.
    _ = addPkgTest(b, test_step, "src/portray/portray_items_test.zig", target, optimize, &.{
        .{ .name = "portray", .module = portray_mod },
    });
    // The portrayal of a described chart: writer, reader, adapter, and rules.
    const portray_feature = addPkgTest(b, test_step, "src/portray/portray_feature_test.zig", target, optimize, &.{
        .{ .name = "portray", .module = portray_mod },
        .{ .name = "s101", .module = s101_mod },
        .{ .name = "s57", .module = s57_mod },
    });
    portray_feature.addAnonymousImport("sample_chart", .{ .root_source_file = b.path("bindings/go/testdata/US5MD1MC.000") });
    // The safety contour on depth area edges, from the rules and for the tiles.
    const portray_edge = addPkgTest(b, test_step, "src/portray/portray_edge_test.zig", target, optimize, &.{
        .{ .name = "portray", .module = portray_mod },
        .{ .name = "s57", .module = s57_mod },
    });
    portray_edge.addAnonymousImport("sample_chart", .{ .root_source_file = b.path("bindings/go/testdata/US5MD1MC.000") });
    // The Lua boundary: the rules path as data and the bridge accessor checks.
    _ = addPkgTest(b, test_step, "src/portray/portray_bridge_test.zig", target, optimize, &.{
        .{ .name = "portray", .module = portray_mod },
        .{ .name = "s57", .module = s57_mod },
    });
    // The rule trace: the record types alone, then the trace of real rules
    // over the sample chart (read from the build root).
    _ = addPkgTest(b, test_step, "src/portray/trace.zig", target, optimize, &.{});
    _ = addPkgTest(b, test_step, "src/portray/trace_test.zig", target, optimize, &.{
        .{ .name = "portray", .module = portray_mod },
        .{ .name = "s57", .module = s57_mod },
        .{ .name = "s101", .module = s101_mod },
    });
    // Golden-image test for the pixel path (Gate 2): real Lua rules -> engine ->
    // PixelSurface -> PNG, sha-asserted. libc for the same reason as above.
    const pixel_golden = addPkgTest(b, test_step, "src/render/pixel_golden_test.zig", target, optimize, &.{
        .{ .name = "portray", .module = portray_mod },
        .{ .name = "s57", .module = s57_mod },
        .{ .name = "scene", .module = scene_mod },
        .{ .name = "render", .module = render_mod },
        .{ .name = "tiles", .module = tiles_mod },
    });
    pixel_golden.addImport("colorprofile_registry", colorprofile_registry);
    // The ASCII backend's engine test: same fixture-cell pattern as the pixel
    // golden, but asserting structural grid properties, never golden bytes.
    const ascii_view = addPkgTest(b, test_step, "src/render/ascii_view_test.zig", target, optimize, &.{
        .{ .name = "portray", .module = portray_mod },
        .{ .name = "s57", .module = s57_mod },
        .{ .name = "scene", .module = scene_mod },
        .{ .name = "render", .module = render_mod },
        .{ .name = "tiles", .module = tiles_mod },
    });
    ascii_view.addImport("colorprofile_registry", colorprofile_registry);
    // The recording backend's engine test (render/inspect.zig, the `tile57 explore`
    // tool): real rules -> scene.appendTile -> InspectSurface, asserting the 3-level
    // record. libc for the same reason as the pixel/ascii golden tests (portray).
    _ = addPkgTest(b, test_step, "src/render/inspect_view_test.zig", target, optimize, &.{
        .{ .name = "portray", .module = portray_mod },
        .{ .name = "s57", .module = s57_mod },
        .{ .name = "s101", .module = s101_mod },
        .{ .name = "scene", .module = scene_mod },
        .{ .name = "render", .module = render_mod },
        .{ .name = "tiles", .module = tiles_mod },
    });
    // The dangers of a baked tile against the rules, for each setting.
    const danger_view = addPkgTest(b, test_step, "src/render/danger_view_test.zig", target, optimize, &.{
        .{ .name = "portray", .module = portray_mod },
        .{ .name = "s57", .module = s57_mod },
        .{ .name = "scene", .module = scene_mod },
        .{ .name = "render", .module = render_mod },
        .{ .name = "tiles", .module = tiles_mod },
    });
    danger_view.addAnonymousImport("sample_chart", .{ .root_source_file = b.path("bindings/go/testdata/US5MD1MC.000") });
    // The size of the ring, the arcs, and the legs of a light, in each drawing.
    const light_figure = addPkgTest(b, test_step, "src/render/light_figure_test.zig", target, optimize, &.{
        .{ .name = "s57", .module = s57_mod },
        .{ .name = "scene", .module = scene_mod },
        .{ .name = "render", .module = render_mod },
        .{ .name = "tiles", .module = tiles_mod },
    });
    light_figure.addImport("colorprofile_registry", colorprofile_registry);
    // The shades of the depth areas of a baked tile against the rules, for each contour.
    _ = addPkgTest(b, test_step, "src/render/depth_shade_test.zig", target, optimize, &.{
        .{ .name = "portray", .module = portray_mod },
        .{ .name = "s57", .module = s57_mod },
        .{ .name = "scene", .module = scene_mod },
        .{ .name = "render", .module = render_mod },
        .{ .name = "tiles", .module = tiles_mod },
    });
    // Each mark of a baked tile against the rules, for settings near the depths of the chart.
    const tile_marks = addPkgTest(b, test_step, "src/render/tile_marks_test.zig", target, optimize, &.{
        .{ .name = "portray", .module = portray_mod },
        .{ .name = "s57", .module = s57_mod },
        .{ .name = "scene", .module = scene_mod },
        .{ .name = "render", .module = render_mod },
        .{ .name = "tiles", .module = tiles_mod },
    });
    tile_marks.addAnonymousImport("sample_chart", .{ .root_source_file = b.path("bindings/go/testdata/US5MD1MC.000") });
    // bindings/ shared settings parser (used by the wasm engine + parity oracle).
    _ = addPkgTest(b, test_step, "bindings/shared/settings.zig", target, optimize, &.{
        .{ .name = "style", .module = style_mod },
    });
    // The public root (src/tile57.zig) is compile-checked via lib_root.zig in the
    // libtile57.a build — it imports source.zig (Lua/libc), so it can't be a pure
    // pkg test here.

    // A test program can read a file that the build does not know, such
    // as a chart of testdata. Zig keeps the result of a run whose inputs
    // did not change, so a change of only that file kept an old pass. Each
    // test program now runs each time; its compile still comes from the
    // cache.
    alwaysRunTests(test_step);

    // The step test in parts, for check jobs that run side by side
    // (tools/land.tcl): -Dtest-part=1/3 to -Dtest-part=3/3 together run
    // what the step runs without the option. The test programs go to the
    // parts in turn, by their place in the list, so a new test is in a part
    // with no new line here. Each other step, such as a run of the CLI, is
    // in part 1, so that only one part builds the CLI for them.
    if (b.option([]const u8, "test-part", "Run one part of the step test: K/N is part K of N")) |text| {
        var words = std.mem.splitScalar(u8, text, '/');
        const k = std.fmt.parseInt(usize, words.next() orelse "", 10) catch 0;
        const n = std.fmt.parseInt(usize, words.next() orelse "", 10) catch 0;
        if (k < 1 or k > n or words.next() != null) std.debug.panic("-Dtest-part={s}: write K/N, with K from 1 to N", .{text});
        const all = test_step.dependencies.items;
        var kept: usize = 0;
        var nth: usize = 0;
        for (all) |dep| {
            var part: usize = 1;
            if (isTestRun(dep)) {
                part = nth % n + 1;
                nth += 1;
            }
            if (part != k) continue;
            all[kept] = dep;
            kept += 1;
        }
        test_step.dependencies.shrinkRetainingCapacity(kept);
    }
}

/// Mark each run of a test program under the step to run each time. It
/// goes down through steps of their own, such as test-live, and stops at
/// the runs.
fn alwaysRunTests(step: *std.Build.Step) void {
    for (step.dependencies.items) |dep| {
        if (isTestRun(dep)) {
            dep.cast(std.Build.Step.Run).?.has_side_effects = true;
        } else if (dep.tag == .top_level) {
            alwaysRunTests(dep);
        }
    }
}

/// True when the step runs a test program.
fn isTestRun(step: *std.Build.Step) bool {
    const run = step.cast(std.Build.Step.Run) orelse return false;
    if (run.argv.items.len == 0) return false;
    return switch (run.argv.items[0]) {
        .artifact => |a| a.artifact.kind == .@"test",
        else => false,
    };
}
