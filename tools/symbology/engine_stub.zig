//! A stand-in for the `tile57::` package of bindings/tcl. The package of
//! bindings/tcl replaces this file: the host then calls its `register` in
//! place of the one here, with the same options.
//!
//! Three commands over the Zig API of tile57:
//!
//!     tile57::version
//!     tile57::symbology list KIND          KIND: symbol linestyle pattern color
//!     tile57::symbology png KIND ID ?PARAMS?
//!
//! `list` gives a list of dicts with the keys `id` and `description`. A
//! symbol also has `bounds` (mm about the pivot). A colour token also has
//! `day`, `dusk`, and `night` (#rrggbb). `png` gives the PNG bytes as a
//! byte array, or an error for an unknown ID. PARAMS is a dict with the
//! fields of `tile57.symbology.Params`: palette px_w px_h pixel_ratio scale
//! rotation_deg pivot bbox curve angle_deg phase_x phase_y ground.

const std = @import("std");
const ztcl = @import("ztcl");
const tile57 = @import("tile57");

const Interp = ztcl.interp.Interp;
const Value = ztcl.value.Value;
const Error = ztcl.interp.Error;
const Cmd = ztcl.interp.Cmd;

/// What a program allows: the options of the `register` of bindings/tcl.
/// A path that `read` refuses gives an error. The stub opens no file, so
/// it keeps the options only.
pub const Options = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    read: ?*const fn (ctx: ?*anyopaque, real_path: []const u8) bool = null,
    read_ctx: ?*anyopaque = null,
    max_bytes: usize = 512 << 20,
};

/// The parsed list of the catalogue items, made at the first call.
var parsed: ?std.json.Parsed(std.json.Value) = null;
var options: ?Options = null;

/// Adds the `tile57::` commands to `it`.
pub fn register(it: *Interp, opts: Options) !void {
    options = opts;
    try it.register("tile57::version", cmdVersion);
    try it.register("tile57::symbology", cmdSymbology);
}

/// Frees the list of the items. Call it before `it.deinit`.
pub fn unregister(_: *Interp) void {
    if (parsed) |p| p.deinit();
    parsed = null;
}

fn cmdVersion(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("tile57::version");
    return .{ .str = tile57.version };
}

fn cmdSymbology(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("tile57::symbology list|png ...");
    const sub = try it.str(argv[1]);
    if (std.mem.eql(u8, sub, "list")) {
        if (argv.len != 3) return it.wrongArgs("tile57::symbology list kind");
        return list(it, try it.str(argv[2]));
    }
    if (std.mem.eql(u8, sub, "png")) {
        if (argv.len != 4 and argv.len != 5) return it.wrongArgs("tile57::symbology png kind id ?params?");
        return png(it, try it.str(argv[2]), try it.str(argv[3]), if (argv.len == 5) argv[4] else Value.empty);
    }
    return it.fail("bad subcommand \"{s}\": must be list or png", .{sub});
}

fn items(it: *Interp) Error!std.json.Value {
    if (parsed) |p| return p.value;
    const gpa = (options orelse return it.fail("tile57:: is not registered", .{})).gpa;
    const json = tile57.symbology.list(gpa) catch return error.OutOfMemory;
    defer gpa.free(json);
    parsed = std.json.parseFromSlice(std.json.Value, gpa, json, .{}) catch return it.fail("bad symbology list", .{});
    return parsed.?.value;
}

fn str(it: *Interp, s: []const u8) Error!Value {
    return .{ .str = try it.alloc().dupe(u8, s) };
}

fn field(o: std.json.ObjectMap, key: []const u8) []const u8 {
    const v = o.get(key) orelse return "";
    return if (v == .string) v.string else "";
}

fn list(it: *Interp, kind: []const u8) Error!Value {
    const root = (try items(it)).object;
    const a = it.alloc();
    var out: std.ArrayList(Value) = .empty;
    if (std.mem.eql(u8, kind, "color")) {
        const pals = root.get("colors").?.object;
        const day = pals.get("day").?.array.items;
        for (day) |d| {
            const token = field(d.object, "token");
            var kv: std.ArrayList(Value) = .empty;
            try kv.appendSlice(a, &.{ .{ .str = "id" }, try str(it, token), .{ .str = "description" }, try str(it, field(d.object, "desc")) });
            for ([_][]const u8{ "day", "dusk", "night" }) |pal| {
                const hex = for (pals.get(pal).?.array.items) |c| {
                    if (std.mem.eql(u8, field(c.object, "token"), token)) break field(c.object, "hex");
                } else "";
                try kv.appendSlice(a, &.{ .{ .str = pal }, try str(it, hex) });
            }
            try out.append(a, try ztcl.value.newList(a, kv.items));
        }
        return ztcl.value.newList(a, out.items);
    }
    const key = kindKey(kind) orelse return it.fail("bad kind \"{s}\": must be symbol, linestyle, pattern, or color", .{kind});
    for (root.get(key).?.array.items) |e| {
        const o = e.object;
        var kv: std.ArrayList(Value) = .empty;
        try kv.appendSlice(a, &.{ .{ .str = "id" }, try str(it, field(o, "id")), .{ .str = "description" }, try str(it, field(o, "desc")) });
        if (o.get("bounds")) |b| {
            var nums: [4]Value = undefined;
            for (b.array.items, 0..) |n, i| nums[i] = .{ .double = switch (n) {
                .float => |f| f,
                .integer => |x| @floatFromInt(x),
                else => 0,
            } };
            try kv.appendSlice(a, &.{ .{ .str = "bounds" }, try ztcl.value.newList(a, &nums) });
        }
        try out.append(a, try ztcl.value.newList(a, kv.items));
    }
    return ztcl.value.newList(a, out.items);
}

fn kindKey(kind: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, kind, "symbol")) return "symbols";
    if (std.mem.eql(u8, kind, "linestyle")) return "linestyles";
    if (std.mem.eql(u8, kind, "pattern")) return "patterns";
    return null;
}

fn png(it: *Interp, kind_text: []const u8, id: []const u8, params: Value) Error!Value {
    const kind = std.meta.stringToEnum(tile57.symbology.Kind, kind_text) orelse
        return it.fail("bad kind \"{s}\": must be symbol, linestyle, or pattern", .{kind_text});
    var p: tile57.symbology.Params = .{};
    const pairs = try it.list(params);
    if (pairs.len % 2 != 0) return it.fail("missing value to go with key", .{});
    var i: usize = 0;
    while (i < pairs.len) : (i += 2) {
        const k = try it.str(pairs[i]);
        const v = pairs[i + 1];
        if (std.mem.eql(u8, k, "palette")) {
            const name = try it.str(v);
            p.palette = std.meta.stringToEnum(@FieldType(tile57.symbology.Params, "palette"), name) orelse return it.fail("bad palette \"{s}\": must be day, dusk, or night", .{name});
        } else if (std.mem.eql(u8, k, "ground")) {
            const g = try it.str(v);
            p.ground = if (g.len == 0) null else try it.alloc().dupe(u8, g);
        } else if (std.mem.eql(u8, k, "pivot")) {
            p.pivot = try ztcl.expr.truthy(it, v);
        } else if (std.mem.eql(u8, k, "bbox")) {
            p.bbox = try ztcl.expr.truthy(it, v);
        } else if (std.mem.eql(u8, k, "px_w")) {
            p.px_w = try count(it, v);
        } else if (std.mem.eql(u8, k, "px_h")) {
            p.px_h = try count(it, v);
        } else {
            const f = try it.real(v);
            inline for (.{ "pixel_ratio", "scale", "rotation_deg", "curve", "angle_deg", "phase_x", "phase_y" }) |name| {
                if (std.mem.eql(u8, k, name)) {
                    @field(p, name) = f;
                    break;
                }
            } else return it.fail("bad parameter \"{s}\"", .{k});
        }
    }
    tile57.symbology.check(p) catch return it.fail("bad parameters for {s}", .{id});
    const gpa = std.heap.c_allocator;
    const bytes = (tile57.symbology.png(gpa, .{ .kind = kind, .id = id }, p) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return it.fail("{s} {s}: {s}", .{ kind_text, id, @errorName(e) }),
    }) orelse return it.fail("unknown {s} \"{s}\"", .{ kind_text, id });
    defer gpa.free(bytes);
    return ztcl.value.newBytes(it.alloc(), try it.alloc().dupe(u8, bytes));
}

fn count(it: *Interp, v: Value) Error!u32 {
    const n = try it.int(v);
    if (n < 1 or n > tile57.symbology.MAX_PX) return it.fail("expected a size from 1 to {d} but got \"{d}\"", .{ tile57.symbology.MAX_PX, n });
    return @intCast(n);
}
