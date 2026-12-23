# Use the C API in a C program

This guide builds a C program that bakes a folder of charts, gets one map tile, and draws this picture. It needs a C compiler and a release of tile57, and no Zig.

![The harbor of Annapolis in the night palette](../img/gen/annapolis-night.png)

[Use the C API](../c-api.md) gives the rules of errors, memory, and threads. The [reference](https://beetlebug.org/tile57/reference/) gives each function.

## Get the library

In an empty folder, download the release for your platform ([the names of the platforms](../installation.md#download-an-archive)), and set `TILE57` to its folder:

```sh
version=0.4.0
target=x86_64-linux-gnu
curl -fsSL https://github.com/beetlebugorg/tile57/releases/download/v$version/tile57-$version-$target.tar.gz | tar xz
TILE57=$PWD/tile57-$version-$target
```

The program needs two files of it: `$TILE57/include/tile57.h` and `$TILE57/lib/libtile57.a`.

> [!NOTE]
> With the `.deb` package or Homebrew, the header and the library are in the folders of the system, and you need no `TILE57`. In a checkout that you built, the two files are `include/tile57.h` and `zig-out/lib/libtile57.a`.

## Get a chart

An *ENC_ROOT* is a folder with one folder for each chart. Make one with the sample chart:

```sh
mkdir -p enc/US5MD1MC
cd enc/US5MD1MC
curl -fsSLO https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000
cd ../..
```

## Write the program

`chart.c`:

```c
/* chart.c: bake a folder of charts, get one tile, and draw one view. */
#include <stdio.h>
#include "tile57.h"

/* The bake calls this from its worker threads after each chart. */
static bool progress(void *ctx, uint32_t done, uint32_t total) {
    (void)ctx;
    fprintf(stderr, "baked %u of %u\n", done, total);
    return true; /* false stops the bake */
}

static int fail(const char *what, const tile57_error *err) {
    fprintf(stderr, "%s: %s\n", what, err->message);
    return 1;
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "usage: chart ENC_ROOT OUT_DIR\n");
        return 2;
    }
    tile57_error err;
    printf("tile57 %s\n", tile57_version());

    /* Bake each chart below ENC_ROOT, with 2 worker threads. */
    uint32_t baked = 0;
    if (tile57_bake_tree(argv[1], argv[2], 2, progress, NULL, &baked, &err) != TILE57_OK)
        return fail("bake", &err);
    printf("baked %u chart(s)\n", baked);

    /* Open all archives of OUT_DIR as one compositor. */
    tile57_compose *c = NULL;
    uint32_t charts = 0;
    if (tile57_compose_tree(argv[2], &c, &charts, &err) != TILE57_OK)
        return fail("compose", &err);
    tile57_compose_meta meta;
    tile57_compose_get_meta(c, &meta);
    printf("%u chart(s), zoom %u to %u\n", charts, meta.min_zoom, meta.max_zoom);

    /* One tile for a web map: zoom 14, column 4711, row 6263. */
    uint8_t *tile = NULL;
    size_t len = 0;
    bool owned = false;
    if (tile57_compose_tile(c, 14, 4711, 6263, &tile, &len, &owned, &err) != TILE57_OK)
        return fail("tile", &err);
    printf("tile 14/4711/6263: %zu bytes, owned %d\n", len, owned);
    tile57_free(tile);

    /* One view as a PNG, at night. */
    tile57_mariner m;
    tile57_mariner_defaults(&m);
    m.scheme = TILE57_SCHEME_NIGHT;
    uint8_t *png = NULL;
    if (tile57_compose_png(c, -76.48, 38.974, 15, 800, 600, &m, &png, &len, &err) != TILE57_OK)
        return fail("png", &err);
    FILE *f = fopen("night.png", "wb");
    if (f) {
        fwrite(png, 1, len, f);
        fclose(f);
    }
    printf("night.png: %zu bytes\n", len);
    tile57_free(png);

    tile57_compose_close(c);
    return 0;
}
```

## Compile and run it

```sh
cc -std=c11 -Wall -I "$TILE57/include" chart.c "$TILE57/lib/libtile57.a" -lm -lpthread -o chart
```

```console
$ ./chart enc baked 2>/dev/null
tile57 0.4.0
baked 1 chart(s)
1 chart(s), zoom 0 to 16
tile 14/4711/6263: 114625 bytes, owned 1
night.png: 143967 bytes
```

The library writes progress lines to standard error, such as `bake profile:`. The `2>/dev/null` hides them. Leave it out when a call fails: the lines name each chart that did not bake.

The bake is incremental. A second run finds that the archive is up to date:

```console
$ ./chart enc baked 2>/dev/null | sed -n 2p
baked 0 chart(s)
```

## What the arguments mean

| Call | Arguments |
|---|---|
| `tile57_bake_tree` | The input folder, the output folder, the count of worker threads, the progress callback with its context, and the count of baked charts. Each worker holds the data of one chart, so a small count uses less memory. The callback can be NULL. |
| `tile57_compose_tree` | The output folder of the bake. The compositor makes one map of all archives in it: the most detailed chart draws in each place. |
| `tile57_compose_tile` | Z, X, and Y are the numbers of a web map tile. `owned` tells an empty tile (`len` is 0) on a chart from a tile where no chart is. |
| `tile57_compose_png` | Longitude, latitude, zoom, width, and height in pixels, then the display settings of the mariner. NULL gives the default settings. |

[Portrayal and display settings](../concepts/portrayal.md) explains the fields of `tile57_mariner`.

## When it does not work

| Fault | Fix |
|---|---|
| `fatal error: tile57.h: No such file or directory` | `TILE57` is empty or wrong. `ls "$TILE57/include"` must print `tile57.h`. |
| `undefined reference to 'atan2f'`, or to another function of the C library | Put `-lm -lpthread` after `libtile57.a`. The linker reads its inputs from left to right. |
| `file in wrong format`, or `ld: symbol(s) not found for architecture` | The library is for another platform. |
| `compose: no .pmtiles archive under dir` | The folder has no archive, because no chart baked. Give a folder with `.000` files, and read the lines on standard error. |
| The program stops when it frees a buffer | Free a buffer of tile57 with `tile57_free`. The `free` of C cannot free it. |

## Next steps

- Show the features under a tap, and draw in your own window: [Embed tile57 in an app](embed.md).
- Get the drawing as calls or GPU buffers: [Render surfaces](../api/render.md).
- Send the tiles to a browser: [Serve tiles to a web map](web-map.md).
