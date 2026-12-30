//! The `app::` package: the commands of the host that the Tcl app calls.
//! The app has no file, exec, or network command of ztcl. It reaches the
//! host only through these commands, and the engine only through
//! `tile57::` (app/engine.tcl).
//!
//!     app::prefs get KEY ?DEFAULT?    a stored preference
//!     app::prefs set KEY VALUE        stores it in the preference file
//!     app::route ?NEW?                the route text; the window title follows it
//!     app::theme                      light or dark
//!     app::theme set light|dark       sets the scheme; a system change no longer changes it
//!     app::theme set system           the scheme follows the system again
//!     app::read REL                   the bytes of a file below a read root
//!     app::file REL                   the real path of a file below a read root,
//!                                     for tile57::, which reads its updates too
//!     app::noaa folder ?ask?          the folder for the charts of NOAA, or "". With ask
//!                                     the user chooses it in a dialog
//!     app::noaa size NAME             asks NOAA for the size of a chart
//!     app::noaa load NAME             loads a chart into the folder (noaa.zig)
//!     app::noaa state                 a dict for the last of these two: name kind state
//!                                     (run, done, fail) total got error, or ""
//!     app::noaa stop                  forgets it
//!     app::pick                       the open dialog: a dict with name and bytes of the
//!                                     chart file, or "" (a page gives the file later)
//!     app::dropped PATH               the same dict, for a file that the user dropped
//!     app::json decode TEXT           objects to dicts, arrays to lists
//!     app::open URL                   opens an http or https URL in the browser
//!     app::source NAME                runs the file NAME of app/
//!     app::text NAME                  the text of the file NAME of app/
//!     app::config                     a dict: ground cases enc headless dark density web debug noaa
//!                                     (density: the device pixels in one logical pixel now)
//!
//! The preference file is $XDG_CONFIG_HOME/tile57/symbology.json, else
//! $HOME/.config/tile57/symbology.json: one JSON object of strings. The
//! host gives a different file for --config and for --test (main.zig). A
//! write goes to a temporary file first, then a rename replaces the file.
//!
//! The read roots are the folders of --cases, --ground, and --enc. REL is
//! relative. `app::read` tries each root in that order. The real path of
//! the file, with each link resolved, must be below the root.
//!
//! `app::pick` and `app::dropped` read a file outside the read roots: the
//! user names it in a dialog or with a drop. Both take a chart file only, a
//! .000 or a .pmtiles whose first bytes have the form of its kind.
//!
//! The folder for the charts of NOAA is one more read root. It is the only
//! folder where the app writes a chart. The user chooses it in a dialog,
//! and the preference noaa-folder keeps it. A test chooses it with
//! `app::test::folder PATH`.
//!
//! In a browser (web.zig), `Host.page` gives the calls of the page: the
//! page keeps the preferences and the route, opens a URL, and gives the
//! files of `app::read`.
//!
//! With --test, `app::test::run FILE ?FLAG ...?` runs the host again in a
//! new process with the same read roots, the same preference folder, the
//! flags (such as --dark or --route TEXT), and `--test FILE`.
//! It gives the exit code and the output. A test uses it to check what a
//! second process sees.

const std = @import("std");
const builtin = @import("builtin");

/// The id of this process, for the names of temp files. On Windows
/// std.c.getpid gives a handle, which is no number.
pub fn processId() u32 {
    if (comptime builtin.os.tag == .windows) return GetCurrentProcessId();
    return @intCast(std.c.getpid());
}
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
const ztcl = @import("ztcl");
const noaa = @import("noaa.zig");

const Interp = ztcl.interp.Interp;
const Value = ztcl.value.Value;
const Error = ztcl.interp.Error;
const Cmd = ztcl.interp.Cmd;

/// A browser has no process and no file system.
const on_web = builtin.cpu.arch.isWasm();

/// The title of the main window.
pub const title = "tile57 symbology";

/// A folder that `app::read` reads below.
pub const Root = struct {
    /// cases, ground, or enc.
    name: []const u8,
    /// The real path of the folder.
    real: []const u8,
};

/// The calls of the web build into the page.
pub const Page = struct {
    /// Gives the page the message `op` with a text: `prefs` (the JSON of
    /// the preferences), `route`, `theme` (light, dark,
    /// or system), `open` (a URL), or `pick` (the page asks the user for a
    /// chart file).
    send: *const fn (op: []const u8, text: []const u8) void,
    /// The bytes of the file `rel`, which live as long as the page.
    read: *const fn (it: *Interp, rel: []const u8) Error![]const u8,
};

pub const Host = struct {
    /// Memory for the life of the process.
    gpa: std.mem.Allocator,
    io: std.Io,
    headless: bool,
    /// The --dark flag.
    dark: bool = false,
    /// The preference file, or null when no folder is known.
    prefs_path: ?[]const u8 = null,
    prefs: std.StringArrayHashMapUnmanaged([]const u8) = .empty,
    route: []const u8 = "",
    roots: []const Root = &.{},
    /// The real path of the folder for the charts of NOAA, or "".
    noaa_folder: []const u8 = "",
    /// The last job of `app::noaa`.
    noaa_job: ?*noaa.Job = null,
    network: bool = false,
    /// The name of the ground file below its root, or "".
    ground_name: []const u8 = "",
    /// The last URL of `app::open`.
    opened: []const u8 = "",
    /// The text of a file of app/, or null.
    app_file: *const fn (name: []const u8) ?[]const u8,
    /// For `app::test::run`: the program and the flags of the read roots.
    self_exe: ?[]const u8 = null,
    child_args: []const []const u8 = &.{},
    /// The device pixels in one logical pixel now.
    density: *const fn (it: *Interp) f64,
    /// The page of the web build, else null.
    page: ?Page = null,

    /// Frees the preferences, the route, and the last URL.
    pub fn deinit(h: *Host) void {
        var it = h.prefs.iterator();
        while (it.next()) |kv| {
            h.gpa.free(kv.key_ptr.*);
            h.gpa.free(kv.value_ptr.*);
        }
        h.prefs.deinit(h.gpa);
        if (h.route.len > 0) h.gpa.free(h.route);
        if (h.opened.len > 0) h.gpa.free(h.opened);
        if (h.noaa_folder.len > 0) h.gpa.free(h.noaa_folder);
        if (!on_web) if (h.noaa_job) |j| j.stop();
        h.* = undefined;
    }
};

var host: ?*Host = null;

fn of() *Host {
    return host.?;
}

/// Adds the `app::` commands to `it`. `h` lives as long as `it`.
pub fn register(it: *Interp, h: *Host) !void {
    host = h;
    loadPrefs(h);
    if (h.prefs.get("noaa-folder")) |path| setFolder(h, path) catch {};
    try it.register("app::prefs", cmdPrefs);
    try it.register("app::route", cmdRoute);
    try it.register("app::theme", cmdTheme);
    try it.register("app::read", cmdRead);
    try it.register("app::file", cmdFile);
    try it.register("app::noaa", cmdNoaa);
    try it.register("app::pick", cmdPick);
    try it.register("app::dropped", cmdDropped);
    try it.register("app::json", cmdJson);
    try it.register("app::open", cmdOpen);
    try it.register("app::source", cmdSource);
    try it.register("app::text", cmdText);
    try it.register("app::config", cmdConfig);
}

/// Adds `app::test::run`, for --test only.
pub fn registerTest(it: *Interp) !void {
    try it.register("app::test::run", cmdTestRun);
    try it.register("app::test::folder", cmdTestFolder);
}

/// The preference file of an environment, or null.
pub fn prefsPath(a: std.mem.Allocator, env: *const std.process.Environ.Map) !?[]const u8 {
    if (env.get("XDG_CONFIG_HOME")) |x| if (x.len > 0) return try std.fs.path.join(a, &.{ x, "tile57", "symbology.json" });
    if (env.get("HOME")) |home| if (home.len > 0) return try std.fs.path.join(a, &.{ home, ".config", "tile57", "symbology.json" });
    return null;
}

fn dupe(s: []const u8) Error![]const u8 {
    return of().gpa.dupe(u8, s) catch error.OutOfMemory;
}

fn strVal(it: *Interp, s: []const u8) Error!Value {
    return .{ .str = try it.alloc().dupe(u8, s) };
}

// ---- prefs --------------------------------------------------------------------

fn loadPrefs(h: *Host) void {
    const path = h.prefs_path orelse return;
    const text = std.Io.Dir.cwd().readFileAlloc(h.io, path, h.gpa, .limited(4 << 20)) catch return;
    defer h.gpa.free(text);
    parsePrefs(h, text);
}

/// Adds the preferences of a JSON object. Another text adds none.
pub fn parsePrefs(h: *Host, text: []const u8) void {
    const parsed = std.json.parseFromSlice(std.json.Value, h.gpa, text, .{}) catch return;
    defer parsed.deinit();
    if (parsed.value != .object) return;
    var it = parsed.value.object.iterator();
    while (it.next()) |kv| {
        const v: []const u8 = switch (kv.value_ptr.*) {
            .string => |s| s,
            .number_string => |s| s,
            else => continue,
        };
        const gop = h.prefs.getOrPut(h.gpa, kv.key_ptr.*) catch return;
        if (gop.found_existing) h.gpa.free(gop.value_ptr.*) else gop.key_ptr.* = h.gpa.dupe(u8, kv.key_ptr.*) catch return;
        gop.value_ptr.* = h.gpa.dupe(u8, v) catch return;
    }
}

fn savePrefs(it: *Interp, h: *Host) Error!void {
    if (h.page == null and h.prefs_path == null) return;
    var out: std.Io.Writer.Allocating = .init(h.gpa);
    defer out.deinit();
    var js: std.json.Stringify = .{ .writer = &out.writer, .options = .{ .whitespace = .indent_2 } };
    const keys = h.prefs.keys();
    const sorted = try h.gpa.dupe([]const u8, keys);
    defer h.gpa.free(sorted);
    std.mem.sort([]const u8, sorted, {}, lessStr);
    js.beginObject() catch return error.OutOfMemory;
    for (sorted) |k| {
        js.objectField(k) catch return error.OutOfMemory;
        js.write(h.prefs.get(k).?) catch return error.OutOfMemory;
    }
    js.endObject() catch return error.OutOfMemory;
    out.writer.writeByte('\n') catch return error.OutOfMemory;
    if (h.page) |p| return p.send("prefs", out.written());
    if (comptime on_web) return;
    const path = h.prefs_path orelse return;
    const dir = std.Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |d| dir.createDirPath(h.io, d) catch |e|
        return it.fail("cannot make the folder of the preferences: {s}", .{@errorName(e)});
    const tmp = std.fmt.allocPrint(it.alloc(), "{s}.tmp-{d}", .{ path, processId() }) catch return error.OutOfMemory;
    dir.writeFile(h.io, .{ .sub_path = tmp, .data = out.written() }) catch |e|
        return it.fail("cannot write the preferences: {s}", .{@errorName(e)});
    std.Io.Dir.rename(dir, tmp, dir, path, h.io) catch |e| {
        dir.deleteFile(h.io, tmp) catch {};
        return it.fail("cannot write the preferences: {s}", .{@errorName(e)});
    };
}

fn lessStr(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn cmdPrefs(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const usage = "app::prefs get key ?default? | app::prefs set key value";
    if (argv.len < 3) return it.wrongArgs(usage);
    const h = of();
    const sub = try it.str(argv[1]);
    const key = try it.str(argv[2]);
    if (std.mem.eql(u8, sub, "get")) {
        if (argv.len > 4) return it.wrongArgs("app::prefs get key ?default?");
        if (h.prefs.get(key)) |v| return strVal(it, v);
        if (argv.len == 4) return argv[3];
        return it.fail("no preference \"{s}\"", .{key});
    }
    if (std.mem.eql(u8, sub, "set")) {
        if (argv.len != 4) return it.wrongArgs("app::prefs set key value");
        const value = try it.str(argv[3]);
        const gop = h.prefs.getOrPut(h.gpa, key) catch return error.OutOfMemory;
        if (gop.found_existing) {
            if (std.mem.eql(u8, gop.value_ptr.*, value)) return argv[3];
            h.gpa.free(gop.value_ptr.*);
        } else gop.key_ptr.* = try dupe(key);
        gop.value_ptr.* = try dupe(value);
        try savePrefs(it, h);
        return argv[3];
    }
    return it.fail("bad subcommand \"{s}\": must be get or set", .{sub});
}

// ---- route and theme ----------------------------------------------------------

/// The handler of a background error: the message goes to
/// symbology::errors, and the stack to stderr.
pub fn bgErrors(it: *Interp) !void {
    _ = try it.eval(
        \\namespace eval ::symbology { variable errors {} }
        \\proc ::symbology::bgerror {msg opts} {
        \\    lappend ::symbology::errors $msg
        \\    set info [expr {[dict exists $opts -errorinfo] ? [dict get $opts -errorinfo] : $msg}]
        \\    puts stderr "background error: $info"
        \\}
    );
    it.bg_handler = "::symbology::bgerror";
}

/// Sets the title of the main window from the route.
pub fn setTitle(it: *Interp, route: []const u8) Error!void {
    const a = it.alloc();
    const text = if (route.len == 0) title else try std.fmt.allocPrint(a, "{s}: {s}", .{ title, route });
    const cmd = try ztcl.value.newList(a, &.{ .{ .str = "wm" }, .{ .str = "title" }, .{ .str = "." }, .{ .str = text } });
    _ = try it.eval(try it.str(cmd));
}

fn cmdRoute(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len > 2) return it.wrongArgs("app::route ?new?");
    const h = of();
    if (argv.len == 2) {
        const new = try it.str(argv[1]);
        if (!std.mem.eql(u8, new, h.route)) {
            const old = h.route;
            h.route = try dupe(new);
            if (old.len > 0) h.gpa.free(old);
            if (h.page) |p| p.send("route", h.route);
        }
        try setTitle(it, h.route);
    }
    return strVal(it, h.route);
}

/// `ztk::style scheme` has the same scheme: a set to light or dark holds,
/// and `system` follows the system again.
fn cmdTheme(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len == 3 and std.mem.eql(u8, try it.str(argv[1]), "set")) {
        const name = try it.str(argv[2]);
        for ([_][]const u8{ "light", "dark", "system" }) |known| {
            if (std.mem.eql(u8, name, known)) break;
        } else return it.fail("bad scheme \"{s}\": must be light, dark, or system", .{name});
        const cmd = try ztcl.value.newList(it.alloc(), &.{ .{ .str = "ztk::style" }, .{ .str = "scheme" }, .{ .str = name } });
        _ = try it.eval(try it.str(cmd));
        // The page keeps the choice, and the app follows the page.
        if (of().page) |p| p.send("theme", name);
    } else if (argv.len != 1) return it.wrongArgs("app::theme ?set light|dark|system?");
    return it.eval("ztk::style scheme");
}

// ---- read ---------------------------------------------------------------------

/// True when the real path `real` is below the folder `root`. A real
/// path of Windows has `\` as its separator.
pub fn below(real: []const u8, root: []const u8) bool {
    if (!std.mem.startsWith(u8, real, root)) return false;
    if (real.len == root.len) return false;
    return isSep(root[root.len - 1]) or isSep(real[root.len]);
}

/// True when the real path `real` is below the folder for the charts of NOAA.
pub fn belowFolder(real: []const u8) bool {
    const h = host orelse return false;
    return h.noaa_folder.len > 0 and below(real, h.noaa_folder);
}

fn isSep(c: u8) bool {
    return c == '/' or (builtin.os.tag == .windows and c == '\\');
}

test {
    _ = noaa;
}

test "below" {
    try std.testing.expect(below("/a/b/c", "/a/b"));
    try std.testing.expect(below("/a/b/c", "/a/b/"));
    try std.testing.expect(!below("/a/bc", "/a/b"));
    try std.testing.expect(!below("/a/b", "/a/b"));
    if (builtin.os.tag == .windows) {
        try std.testing.expect(below("C:\\w\\t\\ground.json", "C:\\w\\t"));
        try std.testing.expect(!below("C:\\w\\tx", "C:\\w\\t"));
    }
}

fn cmdRead(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("app::read rel");
    const h = of();
    const rel = try it.str(argv[1]);
    if (rel.len == 0 or std.fs.path.isAbsolute(rel)) return it.fail("bad path \"{s}\": must be relative to a read root", .{rel});
    const a = it.alloc();
    if (h.page) |p| return ztcl.value.newBytes(a, try a.dupe(u8, try p.read(it, rel)));
    const real = try find(it, h, rel);
    const bytes = std.Io.Dir.cwd().readFileAlloc(h.io, real, h.gpa, .limited(512 << 20)) catch |e|
        return it.fail("cannot read \"{s}\": {s}", .{ rel, @errorName(e) });
    defer h.gpa.free(bytes);
    return ztcl.value.newBytes(a, try a.dupe(u8, bytes));
}

/// The real path of the file `rel` below the first read root that has it.
fn find(it: *Interp, h: *Host, rel: []const u8) Error![]const u8 {
    const a = it.alloc();
    var outside = false;
    for (0..h.roots.len + 1) |i| {
        const root = if (i < h.roots.len) h.roots[i].real else h.noaa_folder;
        if (root.len == 0) continue;
        const joined = try std.fs.path.join(a, &.{ root, rel });
        const real = std.Io.Dir.cwd().realPathFileAlloc(h.io, joined, h.gpa) catch continue;
        defer h.gpa.free(real);
        if (below(real, root)) return a.dupe(u8, real);
        outside = true;
    }
    if (outside) return it.fail("path \"{s}\" is outside the read roots", .{rel});
    return it.fail("no file \"{s}\" below the read roots", .{rel});
}

fn cmdFile(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("app::file rel");
    const h = of();
    const rel = try it.str(argv[1]);
    if (rel.len == 0 or std.fs.path.isAbsolute(rel)) return it.fail("bad path \"{s}\": must be relative to a read root", .{rel});
    if (comptime on_web) return it.fail("a page has no files", .{});
    return strVal(it, try find(it, h, rel));
}

// ---- charts of NOAA ------------------------------------------------------------------

fn setFolder(h: *Host, path: []const u8) !void {
    if (comptime on_web) return;
    var dir = try std.Io.Dir.cwd().openDir(h.io, path, .{});
    dir.close(h.io);
    const real = try std.Io.Dir.cwd().realPathFileAlloc(h.io, path, h.gpa);
    defer h.gpa.free(real);
    const new = try h.gpa.dupe(u8, real);
    if (h.noaa_folder.len > 0) h.gpa.free(h.noaa_folder);
    h.noaa_folder = new;
}

fn chooseFolder(it: *Interp, h: *Host, path: []const u8) Error!void {
    setFolder(h, path) catch |e| return it.fail("cannot use the folder \"{s}\": {s}", .{ path, @errorName(e) });
    const cmd = try ztcl.value.newList(it.alloc(), &.{ .{ .str = "app::prefs" }, .{ .str = "set" }, .{ .str = "noaa-folder" }, .{ .str = h.noaa_folder } });
    _ = try it.eval(try it.str(cmd));
}

fn cmdTestFolder(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("app::test::folder path");
    try chooseFolder(it, of(), try it.str(argv[1]));
    return Value.empty;
}

fn cmdNoaa(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    const usage = "app::noaa folder ?ask? | app::noaa size|load name | app::noaa state|stop";
    if (argv.len < 2 or argv.len > 3) return it.wrongArgs(usage);
    if (comptime on_web) return it.fail("a page loads no chart of NOAA", .{});
    const h = of();
    const op = try it.str(argv[1]);
    const arg = if (argv.len == 3) try it.str(argv[2]) else "";
    if (std.mem.eql(u8, op, "folder")) {
        if (argv.len == 3) {
            if (!std.mem.eql(u8, arg, "ask")) return it.wrongArgs(usage);
            const path = try it.alloc().dupe(u8, try it.str(try it.eval(
                \\tk_chooseDirectory -parent . -mustexist 1 -title "A folder for the charts of NOAA"
            )));
            if (path.len == 0) return Value.empty;
            try chooseFolder(it, h, path);
        }
        return strVal(it, h.noaa_folder);
    }
    if (argv.len == 3) {
        const kind: noaa.Job.Kind = if (std.mem.eql(u8, op, "size")) .size else if (std.mem.eql(u8, op, "load")) .load else return it.wrongArgs(usage);
        if (!noaa.goodName(arg)) return it.fail("bad chart name \"{s}\"", .{arg});
        if (kind == .load and h.noaa_folder.len == 0) return it.fail("no folder for the charts of NOAA", .{});
        if (!h.network) return it.fail("no network here", .{});
        if (h.noaa_job) |j| j.stop();
        h.noaa_job = null;
        h.noaa_job = noaa.Job.start(h.gpa, h.io, kind, arg, h.noaa_folder) catch |e|
            return it.fail("cannot start: {s}", .{@errorName(e)});
        return Value.empty;
    }
    const j = h.noaa_job orelse return Value.empty;
    if (std.mem.eql(u8, op, "stop")) {
        h.noaa_job = null;
        j.stop();
        return Value.empty;
    }
    if (!std.mem.eql(u8, op, "state")) return it.wrongArgs(usage);
    const state = j.state.load(.acquire);
    return ztcl.value.newList(it.alloc(), &.{
        .{ .str = "name" },  try strVal(it, &j.name),
        .{ .str = "kind" },  .{ .str = @tagName(j.kind) },
        .{ .str = "state" }, .{ .str = @tagName(state) },
        .{ .str = "total" }, .{ .int = @intCast(j.total.load(.acquire)) },
        .{ .str = "got" },   .{ .int = @intCast(j.got.load(.acquire)) },
        .{ .str = "error" }, .{ .str = if (state == .fail) noaa.reason(j.err) else "" },
    });
}

// ---- a chart file of the user ----------------------------------------------------

/// True when the name and the first bytes of a file are those of a source
/// chart (ISO 8211: the length of the record as 5 digits, then the leader)
/// or of an archive.
pub fn isChartFile(name: []const u8, bytes: []const u8) bool {
    const ext = std.fs.path.extension(name);
    if (std.ascii.eqlIgnoreCase(ext, ".pmtiles")) return std.mem.startsWith(u8, bytes, "PMTiles");
    return std.ascii.eqlIgnoreCase(ext, ".000") and noaa.isCell(bytes);
}

fn chartFile(it: *Interp, path: []const u8, bytes: []const u8) Error!Value {
    const name = std.fs.path.basename(path);
    if (!isChartFile(name, bytes)) return it.fail("\"{s}\" is not a chart: a chart is a .000 or a .pmtiles file", .{name});
    const a = it.alloc();
    return ztcl.value.newList(a, &.{
        .{ .str = "name" },  try strVal(it, name),
        .{ .str = "bytes" }, try ztcl.value.newBytes(a, bytes),
    });
}

fn readChart(it: *Interp, path: []const u8) Error!Value {
    const h = of();
    const bytes = std.Io.Dir.cwd().readFileAlloc(h.io, path, it.alloc(), .limited(512 << 20)) catch |e|
        return it.fail("cannot read \"{s}\": {s}", .{ std.fs.path.basename(path), @errorName(e) });
    return chartFile(it, path, bytes);
}

fn cmdPick(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("app::pick");
    if (of().page) |p| {
        p.send("pick", "");
        return Value.empty;
    }
    if (comptime on_web) return Value.empty;
    const path = try it.str(try it.eval(
        \\tk_getOpenFile -parent . -title "Open a chart" -filetypes {{Charts {.000 .pmtiles}} {{All files} *}}
    ));
    return if (path.len == 0) Value.empty else readChart(it, try it.alloc().dupe(u8, path));
}

fn cmdDropped(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("app::dropped path");
    if (comptime on_web) {
        // The page keeps the bytes of a drop, and ztk reads them.
        const cmd = try ztcl.value.newList(it.alloc(), &.{ .{ .str = "ztk::dnd" }, .{ .str = "read" }, argv[1] });
        const v = try it.eval(try it.str(cmd));
        const bytes = if (v == .bytes) v.bytes.data else return it.fail("the drop has no bytes", .{});
        return chartFile(it, try it.str(argv[1]), bytes);
    }
    return readChart(it, try it.str(argv[1]));
}

// ---- json ---------------------------------------------------------------------

/// The Tcl value of a JSON value: an object is a dict, an array is a list,
/// true and false are 1 and 0, and null is the empty string.
fn fromJson(it: *Interp, v: std.json.Value) Error!Value {
    const a = it.alloc();
    return switch (v) {
        .null => Value.empty,
        .bool => |b| .{ .int = @intFromBool(b) },
        .integer => |n| .{ .int = n },
        .float => |f| .{ .double = f },
        .number_string, .string => |s| strVal(it, s),
        .array => |arr| blk: {
            const out = try a.alloc(Value, arr.items.len);
            for (arr.items, out) |x, *slot| slot.* = try fromJson(it, x);
            break :blk ztcl.value.newList(a, out);
        },
        .object => |o| blk: {
            const out = try a.alloc(Value, o.count() * 2);
            var i: usize = 0;
            var iter = o.iterator();
            while (iter.next()) |kv| : (i += 2) {
                out[i] = try strVal(it, kv.key_ptr.*);
                out[i + 1] = try fromJson(it, kv.value_ptr.*);
            }
            break :blk ztcl.value.newList(a, out);
        },
    };
}

fn cmdJson(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3 or !std.mem.eql(u8, try it.str(argv[1]), "decode")) return it.wrongArgs("app::json decode text");
    // A byte array, such as the result of app::read, is UTF-8 text.
    const text = if (argv[2] == .bytes) argv[2].bytes.data else try it.str(argv[2]);
    const gpa = of().gpa;
    const parsed = std.json.parseFromSlice(std.json.Value, gpa, text, .{}) catch |e|
        return it.fail("bad JSON: {s}", .{@errorName(e)});
    defer parsed.deinit();
    return fromJson(it, parsed.value);
}

// ---- open ---------------------------------------------------------------------

fn cmdOpen(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("app::open url");
    const h = of();
    const url = try it.str(argv[1]);
    if (!std.mem.startsWith(u8, url, "https://") and !std.mem.startsWith(u8, url, "http://"))
        return it.fail("bad URL \"{s}\": must start with http:// or https://", .{url});
    const old = h.opened;
    h.opened = try dupe(url);
    if (old.len > 0) h.gpa.free(old);
    if (h.page) |p| {
        p.send("open", url);
        return strVal(it, url);
    }
    // A headless run opens no browser: a test reads the URL from the result.
    if (h.headless) return strVal(it, url);
    if (comptime on_web) return it.fail("app::open is not on this system", .{});
    const opener = switch (builtin.os.tag) {
        .macos => "open",
        .windows => return it.fail("app::open is not on this system", .{}),
        else => "xdg-open",
    };
    const child = std.process.spawn(h.io, .{
        .argv = &.{ opener, url },
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch |e| return it.fail("cannot open \"{s}\": {s}", .{ url, @errorName(e) });
    // A thread waits for the opener, so that no zombie process stays. When
    // no thread starts, the command waits itself.
    if (std.Thread.spawn(.{}, waitChild, .{ h.io, child })) |t| t.detach() else |_| waitChild(h.io, child);
    return strVal(it, url);
}

fn waitChild(io: std.Io, child: std.process.Child) void {
    var c = child;
    _ = c.wait(io) catch {};
}

// ---- source and config --------------------------------------------------------

fn cmdSource(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("app::source name");
    const name = try it.str(argv[1]);
    const text = of().app_file(name) orelse return it.fail("no file \"{s}\" in app/", .{name});
    const saved = it.script_name;
    it.script_name = try std.fmt.allocPrint(it.alloc(), "app/{s}", .{name});
    defer it.script_name = saved;
    return it.eval(text);
}

/// The file as text, for `ztk::style add`: `ztk::style load` reads no file
/// of app/ in a browser.
fn cmdText(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("app::text name");
    const name = try it.str(argv[1]);
    return strVal(it, of().app_file(name) orelse return it.fail("no file \"{s}\" in app/", .{name}));
}

fn cmdConfig(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("app::config");
    const h = of();
    var cases = false;
    var enc = false;
    for (h.roots) |r| {
        if (std.mem.eql(u8, r.name, "cases")) cases = true;
        if (std.mem.eql(u8, r.name, "enc")) enc = true;
    }
    return ztcl.value.newList(it.alloc(), &.{
        .{ .str = "ground" },   try strVal(it, h.ground_name),
        .{ .str = "cases" },    .{ .int = @intFromBool(cases) },
        .{ .str = "enc" },      .{ .int = @intFromBool(enc) },
        .{ .str = "headless" }, .{ .int = @intFromBool(h.headless) },
        .{ .str = "dark" },     .{ .int = @intFromBool(h.dark) },
        .{ .str = "density" },  .{ .double = h.density(it) },
        .{ .str = "web" },      .{ .int = @intFromBool(h.page != null) },
        .{ .str = "debug" },    .{ .int = @intFromBool(builtin.mode == .debug) },
        // A run of --test loads nothing from the network.
        .{ .str = "noaa" },     .{ .int = @intFromBool(h.network) },
    });
}

// ---- test ---------------------------------------------------------------------

fn cmdTestRun(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("app::test::run file ?flag ...?");
    if (comptime on_web) return it.fail("app::test::run needs --test", .{});
    const h = of();
    const exe = h.self_exe orelse return it.fail("app::test::run needs --test", .{});
    const a = it.alloc();
    var args: std.ArrayList([]const u8) = .empty;
    try args.append(a, exe);
    try args.appendSlice(a, h.child_args);
    for (argv[2..]) |v| try args.append(a, try it.str(v));
    try args.appendSlice(a, &.{ "--test", try it.str(argv[1]) });
    const r = std.process.run(h.gpa, h.io, .{ .argv = args.items }) catch |e|
        return it.fail("cannot run the host: {s}", .{@errorName(e)});
    defer h.gpa.free(r.stdout);
    defer h.gpa.free(r.stderr);
    const code: i64 = switch (r.term) {
        .exited => |c| c,
        else => -1,
    };
    const text = try std.mem.concat(a, u8, &.{ r.stdout, r.stderr });
    return ztcl.value.newList(a, &.{ .{ .int = code }, .{ .str = text } });
}
