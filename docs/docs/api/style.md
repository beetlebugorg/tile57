# Build a MapLibre style

A MapLibre map needs a *style*: a JSON document that names the tiles and gives the color and the symbol of each layer. tile57 makes a style that draws its tiles as an S-52 chart, with the display settings of the mariner. When the user changes a setting, the tiles stay and only the style changes.

`tile57 style` writes a style from the command line ([Serve tiles to a web map](../guides/web-map.md)). This page makes one in C, for an app with settings that the user can change.

## The smallest program

`style.c` writes a style with a safety contour of 5 meters. Then it prints the changes that turn the map to the night palette:

`style.c`:

```c
/* style.c: write a MapLibre style, and print the changes to a night style. */
#include <stdio.h>
#include "tile57.h"

int main(void) {
    tile57_error err;
    uint8_t *colors = NULL, *base = NULL, *style = NULL, *changes = NULL;
    size_t colors_len = 0, base_len = 0, style_len = 0, changes_len = 0;

    tile57_mariner day;
    tile57_mariner_defaults(&day);
    day.safety_contour = 5.0;

    if (tile57_colortables_default(&colors, &colors_len, &err) != TILE57_OK ||
        tile57_style_template(TILE57_SCHEME_DAY, "http://localhost:8080/tiles/{z}/{x}/{y}",
                              "http://localhost:8080/assets/sprite-mln",
                              "http://localhost:8080/glyphs/{fontstack}/{range}.pbf",
                              0, 16, TILE57_TILE_TYPE_MLT,
                              &base, &base_len, &err) != TILE57_OK ||
        tile57_style_build((const char *)base, base_len, &day,
                           (const char *)colors, colors_len, NULL, 0, NULL, 0, 0,
                           &style, &style_len, &err) != TILE57_OK) {
        fprintf(stderr, "%s\n", err.message);
        return 1;
    }
    FILE *f = fopen("style.json", "wb");
    if (f) {
        fwrite(style, 1, style_len, f);
        fclose(f);
    }
    printf("style.json: %zu bytes\n", style_len);

    /* The mariner changes the palette to night. */
    tile57_mariner night = day;
    night.scheme = TILE57_SCHEME_NIGHT;
    if (tile57_style_diff((const char *)base, base_len, &day, &night,
                          (const char *)colors, colors_len, NULL, 0, NULL, 0, 0,
                          &changes, &changes_len, &err) != TILE57_OK) {
        fprintf(stderr, "%s\n", err.message);
        return 1;
    }
    printf("%.120s\n", (const char *)changes);

    tile57_free(changes);
    tile57_free(style);
    tile57_free(base);
    tile57_free(colors);
    return 0;
}
```

`TILE57` is the folder of the release ([Get the library](../guides/c-program.md#get-the-library)):

```console
$ cc -std=c11 -Wall -I "$TILE57/include" style.c "$TILE57/lib/libtile57.a" -lm -lpthread -o style
$ ./style
style.json: 448924 bytes
[{"op":"setPaintProperty","layer":"background","property":"background-color","value":"#171e21"},...
```

The program needs no chart and no file: the library has the template and the colors.

## The three steps

1. [`tile57_colortables_default`](https://beetlebug.org/tile57/reference/tile57_colortables_default/) gives the color of each S-52 name for day, dusk, and night.
2. [`tile57_style_template`](https://beetlebug.org/tile57/reference/tile57_style_template/) gives the layers and the addresses. `{z}`, `{x}`, and `{y}` are part of the address: MapLibre replaces them.
3. [`tile57_style_build`](https://beetlebug.org/tile57/reference/tile57_style_build/) applies the settings.

| Argument | Description |
|---|---|
| SPRITE, GLYPHS | The addresses of the symbols and of the fonts. With NULL, the style has no layers of symbols, or no text. `tile57 sprite-mln` and `tile57 emit-glyphs` write the files. |
| MINZOOM | The first zoom of the tiles, from `tile57_info` or `tile57_compose_meta`. MapLibre asks for no tile below it. |
| MAXZOOM | The last zoom of the tiles. 0 means 16. |
| TILE_ENCODING | `TILE57_TILE_TYPE_MLT` for the tiles of a bake. The style then has `"encoding": "mlt"`, which MapLibre GL JS 5.12 and later reads. Without it, the map stays empty. |
| ENABLED_BANDS | The navigational bands to show. NULL shows all. |
| SCAMIN | The scale limits of the chart, from `tile57_chart_scamin`, with the latitude of the chart as SCAMIN_LAT. The style then hides each small feature at the scale that its producer gives ([Scales and zoom levels](../concepts/scales.md#scamin)). With NULL, those features show at each zoom. |

Free each buffer with `tile57_free`.

## Change a setting with no flicker

[`tile57_style_diff`](https://beetlebug.org/tile57/reference/tile57_style_diff/) gives the smallest list of changes between two settings, as the program shows. Each `op` is the name of a function of the MapLibre map. Apply the list in the page:

```js
for (const c of changes) {
  if (c.op === "rebuild") map.setStyle(newStyle);
  else if (c.op === "setFilter") map.setFilter(c.layer, c.value);
  else map[c.op](c.layer, c.property, c.value);
}
```

A list with only `{"op":"rebuild"}` means that the two styles have different layers. Build the new style, and call `setStyle`.

## The display settings

Start from [`tile57_mariner_defaults`](https://beetlebug.org/tile57/reference/tile57_mariner_defaults/), then set the fields that your app controls. A struct of zeros turns most of the chart off. The [render surfaces](render.md) use the same struct. [Portrayal and display settings](../concepts/portrayal.md) shows the effect of the main fields in pictures.

| Field | Description |
|---|---|
| `scheme` | The color scheme: day, dusk, or night. |
| `shallow_contour`, `safety_contour`, `deep_contour`, `safety_depth` | The contours and the safety depth, in meters. |
| `four_shade_water` | Four shades of water in place of two. |
| `depth_unit` | Meters or feet for soundings and contour labels. |
| `display_base`, `display_standard`, `display_other` | The S-52 display categories. |
| `data_quality`, `show_inform_callouts`, `show_meta_bounds`, `show_isolated_dangers_shallow` | More layers of S-52 information. The last field shows the isolated dangers in unsafe water, with the category Standard on or off. |
| `boundary_style`, `simplified_points` | Plain or symbolized boundaries, and simplified or paper-chart point symbols. |
| `show_full_sector_lines` | Sector legs to the nominal range of the light. |
| `text_names`, `show_light_descriptions`, `text_other` | The text groups. |
| `official_text` | The labels as the S-101 rules write them: `by` or `bn` before the name of a buoy or a beacon, and the seabed as an abbreviation (`S`). Off, the default, shows the name alone and the seabed in words (`sand`). |
| `date_dependent`, `highlight_date_dependent`, `date_view` | The date filter and the date mark. `date_view` is `YYYYMMDD`, or `today`. With `""` there is no viewing date: each object with dates stays on the chart with the mark `CHDATD01`. Only the style has the date filter. A picture (`png`, `pdf`) shows each object, with the mark. |
| `ignore_scamin`, `scamin_filter_gate` | Debug switches of the SCAMIN gate. They are not S-52 settings. |
| `size_scale`, `text_size_scale`, `sounding_size_scale` | Size factors. 0 in the last two means 1.0. |
| `viewing_groups_off`, `viewing_groups_off_len` | The viewing groups that the mariner turned off (S-52 section 14.5). |
| `show_overscale` | The overscale hatch (S-52 section 10.1.10). |
| `soundings` | 0 follows the display category, 1 always shows soundings, and 2 always hides them. |
| `device_scale` | The device pixels for each reference pixel of the surface outputs. 0 means 1.0. |
| `chart_over_image` | Removes the opaque fills, so a raster chart below shows. Refer to [Raster charts](../raster-charts.md). |
| `preferred_language` | An ISO 639-2 code for the labels, or `""` for the portrayed name. |
