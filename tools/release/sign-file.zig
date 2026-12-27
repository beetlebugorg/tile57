//! Signs a file of a release with the Ed25519 key of the owner.
//!
//!   zig run tools/release/sign-file.zig -- FILE
//!       reads the secret key (the seed, 64 hex digits) from the standard
//!       input, writes FILE.sig, the signature of the bytes of FILE in
//!       hex, and prints the public key. tools/release/sign.tcl uses it
//!       for SHA256SUMS, on the machine of the owner. The seed is in no argument, no environment
//!       variable, and no output.
//!   zig run tools/release/sign-file.zig -- --keygen
//!       prints a new secret key and its public key, for the tests
//!       (tools/test/release-gate.sh).
//!
//! The form of FILE.sig is the one that tools/release/verify.zig reads.
//!
//! Exit status: 0 on success, 1 on a bad key or a file error, 2 on a
//! wrong call.

const std = @import("std");
const Io = std.Io;
const Ed25519 = std.crypto.sign.Ed25519;

fn fail(status: u8, comptime msg: []const u8) noreturn {
    std.debug.print("sign-file: " ++ msg ++ "\n", .{});
    std.process.exit(status);
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 2) fail(2, "usage: sign-file FILE < KEY | sign-file --keygen");
    var out_buf: [1024]u8 = undefined;
    var out_w = Io.File.stdout().writer(io, &out_buf);
    const out = &out_w.interface;
    if (std.mem.eql(u8, args[1], "--keygen")) {
        const kp = Ed25519.KeyPair.generate(io);
        try out.print("secret key: {s}\npublic key: {s}\n", .{
            std.fmt.bytesToHex(kp.secret_key.seed(), .lower),
            std.fmt.bytesToHex(kp.public_key.toBytes(), .lower),
        });
        return out.flush();
    }
    var in_buf: [256]u8 = undefined;
    defer std.crypto.secureZero(u8, &in_buf);
    var in_r = Io.File.stdin().reader(io, &in_buf);
    const line = (in_r.interface.takeDelimiter('\n') catch fail(1, "the key is not 64 hex digits")) orelse "";
    const hex = std.mem.trim(u8, line, " \t\r\n");
    var seed: [Ed25519.KeyPair.seed_length]u8 = undefined;
    defer std.crypto.secureZero(u8, &seed);
    if (hex.len != 2 * seed.len) fail(1, "the key is not 64 hex digits");
    _ = std.fmt.hexToBytes(&seed, hex) catch fail(1, "the key is not 64 hex digits");
    const kp = Ed25519.KeyPair.generateDeterministic(seed) catch fail(1, "a bad key");
    const cwd = Io.Dir.cwd();
    const bytes = cwd.readFileAlloc(io, args[1], a, .limited(64 << 20)) catch fail(1, "cannot read the file");
    const sig = std.fmt.bytesToHex((try kp.sign(bytes, null)).toBytes(), .lower);
    const path = try std.fmt.allocPrint(a, "{s}.sig", .{args[1]});
    try cwd.writeFile(io, .{ .sub_path = path, .data = &sig });
    try out.print("sign-file: {s}, key {s}\n", .{ path, std.fmt.bytesToHex(kp.public_key.toBytes(), .lower) });
    try out.flush();
}
