//! The spec runner: it runs the engine-neutral test cases of the spec
//! suite against tile57, in the ztcl interpreter.
//!
//! The suite is a repository of its own. The runner finds it with
//! --suite DIR, else with the environment variable TILE57_SPEC_SUITE, else
//! in the folder spec-suite/ of the working folder. With no suite, it
//! prints one line and exits with 0.
//!
//! The layers, from the bottom:
//!
//! 1. The `tile57::` package of bindings/tcl: native commands that call the
//!    Zig API of tile57 (src/tile57.zig), with a small Tcl part.
//! 2. The adapter (tools/spec/adapter/tile57.tcl): it maps the verbs of the
//!    adapter contract (ADAPTER.md of the suite) to `tile57::`, and gives
//!    the results in the terms of the specifications.
//! 3. The DSL (lib/spec.tcl of the suite) and the cases (the other *.tcl
//!    files of the suite): these name no engine.
//!
//! Each spec file runs in a new interpreter with compute and memory limits
//! and no capability: no file, channel, exec, or network command. The
//! native commands read only the cells below the cell folders and the spec
//! data root. The cell folders are, in order: cells/ and cells/gen/ of the
//! suite, the data root, and each --cells DIR.
//!
//! With --adapter exec:CMD, the adapter is a program in another process
//! (ADAPTER.md of the suite): tools/spec/adapter/exec.tcl sends each verb to
//! it as one JSON line. With --build CMD, each build runs `CMD CELL OUTDIR`
//! first.
//!
//! `spec::_write JSON` writes the base cell of a cell description to the
//! temp folder of the run (tools/spec/cellwrite.zig). `spec::_case DICT`
//! gives the metadata of each case to the JSON report.
//!
//! Usage: tile57-spec [--json] [--suite DIR] [--cells DIR]... [--adapter tile57|maplibre|exec:CMD] [--build CMD] [--timeout SECONDS] [--data DIR] [FILE|DIR]...
//!        tile57-spec write DESC.json OUT.000

const std = @import("std");
const ztcl = @import("ztcl");
const tile57 = @import("tile57");
const spec_options = @import("spec_options");
/// The MapLibre adapter needs charttable, a lazy dependency: without
/// -Dmaplibre the runner has a stub in its place.
const maplibre = if (spec_options.maplibre) @import("maplibre.zig") else @import("maplibre_none.zig");
const binding = @import("tile57_tcl");
const cellwrite = @import("cellwrite.zig");

const Interp = ztcl.interp.Interp;
const Value = ztcl.value.Value;
const Error = ztcl.interp.Error;
const Cmd = ztcl.interp.Cmd;

/// The compute units of one spec file.
const COMPUTE_LIMIT: u64 = 2_000_000_000;
/// The heap of the interpreter of one spec file.
const MEM_LIMIT: usize = 256 << 20;

/// The files of the adapters, in the program, so that no path of the
/// runner depends on the working folder.
const adapter_tile57 = @embedFile("adapter/tile57.tcl");
const adapter_exec = @embedFile("adapter/exec.tcl");
const adapter_maplibre = @embedFile("adapter/maplibre.tcl");
/// The default build program of the MapLibre adapter. The runner writes it
/// to the temp folder of the run.
const build_maplibre = @embedFile("build/tile57-maplibre.tcl");

/// A file of the prelude: its name for the messages, and its text.
const Source = struct { name: []const u8, text: []const u8 };

/// The top folders of the suite that hold no cases.
const SUITE_SKIP = [_][]const u8{ "lib", "cells", "lint", "bin", "test" };

const USAGE = "usage: tile57-spec [--json] [--suite DIR] [--cells DIR]... [--adapter tile57|maplibre|exec:CMD] [--build CMD] [--timeout SECONDS] [--data DIR] [FILE|DIR]...\n";

const Status = enum { pass, fail, skip, na };

/// One result of the run, as it goes to the JSON report.
const Outcome = struct {
    file: []const u8,
    suite: []const u8,
    clause: []const u8,
    title: []const u8,
    status: Status,
    message: []const u8,
    /// The metadata of the case (spec::_case).
    id: []const u8 = "",
    area: []const u8 = "",
    level: []const u8 = "",
    source: []const []const u8 = &.{},
    requires: []const []const u8 = &.{},
    cell: []const u8 = "",
    at: ?[2]f64 = null,
    scale: ?f64 = null,
    mariner: RawJson = .{ .text = "{}" },
    /// The time of the case, in milliseconds.
    ms: Millis = .{ .ms = 0 },
    /// The item fields that the case selected on and the adapter does not
    /// fill.
    unchecked: []const []const u8 = &.{},
};

/// The metadata of the case that spec::_emit reports next.
const Meta = struct {
    id: []const u8 = "",
    area: []const u8 = "",
    level: []const u8 = "",
    requires: []const []const u8 = &.{},
    cell: []const u8 = "",
    at: ?[2]f64 = null,
    scale: ?f64 = null,
    mariner: []const u8 = "{}",
};

/// A JSON text that goes to the report as it is.
const RawJson = struct {
    text: []const u8,
    pub fn jsonStringify(self: RawJson, w: *std.json.Stringify) !void {
        try w.print("{s}", .{self.text});
    }
};

/// A time in milliseconds, with 3 decimals in the report.
const Millis = struct {
    ms: f64,
    pub fn jsonStringify(self: Millis, w: *std.json.Stringify) !void {
        try w.print("{d:.3}", .{self.ms});
    }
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
    /// The adapter in another process, with --adapter exec:CMD.
    ex: ?*Exec = null,
    /// The MapLibre adapter, with --adapter maplibre.
    ml: ?*ML = null,
    /// The build of the system under test, for exec and maplibre.
    builds: ?Builds = null,
    /// The temp folder of the run, $TMPDIR/tile57-spec-PID. The runner
    /// deletes it at exit.
    tmp: []const u8 = "",
    /// The metadata of the next result, from spec::_case.
    meta: ?Meta = null,
    /// The start of the case that runs, in nanoseconds: the end of the last
    /// case, or the start of the file after the prelude.
    case_start: i96 = 0,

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
};

/// The read policy of the tile57:: package: the read roots only.
fn readOk(ctx: ?*anyopaque, real: []const u8) bool {
    const st: *State = @ptrCast(@alignCast(ctx.?));
    return st.readable(real);
}

fn realPath(st: *State, path: []const u8) ?[]const u8 {
    return std.Io.Dir.cwd().realPathFileAlloc(st.io, path, st.gpa) catch null;
}

fn isDir(st: *State, path: []const u8) bool {
    var dir = std.Io.Dir.cwd().openDir(st.io, path, .{}) catch return false;
    dir.close(st.io);
    return true;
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
    var status = std.meta.stringToEnum(Status, try it.str(argv[5])) orelse return it.fail("bad status", .{});
    var message = try st.dupe(try it.str(argv[6]));
    // A stopped adapter program fails the case in which it stopped, and
    // each later case of the file.
    if (st.ex) |ex| if (ex.lost) |lost| {
        if (!ex.lost_now) {
            message = "the adapter program stopped";
        } else if (status != .fail) message = lost;
        status = .fail;
        ex.lost_now = false;
    };
    const now = std.Io.Timestamp.now(st.io, .awake).toNanoseconds();
    const m = st.meta orelse Meta{};
    st.meta = null;
    st.outcomes.append(st.gpa, .{
        .file = st.file,
        .suite = try st.dupe(try it.str(argv[1])),
        .clause = try st.dupe(try it.str(argv[2])),
        .title = try st.dupe(try it.str(argv[3])),
        .status = status,
        .message = message,
        .id = m.id,
        .area = m.area,
        .level = m.level,
        .source = try strList(it, st, argv[4]),
        .requires = m.requires,
        .cell = m.cell,
        .at = m.at,
        .scale = m.scale,
        .mariner = .{ .text = m.mariner },
        .ms = .{ .ms = @as(f64, @floatFromInt(now - st.case_start)) / 1e6 },
        .unchecked = try unchecked(it, st),
    }) catch return error.OutOfMemory;
    st.case_start = std.Io.Timestamp.now(st.io, .awake).toNanoseconds();
    return Value.empty;
}

/// A Tcl list of strings, copied to the memory of the run.
fn strList(it: *Interp, st: *State, v: Value) Error![]const []const u8 {
    const items = try it.list(v);
    const out = st.gpa.alloc([]const u8, items.len) catch return error.OutOfMemory;
    for (items, out) |x, *o| o.* = try st.dupe(try it.str(x));
    return out;
}

/// The keys of ::spec::unchecked of the DSL, sorted, each one once.
fn unchecked(it: *Interp, st: *State) Error![]const []const u8 {
    const v = it.getVar("::spec::unchecked") catch return &.{};
    const keys = try strList(it, st, v);
    const sorted: [][]const u8 = @constCast(keys);
    std.mem.sort([]const u8, sorted, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    var n: usize = 0;
    for (sorted) |k| {
        if (n > 0 and std.mem.eql(u8, sorted[n - 1], k)) continue;
        sorted[n] = k;
        n += 1;
    }
    return sorted[0..n];
}

/// `spec::_case DICT`: the metadata of the case that spec::_emit reports
/// next. The keys are id, area, level, source, requires, cell, at, scale,
/// and mariner (ADAPTER.md of the suite).
fn cmdCase(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
    if (argv.len != 2) return it.wrongArgs("spec::_case dict");
    const st = State.of(it);
    const kv = try it.list(argv[1]);
    if (kv.len % 2 != 0) return it.fail("spec::_case needs key value pairs", .{});
    var m = Meta{};
    var k: usize = 0;
    while (k < kv.len) : (k += 2) {
        const key = try it.str(kv[k]);
        const v = kv[k + 1];
        const eql = std.mem.eql;
        if (eql(u8, key, "id")) {
            m.id = try st.dupe(try it.str(v));
        } else if (eql(u8, key, "area")) {
            m.area = try st.dupe(try it.str(v));
        } else if (eql(u8, key, "level")) {
            m.level = try st.dupe(try it.str(v));
        } else if (eql(u8, key, "requires")) {
            m.requires = try strList(it, st, v);
        } else if (eql(u8, key, "cell")) {
            m.cell = try st.dupe(try it.str(v));
        } else if (eql(u8, key, "at")) {
            const xy = try it.list(v);
            m.at = if (xy.len == 2) .{ it.real(xy[0]) catch continue, it.real(xy[1]) catch continue } else null;
        } else if (eql(u8, key, "scale")) {
            m.scale = it.real(v) catch null;
        } else if (eql(u8, key, "mariner")) {
            m.mariner = st.dupe(marinerJson(it, v) catch "{}") catch return error.OutOfMemory;
        }
    }
    st.meta = m;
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

/// An adapter program (ADAPTER.md of the suite, "An adapter in another
/// process"). It runs for the whole run: one JSON request goes to its stdin
/// for each line, and one JSON response comes back on its stdout.
const Exec = struct {
    /// The shell command line of the program.
    cmd: []const u8,
    child: std.process.Child,
    w: std.Io.File.Writer,
    r: std.Io.File.Reader,
    /// The time limit of one response, in milliseconds.
    timeout_ms: i64,
    /// The answer of the handshake: the contract, the levels, and the item
    /// fields that the program fills (all fields when it names none).
    contract: []const u8 = "1",
    levels: []const []const u8 = &.{},
    fields: []const []const u8 = &all_fields,
    /// The build that the program has, by "CELL\x00SETTINGS".
    sent: []const u8 = "",
    /// The message of the stop, when the program stopped or gave no
    /// response in the time limit. The runner then stops the program, and
    /// each later case of the file fails. The next file starts it again.
    lost: ?[]const u8 = null,
    /// True when the program stopped in the case that runs.
    lost_now: bool = false,
};

/// The fields of a display item.
const all_fields = [_][]const u8{ "kind", "id", "color", "viewingGroup", "priority", "plane", "class", "order" };

fn startExec(st: *State, cmd: []const u8, timeout_ms: i64) !*Exec {
    const ex = try st.gpa.create(Exec);
    // The command is a shell command line, so that it can carry arguments.
    const child = try std.process.spawn(st.io, .{
        .argv = &.{ "/bin/sh", "-c", cmd },
        .stdin = .pipe,
        .stdout = .pipe,
    });
    ex.* = .{
        .cmd = cmd,
        .child = child,
        .w = child.stdin.?.writerStreaming(st.io, try st.gpa.alloc(u8, 64 << 10)),
        .r = child.stdout.?.readerStreaming(st.io, try st.gpa.alloc(u8, LINE_MAX)),
        .timeout_ms = timeout_ms,
    };
    errdefer if (ex.child.id != null) ex.child.kill(st.io);
    const resp = try exchange(st, ex, "{\"verb\":\"levels\"}");
    defer st.heap.free(resp);
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, st.gpa, resp, .{});
    if (parsed != .object) return error.BadHandshake;
    ex.levels = try strings(st, parsed.object.get("levels") orelse return error.BadHandshake);
    if (parsed.object.get("fields")) |f| ex.fields = try strings(st, f);
    // With no key contract, the program has contract 1.
    if (parsed.object.get("contract")) |c| ex.contract = switch (c) {
        .integer => |n| try std.fmt.allocPrint(st.gpa, "{d}", .{n}),
        .string, .number_string => |t| try st.dupe(t),
        else => try std.json.Stringify.valueAlloc(st.gpa, c, .{}),
    };
    return ex;
}

/// Starts the program again at the start of a file when it stopped in
/// the last file. When it does not start, each case of the file fails.
fn restartExec(st: *State) void {
    const old = st.ex.?;
    if (old.lost == null) return;
    st.ex = startExec(st, old.cmd, old.timeout_ms) catch {
        old.lost_now = false;
        return;
    };
}

fn strings(st: *State, v: std.json.Value) ![]const []const u8 {
    if (v != .array) return error.BadHandshake;
    var out = std.ArrayList([]const u8).empty;
    for (v.array.items) |x| if (x == .string) try out.append(st.gpa, try st.dupe(x.string));
    return out.items;
}

fn stopExec(st: *State, ex: *Exec) void {
    if (ex.child.id == null) return;
    if (ex.child.stdin) |f| f.close(st.io);
    ex.child.stdin = null;
    _ = ex.child.wait(st.io) catch {};
}

/// Sends one request line, and gives the response line. The response must
/// come in the time limit.
fn exchange(st: *State, ex: *Exec, req: []const u8) ![]const u8 {
    ex.w.interface.writeAll(req) catch return error.AdapterClosed;
    ex.w.interface.writeByte('\n') catch return error.AdapterClosed;
    ex.w.interface.flush() catch return error.AdapterClosed;
    const r = &ex.r.interface;
    const deadline = std.Io.Timestamp.now(st.io, .awake).toMilliseconds() + ex.timeout_ms;
    while (true) {
        const have = r.buffered();
        if (std.mem.indexOfScalar(u8, have, '\n')) |n| {
            const line = try st.heap.dupe(u8, have[0..n]);
            r.toss(n + 1);
            return line;
        }
        if (have.len == r.buffer.len) return error.StreamTooLong;
        const left = deadline - std.Io.Timestamp.now(st.io, .awake).toMilliseconds();
        if (left <= 0) return error.Timeout;
        var fds = [_]std.posix.pollfd{.{ .fd = ex.child.stdout.?.handle, .events = std.posix.POLL.IN, .revents = 0 }};
        if (try std.posix.poll(&fds, @intCast(@min(left, std.math.maxInt(i32)))) == 0) return error.Timeout;
        r.fillMore() catch |e| return if (e == error.EndOfStream) error.AdapterClosed else e;
    }
}

/// Records the stop of the program, and stops it. Gives the message of
/// the case.
fn execLost(st: *State, ex: *Exec, e: anyerror) Error![]const u8 {
    const msg = switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Timeout => std.fmt.allocPrint(st.gpa, "the adapter program gave no response in {d} s", .{@divTrunc(ex.timeout_ms + 999, 1000)}) catch return error.OutOfMemory,
        error.AdapterClosed => "the adapter program stopped",
        else => std.fmt.allocPrint(st.gpa, "the adapter program stopped: {s}", .{@errorName(e)}) catch return error.OutOfMemory,
    };
    ex.lost = msg;
    ex.lost_now = true;
    if (ex.child.id != null) ex.child.kill(st.io);
    return msg;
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
    if (ex.lost != null) return it.failCode("SPEC ADAPTER", "the adapter program stopped", .{});
    const resp = exchange(st, ex, req) catch |e|
        return it.failCode("SPEC ADAPTER", "{s}", .{try execLost(st, ex, e)});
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

/// `adapter::_exec VERB ?ARG ...?`: one verb of ADAPTER.md of the suite,
/// sent to the adapter program. `levels` and `fields` come from the handshake.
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
    if (eql(u8, verb, "contract")) return strVal(it, ex.contract);
    if (eql(u8, verb, "levels") or eql(u8, verb, "fields")) {
        var items = std.ArrayList(Value).empty;
        for (if (verb[0] == 'l') ex.levels else ex.fields) |l| try items.append(it.alloc(), try strVal(it, l));
        return listVal(it, items.items);
    }
    if (eql(u8, verb, "reset")) {
        b.cell = null;
        b.mariner = "{}";
        ex.sent = "";
        // The DSL resets outside the checks of a case. A stopped program
        // gives no error here: spec::_emit fails the case.
        if (ex.lost != null) return Value.empty;
        return execRequest(it, st, ex, "{\"verb\":\"reset\"}") catch |e|
            if (ex.lost != null) Value.empty else e;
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
/// *.tcl outside lib/ and outside the top folders `skip`), sorted.
fn collect(st: *State, path: []const u8, skip: []const []const u8, out: *std.ArrayList([]const u8)) !void {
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
        const top = e.path[0 .. std.mem.indexOfScalar(u8, e.path, '/') orelse 0];
        if (for (skip) |x| {
            if (std.mem.eql(u8, top, x)) break true;
        } else false) continue;
        try found.append(st.gpa, try std.fs.path.join(st.gpa, &.{ path, e.path }));
    }
    std.mem.sort([]const u8, found.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    try out.appendSlice(st.gpa, found.items);
}

/// Stops the run with exit status 2 and one line on stderr: a file of the
/// prelude or a case file that does not load, or a run with no case.
fn stop(st: *State, comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("error: " ++ fmt ++ "\n", args);
    if (st.ex) |ex| stopExec(st, ex);
    if (st.tmp.len > 0) std.Io.Dir.cwd().deleteTree(st.io, st.tmp) catch {};
    std.process.exit(2);
}

/// Runs the script `text` of the file `name`. A script error outside a case
/// stops the run: the file does not load.
fn evalText(it: *Interp, st: *State, name: []const u8, text: []const u8) void {
    _ = it.eval(text) catch |e| {
        if (e != error.TclError) stop(st, "{s} does not load: {s}", .{ name, @errorName(e) });
        const msg = it.str(it.result) catch "?";
        const line = msg[0 .. std.mem.indexOfScalar(u8, msg, '\n') orelse msg.len];
        stop(st, "{s} does not load: {s}", .{ name, line });
    };
}

fn runFile(st: *State, prelude: []const Source, path: []const u8, json: bool) !void {
    var it: Interp = undefined;
    try it.init(st.heap);
    defer it.deinit();
    it.compute_limit = COMPUTE_LIMIT;
    it.mem_limit = MEM_LIMIT;
    it.user = st;
    st.file = try st.dupe(path);
    if (st.ex != null) restartExec(st);
    try it.register("spec::_emit", cmdEmit);
    try it.register("spec::_case", cmdCase);
    try it.register("spec::_data", cmdData);
    try it.register("spec::_cell", cmdCell);
    try it.register("spec::_write", cellwrite.Hook(State).cmdWrite);
    // The tile57:: package is only in a run of the tile57 adapter: an
    // exec or maplibre run tests another system, and has no tile57::. It
    // reads only below the cell folders and the data root.
    if (st.ex == null and st.ml == null)
        try binding.register(&it, .{ .io = st.io, .gpa = st.heap, .read = readOk, .read_ctx = st });
    defer binding.unregister(&it);
    try it.register("adapter::_exec", cmdExec);
    try it.register("adapter::_ml", cmdMl);
    const before = st.outcomes.items.len;
    for (prelude) |p| evalText(&it, st, p.name, p.text);
    const text = readText(st, path) catch |e| stop(st, "{s} does not load: {s}", .{ path, @errorName(e) });
    defer st.gpa.free(text);
    st.meta = null;
    st.case_start = std.Io.Timestamp.now(st.io, .awake).toNanoseconds();
    evalText(&it, st, path, text);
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
                if (o.unchecked.len > 0) s.unchecked += 1;
            },
            .fail => s.fail += 1,
            .skip => s.skip += 1,
            .na => s.na += 1,
        }
    }
    return out.items;
}

/// The default build program of the MapLibre adapter: the embedded script,
/// written to the temp folder of the run. When TILE57 is not set and the
/// tile57 CLI is next to the runner program, TILE57 names that CLI.
fn defaultBuild(st: *State, env: *std.process.Environ.Map) ![]const u8 {
    const path = try std.fs.path.join(st.gpa, &.{ st.tmp, "tile57-maplibre.tcl" });
    try std.Io.Dir.cwd().createDirPath(st.io, st.tmp);
    try std.Io.Dir.cwd().writeFile(st.io, .{ .sub_path = path, .data = build_maplibre });
    const have = env.get("TILE57");
    if (have == null or have.?.len == 0) {
        if (std.process.executableDirPathAlloc(st.io, st.gpa)) |dir| {
            const cli = try std.fs.path.join(st.gpa, &.{ dir, "tile57" });
            if (std.Io.Dir.cwd().access(st.io, cli, .{})) |_| try env.put("TILE57", cli) else |_| {}
        } else |_| {}
    }
    return std.fmt.allocPrint(st.gpa, "tclsh {s}", .{try shellQuote(st.gpa, path)});
}

/// A word for /bin/sh: the text in single quotes.
fn shellQuote(gpa: std.mem.Allocator, text: []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    try out.writer.writeByte('\'');
    for (text) |c| if (c == '\'') try out.writer.writeAll("'\\''") else try out.writer.writeByte(c);
    try out.writer.writeByte('\'');
    return out.written();
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len > 1 and std.mem.eql(u8, args[1], "write")) cellwrite.cli(gpa, io, args[2..]);

    // The state lives for the whole run: its memory comes from the arena of
    // the process.
    var st = State{ .gpa = init.arena.allocator(), .heap = init.gpa, .io = io };
    var json = false;
    var adapter: []const u8 = "tile57";
    var data: ?[]const u8 = init.environ_map.get("TILE57_SPEC_DATA");
    var build_cmd: ?[]const u8 = null;
    // The time limit of one response of an adapter program.
    var timeout_ms: i64 = 30_000;
    var suite_arg: ?[]const u8 = null;
    var cells = std.ArrayList([]const u8).empty;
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
        } else if (std.mem.eql(u8, a, "--timeout") and i + 1 < args.len) {
            i += 1;
            const secs = std.fmt.parseFloat(f64, args[i]) catch -1;
            if (!(secs > 0 and secs < 1e6)) {
                std.debug.print("error: bad --timeout \"{s}\": must be a number of seconds over 0\n", .{args[i]});
                std.process.exit(2);
            }
            timeout_ms = @intFromFloat(@ceil(secs * 1000));
        } else if (std.mem.eql(u8, a, "--data") and i + 1 < args.len) {
            i += 1;
            data = args[i];
        } else if (std.mem.eql(u8, a, "--suite") and i + 1 < args.len) {
            i += 1;
            suite_arg = args[i];
        } else if (std.mem.eql(u8, a, "--cells") and i + 1 < args.len) {
            i += 1;
            try cells.append(gpa, args[i]);
        } else if (std.mem.startsWith(u8, a, "-")) {
            std.debug.print(USAGE, .{});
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
    // The suite: --suite DIR, else TILE57_SPEC_SUITE, else ./spec-suite.
    const env_suite = init.environ_map.get("TILE57_SPEC_SUITE");
    // With no suite and no FILE, the run has no case to run: one line and
    // exit status 0. A FILE needs the DSL of a suite.
    const suite: []const u8 = suite_arg orelse if (env_suite != null and env_suite.?.len > 0) env_suite.? else if (isDir(&st, "spec-suite")) "spec-suite" else {
        if (paths.items.len > 0) {
            std.debug.print("error: no spec suite for the files: give --suite DIR, set TILE57_SPEC_SUITE, or clone the suite to ./spec-suite\n", .{});
            std.process.exit(2);
        }
        std.debug.print("tile57-spec: no spec suite. Give --suite DIR, set TILE57_SPEC_SUITE, or clone the suite to ./spec-suite.\n", .{});
        std.process.exit(0);
    };
    if (!isDir(&st, suite)) {
        std.debug.print("error: no spec suite folder \"{s}\"\n", .{suite});
        std.process.exit(2);
    }
    st.tmp = try std.fmt.allocPrint(gpa, "{s}/tile57-spec-{d}", .{ init.environ_map.get("TMPDIR") orelse "/tmp", std.c.getpid() });
    defer std.Io.Dir.cwd().deleteTree(io, st.tmp) catch {};
    if (exec_cmd != null or is_ml) {
        st.builds = .{
            // The MapLibre adapter builds with tile57 when no build program is given.
            .cmd = build_cmd orelse if (is_ml) try defaultBuild(&st, init.environ_map) else null,
            .out_root = st.tmp,
            .env = init.environ_map,
        };
    }
    if (exec_cmd) |cmd| {
        st.ex = startExec(&st, cmd, timeout_ms) catch |e| {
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
    // The default data root is spec-data/ at the repo root, when it is there.
    if (data == null) {
        std.Io.Dir.cwd().access(io, "spec-data", .{}) catch {};
        if (realPath(&st, "spec-data")) |_| data = "spec-data";
    }

    // The cell folders, in order: SUITE/cells, SUITE/cells/gen, the data
    // root, and each --cells DIR. Each one is a read root.
    const suite_cells = [_][]const u8{
        try std.fs.path.join(gpa, &.{ suite, "cells" }),
        try std.fs.path.join(gpa, &.{ suite, "cells", "gen" }),
    };
    for (suite_cells) |d| if (realPath(&st, d)) |r| {
        try st.cell_dirs.append(gpa, r);
        try st.read_roots.append(gpa, r);
    };
    if (data) |d| if (realPath(&st, d)) |r| {
        st.data_root = r;
        try st.read_roots.append(gpa, r);
        try st.cell_dirs.append(gpa, r);
    };
    for (cells.items) |d| if (realPath(&st, d)) |r| {
        try st.cell_dirs.append(gpa, r);
        try st.read_roots.append(gpa, r);
    };

    tile57.portray.setQuiet(true);
    // The prelude: the DSL of the suite (lib/spec.tcl, then lib/cell.tcl
    // when it is there), then the file of the adapter.
    var prelude = std.ArrayList(Source).empty;
    const spec_tcl = try std.fs.path.join(gpa, &.{ suite, "lib", "spec.tcl" });
    try prelude.append(gpa, .{ .name = spec_tcl, .text = readText(&st, spec_tcl) catch |e| stop(&st, "{s} does not load: {s}", .{ spec_tcl, @errorName(e) }) });
    const cell_tcl = try std.fs.path.join(gpa, &.{ suite, "lib", "cell.tcl" });
    if (std.Io.Dir.cwd().access(io, cell_tcl, .{})) |_|
        try prelude.append(gpa, .{ .name = cell_tcl, .text = readText(&st, cell_tcl) catch |e| stop(&st, "{s} does not load: {s}", .{ cell_tcl, @errorName(e) }) })
    else |_| {}
    try prelude.append(gpa, if (st.ex != null)
        .{ .name = "adapter/exec.tcl", .text = adapter_exec }
    else if (st.ml != null)
        .{ .name = "adapter/maplibre.tcl", .text = adapter_maplibre }
    else
        .{ .name = "adapter/tile57.tcl", .text = adapter_tile57 });
    // A FILE|DIR is a path from the working folder, else below the suite.
    // With none: each case of the suite.
    var files = std.ArrayList([]const u8).empty;
    if (paths.items.len == 0) try collect(&st, suite, &SUITE_SKIP, &files);
    for (paths.items) |p| {
        const below = try std.fs.path.join(gpa, &.{ suite, p });
        const found = if (std.Io.Dir.cwd().access(io, p, .{})) |_| p else |_| if (std.Io.Dir.cwd().access(io, below, .{})) |_| below else |_| p;
        try collect(&st, found, &.{}, &files);
    }
    for (files.items) |f| try runFile(&st, prelude.items, f, json);
    // A run with a suite and no case is an error: a gate must not pass on
    // it.
    if (st.outcomes.items.len == 0) stop(&st, "no case ran", .{});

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
    if (failed) {
        // exit skips the deferred calls.
        std.Io.Dir.cwd().deleteTree(io, st.tmp) catch {};
        std.process.exit(1);
    }
}
