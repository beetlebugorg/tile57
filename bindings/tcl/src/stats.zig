//! The clock of the binding: the last calls of the `tile57::` commands, with
//! the time and the size of the result of each.

const std = @import("std");
const ztcl = @import("ztcl");
const binding = @import("binding.zig");

const Interp = ztcl.interp.Interp;
const Value = ztcl.value.Value;
const Error = ztcl.interp.Error;
const Cmd = ztcl.interp.Cmd;

/// The number of calls that the ring keeps.
pub const MAX_CALLS = 200;

const Call = struct {
    name: [40]u8 = undefined,
    len: u8 = 0,
    ns: u64 = 0,
    /// The size of a byte array result, else 0.
    bytes: u64 = 0,
    ok: bool = true,
};

pub const Ring = struct {
    calls: [MAX_CALLS]Call = undefined,
    /// The number of calls since the start or the last reset.
    n: usize = 0,

    fn add(r: *Ring, c: Call) void {
        r.calls[r.n % MAX_CALLS] = c;
        r.n += 1;
    }
};

fn now(it: *Interp) i96 {
    return std.Io.Clock.awake.now(binding.of(it).opts.io).nanoseconds;
}

/// The command `f`, with a record of each call. The name of the call is
/// `name` and the op, the first argument.
pub fn timed(comptime name: []const u8, comptime f: ztcl.interp.NativeFn) ztcl.interp.NativeFn {
    return struct {
        fn run(it: *Interp, argv: []const Value, cmd: ?*Cmd) Error!Value {
            var c: Call = .{};
            const op = opName(if (argv.len > 1) it.str(argv[1]) catch "" else "");
            const text = std.fmt.bufPrint(&c.name, "{s}{s}{s}", .{ name, if (op.len > 0) " " else "", op }) catch c.name[0..0];
            c.len = @intCast(text.len);
            const t0 = now(it);
            const r = f(it, argv, cmd);
            c.ns = @intCast(@max(now(it) - t0, 0));
            if (r) |v| {
                if (v == .bytes) c.bytes = v.bytes.data.len;
            } else |_| c.ok = false;
            binding.of(it).stats.add(c);
            return r;
        }
    }.run;
}

/// The op as a script writes it.
fn opName(op: []const u8) []const u8 {
    if (std.mem.eql(u8, op, "openbytes")) return "open";
    if (std.mem.eql(u8, op, "featuresbytes")) return "features";
    if (std.mem.eql(u8, op, "portrayal")) return "portray";
    return op[0..@min(op.len, 20)];
}

/// `tile57::_stats RESET`: the calls of the ring, the oldest first. RESET 1
/// empties the ring after that.
pub fn cmdStats(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("tile57::_stats reset");
    const reset = (try it.int(argv[1])) != 0;
    const r = &binding.of(it).stats;
    const len = @min(r.n, MAX_CALLS);
    const out = try it.alloc().alloc(Value, len);
    for (out, r.n - len..) |*o, k| {
        const c = &r.calls[k % MAX_CALLS];
        o.* = try binding.listVal(it, &.{
            try binding.strVal(it, "cmd"),   try binding.strVal(it, c.name[0..c.len]),
            try binding.strVal(it, "ms"),    .{ .double = @as(f64, @floatFromInt(c.ns)) / std.time.ns_per_ms },
            try binding.strVal(it, "bytes"), .{ .int = @intCast(c.bytes) },
            try binding.strVal(it, "ok"),    .{ .int = @intFromBool(c.ok) },
        });
    }
    if (reset) r.n = 0;
    return binding.listVal(it, out);
}
