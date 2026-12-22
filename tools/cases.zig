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
//! `tile57 cases ground --index FILE [--manifest FILE] [-o FILE] <cell.000>...` gives each
//! item its typical ground: LANDA, or the depth band DEPIT, DEPVS, DEPMS,
//! DEPMD or DEPDW. It reads the case index of scripts/catalogue-cases.sh,
//! finds the land or depth area under each case on the given charts, and
//! takes the most common ground. An item with no case, from the `uncovered`
//! list of the manifest, gets the ground of the S-101 rules that draw it. The output is JSON.
//!
//! `tile57 cases check FILE` reads the view of each case in FILE from its
//! baked archive and prints whether the view shows the item. See `check`.
//!
//! The charts come from the command line only. A chart that does not parse
//! gives one `F <path> <error>` record and the run goes on.

const std = @import("std");
const engine = @import("engine");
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
    if (args.len >= 3 and std.mem.eql(u8, args[2], "check")) return check(io, a, args);
    if (args.len < 3 or !std.mem.eql(u8, args[2], "index")) return usageErr("tile57 cases needs the subcommand index, ground, or check");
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

fn readUpdates(io: std.Io, a: std.mem.Allocator, base_path: []const u8) ![]const []const u8 {
    const stem = base_path[0 .. base_path.len - 3];
    var list: std.ArrayList([]const u8) = .empty;
    var n: u32 = 1;
    var misses: u32 = 0;
    while (n < 1000 and misses < 20) : (n += 1) {
        const p = try std.fmt.allocPrint(a, "{s}{d:0>3}", .{ stem, n });
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, p, a, .unlimited) catch {
            misses += 1;
            continue;
        };
        misses = 0;
        try list.append(a, bytes);
    }
    return list.items;
}

fn indexChart(io: std.Io, a: std.mem.Allocator, path: []const u8, rules: []const u8, with_insts: bool, max_insts: usize, w: *std.Io.Writer) !void {
    if (!std.mem.endsWith(u8, path, ".000")) return error.NotABaseCell;
    const base = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .unlimited);
    const updates = try readUpdates(io, a, path);
    const info = s57.peekCellInfo(a, base, updates) orelse return error.BadCell;
    var cell = try s57.parseCellWithUpdates(a, base, updates);
    defer cell.deinit();
    const b = info.bounds orelse [4]f64{ 0, 0, 0, 0 };
    const name = if (info.name.len > 0) info.name else std.fs.path.stem(path);
    try w.print("C\t{s}\t{s}\t{s}\t{d}\t{d:.5}\t{d:.5}\t{d:.5}\t{d:.5}\n", .{ name, info.edition, info.update, info.scale, b[0], b[1], b[2], b[3] });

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
    const pos = position(a, cell, f, kind) orelse return;
    try gop.value_ptr.insts.append(a, .{ .lon = pos[0], .lat = pos[1], .scamin = f.attr(SCAMIN) orelse "", .prim = f.prim, .variant = variant });
}

/// A point on the drawing of the feature: the node of a point, the middle of
/// the longest segment of a line, and a point inside an area. A line style of
/// an area draws on its edge, so `kind` l gives a point on the edge, and only
/// on a part of the edge that the chart draws.
fn position(a: std.mem.Allocator, cell: *s57.Cell, f: s57.Feature, kind: Kind) ?[2]f64 {
    if (f.prim == 1) {
        const p = cell.pointGeometry(f) orelse return null;
        return .{ p.lon(), p.lat() };
    }
    if (f.prim == 2 or kind == .l) {
        const masked = f.prim == 3 and cell.needsDrawableBoundary(f);
        const parts = (if (masked) cell.drawableLineParts(a, f) else cell.geometryParts(a, f)) catch return null;
        return longestMiddle(parts);
    }
    const parts = cell.geometryParts(a, f) catch return null;
    const p = s57.areaRepresentativePoint(a, parts) orelse return null;
    return .{ p.lon(), p.lat() };
}

/// The middle of the longest segment of the parts, away from their corners.
fn longestMiddle(parts: []const []s57.LonLat) ?[2]f64 {
    var longest: f64 = -1;
    var at: ?[2]f64 = null;
    for (parts) |part| {
        if (part.len < 2) continue;
        for (part[0 .. part.len - 1], part[1..]) |p, q| {
            const dx = (q.lon() - p.lon()) * @cos(p.lat() * std.math.pi / 180.0);
            const len = std.math.hypot(dx, q.lat() - p.lat());
            if (len <= longest) continue;
            longest = len;
            at = .{ (p.lon() + q.lon()) / 2, (p.lat() + q.lat()) / 2 };
        }
    }
    return at;
}

test "the place of a line is the middle of its longest segment" {
    const ll = struct {
        fn at(lon: f64, lat: f64) s57.LonLat {
            return .{ .lon_e7 = @intFromFloat(lon * 1e7), .lat_e7 = @intFromFloat(lat * 1e7) };
        }
    }.at;
    var part = [_]s57.LonLat{ ll(0, 0), ll(1, 0), ll(1, 4), ll(0, 4) };
    const p = longestMiddle(&.{&part}).?;
    try std.testing.expectApproxEqAbs(@as(f64, 1), p[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, 2), p[1], 1e-6);
    try std.testing.expect(longestMiddle(&.{}) == null);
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
    const text = try std.Io.Dir.cwd().readFileAlloc(io, ip, a, .unlimited);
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
        const mtext = try std.Io.Dir.cwd().readFileAlloc(io, mp, a, .unlimited);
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
        try w.print("{s}\n    {{\"kind\": \"{s}\", \"id\": \"{s}\", \"ground\": \"{s}\", \"source\": \"{s}\"}}", .{ if (first) "" else ",", kind, id, @tagName(gg), source });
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
    const base = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .unlimited);
    const updates = try readUpdates(io, a, path);
    var cell = try s57.parseCellWithUpdates(a, base, updates);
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

// ---- check -----------------------------------------------------------------

/// The margin of the view, in px, that a mark must be inside of.
const CHECK_MARGIN: f64 = 24;
/// The step of the samples along a line and over an area, in px.
const CHECK_STEP: f64 = 8;
/// The visible samples that a line style or a pattern needs.
const CHECK_MIN_LINE: usize = 4;
const CHECK_MIN_AREA: usize = 16;

/// The result of the check of one case.
const Seen = enum { ok, none, under };

/// One area fill of a view: its rings in world px, and its rank in the
/// paint order.
const Fill = struct { rings: []const []const [2]f64, rank: i64 };

/// `tile57 cases check FILE`: for each line of FILE,
/// `KEY <tab> ARCHIVE <tab> LON <tab> LAT <tab> ZOOM <tab> VARIANT`, it renders
/// nothing but reads the tiles of the view of 512 x 384 px at ZOOM, centered
/// on LON, LAT, and finds the item KEY (`s:ID`, `l:ID` or `p:ID`). It prints
/// the line with a last field: `ok` when the view shows the item, `none` when
/// the item does not draw inside the view, and `under` when it draws there
/// but an opaque area fill of a higher draw order covers each of its marks.
/// A symbol needs its anchor inside the view, a line style a run of 32 px,
/// and a pattern 1000 px², each at 24 px or more from the edge of the view.
fn check(io: std.Io, a: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len != 4) return usageErr("use: tile57 cases check FILE");
    const text = try std.Io.Dir.cwd().readFileAlloc(io, args[3], a, .unlimited);
    var buf: [64 * 1024]u8 = undefined;
    var fw = std.Io.File.stdout().writer(io, &buf);
    const w = &fw.interface;
    var open_path: []const u8 = "";
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    var reader: ?engine.pmtiles.Reader = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        var f = std.mem.splitScalar(u8, line, '\t');
        const key = f.next() orelse continue;
        const path = f.next() orelse continue;
        const lon = std.fmt.parseFloat(f64, f.next() orelse continue) catch continue;
        const lat = std.fmt.parseFloat(f64, f.next() orelse continue) catch continue;
        const z = std.fmt.parseInt(u8, f.next() orelse continue, 10) catch continue;
        const variant = f.next() orelse "base";
        if (key.len < 3 or key[1] != ':') continue;
        if (!std.mem.eql(u8, path, open_path)) {
            if (reader) |*r| r.deinit();
            reader = null;
            _ = arena.reset(.free_all);
            const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, arena.allocator(), .unlimited) catch {
                try w.print("{s}\tnone\n", .{line});
                continue;
            };
            reader = engine.pmtiles.Reader.init(arena.allocator(), bytes) catch null;
            open_path = try a.dupe(u8, path);
        }
        var tmp = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer tmp.deinit();
        const seen = if (reader) |*r| checkView(tmp.allocator(), r, key[0], key[2..], lon, lat, z, variant) catch .none else .none;
        try w.print("{s}\t{s}\n", .{ line, @tagName(seen) });
    }
    try w.flush();
}

fn worldPx(lon: f64, lat: f64, z: u8) [2]f64 {
    const size = 512.0 * std.math.pow(f64, 2, @floatFromInt(z));
    const r = lat * std.math.pi / 180.0;
    const y = (1.0 - @log(@tan(r) + 1.0 / @cos(r)) / std.math.pi) / 2.0;
    return .{ (lon + 180.0) / 360.0 * size, y * size };
}

fn propOf(props: []const engine.mvt.Prop, key: []const u8) ?engine.mvt.Value {
    for (props) |p| if (std.mem.eql(u8, p.key, key)) return p.value;
    return null;
}

fn propInt(props: []const engine.mvt.Prop, key: []const u8, default: i64) i64 {
    const v = propOf(props, key) orelse return default;
    return switch (v) {
        .int => |x| x,
        .uint => |x| @intCast(@min(x, std.math.maxInt(i64))),
        .double => |x| @intFromFloat(x),
        .float => |x| @intFromFloat(x),
        else => default,
    };
}

fn propStr(props: []const engine.mvt.Prop, key: []const u8) []const u8 {
    const v = propOf(props, key) orelse return "";
    return switch (v) {
        .string => |s| s,
        else => "",
    };
}

/// True when the variant pass of the case draws a feature with these props.
/// A tag of 2 is common to all passes; `plain` takes the plain boundaries,
/// `simplified` the simplified points, and `lights` the full sector legs.
fn inVariant(props: []const engine.mvt.Prop, variant: []const u8) bool {
    const bnd = propInt(props, "bnd", 2);
    const pts = propInt(props, "pts", 2);
    const sect = propInt(props, "sect", 2);
    const plain = std.mem.eql(u8, variant, "plain");
    const simplified = std.mem.eql(u8, variant, "simplified");
    const lights = std.mem.eql(u8, variant, "lights");
    if (bnd != 2 and bnd != @as(i64, if (plain) 0 else 1)) return false;
    if (pts != 2 and pts != @as(i64, if (simplified) 1 else 0)) return false;
    if (sect != 2 and sect != @as(i64, if (lights) 1 else 0)) return false;
    return propInt(props, "masked", 0) == 0;
}

/// True when a point feature draws the symbol `id`. The symbol is its
/// symbol name, a glyph of its contour label (`safcon`) or of its sounding
/// (`sym_s`, `sym_g`), or the danger symbol of the deep side (`sym_deep`).
/// The glyphs are lists of symbol names with commas.
fn hasGlyph(props: []const engine.mvt.Prop, id: []const u8) bool {
    for ([_][]const u8{ "symbol_name", "safcon", "sym_s", "sym_g", "sym_deep" }) |key| {
        var it = std.mem.splitScalar(u8, propStr(props, key), ',');
        while (it.next()) |g| if (std.mem.eql(u8, g, id)) return true;
    }
    return false;
}

/// True when a fill token has no transparency: `NAME`, or `NAME,T` with a
/// transparency T of 0.
fn isOpaque(token: []const u8) bool {
    const comma = std.mem.indexOfScalar(u8, token, ',') orelse return token.len > 0;
    const t = std.fmt.parseFloat(f64, std.mem.trim(u8, token[comma + 1 ..], " ")) catch return false;
    return t == 0;
}

/// The paint order of a feature: the display plane first, then the priority.
fn rank(props: []const engine.mvt.Prop) i64 {
    return propInt(props, "display_plane", 0) * 1_000_000 + propInt(props, "display_priority", 0);
}

/// True when the point is inside the rings, by the even-odd rule.
fn inside(rings: []const []const [2]f64, p: [2]f64) bool {
    var in = false;
    for (rings) |ring| {
        if (ring.len < 3) continue;
        var j = ring.len - 1;
        for (ring, 0..) |q, i| {
            const r = ring[j];
            if ((q[1] > p[1]) != (r[1] > p[1]) and
                p[0] < (r[0] - q[0]) * (p[1] - q[1]) / (r[1] - q[1]) + q[0]) in = !in;
            j = i;
        }
    }
    return in;
}

fn checkView(a: std.mem.Allocator, r: *engine.pmtiles.Reader, kind: u8, id: []const u8, lon: f64, lat: f64, z: u8, variant: []const u8) !Seen {
    const c = worldPx(lon, lat, z);
    const lo = [2]f64{ c[0] - 256 + CHECK_MARGIN, c[1] - 192 + CHECK_MARGIN };
    const hi = [2]f64{ c[0] + 256 - CHECK_MARGIN, c[1] + 192 - CHECK_MARGIN };
    const is_mlt = r.header.tile_type == .mlt;
    // The marks of the item (sample points with their rank) and the fills.
    const Mark = struct { p: [2]f64, rank: i64 };
    var marks: std.ArrayList(Mark) = .empty;
    var fills: std.ArrayList(Fill) = .empty;
    var areas: std.ArrayList(Fill) = .empty;
    const x0: u32 = @intFromFloat(@floor((c[0] - 256) / 512));
    const x1: u32 = @intFromFloat(@floor((c[0] + 256) / 512));
    const y0: u32 = @intFromFloat(@floor((c[1] - 192) / 512));
    const y1: u32 = @intFromFloat(@floor((c[1] + 192) / 512));
    var tx = x0;
    while (tx <= x1) : (tx += 1) {
        var ty = y0;
        while (ty <= y1) : (ty += 1) {
            const bytes = (r.getTile(a, z, tx, ty) catch continue) orelse continue;
            if (bytes.len == 0) continue;
            const layers = (if (is_mlt) engine.mlt.decode(a, bytes) else engine.mvt.decode(a, bytes)) catch continue;
            for (layers) |layer| {
                const s = 512.0 / @as(f64, @floatFromInt(layer.extent));
                const ox = @as(f64, @floatFromInt(tx)) * 512.0;
                const oy = @as(f64, @floatFromInt(ty)) * 512.0;
                const is_areas = std.mem.startsWith(u8, layer.name, "areas");
                const is_patterns = std.mem.startsWith(u8, layer.name, "area_patterns");
                const is_lines = std.mem.startsWith(u8, layer.name, "lines");
                const is_points = std.mem.startsWith(u8, layer.name, "point_symbols");
                const is_soundings = std.mem.eql(u8, layer.name, "soundings");
                for (layer.features) |f| {
                    if (!inVariant(f.properties, variant)) continue;
                    const want = switch (kind) {
                        's' => (is_points or is_soundings) and hasGlyph(f.properties, id),
                        'l' => is_lines and std.mem.eql(u8, propStr(f.properties, "ls_style"), id),
                        'p' => is_patterns and std.mem.eql(u8, propStr(f.properties, "pattern_name"), id),
                        else => false,
                    };
                    if (!want and !is_areas) continue;
                    const parts = try a.alloc([]const [2]f64, f.parts.len);
                    for (f.parts, 0..) |part, i| {
                        const pts = try a.alloc([2]f64, part.len);
                        for (part, 0..) |p, k| pts[k] = .{ ox + @as(f64, @floatFromInt(p.x)) * s, oy + @as(f64, @floatFromInt(p.y)) * s };
                        parts[i] = pts;
                    }
                    const rk = rank(f.properties);
                    if (is_areas) {
                        if (isOpaque(propStr(f.properties, "color_token")))
                            try fills.append(a, .{ .rings = parts, .rank = rk });
                        continue;
                    }
                    switch (kind) {
                        's' => for (parts) |part| for (part) |p| try marks.append(a, .{ .p = p, .rank = rk }),
                        'l' => for (parts) |part| {
                            if (part.len < 2) continue;
                            for (part[0 .. part.len - 1], part[1..]) |p, q| {
                                const len = std.math.hypot(q[0] - p[0], q[1] - p[1]);
                                const n: usize = @intFromFloat(@max(1, @ceil(len / CHECK_STEP)));
                                for (0..n) |k| {
                                    const t = @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(n));
                                    try marks.append(a, .{ .p = .{ p[0] + (q[0] - p[0]) * t, p[1] + (q[1] - p[1]) * t }, .rank = rk });
                                }
                            }
                        },
                        else => try areas.append(a, .{ .rings = parts, .rank = rk }),
                    }
                }
            }
        }
    }
    if (kind == 'p') {
        var y = lo[1];
        while (y <= hi[1]) : (y += CHECK_STEP) {
            var x = lo[0];
            while (x <= hi[0]) : (x += CHECK_STEP) {
                for (areas.items) |ar| if (inside(ar.rings, .{ x, y })) {
                    try marks.append(a, .{ .p = .{ x, y }, .rank = ar.rank });
                    break;
                };
            }
        }
    }
    const need: usize = switch (kind) {
        's' => 1,
        'l' => CHECK_MIN_LINE,
        else => CHECK_MIN_AREA,
    };
    var in_view: usize = 0;
    var shown: usize = 0;
    for (marks.items) |m| {
        if (m.p[0] < lo[0] or m.p[0] > hi[0] or m.p[1] < lo[1] or m.p[1] > hi[1]) continue;
        in_view += 1;
        const covered = for (fills.items) |fl| {
            if (fl.rank > m.rank and inside(fl.rings, m.p)) break true;
        } else false;
        if (!covered) shown += 1;
    }
    if (shown >= need) return .ok;
    if (in_view >= need) return .under;
    return .none;
}

test "a point is inside a ring and outside its hole" {
    const outer = [_][2]f64{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 }, .{ 0, 10 } };
    const hole = [_][2]f64{ .{ 4, 4 }, .{ 6, 4 }, .{ 6, 6 }, .{ 4, 6 } };
    const rings = [_][]const [2]f64{ &outer, &hole };
    try std.testing.expect(inside(&rings, .{ 2, 2 }));
    try std.testing.expect(!inside(&rings, .{ 5, 5 }));
    try std.testing.expect(!inside(&rings, .{ 12, 5 }));
}

test "a case reads only the features of its variant pass" {
    const P = engine.mvt.Prop;
    const plain = [_]P{.{ .key = "bnd", .value = .{ .int = 0 } }};
    const symbolized = [_]P{.{ .key = "bnd", .value = .{ .int = 1 } }};
    try std.testing.expect(inVariant(&.{}, "base"));
    try std.testing.expect(inVariant(&symbolized, "base"));
    try std.testing.expect(!inVariant(&plain, "base"));
    try std.testing.expect(inVariant(&plain, "plain"));
    const masked = [_]P{.{ .key = "masked", .value = .{ .int = 1 } }};
    try std.testing.expect(!inVariant(&masked, "base"));
}

test "a glyph list and a fill token" {
    const P = engine.mvt.Prop;
    const sounding = [_]P{.{ .key = "sym_s", .value = .{ .string = "SOUNDS12,SOUNDS21" } }};
    try std.testing.expect(hasGlyph(&sounding, "SOUNDS21"));
    try std.testing.expect(!hasGlyph(&sounding, "SOUNDS2"));
    try std.testing.expect(isOpaque("LANDA"));
    try std.testing.expect(isOpaque("DEPDW,0"));
    try std.testing.expect(!isOpaque("CHBRN,0.75"));
    try std.testing.expect(!isOpaque(""));
}
