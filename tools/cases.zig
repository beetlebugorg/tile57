//! `tile57 cases index <cell.000>...` portrays each chart and lists where
//! each catalogue item draws. An item is a symbol (a PointInstruction), a line
//! style (a LineInstruction) or an area pattern (an AreaFillReference). The
//! catalogue page uses this list to find real places that show each item.
//!
//! The output is tab-separated text on stdout, one record for each line:
//!
//!   C <chart> <edition> <update> <scale> <west> <south> <east> <north>
//!   I <chart> <kind> <item> <count>
//!   X <chart> <kind> <item> <lon> <lat> <scamin> <prim> <variant> [<gray> <view lon> <view lat>]
//!
//! `kind` is `s`, `l` or `p`. `variant` is the portrayal pass that drew the
//! item: `base`, `plain` (plain boundaries), `simplified` (simplified
//! symbols) or `lights`. The C and I records come always. The X records come
//! only with --instances, at most --max N for each item of a chart (default
//! 50), spread over the chart's instances.
//!
//! With --view WxH, each X record has the center of a view of W x H px at the
//! largest zoom of the chart's band (at most 16, 512 px tiles), and the part
//! of that view that is gray, from 0 to 1. The center is the place, or the
//! nearest point that keeps the view inside the data of the chart
//! (viewfit.zig). The pattern NODATA03 marks an unsurveyed area, which is gray:
//! its views stay on such an area. The kept instances are first those with no gray around the
//! place, then the others.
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
const rules_registry = @import("rules_registry");
const common = @import("common.zig");
const usageErr = common.usageErr;
const viewfit = @import("viewfit.zig");

const s57 = engine.s57;
const instructions = engine.s101_instructions;

const SCAMIN: u16 = 133;
const DRVAL1: u16 = 87;
const OBJL_DEPARE: u16 = 42;
const OBJL_DRGARE: u16 = 46;
const OBJL_LNDARE: u16 = 71;
const OBJL_UNSARE: u16 = 154;
/// The largest zoom of a case, and the least distance in px of a place from
/// the edges of its view. A place with no gray-free view at the first
/// distance tries the second.
const view_max_zoom = 16;
/// The pattern of an unsurveyed area. The fill of the area is gray, so the
/// gray part of its views counts only what is outside the data of the chart.
const unsurveyed_item = "p:NODATA03";
const view_keep = [2]f64{ 48, 12 };

const Kind = enum(u8) { s = 's', l = 'l', p = 'p' };

const Inst = struct { lon: f64, lat: f64, scamin: []const u8, prim: u8, variant: []const u8, fit: ?viewfit.Fit = null };

const Item = struct {
    count: u32 = 0,
    insts: std.ArrayList(Inst) = .empty,
};

pub fn run(io: std.Io, a: std.mem.Allocator, args: []const [:0]const u8) !void {
    if (args.len >= 3 and std.mem.eql(u8, args[2], "ground")) return ground(io, a, args);
    if (args.len < 3 or !std.mem.eql(u8, args[2], "index")) return usageErr("tile57 cases needs the subcommand index or ground");
    var with_insts = false;
    var max_insts: usize = 50;
    var rules_flag: ?[]const u8 = null;
    var view: ?[2]f64 = null;
    var paths: std.ArrayList([]const u8) = .empty;
    var i: usize = 3;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--instances")) {
            with_insts = true;
        } else if (std.mem.eql(u8, arg, "--view")) {
            i += 1;
            if (i >= args.len) return usageErr("--view needs a size WxH");
            view = viewSize(args[i]) orelse return usageErr("--view needs a size WxH, each side from 1 to 4096");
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
        indexChart(io, arena.allocator(), path, rules, with_insts, max_insts, view, w) catch |e| {
            try w.print("F\t{s}\t{s}\n", .{ path, @errorName(e) });
        };
        try w.flush();
    }
}

fn viewSize(text: []const u8) ?[2]f64 {
    const x = std.mem.indexOfScalar(u8, text, 'x') orelse return null;
    const w = std.fmt.parseInt(u16, text[0..x], 10) catch return null;
    const h = std.fmt.parseInt(u16, text[x + 1 ..], 10) catch return null;
    if (w < 1 or h < 1 or w > 4096 or h > 4096) return null;
    return .{ @floatFromInt(w), @floatFromInt(h) };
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

fn indexChart(io: std.Io, a: std.mem.Allocator, path: []const u8, rules: []const u8, with_insts: bool, max_insts: usize, view: ?[2]f64, w: *std.Io.Writer) !void {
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
    if (with_insts) if (view) |size| {
        const zoom = @min(view_max_zoom, engine.bake_enc.bandZooms(engine.bake_enc.bandOf(info.scale)).max);
        var cov: viewfit.Coverage = .{ .zoom = zoom, .w = size[0], .h = size[1] };
        for (cell.mcovrCoverage(a)) |rings| try cov.add(a, .covered, rings);
        for (cell.features) |f| {
            if (f.objl != OBJL_UNSARE) continue;
            try cov.add(a, .unsurveyed, cell.areaGeometryParts(a, f) catch continue);
        }
        // Many items draw at one place.
        var fits: std.AutoHashMapUnmanaged([2]u64, viewfit.Fit) = .empty;
        const all = cov.withUnsurveyed();
        for (items.keys(), items.values()) |key, *it| {
            if (std.mem.eql(u8, key, unsurveyed_item)) {
                // The middle of the box of an area can be outside the area.
                // Such a place does not show the pattern.
                var n: usize = 0;
                for (it.insts.items) |x| {
                    const at = viewfit.worldPx(x.lon, x.lat, zoom);
                    if (!cov.isUnsurveyed(at)) continue;
                    var fit = try all.fit(std.heap.page_allocator, at, view_keep[0]);
                    fit.center = if (fit.moved) viewfit.lonLat(fit.center, zoom) else .{ x.lon, x.lat };
                    it.insts.items[n] = x;
                    it.insts.items[n].fit = fit;
                    n += 1;
                }
                it.insts.shrinkRetainingCapacity(n);
            } else for (it.insts.items) |*x| {
                const gop = try fits.getOrPut(a, .{ @bitCast(x.lon), @bitCast(x.lat) });
                if (!gop.found_existing) {
                    const at = viewfit.worldPx(x.lon, x.lat, zoom);
                    for (view_keep) |keep| {
                        gop.value_ptr.* = try cov.fit(std.heap.page_allocator, at, keep);
                        if (gop.value_ptr.gray == 0) break;
                    }
                }
                var fit = gop.value_ptr.*;
                fit.center = if (fit.moved) viewfit.lonLat(fit.center, zoom) else .{ x.lon, x.lat };
                x.fit = fit;
            }
            // A stable sort: the places with no move come first, then those
            // with a view with no gray, each in the order of the chart.
            std.mem.sort(Inst, it.insts.items, {}, struct {
                fn rank(x: Inst) u8 {
                    return if (x.fit.?.gray > 0) 2 else @intFromBool(x.fit.?.moved);
                }
                fn lt(_: void, x: Inst, y: Inst) bool {
                    return rank(x) < rank(y);
                }
            }.lt);
        }
    };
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
        // Spread the kept instances over the whole list, or over the
        // places with no move when these are enough.
        var n = it.insts.items.len;
        if (view != null) {
            var whole: usize = 0;
            for (it.insts.items) |x| {
                if (x.fit.?.moved or x.fit.?.gray > 0) break;
                whole += 1;
            }
            if (whole >= max_insts) n = whole;
        }
        const keep = @min(n, max_insts);
        for (0..keep) |j| {
            const x = it.insts.items[j * n / keep];
            try w.print("X\t{s}\t{c}\t{s}\t{d:.6}\t{d:.6}\t{s}\t{d}\t{s}", .{ name, key[0], key[2..], x.lon, x.lat, x.scamin, x.prim, x.variant });
            // A gray part that rounds to 0 is still gray. The center has the
            // digits of the place, so the two are equal without a move.
            if (x.fit) |f| try w.print("\t{d:.4}\t{d:.6}\t{d:.6}", .{ if (f.gray > 0) @max(f.gray, 0.0001) else 0, f.center[0], f.center[1] });
            try w.writeByte('\n');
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
/// and the bounding-box center of an area.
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
    var lo = [2]f64{ 1e9, 1e9 };
    var hi = [2]f64{ -1e9, -1e9 };
    for (parts) |part| for (part) |p| {
        lo = .{ @min(lo[0], p.lon()), @min(lo[1], p.lat()) };
        hi = .{ @max(hi[0], p.lon()), @max(hi[1], p.lat()) };
    };
    if (lo[0] > hi[0]) return null;
    return .{ (lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2 };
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
