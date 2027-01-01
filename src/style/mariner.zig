//! mariner — the S-52 mariner display settings and the builders that turn those
//! settings into MapLibre expressions. This is the settings model, not a style
//! generator: maplibre.zig assembles the full style.json and calls these builders
//! for the mariner-driven parts.
//!
//! The settings drive SEABED01 depth shading, the sounding bold/faint split
//! (SNDFRM04), the danger-symbol safety swap (OBSTRN06/WRECKS05), contour label
//! units (SAFCON01), the per-scheme recolour (background/fills/lines/text + halos/
//! contour labels), and the display filters AND-ed onto every `source:"chart"`
//! layer (category + M_QUAL, band, boundary/point style, INFORM01/CHDATD01 callout
//! toggles, date validity, meta-bounds, text groups).
//!
//! Pure Zig (no libc): the host passes in the template + colortables bytes; the C
//! ABI wrapper lives in capi.zig. Colour `match` arms are emitted in sorted-token
//! order so the output is byte-stable across builds.

const std = @import("std");
const dates = @import("dates.zig");

const Value = std.json.Value;
const Array = std.json.Array;
const ObjectMap = std.json.ObjectMap;

const M_TO_FT: f64 = 3.280839895;
const FALLBACK = "#ff00ff";

// ---- public model --------------------------------------------------------

pub const Scheme = enum(c_int) { day = 0, dusk = 1, night = 2 };
pub const DepthUnit = enum(c_int) { meters = 0, feet = 1 };
pub const BoundaryStyle = enum(c_int) { symbolized = 0, plain = 1 }; // S-52 §8.6.1

/// The display options of the mariner. The defaults of the depths, the water
/// shades, the dangers, and the symbols are the ones of the S-101 Portrayal
/// Catalogue: the safety contour and the safety depth are 30 m, the water has
/// two shades, and the boundaries are plain. A host for smaller boats sets its
/// own values. With a safety contour of 30 m, a danger between 10 and 30 m has
/// the danger mark.
pub const Settings = struct {
    // -- colour scheme (S-52 day/dusk/night palette) --
    scheme: Scheme = .day,

    // -- depth (SEABED01, client-side shading; metres) --
    shallow_contour: f64 = 2.0,
    safety_contour: f64 = 30.0, // the mariner's own-ship safety contour
    deep_contour: f64 = 30.0,
    safety_depth: f64 = 30.0, // SNDFRM04 bold/faint sounding split
    four_shade_water: bool = false,
    depth_unit: DepthUnit = .meters,

    // -- display category (S-52 §10.3.4, multi-select) --
    display_base: bool = true,
    display_standard: bool = true,
    display_other: bool = false,

    // Spot soundings, independent of the category above (S-52 files SOUNDG under OTHER, but
    // every ECDIS — OpenCPN included — offers soundings as their own switch, and the everyday
    // setting is STANDARD + soundings ON). Without this a host that wants soundings has to
    // turn the whole OTHER category on and take the seabed, the cables and the rest of the
    // low-priority clutter with them. `null` = follow the display category, as before.
    show_soundings: ?bool = null,

    // -- overlays / opt-in markers (off by default) --
    /// A RADAR overlay is being drawn under/over the chart. This is what gates
    /// the S-101 DisplayPlane axis: S-52 PresLib §10.3.4.2 gives the OVERRADAR
    /// flag precedence over display priority "when the RADAR overlay is present
    /// on the ECDIS chart display" — and ONLY then. With no radar, DisplayPlane
    /// must not reorder anything, or an OverRadar feature climbs above every
    /// higher-priority one (a built-up area burying a light sector arc).
    radar_overlay: bool = false,
    /// CHART OVER PICTURE. A raster chart — satellite imagery the mariner
    /// supplied, or an RNC — is drawn BENEATH this one, and the chart's opaque
    /// area fills would hide all of it. With this set the water and land fills
    /// and the no-data background drop out, and everything the picture cannot
    /// carry stays: every depth contour (the safety contour with its emphasis),
    /// every point symbol, lights and their sectors, soundings, text, and every
    /// boundary already drawn as a line or a pattern.
    ///
    /// This is a REAL REDUCTION in what the chart tells a mariner — the
    /// colour-banded "is this water safe" read goes with the fills, leaving the
    /// safety contour to carry that message alone — so a host must show that it
    /// is on. It is not a host-side alpha: S-52 colours are specified values and
    /// blending them produces colours the spec does not name.
    chart_over_image: bool = false,
    data_quality: bool = false,
    show_inform_callouts: bool = false,
    show_meta_bounds: bool = false,
    /// The marks of dangers in unsafe water (ISODGR01). On at the start, so
    /// that a boat with a small draft sees a rock in shallow water (#112).
    show_isolated_dangers_shallow: bool = true,
    /// The shallow water pattern DIAMOND1 on each depth area that is not deeper
    /// than the safety contour (S-52 PresLib 10.5.7). S-52 has it off by default.
    shallow_pattern: bool = false,

    // -- overscale indication (S-52 §10.1.10, ON by default) --
    // AP(OVERSC01) vertical-line hatch over regions whose best displayed data is
    // enlarged past its compilation scale (the baked `oscl` gate). Toggling only
    // flips the `overscale` layer's visibility — the layer set is unchanged, so
    // the style-diff path emits one setLayoutProperty op.
    show_overscale: bool = true,

    // -- symbolization style --
    boundary_style: BoundaryStyle = .plain,
    simplified_points: bool = false,
    show_full_sector_lines: bool = false,

    // -- text groups (S-52 §14.5) --
    text_names: bool = true,
    show_light_descriptions: bool = true,
    text_other: bool = true,
    /// Labels in the form of the S-101 rules: "by" and "bn" before the name of a
    /// buoy and a beacon, and the seabed as an abbreviation ("S"). Off shows the
    /// name alone and the seabed in words ("sand"). The bake stores the two forms.
    official_text: bool = false,
    /// The mariner's label language, as an ISO 639-2 code. Empty draws the
    /// portrayed name. A code the chart states draws that language's name. Any
    /// other code still draws an S-57 national name, because S-57 records no
    /// language for NOBJNM and the adapter tags it `und`.
    ///
    /// The bake stores each language beside the portrayed name, so this
    /// switches without a re-bake.
    preferred_language: []const u8 = "",

    // -- viewing groups (S-52 §14.5, fine-grained per-VG control). A DENY-LIST: the
    // groups the mariner has turned OFF. null/empty = every viewing group shown
    // (default); a non-empty list hides features whose raw `vg` (the tile property,
    // already baked) is in the off-set and shows everything else — so any new
    // catalogue group defaults visible. Features without a `vg` always show. A symbol
    // can have a second group (`vg2`): 27050 hides the topmarks alone, 90011 the marks
    // of low accuracy, and 90022 the marks of dates. A text group (21 for the names of
    // aids) hides its texts; the important texts (11) always show. Matches the host's
    // `viewingGroupsOff` model.
    viewing_groups_off: ?[]const i32 = null,

    // -- date-dependent display (S-52 §10.4.1.1) --
    date_dependent: bool = true,
    // An object with dates shows SY(CHDATD01). With a viewing date, the objects
    // outside their dates do not show. With none ("", the default) every object
    // stays, so the mark is on by default.
    highlight_date_dependent: bool = true,
    date_view: []const u8 = "", // "YYYYMMDD", "today" (the clock of the host), or "" (no viewing date)
    /// The day of the host as YYYYMMDD, for a picture with a date_view of "today".
    /// A style takes the clock itself. 0 is not known, and hides nothing.
    today: u32 = 0,

    // -- The scale minimum (SCAMIN) off: S-52 PresLib 10.4.2 asks for this switch.
    // When true, no feature is hidden by its smallest scale. Below the band of its
    // chart a tile has the hidden features in layers of their own (mvt.FAR).
    ignore_scamin: bool = false,

    // -- gate SCAMIN with a live client-driven filter instead of per-value bucket
    // layers — NOT an S-52 display setting; a render-time transport flag the C ABI
    // carries to the style builder. When true, the style emits one
    // *_scamin layer per render-type (no minzoom buckets) and the client rewrites the
    // SCAMIN clause on boundary crossings. Default off = per-value buckets.
    scamin_filter_gate: bool = false,

    // -- physical-scale multiplier (host §4 _featureSizeScale) — NOT an S-52 setting;
    // a render-time transport flag applied to icon-size / line-width / text-size so
    // the host can match TRUE physical size from its calibrated CSS-pixel pitch.
    // 1.0 = catalogue sizes verbatim (byte-identical output).
    size_scale: f64 = 1.0,

    // -- per-category size multipliers (NOT S-52 settings) — an extra factor ON TOP
    // of size_scale for TEXT labels / SOUNDINGS only, so a mariner can enlarge just
    // those for legibility. Folded into the same device scale that sizes the glyph
    // AND its declutter box (and, for a sounding, the per-digit spacing), so the
    // enlarged mark still collides correctly — the thing that scales it is the thing
    // that declutters it. 1.0 = no extra scale (byte-identical output).
    text_size_scale: f64 = 1.0,
    sounding_size_scale: f64 = 1.0,

    // -- device pixels per reference pixel (HiDPI framebuffer density) — NOT an S-52
    // setting, and NOT a mariner preference: it describes the DISPLAY, where
    // size_scale describes the mariner's taste. The two multiply.
    //
    // It exists because the surface paths hand a host reference-px sizes for text and
    // symbols and let the host draw them; if the host then draws at 2x, the engine has
    // sized the collision boxes for glyphs half the size it actually paints, and a view
    // the engine decluttered cleanly comes out overlapping. Stating the density here
    // makes the engine size the glyph AND its declutter box in the SAME units the host
    // draws in, which is the only way the two can agree.
    //
    // The pixel outputs (png/pdf/canvas) do NOT read this: there the engine rasterizes
    // the pixels itself, so the density is already in the requested pixel dimensions
    // (PixelSurface.devScale folds in px_per_tile) and applying it again would
    // double-count. 1.0 = a 1x framebuffer (byte-identical output).
    device_scale: f64 = 1.0,

    // -- the view has north up, and it does not turn (NOT an S-52 setting). A sign beside
    // the middle of its area then needs room only on its own side of the area. Without it,
    // the sign must fit in each turn of the view, so it shows later. Pictures of this
    // library have north up and do not read it.
    north_up: bool = false,

    /// Is an image present beneath the chart? S-52 §10.3.4.2 gives the OVERRADAR
    /// flag precedence over display priority "when the RADAR overlay is present
    /// on the ECDIS chart display" — and ONLY then. A raster chart underneath is
    /// the same situation the clause describes, so both satisfy the gate, and
    /// `radar_overlay` keeps meaning radar rather than becoming the flag for
    /// every image.
    pub fn imageBeneath(self: Settings) bool {
        return self.radar_overlay or self.chart_over_image;
    }

    /// Whether an area fill of `class` drops out under chart-over-picture. Only
    /// the opaque water and land fills do: they are what hides the picture, and
    /// nothing else the chart draws is opaque enough to matter. Boundaries drawn
    /// as line or pattern — restricted areas, anchorages, traffic separation,
    /// the overscale hatch — are untouched, as are the contours, symbols,
    /// soundings and text that carry what the picture cannot.
    pub fn fillSuppressed(self: Settings, class: []const u8) bool {
        if (!self.chart_over_image) return false;
        for ([_][]const u8{ "DEPARE", "DRGARE", "UNSARE", "LNDARE" }) |c| {
            if (std.mem.eql(u8, class, c)) return true;
        }
        return false;
    }

    /// How far to dim a picture drawn beneath the chart, 0..1. Stated here so
    /// every host dims the same way: a daylight photograph at full brightness
    /// destroys the dark adaptation the dusk and night schemes exist to protect,
    /// and the chart drawn over it would be the only dark thing on a bright
    /// display.
    pub fn imageDim(self: Settings) f32 {
        return switch (self.scheme) {
            .day => 1.0,
            .dusk => 0.59,
            .night => 0.31,
        };
    }
};

// ---- expression DSL ---------------------------------------------------------

// nlohmann dumps a double with a decimal point always (10.0, not 10); Zig's {d}
// gives the shortest round-trip without a trailing ".0". Append ".0" when the
// shortest form looks like an integer, so the emitted numbers match the C++ output
// byte-for-byte. (inf/nan don't occur for contour/depth values.)
fn fmtFloat(a: std.mem.Allocator, x: f64) ![]const u8 {
    const s = try std.fmt.allocPrint(a, "{d}", .{x});
    for (s) |c| switch (c) {
        '.', 'e', 'E', 'n', 'i' => return s, // already a float / inf / nan form
        else => {},
    };
    return std.fmt.allocPrint(a, "{s}.0", .{s});
}

// Small builder over an arena: every helper allocates its Value nodes here.
pub const B = struct {
    a: std.mem.Allocator,

    fn s(_: B, str: []const u8) Value {
        return .{ .string = str };
    }
    fn int(_: B, n: i64) Value {
        return .{ .integer = n };
    }
    fn boolean(_: B, v: bool) Value {
        return .{ .bool = v };
    }
    fn flt(b: B, x: f64) !Value {
        return .{ .number_string = try fmtFloat(b.a, x) };
    }
    fn arr(b: B, items: []const Value) !Value {
        var list = Array.init(b.a);
        try list.appendSlice(items);
        return .{ .array = list };
    }
    fn get(b: B, prop: []const u8) !Value {
        return b.arr(&.{ b.s("get"), b.s(prop) });
    }
    fn coalesce(b: B, expr: Value, fallback: Value) !Value {
        return b.arr(&.{ b.s("coalesce"), expr, fallback });
    }
};

/// A sign beside the middle of its area shows only where it lies in the area
/// (scene/sign_fit.zig). `fz` is the zoom from which a sign of the normal size does
/// with north up, and `fzt` with any turn of the map: a filter cannot ask for the turn.
/// A sign of two times the size has two times the offset, so it shows a zoom later.
pub fn signFits(b: B, m: *const Settings, size_scale: f64) !Value {
    const from = try b.coalesce(try b.get(if (m.north_up) "fz" else "fzt"), b.int(-99));
    const zoom = try b.arr(&.{b.s("zoom")});
    if (size_scale == 1) return b.arr(&.{ b.s("<="), from, zoom });
    const later = try b.flt(std.math.log2(size_scale));
    return b.arr(&.{ b.s("<="), try b.arr(&.{ b.s("+"), from, later }), zoom });
}

// ---- colour resolution ------------------------------------------------------

fn lessStr(_: void, l: []const u8, r: []const u8) bool {
    return std.mem.lessThan(u8, l, r);
}

// Resolve a colour-token-valued expression to an RGB for the active scheme:
// ["match", tokenExpr, TOK,hex, …(sorted), fallback]. Palette keys are emitted in
// sorted order to mirror nlohmann's std::map iteration (byte-equal arms).
pub fn colorMatch(b: B, tokenExpr: Value, palette: *const ObjectMap, fallback: []const u8) !Value {
    var list = Array.init(b.a);
    try list.append(b.s("match"));
    try list.append(tokenExpr);
    const keys = try b.a.dupe([]const u8, palette.keys());
    std.mem.sort([]const u8, keys, {}, lessStr);
    for (keys) |k| {
        try list.append(b.s(k));
        try list.append(palette.get(k).?);
    }
    try list.append(b.s(fallback));
    return .{ .array = list };
}

// Fill colour for a colour token that may carry a ",<transparency>" suffix — S-101
// ColorFill emits "TOKEN,transparency", where 0 is opaque and 1 is clear (e.g. TRFCF,0.75 traffic-separation zones; CHGRF,0.5; NODTA,0.5).
// Match the palette on the BASE token (else "TRFCF,0.75" != "TRFCF" -> opaque fallback)
// and fold 1 - transparency into an rgba fill-colour (fill-opacity isn't data-driven in
// MapLibre; fill-color is). A token with no comma is matched whole (no regression).
pub fn colorTokenFill(b: B, prop: []const u8, palette: *const ObjectMap) !Value {
    const ct = try b.coalesce(try b.get(prop), b.s(""));
    const var_ct = try b.arr(&.{ b.s("var"), b.s("ct") });
    const var_ci = try b.arr(&.{ b.s("var"), b.s("ci") });
    const var_c = try b.arr(&.{ b.s("var"), b.s("c") });
    const ci_expr = try b.arr(&.{ b.s("index-of"), b.s(","), var_ct });
    // no comma -> match the whole token (to-color unifies the case branch types)
    const no_alpha = try b.arr(&.{ b.s("to-color"), try colorMatch(b, var_ct, palette, FALLBACK) });
    // comma -> match the base token, fold the numeric suffix into rgba alpha
    const base = try b.arr(&.{ b.s("slice"), var_ct, b.int(0), var_ci });
    const c_color = try b.arr(&.{ b.s("to-color"), try colorMatch(b, base, palette, FALLBACK) });
    const r = try b.arr(&.{ b.s("at"), b.int(0), try b.arr(&.{ b.s("to-rgba"), var_c }) });
    const g = try b.arr(&.{ b.s("at"), b.int(1), try b.arr(&.{ b.s("to-rgba"), var_c }) });
    const bl = try b.arr(&.{ b.s("at"), b.int(2), try b.arr(&.{ b.s("to-rgba"), var_c }) });
    const ci1 = try b.arr(&.{ b.s("+"), var_ci, b.int(1) });
    const transparency = try b.arr(&.{ b.s("to-number"), try b.arr(&.{ b.s("slice"), var_ct, ci1 }) });
    const alpha = try b.arr(&.{ b.s("-"), b.int(1), transparency });
    const rgba = try b.arr(&.{ b.s("rgba"), r, g, bl, alpha });
    const alpha_branch = try b.arr(&.{ b.s("let"), b.s("c"), c_color, rgba });
    const lt0 = try b.arr(&.{ b.s("<"), var_ci, b.int(0) });
    const case_expr = try b.arr(&.{ b.s("case"), lt0, no_alpha, alpha_branch });
    // NEST the lets: the inner "ci" binding references var "ct" from the OUTER let's
    // scope. MapLibre forbids a binding from referencing a SIBLING binding — a flat
    // ["let","ct",..,"ci",<uses var ct>,..] fails at runtime with "Unknown variable ct".
    const inner = try b.arr(&.{ b.s("let"), b.s("ci"), ci_expr, case_expr });
    return b.arr(&.{ b.s("let"), b.s("ct"), ct, inner });
}

// A single resolved colour token for the scheme (concrete value).
pub fn token(palette: *const ObjectMap, name: []const u8, fallback: []const u8) []const u8 {
    if (palette.get(name)) |v| if (v == .string) return v.string;
    return fallback;
}

pub fn lineColor(b: B, palette: *const ObjectMap) !Value {
    return colorMatch(b, try b.coalesce(try b.get("color_token"), b.s("")), palette, FALLBACK);
}

// The color of a text: the token of its feature in the palette of the hour, or else
// the black of that palette, which is a gray at dusk and at night.
pub fn textColor(b: B, palette: *const ObjectMap) !Value {
    return colorMatch(b, try b.coalesce(try b.get("color_token"), b.s("")), palette, token(palette, "CHBLK", "#000000"));
}

pub fn textHaloColor(b: B, scheme: Scheme) Value {
    return b.s(if (scheme == .day) "rgba(255,255,255,0.9)" else "rgba(0,0,0,0.85)");
}

// The number on a depth contour, as render/resolve.zig contourNumber: the catalogue
// draws it in SNDG2, and by day tile57 uses the gray of the contour itself.
pub fn contourLabelColor(b: B, scheme: Scheme, palette: *const ObjectMap) Value {
    return b.s(if (scheme == .day) token(palette, "CHGRD", "#5a5a44") else token(palette, "SNDG2", "#5a5a44"));
}

// ---- depth shading (SEABED01) ----------------------------------------------

/// A contour of the mariner as the depth tests of the tiles compare it. The
/// tiles have `drval1` and `drval2` as 32-bit floats, so the contour is rounded
/// the same way. Without it a depth of 3.6 m reads as 3.5999999, and an area
/// from 3.6 m is not as deep as a contour of 3.6 m.
pub fn tileDepth(x: f64) f64 {
    if (!std.math.isFinite(x)) return x;
    return @as(f32, @floatCast(x));
}

// DRVAL1/DRVAL2 vs the mariner's contours -> a depth colour token. Deepest band
// first (first match in a `case` wins). `>= X && > X` on both bounds per spec.
pub fn seabedTokenExpr(b: B, m: *const Settings) !Value {
    const d1 = try b.coalesce(try b.get("drval1"), b.int(-1));
    const d2 = try b.coalesce(try b.get("drval2"), b.int(0));
    const band = struct {
        fn make(bb: B, dd1: Value, dd2: Value, x: f64) !Value {
            const ge = try bb.arr(&.{ bb.s(">="), dd1, try bb.flt(tileDepth(x)) });
            const gt = try bb.arr(&.{ bb.s(">"), dd2, try bb.flt(tileDepth(x)) });
            return bb.arr(&.{ bb.s("all"), ge, gt });
        }
    }.make;
    if (!m.four_shade_water) {
        return b.arr(&.{
            b.s("case"),
            try band(b, d1, d2, m.safety_contour),
            b.s("DEPDW"),
            try band(b, d1, d2, 0.0),
            b.s("DEPVS"),
            b.s("DEPIT"),
        });
    }
    // shallow <= safety <= deep, per S-52 — see resolve.seabedToken (the
    // engine twin of this expression; keep the two in step).
    const eff_deep = @max(m.deep_contour, m.safety_contour);
    const eff_shallow = @min(m.shallow_contour, m.safety_contour);
    return b.arr(&.{
        b.s("case"),
        try band(b, d1, d2, eff_deep),
        b.s("DEPDW"),
        try band(b, d1, d2, m.safety_contour),
        b.s("DEPMD"),
        try band(b, d1, d2, eff_shallow),
        b.s("DEPMS"),
        try band(b, d1, d2, 0.0),
        b.s("DEPVS"),
        b.s("DEPIT"),
    });
}

// SEABED01 shallow water (S-52 10.5.7): a depth area that is not deeper than
// the safety contour gets the DIAMOND1 pattern. The test is the safety band
// of seabedTokenExpr, negated: `drval1 >= safety && drval2 > safety` is safe
// water. The engine twin is resolve.seabedShallow; keep the two in step.
pub fn seabedShallowFilter(b: B, m: *const Settings) !Value {
    const d1 = try b.coalesce(try b.get("drval1"), b.int(-1));
    const d2 = try b.coalesce(try b.get("drval2"), b.int(0));
    const safe = try b.arr(&.{
        b.s("all"),
        try b.arr(&.{ b.s(">="), d1, try b.flt(tileDepth(m.safety_contour)) }),
        try b.arr(&.{ b.s(">"), d2, try b.flt(tileDepth(m.safety_contour)) }),
    });
    return b.arr(&.{
        b.s("all"),
        try b.arr(&.{ b.s("has"), b.s("drval1") }),
        try b.arr(&.{ b.s("!"), safe }),
    });
}

/// The viewing group of a direction of buoyage (S-101 LocalDirectionOfBuoyage).
/// The other drawings of M_NSYS are limits of the meta object, with no group.
pub const VG_BUOYAGE_DIRECTION = 27040;

/// The shallow water pattern shows: its switch is on, and its viewing group is
/// not off.
pub fn shallowPatternOn(m: *const Settings) bool {
    if (!m.shallow_pattern) return false;
    for (m.viewing_groups_off orelse return true) |g| if (g == 90000) return false;
    return true;
}

// The safety contour lines (S-101 DEPARE03) for the live safety contour: the
// contour of the edge has the value, or one side is safe and the other is not.
// A line with no safety_lo has land on its unsafe side. The engine twin is
// SafetyEdge.shows in render/surface.zig; keep the two in step.
pub fn safetyEdgeFilter(b: B, m: *const Settings) !Value {
    return safetyRange(b, m, "valdco", "safety_lo", "safety_hi");
}

fn safetyRange(b: B, m: *const Settings, valdco: []const u8, lo: []const u8, hi: []const u8) !Value {
    // To 0.001 mm: a host that calculates 12 ft gets 3.6576000000000004 m.
    const safety = try b.flt(dangerMetres(m.safety_contour));
    return b.arr(&.{
        b.s("any"),
        try b.arr(&.{ b.s("=="), try b.get(valdco), safety }),
        try b.arr(&.{
            b.s("all"),
            try b.arr(&.{ b.s("<"), try b.coalesce(try b.get(lo), b.int(-1_000_000)), safety }),
            try b.arr(&.{ b.s(">="), try b.coalesce(try b.get(hi), b.int(-1_000_000)), safety }),
        }),
    });
}

/// The viewing group of the safety contour (S-101 DEPARE03).
pub const VG_SAFETY_CONTOUR: i32 = 13010;

// A part of a line on the edge of the safety contour shows only while that contour does
// not. Null when the contour never shows. The label of a depth contour does not take this
// filter. The engine twin is belowSafetyContour in render/resolve.zig.
pub fn safetyOverFilter(b: B, m: *const Settings) !?Value {
    if (!m.display_base) return null;
    if (m.viewing_groups_off) |off| if (std.mem.indexOfScalar(i32, off, VG_SAFETY_CONTOUR) != null) return null;
    return try b.arr(&.{
        b.s("any"),
        try b.arr(&.{ b.s("!"), try b.arr(&.{ b.s("has"), b.s("over_hi") }) }),
        try b.arr(&.{ b.s("!"), try safetyRange(b, m, "over_valdco", "over_lo", "over_hi") }),
    });
}

/// The viewing group of an isolated danger in safe water (S-101 UDWHAZ05).
pub const VG_ISOLATED_DANGER: i32 = 14010;

/// The viewing groups of the dangers in unsafe water (S-101 UDWHAZ05).
pub const VG_SHALLOW_DANGERS = [_]i32{ 24020, 24050 };

// The dangers in unsafe water. They have a switch of their own, so they show with
// the Standard display off too. The engine twin is liveCategory in
// render/resolve.zig.
fn shallowDangers(b: B) !Value {
    var groups = Array.init(b.a);
    for (VG_SHALLOW_DANGERS) |vg| try groups.append(b.int(vg));
    return b.arr(&.{ b.s("in"), try b.coalesce(try b.get("vg"), b.int(0)), try b.arr(&.{ b.s("literal"), .{ .array = groups } }) });
}

/// A setting of the mariner as the depth of a danger is compared with it. The
/// engine twin is Danger.metres in render/surface.zig.
fn dangerMetres(setting: f64) f64 {
    return @round(setting * 1e6) / 1e6;
}

// The marks of a danger show only for the settings of their result: `danger` is
// 1 for a danger below the safety contour or in unsafe water, 2 for one in safe
// water, and 3 for one in unsafe water when the mariner shows these. The marks
// with `danger_deep` are for one side of the safety depth too. A feature with no
// `danger`, or with 0, always passes. The engine twin is Danger.shows in
// render/surface.zig; keep the two in step.
pub fn dangerFilter(b: B, m: *const Settings) !Value {
    const contour = try b.flt(dangerMetres(m.safety_contour));
    const water = try b.coalesce(try b.get("danger_hi"), b.int(1_000_000));
    const unsafe = if (m.show_isolated_dangers_shallow)
        try b.arr(&.{ b.s("case"), try b.arr(&.{ b.s(">="), water, b.int(0) }), b.int(3), b.int(1) })
    else
        b.int(1);
    const result = try b.arr(&.{
        b.s("case"),
        try b.arr(&.{ b.s(">"), try b.coalesce(try b.get("danger_lo"), b.int(-1_000_000)), contour }),
        b.int(1),
        try b.arr(&.{ b.s(">="), water, contour }),
        b.int(2),
        unsafe,
    });
    const below = try b.arr(&.{
        b.s("case"),
        try b.arr(&.{ b.s(">"), try b.coalesce(try b.get("danger_lo"), b.int(-1_000_000)), try b.flt(dangerMetres(m.safety_depth)) }),
        b.int(1),
        b.int(0),
    });
    return b.arr(&.{
        b.s("any"),
        try b.arr(&.{ b.s("=="), try b.coalesce(try b.get("danger"), b.int(0)), b.int(0) }),
        try b.arr(&.{
            b.s("all"),
            try b.arr(&.{ b.s("=="), try b.get("danger"), result }),
            try b.arr(&.{
                b.s("any"),
                try b.arr(&.{ b.s("!"), try b.arr(&.{ b.s("has"), b.s("danger_deep") }) }),
                try b.arr(&.{ b.s("=="), try b.get("danger_deep"), below }),
            }),
        }),
    });
}

// A danger of a tile that is older than tile57/4: the tile has no `danger`, so it
// cannot tell an isolated danger from another one. Its marks then pass the gates
// that hide an object, for each depth not below the safety contour and for no
// depth. The engine twin is Danger.mustShow in render/surface.zig.
pub fn dangerMustShow(b: B, m: *const Settings) !Value {
    const depth = try b.coalesce(try b.get("danger_depth"), try b.coalesce(try b.get("depth"), b.int(-1_000_000)));
    const classes = try b.arr(&.{ b.s("OBSTRN"), b.s("WRECKS"), b.s("UWTROC"), b.s("Obstruction"), b.s("Wreck"), b.s("UnderwaterAwashRock") });
    return b.arr(&.{
        b.s("all"),
        try b.arr(&.{ b.s("match"), try b.coalesce(try b.get("class"), b.s("")), classes, b.boolean(true), b.boolean(false) }),
        try b.arr(&.{ b.s("!"), try b.arr(&.{ b.s("has"), b.s("danger") }) }),
        try b.arr(&.{ b.s("!"), try b.arr(&.{ b.s("has"), b.s("text") }) }),
        try b.arr(&.{ b.s("<="), depth, try b.flt(dangerMetres(m.safety_contour)) }),
        try b.arr(&.{
            b.s("!"),
            try b.arr(&.{ b.s("in"), try b.coalesce(try b.get("symbol_name"), b.s("")), try b.arr(&.{ b.s("literal"), try b.arr(&.{ b.s("INFORM01"), b.s("CHDATD01") }) }) }),
        }),
    });
}

// A zone of bathymetric data quality shows only for a safety contour in its
// depth range (S-101 QualityOfBathymetricData). A feature with no range has no
// limit. The engine twin is ZoneRange.shows in render/surface.zig; keep the two
// in step.
pub fn zoneFilter(b: B, m: *const Settings) !Value {
    const contour = try b.flt(@ceil(m.safety_contour * 10) / 10);
    return b.arr(&.{
        b.s("all"),
        try b.arr(&.{ b.s("<="), try b.coalesce(try b.get("zone_lo"), b.int(-1_000_000)), contour }),
        try b.arr(&.{ b.s(">="), try b.coalesce(try b.get("zone_hi"), b.int(1_000_000)), contour }),
    });
}

// Fill colour for the `areas` layer: depth areas (carry drval1) shade live via
// SEABED01; everything else uses its baked colour token.
pub fn areasFillColor(b: B, palette: *const ObjectMap, m: *const Settings) !Value {
    return b.arr(&.{
        b.s("case"),
        try b.arr(&.{ b.s("has"), b.s("drval1") }),
        try colorMatch(b, try seabedTokenExpr(b, m), palette, FALLBACK),
        try colorTokenFill(b, "color_token", palette),
    });
}

// ---- icon / label image expressions ----------------------------------------

// SNDFRM04: a sounding <= the live safety depth uses the bold SOUNDS glyphs, else
// the faint SOUNDG glyphs. The safety split compares the raw metres `depth` (S-52
// metres); when the mariner selects feet, the displayed digits come from the baked
// whole-feet glyph variant (sym_s_ft/sym_g_ft) instead — a recreational unit option,
// not ECDIS (see scene.appendSoundingProps), mirroring contourLabelField.
pub fn soundingsIconImage(b: B, m: *const Settings) !Value {
    const ss = if (m.depth_unit == .feet) "sym_s_ft" else "sym_s";
    const sg = if (m.depth_unit == .feet) "sym_g_ft" else "sym_g";
    const depthLE = try b.arr(&.{ b.s("<="), try b.coalesce(try b.get("depth"), b.int(0)), try b.flt(m.safety_depth) });
    return b.arr(&.{
        b.s("case"),
        try b.arr(&.{ b.s("has"), b.s(ss) }),
        try b.arr(&.{ b.s("case"), depthLE, try b.get(ss), try b.get(sg) }),
        try b.get("symbol_names"),
    });
}

// OBSTRN07/WRECKS05: a danger symbol deeper than the live safety depth swaps to
// the less-prominent DANGER02 (sym_deep). The image name is the S-101 symbol ID.
//
// A depth-contour label rides this layer too, as the composed SAFCON glyph run
// its unit calls for — safcon in metres, safcon_ft in feet, the same swap
// soundingsIconImage makes between sym_s and sym_s_ft. symbol_name carries the
// metric run, so a chart baked before the feet run existed still draws its
// label rather than nothing.
pub fn pointSymbolImage(b: B, m: *const Settings) !Value {
    const contour = if (m.depth_unit == .feet) "safcon_ft" else "safcon";
    return b.arr(&.{
        b.s("case"),
        try b.arr(&.{ b.s("has"), b.s(contour) }),
        try b.get(contour),
        try b.arr(&.{
            b.s("all"),
            try b.arr(&.{ b.s("has"), b.s("sym_deep") }),
            try b.arr(&.{ b.s(">"), try b.coalesce(try b.get("danger_depth"), b.int(0)), try b.flt(m.safety_depth) }),
        }),
        try b.get("sym_deep"),
        try b.get("symbol_name"),
    });
}

// SAFCON01: the depth-contour value label, as sndfrm.contourText writes it. Metres have
// their tenth below 31 m (a contour of 2 fathoms is 3.6 m) and are whole from there on.
// Feet is a CONVERSION shown as WHOLE feet. Both are TRUNCATED, never rounded up: a 2 m
// contour reads "6" ft (6.56), not "7", and a 3.6 m contour never reads "4". A depth
// always errs shallow (toward the surface), the safe direction.
pub fn contourLabelField(b: B, m: *const Settings) !Value {
    const v = if (m.depth_unit == .feet)
        try b.arr(&.{ b.s("floor"), try b.arr(&.{ b.s("+"), try b.arr(&.{ b.s("*"), try b.get("valdco"), try b.flt(M_TO_FT) }), try b.flt(1e-6) }) })
    else
        try b.arr(&.{
            b.s("case"),
            try b.arr(&.{ b.s("<"), try b.get("valdco"), b.int(31) }),
            try b.arr(&.{ b.s("/"), try b.arr(&.{ b.s("floor"), try b.arr(&.{ b.s("+"), try b.arr(&.{ b.s("*"), try b.get("valdco"), b.int(10) }), try b.flt(1e-6) }) }), b.int(10) }),
            try b.arr(&.{ b.s("floor"), try b.get("valdco") }),
        });
    return b.arr(&.{
        b.s("case"),
        try b.arr(&.{ b.s("has"), b.s("valdco") }),
        try b.arr(&.{ b.s("to-string"), v }),
        b.s(""),
    });
}

// The label text-field. The bake stores twins beside the portrayed string:
// text_ft, a dredged area's depth in feet, and one text_<lang> per language the
// chart states. With `official_text`, text_official and text_official_<lang>
// come before the text that they are the official form of. Each setting reads its
// twin and falls back to `text`, so a chart baked before a twin existed still
// labels.
//
// A feature has at most one of the two kinds, so their relative order in the
// coalesce has no effect.
pub fn labelTextField(b: B, m: *const Settings) !Value {
    var terms: [9]Value = undefined;
    var n: usize = 0;
    terms[n] = b.s("coalesce");
    n += 1;
    if (m.preferred_language.len > 0) {
        // The chart's own language first, then an S-57 national name, which
        // states no language. The key is allocated, because the expression
        // holds the slice after this returns.
        const key = try std.fmt.allocPrint(b.a, "text_{s}", .{m.preferred_language});
        if (m.official_text) {
            terms[n] = try b.get(try std.fmt.allocPrint(b.a, "text_official_{s}", .{m.preferred_language}));
            n += 1;
        }
        terms[n] = try b.get(key);
        n += 1;
        if (m.official_text) {
            terms[n] = try b.get("text_official_und");
            n += 1;
        }
        terms[n] = try b.get("text_und");
        n += 1;
    }
    if (m.depth_unit == .feet) {
        terms[n] = try b.get("text_ft");
        n += 1;
    }
    if (m.official_text) {
        terms[n] = try b.get("text_official");
        n += 1;
    }
    terms[n] = try b.get("text");
    n += 1;
    terms[n] = b.s(""); // coalesce always yields a value
    n += 1;
    return b.arr(terms[0..n]);
}

// ---- client-side display filters -------------------------------------------

/// True when `class` is the data-quality meta feature the overlay toggle gates.
///
/// S-101 renames M_QUAL to QualityOfBathymetricData, and a native S-101 chart
/// puts that name on the feature, so a gate that reads the S-57 acronym alone
/// leaves the overlay drawn on an S-101 chart with the toggle off. The other
/// two quality classes S-101 renames, QualityOfNonBathymetricData (M_ACCY) and
/// QualityOfSurvey (M_SREL), ride the display category on both standards.
pub fn isDataQuality(class: []const u8) bool {
    return std.mem.eql(u8, class, "M_QUAL") or
        std.mem.eql(u8, class, "QualityOfBathymetricData");
}

/// The classes of a spot sounding: the S-57 acronym, and the S-101 name that a
/// native S-101 chart has.
pub const SOUNDING_CLASSES = [_][]const u8{ "SOUNDG", "Sounding" };

/// True when `class` is a spot sounding, which has a switch of its own. The
/// depth of a danger is no spot sounding: it shows with the danger.
pub fn isSounding(class: []const u8) bool {
    for (SOUNDING_CLASSES) |c| if (std.mem.eql(u8, class, c)) return true;
    return false;
}

// Display category (S-52 §10.3.4) + M_QUAL data-quality overlay + the switch of
// the spot soundings. render/resolve.zig categoryVisible is the same gate for the
// native surfaces.
//
// Reads `display_category` (the always-present int the bake emits; no tile
// carries a `cat` property) and the tile57/3 precompute `mq` (1 on M_QUAL, replacing the class string compare).
pub fn categoryFilter(b: B, m: *const Settings) !Value {
    var en = Array.init(b.a);
    if (m.display_base) try en.append(b.int(0));
    if (m.display_standard) try en.append(b.int(1));
    if (m.display_other) try en.append(b.int(2));
    const cat = try b.coalesce(try b.get("display_category"), b.int(1));
    const inCat = try b.arr(&.{ b.s("in"), cat, try b.arr(&.{ b.s("literal"), .{ .array = en } }) });
    const isQual = try b.arr(&.{ b.s("=="), try b.get("mq"), b.int(1) });
    const gate = if (m.data_quality)
        try b.arr(&.{ b.s("any"), isQual, try b.arr(&.{ b.s("all"), inCat, try b.arr(&.{ b.s("!"), isQual }) }) })
    else
        try b.arr(&.{ b.s("all"), inCat, try b.arr(&.{ b.s("!"), isQual }) });
    // Spot soundings have their own switch. When the host sets it, it replaces
    // the category gate for the classes of isSounding. Unset adds no clause, so
    // a sounding follows its category.
    const on = m.show_soundings orelse return gate;
    var classes = Array.init(b.a);
    for (SOUNDING_CLASSES) |c| try classes.append(b.s(c));
    const class = try b.coalesce(try b.get("class"), b.s(""));
    const sounding = try b.arr(&.{ b.s("in"), class, try b.arr(&.{ b.s("literal"), .{ .array = classes } }) });
    if (on) return b.arr(&.{ b.s("any"), sounding, gate });
    return b.arr(&.{ b.s("all"), try b.arr(&.{ b.s("!"), sounding }), gate });
}

// NOAA band visibility: show a feature only if its baked `band` rank is enabled.
pub fn bandFilter(b: B, enabled: []const i32) !Value {
    var en = Array.init(b.a);
    for (enabled) |r| try en.append(b.int(r));
    return b.arr(&.{ b.s("in"), try b.coalesce(try b.get("band"), b.int(0)), try b.arr(&.{ b.s("literal"), .{ .array = en } }) });
}

// Boundary symbolization (S-52 §8.6.1): show common (2) + the active style.
pub fn boundaryFilter(b: B, m: *const Settings) !Value {
    const rank: i64 = if (m.boundary_style == .plain) 0 else 1;
    return b.arr(&.{
        b.s("in"),
        try b.coalesce(try b.get("bnd"), b.int(2)),
        try b.arr(&.{ b.s("literal"), try b.arr(&.{ b.int(2), b.int(rank) }) }),
    });
}

// Point-symbol style (S-52 §11.2.2): show common (2) + the active style.
pub fn pointStyleFilter(b: B, m: *const Settings) !Value {
    const rank: i64 = if (m.simplified_points) 1 else 0;
    return b.arr(&.{
        b.s("in"),
        try b.coalesce(try b.get("pts"), b.int(2)),
        try b.arr(&.{ b.s("literal"), try b.arr(&.{ b.int(2), b.int(rank) }) }),
    });
}

// Sector-leg length (S-52 §12.2.4 full sector lines): show common (2) + the
// active length. A pre-sect bake carries no tag and coalesces to 2, so its
// 25 mm legs keep drawing whichever way the switch stands.
pub fn sectorFilter(b: B, m: *const Settings) !Value {
    const rank: i64 = if (m.show_full_sector_lines) 1 else 0;
    return b.arr(&.{
        b.s("in"),
        try b.coalesce(try b.get("sect"), b.int(2)),
        try b.arr(&.{ b.s("literal"), try b.arr(&.{ b.int(2), b.int(rank) }) }),
    });
}

// S-52 §14.5 text-group selection. Important text (11) is always on.
pub fn textGroupFilter(b: B, m: *const Settings) !Value {
    const g = try b.coalesce(try b.get("tgrp"), b.int(-1));
    const namedSet = struct {
        fn make(bb: B) !Value {
            return bb.arr(&.{ bb.int(21), bb.int(26), bb.int(29) });
        }
    }.make;
    var any = Array.init(b.a);
    try any.append(b.s("any"));
    try any.append(try b.arr(&.{ b.s("=="), g, b.int(11) })); // important — always on
    if (m.text_names)
        try any.append(try b.arr(&.{ b.s("match"), g, try namedSet(b), b.boolean(true), b.boolean(false) }));
    if (m.show_light_descriptions)
        try any.append(try b.arr(&.{ b.s("=="), g, b.int(23) }));
    if (m.text_other)
        try any.append(try b.arr(&.{
            b.s("all"),
            try b.arr(&.{ b.s("!="), g, b.int(11) }),
            try b.arr(&.{ b.s("!="), g, b.int(23) }),
            try b.arr(&.{ b.s("match"), g, try namedSet(b), b.boolean(false), b.boolean(true) }),
        }));
    const off = m.viewing_groups_off orelse return .{ .array = any };
    if (off.len == 0) return .{ .array = any };
    // A text group is a viewing group too, so the deny-list also turns it off.
    return b.arr(&.{
        b.s("all"),
        .{ .array = any },
        try b.arr(&.{ b.s("any"), try b.arr(&.{ b.s("=="), g, b.int(11) }), try groupOn(b, "tgrp", off) }),
    });
}

// S-52 §14.5 fine-grained viewing-group selection — a DENY-LIST (the host's
// `viewingGroupsOff` model). null/empty off-set =>
// no filter (every group shown). Otherwise a feature shows iff none of its
// groups is in the off-set: `vg`, and the second group `vg2` of a symbol. A
// feature with no group (unbanded) always shows, and any group the host didn't
// list stays visible. The text groups are in textGroupFilter.
pub fn viewingGroupFilter(b: B, m: *const Settings) !?Value {
    const off = m.viewing_groups_off orelse return null;
    if (off.len == 0) return null;
    return try b.arr(&.{ b.s("all"), try groupOn(b, "vg", off), try groupOn(b, "vg2", off) });
}

fn groupOn(b: B, prop: []const u8, off: []const i32) !Value {
    var en = Array.init(b.a);
    for (off) |v| try en.append(b.int(v));
    return b.arr(&.{
        b.s("any"),
        try b.arr(&.{ b.s("!"), try b.arr(&.{ b.s("has"), b.s(prop) }) }),
        try b.arr(&.{ b.s("!"), try b.arr(&.{ b.s("in"), try b.get(prop), try b.arr(&.{ b.s("literal"), .{ .array = en } }) }) }),
    });
}

// Date-dependent display (S-52 §10.4.1.1): dates.Range.holds as an expression.
// `today` is "YYYYMMDD".
pub fn dateFilter(b: B, today_str: []const u8) !Value {
    const mmdd = if (today_str.len >= 8) today_str[4..] else today_str;
    const T = try b.arr(&.{
        b.s("case"),
        try b.arr(&.{ b.s("=="), try b.coalesce(try b.get("date_recurring"), b.int(0)), b.int(1) }),
        b.s(mmdd),
        b.s(today_str),
    });
    const varT = try b.arr(&.{ b.s("var"), b.s("T") });
    const varS = try b.arr(&.{ b.s("var"), b.s("S") });
    const varE = try b.arr(&.{ b.s("var"), b.s("E") });
    const hasS = try b.arr(&.{ b.s("has"), b.s("date_start") });
    const hasE = try b.arr(&.{ b.s("has"), b.s("date_end") });
    const geTS = try b.arr(&.{ b.s(">="), varT, varS });
    const leTE = try b.arr(&.{ b.s("<="), varT, varE });
    const inRange = try b.arr(&.{
        b.s("case"),
        try b.arr(&.{ b.s("<="), varS, varE }),
        try b.arr(&.{ b.s("all"), geTS, leTE }),
        try b.arr(&.{ b.s("any"), geTS, leTE }),
    });
    const body = try b.arr(&.{
        b.s("case"),
        try b.arr(&.{ b.s("all"), hasS, hasE }),
        inRange,
        hasS,
        geTS,
        hasE,
        leTE,
        b.boolean(true),
    });
    const letExpr = try b.arr(&.{
        b.s("let"),
        b.s("T"),
        T,
        b.s("S"),
        try b.coalesce(try b.get("date_start"), b.s("")),
        b.s("E"),
        try b.coalesce(try b.get("date_end"), b.s("")),
        body,
    });
    return b.arr(&.{
        b.s("any"),
        try b.arr(&.{ b.s("!"), try b.arr(&.{ b.s("has"), b.s("date_recurring") }) }),
        letExpr,
    });
}

/// The viewing date of the mariner as YYYYMMDD, or null when no object hides by
/// its dates. `today` is the day of the host, for a date_view of "today". A text
/// that is no date is no viewing date: it must not hide an object.
pub fn viewingDay(m: *const Settings, today: u32) ?u32 {
    if (!m.date_dependent) return null;
    if (std.mem.eql(u8, m.date_view, "today")) return if (today > 0) today else null;
    if (m.date_view.len != 8) return null;
    for (m.date_view) |c| if (!std.ascii.isDigit(c)) return null;
    return std.fmt.parseInt(u32, m.date_view, 10) catch null;
}

// The S-52 display filters AND-ed onto EVERY source:"chart" layer (category +
// M_QUAL, band, boundary/point style, INFORM01/CHDATD01 callout toggles, date
// validity, meta-bounds). Text-group selection is per-text-layer (textGroupFilter),
// so it is NOT included here. Used by the single-pass style builder (style.zig) to
// compose each layer's filter inline — the consolidation that retired buildStyle's
// template-patch pass. Allocated in `a` (caller's arena).
pub fn commonChartFilters(a: std.mem.Allocator, m: *const Settings, enabled_bands: ?[]const i32, now_unix: i64) ![]Value {
    const b = B{ .a = a };
    var clauses = Array.init(a);
    const category = try categoryFilter(b, m);
    // With each category on there is nothing for the other tests to add.
    var shown = Array.init(a);
    try shown.appendSlice(&.{ b.s("any"), category });
    if (m.display_base and !(m.display_standard and m.display_other)) try shown.append(try dangerMustShow(b, m));
    if (m.display_base and !m.display_standard and m.show_isolated_dangers_shallow) try shown.append(try shallowDangers(b));
    try clauses.append(if (shown.items.len > 2) .{ .array = shown } else category);
    try clauses.append(try dangerFilter(b, m));
    if (m.data_quality) try clauses.append(try zoneFilter(b, m));
    if (enabled_bands) |eb| try clauses.append(try bandFilter(b, eb));
    try clauses.append(try boundaryFilter(b, m));
    try clauses.append(try pointStyleFilter(b, m));
    try clauses.append(try sectorFilter(b, m));
    if (try viewingGroupFilter(b, m)) |vgf| { // §14.5 (future use; no-op when null)
        const hidden = std.mem.indexOfScalar(i32, m.viewing_groups_off.?, VG_ISOLATED_DANGER) != null;
        try clauses.append(if (hidden) vgf else try b.arr(&.{ b.s("any"), vgf, try dangerMustShow(b, m) }));
    }
    // A part of a line below a line of higher priority shows only while that one is off.
    var bare = Array.init(a);
    try bare.appendSlice(&.{ b.s("any"), try b.arr(&.{ b.s("!"), try b.arr(&.{ b.s("has"), b.s("vg_over") }) }) });
    const off = m.viewing_groups_off orelse &.{};
    if (off.len > 0) try bare.append(try b.arr(&.{ b.s("!"), try groupOn(b, "vg_over", off) }));
    // The other one can be of a display category that is off.
    for ([_]struct { bool, i64 }{ .{ m.display_standard, 1 }, .{ m.display_other, 2 } }) |c| {
        if (!c[0]) try bare.append(try b.arr(&.{ b.s("=="), try b.coalesce(try b.get("cat_over"), b.int(0)), b.int(c[1]) }));
    }
    // Or on the other side of an image.
    if (m.imageBeneath()) try bare.append(try b.arr(&.{ b.s("=="), try b.coalesce(try b.get("radar_over"), b.int(0)), b.int(1) }));
    try clauses.append(if (bare.items.len > 2) .{ .array = bare } else bare.items[1]);
    if (!m.show_inform_callouts)
        try clauses.append(try b.arr(&.{ b.s("!="), try b.coalesce(try b.get("symbol_name"), b.s("")), b.s("INFORM01") }));
    if (!m.highlight_date_dependent)
        try clauses.append(try b.arr(&.{ b.s("!="), try b.coalesce(try b.get("symbol_name"), b.s("")), b.s("CHDATD01") }));
    if (!m.data_quality)
        try clauses.append(try b.arr(&.{ b.s("!="), try b.coalesce(try b.get("symbol_name"), b.s("")), b.s("LOWACC01") }));
    if (viewingDay(m, dates.dayOf(now_unix))) |day|
        try clauses.append(try dateFilter(b, try std.fmt.allocPrint(a, "{d:0>8}", .{day})));
    // The engine twin is resolve.metaObjectVisible.
    if (!m.show_meta_bounds)
        try clauses.append(try b.arr(&.{
            b.s("any"),
            try b.arr(&.{
                b.s("!"),
                try b.arr(&.{
                    b.s("in"),
                    try b.coalesce(try b.get("class"), b.s("")),
                    try b.arr(&.{ b.s("literal"), try b.arr(&.{ b.s("M_NPUB"), b.s("M_NSYS"), b.s("M_COVR"), b.s("M_CSCL") }) }),
                }),
            }),
            try b.arr(&.{ b.s("=="), try b.get("vg"), b.int(VG_BUOYAGE_DIRECTION) }),
        }));
    return clauses.items;
}

// The number after the comma is the transparency, as in render/surface.zig
// fillToken. The renderers and a style must draw the same color.
test "colorTokenFill: the opacity of a see-through color is 1 less its transparency" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const b = B{ .a = arena.allocator() };
    var palette: ObjectMap = .empty;
    try palette.put(b.a, "TRFCF", b.s("#d3a6e9"));
    const out = try std.json.Stringify.valueAlloc(b.a, try colorTokenFill(b, "color_token", &palette), .{});
    try std.testing.expect(std.mem.indexOf(u8, out,
        \\["-",1,["to-number",["slice",["var","ct"],["+",["var","ci"],1]]]]]
    ) != null);
}
