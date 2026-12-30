# Use the C API in a C program

This guide builds a C program from the start. The program bakes an ENC_ROOT, opens the result as one compositor, gets one tile, and renders one view to a PNG. The [C API](../c-api.md) page gives the rules of the API, and the [reference](https://beetlebug.org/tile57/reference/) gives each function.

## Build the library

You need Zig 0.17.1 and a C compiler. In a checkout of tile57, with its submodules:

```sh
git submodule update --init --recursive
zig build
```

The build writes these files:

| File | Description |
|---|---|
| `zig-out/lib/libtile57.a` | The static library. It has the engine, the portrayal rules and catalogue, and the fonts. |
| `include/tile57.h` | The header of the C API. |

## Get a chart

Make an ENC_ROOT with the sample chart of the repository:

```sh
mkdir -p enc/US5MD1MC
cp bindings/go/testdata/US5MD1MC.000 enc/US5MD1MC/
```

## Write the program

`chart.c`:

```c
/* chart.c: bake an ENC_ROOT, compose it, and get a tile and a PNG view. */
#include <stdio.h>
#include "tile57.h"

static bool progress(void *ctx, uint32_t done, uint32_t total) {
    (void)ctx;
    fprintf(stderr, "baked %u of %u\n", done, total);
    return true; /* false cancels the bake */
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

    /* 1. Bake each chart of the ENC_ROOT. A second run skips the charts
     *    whose archives are up to date. */
    uint32_t baked = 0;
    if (tile57_bake_tree(argv[1], argv[2], 2, progress, NULL, &baked, &err) != TILE57_OK)
        return fail("bake", &err);
    printf("baked %u chart(s)\n", baked);

    /* 2. Open the baked tree as one compositor. */
    tile57_compose *c = NULL;
    uint32_t charts = 0;
    if (tile57_compose_tree(argv[2], &c, &charts, &err) != TILE57_OK)
        return fail("compose", &err);
    tile57_compose_meta meta;
    tile57_compose_get_meta(c, &meta);
    printf("%u chart(s), zoom %u to %u\n", meta.charts, meta.min_zoom, meta.max_zoom);

    /* 3. One composed tile. */
    uint8_t *tile = NULL;
    size_t len = 0;
    bool owned = false;
    if (tile57_compose_tile(c, 14, 4711, 6263, &tile, &len, &owned, &err) != TILE57_OK)
        return fail("tile", &err);
    printf("tile 14/4711/6263: %zu bytes, owned %d\n", len, owned);
    tile57_free(tile);

    /* 4. One view as a PNG, at night. */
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

The program follows the rules of the API:

- Each function gives a `tile57_status`. On an error, `err.message` has the text.
- Each byte buffer that a function gives belongs to the caller. Free it with `tile57_free`.
- Close each handle that an open gives (`tile57_compose_close`).

## Compile and link

```sh
cc -std=c11 -Wall -I include chart.c zig-out/lib/libtile57.a -lm -lpthread -o chart
```

`zig cc` also works, with the same arguments.

## Run the program

```console
$ ./chart enc baked 2>/dev/null
tile57 0.0.0-dev
baked 1 chart(s)
1 chart(s), zoom 0 to 16
tile 14/4711/6263: 122179 bytes, owned 1
night.png: 151203 bytes
```

The two sizes are those of one version of the engine. Another version can give other sizes for the same chart.

The library writes progress lines to standard error, such as `bake profile:` and `compose:` lines. The `2>/dev/null` above hides them, and also hides the lines of the callback `progress`.

Run the program a second time. `tile57_bake_tree` finds that the archive is up to date, and does not bake again:

```console
$ ./chart enc baked 2>/dev/null | sed -n 2p
baked 0 chart(s)
```

## Next steps

- Serve the tiles over HTTP: [Serve tiles to a web map](web-map.md).
- Draw with your own renderer: [Rendering](../rendering.md) and [GPU rendering](../gpu-rendering.md).
- Find the feature under a tap: `tile57_compose_query` ([Embed tile57 in an app](embed.md)).
