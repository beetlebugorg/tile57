# Bake: ENC charts to archives

The bake is the import step. Each chart bakes to its own PMTiles archive at its compilation scale. The metadata of the archive has the M_COVR coverage, the compilation scale, and the name of the chart. A [compositor](compose.md) then opens the archives and serves each tile (Z, X, Y) on demand.

## Bake charts

```c
tile57_status tile57_bake_chart_bytes(const char *path, uint8_t **out, size_t *out_len,
                                      tile57_error *err);

tile57_status tile57_bake_charts(const char *const *paths, size_t n, uint32_t workers,
                                 uint8_t **out_bytes, size_t *out_lens,
                                 size_t *out_baked, tile57_error *err);

typedef bool (*tile57_bake_progress)(void *ctx, uint32_t done, uint32_t total);
tile57_status tile57_bake_tree(const char *in_dir, const char *out_dir, uint32_t workers,
                               tile57_bake_progress progress, void *progress_ctx,
                               uint32_t *out_baked, tile57_error *err);
```

- [`tile57_bake_chart_bytes`](https://beetlebug.org/tile57/reference/tile57_bake_chart_bytes/) bakes one `.000` file and its update files to the bytes of an archive. It gives NULL and 0 when the chart gives no tiles.
- [`tile57_bake_charts`](https://beetlebug.org/tile57/reference/tile57_bake_charts/) bakes N charts to N archives in memory, on WORKERS threads.
- [`tile57_bake_tree`](https://beetlebug.org/tile57/reference/tile57_bake_tree/) bakes each `*.000` file below IN_DIR to the same relative path below OUT_DIR, with the extension `.pmtiles` and a file `.sha` beside it. It skips a chart whose archive is as new as the chart and its updates. A second run over a tree with no change bakes nothing and gives `TILE57_OK`.

WORKERS limits the memory. Each thread holds the whole working set of one chart, so give a small count.

The progress callback runs after each chart, from the worker threads. It must be thread-safe. It gives false to stop the bake: the charts in progress finish, and no new chart starts. A stopped bake gives `TILE57_OK`, and `*out_baked` counts the charts that it finished.

## Bake a list or a zip file

```c
typedef void (*tile57_bake_label)(void *ctx, uint32_t index);

tile57_status tile57_bake_files(const char *const *in_paths, const char *const *out_paths,
                                size_t n, uint32_t workers,
                                tile57_bake_progress progress, tile57_bake_label label,
                                void *progress_ctx, uint32_t *out_baked, tile57_error *err);
```

- [`tile57_bake_files`](https://beetlebug.org/tile57/reference/tile57_bake_files/) bakes `in_paths[i]` to `out_paths[i]`. You choose the list and its order. The label callback names each finished chart by its index. The call does not skip a chart that has an archive.
- [`tile57_bake_rasters`](https://beetlebug.org/tile57/reference/tile57_bake_rasters/) bakes BSB/KAP sheets with the same rules. It skips a sheet that it cannot bake. Refer to [Raster charts](../raster-charts.md).
- [`tile57_zip_list`](https://beetlebug.org/tile57/reference/tile57_zip_list/) lists the entries of a zip file as JSON.
- [`tile57_bake_zip`](https://beetlebug.org/tile57/reference/tile57_bake_zip/) bakes each chart of a zip file, as `tile57_bake_tree` does for a folder.
- [`tile57_bake_zip_charts`](https://beetlebug.org/tile57/reference/tile57_bake_zip_charts/) and [`tile57_bake_zip_rasters`](https://beetlebug.org/tile57/reference/tile57_bake_zip_rasters/) bake named entries of a zip file to the paths that you give.
- [`tile57_zip_extract`](https://beetlebug.org/tile57/reference/tile57_zip_extract/) inflates named entries to files, for a file that the engine reads only by its path.

The zip calls inflate each chart when its turn comes. They write no copy of the source to the disk.

## The archive

```c
tile57_status tile57_pmtiles_metadata(const uint8_t *pmtiles, size_t len,
                                      uint8_t **out, size_t *out_len,
                                      tile57_error *err);
```

[`tile57_pmtiles_metadata`](https://beetlebug.org/tile57/reference/tile57_pmtiles_metadata/) gives the metadata JSON of an archive. The bake puts the coverage, the compilation scale, the date, and the name of the chart in the key `coverage`.

Each baked feature has the properties of the pick report: `class` (the object class acronym), `cell` (the name of the source chart), and `s57` (the S-57 attributes as a JSON object). [`tile57_chart_query`](render.md#query-the-features-under-a-point) reads them.

The CLI command `tile57 bake SOURCE -o DIR` writes the same structure: `DIR/STEM/STEM.pmtiles` for each chart, and `DIR/partition.tpart`.

## Read raw S-57 data

These calls read the source data with no handle and no bake, for the import screen of a host:

```c
tile57_status tile57_enc_charts(const char *path, uint8_t **out, size_t *out_len,
                                tile57_error *err);
tile57_status tile57_enc_features(const char *path, const char *classes,
                                  uint8_t **out, size_t *out_len, tile57_error *err);
tile57_status tile57_enc_features_bytes(const uint8_t *base, size_t len,
                                        const char *classes,
                                        uint8_t **out, size_t *out_len, tile57_error *err);
tile57_status tile57_enc_catalog(const uint8_t *catalog_031, size_t len,
                                 uint8_t **out, size_t *out_len, tile57_error *err);
tile57_status tile57_inventory_open(const char *path, tile57_inventory **out,
                                    tile57_error *err);
```

- [`tile57_enc_charts`](https://beetlebug.org/tile57/reference/tile57_enc_charts/) gives the metadata of each chart of a `.000` file or of an ENC_ROOT, as a JSON array.
- [`tile57_enc_features`](https://beetlebug.org/tile57/reference/tile57_enc_features/) gives the features of some object classes, such as `DEPARE,DRGARE`, as GeoJSON. `tile57_enc_features_bytes` reads the bytes of a `.000` file.
- [`tile57_enc_catalog`](https://beetlebug.org/tile57/reference/tile57_enc_catalog/) decodes a `CATALOG.031` file into a JSON array of its CATD entries.
- [`tile57_inventory_open`](https://beetlebug.org/tile57/reference/tile57_inventory_open/) lists the files below a path that look like charts, with the kind, the standard, and the metadata of each.

The CLI has the same readers: `tile57 cells`, `tile57 features`, and `tile57 catalog`.
