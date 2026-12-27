// libtess2 with the memory of cguard.h. The library reads through a null pointer when
// the system has no more memory.

#include "../cguard.h"
#include "tesselator.h"

typedef struct tg_tess {
    tg_guard guard;
    TESSalloc alloc; // sizes of 0 are the defaults of the library
    TESStesselator *tess;
} tg_tess;

static void *take(void *g, unsigned int n) { return tg_take((tg_guard *)g, n); }
static void *grow(void *g, void *p, unsigned int n) { return tg_grow((tg_guard *)g, p, n); }
static void give(void *g, void *p) { (void)g; tg_give(p); }

// NULL when there is no memory.
tg_tess *tg_tess_new(void) {
    tg_tess *t = (tg_tess *)calloc(1, sizeof *t);
    if (!t) return NULL;
    tg_begin(&t->guard);
    t->alloc.memalloc = take;
    t->alloc.memrealloc = grow;
    t->alloc.memfree = give;
    t->alloc.userData = &t->guard;
    return t;
}

void tg_tess_free(tg_tess *t) {
    tg_drop(&t->guard);
    free(t);
}

// The library cannot go on after a jump. The next contour makes a new one.
static int lost(tg_tess *t) {
    tg_drop(&t->guard);
    t->tess = NULL;
    return 0;
}

// Adds a ring of `n` points. 0 when there is no memory, and then the rings are gone.
int tg_tess_ring(tg_tess *t, const float *points, int n) {
    if (setjmp(t->guard.out)) return lost(t);
    if (!t->tess) t->tess = tessNewTess(&t->alloc);
    tessAddContour(t->tess, 2, points, sizeof(float) * 2, n);
    return 1;
}

// The triangles of the rings. 1 is good, 0 is no memory, and -1 is a shape with no answer.
int tg_tess_run(tg_tess *t, int rule) {
    if (!t->tess) return 0;
    if (setjmp(t->guard.out)) return lost(t);
    return tessTesselate(t->tess, rule, TESS_POLYGONS, 3, 2, NULL) ? 1 : -1;
}

TESStesselator *tg_tess_of(tg_tess *t) { return t->tess; }
