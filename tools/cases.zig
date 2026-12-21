//! `tile57 cases index <cell.000>...` portrays each chart and lists where
//! each catalogue item draws. An item is a symbol (a PointInstruction), a line
//! style (a LineInstruction) or an area pattern (an AreaFillReference). The
//! catalogue page uses this list to find real places that show each item.
//!
//! The output is tab-separated text on stdout, one record for each line:
//!
//!   C <chart> <edition> <update> <scale> <west> <south> <east> <north>
//!   I <chart> <kind> <item> <count>
//!   X <chart> <kind> <item> <lon> <lat> <scamin> <prim> <variant>
//!
//! `kind` is `s`, `l` or `p`. `variant` is the portrayal pass that drew the
//! item: `base`, `plain` (plain boundaries), `simplified` (simplified
//! symbols) or `lights`. The C and I records come always. The X records come
//! only with --instances, at most --max N for each item of a chart (default
//! 50), spread over the chart's instances.
//!
//! The charts come from the command line only. A chart that does not parse
//! gives one `F <path> <error>` record and the run goes on.

const std = @import("std");
const engine = @import("engine");
const common = @import("common.zig");
const usageErr = common.usageErr;

const s57 = engine.s57;
const instructions = engine.s101_instructions;

const SCAMIN: u16 = 133;

const Kind = enum(u8) { s = 's', l = 'l', p = 'p' };

const Inst = struct { lon: f64, lat: f64, scamin: []const u8, prim: u8, variant: []const u8 };

const Item = struct {
    count: u32 = 0,
    insts: std.ArrayList(Inst) = .empty,
};

pub fn run(io: std.Io, a: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len < 3 or !std.mem.eql(u8, args[2], "index")) return usageErr("tile57 cases needs the subcommand index");
    var with_insts = false;
    var max_insts: usize = 50;
    var rules_flag: ?[]const u8 = null;
    var paths: std.ArrayList([]const u8) = .empty;
    var i: usize = 3;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--instances")) {
            with_insts = true;
        } else if (std.mem.eql(u8, arg, "--max")) {
            i += 1;
            if (i >= args.len) return usageErr("--max needs a number");
            max_insts = std.fmt.parseInt(usize, args[i], 10) catch return usageErr("--max needs a number");
        } else if (std.mem.eql(u8, arg, "--rules")) {
            i += 1;
            if (i >= args.len) return usageErr("--rules needs a folder");
            rules_flag = args[i];
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return usageErr("unknown flag");
        } else try paths.append(a, arg);
    }
    const rules = common.resolveRulesDir(rules_flag);

    var buf: [64 * 1024]u8 = undefined;
    var fw = std.Io.File.stdout().writer(io, &buf);
    const w = &fw.interface;
    for (paths.items) |path| {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        indexChart(io, arena.allocator(), path, rules, with_insts, max_insts, w) catch |e| {
            try w.print("F\t{s}\t{s}\n", .{ path, @errorName(e) });
        };
        try w.flush();
    }
}

fn readUpdates(io: std.Io, a: std.mem.Allocator, base_path: []const u8) ![]const []const u8 {
    const stem = base_path[0 .. base_path.len - 3];
    var list: std.ArrayList([]const u8) = .empty;
    var n: u32 = 1;
    var misses: u32 = 0;
    while (n < 1000 and misses < 20) : (n += 1) {
        const p = try std.fmt.allocPrint(a, "{s}{d:0>3}", .{ stem, n });
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, p, a, .unlimited) catch {
            misses += 1;
            continue;
        };
        misses = 0;
        try list.append(a, bytes);
    }
    return list.items;
}

fn indexChart(io: std.Io, a: std.mem.Allocator, path: []const u8, rules: []const u8, with_insts: bool, max_insts: usize, w: *std.Io.Writer) !void {
    if (!std.mem.endsWith(u8, path, ".000")) return error.NotABaseCell;
    const base = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .unlimited);
    const updates = try readUpdates(io, a, path);
    const info = s57.peekCellInfo(a, base, updates) orelse return error.BadCell;
    // An update file gives its own edition as 0: the edition comes from
    // the base.
    const edition = if (s57.peekCellInfo(a, base, &.{})) |b0| b0.edition else info.edition;
    var cell = try s57.parseCellWithUpdates(a, base, updates);
    defer cell.deinit();
    const b = info.bounds orelse [4]f64{ 0, 0, 0, 0 };
    const name = if (info.name.len > 0) info.name else std.fs.path.stem(path);
    try w.print("C\t{s}\t{s}\t{s}\t{d}\t{d:.5}\t{d:.5}\t{d:.5}\t{d:.5}\n", .{ name, edition, info.update, info.scale, b[0], b[1], b[2], b[3] });

    const cp = try engine.portray.portrayCellVariants(a, &cell, rules);
    var items: std.StringArrayHashMapUnmanaged(Item) = .empty;
    const passes = [_]struct { name: []const u8, streams: ?[]const ?[]const u8 }{
        .{ .name = "base", .streams = cp.base },
        .{ .name = "plain", .streams = cp.plain },
        .{ .name = "simplified", .streams = cp.simplified },
        .{ .name = "lights", .streams = cp.lights },
    };
    for (passes) |pass| {
        const streams = pass.streams orelse continue;
        for (streams, 0..) |maybe, fi| {
            const stream = maybe orelse continue;
            if (fi >= cell.features.len) break;
            const p = instructions.parse(a, stream) catch continue;
            const f = cell.features[fi];
            for (p.points) |pt| try note(a, &items, .s, pt.symbol, &cell, f, pass.name, with_insts);
            for (p.lines) |ln| try note(a, &items, .l, ln.style, &cell, f, pass.name, with_insts);
            for (p.patterns) |pat| try note(a, &items, .p, pat, &cell, f, pass.name, with_insts);
        }
    }
    const keys = items.keys();
    const order = try a.alloc(usize, keys.len);
    for (order, 0..) |*o, k| o.* = k;
    std.mem.sort(usize, order, keys, struct {
        fn lt(ks: []const []const u8, x: usize, y: usize) bool {
            return std.mem.order(u8, ks[x], ks[y]) == .lt;
        }
    }.lt);
    for (order) |k| {
        const key = keys[k];
        const it = items.values()[k];
        try w.print("I\t{s}\t{c}\t{s}\t{d}\n", .{ name, key[0], key[2..], it.count });
        if (!with_insts) continue;
        // Spread the kept instances over the whole list.
        const n = it.insts.items.len;
        const keep = @min(n, max_insts);
        for (0..keep) |j| {
            const x = it.insts.items[j * n / keep];
            try w.print("X\t{s}\t{c}\t{s}\t{d:.6}\t{d:.6}\t{s}\t{d}\t{s}\n", .{ name, key[0], key[2..], x.lon, x.lat, x.scamin, x.prim, x.variant });
        }
    }
}

fn note(
    a: std.mem.Allocator,
    items: *std.StringArrayHashMapUnmanaged(Item),
    kind: Kind,
    id: []const u8,
    cell: *s57.Cell,
    f: s57.Feature,
    variant: []const u8,
    with_insts: bool,
) !void {
    if (id.len == 0 or id[0] == '_') return; // `_simple_` and other inline styles
    const key = try std.fmt.allocPrint(a, "{c}:{s}", .{ @backingInt(kind), id });
    const gop = try items.getOrPut(a, key);
    if (!gop.found_existing) gop.value_ptr.* = .{};
    gop.value_ptr.count += 1;
    if (!with_insts) return;
    const pos = position(a, cell, f) orelse return;
    try gop.value_ptr.insts.append(a, .{ .lon = pos[0], .lat = pos[1], .scamin = f.attr(SCAMIN) orelse "", .prim = f.prim, .variant = variant });
}

/// A point on the feature: the node of a point, the middle vertex of a line,
/// and the bounding-box center of an area.
fn position(a: std.mem.Allocator, cell: *s57.Cell, f: s57.Feature) ?[2]f64 {
    if (f.prim == 1) {
        const p = cell.pointGeometry(f) orelse return null;
        return .{ p.lon(), p.lat() };
    }
    const parts = cell.geometryParts(a, f) catch return null;
    if (parts.len == 0) return null;
    if (f.prim == 2) {
        const part = parts[parts.len / 2];
        if (part.len == 0) return null;
        const p = part[part.len / 2];
        return .{ p.lon(), p.lat() };
    }
    var lo = [2]f64{ 1e9, 1e9 };
    var hi = [2]f64{ -1e9, -1e9 };
    for (parts) |part| for (part) |p| {
        lo = .{ @min(lo[0], p.lon()), @min(lo[1], p.lat()) };
        hi = .{ @max(hi[0], p.lon()), @max(hi[1], p.lat()) };
    };
    if (lo[0] > hi[0]) return null;
    return .{ (lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2 };
}
