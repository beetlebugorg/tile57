# Embed tile57 in an app

This guide puts tile57 in an application, such as a chartplotter on a phone or a desktop. It lists the decisions and the calls in the order that an app makes them. The calls are those of the C API. The Go, JavaScript, and Tcl bindings have many of them ([Use the bindings](bindings.md)).

## Choose how to draw

The engine gives the chart in four forms. Choose one for the app:

| Form | Calls | Use it when |
|---|---|---|
| Vector tiles and a MapLibre style | `tile57_compose_tile`, `tile57_style_template`, `tile57_style_build` | The app uses MapLibre, or draws with [charttable](charttable.md) and no browser. |
| A GPU scene | `tile57_compose_gpu_scene` | The app draws with Metal, Vulkan, WebGPU, or OpenGL ([GPU rendering](../gpu-rendering.md)). |
| A stream of draw calls | `tile57_compose_canvas`, `tile57_compose_surface` | The app has its own 2D canvas ([Rendering](../rendering.md)). |
| A picture | `tile57_compose_png`, `tile57_compose_pdf` | The app shows or prints a fixed view. |

## Start the engine

The engine needs no start. Its first open or bake fills the read-only tables of the portrayal catalogue. Call `tile57_warmup` on a worker thread at the start of the app, so that the first chart does not wait for them. Threads can open and bake at the same time.

Check the version and the GPU layout of the library against the header of the build of your app: `tile57_version`, and `tile57_abi_gpu_layout` if the app uses the GPU scenes.

## Open the charts of the user with no bake

An app can show the charts of a folder at once. Open each chart file with `tile57_chart_open_tiles`, and give the charts to `tile57_compose_open`:

```c
tile57_set_tiles_memory((size_t)512 << 20);
for (size_t i = 0; i < n; i++)
    if (tile57_chart_open_tiles(paths[i], &charts[count], &err) == TILE57_OK) count++;
    else report_chart(paths[i], err.message);
tile57_compose_open(charts, count, partition_path, &c, &err);
```

- Threads can open charts at the same time.
- The first tile of a chart waits for its rules, so ask for tiles on worker threads.
- When a call of the compositor fails, `tile57_chart_tiles_status` tells which chart failed and why.
- When a chart file changes, close its handle and open it again.

The charts can also stay in the ZIP of the download. Open the ZIP once with `tile57_zip_open`, and each chart with `tile57_zip_open_tiles`, with the name that `tile57_zip_list` gives. Keep the ZIP file at its place while its charts are open.

The next section makes archives of the charts. They open faster and need less memory. A library can have both kinds.

## Bake the charts of the user

Keep the source charts and the baked archives in folders of the app. When the user adds charts, or a download of an update completes, bake them on a worker thread:

```c
uint32_t baked = 0;
tile57_status s = tile57_bake_tree(enc_dir, chart_dir, 2, on_progress, ui_ctx, &baked, &err);
```

- `tile57_bake_tree` is incremental, so the app can call it on each start ([Bake an ENC_ROOT](enc-root.md)).
- Set `workers` low on a phone. Each worker holds the data of one chart.
- The callback `on_progress` runs on the worker threads. It can stop the bake: return false. Use it to show progress, and to stop the bake when the app goes to the background.
- `tile57_bake_zip` bakes a `.zip` download with no extraction.

## Open the library

```c
tile57_compose *c = NULL;
uint32_t charts = 0;
if (tile57_compose_tree(chart_dir, &c, &charts, &err) != TILE57_OK) { /* show err.message */ }
```

- The compositor maps the archives into memory. Do not move or delete an archive while it is open.
- `tile57_compose_skipped` gives the count of charts with no coverage. Tell the user when it is not 0.
- `tile57_compose_get_meta` gives the zoom range and the bounds of the library. Use the bounds for the first view.
- For vector tiles in MapLibre or charttable, call `tile57_compose_set_px_per_tile` with 512: these draw a tile 512 points wide. It sets the distance of the marks along a line, such as the anchors of an anchorage.
- After a new bake, open a new compositor, change to it, and close the old one.

## Draw and move

For each frame or each tile, call the function of the form of step 1. Use these calls to control the camera:

- `tile57_compose_max_zoom_at` gives the deepest zoom with data at a point. Stop the zoom of the camera there.
- `tile57_mariner` holds the display settings of the user ([Portrayal and display settings](../concepts/portrayal.md)). Keep one for the app, and change its fields when the user changes a setting.
- `tile57_mariner_image_dim` gives the dim factor for a satellite or raster image below the chart in the current palette.

## Show the features under a tap

`tile57_compose_query` gives each feature at a point: its S-57 class, its attributes as JSON, and the name of its chart. A symbol counts when its drawn mark covers the point.

```c
static void on_feature(void *ctx, const char *cls, size_t cls_len,
                       const char *s57, size_t s57_len,
                       const char *chart, size_t chart_len) {
    (void)ctx;
    printf("%.*s in %.*s: %.*s\n", (int)cls_len, cls, (int)chart_len, chart,
           (int)s57_len, s57);
}

tile57_query_cb cb = { .ctx = NULL, .feature = on_feature };
tile57_compose_query(c, -76.4725278, 38.9471111, 16, NULL, &cb, &err);
```

On the sample chart, at the buoy Lake Ogleton Buoy 7, this query gives nine features. Two of them:

```text
DEPARE in US5MD1MC: {"DRVAL1":"0","DRVAL2":"1.8"}
BOYLAT in US5MD1MC: {"BOYSHP":"2","CATLAM":"1","COLOUR":"4","OBJNAM":"Lake Ogleton Buoy 7",...}
```

Pass the `tile57_mariner` of the view in place of `NULL`, and the query gives only what the view shows: no feature that a setting hides, and no feature outside its dates.

`tile57_s57_report` turns one result into the rows of a pick report, with the names of the attributes and their values in words.

## Handle memory and threads

- Do not call one handle from two threads at the same time. Two handles are independent. While a compositor serves, do not call the charts that it borrows from another thread.
- Free each buffer that the engine gives with `tile57_free`.
- When the OS sends a memory warning, call `tile57_trim_caches` with no scene build in progress.
- Close the compositor before the charts that it borrows (`tile57_compose_open`). A compositor of `tile57_compose_tree` owns its charts.

## Ship the app

- The library has the S-101 Portrayal Catalogue of the IHO in it. The catalogue has the copyright of the IHO. Put the notices of `THIRD_PARTY_LICENSES.md` in the app.
- tile57 is not a certified ECDIS. Tell the user that the app is not for navigation.
