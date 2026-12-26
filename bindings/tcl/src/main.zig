//! `zig build tcl -- SCRIPT.tcl ?ARGUMENT ...?`: runs a Tcl script with the
//! `tile57::` commands. It is for the examples of the reference and for a first
//! try. A release has no such program: a Zig program registers the commands in its
//! own interpreter (binding.zig).
//!
//! The script is one that you start yourself, so it can use files and
//! channels, as in tclsh. `exec` and the packages of tcllib are not there.

const std = @import("std");
const ztcl = @import("ztcl");
const binding = @import("tile57_tcl");

var out_io: std.Io = undefined;

fn writeOut(_: ?*anyopaque, bytes: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(out_io, bytes) catch {};
}

fn writeErr(_: ?*anyopaque, bytes: []const u8) void {
    std.Io.File.stderr().writeStreamingAll(out_io, bytes) catch {};
}

/// `exit ?CODE?`: ztcl leaves this command to each program.
fn cmdExit(it: *ztcl.Interp, argv: []const ztcl.Value, _: ?*ztcl.interp.Cmd) ztcl.interp.Error!ztcl.Value {
    if (argv.len > 2) return it.wrongArgs("exit ?returnCode?");
    const code = if (argv.len == 2) try it.int(argv[1]) else 0;
    std.process.exit(@truncate(@as(u64, @bitCast(code))));
}

pub fn main(init: std.process.Init) !u8 {
    out_io = init.io;
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len < 2) {
        writeErr(null, "usage: zig build tcl -- SCRIPT.tcl ?ARGUMENT ...?\n");
        return 2;
    }
    const text = std.Io.Dir.cwd().readFileAlloc(init.io, args[1], a, .limited(16 << 20)) catch |e| {
        std.debug.print("{s}: {s}\n", .{ args[1], @errorName(e) });
        return 1;
    };
    var it: ztcl.Interp = undefined;
    try it.init(init.gpa);
    defer it.deinit();
    it.output = .{ .write = writeOut, .err = writeErr };
    const Cap = ztcl.interp.Capability;
    try it.allow(Cap.parse("file,channels").?);
    try ztcl.chan.useStdio(&it);
    try ztcl.fsroot.setHost(&it);
    try it.register("exit", cmdExit);
    try binding.register(&it, .{ .io = init.io, .gpa = init.gpa });
    defer binding.unregister(&it);

    var list: std.ArrayList(ztcl.Value) = .empty;
    for (args[2..]) |arg| try list.append(it.alloc(), .{ .str = try it.alloc().dupe(u8, arg) });
    try it.setVar("argv", try ztcl.value.newList(it.alloc(), list.items));
    try it.setVar("argc", .{ .int = @intCast(list.items.len) });
    try it.setVar("argv0", .{ .str = args[1] });
    it.script_name = args[1];
    _ = it.eval(text) catch |e| {
        if (e == error.TclError) {
            const info = it.getVarPlain("::errorInfo") catch it.result;
            std.debug.print("{s}\n", .{it.str(info) catch "error"});
        } else std.debug.print("{s}\n", .{@errorName(e)});
        return 1;
    };
    return 0;
}
