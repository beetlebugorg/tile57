# Render surfaces

tile57 draws one view in several forms. Choose the form by who puts the pixels on the screen:

| Form | You get | Calls | Read |
|---|---|---|---|
| Picture | The bytes of a PNG or a PDF | `png`, `pdf` | [Pictures](#pictures) |
| Host surface | Draw calls in map coordinates | `surface`, `tile_surface`, `labels` | [Host surface](#host-surface-vector-callbacks) |
| Canvas | Draw calls in pixels | `canvas` | [Host surface](#host-surface-vector-callbacks) |
| GPU scene | Buffers of triangles for a GPU | `gpu_scene` | [GPU scenes](#draw-ready-gpu-scenes-batched-buffers) |

Each form exists for one chart (`tile57_chart_png`) and for a set of charts (`tile57_compose_png`). Each form draws the same chart: the same colors, symbols, and labels. This page is in C. The [API reference](https://beetlebug.org/tile57/reference/c-render/) has each function in Zig and in C.

## The view

Each call has the same first arguments:

- LON, LAT, and ZOOM are the center and the zoom of a web map. The zoom can be a fraction, such as 14.5.
- WIDTH and HEIGHT are in pixels, from 1 to 16,384.
- M is a [`tile57_mariner`](style.md#the-display-settings) with the display settings. NULL gives the defaults. A new palette, safety contour, display category, or size needs no new bake.

A view past the deepest zoom of an archive draws from its deepest tiles, up to 7 levels. The geometry grows, and the symbols, the lines, and the text keep their size.

## Pictures

`tile57_chart_png` and `tile57_compose_png` give a PNG. `tile57_chart_pdf` and `tile57_compose_pdf` give a vector PDF of one page, where one pixel is one point (1/72 inch). The same input gives the same bytes. [Use the C API in a C program](../guides/c-program.md) has a full program that writes this picture:

![The harbor of Annapolis in the night palette](../img/gen/annapolis-night.png)

## Host surface (vector callbacks)

With a host surface, tile57 calls your functions for each area, line, symbol, and text, in the order to paint them. The coordinates are in the map and not on the screen, so you can keep the result and pan or zoom it with your own transform.

### The smallest program

This program prints the first calls of each kind, to show what a renderer gets. `TILE57` is the folder of the release ([Get the library](../guides/c-program.md#get-the-library)):

```sh
curl -fsSLO https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000
tile57 bake US5MD1MC.000 -o out
```

`calls.c`:

```c
/* calls.c: print the first draw calls of a view, and the count of each kind. */
#include <stdio.h>
#include "tile57.h"

typedef struct { int areas, lines, symbols, texts; } counts;

static void show(int n, const char *kind, const tile57_feature *f, tile57_color c) {
    if (n <= 2)
        printf("%-6s %-6s priority %2d  color #%02x%02x%02x\n", kind, f->cls,
               f->display_priority, TILE57_COLOR_R(c), TILE57_COLOR_G(c), TILE57_COLOR_B(c));
}

static void fill_area(void *ctx, const tile57_feature *f, const tile57_world_rings *rings,
                      tile57_color color, int even_odd) {
    (void)rings; (void)even_odd;
    show(++((counts *)ctx)->areas, "area", f, color);
}

static void stroke_line(void *ctx, const tile57_feature *f, const tile57_world_rings *lines,
                        float width_px, float dash_on, float dash_off, tile57_color color) {
    (void)lines; (void)width_px; (void)dash_on; (void)dash_off;
    show(++((counts *)ctx)->lines, "line", f, color);
}

static void draw_symbol(void *ctx, const tile57_feature *f, tile57_world_point anchor,
                        const tile57_local_rings *rings, tile57_color color, int even_odd,
                        float stroke_w, tile57_rot_align align) {
    (void)anchor; (void)rings; (void)even_odd; (void)stroke_w; (void)align;
    show(++((counts *)ctx)->symbols, "symbol", f, color);
}

static void draw_text_str(void *ctx, const tile57_feature *f, tile57_world_point anchor,
                          float ox_px, float oy_px, const char *text, size_t text_len,
                          float size_px, float rot_deg, tile57_rot_align align,
                          tile57_color color, tile57_color halo, int32_t text_group,
                          int32_t face) {
    (void)anchor; (void)ox_px; (void)oy_px; (void)size_px; (void)rot_deg; (void)align;
    (void)color; (void)halo; (void)text_group; (void)face;
    if (++((counts *)ctx)->texts <= 2)
        printf("text   %-6s priority %2d  \"%.*s\"\n", f->cls, f->display_priority,
               (int)text_len, text);
}

int main(void) {
    tile57_chart *chart = NULL;
    tile57_error err;
    if (tile57_chart_open("out/US5MD1MC/US5MD1MC.pmtiles", &chart, &err) != TILE57_OK) {
        fprintf(stderr, "%s\n", err.message);
        return 1;
    }
    counts n = {0};
    tile57_surface_cb cb = {
        .ctx = &n, .fill_area = fill_area, .stroke_line = stroke_line,
        .draw_symbol = draw_symbol, .draw_text_str = draw_text_str,
    };
    /* Center, zoom, rotation in radians, size in pixels, default settings. */
    if (tile57_chart_surface(chart, -76.48, 38.974, 15, 0, 800, 600, NULL, &cb, &err) != TILE57_OK) {
        fprintf(stderr, "%s\n", err.message);
        return 1;
    }
    printf("%d areas, %d lines, %d symbol parts, %d texts\n", n.areas, n.lines, n.symbols, n.texts);
    tile57_chart_close(chart);
    return 0;
}
```

```console
$ cc -std=c11 -Wall -I "$TILE57/include" calls.c "$TILE57/lib/libtile57.a" -lm -lpthread -o calls
$ ./calls 2>/dev/null
area   DEPARE priority  3  color #61b7ff
...
symbol CTNARE priority  9  color #c045d1
...
text   BRIDGE priority 24  "V.clr  3.3"
...
206 areas, 1106 lines, 916 symbol parts, 57 texts
```

The first area is a depth area (`DEPARE`) in the blue of shallow water. The order of the calls is the [paint order](#paint-order).

### The callbacks

| Callback | Draws | Coordinates |
|---|---|---|
| `fill_area`, `stroke_line` | An area or a line | Web mercator from 0 to 1, with y down: 0, 0 is the northwest corner of the world. |
| `draw_symbol` | One color of a symbol or a sounding | An anchor in web mercator, and an outline around it in reference pixels. |
| `draw_text` | A label as glyph outlines | The same. |
| `draw_text_str` | A label as a UTF-8 string | An anchor, with an offset in pixels. |
| `draw_sprite` | A symbol or a sounding as a name | An anchor and half of the size in pixels. |
| `draw_pattern` | An area with a fill pattern, as a name | Web mercator. |

The rings of an area are one array of points. `ring_starts` has the index of the first point of each ring. `even_odd` tells the fill rule.

The callbacks with a name are optional:

- Set `draw_sprite` and `draw_pattern` when the sprite atlas of [`tile57_bake_sprite_mln`](https://beetlebug.org/tile57/reference/tile57_bake_sprite_mln/) is loaded. tile57 then gives point symbols, soundings, and area patterns by name, and you draw them as quads of the atlas. With NULL, the same features come as vector outlines through `draw_symbol` and as a flat tint.
- Set `draw_text_str` to get each label as a UTF-8 string for an SDF glyph atlas. `face` is 0 for regular, 1 for bold, and 2 for italic. With NULL, the text comes as glyph outlines through `draw_text`.

Each call gets a `tile57_feature`: the S-57 class, SCAMIN, the display priority, plane, and category, and `paint_key`. A host that applies SCAMIN itself must show a feature with the category `TILE57_DISPLAY_BASE` at each zoom: S-52 does not hide that category.

### Rotation and density

ROTATION_RAD is the rotation of the view in radians, clockwise, with 0 at north. Apply it to your own transform. Each call that can turn has an `align`:

- `TILE57_ALIGN_VIEWPORT`: the mark stays upright on the screen, such as a buoy or a name.
- `TILE57_ALIGN_MAP`: the angle is relative to the chart. Add the view rotation, so the mark turns with the chart. ORIENT symbols, the symbols of line styles, and the values of depth contours use this alignment.

tile57 declutters the text before it makes the calls. Symbols and soundings always draw, as S-52 states. The values of depth contours follow their contours.

Give the density of your framebuffer in `m.device_scale`, such as 2.0 on a HiDPI display. The engine sizes text and symbols in reference pixels, and you draw them. With the density, the engine sizes the collision box of each label in the pixels that you paint. If you draw at 2x with a `device_scale` of 1.0, the labels overlap on the screen.

The two text callbacks have `text_group`, the S-52 text group of the label (section 14.5). Group 11 is important text, such as vertical clearances, and it shows whatever the text settings are. Groups 21, 26, and 29 are names, and group 23 is light descriptions. The group belongs to the label, not to the feature: one feature can give a name in group 26 and a clearance in group 11.

### Paint order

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

### Tiles and labels

A map that you can pan makes the geometry one tile at a time, and the labels for the full view:

[`tile57_chart_tile_surface`](https://beetlebug.org/tile57/reference/tile57_chart_tile_surface/) portrays one tile through the same callbacks. It has no rotation argument. The host tessellates a tile one time, north up, and turns it on the GPU at each frame, so a view that turns with the course does not portray or tessellate the tile again. The `align` arguments tell the host which marks to turn with the chart.

`tile57_chart_tile_surface` declutters the labels in each tile only, so a label across the edge of a tile can collide or show twice. To resolve the labels over the whole view, add one call of [`tile57_chart_labels`](https://beetlebug.org/tile57/reference/tile57_chart_labels/), or of `tile57_compose_labels` for a composed set. It puts the labels of each covering tile in one collision pool, and gives only the labels that stay. It uses the callbacks `draw_text_str` or `draw_text`, at the world anchors of `tile57_chart_surface`, and draws no other feature. The host draws the geometry and the symbols from its cache of tiles, then draws this text last.

The call is fast enough for each change of the view. The chart keeps the label candidates of each covering tile: the text, the shape, and the anchor of each label. The zoom and the rotation are not part of this memo, so a pan, a zoom, or a turn over tiles that the chart has seen does no portrayal. A change of the palette or of a mariner setting clears the memo. The memo holds a few hundred tiles, and the chart releases it at close.

[`tile57_render_mlt_tile`](https://beetlebug.org/tile57/reference/tile57_render_mlt_tile/) portrays MLT bytes that you give, such as a tile from a tile server, with no chart open.

The canvas callbacks of [`tile57_chart_canvas`](https://beetlebug.org/tile57/reference/tile57_chart_canvas/) give the same portrayal as draw calls in canvas pixels, with the colors resolved. Use them to paint with the pipeline of the engine and no PNG encode. `tile57_compose_canvas` and `tile57_compose_surface` are the forms for a composed set.

## Draw-ready GPU scenes (batched buffers)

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
2. For each range in order, select a pipeline from `kind`, `prim`, and `atlas`, and draw. A `TILE57_GPU_TRIANGLES` range draws indexed from the flat-color pipeline, or from the pattern pipeline when `pattern` is not `TILE57_GPU_NO_PATTERN`. A `TILE57_GPU_QUADS` range draws 6 vertices for each quad from the sprite pipeline or the SDF pipeline, as `atlas` states.
3. Optionally, draw the ranges with `flags` bit 0 (OPAQUE) first, front to back, with a depth test. Then draw the other ranges in paint order. The `depth` of each vertex encodes the order: a later paint has a smaller depth.

[`tile57_gpu_batch`](https://beetlebug.org/tile57/reference/tile57_gpu_batch/) turns the ranges into draw calls. The header [`tile57.h`](https://github.com/beetlebugorg/tile57/blob/main/include/tile57.h) describes each other field: the tiling of patterns from the world origin, the fields `flip` and `tangent_q` that keep a turned text upright, and the view rotation of `map_align` marks. The rules of [Paint order](#paint-order) apply: the ranges are in that order, so draw them in sequence.
