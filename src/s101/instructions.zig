//! S-101 drawing-instruction stream -> structured portrayal, for translation to
//! MVT. The S-101 rules emit a ';'-separated stream of `Key:Value` instructions
//! (e.g. `ColorFill:DEPMS;AreaFillReference:DIAMOND1;LineStyle:_simple_,,0.96,
//! CHGRD;LineInstruction:_simple_;PointInstruction:BCNCAR01`). This parses one
//! feature's stream into fills / patterns / lines / points / texts that
//! scene maps onto the chart's MVT layers (color_token, etc.).
//!
//! Mirrors internal/engine/portrayal/s101emit.go (the instruction interpreter).

const std = @import("std");
const numcast = @import("s57").numcast;
const Allocator = std.mem.Allocator;

/// S-52 CHARS text weight/slant, mirrored (render/font.zig owns the face-picking
/// twins). s101 is below render in the module DAG, so it carries its own copy;
/// scene maps these onto render's `font.Weight`/`font.Slant` when building the
/// TextStyle. "Light" collapses to regular — no label sits below the readable floor.
pub const Weight = enum { regular, bold };
pub const Slant = enum { upright, italic };

/// The drawing priority, the display plane (1 is over the radar picture), and
/// the viewing group that are in effect at one instruction. A feature draws in
/// several viewing groups, and each has its own: the fill of a shallow depth
/// area has priority 3 in group 13030, and its pattern has 9 in group 90000.
pub const Paint = struct {
    priority: i64 = 0,
    plane: i64 = 0,
    /// The viewing group of the feature that the instruction draws. 0 when the
    /// section has none: the item then has the group of the feature.
    vg: i64 = 0,
    /// The display category of `vg`. Null when the group has none, and for a
    /// selector of the mariner (9xxxx), which does not depend on the category:
    /// the item then has the category of the feature.
    cat: ?i64 = null,
};

pub const Line = struct {
    style: []const u8,
    width: f64,
    color: []const u8,
    /// The RCIDs of the edges that the line is on (SpatialReference). Empty for
    /// a line on the whole geometry of the feature.
    edges: []const u32 = &.{},
    paint: ?Paint = null,
    /// True for LineInstructionUnsuppressed: a line of higher priority on the
    /// same edge does not hide this one.
    unsuppressed: bool = false,
};
pub const Point = struct {
    symbol: []const u8,
    rotation: f64,
    offset_x: f64,
    offset_y: f64,
    rot_north: bool = false,
    /// Each viewing group of the symbol. A topmark has the group of its buoy and
    /// the group of topmarks. The symbol shows only when all its groups are on.
    groups: []const i64 = &.{},
    paint: ?Paint = null,
};
pub const Text = struct {
    paint: ?Paint = null,
    text: []const u8,
    color: []const u8,
    group: i64 = 0,
    // S-52 text-style modifiers (OpText), applied at the TextInstruction. font_size
    // is the FontSize px (0 => the emit default, 12, matching the oracle). halign /
    // valign are the resolved lowercase tile values the style's TEXT_ANCHOR keys on:
    // halign "left"|"center"|"right" (default "left"), valign "top"|"middle"|"bottom"
    // (default "bottom") — matching the oracle's hAlign/vAlign + halignName/valignName.
    font_size: f64 = 0,
    // S-101 FontWeight / FontSlant (OpText). The catalogue emits these on only a
    // handful of non-name labels (dredged-area depth in italics, magnetic-variation
    // in light); the geographic-name hierarchy comes from the tier resolver in
    // scene, which overrides these for name classes. Default regular/upright.
    weight: Weight = .regular,
    slant: Slant = .upright,
    halign: []const u8 = "left",
    valign: []const u8 = "bottom",
    // The offset in mm, +x right and +y down. `LocalOffset` has y up, so the reader
    // turns its sign (0,-3.51 = one text body down). It moves a name off its symbol. Applied via the style's text-offset; combines
    // with the TextAlign anchor, as the S-52 model intends.
    offset_x: f64 = 0,
    offset_y: f64 = 0,
};

/// Map an S-100 Part 9 TextAlignHorizontal to the tile `halign`. The catalogue uses
/// Start / Center / End (LTR: left / center / right) — it never emits the literal
/// "Left"/"Right". "End" (right-aligned; 43 rules incl. every buoy/beacon name) must
/// map to "right": otherwise it falls through to "left" and the label anchors on the
/// wrong side of its symbol, landing over it. NOTE the oracle's hAlign shares this
/// bug (handles "Center"/"Right" only, so End->left) — this deliberately diverges to
/// the S-100-correct anchor so labels sit clear of their symbol (Right/Left kept for
/// robustness).
fn mapHAlign(s: []const u8) []const u8 {
    const t = std.mem.trim(u8, s, " ");
    if (std.mem.eql(u8, t, "Center")) return "center";
    if (std.mem.eql(u8, t, "End") or std.mem.eql(u8, t, "Right")) return "right";
    return "left"; // Start / Left / unset
}

/// Map an S-101 TextAlignVertical to the tile `valign` value (oracle vAlign +
/// valignName): "Top"->"top", "Center"->"middle", anything else (incl. unset)
/// ->"bottom".
fn mapVAlign(s: []const u8) []const u8 {
    const t = std.mem.trim(u8, s, " ");
    if (std.mem.eql(u8, t, "Top")) return "top";
    if (std.mem.eql(u8, t, "Center")) return "middle";
    return "bottom";
}

/// One stroked element of a screen-space figure a rule CONSTRUCTED via
/// AugmentedRay / ArcByRadius — a light-sector leg (ray) or sector arc/ring. Sizes
/// stay in their source units (display mm, or a ground-distance leg in metres); the
/// baker tessellates them around the feature anchor per zoom (mm are fixed display
/// millimetres, hence per-zoom). Mirrors Go's portrayal.AugmentedFigure.
pub const AugFigure = struct {
    is_ray: bool, // true: a straight leg (bearing/length); false: an arc/ring
    // Ray params: true-north bearing (already from-seaward reversed by the rule) and
    // its length as display mm, OR as a ground distance (metres) when length_ground_m>0.
    bearing_deg: f64 = 0,
    length_mm: f64 = 0,
    length_ground_m: f64 = 0,
    // Arc params, centred on the anchor; a 0 sweep is a full all-round ring.
    radius_mm: f64 = 0,
    start_deg: f64 = 0,
    sweep_deg: f64 = 0,
    // Stroke from the rule's LineStyle (width in mm; dashed from its dash length).
    color: []const u8 = "CHBLK",
    width_mm: f64 = 0,
    dashed: bool = false,
    // Explicit anchor from an AugmentedPoint instruction (else the feature geometry).
    anchor_lon: f64 = 0,
    anchor_lat: f64 = 0,
    has_anchor: bool = false,
    paint: ?Paint = null,
    vg: i64 = 0, // the figure's draw viewing group, so sector arcs filter independently
};

pub const Portrayal = struct {
    fill_token: ?[]const u8 = null, // ColorFill (last wins)
    fill_paint: ?Paint = null,
    patterns: []const []const u8 = &.{}, // AreaFillReference
    /// The paint of each pattern, or no entries.
    pattern_paints: []const ?Paint = &.{},
    lines: []const Line = &.{},
    points: []const Point = &.{},
    texts: []const Text = &.{},
    // The largest DrawingPriority of the stream, or 0 with none. Each item has
    // its own in `paint`, and the scene draws it with that one.
    display_priority: i64 = 0,
    // S-101 DisplayPlane: 0 = UnderRadar (the near-universal default), 1 = OverRadar.
    // Surfaced as the MVT `plane` property (emitted only when 1), and
    // an order of the marks only with a radar picture (render.paint.key).
    plane: i64 = 0,
    // S-52 display-category rank (§10.3.4): 0=base, 1=standard, 2=other. The feature
    // takes the MOST-VISIBLE (lowest) band over its instructions' viewing groups;
    // standard (1) when none carries a category band. Surfaced as the MVT `cat`
    // property so the mariner's Base/Standard/Other selection filters client-side.
    cat: i64 = 1,
    // Raw S-101 viewing-group number of the feature's PRIMARY draw (the first
    // instruction whose draw viewing group is a real 1xxxx/2xxxx/3xxxx/9xxxx display
    // group). For a non-text section the modifier is `ViewingGroup:<drawVG>` (arg0);
    // for a text section it is `ViewingGroup:<textGroup>,<drawVG>` (arg1 is the draw
    // group). Surfaced as the MVT `vg` property so the client can filter on the exact
    // viewing group (§14.5), not just the coarse Base/Standard/Other category band. 0
    // when the feature carries no banded viewing group.
    vg: i64 = 0,
    // Date-dependent validity (S-52 §10.4.1.1), from the feature-level `Date:start,
    // end` instruction. S-100 truncated dates: a "--" prefix marks a recurring
    // month-day bound. Empty when the feature is undated. Surfaced as the MVT
    // date_start/date_end/date_recurring properties.
    date_start: []const u8 = "",
    date_end: []const u8 = "",
    // Constructed screen-space sector figures (LightSectored legs/arcs), tessellated
    // around the feature anchor by the baker. Empty for non-sectored features.
    aug_figures: []const AugFigure = &.{},
    // The rule set an infinite ScaleMinimum: the feature shows at each scale, whatever
    // its SCAMIN is. UDWHAZ05 does that for a danger in safe water.
    no_scale_minimum: bool = false,
};

/// The ScaleMinimum of the rules that has no limit (scaminInfinite of the catalogue).
const SCAMIN_INFINITE = "2147483647";

/// Whether the last ScaleMinimum of an instruction stream has no limit.
pub fn noScaleMinimum(stream: []const u8) bool {
    const key = "ScaleMinimum:";
    const at = std.mem.lastIndexOf(u8, stream, key) orelse return false;
    if (at > 0 and stream[at - 1] != ';') return false;
    var it = std.mem.splitScalar(u8, stream[at + key.len ..], ';');
    return std.mem.eql(u8, it.first(), SCAMIN_INFINITE);
}

/// Display-category rank for a viewing group, from its leading digit (S-52 §10.3.4):
/// 1xxxx Base, 2xxxx Standard, 3xxxx/9xxxx Other. Anything else (text-group
/// selectors, <10000) carries no category band -> -1. Mirrors the Go
/// displayCategoryForViewingGroup (internal/engine/portrayal/s101build.go).
fn categoryRank(vg: i64) i64 {
    return switch (@divTrunc(vg, 10000)) {
        1 => 0, // Display Base
        2 => 1, // Display Standard
        3, 9 => 2, // Display Other (incl. 9xxxx quality/CATZOC overlays)
        else => -1, // no display-category band
    };
}

/// The first group of a ViewingGroup instruction that has a display category.
/// A text section has its text group before the group of the feature, and a
/// symbol section can have a selector (90011) after it.
fn drawGroup(val: []const u8) i64 {
    var it = std.mem.splitScalar(u8, val, ',');
    while (it.next()) |part| {
        const vg = std.fmt.parseInt(i64, std.mem.trim(u8, part, " "), 10) catch continue;
        if (categoryRank(vg) >= 0) return vg;
    }
    return 0;
}

fn nthCsv(s: []const u8, n: usize) []const u8 {
    var it = std.mem.splitScalar(u8, s, ',');
    var i: usize = 0;
    while (it.next()) |part| : (i += 1) if (i == n) return part;
    return "";
}

/// A NaN or infinite number reads as 0, the same as text that does not parse.
fn toFloat(s: []const u8) f64 {
    return numcast.finite(std.fmt.parseFloat(f64, std.mem.trim(u8, s, " ")) catch 0) orelse 0;
}

/// Reverse the framework's EncodeDEFString escaping (`& ; : ,` -> `&a &s &c &m`),
/// so text escaped to survive the ;/:/, tokenizing decodes back to the display
/// string. The escape char (`&a` -> `&`) MUST be decoded LAST or an encoded
/// separator like `&as` (== literal `&s`) would wrongly become `;`. Mirrors Go
/// decodeDEF (pkg/s100/instructions/instructions.go:337). Allocates into `a`.
pub fn decodeDEF(a: Allocator, s: []const u8) ![]const u8 {
    if (std.mem.indexOfScalar(u8, s, '&') == null) return s;
    var r = try std.mem.replaceOwned(u8, a, s, "&s", ";");
    r = try std.mem.replaceOwned(u8, a, r, "&c", ":");
    r = try std.mem.replaceOwned(u8, a, r, "&m", ",");
    r = try std.mem.replaceOwned(u8, a, r, "&a", "&");
    return r;
}

// S-101 simple-line widths are millimetres; the engine renders in pixels. Mirrors
// Go's pxPerMM = float64(DefaultPxPerSymbolUnit)*100, DefaultPxPerSymbolUnit being
// float32(0.01/0.26458) (~3.7796 px/mm). Kept in the float32->float64 form so the
// scaled width matches the oracle.
pub const PX_PER_MM: f64 = @as(f64, @as(f32, 0.01 / 0.26458)) * 100.0;

/// The RCID of an edge reference `<rcid>#E` or `<rcid>#E,false`. Null for a
/// reference to the whole geometry.
fn edgeRef(val: []const u8) ?u32 {
    const id = nthCsv(val, 0);
    if (!std.mem.endsWith(u8, id, "#E")) return null;
    return std.fmt.parseInt(u32, id[0 .. id.len - 2], 10) catch null;
}

/// The viewing groups of a ViewingGroup instruction. A text group (a number
/// under 100, S-52 section 14.5) is not one of them: it is for a text alone.
/// A rule can draw a symbol after a text with no new ViewingGroup, and that
/// symbol must not go away with the names.
fn groupList(a: Allocator, val: []const u8) ![]const i64 {
    var out = std.ArrayList(i64).empty;
    var it = std.mem.splitScalar(u8, val, ',');
    while (it.next()) |part| {
        const n = std.fmt.parseInt(i64, std.mem.trim(u8, part, " "), 10) catch continue;
        if (n < 100) continue;
        try out.append(a, n);
    }
    return out.items;
}

/// Add a line to `lines`. A line on edges joins an earlier line of the same
/// look and paint: the rules draw a boundary edge by edge, and one line on all its edges
/// keeps the dashes and the pattern in step from edge to edge.
fn addLine(a: Allocator, lines: *std.ArrayList(Line), line_edges: *std.ArrayList(std.ArrayList(u32)), line: Line, on: []const u32) !void {
    if (on.len > 0) for (lines.items, line_edges.items) |*l, *e| {
        if (e.items.len == 0 or !std.mem.eql(u8, l.style, line.style)) continue;
        // A named line style has its own pen, so the last LineStyle has no part in it.
        const plain = for ([_][]const u8{ "solid", "dotted", "dashed", "long_dashed" }) |n| {
            if (std.mem.eql(u8, line.style, n)) break true;
        } else false;
        if (plain and (l.width != line.width or !std.mem.eql(u8, l.color, line.color))) continue;
        if (!std.meta.eql(l.paint, line.paint) or l.unsuppressed != line.unsuppressed) continue;
        try e.appendSlice(a, on);
        l.edges = e.items;
        return;
    };
    var e = std.ArrayList(u32).empty;
    try e.appendSlice(a, on);
    try line_edges.append(a, e);
    var l = line;
    l.edges = e.items;
    try lines.append(a, l);
}

/// The name of a simple line style from the interval of its LineStyle in mm. The
/// rules have three intervals: 1.8 (dot), 5.4 (dash), and 8 (the limit of an
/// information area). A solid line has no interval.
fn simpleStyle(interval_mm: f64) []const u8 {
    if (!(interval_mm > 0)) return "solid";
    if (interval_mm < 3.6) return "dotted";
    return if (interval_mm < 6.7) "dashed" else "long_dashed";
}

/// Parse one feature's instruction stream. Allocates into `a` (use an arena).
pub fn parse(a: Allocator, stream: []const u8) !Portrayal {
    var patterns = std.ArrayList([]const u8).empty;
    var pattern_paints = std.ArrayList(?Paint).empty;
    var paint = Paint{}; // of the current section
    // False until the stream gives a DrawingPriority. An item before that has
    // no paint of its own, and draws with the largest priority of the stream.
    var has_priority = false;
    var fill_paint: ?Paint = null;
    var lines = std.ArrayList(Line).empty;
    var line_edges = std.ArrayList(std.ArrayList(u32)).empty; // per line: Line.edges
    var cur_edges = std.ArrayList(u32).empty; // the edges that SpatialReference names
    var points = std.ArrayList(Point).empty;
    var texts = std.ArrayList(Text).empty;
    var aug_figures = std.ArrayList(AugFigure).empty;

    var fill_token: ?[]const u8 = null;
    var display_priority: i64 = 0; // feature DrawingPriority = max seen in the stream
    var plane: i64 = 0; // S-101 DisplayPlane: 0 UnderRadar (default), 1 OverRadar
    var cat: i64 = -1; // most-visible display-category rank; -1 until a banded VG is seen
    var vg: i64 = 0; // controlling viewing group = most-visible draw's banded VG (band(vg)==cat)
    var date_start: []const u8 = "";
    var date_end: []const u8 = "";
    // running state set by modifier instructions, applied at the next verb
    var cur_width: f64 = 1;
    var cur_color: []const u8 = "CHBLK";
    var cur_style: []const u8 = "_simple_";
    var cur_rot: f64 = 0;
    var cur_rot_north: bool = false; // Rotation CRS == GeographicCRS (rotates with true north)
    var cur_ox: f64 = 0;
    var cur_oy: f64 = 0;
    var cur_text_up: f64 = 0; // TextVerticalOffset, in mm, and up is positive
    var cur_font: []const u8 = "CHBLK";
    var cur_font_size: f64 = 0; // FontSize px (0 => emit default 12)
    var cur_weight: Weight = .regular;
    var cur_slant: Slant = .upright;
    var cur_align_h: []const u8 = ""; // TextAlignHorizontal (raw; mapped at TextInstruction)
    var cur_align_v: []const u8 = ""; // TextAlignVertical (raw; mapped at TextInstruction)
    var cur_tgrp: i64 = 0; // text group (S-52 §14.5) of the most recent ViewingGroup
    var cur_dash_len: f64 = 0; // dash length (LineStyle arg1) of the current _simple_ stroke
    var cur_groups: []const i64 = &.{}; // each viewing group of the most recent ViewingGroup
    var cur_draw_vg: i64 = 0; // draw viewing group of the most recent ViewingGroup section
    // The screen-space figure currently under construction (AugmentedRay/ArcByRadius);
    // a LineInstruction strokes it (rather than the feature geometry) until ClearGeometry.
    const AugKind = enum { ray, arc };
    var cur_aug: ?AugKind = null;
    var aug_bearing: f64 = 0;
    var aug_len_mm: f64 = 0;
    var aug_len_ground: f64 = 0;
    var aug_radius_mm: f64 = 0;
    var aug_start: f64 = 0;
    var aug_sweep: f64 = 0;
    var cur_anchor_lon: f64 = 0;
    var cur_anchor_lat: f64 = 0;
    var cur_has_anchor: bool = false;
    var in_safety_edge = false;
    var in_date_mark = false;

    var it = std.mem.splitScalar(u8, stream, ';');
    while (it.next()) |item| {
        if (item.len == 0) continue;
        // The safety contour of DEPARE03, one section for each edge of a depth
        // area, from its viewing group 13010 to ClearGeometry. It follows the
        // safety contour of the mariner, so the engine draws it from
        // Cell.safety_edges. The section names an edge, and this parse has no
        // edge: it would put the line and its priority on the whole area.
        if (in_safety_edge) {
            in_safety_edge = !std.mem.eql(u8, item, "ClearGeometry");
            continue;
        }
        if (std.mem.eql(u8, item, "ViewingGroup:13010")) {
            in_safety_edge = true;
            continue;
        }
        // ClearGeometry / other colon-less verbs: end of an augmented-geometry run —
        // drop the explicit anchor and constructed figure so later draws re-attach to
        // the feature geometry (mirrors Go's ClearGeometry).
        if (std.mem.eql(u8, item, "ClearGeometry")) {
            cur_edges.clearRetainingCapacity();
            cur_aug = null;
            cur_has_anchor = false;
            cur_anchor_lon = 0;
            cur_anchor_lat = 0;
            continue;
        }
        const colon = std.mem.indexOfScalar(u8, item, ':') orelse continue;
        const key = item[0..colon];
        const own: ?Paint = if (has_priority) paint else null;
        const val = item[colon + 1 ..];

        if (std.mem.eql(u8, key, "ColorFill")) {
            fill_token = val;
            fill_paint = own;
        } else if (std.mem.eql(u8, key, "SpatialReference")) {
            if (edgeRef(val)) |rcid| try cur_edges.append(a, rcid);
        } else if (std.mem.eql(u8, key, "AreaFillReference")) {
            // DIAMOND1 (SEABED01 shallow-water pattern) follows the safety
            // contour of the mariner, so the style draws it from drval1 and
            // drval2 (the depth-shallow-pattern layer). Baking it would fix
            // it to the safety contour of the bake.
            if (!std.mem.eql(u8, val, "DIAMOND1")) {
                try patterns.append(a, val);
                try pattern_paints.append(a, own);
            }
        } else if (std.mem.eql(u8, key, "LineStyle")) {
            // _simple_,<dashLength>,<width>,<color>
            cur_style = nthCsv(val, 0);
            cur_dash_len = toFloat(nthCsv(val, 1));
            cur_width = toFloat(nthCsv(val, 2));
            cur_color = nthCsv(val, 3);
        } else if (std.mem.eql(u8, key, "LineInstruction") or std.mem.eql(u8, key, "LineInstructionUnsuppressed")) {
            // LineInstructionUnsuppressed (UpdateInformation chart-revision overlay,
            // CHRVID02/CHRVDEL2) emits the same stroke as LineInstruction, and a line
            // of higher priority on its edge does not hide it.
            // Go Reduce folds both into one case (instructions.go:301), and so does
            // this one branch.
            const unsuppressed = std.mem.eql(u8, key, "LineInstructionUnsuppressed");
            if (cur_aug) |kind| {
                // A figure (sector leg/arc) is current: this strokes THAT screen-space
                // geometry with the current LineStyle, not the feature's own geometry.
                try aug_figures.append(a, .{
                    .paint = own,
                    .is_ray = kind == .ray,
                    .bearing_deg = aug_bearing,
                    .length_mm = aug_len_mm,
                    .length_ground_m = aug_len_ground,
                    .radius_mm = aug_radius_mm,
                    .start_deg = aug_start,
                    .sweep_deg = aug_sweep,
                    .color = cur_color,
                    .width_mm = cur_width,
                    .dashed = cur_dash_len > 0,
                    .anchor_lon = cur_anchor_lon,
                    .anchor_lat = cur_anchor_lat,
                    .has_anchor = cur_has_anchor,
                    .vg = cur_draw_vg,
                });
            } else if (std.mem.eql(u8, val, "_simple_")) {
                // mm -> px (Go SimpleLine.Width * pxPerMM); raw mm rendered ~3.78x too thin.
                // The interval of the LineStyle tells a dotted line (1.8 mm) from a
                // dashed one (5.4 mm). render.surface.Dash.named reads the name.
                const simple_style = simpleStyle(cur_dash_len);
                try addLine(a, &lines, &line_edges, .{ .paint = own, .style = simple_style, .width = cur_width * PX_PER_MM, .color = cur_color, .unsuppressed = unsuppressed }, cur_edges.items);
            } else {
                // named complex line pattern
                try addLine(a, &lines, &line_edges, .{ .paint = own, .style = val, .width = cur_width, .color = cur_color, .unsuppressed = unsuppressed }, cur_edges.items);
            }
        } else if (std.mem.eql(u8, key, "AugmentedRay")) {
            // "AugmentedRay:<bearingCRS>,<bearing>,<lenCRS>,<len>" — a leg from the
            // anchor. The bearing (arg1) is already from-seaward reversed. The LENGTH's
            // CRS (arg2) sets its unit: GeographicCRS => ground metres (a fixed ground
            // distance), else display mm (the short sector leg).
            aug_bearing = toFloat(nthCsv(val, 1));
            const len_crs = std.mem.trim(u8, nthCsv(val, 2), " ");
            const len_val = toFloat(nthCsv(val, 3));
            aug_len_mm = 0;
            aug_len_ground = 0;
            if (std.mem.eql(u8, len_crs, "GeographicCRS")) aug_len_ground = len_val else aug_len_mm = len_val;
            cur_aug = .ray;
        } else if (std.mem.eql(u8, key, "ArcByRadius")) {
            // "ArcByRadius:<cx>,<cy>,<radiusMM>,<startDeg>,<sweepDeg>" — an arc/ring
            // centred on the anchor (cx,cy is 0 for sector figures).
            aug_radius_mm = toFloat(nthCsv(val, 2));
            aug_start = toFloat(nthCsv(val, 3));
            aug_sweep = toFloat(nthCsv(val, 4));
            cur_aug = .arc;
        } else if (std.mem.eql(u8, key, "AugmentedPoint")) {
            // "AugmentedPoint:<CRS>,<x>,<y>" places subsequent figures at the geographic
            // point (x=lon, y=lat) rather than the feature geometry.
            cur_anchor_lon = toFloat(nthCsv(val, 1));
            cur_anchor_lat = toFloat(nthCsv(val, 2));
            cur_has_anchor = true;
        } else if (std.mem.eql(u8, key, "Rotation")) {
            // S-101 form "Rotation:<CRS>,<angle>" (GeographicCRS=true-north, else
            // screen); a bare "Rotation:<angle>" with no CRS is screen-referenced.
            const crs = nthCsv(val, 0);
            const ang = nthCsv(val, 1);
            if (ang.len == 0) {
                cur_rot = toFloat(crs); // bare angle
                cur_rot_north = false;
            } else {
                cur_rot = toFloat(ang);
                cur_rot_north = std.mem.eql(u8, std.mem.trim(u8, crs, " "), "GeographicCRS");
            }
        } else if (std.mem.eql(u8, key, "LocalOffset")) {
            cur_ox = toFloat(nthCsv(val, 0));
            // S-100 Part 9, figure 9-17: the y-axis at a point is up. Here y is down.
            cur_oy = 0 - toFloat(nthCsv(val, 1));
        } else if (std.mem.eql(u8, key, "TextVerticalOffset")) {
            // S-100 Part 9a: in mm above the anchor. The rules for lights put the text
            // of a second light at the same place one line lower with it.
            cur_text_up = toFloat(val);
        } else if (std.mem.eql(u8, key, "PointInstruction")) {
            try points.append(a, .{ .paint = own, .symbol = val, .rotation = cur_rot, .offset_x = cur_ox, .offset_y = cur_oy, .rot_north = cur_rot_north, .groups = cur_groups });
        } else if (std.mem.eql(u8, key, "FontColor")) {
            cur_font = val;
        } else if (std.mem.eql(u8, key, "FontSize")) {
            cur_font_size = toFloat(val);
        } else if (std.mem.eql(u8, key, "FontWeight")) {
            // CHARS weight: Bold emboldens; Medium/Light both hold at regular so no
            // label drops below the S-52 readable-from-1m floor.
            cur_weight = if (std.mem.eql(u8, std.mem.trim(u8, val, " "), "Bold")) .bold else .regular;
        } else if (std.mem.eql(u8, key, "FontSlant")) {
            // CHARS slant: "Italics" -> italic (hydrography), else upright.
            cur_slant = if (std.mem.eql(u8, std.mem.trim(u8, val, " "), "Italics")) .italic else .upright;
        } else if (std.mem.eql(u8, key, "TextAlignHorizontal")) {
            cur_align_h = val;
        } else if (std.mem.eql(u8, key, "TextAlignVertical")) {
            cur_align_v = val;
        } else if (std.mem.eql(u8, key, "TextInstruction")) {
            // The reference is DEF-encoded (separators escaped); decode it. The
            // oracle drops an OpText whose decoded reference is empty (s101emit.go:123,
            // `if cmd.Reference == "" return nil`) — skip it here, equivalently.
            const txt = try decodeDEF(a, val);
            if (txt.len == 0) continue;
            try texts.append(a, .{ .paint = own, .text = txt, .color = cur_font, .group = cur_tgrp, .font_size = cur_font_size, .weight = cur_weight, .slant = cur_slant, .halign = mapHAlign(cur_align_h), .valign = mapVAlign(cur_align_v), .offset_x = cur_ox, .offset_y = cur_oy - cur_text_up });
        } else if (std.mem.eql(u8, key, "DrawingPriority")) {
            // S-52 display priority. A feature draws across several viewing groups,
            // each with its own DrawingPriority.
            const v = std.fmt.parseInt(i64, std.mem.trim(u8, val, " "), 10) catch continue;
            paint.priority = v;
            has_priority = true;
            // The section of SY(CHDATD01) is no part of the object, so its priority 24
            // is not the largest one of the object.
            if (!in_date_mark and v > display_priority) display_priority = v;
        } else if (std.mem.eql(u8, key, "ViewingGroup")) {
            // The feature's display category is the most-visible (lowest-rank) band
            // over its instructions. Text instructions carry ViewingGroup:<textGroup>,
            // <drawVG>; arg 0 there is the small text-group number, which categoryRank
            // maps to -1 (no band), so it correctly never lowers the category.
            const arg0 = std.mem.trim(u8, nthCsv(val, 0), " ");
            const arg1 = std.mem.trim(u8, nthCsv(val, 1), " ");
            in_date_mark = std.mem.eql(u8, arg1, "90022");
            const vg0 = std.fmt.parseInt(i64, arg0, 10) catch continue;
            cur_groups = try groupList(a, val);
            paint.vg = drawGroup(val);
            const paint_rank = categoryRank(paint.vg);
            paint.cat = if (paint_rank >= 0 and @divTrunc(paint.vg, 10000) != 9) paint_rank else null;
            cur_tgrp = vg0; // for a text instruction, arg 0 is its S-52 text group
            // The feature's display category AND its controlling viewing group come from
            // the SAME most-visible (lowest-rank) draw, so band(vg) == cat always holds
            // and the cat / viewing-group filters can never contradict (matches the Go
            // baker's cat selection, s101build.go:400). arg0 is the banded draw VG for a
            // non-text section; a text section puts its text group in arg0 (rank -1) so
            // text never controls cat/vg — the banded text draw VG (arg1) is the separate
            // tgrp axis. The first draw's vg never wins by its position alone.
            const rank = categoryRank(vg0);
            if (rank >= 0 and (cat < 0 or rank < cat)) {
                cat = rank;
                vg = vg0;
            }
            // Current section's draw VG (arg1 for a text section, else arg0), carried by
            // this section's aug figures — sector arcs filter on their OWN vg independent
            // of the feature-level rule above.
            const draw_vg = if (arg1.len > 0) (std.fmt.parseInt(i64, arg1, 10) catch vg0) else vg0;
            cur_draw_vg = draw_vg;
        } else if (std.mem.eql(u8, key, "Date")) {
            // Feature-level validity period "start,end" (either bound may be empty).
            date_start = std.mem.trim(u8, nthCsv(val, 0), " ");
            date_end = std.mem.trim(u8, nthCsv(val, 1), " ");
        } else if (std.mem.eql(u8, key, "DisplayPlane")) {
            // S-101 draw plane vs the radar overlay. UnderRadar (the near-universal
            // default) stays 0, and OverRadar is 1.
            // Any other/unknown value stays 0.
            paint.plane = @intFromBool(std.mem.eql(u8, std.mem.trim(u8, val, " "), "OverRadar"));
            if (paint.plane == 1) plane = 1;
        }
        // AlertReference / Hover / etc. are display metadata we don't map yet.
    }

    return .{
        .fill_token = fill_token,
        .fill_paint = fill_paint,
        .patterns = patterns.items,
        .pattern_paints = pattern_paints.items,
        .lines = lines.items,
        .points = points.items,
        .texts = texts.items,
        .display_priority = display_priority,
        .plane = plane,
        .cat = if (cat < 0) 1 else cat, // no banded VG -> Standard
        .vg = vg,
        .date_start = date_start,
        .date_end = date_end,
        .aug_figures = aug_figures.items,
        .no_scale_minimum = noScaleMinimum(stream),
    };
}

test "an infinite ScaleMinimum takes the place of the one of the feature" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const safe = try parse(a, "ScaleMinimum:21999;ViewingGroup:14010;DrawingPriority:24;ScaleMinimum:2147483647;PointInstruction:ISODGR01");
    try std.testing.expect(safe.no_scale_minimum);
    const shallow = try parse(a, "ScaleMinimum:21999;ViewingGroup:24020;PointInstruction:ISODGR01");
    try std.testing.expect(!shallow.no_scale_minimum);
    try std.testing.expect(!(try parse(a, "PointInstruction:ISODGR01")).no_scale_minimum);
}

test "each item has the priority, the plane, and the group of its own section" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const p = try parse(arena.allocator(), "ViewingGroup:12010;DrawingPriority:3;DisplayPlane:UnderRadar;ColorFill:LANDA;" ++
        "ViewingGroup:22010;DrawingPriority:12;DisplayPlane:OverRadar;LineInstruction:_simple_;PointInstruction:AIRARE02;" ++
        "ViewingGroup:90000;DrawingPriority:9;DisplayPlane:UnderRadar;AreaFillReference:MARSHES1;AreaFillReference:DIAMOND1;" ++
        "ViewingGroup:27010,90011;PointInstruction:LOWACC01;" ++
        "ViewingGroup:26,32010;DrawingPriority:24;TextInstruction:Big Island");
    try std.testing.expectEqual(Paint{ .priority = 3, .vg = 12010, .cat = 0 }, p.fill_paint.?);
    try std.testing.expectEqual(Paint{ .priority = 12, .plane = 1, .vg = 22010, .cat = 1 }, p.lines[0].paint.?);
    try std.testing.expectEqual(Paint{ .priority = 12, .plane = 1, .vg = 22010, .cat = 1 }, p.points[0].paint.?);
    // A selector of the mariner does not depend on the display category.
    try std.testing.expectEqualSlices(?Paint, &.{.{ .priority = 9, .vg = 90000 }}, p.pattern_paints);
    try std.testing.expectEqual(Paint{ .priority = 9, .vg = 27010, .cat = 1 }, p.points[1].paint.?);
    try std.testing.expectEqual(Paint{ .priority = 24, .vg = 32010, .cat = 2 }, p.texts[0].paint.?);

    // An item before the first DrawingPriority has no paint of its own, so it
    // keeps the largest priority of the stream and does not fall to 0.
    const q = try parse(arena.allocator(), "DisplayPlane:OverRadar;PointInstruction:ISODGR01;ColorFill:DEPVS;AreaFillReference:MARSHES1;" ++
        "DrawingPriority:24;PointInstruction:BOYLAT01");
    try std.testing.expectEqual(null, q.points[0].paint);
    try std.testing.expectEqual(null, q.fill_paint);
    try std.testing.expectEqual(null, q.pattern_paints[0]);
    try std.testing.expectEqual(Paint{ .priority = 24, .plane = 1 }, q.points[1].paint.?);
    try std.testing.expectEqual(24, q.display_priority);

    // Two lines on edges with the same look and two priorities stay two lines.
    const e = try parse(arena.allocator(), "DrawingPriority:3;SpatialReference:7#E;LineInstruction:LOWACC21;ClearGeometry;" ++
        "DrawingPriority:12;SpatialReference:8#E;LineInstruction:LOWACC21");
    try std.testing.expectEqual(2, e.lines.len);
    try std.testing.expectEqual(Paint{ .priority = 3 }, e.lines[0].paint.?);
    try std.testing.expectEqual(Paint{ .priority = 12 }, e.lines[1].paint.?);
}

test "decodeDEF reverses the framework escaping (escape char decoded last)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // No '&' -> returned verbatim.
    try std.testing.expectEqualStrings("Fishing Creek", try decodeDEF(a, "Fishing Creek"));
    // Each escaped separator decodes back.
    try std.testing.expectEqualStrings("a;b:c,d", try decodeDEF(a, "a&sb&cc&md"));
    // A literal ampersand (encoded &a) decodes; and the order matters: the encoded
    // form of a literal "&s" is "&as", which must decode to "&s", not ";".
    try std.testing.expectEqualStrings("R&D", try decodeDEF(a, "R&aD"));
    try std.testing.expectEqualStrings("&s", try decodeDEF(a, "&as"));
}

test "a simple line keeps its kind: solid, dotted, dashed, or long dashed" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const p = try parse(arena.allocator(), "LineStyle:_simple_,,0.64,CHBLK;LineInstruction:_simple_;" ++
        "Dash:0,0.6;LineStyle:_simple_,1.8,0.64,CHBLK;LineInstruction:_simple_;" ++
        "Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHMGD;LineInstruction:_simple_;" ++
        "Dash:2,6;LineStyle:_simple_,8,0.32,CHMGF;LineInstruction:_simple_");
    const want = [_][]const u8{ "solid", "dotted", "dashed", "long_dashed" };
    try std.testing.expectEqual(want.len, p.lines.len);
    for (want, p.lines) |w, l| try std.testing.expectEqualStrings(w, l.style);
}

test "TextInstruction decodes DEF and drops empty text" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // An escaped label decodes; an empty TextInstruction is dropped.
    const p = try parse(a, "FontColor:CHBLK;TextInstruction:Smith&cs Cove;TextInstruction:");
    try std.testing.expectEqual(@as(usize, 1), p.texts.len);
    try std.testing.expectEqualStrings("Smith:s Cove", p.texts[0].text);
}

test "parse the real DEPARE03 instruction stream" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // The actual output from chartplotter-render --s101portray (DepthArea, 5-10 m).
    const stream =
        "ViewingGroup:13030;DrawingPriority:3;DisplayPlane:UnderRadar;" ++
        "AlertReference:SafetyContour;ColorFill:DEPMS;" ++
        "ViewingGroup:90000;DrawingPriority:9;DisplayPlane:UnderRadar;AreaFillReference:DIAMOND1";
    const p = try parse(a, stream);
    try std.testing.expectEqualStrings("DEPMS", p.fill_token.?);
    // DIAMOND1 is dropped (client-owned shallow-water pattern), so no patterns remain.
    try std.testing.expectEqual(@as(usize, 0), p.patterns.len);
    // The fill keeps the priority of its own section, whatever the pattern has.
    try std.testing.expectEqual(@as(i64, 3), p.fill_paint.?.priority);
    try std.testing.expectEqual(@as(i64, 13030), p.fill_paint.?.vg);
    // DisplayPlane:UnderRadar -> plane 0 (the default; emitted-untagged in the tile).
    try std.testing.expectEqual(@as(i64, 0), p.plane);
    // Display category = most visible over {13030 -> Base, 90000 -> Other} = Base.
    try std.testing.expectEqual(@as(i64, 0), p.cat);
}

test "the safety contour sections of a depth area stay out of its portrayal" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fill = "ViewingGroup:13030;DrawingPriority:3;DisplayPlane:UnderRadar;ColorFill:DEPMD";
    const edge = ";AlertReference:SafetyContour;ViewingGroup:13010;DrawingPriority:24;DisplayPlane:OverRadar;" ++
        "SpatialReference:7#E;LineStyle:_simple_,,0.64,DEPSC;LineInstruction:_simple_;" ++
        "ViewingGroup:90030;DrawingPriority:24;DisplayPlane:OverRadar;LinePlacement:Relative,0.5,,true;" ++
        "PointInstruction:SAFCON09;ClearGeometry;AlertReference";
    const p = try parse(a, fill ++ edge ++ edge ++ ";LineStyle:_simple_,,0.32,CHGRF;LineInstruction:_simple_");
    try std.testing.expectEqualDeep(try parse(a, fill ++ ";LineStyle:_simple_,,0.32,CHGRF;LineInstruction:_simple_"), p);
    // Control: the line after the sections stays.
    try std.testing.expectEqual(@as(usize, 1), p.lines.len);
    try std.testing.expectEqualStrings("CHGRF", p.lines[0].color);
}

test "the lines of a boundary with edges of two qualities keep their edges" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const solid = "LineStyle:_simple_,,0.32,CSTLN;LineInstruction:_simple_;ClearGeometry;";
    const p = try parse(a, "ViewingGroup:12410;SpatialReference:7#E;LineInstruction:LOWACC21;ClearGeometry;" ++
        "SpatialReference:8#E,false;" ++ solid ++ "SpatialReference:9#E;" ++ solid ++
        "SpatialReference:11#E;LineInstruction:LOWACC21;ClearGeometry;" ++
        "SpatialReference:3#C;LineInstruction:LOWACC21");
    try std.testing.expectEqual(@as(usize, 3), p.lines.len);
    try std.testing.expectEqualStrings("LOWACC21", p.lines[0].style);
    try std.testing.expectEqualSlices(u32, &.{ 7, 11 }, p.lines[0].edges);
    try std.testing.expectEqualStrings("solid", p.lines[1].style);
    try std.testing.expectEqualSlices(u32, &.{ 8, 9 }, p.lines[1].edges);
    // A reference to the whole geometry is a line on the whole feature.
    try std.testing.expectEqual(@as(usize, 0), p.lines[2].edges.len);
}

test "the date mark keeps the display priority of its object" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const p = try parse(arena.allocator(), "Date:20270101;TimeValid:geSemiInterval;" ++
        "ViewingGroup:25010;DrawingPriority:12;DisplayPlane:UnderRadar;LineStyle:_simple_,,0.32,TRFCF;LineInstruction:_simple_;" ++
        "ViewingGroup:25010,90022;DrawingPriority:24;PointInstruction:CHDATD01");
    try std.testing.expectEqual(@as(i64, 12), p.display_priority);
    try std.testing.expectEqual(@as(i64, 25010), p.vg);
    try std.testing.expectEqual(@as(usize, 1), p.points.len);
    try std.testing.expectEqualStrings("20270101", p.date_start);
    try std.testing.expectEqualStrings("", p.date_end);
}

test "DisplayPlane:OverRadar parses to plane=1 (UnderRadar/absent stay 0)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const over = try parse(a, "ViewingGroup:27070;DrawingPriority:24;DisplayPlane:OverRadar;PointInstruction:LIGHTS13");
    try std.testing.expectEqual(@as(i64, 1), over.plane);
    const under = try parse(a, "ViewingGroup:27070;DrawingPriority:24;DisplayPlane:UnderRadar;PointInstruction:LIGHTS13");
    try std.testing.expectEqual(@as(i64, 0), under.plane);
    const none = try parse(a, "ViewingGroup:27070;DrawingPriority:24;PointInstruction:LIGHTS13");
    try std.testing.expectEqual(@as(i64, 0), none.plane);
}

test "display category defaults to Standard when no banded viewing group" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A text-only stream: ViewingGroup carries a text-group number (no category band).
    const p = try parse(a, "ViewingGroup:21,26070;DrawingPriority:24;FontColor:CHBLK;TextInstruction:Foo");
    try std.testing.expectEqual(@as(i64, 1), p.cat); // Standard
    try std.testing.expectEqual(@as(usize, 1), p.texts.len);
}

test "viewing group: controlling VG = most-visible draw, band(vg)==cat" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Single non-text draw: ViewingGroup:<drawVG> — arg0 is the banded draw group
    // (32050 = Other). vg = 32050 and categoryRank(32050) == cat.
    const ln = try parse(a, "ViewingGroup:32050;DrawingPriority:9;LineStyle:_simple_,,0.96,CHGRD;LineInstruction:_simple_");
    try std.testing.expectEqual(@as(i64, 32050), ln.vg);
    try std.testing.expectEqual(categoryRank(32050), ln.cat);

    // Text-only draw: arg0 (21) is the text group (rank -1, never controls cat/vg) and
    // arg1 (26070) is the tgrp axis, NOT the feature VG. So vg stays 0 (unbanded ->
    // always shown by the deny-list filter), cat defaults to Standard.
    const tx = try parse(a, "ViewingGroup:21,26070;DrawingPriority:24;FontColor:CHBLK;TextInstruction:Foo");
    try std.testing.expectEqual(@as(i64, 0), tx.vg);
    try std.testing.expectEqual(@as(i64, 1), tx.cat);

    // Most-visible across sections: a text group (21), then a Base draw (13030), then an
    // Other draw (90000). vg is the Base draw 13030 (most visible), NOT the first banded
    // draw — and band(vg) == cat == 0 (Base).
    const both = try parse(a, "ViewingGroup:21,29070;FontColor:CHBLK;TextInstruction:Bar;" ++
        "ViewingGroup:13030;ColorFill:DEPMS;ViewingGroup:90000;AreaFillReference:FOO");
    try std.testing.expectEqual(@as(i64, 13030), both.vg);
    try std.testing.expectEqual(categoryRank(13030), both.cat);
    try std.testing.expectEqual(@as(i64, 0), both.cat); // Base

    // No banded VG at all -> vg stays 0.
    const none = try parse(a, "FontColor:CHBLK;TextInstruction:foo");
    try std.testing.expectEqual(@as(i64, 0), none.vg);
}

test "a symbol keeps each of its viewing groups" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // TOPMAR02 adds the group of topmarks for the topmark alone.
    const p = try parse(a, "ViewingGroup:27010;PointInstruction:BOYCAN01;ViewingGroup:27010,27050;PointInstruction:TOPMAR13;" ++
        "ViewingGroup:27010;PointInstruction:BOYCAN02");
    try std.testing.expectEqualSlices(i64, &.{27010}, p.points[0].groups);
    try std.testing.expectEqualSlices(i64, &.{ 27010, 27050 }, p.points[1].groups);
    try std.testing.expectEqualSlices(i64, &.{27010}, p.points[2].groups);
    try std.testing.expectEqual(@as(i64, 27010), p.vg);
    // A symbol after a text is not in the text group of that text.
    const q = try parse(a, "ViewingGroup:21,27010;DrawingPriority:24;TextInstruction:by A;PointInstruction:BOYCAN03");
    try std.testing.expectEqualSlices(i64, &.{27010}, q.points[0].groups);
}

test "parse LightSectored augmented legs + arcs" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // A real LightSectored stream (US4MD82M): two dashed sector-limit legs (display mm)
    // and one arc stroked twice (black backing + yellow), then ClearGeometry + text.
    const stream =
        "ViewingGroup:27070;DrawingPriority:24;DisplayPlane:UnderRadar;Hover:true;" ++
        "AugmentedRay:GeographicCRS,221.0,LocalCRS,25.0;Dash:0,3.6;LineStyle:_simple_,5.4,0.32,CHBLK;LineInstruction:_simple_;" ++
        "AugmentedRay:GeographicCRS,224.0,LocalCRS,25.0;LineInstruction:_simple_;" ++
        "ArcByRadius:0,0,20,221.0,3.0;AugmentedPath:LocalCRS,GeographicCRS,LocalCRS;" ++
        "LineStyle:_simple_,,1.28,CHBLK;LineInstruction:_simple_;" ++
        "LineStyle:_simple_,,0.64,LITYW;LineInstruction:_simple_;ClearGeometry;ClearGeometry;" ++
        "FontColor:CHBLK;ViewingGroup:23,27070;TextInstruction:Fl W 2.5s11.6m";
    const p = try parse(a, stream);

    // 2 dashed legs + 2 arc strokes (black + yellow), and NO feature-geometry lines.
    try std.testing.expectEqual(@as(usize, 0), p.lines.len);
    try std.testing.expectEqual(@as(usize, 4), p.aug_figures.len);

    const leg0 = p.aug_figures[0];
    try std.testing.expect(leg0.is_ray);
    try std.testing.expectApproxEqAbs(@as(f64, 221.0), leg0.bearing_deg, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 25.0), leg0.length_mm, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.32), leg0.width_mm, 1e-9);
    try std.testing.expect(leg0.dashed); // dash length 5.4 > 0
    try std.testing.expectEqualStrings("CHBLK", leg0.color);
    try std.testing.expectEqual(@as(i64, 27070), leg0.vg);

    const leg1 = p.aug_figures[1];
    try std.testing.expect(leg1.is_ray and leg1.dashed); // reuses the prior dashed LineStyle
    try std.testing.expectApproxEqAbs(@as(f64, 224.0), leg1.bearing_deg, 1e-9);

    const arc_back = p.aug_figures[2];
    try std.testing.expect(!arc_back.is_ray);
    try std.testing.expectApproxEqAbs(@as(f64, 20.0), arc_back.radius_mm, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 221.0), arc_back.start_deg, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 3.0), arc_back.sweep_deg, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 1.28), arc_back.width_mm, 1e-9);
    try std.testing.expect(!arc_back.dashed);
    try std.testing.expectEqualStrings("CHBLK", arc_back.color);

    const arc_col = p.aug_figures[3];
    try std.testing.expect(!arc_col.is_ray);
    try std.testing.expectEqualStrings("LITYW", arc_col.color);
    try std.testing.expectApproxEqAbs(@as(f64, 0.64), arc_col.width_mm, 1e-9);

    // The characteristic text still parses (rhythmOfLight path).
    try std.testing.expectEqual(@as(usize, 1), p.texts.len);
    try std.testing.expectEqualStrings("Fl W 2.5s11.6m", p.texts[0].text);
}

test "parse line + point + text instructions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const line = try parse(a, "ViewingGroup:32050;DrawingPriority:9;LineStyle:_simple_,,0.96,CHGRD;LineInstruction:_simple_");
    try std.testing.expectEqual(@as(usize, 1), line.lines.len);
    try std.testing.expectApproxEqAbs(@as(f64, 0.96) * PX_PER_MM, line.lines[0].width, 1e-6); // mm -> px (~3.63)
    try std.testing.expectEqualStrings("CHGRD", line.lines[0].color);
    try std.testing.expectEqual(@as(i64, 9), line.display_priority);

    // LineInstructionUnsuppressed (UpdateInformation overlay) strokes like LineInstruction.
    const uns = try parse(a, "LineStyle:_simple_,,0.64,CHRVID02;LineInstructionUnsuppressed:_simple_");
    try std.testing.expectEqual(@as(usize, 1), uns.lines.len);
    try std.testing.expectEqualStrings("CHRVID02", uns.lines[0].color);

    // No DrawingPriority in the stream -> default 0.
    const nopri = try parse(a, "FontColor:CHBLK;TextInstruction:foo");
    try std.testing.expectEqual(@as(i64, 0), nopri.display_priority);

    const pt = try parse(a, "LocalOffset:1,-2;Rotation:45;PointInstruction:BCNCAR01");
    try std.testing.expectEqual(@as(usize, 1), pt.points.len);
    try std.testing.expectEqualStrings("BCNCAR01", pt.points[0].symbol);
    try std.testing.expectApproxEqAbs(@as(f64, 45), pt.points[0].rotation, 1e-9);
    try std.testing.expect(!pt.points[0].rot_north); // bare form is screen-referenced

    // CRS-qualified rotation (the production form): angle is arg 1, GeographicCRS=true-north.
    const rg = try parse(a, "Rotation:GeographicCRS,135;PointInstruction:LIGHTS11");
    try std.testing.expectApproxEqAbs(@as(f64, 135), rg.points[0].rotation, 1e-9);
    try std.testing.expect(rg.points[0].rot_north);
    const rp = try parse(a, "Rotation:PortrayalCRS,200;PointInstruction:LIGHTS11");
    try std.testing.expectApproxEqAbs(@as(f64, 200), rp.points[0].rotation, 1e-9);
    try std.testing.expect(!rp.points[0].rot_north);

    const tx = try parse(a, "FontColor:CHBLK;TextInstruction:Fl.R.4s");
    try std.testing.expectEqual(@as(usize, 1), tx.texts.len);
    try std.testing.expectEqualStrings("Fl.R.4s", tx.texts[0].text);
}

test "parse OpText FontSize / TextAlign modifiers (and oracle left/bottom defaults)" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Explicit modifiers snapshot onto the TextInstruction (resolved to tile values).
    const p = try parse(a, "FontColor:CHBLK;FontSize:8;TextAlignHorizontal:Center;TextAlignVertical:Top;TextInstruction:Foo");
    try std.testing.expectEqual(@as(usize, 1), p.texts.len);
    try std.testing.expectEqual(@as(f64, 8), p.texts[0].font_size);
    try std.testing.expectEqualStrings("center", p.texts[0].halign);
    try std.testing.expectEqualStrings("top", p.texts[0].valign);

    // No align modifiers -> the oracle defaults (halign "left", valign "bottom") and
    // font_size 0 (the emit substitutes the default 12).
    const d = try parse(a, "FontColor:CHBLK;TextInstruction:Bar");
    try std.testing.expectEqual(@as(f64, 0), d.texts[0].font_size);
    try std.testing.expectEqualStrings("left", d.texts[0].halign);
    try std.testing.expectEqualStrings("bottom", d.texts[0].valign);

    // TextAlignVertical:Center maps to "middle" (not "center"), per valignName.
    const m = try parse(a, "TextAlignVertical:Center;TextInstruction:Baz");
    try std.testing.expectEqualStrings("middle", m.texts[0].valign);

    // S-100 Part 9 Start/End (the catalogue's actual horizontal values, e.g. every
    // buoy name uses End). End -> "right" (was falling through to "left"), Start ->
    // "left". A buoy name (LocalOffset:-3.51,3.51;TextAlignHorizontal:End) resolves
    // to halign "right" + loff "-1,-1", above and left.
    const e = try parse(a, "LocalOffset:-3.51,3.51;TextAlignHorizontal:End;TextInstruction:CR");
    try std.testing.expectEqualStrings("right", e.texts[0].halign);
    try std.testing.expectEqual(@as(f64, -3.51), e.texts[0].offset_x);
    try std.testing.expectEqual(@as(f64, -3.51), e.texts[0].offset_y);
    const st = try parse(a, "TextAlignHorizontal:Start;TextInstruction:Baz");
    try std.testing.expectEqualStrings("left", st.texts[0].halign);
}

test "the text of a second light at one place is one line below the first" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const m = try parse(arena.allocator(), "LocalOffset:7.02,0;TextInstruction:Fl R 12s;TextVerticalOffset:-3.51;TextInstruction:Fl W 12s;" ++
        "PointInstruction:LIGHTS11;TextVerticalOffset:0;TextInstruction:F G");
    const want = [_]f64{ 0, 3.51, 0 };
    for (m.texts, want) |t, y| {
        try std.testing.expectEqual(@as(f64, 7.02), t.offset_x);
        try std.testing.expectEqual(y, t.offset_y);
    }
    // Only a text moves.
    try std.testing.expectEqual(@as(f64, 0), m.points[0].offset_y);
}

test "a positive offset of a rule is up, for a text and for a symbol" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const d = try parse(arena.allocator(), "LocalOffset:3.51,3.51;TextInstruction:V.clr 2.1;PointInstruction:BCNCAR01;LocalOffset:3.51,0;TextInstruction:H.clr 18.8");
    // Here y is down, as on a screen.
    try std.testing.expectEqual(@as(f64, 3.51), d.texts[0].offset_x);
    try std.testing.expectEqual(@as(f64, -3.51), d.texts[0].offset_y);
    try std.testing.expectEqual(@as(f64, -3.51), d.points[0].offset_y);
    try std.testing.expect(d.texts[1].offset_y > d.texts[0].offset_y);
}
