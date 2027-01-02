//! The `tile57::` commands of the ztcl interpreter, on the Zig API of
//! tile57 (src/tile57.zig).
//!
//! A program calls `register` once for each interpreter, and `unregister`
//! before it frees the interpreter. The Tcl part (tile57.tcl, embedded)
//! gives the commands that a script uses:
//!
//!   tile57::version
//!   tile57::chart open PATH          ;# a handle command
//!   tile57::chart open -bytes BYTES  ;# the same, from bytes in memory
//!   tile57::mariner defaults         ;# dict of the mariner settings
//!   tile57::bake chart PATH          ;# the archive bytes of one chart
//!
//! The handle command of a chart has these methods:
//!
//!   $c info                          ;# dict: path, kind, features
//!   $c png -at {LON LAT} -zoom Z -size {W H} ?-mariner DICT?
//!   $c ppm -at {LON LAT} -zoom Z -size {W H} ?-mariner DICT?
//!                                    ;# the same picture as raw pixels
//!   $c query -at {LON LAT} ?-zoom Z? ?-mariner DICT?
//!                                   ;# pick records: {class C attrs DICT}
//!   $c close
//!
//! A chart from an S-57 cell also has the methods of its features:
//!
//!   $c features ?CLASS?              ;# feature indexes
//!   $c feature INDEX                 ;# dict: class, prim, attrs
//!   $c settings ?DICT?               ;# the portrayal context
//!   $c portray -feature INDEX        ;# drawing instructions: {KEY VALUE} pairs
//!   $c portray INDEX ?-trace 0|1? ?-mariner DICT?
//!                                    ;# the dict of tile57::portray feature
//!   $c at LON LAT ZOOM               ;# indexes of the features at a point
//!
//! The catalogue, the raw source data, and the compositor:
//!
//!   tile57::symbology list           ;# each item; a pattern has its cell in mm
//!   tile57::symbology png KIND ID ?-option value ...?
//!                                    ;# BADARG over a limit or the pattern cap
//!   tile57::enc charts PATH          ;# the charts of a cell or a folder
//!   tile57::enc features ?-bytes? PATH|BYTES CLASSES ;# GeoJSON as a dict
//!   tile57::enc objects ?-bytes? PATH|BYTES CLASSES ;# a point and words for each
//!   tile57::enc attributes CLASS     ;# the attributes of an S-57 class
//!   tile57::enc attribute ACRONYM    ;# one S-57 attribute
//!   tile57::compose open ?-partition BYTES? CHART ... ;# a handle command
//!
//! The portrayal of features that the script describes (portray.zig has the
//! form of the result), and the times of the last calls (stats.zig):
//!
//!   tile57::portray feature -spec JSON ?-mariner DICT? ?-trace 0|1?
//!   tile57::portray png -spec JSON ?-size {W H}? ?-zoom Z? ?-ground TOKEN? ...
//!   tile57::stats ?-reset?           ;# the last 200 calls: {cmd C ms MS bytes N ok 0|1}
//!
//! A compositor borrows its charts: close it before its charts. Its
//! handle has the methods meta, png, ppm, query, and close.
//!
//! Bytes cross as byte arrays of ztcl: a PNG goes straight into
//! `image create photo -data`. A call that fails gives a Tcl error with
//! the error code {TILE57 KIND}, where KIND is OPEN, PARSE, DENIED,
//! BADARG, SETTING, RENDER, UNKNOWN_CLASS, or UNKNOWN_ATTRIBUTE. A call that has nothing to give (an empty
//! portrayal) gives an empty result, not an error.
//!
//! Lifetime and threads: the charts belong to the interpreter, and
//! `unregister` closes each chart that is still open. The binding is not
//! synchronized: use an interpreter and its charts from one thread.

const std = @import("std");
const ztcl = @import("ztcl");
const tile57 = @import("tile57");
const display = @import("display.zig");
const portray = @import("portray.zig");
const stats = @import("stats.zig");

const Interp = ztcl.interp.Interp;
const Value = ztcl.value.Value;
const Error = ztcl.interp.Error;
const Cmd = ztcl.interp.Cmd;
const s57 = tile57.formats.s57;
const catalogue = tile57.formats.s101.catalogue;
const adapter = tile57.formats.s101.adapter;
const Mariner = tile57.Mariner;

/// The Tcl part of the package.
pub const script = @embedFile("tile57.tcl");

/// What a program allows. A path that `read` refuses gives the error
/// {TILE57 DENIED}. With no `read`, each path is allowed.
pub const Options = struct {
    io: std.Io,
    /// The memory of the charts.
    gpa: std.mem.Allocator,
    read: ?*const fn (ctx: ?*anyopaque, real_path: []const u8) bool = null,
    read_ctx: ?*anyopaque = null,
    /// The largest file or byte array that a chart opens.
    max_bytes: usize = 512 << 20,
};

/// The object class code of SOUNDG.
pub const objl_soundg: u16 = 129;

/// The largest side of a picture, in pixels.
pub const MAX_PX: u32 = 8192;

/// The forms of the picture of a view, by the name of the method.
const Picture = enum {
    png,
    ppm,

    fn output(p: Picture) tile57.render.pixel.Output {
        return switch (p) {
            .png => .png,
            .ppm => .ppm,
        };
    }
};

/// One open chart.
const ChartH = struct {
    path: []const u8,
    arena: std.heap.ArenaAllocator,
    /// The files of a source chart: the base and the updates beside it.
    files: tile57.source.Files = .{ .base = "" },
    /// The parsed chart, for a source chart in either format. The updates that
    /// follow the base are in it.
    cell: ?s57.Cell = null,
    /// What is in the chart, and each update that is not.
    report: ?tile57.source.Report = null,
    ctx: tile57.portray.Context = .{},
    /// The text of `ctx.preferred_language`, when the script gave one.
    language: [3:0]u8 = "eng".*,
    /// Holds `portrayal` and `line_cuts` alone, so that a change of ctx frees them.
    drawn: std.heap.ArenaAllocator,
    /// The portrayal for `ctx`, by feature index. Null after a change of ctx.
    portrayal: ?[]const ?[]const u8 = null,
    /// The lines of `portrayal` that another line hides in part.
    line_cuts: ?tile57.scene.shared_edges.Cuts = null,
    /// The chart for `png` and `query`. A cell opens it at the first use.
    chart: ?*tile57.Chart = null,
    /// The open compositors that hold this chart.
    borrows: u32 = 0,

    fn close(h: *ChartH) void {
        if (h.chart) |c| c.deinit();
        h.drawn.deinit();
        h.arena.deinit();
    }

    /// Takes `ctx`. With the values that it has, the portrayal stays.
    fn set(h: *ChartH, ctx: tile57.portray.Context) void {
        if (sameContext(h.ctx, ctx)) return;
        // By value: the text can be `language` itself.
        const language = ctx.preferred_language[0..3].*;
        @memcpy(h.language[0..3], &language);
        h.ctx = ctx;
        h.ctx.preferred_language = &h.language;
        h.forget();
    }

    fn forget(h: *ChartH) void {
        h.portrayal = null;
        h.line_cuts = null;
        _ = h.drawn.reset(.free_all);
    }
};

fn sameContext(a: tile57.portray.Context, b: tile57.portray.Context) bool {
    const info = @typeInfo(tile57.portray.Context).@"struct";
    inline for (info.field_names, info.field_types) |name, T| {
        const x = @field(a, name);
        const y = @field(b, name);
        if (!(if (T == [:0]const u8) std.mem.eql(u8, x, y) else x == y)) return false;
    }
    return true;
}

pub const Binding = struct {
    opts: Options,
    charts: std.ArrayList(?*ChartH) = .empty,
    composers: std.ArrayList(?*ComposeH) = .empty,
    stats: stats.Ring = .{},

    fn closeAll(b: *Binding) void {
        for (b.composers.items) |*slot| if (slot.*) |h| {
            closeCompose(b, h);
            slot.* = null;
        };
        b.composers.deinit(b.opts.gpa);
        for (b.charts.items) |*slot| if (slot.*) |h| {
            h.close();
            b.opts.gpa.destroy(h);
            slot.* = null;
        };
        b.charts.deinit(b.opts.gpa);
    }
};

/// The binding of each interpreter. A native command of ztcl has no data of
/// its own, and `it.user` belongs to the program (ztk keeps its app there).
var bindings: std.AutoHashMapUnmanaged(*Interp, *Binding) = .empty;
var bindings_gpa: ?std.mem.Allocator = null;

pub fn of(it: *Interp) *Binding {
    return bindings.get(it).?;
}

/// Adds the `tile57::` commands to `it`, and runs the Tcl part.
pub fn register(it: *Interp, opts: Options) !void {
    const gpa = bindings_gpa orelse blk: {
        bindings_gpa = std.heap.page_allocator;
        break :blk std.heap.page_allocator;
    };
    const b = try opts.gpa.create(Binding);
    errdefer opts.gpa.destroy(b);
    b.* = .{ .opts = opts };
    try bindings.put(gpa, it, b);
    errdefer _ = bindings.remove(it);
    try it.register("tile57::_chart", stats.timed("chart", cmdChart));
    try it.register("tile57::_version", stats.timed("version", cmdVersion));
    try it.register("tile57::_mariner", stats.timed("mariner", cmdMariner));
    try it.register("tile57::_bake", stats.timed("bake", cmdBake));
    try it.register("tile57::_symbology", stats.timed("symbology", cmdSymbology));
    try it.register("tile57::_enc", stats.timed("enc", cmdEnc));
    try it.register("tile57::_compose", stats.timed("compose", cmdCompose));
    try it.register("tile57::_portray", stats.timed("portray", portray.cmdPortray));
    try it.register("tile57::_stats", stats.cmdStats);
    _ = try it.eval(script);
}

/// Closes the charts of `it` and forgets it. Call it before `it.deinit`.
pub fn unregister(it: *Interp) void {
    const kv = bindings.fetchRemove(it) orelse return;
    const b = kv.value;
    b.closeAll();
    b.opts.gpa.destroy(b);
}

// ---- values ---------------------------------------------------------------------

pub fn strVal(it: *Interp, s: []const u8) Error!Value {
    return .{ .str = try it.alloc().dupe(u8, s) };
}

pub fn listVal(it: *Interp, items: []const Value) Error!Value {
    return ztcl.value.newList(it.alloc(), items);
}

/// A byte array with a copy of `b`: the value keeps its slice, and the
/// caller frees `b`.
pub fn bytesVal(it: *Interp, b: []const u8) Error!Value {
    if (b.len == 0) return Value.empty;
    return ztcl.value.newBytes(it.alloc(), try it.alloc().dupe(u8, b));
}

/// The bytes of a byte array, or of a string with one byte for each
/// character below 256.
fn bytesArg(it: *Interp, v: Value) Error![]const u8 {
    if (v == .bytes) return v.bytes.data;
    const s = try it.str(v);
    var out = std.ArrayList(u8).empty;
    var view = std.unicode.Utf8View.init(s) catch return it.failCode("TILE57 BADARG", "the bytes are not a byte array", .{});
    var cps = view.iterator();
    while (cps.nextCodepoint()) |c| {
        if (c > 0xff) return it.failCode("TILE57 BADARG", "the bytes have a character above U+00FF", .{});
        try out.append(it.alloc(), @intCast(c));
    }
    return out.items;
}

// ---- tile57::_version, _mariner, _bake ----------------------------------------------

/// `tile57::_version`
fn cmdVersion(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 1) return it.wrongArgs("tile57::version");
    return strVal(it, tile57.version);
}

/// The value of a field of a settings struct, or null for a field that has
/// no Tcl form.
fn fieldVal(it: *Interp, comptime T: type, v: T) Error!?Value {
    return switch (@typeInfo(T)) {
        .bool => .{ .int = @intFromBool(v) },
        .float => .{ .double = v },
        .int => .{ .int = @intCast(v) },
        .@"enum" => try strVal(it, @tagName(v)),
        .optional => |o| if (v) |x| try fieldVal(it, o.child, x) else try strVal(it, "auto"),
        else => if (T == [:0]const u8) try strVal(it, v) else null,
    };
}

fn setField(it: *Interp, comptime T: type, dst: *T, key: []const u8, v: Value) Error!void {
    switch (@typeInfo(T)) {
        .bool => dst.* = (v.asInt() orelse return badSetting(it, key, v)) != 0,
        .float => {
            const n = v.asNumber() orelse return badSetting(it, key, v);
            const x: f64 = if (n == .int) @floatFromInt(n.int) else n.double;
            if (!std.math.isFinite(x)) return badSetting(it, key, v);
            dst.* = @floatCast(x);
        },
        .int => dst.* = std.math.cast(T, v.asInt() orelse return badSetting(it, key, v)) orelse return it.failCode("TILE57 SETTING", "setting \"{s}\" is out of range", .{key}),
        .@"enum" => {
            const s = try it.str(v);
            dst.* = std.meta.stringToEnum(T, s) orelse return badSetting(it, key, v);
        },
        .optional => |o| {
            const s = try it.str(v);
            if (std.mem.eql(u8, s, "auto")) {
                dst.* = null;
            } else {
                var x: o.child = undefined;
                try setField(it, o.child, &x, key, v);
                dst.* = x;
            }
        },
        else => {
            // A language code of ISO 639-2: 3 lower case letters.
            const text = T == [:0]const u8 or T == []const u8;
            if (!text or !std.mem.eql(u8, key, "preferred_language")) return it.failCode("TILE57 SETTING", "setting \"{s}\" cannot be set", .{key});
            const s = try it.str(v);
            if (s.len != 3) return badSetting(it, key, v);
            for (s) |c| if (!std.ascii.isLower(c)) return badSetting(it, key, v);
            if (text) dst.* = try it.alloc().dupeSentinel(u8, s, 0);
        },
    }
}

fn badSetting(it: *Interp, key: []const u8, v: Value) Error {
    return it.failCode("TILE57 SETTING", "bad value \"{s}\" for the setting \"{s}\"", .{ try it.str(v), key });
}

/// Sets the fields of `dict` on `s`.
pub fn applyDict(it: *Interp, comptime S: type, s: *S, dict: Value) Error!void {
    const kv = try it.list(dict);
    if (kv.len % 2 != 0) return it.failCode("TILE57 SETTING", "settings need key value pairs", .{});
    var i: usize = 0;
    outer: while (i < kv.len) : (i += 2) {
        const key = try it.str(kv[i]);
        const info = @typeInfo(S).@"struct";
        inline for (info.field_names, info.field_types) |name, T| {
            if (std.mem.eql(u8, name, key)) {
                try setField(it, T, &@field(s, name), key, kv[i + 1]);
                continue :outer;
            }
        }
        return it.failCode("TILE57 SETTING", "unknown setting \"{s}\"", .{key});
    }
}

fn dictOf(it: *Interp, comptime S: type, s: S) Error!Value {
    var items = std.ArrayList(Value).empty;
    const info = @typeInfo(S).@"struct";
    inline for (info.field_names, info.field_types) |name, T| {
        if (try fieldVal(it, T, @field(s, name))) |v| {
            try items.append(it.alloc(), try strVal(it, name));
            try items.append(it.alloc(), v);
        }
    }
    return listVal(it, items.items);
}

/// `tile57::_mariner defaults`
fn cmdMariner(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2 or !std.mem.eql(u8, try it.str(argv[1]), "defaults")) return it.wrongArgs("tile57::mariner defaults");
    return dictOf(it, Mariner, .{});
}

/// The real path of `path`, when the program allows a read of it.
fn readablePath(it: *Interp, b: *Binding, path: []const u8) Error![]const u8 {
    // In a program with the files of the host, `cd` moves the folder of the
    // interpreter, and not that of the process.
    const full = if (it.fs.host) (try ztcl.fsroot.normal(it, path)) orelse path else path;
    const real = std.Io.Dir.cwd().realPathFileAlloc(b.opts.io, full, it.alloc()) catch |e|
        return it.failCode("TILE57 OPEN", "cannot open \"{s}\": {s}", .{ path, tile57.errorText(e) });
    if (b.opts.read) |ok| if (!ok(b.opts.read_ctx, real)) return it.failCode("TILE57 DENIED", "the program does not allow a read of \"{s}\"", .{path});
    return real;
}

/// `tile57::_bake chart PATH`: the archive bytes of the chart PATH and its
/// updates.
fn cmdBake(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 3 or !std.mem.eql(u8, try it.str(argv[1]), "chart")) return it.wrongArgs("tile57::bake chart path");
    const real = try readablePath(it, of(it), try it.str(argv[2]));
    const out = tile57.bake.chartBytes(real, null) catch |e|
        return it.failCode("TILE57 PARSE", "cannot bake \"{s}\": {s}", .{ real, tile57.errorText(e) });
    const bytes = out orelse return Value.empty;
    defer tile57.freeBytes(bytes);
    return bytesVal(it, bytes);
}

// ---- tile57::_chart ---------------------------------------------------------------

fn chartArg(it: *Interp, v: Value) Error!*ChartH {
    const b = of(it);
    const id = try it.int(v);
    if (id < 0 or id >= b.charts.items.len) return it.failCode("TILE57 BADARG", "no chart {d}", .{id});
    return b.charts.items[@intCast(id)] orelse it.failCode("TILE57 BADARG", "no chart {d}", .{id});
}

fn cellOf(it: *Interp, h: *ChartH) Error!*s57.Cell {
    if (h.cell) |*c| return c;
    return it.failCode("TILE57 BADARG", "\"{s}\" is a baked archive: it has no features", .{h.path});
}

fn featureArg(it: *Interp, cell: *s57.Cell, v: Value) Error!usize {
    const i = try it.int(v);
    if (i < 0 or i >= cell.features.len) return it.failCode("TILE57 BADARG", "no feature {d}", .{i});
    return @intCast(i);
}

fn primName(p: u8) []const u8 {
    return switch (p) {
        1 => "point",
        2 => "line",
        3 => "area",
        else => "none",
    };
}

/// The S-57 acronym of a class. The portrayal catalogue does not have the
/// collection classes (C_AGGR, C_ASSO, C_STAC).
fn acronymOf(objl: u16) ?[]const u8 {
    if (catalogue.acronymByObjl(objl)) |c| return c;
    for (s57.write.extra_objects) |e| if (e[0] == objl) return e[1];
    return null;
}

pub fn className(it: *Interp, f: s57.Feature) Error![]const u8 {
    if (acronymOf(f.objl)) |c| return c;
    return std.fmt.allocPrint(it.alloc(), "?{d}", .{f.objl});
}

/// The class of a feature: the S-101 class of a native chart, else the S-57
/// acronym.
pub fn classOf(it: *Interp, cell: *const s57.Cell, fi: usize) Error![]const u8 {
    if (cell.pick_class) |names| return names[fi];
    return className(it, cell.features[fi]);
}

/// The attributes of a feature as a flat list ACRONYM VALUE ... An attribute
/// that the chart gives with no value (not known, S-57 Part 3, 2.1) has the
/// value "". One that the catalogue does not know has the name "ATTR" and its code.
fn attrList(it: *Interp, f: s57.Feature) Error!Value {
    var items = std.ArrayList(Value).empty;
    var name: [9]u8 = undefined;
    for (f.attrs) |at| {
        const acr = catalogue.attrName(&name, at.code);
        const v = std.mem.trim(u8, at.value, " \t\r\n");
        if (v.len == 0) continue;
        try items.append(it.alloc(), try strVal(it, acr));
        try items.append(it.alloc(), try strVal(it, v));
    }
    for (f.unknown) |code| {
        const acr = catalogue.attrName(&name, code);
        try items.append(it.alloc(), try strVal(it, acr));
        try items.append(it.alloc(), Value.empty);
    }
    return listVal(it, items.items);
}

fn portrayal(it: *Interp, h: *ChartH, cell: *s57.Cell) Error![]const ?[]const u8 {
    if (h.portrayal) |p| return p;
    // A run that fails leaves nothing behind.
    errdefer h.forget();
    const p = tile57.portray.cell(h.drawn.allocator(), cell, if (std.c.getenv("TILE57_S101_RULES")) |d| std.mem.span(d) else "", h.ctx) catch |e|
        return it.failCode("TILE57 RENDER", "the portrayal failed: {s}", .{tile57.errorText(e)});
    h.portrayal = p;
    h.line_cuts = tile57.scene.shared_edges.build(h.drawn.allocator(), cell, .{ .base = p }) catch null;
    return p;
}

/// The instruction text as a list of {KEY VALUE} pairs, in order. A bare
/// KEY (as `AlertReference`) has the value "".
pub fn instructionList(it: *Interp, raw: []const u8) Error!Value {
    var items = std.ArrayList(Value).empty;
    var parts = std.mem.splitScalar(u8, raw, ';');
    while (parts.next()) |part| {
        if (part.len == 0) continue;
        const colon = std.mem.indexOfScalar(u8, part, ':');
        const k = if (colon) |c| part[0..c] else part;
        const v = if (colon) |c| part[c + 1 ..] else "";
        try items.append(it.alloc(), try listVal(it, &.{ try strVal(it, k), try strVal(it, v) }));
    }
    return listVal(it, items.items);
}

/// The attributes in the JSON object `text` as a flat list NAME VALUE ..., by
/// name. The value of a complex attribute stays JSON.
fn attrsOfJson(it: *Interp, text: []const u8) Error!Value {
    var flat = std.ArrayList(Value).empty;
    if (text.len == 0) return listVal(it, &.{});
    var arena = std.heap.ArenaAllocator.init(of(it).opts.gpa);
    defer arena.deinit();
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), text, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return it.failCode("TILE57 PARSE", "the engine gave JSON that does not parse", .{}),
    };
    if (parsed == .object) {
        var keys = std.ArrayList([]const u8).empty;
        var ki = parsed.object.iterator();
        while (ki.next()) |e| try keys.append(it.alloc(), e.key_ptr.*);
        std.mem.sort([]const u8, keys.items, {}, struct {
            fn lt(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.lessThan(u8, x, y);
            }
        }.lt);
        for (keys.items) |k| {
            const v = parsed.object.get(k).?;
            const value = switch (v) {
                .string => |x| x,
                else => try std.json.Stringify.valueAlloc(it.alloc(), v, .{}),
            };
            try flat.append(it.alloc(), try strVal(it, k));
            try flat.append(it.alloc(), try strVal(it, value));
        }
    }
    return listVal(it, flat.items);
}

const QueryAcc = struct {
    it: *Interp,
    items: std.ArrayList(Value) = .empty,
    failed: bool = false,

    fn feature(ctx: ?*anyopaque, cls: [*]const u8, cls_len: usize, attrs: [*]const u8, attrs_len: usize, _: [*]const u8, _: usize) callconv(.c) void {
        const self: *QueryAcc = @ptrCast(@alignCast(ctx.?));
        self.add(cls[0..cls_len], attrs[0..attrs_len]) catch {
            self.failed = true;
        };
    }

    fn add(self: *QueryAcc, cls: []const u8, attrs_json: []const u8) !void {
        const it = self.it;
        const rec = try listVal(it, &.{
            try strVal(it, "class"), try strVal(it, cls),
            try strVal(it, "attrs"), try attrsOfJson(it, attrs_json),
        });
        try self.items.append(it.alloc(), rec);
    }
};

/// The chart of `h` for a picture or a query.
fn renderChart(it: *Interp, h: *ChartH) Error!*tile57.Chart {
    if (h.chart) |c| return c;
    h.chart = tile57.Chart.openFiles(h.files, null) catch |e|
        return it.failCode("TILE57 OPEN", "cannot open \"{s}\": {s}", .{ h.path, tile57.errorText(e) });
    return h.chart.?;
}

fn isPmtiles(bytes: []const u8) bool {
    return std.mem.startsWith(u8, bytes, "PMTiles");
}

/// Opens a chart from `files`, which `h.arena` owns: a baked archive, or a
/// source chart in either format. It frees `h` when it fails.
fn openChart(it: *Interp, b: *Binding, h: *ChartH, files: tile57.source.Files) Error!Value {
    openFiles(h, files) catch |e| {
        const text = it.failCode("TILE57 PARSE", "cannot open \"{s}\": {s}", .{ h.path, tile57.errorText(e) });
        h.close();
        b.opts.gpa.destroy(h);
        return text;
    };
    b.charts.append(b.opts.gpa, h) catch return error.OutOfMemory;
    return .{ .int = @intCast(b.charts.items.len - 1) };
}

fn openFiles(h: *ChartH, files: tile57.source.Files) !void {
    const a = h.arena.allocator();
    if (isPmtiles(files.base)) {
        const c = try tile57.Chart.openBytes(files.base, .pmtiles, null);
        h.chart = c;
        const r = try c.report(a);
        h.report = r.charts[0].source;
        return;
    }
    const o = try tile57.source.open(a, files);
    h.files = files;
    h.cell = o.cell;
    h.report = o.report;
}

/// The files of the chart at `real`. An update that the program does not allow
/// to read is not in the chart, and the report names it.
fn chartFiles(b: *Binding, a: std.mem.Allocator, real: []const u8) !tile57.source.Files {
    const cwd = std.Io.Dir.cwd();
    const st = try cwd.statFile(b.opts.io, real, .{});
    if (st.size > b.opts.max_bytes) return error.TooLarge;
    var files = try tile57.source.read(b.opts.io, a, cwd, real, null);
    const ok = b.opts.read orelse return files;
    const dir = real[0 .. real.len - files.name.len];
    const ups = try a.dupe(tile57.source.Update, files.updates);
    for (ups) |*u| {
        const path = try std.fmt.allocPrint(a, "{s}{s}", .{ dir, u.name });
        const target = cwd.realPathFileAlloc(b.opts.io, path, a) catch path;
        if (!ok(b.opts.read_ctx, target)) u.bytes = null;
    }
    files.updates = ups;
    return files;
}

/// `tile57::_chart OP ...`: the native part of `tile57::chart`.
fn cmdChart(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3) return it.wrongArgs("tile57::_chart op arg ?arg ...?");
    const b = of(it);
    const op = try it.str(argv[1]);

    if (std.mem.eql(u8, op, "open")) {
        const path = try it.str(argv[2]);
        const real = try readablePath(it, b, path);
        const h = b.opts.gpa.create(ChartH) catch return error.OutOfMemory;
        h.* = .{ .path = real, .arena = .init(b.opts.gpa), .drawn = .init(b.opts.gpa) };
        const a = h.arena.allocator();
        h.path = a.dupe(u8, real) catch return error.OutOfMemory;
        const files = chartFiles(b, a, real) catch |e| {
            h.close();
            b.opts.gpa.destroy(h);
            return it.failCode("TILE57 OPEN", "cannot read \"{s}\": {s}", .{ path, tile57.errorText(e) });
        };
        return openChart(it, b, h, files);
    }
    if (std.mem.eql(u8, op, "openbytes")) {
        const data = try bytesArg(it, argv[2]);
        if (data.len > b.opts.max_bytes) return it.failCode("TILE57 BADARG", "the bytes are larger than {d}", .{b.opts.max_bytes});
        const h = b.opts.gpa.create(ChartH) catch return error.OutOfMemory;
        h.* = .{ .path = "(bytes)", .arena = .init(b.opts.gpa), .drawn = .init(b.opts.gpa) };
        const base = h.arena.allocator().dupe(u8, data) catch return error.OutOfMemory;
        return openChart(it, b, h, .{ .base = base });
    }

    const h = try chartArg(it, argv[2]);
    if (std.mem.eql(u8, op, "close")) {
        if (h.borrows > 0) return it.failCode("TILE57 BADARG", "a compositor holds the chart: close the compositor first", .{});
        h.close();
        b.opts.gpa.destroy(h);
        b.charts.items[@intCast(try it.int(argv[2]))] = null;
        return Value.empty;
    }
    if (std.mem.eql(u8, op, "info")) {
        const n: i64 = if (h.cell) |c| @intCast(c.features.len) else 0;
        return listVal(it, &.{
            try strVal(it, "path"),     try strVal(it, h.path),
            try strVal(it, "kind"),     try strVal(it, if (h.cell != null) "cell" else "archive"),
            try strVal(it, "features"), .{ .int = n },
            try strVal(it, "update"),   .{ .int = if (h.report) |r| r.update else 0 },
            try strVal(it, "complete"), .{ .int = @intFromBool(if (h.report) |r| r.complete() else false) },
        });
    }
    if (std.mem.eql(u8, op, "report")) {
        const r = h.report orelse return Value.empty;
        return jsonText(it, try r.json(it.alloc()));
    }
    if (std.meta.stringToEnum(Picture, op)) |form| {
        // png ID LON LAT ZOOM W H ?MARINER?
        if (argv.len != 8 and argv.len != 9) return it.wrongArgs("tile57::_chart png|ppm id lon lat zoom w h ?mariner?");
        const lon = try it.real(argv[3]);
        const lat = try it.real(argv[4]);
        const zoom = try it.real(argv[5]);
        const w = try it.int(argv[6]);
        const hh = try it.int(argv[7]);
        if (w < 1 or hh < 1 or w > MAX_PX or hh > MAX_PX) return it.failCode("TILE57 BADARG", "the size must be 1 to {d} px on each side", .{MAX_PX});
        var settings: Mariner = .{};
        if (argv.len == 9) try applyDict(it, Mariner, &settings, argv[8]);
        const c = try renderChart(it, h);
        const palette: tile57.render.resolve.PaletteId = switch (settings.scheme) {
            .day => .day,
            .dusk => .dusk,
            .night => .night,
        };
        const png = c.renderView(lon, lat, zoom, @intCast(w), @intCast(hh), palette, &settings, form.output(), null) catch |e|
            return it.failCode("TILE57 RENDER", "the picture failed: {s}", .{tile57.errorText(e)});
        defer tile57.freeBytes(png);
        return bytesVal(it, png);
    }
    if (std.mem.eql(u8, op, "query")) {
        if (argv.len != 6 and argv.len != 7) return it.wrongArgs("tile57::_chart query id lon lat zoom ?mariner?");
        var settings: Mariner = .{};
        if (argv.len == 7) try applyDict(it, Mariner, &settings, argv[6]);
        const lon = try it.real(argv[3]);
        const lat = try it.real(argv[4]);
        const zoom = try it.real(argv[5]);
        const c = try renderChart(it, h);
        var acc = QueryAcc{ .it = it };
        const cb = tile57.render.query.QueryCb{ .ctx = &acc, .feature = QueryAcc.feature };
        c.queryPoint(lon, lat, zoom, if (argv.len == 7) &settings else null, &cb) catch |e| return it.failCode("TILE57 RENDER", "the query failed: {s}", .{tile57.errorText(e)});
        if (acc.failed) return error.OutOfMemory;
        return listVal(it, acc.items.items);
    }

    // The methods of the features of a cell.
    const cell = try cellOf(it, h);
    if (std.mem.eql(u8, op, "features")) {
        // features ID ?CLASS?
        const want: ?[]const u8 = if (argv.len > 3) try it.str(argv[3]) else null;
        var items = std.ArrayList(Value).empty;
        for (cell.features, 0..) |f, i| {
            // A native S-101 chart matches by its own class too.
            if (want) |w| if (!std.mem.eql(u8, acronymOf(f.objl) orelse "", w) and
                !std.mem.eql(u8, if (cell.pick_class) |names| names[i] else "", w)) continue;
            try items.append(it.alloc(), .{ .int = @intCast(i) });
        }
        return listVal(it, items.items);
    }
    if (std.mem.eql(u8, op, "feature")) {
        if (argv.len != 4) return it.wrongArgs("tile57::_chart feature id index");
        const fi = try featureArg(it, cell, argv[3]);
        const f = cell.features[fi];
        return listVal(it, &.{
            try strVal(it, "class"), try strVal(it, try classOf(it, cell, fi)),
            try strVal(it, "prim"),  try strVal(it, primName(f.prim)),
            try strVal(it, "attrs"), if (cell.pick_json) |j| try attrsOfJson(it, j[fi]) else try attrList(it, f),
        });
    }
    if (std.mem.eql(u8, op, "settings")) {
        // settings ID ?DICT?: set the fields of DICT, and give all fields.
        if (argv.len > 3) {
            var ctx = h.ctx;
            try applyDict(it, tile57.portray.Context, &ctx, argv[3]);
            h.set(ctx);
        }
        return dictOf(it, tile57.portray.Context, h.ctx);
    }
    if (std.mem.eql(u8, op, "portray")) {
        if (argv.len != 4) return it.wrongArgs("tile57::_chart portray id index");
        const fi = try featureArg(it, cell, argv[3]);
        const p = try portrayal(it, h, cell);
        const raw = (if (fi < p.len) p[fi] else null) orelse return Value.empty;
        return instructionList(it, raw);
    }
    if (std.mem.eql(u8, op, "portrayal")) {
        // portrayal ID INDEX TRACE ?MARINER?: the dict of portray.zig, for one
        // feature. Without MARINER, the settings of the chart apply.
        if (argv.len != 5 and argv.len != 6) return it.wrongArgs("tile57::_chart portrayal id index trace ?mariner?");
        const fi = try featureArg(it, cell, argv[3]);
        const traced = try portray.traceArg(it, argv[4]);
        var arena = std.heap.ArenaAllocator.init(b.opts.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var ctx = h.ctx;
        if (argv.len == 6) {
            var m: Mariner = .{};
            try applyDict(it, Mariner, &m, argv[5]);
            ctx = try tile57.portray.marinerContext(a, m);
        }
        const r = tile57.portray.cellFeatures(a, cell, &.{@intCast(fi)}, ctx, .{ .trace = traced }) catch |e|
            return it.failCode("TILE57 RENDER", "the portrayal failed: {s}", .{tile57.errorText(e)});
        const f = cell.features[fi];
        const head = portray.Head{
            .id = .{ .int = @intCast(fi) },
            .class = try classOf(it, cell, fi),
            .prim = if (f.objl == objl_soundg) "soundings" else primName(f.prim),
        };
        return portray.resultVal(it, &.{head}, r);
    }
    if (std.mem.eql(u8, op, "at") or std.mem.eql(u8, op, "display")) {
        // at ID LON LAT ZOOM: the indexes of the features that the display
        // shows at the position with the settings of the chart, each feature one
        // time. The topmark of a buoy or a beacon comes after it: the display
        // draws the two as one.
        // display ID LON LAT ZOOM: what they draw (display.zig).
        // MAP is 1 for the zoom of a map with the generated style. OFFICIAL is
        // the setting official_text of the mariner, for display alone.
        if (argv.len < 6 or argv.len > 8) return it.wrongArgs("tile57::_chart at|display id lon lat zoom ?map? ?official?");
        const map = argv.len > 6 and try it.real(argv[6]) != 0;
        const official = argv.len > 7 and try it.real(argv[7]) != 0;
        const lon = try it.real(argv[3]);
        const lat = try it.real(argv[4]);
        const zoom = try it.real(argv[5]);
        const c = try renderChart(it, h);
        const streams = try portrayal(it, h, cell);
        const hits = c.queryFeaturesWith(it.alloc(), lon, lat, zoom, .{
            .ignore_scamin = h.ctx.ignore_scale_minimum,
            .map = map,
            .view = .{ .streams = streams, .safety_contour = h.ctx.safety_contour, .line_cuts = if (h.line_cuts) |*lc| lc else null },
        }) catch |e|
            return it.failCode("TILE57 RENDER", "the query failed: {s}", .{tile57.errorText(e)});
        if (op[0] == 'd') {
            // The tiles of a map with the generated style have 512 px.
            const scale = tile57.render.resolve.Scale.at(if (map) zoom + 1 else zoom, lat);
            return display.items(it, cell, streams, hits, h.ctx, official, if (h.ctx.ignore_scale_minimum) null else scale);
        }
        var items = std.ArrayList(Value).empty;
        for (hits) |hit| {
            const fi = hit.feature orelse continue;
            if (fi >= cell.features.len) continue;
            try items.append(it.alloc(), .{ .int = fi });
            for (cell.features, 0..) |t, ti| {
                if (adapter.isTopmarkOf(cell, t, cell.features[fi])) try items.append(it.alloc(), .{ .int = @intCast(ti) });
            }
        }
        return listVal(it, items.items);
    }
    return it.failCode("TILE57 BADARG", "bad op \"{s}\": must be open, openbytes, close, info, report, png, query, features, feature, settings, portray, portrayal, at, or display", .{op});
}

// ---- tests ------------------------------------------------------------------------

test {
    _ = @import("portray_test.zig");
    _ = @import("display_test.zig");
    _ = @import("open_test.zig");
}

const SAMPLE = "bindings/go/testdata/US5MD1MC.000";

pub fn evalOk(it: *Interp, text: []const u8) ![]const u8 {
    const v = it.eval(text) catch |e| {
        std.debug.print("error: {s}\n", .{it.str(it.result) catch "?"});
        return e;
    };
    return it.str(v);
}

test "a cell: info, features, a feature, and its portrayal" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try register(&it, .{ .io = std.testing.io, .gpa = std.testing.allocator });
    defer unregister(&it);
    _ = try evalOk(&it, "set c [tile57::chart open " ++ SAMPLE ++ "]");
    try std.testing.expectEqualStrings("cell", try evalOk(&it, "dict get [$c info] kind"));
    const n = try std.fmt.parseInt(usize, try evalOk(&it, "llength [$c features]"), 10);
    try std.testing.expect(n > 0);
    try std.testing.expect((try evalOk(&it, "dict get [$c feature 0] class")).len > 0);
    _ = try evalOk(&it, "$c portray -feature 0");
    _ = try evalOk(&it, "$c close");
}

test "the settings of a chart keep the portrayal when nothing changes, and free it when something does" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try register(&it, .{ .io = std.testing.io, .gpa = std.testing.allocator });
    defer unregister(&it);
    _ = try evalOk(&it, "set c [tile57::chart open " ++ SAMPLE ++ "]");
    const h = of(&it).charts.items[0].?;
    _ = try evalOk(&it, "$c settings {safety_contour 10 preferred_language fra}; $c portray -feature 0");
    const first = h.portrayal.?.ptr;
    _ = try evalOk(&it, "$c settings {}; $c settings {safety_contour 10.0 preferred_language fra}; $c settings [$c settings]; $c portray -feature 0");
    try std.testing.expectEqual(first, h.portrayal.?.ptr);

    // Another value makes a new one, and what it had goes back.
    const size = h.drawn.queryCapacity();
    for (0..6) |i| {
        _ = try evalOk(&it, if (i % 2 == 0) "$c settings {safety_contour 20}" else "$c settings {safety_contour 10}");
        try std.testing.expect(h.portrayal == null and h.drawn.queryCapacity() == 0);
        _ = try evalOk(&it, "$c portray -feature 0");
        try std.testing.expect(h.drawn.queryCapacity() < 2 * size);
    }
    try std.testing.expectEqualStrings("fra 10.0", try evalOk(&it, "list [dict get [$c settings] preferred_language] [dict get [$c settings] safety_contour]"));
    // A bad value changes nothing.
    try std.testing.expectEqualStrings("1", try evalOk(&it, "catch {$c settings {safety_contour 30 preferred_language french}}"));
    try std.testing.expect(h.portrayal != null);
    _ = try evalOk(&it, "$c settings {preferred_language eng}");
    try std.testing.expectEqualStrings("eng", h.ctx.preferred_language);
    _ = try evalOk(&it, "$c close");
}

test "a path counts from the folder of cd" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try it.allow(ztcl.interp.Capability.parse("file").?);
    try ztcl.fsroot.setHost(&it);
    try register(&it, .{ .io = std.testing.io, .gpa = std.testing.allocator });
    defer unregister(&it);
    _ = try evalOk(&it, "cd [file dirname " ++ SAMPLE ++ "]");
    try std.testing.expectEqualStrings("US5MD1MC", try evalOk(&it, "dict get [lindex [tile57::enc charts US5MD1MC.000] 0] name"));
    try std.testing.expectEqualStrings("1", try evalOk(&it, "catch {tile57::enc charts " ++ SAMPLE ++ "}"));
}

test "a picture is PNG bytes" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try register(&it, .{ .io = std.testing.io, .gpa = std.testing.allocator });
    defer unregister(&it);
    _ = try evalOk(&it, "set c [tile57::chart open " ++ SAMPLE ++ "]");
    _ = try evalOk(&it, "set p [$c png -at {-76.48 38.98} -zoom 13 -size {64 48} -mariner {scheme night}]");
    try std.testing.expectEqualStrings("89504e47", try evalOk(&it, "binary encode hex [string range $p 0 3]"));
}

test "at: two features with the same attributes each give their own index" {
    const a = std.testing.allocator;
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "SAME01.000", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    const drval1 = try b.attributeCode("DRVAL1");
    const drval2 = try b.attributeCode("DRVAL2");
    const depare = try b.objectCode("DEPARE");
    _ = try b.area(depare, &.{&box(10.00, 10.01)}, &.{ .{ .code = drval1, .value = "-2" }, .{ .code = drval2, .value = "0" } });
    _ = try b.area(depare, &.{&box(10.01, 10.02)}, &.{ .{ .code = drval1, .value = "20" }, .{ .code = drval2, .value = "30" } });
    const obstrn = try b.objectCode("OBSTRN");
    for ([_]f64{ 10.005, 10.015 }) |lon| _ = try b.point(obstrn, .{ .lon = lon, .lat = 50.005 }, &.{
        .{ .code = try b.attributeCode("VALSOU"), .value = "2" },
        .{ .code = try b.attributeCode("WATLEV"), .value = "3" },
    });
    const bytes = try b.write(a, null);
    defer a.free(bytes);
    const open = try std.fmt.allocPrint(a, "set c [tile57::chart open -bytes [binary decode hex {x}]]", .{bytes});
    defer a.free(open);

    var it: Interp = undefined;
    try it.init(a);
    defer it.deinit();
    try register(&it, .{ .io = std.testing.io, .gpa = a });
    defer unregister(&it);
    _ = try evalOk(&it, open);
    // The feature indexes: 0 and 1 the depth areas, 2 and 3 the obstructions.
    try std.testing.expectEqualStrings("2 3", try evalOk(&it, "$c features OBSTRN"));
    try std.testing.expectEqualStrings("0 2", try evalOk(&it, "lsort [$c at 10.005 50.005 15]"));
    try std.testing.expectEqualStrings("1 3", try evalOk(&it, "lsort [$c at 10.015 50.005 15]"));
    _ = try evalOk(&it, "$c close");
}

test "the features keep unknown values, topmarks, and collections" {
    const a = std.testing.allocator;
    var b = try tile57.enc.Builder.init(a, .{ .dsnm = "KEEP01.000", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    _ = try b.area(try b.objectCode("DEPARE"), &.{&box(10.00, 10.02)}, &.{
        .{ .code = try b.attributeCode("DRVAL1"), .value = "" },
        .{ .code = try b.attributeCode("DRVAL2"), .value = "30" },
    });
    // Two buoys. Only the first one has a topmark.
    for ([_]f64{ 10.005, 10.015 }) |lon| _ = try b.point(try b.objectCode("BOYSPP"), .{ .lon = lon, .lat = 50.005 }, &.{
        .{ .code = try b.attributeCode("BOYSHP"), .value = "4" },
        .{ .code = try b.attributeCode("COLOUR"), .value = "6" },
    });
    _ = try b.point(try b.objectCode("TOPMAR"), .{ .lon = 10.005, .lat = 50.005 }, &.{.{ .code = try b.attributeCode("TOPSHP"), .value = "7" }});
    _ = try b.noGeometry(try b.objectCode("C_AGGR"), &.{.{ .code = try b.attributeCode("OBJNAM"), .value = "Range" }});
    const bytes = try b.write(a, null);
    defer a.free(bytes);
    const open = try std.fmt.allocPrint(a, "set c [tile57::chart open -bytes [binary decode hex {x}]]", .{bytes});
    defer a.free(open);

    var it: Interp = undefined;
    try it.init(a);
    defer it.deinit();
    try register(&it, .{ .io = std.testing.io, .gpa = a });
    defer unregister(&it);
    _ = try evalOk(&it, open);
    try std.testing.expectEqualStrings("DRVAL1 {} DRVAL2 30", try evalOk(&it, "set d [dict get [$c feature 0] attrs]; list DRVAL1 [dict get $d DRVAL1] DRVAL2 [dict get $d DRVAL2]"));
    try std.testing.expectEqualStrings("0 1 3", try evalOk(&it, "lsort [$c at 10.005 50.005 15]"));
    try std.testing.expectEqualStrings("0 2", try evalOk(&it, "lsort [$c at 10.015 50.005 15]"));
    try std.testing.expectEqualStrings("class TOPMAR prim point attrs {TOPSHP 7}", try evalOk(&it, "$c feature 3"));
    try std.testing.expectEqualStrings("4", try evalOk(&it, "$c features C_AGGR"));
    try std.testing.expectEqualStrings("class C_AGGR prim none attrs {OBJNAM Range}", try evalOk(&it, "$c feature 4"));
    _ = try evalOk(&it, "$c close");
}

/// A closed ring from `west` to `east`, 0.01 degrees high.
fn box(west: f64, east: f64) [5]tile57.enc.Point {
    return .{
        .{ .lon = west, .lat = 50 },
        .{ .lon = east, .lat = 50 },
        .{ .lon = east, .lat = 50.01 },
        .{ .lon = west, .lat = 50.01 },
        .{ .lon = west, .lat = 50 },
    };
}

test "errors carry the code TILE57" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try register(&it, .{ .io = std.testing.io, .gpa = std.testing.allocator });
    defer unregister(&it);
    try std.testing.expectEqualStrings("TILE57 OPEN", try evalOk(&it, "catch {tile57::chart open no/such/file} - o; dict get $o -errorcode"));
    _ = try evalOk(&it, "set c [tile57::chart open " ++ SAMPLE ++ "]");
    try std.testing.expectEqualStrings("TILE57 SETTING", try evalOk(&it, "catch {$c png -at {0 0} -zoom 3 -size {8 8} -mariner {nope 1}} - o; dict get $o -errorcode"));
    try std.testing.expectEqualStrings("day", try evalOk(&it, "dict get [tile57::mariner defaults] scheme"));
}

test "a policy refuses a read" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    const no = struct {
        fn f(_: ?*anyopaque, _: []const u8) bool {
            return false;
        }
    }.f;
    try register(&it, .{ .io = std.testing.io, .gpa = std.testing.allocator, .read = no });
    defer unregister(&it);
    try std.testing.expectEqualStrings("TILE57 DENIED", try evalOk(&it, "catch {tile57::chart open " ++ SAMPLE ++ "} - o; dict get $o -errorcode"));
}

test "the JSON of a chart leaves no tree in the heap of the interpreter" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try register(&it, .{ .io = std.testing.io, .gpa = std.testing.allocator });
    defer unregister(&it);
    const n = 20_000;
    const more: [n - 1][2]u8 = @splat(",1".*);
    const text = "{\"a\":[1" ++ std.mem.asBytes(&more) ++ "]}";
    // The tree of JSON values took 16 MB there. What stays now is the text of
    // the attribute, and then one value for each number.
    const before = it.heap.bytes;
    _ = try attrsOfJson(&it, text);
    try std.testing.expect(it.heap.bytes - before < 2 << 20);
    const middle = it.heap.bytes;
    _ = try jsonText(&it, text);
    try std.testing.expect(it.heap.bytes - middle < 2 << 20);
}

test "a view that is not possible is an error with its reason" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try register(&it, .{ .io = std.testing.io, .gpa = std.testing.allocator });
    defer unregister(&it);
    _ = try evalOk(&it, "set c [tile57::chart open -bytes [tile57::bake chart " ++ SAMPLE ++ "]]; set m [tile57::compose open $c]");
    for ([_][]const u8{ "$c png -size {8 8}", "$c query", "$m png -size {8 8}", "$m query" }) |cmd| {
        var buf: [160]u8 = undefined;
        const text = try std.fmt.bufPrint(&buf, "catch {{{s} -at {{NaN 0}} -zoom 3}} e; string match {{*failed: lon, lat and zoom must be finite*}} $e", .{cmd});
        try std.testing.expectEqualStrings("1", try evalOk(&it, text));
    }
    _ = try evalOk(&it, "$m close; $c close");
}

// ---- JSON -----------------------------------------------------------------------

/// A JSON value as a Tcl value: an object gives a dict, an array a list,
/// and a scalar its text. null gives an empty string.
fn jsonVal(it: *Interp, v: std.json.Value) Error!Value {
    switch (v) {
        .null => return Value.empty,
        .bool => |x| return .{ .int = @intFromBool(x) },
        .integer => |x| return .{ .int = x },
        .float => |x| return .{ .double = x },
        .number_string, .string => |s| return strVal(it, s),
        .array => |arr| {
            const items = try it.alloc().alloc(Value, arr.items.len);
            for (arr.items, items) |x, *o| o.* = try jsonVal(it, x);
            return listVal(it, items);
        },
        .object => |obj| {
            var items = std.ArrayList(Value).empty;
            var iter = obj.iterator();
            while (iter.next()) |e| {
                try items.append(it.alloc(), try strVal(it, e.key_ptr.*));
                try items.append(it.alloc(), try jsonVal(it, e.value_ptr.*));
            }
            return listVal(it, items.items);
        },
    }
}

/// The JSON text `text` as a Tcl value (jsonVal).
fn jsonText(it: *Interp, text: []const u8) Error!Value {
    // Memory of the host, not of the interpreter. In a browser an address has
    // 32 bits, and the collector takes half of a coordinate for one. Such a
    // tree in its heap kept the pictures that the script dropped.
    var arena = std.heap.ArenaAllocator.init(of(it).opts.gpa);
    defer arena.deinit();
    const v = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), text, .{}) catch
        return it.failCode("TILE57 PARSE", "the engine gave JSON that does not parse", .{});
    return jsonVal(it, v);
}

// ---- tile57::_symbology -----------------------------------------------------------

const symbology = tile57.symbology;

/// `tile57::_symbology list`: each item of the catalogue.
/// `tile57::_symbology png KIND ID ?PARAMS?`: one item as PNG bytes.
/// PARAMS is a dict with the field names of `symbology.Params`.
fn cmdSymbology(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("tile57::_symbology op ?arg ...?");
    const op = try it.str(argv[1]);
    const gpa = of(it).opts.gpa;
    if (std.mem.eql(u8, op, "list")) {
        if (argv.len != 2) return it.wrongArgs("tile57::_symbology list");
        const text = try symbology.list(gpa);
        defer gpa.free(text);
        return jsonText(it, text);
    }
    if (std.mem.eql(u8, op, "png")) {
        if (argv.len != 4 and argv.len != 5) return it.wrongArgs("tile57::_symbology png kind id ?params?");
        const ks = try it.str(argv[2]);
        const kind = std.meta.stringToEnum(symbology.Kind, ks) orelse
            return it.failCode("TILE57 BADARG", "bad kind \"{s}\": must be symbol, linestyle, or pattern", .{ks});
        var p: symbology.Params = .{};
        if (argv.len == 5) try applyParams(it, &p, argv[4]);
        const item = symbology.Item{ .kind = kind, .id = try it.str(argv[3]) };
        const png = symbology.png(gpa, item, p) catch |e| switch (e) {
            // The field and its limit, or the pattern, its cell, and the cap.
            error.InvalidParams, error.PatternTooLarge => {
                var buf: [256]u8 = undefined;
                return it.failCode("TILE57 BADARG", "{s}", .{symbology.fault(&buf, item, p) orelse @errorName(e)});
            },
            error.OutOfMemory => return error.OutOfMemory,
            else => return it.failCode("TILE57 RENDER", "the picture failed: {s}", .{tile57.errorText(e)}),
        } orelse return Value.empty;
        defer gpa.free(png);
        return bytesVal(it, png);
    }
    return it.failCode("TILE57 BADARG", "bad op \"{s}\": must be list or png", .{op});
}

/// The fields of `dict` on `p`. `ground` is a colour token, or "" for none.
fn applyParams(it: *Interp, p: *symbology.Params, dict: Value) Error!void {
    const kv = try it.list(dict);
    if (kv.len % 2 != 0) return it.failCode("TILE57 SETTING", "parameters need key value pairs", .{});
    var rest = std.ArrayList(Value).empty;
    var i: usize = 0;
    while (i < kv.len) : (i += 2) {
        if (std.mem.eql(u8, try it.str(kv[i]), "ground")) {
            const g = try it.str(kv[i + 1]);
            p.ground = if (g.len == 0) null else try it.alloc().dupe(u8, g);
        } else {
            try rest.appendSlice(it.alloc(), kv[i .. i + 2]);
        }
    }
    const Plain = struct {
        palette: tile57.render.resolve.PaletteId,
        px_w: u32,
        px_h: u32,
        pixel_ratio: f64,
        scale: f64,
        rotation_deg: f64,
        pivot: bool,
        bbox: bool,
        curve: f64,
        angle_deg: f64,
        length_px: f64,
        phase_x: f64,
        phase_y: f64,
    };
    var q: Plain = undefined;
    inline for (@typeInfo(Plain).@"struct".field_names) |name| @field(q, name) = @field(p, name);
    try applyDict(it, Plain, &q, try listVal(it, rest.items));
    inline for (@typeInfo(Plain).@"struct".field_names) |name| @field(p, name) = @field(q, name);
}

// ---- tile57::_enc ---------------------------------------------------------------

/// `tile57::_enc charts PATH`: the charts of a cell or a folder.
/// `tile57::_enc report PATH` and `reportbytes BYTES`: what is in each chart,
/// and each update that is not used.
/// `tile57::_enc features PATH CLASSES`: the features of the classes
/// (comma-separated acronyms) as a GeoJSON FeatureCollection dict.
/// `tile57::_enc featuresbytes BYTES CLASSES`: the same, from the bytes
/// of one cell.
/// `tile57::_enc objects PATH CLASSES` and `objectsbytes BYTES CLASSES`: one
/// point and the words of each object, in the same form.
/// `tile57::_enc attributes CLASS`: the attributes of an S-57 class.
/// `tile57::_enc attribute ACRONYM`: one S-57 attribute.
fn cmdEnc(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3) return it.wrongArgs("tile57::_enc op arg ?arg ...?");
    const op = try it.str(argv[1]);
    const b = of(it);
    if (std.mem.eql(u8, op, "attributes")) return encAttributes(it, argv);
    if (std.mem.eql(u8, op, "attribute")) return encAttribute(it, argv);
    const is_charts = std.mem.eql(u8, op, "charts");
    const is_features = std.mem.eql(u8, op, "features");
    const is_objects = std.mem.startsWith(u8, op, "objects");
    const is_report = std.mem.startsWith(u8, op, "report");
    const is_bytes = std.mem.eql(u8, op, "featuresbytes") or std.mem.eql(u8, op, "objectsbytes") or std.mem.eql(u8, op, "reportbytes");
    if (!is_charts and !is_features and !is_bytes and !std.mem.eql(u8, op, "objects") and !std.mem.eql(u8, op, "report"))
        return it.failCode("TILE57 BADARG", "bad op \"{s}\": must be charts, report, reportbytes, features, featuresbytes, objects, objectsbytes, attributes, or attribute", .{op});
    if (argv.len != (if (is_charts or is_report) @as(usize, 3) else 4)) return it.wrongArgs("tile57::_enc op path|bytes ?classes?");
    const c = if (is_bytes) blk: {
        const bytes = try bytesArg(it, argv[2]);
        if (bytes.len == 0) return it.failCode("TILE57 BADARG", "the bytes are empty", .{});
        const in = [_]tile57.ChartInput{.{ .base = bytes }};
        break :blk tile57.Chart.openCharts(&in, null, false) catch |e|
            return it.failCode("TILE57 PARSE", "cannot parse the bytes: {s}", .{tile57.errorText(e)});
    } else blk: {
        const real = try readablePath(it, b, try it.str(argv[2]));
        break :blk tile57.Chart.openPath(real, null, false) catch |e|
            return it.failCode("TILE57 OPEN", "cannot open \"{s}\": {s}", .{ real, tile57.errorText(e) });
    };
    defer c.deinit();
    if (is_report) {
        const r = c.report(it.alloc()) catch |e| return it.failCode("TILE57 PARSE", "the read failed: {s}", .{tile57.errorText(e)});
        return jsonText(it, try r.json(it.alloc(), true));
    }
    const text = (if (is_charts) c.chartsJson() else if (is_objects) c.objectsJson(try it.str(argv[3])) else c.featuresJson(try it.str(argv[3]))) catch |e|
        return it.failCode("TILE57 PARSE", "the read failed: {s}", .{tile57.errorText(e)});
    const t = text orelse return Value.empty;
    defer tile57.freeBytes(t);
    return jsonText(it, t);
}

/// The class dict: class, name, s101 (the S-101 classes, empty when the
/// source has no entry), and attributes (a list of attribute dicts).
fn encAttributes(it: *Interp, argv: []const Value) Error!Value {
    if (argv.len != 3) return it.wrongArgs("tile57::_enc attributes class");
    const class = try it.str(argv[2]);
    const info = tile57.enc.classAttributes(it.alloc(), class) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return it.failCode("TILE57 UNKNOWN_CLASS", "unknown S-57 object class \"{s}\"", .{class}),
    };
    const list = try it.alloc().alloc(Value, info.attributes.len);
    for (info.attributes, list) |x, *v| v.* = try attrVal(it, x);
    return listVal(it, &.{
        try strVal(it, "class"),      try strVal(it, info.class),
        try strVal(it, "name"),       try strVal(it, info.name),
        try strVal(it, "s101"),       try strList(it, info.s101),
        try strVal(it, "attributes"), try listVal(it, list),
    });
}

fn encAttribute(it: *Interp, argv: []const Value) Error!Value {
    if (argv.len != 3) return it.wrongArgs("tile57::_enc attribute acronym");
    const acronym = try it.str(argv[2]);
    const info = tile57.enc.attributeInfo(it.alloc(), acronym) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return it.failCode("TILE57 UNKNOWN_ATTRIBUTE", "unknown S-57 attribute \"{s}\"", .{acronym}),
    };
    return attrVal(it, info);
}

/// The attribute dict: acronym, name, type, unit, values (a dict of code
/// and name), source, and s101 (the S-101 paths).
fn attrVal(it: *Interp, x: tile57.enc.AttrInfo) Error!Value {
    const values = try it.alloc().alloc(Value, 2 * x.values.len);
    for (x.values, 0..) |v, i| {
        values[2 * i] = .{ .int = v.code };
        values[2 * i + 1] = try strVal(it, v.name);
    }
    return listVal(it, &.{
        try strVal(it, "acronym"), try strVal(it, x.acronym),
        try strVal(it, "name"),    try strVal(it, x.name),
        try strVal(it, "type"),    try strVal(it, @tagName(x.type)),
        try strVal(it, "unit"),    try strVal(it, x.unit),
        try strVal(it, "values"),  try listVal(it, values),
        try strVal(it, "source"),  try strVal(it, @tagName(x.source)),
        try strVal(it, "s101"),    try strList(it, x.s101),
    });
}

fn strList(it: *Interp, items: []const []const u8) Error!Value {
    const out = try it.alloc().alloc(Value, items.len);
    for (items, out) |s, *v| v.* = try strVal(it, s);
    return listVal(it, out);
}

// ---- tile57::_compose -----------------------------------------------------------

/// One open compositor. It borrows its charts: each chart keeps a count of
/// the compositors that hold it, and a chart with a count above 0 does
/// not close.
const ComposeH = struct {
    src: *tile57.compose.ComposeSource,
    members: []*ChartH,
    partition: []const u8,
};

fn composeArg(it: *Interp, v: Value) Error!*ComposeH {
    const b = of(it);
    const id = try it.int(v);
    if (id < 0 or id >= b.composers.items.len) return it.failCode("TILE57 BADARG", "no compositor {d}", .{id});
    return b.composers.items[@intCast(id)] orelse it.failCode("TILE57 BADARG", "no compositor {d}", .{id});
}

fn closeCompose(b: *Binding, h: *ComposeH) void {
    h.src.deinit();
    for (h.members) |m| m.borrows -= 1;
    b.opts.gpa.free(h.members);
    b.opts.gpa.free(h.partition);
    b.opts.gpa.destroy(h);
}

/// `tile57::_compose open CHARTIDS ?PARTITION-BYTES?`, and
/// `tile57::_compose OP ID ...` for meta, png, query, and close.
fn cmdCompose(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3) return it.wrongArgs("tile57::_compose op arg ?arg ...?");
    const b = of(it);
    const gpa = b.opts.gpa;
    const op = try it.str(argv[1]);
    if (std.mem.eql(u8, op, "open")) {
        if (argv.len != 3 and argv.len != 4) return it.wrongArgs("tile57::_compose open chartids ?partition?");
        const ids = try it.list(argv[2]);
        if (ids.len == 0) return it.failCode("TILE57 BADARG", "a compositor needs a chart", .{});
        const members = try gpa.alloc(*ChartH, ids.len);
        var keep_members = false;
        defer if (!keep_members) gpa.free(members);
        const archives = try gpa.alloc(tile57.compose.ChartArchive, ids.len);
        defer gpa.free(archives);
        var na: usize = 0;
        for (ids, members) |v, *m| {
            m.* = try chartArg(it, v);
            const c = try renderChart(it, m.*);
            const rd = c.pmtilesReader() orelse return it.failCode("TILE57 BADARG", "\"{s}\" is not a baked archive", .{m.*.path});
            const cov = c.decodedCoverage() orelse continue;
            archives[na] = .{ .reader = rd, .cov = cov };
            na += 1;
        }
        const part: []const u8 = if (argv.len == 4) try gpa.dupe(u8, try bytesArg(it, argv[3])) else try gpa.dupe(u8, "");
        var keep_part = false;
        defer if (!keep_part) gpa.free(part);
        const src = (tile57.compose.ComposeSource.open(gpa, archives[0..na], if (part.len > 0) part else null) catch |e|
            return it.failCode("TILE57 OPEN", "the compositor did not open: {s}", .{tile57.errorText(e)})) orelse
            return it.failCode("TILE57 OPEN", "no chart has a coverage", .{});
        const h = try gpa.create(ComposeH);
        h.* = .{ .src = src, .members = members, .partition = part };
        keep_members = true;
        keep_part = true;
        for (members) |m| m.borrows += 1;
        try b.composers.append(gpa, h);
        return .{ .int = @intCast(b.composers.items.len - 1) };
    }
    const h = try composeArg(it, argv[2]);
    if (std.mem.eql(u8, op, "close")) {
        closeCompose(b, h);
        b.composers.items[@intCast(try it.int(argv[2]))] = null;
        return Value.empty;
    }
    if (std.mem.eql(u8, op, "meta")) {
        const s = h.src;
        return listVal(it, &.{
            try strVal(it, "minzoom"), .{ .int = s.minz },
            try strVal(it, "maxzoom"), .{ .int = s.loop_max },
            try strVal(it, "charts"),  .{ .int = @intCast(s.readers.len) },
            try strVal(it, "bounds"),  try listVal(it, &.{ .{ .double = s.bounds[0] }, .{ .double = s.bounds[1] }, .{ .double = s.bounds[2] }, .{ .double = s.bounds[3] } }),
        });
    }
    if (std.meta.stringToEnum(Picture, op)) |form| {
        if (argv.len != 8 and argv.len != 9) return it.wrongArgs("tile57::_compose png|ppm id lon lat zoom w h ?mariner?");
        const w = try it.int(argv[6]);
        const hh = try it.int(argv[7]);
        if (w < 1 or hh < 1 or w > MAX_PX or hh > MAX_PX) return it.failCode("TILE57 BADARG", "the size must be 1 to {d} px on each side", .{MAX_PX});
        var settings: Mariner = .{};
        if (argv.len == 9) try applyDict(it, Mariner, &settings, argv[8]);
        const palette: tile57.render.resolve.PaletteId = switch (settings.scheme) {
            .day => .day,
            .dusk => .dusk,
            .night => .night,
        };
        const png = tile57.compose.renderView(h.src, try it.real(argv[3]), try it.real(argv[4]), try it.real(argv[5]), @intCast(w), @intCast(hh), palette, &settings, form.output(), null) catch |e|
            return it.failCode("TILE57 RENDER", "the picture failed: {s}", .{tile57.errorText(e)});
        defer tile57.freeBytes(png);
        return bytesVal(it, png);
    }
    if (std.mem.eql(u8, op, "query")) {
        if (argv.len != 6 and argv.len != 7) return it.wrongArgs("tile57::_compose query id lon lat zoom ?mariner?");
        var settings: Mariner = .{};
        if (argv.len == 7) try applyDict(it, Mariner, &settings, argv[6]);
        var acc = QueryAcc{ .it = it };
        const cb = tile57.render.query.QueryCb{ .ctx = &acc, .feature = QueryAcc.feature };
        tile57.compose.queryPoint(h.src, try it.real(argv[3]), try it.real(argv[4]), try it.real(argv[5]), if (argv.len == 7) &settings else null, &cb) catch |e|
            return it.failCode("TILE57 RENDER", "the query failed: {s}", .{tile57.errorText(e)});
        if (acc.failed) return error.OutOfMemory;
        return listVal(it, acc.items.items);
    }
    return it.failCode("TILE57 BADARG", "bad op \"{s}\": must be open, close, meta, png, or query", .{op});
}

test "symbology: the list and a picture of one item" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try register(&it, .{ .io = std.testing.io, .gpa = std.testing.allocator });
    defer unregister(&it);
    const n = try std.fmt.parseInt(usize, try evalOk(&it, "llength [tile57::symbology list]"), 10);
    try std.testing.expect(n > 0);
    _ = try evalOk(&it, "set p [tile57::symbology png symbol BOYCAN01 -palette night -size {48 32} -pivot 1]");
    try std.testing.expectEqualStrings("89504e47", try evalOk(&it, "binary encode hex [string range $p 0 3]"));
    try std.testing.expectEqualStrings("TILE57 BADARG", try evalOk(&it, "catch {tile57::symbology png symbol BOYCAN01 -scale 0} - o; dict get $o -errorcode"));
    // -length sets the chord of a line style, whatever the box.
    try std.testing.expectEqualStrings("1 0", try evalOk(&it, "set a [tile57::symbology png linestyle ACHARE51 -size {324 80}]; list [string equal $a [tile57::symbology png linestyle ACHARE51 -size {324 80} -length 300]] [string equal $a [tile57::symbology png linestyle ACHARE51 -size {324 80} -length 200]]"));
}

test "symbology: a pattern cell over the cap and a size over the limit are named errors" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try register(&it, .{ .io = std.testing.io, .gpa = std.testing.allocator });
    defer unregister(&it);
    const cases = [_][3][]const u8{
        .{ "pattern DIAMOND1 -scale 6 -size {296 296} -ratio 1", "TILE57 BADARG", "the cell of pattern DIAMOND1 is 510 x 978 px; the cap is 854 px" },
        .{ "pattern DIAMOND1 -size {4097 10}", "TILE57 BADARG", "the width px_w is 4097 px; it must be 1 to 4096 px" },
        .{ "symbol BOYCAN11 -size {2048 2048} -ratio 4", "TILE57 BADARG", "px_w * pixel_ratio is 8192 px; it must be 1 to 4096 px" },
    };
    for (cases) |cs| {
        var buf: [256]u8 = undefined;
        const cmd = try std.fmt.bufPrint(&buf, "list [catch {{tile57::symbology png {s}}} m o] [dict get $o -errorcode] $m", .{cs[0]});
        const want = try std.fmt.allocPrint(std.testing.allocator, "1 {{{s}}} {{{s}}}", .{ cs[1], cs[2] });
        defer std.testing.allocator.free(want);
        try std.testing.expectEqualStrings(want, try evalOk(&it, cmd));
    }
    // The control: one scale step below, the pattern draws.
    try std.testing.expectEqualStrings("89504e47", try evalOk(&it, "binary encode hex [string range [tile57::symbology png pattern DIAMOND1 -scale 5 -size {296 296}] 0 3]"));
    // An unknown ID gives no bytes.
    try std.testing.expectEqualStrings("0", try evalOk(&it, "string length [tile57::symbology png pattern NOSUCH99]"));
    // The list gives the cell of each of the 25 patterns, in mm.
    try std.testing.expectEqualStrings("25", try evalOk(&it, "set n 0; foreach e [dict get [tile57::symbology list] patterns] { if {[llength [dict get $e cell]] == 2} { incr n } }; set n"));
    try std.testing.expectEqualStrings("22.5 43.13", try evalOk(&it, "set c {}; foreach e [dict get [tile57::symbology list] patterns] { if {[dict get $e id] eq {DIAMOND1}} { set c [dict get $e cell] } }; set c"));
}

test "enc: the features of a class as GeoJSON" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try register(&it, .{ .io = std.testing.io, .gpa = std.testing.allocator });
    defer unregister(&it);
    try std.testing.expectEqualStrings("FeatureCollection", try evalOk(&it, "dict get [tile57::enc features " ++ SAMPLE ++ " DEPARE] type"));
    try std.testing.expectEqualStrings("Point {Lake Ogleton Buoy 7}", try evalOk(&it, "set o [lindex [dict get [tile57::enc objects " ++ SAMPLE ++ " BOYLAT] features] 0]; list [dict get $o geometry type] [dict get $o properties name]"));
    _ = try evalOk(&it, "tile57::enc charts " ++ SAMPLE);
}

test "enc: the attributes of a class, and one attribute" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try register(&it, .{ .io = std.testing.io, .gpa = std.testing.allocator });
    defer unregister(&it);
    _ = try evalOk(&it, "set c [tile57::enc attributes LIGHTS]; foreach x [dict get $c attributes] { dict set by [dict get $x acronym] $x }");
    try std.testing.expectEqualStrings("LIGHTS Light", try evalOk(&it, "list [dict get $c class] [dict get $c name]"));
    try std.testing.expectEqualStrings("LightAllAround LightSectored LightAirObstruction", try evalOk(&it, "dict get $c s101"));
    try std.testing.expectEqualStrings("29", try evalOk(&it, "dict size $by"));
    try std.testing.expectEqualStrings("list Red catalogue", try evalOk(&it, "list [dict get $by COLOUR type] [dict get $by COLOUR values 3] [dict get $by COLOUR source]"));
    try std.testing.expectEqualStrings("float s {}", try evalOk(&it, "list [dict get $by SIGPER type] [dict get $by SIGPER unit] [dict get $by SIGPER values]"));
    // The source has no entry for this class.
    try std.testing.expectEqualStrings("{} {}", try evalOk(&it, "set c [tile57::enc attributes RIVBNK]; list [dict get $c s101] [dict get $c attributes]"));
    try std.testing.expectEqualStrings("unknown none", try evalOk(&it, "set x [tile57::enc attribute SORIND]; list [dict get $x type] [dict get $x source]"));
    try std.testing.expectEqualStrings("1 {TILE57 UNKNOWN_CLASS} {unknown S-57 object class \"NOSUCH\"}", try evalOk(&it, "list [catch {tile57::enc attributes NOSUCH} m o] [dict get $o -errorcode] $m"));
    try std.testing.expectEqualStrings("1 {TILE57 UNKNOWN_ATTRIBUTE} {unknown S-57 attribute \"NOSUCH\"}", try evalOk(&it, "list [catch {tile57::enc attribute NOSUCH} m o] [dict get $o -errorcode] $m"));
}

test "compose: a compositor over one baked chart" {
    var it: Interp = undefined;
    try it.init(std.testing.allocator);
    defer it.deinit();
    try register(&it, .{ .io = std.testing.io, .gpa = std.testing.allocator });
    defer unregister(&it);
    _ = try evalOk(&it, "set c [tile57::chart open -bytes [tile57::bake chart " ++ SAMPLE ++ "]]");
    _ = try evalOk(&it, "set m [tile57::compose open $c]");
    try std.testing.expectEqualStrings("1", try evalOk(&it, "dict get [$m meta] charts"));
    _ = try evalOk(&it, "set p [$m png -at {-76.48 38.98} -zoom 13 -size {64 48}]");
    try std.testing.expectEqualStrings("89504e47", try evalOk(&it, "binary encode hex [string range $p 0 3]"));
    try std.testing.expectEqualStrings("TILE57 BADARG", try evalOk(&it, "catch {$c close} - o; dict get $o -errorcode"));
    _ = try evalOk(&it, "$m close; $c close");
}
