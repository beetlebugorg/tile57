//! The S-101 portrayal of a chart that the caller describes. The features go
//! the same path as the features of a real chart: the S-57 writer writes
//! them as a base cell, the reader parses the cell, the adapter makes the
//! S-101 features, and the rules of the catalogue run over them.

const std = @import("std");
const s57 = @import("s57");
const adapter = @import("s101").adapter;
const portray = @import("portray.zig");
const items_mod = @import("items.zig");
const trace = @import("trace.zig");

const write = s57.write;

/// The options of `feature`.
pub const Options = struct {
    /// The folder of the rule files. "" is the embedded catalogue.
    rules_dir: []const u8 = "",
    /// Record the rule trace of each feature in `FeatureResult.trace`. The
    /// instructions are the same with the trace and without it.
    trace: bool = false,
};

/// One attribute of the S-101 view of a feature: a simple attribute with
/// its values, or a complex attribute with its instances.
pub const Attribute = struct {
    /// The S-101 attribute code, for example "colour" or "topmark".
    code: []const u8,
    /// True for a complex attribute, false for a simple attribute.
    complex: bool = false,
    /// The values of a simple attribute, as the rules read them. An
    /// enumeration or an integer gives one value for each item of its S-57
    /// list ("3,4,3" gives 3 values). Other types give one value. Empty for a
    /// complex attribute.
    values: []const []const u8 = &.{},
    /// The instances of a complex attribute, in order. Each instance holds
    /// the sub-attributes of the instance. Empty for a simple attribute.
    instances: []const []const Attribute = &.{},
};

/// The portrayal of one feature of the described chart.
pub const FeatureResult = struct {
    /// The S-101 feature class that the adapter gives, for example
    /// "LateralBuoy". Empty when the S-57 class has no S-101 class, and for a
    /// sector of a light that has its sectors at another object.
    s101_class: []const u8,
    /// The attributes of the S-101 feature after the adapt step: the simple
    /// attributes, then the complex attributes, in the order of the adapter.
    /// These are the attributes that the rules can read. Empty when there is no
    /// S-101 class.
    s101_attrs: []const Attribute = &.{},
    /// The other S-101 features of the same S-57 object: the bridge of a span,
    /// or the AIS aid of a buoy.
    s101_others: []const Other = &.{},
    /// The instruction stream of the rules. Null when no rule ran or the
    /// rule gave no instructions.
    instructions: ?[]const u8,
    /// The display items of `instructions`, in instruction order.
    items: []items_mod.Item,
    /// The rule trace of the feature (the entry `rule` first), when
    /// `Options.trace` is set. Empty when the option is off, or when no
    /// rule ran for the feature.
    trace: []const trace.TraceEvent = &.{},
};

/// Another S-101 feature of an S-57 object.
pub const Other = struct {
    class: []const u8,
    attrs: []const Attribute,
};

/// The time of each step of `feature` or `cellFeatures`, in nanoseconds of
/// the monotonic clock.
pub const Timings = struct {
    /// The S-57 writer: the check and the ISO 8211 records. 0 for
    /// `cellFeatures`.
    write_ns: u64 = 0,
    /// The S-57 reader. 0 for `cellFeatures`.
    parse_ns: u64 = 0,
    /// The S-57 to S-101 adapter.
    adapt_ns: u64 = 0,
    /// The rules of the catalogue.
    rules_ns: u64 = 0,
    /// The whole call. It includes the steps and the decode of the items.
    total_ns: u64 = 0,
};

/// The result of `feature` and `cellFeatures`.
pub const Result = struct {
    /// One result for each feature of the input, in the same order.
    features: []FeatureResult,
    timings: Timings,
};

/// Portray the features of `cell`, a chart that the caller describes, for
/// example with `enc.Builder`. The call writes the chart as a base cell,
/// parses it, adapts it to S-101, and runs the rules with the settings of
/// `ctx`. `features[i]` of the result belongs to feature i of `cell`. A cell
/// that does not pass the checks of the writer gives the error of the
/// writer (`CheckError`). All memory of the result comes from `arena`. The
/// call is not synchronized: one call at a time on a thread.
pub fn feature(arena: std.mem.Allocator, cell: write.Cell, ctx: portray.Context, opts: Options) !Result {
    const t0 = now();
    const bytes = try write.writeCell(arena, cell, null);
    const t1 = now();
    const parsed = try s57.parseCell(arena, bytes);
    const t2 = now();
    const all = try arena.alloc(u32, parsed.features.len);
    for (all, 0..) |*x, i| x.* = @intCast(i);
    const r = try cellFeatures(arena, &parsed, all, ctx, opts);

    // The reader keeps the record ID of each feature. Find each input
    // feature in the parsed cell by its ID.
    var by_rcid = std.AutoHashMap(u32, usize).init(arena);
    for (parsed.features, 0..) |f, i| try by_rcid.put(f.rcid, i);
    const out = try arena.alloc(FeatureResult, cell.features.len);
    for (cell.features, out) |f, *o| {
        o.* = if (by_rcid.get(f.rcid)) |pi| r.features[pi] else .{ .s101_class = "", .instructions = null, .items = &.{} };
    }
    return .{
        .features = out,
        .timings = .{
            .write_ns = t1 - t0,
            .parse_ns = t2 - t1,
            .adapt_ns = r.timings.adapt_ns,
            .rules_ns = r.timings.rules_ns,
            .total_ns = now() - t0,
        },
    };
}

/// Portray the features `indexes` of a parsed chart: `features[i]` of the
/// result belongs to feature `indexes[i]` of `cell`. The pass portrays the
/// whole chart, because the rules read the features near a feature, so the
/// instructions are the same as `portrayCellWith` gives. An index outside
/// the chart gives error.NoFeature. All memory of the result comes from
/// `arena`, and the result refers to `cell`. The call is not synchronized: one
/// call at a time on a thread.
pub fn cellFeatures(arena: std.mem.Allocator, cell: *const s57.Cell, indexes: []const u32, ctx: portray.Context, opts: Options) !Result {
    for (indexes) |fi| if (fi >= cell.features.len) return error.NoFeature;
    const t0 = now();
    const adapted = try adapter.adaptCell(arena, cell);
    const own = ctx.with(.{ .preferred_language = try adapter.chartLanguage(arena, adapted, ctx.preferred_language) });
    const t1 = now();
    var sink: ?trace.Sink = null;
    const streams = if (opts.trace) blk: {
        sink = try trace.Sink.init(arena, cell.features.len, indexes);
        break :blk try portray.portrayCellTracedAdapted(arena, cell, adapted, opts.rules_dir, own, &sink.?);
    } else try portray.portrayCellWithAdapted(arena, cell, adapted, opts.rules_dir, own);
    const t2 = now();

    const adapted_of = try arena.alloc(?usize, cell.features.len);
    @memset(adapted_of, null);
    for (adapted, 0..) |ad, k| {
        if (ad.feature_index < adapted_of.len) adapted_of[ad.feature_index] = k;
    }
    const out = try arena.alloc(FeatureResult, indexes.len);
    for (indexes, out) |fi, *r| {
        r.* = .{ .s101_class = "", .instructions = null, .items = &.{} };
        if (adapted_of[fi]) |k| {
            r.s101_class = adapted[k].code;
            r.s101_attrs = try view(arena, adapted[k].root, true);
            r.s101_others = try others(arena, adapted, k);
        }
        r.instructions = if (fi < streams.len) streams[fi] else null;
        if (r.instructions) |raw| r.items = try items_mod.items(arena, raw);
        if (sink) |*t| r.trace = t.eventsOf(fi);
    }
    return .{
        .features = out,
        .timings = .{ .adapt_ns = t1 - t0, .rules_ns = t2 - t1, .total_ns = now() - t0 },
    };
}

// True when the rules read the values of a simple attribute as a list
// (catalogue.zig).
extern fn tgc_simple_is_list(code: [*]const u8, code_len: usize) callconv(.c) bool;

/// The other S-101 features of the object of `adapted[k]`, its last one. The entries of
/// an object are beside each other. A bridge that draws nothing has no entry of its own.
fn others(arena: std.mem.Allocator, adapted: []const adapter.Adapted, k: usize) ![]const Other {
    var out: std.ArrayList(Other) = .empty;
    if (adapted[k].bridge) |bridge| try out.append(arena, .{ .class = "Bridge", .attrs = try view(arena, bridge, true) });
    var n = k;
    while (n > 0 and adapted[n - 1].feature_index == adapted[k].feature_index) {
        n -= 1;
        if (adapted[k].bridge != null and std.mem.eql(u8, adapted[n].code, "Bridge")) continue;
        try out.append(arena, .{ .class = adapted[n].code, .attrs = try view(arena, adapted[n].root, true) });
    }
    return out.items;
}

/// The S-101 view of an adapted attribute node. `root` is true for the node of
/// the feature.
fn view(arena: std.mem.Allocator, node: adapter.CNode, root: bool) ![]const Attribute {
    const out = try arena.alloc(Attribute, node.simple.len + node.children.len);
    for (node.simple, out[0..node.simple.len]) |s, *o| o.* = .{ .code = s.name, .values = try values(arena, s.name, s.value, root) };
    for (node.children, out[node.simple.len..]) |ch, *o| {
        const inst = try arena.alloc([]const Attribute, ch.nodes.len);
        for (ch.nodes, inst) |n, *x| x.* = try view(arena, n, false);
        o.* = .{ .code = ch.code, .complex = true, .instances = inst };
    }
    return out;
}

/// The values of simple attribute `code` as the rules read them: the same
/// split as the rule bridge (lua_shim.c) makes.
fn values(arena: std.mem.Allocator, code: []const u8, raw: []const u8, root: bool) ![]const []const u8 {
    if (!root and std.mem.eql(u8, code, "signalGroup")) return signalGroups(arena, raw);
    if (!tgc_simple_is_list(code.ptr, code.len)) return arena.dupe([]const u8, &.{raw});
    var list = std.ArrayList([]const u8).empty;
    var it = std.mem.splitScalar(u8, raw, ',');
    while (it.next()) |part| {
        const v = std.mem.trim(u8, part, " \t");
        if (v.len > 0) try list.append(arena, v);
    }
    return list.items;
}

/// The signal groups of a light, one in brackets for each rhythm: "(6)(1)"
/// gives "(6)" and "(1)".
fn signalGroups(arena: std.mem.Allocator, raw: []const u8) ![]const []const u8 {
    var list = std.ArrayList([]const u8).empty;
    var rest = std.mem.trimStart(u8, raw, ", ");
    while (rest.len > 0) {
        const end = if (std.mem.indexOfScalar(u8, rest, ')')) |i| i + 1 else rest.len;
        try list.append(arena, rest[0..end]);
        rest = std.mem.trimStart(u8, rest[end..], ", ");
    }
    return list.items;
}

fn now() u64 {
    const t = std.Io.Clock.awake.now(std.Io.Threaded.global_single_threaded.io());
    return @intCast(t.nanoseconds);
}
