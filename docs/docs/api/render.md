# Render: the chart handle

A `tile57_chart` is one baked PMTiles archive, open for its metadata and its outputs. It does no composition: the [compositor](compose.md) gives the same outputs for many charts. Open a chart from a path, which maps the file, or from bytes, which the call copies. With a path, a whole chart library can be open and use little memory.

## Open a chart

```c
typedef struct tile57_chart tile57_chart;

tile57_status tile57_chart_open(const char *path, tile57_chart **out, tile57_error *err);
tile57_status tile57_chart_open_bytes(const uint8_t *pmtiles, size_t len,
                                      tile57_chart **out, tile57_error *err);
void tile57_chart_close(tile57_chart *chart);
```

[`tile57_chart_open`](https://beetlebug.org/tile57/reference/tile57_chart_open/) maps the file at PATH. The file must stay in place while the chart is open. [`tile57_chart_open_bytes`](https://beetlebug.org/tile57/reference/tile57_chart_open_bytes/) copies the bytes, such as the output of `tile57_bake_chart_bytes`. [`tile57_chart_close`](https://beetlebug.org/tile57/reference/tile57_chart_close/) releases the chart and its cached tiles. Close each compositor of the chart first.

## The metadata

```c
typedef enum {
    TILE57_TILE_TYPE_MVT = 1, /* Mapbox Vector Tile */
    TILE57_TILE_TYPE_MLT = 2, /* MapLibre Tile (the bake default) */
} tile57_tile_type;

typedef struct {
    uint8_t  min_zoom, max_zoom;
    uint32_t bands;                      /* bitmask of navigational bands present */
    bool     has_bounds; double west, south, east, north;
    bool     has_anchor; double anchor_lat, anchor_lon, anchor_zoom;
    uint8_t  tile_type;                  /* tile57_tile_type */
    int32_t  native_scale;
    bool     is_raster;                  /* tiles are images, not vector tiles */
    uint32_t skipped_cells;
} tile57_info;

void tile57_chart_get_info(tile57_chart *chart, tile57_info *out);
tile57_status tile57_chart_scamin(tile57_chart *chart, int32_t **out, size_t *out_len,
                                  tile57_error *err);
tile57_status tile57_chart_languages(tile57_chart *chart, const char *const **out,
                                     size_t *out_len, tile57_error *err);

typedef struct {
    void *ctx;
    void (*ring)(void *ctx, const double *lonlat, size_t npts);
} tile57_coverage_cb;
tile57_status tile57_chart_coverage(tile57_chart *chart, const tile57_coverage_cb *cb,
                                    tile57_error *err);

tile57_status tile57_chart_tile(tile57_chart *chart, uint8_t z, uint32_t x, uint32_t y,
                                uint8_t **out, size_t *out_len, tile57_error *err);
```

- [`tile57_chart_get_info`](https://beetlebug.org/tile57/reference/tile57_chart_get_info/) gives the zoom range, the bands, the bounds, a start view, the tile encoding, and the compilation scale. When `is_raster` is set, the tiles are pictures, and a vector compositor must skip the archive.
- [`tile57_chart_scamin`](https://beetlebug.org/tile57/reference/tile57_chart_scamin/) gives the distinct SCAMIN denominators of the chart, for `tile57_style_build`. Free the array with `tile57_free`.
- [`tile57_chart_languages`](https://beetlebug.org/tile57/reference/tile57_chart_languages/) gives the label languages of the chart other than English, as ISO 639-2 codes. A compositor borrows its charts, so a host that shows a quilt joins the sets of its charts.
- [`tile57_chart_coverage`](https://beetlebug.org/tile57/reference/tile57_chart_coverage/) gives the M_COVR coverage polygons through a callback.
- [`tile57_chart_tile`](https://beetlebug.org/tile57/reference/tile57_chart_tile/) gives the stored tile at (Z, X, Y), decompressed, with no composition. Use it to write your own compositor.

## Query the features under a point

The S-52 cursor pick gives the features at a point. Give the longitude, the latitude, and the zoom of the view. tile57 replays the tile at that zoom and calls you for each feature at the point: an area that holds the point, a line near the point, or a symbol whose mark covers the point. The pick follows the drawn mark of a buoy or a beacon, which stands above its charted position. Each call gets the S-57 object class acronym, the attributes as JSON, and the name of the source chart.

The zoom of the view decides two things:

- The query gives only the features that show at that zoom. It applies the SCAMIN gate of the renderer.
- The tolerance is a distance on the screen. A buoy is as easy to pick at a small zoom as at a large zoom.

```c
typedef struct {
    void *ctx;
    void (*feature)(void *ctx, const char *cls, size_t cls_len,
                    const char *s57, size_t s57_len,
                    const char *chart, size_t chart_len);
} tile57_query_cb;

tile57_status tile57_chart_query(tile57_chart *chart, double lon, double lat, double zoom,
                                 const tile57_query_cb *cb, tile57_error *err);
tile57_status tile57_s57_report(const char *cls, size_t cls_len,
                                const char *cell, size_t cell_len,
                                const char *attrs, size_t attrs_len,
                                uint8_t **out, size_t *out_len, tile57_error *err);
```

The pointers of a callback are valid only during the call. The attribute JSON comes from the property `s57` of the baked tiles. [`tile57_s57_report`](https://beetlebug.org/tile57/reference/tile57_s57_report/) makes a pick report from the class, the cell, and the attributes: a title, the rows decoded through the S-57 and S-101 catalogues, and the notes.

## Render surfaces

Each render surface draws the same portrayal of the same view. A view is a center, a fractional zoom, and a size in pixels. The engine replays the baked tiles through the S-52 pixel path: it makes one scene from each covering tile, declutters the labels over the whole view, and draws the catalogue symbols as vectors. The surfaces differ in their output: a PNG or a PDF, a stream of draw calls, or GPU buffers.

The mariner settings that can change at run time apply at each call: the colour scheme, the swaps of the safety contour for dangers and soundings, the display categories, SCAMIN, the text groups, and the size scale. The bake fixed the other parts of the portrayal.

WIDTH and HEIGHT are 1 to 16,384. An M of NULL gives the defaults of [`tile57_mariner_defaults`](https://beetlebug.org/tile57/reference/tile57_mariner_defaults/). The [style](style.md) uses the same `tile57_mariner` struct.

### Finished view (PNG / PDF), one chart

The [rendering engine](../rendering.md) draws the view to pixels, or to a PDF of one page. The same input gives the same bytes.

```c
tile57_status tile57_chart_png(tile57_chart *chart, double lon, double lat, double zoom,
                               uint32_t width, uint32_t height,
                               const tile57_mariner *m,
                               uint8_t **out, size_t *out_len, tile57_error *err);
tile57_status tile57_chart_pdf(tile57_chart *chart, double lon, double lat, double zoom,
                               uint32_t width, uint32_t height,
                               const tile57_mariner *m,
                               uint8_t **out, size_t *out_len, tile57_error *err);
```

[`tile57_chart_png`](https://beetlebug.org/tile57/reference/tile57_chart_png/) gives a PNG. [`tile57_chart_pdf`](https://beetlebug.org/tile57/reference/tile57_chart_pdf/) gives a vector PDF: one pixel is one point, at 72 dpi. Free the output with `tile57_free`. `tile57_compose_png` and `tile57_compose_pdf` draw the same view over a whole composed set.

```c
tile57_mariner m;
tile57_mariner_defaults(&m);
m.safety_contour = 5.0;
m.scheme = TILE57_SCHEME_NIGHT;

uint8_t *png = NULL;
size_t len = 0;
if (tile57_chart_png(chart, -76.48, 38.974, 15.1, 1600, 1200, &m, &png, &len, NULL) == TILE57_OK) {
    fwrite(png, 1, len, stdout);
    tile57_free(png);
}
```

### Host surface (vector callbacks)

tile57 can also give the portrayed scene as a stream of draw calls in world space. A GPU host tessellates the stream one time. It then pans and zooms with a change of its own transform at each frame. The symbols and the text keep a fixed size on the screen, and a move of the view needs no new portrayal.

Fill a `tile57_surface_cb` table and give it to [`tile57_chart_surface`](https://beetlebug.org/tile57/reference/tile57_chart_surface/), or to `tile57_compose_surface` for a composed set:

- Area and line geometry is in web mercator, from 0 to 1, with y down.
- A point symbol, a sounding, and a text have a world anchor and an outline in reference pixels.
- Each call gets a `tile57_feature` with the S-57 class, SCAMIN, the display priority, the display plane, the display category, and `paint_key`. A host that applies SCAMIN itself must show a feature with the category `TILE57_DISPLAY_BASE` at each zoom. S-52 does not hide that category with SCAMIN.

ROTATION_RAD is the view rotation in radians, clockwise, with 0 at north. Apply it to your own transform. Each call that can turn has a `tile57_rot_align`:

- `TILE57_ALIGN_VIEWPORT`: the mark stays upright on the screen, such as a buoy or a name.
- `TILE57_ALIGN_MAP`: the angle is relative to the chart. Add the view rotation, so the mark turns with the chart. ORIENT symbols, the symbols of line styles, and the values of depth contours use this alignment.

```c
typedef struct { double x, y; } tile57_world_point;   /* web-mercator 0..1, y down */
typedef struct { float  x, y; } tile57_local_point;   /* anchor-relative reference px */

typedef enum { TILE57_ALIGN_VIEWPORT = 0, TILE57_ALIGN_MAP = 1 } tile57_rot_align;
typedef enum {
    TILE57_DISPLAY_BASE = 0, TILE57_DISPLAY_STANDARD = 1, TILE57_DISPLAY_OTHER = 2
} tile57_display_category;
typedef enum {
    TILE57_PLANE_UNDER_RADAR = 0, TILE57_PLANE_OVER_RADAR = 1
} tile57_display_plane;

typedef struct {
    const char *cls;
    int64_t scamin;
    int32_t display_priority;
    tile57_display_plane display_plane;
    tile57_display_category display_category;
    uint32_t paint_key;
} tile57_feature;

typedef struct {
    void *ctx;
    void (*fill_area)  (void *ctx, const tile57_feature *f, const tile57_world_rings *rings,
                        tile57_color color, int even_odd);
    void (*stroke_line)(void *ctx, const tile57_feature *f, const tile57_world_rings *lines,
                        float width_px, float dash_on, float dash_off, tile57_color color);
    void (*draw_symbol)(void *ctx, const tile57_feature *f, tile57_world_point anchor,
                        const tile57_local_rings *rings, tile57_color color, int even_odd,
                        float stroke_w, tile57_rot_align align);
    void (*draw_text)  (void *ctx, const tile57_feature *f, tile57_world_point anchor,
                        const tile57_local_rings *glyphs, tile57_color color, tile57_color halo,
                        float halo_px, tile57_rot_align align, int32_t text_group);
    void (*draw_sprite)(void *ctx, const tile57_feature *f, const char *name, size_t name_len,
                        tile57_world_point anchor, float rot_deg, tile57_rot_align align,
                        float half_w_px, float half_h_px);
    void (*draw_pattern)(void *ctx, const tile57_feature *f, const char *name, size_t name_len,
                         const tile57_world_rings *rings);
    void (*draw_text_str)(void *ctx, const tile57_feature *f, tile57_world_point anchor,
                          float ox_px, float oy_px, const char *text, size_t text_len,
                          float size_px, float rot_deg, tile57_rot_align align,
                          tile57_color color, tile57_color halo, int32_t text_group,
                          int32_t face);
} tile57_surface_cb;

tile57_status tile57_chart_surface(tile57_chart *chart, double lon, double lat, double zoom,
                                   double rotation_rad,
                                   uint32_t width, uint32_t height,
                                   const tile57_mariner *m,
                                   const tile57_surface_cb *surface, tile57_error *err);
```

The callbacks `draw_sprite`, `draw_pattern`, and `draw_text_str` are optional:

- Set `draw_sprite` and `draw_pattern` when the sprite atlas of [`tile57_bake_sprite_mln`](assets.md) is loaded. tile57 then gives point symbols, soundings, and area patterns by name, and you draw them as quads of the atlas. With NULL, the same features come as vector outlines through `draw_symbol` and as a flat tint.
- Set `draw_text_str` to get each label as a UTF-8 string for an SDF glyph atlas. `face` is 0 for regular, 1 for bold, and 2 for italic. With NULL, the text comes as glyph outlines through `draw_text`.

tile57 declutters the text before it makes the calls. Symbols and soundings always draw, as S-52 states. The values of depth contours follow their contours.

Give the density of your framebuffer in `m.device_scale`, such as 2.0 on a HiDPI display. The engine sizes text and symbols in reference pixels, and you draw them. With the density, the engine sizes the collision box of each label in the pixels that you paint. If you draw at 2x with a `device_scale` of 1.0, the labels overlap on the screen.

The two text callbacks have `text_group`, the S-52 text group of the label (section 14.5). Group 11 is important text, such as vertical clearances, and it shows whatever the text settings are. Groups 21, 26, and 29 are names, and group 23 is light descriptions. The group belongs to the label, not to the feature: one feature can give a name in group 26 and a clearance in group 11.

#### Paint order

The calls come in S-52 paint order. The engine sorts the scene before it calls you, by the rules of the S-52 Presentation Library, section 10.3.4.1:

1. The display plane, when an image or radar is below the chart.
2. `display_priority`. This key applies to points, lines, and areas alike. A light sector arc at priority 24 paints over a wreck symbol at priority 12.
3. The geometry class, only when the priorities are equal: areas, area patterns, lines, point symbols, then soundings.
4. The order of emission, when the keys above are equal.

Text draws last, whatever its priority. Draw the calls in the order that you get them. You need no sort of your own.

That is true only when you keep the order. A GPU renderer often puts the calls in batches by type to switch pipelines less often, and such a batch changes the order.

> [!WARNING]
> Do not put the calls in batches by type and then sort each batch by `display_priority`. That makes the geometry class the main key, so each sprite covers each line whatever the priorities are. Put the calls in batches by `paint_key`, which is the order of the engine as one integer, and draw the batches in ascending order. Do not decode `paint_key`: compare it only. It is less than `TILE57_PAINT_KEY_MAX`.

A host that makes batches for each tile must also keep the order across tiles. Walk the priority bands outside the loop of tiles.

#### Per-tile surface + cross-view labels

```c
tile57_status tile57_chart_tile_surface(tile57_chart *chart, uint8_t z, uint32_t x, uint32_t y,
                                        const tile57_mariner *m,
                                        const tile57_surface_cb *surface, tile57_error *err);
tile57_status tile57_chart_labels(tile57_chart *chart, double lon, double lat, double zoom,
                                  double rotation_rad,
                                  uint32_t width, uint32_t height,
                                  const tile57_mariner *m,
                                  const tile57_surface_cb *surface, tile57_error *err);
tile57_status tile57_render_mlt_tile(const uint8_t *mlt, size_t mlt_len,
                                     uint8_t z, uint32_t x, uint32_t y,
                                     const tile57_mariner *m,
                                     const tile57_surface_cb *surface, tile57_error *err);
```

[`tile57_chart_tile_surface`](https://beetlebug.org/tile57/reference/tile57_chart_tile_surface/) portrays one tile through the same callbacks. It has no rotation argument. The host tessellates a tile one time, north up, and turns it on the GPU at each frame, so a view that turns with the course does not portray or tessellate the tile again. The `align` arguments tell the host which marks to turn with the chart.

`tile57_chart_tile_surface` declutters the labels in each tile only, so a label across a tile seam can collide or show twice. To resolve the labels over the whole view, add one call of [`tile57_chart_labels`](https://beetlebug.org/tile57/reference/tile57_chart_labels/), or of `tile57_compose_labels` for a composed set. It puts the labels of each covering tile in one collision pool, and gives only the labels that stay. It uses the callbacks `draw_text_str` or `draw_text`, at the world anchors of `tile57_chart_surface`, and draws no other feature. The host draws the geometry and the symbols from its cache of tiles, then draws this text last.

The call is fast enough for each change of the view. The chart keeps the label candidates of each covering tile: the text, the shape, and the anchor of each label. The zoom and the rotation are not part of this memo, so a pan, a zoom, or a turn over tiles that the chart has seen does no portrayal. A change of the palette or of a mariner setting clears the memo. The memo holds a few hundred tiles, and the chart releases it at close.

[`tile57_render_mlt_tile`](https://beetlebug.org/tile57/reference/tile57_render_mlt_tile/) portrays MLT bytes that you give, such as a tile from a tile server, with no chart open.

The canvas callbacks of [`tile57_chart_canvas`](https://beetlebug.org/tile57/reference/tile57_chart_canvas/) give the same portrayal as draw calls in canvas pixels, with the colours resolved. Use them to paint with the pipeline of the engine and no PNG encode. `tile57_compose_canvas` and `tile57_compose_surface` are the forms for a composed set.

### Draw-ready GPU scenes (batched buffers)

> [!NOTE]
> This section describes the structs. [GPU rendering](../gpu-rendering.md) describes the whole contract: these buffers, the uniform block, the shaders, `tile57_gpu_batch`, and a frame loop.

The [host surface](#host-surface-vector-callbacks) gives a stream of draw calls in paint order. A GPU host cannot draw that stream as it comes: it must put the calls in batches by pipeline, and a batch changes the order (refer to [Paint order](#paint-order)). The host then needs a tessellator and a copy of the S-52 order rules.

[`tile57_chart_gpu_scene`](https://beetlebug.org/tile57/reference/tile57_chart_gpu_scene/) does that work. It gives the geometry triangulated, in paint order, and in ranges that each draw with one pipeline. Upload the buffers, then draw the ranges in order. The host keeps the work of each frame: the camera, the shaders, and the use of the `scamin` and `disp_cat` gates of each vertex.

```c
typedef struct {
    float x, y;        /* world position, [0,1] */
    float ox, oy;      /* screen-space offset, reference px */
    float scamin;      /* SCAMIN 1:N denominator; 0 = always visible */
    uint8_t disp_cat;  /* 0 base, 1 standard, 2 other */
    uint8_t map_align; /* nonzero = chart-relative: a rotated view must turn it */
    uint8_t _pad[2];
    uint8_t color[4];  /* straight-alpha RGBA, per-vertex */
    float depth;       /* paint-order depth in (0,1): later paint = smaller */
} tile57_gpu_vertex;

typedef struct {
    uint32_t first, count;
    uint32_t paint_key;   /* the engine's paint order; already sorted */
    uint32_t pattern;     /* index into scene.patterns, or TILE57_GPU_NO_PATTERN */
    uint8_t color[4];     /* resolved for the scene's palette */
    uint8_t kind;         /* tile57_gpu_kind */
    uint8_t prim;         /* tile57_gpu_prim: TRIANGLES or QUADS */
    uint8_t atlas;        /* tile57_gpu_atlas */
    uint8_t flags;        /* bit 0: OPAQUE */
} tile57_gpu_range;

typedef struct {
    const tile57_gpu_vertex  *vertices; size_t vertex_count;
    const uint32_t           *indices;  size_t index_count;
    const tile57_gpu_quad    *quads;    size_t quad_count;
    const tile57_gpu_range   *ranges;   size_t range_count;
    const tile57_gpu_pattern *patterns; size_t pattern_count;
    void *owner;
} tile57_gpu_scene;

tile57_status tile57_chart_gpu_scene(tile57_chart *chart, double lon, double lat, double zoom,
                                     uint32_t width, uint32_t height,
                                     const tile57_mariner *m, double pixel_ratio,
                                     tile57_gpu_scene *out, tile57_error *err);
tile57_status tile57_compose_gpu_scene(tile57_compose *compose, double lon, double lat, double zoom,
                                       uint32_t width, uint32_t height,
                                       const tile57_mariner *m, double pixel_ratio,
                                       tile57_gpu_scene *out, tile57_error *err);
void tile57_gpu_scene_free(tile57_gpu_scene *scene);
```

In a vertex, (X, Y) is the world position, and the camera transforms it. (OX, OY) is an offset in reference pixels that the host adds on the screen after the projection: 0 in an area, half the width at a line edge, and the outline of a mark. With this split, a mark keeps a fixed size on the screen while its anchor moves with the chart.

The whole view makes one scene, so the labels declutter across it. The call has no rotation argument. The geometry stays north up, and the host turns each offset with `map_align` set by the view rotation. PIXEL_RATIO is the density of the display. Give the same value to `tile57_bake_sprite_mln` for the atlas that you upload, or the UVs of the sprites do not index it. On `TILE57_OK` you own the scene. Release it with [`tile57_gpu_scene_free`](https://beetlebug.org/tile57/reference/tile57_gpu_scene_free/) after the upload.

To draw a scene:

1. Upload `vertices`, `indices`, and `quads` one time, with the sprite atlas and the glyph atlas.
2. For each range in order, select a pipeline from `kind`, `prim`, and `atlas`, and draw. A `TILE57_GPU_TRIANGLES` range draws indexed from the flat-colour pipeline, or from the pattern pipeline when `pattern` is not `TILE57_GPU_NO_PATTERN`. A `TILE57_GPU_QUADS` range draws 6 vertices for each quad from the sprite pipeline or the SDF pipeline, as `atlas` states.
3. Optionally, draw the ranges with `flags` bit 0 (OPAQUE) first, front to back, with a depth test. Then draw the other ranges in paint order. The `depth` of each vertex encodes the order: a later paint has a smaller depth.

[`tile57_gpu_batch`](https://beetlebug.org/tile57/reference/tile57_gpu_batch/) turns the ranges into draw calls. The header [`tile57.h`](https://github.com/beetlebugorg/tile57/blob/main/include/tile57.h) describes each other field: the tiling of patterns from the world origin, the fields `flip` and `tangent_q` that keep a turned text upright, and the view rotation of `map_align` marks. The rules of [Paint order](#paint-order) apply: the ranges are in that order, so draw them in sequence.
