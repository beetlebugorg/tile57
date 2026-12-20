// C glue for the S-101 sprite/pattern atlas: nanosvg (parse + AA rasterize) and
// stb_image_write (PNG encode), behind a tiny C ABI the Zig side calls. The Zig
// side does the CSS flatten / viewBox normalization (sprite.zig) and hands us a
// self-contained, viewBox-"0 0 W H" SVG; we only rasterize + PNG-encode.
//
// Vendored single headers: vendor/nanosvg (zlib license), vendor/stb (public
// domain). They need libc (malloc/memcpy/math/sscanf) — the same requirement
// Lua already imposes on the bake tool, so no new dependency class.

#include <limits.h>
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define NANOSVG_IMPLEMENTATION
#define NANOSVG_ALL_COLOR_KEYWORDS
#include "nanosvg.h"
#define NANOSVGRAST_IMPLEMENTATION
#include "nanosvgrast.h"
#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "stb_image_write.h"
#define STB_TRUETYPE_IMPLEMENTATION
#include "stb_truetype.h"

// One glyph's signed-distance field for the SDF text atlas. `font`/`font_len` is
// the TrueType file; `cp` a codepoint; `em_px` the pixels one em maps to (the
// field resolution); `pad` the SDF spread in px. Returns a malloc'd single-channel
// SDF bitmap (w*h, 128 = edge, >128 inside) and sets its size, the top-left pixel
// offset from the pen origin (y down), and the pen advance — all in `em_px` units,
// so the caller normalizes by em_px to get size-independent (em) metrics. NULL for
// blank glyphs (space): *w=*h=0 but *advance is still set. Free with tg_glyph_free.
// `onedge`/`dist_scale` set the SDF encoding: the byte value at the glyph edge and
// the value change per pixel of distance (inside > onedge). The GPU atlas uses
// onedge=128, dist_scale=127/pad (a symmetric ±pad field); the MapLibre glyph-PBF
// emitter uses onedge=191, dist_scale=255/8 (fontnik's radius-8 / cutoff-0.25).
unsigned char *tg_glyph_sdf(const unsigned char *font, int font_len, int cp,
                            float em_px, int pad, int onedge, float dist_scale,
                            int *w, int *h, int *xoff, int *yoff, float *advance) {
    (void)font_len;
    stbtt_fontinfo f;
    if (!stbtt_InitFont(&f, font, stbtt_GetFontOffsetForIndex(font, 0))) return NULL;
    float scale = stbtt_ScaleForMappingEmToPixels(&f, em_px);
    int adv = 0, lsb = 0;
    stbtt_GetCodepointHMetrics(&f, cp, &adv, &lsb);
    *advance = (float)adv * scale;
    *w = 0; *h = 0; *xoff = 0; *yoff = 0;
    return stbtt_GetCodepointSDF(&f, scale, cp, pad, (unsigned char)onedge, dist_scale, w, h, xoff, yoff);
}
void tg_glyph_free(unsigned char *p) { stbtt_FreeSDF(p, NULL); }

// Whether the face has a glyph of its own for `cp`. stbtt_FindGlyphIndex
// answers 0 for a codepoint the cmap does not map, which is .notdef — a real
// glyph with a real advance and, in most faces, a visible box. Metrics alone
// therefore cannot tell a character the face draws from one it does not, and a
// caller that trusted them would bake a row of tofu and record it as the text.
// 1 when the face has the glyph, 0 when it does not or cannot be read.
int tg_glyph_present(const unsigned char *font, int font_len, int cp) {
    (void)font_len;
    stbtt_fontinfo f;
    if (!stbtt_InitFont(&f, font, stbtt_GetFontOffsetForIndex(font, 0))) return 0;
    return stbtt_FindGlyphIndex(&f, cp) != 0;
}

// The largest width or height, in px, of an image that the rasterizer or the
// PNG encoder accepts, and the largest pixel count (w*h) of one image.
#define TG_MAX_DIM 32768
#define TG_MAX_PIXELS ((size_t)1 << 27)

// Set *bytes to w*h*4 for an RGBA8 image. Returns 0 if w or h is out of
// range or if the product is too large.
static int tg_image_bytes(int w, int h, size_t *bytes) {
    *bytes = 0;
    if (w < 1 || h < 1 || w > TG_MAX_DIM || h > TG_MAX_DIM) return 0;
    size_t px = (size_t)w * (size_t)h;
    if (px > TG_MAX_PIXELS || px > SIZE_MAX / 4) return 0;
    *bytes = px * 4;
    return 1;
}

// Add v to *n. Returns 0, and keeps *n, on overflow.
static int tg_add(size_t *n, size_t v) {
    if (v > SIZE_MAX - *n) return 0;
    *n += v;
    return 1;
}

// Rasterize a flattened SVG (viewBox normalized to "0 0 W H") at `scale` device
// px per user unit. Forces even-odd winding on every shape — the S-101 danger
// glyphs are compound paths whose inner subpath is a hole, and nonzero winding
// fills it solid (matches the Go oracle's symbols.Render). `svg` must be a
// NUL-terminated, writable buffer (nsvgParse mutates it). Returns malloc'd
// straight-alpha RGBA8 (w*h*4) and sets *out_w/*out_h; NULL on error. Free with
// tg_svg_free.
unsigned char *tg_svg_rasterize(char *svg, float scale, int *out_w, int *out_h) {
    *out_w = 0;
    *out_h = 0;
    NSVGimage *img = nsvgParse(svg, "px", 96.0f);
    if (!img) return NULL;
    for (NSVGshape *s = img->shapes; s; s = s->next) s->fillRule = NSVG_FILLRULE_EVENODD;
    /* Check the size as a float before the cast: a cast of an out-of-range
     * float to int is undefined. The negated compares also reject NaN. */
    float fw = ceilf(img->width * scale);
    float fh = ceilf(img->height * scale);
    if (!(fw >= 1.0f && fw <= (float)TG_MAX_DIM) || !(fh >= 1.0f && fh <= (float)TG_MAX_DIM)) {
        nsvgDelete(img);
        return NULL;
    }
    int w = (int)fw;
    int h = (int)fh;
    size_t bytes;
    if (!tg_image_bytes(w, h, &bytes)) { nsvgDelete(img); return NULL; }
    unsigned char *dst = (unsigned char *)calloc(bytes, 1);
    if (!dst) { nsvgDelete(img); return NULL; }
    NSVGrasterizer *r = nsvgCreateRasterizer();
    if (!r) { free(dst); nsvgDelete(img); return NULL; }
    nsvgRasterize(r, img, 0.0f, 0.0f, scale, dst, w, h, w * 4);
    nsvgDeleteRasterizer(r);
    nsvgDelete(img);
    *out_w = w;
    *out_h = h;
    return dst;
}

struct png_buf { unsigned char *data; size_t len; size_t cap; int failed; };

/* stb calls this callback and has no way to learn of a failure. On a failure
 * the callback keeps the old buffer, sets `failed`, and ignores later data.
 * tg_png_encode then frees the buffer and returns NULL. */
static void png_cb(void *ctx, void *data, int size) {
    struct png_buf *b = (struct png_buf *)ctx;
    if (b->failed) return;
    if (size < 0) { b->failed = 1; return; }
    size_t n = (size_t)size;
    if (n > SIZE_MAX - b->len) { b->failed = 1; return; }
    size_t need = b->len + n;
    if (need > b->cap) {
        size_t nc = b->cap <= SIZE_MAX / 2 ? b->cap * 2 : SIZE_MAX;
        if (nc < need) nc = need;
        unsigned char *p = (unsigned char *)realloc(b->data, nc);
        if (!p) { b->failed = 1; return; }
        b->data = p;
        b->cap = nc;
    }
    if (n) memcpy(b->data + b->len, data, n);
    b->len = need;
}

// Encode straight-alpha RGBA8 (w*h*4) as a PNG. Returns malloc'd bytes and sets
// *out_len; NULL on error. Free with tg_svg_free.
unsigned char *tg_png_encode(const unsigned char *rgba, int w, int h, int *out_len) {
    *out_len = 0;
    size_t bytes;
    if (!rgba || !tg_image_bytes(w, h, &bytes)) return NULL;
    struct png_buf b = {NULL, 0, 0, 0};
    if (!stbi_write_png_to_func(png_cb, &b, w, h, 4, rgba, w * 4) || b.failed || b.len > INT_MAX) {
        free(b.data);
        return NULL;
    }
    *out_len = (int)b.len;
    return b.data;
}

// Parse a flattened SVG (viewBox-normalized, like tg_svg_rasterize's input) and
// serialize its shapes as an f32 stream for the Zig side — the PARSE half of
// nanosvg, split from rasterization so the render engine can replay symbol
// geometry as vector paths on its own canvases (raster tile, PDF) instead of
// blitting pre-rasterized bitmaps. Stream grammar, all f32:
//
//   per shape:  1.0,
//               fill?(0/1),  fr, fg, fb, fa,          (0..255)
//               stroke?(0/1), sr, sg, sb, sa, stroke_width,
//     per path: 2.0, npts, closed?(0/1), x0,y0, cp1x,cp1y,cp2x,cp2y,x1,y1, ...
//   end:        0.0
//
// Path points are nanosvg's cubic-bezier runs (npts = 1 + 3n), in the SVG's
// user units (mm for the S-101 catalogue). Coordinates are untransformed —
// nanosvg has already applied the document transforms. Returns a malloc'd f32
// buffer (count in *out_n); free with tg_svg_free. NULL on parse error.
float *tg_svg_parse_paths(char *svg, int *out_n) {
    NSVGimage *img = nsvgParse(svg, "px", 96.0f);
    if (!img) return NULL;

    /* size pass: 12 floats per shape header (marker, fill flag + rgba,
     * stroke flag + rgba + width), 3 + npts*2 per path */
    *out_n = 0;
    size_t n = 1; /* end marker */
    for (NSVGshape *s = img->shapes; s; s = s->next) {
        if (!(s->flags & NSVG_FLAGS_VISIBLE)) continue;
        if (!tg_add(&n, 12)) { nsvgDelete(img); return NULL; }
        for (NSVGpath *p = s->paths; p; p = p->next) {
            if (p->npts < 0 || (size_t)p->npts > (SIZE_MAX - 3) / 2 || !tg_add(&n, 3 + (size_t)p->npts * 2)) {
                nsvgDelete(img);
                return NULL;
            }
        }
    }
    /* The count goes back as an int, and the byte size must fit size_t. */
    if (n > (size_t)INT_MAX || n > SIZE_MAX / sizeof(float)) { nsvgDelete(img); return NULL; }
    float *buf = (float *)malloc(n * sizeof(float));
    if (!buf) { nsvgDelete(img); return NULL; }

    size_t i = 0;
    for (NSVGshape *s = img->shapes; s; s = s->next) {
        if (!(s->flags & NSVG_FLAGS_VISIBLE)) continue;
        buf[i++] = 1.0f;
        /* nanosvg colors are 0xAABBGGRR; opacity multiplies alpha */
        unsigned fc = s->fill.color, sc = s->stroke.color;
        int has_fill = s->fill.type == NSVG_PAINT_COLOR;
        int has_stroke = s->stroke.type == NSVG_PAINT_COLOR && s->strokeWidth > 0;
        buf[i++] = has_fill ? 1.0f : 0.0f;
        buf[i++] = (float)(fc & 0xff);
        buf[i++] = (float)((fc >> 8) & 0xff);
        buf[i++] = (float)((fc >> 16) & 0xff);
        buf[i++] = has_fill ? (float)((fc >> 24) & 0xff) * s->opacity : 0.0f;
        buf[i++] = has_stroke ? 1.0f : 0.0f;
        buf[i++] = (float)(sc & 0xff);
        buf[i++] = (float)((sc >> 8) & 0xff);
        buf[i++] = (float)((sc >> 16) & 0xff);
        buf[i++] = has_stroke ? (float)((sc >> 24) & 0xff) * s->opacity : 0.0f;
        buf[i++] = s->strokeWidth;
        for (NSVGpath *p = s->paths; p; p = p->next) {
            buf[i++] = 2.0f;
            buf[i++] = (float)p->npts;
            buf[i++] = p->closed ? 1.0f : 0.0f;
            memcpy(buf + i, p->pts, (size_t)p->npts * 2 * sizeof(float));
            i += (size_t)p->npts * 2;
        }
    }
    buf[i++] = 0.0f;
    nsvgDelete(img);
    *out_n = (int)i;
    return buf;
}

void tg_svg_free(void *p) { free(p); }
