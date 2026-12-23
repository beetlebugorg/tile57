//! The host of the symbology view in a browser: the native commands of
//! the web build of ztk (`zig build web`). ztk calls `register` after its
//! app starts and before the first script. It adds the `tile57::`
//! commands of the engine and the `app::` commands of app_host.zig.
//!
//! The page (web/symbology.mjs) then gives the preferences and the names
//! of the data files, and runs `app::source main.tcl`.
//!
//! From the app to the page: one line of text through `ztk_print`, the
//! import of ztk for the output of `puts`. The line starts with the
//! character U+0001, and has the name of the message, one space, and its
//! text. The page takes such a line out of the output.
//!
//!     prefs JSON     the preferences, after each change
//!     route TEXT     the new route
//!     open URL       a URL to open in a new tab
//!     need REL       a data file that `app::read` waits for
//!     pick           the page asks the user for a chart file, and gives it
//!                    as the data file picked/NAME
//!
//! From the page to the app: the exports `symbology_prefs`,
//! `symbology_file`, and `symbology_missing`. The page writes the bytes to
//! memory of `ztk_alloc`, and the module makes a copy.

const std = @import("std");
const ztcl = @import("ztcl");
const engine = @import("tile57_tcl");
const options = @import("symbology_options");
const app_host = @import("app_host.zig");

const Interp = ztcl.interp.Interp;
const Error = ztcl.interp.Error;
const gpa = std.heap.wasm_allocator;

/// The files of app/, in the module.
const embedded = blk: {
    var list: [options.app_files.len]struct { []const u8, []const u8 } = undefined;
    for (options.app_files, 0..) |name, i| list[i] = .{ name, @embedFile("app/" ++ name) };
    break :blk list;
};

fn appFile(name: []const u8) ?[]const u8 {
    for (embedded) |e| if (std.mem.eql(u8, e[0], name)) return e[1];
    return null;
}

/// The data files of the page. Null: the page has no such file.
var files: std.StringHashMapUnmanaged(?[]const u8) = .empty;
var interp: ?*Interp = null;
var host: app_host.Host = undefined;
/// The devicePixelRatio of the page.
var page_density: f64 = 1;

fn density(_: *Interp) f64 {
    return page_density;
}

pub fn register(it: *Interp) !void {
    // The entry of a WASI reactor: the constructors of the libc. The page
    // module of ztk does not call it.
    _initialize();
    // The version of the interpreter of the desktop host. ztk starts its web
    // interpreter as Tcl 9.1, where a name such as a::b in a proc of the
    // namespace a has another meaning.
    try it.setTclVersion(.v8_6);
    const io = std.Io.Threaded.global_single_threaded.io();
    host = .{
        .gpa = gpa,
        .io = io,
        .headless = false,
        .ground_name = "ground.json",
        .app_file = appFile,
        .density = density,
        .page = .{ .send = send, .read = read },
    };
    interp = it;
    // A browser has no paths of a disk: a script opens a chart from bytes.
    try engine.register(it, .{ .io = io, .gpa = gpa, .read = noPath });
    try app_host.register(it, &host);
    try app_host.bgErrors(it);
}

extern fn _initialize() void;
extern "env" fn ztk_print(ptr: [*]const u8, len: usize) void;

fn noPath(_: ?*anyopaque, _: []const u8) bool {
    return false;
}

fn send(op: []const u8, text: []const u8) void {
    const line = std.mem.concat(gpa, u8, &.{ "\x01", op, " ", text }) catch return;
    defer gpa.free(line);
    ztk_print(line.ptr, line.len);
}

/// Waits for the next file. It gives 1 when no file came in 30 s, or when
/// the wait is not possible.
const wait_script =
    \\apply {{} {
    \\    set id [after 30000 {set ::app::arrived {}}]
    \\    set code [catch {vwait ::app::arrived}]
    \\    after cancel $id
    \\    expr {$code || $::app::arrived eq {}}
    \\}}
;

/// The bytes of a data file. The first read of a file asks the page for
/// it and waits: ztk suspends the module until the page gives the file.
/// In a browser with no JSPI, or in a call that cannot suspend, the read
/// fails with the error code TILE57 PENDING, and the file is there for a
/// later read. The page then sends the event <<SymbologyFile>> to ".",
/// with the name of the file as its data.
fn read(it: *Interp, rel: []const u8) Error![]const u8 {
    if (std.mem.indexOf(u8, rel, "..") != null) return it.fail("path \"{s}\" is outside the read roots", .{rel});
    if (files.get(rel) == null) {
        send("need", rel);
        // Each file that comes ends the wait, so the loop looks again.
        while (files.get(rel) == null) {
            const late = try it.int(try it.eval(wait_script));
            if (late != 0) return it.failCode("TILE57 PENDING", "the file \"{s}\" is not here yet", .{rel});
        }
    }
    if (files.get(rel).?) |bytes| return bytes;
    // The next read asks the page again.
    const old = files.fetchRemove(rel).?;
    gpa.free(old.key);
    return it.fail("no file \"{s}\" below the read roots", .{rel});
}

/// The preferences of the page, as JSON.
export fn symbology_prefs(ptr: [*]const u8, len: usize) void {
    app_host.parsePrefs(&host, ptr[0..len]);
}

/// The devicePixelRatio of the page, at the start and at each change.
export fn symbology_density(d: f64) void {
    if (d > 0) page_density = d;
}

/// A data file of the page.
export fn symbology_file(name_ptr: [*]const u8, name_len: usize, ptr: [*]const u8, len: usize) bool {
    const bytes = gpa.dupe(u8, ptr[0..len]) catch return false;
    const name = name_ptr[0..name_len];
    // The list of the cases: `app::config` then says that there are cases.
    if (std.mem.eql(u8, name, "index.json")) host.roots = &.{.{ .name = "cases", .real = "" }};
    return arrived(name, bytes);
}

/// The page has no data file of this name.
export fn symbology_missing(name_ptr: [*]const u8, name_len: usize) bool {
    return arrived(name_ptr[0..name_len], null);
}

fn arrived(name: []const u8, bytes: ?[]const u8) bool {
    const gop = files.getOrPut(gpa, name) catch return false;
    if (gop.found_existing) {
        if (gop.value_ptr.*) |old| gpa.free(old);
    } else gop.key_ptr.* = gpa.dupe(u8, name) catch {
        files.removeByPtr(gop.key_ptr);
        return false;
    };
    gop.value_ptr.* = bytes;
    return true;
}
