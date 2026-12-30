//! A live source chart. Keep the geometry for the lifetime of the chart.
//! Replace the depiction as a unit when the inputs of the rules change.
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: MIT

const std = @import("std");
const s57 = @import("s57");
const s101 = @import("s101");
const scene = @import("scene");
const portray = @import("portray");
const render = @import("render");
const cache = @import("cache.zig");
const frame = @import("frame.zig");
const Allocator = std.mem.Allocator;
const Str = []const u8;
const Settings = render.resolve.Settings;
const Context = portray.Context;
const Streams = []const ?Str;

const Pass = struct {
    streams: Streams,
    parsed: scene.ParsedFeatures,
    cuts: scene.shared_edges.Cuts,
    lights: scene.LightReach,
};

pub const Source = struct {
    revision: ?cache.Revision = null,
    status: cache.Status = .disabled,
    adapted: []const s101.adapter.Adapted,
    ranks: scene.PointRanks,
    geometry: scene.LazyGeometry,
    ranks_pending: bool = false,
    languages: []const Str,
    frames: frame.Frames(Context, Pass) = .{},

    pub fn deinit(self: *Source, a: Allocator) void {
        self.frames.deinit(a);
        self.geometry.deinit();
        self.ranks.deinit(a);
    }

    const Input = struct {
        scratch: Allocator,
        cell: *s57.Cell,
        adapted: []const s101.adapter.Adapted,
        geo: scene.GeoParts,
        ranks: *const scene.PointRanks,
    };

    fn run(src: Input, a: Allocator, ctx: Context) !Pass {
        // One context. There is no table of alternate outcomes to bake.
        const streams = try portray.portrayCellStrict(a, src.cell, src.adapted, ctx);
        const parsed = try scene.buildParsed(a, src.cell, streams, null, null, null, &.{}, null);
        return .{
            .streams = streams,
            .lights = scene.collectLightReach(src.cell, streams),
            .parsed = parsed,
            .cuts = try scene.shared_edges.buildWithScratch(a, src.scratch, src.cell, .{ .base = streams, .geo = src.geo, .ranks = src.ranks, .prepared = parsed }),
        };
    }

    pub fn inputs(self: *const Source, a: Allocator, settings: *const Settings) !Context {
        const pref = settings.preferred_language;
        if (std.mem.indexOfScalar(u8, pref, 0) != null) return error.InvalidView;
        const language = try s101.adapter.languageFor(a, self.languages, pref);
        return frame.context(Context, settings, language);
    }

    pub fn prepare(self: *Source, a: Allocator, cell: *s57.Cell, geo: scene.GeoParts, ctx: Context) !void {
        // Charts outside the view often need only their coverage. Publish
        // both references before the first use of projected geometry.
        if (self.ranks_pending) {
            self.ranks = try scene.buildPointRanks(a, a, cell);
            self.geometry.ranks = self.ranks;
            self.ranks_pending = false;
        }
        const input = Input{ .scratch = a, .cell = cell, .adapted = self.adapted, .geo = geo, .ranks = &self.ranks };
        _ = try self.frames.prepare(a, ctx, input, run);
    }

    pub fn current(self: *const Source) *const Pass {
        return &self.frames.current.?.data;
    }
};

/// The caller provides one stable allocator for the chart and one for
/// scratch work. No slice of file bytes is kept after source.open.
pub fn load(cb: anytype, a: Allocator, tmp: Allocator, loaded: s101.source.Opened, status: cache.Status, revision: ?cache.Revision, saved: ?scene.PointRanks) !void {
    try frame.requireCurrent(loaded.report);
    const cell = &cb.cell;
    if (saved == null) cell.unfold(scene.bake_enc.NEAR_MERIDIAN);
    const ad = loaded.adapted orelse try s101.adapter.adaptCell(a, cell);
    for (ad) |row| if (row.feature_index >= cell.features.len) return error.PortrayalFailed;
    // A cache may be exported before the first frame. Keep ranks eager
    // when there is a cache revision, including a miss or a stale entry.
    const pending = saved == null and revision == null;
    var ranks = if (pending) scene.PointRanks.empty else saved orelse try scene.buildPointRanks(tmp, tmp, cell);
    errdefer if (saved == null) ranks.deinit(tmp);
    const g = try scene.LazyGeometry.init(a, tmp, cell, ranks);
    const state = try a.create(Source);
    state.* = .{
        .revision = revision,
        .status = status,
        .adapted = ad,
        .ranks = ranks,
        .geometry = g,
        .ranks_pending = pending,
        .languages = try s101.adapter.languages(a, ad),
    };
    cb.geo = g.parts;
    cb.geo_world = g.world;
    cb.feat_bbox = g.bounds;
    cb.coverage = g.coverage;
    cb.live = state;
}
