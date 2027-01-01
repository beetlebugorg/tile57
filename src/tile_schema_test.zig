//! docs/docs/tile-schema.md tells other people what a tile has, and somebody who
//! writes a renderer trusts it. A layer that the page leaves out is a limit that
//! nobody draws. So this test bakes a real chart, and compares each feature of each
//! tile with the tables of the page: its layer, its geometry, its fields, the types
//! of their values, and the zooms that the page tells how to calculate.
//!
//! It finds only what this one chart has. tools/check-repo.tcl compares the page
//! with all the names in the code.

const std = @import("std");
const tile57 = @import("tile57");

const PAGE = "docs/docs/tile-schema.md";
/// The layers `lines-ls-NAME` are one layer on the page, and each layer `far-NAME`
/// has the fields of `NAME`.
const COMPLEX = "lines-ls-";

const Fields = std.StringHashMapUnmanaged([]const u8);

const Page = struct {
    /// Layer -> its geometry
    layers: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// Field -> its type, for the fields of all layers
    all: Fields = .empty,
    /// Layer -> its own fields
    own: std.StringHashMapUnmanaged(Fields) = .empty,

    fn read(a: std.mem.Allocator, text: []const u8) !Page {
        var page: Page = .{};
        var section: []const u8 = "";
        var table: enum { none, layers, fields } = .none;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            if (std.mem.startsWith(u8, line, "## ")) section = "";
            if (std.mem.startsWith(u8, line, "### ")) section = line[4..];
            if (!std.mem.startsWith(u8, line, "|")) {
                table = .none;
                continue;
            }
            var cells = std.mem.splitScalar(u8, line[1..], '|');
            const first = std.mem.trim(u8, cells.next().?, " ");
            const second = std.mem.trim(u8, cells.next() orelse "", " ");
            if (std.mem.eql(u8, first, "Layer")) table = .layers;
            if (std.mem.eql(u8, first, "Field")) table = .fields;
            if (table == .none) continue;
            // The first cell has one name or more, and the second one type for
            // all of them or one for each: "`danger_depth`, `sym_deep`".
            var names = std.mem.splitScalar(u8, first, '`');
            var types = std.mem.splitSequence(u8, second, ", ");
            var kind = types.first();
            _ = names.next();
            while (names.next()) |name| : (_ = names.next()) {
                if (table == .layers) {
                    try page.layers.put(a, name, second);
                    continue;
                }
                // The sections of the fields of all layers come before the one
                // of a layer, and no layer has the name of such a section.
                if (page.layers.contains(section)) {
                    const own = try page.own.getOrPutValue(a, section, .empty);
                    try own.value_ptr.put(a, name, kind);
                } else try page.all.put(a, name, kind);
                kind = types.next() orelse kind;
            }
        }
        return page;
    }

    /// The type of `key` in `layer`, or null when the page has no such field.
    fn typeOf(page: Page, layer: []const u8, key: []const u8) ?[]const u8 {
        if (page.own.get(layer)) |own| if (own.get(key)) |t| return t;
        if (page.all.get(key)) |t| return t;
        // `text_LANG` stands for `text_fra`, `text_und` and so on.
        if (std.mem.eql(u8, layer, "text") and std.mem.startsWith(u8, key, "text_") and key.len == "text_und".len) return "string";
        if (std.mem.eql(u8, layer, "text") and std.mem.startsWith(u8, key, "text_official_")) return "string";
        return null;
    }
};

fn fits(kind: []const u8, v: tile57.mvt.Value) bool {
    if (std.mem.eql(u8, kind, "string")) return v == .string;
    if (std.mem.eql(u8, kind, "int")) return v == .int or v == .uint;
    return v == .int or v == .uint or v == .float or v == .double;
}

fn number(props: []const tile57.mvt.Prop, key: []const u8) ?f64 {
    return switch (tile57.mvt.valueOf(props, key) orelse return null) {
        .int => |n| @floatFromInt(n),
        .uint => |n| @floatFromInt(n),
        .float => |n| n,
        .double => |n| n,
        else => null,
    };
}

/// True when `got` is the zoom of the scale `n` in the row `y`. The figure of a light has
/// the zoom of the tile of its light, which can be in the row beside it.
fn zoomFits(props: []const tile57.mvt.Prop, got: f64, n: f64, z: u8, y: usize) bool {
    if (@abs(got - zoomOf(n, z, y)) <= 0.001) return true;
    for (props) |p| {
        if (std.mem.eql(u8, p.key, "class") and std.mem.eql(u8, p.value.string, "LIGHTS")) break;
    } else return false;
    return (y > 0 and @abs(got - zoomOf(n, z, y - 1)) <= 0.001) or @abs(got - zoomOf(n, z, y + 1)) <= 0.001;
}

/// The words of the page: the world is 512 pixels wide at zoom 0, a pixel is
/// 0.2645 mm, and the latitude is the mean of those of the two edges of the tile.
fn zoomOf(n: f64, z: u8, y: usize) f64 {
    const pi = std.math.pi;
    const rows: f64 = @floatFromInt(@as(u32, 1) << @intCast(z));
    var lat: f64 = 0;
    for (0..2) |edge| lat += std.math.atan(std.math.sinh(pi * (1 - 2 * @as(f64, @floatFromInt(y + edge)) / rows))) / 2;
    return std.math.clamp(std.math.log2(2 * pi * 6378137.0 * @cos(lat) / 512 / 0.0002645 / n), 0, 24);
}

/// One word for each fault, so a fault in 5000 features is one line.
const Faults = struct {
    a: std.mem.Allocator,
    seen: std.StringHashMapUnmanaged(void) = .empty,

    fn say(self: *Faults, comptime fmt: []const u8, args: anytype) !void {
        const text = try std.fmt.allocPrint(self.a, fmt, args);
        if ((try self.seen.getOrPut(self.a, text)).found_existing) return;
        std.debug.print(PAGE ++ ": {s}\n", .{text});
    }
};

test "the page of the tile schema tells each layer and each field of a baked chart" {
    tile57.portray.setQuiet(true);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const page = try Page.read(a, @embedFile("tile_schema_md"));
    const bytes = (try tile57.bake.chartBytes("bindings/go/testdata/US5MD1MC.000", null)) orelse return error.NoArchive;
    defer tile57.freeBytes(bytes);
    const chart = try tile57.Chart.openBytes(try a.dupe(u8, bytes), .pmtiles, null);
    defer chart.deinit();

    var faults: Faults = .{ .a = a };
    var layers: std.StringHashMapUnmanaged(void) = .empty;
    var tiles: usize = 0;
    var zooms: usize = 0;
    const tile = tile57.tile;
    const reader = chart.pmtilesReader().?;
    const b = chart.decodedCoverage().?.bbox;
    for (reader.header.min_zoom..reader.header.max_zoom + 1) |zoom| {
        const z: u8 = @intCast(zoom);
        const nw = tile.tileAt(@as(f64, @floatFromInt(b[0])) / 1e7, @as(f64, @floatFromInt(b[3])) / 1e7, z);
        const se = tile.tileAt(@as(f64, @floatFromInt(b[2])) / 1e7, @as(f64, @floatFromInt(b[1])) / 1e7, z);
        for (nw.y..se.y + 1) |y| for (nw.x..se.x + 1) |x| {
            const raw = (try reader.getTile(a, z, @intCast(x), @intCast(y))) orelse continue;
            tiles += 1;
            for (try tile57.mlt.decode(a, raw)) |layer| {
                const base = tile57.mvt.baseName(layer.name);
                const name = if (std.mem.startsWith(u8, base, COMPLEX)) COMPLEX ++ "NAME" else base;
                const geometry = page.layers.get(name) orelse {
                    try faults.say("no layer {s}", .{layer.name});
                    continue;
                };
                try layers.put(a, name, {});
                if (layer.extent != 4096) try faults.say("{s} has an extent of {d}", .{ name, layer.extent });
                for (layer.features) |f| {
                    const shape = switch (f.geom_type) {
                        .point => "point",
                        .linestring => "line",
                        .polygon => "polygon",
                        .unknown => "unknown",
                    };
                    if (!std.mem.eql(u8, geometry, shape)) try faults.say("{s} has a {s}", .{ name, shape });
                    for (f.properties) |p| {
                        const kind = page.typeOf(name, p.key) orelse {
                            try faults.say("{s} has a field {s}", .{ name, p.key });
                            continue;
                        };
                        if (!fits(kind, p.value)) try faults.say("{s}.{s} is no {s}, but a {t}", .{ name, p.key, kind, p.value });
                    }
                    for ([_][2][]const u8{ .{ "vz", "scamin" }, .{ "oz", "oscl" }, .{ "fz", "fit_scale" }, .{ "fzt", "fit_scale_turned" } }) |pair| {
                        const got = number(f.properties, pair[0]) orelse continue;
                        const n = number(f.properties, pair[1]) orelse {
                            try faults.say("{s} has {s} with no {s}", .{ name, pair[0], pair[1] });
                            continue;
                        };
                        zooms += 1;
                        if (!zoomFits(f.properties, got, n, z, y)) try faults.say("{s}.{s} is not the zoom of its {s}", .{ name, pair[0], pair[1] });
                    }
                }
            }
        };
    }
    // With nothing to look at, nothing is wrong.
    try std.testing.expect(tiles >= 20 and zooms > 1000);
    var it = page.layers.keyIterator();
    while (it.next()) |l| {
        if (!layers.contains(l.*)) try faults.say("no tile has the layer {s}", .{l.*});
    }
    if (faults.seen.count() == 0) return;
    std.debug.print("{d} tiles of a real chart, {d} faults\n", .{ tiles, faults.seen.count() });
    return error.TheTilesAreNotAsThePageSays;
}
