/* A PNG encoder for RGBA pictures, which writes the same bytes as
 * stb_image_write 1.16 at compression level 8, in a part of the time.
 *
 * To give the same bytes, these choices follow the steps of stb_image_write
 * (Sean Barrett, public domain, vendor/stb):
 *
 * - The filter of a row: the one whose bytes, as signed numbers, have the least
 *   sum of absolute values. The first of two equal filters wins.
 * - The match: the hash of 3 bytes, and the 8 to 16 newest places of a hash.
 *   The longest match wins, and the newest of two equal ones. A longer match at
 *   the next byte makes this byte a literal.
 * - The stream: one block with the fixed codes, or blocks with no compression
 *   when that is shorter.
 *
 * The formats are those of the PNG specification and of RFC 1950 and 1951. The
 * code is new, and three things make it fast:
 *
 * - The matcher compares 8 bytes at a time. It starts at the newest place and
 *   stops at a match of the full length, as no older place can win then.
 * - The filters leave out the empty pieces of a row, and a filter ends when its
 *   sum is not the least any more.
 * - The places of a hash are in one table of a fixed size.
 *
 * png_test.zig compares the bytes with those of stb_image_write.
 */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum { HASHES = 16384, KEEP = 8, MOST = 258, WINDOW = 32768 };

static uint32_t hash3(const uint8_t *p) {
    uint32_t h = p[0] + (p[1] << 8) + ((uint32_t)p[2] << 16);
    h ^= h << 3;  h += h >> 5;
    h ^= h << 4;  h += h >> 17;
    h ^= h << 25; h += h >> 6;
    return h & (HASHES - 1);
}

/* The length of the common start of a and b, `limit` at most. */
static int common(const uint8_t *a, const uint8_t *b, int limit) {
    int n = 0;
    while (n + 8 <= limit) {
        uint64_t x, y;
        memcpy(&x, a + n, 8);
        memcpy(&y, b + n, 8);
        if (x != y) {
#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__
            return n + (__builtin_ctzll(x ^ y) >> 3);
#else
            return n + (__builtin_clzll(x ^ y) >> 3);
#endif
        }
        n += 8;
    }
    while (n < limit && a[n] == b[n]) n++;
    return n;
}

struct bits { uint8_t *out; uint64_t buf; int n; };

static inline void add(struct bits *b, uint32_t v, int n) {
    b->buf |= (uint64_t)v << b->n;
    b->n += n;
    while (b->n >= 8) { *b->out++ = (uint8_t)b->buf; b->buf >>= 8; b->n -= 8; }
}

static uint32_t reversed(uint32_t v, int n) {
    uint32_t r = 0;
    while (n--) { r = r << 1 | (v & 1); v >>= 1; }
    return r;
}

struct code { uint16_t bits; uint8_t n; };
struct part { uint16_t base; uint8_t extra; };

/* The base values follow from the count of extra bits (RFC 1951, 3.2.5). */
struct tables {
    struct code lit[288];
    uint8_t len_of[MOST + 1];
    struct part len[29], dist[30];
    uint8_t dist5[30];
};

static void make(struct tables *t) {
    for (int i = 0; i < 288; i++) {
        int n = i < 144 ? 8 : i < 256 ? 9 : i < 280 ? 7 : 8;
        uint32_t c = i < 144 ? 0x30 + i : i < 256 ? 0x190 + i - 144 : i < 280 ? i - 256 : 0xc0 + i - 280;
        t->lit[i] = (struct code){(uint16_t)reversed(c, n), (uint8_t)n};
    }
    int v = 3;
    for (int i = 0; i < 28; i++) {
        int e = i < 8 ? 0 : i / 4 - 1;
        t->len[i] = (struct part){(uint16_t)v, (uint8_t)e};
        for (int k = 0; k < 1 << e && v + k <= MOST; k++) t->len_of[v + k] = (uint8_t)i;
        v += 1 << e;
    }
    t->len[28] = (struct part){MOST, 0};
    t->len_of[MOST] = 28;
    v = 1;
    for (int i = 0; i < 30; i++) {
        int e = i < 4 ? 0 : i / 2 - 1;
        t->dist[i] = (struct part){(uint16_t)v, (uint8_t)e};
        t->dist5[i] = (uint8_t)reversed(i, 5);
        v += 1 << e;
    }
}

static int dist_of(int d) {
    if (d <= 4) return d - 1;
    int top = 31 - __builtin_clz(d - 1);
    return 2 * top + ((d - 1) >> (top - 1) & 1);
}

/* Room for the stream of n bytes: a byte has 9 bits at most. */
static size_t room(size_t n) { return n + n / 8 + 16; }

/* The zlib stream of `data` at `out`, or NULL with no memory. It gives the end. */
static uint8_t *deflate_fixed(const uint8_t *data, int len, uint8_t *out) {
    struct tables *t = malloc(sizeof *t);
    int32_t (*at)[2 * KEEP] = malloc(HASHES * sizeof *at);
    uint8_t *count = calloc(HASHES, 1);
    uint8_t *end = NULL;
    if (!t || !at || !count) goto out;
    make(t);
    uint8_t *start = out;
    out[0] = 0x78;
    out[1] = 0x5e;
    struct bits b = {out + 2, 0, 0};
    add(&b, 1, 1); /* the last block */
    add(&b, 1, 2); /* with the fixed codes */
    int i = 0;
    while (i < len - 3) {
        uint32_t h = hash3(data + i);
        int most = len - i < MOST ? len - i : MOST;
        int best = 2, from = 0;
        int32_t *list = at[h];
        for (int j = count[h]; j-- > 0;) {
            if (list[j] <= i - WINDOW) break; /* The older ones are further. */
            if (best >= 3 && data[list[j] + best] != data[i + best]) continue;
            int d = common(data + list[j], data + i, most);
            if (d > best) {
                best = d;
                from = list[j];
                if (d == most) break;
            }
        }
        if (count[h] == 2 * KEEP) {
            memmove(list, list + KEEP, KEEP * sizeof *list);
            count[h] = KEEP;
        }
        list[count[h]++] = i;
        if (best >= 3 && best < most) {
            /* A longer match at the next byte makes this one a literal. */
            int next = len - i - 1 < MOST ? len - i - 1 : MOST;
            uint32_t g = hash3(data + i + 1);
            list = at[g];
            if (best < next) for (int j = count[g]; j-- > 0;) {
                if (list[j] <= i + 1 - WINDOW) break;
                if (data[list[j] + best] != data[i + 1 + best]) continue;
                if (common(data + list[j], data + i + 1, next) > best) { best = 0; break; }
            }
        }
        if (best >= 3) {
            int l = t->len_of[best], d = i - from, k = dist_of(d);
            add(&b, t->lit[257 + l].bits, t->lit[257 + l].n);
            add(&b, best - t->len[l].base, t->len[l].extra);
            add(&b, t->dist5[k], 5);
            add(&b, d - t->dist[k].base, t->dist[k].extra);
            i += best;
        } else {
            add(&b, t->lit[data[i]].bits, t->lit[data[i]].n);
            i++;
        }
    }
    for (; i < len; i++) add(&b, t->lit[data[i]].bits, t->lit[data[i]].n);
    add(&b, t->lit[256].bits, t->lit[256].n);
    if (b.n) add(&b, 0, 8 - b.n);
    end = b.out;
    /* A stream that got longer than the bytes themselves has them as they are. */
    if (end - start > (int64_t)len + 2 + ((int64_t)len + 32766) / 32767 * 5) {
        end = start + 2;
        for (int j = 0; j < len;) {
            int n = len - j > 32767 ? 32767 : len - j;
            *end++ = len - j == n;
            *end++ = (uint8_t)n;
            *end++ = (uint8_t)(n >> 8);
            *end++ = (uint8_t)~n;
            *end++ = (uint8_t)(~n >> 8);
            memcpy(end, data + j, n);
            end += n;
            j += n;
        }
    }
    uint32_t s1 = 1, s2 = 0;
    for (int j = 0; j < len;) {
        int stop = len - j > 5552 ? j + 5552 : len;
        for (; j < stop; j++) { s1 += data[j]; s2 += s1; }
        s1 %= 65521;
        s2 %= 65521;
    }
    *end++ = (uint8_t)(s2 >> 8); *end++ = (uint8_t)s2;
    *end++ = (uint8_t)(s1 >> 8); *end++ = (uint8_t)s1;
out:
    free(t);
    free(at);
    free(count);
    return end;
}

static inline int paeth(int a, int b, int c) {
    int pa = abs(b - c), pb = abs(a - c), pc = abs(a + b - 2 * c);
    int bc = pb <= pc ? b : c;
    return pa <= pb && pa <= pc ? a : bc;
}

static inline uint8_t filtered(int f, int x, int a, int b, int c) {
    return (uint8_t)(x - (f == 0 ? 0 : f == 1 ? a : f == 2 ? b : f == 3 ? (a + b) >> 1 : paeth(a, b, c)));
}

enum { PIECE = 64 };

/* True when n bytes from p are all 0. */
static int empty(const uint8_t *p, int n) {
    uint64_t any = 0, v;
    int i = 0;
    for (; i + 8 <= n; i += 8) { memcpy(&v, p + i, 8); any |= v; }
    for (; i < n; i++) any |= p[i];
    return any == 0;
}

/* Writes a row of n bytes with the filter whose bytes have the least sum. `x`
 * and `up` have 4 zeros before their first byte. `to` has only zeros. `some` has
 * room for the pieces of a row. */
static void row(uint8_t *restrict to, const uint8_t *restrict x, const uint8_t *restrict up, int n, int *restrict some) {
    int pieces = 0, best = 0, f = 0;
    for (int at = 0; at < n; at += PIECE) {
        int m = n - at < PIECE ? n - at : PIECE;
        /* Each filter gives zeros in a piece with nothing in it and near it. */
        if (!empty(x + at - 4, m + 4) || !empty(up + at - 4, m + 4)) some[pieces++] = at;
    }
    /* A sum only grows, so a filter ends when it is not the least any more. */
#define PASS(f_) do { int sum = 0; \
        for (int k = 0; k < pieces && (f_ == 0 || sum < best); k++) { \
            int at = some[k], end = n - at < PIECE ? n : at + PIECE; \
            for (int i = at; i < end; i++) sum += abs((int8_t)filtered(f_, x[i], x[i - 4], up[i], up[i - 4])); \
        } \
        if (f_ == 0 || sum < best) { best = sum; f = f_; } } while (0)
    PASS(0);
    /* No filter has a sum below 0. */
    if (best) { PASS(1); PASS(2); PASS(3); PASS(4); }
    *to++ = (uint8_t)f;
#define FILL(f_) for (int k = 0; k < pieces; k++) { \
        int at = some[k], end = n - at < PIECE ? n : at + PIECE; \
        for (int i = at; i < end; i++) to[i] = filtered(f_, x[i], x[i - 4], up[i], up[i - 4]); }
    switch (f) {
        case 0: memcpy(to, x, n); break;
        case 1: FILL(1); break;
        case 2: FILL(2); break;
        case 3: FILL(3); break;
        case 4: FILL(4); break;
    }
}

static uint8_t *word(uint8_t *o, uint32_t v) {
    o[0] = (uint8_t)(v >> 24); o[1] = (uint8_t)(v >> 16); o[2] = (uint8_t)(v >> 8); o[3] = (uint8_t)v;
    return o + 4;
}

static uint32_t crc32_of(const uint8_t *p, size_t n) {
    uint32_t t[256], c = ~0u;
    for (uint32_t i = 0; i < 256; i++) {
        uint32_t v = i;
        for (int k = 0; k < 8; k++) v = v >> 1 ^ (v & 1 ? 0xedb88320u : 0);
        t[i] = v;
    }
    while (n--) c = c >> 8 ^ t[(c ^ *p++) & 255];
    return ~c;
}

/* The PNG of w by h RGBA pixels, or NULL. The caller checks that the size is
 * above 0 and that (w * 4 + 1) * h fits in an int. free() gives it back. */
unsigned char *tg_png_write(const unsigned char *rgba, int w, int h, size_t *out_len) {
    size_t n = (size_t)w * 4, all = (n + 1) * h;
    uint8_t *filt = calloc(all, 1), *rows = calloc(2, n + 4), *png = NULL;
    int *some = malloc((n / PIECE + 1) * sizeof *some);
    if (!filt || !rows || !some) goto out;
    uint8_t *x = rows + 4, *up = x + n + 4;
    for (int y = 0; y < h; y++) {
        memcpy(x, rgba + y * n, n);
        row(filt + y * (n + 1), x, up, (int)n, some);
        uint8_t *was = x; x = up; up = was;
    }
    png = malloc(8 + 25 + 12 + room(all) + (all / 32767 + 1) * 5 + 12);
    if (!png) goto out;
    uint8_t *o = png;
    memcpy(o, "\211PNG\r\n\032\n", 8);
    o = word(o + 8, 13);
    memcpy(o, "IHDR", 4);
    word(word(o + 4, w), h);
    memcpy(o + 12, "\010\006\0\0\0", 5);
    o = word(o + 17, crc32_of(o, 17));
    uint8_t *data = o + 8, *end = deflate_fixed(filt, (int)all, data);
    if (!end) { free(png); png = NULL; goto out; }
    word(o, (uint32_t)(end - data));
    memcpy(o + 4, "IDAT", 4);
    o = word(end, crc32_of(o + 4, end - data + 4));
    memcpy(word(o, 0), "IEND\256\102\140\202", 8);
    *out_len = o + 12 - png;
out:
    free(filt);
    free(rows);
    free(some);
    return png;
}
