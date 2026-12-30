//! A pass keeps the ID of each representative until every stream is checked.
//! A comparison must see both answers on the same adapted inputs.
const std = @import("std");
const native = @import("native.zig");
const context = @import("context.zig");
pub const engine = @import("rule_options").engine;
const digits = @import("rules/common.zig").digits;
const Allocator = std.mem.Allocator;

pub const has_lua = @import("rule_options").lua;

/// The engine for one request. The trace shows the lines of the Lua rules, and
/// a folder of own rules has Lua, so these two always run them.
pub fn choose(dir: []const u8, tracing: bool) error{ ExternalRulesRequireLua, TraceRequiresLua }!@TypeOf(engine) {
    if (dir.len != 0) return if (has_lua) .lua else error.ExternalRulesRequireLua;
    if (!tracing or engine != .zig) return engine;
    if (!has_lua) return error.TraceRequiresLua;
    if (!told.swap(true, .monotonic)) std.log.info("the rule trace uses the Lua rules", .{});
    return .lua;
}

var told: std.atomic.Value(bool) = .init(false);

/// The most objects that one pass names in its warnings.
const most_named = 5;

/// Draw all representatives. An object that its rule cannot read shows the
/// mark of an unknown object, and a warning names it.
pub fn rows(a: Allocator, adapted: anytype, edges: []const bool, result: [][]const u8, settings: context.Context) !void {
    const unread = try native.drawAll(a, adapted, edges, result, .fromContext(settings));
    for (unread[0..@min(unread.len, most_named)]) |id| {
        std.log.warn("the rule of {s} cannot read feature {d}, so it shows the mark of an unknown object", .{ adapted[id].code, adapted[id].feature_index });
    }
    if (unread.len > most_named) std.log.warn("{d} more objects show the mark of an unknown object", .{unread.len - most_named});
}

/// A comparison build is strict: a row that a rule cannot read is an error too.
fn check(a: Allocator, adapted: anytype, edges: []const bool, result: [][]const u8, settings: context.Context, expected: []const []const u8) !void {
    const rest = try native.prepare(a, adapted, edges, result, .fromContext(settings));
    const report = native.Comparison.check(expected, result);
    if (report.first_difference) |i| {
        std.log.warn("rule mismatch in {s}, feature {d}, ID {d}, byte {d}", .{ adapted[i].code, adapted[i].feature_index, i, report.offset });
    }
    if (report.different != 0) return error.PortrayalMismatch;
    if (rest != .none) {
        const id = if (rest == .subset) rest.subset[0] else 0;
        std.log.warn("unsupported rule {s}, feature {d}, ID {d}", .{ adapted[id].code, adapted[id].feature_index, id });
        return error.UnsupportedPortrayalRule;
    }
}

pub fn compare(a: Allocator, adapted: anytype, edges: []const bool, expected: []const []const u8, settings: context.Context) !void {
    var temporary = std.heap.ArenaAllocator.init(a);
    defer temporary.deinit();
    const scratch = temporary.allocator();
    const out = try scratch.alloc([]const u8, expected.len);
    try check(scratch, adapted, edges, out, settings, expected);
}

/// Danger jobs stride the same array on several threads. Each owns its
/// slots alone, including in the comparison build. Never read a sibling.
pub fn dangers(ctx: anytype, compare_only: bool) !void {
    std.debug.assert(ctx.step > 0 and ctx.first < ctx.step);
    std.debug.assert(ctx.settings.len == ctx.adapted.len);
    const base = native.Settings.fromContext(context.Context.bake);
    var i = ctx.first;
    while (i < ctx.adapted.len) : (i += ctx.step) {
        var scratch = native.Stream{};
        const danger = ctx.settings[i];
        var settings = base;
        settings.contours.safety = digits(danger.safety_contour, 10);
        settings.safety_depth = digits(danger.safety_depth, 10);
        settings.shallow_water_dangers = danger.shallow_water_dangers;
        if (ctx.by_edge[i]) {
            settings.mixed_accuracy = true;
        }
        const drawn = native.render(&scratch, i, ctx.adapted[i], settings) catch |e| switch (e) {
            error.OutOfMemory => return e,
            error.Unsupported => "",
        };
        if (compare_only and drawn.len == 0) return error.UnsupportedPortrayalRule;
        const stream = if (drawn.len != 0) drawn else try native.mark(ctx.arena, ctx.adapted[i], settings);
        if (compare_only) {
            if (!std.mem.eql(u8, ctx.results[i], stream)) return error.PortrayalMismatch;
        } else {
            ctx.results[i] = try ctx.arena.dupe(u8, stream);
        }
    }
}
