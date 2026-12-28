//! The drawing of an S-57 object with no S-101 class.
//!
//! The adapter gives the rules no feature for such an object, so no rule draws
//! it. This file gives its instructions, in the form of the rules, so that each
//! output draws and answers for it as for each other object.
//!
//! Seven classes have a symbol in S-52, and the S-101 Portrayal Catalogue still
//! has that symbol: the incineration area, and the tables of the tides and of
//! the tidal streams. S-101 draws an object of the same kind with it. Each other
//! class has the question mark, as Default.lua of the catalogue draws it.

const std = @import("std");
const s57 = @import("s57");
const adapter = @import("s101").adapter;
const Context = @import("context.zig").Context;

const Drawing = struct {
    symbol: []const u8,
    /// The symbol at the centre of an area.
    area_symbol: []const u8,
    /// The line style of a line, and of the edge of an area.
    style: []const u8,
    /// The colour of the plain edge of an area.
    color: []const u8,
    group: []const u8,
    priority: u8,
    area_priority: u8,
};

/// As Default.lua.
const question = Drawing{ .symbol = "QUESMRK1", .area_symbol = "QUESMRK1", .style = "QUESMRK1", .color = "CHMGD", .group = "21010", .priority = 15, .area_priority = 15 };
/// As CargoTranshipmentArea.lua, which has the same S-52 drawing.
const incineration = Drawing{ .symbol = "CHINFO07", .area_symbol = "INFARE51", .style = "CTYARE51", .color = "CHMGF", .group = "26250", .priority = 12, .area_priority = 9 };
/// As TidalStreamPanelData.lua.
const stream_table = Drawing{ .symbol = "TIDSTR01", .area_symbol = "TIDSTR01", .style = "TIDINF51", .color = "CHGRD", .group = "33060", .priority = 12, .area_priority = 6 };
/// The same with the symbol of a tide. 33050 is the group of the catalogue for it.
const tide_table = Drawing{ .symbol = "TIDEHT01", .area_symbol = "TIDEHT01", .style = "TIDINF51", .color = "CHGRD", .group = "33050", .priority = 12, .area_priority = 6 };

fn drawingOf(f: s57.Feature) Drawing {
    // S-57 permits these classes as a point and as an area only.
    if (f.prim == 2) return question;
    return switch (f.objl) {
        67 => incineration, // ICNARE
        136, 137, 139 => stream_table, // TS_PRH, TS_PNH, TS_TIS
        140, 141, 142 => tide_table, // T_HMON, T_NHMN, T_TIMS
        else => question,
    };
}

/// True when `f` of an S-57 chart has a geometry and no S-101 class. A topmark
/// is not one of them: it is a part of its buoy or beacon, or a daymark. A meta object, such as
/// M_HOPA, is not one either: it tells about the data and not about the sea, and
/// the display has no mark for it.
pub fn isUnmapped(f: s57.Feature) bool {
    if (f.objl >= 300 and f.objl < 400) return false;
    return f.prim >= 1 and f.prim <= 3 and f.objl != s57.OBJL_TOPMAR and adapter.resolveClass(f) == null;
}

pub const Settings = struct { plain_boundaries: bool = false, radar_overlay: bool = false };

/// The instructions of `f`, for which `isUnmapped` is true.
pub fn stream(arena: std.mem.Allocator, f: s57.Feature, settings: Settings) ![]const u8 {
    const d = drawingOf(f);
    if (f.prim != 3) return std.fmt.allocPrint(arena, "ViewingGroup:{s};DrawingPriority:{d};DisplayPlane:{s};{s}:{s}", .{
        d.group,
        d.priority,
        if (settings.radar_overlay) "OverRadar" else "UnderRadar",
        if (f.prim == 1) "PointInstruction" else "LineInstruction",
        if (f.prim == 1) d.symbol else d.style,
    });
    const head = try std.fmt.allocPrint(arena, "ViewingGroup:{s};DrawingPriority:{d};DisplayPlane:UnderRadar;PointInstruction:{s}", .{ d.group, d.area_priority, d.area_symbol });
    if (settings.plain_boundaries)
        return std.fmt.allocPrint(arena, "{s};Dash:0,3.6;LineStyle:_simple_,5.4,0.32,{s};LineInstruction:_simple_", .{ head, d.color });
    return std.fmt.allocPrint(arena, "{s};LineInstruction:{s}", .{ head, d.style });
}

/// The objects that `drawUnmapped` draws.
pub const UnmappedOf = enum { all, areas };

/// Give each S-57 object with no S-101 class its instructions in `streams`,
/// and give `streams` back.
pub fn drawUnmapped(arena: std.mem.Allocator, cell: *const s57.Cell, streams: []?[]const u8, ctx: Context, which: UnmappedOf) ![]?[]const u8 {
    if (cell.native) return streams;
    for (cell.features, streams) |f, *st| {
        if (st.* != null or (which == .areas and f.prim != 3) or !isUnmapped(f)) continue;
        st.* = try stream(arena, f, .{ .plain_boundaries = ctx.plain_boundaries, .radar_overlay = ctx.radar_overlay });
    }
    return streams;
}

/// True when the chart has an area with no S-101 class.
pub fn hasUnmappedArea(cell: *const s57.Cell) bool {
    if (cell.native) return false;
    for (cell.features) |f| if (f.prim == 3 and isUnmapped(f)) return true;
    return false;
}
