/* The distance field of a glyph, with the same bytes as stbtt_GetGlyphSDF of
 * stb_truetype (Sean Barrett and others, public domain, vendor/stb), in a part
 * of the time. svgraster.c includes it after the implementation of stb.
 *
 * The steps for one outline and one pixel are those of stb. Three things make it
 * fast:
 *
 * - A byte holds a distance of a few pixels and no more. So the search starts at
 *   the distance where the byte is full, and leaves out each outline that is
 *   farther away.
 * - The distance of a pixel is at most 1 more than that of the pixel at its left.
 *   So the search starts at that when it is less.
 * - The outlines near a row, and those that can cross it, are picked once for the
 *   row. And two pixels side by side are on the same side of the glyph, unless an
 *   outline is less than 1 from one of them. The distance to a curve can come out
 *   too large, so it looks at both.
 *
 * glyph_field_test.zig compares the bytes with those of stb_truetype.
 */
typedef struct {
    int type;
    float x0, y0, x1, y1, x2, y2; /* the end, the control point, the start */
    float ax, ay, bx, by, inv, len2;
    float left, top, right, bottom;
} glyph_edge;

static float glyph_near(const glyph_edge *e, float sx, float sy, float t, float best) {
    if (!(t >= 0.0f && t <= 1.0f)) return best;
    float it = 1.0f - t;
    float px = it*it*e->x0 + 2*t*it*e->x1 + t*t*e->x2;
    float py = it*it*e->y0 + 2*t*it*e->y1 + t*t*e->y2;
    float d2 = (px-sx)*(px-sx) + (py-sy)*(py-sy);
    return d2 < best*best ? (float)STBTT_sqrt(d2) : best;
}

static float glyph_curve(const glyph_edge *e, float sx, float sy, float best) {
    const float eps2 = (1.f/1024) * (1.f/1024);
    float mx = e->x0 - sx, my = e->y0 - sy, res[3] = {0.f, 0.f, 0.f};
    int num = 0;
    if (e->inv == 0.0f) {
        float a = 3*(e->ax*e->bx + e->ay*e->by);
        float b = 2*(e->ax*e->ax + e->ay*e->ay) + (mx*e->bx+my*e->by);
        float c = mx*e->ax+my*e->ay;
        if (STBTT_fabs(a) < eps2) {
            if (STBTT_fabs(b) >= eps2) res[num++] = -c/b;
        } else {
            float disc = b*b - 4*a*c;
            if (disc >= 0) {
                float root = (float)STBTT_sqrt(disc);
                res[0] = (-b - root)/(2*a);
                res[1] = (-b + root)/(2*a);
                num = 2;
            }
        }
    } else {
        float b = 3*(e->ax*e->bx + e->ay*e->by) * e->inv;
        float c = (2*(e->ax*e->ax + e->ay*e->ay) + (mx*e->bx+my*e->by)) * e->inv;
        float d = (mx*e->ax+my*e->ay) * e->inv;
        num = stbtt__solve_cubic(b, c, d, res);
    }
    float d2 = (e->x0-sx)*(e->x0-sx) + (e->y0-sy)*(e->y0-sy);
    if (d2 < best*best) best = (float)STBTT_sqrt(d2);
    for (int k = 0; k < num; ++k) best = glyph_near(e, sx, sy, res[k], best);
    return best;
}

static float glyph_line(const glyph_edge *e, float sx, float sy, float best) {
    float px = e->x0-sx, py = e->y0-sy;
    float d2 = px*px + py*py;
    if (d2 < best*best) best = (float)STBTT_sqrt(d2);
    float dx = e->x1-e->x0, dy = e->y1-e->y0;
    float dist = (float)STBTT_fabs(dx*py - dy*px) * e->inv;
    if (dist < best) {
        float t = -(px*dx + py*dy) / e->len2;
        if (t >= 0.0f && t <= 1.0f) best = dist;
    }
    return best;
}

static unsigned char *glyph_field(const stbtt_fontinfo *info, float scale, int glyph, int pad,
                                  unsigned char onedge, float dist_scale,
                                  int *w, int *h, int *xoff, int *yoff) {
    const float eps = 1.f/1024, eps2 = eps*eps;
    int ix0, iy0, ix1, iy1;
    if (scale == 0) return NULL;
    stbtt_GetGlyphBitmapBoxSubpixel(info, glyph, scale, scale, 0.0f, 0.0f, &ix0, &iy0, &ix1, &iy1);
    if (ix0 == ix1 || iy0 == iy1) return NULL;
    ix0 -= pad; iy0 -= pad; ix1 += pad; iy1 += pad;
    *w = ix1 - ix0; *h = iy1 - iy0; *xoff = ix0; *yoff = iy0;

    const float sx_g = scale, sy_g = -scale; /* the rows of a picture go down */
    stbtt_vertex *verts;
    int n = stbtt_GetGlyphShape(info, glyph, &verts), used = 0;
    unsigned char *out = (unsigned char *)STBTT_malloc((size_t)*w * (size_t)*h, info->userdata);
    glyph_edge *edges = (glyph_edge *)STBTT_malloc((n + 1) * sizeof(glyph_edge), info->userdata);
    const glyph_edge **near = (const glyph_edge **)STBTT_malloc((n + 1) * sizeof(*near), info->userdata);
    /* The outlines that can cross a row, with the vertex before each. */
    stbtt_vertex *row = (stbtt_vertex *)STBTT_malloc((2 * n + 1) * sizeof(stbtt_vertex), info->userdata);

    for (int i = 1; i < n; ++i) {
        const stbtt_vertex *v = &verts[i], *u = &verts[i-1];
        if (v->type != STBTT_vline && v->type != STBTT_vcurve) continue;
        glyph_edge *e = &edges[used];
        e->type = v->type;
        e->x0 = v->x*sx_g; e->y0 = v->y*sy_g;
        e->x2 = u->x*sx_g; e->y2 = u->y*sy_g;
        if (v->type == STBTT_vline) {
            e->x1 = e->x2; e->y1 = e->y2;
            float dx = e->x1-e->x0, dy = e->y1-e->y0;
            e->len2 = dx*dx + dy*dy;
            float dist = (float)STBTT_sqrt(e->len2);
            if (dist < eps) continue;
            e->inv = 1.0f / dist;
        } else {
            e->x1 = v->cx*sx_g; e->y1 = v->cy*sy_g;
            e->ax = e->x1-e->x0; e->ay = e->y1-e->y0;
            e->bx = e->x0 - 2*e->x1 + e->x2; e->by = e->y0 - 2*e->y1 + e->y2;
            float len2 = e->bx*e->bx + e->by*e->by;
            e->inv = len2 >= eps2 ? 1.0f / len2 : 0.0f;
        }
        e->left = STBTT_min(STBTT_min(e->x0,e->x1),e->x2);
        e->top = STBTT_min(STBTT_min(e->y0,e->y1),e->y2);
        e->right = STBTT_max(STBTT_max(e->x0,e->x1),e->x2);
        e->bottom = STBTT_max(STBTT_max(e->y0,e->y1),e->y2);
        ++used;
    }

    /* From here on the byte is 0 outside and 255 inside. */
    const float full = (float)STBTT_max((int)onedge, 256 - (int)onedge) / dist_scale + 0.01f;
    for (int y = iy0; y < iy1; ++y) {
        float sy = (float)y + 0.5f, gy = sy / sy_g;
        int m = 0;
        for (int i = 1; i < n; ++i) {
            const stbtt_vertex *v = &verts[i], *u = &verts[i-1];
            if (v->type != STBTT_vline && v->type != STBTT_vcurve) continue;
            int lo = STBTT_min(u->y, v->y), hi = STBTT_max(u->y, v->y);
            if (v->type == STBTT_vcurve) { lo = STBTT_min(lo, v->cy); hi = STBTT_max(hi, v->cy); }
            /* The test moves a row by 0.01 so that it meets no vertex. */
            if (gy < (float)lo - 0.02f || gy > (float)hi + 0.02f) continue;
            row[m] = *u; row[m++].type = STBTT_vmove;
            row[m++] = *v;
        }
        int nears = 0;
        for (int i = 0; i < used; ++i)
            if (sy > edges[i].top-full && sy < edges[i].bottom+full) near[nears++] = &edges[i];
        float before = 0;
        int inside = 0;
        for (int x = ix0; x < ix1; ++x) {
            float sx = (float)x + 0.5f, best = x == ix0 ? full : STBTT_min(full, before + 1.01f);
            for (int i = 0; i < nears; ++i) {
                const glyph_edge *e = near[i];
                if (sx <= e->left-best || sx >= e->right+best || sy <= e->top-best || sy >= e->bottom+best) continue;
                best = e->type == STBTT_vline ? glyph_line(e, sx, sy, best) : glyph_curve(e, sx, sy, best);
            }
            if (m != 0 && (before < 1.01f || best < 1.01f)) inside = stbtt__compute_crossings_x(sx / sx_g, gy, m, row) != 0;
            before = best;
            float val = onedge + dist_scale * (inside ? best : -best);
            out[(size_t)(y-iy0) * (size_t)*w + (size_t)(x-ix0)] = (unsigned char)(val < 0 ? 0 : val > 255 ? 255 : val);
        }
    }
    STBTT_free(row, info->userdata);
    STBTT_free(near, info->userdata);
    STBTT_free(edges, info->userdata);
    STBTT_free(verts, info->userdata);
    return out;
}
