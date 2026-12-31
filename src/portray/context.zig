//! The settings of the mariner that the rules of S-101 read.

const std = @import("std");

/// S-101 context parameters for a portrayal pass. The defaults are the ones
/// of the S-101 Portrayal Catalogue, and the start values of the mariner
/// (style/mariner.zig) are the same. The tile path
/// uses `bake`, which is fixed, and defers mariner choices to swappable props.
/// A native render passes the mariner's REAL settings here — the rules then evaluate the
/// actual safety contour, boundary style, and point-symbol style, with no
/// prop-swap machinery.
pub const Context = struct {
    plain_boundaries: bool = true, // S-52 §8.6.1 boundary symbolization
    simplified_symbols: bool = false, // S-52 §11.2.2 point-symbol style
    radar_overlay: bool = false,
    four_shades: bool = false,
    full_light_lines: bool = false,
    ignore_scale_minimum: bool = false,
    shallow_water_dangers: bool = true,
    safety_contour: f64 = 30,
    safety_depth: f64 = 30,
    shallow_contour: f64 = 2,
    deep_contour: f64 = 30,
    safety_height: f64 = 20,
    /// ISO 639-2 code the rules match featureName.language against. The
    /// catalogue's GetFeatureName returns the entry whose language equals this
    /// and falls back to the nameUsage 1 entry when none does.
    /// `portrayCellWith` and `portray.cellFeatures` take the code of a mariner:
    /// they map it to the language of the chart (adapter.chartLanguage).
    preferred_language: [:0]const u8 = "eng",
    /// Give DEPARE03 the features on each edge of a depth area, so that it adds
    /// the safety contour of this context to the stream. The bake turns it
    /// off: its safety contour is fixed, and the tiles keep the edges for
    /// each safety contour (s57.safety).
    shared_edges: bool = true,

    /// The context of the tiles. The runs of a danger for the other settings
    /// (dangerRuns) and the style depend on these values.
    /// The rules use the radar setting only for the display plane, so the
    /// tiles get the plane of each mark with the radar on, and a renderer
    /// orders the marks by it only with a radar picture (render.paint.key).
    pub const bake: Context = .{ .plain_boundaries = false, .four_shades = true, .safety_height = 0, .radar_overlay = true, .shallow_water_dangers = false, .safety_contour = 30, .safety_depth = 30, .shared_edges = false };

    /// This context with the fields of `change`, such as
    /// `Context.bake.with(.{ .plain_boundaries = true })`. Each pass of the
    /// tiles starts from `bake`, because `.{ ... }` starts from the values of
    /// the mariner.
    pub fn with(self: Context, change: anytype) Context {
        var c = self;
        inline for (comptime std.meta.fieldNames(@TypeOf(change))) |name| @field(c, name) = @field(change, name);
        return c;
    }

    pub fn toC(self: Context) CContext {
        return .{
            .plain_boundaries = @intFromBool(self.plain_boundaries),
            .simplified_symbols = @intFromBool(self.simplified_symbols),
            .radar_overlay = @intFromBool(self.radar_overlay),
            .four_shades = @intFromBool(self.four_shades),
            .full_light_lines = @intFromBool(self.full_light_lines),
            .ignore_scale_minimum = @intFromBool(self.ignore_scale_minimum),
            .shallow_water_dangers = @intFromBool(self.shallow_water_dangers),
            .safety_contour = self.safety_contour,
            .safety_depth = self.safety_depth,
            .shallow_contour = self.shallow_contour,
            .deep_contour = self.deep_contour,
            .safety_height = self.safety_height,
            .preferred_language = self.preferred_language.ptr,
        };
    }
};

// Mirror of lua_shim.c's tg_portray_ctx (keep field order/types in sync).
pub const CContext = extern struct {
    plain_boundaries: c_int,
    simplified_symbols: c_int,
    radar_overlay: c_int,
    four_shades: c_int,
    full_light_lines: c_int,
    ignore_scale_minimum: c_int,
    shallow_water_dangers: c_int,
    safety_contour: f64,
    safety_depth: f64,
    shallow_contour: f64,
    deep_contour: f64,
    safety_height: f64,
    preferred_language: [*:0]const u8,
};
