//! The `app::` package: the commands of the host that the Tcl app calls.
//! The app has no file, exec, or network command of ztcl. It reaches the
//! host only through these commands, and the engine only through
//! `tile57::` (app/engine.tcl).
//!
//!     app::source NAME                runs the file NAME of app/
//!     app::config                     a dict: ground cases enc headless

const std = @import("std");
const ztcl = @import("ztcl");

const Interp = ztcl.interp.Interp;
const Value = ztcl.value.Value;
const Error = ztcl.interp.Error;
const Cmd = ztcl.interp.Cmd;

/// A folder of a flag: --cases, --ground, or --enc.
pub const Root = struct {
    /// cases, ground, or enc.
    name: []const u8,
    /// The real path of the folder.
    real: []const u8,
};

pub const Host = struct {
    /// Memory for the life of the process.
    gpa: std.mem.Allocator,
    io: std.Io,
    headless: bool,
    roots: []const Root = &.{},
    /// The name of the ground file below its root, or "".
    ground_name: []const u8 = "",
    /// The text of a file of app/, or null.
    app_file: *const fn (name: []const u8) ?[]const u8,

    pub fn deinit(h: *Host) void {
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
    try it.register("app::source", cmdSource);
    try it.register("app::config", cmdConfig);
}

fn strVal(it: *Interp, s: []const u8) Error!Value {
    return .{ .str = try it.alloc().dupe(u8, s) };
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
    });
}
