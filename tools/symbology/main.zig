//! The desktop host of the symbology view: a ztcl interpreter, a ztk
//! backend and app, the `tile57::` commands of the engine (bindings/tcl),
//! and the `app::` commands of the host (app_host.zig). Then it runs
//! app/main.tcl.
//!
//! The app is Tcl only. The interpreter has no file, channel, exec, or
//! socket capability. The app reads files only through `app::read`, below
//! the folders of the flags.
//!
//! Usage: tile57-symbology [FLAGS]
//!
//!     --cases DIR         the case archives and index.json (env TILE57_SYMBOLOGY_CASES,
//!                         default zig-out/catalogue when it is there)
//!     --ground FILE       the ground table (default docs/catalogue/ground.json)
//!     --enc DIR           the source charts (env ENC_ROOT)
//!     --route TEXT        the route at the start, such as "#symbols/BOYCAN11"
//!     --headless          the headless backend and the CPU renderer
//!     --size WxH          with --headless: the size of the window
//!     --scale N           with --headless: the scale of the window
//!     --dark              the dark scheme
//!     --clock virtual|real  with --headless: the clock of the timers
//!     --screenshot FILE   with --headless: write the window as a PNG, then exit
//!     --config DIR        the folder of the preference file symbology.json
//!                         (default $XDG_CONFIG_HOME/tile57, else $HOME/.config/tile57)
//!     --test PATH         run a test file, or each *.test.tcl of a folder, then exit
//!     --dev               read app/ from the disk (tools/symbology/app below the
//!                         current folder) in place of the copy in the program
//!
//! With --test, the host loads the app, then runs paths.tcl and
//! harness.tcl of the test folder when they are there, then each test file
//! in the same interpreter with the commands of tcltest. It prints "N pass, M
//! fail" and exits with 0 when no test failed, else 1. A test run without
//! --config keeps its preferences in a new folder below the temporary
//! folder ($TMPDIR, else /tmp), and removes the folder at exit. The
//! preference file of the user stays as it is.

const std = @import("std");
const builtin = @import("builtin");
const ztcl = @import("ztcl");
const ztk = @import("ztk");
const options = @import("symbology_options");
const engine = @import("tile57_tcl");
const app_host = @import("app_host.zig");

const Io = std.Io;

/// The folder of the app files for --dev, below the current folder.
const dev_dir = "tools/symbology/app";

/// The files of app/, in the program.
const embedded = blk: {
    var list: [options.app_files.len]struct { []const u8, []const u8 } = undefined;
    for (options.app_files, 0..) |name, i| list[i] = .{ name, @embedFile("app/" ++ name) };
    break :blk list;
};

/// The files of app/ that --dev read from the disk.
var dev_files: ?std.StringHashMapUnmanaged([]const u8) = null;

/// The scale of the main window, or 1 with no window.
fn density(it: *ztcl.interp.Interp) f64 {
    return if (ztk.App.of(it).window) |w| w.scale else 1;
}

fn appFile(name: []const u8) ?[]const u8 {
    if (std.mem.indexOfScalar(u8, name, '/') != null or std.mem.indexOf(u8, name, "..") != null) return null;
    if (dev_files) |m| return m.get(name);
    for (embedded) |e| if (std.mem.eql(u8, e[0], name)) return e[1];
    return null;
}

const Flags = struct {
    cases: ?[]const u8 = null,
    ground: ?[]const u8 = null,
    enc: ?[]const u8 = null,
    config: ?[]const u8 = null,
    route: []const u8 = "",
    headless: bool = false,
    size: ?ztk.geom.Size = null,
    scale: f32 = 1,
    dark: bool = false,
    clock: ?bool = null,
    screenshot: ?[]const u8 = null,
    test_path: ?[]const u8 = null,
    dev: bool = false,
};

const usage =
    \\usage: tile57-symbology [--cases DIR] [--ground FILE] [--enc DIR] [--route TEXT]
    \\         [--headless] [--size WxH] [--scale N] [--dark] [--clock virtual|real]
    \\         [--screenshot FILE] [--config DIR] [--test PATH] [--dev]
    \\
;

fn die(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("tile57-symbology: " ++ fmt ++ "\n", args);
    std.process.exit(2);
}

fn parseSize(text: []const u8) ?ztk.geom.Size {
    const x = std.mem.indexOfScalar(u8, text, 'x') orelse return null;
    const w = std.fmt.parseInt(i32, text[0..x], 10) catch return null;
    const h = std.fmt.parseInt(i32, text[x + 1 ..], 10) catch return null;
    if (w < 1 or h < 1 or w > 16384 or h > 16384) return null;
    return .{ .w = w, .h = h };
}

fn parseFlags(args: []const []const u8) Flags {
    var f: Flags = .{};
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        const takes_value = for ([_][]const u8{ "--cases", "--ground", "--enc", "--config", "--route", "--size", "--scale", "--clock", "--screenshot", "--test" }) |n| {
            if (std.mem.eql(u8, a, n)) break true;
        } else false;
        if (takes_value) {
            if (i + 1 >= args.len) die("{s} needs a value", .{a});
            i += 1;
            const v = args[i];
            if (std.mem.eql(u8, a, "--cases")) f.cases = v;
            if (std.mem.eql(u8, a, "--ground")) f.ground = v;
            if (std.mem.eql(u8, a, "--enc")) f.enc = v;
            if (std.mem.eql(u8, a, "--config")) f.config = v;
            if (std.mem.eql(u8, a, "--route")) f.route = v;
            if (std.mem.eql(u8, a, "--screenshot")) f.screenshot = v;
            if (std.mem.eql(u8, a, "--test")) f.test_path = v;
            if (std.mem.eql(u8, a, "--size")) f.size = parseSize(v) orelse die("bad size \"{s}\": must be WIDTHxHEIGHT", .{v});
            if (std.mem.eql(u8, a, "--scale")) {
                f.scale = std.fmt.parseFloat(f32, v) catch die("bad scale \"{s}\"", .{v});
                if (!(f.scale >= 0.25 and f.scale <= 8)) die("bad scale \"{s}\": must be from 0.25 to 8", .{v});
            }
            if (std.mem.eql(u8, a, "--clock")) {
                if (std.mem.eql(u8, v, "real")) f.clock = true else if (std.mem.eql(u8, v, "virtual")) f.clock = false else die("bad clock \"{s}\": must be virtual or real", .{v});
            }
        } else if (std.mem.eql(u8, a, "--headless")) {
            f.headless = true;
        } else if (std.mem.eql(u8, a, "--dark")) {
            f.dark = true;
        } else if (std.mem.eql(u8, a, "--dev")) {
            f.dev = true;
        } else if (std.mem.eql(u8, a, "-h") or std.mem.eql(u8, a, "--help")) {
            std.debug.print("{s}", .{usage});
            std.process.exit(0);
        } else {
            std.debug.print("tile57-symbology: unknown flag \"{s}\"\n{s}", .{ a, usage });
            std.process.exit(2);
        }
    }
    return f;
}

// ---- output -----------------------------------------------------------------------

var out_io: Io = undefined;

fn writeOut(_: ?*anyopaque, bytes: []const u8) void {
    Io.File.stdout().writeStreamingAll(out_io, bytes) catch {};
}

fn writeErr(_: ?*anyopaque, bytes: []const u8) void {
    Io.File.stderr().writeStreamingAll(out_io, bytes) catch {};
}

fn printOut(comptime fmt: []const u8, args: anytype) void {
    var buf: [512]u8 = undefined;
    writeOut(null, std.fmt.bufPrint(&buf, fmt, args) catch return);
}

// ---- screenshot -------------------------------------------------------------------

/// The state of --screenshot, for `exit` of the app and the end of main.
var shot: ?struct { file: []const u8, app: *ztk.App, head: *ztk.headless.Headless, gpa: std.mem.Allocator } = null;
var shot_done = false;

fn writeShot() void {
    if (shot_done) return;
    shot_done = true;
    const s = shot orelse return;
    s.app.flushRender();
    s.app.stopRenders();
    const win = s.app.window orelse return;
    const img = (s.head.composite(s.gpa, win) catch |e| return shotError(e)) orelse return shotError(error.NoImage);
    defer s.gpa.free(img.pixels);
    const bytes = ztk.png.encode(s.gpa, img) catch |e| return shotError(e);
    defer s.gpa.free(bytes);
    Io.Dir.cwd().writeFile(out_io, .{ .sub_path = s.file, .data = bytes }) catch |e| return shotError(e);
}

fn shotError(e: anyerror) void {
    std.debug.print("tile57-symbology: --screenshot: {s}\n", .{@errorName(e)});
}

/// `exit` of the app: the screenshot first, as at the end of main.
fn exitNow(code: u8) noreturn {
    writeShot();
    removeTestConfig();
    std.process.exit(code);
}

// ---- the preference folder of a test run ------------------------------------------

/// The temporary preference folder of a test run, or null.
var test_config: ?[]const u8 = null;

/// Makes a new folder below $TMPDIR, else /tmp, for the preferences of a
/// test run. The name has the process id and the time.
fn makeTestConfig(io: Io, a: std.mem.Allocator, env: *const std.process.Environ.Map) ![]const u8 {
    const tmp = env.get("TMPDIR") orelse "/tmp";
    const ns = Io.Timestamp.now(io, .real).nanoseconds;
    const name = try std.fmt.allocPrint(a, "tile57-symbology-test-{d}-{d}", .{ std.c.getpid(), ns });
    const dir = try std.fs.path.join(a, &.{ if (tmp.len > 0) tmp else "/tmp", name });
    try Io.Dir.cwd().createDir(io, dir, .default_dir);
    test_config = dir;
    return dir;
}

/// Removes the temporary preference folder of a test run.
fn removeTestConfig() void {
    const dir = test_config orelse return;
    test_config = null;
    Io.Dir.cwd().deleteTree(out_io, dir) catch |e|
        std.debug.print("tile57-symbology: cannot remove {s}: {s}\n", .{ dir, @errorName(e) });
}

// ---- read roots -------------------------------------------------------------------

/// The real path of `path`, or null when it is not there.
fn realPath(io: Io, a: std.mem.Allocator, path: []const u8) ?[]const u8 {
    return Io.Dir.cwd().realPathFileAlloc(io, path, a) catch null;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const io = init.io;
    out_io = io;
    const env = init.environ_map;
    const args = try init.minimal.args.toSlice(arena);
    var flags = parseFlags(args);
    if (flags.cases == null) flags.cases = env.get("TILE57_SYMBOLOGY_CASES");
    if (flags.enc == null) flags.enc = env.get("ENC_ROOT");
    if (std.mem.eql(u8, env.get("ZTK_HEADLESS") orelse "", "1")) flags.headless = true;
    if (!ztk.wayland_enabled and !ztk.appkit_enabled) flags.headless = true;
    if (flags.screenshot != null and !flags.headless) die("--screenshot needs --headless", .{});

    // The read roots: the folders of the flags. A default path that is not
    // there gives no root. A path of a flag that is not there is an error.
    var roots: std.ArrayList(app_host.Root) = .empty;
    var child_args: std.ArrayList([]const u8) = .empty;
    try child_args.append(arena, "--headless");
    if (flags.dev) try child_args.append(arena, "--dev");
    const cases_path = flags.cases orelse "zig-out/catalogue";
    if (realPath(io, arena, cases_path)) |r| {
        try roots.append(arena, .{ .name = "cases", .real = r });
        try child_args.appendSlice(arena, &.{ "--cases", r });
    } else if (flags.cases != null) die("no folder \"{s}\" for --cases", .{cases_path});
    var ground_name: []const u8 = "";
    const ground_path = flags.ground orelse "docs/catalogue/ground.json";
    if (realPath(io, arena, ground_path)) |r| {
        try roots.append(arena, .{ .name = "ground", .real = std.fs.path.dirname(r) orelse "/" });
        ground_name = std.fs.path.basename(r);
        try child_args.appendSlice(arena, &.{ "--ground", r });
    } else if (flags.ground != null) die("no file \"{s}\" for --ground", .{ground_path});
    if (flags.enc) |p| {
        const r = realPath(io, arena, p) orelse die("no folder \"{s}\" for --enc", .{p});
        try roots.append(arena, .{ .name = "enc", .real = r });
        try child_args.appendSlice(arena, &.{ "--enc", r });
    }

    // --dev: the app files from the disk.
    if (flags.dev) {
        var m: std.StringHashMapUnmanaged([]const u8) = .empty;
        var dir = Io.Dir.cwd().openDir(io, dev_dir, .{ .iterate = true }) catch die("--dev: no folder {s} below the current folder", .{dev_dir});
        defer dir.close(io);
        var iter = dir.iterate();
        while (try iter.next(io)) |e| {
            if (e.kind != .file) continue;
            const text = try dir.readFileAlloc(io, e.name, arena, .limited(16 << 20));
            try m.put(arena, try arena.dupe(u8, e.name), text);
        }
        dev_files = m;
    }

    var it: ztcl.Interp = undefined;
    try it.init(gpa);
    defer it.deinit();
    it.output = .{ .write = writeOut, .err = writeErr };

    // The backend.
    var head: ?*ztk.headless.Headless = null;
    defer if (head) |h| h.deinit();
    var wl: if (ztk.wayland_enabled) ?*ztk.wayland.Wayland else void = if (ztk.wayland_enabled) null else {};
    var xc: if (ztk.wayland_enabled) ?*ztk.x11.X11 else void = if (ztk.wayland_enabled) null else {};
    var mac: if (ztk.appkit_enabled) ?*ztk.appkit.AppKit else void = if (ztk.appkit_enabled) null else {};
    defer if (ztk.appkit_enabled) {
        if (mac) |m| m.deinit();
    };
    defer if (ztk.wayland_enabled) {
        if (wl) |w| w.deinit();
        if (xc) |x| x.deinit();
    };
    var platform: ztk.platform.Platform = undefined;
    if (flags.headless) {
        head = try ztk.headless.Headless.init(gpa);
        // A capture and a test run use the virtual clock: each timer is
        // due at once. --clock gives the clock by name.
        const capture = flags.screenshot != null or flags.test_path != null;
        head.?.real_clock = flags.clock orelse !capture;
        if (flags.size) |s| head.?.screen = .{ .w = s.w, .h = s.h };
        platform = head.?.platform();
    } else if (comptime ztk.wayland_enabled) {
        if (env.get("WAYLAND_DISPLAY") == null and env.get("DISPLAY") != null) {
            var auth_buf: [4096]u8 = undefined;
            const authority = env.get("XAUTHORITY") orelse if (env.get("HOME")) |h| std.fmt.bufPrint(&auth_buf, "{s}/.Xauthority", .{h}) catch null else null;
            xc = ztk.x11.X11.init(gpa, .{
                .display = env.get("DISPLAY").?,
                .authority = authority,
                .app_id = "tile57-symbology",
                .home = env.get("HOME"),
            }) catch |e| die("cannot use the X display: {s}", .{@errorName(e)});
            platform = xc.?.platform();
        } else {
            if (env.get("WAYLAND_DISPLAY") == null) die("no Wayland or X display: use --headless", .{});
            wl = ztk.wayland.Wayland.init(gpa, .{
                .runtime_dir = env.get("XDG_RUNTIME_DIR"),
                .display = env.get("WAYLAND_DISPLAY"),
            }) catch |e| die("cannot use the Wayland display: {s}", .{@errorName(e)});
            platform = wl.?.platform();
        }
    } else if (comptime ztk.appkit_enabled) {
        ztk.appkit.app_title = app_host.title;
        mac = ztk.appkit.AppKit.init(gpa) catch |e| die("cannot open a window on macOS: {s}", .{@errorName(e)});
        platform = mac.?.platform();
    } else die("this build has only the headless backend: use --headless", .{});

    const app = try ztk.App.init(gpa, &it, .{
        .platform = platform,
        .dark = flags.dark,
        .style_root = "//zipfs:/app",
        .app_name = "tile57-symbology",
        .root_class = "Tile57Symbology",
        .io = io,
        .on_exit = exitNow,
        .err_output = .{ .write = writeErr },
        .animations = flags.test_path == null and flags.screenshot == null,
    });
    defer app.deinit();
    if (head != null) {
        if (app.window) |win| win.scale = flags.scale;
        if (flags.size) |s| {
            app.screen_size = s;
            var buf: [64]u8 = undefined;
            _ = try it.eval(try std.fmt.bufPrint(&buf, "wm geometry . {d}x{d}", .{ s.w, s.h }));
        }
    }
    if (flags.screenshot) |file| {
        shot = .{ .file = file, .app = app, .head = head.?, .gpa = gpa };
        app.before_exit = writeShot;
    }

    // The app files as a mount of ztcl at //zipfs:/app, for
    // `ztk::style load` and `font load`. The mount gives the script no
    // command: the app has no file capability.
    {
        var entries: std.ArrayList(ztcl.zipwrite.Entry) = .empty;
        if (dev_files) |m| {
            var mi = m.iterator();
            while (mi.next()) |kv| try entries.append(arena, .{ .name = kv.key_ptr.*, .data = kv.value_ptr.* });
        } else for (embedded) |e| try entries.append(arena, .{ .name = e[0], .data = e[1] });
        const zip = try ztcl.zipwrite.write(arena, entries.items, false);
        try ztcl.vfs.mountBytes(&it, "app", "", zip);
    }

    // The preference folder: --config, else a new folder for a test run,
    // else the folder of the user. A child of `app::test::run` gets the
    // same folder through --config.
    var config_dir = flags.config;
    if (config_dir == null and flags.test_path != null)
        config_dir = makeTestConfig(io, arena, env) catch |e| die("cannot make a preference folder for the test run: {s}", .{@errorName(e)});
    defer removeTestConfig();
    if (config_dir) |d| try child_args.appendSlice(arena, &.{ "--config", d });
    const prefs_path = if (config_dir) |d| try std.fs.path.join(arena, &.{ d, "symbology.json" }) else try app_host.prefsPath(arena, env);

    // The engine and the host.
    try engine.register(&it, .{ .io = io, .gpa = gpa, .read = readable, .read_ctx = @ptrCast(&roots) });
    defer engine.unregister(&it);
    var h: app_host.Host = .{
        .gpa = gpa,
        .io = io,
        .headless = head != null,
        .dark = flags.dark,
        .prefs_path = prefs_path,
        .roots = roots.items,
        .ground_name = ground_name,
        .app_file = appFile,
        .density = density,
    };
    defer h.deinit();
    try app_host.register(&it, &h);
    try app_host.bgErrors(&it);
    _ = try it.eval("app::route {}");
    if (flags.route.len > 0) {
        const cmd = try ztcl.value.newList(it.alloc(), &.{ .{ .str = "app::route" }, .{ .str = flags.route } });
        _ = try it.eval(try it.str(cmd));
    }

    if (flags.test_path) |path| {
        h.self_exe = try std.process.executablePathAlloc(io, arena);
        h.child_args = child_args.items;
        try app_host.registerTest(&it);
        const code = runTests(io, arena, &it, app, path);
        removeTestConfig();
        std.process.exit(code);
    }

    const main_tcl = appFile("main.tcl") orelse die("no app/main.tcl", .{});
    it.script_name = "app/main.tcl";
    app.runScript(main_tcl) catch |e| {
        scriptError(&it, e);
        std.process.exit(1);
    };
    if (shot != null) app.startCapture();
    app.run() catch |e| {
        scriptError(&it, e);
        std.process.exit(1);
    };
    writeShot();
}

/// The read policy of the engine: a real path below a read root.
fn readable(ctx: ?*anyopaque, real: []const u8) bool {
    const roots: *std.ArrayList(app_host.Root) = @ptrCast(@alignCast(ctx.?));
    for (roots.items) |r| if (app_host.below(real, r.real)) return true;
    return false;
}

fn scriptError(it: *ztcl.Interp, e: anyerror) void {
    if (e == error.TclError) {
        const info = it.getVarPlain("::errorInfo") catch it.result;
        std.debug.print("tile57-symbology: {s}\n", .{it.str(info) catch "error"});
    } else std.debug.print("tile57-symbology: {s}\n", .{@errorName(e)});
}

// ---- --test -----------------------------------------------------------------------

/// The test files of PATH: the file, or each *.test.tcl of the folder, sorted.
fn testFiles(io: Io, a: std.mem.Allocator, path: []const u8) ![]const []const u8 {
    var dir = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |e| switch (e) {
        error.NotDir => return a.dupe([]const u8, &.{path}),
        else => return e,
    };
    defer dir.close(io);
    var out: std.ArrayList([]const u8) = .empty;
    var iter = dir.iterate();
    while (try iter.next(io)) |e| {
        if (e.kind != .file or !std.mem.endsWith(u8, e.name, ".test.tcl")) continue;
        try out.append(a, try std.fs.path.join(a, &.{ path, e.name }));
    }
    std.mem.sort([]const u8, out.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    return out.items;
}

/// Evaluates the text of a file of the disk, with `info script` set.
fn evalFile(io: Io, a: std.mem.Allocator, it: *ztcl.Interp, path: []const u8) !void {
    const text = try Io.Dir.cwd().readFileAlloc(io, path, a, .limited(16 << 20));
    const saved = it.script_name;
    it.script_name = path;
    defer it.script_name = saved;
    _ = try it.eval(text);
}

/// Loads the app, then runs the test files. Gives the exit code.
fn runTests(io: Io, a: std.mem.Allocator, it: *ztcl.Interp, app: *ztk.App, path: []const u8) u8 {
    const files = testFiles(io, a, path) catch |e| {
        std.debug.print("tile57-symbology: --test {s}: {s}\n", .{ path, @errorName(e) });
        return 1;
    };
    // The tcltest of ztcl, loaded directly: `package require` needs the
    // capability package, and the app has none. The script ends with
    // `package provide`, so the host runs the text before that line.
    const tcltest = ztcl.testcmd.tcltest;
    const end = std.mem.lastIndexOf(u8, tcltest, "\npackage provide") orelse tcltest.len;
    _ = it.eval(tcltest[0..end]) catch |e| {
        scriptError(it, e);
        return 1;
    };
    _ = it.eval("namespace import ::tcltest::*") catch |e| {
        scriptError(it, e);
        return 1;
    };
    const main_tcl = appFile("main.tcl") orelse {
        std.debug.print("tile57-symbology: no app/main.tcl\n", .{});
        return 1;
    };
    it.script_name = "app/main.tcl";
    app.runScript(main_tcl) catch |e| {
        scriptError(it, e);
        return 1;
    };
    app.flush() catch {};
    // A paths.tcl (the widget paths) and a harness.tcl next to the tests
    // run first, in that order.
    const base = if (files.len == 1 and !std.mem.endsWith(u8, path, "/") and std.mem.eql(u8, files[0], path)) std.fs.path.dirname(path) orelse "." else path;
    for ([_][]const u8{ "paths.tcl", "harness.tcl" }) |name| {
        const helper = std.fs.path.join(a, &.{ base, name }) catch return 1;
        if (Io.Dir.cwd().access(io, helper, .{})) |_| {
            evalFile(io, a, it, helper) catch |e| {
                scriptError(it, e);
                return 1;
            };
        } else |_| {}
    }
    var file_errors: u32 = 0;
    for (files) |f| {
        evalFile(io, a, it, f) catch |e| {
            file_errors += 1;
            std.debug.print("{s}: the file did not run to its end:\n", .{f});
            scriptError(it, e);
        };
    }
    const counts = it.eval("dict values $::tcltest::numTests") catch Value0;
    var c: [4]u32 = .{ 0, 0, 0, 0 };
    var words = std.mem.tokenizeScalar(u8, it.str(counts) catch "", ' ');
    for (&c) |*slot| slot.* = std.fmt.parseInt(u32, words.next() orelse "0", 10) catch 0;
    const pass = c[1];
    const fail = c[3] + file_errors;
    if (c[2] > 0) printOut("{d} pass, {d} fail, {d} skip\n", .{ pass, fail, c[2] }) else printOut("{d} pass, {d} fail\n", .{ pass, fail });
    return if (fail == 0 and c[0] > 0) 0 else 1;
}

const Value0: ztcl.Value = .{ .str = "" };
