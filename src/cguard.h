// Memory for a C library that does not look if it got any.
//
// Each block that the library takes is in a list. When the system has no more memory,
// `tg_take` leaves the library with longjmp, and `tg_drop` frees all that it had. So a
// lack of memory is an error of one call, and not the end of the program.
//
//     tg_guard g;
//     tg_begin(&g);
//     if (setjmp(g.out)) { tg_drop(&g); return NULL; }
//     ... call the library, whose allocator is tg_take, tg_grow, and tg_give ...
//     tg_drop(&g);

#ifndef TG_CGUARD_H
#define TG_CGUARD_H

#include <setjmp.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct tg_block {
    _Alignas(16) struct tg_block *prev;
    struct tg_block *next;
} tg_block;

typedef struct tg_guard {
    tg_block all;
    jmp_buf out;
} tg_guard;

static inline void tg_begin(tg_guard *g) { g->all.prev = g->all.next = &g->all; }

static inline void *tg_link(tg_guard *g, tg_block *b) {
    b->prev = &g->all;
    b->next = g->all.next;
    b->next->prev = b;
    g->all.next = b;
    return b + 1;
}

static inline tg_block *tg_unlink(void *p) {
    tg_block *b = (tg_block *)p - 1;
    b->prev->next = b->next;
    b->next->prev = b->prev;
    return b;
}

static inline void *tg_take(tg_guard *g, size_t n) {
    tg_block *b = n > SIZE_MAX - sizeof(tg_block) ? NULL : (tg_block *)malloc(sizeof(tg_block) + n);
    if (!b) longjmp(g->out, 1);
    return tg_link(g, b);
}

static inline void *tg_grow(tg_guard *g, void *p, size_t n) {
    if (!p) return tg_take(g, n);
    tg_block *b = tg_unlink(p);
    tg_block *grown = n > SIZE_MAX - sizeof(tg_block) ? NULL : (tg_block *)realloc(b, sizeof(tg_block) + n);
    if (!grown) {
        tg_link(g, b);
        longjmp(g->out, 1);
    }
    return tg_link(g, grown);
}

static inline void tg_give(void *p) {
    if (p) free(tg_unlink(p));
}

static inline void tg_drop(tg_guard *g) {
    while (g->all.next != &g->all) tg_give(g->all.next + 1);
}

#endif
