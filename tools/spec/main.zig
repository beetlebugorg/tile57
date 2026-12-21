//! The spec runner: it runs the engine-neutral test cases of spec/ against
//! tile57, in the ztcl interpreter.
//!
//! The layers, from the bottom:
//!
//! 1. The `tile57::` package: native commands that call the Zig API of
//!    tile57 (src/tile57.zig), with a small Tcl part (tools/spec/tile57.tcl).
//! 2. The adapter (tools/spec/adapter/tile57.tcl): it maps the verbs of the
//!    adapter contract (spec/ADAPTER.md) to `tile57::`, and gives the results
//!    in the terms of the specifications.
//! 3. The DSL (spec/lib/spec.tcl) and the cases (spec/**/*.tcl): these name
//!    no engine.
//!
//! Each spec file runs in a new interpreter with compute and memory limits
//! and no capability: no file, channel, exec, or network command. The
//! native commands read only the cells below the cell folders and the spec
//! data root.
//!
//! With --adapter exec:CMD, the adapter is a program in another process
//! (spec/ADAPTER.md): tools/spec/adapter/exec.tcl sends each verb to it as
//! one JSON line. With --build CMD, each build runs `CMD CELL OUTDIR` first.
//!
//! Usage: spec [--json] [--adapter tile57|exec:CMD] [--build CMD] [--data DIR] [FILE|DIR]...

const std = @import("std");
const ztcl = @import("ztcl");
const tile57 = @import("tile57");

const Interp = ztcl.interp.Interp;
const Value = ztcl.value.Value;
const Error = ztcl.interp.Error;
const Cmd = ztcl.interp.Cmd;
const s57 = tile57.formats.s57;
const catalogue = tile57.formats.s101.catalogue;

/// The compute units of one spec file.
const COMPUTE_LIMIT: u64 = 2_000_000_000;
/// The heap of the interpreter of one spec file.
const MEM_LIMIT: usize = 256 << 20;

/// The folders that `cell NAME` looks in, below the repo root, in order.
const CELL_DIRS = [_][]const u8{ "spec/cells", "bindings/go/testdata" };

const Status = enum { pass, fail, skip, na };

const Outcome = struct {
    file: []const u8,
    suite: []const u8,
    clause: []const u8,
    title: []const u8,
    source: []const u8,
    status: Status,
    message: []const u8,
};

/// One open chart of the `tile57::` package.
const ChartH = struct {
    path: []const u8,
    arena: std.heap.ArenaAllocator,
    cell: s57.Cell,
    bytes: []const u8 = "",
    ctx: tile57.portray.Context = .{},
    /// The portrayal for `ctx`, by feature index. Null after a change of ctx.
    portrayal: ?[]const ?[]const u8 = null,
    /// The rendered chart for `query`, made at the first query.
    chart: ?*tile57.Chart = null,
};

const State = struct {
    /// Memory for the whole run (an arena).
    gpa: std.mem.Allocator,
    /// The heap of the interpreters and the charts, freed after each file.
    heap: std.mem.Allocator,
    io: std.Io,
    /// The roots below which a native command reads (real paths).
    read_roots: std.ArrayList([]const u8) = .empty,
    cell_dirs: std.ArrayList([]const u8) = .empty,
    data_root: ?[]const u8 = null,
    file: []const u8 = "",
    outcomes: std.ArrayList(Outcome) = .empty,
    charts: std.ArrayList(?*ChartH) = .empty,
    /// The adapter in another process, with --adapter exec:CMD.
    ex: ?*Exec = null,

    fn of(it: *Interp) *State {
        return @ptrCast(@alignCast(it.user.?));
    }

    fn dupe(st: *State, s: []const u8) ![]const u8 {
        return st.gpa.dupe(u8, s);
    }

    /// True when `path` is below one of the read roots.
    fn readable(st: *State, path: []const u8) bool {
        for (st.read_roots.items) |r| {
            if (std.mem.startsWith(u8, path, r) and (path.len == r.len or path[r.len] == '/')) return true;
        }
        return false;
    }

    fn closeAll(st: *State) void {
        for (st.charts.items) |*slot| if (slot.*) |h| {
            closeChart(h);
            st.heap.destroy(h);
            slot.* = null;
        };
        st.charts.clearRetainingCapacity();
    }
};

fn closeChart(h: *ChartH) void {
    if (h.chart) |c| c.deinit();
    h.arena.deinit();
}

fn realPath(st: *State, path: []const u8) ?[]const u8 {
    return std.Io.Dir.cwd().realPathFileAlloc(st.io, path, st.gpa) catch null;
}

fn strVal(it: *Interp, s: []const u8) Error!Value {
    return .{ .str = try it.alloc().dupe(u8, s) };
}

fn listVal(it: *Interp, items: []const Value) Error!Value {
    return ztcl.value.newList(it.alloc(), items);
}

// ---- the DSL hooks ------------------------------------------------------------

/// `spec::_emit SUITE CLAUSE TITLE SOURCE STATUS MESSAGE`
fn cmdEmit(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 7) return it.wrongArgs("spec::_emit suite clause title source status message");
    const st = State.of(it);
    const status = std.meta.stringToEnum(Status, try it.str(argv[5])) orelse return it.fail("bad status", .{});
    st.outcomes.append(st.gpa, .{
        .file = st.file,
        .suite = try st.dupe(try it.str(argv[1])),
        .clause = try st.dupe(try it.str(argv[2])),
        .title = try st.dupe(try it.str(argv[3])),
        .source = try st.dupe(try it.str(argv[4])),
        .status = status,
        .message = try st.dupe(try it.str(argv[6])),
    }) catch return error.OutOfMemory;
    return Value.empty;
}

/// `spec::_data REL`: the path of REL below the spec data root, or "" when
/// the root is not set or REL is not there.
fn cmdData(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("spec::_data rel");
    const st = State.of(it);
    const root = st.data_root orelse return Value.empty;
    const rel = try it.str(argv[1]);
    if (std.mem.indexOf(u8, rel, "..") != null) return it.fail("bad data path \"{s}\"", .{rel});
    const p = try std.fs.path.join(it.alloc(), &.{ root, rel });
    std.Io.Dir.cwd().access(st.io, p, .{}) catch return Value.empty;
    return .{ .str = p };
}

/// `spec::_cell NAME`: the path of the cell NAME in the first cell folder
/// that has it.
fn cmdCell(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("spec::_cell name");
    const st = State.of(it);
    const name = try it.str(argv[1]);
    if (std.mem.indexOf(u8, name, "..") != null or std.fs.path.isAbsolute(name)) return it.fail("bad cell name \"{s}\"", .{name});
    for (st.cell_dirs.items) |d| {
        const p = try std.fs.path.join(it.alloc(), &.{ d, name });
        std.Io.Dir.cwd().access(st.io, p, .{}) catch continue;
        return .{ .str = p };
    }
    return it.failCode("SPEC CELL", "no cell \"{s}\" in the cell folders", .{name});
}

// ---- tile57:: -------------------------------------------------------------------

fn chartArg(it: *Interp, v: Value) Error!*ChartH {
    const st = State.of(it);
    const id = try it.int(v);
    if (id < 0 or id >= st.charts.items.len) return it.fail("no chart {d}", .{id});
    return st.charts.items[@intCast(id)] orelse it.fail("no chart {d}", .{id});
}

fn featureArg(it: *Interp, h: *ChartH, v: Value) Error!usize {
    const i = try it.int(v);
    if (i < 0 or i >= h.cell.features.len) return it.fail("no feature {d}", .{i});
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

fn className(it: *Interp, f: s57.Feature) Error![]const u8 {
    if (catalogue.acronymByObjl(f.objl)) |c| return c;
    return std.fmt.allocPrint(it.alloc(), "?{d}", .{f.objl});
}

/// The attributes of a feature as a flat list ACRONYM VALUE ...
fn attrList(it: *Interp, f: s57.Feature) Error!Value {
    var items = std.ArrayList(Value).empty;
    for (f.attrs) |at| {
        const acr = catalogue.attrAcronym(at.code) orelse continue;
        const v = std.mem.trim(u8, at.value, " \t\r\n");
        if (v.len == 0) continue;
        try items.append(it.alloc(), try strVal(it, acr));
        try items.append(it.alloc(), try strVal(it, v));
    }
    return listVal(it, items.items);
}

fn portrayal(it: *Interp, h: *ChartH) Error![]const ?[]const u8 {
    if (h.portrayal) |p| return p;
    const p = tile57.portray.cell(h.arena.allocator(), &h.cell, "", h.ctx) catch |e|
        return it.fail("portrayal failed: {s}", .{@errorName(e)});
    h.portrayal = p;
    return p;
}

/// The instruction text as a list of {KEY VALUE} pairs, in order. A bare
/// KEY (as `AlertReference`) has the value "".
fn instructionList(it: *Interp, raw: []const u8) Error!Value {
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

/// The raw hits of a query: class and attribute text of each.
const HitAcc = struct {
    a: std.mem.Allocator,
    hits: std.ArrayList([2][]const u8) = .empty,
    failed: bool = false,

    fn feature(ctx: ?*anyopaque, cls: [*]const u8, cls_len: usize, attrs: [*]const u8, attrs_len: usize, _: [*]const u8, _: usize) callconv(.c) void {
        const self: *HitAcc = @ptrCast(@alignCast(ctx.?));
        const c = self.a.dupe(u8, cls[0..cls_len]) catch return self.fail();
        const t = self.a.dupe(u8, attrs[0..attrs_len]) catch return self.fail();
        self.hits.append(self.a, .{ c, t }) catch return self.fail();
    }

    fn fail(self: *HitAcc) void {
        self.failed = true;
    }
};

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
        var flat = std.ArrayList(Value).empty;
        if (attrs_json.len > 0) {
            const parsed = try std.json.parseFromSliceLeaky(std.json.Value, it.alloc(), attrs_json, .{});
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
                    const text = switch (v) {
                        .string => |s| s,
                        else => try std.json.Stringify.valueAlloc(it.alloc(), v, .{}),
                    };
                    try flat.append(it.alloc(), try strVal(it, k));
                    try flat.append(it.alloc(), try strVal(it, text));
                }
            }
        }
        const rec = try listVal(it, &.{
            try strVal(it, "class"), try strVal(it, cls),
            try strVal(it, "attrs"), try listVal(it, flat.items),
        });
        try self.items.append(it.alloc(), rec);
    }
};

fn setCtxField(it: *Interp, ctx: *tile57.portray.Context, key: []const u8, v: Value) Error!void {
    const info = @typeInfo(tile57.portray.Context).@"struct";
    inline for (info.field_names, info.field_types) |name, T| {
        if (std.mem.eql(u8, name, key)) {
            switch (T) {
                bool => @field(ctx, name) = (try it.int(v)) != 0,
                f64 => @field(ctx, name) = try it.real(v),
                else => return it.fail("setting \"{s}\" cannot be set", .{key}),
            }
            return;
        }
    }
    return it.failCode("TILE57 SETTING", "unknown setting \"{s}\"", .{key});
}

/// `tile57::_chart OP ...`: the native part of `tile57::chart`.
fn cmdChart(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 3) return it.wrongArgs("tile57::_chart op arg ?arg ...?");
    const st = State.of(it);
    const op = try it.str(argv[1]);

    if (std.mem.eql(u8, op, "open")) {
        const path = try it.str(argv[2]);
        const real = realPath(st, path) orelse return it.failCode("TILE57 OPEN", "cannot open \"{s}\"", .{path});
        if (!st.readable(real)) return it.failCode("TILE57 DENIED", "\"{s}\" is outside the cell folders and the spec data root", .{path});
        const h = st.heap.create(ChartH) catch return error.OutOfMemory;
        h.* = .{ .path = real, .arena = .init(st.heap), .cell = undefined };
        const a = h.arena.allocator();
        const bytes = std.Io.Dir.cwd().readFileAlloc(st.io, real, a, .limited(512 << 20)) catch |e| {
            h.arena.deinit();
            st.heap.destroy(h);
            return it.failCode("TILE57 OPEN", "cannot read \"{s}\": {s}", .{ path, @errorName(e) });
        };
        h.bytes = bytes;
        h.cell = s57.parseCell(a, bytes) catch |e| {
            h.arena.deinit();
            st.heap.destroy(h);
            return it.failCode("TILE57 PARSE", "cannot parse \"{s}\": {s}", .{ path, @errorName(e) });
        };
        st.charts.append(st.gpa, h) catch return error.OutOfMemory;
        return .{ .int = @intCast(st.charts.items.len - 1) };
    }

    const h = try chartArg(it, argv[2]);
    if (std.mem.eql(u8, op, "close")) {
        closeChart(h);
        st.heap.destroy(h);
        st.charts.items[@intCast(try it.int(argv[2]))] = null;
        return Value.empty;
    }
    if (std.mem.eql(u8, op, "info")) {
        return listVal(it, &.{
            try strVal(it, "path"),     try strVal(it, h.path),
            try strVal(it, "features"), .{ .int = @intCast(h.cell.features.len) },
        });
    }
    if (std.mem.eql(u8, op, "features")) {
        // features ID ?CLASS?
        const want: ?[]const u8 = if (argv.len > 3) try it.str(argv[3]) else null;
        var items = std.ArrayList(Value).empty;
        for (h.cell.features, 0..) |f, i| {
            if (want) |w| if (!std.mem.eql(u8, catalogue.acronymByObjl(f.objl) orelse "", w)) continue;
            try items.append(it.alloc(), .{ .int = @intCast(i) });
        }
        return listVal(it, items.items);
    }
    if (std.mem.eql(u8, op, "feature")) {
        if (argv.len != 4) return it.wrongArgs("tile57::_chart feature id index");
        const f = h.cell.features[try featureArg(it, h, argv[3])];
        return listVal(it, &.{
            try strVal(it, "class"), try strVal(it, try className(it, f)),
            try strVal(it, "prim"),  try strVal(it, primName(f.prim)),
            try strVal(it, "attrs"), try attrList(it, f),
        });
    }
    if (std.mem.eql(u8, op, "settings")) {
        // settings ID ?DICT?: set the fields of DICT, and give all fields.
        if (argv.len > 3) {
            const kv = try it.list(argv[3]);
            if (kv.len % 2 != 0) return it.fail("settings need key value pairs", .{});
            var ctx = h.ctx;
            var i: usize = 0;
            while (i < kv.len) : (i += 2) try setCtxField(it, &ctx, try it.str(kv[i]), kv[i + 1]);
            h.ctx = ctx;
            h.portrayal = null;
        }
        var items = std.ArrayList(Value).empty;
        const info = @typeInfo(tile57.portray.Context).@"struct";
        inline for (info.field_names, info.field_types) |name, T| {
            const v = @field(h.ctx, name);
            const val: ?Value = switch (T) {
                bool => .{ .int = @intFromBool(v) },
                f64 => .{ .double = v },
                else => null,
            };
            if (val) |x| {
                try items.append(it.alloc(), try strVal(it, name));
                try items.append(it.alloc(), x);
            }
        }
        return listVal(it, items.items);
    }
    if (std.mem.eql(u8, op, "portray")) {
        if (argv.len != 4) return it.wrongArgs("tile57::_chart portray id index");
        const fi = try featureArg(it, h, argv[3]);
        const p = try portrayal(it, h);
        const raw = (if (fi < p.len) p[fi] else null) orelse return Value.empty;
        return instructionList(it, raw);
    }
    if (std.mem.eql(u8, op, "query")) {
        if (argv.len != 6) return it.wrongArgs("tile57::_chart query id lon lat zoom");
        const lon = try it.real(argv[3]);
        const lat = try it.real(argv[4]);
        const zoom = try it.real(argv[5]);
        if (h.chart == null) {
            h.chart = tile57.Chart.openBytes(h.bytes, .s57, null) catch |e|
                return it.failCode("TILE57 OPEN", "cannot open \"{s}\" for query: {s}", .{ h.path, @errorName(e) });
        }
        var acc = QueryAcc{ .it = it };
        const cb = tile57.render.query.QueryCb{ .ctx = &acc, .feature = QueryAcc.feature };
        h.chart.?.queryPoint(lon, lat, zoom, &cb) catch |e| return it.fail("query failed: {s}", .{@errorName(e)});
        if (acc.failed) return error.OutOfMemory;
        return listVal(it, acc.items.items);
    }
    if (std.mem.eql(u8, op, "at")) {
        // at ID LON LAT ZOOM: the indexes of the features that the display
        // shows at the position. The query of the rendered chart gives the
        // class and the attributes of each; this matches them to the
        // features of the parsed cell.
        if (argv.len != 6) return it.wrongArgs("tile57::_chart at id lon lat zoom");
        const lon = try it.real(argv[3]);
        const lat = try it.real(argv[4]);
        const zoom = try it.real(argv[5]);
        if (h.chart == null) {
            h.chart = tile57.Chart.openBytes(h.bytes, .s57, null) catch |e|
                return it.failCode("TILE57 OPEN", "cannot open \"{s}\" for query: {s}", .{ h.path, @errorName(e) });
        }
        var acc = HitAcc{ .a = it.alloc() };
        const cb = tile57.render.query.QueryCb{ .ctx = &acc, .feature = HitAcc.feature };
        h.chart.?.queryPoint(lon, lat, zoom, &cb) catch |e| return it.fail("query failed: {s}", .{@errorName(e)});
        if (acc.failed) return error.OutOfMemory;
        // A hit has no feature index. Features with the same class and the
        // same attributes have the same portrayal, so the first feature
        // that matches stands for the hit.
        const encs = try it.alloc().alloc(?[]const u8, h.cell.features.len);
        @memset(encs, null);
        var items = std.ArrayList(Value).empty;
        for (acc.hits.items) |hit| {
            for (h.cell.features, 0..) |f, fi| {
                const cls = catalogue.acronymByObjl(f.objl) orelse continue;
                if (!std.mem.eql(u8, hit[0], cls)) continue;
                if (encs[fi] == null) encs[fi] = tile57.scene.encodeS57Attrs(it.alloc(), f) catch return error.OutOfMemory;
                if (std.mem.eql(u8, hit[1], encs[fi].?)) {
                    try items.append(it.alloc(), .{ .int = @intCast(fi) });
                    break;
                }
            }
        }
        return listVal(it, items.items);
    }
    return it.fail("bad op \"{s}\": must be open, close, info, features, feature, settings, portray, query, or at", .{op});
}

// ---- the adapter in another process ---------------------------------------------

/// The line limit of one JSON response.
const LINE_MAX: usize = 16 << 20;

/// An adapter program (spec/ADAPTER.md, "An adapter in another process"). It
/// runs for the whole run: one JSON request goes to its stdin for each line,
/// and one JSON response comes back on its stdout.
const Exec = struct {
    child: std.process.Child,
    w: std.Io.File.Writer,
    r: std.Io.File.Reader,
    /// The separate build program of --build, run as `CMD CELL OUTDIR`.
    build_cmd: ?[]const u8,
    /// The folder of the build outputs, one subfolder for each build.
    out_root: []const u8,
    builds: u32 = 0,
    /// The answer of the handshake.
    levels: []const []const u8 = &.{},
};

fn startExec(st: *State, cmd: []const u8, build_cmd: ?[]const u8, tmp: []const u8) !*Exec {
    const ex = try st.gpa.create(Exec);
    // The command is a shell command line, so that it can carry arguments.
    const child = try std.process.spawn(st.io, .{
        .argv = &.{ "/bin/sh", "-c", cmd },
        .stdin = .pipe,
        .stdout = .pipe,
    });
    const out_root = try std.fmt.allocPrint(st.gpa, "{s}/tile57-spec-{d}", .{ tmp, std.c.getpid() });
    ex.* = .{
        .child = child,
        .w = child.stdin.?.writerStreaming(st.io, try st.gpa.alloc(u8, 64 << 10)),
        .r = child.stdout.?.readerStreaming(st.io, try st.gpa.alloc(u8, LINE_MAX)),
        .build_cmd = build_cmd,
        .out_root = out_root,
    };
    const resp = try exchange(st, ex, "{\"verb\":\"levels\"}");
    defer st.heap.free(resp);
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, st.gpa, resp, .{});
    if (parsed != .object) return error.BadHandshake;
    const lv = parsed.object.get("levels") orelse return error.BadHandshake;
    if (lv != .array) return error.BadHandshake;
    var levels = std.ArrayList([]const u8).empty;
    for (lv.array.items) |v| if (v == .string) try levels.append(st.gpa, try st.dupe(v.string));
    ex.levels = levels.items;
    return ex;
}

fn stopExec(st: *State, ex: *Exec) void {
    if (ex.child.stdin) |f| f.close(st.io);
    ex.child.stdin = null;
    _ = ex.child.wait(st.io) catch {};
    std.Io.Dir.cwd().deleteTree(st.io, ex.out_root) catch {};
}

/// Sends one request line, and gives the response line.
fn exchange(st: *State, ex: *Exec, req: []const u8) ![]const u8 {
    try ex.w.interface.writeAll(req);
    try ex.w.interface.writeByte('\n');
    try ex.w.interface.flush();
    const line = (try ex.r.interface.takeDelimiter('\n')) orelse return error.AdapterClosed;
    return st.heap.dupe(u8, line) catch error.OutOfMemory;
}

/// A JSON value as a Tcl value: an object becomes a flat list of keys and
/// values, an array a list, and a scalar its text.
fn jsonToTcl(it: *Interp, v: std.json.Value) Error!Value {
    switch (v) {
        .object => |o| {
            var items = std.ArrayList(Value).empty;
            var e = o.iterator();
            while (e.next()) |kv| {
                try items.append(it.alloc(), try strVal(it, kv.key_ptr.*));
                try items.append(it.alloc(), try jsonToTcl(it, kv.value_ptr.*));
            }
            return listVal(it, items.items);
        },
        .array => |arr| {
            var items = std.ArrayList(Value).empty;
            for (arr.items) |x| try items.append(it.alloc(), try jsonToTcl(it, x));
            return listVal(it, items.items);
        },
        .string => |t| return strVal(it, t),
        .null => return Value.empty,
        .bool => |b| return strVal(it, if (b) "true" else "false"),
        .integer => |n| return .{ .int = n },
        .float => |f| return .{ .double = f },
        .number_string => |t| return strVal(it, t),
    }
}

/// A Tcl setting value as JSON: true and false as booleans, a number as a
/// number, any other value as a string.
fn writeSetting(w: *std.json.Stringify, text: []const u8) !void {
    if (std.mem.eql(u8, text, "true")) return w.write(true);
    if (std.mem.eql(u8, text, "false")) return w.write(false);
    if (std.fmt.parseFloat(f64, text)) |f| {
        if (std.fmt.parseInt(i64, text, 10)) |n| return w.write(n) else |_| {}
        return w.write(f);
    } else |_| {}
    return w.write(text);
}

/// Runs the build program: `CMD CELL OUTDIR`. Gives OUTDIR.
fn runBuild(it: *Interp, st: *State, ex: *Exec, cmd: []const u8, cell: []const u8) Error![]const u8 {
    ex.builds += 1;
    const out = std.fmt.allocPrint(st.gpa, "{s}/{d}", .{ ex.out_root, ex.builds }) catch return error.OutOfMemory;
    std.Io.Dir.cwd().createDirPath(st.io, out) catch |e| return it.fail("cannot make \"{s}\": {s}", .{ out, @errorName(e) });
    const line = std.fmt.allocPrint(it.alloc(), "{s} \"$@\"", .{cmd}) catch return error.OutOfMemory;
    const res = std.process.run(it.alloc(), st.io, .{ .argv = &.{ "/bin/sh", "-c", line, "build", cell, out } }) catch |e|
        return it.fail("the build program did not run: {s}", .{@errorName(e)});
    if (!res.term.success()) {
        const msg = std.mem.trim(u8, res.stderr, " \n");
        return it.failCode("SPEC BUILD", "the build program failed on {s}: {s}", .{ cell, msg });
    }
    return out;
}

/// `adapter::_exec VERB ?ARG ...?`: one verb of spec/ADAPTER.md, sent to
/// the adapter program. It gives the answer as Tcl data: the levels, the
/// items, or nothing.
fn cmdExec(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("adapter::_exec verb ?arg ...?");
    const st = State.of(it);
    const ex = st.ex orelse return it.fail("no adapter program", .{});
    const verb = try it.str(argv[1]);
    if (std.mem.eql(u8, verb, "levels")) {
        var items = std.ArrayList(Value).empty;
        for (ex.levels) |l| try items.append(it.alloc(), try strVal(it, l));
        return listVal(it, items.items);
    }
    var buf: std.Io.Writer.Allocating = .init(it.alloc());
    var w: std.json.Stringify = .{ .writer = &buf.writer };
    const jw = &w;
    (struct {
        fn req(i: *Interp, s: *State, e: *Exec, j: *std.json.Stringify, v: []const u8, args: []const Value) !void {
            try j.beginObject();
            try j.objectField("verb");
            try j.write(v);
            if (std.mem.eql(u8, v, "build")) {
                if (args.len != 1) return error.WrongArgs;
                const cell = try i.str(args[0]);
                try j.objectField("path");
                try j.write(cell);
                if (e.build_cmd) |cmd| {
                    try j.objectField("out");
                    try j.write(try runBuild(i, s, e, cmd, cell));
                }
            } else if (std.mem.eql(u8, v, "mariner")) {
                if (args.len != 1) return error.WrongArgs;
                const kv = try i.list(args[0]);
                if (kv.len % 2 != 0) return error.WrongArgs;
                try j.objectField("settings");
                try j.beginObject();
                var k: usize = 0;
                while (k < kv.len) : (k += 2) {
                    try j.objectField(try i.str(kv[k]));
                    try writeSetting(j, try i.str(kv[k + 1]));
                }
                try j.endObject();
            } else if (std.mem.eql(u8, v, "display") or std.mem.eql(u8, v, "data")) {
                if (args.len != 3) return error.WrongArgs;
                try j.objectField("lon");
                try j.write(try i.real(args[0]));
                try j.objectField("lat");
                try j.write(try i.real(args[1]));
                try j.objectField("scale");
                try j.write(try i.real(args[2]));
            } else if (std.mem.eql(u8, v, "portray")) {
                if (args.len != 1) return error.WrongArgs;
                try j.objectField("id");
                try j.write(try i.str(args[0]));
            } else if (args.len != 0) return error.WrongArgs;
            try j.endObject();
        }
    }).req(it, st, ex, jw, verb, argv[2..]) catch |e| switch (e) {
        error.WrongArgs => return it.fail("wrong arguments for the verb \"{s}\"", .{verb}),
        error.OutOfMemory => return error.OutOfMemory,
        error.TclError => return error.TclError,
        else => return it.fail("cannot make the request: {s}", .{@errorName(e)}),
    };
    const resp = exchange(st, ex, buf.written()) catch |e|
        return it.failCode("SPEC ADAPTER", "the adapter program did not answer: {s}", .{@errorName(e)});
    defer st.heap.free(resp);
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, it.alloc(), resp, .{}) catch
        return it.failCode("SPEC ADAPTER", "the adapter program gave no JSON: {s}", .{resp});
    if (parsed != .object) return it.failCode("SPEC ADAPTER", "the adapter program gave no JSON object: {s}", .{resp});
    if (parsed.object.get("error")) |m| {
        const text = if (m == .string) m.string else "error";
        return it.failCode("SPEC ADAPTER", "{s}", .{text});
    }
    if (parsed.object.get("items")) |items| return jsonToTcl(it, items);
    return Value.empty;
}

// ---- the runner -----------------------------------------------------------------

fn readText(st: *State, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(st.io, path, st.gpa, .limited(16 << 20));
}

/// Collects the spec files below `path` (a file, or a folder walked for
/// *.tcl outside lib/), sorted.
fn collect(st: *State, path: []const u8, out: *std.ArrayList([]const u8)) !void {
    var dir = std.Io.Dir.cwd().openDir(st.io, path, .{ .iterate = true }) catch {
        try out.append(st.gpa, try st.dupe(path));
        return;
    };
    defer dir.close(st.io);
    var walker = try dir.walk(st.gpa);
    defer walker.deinit();
    var found = std.ArrayList([]const u8).empty;
    defer found.deinit(st.gpa);
    while (try walker.next(st.io)) |e| {
        if (e.kind != .file or !std.mem.endsWith(u8, e.path, ".tcl")) continue;
        if (std.mem.startsWith(u8, e.path, "lib/") or std.mem.indexOf(u8, e.path, "/lib/") != null) continue;
        try found.append(st.gpa, try std.fs.path.join(st.gpa, &.{ path, e.path }));
    }
    std.mem.sort([]const u8, found.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    try out.appendSlice(st.gpa, found.items);
}

fn evalFile(it: *Interp, st: *State, path: []const u8) !void {
    const text = try readText(st, path);
    defer st.gpa.free(text);
    _ = it.eval(text) catch |e| {
        if (e == error.TclError) {
            const msg = it.str(it.result) catch "?";
            const trace = if (it.getVar("::errorInfo")) |v| (it.str(v) catch "") else |_| "";
            std.debug.print("error: {s}: {s}\n{s}\n", .{ path, msg, trace });
        } else std.debug.print("error: {s}: {s}\n", .{ path, @errorName(e) });
        return error.ScriptFailed;
    };
}

fn runFile(st: *State, prelude: []const []const u8, path: []const u8, json: bool) !void {
    var it: Interp = undefined;
    try it.init(st.heap);
    defer it.deinit();
    it.compute_limit = COMPUTE_LIMIT;
    it.mem_limit = MEM_LIMIT;
    it.user = st;
    st.file = try st.dupe(path);
    defer st.closeAll();
    try it.register("spec::_emit", cmdEmit);
    try it.register("spec::_data", cmdData);
    try it.register("spec::_cell", cmdCell);
    try it.register("tile57::_chart", cmdChart);
    try it.register("adapter::_exec", cmdExec);
    const before = st.outcomes.items.len;
    for (prelude) |p| evalFile(&it, st, p) catch return;
    evalFile(&it, st, path) catch {
        try st.outcomes.append(st.gpa, .{ .file = st.file, .suite = "-", .clause = "-", .title = "the file", .source = "", .status = .fail, .message = "the file did not run" });
    };
    if (!json) for (st.outcomes.items[before..]) |o| printLine(o);
}

fn printLine(o: Outcome) void {
    const tag = if (o.status == .na) "n/a" else @tagName(o.status);
    std.debug.print("{s:<4}  {s} {s}  {s}", .{ tag, o.suite, o.clause, o.title });
    if (o.message.len > 0) std.debug.print("  ({s})", .{o.message});
    std.debug.print("\n", .{});
}

const Summary = struct { suite: []const u8, pass: usize = 0, fail: usize = 0, skip: usize = 0, na: usize = 0 };

fn summarize(st: *State) ![]Summary {
    var out = std.ArrayList(Summary).empty;
    for (st.outcomes.items) |o| {
        const s = for (out.items) |*x| {
            if (std.mem.eql(u8, x.suite, o.suite)) break x;
        } else blk: {
            try out.append(st.gpa, .{ .suite = o.suite });
            break :blk &out.items[out.items.len - 1];
        };
        switch (o.status) {
            .pass => s.pass += 1,
            .fail => s.fail += 1,
            .skip => s.skip += 1,
            .na => s.na += 1,
        }
    }
    return out.items;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    // The state lives for the whole run: its memory comes from the arena of
    // the process.
    var st = State{ .gpa = init.arena.allocator(), .heap = init.gpa, .io = io };
    var json = false;
    var adapter: []const u8 = "tile57";
    var data: ?[]const u8 = init.environ_map.get("TILE57_SPEC_DATA");
    var build_cmd: ?[]const u8 = null;
    var paths = std.ArrayList([]const u8).empty;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "--json")) {
            json = true;
        } else if (std.mem.eql(u8, a, "--adapter") and i + 1 < args.len) {
            i += 1;
            adapter = args[i];
        } else if (std.mem.eql(u8, a, "--build") and i + 1 < args.len) {
            i += 1;
            build_cmd = args[i];
        } else if (std.mem.eql(u8, a, "--data") and i + 1 < args.len) {
            i += 1;
            data = args[i];
        } else if (std.mem.startsWith(u8, a, "-")) {
            std.debug.print("usage: spec [--json] [--adapter tile57|exec:CMD] [--build CMD] [--data DIR] [FILE|DIR]...\n", .{});
            std.process.exit(2);
        } else try paths.append(gpa, a);
    }
    const exec_cmd: ?[]const u8 = if (std.mem.startsWith(u8, adapter, "exec:")) adapter[5..] else null;
    if (exec_cmd == null and !std.mem.eql(u8, adapter, "tile57")) {
        std.debug.print("error: bad adapter \"{s}\": must be tile57 or exec:CMD\n", .{adapter});
        std.process.exit(2);
    }
    if (build_cmd != null and exec_cmd == null) {
        std.debug.print("error: --build is for an external adapter; the tile57 adapter builds in the same process\n", .{});
        std.process.exit(2);
    }
    if (exec_cmd) |cmd| {
        st.ex = startExec(&st, cmd, build_cmd, init.environ_map.get("TMPDIR") orelse "/tmp") catch |e| {
            std.debug.print("error: the adapter program \"{s}\" did not start: {s}\n", .{ cmd, @errorName(e) });
            std.process.exit(2);
        };
    }
    defer if (st.ex) |ex| stopExec(&st, ex);
    if (paths.items.len == 0) try paths.append(gpa, "spec");
    // The default data root is spec-data/ at the repo root, when it is there.
    if (data == null) {
        std.Io.Dir.cwd().access(io, "spec-data", .{}) catch {};
        if (realPath(&st, "spec-data")) |_| data = "spec-data";
    }

    for (CELL_DIRS) |d| if (realPath(&st, d)) |r| {
        try st.cell_dirs.append(gpa, r);
        try st.read_roots.append(gpa, r);
    };
    if (data) |d| if (realPath(&st, d)) |r| {
        st.data_root = r;
        try st.read_roots.append(gpa, r);
        try st.cell_dirs.append(gpa, r);
    };

    tile57.portray.setQuiet(true);
    const prelude_tile57 = [_][]const u8{ "spec/lib/spec.tcl", "tools/spec/tile57.tcl", "tools/spec/adapter/tile57.tcl" };
    const prelude_exec = [_][]const u8{ "spec/lib/spec.tcl", "tools/spec/adapter/exec.tcl" };
    const prelude: []const []const u8 = if (st.ex != null) &prelude_exec else &prelude_tile57;
    var files = std.ArrayList([]const u8).empty;
    for (paths.items) |p| try collect(&st, p, &files);
    for (files.items) |f| try runFile(&st, prelude, f, json);

    const sums = try summarize(&st);
    var failed = false;
    for (sums) |s| failed = failed or s.fail > 0;
    if (json) {
        var buf: std.Io.Writer.Allocating = .init(gpa);
        var w: std.json.Stringify = .{ .writer = &buf.writer, .options = .{ .whitespace = .indent_2 } };
        try w.write(.{ .results = st.outcomes.items, .suites = sums, .failed = failed });
        try buf.writer.writeByte('\n');
        var out = std.Io.File.stdout().writer(io, &.{});
        try out.interface.writeAll(buf.written());
    } else {
        for (sums) |s| std.debug.print("suite {s}: {d} pass, {d} fail, {d} skip, {d} n/a\n", .{ s.suite, s.pass, s.fail, s.skip, s.na });
    }
    if (failed) std.process.exit(1);
}
