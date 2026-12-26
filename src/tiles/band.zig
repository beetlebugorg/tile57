//! Navigational-purpose bands: the map from an S-57 cell's compilation scale to
//! the Web-Mercator zoom range it serves. Pure integer math, shared by the baker
//! (which bakes each cell over its band's zooms) and the compositor (which reads
//! the band to decide overscale fill-up), so neither owns the mapping.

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
    const std = @import("std");
    try std.testing.expectEqual(Band.harbor, bandOf(20_000));
    try std.testing.expectEqual(Band.approach, bandOf(50_000));
    try std.testing.expectEqual(Band.overview, bandOf(3_000_000));
    try std.testing.expectEqual(Band.approach, bandOf(0)); // unknown -> 50k default
}

test "isFinerScale leaves out an unknown scale and a small difference in one band" {
    const std = @import("std");
    try std.testing.expect(isFinerScale(12_000, 45_000));
    try std.testing.expect(isFinerScale(40_000, 80_000)); // one band, 2 times
    try std.testing.expect(!isFinerScale(40_000, 45_000)); // one band, near
    try std.testing.expect(isFinerScale(30_000, 45_000)); // two bands, near
    try std.testing.expect(!isFinerScale(45_000, 45_000));
    try std.testing.expect(!isFinerScale(45_000, 12_000));
    try std.testing.expect(!isFinerScale(0, 45_000));
}

test "bandZooms is finest-to-coarsest with one-zoom overlap" {
    const std = @import("std");
    try std.testing.expectEqual(ZoomRange{ .min = 11, .max = 13 }, bandZooms(.approach));
    try std.testing.expectEqual(ZoomRange{ .min = 9, .max = 11 }, bandZooms(.coastal));
}

/// The deepest zoom that the tiles of a chart serve: the last one of its band, or the
/// fill-up past it. FILLUP_CEIL can lie below the last zoom of the finest bands, so that
/// zoom counts too. `plane.Cell.reach` uses it.
pub fn reach(cscl: i32) u8 {
    const last = bandZooms(bandOf(cscl)).max;
    return @max(last, @min(last + FILLUP_DZ, FILLUP_CEIL));
}
