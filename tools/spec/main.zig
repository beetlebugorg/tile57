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
//! Usage: spec [--json] [--adapter tile57|maplibre|exec:CMD] [--build CMD] [--data DIR] [FILE|DIR]...

const std = @import("std");
const ztcl = @import("ztcl");
const tile57 = @import("tile57");
const spec_options = @import("spec_options");
/// The MapLibre adapter needs charttable, a lazy dependency: without
/// -Dmaplibre the runner has a stub in its place.
const maplibre = if (spec_options.maplibre) @import("maplibre.zig") else @import("maplibre_none.zig");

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
    /// The MapLibre adapter, with --adapter maplibre.
    ml: ?*ML = null,
    /// The build of the system under test, for exec and maplibre.
    builds: ?Builds = null,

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

// ---- the build of an external system ---------------------------------------------

/// The build of the system under test, for the adapters that read an output
/// (exec and maplibre). `build` only names the cell: the build runs at the
/// first question after it, with the mariner settings in force, and its
/// OUTDIR is kept for the run, by cell and settings.
const Builds = struct {
    /// The separate build program of --build, run as `CMD CELL OUTDIR`.
    cmd: ?[]const u8,
    /// The folder of the build outputs, one subfolder for each build.
    out_root: []const u8,
    count: u32 = 0,
    env: *std.process.Environ.Map,
    /// OUTDIR by "CELL\x00SETTINGS".
    done: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// The cell of the case, and the mariner settings as a JSON object.
    cell: ?[]const u8 = null,
    mariner: []const u8 = "{}",
};

/// Runs the build program for the cell and the settings of the case, once
/// for the run. Gives OUTDIR, or null without a build program.
fn ensureBuilt(it: *Interp, st: *State, b: *Builds) Error!?[]const u8 {
    const cell = b.cell orelse return it.fail("no cell: use \"cell NAME\" first", .{});
    const cmd = b.cmd orelse return null;
    const key = std.fmt.allocPrint(st.gpa, "{s}\x00{s}", .{ cell, b.mariner }) catch return error.OutOfMemory;
    if (b.done.get(key)) |out| return out;
    b.count += 1;
    const out = std.fmt.allocPrint(st.gpa, "{s}/{d}", .{ b.out_root, b.count }) catch return error.OutOfMemory;
    std.Io.Dir.cwd().createDirPath(st.io, out) catch |e| return it.fail("cannot make \"{s}\": {s}", .{ out, @errorName(e) });
    const line = std.fmt.allocPrint(it.alloc(), "{s} \"$@\"", .{cmd}) catch return error.OutOfMemory;
    b.env.put("SPEC_MARINER", b.mariner) catch return error.OutOfMemory;
    const res = std.process.run(it.alloc(), st.io, .{
        .argv = &.{ "/bin/sh", "-c", line, "build", cell, out },
        .environ_map = b.env,
    }) catch |e| return it.fail("the build program did not run: {s}", .{@errorName(e)});
    if (!res.term.success()) {
        const msg = std.mem.trim(u8, res.stderr, " \n");
        return it.failCode("SPEC BUILD", "the build program failed on {s}: {s}", .{ cell, msg });
    }
    b.done.put(st.gpa, key, out) catch return error.OutOfMemory;
    return out;
}

/// A Tcl dict of mariner settings as a JSON object: true and false as
/// booleans, a number as a number, any other value as a string.
fn marinerJson(it: *Interp, v: Value) Error![]const u8 {
    const kv = try it.list(v);
    if (kv.len % 2 != 0) return it.fail("mariner settings need key value pairs", .{});
    var buf: std.Io.Writer.Allocating = .init(it.alloc());
    var w: std.json.Stringify = .{ .writer = &buf.writer };
    (struct {
        fn run(i: *Interp, j: *std.json.Stringify, items: []const Value) !void {
            try j.beginObject();
            var k: usize = 0;
            while (k < items.len) : (k += 2) {
                try j.objectField(try i.str(items[k]));
                try writeSetting(j, try i.str(items[k + 1]));
            }
            try j.endObject();
        }
    }).run(it, &w, kv) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return it.fail("bad mariner settings", .{}),
    };
    return buf.written();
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
    /// The answer of the handshake: the levels, and the item fields that
    /// the program fills (all fields when it names none).
    levels: []const []const u8 = &.{},
    fields: []const []const u8 = &all_fields,
    /// The build that the program has, by "CELL\x00SETTINGS".
    sent: []const u8 = "",
};

/// The fields of a display item.
const all_fields = [_][]const u8{ "kind", "id", "color", "viewingGroup", "priority", "plane", "class", "order" };

fn startExec(st: *State, cmd: []const u8) !*Exec {
    const ex = try st.gpa.create(Exec);
    // The command is a shell command line, so that it can carry arguments.
    const child = try std.process.spawn(st.io, .{
        .argv = &.{ "/bin/sh", "-c", cmd },
        .stdin = .pipe,
        .stdout = .pipe,
    });
    ex.* = .{
        .child = child,
        .w = child.stdin.?.writerStreaming(st.io, try st.gpa.alloc(u8, 64 << 10)),
        .r = child.stdout.?.readerStreaming(st.io, try st.gpa.alloc(u8, LINE_MAX)),
    };
    const resp = try exchange(st, ex, "{\"verb\":\"levels\"}");
    defer st.heap.free(resp);
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, st.gpa, resp, .{});
    if (parsed != .object) return error.BadHandshake;
    ex.levels = try strings(st, parsed.object.get("levels") orelse return error.BadHandshake);
    if (parsed.object.get("fields")) |f| ex.fields = try strings(st, f);
    return ex;
}

fn strings(st: *State, v: std.json.Value) ![]const []const u8 {
    if (v != .array) return error.BadHandshake;
    var out = std.ArrayList([]const u8).empty;
    for (v.array.items) |x| if (x == .string) try out.append(st.gpa, try st.dupe(x.string));
    return out.items;
}

fn stopExec(st: *State, ex: *Exec) void {
    if (ex.child.stdin) |f| f.close(st.io);
    ex.child.stdin = null;
    _ = ex.child.wait(st.io) catch {};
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

/// Sends one request, and gives the answer as Tcl data: the items, or
/// nothing.
fn execRequest(it: *Interp, st: *State, ex: *Exec, req: []const u8) Error!Value {
    const resp = exchange(st, ex, req) catch |e|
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

/// Sends the build of the case to the program when it does not have it:
/// `{"verb":"build","path":CELL,"out":OUTDIR,"mariner":{...}}`.
fn execEnsureBuilt(it: *Interp, st: *State, ex: *Exec) Error!void {
    const b = &st.builds.?;
    const out = try ensureBuilt(it, st, b);
    const key = std.fmt.allocPrint(it.alloc(), "{s}\x00{s}", .{ b.cell.?, b.mariner }) catch return error.OutOfMemory;
    if (std.mem.eql(u8, key, ex.sent)) return;
    var buf: std.Io.Writer.Allocating = .init(it.alloc());
    buf.writer.print("{{\"verb\":\"build\",\"path\":{f}", .{std.json.fmt(b.cell.?, .{})}) catch return error.OutOfMemory;
    if (out) |o| buf.writer.print(",\"out\":{f}", .{std.json.fmt(o, .{})}) catch return error.OutOfMemory;
    buf.writer.print(",\"mariner\":{s}}}", .{b.mariner}) catch return error.OutOfMemory;
    _ = try execRequest(it, st, ex, buf.written());
    ex.sent = st.dupe(key) catch return error.OutOfMemory;
}

/// `adapter::_exec VERB ?ARG ...?`: one verb of spec/ADAPTER.md, sent to
/// the adapter program. `levels` and `fields` come from the handshake.
/// `build` names the cell, and `mariner` sets the settings: the build
/// request goes out at the next question.
fn cmdExec(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("adapter::_exec verb ?arg ...?");
    const st = State.of(it);
    const ex = st.ex orelse return it.fail("no adapter program", .{});
    const b = &st.builds.?;
    const verb = try it.str(argv[1]);
    const args = argv[2..];
    const eql = std.mem.eql;
    if (eql(u8, verb, "levels") or eql(u8, verb, "fields")) {
        var items = std.ArrayList(Value).empty;
        for (if (verb[0] == 'l') ex.levels else ex.fields) |l| try items.append(it.alloc(), try strVal(it, l));
        return listVal(it, items.items);
    }
    if (eql(u8, verb, "reset")) {
        b.cell = null;
        b.mariner = "{}";
        ex.sent = "";
        return execRequest(it, st, ex, "{\"verb\":\"reset\"}");
    }
    if (eql(u8, verb, "build")) {
        if (args.len != 1) return it.wrongArgs("adapter::_exec build path");
        b.cell = st.dupe(try it.str(args[0])) catch return error.OutOfMemory;
        return Value.empty;
    }
    if (eql(u8, verb, "mariner")) {
        if (args.len != 1) return it.wrongArgs("adapter::_exec mariner dict");
        b.mariner = st.dupe(try marinerJson(it, args[0])) catch return error.OutOfMemory;
        return Value.empty;
    }
    try execEnsureBuilt(it, st, ex);
    var buf: std.Io.Writer.Allocating = .init(it.alloc());
    const w = &buf.writer;
    if (eql(u8, verb, "display") or eql(u8, verb, "data")) {
        if (args.len != 3) return it.wrongArgs("adapter::_exec display|data lon lat scale");
        w.print("{{\"verb\":\"{s}\",\"lon\":{d},\"lat\":{d},\"scale\":{d}}}", .{ verb, try it.real(args[0]), try it.real(args[1]), try it.real(args[2]) }) catch return error.OutOfMemory;
    } else if (eql(u8, verb, "portray")) {
        if (args.len != 1) return it.wrongArgs("adapter::_exec portray id");
        w.print("{{\"verb\":\"portray\",\"id\":{f}}}", .{std.json.fmt(try it.str(args[0]), .{})}) catch return error.OutOfMemory;
    } else if (eql(u8, verb, "features")) {
        w.writeAll("{\"verb\":\"features\"}") catch return error.OutOfMemory;
    } else return it.fail("bad verb \"{s}\"", .{verb});
    return execRequest(it, st, ex, buf.written());
}

// ---- the MapLibre adapter ---------------------------------------------------------

const ML = struct {
    /// The colour tokens of the day palette.
    tokens: maplibre.Tokens,
    /// The loaded outputs, by OUTDIR.
    outputs: std.StringHashMapUnmanaged(*maplibre.Output) = .empty,
};

const ml_fields = [_][]const u8{ "kind", "id", "color", "order" };

/// `adapter::_ml VERB ?ARG ...?`: the verbs of the MapLibre adapter.
fn cmdMl(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len < 2) return it.wrongArgs("adapter::_ml verb ?arg ...?");
    const st = State.of(it);
    const ml = st.ml orelse return it.fail("no maplibre adapter", .{});
    const b = &st.builds.?;
    const verb = try it.str(argv[1]);
    const args = argv[2..];
    const eql = std.mem.eql;
    if (eql(u8, verb, "levels")) return listVal(it, &.{try strVal(it, "portrayal")});
    if (eql(u8, verb, "fields")) {
        var items = std.ArrayList(Value).empty;
        for (ml_fields) |l| try items.append(it.alloc(), try strVal(it, l));
        return listVal(it, items.items);
    }
    if (eql(u8, verb, "reset")) {
        b.cell = null;
        b.mariner = "{}";
        return Value.empty;
    }
    if (eql(u8, verb, "build")) {
        if (args.len != 1) return it.wrongArgs("adapter::_ml build path");
        b.cell = st.dupe(try it.str(args[0])) catch return error.OutOfMemory;
        return Value.empty;
    }
    if (eql(u8, verb, "mariner")) {
        if (args.len != 1) return it.wrongArgs("adapter::_ml mariner dict");
        b.mariner = st.dupe(try marinerJson(it, args[0])) catch return error.OutOfMemory;
        return Value.empty;
    }
    if (!eql(u8, verb, "display")) return it.fail("the maplibre adapter does not answer \"{s}\"", .{verb});
    if (args.len != 3) return it.wrongArgs("adapter::_ml display lon lat scale");
    const lon = try it.real(args[0]);
    const lat = try it.real(args[1]);
    const scale = try it.real(args[2]);
    const out = (try ensureBuilt(it, st, b)) orelse return it.fail("the maplibre adapter needs a build program", .{});
    const o = ml.outputs.get(out) orelse blk: {
        var msg: []const u8 = "";
        const loaded = maplibre.load(st.gpa, st.io, out, &msg) catch |e|
            return it.failCode("SPEC BUILD", "{s} ({s})", .{ if (msg.len > 0) msg else "cannot load the build output", @errorName(e) });
        ml.outputs.put(st.gpa, out, loaded) catch return error.OutOfMemory;
        break :blk loaded;
    };
    var arena = std.heap.ArenaAllocator.init(st.heap);
    defer arena.deinit();
    const a = arena.allocator();
    const hs = maplibre.hits(a, st.io, o, lon, lat, maplibre.scaleZoom(scale)) catch |e|
        return it.fail("the query failed: {s}", .{@errorName(e)});
    var items = std.ArrayList(Value).empty;
    var order: i64 = 0;
    for (hs) |h| {
        const its = maplibre.items(a, &ml.tokens, h) catch return error.OutOfMemory;
        for (its) |x| {
            var colors = std.ArrayList(Value).empty;
            for (x.color) |c| try colors.append(it.alloc(), try strVal(it, c));
            try items.append(it.alloc(), try listVal(it, &.{
                try strVal(it, "kind"),  try strVal(it, x.kind),
                try strVal(it, "id"),    try strVal(it, x.id),
                try strVal(it, "color"), try listVal(it, colors.items),
                try strVal(it, "order"), .{ .int = order },
            }));
            order += 1;
        }
    }
    return listVal(it, items.items);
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
    try it.register("adapter::_ml", cmdMl);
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

/// The counts of one suite. `unchecked` counts the passes with a key that
/// the adapter does not fill (the note "not checked: KEY"): weak passes.
const Summary = struct { suite: []const u8, pass: usize = 0, fail: usize = 0, skip: usize = 0, na: usize = 0, unchecked: usize = 0 };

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
            .pass => {
                s.pass += 1;
                if (std.mem.startsWith(u8, o.message, "not checked: ")) s.unchecked += 1;
            },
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
            std.debug.print("usage: spec [--json] [--adapter tile57|maplibre|exec:CMD] [--build CMD] [--data DIR] [FILE|DIR]...\n", .{});
            std.process.exit(2);
        } else try paths.append(gpa, a);
    }
    const exec_cmd: ?[]const u8 = if (std.mem.startsWith(u8, adapter, "exec:")) adapter[5..] else null;
    const is_ml = std.mem.eql(u8, adapter, "maplibre");
    if (exec_cmd == null and !is_ml and !std.mem.eql(u8, adapter, "tile57")) {
        std.debug.print("error: bad adapter \"{s}\": must be tile57, maplibre, or exec:CMD\n", .{adapter});
        std.process.exit(2);
    }
    if (build_cmd != null and exec_cmd == null and !is_ml) {
        std.debug.print("error: --build is for an external adapter; the tile57 adapter builds in the same process\n", .{});
        std.process.exit(2);
    }
    if (exec_cmd != null or is_ml) {
        const tmp = init.environ_map.get("TMPDIR") orelse "/tmp";
        st.builds = .{
            // The MapLibre adapter builds with tile57 when no build program is given.
            .cmd = build_cmd orelse if (is_ml) "tclsh tools/spec/build/tile57-maplibre.tcl" else null,
            .out_root = try std.fmt.allocPrint(gpa, "{s}/tile57-spec-{d}", .{ tmp, std.c.getpid() }),
            .env = init.environ_map,
        };
    }
    defer if (st.builds) |b| std.Io.Dir.cwd().deleteTree(io, b.out_root) catch {};
    if (exec_cmd) |cmd| {
        st.ex = startExec(&st, cmd) catch |e| {
            std.debug.print("error: the adapter program \"{s}\" did not start: {s}\n", .{ cmd, @errorName(e) });
            std.process.exit(2);
        };
    }
    if (is_ml) {
        if (!spec_options.maplibre) {
            std.debug.print("error: the runner has no maplibre adapter: build it with zig build spec -Dspec-maplibre\n", .{});
            std.process.exit(2);
        }
        const assets = try tile57.bake.assets(io, init.gpa, "");
        const ml = try gpa.create(ML);
        ml.* = .{ .tokens = try maplibre.tokens(gpa, try gpa.dupe(u8, assets.colortables), "day") };
        var as = assets;
        as.deinit(init.gpa);
        st.ml = ml;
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
    const prelude_ml = [_][]const u8{ "spec/lib/spec.tcl", "tools/spec/adapter/maplibre.tcl" };
    const prelude: []const []const u8 = if (st.ex != null) &prelude_exec else if (st.ml != null) &prelude_ml else &prelude_tile57;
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
        for (sums) |s| std.debug.print("suite {s}: {d} pass ({d} not fully checked), {d} fail, {d} skip, {d} n/a\n", .{ s.suite, s.pass, s.unchecked, s.fail, s.skip, s.na });
    }
    if (failed) std.process.exit(1);
}
