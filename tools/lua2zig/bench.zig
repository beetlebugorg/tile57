//! Compare full output from the same adapted feature attributes. Generate
//! inputs and compare results outside the timed interval for both backends.
const std = @import("std");
const oracle = @import("oracle.zig");
const rules = @import("rules");
const Rng = std.Random.SplitMix64;

const TestCase = struct {
    attrs: [2]oracle.Attribute = undefined,
    values: [2][32]u8 = undefined,
    count: usize = 0,

    fn add(self: *TestCase, name: []const u8, units: i64) void {
        const abs = @abs(units);
        const value = std.fmt.bufPrint(&self.values[self.count], "{s}{d}.{d:0>3}", .{ if (units < 0) @as([]const u8, "-") else "", abs / 1000, abs % 1000 }) catch unreachable;
        self.attrs[self.count] = .{ .name = name, .value = value };
        self.count += 1;
    }

    fn make(self: *TestCase, r: *Rng, safety: i64, shallow: i64, deep: i64) oracle.Feature {
        self.count = 0;
        const choice = r.next();
        const anchor = switch (choice % 4) {
            0 => @as(i64, 0),
            1 => shallow,
            2 => safety,
            else => deep,
        };
        const offset = @as(i64, @intCast(r.next() % 3)) - 1;
        const low = switch ((choice >> 2) % 8) {
            0 => anchor,
            1 => anchor + offset,
            2, 3, 4, 5 => @as(i64, @intCast(r.next() % 80001)) - 10000,
            else => @as(i64, @intCast(r.next() % 11050001)) - 50000,
        };
        const high = switch ((choice >> 5) % 7) {
            0 => low,
            1 => anchor,
            2 => anchor + offset,
            else => low + @as(i64, @intCast(r.next() % 100000)),
        };
        if ((choice >> 10) & 31 != 0) self.add("depthRangeMinimumValue", low);
        if ((choice >> 15) & 15 != 0) self.add("depthRangeMaximumValue", high);
        if (self.count == 2 and choice & 0x100 != 0) std.mem.swap(oracle.Attribute, &self.attrs[0], &self.attrs[1]);
        return .{ .attributes = self.attrs[0..self.count] };
    }
};
fn metres(units: i64) f64 {
    return @as(f64, @floatFromInt(units)) / 1000;
}

fn fill(batch: u64, seed: u64, cases: []TestCase, rows: []oracle.Feature) oracle.Context {
    var seeder = Rng.init(seed +% batch);
    var rng = Rng.init(seeder.next());
    const shallow: i64 = if (batch % 17 == 0) 0 else if (batch % 5 == 0) 2000 else @intCast(rng.next() % 10001);
    const safety: i64 = if (batch % 17 == 0) 0 else if (batch % 5 == 0) 10000 else shallow + @as(i64, @intCast(rng.next() % 30001));
    const deep: i64 = if (batch % 17 == 0) 0 else if (batch % 5 == 0) 30000 else safety + @as(i64, @intCast(rng.next() % 200001));
    const ctx = oracle.Context{
        .shallow_contour = metres(shallow),
        .safety_contour = metres(safety),
        .deep_contour = metres(deep),
        .four_shades = @intCast(batch % 2),
        .radar_overlay = @intCast((batch / 2) % 2),
    };
    for (rows, cases) |*row, *case| row.* = case.make(&rng, safety, shallow, deep);
    return ctx;
}
fn native(rows: []const oracle.Feature, ctx: *const oracle.Context, out: []oracle.Output) !void {
    const contours = rules.depth_area.Contours{
        .shallow = ctx.shallow_contour,
        .safety = ctx.safety_contour,
        .deep = ctx.deep_contour,
        .four_shades = ctx.four_shades != 0,
    };
    for (rows, out) |row, *result| {
        const stream = rules.draw(row.code, row.primitive, row.attributes, .{ .contours = contours, .shared_edges = false }) orelse return error.RejectedInput;
        result.emit(stream);
    }
}

fn time(io: std.Io, comptime f: anytype, rows: []const oracle.Feature, ctx: *const oracle.Context, out: []oracle.Output) !i96 {
    for (out) |*result| result.len = 0;
    const start = std.Io.Clock.awake.now(io);
    try f(rows, ctx, out);
    return start.durationTo(std.Io.Clock.awake.now(io)).toNanoseconds();
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 5) return error.ExpectedStartBatchCountBatchSizeSeed;
    const start = try std.fmt.parseInt(u64, args[1], 0);
    const count = try std.fmt.parseInt(u64, args[2], 0);
    const n = try std.fmt.parseInt(usize, args[3], 0);
    const seed = try std.fmt.parseInt(u64, args[4], 0);
    if (n == 0 or n > 65536 or count == 0 or count > std.math.maxInt(u64) - start) return error.InvalidSize;
    const a = init.arena.allocator();
    const cases = try a.alloc(TestCase, n);
    const rows = try a.alloc(oracle.Feature, n);
    const reference = try a.alloc(oracle.Output, n);
    const actual = try a.alloc(oracle.Output, n);
    var total_lua: i96 = 0;
    var total_zig: i96 = 0;
    for (start..start + count) |batch| {
        const ctx = fill(batch, seed, cases, rows);
        var lua_ns: i96 = 0;
        var zig_ns: i96 = 0;
        if ((batch / 4) % 2 == 0) {
            lua_ns = try time(init.io, oracle.run, rows, &ctx, reference);
            zig_ns = try time(init.io, native, rows, &ctx, actual);
        } else {
            zig_ns = try time(init.io, native, rows, &ctx, actual);
            lua_ns = try time(init.io, oracle.run, rows, &ctx, reference);
        }
        for (rows, reference, actual, 0..) |row, *want, *got, i| {
            if (want.len == 0 or !std.mem.eql(u8, want.stream(), got.stream())) {
                std.debug.print("difference at batch {d}, row {d}, seed {d}, size {d}, contours {d} {d} {d} shades {d}\n", .{ batch, i, seed, n, ctx.shallow_contour, ctx.safety_contour, ctx.deep_contour, ctx.four_shades });
                for (row.attributes) |v| std.debug.print("{s} = {s}\n", .{ v.name, v.value });
                std.debug.print("Lua {s}\nZig {s}\n", .{ want.stream(), got.stream() });
                return error.DifferentInstructions;
            }
        }
        total_lua += lua_ns;
        total_zig += zig_ns;
        if (batch - start < 16 or (batch + 1) % 1000 == 0 or batch + 1 == start + count)
            std.debug.print("pass {d} {d} {d} {d} cumulative {d} {d} {d}\n", .{ batch, n, lua_ns, zig_ns, (batch + 1 - start) * n, total_lua, total_zig });
    }
}
