# Use the C API

The library `libtile57.a` has the whole engine: it bakes charts, makes map tiles, and draws pictures. A program needs the library and one header, [`tile57.h`](https://github.com/beetlebugorg/tile57/blob/main/include/tile57.h). Each language that can call C can use it.

[Use the C API in a C program](guides/c-program.md) is the tutorial: it gets the library, builds a full program, and explains the compiler errors. This page gives the rules that each function follows. The [API reference](https://beetlebug.org/tile57/reference/c-bake/) has each function, with the tab C for the C form.

## The smallest program

This program opens one baked archive and prints what it is. In an empty folder, bake the sample chart:

```sh
curl -fsSLO https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000
tile57 bake US5MD1MC.000 -o out
```

`info.c`:

```c
#include <stdio.h>
#include "tile57.h"

int main(int argc, char **argv) {
    tile57_chart *chart = NULL;
    tile57_error err;
    if (tile57_chart_open(argc > 1 ? argv[1] : "", &chart, &err) != TILE57_OK) {
        fprintf(stderr, "%s: %s\n", tile57_status_str(err.status), err.message);
        return 1;
    }
    tile57_info info;
    tile57_chart_get_info(chart, &info);
    printf("scale 1:%d, zoom %u to %u\n", info.native_scale, info.min_zoom, info.max_zoom);
    printf("west %.3f, south %.3f, east %.3f, north %.3f\n",
           info.west, info.south, info.east, info.north);
    tile57_chart_close(chart);
    return 0;
}
```

`TILE57` is the folder of the release ([Get the library](guides/c-program.md#get-the-library)):

```console
$ cc -std=c11 -I "$TILE57/include" info.c "$TILE57/lib/libtile57.a" -lm -lpthread -o info
$ ./info out/US5MD1MC/US5MD1MC.pmtiles
scale 1:12000, zoom 0 to 16
west -76.500, south 38.925, east -76.425, north 39.000
```

A wrong path gives a status and a message, and the program does not stop:

```console
$ ./info missing.pmtiles 2>&1 || true
I/O error: missing.pmtiles: not found
```

## The names

The first part of a name tells what the function works on:

| Prefix | Description |
|---|---|
| `tile57_bake_` | Turn source charts into archives. |
| `tile57_enc_` | Read source charts directly: the list of the charts, their features, and their updates. |
| `tile57_chart_` | One open archive. |
| `tile57_compose_` | Many archives as one map. |
| `tile57_style_` | Make a MapLibre style. |

A chart and a compositor have the same outputs: `tile`, `png`, `pdf`, `canvas`, `surface`, and `query`. `tile57_chart_png` draws one chart, and `tile57_compose_png` draws the whole set.

## Errors

Each call that can fail gives a `tile57_status`. `TILE57_OK` is 0. The last argument is a `tile57_error *`: give the address of a local variable to get the message, or NULL. The struct needs no free.

- An out-argument is always set. On a failure it is NULL or 0.
- When there is no result, such as a tile outside the charts, the call gives `TILE57_OK`, with NULL or 0 in the out-argument. Test the pointer before you use it.

[Troubleshoot](guides/troubleshoot.md#c-status-codes) gives the cause of each status.

## Memory

- A call that gives bytes allocates them. Free them with `tile57_free`. The `free` of C stops the program.
- A call copies its input bytes. You can free them after the call.
- A chart that you open from a path maps its file. Do not move or change the file while the chart is open.
- A compositor of `tile57_compose_open` borrows its charts. Close the compositor first, then the charts. A compositor of `tile57_compose_tree` owns its charts, so close only the compositor.

## Threads

> [!WARNING]
> A handle has no lock. Do not call one handle from two threads at the same time.

- Two handles are independent, with one exception: while a compositor works, do not call the charts that it borrows from another thread.
- Call [`tile57_warmup`](https://beetlebug.org/tile57/reference/tile57_warmup/) one time on the main thread before other threads open or bake charts. It fills the read-only tables of the process.

## The updates of a chart

A producer corrects a chart with update files, `.001`, `.002`, and after, in the folder of the `.000` file. The bake and the `tile57_enc_*` calls that open a path apply them in order. When an update is missing or does not apply, the call continues with the chart at the update before it. To tell the user, ask for the report: [`tile57_enc_report`](https://beetlebug.org/tile57/reference/tile57_enc_report/) for a source chart, and [`tile57_chart_report`](https://beetlebug.org/tile57/reference/tile57_chart_report/) for an archive.

## Versions

[`tile57_version`](https://beetlebug.org/tile57/reference/tile57_version/) gives the version of the library. The macros `TILE57_VERSION_MAJOR`, `TILE57_VERSION_MINOR`, and `TILE57_VERSION_PATCH` give the version of the header. The version is below 1.0, and the API can change between two releases. Use the header and the library of the same release.

The header [`tile57_diag.h`](https://github.com/beetlebugorg/tile57/blob/main/include/tile57_diag.h) has self-tests for the development of the engine. It is not part of the API.
