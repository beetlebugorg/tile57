//! filemap — a read-only memory map of a file, cross-platform.
//!
//! Zig std has no portable mmap: `std.posix.mmap` is POSIX-only (its PROT/MAP flag
//! types are `void` on Windows, so it won't even compile there), and `std.os.windows`
//! doesn't bind the file-mapping calls. So this maps via `std.posix.mmap` on POSIX and
//! `CreateFileMapping`/`MapViewOfFile` (declared below) on Windows — the SAME lazily
//! paged, page-cache-shared view on both, so a whole chart library can be open without
//! being resident. Callers pass a file handle (`std.posix.fd_t` is `HANDLE` on Windows)
//! and a length; the mapping outlives the file handle on both platforms.
const std = @import("std");
const builtin = @import("builtin");
const windows = std.os.windows;
const page = std.heap.page_size_min;

const PAGE_READONLY: windows.DWORD = 0x02;
const FILE_MAP_READ: windows.DWORD = 0x0004;
extern "kernel32" fn CreateFileMappingW(
    hFile: windows.HANDLE,
    lpAttributes: ?*anyopaque,
    flProtect: windows.DWORD,
    dwMaximumSizeHigh: windows.DWORD,
    dwMaximumSizeLow: windows.DWORD,
    lpName: ?windows.LPCWSTR,
) callconv(.winapi) ?windows.HANDLE;
extern "kernel32" fn MapViewOfFile(
    hFileMappingObject: windows.HANDLE,
    dwDesiredAccess: windows.DWORD,
    dwFileOffsetHigh: windows.DWORD,
    dwFileOffsetLow: windows.DWORD,
    dwNumberOfBytesToMap: usize,
) callconv(.winapi) ?windows.LPVOID;
extern "kernel32" fn UnmapViewOfFile(lpBaseAddress: windows.LPCVOID) callconv(.winapi) windows.BOOL;

/// Map the first `len` bytes of `handle` read-only (`len` must be > 0). Release with
/// `unmap`. The file handle may be closed once this returns — the view keeps the
/// underlying data alive on both POSIX (mmap) and Windows (MapViewOfFile).
///
/// wasi has no mmap, so there the "map" is a plain read: the bytes are copied
/// into wasm linear memory (page_allocator) and `unmap` frees them. Same
/// contract, no lazy paging — a browser host's file system is memory anyway.
pub fn mapReadonly(handle: std.posix.fd_t, len: usize) error{IoFailed}![]align(page) const u8 {
    if (builtin.os.tag == .windows) {
        const h = CreateFileMappingW(handle, null, PAGE_READONLY, 0, 0, null) orelse return error.IoFailed;
        defer windows.CloseHandle(h); // the mapped view keeps the section alive after this
        const p = MapViewOfFile(h, FILE_MAP_READ, 0, 0, 0) orelse return error.IoFailed;
        // MapViewOfFile is aligned to the 64 KB allocation granularity, so >= page align.
        const base: [*]align(page) const u8 = @ptrCast(@alignCast(p));
        return base[0..len];
    }
    if (builtin.os.tag == .wasi) {
        const buf = std.heap.page_allocator.alignedAlloc(u8, .fromByteUnits(page), len) catch
            return error.IoFailed;
        errdefer std.heap.page_allocator.free(buf);
        var off: usize = 0;
        while (off < len) {
            var iov = [1]std.os.wasi.iovec_t{.{ .base = buf.ptr + off, .len = len - off }};
            var nread: usize = 0;
            if (std.os.wasi.fd_pread(handle, &iov, 1, off, &nread) != .SUCCESS)
                return error.IoFailed;
            if (nread == 0) return error.IoFailed; // shorter than `len`
            off += nread;
        }
        return buf;
    }
    return std.posix.mmap(null, len, .{ .READ = true }, .{ .TYPE = .PRIVATE }, handle, 0) catch
        return error.IoFailed;
}

/// The way that a prepared chart is read: a few small pieces, each named with `willRead`.
/// Without this word the system reads on after each piece. Linux takes the length of that
/// from the disk, and with a disk that asks for 64 MB one look at the start of a file
/// reads all of it.
pub fn inPieces(m: []align(page) const u8) void {
    advise(m, .random);
}

/// `part` of a mapping is read next, as a whole. With `inPieces` alone each page of it
/// is a read of its own.
pub fn willRead(part: []const u8) void {
    // The system refuses a place that is not at the start of a page, and a Pi 5 has
    // pages of 16 KB.
    const real = std.heap.pageSize();
    const first = std.mem.alignBackward(usize, @intFromPtr(part.ptr), real);
    const end = @intFromPtr(part.ptr) + part.len;
    if (end - first <= real) return;
    // The system cuts a longer wish off.
    var at = first;
    while (at < end) : (at += step) {
        const p: [*]align(page) const u8 = @ptrFromInt(at);
        advise(p[0..@min(step, end - at)], .soon);
    }
}

const step = 128 * 1024;

/// Only a hint: with none the bytes are the same.
fn advise(m: []align(page) const u8, how: enum { random, soon }) void {
    switch (builtin.os.tag) {
        .windows, .wasi, .freestanding => {},
        else => _ = std.posix.system.madvise(@constCast(m.ptr), m.len, switch (how) {
            .random => std.posix.MADV.RANDOM,
            .soon => std.posix.MADV.WILLNEED,
        }),
    }
}

/// Release a mapping returned by `mapReadonly`.
pub fn unmap(m: []align(page) const u8) void {
    if (builtin.os.tag == .windows) {
        _ = UnmapViewOfFile(@ptrCast(m.ptr));
    } else if (builtin.os.tag == .wasi) {
        std.heap.page_allocator.free(@constCast(m));
    } else {
        std.posix.munmap(m);
    }
}

test "a mapping in pieces has the bytes of the file" {
    if (builtin.os.tag == .wasi) return error.SkipZigTest;
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const data = try t.allocator.alloc(u8, 3 * step + 77);
    defer t.allocator.free(data);
    for (data, 0..) |*b, i| b.* = @truncate(i * 31 >> 3);
    try tmp.dir.writeFile(t.io, .{ .sub_path = "x", .data = data });
    var f = try tmp.dir.openFile(t.io, "x", .{});
    const map = try mapReadonly(f.handle, data.len);
    f.close(t.io);
    defer unmap(map);
    inPieces(map);
    for ([_][2]usize{ .{ 0, 1 }, .{ 0, 0 }, .{ page - 1, 2 }, .{ 5, 2 * step }, .{ data.len - 1, 1 }, .{ 0, data.len } }) |p| {
        willRead(map[p[0]..][0..p[1]]);
        try t.expectEqualSlices(u8, data[p[0]..][0..p[1]], map[p[0]..][0..p[1]]);
    }
}
