//! ISO/IEC 8211 writer: the inverse of the reader in iso8211.zig.
//!
//! A file is one Data Descriptive Record (DDR) and then Data Records (DR).
//! The DDR gives each field its tag, its structure and type codes, its name,
//! its subfield labels, and its format controls. A DR holds the field bytes.
//! `Field.encode` makes the field bytes from typed values and the format
//! controls, and `decode` reads them back.
//!
//! The writer sizes the directory entries of each record to fit: the length
//! and position digits are the fewest that hold the largest value.

const std = @import("std");
const Allocator = std.mem.Allocator;
const reader = @import("iso8211.zig");

pub const FT = reader.FT;
pub const UT = reader.UT;

/// One field definition of the DDR.
pub const FieldDef = struct {
    tag: []const u8,
    /// 0 elementary, 1 vector, 2 array.
    struct_code: u8 = 1,
    /// 0 character, 1 implicit point, 5 binary, 6 mixed.
    type_code: u8 = 6,
    name: []const u8,
    /// The subfield labels joined by '!'. A leading '*' marks a field whose
    /// subfields repeat.
    labels: []const u8 = "",
    /// The format controls, for example "(b11,b14,A)".
    formats: []const u8 = "",
};

/// One subfield value. `int` goes into a binary or an ASCII number subfield,
/// `text` into an A subfield, and `bytes` into a B subfield.
pub const Value = union(enum) {
    int: i64,
    float: f64,
    text: []const u8,
    bytes: []const u8,
};

/// Write the DDR. `title` is the file title in the 0000 field.
pub fn writeDdr(a: Allocator, out: *std.ArrayList(u8), title: []const u8, defs: []const FieldDef) !void {
    var fields = std.ArrayList(reader.Field).empty;
    defer fields.deinit(a);
    var bodies = std.ArrayList([]u8).empty;
    defer {
        for (bodies.items) |b| a.free(b);
        bodies.deinit(a);
    }
    const head = try std.fmt.allocPrint(a, "0000;&   {s}", .{title});
    try bodies.append(a, head);
    try fields.append(a, .{ .tag = "0000", .data = head });
    for (defs) |d| {
        if (d.tag.len != 4) return error.BadTag;
        const body = try std.fmt.allocPrint(a, "{d}{d}00;&   {s}{c}{s}{c}{s}", .{
            d.struct_code, d.type_code, d.name, UT, d.labels, UT, d.formats,
        });
        try bodies.append(a, body);
        try fields.append(a, .{ .tag = d.tag, .data = body });
    }
    try writeRecord(a, out, .ddr, fields.items);
}

/// Write one DR.
pub fn writeDr(a: Allocator, out: *std.ArrayList(u8), fields: []const reader.Field) !void {
    try writeRecord(a, out, .dr, fields);
}

const Kind = enum { ddr, dr };

fn digits(n: usize) u8 {
    var d: u8 = 1;
    var v = n;
    while (v >= 10) : (v /= 10) d += 1;
    return d;
}

fn writeRecord(a: Allocator, out: *std.ArrayList(u8), kind: Kind, fields: []const reader.Field) !void {
    // The field area: each field and its terminator.
    var total: usize = 0;
    var longest: usize = 0;
    for (fields) |f| {
        if (f.tag.len != 4) return error.BadTag;
        const n = f.data.len + 1;
        longest = @max(longest, n);
        total += n;
    }
    const len_n = digits(longest);
    const pos_n = digits(if (total == 0) 0 else total - 1);
    if (len_n > 9 or pos_n > 9) return error.RecordTooLarge;
    const entry = 4 + @as(usize, len_n) + pos_n;
    const field_area_start = 24 + entry * fields.len + 1;
    const record_length = field_area_start + total;
    if (record_length > 99_999) return error.RecordTooLarge;

    var leader: [24]u8 = undefined;
    @memset(&leader, ' ');
    _ = std.fmt.bufPrint(leader[0..5], "{d:0>5}", .{record_length}) catch unreachable;
    switch (kind) {
        .ddr => {
            leader[5] = '3'; // interchange level
            leader[6] = 'L';
            leader[7] = 'E'; // inline code extension
            leader[8] = '1'; // version
            leader[10] = '0'; // field control length
            leader[11] = '9';
            @memcpy(leader[17..20], " ! ");
        },
        .dr => leader[6] = 'D',
    }
    _ = std.fmt.bufPrint(leader[12..17], "{d:0>5}", .{field_area_start}) catch unreachable;
    leader[20] = '0' + len_n;
    leader[21] = '0' + pos_n;
    leader[22] = '0';
    leader[23] = '4';

    try out.ensureUnusedCapacity(a, record_length);
    out.appendSliceAssumeCapacity(&leader);
    var pos: usize = 0;
    for (fields) |f| {
        out.appendSliceAssumeCapacity(f.tag);
        appendNumber(out, f.data.len + 1, len_n);
        appendNumber(out, pos, pos_n);
        pos += f.data.len + 1;
    }
    out.appendAssumeCapacity(FT);
    for (fields) |f| {
        out.appendSliceAssumeCapacity(f.data);
        out.appendAssumeCapacity(FT);
    }
}

fn appendNumber(out: *std.ArrayList(u8), v: usize, width: u8) void {
    var buf: [9]u8 = undefined;
    var x = v;
    var i: usize = width;
    while (i > 0) {
        i -= 1;
        buf[i] = '0' + @as(u8, @intCast(x % 10));
        x /= 10;
    }
    out.appendSliceAssumeCapacity(buf[0..width]);
}

/// Encode one field from its format controls and its values. For a field
/// whose subfields repeat, give the values of each repeat in order: the
/// count of values is a whole multiple of the count of subfields.
pub fn encode(a: Allocator, formats: []const u8, values: []const Value) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const defs = try reader.parseSubfields(arena.allocator(), formats);
    if (defs.len == 0) return error.NoSubfields;
    if (values.len == 0 or values.len % defs.len != 0) return error.ValueCount;
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(a);
    for (values, 0..) |v, i| try encodeOne(a, &out, defs[i % defs.len], v);
    return out.toOwnedSlice(a);
}

fn encodeOne(a: Allocator, out: *std.ArrayList(u8), d: reader.SubfieldDef, v: Value) !void {
    switch (d.format_type) {
        'b' => {
            const n: i64 = switch (v) {
                .int => |x| x,
                else => return error.ValueType,
            };
            var buf: [8]u8 = undefined;
            if (d.signed) {
                const lo = -(@as(i128, 1) << @intCast(d.width * 8 - 1));
                const hi = (@as(i128, 1) << @intCast(d.width * 8 - 1)) - 1;
                if (n < lo or n > hi) return error.ValueRange;
            } else {
                if (n < 0 or @as(i128, n) > (@as(i128, 1) << @intCast(d.width * 8)) - 1) return error.ValueRange;
            }
            std.mem.writeInt(u64, &buf, @bitCast(n), .little);
            try out.appendSlice(a, buf[0..d.width]);
        },
        'A', 'I', 'R' => {
            var tmp: [64]u8 = undefined;
            const s: []const u8 = switch (v) {
                .text => |t| t,
                .int => |x| try std.fmt.bufPrint(&tmp, "{d}", .{x}),
                .float => |x| try std.fmt.bufPrint(&tmp, "{d}", .{x}),
                .bytes => return error.ValueType,
            };
            if (d.width == 0) {
                if (std.mem.indexOfAny(u8, s, &.{ UT, FT }) != null) return error.ValueHasTerminator;
                try out.appendSlice(a, s);
                try out.append(a, UT);
            } else {
                if (s.len > d.width) return error.ValueTooLong;
                try out.appendSlice(a, s);
                try out.appendNTimes(a, ' ', d.width - s.len);
            }
        },
        'B' => {
            const b = switch (v) {
                .bytes => |x| x,
                else => return error.ValueType,
            };
            // B(n) has a width in bits.
            if (d.width == 0 or d.width % 8 != 0 or b.len != d.width / 8) return error.ValueTooLong;
            try out.appendSlice(a, b);
        },
        else => return error.UnsupportedFormat,
    }
}

/// Decode one field: the inverse of `encode`. Text values point into `data`.
pub fn decode(a: Allocator, formats: []const u8, data: []const u8) ![]Value {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const defs = try reader.parseSubfields(arena.allocator(), formats);
    if (defs.len == 0) return error.NoSubfields;
    var out = std.ArrayList(Value).empty;
    errdefer out.deinit(a);
    var off: usize = 0;
    var i: usize = 0;
    while (off < data.len) : (i += 1) {
        const d = defs[i % defs.len];
        switch (d.format_type) {
            'b' => {
                if (off + d.width > data.len) return error.Truncated;
                var buf: [8]u8 = @splat(0);
                @memcpy(buf[0..d.width], data[off..][0..d.width]);
                var n: i64 = @bitCast(std.mem.readInt(u64, &buf, .little));
                if (d.signed and d.width < 8) {
                    const shift: u6 = @intCast(64 - d.width * 8);
                    n = (n << shift) >> shift;
                }
                try out.append(a, .{ .int = n });
                off += d.width;
            },
            'A', 'I', 'R' => {
                if (d.width == 0) {
                    const end = std.mem.indexOfScalarPos(u8, data, off, UT) orelse data.len;
                    try out.append(a, .{ .text = data[off..end] });
                    off = @min(end + 1, data.len);
                } else {
                    if (off + d.width > data.len) return error.Truncated;
                    try out.append(a, .{ .text = std.mem.trimEnd(u8, data[off..][0..d.width], " ") });
                    off += d.width;
                }
            },
            'B' => {
                const n = d.width / 8;
                if (n == 0 or off + n > data.len) return error.Truncated;
                try out.append(a, .{ .bytes = data[off..][0..n] });
                off += n;
            },
            else => return error.UnsupportedFormat,
        }
    }
    return out.toOwnedSlice(a);
}

test "a written file reads back with the same field controls and fields" {
    const a = std.testing.allocator;
    const defs = [_]FieldDef{
        .{ .tag = "0001", .struct_code = 0, .type_code = 1, .name = "ISO 8211 Record Identifier", .formats = "(b12)" },
        .{ .tag = "TEST", .name = "A test field", .labels = "A!B!C!D!E!F!G", .formats = "(b11,b12,b14,b24,A,A(3),B(16))" },
        .{ .tag = "REPT", .name = "A repeating field", .labels = "*Y!X", .formats = "(2b24)" },
    };
    const test_vals = [_]Value{
        .{ .int = 255 },      .{ .int = 65535 }, .{ .int = 4_294_967_295 }, .{ .int = -2_147_483_648 },
        .{ .text = "hello" }, .{ .text = "ab" }, .{ .bytes = "\x01\x02" },
    };
    const rept_vals = [_]Value{ .{ .int = 1 }, .{ .int = -1 }, .{ .int = 389_700_000 }, .{ .int = -764_800_000 }, .{ .int = 0 }, .{ .int = 2_147_483_647 } };

    var buf = std.ArrayList(u8).empty;
    defer buf.deinit(a);
    try writeDdr(a, &buf, "Test file", &defs);
    const id = try encode(a, "(b12)", &.{.{ .int = 1 }});
    defer a.free(id);
    const tf = try encode(a, defs[1].formats, &test_vals);
    defer a.free(tf);
    const rf = try encode(a, defs[2].formats, &rept_vals);
    defer a.free(rf);
    try writeDr(a, &buf, &.{ .{ .tag = "0001", .data = id }, .{ .tag = "TEST", .data = tf }, .{ .tag = "REPT", .data = rf } });
    // A second record with a field longer than 999 bytes: the length digits grow.
    const long = try a.alloc(Value, 600);
    defer a.free(long);
    for (long, 0..) |*v, i| v.* = .{ .int = @as(i64, @intCast(i)) - 300 };
    const lf = try encode(a, defs[2].formats, long);
    defer a.free(lf);
    try writeDr(a, &buf, &.{.{ .tag = "REPT", .data = lf }});

    try reader.validate(buf.items);
    var file = try reader.parse(a, buf.items);
    defer file.deinit();
    try std.testing.expectEqual(@as(u8, 'L'), file.ddr.leader.leader_id);
    try std.testing.expectEqual(@as(usize, 3), file.field_controls.len);
    const fc = file.fieldControl("TEST").?;
    try std.testing.expectEqual(@as(u8, 1), fc.struct_code);
    try std.testing.expectEqual(@as(u8, 6), fc.type_code);
    try std.testing.expectEqualStrings("A test field", fc.name);
    try std.testing.expectEqualStrings(defs[1].formats, fc.format_controls);
    try std.testing.expectEqual(@as(usize, 7), fc.subfields.len);
    try std.testing.expect(fc.subfields[3].signed);
    try std.testing.expectEqual(@as(usize, 2), file.records.len);
    try std.testing.expectEqualSlices(u8, tf, file.records[0].field("TEST").?);
    try std.testing.expectEqualSlices(u8, rf, file.records[0].field("REPT").?);
    try std.testing.expectEqualSlices(u8, lf, file.records[1].field("REPT").?);
    try std.testing.expectEqual(@as(u8, 4), file.records[1].leader.size_of_field_length);

    // The values decode to what went in, with the repeat count kept.
    const back = try decode(a, fc.format_controls, file.records[0].field("TEST").?);
    defer a.free(back);
    try std.testing.expectEqual(test_vals.len, back.len);
    for (test_vals, back) |want, got| switch (want) {
        .int => |x| try std.testing.expectEqual(x, got.int),
        .text => |t| try std.testing.expectEqualStrings(t, got.text),
        .bytes => |b| try std.testing.expectEqualSlices(u8, b, got.bytes),
        .float => unreachable,
    };
    const rback = try decode(a, "(2b24)", file.records[1].field("REPT").?);
    defer a.free(rback);
    try std.testing.expectEqual(@as(usize, 600), rback.len);
    try std.testing.expectEqual(@as(i64, -300), rback[0].int);
    try std.testing.expectEqual(@as(i64, 299), rback[599].int);
}

test "encode gives an error for a value that does not fit its format" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.ValueRange, encode(a, "(b11)", &.{.{ .int = 256 }}));
    try std.testing.expectError(error.ValueRange, encode(a, "(b11)", &.{.{ .int = -1 }}));
    try std.testing.expectError(error.ValueRange, encode(a, "(b21)", &.{.{ .int = 128 }}));
    try std.testing.expectError(error.ValueCount, encode(a, "(2b24)", &.{.{ .int = 1 }}));
    try std.testing.expectError(error.ValueHasTerminator, encode(a, "(A)", &.{.{ .text = "a\x1fb" }}));
    try std.testing.expectError(error.ValueTooLong, encode(a, "(A(2))", &.{.{ .text = "abc" }}));
    try std.testing.expectError(error.ValueType, encode(a, "(b14)", &.{.{ .text = "1" }}));
    // The control: the largest values fit.
    const ok = try encode(a, "(b11,b21,b12)", &.{ .{ .int = 255 }, .{ .int = -128 }, .{ .int = 65535 } });
    defer a.free(ok);
    try std.testing.expectEqualSlices(u8, &.{ 0xff, 0x80, 0xff, 0xff }, ok);
}
