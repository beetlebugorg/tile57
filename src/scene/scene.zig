//! The tile engine: S-57 features plus their S-101 portrayal instructions become
//! a tile Surface, then an MVT or MLT vector tile for a given (z, x, y).
//!
//! A cell's features carry S-101 portrayal instructions from the Lua rules (see
//! the `portray` module). This module projects each feature's geometry to tile
//! space, resolves its layer and draw properties, and serializes the result. A
//! `classify()` fallback supplies a small object-class -> S-52 mapping for the
//! few paths that run without portrayal instructions.
//!
//! This module also hosts the banded multi-cell ENC_ROOT baker (`bake_enc`),
//! the engine's batch driver.

const std = @import("std");
const Allocator = std.mem.Allocator;
const s57 = @import("s57");
const numcast = s57.numcast;
const tile = @import("tiles").tile;
const mvt = @import("tiles").mvt;
const mlt = @import("tiles").mlt;
const render = @import("render");
const style = @import("style");
const geometry = @import("geometry"); // `geo` is a common param name here
const rs = render.surface;

/// The banded multi-cell ENC_ROOT -> PMTiles baker (folded in: it is the
/// batch driver of this engine). Re-exported for the CLI + lib root.
pub const bake_enc = @import("bake_enc.zig");
pub const coverage = @import("coverage"); // per-cell coverage sidecar (in PMTiles metadata)
const symins = @import("symins.zig"); // SYMINS02 native fallback (NEWOBJ producer draw ops)

// Light-sector reach (scene/lightreach.zig), re-exported so chart + bake_enc keep
// reaching it through the scene module.
pub const shared_edges = @import("shared_edges.zig"); // S-52 10.3.4.1: one line on a shared edge
const lightreach = @import("lightreach.zig");
pub const LightReach = lightreach.LightReach;
pub const collectLightReach = lightreach.collectLightReach;
pub const lightReachTiles = lightreach.lightReachTiles;
pub const LIGHT_AUG_REACH_TILES = lightreach.LIGHT_AUG_REACH_TILES;

// Complex-linestyle tessellation + registry (scene/linestyle.zig). Exposed so
// chart + bundle register and look up styles through `scene.linestyle`.
pub const linestyle = @import("linestyle.zig");
/// The signs of an area that is too small for its pattern, and their registry.
pub const areasigns = @import("areasigns.zig");

// Baked-tile replay (scene/replay.zig): a decoded tile -> Surface draw calls.
const replay = @import("replay.zig");
pub const replayTile = replay.replayTile;

/// The scale from which an offset sign is in its area.
pub const sign_fit = coverage.sign_fit;

/// Output tile encoding: classic Mapbox Vector Tile, or MapLibre Tile.
pub const TileFormat = enum { mvt, mlt };
const instructions = @import("s101").instructions;
const catalogue = @import("s101").catalogue;
const adapter = @import("s101").adapter;

// S-52 symbol scale the Go baker emits for every point symbol / sounding. The
// style's icon-size = scale / ATLAS_PPU (0.08), so this renders symbols at
// ~0.354 — matching the reference. A scale of 0.08 (icon size 1.0) draws
// symbols ~2.8x too large.
const SYMBOL_SCALE: f64 = @import("render").sndfrm.SYMBOL_SCALE;

// Metres → feet. Soundings are stored + portrayed in metres (S-52/S-101 SNDFRM04 is
// metres-only); this app additionally bakes a feet glyph variant (sym_s_ft/sym_g_ft)
// so the generated style can show soundings in feet when the mariner picks that unit —
// a recreational-chartplotter convenience, not ECDIS behaviour. The feet value runs
// through the same SNDFRM04 glyph composition as metres, so it keeps one decimal place
// for shallow soundings (the depth-contour feet label, mariner.contourLabelField,
// rounds to whole feet — contour valdco values are whole metres).
const M_TO_FT: f64 = @import("render").sndfrm.M_TO_FT;

// S-57 attribute code for SCAMIN (the minimum display scale 1:N, S-57 Appendix A
// attr 133 / S-52 §8.4). Features carrying it are routed to a dedicated *_scamin
// MVT layer so the style can drop them below their 1:N scale; the value travels on
// the feature as the `scamin` property so the style derives the per-feature minzoom.
const ATTR_SCAMIN: u16 = 133;

// Area representative point (where an area's label/symbol is placed) and the
// polygon-geometry helpers live in s57.zig so the portrayal adapter shares them.

const Kind = enum { area, line, skip };
const Class = struct { kind: Kind, name: []const u8, color: []const u8, dash: []const u8 = "solid" };

/// Minimal S-57 object-class -> layer/color mapping (placeholder for S-101).
fn classify(objl: u16) Class {
    return switch (objl) {
        42 => .{ .kind = .area, .name = "DEPARE", .color = "DEPVS" }, // depth area
        46 => .{ .kind = .area, .name = "DRGARE", .color = "DEPVS" }, // dredged area
        71 => .{ .kind = .area, .name = "LNDARE", .color = "LANDA" }, // land area
        119 => .{ .kind = .area, .name = "BUAARE", .color = "CHBRN" }, // built-up area
        30 => .{ .kind = .line, .name = "COALNE", .color = "CSTLN" }, // coastline
        122 => .{ .kind = .line, .name = "SLCONS", .color = "CSTLN" }, // shoreline construction
        43 => .{ .kind = .line, .name = "DEPCNT", .color = "DEPCN", .dash = "solid" }, // depth contour (74 is LNDMRK)
        53 => .{ .kind = .line, .name = "DYKCON", .color = "CSTLN" },
        else => .{ .kind = .skip, .name = "", .color = "" },
    };
}

/// S-52 quaposSolidClass (s101build.go:299): man-made structures drawn with a definite
/// (solid) line regardless of QUAPOS. The approximate-position dashing is for natural
/// features whose charted position is uncertain (depth contours, coastline, rivers) —
/// not engineered structures whose edges often inherit a shared coastline's low-accuracy
/// QUAPOS. Keyed by acronym, like the oracle's map.
fn quaposSolidClass(objl: u16) bool {
    const acr = catalogue.acronymByObjl(objl) orelse return false;
    for ([_][]const u8{ "BRIDGE", "ROADWY", "RAILWY", "CAUSWY", "DAMCON", "GATCON" }) |name| {
        if (std.mem.eql(u8, acr, name)) return true;
    }
    return false;
}

/// True if the S-57 comma-separated list value `csv` contains any of `targets`.
/// (Mirrors adapter.hasListVal; S-57 list attributes are comma-joined.)
fn listHasAny(csv: []const u8, targets: []const i64) bool {
    var it = std.mem.splitScalar(u8, csv, ',');
    while (it.next()) |p| {
        const n = std.fmt.parseInt(i64, std.mem.trim(u8, p, " "), 10) catch continue;
        for (targets) |t| if (n == t) return true;
    }
    return false;
}

// SNDFRM04 glyph composition + the S-52 symbol scale live in the render module
// (render.sndfrm) so the pixel path composes the SAME glyph lists this engine
// bakes into sym_s/sym_g. Aliased here; all call sites unchanged.
const sndfrmSyms = @import("render").sndfrm.syms;
/// SAFCON01's contour-label composition, aliased the same way.
const safconSyms = @import("render").sndfrm.safconSyms;
/// A dredged area's depth text and the split that re-formats it.
const depthText = @import("render").sndfrm.depthText;
const depthTrailer = @import("render").sndfrm.depthTrailer;

/// SNDFRM04 quality flags for the whole feature: swept (TECSOU∈{4,6}, S-101 {4,18}) → B1 ring;
/// low-accuracy (QUASOU∈{3,4,8,9}, no-bottom, or STATUS∈{18}) → C2/C3 ring.
fn soundingQualityFlags(f: s57.Feature) struct { swept: bool, low_acc: bool } {
    const quasou = f.attr(s57.ATTR_QUASOU) orelse "";
    // QUASOU=5 ("no bottom found at the depth shown"): S-65 §2.2.3.3 re-routes such a
    // sounding to the S-101 DepthNoBottomFound feature. SOUNDG bypasses S-101 portrayal
    // here, but DepthNoBottomFound's portrayal is exactly the depth digits + the
    // SNDFRM04 low-accuracy ring with NO NavHazard alert — and this soundings path emits
    // no AlertReference for any sounding. So the re-route is realized by drawing the
    // low-accuracy ring, recognized explicitly for QUASOU=5 (rather than only folded
    // into the generic low-accuracy set) so the no-bottom mark survives changes to it.
    const no_bottom = listHasAny(quasou, &.{5});
    return .{
        .swept = listHasAny(f.attr(s57.ATTR_TECSOU) orelse "", &.{ 4, 6, 18 }),
        .low_acc = no_bottom or listHasAny(quasou, &.{ 3, 4, 8, 9 }) or
            listHasAny(f.attr(s57.ATTR_STATUS) orelse "", &.{18}),
    };
}

/// Append the SNDFRM04 sounding-glyph properties for one depth (metres): the metres
/// safe/general glyph lists (sym_s/sym_g), a FEET variant (sym_s_ft/sym_g_ft) the
/// style swaps in when the mariner selects feet, and the raw metres `depth` the
/// style's safety-depth split compares against. Returns false (nothing appended) when
/// the depth composes to no glyphs. The safety split stays in metres (`depth`); only
/// the displayed digits convert. The metres value follows SNDFRM04 (whole >= 31 m); the
/// feet value is a recreational display shown as WHOLE feet (`whole_feet`), TRUNCATED
/// down so it stays shallow-erring. A 4.5 m obstruction reads "14" (ft, 14.76 floored);
/// a 10 m one reads "32" (ft, 32.8 floored).
fn appendSoundingProps(a: Allocator, props: *std.ArrayList(mvt.Prop), depth_m: f64, swept: bool, low_acc: bool) !bool {
    const sym_s = try sndfrmSyms(a, "SOUNDS", depth_m, swept, low_acc, false);
    if (sym_s.len == 0) return false;
    const sym_g = try sndfrmSyms(a, "SOUNDG", depth_m, swept, low_acc, false);
    const ft = depth_m * M_TO_FT;
    const sym_s_ft = try sndfrmSyms(a, "SOUNDS", ft, swept, low_acc, true);
    const sym_g_ft = try sndfrmSyms(a, "SOUNDG", ft, swept, low_acc, true);
    try props.append(a, .{ .key = "sym_s", .value = .{ .string = sym_s } });
    try props.append(a, .{ .key = "sym_g", .value = .{ .string = sym_g } });
    try props.append(a, .{ .key = "sym_s_ft", .value = .{ .string = sym_s_ft } });
    try props.append(a, .{ .key = "sym_g_ft", .value = .{ .string = sym_g_ft } });
    try props.append(a, .{ .key = "depth", .value = .{ .double = depth_m } });
    return true;
}

/// True for a SNDFRM04 sounding digit-glyph symbol name (SOUNDS* bold/shallow or
/// SOUNDG* faint/deep). Mirrors the oracle's isSoundingName (bake.go:2628).
fn isSoundingName(name: []const u8) bool {
    return std.mem.startsWith(u8, name, "SOUNDS") or std.mem.startsWith(u8, name, "SOUNDG");
}

/// Whether the symbols have the low accuracy ring of SNDFRM04. The rule draws it also for
/// a danger at an approximate position (QUAPOS), which the attributes do not show.
fn hasAccuracyRing(points: []const instructions.Point) bool {
    for (points) |p| {
        if (std.mem.eql(u8, p.symbol, "SOUNDSC3") or std.mem.eql(u8, p.symbol, "SOUNDGC2")) return true;
    }
    return false;
}

/// True for a SAFCON01 depth-contour digit-glyph symbol name. DEPCNT03 calls
/// SAFCON01 to compose a contour's value one glyph per digit, in metres only —
/// see Surface.draw_contour_label for why the emitter drops them.
fn isSafconName(name: []const u8) bool {
    return std.mem.startsWith(u8, name, "SAFCON");
}

/// A dredged area's depth text split for re-formatting: the metres the cell
/// states, and whatever the rule appended. Null unless this feature is a dredged
/// area, the surface formats depth text itself, and the label opens with the
/// depth the rule composed.
fn dredgedDepth(f: s57.Feature, surf: rs.Surface, text: []const u8) ?struct { value: f64, trailer: []const u8 } {
    if (!surf.wantsDepthText()) return null;
    const v = f.attrFloat(s57.ATTR_DRVAL1) orelse return null;
    const trailer = depthTrailer(text) orelse return null;
    // The label opens with a depth token. Confirm it IS this feature's depth
    // before rewriting it, so a class whose label merely starts with a number
    // keeps whatever its rule wrote.
    const shown = std.fmt.parseFloat(f64, text[0 .. text.len - trailer.len - 1]) catch return null;
    if (@abs(shown - v) > 0.05) return null;
    return .{ .value = v, .trailer = trailer };
}

/// Emit a SOUNDG feature's multipoint soundings into the `soundings` layer, one
/// point per sounding, with the SNDFRM glyph variants (see appendSoundingProps) so
/// the style renders the depth digits and the mariner safety-depth + unit switches.
fn emitSoundings(a: Allocator, cell: s57.Cell, f: s57.Feature, fmeta: rs.FeatureMeta, z: u8, x: u32, y: u32, tb: [4]f64, surf: rs.Surface) !void {
    const snds = cell.soundingsFor(a, f) catch return;
    const q = soundingQualityFlags(f);
    // One feature bracket for the whole SOUNDG multipoint; the meta (draw priority /
    // display category / band / SCAMIN / class) rides every sounding so they honour
    // the client's category + SCAMIN gating — oracle routeSoundingGroup (bake.go:894).
    try surf.beginFeature(&fmeta);
    for (snds) |s| {
        if (s.lon() < tb[0] or s.lon() > tb[2] or s.lat() < tb[1] or s.lat() > tb[3]) continue;
        const pt = tile.project(s.lon(), s.lat(), z, x, y, tile.EXTENT);
        try surf.drawSounding(s.depth, q.swept, q.low_acc, pt);
    }
    try surf.endFeature();
}

fn overlaps(b0: [4]f64, b1: [4]f64) bool {
    return b0[0] <= b1[2] and b0[2] >= b1[0] and b0[1] <= b1[3] and b0[3] >= b1[1];
}

/// The size that a danger has at least in a tile below the band of its chart, in the
/// units of a tile: two pixels of a display with 512 points for a tile.
const SPECK = 16;

/// The most bands of one ring of a danger, and of all its rings. The union of the bands
/// takes time and memory with the square of their number. The thin dangers of real charts
/// have fewer than 50 bands, so only a strange chart gets a coarser shape by this.
const RING_BANDS = 64;
const DANGER_BANDS = 512;

/// The rings or the line of a danger that would fold away in the grid of a tile, wide
/// enough to be seen. Null when the danger stays by itself. `prim` is that of S-57.
/// - An area or a line of under SPECK is a square or a line of that size at its place.
/// - An area that is longer, but under half of SPECK wide, is a band of SPECK along its
///   limit, around each bend. Other parts of the same danger stay apart from it.
fn dangerShape(a: Allocator, prim: u8, geo: []const []s57.LonLat, z: u8, x: u32, y: u32) !?[]const []mvt.Point {
    const parts = try a.alloc([]mvt.Point, geo.len);
    const boxes = try a.alloc([4]i32, geo.len);
    var all: [4]i32 = .{ std.math.maxInt(i32), std.math.maxInt(i32), std.math.minInt(i32), std.math.minInt(i32) };
    for (geo, parts, boxes) |g, *part, *b| {
        if (g.len == 0) return null;
        part.* = try a.alloc(mvt.Point, g.len);
        b.* = .{ std.math.maxInt(i32), std.math.maxInt(i32), std.math.minInt(i32), std.math.minInt(i32) };
        for (g, part.*) |pt, *q| {
            q.* = tile.project(pt.lon(), pt.lat(), z, x, y, tile.EXTENT);
            b.* = .{ @min(b[0], q.x), @min(b[1], q.y), @max(b[2], q.x), @max(b[3], q.y) };
        }
        all = .{ @min(all[0], b[0]), @min(all[1], b[1]), @max(all[2], b[2]), @max(all[3], b[3]) };
    }
    if (geo.len == 0) return null;

    var out = std.ArrayList([]mvt.Point).empty;
    if (prim == 2) {
        if (!isSpeck(all)) return null;
        const s = speckSquare(all);
        const flat = all[2] - all[0] >= all[3] - all[1];
        const my = @divFloor(s[0].y + s[2].y, 2);
        const mx = @divFloor(s[0].x + s[2].x, 2);
        try out.append(a, try a.dupe(mvt.Point, &if (flat)
            [2]mvt.Point{ .{ .x = s[0].x, .y = my }, .{ .x = s[2].x, .y = my } }
        else
            [2]mvt.Point{ .{ .x = mx, .y = s[0].y }, .{ .x = mx, .y = s[2].y } }));
        return out.items;
    }
    var thin = false;
    var left: usize = DANGER_BANDS;
    for (parts, boxes, 0..) |part, b, i| {
        // A hole that folds away leaves the danger whole.
        const hole = for (geo, 0..) |g, k| {
            if (k != i and geomContains(g, geo[i])) break true;
        } else false;
        if (!hole and isSpeck(b)) {
            thin = true;
            try out.append(a, try a.dupe(mvt.Point, &speckSquare(b)));
        } else if (!hole and isThin(part)) {
            thin = true;
            const line = try bandLine(a, part, @min(RING_BANDS, @max(4, left)));
            left -|= line.len - 1;
            var bands = std.ArrayList([]const []const geometry.boolean.Pt).empty;
            for (line[0 .. line.len - 1], line[1..]) |p, q| {
                if (p.x == q.x and p.y == q.y) continue;
                try bands.append(a, try a.dupe([]const geometry.boolean.Pt, &.{try a.dupe(geometry.boolean.Pt, &bandOf(p, q))}));
            }
            const joined = geometry.boolean.unionAll(a, bands.items) catch |e| switch (e) {
                error.TooComplex => {
                    try out.append(a, part);
                    continue;
                },
                else => return e,
            };
            for (joined) |ring| {
                if (ring.len < 3) continue;
                const closed = try a.alloc(mvt.Point, ring.len + 1);
                for (ring, closed[0..ring.len]) |p, *q| q.* = .{ .x = @intCast(p.x), .y = @intCast(p.y) };
                closed[ring.len] = closed[0];
                try out.append(a, closed);
            }
        } else try out.append(a, part);
    }
    return if (thin) out.items else null;
}

/// The line along the middle of the bands of a ring: at most `most` pieces. A ring with
/// more is made coarser and coarser, and at last keeps each n-th point: it never goes.
fn bandLine(a: Allocator, ring: []const mvt.Point, most: usize) ![]const mvt.Point {
    var eps2: i128 = tile.Detail.native.eps2;
    var line: []const mvt.Point = try tile.douglasPeucker(a, ring, eps2);
    while (line.len > most + 1) {
        eps2 = @max(1, eps2) * 4;
        const next = try tile.douglasPeucker(a, line, eps2);
        if (next.len < 4) break;
        line = next;
    }
    if (line.len <= most + 1) return line;
    const some = try a.alloc(mvt.Point, most + 1);
    for (some, 0..) |*p, i| p.* = line[i * (line.len - 1) / most];
    return some;
}

fn isSpeck(b: [4]i32) bool {
    return @max(b[2] - b[0], b[3] - b[1]) < SPECK;
}

fn speckSquare(b: [4]i32) [5]mvt.Point {
    const mx = @divFloor(b[0] + b[2], 2);
    const my = @divFloor(b[1] + b[3], 2);
    const h = SPECK / 2;
    return .{ .{ .x = mx - h, .y = my - h }, .{ .x = mx + h, .y = my - h }, .{ .x = mx + h, .y = my + h }, .{ .x = mx - h, .y = my + h }, .{ .x = mx - h, .y = my - h } };
}

/// True for a ring that is under half of SPECK wide in the mean: a band of the width w
/// and the length l has twice the area 2wl, and the limit 2l.
fn isThin(ring: []const mvt.Point) bool {
    var limit: f64 = 0;
    for (ring, 0..) |p, i| {
        const q = ring[(i + 1) % ring.len];
        limit += std.math.hypot(@as(f64, @floatFromInt(q.x - p.x)), @as(f64, @floatFromInt(q.y - p.y)));
    }
    return @as(f64, @floatFromInt(@abs(tile.ringArea2(ring)))) < SPECK / 2 * limit;
}

/// The ground within half of SPECK of the line from `p` to `q`, on each axis.
fn bandOf(p: mvt.Point, q: mvt.Point) [6]geometry.boolean.Pt {
    const a, const b = if (p.x <= q.x) .{ p, q } else .{ q, p };
    const h = SPECK / 2;
    const w: i64 = a.x - h;
    const e: i64 = b.x + h;
    return if (a.y <= b.y) .{
        .{ .x = w, .y = a.y - h }, .{ .x = a.x + h, .y = a.y - h }, .{ .x = e, .y = b.y - h },
        .{ .x = e, .y = b.y + h }, .{ .x = b.x - h, .y = b.y + h }, .{ .x = w, .y = a.y + h },
    } else .{
        .{ .x = w, .y = a.y + h }, .{ .x = w, .y = a.y - h }, .{ .x = b.x - h, .y = b.y - h },
        .{ .x = e, .y = b.y - h }, .{ .x = e, .y = b.y + h }, .{ .x = a.x + h, .y = a.y + h },
    };
}

/// True when the ring `outer` holds each point of `inner`, or has it on its limit.
fn geomContains(outer: []const s57.LonLat, inner: []const s57.LonLat) bool {
    const o = geomBounds(outer);
    const b = geomBounds(inner);
    if (b[0] < o[0] or b[1] < o[1] or b[2] > o[2] or b[3] > o[3] or std.mem.eql(f64, &o, &b)) return false;
    // Two rings of one area do not cross, so one point off the limit decides.
    const lon = inner[0].lon();
    const lat = inner[0].lat();
    var in = false;
    var j = outer.len - 1;
    for (outer, 0..) |p, i| {
        const q = outer[j];
        if ((p.lat() > lat) != (q.lat() > lat) and lon < (q.lon() - p.lon()) * (lat - p.lat()) / (q.lat() - p.lat()) + p.lon()) in = !in;
        j = i;
    }
    return in;
}

test "a danger that folds away in the grid of a tile is two pixels wide, around its bends" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const P = struct { f64, f64 };
    const Row = struct { rings: []const []const P, areas: usize, twice: [2]i64 = .{ 0, 0 }, by_itself: bool = false };
    const square = [_]P{ .{ 100, 100 }, .{ 100.2, 100 }, .{ 100.2, 100.2 }, .{ 100, 100.2 }, .{ 100, 100 } };
    const second = [_]P{ .{ 196, 100 }, .{ 196.2, 100 }, .{ 196.2, 100.2 }, .{ 196, 100.2 }, .{ 196, 100 } };
    const third = [_]P{ .{ 100, 180 }, .{ 100.2, 180 }, .{ 100.2, 180.2 }, .{ 100, 180.2 }, .{ 100, 180 } };
    const bent = [_]P{ .{ 100, 100 }, .{ 196, 100 }, .{ 196, 180 }, .{ 195.8, 180 }, .{ 195.8, 100.2 }, .{ 100, 100.2 }, .{ 100, 100 } };
    const wide = [_]P{ .{ 100, 100 }, .{ 196, 100 }, .{ 196, 180 }, .{ 100, 180 }, .{ 100, 100 } };
    const hole = [_]P{ .{ 140, 140 }, .{ 140.2, 140 }, .{ 140.2, 140.2 }, .{ 140, 140.2 }, .{ 140, 140 } };
    for ([_]Row{
        .{ .rings = &.{&square}, .areas = 1, .twice = .{ 512, 512 } },
        // Three parts of one danger stay three, and nothing fills the water between them.
        .{ .rings = &.{ &square, &second, &third }, .areas = 3, .twice = .{ 1536, 1536 } },
        // Two arms of 96 and 80 units, 16 wide, with a square at each end: 112*16 + 80*16.
        .{ .rings = &.{&bent}, .areas = 1, .twice = .{ 6100, 6200 } },
        .{ .rings = &.{&wide}, .areas = 1, .by_itself = true },
        .{ .rings = &.{ &wide, &hole }, .areas = 1, .by_itself = true },
    }, 0..) |row, i| {
        errdefer std.debug.print("row {d}\n", .{i});
        const geo = try a.alloc([]s57.LonLat, row.rings.len);
        for (row.rings, geo) |ring, *g| {
            g.* = try a.alloc(s57.LonLat, ring.len);
            for (ring, g.*) |p, *q| {
                const at = tile.tileToLonLat(p[0], p[1], 10, 288, 419, tile.EXTENT);
                q.* = .init(at[0], at[1]);
            }
        }
        const shape = try dangerShape(a, 3, geo, 10, 288, 419);
        try std.testing.expectEqual(row.by_itself, shape == null);
        const parts = try mvt.orientAreaRings(a, shape orelse continue);
        var twice: i64 = 0;
        for (parts) |p| twice += @intCast(@abs(tile.ringArea2(p)));
        try std.testing.expectEqual(row.areas, parts.len);
        try std.testing.expect(twice >= row.twice[0] and twice <= row.twice[1]);
    }
}

test "a thin danger with thousands of bends stays, and takes little memory" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A line that goes up and down by 40 units and back 4 units beside it.
    const half = 5000;
    const ring = try a.alloc(s57.LonLat, 2 * half + 1);
    for (0..half) |i| {
        const px = @as(f64, @floatFromInt(i)) * 0.7 + 200;
        const py: f64 = if (i % 2 == 0) 2000 else 2040;
        const there = tile.tileToLonLat(px, py, 10, 288, 419, tile.EXTENT);
        const back = tile.tileToLonLat(px, py + 4, 10, 288, 419, tile.EXTENT);
        ring[i] = .init(there[0], there[1]);
        ring[2 * half - 1 - i] = .init(back[0], back[1]);
    }
    ring[2 * half] = ring[0];
    const one = arena.queryCapacity();
    const shape = (try dangerShape(a, 3, &.{ring}, 10, 288, 419)).?;
    try std.testing.expect(arena.queryCapacity() - one < 32 << 20);
    const parts = try mvt.orientAreaRings(a, shape);
    try std.testing.expect(parts.len > 0);
    var box: [2]i32 = .{ std.math.maxInt(i32), std.math.minInt(i32) };
    for (parts) |r| for (r) |p| {
        box = .{ @min(box[0], p.x), @max(box[1], p.x) };
    };
    // It lies over the whole length of the danger, from 200 to 3700.
    try std.testing.expect(box[0] < 260 and box[1] > 3640);
    // Many such rings in one danger stay under the limit too.
    const many = try a.alloc([]s57.LonLat, 40);
    @memset(many, ring);
    const two = arena.queryCapacity();
    _ = (try dangerShape(a, 3, many, 10, 288, 419)).?;
    try std.testing.expect(arena.queryCapacity() - two < 256 << 20);
}

// Clip + per-tile simplify (Go baker quantizeRing): Douglas-Peucker then drop
// collinear/duplicate vertices so dense coastlines don't blow MapLibre's
// 65535-vertex-per-fill-segment cap. quantizeRingExact (no DP) is the fallback for
// a ring DP would collapse below 3 points, so simplification never deletes a whole
// still-renderable polygon. Returns the simplified ring, or empty if <3 vertices.
//
// `detail` also carries the sub-pixel floor (tile.ringVisible): on a fill-down
// tile a ring smaller than a couple of display pixels is dropped outright. The
// floor is applied to the SIMPLIFIED ring — what would actually be emitted — and
// only after the DP fallback, so the decision is made on final geometry.
fn clipSimplifyPoly(a: Allocator, proj: []const mvt.Point, box: tile.Box, detail: tile.Detail) ![]const mvt.Point {
    const clipped = try tile.clipPolygon(a, proj, box);
    if (clipped.len < 3) return clipped[0..0];
    var ring = try tile.simplifyRing(a, clipped, detail);
    if (ring.len < 3) ring = try tile.dedupCollinear(a, clipped); // DP over-collapsed
    if (ring.len < 3) return clipped[0..0];
    return if (tile.ringVisible(ring, detail)) ring else clipped[0..0];
}

// Coverage-clipped best-available composite:
// subtract the finer-scale coverage `clip` (already projected + box-clipped into this
// tile's i32 space, a clean union) from a coarser cell's box-clipped area rings, so a
// feature is emitted by exactly one cell — the finest whose M_COVR covers it. A
// fully-covered tile clips to
// nothing (= suppression), a partial seam tile keeps only the coarse remnant (no
// double-draw), and an interior finer no-data hole keeps the coarse fill (no blank).
// Exact integer geometry with geometry.boolean; `orientAreaRings` re-derives winding.
fn subtractCoverage(a: Allocator, rings: []const []const mvt.Point, clip: []const []const mvt.Point) []const []const mvt.Point {
    if (clip.len == 0 or rings.len == 0) return rings;
    const subj = mvtToGeo(a, rings) catch return rings;
    const clp = mvtToGeo(a, clip) catch return rings;
    const diff = geometry.boolean.compute(a, subj, clp, .diff) catch return rings;
    return geoToMvt(a, diff) catch return rings;
}

fn mvtToGeo(a: Allocator, rings: []const []const mvt.Point) ![]const []const geometry.boolean.Pt {
    const out = try a.alloc([]const geometry.boolean.Pt, rings.len);
    for (rings, 0..) |r, i| {
        const br = try a.alloc(geometry.boolean.Pt, r.len);
        for (r, 0..) |p, k| br[k] = .{ .x = p.x, .y = p.y };
        out[i] = br;
    }
    return out;
}

fn geoToMvt(a: Allocator, polys: []const []const geometry.boolean.Pt) ![]const []const mvt.Point {
    const out = try a.alloc([]const mvt.Point, polys.len);
    for (polys, 0..) |r, i| {
        const mr = try a.alloc(mvt.Point, r.len);
        // Coords are within the tile box (both operands box-clipped) → fit i32.
        for (r, 0..) |p, k| mr[k] = .{ .x = @intCast(p.x), .y = @intCast(p.y) };
        out[i] = mr;
    }
    return out;
}

// Line half of the coverage-clipped composite (spec §2.3 LINES): cut away the
// stretches of the box-clipped stroke runs that lie INSIDE the finer cells'
// coverage — plane.clipLineOutsidePolys splits each segment at its coverage-edge
// crossings and keeps the sub-runs whose midpoint is outside (the finer cell owns
// the covered stretch and the seam stroke). Replaces the whole-feature
// bbox-centre drop, which either kept a long coarse contour ENTIRELY (doubled
// inside finer coverage — the "extra contour lines") or dropped it entirely (a
// missing stroke outside). Fail-open on OOM: the un-clipped runs (a transient
// coarse dupe beats a missing stroke).
fn clipRunsOutsideCover(a: Allocator, runs: []const []const mvt.Point, cover: []const []const mvt.Point) []const []const mvt.Point {
    if (cover.len == 0 or runs.len == 0) return runs;
    const cov = mvtToGeo(a, cover) catch return runs;
    var out = std.ArrayList([]const mvt.Point).empty;
    for (runs) |run| {
        if (run.len < 2) continue;
        const line = a.alloc(geometry.boolean.Pt, run.len) catch return runs;
        for (run, 0..) |p, k| line[k] = .{ .x = p.x, .y = p.y };
        const kept = geometry.plane.clipLineOutsidePolys(a, line, cov) catch return runs;
        for (kept) |kr| {
            if (kr.len < 2) continue;
            const mr = a.alloc(mvt.Point, kr.len) catch return runs;
            for (kr, 0..) |p, k| mr[k] = .{ .x = @intCast(p.x), .y = @intCast(p.y) };
            out.append(a, mr) catch return runs;
        }
    }
    return out.items;
}

// The same coverage line clip for GEO-space stroke parts (the complex-linestyle
// tessellator works in lon/lat): project each part to integer tile space, cut the
// covered stretches, and map the kept runs back with tile.tileToLonLat. Dash
// phase restarts at a cut — identical to any part boundary today, and the finer
// cell draws its own stroke past the seam.
fn clipGeoPartsOutsideCover(a: Allocator, parts: []const []s57.LonLat, cover: []const []const mvt.Point, z: u8, x: u32, y: u32) []const []s57.LonLat {
    if (cover.len == 0 or parts.len == 0) return parts;
    var out = std.ArrayList([]s57.LonLat).empty;
    for (parts) |part| {
        if (part.len < 2) continue;
        const proj = a.alloc(mvt.Point, part.len) catch return parts;
        for (part, 0..) |pt, i| proj[i] = tile.project(pt.lon(), pt.lat(), z, x, y, tile.EXTENT);
        const runs = [_][]const mvt.Point{proj};
        for (clipRunsOutsideCover(a, &runs, cover)) |kr| {
            if (kr.len < 2) continue;
            const gp = a.alloc(s57.LonLat, kr.len) catch return parts;
            for (kr, 0..) |p, i| {
                const ll = tile.tileToLonLat(@floatFromInt(p.x), @floatFromInt(p.y), z, x, y, tile.EXTENT);
                gp[i] = s57.LonLat.init(ll[0], ll[1]);
            }
            out.append(a, gp) catch return parts;
        }
    }
    return out.items;
}

// Even-odd point-in-rings in tile i32 space (exact i128 arithmetic) — the point
// half of the coverage-clipped composite: a coarser cell's point/line at a
// location a finer cell's M_COVR contains is dropped (the finer cell owns it).
fn pointInMvtRings(rings: []const []const mvt.Point, px: i64, py: i64) bool {
    var inside = false;
    for (rings) |ring| {
        if (ring.len < 3) continue;
        var j = ring.len - 1;
        for (ring, 0..) |pi, i| {
            const pj = ring[j];
            j = i;
            if ((@as(i64, pi.y) > py) != (@as(i64, pj.y) > py)) {
                const dy: i128 = @as(i128, pj.y) - pi.y;
                const lhs: i128 = (@as(i128, px) - pi.x) * dy;
                const rhs: i128 = (@as(i128, py) - pi.y) * (@as(i128, pj.x) - pi.x);
                if (dy > 0) {
                    if (lhs < rhs) inside = !inside;
                } else {
                    if (lhs > rhs) inside = !inside;
                }
            }
        }
    }
    return inside;
}

/// True when (lon,lat) falls inside this cell's finer-coverage clip — the finer
/// cell owns that ground, so a coarser point/line there is dropped (best-available).
fn coveredByFiner(cover_clip: []const []const mvt.Point, lon: f64, lat: f64, z: u8, x: u32, y: u32) bool {
    const p = tile.project(lon, lat, z, x, y, tile.EXTENT);
    return pointInMvtRings(cover_clip, p.x, p.y);
}

// Clip a line + simplify each kept run (drop runs that collapse below 2 vertices).

fn geomBounds(g: []const s57.LonLat) [4]f64 {
    if (g.len == 0) return .{ 1e9, 1e9, -1e9, -1e9 };
    // Min and max preserve the coordinate grid. Convert only the four
    // extremes to degrees, after the reduction.
    var lo = g[0];
    var hi = g[0];
    for (g[1..]) |p| {
        lo.lon_e7 = @min(lo.lon_e7, p.lon_e7);
        lo.lat_e7 = @min(lo.lat_e7, p.lat_e7);
        hi.lon_e7 = @max(hi.lon_e7, p.lon_e7);
        hi.lat_e7 = @max(hi.lat_e7, p.lat_e7);
    }
    return .{ lo.lon(), lo.lat(), hi.lon(), hi.lat() };
}

/// Per-cell generation options: the CellRef band / coverage-suppression / pick
/// flags, threaded through the engine path beside the Surface.
pub const CellOpts = struct {
    /// Draws only the objects with no SCAMIN (false), or only those with one (true).
    /// null draws all. See appendColumn.
    limited: ?bool = null,
    /// The memory for the lines of one object on their way to the tile: projected,
    /// clipped, simplified. Each object uses it again, and the surface copies what
    /// it keeps (TileSurface.copies_lines). Null: they stay in the memory of the tile.
    lines: ?*std.heap.ArenaAllocator = null,
    /// NOAA navigational band of the cell being appended (0=berthing/finest …
    /// 5=overview/coarsest). Emitted as the `band` property so the style's
    /// fill-sort-key draws finer-band area fills over coarser ones at band overlaps
    /// (the live multi-cell path overlays all bands into one tile).
    band: u8 = 0,
    /// Best-band coverage suppression (live multi-cell path): this cell is a COARSER
    /// band overzoomed past its native range where a finer band's M_COVR coverage is
    /// present, so its AREA fills (suppress_fills) and/or patterns (suppress_patterns)
    /// are dropped — the finer cell carries the real data. Fills are suppressed only
    /// where a finer band covers the WHOLE tile (no seam gap; the finer fill occludes
    /// via the band sort-key); patterns, which draw above all fills, are suppressed by
    /// the tile centre so they can't lap over finer land.
    suppress_fills: bool = false,
    suppress_patterns: bool = false,
    /// Coverage-clipped best-available composite: the finer-scale coverage to
    /// subtract from THIS (coarser) cell's area fills + patterns, already projected
    /// and box-clipped into the tile's i32 space as a clean union of rings. null =
    /// nothing finer covers here (this cell is finest — draw everything). This is
    /// the exact geometric replacement for the point-sampled suppress_fills; see
    /// subtractCoverage.
    cover_clip: ?[]const []const mvt.Point = null,
    /// Best-band suppression for the remaining geometry of an overzoomed coarser cell:
    ///   suppress_lines  — drop boundary/line STROKES where a finer band covers the tile
    ///     centre. Lines double-draw beside the finer copy (no opaque fill hides them),
    ///     so this matches the Go line rule (coverageScaleAt at the tile centre).
    ///   suppress_points — drop point symbols + text where a finer band covers the WHOLE
    ///     tile. Conservative per-tile approximation of Go's per-point position test:
    ///     a partly-covered seam tile keeps the coarse points/labels (the finer cell,
    ///     drawn on top, wins where it has data); no labels lost over a coverage gap.
    suppress_lines: bool = false,
    suppress_points: bool = false,
    /// Only the signs and the names of the lines and areas, with none of their geometry
    /// (CellRef.signs_only).
    signs_only: bool = false,
    /// The overscale gate denominator = cscl / OVERSCALE_FACTOR (X2 per S-52
    /// PresLib §10.1.10.2: "grossly overscale ... by X2 or more"). A real SCAMIN-
    /// ladder crossing so the client flip is exact and never fires before 1x;
    /// 0 = unknown. Tagged as the `oscl` tile property on area fills + patterns,
    /// and emitted as the AP(OVERSC01) overscale hatch's gate (hatch shows while
    /// the display denominator is FINER/smaller than oscl). See emitOverscaleHatch.
    oscl: i64 = 0,
    /// Scale-boundary overscale (S-52 §10.1.10.2): emit this
    /// cell's AP(OVERSC01) coverage hatch into the tile. Set only when BOTH (a) a
    /// strictly-finer-CSCL cell also contributes to the SAME tile — a scale
    /// boundary exists (else whole-view overscale, the HUD "overscale ×n" readout's
    /// job, §10.1.10.1) — AND (b) this cell WINS the pure quilt somewhere in the
    /// tile (its fills are not suppressed everywhere): the hatch marks only the
    /// DISPLAYED smaller-scale data at the boundary ("must only be shown on the
    /// area compiled from the smaller scale ENC"), never a coarse cell occluded
    /// by finer coverage.
    overscale_hatch: bool = false,
    /// The compilation scale of the cell, 0 when it is unknown.
    cscl: i32 = 0,
    /// Emit the per-feature pick-report attributes (the `s57` blob + `cell` name) for
    /// the S-52 §10.8 cursor pick + dev inspector. Defaults ON (host wants a working
    /// pick report in the local-first deployment); a lean bake can turn it off via the
    /// C ABI to drop the bulky `s57` payload. See encodeS57Attrs.
    pick_attrs: bool = true,
    /// Write the feature's LNAM and LNAM_REFS (GDAL's names) as tile properties.
    /// Off by default; see CellRef.feature_links.
    feature_links: bool = false,
    /// Max ground-distance sector-leg length (metres) among this cell's lights
    /// (LightReach.range_m) — widens the LIGHTS feature-cull margin to the honest
    /// per-zoom reach (lightReachTiles) so a directional light's full-nominal-range
    /// leg isn't culled on the tiles it crosses. 0 = display-mm figures only.
    light_range_m: f64 = 0,
    /// Bound the projected length at the anchor. Unknown latitude gives
    /// a conservative search until the producer has supplied the bounds.
    light_latitude: f64 = 90,
    /// The results of the danger rules (see CellRef.dangers).
    dangers: ?[]const s57.danger.Entry = null,
    /// The lines that a line of higher priority hides in part (see CellRef.line_cuts).
    line_cuts: ?*const shared_edges.Cuts = null,
    lazy_geometry: ?*LazyGeometry = null,
    /// The result that the marks of this pass belong to. Null when the feature
    /// has one pass for each setting.
    danger: ?rs.Danger = null,
    /// Below the band of the chart: an object with a SCAMIN under this one shows at no
    /// scale of the tile. 0 = none.
    far_below: f64 = 0,
    /// See rs.FeatureMeta.gate_lat.
    gate_lat: ?f64 = null,
    /// True when an object leaves the tiles FAR_ZOOMS zooms past its SCAMIN (`farPast`).
    /// False for a native chart of S-101: most of its classes have no S-57 code, so
    /// the hazards among them cannot be told from the rest, and each object stays.
    leaves_far: bool = false,
    /// Isolated single-feature render (the `explore --kitty` thumbnail): portray
    /// ONLY the feature at this index, skipping every other feature in the cell.
    /// null = the normal whole-cell pass. See CellRef.only_fi.
    only_fi: ?usize = null,
    /// How hard this cell's geometry is generalized into the tile. Set per cell
    /// per tile by appendCellFeatures from the cell's own band window — full
    /// resolution inside it, tile.Detail.fill_down below it — so it is never a
    /// caller's choice and never varies within one cell's pass. See subBandFloor.
    detail: tile.Detail = .native,
};

/// The zoom at which a cell of compilation scale `cscl` enters its own band's
/// native window. At or above it the cell is being displayed at roughly the
/// scale it was drawn for; below it the baker is filling down far past that
/// scale, which is what the fill-down generalization keys on.
pub fn subBandFloor(cscl: i32) u8 {
    const band = @import("tiles").band;
    return band.bandZooms(band.bandOf(cscl)).min;
}

/// The deepest zoom of the band of a cell. A view past it makes its tiles larger.
fn bandCeil(cscl: i32) u8 {
    const band = @import("tiles").band;
    return band.bandZooms(band.bandOf(cscl)).max;
}

/// The generalization a cell of compilation scale `cscl` gets at zoom `z`.
/// Inside the cell's band window nothing changes — those tiles stay byte-for-byte
/// what the baker has always produced. Below it the geometry is being stretched
/// across a scale it was never compiled for, so it is simplified to the display's
/// resolution instead of the source's (tile.Detail.fill_down).
pub fn detailAt(z: u8, cscl: i32) tile.Detail {
    return if (z < subBandFloor(cscl)) .fill_down else .native;
}

/// MVT/MLT surface: owns the 11 tile layer lists and implements the rs.Surface
/// interface. The engine calls Surface methods (fillArea/strokeLine/…); this
/// surface builds the mvt.Feature props in the exact order the pre-seam code
/// used, so bakes are byte-identical before and after the split.
///
/// The only draw path that does NOT come through the Surface interface is the
/// legacy classify() mode (features with NO portrayal at all): its prop schema
/// ({class, color_token, band}) predates the S-101 engine and is a tile-only
/// serialization detail, so appendCellFeatures writes those lists directly.
pub const TileSurface = struct {
    a: Allocator,
    format: TileFormat,
    areas: std.ArrayList(mvt.Feature) = .empty,
    area_patterns: std.ArrayList(mvt.Feature) = .empty,
    lines: std.ArrayList(mvt.Feature) = .empty,
    points: std.ArrayList(mvt.Feature) = .empty,
    texts: std.ArrayList(mvt.Feature) = .empty,
    // SCAMIN buckets: a feature carrying SCAMIN (s57 attr 133) routes here instead
    // of the base list, and carries a `scamin` property so the style gates its
    // display below the feature's 1:N scale (see ATTR_SCAMIN / style/maplibre.zig).
    areas_scamin: std.ArrayList(mvt.Feature) = .empty,
    area_patterns_scamin: std.ArrayList(mvt.Feature) = .empty,
    lines_scamin: std.ArrayList(mvt.Feature) = .empty,
    points_scamin: std.ArrayList(mvt.Feature) = .empty,
    texts_scamin: std.ArrayList(mvt.Feature) = .empty,
    // The `soundings` layer (one list, no SCAMIN bucket — gated by the `scamin`
    // property in the style). SOUNDG multipoints and wreck/obstruction/rock depth
    // glyphs (coalesced from the portrayal via drawSounding) both land here.
    soundings: std.ArrayList(mvt.Feature) = .empty,
    // The `pick_areas` layer: rings the cursor pick tests and no renderer draws
    // (see Surface.pick_area). One list — a note area gates on its own `scamin`
    // property like a sounding does.
    pick_areas: std.ArrayList(mvt.Feature) = .empty,
    /// The `light_figures` layer: see Surface.draw_figure.
    figures: std.ArrayList(mvt.Feature) = .empty,
    /// The `safety_contour` layer: lines with a FeatureMeta.safety range.
    safety: std.ArrayList(mvt.Feature) = .empty,
    /// Current feature meta, set by beginFeature; the draw methods read it.
    cur: Meta = .{ .display_priority = 0 },
    /// The features of the layers mvt.FAR. Null until the first one.
    far: ?*TileSurface = null,
    /// True while the current feature goes to `far`.
    cur_far: bool = false,
    /// Latitude (degrees) the v3 gate-zoom precomputes correct for — the
    /// tile's centre. 0 (the equator) when the producer doesn't set it; the
    /// gates then err late by the cos(lat) factor, exactly like the old
    /// equator alone did.
    gate_lat: f64 = 0,
    /// The lines of a feature are in memory that the caller uses again, so the
    /// surface keeps a copy.
    copies_lines: bool = false,
    /// Walk complex linestyles into plain geometry instead of storing the run
    /// un-tessellated. See `walk_vtable`; set by walkTile, never by the bake.
    walk_linestyles: bool = false,
    /// What the walk multiplies its period, dash offsets and symbol offsets by
    /// — reported through the Surface's size_scale, which is the only channel
    /// drawComplexRun reads. It scales the RHYTHM only: the stroke width comes
    /// from the run's own width_px and the symbol size from SYMBOL_SCALE, and
    /// neither passes through here.
    ///
    /// It exists because S-101 lays its linestyle figures out in 256-px-per-tile
    /// space, and a consumer that draws a tile WIDER needs the period in FEWER
    /// tile units to come out the same size on glass: 1.0 for a 256 px tile,
    /// 0.5 for the style spec's 512. Getting it wrong is invisible in the
    /// geometry and obvious on the chart — the rhythm is right, the spacing is
    /// doubled (or halved).
    linestyle_scale: f64 = 1.0,

    const mvt_vtable = rs.Surface.VTable{
        .beginScene = beginScene,
        .beginFeature = beginFeature,
        .fillArea = fillArea,
        .fillPattern = fillPattern,
        .strokeLine = strokeLine,
        .drawSymbol = drawSymbol,
        .drawSounding = drawSounding,
        .drawText = drawText,
        .endFeature = endFeature,
        .endScene = endScene,
        // Bake path: store complex runs un-tessellated (no size_scale set — bake is
        // native; replay re-walks the period display-scaled).
        .store_complex_run = storeComplexRun,
        .pick_area = pickArea,
        .draw_figure = drawFigure,
        .keeps_figure_lines = true,
        .wants_far = wantsFar,
        .draw_contour_label = drawContourLabel,
        .draw_depth_text = drawDepthText,
    };

    /// The same table with `store_complex_run` withheld, which is how
    /// drawComplexLine is told to WALK a complex linestyle instead of storing
    /// it: the period is stepped here and the tile receives the result as
    /// ordinary geometry — each dash on-run a solid line, each embedded symbol
    /// a rotated point at its own offset in the period.
    ///
    /// The bake never wants this (a stored run keeps the archive
    /// display-independent, so spacing and symbol size scale together at
    /// render). A COMPOSE does: it runs per session at a known display scale,
    /// and its consumer may be a style-driven renderer with no way to express
    /// where in a period a symbol sits — S-52 puts several at different
    /// offsets (ACHARE51: 5, 13.1, 21.2, 29.3 mm) and the MapLibre style spec
    /// has no property for it. Walking here settles it in the geometry, which
    /// is the same answer tile57's own renderer draws.
    const walk_vtable = blk: {
        var v = mvt_vtable;
        v.store_complex_run = null;
        v.size_scale = walkSizeScale;
        break :blk v;
    };

    fn walkSizeScale(ctx: *anyopaque) f64 {
        return sp(ctx).linestyle_scale;
    }

    pub fn init(a: Allocator, format: TileFormat) TileSurface {
        return .{ .a = a, .format = format };
    }

    pub fn asSurface(self: *TileSurface) rs.Surface {
        return .{ .ptr = self, .vtable = if (self.walk_linestyles) &walk_vtable else &mvt_vtable };
    }

    fn sp(ctx: *anyopaque) *TileSurface {
        const s: *TileSurface = @ptrCast(@alignCast(ctx));
        return if (s.cur_far) s.far.? else s;
    }

    fn areasL(s: *TileSurface) *std.ArrayList(mvt.Feature) {
        return if (s.cur.scamin != null) &s.areas_scamin else &s.areas;
    }
    fn apatL(s: *TileSurface) *std.ArrayList(mvt.Feature) {
        return if (s.cur.scamin != null) &s.area_patterns_scamin else &s.area_patterns;
    }
    fn linesL(s: *TileSurface) *std.ArrayList(mvt.Feature) {
        return if (s.cur.scamin != null) &s.lines_scamin else &s.lines;
    }
    fn pointsL(s: *TileSurface) *std.ArrayList(mvt.Feature) {
        return if (s.cur.scamin != null) &s.points_scamin else &s.points;
    }
    fn textsL(s: *TileSurface) *std.ArrayList(mvt.Feature) {
        return if (s.cur.scamin != null) &s.texts_scamin else &s.texts;
    }

    /// The lines of a tile feature. A caller that uses its memory again
    /// (CellOpts.lines) sets copies_lines.
    fn keep(s: *TileSurface, parts: []const []const mvt.Point) ![]const []const mvt.Point {
        if (!s.copies_lines) return parts;
        const out = try s.a.alloc([]const mvt.Point, parts.len);
        for (parts, out) |part, *o| o.* = try s.a.dupe(mvt.Point, part);
        return out;
    }

    fn beginScene(_: *anyopaque, _: u8) rs.Error!void {}

    fn wantsFar(_: *anyopaque) bool {
        return true;
    }

    fn beginFeature(ctx: *anyopaque, meta: *const rs.FeatureMeta) rs.Error!void {
        const own: *TileSurface = @ptrCast(@alignCast(ctx));
        own.cur_far = meta.far;
        if (meta.far and own.far == null) {
            const far = try own.a.create(TileSurface);
            far.* = .{ .a = own.a, .format = own.format, .gate_lat = own.gate_lat, .copies_lines = own.copies_lines, .walk_linestyles = own.walk_linestyles, .linestyle_scale = own.linestyle_scale };
            own.far = far;
        }
        const s = sp(ctx);
        s.cur = .{
            .display_priority = meta.display_priority,
            .display_plane = meta.display_plane,
            .display_category = meta.display_category,
            .vg = meta.vg,
            .vg2 = meta.vg2,
            .vg_over = meta.vg_over,
            .cat_over = meta.cat_over,
            .radar_over = meta.radar_over,
            .safety_over = meta.safety_over,
            .zone = meta.zone,
            // The warning lines have their limit in `oscl` alone. Only a scene for
            // a host has it as a SCAMIN too (replay.metaFromProps).
            .scamin = if (meta.overscale) null else meta.scamin,
            .fit_scale = meta.fit_scale,
            .fit_scale_turned = meta.fit_scale_turned,
            .oscl = meta.oscl,
            .class = meta.class,
            .s57 = meta.s57_json,
            .cell = meta.cell_name,
            .object = meta.object,
            .lnam = meta.lnam,
            .lnam_refs = meta.lnam_refs,
            .band = meta.band,
            .masked = meta.masked,
            .cancelled = meta.cancelled,
            .date_start = meta.date_start,
            .date_end = meta.date_end,
            .bnd = meta.bnd,
            .pts = meta.pts,
            .sect = meta.sect,
            .safety = meta.safety,
            .danger = meta.danger,
            .figure = meta.figure,
            .gate_lat = meta.gate_lat,
        };
    }

    fn fillArea(ctx: *anyopaque, token: rs.ColorToken, rings: []const []const rs.TilePoint, depth: ?rs.DepthRange) rs.Error!void {
        const s = sp(ctx);
        var props = std.ArrayList(mvt.Prop).empty;
        try props.append(s.a, .{ .key = "color_token", .value = .{ .string = token } });
        if (depth) |d| {
            try props.append(s.a, .{ .key = "drval1", .value = .{ .float = d.d1 } });
            try props.append(s.a, .{ .key = "drval2", .value = .{ .float = d.d2 } });
        }
        // The cell's quantized compilation scale: the style's overscale machinery
        // splits area fills into a below-the-hatch (overscaled) and an above-the-
        // hatch (at-scale) pass on this tag — so a finer cell's opaque fill
        // occludes a coarser cell's OVERSC01 hatch.
        if (s.cur.oscl > 0) try props.append(s.a, .{ .key = "oscl", .value = .{ .int = s.cur.oscl } });
        try appendMeta(s.a, &props, s.cur);
        try s.areasL().append(s.a, .{ .geom_type = .polygon, .parts = try s.keep(rings), .properties = props.items });
    }

    fn pickArea(ctx: *anyopaque, rings: []const []const rs.TilePoint) rs.Error!void {
        const s = sp(ctx);
        var props = std.ArrayList(mvt.Prop).empty;
        try appendMeta(s.a, &props, s.cur);
        try s.pick_areas.append(s.a, .{ .geom_type = .polygon, .parts = try s.keep(rings), .properties = props.items });
    }

    fn drawFigure(ctx: *anyopaque, fig: *const rs.Figure, at: rs.TilePoint) rs.Error!void {
        const s = sp(ctx);
        var props = std.ArrayList(mvt.Prop).empty;
        try props.append(s.a, .{ .key = "color_token", .value = .{ .string = fig.color } });
        try props.append(s.a, .{ .key = "width_mm", .value = .{ .double = fig.width_mm } });
        try props.append(s.a, .{ .key = "dash", .value = .{ .string = @tagName(fig.dash) } });
        switch (fig.shape) {
            .ray => |r| {
                try props.append(s.a, .{ .key = "bearing_deg", .value = .{ .double = r.bearing_deg } });
                try props.append(s.a, .{ .key = "length_mm", .value = .{ .double = r.length_mm } });
            },
            .arc => |r| {
                try props.append(s.a, .{ .key = "radius_mm", .value = .{ .double = r.radius_mm } });
                try props.append(s.a, .{ .key = "start_deg", .value = .{ .double = r.start_deg } });
                try props.append(s.a, .{ .key = "sweep_deg", .value = .{ .double = r.sweep_deg } });
            },
        }
        try appendMeta(s.a, &props, s.cur);
        const parts = try s.a.alloc([]const mvt.Point, 1);
        parts[0] = try s.a.dupe(mvt.Point, &.{at});
        try s.figures.append(s.a, .{ .geom_type = .point, .parts = parts, .properties = props.items });
    }

    fn fillPattern(ctx: *anyopaque, name: rs.SymbolName, rings: []const []const rs.TilePoint) rs.Error!void {
        const s = sp(ctx);
        var props = std.ArrayList(mvt.Prop).empty;
        try props.append(s.a, .{ .key = "pattern_name", .value = .{ .string = name } });
        // The cell's quantized compilation scale — on the OVERSC01 hatch this is
        // the style's show gate (denom < oscl); other patterns just carry the tag.
        if (s.cur.oscl > 0) try props.append(s.a, .{ .key = "oscl", .value = .{ .int = s.cur.oscl } });
        try appendMeta(s.a, &props, s.cur);
        try s.apatL().append(s.a, .{ .geom_type = .polygon, .parts = try s.keep(rings), .properties = props.items });
    }

    fn strokeLine(ctx: *anyopaque, token: rs.ColorToken, width_px: f64, dash: rs.Dash, lines: []const []const rs.TilePoint, valdco: ?f64) rs.Error!void {
        const s = sp(ctx);
        var props = std.ArrayList(mvt.Prop).empty;
        try props.append(s.a, .{ .key = "color_token", .value = .{ .string = token } });
        try props.append(s.a, .{ .key = "width_px", .value = .{ .double = width_px } });
        try props.append(s.a, .{ .key = "dash", .value = .{ .string = @tagName(dash) } });
        if (valdco) |v| try props.append(s.a, .{ .key = "valdco", .value = .{ .double = v } });
        if (s.cur.safety) |e| {
            // A land side has no depth, so its line has no safety_lo.
            if (std.math.isFinite(e.lo)) try props.append(s.a, .{ .key = "safety_lo", .value = .{ .double = e.lo } });
            try props.append(s.a, .{ .key = "safety_hi", .value = .{ .double = e.hi } });
            if (e.valdco) |v| try props.append(s.a, .{ .key = "valdco", .value = .{ .double = v } });
            try appendMeta(s.a, &props, s.cur);
            try s.safety.append(s.a, .{ .geom_type = .linestring, .parts = try s.keep(lines), .properties = props.items });
            return;
        }
        try appendMeta(s.a, &props, s.cur);
        try s.linesL().append(s.a, .{ .geom_type = .linestring, .parts = try s.keep(lines), .properties = props.items });
    }

    fn drawSymbol(ctx: *anyopaque, name: rs.SymbolName, at: rs.TilePoint, rot_deg: f64, scale: f64, rot_north: bool, placement: rs.SymbolPlacement, danger_depth: ?f64) rs.Error!void {
        const s = sp(ctx);
        var props = std.ArrayList(mvt.Prop).empty;
        if (danger_depth) |depth| {
            // OBSTRN07/WRECKS05 picked DANGER01 (shallow) vs 02 (deep) against the
            // BAKE-TIME safety depth; normalize to DANGER01 + danger_depth/sym_deep
            // so the style swaps live against the mariner's safety depth.
            try props.append(s.a, .{ .key = "symbol_name", .value = .{ .string = "DANGER01" } });
            try props.append(s.a, .{ .key = "danger_depth", .value = .{ .double = depth } });
            try props.append(s.a, .{ .key = "sym_deep", .value = .{ .string = "DANGER02" } });
        } else {
            try props.append(s.a, .{ .key = "symbol_name", .value = .{ .string = name } });
        }
        try props.append(s.a, .{ .key = "rotation_deg", .value = .{ .double = rot_deg } });
        switch (placement) {
            // Anchor-placed: rot_north only when the rule asked for chart-relative
            // rotation, and it precedes scale (the historical tile prop order).
            .point => if (rot_north) try props.append(s.a, .{ .key = "rot_north", .value = .{ .int = 1 } }),
            .line => {},
            // The sign is a part of the pattern, and not the mark of a danger. The
            // pattern of a large area is under all signs, also when the rule gives
            // it the priority of a danger (24). So the sign stays under the depth
            // numbers (18).
            .area => try props.append(s.a, .{ .key = "ep", .value = .{ .int = @min(s.cur.display_priority, 17) } }),
        }
        try props.append(s.a, .{ .key = "scale", .value = .{ .double = scale } });
        // Linestyle-embedded: tangent rotation turns with the chart, so rot_north is
        // inherent — and historically serialized AFTER scale. Keep that order.
        if (placement == .line) try props.append(s.a, .{ .key = "rot_north", .value = .{ .int = 1 } });
        if (placement == .point) try appendObject(s.a, &props, s.cur);
        try appendMeta(s.a, &props, s.cur);
        const parts = try s.a.alloc([]const mvt.Point, 1);
        const single = try s.a.alloc(mvt.Point, 1);
        single[0] = at;
        parts[0] = single;
        try s.pointsL().append(s.a, .{ .geom_type = .point, .parts = parts, .properties = props.items });
    }

    /// BAKE: store one clipped complex-linestyle run UN-TESSELLATED, tagged with its style id
    /// and its phase (arc0), so replay can re-walk the period at the DISPLAY's size_scale.
    ///
    /// Without this the baker falls through to drawComplexRun and freezes the period at
    /// size_scale = 1. The bricks then scale with the display at render time while their
    /// SPACING does not, so on a HiDPI display (size_scale ~3) the symbols swell into each
    /// other and the linestyle reads as a smashed-up sawtooth. The whole point of storing the
    /// run is that spacing and brick size scale TOGETHER, and the baked tile stays
    /// display-independent — replay.zig has always known how to read this; only the baker
    /// never wrote it.
    fn storeComplexRun(ctx: *anyopaque, ls_id: []const u8, color: rs.ColorToken, width_px: f64, arc0: f64, run: []const rs.TilePoint) rs.Error!void {
        const s = sp(ctx);
        var props = std.ArrayList(mvt.Prop).empty;
        try props.append(s.a, .{ .key = "ls_style", .value = .{ .string = ls_id } });
        try props.append(s.a, .{ .key = "ls_arc0", .value = .{ .double = arc0 } });
        try props.append(s.a, .{ .key = "color_token", .value = .{ .string = color } });
        try props.append(s.a, .{ .key = "width_px", .value = .{ .double = width_px } });
        try appendMeta(s.a, &props, s.cur);
        const parts = try s.a.alloc([]const mvt.Point, 1);
        parts[0] = if (s.copies_lines) try s.a.dupe(mvt.Point, run) else run;
        try s.linesL().append(s.a, .{ .geom_type = .linestring, .parts = parts, .properties = props.items });
    }

    fn drawSounding(ctx: *anyopaque, depth_m: f64, swept: bool, low_acc: bool, at: rs.TilePoint) rs.Error!void {
        const s = sp(ctx);
        var props = std.ArrayList(mvt.Prop).empty;
        if (!try appendSoundingProps(s.a, &props, depth_m, swept, low_acc)) return;
        try props.append(s.a, .{ .key = "scale", .value = .{ .double = SYMBOL_SCALE } });
        try appendMeta(s.a, &props, s.cur);
        const parts = try s.a.alloc([]const mvt.Point, 1);
        const single = try s.a.alloc(mvt.Point, 1);
        single[0] = at;
        parts[0] = single;
        try s.soundings.append(s.a, .{ .geom_type = .point, .parts = parts, .properties = props.items });
    }

    /// BAKE: a depth contour's value, stored so it can be shown in either unit.
    /// `valdco` is the raw metres a render surface converts at draw time;
    /// safcon/safcon_ft are the composed glyph runs the generated STYLE swaps
    /// between, mirroring sym_s/sym_s_ft for soundings. The tile therefore stays
    /// unit-independent, as it must — it is baked once and read by every unit.
    fn drawContourLabel(ctx: *anyopaque, valdco_m: f64, at: rs.TilePoint) rs.Error!void {
        const s = sp(ctx);
        const safcon = try safconSyms(s.a, valdco_m, false);
        if (safcon.len == 0) return; // out of SAFCON01's range: nothing to draw
        var props = std.ArrayList(mvt.Prop).empty;
        // The metric run also rides as symbol_name, so a style that knows
        // nothing of depth units still draws the label — the same way a
        // sounding's sym_s run serves as its icon-image.
        try props.append(s.a, .{ .key = "symbol_name", .value = .{ .string = safcon } });
        try props.append(s.a, .{ .key = "safcon", .value = .{ .string = safcon } });
        try props.append(s.a, .{ .key = "safcon_ft", .value = .{
            .string = try safconSyms(s.a, valdco_m * M_TO_FT, true),
        } });
        try props.append(s.a, .{ .key = "valdco", .value = .{ .double = valdco_m } });
        try props.append(s.a, .{ .key = "scale", .value = .{ .double = SYMBOL_SCALE } });
        try appendObject(s.a, &props, s.cur);
        try appendMeta(s.a, &props, s.cur);
        const parts = try s.a.alloc([]const mvt.Point, 1);
        const single = try s.a.alloc(mvt.Point, 1);
        single[0] = at;
        parts[0] = single;
        try s.pointsL().append(s.a, .{ .geom_type = .point, .parts = parts, .properties = props.items });
    }

    fn drawText(ctx: *anyopaque, text: []const u8, text_style: *const rs.TextStyle, at: rs.TilePoint) rs.Error!void {
        const s = sp(ctx);
        var props = std.ArrayList(mvt.Prop).empty;
        try appendTextProps(s.a, &props, text, text_style); // text already shortened by engine
        // One property per language, keyed by its code, so a style selects
        // with the mariner's own preference.
        for (text_style.national) |alt| {
            const key = try std.fmt.allocPrint(s.a, "text_{s}", .{alt.lang});
            try props.append(s.a, .{ .key = key, .value = .{ .string = alt.text } });
            if (alt.official.len == 0) continue;
            const rule = try std.fmt.allocPrint(s.a, "text_official_{s}", .{alt.lang});
            try props.append(s.a, .{ .key = rule, .value = .{ .string = alt.official } });
        }
        if (text_style.official.len > 0) try props.append(s.a, .{ .key = "text_official", .value = .{ .string = text_style.official } });
        try appendObject(s.a, &props, s.cur);
        try appendMeta(s.a, &props, s.cur);
        const parts = try s.a.alloc([]const mvt.Point, 1);
        const single = try s.a.alloc(mvt.Point, 1);
        single[0] = at;
        parts[0] = single;
        try s.textsL().append(s.a, .{ .geom_type = .point, .parts = parts, .properties = props.items });
    }

    /// BAKE: a dredged area's depth text, stored so it reads in either unit. The
    /// metric string stays the feature's `text`, so a consumer that knows
    /// nothing of depth units renders what it always did; `text_ft` carries the
    /// feet twin and `drval1` the raw metres a render surface formats from.
    fn drawDepthText(ctx: *anyopaque, value_m: f64, trailer: []const u8, text_style: *const rs.TextStyle, at: rs.TilePoint) rs.Error!void {
        const s = sp(ctx);
        var props = std.ArrayList(mvt.Prop).empty;
        try appendTextProps(s.a, &props, try depthText(s.a, value_m, trailer, false), text_style);
        try props.append(s.a, .{ .key = "text_ft", .value = .{
            .string = try depthText(s.a, value_m, trailer, true),
        } });
        try props.append(s.a, .{ .key = "drval1", .value = .{ .double = value_m } });
        try appendMeta(s.a, &props, s.cur);
        const parts = try s.a.alloc([]const mvt.Point, 1);
        const single = try s.a.alloc(mvt.Point, 1);
        single[0] = at;
        parts[0] = single;
        try s.textsL().append(s.a, .{ .geom_type = .point, .parts = parts, .properties = props.items });
    }

    fn endFeature(_: *anyopaque) rs.Error!void {}

    fn endScene(ctx: *anyopaque, out: Allocator) rs.Error![]u8 {
        const s: *TileSurface = @ptrCast(@alignCast(ctx));
        var layers = std.ArrayList(mvt.Layer).empty;
        try s.appendLayers(&layers);
        if (s.far) |far| {
            const first = layers.items.len;
            try far.appendLayers(&layers);
            for (layers.items[first..]) |*l| l.name = try std.mem.concat(s.a, u8, &.{ mvt.FAR, l.name });
        }
        if (layers.items.len == 0) return out.alloc(u8, 0);
        return switch (s.format) {
            .mvt => mvt.encode(out, .{ .layers = layers.items }),
            .mlt => mlt.encode(out, .{ .layers = layers.items }),
        };
    }

    fn appendLayers(s: *TileSurface, layers: *std.ArrayList(mvt.Layer)) rs.Error!void {
        // v2 tile schema (tile57/2): fold each SCAMIN twin into its BASE source-layer,
        // so the archive carries 6 vector layers (areas, area_patterns, lines,
        // point_symbols, soundings, text) instead of 11. SCAMIN band-independence is
        // now per-feature — a folded feature keeps its `scamin` property and the style
        // gates it via coalesce(scamin,1e12). Only the emitted layer NAME merges; all
        // the upstream SCAMIN routing / dedup / scale-window machinery is unchanged.
        try s.areas.appendSlice(s.a, s.areas_scamin.items);
        try s.area_patterns.appendSlice(s.a, s.area_patterns_scamin.items);
        try s.lines.appendSlice(s.a, s.lines_scamin.items);
        try s.points.appendSlice(s.a, s.points_scamin.items);
        try s.texts.appendSlice(s.a, s.texts_scamin.items);
        // v3 tile schema (tile57/3): pre-evaluate, per feature, everything the
        // MapLibre style otherwise re-derives per feature PER LAYER at tile
        // layout — the gate zooms (vz/oz), the resolved filter flags (mq/iso),
        // and the sort keys (ep/lsk). See augmentV3.
        try augmentV3(s.a, s.areas.items, .area, s.gate_lat);
        try augmentV3(s.a, s.area_patterns.items, .area, s.gate_lat);
        try augmentV3(s.a, s.lines.items, .line, s.gate_lat);
        try augmentV3(s.a, s.safety.items, .line, s.gate_lat);
        try augmentV3(s.a, s.points.items, .point, s.gate_lat);
        try augmentV3(s.a, s.soundings.items, .point, s.gate_lat);
        try augmentV3(s.a, s.texts.items, .text, s.gate_lat);
        if (s.areas.items.len > 0) try layers.append(s.a, .{ .name = "areas", .features = s.areas.items });
        if (s.area_patterns.items.len > 0) try layers.append(s.a, .{ .name = "area_patterns", .features = s.area_patterns.items });
        // v3: linestyle-decorated lines split out of `lines` into one
        // `lines-ls-<STYLE>` source-layer per linestyle. MapLibre's layout
        // evaluates every style layer against every feature of that layer's
        // source-layer — with all decorated lines in one bucket, ~130 ls
        // layers each scanned every line feature of every tile. Split, a
        // linestyle's two or three layers see only their own features, and a
        // tile without the style doesn't carry the source-layer at all. The
        // name keeps the `lines` prefix: the native replay/query paths
        // dispatch on startsWith("lines") and portray them unchanged.
        var base_lines = std.ArrayList(mvt.Feature).empty;
        var ls_split: std.StringArrayHashMapUnmanaged(std.ArrayList(mvt.Feature)) = .empty;
        for (s.lines.items) |f| {
            const ls_id = propString(f.properties, "ls_style") orelse {
                try base_lines.append(s.a, f);
                continue;
            };
            const name = try std.fmt.allocPrint(s.a, "lines-ls-{s}", .{ls_id});
            const g = try ls_split.getOrPut(s.a, name);
            if (!g.found_existing) g.value_ptr.* = .empty else s.a.free(name);
            try g.value_ptr.append(s.a, f);
        }
        if (base_lines.items.len > 0) try layers.append(s.a, .{ .name = "lines", .features = base_lines.items });
        var ls_it = ls_split.iterator();
        while (ls_it.next()) |e| try layers.append(s.a, .{ .name = e.key_ptr.*, .features = e.value_ptr.items });
        if (s.safety.items.len > 0) try layers.append(s.a, .{ .name = "safety_contour", .features = s.safety.items });
        if (s.points.items.len > 0) try layers.append(s.a, .{ .name = "point_symbols", .features = s.points.items });
        if (s.soundings.items.len > 0) try layers.append(s.a, .{ .name = "soundings", .features = s.soundings.items });
        if (s.texts.items.len > 0) try layers.append(s.a, .{ .name = "text", .features = s.texts.items });
        if (s.pick_areas.items.len > 0) try layers.append(s.a, .{ .name = "pick_areas", .features = s.pick_areas.items });
        if (s.figures.items.len > 0) try layers.append(s.a, .{ .name = "light_figures", .features = s.figures.items });
    }
};

const propValue = mvt.valueOf;

fn propString(props: []const mvt.Prop, key: []const u8) ?[]const u8 {
    return switch (propValue(props, key) orelse return null) {
        .string => |v| v,
        else => null,
    };
}

fn propInt(props: []const mvt.Prop, key: []const u8) ?i64 {
    return switch (propValue(props, key) orelse return null) {
        .int => |v| v,
        // A uint past i64 reads as absent.
        .uint => |v| numcast.intCast(i64, v),
        else => null,
    };
}

fn propNum(props: []const mvt.Prop, key: []const u8) ?f64 {
    return switch (propValue(props, key) orelse return null) {
        .int => |v| @floatFromInt(v),
        .uint => |v| @floatFromInt(v),
        // A NaN or infinite property reads as absent.
        .float => |v| numcast.finite(v),
        .double => |v| numcast.finite(v),
        else => null,
    };
}

const AugmentKind = enum { area, line, point, text };

/// v3 (tile57/3) per-feature precomputes. MapLibre evaluates every style
/// layer's filter, sort key and data-driven layout against every feature of
/// the layer's source-layer, on every tile layout — so an expression node
/// there runs |features| × |layers| times. Everything here is a pure function
/// of properties the feature already carries, folded once at bake:
///  - vz (f32): the fractional display zoom at which the feature's SCAMIN
///    admits it — `["<=",["get","vz"],["zoom"]]` replaces the
///    coalesce/divide/pow clause. Latitude-corrected with the TILE's centre
///    latitude (finer than the style's one archive-centre latitude).
///  - fz, fzt (f32): the same fold of `fit_scale` and `fit_scale_turned`, for a sign
///    of the normal size. They are not in vz, as a larger sign fits later, and the
///    style knows the size.
///  - oz (f32): the display zoom above which the cell is overscaled — the
///    same fold of the oscl denominator gate.
///  - mq (int 1): present on the data-quality meta feature, under either
///    standard; the data-quality clause becomes an int check instead of a
///    string compare.
///  - lt (int 1): present on LIGHTS points; the point-family partition stops
///    string-comparing class per feature.
///  - ep (int): the effective DrawingPriority sort value the point layers
///    order by: display_priority, with the S-52
///    danger-over-sounding deviation (OBSTRN/WRECKS/UWTROC → 19) folded in.
///  - lsk (int): the line z-order sort value — priority*1000 - width_px, so
///    an S-52 outline+ink pair keeps the wide outline underneath.
fn augmentV3(a: Allocator, feats: []mvt.Feature, kind: AugmentKind, gate_lat: f64) !void {
    for (feats) |*f| {
        var extra = std.ArrayList(mvt.Prop).empty;
        for ([_][2][]const u8{ .{ "scamin", "vz" }, .{ "fit_scale", "fz" }, .{ "fit_scale_turned", "fzt" } }) |gate| {
            const n = propNum(f.properties, gate[0]) orelse continue;
            if (n <= 0) continue;
            // The figure of a light in another tile has its vz already (appendMeta).
            if (propValue(f.properties, gate[1]) != null) continue;
            const z: f32 = @floatCast(style.scaminDisplayZoom(n, gate_lat));
            try extra.append(a, .{ .key = gate[1], .value = .{ .float = z } });
        }
        if (propNum(f.properties, "oscl")) |osc| if (osc > 0) {
            const oz: f32 = @floatCast(style.scaminDisplayZoom(osc, gate_lat));
            try extra.append(a, .{ .key = "oz", .value = .{ .float = oz } });
        };
        const class = propString(f.properties, "class") orelse "";
        if (style.mariner.isDataQuality(class))
            try extra.append(a, .{ .key = "mq", .value = .{ .int = 1 } });
        switch (kind) {
            .point => {
                if (std.mem.eql(u8, class, "LIGHTS"))
                    try extra.append(a, .{ .key = "lt", .value = .{ .int = 1 } });
                // A sign of an area pattern has its rank already (drawSymbol).
                if (propValue(f.properties, "ep") == null) {
                    const danger = std.mem.eql(u8, class, "OBSTRN") or
                        std.mem.eql(u8, class, "WRECKS") or std.mem.eql(u8, class, "UWTROC");
                    // Saturating: the properties come from the tile.
                    const ep: i64 = if (danger) 19 else propInt(f.properties, "display_priority") orelse 0;
                    try extra.append(a, .{ .key = "ep", .value = .{ .int = ep } });
                }
            },
            .line => {
                const w = propNum(f.properties, "width_px") orelse 1;
                // Saturating: the properties come from the tile.
                const lsk: i64 = (propInt(f.properties, "display_priority") orelse 0) *| 1000 -|
                    numcast.satInt(i64, @round(w));
                try extra.append(a, .{ .key = "lsk", .value = .{ .int = lsk } });
            },
            .area, .text => {},
        }
        if (extra.items.len == 0) continue;
        var all = try a.alloc(mvt.Prop, f.properties.len + extra.items.len);
        @memcpy(all[0..f.properties.len], f.properties);
        @memcpy(all[f.properties.len..], extra.items);
        f.properties = all;
    }
}

/// SCAMIN (1:N) denominator the feature carries, or null when absent/invalid.
pub fn featureScamin(f: s57.Feature) ?i64 {
    const v = f.attr(ATTR_SCAMIN) orelse return null;
    const n = std.fmt.parseInt(i64, std.mem.trim(u8, v, " "), 10) catch return null;
    return if (n > 0) n else null;
}

/// The scale of a tile at the zoom after it, so no display with the scale minimum on
/// shows an object that is limited to less. `tb` are the bounds of the tile.
fn farBelow(tb: [4]f64, z: u8) f64 {
    return style.scaminGateK(@max(@abs(tb[1]), @abs(tb[3]))) / @as(f64, @floatFromInt(@as(u64, 1) << @intCast(z))) / 2.0;
}

/// The bounds of the tile of zoom `z` that has the light at `lon`, `lat`, or null when
/// it is in the row of the tile with the bounds `tb`. The limits of an object go by the
/// latitude of its tile. So the ring of a light needs those of the tile of the light: with
/// its own, a tile shows a part of the ring when the tile of the light hides the light.
fn rowOfLight(lon: f64, lat: f64, z: u8, tb: [4]f64) ?[4]f64 {
    if (lat >= tb[1] and lat <= tb[3]) return null;
    const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));
    const y = @floor(tile.lonLatToWorld(lon, lat)[1] * n);
    if (!(y >= 0 and y < n)) return null;
    return tile.tileBoundsLonLat(z, 0, @intFromFloat(y));
}

/// True when `scamin` hides an object at each scale of a tile below the band of its
/// chart (CellOpts.far_below).
fn hidesFar(scamin: ?i64, opts: CellOpts) bool {
    return opts.far_below > 0 and scamin != null and @as(f64, @floatFromInt(scamin.?)) < opts.far_below;
}

/// The zooms past its SCAMIN at which an object is still in a tile below the band of
/// its chart, for a display with the scale minimum off. After them it is left out.
pub const FAR_ZOOMS = 2;

/// True for a `scamin` that is more than FAR_ZOOMS zooms past in a tile below the
/// band of its chart.
fn farPast(scamin: ?i64, opts: CellOpts) bool {
    const sc = scamin orelse return false;
    return opts.leaves_far and opts.far_below > 0 and @as(f64, @floatFromInt(sc)) * @as(f64, 1 << FAR_ZOOMS) < opts.far_below;
}

/// True when an object is more than FAR_ZOOMS zooms past its `scamin` in a tile
/// below the band of its chart, and so is not in the tile at all. A danger and
/// the classes of `staysFarOut` are never past it.
fn pastFar(f: s57.Feature, fi: usize, scamin: ?i64, opts: CellOpts) bool {
    return farPast(scamin, opts) and !staysFar(f, fi, opts);
}

/// True for an object that is in each tile of its chart: a class of `staysFarOut`,
/// a hazard, or a danger.
fn staysFar(f: s57.Feature, fi: usize, opts: CellOpts) bool {
    return staysFarOut(f.objl) or isHazard(f) or dangerMeta(f, fi, opts) != null;
}

/// The size of a whole chart on the display, in points, below which a tile has
/// only the classes of `staysFarOut` and the hazards. S-52 does not speak about a
/// chart that is drawn far below its scale: it expects a coarser chart there. So this
/// limit is ours, and not of the standard. At 90 points a harbor chart is as wide as
/// a thumb.
pub const HAZARDS_PT: f64 = 90;

/// The most points of the display that a tile covers on one side. A view shows the
/// tiles of a zoom from 512 points on, up to 1,024 just before it takes the tiles of
/// the next zoom.
pub const TILE_PT_MOST: f64 = 1024;

/// What a tile far below the band of its chart has of the chart.
pub const FarOut = enum { all, hazards };

/// The step of `FarOut` for a chart in a tile of zoom `z`. The longitudes of the
/// chart are `span`, and its latitudes are `span_lat`, in degrees. The size of the
/// chart is the larger one of its width and its height in Mercator, in the largest
/// view of the tile, so a tall and narrow chart is no dot.
pub fn farOut(span: [2]f64, span_lat: [2]f64, z: u8, below_band: bool) FarOut {
    if (!below_band or !(span[1] > span[0]) or !(span_lat[1] >= span_lat[0])) return .all;
    const world = TILE_PT_MOST * @as(f64, @floatFromInt(@as(u64, 1) << @intCast(z)));
    const wide = (span[1] - span[0]) / 360.0 * world;
    const high = (mercY(span_lat[1]) - mercY(span_lat[0])) / (2.0 * std.math.pi) * world;
    return if (@max(wide, high) < HAZARDS_PT) .hazards else .all;
}

/// The y of a latitude in degrees in Mercator, in radians of the sphere.
fn mercY(lat: f64) f64 {
    const phi = std.math.degreesToRadians(std.math.clamp(lat, -85.0, 85.0));
    return @log(@tan(std.math.pi / 4.0 + phi / 2.0));
}

/// The classes that a chart shows at each scale, however small it is (the Display
/// Base of S-52 without the dangers): land and its coast, the depth areas and the
/// dredged areas with their depths, water with no survey, and the limit of the chart.
fn staysFarOut(objl: u16) bool {
    return switch (objl) {
        30, // COALNE
        42, // DEPARE
        46, // DRGARE
        71, // LNDARE
        154, // UNSARE
        302, // M_COVR
        => true,
        else => false,
    };
}

/// The dangers under water, and each fixed thing in the water that a boat can hit.
/// A shoreline construction is one of them only when high water covers it (WATLEV
/// 3, 4, or 5), as nobody sees it from a boat then. A dry one belongs to the shore,
/// and the land shows that.
fn isHazard(f: s57.Feature) bool {
    if (f.objl == 122) return listHasAny(f.attr(s57.ATTR_WATLEV) orelse "", &.{ 3, 4, 5 }); // SLCONS
    return isHazardClass(f.objl);
}

fn isHazardClass(objl: u16) bool {
    return switch (objl) {
        86, // OBSTRN
        153, // UWTROC
        159, // WRECKS
        11, // BRIDGE
        21, // CBLOHD
        34, // CONVYR
        93, // PIPOHD
        90, // PILPNT
        98, // PYLONS
        87, // OFSPLF
        84, // MORFAC
        55, // FSHFAC
        65, // HULKES
        95, // PONTON
        57, // FLODOC
        82, // MARCUL
        61, // GATCON
        26, // CAUSWY
        => true,
        else => false,
    };
}

/// S-57 object class: SOUNDG, the spot-sounding multipoint. (A wreck, rock or
/// obstruction is a DANGER, not a sounding — it keeps the clamp, and is never
/// scale-gated away by the rule above.)
const OBJL_SOUNDG: u16 = 129;

/// S-57 object class: NEWOBJ, whose drawing is its own (newObjectDrawing).
const OBJL_NEWOBJ: u16 = 163;

/// S-52 §10.6.1.1: does the feature carry ancillary information warranting the
/// SY(INFORM01) "additional information available" marker? True when it has a
/// non-blank INFORM/NINFOM (textual note) or TXTDSC/NTXTDS/PICREP (referenced
/// text/picture file). Mirrors Go hasAdditionalInfo (TrimSpace != "").
/// The INFORM of a virtual AIS aid does not count: it repeats the class name.
fn hasAdditionalInfo(f: s57.Feature) bool {
    const virtual_aid = adapter.virtualAidType(f) != null;
    for (f.attrs) |at| {
        if (virtual_aid and at.code == s57.ATTR_INFORM) continue;
        const acr = catalogue.attrAcronym(at.code) orelse continue;
        const is_info = std.mem.eql(u8, acr, "INFORM") or std.mem.eql(u8, acr, "NINFOM") or
            std.mem.eql(u8, acr, "TXTDSC") or std.mem.eql(u8, acr, "NTXTDS") or
            std.mem.eql(u8, acr, "PICREP");
        if (is_info and std.mem.trim(u8, at.value, " \t\n\r\x0b\x0c").len > 0) return true;
    }
    return false;
}

test "the metadata has the number of the bake" {
    const meta = try metadataJson(std.testing.allocator, &.{}, &.{}, null, null, null, null);
    defer std.testing.allocator.free(meta);
    try std.testing.expectEqual(BAKE_REVISION, bakeRevision(meta).?);
    // The text of 0.3.0, of a later engine, and of other programs.
    try std.testing.expectEqual(0, bakeRevision("{\"name\":\"chartplotter\",\"format\":\"pbf\"}").?);
    try std.testing.expectEqual(207, bakeRevision("{\"name\":\"chartplotter\",\"bake\":207,\"format\":\"pbf\"}").?);
    try std.testing.expectEqual(null, bakeRevision("{\"name\":\"tippecanoe\",\"bake\":0}"));
    try std.testing.expectEqual(null, bakeRevision(""));
}

test "hasAdditionalInfo: INFORM/TXTDSC trigger; blank/absent/other don't" {
    // Resolve the S-57 ATTL code for an acronym via the catalogue (no reverse map),
    // so the test stays correct regardless of the numeric code assignment.
    const codeFor = struct {
        fn f(acr: []const u8) u16 {
            var code: u16 = 1;
            while (code < 2000) : (code += 1) {
                if (catalogue.attrAcronym(code)) |a| if (std.mem.eql(u8, a, acr)) return code;
            }
            return 0;
        }
    }.f;
    const inform = codeFor("INFORM");
    const txtdsc = codeFor("TXTDSC");
    try std.testing.expect(inform != 0 and txtdsc != 0);

    // No info attribute → no marker.
    try std.testing.expect(!hasAdditionalInfo(.{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 75, .attrs = &.{} }));
    // A non-info attribute (DRVAL1) → no marker.
    try std.testing.expect(!hasAdditionalInfo(.{ .rcnm = 100, .rcid = 2, .prim = 3, .objl = 42, .attrs = &.{.{ .code = s57.ATTR_DRVAL1, .value = "9.1" }} }));
    // INFORM with text → marker.
    try std.testing.expect(hasAdditionalInfo(.{ .rcnm = 100, .rcid = 3, .prim = 1, .objl = 75, .attrs = &.{.{ .code = inform, .value = "see chart note" }} }));
    // TXTDSC (referenced file) → marker.
    try std.testing.expect(hasAdditionalInfo(.{ .rcnm = 100, .rcid = 4, .prim = 3, .objl = 42, .attrs = &.{.{ .code = txtdsc, .value = "DESC01.TXT" }} }));
    // INFORM present but blank (whitespace only) → no marker (matches Go TrimSpace != "").
    try std.testing.expect(!hasAdditionalInfo(.{ .rcnm = 100, .rcid = 5, .prim = 1, .objl = 75, .attrs = &.{.{ .code = inform, .value = "  \t " }} }));
}

/// The vector layers this engine emits, in emit order — the tile57/2 source-layer
/// set. Defined in tiles.mvt (shared with the compositor) and re-exported here;
/// keep the layer appends in endScene in sync with it.
pub const VECTOR_LAYERS = mvt.VECTOR_LAYERS;

/// The name in the metadata of each vector archive that this engine writes.
pub const ARCHIVE_NAME = "chartplotter";

/// The number of the bake in the metadata of an archive.
///
/// Raise it when a change of the bake shows or hides something that a vessel
/// can run onto, or gives it another depth. An archive with a lower number, or
/// with none, is then outdated, and an app bakes the chart again. A change of
/// the looks or of the speed leaves the number: a new bake of a large library
/// takes hours on a small computer.
/// src/bake_revision_test.zig fails when the depths or the dangers of a real chart
/// change and this number does not.
///
/// - none: up to 0.3.0. An isolated danger in shallow water had no mark.
/// - 1: the first number.
/// - 2: a wreck of a native S-101 chart with no depth and no water level had no
///   danger sign.
/// - 3: the list of the areas with a sign. Before it, a restricted area had no
///   sign and no name where a finer chart covered its middle.
/// - 4: a chart over the 180th meridian. Before it, the tiles on one side of the
///   meridian had only a part of the chart, with no word about it.
/// - 5: an update in a numbered folder of its own. Before it, the chart lacked such
///   an update, with no word about it, and its archive is newer than the update.
/// - 6: a damaged chart in a folder below its catalogue, on Windows. Before it, the
///   bake did not compare its CRC, so a chart could have a wrong depth.
/// - 7: each object below the band of its chart, in the layers of mvt.FAR. Before it,
///   a display with `ignore_scamin` lacked objects far out, with no word about it.
/// - 8: an area with only a limit, in the layer of the areas for a pick. Before it, a tap
///   inside an area where nobody may anchor did not name it.
/// - 9: a chart far below its band has less. An object is left out when it is more
///   than FAR_ZOOMS zooms past its SCAMIN, and a chart under HAZARDS_PT points of
///   width has only its land, its depths, and its hazards.
/// - 10: a danger of a native S-101 chart with no depth. Before it, many of them had
///   only their plain symbol, and not the sign of an isolated danger.
/// - 11: a danger of under two pixels, an area or a line, stays far out in that size.
///   Before it, a danger with no sign in its middle was in no tile there. And each
///   SCAMIN is the one of the producer, with no limit for an object that has none.
///   Before it, a bake raised it, so an object showed at a smaller scale than its chart
///   allows.
/// - 12: the text of each light where two or more stand at one place. Before it, the
///   texts had one place, so a chart showed the text of one light, with no word about it.
///   A text or a symbol that a rule moves up stands above its point. Before it, each
///   such offset was upside down, so the name of a buoy stood below it.
///   A note area ends where a finer chart begins, as its fill does. Before it, a tap on
///   the finer chart also named the note of the chart below.
/// - 13: the contours of a chart that NOAA draws in whole feet. Before it, a safety
///   contour of 12 ft took the contour of 18 ft, and the one of 18 ft read 17.
/// - 14: the soundings of a NOAA survey in whole feet. Before it, 18 ft read 17.
/// - 15: the attributes of such a contour or depth area name the foot (`DRVAL1_FT`).
///   Before it, a host that converted 3.6 m for a tap showed 11 ft beside a label of 12.
/// - 16: the whole shape of an area where two borders lie very close together. Before it,
///   a piece of a danger or of a chart could be missing, with no word about it.
/// - 17: a danger whose point an update deleted. Before it, the danger went to another
///   point with the same number, about 1 km away in one test chart, with no word about
///   it. Now it stays at its last place, and the report names it.
pub const BAKE_REVISION: u32 = 17;

/// What the text of the metadata says of the bake: null for an archive of
/// another program, and 0 for a bake from before the first number. The two
/// fields are at the start of the text, so nothing else of it is read.
pub fn bakeRevision(metadata: []const u8) ?u32 {
    const name = "{\"name\":\"" ++ ARCHIVE_NAME ++ "\",";
    if (!std.mem.startsWith(u8, metadata, name)) return null;
    const key = "\"bake\":";
    const rest = metadata[name.len..];
    if (!std.mem.startsWith(u8, rest, key)) return 0;
    const digits = rest[key.len..];
    const end = std.mem.indexOfNone(u8, digits, "0123456789") orelse digits.len;
    return std.fmt.parseInt(u32, digits[0..end], 10) catch 0;
}

/// PMTiles archive metadata JSON: the static vector_layers list MapLibre reads from
/// the TileJSON, plus a "scamin" array of the distinct SCAMIN denominators present
/// (ascending) so the client builds one native-minzoom bucket layer per value at
/// load instead of probing tiles. Mirrors the Go pmtiles.Builder.metadata
/// (vector_layers + scamin splice). `scamin` empty -> omit the field.
/// `languages` are the label languages the chart states besides English, as
/// ISO 639-2 codes, spliced under a "languages" key so a host reads what a
/// baked chart offers without decoding a tile. Empty -> omit the field. `coverage_json`,
/// when non-null, is a per-cell coverage object (see `coverage.encodeJson`) spliced
/// under a "coverage" key — a single-cell composite bake carries its own M_COVR there.
/// `light_reach_json` (see `coverage.encodeLightReachJson`), when non-null, is the
/// cell's sector-figure reach summary spliced under a "light_reach" key so the
/// compositor can widen its tile addressing without re-portraying the cell.
/// `signs`, when non-null, is the place of the list of the areas with a sign
/// (coverage.signs) in the data section, under a "signs" key.
/// `source_json` (see `s101.source.Report.json`), when non-null, says which
/// updates are in the chart, under a "source" key.
/// Caller owns the returned bytes (allocated in `a`).
pub fn metadataJson(a: Allocator, scamin: []const u32, languages: []const []const u8, coverage_json: ?[]const u8, light_reach_json: ?[]const u8, signs: ?[2]u64, source_json: ?[]const u8) ![]const u8 {
    var b = std.ArrayList(u8).empty;
    try b.appendSlice(a, std.fmt.comptimePrint("{{\"name\":\"{s}\",\"bake\":{d},\"format\":\"pbf\",\"vector_layers\":[", .{ ARCHIVE_NAME, BAKE_REVISION }));
    for (VECTOR_LAYERS, 0..) |name, i| {
        if (i > 0) try b.append(a, ',');
        try b.appendSlice(a, "{\"id\":\"");
        try b.appendSlice(a, name);
        try b.appendSlice(a, "\",\"fields\":{}}");
    }
    try b.append(a, ']');
    if (scamin.len > 0) {
        try b.appendSlice(a, ",\"scamin\":[");
        for (scamin, 0..) |v, i| {
            if (i > 0) try b.append(a, ',');
            var nbuf: [16]u8 = undefined;
            try b.appendSlice(a, std.fmt.bufPrint(&nbuf, "{d}", .{v}) catch unreachable);
        }
        try b.append(a, ']');
    }
    if (languages.len > 0) {
        try b.appendSlice(a, ",\"languages\":[");
        for (languages, 0..) |lang, i| {
            if (i > 0) try b.append(a, ',');
            try b.append(a, '"');
            try b.appendSlice(a, lang);
            try b.append(a, '"');
        }
        try b.append(a, ']');
    }
    if (coverage_json) |cj| {
        try b.appendSlice(a, ",\"coverage\":");
        try b.appendSlice(a, cj);
    }
    if (light_reach_json) |lj| {
        try b.appendSlice(a, ",\"light_reach\":");
        try b.appendSlice(a, lj);
    }
    if (signs) |at| try b.print(a, ",\"signs\":[{d},{d}]", .{ at[0], at[1] });
    if (source_json) |sj| {
        try b.appendSlice(a, ",\"source\":");
        try b.appendSlice(a, sj);
    }
    try b.append(a, '}');
    return b.toOwnedSlice(a);
}

/// Feature-level metadata shared by every primitive a feature emits, so the
/// client's S-52 mariner filters can select on it.
const Meta = struct {
    display_priority: i64,
    display_plane: i64 = 0, // S-101 DisplayPlane (0 UnderRadar default, 1 OverRadar)
    display_category: i64 = 1, // display-category rank (0 base, 1 standard, 2 other)
    vg: i64 = 0, // raw S-101 viewing-group number of the feature's primary draw (0 = none)
    scamin: ?i64 = null,
    fit_scale: ?i64 = null,
    fit_scale_turned: ?i64 = null,
    // The source cell's compilation scale quantized up the scamin ladder (0 =
    // unknown/omitted). Emitted on area fills + patterns only (fillArea /
    // fillPattern), NOT via appendMeta — points/lines/text don't need it.
    oscl: i64 = 0,
    class: []const u8 = "", // S-57 object-class acronym (M_QUAL, LIGHTS, …)
    // Cursor-pick report (S-52 §10.8) + dev feature inspector: the feature's full
    // S-57 attribute set as compact acronym->value JSON. "" = omitted (no reportable
    // attribute, or pick attributes disabled). See encodeS57Attrs / pickS57.
    s57: []const u8 = "",
    // Source ENC cell name (the pick report's "source cell" badge). "" = omitted
    // (unknown cell name, or pick attributes disabled). From s57.Cell.name.
    cell: []const u8 = "",
    // The index of an area or a line in its chart, for its signs and texts.
    object: ?u32 = null,
    // The S-57 feature-to-feature links (CellOpts.feature_links): the LNAM and
    // the comma-joined LNAM_REFS. "" = omitted.
    lnam: []const u8 = "",
    lnam_refs: []const u8 = "",
    band: u8 = 0, // NOAA band rank (0 finest … 5 coarsest)
    cancelled: bool = false, // the stripes over a chart that its producer withdrew
    masked: bool = false, // S-52 §8.6.2 suppressed boundary piece (meta-bounds view only)
    date_start: []const u8 = "",
    date_end: []const u8 = "",
    // S-52 boundary symbolization (§8.6.1) and point-symbol style (§11.2.2) tags
    // the client's boundaryFilter / pointStyleFilter key off: 2 = style-independent
    // (always shown — omitted from the tile, the client coalesces a missing tag to
    // 2), 0/1 = the plain/symbolized boundary or paper/simplified point pass.
    bnd: i64 = 2,
    pts: i64 = 2,
    /// Sector-leg length (S-52 §12.2.4): 2 = length-independent, 0/1 = the
    /// 25 mm / full-length pass; the client's sectorFilter keys off it.
    sect: i64 = 2,
    safety: ?rs.SafetyEdge = null, // the range of a safety contour line
    danger: ?rs.Danger = null, // the result of the danger rules that the marks belong to
    zone: ?rs.ZoneRange = null, // the depth range of a data-quality zone
    vg2: i64 = 0, // the second viewing group of a symbol (0 = none)
    vg_over: i64 = 0, // the viewing group of the line that hides this part (0 = none)
    cat_over: ?i64 = null, // the display category of that line, when it can be off alone
    radar_over: bool = false, // that line is under the radar, and this one over it
    safety_over: ?rs.SafetyEdge = null, // the safety contour that hides this part
    figure: bool = false, // a line that is a light figure (rs.FeatureMeta.figure)
    gate_lat: ?f64 = null, // the latitude for its vz (rs.FeatureMeta.gate_lat)
};

test "appendMeta gives the dates of an object, and none for a range with no order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var props = std.ArrayList(mvt.Prop).empty;
    try appendMeta(a, &props, .{ .display_priority = 0, .date_start = "----04--", .date_end = "----10--" });
    var seen: usize = 0;
    for (props.items) |p| {
        if (std.mem.eql(u8, p.key, "date_recurring")) seen += @intCast(p.value.int);
        if (std.mem.eql(u8, p.key, "date_start")) try std.testing.expectEqualStrings("0401", p.value.string);
        if (std.mem.eql(u8, p.key, "date_end")) {
            try std.testing.expectEqualStrings("1031", p.value.string);
            seen += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 2), seen);

    props.clearRetainingCapacity();
    try appendMeta(a, &props, .{ .display_priority = 0, .date_start = "----0401", .date_end = "20271031" });
    for (props.items) |p| try std.testing.expect(!std.mem.startsWith(u8, p.key, "date_"));
}

/// Append the shared metadata tags: S-52 draw priority + display category + band
/// (always), the object-class acronym (data-quality/meta/light filters), the SCAMIN
/// 1:N denominator (when gated), the boundary/point-style variant tags (only when
/// style-dependent), and the date-dependent validity tags (when dated).
// Append the OpText tile properties for one text label, matching the oracle's
// DrawText property set (bake.go): text, color_token, font_size_px (the FontSize
// modifier, or 12 by default), halign/valign (the resolved TextAlign values the
// style's TEXT_ANCHOR keys on), and the §14.5 text group. Halo + offset are
// separate findings (still on the OpText halo / LocalOffset rows).
// SBDARE nature-of-surface labels arrive from the (pristine, vendored) S-101
// rule as INT1 abbreviations ("S", "M", "Cy" …, space-joined for multiple
// surfaces). A screen has no chart-margin legend to decode them against, so
// expand each known token to its full name ("sand mud"); unknown tokens pass
// through untouched. SBDARE-only — "S" means something else elsewhere.
fn expandSeabedText(a: Allocator, class: []const u8, text: []const u8) ![]const u8 {
    if (!std.mem.eql(u8, class, "SBDARE")) return text;
    const names = [_][2][]const u8{
        .{ "M", "mud" },     .{ "Cy", "clay" },    .{ "Si", "silt" },
        .{ "S", "sand" },    .{ "St", "stone" },   .{ "G", "gravel" },
        .{ "P", "pebbles" }, .{ "Cb", "cobbles" }, .{ "R", "rock" },
        .{ "Co", "coral" },  .{ "Sh", "shells" },
    };
    var out = std.ArrayList(u8).empty;
    var it = std.mem.splitScalar(u8, text, ' ');
    var changed = false;
    var first = true;
    while (it.next()) |tok| {
        if (!first) try out.append(a, ' ');
        first = false;
        var expanded: ?[]const u8 = null;
        for (names) |n| {
            if (std.mem.eql(u8, tok, n[0])) {
                expanded = n[1];
                break;
            }
        }
        try out.appendSlice(a, expanded orelse tok);
        if (expanded != null) changed = true;
    }
    if (!changed) {
        out.deinit(a);
        return text;
    }
    return out.toOwnedSlice(a);
}

/// Strip the "by "/"bn " aid-name tag the S-101 buoy/beacon rules add (EncodeString
/// 'by %s' / 'bn %s') and show the FULL name. Previously this reduced the name to its
/// trailing chart designation ("Chesapeake Channel Lighted Buoy 78A" -> "78A"); that
/// shortening was removed so aid names read in full. Untagged text (depth labels, light
/// elevations, place names) passes through unchanged. Returns a borrowed slice.
fn stripNameTag(text: []const u8) []const u8 {
    if (std.mem.startsWith(u8, text, "by ") or std.mem.startsWith(u8, text, "bn "))
        return std.mem.trim(u8, text[3..], " ");
    return text;
}

/// The text that a label shows, from the decoded text of its instruction and
/// the class of its feature. The setting `official_text` of the mariner shows the
/// text of the instruction in its place (rs.labelText).
pub fn labelText(a: Allocator, class: []const u8, text: []const u8) ![]const u8 {
    return expandSeabedText(a, class, stripNameTag(text));
}

/// TextStyle.official for the label `label` of the instruction text `rule`.
fn officialText(label: []const u8, rule: []const u8) []const u8 {
    return if (std.mem.eql(u8, label, rule)) "" else rule;
}

/// Build the TextStyle for one parsed label, applying the label-tier resolver
/// (render.labeltier): a geographic-name class (city, bay, point…) is sized and
/// weighted by its S-57 class + SCAMIN + category, so a major place reads bolder
/// than a creek. Non-name labels keep the portrayal rule's own font-size / weight
/// / slant. The rule's halign/valign/offset/group always carry through.
fn textStyleFor(t: instructions.Text, f: s57.Feature, fmeta: rs.FeatureMeta) rs.TextStyle {
    var size = t.font_size;
    var weight: render.font.Weight = switch (t.weight) {
        .regular => .regular,
        .bold => .bold,
    };
    var slant: render.font.Slant = switch (t.slant) {
        .upright => .upright,
        .italic => .italic,
    };
    const cat: ?i64 = if (render.labeltier.categoryCode(fmeta.class)) |cc|
        // A category out of i64 range reads as absent.
        (if (f.attrFloat(cc)) |x| numcast.toInt(i64, x) else null)
    else
        null;
    // The scale minimum of the producer ranks a name. fmeta has the one of
    if (render.labeltier.resolve(fmeta.class, featureScamin(f), cat)) |tier| {
        size = tier.size_px;
        weight = tier.weight;
        slant = tier.slant;
    }
    return .{
        .color = t.color,
        .font_size = size,
        .weight = weight,
        .slant = slant,
        .halign = t.halign,
        .valign = t.valign,
        .offset_x = t.offset_x,
        .offset_y = t.offset_y,
        .group = t.group,
    };
}

/// Serialize a text label's props in the tile schema order. `text` arrives already
/// shortened/resolved by the engine. A minimal label (empty halign — see
/// rs.TextStyle) carries only text/color/size, as the native fallbacks always did.
/// Text instruction `ti` in each language whose pass produced a different
/// string. The passes run the same rules over the same features, so the
/// instruction at index `ti` is the same instruction with another name
/// selected. A language that produced the portrayed string has no entry.
fn nationalTexts(a: Allocator, class: []const u8, passes: []const ParsedLang, ti: usize, base_text: []const u8) ![]const rs.NationalText {
    var out = std.ArrayList(rs.NationalText).empty;
    for (passes) |p| {
        if (ti >= p.texts.len) continue;
        const nt = p.texts[ti].text;
        if (std.mem.eql(u8, nt, base_text)) continue;
        const label = try labelText(a, class, nt);
        try out.append(a, .{ .lang = p.lang, .text = label, .official = officialText(label, nt) });
    }
    return out.items;
}

/// One language's parsed text instructions for a feature.
const ParsedLang = struct {
    lang: []const u8,
    texts: []const instructions.Text,
};

fn appendTextProps(a: Allocator, props: *std.ArrayList(mvt.Prop), text: []const u8, text_style: *const rs.TextStyle) !void {
    // Resolved body size: the FontSize modifier px, or 12 (oracle default). Drives
    // both the emitted font_size_px and the halo gate below.
    const font_px: f64 = if (text_style.font_size > 0) text_style.font_size else 12;
    try props.append(a, .{ .key = "text", .value = .{ .string = text } });
    try props.append(a, .{ .key = "color_token", .value = .{ .string = text_style.color } });
    try props.append(a, .{ .key = "font_size_px", .value = .{ .double = font_px } });
    // Label-tier weight/slant (render.labeltier): emit only the non-default face so
    // the common regular/upright label keeps its byte-identical prop set. A reader
    // that omits the key renders regular/upright.
    if (text_style.weight == .bold) try props.append(a, .{ .key = "font_weight", .value = .{ .string = "bold" } });
    if (text_style.slant == .italic) try props.append(a, .{ .key = "font_slant", .value = .{ .string = "italic" } });
    if (text_style.halign.len == 0) return; // minimal label: no alignment/halo/group spec
    try props.append(a, .{ .key = "halign", .value = .{ .string = text_style.halign } });
    try props.append(a, .{ .key = "valign", .value = .{ .string = text_style.valign } });
    // S-101 LocalOffset -> label-offset key in text-body units (3.51 mm = one text
    // body height = 1 em): the style's text-offset match keys on "ux,uy" to shift a
    // name clear of its symbol.
    // Only emit when non-zero (most labels sit on their pivot). Sign is +x
    // right / +y down, which matches MapLibre's text-offset.
    {
        const TEXT_BODY_MM = 3.51;
        // Saturating; NaN gives no offset.
        const ux: i64 = numcast.satInt(i64, @round(text_style.offset_x / TEXT_BODY_MM));
        const uy: i64 = numcast.satInt(i64, @round(text_style.offset_y / TEXT_BODY_MM));
        if (ux != 0 or uy != 0)
            try props.append(a, .{ .key = "loff", .value = .{ .string = try std.fmt.allocPrint(a, "{d},{d}", .{ ux, uy }) } });
    }
    // §10 text halo: the oracle attaches a CHWHT, 1px halo to text >= 10 px
    // (s101emit.go:130-133) and emits it as halo_color_token / halo_width tile
    // properties (bake.go:1147-1148); smaller text gets no halo ("" / 0). Our served
    // style still renders text solid (no halo) by deliberate S-52 choice (maplibre.zig
    // textPaint passes halo_width 0) — these are tile-parity properties for a client
    // that wants the legibility halo.
    const haloed = font_px >= 10;
    try props.append(a, .{ .key = "halo_color_token", .value = .{ .string = if (haloed) "CHWHT" else "" } });
    try props.append(a, .{ .key = "halo_width", .value = .{ .double = if (haloed) 1 else 0 } });
    try props.append(a, .{ .key = "tgrp", .value = .{ .int = text_style.group } });
}

/// JSON-escape `s` (surrounding quotes included) into `buf`: escapes ", \, and the
/// C0 control chars so an S-57 text value (OBJNAM, INFORM, …) is a valid JSON string.
fn appendJsonString(a: Allocator, buf: *std.ArrayList(u8), s: []const u8) !void {
    try buf.append(a, '"');
    for (s) |c| switch (c) {
        '"' => try buf.appendSlice(a, "\\\""),
        '\\' => try buf.appendSlice(a, "\\\\"),
        '\n' => try buf.appendSlice(a, "\\n"),
        '\r' => try buf.appendSlice(a, "\\r"),
        '\t' => try buf.appendSlice(a, "\\t"),
        else => if (c < 0x20) {
            var hb: [6]u8 = undefined;
            try buf.appendSlice(a, std.fmt.bufPrint(&hb, "\\u{x:0>4}", .{c}) catch unreachable);
        } else try buf.append(a, c),
    };
    try buf.append(a, '"');
}

/// Compact JSON of the feature's full S-57 attribute set (acronym -> value) for the
/// S-52 §10.8 cursor-pick report + the dev feature inspector — host-canonical-backend
/// "Still needed" #4. Mirrors the Go baker's encodeS57Attrs: skip an attr with a
/// blank value (one with no catalogue acronym has the name "ATTR" and its code); "" when the feature has no reportable attribute
/// (the caller omits the `s57` prop). Values are the raw trimmed S-57 strings — the
/// Zig parser keeps ATTF/NATF values as text, so unlike the Go path there's no typed
/// re-format; the client (web/s57-catalogue.json) maps acronyms->labels and displays
/// the values verbatim. A depth that `charted_feet` changed has the foot of the paper
/// chart in a second member: `"DRVAL1":"3.6","DRVAL1_FT":"12"`. Caller owns the bytes (allocated in `a`).
pub fn encodeS57Attrs(a: Allocator, f: s57.Feature) ![]const u8 {
    var buf = std.ArrayList(u8).empty;
    var n: usize = 0;
    for (f.stated orelse f.attrs, 0..) |at, i| {
        var name: [9]u8 = undefined;
        const acr = catalogue.attrName(&name, at.code);
        const v = std.mem.trim(u8, at.value, " \t\r\n");
        if (v.len == 0) continue;
        try buf.append(a, if (n == 0) '{' else ',');
        try appendJsonString(a, &buf, acr);
        try buf.append(a, ':');
        try appendJsonString(a, &buf, v);
        n += 1;
        if (f.stated == null or std.mem.eql(u8, at.value, f.attrs[i].value)) continue;
        const metres = std.fmt.parseFloat(f64, f.attrs[i].value) catch continue;
        try buf.print(a, ",\"{s}{s}\":\"{d}\"", .{ acr, s57.charted_feet.SUFFIX, @round(metres / s57.charted_feet.FOOT) });
    }
    if (n == 0) return "";
    try buf.append(a, '}');
    return buf.items;
}

test "withQuapos: the quality of the position follows the attributes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("", try withQuapos(a, "", 0));
    try std.testing.expectEqualStrings("{\"QUAPOS\":\"4\"}", try withQuapos(a, "", 4));
    try std.testing.expectEqualStrings("{\"VALSOU\":\"5\",\"QUAPOS\":\"8\"}", try withQuapos(a, "{\"VALSOU\":\"5\"}", 8));
}

test "encodeS57Attrs: acronym->value JSON; skips blank + unknown; escapes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // DRVAL1 present, DRVAL2 blank (skipped), and a code with no acronym, which
    // keeps its number -> two reportable attributes.
    {
        const attrs = [_]s57.Attr{
            .{ .code = s57.ATTR_DRVAL1, .value = "9.1" },
            .{ .code = s57.ATTR_DRVAL2, .value = "  " },
            .{ .code = 65535, .value = "x" },
        };
        const f = s57.Feature{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 42, .attrs = &attrs };
        try std.testing.expectEqualStrings("{\"DRVAL1\":\"9.1\",\"ATTR65535\":\"x\"}", try encodeS57Attrs(a, f));
    }
    // No reportable attribute -> "" (the caller omits the s57 prop).
    {
        const f = s57.Feature{ .rcnm = 100, .rcid = 2, .prim = 1, .objl = 42, .attrs = &.{} };
        try std.testing.expectEqualStrings("", try encodeS57Attrs(a, f));
    }
    // Quote/backslash in a value are JSON-escaped.
    {
        const attrs = [_]s57.Attr{.{ .code = s57.ATTR_DRVAL1, .value = "a\"b\\c" }};
        const f = s57.Feature{ .rcnm = 100, .rcid = 3, .prim = 3, .objl = 42, .attrs = &attrs };
        try std.testing.expectEqualStrings("{\"DRVAL1\":\"a\\\"b\\\\c\"}", try encodeS57Attrs(a, f));
    }
}

fn appendObject(a: Allocator, props: *std.ArrayList(mvt.Prop), m: Meta) !void {
    if (m.object) |n| try props.append(a, .{ .key = "object", .value = .{ .int = n } });
}

fn appendMeta(a: Allocator, props: *std.ArrayList(mvt.Prop), m: Meta) !void {
    try props.append(a, .{ .key = "display_priority", .value = .{ .int = m.display_priority } });
    // S-101 DisplayPlane: emitted only for OverRadar (plane=1); the style's sort-key
    // coalesces an absent plane to 0 (UnderRadar), so the common case stays untagged.
    if (m.display_plane != 0) try props.append(a, .{ .key = "display_plane", .value = .{ .int = m.display_plane } });
    try props.append(a, .{ .key = "display_category", .value = .{ .int = m.display_category } });
    // Raw viewing group (§14.5): emitted only when the feature has a banded draw VG,
    // so undated/unbanded features keep their tile footprint unchanged.
    if (m.vg != 0) try props.append(a, .{ .key = "vg", .value = .{ .int = m.vg } });
    // An unknown result has no tag, as in a tile that is older than the tag.
    if (m.danger) |d| if (d.kind != .unknown) {
        try props.append(a, .{ .key = "danger", .value = .{ .int = @backingInt(d.kind) } });
        if (d.kind != .fixed) {
            try props.append(a, .{ .key = "danger_lo", .value = .{ .double = d.depth } });
            if (std.math.isFinite(d.water)) try props.append(a, .{ .key = "danger_hi", .value = .{ .double = d.water } });
            if (d.deep) |deep| try props.append(a, .{ .key = "danger_deep", .value = .{ .int = @intFromBool(deep) } });
        }
    };
    if (m.vg2 != 0) try props.append(a, .{ .key = "vg2", .value = .{ .int = m.vg2 } });
    if (m.vg_over != 0) try props.append(a, .{ .key = "vg_over", .value = .{ .int = m.vg_over } });
    if (m.cat_over) |c| try props.append(a, .{ .key = "cat_over", .value = .{ .int = c } });
    if (m.radar_over) try props.append(a, .{ .key = "radar_over", .value = .{ .int = 1 } });
    if (m.safety_over) |e| {
        if (std.math.isFinite(e.lo)) try props.append(a, .{ .key = "over_lo", .value = .{ .double = e.lo } });
        try props.append(a, .{ .key = "over_hi", .value = .{ .double = e.hi } });
        if (e.valdco) |v| try props.append(a, .{ .key = "over_valdco", .value = .{ .double = v } });
    }
    // A side with no limit has no property.
    if (m.zone) |r| {
        if (std.math.isFinite(r.lo)) try props.append(a, .{ .key = "zone_lo", .value = .{ .double = r.lo } });
        if (std.math.isFinite(r.hi)) try props.append(a, .{ .key = "zone_hi", .value = .{ .double = r.hi } });
    }
    try props.append(a, .{ .key = "band", .value = .{ .int = m.band } });
    if (m.class.len > 0) try props.append(a, .{ .key = "class", .value = .{ .string = m.class } });
    if (m.s57.len > 0) try props.append(a, .{ .key = "s57", .value = .{ .string = m.s57 } });
    if (m.cell.len > 0) try props.append(a, .{ .key = "cell", .value = .{ .string = m.cell } });
    if (m.lnam.len > 0) try props.append(a, .{ .key = "LNAM", .value = .{ .string = m.lnam } });
    if (m.lnam_refs.len > 0) try props.append(a, .{ .key = "LNAM_REFS", .value = .{ .string = m.lnam_refs } });
    if (m.scamin) |sc| {
        try props.append(a, .{ .key = "scamin", .value = .{ .int = sc } });
        if (m.gate_lat) |lat| if (sc > 0)
            try props.append(a, .{ .key = "vz", .value = .{ .float = @floatCast(style.scaminDisplayZoom(@floatFromInt(sc), lat)) } });
    }
    if (m.fit_scale) |n| try props.append(a, .{ .key = "fit_scale", .value = .{ .int = n } });
    if (m.fit_scale_turned) |n| try props.append(a, .{ .key = "fit_scale_turned", .value = .{ .int = n } });
    // bnd/pts are emitted only for the style-variant passes (0/1); the common case
    // (2) is left off so the client coalesces to 2 (always shown) — keeping every
    // unvarying feature's tile footprint unchanged.
    if (m.bnd != 2) try props.append(a, .{ .key = "bnd", .value = .{ .int = m.bnd } });
    if (m.sect != 2) try props.append(a, .{ .key = "sect", .value = .{ .int = m.sect } });
    if (m.pts != 2) try props.append(a, .{ .key = "pts", .value = .{ .int = m.pts } });
    // §8.6.2-suppressed boundary piece — present only on the meta-bounds extras,
    // so every normally-drawn feature's tile footprint is unchanged.
    if (m.masked) try props.append(a, .{ .key = "masked", .value = .{ .int = 1 } });
    if (m.cancelled) try props.append(a, .{ .key = "cancelled", .value = .{ .int = 1 } });
    if (m.figure) try props.append(a, .{ .key = "figure", .value = .{ .int = 1 } });
    // The style compares the dates as text, so each one is complete. A range that
    // hides nothing gives no dates.
    if (style.dates.Range.of(m.date_start, m.date_end)) |r| {
        try props.append(a, .{ .key = "date_recurring", .value = .{ .int = @intFromBool(r.yearly) } });
        if (r.start) |d| try props.append(a, .{ .key = "date_start", .value = .{ .string = try r.text(a, d) } });
        if (r.end) |d| try props.append(a, .{ .key = "date_end", .value = .{ .string = try r.text(a, d) } });
    }
}

pub const Geometry = @import("prepare.zig").Geometry;
pub const LazyGeometry = @import("prepare.zig").LazyGeometry;

/// Per-feature cached line/area geometry for a cell (indexed by feature index;
/// null = a point/sounding feature, or one that failed to assemble). The baker
/// builds this once per cell (buildGeoCache) so each of the cell's many tiles
/// projects + clips instead of re-resolving edges/nodes; the live single-tile
/// path leaves it null and assembles on demand.
pub const GeoParts = []const ?[][]s57.LonLat;

/// Assemble every line/area feature's geometry once into `a`. Used by the baker.
pub fn buildGeoCache(a: Allocator, scratch: Allocator, cell: *const s57.Cell) !GeoParts {
    const parts = try a.alloc(?[][]s57.LonLat, cell.features.len);
    var tmp = std.heap.ArenaAllocator.init(scratch);
    defer tmp.deinit();
    for (cell.features, 0..) |f, i| {
        parts[i] = null;
        if (f.prim != 2 and f.prim != 3) continue;
        const g = try cell.geometryParts(tmp.allocator(), f);
        parts[i] = try copyParts(a, g);
        _ = tmp.reset(.retain_capacity);
    }
    return parts;
}

/// A copy of `parts` in `a`, with no more memory than the points need. The lists
/// that assemble a line grow, and an arena keeps each smaller copy of them. So the
/// builders of the caches assemble in an arena on `scratch`, and copy.
pub fn copyParts(a: Allocator, parts: []const []const s57.LonLat) ![][]s57.LonLat {
    const out = try a.alloc([]s57.LonLat, parts.len);
    for (parts, out) |p, *o| o.* = try a.dupe(s57.LonLat, p);
    return out;
}

/// The envelope of a feature does not depend on the order or direction
/// of its edges. Assembling a ring can repeat a vertex to close a gap,
/// but it cannot add an extreme. Ignore the same degeneracies as the
/// area builder, including a single edge that only repeats its endpoint.
fn edgeBounds(cell: *const s57.Cell, f: s57.Feature) ?[4]f64 {
    var lo = s57.LonLat{ .lon_e7 = std.math.maxInt(i32), .lat_e7 = std.math.maxInt(i32) };
    var hi = s57.LonLat{ .lon_e7 = std.math.minInt(i32), .lat_e7 = std.math.minInt(i32) };
    for (f.refs) |ref| {
        if (ref.name.rcnm != s57.RCNM_VE) continue;
        const edge = cell.edgePath(ref.name.rcid);
        if (f.prim == 3 and (edge.len() < 2 or
            (edge.len() == 2 and placeKey(edge.first(false)) == placeKey(edge.first(true))))) continue;
        if (edge.begin) |pt| includePoint(&lo, &hi, pt);
        for (edge.interior) |pt| includePoint(&lo, &hi, pt);
        if (edge.end) |pt| includePoint(&lo, &hi, pt);
    }
    if (lo.lon_e7 > hi.lon_e7) return null;
    return .{ lo.lon(), lo.lat(), hi.lon(), hi.lat() };
}

inline fn includePoint(lo: *s57.LonLat, hi: *s57.LonLat, pt: s57.LonLat) void {
    lo.lon_e7 = @min(lo.lon_e7, pt.lon_e7);
    lo.lat_e7 = @min(lo.lat_e7, pt.lat_e7);
    hi.lon_e7 = @max(hi.lon_e7, pt.lon_e7);
    hi.lat_e7 = @max(hi.lat_e7, pt.lat_e7);
}

pub fn buildEdgeBounds(a: Allocator, scratch: Allocator, cell: *const s57.Cell) ![]?[4]f64 {
    return featureBounds(a, scratch, cell, null, true);
}

/// Per-feature lon/lat bbox [w,s,e,n] (point/line/area), computed once per cell so
/// the baker can spatially cull features per tile. Only the (small) bboxes are
/// retained in `a`; line/area geometry is taken from the geo cache when present,
/// else assembled into a transient arena reused per feature (so coarse bands that
/// skip the geo cache don't hold assembled geometry just for bboxes).
pub fn buildFeatBBox(a: Allocator, scratch: Allocator, cell: *const s57.Cell, geo: ?GeoParts) ![]?[4]f64 {
    return featureBounds(a, scratch, cell, geo, false);
}

fn featureBounds(a: Allocator, scratch: Allocator, cell: *const s57.Cell, geo: ?GeoParts, comptime from_edges: bool) ![]?[4]f64 {
    const out = try a.alloc(?[4]f64, cell.features.len);
    var tmp = std.heap.ArenaAllocator.init(scratch);
    defer tmp.deinit();
    for (cell.features, 0..) |f, i| {
        out[i] = null;
        // SOUNDG (129) is a point feature (prim==1) whose single referenced node is a
        // MULTIPOINT carrying many SG3D soundings spread across the cell. Its cull bbox
        // must span ALL those soundings — pointGeometry returns just one representative
        // node, which would shrink the bbox to a single tile and make the per-tile cull
        // drop the whole feature (and all its soundings) on every other tile.
        if (f.objl == 129) {
            const snds = try cell.soundingsFor(tmp.allocator(), f);
            if (snds.len > 0) {
                var w: f64 = 1e18;
                var s: f64 = 1e18;
                var e: f64 = -1e18;
                var n: f64 = -1e18;
                for (snds) |sd| {
                    w = @min(w, sd.lon());
                    e = @max(e, sd.lon());
                    s = @min(s, sd.lat());
                    n = @max(n, sd.lat());
                }
                out[i] = .{ w, s, e, n };
            }
            _ = tmp.reset(.retain_capacity);
            continue;
        }
        if (f.prim == 1) {
            if (cell.pointGeometry(f)) |p| out[i] = .{ p.lon(), p.lat(), p.lon(), p.lat() };
            continue;
        }
        if (f.prim != 2 and f.prim != 3) continue;
        if (from_edges) {
            out[i] = edgeBounds(cell, f);
            continue;
        }
        const parts = try featureParts(tmp.allocator(), cell.*, geo, i, f);
        var w: f64 = 1e18;
        var s: f64 = 1e18;
        var e: f64 = -1e18;
        var n: f64 = -1e18;
        var any = false;
        for (parts) |part| {
            if (part.len == 0) continue;
            const box = geomBounds(part);
            w = @min(w, box[0]);
            s = @min(s, box[1]);
            e = @max(e, box[2]);
            n = @max(n, box[3]);
            any = true;
        }
        if (any) out[i] = .{ w, s, e, n };
        _ = tmp.reset(.retain_capacity); // drop this feature's transient assembly
    }
    return out;
}

/// Per-feature anchor cache: the representative (label) point of an area, and the
/// middle of a line (featureAnchor), indexed by feature index —
/// stored on the cell (cell.label_cache) and reused by the per-tile emit. The pole-
/// of-inaccessibility (polylabel) search depends only on the feature's full geometry
/// (tile-invariant), so computing it ONCE per cell removes the per-tile recompute that
/// dominates the bake. Only an AREA that actually anchors something at its representative
/// point consults labelPoint, so cache exactly those; a null slot (a plain fill area, an
/// unlabelled one, or `streams==null`) makes labelPoint fall back to a live search, so the
/// cached point is byte-identical either way. `streams` is the per-feature base instruction
/// stream (parallel to cell.features); null = cache nothing.
pub fn buildLabelCache(a: Allocator, scratch: Allocator, cell: *const s57.Cell, geo: ?GeoParts, streams: ?[]const ?[]const u8) ![]?s57.LonLat {
    const out = try a.alloc(?s57.LonLat, cell.features.len);
    @memset(out, null);
    const ss = streams orelse return out;
    var tmp = std.heap.ArenaAllocator.init(scratch);
    defer tmp.deinit();
    var ground = std.heap.ArenaAllocator.init(scratch);
    defer ground.deinit();
    const covered = cell.mcovrCoverage(ground.allocator());
    for (cell.features, 0..) |f, i| {
        if (f.prim != 2 and f.prim != 3) continue;
        const stream: ?[]const u8 = if (i < ss.len) ss[i] else null;
        // Cache exactly the areas whose per-tile emit anchors something at the representative
        // point. A plain fill/boundary area — the vast majority (DEPARE, LNDARE, SBDARE, DEPCNT,
        // …) — anchors nothing there, and the pole-of-inaccessibility search is expensive, so skip
        // it. The set below is a strict SUPERSET of what the per-tile path consults, so a cached
        // point is only ever spurious, never missing — labelPoint (which recomputes the SAME
        // search from the SAME geometry on a miss) stays byte-identical either way:
        //   • hasAdditionalInfo -> the §10.6.1.1 INFORM01 marker (stream-independent),
        //   • a portrayed area placing a centred label (TextInstruction) or symbol
        //     (PointInstruction). An object with no S-101 class has one too, from
        //     portray's unmapped.zig.
        const places_symbol = if (stream) |s|
            std.mem.indexOf(u8, s, "TextInstruction:") != null or
                std.mem.indexOf(u8, s, "PointInstruction:") != null
        else
            false;
        if (!hasAdditionalInfo(f) and !places_symbol) continue;
        const parts = try featureParts(tmp.allocator(), cell.*, geo, i, f);
        out[i] = if (f.prim == 2) lineMiddle(parts) else coveredMiddle(tmp.allocator(), parts, covered);
        _ = tmp.reset(.retain_capacity);
    }
    return out;
}

/// The ground of each area that has a sign beside its pivot (`signGround`), for the
/// cell (cell.sign_ground). To cut an area takes long, and the result is the same in each
/// tile. The label cache must be there: it has the pivots.
pub fn buildSignGround(a: Allocator, scratch: Allocator, cell: *const s57.Cell, geo: ?GeoParts, streams: ?[]const ?[]const u8) ![]?[]const []const s57.LonLat {
    const out = try a.alloc(?[]const []const s57.LonLat, cell.features.len);
    @memset(out, null);
    const ss = streams orelse return out;
    var tmp = std.heap.ArenaAllocator.init(scratch);
    defer tmp.deinit();
    var ground = std.heap.ArenaAllocator.init(scratch);
    defer ground.deinit();
    const covered = cell.mcovrCoverage(ground.allocator());
    for (cell.features, 0..) |f, i| {
        if (f.prim != 3 or i >= ss.len) continue;
        if (!placesOffset(ss[i] orelse continue)) continue;
        defer _ = tmp.reset(.retain_capacity);
        out[i] = try groundOf(a, tmp.allocator(), cell, geo, covered, i);
    }
    return out;
}

/// One entry of `buildSignGround`. It is empty when the whole area is ground, and null
/// for an area with no place for a sign.
pub fn groundOf(a: Allocator, scratch: Allocator, cell: *const s57.Cell, geo: ?GeoParts, covered: []const []const []const s57.LonLat, i: usize) !?[]const []const s57.LonLat {
    const f = cell.features[i];
    const parts = try featureParts(scratch, cell.*, geo, i, f);
    const pivot = featureAnchor(scratch, cell.*, f, i, parts) orelse return null;
    const rings = (try coveredPart(scratch, covered, pivot, parts)) orelse &.{};
    const kept = try a.alloc([]const s57.LonLat, rings.len);
    for (rings, kept) |ring, *k| k.* = try a.dupe(s57.LonLat, ring);
    return kept;
}

/// True when a stream of instructions places a sign beside its pivot.
fn placesOffset(stream: []const u8) bool {
    const key = "PointInstruction:";
    var rest = stream;
    while (std.mem.indexOf(u8, rest, key)) |at| {
        rest = rest[at + key.len ..];
        if (sign_fit.isOffset(rest[0 .. std.mem.indexOfAny(u8, rest, ";,") orelse rest.len])) return true;
    }
    return false;
}

/// The areas of a chart that have a sign or a text at their middle, for the
/// metadata of the archive (coverage.signs). `streams` is the instruction stream
/// of each feature. The label cache must be there: it has the points.
pub fn collectSigns(a: Allocator, scratch: Allocator, cell: *const s57.Cell, geo: ?GeoParts, streams: ?[]const ?[]const u8) ![]const coverage.signs.AreaSign {
    const ss = streams orelse return &.{};
    var tmp = std.heap.ArenaAllocator.init(scratch);
    defer tmp.deinit();
    var out = std.ArrayList(coverage.signs.AreaSign).empty;
    for (cell.features, 0..) |f, i| {
        if (f.prim < 2 or i >= ss.len) continue;
        defer _ = tmp.reset(.retain_capacity);
        if (try signOf(a, tmp.allocator(), cell, geo, i, ss[i] orelse continue)) |s| try out.append(a, s);
    }
    return out.items;
}

/// The entry of one line or area in the list of `collectSigns`. Null for one with no sign
/// and no text.
pub fn signOf(a: Allocator, scratch: Allocator, cell: *const s57.Cell, geo: ?GeoParts, i: usize, stream: []const u8) !?coverage.signs.AreaSign {
    if (!hasSign(cell.features[i], stream)) return null;
    return signPlace(a, scratch, cell, geo, i);
}

/// True when these instructions give the feature a sign or a text that can move.
pub fn hasSign(f: s57.Feature, stream: []const u8) bool {
    // A sign that turns with its line is right at its own place only.
    if (f.prim == 2 and std.mem.indexOf(u8, stream, "Rotation:") != null) return false;
    return std.mem.indexOf(u8, stream, "TextInstruction:") != null or
        std.mem.indexOf(u8, stream, "PointInstruction:") != null;
}

/// The place and the shape of the sign of a feature, if its instructions have one.
/// They come from the chart alone, so a chart that stays open can keep them.
pub fn signPlace(a: Allocator, scratch: Allocator, cell: *const s57.Cell, geo: ?GeoParts, i: usize) !?coverage.signs.AreaSign {
    const f = cell.features[i];
    const parts = try featureParts(scratch, cell.*, geo, i, f);
    const at = featureAnchor(scratch, cell.*, f, i, parts) orelse return null;
    const rings = (if (f.prim == 2)
        try linePlaces(scratch, parts, at, cell.params.cscl)
    else
        try coverage.signs.shape(scratch, parts, cell.params.cscl)) orelse return null;
    const kept = try a.alloc([]const [2]i32, rings.len);
    for (rings, kept) |r, *k| k.* = try a.dupe([2]i32, r);
    return .{ .object = @intCast(i), .at = .{ at.lon_e7, at.lat_e7 }, .rings = kept, .line = f.prim == 2 };
}

/// The distance of the places of a number along a line, in metres on the paper chart.
const LINE_PLACE_M: f64 = 0.01;

/// The places along a line where its number can be, from its middle to both sides.
/// Null for a line that has room for the one in its middle only.
fn linePlaces(a: Allocator, parts: []const []s57.LonLat, middle: s57.LonLat, cscl: i32) !?[]const []const [2]i32 {
    const total = lineLength(parts);
    const metres = 2 * std.math.pi * 6378137.0 * @cos(std.math.degreesToRadians(middle.lat()));
    const step = @max(LINE_PLACE_M * @as(f64, @floatFromInt(@max(cscl, 1))) / metres, total / 64);
    // A damaged chart can have a line with no length past a pole: that gives 0 / 0.
    const half = numcast.toInt(usize, @floor(total / 2 / step - 0.25) * @as(f64, if (total > step) 1 else 0)) orelse return null;
    if (half == 0) return null;
    const out = try a.alloc([2]i32, 2 * half + 1);
    for (out, 0..) |*p, i| {
        const q = if (i == half) middle else lineAt(parts, total / 2 + (@as(f64, @floatFromInt(i)) - @as(f64, @floatFromInt(half))) * step) orelse return null;
        p.* = .{ q.lon_e7, q.lat_e7 };
    }
    return try a.dupe([]const [2]i32, &.{out});
}

/// Per-feature DRAWN-boundary cache (cell.drawn_boundary), indexed by feature index.
/// An area feature whose stroked boundary differs from its full fill ring
/// (needsDrawableBoundary — MASK/USAG edge flags, or a coast-coincident edge on a
/// non-coast-definer area) restrokes only the drawableLineParts SUBSET. That subset is
/// tile-invariant, so assemble it ONCE here and precompute each vertex's web-mercator
/// world coordinate — the per-tile emit then reprojects with a linear worldToTile instead
/// of running the transcendental projection on the boundary for every tile the area spans
/// (the dominant cost on Inland-ENC river cells: fairway/depth areas with long shared coast
/// boundaries). A null slot leaves the feature on the live path (reconstruct + project),
/// byte-identical since `world` holds exactly `tile.lonLatToWorld` and `tile.project` is
/// `worldToTile ∘ lonLatToWorld`. Covers exactly the features the per-tile stroke path
/// routes through drawableLineParts — ANY prim whose `needsDrawableBoundary` holds, not
/// areas only: a LINE (prim 2) with MASK/USAG edge flags takes the same drawn-subset path
/// and was the bulk of the uncached per-tile projection on Inland-ENC cells.
pub fn buildDrawnBoundary(a: Allocator, scratch: Allocator, cell: *const s57.Cell, ranks: ?*const PointRanks) ![]?s57.DrawnBoundary {
    const out = try a.alloc(?s57.DrawnBoundary, cell.features.len);
    @memset(out, null);
    var tmp = std.heap.ArenaAllocator.init(scratch);
    defer tmp.deinit();
    for (cell.features, 0..) |f, i| {
        defer _ = tmp.reset(.retain_capacity);
        out[i] = try drawnBoundary(a, tmp.allocator(), cell, f, ranks);
    }
    return out;
}

pub fn drawnBoundary(a: Allocator, tmp: Allocator, cell: *const s57.Cell, f: s57.Feature, ranks: ?*const PointRanks) !?s57.DrawnBoundary {
    if (!cell.needsDrawableBoundary(f)) return null;
    const parts = try copyParts(a, try cell.drawableLineParts(tmp, f));
    return .{ .parts = parts, .world = try projectParts(a, parts, ranks) };
}

/// One assembled line/area part: its tile-independent web-mercator coords plus its
/// static lon/lat bbox [w,s,e,n] and the matching normalised world bbox
/// [min_wx,min_wy,max_wx,max_wy]. Both are computed ONCE here so the baker's
/// per-tile cull reuses them instead of recomputing geomBounds for every tile a
/// feature spans (that recompute was ~10% of the bake). worldToTile is linear and
/// monotonic, so projecting the world bbox corners yields the part's exact
/// tile-coord bbox — letting processFeatureParsed skip a part that misses the clip box
/// without projecting its points (byte-identical to clipping it to empty).
/// `boxes` has the world bbox of each short run of the points (tile.worldBoxes),
/// so that a tile projects only the runs that can be in it.
pub const WPart = s57.WorldPart;

/// True when no point of the part, and no line between two of them, can be in
/// the clip box of the tile.
fn misses(w: WPart, z: u8, x: u32, y: u32, box: tile.Box) bool {
    const lo = tile.worldToTile(.{ w.wbbox[0], w.wbbox[1] }, z, x, y, tile.EXTENT);
    const hi = tile.worldToTile(.{ w.wbbox[2], w.wbbox[3] }, z, x, y, tile.EXTENT);
    return hi.x < box.min or lo.x > box.max or hi.y < box.min or lo.y > box.max;
}

/// The rank of each point on an edge of a chart (tile.edgeRanks), by its place.
pub const PointRanks = struct {
    // Ranking already projects every vertex. Save its northing so fills
    // and drawn boundaries never repeat the trigonometry for this point.
    const Point = extern struct { key: u64, y: f64 };
    const unused = std.math.maxInt(u32);
    points: []Point = &.{},
    levels: []u8 = &.{},
    index: []u32 = &.{},
    n: u32 = 0,
    pub const empty: PointRanks = .{};

    pub fn deinit(r: *PointRanks, a: Allocator) void {
        a.free(r.points);
        a.free(r.levels);
        a.free(r.index);
        r.* = .empty;
    }
    pub fn count(r: *const PointRanks) usize {
        return r.n;
    }
    fn reserve(r: *PointRanks, a: Allocator, n: usize) !void {
        if (n == 0) return;
        if (n >= unused) return error.OutOfMemory;
        const capacity = std.math.ceilPowerOfTwo(usize, std.math.add(usize, n, n / 2 + 1) catch return error.OutOfMemory) catch return error.OutOfMemory;
        if (capacity - 1 > std.math.maxInt(u32)) return error.OutOfMemory;
        r.index = try a.alloc(u32, capacity);
        @memset(r.index, unused);
        r.points = try a.alloc(Point, n);
        r.levels = try a.alloc(u8, n);
    }
    // A spare high bit of an index is also a bit of the hash. Reject
    // collisions in the index table before loading the much larger
    // point array. Always compare the full place on a possible match.
    const Slot = struct {
        at: *u32,
        mask: u32,
        tag: u32,
        fn id(self: Slot) u32 {
            return if (self.at.* == unused) unused else self.at.* & self.mask;
        }
    };
    inline fn slot(r: *const PointRanks, key: u64) Slot {
        const mask: u32 = @intCast(r.index.len - 1);
        const hash: u32 = @truncate(std.hash.int(key));
        const tag = hash & ~mask;
        var i = hash & mask;
        while (true) : (i = (i +% 1) & mask) {
            const at = &r.index[i];
            if (at.* == unused or (at.* & ~mask == tag and r.points[at.* & mask].key == key))
                return .{ .at = at, .mask = mask, .tag = tag };
        }
    }
    fn add(r: *PointRanks, key: u64, y: f64, rank: u8) void {
        const place = r.slot(key);
        if (place.at.* == unused) {
            place.at.* = place.tag | r.n;
            r.points[r.n] = .{ .key = key, .y = y };
            r.levels[r.n] = rank;
            r.n += 1;
        } else {
            const p = &r.levels[place.id()];
            p.* = @min(p.*, rank);
        }
    }

    /// Order along each chain matters to the fast sequential lookup. Save
    /// the dense points alone and rebuild the process-local lookup table.
    pub fn writeCache(r: *const PointRanks, w: anytype) !void {
        try w.count(r.n);
        if (@TypeOf(w.*).measuring) {
            try w.skip(17 * @as(u64, r.n));
            return;
        }
        if (comptime @import("builtin").cpu.arch.endian() == .little and @sizeOf(Point) == 16) {
            try w.bytes(std.mem.sliceAsBytes(r.points[0..r.n]));
        } else {
            for (r.points[0..r.n]) |p| {
                try w.put(u64, p.key);
                try w.put(u64, @bitCast(p.y));
            }
        }
        try w.bytes(r.levels[0..r.n]);
    }

    pub fn readCache(a: Allocator, rd: anytype) !PointRanks {
        var r: PointRanks = .empty;
        errdefer r.deinit(a);
        const n = try rd.count(17);
        try r.reserve(a, n);
        if (comptime @import("builtin").cpu.arch.endian() == .little and @sizeOf(Point) == 16) {
            @memcpy(std.mem.sliceAsBytes(r.points), try rd.take(16 * n));
        } else {
            for (r.points) |*p| {
                p.key = try rd.get(u64);
                p.y = @bitCast(try rd.get(u64));
            }
        }
        @memcpy(r.levels, try rd.take(n));
        for (r.points, 0..) |point, i| {
            if (!(point.y >= -0.001 and point.y <= 1.001)) return error.InvalidCache;
            const place = r.slot(point.key);
            if (place.at.* != unused) return error.InvalidCache;
            place.at.* = place.tag | @as(u32, @intCast(i));
        }
        r.n = @intCast(n);
        return r;
    }

    pub fn get(r: *const PointRanks, key: u64) ?u8 {
        if (r.index.len == 0) return null;
        const i = r.slot(key).id();
        return if (i == unused) null else r.levels[i];
    }
    // A line or ring normally follows an edge in the order that it was
    // ranked, or in reverse. Verify the next place before using its rank.
    // A join or a repeated place takes one lookup to find the next run.
    const Cursor = struct {
        at: u32 = unused,
        reverse: bool = false,
        fn find(c: *Cursor, r: *const PointRanks, key: u64) ?*const Point {
            if (r.n == 0) return null;
            if (c.at != unused) {
                const next = if (c.reverse) c.at -% 1 else c.at + 1;
                if (next < r.n and r.points[next].key == key) {
                    c.at = next;
                    return &r.points[next];
                }
                const back = if (c.reverse) c.at + 1 else c.at -% 1;
                if (back < r.n and r.points[back].key == key) {
                    c.at = back;
                    c.reverse = !c.reverse;
                    return &r.points[back];
                }
            }
            c.at = r.slot(key).id();
            return if (c.at == unused) null else &r.points[c.at];
        }
    };

    fn project(r: *const PointRanks, c: *Cursor, p: s57.LonLat, rank: *u8) [2]f64 {
        if (c.find(r, placeKey(p))) |hit| {
            rank.* = r.levels[c.at];
            return .{ tile.lonToWorld(p.lon()), hit.y };
        }
        rank.* = tile.RANK_ALWAYS;
        return tile.lonLatToWorld(p.lon(), p.lat());
    }
};

/// The ranks for all edges of the cell. Edges that go on from one to the next, with
/// no third edge at the node between them, are one line: each area on one of them
/// has the other one too. A place in two lines has the rank that keeps it longer.
pub fn buildPointRanks(a: Allocator, scratch: Allocator, cell: *const s57.Cell) !PointRanks {
    var out: PointRanks = .empty;
    errdefer out.deinit(a);
    var arena = std.heap.ArenaAllocator.init(scratch);
    defer arena.deinit();
    const s = arena.allocator();

    // The edges at each node. A third one makes it the end of a line.
    const Node = struct { edges: [2]u32, count: u32 };
    var nodes = std.AutoHashMap(u64, Node).init(s);
    var tmp = std.heap.ArenaAllocator.init(scratch);
    defer tmp.deinit();
    const EdgeEnds = struct { path: s57.EdgePath, ends: [2]u64, done: bool = false };
    var edges = std.ArrayList(EdgeEnds).empty;
    try edges.ensureTotalCapacity(s, cell.edges.count());
    try nodes.ensureTotalCapacity(cell.edges.count());
    var count: usize = 0;
    for (cell.vectors) |v| {
        if (v.rcnm != s57.RCNM_VE) continue;
        const path = cell.edgePath(v.rcid);
        if (path.len() < 2) continue;
        count = std.math.add(usize, count, path.len() - 2) catch return error.OutOfMemory;
        const ends = [2]u64{ placeKey(path.first(false)), placeKey(path.first(true)) };
        const n: u32 = @intCast(edges.items.len);
        try edges.append(s, .{ .path = path, .ends = ends });
        for (ends) |e| {
            const slot = try nodes.getOrPut(e);
            if (!slot.found_existing) slot.value_ptr.* = .{ .edges = .{ n, n }, .count = 0 };
            if (slot.value_ptr.count < 2) slot.value_ptr.edges[slot.value_ptr.count] = n;
            slot.value_ptr.count += 1;
        }
    }

    // Each interior point and each distinct end has at most one slot.
    try out.reserve(a, std.math.add(usize, count, nodes.count()) catch return error.OutOfMemory);
    for (edges.items, 0..) |*first, n| {
        if (first.done) continue;
        defer _ = tmp.reset(.retain_capacity);
        const t = tmp.allocator();
        // Go back to where the line begins, or around a closed one.
        var at: u32 = @intCast(n);
        var from = first.ends[0];
        while (nodes.get(from)) |node| {
            if (node.count != 2) break;
            const next = if (node.edges[0] == at) node.edges[1] else node.edges[0];
            if (next == at or next == n) break;
            const e = edges.items[next];
            if (e.done) break;
            from = if (e.ends[1] == from) e.ends[0] else e.ends[1];
            at = next;
        }
        var line = std.ArrayList(s57.LonLat).empty;
        while (true) {
            const e = &edges.items[at];
            e.done = true;
            const forward = e.ends[0] == from;
            try e.path.append(t, &line, !forward, line.items.len != 0);
            from = if (forward) e.ends[1] else e.ends[0];
            const node = nodes.get(from) orelse break;
            if (node.count != 2) break;
            const next = if (node.edges[0] == at) node.edges[1] else node.edges[0];
            if (edges.items[next].done) break;
            at = next;
        }
        const world = try t.alloc([2]f64, line.items.len);
        for (line.items, world) |p, *w| w.* = tile.lonLatToWorld(p.lon(), p.lat());
        const ranks = try t.alloc(u8, world.len);
        try tile.edgeRanks(t, world, ranks);
        for (line.items, ranks, world) |p, rank, w| out.add(placeKey(p), w[1], rank);
    }
    return out;
}

fn placeKey(p: s57.LonLat) u64 {
    return @as(u64, @as(u32, @bitCast(p.lon_e7))) << 32 | @as(u32, @bitCast(p.lat_e7));
}

/// `part` in world coords, with the rank of each point. A closed line with ranks
/// begins at the point that stays longest: its first and its last point are one
/// place, and a tile without it would open the line.
pub fn makeWorldPart(a: Allocator, part: []const s57.LonLat, ranks: ?*const PointRanks) !WPart {
    const kept: []u8 = if (ranks != null) try a.alloc(u8, part.len) else &.{};
    const wp = try a.alloc([2]f64, part.len);
    var wbb = [4]f64{ 1e9, 1e9, -1e9, -1e9 };
    var cursor: PointRanks.Cursor = .{};
    for (part, wp, 0..) |pt, *w, i| {
        w.* = if (ranks) |r| r.project(&cursor, pt, &kept[i]) else tile.lonLatToWorld(pt.lon(), pt.lat());
        wbb[0] = @min(wbb[0], w[0]);
        wbb[1] = @min(wbb[1], w[1]);
        wbb[2] = @max(wbb[2], w[0]);
        wbb[3] = @max(wbb[3], w[1]);
    }
    if (kept.len > 1) {
        const end = part.len - 1;
        if (placeKey(part[0]) != placeKey(part[end])) {
            // A line can begin in the middle of one with ranks, and keeps its ends.
            kept[0] = tile.RANK_ALWAYS;
            kept[end] = tile.RANK_ALWAYS;
        } else {
            const first = std.mem.indexOfMin(u8, kept[0..end]);
            if (kept[first] < kept[0]) {
                std.mem.rotate([2]f64, wp[0..end], first);
                std.mem.rotate(u8, kept[0..end], first);
                wp[end] = wp[0];
                kept[end] = kept[0];
            }
        }
    }
    return .{ .pts = wp, .bbox = geomBounds(part), .wbbox = wbb, .boxes = try tile.worldBoxes(a, wp), .ranks = kept };
}

/// The points of a part for the clip at the box of a tile. With a cut at a
/// finer chart before the clip (clipRunsOutsideCover), it has each point that the
/// detail keeps, also outside the box.
fn projectPart(a: Allocator, w: WPart, z: u8, x: u32, y: u32, box: tile.Box, detail: tile.Detail, each_point: bool) ![]mvt.Point {
    const keep: ?tile.Keep = .init(w.ranks, z, detail);
    if (!each_point) return tile.worldToTiles(a, w.pts, w.boxes, keep, z, x, y, tile.EXTENT, box);
    const proj = try a.alloc(mvt.Point, w.pts.len);
    const to = tile.Projector.init(z, x, y, tile.EXTENT);
    const k = keep orelse {
        to.all(w.pts, proj);
        return proj;
    };
    var n: usize = 0;
    for (w.pts, k.ranks) |p, rank| if (rank <= k.most) {
        proj[n] = to.one(p);
        n += 1;
    };
    return proj[0..n];
}

/// The ring of one part of an area in a tile, for a part with ranks. A ring that
/// the ranks make too small for an area comes with each of its points.
fn clipWorldPoly(a: Allocator, w: WPart, proj: []const mvt.Point, z: u8, x: u32, y: u32, box: tile.Box, detail: tile.Detail) ![]const mvt.Point {
    var ring = try tile.dedupCollinear(a, try tile.clipPolygon(a, proj, box));
    if (ring.len < 3) ring = try tile.dedupCollinear(a, try tile.clipPolygon(a, try tile.worldToTiles(a, w.pts, w.boxes, null, z, x, y, tile.EXTENT, box), box));
    return if (ring.len >= 3 and tile.ringVisible(ring, detail)) ring else &.{};
}

fn hasRanks(w: ?WPart) bool {
    return if (w) |p| p.ranks.len > 0 else false;
}

/// The cached world coords of part `pi` of feature `fi`, whose lon/lat points
/// are `gp`. Null when the cell has no cache, as on the live path.
fn worldPart(geo_world: ?GeoWorld, fi: usize, pi: usize, gp: []const s57.LonLat) ?WPart {
    const gw = geo_world orelse return null;
    const parts = (if (fi < gw.len) gw[fi] else null) orelse return null;
    return if (pi < parts.len and parts[pi].pts.len == gp.len) parts[pi] else null;
}

/// World coords (web-mercator [0,1]) parallel to a geo cache: each line/area
/// point's tile-independent projection, computed ONCE per cell so the baker
/// reprojects cheaply per tile (tile.worldToTile, no tan/log) instead of running
/// the transcendental projection for every tile a feature touches. Built from the
/// assembled geo cache, so [fi][part] lines up with GeoParts.
pub const GeoWorld = []const ?[]WPart;

pub fn buildGeoWorld(a: Allocator, geo: GeoParts, ranks: ?*const PointRanks) !GeoWorld {
    const out = try a.alloc(?[]WPart, geo.len);
    for (geo, 0..) |maybe_parts, i| {
        out[i] = null;
        const parts = maybe_parts orelse continue;
        out[i] = try projectParts(a, parts, ranks);
    }
    return out;
}

pub fn projectParts(a: Allocator, parts: []const []const s57.LonLat, ranks: ?*const PointRanks) ![]WPart {
    const out = try a.alloc(WPart, parts.len);
    for (parts, out) |part, *w| w.* = try makeWorldPart(a, part, ranks);
    return out;
}

/// The feature's assembled line/area parts: the baker's cached copy if present,
/// else assembled now (the live path).
pub fn featureParts(a: Allocator, cell: s57.Cell, geo: ?GeoParts, fi: usize, f: s57.Feature) ![][]s57.LonLat {
    if (geo) |g| if (fi < g.len) if (g[fi]) |p| return p;
    return cell.geometryParts(a, f);
}

/// The feature's area representative (label) point: the per-cell cached value (baker
/// path) if present, else an on-demand polylabel search (live single-tile path).
/// Byte-identical either way — the cache is the same search precomputed once.
pub fn labelPoint(a: Allocator, cell: s57.Cell, fi: usize, geo_parts: [][]s57.LonLat) ?s57.LonLat {
    // Use the cache only when it holds a point for this feature; a null slot means
    // "not cached" (an unlabelled feature, or one the cache skipped) and falls back to
    // a live search — so the cached path is always byte-identical to the live one.
    if (cell.label_cache) |lc| if (fi < lc.len) if (lc[fi]) |p| return p;
    if (cell.anchors) |s| if (s[fi]) |p| return p;
    return keepAnchor(cell, fi, coveredMiddle(a, geo_parts, cell.mcovrCoverage(a)));
}

fn keepAnchor(cell: s57.Cell, fi: usize, at: ?s57.LonLat) ?s57.LonLat {
    if (cell.anchors) |s| s[fi] = at;
    return at;
}

/// The middle of the part of an area that the chart covers (M_COVR). An area can go on
/// past the coverage, and a sign there seems to be data of this chart. `covered` has the
/// rings of each M_COVR.
fn coveredMiddle(a: Allocator, area: []const []s57.LonLat, covered: []const []const []const s57.LonLat) ?s57.LonLat {
    const middle = s57.areaRepresentativePoint(a, area) orelse return null;
    if (covered.len == 0) return middle;
    for (covered) |rings| {
        if (geometry.boolean.pointInEvenOdd(pointRings(a, rings) catch return middle, middle.lon_e7, middle.lat_e7)) return middle;
    }
    return largestMiddle(a, area, covered) catch null orelse middle;
}

/// The middle of the largest part of `area` in one of `covered`, or null.
fn largestMiddle(a: Allocator, area: []const []s57.LonLat, covered: []const []const []const s57.LonLat) !?s57.LonLat {
    const inEvenOdd = geometry.boolean.pointInEvenOdd;
    var most: f64 = 0;
    var best: ?s57.LonLat = null;
    for (covered) |ground| {
        const rings = try geometry.boolean.compute(a, try pointRings(a, area), try pointRings(a, ground), .intersect);
        for (rings, 0..) |outer, i| {
            // The size of a part with holes is the one of its outer ring.
            const size = @abs(ringSize(outer));
            const hole = for (rings, 0..) |ring, j| {
                if (i != j and @abs(ringSize(ring)) > size and inEvenOdd(&.{ring}, outer[0].x, outer[0].y)) break true;
            } else false;
            if (hole or size <= most) continue;
            var part = std.ArrayList([]s57.LonLat).empty;
            for (rings, 0..) |ring, j| {
                if (i != j and !inEvenOdd(&.{outer}, ring[0].x, ring[0].y)) continue;
                const points = try a.alloc(s57.LonLat, ring.len + 1);
                for (ring, points[0..ring.len]) |p, *q| q.* = .{ .lon_e7 = @intCast(p.x), .lat_e7 = @intCast(p.y) };
                points[ring.len] = points[0];
                try part.insert(a, if (i == j) 0 else part.items.len, points);
            }
            best = s57.areaRepresentativePoint(a, part.items) orelse continue;
            most = size;
        }
    }
    return best;
}

/// The rings in which a sign beside its pivot must lie: those of the area, without the
/// ground that the chart does not cover.
fn signGround(a: Allocator, cell: s57.Cell, fi: usize, sign: []const u8, pivot: s57.LonLat, area: []const []s57.LonLat) ![]const []const s57.LonLat {
    if (!sign_fit.isOffset(sign)) return area;
    if (cell.sign_ground) |c| if (fi < c.len) if (c[fi]) |rings| return if (rings.len == 0) area else rings;
    return (try coveredPart(a, cell.mcovrCoverage(a), pivot, area)) orelse area;
}

var sign_fit_lock: @import("tiles").pmtiles.Lock = .{};

/// sign_fit.fitOf for the area `fi`, from the slot of the chart when the same sign
/// was asked for before (Cell.sign_fits). A bake asks for it in each tile that the
/// area touches, and the answer reads each edge of the area.
fn signFit(a: Allocator, cell: s57.Cell, fi: usize, sign: []const u8, pivot: s57.LonLat, area: []const []s57.LonLat, rotation: f64, north: bool) !sign_fit.Fit {
    const slots: []s57.SignFit = cell.sign_fits orelse &.{};
    const held = fi < slots.len and sign.len <= 16 and sign_fit.isOffset(sign);
    if (held) {
        sign_fit_lock.lock();
        defer sign_fit_lock.unlock();
        const s = &slots[fi];
        // The bits of the turn are compared, so that a NaN is no hit for ever.
        if (s.set and s.north == north and @as(u64, @bitCast(s.rotation)) == @as(u64, @bitCast(rotation)) and
            s.pivot.lon_e7 == pivot.lon_e7 and s.pivot.lat_e7 == pivot.lat_e7 and std.mem.eql(u8, s.name[0..s.name_len], sign))
            return .{ .north_up = s.north_up, .turned = s.turned };
    }
    const fit = sign_fit.fitOf(try signGround(a, cell, fi, sign, pivot, area), pivot, sign, rotation, north);
    if (held) {
        sign_fit_lock.lock();
        defer sign_fit_lock.unlock();
        var s: s57.SignFit = .{ .set = true, .name_len = @intCast(sign.len), .rotation = rotation, .north = north, .pivot = pivot, .north_up = fit.north_up, .turned = fit.turned };
        @memcpy(s.name[0..sign.len], sign);
        slots[fi] = s;
    }
    return fit;
}

/// The part of `area` in the coverage that has the pivot, or null when it is all of it.
fn coveredPart(a: Allocator, covered: []const []const []const s57.LonLat, pivot: s57.LonLat, area: []const []s57.LonLat) !?[]const []const s57.LonLat {
    for (covered) |rings| {
        const ground = try pointRings(a, rings);
        if (!geometry.boolean.pointInEvenOdd(ground, pivot.lon_e7, pivot.lat_e7)) continue;
        const all = try pointRings(a, area);
        if (@import("coverage_proof.zig").prove(ground, all)) return null;
        const past = try geometry.boolean.computeOr(a, all, ground, .diff, all);
        if (past.len == 0) return null;
        const part = try geometry.boolean.computeOr(a, all, ground, .intersect, all);
        const out = try a.alloc([]const s57.LonLat, part.len);
        for (part, out) |ring, *q| {
            const points = try a.alloc(s57.LonLat, ring.len);
            for (ring, points) |p, *t| t.* = .{ .lon_e7 = @intCast(p.x), .lat_e7 = @intCast(p.y) };
            q.* = points;
        }
        return out;
    }
    return null;
}

test "the ground of a sign beside its pivot is the covered part, or all of the area" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const P = s57.LonLat;
    const box = struct {
        fn box(al: Allocator, w: f64, e: f64) []P {
            return al.dupe(P, &.{ P.init(w, 50), P.init(e, 50), P.init(e, 51), P.init(w, 51), P.init(w, 50) }) catch unreachable;
        }
    }.box;
    const area: []const []P = &.{box(a, 10, 12)};
    try std.testing.expectEqual(null, try coveredPart(a, &.{}, P.init(10.5, 50.5), area));
    try std.testing.expectEqual(null, try coveredPart(a, &.{&.{box(a, 9, 13)}}, P.init(10.5, 50.5), area));
    const part = (try coveredPart(a, &.{&.{box(a, 9, 11)}}, P.init(10.5, 50.5), area)).?;
    var east: f64 = 0;
    for (part) |ring| for (ring) |q| {
        east = @max(east, q.lon());
    };
    try std.testing.expectEqual(11, east);
    // Only these streams have a place in the cache.
    try std.testing.expect(placesOffset("ViewingGroup:26010;PointInstruction:EMGMAR01;PointInstruction:INFARE51;"));
    try std.testing.expect(!placesOffset("ColorFill:DEPVS;TextInstruction:INFARE51;PointInstruction:EMGMAR01"));
}

fn pointRings(a: Allocator, rings: anytype) ![]const []const geometry.boolean.Pt {
    const out = try a.alloc([]const geometry.boolean.Pt, rings.len);
    for (rings, out) |ring, *q| {
        const points = try a.alloc(geometry.boolean.Pt, ring.len);
        for (ring, points) |p, *t| t.* = .{ .x = p.lon_e7, .y = p.lat_e7 };
        q.* = points;
    }
    return out;
}

/// Two times the signed size of a ring, in square units.
fn ringSize(ring: []const geometry.boolean.Pt) f64 {
    var sum: f64 = 0;
    var last = ring[ring.len - 1];
    for (ring) |p| {
        sum += @as(f64, @floatFromInt(last.x - ring[0].x)) * @as(f64, @floatFromInt(p.y - ring[0].y)) - @as(f64, @floatFromInt(p.x - ring[0].x)) * @as(f64, @floatFromInt(last.y - ring[0].y));
        last = p;
    }
    return sum;
}

test "the sign of an area that goes on past the coverage is in the covered part" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const P = s57.LonLat;
    const box = struct {
        fn box(al: Allocator, w: f64, s: f64, e: f64, n: f64) []P {
            return al.dupe(P, &.{ P.init(w, s), P.init(e, s), P.init(e, n), P.init(w, n), P.init(w, s) }) catch unreachable;
        }
    }.box;
    const area: []const []P = &.{box(a, 10, 50, 10.4, 50.1)};
    const at = struct {
        fn at(p: ?P) [2]f64 {
            return .{ @round(p.?.lon() * 1e4) / 1e4, @round(p.?.lat() * 1e4) / 1e4 };
        }
    }.at;
    // All covered, and with no M_COVR: the middle of the area.
    try std.testing.expectEqual([2]f64{ 10.2, 50.05 }, at(coveredMiddle(a, area, &.{})));
    try std.testing.expectEqual([2]f64{ 10.2, 50.05 }, at(coveredMiddle(a, area, &.{&.{box(a, 9, 49, 11, 51)}})));
    // The west fifth is covered.
    const west = box(a, 9, 49, 10.08, 51);
    try std.testing.expectEqual([2]f64{ 10.04, 50.05 }, at(coveredMiddle(a, area, &.{&.{west}})));
    // Of two parts the larger one has the sign, and not a hole of the coverage in it.
    try std.testing.expectEqual([2]f64{ 10.35, 50.05 }, at(coveredMiddle(a, area, &.{ &.{west}, &.{box(a, 10.3, 49, 11, 51)} })));
    const p = coveredMiddle(a, area, &.{&.{ box(a, 10.25, 49, 11, 51), box(a, 10.3, 50.03, 10.35, 50.07) }}).?;
    try std.testing.expect(p.lon() > 10.25 and !(p.lon() > 10.3 and p.lon() < 10.35 and p.lat() > 50.03 and p.lat() < 50.07));
    // An area on ground with no data keeps its middle.
    try std.testing.expectEqual([2]f64{ 10.2, 50.05 }, at(coveredMiddle(a, area, &.{&.{box(a, 9, 49, 9.5, 51)}})));
}

/// Anchor for a centred label / point symbol / info marker on a line or area
/// feature: a LINE anchors at the middle of its length, an AREA at its
/// representative pole-of-inaccessibility point (labelPoint). A point feature
/// anchors at its node and never reaches here. `geo_parts` is the assembled
/// line/area geometry. A line is never polylabelled like an area: that drifts
/// its label/symbol off the line.
fn featureAnchor(a: Allocator, cell: s57.Cell, f: s57.Feature, fi: usize, geo_parts: [][]s57.LonLat) ?s57.LonLat {
    if (f.prim == 2) {
        // The projection of each vertex of a long line is work for each tile.
        if (cell.label_cache) |lc| if (fi < lc.len) if (lc[fi]) |p| return p;
        if (cell.anchors) |s| if (s[fi]) |p| return p;
        return keepAnchor(cell, fi, lineMiddle(geo_parts));
    }
    return labelPoint(a, cell, fi, geo_parts);
}

/// `featureAnchor` where a finer chart does not cover it. A sign there would lie on the
/// ground of the finer chart, which says itself what is there.
fn seenAnchor(a: Allocator, cell: s57.Cell, f: s57.Feature, fi: usize, geo_parts: [][]s57.LonLat, z: u8, x: u32, y: u32, opts: CellOpts) ?s57.LonLat {
    const at = featureAnchor(a, cell, f, fi, geo_parts) orelse return null;
    if (opts.cover_clip) |cc| if (coveredByFiner(cc, at.lon(), at.lat(), z, x, y)) return null;
    return at;
}

/// The point at half the length of a line, as the rules place the symbols and
/// the text of a curve (LinePlacement:Relative,0.5). The length is that of the
/// drawing, in web-mercator. The gap between two parts has no length, so the
/// point is always on the line. A line with no length gives its first point.
fn lineMiddle(geo_parts: []const []s57.LonLat) ?s57.LonLat {
    return lineAt(geo_parts, lineLength(geo_parts) / 2);
}

fn lineLength(geo_parts: []const []s57.LonLat) f64 {
    var total: f64 = 0;
    for (geo_parts) |p| {
        for (0..p.len -| 1) |i| total += worldLen(p[i], p[i + 1]);
    }
    return total;
}

/// The point of a line at the length `along` from its start.
fn lineAt(geo_parts: []const []s57.LonLat, along: f64) ?s57.LonLat {
    const first: ?s57.LonLat = for (geo_parts) |p| {
        if (p.len > 0) break p[0];
    } else null;
    if (!(along > 0)) return first;
    var left = along;
    var last = first;
    for (geo_parts) |p| {
        for (0..p.len -| 1) |i| {
            const len = worldLen(p[i], p[i + 1]);
            if (len <= 0) continue;
            // At the end of a part, the rounding does not move the point to the next.
            if (left <= len * (1 + 1e-9)) {
                const a = tile.lonLatToWorld(p[i].lon(), p[i].lat());
                const b = tile.lonLatToWorld(p[i + 1].lon(), p[i + 1].lat());
                const t = @min(left / len, 1);
                // A straight line in web-mercator, as the tiles draw it.
                const at = tile.tileToLonLat(a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1]), 0, 0, 0, 1);
                return s57.LonLat.init(at[0], at[1]);
            }
            left -= len;
            last = p[i + 1];
        }
    }
    return last; // the rounding of the sum left a rest past the last segment
}

fn worldLen(a: s57.LonLat, b: s57.LonLat) f64 {
    const wa = tile.lonLatToWorld(a.lon(), a.lat());
    const wb = tile.lonLatToWorld(b.lon(), b.lat());
    return std.math.hypot(wb[0] - wa[0], wb[1] - wa[1]);
}

/// A winding line from south to north, for the tests of the ranks.
fn windingLine(comptime n: usize) [n]s57.write.Point {
    var out: [n]s57.write.Point = undefined;
    for (&out, 0..) |*p, i| {
        const t: f64 = @floatFromInt(i);
        p.* = .{ .lon = -76.47 + 0.004 * @sin(t * 0.05) + 0.0006 * @sin(t * 0.9) + 0.0001 * @sin(t * 2.3), .lat = 38.90 + 0.0002 * t };
    }
    return out;
}

fn lonLat(p: s57.write.Point) s57.LonLat {
    return .{ .lon_e7 = @intFromFloat(@round(p.lon * 1e7)), .lat_e7 = @intFromFloat(@round(p.lat * 1e7)) };
}

test "a line with no length past a pole has no places for its number" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const low = lonLat(.{ .lon = -76.4, .lat = 38.9 });
    for ([_]f64{ 90, -90, 95, -95, 179 }) |lat| {
        const high = lonLat(.{ .lon = -76.3, .lat = lat });
        // Two lines leave the chart, and the third is one point.
        for ([_][2]s57.LonLat{ .{ low, high }, .{ high, low }, .{ high, high } }) |line| {
            var points = line;
            const parts = [_][]s57.LonLat{&points};
            const middle = lineMiddle(&parts) orelse continue;
            _ = try linePlaces(a, &parts, middle, 12000);
            _ = try linePlaces(a, &parts, high, 12000);
        }
    }
    // A line on the chart keeps its places.
    var points = [_]s57.LonLat{ low, lonLat(.{ .lon = -76.3, .lat = 38.95 }) };
    const parts = [_][]s57.LonLat{&points};
    const places = (try linePlaces(a, &parts, lineMiddle(&parts).?, 12000)).?;
    try std.testing.expect(places[0].len >= 3);
}

test "two areas on one line keep the same points of it in each tile" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const n = 400;
    const shared = windingLine(n);
    var b = try s57.write.Builder.init(std.testing.allocator, .{ .dsnm = "TEST01.000", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    // One area is west of the line, and the other one is east. Their rings begin
    // at the two ends of the line.
    var west: [n + 3]s57.write.Point = undefined;
    @memcpy(west[0..n], &shared);
    west[n] = .{ .lon = -76.55, .lat = shared[n - 1].lat };
    west[n + 1] = .{ .lon = -76.55, .lat = shared[0].lat };
    west[n + 2] = shared[0];
    var east: [n + 3]s57.write.Point = undefined;
    @memcpy(east[0..n], &shared);
    std.mem.reverse(s57.write.Point, east[0..n]);
    east[n] = .{ .lon = -76.40, .lat = shared[0].lat };
    east[n + 1] = .{ .lon = -76.40, .lat = shared[n - 1].lat };
    east[n + 2] = east[0];
    for ([_][]const s57.write.Point{ &west, &east }) |ring| _ = try b.area(try b.objectCode("DEPARE"), &.{ring}, &.{});
    var cell = try s57.parseCell(std.testing.allocator, try s57.write.writeCell(a, b.cell(), null));
    defer cell.deinit();

    const ranks = try buildPointRanks(a, std.testing.allocator, &cell);
    const box = tile.Box.default(tile.EXTENT, 64);
    var tiles_seen: usize = 0;
    var fewer = false;
    for (9..17) |zoom| {
        const z: u8 = @intCast(zoom);
        const first = tile.tileAt(-76.4751, shared[n - 1].lat, z);
        const last = tile.tileAt(-76.4649, shared[0].lat, z);
        for ([_]tile.Detail{ .native, .fill_down }) |detail| for (first.x..last.x + 1) |x| for (first.y..last.y + 1) |y| {
            var on_line: [2]std.AutoHashMapUnmanaged(mvt.Point, void) = .{ .empty, .empty };
            var all: std.AutoHashMapUnmanaged(mvt.Point, void) = .empty;
            const to = tile.Projector.init(z, @intCast(x), @intCast(y), tile.EXTENT);
            for (shared) |p| try all.put(a, to.one(tile.lonLatToWorld(lonLat(p).lon(), lonLat(p).lat())), {});
            for (cell.features, &on_line) |f, *set| {
                const parts = try cell.areaGeometryParts(a, f);
                const w = try makeWorldPart(a, parts[0], &ranks);
                const proj = try projectPart(a, w, z, @intCast(x), @intCast(y), box, detail, false);
                for (try clipWorldPoly(a, w, proj, z, @intCast(x), @intCast(y), box, detail)) |q| {
                    if (q.x > box.min and q.y > box.min and q.x < box.max and q.y < box.max and all.contains(q)) try set.put(a, q, {});
                }
            }
            errdefer std.debug.print("z{d}/{d}/{d}: {d} and {d} points of {d}\n", .{ z, x, y, on_line[0].count(), on_line[1].count(), all.count() });
            try std.testing.expectEqual(on_line[0].count(), on_line[1].count());
            var it = on_line[0].keyIterator();
            while (it.next()) |q| try std.testing.expect(on_line[1].contains(q.*));
            if (on_line[0].count() > 2) tiles_seen += 1;
            if (z == 12 and on_line[0].count() > 2 and on_line[0].count() < n / 4) fewer = true;
        };
    }
    try std.testing.expect(tiles_seen > 20 and fewer);
}

test "a closed line in two edges stays closed" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // An island with a wavy coast. The coast begins at the start of the first edge,
    // and the ranks at its end.
    const n = 300;
    var pts: [n + 1]s57.write.Point = undefined;
    for (&pts, 0..) |*p, i| {
        const t = -@as(f64, @floatFromInt(i % n)) / n * 2 * std.math.pi;
        const r = 0.02 + 0.0015 * @sin(t * 7) + 0.0004 * @sin(t * 31);
        p.* = .{ .lon = -76.4 + r * @cos(t + 0.35), .lat = 38.9 + r * @sin(t + 0.35) };
    }
    var b = try s57.write.Builder.init(std.testing.allocator, .{ .dsnm = "TEST01.000", .params = .{ .cscl = 12000 } });
    defer b.deinit();
    const v0 = try b.node(s57.RCNM_VC, pts[0]);
    const v1 = try b.node(s57.RCNM_VC, pts[140]);
    const e0 = try b.edge(v0, v1, pts[1..140]);
    const e1 = try b.edge(v1, v0, pts[141..n]);
    _ = try b.feature(try b.objectCode("LNDARE"), 3, &.{
        .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = e0 }, .ornt = 1, .usag = 1, .mask = 255 },
        .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = e1 }, .ornt = 1, .usag = 1, .mask = 255 },
    }, &.{});
    var cell = try s57.parseCell(std.testing.allocator, try s57.write.writeCell(a, b.cell(), null));
    defer cell.deinit();
    const ranks = try buildPointRanks(a, std.testing.allocator, &cell);
    const parts = try cell.areaGeometryParts(a, cell.features[0]);
    try std.testing.expectEqual(1, parts.len);
    // The case has its point: the place where the coast begins does not stay.
    try std.testing.expect(ranks.get(placeKey(parts[0][0])).? > tile.RANK_ALWAYS);
    const coast = try makeWorldPart(a, parts[0], &ranks);
    try std.testing.expectEqual(parts[0].len, coast.pts.len);
    for (0..17) |zoom| {
        const z: u8 = @intCast(zoom);
        const t = tile.tileAt(-76.4, 38.9, z);
        for ([_]tile.Detail{ .native, .fill_down }) |detail| for ([_]bool{ false, true }) |each_point| {
            const proj = try projectPart(a, coast, z, t.x, t.y, tile.Box.default(tile.EXTENT, 64), detail, each_point);
            errdefer std.debug.print("z{d}: {d} points\n", .{ z, proj.len });
            try std.testing.expect(proj.len >= 2);
            try std.testing.expectEqual(proj[0], proj[proj.len - 1]);
        };
    }
}

test "a line in two edges has the ranks of the whole line" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const line = windingLine(200);
    var of: [3]PointRanks = undefined;
    // Whole, in two edges, and in two edges with a third one at the place between.
    for (&of, 0..) |*o, i| {
        var b = try s57.write.Builder.init(std.testing.allocator, .{ .dsnm = "TEST01.000", .params = .{ .cscl = 12000 } });
        defer b.deinit();
        const coast = try b.objectCode("COALNE");
        if (i == 0) {
            _ = try b.line(coast, &line, &.{});
        } else {
            _ = try b.line(coast, line[70..], &.{});
            _ = try b.line(coast, line[0..71], &.{});
        }
        if (i == 2) _ = try b.line(coast, &.{ line[70], .{ .lon = -76.6, .lat = 38.9 } }, &.{});
        var cell = try s57.parseCell(std.testing.allocator, try s57.write.writeCell(a, b.cell(), null));
        defer cell.deinit();
        o.* = try buildPointRanks(a, std.testing.allocator, &cell);
    }
    try std.testing.expectEqual(line.len, of[0].count());
    for (of[0].points[0..of[0].n], of[0].levels[0..of[0].n]) |p, rank| {
        try std.testing.expectEqual(rank, of[1].get(p.key).?);
        try std.testing.expectEqual(p.y, of[1].points[of[1].slot(p.key).id()].y);
    }
    const middle = placeKey(lonLat(line[70]));
    try std.testing.expect(of[0].get(middle).? > tile.RANK_ALWAYS);
    try std.testing.expectEqual(tile.RANK_ALWAYS, of[2].get(middle).?);
}

test "lineMiddle: half the length of the line, not its middle vertex" {
    const pt = s57.LonLat.init;
    const near = struct {
        fn f(want: s57.LonLat, parts: []const []s57.LonLat) !void {
            const got = lineMiddle(parts).?;
            try std.testing.expect(@abs(got.lon_e7 - want.lon_e7) <= 1);
            try std.testing.expect(@abs(got.lat_e7 - want.lat_e7) <= 1);
        }
    }.f;
    try std.testing.expect(lineMiddle(&.{}) == null);
    var none: [0]s57.LonLat = .{};
    try std.testing.expect(lineMiddle(&.{&none}) == null);
    // Two points: the middle vertex is the end of the line.
    var two = [_]s57.LonLat{ pt(10, 0), pt(20, 0) };
    try near(pt(15, 0), &.{&two});
    // The vertices are close together at one end.
    var dense = [_]s57.LonLat{ pt(0, 0), pt(0.1, 0), pt(0.2, 0), pt(0.3, 0), pt(10, 0) };
    try near(pt(5, 0), &.{&dense});
    // The gap between two parts has no length: 4 + 4 degrees of line.
    var west = [_]s57.LonLat{ pt(0, 0), pt(4, 0) };
    var east = [_]s57.LonLat{ pt(50, 0), pt(54, 0) };
    try near(pt(4, 0), &.{ &west, &east });
    var east6 = [_]s57.LonLat{ pt(50, 0), pt(56, 0) };
    try near(pt(51, 0), &.{ &west, &east6 });
    // A north-south line: the middle of the drawing is north of the mean
    // latitude, because web-mercator stretches toward the pole.
    var north = [_]s57.LonLat{ pt(0, 0), pt(0, 60) };
    try std.testing.expectApproxEqAbs(@as(f64, 35.264), lineMiddle(&.{&north}).?.lat(), 0.001);
    // No length: the first point.
    var dot = [_]s57.LonLat{ pt(7, 7), pt(7, 7) };
    try near(pt(7, 7), &.{&dot});
}

test "the dashes of a complex line style have the pen of the style" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const info = linestyle.Info{ .period_px = 40, .on_runs = &.{.{ 0, 20 }}, .symbols = &.{}, .color_token = "CHMGD", .width_px = 1.2 };
    var line = [_]s57.LonLat{ s57.LonLat.init(-90, 0), s57.LonLat.init(90, 0) };
    const parts = [_][]s57.LonLat{&line};
    const box = tile.Box.default(tile.EXTENT, tile.BUFFER);
    const meta = rs.FeatureMeta{};
    // The running pen of the instructions is black (instructions.parse).
    var drawn = @import("render").inspect.InspectSurface.init(a);
    try linestyle.drawComplexLine(a, &parts, info, "CTYARE51", "CHBLK", true, 0, 0, 0, box, &meta, drawn.asSurface());
    const calls = drawn.features.items[0].calls.items;
    try std.testing.expect(calls.len > 1);
    for (calls) |c| try std.testing.expectEqualStrings("CHMGD", c.stroke_line.token);
    var baked = TileSurface.init(a, .mvt);
    try linestyle.drawComplexLine(a, &parts, info, "CTYARE51", "CHBLK", true, 0, 0, 0, box, &meta, baked.asSurface());
    try std.testing.expectEqualStrings("CHMGD", findProp(baked.lines.items[0].properties, "color_token").?.string);
    // A style with no pen keeps the color of the instruction.
    var bare = info;
    bare.color_token = "";
    try std.testing.expectEqualStrings("CHGRD", bare.pen("CHGRD"));
}

/// True when `variant` is a usable display-variant stream that genuinely differs
/// from the default `base` stream — i.e. this feature's portrayal actually changes
/// under the override, so it needs a two-pass (rank 0/1) split. An absent, errored,
/// or byte-identical variant means the feature is style-independent: it stays a
/// single common pass (rank 2), keeping its tile footprint unchanged.
fn variantDiffers(base: []const u8, variant: ?[]const u8) bool {
    const v = variant orelse return false;
    if (std.mem.startsWith(u8, v, "ERROR:")) return false;
    return !std.mem.eql(u8, base, v);
}

fn isDangerClass(objl: u16) bool {
    return switch (objl) {
        86, 153, 159 => true, // OBSTRN, UWTROC, WRECKS
        else => false,
    };
}

/// The entry of a danger in CellOpts.dangers. Null for an object of another
/// class, and for a portrayal that ran with the settings of the mariner.
fn dangerEntry(f: s57.Feature, fi: usize, dangers: ?[]const s57.danger.Entry) ?s57.danger.Entry {
    if (!isDangerClass(f.objl)) return null;
    const list = dangers orelse return null;
    return if (fi < list.len) list[fi] else .unknown;
}

/// The FeatureMeta.danger of the marks of `f` that are the same for each setting.
fn dangerMeta(f: s57.Feature, fi: usize, opts: CellOpts) ?rs.Danger {
    return switch (dangerEntry(f, fi, opts.dangers) orelse return null) {
        .unknown => .{ .kind = .unknown },
        .fixed, .choice => .{ .kind = .fixed },
    };
}

/// Walks the results of the danger rules for one feature: each stream with the
/// settings that it is for. No two of them show for the same settings. The two
/// sides of the safety depth are one item when they differ only in the glyphs
/// that the surfaces select again: the digits of the depth, and DANGER01 or
/// DANGER02.
const DangerMarks = struct {
    choice: s57.danger.Choice,
    at: usize = 0,

    const Item = struct { stream: []const u8, danger: rs.Danger };

    fn next(self: *DangerMarks, a: Allocator) !?Item {
        while (self.at < 2 * s57.danger.Outcome.count) {
            const o = self.at / 2;
            const below = self.at % 2 == 1;
            self.at += 1;
            const shoal = self.choice.shoal[o] orelse continue;
            const both = if (self.choice.deep[o]) |deep| try sameMarks(a, shoal, deep) else true;
            if (both and below) continue;
            return .{ .stream = if (below) self.choice.deep[o].? else shoal, .danger = .{
                .kind = switch (std.enums.values(s57.danger.Outcome)[o]) {
                    .normal => .normal,
                    .isolated => .isolated,
                    .shallow => .shallow,
                },
                .depth = self.choice.depth,
                .water = self.choice.water orelse std.math.inf(f64),
                .deep = if (both) null else below,
            } };
        }
        return null;
    }

    fn sameMarks(a: Allocator, shoal: []const u8, deep: []const u8) !bool {
        if (std.mem.eql(u8, shoal, deep)) return true;
        const ring = try std.mem.replaceOwned(u8, a, deep, "SOUNDGC2", "SOUNDSC3");
        const digits = try std.mem.replaceOwned(u8, a, ring, "PointInstruction:SOUNDG", "PointInstruction:SOUNDS");
        return std.mem.eql(u8, shoal, try std.mem.replaceOwned(u8, a, digits, "PointInstruction:DANGER02", "PointInstruction:DANGER01"));
    }
};

/// What the rules of one feature say, read from its instruction streams
/// (instructions.parse). It is the same for each tile, so a bake reads it once.
pub const ParsedFeature = struct {
    base: instructions.Portrayal,
    /// The display variant that differs from the base (S-52 boundary §8.6.1 /
    /// point-symbol §11.2.2 / sector-leg axes), which needs a second pass.
    second: ?*const instructions.Portrayal = null,
    axis: enum { none, plain, simplified, lights } = .none,
    /// The marks of a danger for each setting of the mariner, in place of the base.
    marks: ?[]const Mark = null,
    /// A national pass differs from the base only in the label text, so each
    /// one goes in as an alternative text list rather than a second drawn pass.
    nat_texts: []const ParsedLang = &.{},

    const Mark = struct { drawing: instructions.Portrayal, danger: rs.Danger };
};

/// The ParsedFeature of each feature of a cell. Null where the rules gave no
/// drawing, or an error.
pub const ParsedFeatures = []const ?*const ParsedFeature;

/// The instruction streams of one feature: each display variant has the default
/// stream when the feature looks the same in it.
const Streams = struct {
    base: []const u8,
    plain: ?[]const u8,
    simplified: ?[]const u8,
    lights: ?[]const u8,
};

fn parseKept(a: Allocator, stream: []const u8) !*const instructions.Portrayal {
    const p = try a.create(instructions.Portrayal);
    p.* = try instructions.parse(a, stream);
    return p;
}

fn parseFeature(a: Allocator, f: s57.Feature, fi: usize, st: Streams, national: []const LangStreams, danger: ?s57.danger.Entry) !ParsedFeature {
    var out = ParsedFeature{ .base = try instructions.parse(a, st.base) };
    var nat_list = std.ArrayList(ParsedLang).empty;
    for (national) |p| {
        if (fi >= p.streams.len or !variantDiffers(st.base, p.streams[fi])) continue;
        try nat_list.append(a, .{ .lang = p.lang, .texts = (try instructions.parse(a, p.streams[fi].?)).texts });
    }
    out.nat_texts = nat_list.items;
    if (danger) |e| if (e == .choice) {
        var marks = std.ArrayList(ParsedFeature.Mark).empty;
        var it = DangerMarks{ .choice = e.choice };
        while (try it.next(a)) |m| try marks.append(a, .{ .drawing = try instructions.parse(a, m.stream), .danger = m.danger });
        out.marks = marks.items;
        return out;
    };
    // The sector-leg axis first: only LightSectored features carry a lights
    // variant, and none of those carries a simplified one, so the two point axes
    // never need a four-way split.
    if (f.prim == 1 and variantDiffers(st.base, st.lights)) {
        out.axis = .lights;
        out.second = try parseKept(a, st.lights.?);
    } else if (f.prim == 1 and variantDiffers(st.base, st.simplified)) {
        out.axis = .simplified;
        out.second = try parseKept(a, st.simplified.?);
    } else if (f.prim == 3 and variantDiffers(st.base, st.plain)) {
        out.axis = .plain;
        out.second = try parseKept(a, st.plain.?);
    }
    return out;
}

/// Read the rules of each feature once for all tiles of a bake.
pub fn buildParsed(a: Allocator, cell: *const s57.Cell, portrayal: ?[]const ?[]const u8, plain: ?[]const ?[]const u8, simplified: ?[]const ?[]const u8, lights: ?[]const ?[]const u8, national: []const LangStreams, dangers: ?[]const s57.danger.Entry) !ParsedFeatures {
    const out = try a.alloc(?*const ParsedFeature, cell.features.len);
    for (cell.features, out, 0..) |f, *o, fi| {
        o.* = null;
        // These draw without the rules (appendCellFeatures).
        if (f.objl == OBJL_SOUNDG or f.objl == OBJL_NEWOBJ) continue;
        const base = streamAt(portrayal, fi) orelse continue;
        if (std.mem.startsWith(u8, base, "ERROR:")) continue;
        const parsed = try a.create(ParsedFeature);
        parsed.* = try parseFeature(a, f, fi, .{ .base = base, .plain = streamAt(plain, fi), .simplified = streamAt(simplified, fi), .lights = streamAt(lights, fi) }, national, dangerEntry(f, fi, dangers));
        o.* = parsed;
    }
    return out;
}

/// The stream of feature `fi`, or null when the pass has none.
fn streamAt(streams: ?[]const ?[]const u8, fi: usize) ?[]const u8 {
    const list = streams orelse return null;
    return if (fi < list.len) list[fi] else null;
}

/// Drive one feature's S-101 drawing through the Surface: hand each pass to
/// processFeatureParsed, in two passes only when a display variant differs (->
/// the bnd/pts/sect tags).
fn drawFeature(a: Allocator, cell: s57.Cell, f: s57.Feature, fi: usize, geo: ?GeoParts, geo_world: ?GeoWorld, p: *const ParsedFeature, z: u8, x: u32, y: u32, tb: [4]f64, box: tile.Box, opts: CellOpts, surf: rs.Surface) !void {
    if (p.marks) |marks| {
        for (marks) |m| {
            var mopts = opts;
            mopts.danger = m.danger;
            try processFeatureParsed(a, cell, f, fi, geo, geo_world, m.drawing, p.nat_texts, 2, 2, 2, z, x, y, tb, box, mopts, surf);
        }
        return;
    }
    // The bnd, pts, and sect tag of the base pass and of the second pass.
    const tags: [2][3]i64 = switch (p.axis) {
        .none => .{ .{ 2, 2, 2 }, .{ 2, 2, 2 } },
        .lights => .{ .{ 2, 2, 0 }, .{ 2, 2, 1 } },
        .simplified => .{ .{ 2, 0, 2 }, .{ 2, 1, 2 } },
        .plain => .{ .{ 1, 2, 2 }, .{ 0, 2, 2 } },
    };
    try processFeatureParsed(a, cell, f, fi, geo, geo_world, p.base, p.nat_texts, tags[0][0], tags[0][1], tags[0][2], z, x, y, tb, box, opts, surf);
    if (p.second) |second|
        try processFeatureParsed(a, cell, f, fi, geo, geo_world, second.*, p.nat_texts, tags[1][0], tags[1][1], tags[1][2], z, x, y, tb, box, opts, surf);
}

// Web-mercator equatorial circumference (m): converts a ground-distance sector leg
// (GeographicCRS length) to a normalised-world offset. Mirrors Go bake.earthCircumM.
const EARTH_CIRCUM_M: f64 = 40075016.686;

/// Screen-space unit vector for a true-north bearing, with y growing southward
/// (north=(0,-1), east=(1,0)). Mirrors Go bake.bearingToScreen.
fn bearingToScreen(deg: f64) [2]f64 {
    const r = deg * std.math.pi / 180.0;
    return .{ @sin(r), -@cos(r) };
}

/// Tessellate the parsed sector figures (LightSectored legs/arcs) around `anchor`
/// into `lines_l` for tile (z,x,y). Port of internal/engine/bake.tessellateFigure:
/// figures are fixed display-mm sized, so their geographic extent is per-zoom.
/// A figure with a size in mm goes to the surface also as a rs.Figure at the light,
/// which keeps its size when a view stretches the tile; the line does not. A ray
/// is the anchor -> a point at its bearing/length; an arc is N points along its
/// radius over the sweep (a 0 sweep = a full ring). Built in normalised-world coords
/// (anchor + screen-offset/worldPx) and projected with worldToTile — identical to
/// Go's per-zoom sunproject + reproject. Each figure carries its own stroke + vg.
/// Zoom below which a full-circle range ring (LightAllAround majorLight) is NOT
/// emitted. The ring is a fixed ~26 mm decoration drawn as baked geometry, so at
/// small scales it reads as a huge circle covering a wide ground area — and every
/// major light (VALNMR ≥ 10 M) has one, so overview fills with overlapping circles.
/// Real ECDIS shows the ring when zoomed in; gate to approach scale and finer
/// (bake_enc.bandZooms(.approach).min = 11). Partial sector arcs are unaffected.
const RING_MIN_ZOOM: u8 = 11;

/// How far outside a tile a light can be and still have its figures in the tile,
/// in tiles. A view does not load the tile of a light that is past its edge, so
/// the tiles near it have the figure too. The largest one of the rules is 26 mm,
/// which is 0.38 of a tile 256 px wide. So one tile has room for symbols 2.5 times
/// as large. With larger ones, a part of the ring can be missing when its light
/// is outside the view.
const FIGURE_REACH_TILES = 1.0;

/// Give the surface one figure of a size in mm, when its light is in the tile
/// or near it.
fn emitFigure(fig: instructions.AugFigure, light: [2]f64, fmeta: rs.FeatureMeta, z: u8, x: u32, y: u32, surf: rs.Surface) !void {
    const n: f64 = @floatFromInt(@as(u64, 1) << @intCast(z));
    for ([_]f64{ light[0] * n - @as(f64, @floatFromInt(x)), light[1] * n - @as(f64, @floatFromInt(y)) }) |d| {
        if (!(d >= -FIGURE_REACH_TILES and d <= 1 + FIGURE_REACH_TILES)) return;
    }
    const out = rs.Figure{
        .color = fig.color,
        .width_mm = fig.width_mm,
        .dash = if (fig.dashed) .dashed else .solid,
        .shape = if (fig.is_ray)
            .{ .ray = .{ .bearing_deg = fig.bearing_deg, .length_mm = fig.length_mm } }
        else
            .{ .arc = .{ .radius_mm = fig.radius_mm, .start_deg = fig.start_deg, .sweep_deg = fig.sweep_deg } },
    };
    if (!out.valid()) return;
    if (!fig.is_ray and @abs(out.shape.arc.turn()) >= 360 and z < RING_MIN_ZOOM) return;
    var meta = painted(fmeta, fig.paint);
    if (fig.vg != 0) meta.vg = fig.vg;
    try surf.beginFeature(&meta);
    try surf.drawFigure(&out, tile.worldToTile(light, z, x, y, tile.EXTENT));
    try surf.endFeature();
}

fn emitAugFigures(a: Allocator, figs: []const instructions.AugFigure, anchor: s57.LonLat, fmeta: rs.FeatureMeta, z: u8, x: u32, y: u32, box: tile.Box, surf: rs.Surface) !void {
    if (figs.len == 0) return;
    // One tile renders as 512 CSS px (the engine's physical-scale model — style
    // scaminGateK's M_PER_PX_Z0 is the 512-tile metres-per-CSS-px, and MapLibre
    // lays vector tiles out at 512 logical px), so a display-mm length converts
    // to a tile fraction against a 512·2^z world. A 256-unit world draws
    // every figure at exactly 2x its catalogue size (20 mm sector arcs read
    // 40 mm on the map). Ground-metre legs are a world-fraction ratio either way.
    const world_px = 512.0 * @as(f64, @floatFromInt(@as(u64, 1) << @intCast(z)));
    const pxmm = instructions.PX_PER_MM;
    for (figs) |fig| {
        const alon = if (fig.has_anchor) fig.anchor_lon else anchor.lon();
        const alat = if (fig.has_anchor) fig.anchor_lat else anchor.lat();
        const aw = tile.lonLatToWorld(alon, alat);

        const sized = !(fig.is_ray and fig.length_ground_m > 0);
        if (sized and surf.wantsFigure()) try emitFigure(fig, aw, fmeta, z, x, y, surf);
        if (sized and !surf.wantsFigureLine()) continue;

        var wpts = std.ArrayList([2]f64).empty;
        if (fig.is_ray) {
            var len_px = fig.length_mm * pxmm;
            if (fig.length_ground_m > 0) {
                const cos_lat = @cos(alat * std.math.pi / 180.0);
                if (cos_lat > 1e-6) len_px = fig.length_ground_m / (cos_lat * EARTH_CIRCUM_M) * world_px;
            }
            if (len_px <= 0) continue;
            const d = bearingToScreen(fig.bearing_deg);
            try wpts.append(a, aw);
            try wpts.append(a, .{ aw[0] + d[0] * len_px / world_px, aw[1] + d[1] * len_px / world_px });
        } else {
            const radius_px = fig.radius_mm * pxmm;
            if (radius_px <= 0) continue;
            var sweep = fig.sweep_deg;
            if (sweep == 0) sweep = 360; // a zero sweep is a full all-round ring
            // Suppress the major-light range ring (full circle) below approach scale
            // (see RING_MIN_ZOOM) — it would balloon into overlapping circles at
            // overview. Partial sector arcs (|sweep| < 360) keep drawing.
            if (@abs(sweep) >= 360 and z < RING_MIN_ZOOM) continue;
            // A sweep past a full turn draws a full turn, so the point count
            // stays at most 120. NaN gives the minimum of 8.
            const n: usize = @max(numcast.satInt(usize, @ceil(@min(@abs(sweep), 360.0) / 3.0)), 8);
            var i: usize = 0;
            while (i <= n) : (i += 1) {
                const brg = fig.start_deg + sweep * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
                const d = bearingToScreen(brg);
                try wpts.append(a, .{ aw[0] + d[0] * radius_px / world_px, aw[1] + d[1] * radius_px / world_px });
            }
        }
        if (wpts.items.len < 2) continue;

        const proj = try a.alloc(mvt.Point, wpts.items.len);
        for (wpts.items, 0..) |w, j| proj[j] = tile.worldToTile(w, z, x, y, tile.EXTENT);
        // Clip to the tile box (incl. buffer); keep the arc shape (no DP simplify).
        const sub = try tile.clipLine(a, proj, box);
        var kept = std.ArrayList([]const mvt.Point).empty;
        for (sub) |run| if (run.len >= 2) try kept.append(a, run);
        if (kept.items.len == 0) continue;

        var fig_meta = painted(fmeta, fig.paint);
        fig_meta.vg = if (fig.vg != 0) fig.vg else fmeta.vg; // sector arcs filter on their own VG
        fig_meta.figure = sized;
        try surf.beginFeature(&fig_meta);
        try surf.strokeLine(fig.color, fig.width_mm * pxmm, if (fig.dashed) .dashed else .solid, kept.items, null);
        try surf.endFeature();
    }
}

/// What depthVals adds to DRVAL1 for an area with no DRVAL2, in metres.
const NO_DRVAL2_STEP = 0.01;
/// The DRVAL1 of depthVals for an area with no DRVAL1, in metres.
const NO_DRVAL1 = -1;

/// DEPARE (42) / DRGARE (46) depth-area DRVAL1/DRVAL2 (metres), as f32 to match the
/// Go baker's `depthVals` + `mvt.FloatVal`. An area with no DRVAL1 gets -1, and an
/// area with no DRVAL2 gets DRVAL1 + 0.01, as S-52 DEPARE03 gives them: for SEABED01
/// the water is safe when DRVAL1 is the safety contour or deeper and DRVAL2 is
/// deeper than it, and the S-101 rule skips the second test for an area with
/// no maximum. A dredged area has no DRVAL2. An area with no DRVAL1 is shallow
/// water for each contour, with the shallow pattern.
/// A non-depth area -> null (the props are omitted), and a DEPARE with no depth
/// at all too: the rules do not run SEABED01 on it, and it keeps the color of
/// an area with no survey. The style's
/// `areasFillColor` keys on `drval1` to run SEABED01 shading (incl. the DEPDW/white
/// deep-water shade) + the safety-contour line + shallow pattern LIVE against the
/// mariner's contours, so depth areas must carry their range.
fn depthVals(f: s57.Feature) ?[2]f32 {
    if (f.objl != 42 and f.objl != 46) return null;
    const max = f.attrFloat(s57.ATTR_DRVAL2);
    const d1 = f.attrFloat(s57.ATTR_DRVAL1) orelse blk: {
        if (f.objl == 42 and max == null) return null;
        break :blk NO_DRVAL1;
    };
    const d2 = max orelse d1 + NO_DRVAL2_STEP;
    return .{ @floatCast(d1), @floatCast(d2) };
}

fn appendDepthVals(a: Allocator, props: *std.ArrayList(mvt.Prop), f: s57.Feature) !void {
    if (depthVals(f)) |dv| {
        try props.append(a, .{ .key = "drval1", .value = .{ .float = dv[0] } });
        try props.append(a, .{ .key = "drval2", .value = .{ .float = dv[1] } });
    }
}

/// Emit one parsed portrayal pass `p` through the Surface interface, stamping
/// every primitive with the pass's meta (display_priority/cat/vg/scamin/bnd/pts + pick
/// attrs). The engine work happens here — geometry assembly, projection, tile
/// clipping/simplification, anchoring — so surfaces only ever see draw calls.
/// The cursor-pick report's class name for a feature. A native S-101 cell serves
/// its S-101 class; an S-57 cell serves the S-57 acronym.
pub fn pickClass(cell: s57.Cell, f: s57.Feature, fi: usize) []const u8 {
    if (cell.native) return if (cell.pick_class) |pc| (if (fi < pc.len) pc[fi] else "") else "";
    return catalogue.acronymByObjl(f.objl) orelse "";
}
/// The cursor-pick report's attribute JSON for a feature. A native S-101 cell serves
/// its S-101 attribute tree (UTF-8 preserved); an S-57 cell serves `encodeS57Attrs`.
/// Empty unless `pick` (the pick-enabled path); never fails (report metadata).
fn pickJson(a: Allocator, cell: s57.Cell, f: s57.Feature, fi: usize, pick: bool) []const u8 {
    if (!pick) return "";
    if (cell.native) return if (cell.pick_json) |pj| (if (fi < pj.len) pj[fi] else "") else "";
    const json = encodeS57Attrs(a, f) catch return "";
    return withQuapos(a, json, pickQuapos(cell, f)) catch json;
}

/// The low-accuracy QUAPOS of a feature for the pick report, or 0. The records of the
/// geometry hold it, so the attributes of the feature do not name it. A point has the
/// value of its node. Of lines and areas only a danger has it: a long coast with some
/// approximate edges is not an approximate object.
fn pickQuapos(cell: s57.Cell, f: s57.Feature) i32 {
    const q = switch (f.prim) {
        1 => cell.pointQuapos(f),
        else => switch (f.objl) {
            s57.OBJL_OBSTRN, 153, 159 => cell.featureQuapos(f), // OBSTRN, UWTROC, WRECKS
            else => 0,
        },
    };
    return if (s57.isLowAccuracyQuapos(q)) q else 0;
}

/// The attribute JSON with QUAPOS as the last attribute, or as it is for 0.
fn withQuapos(a: Allocator, json: []const u8, q: i32) ![]const u8 {
    if (q == 0) return json;
    const head = if (json.len > 0) json[0 .. json.len - 1] else "{";
    return std.fmt.allocPrint(a, "{s}{s}\"QUAPOS\":\"{d}\"}}", .{ head, if (json.len > 0) "," else "", q });
}

// The feature's LNAM for the tile properties (GDAL's form), when the bake
// asks for the feature links. "" = omitted.
fn lnamProp(a: Allocator, f: s57.Feature, on: bool) []const u8 {
    if (!on or f.foid == 0) return "";
    return a.dupe(u8, &s57.lnamHex(f.foid)) catch "";
}

// The LNAMs that the feature's FFPT pointers name, comma-joined in record
// order (a tile property holds no list). "" = no link, or links off.
fn lnamRefsProp(a: Allocator, f: s57.Feature, on: bool) []const u8 {
    if (!on or f.frefs.len == 0) return "";
    const out = a.alloc(u8, f.frefs.len * 17 - 1) catch return "";
    for (f.frefs, 0..) |r, i| {
        @memcpy(out[i * 17 ..][0..16], &s57.lnamHex(r.lnam));
        if (i + 1 < f.frefs.len) out[i * 17 + 16] = ',';
    }
    return out;
}

/// The metadata of one symbol of a feature: that of the feature, and the group
/// of the symbol that the feature does not have. The rules give a symbol at most
/// one such group.
fn symbolMeta(base: rs.FeatureMeta, sym: instructions.Point) rs.FeatureMeta {
    var meta = base;
    for (sym.groups) |g| if (g != base.vg) {
        meta.vg2 = g;
    };
    return meta;
}

/// The depth range of a data-quality zone (M_QUAL), or null for each other
/// feature and for a zone with no range.
fn zoneRange(class: []const u8, f: s57.Feature) ?rs.ZoneRange {
    if (!style.mariner.isDataQuality(class)) return null;
    const lo = f.attrFloat(s57.ATTR_DRVAL1);
    const hi = f.attrFloat(s57.ATTR_DRVAL2);
    if (lo == null and hi == null) return null;
    return .{ .lo = lo orelse -std.math.inf(f64), .hi = hi orelse std.math.inf(f64) };
}

/// `m` with the drawing priority, the display plane, the viewing group, and the
/// display category of one instruction.
fn painted(m: rs.FeatureMeta, paint: ?instructions.Paint) rs.FeatureMeta {
    var out = m;
    if (paint) |p| {
        out.display_priority = p.priority;
        out.display_plane = p.plane;
        if (p.vg != 0) out.vg = p.vg;
        if (p.cat) |c| out.display_category = c;
    }
    return out;
}

/// The paint of the digits of a sounding.
fn soundingPaint(p: instructions.Portrayal) ?instructions.Paint {
    for (p.points) |sym| if (isSoundingName(sym.symbol)) return sym.paint;
    return null;
}

fn processFeatureParsed(a: Allocator, cell: s57.Cell, f: s57.Feature, fi: usize, geo: ?GeoParts, geo_world: ?GeoWorld, p: instructions.Portrayal, nat_texts: []const ParsedLang, bnd: i64, pts: i64, sect: i64, z: u8, x: u32, y: u32, tb: [4]f64, box: tile.Box, opts_in: CellOpts, surf: rs.Surface) !void {
    var opts = opts_in;
    const danger = opts.danger orelse dangerMeta(f, fi, opts);
    const unknown = if (danger) |d| d.kind == .unknown else false;
    const own_scamin = featureScamin(f);
    const scamin = if (p.no_scale_minimum or unknown) null else own_scamin;
    if (opts.limited) |l| if ((scamin != null) != l) return;
    if (pastFar(f, fi, scamin, opts)) return;
    // An object that stays past its SCAMIN is cut under a line that does not stay
    // (shared_edges: the line above shows to the same or a smaller scale, so it can
    // be gone here). The object then has its whole line.
    if (farPast(own_scamin, opts)) opts.line_cuts = null;
    const cell_name = if (opts.pick_attrs) cell.name else "";
    const fmeta = rs.FeatureMeta{
        .far = hidesFar(scamin, opts),
        .display_priority = p.display_priority,
        .display_plane = p.plane,
        .display_category = p.cat,
        .vg = p.vg,
        .zone = zoneRange(pickClass(cell, f, fi), f),
        .scamin = scamin,
        .oscl = opts.oscl,
        .class = pickClass(cell, f, fi),
        .feature = @intCast(fi),
        .object = if (f.prim == 1) null else @intCast(fi),
        .s57_json = pickJson(a, cell, f, fi, opts.pick_attrs),
        .lnam = lnamProp(a, f, opts.feature_links),
        .lnam_refs = lnamRefsProp(a, f, opts.feature_links),
        .cell_name = cell_name,
        .band = opts.band,
        .date_start = p.date_start,
        .date_end = p.date_end,
        .bnd = bnd,
        .pts = pts,
        .sect = sect,
        .danger = danger,
        .gate_lat = opts.gate_lat,
    };

    // ── Point features ──────────────────────────────────────────────────────────
    if (f.prim == 1) {
        const pg = cell.pointGeometry(f) orelse return;
        // Sector legs / arcs draw before the light's own symbols (S-52 stacking).
        // They INHERIT the anchor point's coverage verdict (suppress_points /
        // suppress_lines) and are never independently clipped: a clipped-away
        // light drops its arc with it (no cross-band double arc), a surviving
        // light keeps its full arc even where it sweeps into finer coverage
        // (no amputation at the seam). Spec §2.3 sector-arc rule.
        if (!opts.suppress_points and !opts.suppress_lines)
            try emitAugFigures(a, p.aug_figures, pg, fmeta, z, x, y, box, surf);
        if (pg.lon() < tb[0] or pg.lon() > tb[2] or pg.lat() < tb[1] or pg.lat() > tb[3]) return;
        const pt = tile.project(pg.lon(), pg.lat(), z, x, y, tile.EXTENT);
        if (!opts.suppress_points) {
            // Sounding routing: coalesce SNDFRM04 glyphs + VALSOU → soundings layer.
            var routed_sounding = false;
            if (f.attrFloat(s57.ATTR_VALSOU)) |valsou| {
                var has = false;
                for (p.points) |sym| {
                    if (isSoundingName(sym.symbol)) {
                        has = true;
                        break;
                    }
                }
                if (has and std.math.isFinite(valsou)) {
                    const q = soundingQualityFlags(f);
                    try surf.beginFeature(&painted(fmeta, soundingPaint(p)));
                    try surf.drawSounding(valsou, q.swept, q.low_acc or hasAccuracyRing(p.points), pt);
                    try surf.endFeature();
                    routed_sounding = true;
                }
            }
            for (p.points) |sym| {
                if (routed_sounding and isSoundingName(sym.symbol)) continue;
                const is_d12 = std.mem.eql(u8, sym.symbol, "DANGER01") or std.mem.eql(u8, sym.symbol, "DANGER02");
                const danger_class = f.objl == 86 or f.objl == 153 or f.objl == 159;
                const danger_depth: ?f64 = if (is_d12 and danger_class) f.attrFloat(s57.ATTR_VALSOU) else null;
                const meta = symbolMeta(painted(fmeta, sym.paint), sym);
                try surf.beginFeature(&meta);
                try surf.drawSymbol(sym.symbol, pt, sym.rotation, SYMBOL_SCALE, sym.rot_north, .point, danger_depth);
                try surf.endFeature();
            }
            for (p.texts, 0..) |t, ti| {
                var ts = textStyleFor(t, f, fmeta);
                const label = try labelText(a, fmeta.class, t.text);
                ts.official = officialText(label, t.text);
                ts.national = try nationalTexts(a, fmeta.class, nat_texts, ti, t.text);
                try surf.beginFeature(&painted(fmeta, t.paint));
                try surf.drawText(label, &ts, pt);
                try surf.endFeature();
            }
        }
        return;
    }

    // ── Line / area features ────────────────────────────────────────────────────
    const geo_parts = try featureParts(a, cell, geo, fi, f);
    if (geo_parts.len == 0) return;
    const la = if (opts.lines) |arena| la: {
        _ = arena.reset(.retain_capacity);
        break :la arena.allocator();
    } else a;

    var projected = std.ArrayList([]mvt.Point).empty;
    var worlds = std.ArrayList(?WPart).empty; // of each line in `projected`
    var any_overlap = false;
    for (if (opts.signs_only) geo_parts[0..0] else geo_parts, 0..) |gp, pi| {
        if (gp.len < 2) continue;
        if (worldPart(geo_world, fi, pi, gp)) |w| {
            if (overlaps(w.bbox, tb)) any_overlap = true;
            if (misses(w, z, x, y, box)) continue;
            try projected.append(la, try projectPart(la, w, z, x, y, box, opts.detail, opts.cover_clip != null));
            try worlds.append(la, w);
        } else {
            if (overlaps(geomBounds(gp), tb)) any_overlap = true;
            const proj = try la.alloc(mvt.Point, gp.len);
            for (gp, 0..) |p2, i| proj[i] = tile.project(p2.lon(), p2.lat(), z, x, y, tile.EXTENT);
            try projected.append(la, proj);
            try worlds.append(la, null);
        }
    }
    if (!opts.signs_only and (!any_overlap or projected.items.len == 0)) return;

    // Far below the scale of a chart an area of under two pixels is left out, a thin one
    // folds away, and a short line is one point. A danger must not go (dangerShape).
    var area_detail = opts.detail;
    var speck = false;
    if (!opts.signs_only and f.prim != 1 and isDangerClass(f.objl) and opts.detail.min_area2 > 0) {
        area_detail.min_area2 = 0;
        if (try dangerShape(la, f.prim, geo_parts, z, x, y)) |shape| {
            speck = true;
            projected.clearRetainingCapacity();
            worlds.clearRetainingCapacity();
            try projected.appendSlice(la, shape);
            try worlds.appendNTimes(la, null, shape.len);
            area_detail.eps2 = tile.Detail.native.eps2;
        }
    }

    if (f.prim == 3 and !opts.signs_only) {
        var rings = std.ArrayList([]const mvt.Point).empty;
        for (projected.items, worlds.items) |proj, world| {
            const ring = if (hasRanks(world)) try clipWorldPoly(la, world.?, proj, z, x, y, box, area_detail) else try clipSimplifyPoly(la, proj, box, area_detail);
            if (ring.len >= 3) try rings.append(la, ring);
        }
        // Best-available: cut this cell's fill where a finer cell covers the ground.
        const arings = if (opts.cover_clip) |cc| subtractCoverage(la, rings.items, cc) else rings.items;
        if (arings.len > 0) {
            const rparts = try mvt.orientAreaRings(la, arings);
            // A tile that is inside a hole has rings, and no area. A line of the
            // feature can still be in it.
            const has_area = rparts.len > 0;
            const dv = depthVals(f);
            const dr: ?rs.DepthRange = if (dv) |d| .{ .d1 = d[0], .d2 = d[1] } else null;
            if (has_area and !opts.suppress_fills) if (p.fill_token) |token| {
                try surf.beginFeature(&painted(fmeta, p.fill_paint));
                try surf.fillArea(token, rparts, dr);
                try surf.endFeature();
            };
            // An area with only a limit or a sign, such as one where nobody may anchor: a
            // tap anywhere in it finds it, and not only one at its limit.
            if (has_area and p.fill_token == null and p.patterns.len == 0 and surf.wantsPickArea()) {
                try surf.beginFeature(&fmeta);
                try surf.pickArea(rparts);
                try surf.endFeature();
            }
            if (has_area and !opts.suppress_patterns) try surf.shallowPattern(&fmeta, dr, rparts);
            if (has_area and !opts.suppress_patterns) for (p.patterns, 0..) |pat, i| {
                const pmeta = painted(fmeta, if (i < p.pattern_paints.len) p.pattern_paints[i] else null);
                if (try emitAreaSigns(la, z >= bandCeil(cell.params.cscl), fi, geo_parts, geo_world, pat, &pmeta, z, x, y, opts, surf)) {
                    // A tap answers in the whole area, as it does for a pattern.
                    try surf.beginFeature(&pmeta);
                    try surf.pickArea(rparts);
                    try surf.endFeature();
                    continue;
                }
                try surf.beginFeature(&pmeta);
                try surf.fillPattern(pat, rparts);
                try surf.endFeature();
            };
        }
    }

    const valdco: ?f64 = if (f.objl == 43) f.attrFloat(s57.ATTR_VALDCO) else null;

    var stroke_geo: []const []s57.LonLat = geo_parts;
    var stroke_proj: []const []const mvt.Point = projected.items;
    var stroke_detail = if (speck) area_detail else if (worlds.items.len > 0 and hasRanks(worlds.items[0])) opts.detail.ranked() else opts.detail;
    if (!speck and !opts.suppress_lines and p.lines.len > 0 and cell.needsDrawableBoundary(f)) {
        var stroke_storage = std.ArrayList([]mvt.Point).empty;
        // The baker's per-cell drawn-boundary cache: the drawableLineParts subset plus each
        // vertex's precomputed world coord. Reproject the cached world with a linear
        // worldToTile instead of the transcendental projection on every tile — the drawn
        // boundary is tile-invariant. Live path (no cache / single tile) reconstructs and
        // projects directly; byte-identical, since project == worldToTile ∘ lonLatToWorld.
        const cached: ?s57.DrawnBoundary = if (cell.drawn_boundary) |db| (if (fi < db.len) db[fi] else null) else null;
        const dparts: []const []s57.LonLat = if (cached) |c| c.parts else (cell.drawableLineParts(la, f) catch &[_][]s57.LonLat{});
        stroke_geo = dparts;
        stroke_detail = opts.detail;
        for (dparts, 0..) |dp, pi| {
            if (dp.len < 2) continue;
            const world: ?WPart = if (cached) |c| c.world[pi] else null;
            if (!overlaps(if (world) |w| w.bbox else geomBounds(dp), tb)) continue;
            if (hasRanks(world)) stroke_detail = opts.detail.ranked();
            const proj = if (world) |w| try projectPart(la, w, z, x, y, box, opts.detail, opts.cover_clip != null) else w: {
                const pts2 = try la.alloc(mvt.Point, dp.len);
                for (dp, pts2) |p2, *q| q.* = tile.project(p2.lon(), p2.lat(), z, x, y, tile.EXTENT);
                break :w pts2;
            };
            try stroke_storage.append(la, proj);
        }
        stroke_proj = stroke_storage.items;
    }
    // Best-available: cut the covered stretches out of this cell's strokes — the
    // exact line half of the composite (see clipRunsOutsideCover). The geo-space
    // copy feeds the complex-linestyle tessellator, the projected copy the plain
    // stroke path below. The coverage cut is the per-segment-vs-cover hotspot, so
    // clip ONLY the copy an actual line instruction will consume: a feature whose
    // lines are all plain (solid/dashed) never touches stroke_geo, and one with
    // only complex linestyles never touches stroke_proj — clipping the unused copy
    // is pure waste. Same output, one cut instead of two on the common path.
    if (opts.cover_clip) |cc| {
        var want_geo = false;
        var want_proj = false;
        if (!opts.suppress_lines) for (p.lines) |ln| {
            if (ln.edges.len > 0) continue; // clipped with its own edges below
            if (!std.mem.eql(u8, ln.style, "solid") and linestyle.lookup(ln.style) != null) want_geo = true else want_proj = true;
        };
        if (want_geo) stroke_geo = clipGeoPartsOutsideCover(la, stroke_geo, cc, z, x, y);
        if (want_proj) stroke_proj = clipRunsOutsideCover(la, stroke_proj, cc);
    }

    const force_dash = if (cell.low_accuracy) |l| l[fi] else lowAccuracyLine(cell, f);

    if (!opts.suppress_lines) for (p.lines, 0..) |ln, li| {
        const lmeta = painted(fmeta, ln.paint);
        if (!speck) if (opts.line_cuts) |cuts| if (cuts.get(.{ .feature = @intCast(fi), .line = @intCast(li), .plain = bnd == 0 })) |cut| {
            const solid = std.mem.eql(u8, ln.style, "solid") and (ln.edges.len > 0 or !force_dash);
            try emitCutLine(la, cut.kept, ln, solid, lmeta, valdco, z, x, y, tb, box, opts, surf);
            for (cut.under) |u| {
                var umeta = lmeta;
                umeta.vg_over = u.over.vg;
                umeta.cat_over = u.over.category;
                umeta.radar_over = u.over.radar;
                umeta.safety_over = if (u.over.safety) |e| e.edge() else null;
                try emitCutLine(la, u.parts, ln, solid, umeta, valdco, z, x, y, tb, box, opts, surf);
            }
            continue;
        };
        if (ln.edges.len > 0 and !speck) {
            try emitEdgeLine(la, cell, f, ln, lmeta, valdco, z, x, y, tb, box, opts, surf);
            continue;
        }
        if (!std.mem.eql(u8, ln.style, "solid")) {
            if (linestyle.lookup(ln.style)) |info| {
                if (speck) {
                    // No sign of the line has room here, so its pen draws the edge.
                    try linestyle.drawPlainLine(la, stroke_proj, info.pen(ln.color), info.width_px, .solid, box, area_detail, &lmeta, valdco, surf);
                    continue;
                }
                // Complex linestyle: tessellated dash runs + tangent-rotated symbols.
                try linestyle.drawComplexLine(la, stroke_geo, info, ln.style, ln.color, !opts.suppress_points, z, x, y, box, &lmeta, surf);
                continue;
            }
        }
        var dash = rs.Dash.named(ln.style);
        if (dash == .solid and force_dash) dash = .dashed;
        if (speck) dash = .solid; // a gap would be as long as the danger
        try linestyle.drawPlainLine(la, stroke_proj, ln.color, ln.width, dash, box, stroke_detail, &lmeta, valdco, surf);
    };
    // Once for the feature: the edges are the same in the two boundary passes.
    if (!opts.suppress_lines and bnd != 0) try emitSafetyEdges(la, cell, fi, fmeta, z, x, y, tb, box, opts, surf);

    if (!opts.suppress_points and p.texts.len > 0) {
        if (seenAnchor(a, cell, f, fi, geo_parts, z, x, y, opts)) |rp| {
            if (rp.lon() >= tb[0] and rp.lon() <= tb[2] and rp.lat() >= tb[1] and rp.lat() <= tb[3]) {
                const cpt = tile.project(rp.lon(), rp.lat(), z, x, y, tile.EXTENT);
                for (p.texts, 0..) |t, ti| {
                    var ts = textStyleFor(t, f, fmeta);
                    const body = try labelText(a, fmeta.class, t.text);
                    ts.official = officialText(body, t.text);
                    ts.national = try nationalTexts(a, fmeta.class, nat_texts, ti, t.text);
                    try surf.beginFeature(&painted(fmeta, t.paint));
                    if (dredgedDepth(f, surf, body)) |d| {
                        try surf.drawDepthText(d.value, d.trailer, &ts, cpt);
                    } else {
                        try surf.drawText(body, &ts, cpt);
                    }
                    try surf.endFeature();
                }
            }
        }
    }

    if (!opts.suppress_points and p.points.len > 0) {
        if (seenAnchor(a, cell, f, fi, geo_parts, z, x, y, opts)) |rp| {
            if (rp.lon() >= tb[0] and rp.lon() <= tb[2] and rp.lat() >= tb[1] and rp.lat() <= tb[3]) {
                const cpt = tile.project(rp.lon(), rp.lat(), z, x, y, tile.EXTENT);
                var routed_sounding = false;
                if (f.attrFloat(s57.ATTR_VALSOU)) |valsou| {
                    var has = false;
                    for (p.points) |sym| {
                        if (isSoundingName(sym.symbol)) {
                            has = true;
                            break;
                        }
                    }
                    if (has and std.math.isFinite(valsou)) {
                        const q = soundingQualityFlags(f);
                        try surf.beginFeature(&painted(fmeta, soundingPaint(p)));
                        try surf.drawSounding(valsou, q.swept, q.low_acc or hasAccuracyRing(p.points), cpt);
                        try surf.endFeature();
                        routed_sounding = true;
                    }
                }
                // The catalogue composed this contour's value in metres. A
                // surface that composes it itself takes the raw value instead,
                // so a chart shown in feet reads in feet; its SAFCON glyphs are
                // then dropped below. Surfaces without a unit keep them.
                var routed_contour = false;
                var contour_meta = fmeta;
                if (valdco) |v| {
                    if (surf.wantsContourLabel()) {
                        for (p.points) |sym| {
                            if (isSafconName(sym.symbol)) {
                                routed_contour = true;
                                contour_meta = symbolMeta(painted(fmeta, sym.paint), sym);
                                break;
                            }
                        }
                        if (routed_contour) {
                            try surf.beginFeature(&contour_meta);
                            try surf.drawContourLabel(v, cpt);
                            try surf.endFeature();
                        }
                    }
                }
                for (p.points) |sym| {
                    if (routed_sounding and isSoundingName(sym.symbol)) continue;
                    if (routed_contour and isSafconName(sym.symbol)) continue;
                    const is_d12 = std.mem.eql(u8, sym.symbol, "DANGER01") or std.mem.eql(u8, sym.symbol, "DANGER02");
                    const danger_class = f.objl == 86 or f.objl == 153 or f.objl == 159;
                    const danger_depth: ?f64 = if (is_d12 and danger_class) f.attrFloat(s57.ATTR_VALSOU) else null;
                    var meta = symbolMeta(painted(fmeta, sym.paint), sym);
                    if (f.prim == 3) {
                        if (opts.lazy_geometry) |g| if (sign_fit.isOffset(sym.symbol)) try g.ensureGround(&cell, fi);
                        const fit = try signFit(a, cell, fi, sym.symbol, rp, geo_parts, sym.rotation, sym.rot_north);
                        meta.fit_scale = fit.north_up;
                        meta.fit_scale_turned = fit.turned;
                    }
                    try surf.beginFeature(&meta);
                    try surf.drawSymbol(sym.symbol, cpt, sym.rotation, SYMBOL_SCALE, sym.rot_north, .point, danger_depth);
                    try surf.endFeature();
                }
            }
        }
    }
}

/// A line on some of the edges of a feature (instructions.Line.edges): the rule
/// gave the look of these edges from their own position quality, so the dashes
/// for a low accuracy do not apply here. The edges that the feature does not
/// draw stay out, as for a line on the whole geometry.
fn emitEdgeLine(a: Allocator, cell: s57.Cell, f: s57.Feature, ln: instructions.Line, fmeta: rs.FeatureMeta, valdco: ?f64, z: u8, x: u32, y: u32, tb: [4]f64, box: tile.Box, opts: CellOpts, surf: rs.Surface) !void {
    var on: std.AutoHashMapUnmanaged(u32, void) = .empty;
    for (ln.edges) |rcid| try on.put(a, rcid, {});
    var refs = std.ArrayList(s57.SpatialRef).empty;
    for (f.refs) |ref| if (ref.name.rcnm == s57.RCNM_VE and on.contains(ref.name.rcid)) try refs.append(a, ref);
    var part_of = f;
    part_of.refs = refs.items;
    var geo = std.ArrayList([]s57.LonLat).empty;
    for (try cell.drawableLineParts(a, part_of)) |part| {
        if (part.len >= 2 and overlaps(geomBounds(part), tb)) try geo.append(a, part);
    }
    if (linestyle.lookup(ln.style)) |info| {
        const parts = if (opts.cover_clip) |cc| clipGeoPartsOutsideCover(a, geo.items, cc, z, x, y) else geo.items;
        return linestyle.drawComplexLine(a, parts, info, ln.style, ln.color, !opts.suppress_points, z, x, y, box, &fmeta, surf);
    }
    var proj = std.ArrayList([]const mvt.Point).empty;
    for (geo.items) |part| {
        const pts = try a.alloc(mvt.Point, part.len);
        for (part, pts) |p, *q| q.* = tile.project(p.lon(), p.lat(), z, x, y, tile.EXTENT);
        try proj.append(a, pts);
    }
    const parts = if (opts.cover_clip) |cc| clipRunsOutsideCover(a, proj.items, cc) else proj.items;
    const dash: rs.Dash = if (std.mem.eql(u8, ln.style, "solid")) .solid else .dashed;
    try linestyle.drawPlainLine(a, parts, ln.color, ln.width, dash, box, opts.detail, &fmeta, valdco, surf);
}

/// The parts of a line that no line of higher priority hides (shared_edges.zig).
fn emitCutLine(a: Allocator, kept: s57.DrawnBoundary, ln: instructions.Line, solid: bool, fmeta: rs.FeatureMeta, valdco: ?f64, z: u8, x: u32, y: u32, tb: [4]f64, box: tile.Box, opts: CellOpts, surf: rs.Surface) !void {
    const complex = if (std.mem.eql(u8, ln.style, "solid")) null else linestyle.lookup(ln.style);
    var geo = std.ArrayList([]s57.LonLat).empty;
    var proj = std.ArrayList([]const mvt.Point).empty;
    var detail = opts.detail;
    for (kept.parts, kept.world) |part, world| {
        if (!overlaps(world.bbox, tb)) continue;
        if (complex != null) {
            try geo.append(a, part);
            continue;
        }
        if (hasRanks(world)) detail = opts.detail.ranked();
        try proj.append(a, try projectPart(a, world, z, x, y, box, opts.detail, opts.cover_clip != null));
    }
    if (complex) |info| {
        const parts = if (opts.cover_clip) |cc| clipGeoPartsOutsideCover(a, geo.items, cc, z, x, y) else geo.items;
        return linestyle.drawComplexLine(a, parts, info, ln.style, ln.color, !opts.suppress_points, z, x, y, box, &fmeta, surf);
    }
    const parts = if (opts.cover_clip) |cc| clipRunsOutsideCover(a, proj.items, cc) else proj.items;
    // As emitEdgeLine for a line on edges, and as the plain stroke for the others.
    const dash: rs.Dash = if (solid) .solid else if (ln.edges.len > 0 or std.mem.eql(u8, ln.style, "solid")) .dashed else rs.Dash.named(ln.style);
    try linestyle.drawPlainLine(a, parts, ln.color, ln.width, dash, box, detail, &fmeta, valdco, surf);
}

/// The display priority of the safety contour (S-101 DEPARE03).
pub const SAFETY_CONTOUR_PRIORITY = 24;

/// The safety contour on the edges that depth area `fi` draws: a DEPSC line of
/// 0.64 mm in viewing group 13010 at priority 24 (S-101 DEPARE03). Each line has
/// its range, so a surface shows only those of the mariner's safety contour.
/// The depth contour on the edge has its own label, so the line has none.
fn emitSafetyEdges(a: Allocator, cell: s57.Cell, fi: usize, base: rs.FeatureMeta, z: u8, x: u32, y: u32, tb: [4]f64, box: tile.Box, opts: CellOpts, surf: rs.Surface) !void {
    if (cell.safety_edges.size == 0 or cell.features[fi].prim != 3) return;
    const cached: ?[]const []const s57.safety.Run = cell.safety_runs;
    for (if (cached) |c| c[fi] else try s57.safety.runs(a, cell, fi)) |run| {
        if (!overlaps(if (run.world) |w| w.bbox else geomBounds(run.points), tb)) continue;
        const proj = if (run.world) |w| try projectPart(a, w, z, x, y, box, opts.detail, opts.cover_clip != null) else w: {
            const pts = try a.alloc(mvt.Point, run.points.len);
            for (run.points, pts) |p, *q| q.* = tile.project(p.lon(), p.lat(), z, x, y, tile.EXTENT);
            break :w pts;
        };
        var parts: []const []const mvt.Point = &.{proj};
        if (opts.cover_clip) |cc| parts = clipRunsOutsideCover(a, parts, cc);
        var meta = base;
        meta.display_priority = SAFETY_CONTOUR_PRIORITY;
        meta.display_plane = 1; // DEPARE03
        meta.display_category = 0;
        meta.vg = 13010;
        meta.bnd = 2;
        meta.s57_json = ""; // the depth area answers the pick
        meta.lnam = "";
        meta.lnam_refs = "";
        meta.safety = .{ .lo = run.lo, .hi = run.hi, .valdco = run.valdco };
        try linestyle.drawPlainLine(a, parts, "DEPSC", 0.64 * instructions.PX_PER_MM, if (run.low_accuracy) .dashed else .solid, box, if (hasRanks(run.world)) opts.detail.ranked() else opts.detail, &meta, null, surf);
    }
}

/// Whether a solid line of the feature has dashes, for a position of low accuracy.
fn lowAccuracyLine(cell: s57.Cell, f: s57.Feature) bool {
    return !quaposSolidClass(f.objl) and s57.isLowAccuracyQuapos(cell.featureQuapos(f));
}

/// lowAccuracyLine of each feature (Cell.low_accuracy), looked up once for all
/// tiles of a bake.
pub fn buildLowAccuracy(a: Allocator, cell: *const s57.Cell) ![]const bool {
    const out = try a.alloc(bool, cell.features.len);
    for (cell.features, out) |f, *o| o.* = f.prim != 1 and lowAccuracyLine(cell.*, f);
    return out;
}

/// The runs of each feature (Cell.safety_runs), assembled once for all tiles
/// of a bake, with their world coords.
pub fn buildSafetyRuns(a: Allocator, cell: *const s57.Cell, ranks: ?*const PointRanks) ![]const []const s57.safety.Run {
    const out = try a.alloc([]const s57.safety.Run, cell.features.len);
    for (out, 0..) |*o, fi| {
        o.* = try safetyRunsFor(a, cell, fi, ranks);
    }
    return out;
}

pub fn safetyRunsFor(a: Allocator, cell: *const s57.Cell, fi: usize, ranks: ?*const PointRanks) ![]const s57.safety.Run {
    if (cell.features[fi].prim != 3) return &.{};
    const runs = try s57.safety.runs(a, cell.*, fi);
    for (runs) |*run| run.world = try makeWorldPart(a, run.points, ranks);
    return runs;
}

/// Native S-52 fallback for SweptArea (SWPARE, objl 134). The S-101 Portrayal
/// Catalogue ships no SweptArea rule (an IHO gap), so the Lua engine emits
/// nothing for it. Mirror the Go reference's sweptAreaBuild: a dashed CHGRD
/// boundary on every ring, the SWPARE51 swept-depth bracket at the area's
/// representative point, and a "swept to <DRVAL1>" label there. DrawingPriority 6.
fn emitSweptAreaFallback(a: Allocator, cell: s57.Cell, f: s57.Feature, fi: usize, geo: ?GeoParts, z: u8, x: u32, y: u32, tb: [4]f64, box: tile.Box, opts: CellOpts, surf: rs.Surface) !void {
    if (pastFar(f, fi, featureScamin(f), opts)) return;
    const geo_parts = try featureParts(a, cell, geo, fi, f);
    if (geo_parts.len == 0) return;

    const fmeta = rs.FeatureMeta{
        .display_priority = 6,
        .scamin = featureScamin(f),
        .far = hidesFar(featureScamin(f), opts),
        .class = pickClass(cell, f, fi),
        .feature = @intCast(fi),
        .s57_json = pickJson(a, cell, f, fi, opts.pick_attrs),
        .lnam = lnamProp(a, f, opts.feature_links),
        .lnam_refs = lnamRefsProp(a, f, opts.feature_links),
        .cell_name = if (opts.pick_attrs) cell.name else "",
        .band = opts.band,
    };
    try surf.beginFeature(&fmeta);

    // Dashed CHGRD boundary on each ring (clipped to the tile, covered stretches
    // cut by the finer cells' coverage — best-available).
    if (!opts.suppress_lines) for (geo_parts) |gp| {
        if (gp.len < 2) continue;
        if (!overlaps(geomBounds(gp), tb)) continue;
        const proj = try a.alloc(mvt.Point, gp.len);
        for (gp, 0..) |pt, i| proj[i] = tile.project(pt.lon(), pt.lat(), z, x, y, tile.EXTENT);
        var sub = try tile.clipSimplifyLine(a, proj, box, opts.detail);
        if (opts.cover_clip) |cc| sub = clipRunsOutsideCover(a, sub, cc);
        if (sub.len == 0) continue;
        const parts = try a.alloc([]const mvt.Point, sub.len);
        for (sub, 0..) |s, i| parts[i] = s;
        try surf.strokeLine("CHGRD", 1, .dashed, parts, null);
    };

    // SWPARE51 bracket + "swept to <DRVAL1>" label at the representative point. Drop
    // both where a finer band covers the whole tile (suppress_points).
    if (!opts.suppress_points) blk: {
        const rp = seenAnchor(a, cell, f, fi, geo_parts, z, x, y, opts) orelse break :blk;
        if (rp.lon() < tb[0] or rp.lon() > tb[2] or rp.lat() < tb[1] or rp.lat() > tb[3]) break :blk;
        const cpt = tile.project(rp.lon(), rp.lat(), z, x, y, tile.EXTENT);
        try surf.drawSymbol("SWPARE51", cpt, 0, SYMBOL_SCALE, false, .point, null);

        if (f.attrFloat(s57.ATTR_DRVAL1)) |d1| {
            const label = try std.fmt.allocPrint(a, "swept to {d}", .{d1});
            // Minimal label (empty halign): no alignment/halo/group spec — see rs.TextStyle.
            try surf.drawText(label, &.{ .color = "CHBLK", .font_size = 11 }, cpt);
        }
    }
    try surf.endFeature();
}

/// `f` with only the edges where no M_NSYS before it draws the MARSYS51 line. Two
/// areas with a common limit go along it in opposite directions, so the letters A
/// of one line lie on the letters B of the other. The two lines mean the same
/// limit, and one of them shows it. The line NAVARE51 (with ORIENT) takes no part.
fn ownSystemLimit(a: Allocator, cell: s57.Cell, f: s57.Feature, fi: usize) !s57.Feature {
    if (f.attr(s57.ATTR_ORIENT) != null) return f;
    var taken: std.AutoHashMapUnmanaged(u32, void) = .empty;
    for (cell.features[0..fi]) |o| {
        if (o.objl != 306 or o.prim != 3 or o.attr(s57.ATTR_ORIENT) != null) continue;
        for (o.refs) |r| if (r.name.rcnm == s57.RCNM_VE and r.mask != 1 and r.usag != 3) try taken.put(a, r.name.rcid, {});
    }
    if (taken.count() == 0) return f;
    var refs = std.ArrayList(s57.SpatialRef).empty;
    for (f.refs) |r| if (r.name.rcnm != s57.RCNM_VE or !taken.contains(r.name.rcid)) try refs.append(a, r);
    var own = f;
    own.refs = refs.items;
    return own;
}

/// Native S-52 fallback for an M_NSYS (objl 306) with no portrayal, for the
/// meta-bounds view. The S-101 rule draws an area with ORIENT.
/// A marine navigation-system meta-area whose boundary is the IALA-A / IALA-B system
/// limit: stroke each ring with the MARSYS51 complex linestyle — the dashed "—A——B—"
/// pattern carrying the EMMARS01 (IALA-A) and EMMARS02 (IALA-B) letter symbols — or
/// NAVARE51 when ORIENT marks a direction of buoyage. S-101 has the area as a
/// NavigationalSystemOfMarks, whose rule draws nothing, so without this the boundary is
/// not there. DrawingPriority 12.
fn emitNavSystemFallback(a: Allocator, cell: s57.Cell, f: s57.Feature, fi: usize, geo: ?GeoParts, z: u8, x: u32, y: u32, tb: [4]f64, box: tile.Box, opts: CellOpts, surf: rs.Surface) !void {
    if (pastFar(f, fi, featureScamin(f), opts)) return;
    if (opts.suppress_lines) return;
    // S-52 §8.6.2 boundary masking, mirrored from the portrayal stroke path: the
    // producer flags the M_NSYS edges that coincide with the cell limit (MASK/USAG),
    // so the system boundary strokes only where a REAL division runs — not along
    // every cell junction of a uniform IALA region. The fill is unaffected.
    const masked_boundary = cell.needsDrawableBoundary(f);
    const own = try ownSystemLimit(a, cell, f, fi);
    const geo_parts = if (masked_boundary or own.refs.len != f.refs.len)
        cell.drawableLineParts(a, own) catch return
    else
        featureParts(a, cell, geo, fi, f) catch return;

    const fmeta = rs.FeatureMeta{
        .display_priority = 12,
        .scamin = featureScamin(f),
        .far = hidesFar(featureScamin(f), opts),
        .class = pickClass(cell, f, fi),
        .feature = @intCast(fi),
        .s57_json = pickJson(a, cell, f, fi, opts.pick_attrs),
        .lnam = lnamProp(a, f, opts.feature_links),
        .lnam_refs = lnamRefsProp(a, f, opts.feature_links),
        .cell_name = if (opts.pick_attrs) cell.name else "",
        .band = opts.band,
    };

    // ORIENT present -> direction-of-buoyage boundary (NAVARE51); else the plain
    // IALA A/B system boundary (MARSYS51). Both stroke in CHGRD.
    const boundary: []const u8 = if (f.attr(s57.ATTR_ORIENT) != null) "NAVARE51" else "MARSYS51";

    // The masked complement (cell-limit stretches) rides along tagged, for the
    // meta-bounds view; the standard display filters the class out anyway.
    if (masked_boundary) try emitMaskedBoundary(a, cell, f, fmeta, z, x, y, tb, box, opts.detail, surf);
    if (geo_parts.len == 0) return;

    // Best-available: cut the covered stretches before tessellating/stroking.
    const nav_parts = if (opts.cover_clip) |cc| clipGeoPartsOutsideCover(a, geo_parts, cc, z, x, y) else geo_parts;

    // Tessellate the registered complex linestyle (dashes + the A/B letter symbols).
    if (linestyle.lookup(boundary)) |info| {
        try linestyle.drawComplexLine(a, nav_parts, info, boundary, "CHGRD", !opts.suppress_points, z, x, y, box, &fmeta, surf);
        return;
    }
    // No registered linestyle (live/host path, no table): a plain dashed CHGRD ring.
    try surf.beginFeature(&fmeta);
    for (nav_parts) |gp| {
        if (gp.len < 2) continue;
        if (!overlaps(geomBounds(gp), tb)) continue;
        const proj = try a.alloc(mvt.Point, gp.len);
        for (gp, 0..) |pt, i| proj[i] = tile.project(pt.lon(), pt.lat(), z, x, y, tile.EXTENT);
        const sub = try tile.clipSimplifyLine(a, proj, box, opts.detail);
        if (sub.len == 0) continue;
        const parts = try a.alloc([]const mvt.Point, sub.len);
        for (sub, 0..) |s, i| parts[i] = s;
        try surf.strokeLine("CHGRD", 1, .dashed, parts, null);
    }
    try surf.endFeature();
}

/// The §8.6.2-masked complement of a boundary, baked as a `masked`-tagged plain
/// dashed line so the meta-bounds inspection view can OUTLINE the meta object —
/// a whole-cell M_NSYS has its entire boundary flagged as the cell limit, and
/// masking alone leaves the toggle nothing to show. The standard display never
/// renders it (the meta classes are filtered out unless meta-bounds is on), and
/// the tag keeps the masked pieces letter-free in the styled view too.
fn emitMaskedBoundary(a: Allocator, cell: s57.Cell, f: s57.Feature, base: rs.FeatureMeta, z: u8, x: u32, y: u32, tb: [4]f64, box: tile.Box, detail: tile.Detail, surf: rs.Surface) !void {
    const masked_parts = cell.maskedLineParts(a, f) catch return;
    if (masked_parts.len == 0) return;
    var fmeta = base;
    fmeta.masked = true;
    // NOT cover-clipped: this is the meta-bounds inspection outline of one chart's
    // OWN extent, so it must trace that chart's whole boundary even where a finer
    // chart owns the ground on top of it. Clipping it to the best-available cover
    // (as the drawn portrayal is) carves the outline apart wherever a finer chart
    // overlaps — a coarse chart's rectangle comes out in disjoint fragments. The
    // inspection view wants every contributing chart's complete extent.
    try surf.beginFeature(&fmeta);
    for (masked_parts) |gp| {
        if (gp.len < 2) continue;
        if (!overlaps(geomBounds(gp), tb)) continue;
        const proj = try a.alloc(mvt.Point, gp.len);
        for (gp, 0..) |pt, i| proj[i] = tile.project(pt.lon(), pt.lat(), z, x, y, tile.EXTENT);
        const sub = try tile.clipSimplifyLine(a, proj, box, detail);
        if (sub.len == 0) continue;
        const parts = try a.alloc([]const mvt.Point, sub.len);
        for (sub, 0..) |s, i| parts[i] = s;
        try surf.strokeLine("CHGRD", 1, .dashed, parts, null);
    }
    try surf.endFeature();
}

/// Native S-52 fallback for NEWOBJ (objl 163). NEWOBJ features map to S-101 classes
/// (e.g. VirtualAISAidToNavigation) whose rule may not portray the encoded geometry
/// (wrong primitive, unofficial stub, …); when portrayal yields nothing or errors,
/// draw the Go reference's newObjectBuild placeholder — a dashed CHMGF (magenta)
/// outline on the feature's line/area geometry. DrawingPriority 6.
/// Stroke a feature's line/area geometry as a dashed boundary in `color` — the
/// shared shape of several native S-52 fallbacks (NEWOBJ box; an area-encoded
/// RecommendedTrack whose Curve-only S-101 rule errors). DrawingPriority 6.
fn emitDashedBoundary(a: Allocator, cell: s57.Cell, f: s57.Feature, fi: usize, geo: ?GeoParts, color: []const u8, width: f64, z: u8, x: u32, y: u32, tb: [4]f64, box: tile.Box, opts: CellOpts, surf: rs.Surface) !void {
    if (pastFar(f, fi, featureScamin(f), opts)) return;
    if (f.prim != 2 and f.prim != 3) return;
    if (opts.suppress_lines) return; // coarse band over finer M_COVR (centre): drop the stroke
    // Same S-52 §8.6.2 boundary masking as the portrayal stroke path (see
    // emitNavSystemFallback): masked cell-limit edges don't stroke.
    const geo_parts = if (cell.needsDrawableBoundary(f))
        cell.drawableLineParts(a, f) catch return
    else
        featureParts(a, cell, geo, fi, f) catch return;
    if (geo_parts.len == 0) return;

    const fmeta = rs.FeatureMeta{
        .display_priority = 6,
        .scamin = featureScamin(f),
        .far = hidesFar(featureScamin(f), opts),
        .class = pickClass(cell, f, fi),
        .feature = @intCast(fi),
        .s57_json = pickJson(a, cell, f, fi, opts.pick_attrs),
        .lnam = lnamProp(a, f, opts.feature_links),
        .lnam_refs = lnamRefsProp(a, f, opts.feature_links),
        .cell_name = if (opts.pick_attrs) cell.name else "",
        .band = opts.band,
    };
    try surf.beginFeature(&fmeta);
    for (geo_parts) |gp| {
        if (gp.len < 2) continue;
        if (!overlaps(geomBounds(gp), tb)) continue;
        const proj = try a.alloc(mvt.Point, gp.len);
        for (gp, 0..) |pt, i| proj[i] = tile.project(pt.lon(), pt.lat(), z, x, y, tile.EXTENT);
        var sub = try tile.clipSimplifyLine(a, proj, box, opts.detail);
        if (opts.cover_clip) |cc| sub = clipRunsOutsideCover(a, sub, cc);
        if (sub.len == 0) continue;
        const parts = try a.alloc([]const mvt.Point, sub.len);
        for (sub, 0..) |s, i| parts[i] = s;
        try surf.strokeLine(color, width, .dashed, parts, null);
    }
    try surf.endFeature();
}

/// Whether a feature is an M_COVR (objl 302) area with CATCOV=1 ("coverage
/// available") — the data-coverage polygon the S-52 §10.1.10 overscale hatch is
/// drawn over. Mirrors s57.Cell.mcovrCoverage's selection (CATCOV = S-57 attr 18).
fn isCoverageFeature(f: s57.Feature) bool {
    if (f.objl != 302 or f.prim != 3) return false;
    const cv = f.attr(18) orelse return false;
    const n = std.fmt.parseInt(i64, std.mem.trim(u8, cv, " "), 10) catch return false;
    return n == 1;
}

/// S-52 §10.1.10.2 overscale area at a chart scale boundary: emit one AP(OVERSC01)
/// area-pattern feature over an M_COVR(CATCOV=1) coverage polygon, clipped to the
/// tile, tagged `oscl` = the X2 gate denominator (cscl/OVERSCALE_FACTOR,
/// CellOpts.oscl). The style shows it only while the display is grossly overscale
/// (denominator FINER/smaller than oscl, i.e. X2+) and paints it ABOVE overscaled
/// cells' fills but BELOW at-scale (finer) cells' fills — the occlusion trick that
/// leaves the hatch only on coarse-only patches.
fn emitOverscaleHatch(a: Allocator, cell: s57.Cell, f: s57.Feature, fi: usize, geo: ?GeoParts, z: u8, x: u32, y: u32, tb: [4]f64, box: tile.Box, opts: CellOpts, surf: rs.Surface) !void {
    const geo_parts = try featureParts(a, cell, geo, fi, f);
    if (geo_parts.len == 0) return;
    var rings = std.ArrayList([]const mvt.Point).empty;
    for (geo_parts) |gp| {
        if (gp.len < 3) continue;
        if (!overlaps(geomBounds(gp), tb)) continue;
        const proj = try a.alloc(mvt.Point, gp.len);
        for (gp, 0..) |p, i| proj[i] = tile.project(p.lon(), p.lat(), z, x, y, tile.EXTENT);
        const ring = try clipSimplifyPoly(a, proj, box, opts.detail);
        if (ring.len >= 3) try rings.append(a, ring);
    }
    if (rings.items.len == 0) return;
    // The pattern stays off the ground of a finer chart, as the fills do.
    const own = if (opts.cover_clip) |cc| subtractCoverage(a, rings.items, cc) else rings.items;
    const parts = try mvt.orientAreaRings(a, own);
    if (parts.len == 0) return; // the tile is inside a hole
    const fmeta = rs.FeatureMeta{
        // S-52 §10.1.10.2: the overscale pattern draws at display priority 3, in
        // the standard display. No class/pick payload — the hatch is an
        // indication, not a chartable feature.
        .display_priority = 3,
        .display_category = 1,
        .vg = @import("tiles").band.OVERSCALE_VIEWING_GROUP,
        .band = opts.band,
        .oscl = opts.oscl,
        .overscale = true,
    };
    try surf.beginFeature(&fmeta);
    try surf.fillPattern("OVERSC01", parts);
    try surf.endFeature();
}

/// S-57 object class: M_CSCL, a part of the cell with a compilation scale of its own.
const OBJL_M_CSCL: u16 = 301;
/// S-57 attribute: CSCALE, that scale.
const ATTR_CSCALE: u16 = 80;

/// The chart scale boundary inside of one cell: the limit of an M_CSCL area with
/// another scale than that of the cell. The text of S-52 PresLib e4.0.0 Part I
/// §10.1.9.1 has only the change of the purpose, and leaves out small changes of the
/// scale. But S-64 Ed 3.0.3 test 3.7.3 asks for the line where one cell goes from
/// 1:52,000 to 1:45,000, so each such limit has its line. The compositor draws the
/// one between two charts (compose.boundary).
fn emitScaleBoundary(a: Allocator, cell: s57.Cell, f: s57.Feature, fi: usize, geo: ?GeoParts, z: u8, x: u32, y: u32, tb: [4]f64, box: tile.Box, opts: CellOpts, surf: rs.Surface) !void {
    if (opts.suppress_lines or opts.cscl <= 0) return;
    const scale = f.attrFloat(ATTR_CSCALE) orelse return;
    if (scale <= 0 or scale == @as(f64, @floatFromInt(opts.cscl))) return;
    // The part of the limit that is the limit of the cell has USAG 3.
    const parts = if (cell.needsDrawableBoundary(f))
        cell.drawableLineParts(a, f) catch return
    else
        featureParts(a, cell, geo, fi, f) catch return;
    var lines = std.ArrayList([]const mvt.Point).empty;
    for (parts) |gp| {
        if (gp.len < 2 or !overlaps(geomBounds(gp), tb)) continue;
        const proj = try a.alloc(mvt.Point, gp.len);
        for (gp, 0..) |pt, i| proj[i] = tile.project(pt.lon(), pt.lat(), z, x, y, tile.EXTENT);
        var sub = try tile.clipSimplifyLine(a, proj, box, opts.detail);
        if (opts.cover_clip) |cc| sub = clipRunsOutsideCover(a, sub, cc);
        for (sub) |s| try lines.append(a, s);
    }
    if (lines.items.len == 0) return;
    // It tells about the chart, so it has no class and no report.
    try surf.beginFeature(&.{
        .display_priority = 3,
        .display_plane = 1,
        .display_category = 1,
        .vg = @import("tiles").band.OVERSCALE_VIEWING_GROUP,
        .band = opts.band,
    });
    try surf.strokeLine("CHGRD", 1, .solid, lines.items, null);
    try surf.endFeature();
}

/// True for a chart of S-57 that no hydrographic office made. The number of the
/// producer is 65535, or the code of the producer, the first two characters of the
/// name, begins with a digit (S-57 Part 3 §4.3.1, S-64 Ed 3.0.3 test 3.4).
fn isUnofficial(cell: s57.Cell) bool {
    if (cell.native) return false;
    if (cell.dsid.agen == 65535) return true;
    const stem = std.fs.path.stem(cell.dsid.dsnm);
    return stem.len == 8 and std.ascii.isDigit(stem[0]);
}

/// The limit of the data of a chart that is not official: the line style NONHODAT
/// on the coverage, over the radar, in the display base (S-52 PresLib e4.0.0
/// Part I §10.1.7). It is the limit of the cell, so its masked edges show too.
fn emitUnofficialLimit(a: Allocator, cell: s57.Cell, f: s57.Feature, fi: usize, geo: ?GeoParts, z: u8, x: u32, y: u32, box: tile.Box, opts: CellOpts, surf: rs.Surface) !void {
    if (opts.suppress_lines) return;
    const parts = featureParts(a, cell, geo, fi, f) catch return;
    const own = if (opts.cover_clip) |cc| clipGeoPartsOutsideCover(a, parts, cc, z, x, y) else parts;
    if (own.len == 0) return;
    // It tells about the chart, so it has no class and no report.
    const fmeta = rs.FeatureMeta{
        .display_priority = 3,
        .display_plane = 1,
        .display_category = 0,
        .vg = @import("tiles").band.UNOFFICIAL_VIEWING_GROUP,
        .band = opts.band,
    };
    if (linestyle.lookup("NONHODAT")) |info|
        return linestyle.drawComplexLine(a, own, info, "NONHODAT", "NINFO", !opts.suppress_points, z, x, y, box, &fmeta, surf);
    for (own) |gp| {
        const proj = try a.alloc(mvt.Point, gp.len);
        for (gp, 0..) |pt, i| proj[i] = tile.project(pt.lon(), pt.lat(), z, x, y, tile.EXTENT);
        try linestyle.drawPlainLine(a, &.{proj}, "NINFO", 1, .solid, box, opts.detail, &fmeta, null, surf);
    }
}

/// A portrayal pass and the language it was run for.
pub const LangStreams = struct {
    lang: []const u8,
    streams: []const ?[]const u8,
};

/// One cell plus its optional per-feature S-101 instruction streams. `portrayal`
/// is the default pass; `portrayal_plain` / `portrayal_simplified` are the
/// boundary-style (area) and point-style (point) display variants (null when not
/// computed) — see portray.CellPortrayal.
pub const CellRef = struct {
    cell: *s57.Cell,
    /// Write the S-57 feature-to-feature links (LNAM, LNAM_REFS) into the
    /// feature properties. Off by default: the default tiles do not change.
    feature_links: bool = false,
    portrayal: ?[]const ?[]const u8 = null,
    portrayal_plain: ?[]const ?[]const u8 = null,
    portrayal_simplified: ?[]const ?[]const u8 = null,
    portrayal_lights: ?[]const ?[]const u8 = null,
    /// One PreferredLanguage pass per language the chart states, each holding
    /// the same instructions with that language's featureName selected. Only
    /// the label text differs from `portrayal`.
    portrayal_national: []const LangStreams = &.{},
    geo: ?GeoParts = null,
    /// World coords parallel to `geo` (precomputed projection) — lets the baker
    /// reproject line/area geometry per tile without per-point tan/log.
    geo_world: ?GeoWorld = null,
    /// Per-feature lon/lat bbox [w,s,e,n] (parallel to cell.features), precomputed
    /// once per cell so a tile can SKIP features it doesn't overlap instead of
    /// projecting + clipping every feature of every cell (the baker's spatial cull).
    feat_bbox: ?[]const ?[4]f64 = null,
    /// The rules of each feature, read once for all tiles (buildParsed). null:
    /// read from the streams for each tile.
    parsed: ?ParsedFeatures = null,
    band: u8 = 0,
    /// Drop this coarser band cell's AREA fills / patterns / line strokes / point
    /// symbols+text where a finer band's M_COVR data-coverage is present. See the
    /// CellOpts.suppress_* fields for the per-geometry whole-tile vs centre rules.
    suppress_fills: bool = false,
    suppress_patterns: bool = false,
    suppress_lines: bool = false,
    suppress_points: bool = false,
    /// Only the signs and the names of the lines and areas. Set the suppress_* of the
    /// fills, the patterns, and the lines with it.
    signs_only: bool = false,
    /// Finer-scale coverage to subtract from this cell's fills/patterns (see
    /// CellOpts.cover_clip) — the exact coverage-clipped composite.
    cover_clip: ?[]const []const mvt.Point = null,
    /// The cell's X2 overscale gate denominator (see CellOpts.oscl): tags area
    /// fills/patterns + gates the AP(OVERSC01) overscale hatch; 0 = unknown.
    oscl: i64 = 0,
    /// Emit this cell's AP(OVERSC01) coverage hatch (see CellOpts.overscale_hatch):
    /// a strictly-finer-CSCL cell rides this tile (scale boundary) AND this cell
    /// wins the pure quilt somewhere (it is the displayed smaller-scale data).
    overscale_hatch: bool = false,
    /// The compilation scale of this cell, for the same reason. 0 = the scale of
    /// the parsed cell.
    cscl: i32 = 0,
    /// Max ground-distance sector-leg length (metres) among the cell's lights
    /// (see CellOpts.light_range_m) — the honest LIGHTS cull margin.
    light_range_m: f64 = 0,
    /// Bound the projected length at the anchor. Unknown latitude gives
    /// a conservative search until the producer has supplied the bounds.
    light_latitude: f64 = 90,
    /// The results of the danger rules by feature index (s57.danger). Null when
    /// `portrayal` is for the settings of the mariner.
    dangers: ?[]const s57.danger.Entry = null,
    /// The parts that stay of each line with a shared edge under a line of
    /// higher priority, from `portrayal` and `portrayal_plain`
    /// (shared_edges.build). Null draws each line in full.
    line_cuts: ?*const shared_edges.Cuts = null,
    lazy_geometry: ?*LazyGeometry = null,
    /// Isolated single-feature render (see CellOpts.only_fi): portray ONLY the
    /// feature at this index. null = the normal whole-cell pass.
    only_fi: ?usize = null,
};

/// Generate MVT bytes (uncompressed) for tile (z,x,y) from a single `cell`.
/// `portrayal`, if given, is indexed by feature index and holds each feature's
/// S-101 instruction stream (from the Lua engine); features with an instruction
/// stream are styled by it, the rest fall back to classify().
/// Generate encoded tile bytes (uncompressed) for tile (z,x,y) overlaying one or
/// more cells (an ENC_ROOT). Each cell's features are appended into the shared
/// layers, so a tile spanning several cells carries all of them.
///
/// `scratch` holds all transient working memory (geometry assembly, clipped rings,
/// the per-layer feature lists). A batch baker passes a per-thread arena reset
/// between tiles; `out` owns only the returned encoded bytes (pass `scratch` too
/// when the result is consumed before the next reset, e.g. gzipped immediately).
pub fn encodeTile(scratch: Allocator, out: Allocator, cells: []const CellRef, z: u8, x: u32, y: u32, format: TileFormat, pick_attrs: bool) ![]u8 {
    return encodeTileWith(null, scratch, out, cells, z, x, y, format, pick_attrs);
}

/// Where tile column `x` is on the longitudes of a chart: a chart over the 180th
/// meridian has its east part past the end of the grid (s57.Cell.unfold). It is the
/// copy of the column that is nearest to the chart. At zoom 0 the one tile has both
/// ends of the map.
pub fn columns(cell: *const s57.Cell, z: u8, x: u32, out: *[2]u32) []const u32 {
    const side = @as(u32, 1) << @intCast(z);
    out.* = .{ x, x + side };
    if (z == 0 and cell.span[0] < 180 and cell.span[1] > 180) return out;
    const middle = (@as(f64, @floatFromInt(x)) + 0.5) / @as(f64, @floatFromInt(side)) * 360 - 180;
    return if ((cell.span[0] + cell.span[1]) / 2 - middle > 180) out[1..] else out[0..1];
}

/// encodeTile with an arena for the lines of one object at a time
/// (CellOpts.lines). A baker keeps the arena from tile to tile.
pub fn encodeTileWith(lines: ?*std.heap.ArenaAllocator, scratch: Allocator, out: Allocator, cells: []const CellRef, z: u8, x: u32, y: u32, format: TileFormat, pick_attrs: bool) ![]u8 {
    const a = scratch;
    const tb = tile.tileBoundsLonLat(z, x, y);
    const box = tile.Box.default(tile.EXTENT, tile.BUFFER);

    var mvt_surf = TileSurface.init(a, format);
    mvt_surf.gate_lat = (tb[1] + tb[3]) * 0.5;
    mvt_surf.copies_lines = lines != null;
    const surf = mvt_surf.asSurface();
    try surf.beginScene(z);

    var cols: [2]u32 = undefined;
    for (cells) |cr| {
        const opts = CellOpts{
            .lines = lines,
            .band = cr.band,
            .suppress_fills = cr.suppress_fills,
            .suppress_patterns = cr.suppress_patterns,
            .cover_clip = cr.cover_clip,
            .suppress_lines = cr.suppress_lines,
            .suppress_points = cr.suppress_points,
            .signs_only = cr.signs_only,
            .oscl = cr.oscl,
            .overscale_hatch = cr.overscale_hatch,
            .cscl = if (cr.cscl != 0) cr.cscl else cr.cell.params.cscl,
            .pick_attrs = pick_attrs,
            .feature_links = cr.feature_links,
            .light_range_m = cr.light_range_m,
            .light_latitude = cr.light_latitude,
            .dangers = cr.dangers,
            .line_cuts = cr.line_cuts,
            .lazy_geometry = cr.lazy_geometry,
            .only_fi = cr.only_fi,
        };
        for (columns(cr.cell, z, x, &cols)) |tx| try appendCellFeatures(a, surf, &mvt_surf, opts, cr.cell, cr.portrayal, cr.portrayal_plain, cr.portrayal_simplified, cr.portrayal_lights, cr.portrayal_national, cr.parsed, cr.geo, cr.geo_world, cr.feat_bbox, z, tx, y, tile.tileBoundsLonLat(z, tx, y), box);
    }

    return surf.endScene(out);
}

/// Re-encode a decoded tile with every complex linestyle WALKED into plain
/// geometry: each dash on-run becomes a solid line, each embedded symbol a
/// point rotated to the local tangent, at its own offset in the period and
/// phased from the run's `ls_arc0`. Everything else replays verbatim.
///
/// This is the same walk tile57's own renderer does — replay.zig routes an
/// `ls_style` run through linestyle.drawComplexRun — pointed at a tile
/// surface instead of a pixel one. It exists for a consumer that draws from a
/// MapLibre style: the style spec cannot say where in a period a symbol sits,
/// so a style-driven renderer stacks every symbol of a linestyle on one phase.
/// Walking here puts the answer in the geometry, where any renderer can read
/// it, and the `lines-ls-*` decoration layers become unnecessary.
///
/// The archive is untouched and stays display-independent; only this composed
/// copy is walked.
///
/// `px_per_tile` is how wide the CONSUMER draws a tile, because S-101 lays its
/// linestyle figures out in 256-px-per-tile space and the walk has to restate
/// the period in the consumer's: 256 for the native path, 512 for a MapLibre
/// style-spec renderer. It moves the rhythm only, never the stroke width or
/// the symbol size.
pub fn walkTile(scratch: Allocator, out: Allocator, layers: []const mvt.DecodedLayer, format: TileFormat, z: u8, x: u32, y: u32, px_per_tile: f64) ![]u8 {
    const tb = tile.tileBoundsLonLat(z, x, y);
    var ts = TileSurface.init(scratch, format);
    // The gates of the display zoom (vz, oz) are written again here. With no
    // latitude each object shows too late, by 1 / cos(latitude).
    ts.gate_lat = (tb[1] + tb[3]) * 0.5;
    ts.walk_linestyles = true;
    ts.linestyle_scale = if (px_per_tile > 0) 256.0 / px_per_tile else 1.0;
    const surf = ts.asSurface();
    try surf.beginScene(z);
    try replay.replayTile(scratch, surf, layers);
    return surf.endScene(out);
}

/// Append one tile's worth of every cell's features into an already-begun
/// Surface scene — the composable core of the pixel path (a view scene calls
/// this once per covering tile between beginScene/endScene). The classify()
/// legacy mode (features with NO portrayal) is tile-schema-only and skipped:
/// a pixel render always portrays.
pub fn appendTile(surf: rs.Surface, scratch: Allocator, cells: []const CellRef, z: u8, x: u32, y: u32, pick_attrs: bool) !void {
    var cols: [2]u32 = undefined;
    for (cells) |cr| {
        for (columns(cr.cell, z, x, &cols)) |tx| try appendColumn(surf, scratch, cr, z, tx, y, pick_attrs);
    }
}

/// Draw a cell in one longitude interval. Its coverage clip and its
/// positions must be projected into the same column at the date line.
pub fn appendColumn(surf: rs.Surface, scratch: Allocator, cr: CellRef, z: u8, tx: u32, y: u32, pick_attrs: bool) !void {
    const box = tile.Box.default(tile.EXTENT, tile.BUFFER);
    var opts = CellOpts{
        .band = cr.band,
        .suppress_fills = cr.suppress_fills,
        .suppress_patterns = cr.suppress_patterns,
        .cover_clip = cr.cover_clip,
        .suppress_lines = cr.suppress_lines,
        .suppress_points = cr.suppress_points,
        .oscl = cr.oscl,
        .overscale_hatch = cr.overscale_hatch,
        .cscl = if (cr.cscl != 0) cr.cscl else cr.cell.params.cscl,
        .pick_attrs = pick_attrs,
        .feature_links = cr.feature_links,
        .light_range_m = cr.light_range_m,
        .light_latitude = cr.light_latitude,
        .dangers = cr.dangers,
        .line_cuts = cr.line_cuts,
        .lazy_geometry = cr.lazy_geometry,
        .only_fi = cr.only_fi,
    };
    // Between two signs of one display priority, S-52 names no order, and the one drawn
    // later is on top. A tile has the objects with a SCAMIN after all others, but the
    // soundings in the order of the file (appendLayers), so a view without tiles draws them in the same order. The two
    // then show the same sign on top and the same text.
    for ([_]bool{ false, true }) |limited| {
        opts.limited = limited;
        try appendCellFeatures(scratch, surf, null, opts, cr.cell, cr.portrayal, cr.portrayal_plain, cr.portrayal_simplified, cr.portrayal_lights, cr.portrayal_national, cr.parsed, cr.geo, cr.geo_world, cr.feat_bbox, z, tx, y, tile.tileBoundsLonLat(z, tx, y), box);
    }
}

/// Generate the chart scene for tile (z,x,y) onto an arbitrary render
/// Surface — the backend decides what a scene becomes (a PixelSurface makes
/// PNG/PDF; encodeTile is this plus the tile-serializing surface). Returns
/// whatever the surface's endScene produces.
pub fn generateTile(surf: rs.Surface, scratch: Allocator, out: Allocator, cells: []const CellRef, z: u8, x: u32, y: u32, pick_attrs: bool) ![]u8 {
    try surf.beginScene(z);
    try appendTile(surf, scratch, cells, z, x, y, pick_attrs);
    return surf.endScene(out);
}

/// Fill the drawing slots for the same line and area features that
/// appendCellFeatures visits. Point light extensions require no paths.
/// This also lets a host warm the next view without running portrayal.
pub fn prepareGeometry(g: *LazyGeometry, cell: *const s57.Cell, view: ViewTiles) !void {
    var vt = view;
    while (vt.next()) |t| {
        var cols: [2]u32 = undefined;
        for (columns(cell, t.z, t.x, &cols)) |x| {
            const tb = tile.tileBoundsLonLat(t.z, x, t.y);
            const near = bufferedBounds(tb);
            var it = g.index.query(near, null);
            while (it.next()) |fi| {
                if (g.bounds[fi]) |b| if (!tile.touches(b, near)) continue;
                try g.ensure(cell, fi);
            }
        }
    }
}

pub fn bufferedBounds(tb: tile.LonLatBox) tile.LonLatBox {
    const mlon = (tb[2] - tb[0]) * @as(f64, @floatFromInt(tile.BUFFER)) / @as(f64, @floatFromInt(tile.EXTENT));
    const mlat = (tb[3] - tb[1]) * @as(f64, @floatFromInt(tile.BUFFER)) / @as(f64, @floatFromInt(tile.EXTENT));
    return .{ tb[0] - mlon, tb[1] - mlat, tb[2] + mlon, tb[3] + mlat };
}

/// Render a VIEW — an arbitrary centre + fractional zoom + pixel size — as
/// ONE whole scene across every covering tile: labels and declutter run over
/// the full canvas (no per-tile seams), the native win over tile compositing.
/// `ps` is any view-shaped surface (*render.pixel.PixelSurface,
/// *render.ascii.AsciiSurface): it carries w_px/h_px/px_per_tile and is
/// repositioned per covering tile via setOrigin. It must have been initView'd
/// with the same output size and a px_per_tile of
/// tile.viewTilePx(zoom) * supersample.
pub fn generateView(ps: anytype, scratch: Allocator, out: Allocator, cells: []const CellRef, center_lon: f64, center_lat: f64, zoom: f64, pick_attrs: bool) ![]u8 {
    var vt = ViewTiles.init(center_lon, center_lat, zoom, ps.w_px, ps.h_px, ps.px_per_tile);
    if (@hasField(@TypeOf(ps.*), "world_origin")) ps.world_origin = vt.worldOrigin();
    const surf = ps.asSurface();
    try surf.beginScene(vt.z);
    while (vt.next()) |t| {
        ps.setOrigin(t.origin_x, t.origin_y);
        try appendTile(surf, scratch, cells, t.z, t.x, t.y, pick_attrs);
    }
    return surf.endScene(out);
}

/// The tiles covering a view (centre + fractional zoom + output px), with each
/// tile's canvas origin — shared by generateView and the lib's
/// chart-level renderView (which re-selects cells per tile).
pub const ViewTiles = struct {
    z: u8,
    pt: f64, // px per tile
    left: f64,
    top: f64,
    tx0: i64,
    tx1: i64,
    ty1: i64,
    max_t: i64,
    tx: i64,
    ty: i64,

    pub const Tile = struct { z: u8, x: u32, y: u32, origin_x: f32, origin_y: f32 };

    /// Inputs outside tile.checkView are made safe here too: a non-finite
    /// value becomes 0 and lon clamps to ±tile.MAX_ABS_LON, so no float to int
    /// conversion sees a value out of range. The entry points reject those
    /// inputs before this.
    pub fn init(center_lon: f64, center_lat: f64, zoom_in: f64, w_px: u32, h_px: u32, px_per_tile: f32) ViewTiles {
        const zoom = if (std.math.isFinite(zoom_in)) zoom_in else 0;
        return initAt(center_lon, center_lat, tile.viewLevel(zoom), w_px, h_px, px_per_tile);
    }

    /// The tiles of level `z` covering a view that draws a tile
    /// `px_per_tile` px wide. A view past the deepest zoom of an archive uses
    /// its deepest level with wider tiles.
    pub fn initAt(center_lon_in: f64, center_lat_in: f64, z: u8, w_px_in: u32, h_px_in: u32, px_per_tile: f32) ViewTiles {
        const center_lon = if (std.math.isFinite(center_lon_in)) std.math.clamp(center_lon_in, -tile.MAX_ABS_LON, tile.MAX_ABS_LON) else 0;
        const center_lat = if (std.math.isFinite(center_lat_in)) center_lat_in else 0;
        const w_px = @min(w_px_in, tile.MAX_VIEW_PX);
        const h_px = @min(h_px_in, tile.MAX_VIEW_PX);
        const zi: u8 = @min(z, 22);
        const n_tiles: f64 = @floatFromInt(@as(u32, 1) << @intCast(zi));
        const pt_in: f64 = @floatCast(px_per_tile);
        const pt: f64 = if (std.math.isFinite(pt_in) and pt_in >= 1 and pt_in <= 1 << 16) pt_in else 256;
        const world = tile.lonLatToWorld(center_lon, center_lat); // [0,1] web-mercator
        const wf: f64 = @floatFromInt(w_px);
        const hf: f64 = @floatFromInt(h_px);
        const left = world[0] * n_tiles * pt - wf / 2;
        const top = world[1] * n_tiles * pt - hf / 2;
        const tx0: i64 = @intFromFloat(@floor(left / pt));
        const ty0: i64 = @intFromFloat(@floor(top / pt));
        return .{
            .z = zi,
            .pt = pt,
            .left = left,
            .top = top,
            .tx0 = tx0,
            .tx1 = @intFromFloat(@floor((left + wf - 0.001) / pt)),
            .ty1 = @intFromFloat(@floor((top + hf - 0.001) / pt)),
            .max_t = @as(i64, 1) << @intCast(zi),
            .tx = tx0,
            .ty = ty0,
        };
    }

    /// The corner of the world, at 180 degrees west in the north, in canvas px.
    pub fn worldOrigin(self: *const ViewTiles) [2]f64 {
        return .{ -self.left, -self.top };
    }

    pub fn next(self: *ViewTiles) ?Tile {
        while (self.ty <= self.ty1) {
            const cur_tx = self.tx;
            const cur_ty = self.ty;
            self.tx += 1;
            if (self.tx > self.tx1) {
                self.tx = self.tx0;
                self.ty += 1;
            }
            // y clamps at the mercator poles; x WRAPS — longitude is cyclic, so a
            // view straddling the antimeridian fetches the far side's tiles. The
            // canvas origin keeps the UNwrapped position: the tile draws at its
            // continuous spot in the view, whichever world copy it came from.
            if (cur_ty < 0 or cur_ty >= self.max_t) continue;
            return .{
                .z = self.z,
                .x = @intCast(@mod(cur_tx, self.max_t)),
                .y = @intCast(cur_ty),
                .origin_x = @floatCast(@as(f64, @floatFromInt(cur_tx)) * self.pt - self.left),
                .origin_y = @floatCast(@as(f64, @floatFromInt(cur_ty)) * self.pt - self.top),
            };
        }
        return null;
    }
};

/// True when a view with north up at `scale` draws the sign `name` of the feature `fi` as far
/// as its place goes: a sign beside the middle of its area shows only when it
/// lies in the area (sign_fit.zig). `points` has the symbols of the feature.
pub fn signShows(a: Allocator, cell: s57.Cell, fi: usize, points: []const instructions.Point, name: []const u8, scale: render.resolve.Scale) !bool {
    const f = cell.features[fi];
    if (f.prim != 3 or !sign_fit.isOffset(name)) return true;
    const sym = for (points) |p| {
        if (std.mem.eql(u8, p.symbol, name)) break p;
    } else return true;
    const parts = try featureParts(a, cell, null, fi, f);
    const pivot = featureAnchor(a, cell, f, fi, parts) orelse return true;
    return render.resolve.signFits(sign_fit.fitOf(try signGround(a, cell, fi, name, pivot, parts), pivot, name, sym.rotation, sym.rot_north).north_up, scale, 1);
}

/// The drawing of a new object (NEWOBJ) from its own symbol instruction (SYMINS),
/// or null when it has none. It takes the place of the S-101 rule. The view and
/// the question for the display items at a point both ask here, so they agree.
pub fn newObjectDrawing(a: Allocator, f: s57.Feature) !?instructions.Portrayal {
    if (f.objl != 163) return null;
    return symins.buildSyminsPortrayal(a, f);
}

/// The metadata of a drawing that no rule gives.
fn fallbackMeta(a: Allocator, cell: s57.Cell, f: s57.Feature, fi: usize, prio: i64, opts: CellOpts) rs.FeatureMeta {
    return .{
        .display_priority = prio,
        .scamin = featureScamin(f),
        .class = pickClass(cell, f, fi),
        .feature = @intCast(fi),
        .s57_json = pickJson(a, cell, f, fi, opts.pick_attrs),
        .lnam = lnamProp(a, f, opts.feature_links),
        .lnam_refs = lnamRefsProp(a, f, opts.feature_links),
        .cell_name = if (opts.pick_attrs) cell.name else "",
        .band = opts.band,
    };
}

/// Emit one centred point symbol at the feature's anchor — its node (point), the
/// middle of the line, or area representative point (see featureAnchor) — routed to the
/// scamin bucket and carrying the feature's pick meta (class/cell/s57/scamin/band).
/// The §10.6.1.1 INFORM01 "info available" marker uses it.
/// No-op when the anchor doesn't resolve or falls outside the raw tile bounds.
fn emitCentredSymbol(a: Allocator, cell: s57.Cell, f: s57.Feature, fi: usize, geo: ?GeoParts, symbol: []const u8, prio: i64, cat: i64, z: u8, x: u32, y: u32, tb: [4]f64, opts: CellOpts, surf: rs.Surface) !void {
    if (pastFar(f, fi, featureScamin(f), opts)) return;
    const rp: ?s57.LonLat = if (f.prim == 1)
        cell.pointGeometry(f)
    else rpblk: {
        const gp = featureParts(a, cell, geo, fi, f) catch break :rpblk null;
        break :rpblk seenAnchor(a, cell, f, fi, gp, z, x, y, opts);
    };
    const p = rp orelse return;
    if (p.lon() < tb[0] or p.lon() > tb[2] or p.lat() < tb[1] or p.lat() > tb[3]) return;
    const pt = tile.project(p.lon(), p.lat(), z, x, y, tile.EXTENT);
    const fmeta = rs.FeatureMeta{
        .display_priority = prio,
        .display_category = cat,
        .danger = dangerMeta(f, fi, opts),
        .scamin = featureScamin(f),
        .far = hidesFar(featureScamin(f), opts),
        .class = pickClass(cell, f, fi),
        .feature = @intCast(fi),
        .s57_json = pickJson(a, cell, f, fi, opts.pick_attrs),
        .lnam = lnamProp(a, f, opts.feature_links),
        .lnam_refs = lnamRefsProp(a, f, opts.feature_links),
        .cell_name = if (opts.pick_attrs) cell.name else "",
        .band = opts.band,
    };
    try surf.beginFeature(&fmeta);
    try surf.drawSymbol(symbol, pt, 0, SYMBOL_SCALE, false, .point, null);
    try surf.endFeature();
}

/// Draws the signs of an area that is too small for its pattern (areasigns.zig).
/// Each sign is in the tile that has its place. False when the area takes the
/// pattern, and then it draws nothing.
fn emitAreaSigns(a: Allocator, last: bool, fi: usize, geo_parts: [][]s57.LonLat, geo_world: ?GeoWorld, pattern: []const u8, meta: *const rs.FeatureMeta, z: u8, x: u32, y: u32, opts: CellOpts, surf: rs.Surface) !bool {
    const info = areasigns.lookup(pattern) orelse return false;
    const px = areasigns.TILE_PX * @exp2(@as(f64, @floatFromInt(z)));
    // The box of a part is in the cache, so a large area costs nothing.
    for (geo_parts, 0..) |gp, pi| if (worldPart(geo_world, fi, pi, gp)) |w| {
        const b = w.wbbox;
        if (@max(b[2] - b[0], b[3] - b[1]) * px > areasigns.MAX_PX) return false;
    };
    var rings: std.ArrayList([]const areasigns.Point) = .empty;
    for (geo_parts, 0..) |gp, pi| {
        if (gp.len < 3) continue;
        const ring = try a.alloc(areasigns.Point, gp.len);
        const world = worldPart(geo_world, fi, pi, gp);
        for (gp, ring, 0..) |p, *q, i| {
            const w = if (world) |wp| wp.pts[i] else tile.lonLatToWorld(p.lon(), p.lat());
            q.* = .{ .x = w[0] * px, .y = w[1] * px };
        }
        try rings.append(a, ring);
    }
    const signs = try areasigns.place(a, rings.items, info, last) orelse return false;
    for (signs) |p| {
        const pt = tile.quantizeF(tile.worldToTileF(.{ p.x / px, p.y / px }, z, x, y, tile.EXTENT));
        if (pt.x < 0 or pt.x >= tile.EXTENT or pt.y < 0 or pt.y >= tile.EXTENT) continue;
        if (opts.cover_clip) |cc| if (pointInMvtRings(cc, pt.x, pt.y)) continue;
        try surf.beginFeature(meta);
        try surf.drawSymbol(info.symbol, pt, 0, SYMBOL_SCALE, false, .area, null);
        try surf.endFeature();
    }
    return true;
}

/// The rings a cursor pick needs from an area the chart does not fill. The pick
/// replays the drawing, so a note area — M_NPUB, and any area carrying INFORM or
/// TXTDSC — answers only under its INFORM01 marker, and a click one glyph away
/// reports the water under it. Emit the clipped rings for EVERY tile the area
/// spans (the marker rides one tile only), so the note answers across its own
/// ground. Only the bake encoder and the query surface take the call.
fn emitPickArea(a: Allocator, cell: s57.Cell, f: s57.Feature, fi: usize, geo: ?GeoParts, geo_world: ?GeoWorld, z: u8, x: u32, y: u32, box: tile.Box, opts: CellOpts, surf: rs.Surface) !void {
    if (pastFar(f, fi, featureScamin(f), opts)) return;
    const parts = featureParts(a, cell, geo, fi, f) catch return;
    var rings = std.ArrayList([]const mvt.Point).empty;
    for (parts, 0..) |gp, pi| {
        if (gp.len < 3) continue;
        const world = worldPart(geo_world, fi, pi, gp);
        const proj = if (world) |w| w: {
            if (misses(w, z, x, y, box)) continue;
            break :w try projectPart(a, w, z, x, y, box, opts.detail, false);
        } else w: {
            const pts = try a.alloc(mvt.Point, gp.len);
            for (gp, pts) |p, *q| q.* = tile.project(p.lon(), p.lat(), z, x, y, tile.EXTENT);
            break :w pts;
        };
        const ring = if (hasRanks(world)) try clipWorldPoly(a, world.?, proj, z, x, y, box, opts.detail) else try clipSimplifyPoly(a, proj, box, opts.detail);
        if (ring.len >= 3) try rings.append(a, ring);
    }
    // The note answers on the same ground as the area's fill.
    const own = if (opts.cover_clip) |cc| subtractCoverage(a, rings.items, cc) else rings.items;
    const oriented = try mvt.orientAreaRings(a, own);
    if (oriented.len == 0) return; // no ring in the tile, or the tile is inside a hole
    const fmeta = rs.FeatureMeta{
        .display_priority = 8,
        .display_category = 2,
        .danger = dangerMeta(f, fi, opts),
        .scamin = featureScamin(f),
        .far = hidesFar(featureScamin(f), opts),
        .class = pickClass(cell, f, fi),
        .feature = @intCast(fi),
        .s57_json = pickJson(a, cell, f, fi, opts.pick_attrs),
        .lnam = lnamProp(a, f, opts.feature_links),
        .lnam_refs = lnamRefsProp(a, f, opts.feature_links),
        .cell_name = if (opts.pick_attrs) cell.name else "",
        .band = opts.band,
    };
    try surf.beginFeature(&fmeta);
    try surf.pickArea(oriented);
    try surf.endFeature();
}

/// The stripes over a chart that its producer withdrew: diagonal lines over the whole
/// tile, 6 in each width of a tile, so that they meet in the next tile. They are
/// under the point symbols and the text, and above the areas and most lines.
fn emitCancelledStripes(a: Allocator, surf: rs.Surface) !void {
    const per_tile = 6;
    const extent: i32 = tile.EXTENT;
    const lines = try a.alloc([]const mvt.Point, 2 * per_tile - 1);
    for (lines, 1..) |*line, i| {
        // The line x + y = c, from the lower left to the upper right.
        const c: i32 = @divTrunc(@as(i32, @intCast(i)) * extent, per_tile);
        const pts = try a.alloc(mvt.Point, 2);
        const lo = @max(0, c - extent);
        const hi = @min(extent, c);
        pts[0] = .{ .x = lo, .y = c - lo };
        pts[1] = .{ .x = hi, .y = c - hi };
        line.* = pts;
    }
    try surf.beginFeature(&.{ .display_priority = 17, .display_category = 0, .cancelled = true });
    try surf.strokeLine("CHMGD", 2, .solid, lines, null);
    try surf.endFeature();
}

/// Append one cell's features for tile (z,x,y), driving the Surface interface:
/// the S-101 portrayal path through drawFeature, native S-52 fallbacks
/// (SWPARE / NEWOBJ / M_NSYS / INFORM01 / QUESMRK1 / SOUNDG) through their emit*
/// helpers. The only direct-list writer left is the legacy classify() mode for
/// features with NO portrayal at all — a tile-only schema that predates the
/// engine (that's why mvt_surf rides along beside surf — null for non-tile
/// surfaces, which always portray and never see classify() features).
fn appendCellFeatures(
    a: Allocator,
    surf: rs.Surface,
    mvt_surf: ?*TileSurface,
    opts: CellOpts,
    cell: *s57.Cell,
    portrayal: ?[]const ?[]const u8,
    portrayal_plain: ?[]const ?[]const u8,
    portrayal_simplified: ?[]const ?[]const u8,
    portrayal_lights: ?[]const ?[]const u8,
    portrayal_national: []const LangStreams,
    parsed: ?ParsedFeatures,
    geo: ?GeoParts,
    geo_world: ?GeoWorld,
    feat_bbox: ?[]const ?[4]f64,
    z: u8,
    x: u32,
    y: u32,
    tb: [4]f64,
    box: tile.Box,
) !void {
    // LIGHTS cull margin: display-mm sector figures reach ~1 tile at every zoom;
    // ground-length legs (directional lights) reach their honest per-zoom span.
    const light_reach = lightReachTiles(opts.light_range_m, z, opts.light_latitude);
    // A tile below the band of the chart has each object too, with its SCAMIN. With the
    // scale minimum off the mariner wants to see all of them (S-52 PresLib 10.4.2), and
    // an object that is not in the tile is hidden with no word about it.
    const subband_floor = subBandFloor(cell.params.cscl);
    // Sub-band generalization: such a tile would carry its geometry at the source's
    // resolution rather than the display's — a coastline digitized for 1:20,000 keeps
    // every half-pixel wiggle when it is drawn at 1:35,000,000, and thousands of islands, obstructions and
    // depth-area slivers tessellate to triangles under a pixel. Below the band
    // window the geometry is generalized to what the display can resolve; inside
    // it nothing changes (see detailAt).
    const detail = detailAt(z, cell.params.cscl);
    const far_below: f64 = if (z < subband_floor) farBelow(tb, z) else 0;
    const far_out = farOut(cell.span, cell.span_lat, z, z < subband_floor);
    if (cell.cancelled and opts.only_fi == null and !(opts.limited orelse false)) try emitCancelledStripes(a, surf);
    // The box of a feature must touch this one, or that of the lights.
    const near = bufferedBounds(tb);
    const near_light = tile.lightSearchBounds(tb, light_reach);
    var candidates = if (opts.lazy_geometry) |g| g.index.query(near, near_light) else null;
    var next: usize = 0;
    while (next < cell.features.len) {
        const fi = if (candidates) |*it| it.next() orelse break else next;
        next = fi + 1;
        const fp = &cell.features[fi];
        // Isolated single-feature render (explore --kitty thumbnail): draw only
        // the requested feature, skip the rest of the cell.
        if (opts.only_fi) |only| if (fi != only) continue;
        // The cheapest test is the first, because most features of a cell are
        // far from the tile: it reads only the boxes, and not the features.
        if (feat_bbox) |fbb| if (fi < fbb.len) if (fbb[fi]) |b| {
            if (!tile.touches(b, near) and (!tile.touches(b, near_light) or fp.objl != 75)) continue;
        };
        const f = fp.*;
        // The object has its turn in the other pass. In the first one its rule can still
        // take the SCAMIN away: processFeatureParsed knows that.
        // The soundings have one layer in a tile, in the order of the file, so all of them
        // are in the first pass.
        const limited = f.objl != 129 and featureScamin(f) != null;
        const later = if (opts.limited) |l| limited != l else false;
        if (later and opts.limited.?) continue;
        if (opts.lazy_geometry) |g| try g.ensure(cell, fi);
        const ready = if (parsed) |list| list[fi] else null;
        var fopts = opts;
        fopts.detail = detail;
        fopts.far_below = far_below;
        fopts.leaves_far = !cell.native;
        if (f.objl == 75 and f.prim == 1) if (cell.pointGeometry(f)) |pg| if (rowOfLight(pg.lon(), pg.lat(), z, tb)) |row| {
            if (far_below > 0) fopts.far_below = farBelow(row, z);
            fopts.gate_lat = (row[1] + row[3]) * 0.5;
        };
        // Far below its scale a chart of S-57 has only what must show at each scale.
        if (!cell.native) switch (far_out) {
            .all => {},
            .hazards => {
                if (!staysFar(f, fi, fopts)) continue;
                // The line above a line on a shared edge is often not in this tile.
                fopts.line_cuts = null;
            },
        };
        // Coverage-clipped best-available composite (point half): where a finer
        // cell's M_COVR contains this feature's position, drop its symbols/text.
        // A POINT tests its own node geometry — exact, and independent of the
        // per-feature bbox cache (the live path carries none; keying on feat_bbox
        // silently kept every coarse point copy there — the landmark dup). Its
        // augmented figures (sector arcs/legs) inherit the verdict via
        // suppress_lines. The fill of an area and the stroke of a line are cut exactly
        // against the coverage, so a long coarse contour keeps its stretch outside
        // finer coverage and loses the stretch inside. Their sign and their name go
        // by the point where they stand (seenAnchor).
        if (opts.cover_clip) |cc| if (f.prim == 1) {
            if (cell.pointGeometry(f)) |pg| if (coveredByFiner(cc, pg.lon(), pg.lat(), z, x, y)) {
                fopts.suppress_points = true;
                fopts.suppress_lines = true;
            };
        };
        if (!later and !fopts.suppress_points and hasAdditionalInfo(f)) {
            try emitCentredSymbol(a, cell.*, f, fi, geo, "INFORM01", 8, 2, z, x, y, tb, fopts, surf);
            if (f.prim == 3 and surf.wantsPickArea())
                try emitPickArea(a, cell.*, f, fi, geo, geo_world, z, x, y, box, fopts, surf);
        }
        // S-52 §10.1.10.2 overscale area at a chart scale boundary:
        // a cell's M_COVR (CATCOV=1) coverage polygon rides
        // the tile as an AP(OVERSC01) hatch gated on `oscl` (X2) ONLY when
        // overscale_hatch is set — a strictly-finer-CSCL cell rides the tile (a
        // scale boundary) AND this cell wins the pure quilt somewhere (it is the
        // displayed smaller-scale data, "must only be shown on the area compiled
        // from the smaller scale ENC"). Whole-view overscale emits no hatch (the
        // HUD readout's job, §10.1.10.1). Emitted BESIDE the feature's normal
        // portrayal (the M_COVR boundary lines still draw). The extra !suppress_fills
        // guard is redundant given overscale_hatch (win-somewhere => fills not
        // suppressed) but kept defensive so hatch and fills always co-vary.
        if (!later and fopts.oscl > 0 and fopts.overscale_hatch and !fopts.suppress_fills and isCoverageFeature(f)) {
            try emitOverscaleHatch(a, cell.*, f, fi, geo, z, x, y, tb, box, fopts, surf);
        }
        if (!later and f.objl == OBJL_M_CSCL and f.prim == 3)
            try emitScaleBoundary(a, cell.*, f, fi, geo, z, x, y, tb, box, fopts, surf);
        if (!later and isCoverageFeature(f) and isUnofficial(cell.*))
            try emitUnofficialLimit(a, cell.*, f, fi, geo, z, x, y, box, fopts, surf);
        if (f.objl == 129 and !pastFar(f, fi, featureScamin(f), fopts)) {
            const smeta = rs.FeatureMeta{
                .display_priority = 18,
                .display_plane = 1,
                .display_category = 2,
                // The group of the soundings (S-52 14.2, and Sounding.lua). With
                // group 0, no mariner could turn them off by their group.
                .vg = 33010,
                .class = if (cell.native) pickClass(cell.*, f, fi) else "SOUNDG",
                .feature = @intCast(fi),
                .s57_json = pickJson(a, cell.*, f, fi, fopts.pick_attrs),
                .lnam = lnamProp(a, f, fopts.feature_links),
                .lnam_refs = lnamRefsProp(a, f, fopts.feature_links),
                .cell_name = if (fopts.pick_attrs) cell.name else "",
                .scamin = featureScamin(f),
                .far = hidesFar(featureScamin(f), fopts),
                .band = fopts.band,
            };
            try emitSoundings(a, cell.*, f, smeta, z, x, y, tb, surf);
            continue;
        }
        if (try newObjectDrawing(a, f)) |sp| {
            try processFeatureParsed(a, cell.*, f, fi, geo, geo_world, sp, &.{}, 2, 2, 2, z, x, y, tb, box, fopts, surf);
            continue;
        }
        // S-101 has no drawing for a navigational system of marks. Its limit is here.
        const system = f.objl == 306 and cell.native_adapted == null and std.mem.trim(u8, f.attr(s57.ATTR_ORIENT) orelse "", " ").len == 0;
        const stream: ?[]const u8 = if (system) null else if (portrayal) |pp| (if (fi < pp.len) pp[fi] else null) else null;
        const errored = ready == null and stream != null and std.mem.startsWith(u8, stream.?, "ERROR:");
        if (stream) |s| {
            if (!errored) {
                // The limit of the cell on a direction of buoyage, for the
                // meta-bounds view alone: it has no viewing group.
                if (!later and f.objl == 306 and !fopts.suppress_lines and cell.needsDrawableBoundary(f))
                    try emitMaskedBoundary(a, cell.*, f, fallbackMeta(a, cell.*, f, fi, 12, fopts), z, x, y, tb, box, fopts.detail, surf);
                const p: *const ParsedFeature = ready orelse p: {
                    const now = try a.create(ParsedFeature);
                    now.* = try parseFeature(a, f, fi, .{ .base = s, .plain = streamAt(portrayal_plain, fi), .simplified = streamAt(portrayal_simplified, fi), .lights = streamAt(portrayal_lights, fi) }, portrayal_national, dangerEntry(f, fi, opts.dangers));
                    break :p now;
                };
                try drawFeature(a, cell.*, f, fi, geo, geo_world, p, z, x, y, tb, box, fopts, surf);
                continue;
            }
        }
        if (later) continue;
        if (f.objl == 134) {
            try emitSweptAreaFallback(a, cell.*, f, fi, geo, z, x, y, tb, box, fopts, surf);
            continue;
        }
        if (f.objl == 163) {
            try emitDashedBoundary(a, cell.*, f, fi, geo, "CHMGF", 1.5, z, x, y, tb, box, fopts, surf);
            continue;
        }
        if (f.objl == 306 and f.prim == 3) {
            // The report of a position has the buoyage system (S-64 Ed 3.0.3 test 4.4).
            if (surf.wantsPickArea() and !hasAdditionalInfo(f))
                try emitPickArea(a, cell.*, f, fi, geo, geo_world, z, x, y, box, fopts, surf);
            try emitNavSystemFallback(a, cell.*, f, fi, geo, z, x, y, tb, box, fopts, surf);
            continue;
        }
        if (errored) continue;
        // classify() legacy mode (no portrayal at all): tile-schema-only —
        // non-tile surfaces skip it (they always portray).
        const ms = mvt_surf orelse continue;
        const cls = classify(f.objl);
        if (cls.kind == .skip) continue;
        const geo_parts = try featureParts(a, cell.*, geo, fi, f);
        if (geo_parts.len == 0) continue;

        if (cls.kind == .area) {
            if (fopts.suppress_fills) continue;
            var rings = std.ArrayList([]const mvt.Point).empty;
            for (geo_parts) |gp| {
                if (gp.len < 2) continue;
                if (!overlaps(geomBounds(gp), tb)) continue;
                const proj = try a.alloc(mvt.Point, gp.len);
                for (gp, 0..) |p, i| proj[i] = tile.project(p.lon(), p.lat(), z, x, y, tile.EXTENT);
                const ring = try clipSimplifyPoly(a, proj, box, fopts.detail);
                if (ring.len >= 3) try rings.append(a, ring);
            }
            if (rings.items.len == 0) continue;
            const parts = try mvt.orientAreaRings(a, rings.items);
            if (parts.len == 0) continue; // the tile is inside a hole
            var aprops = std.ArrayList(mvt.Prop).empty;
            try aprops.append(a, .{ .key = "class", .value = .{ .string = cls.name } });
            try aprops.append(a, .{ .key = "color_token", .value = .{ .string = cls.color } });
            try aprops.append(a, .{ .key = "band", .value = .{ .int = fopts.band } });
            // Quantized compilation scale (overscale fill ordering — see fillArea).
            if (fopts.oscl > 0) try aprops.append(a, .{ .key = "oscl", .value = .{ .int = fopts.oscl } });
            try appendDepthVals(a, &aprops, f);
            try ms.areas.append(a, .{ .geom_type = .polygon, .parts = parts, .properties = aprops.items });
            continue;
        }

        if (fopts.suppress_lines) continue;
        for (geo_parts) |gp| {
            if (gp.len < 2) continue;
            if (!overlaps(geomBounds(gp), tb)) continue;
            const proj = try a.alloc(mvt.Point, gp.len);
            for (gp, 0..) |p, i| proj[i] = tile.project(p.lon(), p.lat(), z, x, y, tile.EXTENT);
            var sub = try tile.clipSimplifyLine(a, proj, box, fopts.detail);
            if (fopts.cover_clip) |cc| sub = clipRunsOutsideCover(a, sub, cc);
            if (sub.len == 0) continue;
            const parts = try a.alloc([]const mvt.Point, sub.len);
            for (sub, 0..) |s, i| parts[i] = s;
            const lprops = try a.alloc(mvt.Prop, 3);
            lprops[0] = .{ .key = "class", .value = .{ .string = cls.name } };
            lprops[1] = .{ .key = "color_token", .value = .{ .string = cls.color } };
            lprops[2] = .{ .key = "dash", .value = .{ .string = cls.dash } };
            try ms.lines.append(a, .{ .geom_type = .linestring, .parts = parts, .properties = lprops });
        }
    }
}

test "SNDFRM04 digit composition matches the Lua rule" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("SOUNDS12,SOUNDS57", try sndfrmSyms(a, "SOUNDS", 2.7, false, false, false));
    try std.testing.expectEqualStrings("SOUNDS10,SOUNDS56", try sndfrmSyms(a, "SOUNDS", 0.6, false, false, false));
    try std.testing.expectEqualStrings("SOUNDS15", try sndfrmSyms(a, "SOUNDS", 5.0, false, false, false));
    try std.testing.expectEqualStrings("SOUNDG22,SOUNDG11,SOUNDG56", try sndfrmSyms(a, "SOUNDG", 21.6, false, false, false));
    try std.testing.expectEqualStrings("SOUNDS14,SOUNDS07", try sndfrmSyms(a, "SOUNDS", 47.0, false, false, false));

    // whole_feet (the recreational feet display): 32.8 shows as WHOLE feet "32",
    // truncated down (no subscript tenth) — matching native metres >= 31 (which also
    // drops the tenth per SNDFRM04). A converted value never shows a fractional foot.
    try std.testing.expectEqualStrings("SOUNDS13,SOUNDS02", try sndfrmSyms(a, "SOUNDS", 32.8, false, false, true));
    try std.testing.expectEqualStrings("SOUNDS13,SOUNDS02", try sndfrmSyms(a, "SOUNDS", 32.8, false, false, false));

    // >= 1000 m (4-digit, codes 2,1,0,4).
    try std.testing.expectEqualStrings("SOUNDG21,SOUNDG12,SOUNDG03,SOUNDG44", try sndfrmSyms(a, "SOUNDG", 1234.0, false, false, false));
    try std.testing.expectEqualStrings("SOUNDG21,SOUNDG10,SOUNDG00,SOUNDG40", try sndfrmSyms(a, "SOUNDG", 1000.0, false, false, false));
    // >= 10000 m (5-digit, codes 3,2,1,0,4) — deepest oceans.
    try std.testing.expectEqualStrings("SOUNDG31,SOUNDG20,SOUNDG19,SOUNDG09,SOUNDG44", try sndfrmSyms(a, "SOUNDG", 10994.0, false, false, false));

    // Negative soundings (drying heights): A-prefix ring by sign/magnitude.
    try std.testing.expectEqualStrings("SOUNDSA3,SOUNDS21,SOUNDS12,SOUNDS53", try sndfrmSyms(a, "SOUNDS", -12.3, false, false, false));
    try std.testing.expectEqualStrings("SOUNDSA2,SOUNDS11,SOUNDS05", try sndfrmSyms(a, "SOUNDS", -15.0, false, false, false));
    try std.testing.expectEqualStrings("SOUNDSA1,SOUNDS15", try sndfrmSyms(a, "SOUNDS", -5.0, false, false, false));
    try std.testing.expectEqualStrings("SOUNDSA1,SOUNDS10,SOUNDS56", try sndfrmSyms(a, "SOUNDS", -0.6, false, false, false));

    // Quality prefixes (SNDFRM04:37-51): B1 (swept) and the low-accuracy ring lead
    // the composite, ring sized to the variant (C3 shallow / C2 deep).
    try std.testing.expectEqualStrings("SOUNDSB1,SOUNDS15", try sndfrmSyms(a, "SOUNDS", 5.0, true, false, false));
    try std.testing.expectEqualStrings("SOUNDSC3,SOUNDS15", try sndfrmSyms(a, "SOUNDS", 5.0, false, true, false));
    try std.testing.expectEqualStrings("SOUNDGC2,SOUNDG15", try sndfrmSyms(a, "SOUNDG", 5.0, false, true, false));
    // B1 then ring then A-prefix then digits, all together.
    try std.testing.expectEqualStrings("SOUNDSB1,SOUNDSC3,SOUNDSA3,SOUNDS21,SOUNDS12,SOUNDS53", try sndfrmSyms(a, "SOUNDS", -12.3, true, true, false));
}

test "appendSoundingProps: feet variant is whole feet, truncated down" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // A 4.5 m obstruction: metres reads "4.5" (SOUNDS14,SOUNDS55); feet shows WHOLE
    // "14" (4.5*3.280839895 = 14.76 → floored), NOT "14.8" (nearest), "14.7" (tenth), or
    // "15" (rounded). Truncated down errs shallow = the safe direction.
    var props = std.ArrayList(mvt.Prop).empty;
    try std.testing.expect(try appendSoundingProps(a, &props, 4.5, false, false));
    var sym_s: []const u8 = "";
    var sym_s_ft: []const u8 = "";
    for (props.items) |p| {
        if (std.mem.eql(u8, p.key, "sym_s")) sym_s = p.value.string;
        if (std.mem.eql(u8, p.key, "sym_s_ft")) sym_s_ft = p.value.string;
    }
    try std.testing.expectEqualStrings("SOUNDS14,SOUNDS55", sym_s); // 4.5 m
    try std.testing.expectEqualStrings("SOUNDS11,SOUNDS04", sym_s_ft); // 14 ft (14.76 floored)
}

test "appendTextProps: LocalOffset (mm) -> loff key in text-body units (round mm/3.51)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const cases = [_]struct { ox: f64, oy: f64, want: ?[]const u8 }{
        .{ .ox = 0, .oy = -3.51, .want = "0,-1" }, // one body up
        .{ .ox = 3.51, .oy = 3.51, .want = "1,1" }, // down-right
        .{ .ox = 7.02, .oy = 0, .want = "2,0" }, // two bodies right
        .{ .ox = 0, .oy = 0, .want = null }, // on the pivot -> no loff prop
    };
    for (cases) |c| {
        var props = std.ArrayList(mvt.Prop).empty;
        try appendTextProps(a, &props, "x", &.{ .color = "CHBLK", .font_size = 0, .halign = "left", .valign = "bottom", .offset_x = c.ox, .offset_y = c.oy });
        var loff: ?[]const u8 = null;
        for (props.items) |p| {
            if (std.mem.eql(u8, p.key, "loff")) loff = p.value.string;
        }
        if (c.want) |w| {
            try std.testing.expect(loff != null);
            try std.testing.expectEqualStrings(w, loff.?);
        } else {
            try std.testing.expect(loff == null);
        }
    }
}

test "appendTextProps: halo (CHWHT/1) gated on font_size >= 10, matching the oracle" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const cases = [_]struct { fs: f64, halo: bool }{
        .{ .fs = 0, .halo = true }, // 0 -> emit default 12 -> haloed
        .{ .fs = 12, .halo = true },
        .{ .fs = 10, .halo = true }, // boundary: >= 10
        .{ .fs = 9.9, .halo = false },
        .{ .fs = 8, .halo = false },
    };
    for (cases) |c| {
        var props = std.ArrayList(mvt.Prop).empty;
        try appendTextProps(a, &props, "x", &.{ .color = "CHBLK", .font_size = c.fs, .halign = "left", .valign = "bottom" });
        var color: []const u8 = "<none>";
        var width: f64 = -1;
        for (props.items) |p| {
            if (std.mem.eql(u8, p.key, "halo_color_token")) color = p.value.string;
            if (std.mem.eql(u8, p.key, "halo_width")) width = p.value.double;
        }
        if (c.halo) {
            try std.testing.expectEqualStrings("CHWHT", color);
            try std.testing.expectEqual(@as(f64, 1), width);
        } else {
            try std.testing.expectEqualStrings("", color);
            try std.testing.expectEqual(@as(f64, 0), width);
        }
    }
}

test "stripNameTag: strips the by/bn aid-name tag, keeps the full name" {
    // The S-101 buoy/beacon rules tag OBJNAM "by <name>"/"bn <name>"; the tag is
    // stripped and the FULL name shown (the designation-shortening was removed).
    try std.testing.expectEqualStrings("Chesapeake Channel Lighted Buoy 78A", stripNameTag("by Chesapeake Channel Lighted Buoy 78A"));
    try std.testing.expectEqualStrings("Tangier Sound Daybeacon 3", stripNameTag("by Tangier Sound Daybeacon 3"));
    try std.testing.expectEqualStrings("Turn Rock Daybeacon 2", stripNameTag("bn Turn Rock Daybeacon 2"));
    try std.testing.expectEqualStrings("22", stripNameTag("by 22"));
    // No "by "/"bn " prefix -> passthrough (depth label, light elevation, place name).
    try std.testing.expectEqualStrings(" 4.6m", stripNameTag(" 4.6m"));
    try std.testing.expectEqualStrings("Herring Bay", stripNameTag("Herring Bay"));
    try std.testing.expectEqualStrings("Thomas Point Light", stripNameTag("by Thomas Point Light"));
}

test "listHasAny splits S-57 comma lists and matches any target" {
    try std.testing.expect(listHasAny("4", &.{ 4, 18 }));
    try std.testing.expect(listHasAny("6,18", &.{ 4, 18 }));
    try std.testing.expect(listHasAny(" 3 , 7 ", &.{ 3, 4, 5, 8, 9 }));
    try std.testing.expect(!listHasAny("1,2,6", &.{ 4, 18 }));
    try std.testing.expect(!listHasAny("", &.{18}));
}

fn findProp(props: []const mvt.Prop, key: []const u8) ?mvt.Value {
    for (props) |pr| if (std.mem.eql(u8, pr.key, key)) return pr.value;
    return null;
}

test "featureScamin reads s57 attr 133" {
    const with = s57.Feature{ .rcnm = 0, .rcid = 1, .prim = 1, .objl = 14, .attrs = &.{.{ .code = ATTR_SCAMIN, .value = "22000" }} };
    try std.testing.expectEqual(@as(?i64, 22000), featureScamin(with));
    const zero = s57.Feature{ .rcnm = 0, .rcid = 2, .prim = 1, .objl = 14, .attrs = &.{.{ .code = ATTR_SCAMIN, .value = "0" }} };
    try std.testing.expectEqual(@as(?i64, null), featureScamin(zero)); // 0 = "always shown", not a bucket
    const without = s57.Feature{ .rcnm = 0, .rcid = 3, .prim = 1, .objl = 14 };
    try std.testing.expectEqual(@as(?i64, null), featureScamin(without));
}

test "the size of a name does not change when a bake raises its scale minimum" {
    const attrs = [_]s57.Attr{.{ .code = ATTR_SCAMIN, .value = "17999" }};
    const f = s57.Feature{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 119, .attrs = &attrs };
    const rule = instructions.Text{ .text = "Severn River", .color = "CHBLK", .font_size = 10 };
    const from_chart = textStyleFor(rule, f, .{ .class = "SEAARE", .scamin = 17999 });
    const from_bake = textStyleFor(rule, f, .{ .class = "SEAARE", .scamin = 90000 });
    try std.testing.expectEqual(@as(f64, 12), from_chart.font_size);
    try std.testing.expectEqual(from_chart.font_size, from_bake.font_size);
}

/// For the tests: draw one feature from its instruction streams, as a tile does.
const LangStream = struct {
    lang: []const u8,
    stream: ?[]const u8,
};

fn processFeatureInstr(a: Allocator, cell: s57.Cell, f: s57.Feature, fi: usize, geo: ?GeoParts, geo_world: ?GeoWorld, instr: []const u8, plain: ?[]const u8, simplified: ?[]const u8, lights: ?[]const u8, national: []const LangStream, z: u8, x: u32, y: u32, tb: [4]f64, box: tile.Box, opts: CellOpts, surf: rs.Surface) !void {
    const passes = try a.alloc(LangStreams, national.len);
    for (national, passes) |n, *p| {
        const streams = try a.alloc(?[]const u8, fi + 1);
        @memset(streams, n.stream);
        p.* = .{ .lang = n.lang, .streams = streams };
    }
    const parsed = try parseFeature(a, f, fi, .{ .base = instr, .plain = plain, .simplified = simplified, .lights = lights }, passes, dangerEntry(f, fi, opts.dangers));
    try drawFeature(a, cell, f, fi, geo, geo_world, &parsed, z, x, y, tb, box, opts, surf);
}

test "processFeatureInstr routes SCAMIN point to the bucket + carries display_priority/scamin" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &.{},
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(gpa),
        .edges = std.AutoHashMap(u32, usize).init(gpa),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(gpa),
        .arena = std.heap.ArenaAllocator.init(gpa),
    };
    defer cell.deinit();
    try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(0, 0));

    var ms = TileSurface.init(a, .mvt);
    const surf = ms.asSurface();
    const tb = [4]f64{ -1, -1, 1, 1 };
    const box = tile.Box.default(tile.EXTENT, tile.BUFFER);

    // SCAMIN-carrying point -> the internal scamin bucket (folded into `point_symbols`
    // at emit), with display_priority=7 + scamin=22000.
    const f_sc = s57.Feature{
        .rcnm = 0,
        .rcid = 1,
        .prim = 1,
        .objl = 14,
        .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }},
        .attrs = &.{.{ .code = ATTR_SCAMIN, .value = "22000" }},
    };
    try processFeatureInstr(a, cell, f_sc, 0, null, null, "DrawingPriority:7;PointInstruction:BOYLAT01", null, null, null, &.{}, 0, 0, 0, tb, box, .{}, surf);
    try std.testing.expectEqual(@as(usize, 0), ms.points.items.len);
    try std.testing.expectEqual(@as(usize, 1), ms.points_scamin.items.len);
    try std.testing.expectEqual(@as(i64, 7), findProp(ms.points_scamin.items[0].properties, "display_priority").?.int);
    try std.testing.expectEqual(@as(i64, 22000), findProp(ms.points_scamin.items[0].properties, "scamin").?.int);

    // A danger in safe water: the rule gives an infinite ScaleMinimum, so the SCAMIN of
    // the feature does not count. It keeps its SCAMIN in shallow water.
    var danger = TileSurface.init(a, .mvt);
    try processFeatureInstr(a, cell, f_sc, 0, null, null, "ScaleMinimum:22000;ViewingGroup:14010;ScaleMinimum:2147483647;PointInstruction:ISODGR01", null, null, null, &.{}, 0, 0, 0, tb, box, .{}, danger.asSurface());
    try std.testing.expectEqual(@as(usize, 1), danger.points.items.len);
    try std.testing.expectEqual(@as(usize, 0), danger.points_scamin.items.len);
    try std.testing.expectEqual(@as(?mvt.Value, null), findProp(danger.points.items[0].properties, "scamin"));
    try processFeatureInstr(a, cell, f_sc, 0, null, null, "ScaleMinimum:22000;ViewingGroup:24020;PointInstruction:ISODGR01", null, null, null, &.{}, 0, 0, 0, tb, box, .{}, danger.asSurface());
    try std.testing.expectEqual(@as(usize, 1), danger.points_scamin.items.len);

    // The depth of a danger at an approximate position keeps the ring of the rule, and
    // the symbol of the low accuracy goes to the points.
    const f_doubt = s57.Feature{
        .rcnm = 0,
        .rcid = 3,
        .prim = 1,
        .objl = 86,
        .refs = f_sc.refs,
        .attrs = &.{.{ .code = s57.ATTR_VALSOU, .value = "5" }},
    };
    var doubt = TileSurface.init(a, .mvt);
    try processFeatureInstr(a, cell, f_doubt, 0, null, null, "PointInstruction:SOUNDSC3;PointInstruction:SOUNDS15;PointInstruction:LOWACC01", null, null, null, &.{}, 0, 0, 0, tb, box, .{}, doubt.asSurface());
    try std.testing.expectEqual(@as(usize, 1), doubt.points.items.len);
    try std.testing.expectEqualStrings("SOUNDSC3,SOUNDS15", findProp(doubt.soundings.items[0].properties, "sym_s").?.string);
    try processFeatureInstr(a, cell, f_doubt, 0, null, null, "PointInstruction:SOUNDS15", null, null, null, &.{}, 0, 0, 0, tb, box, .{}, doubt.asSurface());
    try std.testing.expectEqualStrings("SOUNDS15", findProp(doubt.soundings.items[1].properties, "sym_s").?.string);

    // No SCAMIN -> base point_symbols layer, display_priority default 0, no scamin.
    const f_base = s57.Feature{
        .rcnm = 0,
        .rcid = 2,
        .prim = 1,
        .objl = 14,
        .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }},
    };
    try processFeatureInstr(a, cell, f_base, 0, null, null, "PointInstruction:BOYLAT01", null, null, null, &.{}, 0, 0, 0, tb, box, .{}, surf);
    try std.testing.expectEqual(@as(usize, 1), ms.points.items.len);
    try std.testing.expectEqual(@as(i64, 0), findProp(ms.points.items[0].properties, "display_priority").?.int);
    try std.testing.expectEqual(@as(?mvt.Value, null), findProp(ms.points.items[0].properties, "scamin"));
    // No point-style variant -> common pass: no `pts` tag (client coalesces to 2).
    try std.testing.expectEqual(@as(?mvt.Value, null), findProp(ms.points.items[0].properties, "pts"));

    // v2 schema: endScene folds the SCAMIN twin into the base, so the emitted tile
    // carries ONE merged `point_symbols` layer holding BOTH points — the folded one
    // keeps its `scamin` (22000), the base one has none. (No `point_symbols_scamin`.)
    _ = try surf.vtable.endScene(surf.ptr, a);
    try std.testing.expectEqual(@as(usize, 2), ms.points.items.len);
    try std.testing.expectEqual(@as(?mvt.Value, null), findProp(ms.points.items[0].properties, "scamin"));
    try std.testing.expectEqual(@as(i64, 22000), findProp(ms.points.items[1].properties, "scamin").?.int);
}

test "a symbol has its second viewing group in the tile" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &.{},
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(gpa),
        .edges = std.AutoHashMap(u32, usize).init(gpa),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(gpa),
        .arena = std.heap.ArenaAllocator.init(gpa),
    };
    defer cell.deinit();
    try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(0, 0));
    const f = s57.Feature{
        .rcnm = 100,
        .rcid = 1,
        .prim = 1,
        .objl = 17,
        .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }},
    };
    var ms = TileSurface.init(a, .mvt);
    const box = tile.Box.default(tile.EXTENT, tile.BUFFER);
    try processFeatureInstr(a, cell, f, 0, null, null, "ViewingGroup:27010;PointInstruction:BOYCAN01;" ++
        "ViewingGroup:27010,27050;PointInstruction:TOPMAR13", null, null, null, &.{}, 0, 0, 0, .{ -1, -1, 1, 1 }, box, .{}, ms.asSurface());
    try std.testing.expectEqual(@as(usize, 2), ms.points.items.len);
    try std.testing.expectEqual(@as(?mvt.Value, null), findProp(ms.points.items[0].properties, "vg2"));
    try std.testing.expectEqual(@as(i64, 27010), findProp(ms.points.items[1].properties, "vg").?.int);
    try std.testing.expectEqual(@as(i64, 27050), findProp(ms.points.items[1].properties, "vg2").?.int);
}

test "variantDiffers: absent/errored/identical = common, real change = split" {
    try std.testing.expect(!variantDiffers("PointInstruction:A", null));
    try std.testing.expect(!variantDiffers("PointInstruction:A", "ERROR: boom"));
    try std.testing.expect(!variantDiffers("PointInstruction:A", "PointInstruction:A"));
    try std.testing.expect(variantDiffers("PointInstruction:BOYLAT01", "PointInstruction:BOYLAT11"));
}

test "processFeatureInstr tags pts 0/1 when a point's simplified symbol differs" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &.{},
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(gpa),
        .edges = std.AutoHashMap(u32, usize).init(gpa),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(gpa),
        .arena = std.heap.ArenaAllocator.init(gpa),
    };
    defer cell.deinit();
    try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(0, 0));

    var ms = TileSurface.init(a, .mvt);
    const surf = ms.asSurface();
    const tb = [4]f64{ -1, -1, 1, 1 };
    const box = tile.Box.default(tile.EXTENT, tile.BUFFER);

    const f = s57.Feature{
        .rcnm = 0,
        .rcid = 1,
        .prim = 1,
        .objl = 14,
        .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }},
    };
    // Paper -> BOYLAT01; simplified -> BOYLAT11. Two passes: pts=0 then pts=1.
    try processFeatureInstr(a, cell, f, 0, null, null, "PointInstruction:BOYLAT01", null, "PointInstruction:BOYLAT11", null, &.{}, 0, 0, 0, tb, box, .{}, surf);
    try std.testing.expectEqual(@as(usize, 2), ms.points.items.len);
    try std.testing.expectEqual(@as(i64, 0), findProp(ms.points.items[0].properties, "pts").?.int);
    try std.testing.expectEqualStrings("BOYLAT01", findProp(ms.points.items[0].properties, "symbol_name").?.string);
    try std.testing.expectEqual(@as(i64, 1), findProp(ms.points.items[1].properties, "pts").?.int);
    try std.testing.expectEqualStrings("BOYLAT11", findProp(ms.points.items[1].properties, "symbol_name").?.string);
    // Boundary axis untouched on a point: no `bnd` tag.
    try std.testing.expectEqual(@as(?mvt.Value, null), findProp(ms.points.items[0].properties, "bnd"));
}

test "a data-quality zone has its depth range in the tile" {
    const quality = s57.Feature{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 308, .attrs = &.{.{ .code = s57.ATTR_DRVAL2, .value = "10" }} };
    const r = zoneRange("M_QUAL", quality).?;
    try std.testing.expect(r.lo == -std.math.inf(f64) and r.hi == 10);
    try std.testing.expect(zoneRange("DEPARE", quality) == null);
    try std.testing.expect(zoneRange("M_QUAL", .{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 308 }) == null);

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var props = std.ArrayList(mvt.Prop).empty;
    try appendMeta(arena.allocator(), &props, .{ .display_priority = 12, .zone = r });
    try std.testing.expectEqual(@as(f64, 10), findProp(props.items, "zone_hi").?.double);
    try std.testing.expectEqual(@as(?mvt.Value, null), findProp(props.items, "zone_lo"));
}

test "a line on some edges of a feature is on those edges alone" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // Three edges from west to east. Two of three have a low accuracy, so a
    // line on the whole feature is dashed.
    var vectors: [3]s57.VectorRecord = undefined;
    var cell = s57.Cell{
        .params = .{},
        .vectors = &vectors,
        .features = &.{},
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(gpa),
        .edges = std.AutoHashMap(u32, usize).init(gpa),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(gpa),
        .arena = std.heap.ArenaAllocator.init(gpa),
    };
    defer cell.deinit();
    var refs: [3]s57.SpatialRef = undefined;
    for (0..4) |i| try cell.nodes.put((@as(u64, s57.RCNM_VC) << 32) | (i + 1), s57.LonLat.init(-90 + 45 * @as(f64, @floatFromInt(i)), 0));
    for (0..3) |i| {
        const n: u32 = @intCast(i);
        vectors[i] = .{ .rcnm = s57.RCNM_VE, .rcid = n + 7, .points = &.{}, .soundings = &.{}, .begin_node = n + 1, .end_node = n + 2, .quapos = if (i == 1) 1 else 4 };
        try cell.edges.put(n + 7, i);
        refs[i] = .{ .name = .{ .rcnm = s57.RCNM_VE, .rcid = n + 7 }, .ornt = 1 };
    }
    const f = s57.Feature{ .rcnm = 100, .rcid = 1, .prim = 2, .objl = 30, .refs = &refs };
    var ms = TileSurface.init(a, .mvt);
    const box = tile.Box.default(tile.EXTENT, tile.BUFFER);
    const tb = [4]f64{ -180, -80, 180, 80 };
    try processFeatureInstr(a, cell, f, 0, null, null, "SpatialReference:7#E;LineStyle:_simple_,5.4,1,CHBLK;LineInstruction:_simple_;ClearGeometry;" ++
        "SpatialReference:8#E;LineStyle:_simple_,,1,CSTLN;LineInstruction:_simple_;ClearGeometry;" ++
        "SpatialReference:9#E;LineStyle:_simple_,5.4,1,CHBLK;LineInstruction:_simple_;ClearGeometry", null, null, null, &.{}, 0, 0, 0, tb, box, .{}, ms.asSurface());
    const Want = struct { color: []const u8, dash: []const u8, from: i32, to: i32 };
    const want = [_]Want{
        .{ .color = "CHBLK", .dash = "dashed", .from = 1024, .to = 1536 },
        .{ .color = "CHBLK", .dash = "dashed", .from = 2048, .to = 2560 },
        .{ .color = "CSTLN", .dash = "solid", .from = 1536, .to = 2048 },
    };
    try std.testing.expectEqual(want.len, ms.lines.items.len);
    for (want, ms.lines.items) |w, l| {
        try std.testing.expectEqualStrings(w.color, findProp(l.properties, "color_token").?.string);
        try std.testing.expectEqualStrings(w.dash, findProp(l.properties, "dash").?.string);
        try std.testing.expectEqual(@as(usize, 1), l.parts.len);
        try std.testing.expectEqual(w.from, l.parts[0][0].x);
        try std.testing.expectEqual(w.to, l.parts[0][l.parts[0].len - 1].x);
    }
}

test "processFeatureInstr tags bnd 1/0 when an area's plain boundary differs" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &.{},
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(gpa),
        .edges = std.AutoHashMap(u32, usize).init(gpa),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(gpa),
        .arena = std.heap.ArenaAllocator.init(gpa),
    };
    defer cell.deinit();
    // A square ring, pre-assembled below so processFeatureInstr skips edge resolution.
    const ring = [_]s57.LonLat{
        s57.LonLat.init(-0.5, -0.5), s57.LonLat.init(0.5, -0.5),
        s57.LonLat.init(0.5, 0.5),   s57.LonLat.init(-0.5, 0.5),
        s57.LonLat.init(-0.5, -0.5),
    };

    var ms = TileSurface.init(a, .mvt);
    const surf = ms.asSurface();
    const tb = [4]f64{ -1, -1, 1, 1 };
    const box = tile.Box.default(tile.EXTENT, tile.BUFFER);

    // Pre-assembled geometry for one area feature (bypasses edge resolution).
    const part = try a.dupe(s57.LonLat, &ring);
    const parts = try a.alloc([]s57.LonLat, 1);
    parts[0] = part;
    const geo_one = try a.alloc(?[][]s57.LonLat, 1);
    geo_one[0] = parts;

    const f = s57.Feature{ .rcnm = 0, .rcid = 1, .prim = 3, .objl = 42 };
    // Symbolized boundary draws a complex line; plain draws a simple stroke.
    const symbolized = "ColorFill:DEPMS;LineStyle:CTNARE51,,1,CHMGD;LineInstruction:CTNARE51";
    const plain = "ColorFill:DEPMS;LineStyle:_simple_,,1,CHMGD;LineInstruction:_simple_";
    try processFeatureInstr(a, cell, f, 0, geo_one, null, symbolized, plain, null, null, &.{}, 0, 0, 0, tb, box, .{}, surf);
    // Both passes emit the fill: one tagged bnd=1 (symbolized), one bnd=0 (plain).
    try std.testing.expectEqual(@as(usize, 2), ms.areas.items.len);
    try std.testing.expectEqual(@as(i64, 1), findProp(ms.areas.items[0].properties, "bnd").?.int);
    try std.testing.expectEqual(@as(i64, 0), findProp(ms.areas.items[1].properties, "bnd").?.int);
    // Symbolized + plain boundary line, each tagged with its pass's bnd.
    try std.testing.expectEqual(@as(usize, 2), ms.lines.items.len);
    try std.testing.expectEqual(@as(i64, 1), findProp(ms.lines.items[0].properties, "bnd").?.int);
    try std.testing.expectEqual(@as(i64, 0), findProp(ms.lines.items[1].properties, "bnd").?.int);

    // Each item has the priority of its own section: a name (24) does not lift
    // the fill (3) of its area over the objects on the area.
    ms.areas.clearRetainingCapacity();
    ms.lines.clearRetainingCapacity();
    const named = "DrawingPriority:3;ColorFill:LANDA;DrawingPriority:12;DisplayPlane:OverRadar;LineStyle:_simple_,,1,CSTLN;LineInstruction:_simple_;" ++
        "DrawingPriority:24;DisplayPlane:UnderRadar;TextInstruction:Big Island";
    try processFeatureInstr(a, cell, f, 0, geo_one, null, named, null, null, null, &.{}, 0, 0, 0, tb, box, .{}, surf);
    try std.testing.expectEqual(@as(i64, 3), findProp(ms.areas.items[0].properties, "display_priority").?.int);
    try std.testing.expectEqual(@as(i64, 12), findProp(ms.lines.items[0].properties, "display_priority").?.int);
    try std.testing.expectEqual(@as(i64, 1), findProp(ms.lines.items[0].properties, "display_plane").?.int);
    try std.testing.expectEqual(@as(i64, 24), findProp(ms.texts.items[0].properties, "display_priority").?.int);
}

test "detailAt: generalize only BELOW the chart's own band window" {
    const t = std.testing;
    // A general-band chart (1:1,200,000) opens its window at z7.
    try t.expectEqual(@as(u8, 7), subBandFloor(1_200_000));
    try t.expectEqual(tile.Detail.fill_down, detailAt(0, 1_200_000));
    try t.expectEqual(tile.Detail.fill_down, detailAt(6, 1_200_000));
    try t.expectEqual(tile.Detail.native, detailAt(7, 1_200_000)); // the floor is native
    try t.expectEqual(tile.Detail.native, detailAt(9, 1_200_000));
    try t.expectEqual(tile.Detail.native, detailAt(14, 1_200_000)); // and so is overzoom
    // A harbour chart (1:20,000) opens at z13, so its whole low-zoom fill generalizes.
    try t.expectEqual(@as(u8, 13), subBandFloor(20_000));
    try t.expectEqual(tile.Detail.fill_down, detailAt(12, 20_000));
    try t.expectEqual(tile.Detail.native, detailAt(13, 20_000));
    // An overview chart's window starts at z0: it has no fill-down zooms at all,
    // so nothing it bakes is ever generalized.
    try t.expectEqual(@as(u8, 0), subBandFloor(3_000_000));
    try t.expectEqual(tile.Detail.native, detailAt(0, 3_000_000));
    try t.expectEqual(tile.Detail.native, detailAt(4, 3_000_000));
}

test "fill-down drops a sub-pixel ring; the band window keeps it, byte for byte" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var cell = s57.Cell{
        .params = .{ .cscl = 1_200_000 }, // general band: window opens at z7
        .vectors = &.{},
        .features = &.{},
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(gpa),
        .edges = std.AutoHashMap(u32, usize).init(gpa),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(gpa),
        .arena = std.heap.ArenaAllocator.init(gpa),
    };
    defer cell.deinit();

    // Two depth areas over the same spot: a 1-degree square (huge at any zoom) and
    // a 0.01-degree speck. At z7 the speck is ~14 extent units on a side — over the
    // 2 display px^2 floor; at z6 it is half that, a quarter of the area, under it.
    const square = struct {
        fn at(alloc: Allocator, lon: f64, lat: f64, side: f64) ![]s57.LonLat {
            return alloc.dupe(s57.LonLat, &[_]s57.LonLat{
                s57.LonLat.init(lon, lat),               s57.LonLat.init(lon + side, lat),
                s57.LonLat.init(lon + side, lat + side), s57.LonLat.init(lon, lat + side),
                s57.LonLat.init(lon, lat),
            });
        }
    }.at;
    const geo = try a.alloc(?[][]s57.LonLat, 2);
    for ([_]f64{ 1.0, 0.01 }, 0..) |side, i| {
        const parts = try a.alloc([]s57.LonLat, 1);
        parts[0] = try square(a, 0.02, 0.02, side);
        geo[i] = parts;
    }
    const feats = [_]s57.Feature{
        .{ .rcnm = 100, .rcid = 1, .prim = 3, .objl = 42 },
        .{ .rcnm = 100, .rcid = 2, .prim = 3, .objl = 42 },
    };
    cell.features = &feats;
    const streams = [_]?[]const u8{ "ColorFill:DEPVS", "ColorFill:DEPVS" };

    const areaCount = struct {
        fn f(alloc: Allocator, bytes: []const u8) !usize {
            var n: usize = 0;
            for (try mvt.decode(alloc, bytes)) |layer| {
                if (!std.mem.eql(u8, layer.name, "areas")) continue;
                n += layer.features.len;
            }
            return n;
        }
    }.f;

    const one = [_]CellRef{.{ .cell = &cell, .portrayal = &streams, .geo = geo }};
    // z7/64/63 and z6/32/31 both contain 0.02 N, 0.02 E.
    const native = try encodeTile(a, a, &one, 7, 64, 63, .mvt, true);
    const filled = try encodeTile(a, a, &one, 6, 32, 31, .mvt, true);
    try std.testing.expectEqual(@as(usize, 2), try areaCount(a, native)); // both kept
    try std.testing.expectEqual(@as(usize, 1), try areaCount(a, filled)); // speck culled

    // The native tile is bit-stable: re-encoding it byte-for-byte reproduces it, and
    // — the scope guarantee — so does encoding it as an OVERVIEW chart, for which
    // the very same z6 tile is inside the band window. Generalization is reachable
    // only below a chart's own window; nothing at or above it moves.
    try std.testing.expectEqualSlices(u8, native, try encodeTile(a, a, &one, 7, 64, 63, .mvt, true));
    cell.params.cscl = 3_000_000; // overview: window opens at z0
    try std.testing.expectEqualSlices(u8, native, try encodeTile(a, a, &one, 7, 64, 63, .mvt, true));
    const overview_z6 = try encodeTile(a, a, &one, 6, 32, 31, .mvt, true);
    try std.testing.expectEqual(@as(usize, 2), try areaCount(a, overview_z6));
    try std.testing.expect(overview_z6.len != filled.len);
}

test "a tile is the same when each object uses the memory of the one before it" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = s57.Cell{
        .params = .{ .cscl = 12_000 },
        .vectors = &.{},
        .features = &.{},
        .nodes = .init(gpa),
        .edges = .init(gpa),
        .sounding_vecs = .init(gpa),
        .arena = .init(gpa),
    };
    defer cell.deinit();

    // Areas and lines on different ground, so that a line that the surface did not
    // copy has the points of a later object.
    var feats: [12]s57.Feature = undefined;
    var streams: [12]?[]const u8 = undefined;
    const geo = try a.alloc(?[][]s57.LonLat, feats.len);
    for (&feats, &streams, geo, 0..) |*f, *stream, *g, i| {
        const area = i % 3 != 2;
        f.* = .{ .rcnm = 100, .rcid = @intCast(i + 1), .prim = if (area) 3 else 2, .objl = 42 };
        stream.* = switch (i % 3) {
            0 => "ColorFill:DEPVS;LineStyle:_simple_,,0.32,DEPSC;LineInstruction:_simple_",
            1 => "ColorFill:DEPMD;AreaFillReference:MARSHES1",
            else => "LineStyle:_simple_,,0.64,CHBLK;LineInstruction:_simple_",
        };
        const at = 0.02 + 0.05 * @as(f64, @floatFromInt(i));
        const part = try a.dupe(s57.LonLat, &.{ .init(at, at), .init(at + 0.04, at), .init(at + 0.04, at + 0.03), .init(at, at + 0.03), .init(at, at) });
        g.* = try a.dupe([]s57.LonLat, &.{part});
    }
    cell.features = &feats;
    const one = [_]CellRef{.{ .cell = &cell, .portrayal = &streams, .geo = geo }};
    const want = try encodeTile(a, a, &one, 8, 128, 127, .mvt, true);
    var layers: usize = 0;
    for (try mvt.decode(a, want)) |layer| layers += @intFromBool(layer.features.len >= 4);
    try std.testing.expectEqual(3, layers); // areas, patterns, and lines

    var lines = std.heap.ArenaAllocator.init(gpa);
    defer lines.deinit();
    for (0..2) |_| try std.testing.expectEqualSlices(u8, want, try encodeTileWith(&lines, a, a, &one, 8, 128, 127, .mvt, true));
}

test "generate a tile from a cell is well-formed MVT" {
    // Smoke test with an empty cell (no features) -> empty output.
    const gpa = std.testing.allocator;
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &.{},
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(gpa),
        .edges = std.AutoHashMap(u32, usize).init(gpa),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(gpa),
        .arena = std.heap.ArenaAllocator.init(gpa),
    };
    defer cell.deinit();
    const one = [_]CellRef{.{ .cell = &cell, .portrayal = null }};
    var tile_arena = std.heap.ArenaAllocator.init(gpa);
    defer tile_arena.deinit();
    const out = try encodeTile(tile_arena.allocator(), gpa, &one, 14, 4711, 6262, .mvt, true);
    defer gpa.free(out);
    try std.testing.expectEqual(@as(usize, 0), out.len);
}

test "QUASOU=5 no-bottom sounding draws the low-accuracy ring (S-65 DepthNoBottomFound)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // A SOUNDG feature with QUASOU=5 is the S-65 DepthNoBottomFound case: it must draw
    // the SNDFRM04 low-accuracy ring (and, like every sounding here, no NavHazard).
    const attrs = [_]s57.Attr{.{ .code = s57.ATTR_QUASOU, .value = "5" }};
    const f = s57.Feature{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 129, .attrs = &attrs };
    const q = soundingQualityFlags(f);
    try std.testing.expect(q.low_acc);
    try std.testing.expect(!q.swept);
    // The deep (SOUNDG) glyph leads with the C2 ring; the shallow (SOUNDS) glyph with C3.
    try std.testing.expect(std.mem.startsWith(u8, try sndfrmSyms(a, "SOUNDG", 20.0, q.swept, q.low_acc, false), "SOUNDGC2"));
    try std.testing.expect(std.mem.startsWith(u8, try sndfrmSyms(a, "SOUNDS", 4.0, q.swept, q.low_acc, false), "SOUNDSC3"));

    // A normal surveyed sounding (QUASOU=1) gets no ring: the glyph starts with a digit.
    const attrs_ok = [_]s57.Attr{.{ .code = s57.ATTR_QUASOU, .value = "1" }};
    const f_ok = s57.Feature{ .rcnm = 100, .rcid = 2, .prim = 1, .objl = 129, .attrs = &attrs_ok };
    const q_ok = soundingQualityFlags(f_ok);
    try std.testing.expect(!q_ok.low_acc);
    try std.testing.expect(std.mem.startsWith(u8, try sndfrmSyms(a, "SOUNDG", 20.0, q_ok.swept, q_ok.low_acc, false), "SOUNDG"));
    try std.testing.expect(!std.mem.startsWith(u8, try sndfrmSyms(a, "SOUNDG", 20.0, q_ok.swept, q_ok.low_acc, false), "SOUNDGC2"));
}

test "a sounding that was swept by a diver or a wire has the bar below it" {
    // 4 and 6 are of S-57. S-101 has 18 in the place of 6 (S-65 §2.2.3.5).
    for ([_]struct { []const u8, bool }{ .{ "4", true }, .{ "6", true }, .{ "3,6", true }, .{ "18", true }, .{ "3", false }, .{ "1", false } }) |c| {
        const f = s57.Feature{ .rcnm = 100, .rcid = 1, .prim = 1, .objl = 129, .attrs = &.{.{ .code = s57.ATTR_TECSOU, .value = c[0] }} };
        try std.testing.expectEqual(c[1], soundingQualityFlags(f).swept);
    }
}

test "DANGER01/02 on a VALSOU danger normalizes + tags danger_depth/sym_deep for the live safety-contour swap" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();

    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &.{},
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(gpa),
        .edges = std.AutoHashMap(u32, usize).init(gpa),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(gpa),
        .arena = std.heap.ArenaAllocator.init(gpa),
    };
    defer cell.deinit();
    try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(0, 0));

    var ms = TileSurface.init(a, .mvt);
    const surf = ms.asSurface();
    const tb = [4]f64{ -1, -1, 1, 1 };
    const box = tile.Box.default(tile.EXTENT, tile.BUFFER);

    // A WRECKS point with VALSOU whose rule emitted the bake-time DANGER02 pick:
    // normalized to DANGER01 + danger_depth/sym_deep so the client swaps live.
    const f_wreck = s57.Feature{
        .rcnm = 0,
        .rcid = 1,
        .prim = 1,
        .objl = 159,
        .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }},
        .attrs = &.{.{ .code = s57.ATTR_VALSOU, .value = "15.1" }},
    };
    try processFeatureInstr(a, cell, f_wreck, 0, null, null, "DrawingPriority:12;PointInstruction:DANGER02", null, null, null, &.{}, 0, 0, 0, tb, box, .{}, surf);
    try std.testing.expectEqual(@as(usize, 1), ms.points.items.len);
    try std.testing.expectEqualStrings("DANGER01", findProp(ms.points.items[0].properties, "symbol_name").?.string);
    try std.testing.expectEqual(@as(f64, 15.1), findProp(ms.points.items[0].properties, "danger_depth").?.double);
    try std.testing.expectEqualStrings("DANGER02", findProp(ms.points.items[0].properties, "sym_deep").?.string);

    // No VALSOU -> the baked symbol passes through untagged (nothing to swap on).
    const f_nodep = s57.Feature{
        .rcnm = 0,
        .rcid = 2,
        .prim = 1,
        .objl = 159,
        .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }},
    };
    try processFeatureInstr(a, cell, f_nodep, 0, null, null, "PointInstruction:DANGER01", null, null, null, &.{}, 0, 0, 0, tb, box, .{}, surf);
    try std.testing.expectEqual(@as(usize, 2), ms.points.items.len);
    try std.testing.expectEqualStrings("DANGER01", findProp(ms.points.items[1].properties, "symbol_name").?.string);
    try std.testing.expectEqual(@as(?mvt.Value, null), findProp(ms.points.items[1].properties, "danger_depth"));

    // A non-danger class (BOYLAT) never gets tagged even with VALSOU present.
    const f_buoy = s57.Feature{
        .rcnm = 0,
        .rcid = 3,
        .prim = 1,
        .objl = 14,
        .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }},
        .attrs = &.{.{ .code = s57.ATTR_VALSOU, .value = "4" }},
    };
    try processFeatureInstr(a, cell, f_buoy, 0, null, null, "PointInstruction:DANGER01", null, null, null, &.{}, 0, 0, 0, tb, box, .{}, surf);
    try std.testing.expectEqual(@as(usize, 3), ms.points.items.len);
    try std.testing.expectEqual(@as(?mvt.Value, null), findProp(ms.points.items[2].properties, "sym_deep"));
}

test {
    _ = bake_enc;
    _ = symins;
    _ = lightreach;
    _ = linestyle;
    _ = areasigns;
    _ = replay;
}

test "the numbers of sign_fit are those of the pictures and of the style" {
    try std.testing.expectEqual(render.sndfrm.PX_PER_MM, sign_fit.PX_PER_MM);
    try std.testing.expectApproxEqRel(render.resolve.Scale.at(0, 0).denom, 2 * sign_fit.WORLD, 1e-12);
    for ([_]i64{ 1, 22500, 90000, 1 << 40 }) |n| {
        const z: f32 = @floatCast(style.scaminDisplayZoom(@floatFromInt(n), 48));
        try std.testing.expectApproxEqAbs(z, sign_fit.zoomOf(n, 48), 1e-6);
    }
}

test "endScene v3: ls_style lines split into per-style source-layers" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ms = TileSurface.init(a, .mvt);
    const mk = struct {
        fn line(al: Allocator, props: []const mvt.Prop) !mvt.Feature {
            const parts = try al.alloc([]const mvt.Point, 1);
            const pts = try al.alloc(mvt.Point, 2);
            pts[0] = .{ .x = 0, .y = 0 };
            pts[1] = .{ .x = 100, .y = 100 };
            parts[0] = pts;
            return .{ .geom_type = .linestring, .parts = parts, .properties = props };
        }
    };
    try ms.lines.append(a, try mk.line(a, &.{.{ .key = "class", .value = .{ .string = "DEPCNT" } }}));
    try ms.lines.append(a, try mk.line(a, &.{ .{ .key = "class", .value = .{ .string = "CBLSUB" } }, .{ .key = "ls_style", .value = .{ .string = "CBLSUB06" } } }));
    try ms.lines.append(a, try mk.line(a, &.{ .{ .key = "class", .value = .{ .string = "ACHARE" } }, .{ .key = "ls_style", .value = .{ .string = "ACHARE51" } } }));
    const bytes = try TileSurface.endScene(&ms, a);
    const layers = try mvt.decode(a, bytes);
    var names = std.ArrayList([]const u8).empty;
    for (layers) |l| try names.append(a, l.name);
    // One base lines layer (the undecorated contour) + one layer per ls style.
    var have_lines = false;
    var have_cbl = false;
    var have_ach = false;
    for (layers) |l| {
        if (std.mem.eql(u8, l.name, "lines")) {
            have_lines = true;
            try std.testing.expectEqual(@as(usize, 1), l.features.len);
        }
        if (std.mem.eql(u8, l.name, "lines-ls-CBLSUB06")) have_cbl = true;
        if (std.mem.eql(u8, l.name, "lines-ls-ACHARE51")) have_ach = true;
    }
    try std.testing.expect(have_lines and have_cbl and have_ach);
}

test "a tile that is composed two times keeps the dates of each object" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Dates = struct { start: []const u8 = "", end: []const u8 = "", yearly: i64 };
    const cases = [_]Dates{
        .{ .start = "0301", .end = "1201", .yearly = 1 },
        // A season over New Year
        .{ .start = "1101", .end = "0301", .yearly = 1 },
        .{ .start = "0401", .yearly = 1 },
        .{ .end = "1031", .yearly = 1 },
        .{ .start = "20270401", .end = "20271031", .yearly = 0 },
        .{ .start = "20270401", .yearly = 0 },
        .{ .end = "20271031", .yearly = 0 },
    };
    var points: [cases.len]mvt.DecodedFeature = undefined;
    var place = [_]mvt.Point{.{ .x = 2000, .y = 2000 }};
    var parts = [_][]mvt.Point{&place};
    for (cases, &points) |c, *f| {
        var props = std.ArrayList(mvt.Prop).empty;
        try props.append(a, .{ .key = "class", .value = .{ .string = "BOYLAT" } });
        try props.append(a, .{ .key = "symbol_name", .value = .{ .string = "BOYLAT13" } });
        try props.append(a, .{ .key = "date_recurring", .value = .{ .int = c.yearly } });
        if (c.start.len > 0) try props.append(a, .{ .key = "date_start", .value = .{ .string = c.start } });
        if (c.end.len > 0) try props.append(a, .{ .key = "date_end", .value = .{ .string = c.end } });
        f.* = .{ .geom_type = .point, .parts = &parts, .properties = props.items };
    }
    var layers: []const mvt.DecodedLayer = &.{.{ .name = "point_symbols", .extent = tile.EXTENT, .features = &points }};
    for (0..2) |_| {
        layers = try @import("tiles").mlt.decode(a, try walkTile(a, a, layers, .mlt, 14, 4711, 6263, 512));
        try std.testing.expectEqual(1, layers.len);
        try std.testing.expectEqual(cases.len, layers[0].features.len);
        for (cases, layers[0].features) |c, f| {
            var got = Dates{ .yearly = -1 };
            for (f.properties) |p| {
                if (std.mem.eql(u8, p.key, "date_recurring")) got.yearly = p.value.int;
                if (std.mem.eql(u8, p.key, "date_start")) got.start = p.value.string;
                if (std.mem.eql(u8, p.key, "date_end")) got.end = p.value.string;
            }
            try std.testing.expectEqual(c.yearly, got.yearly);
            try std.testing.expectEqualStrings(c.start, got.start);
            try std.testing.expectEqualStrings(c.end, got.end);
        }
    }
}

test "walkTile keeps the display zooms of SCAMIN and of the warning lines at the latitude of the tile" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var props = [_]mvt.Prop{
        .{ .key = "class", .value = .{ .string = "BOYLAT" } },
        .{ .key = "symbol_name", .value = .{ .string = "BOYLAT13" } },
        .{ .key = "scamin", .value = .{ .int = 45000 } },
    };
    var place = [_]mvt.Point{.{ .x = 2000, .y = 2000 }};
    var parts = [_][]mvt.Point{&place};
    var points = [_]mvt.DecodedFeature{.{ .geom_type = .point, .parts = &parts, .properties = &props }};
    // The warning lines of a chart of 1:45,000 begin at two times its scale.
    var warning = [_]mvt.Prop{
        .{ .key = "class", .value = .{ .string = "M_COVR" } },
        .{ .key = "pattern_name", .value = .{ .string = "OVERSC01" } },
        .{ .key = "oscl", .value = .{ .int = 22500 } },
    };
    var square = [_]mvt.Point{ .{ .x = 0, .y = 0 }, .{ .x = 4096, .y = 0 }, .{ .x = 4096, .y = 4096 }, .{ .x = 0, .y = 4096 } };
    var rings = [_][]mvt.Point{&square};
    var areas = [_]mvt.DecodedFeature{.{ .geom_type = .polygon, .parts = &rings, .properties = &warning }};
    const layers = [_]mvt.DecodedLayer{
        .{ .name = "point_symbols", .extent = tile.EXTENT, .features = &points },
        .{ .name = "area_patterns", .extent = tile.EXTENT, .features = &areas },
    };

    // Row 4757 of zoom 14 is at 60° N, and row 11626 is at 60° S. There a tile
    // shows the ground at twice the scale of the equator, so the object and
    // the lines show one zoom earlier.
    const z: u8 = 14;
    for ([_]struct { y: u32, lat: f64 }{ .{ .y = 4757, .lat = 60 }, .{ .y = 11626, .lat = -60 } }) |c| {
        const tb = tile.tileBoundsLonLat(z, 8192, c.y);
        const lat = (tb[1] + tb[3]) * 0.5;
        try std.testing.expectApproxEqAbs(c.lat, lat, 0.05);

        const bytes = try walkTile(a, a, &layers, .mlt, z, 8192, c.y, 512);
        var seen: struct { vz: bool = false, oz: bool = false } = .{};
        for (try @import("tiles").mlt.decode(a, bytes)) |l| for (l.features) |f| {
            if (propNum(f.properties, "oz")) |oz| {
                try std.testing.expectApproxEqAbs(style.scaminDisplayZoom(22500, lat), oz, 1e-4);
                try std.testing.expectApproxEqAbs(style.scaminDisplayZoom(22500, 0) - 1, oz, 0.01);
                try std.testing.expect(propNum(f.properties, "vz") == null and propNum(f.properties, "scamin") == null);
                seen.oz = true;
            }
            const vz = propNum(f.properties, "vz") orelse continue;
            try std.testing.expectApproxEqAbs(style.scaminDisplayZoom(45000, lat), vz, 1e-4);
            try std.testing.expectApproxEqAbs(style.scaminDisplayZoom(45000, 0) - 1, vz, 0.01);
            seen.vz = true;
        };
        try std.testing.expect(seen.vz and seen.oz);
    }
}

test "augmentV3: vz/ep/lt/mq/lsk precomputes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const findP = struct {
        fn f(props: []const mvt.Prop, key: []const u8) ?mvt.Value {
            return propValue(props, key);
        }
    }.f;

    // A SCAMIN'd point at the equator: vz must equal the style's display zoom.
    var pts = [_]mvt.Feature{.{ .geom_type = .point, .parts = &.{}, .properties = &.{
        .{ .key = "scamin", .value = .{ .int = 45000 } },
        .{ .key = "class", .value = .{ .string = "LIGHTS" } },
        .{ .key = "display_priority", .value = .{ .int = 24 } },
    } }};
    try augmentV3(a, &pts, .point, 0);
    const style_mod = @import("style");
    const want_vz: f32 = @floatCast(style_mod.scaminDisplayZoom(45000, 0));
    try std.testing.expectEqual(want_vz, findP(pts[0].properties, "vz").?.float);
    try std.testing.expectEqual(@as(i64, 1), findP(pts[0].properties, "lt").?.int);
    try std.testing.expectEqual(@as(i64, 24), findP(pts[0].properties, "ep").?.int);

    // A danger class folds to the ep 19 deviation.
    var dgr = [_]mvt.Feature{.{ .geom_type = .point, .parts = &.{}, .properties = &.{
        .{ .key = "class", .value = .{ .string = "WRECKS" } },
        .{ .key = "symbol_name", .value = .{ .string = "ISODGR01" } },
        .{ .key = "display_priority", .value = .{ .int = 12 } },
    } }};
    try augmentV3(a, &dgr, .point, 0);
    try std.testing.expectEqual(@as(i64, 19), findP(dgr[0].properties, "ep").?.int);
    try std.testing.expectEqual(@as(?mvt.Value, null), findP(dgr[0].properties, "lt"));

    // A sign that fits from a scale has its zoom by itself.
    var signs = [_]mvt.Feature{.{ .geom_type = .point, .parts = &.{}, .properties = &.{
        .{ .key = "fit_scale", .value = .{ .int = 45000 } },
        .{ .key = "fit_scale_turned", .value = .{ .int = 22500 } },
    } }};
    try augmentV3(a, &signs, .point, 0);
    try std.testing.expectEqual(want_vz, findP(signs[0].properties, "fz").?.float);
    try std.testing.expectApproxEqAbs(want_vz + 1, findP(signs[0].properties, "fzt").?.float, 1e-4);
    try std.testing.expectEqual(@as(?mvt.Value, null), findP(signs[0].properties, "vz"));

    // A line: lsk = priority*1000 - width; M_QUAL carries mq.
    var lns = [_]mvt.Feature{.{ .geom_type = .linestring, .parts = &.{}, .properties = &.{
        .{ .key = "class", .value = .{ .string = "M_QUAL" } },
        .{ .key = "display_priority", .value = .{ .int = 3 } },
        .{ .key = "width_px", .value = .{ .double = 2.0 } },
    } }};
    try augmentV3(a, &lns, .line, 0);
    try std.testing.expectEqual(@as(i64, 2998), findP(lns[0].properties, "lsk").?.int);
    try std.testing.expectEqual(@as(i64, 1), findP(lns[0].properties, "mq").?.int);

    // An S-101 chart names the same feature QualityOfBathymetricData, and the
    // overlay gate reads mq rather than the class.
    var s101 = [_]mvt.Feature{.{ .geom_type = .polygon, .parts = &.{}, .properties = &.{
        .{ .key = "class", .value = .{ .string = "QualityOfBathymetricData" } },
    } }};
    try augmentV3(a, &s101, .area, 0);
    try std.testing.expectEqual(@as(i64, 1), findP(s101[0].properties, "mq").?.int);

    var other = [_]mvt.Feature{.{ .geom_type = .polygon, .parts = &.{}, .properties = &.{
        .{ .key = "class", .value = .{ .string = "QualityOfSurvey" } },
    } }};
    try augmentV3(a, &other, .area, 0);
    try std.testing.expectEqual(@as(?mvt.Value, null), findP(other[0].properties, "mq"));
}

test "a tile has the readable text of a label, and the text of the rule when it differs" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = s57.Cell{ .params = .{}, .vectors = &.{}, .features = &.{}, .nodes = .init(a), .edges = .init(a), .sounding_vecs = .init(a), .arena = std.heap.ArenaAllocator.init(a) };
    try cell.nodes.put((@as(u64, s57.RCNM_VI) << 32) | 1, s57.LonLat.init(0, 0));
    const tb = [4]f64{ -1, -1, 1, 1 };
    const box = tile.Box.default(tile.EXTENT, tile.BUFFER);
    const national = [_]LangStream{.{ .lang = "und", .stream = "TextInstruction:by Sechs" }};
    const cases = [_]struct { objl: u16, rule: []const u8, text: []const u8, official: ?[]const u8 }{
        .{ .objl = 17, .rule = "by Six", .text = "Six", .official = "by Six" }, // BOYLAT
        .{ .objl = 121, .rule = "S M", .text = "sand mud", .official = "S M" }, // SBDARE
        .{ .objl = 75, .rule = "F W 5M", .text = "F W 5M", .official = null }, // LIGHTS
    };
    for (cases) |c| {
        errdefer std.debug.print("{s}\n", .{c.rule});
        var ms = TileSurface.init(a, .mvt);
        const f = s57.Feature{ .rcnm = 0, .rcid = 1, .prim = 1, .objl = c.objl, .refs = &.{.{ .name = .{ .rcnm = s57.RCNM_VI, .rcid = 1 }, .ornt = 255 }} };
        const stream = try std.fmt.allocPrint(a, "TextInstruction:{s}", .{c.rule});
        try processFeatureInstr(a, cell, f, 0, null, null, stream, null, null, null, &national, 0, 0, 0, tb, box, .{}, ms.asSurface());
        const props = ms.texts.items[0].properties;
        try std.testing.expectEqualStrings(c.text, findProp(props, "text").?.string);
        const official = findProp(props, "text_official");
        if (c.official) |want| try std.testing.expectEqualStrings(want, official.?.string) else try std.testing.expectEqual(null, official);
        try std.testing.expectEqualStrings("Sechs", findProp(props, "text_und").?.string);
        try std.testing.expectEqualStrings("by Sechs", findProp(props, "text_official_und").?.string);
    }
}

test "nationalTexts reports the languages whose pass changed the label" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const zho = [_]instructions.Text{
        .{ .text = "\u{4e0a}\u{6d77}", .color = "CHBLK", .font_size = 10 },
        .{ .text = "Fl G 4s", .color = "CHBLK", .font_size = 10 },
    };
    const fin = [_]instructions.Text{
        .{ .text = "Shanghai", .color = "CHBLK", .font_size = 10 },
        .{ .text = "Fl G 4s", .color = "CHBLK", .font_size = 10 },
    };
    const passes = [_]ParsedLang{ .{ .lang = "zho", .texts = &zho }, .{ .lang = "fin", .texts = &fin } };

    // Instruction 0 differs under zho and matches under fin.
    const alts = try nationalTexts(a, "BUAARE", &passes, 0, "Shanghai");
    try std.testing.expectEqual(@as(usize, 1), alts.len);
    try std.testing.expectEqualStrings("zho", alts[0].lang);
    try std.testing.expectEqualStrings("\u{4e0a}\u{6d77}", alts[0].text);

    // Instruction 1 is the same string in every pass.
    try std.testing.expectEqual(@as(usize, 0), (try nationalTexts(a, "LIGHTS", &passes, 1, "Fl G 4s")).len);
    // A feature no pass covered, and an index past the texts.
    try std.testing.expectEqual(@as(usize, 0), (try nationalTexts(a, "BUAARE", &.{}, 0, "Shanghai")).len);
    try std.testing.expectEqual(@as(usize, 0), (try nationalTexts(a, "BUAARE", &passes, 5, "Shanghai")).len);
}

test "nationalFor prefers the mariner's language and falls back to und" {
    const alts = [_]rs.NationalText{ .{ .lang = "und", .text = "national" }, .{ .lang = "zho", .text = "\u{4e0a}\u{6d77}" } };
    try std.testing.expectEqualStrings("\u{4e0a}\u{6d77}", rs.nationalFor(&alts, "zho").?);
    // S-57 states no language, so any preference reaches its national name.
    try std.testing.expectEqualStrings("national", rs.nationalFor(&alts, "fin").?);
    try std.testing.expect(rs.nationalFor(&alts, "") == null);
    try std.testing.expect(rs.nationalFor(&.{}, "zho") == null);
    const only_zho = [_]rs.NationalText{.{ .lang = "zho", .text = "\u{4e0a}\u{6d77}" }};
    try std.testing.expect(rs.nationalFor(&only_zho, "fin") == null);
}

test "metadataJson states the chart's languages" {
    const a = std.testing.allocator;
    const with = try metadataJson(a, &.{}, &.{ "und", "zho" }, null, null, null, null);
    defer a.free(with);
    try std.testing.expect(std.mem.indexOf(u8, with, "\"languages\":[\"und\",\"zho\"]") != null);

    // A chart naming every feature in English states none, and the key is left
    // out rather than written empty.
    const without = try metadataJson(a, &.{}, &.{}, null, null, null, null);
    defer a.free(without);
    try std.testing.expect(std.mem.indexOf(u8, without, "languages") == null);
}

test "ViewTiles.init is safe for any input" {
    const nan = std.math.nan(f64);
    const inf = std.math.inf(f64);
    for ([_][3]f64{ .{ nan, nan, nan }, .{ inf, -inf, inf }, .{ 1e300, 0, 1e300 }, .{ 0, 0, -1e300 } }) |v| {
        var vt = ViewTiles.init(v[0], v[1], v[2], std.math.maxInt(u32), 0, std.math.nan(f32));
        var n: usize = 0;
        while (vt.next()) |t| : (n += 1) {
            try std.testing.expect(t.x < @as(u64, 1) << @intCast(t.z));
            try std.testing.expect(t.y < @as(u64, 1) << @intCast(t.z));
            if (n > 1 << 16) return error.TooManyTiles;
        }
    }
    // The control: a 256 px view at zoom 0 is the one world tile.
    var vt = ViewTiles.init(0, 0, 0, 256, 256, 256);
    const t = vt.next().?;
    try std.testing.expectEqual(@as(u32, 0), t.x);
    try std.testing.expect(vt.next() == null);
}

test "a NaN, infinite, or huge tile property reads as absent" {
    const cases = [_]struct { v: mvt.Value, int: ?i64, num: ?f64 }{
        .{ .v = .{ .double = std.math.nan(f64) }, .int = null, .num = null },
        .{ .v = .{ .double = std.math.inf(f64) }, .int = null, .num = null },
        .{ .v = .{ .float = -std.math.inf(f32) }, .int = null, .num = null },
        .{ .v = .{ .uint = std.math.maxInt(u64) }, .int = null, .num = 18446744073709551615.0 },
        // Good controls.
        .{ .v = .{ .double = 1e300 }, .int = null, .num = 1e300 },
        .{ .v = .{ .double = -0.0 }, .int = null, .num = -0.0 },
        .{ .v = .{ .int = std.math.maxInt(i64) }, .int = std.math.maxInt(i64), .num = 9223372036854775807.0 },
        .{ .v = .{ .uint = 7 }, .int = 7, .num = 7 },
    };
    for (cases) |c| {
        const props = [_]mvt.Prop{.{ .key = "k", .value = c.v }};
        try std.testing.expectEqual(c.int, propInt(&props, "k"));
        try std.testing.expectEqual(c.num, propNum(&props, "k"));
    }
}

test "a tap on a note area takes only its own visible ground" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var cell = s57.Cell{
        .params = .{},
        .vectors = &.{},
        .features = &.{},
        .nodes = std.AutoHashMap(u64, s57.LonLat).init(a),
        .edges = std.AutoHashMap(u32, usize).init(a),
        .sounding_vecs = std.AutoHashMap(u64, usize).init(a),
        .arena = std.heap.ArenaAllocator.init(a),
    };
    defer cell.deinit();
    const f = s57.Feature{ .rcnm = 100, .rcid = 1, .objl = 306, .prim = 3 };
    const P = s57.LonLat;
    var ring = [_]P{ P.init(-60, 30), P.init(60, 30), P.init(60, -30), P.init(-60, -30), P.init(-60, 30) };
    var parts = [_][]P{&ring};
    const west = [_]mvt.Point{ .{ .x = 0, .y = 0 }, .{ .x = 2048, .y = 0 }, .{ .x = 2048, .y = 4096 }, .{ .x = 0, .y = 4096 } };
    const box = tile.Box.default(tile.EXTENT, tile.BUFFER);

    for ([_]bool{ false, true }) |clip| {
        const opts = CellOpts{ .pick_attrs = false, .cover_clip = if (clip) &.{&west} else null };
        for ([_]f64{ 1850, 2250 }) |x| {
            const expected = !clip or x > 2048;
            const query = @import("render").query.QuerySurface;
            const initial = query{ .qx = x, .qy = 2048, .radius = 10, .scale = .all };
            var live = initial;
            try emitPickArea(a, cell, f, 0, &.{&parts}, null, 0, 0, 0, box, opts, live.asSurface());
            try t.expectEqual(expected, live.hit);
            for ([_]TileFormat{ .mvt, .mlt }) |format| {
                var prepared = TileSurface.init(a, format);
                const target = prepared.asSurface();
                try target.beginScene(0);
                try emitPickArea(a, cell, f, 0, &.{&parts}, null, 0, 0, 0, box, opts, target);
                const bytes = try target.endScene(a);
                const layers = switch (format) {
                    .mvt => try mvt.decode(a, bytes),
                    .mlt => try mlt.decode(a, bytes),
                };
                var read = initial;
                try replayTile(a, read.asSurface(), layers);
                try t.expectEqual(expected, read.hit);
            }
        }
    }
}
