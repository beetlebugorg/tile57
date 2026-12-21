//! The S-101 portrayal of a chart that the caller describes. The features go
//! the same path as the features of a real chart: the S-57 writer writes
//! them as a base cell, the reader parses the cell, the adapter makes the
//! S-101 features, and the rules of the catalogue run over them.

const std = @import("std");
const s57 = @import("s57");
const adapter = @import("s101").adapter;
const portray = @import("portray.zig");
const items_mod = @import("items.zig");

const write = s57.write;

/// The options of `feature`.
pub const Options = struct {
    /// The folder of the rule files. "" is the embedded catalogue.
    rules_dir: []const u8 = "",
};

/// The portrayal of one feature of the described chart.
pub const FeatureResult = struct {
    /// The S-101 feature class that the adapter gives, for example
    /// "LateralBuoy". Empty when the S-57 class has no S-101 class.
    s101_class: []const u8,
    /// The instruction stream of the rules. Null when no rule ran or the
    /// rule gave no instructions.
    instructions: ?[]const u8,
    /// The display items of `instructions`, in instruction order.
    items: []items_mod.Item,
};

/// The time of each step of `feature`, in nanoseconds of the monotonic clock.
pub const Timings = struct {
    /// The S-57 writer: the check and the ISO 8211 records.
    write_ns: u64 = 0,
    /// The S-57 reader.
    parse_ns: u64 = 0,
    /// The S-57 to S-101 adapter.
    adapt_ns: u64 = 0,
    /// The rules of the catalogue.
    rules_ns: u64 = 0,
    /// The whole call. It includes the four steps and the decode of the items.
    total_ns: u64 = 0,
};

/// The result of `feature`.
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
    const adapted = try adapter.adaptCell(arena, &parsed);
    const t3 = now();
    const streams = try portray.portrayCellWithAdapted(arena, &parsed, adapted, opts.rules_dir, ctx);
    const t4 = now();

    // The reader keeps the record ID of each feature. Find each input
    // feature in the parsed cell by its ID.
    var by_rcid = std.AutoHashMap(u32, usize).init(arena);
    for (parsed.features, 0..) |f, i| try by_rcid.put(f.rcid, i);
    const classes = try arena.alloc([]const u8, parsed.features.len);
    @memset(classes, "");
    for (adapted) |ad| {
        if (ad.feature_index < classes.len) classes[ad.feature_index] = ad.code;
    }

    const out = try arena.alloc(FeatureResult, cell.features.len);
    for (cell.features, out) |f, *r| {
        r.* = .{ .s101_class = "", .instructions = null, .items = &.{} };
        const pi = by_rcid.get(f.rcid) orelse continue;
        r.s101_class = classes[pi];
        r.instructions = if (pi < streams.len) streams[pi] else null;
        if (r.instructions) |raw| r.items = try items_mod.items(arena, raw);
    }
    const t5 = now();
    return .{
        .features = out,
        .timings = .{
            .write_ns = t1 - t0,
            .parse_ns = t2 - t1,
            .adapt_ns = t3 - t2,
            .rules_ns = t4 - t3,
            .total_ns = t5 - t0,
        },
    };
}

fn now() u64 {
    const t = std.Io.Clock.awake.now(std.Io.Threaded.global_single_threaded.io());
    return @intCast(t.nanoseconds);
}
