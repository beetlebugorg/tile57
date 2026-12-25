//! A small Tcl program with the `tile57::` commands: it runs one script.
//!
//! usage: tile57-tcl SCRIPT ?ARG ...?
//!
//! The binding is Zig code for the ztcl interpreter, so a program must have the
//! two in it. This one gives a script the files of the machine, as tclsh does.
//! Run only scripts that you trust.

const std = @import("std");
const ztcl = @import("ztcl");
const tile57_tcl = @import("tile57_tcl");

const Capability = ztcl.interp.Capability;

/// `exit ?CODE?`: ztcl leaves this command to the program.
fn cmdExit(it: *ztcl.Interp, argv: []const ztcl.value.Value, _: ?*ztcl.interp.Cmd) ztcl.interp.Error!ztcl.value.Value {
    if (argv.len > 2) return it.wrongArgs("exit ?returnCode?");
    const code = if (argv.len == 2) try it.int(argv[1]) else 0;
    // Write what the open channels still hold.
    ztcl.chan.closeAll(it);
    std.process.exit(@truncate(@as(u64, @bitCast(code))));
}

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) {
        std.debug.print("usage: tile57-tcl SCRIPT ?ARG ...?\n", .{});
        return 2;
    }

    var it: ztcl.Interp = undefined;
    try it.init(init.gpa);
    defer it.deinit();
    // The files of the machine, and stdin, stdout, and stderr.
    try it.allow(@backingInt(Capability.file) | @backingInt(Capability.channels));
    try ztcl.fsroot.setHost(&it);
    try ztcl.chan.useStdio(&it);

    try it.register("exit", cmdExit);

    // The tile57:: commands. unregister closes each chart that is still open.
    try tile57_tcl.register(&it, .{ .io = init.io, .gpa = init.gpa });
    defer tile57_tcl.unregister(&it);

    const list = try it.alloc().alloc(ztcl.value.Value, args.len - 2);
    for (args[2..], list) |arg, *v| v.* = .{ .str = arg };
    try it.setVar("argv0", .{ .str = args[1] });
    try it.setVar("argc", .{ .int = @intCast(list.len) });
    try it.setVar("argv", try ztcl.value.newList(it.alloc(), list));

    _ = it.eval("source $argv0") catch |e| {
        const info = it.getVarPlain("::errorInfo") catch it.result;
        std.debug.print("{s}\n", .{if (e == error.TclError) it.str(info) catch "error" else @errorName(e)});
        return 1;
    };
    return 0;
}
