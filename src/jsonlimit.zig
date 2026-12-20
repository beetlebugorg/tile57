//! Limits for JSON that comes from outside the library.
//!
//! std.json parses with a heap stack, so a deep input does not overflow the
//! parse. The risk is the code that walks the parsed value: a recursive walk,
//! or std.json.Stringify, which asserts a fixed nesting depth of 256. check()
//! scans the bytes once, before the parse, and rejects input that is too large
//! or nested too deep. The scan skips the contents of strings, so a bracket
//! inside a string does not count.

const std = @import("std");

/// The deepest nesting of arrays and objects that check() accepts. Every JSON
/// document the library reads or writes stays well under this depth.
pub const max_depth: u32 = 64;

/// The largest input that check() accepts by default. The largest JSON the
/// library reads is a style template or a colour-table set, each well under
/// this size.
pub const max_bytes: usize = 64 * 1024 * 1024;

pub const Error = error{ JsonTooLarge, JsonTooDeep };

/// Reject `bytes` when it is longer than `limit` bytes or nests arrays and
/// objects deeper than max_depth. The scan does not validate the JSON; the
/// parse after it does.
pub fn checkLimit(bytes: []const u8, limit: usize) Error!void {
    if (bytes.len > limit) return error.JsonTooLarge;
    var depth: u32 = 0;
    var in_string = false;
    var escape = false;
    for (bytes) |c| {
        if (in_string) {
            if (escape) {
                escape = false;
            } else if (c == '\\') {
                escape = true;
            } else if (c == '"') {
                in_string = false;
            }
            continue;
        }
        switch (c) {
            '"' => in_string = true,
            '[', '{' => {
                depth += 1;
                if (depth > max_depth) return error.JsonTooDeep;
            },
            ']', '}' => depth -|= 1,
            else => {},
        }
    }
}

/// checkLimit with the default size limit.
pub fn check(bytes: []const u8) Error!void {
    return checkLimit(bytes, max_bytes);
}

fn nested(a: std.mem.Allocator, open: u8, close: u8, n: usize) ![]u8 {
    const out = try a.alloc(u8, 2 * n);
    @memset(out[0..n], open);
    @memset(out[n..], close);
    return out;
}

test "a deep array or object fails, a shallow one passes" {
    const a = std.testing.allocator;
    const deep_arr = try nested(a, '[', ']', 10_000);
    defer a.free(deep_arr);
    try std.testing.expectError(error.JsonTooDeep, check(deep_arr));

    // 10,000 levels of {"a":{"a":...}}.
    var obj: std.ArrayList(u8) = .empty;
    defer obj.deinit(a);
    for (0..10_000) |_| try obj.appendSlice(a, "{\"a\":");
    try obj.append(a, '1');
    for (0..10_000) |_| try obj.append(a, '}');
    try std.testing.expectError(error.JsonTooDeep, check(obj.items));

    // Good control: exactly max_depth levels pass.
    const ok = try nested(a, '[', ']', max_depth);
    defer a.free(ok);
    try check(ok);
    const over = try nested(a, '[', ']', max_depth + 1);
    defer a.free(over);
    try std.testing.expectError(error.JsonTooDeep, check(over));
}

test "brackets inside strings do not count" {
    const a = std.testing.allocator;
    var s: std.ArrayList(u8) = .empty;
    defer s.deinit(a);
    try s.appendSlice(a, "{\"k\":\"");
    for (0..10_000) |_| try s.appendSlice(a, "[{\\\"");
    try s.appendSlice(a, "\"}");
    try check(s.items);
}

test "an oversized input fails, an input at the limit passes" {
    const buf = "[1,2,3]";
    try std.testing.expectError(error.JsonTooLarge, checkLimit(buf, buf.len - 1));
    try checkLimit(buf, buf.len);
}
