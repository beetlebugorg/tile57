//! Navigational-purpose bands: the map from an S-57 cell's compilation scale to
//! the Web-Mercator zoom range it serves. Pure integer math, shared by the baker
//! (which bakes each cell over its band's zooms) and the compositor (which reads
//! the band to decide overscale fill-up), so neither owns the mapping.

const std = @import("std");

/// Native [minzoom, maxzoom] Web-Mercator span for a navigational-purpose band.
pub const ZoomRange = struct { min: u8, max: u8 };

/// Navigational-purpose bands, finest -> coarsest (the order bands must be baked
/// in for best-band dedup).
pub const Band = enum(u8) { berthing = 0, harbor, approach, coastal, general, overview };

/// All bands finest -> coarsest (the bake call order).
pub const bands_fine_to_coarse = [_]Band{ .berthing, .harbor, .approach, .coastal, .general, .overview };

/// Map a compilation-scale denominator (CSCL, 1:N) to its band.
pub fn bandOf(cscl: i32) Band {
    const n: i64 = if (cscl <= 0) 50_000 else cscl;
    if (n <= 8_000) return .berthing;
    if (n <= 32_000) return .harbor;
    if (n <= 130_000) return .approach;
    if (n <= 500_000) return .coastal;
    if (n <= 2_300_000) return .general;
    return .overview;
}

/// Overscale fill-up depth DEFAULT: how many zooms past its native max a band's
/// own cells keep baking (only where nothing finer already emitted). Every
/// extension zoom ~4x that band's tile count over its uncovered footprint
/// (measured: +2 turned a 5.6k-tile approach pass into 41k), so the default is
/// ONE crisp overscale zoom; TILE57_FILLUP_DZ=0..2 overrides per bake
/// (Baker.fillup_dz). 0 never blanks — the client camera stops at the probed
/// data depth and MapLibre stretches one level past it.
pub const FILLUP_DZ: u8 = 1;

/// Absolute fill-up ceiling: extension zooms never exceed this. The fill-up
/// serves the MID-ZOOM seam where a coarse chart is the finest coverage (the
/// blank bay at z12-15); letting fine bands extend too (harbor->z17-18,
/// berthing->z19-20) quadruples the tile count per extra zoom across every
/// harbor footprint for content nobody needs — a district pack ballooned from
/// ~800k to 13M+ planned tiles. A band's NATIVE window is never clamped by this;
/// past its data the camera stops at the probed depth instead.
pub const FILLUP_CEIL: u8 = 15;

/// A band's native zoom span. Adjacent bands overlap by one zoom; best-band dedup
/// resolves the overlap to the finer band.
pub fn bandZooms(band: Band) ZoomRange {
    return switch (band) {
        .berthing => .{ .min = 16, .max = 18 },
        .harbor => .{ .min = 13, .max = 16 },
        .approach => .{ .min = 11, .max = 13 },
        .coastal => .{ .min = 9, .max = 11 },
        .general => .{ .min = 7, .max = 9 },
        .overview => .{ .min = 0, .max = 7 },
    };
}

/// The scales that a chart of S-101 can have as its smallest display scale, 1:N
/// (S-101 DCEG 2.0.0, clause 3.5.1).
const table_scales = [_]i64{
    1_000,  2_000,   3_000,   4_000,   8_000,     12_000,    22_000,     45_000,
    90_000, 180_000, 350_000, 700_000, 1_500_000, 3_500_000, 10_000_000,
};

/// The smallest scale at which a chart of 1:`cscl` shows where a wider chart has the
/// ground too, or null when it shows at each scale.
///
/// A chart of S-101 has this number, and one of S-57 has none. So it comes from the
/// table that the producer is told to use (S-65 Annex B, clause 2.2.6): the scale of
/// the chart goes to the next smaller number of the table, and the row after it is the
/// smallest scale.
pub fn smallestScale(cscl: i32) ?i64 {
    const n: i64 = if (cscl <= 0) 50_000 else cscl;
    for (table_scales[1..]) |s| if (s > n) return s;
    return null;
}

/// 1:N of a display at zoom 0 on the equator, for a pixel of 0.2645 mm on a tile of 256
/// pixels (style.scaminGateK is that of a tile of 512).
const equator_denom = 2 * 78271.516964020485 / 0.0002645;

/// 1:N of a view at `zoom`, whose px is 1/256 of a tile of that zoom, at a latitude in
/// degrees.
pub fn displayDenom(zoom: f64, lat: f64) f64 {
    return equator_denom * @max(@cos(std.math.degreesToRadians(@min(@abs(lat), 85))), 0.01) / @exp2(zoom);
}

/// The zoom of a view at 1:`denom`.
pub fn displayZoom(denom: f64, lat: f64) f64 {
    return @log2(displayDenom(0, lat) / denom);
}

/// The step after the largest scale of the table. Each chart has begun there.
pub const LAST_STEP: u8 = table_scales.len;

/// The step of a display at 1:`denom`: how many scales of the table are not larger than it.
/// The charts that show change only from one step to another, so it is the key of the
/// ownership of the ground (geometry.partition).
pub fn stepOf(denom: f64) u8 {
    // The margin is for the round trip of a scale through its zoom.
    const d = denom * (1 - 1e-9);
    var n: u8 = 0;
    for (table_scales) |s| n += @intFromBool(@as(f64, @floatFromInt(s)) >= d);
    return n;
}

/// The first step that has a chart of 1:`cscl` where a wider one has the ground too.
pub fn firstStep(cscl: i32) u8 {
    return stepOf(@floatFromInt(smallestScale(cscl) orelse return 0));
}

/// The last step whose map of the ground holds a chart of 1:`cscl` (geometry.plane.Cell.last).
/// At four times its scale a chart has no tiles of its own any more.
pub fn lastStep(cscl: i32) u8 {
    return stepOf(@as(f64, @floatFromInt(if (cscl <= 0) 50_000 else cscl)) / 4);
}

/// The scale at which a step begins, 1:N. Null for step 0, which has no smallest scale.
pub fn scaleOfStep(step: u8) ?i64 {
    return if (step == 0 or step > LAST_STEP) null else table_scales[LAST_STEP - step];
}

/// IHO S-52 PresLib e4.0.0 Part I §10.1.10.2: '"grossly enlarged" and "grossly
/// overscale" must be taken to mean that the display scale is enlarged/overscale
/// by X2 or more with respect to the compilation scale.' (Confirmed by S-52 Ed
/// 6.1.1 §3.2.3(8b): the "overscale area" symbol identifies "any part of the
/// chart display shown at two or more times the compilation scale".)
///
/// This is the SCALE-BOUNDARY pattern, distinct from the §10.1.10.1 "overscale
/// indication" readout (the HUD "X n"), which fires from 1x (any overscale) for
/// the mariner's own deliberate zoom and must NOT draw the pattern. So the gate
/// is X2, not X1 — set to 1 for the looser IMO-PS-readout threshold.
pub const OVERSCALE_FACTOR = 2;

/// The viewing group of the overscale pattern and of a chart scale boundary, in
/// the standard display (S-52 PresLib e4.0.0 Part I §10.1.10.2).
pub const OVERSCALE_VIEWING_GROUP = 21030;

/// The viewing group of the limit of a chart that is not official, in the display
/// base (S-52 PresLib e4.0.0 Part I §10.1.7).
pub const UNOFFICIAL_VIEWING_GROUP = 11060;

/// The display-scale denominator at/below which a cell of compilation scale
/// `cscl` (1:cscl) is "grossly overscale" per §10.1.10.2 — i.e. cscl /
/// OVERSCALE_FACTOR. Baked as the `oscl` gate tag: the AP(OVERSC01) hatch shows
/// while the live display denominator is finer (smaller) than this value
/// (style clause `oscl > DENOM`; resolve.osclVisible `denom <= oscl`).
///
/// Baking the halved value (rather than the raw cscl quantized UP the SCAMIN
/// ladder) keeps the gate from firing early: the zoom-derived
/// clause `oscl > K/2^zoom` flips EXACTLY at 2x and never before 1x.
/// Returns 0 when the compilation scale is unknown.
pub fn overscaleGateDenom(cscl: i32) i64 {
    if (cscl <= 0) return 0;
    return @divTrunc(cscl, OVERSCALE_FACTOR);
}

/// True when a chart of 1:`other` on the display makes a chart of 1:`cscl` the
/// one of the smaller scale, for the pattern of S-52 PresLib e4.0.0 Part I
/// §10.1.10.2. An unknown scale (0) never does.
///
/// Charts of one navigational purpose with a small difference in scale count
/// as one scale (S-52 Ed 6.1.1 §3.1.7). The clause gives no number: here the
/// difference is small below 2 times.
pub fn isFinerScale(other: i32, cscl: i32) bool {
    if (other <= 0 or other >= cscl) return false;
    return bandOf(other) != bandOf(cscl) or @as(i64, other) * 2 <= cscl;
}

test "bandOf maps compilation scale to band" {
    try std.testing.expectEqual(Band.harbor, bandOf(20_000));
    try std.testing.expectEqual(Band.approach, bandOf(50_000));
    try std.testing.expectEqual(Band.overview, bandOf(3_000_000));
    try std.testing.expectEqual(Band.approach, bandOf(0)); // unknown -> 50k default
}

test "isFinerScale leaves out an unknown scale and a small difference in one band" {
    try std.testing.expect(isFinerScale(12_000, 45_000));
    try std.testing.expect(isFinerScale(40_000, 80_000)); // one band, 2 times
    try std.testing.expect(!isFinerScale(40_000, 45_000)); // one band, near
    try std.testing.expect(isFinerScale(30_000, 45_000)); // two bands, near
    try std.testing.expect(!isFinerScale(45_000, 45_000));
    try std.testing.expect(!isFinerScale(45_000, 12_000));
    try std.testing.expect(!isFinerScale(0, 45_000));
}

test "bandZooms is finest-to-coarsest with one-zoom overlap" {
    try std.testing.expectEqual(ZoomRange{ .min = 11, .max = 13 }, bandZooms(.approach));
    try std.testing.expectEqual(ZoomRange{ .min = 9, .max = 11 }, bandZooms(.coastal));
}

/// The deepest zoom that the tiles of a chart serve: the last one of its band, or the
/// fill-up past it. FILLUP_CEIL can lie below the last zoom of the finest bands, so that
/// zoom counts too.
pub fn reach(cscl: i32) u8 {
    const last = bandZooms(bandOf(cscl)).max;
    return @max(last, @min(last + FILLUP_DZ, FILLUP_CEIL));
}

test "the smallest scale of a chart is the row of the table after its own" {
    const eq = std.testing.expectEqual;
    try eq(@as(?i64, 22_000), smallestScale(12_000));
    try eq(@as(?i64, 45_000), smallestScale(22_000));
    // A scale that the table lacks counts as the next smaller number.
    try eq(@as(?i64, 22_000), smallestScale(20_000));
    try eq(@as(?i64, 45_000), smallestScale(40_000));
    try eq(@as(?i64, 350_000), smallestScale(250_000));
    try eq(@as(?i64, 2_000), smallestScale(500));
    try eq(@as(?i64, null), smallestScale(10_000_000));
    try eq(@as(?i64, 90_000), smallestScale(0)); // unknown: 1:50,000
}

test "a chart begins at its smallest scale, and not at a zoom near it" {
    const eq = std.testing.expectEqual;
    for ([_]i32{ 500, 1_000, 5_000, 12_000, 22_000, 45_000, 90_000, 1_200_000, 3_500_000 }) |cscl| {
        const d: f64 = @floatFromInt(smallestScale(cscl).?);
        try std.testing.expect(stepOf(d) >= firstStep(cscl));
        try std.testing.expect(stepOf(d * 1.001) < firstStep(cscl));
        // The scale is the same after the way through the zoom of a view.
        for ([_]f64{ 0, 38.9, 60 }) |lat| {
            try eq(firstStep(cscl), stepOf(displayDenom(displayZoom(d, lat), lat)));
        }
        try eq(smallestScale(cscl), scaleOfStep(firstStep(cscl)));
    }
    try eq(@as(u8, 0), firstStep(10_000_000));
    try eq(@as(u8, 0), stepOf(20_000_000));
    try eq(LAST_STEP, stepOf(900));
    try eq(@as(?i64, null), scaleOfStep(0));
}
