//! `tile57 cases index <cell.000>...` portrays each chart and lists where
//! each catalogue item draws. An item is a symbol (a PointInstruction), a line
//! style (a LineInstruction) or an area pattern (an AreaFillReference). The
//! catalogue page uses this list to find real places that show each item.
//!
//! The output is tab-separated text on stdout, one record for each line:
//!
//!   C <chart> <edition> <update> <scale> <west> <south> <east> <north>
//!   I <chart> <kind> <item> <count>
//!   X <chart> <kind> <item> <lon> <lat> <scamin> <prim> <variant>
//!
//! `kind` is `s`, `l` or `p`. `variant` is the portrayal pass that drew the
//! item: `base`, `plain` (plain boundaries), `simplified` (simplified
//! symbols) or `lights`. The C and I records come always. The X records come
//! only with --instances, at most --max N for each item of a chart (default
//! 50), spread over the chart's instances.
//!
//! `tile57 cases drawn FILE` looks if an item is really in the picture of a
//! place. A rule can name an item that the display then leaves out: the sign
//! of a danger takes the place of its depth. Each line of FILE is a place,
//! with a tab between two fields:
//!
//!   ARCHIVE KIND ID LON LAT ZOOM SETTING=VALUE...
//!
//! ARCHIVE is a baked chart, and SETTING is a mariner setting. The output has
//! one number for each place: the pixels near it that change when the item
//! goes away. With 0, a person sees no such item there.
//!
//! `tile57 cases ground --index FILE [--manifest FILE] [-o FILE] <cell.000>...` gives each
//! item its typical ground: LANDA, or the depth band DEPIT, DEPVS, DEPMS,
//! DEPMD or DEPDW. It reads the case index of scripts/catalogue-cases.sh,
//! finds the land or depth area under each case on the given charts, and
//! takes the most common ground. An item with no case, from the `uncovered`
//! list of the manifest, gets the ground of the S-101 rules that draw it. The output is JSON.
//!
//! The charts come from the command line only. A chart that does not parse
//! gives one `F <path> <error>` record and the run goes on.

const std = @import("std");
const engine = @import("engine");
const render = @import("render");
const views = @import("chart");
const sprite = @import("sprite");
const catalog = @import("catalog");
const rules_registry = @import("rules_registry");
const common = @import("common.zig");
const usageErr = common.usageErr;

const s57 = engine.s57;
const instructions = engine.s101_instructions;

const SCAMIN: u16 = 133;
const DRVAL1: u16 = 87;
const OBJL_DEPARE: u16 = 42;
const OBJL_DRGARE: u16 = 46;
const OBJL_LNDARE: u16 = 71;

const Kind = enum(u8) { s = 's', l = 'l', p = 'p' };

const Inst = struct { lon: f64, lat: f64, scamin: []const u8, prim: u8, variant: []const u8 };

const Item = struct {
    count: u32 = 0,
    insts: std.ArrayList(Inst) = .empty,
};

pub fn run(io: std.Io, a: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len >= 3 and std.mem.eql(u8, args[2], "ground")) return ground(io, a, args);
    if (args.len >= 3 and std.mem.eql(u8, args[2], "drawn")) return drawn(io, a, args);
    if (args.len < 3 or !std.mem.eql(u8, args[2], "index")) return usageErr("tile57 cases needs the subcommand index, drawn, or ground");
    var with_insts = false;
    var max_insts: usize = 50;
    var rules_flag: ?[]const u8 = null;
    var paths: std.ArrayList([]const u8) = .empty;
    var i: usize = 3;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--instances")) {
            with_insts = true;
        } else if (std.mem.eql(u8, arg, "--max")) {
            i += 1;
            if (i >= args.len) return usageErr("--max needs a number");
            max_insts = std.fmt.parseInt(usize, args[i], 10) catch return usageErr("--max needs a number");
        } else if (std.mem.eql(u8, arg, "--rules")) {
            i += 1;
            if (i >= args.len) return usageErr("--rules needs a folder");
            rules_flag = args[i];
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return usageErr("unknown flag");
        } else try paths.append(a, arg);
    }
    const rules = common.resolveRulesDir(rules_flag);

    var buf: [64 * 1024]u8 = undefined;
    var fw = std.Io.File.stdout().writer(io, &buf);
    const w = &fw.interface;
    for (paths.items) |path| {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        indexChart(io, arena.allocator(), path, rules, with_insts, max_insts, w) catch |e| {
            try w.print("F\t{s}\t{s}\n", .{ path, @errorName(e) });
        };
        try w.flush();
    }
}

fn indexChart(io: std.Io, a: std.mem.Allocator, path: []const u8, rules: []const u8, with_insts: bool, max_insts: usize, w: *std.Io.Writer) !void {
    if (!std.mem.endsWith(u8, path, ".000")) return error.NotABaseCell;
    var cell = (try common.openChart(io, a, std.Io.Dir.cwd(), path, true)).cell;
    defer cell.deinit();
    const b = cell.bounds() orelse [4]f64{ 0, 0, 0, 0 };
    const name = std.fs.path.stem(if (cell.dsid.dsnm.len > 0) cell.dsid.dsnm else path);
    try w.print("C\t{s}\t{s}\t{s}\t{d}\t{d:.5}\t{d:.5}\t{d:.5}\t{d:.5}\n", .{ name, cell.dsid.edtn, cell.dsid.updn, cell.params.cscl, b[0], b[1], b[2], b[3] });

    const cp = try engine.portray.portrayCellVariants(a, &cell, rules);
    var items: std.StringArrayHashMapUnmanaged(Item) = .empty;
    const passes = [_]struct { name: []const u8, streams: ?[]const ?[]const u8 }{
        .{ .name = "base", .streams = cp.base },
        .{ .name = "plain", .streams = cp.plain },
        .{ .name = "simplified", .streams = cp.simplified },
        .{ .name = "lights", .streams = cp.lights },
    };
    for (passes) |pass| {
        const streams = pass.streams orelse continue;
        for (streams, 0..) |maybe, fi| {
            const stream = maybe orelse continue;
            if (fi >= cell.features.len) break;
            const p = instructions.parse(a, stream) catch continue;
            const f = cell.features[fi];
            for (p.points) |pt| try note(a, &items, .s, pt.symbol, &cell, f, pass.name, with_insts);
            for (p.lines) |ln| try note(a, &items, .l, ln.style, &cell, f, pass.name, with_insts);
            for (p.patterns) |pat| try note(a, &items, .p, pat, &cell, f, pass.name, with_insts);
        }
    }
    const keys = items.keys();
    const order = try a.alloc(usize, keys.len);
    for (order, 0..) |*o, k| o.* = k;
    std.mem.sort(usize, order, keys, struct {
        fn lt(ks: []const []const u8, x: usize, y: usize) bool {
            return std.mem.order(u8, ks[x], ks[y]) == .lt;
        }
    }.lt);
    for (order) |k| {
        const key = keys[k];
        const it = items.values()[k];
        try w.print("I\t{s}\t{c}\t{s}\t{d}\n", .{ name, key[0], key[2..], it.count });
        if (!with_insts) continue;
        // Spread the kept instances over the whole list.
        const n = it.insts.items.len;
        const keep = @min(n, max_insts);
        for (0..keep) |j| {
            const x = it.insts.items[j * n / keep];
            try w.print("X\t{s}\t{c}\t{s}\t{d:.6}\t{d:.6}\t{s}\t{d}\t{s}\n", .{ name, key[0], key[2..], x.lon, x.lat, x.scamin, x.prim, x.variant });
        }
    }
}

fn note(
    a: std.mem.Allocator,
    items: *std.StringArrayHashMapUnmanaged(Item),
    kind: Kind,
    id: []const u8,
    cell: *s57.Cell,
    f: s57.Feature,
    variant: []const u8,
    with_insts: bool,
) !void {
    if (id.len == 0 or id[0] == '_') return; // `_simple_` and other inline styles
    const key = try std.fmt.allocPrint(a, "{c}:{s}", .{ @backingInt(kind), id });
    const gop = try items.getOrPut(a, key);
    if (!gop.found_existing) gop.value_ptr.* = .{};
    gop.value_ptr.count += 1;
    if (!with_insts) return;
    const pos = position(a, cell, f) orelse return;
    try gop.value_ptr.insts.append(a, .{ .lon = pos[0], .lat = pos[1], .scamin = f.attr(SCAMIN) orelse "", .prim = f.prim, .variant = variant });
}

/// A point on the feature: the node of a point, the middle vertex of a line,
/// and a point inside of an area, or on the edge of a very narrow one.
fn position(a: std.mem.Allocator, cell: *s57.Cell, f: s57.Feature) ?[2]f64 {
    if (f.prim == 1) {
        const p = cell.pointGeometry(f) orelse return null;
        return .{ p.lon(), p.lat() };
    }
    const parts = cell.geometryParts(a, f) catch return null;
    if (parts.len == 0) return null;
    if (f.prim == 2) {
        const part = parts[parts.len / 2];
        if (part.len == 0) return null;
        const p = part[part.len / 2];
        return .{ p.lon(), p.lat() };
    }
    return areaPlace(a, parts);
}

/// The point where the chart puts a centered symbol of the area. The middle of
/// the box around a bent area can lie outside of it. A strip can be too narrow
/// for the search of that point: then it is a vertex of the edge.
fn areaPlace(a: std.mem.Allocator, rings: []const []s57.LonLat) ?[2]f64 {
    const p = s57.areaRepresentativePoint(a, rings) orelse return null;
    if (s57.pointInRingsEvenOdd(p.lon(), p.lat(), rings)) return .{ p.lon(), p.lat() };
    const v = rings[0][rings[0].len / 2];
    return .{ v.lon(), v.lat() };
}

test "a place of a bent area, and of one with a hole, is inside of it" {
    const at = s57.LonLat.init;
    // An L: the middle of its box is outside.
    var bent = [_]s57.LonLat{ at(0, 0), at(10, 0), at(10, 1), at(1, 1), at(1, 10), at(0, 10), at(0, 0) };
    var square = [_]s57.LonLat{ at(0, 0), at(10, 0), at(10, 10), at(0, 10), at(0, 0) };
    var hole = [_]s57.LonLat{ at(2, 2), at(8, 2), at(8, 8), at(2, 8), at(2, 2) };
    const L = []s57.LonLat;
    for ([_][]const L{ &[_]L{&bent}, &[_]L{ &square, &hole } }) |rings| {
        const p = areaPlace(std.testing.allocator, rings).?;
        try std.testing.expect(s57.pointInRingsEvenOdd(p[0], p[1], rings));
        try std.testing.expect(!s57.pointInRingsEvenOdd(5, 5, rings));
    }
    // A line there and back encloses nothing.
    var flat = [_]s57.LonLat{ at(0, 0), at(10, 0), at(0, 0) };
    try std.testing.expectEqual([2]f64{ 10, 0 }, areaPlace(std.testing.allocator, &[_]L{&flat}).?);
}

// ---- drawn -----------------------------------------------------------------

/// The size of the picture of a case, as in scripts/catalogue-cases.sh.
const view_w = 512;
const view_h = 384;

/// A place that `tile57 cases drawn` looks at.
const Look = struct { archive: []const u8, kind: Kind, id: []const u8, lon: f64, lat: f64, zoom: f64, settings: render.resolve.Settings };

/// How far from the place an item can be, in px. A symbol is on the place. A
/// line has a gap in each period, and a pattern has a wide grid.
fn reach(kind: Kind) i32 {
    return switch (kind) {
        .s => 32,
        .l => 48,
        .p => 96,
    };
}

/// One line of the input. Null when a field is missing or wrong.
fn parsePlace(line: []const u8) ?Look {
    var it = std.mem.splitScalar(u8, line, '\t');
    var p: Look = .{ .archive = it.next() orelse return null, .kind = undefined, .id = undefined, .lon = undefined, .lat = undefined, .zoom = undefined, .settings = .{} };
    const kind = it.next() orelse return null;
    if (kind.len != 1) return null;
    p.kind = switch (kind[0]) {
        's' => .s,
        'l' => .l,
        'p' => .p,
        else => return null,
    };
    p.id = it.next() orelse return null;
    if (p.id.len == 0) return null;
    p.lon = std.fmt.parseFloat(f64, it.next() orelse return null) catch return null;
    p.lat = std.fmt.parseFloat(f64, it.next() orelse return null) catch return null;
    p.zoom = std.fmt.parseFloat(f64, it.next() orelse return null) catch return null;
    while (it.next()) |field| {
        const eq = std.mem.indexOfScalar(u8, field, '=') orelse return null;
        if (!setMariner(&p.settings, field[0..eq], field[eq + 1 ..])) return null;
    }
    return p;
}

/// Sets the field of the mariner settings with this name. False for an unknown
/// name or a wrong value.
fn setMariner(m: *render.resolve.Settings, name: []const u8, value: []const u8) bool {
    inline for (@typeInfo(render.resolve.Settings).@"struct".field_names, @typeInfo(render.resolve.Settings).@"struct".field_types) |field, T| {
        if (std.mem.eql(u8, field, name)) {
            switch (@typeInfo(T)) {
                .bool => @field(m, field) = if (std.mem.eql(u8, value, "1")) true else if (std.mem.eql(u8, value, "0")) false else return false,
                .float => @field(m, field) = std.fmt.parseFloat(T, value) catch return false,
                .@"enum" => @field(m, field) = std.meta.stringToEnum(T, value) orelse return false,
                else => return false,
            }
            return true;
        }
    }
    return false;
}

/// The symbols and patterns of the catalogue, without one of them. A small area
/// has the symbol of its pattern in place of the pattern, so `sign` goes too.
const Without = struct {
    all: render.symbols.SymbolStore,
    id: []const u8,
    sign: []const u8 = "",

    fn store(self: *Without) render.symbols.SymbolStore {
        return .{ .ptr = self, .vtable = &.{ .get = get, .getPattern = getPattern } };
    }
    fn get(ctx: *anyopaque, name: []const u8) ?*const render.symbols.Symbol {
        const self: *Without = @ptrCast(@alignCast(ctx));
        return if (std.mem.eql(u8, name, self.id) or std.mem.eql(u8, name, self.sign)) null else self.all.get(name);
    }
    fn getPattern(ctx: *anyopaque, name: []const u8, px_per_mm: f32) ?*const render.canvas.Pattern {
        const self: *Without = @ptrCast(@alignCast(ctx));
        return if (std.mem.eql(u8, name, self.id)) null else self.all.getPattern(name, px_per_mm);
    }
};

const Draw = struct {
    a: std.mem.Allocator,
    colors: *render.resolve.Colors,
    reader: *engine.pmtiles.Reader,
    cov: ?engine.scene.coverage.ChartCoverage,
    p: *const Look,

    /// The picture as PPM. `hide` is a line style that the picture leaves out.
    fn picture(d: Draw, store: render.symbols.SymbolStore, hide: ?[]const u8) ![]const u8 {
        const a = d.a;
        const p = d.p;
        var ps = render.pixel.PixelSurface.initView(a, d.colors, .day, &p.settings, p.zoom, p.lat, view_w, view_h, @floatCast(engine.tile.viewTilePx(p.zoom)), engine.tile.EXTENT);
        ps.store = store;
        ps.output = .ppm;
        const level = views.Chart.ViewLevel.of(p.zoom, d.reader.header.max_zoom);
        ps.setStretch(level.stretch);
        var vt = engine.scene.ViewTiles.initAt(p.lon, p.lat, level.z, view_w, view_h, ps.px_per_tile * level.stretch);
        ps.world_origin = vt.worldOrigin();
        const all = vt;
        const surf = ps.asSurface();
        try surf.beginScene(vt.z);
        while (vt.next()) |t| {
            const bytes = (try d.reader.getTile(a, t.z, t.x, t.y)) orelse continue;
            const layers = if (d.reader.header.tile_type == .mlt)
                try engine.mlt.decodeFor(a, bytes, surf.wantsFar())
            else
                try engine.mvt.decode(a, bytes);
            if (hide) |id| for (layers) |*layer| {
                var n: usize = 0;
                for (layer.features) |f| {
                    if (hasStyle(f.properties, id)) continue;
                    layer.features[n] = f;
                    n += 1;
                }
                layer.features = layer.features[0..n];
            };
            ps.setOrigin(t.origin_x, t.origin_y);
            try engine.scene.replayTile(a, surf, layers);
        }
        try views.drawArchiveSigns(a, &ps, d.reader, if (d.cov) |c| c.cov1 else &.{}, if (d.cov) |c| c.cscl else 0, all, p.lon, p.lat, view_w, view_h);
        return surf.endScene(a);
    }
};

fn hasStyle(props: anytype, id: []const u8) bool {
    for (props) |prop| {
        if (std.mem.eql(u8, prop.key, "ls_style") and prop.value == .string and std.mem.eql(u8, prop.value.string, id)) return true;
    }
    return false;
}

/// Where two pictures differ: the count of the pixels, and the px from the middle
/// to the centre of them.
const Found = struct { n: u32 = 0, dx: i32 = 0, dy: i32 = 0 };

/// Looks for the item in two PPM pictures of the same size, one with it and one
/// without it. It is on the place when a pixel differs within `radius` px of the
/// middle. If not, it is around the nearest pixel that differs.
fn find(one: []const u8, two: []const u8, w: i32, h: i32, radius: i32) Found {
    const size: usize = @intCast(w * h * 3);
    if (one.len < size or two.len < size) return .{};
    const p = one[one.len - size ..];
    const q = two[two.len - size ..];
    const here = around(p, q, w, h, 0, 0, radius);
    if (here.n > 0) return .{ .n = here.n };
    var near: ?[2]i32 = null;
    var y: i32 = 0;
    while (y < h) : (y += 1) {
        var x: i32 = 0;
        while (x < w) : (x += 1) {
            if (same(p, q, w, x, y)) continue;
            const at = [2]i32{ x - @divTrunc(w, 2), y - @divTrunc(h, 2) };
            if (near == null or at[0] * at[0] + at[1] * at[1] < near.?[0] * near.?[0] + near.?[1] * near.?[1]) near = at;
        }
    }
    const at = near orelse return .{};
    return around(p, q, w, h, at[0], at[1], radius);
}

fn same(p: []const u8, q: []const u8, w: i32, x: i32, y: i32) bool {
    const at: usize = @intCast((y * w + x) * 3);
    return std.mem.eql(u8, p[at..][0..3], q[at..][0..3]);
}

/// The pixels that differ in a circle, and the middle of the box around them.
fn around(p: []const u8, q: []const u8, w: i32, h: i32, cx: i32, cy: i32, radius: i32) Found {
    var n: u32 = 0;
    var box = [4]i32{ std.math.maxInt(i32), std.math.maxInt(i32), std.math.minInt(i32), std.math.minInt(i32) };
    var y: i32 = 0;
    while (y < h) : (y += 1) {
        var x: i32 = 0;
        while (x < w) : (x += 1) {
            const dx = x - @divTrunc(w, 2);
            const dy = y - @divTrunc(h, 2);
            if ((dx - cx) * (dx - cx) + (dy - cy) * (dy - cy) > radius * radius or same(p, q, w, x, y)) continue;
            n += 1;
            box = .{ @min(box[0], dx), @min(box[1], dy), @max(box[2], dx), @max(box[3], dy) };
        }
    }
    if (n == 0) return .{};
    return .{ .n = n, .dx = @divTrunc(box[0] + box[2], 2), .dy = @divTrunc(box[1] + box[3], 2) };
}

/// The place that is `dx` and `dy` px from a place.
fn moved(lon: f64, lat: f64, zoom: f64, dx: i32, dy: i32) [2]f64 {
    if (dx == 0 and dy == 0) return .{ lon, lat };
    const px = 256 * @exp2(zoom);
    const y = engine.tile.lonLatToWorld(lon, lat)[1] + @as(f64, @floatFromInt(dy)) / px;
    return .{
        lon + @as(f64, @floatFromInt(dx)) / px * 360,
        std.math.radiansToDegrees(std.math.atan(std.math.sinh(std.math.pi * (1 - 2 * y)))),
    };
}

/// `tile57 cases drawn`: draws each place with the item and without it, and
/// writes how many pixels change, where the item is, and whether the chart is
/// withdrawn. A symbol of an area can stand beside its place, in a row with the
/// others, and a depth label has its own place on the line.
fn drawn(io: std.Io, a: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len != 4) return usageErr("tile57 cases drawn needs one file with the places");
    const text = common.readFile(io, a, args[3]);
    var buf: [64 * 1024]u8 = undefined;
    var fw = std.Io.File.stdout().writer(io, &buf);
    const w = &fw.interface;

    var colors = try render.resolve.Colors.init(a, catalog.colorprofile[0].bytes);
    var css: []const u8 = "";
    for (catalog.css) |e| {
        if (std.mem.eql(u8, e.name, "daySvgStyle")) css = e.bytes;
    }
    const symbols = try a.alloc(sprite.SvgSrc, catalog.symbols.len);
    for (catalog.symbols, symbols) |e, *s| s.* = .{ .id = e.name, .svg = e.bytes };
    const fills = try a.alloc(sprite.AreaFillSrc, catalog.areafills.len);
    for (catalog.areafills, fills) |e, *s| s.* = .{ .id = e.name, .xml = e.bytes };
    const store = try sprite.CatalogStore.init(a, symbols, fills, css);
    defer store.deinit();
    try views.registerLinestyles();

    var open: []const u8 = "";
    var data: []const u8 = "";
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var p = parsePlace(line) orelse return usageErr("a line of the places is ARCHIVE KIND ID LON LAT ZOOM and SETTING=VALUE, with a tab between two fields");
        if (!std.mem.eql(u8, open, p.archive)) {
            data = common.readFile(io, a, p.archive);
            open = p.archive;
        }
        _ = arena.reset(.retain_capacity);
        const aa = arena.allocator();
        var reader = engine.pmtiles.Reader.init(aa, data) catch |e| common.fail(p.archive, e);
        const d = Draw{ .a = aa, .colors = &colors, .reader = &reader, .cov = views.decodedCoverageFromArchive(aa, data) catch null, .p = &p };
        var without = Without{ .all = store.asStore(), .id = p.id };
        if (p.kind == .p) for (fills) |f| {
            if (std.mem.eql(u8, f.id, p.id)) without.sign = engine.scene.areasigns.symbolOf(f.xml) orelse "";
        };
        // The picture around the new place must have the item too.
        var n: u32 = 0;
        for (0..3) |_| {
            const with = try d.picture(store.asStore(), null);
            const less = try d.picture(without.store(), if (p.kind == .l) p.id else null);
            const f = find(with, less, view_w, view_h, reach(p.kind));
            if (f.n == 0) break;
            if (f.dx == 0 and f.dy == 0) {
                n = f.n;
                break;
            }
            p.lon, p.lat = moved(p.lon, p.lat, p.zoom, f.dx, f.dy);
        }
        try w.print("{d}\t{d:.6}\t{d:.6}\t{d}\n", .{ n, p.lon, p.lat, @intFromBool(d.cov != null and d.cov.?.cancelled) });
    }
    try w.flush();
}

test "a line of the places has its settings, and a wrong one has none" {
    const p = parsePlace("A.pmtiles\ts\tSOUNDS54\t-80.1\t25.7\t16\tsafety_depth=30\tdisplay_other=1\tboundary_style=plain").?;
    try std.testing.expectEqualStrings("SOUNDS54", p.id);
    try std.testing.expectEqual(Kind.s, p.kind);
    try std.testing.expectEqual(30, p.settings.safety_depth);
    try std.testing.expect(p.settings.display_other and p.settings.boundary_style == .plain);
    for ([_][]const u8{ "A\ts\tX\t1\t2", "A\tq\tX\t1\t2\t3", "A\ts\tX\t1\tb\t3", "A\ts\tX\t1\t2\t3\tno_such=1", "A\ts\tX\t1\t2\t3\tdisplay_other=2", "A\ts\tX\t1\t2\t3\tdisplay_other" }) |bad| {
        try std.testing.expectEqual(@as(?Look, null), parsePlace(bad));
    }
}

test "an item is on its place, or around the nearest change" {
    var one: [3 + 21 * 21 * 3]u8 = @splat(0);
    var two = one;
    const px = struct {
        fn at(x: usize, y: usize) usize {
            return 3 + (y * 21 + x) * 3;
        }
    }.at;
    two[0] = 1; // the header
    try std.testing.expectEqual(Found{}, find(&one, &two, 21, 21, 3));
    two[px(0, 0)] = 1; // a corner
    two[px(17, 10)] = 1;
    two[px(19, 10)] = 1;
    try std.testing.expectEqual(Found{ .n = 2, .dx = 8, .dy = 0 }, find(&one, &two, 21, 21, 3));
    two[px(11, 10)] = 1; // beside the middle
    try std.testing.expectEqual(Found{ .n = 1 }, find(&one, &two, 21, 21, 3));
}

test "a move in px goes the same way back" {
    const at = moved(-71.5, 41.25, 14, 40, -30);
    try std.testing.expect(at[0] > -71.5 and at[1] > 41.25);
    const back = moved(at[0], at[1], 14, -40, 30);
    try std.testing.expectApproxEqAbs(-71.5, back[0], 1e-9);
    try std.testing.expectApproxEqAbs(41.25, back[1], 1e-9);
}

// ---- ground ----------------------------------------------------------------

const Ground = enum { LANDA, DEPIT, DEPVS, DEPMS, DEPMD, DEPDW };
const n_ground = 6;

/// The depth band of a depth area with the shallowest depth d, with the
/// contours of the default mariner settings: shallow 2 m, safety 10 m, deep
/// 30 m.
fn depthBand(d: f64) Ground {
    if (d < 0) return .DEPIT;
    if (d < 2) return .DEPVS;
    if (d < 10) return .DEPMS;
    if (d < 30) return .DEPMD;
    return .DEPDW;
}

/// The S-101 feature classes whose features stand on land, and those near
/// the shore. Any other class is on medium-deep water, except the classes of
/// open sea.
const land_classes = [_][]const u8{
    "AirportAirfield",    "Building",     "BuiltUpArea",   "Canal",        "Checkpoint",           "CoastGuardStation",
    "Coastline",          "Conveyor",     "Crane",         "Dam",          "Dyke",                 "FenceWall",
    "FortifiedStructure", "Helipad",      "Lake",          "LandArea",     "LandElevation",        "Landmark",
    "LandRegion",         "LogPond",      "RadarStation",  "RadioStation", "Railway",              "Rapids",
    "RescueStation",      "River",        "Road",          "Runway",       "SignalStationTraffic", "SignalStationWarning",
    "SiloTank",           "SlopeTopline", "SlopingGround", "Spring",       "Tunnel",               "Vegetation",
    "Waterfall",
};
const shore_classes = [_][]const u8{
    "Berth",                 "Bollard",         "DockArea",           "Dolphin",     "DryDock", "FloatingDock",
    "Gridiron",              "HarbourFacility", "Hulk",               "MooringArea", "Pile",    "Pontoon",
    "ShorelineConstruction", "SLCONS04",        "SmallCraftFacility", "Causeway",
};
const deep_classes = [_][]const u8{
    "ArchipelagicSeaLane",    "ArchipelagicSeaLaneArea",  "ArchipelagicSeaLaneAxis", "ContiguousZone",        "ContinentalShelfArea",
    "DeepWaterRoute",         "DeepWaterRouteCentreline", "DeepWaterRoutePart",      "ExclusiveEconomicZone", "OffshorePlatform",
    "OffshoreProductionArea", "TerritorialSeaArea",
};
/// Rule modules that are not a feature class.
const framework = [_][]const u8{ "Default", "main", "PortrayalAPI", "PortrayalModel", "S100Scripting", "S101AttributeSupport", "Chart1Feature" };

fn inList(list: []const []const u8, name: []const u8) bool {
    for (list) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

fn classGround(class: []const u8) Ground {
    if (inList(&land_classes, class)) return .LANDA;
    if (inList(&shore_classes, class)) return .DEPVS;
    if (inList(&deep_classes, class)) return .DEPDW;
    return .DEPMD;
}

const Tally = struct { n: [n_ground]u32 = @splat(0) };

fn best(t: Tally) ?Ground {
    var bi: ?usize = null;
    for (t.n, 0..) |v, k| if (v > 0 and (bi == null or v > t.n[bi.?])) {
        bi = k;
    };
    return if (bi) |k| @fromBackingInt(@intCast(k)) else null;
}

const Place = struct { key: []const u8, lon: f64, lat: f64 };

fn ground(io: std.Io, a: std.mem.Allocator, args: []const [:0]const u8) !void {
    var index_path: ?[]const u8 = null;
    var manifest_path: ?[]const u8 = null;
    var out_path: ?[]const u8 = null;
    var paths: std.ArrayList([]const u8) = .empty;
    var i: usize = 3;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--index") or std.mem.eql(u8, arg, "--manifest") or std.mem.eql(u8, arg, "-o")) {
            i += 1;
            if (i >= args.len) return usageErr("--index, --manifest, and -o need a file");
            if (arg[1] == 'o') {
                out_path = args[i];
            } else if (arg[2] == 'm') {
                manifest_path = args[i];
            } else index_path = args[i];
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return usageErr("unknown flag");
        } else try paths.append(a, arg);
    }
    const ip = index_path orelse return usageErr("tile57 cases ground needs --index FILE");
    const text = common.readFile(io, a, ip);
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, a, text, .{});
    if (parsed != .array) return error.BadIndex;

    // The items in index order, and the places of each chart.
    var keys: std.ArrayList([]const u8) = .empty;
    var tallies: std.StringArrayHashMapUnmanaged(Tally) = .empty;
    var by_chart: std.StringArrayHashMapUnmanaged(std.ArrayList(Place)) = .empty;
    for (parsed.array.items) |it| {
        if (it != .object) continue;
        const kind = (it.object.get("kind") orelse continue).string;
        const id = (it.object.get("id") orelse continue).string;
        const key = try std.fmt.allocPrint(a, "{s}\x00{s}", .{ kind, id });
        try keys.append(a, key);
        try tallies.put(a, key, .{});
        const cs = it.object.get("cases") orelse continue;
        if (cs != .array) continue;
        for (cs.array.items) |c| {
            const chart = (c.object.get("chart") orelse continue).string;
            const lon = numOf(c.object.get("lon") orelse continue);
            const lat = numOf(c.object.get("lat") orelse continue);
            const gop = try by_chart.getOrPut(a, chart);
            if (!gop.found_existing) gop.value_ptr.* = .empty;
            try gop.value_ptr.append(a, .{ .key = key, .lon = lon, .lat = lat });
        }
    }

    // The items with no case, from the manifest.
    if (manifest_path) |mp| {
        const mtext = common.readFile(io, a, mp);
        const m = try std.json.parseFromSliceLeaky(std.json.Value, a, mtext, .{});
        if (m == .object) if (m.object.get("uncovered")) |un| if (un == .array) for (un.array.items) |it| {
            if (it != .object) continue;
            const k = (it.object.get("kind") orelse continue).string;
            const id = (it.object.get("id") orelse continue).string;
            const kind: []const u8 = if (std.mem.eql(u8, k, "s")) "symbol" else if (std.mem.eql(u8, k, "l")) "linestyle" else "pattern";
            const key = try std.fmt.allocPrint(a, "{s}\x00{s}", .{ kind, id });
            const gop = try tallies.getOrPut(a, key);
            if (gop.found_existing) continue;
            gop.value_ptr.* = .{};
            try keys.append(a, key);
        };
    }

    for (paths.items) |path| {
        const name = std.fs.path.stem(path);
        const places = by_chart.get(name) orelse continue;
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        groundChart(io, arena.allocator(), path, places.items, &tallies) catch |e| {
            std.debug.print("cases ground: {s}: {s}\n", .{ path, @errorName(e) });
        };
    }

    // The rules fallback: the classes whose rule names the item.
    var rule_names: std.ArrayList([]const u8) = .empty;
    var rule_srcs: std.ArrayList([]const u8) = .empty;
    for (rules_registry.entries) |e| {
        if (inList(&framework, e.name)) continue;
        try rule_names.append(a, e.name);
        try rule_srcs.append(a, e.bytes);
    }

    var buf: [64 * 1024]u8 = undefined;
    var file: ?std.Io.File = null;
    defer if (file) |f| f.close(io);
    var fw = if (out_path) |op| blk: {
        file = try std.Io.Dir.cwd().createFile(io, op, .{});
        break :blk file.?.writer(io, &buf);
    } else std.Io.File.stdout().writer(io, &buf);
    const w = &fw.interface;
    var from_cases: usize = 0;
    var from_rules: usize = 0;
    var none: usize = 0;
    try w.writeAll("{\n  \"note\": \"Written by tile57 cases ground. The ground under each item: LANDA, or a depth band. The source is cases (the areas under the real cases) or rules (the S-101 classes that draw the item).\",\n  \"items\": [");
    var first = true;
    for (keys.items) |key| {
        const sep = std.mem.indexOfScalar(u8, key, 0).?;
        const kind = key[0..sep];
        const id = key[sep + 1 ..];
        var g = best(tallies.get(key).?);
        var source: []const u8 = "cases";
        const n = tallies.get(key).?.n;
        if (g == null) {
            var t: Tally = .{};
            for (rule_names.items, rule_srcs.items) |rn, src| {
                if (namesItem(src, id)) t.n[@backingInt(classGround(rn))] += 1;
            }
            g = best(t);
            source = "rules";
        }
        const gg = g orelse {
            none += 1;
            continue;
        };
        if (std.mem.eql(u8, source, "cases")) from_cases += 1 else from_rules += 1;
        try w.print("{s}\n    {{\"kind\": \"{s}\", \"id\": \"{s}\", \"ground\": \"{s}\", \"source\": \"{s}\"", .{ if (first) "" else ",", kind, id, @tagName(gg), source });
        if (std.mem.eql(u8, source, "cases")) try w.print(", \"counts\": [{d}, {d}, {d}, {d}, {d}, {d}]", .{ n[0], n[1], n[2], n[3], n[4], n[5] });
        try w.writeAll("}");
        first = false;
    }
    try w.writeAll("\n  ]\n}\n");
    try w.flush();
    std.debug.print("cases ground: {d} items from cases, {d} from rules, {d} with neither\n", .{ from_cases, from_rules, none });
}

fn numOf(v: std.json.Value) f64 {
    return switch (v) {
        .float => |f| f,
        .integer => |n| @floatFromInt(n),
        else => 0,
    };
}

/// True when a rule source names the item as a quoted ID, as in
/// 'BOYLAT13' or "BOYLAT13", or after a colon, as in 'PointInstruction:BOYLAT13'.
fn namesItem(src: []const u8, id: []const u8) bool {
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, src, from, id)) |at| {
        from = at + 1;
        const before = if (at > 0) src[at - 1] else ' ';
        const after = if (at + id.len < src.len) src[at + id.len] else ' ';
        const ok_before = before == '\'' or before == '"' or before == ':';
        const ok_after = !std.ascii.isAlphanumeric(after) and after != '_';
        if (ok_before and ok_after) return true;
    }
    return false;
}

fn groundChart(io: std.Io, a: std.mem.Allocator, path: []const u8, places: []const Place, tallies: *std.StringArrayHashMapUnmanaged(Tally)) !void {
    var cell = (try common.openChart(io, a, std.Io.Dir.cwd(), path, true)).cell;
    defer cell.deinit();
    const Area = struct { g: Ground, rings: [][]s57.LonLat, box: [4]f64 };
    var areas: std.ArrayList(Area) = .empty;
    for (cell.features) |f| {
        if (f.prim != 3) continue;
        const g: Ground = switch (f.objl) {
            OBJL_LNDARE => .LANDA,
            OBJL_DEPARE, OBJL_DRGARE => depthBand(std.fmt.parseFloat(f64, std.mem.trim(u8, f.attr(DRVAL1) orelse "0", " ")) catch 0),
            else => continue,
        };
        const rings = cell.geometryParts(a, f) catch continue;
        var box = [4]f64{ 1e9, 1e9, -1e9, -1e9 };
        for (rings) |r| for (r) |p| {
            box = .{ @min(box[0], p.lon()), @min(box[1], p.lat()), @max(box[2], p.lon()), @max(box[3], p.lat()) };
        };
        try areas.append(a, .{ .g = g, .rings = rings, .box = box });
    }
    for (places) |pl| {
        // Land wins over a depth area at the same place.
        var got: ?Ground = null;
        for (areas.items) |ar| {
            if (pl.lon < ar.box[0] or pl.lon > ar.box[2] or pl.lat < ar.box[1] or pl.lat > ar.box[3]) continue;
            if (!s57.pointInRingsEvenOdd(pl.lon, pl.lat, ar.rings)) continue;
            if (got == null or ar.g == .LANDA) got = ar.g;
            if (ar.g == .LANDA) break;
        }
        const g = got orelse continue;
        tallies.getPtr(pl.key).?.n[@backingInt(g)] += 1;
    }
}
