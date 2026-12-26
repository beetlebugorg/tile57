//! ISO/IEC 8211 reader for S-57 ENC cells (.000/.NNN).
//! Port of pkg/iso8211. Parses the binary container into a Data Descriptive
//! Record (DDR, the schema) followed by Data Records (DR), each a set of
//! tag -> raw field bytes. S-57 semantics (subfield interpretation) live in
//! s57.zig (M6b).
//!
//! Spec: ISO 8211:1994 / IHO S-57 Part 3 Annex A.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The writer: DDR and DR records from field definitions and values.
pub const writer = @import("writer.zig");

test {
    _ = writer;
}

pub const FT: u8 = 0x1e; // field terminator
pub const UT: u8 = 0x1f; // unit terminator

pub const Leader = struct {
    record_length: usize,
    interchange_level: u8,
    leader_id: u8, // 'L' = DDR, 'D' = DR
    version: u8,
    field_control_length: usize,
    field_area_start: usize,
    size_of_field_length: u8,
    size_of_field_position: u8,
    size_of_field_tag: u8,

    fn parse(buf: []const u8) !Leader {
        if (buf.len < 24) return error.ShortLeader;
        const l: Leader = .{
            .record_length = try shortNumber(buf[0..5]),
            .interchange_level = buf[5],
            .leader_id = buf[6],
            .version = buf[8],
            .field_control_length = try shortNumber(buf[10..12]),
            .field_area_start = try shortNumber(buf[12..17]),
            .size_of_field_length = try asciiDigit(buf[20]),
            .size_of_field_position = try asciiDigit(buf[21]),
            .size_of_field_tag = try asciiDigit(buf[23]),
        };
        // validateLeader (oracle leader.go:163): reject a malformed leader rather than
        // parse garbage downstream. record_length 0 = the legal "compute from directory"
        // convention (resolved in parseRecord). The entry-map size fields must be 1..9 —
        // asciiDigit already bounds them to 0..9, so the real new constraint is non-zero
        // (a 0 would mis-size every directory entry). The leader-id check is NOT here: a
        // non-'D'/'L' id is the end-of-records padding sentinel parseRecord handles, so
        // it validates the id there (after that sentinel), not on every leader parse.
        if (l.record_length != 0 and l.record_length < 24) return error.BadLeader;
        if (l.size_of_field_length < 1 or l.size_of_field_length > 9) return error.BadLeader;
        if (l.size_of_field_position < 1 or l.size_of_field_position > 9) return error.BadLeader;
        if (l.size_of_field_tag < 1 or l.size_of_field_tag > 9) return error.BadLeader;
        return l;
    }
};

pub const DirectoryEntry = struct {
    tag: []const u8,
    length: usize,
    position: usize,
};

pub const Field = struct {
    tag: []const u8,
    data: []const u8, // field bytes, field terminator stripped
};

pub const SubfieldDef = struct {
    format_type: u8, // 'A','I','R','B','b',...
    width: usize, // 0 = variable
    /// A signed binary subfield: `b2w`. An unsigned one is `b1w`.
    signed: bool = false,
};

pub const FieldControl = struct {
    tag: []const u8,
    struct_code: u8, // 0=elementary,1=vector,2=array
    type_code: u8, // 0=char,1=implicit,5=binary
    name: []const u8,
    format_controls: []const u8,
    subfields: []SubfieldDef,
};

pub const Record = struct {
    leader: Leader,
    entries: []DirectoryEntry,
    fields: []Field,

    pub fn field(self: Record, tag: []const u8) ?[]const u8 {
        // Last match wins, matching the oracle's extractFields map (directory.go:101,
        // `fields[entry.Tag] = …` — a later directory entry with the same tag overwrites
        // the earlier one). Was first-wins; identical on valid S-57 (one field per tag
        // per record), so this only differs on a record with a duplicate tag.
        var result: ?[]const u8 = null;
        for (self.fields) |f| if (std.mem.eql(u8, f.tag, tag)) {
            result = f.data;
        };
        return result;
    }
};

pub const File = struct {
    ddr: Record,
    field_controls: []FieldControl,
    records: []Record,
    arena: std.heap.ArenaAllocator,

    pub fn deinit(self: *File) void {
        self.arena.deinit();
    }

    pub fn fieldControl(self: File, tag: []const u8) ?FieldControl {
        for (self.field_controls) |fc| if (std.mem.eql(u8, fc.tag, tag)) return fc;
        return null;
    }
};

/// Leader and directory widths are single digits. A width through nine
/// fits a 32-bit word. Most entries have one or two digits, and the two
/// leader offsets have five. Keep space padding and malformed inputs on
/// the same path as the eager reader.
inline fn shortNumber(buf: []const u8) !usize {
    if (@bitSizeOf(usize) >= 32) switch (buf.len) {
        inline 1...5 => |n| {
            var v: u32 = 0;
            var invalid = false;
            inline for (0..n) |k| {
                const d = buf[k] -% '0';
                invalid = invalid or d > 9;
                v = v * 10 + d;
            }
            if (!invalid) return v;
        },
        else => {},
    };
    return asciiInt(buf);
}

test "short numbers preserve padding, lengths and malformed digits" {
    var b = [_]u8{ '1', '2', '3', '4', '5', '6', '7', '8', '9' };
    for (0..b.len + 1) |n| {
        try std.testing.expectEqual(try asciiInt(b[0..n]), try shortNumber(b[0..n]));
        for (0..n) |i| {
            const orig = b[i];
            defer b[i] = orig;
            for (0..256) |raw| {
                b[i] = @intCast(raw);
                const expected = asciiInt(b[0..n]) catch |err| {
                    try std.testing.expectError(err, shortNumber(b[0..n]));
                    continue;
                };
                try std.testing.expectEqual(expected, try shortNumber(b[0..n]));
            }
        }
    }
    try std.testing.expectEqual(0, try shortNumber("     "));
    try std.testing.expectEqual(13, try shortNumber(" 1 3 "));
}

fn asciiInt(buf: []const u8) !usize {
    var v: usize = 0;
    var any = false;
    for (buf) |c| {
        // A null byte in a numeric field means a corrupted or non-ISO-8211 record;
        // the oracle (parseASCIIInt, leader.go:133) errors rather than treat it as a
        // pad. Was silently skipped here. Spaces stay a pad (all-spaces -> 0), matching
        // the oracle's all-spaces case; valid NOAA numerics are zero-padded so this is a
        // no-op on reference data and only rejects corrupt input.
        if (c == 0) return error.BadAsciiInt;
        if (c == ' ') continue;
        if (c < '0' or c > '9') return error.BadAsciiInt;
        // A count in a format control can be any length, so the value is
        // checked: a number that does not fit in usize is an error.
        v = std.math.mul(usize, v, 10) catch return error.BadAsciiInt;
        v = std.math.add(usize, v, c - '0') catch return error.BadAsciiInt;
        any = true;
    }
    return if (any) v else 0;
}

/// True when the field at `position` with `length` bytes is inside `limit`
/// bytes. The test has no addition, so it cannot overflow.
fn inside(position: usize, length: usize, limit: usize) bool {
    return length <= limit and position <= limit - length;
}

/// The end of a field (`position + length`), saturated at the largest usize.
/// A saturated end is larger than any record, so a check after it fails.
fn endOf(position: usize, length: usize) usize {
    return std.math.add(usize, position, length) catch std.math.maxInt(usize);
}

fn asciiDigit(c: u8) !u8 {
    if (c < '0' or c > '9') return error.BadAsciiDigit;
    return c - '0';
}

fn parseDirectory(a: Allocator, leader: Leader, rec: []const u8) ![]DirectoryEntry {
    const entry_len = leader.size_of_field_tag + leader.size_of_field_length + leader.size_of_field_position;
    var list = std.ArrayList(DirectoryEntry).empty;
    var pos: usize = 24;
    const dir_end = leader.field_area_start; // directory ends where field area begins
    // S-57 Part 3 A.2.3: the directory ends with a field terminator immediately before
    // the field area. Verify it (oracle directory.go:40 — reject a malformed directory
    // rather than parse garbage). The caller passes rec.len == field_area_start and
    // guards field_area_start >= 24, so dir_end>24 means rec[dir_end-1] is in bounds.
    if (dir_end <= 24 or rec[dir_end - 1] != FT) return error.MissingFieldTerminator;
    while (pos + entry_len <= dir_end) {
        if (rec[pos] == FT) break; // directory terminator
        const tag = rec[pos .. pos + leader.size_of_field_tag];
        var o = pos + leader.size_of_field_tag;
        const length = try asciiInt(rec[o .. o + leader.size_of_field_length]);
        o += leader.size_of_field_length;
        const position = try asciiInt(rec[o .. o + leader.size_of_field_position]);
        try list.append(a, .{ .tag = tag, .length = length, .position = position });
        pos += entry_len;
    }
    return list.items;
}

fn parseFields(a: Allocator, entries: []DirectoryEntry, field_area: []const u8) ![]Field {
    var list = std.ArrayList(Field).empty;
    for (entries) |e| {
        if (!inside(e.position, e.length, field_area.len)) return error.FieldOutOfBounds;
        var data = field_area[e.position .. e.position + e.length];
        if (data.len > 0 and data[data.len - 1] == FT) data = data[0 .. data.len - 1];
        try list.append(a, .{ .tag = e.tag, .data = data });
    }
    return list.items;
}

// A record whose leader carries length 0 uses the ISO 8211 "length not stored"
// convention — recover the field-area size as the furthest directory entry's end
// (Position+Length). Some S-57 producers (e.g. USACE Inland ENCs) encode every
// data record this way; mirrors Go's fieldAreaSizeFromDirectory.
fn fieldAreaSizeFromDirectory(entries: []const DirectoryEntry) usize {
    var max: usize = 0;
    for (entries) |e| {
        const end = endOf(e.position, e.length);
        if (end > max) max = end;
    }
    return max;
}

fn parseRecord(a: Allocator, bytes: []const u8, offset: usize) !struct { rec: Record, next: usize } {
    var leader = try Leader.parse(bytes[offset..]);
    // record_length 0 on a non-'D'/'L' leader is trailing padding => end of records.
    if (leader.record_length == 0 and leader.leader_id != 'D' and leader.leader_id != 'L') return error.EndOfRecords;
    // A non-'D'/'L' id WITH a stored length is a malformed record, not padding — the
    // oracle's parseDataRecord errors on id != 'D' (parser.go:162); reject it (DDR 'L' /
    // DR 'D' both pass). Placed after the padding sentinel so zero-fill still ends cleanly.
    if (leader.leader_id != 'D' and leader.leader_id != 'L') return error.BadLeader;
    // The directory occupies [24, field_area_start) regardless of record_length, so
    // parse it first, then recover a "length not stored" (==0) record's true length.
    if (leader.field_area_start < 24 or leader.field_area_start > bytes.len - offset) return error.BadRecordLength;
    const entries = try parseDirectory(a, leader, bytes[offset .. offset + leader.field_area_start]);
    if (leader.record_length == 0) leader.record_length = std.math.add(usize, leader.field_area_start, fieldAreaSizeFromDirectory(entries)) catch return error.BadRecordLength;
    // A stored length shorter than the directory makes the field-area slice
    // below start past the end of the record. `validateRecord` already rejects
    // this. field_area_start >= 24 is established above.
    if (leader.record_length < leader.field_area_start or leader.record_length > bytes.len - offset) return error.BadRecordLength;
    const rec_bytes = bytes[offset .. offset + leader.record_length];
    const field_area = rec_bytes[leader.field_area_start..];
    const fields = try parseFields(a, entries, field_area);
    return .{ .rec = .{ .leader = leader, .entries = entries, .fields = fields }, .next = offset + leader.record_length };
}

/// Parse the DDR's data descriptive fields. In ISO 8211 each data field is
/// described by its OWN DDR entry (keyed by the real tag, e.g. "DSID","FRID").
/// A descriptive field's content is:
///   <field-control-length controls> <name> UT <array-descriptor> UT <format-controls>
/// where the array descriptor carries the '!'-joined subfield labels.
fn parseFieldControls(a: Allocator, ddr: Record, field_control_length: usize) ![]FieldControl {
    var list = std.ArrayList(FieldControl).empty;
    for (ddr.fields) |f| {
        if (std.mem.eql(u8, f.tag, "0000")) continue; // field control field
        if (f.data.len < 2) continue;
        const struct_code: u8 = if (f.data[0] >= '0' and f.data[0] <= '9') f.data[0] - '0' else 0;
        const type_code: u8 = if (f.data[1] >= '0' and f.data[1] <= '9') f.data[1] - '0' else 0;
        // Skip the fixed field-control bytes, then split name / array-desc / format.
        const rest = if (f.data.len > field_control_length) f.data[field_control_length..] else f.data[0..0];
        var it = std.mem.splitScalar(u8, rest, UT);
        const name = it.next() orelse "";
        _ = it.next(); // array descriptor (subfield labels) — unused; s57.zig uses the fixed schema
        const fmt = it.next() orelse "";
        try list.append(a, .{
            .tag = f.tag,
            .struct_code = struct_code,
            .type_code = type_code,
            .name = name,
            .format_controls = fmt,
            .subfields = try parseSubfields(a, fmt),
        });
    }
    return list.items;
}

/// Parse format controls like "(A,I(4),B(40))" into subfield defs. ISO 8211 allows
/// nested parenthesized groups with an optional leading repeat count — e.g. UKHO's
/// "(b11,b14,7A,A(8),3A,(b11))" and "(b11,(3b24))" — where the group's formats repeat
/// `repeat` times. (These defs are informational: s57/s101 decode records by their
/// fixed schema, so the value here is that a legal DDR parses; a group must NOT be
/// mistaken for a `(width)` and fed to the integer parser — SHOM cells lack nesting,
/// UKHO cells have it.)
pub fn parseSubfields(a: Allocator, fmt_in: []const u8) ![]SubfieldDef {
    var list = std.ArrayList(SubfieldDef).empty;
    var fmt = std.mem.trim(u8, fmt_in, " ");
    if (fmt.len == 0) return list.items;
    if (fmt[0] == '(') fmt = fmt[1..];
    if (fmt.len > 0 and fmt[fmt.len - 1] == ')') fmt = fmt[0 .. fmt.len - 1];
    var budget: usize = MAX_FMT_STEPS;
    try parseFmtList(a, &list, fmt, 0, &budget);
    return list.items;
}

/// The deepest nesting of groups in a format control. Real DDRs nest one or
/// two levels.
const MAX_FMT_DEPTH = 8;
/// The most subfield definitions that one format control expands to.
const MAX_SUBFIELDS = 4096;
/// The most steps (one per expanded group or subfield) of one expansion. It
/// bounds the work of repeated empty groups, which add no subfield.
const MAX_FMT_STEPS = 65536;

/// Parse one comma-separated format list into `list`, recursing into parenthesized
/// groups. Each recursion consumes a shorter (parens-stripped) slice, so it
/// terminates. `depth` is the nesting level, and `budget` counts the steps that
/// are left; a format past either limit, or past MAX_SUBFIELDS, is an error.
fn parseFmtList(a: Allocator, list: *std.ArrayList(SubfieldDef), fmt: []const u8, depth: usize, budget: *usize) !void {
    if (depth > MAX_FMT_DEPTH) return error.FormatTooDeep;
    var i: usize = 0;
    while (i < fmt.len) {
        // optional leading repeat count, e.g. "2A(3)", "3I", "2(A,I)"
        var repeat: usize = 1;
        const rstart = i;
        while (i < fmt.len and fmt[i] >= '0' and fmt[i] <= '9') i += 1;
        if (i > rstart) repeat = asciiInt(fmt[rstart..i]) catch return error.FormatTooLarge;
        if (repeat > MAX_SUBFIELDS) return error.FormatTooLarge;
        if (i >= fmt.len) break;

        if (fmt[i] == '(') {
            // A nested group: find its balanced ')' and expand its contents `repeat` times.
            const gstart = i + 1;
            var open: usize = 1;
            var j = gstart;
            while (j < fmt.len and open > 0) : (j += 1) {
                if (fmt[j] == '(') open += 1 else if (fmt[j] == ')') open -= 1;
            }
            const inner = fmt[gstart .. j - @intFromBool(open == 0)]; // drop the closing ')'
            var k: usize = 0;
            while (k < repeat) : (k += 1) {
                try step(budget);
                try parseFmtList(a, list, inner, depth + 1, budget);
            }
            i = j;
        } else {
            const ftype = fmt[i];
            i += 1;
            var width: usize = 0;
            var signed = false;
            if (ftype == 'b' and i + 1 < fmt.len and isDigit(fmt[i]) and isDigit(fmt[i + 1])) {
                // Binary form: `b` then one digit for the kind (1 unsigned,
                // 2 signed) and one digit for the width in bytes. "b14" is an
                // unsigned 4-byte integer, not `b` with a repeat count of 14.
                const kind = fmt[i];
                const w = fmt[i + 1] - '0';
                if ((kind != '1' and kind != '2') or (w != 1 and w != 2 and w != 4 and w != 8)) return error.BadBinaryFormat;
                signed = kind == '2';
                width = w;
                i += 2;
            } else if (i < fmt.len and fmt[i] == '(') {
                i += 1;
                const wstart = i;
                while (i < fmt.len and fmt[i] != ')') i += 1;
                // Tolerant: a width is informational and unused; a mis-aligned scan
                // over binary notation ("b24") must not abort the whole DDR parse.
                width = asciiInt(fmt[wstart..i]) catch 0;
                if (i < fmt.len) i += 1; // skip ')'
            }
            var k: usize = 0;
            while (k < repeat) : (k += 1) {
                try step(budget);
                if (list.items.len >= MAX_SUBFIELDS) return error.FormatTooLarge;
                try list.append(a, .{ .format_type = ftype, .width = width, .signed = signed });
            }
        }
        if (i < fmt.len and fmt[i] == ',') i += 1;
    }
}

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

fn step(budget: *usize) !void {
    if (budget.* == 0) return error.FormatTooLarge;
    budget.* -= 1;
}

// ---- allocation-free lazy reader ---------------------------------------
// A streaming view over the same records `parse` builds, but WITHOUT an arena:
// nothing is allocated, and each field is resolved on demand straight out of
// the input bytes. Use it for the peek / ENC_ROOT-index path, where only a
// field or two per cell is read and a full parse (+ its arena) is pure waste.
// Semantics match the eager path: the same leader validation, the same
// "length not stored" (record_length==0) recovery, FT-stripped field data, and
// last-match-wins on a duplicate tag. It is tolerant of a malformed directory
// entry (returns what it has) rather than failing the whole record -- which is
// exactly what a best-effort peek wants. Portable Zig: no target-specific code,
// so it runs the same on native and wasm.

/// Directory extent (max position+length) of a record, allocation-free -- the
/// raw-bytes twin of `fieldAreaSizeFromDirectory`, for the length==0 recovery.
fn directoryExtent(rec: []const u8, leader: Leader) usize {
    const entry_len = @as(usize, leader.size_of_field_tag) + leader.size_of_field_length + leader.size_of_field_position;
    const dir_end = leader.field_area_start;
    var pos: usize = 24;
    var extent: usize = 0;
    while (pos + entry_len <= dir_end) : (pos += entry_len) {
        if (rec[pos] == FT) break;
        var o = pos + leader.size_of_field_tag;
        const length = asciiInt(rec[o .. o + leader.size_of_field_length]) catch break;
        o += leader.size_of_field_length;
        const position = asciiInt(rec[o .. o + leader.size_of_field_position]) catch break;
        extent = @max(extent, endOf(position, length));
    }
    return extent;
}

/// One record, viewed in place. `field` walks the directory each call; that is
/// cheaper than allocating an entries+fields model when only a few tags are read.
pub const RecordView = struct {
    base: []const u8, // the record's bytes, base[0..record_length]
    leader: Leader,

    /// The first directory entry's tag — the record discriminator (e.g. "FRID"
    /// vs "VRID") — or null for an empty directory. The lazy, allocation-free
    /// twin of the eager `rec.fields[0].tag`.
    pub fn firstTag(self: RecordView) ?[]const u8 {
        const L = self.leader;
        const entry_len = @as(usize, L.size_of_field_tag) + L.size_of_field_length + L.size_of_field_position;
        // `iterate` admits a record whose stored length is shorter than its
        // directory, so base can be 24 bytes while field_area_start is larger.
        // `field` and `FieldIterator.next` already guard this.
        if (24 + entry_len > L.field_area_start or L.field_area_start > self.base.len) return null;
        if (self.base[24] == FT) return null;
        return self.base[24 .. 24 + L.size_of_field_tag];
    }

    /// Walk the record's fields in directory order, allocation-free — the lazy
    /// twin of the eager `rec.fields` slice (same FT-stripped data). Tolerant
    /// like `field`: a malformed directory entry ends the walk, an
    /// out-of-bounds one is skipped.
    pub const FieldIterator = struct {
        view: RecordView,
        pos: usize = 24,

        pub fn next(self: *FieldIterator) ?Field {
            const L = self.view.leader;
            const base = self.view.base;
            const entry_len = @as(usize, L.size_of_field_tag) + L.size_of_field_length + L.size_of_field_position;
            const dir_end = L.field_area_start;
            if (dir_end <= 24 or dir_end > base.len) return null;
            const field_area = base[dir_end..];
            while (self.pos + entry_len <= dir_end) {
                const pos = self.pos;
                self.pos += entry_len;
                if (base[pos] == FT) return null; // directory terminator
                const tag = base[pos .. pos + L.size_of_field_tag];
                var o = pos + L.size_of_field_tag;
                const length = asciiInt(base[o .. o + L.size_of_field_length]) catch return null;
                o += L.size_of_field_length;
                const position = asciiInt(base[o .. o + L.size_of_field_position]) catch return null;
                if (!inside(position, length, field_area.len)) continue;
                var data = field_area[position .. position + length];
                if (data.len > 0 and data[data.len - 1] == FT) data = data[0 .. data.len - 1];
                return .{ .tag = tag, .data = data };
            }
            return null;
        }
    };

    pub fn fields(self: RecordView) FieldIterator {
        return .{ .view = self };
    }

    pub fn field(self: RecordView, tag: []const u8) ?[]const u8 {
        const L = self.leader;
        if (tag.len != L.size_of_field_tag) return null;
        const entry_len = @as(usize, L.size_of_field_tag) + L.size_of_field_length + L.size_of_field_position;
        const dir_end = L.field_area_start;
        if (dir_end <= 24 or dir_end > self.base.len) return null;
        const field_area = self.base[L.field_area_start..];
        var result: ?[]const u8 = null;
        var pos: usize = 24;
        while (pos + entry_len <= dir_end) : (pos += entry_len) {
            if (self.base[pos] == FT) break; // directory terminator
            const etag = self.base[pos .. pos + L.size_of_field_tag];
            var o = pos + L.size_of_field_tag;
            const length = asciiInt(self.base[o .. o + L.size_of_field_length]) catch return result;
            o += L.size_of_field_length;
            const position = asciiInt(self.base[o .. o + L.size_of_field_position]) catch return result;
            if (std.mem.eql(u8, etag, tag) and inside(position, length, field_area.len)) {
                var data = field_area[position .. position + length];
                if (data.len > 0 and data[data.len - 1] == FT) data = data[0 .. data.len - 1];
                result = data; // last match wins
            }
        }
        return result;
    }
};

/// Iterate the records of an ISO 8211 file with no allocation. `next` returns
/// null at the trailing zero-fill padding (clean end of records) or on the first
/// malformed leader.
pub const RecordIterator = struct {
    bytes: []const u8,
    off: usize = 0,

    pub fn next(self: *RecordIterator) ?RecordView {
        if (self.bytes.len - self.off < 24) return null;
        const rest = self.bytes[self.off..];
        var leader = Leader.parse(rest) catch return null;
        if (leader.leader_id != 'D' and leader.leader_id != 'L') return null; // padding / malformed
        if (leader.field_area_start < 24 or leader.field_area_start > rest.len) return null;
        if (leader.record_length == 0)
            leader.record_length = std.math.add(usize, leader.field_area_start, directoryExtent(rest, leader)) catch return null;
        if (leader.record_length < 24 or leader.record_length > rest.len) return null;
        const base = rest[0..leader.record_length];
        self.off += leader.record_length;
        return .{ .base = base, .leader = leader };
    }
};

/// Start an allocation-free record iteration over an ISO 8211 file's bytes.
pub fn iterate(bytes: []const u8) RecordIterator {
    return .{ .bytes = bytes };
}

/// Caller-owned output buffer for `StrictIterator.nextFields`: the record's
/// fields (tag + FT-stripped data), collected during the SAME directory walk
/// that validates the record — a hot caller reading several tags per record
/// pays for one ascii directory parse instead of one per tag. `truncated` is
/// set when the record has more than `cap` fields (never on real S-57 data);
/// the buffer then holds the first `cap` and the caller must fall back to
/// `RecordView.fields()` for exact semantics.
pub const FieldBuf = struct {
    pub const cap = 64;
    entries: [cap]Field = undefined,
    len: usize = 0,
    truncated: bool = false,
};

/// Validate + view one record, allocation-free — the raw-bytes twin of
/// `parseRecord`, with its exact error surface: the same leader checks, the
/// EndOfRecords padding sentinel, a terminated directory with numeric entries
/// (`parseDirectory`), the length==0 recovery, and every entry's field-area
/// bounds (`parseFields` checks position+length per entry; the max entry end
/// covers them all). One added guard: a stored record_length shorter than the
/// directory is rejected here (the eager path would trip a bounds panic).
/// With `fields_out`, the walk also collects the record's fields (see FieldBuf).
fn validateRecord(bytes: []const u8, offset: usize, fields_out: ?*FieldBuf) !struct { view: RecordView, next: usize } {
    var leader = try Leader.parse(bytes[offset..]);
    // record_length 0 on a non-'D'/'L' leader is trailing padding => end of records.
    if (leader.record_length == 0 and leader.leader_id != 'D' and leader.leader_id != 'L') return error.EndOfRecords;
    if (leader.leader_id != 'D' and leader.leader_id != 'L') return error.BadLeader;
    if (leader.field_area_start < 24 or leader.field_area_start > bytes.len - offset) return error.BadRecordLength;
    const dir = bytes[offset .. offset + leader.field_area_start];
    const entry_len = @as(usize, leader.size_of_field_tag) + leader.size_of_field_length + leader.size_of_field_position;
    const dir_end = leader.field_area_start;
    if (dir_end <= 24 or dir[dir_end - 1] != FT) return error.MissingFieldTerminator;
    var dirents: [FieldBuf.cap]DirectoryEntry = undefined;
    var nent: usize = 0;
    var truncated = false;
    var extent: usize = 0;
    var pos: usize = 24;
    while (pos + entry_len <= dir_end) : (pos += entry_len) {
        if (dir[pos] == FT) break; // directory terminator
        const tag = dir[pos .. pos + leader.size_of_field_tag];
        var o = pos + leader.size_of_field_tag;
        const length = try shortNumber(dir[o .. o + leader.size_of_field_length]);
        o += leader.size_of_field_length;
        const position = try shortNumber(dir[o .. o + leader.size_of_field_position]);
        extent = @max(extent, endOf(position, length));
        if (fields_out != null) {
            if (nent < FieldBuf.cap) {
                dirents[nent] = .{ .tag = tag, .length = length, .position = position };
                nent += 1;
            } else truncated = true;
        }
    }
    if (leader.record_length == 0) leader.record_length = std.math.add(usize, leader.field_area_start, extent) catch return error.BadRecordLength;
    if (leader.record_length < leader.field_area_start or leader.record_length > bytes.len - offset) return error.BadRecordLength;
    if (extent > leader.record_length - leader.field_area_start) return error.FieldOutOfBounds;
    if (fields_out) |fb| {
        // Materialize the field slices now that the record length (and with it
        // the field area) is resolved; the extent check above already proved
        // every entry in bounds. Same FT strip as parseFields/RecordView.field.
        fb.len = nent;
        fb.truncated = truncated;
        const field_area = bytes[offset + leader.field_area_start .. offset + leader.record_length];
        for (dirents[0..nent], fb.entries[0..nent]) |e, *out| {
            var data = field_area[e.position .. e.position + e.length];
            if (data.len > 0 and data[data.len - 1] == FT) data = data[0 .. data.len - 1];
            out.* = .{ .tag = e.tag, .data = data };
        }
    }
    return .{ .view = .{ .base = bytes[offset..][0..leader.record_length], .leader = leader }, .next = offset + leader.record_length };
}

/// Strict record walk: the same allocation-free `RecordView`s as `iterate`, but
/// with the EAGER `parse` error surface — `next` returns null only at a clean
/// end of records (the padding sentinel, or fewer than 24 bytes left), and
/// errors on any input `parse` would reject, so an eager call site can go lazy
/// without changing which files are accepted. Callers replicate `parse`'s DDR
/// check themselves (first record must exist and be leader id 'L' => NotADDR),
/// or use `validate` for the whole file at once.
pub const StrictIterator = struct {
    bytes: []const u8,
    off: usize = 0,

    pub fn next(self: *StrictIterator) !?RecordView {
        // `parse` reads offset 0 unconditionally (a short or padding-only file
        // errors there, not a clean end); after that, <24 remaining bytes or
        // the padding sentinel end the walk.
        if (self.off != 0 and self.off + 24 > self.bytes.len) return null;
        const r = validateRecord(self.bytes, self.off, null) catch |e| {
            if (e == error.EndOfRecords and self.off != 0) return null;
            return e;
        };
        self.off = r.next;
        return r.view;
    }

    /// `next`, but also collecting the record's fields into `buf` during the
    /// validating walk — for hot callers that read several tags per record.
    /// Check `buf.truncated` (see FieldBuf) before trusting the collection.
    pub fn nextFields(self: *StrictIterator, buf: *FieldBuf) !?RecordView {
        if (self.off != 0 and self.off + 24 > self.bytes.len) return null;
        const r = validateRecord(self.bytes, self.off, buf) catch |e| {
            if (e == error.EndOfRecords and self.off != 0) return null;
            return e;
        };
        self.off = r.next;
        return r.view;
    }
};

/// Start a strict (eager-error-surface) allocation-free record iteration.
pub fn iterateStrict(bytes: []const u8) StrictIterator {
    return .{ .bytes = bytes };
}

/// Accept or reject a whole file by the eager parser's rules — the same leader,
/// directory, and field-extent checks as `parse`, including first-record-is-DDR
/// — without allocating. A file that validates iterates cleanly through
/// `StrictIterator` (and `iterate`), so a caller can pre-validate once and then
/// decode with the tolerant walk.
pub fn validate(bytes: []const u8) !void {
    var it = iterateStrict(bytes);
    const first = (try it.next()) orelse return error.NotADDR;
    if (first.leader.leader_id != 'L') return error.NotADDR;
    while (try it.next()) |_| {}
}

/// Parse a whole ISO 8211 file from in-memory bytes (borrowed; keep alive).
pub fn parse(gpa: Allocator, bytes: []const u8) !File {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();

    const first = try parseRecord(a, bytes, 0);
    if (first.rec.leader.leader_id != 'L') return error.NotADDR;
    const field_controls = try parseFieldControls(a, first.rec, first.rec.leader.field_control_length);

    var records = std.ArrayList(Record).empty;
    var off = first.next;
    while (off + 24 <= bytes.len) {
        // Oracle Parse loop (parser.go:88-97): a data-record parse error fails the WHOLE
        // file (`return nil, err`); only a clean end-of-records breaks. `catch break`
        // swallowed every error and kept the partial result — a malformed record left a
        // truncated-but-accepted cell instead of being dropped. Match: break on the
        // EndOfRecords padding sentinel (== Go io.EOF), propagate any genuine error so the
        // chart.zig catch-return drops the whole cell, like the oracle's per-cell skip.
        const r = parseRecord(a, bytes, off) catch |e| {
            if (e == error.EndOfRecords) break;
            return e;
        };
        try records.append(a, r.rec);
        off = r.next;
    }
    return .{ .ddr = first.rec, .field_controls = field_controls, .records = records.items, .arena = arena };
}

// ---- tests --------------------------------------------------------------

test "record_length==0 (length not stored) recovers size from the directory" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 24-byte leader with record length "00000" (not stored), field_area_start 34,
    // tag/len/pos sizes 4/3/2; one directory entry (tag TEST, len 5, pos 0) + FT;
    // then the 5-byte field area "DATA"+FT. True length must resolve to 39.
    const rec = "00000" ++ "3D 1 " ++ "00" ++ "00034" ++ "   " ++ "32 4" ++
        "TEST00500" ++ "\x1e" ++ "DATA\x1e";
    try std.testing.expectEqual(@as(usize, 39), rec.len);
    const r = try parseRecord(a, rec, 0);
    try std.testing.expectEqual(@as(usize, 39), r.rec.leader.record_length); // recovered, not 0
    try std.testing.expectEqual(@as(usize, 39), r.next);
    try std.testing.expectEqualSlices(u8, "DATA", r.rec.field("TEST").?);
    // A length-0 leader that parses but is NOT a 'D'/'L' record is trailing
    // padding -> end of records (mirrors Go's buf[6]!='D'&&!='L' io.EOF).
    const pad = "00000" ++ "     " ++ "00" ++ "00024" ++ "   " ++ "11 1"; // id byte (pos 6) = ' '
    try std.testing.expectEqual(@as(usize, 24), pad.len);
    try std.testing.expectError(error.EndOfRecords, parseRecord(a, pad, 0));
}

test "a record whose stored length is shorter than its directory is refused" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // field_area_start says the directory runs to byte 100. record_length says
    // the record is 24 bytes, so the field area starts past the end of the
    // record. The eager path refuses it. The tolerant path admits it and still
    // reads within 24 bytes.
    var buf: [100]u8 = undefined;
    @memset(&buf, ' ');
    @memcpy(buf[0..5], "00024"); // record_length
    buf[5] = '3';
    buf[6] = 'D';
    buf[8] = '1';
    buf[10] = '0';
    buf[11] = '9';
    @memcpy(buf[12..17], "00100"); // field_area_start
    buf[20] = '3'; // size_of_field_length
    buf[21] = '4'; // size_of_field_position
    buf[23] = '4'; // size_of_field_tag
    buf[22] = '0';
    buf[24] = FT; // empty directory
    buf[99] = FT; // directory terminator

    try std.testing.expectError(error.BadRecordLength, parseRecord(a, &buf, 0));
    try std.testing.expectError(error.BadRecordLength, validate(&buf));

    var it = iterate(&buf);
    const rec = it.next().?;
    try std.testing.expectEqual(@as(usize, 24), rec.base.len);
    try std.testing.expect(rec.firstTag() == null);
    try std.testing.expect(rec.field("DSID") == null);
}

test "subfield format control parsing" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const s = try parseSubfields(a, "(A,I(4),B(40))");
    try std.testing.expectEqual(@as(usize, 3), s.len);
    try std.testing.expectEqual(@as(u8, 'A'), s[0].format_type);
    try std.testing.expectEqual(@as(usize, 0), s[0].width);
    try std.testing.expectEqual(@as(u8, 'I'), s[1].format_type);
    try std.testing.expectEqual(@as(usize, 4), s[1].width);
    try std.testing.expectEqual(@as(usize, 40), s[2].width);

    // repeat count expands.
    const r = try parseSubfields(a, "(2A(2),I)");
    try std.testing.expectEqual(@as(usize, 3), r.len);
    try std.testing.expectEqual(@as(u8, 'A'), r[0].format_type);
    try std.testing.expectEqual(@as(u8, 'A'), r[1].format_type);
    try std.testing.expectEqual(@as(u8, 'I'), r[2].format_type);
}

test "parse a synthesized minimal ISO 8211 file" {
    const a = std.testing.allocator;

    // Build a tiny DDR + one DR by hand. The DDR describes field "TEST" via its
    // OWN entry (S-57 convention): 9 field-control bytes, then
    // name UT array-descriptor UT format-controls.
    var buf = std.ArrayList(u8).empty;
    defer buf.deinit(a);

    const fc_data = "0000;&   "; // field control field (0000) content, 9 bytes
    // "00" struct/type codes + 7 pad = 9 control bytes, then name/desc/format.
    const test_def = "000000000Test field" ++ [_]u8{UT} ++ "" ++ [_]u8{UT} ++ "(A)";

    try writeRecord(a, &buf, 'L', &.{
        .{ .tag = "0000", .data = fc_data },
        .{ .tag = "TEST", .data = test_def },
    });
    try writeRecord(a, &buf, 'D', &.{
        .{ .tag = "TEST", .data = "HELLO" },
    });

    var file = try parse(a, buf.items);
    defer file.deinit();

    try std.testing.expectEqual(@as(u8, 'L'), file.ddr.leader.leader_id);
    try std.testing.expectEqual(@as(usize, 1), file.records.len);
    try std.testing.expectEqualStrings("HELLO", file.records[0].field("TEST").?);

    const fc = file.fieldControl("TEST").?;
    try std.testing.expectEqualStrings("Test field", fc.name);
    try std.testing.expectEqual(@as(usize, 1), fc.subfields.len);
    try std.testing.expectEqual(@as(u8, 'A'), fc.subfields[0].format_type);
}

/// A small file: a DDR that gives field TEST the format control `fmt`, and
/// one data record with TEST = "HELLO". Test inputs only.
fn testFile(a: Allocator, fmt: []const u8) ![]u8 {
    var buf = std.ArrayList(u8).empty;
    errdefer buf.deinit(a);
    var def = std.ArrayList(u8).empty;
    defer def.deinit(a);
    try def.appendSlice(a, "000000000Test field" ++ [_]u8{UT} ++ [_]u8{UT});
    try def.appendSlice(a, fmt);
    try writeRecord(a, &buf, 'L', &.{
        .{ .tag = "0000", .data = "0000;&   " },
        .{ .tag = "TEST", .data = def.items },
    });
    try writeRecord(a, &buf, 'D', &.{.{ .tag = "TEST", .data = "HELLO" }});
    return buf.toOwnedSlice(a);
}

test "asciiInt refuses a number that does not fit in usize" {
    try std.testing.expectError(error.BadAsciiInt, asciiInt("99999999999999999999999999"));
    try std.testing.expectEqual(@as(usize, 123), try asciiInt(" 123"));
}

test "a deeply nested format control is refused" {
    const a = std.testing.allocator;
    var fmt = std.ArrayList(u8).empty;
    defer fmt.deinit(a);
    try fmt.appendNTimes(a, '(', 10_000);
    try fmt.append(a, 'A');
    try fmt.appendNTimes(a, ')', 10_000);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    try std.testing.expectError(error.FormatTooDeep, parseSubfields(arena.allocator(), fmt.items));
    // The test file has 3-digit field lengths, so its format has 100 levels.
    const bytes = try testFile(a, fmt.items[10_000 - 100 .. 10_000 + 101]);
    defer a.free(bytes);
    try std.testing.expectError(error.FormatTooDeep, parse(a, bytes));
    // Two levels, as real DDRs have, still parse.
    const ok = try parseSubfields(arena.allocator(), "(A,(2(A,I)))");
    try std.testing.expectEqual(@as(usize, 5), ok.len);
}

test "a huge repeat count in a format control is refused" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{
        "(999999999A)",
        "(999999999(A))",
        "(99999999999999999999999999A)",
        "(4000(4000(A)))",
        "(4000(4000(4000(4000()))))",
    }) |fmt| {
        try std.testing.expectError(error.FormatTooLarge, parseSubfields(a, fmt));
    }
    try std.testing.expectEqual(@as(usize, 4096), (try parseSubfields(a, "(4096A)")).len);
}

test "a directory entry past the end of the record is refused" {
    const a = std.testing.allocator;
    const good = try testFile(a, "(A)");
    defer a.free(good);
    const ddr_len = try asciiInt(good[0..5]);
    const bad = try a.dupe(u8, good);
    defer a.free(bad);
    // The position of the one entry of the data record: past the field area.
    @memcpy(bad[ddr_len + 24 + 4 + 3 ..][0..4], "9999");
    try std.testing.expectError(error.FieldOutOfBounds, parse(a, bad));
    try std.testing.expectError(error.FieldOutOfBounds, validate(bad));
    var it = iterate(bad);
    _ = it.next().?;
    try std.testing.expect(it.next().?.field("TEST") == null);
    // The same with a length that the leader says is not stored.
    @memcpy(bad[ddr_len..][0..5], "00000");
    try std.testing.expectError(error.BadRecordLength, parse(a, bad));
}

test "a leader with 9-digit directory fields cannot overflow the checks" {
    var buf: [24 + 4 + 9 + 9 + 1 + 2]u8 = undefined;
    @memset(&buf, ' ');
    @memcpy(buf[0..5], "00000");
    buf[5] = '3';
    buf[6] = 'D';
    buf[8] = '1';
    @memcpy(buf[10..12], "09");
    @memcpy(buf[12..17], "00047");
    buf[20] = '9';
    buf[21] = '9';
    buf[22] = '0';
    buf[23] = '4';
    @memcpy(buf[24..28], "TEST");
    @memcpy(buf[28..37], "999999999");
    @memcpy(buf[37..46], "999999999");
    buf[46] = FT;
    buf[47] = 'x';
    buf[48] = FT;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.BadRecordLength, parseRecord(arena.allocator(), &buf, 0));
    try std.testing.expectError(error.BadRecordLength, validate(&buf));
    var it = iterate(&buf);
    try std.testing.expect(it.next() == null);
}

test "parse and validate fail cleanly on each truncation and on random byte changes" {
    const a = std.testing.allocator;
    const good = try testFile(a, "(A,I(4),2(b11,A))");
    defer a.free(good);
    const check = struct {
        fn run(gpa: Allocator, bytes: []const u8) void {
            if (parse(gpa, bytes)) |f| {
                var ff = f;
                ff.deinit();
            } else |_| {}
            validate(bytes) catch {};
            var it = iterate(bytes);
            var n: usize = 0;
            while (it.next()) |r| : (n += 1) {
                _ = r.field("TEST");
                var fi = r.fields();
                while (fi.next()) |_| {}
                if (n > 100) break;
            }
        }
    }.run;
    for (0..good.len) |n| check(a, good[0..n]);
    var prng = std.Random.DefaultPrng.init(0x8211_0607);
    const r = prng.random();
    const buf = try a.alloc(u8, good.len);
    defer a.free(buf);
    const digits = "0123456789 ()A,";
    for (0..4000) |_| {
        @memcpy(buf, good);
        const k = r.intRangeAtMost(usize, 1, 4);
        for (0..k) |_| {
            const at = r.uintLessThan(usize, buf.len);
            // Half of the changes write a digit or a format byte, so that the
            // numeric fields and the format control get values that parse.
            buf[at] = if (r.boolean()) digits[r.uintLessThan(usize, digits.len)] else r.int(u8);
        }
        check(a, buf[0..r.uintAtMost(usize, buf.len)]);
    }
}

// Test helper: write a record (leader+directory+field area) with tag size 4,
// length size 3, position size 4 (matching real S-57 entry maps closely enough).
// pub so s57.zig's update-merge tests can synthesize base/update files too.
pub fn writeRecord(a: Allocator, out: *std.ArrayList(u8), leader_id: u8, fields: []const Field) !void {
    const TAGN = 4;
    const LENN = 3;
    const POSN = 4;
    var area = std.ArrayList(u8).empty;
    defer area.deinit(a);
    var dir = std.ArrayList(u8).empty;
    defer dir.deinit(a);
    for (fields) |f| {
        const pos = area.items.len;
        try area.appendSlice(a, f.data);
        try area.append(a, FT);
        const flen = f.data.len + 1;
        var ebuf: [TAGN + LENN + POSN]u8 = undefined;
        @memcpy(ebuf[0..TAGN], f.tag);
        _ = std.fmt.bufPrint(ebuf[TAGN .. TAGN + LENN], "{d:0>3}", .{flen}) catch unreachable;
        _ = std.fmt.bufPrint(ebuf[TAGN + LENN ..], "{d:0>4}", .{pos}) catch unreachable;
        try dir.appendSlice(a, &ebuf);
    }
    try dir.append(a, FT); // directory terminator
    const field_area_start = 24 + dir.items.len;
    const record_length = field_area_start + area.items.len;

    var leader: [24]u8 = undefined;
    @memset(&leader, ' ');
    _ = std.fmt.bufPrint(leader[0..5], "{d:0>5}", .{record_length}) catch unreachable;
    leader[5] = '3';
    leader[6] = leader_id;
    leader[8] = '1';
    leader[10] = '0';
    leader[11] = '9';
    _ = std.fmt.bufPrint(leader[12..17], "{d:0>5}", .{field_area_start}) catch unreachable;
    leader[20] = '0' + LENN;
    leader[21] = '0' + POSN;
    leader[22] = '0';
    leader[23] = '0' + TAGN;

    try out.appendSlice(a, &leader);
    try out.appendSlice(a, dir.items);
    try out.appendSlice(a, area.items);
}

test "lazy iterate/RecordView.field matches the eager parse (allocation-free)" {
    const a = std.testing.allocator;
    var buf = std.ArrayList(u8).empty;
    defer buf.deinit(a);
    try writeRecord(a, &buf, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try writeRecord(a, &buf, 'D', &.{ .{ .tag = "FOO1", .data = "AAA" }, .{ .tag = "BAR2", .data = "HELLO" } });
    try writeRecord(a, &buf, 'D', &.{.{ .tag = "BAR2", .data = "WORLD" }});

    // Lazy view: no allocator; walk records and fields straight out of the bytes.
    var it = iterate(buf.items);
    const ddr = it.next().?;
    try std.testing.expectEqual(@as(u8, 'L'), ddr.leader.leader_id);
    const dr0 = it.next().?;
    try std.testing.expectEqual(@as(u8, 'D'), dr0.leader.leader_id);
    try std.testing.expectEqualStrings("AAA", dr0.field("FOO1").?);
    try std.testing.expectEqualStrings("HELLO", dr0.field("BAR2").?);
    try std.testing.expect(dr0.field("NOPE") == null);
    const dr1 = it.next().?;
    try std.testing.expectEqualStrings("WORLD", dr1.field("BAR2").?);
    try std.testing.expect(it.next() == null); // clean end of records

    // Same fields as the eager path, field-for-field.
    var file = try parse(a, buf.items);
    defer file.deinit();
    try std.testing.expectEqualStrings(file.records[0].field("BAR2").?, dr0.field("BAR2").?);
    try std.testing.expectEqualStrings(file.records[1].field("BAR2").?, dr1.field("BAR2").?);
}

test "strict iterate matches the eager parse's accept/reject behaviour" {
    const a = std.testing.allocator;
    var buf = std.ArrayList(u8).empty;
    defer buf.deinit(a);
    try writeRecord(a, &buf, 'L', &.{.{ .tag = "0000", .data = "0000;&   " }});
    try writeRecord(a, &buf, 'D', &.{ .{ .tag = "FOO1", .data = "AAA" }, .{ .tag = "BAR2", .data = "HELLO" } });
    try writeRecord(a, &buf, 'D', &.{.{ .tag = "BAR2", .data = "WORLD" }});

    // Clean file: same records + fields as the tolerant walk, plus firstTag.
    try validate(buf.items);
    var it = iterateStrict(buf.items);
    const ddr = (try it.next()).?;
    try std.testing.expectEqual(@as(u8, 'L'), ddr.leader.leader_id);
    const dr0 = (try it.next()).?;
    try std.testing.expectEqualStrings("FOO1", dr0.firstTag().?);
    try std.testing.expectEqualStrings("HELLO", dr0.field("BAR2").?);
    const dr1 = (try it.next()).?;
    try std.testing.expectEqualStrings("BAR2", dr1.firstTag().?);
    try std.testing.expect((try it.next()) == null); // clean end of records

    // A corrupted directory entry (non-numeric length) mid-file: the eager parse
    // rejects the whole file; the strict walk must error on that record too.
    var bad = try a.dupe(u8, buf.items);
    defer a.free(bad);
    const last_off = @intFromPtr(dr1.base.ptr) - @intFromPtr(buf.items.ptr);
    bad[last_off + 24 + 4] = 'X'; // clobber its first directory entry's length
    try std.testing.expectError(error.BadAsciiInt, parse(a, bad));
    try std.testing.expectError(error.BadAsciiInt, validate(bad));
    var itb = iterateStrict(bad);
    _ = try itb.next();
    _ = try itb.next();
    try std.testing.expectError(error.BadAsciiInt, itb.next());

    // Padding-only / non-DDR-first input: validate mirrors parse's errors.
    try std.testing.expectError(error.EndOfRecords, validate("00000" ++ "     " ++ "00" ++ "00024" ++ "   " ++ "11 1"));
    try std.testing.expectError(error.NotADDR, validate(buf.items[ddr.base.len..])); // starts at a 'D' record
}

test "parseSubfields reads binary formats as a kind and a width" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Formats from the DDR of a real ENC cell.
    const s = try parseSubfields(a, "(A(2),b11,b12,b14)");
    try std.testing.expectEqual(@as(usize, 4), s.len);
    try std.testing.expectEqual(@as(u8, 'A'), s[0].format_type);
    try std.testing.expectEqual(@as(usize, 2), s[0].width);
    const widths = [_]usize{ 1, 2, 4 };
    for (s[1..], widths) |d, w| {
        try std.testing.expectEqual(@as(u8, 'b'), d.format_type);
        try std.testing.expectEqual(w, d.width);
        try std.testing.expect(!d.signed);
    }
    const sg = try parseSubfields(a, "(b21,b22,b24)");
    try std.testing.expectEqual(@as(usize, 3), sg.len);
    for (sg, widths) |d, w| {
        try std.testing.expectEqual(w, d.width);
        try std.testing.expect(d.signed);
    }
    // A leading repeat count still repeats: "2b24" is two signed 4-byte values.
    const r = try parseSubfields(a, "(3b11,8b14)");
    try std.testing.expectEqual(@as(usize, 11), r.len);
    try std.testing.expectEqual(@as(usize, 1), r[2].width);
    try std.testing.expectEqual(@as(usize, 4), r[3].width);
    const r2 = try parseSubfields(a, "(B(40),2b24)");
    try std.testing.expectEqual(@as(usize, 3), r2.len);
    try std.testing.expectEqual(@as(usize, 40), r2[0].width);
    try std.testing.expect(r2[2].signed);
    // A binary kind or width outside the standard is an error.
    try std.testing.expectError(error.BadBinaryFormat, parseSubfields(a, "(b31)"));
    try std.testing.expectError(error.BadBinaryFormat, parseSubfields(a, "(b13)"));
}
