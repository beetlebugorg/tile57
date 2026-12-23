//! `exports LIB HEADER` checks that the library LIB exports exactly the
//! functions that HEADER declares. `zig build exports-test` runs it, and
//! `zig build test` runs it on each target that it can read:
//!
//! - A DLL (`-Dshared` on Windows): the names of its export table.
//! - A static archive of 64-bit ELF objects: the global names of default
//!   visibility in the object of the Zig code. These are the names that the
//!   linker exports from a DLL, so a Linux host finds a leaked name in the
//!   archive that the tests link anyway. The objects of the C libraries are
//!   not in the check: a DLL exports none of their names.
//!
//! It prints each wrong name, and exits 1. A file with no names fails too.

const std = @import("std");

const Names = std.StringArrayHashMapUnmanaged(void);

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 3) fail("use: exports LIB HEADER", .{});
    const cwd = std.Io.Dir.cwd();
    const lib = try cwd.readFileAlloc(init.io, args[1], a, .unlimited);
    const header = try cwd.readFileAlloc(init.io, args[2], a, .unlimited);

    var api: Names = .empty;
    try headerNames(a, header, &api);
    var exported: Names = .empty;
    if (std.mem.startsWith(u8, lib, "MZ")) {
        try dllNames(a, lib, &exported);
    } else if (std.mem.startsWith(u8, lib, ar_magic)) {
        try archiveNames(a, lib, &exported);
    } else fail("{s} is not a DLL and not an archive", .{args[1]});
    if (api.count() == 0) fail("{s} declares no function", .{args[2]});
    if (exported.count() == 0) fail("{s} exports no name", .{args[1]});

    var bad: usize = 0;
    for (exported.keys()) |n| if (!api.contains(n)) {
        std.debug.print("exports: {s} is exported, and the header does not declare it\n", .{n});
        bad += 1;
    };
    for (api.keys()) |n| if (!exported.contains(n)) {
        std.debug.print("exports: {s} is in the header, and the library does not export it\n", .{n});
        bad += 1;
    };
    if (bad != 0) fail("{d} wrong names in {s}", .{ bad, args[1] });
}

fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("exports: " ++ fmt ++ "\n", args);
    std.process.exit(1);
}

/// Each `tile57_NAME(` of the header.
fn headerNames(a: std.mem.Allocator, text: []const u8, out: *Names) !void {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, text, i, "tile57_")) |at| {
        var end = at;
        while (end < text.len and isWord(text[end])) end += 1;
        i = end;
        if (at > 0 and isWord(text[at - 1])) continue;
        if (end < text.len and text[end] == '(') try out.put(a, text[at..end], {});
    }
}

fn isWord(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn int(comptime T: type, b: []const u8, at: usize) T {
    return std.mem.readInt(T, b[at..][0..@sizeOf(T)], .little);
}

fn stringAt(b: []const u8, at: usize) []const u8 {
    return std.mem.sliceTo(b[at..], 0);
}

/// The names of the export table of a PE file.
fn dllNames(a: std.mem.Allocator, b: []const u8, out: *Names) !void {
    const pe = int(u32, b, 0x3c);
    if (!std.mem.eql(u8, b[pe..][0..4], "PE\x00\x00")) fail("the file has no PE header", .{});
    const section_count = int(u16, b, pe + 6);
    const optional = pe + 24;
    const sections = optional + int(u16, b, pe + 20);
    // The data directories start at a different offset in PE32 and PE32+.
    const dirs: usize = if (int(u16, b, optional) == 0x20b) 112 else 96;
    const Rva = struct {
        b: []const u8,
        sections: usize,
        count: usize,
        fn at(s: @This(), rva: u32) usize {
            for (0..s.count) |i| {
                const h = s.sections + i * 40;
                const va = int(u32, s.b, h + 12);
                if (rva >= va and rva - va < int(u32, s.b, h + 16)) return int(u32, s.b, h + 20) + (rva - va);
            }
            fail("the address 0x{x} is in no section", .{rva});
        }
    };
    const map: Rva = .{ .b = b, .sections = sections, .count = section_count };
    const table_rva = int(u32, b, optional + dirs);
    if (table_rva == 0) return;
    const table = map.at(table_rva);
    const names = map.at(int(u32, b, table + 32));
    for (0..int(u32, b, table + 24)) |i| {
        try out.put(a, stringAt(b, map.at(int(u32, b, names + i * 4))), {});
    }
}

const ar_magic = "!<arch>\n";
/// The end of the name of the member that has the Zig code.
const zig_object = "_zcu.o";

/// The visible names of the object of the Zig code in a static archive.
fn archiveNames(a: std.mem.Allocator, b: []const u8, out: *Names) !void {
    var long_names: []const u8 = "";
    var found = false;
    var at: usize = ar_magic.len;
    while (at + 60 <= b.len) {
        const head = b[at..][0..60];
        const size = try std.fmt.parseInt(usize, std.mem.trimEnd(u8, head[48..58], " "), 10);
        const body = b[at + 60 ..][0..size];
        at += 60 + size + (size & 1);
        var name = std.mem.trimEnd(u8, head[0..16], " ");
        if (std.mem.eql(u8, name, "//")) {
            long_names = body;
            continue;
        }
        if (name.len > 1 and name[0] == '/' and std.ascii.isDigit(name[1])) {
            name = std.mem.sliceTo(long_names[try std.fmt.parseInt(usize, name[1..], 10)..], '\n');
        }
        if (!std.mem.endsWith(u8, std.mem.trimEnd(u8, name, "/"), zig_object)) continue;
        found = true;
        try elfNames(a, body, out);
    }
    if (!found) fail("the archive has no member *{s}", .{zig_object});
}

/// The defined global and weak names of default visibility in an object.
fn elfNames(a: std.mem.Allocator, b: []const u8, out: *Names) !void {
    if (!std.mem.startsWith(u8, b, "\x7fELF\x02\x01")) fail("the object is not 64-bit little-endian ELF", .{});
    const headers: usize = @intCast(int(u64, b, 40));
    var count: u64 = int(u16, b, 60);
    // An object with many sections has the count in the size of section 0.
    if (count == 0) count = int(u64, b, headers + 32);
    for (0..@intCast(count)) |i| {
        const h = headers + i * 64;
        if (int(u32, b, h + 4) != std.elf.SHT_SYMTAB) continue;
        const symbols = b[@intCast(int(u64, b, h + 24))..][0..@intCast(int(u64, b, h + 32))];
        const strings_header = headers + int(u32, b, h + 40) * @as(usize, 64);
        const strings = b[@intCast(int(u64, b, strings_header + 24))..];
        var s: usize = 0;
        while (s < symbols.len) : (s += 24) {
            const bind = symbols[s + 4] >> 4;
            const visibility = symbols[s + 5] & 3;
            const defined = int(u16, symbols, s + 6) != 0;
            if (defined and visibility == 0 and (bind == 1 or bind == 2)) {
                try out.put(a, stringAt(strings, int(u32, symbols, s)), {});
            }
        }
    }
}
