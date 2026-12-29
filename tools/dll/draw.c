/* Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * A C program that uses tile57.dll through its import library: it opens one
 * ENC cell, draws one picture of 256 x 256 pixels at the middle of the
 * chart, and writes it as a PNG. It exits 0 when the picture is a PNG of
 * that size, so `zig build dll-test` and a test with another compiler (MSVC)
 * use it the same way.
 *
 *   draw CELL.000 OUT.png
 */
#include <stdio.h>
#include <string.h>

#include "tile57.h"

static int fail(const char *what, tile57_status st, const tile57_error *err) {
    fprintf(stderr, "draw: %s: %s (%s)\n", what, tile57_status_str(st), err ? err->message : "");
    return 1;
}

static unsigned be32(const uint8_t *p) {
    return ((unsigned)p[0] << 24) | ((unsigned)p[1] << 16) | ((unsigned)p[2] << 8) | p[3];
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "use: draw CELL.000 OUT.png\n");
        return 2;
    }
    printf("tile57 %s\n", tile57_version());
    tile57_error err;
    memset(&err, 0, sizeof err);
    tile57_chart *chart = NULL;
    tile57_status st = tile57_chart_open_source(argv[1], &chart, &err);
    if (st != TILE57_OK) return fail("open", st, &err);
    tile57_info info;
    memset(&info, 0, sizeof info);
    tile57_chart_get_info(chart, &info);
    if (!info.has_bounds) {
        tile57_chart_close(chart);
        fprintf(stderr, "draw: the chart has no bounds\n");
        return 1;
    }
    double lon = (info.west + info.east) / 2, lat = (info.south + info.north) / 2;
    double zoom = info.has_anchor ? info.anchor_zoom : 12;
    uint8_t *png = NULL;
    size_t len = 0;
    st = tile57_chart_png(chart, lon, lat, zoom, 256, 256, NULL, &png, &len, &err);
    tile57_chart_close(chart);
    if (st != TILE57_OK) return fail("png", st, &err);
    /* The signature of PNG, then the IHDR chunk with the width and height. */
    static const uint8_t sig[8] = {0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'};
    int ok = len > 24 && memcmp(png, sig, 8) == 0 && be32(png + 16) == 256 && be32(png + 20) == 256;
    FILE *f = fopen(argv[2], "wb");
    if (f) {
        fwrite(png, 1, len, f);
        fclose(f);
    }
    tile57_free(png);
    if (!ok || !f) {
        fprintf(stderr, "draw: no PNG of 256 x 256 (%zu bytes)\n", len);
        return 1;
    }
    printf("draw: %zu bytes, 256 x 256, at %.4f %.4f zoom %.1f\n", len, lon, lat, zoom);
    return 0;
}
