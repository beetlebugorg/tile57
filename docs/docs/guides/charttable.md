# Draw the charts with charttable

[charttable](https://beetlebug.org/charttable/) is a map library in C and Zig that draws a MapLibre style on the GPU. With tile57 beside it, a native app has a chart with no browser and no server: tile57 gives the style, the symbols, and the tiles, and charttable draws them. This guide builds a C program that draws the sample chart to a picture. The same calls put the chart in a window.

![Annapolis Harbor, drawn by charttable from the tiles of tile57](../img/charttable-annapolis.webp)

## Build the two libraries

Put the two checkouts beside each other. You need Zig 0.17.1, a C compiler, and a GPU driver. [Getting started](https://beetlebug.org/charttable/getting-started/) of charttable names the driver for each system.

```sh
(cd tile57 && git submodule update --init --recursive && zig build)
(cd charttable && zig build shared)
```

## Bake the chart and the letters

```sh
tile57/zig-out/bin/tile57 bake tile57/bindings/go/testdata/US5MD1MC.000 -o charts
tile57/zig-out/bin/tile57 emit-glyphs -o glyphs
```

The first command writes the archive of the chart. The second one writes the letters of the names on the chart, in ranges of 256 characters. `0-255.pbf` has the Latin letters.

## Write the program

Save this file as `chartview.c`:

```c
/* chartview.c: draw the charts of tile57 with charttable. */
#include <charttable.h>
#include <tile57.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

enum { WIDTH = 1200, HEIGHT = 800 };

typedef struct {
    charttable *map;
    tile57_compose *charts;
    tile57_mariner mariner;
} app;

static tile57_error err;

static void check(int ok, const char *call, const char *why) {
    if (ok) return;
    fprintf(stderr, "%s: %s\n", call, why);
    exit(1);
}
#define CHART(call) check((call) == TILE57_OK, #call, err.message)
#define MAP(call) check((call) >= 0, #call, "an error of charttable")

/* charttable needs a tile, and the compositor makes it. */
static void on_tile(uint64_t id, const char *source, uint32_t z, uint32_t x, uint32_t y, void *user) {
    (void)source;
    app *a = user;
    uint8_t *tile = NULL;
    size_t len = 0;
    int answer = CHARTTABLE_RESOURCE_FAILED;
    if (tile57_compose_tile(a->charts, (uint8_t)z, x, y, &tile, &len, NULL, NULL) == TILE57_OK)
        answer = len ? CHARTTABLE_RESOURCE_OK : CHARTTABLE_RESOURCE_EMPTY;
    charttable_resource_respond(a->map, id, tile, len, answer);
    tile57_free(tile);
}

/* The number of a depth is a run of digit symbols, and no sheet has each run. */
static void on_missing_image(const char *name, void *user) {
    app *a = user;
    uint8_t *rgba = NULL;
    uint32_t w = 0, h = 0;
    tile57_render_symbol_run(NULL, name, 1, a->mariner.scheme, &rgba, &w, &h, NULL);
    if (rgba) charttable_add_image(a->map, name, rgba, w, h, 1);
    tile57_free(rgba);
}

int main(int argc, char **argv) {
    if (argc != 5) return fprintf(stderr, "usage: chartview CHARTS LON LAT ZOOM\n"), 2;
    app a = {0};

    /* The charts. */
    uint32_t count = 0;
    tile57_compose_meta meta;
    CHART(tile57_compose_tree(argv[1], &a.charts, &count, &err));
    tile57_compose_get_meta(a.charts, &meta);
    tile57_compose_set_px_per_tile(a.charts, 512);

    /* The style, from the settings of the mariner. */
    uint8_t *template, *colors, *style;
    size_t template_len, colors_len, style_len;
    tile57_mariner_defaults(&a.mariner);
    a.mariner.soundings = 1; /* the numbers of the depths */
    CHART(tile57_style_template(a.mariner.scheme, "chart/{z}/{x}/{y}", "sprite", "glyphs",
                                meta.min_zoom, meta.max_zoom, TILE57_TILE_TYPE_MLT,
                                &template, &template_len, &err));
    CHART(tile57_colortables_default(&colors, &colors_len, &err));
    CHART(tile57_style_build((char *)template, template_len, &a.mariner, (char *)colors, colors_len,
                             NULL, 0, NULL, 0, 0, &style, &style_len, &err));
    tile57_free(template);
    tile57_free(colors);

    /* The map, with no window. */
    a.map = charttable_open(NULL);
    MAP(charttable_attach_surface(a.map, CHARTTABLE_NATIVE_NONE, NULL, WIDTH, HEIGHT));
    MAP(charttable_set_style_json(a.map, (char *)style, style_len));
    fputs(charttable_style_diagnostics(a.map, NULL), stderr);
    tile57_free(style);

    /* The symbols, the patterns, and the letters. */
    tile57_assets symbols, patterns;
    CHART(tile57_bake_sprite_mln(NULL, 1, a.mariner.scheme, &symbols, &err));
    MAP(charttable_set_sprite(a.map, (char *)symbols.sprite_json, symbols.sprite_json_len,
                              symbols.sprite_png, symbols.sprite_png_len));
    tile57_assets_free(&symbols);
    CHART(tile57_bake_sprite_patterns(NULL, 1, a.mariner.scheme, &patterns, &err));
    MAP(charttable_add_sprite_sheet(a.map, "pat", (char *)patterns.pattern_json,
                                    patterns.pattern_json_len, patterns.pattern_png,
                                    patterns.pattern_png_len));
    tile57_assets_free(&patterns);
    charttable_set_missing_image_callback(a.map, on_missing_image, &a);

    static uint8_t glyphs[1 << 20];
    FILE *f = fopen("glyphs/Noto Sans Regular/0-255.pbf", "rb");
    check(f != NULL, "glyphs", "run tile57 emit-glyphs -o glyphs");
    size_t glyphs_len = fread(glyphs, 1, sizeof glyphs, f);
    fclose(f);
    MAP(charttable_add_glyphs(a.map, glyphs, glyphs_len));

    /* The tiles. */
    charttable_set_resource_provider(a.map, on_tile, &a);
    MAP(charttable_add_source_provided(a.map, "chart"));
    charttable_view view = {.lon = atof(argv[2]), .lat = atof(argv[3]), .zoom = atof(argv[4])};
    charttable_set_view(a.map, &view);
    for (int i = 0; i < 10000 && !charttable_idle(a.map); i++) {
        MAP(charttable_tick(a.map, 1));
        usleep(1000);
    }

    /* The picture. */
    static uint8_t rgba[WIDTH * HEIGHT * 4];
    MAP(charttable_snapshot_rgba(a.map, rgba, sizeof rgba));
    f = fopen("chart.ppm", "wb");
    check(f != NULL, "chart.ppm", "cannot write");
    fprintf(f, "P6\n%d %d\n255\n", WIDTH, HEIGHT);
    for (size_t i = 0; i < WIDTH * HEIGHT; i++) fwrite(rgba + 4 * i, 1, 3, f);
    fclose(f);
    printf("chart.ppm: %u chart(s)\n", count);

    charttable_close(a.map);
    tile57_compose_close(a.charts);
    return 0;
}
```

## Run the program

```sh
cc -I tile57/include -I charttable/include chartview.c tile57/zig-out/lib/libtile57.a \
    -L charttable/zig-out/lib -lcharttable -Wl,-rpath,"$PWD/charttable/zig-out/lib" \
    -lm -lpthread -o chartview
```

```console
$ ./chartview charts -76.48 38.974 14.2 2>/dev/null
chart.ppm: 1 chart(s)
```

The picture at the top of this page is this `chart.ppm`. The two libraries write lines about their work to standard error, and the `2>/dev/null` hides them. Remove it when the program stops: the last line names the call and the cause.

## What each part does

- **The tiles.** charttable opens no URL of a style. It calls `on_tile` for each tile that it needs, and the program answers with [`charttable_resource_respond`](https://beetlebug.org/charttable/reference/charttable_resource_respond/). No tile is an answer too: `CHARTTABLE_RESOURCE_EMPTY` says that no chart is there.
- **The width of a tile.** charttable and MapLibre draw a tile 512 points wide. [`tile57_compose_set_px_per_tile`](https://beetlebug.org/tile57/reference/tile57_compose_set_px_per_tile/) tells the compositor. Without the call, the marks along a line, such as the anchors of an anchorage, stand two times as far apart as they should.
- **The style.** [`tile57_style_template`](https://beetlebug.org/tile57/reference/tile57_style_template/) gives the layers. [`tile57_style_build`](https://beetlebug.org/tile57/reference/tile57_style_build/) puts the settings of the mariner into them, such as the palette and the safety contour. The names of the URLs have no effect here, and the source has the name `chart`.
- **The symbols and the patterns.** The style names the symbols with no prefix and the patterns with the prefix `pat:`. So the patterns come as a second sheet with the name `pat`.
- **The depths.** The number of a depth is a run of digit symbols, and its color depends on the safety depth. charttable asks for each run one time, and [`tile57_render_symbol_run`](https://beetlebug.org/tile57/reference/tile57_render_symbol_run/) draws it. Without `on_missing_image`, a chart has no depth numbers.

## Match the zoom of tile57

A tile of charttable is two times as wide as a tile in the views of tile57. So the zoom 14 of charttable has the scale of zoom 15 in `tile57 png` and `tile57_compose_png`. Subtract 1 from a zoom of tile57 to get the same scale.

## Show the sign of an area in each view

The tile of an area has its sign at one point, near the middle of the area. When the view shows only a corner of a large zone, that point is outside of the view. [`tile57_compose_signs`](https://beetlebug.org/tile57/reference/tile57_compose_signs/) gives the signs that a view lacks, as one tile for the whole world.

1. Put a second source into the template, before `tile57_style_build`:

   ```json
   "signs": {"type": "vector", "tiles": ["signs/{z}/{x}/{y}"], "maxzoom": 0, "encoding": "mlt"}
   ```

2. Add the source with `charttable_add_source_provided(map, "signs")`.
3. Call `tile57_compose_signs` when the view comes to rest. Add 1 to the zoom of charttable.
4. Call `charttable_refresh_source(map, "signs")`, and answer the request for the tile 0/0/0 with the result. When the result is NULL, answer with `CHARTTABLE_RESOURCE_EMPTY`.

All signs are in one tile, so they change in one frame. A sign stays on its place on the ground while the place is in the view.

## Put the chart in a window

- Give your window to `charttable_attach_surface`, and call `charttable_tick` and a draw function for each frame. [Draw in a window of your app](https://beetlebug.org/charttable/guides/embed/) has the steps for each system.
- When the mariner changes a setting, build the style again and set it. The tiles stay the same. For another palette, the two sheets and the runs of the depths need the new colors too.
- On a screen with 2 pixels for each point, bake the sheets and draw the runs of symbols with the pixel ratio 2.
- For a tap on the chart, ask tile57 and not the map: `tile57_compose_query` gives each feature at a point with its S-57 attributes ([Embed tile57 in an app](embed.md#show-the-features-under-a-tap)).
