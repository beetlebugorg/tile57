//! Render-engine resolver: turns the S-52 semantics carried by Surface calls
//! into drawable facts for pixel surfaces — color token -> RGB at the scene
//! palette, and the mariner display gates (display category, viewing groups,
//! SCAMIN) evaluated at the scale of the view.
//!
//! Tile surfaces (MVT/MLT) never resolve: they serialize tokens/names verbatim
//! and the MapLibre client resolves live (the color tables + the
//! mariner expressions). The resolver mirrors those exact semantics so the
//! two styling paths can't silently drift; each gate cites the expression it
//! mirrors.

const std = @import("std");
const Allocator = std.mem.Allocator;
const rs = @import("surface.zig");
const mariner = @import("style").mariner;
const displayDenom = @import("style").displayDenom;
const dates = @import("style").dates;

pub const Settings = mariner.Settings;

// ---- colors ---------------------------------------------------------------

/// The three S-52 palettes (S-101 ColorProfiles/colorProfile.xml).
pub const PaletteId = enum(u2) { day, dusk, night };

pub const Rgb = struct { r: u8, g: u8, b: u8 };

/// Token -> RGB for all three palettes, parsed once from colorProfile.xml —
/// the same source style.colorTablesJson serializes for the MapLibre client
/// (parse mirrored from src/style/style.zig; keep in sync). Token keys are
/// slices INTO `xml`, so the xml must outlive the Colors (the embedded
/// catalogue profile is static, so this is free in practice).
pub const Colors = struct {
    maps: [3]std.StringHashMapUnmanaged(Rgb),

    const xml_names = [3][]const u8{ "Day", "Dusk", "Night" };

    pub fn init(a: Allocator, xml: []const u8) !Colors {
        var c = Colors{ .maps = .{ .empty, .empty, .empty } };
        errdefer c.deinit(a);
        for (xml_names, 0..) |name, i| {
            const block = findPalette(xml, name) orelse continue;
            try collectItems(a, block, &c.maps[i]);
        }
        return c;
    }

    pub fn deinit(self: *Colors, a: Allocator) void {
        for (&self.maps) |*m| m.deinit(a);
    }

    /// Resolve a color token (e.g. "DEPMS") at a palette; null for an unknown
    /// token — the caller decides the fallback (the style uses magenta #ff00ff
    /// to make unmapped tokens visible; a pixel surface should do the same).
    pub fn get(self: *const Colors, palette: PaletteId, token: []const u8) ?Rgb {
        return self.maps[@backingInt(palette)].get(token);
    }
};

/// The color token of the number on a depth contour. The catalogue draws these
/// numbers (SAFCON) in SNDG2. By day tile57 uses the gray of the contour itself,
/// so that a contour number is not taken for a bold sounding.
pub fn contourNumber(palette: PaletteId) []const u8 {
    return if (palette == .day) "CHGRD" else "SNDG2";
}

test "contourNumber: a color of the palette, and no other" {
    try std.testing.expectEqualStrings("CHGRD", contourNumber(.day));
    try std.testing.expectEqualStrings("SNDG2", contourNumber(.dusk));
    try std.testing.expectEqualStrings("SNDG2", contourNumber(.night));
}

// Read the decimal byte inside the first <tag>NNN</tag> within `s` — the
// <red>/<green>/<blue> children of an <item>'s <srgb> block (unambiguous: the
// sibling <cie> block carries <x>/<y>/<L>). Mirrors style.zig tagByte.
fn tagByte(s: []const u8, comptime tag: []const u8) ?u8 {
    const open = "<" ++ tag ++ ">";
    const i = std.mem.indexOf(u8, s, open) orelse return null;
    const rest = s[i + open.len ..];
    const close = std.mem.indexOfScalar(u8, rest, '<') orelse return null;
    const num = std.mem.trim(u8, rest[0..close], " \t\r\n");
    return std.fmt.parseInt(u8, num, 10) catch null;
}

// The slice of `xml` covering one <palette name="NAME"> … </palette>.
fn findPalette(xml: []const u8, name: []const u8) ?[]const u8 {
    var buf: [64]u8 = undefined;
    const needle = std.fmt.bufPrint(&buf, "<palette name=\"{s}\"", .{name}) catch return null;
    const start = std.mem.indexOf(u8, xml, needle) orelse return null;
    const after = xml[start..];
    const end = std.mem.indexOf(u8, after, "</palette>") orelse after.len;
    return after[0..end];
}

fn collectItems(a: Allocator, block: []const u8, map: *std.StringHashMapUnmanaged(Rgb)) !void {
    const open = "<item token=\"";
    var rest = block;
    while (std.mem.indexOf(u8, rest, open)) |ti| {
        const after = rest[ti + open.len ..];
        const q = std.mem.indexOfScalar(u8, after, '"') orelse break;
        const token = after[0..q];
        const item_end = std.mem.indexOf(u8, after, "</item>") orelse after.len;
        const item = after[0..item_end];
        rest = after[item_end..];
        const r = tagByte(item, "red") orelse continue;
        const g = tagByte(item, "green") orelse continue;
        const b = tagByte(item, "blue") orelse continue;
        try map.put(a, token, .{ .r = r, .g = g, .b = b });
    }
}

// ---- depth shading (SEABED01) ------------------------------------------------

/// S-52 SEABED01: a depth area's DRVAL1/DRVAL2 against the mariner's contours ->
/// a depth colour token. Mirrors mariner.seabedTokenExpr (the `case` the MapLibre
/// client evaluates on the tile's drval1/drval2 props) — keep the two in step.
///
/// The rules bake the fill token against the FIXED bake context (portray.Context.bake:
/// safety/deep 30 m, shallow 2 m), because a baked tile must serve every
/// mariner. So the baked token is NOT the mariner's shading, and a resolving surface
/// has to redo this the way the style does: deepest band first, `>=` on DRVAL1 and
/// `>` on DRVAL2 per spec, so an area whose range straddles a contour takes the
/// SHALLOWER shade.
pub fn seabedToken(d: rs.DepthRange, m: *const Settings) []const u8 {
    const d1: f64 = d.d1;
    const d2: f64 = d.d2;
    const band = struct {
        fn at(dd1: f64, dd2: f64, x: f64) bool {
            const c = mariner.tileDepth(x);
            return dd1 >= c and dd2 > c;
        }
    }.at;
    if (!m.four_shade_water) {
        if (band(d1, d2, m.safety_contour)) return "DEPDW";
        if (band(d1, d2, 0)) return "DEPVS";
        return "DEPIT";
    }
    // S-52 orders the ladder shallow <= safety <= deep. Un-normalized, a
    // safety contour DEEPER than the deep contour let the deep test match
    // first and shaded genuinely UNSAFE water in the white deep shade.
    const eff_deep = @max(m.deep_contour, m.safety_contour);
    const eff_shallow = @min(m.shallow_contour, m.safety_contour);
    if (band(d1, d2, eff_deep)) return "DEPDW";
    if (band(d1, d2, m.safety_contour)) return "DEPMD";
    if (band(d1, d2, eff_shallow)) return "DEPMS";
    if (band(d1, d2, 0)) return "DEPVS";
    return "DEPIT";
}

/// SEABED01 shallow water (S-52 10.5.7): true when the depth area is not
/// deeper than the safety contour, so it gets the DIAMOND1 pattern. Mirrors
/// mariner.seabedShallowFilter. The deep band starts at or below the
/// safety contour (seabedToken), so only the safety band decides.
pub fn seabedShallow(d: rs.DepthRange, m: *const Settings) bool {
    const d1: f64 = d.d1;
    const d2: f64 = d.d2;
    const safety = mariner.tileDepth(m.safety_contour);
    return !(d1 >= safety and d2 > safety);
}

/// Whether a surface draws the DIAMOND1 pattern on a depth area: the switch of
/// the mariner, and seabedShallow.
pub fn shallowPattern(d: rs.DepthRange, m: *const Settings) bool {
    return m.shallow_pattern and seabedShallow(d, m);
}

// ---- display gates ----------------------------------------------------------

/// S-52 §10.3.4 display-category gate — mirrors mariner.categoryFilter:
/// the effective category is the feature's `cat` (0 base / 1 standard /
/// 2 other; null defaults to standard, like the style's coalesce). The data-quality overlay is shown iff the overlay is on
/// (then regardless of category), hidden otherwise.
pub fn categoryVisible(cat: ?i64, class: []const u8, m: *const Settings) bool {
    if (mariner.isDataQuality(class)) return m.data_quality;
    // Spot soundings ride their own switch when the host set one: S-52 files SOUNDG under the
    // OTHER category, but a mariner asking for soundings is not asking for the seabed and the
    // cables too. `show_soundings == null` keeps the old behaviour (follow the category).
    if (mariner.isSounding(class)) {
        if (m.show_soundings) |on| return on;
    }
    return switch (cat orelse 1) {
        0 => m.display_base,
        1 => m.display_standard,
        2 => m.display_other,
        else => false,
    };
}

/// Meta-object boundaries (mirrors mariner.commonChartFilters): hidden unless the
/// meta-bounds inspection view is on. The arrow and the limit of a direction of
/// buoyage are part of the chart, so they always pass.
pub fn metaObjectVisible(class: []const u8, vg: i64, m: *const Settings) bool {
    if (m.show_meta_bounds or vg == mariner.VG_BUOYAGE_DIRECTION) return true;
    for ([_][]const u8{ "M_NPUB", "M_NSYS", "M_COVR", "M_CSCL" }) |mc| {
        if (std.mem.eql(u8, class, mc)) return false;
    }
    return true;
}

/// The scale of a display, 1:denom. It is a type of its own, and not a number, so
/// that a zoom cannot take its place: a zoom has no scale without a latitude. At
/// 60 degrees the same zoom shows the ground two times larger than at the equator.
pub const Scale = struct {
    denom: f64,

    /// Each object shows, for a host that hides the objects of a scene itself.
    pub const all = Scale{ .denom = 0 };

    /// The scale of a view of this library at `lat`, in degrees. Its tiles have
    /// 256 px, so its zoom is one more than that of a map with the style.
    pub fn at(zoom: f64, lat: f64) Scale {
        return .{ .denom = displayDenom(zoom - 1, lat) };
    }

    /// The object shows from 1:`scamin` on, and at that number too: "greater than
    /// or equal to 1/SCAMIN" (S-52 PresLib 4.0 Part I, the flowchart, and §10.4.2).
    pub fn shows(self: Scale, scamin: ?i64) bool {
        const s = scamin orelse return true;
        // The margin is for the round trip of a scale through its zoom.
        return s <= 0 or self.denom <= @as(f64, @floatFromInt(s)) * (1.0 + 1e-9);
    }
};

/// True when an offset sign that lies in its area from 1:`fit_scale` on lies in it
/// at `scale`. A sign of two times the size has two times the offset, so it fits later.
pub fn signFits(fit_scale: ?i64, scale: Scale, size_scale: f64) bool {
    return (Scale{ .denom = scale.denom * size_scale }).shows(fit_scale);
}

/// The scale limit of a feature for a host that culls by one number: its SCAMIN,
/// or the scale from which its offset sign fits, the larger scale of the two. The host
/// can turn its view with no new scene, so the sign must fit in each turn, unless the
/// settings say that the view has north up.
pub fn scaleLimit(meta: *const rs.FeatureMeta, m: *const Settings) ?i64 {
    const fit_scale = (if (m.north_up) meta.fit_scale else meta.fit_scale_turned) orelse return meta.scamin;
    const fit = @max(1, std.math.lossyCast(i64, @floor(@as(f64, @floatFromInt(fit_scale)) / m.size_scale)));
    const own = meta.scamin orelse 0;
    return if (own > 0) @min(own, fit) else fit;
}

/// Overscale gate (S-52 §10.1.10.2) — the AP(OVERSC01) hatch over a cell's M_COVR
/// coverage shows only while the display is grossly overscale: denom <= oscl.
/// `oscl` is the baked X2 gate denominator
/// (bake_enc.overscaleGateDenom = cscl/OVERSCALE_FACTOR), so this fires from X2 and
/// NEVER before 1x compilation scale; oscl 0 (unknown) never shows. Mirrors
/// style/maplibre.zig writeOsclClause.
pub fn osclVisible(oscl: i64, scale: Scale) bool {
    return oscl > 0 and scale.shows(oscl);
}

/// Viewing-group gate (S-52 §14.5) — the deny-list model of
/// mariner.Settings.viewing_groups_off (the host's viewingGroupsOff model):
/// a feature with no viewing group (vg 0) always shows; otherwise it hides iff
/// its group is in the mariner's off-list. Any group not listed defaults ON.
pub fn viewingGroupVisible(vg: i64, off: ?[]const i32) bool {
    if (vg == 0) return true;
    const list = off orelse return true;
    for (list) |g| {
        if (g == vg) return false;
    }
    return true;
}

/// Date gate (S-52 §10.4.1.1): with a viewing date, an object shows only on the
/// days of its range. Mirrors mariner.dateFilter.
pub fn dateVisible(meta: *const rs.FeatureMeta, m: *const Settings) bool {
    if (meta.date_start.len == 0 and meta.date_end.len == 0) return true;
    const day = mariner.viewingDay(m, m.today) orelse return true;
    const range = dates.Range.of(meta.date_start, meta.date_end) orelse return true;
    return range.holds(day);
}

test "visible: an object shows only in its season, and always with no viewing date" {
    const buoy = rs.FeatureMeta{ .class = "BOYLAT", .date_start = "--0301", .date_end = "--1201" };
    const Row = struct { view: []const u8, today: u32 = 0, on: bool = true, shows: bool };
    for ([_]Row{
        .{ .view = "20260715", .shows = true },
        .{ .view = "20260115", .shows = false },
        .{ .view = "20260115", .on = false, .shows = true },
        .{ .view = "", .today = 20260115, .shows = true },
        .{ .view = "winter", .shows = true },
        .{ .view = "today", .today = 20260715, .shows = true },
        .{ .view = "today", .today = 20260115, .shows = false },
        .{ .view = "today", .shows = true },
    }) |r| {
        const m = Settings{ .date_view = r.view, .today = r.today, .date_dependent = r.on };
        try std.testing.expectEqual(r.shows, visible(&buoy, null, .all, &m));
        try std.testing.expect(visible(&.{ .class = "BOYLAT" }, null, .all, &m));
    }
}

/// The switches of the marks that an object has beside its own symbol. Mirrors
/// the symbol clauses of mariner.commonChartFilters, so the style and each
/// surface agree: INFORM01 (S-52 §10.6.1.1) rides show_inform_callouts, CHDATD01
/// (S-52 §10.4.1.1) rides highlight_date_dependent, and LOWACC01, the mark of a
/// position of low accuracy (S-52 §10.3.4.4, "Accuracy"), rides data_quality.
pub fn markVisible(symbol_name: []const u8, m: *const Settings) bool {
    if (std.mem.eql(u8, symbol_name, "INFORM01")) return m.show_inform_callouts;
    if (std.mem.eql(u8, symbol_name, "CHDATD01")) return m.highlight_date_dependent;
    if (std.mem.eql(u8, symbol_name, "LOWACC01")) return m.data_quality;
    return true;
}

test "markVisible: each mark has its switch, and the date mark is on by default" {
    try std.testing.expect(markVisible("CHDATD01", &.{}));
    try std.testing.expect(!markVisible("CHDATD01", &.{ .highlight_date_dependent = false }));
    try std.testing.expect(!markVisible("INFORM01", &.{}));
    try std.testing.expect(markVisible("INFORM01", &.{ .show_inform_callouts = true }));
    try std.testing.expect(!markVisible("LOWACC01", &.{ .display_other = true }));
    try std.testing.expect(markVisible("LOWACC01", &.{ .data_quality = true }));
    try std.testing.expect(markVisible("LOWACC21", &.{}));
    try std.testing.expect(markVisible("BOYCAN11", &.{ .highlight_date_dependent = false }));
}

/// S-52 §14.5 text-group gate — mirrors mariner.textGroupFilter: important
/// text (group 11) is always on; 21/26/29 ride text_names; 23 rides
/// show_light_descriptions; everything else rides text_other. A text group is a
/// viewing group too, so the deny-list also turns it off.
pub fn textGroupVisible(group: i64, m: *const Settings) bool {
    if (group == 11) return true;
    if (!viewingGroupVisible(group, m.viewing_groups_off)) return false;
    if (group == 21 or group == 26 or group == 29) return m.text_names;
    if (group == 23) return m.show_light_descriptions;
    return m.text_other;
}

/// The display category of a feature for the settings. The dangers in unsafe
/// water have a switch of their own, so they show with the Standard display
/// off too. Mirrors mariner.shallowDangers.
fn liveCategory(meta: *const rs.FeatureMeta, m: *const Settings) i64 {
    if (m.show_isolated_dangers_shallow and !m.display_standard) {
        for (mariner.VG_SHALLOW_DANGERS) |vg| if (meta.vg == vg) return 0;
    }
    return meta.display_category;
}

/// `meta` as the settings show it. A danger with no data for the safety contour
/// takes the gates of an isolated danger in safe water (UDWHAZ05): Display Base,
/// viewing group 14010, and no SCAMIN. A danger in unsafe water has the category
/// of its switch (liveCategory). Each other feature stays as it is. A
/// surface keeps this meta, because a host tests the category and the SCAMIN
/// again.
pub fn liveMeta(meta: *const rs.FeatureMeta, m: *const Settings) rs.FeatureMeta {
    var out = meta.*;
    out.display_category = liveCategory(meta, m);
    if (meta.danger) |d| if (d.mustShow(m.safety_contour)) {
        out.danger = .{ .kind = .fixed };
        out.display_category = 0;
        out.vg = mariner.VG_ISOLATED_DANGER;
        out.scamin = null;
    };
    return out;
}

/// True for a part of a line that the safety contour of the mariner hides. The style twin
/// is mariner.safetyOverFilter.
pub fn belowSafetyContour(meta: *const rs.FeatureMeta, m: *const Settings) bool {
    const e = meta.safety_over orelse return false;
    return m.display_base and e.shows(m.safety_contour) and viewingGroupVisible(mariner.VG_SAFETY_CONTOUR, m.viewing_groups_off);
}

/// True when only the safety contour hides the depth contour `meta`: its label shows.
pub fn onlyLabel(meta: *const rs.FeatureMeta, scale: Scale, m: *const Settings) bool {
    if (!belowSafetyContour(meta, m)) return false;
    var alone = meta.*;
    alone.safety_over = null;
    return visible(&alone, null, scale, m);
}

/// Combined per-feature gate for pixel surfaces: display category + viewing
/// group + SCAMIN at the scale of the view. `symbol_name` is the symbol about to be
/// drawn (null for fills/lines/text). No gate reads it.
pub fn visible(meta: *const rs.FeatureMeta, symbol_name: ?[]const u8, scale: Scale, m: *const Settings) bool {
    if (meta.cancelled) return true;
    if (meta.danger) |d| {
        if (!d.shows(m.safety_contour, m.safety_depth, m.show_isolated_dangers_shallow)) return false;
        if (d.mustShow(m.safety_contour)) return visible(&liveMeta(meta, m), symbol_name, scale, m);
    }
    if (!categoryVisible(liveCategory(meta, m), meta.class, m)) return false;
    if (!metaObjectVisible(meta.class, meta.vg, m)) return false;
    if (!viewingGroupVisible(meta.vg, m.viewing_groups_off)) return false;
    if (!viewingGroupVisible(meta.vg2, m.viewing_groups_off)) return false;
    if (meta.vg_over != 0 and !(meta.radar_over and m.imageBeneath()) and viewingGroupVisible(meta.vg_over, m.viewing_groups_off)) {
        if (meta.cat_over == null or categoryVisible(meta.cat_over, "", m)) return false;
    }
    if (belowSafetyContour(meta, m)) return false;
    if (meta.safety) |e| if (!e.shows(m.safety_contour)) return false;
    if (meta.zone) |r| if (!r.shows(m.safety_contour)) return false;
    if (!dateVisible(meta, m)) return false;
    // The AP(OVERSC01) overscale hatch (S-52 §10.1.10): the mariner toggle, and one
    // scale gate. Its SCAMIN is the same number, for a host that culls a scene. The
    // hatch is a warning: ignore_scamin does not touch it, as in the style builder.
    if (meta.overscale) {
        if (!m.show_overscale or !osclVisible(meta.oscl, scale)) return false;
    } else if (!m.ignore_scamin and !scale.shows(meta.scamin)) return false;
    // S-52 PresLib 8.5.1: an offset sign shows only when it lies in its area. A picture
    // of this library has north up. A host that turns its view uses scaleLimit.
    if (!m.ignore_scamin and !signFits(meta.fit_scale, scale, m.size_scale)) return false;
    // S-52 display-variant passes (mirrors mariner.boundaryFilter /
    // pointStyleFilter): a feature portrayed twice carries bnd 1/0 (symbolized/
    // plain boundary) or pts 0/1 (paper/simplified points); show the common
    // pass (2) + the mariner's active style — otherwise both passes double-draw.
    const bnd_rank: i64 = if (m.boundary_style == .plain) 0 else 1;
    if (meta.bnd != 2 and meta.bnd != bnd_rank) return false;
    const pts_rank: i64 = if (m.simplified_points) 1 else 0;
    if (meta.pts != 2 and meta.pts != pts_rank) return false;
    // Sector-leg length (S-52 §12.2.4, mirrors mariner.sectorFilter): a
    // sectored light portrays its legs twice — sect 0 (the 25 mm stubs) and
    // sect 1 (the full-length pass) — and without this gate both drew, so
    // full sector lines showed whichever way the switch stood.
    const sect_rank: i64 = if (m.show_full_sector_lines) 1 else 0;
    if (meta.sect != 2 and meta.sect != sect_rank) return false;
    return true;
}

// ---- tests ------------------------------------------------------------------

const fixture_xml =
    \\<cp:colorProfile>
    \\ <palette name="Day">
    \\  <item token="DEPMS"><srgb><red>197</red><green>225</green><blue>225</blue></srgb></item>
    \\  <item token="CHBLK"><srgb><red>0</red><green>0</green><blue>0</blue></srgb></item>
    \\ </palette>
    \\ <palette name="Dusk">
    \\  <item token="DEPMS"><srgb><red>65</red><green>85</green><blue>90</blue></srgb></item>
    \\ </palette>
    \\ <palette name="Night">
    \\  <item token="DEPMS"><srgb><red>25</red><green>35</green><blue>40</blue></srgb></item>
    \\ </palette>
    \\</cp:colorProfile>
;

test "Colors: token -> RGB per palette, unknown -> null" {
    const a = std.testing.allocator;
    var c = try Colors.init(a, fixture_xml);
    defer c.deinit(a);
    try std.testing.expectEqual(Rgb{ .r = 197, .g = 225, .b = 225 }, c.get(.day, "DEPMS").?);
    try std.testing.expectEqual(Rgb{ .r = 0, .g = 0, .b = 0 }, c.get(.day, "CHBLK").?);
    try std.testing.expectEqual(Rgb{ .r = 65, .g = 85, .b = 90 }, c.get(.dusk, "DEPMS").?);
    try std.testing.expectEqual(Rgb{ .r = 25, .g = 35, .b = 40 }, c.get(.night, "DEPMS").?);
    try std.testing.expectEqual(@as(?Rgb, null), c.get(.dusk, "CHBLK")); // dusk fixture lacks it
    try std.testing.expectEqual(@as(?Rgb, null), c.get(.day, "NOSUCH"));
}

test "soundings ride their own switch, not the OTHER category" {
    // The everyday ECDIS setting: STANDARD category, soundings ON. Before the switch existed a
    // host had to turn OTHER on for this, and got the seabed/cables/clutter with it.
    const std_plus_soundings = Settings{ .display_other = false, .show_soundings = true };
    try std.testing.expect(categoryVisible(2, "SOUNDG", &std_plus_soundings));
    try std.testing.expect(!categoryVisible(2, "OBSTRN", &std_plus_soundings)); // rest of OTHER stays off
    try std.testing.expect(categoryVisible(1, "DEPCNT", &std_plus_soundings)); // standard unaffected

    // ...and the reverse: the whole OTHER category on, but soundings explicitly off.
    const other_no_soundings = Settings{ .display_other = true, .show_soundings = false };
    try std.testing.expect(!categoryVisible(2, "SOUNDG", &other_no_soundings));
    try std.testing.expect(categoryVisible(2, "OBSTRN", &other_no_soundings));

    // null (a host that never set it) = the old behaviour: soundings follow the category.
    const legacy_std = Settings{ .display_other = false };
    const legacy_other = Settings{ .display_other = true };
    try std.testing.expect(!categoryVisible(2, "SOUNDG", &legacy_std));
    try std.testing.expect(categoryVisible(2, "SOUNDG", &legacy_other));
}

test "seabedToken mirrors mariner.seabedTokenExpr" {
    const four = Settings{ .shallow_contour = 2, .safety_contour = 10, .deep_contour = 30, .four_shade_water = true };
    const dr = struct {
        fn r(d1: f32, d2: f32) rs.DepthRange {
            return .{ .d1 = d1, .d2 = d2 };
        }
    }.r;
    // The four bands + the drying/intertidal fallthrough.
    try std.testing.expectEqualStrings("DEPDW", seabedToken(dr(30, 100), &four));
    try std.testing.expectEqualStrings("DEPMD", seabedToken(dr(10, 30), &four));
    try std.testing.expectEqualStrings("DEPMS", seabedToken(dr(2, 10), &four));
    try std.testing.expectEqualStrings("DEPVS", seabedToken(dr(0, 2), &four));
    try std.testing.expectEqualStrings("DEPIT", seabedToken(dr(-5, 0), &four));
    // An area straddling a contour takes the SHALLOWER shade (DRVAL2 > x fails at
    // the bound): 20..40 spans the 30 m deep contour, so DEPMD, not DEPDW.
    try std.testing.expectEqualStrings("DEPMD", seabedToken(dr(20, 40), &four));
    // Two-shade water: safety contour is the only split, and deep_contour is ignored.
    const two = Settings{ .safety_contour = 10, .deep_contour = 30, .four_shade_water = false };
    try std.testing.expectEqualStrings("DEPDW", seabedToken(dr(10, 30), &two));
    try std.testing.expectEqualStrings("DEPVS", seabedToken(dr(0, 10), &two));
    try std.testing.expectEqualStrings("DEPIT", seabedToken(dr(-2, 0), &two));
    // The mariner's contours actually move the bands: a 12 m area is medium-deep at a
    // 10 m safety contour, but DEEP once the mariner pulls the deep contour in to 10.
    const shoal = Settings{ .shallow_contour = 2, .safety_contour = 5, .deep_contour = 10, .four_shade_water = true };
    try std.testing.expectEqualStrings("DEPDW", seabedToken(dr(12, 20), &shoal));
    try std.testing.expectEqualStrings("DEPMD", seabedToken(dr(12, 20), &four));
    // The depths of a tile are 32-bit floats, and 3.6 and 1.8 are below their
    // values there. An area is still as deep as a contour of its own DRVAL1.
    const fathoms = Settings{ .shallow_contour = 1.8, .safety_contour = 3.6, .deep_contour = 9.1, .four_shade_water = true };
    try std.testing.expectEqualStrings("DEPMS", seabedToken(dr(1.8, 3.6), &fathoms));
    try std.testing.expectEqualStrings("DEPMD", seabedToken(dr(3.6, 5.4), &fathoms));
    try std.testing.expectEqualStrings("DEPDW", seabedToken(dr(9.1, 18.2), &fathoms));
}

// Evaluates the small expression subset of mariner.seabedShallowFilter
// (all, !, has, get, coalesce, >=, >, numbers) on one feature.
fn evalShallow(v: std.json.Value, d1: f64, d2: f64) f64 {
    switch (v) {
        .integer => |n| return @floatFromInt(n),
        .number_string => |t| return std.fmt.parseFloat(f64, t) catch unreachable,
        .float => |f| return f,
        .array => |arr| {
            const op = arr.items[0].string;
            const eql = std.mem.eql;
            if (eql(u8, op, "get")) return if (eql(u8, arr.items[1].string, "drval1")) d1 else d2;
            if (eql(u8, op, "has")) return 1;
            if (eql(u8, op, "coalesce")) return evalShallow(arr.items[1], d1, d2);
            if (eql(u8, op, "!")) return if (evalShallow(arr.items[1], d1, d2) != 0) 0 else 1;
            if (eql(u8, op, "all")) {
                for (arr.items[1..]) |x| if (evalShallow(x, d1, d2) == 0) return 0;
                return 1;
            }
            const l = evalShallow(arr.items[1], d1, d2);
            const r = evalShallow(arr.items[2], d1, d2);
            if (eql(u8, op, ">=")) return if (l >= r) 1 else 0;
            if (eql(u8, op, ">")) return if (l > r) 1 else 0;
            unreachable;
        },
        else => unreachable,
    }
}

test "seabedShallow agrees with mariner.seabedShallowFilter" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const b = mariner.B{ .a = arena.allocator() };
    const cases = [_]struct { d1: f32, d2: f32 }{
        .{ .d1 = 0, .d2 = 2 },    .{ .d1 = 2, .d2 = 10 },    .{ .d1 = 5, .d2 = 10 },
        .{ .d1 = 10, .d2 = 20 },  .{ .d1 = 9, .d2 = 12 },    .{ .d1 = -2, .d2 = 0 },
        .{ .d1 = 30, .d2 = 100 }, .{ .d1 = 3.6, .d2 = 5.4 },
    };
    for ([_]f64{ 3, 3.6, 10, 30 }) |safety| {
        const m = Settings{ .safety_contour = safety };
        const f = try mariner.seabedShallowFilter(b, &m);
        for (cases) |c| {
            const want = seabedShallow(.{ .d1 = c.d1, .d2 = c.d2 }, &m);
            try std.testing.expectEqual(want, evalShallow(f, c.d1, c.d2) != 0);
        }
    }
    // The rule itself: 10..20 is safe at a 10 m safety contour, 9..12 is not.
    const ten = Settings{ .safety_contour = 10 };
    try std.testing.expect(!seabedShallow(.{ .d1 = 10, .d2 = 20 }, &ten));
    try std.testing.expect(seabedShallow(.{ .d1 = 9, .d2 = 12 }, &ten));
    // 3.6 m as a 32-bit float is below 3.6: the area from 3.6 m is still safe
    // water for a contour of 3.6 m.
    const fathoms = Settings{ .safety_contour = 3.6 };
    try std.testing.expect(!seabedShallow(.{ .d1 = 3.6, .d2 = 5.4 }, &fathoms));
    try std.testing.expect(evalShallow(try mariner.seabedShallowFilter(b, &fathoms), @as(f32, 3.6), @as(f32, 5.4)) == 0);
}

test "the style draws the safety contour for a foot that a host calculates" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const b = mariner.B{ .a = a };
    for ([_]f64{ 6, 12, 18, 30, 360, 1500 }) |foot| {
        const calculated = foot * 0.3048;
        const paper = @round(calculated * 10_000) / 10_000;
        for ([_]f64{ -0.2, 0, 0.2 }) |up| {
            var props: std.json.ObjectMap = .empty;
            try props.put(a, "safety_lo", .{ .float = paper + up - 0.1 });
            try props.put(a, "safety_hi", .{ .float = paper + up });
            const m = Settings{ .safety_contour = calculated };
            const got = try evalFilter(try mariner.safetyEdgeFilter(b, &m), &props);
            const edge = rs.SafetyEdge{ .lo = paper + up - 0.1, .hi = paper + up };
            try std.testing.expectEqual(up == 0, got.bool);
            try std.testing.expectEqual(up == 0, edge.shows(calculated));
        }
    }
}

test "categoryVisible mirrors mariner.categoryFilter" {
    const def = Settings{}; // base+standard on, other off, no overlays
    try std.testing.expect(categoryVisible(0, "DEPARE", &def));
    try std.testing.expect(categoryVisible(1, "DEPARE", &def));
    try std.testing.expect(!categoryVisible(2, "DEPARE", &def));
    try std.testing.expect(categoryVisible(null, "DEPARE", &def)); // null -> standard
    // M_QUAL: data-quality overlay only.
    try std.testing.expect(!categoryVisible(0, "M_QUAL", &def));
    const dq = Settings{ .data_quality = true };
    try std.testing.expect(categoryVisible(2, "M_QUAL", &dq)); // shown regardless of cat
    // The same feature under S-101, which names it QualityOfBathymetricData.
    try std.testing.expect(!categoryVisible(0, "QualityOfBathymetricData", &def));
    try std.testing.expect(!categoryVisible(2, "QualityOfBathymetricData", &def));
    try std.testing.expect(categoryVisible(2, "QualityOfBathymetricData", &dq));
}

// Evaluates the operators that the filters of mariner emit, with the rules of
// MapLibre, on the properties of one feature. An absent property is null.
fn evalFilter(e: std.json.Value, props: *const std.json.ObjectMap) error{UnknownOperator}!std.json.Value {
    return evalIn(e, props, &.{});
}

// `lets` has the name and the value of each variable of the `let` around it.
fn evalIn(e: std.json.Value, props: *const std.json.ObjectMap, lets: []const std.json.Value) error{UnknownOperator}!std.json.Value {
    if (e != .array) return e;
    const x = e.array.items;
    const op = x[0].string;
    const eql = std.mem.eql;
    if (eql(u8, op, "literal")) return x[1];
    if (eql(u8, op, "let")) return evalIn(x[x.len - 1], props, x[1 .. x.len - 1]);
    if (eql(u8, op, "var")) {
        var i: usize = 0;
        while (i < lets.len) : (i += 2) if (sameValue(lets[i], x[1])) return evalIn(lets[i + 1], props, &.{});
        return error.UnknownOperator;
    }
    if (eql(u8, op, "get")) return props.get(x[1].string) orelse .null;
    if (eql(u8, op, "!")) return .{ .bool = !(try evalIn(x[1], props, lets)).bool };
    if (eql(u8, op, "==")) return .{ .bool = sameValue(try evalIn(x[1], props, lets), try evalIn(x[2], props, lets)) };
    if (eql(u8, op, "!=")) return .{ .bool = !sameValue(try evalIn(x[1], props, lets), try evalIn(x[2], props, lets)) };
    if (eql(u8, op, ">")) return .{ .bool = number(try evalIn(x[1], props, lets)) > number(try evalIn(x[2], props, lets)) };
    if (eql(u8, op, "<")) return .{ .bool = number(try evalIn(x[1], props, lets)) < number(try evalIn(x[2], props, lets)) };
    if (eql(u8, op, "<=")) if (textOrder(try evalIn(x[1], props, lets), try evalIn(x[2], props, lets))) |order| return .{ .bool = order != .gt };
    if (eql(u8, op, "<=")) return .{ .bool = number(try evalIn(x[1], props, lets)) <= number(try evalIn(x[2], props, lets)) };
    if (eql(u8, op, ">=")) if (textOrder(try evalIn(x[1], props, lets), try evalIn(x[2], props, lets))) |order| return .{ .bool = order != .lt };
    if (eql(u8, op, ">=")) return .{ .bool = number(try evalIn(x[1], props, lets)) >= number(try evalIn(x[2], props, lets)) };
    if (eql(u8, op, "has")) return .{ .bool = props.contains(x[1].string) };
    if (eql(u8, op, "match")) { // a match with a list of labels
        const needle = try evalIn(x[1], props, lets);
        for (x[2].array.items) |v| if (sameValue(needle, v)) return x[3];
        return x[4];
    }
    if (eql(u8, op, "all") or eql(u8, op, "any")) {
        const stop = eql(u8, op, "any");
        for (x[1..]) |arg| if ((try evalIn(arg, props, lets)).bool == stop) return .{ .bool = stop };
        return .{ .bool = !stop };
    }
    if (eql(u8, op, "coalesce")) {
        for (x[1..]) |arg| {
            const v = try evalIn(arg, props, lets);
            if (v != .null) return v;
        }
        return .null;
    }
    if (eql(u8, op, "case")) {
        var i: usize = 1;
        while (i + 1 < x.len) : (i += 2) if ((try evalIn(x[i], props, lets)).bool) return evalIn(x[i + 1], props, lets);
        return evalIn(x[i], props, lets);
    }
    if (eql(u8, op, "in")) {
        const needle = try evalIn(x[1], props, lets);
        for ((try evalIn(x[2], props, lets)).array.items) |v| if (sameValue(needle, v)) return .{ .bool = true };
        return .{ .bool = false };
    }
    return error.UnknownOperator;
}

/// The order of two texts. Null for other values.
fn textOrder(l: std.json.Value, r: std.json.Value) ?std.math.Order {
    return if (l == .string and r == .string) std.mem.order(u8, l.string, r.string) else null;
}

test "the date filter of the style gives the result of dateVisible for each day" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const texts = [_][]const u8{ "", "--0301", "--1101", "--1201", "----04--", "----10--", "20260401", "20271031", "202704--", "2026----", "soon" };
    var hidden: usize = 0;
    var kept: usize = 0;
    for (texts) |start| for (texts) |end| {
        // The properties that the bake writes for the two dates.
        var props: std.json.ObjectMap = .empty;
        if (dates.Range.of(start, end)) |r| {
            try props.put(a, "date_recurring", .{ .integer = @intFromBool(r.yearly) });
            if (r.start) |d| try props.put(a, "date_start", .{ .string = try r.text(a, d) });
            if (r.end) |d| try props.put(a, "date_end", .{ .string = try r.text(a, d) });
        }
        for ([_][]const u8{ "2025", "2026", "2027", "2028" }) |year| for ([_][]const u8{ "0101", "0229", "0301", "0331", "0401", "0715", "1031", "1101", "1201", "1202", "1231" }) |day| {
            const today = try std.mem.concat(a, u8, &.{ year, day });
            const filter = try mariner.dateFilter(.{ .a = a }, today);
            const shows = (try evalFilter(filter, &props)).bool;
            errdefer std.debug.print("'{s}' to '{s}' on {s}\n", .{ start, end, today });
            try std.testing.expectEqual(dateVisible(&.{ .date_start = start, .date_end = end }, &.{ .date_view = today }), shows);
            if (shows) kept += 1 else hidden += 1;
        };
    };
    // Control: the days are in and out of the ranges.
    try std.testing.expect(hidden > 500 and kept > 500);
}

/// The number of a value of a filter. NaN for another value.
fn number(v: std.json.Value) f64 {
    return switch (v) {
        .integer => |n| @floatFromInt(n),
        .float => |f| f,
        .number_string => |s| std.fmt.parseFloat(f64, s) catch std.math.nan(f64),
        else => std.math.nan(f64),
    };
}

fn sameValue(l: std.json.Value, r: std.json.Value) bool {
    return switch (l) {
        .null => r == .null,
        .integer => |n| r == .integer and r.integer == n,
        .string => |str| r == .string and std.mem.eql(u8, r.string, str),
        else => false,
    };
}

test "categoryFilter gives the result of categoryVisible for each soundings switch" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Each set of categories (bit 0 base, 1 standard, 2 other), each value of
    // the switch, and the data-quality overlay off and on.
    for (0..8) |cats| for ([_]?bool{ null, true, false }) |switch_value| for ([_]bool{ false, true }) |quality| {
        const m = Settings{
            .display_base = cats & 1 != 0,
            .display_standard = cats & 2 != 0,
            .display_other = cats & 4 != 0,
            .show_soundings = switch_value,
            .data_quality = quality,
        };
        const filter = try mariner.categoryFilter(.{ .a = a }, &m);
        for ([_][]const u8{ "SOUNDG", "Sounding", "OBSTRN", "Obstruction", "M_QUAL", "" }) |class| for ([_]?i64{ 0, 1, 2, null }) |cat| {
            // The properties that the bake writes: an empty class is absent,
            // and `mq` is on the data-quality features only.
            var props: std.json.ObjectMap = .empty;
            if (class.len > 0) try props.put(a, "class", .{ .string = class });
            if (cat) |c| try props.put(a, "display_category", .{ .integer = c });
            if (mariner.isDataQuality(class)) try props.put(a, "mq", .{ .integer = 1 });

            const style_shows = (try evalFilter(filter, &props)).bool;
            errdefer std.debug.print("class={s} cat={?d} cats={b:0>3} switch={?} quality={}\n", .{ class, cat, cats, switch_value, quality });
            try std.testing.expectEqual(categoryVisible(cat, class, &m), style_shows);
            if (std.mem.eql(u8, class, "SOUNDG") or std.mem.eql(u8, class, "Sounding")) {
                if (switch_value) |on| try std.testing.expectEqual(on, style_shows);
            }
        };
    };
}

test "the switch of the dangers in unsafe water shows them in the Base display" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]bool{ false, true }) |standard| for ([_]bool{ false, true }) |on| for ([_]i64{ 24020, 24050, 24010 }) |vg| {
        const m = Settings{ .display_standard = standard, .show_isolated_dangers_shallow = on };
        const meta = rs.FeatureMeta{ .class = "OBSTRN", .display_category = 1, .vg = vg };
        const want = standard or (on and vg != 24010);
        try std.testing.expectEqual(want, visible(&meta, null, .at(15, 0), &m));
        try std.testing.expectEqual(want, categoryVisible(liveMeta(&meta, &m).display_category, meta.class, &m));
        var props: std.json.ObjectMap = .empty;
        try props.put(a, "vg", .{ .integer = vg });
        try props.put(a, "display_category", .{ .integer = 1 });
        const filter = (try mariner.commonChartFilters(a, &m, null, 0))[0];
        try std.testing.expectEqual(want, (try evalFilter(filter, &props)).bool);
    };
}

test "a danger at the safety contour keeps its symbol when the contour has a rounding error" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A host that calculates 1.9 - 0.1 gets the number below 1.8.
    var depth: f64 = 1.9;
    depth -= 0.1;
    try std.testing.expect(depth < 1.8);
    for ([_]f64{ depth, 1.8, std.math.nextAfter(f64, 1.8, 2) }) |contour| {
        const m = Settings{ .safety_contour = contour, .safety_depth = contour };
        // At 1.8 m over water of 1.8 m: an isolated danger, not below the safety depth.
        for ([_]rs.Danger.Kind{ .normal, .isolated }) |kind| for ([_]bool{ false, true }) |deep| {
            const d = rs.Danger{ .kind = kind, .depth = 1.8, .water = 1.8, .deep = deep };
            var props: std.json.ObjectMap = .empty;
            try props.put(a, "danger", .{ .integer = @backingInt(kind) });
            try props.put(a, "danger_lo", .{ .float = 1.8 });
            try props.put(a, "danger_hi", .{ .float = 1.8 });
            try props.put(a, "danger_deep", .{ .integer = @intFromBool(deep) });
            const want = kind == .isolated and !deep;
            try std.testing.expectEqual(want, d.shows(contour, contour, false));
            try std.testing.expectEqual(want, (try evalFilter(try mariner.dangerFilter(.{ .a = a }, &m), &props)).bool);
        };
        try std.testing.expect((rs.Danger{ .kind = .unknown, .depth = 1.8 }).mustShow(contour));
    }
}

test "the filters of the dangers give the results of Danger" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const depths = [_]f64{ -2, 0, 4.9, 5, 5.1, 12.8, 30, 40 };
    for (depths) |contour| for ([_]f64{ 0, 5, 30 }) |safety_depth| for ([_]bool{ false, true }) |shallow| {
        const m = Settings{ .safety_contour = contour, .safety_depth = safety_depth, .show_isolated_dangers_shallow = shallow };
        const marks = try mariner.dangerFilter(.{ .a = a }, &m);
        const must = try mariner.dangerMustShow(.{ .a = a }, &m);
        for (depths) |depth| for ([_]?f64{ null, -1, 0, 5, 20 }) |water| for ([_]?bool{ null, false, true }) |deep| {
            var n: usize = 0;
            for ([_]rs.Danger.Kind{ .fixed, .normal, .isolated, .shallow }) |kind| {
                const d = rs.Danger{ .kind = kind, .depth = depth, .water = water orelse std.math.inf(f64), .deep = deep };
                var props: std.json.ObjectMap = .empty;
                try props.put(a, "class", .{ .string = "WRECKS" });
                try props.put(a, "danger", .{ .integer = @backingInt(kind) });
                try props.put(a, "danger_lo", .{ .float = depth });
                if (water) |w| try props.put(a, "danger_hi", .{ .float = w });
                if (deep) |v| try props.put(a, "danger_deep", .{ .integer = @intFromBool(v) });
                const shows = d.shows(contour, safety_depth, shallow);
                try std.testing.expectEqual(shows, (try evalFilter(marks, &props)).bool);
                try std.testing.expect(!(try evalFilter(must, &props)).bool);
                if (kind != .fixed) n += @intFromBool(shows);
            }
            // Each setting has the marks of one result.
            try std.testing.expect(n == 1 or (deep != null and n == 0));
        };
        // A tile with no results: the depth is in the symbol, in the digits, or nowhere.
        for (depths) |depth| for ([_]?[]const u8{ "danger_depth", "depth", null }) |key| {
            const d = rs.Danger{ .kind = .unknown, .depth = if (key != null) depth else -std.math.inf(f64) };
            var props: std.json.ObjectMap = .empty;
            try props.put(a, "class", .{ .string = "UWTROC" });
            if (key) |k| try props.put(a, k, .{ .float = depth });
            try std.testing.expect((try evalFilter(marks, &props)).bool);
            try std.testing.expectEqual(d.mustShow(contour), (try evalFilter(must, &props)).bool);
            const base = Settings{ .safety_contour = contour, .display_standard = false };
            const meta = rs.FeatureMeta{ .class = "UWTROC", .display_category = 2, .vg = 34050, .scamin = 10000, .danger = d };
            try std.testing.expectEqual(d.mustShow(contour), visible(&meta, "DANGER01", .at(5, 0), &base));
            // The callout beside the danger keeps its gates.
            try props.put(a, "symbol_name", .{ .string = "INFORM01" });
            try std.testing.expect(!(try evalFilter(must, &props)).bool);
        };
        var other: std.json.ObjectMap = .empty;
        try other.put(a, "class", .{ .string = "BOYLAT" });
        try std.testing.expect((try evalFilter(marks, &other)).bool);
        try std.testing.expect(!(try evalFilter(must, &other)).bool);
    };
}

test "zoneFilter gives the result of ZoneRange.shows for each safety contour" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Zone = struct { lo: ?f64, hi: ?f64 };
    const zones = [_]Zone{ .{ .lo = 0, .hi = 10 }, .{ .lo = 10.1, .hi = 50 }, .{ .lo = null, .hi = 5 }, .{ .lo = 20, .hi = null } };
    const contours = [_]f64{ 0, 5, 10, 10.04, 10.1, 30, 50, 60 };
    const want = [zones.len][contours.len]bool{
        .{ true, true, true, false, false, false, false, false },
        .{ false, false, false, true, true, true, true, false },
        .{ true, true, false, false, false, false, false, false },
        .{ false, false, false, false, false, true, true, true },
    };
    for (contours, 0..) |c, ci| {
        const m = Settings{ .data_quality = true, .safety_contour = c };
        const filter = try mariner.zoneFilter(.{ .a = a }, &m);
        for (zones, want) |z, row| {
            var props: std.json.ObjectMap = .empty;
            if (z.lo) |v| try props.put(a, "zone_lo", .{ .float = v });
            if (z.hi) |v| try props.put(a, "zone_hi", .{ .float = v });
            try std.testing.expectEqual(row[ci], (try evalFilter(filter, &props)).bool);
            const inf = std.math.inf(f64);
            const meta = rs.FeatureMeta{ .class = "M_QUAL", .display_category = 2, .zone = .{ .lo = z.lo orelse -inf, .hi = z.hi orelse inf } };
            try std.testing.expectEqual(row[ci], visible(&meta, null, .at(15, 0), &m));
        }
        // A feature with no range always passes.
        const none: std.json.ObjectMap = .empty;
        try std.testing.expect((try evalFilter(filter, &none)).bool);
        try std.testing.expect(visible(&.{ .class = "M_QUAL", .display_category = 2 }, null, .at(15, 0), &m));
    }
}

test "the mariner turns off topmarks, marks, and names alone" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Case = struct { vg: i64, vg2: i64 = 0, tgrp: ?i64 = null };
    const cases = [_]Case{
        .{ .vg = 27010 }, // a buoy
        .{ .vg = 27010, .vg2 = 27050 }, // its topmark
        .{ .vg = 34051, .vg2 = 90011 }, // the mark of accuracy of a danger
        .{ .vg = 27010, .vg2 = 90022 }, // the mark of dates of a buoy
        .{ .vg = 27010, .tgrp = 21 }, // the name of a buoy
        .{ .vg = 27010, .tgrp = 11 }, // an important text
        .{ .vg = 0 }, // no viewing group
        .{ .vg = 12210, .tgrp = 11 }, // the clearance of an overhead cable (11,15110)
    };
    const offs = [_]i32{ 27050, 90011, 90022, 21, 11, 27010, 15110, 12210 };
    const want = [offs.len][cases.len]bool{
        .{ true, false, true, true, true, true, true, true },
        .{ true, true, false, true, true, true, true, true },
        .{ true, true, true, false, true, true, true, true },
        .{ true, true, true, true, false, true, true, true },
        .{ true, true, true, true, true, true, true, true }, // important text stays
        .{ false, false, true, false, false, false, true, true },
        .{ true, true, true, true, true, true, true, true }, // the clearance is important text
        .{ true, true, true, true, true, true, true, false },
    };
    for (offs, want) |off, row| {
        const m = Settings{ .display_other = true, .viewing_groups_off = &.{off} };
        const groups = (try mariner.viewingGroupFilter(.{ .a = a }, &m)).?;
        const texts = try mariner.textGroupFilter(.{ .a = a }, &m);
        for (cases, row) |c, shows| {
            var props: std.json.ObjectMap = .empty;
            if (c.vg != 0) try props.put(a, "vg", .{ .integer = c.vg });
            if (c.vg2 != 0) try props.put(a, "vg2", .{ .integer = c.vg2 });
            if (c.tgrp) |g| try props.put(a, "tgrp", .{ .integer = g });
            errdefer std.debug.print("off={d} vg={d} vg2={d} tgrp={?d}\n", .{ off, c.vg, c.vg2, c.tgrp });
            const meta = rs.FeatureMeta{ .vg = c.vg, .vg2 = c.vg2 };
            const engine = visible(&meta, null, .at(15, 0), &m) and (if (c.tgrp) |g| textGroupVisible(g, &m) else true);
            try std.testing.expectEqual(shows, engine);
            const by_style = (try evalFilter(groups, &props)).bool and (c.tgrp == null or (try evalFilter(texts, &props)).bool);
            try std.testing.expectEqual(shows, by_style);
        }
    }
}

test "a part of a line on the safety contour shows only while that contour does not" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const meta = rs.FeatureMeta{ .class = "DEPCNT", .vg = 33020, .display_category = 1, .safety_over = .{ .lo = 5.4, .hi = 9.1, .valdco = 9.1 } };
    var props: std.json.ObjectMap = .empty;
    try props.put(a, "over_lo", .{ .float = 5.4 });
    try props.put(a, "over_hi", .{ .float = 9.1 });
    try props.put(a, "over_valdco", .{ .float = 9.1 });
    const Row = struct { contour: f64, off: ?[]const i32 = null, base: bool = true, shows: bool };
    for ([_]Row{
        .{ .contour = 9.1, .shows = false },
        .{ .contour = 6, .shows = false },
        .{ .contour = 5, .shows = true },
        .{ .contour = 10, .shows = true },
        .{ .contour = 9.1, .off = &.{13010}, .shows = true },
        .{ .contour = 9.1, .base = false, .shows = true },
    }) |row| {
        errdefer std.debug.print("{any}\n", .{row});
        const m = Settings{ .date_dependent = false, .safety_contour = row.contour, .viewing_groups_off = row.off, .display_base = row.base };
        try std.testing.expectEqual(row.shows, visible(&meta, null, .at(15, 0), &m));
        // The value of the contour stays beside the line of the safety contour.
        try std.testing.expectEqual(!row.shows, onlyLabel(&meta, .at(15, 0), &m));
        const filter = try mariner.safetyOverFilter(.{ .a = a }, &m);
        try std.testing.expectEqual(row.shows, if (filter) |f| (try evalFilter(f, &props)).bool else true);
    }
}

test "a part of a line below another one shows only while the viewing group of that one is off" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const meta = rs.FeatureMeta{ .class = "ACHARE", .vg = 26220, .vg_over = 25010 };
    var props: std.json.ObjectMap = .empty;
    try props.put(a, "class", .{ .string = "ACHARE" });
    try props.put(a, "vg", .{ .integer = 26220 });
    try props.put(a, "vg_over", .{ .integer = 25010 });
    const Row = struct { off: ?[]const i32, shows: bool };
    for ([_]Row{
        .{ .off = null, .shows = false },
        .{ .off = &.{27010}, .shows = false },
        .{ .off = &.{ 27010, 25010 }, .shows = true },
        .{ .off = &.{ 25010, 26220 }, .shows = false },
    }) |row| {
        errdefer std.debug.print("off={any}\n", .{row.off});
        const m = Settings{ .date_dependent = false, .viewing_groups_off = row.off };
        try std.testing.expectEqual(row.shows, visible(&meta, null, .at(15, 0), &m));
        var shows = true;
        for (try mariner.commonChartFilters(a, &m, null, 0)) |f| shows = shows and (try evalFilter(f, &props)).bool;
        try std.testing.expectEqual(row.shows, shows);
    }
}

test "a part of a line below one of another display category shows while that category is off" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const meta = rs.FeatureMeta{ .class = "FORSTC", .vg = 22220, .display_category = 1, .vg_over = 34010, .cat_over = 2 };
    var props: std.json.ObjectMap = .empty;
    try props.put(a, "class", .{ .string = "FORSTC" });
    try props.put(a, "display_category", .{ .integer = 1 });
    try props.put(a, "vg", .{ .integer = 22220 });
    try props.put(a, "vg_over", .{ .integer = 34010 });
    try props.put(a, "cat_over", .{ .integer = 2 });
    const Row = struct { other: bool, off: ?[]const i32 = null, shows: bool };
    for ([_]Row{
        .{ .other = true, .shows = false },
        .{ .other = false, .shows = true },
        .{ .other = true, .off = &.{34010}, .shows = true },
        .{ .other = false, .off = &.{34010}, .shows = true },
        .{ .other = false, .off = &.{27010}, .shows = true },
        .{ .other = true, .off = &.{27010}, .shows = false },
    }) |row| {
        errdefer std.debug.print("{any}\n", .{row});
        const m = Settings{ .date_dependent = false, .display_other = row.other, .viewing_groups_off = row.off };
        try std.testing.expectEqual(row.shows, visible(&meta, null, .at(15, 0), &m));
        var shows = true;
        for (try mariner.commonChartFilters(a, &m, null, 0)) |f| shows = shows and (try evalFilter(f, &props)).bool;
        try std.testing.expectEqual(row.shows, shows);
    }
}

test "a part over the radar below a line under it shows while an image is beneath the chart" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const meta = rs.FeatureMeta{ .class = "FORSTC", .vg = 12200, .display_category = 0, .display_plane = 1, .vg_over = 27060, .cat_over = 1, .radar_over = true };
    var props: std.json.ObjectMap = .empty;
    try props.put(a, "class", .{ .string = "FORSTC" });
    try props.put(a, "display_category", .{ .integer = 0 });
    try props.put(a, "vg", .{ .integer = 12200 });
    try props.put(a, "vg_over", .{ .integer = 27060 });
    try props.put(a, "cat_over", .{ .integer = 1 });
    try props.put(a, "radar_over", .{ .integer = 1 });
    const Row = struct { radar: bool = false, image: bool = false, standard: bool = true, shows: bool };
    for ([_]Row{
        .{ .shows = false },
        .{ .radar = true, .shows = true },
        .{ .image = true, .shows = true },
        .{ .standard = false, .shows = true },
    }) |row| {
        errdefer std.debug.print("{any}\n", .{row});
        const m = Settings{ .date_dependent = false, .display_standard = row.standard, .display_other = false, .radar_overlay = row.radar, .chart_over_image = row.image };
        try std.testing.expectEqual(row.shows, visible(&meta, null, .at(15, 0), &m));
        var shows = true;
        for (try mariner.commonChartFilters(a, &m, null, 0)) |f| shows = shows and (try evalFilter(f, &props)).bool;
        try std.testing.expectEqual(row.shows, shows);
    }
    // A part below a line of the same side stays hidden with an image too.
    var same = meta;
    same.radar_over = false;
    try std.testing.expect(!visible(&same, null, .at(15, 0), &.{ .date_dependent = false, .radar_overlay = true }));
}

test "a direction of buoyage shows, and the limits of the meta objects do not" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { class: []const u8, vg: i64, shows: bool }{
        .{ .class = "M_NSYS", .vg = 27040, .shows = true },
        .{ .class = "M_NSYS", .vg = 0, .shows = false },
        .{ .class = "M_COVR", .vg = 0, .shows = false },
        .{ .class = "BOYLAT", .vg = 27010, .shows = true },
    };
    for ([_]bool{ false, true }) |bounds| {
        const m = Settings{ .show_meta_bounds = bounds, .show_inform_callouts = true, .highlight_date_dependent = true, .date_dependent = false };
        const filters = try mariner.commonChartFilters(a, &m, null, 0);
        for (cases) |c| {
            const meta = rs.FeatureMeta{ .class = c.class, .vg = c.vg };
            try std.testing.expectEqual(c.shows or bounds, visible(&meta, null, .at(12, 0), &m));
            var props: std.json.ObjectMap = .empty;
            try props.put(a, "class", .{ .string = c.class });
            if (c.vg != 0) try props.put(a, "vg", .{ .integer = c.vg });
            var shows = true;
            for (filters) |f| shows = shows and (try evalFilter(f, &props)).bool;
            try std.testing.expectEqual(c.shows or bounds, shows);
        }
    }
}

test "an offset sign shows from its scale, and later when it is larger" {
    const t = std.testing;
    const meta = rs.FeatureMeta{ .class = "RESARE", .fit_scale = 30000, .fit_scale_turned = 20000 };
    for ([_]f64{ 1, 2 }) |size| {
        const s = Settings{ .size_scale = size, .north_up = true };
        for ([_]f64{ 30000, 30001, 15000, 15001 }) |denom| {
            const scale = Scale{ .denom = denom };
            try t.expectEqual(denom * size <= 30000, visible(&meta, "ACHRES51", scale, &s));
            // The one number for a host that culls by scale says the same.
            try t.expectEqual(denom * size <= 30000, scale.shows(scaleLimit(&meta, &s)));
        }
        try t.expect(visible(&meta, "ACHRES51", .{ .denom = 90000 }, &.{ .size_scale = size, .ignore_scamin = true }));
        // A host that can turn its view has the limit for each turn.
        try t.expectEqual(@as(?i64, if (size == 1) 20000 else 10000), scaleLimit(&meta, &.{ .size_scale = size }));
    }
    // The later one of the SCAMIN and the sign counts. A SCAMIN of 0 is no limit.
    for ([_][2]i64{ .{ 5000, 5000 }, .{ 90000, 20000 }, .{ 0, 20000 } }) |c|
        try t.expectEqual(@as(?i64, c[1]), scaleLimit(&.{ .fit_scale = 30000, .fit_scale_turned = 20000, .scamin = c[0] }, &.{}));
    try t.expectEqual(@as(?i64, 5000), scaleLimit(&.{ .scamin = 5000 }, &.{ .size_scale = 2 }));
}

test "the shallow water pattern follows its switch, its group, and the safety contour" {
    var m = Settings{ .safety_contour = 10 };
    try std.testing.expect(!shallowPattern(.{ .d1 = 0, .d2 = 5 }, &m)); // S-52: off by default
    m.shallow_pattern = true;
    try std.testing.expect(shallowPattern(.{ .d1 = 0, .d2 = 5 }, &m));
    try std.testing.expect(!shallowPattern(.{ .d1 = 10, .d2 = 20 }, &m));
    try std.testing.expect(mariner.shallowPatternOn(&m));
    m.viewing_groups_off = &.{ 13030, 90000 };
    try std.testing.expect(!mariner.shallowPatternOn(&m));
}

test "an object shows from its SCAMIN on, at the latitude of the view" {
    // The same zoom is a finer scale away from the equator, north and south alike.
    for ([_]f64{ 0, 39, 60, 70, -60 }) |lat| {
        // The zoom at which a view of this library is 1:30,000 there.
        const zoom = @import("style").scaminDisplayZoom(30_000, lat) + 1;
        try std.testing.expectApproxEqRel(@as(f64, 30_000), Scale.at(zoom, lat).denom, 1e-9);
        try std.testing.expect(Scale.at(zoom, lat).shows(30_000)); // at the number too
        try std.testing.expect(Scale.at(zoom + 0.01, lat).shows(30_000));
        try std.testing.expect(!Scale.at(zoom - 0.01, lat).shows(30_000));
    }
    try std.testing.expectApproxEqRel(Scale.at(12, 0).denom, 2 * Scale.at(12, 60).denom, 1e-9);
    try std.testing.expectApproxEqRel(Scale.at(12, 60).denom, Scale.at(12, -60).denom, 1e-12);
    const far = Scale.at(0, 0);
    try std.testing.expect(far.shows(null)); // no SCAMIN -> always
    try std.testing.expect(far.shows(0)); // degenerate 0 -> always
    try std.testing.expect(Scale.all.shows(1));
}

test "osclVisible: the X2 hatch never fires at/below 1x, fires from 2x" {
    // A 1:260000 cell bakes oscl = cscl / OVERSCALE_FACTOR (X2) = 130000 (see
    // bake_enc.overscaleGateDenom).
    const oscl: i64 = 130_000;
    try std.testing.expect(!osclVisible(oscl, .{ .denom = 400_000 }));
    try std.testing.expect(!osclVisible(oscl, .{ .denom = 260_000 }));
    // Between 1x and 2x: still no hatch (not yet grossly overscale, §10.1.10.2).
    try std.testing.expect(!osclVisible(oscl, .{ .denom = 190_000 }));
    // Exactly at 2x and past it: on ("by X2 or more").
    try std.testing.expect(osclVisible(oscl, .{ .denom = 130_000 }));
    try std.testing.expect(osclVisible(oscl, .{ .denom = 129_000 }));
    // Unknown scale never hatches.
    try std.testing.expect(!osclVisible(0, .{ .denom = 4000 }));
}

test "visible: the overscale hatch honours show_overscale + the oscl gate" {
    const m = Settings{};
    // Baked X2 gate denom for a 1:260000 cell (cscl/OVERSCALE_FACTOR = 130000).
    const hatch = rs.FeatureMeta{ .display_category = 0, .oscl = 130000, .overscale = true };
    try std.testing.expect(!visible(&hatch, null, .{ .denom = 200_000 }, &m)); // < 2x: no hatch
    try std.testing.expect(visible(&hatch, null, .{ .denom = 100_000 }, &m)); // grossly overscale: hatch shows
    const off = Settings{ .show_overscale = false };
    try std.testing.expect(!visible(&hatch, null, .{ .denom = 100_000 }, &off));
    // The debug toggle for SCAMIN leaves the warning and its gate as they are.
    const ign = Settings{ .ignore_scamin = true };
    try std.testing.expect(!visible(&hatch, null, .{ .denom = 200_000 }, &ign));
    try std.testing.expect(visible(&hatch, null, .{ .denom = 100_000 }, &ign));
    // An ordinary fill carrying the oscl TAG (not the hatch) is never oscl-gated.
    const fill = rs.FeatureMeta{ .display_category = 0, .oscl = 130000 };
    try std.testing.expect(visible(&fill, null, .{ .denom = 200_000 }, &m));
    try std.testing.expect(visible(&fill, null, .{ .denom = 100_000 }, &m));
}

test "viewingGroupVisible: deny-list, vg 0 always shows" {
    const off = [_]i32{ 21030, 26050 };
    try std.testing.expect(viewingGroupVisible(0, &off));
    try std.testing.expect(!viewingGroupVisible(21030, &off));
    try std.testing.expect(viewingGroupVisible(27010, &off));
    try std.testing.expect(viewingGroupVisible(21030, null)); // no list -> all on
}

test "visible combines gates + honours ignore_scamin" {
    const m = Settings{};
    const meta = rs.FeatureMeta{ .display_category = 1, .vg = 0, .scamin = 30000, .class = "BOYLAT" };
    try std.testing.expect(!visible(&meta, "BOYLAT01", .{ .denom = 40_000 }, &m)); // SCAMIN gates it
    try std.testing.expect(visible(&meta, "BOYLAT01", .{ .denom = 20_000 }, &m));
    const ig = Settings{ .ignore_scamin = true };
    try std.testing.expect(visible(&meta, "BOYLAT01", .{ .denom = 40_000 }, &ig));
}
