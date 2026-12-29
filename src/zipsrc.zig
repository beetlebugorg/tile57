//! Charts read STRAIGHT OUT of a .zip, one entry at a time.
//!
//! A chart archive is big: NOAA's All_ENCs.zip is 788 MB of deflate holding
//! 2.0 GiB across 27,680 entries — 7,224 cells, their 4,414 updates, and
//! 15,539 .TXT the pick report resolves by name. Unzipping it first costs the
//! mariner 2.0 GiB of disk that is dead the moment the bake ends, on top of
//! the baked charts they actually keep. So nothing here unzips: the central
//! directory is walked once (2 ms for those 27,680 entries), and each file is
//! inflated on its own, when it is needed, into a buffer its own size.
//!
//! Two properties make that work, and both are load-bearing:
//!
//!   * Entries are randomly addressable — seek to the local header, inflate.
//!     A read does not disturb any other read, so `readAlloc` opens its own
//!     handle and the parallel bake keeps every core busy pulling different
//!     cells out of one archive. There is no shared cursor to lock.
//!   * Inflating is bounded — a 32 KiB window plus the read buffer, whatever
//!     the entry's size. `extractTo` therefore streams a 4 GiB .mbtiles to
//!     disk in constant memory, and needs no space for a second copy.
//!
//! Nothing here decides WHAT a chart is. The archive reports its names and
//! reads whichever ones it is asked for; the host classifies. What it does
//! know is the exchange set's SHAPE, because that is structure rather than
//! policy: a cell's .001.. updates belong to that cell (`updatesFor`), and
//! the files sitting in a cell's own directory are the ones it references
//! (`siblingsOf`) — the .TXT a TXTDSC names, the picture a PICREP names.

const std = @import("std");
const zip = std.zip;
const flate = std.compress.flate;
const Allocator = std.mem.Allocator;

pub const Error = error{
    BadLocalHeader,
    UnsupportedCompressionMethod,
    EntryTooLarge,
    /// The entry's bytes do not match the CRC32 the archive holds for it.
    ChecksumMismatch,
    /// The central directory does not fit in the file, or holds more records
    /// than its size allows.
    BadCentralDirectory,
    /// An entry's local header disagrees with its central record: the name,
    /// the compression method, the CRC32, or a size.
    HeaderMismatch,
    /// Two entries claim the same bytes of the file, or an entry's data runs
    /// into the central directory.
    OverlappingEntries,
    /// Two entries have the same name. A reader could take either one, so the
    /// archive is refused, not read by a first-wins or last-wins rule.
    DuplicateName,
    /// The entries expand to more than `max_total_bytes` together.
    ArchiveTooLarge,
};

/// The most bytes all the entries of one archive may expand to together. The
/// largest chart archive known (NOAA's All_ENCs.zip) expands to 2 GiB, and a
/// raster archive holds a few .mbtiles of up to some GiB each.
pub const max_total_bytes: u64 = 64 << 30;

pub const Entry = struct {
    /// The name as stored, e.g. "ENC_ROOT/US5MD12M/US5MD12M.000". Arena-owned.
    name: []const u8,
    uncompressed_size: u64,
    compressed_size: u64,
    raw: zip.Iterator.Entry,
    /// Where the entry's compressed bytes start: past its local header, whose
    /// name and extra fields may be sized differently from the central record.
    data_offset: u64,
};

/// True when an archive entry name is usable as a relative path under a
/// caller-chosen directory. Entry names come from the archive, and a chart
/// archive arrives by download, share, or SD card. A consumer that builds an
/// output path from an entry name writes where the archive says.
/// `chart.bakeZip` builds one. Rejecting the name here gives every consumer
/// the same guarantee.
///
/// Rejects absolute names, Windows drive letters, any `..` component, and
/// names with NUL or other control characters. Both separators count, because
/// some producers store backslashes and `s57.decodeCATD` folds them.
pub fn isSafeEntryName(name: []const u8) bool {
    if (name.len == 0) return false;
    for (name) |c| if (c < 0x20 or c == 0x7f) return false;
    if (name[0] == '/' or name[0] == '\\') return false;
    if (name.len >= 2 and name[1] == ':') return false; // "C:..."
    var it = std.mem.splitAny(u8, name, "/\\");
    while (it.next()) |seg| if (std.mem.eql(u8, seg, "..")) return false;
    return true;
}

/// A file that gets its name when all of it is on the disk. A prepared chart
/// counts as ready because its file is there, so half of one would stay for
/// good: the program that wrote it may have been stopped, or the power went.
///
/// The bytes go to `PATH.part` beside it. That name stays the same, so the next
/// run writes over what a stopped one left. Two writers of one path at the same
/// time are not supported.
pub const WholeFile = struct {
    file: std.Io.File,
    path: []const u8,
    part: []const u8,
    done: bool = false,

    /// `name` holds the name of the part until `deinit`. `path` is borrowed.
    pub fn create(io: std.Io, path: []const u8, name: *[std.fs.max_path_bytes]u8) !WholeFile {
        const part = std.fmt.bufPrint(name, "{s}.part", .{path}) catch return error.NameTooLong;
        return .{ .file = try std.Io.Dir.cwd().createFile(io, part, .{ .truncate = true }), .path = path, .part = part };
    }

    /// Give the file its name. The rename could reach the disk before the bytes,
    /// so they go first.
    pub fn finish(self: *WholeFile, io: std.Io) !void {
        try self.file.sync(io);
        self.file.close(io);
        self.done = true;
        const cwd = std.Io.Dir.cwd();
        cwd.rename(self.part, cwd, self.path, io) catch |e| {
            cwd.deleteFile(io, self.part) catch {};
            return e;
        };
    }

    /// Delete the part of a file that did not get to `finish`.
    pub fn deinit(self: *WholeFile, io: std.Io) void {
        if (self.done) return;
        self.file.close(io);
        std.Io.Dir.cwd().deleteFile(io, self.part) catch {};
    }
};

/// Write `bytes` to `path` as a WholeFile.
pub fn writeWhole(io: std.Io, path: []const u8, bytes: []const u8) !void {
    var name: [std.fs.max_path_bytes]u8 = undefined;
    var out = try WholeFile.create(io, path, &name);
    defer out.deinit(io);
    try out.file.writeStreamingAll(io, bytes);
    try out.finish(io);
}

/// A zip opened for reading charts. Read-only once opened, so any number of
/// threads may `readAlloc`/`extractTo` from one `Archive` at the same time.
/// The hash of the file from byte `at` to its end, and of `at`.
fn hashFrom(fr: *std.Io.File.Reader, at: u64) !u64 {
    try fr.seekTo(at);
    var h = std.hash.Wyhash.init(at);
    while (true) {
        const part = fr.interface.peekGreedy(1) catch |e| switch (e) {
            error.EndOfStream => return h.final(),
            error.ReadFailed => return fr.err orelse e,
        };
        h.update(part);
        fr.interface.toss(part.len);
    }
}

pub const Archive = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    /// Our own copy of the archive's path: each read opens the file again
    /// rather than sharing a cursor.
    path: []const u8,
    entries: []Entry,
    by_name: std.StringHashMapUnmanaged(usize),
    /// Directory prefix (no trailing '/') -> the entries directly in it. Built
    /// once, because the alternative is rescanning 27,680 names per cell.
    by_dir: std.StringHashMapUnmanaged([]usize),
    /// Entries `open` dropped because their name was unusable: unsafe as a
    /// relative path (`isSafeEntryName`), or longer than the name buffer.
    rejected: usize,
    /// The hash of the central directory and of all after it: see `changed`.
    directory: u64,

    /// Walk the central directory. Directory entries (trailing '/') are left
    /// out, because they are never charts. Entries whose name is unusable as a
    /// relative path are left out too and counted in `rejected`. See
    /// `isSafeEntryName`. Encrypted and multi-disk archives are rejected here,
    /// by `zip.Iterator`, rather than at the first read.
    pub fn open(gpa: Allocator, io: std.Io, path: []const u8) !Archive {
        return openLimit(gpa, io, path, max_total_bytes);
    }

    /// `open` with a caller-chosen total budget, for the tests.
    fn openLimit(gpa: Allocator, io: std.Io, path: []const u8, budget: u64) !Archive {
        var arena = std.heap.ArenaAllocator.init(gpa);
        errdefer arena.deinit();
        const a = arena.allocator();

        const f = try std.Io.Dir.cwd().openFile(io, path, .{});
        defer f.close(io);
        var rbuf: [64 * 1024]u8 = undefined;
        var fr = f.reader(io, &rbuf);

        // zip.Iterator finds the end record only where its comment length
        // reaches the end of the file exactly, so the comment length is
        // checked there.
        var it = try zip.Iterator.init(&fr);
        const file_size = try fr.getSize();
        const cd_end = std.math.add(u64, it.cd_zip_offset, it.cd_size) catch return Error.BadCentralDirectory;
        if (cd_end > file_size) return Error.BadCentralDirectory;
        if (it.cd_record_count > it.cd_size / @sizeOf(zip.CentralDirectoryFileHeader)) return Error.BadCentralDirectory;
        const directory = try hashFrom(&fr, it.cd_zip_offset);

        var entries: std.ArrayList(Entry) = .empty;
        errdefer entries.deinit(gpa);
        try entries.ensureTotalCapacity(gpa, @intCast(@min(it.cd_record_count, 1 << 20)));
        // The byte range [local header, end of data) of every entry kept, for
        // the overlap check after the walk.
        var spans: std.ArrayList([2]u64) = .empty;
        defer spans.deinit(gpa);
        var total: u64 = 0;

        var name_buf: [4096]u8 = undefined;
        var rejected: usize = 0;
        while (try it.next()) |e| {
            if (e.filename_len == 0 or e.filename_len > name_buf.len) {
                rejected += 1;
                continue;
            }
            const name = name_buf[0..e.filename_len];
            try fr.seekTo(e.header_zip_offset + @sizeOf(zip.CentralDirectoryFileHeader));
            try fr.interface.readSliceAll(name);
            if (name[name.len - 1] == '/') continue; // a directory, not a chart
            if (!isSafeEntryName(name)) {
                rejected += 1;
                continue;
            }
            const data_offset = try checkLocal(e, name, &fr);
            const data_end = std.math.add(u64, data_offset, e.compressed_size) catch return Error.OverlappingEntries;
            if (data_end > it.cd_zip_offset) return Error.OverlappingEntries;
            try spans.append(gpa, .{ e.file_offset, data_end });
            total = std.math.add(u64, total, e.uncompressed_size) catch return Error.ArchiveTooLarge;
            if (total > budget) return Error.ArchiveTooLarge;
            try entries.append(gpa, .{
                .name = try a.dupe(u8, name),
                .uncompressed_size = e.uncompressed_size,
                .compressed_size = e.compressed_size,
                .raw = e,
                .data_offset = data_offset,
            });
        }

        // No two entries may share bytes. A zip that points two names at one
        // body, or one body into another, expands far past its own size.
        std.mem.sort([2]u64, spans.items, {}, struct {
            fn lt(_: void, x: [2]u64, y: [2]u64) bool {
                return x[0] < y[0];
            }
        }.lt);
        var k: usize = 1;
        while (k < spans.items.len) : (k += 1) {
            if (spans.items[k][0] < spans.items[k - 1][1]) return Error.OverlappingEntries;
        }

        const owned = try entries.toOwnedSlice(gpa);
        errdefer gpa.free(owned);
        var by_name: std.StringHashMapUnmanaged(usize) = .empty;
        errdefer by_name.deinit(gpa);
        try by_name.ensureTotalCapacity(gpa, @intCast(owned.len));
        for (owned, 0..) |e, i| {
            const slot = by_name.getOrPutAssumeCapacity(e.name);
            if (slot.found_existing) return Error.DuplicateName;
            slot.value_ptr.* = i;
        }

        // Group by directory in one pass, into the arena, so `siblingsOf` is a
        // lookup rather than a scan.
        var grow: std.StringHashMapUnmanaged(std.ArrayListUnmanaged(usize)) = .empty;
        defer {
            var it2 = grow.valueIterator();
            while (it2.next()) |v| v.deinit(gpa);
            grow.deinit(gpa);
        }
        for (owned, 0..) |e, i| {
            const d = dirNameOf(e.name);
            const slot = try grow.getOrPut(gpa, d);
            if (!slot.found_existing) slot.value_ptr.* = .empty;
            try slot.value_ptr.append(gpa, i);
        }
        var by_dir: std.StringHashMapUnmanaged([]usize) = .empty;
        errdefer by_dir.deinit(gpa);
        try by_dir.ensureTotalCapacity(gpa, grow.count());
        var git = grow.iterator();
        while (git.next()) |kv| {
            by_dir.putAssumeCapacity(kv.key_ptr.*, try a.dupe(usize, kv.value_ptr.items));
        }

        // Every arena allocation must happen BEFORE the literal below copies
        // the arena: the copy freezes the buffer list, so anything allocated
        // while building the literal lands in a node the copy cannot free.
        const path_copy = try a.dupe(u8, path);
        return .{
            .gpa = gpa,
            .arena = arena,
            .path = path_copy,
            .entries = owned,
            .by_name = by_name,
            .by_dir = by_dir,
            .rejected = rejected,
            .directory = directory,
        };
    }

    /// True when the file at the path has another list of entries now than `open` saw.
    /// The list has the size and the CRC of each entry, so another entry, a new one, or
    /// one that is gone changes it. An error when the file is gone or is no ZIP.
    pub fn changed(self: *const Archive, io: std.Io) !bool {
        const f = try std.Io.Dir.cwd().openFile(io, self.path, .{});
        defer f.close(io);
        var rbuf: [64 * 1024]u8 = undefined;
        var fr = f.reader(io, &rbuf);
        const it = try zip.Iterator.init(&fr);
        return try hashFrom(&fr, it.cd_zip_offset) != self.directory;
    }

    pub fn deinit(self: *Archive) void {
        self.by_name.deinit(self.gpa);
        self.by_dir.deinit(self.gpa);
        self.gpa.free(self.entries);
        self.arena.deinit();
    }

    pub fn find(self: *const Archive, name: []const u8) ?usize {
        return self.by_name.get(name);
    }

    /// Inflate entry `i` into a fresh buffer (caller frees). `max` bounds what
    /// the archive is allowed to claim an entry expands to — an ENC cell is a
    /// few MiB, so a header promising gigabytes is a reason to stop, not to
    /// allocate. Opens its own file handle: safe to call from many threads.
    pub fn readAlloc(self: *const Archive, gpa: Allocator, io: std.Io, i: usize, max: u64) ![]u8 {
        const e = self.entries[i];
        if (e.uncompressed_size > max) return Error.EntryTooLarge;
        const buf = try gpa.alloc(u8, @intCast(e.uncompressed_size));
        errdefer gpa.free(buf);

        var w: std.Io.Writer = .fixed(buf);
        try self.streamEntry(io, i, &w);
        if (w.end != buf.len) return error.EndOfStream;
        // Every zip entry has a CRC32 of its uncompressed bytes. Raw deflate
        // has no checksum of its own, so a flipped bit inside a literal run
        // inflates to bytes that parse. On a chart that moves a boundary vertex
        // and draws a chart nobody published.
        const want = e.raw.crc32;
        if (want != 0 and std.hash.Crc32.hash(buf) != want) return Error.ChecksumMismatch;
        return buf;
    }

    /// Inflate entry `i` straight to `out_path`, in constant memory however
    /// large it is — the one way a 4 GiB .mbtiles lands on disk without a
    /// second copy of it existing anywhere. `out_path` is the CALLER's name
    /// for the file, never the archive's, so a hostile entry name cannot
    /// choose where this writes. `max` bounds the size the entry may claim.
    /// The CRC32 is checked while the bytes stream. The file gets its name after
    /// that, so a mismatch, any other failure, or a program that ends leaves the
    /// file that was there before.
    pub fn extractTo(self: *const Archive, io: std.Io, i: usize, out_path: []const u8, max: u64) !void {
        const e = self.entries[i];
        if (e.uncompressed_size > max) return Error.EntryTooLarge;
        var name: [std.fs.max_path_bytes]u8 = undefined;
        var out = try WholeFile.create(io, out_path, &name);
        defer out.deinit(io);
        var wbuf: [256 * 1024]u8 = undefined;
        var fw = out.file.writer(io, &wbuf);
        var hbuf: [64 * 1024]u8 = undefined;
        var hw: std.Io.Writer.Hashed(std.hash.Crc32) = .initHasher(&fw.interface, std.hash.Crc32.init(), &hbuf);
        try self.streamEntry(io, i, &hw.writer);
        try hw.writer.flush();
        try fw.interface.flush();
        const want = e.raw.crc32;
        if (want != 0 and hw.hasher.final() != want) return Error.ChecksumMismatch;
        try out.finish(io);
    }

    /// The numbered update files belonging to the `.000` cell at `i`, ascending:
    /// the same set the on-disk reader gathers from the folders of a cell, read
    /// from the archive's names instead. A gap does not end the walk. A
    /// re-issued base includes its earlier updates and is delivered with only
    /// the ones that follow, so a chain may start above `.001`, and the update
    /// gate selects which of these apply. Empty when `i` is not a base cell.
    /// `files` has the files of the chart (`filesOf`). Caller frees.
    pub fn updatesFor(self: *const Archive, gpa: Allocator, i: usize, files: []const usize) ![]usize {
        const name = std.fs.path.basenamePosix(self.entries[i].name);
        if (!std.mem.endsWith(u8, name, ".000")) return &.{};
        var at: [1000]?usize = @splat(null);
        for (files) |k| {
            const other = std.fs.path.basenamePosix(self.entries[k].name);
            if (other.len != name.len or !std.mem.startsWith(u8, other, name[0 .. name.len - 3])) continue;
            const digits = other[name.len - 3 ..];
            if (!isNumbered(digits)) continue;
            const n = std.fmt.parseInt(usize, digits, 10) catch continue;
            if (at[n] == null) at[n] = k;
        }
        var out: std.ArrayList(usize) = .empty;
        errdefer out.deinit(gpa);
        for (at[1..]) |k| if (k) |update| try out.append(gpa, update);
        return out.toOwnedSlice(gpa);
    }

    /// The entries in the folder of `i`, and then those of the numbered folders
    /// beside it when the name of the folder is a number too, by number. Some chart
    /// offices give each update a folder of its own (s101 source.folders). Caller frees.
    pub fn filesOf(self: *const Archive, gpa: Allocator, i: usize) ![]usize {
        const own = dirNameOf(self.entries[i].name);
        var out: std.ArrayList(usize) = .empty;
        errdefer out.deinit(gpa);
        try out.appendSlice(gpa, self.siblingsOf(i));
        if (!isNumbered(std.fs.path.basenamePosix(own))) return out.toOwnedSlice(gpa);
        const up = dirNameOf(own);
        var found: std.ArrayList([]const u8) = .empty;
        defer found.deinit(gpa);
        var it = self.by_dir.keyIterator();
        while (it.next()) |dir| {
            if (std.mem.eql(u8, dir.*, own) or !std.mem.eql(u8, dirNameOf(dir.*), up)) continue;
            if (isNumbered(std.fs.path.basenamePosix(dir.*))) try found.append(gpa, dir.*);
        }
        std.mem.sort([]const u8, found.items, {}, struct {
            fn number(dir: []const u8) u32 {
                return std.fmt.parseInt(u32, std.fs.path.basenamePosix(dir), 10) catch 0;
            }
            fn lt(_: void, x: []const u8, y: []const u8) bool {
                return number(x) < number(y);
            }
        }.lt);
        for (found.items) |dir| try out.appendSlice(gpa, self.by_dir.get(dir).?);
        return out.toOwnedSlice(gpa);
    }

    /// Every entry in the same directory as `i`, `i` included. The exchange
    /// set puts a cell's referenced text and pictures in the cell's own
    /// directory, so this is the candidate list an aux-file pass filters —
    /// the archive does not decide which of them are content, which is why it
    /// does not drop the cell either. Borrowed; valid until deinit.
    pub fn siblingsOf(self: *const Archive, i: usize) []const usize {
        return self.by_dir.get(dirNameOf(self.entries[i].name)) orelse &.{};
    }

    /// Every entry as JSON: [{"name":..,"size":..,"packed":..}, ..]. The host
    /// classifies from this; the archive takes no view on which are charts.
    /// NUL-terminated so it can cross the C ABI as a plain string.
    pub fn toJson(self: *const Archive, gpa: Allocator) ![:0]u8 {
        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(gpa);
        try buf.append(gpa, '[');
        for (self.entries, 0..) |e, i| {
            if (i != 0) try buf.append(gpa, ',');
            try buf.appendSlice(gpa, "{\"name\":");
            try appendJsonString(gpa, &buf, e.name);
            try buf.print(gpa, ",\"size\":{d},\"packed\":{d}}}", .{ e.uncompressed_size, e.compressed_size });
        }
        try buf.append(gpa, ']');
        return buf.toOwnedSliceSentinel(gpa, 0);
    }

    /// Check the LOCAL header of an entry against its central record, and
    /// return where the compressed bytes start. The local name and extra
    /// fields may be sized differently from the central copy, so the offset
    /// comes from the local header. With a data descriptor (flag bit 3) the
    /// local CRC32 and sizes may be zero; a zip64 local size is 0xFFFFFFFF.
    fn checkLocal(e: zip.Iterator.Entry, name: []const u8, fr: *std.Io.File.Reader) !u64 {
        fr.seekTo(e.file_offset) catch return Error.BadLocalHeader;
        const lh = fr.interface.takeStruct(zip.LocalFileHeader, .little) catch return Error.BadLocalHeader;
        if (!std.mem.eql(u8, &lh.signature, &zip.local_file_header_sig)) return Error.BadLocalHeader;
        if (lh.compression_method != e.compression_method) return Error.HeaderMismatch;
        if (lh.filename_len != name.len) return Error.HeaderMismatch;
        var lname_buf: [4096]u8 = undefined;
        const lname = lname_buf[0..lh.filename_len];
        fr.interface.readSliceAll(lname) catch return Error.BadLocalHeader;
        if (!std.mem.eql(u8, lname, name)) return Error.HeaderMismatch;
        const descriptor = (@as(u16, @bitCast(lh.flags)) & 0x0008) != 0;
        const fits = struct {
            fn f(local: u32, central: u64, zero_ok: bool) bool {
                if (local == std.math.maxInt(u32)) return true;
                if (zero_ok and local == 0) return true;
                return local == central;
            }
        }.f;
        if (!fits(lh.crc32, e.crc32, descriptor)) return Error.HeaderMismatch;
        if (!fits(lh.compressed_size, e.compressed_size, descriptor)) return Error.HeaderMismatch;
        if (!fits(lh.uncompressed_size, e.uncompressed_size, descriptor)) return Error.HeaderMismatch;
        const head: u64 = @sizeOf(zip.LocalFileHeader) + @as(u64, lh.filename_len) + lh.extra_len;
        return std.math.add(u64, e.file_offset, head) catch Error.BadLocalHeader;
    }

    /// Inflate one entry into `w`. Bounded: a 32 KiB window and the read
    /// buffer, whatever the entry weighs.
    fn streamEntry(self: *const Archive, io: std.Io, i: usize, w: *std.Io.Writer) !void {
        const e = self.entries[i].raw;
        const f = try std.Io.Dir.cwd().openFile(io, self.path, .{});
        defer f.close(io);
        var rbuf: [64 * 1024]u8 = undefined;
        var fr = f.reader(io, &rbuf);
        try fr.seekTo(self.entries[i].data_offset);
        switch (e.compression_method) {
            .store => try fr.interface.streamExact64(w, e.uncompressed_size),
            .deflate => {
                var window: [flate.max_window_len]u8 = undefined;
                var d: flate.Decompress = .init(&fr.interface, .raw, &window);
                try d.reader.streamExact64(w, e.uncompressed_size);
            },
            else => return Error.UnsupportedCompressionMethod,
        }
    }
};

/// The directory part of a zip entry name ("" at the top level). Zip names are
/// always '/'-separated, whatever the platform, so this is not path logic.
fn dirNameOf(name: []const u8) []const u8 {
    const slash = std.mem.lastIndexOfScalar(u8, name, '/') orelse return "";
    return name[0..slash];
}

/// True for the number of an edition or an update: one to three digits.
fn isNumbered(name: []const u8) bool {
    if (name.len == 0 or name.len > 3) return false;
    for (name) |c| if (!std.ascii.isDigit(c)) return false;
    return true;
}

fn appendJsonString(gpa: Allocator, buf: *std.ArrayList(u8), s: []const u8) !void {
    try buf.append(gpa, '"');
    for (s) |ch| switch (ch) {
        '"' => try buf.appendSlice(gpa, "\\\""),
        '\\' => try buf.appendSlice(gpa, "\\\\"),
        '\n' => try buf.appendSlice(gpa, "\\n"),
        '\r' => try buf.appendSlice(gpa, "\\r"),
        '\t' => try buf.appendSlice(gpa, "\\t"),
        else => if (ch < 0x20) {
            try buf.print(gpa, "\\u{x:0>4}", .{ch});
        } else try buf.append(gpa, ch),
    };
    try buf.append(gpa, '"');
}

// ---------------------------------------------------------------------------
// Tests. The fixtures are real zips, written here rather than committed: the
// reader's whole job is tolerating what a writer actually produces (a local
// header sized differently from the central one, a stored entry beside a
// deflated one), and a committed blob would freeze one writer's habits.
// ---------------------------------------------------------------------------

const testing = std.testing;

/// One entry of a test archive.
pub const TestFile = struct { name: []const u8, data: []const u8, deflate: bool };

/// Write a minimal but valid zip: local header + data per file, then the
/// central directory, then the end record.
/// Write a small .zip for a test. The tests of the public API use it too.
pub fn writeTestZip(gpa: Allocator, io: std.Io, path: []const u8, files: []const TestFile) !void {
    const bytes = try buildTestZip(gpa, files);
    defer gpa.free(bytes);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });
}

/// The bytes of a minimal valid zip. Caller frees.
fn buildTestZip(gpa: Allocator, files: []const TestFile) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);

    var offsets = try gpa.alloc(u32, files.len);
    defer gpa.free(offsets);
    var packed_lens = try gpa.alloc(u32, files.len);
    defer gpa.free(packed_lens);
    var crcs = try gpa.alloc(u32, files.len);
    defer gpa.free(crcs);

    for (files, 0..) |f, i| {
        offsets[i] = @intCast(out.items.len);
        crcs[i] = std.hash.Crc32.hash(f.data);

        var body: std.Io.Writer.Allocating = try .initCapacity(gpa, 4096);
        defer body.deinit();
        if (f.deflate) {
            var window: [flate.max_window_len]u8 = undefined;
            var c = try flate.Compress.init(&body.writer, &window, .raw, .default);
            try c.writer.writeAll(f.data);
            try c.finish();
        } else {
            try body.writer.writeAll(f.data);
        }
        const body_bytes = body.written();
        packed_lens[i] = @intCast(body_bytes.len);

        const lh: zip.LocalFileHeader = .{
            .signature = zip.local_file_header_sig,
            .version_needed_to_extract = 20,
            .flags = .{ .encrypted = false, ._ = 0 },
            .compression_method = if (f.deflate) .deflate else .store,
            .last_modification_time = 0,
            .last_modification_date = 0,
            .crc32 = crcs[i],
            .compressed_size = packed_lens[i],
            .uncompressed_size = @intCast(f.data.len),
            .filename_len = @intCast(f.name.len),
            .extra_len = 0,
        };
        try out.appendSlice(gpa, std.mem.asBytes(&lh));
        try out.appendSlice(gpa, f.name);
        try out.appendSlice(gpa, body_bytes);
    }

    const cd_start: u32 = @intCast(out.items.len);
    for (files, 0..) |f, i| {
        const ch: zip.CentralDirectoryFileHeader = .{
            .signature = zip.central_file_header_sig,
            .version_made_by = 20,
            .version_needed_to_extract = 20,
            .flags = .{ .encrypted = false, ._ = 0 },
            .compression_method = if (f.deflate) .deflate else .store,
            .last_modification_time = 0,
            .last_modification_date = 0,
            .crc32 = crcs[i],
            .compressed_size = packed_lens[i],
            .uncompressed_size = @intCast(f.data.len),
            .filename_len = @intCast(f.name.len),
            .extra_len = 0,
            .comment_len = 0,
            .disk_number = 0,
            .internal_file_attributes = 0,
            .external_file_attributes = 0,
            .local_file_header_offset = offsets[i],
        };
        try out.appendSlice(gpa, std.mem.asBytes(&ch));
        try out.appendSlice(gpa, f.name);
    }
    const cd_size: u32 = @intCast(out.items.len - cd_start);

    const end: zip.EndRecord = .{
        .signature = zip.end_record_sig,
        .disk_number = 0,
        .central_directory_disk_number = 0,
        .record_count_disk = @intCast(files.len),
        .record_count_total = @intCast(files.len),
        .central_directory_size = cd_size,
        .central_directory_offset = cd_start,
        .comment_len = 0,
    };
    try out.appendSlice(gpa, std.mem.asBytes(&end));
    return out.toOwnedSlice(gpa);
}

/// A progress callback: (ctx, done, total). Return false to stop.
pub const Progress = ?*const fn (?*anyopaque, u32, u32) callconv(.c) bool;

/// Every entry of the .zip at `path` as JSON (see `Archive.toJson`). The
/// caller owns the bytes.
pub fn list(gpa: Allocator, io: std.Io, path: []const u8) ![:0]u8 {
    var arc = try Archive.open(gpa, io, path);
    defer arc.deinit();
    return arc.toJson(gpa);
}

/// Inflate the entries `names[i]` of `arc` to the paths `out_paths[i]`, one
/// after the other, each up to `max_total_bytes`. A name that is not in the
/// archive, or an entry that fails its checks, is left out. `progress` gets
/// (ctx, i + 1, n) after each extracted entry, and can stop the run. Returns
/// the count of entries written.
pub fn extract(io: std.Io, arc: *const Archive, names: []const []const u8, out_paths: []const []const u8, progress: Progress, progress_ctx: ?*anyopaque) u32 {
    const n = @min(names.len, out_paths.len);
    // Serial on purpose: one file stream to disk per entry. The entries that
    // come this way are the big ones (a 4 GiB .mbtiles), where the disk is
    // the limit and parallel writers only fight over it.
    var done: u32 = 0;
    for (0..n) |i| {
        const idx = arc.find(names[i]) orelse continue;
        arc.extractTo(io, idx, out_paths[i], max_total_bytes) catch continue;
        done += 1;
        if (progress) |cb| {
            if (!cb(progress_ctx, @intCast(i + 1), @intCast(n))) break;
        }
    }
    return done;
}

/// tmpDir lives under the build root's .zig-cache; the reader takes paths
/// through cwd(), so the tests need its path rather than its handle.
fn tmpPath(gpa: Allocator, tmp: *std.testing.TmpDir) ![]u8 {
    return std.fs.path.join(gpa, &.{ ".zig-cache", "tmp", &tmp.sub_path });
}

fn testIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

test "reads a stored and a deflated entry byte for byte" {
    const gpa = testing.allocator;
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(gpa, &tmp);
    defer gpa.free(dir);
    const zpath = try std.fs.path.join(gpa, &.{ dir, "t.zip" });
    defer gpa.free(zpath);

    // Long and repetitive, so deflate actually has something to do.
    const big = comptime repeat("US5MD12M soundings ", 400);
    try writeTestZip(gpa, io, zpath, &.{
        .{ .name = "ENC_ROOT/", .data = "", .deflate = false },
        .{ .name = "ENC_ROOT/A/A.000", .data = "stored cell bytes", .deflate = false },
        .{ .name = "ENC_ROOT/B/B.000", .data = big, .deflate = true },
    });

    var arc = try Archive.open(gpa, io, zpath);
    defer arc.deinit();

    // The directory entry is not a chart and is not listed.
    try testing.expectEqual(@as(usize, 2), arc.entries.len);
    try testing.expectEqualStrings("ENC_ROOT/A/A.000", arc.entries[0].name);

    const a = try arc.readAlloc(gpa, io, 0, 1 << 20);
    defer gpa.free(a);
    try testing.expectEqualStrings("stored cell bytes", a);

    const b = try arc.readAlloc(gpa, io, arc.find("ENC_ROOT/B/B.000").?, 1 << 20);
    defer gpa.free(b);
    try testing.expectEqualStrings(big, b);
    // Deflate really was exercised, not silently stored.
    try testing.expect(arc.entries[1].compressed_size < arc.entries[1].uncompressed_size);
}

test "an entry that claims more than the cap is refused before allocating" {
    const gpa = testing.allocator;
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(gpa, &tmp);
    defer gpa.free(dir);
    const zpath = try std.fs.path.join(gpa, &.{ dir, "t.zip" });
    defer gpa.free(zpath);

    try writeTestZip(gpa, io, zpath, &.{
        .{ .name = "big.000", .data = "0123456789", .deflate = false },
    });
    var arc = try Archive.open(gpa, io, zpath);
    defer arc.deinit();
    try testing.expectError(Error.EntryTooLarge, arc.readAlloc(gpa, io, 0, 4));
}

test "the update chain follows the cell across a gap" {
    const gpa = testing.allocator;
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(gpa, &tmp);
    defer gpa.free(dir);
    const zpath = try std.fs.path.join(gpa, &.{ dir, "t.zip" });
    defer gpa.free(zpath);

    // .003 is missing. The archive still passes .004 to the parse, which has
    // the edition and the number the base stands at and can separate a
    // re-issue's skipped range from a real gap. A cell in another directory
    // with the same stem must not be mistaken for an update of this one.
    try writeTestZip(gpa, io, zpath, &.{
        .{ .name = "ENC_ROOT/US5MD12M/US5MD12M.000", .data = "base", .deflate = false },
        .{ .name = "ENC_ROOT/US5MD12M/US5MD12M.001", .data = "u1", .deflate = false },
        .{ .name = "ENC_ROOT/US5MD12M/US5MD12M.002", .data = "u2", .deflate = false },
        .{ .name = "ENC_ROOT/US5MD12M/US5MD12M.004", .data = "u4", .deflate = false },
        .{ .name = "OTHER/US5MD12M/US5MD12M.003", .data = "elsewhere", .deflate = false },
        .{ .name = "ENC_ROOT/US5MD12M/US5MD12M.TXT", .data = "notes", .deflate = false },
    });

    var arc = try Archive.open(gpa, io, zpath);
    defer arc.deinit();

    const base = arc.find("ENC_ROOT/US5MD12M/US5MD12M.000").?;
    const ups = try arc.updatesFor(gpa, base, arc.siblingsOf(base));
    defer gpa.free(ups);
    try testing.expectEqual(@as(usize, 3), ups.len);
    try testing.expectEqualStrings("ENC_ROOT/US5MD12M/US5MD12M.001", arc.entries[ups[0]].name);
    try testing.expectEqualStrings("ENC_ROOT/US5MD12M/US5MD12M.002", arc.entries[ups[1]].name);
    try testing.expectEqualStrings("ENC_ROOT/US5MD12M/US5MD12M.004", arc.entries[ups[2]].name);

    // A .TXT is not a base cell, so it has no chain.
    const txt = arc.find("ENC_ROOT/US5MD12M/US5MD12M.TXT").?;
    const none = try arc.updatesFor(gpa, txt, arc.siblingsOf(txt));
    defer gpa.free(none);
    try testing.expectEqual(@as(usize, 0), none.len);
}

test "an update in a numbered folder of its own belongs to the chart" {
    const gpa = testing.allocator;
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(gpa, &tmp);
    defer gpa.free(dir);
    const zpath = try std.fs.path.join(gpa, &.{ dir, "set.zip" });
    defer gpa.free(zpath);
    try writeTestZip(gpa, io, zpath, &.{
        .{ .name = "ENC_ROOT/GB/GB5X/1/10/GB5X.010", .data = "u10", .deflate = false },
        .{ .name = "ENC_ROOT/GB/GB5X/1/0/GB5X.000", .data = "base", .deflate = false },
        .{ .name = "ENC_ROOT/GB/GB5X/1/2/GB5X.002", .data = "u2", .deflate = false },
        .{ .name = "ENC_ROOT/GB/GB5X/1/2/GB5X.TXT", .data = "note", .deflate = false },
        .{ .name = "ENC_ROOT/GB/GB5X/2/0/GB5X.003", .data = "another edition", .deflate = false },
    });
    var arc = try Archive.open(gpa, io, zpath);
    defer arc.deinit();
    const base = arc.find("ENC_ROOT/GB/GB5X/1/0/GB5X.000").?;
    const files = try arc.filesOf(gpa, base);
    defer gpa.free(files);
    try testing.expectEqual(@as(usize, 4), files.len);
    const ups = try arc.updatesFor(gpa, base, files);
    defer gpa.free(ups);
    try testing.expectEqual(@as(usize, 2), ups.len);
    try testing.expectEqualStrings("ENC_ROOT/GB/GB5X/1/2/GB5X.002", arc.entries[ups[0]].name);
    try testing.expectEqualStrings("ENC_ROOT/GB/GB5X/1/10/GB5X.010", arc.entries[ups[1]].name);
}

test "a cell's directory names the files it references" {
    const gpa = testing.allocator;
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(gpa, &tmp);
    defer gpa.free(dir);
    const zpath = try std.fs.path.join(gpa, &.{ dir, "t.zip" });
    defer gpa.free(zpath);

    try writeTestZip(gpa, io, zpath, &.{
        .{ .name = "ENC_ROOT/US5MD12M/US5MD12M.000", .data = "base", .deflate = false },
        .{ .name = "ENC_ROOT/US5MD12M/US348MDE.TXT", .data = "caution", .deflate = false },
        .{ .name = "ENC_ROOT/US5MD12M/PIC1.TIF", .data = "pic", .deflate = false },
        .{ .name = "ENC_ROOT/US4MD11M/US4MD11M.000", .data = "other", .deflate = false },
        .{ .name = "ENC_ROOT/US4MD11M/OTHER.TXT", .data = "not mine", .deflate = false },
        .{ .name = "CATALOG.031", .data = "catalogue", .deflate = false },
    });

    var arc = try Archive.open(gpa, io, zpath);
    defer arc.deinit();

    // The cell's own directory, and nothing from the cell next door.
    const base = arc.find("ENC_ROOT/US5MD12M/US5MD12M.000").?;
    const sibs = arc.siblingsOf(base);
    try testing.expectEqual(@as(usize, 3), sibs.len);
    for (sibs) |si| {
        try testing.expect(std.mem.startsWith(u8, arc.entries[si].name, "ENC_ROOT/US5MD12M/"));
    }

    // An entry at the top level has no directory to share.
    const cat = arc.find("CATALOG.031").?;
    try testing.expectEqual(@as(usize, 1), arc.siblingsOf(cat).len);
}

test "extractTo writes the entry under the caller's name" {
    const gpa = testing.allocator;
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(gpa, &tmp);
    defer gpa.free(dir);
    const zpath = try std.fs.path.join(gpa, &.{ dir, "t.zip" });
    defer gpa.free(zpath);

    const body = comptime repeat("tiles and more tiles ", 500);
    try writeTestZip(gpa, io, zpath, &.{
        .{ .name = "rasters/USA.mbtiles", .data = body, .deflate = true },
    });
    var arc = try Archive.open(gpa, io, zpath);
    defer arc.deinit();

    // The archive's own name is ignored: the destination is ours.
    const out = try std.fs.path.join(gpa, &.{ dir, "safe.mbtiles" });
    defer gpa.free(out);
    try arc.extractTo(io, 0, out, 1 << 20);

    const got = try std.Io.Dir.cwd().readFileAlloc(io, out, gpa, .unlimited);
    defer gpa.free(got);
    try testing.expectEqualStrings(body, got);
}

test "an entry whose name escapes its directory never reaches a consumer" {
    // bakeZip builds an output path from the entry name. Refusing the name at
    // open keeps it away from that path.
    try testing.expect(!isSafeEntryName("ENC_ROOT/../../../evil/US4MD11M.000"));
    try testing.expect(!isSafeEntryName("../evil/USA.mbtiles"));
    try testing.expect(!isSafeEntryName("/etc/passwd"));
    try testing.expect(!isSafeEntryName("C:\\Windows\\x.000"));
    try testing.expect(!isSafeEntryName("ENC_ROOT\\..\\..\\evil.000")); // folded separator
    try testing.expect(!isSafeEntryName(".."));
    try testing.expect(!isSafeEntryName(""));
    // A `..` component is the only thing rejected. Dots elsewhere are fine.
    try testing.expect(isSafeEntryName("ENC_ROOT/US5MD12M/US5MD12M.000"));
    try testing.expect(isSafeEntryName("ENC_ROOT/..a/x.000"));
    try testing.expect(isSafeEntryName("a...b/x.000"));

    const gpa = testing.allocator;
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(gpa, &tmp);
    defer gpa.free(dir);
    const zpath = try std.fs.path.join(gpa, &.{ dir, "t.zip" });
    defer gpa.free(zpath);

    try writeTestZip(gpa, io, zpath, &.{
        .{ .name = "ENC_ROOT/US5MD12M/US5MD12M.000", .data = "good", .deflate = false },
        .{ .name = "ENC_ROOT/../../../../evil/US4MD11M.000", .data = "bad", .deflate = false },
    });
    var arc = try Archive.open(gpa, io, zpath);
    defer arc.deinit();

    // The legitimate cell still resolves; the escaping one is gone and counted.
    try testing.expectEqual(@as(usize, 1), arc.entries.len);
    try testing.expectEqualStrings("ENC_ROOT/US5MD12M/US5MD12M.000", arc.entries[0].name);
    try testing.expectEqual(@as(usize, 1), arc.rejected);
    try testing.expect(arc.find("ENC_ROOT/../../../../evil/US4MD11M.000") == null);
}

test "the listing is JSON and NUL-terminated" {
    const gpa = testing.allocator;
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(gpa, &tmp);
    defer gpa.free(dir);
    const zpath = try std.fs.path.join(gpa, &.{ dir, "t.zip" });
    defer gpa.free(zpath);

    try writeTestZip(gpa, io, zpath, &.{
        .{ .name = "a\"quote\".000", .data = "xy", .deflate = false },
    });
    var arc = try Archive.open(gpa, io, zpath);
    defer arc.deinit();

    const json = try arc.toJson(gpa);
    defer gpa.free(json);
    // The host reads this as a C string; without the terminator it reads on.
    try testing.expectEqual(@as(u8, 0), json[json.len]);
    try testing.expectEqualStrings("[{\"name\":\"a\\\"quote\\\".000\",\"size\":2,\"packed\":2}]", json);
}

test "a file that is not a zip is refused at open" {
    const gpa = testing.allocator;
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(gpa, &tmp);
    defer gpa.free(dir);
    const zpath = try std.fs.path.join(gpa, &.{ dir, "not.zip" });
    defer gpa.free(zpath);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = zpath, .data = "0001 this is an S-57 cell, not an archive" });
    try testing.expectError(error.ZipNoEndRecord, Archive.open(gpa, io, zpath));
}

test "a corrupted entry body is refused" {
    const gpa = testing.allocator;
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmpPath(gpa, &tmp);
    defer gpa.free(dir);
    const zpath = try std.fs.path.join(gpa, &.{ dir, "t.zip" });
    defer gpa.free(zpath);

    // Stored, so a flipped byte in the file is a flipped byte in the entry.
    // Deflate has no checksum of its own, so the entry CRC32 covers it.
    const body = comptime repeat("US5MD12M cell bytes ", 40);
    try writeTestZip(gpa, io, zpath, &.{.{ .name = "ENC_ROOT/US5MD12M/US5MD12M.000", .data = body, .deflate = false }});

    {
        var arc = try Archive.open(gpa, io, zpath);
        defer arc.deinit();
        const got = try arc.readAlloc(gpa, io, 0, 1 << 20);
        defer gpa.free(got);
        try testing.expectEqualStrings(body, got);
    }

    // Flip one byte inside the stored body and read again.
    const raw = try std.Io.Dir.cwd().readFileAlloc(io, zpath, gpa, .unlimited);
    defer gpa.free(raw);
    const at = std.mem.indexOf(u8, raw, "cell bytes").? + 2;
    raw[at] ^= 0x20;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = zpath, .data = raw });

    var arc2 = try Archive.open(gpa, io, zpath);
    defer arc2.deinit();
    try testing.expectError(Error.ChecksumMismatch, arc2.readAlloc(gpa, io, 0, 1 << 20));
}

/// The bytes of `s`, `n` times, at comptime. Test inputs only.
fn repeat(comptime s: []const u8, comptime n: usize) *const [s.len * n]u8 {
    comptime {
        @setEvalBranchQuota(100_000);
        var buf: [s.len * n]u8 = undefined;
        for (0..n) |i| @memcpy(buf[i * s.len ..][0..s.len], s);
        const out = buf;
        return &out;
    }
}

// Offsets into the test zips. A local header is 30 bytes, a central record
// 46, and the end record 22.
const lh_method = 8;
const lh_csize = 18;
const lh_name = 30;
const end_count_disk = 8;
const end_count_total = 10;
const end_cd_size = 12;
const end_cd_offset = 16;
const cd_local_offset = 42;

/// A test fixture: a temp directory and a zip path inside it.
const Fixture = struct {
    tmp: std.testing.TmpDir,
    dir: []u8,
    zpath: []u8,

    fn init(gpa: Allocator) !Fixture {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const dir = try tmpPath(gpa, &tmp);
        errdefer gpa.free(dir);
        return .{ .tmp = tmp, .dir = dir, .zpath = try std.fs.path.join(gpa, &.{ dir, "t.zip" }) };
    }
    fn deinit(self: *Fixture, gpa: Allocator) void {
        gpa.free(self.zpath);
        gpa.free(self.dir);
        self.tmp.cleanup();
    }
    fn write(self: *Fixture, io: std.Io, bytes: []const u8) !void {
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = self.zpath, .data = bytes });
    }
    /// Open the zip and return the error, or close it again and return OK.
    fn openErr(self: *Fixture, gpa: Allocator, io: std.Io) !void {
        var arc = try Archive.open(gpa, io, self.zpath);
        arc.deinit();
    }
};

fn putU16(b: []u8, at: usize, v: u16) void {
    std.mem.writeInt(u16, b[at..][0..2], v, .little);
}
fn putU32(b: []u8, at: usize, v: u32) void {
    std.mem.writeInt(u32, b[at..][0..4], v, .little);
}

const two_files = [_]TestFile{
    .{ .name = "ENC_ROOT/A/A.000", .data = "stored cell bytes", .deflate = false },
    .{ .name = "ENC_ROOT/B/B.000", .data = "deflated cell bytes deflated cell bytes", .deflate = true },
};

test "a local header that disagrees with its central record is refused" {
    const gpa = testing.allocator;
    const io = testIo();
    var fx = try Fixture.init(gpa);
    defer fx.deinit(gpa);
    const good = try buildTestZip(gpa, &two_files);
    defer gpa.free(good);

    // Good control.
    try fx.write(io, good);
    try fx.openErr(gpa, io);

    const bad = try gpa.dupe(u8, good);
    defer gpa.free(bad);
    // The name.
    bad[lh_name] = 'X';
    try fx.write(io, bad);
    try testing.expectError(Error.HeaderMismatch, fx.openErr(gpa, io));
    // The compression method.
    @memcpy(bad, good);
    putU16(bad, lh_method, 8);
    try fx.write(io, bad);
    try testing.expectError(Error.HeaderMismatch, fx.openErr(gpa, io));
    // A size.
    @memcpy(bad, good);
    putU32(bad, lh_csize, 3);
    try fx.write(io, bad);
    try testing.expectError(Error.HeaderMismatch, fx.openErr(gpa, io));
}

test "a central directory that does not fit the file is refused" {
    const gpa = testing.allocator;
    const io = testIo();
    var fx = try Fixture.init(gpa);
    defer fx.deinit(gpa);
    const good = try buildTestZip(gpa, &two_files);
    defer gpa.free(good);
    const end = good.len - @sizeOf(zip.EndRecord);

    const bad = try gpa.dupe(u8, good);
    defer gpa.free(bad);
    // A size past the end of the file.
    putU32(bad, end + end_cd_size, 0x7fff_0000);
    try fx.write(io, bad);
    try testing.expectError(Error.BadCentralDirectory, fx.openErr(gpa, io));
    // More records than the size can hold.
    @memcpy(bad, good);
    putU16(bad, end + end_count_disk, 60000);
    putU16(bad, end + end_count_total, 60000);
    try fx.write(io, bad);
    try testing.expectError(Error.BadCentralDirectory, fx.openErr(gpa, io));
    // An offset past the end of the file.
    @memcpy(bad, good);
    putU32(bad, end + end_cd_offset, @intCast(good.len));
    try fx.write(io, bad);
    try testing.expectError(Error.BadCentralDirectory, fx.openErr(gpa, io));
}

test "two entries that share bytes are refused" {
    const gpa = testing.allocator;
    const io = testIo();
    var fx = try Fixture.init(gpa);
    defer fx.deinit(gpa);

    // B's whole local record, stored as the body of A. Then B's central
    // record points into A, so the headers agree and only the spans overlap.
    const b_file = TestFile{ .name = "B.000", .data = "inner bytes", .deflate = false };
    const b_only = try buildTestZip(gpa, &.{b_file});
    defer gpa.free(b_only);
    const b_local = b_only[0 .. lh_name + b_file.name.len + b_file.data.len];
    const files = [_]TestFile{ .{ .name = "A.000", .data = b_local, .deflate = false }, b_file };
    const good = try buildTestZip(gpa, &files);
    defer gpa.free(good);

    // Good control: as built, the entries are apart.
    try fx.write(io, good);
    try fx.openErr(gpa, io);

    const bad = try gpa.dupe(u8, good);
    defer gpa.free(bad);
    const end = good.len - @sizeOf(zip.EndRecord);
    const cd_start = std.mem.readInt(u32, good[end + end_cd_offset ..][0..4], .little);
    const b_central = cd_start + @sizeOf(zip.CentralDirectoryFileHeader) + "A.000".len;
    putU32(bad, b_central + cd_local_offset, lh_name + "A.000".len);
    try fx.write(io, bad);
    try testing.expectError(Error.OverlappingEntries, fx.openErr(gpa, io));
}

test "two entries with one name are refused" {
    const gpa = testing.allocator;
    const io = testIo();
    var fx = try Fixture.init(gpa);
    defer fx.deinit(gpa);
    const dup = try buildTestZip(gpa, &.{
        .{ .name = "A.000", .data = "one", .deflate = false },
        .{ .name = "A.000", .data = "two", .deflate = false },
    });
    defer gpa.free(dup);
    try fx.write(io, dup);
    try testing.expectError(Error.DuplicateName, fx.openErr(gpa, io));
    // Good control: names that differ only in a later byte.
    const ok = try buildTestZip(gpa, &.{
        .{ .name = "A.000", .data = "one", .deflate = false },
        .{ .name = "A.001", .data = "two", .deflate = false },
    });
    defer gpa.free(ok);
    try fx.write(io, ok);
    try fx.openErr(gpa, io);
}

test "a name with NUL or a control character is left out" {
    try testing.expect(!isSafeEntryName("ENC_ROOT/A\x00B.000"));
    try testing.expect(!isSafeEntryName("ENC_ROOT/A\nB.000"));
    try testing.expect(!isSafeEntryName("ENC_ROOT/A\x1bB.000"));
    try testing.expect(!isSafeEntryName("ENC_ROOT/A\x7fB.000"));
    try testing.expect(isSafeEntryName("ENC_ROOT/A B.000"));

    const gpa = testing.allocator;
    const io = testIo();
    var fx = try Fixture.init(gpa);
    defer fx.deinit(gpa);
    try writeTestZip(gpa, io, fx.zpath, &.{
        .{ .name = "ENC_ROOT/A/A.000", .data = "good", .deflate = false },
        .{ .name = "ENC_ROOT/A/A\x00.000", .data = "bad", .deflate = false },
    });
    var arc = try Archive.open(gpa, io, fx.zpath);
    defer arc.deinit();
    try testing.expectEqual(@as(usize, 1), arc.entries.len);
    try testing.expectEqual(@as(usize, 1), arc.rejected);
}

test "an archive that expands past the budget is refused" {
    const gpa = testing.allocator;
    const io = testIo();
    var fx = try Fixture.init(gpa);
    defer fx.deinit(gpa);
    try writeTestZip(gpa, io, fx.zpath, &two_files);
    const total = two_files[0].data.len + two_files[1].data.len;
    try testing.expectError(Error.ArchiveTooLarge, Archive.openLimit(gpa, io, fx.zpath, total - 1));
    // Good control: a budget of exactly the total opens.
    var arc = try Archive.openLimit(gpa, io, fx.zpath, total);
    arc.deinit();
}

test "the archive comment must reach the end of the file" {
    const gpa = testing.allocator;
    const io = testIo();
    var fx = try Fixture.init(gpa);
    defer fx.deinit(gpa);
    const base = try buildTestZip(gpa, &two_files);
    defer gpa.free(base);
    const comment = "exchange set";
    const z = try std.mem.concat(gpa, u8, &.{ base, comment });
    defer gpa.free(z);
    const end = base.len - @sizeOf(zip.EndRecord);

    // Good control: the length matches the comment.
    putU16(z, end + 20, comment.len);
    try fx.write(io, z);
    try fx.openErr(gpa, io);
    // A length that runs past the end of the file.
    putU16(z, end + 20, comment.len + 5);
    try fx.write(io, z);
    try testing.expectError(error.ZipNoEndRecord, fx.openErr(gpa, io));
}

test "extractTo checks the CRC32 and the size cap" {
    const gpa = testing.allocator;
    const io = testIo();
    var fx = try Fixture.init(gpa);
    defer fx.deinit(gpa);
    const body = comptime repeat("raster tile bytes ", 40);
    const good = try buildTestZip(gpa, &.{.{ .name = "r/USA.mbtiles", .data = body, .deflate = false }});
    defer gpa.free(good);
    const out = try std.fs.path.join(gpa, &.{ fx.dir, "out.mbtiles" });
    defer gpa.free(out);

    // Good control.
    try fx.write(io, good);
    {
        var arc = try Archive.open(gpa, io, fx.zpath);
        defer arc.deinit();
        try arc.extractTo(io, 0, out, 1 << 20);
        try testing.expectError(Error.EntryTooLarge, arc.extractTo(io, 0, out, body.len - 1));
    }

    // One flipped byte in the stored body.
    const bad = try gpa.dupe(u8, good);
    defer gpa.free(bad);
    bad[lh_name + "r/USA.mbtiles".len + 3] ^= 0x20;
    try fx.write(io, bad);
    var arc = try Archive.open(gpa, io, fx.zpath);
    defer arc.deinit();
    try testing.expectError(Error.ChecksumMismatch, arc.extractTo(io, 0, out, 1 << 20));
    // The part is gone, and the good file of before stays.
    const part = try std.fmt.allocPrint(gpa, "{s}.part", .{out});
    defer gpa.free(part);
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(io, part, .{}));
    const kept = try std.Io.Dir.cwd().readFileAlloc(io, out, gpa, .limited(1 << 20));
    defer gpa.free(kept);
    try testing.expectEqualStrings(body, kept);
}

/// Open `bytes` as a zip and read every entry. Any error is fine; a crash or
/// a leak is not.
fn openAndReadAll(gpa: Allocator, io: std.Io, fx: *Fixture, bytes: []const u8) !void {
    try fx.write(io, bytes);
    var arc = Archive.open(gpa, io, fx.zpath) catch return;
    defer arc.deinit();
    for (0..arc.entries.len) |i| {
        const got = arc.readAlloc(gpa, io, i, 1 << 20) catch continue;
        gpa.free(got);
    }
}

test "a truncated or corrupted zip fails without a crash" {
    const gpa = testing.allocator;
    const io = testIo();
    var fx = try Fixture.init(gpa);
    defer fx.deinit(gpa);
    const good = try buildTestZip(gpa, &two_files);
    defer gpa.free(good);

    // Good control: both entries read back.
    try fx.write(io, good);
    {
        var arc = try Archive.open(gpa, io, fx.zpath);
        defer arc.deinit();
        try testing.expectEqual(@as(usize, 2), arc.entries.len);
        const b = try arc.readAlloc(gpa, io, 1, 1 << 20);
        defer gpa.free(b);
        try testing.expectEqualStrings(two_files[1].data, b);
    }

    for (0..good.len) |n| try openAndReadAll(gpa, io, &fx, good[0..n]);

    var prng = std.Random.DefaultPrng.init(0x5EED);
    const rnd = prng.random();
    const buf = try gpa.alloc(u8, good.len);
    defer gpa.free(buf);
    for (0..500) |_| {
        @memcpy(buf, good);
        for (0..1 + rnd.uintLessThan(usize, 4)) |_| buf[rnd.uintLessThan(usize, buf.len)] = rnd.int(u8);
        try openAndReadAll(gpa, io, &fx, buf);
    }
}

test "a file gets its name when it is whole, and the old one stays until then" {
    const io = std.testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/US5MD1MC.pmtiles", .{tmp.sub_path});
    defer testing.allocator.free(path);
    var buf: [16]u8 = undefined;

    try writeWhole(io, path, "edition 27");
    // A run that was stopped left a part that is longer than the next file.
    try tmp.dir.writeFile(io, .{ .sub_path = "US5MD1MC.pmtiles.part", .data = "the part of a run that was stopped" });
    {
        var name: [std.fs.max_path_bytes]u8 = undefined;
        var out = try WholeFile.create(io, path, &name);
        defer out.deinit(io);
        try out.file.writeStreamingAll(io, "edi");
        try testing.expectEqualStrings("edition 27", try tmp.dir.readFile(io, "US5MD1MC.pmtiles", &buf));
    }
    try testing.expectEqualStrings("edition 27", try tmp.dir.readFile(io, "US5MD1MC.pmtiles", &buf));
    try writeWhole(io, path, "edition 28");
    try testing.expectEqualStrings("edition 28", try tmp.dir.readFile(io, "US5MD1MC.pmtiles", &buf));
    try testing.expectError(error.FileNotFound, tmp.dir.access(io, "US5MD1MC.pmtiles.part", .{}));
}
