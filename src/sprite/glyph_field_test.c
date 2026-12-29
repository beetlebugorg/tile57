/* Both ways to the distance field of a glyph, for glyph_field_test.zig. */
#include <math.h>
#include <stdlib.h>
#include <string.h>
#define STBTT_STATIC
#define STB_TRUETYPE_IMPLEMENTATION
#include "stb_truetype.h"
#include "glyph_field.h"

unsigned char *tg_field(const unsigned char *font, int stb, int cp, float em, int pad, int onedge, float dist, int *box) {
    stbtt_fontinfo f;
    if (!stbtt_InitFont(&f, font, stbtt_GetFontOffsetForIndex(font, 0))) return NULL;
    float scale = stbtt_ScaleForMappingEmToPixels(&f, em);
    return stb ? stbtt_GetCodepointSDF(&f, scale, cp, pad, (unsigned char)onedge, dist, box, box + 1, box + 2, box + 3)
               : glyph_field(&f, scale, stbtt_FindGlyphIndex(&f, cp), pad, (unsigned char)onedge, dist, box, box + 1, box + 2, box + 3);
}
