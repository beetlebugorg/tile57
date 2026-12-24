//! The dates of an object (S-52 §10.4.1.1): one rule for the bake, the style, and
//! each picture. An object shows on the days of its range and hides on the others.
//!
//! A date is a number, MMDD for a date of each year and YYYYMMDD for a full one, so
//! two dates of one kind compare as numbers.
const std = @import("std");

/// The range of dates of an object. Null is a side with no date.
pub const Range = struct {
    /// The dates are of each year, such as the season of a buoy.
    yearly: bool,
    start: ?u32 = null,
    end: ?u32 = null,

    /// The range of two S-101 truncated dates. Null for an object that shows on
    /// each day: with no date, with a date that is no date, with a yearly and a
    /// full date, as such a range has no order, or with a full start after its end.
    pub fn of(start: []const u8, end: []const u8) ?Range {
        if (start.len == 0 and end.len == 0) return null;
        const yearly = isYearly(if (start.len > 0) start else end);
        if (end.len > 0 and isYearly(end) != yearly) return null;
        var r = Range{ .yearly = yearly };
        if (start.len > 0) r.start = dateNumber(start, false) orelse return null;
        if (end.len > 0) r.end = dateNumber(end, true) orelse return null;
        if (!yearly and r.start != null and r.end != null and r.start.? > r.end.?) return null;
        return r;
    }

    /// True when the object shows on `today`, a YYYYMMDD. A season with its end
    /// before its start goes over New Year.
    pub fn holds(r: Range, today: u32) bool {
        const day = if (r.yearly) today % 10000 else today;
        const after = if (r.start) |s| day >= s else true;
        const before = if (r.end) |e| day <= e else true;
        if (r.start != null and r.end != null and r.start.? > r.end.?) return after or before;
        return after and before;
    }

    /// The digits of a date in a tile: MMDD or YYYYMMDD.
    pub fn text(r: Range, a: std.mem.Allocator, date: u32) ![]const u8 {
        return if (r.yearly) std.fmt.allocPrint(a, "{d:0>4}", .{date}) else std.fmt.allocPrint(a, "{d:0>8}", .{date});
    }
};

fn isYearly(date: []const u8) bool {
    return std.mem.startsWith(u8, date, "--");
}

/// An S-101 truncated date as a number. A date with no day or no month is the first
/// day of its range, or the last with `last`: "----10--" as an end is 1031, so the
/// whole month is in the range. Null for a text that is no date.
fn dateNumber(date: []const u8, last: bool) ?u32 {
    const digits = std.mem.trim(u8, date, "-");
    for (digits) |c| if (!std.ascii.isDigit(c)) return null;
    const full: usize = if (isYearly(date)) 4 else 8;
    const rest: u32 = if (last) 1231 else 101;
    var n = std.fmt.parseInt(u32, digits, 10) catch return null;
    // The month alone, a full year and its month, or a full year.
    if (digits.len + 2 == full) {
        n = n * 100 + rest % 100;
    } else if (full == 8 and digits.len == 4) {
        n = n * 10000 + rest;
    } else if (digits.len != full) return null;
    const month = n / 100 % 100;
    const day = n % 100;
    return if (month >= 1 and month <= 12 and day >= 1 and day <= 31) n else null;
}

/// The day of a Unix time in seconds, in UTC, as YYYYMMDD.
pub fn dayOf(unix: i64) u32 {
    const day = (std.time.epoch.EpochSeconds{ .secs = @intCast(@max(unix, 0)) }).getEpochDay();
    const year = day.calculateYearDay();
    const month = year.calculateMonthDay();
    return @as(u32, year.year) * 10000 + @as(u32, month.month.numeric()) * 100 + month.day_index + 1;
}

const testing = std.testing;

test "Range.of completes a date with no day or no month" {
    const rows = [_]struct { date: []const u8, yearly: bool, first: u32, last: u32 }{
        .{ .date = "----04--", .yearly = true, .first = 401, .last = 431 },
        .{ .date = "----0415", .yearly = true, .first = 415, .last = 415 },
        .{ .date = "--0415", .yearly = true, .first = 415, .last = 415 },
        .{ .date = "202704--", .yearly = false, .first = 20270401, .last = 20270431 },
        .{ .date = "2027----", .yearly = false, .first = 20270101, .last = 20271231 },
        .{ .date = "2027", .yearly = false, .first = 20270101, .last = 20271231 },
        .{ .date = "20270401", .yearly = false, .first = 20270401, .last = 20270401 },
    };
    for (rows) |r| try testing.expectEqual(Range{ .yearly = r.yearly, .start = r.first, .end = r.last }, Range.of(r.date, r.date).?);
}

test "Range.of gives no range to a text that is no date, and to a range with no order" {
    for ([_][2][]const u8{
        .{ "", "" },         .{ "summer", "" },    .{ "--0401", "autumn" }, .{ "--0401", "20271031" },
        .{ "2027", "--10" }, .{ "202704011", "" }, .{ "-------", "" },      .{ "--99999999999", "" },
        // A day with no month, a month or a day that is none, and an end before its start.
        .{ "---15", "" },    .{ "20271301", "" },  .{ "--0100", "--1032" }, .{ "20271031", "20260401" },
    }) |r| try testing.expectEqual(null, Range.of(r[0], r[1]));
}

test "Range.holds: a season, one over New Year, one side alone, and full dates" {
    const Row = struct { start: []const u8, end: []const u8, day: u32, shows: bool };
    for ([_]Row{
        .{ .start = "--0301", .end = "--1201", .day = 20260715, .shows = true },
        .{ .start = "--0301", .end = "--1201", .day = 20260301, .shows = true },
        .{ .start = "--0301", .end = "--1201", .day = 20261201, .shows = true },
        .{ .start = "--0301", .end = "--1201", .day = 20261202, .shows = false },
        .{ .start = "--0301", .end = "--1201", .day = 20270115, .shows = false },
        .{ .start = "--1101", .end = "--0301", .day = 20270115, .shows = true },
        .{ .start = "--1101", .end = "--0301", .day = 20261101, .shows = true },
        .{ .start = "--1101", .end = "--0301", .day = 20260715, .shows = false },
        .{ .start = "--0401", .end = "", .day = 20260331, .shows = false },
        .{ .start = "--0401", .end = "", .day = 20261231, .shows = true },
        .{ .start = "", .end = "--1031", .day = 20260101, .shows = true },
        .{ .start = "", .end = "--1031", .day = 20261101, .shows = false },
        .{ .start = "20260401", .end = "20271031", .day = 20270115, .shows = true },
        .{ .start = "20260401", .end = "20271031", .day = 20280715, .shows = false },
        .{ .start = "20260401", .end = "", .day = 20260331, .shows = false },
    }) |r| testing.expectEqual(r.shows, Range.of(r.start, r.end).?.holds(r.day)) catch |e| {
        std.debug.print("{s} to {s} on {d}\n", .{ r.start, r.end, r.day });
        return e;
    };
}

test "dayOf gives the day in UTC" {
    try testing.expectEqual(@as(u32, 19700101), dayOf(-5));
    try testing.expectEqual(@as(u32, 20240229), dayOf(1709251199));
    try testing.expectEqual(@as(u32, 20240301), dayOf(1709251200));
}
