# Build a MapLibre style

[`tile57_style_build`](https://beetlebug.org/tile57/reference/tile57_style_build/) makes a MapLibre style JSON from three inputs: a style template, the S-52 display settings of the mariner, and the S-52 colour tables. The library has a template and colour tables, so a host needs no file on the disk. The same `tile57_mariner` struct sets the [render surfaces](render.md#render-surfaces).

## The mariner settings

```c
typedef enum { TILE57_SCHEME_DAY=0, TILE57_SCHEME_DUSK=1, TILE57_SCHEME_NIGHT=2 } tile57_scheme;
typedef enum { TILE57_DEPTH_METERS=0, TILE57_DEPTH_FEET=1 } tile57_depth_unit;
typedef enum { TILE57_BOUNDARY_SYMBOLIZED=0, TILE57_BOUNDARY_PLAIN=1 } tile57_boundary_style;

void tile57_mariner_defaults(tile57_mariner *m);
```

Start from [`tile57_mariner_defaults`](https://beetlebug.org/tile57/reference/tile57_mariner_defaults/), then set the fields that your user interface controls. The fields are in `include/tile57.h`:

| Field | Description |
|---|---|
| `scheme` | The colour scheme: day, dusk, or night. |
| `shallow_contour`, `safety_contour`, `deep_contour`, `safety_depth` | The contours and the safety depth, in meters. |
| `four_shade_water` | Four shades of water in place of two. |
| `depth_unit` | Meters or feet for soundings and contour labels. |
| `display_base`, `display_standard`, `display_other` | The S-52 display categories. |
| `data_quality`, `show_inform_callouts`, `show_meta_bounds`, `show_isolated_dangers_shallow` | More layers of S-52 information. The last field shows the isolated dangers in unsafe water, with the category Standard on or off. |
| `boundary_style`, `simplified_points` | Plain or symbolized boundaries, and simplified or paper-chart point symbols. |
| `show_full_sector_lines` | Sector legs to the nominal range of the light. |
| `text_names`, `show_light_descriptions`, `text_other` | The text groups. |
| `official_text` | The labels as the S-101 rules write them: `by` or `bn` before the name of a buoy or a beacon, and the seabed as an abbreviation (`S`). Off, the default, shows the name alone and the seabed in words (`sand`). |
| `date_dependent`, `highlight_date_dependent`, `date_view` | The date filter and the date mark. `date_view` is `YYYYMMDD`, or `today`. With `""` there is no viewing date: each object with dates stays on the chart with the mark `CHDATD01`. The style and each picture (`png`, `pdf`, `canvas`, `surface`, `gpu_scene`) use the same rule. |
| `ignore_scamin` | The switch of S-52 PresLib 10.4.2: no object is hidden by its smallest scale. [Known limitations](../limitations.md#gaps-of-the-display-and-the-style) says which objects the coarse tiles have. |
| `scamin_filter_gate` | A debug switch of the SCAMIN gate. It is not an S-52 setting. |
| `size_scale`, `text_size_scale`, `sounding_size_scale` | Size factors. 0 in the last two means 1.0. |
| `viewing_groups_off`, `viewing_groups_off_len` | The viewing groups that the mariner turned off (S-52 section 14.5). |
| `shallow_pattern` | The pattern `DIAMOND1` on water that is not deeper than the safety contour (S-52 PresLib 10.5.7). Off by default. |
| `north_up` | The view has north up and does not turn. The sign of an area shows only where it lies in its area. In a view that can turn it needs room on each side, so it shows later. Off by default. A picture (`png`, `pdf`) has north up. |
| `show_overscale` | The overscale hatch (S-52 section 10.1.10). |
| `soundings` | 0 follows the display category, 1 always shows soundings, and 2 always hides them. |
| `device_scale` | The device pixels for each reference pixel of the surface outputs. 0 means 1.0. |
| `chart_over_image` | Removes the opaque fills, so a raster chart below shows. Refer to [Raster charts](../raster-charts.md). |
| `preferred_language` | An ISO 639-2 code for the labels, or `""` for the portrayed name. |

## Build a style

```c
tile57_status tile57_colortables_default(uint8_t **out, size_t *out_len,
                                         tile57_error *err);

tile57_status tile57_style_template(tile57_scheme scheme, const char *source_tiles,
                                    const char *sprite, const char *glyphs,
                                    uint32_t minzoom, uint32_t maxzoom,
                                    uint8_t tile_encoding,
                                    uint8_t **out, size_t *out_len, tile57_error *err);

tile57_status tile57_style_build(const char *template_json, size_t template_len,
                                 const tile57_mariner *m,
                                 const char *colortables_json, size_t colortables_len,
                                 const int32_t *enabled_bands, size_t enabled_band_count,
                                 const int32_t *scamin, size_t scamin_count, double scamin_lat,
                                 uint8_t **out, size_t *out_len, tile57_error *err);
```

1. [`tile57_colortables_default`](https://beetlebug.org/tile57/reference/tile57_colortables_default/) gives `colortables.json`: each S-52 colour token with its hex colour for day, dusk, and night.
2. [`tile57_style_template`](https://beetlebug.org/tile57/reference/tile57_style_template/) gives the base template: the layers, the chart source, and the URLs of the sprite and the glyphs. Give the real `minzoom` of the archive, and `tile57_info.tile_type` as TILE_ENCODING. For MLT tiles the source gets `"encoding":"mlt"`, which MapLibre GL JS 5.12 and later decodes.
3. [`tile57_style_build`](https://beetlebug.org/tile57/reference/tile57_style_build/) applies the mariner settings. ENABLED_BANDS NULL shows all bands. SCAMIN is the list of distinct SCAMIN values of the source, from `tile57_chart_scamin`. With the list, the style has one layer for each value with a fractional `minzoom`, at the latitude SCAMIN_LAT.

Free each buffer with `tile57_free`.

```c
uint8_t *ct = NULL, *tpl = NULL, *style = NULL;
size_t ctn = 0, tn = 0, sn = 0;
tile57_mariner m;
tile57_mariner_defaults(&m);

tile57_colortables_default(&ct, &ctn, NULL);
tile57_style_template(TILE57_SCHEME_DAY, "http://localhost:8080/{z}/{x}/{y}",
                      NULL, NULL, 0, 0, TILE57_TILE_TYPE_MLT, &tpl, &tn, NULL);
tile57_style_build((const char *)tpl, tn, &m, (const char *)ct, ctn,
                   NULL, 0, NULL, 0, 0.0, &style, &sn, NULL);

tile57_free(style);
tile57_free(tpl);
tile57_free(ct);
```

## Change a setting with no flicker

```c
tile57_status tile57_style_diff(const char *template_json, size_t template_len,
                                const tile57_mariner *old_m, const tile57_mariner *new_m,
                                const char *colortables_json, size_t colortables_len,
                                const int32_t *enabled_bands, size_t enabled_band_count,
                                const int32_t *scamin, size_t scamin_count, double scamin_lat,
                                uint8_t **out, size_t *out_len, tile57_error *err);
```

[`tile57_style_diff`](https://beetlebug.org/tile57/reference/tile57_style_diff/) gives the smallest list of changes from the style of OLD_M to the style of NEW_M, as a JSON array of `setFilter`, `setPaintProperty`, and `setLayoutProperty` operations. Apply each operation to the map in place. The overlays and the sources stay. A result of `[{"op":"rebuild"}]` means that the two styles have different layers: call `setStyle` with a new style.
