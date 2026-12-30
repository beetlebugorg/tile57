// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
//
// Checks that tile57.dll exports the functions of include/tile57.h and no
// other name: each `tile57_NAME(` of the header is in the export table of
// the DLL, and each name of that table is in the header. It prints each
// name that differs and exits 1 then. It prints no line when all agree.
//
//   exports tile57.dll include/tile57.h

const std = @import("std");

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 3) {
        std.debug.print("use: exports tile57.dll tile57.h\n", .{});
        return 2;
    }
    const cwd = std.Io.Dir.cwd();
    const dll = try cwd.readFileAlloc(io, args[1], gpa, .limited(1 << 30));
    defer gpa.free(dll);
    const header = try cwd.readFileAlloc(io, args[2], gpa, .limited(1 << 24));
    defer gpa.free(header);

    var exported: std.StringArrayHashMapUnmanaged(void) = .empty;
    defer exported.deinit(gpa);
    peExports(dll, gpa, &exported) catch |e| {
        std.debug.print("exports: {s} is no DLL that this reads ({t})\n", .{ args[1], e });
        return 1;
    };

    var declared: std.StringArrayHashMapUnmanaged(void) = .empty;
    defer declared.deinit(gpa);
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, header, i, "tile57_")) |at| {
        var end = at + "tile57_".len;
        while (end < header.len and (std.ascii.isLower(header[end]) or std.ascii.isDigit(header[end]) or header[end] == '_')) end += 1;
        const word_start = at == 0 or !(std.ascii.isAlphanumeric(header[at - 1]) or header[at - 1] == '_');
        // A call has its `(` right after the name; a comment that names a
        // type, as "a tile57_status (TILE57_OK", has a space.
        if (word_start and end < header.len and header[end] == '(') try declared.put(gpa, header[at..end], {});
        i = end;
    }

    var bad: usize = 0;
    for (declared.keys()) |n| if (!exported.contains(n)) {
        std.debug.print("exports: {s} is in the header, and the DLL does not export it\n", .{n});
        bad += 1;
    };
    for (exported.keys()) |n| if (!declared.contains(n)) {
        std.debug.print("exports: the DLL exports {s}, and the header does not name it\n", .{n});
        bad += 1;
    };
    if (bad != 0) return 1;
    if (exported.count() == 0) {
        std.debug.print("exports: the DLL exports no name\n", .{});
        return 1;
    }
    return 0;
}

/// The names of the export table of the PE file `d`, as slices of `d`.
fn peExports(d: []const u8, gpa: std.mem.Allocator, out: *std.StringArrayHashMapUnmanaged(void)) !void {
    const pe = try u32At(d, 0x3c);
    if (pe + 24 > d.len or !std.mem.eql(u8, d[pe .. pe + 4], "PE\x00\x00")) return error.NoPe;
    const nsec = try u16At(d, pe + 6);
    const opt_size = try u16At(d, pe + 20);
    const opt = pe + 24;
    const magic = try u16At(d, opt);
    const dirs = opt + @as(usize, if (magic == 0x20b) 112 else 96);
    const exp_rva = try u32At(d, dirs);
    if (exp_rva == 0) return;
    const secs = opt + opt_size;
    const e = try offset(d, secs, nsec, exp_rva);
    const count = try u32At(d, e + 24);
    const names = try offset(d, secs, nsec, try u32At(d, e + 32));
    for (0..count) |k| {
        const at = try offset(d, secs, nsec, try u32At(d, names + 4 * k));
        const end = std.mem.indexOfScalarPos(u8, d, at, 0) orelse return error.BadName;
        try out.put(gpa, d[at..end], {});
    }
}

/// The place in the file of the address `rva`, by the table of sections.
fn offset(d: []const u8, secs: usize, nsec: u16, rva: u32) !usize {
    for (0..nsec) |k| {
        const s = secs + 40 * k;
        const vsize = try u32At(d, s + 8);
        const va = try u32At(d, s + 12);
        const rsize = try u32At(d, s + 16);
        const raw = try u32At(d, s + 20);
        if (rva >= va and rva < va + @max(vsize, rsize)) return raw + (rva - va);
    }
    return error.BadAddress;
}

fn u32At(d: []const u8, at: usize) !u32 {
    if (at + 4 > d.len) return error.Short;
    return std.mem.readInt(u32, d[at..][0..4], .little);
}

fn u16At(d: []const u8, at: usize) !u16 {
    if (at + 2 > d.len) return error.Short;
    return std.mem.readInt(u16, d[at..][0..2], .little);
}
