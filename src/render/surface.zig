//! Render engine Surface contract — the vtable every output format implements.
//!
//! The engine calls these methods with geometry already projected into the
//! scene's coordinate space, clipped, and simplified. S-52 semantics are
//! preserved (color tokens, symbol names, scamin) so tile surfaces (MVT/MLT)
//! can serialize them for clients that re-style without re-baking; pixel
//! surfaces resolve them through a shared lowering layer.
//!
//! Rule: surfaces must NOT import s57, s101, or portray. If a surface needs a
//! fact the calls don't carry, that's an engine bug — extend the contract.
//!
//! Mirrors the original Go RenderSurface interface (internal/s52render).

const std = @import("std");

/// The errors of a surface method. A named set in place of anyerror, so
/// each render entry point has an exact error set.
pub const Error = error{ OutOfMemory, NoSpaceLeft, NoTessellator, TessellationFailed, UseBuildInstead, WriteFailed, ImageTooLarge, BadBufferSize };
const font = @import("font.zig");
const Allocator = std.mem.Allocator;
const mvt = @import("tiles").mvt;
const numcast = @import("tiles").numcast;

/// Tile-space integer point (coordinates in [0, extent]).
/// Aliased from mvt.Point so engine geometry (built by tile helpers that
/// return mvt.Point) passes directly to Surface calls without casting.
/// Pixel surfaces (PNG/PDF — future phases) will use a separate coordinate
/// type; for P0 (tile surfaces only) sharing mvt.Point is the right choice.
pub const TilePoint = mvt.Point;

/// An S-52 color token (e.g. "DEPMS", "CHBLK"). Pixel surfaces resolve to
/// hex via colortables at the scene palette; tile surfaces serialize as-is.
pub const ColorToken = []const u8;

/// An S-52 symbol or area-fill pattern name (e.g. "BCNCAR01", "DIAMOND1").
pub const SymbolName = []const u8;

/// Line dash pattern.
pub const Dash = enum {
    solid,
    /// 3.6 mm of each 5.4 mm.
    dashed,
    /// 0.6 mm of each 1.8 mm, such as the limit of a danger.
    dotted,
    /// 6 mm of each 8 mm, the limit of an information area.
    long_dashed,

    /// The marks and the gaps of the line in mm: { on, off }. Null for a solid
    /// line. The S-101 rules (SimpleLineStyle) give the same lengths for each
    /// line width, so a surface does not scale them with the width.
    pub fn pattern(self: Dash) ?[2]f64 {
        return switch (self) {
            .solid => null,
            .dashed => .{ 3.6, 1.8 },
            .dotted => .{ 0.6, 1.2 },
            .long_dashed => .{ 6, 2 },
        };
    }

    /// The dash of a simple line style name (instructions.simpleStyle), which is
    /// also the `dash` field of the tiles. Another name is dashed: a line with an unknown style
    /// does not look like a solid limit.
    pub fn named(name: []const u8) Dash {
        return std.meta.stringToEnum(Dash, name) orelse .dashed;
    }
};

/// How a symbol was placed by the engine.
/// `.point`: at a feature anchor (node / centroid); rotation is the rule's.
/// `.line`: tessellated along a complex-linestyle curve; rotation follows the
/// line tangent and is inherently chart-relative (rot_north is always true).
/// `.area`: one of the signs of an area pattern. It is a part of the pattern, so it
/// stays under the depth numbers, also when the area counts as a danger.
/// Surfaces may treat them differently (collision/declutter, serialization).
pub const SymbolPlacement = enum { point, line, area };

/// Depth range (metres) for fillArea on DEPARE / DRGARE features.
/// Null when the area is not a depth area.
pub const DepthRange = struct { d1: f32, d2: f32 };

/// Split an S-101 ColorFill token "NAME[,transparency]" into the colour name and
/// an alpha byte. `transparency` is the fraction transparent (0 = opaque .. 1 =
/// clear; e.g. `CHGRF,0.5` is 50% see-through), so alpha = (1 - transparency)*255.
/// No comma => fully opaque. Only area fills carry transparency (line/text tokens
/// have no comma, so they pass through unchanged).
pub fn fillToken(token: ColorToken) struct { name: []const u8, alpha: u8 } {
    const comma = std.mem.indexOfScalar(u8, token, ',') orelse return .{ .name = token, .alpha = 255 };
    // A NaN or infinite transparency reads as 0 (opaque).
    const t = numcast.finite(std.fmt.parseFloat(f64, std.mem.trim(u8, token[comma + 1 ..], " ")) catch 0) orelse 0;
    const a: u8 = @intFromFloat(std.math.clamp((1.0 - t) * 255.0, 0.0, 255.0));
    return .{ .name = token[0..comma], .alpha = a };
}

/// Text-label style carried by drawText.
///
/// An empty `halign` marks a MINIMAL label: no alignment/offset/halo/group was
/// specified by the producing rule (native fallback labels like the SWPARE
/// "swept to N" note). Surfaces emit/draw only what is specified — the mvt
/// surface serializes just text/color/size for a minimal label; a pixel
/// surface uses its defaults.
/// One label in one language. `lang` is an ISO 639-2 code, or `und` for an
/// S-57 national name, because S-57 records no language for NOBJNM.
pub const NationalText = struct {
    lang: []const u8,
    text: []const u8,
    official: []const u8 = "", // see TextStyle.official
};

pub const TextStyle = struct {
    color: ColorToken,
    font_size: f64,
    weight: font.Weight = .regular, // CHARS weight (regular/bold); picks the face
    slant: font.Slant = .upright, // CHARS slant (upright/italic); picks the face
    halign: []const u8 = "", // "left" | "center" | "right" ("" = minimal label)
    valign: []const u8 = "", // "top" | "middle" | "bottom"
    offset_x: f64 = 0, // S-52 LocalOffset in mm (+x right / +y down)
    offset_y: f64 = 0,
    group: i64 = 0, // S-101 text group (§14.5)
    /// This label in each language the chart states besides English. The scene
    /// fills it from the per-language portrayal passes, a tile bakes each one
    /// as `text_<lang>`, and replay reads them back, so both paths hand a
    /// surface the same set. A surface picks by the mariner's language.
    national: []const NationalText = &.{},
    /// The text of the S-101 rule ("by Six", "S"), when the label shows a
    /// readable form of it ("Six", "sand"). "" when the two are the same. A tile
    /// bakes it as `text_official`.
    official: []const u8 = "",
};

/// The text that a label shows: in the language `pref` of the mariner ("" is the
/// portrayed one), and with `official` in the form of the S-101 rule.
pub fn labelText(text: []const u8, style: *const TextStyle, pref: []const u8, official: bool) []const u8 {
    const readable, const rule = if (nationalOf(style.national, pref)) |n| .{ n.text, n.official } else .{ text, style.official };
    return if (official and rule.len > 0) rule else readable;
}

test "labelText gives the form and the language that the mariner asks for" {
    const eq = std.testing.expectEqualStrings;
    const style = TextStyle{ .color = "CHBLK", .font_size = 10, .official = "by Six", .national = &.{
        .{ .lang = "fra", .text = "Six F", .official = "by Six F" }, .{ .lang = "und", .text = "Sechs" },
    } };
    try eq("Six", labelText("Six", &style, "", false));
    try eq("by Six", labelText("Six", &style, "", true));
    try eq("Six F", labelText("Six", &style, "fra", false));
    try eq("by Six F", labelText("Six", &style, "fra", true));
    // A form that is the same in the two has no official text.
    try eq("Sechs", labelText("Six", &style, "deu", true));
    try eq("F W 5M", labelText("F W 5M", &.{ .color = "CHBLK", .font_size = 10 }, "", true));
}

/// Per-feature S-52 metadata, bracketed around each feature's draw calls via
/// beginFeature / endFeature. All pick data is pre-computed by the engine so
/// surfaces need not import s57/s101.
pub const BAND_UNKNOWN: u8 = 255;

/// The label a surface draws for the mariner's language `pref`, or null to
/// draw the portrayed string. An exact language match wins. Failing that, an
/// `und` entry answers any preference, because an S-57 cell states no language
/// for its national name and a mariner asking for one wants it.
pub fn nationalFor(alts: []const NationalText, pref: []const u8) ?[]const u8 {
    return if (nationalOf(alts, pref)) |n| n.text else null;
}

fn nationalOf(alts: []const NationalText, pref: []const u8) ?NationalText {
    if (pref.len == 0 or alts.len == 0) return null;
    for (alts) |alt| {
        if (std.mem.eql(u8, alt.lang, pref)) return alt;
    }
    for (alts) |alt| {
        if (std.mem.eql(u8, alt.lang, "und")) return alt;
    }
    return null;
}

/// The safety contour on one edge of a depth area (S-52 DEPARE), as data that
/// a surface tests against the live safety contour of the mariner. s57.safety
/// has the rule.
pub const SafetyEdge = struct {
    /// DRVAL1 of the shallow side in metres. Negative infinity for land.
    lo: f64,
    /// DRVAL1 of the deep side in metres.
    hi: f64,
    /// The value of the depth contour on the edge.
    valdco: ?f64 = null,

    /// True when the edge is the safety contour for the value `safety`. The test has the
    /// precision of effectiveSafety. A host that calculates 12 ft gets
    /// 3.6576000000000004 m, and the line of 12 ft is still its line.
    pub fn shows(self: SafetyEdge, safety: f64) bool {
        const want: f32 = @floatCast(safety);
        if (self.valdco) |v| if (@as(f32, @floatCast(v)) == want) return true;
        return @as(f32, @floatCast(self.lo)) < want and want <= @as(f32, @floatCast(self.hi));
    }
};

/// The result of the danger rules that a mark belongs to (S-101 UDWHAZ05,
/// OBSTRN07, and WRECKS05), as data that a surface tests against the live
/// settings of the mariner. A feature has its marks one time for each result.
/// s57.danger has the rules.
pub const Danger = struct {
    kind: Kind = .fixed,
    /// The depth of the danger in metres.
    depth: f64 = -std.math.inf(f64),
    /// The depth of the water around it in metres. Infinity when it is not
    /// known: the rules then take the water as safe.
    water: f64 = std.math.inf(f64),
    /// The side of the safety depth that the marks are for: true for a depth
    /// below it. Null when the marks are for both sides.
    deep: ?bool = null,

    /// The numbers are the field `danger` of the tiles.
    pub const Kind = enum(u8) {
        /// No setting changes the marks.
        fixed = 0,
        /// The danger is deeper than the safety contour, or in unsafe water.
        normal = 1,
        /// The danger is not deeper than the safety contour, in safe water.
        isolated = 2,
        /// The same in unsafe water, when the mariner shows these dangers.
        shallow = 3,
        /// The tile does not have the results: it is older than tile57/4. The
        /// marks are those of a safety contour of 30 m. They show as an isolated
        /// danger does when the depth is not below the safety contour.
        unknown = 255,
    };

    /// True for the object classes of the danger rules, in S-57 and in S-101.
    pub fn isClass(class: []const u8) bool {
        for ([_][]const u8{ "OBSTRN", "WRECKS", "UWTROC", "Obstruction", "Wreck", "UnderwaterAwashRock" }) |c| {
            if (std.mem.eql(u8, class, c)) return true;
        }
        return false;
    }

    /// The result of the rules for a safety contour in metres. `shallow` is the
    /// switch of the dangers in unsafe water.
    pub fn result(self: Danger, safety_contour: f64, shallow: bool) Kind {
        const contour = metres(safety_contour);
        if (self.depth > contour) return .normal;
        if (contour <= self.water) return .isolated;
        return if (shallow and self.water >= 0) .shallow else .normal;
    }

    /// True when the marks are the ones for the settings.
    pub fn shows(self: Danger, contour: f64, safety_depth: f64, shallow: bool) bool {
        if (self.kind == .fixed or self.kind == .unknown) return true;
        if (self.result(contour, shallow) != self.kind) return false;
        const deep = self.deep orelse return true;
        return (self.depth > metres(safety_depth)) == deep;
    }

    /// True when the danger can be an isolated danger, and the tile has no data
    /// to tell. Then no display gate hides it.
    pub fn mustShow(self: Danger, contour: f64) bool {
        return self.kind == .unknown and self.depth <= metres(contour);
    }

    /// A setting of the mariner, to 0.001 mm. A contour that a host calculates,
    /// such as 1.9 - 0.1, can be 1.7999999999999998. A danger at 1.8 m is not
    /// deeper than that contour, and it must keep its symbol. The style twin is
    /// dangerMetres in style/mariner.zig.
    pub fn metres(setting: f64) f64 {
        return @round(setting * 1e6) / 1e6;
    }
};

/// The depth range of a zone of bathymetric data quality, in metres. The zone
/// shows only for a safety contour in its range (S-101 QualityOfBathymetricData).
pub const ZoneRange = struct {
    lo: f64 = -std.math.inf(f64),
    hi: f64 = std.math.inf(f64),

    /// The rule rounds the safety contour up to 0.1 m, so that it is never in
    /// the gap of 0.1 m between two zones.
    pub fn contour(safety: f64) f64 {
        return @ceil(safety * 10) / 10;
    }

    pub fn shows(self: ZoneRange, safety: f64) bool {
        const c = contour(safety);
        return self.lo <= c and c <= self.hi;
    }
};

pub const FeatureMeta = struct {
    display_priority: i64 = 0,
    /// S-101 DisplayPlane: 0 UnderRadar (default), 1 OverRadar. Outranks
    /// display_priority in paint order — S-52 PresLib §10.3.4.2: "the OVERRADAR
    /// flag takes precedence over the objects display priority".
    display_plane: i64 = 0,
    display_category: i64 = 1, // 0 base, 1 standard, 2 other
    vg: i64 = 0, // raw viewing group (0 = none)
    /// The second viewing group of a symbol, such as the topmarks (27050), the
    /// marks of accuracy (90011), and the marks of dates (90022). 0 = none. The
    /// symbol shows only when both groups are on.
    vg2: i64 = 0,
    /// The viewing group of a line of higher priority on the same edge (S-52 PresLib
    /// 10.3.4.1). This part of the line shows only while that group is off. 0 = none.
    vg_over: i64 = 0,
    /// The display category of that line, when it can be off while this one shows:
    /// then this part also shows while that category is off. Null when it cannot.
    cat_over: ?i64 = null,
    /// True when that line is under the radar and this one is over it: then this part
    /// also shows while an image is beneath the chart (Settings.imageBeneath).
    radar_over: bool = false,
    /// The safety contour on the same edge. While it shows, this part of the line does
    /// not, and the label of a depth contour stays (S-52 PresLib 10.3.4.1).
    safety_over: ?SafetyEdge = null,
    /// The depth range of a data-quality zone. Null for each other feature and
    /// for a zone with no range.
    zone: ?ZoneRange = null,
    scamin: ?i64 = null, // SCAMIN 1:N denominator (null = no display limit)
    /// The SCAMIN hides the object at each scale of the tile, so it goes into the
    /// layers of mvt.FAR.
    far: bool = false,
    /// The N of 1:N from which an offset sign of the normal size lies in its area, with
    /// north up and in a view with any turn (scene sign_fit.zig). Null for no limit.
    /// They are off with SCAMIN (ignore_scamin).
    fit_scale: ?i64 = null,
    fit_scale_turned: ?i64 = null,
    oscl: i64 = 0, // the source cell's X2 overscale gate denominator
    // (cscl/OVERSCALE_FACTOR, 0 = unknown): tagged on area fills +
    // patterns so the style can order/gate by overscale state;
    // on the OVERSC01 hatch (overscale=true) it is the show gate
    overscale: bool = false, // this feature IS the S-52 §10.1.10.2 overscale hatch
    // (AP(OVERSC01) over the cell's M_COVR coverage), shown only
    // while grossly overscale (denom <= oscl, i.e. X2+)
    class: []const u8 = "", // S-57 object-class acronym (e.g. "LIGHTS")
    s57_json: []const u8 = "", // cursor-pick blob: acronym->value JSON or ""
    cell_name: []const u8 = "", // source ENC cell name or ""
    /// The index of the feature in the records of its source cell. A replayed
    /// tile has no index, and leaves null.
    feature: ?u32 = null,
    /// The same index for an area or a line: its signs and texts at the middle carry
    /// it, so that a compositor finds those of one object.
    object: ?u32 = null,
    lnam: []const u8 = "", // the feature's LNAM (feature links on) or ""
    lnam_refs: []const u8 = "", // its FFPT LNAMs, comma-joined, or ""
    /// Usage band (tiles.band.Band ordinal) of the SOURCE cell, or BAND_UNKNOWN
    /// when the feature carries none — unknown never counts as fill-down.
    band: u8 = BAND_UNKNOWN,
    date_start: []const u8 = "",
    date_end: []const u8 = "",
    // S-52 boundary (§8.6.1) and point-symbol (§11.2.2) variant tags:
    //   2 = style-independent (common, omitted from tile)
    //   0/1 = plain/symbolized boundary or paper/simplified point pass.
    bnd: i64 = 2,
    pts: i64 = 2,
    /// Sector-leg length variant (S-52 §12.2.4 full sector lines): 2 =
    /// length-independent, 0 = the 25 mm legs, 1 = the full-length pass.
    sect: i64 = 2,
    // S-52 §8.6.2 suppressed boundary piece: geometry the producer masked as a
    // cell-limit edge (MASK/USAG), baked anyway so the meta-bounds inspection
    // view can outline meta objects; the standard display never shows it (the
    // meta classes are filtered out entirely unless meta-bounds is on).
    masked: bool = false,
    /// Set on the stripes over a chart that its producer withdrew. No setting of
    /// the mariner hides them, and a pick does not report them.
    cancelled: bool = false,
    /// Set on a safety contour line: it shows only for a matching safety contour.
    safety: ?SafetyEdge = null,
    /// Set on the marks of a danger: they show only for the settings of their
    /// result. Null for each other feature, and for a portrayal that ran with
    /// the settings of the mariner.
    danger: ?Danger = null,
    /// Set on a line that is a light figure at the scale of its tile. A surface
    /// that draws the figures itself (`Surface.draw_figure`) leaves the line out.
    figure: bool = false,
    /// The latitude for the zoom at which SCAMIN admits the feature, when it is not the
    /// middle of the tile: a light figure has that of the tile of its light.
    gate_lat: ?f64 = null,
};

/// A figure that a rule draws around a light, in millimetres on the screen: the
/// ring of a major light, a sector arc, or a sector leg. render/figure.zig has
/// its shape.
pub const Figure = struct {
    color: ColorToken,
    width_mm: f64,
    dash: Dash = .solid,
    shape: Shape,

    pub const Shape = union(enum) { ray: Ray, arc: Arc };
    /// A line from the light, at a bearing from true north.
    pub const Ray = struct { bearing_deg: f64, length_mm: f64 };
    /// A part of a circle around the light, from a bearing and clockwise.
    /// A negative sweep goes the other way.
    pub const Arc = struct {
        radius_mm: f64,
        start_deg: f64,
        sweep_deg: f64,

        /// The sweep, of a full turn at most. A sweep of 0 is a full turn.
        pub fn turn(self: Arc) f64 {
            return if (self.sweep_deg == 0) 360 else std.math.clamp(self.sweep_deg, -360, 360);
        }
    };

    /// The largest size of a figure in mm. The rules draw 26 mm at most.
    pub const MAX_MM = 1000;

    /// True for a figure with a size that a surface can draw.
    pub fn valid(self: *const Figure) bool {
        const size, const angles = switch (self.shape) {
            .ray => |r| .{ r.length_mm, [2]f64{ r.bearing_deg, 0 } },
            .arc => |r| .{ r.radius_mm, [2]f64{ r.start_deg, r.sweep_deg } },
        };
        // A NaN fails each of these tests.
        return size > 0 and size <= MAX_MM and self.width_mm > 0 and self.width_mm <= MAX_MM and
            @abs(angles[0]) <= 1e6 and @abs(angles[1]) <= 1e6;
    }
};

/// The render engine Surface vtable.
///
/// Lifecycle per scene: beginScene → (beginFeature → draw calls → endFeature)* → endScene.
/// The engine walks features in WALK order — tile by tile, then cell record order
/// — NOT draw-priority order; `meta.display_priority` carries the priority and it is the
/// surface's job to order by it (the pixel, ascii and vector surfaces each buffer
/// the scene and sort at endScene). Geometry is already projected, clipped, and
/// simplified into the scene's coordinate space.
///
/// Adding an output format = one file implementing this vtable; no engine edits.
pub const Surface = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        /// Called once per scene before any feature calls.
        beginScene: *const fn (*anyopaque, z: u8) Error!void,
        /// Begin one feature's draw calls. `meta` is valid only for the duration.
        beginFeature: *const fn (*anyopaque, meta: *const FeatureMeta) Error!void,
        /// Fill an area with a color token. `depth` is non-null for DEPARE/DRGARE.
        fillArea: *const fn (*anyopaque, token: ColorToken, rings: []const []const TilePoint, depth: ?DepthRange) Error!void,
        /// Tile a pattern fill over an area.
        fillPattern: *const fn (*anyopaque, name: SymbolName, rings: []const []const TilePoint) Error!void,
        /// Stroke a line. `valdco` carries the depth-contour value for DEPCNT labels.
        strokeLine: *const fn (*anyopaque, token: ColorToken, width_px: f64, dash: Dash, lines: []const []const TilePoint, valdco: ?f64) Error!void,
        /// Draw a point symbol. `placement` distinguishes anchor-placed symbols
        /// from linestyle-tessellated ones (see SymbolPlacement). `danger_depth`
        /// is non-null for DANGER01/02 on wreck/obstruction/rock classes
        /// (live-mariner depth swap); point placement only.
        drawSymbol: *const fn (*anyopaque, name: SymbolName, at: TilePoint, rot_deg: f64, scale: f64, rot_north: bool, placement: SymbolPlacement, danger_depth: ?f64) Error!void,
        /// Draw a depth sounding (the engine has recognized it as a sounding glyph).
        drawSounding: *const fn (*anyopaque, depth_m: f64, swept: bool, low_acc: bool, at: TilePoint) Error!void,
        /// Draw a text label.
        drawText: *const fn (*anyopaque, text: []const u8, style: *const TextStyle, at: TilePoint) Error!void,
        /// End the current feature's draw calls.
        endFeature: *const fn (*anyopaque) Error!void,
        /// Finalize the scene; returns encoded bytes owned by `out`.
        endScene: *const fn (*anyopaque, out: Allocator) Error![]u8,

        // ---- Optional (appended; default null so existing vtable literals compile) ----

        /// A RENDER surface's display scale (settings.size_scale). Present on
        /// pixel/vector output surfaces so the engine can walk complex-linestyle
        /// periods display-scaled at render time. Null (=> 1.0) on the bake encoder.
        size_scale: ?*const fn (*anyopaque) f64 = null,
        /// Present ONLY on the bake encoder: store an un-tessellated clipped
        /// complex-linestyle run (tile-local integer points) + the style id so
        /// replay can re-lookup its LsInfo and re-walk the period at render time.
        /// The baked tile stays display-independent (the disk cache survives a
        /// display change). Null on render surfaces (they walk, not store).
        store_complex_run: ?*const fn (*anyopaque, style: []const u8, color: ColorToken, width_px: f64, arc0: f64, run: []const TilePoint) Error!void = null,
        /// A pick tests the entire clipped line, gaps included. True means
        /// that the line answered or that its marks cannot add a hit.
        pick_run: ?*const fn (*anyopaque, run: []const TilePoint) bool = null,
        /// Present on RENDER surfaces: the tile's available depth-contour
        /// ladder (distinct DEPCN valdco + DEPARE drval1 values, unsorted).
        /// The surface snaps the mariner's safety contour to the next DEEPER
        /// value in it (S-52: a safety contour absent from the data promotes
        /// to the next deeper one; the shading split and the bold line must
        /// coincide). replayTile calls this per tile before emitting; the
        /// slice is valid only for the call. Null on the bake encoder.
        set_contour_ladder: ?*const fn (*anyopaque, ladder: []const f64) void = null,
        /// Cursor-pick geometry for an area the chart does not fill. The pick
        /// (§10.8) replays the DRAWING, so an area whose only mark is the
        /// INFORM01 marker — M_NPUB, and any note area — answers a pick under
        /// that marker alone, and a click inside the area reports the water
        /// under it instead. The bake encoder stores these rings on a
        /// query-only layer and the query surface tests them, so the area
        /// answers anywhere inside it. Null on render surfaces: nothing draws.
        pick_area: ?*const fn (*anyopaque, rings: []const []const TilePoint) Error!void = null,
        /// Draw a depth contour's VALUE, in the surface's own depth unit.
        ///
        /// The catalogue composes that label itself — DEPCNT03 calls SAFCON01,
        /// which picks one glyph per digit — but only ever in metres, because
        /// S-52 has no other unit, so on a chart shown in feet it disagrees with
        /// the soundings beside it. A surface that composes the label itself
        /// declares it here: the emitter SKIPS the catalogue's SAFCON glyphs and
        /// the surface composes the same glyphs through sndfrm.safconSyms at its
        /// own unit. `valdco_m` is always metres; the surface converts.
        ///
        /// The contour twin of drawSounding, and optional for the same reason:
        /// null leaves the catalogue's metric glyphs in place, so a surface with
        /// no unit of its own (ascii, query, inspect) needs no change.
        draw_contour_label: ?*const fn (*anyopaque, valdco_m: f64, at: TilePoint) Error!void = null,
        /// Draw a dredged area's depth text, in the surface's own depth unit.
        ///
        /// DredgedArea composes that text as "%gm" — the value and a literal "m"
        /// — and appends " (date)" when the cell carries a dredged date. The
        /// value is metres only, for the same reason SAFCON01's is, so on a
        /// chart shown in feet it disagrees with the soundings beside it. A
        /// surface that formats the text itself declares this: the emitter
        /// passes the raw value and whatever followed the depth, and the surface
        /// writes the number, the unit and the trailer.
        draw_depth_text: ?*const fn (*anyopaque, value_m: f64, trailer: []const u8, style: *const TextStyle, at: TilePoint) Error!void = null,
        /// True when the mariner has the shallow water pattern on, and a depth
        /// area of this range is not deeper than the safety contour (S-101
        /// SEABED01). Null on the bake encoder: the pattern follows the live
        /// safety contour, so a tile does not have it.
        shallow_pattern: ?*const fn (*anyopaque, depth: DepthRange) bool = null,
        /// Draw a figure of a light around the point `at`, at its size on the
        /// screen. A tile has each figure also as a line, which has the right
        /// size only at the zoom of the tile. The view that covers `at` can be
        /// that of a neighbor tile, so `at` can be outside the tile, and a view
        /// of several tiles gets the same figure from more than one of them.
        /// Null (the text view): the surface draws the line.
        draw_figure: ?*const fn (*anyopaque, fig: *const Figure, at: TilePoint) Error!void = null,
        /// True on the bake encoder: it keeps the line of a figure too, for a
        /// renderer that draws from the style.
        keeps_figure_lines: bool = false,
        /// True when the surface shows the objects that their SCAMIN hides far out
        /// (FeatureMeta.far). Null for no.
        wants_far: ?*const fn (*anyopaque) bool = null,
    };

    pub fn wantsFar(self: Surface) bool {
        return if (self.vtable.wants_far) |f| f(self.ptr) else false;
    }

    pub fn wantsFigure(self: Surface) bool {
        return self.vtable.draw_figure != null;
    }

    pub fn drawFigure(self: Surface, fig: *const Figure, at: TilePoint) Error!void {
        if (self.vtable.draw_figure) |f| try f(self.ptr, fig, at);
    }

    /// True when the surface draws the lines of the figures.
    pub fn wantsFigureLine(self: Surface) bool {
        return self.vtable.draw_figure == null or self.vtable.keeps_figure_lines;
    }

    /// Draw the shallow water pattern of a depth area when the surface shows it:
    /// DIAMOND1 at priority 9 in group 90000 (S-101 SEABED01). The group is a
    /// selector of the mariner, so the pattern shows in each display category.
    /// `meta` is that of the area. Call it between two features.
    pub fn shallowPattern(self: Surface, meta: *const FeatureMeta, depth: ?DepthRange, rings: []const []const TilePoint) Error!void {
        const shows = self.vtable.shallow_pattern orelse return;
        if (!shows(self.ptr, depth orelse return)) return;
        var m = meta.*;
        m.display_priority = 9;
        m.display_plane = 0;
        m.display_category = 0;
        m.vg = 90000;
        try self.beginFeature(&m);
        try self.fillPattern("DIAMOND1", rings);
        try self.endFeature();
    }

    /// True when the surface formats depth text itself, so the emitter replaces
    /// the catalogue's metres-only string.
    pub fn wantsDepthText(self: Surface) bool {
        return self.vtable.draw_depth_text != null;
    }

    pub fn drawDepthText(self: Surface, value_m: f64, trailer: []const u8, style: *const TextStyle, at: TilePoint) Error!void {
        if (self.vtable.draw_depth_text) |f| try f(self.ptr, value_m, trailer, style, at);
    }

    /// True when the surface composes contour labels itself, so the emitter
    /// drops the catalogue's metres-only SAFCON glyphs.
    pub fn wantsContourLabel(self: Surface) bool {
        return self.vtable.draw_contour_label != null;
    }

    pub fn drawContourLabel(self: Surface, valdco_m: f64, at: TilePoint) Error!void {
        if (self.vtable.draw_contour_label) |f| try f(self.ptr, valdco_m, at);
    }

    pub fn setContourLadder(self: Surface, ladder: []const f64) void {
        if (self.vtable.set_contour_ladder) |f| f(self.ptr, ladder);
    }

    /// True when the surface takes pick geometry — the bake encoder and the
    /// query surface. The emitter skips the work for every other surface.
    pub fn wantsPickArea(self: Surface) bool {
        return self.vtable.pick_area != null;
    }

    pub fn pickArea(self: Surface, rings: []const []const TilePoint) !void {
        if (self.vtable.pick_area) |f| try f(self.ptr, rings);
    }

    /// The S-52 effective safety contour against a tile's ladder: the least
    /// available value >= the mariner's, else the mariner's own. Shared by every
    /// render surface.
    ///
    /// The snap only ever goes DEEPER. A fallback to the deepest available rung
    /// can only fire when EVERY rung is shallower than the mariner asked for —
    /// if any were deeper, `next` would have matched it — so it would snap the
    /// split DOWN and shade water as safer than requested. The ladder is
    /// scanned per TILE: a tile holding only a drval1=0 depth area (open sound,
    /// contours all in the neighbouring tiles) would snap safety to 0 and paint
    /// every fill DEPMD, one tile-shaped box of wrong shade.
    ///
    /// The depths of the areas in a tile are 32-bit floats, so the test is at
    /// that precision: an area from 1.8 m is a rung for a contour of 1.8 m.
    pub fn effectiveSafety(safety: f64, ladder: []const f64) f64 {
        const want: f32 = @floatCast(safety);
        var next: ?f64 = null;
        for (ladder) |v| {
            if (@as(f32, @floatCast(v)) >= want and (next == null or v < next.?)) next = v;
        }
        return next orelse safety;
    }

    pub fn beginScene(self: Surface, z: u8) Error!void {
        return self.vtable.beginScene(self.ptr, z);
    }
    pub fn beginFeature(self: Surface, meta: *const FeatureMeta) Error!void {
        return self.vtable.beginFeature(self.ptr, meta);
    }
    pub fn fillArea(self: Surface, token: ColorToken, rings: []const []const TilePoint, depth: ?DepthRange) Error!void {
        return self.vtable.fillArea(self.ptr, token, rings, depth);
    }
    pub fn fillPattern(self: Surface, name: SymbolName, rings: []const []const TilePoint) Error!void {
        return self.vtable.fillPattern(self.ptr, name, rings);
    }
    pub fn strokeLine(self: Surface, token: ColorToken, width_px: f64, dash: Dash, lines: []const []const TilePoint, valdco: ?f64) Error!void {
        return self.vtable.strokeLine(self.ptr, token, width_px, dash, lines, valdco);
    }
    pub fn drawSymbol(self: Surface, name: SymbolName, at: TilePoint, rot_deg: f64, scale: f64, rot_north: bool, placement: SymbolPlacement, danger_depth: ?f64) Error!void {
        return self.vtable.drawSymbol(self.ptr, name, at, rot_deg, scale, rot_north, placement, danger_depth);
    }
    pub fn drawSounding(self: Surface, depth_m: f64, swept: bool, low_acc: bool, at: TilePoint) Error!void {
        return self.vtable.drawSounding(self.ptr, depth_m, swept, low_acc, at);
    }
    pub fn drawText(self: Surface, text: []const u8, style: *const TextStyle, at: TilePoint) Error!void {
        return self.vtable.drawText(self.ptr, text, style, at);
    }
    pub fn endFeature(self: Surface) Error!void {
        return self.vtable.endFeature(self.ptr);
    }
    pub fn endScene(self: Surface, out: Allocator) Error![]u8 {
        return self.vtable.endScene(self.ptr, out);
    }

    /// This render surface's display scale (1.0 when unset — the bake encoder).
    pub fn sizeScale(self: Surface) f64 {
        return if (self.vtable.size_scale) |f| f(self.ptr) else 1.0;
    }
    /// True on the bake encoder: complex runs are stored (not walked) here.
    pub fn canStoreComplexRun(self: Surface) bool {
        return self.vtable.store_complex_run != null;
    }
    /// Store one clipped, un-tessellated complex-linestyle run (bake path only).
    pub fn storeComplexRun(self: Surface, style: []const u8, color: ColorToken, width_px: f64, arc0: f64, run: []const TilePoint) Error!void {
        return self.vtable.store_complex_run.?(self.ptr, style, color, width_px, arc0, run);
    }
};

test "SafetyEdge: the contour value, or a safe side and an unsafe side" {
    const t = std.testing;
    const e = SafetyEdge{ .lo = 5.4, .hi = 9.1, .valdco = 12 };
    for ([_]f64{ 5.5, 9.1, 12 }) |s| try t.expect(e.shows(s));
    for ([_]f64{ 5, 5.4, 9.2, 11.9 }) |s| try t.expect(!e.shows(s));
    const shore = SafetyEdge{ .lo = -std.math.inf(f64), .hi = 0 };
    try t.expect(shore.shows(0));
    try t.expect(!shore.shows(1));
    // A host calculates the meters of a foot while it runs. Each contour is still the safety
    // contour for its own foot, and not for the feet beside it.
    var foot: f64 = 1;
    while (foot <= 1000) : (foot += 1) {
        const calculated = foot * 0.3048;
        const paper = @round(calculated * 10_000) / 10_000;
        const line = SafetyEdge{ .lo = paper - 0.2, .hi = paper, .valdco = paper };
        try t.expect(line.shows(calculated));
        try t.expect(!line.shows((foot + 1) * 0.3048));
        try t.expect(!(SafetyEdge{ .lo = paper, .hi = paper + 0.2 }).shows(calculated));
    }
}

test "effectiveSafety: next-deeper snap, never shallower, empty ladder" {
    const t = @import("std").testing;
    const ladder = [_]f64{ 2, 5.4, 9.1, 18.2, 30 };
    // exact hit stays
    try t.expectEqual(@as(f64, 9.1), Surface.effectiveSafety(9.1, &ladder));
    // between rungs -> next DEEPER
    try t.expectEqual(@as(f64, 18.2), Surface.effectiveSafety(10, &ladder));
    try t.expectEqual(@as(f64, 5.4), Surface.effectiveSafety(2.2, &ladder));
    // deeper than everything -> the mariner's own value, NEVER a shallower rung:
    // snapping down would shade unsafe water in a safe shade
    try t.expectEqual(@as(f64, 50), Surface.effectiveSafety(50, &ladder));
    // a lone shallow rung (the tile-shaped-box case) must not drag the split to 0
    try t.expectEqual(@as(f64, 10), Surface.effectiveSafety(10, &.{0}));
    // no ladder -> the mariner's own value
    try t.expectEqual(@as(f64, 7), Surface.effectiveSafety(7, &.{}));
    // A rung from a 32-bit depth of a tile: 1.8 there is below 1.8.
    const rung: f64 = @as(f32, 1.8);
    try t.expectEqual(rung, Surface.effectiveSafety(1.8, &.{ rung, 3.6 }));
}

test "a NaN or infinite transparency reads as opaque" {
    try std.testing.expectEqual(@as(u8, 255), fillToken("CHGRF,nan").alpha);
    try std.testing.expectEqual(@as(u8, 255), fillToken("CHGRF,inf").alpha);
    try std.testing.expectEqual(@as(u8, 255), fillToken("CHGRF,-1e300").alpha);
    try std.testing.expectEqual(@as(u8, 0), fillToken("CHGRF,1e300").alpha);
    // Good control.
    try std.testing.expectEqual(@as(u8, 127), fillToken("CHGRF,0.5").alpha);
}
