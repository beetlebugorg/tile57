//! The display items of one S-101 instruction stream: the fills, patterns,
//! symbols, lines, and texts that the stream draws, in instruction order.
//! The stream splits as in `s101.instructions.parse`: ';' separates the
//! instructions, and the first ':' separates the key from the value.

const std = @import("std");
const decodeDEF = @import("s101").instructions.decodeDEF;

/// One thing that an instruction stream draws. Each item has the viewing
/// group, the drawing priority, and the display plane that are in effect at
/// its instruction.
pub const Item = struct {
    pub const Kind = enum { fill, pattern, symbol, line, text };

    kind: Kind,
    /// The symbol, the pattern, the line style, or the text. A fill has no
    /// id. A `_simple_` line has the id "simple". A text has its characters,
    /// with the escapes of the instruction (`&s`, `&c`, `&m`, `&a`) decoded.
    id: []const u8,
    /// The colour token: the fill colour, the colour of a `_simple_` line,
    /// or the font colour of a text. Empty for the other items.
    color: []const u8,
    /// The first viewing group of the last ViewingGroup instruction.
    viewing_group: []const u8,
    /// Each viewing group of that instruction, separated by ','. The item
    /// shows only when all of them are on.
    viewing_groups: []const u8 = "",
    /// The value of the last DrawingPriority instruction (0 if none).
    priority: i32,
    /// The value of the last DisplayPlane instruction.
    plane: []const u8,
    /// The index of the instruction that makes the item. The index counts
    /// the non-empty instructions of the stream from 0.
    instruction: u32,
};

/// The display items of the instruction stream `raw`, in instruction order.
/// Each instruction that draws gives one item. The other instructions set
/// the state of the next items: ViewingGroup, DrawingPriority, DisplayPlane,
/// FontColor (the colour of the next text), and LineStyle (the colour of the
/// next `_simple_` line). The items are an array from `arena`. Their text
/// is a slice of `raw`, or a copy from `arena` where a text has an escape. The call has no shared state.
pub fn items(arena: std.mem.Allocator, raw: []const u8) ![]Item {
    var out = std.ArrayList(Item).empty;
    var vg: []const u8 = "";
    var groups: []const u8 = "";
    var prio: i32 = 0;
    var plane: []const u8 = "";
    var font: []const u8 = "";
    var line_color: []const u8 = "";
    var index: u32 = 0;
    var parts = std.mem.splitScalar(u8, raw, ';');
    while (parts.next()) |part| {
        if (part.len == 0) continue;
        defer index += 1;
        const colon = std.mem.indexOfScalar(u8, part, ':');
        const key = if (colon) |c| part[0..c] else part;
        const val = if (colon) |c| part[c + 1 ..] else "";
        const eql = std.mem.eql;
        var kind: Item.Kind = undefined;
        var id: []const u8 = "";
        var color: []const u8 = "";
        if (eql(u8, key, "ViewingGroup")) {
            vg = firstCsv(val);
            groups = val;
            continue;
        } else if (eql(u8, key, "DrawingPriority")) {
            prio = parsePriority(val);
            continue;
        } else if (eql(u8, key, "DisplayPlane")) {
            plane = val;
            continue;
        } else if (eql(u8, key, "FontColor")) {
            font = val;
            continue;
        } else if (eql(u8, key, "LineStyle")) {
            line_color = lastCsv(val);
            continue;
        } else if (eql(u8, key, "ColorFill")) {
            kind = .fill;
            color = firstCsv(val);
        } else if (eql(u8, key, "AreaFillReference")) {
            kind = .pattern;
            id = val;
        } else if (eql(u8, key, "PointInstruction")) {
            kind = .symbol;
            id = val;
        } else if (eql(u8, key, "LineInstruction")) {
            kind = .line;
            if (eql(u8, val, "_simple_")) {
                id = "simple";
                color = line_color;
            } else {
                id = val;
            }
        } else if (eql(u8, key, "TextInstruction")) {
            kind = .text;
            id = try decodeDEF(arena, val);
            color = font;
        } else continue;
        try out.append(arena, .{
            .kind = kind,
            .id = id,
            .color = color,
            .viewing_group = vg,
            .viewing_groups = groups,
            .priority = prio,
            .plane = plane,
            .instruction = index,
        });
    }
    return out.items;
}

fn firstCsv(s: []const u8) []const u8 {
    const i = std.mem.indexOfScalar(u8, s, ',') orelse return s;
    return s[0..i];
}

fn lastCsv(s: []const u8) []const u8 {
    const i = std.mem.lastIndexOfScalar(u8, s, ',') orelse return s;
    return s[i + 1 ..];
}

/// The rules write an integer. A value that does not parse gives 0.
fn parsePriority(s: []const u8) i32 {
    const t = std.mem.trim(u8, s, " ");
    if (std.fmt.parseInt(i32, t, 10)) |v| return v else |_| {}
    const f = std.fmt.parseFloat(f64, t) catch return 0;
    if (!(f >= std.math.minInt(i32) and f <= std.math.maxInt(i32))) return 0;
    return @intFromFloat(f);
}
