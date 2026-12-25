//! GpuSurface: the Surface implementation that emits DRAW-READY BUFFERS — the
//! fourth output alongside pixel (raster/PDF), ascii and vector (callbacks).
//!
//!   Surface calls ─► resolver (token->RGB @ palette, display gates @ zoom)
//!                ─► op buffer ─► endScene: sort by paint order, tessellate,
//!                                pack ─► {vertices, indices, ranges}
//!
//! WHY THIS EXISTS. A GPU host must batch by pipeline, which destroys the order
//! the engine emitted in, so it has to rebuild paint order itself. Handing it
//! only the callback stream meant every host also grew: a tessellator, a vertex
//! packer, a copy of the class taxonomy, and a copy of the S-52 ordering rule.
//! That is a scene — a second one, drifting from this one.
//!
//! So the engine hands over geometry that is already triangulated, already in
//! paint order, and already split into ranges a host can draw one pipeline at a
//! time. The host uploads and draws. It owns no scene and knows no S-52.
//!
//! WHAT THE HOST STILL OWNS: the camera, the shaders, and the decision of what
//! to do with `local` offsets and `scamin` — those are per-frame, and baking
//! them here would force a rebuild on every zoom.

const std = @import("std");
const Allocator = std.mem.Allocator;
const rs = @import("surface.zig");
const resolve = @import("resolve.zig");
const seethrough = @import("seethrough.zig");
const tess = @import("tess.zig");
const sym = @import("symbols.zig");
const figure = @import("figure.zig");
const sndfrm = @import("sndfrm.zig");
const cv = @import("canvas.zig");
const paint = @import("paint.zig");
const fontmod = @import("font.zig");
const dc = @import("declutter.zig");
const tband = @import("tiles").band;
const tile = @import("tiles").tile;
const numcast = @import("tiles").numcast;

/// What a range draws — the host picks a pipeline from this, nothing more. It is
/// NOT a paint-order key: ordering is `paint_key` and only `paint_key`. Shared
/// with every other surface so the four outputs cannot disagree about classes.
pub const Kind = paint.Layer;

/// One vertex. `x,y` is world position (web-mercator, [0,1], y down) and is what
/// the camera transforms. `ox,oy` is an offset in REFERENCE PIXELS the host adds
/// in screen space after projection — zero for area interiors, ±half-width for
/// line edges, and the glyph/symbol outline for marks. Keeping the two separate
/// is what lets a symbol stay a constant size on screen while its anchor moves
/// with the chart, without re-tessellating on zoom.
pub const Vertex = extern struct {
    x: f32,
    y: f32,
    ox: f32,
    oy: f32,
    /// SCAMIN 1:N denominator, 0 = always visible. The host drops the vertex
    /// when its display scale is finer; it is per-vertex so a host can gate in
    /// the shader rather than rebuilding the scene per zoom.
    scamin: f32,
    /// S-52 display category (0 base, 1 standard, 2 other) — the host's category
    /// switches gate on it live, again to avoid a rebuild.
    disp_cat: u8,
    /// Non-zero when the mark is chart-relative (ORIENT symbols, linestyle
    /// bricks): a rotated view must turn it. Zero means screen-upright.
    map_align: u8,
    _pad: [2]u8 = .{ 0, 0 },
    /// Straight-alpha RGBA, resolved for the scene's palette. Per-VERTEX (not
    /// per-range) so a host can draw contiguous ranges of DIFFERENT colours in
    /// one call — at coastal zooms the per-range uniform+draw churn measured
    /// as the frame-rate cap on a phone. Range.color remains as advisory
    /// metadata.
    color: [4]u8 = .{ 0, 0, 0, 255 },
    /// Paint-order depth in (0,1): LATER paint = SMALLER value (closer).
    /// Assigned per RANGE by build/assemble after the paint sort. A host draws
    /// OPAQUE ranges front-to-back with depth test LESS + write (hidden
    /// fragments never shade), then blended content in paint order with test
    /// LESS, no write — under-an-opaque is culled, everything else blends
    /// exactly as painter's order did. 0 (the default) always passes.
    depth: f32 = 0,
};

/// One textured-quad vertex — a symbol sprite or an SDF glyph. `x,y` is the
/// WORLD anchor (like `Vertex`, camera-transformed); `ox,oy` the corner offset
/// in reference px, already rotated; `u,v` the atlas UV. Six per quad (two
/// triangles), non-indexed. The two channels stay split for the same reason as
/// `Vertex`: the anchor rides the chart while the artwork holds a fixed screen
/// size under zoom.
pub const Quad = extern struct {
    x: f32,
    y: f32,
    ox: f32,
    oy: f32,
    u: f32,
    v: f32,
    /// Straight-alpha RGBA. A sprite ignores it (the artwork is coloured); an
    /// SDF glyph is tinted by it.
    color: [4]u8,
    /// SDF sharpen weight: 0 for a sprite, >0 emboldens an SDF glyph.
    weight: f32 = 0,
    scamin: f32 = 0,
    disp_cat: u8 = 1,
    /// Non-zero when the mark is chart-relative (a rotated view turns it).
    map_align: u8 = 0,
    /// Non-zero when this quad rides a run that must stay upright: the host
    /// shader flips it 180° about the anchor when the run, once the view rotation
    /// is added, would read into the left half-plane (a depth-contour value that
    /// follows a right-to-left contour). 0 for every other quad.
    flip: u8 = 0,
    /// The run's own angle quantized to a full turn over 0..255 (`tangent_q /
    /// 256 * 2π`), so the flip shader recovers cos/sin(tangent) with no rebuild.
    /// Meaningful only when `flip` is set; 0 otherwise.
    tangent_q: u8 = 0,
    /// Paint-order depth, same contract as Vertex.depth: quads are NOT all
    /// top-band content (linestyle bricks ride LOW bands under area fills) —
    /// without this they float above every fill in a depth-tested pass.
    depth: f32 = 0,
};

/// `Range.pattern` when the range is not an area-fill pattern — which is every
/// range except the `pattern` ones.
pub const NO_PATTERN: u32 = std.math.maxInt(u32);

/// Where each symbol's cell sits in the sprite atlas the host uploads. Built
/// from the SAME sprite.json the host loads, so the UVs match its texture. The
/// GPU-scene path looks a cell up by name and emits a quad over it.
pub const SpriteAtlas = struct {
    width: u32,
    height: u32,
    /// Atlas px per mm the cells were rasterized at. The builder states it
    /// (sprite.mlnPpm). It is not px_per_mm x ratio, because the sheet is baked
    /// at the drawn scale.
    /// A sprite quad is sized from its CELL — cell px × (draw scale / ppm) — not
    /// re-derived from the vector outline, so the on-screen artwork is exactly the
    /// rasterized cell (stroke and all), and every glyph of a multi-part mark (a
    /// sounding's digits) sits on the pivot the cell was centred on.
    ppm: f32 = 8,
    /// name -> cell rect in atlas px. Keys are owned by whoever built the map.
    cells: std.StringHashMapUnmanaged(Cell) = .empty,

    pub const Cell = struct { x: f32, y: f32, w: f32, h: f32 };

    pub fn get(self: *const SpriteAtlas, name: []const u8) ?Cell {
        return self.cells.get(name);
    }
    /// The UV rect (u0,v0,u1,v1) for a cell, normalized by the atlas size.
    pub fn uv(self: *const SpriteAtlas, c: Cell) [4]f32 {
        const w: f32 = @floatFromInt(self.width);
        const h: f32 = @floatFromInt(self.height);
        return .{ c.x / w, c.y / h, (c.x + c.w) / w, (c.y + c.h) / h };
    }
};

/// SDF label-glyph placement, mirroring the sprite module's `glyph.Atlas` in a
/// pure type: that module links libc (stb), and the render module must not, so
/// the impure side (Chart) copies its glyph map into this. `off`/`advance`/`w`/`h`
/// are EM units relative to the pen; `u,v` are atlas UVs.
pub const GlyphAtlas = struct {
    em_px: f32 = 32,
    glyphs: std.AutoHashMapUnmanaged(u21, Info) = .empty,

    pub const Info = extern struct {
        u0: f32,
        v0: f32,
        u1: f32,
        v1: f32,
        off_x: f32,
        off_y: f32,
        w: f32,
        h: f32,
        advance: f32,
    };

    pub fn get(self: *const GlyphAtlas, cp: u21) ?Info {
        return self.glyphs.get(cp);
    }
};

/// One S-101 area-fill pattern cell, rasterized RGBA8 at this scene's screen
/// density. The host uploads it as a texture; `w`/`h` are its size in DEVICE PX,
/// which is also its on-screen tiling period, so no separate period is carried.
pub const PatternCell = struct {
    w: u32,
    h: u32,
    /// `w * h * 4` bytes, row-major. Arena-owned, like the rest of the scene.
    rgba: []const u8,
};

/// Which buffer + primitive a range draws from. Fills, lines and pattern
/// interiors are indexed triangles; symbols, soundings and text are textured
/// quads (sprite atlas / SDF glyph atlas) — because a symbol is antialiased
/// artwork and a label stays crisp as an SDF, neither of which a flat triangle
/// gives. One range array holds BOTH, in paint order, so the host walks it once.
pub const Prim = enum(u8) {
    /// `first`/`count` index `Scene.indices`; draw indexed against `vertices`.
    triangles = 0,
    /// `first`/`count` are the first vertex and vertex count in `Scene.quads`
    /// (6 per quad, non-indexed). `atlas` says which texture to sample.
    quads = 1,
};

/// Which texture a `quads` range samples.
pub const AtlasId = enum(u8) {
    none = 0,
    sprite = 1, // the S-101 symbol atlas
    glyph = 2, // the SDF label-glyph atlas (regular face)
    glyph_bold = 3, // the bold SDF label-glyph atlas (place-name tier)
    glyph_italic = 4, // the italic SDF label-glyph atlas (hydrography tier)
};

/// A shaped-but-not-yet-decluttered label. VIEW-INDEPENDENT: its renderable
/// geometry is in absolute world (SDF glyph `quads`, or `verts`/`indices` when
/// the SDF atlas is missing — one is empty), and its collision box is stored in
/// LOCAL px relative to the world anchor. That lets tile57 cache a tile's
/// candidates once and, every frame, box them at the live view zoom
/// (anchor*256*2^zoom + local box) and run the pool — no re-shaping on a pan.
pub const LabelCandidate = struct {
    quads: []const Quad = &.{},
    verts: []const Vertex = &.{},
    indices: []const u32 = &.{},
    ax: f32, // world anchor
    ay: f32,
    /// How far the rule puts the text below the anchor, in mm (declutter.Line).
    dy_mm: f32 = 0,
    /// The column of the text at its anchor (declutter.column).
    column: u64 = 0,
    bx0: f32, // collision box, local px relative to the anchor
    by0: f32,
    bx1: f32,
    by1: f32,
    scamin: f32,
    disp_cat: u8,
    color: [4]u8, // range tint for the outline (triangle) fallback; SDF bakes its own
    group: i64,
    paint_key: u32,
    cls: []const u8, // for the repeat rule
    text: []const u8,
    atlas: AtlasId = .glyph, // which glyph atlas the SDF quads sample (regular/bold/italic)
    /// A depth-contour value's carrier length in WORLD units: the label is
    /// dropped when `len × 256·2^zoom` falls below LEGIBLE_PX at the view zoom
    /// (assembleLabels), so a memoized contour re-gates itself as the mariner
    /// zooms. 0 for an ordinary label (which always places).
    gate_world_len: f32 = 0,
    /// A fill-down symbol sprite (dc.Pool.addSymbol): pooled against symbols
    /// only, ranked by `sym_priority` (the feature's S-52 display priority).
    is_symbol: bool = false,
    sym_priority: u8 = 0,
};

/// A contour value shorter than this on screen (px) is illegible, so it is
/// dropped before the pool ranks it — the same gate the vector path applies.
const LEGIBLE_PX: f64 = 10;

/// Rotate a corner offset about the anchor-local origin: `(cs, sn)` are
/// cos/sin of the run angle. cs=1, sn=0 is the identity (an unrotated run).
fn rot2(x: f32, y: f32, cs: f32, sn: f32) [2]f32 {
    return .{ x * cs - y * sn, x * sn + y * cs };
}

/// A contiguous slice of one buffer that draws with one pipeline. Ranges come
/// out sorted by `paint_key`; draw them in order and the chart is correct.
pub const Range = extern struct {
    /// Into `Scene.indices` when `prim == .triangles`, else into `Scene.quads`.
    first: u32,
    /// Index or vertex count, per `prim`.
    count: u32,
    /// The engine's paint-order key. Ranges are already sorted by it; it is
    /// exposed so a host batching ACROSS scenes (tiles) can interleave them.
    /// Opaque — compare, never decode.
    paint_key: u32,
    /// Index into `Scene.patterns`, or `NO_PATTERN`. Set only on `pattern`
    /// ranges; see the tiling contract on `fillPattern`.
    pattern: u32,
    /// Resolved RGBA for the palette this scene was built with. On a sprite quad
    /// range the artwork carries its own colour, so this is ignored; on an SDF
    /// text range it tints the glyph.
    color: [4]u8,
    kind: Kind,
    prim: Prim,
    atlas: AtlasId,
    /// Bit 0: OPAQUE — a pattern-less triangle range whose every colour has
    /// alpha 255. Such ranges are eligible for a host's front-to-back
    /// depth-tested pass; everything else must blend in paint order.
    flags: u8 = 0,
};

/// A finished scene. Everything borrows the arena passed to `endScene` and dies
/// with it.
pub const Scene = struct {
    vertices: []const Vertex,
    indices: []const u32,
    /// Textured-quad vertices for symbol/sounding/text ranges (`prim == .quads`).
    quads: []const Quad,
    ranges: []const Range,
    /// Cells referenced by `Range.pattern`. Deduplicated: a chart full of one
    /// pattern uploads one texture, not one per feature.
    patterns: []const PatternCell,
};

/// The per-draw uniform block the reference shaders read, byte for byte.
///
/// The engine never fills this in — every field is per-frame host state (camera,
/// live gates, pattern phase), and baking it into a scene would force a rebuild
/// on every zoom. It is declared HERE because the layout is not the host's to
/// choose: it is the other half of the vertex contract above, and a host that
/// lays it out differently gets silently wrong shading rather than an error.
/// Three backends each kept their own copy of it until they disagreed about
/// what `color` meant.
///
/// std140 and C both put `color` at 96 and the block at 128 bytes; the layout
/// test at the bottom of this file pins that.
pub const Uniforms = extern struct {
    /// Column-major world -> clip. The engine emits world [0,1] web-mercator.
    mvp: [16]f32,
    /// Reference-px -> clip-space delta, for the constant-screen-size channel
    /// (`Vertex.ox/oy`, `Quad.ox/oy`).
    px_to_clip: [2]f32,
    /// Multiplies that same channel: display density x the mariner's symbol size.
    size_scale: f32,
    /// The view's S-52 display-scale denominator (the N in 1:N), tested against
    /// `Vertex.scamin` / `Quad.scamin` to cull over-scale marks.
    current_scale: f32,
    /// Bit per `disp_cat`: 0 clears that category for this draw.
    cat_mask: u32,
    /// Camera centre world-x. Each vertex wraps to the world instance (x, x±1)
    /// nearest this, which is what makes the antimeridian seamless.
    wrap_x: f32 = 0.5,
    rot_sin: f32 = 0,
    rot_cos: f32 = 1,
    /// SDF halo background — the active palette's NODATA, set per SDF range so a
    /// night scheme does not glare. Read ONLY by the SDF fragment stage; the
    /// flat-colour and pattern pipelines take their colour per vertex.
    color: [4]f32 = .{ 0, 0, 0, 1 },
    /// Pattern phase: framebuffer px of the scene's phase origin. World-fixed
    /// between rebuilds, so a pattern does not swim under a pan.
    anchor_px: [2]f32 = .{ 0, 0 },
    /// Pattern cell period in framebuffer px (`PatternCell.w/h` x density).
    cell_px: [2]f32 = .{ 1, 1 },
};

// ---- the C view of a scene (mirrors tile57_gpu_* in include/tile57.h) -------
//
// These live here, not in capi.zig, so the layout assertions below run: capi.zig
// links libc and is deliberately outside the pure-Zig test build (lib_root.zig),
// where a test would compile nowhere and report green.

/// `PatternCell` flattened for C: a Zig slice is not POD across the seam.
pub const CPattern = extern struct {
    w: u32,
    h: u32,
    rgba: [*]const u8,
    rgba_len: usize,
};

/// `Scene` flattened for C. Every pointer is BORROWED and dies with `owner`,
/// which is the arena handle and opaque to the caller.
pub const CScene = extern struct {
    vertices: ?[*]const Vertex = null,
    vertex_count: usize = 0,
    indices: ?[*]const u32 = null,
    index_count: usize = 0,
    quads: ?[*]const Quad = null,
    quad_count: usize = 0,
    ranges: ?[*]const Range = null,
    range_count: usize = 0,
    patterns: ?[*]const CPattern = null,
    pattern_count: usize = 0,
    owner: ?*anyopaque = null,
};

/// A buffered draw call, held until endScene can order the whole scene. Geometry
/// is kept as the caller's rings (arena-owned) and only tessellated once the
/// order is known, so a call that turns out to be invisible costs no triangles.
const Op = struct {
    paint_key: u32,
    seq: usize,
    kind: Kind,
    color: [4]u8,
    scamin: f32,
    disp_cat: u8,
    map_align: u8,
    /// Carried onto every quad this op emits: a flippable tangent run (a contour
    /// value) sets both; everything else leaves them 0. See Quad.flip/tangent_q.
    flip: u8 = 0,
    tangent_q: u8 = 0,
    pattern: u32 = NO_PATTERN,
    // The tile->world transform AT THE TIME THIS OP WAS BUFFERED. Geometry is
    // kept tile-local and converted in `build`, but a whole-view scene walks many
    // tiles into one surface, so `self.tile_*` has moved on by build time — the op
    // must carry its own tile origin or every tile collapses onto the last one.
    tox: f64 = 0,
    toy: f64 = 0,
    tscale: f64 = 1,
    geom: Geom,
};

const Geom = union(enum) {
    /// World-space rings, tessellated under `rule`.
    fill: struct { rings: []const []const rs.TilePoint, rule: tess.Rule },
    /// World-space polylines expanded to quads `half_w` reference px either side.
    stroke: struct { lines: []const []const rs.TilePoint, half_w: f32 },
    /// A symbol: world anchor plus local outline rings in reference px. Only the
    /// FALLBACK for a symbol the sprite atlas is missing; the atlas path is
    /// `.sprite`.
    mark: struct { anchor: rs.TilePoint, rings: []const []const [2]f32, rule: tess.Rule },
    /// Textured quads at a world anchor: sprite symbols/soundings and SDF glyphs.
    /// Each quad's corners are local reference px (already rotated). One op is one
    /// draw (a symbol = 1 quad, a sounding or label = several).
    sprite: struct { anchor: rs.TilePoint, quads: []const SpriteQuad, atlas: AtlasId, weight: f32 = 0 },
};

/// One textured quad, anchor-local: four corners in reference px and their atlas
/// UVs, wound 0,1,2,0,2,3.
const SpriteQuad = struct { corners: [4][2]f32, uv: [4][2]f32 };

/// The stretch of a tile in a view: tile.viewTilePx goes from 512 to 1024 px, and
/// one scene of a tile serves all of it, so this is the middle.
pub const VIEW_STRETCH: f64 = 2 * @sqrt(2.0);

pub const GpuSurface = struct {
    a: Allocator,
    colors: *const resolve.Colors,
    palette: resolve.PaletteId,
    settings: *const resolve.Settings,
    zoom: f64,
    /// Tile extent -> world [0,1]: the engine hands geometry in tile units and a
    /// GPU host wants world space, so fold the tile origin in here rather than
    /// making every host redo it.
    tile_scale: f64 = 1.0,
    tile_ox: f64 = 0,
    tile_oy: f64 = 0,
    /// How many times wider than 256 px a view draws the tile. The lengths along a
    /// line, and the space between labels, are true at this width.
    stretch: f64 = 1,
    /// The scale of that width at the middle of the tile (setTile).
    middle: resolve.Scale = .all,
    /// The finest scale at which a view can use the tile: half a zoom for the tile,
    /// and half a zoom while a host keeps the scene. The objects past it stay out.
    /// The host hides the others by the `scamin` of each vertex.
    finest: resolve.Scale = .all,

    ops: std.ArrayList(Op) = .empty,
    cur: rs.FeatureMeta = .{},
    store: ?sym.SymbolStore = null,
    /// The atlases the host will upload. When `sprites` has a symbol's cell it
    /// draws as a quad; without it, the outline-triangle fallback keeps the mark
    /// visible. `glyphs` is required for SDF text (no atlas -> no labels).
    sprites: ?*const SpriteAtlas = null,
    glyphs: ?*const GlyphAtlas = null,
    /// Per-face SDF atlases for the tier (host-uploaded, tile57_bake_glyph_sdf_face):
    /// bold place names and italic hydrography sample their own atlas for true
    /// bold/italic shapes. Null falls back to the regular `glyphs` atlas.
    glyphs_bold: ?*const GlyphAtlas = null,
    glyphs_italic: ?*const GlyphAtlas = null,
    quads: std.ArrayList(Quad) = .empty,
    tessellator: tess.Tessellator,
    /// Pattern cells in first-use order, and the name->index map that dedupes
    /// them. One density per scene, so the name alone is the key.
    patterns: std.ArrayList(PatternCell) = .empty,
    pattern_ix: std.StringHashMapUnmanaged(u32) = .empty,
    fnt: ?fontmod.Font = null,
    fnt_bold: ?fontmod.Font = null,
    fnt_italic: ?fontmod.Font = null,
    /// Labels are NOT decluttered here — `build` emits geometry only. Each label
    /// is shaped into a view-INDEPENDENT candidate (its glyph quads in absolute
    /// world + a local-px box); the whole view's candidates are cached per tile
    /// and decluttered together per frame (see `assembleLabels`), so a name never
    /// repeats across a seam and shaping never re-runs on a pan.
    candidates: std.ArrayList(LabelCandidate) = .empty,
    // Keyed by (face_idx << 16 | gid): glyph ids are per-face (outline fallback).
    glyph_cache: std.AutoHashMapUnmanaged(u32, []const []const cv.Point) = .empty,
    /// The current tile's EFFECTIVE safety contour (mariner's value snapped to
    /// the tile's ladder — see Surface.set_contour_ladder). Drives live water
    /// shading, the danger-symbol swap, and the bold safety-contour line.
    eff_safety: ?f64 = null,
    /// The light figures of the scene: a view gets one from more than one tile.
    figures: figure.Seen = .{},

    const vtable = rs.Surface.VTable{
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
        .size_scale = sizeScale,
        .set_contour_ladder = setContourLadder,
        .draw_contour_label = drawContourLabel,
        .shallow_pattern = shallowPattern,
        .draw_figure = drawFigure,
        .wants_far = wantsFar,
        .draw_depth_text = drawDepthText,
    };

    fn wantsFar(ctx: *anyopaque) bool {
        return sp(ctx).settings.ignore_scamin;
    }

    fn setContourLadder(ctx: *anyopaque, ladder: []const f64) void {
        const self = sp(ctx);
        self.eff_safety = rs.Surface.effectiveSafety(self.settings.safety_contour, ladder);
    }

    /// Settings with the SNAPPED safety contour — what live shading resolves
    /// against, so the split always coincides with a contour that exists.
    fn effSettings(self: *GpuSurface) resolve.Settings {
        var m = self.settings.*;
        if (self.eff_safety) |v| m.safety_contour = v;
        return m;
    }

    pub fn init(a: Allocator, colors: *const resolve.Colors, palette: resolve.PaletteId, settings: *const resolve.Settings, zoom: f64) !GpuSurface {
        return .{
            .a = a,
            .colors = colors,
            .palette = palette,
            .settings = settings,
            .zoom = zoom,
            .tessellator = try tess.Tessellator.init(a),
            .fnt = fontmod.Font.init(fontmod.notosans) catch null,
            .fnt_bold = fontmod.Font.init(fontmod.notosans_bold) catch null,
            .fnt_italic = fontmod.Font.init(fontmod.notosans_italic) catch null,
        };
    }

    pub fn deinit(self: *GpuSurface) void {
        self.tessellator.deinit();
        self.ops.deinit(self.a);
        self.quads.deinit(self.a);
        self.patterns.deinit(self.a);
        self.pattern_ix.deinit(self.a);
        self.candidates.deinit(self.a);
        self.glyph_cache.deinit(self.a);
    }

    pub fn asSurface(self: *GpuSurface) rs.Surface {
        return .{ .ptr = self, .vtable = &vtable };
    }

    /// Place the NEXT tile's geometry. A view walks many tiles into ONE scene, so
    /// paint order, range packing and above all the label pool span the whole
    /// view — a per-tile pool would let a name collide with itself across a seam.
    pub fn setTile(self: *GpuSurface, z: u8, x: u32, y: u32) void {
        const b = tile.tileBoundsLonLat(z, x, y);
        const zoom = @as(f64, @floatFromInt(z)) + @log2(self.stretch);
        self.middle = .at(zoom, (b[1] + b[3]) / 2);
        self.finest = .at(zoom + 1, @max(@abs(b[1]), @abs(b[3])));
        const n = std.math.exp2(@as(f64, @floatFromInt(z)));
        self.tile_scale = 1.0 / (n * @as(f64, @floatFromInt(tile.EXTENT)));
        self.tile_ox = @as(f64, @floatFromInt(x)) / n;
        self.tile_oy = @as(f64, @floatFromInt(y)) / n;
    }

    fn sp(ctx: *anyopaque) *GpuSurface {
        return @ptrCast(@alignCast(ctx));
    }

    fn worldOf(self: *const GpuSurface, p: rs.TilePoint) [2]f32 {
        return .{
            @floatCast(self.tile_ox + @as(f64, @floatFromInt(p.x)) * self.tile_scale),
            @floatCast(self.tile_oy + @as(f64, @floatFromInt(p.y)) * self.tile_scale),
        };
    }

    /// The device scale local offsets are sized in. Like the vector surface, this
    /// path hands the HOST reference-px sizes and does not draw them itself, so
    /// unless it is told the density it emits marks in units the host does not
    /// draw in. Both factors default to 1.0.
    fn refDev(self: *const GpuSurface) f64 {
        return self.settings.size_scale * self.settings.device_scale;
    }

    /// refDev with the mariner's extra SOUNDING multiplier folded in — sizes each
    /// digit AND its pivot-baked spacing together, so a 3-digit sounding grows
    /// without colliding with itself (mariner.sounding_size_scale, 1.0 = none).
    fn soundingDev(self: *const GpuSurface) f64 {
        return self.refDev() * self.settings.sounding_size_scale;
    }

    /// refDev with the mariner's extra TEXT multiplier — the one scale that sizes
    /// a label AND its collision box, so enlarged labels still declutter
    /// correctly (mariner.text_size_scale, 1.0 = none).
    fn textDev(self: *const GpuSurface) f64 {
        return self.refDev() * self.settings.text_size_scale;
    }

    /// Surface contract: this surface's display scale, so the engine walks
    /// complex-linestyle periods display-scaled and a HiDPI host gets both wider
    /// spacing and bigger bricks.
    fn sizeScale(ctx: *anyopaque) f64 {
        const self = sp(ctx);
        return self.refDev() / self.stretch;
    }

    fn rgba(self: *const GpuSurface, token: rs.ColorToken) [4]u8 {
        const split = rs.fillToken(token);
        // Unmapped tokens paint magenta, same as the other surfaces — visible,
        // never silent.
        const c = self.colors.get(self.palette, split.name) orelse resolve.Rgb{ .r = 255, .g = 0, .b = 255 };
        return .{ c.r, c.g, c.b, split.alpha };
    }

    fn push(self: *GpuSurface, kind: Kind, color: [4]u8, geom: Geom) !void {
        try self.pushPattern(kind, color, NO_PATTERN, geom);
    }

    fn pushPattern(self: *GpuSurface, kind: Kind, color: [4]u8, pattern: u32, geom: Geom) !void {
        try self.ops.append(self.a, .{
            .paint_key = paint.key(kind, self.cur.display_priority, self.cur.display_plane, self.settings.imageBeneath()),
            .seq = self.ops.items.len,
            .kind = kind,
            .color = color,
            .scamin = if (resolve.scaleLimit(&self.cur, self.settings)) |s| @floatFromInt(s) else 0,
            .disp_cat = @intCast(std.math.clamp(self.cur.display_category, 0, 2)),
            .map_align = 0,
            .pattern = pattern,
            .tox = self.tile_ox,
            .toy = self.tile_oy,
            .tscale = self.tile_scale,
            .geom = geom,
        });
    }

    /// tile-local point -> world [0,1] using an OP's captured tile transform (not
    /// the surface's current one, which has moved on to a later tile).
    fn opWorld(op: Op, p: rs.TilePoint) [2]f32 {
        return .{
            @floatCast(op.tox + @as(f64, @floatFromInt(p.x)) * op.tscale),
            @floatCast(op.toy + @as(f64, @floatFromInt(p.y)) * op.tscale),
        };
    }

    // ---- Surface impl -------------------------------------------------------

    fn beginScene(_: *anyopaque, _: u8) rs.Error!void {}

    fn beginFeature(ctx: *anyopaque, meta: *const rs.FeatureMeta) rs.Error!void {
        sp(ctx).cur = resolve.liveMeta(meta, sp(ctx).settings);
    }

    fn endFeature(_: *anyopaque) rs.Error!void {}

    fn fillArea(ctx: *anyopaque, token: rs.ColorToken, rings: []const []const rs.TilePoint, depth: ?rs.DepthRange) rs.Error!void {
        const self = sp(ctx);
        if (!resolve.visible(&self.cur, "", self.finest, self.settings)) return;
        // Chart over picture: the water and land fills are what hide the raster
        // chart beneath, so they drop out. Everything else this feature draws —
        // its contours, symbols, soundings, text — arrives through the other
        // callbacks and is untouched.
        if (self.settings.fillSuppressed(self.cur.class)) return;
        // Depth areas re-resolve their shade against the LIVE mariner contours
        // (snapped): the baked token was fixed at bake defaults, and using it
        // froze the app's water shading — contour changes moved only danger
        // symbols. Mirrors vector/pixel (which always did this).
        var eff = self.effSettings();
        const name = if (depth) |d| resolve.seabedToken(d, &eff) else token;
        const color = self.rgba(name);
        const drawn = if (color[3] < 255) try seethrough.cut(self.a, rings) else rings;
        if (drawn.len == 0) return;
        try self.push(.area, color, .{ .fill = .{ .rings = drawn, .rule = .nonzero } });
    }

    fn shallowPattern(ctx: *anyopaque, depth: rs.DepthRange) bool {
        const self = sp(ctx);
        const eff = self.effSettings();
        return resolve.shallowPattern(depth, &eff);
    }

    /// An area-fill pattern: the polygon interior, plus the cell to tile over it.
    ///
    /// THE HOST CONTRACT. The geometry is an ordinary tessellated interior — the
    /// tiling is the host's, because it happens per-fragment at the live camera
    /// scale and baking it here would mean re-tessellating on every zoom. The
    /// cell is rasterized at this scene's density, so `w`/`h` ARE the on-screen
    /// period in device px: the host samples it 1:1, phase-anchored to the WORLD
    /// origin (not the screen), so the pattern stays fixed to the chart under a
    /// pan instead of swimming across it. Vertex `x,y` is all that is needed to
    /// derive that phase, so nothing extra rides the vertex.
    fn fillPattern(ctx: *anyopaque, name: rs.SymbolName, rings: []const []const rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        const store = self.store orelse return;
        if (!resolve.visible(&self.cur, name, self.finest, self.settings)) return;
        // The host hides the overscale hatch by its SCAMIN. Where it does not, the
        // tile decides.
        const by_host = self.cur.scamin != null and !self.settings.ignore_scamin;
        if (self.cur.overscale and !by_host and !resolve.osclVisible(self.cur.oscl, self.middle)) return;
        // Same density the pixel path rasterizes at, so a pattern repeats at the
        // same on-screen period on every surface.
        const ppm: f32 = @floatCast(sndfrm.SYMBOL_SCALE * 100.0 * self.refDev());
        const cell = store.getPattern(name, ppm) orelse return;
        const ix = try self.internPattern(name, cell);
        try self.pushPattern(.pattern, .{ 0, 0, 0, 255 }, ix, .{ .fill = .{ .rings = rings, .rule = .nonzero } });
    }

    /// Intern a cell by name, copying its pixels. The store's cache owns the
    /// original and may evict it before `build` runs; the scene must outlive that.
    fn internPattern(self: *GpuSurface, name: rs.SymbolName, cell: *const cv.Pattern) !u32 {
        const gop = try self.pattern_ix.getOrPut(self.a, name);
        if (gop.found_existing) return gop.value_ptr.*;
        // The name is a slice into the decoded tile, which the same eviction can
        // free — dupe it, since it is this map's key.
        gop.key_ptr.* = try self.a.dupe(u8, name);
        gop.value_ptr.* = @intCast(self.patterns.items.len);
        try self.patterns.append(self.a, .{
            .w = cell.w,
            .h = cell.h,
            .rgba = try self.a.dupe(u8, cell.rgba),
        });
        return gop.value_ptr.*;
    }

    fn strokeLine(ctx: *anyopaque, token: rs.ColorToken, width_px: f64, dash: rs.Dash, lines: []const []const rs.TilePoint, valdco: ?f64) rs.Error!void {
        const self = sp(ctx);
        if (!resolve.visible(&self.cur, "", self.finest, self.settings)) return;
        // THE safety contour (S-52 §10.5.5): the depth contour matching the
        // effective safety value draws bold and solid — the boundary between
        // safe and unsafe water must be unmistakable, and it must be the SAME
        // contour the shading split sits on (both use the snapped value).
        var w = width_px;
        var dsh = dash;
        if (valdco) |v| {
            if (self.eff_safety) |eff| {
                if (@abs(v - eff) < 0.01) {
                    w = @max(width_px * 2.5, 2.0);
                    dsh = .solid;
                }
            }
        }
        try self.push(.line, self.rgba(token), .{ .stroke = .{
            .lines = if (dsh.pattern()) |p| try self.dashRuns(lines, p) else lines,
            .half_w = @floatCast(@max(w, 0.5) * 0.5),
        } });
        // A depth-contour value rides the line as a MAP-aligned, tangent-rotated
        // label candidate — the same placement the vector path emits.
        if (valdco) |v| try self.emitContourLabel(v, lines);
    }

    /// A figure of a light: an outline of a fixed size at the light, which turns
    /// with the chart, on the layer of the lines.
    fn drawFigure(ctx: *anyopaque, fig: *const rs.Figure, at: rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        if (!resolve.visible(&self.cur, "", self.finest, self.settings)) return;
        const x = self.tile_ox / self.tile_scale + @as(f64, @floatFromInt(at.x));
        const y = self.tile_oy / self.tile_scale + @as(f64, @floatFromInt(at.y));
        if (!try self.figures.first(self.a, fig, &self.cur, x, y)) return;
        const c = self.rgba(fig.color);
        const s = (try figure.symbol(self.a, fig, .{ .r = c[0], .g = c[1], .b = c[2] })) orelse return;
        try self.emitMark(.line, &s, at, 0, sndfrm.SYMBOL_SCALE, self.refDev(), true);
    }

    /// The marks of a dashed line as lines of their own: the host draws plain
    /// triangles, so the scene has the gaps. The lengths are true at the zoom of
    /// the tile, where a view draws it `stretch` times 256 px wide, as for the complex line
    /// styles (scene/linestyle.zig).
    fn dashRuns(self: *GpuSurface, lines: []const []const rs.TilePoint, pattern: [2]f64) ![]const []const rs.TilePoint {
        const units = sndfrm.PX_PER_MM * self.refDev() * @as(f64, @floatFromInt(tile.EXTENT)) / (256.0 * self.stretch);
        const on = pattern[0] * units;
        const period = on + pattern[1] * units;
        if (!(on >= 1) or !(period < std.math.inf(f64))) return lines;
        var out = std.ArrayList([]const rs.TilePoint).empty;
        for (lines) |line| {
            // No line of a real tile leaves the tile by much. A tile of another
            // producer can, and its marks would fill the memory.
            const far = 16 * tile.EXTENT;
            for (line) |p| {
                if (p.x < -far or p.x > far or p.y < -far or p.y > far) break;
            } else {
                try self.dashLine(&out, line, on, period);
                continue;
            }
            try out.append(self.a, line);
        }
        return out.items;
    }

    fn dashLine(self: *GpuSurface, out: *std.ArrayList([]const rs.TilePoint), line: []const rs.TilePoint, on: f64, period: f64) !void {
        var run = std.ArrayList(rs.TilePoint).empty;
        var at: f64 = 0; // the position in the period
        for (0..line.len -| 1) |i| {
            const x0: f64 = @floatFromInt(line[i].x);
            const y0: f64 = @floatFromInt(line[i].y);
            const dx = @as(f64, @floatFromInt(line[i + 1].x)) - x0;
            const dy = @as(f64, @floatFromInt(line[i + 1].y)) - y0;
            const len = std.math.hypot(dx, dy);
            if (len == 0) continue;
            var d: f64 = 0;
            while (d < len) {
                const mark = at < on;
                const step = @min((if (mark) on else period) - at, len - d);
                if (mark) {
                    if (run.items.len == 0) try run.append(self.a, lerp(x0, y0, dx, dy, d / len));
                    try run.append(self.a, lerp(x0, y0, dx, dy, (d + step) / len));
                }
                d += step;
                at += step;
                if (mark and at >= on - 1e-6) {
                    at = on;
                    try out.append(self.a, try run.toOwnedSlice(self.a));
                } else if (at >= period - 1e-6) at = 0;
            }
        }
        if (run.items.len > 1) try out.append(self.a, try run.toOwnedSlice(self.a));
    }

    fn lerp(x: f64, y: f64, dx: f64, dy: f64, t: f64) rs.TilePoint {
        return .{ .x = numcast.satInt(i32, @round(x + dx * t)), .y = numcast.satInt(i32, @round(y + dy * t)) };
    }

    /// A depth-contour value, placed at the midpoint of the longest visible
    /// segment and turned to that segment's tangent so it follows the contour:
    /// MAP-aligned (the host shader adds the view rotation) and flippable (the
    /// shader turns it 180° so the number never reads upside down). Mirrors
    /// vector.emitContourLabel; the raster path draws the same value horizontal.
    fn emitContourLabel(self: *GpuSurface, v: f64, lines: []const []const rs.TilePoint) !void {
        const f = if (self.fnt) |*font| font else return;
        var best2: f64 = 0;
        var mid: rs.TilePoint = .{ .x = 0, .y = 0 };
        var tangent: f64 = 0;
        for (lines) |line| {
            for (0..line.len -| 1) |i| {
                const dx: f64 = @floatFromInt(line[i + 1].x - line[i].x);
                const dy: f64 = @floatFromInt(line[i + 1].y - line[i].y);
                const len2 = dx * dx + dy * dy;
                if (len2 > best2) {
                    best2 = len2;
                    mid = .{ .x = @divTrunc(line[i].x + line[i + 1].x, 2), .y = @divTrunc(line[i].y + line[i + 1].y, 2) };
                    tangent = std.math.atan2(dy, dx);
                }
            }
        }
        if (best2 == 0) return;
        // The visible piece's length in WORLD units — assembleLabels gates it
        // against the view zoom, so a memoized label re-gates itself on a zoom.
        const gate_world_len: f32 = @floatCast(@sqrt(best2) * self.tile_scale);

        var buf: [24]u8 = undefined;
        const label_src = sndfrm.contourText(&buf, v, self.settings.depth_unit == .feet);
        if (label_src.len == 0) return;
        const label = try self.a.dupe(u8, label_src);

        // CHGRD by day, a bright neutral at dusk/night (mariner.contourLabelColor).
        const color: [4]u8 = switch (self.palette) {
            .day => self.rgba("CHGRD"),
            .dusk => .{ 0xdd, 0xe7, 0xec, 0xff },
            .night => .{ 0xaa, 0xb7, 0xbf, 0xff },
        };

        // Shape at the contour size (10 CSS px), centred and vertically middled —
        // the same metrics the vector/pixel paths use, so the box agrees.
        const px: f32 = @floatCast(10.0 * self.textDev());
        if (px <= 1) return;
        var pen: f32 = 0;
        var gids = std.ArrayList(ShapedGlyph).empty;
        defer gids.deinit(self.a);
        var it = (std.unicode.Utf8View.init(label) catch return).iterator();
        while (it.nextCodepoint()) |cp| {
            const gid = f.glyphIndex(cp);
            try gids.append(self.a, .{ .gid = gid, .cp = cp, .x = pen });
            pen += f.advance(gid) * px;
        }
        if (pen <= 0) return;
        const x0: f32 = -pen / 2; // halign center
        const baseline: f32 = (f.ascent - f.descent) / 2 * px; // valign middle

        // Bake the tangent into the glyph geometry; the SDF path also flags the
        // quads flippable so the shader keeps the value upright per frame.
        const rot: f32 = @floatCast(tangent);
        const face = FaceRef{ .f = f, .idx = 0 };
        const geom = if (self.glyphs) |atlas|
            (try self.sdfRun(atlas, .glyph, 0, gids.items, x0, baseline, px, mid, rot)) orelse
                (try self.outlineRun(face, gids.items, x0, baseline, px, mid, rot)) orelse return
        else
            (try self.outlineRun(face, gids.items, x0, baseline, px, mid, rot)) orelse return;

        // Quantize the tangent to a full turn for the flip shader (a coarse angle
        // is enough — the flip is a binary decision near the ±90° boundary).
        const turns = @mod(tangent / (2.0 * std.math.pi), 1.0);
        const tq: u8 = @intFromFloat(@min(255.0, @floor(turns * 256.0)));
        const op = Op{
            .paint_key = paint.key(.text, self.cur.display_priority, self.cur.display_plane, self.settings.imageBeneath()),
            .seq = 0,
            .kind = .text,
            .color = color,
            .scamin = if (resolve.scaleLimit(&self.cur, self.settings)) |s| @floatFromInt(s) else 0,
            .disp_cat = @intCast(std.math.clamp(self.cur.display_category, 0, 2)),
            .map_align = 1,
            .flip = 1,
            .tangent_q = tq,
            .tox = self.tile_ox,
            .toy = self.tile_oy,
            .tscale = self.tile_scale,
            .geom = geom,
        };
        var cq = std.ArrayList(Quad).empty;
        var cv_ = std.ArrayList(Vertex).empty;
        var ci = std.ArrayList(u32).empty;
        var atlas_id: AtlasId = .glyph;
        switch (geom) {
            .sprite => |sq| {
                atlas_id = sq.atlas;
                try self.emitSpriteGeom(self.a, &cq, op, sq.anchor, sq.quads, sq.weight);
            },
            .mark => |m| try self.emitMarkGeom(self.a, &cv_, &ci, op, m.anchor, m.rings, m.rule),
            else => unreachable,
        }

        // Collision box: the AABB of the tangent-rotated run rect. The view
        // rotation is unknown at scene-build time (the scene is rotation-free), so
        // the box does not track it — an accepted approximation for sparse contour
        // values, and it keeps assembleLabels off the rotation.
        const cs: f32 = @cos(rot);
        const sn: f32 = @sin(rot);
        const rect = [_][2]f32{
            .{ x0, baseline - f.ascent * px },
            .{ x0 + pen, baseline - f.ascent * px },
            .{ x0 + pen, baseline + f.descent * px },
            .{ x0, baseline + f.descent * px },
        };
        var bx0: f32 = std.math.floatMax(f32);
        var by0: f32 = std.math.floatMax(f32);
        var bx1: f32 = -std.math.floatMax(f32);
        var by1: f32 = -std.math.floatMax(f32);
        for (rect) |c| {
            const r = rot2(c[0], c[1], cs, sn);
            bx0 = @min(bx0, r[0]);
            by0 = @min(by0, r[1]);
            bx1 = @max(bx1, r[0]);
            by1 = @max(by1, r[1]);
        }

        const aw = opWorld(op, mid);
        try self.candidates.append(self.a, .{
            .quads = try cq.toOwnedSlice(self.a),
            .verts = try cv_.toOwnedSlice(self.a),
            .indices = try ci.toOwnedSlice(self.a),
            .ax = aw[0],
            .ay = aw[1],
            .bx0 = bx0,
            .by0 = by0,
            .bx1 = bx1,
            .by1 = by1,
            .scamin = op.scamin,
            .disp_cat = op.disp_cat,
            .color = op.color,
            .group = 0, // a contour value is not one of the spec's named text groups
            .paint_key = op.paint_key,
            .cls = self.cur.class,
            .text = label,
            .atlas = atlas_id,
            .gate_world_len = gate_world_len,
        });
    }

    fn drawSymbol(ctx: *anyopaque, name: rs.SymbolName, at: rs.TilePoint, rot_deg: f64, scale: f64, rot_north: bool, _: rs.SymbolPlacement, danger_depth: ?f64) rs.Error!void {
        const self = sp(ctx);
        const store = self.store orelse return;
        if (!resolve.visible(&self.cur, name, self.finest, self.settings)) return;
        if (!resolve.markVisible(name, self.settings)) return;
        var eff = name;
        if (danger_depth) |dd| {
            eff = if (dd > self.settings.safety_depth) "DANGER02" else "DANGER01";
        }
        const s = store.get(eff) orelse return;
        try self.emitSprite(.symbol, eff, s, at, rot_deg, scale, self.refDev(), rot_north);
    }

    fn drawSounding(ctx: *anyopaque, depth_m: f64, swept: bool, low_acc: bool, at: rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        const store = self.store orelse return;
        if (!resolve.visible(&self.cur, null, self.finest, self.settings)) return;
        // Bold/faint split at the mariner's LIVE safety depth (metres), value in
        // the mariner's unit — the same composition the pixel and vector paths
        // run, from the one shared SNDFRM routine.
        const feet = self.settings.depth_unit == .feet;
        const shown = if (feet) depth_m * sndfrm.M_TO_FT else depth_m;
        const prefix: []const u8 = if (depth_m <= self.settings.safety_depth) "SOUNDS" else "SOUNDG";
        const list = try sndfrm.syms(self.a, prefix, shown, swept, low_acc, feet);
        // A sounding is a SYMBOL, not text: every one draws, none enters a
        // collision pool, and each digit glyph self-positions by its own pivot —
        // so the whole number is emitted at the one anchor. Screen-upright under
        // a rotated view, sized by soundingDev so digit and spacing grow together.
        var it = std.mem.splitScalar(u8, list, ',');
        while (it.next()) |glyph| {
            if (glyph.len == 0) continue;
            const s = store.get(glyph) orelse continue;
            try self.emitSprite(.sounding, glyph, s, at, 0, sndfrm.SYMBOL_SCALE, self.soundingDev(), false);
        }
    }

    /// A depth contour's value, composed in the mariner's unit. SAFCON01 in the
    /// catalogue composes metres only, so the emitter hands the raw value here
    /// (see Surface.draw_contour_label) and this picks the same glyphs the rule
    /// would have picked — identical in metres, correct in feet.
    ///
    /// Emitted as a SOUNDING kind, though it is not a sounding: that kind means
    /// "a digit run whose glyphs share one anchor". Each digit self-positions by
    /// its own pivot, so the whole number sits at one point, and a `.symbol`
    /// below its band window is a collision candidate (see emitSprite) that
    /// reads digits at a shared anchor as an overlap.
    ///
    /// The size stays refDev. The sounding kind's extra multiplier is the
    /// mariner's sounding preference and rides on the `dev` argument, not on the
    /// kind, so a contour label does not take it.
    fn drawContourLabel(ctx: *anyopaque, valdco_m: f64, at: rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        const store = self.store orelse return;
        if (!resolve.visible(&self.cur, null, self.finest, self.settings)) return;
        const feet = self.settings.depth_unit == .feet;
        const shown = if (feet) valdco_m * sndfrm.M_TO_FT else valdco_m;
        const list = try sndfrm.safconSyms(self.a, shown, feet);
        var it = std.mem.splitScalar(u8, list, ',');
        while (it.next()) |glyph| {
            if (glyph.len == 0) continue;
            const s = store.get(glyph) orelse continue;
            try self.emitSprite(.sounding, glyph, s, at, 0, sndfrm.SYMBOL_SCALE, self.refDev(), false);
        }
    }

    /// A symbol/sounding glyph as an atlas SPRITE quad — antialiased artwork, not
    /// a flat-shaded outline. Both the UV and the on-screen half-extent come from
    /// the CELL the host loaded: sizing from the vector outline instead
    /// (`sym.halfExtent`) drops the rasterized stroke width and, worse, differs
    /// per glyph, so a sounding's digits mis-size and drift off their shared
    /// pivot. A symbol the atlas is missing falls back to the outline triangles
    /// (sized from the outline, since there is no cell), keeping the mark visible.
    fn emitSprite(self: *GpuSurface, kind: Kind, name: []const u8, s: *const sym.Symbol, at: rs.TilePoint, rot_deg: f64, scale: f64, dev: f64, rot_north: bool) !void {
        const atlas = self.sprites orelse return self.emitMark(kind, s, at, rot_deg, scale, dev, rot_north);
        const cell = atlas.get(name) orelse return self.emitMark(kind, s, at, rot_deg, scale, dev, rot_north);
        if (cell.w <= 0 or cell.h <= 0 or atlas.ppm <= 0) return;
        // Size the quad from the CELL, not the vector outline: `c` is on-screen
        // reference px per atlas px, so cell px × c reproduces the rasterized
        // artwork at the same physical size the vector path draws (stroke width
        // included). The cell is pivot-centred, so ±(w,h)/2 about the anchor lands
        // the pivot on the anchor — every digit of a sounding aligns on it.
        const c: f32 = @floatCast(scale * 100.0 * dev / atlas.ppm);
        const he = [2]f32{ cell.w * 0.5 * c, cell.h * 0.5 * c };
        const rad = rot_deg * std.math.pi / 180.0;
        const cs: f32 = @floatCast(@cos(rad));
        const sn: f32 = @floatCast(@sin(rad));
        const uvr = atlas.uv(cell); // u0, v0, u1, v1
        // Pivot-centred cell over ±half-extent, wound 0,1,2,0,2,3 (see SpriteQuad).
        const local = [4][2]f32{ .{ -he[0], -he[1] }, .{ he[0], -he[1] }, .{ he[0], he[1] }, .{ -he[0], he[1] } };
        const uvs = [4][2]f32{ .{ uvr[0], uvr[1] }, .{ uvr[2], uvr[1] }, .{ uvr[2], uvr[3] }, .{ uvr[0], uvr[3] } };
        var q: SpriteQuad = undefined;
        for (0..4) |i| {
            q.corners[i] = .{ local[i][0] * cs - local[i][1] * sn, local[i][0] * sn + local[i][1] * cs };
            q.uv[i] = uvs[i];
        }
        const quads = try self.a.alloc(SpriteQuad, 1);
        quads[0] = q;
        // A non-base point symbol displayed BELOW its usage band's window is a
        // fill-down sprite on ground S-52 would never draw it on: it becomes a
        // collision CANDIDATE (dc.Pool.addSymbol) instead of unconditional
        // geometry, so dense overscaled clutter resolves to its top-priority
        // representatives while an uncontested symbol still always draws. At
        // native zooms — the display the spec governs — every symbol is pushed
        // unconditionally, exactly as before.
        if (kind == .symbol and self.cur.display_category != 0 and belowBandWindow(self.cur.band, self.zoom)) {
            const op = Op{
                .paint_key = paint.key(kind, self.cur.display_priority, self.cur.display_plane, self.settings.imageBeneath()),
                .seq = 0,
                .kind = kind,
                .color = .{ 255, 255, 255, 255 },
                .scamin = if (resolve.scaleLimit(&self.cur, self.settings)) |sc| @floatFromInt(sc) else 0,
                .disp_cat = @intCast(std.math.clamp(self.cur.display_category, 0, 2)),
                .map_align = if (rot_north) 1 else 0,
                .tox = self.tile_ox,
                .toy = self.tile_oy,
                .tscale = self.tile_scale,
                .geom = .{ .sprite = .{ .anchor = at, .quads = quads, .atlas = .sprite } },
            };
            var cq = std.ArrayList(Quad).empty;
            try self.emitSpriteGeom(self.a, &cq, op, at, quads, 0);
            var bx0: f32 = std.math.floatMax(f32);
            var by0: f32 = std.math.floatMax(f32);
            var bx1: f32 = -std.math.floatMax(f32);
            var by1: f32 = -std.math.floatMax(f32);
            for (q.corners) |corner| {
                bx0 = @min(bx0, corner[0]);
                by0 = @min(by0, corner[1]);
                bx1 = @max(bx1, corner[0]);
                by1 = @max(by1, corner[1]);
            }
            const aw = opWorld(op, at);
            try self.candidates.append(self.a, .{
                .quads = try cq.toOwnedSlice(self.a),
                .ax = aw[0],
                .ay = aw[1],
                .bx0 = bx0,
                .by0 = by0,
                .bx1 = bx1,
                .by1 = by1,
                .scamin = op.scamin,
                .disp_cat = op.disp_cat,
                .color = op.color,
                .group = 0,
                .paint_key = op.paint_key,
                .cls = self.cur.class,
                .text = "",
                .atlas = .sprite,
                .is_symbol = true,
                .sym_priority = @intCast(std.math.clamp(self.cur.display_priority, 0, 255)),
            });
            return;
        }
        // Sprites carry their own colour, so the range colour is a placeholder.
        try self.push(kind, .{ 255, 255, 255, 255 }, .{ .sprite = .{ .anchor = at, .quads = quads, .atlas = .sprite } });
        if (rot_north) self.ops.items[self.ops.items.len - 1].map_align = 1;
    }

    /// Whether zoom sits below `band`'s native window — the fill-down regime.
    /// A band value past .overview (a foreign producer) never pools.
    fn belowBandWindow(b: u8, zoom: f64) bool {
        if (b > @backingInt(tband.Band.overview)) return false;
        const floor: f64 = @floatFromInt(tband.bandZooms(@fromBackingInt(@intCast(b))).min);
        return zoom < floor;
    }

    /// A label: shaped into outline rings now, admitted only if it wins its space.
    ///
    /// The glyphs become an ordinary mark — world anchor plus local reference-px
    /// rings — so a label rides the chart, stays screen-upright and keeps its size
    /// under zoom by exactly the machinery symbols already use. What it does NOT
    /// get is the host's own text pipeline: these are filled outlines, not an SDF
    /// atlas, and no halo is emitted (the style carries none; the pixel path
    /// resolves its own).
    /// A dredged area's depth text in the mariner's unit. DredgedArea composes
    /// it in metres only, so the emitter passes the raw value and whatever
    /// followed it (see Surface.draw_depth_text).
    fn drawDepthText(ctx: *anyopaque, value_m: f64, trailer: []const u8, style: *const rs.TextStyle, at: rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        const feet = self.settings.depth_unit == .feet;
        try drawText(ctx, try sndfrm.depthText(self.a, value_m, trailer, feet), style, at);
    }

    fn drawText(ctx: *anyopaque, readable: []const u8, style: *const rs.TextStyle, at: rs.TilePoint) rs.Error!void {
        const self = sp(ctx);
        const text = rs.labelText(readable, style, "", self.settings.official_text);
        if (!resolve.visible(&self.cur, null, self.finest, self.settings)) return;
        if (!resolve.textGroupVisible(style.group, self.settings)) return;
        if (self.fnt == null) return;
        // Pick the per-face SDF atlas + its matching face: bold place names sample
        // the bold atlas, italic hydrography the italic atlas (true bold/italic
        // shapes, not a synthesized embolden/shear). The face used for shaping MUST
        // match the atlas used for UVs, so they travel together. A host without the
        // per-face atlas falls back to the regular atlas (still real text).
        const sel = self.selectFace(style.weight, style.slant);
        const has_atlas = sel.atlas != null;
        // Atlas path: the face that matches the chosen atlas (UVs + advances agree).
        // No-atlas outline fallback: the real bold/italic face directly.
        const face = if (has_atlas) sel.face else self.pickFace(style.weight, style.slant);
        const f = face.f;
        const px: f32 = @floatCast((if (style.font_size > 0) style.font_size else 12) * self.textDev());
        if (px <= 1) return;

        // Shape: pen advances left to right, in local reference px. Advances come
        // from the label font (fontmod), the same metrics the pixel/vector paths
        // use, so the collision box below matches theirs and the pool declutters
        // identically whichever surface draws.
        var pen: f32 = 0;
        var gids = std.ArrayList(ShapedGlyph).empty;
        defer gids.deinit(self.a);
        var it = (std.unicode.Utf8View.init(text) catch return).iterator();
        while (it.nextCodepoint()) |cp| {
            const gid = f.glyphIndex(cp);
            try gids.append(self.a, .{ .gid = gid, .cp = cp, .x = pen });
            pen += f.advance(gid) * px;
        }
        if (pen <= 0) return;

        // Alignment + the S-52 LocalOffset (mm, +y down) -> the baseline origin,
        // anchor-local. Same arithmetic as the pixel and vector paths, so a label
        // sits in the same place whichever surface draws it.
        const mm_px: f32 = @floatCast(sndfrm.SYMBOL_SCALE * 100.0 * self.textDev());
        const halign = if (style.halign.len > 0) style.halign else "center";
        const valign = if (style.valign.len > 0) style.valign else "middle";
        var x0: f32 = @as(f32, @floatCast(style.offset_x)) * mm_px;
        if (std.mem.eql(u8, halign, "center")) x0 -= pen / 2;
        if (std.mem.eql(u8, halign, "right")) x0 -= pen;
        var baseline: f32 = @as(f32, @floatCast(style.offset_y)) * mm_px;
        if (std.mem.eql(u8, valign, "top")) {
            baseline += f.ascent * px;
        } else if (std.mem.eql(u8, valign, "middle")) {
            baseline += (f.ascent - f.descent) / 2 * px;
        } else {
            baseline -= f.descent * px;
        }

        // A geographic-NAME label (S-52 text group, not class) carries the subtle
        // halo so it reads over busy backgrounds; functional annotations (seabed,
        // light descriptions, clearances) stay solid. Robust across every naming
        // class — land or water — where a per-class list kept missing some.
        const halo: f32 = if (isNameGroup(style.group)) HALO_WEIGHT else 0;
        // The run becomes SDF glyph quads (crisp at any zoom) against the selected
        // atlas; or, when no glyph atlas is loaded, filled outline triangles.
        const geom = if (has_atlas)
            (try self.sdfRun(sel.atlas.?, sel.atlas_id, halo, gids.items, x0, baseline, px, at, 0)) orelse
                (try self.outlineRun(face, gids.items, x0, baseline, px, at, 0)) orelse
                return // all-whitespace run: nothing to place
        else
            (try self.outlineRun(face, gids.items, x0, baseline, px, at, 0)) orelse return;

        // Build the label's renderable geometry NOW — absolute world, so it is
        // view-independent and caches — and store its box in LOCAL px relative to
        // the anchor (the box uses the font metrics, not the atlas, so it matches
        // the pixel/vector paths' declutter). `assembleLabels` boxes it at the
        // live view zoom and runs the pool; nothing here is re-run on a pan.
        const op = Op{
            .paint_key = paint.key(.text, self.cur.display_priority, self.cur.display_plane, self.settings.imageBeneath()),
            .seq = 0,
            .kind = .text,
            .color = self.rgba(style.color),
            .scamin = if (resolve.scaleLimit(&self.cur, self.settings)) |s| @floatFromInt(s) else 0,
            .disp_cat = @intCast(std.math.clamp(self.cur.display_category, 0, 2)),
            .map_align = 0,
            .tox = self.tile_ox,
            .toy = self.tile_oy,
            .tscale = self.tile_scale,
            .geom = geom,
        };
        var cq = std.ArrayList(Quad).empty;
        var cv_ = std.ArrayList(Vertex).empty;
        var ci = std.ArrayList(u32).empty;
        var atlas_id: AtlasId = .glyph;
        switch (geom) {
            .sprite => |sq| {
                atlas_id = sq.atlas; // regular / bold / italic glyph atlas
                try self.emitSpriteGeom(self.a, &cq, op, sq.anchor, sq.quads, sq.weight);
            },
            .mark => |m| try self.emitMarkGeom(self.a, &cv_, &ci, op, m.anchor, m.rings, m.rule),
            else => unreachable,
        }
        const aw = opWorld(op, at);
        try self.candidates.append(self.a, .{
            .quads = try cq.toOwnedSlice(self.a),
            .verts = try cv_.toOwnedSlice(self.a),
            .indices = try ci.toOwnedSlice(self.a),
            .ax = aw[0],
            .ay = aw[1],
            .dy_mm = @floatCast(style.offset_y),
            .column = dc.column(halign, valign, @floatCast(style.offset_x)),
            .bx0 = x0,
            .by0 = baseline - f.ascent * px,
            .bx1 = x0 + pen,
            .by1 = baseline + f.descent * px,
            .scamin = op.scamin,
            .disp_cat = op.disp_cat,
            .color = op.color,
            .group = style.group,
            .paint_key = op.paint_key,
            .cls = self.cur.class,
            .text = text,
            .atlas = atlas_id,
        });
    }

    const ShapedGlyph = struct { gid: u16, cp: u21, x: f32 };

    /// Subtle white-halo width (SDF field units) carried on the quad `weight` and
    /// read by the host shader as a halo, NOT an embolden — just enough to lift a
    /// bold/italic geographic name off busy soundings. Regular labels get 0.
    const HALO_WEIGHT: f32 = 0.15;

    /// A parsed face + its glyph-cache index, the atlas it shapes against, and the
    /// atlas id the host binds a texture for. (Halo is decided by text group in
    /// drawText, not here.)
    const FaceSel = struct { face: FaceRef, atlas: ?*const GlyphAtlas, atlas_id: AtlasId };

    /// Choose the atlas + matching face for a label's weight/slant. The bold/italic
    /// atlas is used only when the host uploaded it (and its face parsed); otherwise
    /// it falls back to the regular atlas — the face and atlas always agree so UVs
    /// and advances match.
    fn selectFace(self: *GpuSurface, weight: fontmod.Weight, slant: fontmod.Slant) FaceSel {
        const reg = FaceRef{ .f = &self.fnt.?, .idx = 0 };
        if (weight == .bold) {
            if (self.glyphs_bold) |ab| if (self.fnt_bold) |*fb|
                return .{ .face = .{ .f = fb, .idx = 1 }, .atlas = ab, .atlas_id = .glyph_bold };
            return .{ .face = reg, .atlas = self.glyphs, .atlas_id = .glyph };
        }
        if (slant == .italic) {
            if (self.glyphs_italic) |ai| if (self.fnt_italic) |*fi|
                return .{ .face = .{ .f = fi, .idx = 2 }, .atlas = ai, .atlas_id = .glyph_italic };
            return .{ .face = reg, .atlas = self.glyphs, .atlas_id = .glyph };
        }
        return .{ .face = reg, .atlas = self.glyphs, .atlas_id = .glyph };
    }

    /// S-52 text groups that name a place (land OR water) and so carry the halo:
    /// 26 geographic names (BUAARE/LNDRGN/SEAARE/LNDARE/LNDMRK/…), 32 watercourse
    /// names (RIVERS). Functional annotation groups — seabed (25), light
    /// descriptions (23), clearances (11) — stay solid.
    fn isNameGroup(group: i64) bool {
        return group == 26 or group == 32;
    }

    /// Lay a shaped run out as SDF glyph quads against `atlas`, tagged with
    /// `atlas_id` (the texture the host binds) and `halo` (the quad weight). Null
    /// when the run yields no glyph (all whitespace / all missing from the atlas).
    fn sdfRun(self: *GpuSurface, atlas: *const GlyphAtlas, atlas_id: AtlasId, halo: f32, glyphs_in: []const ShapedGlyph, x0: f32, baseline: f32, px: f32, at: rs.TilePoint, rot: f32) !?Geom {
        // `rot` turns the whole run about the anchor (a contour tangent); 0 for
        // ordinary text. The host shader then adds the view rotation on top.
        const cs: f32 = @cos(rot);
        const sn: f32 = @sin(rot);
        var quads = std.ArrayList(SpriteQuad).empty;
        for (glyphs_in) |g| {
            const gi = atlas.get(g.cp) orelse continue; // space, or a glyph the atlas lacks
            if (gi.w <= 0 or gi.h <= 0) continue;
            // Atlas metrics are EM units, y DOWN, relative to the pen. The pen is
            // the font-shaped x0 + g.x, so the bitmap sits where the box expects.
            const gx = x0 + g.x + gi.off_x * px;
            const gy = baseline + gi.off_y * px;
            const gw = gi.w * px;
            const gh = gi.h * px;
            try quads.append(self.a, .{
                .corners = .{ rot2(gx, gy, cs, sn), rot2(gx + gw, gy, cs, sn), rot2(gx + gw, gy + gh, cs, sn), rot2(gx, gy + gh, cs, sn) },
                .uv = .{ .{ gi.u0, gi.v0 }, .{ gi.u1, gi.v0 }, .{ gi.u1, gi.v1 }, .{ gi.u0, gi.v1 } },
            });
        }
        if (quads.items.len == 0) return null;
        return .{ .sprite = .{ .anchor = at, .quads = try quads.toOwnedSlice(self.a), .atlas = atlas_id, .weight = halo } };
    }

    /// A parsed face + its glyph-cache index (0 regular, 1 bold, 2 italic).
    const FaceRef = struct { f: *const fontmod.Font, idx: u32 };

    /// The parsed face + its cache index for a label's weight/slant, falling back
    /// to regular when the bold/italic face failed to load.
    fn pickFace(self: *GpuSurface, weight: fontmod.Weight, slant: fontmod.Slant) FaceRef {
        if (weight == .bold) if (self.fnt_bold) |*b| return .{ .f = b, .idx = 1 };
        if (slant == .italic) if (self.fnt_italic) |*i| return .{ .f = i, .idx = 2 };
        return .{ .f = &self.fnt.?, .idx = 0 };
    }

    /// The outline-triangle fallback: filled glyph contours, wound nonzero. Null
    /// for an all-whitespace run. `face` shapes the outlines (its cache index keeps
    /// the three faces' per-id outlines distinct).
    fn outlineRun(self: *GpuSurface, face: anytype, glyphs_in: []const ShapedGlyph, x0: f32, baseline: f32, px: f32, at: rs.TilePoint, rot: f32) !?Geom {
        // `rot` turns the run about the anchor (a contour tangent) so the outline
        // fallback follows the contour too; the triangle path carries no flip, so
        // this degrades to possibly-upside-down only when the SDF atlas is absent.
        const cs: f32 = @cos(rot);
        const sn: f32 = @sin(rot);
        var rings = std.ArrayList([]const [2]f32).empty;
        for (glyphs_in) |g| {
            for (try self.glyphOutline(face.f, face.idx, g.gid)) |contour| {
                if (contour.len < 3) continue;
                const pts = try self.a.alloc([2]f32, contour.len);
                // em units, y UP -> local reference px, y DOWN.
                for (contour, 0..) |p, i| pts[i] = rot2(x0 + g.x + p.x * px, baseline - p.y * px, cs, sn);
                try rings.append(self.a, pts);
            }
        }
        if (rings.items.len == 0) return null;
        return .{
            .mark = .{
                .anchor = at,
                .rings = try rings.toOwnedSlice(self.a),
                // TrueType contours wind for the nonzero rule; even-odd would punch
                // the bowl of every 'o' back out.
                .rule = .nonzero,
            },
        };
    }

    /// World position in screen px at this scene's zoom — the frame the pool
    /// measures collisions and repeat distances in.
    fn screenPx(self: *const GpuSurface, at: rs.TilePoint) [2]f64 {
        const w = self.worldOf(at);
        const s = 256.0 * self.stretch * std.math.exp2(self.zoom);
        return .{ @as(f64, w[0]) * s, @as(f64, w[1]) * s };
    }

    fn glyphOutline(self: *GpuSurface, face: *const fontmod.Font, idx: u32, gid: u16) ![]const []const cv.Point {
        const key = (idx << 16) | gid;
        if (self.glyph_cache.get(key)) |hit| return hit;
        const out = try face.outline(self.a, gid);
        try self.glyph_cache.put(self.a, key, out);
        return out;
    }

    /// Flatten a symbol's paths into local reference-px rings, rotated.
    ///
    /// `scale` is the engine's SYMBOL_SCALE — screen px per 0.01 mm — but symbol
    /// contours are in mm user units, so the 100 converts mm to the 0.01 mm the
    /// scale is quoted in. `dev` is the display density (refDev for point
    /// symbols, soundingDev for digits). Dropping either shrinks every mark by
    /// that factor; the pixel and vector paths both apply the same product.
    fn emitMark(self: *GpuSurface, kind: Kind, s: *const sym.Symbol, at: rs.TilePoint, rot_deg: f64, scale: f64, dev: f64, rot_north: bool) !void {
        const rad = rot_deg * std.math.pi / 180.0;
        const cs: f32 = @floatCast(@cos(rad));
        const sn: f32 = @floatCast(@sin(rad));
        const k: f32 = @floatCast(scale * 100.0 * dev);
        var rings = std.ArrayList([]const [2]f32).empty;
        var color: [4]u8 = .{ 0, 0, 0, 255 };
        for (s.paths) |path| {
            // A path with no fill is stroke-only in the catalogue; it still
            // contributes its outline, so keep the last colour we saw.
            if (path.fill) |f| color = .{ f.r, f.g, f.b, 255 };
            for (path.contours) |contour| {
                const pts = try self.a.alloc([2]f32, contour.len);
                for (contour, 0..) |p, i| {
                    const lx = (@as(f32, @floatCast(p.x)) - @as(f32, @floatCast(s.pivot.x))) * k;
                    const ly = (@as(f32, @floatCast(p.y)) - @as(f32, @floatCast(s.pivot.y))) * k;
                    pts[i] = .{ lx * cs - ly * sn, lx * sn + ly * cs };
                }
                try rings.append(self.a, pts);
            }
        }
        if (rings.items.len == 0) return;
        try self.push(kind, color, .{
            .mark = .{
                .anchor = at,
                .rings = try rings.toOwnedSlice(self.a),
                // Compound symbols carry counters; even-odd is what makes them holes.
                .rule = .even_odd,
            },
        });
        if (rot_north) self.ops.items[self.ops.items.len - 1].map_align = 1;
    }

    // ---- endScene: order, tessellate, pack ----------------------------------

    fn endScene(ctx: *anyopaque, out: Allocator) rs.Error![]u8 {
        _ = sp(ctx);
        _ = out;
        // The byte-stream endScene is for the tile/pixel surfaces. A GPU host
        // wants structured buffers, so it calls `build` instead.
        return error.UseBuildInstead;
    }

    /// Order the GEOMETRY and pack it into draw-ready buffers. Labels are not
    /// here — they are shaped into `candidates` and decluttered per view (see
    /// `assembleLabels`). Everything returned is allocated from `arena`.
    pub fn build(self: *GpuSurface, arena: Allocator) !Scene {
        std.mem.sort(Op, self.ops.items, {}, opLt);

        // Grow the working lists in the SCRATCH allocator, not `arena`: an
        // ArrayList growing inside an arena strands every outgrown copy there
        // for the arena's lifetime — for a cached tile scene that ~doubled the
        // resident cost of every entry. The final slices are duped into `arena`
        // at the end (everything is by-value, so relocation is safe).
        var verts = std.ArrayList(Vertex).empty;
        var indices = std.ArrayList(u32).empty;
        var quads = std.ArrayList(Quad).empty;
        var ranges = std.ArrayList(Range).empty;

        for (self.ops.items) |op| {
            // Sprites/SDF glyphs go to the quad buffer, everything else to the
            // indexed triangle buffer. A paint_key folds in the geometry class, so
            // ops that share a key share a kind — triangle and quad ranges never
            // interleave WITHIN a key, and coalescing stays sound.
            if (op.geom == .sprite) {
                const sq = op.geom.sprite;
                const first = quads.items.len;
                try self.emitSpriteGeom(self.a, &quads, op, sq.anchor, sq.quads, sq.weight);
                const count = quads.items.len - first;
                if (count == 0) continue;
                if (coalesce(&ranges, op, .quads, sq.atlas, first, count)) continue;
                try ranges.append(self.a, .{
                    .first = @intCast(first),
                    .count = @intCast(count),
                    .paint_key = op.paint_key,
                    .pattern = NO_PATTERN,
                    .kind = op.kind,
                    .prim = .quads,
                    .atlas = sq.atlas,
                    .color = op.color,
                });
                continue;
            }
            const first = indices.items.len;
            switch (op.geom) {
                .fill => |f| try self.emitFill(self.a, &verts, &indices, op, f.rings, f.rule),
                .stroke => |s| try self.emitStroke(self.a, &verts, &indices, op, s.lines, s.half_w),
                .mark => |m| try self.emitMarkGeom(self.a, &verts, &indices, op, m.anchor, m.rings, m.rule),
                .sprite => unreachable,
            }
            const count = indices.items.len - first;
            if (count == 0) continue;
            if (coalesce(&ranges, op, .triangles, .none, first, count)) continue;
            try ranges.append(self.a, .{
                .first = @intCast(first),
                .count = @intCast(count),
                .paint_key = op.paint_key,
                .pattern = op.pattern,
                .kind = op.kind,
                .prim = .triangles,
                .atlas = .none,
                .color = op.color,
                .flags = if (op.pattern == NO_PATTERN and op.color[3] == 255) 1 else 0,
            });
        }
        // Paint-order depth, per RANGE: range i of N gets (N-i)/(N+1) — later
        // paint = closer. Written through each range's index span (a vertex
        // belongs to exactly one range). assemble() reassigns per view.
        const nr = ranges.items.len;
        for (ranges.items, 0..) |r, i| {
            const d: f32 = @floatCast(@as(f64, @floatFromInt(nr - i)) / @as(f64, @floatFromInt(nr + 1)));
            if (r.prim == .triangles) {
                for (indices.items[r.first..][0..r.count]) |idx| verts.items[idx].depth = d;
            } else {
                for (quads.items[r.first..][0..r.count]) |*q| q.depth = d;
            }
        }
        // Pattern cells were interned into the surface's (scratch) allocator, but
        // the scene must outlive it — so copy each cell's PIXELS into `arena`, not
        // just the struct. Duping the struct alone leaves rgba dangling once the
        // scratch arena is freed.
        const pats = try arena.alloc(PatternCell, self.patterns.items.len);
        for (self.patterns.items, pats) |src, *dst| {
            dst.* = .{ .w = src.w, .h = src.h, .rgba = try arena.dupe(u8, src.rgba) };
        }
        return .{
            .vertices = try arena.dupe(Vertex, verts.items),
            .indices = try arena.dupe(u32, indices.items),
            .quads = try arena.dupe(Quad, quads.items),
            .ranges = try arena.dupe(Range, ranges.items),
            .patterns = pats,
        };
    }

    /// Copy this tile's shaped label candidates into `arena` (they were built in
    /// the surface's scratch), so they outlive the portrayal and can be cached.
    pub fn takeCandidates(self: *GpuSurface, arena: Allocator) ![]LabelCandidate {
        const out = try arena.alloc(LabelCandidate, self.candidates.items.len);
        for (self.candidates.items, out) |c, *o| {
            o.* = c;
            o.quads = try arena.dupe(Quad, c.quads);
            o.verts = try arena.dupe(Vertex, c.verts);
            o.indices = try arena.dupe(u32, c.indices);
            o.cls = try arena.dupe(u8, c.cls);
            o.text = try arena.dupe(u8, c.text);
        }
        return out;
    }

    /// Fold this draw into the previous range when it draws identically and is
    /// contiguous in the same buffer — a feature emitting many rings, or a
    /// sounding's several glyph quads, is ONE draw. Returns true when merged.
    fn coalesce(ranges: *std.ArrayList(Range), op: Op, prim: Prim, atlas: AtlasId, first: usize, count: usize) bool {
        if (ranges.items.len == 0) return false;
        const prev = &ranges.items[ranges.items.len - 1];
        const op_flags: u8 = if (prim == .triangles and op.pattern == NO_PATTERN and op.color[3] == 255) 1 else 0;
        // OPAQUE ranges never merge across colours: each keeps its own depth,
        // so overlapping same-band fills of different colours resolve by depth
        // exactly as painter's order did. Blended ranges may colour-merge —
        // they still draw in buffer order.
        if (prev.flags != op_flags) return false;
        if (op_flags == 1 and !std.mem.eql(u8, &prev.color, &op.color)) return false;
        if (prev.prim == prim and prev.atlas == atlas and prev.paint_key == op.paint_key and
            prev.kind == op.kind and prev.pattern == op.pattern and
            prev.first + prev.count == first)
        {
            prev.count += @intCast(count);
            return true;
        }
        return false;
    }

    /// Expand each anchor-local SpriteQuad into 6 quad-buffer vertices (two
    /// triangles, wound 0,1,2,0,2,3). The anchor's world position rides every
    /// vertex; the corner is the local px offset, exactly like a mark.
    fn emitSpriteGeom(_: *GpuSurface, arena: Allocator, quads: *std.ArrayList(Quad), op: Op, anchor: rs.TilePoint, specs: []const SpriteQuad, weight: f32) !void {
        const w = opWorld(op, anchor);
        for (specs) |sq| {
            var qv: [4]Quad = undefined;
            for (0..4) |i| qv[i] = .{
                .x = w[0],
                .y = w[1],
                .ox = sq.corners[i][0],
                .oy = sq.corners[i][1],
                .u = sq.uv[i][0],
                .v = sq.uv[i][1],
                .color = op.color,
                .weight = weight,
                .scamin = op.scamin,
                .disp_cat = op.disp_cat,
                .map_align = op.map_align,
                .flip = op.flip,
                .tangent_q = op.tangent_q,
            };
            for ([_]usize{ 0, 1, 2, 0, 2, 3 }) |k| try quads.append(arena, qv[k]);
        }
    }

    fn opLt(_: void, l: Op, r: Op) bool {
        if (l.paint_key != r.paint_key) return l.paint_key < r.paint_key;
        return l.seq < r.seq;
    }

    fn vertexOf(op: Op, world: [2]f32, local: [2]f32) Vertex {
        return .{
            .x = world[0],
            .y = world[1],
            .ox = local[0],
            .oy = local[1],
            .scamin = op.scamin,
            .disp_cat = op.disp_cat,
            .map_align = op.map_align,
            .color = op.color,
        };
    }

    fn emitFill(self: *GpuSurface, arena: Allocator, verts: *std.ArrayList(Vertex), indices: *std.ArrayList(u32), op: Op, rings: []const []const rs.TilePoint, rule: tess.Rule) !void {
        var contours = std.ArrayList([]const [2]f32).empty;
        defer contours.deinit(self.a);
        for (rings) |ring| {
            if (ring.len < 3) continue;
            const pts = try self.a.alloc([2]f32, ring.len);
            for (ring, 0..) |p, i| pts[i] = opWorld(op, p);
            try contours.append(self.a, pts);
        }
        defer for (contours.items) |c| self.a.free(c);
        const tri = (try self.tessellator.run(contours.items, rule)) orelse return;
        defer self.a.free(tri.indices);
        const base: u32 = @intCast(verts.items.len);
        var i: usize = 0;
        while (i < tri.verts.len) : (i += 2) {
            try verts.append(arena, vertexOf(op, .{ tri.verts[i], tri.verts[i + 1] }, .{ 0, 0 }));
        }
        for (tri.indices) |idx| try indices.append(arena, base + idx);
    }

    /// Expand a polyline into quads. The width is in REFERENCE PIXELS and goes
    /// into the local offset, not the world position, so a line keeps its screen
    /// width at every zoom without re-tessellating.
    ///
    /// A stroke is always MAP-ALIGNED. The offset below is the segment's normal
    /// taken in WORLD space, and the host applies the offset AFTER the
    /// projection; a rotated view turns the segment but would leave the offset
    /// where it was, so the quad shears and the drawn width falls to
    /// |cos(rotation)| of the pen — faint at 45 degrees and ZERO at 90, which
    /// erased every coastline, every depth contour and the base line of every
    /// complex linestyle in a course-up view. Setting map_align makes the host
    /// turn the offset by the same angle as the segment, so the normal stays a
    /// normal at every heading.
    fn emitStroke(_: *GpuSurface, arena: Allocator, verts: *std.ArrayList(Vertex), indices: *std.ArrayList(u32), op_in: Op, lines: []const []const rs.TilePoint, half_w: f32) !void {
        var op = op_in;
        op.map_align = 1;
        for (lines) |line| {
            if (line.len < 2) continue;
            var i: usize = 0;
            while (i + 1 < line.len) : (i += 1) {
                const a = opWorld(op, line[i]);
                const b = opWorld(op, line[i + 1]);
                var dx = b[0] - a[0];
                var dy = b[1] - a[1];
                const len = @sqrt(dx * dx + dy * dy);
                if (len == 0) continue;
                dx /= len;
                dy /= len;
                // Normal in the CHART's frame: the segment direction is a world
                // direction and the offset is applied post-projection, so the
                // host turns it by the view rotation (map_align above). Exact
                // only for a uniform scale — which web-mercator is, locally.
                const nx = -dy * half_w;
                const ny = dx * half_w;
                const base: u32 = @intCast(verts.items.len);
                try verts.append(arena, vertexOf(op, a, .{ nx, ny }));
                try verts.append(arena, vertexOf(op, a, .{ -nx, -ny }));
                try verts.append(arena, vertexOf(op, b, .{ nx, ny }));
                try verts.append(arena, vertexOf(op, b, .{ -nx, -ny }));
                for ([_]u32{ 0, 1, 2, 1, 3, 2 }) |k| try indices.append(arena, base + k);
            }
        }
    }

    fn emitMarkGeom(self: *GpuSurface, arena: Allocator, verts: *std.ArrayList(Vertex), indices: *std.ArrayList(u32), op: Op, anchor: rs.TilePoint, rings: []const []const [2]f32, rule: tess.Rule) !void {
        const tri = (try self.tessellator.run(rings, rule)) orelse return;
        defer self.a.free(tri.indices);
        const w = opWorld(op, anchor);
        const base: u32 = @intCast(verts.items.len);
        var i: usize = 0;
        while (i < tri.verts.len) : (i += 2) {
            // The whole outline rides the anchor's world position; the outline
            // itself is the local px offset.
            try verts.append(arena, vertexOf(op, w, .{ tri.verts[i], tri.verts[i + 1] }));
        }
        for (tri.indices) |idx| try indices.append(arena, base + idx);
    }
};

/// Concatenate several already-built scenes into one, re-sorted into a single
/// paint order. This is how a whole-view scene is assembled from CACHED per-tile
/// geometry scenes without re-tessellating: the expensive work (portray +
/// tessellate) happened once per tile; this is memcpy + an offset fixup + a sort.
/// Everything is copied into `arena`, so the result is independent of the input
/// scenes' lifetimes (a cached tile may be evicted after).
pub fn assemble(arena: Allocator, scratch: Allocator, scenes: []const Scene) !Scene {
    // Working lists grow in `scratch` (stale growth copies die with it); only
    // the final slices are duped into `arena` — see GpuSurface.build.
    var verts = std.ArrayList(Vertex).empty;
    var indices = std.ArrayList(u32).empty;
    var quads = std.ArrayList(Quad).empty;
    var ranges = std.ArrayList(Range).empty;
    var patterns = std.ArrayList(PatternCell).empty;
    // Reserve the EXACT totals up front. `scratch` is an arena, where growing by
    // doubling STRANDS every intermediate buffer — a 400k-vertex view re-copied
    // and abandoned its whole vertex stream a dozen times over, which made this
    // concat the largest single memcpy site in the device profile. Every size is
    // known before the first append, so nothing here needs to grow at all.
    {
        var nv: usize = 0;
        var ni: usize = 0;
        var nq: usize = 0;
        var nr: usize = 0;
        var np: usize = 0;
        for (scenes) |s| {
            nv += s.vertices.len;
            ni += s.indices.len;
            nq += s.quads.len;
            nr += s.ranges.len;
            np += s.patterns.len;
        }
        try verts.ensureTotalCapacityPrecise(scratch, nv);
        try indices.ensureTotalCapacityPrecise(scratch, ni);
        try quads.ensureTotalCapacityPrecise(scratch, nq);
        try ranges.ensureTotalCapacityPrecise(scratch, nr);
        try patterns.ensureTotalCapacityPrecise(scratch, np);
    }
    for (scenes) |s| {
        const vbase: u32 = @intCast(verts.items.len);
        const ibase: u32 = @intCast(indices.items.len);
        const qbase: u32 = @intCast(quads.items.len);
        const pbase: u32 = @intCast(patterns.items.len);
        try verts.appendSlice(scratch, s.vertices);
        for (s.indices) |idx| try indices.append(scratch, idx + vbase);
        try quads.appendSlice(scratch, s.quads);
        // Pattern pixels live in the source scene's arena; copy them so the result
        // outlives it (straight into `arena` — pixels are duped exactly once).
        for (s.patterns) |cell| try patterns.append(scratch, .{ .w = cell.w, .h = cell.h, .rgba = try arena.dupe(u8, cell.rgba) });
        for (s.ranges) |r| {
            var nr = r;
            nr.first = r.first + (if (r.prim == .triangles) ibase else qbase);
            if (r.pattern != NO_PATTERN) nr.pattern = r.pattern + pbase;
            try ranges.append(scratch, nr);
        }
    }
    // Cross-tile paint order: one global STABLE sort by the engine's key (ties
    // keep tile order, so the layout below is deterministic).
    std.sort.block(Range, ranges.items, {}, struct {
        fn lt(_: void, a: Range, b: Range) bool {
            return a.paint_key < b.paint_key;
        }
    }.lt);
    // Re-lay the index and quad streams IN SORTED RANGE ORDER, so ranges that
    // draw identically sit contiguously and a host can merge whole paint bands
    // into single draw calls. Without this, the global sort interleaves tiles
    // and same-band ranges land at scattered offsets — a phone-measured
    // frame-rate cap of thousands of draws where dozens suffice. One extra
    // linear copy, on the build thread.
    var indices2 = try scratch.alloc(u32, indices.items.len);
    var quads2 = try scratch.alloc(Quad, quads.items.len);
    var ipos: u32 = 0;
    var qpos: u32 = 0;
    for (ranges.items) |*r| {
        if (r.prim == .triangles) {
            @memcpy(indices2[ipos..][0..r.count], indices.items[r.first..][0..r.count]);
            r.first = ipos;
            ipos += r.count;
        } else {
            @memcpy(quads2[qpos..][0..r.count], quads.items[r.first..][0..r.count]);
            r.first = qpos;
            qpos += r.count;
        }
    }
    // Whole-view paint-order depth, per RANGE (overwrites the per-tile values:
    // the global sort interleaved tiles). Later paint = closer; see Vertex.depth.
    const nr = ranges.items.len;
    for (ranges.items, 0..) |r, i| {
        const d: f32 = @floatCast(@as(f64, @floatFromInt(nr - i)) / @as(f64, @floatFromInt(nr + 1)));
        if (r.prim == .triangles) {
            for (indices2[r.first..][0..r.count]) |idx| verts.items[idx].depth = d;
        } else {
            for (quads2[r.first..][0..r.count]) |*q| q.depth = d;
        }
    }
    return .{
        .vertices = try arena.dupe(Vertex, verts.items),
        .indices = try arena.dupe(u32, indices2[0..ipos]),
        .quads = try arena.dupe(Quad, quads2[0..qpos]),
        .ranges = try arena.dupe(Range, ranges.items),
        .patterns = try arena.dupe(PatternCell, patterns.items),
    };
}

/// Declutter a whole view's cached label CANDIDATES and pack the survivors into a
/// draw-ready scene. This is the per-frame label cost: box each candidate at the
/// live view zoom (its geometry is already shaped), rank the pool, emit. No
/// re-shaping — that happened once, per tile, and was cached. `scratch` holds the
/// pool; the result lives in `arena`.
pub fn assembleLabels(arena: Allocator, scratch: Allocator, cands: []const LabelCandidate, view_zoom: f64, view_lat: f64, ignore_scamin: bool) !Scene {
    var pool = dc.Pool{};
    defer pool.deinit(scratch);
    // Fill-down symbols pool separately: symbols compete only with symbols
    // (see declutter's header), and only true overlap suppresses (repeat 0).
    var spool = dc.Pool{};
    defer spool.deinit(scratch);
    const s: f64 = 256.0 * std.math.exp2(view_zoom);
    const scale = resolve.Scale.at(view_zoom, view_lat);

    var ids = std.ArrayList(usize).empty;
    defer ids.deinit(scratch);
    var sids = std.ArrayList(usize).empty;
    defer sids.deinit(scratch);
    for (cands, 0..) |c, i| {
        // SCAMIN at the scale of the view — base category (0) is never hidden (S-52).
        if (!ignore_scamin and c.disp_cat != 0 and c.scamin > 0 and
            // Saturating: the SCAMIN comes from the tile.
            !scale.shows(numcast.satInt(i64, c.scamin))) continue;
        // A contour value whose visible piece is too short to carry a legible run
        // at this zoom drops before the pool ranks it (mirrors the vector path).
        if (c.gate_world_len > 0 and @as(f64, c.gate_world_len) * s < LEGIBLE_PX) continue;
        const ax = @as(f64, c.ax) * s;
        const ay = @as(f64, c.ay) * s;
        const box = dc.Box{
            .x0 = ax + c.bx0,
            .y0 = ay + c.by0,
            .x1 = ax + c.bx1,
            .y1 = ay + c.by1,
        };
        if (c.is_symbol) {
            try spool.addSymbol(scratch, sids.items.len, c.sym_priority, box);
            try sids.append(scratch, i);
        } else {
            try pool.addLine(scratch, ids.items.len, c.group, c.cls, c.text, box, .{ .x = ax, .y = ay, .dy_mm = c.dy_mm, .column = c.column });
            try ids.append(scratch, i);
        }
    }
    var kept = try pool.resolve(scratch, dc.REPEAT_PX);
    defer kept.deinit(scratch);
    var skept = try spool.resolve(scratch, 0);
    defer skept.deinit(scratch);

    var verts = std.ArrayList(Vertex).empty;
    var indices = std.ArrayList(u32).empty;
    var quads = std.ArrayList(Quad).empty;
    var ranges = std.ArrayList(Range).empty;
    for (sids.items, 0..) |ci, pool_id| {
        if (!skept.has(pool_id)) continue;
        const c = cands[ci];
        if (c.quads.len == 0) continue;
        const first = quads.items.len;
        try quads.appendSlice(arena, c.quads);
        // Kept symbols coalesce into one range per (paint, atlas) run — they
        // are contiguous in the quad buffer, so hundreds of one-quad sprites
        // never become hundreds of draw calls.
        if (ranges.items.len > 0) {
            const last = &ranges.items[ranges.items.len - 1];
            if (last.kind == .symbol and last.paint_key == c.paint_key and last.atlas == c.atlas and
                std.mem.eql(u8, &last.color, &c.color) and last.first + last.count == first)
            {
                last.count += @intCast(c.quads.len);
                continue;
            }
        }
        try ranges.append(arena, .{ .first = @intCast(first), .count = @intCast(c.quads.len), .paint_key = c.paint_key, .pattern = NO_PATTERN, .color = c.color, .kind = .symbol, .prim = .quads, .atlas = c.atlas });
    }
    for (ids.items, 0..) |ci, pool_id| {
        if (!kept.has(pool_id)) continue;
        const c = cands[ci];
        if (c.quads.len > 0) {
            const first = quads.items.len;
            try quads.appendSlice(arena, c.quads);
            try ranges.append(arena, .{ .first = @intCast(first), .count = @intCast(c.quads.len), .paint_key = c.paint_key, .pattern = NO_PATTERN, .color = c.color, .kind = .text, .prim = .quads, .atlas = c.atlas });
        }
        if (c.indices.len > 0) {
            const vbase: u32 = @intCast(verts.items.len);
            const first = indices.items.len;
            try verts.appendSlice(arena, c.verts);
            for (c.indices) |idx| try indices.append(arena, idx + vbase);
            try ranges.append(arena, .{ .first = @intCast(first), .count = @intCast(c.indices.len), .paint_key = c.paint_key, .pattern = NO_PATTERN, .color = c.color, .kind = .text, .prim = .triangles, .atlas = .none });
        }
    }
    return .{
        .vertices = try verts.toOwnedSlice(arena),
        .indices = try indices.toOwnedSlice(arena),
        .quads = try quads.toOwnedSlice(arena),
        .ranges = try ranges.toOwnedSlice(arena),
        .patterns = &.{},
    };
}

const testing = std.testing;

test "assembleLabels: fill-down symbols pool by priority; isolated and text untouched" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Two symbols on the SAME anchor (boxes collide): a light (priority 24) must
    // win over a rock (12), which comes first. A third symbol far away is uncontested and must survive with
    // them. A text label overlapping the symbols is a different pool entirely
    // and must also survive.
    const mk = struct {
        const q = [_]Quad{std.mem.zeroes(Quad)};
        const light = blk: {
            var l = q;
            l[0].color[0] = 24;
            break :blk l;
        };
        fn sym(ax: f32, prio: u8) LabelCandidate {
            return .{ .quads = if (prio == 24) &light else &q, .ax = ax, .ay = 0.5, .bx0 = -8, .by0 = -8, .bx1 = 8, .by1 = 8, .scamin = 0, .disp_cat = 1, .color = .{ 255, 255, 255, 255 }, .group = 0, .paint_key = 1, .cls = "X", .text = "", .is_symbol = true, .sym_priority = prio };
        }
    };
    const cands = [_]LabelCandidate{
        mk.sym(0.5, 12),
        mk.sym(0.5, 24),
        mk.sym(0.9, 2),
        .{ .quads = &mk.q, .ax = 0.5, .ay = 0.5, .bx0 = -8, .by0 = -8, .bx1 = 8, .by1 = 8, .scamin = 0, .disp_cat = 1, .color = .{ 255, 255, 255, 255 }, .group = 10, .paint_key = 2, .cls = "T", .text = "name" },
    };
    const scene = try assembleLabels(a, a, &cands, 4.0, 0, false);
    // The light + isolated symbol + the text label = 3 quads; the rock lost its space.
    try testing.expectEqual(@as(usize, 3), scene.quads.len);
    try testing.expectEqual(24, scene.quads[0].color[0]);
    var sym_ranges: usize = 0;
    var text_ranges: usize = 0;
    for (scene.ranges) |r| switch (r.kind) {
        .symbol => sym_ranges += 1,
        .text => text_ranges += 1,
        else => {},
    };
    // The two kept symbols share paint and atlas, so they coalesce into ONE
    // draw range (pooled sprites must not multiply draw calls).
    try testing.expectEqual(@as(usize, 1), sym_ranges);
    try testing.expectEqual(@as(usize, 1), text_ranges);
}

fn testSurface(a: Allocator, colors: *const resolve.Colors, settings: *const resolve.Settings) !GpuSurface {
    var s = try GpuSurface.init(a, colors, .day, settings, 12.0);
    s.tile_scale = 1.0 / 4096.0;
    return s;
}

/// Minimal store for the mark tests: drawSymbol/drawSounding return early
/// without one. Every name resolves to the same 2x2 mm square centred on its
/// pivot, so a test counts glyphs by counting geometry.
const FakeStore = struct {
    square: sym.Symbol,
    const vt = sym.SymbolStore.VTable{ .get = get, .getPattern = getPattern };
    /// Two distinct 2x2 cells, so a test can tell dedup from collapse.
    var cell_a = cv.Pattern{ .w = 2, .h = 2, .rgba = &@as([16]u8, @splat(0xAA)) };
    var cell_b = cv.Pattern{ .w = 2, .h = 2, .rgba = &@as([16]u8, @splat(0xBB)) };
    fn getPattern(_: *anyopaque, name: []const u8, _: f32) ?*const cv.Pattern {
        if (std.mem.eql(u8, name, "NONE")) return null;
        return if (std.mem.eql(u8, name, "DIAMOND1")) &cell_b else &cell_a;
    }
    fn get(ctx: *anyopaque, _: []const u8) ?*const sym.Symbol {
        const self: *@This() = @ptrCast(@alignCast(ctx));
        return &self.square;
    }
    const ring = [_]cv.Point{ .{ .x = -1, .y = -1 }, .{ .x = 1, .y = -1 }, .{ .x = 1, .y = 1 }, .{ .x = -1, .y = 1 } };
    const contours = [_][]const cv.Point{&ring};
    fn make() FakeStore {
        return .{ .square = .{
            .paths = &.{.{ .fill = .{ .r = 10, .g = 20, .b = 30 }, .contours = &contours }},
            .pivot = .{ .x = 0, .y = 0 },
        } };
    }
};

test "gpu: geometry walked across tiles keeps each tile's world position" {
    // Multi-tile placement: a whole-view scene walks many tiles into one
    // surface via setTile, but geometry is buffered tile-local and converted in
    // build(). Using the SURFACE's current tile transform (the LAST tile) at
    // build time instead of each op's own lands every tile's fill on the last
    // tile. Emit a fill in tile (2,10,10) and another in (2,12,10) and check they
    // sit two tile-columns apart, not on top of each other.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    var gs = try GpuSurface.init(a, &colors, .day, &settings, 12.0);
    defer gs.deinit();
    const surf = gs.asSurface();

    const ring = [_]rs.TilePoint{ .{ .x = 0, .y = 0 }, .{ .x = 4096, .y = 0 }, .{ .x = 4096, .y = 4096 }, .{ .x = 0, .y = 4096 } };
    const rings = [_][]const rs.TilePoint{&ring};
    const meta = rs.FeatureMeta{ .class = "DEPARE", .display_priority = 9 };

    gs.setTile(2, 10, 10); // world x in [10/4 .. 11/4] = [2.5 .. 2.75]
    try surf.beginFeature(&meta);
    try surf.fillArea("DEPVS", &rings, null);
    try surf.endFeature();
    gs.setTile(2, 12, 10); // world x in [12/4 .. 13/4] = [3.0 .. 3.25]
    try surf.beginFeature(&meta);
    try surf.fillArea("DEPVS", &rings, null);
    try surf.endFeature();

    const scene = try gs.build(a);
    var min_x: f32 = 1e9;
    var max_x: f32 = -1e9;
    for (scene.vertices) |v| {
        min_x = @min(min_x, v.x);
        max_x = @max(max_x, v.x);
    }
    // Two tiles two columns apart span world x [2.5 .. 3.25], not one tile's
    // 0.25. The collapse bug made every vertex land in one tile.
    try testing.expectApproxEqAbs(@as(f32, 2.5), min_x, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 3.25), max_x, 1e-4);
}

test "gpu: the see-through fills of two tiles meet at the border and do not overlap" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    // The fill of a tile goes 64 units past its border.
    const lo = -tile.BUFFER;
    const hi = tile.EXTENT + tile.BUFFER;
    const ring = [_]rs.TilePoint{ .{ .x = lo, .y = lo }, .{ .x = hi, .y = lo }, .{ .x = hi, .y = hi }, .{ .x = lo, .y = hi } };
    for ([_]struct { token: []const u8, overlap: bool }{
        .{ .token = "TRFCF,0.75", .overlap = false },
        .{ .token = "DEPVS", .overlap = true },
    }) |case| {
        var ends: [2][2]f32 = undefined;
        for (0..2) |i| {
            var gs = try GpuSurface.init(a, &colors, .day, &settings, 12.0);
            defer gs.deinit();
            const surf = gs.asSurface();
            gs.setTile(12, @intCast(1237 + i), 1533);
            try surf.beginFeature(&.{ .class = "TSEZNE" });
            try surf.fillArea(case.token, &.{&ring}, null);
            try surf.endFeature();
            const scene = try gs.build(a);
            try testing.expect(scene.vertices.len >= 4);
            ends[i] = .{ 1, 0 };
            for (scene.vertices) |v| ends[i] = .{ @min(ends[i][0], v.x), @max(ends[i][1], v.x) };
        }
        if (case.overlap) {
            try testing.expect(ends[0][1] > ends[1][0]);
        } else {
            // The same float on the two sides, so no gap and no second layer.
            try testing.expectEqual(ends[0][1], ends[1][0]);
        }
    }
}

test "gpu: ranges come out sorted by paint_key regardless of walk order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    var gs = try testSurface(a, &colors, &settings);
    defer gs.deinit();
    const surf = gs.asSurface();

    const ring = [_]rs.TilePoint{ .{ .x = 0, .y = 0 }, .{ .x = 100, .y = 0 }, .{ .x = 100, .y = 100 } };
    const rings = [_][]const rs.TilePoint{&ring};
    const line = [_]rs.TilePoint{ .{ .x = 0, .y = 0 }, .{ .x = 100, .y = 100 } };
    const lines = [_][]const rs.TilePoint{&line};

    // Walked worst-first: a high-priority line before a low-priority fill.
    const hi = rs.FeatureMeta{ .class = "LIGHTS", .display_priority = 24 };
    try surf.beginFeature(&hi);
    try surf.strokeLine("LITRD", 2.0, .solid, &lines, null);
    try surf.endFeature();

    const lo = rs.FeatureMeta{ .class = "DEPARE", .display_priority = 3 };
    try surf.beginFeature(&lo);
    try surf.fillArea("DEPVS", &rings, null);
    try surf.endFeature();

    const scene = try gs.build(a);
    try testing.expect(scene.ranges.len >= 2);
    var prev: u32 = 0;
    for (scene.ranges) |r| {
        try testing.expect(r.paint_key >= prev);
        prev = r.paint_key;
    }
    // The prio-3 fill draws first even though it was walked second.
    try testing.expectEqual(Kind.area, scene.ranges[0].kind);
    try testing.expectEqual(Kind.line, scene.ranges[scene.ranges.len - 1].kind);
}

test "gpu: a dashed line has its gaps in the scene" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    var gs = try testSurface(a, &colors, &settings);
    defer gs.deinit();
    const surf = gs.asSurface();
    // The width of a tile, 256 px or 67.7 mm, in two segments.
    const line = [_]rs.TilePoint{ .{ .x = 0, .y = 0 }, .{ .x = 1000, .y = 0 }, .{ .x = 4096, .y = 0 } };
    const lines = [_][]const rs.TilePoint{&line};
    for ([_]rs.Dash{ .solid, .dashed, .dotted }, [_]usize{ 1, 13, 38 }, [_]f64{ 0, 3.6, 0.6 }, [_]f64{ 0, 5.4, 1.8 }) |dash, marks, on, period| {
        try surf.beginFeature(&.{ .display_category = 0 });
        try surf.strokeLine("CHBLK", 2.4, dash, &lines, null);
        try surf.endFeature();
        const got = gs.ops.items[gs.ops.items.len - 1].geom.stroke.lines;
        try testing.expectEqual(marks, got.len);
        if (dash == .solid) continue;
        const units = 4096.0 / 256.0 * 96.0 / 25.4; // in one mm
        for (got[0 .. marks - 1], 0..) |run, i| {
            const from: f64 = @floatFromInt(run[0].x);
            const to: f64 = @floatFromInt(run[run.len - 1].x);
            try testing.expectApproxEqAbs(@as(f64, @floatFromInt(i)) * period * units, from, 1);
            try testing.expectApproxEqAbs(on * units, to - from, 1);
        }
    }
    // A line far out of the tile stays one line.
    const far = [_]rs.TilePoint{ .{ .x = 0, .y = 0 }, .{ .x = 1 << 30, .y = 0 } };
    try surf.beginFeature(&.{ .display_category = 0 });
    try surf.strokeLine("CHBLK", 2.4, .dotted, &.{&far}, null);
    try testing.expectEqual(@as(usize, 1), gs.ops.items[gs.ops.items.len - 1].geom.stroke.lines.len);
}

test "gpu: every index is in range and every range is non-empty" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    var gs = try testSurface(a, &colors, &settings);
    defer gs.deinit();
    const surf = gs.asSurface();

    const ring = [_]rs.TilePoint{ .{ .x = 0, .y = 0 }, .{ .x = 100, .y = 0 }, .{ .x = 100, .y = 100 }, .{ .x = 0, .y = 100 } };
    const rings = [_][]const rs.TilePoint{&ring};
    const meta = rs.FeatureMeta{ .class = "DEPARE", .display_priority = 9 };
    try surf.beginFeature(&meta);
    try surf.fillArea("DEPVS", &rings, null);
    try surf.endFeature();

    const scene = try gs.build(a);
    try testing.expect(scene.ranges.len > 0);
    for (scene.indices) |i| try testing.expect(i < scene.vertices.len);
    for (scene.ranges) |r| {
        try testing.expect(r.count > 0);
        try testing.expect(r.first + r.count <= scene.indices.len);
    }
}

test "gpu: a stroke's width lives in the local offset, not the world position" {
    // The property that lets a host re-zoom without asking for a new scene: both
    // ends of a segment share a world position and differ only in local offset.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    var gs = try testSurface(a, &colors, &settings);
    defer gs.deinit();
    const surf = gs.asSurface();

    const line = [_]rs.TilePoint{ .{ .x = 0, .y = 0 }, .{ .x = 100, .y = 0 } };
    const lines = [_][]const rs.TilePoint{&line};
    const meta = rs.FeatureMeta{ .class = "DEPCNT", .display_priority = 15 };
    try surf.beginFeature(&meta);
    try surf.strokeLine("CHBLK", 4.0, .solid, &lines, null);
    try surf.endFeature();

    const scene = try gs.build(a);
    try testing.expectEqual(@as(usize, 4), scene.vertices.len);
    // Vertices 0 and 1 are the same world point, offset opposite ways.
    try testing.expectEqual(scene.vertices[0].x, scene.vertices[1].x);
    try testing.expectEqual(scene.vertices[0].y, scene.vertices[1].y);
    try testing.expectApproxEqAbs(scene.vertices[0].oy, -scene.vertices[1].oy, 1e-6);
    try testing.expect(@abs(scene.vertices[0].oy) > 0);
}

/// The host vertex shader in miniature: the world position goes through the
/// rotated view, and the reference-px offset is added AFTER it — turned by the
/// same rotation only when the vertex is map-aligned. Every backend's shader
/// (Metal, HLSL, SPIR-V) does exactly this, so a scene that reads wrong here
/// reads wrong on all three.
fn shadeToScreen(v: Vertex, rot_rad: f64, world_px: f64) [2]f64 {
    const c = @cos(rot_rad);
    const s = @sin(rot_rad);
    const wx = @as(f64, v.x) * world_px;
    const wy = @as(f64, v.y) * world_px;
    var ox: f64 = v.ox;
    var oy: f64 = v.oy;
    if (v.map_align != 0) {
        ox = @as(f64, v.ox) * c - @as(f64, v.oy) * s;
        oy = @as(f64, v.ox) * s + @as(f64, v.oy) * c;
    }
    return .{ wx * c - wy * s + ox, wx * s + wy * c + oy };
}

test "gpu: a stroke keeps its pen width in a rotated view" {
    // A stroke's half-width offset is a normal taken in WORLD space and applied
    // in SCREEN space. Unless the host turns it with the view, the quad shears
    // as the chart rotates and the drawn width falls to |cos(rotation)| of the
    // pen: half gone at 60 degrees, ALL gone at 90 — coastlines, depth contours
    // and complex-linestyle base lines all vanish in a course-up view while
    // their symbols stay. Measure the width the way the screen sees it, at a
    // full turn of headings.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    var gs = try testSurface(a, &colors, &settings);
    defer gs.deinit();
    const surf = gs.asSurface();

    // Two segments at right angles: whatever the view rotation, one of them is
    // at the worst angle for the other, so no single heading can pass by luck.
    const line = [_]rs.TilePoint{ .{ .x = 0, .y = 0 }, .{ .x = 400, .y = 0 }, .{ .x = 400, .y = 400 } };
    const lines = [_][]const rs.TilePoint{&line};
    const meta = rs.FeatureMeta{ .class = "COALNE", .display_priority = 15 };
    try surf.beginFeature(&meta);
    try surf.strokeLine("CHBLK", 4.0, .solid, &lines, null);
    try surf.endFeature();

    const scene = try gs.build(a);
    try testing.expectEqual(@as(usize, 8), scene.vertices.len); // 2 segments x 4

    const world_px: f64 = 256.0 * 4096.0; // a plausible worldToPx at chart scale
    for ([_]f64{ 0, 30, 45, 60, 90, 135, 180, 225, 270, 315 }) |deg| {
        const rot = deg * std.math.pi / 180.0;
        var seg: usize = 0;
        while (seg < 2) : (seg += 1) {
            const q = seg * 4; // a+n, a-n, b+n, b-n
            const p0 = shadeToScreen(scene.vertices[q + 0], rot, world_px);
            const p1 = shadeToScreen(scene.vertices[q + 1], rot, world_px);
            const p2 = shadeToScreen(scene.vertices[q + 2], rot, world_px);
            // The drawn width is the span PERPENDICULAR to the drawn segment,
            // not the raw distance between the two edges: a sheared quad keeps
            // that distance and still covers no pixels.
            const ex = p2[0] - p0[0];
            const ey = p2[1] - p0[1];
            const elen = @sqrt(ex * ex + ey * ey);
            try testing.expect(elen > 1.0);
            const ux = ex / elen;
            const uy = ey / elen;
            const wx = p1[0] - p0[0];
            const wy = p1[1] - p0[1];
            const along = wx * ux + wy * uy;
            const width = @sqrt(@max(0.0, wx * wx + wy * wy - along * along));
            try testing.expectApproxEqAbs(@as(f64, 4.0), width, 1e-3);
        }
    }
    // The flag the width above depends on, asserted last so a regression
    // reports the width it cost rather than only the bit that was missing.
    for (scene.vertices) |v| try testing.expectEqual(@as(u8, 1), v.map_align);
}

/// Emit one sounding and return its finished scene.
fn soundingScene(a: Allocator, settings: *const resolve.Settings, depth_m: f64) !Scene {
    var colors = try resolve.Colors.init(a, "");
    var gs = try testSurface(a, &colors, settings);
    var fake = FakeStore.make();
    gs.store = .{ .ptr = &fake, .vtable = &FakeStore.vt };
    const surf = gs.asSurface();
    const meta = rs.FeatureMeta{ .class = "SOUNDG", .display_priority = 27 };
    try surf.beginFeature(&meta);
    try surf.drawSounding(depth_m, false, false, .{ .x = 2000, .y = 2000 });
    try surf.endFeature();
    return gs.build(a);
}

test "gpu: a sounding emits one mark per composed SNDFRM glyph" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const settings = resolve.Settings{}; // safety_depth 10 m, metres

    // 4.0 m composes to a single glyph (SOUNDS14); 12.5 m to three (SOUNDG22,
    // SOUNDG11, SOUNDG55 — two integer digits plus the subscript tenth). The
    // digits are what make a sounding a NUMBER rather than one mark, so pin the
    // ratio, not just "something was emitted".
    const one = try soundingScene(a, &settings, 4.0);
    const three = try soundingScene(a, &settings, 12.5);
    try testing.expect(one.vertices.len > 0);
    try testing.expectEqual(one.vertices.len * 3, three.vertices.len);
    try testing.expectEqual(one.indices.len * 3, three.indices.len);
}

test "gpu: a sounding's glyphs coalesce into one sounding-class range" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const settings = resolve.Settings{};

    const scene = try soundingScene(a, &settings, 12.5);
    // Three glyphs, one anchor, one paint_key: one draw, not three.
    try testing.expectEqual(@as(usize, 1), scene.ranges.len);
    try testing.expectEqual(Kind.sounding, scene.ranges[0].kind);
    try testing.expectEqual(paint.key(.sounding, 27, 0, false), scene.ranges[0].paint_key);
    // Every glyph rides the anchor's world position; the digits are local px.
    for (scene.vertices) |v| {
        try testing.expectEqual(scene.vertices[0].x, v.x);
        try testing.expectEqual(scene.vertices[0].y, v.y);
    }
}

test "gpu: a mark's local offset carries the mm->0.01mm factor and the device scale" {
    // The bug this pins: emitMark used `scale` raw. SYMBOL_SCALE is quoted in px
    // per 0.01 mm but symbol contours are mm, so every mark came out 100x too
    // small — and ignored size_scale/device_scale entirely, which this path must
    // apply itself because the host draws the offsets without rescaling them.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    var gs = try testSurface(a, &colors, &settings);
    var fake = FakeStore.make();
    gs.store = .{ .ptr = &fake, .vtable = &FakeStore.vt };
    const surf = gs.asSurface();

    const meta = rs.FeatureMeta{ .class = "WRECKS", .display_priority = 12 };
    try surf.beginFeature(&meta);
    try surf.drawSymbol("BOYLAT13", .{ .x = 2000, .y = 2000 }, 0, sndfrm.SYMBOL_SCALE, false, .point, null);
    try surf.endFeature();

    const scene = try gs.build(a);
    // The square's corner sits 1 mm from the pivot: 1 * SYMBOL_SCALE * 100 px.
    const want: f32 = @floatCast(sndfrm.SYMBOL_SCALE * 100.0);
    var max_ox: f32 = 0;
    for (scene.vertices) |v| max_ox = @max(max_ox, @abs(v.ox));
    try testing.expectApproxEqAbs(want, max_ox, 1e-5);
}

/// A sprite atlas with one 40x20 cell at (10,10) in a 100x50 sheet, for the
/// symbol FakeStore hands out.
fn fakeSprites(a: Allocator, name: []const u8) !SpriteAtlas {
    var at = SpriteAtlas{ .width = 100, .height = 50 };
    try at.cells.put(a, name, .{ .x = 10, .y = 10, .w = 40, .h = 20 });
    return at;
}

test "gpu: a symbol in the atlas draws as a sprite quad, not triangles" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    var gs = try testSurface(a, &colors, &settings);
    var fake = FakeStore.make();
    gs.store = .{ .ptr = &fake, .vtable = &FakeStore.vt };
    var sprites = try fakeSprites(a, "BOYLAT13");
    gs.sprites = &sprites;
    const surf = gs.asSurface();

    const meta = rs.FeatureMeta{ .class = "WRECKS", .display_priority = 12 };
    try surf.beginFeature(&meta);
    try surf.drawSymbol("BOYLAT13", .{ .x = 2000, .y = 2000 }, 0, sndfrm.SYMBOL_SCALE, false, .point, null);
    try surf.endFeature();

    const scene = try gs.build(a);
    // One quad range (6 verts), sampling the sprite atlas — NOT tessellated
    // triangles. This is the whole point: symbols stay antialiased artwork.
    try testing.expectEqual(@as(usize, 1), scene.ranges.len);
    try testing.expectEqual(Prim.quads, scene.ranges[0].prim);
    try testing.expectEqual(AtlasId.sprite, scene.ranges[0].atlas);
    try testing.expectEqual(Kind.symbol, scene.ranges[0].kind);
    try testing.expectEqual(@as(u32, 6), scene.ranges[0].count);
    try testing.expectEqual(@as(usize, 6), scene.quads.len);
    try testing.expectEqual(@as(usize, 0), scene.indices.len); // nothing tessellated

    // The quad's UVs span the cell: [10/100 .. 50/100] x [10/50 .. 30/50].
    var u_lo: f32 = 1;
    var u_hi: f32 = 0;
    for (scene.quads) |q| {
        u_lo = @min(u_lo, q.u);
        u_hi = @max(u_hi, q.u);
        // Every glyph vertex rides the one world anchor.
        try testing.expectEqual(scene.quads[0].x, q.x);
    }
    try testing.expectApproxEqAbs(@as(f32, 0.10), u_lo, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0.50), u_hi, 1e-6);
}

test "gpu: a sounding's glyphs coalesce into one sprite-quad draw" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    var gs = try testSurface(a, &colors, &settings);
    var fake = FakeStore.make();
    gs.store = .{ .ptr = &fake, .vtable = &FakeStore.vt };
    // FakeStore returns the same square for every name, so every composed glyph
    // resolves; give the atlas a catch-all under each name it will ask for.
    var sprites = SpriteAtlas{ .width = 64, .height = 64 };
    for ([_][]const u8{ "SOUNDG21", "SOUNDG12", "SOUNDG55" }) |n| {
        try sprites.cells.put(a, n, .{ .x = 0, .y = 0, .w = 8, .h = 8 });
    }
    gs.sprites = &sprites;
    const surf = gs.asSurface();

    const meta = rs.FeatureMeta{ .class = "SOUNDG", .display_priority = 27 };
    try surf.beginFeature(&meta);
    try surf.drawSounding(12.5, false, false, .{ .x = 2000, .y = 2000 }); // -> 3 glyphs
    try surf.endFeature();

    const scene = try gs.build(a);
    // Three glyph quads, one anchor, one paint_key, one atlas: ONE draw.
    try testing.expectEqual(@as(usize, 1), scene.ranges.len);
    try testing.expectEqual(Prim.quads, scene.ranges[0].prim);
    try testing.expectEqual(Kind.sounding, scene.ranges[0].kind);
    try testing.expectEqual(@as(u32, 18), scene.ranges[0].count); // 3 glyphs * 6
}

test "gpu: sounding_size_scale grows the digits and their spacing together" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const plain = resolve.Settings{};
    const big = resolve.Settings{ .sounding_size_scale = 2.0 };

    const s1 = try soundingScene(a, &plain, 12.5);
    const s2 = try soundingScene(a, &big, 12.5);
    try testing.expectEqual(s1.vertices.len, s2.vertices.len);
    // Uniform 2x on every local offset — the pivot-baked spacing between digits
    // is itself an offset, so it scales with them and a grown sounding cannot
    // collide with itself.
    for (s1.vertices, s2.vertices) |v1, v2| {
        try testing.expectApproxEqAbs(v1.ox * 2.0, v2.ox, 1e-5);
        try testing.expectApproxEqAbs(v1.oy * 2.0, v2.oy, 1e-5);
    }
}

const pat_ring = [_]rs.TilePoint{ .{ .x = 0, .y = 0 }, .{ .x = 100, .y = 0 }, .{ .x = 100, .y = 100 }, .{ .x = 0, .y = 100 } };
const pat_rings = [_][]const rs.TilePoint{&pat_ring};

test "gpu: a pattern fill emits interior geometry plus a cell reference" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    var gs = try testSurface(a, &colors, &settings);
    var fake = FakeStore.make();
    gs.store = .{ .ptr = &fake, .vtable = &FakeStore.vt };
    const surf = gs.asSurface();

    // The fill beneath and the pattern over it: same feature, same priority,
    // ordered by class (area 0 < pattern 1) so the pattern paints on top.
    const meta = rs.FeatureMeta{ .class = "DEPARE", .display_priority = 12 };
    try surf.beginFeature(&meta);
    try surf.fillArea("DEPVS", &pat_rings, null);
    try surf.fillPattern("DRGARE01", &pat_rings);
    try surf.endFeature();

    const scene = try gs.build(a);
    try testing.expectEqual(@as(usize, 2), scene.ranges.len);
    try testing.expectEqual(Kind.area, scene.ranges[0].kind);
    try testing.expectEqual(Kind.pattern, scene.ranges[1].kind);
    // The plain fill carries no cell; the pattern does, and it is real geometry
    // (a host that ignored the interior would draw nothing).
    try testing.expectEqual(NO_PATTERN, scene.ranges[0].pattern);
    try testing.expect(scene.ranges[1].pattern != NO_PATTERN);
    try testing.expect(scene.ranges[1].count > 0);
    try testing.expectEqual(@as(usize, 1), scene.patterns.len);
    try testing.expectEqual(@as(u32, 2), scene.patterns[0].w);
    try testing.expectEqual(@as(usize, 16), scene.patterns[0].rgba.len);
}

test "gpu: identical patterns dedupe to one cell, distinct ones do not merge" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    var gs = try testSurface(a, &colors, &settings);
    var fake = FakeStore.make();
    gs.store = .{ .ptr = &fake, .vtable = &FakeStore.vt };
    const surf = gs.asSurface();

    const meta = rs.FeatureMeta{ .class = "DEPARE", .display_priority = 12 };
    try surf.beginFeature(&meta);
    try surf.fillPattern("DRGARE01", &pat_rings);
    try surf.fillPattern("DRGARE01", &pat_rings); // same cell
    try surf.fillPattern("DIAMOND1", &pat_rings); // different cell
    try surf.endFeature();

    const scene = try gs.build(a);
    // Two textures uploaded, not three: a chart full of one pattern must not
    // upload it once per feature.
    try testing.expectEqual(@as(usize, 2), scene.patterns.len);
    try testing.expectEqual(@as(u8, 0xAA), scene.patterns[0].rgba[0]);
    try testing.expectEqual(@as(u8, 0xBB), scene.patterns[1].rgba[0]);
    // The two DRGARE01 fills coalesce into one draw; DIAMOND1 cannot join them,
    // because coalescing across cells would silently paint one with the other.
    try testing.expectEqual(@as(usize, 2), scene.ranges.len);
    try testing.expectEqual(@as(u32, 0), scene.ranges[0].pattern);
    try testing.expectEqual(@as(u32, 1), scene.ranges[1].pattern);
}

test "gpu: the shallow water pattern is between the water and a zone" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    for ([_]bool{ false, true }) |on| for ([_]f64{ 5, 10 }) |safety| {
        const settings = resolve.Settings{ .shallow_pattern = on, .safety_contour = safety };
        var gs = try testSurface(a, &colors, &settings);
        var fake = FakeStore.make();
        gs.store = .{ .ptr = &fake, .vtable = &FakeStore.vt };
        const surf = gs.asSurface();
        const meta = rs.FeatureMeta{ .class = "DEPARE", .display_priority = 3, .vg = 13030 };
        const range = rs.DepthRange{ .d1 = 5, .d2 = 10 };
        try surf.shallowPattern(&meta, range, &pat_rings);
        try surf.beginFeature(&meta);
        try surf.fillArea("DEPVS", &pat_rings, range);
        try surf.endFeature();
        const scene = try gs.build(a);
        const shows = on and safety == 10; // 5 to 10 m is safe water for a contour of 5 m
        try testing.expectEqual(@as(usize, if (shows) 2 else 1), scene.ranges.len);
        try testing.expectEqual(Kind.area, scene.ranges[0].kind);
        if (!shows) continue;
        try testing.expectEqual(Kind.pattern, scene.ranges[1].kind);
        try testing.expectEqual(paint.key(.pattern, 9, 0, false), scene.ranges[1].paint_key);
    };
}

test "gpu: an unknown pattern name emits nothing rather than an untiled block" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    var gs = try testSurface(a, &colors, &settings);
    var fake = FakeStore.make();
    gs.store = .{ .ptr = &fake, .vtable = &FakeStore.vt };
    const surf = gs.asSurface();

    const meta = rs.FeatureMeta{ .class = "DEPARE", .display_priority = 12 };
    try surf.beginFeature(&meta);
    try surf.fillPattern("NONE", &pat_rings);
    try surf.endFeature();

    const scene = try gs.build(a);
    // A catalogue gap must not become a flat opaque polygon over the chart.
    try testing.expectEqual(@as(usize, 0), scene.ranges.len);
    try testing.expectEqual(@as(usize, 0), scene.patterns.len);
}

test "gpu: a pattern cell survives the store evicting its pixels" {
    // The lifetime trap the pixel path documents: `name` and the cell both point
    // into caches that an eviction can free before build() runs, so the scene
    // must own copies.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    var gs = try testSurface(a, &colors, &settings);
    var fake = FakeStore.make();
    gs.store = .{ .ptr = &fake, .vtable = &FakeStore.vt };
    const surf = gs.asSurface();

    var volatile_name = [_]u8{ 'D', 'R', 'G', 'A', 'R', 'E', '0', '1' };
    const meta = rs.FeatureMeta{ .class = "DEPARE", .display_priority = 12 };
    try surf.beginFeature(&meta);
    try surf.fillPattern(&volatile_name, &pat_rings);
    try surf.endFeature();

    // Evict: scribble over both the name and the cell's pixels.
    volatile_name = [_]u8{ 'X', 'X', 'X', 'X', 'X', 'X', 'X', 'X' };
    FakeStore.cell_a.rgba = &@as([16]u8, @splat(0));

    const scene = try gs.build(a);
    FakeStore.cell_a.rgba = &@as([16]u8, @splat(0xAA)); // restore for other tests
    try testing.expectEqual(@as(usize, 1), scene.patterns.len);
    try testing.expectEqual(@as(u8, 0xAA), scene.patterns[0].rgba[0]);
}

/// A scene holding `n` labels placed by the caller.
const TextFixture = struct {
    gs: GpuSurface,
    /// Zoom 4 against a 4096 extent puts one tile unit on exactly one screen px
    /// (world * 256 * 2^4 == the tile coordinate), so the distances below read
    /// directly against REPEAT_PX and the font metrics.
    fn init(a: Allocator, colors: *const resolve.Colors, settings: *const resolve.Settings) !TextFixture {
        var gs = try GpuSurface.init(a, colors, .day, settings, 4.0);
        gs.tile_scale = 1.0 / 4096.0;
        return .{ .gs = gs };
    }
    fn label(self: *TextFixture, text: []const u8, x: i32, y: i32) !void {
        const surf = self.gs.asSurface();
        const meta = rs.FeatureMeta{ .class = "SEAARE", .display_priority = 3 };
        try surf.beginFeature(&meta);
        const style = rs.TextStyle{ .color = "CHBLK", .font_size = 12, .group = 26 };
        try surf.drawText(text, &style, .{ .x = x, .y = y });
        try surf.endFeature();
    }
    /// The decluttered label scene at the fixture's zoom (the labels-only path).
    fn labelScene(self: *TextFixture, a: Allocator) !Scene {
        const cands = try self.gs.takeCandidates(a);
        return assembleLabels(a, a, cands, 4.0, 0, false);
    }
    /// Geometry + decluttered labels assembled, as renderGpuScene does per view.
    fn full(self: *TextFixture, a: Allocator) !Scene {
        const geom = try self.gs.build(a);
        const labels = try self.labelScene(a);
        return assemble(a, a, &.{ geom, labels });
    }
    /// One label alone: the baseline a crowded scene is measured against.
    fn one(a: Allocator, colors: *const resolve.Colors, settings: *const resolve.Settings, text: []const u8) !Scene {
        var fx = try TextFixture.init(a, colors, settings);
        try fx.label(text, 2000, 2000);
        return fx.labelScene(a);
    }
};

/// A glyph atlas covering printable ASCII — every glyph a fixed EM cell, enough
/// for the SDF layout to place one quad per non-space character.
fn fakeGlyphs(a: Allocator) !GlyphAtlas {
    var at = GlyphAtlas{ .em_px = 32 };
    var cp: u21 = 0x21; // skip space (0x20): the layout emits no quad for it
    while (cp <= 0x7E) : (cp += 1) {
        try at.glyphs.put(a, cp, .{
            .u0 = 0,
            .v0 = 0,
            .u1 = 0.1,
            .v1 = 0.1,
            .off_x = 0.05,
            .off_y = -0.7,
            .w = 0.5,
            .h = 0.7,
            .advance = 0.6,
        });
    }
    return at;
}

test "gpu: a label with a glyph atlas draws as one SDF quad run, not triangles" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    var fx = try TextFixture.init(a, &colors, &settings);
    var glyphs = try fakeGlyphs(a);
    fx.gs.glyphs = &glyphs;
    try fx.label("Annapolis", 2000, 2000); // 9 non-space glyphs

    const scene = try fx.labelScene(a);
    // One text range, sampling the GLYPH atlas as quads — crisp SDF, not filled
    // outline triangles. 9 glyphs * 6 verts, and nothing tessellated.
    try testing.expectEqual(@as(usize, 1), scene.ranges.len);
    try testing.expectEqual(Kind.text, scene.ranges[0].kind);
    try testing.expectEqual(Prim.quads, scene.ranges[0].prim);
    try testing.expectEqual(AtlasId.glyph, scene.ranges[0].atlas);
    try testing.expectEqual(@as(u32, 9 * 6), scene.ranges[0].count);
    try testing.expectEqual(@as(usize, 0), scene.indices.len);
    // The glyph is tinted by the resolved text colour (SDF), and every vertex
    // rides the label's one world anchor.
    for (scene.quads) |q| try testing.expectEqual(scene.quads[0].x, q.x);
}

test "gpu: without a glyph atlas a label still draws, as outline triangles" {
    // The fallback: a host missing the SDF asset must not lose its labels.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    const scene = try TextFixture.one(a, &colors, &settings, "Baltimore");
    try testing.expectEqual(@as(usize, 1), scene.ranges.len);
    try testing.expectEqual(Kind.text, scene.ranges[0].kind);
    try testing.expectEqual(Prim.triangles, scene.ranges[0].prim);
    try testing.expect(scene.indices.len > 0);
    try testing.expectEqual(@as(usize, 0), scene.quads.len);
}

test "gpu: a label becomes text-kind geometry that paints last" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    var fx = try TextFixture.init(a, &colors, &settings);
    const surf = fx.gs.asSurface();

    // A label on a LOW-priority feature and geometry on a much higher one: text
    // is drawn last whatever its feature's priority (S-52 §10.3.4.1), so the
    // label must still land on top.
    const hi = rs.FeatureMeta{ .class = "LIGHTS", .display_priority = 30 };
    const ring = [_]rs.TilePoint{ .{ .x = 0, .y = 0 }, .{ .x = 100, .y = 0 }, .{ .x = 100, .y = 100 } };
    const rings = [_][]const rs.TilePoint{&ring};
    try surf.beginFeature(&hi);
    try surf.fillArea("DEPVS", &rings, null);
    try surf.endFeature();
    try fx.label("Rhode Island", 2000, 2000);

    const scene = try fx.full(a);
    try testing.expectEqual(@as(usize, 2), scene.ranges.len);
    try testing.expectEqual(Kind.text, scene.ranges[scene.ranges.len - 1].kind);
    try testing.expect(scene.ranges[1].count > 0);
    // The glyphs ride the anchor: one world position, outlines as local px.
    const first = scene.ranges[1].first;
    const v0 = scene.vertices[scene.indices[first]];
    for (scene.indices[first .. first + scene.ranges[1].count]) |i| {
        try testing.expectEqual(v0.x, scene.vertices[i].x);
        try testing.expectEqual(v0.y, scene.vertices[i].y);
    }
    try testing.expect(@abs(v0.ox) > 0 or @abs(v0.oy) > 0);
}

test "gpu: colliding labels resolve to one, and the loser emits no geometry" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};

    // Baselines: what one of each label costs on its own. Counting RANGES would
    // not do — two labels that survive coalesce into a single draw call, which is
    // the point of the range packing.
    const alpha = (try TextFixture.one(a, &colors, &settings, "Alpha")).vertices.len;
    const bravo = (try TextFixture.one(a, &colors, &settings, "Bravo")).vertices.len;
    try testing.expect(alpha > 0 and bravo > 0);

    var apart = try TextFixture.init(a, &colors, &settings);
    try apart.label("Alpha", 0, 0);
    try apart.label("Bravo", 5000, 5000); // thousands of px away
    try testing.expectEqual(alpha + bravo, (try apart.labelScene(a)).vertices.len);

    var stacked = try TextFixture.init(a, &colors, &settings);
    try stacked.label("Alpha", 2000, 2000);
    try stacked.label("Bravo", 2000, 2000); // same spot, different text
    // The loser is dropped outright — not emitted transparent, not emitted
    // behind. Alpha wins: peers tie-break on emission order, the SENC sequence.
    try testing.expectEqual(alpha, (try stacked.labelScene(a)).vertices.len);
}

test "gpu: the same label repeated close by is dropped, far away is kept" {
    // The tile-clipping artefact declutter.zig exists to settle: one sea area
    // spanning several tiles is labelled once per tile, and the copies never
    // overlap, so collision alone would happily keep them all.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    const one = (try TextFixture.one(a, &colors, &settings, "Rhode Island")).vertices.len;

    // 200 screen px apart: no overlap, but inside REPEAT_PX (384).
    var near = try TextFixture.init(a, &colors, &settings);
    try near.label("Rhode Island", 2000, 2000);
    try near.label("Rhode Island", 2200, 2000);
    try testing.expectEqual(one, (try near.labelScene(a)).vertices.len);

    // 600 px apart: far enough that the repeat is informative, not redundant.
    var far = try TextFixture.init(a, &colors, &settings);
    try far.label("Rhode Island", 2000, 2000);
    try far.label("Rhode Island", 2600, 2000);
    try testing.expectEqual(one * 2, (try far.labelScene(a)).vertices.len);
}

test "gpu: text_size_scale grows the label and its collision box together" {
    // The property that makes the mariner's text slider safe: if the glyphs grew
    // but the box did not, enlarged labels would overlap on screen while the pool
    // still believed they were clear.
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const plain = resolve.Settings{};
    const big = resolve.Settings{ .text_size_scale = 2.0 };

    const sp_ = try TextFixture.one(a, &colors, &plain, "Annapolis");
    const sb = try TextFixture.one(a, &colors, &big, "Annapolis");
    try testing.expectEqual(sp_.vertices.len, sb.vertices.len);
    for (sp_.vertices, sb.vertices) |v1, v2| {
        try testing.expectApproxEqAbs(v1.ox * 2.0, v2.ox, 1e-4);
        try testing.expectApproxEqAbs(v1.oy * 2.0, v2.oy, 1e-4);
    }

    // And the box scaled with them. A label box is (ascent + descent) * px tall
    // — about 16 px at font 12, 33 px at 2x — so a pair 20 px apart clears at 1x
    // and collides at 2x. Had the box not grown, both would survive at both.
    const ann = sp_.vertices.len;
    const bal = (try TextFixture.one(a, &colors, &plain, "Baltimore")).vertices.len;
    var small = try TextFixture.init(a, &colors, &plain);
    try small.label("Annapolis", 2000, 2000);
    try small.label("Baltimore", 2000, 2020);
    try testing.expectEqual(ann + bal, (try small.labelScene(a)).vertices.len);

    var grown = try TextFixture.init(a, &colors, &big);
    try grown.label("Annapolis", 2000, 2000);
    try grown.label("Baltimore", 2000, 2020);
    try testing.expectEqual(ann, (try grown.labelScene(a)).vertices.len);
}

// ---- ABI layout ------------------------------------------------------------

test "gpu: the C scene structs match their tile57.h layout" {
    // include/tile57.h is hand-maintained, and a host compiles against IT while
    // linking against THIS. A field reordered on one side only is a silent
    // misread — wrong colours, wrong offsets, no error anywhere. These numbers
    // came from a C program compiled against the header (sizeof + offsetof), so
    // a Zig-side change that breaks the C view fails here instead of on a chart.
    try testing.expectEqual(@as(usize, 32), @sizeOf(Vertex));
    try testing.expectEqual(@as(usize, 8), @offsetOf(Vertex, "ox"));
    try testing.expectEqual(@as(usize, 16), @offsetOf(Vertex, "scamin"));
    try testing.expectEqual(@as(usize, 20), @offsetOf(Vertex, "disp_cat"));
    try testing.expectEqual(@as(usize, 21), @offsetOf(Vertex, "map_align"));
    try testing.expectEqual(@as(usize, 24), @offsetOf(Vertex, "color"));
    try testing.expectEqual(@as(usize, 28), @offsetOf(Vertex, "depth"));
    try testing.expectEqual(@as(usize, 23), @offsetOf(Range, "flags"));

    try testing.expectEqual(@as(usize, 24), @sizeOf(Range));
    try testing.expectEqual(@as(usize, 0), @offsetOf(Range, "first"));
    try testing.expectEqual(@as(usize, 4), @offsetOf(Range, "count"));
    try testing.expectEqual(@as(usize, 8), @offsetOf(Range, "paint_key"));
    try testing.expectEqual(@as(usize, 12), @offsetOf(Range, "pattern"));
    try testing.expectEqual(@as(usize, 16), @offsetOf(Range, "color"));
    try testing.expectEqual(@as(usize, 20), @offsetOf(Range, "kind"));
    try testing.expectEqual(@as(usize, 21), @offsetOf(Range, "prim"));
    try testing.expectEqual(@as(usize, 22), @offsetOf(Range, "atlas"));

    try testing.expectEqual(@as(usize, 44), @sizeOf(Quad));
    try testing.expectEqual(@as(usize, 40), @offsetOf(Quad, "depth"));
    try testing.expectEqual(@as(usize, 16), @offsetOf(Quad, "u"));
    try testing.expectEqual(@as(usize, 24), @offsetOf(Quad, "color"));
    try testing.expectEqual(@as(usize, 28), @offsetOf(Quad, "weight"));
    try testing.expectEqual(@as(usize, 36), @offsetOf(Quad, "disp_cat"));

    try testing.expectEqual(@as(usize, 24), @sizeOf(CPattern));
    try testing.expectEqual(@as(usize, 8), @offsetOf(CPattern, "rgba"));
    try testing.expectEqual(@as(usize, 16), @offsetOf(CPattern, "rgba_len"));

    try testing.expectEqual(@as(usize, 88), @sizeOf(CScene));
    try testing.expectEqual(@as(usize, 32), @offsetOf(CScene, "quads"));
    try testing.expectEqual(@as(usize, 80), @offsetOf(CScene, "owner"));

    // The uniform block is read by shaders, not by us, so nothing here would
    // fail if it drifted — pin it. `color` at 96 is what std140 demands (vec4
    // aligns to 16) and what C gives naturally; they agree only by luck of the
    // field order above, so a reorder must break this test loudly.
    try testing.expectEqual(@as(usize, 128), @sizeOf(Uniforms));
    try testing.expectEqual(@as(usize, 64), @offsetOf(Uniforms, "px_to_clip"));
    try testing.expectEqual(@as(usize, 80), @offsetOf(Uniforms, "cat_mask"));
    try testing.expectEqual(@as(usize, 96), @offsetOf(Uniforms, "color"));
    try testing.expectEqual(@as(usize, 112), @offsetOf(Uniforms, "anchor_px"));
    try testing.expectEqual(@as(usize, 120), @offsetOf(Uniforms, "cell_px"));

    // The header's tile57_gpu_kind values ARE paint.Layer — the S-52 class
    // tiebreak order, with pattern between area and line so an area-fill pattern
    // paints over its fill and under its boundary.
    try testing.expectEqual(@as(u8, 0), @backingInt(Kind.area));
    try testing.expectEqual(@as(u8, 1), @backingInt(Kind.pattern));
    try testing.expectEqual(@as(u8, 2), @backingInt(Kind.line));
    try testing.expectEqual(@as(u8, 3), @backingInt(Kind.symbol));
    try testing.expectEqual(@as(u8, 4), @backingInt(Kind.sounding));
    try testing.expectEqual(@as(u8, 5), @backingInt(Kind.text));
    try testing.expectEqual(@as(u32, 0xFFFF_FFFF), NO_PATTERN);
}

test "a tile keeps each object that a view of it can show, and no hatch before its scale (#136)" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var colors = try resolve.Colors.init(a, "");
    const settings = resolve.Settings{};
    const ring = [_]rs.TilePoint{ .{ .x = 0, .y = 0 }, .{ .x = 900, .y = 0 }, .{ .x = 900, .y = 900 } };
    // Rows of zoom 12 at 60 and 70 degrees north, and at 60 degrees south.
    for ([_]struct { y: u32, lat: f64 }{ .{ .y = 1189, .lat = 60 }, .{ .y = 916, .lat = 70 }, .{ .y = 2906, .lat = -60 } }) |row| {
        const scale = resolve.Scale.at(12, row.lat).denom;
        // The limit as a part of the scale of the tile. A view of the tile goes to
        // half its scale number, so a SCAMIN below that is for deeper tiles.
        const Case = struct { part: f64, object: bool, hatch: bool };
        for ([_]Case{
            .{ .part = 1.05, .object = true, .hatch = true },
            .{ .part = 0.95, .object = true, .hatch = false },
            .{ .part = 0.55, .object = true, .hatch = false },
            .{ .part = 0.45, .object = false, .hatch = false },
        }) |c| {
            errdefer std.debug.print("at {d}, part {d}\n", .{ row.lat, c.part });
            const limit: i64 = @intFromFloat(scale * c.part);
            var fake = FakeStore.make();
            var gs = try testSurface(a, &colors, &settings);
            defer gs.deinit();
            gs.store = .{ .ptr = &fake, .vtable = &FakeStore.vt };
            gs.setTile(12, 2000, row.y);
            const surf = gs.asSurface();
            try surf.beginFeature(&.{ .class = "LNDARE", .scamin = limit });
            try surf.fillArea("LANDA", &.{&ring}, null);
            try surf.endFeature();
            try testing.expectEqual(@as(usize, @intFromBool(c.object)), gs.ops.items.len);
            try surf.beginFeature(&.{ .display_category = 0, .overscale = true, .oscl = limit });
            try surf.fillPattern("OVERSC01", &.{&ring});
            try surf.endFeature();
            try testing.expectEqual(@as(usize, @intFromBool(c.hatch)), gs.ops.items.len - @intFromBool(c.object));
            // With a SCAMIN the host hides the hatch, and the tile keeps it as an object.
            // Under ignore_scamin the host hides nothing, and the tile decides again.
            for ([_]bool{ false, true }) |ignore| {
                const live = resolve.Settings{ .ignore_scamin = ignore };
                gs.settings = &live;
                const before = gs.ops.items.len;
                try surf.beginFeature(&.{ .display_category = 0, .overscale = true, .oscl = limit, .scamin = limit });
                try surf.fillPattern("OVERSC01", &.{&ring});
                try surf.endFeature();
                try testing.expectEqual(@as(usize, @intFromBool(if (ignore) c.hatch else c.object)), gs.ops.items.len - before);
            }
            gs.settings = &settings;
        }
    }
}
