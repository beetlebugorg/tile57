//! The check of a release before a publish step.
//!
//!   zig run tools/release/verify.zig -- DIR [--key KEYFILE] [--unsigned]
//!
//! DIR has the files of a release and its SHA256SUMS. The tool checks the
//! Ed25519 signature DIR/SHA256SUMS.sig (hex) of the bytes of SHA256SUMS
//! against the public key in KEYFILE (64 hex digits, default
//! tools/release/key.txt), then
//! the SHA-256 of each file that SHA256SUMS names. A file of DIR that
//! SHA256SUMS does not name is a mismatch too, except a `.sig` file: each
//! NAME.sig must be a signature of the file NAME by the same key.
//! `--unsigned` skips the signature: tools/release/sign.tcl uses it on a
//! draft, before it signs.
//!
//! Exit status: 0 when all checks pass, 1 with a message on the first
//! mismatch, 2 on a wrong call.

const std = @import("std");
const Io = std.Io;
const Ed25519 = std.crypto.sign.Ed25519;
const Sha256 = std.crypto.hash.sha2.Sha256;

fn fail(io: Io, comptime fmt: []const u8, args: anytype) noreturn {
    var buf: [1024]u8 = undefined;
    var w = Io.File.stderr().writer(io, &buf);
    w.interface.print("release-verify: " ++ fmt ++ "\n", args) catch {};
    w.interface.flush() catch {};
    std.process.exit(1);
}

/// DIR/NAME.sig must be a signature of `bytes`, the content of DIR/NAME.
fn checkSig(a: std.mem.Allocator, io: Io, dir: []const u8, name: []const u8, bytes: []const u8, public: Ed25519.PublicKey) void {
    const path = std.fmt.allocPrint(a, "{s}/{s}.sig", .{ dir, name }) catch fail(io, "out of memory", .{});
    const text = Io.Dir.cwd().readFileAlloc(io, path, a, .limited(4096)) catch
        fail(io, "{s} has no {s}.sig: the release is not signed", .{ dir, name });
    var sig: [Ed25519.Signature.encoded_length]u8 = undefined;
    const hex = std.mem.trim(u8, text, " \t\r\n");
    if (hex.len != 2 * sig.len) fail(io, "{s}.sig is not 128 hex digits", .{name});
    _ = std.fmt.hexToBytes(&sig, hex) catch fail(io, "{s}.sig is not hex", .{name});
    Ed25519.Signature.fromBytes(sig).verify(bytes, public) catch
        fail(io, "{s}.sig is not a signature of {s} by the key of the owner", .{ name, name });
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    var dir_path: ?[]const u8 = null;
    var key_path: []const u8 = "tools/release/key.txt";
    var unsigned = false;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--unsigned")) {
            unsigned = true;
        } else if (std.mem.eql(u8, args[i], "--key") and i + 1 < args.len) {
            i += 1;
            key_path = args[i];
        } else if (dir_path == null and !std.mem.startsWith(u8, args[i], "--")) {
            dir_path = args[i];
        } else {
            dir_path = null;
            break;
        }
    }
    const dir = dir_path orelse {
        var buf: [256]u8 = undefined;
        var w = Io.File.stderr().writer(io, &buf);
        try w.interface.writeAll("usage: release-verify DIR [--key KEYFILE] [--unsigned]\n");
        try w.interface.flush();
        std.process.exit(2);
    };
    const cwd = Io.Dir.cwd();
    const sums = cwd.readFileAlloc(io, try std.fs.path.join(a, &.{ dir, "SHA256SUMS" }), a, .limited(64 << 20)) catch
        fail(io, "{s} has no SHA256SUMS", .{dir});

    if (!unsigned) {
        const key_text = cwd.readFileAlloc(io, key_path, a, .limited(4096)) catch
            fail(io, "cannot read the public key {s}", .{key_path});
        var pub_bytes: [Ed25519.PublicKey.encoded_length]u8 = undefined;
        const key_hex = std.mem.trim(u8, key_text, " \t\r\n");
        if (key_hex.len != 2 * pub_bytes.len) fail(io, "the public key {s} is not 64 hex digits", .{key_path});
        _ = std.fmt.hexToBytes(&pub_bytes, key_hex) catch fail(io, "the public key {s} is not hex", .{key_path});
        const public = Ed25519.PublicKey.fromBytes(pub_bytes) catch fail(io, "the public key {s} is not a key", .{key_path});
        checkSig(a, io, dir, "SHA256SUMS", sums, public);
        // Any other signature of the release.
        var sd = cwd.openDir(io, dir, .{ .iterate = true }) catch fail(io, "cannot open {s}", .{dir});
        defer sd.close(io);
        var sit = sd.iterate();
        while (try sit.next(io)) |e| {
            if (!std.mem.endsWith(u8, e.name, ".sig") or std.mem.eql(u8, e.name, "SHA256SUMS.sig")) continue;
            const name = try a.dupe(u8, e.name[0 .. e.name.len - 4]);
            const bytes = cwd.readFileAlloc(io, try std.fs.path.join(a, &.{ dir, name }), a, .limited(64 << 20)) catch
                fail(io, "{s}.sig has no file {s}", .{ name, name });
            checkSig(a, io, dir, name, bytes, public);
        }
    }

    var named: std.StringHashMapUnmanaged(void) = .empty;
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, sums, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        // The form of sha256sum: 64 hex digits, a space, a space or a star, the name.
        if (line.len < 67 or line[64] != ' ') fail(io, "a line of SHA256SUMS is not in the form of sha256sum: {s}", .{line});
        const want = line[0..64];
        const name = line[66..];
        if (std.mem.indexOfScalar(u8, name, '/') != null or std.mem.eql(u8, name, "..")) fail(io, "SHA256SUMS names a path: {s}", .{name});
        try named.put(a, name, {});
        var file = cwd.openFile(io, try std.fs.path.join(a, &.{ dir, name }), .{}) catch
            fail(io, "{s} is in SHA256SUMS and not in {s}", .{ name, dir });
        defer file.close(io);
        var rbuf: [64 * 1024]u8 = undefined;
        var r = file.reader(io, &rbuf);
        var h = Sha256.init(.{});
        while (true) {
            const chunk = r.interface.peekGreedy(1) catch |e| switch (e) {
                error.EndOfStream => break,
                else => fail(io, "cannot read {s}", .{name}),
            };
            h.update(chunk);
            r.interface.toss(chunk.len);
        }
        var digest: [Sha256.digest_length]u8 = undefined;
        h.final(&digest);
        const got = std.fmt.bytesToHex(digest, .lower);
        if (!std.mem.eql(u8, &got, want)) fail(io, "{s} does not match SHA256SUMS", .{name});
        n += 1;
    }
    if (n == 0) fail(io, "SHA256SUMS names no file", .{});

    var d = cwd.openDir(io, dir, .{ .iterate = true }) catch fail(io, "cannot open {s}", .{dir});
    defer d.close(io);
    var it = d.iterate();
    while (try it.next(io)) |e| {
        if (e.kind != .file) continue;
        if (named.contains(e.name) or std.mem.eql(u8, e.name, "SHA256SUMS") or std.mem.endsWith(u8, e.name, ".sig")) continue;
        fail(io, "{s} is in {s} and not in SHA256SUMS", .{ e.name, dir });
    }
    var buf: [256]u8 = undefined;
    var w = Io.File.stdout().writer(io, &buf);
    try w.interface.print("release-verify: {d} files{s}\n", .{ n, if (unsigned) "" else ", signature ok" });
    try w.interface.flush();
}
