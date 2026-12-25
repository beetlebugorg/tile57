/* The C side of png_test.zig: the encoder of png.c, and stb_image_write, whose
 * bytes it must give. */
#include "png.c"
#define STB_IMAGE_WRITE_IMPLEMENTATION
#define STBI_WRITE_NO_STDIO
#include "stb_image_write.h"

unsigned char *tg_png_stb(const unsigned char *rgba, int w, int h, int *len) {
    return stbi_write_png_to_mem(rgba, w * 4, w, h, 4, len);
}

/* The count of the lengths and distances whose extra bits do not have room for
 * the value. A code with no extra bits has room for 0 alone. */
int tg_png_bad_codes(void) {
    struct tables t;
    int bad = 0;
    make(&t);
    for (int l = 3; l <= MOST; l++) {
        struct part p = t.len[t.len_of[l]];
        bad += l < p.base || l - p.base >= 1 << p.extra;
    }
    for (int d = 1; d <= WINDOW; d++) {
        struct part p = t.dist[dist_of(d)];
        bad += d < p.base || d - p.base >= 1 << p.extra;
    }
    return bad;
}
