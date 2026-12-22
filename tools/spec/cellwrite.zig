//! The written cells of the spec runner.
//!
//! A case describes a small chart as JSON (the cell description of
//! `tile57.enc.Description`). The hook `spec::_write JSON` writes its base
//! cell with the S-57 writer of tile57 and gives the path of the file. Each
//! adapter then builds the file as it builds a cell of the cell folders.
//!
//! The path is RUN/cells/HASH/NAME.000. RUN is the temp folder of the run,
//! HASH is the first 12 hex digits of the SHA-256 of the JSON bytes, and
//! NAME is the name of the description. The same JSON gives the same path,
//! and the runner writes it one time in a run. The folder RUN/cells is a
//! read root, so `tile57::chart open` reads the file.
//!
//! `tile57-spec write DESC.json OUT.000` writes one description to a file,
//! for a runner in another language.

const std = @import("std");
const ztcl = @import("ztcl");
const tile57 = @import("tile57");

const Interp = ztcl.interp.Interp;
const Value = ztcl.value.Value;
const Error = ztcl.interp.Error;
const Cmd = ztcl.interp.Cmd;
const Description = tile57.enc.Description;
const Detail = tile57.enc.Detail;

/// The bytes of the base cell of `json`, or the error text in `detail`.
fn cellBytes(gpa: std.mem.Allocator, json: []const u8, detail: *Detail) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const desc = try Description.parse(arena.allocator(), json, detail);
    return desc.write(gpa, detail);
}

/// The text of a writer error: the detail of the error, else its name.
fn message(e: anyerror, detail: *const Detail) []const u8 {
    return if (detail.text.len > 0) detail.text else @errorName(e);
}

/// The first 12 hex digits of the SHA-256 of `bytes`.
fn hash12(bytes: []const u8) [12]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    return hex[0..12].*;
}

/// The `spec::_write JSON` command for the runner state `State`. The state
/// has the fields `gpa`, `heap`, `io`, `read_roots`, and `tmp` (the temp
/// folder of the run).
pub fn Hook(comptime State: type) type {
    return struct {
        pub fn cmdWrite(it: *Interp, argv: []const Value, _: ?*Cmd) Error!Value {
            if (argv.len != 2) return it.wrongArgs("spec::_write json");
            const st: *State = @ptrCast(@alignCast(it.user.?));
            const json = try it.str(argv[1]);

            var detail: Detail = .{};
            var arena = std.heap.ArenaAllocator.init(st.heap);
            defer arena.deinit();
            const desc = Description.parse(arena.allocator(), json, &detail) catch |e|
                return it.fail("cell: {s}", .{message(e, &detail)});

            const root = std.fmt.allocPrint(it.alloc(), "{s}/cells", .{st.tmp}) catch return error.OutOfMemory;
            const h = hash12(json);
            const dir = std.fmt.allocPrint(it.alloc(), "{s}/{s}", .{ root, &h }) catch return error.OutOfMemory;
            const path = std.fmt.allocPrint(it.alloc(), "{s}/{s}.000", .{ dir, desc.name }) catch return error.OutOfMemory;
            const cwd = std.Io.Dir.cwd();
            if (cwd.access(st.io, path, .{})) |_| {
                return .{ .str = path };
            } else |_| {}

            const bytes = desc.write(st.heap, &detail) catch |e|
                return it.fail("cell: {s}", .{message(e, &detail)});
            defer st.heap.free(bytes);
            cwd.createDirPath(st.io, dir) catch |e| return it.fail("cell: cannot make \"{s}\": {s}", .{ dir, @errorName(e) });
            // The file appears whole or not at all: a later call finds it
            // only after the write.
            const part = std.fmt.allocPrint(it.alloc(), "{s}.part", .{path}) catch return error.OutOfMemory;
            cwd.writeFile(st.io, .{ .sub_path = part, .data = bytes }) catch |e|
                return it.fail("cell: cannot write \"{s}\": {s}", .{ path, @errorName(e) });
            cwd.rename(part, cwd, path, st.io) catch |e|
                return it.fail("cell: cannot write \"{s}\": {s}", .{ path, @errorName(e) });

            const real = cwd.realPathFileAlloc(st.io, root, st.gpa) catch |e|
                return it.fail("cell: cannot read \"{s}\": {s}", .{ root, @errorName(e) });
            for (st.read_roots.items) |r| {
                if (std.mem.eql(u8, r, real)) break;
            } else st.read_roots.append(st.gpa, real) catch return error.OutOfMemory;
            return .{ .str = path };
        }
    };
}

/// `tile57-spec write DESC.json OUT.000`: exit 0, or exit 1 with the error
/// text `cell: MESSAGE`. Wrong arguments exit 2.
pub fn cli(gpa: std.mem.Allocator, io: std.Io, args: []const [:0]const u8) noreturn {
    if (args.len != 2) {
        std.debug.print("usage: tile57-spec write DESC.json OUT.000\n", .{});
        std.process.exit(2);
    }
    const cwd = std.Io.Dir.cwd();
    const json = cwd.readFileAlloc(io, args[0], gpa, .limited(16 << 20)) catch |e| {
        std.debug.print("cell: cannot read \"{s}\": {s}\n", .{ args[0], @errorName(e) });
        std.process.exit(1);
    };
    var detail: Detail = .{};
    const bytes = cellBytes(gpa, json, &detail) catch |e| {
        std.debug.print("cell: {s}\n", .{message(e, &detail)});
        std.process.exit(1);
    };
    cwd.writeFile(io, .{ .sub_path = args[1], .data = bytes }) catch |e| {
        std.debug.print("cell: cannot write \"{s}\": {s}\n", .{ args[1], @errorName(e) });
        std.process.exit(1);
    };
    std.process.exit(0);
}
