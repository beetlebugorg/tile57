# Embed tile57 in an app

This guide puts a chart library in an app, such as a chartplotter on a phone or a desktop. It starts with a full program that has the parts of each such app: it bakes the charts of the user, opens them as one map, and gives the features under a tap. Then it gives the decisions of a real app, in the order that you make them.

The calls are those of the C API. The Zig, Go, and JavaScript APIs have the same calls ([Use the Zig API](../zig-api.md), [Use the bindings](bindings.md)).

## The smallest app

In an empty folder, make an ENC_ROOT with the sample chart. `TILE57` is the folder of the release ([Get the library](c-program.md#get-the-library)):

```sh
mkdir -p enc/US5MD1MC
cd enc/US5MD1MC
curl -fsSLO https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000
cd ../..
```

`tap.c`:

```c
/* tap.c: print the features under a point of the map. */
#include <stdio.h>
#include "tile57.h"

static void on_feature(void *ctx, const char *cls, size_t cls_len, const char *attrs,
                       size_t attrs_len, const char *chart, size_t chart_len) {
    (void)ctx;
    printf("%.*s in %.*s: %.*s\n", (int)cls_len, cls, (int)chart_len, chart,
           (int)attrs_len, attrs);
}

int main(void) {
    tile57_error err;
    tile57_compose *lib = NULL;
    uint32_t charts = 0;
    tile57_warmup();
    if (tile57_bake_tree("enc", "charts", 2, NULL, NULL, NULL, &err) != TILE57_OK ||
        tile57_compose_tree("charts", &lib, &charts, &err) != TILE57_OK) {
        fprintf(stderr, "%s\n", err.message);
        return 1;
    }
    /* The first view: the center of the library. */
    tile57_compose_meta meta;
    tile57_compose_get_meta(lib, &meta);
    printf("%u chart(s), center %.3f %.3f\n", charts, (meta.west + meta.east) / 2,
           (meta.south + meta.north) / 2);

    /* A tap on the buoy Lake Ogleton Buoy 7, at zoom 16. */
    tile57_query_cb cb = { .ctx = NULL, .feature = on_feature };
    if (tile57_compose_query(lib, -76.4725278, 38.9471111, 16, &cb, &err) != TILE57_OK)
        fprintf(stderr, "%s\n", err.message);
    tile57_compose_close(lib);
    return 0;
}
```

```console
$ cc -std=c11 -Wall -I "$TILE57/include" tap.c "$TILE57/lib/libtile57.a" -lm -lpthread -o tap
$ ./tap 2>/dev/null
1 chart(s), center -76.463 38.962
DEPARE in US5MD1MC: {"DRVAL1":"0","DRVAL2":"1.8"}
...
BOYLAT in US5MD1MC: {"BOYSHP":"2","CATLAM":"1","COLOUR":"4","OBJNAM":"Lake Ogleton Buoy 7",...}
...
```

`DEPARE` and `BOYLAT` are classes of S-57: a depth area and a lateral buoy. The attributes have the codes of S-57: `DRVAL1` and `DRVAL2` are the depths of the area in meters.

## Choose how to draw

The engine gives the map in four forms. Choose one for the app:

| Your app | Form | Calls |
|---|---|---|
| Uses MapLibre | Vector tiles and a style | `tile57_compose_tile`, `tile57_style_build` ([Build a MapLibre style](../api/style.md)) |
| Draws with Metal, Vulkan, WebGPU, or OpenGL | A GPU scene | `tile57_compose_gpu_scene` ([GPU rendering](../gpu-rendering.md)) |
| Has its own 2D canvas | A stream of draw calls | `tile57_compose_surface`, `tile57_compose_canvas` ([Render surfaces](../api/render.md)) |
| Shows or prints a fixed view | A picture | `tile57_compose_png`, `tile57_compose_pdf` ([Render PNG and PDF](render-images.md)) |

## Start the engine

Call `tile57_warmup` one time on the main thread, before another thread opens or bakes a chart. If the app uses GPU scenes, also compare `tile57_abi_gpu_layout()` with the layout of your shaders ([Rules of the GPU path](../gpu-rendering.md#rules-of-the-gpu-path)).

## Bake the charts of the user

Keep the source charts and the archives in two folders of the app. Bake on a worker thread each time that the user adds charts or a download ends.

- `tile57_bake_tree` skips the charts whose archives are up to date, so the app can call it on each start.
- Each worker holds the data of one chart. Use 1 or 2 workers on a phone.
- Give a progress callback to show a bar. It runs on the worker threads. When it gives false, the bake stops: use this when the app goes to the background.
- `tile57_bake_zip` bakes the `.zip` file of a download with no extraction.
- `tile57_enc_report` names the updates that are not in a chart. Show them to the user: such a chart is not up to date ([Bake an ENC_ROOT](enc-root.md)).

## Open the library

- The compositor maps the archives into memory. Do not move or delete an archive while it is open.
- `tile57_compose_get_meta` gives the bounds and the zooms. Use the bounds for the first view.
- `tile57_compose_skipped` gives the count of charts with no coverage. Tell the user when it is not 0.
- After a new bake, open a new compositor, change to it, and close the old one.

## Draw and move

- `tile57_mariner` has the display settings: the palette, the safety contour, the units, and the display categories ([Portrayal and display settings](../concepts/portrayal.md)). Keep one for the app, and change its fields when the user changes a setting.
- `tile57_compose_max_zoom_at` gives the deepest zoom with data at a point. Stop the zoom of the camera there.
- `tile57_mariner_image_dim` gives the dim factor for a satellite picture below the chart.

## Show the features under a tap

The program above has the call. A symbol counts when its drawn mark covers the point, and the zoom is the zoom of the view, so the answer has what the user sees. `tile57_s57_report` turns one feature into the rows of a report, with the names of the attributes and their values in words.

## Memory and threads

- Use one compositor from one thread at a time. [Use the C API](../c-api.md#threads) gives the rules of threads and memory.
- When the system sends a memory warning, call `tile57_trim_caches` between two scenes.

## Ship the app

- The library has the S-101 Portrayal Catalogue, with the copyright of the IHO. Put the notices of [`THIRD_PARTY_LICENSES.md`](https://github.com/beetlebugorg/tile57/blob/main/THIRD_PARTY_LICENSES.md) in the app.
- tile57 is not a certified ECDIS. Tell the user that the app is not for navigation.
