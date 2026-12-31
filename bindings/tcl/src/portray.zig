//! The portrayal of one feature: `tile57::portray feature`, `tile57::portray
//! png`, and `$c portray INDEX`. The result is a dict:
//!
//!   features {FEATURE ...}   timings {write_ms parse_ms adapt_ms rules_ms total_ms}
//!
//! A FEATURE has the keys id, class, prim, s101 {class C attrs TREE others LIST},
//! instructions {{KEY VALUE} ...}, raw (the instruction text), items, and
//! trace. All keys are always there. TREE is a list of attributes: a simple
//! one is {code CODE complex 0 values {V ...}}, and a complex one is
//! {code CODE complex 1 instances {TREE ...}}. An event of the trace is a dict
//! with the key `event` first: rule, call, attr, spatial, emit, or err.

const std = @import("std");
const ztcl = @import("ztcl");
const tile57 = @import("tile57");
const binding = @import("binding.zig");

const Interp = ztcl.interp.Interp;
const Value = ztcl.value.Value;
const Error = ztcl.interp.Error;
const Cmd = ztcl.interp.Cmd;
const Mariner = tile57.Mariner;
const Description = tile57.enc.Description;
const strVal = binding.strVal;
const listVal = binding.listVal;

/// What the dict of a feature takes from its chart.
pub const Head = struct { id: Value, class: []const u8, prim: []const u8 };

/// The dict of `r`. `heads[i]` belongs to `r.features[i]`.
pub fn resultVal(it: *Interp, heads: []const Head, r: tile57.portray.Result) Error!Value {
    const feats = try it.alloc().alloc(Value, r.features.len);
    for (r.features, heads, feats) |f, h, *o| o.* = try featureVal(it, h, f);
    const t = r.timings;
    var times = std.ArrayList(Value).empty;
    for ([_][]const u8{ "write_ms", "parse_ms", "adapt_ms", "rules_ms", "total_ms" }, [_]u64{ t.write_ns, t.parse_ns, t.adapt_ns, t.rules_ns, t.total_ns }) |k, ns| {
        try times.append(it.alloc(), try strVal(it, k));
        try times.append(it.alloc(), .{ .double = @as(f64, @floatFromInt(ns)) / std.time.ns_per_ms });
    }
    return listVal(it, &.{
        try strVal(it, "features"), try listVal(it, feats),
        try strVal(it, "timings"),  try listVal(it, times.items),
    });
}

fn featureVal(it: *Interp, h: Head, f: tile57.portray.FeatureResult) Error!Value {
    const items = try it.alloc().alloc(Value, f.items.len);
    for (f.items, items) |x, *o| o.* = try listVal(it, &.{
        try strVal(it, "kind"),           try strVal(it, @tagName(x.kind)),
        try strVal(it, "id"),             try strVal(it, x.id),
        try strVal(it, "color"),          try strVal(it, x.color),
        try strVal(it, "viewing_group"),  try strVal(it, x.viewing_group),
        try strVal(it, "viewing_groups"), try strVal(it, x.viewing_groups),
        try strVal(it, "priority"),       .{ .int = x.priority },
        try strVal(it, "plane"),          try strVal(it, x.plane),
        try strVal(it, "instruction"),    .{ .int = x.instruction },
    });
    const events = try it.alloc().alloc(Value, f.trace.len);
    for (f.trace, events) |e, *o| o.* = try eventVal(it, e);
    const others = try it.alloc().alloc(Value, f.s101_others.len);
    for (f.s101_others, others) |x, *o| o.* = try listVal(it, &.{
        try strVal(it, "class"), try strVal(it, x.class),
        try strVal(it, "attrs"), try treeVal(it, x.attrs),
    });
    const raw = f.instructions orelse "";
    return listVal(it, &.{
        try strVal(it, "id"),           h.id,
        try strVal(it, "class"),        try strVal(it, h.class),
        try strVal(it, "prim"),         try strVal(it, h.prim),
        try strVal(it, "s101"),         try listVal(it, &.{ try strVal(it, "class"), try strVal(it, f.s101_class), try strVal(it, "attrs"), try treeVal(it, f.s101_attrs), try strVal(it, "others"), try listVal(it, others) }),
        try strVal(it, "instructions"), try binding.instructionList(it, raw),
        try strVal(it, "raw"),          try strVal(it, raw),
        try strVal(it, "items"),        try listVal(it, items),
        try strVal(it, "trace"),        try listVal(it, events),
    });
}

fn treeVal(it: *Interp, attrs: []const tile57.portray.Attribute) Error!Value {
    const out = try it.alloc().alloc(Value, attrs.len);
    for (attrs, out) |at, *o| {
        const parts = try it.alloc().alloc(Value, if (at.complex) at.instances.len else at.values.len);
        if (at.complex) {
            for (at.instances, parts) |x, *p| p.* = try treeVal(it, x);
        } else {
            for (at.values, parts) |x, *p| p.* = try strVal(it, x);
        }
        o.* = try listVal(it, &.{
            try strVal(it, "code"),                                    try strVal(it, at.code),
            try strVal(it, "complex"),                                 .{ .int = @intFromBool(at.complex) },
            try strVal(it, if (at.complex) "instances" else "values"), try listVal(it, parts),
        });
    }
    return listVal(it, out);
}

/// One event of a rule trace. The key `event` is the kind. An `attr` event
/// has `found` 0 and an empty `value` when the attribute has no value.
fn eventVal(it: *Interp, e: tile57.portray.TraceEvent) Error!Value {
    var kv = std.ArrayList(Value).empty;
    const a = it.alloc();
    try kv.appendSlice(a, &.{ try strVal(it, "event"), try strVal(it, @tagName(e)) });
    switch (e) {
        .rule => |x| try kv.appendSlice(a, &.{ try strVal(it, "name"), try strVal(it, x.name), try strVal(it, "source"), try strVal(it, x.source) }),
        .call => |x| try kv.appendSlice(a, &.{ try strVal(it, "name"), try strVal(it, x.name), try strVal(it, "source"), try strVal(it, x.source), try strVal(it, "line"), .{ .int = x.line } }),
        .attr => |x| try kv.appendSlice(a, &.{
            try strVal(it, "path"),  try strVal(it, x.path),
            try strVal(it, "code"),  try strVal(it, x.code),
            try strVal(it, "found"), .{ .int = @intFromBool(x.value != null) },
            try strVal(it, "value"), try strVal(it, x.value orelse ""),
        }),
        .spatial => |x| try kv.appendSlice(a, &.{ try strVal(it, "kind"), try strVal(it, x.kind), try strVal(it, "count"), .{ .int = x.count } }),
        .emit => |x| try kv.appendSlice(a, &.{ try strVal(it, "text"), try strVal(it, x.text) }),
        .err => |x| try kv.appendSlice(a, &.{ try strVal(it, "message"), try strVal(it, x.message) }),
    }
    return listVal(it, kv.items);
}

/// The value of `-trace`: 0 or 1.
pub fn traceArg(it: *Interp, v: Value) Error!bool {
    const n = v.asInt() orelse 2;
    if (n != 0 and n != 1) return it.failCode("TILE57 BADARG", "bad -trace \"{s}\": must be 0 or 1", .{try it.str(v)});
    return n == 1;
}

/// The chart of a description: its parsed form and its builder.
const Chart = struct {
    desc: Description,
    builder: tile57.enc.Builder,

    /// An error names the feature and the field of the description.
    fn init(it: *Interp, arena: std.mem.Allocator, json: []const u8) Error!Chart {
        var detail: tile57.enc.Detail = .{};
        const desc = Description.parse(arena, json, &detail) catch |e| return bad(it, &detail, e);
        return .{ .desc = desc, .builder = desc.builder(arena, &detail) catch |e| return bad(it, &detail, e) };
    }

    /// The error of a call that failed with `e` on this chart. A chart that
    /// the writer refuses gives the text of the writer.
    fn fail(self: *Chart, it: *Interp, arena: std.mem.Allocator, e: anyerror) Error {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        var detail: tile57.enc.Detail = .{};
        _ = tile57.enc.writeCell(arena, self.builder.cell(), &detail) catch |we| return bad(it, &detail, we);
        return it.failCode("TILE57 RENDER", "the portrayal failed: {s}", .{@errorName(e)});
    }
};

fn bad(it: *Interp, detail: *const tile57.enc.Detail, e: anyerror) Error {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    return it.failCode("TILE57 BADARG", "{s}", .{if (detail.text.len > 0) detail.text else @errorName(e)});
}

/// `tile57::_portray feature JSON TRACE MARINER`
/// `tile57::_portray png JSON PARAMS MARINER`
/// JSON is a cell description. PARAMS is a dict with the keys size, zoom,
/// ratio, palette, ground, at, and draw. MARINER is a dict of settings.
pub fn cmdPortray(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 5) return it.wrongArgs("tile57::_portray op json trace|params mariner");
    const op = try it.str(argv[1]);
    const is_png = std.mem.eql(u8, op, "png");
    if (!is_png and !std.mem.eql(u8, op, "feature")) return it.failCode("TILE57 BADARG", "bad op \"{s}\": must be feature or png", .{op});
    var arena = std.heap.ArenaAllocator.init(binding.of(it).opts.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var chart = try Chart.init(it, a, try it.str(argv[2]));
    if (is_png) return png(it, a, &chart, argv[3], argv[4]);

    const traced = try traceArg(it, argv[3]);
    var m: Mariner = .{};
    try binding.applyDict(it, Mariner, &m, argv[4]);
    const ctx = try tile57.portray.marinerContext(a, m);
    const r = tile57.portray.feature(a, chart.builder.cell(), ctx, .{ .trace = traced }) catch |e| return chart.fail(it, a, e);
    const heads = try a.alloc(Head, chart.desc.features.len);
    for (chart.desc.features, heads) |f, *h| h.* = .{ .id = try strVal(it, f.id), .class = f.class, .prim = @tagName(f.prim()) };
    return resultVal(it, heads, r);
}

fn png(it: *Interp, a: std.mem.Allocator, chart: *Chart, params: Value, mariner: Value) Error!Value {
    var p: tile57.portray.PngParams = .{};
    try binding.applyDict(it, Mariner, &p.mariner, mariner);
    p.palette = switch (p.mariner.scheme) {
        .day => .day,
        .dusk => .dusk,
        .night => .night,
    };
    const kv = try it.list(params);
    if (kv.len % 2 != 0) return it.failCode("TILE57 BADARG", "parameters need key value pairs", .{});
    var i: usize = 0;
    while (i < kv.len) : (i += 2) {
        const key = try it.str(kv[i]);
        const v = kv[i + 1];
        const eql = std.mem.eql;
        if (eql(u8, key, "size")) {
            const wh = try pair(it, key, v, "{width height}");
            for (wh) |x| if (!(x >= 1 and x <= tile57.portray.MAX_PNG_PX))
                return it.failCode("TILE57 BADARG", "bad -size \"{s}\": must be 1 to {d} px on each side", .{ try it.str(v), tile57.portray.MAX_PNG_PX });
            p.px_w = @intFromFloat(@round(wh[0]));
            p.px_h = @intFromFloat(@round(wh[1]));
        } else if (eql(u8, key, "at")) {
            p.at = try pair(it, key, v, "{lon lat}");
        } else if (eql(u8, key, "zoom")) {
            p.zoom = try number(it, key, v);
        } else if (eql(u8, key, "ratio")) {
            p.pixel_ratio = try number(it, key, v);
        } else if (eql(u8, key, "palette")) {
            const s = try it.str(v);
            p.palette = std.meta.stringToEnum(tile57.render.resolve.PaletteId, s) orelse
                return it.failCode("TILE57 BADARG", "bad -palette \"{s}\": must be day, dusk, or night", .{s});
        } else if (eql(u8, key, "ground")) {
            const g = try it.str(v);
            p.ground = if (g.len == 0) null else try a.dupe(u8, g);
        } else if (eql(u8, key, "draw")) {
            const ids = try it.list(v);
            const draw = try a.alloc(u32, ids.len);
            for (ids, draw) |x, *o| {
                const id = try it.str(x);
                o.* = for (chart.desc.features, 0..) |f, fi| {
                    if (std.mem.eql(u8, f.id, id)) break @intCast(fi);
                } else return it.failCode("TILE57 BADARG", "bad -draw: no feature \"{s}\"", .{id});
            }
            p.draw = draw;
        } else return it.failCode("TILE57 BADARG", "unknown parameter \"{s}\"", .{key});
    }
    const cell = chart.builder.cell();
    var buf: [160]u8 = undefined;
    if (tile57.portray.pngFault(&buf, p, cell.features.len)) |text| return it.failCode("TILE57 BADARG", "{s}", .{text});
    return binding.bytesVal(it, tile57.portray.png(a, cell, p) catch |e| return chart.fail(it, a, e));
}

fn number(it: *Interp, key: []const u8, v: Value) Error!f64 {
    const x = v.asNumber() orelse return it.failCode("TILE57 BADARG", "bad -{s} \"{s}\": must be a number", .{ key, try it.str(v) });
    return if (x == .int) @floatFromInt(x.int) else x.double;
}

fn pair(it: *Interp, key: []const u8, v: Value, form: []const u8) Error![2]f64 {
    const l = try it.list(v);
    if (l.len != 2) return it.failCode("TILE57 BADARG", "bad -{s} \"{s}\": must be {s}", .{ key, try it.str(v), form });
    return .{ try number(it, key, l[0]), try number(it, key, l[1]) };
}
