//! A pass keeps the ID of each representative until every stream is checked.
//! A comparison must see both answers on the same adapted inputs.
const std = @import("std");
const native = @import("native.zig");
const context = @import("context.zig");
pub const engine = @import("rule_options").engine;
const Allocator = std.mem.Allocator;

pub fn checkRequest(dir: []const u8, tracing: bool) !void {
    if (engine == .zig) {
        if (dir.len != 0) return error.ExternalRulesRequireLua;
        if (tracing) return error.TraceRequiresLua;
    }
}

/// Render all representatives. Declining even one row fails the request.
/// `reference` holds Lua's result only in comparison builds.
pub fn rows(a: Allocator, adapted: anytype, edges: []const bool, result: [][]const u8, settings: context.Context, reference: ?[]const []const u8) !void {
    const rest = try native.prepare(a, adapted, edges, result, .fromContext(settings));
    if (reference) |expected| {
        const report = native.Comparison.check(expected, result);
        if (report.first_difference) |i| {
            std.log.warn("rule mismatch in {s}, feature {d}, ID {d}, byte {d}", .{ adapted[i].code, adapted[i].feature_index, i, report.offset });
        }
        if (report.different != 0) return error.PortrayalMismatch;
    }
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
    try rows(scratch, adapted, edges, out, settings, expected);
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
        settings.contours.safety = danger.safety_contour;
        settings.safety_depth = danger.safety_depth;
        settings.shallow_water_dangers = danger.shallow_water_dangers;
        if (ctx.by_edge[i]) {
            if (!std.mem.eql(u8, ctx.adapted[i].primitive, "Surface") or !std.mem.eql(u8, ctx.adapted[i].code, "Obstruction")) return error.UnsupportedPortrayalRule;
            settings.mixed_accuracy = true;
        }
        const stream = native.render(&scratch, i, ctx.adapted[i], settings) catch return error.UnsupportedPortrayalRule;
        if (stream.len == 0) return error.UnsupportedPortrayalRule;
        if (compare_only) {
            if (!std.mem.eql(u8, ctx.results[i], stream)) return error.PortrayalMismatch;
        } else {
            ctx.results[i] = try ctx.arena.dupe(u8, stream);
        }
    }
}
