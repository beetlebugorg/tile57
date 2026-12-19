# Compose: many charts, one chart

A compositor takes many open charts and gives one chart. It builds the ownership partition from the coverage of the charts, or loads it from the file `partition.tpart` beside the archives. At each place, the chart with the largest scale that covers the ground owns it. The compositor then gives the same outputs as one chart: a tile on demand, the views, and the cursor pick.

The compositor borrows the charts: their mapped archives and their decoded coverage. The set of charts is never all in memory, and the charts must stay open until the compositor closes. Open the compositor one time, serve many requests, then close it.

## Open and close

```c
typedef struct tile57_compose tile57_compose;

typedef struct {
    uint8_t min_zoom;
    uint8_t max_zoom;                 /* deepest zoom served (native + one overscale zoom) */
    uint32_t charts;                  /* coverage-carrying charts held */
    double west, south, east, north;  /* union coverage bounds, degrees */
} tile57_compose_meta;

tile57_status tile57_compose_open(tile57_chart *const *charts, size_t n,
                                  tile57_compose **out, tile57_error *err);
tile57_status tile57_compose_tree(const char *dir,
                                  tile57_compose **out, uint32_t *out_chart_count,
                                  tile57_error *err);
void tile57_compose_get_meta(tile57_compose *c, tile57_compose_meta *out);
uint32_t tile57_compose_skipped(tile57_compose *c);
uint8_t tile57_compose_max_zoom_at(tile57_compose *c, double lon, double lat);
void tile57_compose_close(tile57_compose *c);
```

- [`tile57_compose_open`](https://beetlebug.org/tile57/reference/tile57_compose_open/) opens a compositor over N open charts. It skips a chart with no coverage. When no chart has coverage, it gives `TILE57_ERR_UNSUPPORTED`. The partition file needs no argument: the compositor finds it, uses it when it matches the charts, and builds it again when it does not match.
- [`tile57_compose_tree`](https://beetlebug.org/tile57/reference/tile57_compose_tree/) opens each `*.pmtiles` archive below a folder and composes them. This compositor owns its archives, so `tile57_compose_close` releases all of them.
- [`tile57_compose_get_meta`](https://beetlebug.org/tile57/reference/tile57_compose_get_meta/) gives the zoom range and the union of the coverage bounds.
- [`tile57_compose_skipped`](https://beetlebug.org/tile57/reference/tile57_compose_skipped/) gives the count of charts with no usable coverage. A value above 0 means that the quilt has holes.
- [`tile57_compose_max_zoom_at`](https://beetlebug.org/tile57/reference/tile57_compose_max_zoom_at/) gives the deepest zoom of the chart at a point. Limit the zoom of the view to it.
- [`tile57_compose_close`](https://beetlebug.org/tile57/reference/tile57_compose_close/) releases the compositor. Close it before its charts.

## Serve a tile

```c
tile57_status tile57_compose_tile(tile57_compose *c, uint8_t z, uint32_t x, uint32_t y,
                                  uint8_t **out, size_t *out_len, bool *out_owned,
                                  tile57_error *err);
void tile57_compose_set_px_per_tile(tile57_compose *c, uint32_t px_per_tile);
```

[`tile57_compose_tile`](https://beetlebug.org/tile57/reference/tile57_compose_tile/) composes the tile (Z, X, Y) on demand. The result is MLT with no compression, so an HTTP server compresses it for the response. NULL and 0 with `TILE57_OK` means no bytes. Then `*out_owned` tells the two cases apart:

- False: no chart owns the ground. The tile is empty water, and a cache can keep it.
- True: a chart owns the ground but gives nothing. This happens while the bake of that chart runs.

[`tile57_compose_set_px_per_tile`](https://beetlebug.org/tile57/reference/tile57_compose_set_px_per_tile/) sets the width at which you draw a tile: 256 (the default) or 512. It changes the spacing of the symbols of complex line styles in a composed tile.

```c
tile57_chart *charts[2];
tile57_chart_open("out/US5MD1MC/US5MD1MC.pmtiles", &charts[0], NULL);
tile57_chart_open("out/US5MD1MD/US5MD1MD.pmtiles", &charts[1], NULL);

tile57_compose *cmp = NULL;
if (tile57_compose_open(charts, 2, &cmp, NULL) == TILE57_OK) {
    uint8_t *tile = NULL;
    size_t n = 0;
    bool owned = false;
    if (tile57_compose_tile(cmp, 13, 2355, 3131, &tile, &n, &owned, NULL) == TILE57_OK && tile)
        tile57_free(tile);
    tile57_compose_close(cmp);
}
tile57_chart_close(charts[0]);
tile57_chart_close(charts[1]);
```

## Views and the pick

```c
tile57_status tile57_compose_png(tile57_compose *c, double lon, double lat, double zoom,
                                 uint32_t width, uint32_t height, const tile57_mariner *m,
                                 uint8_t **out, size_t *out_len, tile57_error *err);
tile57_status tile57_compose_pdf(tile57_compose *c, double lon, double lat, double zoom,
                                 uint32_t width, uint32_t height, const tile57_mariner *m,
                                 uint8_t **out, size_t *out_len, tile57_error *err);
tile57_status tile57_compose_canvas(tile57_compose *c, double lon, double lat, double zoom,
                                    uint32_t width, uint32_t height, const tile57_mariner *m,
                                    const tile57_canvas_cb *canvas, tile57_error *err);
tile57_status tile57_compose_surface(tile57_compose *c, double lon, double lat, double zoom,
                                     double rotation_rad,
                                     uint32_t width, uint32_t height, const tile57_mariner *m,
                                     const tile57_surface_cb *surface, tile57_error *err);
tile57_status tile57_compose_labels(tile57_compose *c, double lon, double lat, double zoom,
                                    double rotation_rad,
                                    uint32_t width, uint32_t height, const tile57_mariner *m,
                                    const tile57_surface_cb *surface, tile57_error *err);
tile57_status tile57_compose_gpu_scene(tile57_compose *compose, double lon, double lat, double zoom,
                                       uint32_t width, uint32_t height, const tile57_mariner *m,
                                       double pixel_ratio, tile57_gpu_scene *out, tile57_error *err);
tile57_status tile57_compose_query(tile57_compose *c, double lon, double lat, double zoom,
                                   const tile57_query_cb *cb, tile57_error *err);
```

These calls are the outputs of one chart over the whole set. Each covering tile is composed on demand and replayed through the S-52 pixel path. The arguments, the callbacks, and the ownership of the output are those of the [render surfaces](render.md#render-surfaces) of a chart. A compositor of raster charts gives `TILE57_ERR_UNSUPPORTED` from each of these calls.

## The auxiliary files

```c
tile57_status tile57_aux_open(const char *dir, tile57_aux **out, tile57_error *err);
tile57_status tile57_aux_get(tile57_aux *a, const char *name,
                             const uint8_t **bytes, size_t *len,
                             const char **mime, tile57_error *err);
void tile57_aux_close(tile57_aux *a);
```

A feature can name a text file (TXTDSC, NTXTDS) or a picture (PICREP). The bake writes those files beside the archive of the chart, with a manifest `index.json`:

```text
out/US5GU3TC/US5GU3TC.pmtiles
out/US5GU3TC/US299TCA.TXT
out/US5GU3TC/index.json
```

[`tile57_aux_open`](https://beetlebug.org/tile57/reference/tile57_aux_open/) opens the files of a chart folder. It gives NULL with `TILE57_OK` when the chart names no file. [`tile57_aux_get`](https://beetlebug.org/tile57/reference/tile57_aux_get/) gives the bytes and the MIME type of one file, by the name that the feature has. Read the files through these calls and not from the disk, because the layout can change.
