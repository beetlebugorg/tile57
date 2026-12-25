//! Auxiliary files: the external resources an ENC feature points at by name
//! instead of carrying inline. TXTDSC and NTXTDS name a text file; PICREP names
//! a picture. They ship in the exchange set beside the .000 cells, and a baked
//! archive carries only the NAME, so a pick report cannot read them.
//!
//! The bake keeps the ENC_ROOT shape: one directory per chart, holding the
//! archive and the files that chart references.
//!
//!     tiles/US5MD1MC/US5MD1MC.pmtiles
//!     tiles/US5MD1MC/US348MDE.TXT
//!     tiles/US5MD1MC/index.json
//!
//! A chart directory is therefore self-contained: copy it and the report still
//! reads its caution note. The files are loose, so they work offline from any
//! static host, an SD card or a file:// URL, with no archive to unpack.
//!
//! A reference is keyed by the UPPER-CASED BASENAME. S-57 stores the value
//! upper-cased, and exchange sets differ in case across platforms, so a
//! case-sensitive lookup misses on the wrong filesystem.

const std = @import("std");
const jsonlimit = @import("jsonlimit");

pub const index_name = "index.json";

/// Ceilings for the two reads that take their size from the chart directory.
/// A TXTDSC note and a PICREP picture are small. The manifest lists one line
/// per referenced file.
const max_index_bytes: usize = 8 << 20;
pub const max_file_bytes: usize = 64 << 20;
/// The deepest nesting of objects and arrays in a manifest. A real one nests 3.
const max_index_depth = 16;
/// The most entries a manifest gives, and the longest stored name.
const max_entries = 65536;
const max_name_len = 255;
pub const version = 1;

/// The last component of a name, split at '/' and at '\' on every host. A set
/// built on Windows separates with backslashes, which basename on POSIX keeps.
pub fn baseName(name: []const u8) []const u8 {
    const at = std.mem.lastIndexOfAny(u8, name, "/\\") orelse return name;
    return name[at + 1 ..];
}

/// True for a name that is one file in the chart directory on every platform:
/// not empty, not "." or "..", no separator, no drive or stream colon, no
/// character of `"*?<>|` (Windows has no file name with one), no NUL or other
/// control character, and at most max_name_len bytes.
pub fn safeName(name: []const u8) bool {
    if (name.len == 0 or name.len > max_name_len) return false;
    if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return false;
    for (name) |c| {
        if (c < 0x20 or c == 0x7f) return false;
        if (std.mem.indexOfScalar(u8, "/\\:\"*?<>|", c) != null) return false;
    }
    return true;
}

/// The lookup key for a reference: the bare basename, upper-cased.
pub fn key(alloc: std.mem.Allocator, name: []const u8) ![]u8 {
    const base = baseName(name);
    const out = try alloc.alloc(u8, base.len);
    for (base, 0..) |c, i| out[i] = std.ascii.toUpper(c);
    return out;
}

/// The MIME type a client needs to render the stored file.
pub fn mime(name: []const u8) []const u8 {
    const ext = std.fs.path.extension(name);
    var buf: [8]u8 = undefined;
    if (ext.len == 0 or ext.len > buf.len) return "application/octet-stream";
    const lower = std.ascii.lowerString(buf[0..ext.len], ext);
    if (std.mem.eql(u8, lower, ".txt")) return "text/plain";
    if (std.mem.eql(u8, lower, ".png")) return "image/png";
    if (std.mem.eql(u8, lower, ".jpg") or std.mem.eql(u8, lower, ".jpeg")) return "image/jpeg";
    if (std.mem.eql(u8, lower, ".tif") or std.mem.eql(u8, lower, ".tiff")) return "image/tiff";
    return "application/octet-stream";
}

/// True for a file that is aux CONTENT. The catalogue and the readmes are
/// exchange-set plumbing, not feature data.
pub fn isContent(name: []const u8) bool {
    const base = std.fs.path.basename(name);
    var upper: [64]u8 = undefined;
    if (base.len <= upper.len) {
        const u = std.ascii.upperString(upper[0..base.len], base);
        if (std.mem.startsWith(u8, u, "README")) return false;
        if (std.mem.startsWith(u8, u, "CATALOG")) return false;
    }
    const ext = std.fs.path.extension(base);
    var buf: [8]u8 = undefined;
    if (ext.len == 0 or ext.len > buf.len) return false;
    const lower = std.ascii.lowerString(buf[0..ext.len], ext);
    inline for (.{ ".txt", ".tif", ".tiff", ".jpg", ".jpeg", ".png" }) |e| {
        if (std.mem.eql(u8, lower, e)) return true;
    }
    return false;
}

/// The files that a chart names. The bake copies these and no other file of the
/// folder of the chart, which can hold private texts and pictures.
pub const Names = struct {
    keys: std.StringHashMapUnmanaged(void) = .empty,

    /// Adds an attribute value of the chart when it is the name of a text or a picture.
    pub fn add(self: *Names, alloc: std.mem.Allocator, value: []const u8) !void {
        const name = std.mem.trim(u8, value, " ");
        if (!isContent(baseName(name))) return;
        const k = try key(alloc, name);
        const got = self.keys.getOrPut(alloc, k) catch |e| {
            alloc.free(k);
            return e;
        };
        if (got.found_existing) alloc.free(k);
    }

    /// True when the chart names the file `name`, with any case and any folder.
    pub fn has(self: *const Names, alloc: std.mem.Allocator, name: []const u8) !bool {
        const k = try key(alloc, name);
        defer alloc.free(k);
        return self.keys.contains(k);
    }

    /// One line for the log that says which named files are not in `files`, such
    /// as "2 of 9 texts and pictures: PIER.TIF, US348MDE.TXT". It names the first
    /// four. Null when each file is there. The caller owns the bytes.
    pub fn missing(self: *const Names, alloc: std.mem.Allocator, files: []const File) !?[]u8 {
        var arena = std.heap.ArenaAllocator.init(alloc);
        defer arena.deinit();
        const a = arena.allocator();
        var there: std.StringHashMapUnmanaged(void) = .empty;
        for (files) |f| try there.put(a, try key(a, f.name), {});
        var gone = std.ArrayList([]const u8).empty;
        var it = self.keys.keyIterator();
        while (it.next()) |k| {
            if (!there.contains(k.*)) try gone.append(a, k.*);
        }
        if (gone.items.len == 0) return null;
        std.mem.sort([]const u8, gone.items, {}, struct {
            fn less(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.lessThan(u8, x, y);
            }
        }.less);
        const shown = gone.items[0..@min(gone.items.len, 4)];
        return try std.fmt.allocPrint(alloc, "{d} of {d} texts and pictures: {s}{s}", .{
            gone.items.len, self.keys.count(), try std.mem.join(a, ", ", shown), if (shown.len < gone.items.len) ", ..." else "",
        });
    }

    pub fn deinit(self: *Names, alloc: std.mem.Allocator) void {
        var it = self.keys.keyIterator();
        while (it.next()) |k| alloc.free(k.*);
        self.keys.deinit(alloc);
    }
};

/// One file to write.
pub const File = struct {
    owner: []const u8 = "", // the chart that references it (its ENC_ROOT directory)
    name: []const u8, // the name a feature references it by
    bytes: []const u8,
};

/// Append `s` as the body of a JSON string, escaping what RFC 8259 requires.
///
/// A file name here comes from the exchange set. A set built on Windows names
/// its files with backslashes, and the reader on the other side of this
/// manifest treats one as the start of an escape: `US5MD12M\US348MDE.TXT` gave
/// `\U`, the parse failed, and every caution note for that chart went missing
/// with no error to say why.
fn appendJsonEscaped(alloc: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) !void {
    for (s) |c| switch (c) {
        '"' => try out.appendSlice(alloc, "\\\""),
        '\\' => try out.appendSlice(alloc, "\\\\"),
        0x08 => try out.appendSlice(alloc, "\\b"),
        0x0c => try out.appendSlice(alloc, "\\f"),
        '\n' => try out.appendSlice(alloc, "\\n"),
        '\r' => try out.appendSlice(alloc, "\\r"),
        '\t' => try out.appendSlice(alloc, "\\t"),
        else => if (c < 0x20) try out.print(alloc, "\\u{x:0>4}", .{c}) else try out.append(alloc, c),
    };
}

/// Write `files` beside the chart in `dir`, with the manifest. Returns the
/// number written; an empty list writes nothing.
///
/// A picture is stored as it arrives. The Go predecessor transcoded TIFF to PNG
/// for the browser, which cannot decode TIFF; every native client can, so the
/// engine keeps the original bytes and states the type in the manifest.
pub fn writeDir(io: std.Io, alloc: std.mem.Allocator, dir: []const u8, files: []const File) !usize {
    if (files.len == 0) return 0;
    try std.Io.Dir.cwd().createDirPath(io, dir);

    var manifest = std.ArrayList(u8).empty;
    defer manifest.deinit(alloc);
    try manifest.print(alloc, "{{\n  \"version\": {d},\n  \"files\": {{\n", .{version});

    var written: usize = 0;
    for (files) |f| {
        // The name comes from the exchange set. A name that is not one safe
        // file name is skipped, as the bake skips any aux file it cannot use.
        const stored = baseName(f.name);
        if (!safeName(stored)) continue;
        const k = try key(alloc, f.name);
        defer alloc.free(k);
        const path = try std.fs.path.join(alloc, &.{ dir, stored });
        defer alloc.free(path);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = f.bytes });
        if (written > 0) try manifest.appendSlice(alloc, ",\n");
        try manifest.appendSlice(alloc, "    \"");
        try appendJsonEscaped(alloc, &manifest, k);
        try manifest.appendSlice(alloc, "\": { \"stored\": \"");
        try appendJsonEscaped(alloc, &manifest, stored);
        try manifest.print(alloc, "\", \"type\": \"{s}\" }}", .{mime(stored)});
        written += 1;
    }
    try manifest.appendSlice(alloc, "\n  }\n}\n");

    const index_path = try std.fs.path.join(alloc, &.{ dir, index_name });
    defer alloc.free(index_path);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = index_path, .data = manifest.items });
    try flush(io, alloc, dir, files);
    return written;
}

/// Bring the files of `writeDir` to the disk. The archive of the chart gets its
/// name after this, so a chart that is there has its texts after a power cut too.
/// All of them were written before the first wait for the disk, which then takes
/// them together.
fn flush(io: std.Io, alloc: std.mem.Allocator, dir: []const u8, files: []const File) !void {
    for (0..files.len + 1) |i| {
        const name = if (i < files.len) baseName(files[i].name) else index_name;
        if (i < files.len and !safeName(name)) continue;
        const path = try std.fs.path.join(alloc, &.{ dir, name });
        defer alloc.free(path);
        const file = try std.Io.Dir.cwd().openFile(io, path, .{ .mode = .read_write });
        defer file.close(io);
        try file.sync(io);
    }
}

/// A read handle over an aux directory: the manifest in memory, the files read
/// on demand and cached.
pub const Reader = struct {
    alloc: std.mem.Allocator,
    dir: []u8,
    entries: std.StringHashMapUnmanaged(Entry) = .empty,
    cache: std.StringHashMapUnmanaged([]u8) = .empty,

    pub const Entry = struct { stored: []u8, mime: []u8 };

    /// Open a chart directory and read its manifest. Returns null when there is
    /// none, which is what a chart with no referenced files leaves behind.
    pub fn open(io: std.Io, alloc: std.mem.Allocator, dir: []const u8) !?Reader {
        const index_path = try std.fs.path.join(alloc, &.{ dir, index_name });
        defer alloc.free(index_path);
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, index_path, alloc, .limited(max_index_bytes)) catch return null;
        defer alloc.free(bytes);
        // std.json recurses on nesting, so a deep manifest is refused first.
        if (!shallowJson(bytes, max_index_depth)) return null;

        var self = Reader{ .alloc = alloc, .dir = try alloc.dupe(u8, dir) };
        errdefer self.deinit();

        // `self` owns a copy of `dir` by now, so every return past this point
        // releases it. errdefer covers the error returns only.
        // The read caps the size. A manifest nested too deep is as unusable
        // as one that does not parse.
        jsonlimit.check(bytes) catch {
            self.deinit();
            return null;
        };
        const parsed = std.json.parseFromSlice(std.json.Value, alloc, bytes, .{}) catch {
            self.deinit();
            return null;
        };
        defer parsed.deinit();
        // A chart directory travels with the chart, so the manifest is third
        // party input. Check each tag before reading the union: parseFromSlice
        // rejects malformed JSON, and well-formed JSON of the wrong shape
        // reaches here. The keys are the reference names, so the manifest
        // cannot be a plain struct.
        if (parsed.value != .object) {
            self.deinit();
            return null;
        }
        const files = parsed.value.object.get("files") orelse return self;
        if (files != .object) return self;
        var it = files.object.iterator();
        while (it.next()) |kv| {
            if (kv.value_ptr.* != .object) continue;
            const stored = kv.value_ptr.object.get("stored") orelse continue;
            const typ = kv.value_ptr.object.get("type") orelse continue;
            if (stored != .string or typ != .string) continue;
            if (!safeName(stored.string) or typ.string.len > max_name_len) continue;
            if (self.entries.count() >= max_entries) break;
            try self.entries.put(alloc, try alloc.dupe(u8, kv.key_ptr.*), .{
                .stored = try alloc.dupe(u8, stored.string),
                .mime = try alloc.dupe(u8, typ.string),
            });
        }
        return self;
    }

    /// The bytes and the type for a reference, or null when the directory has no
    /// such file. The bytes stay valid until deinit.
    pub fn get(self: *Reader, io: std.Io, name: []const u8) !?struct { bytes: []const u8, mime: []const u8 } {
        const k = try key(self.alloc, name);
        defer self.alloc.free(k);
        const entry = self.entries.get(k) orelse return null;
        if (self.cache.get(k)) |bytes| return .{ .bytes = bytes, .mime = entry.mime };

        // `stored` comes from the manifest, and open kept only safe names:
        // one file in the chart directory, so the read stays inside it.
        const path = try std.fs.path.join(self.alloc, &.{ self.dir, entry.stored });
        defer self.alloc.free(path);
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, self.alloc, .limited(max_file_bytes)) catch return null;
        try self.cache.put(self.alloc, try self.alloc.dupe(u8, k), bytes);
        return .{ .bytes = bytes, .mime = entry.mime };
    }

    pub fn deinit(self: *Reader) void {
        var it = self.entries.iterator();
        while (it.next()) |kv| {
            self.alloc.free(kv.key_ptr.*);
            self.alloc.free(kv.value_ptr.stored);
            self.alloc.free(kv.value_ptr.mime);
        }
        self.entries.deinit(self.alloc);
        var ci = self.cache.iterator();
        while (ci.next()) |kv| {
            self.alloc.free(kv.key_ptr.*);
            self.alloc.free(kv.value_ptr.*);
        }
        self.cache.deinit(self.alloc);
        self.alloc.free(self.dir);
    }
};

/// True when the nesting of objects and arrays in `bytes` stays at or under
/// `limit`. Brackets inside strings do not count.
fn shallowJson(bytes: []const u8, limit: usize) bool {
    var depth: usize = 0;
    var in_str = false;
    var esc = false;
    for (bytes) |c| {
        if (in_str) {
            if (esc) {
                esc = false;
            } else if (c == '\\') {
                esc = true;
            } else if (c == '"') in_str = false;
            continue;
        }
        switch (c) {
            '"' => in_str = true,
            '{', '[' => {
                depth += 1;
                if (depth > limit) return false;
            },
            '}', ']' => depth -|= 1,
            else => {},
        }
    }
    return true;
}

test "Names says which named files are missing, in one line" {
    const a = std.testing.allocator;
    var names = Names{};
    defer names.deinit(a);
    for ([_][]const u8{ "F.TXT", "A.TXT", "D.TIF", "B.TXT", "E.TXT", "C.JPG" }) |v| try names.add(a, v);
    const all = [_]File{
        .{ .owner = "X", .name = "ENC_ROOT/X/a.txt", .bytes = "" }, .{ .owner = "X", .name = "B.TXT", .bytes = "" },
        .{ .owner = "X", .name = "C.JPG", .bytes = "" },            .{ .owner = "X", .name = "D.TIF", .bytes = "" },
        .{ .owner = "X", .name = "E.TXT", .bytes = "" },            .{ .owner = "X", .name = "F.TXT", .bytes = "" },
    };
    try std.testing.expectEqual(null, try names.missing(a, &all));
    for ([_]struct { []const File, []const u8 }{
        .{ all[0..4], "2 of 6 texts and pictures: E.TXT, F.TXT" },
        .{ all[0..0], "6 of 6 texts and pictures: A.TXT, B.TXT, C.JPG, D.TIF, ..." },
    }) |c| {
        const line = (try names.missing(a, c[0])).?;
        defer a.free(line);
        try std.testing.expectEqualStrings(c[1], line);
    }
}

test "Names has the files that a value names, and no other value" {
    const a = std.testing.allocator;
    var names = Names{};
    defer names.deinit(a);
    for ([_][]const u8{ "US5MD12M\\US348MDE.TXT", "us348mde.txt ", "PIER.tif", "Depths from 2.5 m.", "" }) |v| try names.add(a, v);
    try std.testing.expectEqual(@as(u32, 2), names.keys.count());
    try std.testing.expect(try names.has(a, "ENC_ROOT/US5MD12M/US348MDE.txt"));
    try std.testing.expect(try names.has(a, "pier.TIF"));
    try std.testing.expect(!try names.has(a, "holiday.jpg"));
}

test "key upper-cases the basename" {
    const a = std.testing.allocator;
    const k = try key(a, "ENC_ROOT/US5MD1MC/us348mde.txt");
    defer a.free(k);
    try std.testing.expectEqualStrings("US348MDE.TXT", k);
}

test "isContent takes text and pictures, not the catalogue" {
    try std.testing.expect(isContent("US348MDE.TXT"));
    try std.testing.expect(isContent("pic.TIF"));
    try std.testing.expect(isContent("a/b/photo.jpeg"));
    try std.testing.expect(!isContent("CATALOG.031"));
    try std.testing.expect(!isContent("README.TXT"));
    try std.testing.expect(!isContent("US5MD1MC.000"));
}

test "mime states what a client must decode" {
    try std.testing.expectEqualStrings("text/plain", mime("A.TXT"));
    try std.testing.expectEqualStrings("image/tiff", mime("A.tif"));
    try std.testing.expectEqualStrings("image/jpeg", mime("A.JPG"));
    try std.testing.expectEqualStrings("application/octet-stream", mime("A.bin"));
}

fn testIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

fn tmpPath(alloc: std.mem.Allocator, tmp: *std.testing.TmpDir) ![]u8 {
    return std.fs.path.join(alloc, &.{ ".zig-cache", "tmp", &tmp.sub_path });
}

/// Write `index.json` with the given body into a fresh directory and open it.
fn openWithIndex(alloc: std.mem.Allocator, io: std.Io, tmp: *std.testing.TmpDir, body: []const u8) !struct { dir: []u8, reader: ?Reader } {
    const dir = try tmpPath(alloc, tmp);
    const p = try std.fs.path.join(alloc, &.{ dir, index_name });
    defer alloc.free(p);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = p, .data = body });
    return .{ .dir = dir, .reader = try Reader.open(io, alloc, dir) };
}

test "a manifest of the wrong shape yields no entries" {
    const a = std.testing.allocator;
    const io = testIo();
    // Each of these parses as JSON and then fails a shape the reader assumed.
    // Reading the union without checking its tag is undefined behaviour in a
    // ReleaseFast build, the shipped default.
    const bodies = [_][]const u8{
        "{\"files\":[1,2,3]}",
        "{\"files\":{\"A.TXT\":{\"stored\":1,\"type\":2}}}",
        "{\"files\":{\"A.TXT\":\"nope\"}}",
        "{\"files\":42}",
        "[1,2,3]",
        "\"a string\"",
    };
    for (bodies) |body| {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        var got = try openWithIndex(a, io, &tmp, body);
        defer a.free(got.dir);
        if (got.reader) |*r| {
            defer r.deinit();
            try std.testing.expectEqual(@as(usize, 0), r.entries.count());
        }
    }
}

test "a stored name cannot read outside the chart directory" {
    const a = std.testing.allocator;
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    // A file one level above the chart directory, named by a traversing
    // `stored`. writeDir only ever stores basenames, so resolving the basename
    // finds what writeDir wrote and misses this.
    const root = try tmpPath(a, &tmp);
    defer a.free(root);
    const secret = try std.fs.path.join(a, &.{ root, "secret.txt" });
    defer a.free(secret);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = secret, .data = "private" });

    const chart_dir = try std.fs.path.join(a, &.{ root, "chart" });
    defer a.free(chart_dir);
    try std.Io.Dir.cwd().createDirPath(io, chart_dir);
    const idx = try std.fs.path.join(a, &.{ chart_dir, index_name });
    defer a.free(idx);
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = idx,
        .data = "{\"files\":{\"A.TXT\":{\"stored\":\"../secret.txt\",\"type\":\"text/plain\"}}}",
    });

    var r = (try Reader.open(io, a, chart_dir)).?;
    defer r.deinit();
    try std.testing.expect((try r.get(io, "A.TXT")) == null);

    // A traversing stored name is dropped even when a file of its basename is
    // in the directory. A plain stored name resolves.
    const inside = try std.fs.path.join(a, &.{ chart_dir, "secret.txt" });
    defer a.free(inside);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = inside, .data = "chart note" });
    var r2 = (try Reader.open(io, a, chart_dir)).?;
    defer r2.deinit();
    try std.testing.expect((try r2.get(io, "A.TXT")) == null);
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = idx,
        .data = "{\"files\":{\"A.TXT\":{\"stored\":\"secret.txt\",\"type\":\"text/plain\"}}}",
    });
    var r3 = (try Reader.open(io, a, chart_dir)).?;
    defer r3.deinit();
    const hit = (try r3.get(io, "A.TXT")).?;
    try std.testing.expectEqualStrings("chart note", hit.bytes);
}

test "stored names: absolute, drive, stream, NUL, and traversal are refused" {
    for ([_][]const u8{ "", ".", "..", "../a.txt", "/etc/passwd", "a/b.txt", "C:a.txt", "C:\\a.txt", "a.txt:x", "a\x00.txt", "a\n.txt", "\\\\host\\a.txt", "a\".txt", "a*.txt", "a?.txt", "a<.txt", "a>.txt", "a|.txt" }) |n| {
        try std.testing.expect(!safeName(n));
    }
    const long: [256]u8 = @splat('a');
    try std.testing.expect(!safeName(&long));
    try std.testing.expect(safeName(long[0..255]));
    try std.testing.expect(safeName("US348MDE.TXT"));
    try std.testing.expectEqualStrings("B.TXT", baseName("x\\y/B.TXT"));
}

test "writeDir skips a name that is not one safe file, and keeps the others" {
    const a = std.testing.allocator;
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const chart_dir = try tmpPath(a, &tmp);
    defer a.free(chart_dir);
    const files = [_]File{
        .{ .name = "..", .bytes = "x" },
        .{ .name = "dir/", .bytes = "x" },
        .{ .name = "C:x\x00.TXT", .bytes = "x" },
        .{ .name = "GOOD.TXT", .bytes = "good" },
    };
    try std.testing.expectEqual(@as(usize, 1), try writeDir(io, a, chart_dir, &files));
    var r = (try Reader.open(io, a, chart_dir)).?;
    defer r.deinit();
    try std.testing.expectEqualStrings("good", (try r.get(io, "GOOD.TXT")).?.bytes);
}

test "a deeply nested manifest is refused before the parse" {
    const a = std.testing.allocator;
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var body = std.ArrayList(u8).empty;
    defer body.deinit(a);
    try body.appendNTimes(a, '[', 100_000);
    try body.appendNTimes(a, ']', 100_000);
    const got = try openWithIndex(a, io, &tmp, body.items);
    defer a.free(got.dir);
    try std.testing.expect(got.reader == null);
    // Brackets inside a string do not count, and a normal manifest opens.
    try std.testing.expect(shallowJson("{\"a\":\"[[[[[[[[[[[[[[[[[[[[\"}", 2));
    try std.testing.expect(!shallowJson("[[[]]]", 2));
}

test "an oversized aux file is not read" {
    const a = std.testing.allocator;
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const chart_dir = try tmpPath(a, &tmp);
    defer a.free(chart_dir);
    try std.testing.expectEqual(@as(usize, 2), try writeDir(io, a, chart_dir, &.{
        .{ .name = "BIG.TXT", .bytes = "" },
        .{ .name = "SMALL.TXT", .bytes = "note" },
    }));
    // A sparse file one byte over the cap: it takes no disk space.
    const big = try std.fs.path.join(a, &.{ chart_dir, "BIG.TXT" });
    defer a.free(big);
    var f = try std.Io.Dir.cwd().openFile(io, big, .{ .mode = .read_write });
    try f.setLength(io, max_file_bytes + 1);
    f.close(io);
    var r = (try Reader.open(io, a, chart_dir)).?;
    defer r.deinit();
    try std.testing.expect((try r.get(io, "BIG.TXT")) == null);
    try std.testing.expectEqualStrings("note", (try r.get(io, "SMALL.TXT")).?.bytes);
}

test "manifest fuzz: random byte changes of a valid manifest open cleanly" {
    const a = std.testing.allocator;
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const good = "{\n  \"version\": 1,\n  \"files\": {\n    \"A.TXT\": { \"stored\": \"A.TXT\", \"type\": \"text/plain\" },\n" ++
        "    \"B.PNG\": { \"stored\": \"B.PNG\", \"type\": \"image/png\" }\n  }\n}\n";
    var buf: [good.len]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(0xa0c_0607);
    const r = prng.random();
    const alphabet = "{}[]\",:./\\ ";
    for (0..300) |_| {
        @memcpy(&buf, good);
        for (0..r.intRangeAtMost(usize, 1, 4)) |_| {
            const at = r.uintLessThan(usize, buf.len);
            buf[at] = if (r.boolean()) alphabet[r.uintLessThan(usize, alphabet.len)] else r.int(u8);
        }
        var got = try openWithIndex(a, io, &tmp, buf[0..r.uintAtMost(usize, buf.len)]);
        defer a.free(got.dir);
        if (got.reader) |*rd| {
            defer rd.deinit();
            var it = rd.entries.iterator();
            while (it.next()) |kv| try std.testing.expect(safeName(kv.value_ptr.stored));
            _ = try rd.get(io, "A.TXT");
        }
    }
}

test "a manifest survives a name a Windows-built exchange set writes" {
    const a = std.testing.allocator;
    const io = testIo();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const chart_dir = try tmpPath(a, &tmp);
    defer a.free(chart_dir);

    // A set built on Windows separates with backslashes, and baseName splits
    // there on every host. Windows has no file name with a `"` or a `*`:
    // writeDir skips those two files, and the manifest has the one after them.
    const files = [_]File{
        .{ .name = "US5MD12M\\US348MDE.TXT", .bytes = "caution" },
        .{ .name = "quote\".TXT", .bytes = "quoted" },
        .{ .name = "star*.TXT", .bytes = "star" },
        .{ .name = "US5MD12M\\US349MDE.TXT", .bytes = "last" },
    };
    try std.testing.expectEqual(@as(usize, 2), try writeDir(io, a, chart_dir, &files));

    var r = (try Reader.open(io, a, chart_dir)).?;
    defer r.deinit();
    try std.testing.expectEqual(@as(usize, 2), r.entries.count());
    const hit = (try r.get(io, "US5MD12M\\US348MDE.TXT")).?;
    try std.testing.expectEqualStrings("caution", hit.bytes);
    const last = (try r.get(io, "US349MDE.TXT")).?;
    try std.testing.expectEqualStrings("last", last.bytes);
    try std.testing.expect((try r.get(io, "QUOTE\".TXT")) == null);
}

fn deepBody(alloc: std.mem.Allocator, n: usize) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.appendSlice(alloc, "{\"files\":");
    for (0..n) |_| try out.appendSlice(alloc, "{\"a\":[");
    for (0..n) |_| try out.appendSlice(alloc, "]}");
    try out.append(alloc, '}');
    return out.toOwnedSlice(alloc);
}

test "a manifest nested too deep or too large opens as no manifest" {
    const a = std.testing.allocator;
    const io = testIo();
    // 10,000 levels of objects and arrays.
    const deep = try deepBody(a, 10_000);
    defer a.free(deep);
    {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const got = try openWithIndex(a, io, &tmp, deep);
        defer a.free(got.dir);
        try std.testing.expect(got.reader == null);
    }
    // An input over the size cap.
    const big = try a.alloc(u8, max_index_bytes + 1);
    defer a.free(big);
    @memset(big, ' ');
    big[0] = '{';
    big[big.len - 1] = '}';
    {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const got = try openWithIndex(a, io, &tmp, big);
        defer a.free(got.dir);
        try std.testing.expect(got.reader == null);
    }
    // Good control: a shallow manifest with the same shape opens.
    const shallow = try deepBody(a, 4);
    defer a.free(shallow);
    {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        var got = try openWithIndex(a, io, &tmp, shallow);
        defer a.free(got.dir);
        try std.testing.expect(got.reader != null);
        got.reader.?.deinit();
    }
}

test "a truncated or corrupted manifest opens without a crash" {
    const a = std.testing.allocator;
    const io = testIo();
    const good = "{\"files\":{\"A.TXT\":{\"stored\":\"A.TXT\",\"type\":\"text/plain\"}," ++
        "\"B.TIF\":{\"stored\":\"B.TIF\",\"type\":\"image/tiff\"}}}";
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    {
        // Good control: the whole manifest gives two entries.
        var got = try openWithIndex(a, io, &tmp, good);
        defer a.free(got.dir);
        try std.testing.expectEqual(@as(usize, 2), got.reader.?.entries.count());
        got.reader.?.deinit();
    }
    for (0..good.len) |n| {
        var got = try openWithIndex(a, io, &tmp, good[0..n]);
        defer a.free(got.dir);
        if (got.reader) |*r| r.deinit();
    }
    var prng = std.Random.DefaultPrng.init(0x5EED);
    const rnd = prng.random();
    var buf: [good.len]u8 = undefined;
    for (0..500) |_| {
        @memcpy(&buf, good);
        for (0..1 + rnd.uintLessThan(usize, 4)) |_| buf[rnd.uintLessThan(usize, buf.len)] = rnd.int(u8);
        var got = try openWithIndex(a, io, &tmp, &buf);
        defer a.free(got.dir);
        if (got.reader) |*r| r.deinit();
    }
}
