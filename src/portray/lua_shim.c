/* lua_shim.c — tiny C bridge to the embedded Lua 5.4, compiled into
 * libtile57.a. Lua's convenience macros (luaL_dostring, lua_pcall, ...) are
 * easiest to use from C, so the S-101 portrayal entry points live here and are
 * called from Zig via the C ABI.
 *
 * For now this is just a self-test proving Lua compiles, links, and runs inside
 * the C++ host. The real S-101 rule evaluation will grow here (or move to a Zig
 * @cImport of lua.h) at M6d. */
#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Accessors implemented in Zig (portray.zig) over the adapted cell features. */
extern size_t tgp_count(void);
extern int tgp_part(size_t *first, size_t *step);
extern const char *tgp_code(size_t i, size_t *len);
extern const char *tgp_primitive(size_t i, size_t *len);
extern const char *tgp_simple(size_t i, const char *path, size_t plen,
                              const char *code, size_t clen, size_t *len);
extern size_t tgp_complex_count(size_t i, const char *path, size_t plen,
                                const char *code, size_t clen);
extern void tgp_emit(size_t i, const char *instr, size_t len);
extern size_t tgp_points_count(size_t i);
extern void tgp_point(size_t i, size_t j, double *x, double *y, double *z);
extern size_t tgp_colocated(size_t i, size_t *out, size_t max);
extern unsigned int tgp_edge(size_t i, size_t *next, int *forward);
extern size_t tgp_edge_features(unsigned int rcid, size_t *out, size_t max);
extern int tgp_edge_quality(unsigned int rcid);
extern int tgp_danger_settings(size_t i, double *contour, double *depth, int *shallow);
extern size_t tgp_assoc_features(size_t i, const char *assoc, size_t assoc_len,
                                 const char *role, size_t role_len,
                                 size_t *out, size_t max);
/* The rule trace (portray.zig). tgp_traced(i): -1 when the pass has no trace,
 * else 1 when feature i is traced and 0 when it is not. tgp_trace: the one
 * entry into the trace record, with a TG_TRACE_* kind. */
extern int tgp_traced(size_t i);
extern void tgp_trace(int kind, size_t i, const char *a, size_t a_len,
                      const char *b, size_t b_len, int line);
enum { TG_TRACE_BEGIN = 0, TG_TRACE_END = 1, TG_TRACE_CALL = 2, TG_TRACE_ERR = 3 };

/* Catalogue accessors implemented in Zig (catalogue.zig). */
extern size_t tgc_feature_count(void);
extern const char *tgc_feature_code(size_t i, size_t *len);
extern size_t tgc_simple_count(void);
extern const char *tgc_simple_code(size_t i, size_t *len);
extern size_t tgc_complex_count(void);
extern const char *tgc_complex_code(size_t i, size_t *len);
extern size_t tgc_info_count(void);
extern const char *tgc_info_code(size_t i, size_t *len);
extern size_t tgc_role_count(void);
extern const char *tgc_role_code(size_t i, size_t *len);
extern size_t tgc_feature_assoc_count(void);
extern const char *tgc_feature_assoc_code(size_t i, size_t *len);
extern size_t tgc_info_assoc_count(void);
extern const char *tgc_info_assoc_code(size_t i, size_t *len);
extern size_t tgc_feature_binding_count(const char *code, size_t code_len);
extern size_t tgc_complex_binding_count(const char *code, size_t code_len);
extern size_t tgc_info_binding_count(const char *code, size_t code_len);
extern void tgc_binding(unsigned char kind, const char *code, size_t code_len, size_t j,
                        const char **ref, size_t *ref_len, int *lower, int *upper);
extern const char *tgc_simple_valuetype(const char *code, size_t code_len, size_t *len);

/* Embedded S-101 Lua rule source by `require` name (rules_embed.zig). Returns the
 * source bytes (or NULL if the module isn't embedded) so the rules can be loaded
 * from memory with no on-disk catalogue. */
extern const char *tg_embedded_lua(const char *name, size_t nlen, size_t *out_len);

/* Open the libraries the portrayal rules use, and no others. The rules need
 * base, table, string, math, utf8, and package (for `require`). The io, os,
 * debug, and coroutine libraries stay closed, so a rule cannot touch files,
 * run programs, or inspect the VM. From what is open, the calls that load code
 * from outside the rules search path go away:
 *  - base: dofile, loadfile, and load;
 *  - package: loadlib, cpath, and the C searchers. The preload and Lua-file
 *    searchers stay; install_embedded_searcher appends the embedded one.
 * The engine compiles chunks through the C API (luaL_loadbuffer), not `load`. */
static void tg_open_libs(lua_State *L) {
    static const luaL_Reg libs[] = {
        {LUA_GNAME, luaopen_base},
        {LUA_LOADLIBNAME, luaopen_package},
        {LUA_TABLIBNAME, luaopen_table},
        {LUA_STRLIBNAME, luaopen_string},
        {LUA_MATHLIBNAME, luaopen_math},
        {LUA_UTF8LIBNAME, luaopen_utf8},
        {NULL, NULL},
    };
    for (const luaL_Reg *lib = libs; lib->func; lib++) {
        luaL_requiref(L, lib->name, lib->func, 1);
        lua_pop(L, 1);
    }
    static const char *const base_drop[] = {"dofile", "loadfile", "load", NULL};
    for (const char *const *k = base_drop; *k; k++) {
        lua_pushnil(L);
        lua_setglobal(L, *k);
    }
    lua_getglobal(L, LUA_LOADLIBNAME);
    lua_pushnil(L);
    lua_setfield(L, -2, "loadlib");
    lua_pushnil(L);
    lua_setfield(L, -2, "cpath");
    /* Lua 5.4 searchers: 1 preload, 2 Lua file, 3 C library, 4 C root. */
    lua_getfield(L, -1, "searchers");
    lua_pushnil(L);
    lua_rawseti(L, -2, 4);
    lua_pushnil(L);
    lua_rawseti(L, -2, 3);
    lua_pop(L, 2); /* searchers, package */
}

/* Run a trivial Lua chunk and return its integer result, or a negative error.
 * Used to verify the embedded interpreter end to end. */
long tile57_diag_lua_selftest(void) {
    lua_State *L = luaL_newstate();
    if (!L) return -1;
    tg_open_libs(L);
    long result = -2;
    if (luaL_dostring(L, "return 6 * 7") == LUA_OK) {
        if (lua_isinteger(L, -1)) {
            result = (long)lua_tointeger(L, -1);
        }
    }
    lua_close(L);
    return result;
}

/* The embedded Lua version string (e.g. "Lua 5.4"). */
const char *tile57_diag_lua_version(void) { return LUA_VERSION; }

/* Value of the TILE57_S101_RULES env var (S-101 rules dir), or NULL. (Zig
 * env access is behind Io; reading it here keeps the rules lookup simple.)
 * Used only as a fallback when a caller's rules_dir argument is NULL. */
const char *tg_env_rules(void) { return getenv("TILE57_S101_RULES"); }

/* TILE57_COLORPROFILE override: if the env var names a readable colorProfile.xml,
 * slurp it whole and return its bytes with *len set; NULL when unset/unreadable so
 * the caller falls back to the embedded profile. Mirrors the TILE57_S101_RULES
 * on-disk rules override, but hands back BYTES (Zig's Colors.init parses a slice).
 * The buffer is intentionally never freed: it backs a process-lifetime colour table
 * whose token keys slice INTO it, so it must outlive every render (one leak/process). */
const char *tg_colorprofile_override(size_t *len) {
    const char *path = getenv("TILE57_COLORPROFILE");
    if (!path || !*path) return NULL;
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return NULL; }
    long n = ftell(f);
    if (n <= 0 || fseek(f, 0, SEEK_SET) != 0) { fclose(f); return NULL; }
    char *buf = (char *)malloc((size_t)n);
    if (!buf) { fclose(f); return NULL; }
    size_t got = fread(buf, 1, (size_t)n, f);
    fclose(f);
    if (got != (size_t)n) { free(buf); return NULL; }
    *len = got;
    return buf;
}

/* Suppress the per-cell "[s101] portrayed …" stderr summary. Set once before a
 * parallel bake (many threads would otherwise garble the progress output); read
 * read-only by tg_portray_run thereafter. */
static int g_portray_quiet = 0;
void tg_set_quiet(int q) { g_portray_quiet = q; }

/* TILE57_DEBUG env gate (read once, cached). When set (and not "0"), the framework Debug
 * channel (l_debug_entry) and the per-feature QUESMRK1 diagnostic (Zig tgp_emit) print to
 * stderr; default off, so a running server/bake isn't flooded by a chart's latent per-
 * feature rule errors. Exported for the Zig side. */
int tg_debug_enabled(void) {
    static int enabled = -1;
    if (enabled < 0) {
        const char *e = getenv("TILE57_DEBUG");
        enabled = (e && e[0] && e[0] != '0') ? 1 : 0;
    }
    return enabled;
}

/* S-101 context parameters for one tg_portray_run pass — the values the
 * driver's cp() lines hand to the rules. Field order/types mirror the Zig
 * extern struct in portray.zig (keep in sync). A NULL ctx means the DEFAULTS
 * below, which reproduce the fixed bake context byte-for-byte; a native
 * render passes the mariner's real settings. */
typedef struct tg_portray_ctx {
    int plain_boundaries;      /* S-52 §8.6.1 boundary symbolization */
    int simplified_symbols;    /* S-52 §11.2.2 point-symbol style */
    int radar_overlay;
    int four_shades;
    int full_light_lines;
    int ignore_scale_minimum;
    int shallow_water_dangers;
    double safety_contour;
    double safety_depth;
    double shallow_contour;
    double deep_contour;
    double safety_height;
    /* ISO 639-2 code the rules match featureName.language against. The
     * catalogue's GetFeatureName returns the entry whose language equals this,
     * and falls back to the nameUsage 1 entry when none does. */
    const char *preferred_language;
} tg_portray_ctx;

static const tg_portray_ctx tg_default_ctx = {
    /* bools */ 0, 0, 0, 1, 0, 0, 0,
    /* reals */ 30, 30, 2, 30, 0,
};

/* Push the context into Lua globals for the driver's cp() lines. Reals are
 * pre-formatted with %g so the default context yields the exact strings the
 * old static driver used ('30', '2', '0') — byte-identical rule behavior. */
static void tg_set_ctx_globals(lua_State *L, const tg_portray_ctx *ctx) {
    char num[64];
#define TG_SET_BOOL(name, v) do { lua_pushboolean(L, (v)); lua_setglobal(L, name); } while (0)
#define TG_SET_REAL(name, v) do { snprintf(num, sizeof num, "%g", (v)); lua_pushstring(L, num); lua_setglobal(L, name); } while (0)
    TG_SET_BOOL("PLAIN_BOUNDARIES", ctx->plain_boundaries);
    TG_SET_BOOL("SIMPLIFIED_SYMBOLS", ctx->simplified_symbols);
    TG_SET_BOOL("RADAR_OVERLAY", ctx->radar_overlay);
    TG_SET_BOOL("FOUR_SHADES", ctx->four_shades);
    TG_SET_BOOL("FULL_LIGHT_LINES", ctx->full_light_lines);
    TG_SET_BOOL("IGNORE_SCALE_MINIMUM", ctx->ignore_scale_minimum);
    TG_SET_BOOL("SHALLOW_WATER_DANGERS", ctx->shallow_water_dangers);
    TG_SET_REAL("SAFETY_CONTOUR", ctx->safety_contour);
    TG_SET_REAL("SAFETY_DEPTH", ctx->safety_depth);
    TG_SET_REAL("SHALLOW_CONTOUR", ctx->shallow_contour);
    TG_SET_REAL("DEEP_CONTOUR", ctx->deep_contour);
    TG_SET_REAL("SAFETY_HEIGHT", ctx->safety_height);
    lua_pushstring(L, ctx->preferred_language ? ctx->preferred_language : "eng");
    lua_setglobal(L, "PREFERRED_LANGUAGE");
#undef TG_SET_BOOL
#undef TG_SET_REAL
}

/* Stub Host* callbacks (used to prove the framework EXECUTES, not just loads).
 * The real ones, backed by the Zig S-57 cell + catalogue, replace these. */
static int l_empty_table(lua_State *L) {
    lua_newtable(L);
    return 1;
}
static int l_noop(lua_State *L) {
    (void)L;
    return 0;
}
/* HostDebuggerEntry(kind, message, ...): surface the framework's Debug channel, but ONLY
 * when the TILE57_DEBUG env var is set (default off — a running server/bake stays silent).
 * Enabled, it prints 'first_chance_error' (S100Scripting overrides the global error() to
 * raise this on EVERY error — the cause of every QUESMRK1 "?") and 'trace' (main.lua names
 * the class it fell back to Default for). Off by default because a chart carrying a handful
 * of latent per-feature rule errors floods the log as tiles re-portray — the many identical
 * "Invalid primitive type ..." lines are one such standard rule guard. Diagnose a "?" with:
 *   TILE57_DEBUG=1 tile57 bake <cell.000> -o /tmp/x 2>&1 | grep '\[s101:'
 * Performance ('*_performance') and 'break' entries are always ignored. */
/* True while a traced feature is in dispatch (tg_trace_begin .. tg_trace_end). */
static _Thread_local int tg_trace_active = 0;

static int l_debug_entry(lua_State *L) {
    /* A rule error of a traced feature goes to the trace: the first-chance
     * error, and the fallback note that main.lua gives for every error the
     * rule pcall catches ("Error: ...  Default symbology ..."). */
    if (tg_trace_active) {
        const char *k = lua_tostring(L, 1);
        size_t mlen = 0;
        const char *msg = lua_tolstring(L, 2, &mlen);
        if (k && msg &&
            (strcmp(k, "first_chance_error") == 0 ||
             (strcmp(k, "trace") == 0 && strncmp(msg, "Error: ", 7) == 0)))
            tgp_trace(TG_TRACE_ERR, 0, msg, mlen, NULL, 0, 0);
    }
    if (!tg_debug_enabled()) return 0;
    const char *kind = lua_tostring(L, 1);
    if (!kind) return 0;
    int is_err = strcmp(kind, "first_chance_error") == 0;
    if (is_err || strcmp(kind, "trace") == 0) {
        const char *msg = lua_tostring(L, 2);
        /* The Lua-5.4-vs-5.1 EqMetaMethod note (main.lua) fires once per lua_State — i.e.
         * per cell/thread — benign and high-volume, so drop it to keep the channel focused. */
        if (msg && strstr(msg, "Non-standard Lua processor")) return 0;
        fprintf(stderr, "[s101:%s] %s\n", is_err ? "error" : "trace", msg ? msg : "");
    }
    return 0;
}

static void register_host_stubs(lua_State *L) {
    static const char *empties[] = {
        "HostGetFeatureIDs", "HostGetFeatureTypeCodes", "HostGetInformationTypeCodes",
        "HostGetSimpleAttributeTypeCodes", "HostGetComplexAttributeTypeCodes",
        "HostGetRoleTypeCodes", "HostGetInformationAssociationTypeCodes",
        "HostGetFeatureAssociationTypeCodes", 0};
    static const char *noops[] = {
        "HostDebuggerEntry", "HostPortrayalEmit", "HostGetFeatureTypeInfo",
        "HostGetSimpleAttributeTypeInfo", "HostGetInformationTypeInfo",
        "HostGetComplexAttributeTypeInfo", "HostFeatureGetCode", "HostFeaturePrimitive",
        "HostFeaturePoints", "HostGetSpatial", "HostFeatureGetSimpleAttribute",
        "HostFeatureGetSpatialAssociations", "HostFeatureGetAssociatedFeatureIDs",
        "HostFeatureGetAssociatedInformationIDs", "HostSpatialGetAssociatedFeatureIDs",
        "HostSpatialGetAssociatedInformationIDs", "HostInformationTypeGetCode",
        "HostInformationTypeGetSimpleAttribute", "HostInformationTypeGetComplexAttributeCount",
        "HostFeatureGetComplexAttributeCount", "HostGetComplexAttributeCount", 0};
    for (int i = 0; empties[i]; i++) lua_register(L, empties[i], l_empty_table);
    for (int i = 0; noops[i]; i++) lua_register(L, noops[i], l_noop);
}

/* package.searchers entry that loads S-101 rule modules embedded in the binary
 * (tg_embedded_lua) rather than from the filesystem. Installed as the LAST
 * searcher, so an explicit on-disk rules dir (package.path, set from a --rules
 * flag or the vendored catalogue) still wins; this serves the rules when no such
 * directory is present — i.e. when tile57 runs as a standalone binary. Returns 2
 * (loader chunk + the module name) on a hit, or 1 (an explanatory string Lua
 * folds into the "module 'X' not found" message) on a miss. */
/* COMPILED-ONCE module cache.
 *
 * The searcher below compiles Lua source: lexer, parser, code generator. The
 * bake stands up a fresh VM up to three times per chart (base, plain
 * boundaries, simplified symbols) and each one `require`s the five framework
 * modules, so a 7,224-cell exchange set compiled them about 100,000 times.
 * Lua's code generator was the largest single item in an Android bake profile,
 * ahead of every piece of chart work.
 *
 * Keeping the VM itself would be faster still, and is wrong: the framework
 * carries per-dataset state, and the golden Part-9 streams change when a second
 * chart runs in a state the first one used. So the STATE stays per pass and only
 * the compiled bytecode is kept — `lua_dump` once, undump after. Same isolation,
 * without the compiler.
 *
 * Thread-local: the bake runs a worker per core, and this way the cache needs no
 * lock. It costs one copy of the bytecode per worker.
 */
/* The catalogue is not five modules: the framework requires a rule module per
 * feature class on demand, and a national bake touches hundreds of them. Sized
 * at 16 this cached the framework and recompiled every rule — 3,741 misses
 * against 2,031 hits over sixty charts, which is why it bought nothing. */
#define TG_BC_MAX 1024

typedef struct {
    char name[64];
    size_t nlen;
    unsigned char *buf;
    size_t len;
} tg_bc_entry;

static _Thread_local tg_bc_entry tg_bc_cache[TG_BC_MAX];
static _Thread_local int tg_bc_count = 0;

static int tg_bc_writer(lua_State *L, const void *p, size_t sz, void *ud) {
    (void)L;
    tg_bc_entry *e = (tg_bc_entry *)ud;
    unsigned char *nb = (unsigned char *)realloc(e->buf, e->len + sz);
    if (!nb) return 1; /* out of memory: the caller drops the entry */
    memcpy(nb + e->len, p, sz);
    e->buf = nb;
    e->len += sz;
    return 0;
}

static const tg_bc_entry *tg_bc_find(const char *name, size_t nlen) {
    for (int i = 0; i < tg_bc_count; i++) {
        if (tg_bc_cache[i].nlen == nlen && memcmp(tg_bc_cache[i].name, name, nlen) == 0)
            return &tg_bc_cache[i];
    }
    return NULL;
}

/* Dump the loader sitting on top of the stack. Leaves it there: the searcher
 * still has to return it. Debug info is kept (strip = 0) so a rule error still
 * names its file and line. */
static void tg_bc_store(lua_State *L, const char *name, size_t nlen) {
    if (tg_bc_count >= TG_BC_MAX || nlen >= sizeof(tg_bc_cache[0].name)) return;
    tg_bc_entry *e = &tg_bc_cache[tg_bc_count];
    e->buf = NULL;
    e->len = 0;
    memcpy(e->name, name, nlen);
    e->nlen = nlen;
    if (lua_dump(L, tg_bc_writer, e, 0) == 0 && e->buf != NULL) {
        tg_bc_count++;
    } else {
        free(e->buf);
        e->buf = NULL;
    }
}

static int embedded_lua_searcher(lua_State *L) {
    size_t nlen = 0;
    const char *name = luaL_checklstring(L, 1, &nlen);
    size_t len = 0;
    const char *src = tg_embedded_lua(name, nlen, &len);
    if (!src) {
        /* Lua's own formatter (not libc printf) — folded into "module 'x' not found". */
        lua_pushfstring(L, "\n\tno embedded module '%s'", name);
        return 1;
    }
    /* Chunk name "@<name>.lua" ('@' => Lua shows it as a file path in tracebacks),
     * built with bounded memcpy — NOT snprintf: this runs on the baker's worker
     * threads, and musl's vfprintf is unsafe there (it crashed under parallel load). */
    char chunk[160];
    size_t n = nlen < sizeof(chunk) - 6 ? nlen : sizeof(chunk) - 6;
    chunk[0] = '@';
    memcpy(chunk + 1, name, n);
    memcpy(chunk + 1 + n, ".lua", 4);
    chunk[1 + n + 4] = '\0';
    /* Already compiled on this thread: undump rather than recompile. Lua reads
     * the binary signature and skips the whole front end. */
    const tg_bc_entry *hit = tg_bc_find(name, nlen);
    if (hit != NULL) {
        if (luaL_loadbuffer(L, (const char *)hit->buf, hit->len, chunk) != LUA_OK)
            return lua_error(L);
        lua_pushstring(L, name);
        return 2;
    }
    if (luaL_loadbuffer(L, src, len, chunk) != LUA_OK)
        return lua_error(L); /* loader error already on the stack */
    tg_bc_store(L, name, nlen);
    lua_pushstring(L, name); /* passed to the loader as its 2nd arg, like the file searcher */
    return 2;
}

/* Append embedded_lua_searcher to package.searchers (after the default
 * filesystem searchers, so an on-disk rules dir takes precedence). Call once per
 * state, after tg_open_libs (which creates the package library). */
static void install_embedded_searcher(lua_State *L) {
    lua_getglobal(L, "package");
    if (!lua_istable(L, -1)) { lua_pop(L, 1); return; }
    lua_getfield(L, -1, "searchers");
    if (!lua_istable(L, -1)) { lua_pop(L, 2); return; }
    lua_Integer n = (lua_Integer)lua_rawlen(L, -1);
    lua_pushcfunction(L, embedded_lua_searcher);
    lua_rawseti(L, -2, n + 1);
    lua_pop(L, 2); /* searchers, package */
}

/* ---- the rules directory on package.path --------------------------------
 * The directory goes into package.path as DATA: a Lua string pushed through
 * the C API and joined by lua_concat. It never becomes Lua source, so a quote,
 * a "]]", a newline, or ".." in the path cannot change what runs. The path
 * must not hold a NUL (C callers would see a shorter path), a ';' (the
 * package.path separator), or a '?' (the module-name slot). Such a path is
 * rejected, not changed. */
static int set_rules_path_k(lua_State *L) {
    /* stack: dir */
    lua_getglobal(L, "package");
    luaL_checktype(L, -1, LUA_TTABLE);
    lua_pushvalue(L, 1);
    lua_pushliteral(L, "/?.lua;");
    lua_getfield(L, -3, "path");
    luaL_checktype(L, -1, LUA_TSTRING);
    lua_concat(L, 3);
    lua_setfield(L, -2, "path");
    return 0;
}

static int set_rules_path(lua_State *L, const char *dir, size_t len) {
    if (len == 0 || memchr(dir, 0, len) || memchr(dir, ';', len) || memchr(dir, '?', len))
        return -2; /* the caller reports it */
    lua_pushcfunction(L, set_rules_path_k);
    lua_pushlstring(L, dir, len);
    if (lua_pcall(L, 1, 0, 0) != LUA_OK) {
        fprintf(stderr, "[s101] package.path: %s\n", lua_tostring(L, -1));
        lua_pop(L, 1);
        return -1;
    }
    return 0;
}

static int set_rules_path_report(lua_State *L, const char *dir, size_t len) {
    int rc = set_rules_path(L, dir, len);
    if (rc == -2) fprintf(stderr, "[s101] package.path: the rules path holds a NUL, ';', or '?'\n");
    return rc;
}

/* Test hook: set the rules path on a fresh state, then check that package.path
 * starts with "<dir>/?.lua;" byte for byte and that no Lua ran (the global
 * T57_HIT stays nil). Returns -1 when the path is rejected, 0 when the check
 * passes, and 1 when it fails. */
int tg_rules_path_probe(const char *dir, size_t len) {
    lua_State *L = luaL_newstate();
    if (!L) return 1;
    tg_open_libs(L);
    if (set_rules_path(L, dir, len) != 0) {
        lua_close(L);
        return -1;
    }
    int rc = 1;
    lua_getglobal(L, "T57_HIT");
    int hit = !lua_isnil(L, -1);
    lua_pop(L, 1);
    lua_getglobal(L, "package");
    lua_getfield(L, -1, "path");
    size_t plen = 0;
    const char *path = lua_tolstring(L, -1, &plen);
    if (!hit && path && plen >= len + 7 && memcmp(path, dir, len) == 0 &&
        memcmp(path + len, "/?.lua;", 7) == 0)
        rc = 0;
    lua_close(L);
    return rc;
}

/* Prove the framework EXECUTES in embedded Lua 5.4: with stub Host callbacks and
 * an empty feature set, initialize the portrayal context and report the
 * FeaturePortrayalItems count (0). Returns 0 on success, negative on error. */
int tile57_diag_run_framework(const char *dir) {
    lua_State *L = luaL_newstate();
    if (!L) return -100;
    tg_open_libs(L);
    install_embedded_searcher(L); /* embedded rules fall back when `dir` has none */
    int rc = 0;
    if (set_rules_path_report(L, dir, strlen(dir)) != 0) {
        rc = -1;
    } else {
        register_host_stubs(L);
        if (luaL_dostring(L,
                "require 'S100Scripting'; require 'PortrayalModel'; "
                "require 'PortrayalAPI'; require 'Default'; require 'main'") != LUA_OK) {
            fprintf(stderr, "[s101] framework load: %s\n", lua_tostring(L, -1));
            rc = -2;
        } else if (luaL_dostring(L,
                       "PortrayalInitializeContextParameters({Type='array:ContextParameter'}); "
                       "return #portrayalContext.FeaturePortrayalItems") != LUA_OK) {
            fprintf(stderr, "[s101] framework run: %s\n", lua_tostring(L, -1));
            rc = -3;
        } else {
            fprintf(stderr, "[s101] framework EXECUTED OK in %s; FeaturePortrayalItems=%lld\n",
                    LUA_VERSION, (long long)lua_tointeger(L, -1));
        }
    }
    lua_close(L);
    return rc;
}

/* ---- minimal catalogue + one synthetic DepthArea feature ----------------
 * Enough of the Host* contract (hardcoded) to run the REAL DepthArea.lua rule
 * and prove it emits real S-101 instructions. The production binding replaces
 * these with the Zig s57.Cell + a parsed FeatureCatalogue. */

static int l_arr_DepthArea(lua_State *L) { /* HostGetFeatureTypeCodes */
    lua_newtable(L);
    lua_pushstring(L, "DepthArea");
    lua_rawseti(L, -2, 1);
    return 1;
}
static int l_arr_depth_attrs(lua_State *L) { /* HostGetSimpleAttributeTypeCodes */
    lua_newtable(L);
    lua_pushstring(L, "depthRangeMinimumValue");
    lua_rawseti(L, -2, 1);
    lua_pushstring(L, "depthRangeMaximumValue");
    lua_rawseti(L, -2, 2);
    return 1;
}
static void push_binding(lua_State *L, const char *name) {
    lua_newtable(L);
    lua_pushinteger(L, 1);
    lua_setfield(L, -2, "UpperMultiplicity");
    lua_pushinteger(L, 0);
    lua_setfield(L, -2, "LowerMultiplicity");
    lua_setfield(L, -2, name); /* bindings[name] = {...} (bindings table at -2) */
}
/* Add a guaranteed binding ONLY if the catalogue didn't already bind it (the
 * AttributeBindings table is at the stack top). Mirrors Go's withGuaranteed: a
 * blind push would clobber the catalogue's real multiplicity — e.g. it would
 * overwrite RadioCallingInPoint's array-valued orientationValue (Upper=2) with a
 * scalar (Upper=1), so the rule's feature.orientationValue[1] indexes a nil. */
static void push_binding_if_absent(lua_State *L, const char *name) {
    lua_getfield(L, -1, name); /* AttributeBindings[name] */
    int absent = lua_isnil(L, -1);
    lua_pop(L, 1);
    if (absent) push_binding(L, name);
}
static int l_feature_type_info(lua_State *L) { /* HostGetFeatureTypeInfo(code) */
    const char *code = luaL_checkstring(L, 1);
    lua_newtable(L);
    lua_pushstring(L, "FeatureTypeInfo");
    lua_setfield(L, -2, "Type");
    lua_pushstring(L, code);
    lua_setfield(L, -2, "Code");
    lua_newtable(L); /* AttributeBindings */
    push_binding(L, "depthRangeMinimumValue");
    push_binding(L, "depthRangeMaximumValue");
    lua_setfield(L, -2, "AttributeBindings");
    return 1;
}
static int l_simple_attr_info(lua_State *L) { /* HostGetSimpleAttributeTypeInfo(code) */
    const char *code = luaL_checkstring(L, 1);
    lua_newtable(L);
    lua_pushstring(L, "SimpleAttributeInfo");
    lua_setfield(L, -2, "Type");
    lua_pushstring(L, code);
    lua_setfield(L, -2, "Code");
    lua_pushstring(L, "real");
    lua_setfield(L, -2, "ValueType");
    return 1;
}
static int l_feature_ids(lua_State *L) {
    lua_newtable(L);
    lua_pushstring(L, "f1");
    lua_rawseti(L, -2, 1);
    return 1;
}
static int l_feature_code(lua_State *L) {
    (void)L;
    lua_pushstring(L, "DepthArea");
    return 1;
}
static int l_feature_primitive(lua_State *L) {
    (void)L;
    lua_pushstring(L, "Surface");
    return 1;
}
static int l_feature_points(lua_State *L) { /* small exterior ring (lon,lat,depth strings) */
    static const char *ring[][2] = {
        {"-76.50", "38.90"}, {"-76.40", "38.90"}, {"-76.40", "38.98"}, {"-76.50", "38.98"}};
    lua_newtable(L);
    for (int i = 0; i < 4; i++) {
        lua_newtable(L);
        lua_pushstring(L, ring[i][0]);
        lua_rawseti(L, -2, 1);
        lua_pushstring(L, ring[i][1]);
        lua_rawseti(L, -2, 2);
        lua_pushstring(L, "0");
        lua_rawseti(L, -2, 3);
        lua_rawseti(L, -2, i + 1);
    }
    return 1;
}
static int l_feature_simple_attr(lua_State *L) { /* (id, path, code) -> {value} */
    const char *code = luaL_checkstring(L, 3);
    lua_newtable(L);
    if (strcmp(code, "depthRangeMinimumValue") == 0) {
        lua_pushstring(L, "5");
        lua_rawseti(L, -2, 1);
    } else if (strcmp(code, "depthRangeMaximumValue") == 0) {
        lua_pushstring(L, "10");
        lua_rawseti(L, -2, 1);
    }
    return 1;
}
static int l_zero(lua_State *L) {
    lua_pushinteger(L, 0);
    return 1;
}
static int l_true(lua_State *L) {
    lua_pushboolean(L, 1);
    return 1;
}
static int l_empty_string(lua_State *L) {
    lua_pushstring(L, "");
    return 1;
}

/* Run the REAL DepthArea rule against a synthetic feature; print the emitted
 * S-101 instruction stream. Proves the portrayal path end to end. */
int tile57_diag_portray_demo(const char *dir) {
    lua_State *L = luaL_newstate();
    if (!L) return -100;
    tg_open_libs(L);
    install_embedded_searcher(L); /* embedded rules fall back when `dir` has none */
    if (set_rules_path_report(L, dir, strlen(dir)) != 0) {
        lua_close(L);
        return -1;
    }
    /* catalogue + feature Host* (real, minimal) */
    lua_register(L, "HostGetFeatureTypeCodes", l_arr_DepthArea);
    lua_register(L, "HostGetSimpleAttributeTypeCodes", l_arr_depth_attrs);
    lua_register(L, "HostGetFeatureTypeInfo", l_feature_type_info);
    lua_register(L, "HostGetSimpleAttributeTypeInfo", l_simple_attr_info);
    lua_register(L, "HostGetFeatureIDs", l_feature_ids);
    lua_register(L, "HostFeatureGetCode", l_feature_code);
    lua_register(L, "_HostFeaturePrimitive", l_feature_primitive);
    lua_register(L, "_HostFeaturePoints", l_feature_points);
    lua_register(L, "HostFeatureGetSimpleAttribute", l_feature_simple_attr);
    lua_register(L, "HostFeatureGetComplexAttributeCount", l_zero);
    lua_register(L, "HostPortrayalEmit", l_true);
    lua_register(L, "HostDebuggerEntry", l_debug_entry);
    /* empty catalogue tables */
    lua_register(L, "HostGetInformationTypeCodes", l_empty_table);
    lua_register(L, "HostGetComplexAttributeTypeCodes", l_empty_table);
    lua_register(L, "HostGetRoleTypeCodes", l_empty_table);
    lua_register(L, "HostGetInformationAssociationTypeCodes", l_empty_table);
    lua_register(L, "HostGetFeatureAssociationTypeCodes", l_empty_table);
    lua_register(L, "HostFeatureGetAssociatedFeatureIDs", l_empty_table);
    lua_register(L, "HostFeatureGetAssociatedInformationIDs", l_empty_table);
    lua_register(L, "HostSpatialGetAssociatedFeatureIDs", l_empty_table);
    lua_register(L, "HostSpatialGetAssociatedInformationIDs", l_empty_table);
    lua_register(L, "HostInformationTypeGetCode", l_empty_string);
    lua_register(L, "HostInformationTypeGetSimpleAttribute", l_empty_table);
    lua_register(L, "HostInformationTypeGetComplexAttributeCount", l_zero);

    if (luaL_dostring(L,
            "require 'S100Scripting'; require 'PortrayalModel'; "
            "require 'PortrayalAPI'; require 'Default'; require 'main'") != LUA_OK) {
        fprintf(stderr, "[s101] framework load: %s\n", lua_tostring(L, -1));
        lua_close(L);
        return -2;
    }
    /* spatial glue (surfaces -> exterior ring), mirrors the Go engine */
    static const char *spatial_glue =
        "function HostFeatureGetSpatialAssociations(fid)\n"
        "  local pt=_HostFeaturePrimitive(fid); if pt=='' then return nil end\n"
        "  local arr={Type='array:SpatialAssociation'}\n"
        "  arr[1]=CreateSpatialAssociation(pt, fid..'#'..string.sub(pt,1,1), Orientation.Forward)\n"
        "  return arr\nend\n"
        "function HostGetSpatial(sid)\n"
        "  if string.sub(sid,-2)=='#S' then\n"
        "    local fid=string.sub(sid,1,-3)\n"
        "    local ext=CreateSpatialAssociation('Curve', fid..'#exterior', Orientation.Forward)\n"
        "    return CreateSurface(ext, {})\n  end\n"
        "  return nil\nend\n";
    if (luaL_dostring(L, spatial_glue) != LUA_OK) {
        fprintf(stderr, "[s101] spatial glue: %s\n", lua_tostring(L, -1));
        lua_close(L);
        return -3;
    }
    /* dispatch one feature through its rule, collect DrawingInstructions */
    static const char *driver =
        "local cps={Type='array:ContextParameter'}\n"
        "local function cp(n,t,d) table.insert(cps, PortrayalCreateContextParameter(n,t,d)) end\n"
        "cp('RadarOverlay','boolean','false')\n"
        "cp('PlainBoundaries','boolean', PLAIN_BOUNDARIES and 'true' or 'false')\n"
        "cp('SimplifiedSymbols','boolean', SIMPLIFIED_SYMBOLS and 'true' or 'false')\n"
        "cp('FourShades','boolean','true')\n"
        "cp('FullLightLines','boolean','false'); cp('IgnoreScaleMinimum','boolean','false')\n"
        "cp('ShallowWaterDangers','boolean','false'); cp('SafetyContour','real','30')\n"
        "cp('SafetyDepth','real','30'); cp('ShallowContour','real','2')\n"
        "cp('DeepContour','real','30'); cp('SafetyHeight','real','0')\n"
        "cp('PreferredLanguage','text', PREFERRED_LANGUAGE)\n"
        "PortrayalInitializeContextParameters(cps)\n"
        "local out={}\n"
        "local ctx=portrayalContext.ContextParameters\n"
        "for _,item in ipairs(portrayalContext.FeaturePortrayalItems) do\n"
        "  local feature=item.Feature\n"
        "  local fp=item:NewFeaturePortrayal()\n"
        "  local ok,err=pcall(function() require(feature.Code); _G[feature.Code](feature,fp,ctx) end)\n"
        "  if ok then out[#out+1]=table.concat(fp.DrawingInstructions, ';')\n"
        "  else out[#out+1]='ERROR:'..tostring(err) end\nend\n"
        "return table.concat(out, ' || ')\n";
    if (luaL_dostring(L, driver) != LUA_OK) {
        fprintf(stderr, "[s101] dispatch: %s\n", lua_tostring(L, -1));
        lua_close(L);
        return -4;
    }
    fprintf(stderr, "[s101] DepthArea portrayal -> %s\n", lua_tostring(L, -1));
    lua_close(L);
    return 0;
}

/* ---- cell-driven portrayal (Host* backed by the Zig adapted features + the
 *      real Feature Catalogue via tgc_* accessors) ------------------------- */

/* Build {ref -> {UpperMultiplicity, LowerMultiplicity}} for a feature(0)/
 * complex(1)/information(2) code from the catalogue. AttributeBindings is at -1. */
static void bindings_from_cat(lua_State *L, unsigned char kind, const char *code, size_t clen) {
    size_t n = (kind == 0)   ? tgc_feature_binding_count(code, clen)
               : (kind == 1) ? tgc_complex_binding_count(code, clen)
                             : tgc_info_binding_count(code, clen);
    for (size_t j = 0; j < n; j++) {
        const char *ref = "";
        size_t rl = 0;
        int lo = 0, up = 1;
        tgc_binding(kind, code, clen, j, &ref, &rl, &lo, &up);
        lua_newtable(L);
        lua_pushinteger(L, up < 0 ? (1 << 30) : up);
        lua_setfield(L, -2, "UpperMultiplicity");
        lua_pushinteger(L, lo);
        lua_setfield(L, -2, "LowerMultiplicity");
        lua_pushlstring(L, ref, rl);
        lua_pushvalue(L, -2);    /* dup binding table */
        lua_settable(L, -4);     /* bindings[ref] = {...} */
        lua_pop(L, 1);           /* pop the leftover binding table */
    }
}
static int lp_feature_codes(lua_State *L) {
    size_t n = tgc_feature_count();
    lua_newtable(L);
    for (size_t i = 0; i < n; i++) {
        size_t len = 0;
        const char *c = tgc_feature_code(i, &len);
        lua_pushlstring(L, c, len);
        lua_rawseti(L, -2, (lua_Integer)(i + 1));
    }
    return 1;
}
static int lp_simple_codes(lua_State *L) {
    size_t n = tgc_simple_count();
    lua_newtable(L);
    for (size_t i = 0; i < n; i++) {
        size_t len = 0;
        const char *c = tgc_simple_code(i, &len);
        lua_pushlstring(L, c, len);
        lua_rawseti(L, -2, (lua_Integer)(i + 1));
    }
    return 1;
}
static int lp_complex_codes(lua_State *L) {
    size_t n = tgc_complex_count();
    lua_newtable(L);
    for (size_t i = 0; i < n; i++) {
        size_t len = 0;
        const char *c = tgc_complex_code(i, &len);
        lua_pushlstring(L, c, len);
        lua_rawseti(L, -2, (lua_Integer)(i + 1));
    }
    return 1;
}
static int lp_feature_info(lua_State *L) { /* HostGetFeatureTypeInfo(code) */
    size_t clen = 0;
    const char *code = luaL_checklstring(L, 1, &clen);
    lua_newtable(L);
    lua_pushstring(L, "FeatureTypeInfo");
    lua_setfield(L, -2, "Type");
    lua_pushlstring(L, code, clen);
    lua_setfield(L, -2, "Code");
    lua_newtable(L);
    bindings_from_cat(L, 0, code, clen);
    /* Guaranteed attrs (mirror Go's withGuaranteed): some rules read these
     * without the nil-safe '!' on feature types the catalogue doesn't bind them
     * to. Binding them makes such a read return nil instead of erroring — but
     * only when the catalogue itself doesn't bind them, so we don't override a
     * real (e.g. array-valued) multiplicity. */
    push_binding_if_absent(L, "inTheWater");
    push_binding_if_absent(L, "orientationValue");
    push_binding_if_absent(L, "topmark");
    lua_setfield(L, -2, "AttributeBindings");
    return 1;
}
static int lp_info_codes(lua_State *L) { /* HostGetInformationTypeCodes() */
    size_t n = tgc_info_count();
    lua_newtable(L);
    for (size_t i = 0; i < n; i++) {
        size_t len = 0;
        const char *c = tgc_info_code(i, &len);
        lua_pushlstring(L, c, len);
        lua_rawseti(L, -2, (lua_Integer)(i + 1));
    }
    return 1;
}
/* HostGetRoleTypeCodes / HostGetFeatureAssociationTypeCodes /
 * HostGetInformationAssociationTypeCodes: 1-based arrays of the catalogue code
 * strings. S100Scripting.lua GetTypeInfo() builds the Role/FeatureAssociation/
 * InformationAssociation Infos inline from these (no per-code Info callback). */
static int lp_role_codes(lua_State *L) {
    size_t n = tgc_role_count();
    lua_newtable(L);
    for (size_t i = 0; i < n; i++) {
        size_t len = 0;
        const char *c = tgc_role_code(i, &len);
        lua_pushlstring(L, c, len);
        lua_rawseti(L, -2, (lua_Integer)(i + 1));
    }
    return 1;
}
static int lp_feature_assoc_codes(lua_State *L) {
    size_t n = tgc_feature_assoc_count();
    lua_newtable(L);
    for (size_t i = 0; i < n; i++) {
        size_t len = 0;
        const char *c = tgc_feature_assoc_code(i, &len);
        lua_pushlstring(L, c, len);
        lua_rawseti(L, -2, (lua_Integer)(i + 1));
    }
    return 1;
}
static int lp_info_assoc_codes(lua_State *L) {
    size_t n = tgc_info_assoc_count();
    lua_newtable(L);
    for (size_t i = 0; i < n; i++) {
        size_t len = 0;
        const char *c = tgc_info_assoc_code(i, &len);
        lua_pushlstring(L, c, len);
        lua_rawseti(L, -2, (lua_Integer)(i + 1));
    }
    return 1;
}
static int lp_info_info(lua_State *L) { /* HostGetInformationTypeInfo(code) */
    size_t clen = 0;
    const char *code = luaL_checklstring(L, 1, &clen);
    lua_newtable(L);
    lua_pushstring(L, "InformationTypeInfo");
    lua_setfield(L, -2, "Type");
    lua_pushlstring(L, code, clen);
    lua_setfield(L, -2, "Code");
    lua_newtable(L);
    bindings_from_cat(L, 2, code, clen);
    lua_setfield(L, -2, "AttributeBindings");
    return 1;
}
static int lp_complex_info(lua_State *L) { /* HostGetComplexAttributeTypeInfo(code) */
    size_t clen = 0;
    const char *code = luaL_checklstring(L, 1, &clen);
    lua_newtable(L);
    lua_pushstring(L, "ComplexAttributeInfo");
    lua_setfield(L, -2, "Type");
    lua_pushlstring(L, code, clen);
    lua_setfield(L, -2, "Code");
    lua_newtable(L);
    bindings_from_cat(L, 1, code, clen);
    lua_setfield(L, -2, "AttributeBindings");
    return 1;
}
static int lp_simple_info(lua_State *L) { /* HostGetSimpleAttributeTypeInfo(code) */
    size_t clen = 0;
    const char *code = luaL_checklstring(L, 1, &clen);
    size_t vl = 0;
    const char *vt = tgc_simple_valuetype(code, clen, &vl);
    lua_newtable(L);
    lua_pushstring(L, "SimpleAttributeInfo");
    lua_setfield(L, -2, "Type");
    lua_pushlstring(L, code, clen);
    lua_setfield(L, -2, "Code");
    lua_pushlstring(L, vt, vl);
    lua_setfield(L, -2, "ValueType");
    return 1;
}
/* ---- feature IDs from Lua -------------------------------------------------
 * The rules hand back the feature IDs that HostGetFeatureIDs gave them: decimal
 * strings "0".."n-1". A rule, a custom rules folder, or a bad chart can hand
 * back any value, so each ID is parsed strictly (digits only, no sign, no
 * overflow) and checked against tgp_count() before it reaches a Zig slice. A
 * bad ID raises a Lua error; it never becomes an index. */
static size_t fid_parse(lua_State *L, const char *s, size_t len) {
    size_t n = tgp_count();
    size_t v = 0;
    if (len == 0 || len > 20) luaL_error(L, "bad feature ID");
    for (size_t k = 0; k < len; k++) {
        if (s[k] < '0' || s[k] > '9') luaL_error(L, "bad feature ID");
        size_t d = (size_t)(s[k] - '0');
        if (v > (SIZE_MAX - d) / 10) luaL_error(L, "bad feature ID");
        v = v * 10 + d;
    }
    if (v >= n) luaL_error(L, "feature ID out of range");
    return v;
}

static size_t check_fid(lua_State *L, int arg) {
    if (lua_type(L, arg) == LUA_TNUMBER) { /* an integer ID is also accepted */
        int ok = 0;
        lua_Integer k = lua_tointegerx(L, arg, &ok);
        if (!ok || k < 0 || (lua_Unsigned)k >= (lua_Unsigned)tgp_count())
            luaL_error(L, "feature ID out of range");
        return (size_t)k;
    }
    luaL_checktype(L, arg, LUA_TSTRING);
    size_t len = 0;
    const char *s = lua_tolstring(L, arg, &len);
    return fid_parse(L, s, len);
}

static int lp_feature_ids(lua_State *L) {
    lua_newtable(L);
    size_t n = tgp_count();
    for (size_t i = 0; i < n; i++) {
        char id[24];
        snprintf(id, sizeof id, "%zu", i);
        lua_pushstring(L, id);
        lua_rawseti(L, -2, (lua_Integer)(i + 1));
    }
    return 1;
}
static int lp_feature_code(lua_State *L) {
    size_t i = check_fid(L, 1);
    size_t len = 0;
    const char *s = tgp_code(i, &len);
    lua_pushlstring(L, s, len);
    return 1;
}
static int lp_feature_primitive(lua_State *L) {
    size_t i = check_fid(L, 1);
    size_t len = 0;
    const char *s = tgp_primitive(i, &len);
    lua_pushlstring(L, s, len);
    return 1;
}
/* _HostFeaturePoints(fid) -> array of {x,y,z} string triples (CreatePoint takes
 * strings). Backs the #P / #M spatial glue so HostGetSpatial returns a real
 * Point/MultiPoint instead of nil (a nil Point makes the framework's GetSpatial
 * recurse forever -> "C stack overflow"). */
static int lp_feature_points(lua_State *L) {
    size_t i = check_fid(L, 1);
    size_t n = tgp_points_count(i);
    lua_newtable(L);
    for (size_t j = 0; j < n; j++) {
        double x = 0, y = 0, z = 0;
        tgp_point(i, j, &x, &y, &z);
        char b[32];
        lua_newtable(L);
        snprintf(b, sizeof b, "%.10g", x);
        lua_pushstring(L, b);
        lua_rawseti(L, -2, 1);
        snprintf(b, sizeof b, "%.10g", y);
        lua_pushstring(L, b);
        lua_rawseti(L, -2, 2);
        snprintf(b, sizeof b, "%.10g", z);
        lua_pushstring(L, b);
        lua_rawseti(L, -2, 3);
        lua_rawseti(L, -2, (lua_Integer)(j + 1));
    }
    return 1;
}
/* The RCID of an edge spatial ID ("<rcid>#E"), or 0 for another spatial. */
static unsigned int edge_rcid(const char *sid, size_t slen) {
    unsigned long v = 0;
    if (slen < 3 || slen > 12 || sid[slen - 2] != '#' || sid[slen - 1] != 'E') return 0;
    for (size_t k = 0; k < slen - 2; k++) {
        if (sid[k] < '0' || sid[k] > '9') return 0;
        v = v * 10 + (unsigned long)(sid[k] - '0');
    }
    return v > UINT32_MAX ? 0 : (unsigned int)v;
}
/* _HostFeatureEdges(fid) -> array of {spatialID, forward} for the edges of a
 * feature whose rule reads them one by one. Empty for each other feature. */
static int lp_feature_edges(lua_State *L) {
    size_t i = check_fid(L, 1);
    lua_newtable(L);
    size_t next = 0;
    int forward = 1;
    unsigned int rcid;
    for (lua_Integer n = 1; (rcid = tgp_edge(i, &next, &forward)) != 0; n++) {
        char id[24];
        snprintf(id, sizeof id, "%u#E", rcid);
        lua_newtable(L);
        lua_pushstring(L, id);
        lua_rawseti(L, -2, 1);
        lua_pushboolean(L, forward);
        lua_rawseti(L, -2, 2);
        lua_rawseti(L, -2, n);
    }
    return 1;
}
/* _HostEdgeQuality(spatialID) -> qualityOfHorizontalMeasurement, or nil. */
static int lp_edge_quality(lua_State *L) {
    size_t slen = 0;
    const char *sid = luaL_checklstring(L, 1, &slen);
    int q = tgp_edge_quality(edge_rcid(sid, slen));
    if (q == 0) return 0;
    char v[16];
    snprintf(v, sizeof v, "%d", q);
    lua_pushstring(L, v);
    return 1;
}
/* _HostPart(): nothing when this state makes all runs of a danger pass. Else the first
 * place, counted from 1, in the list of HostGetFeatureIDs, and the step to the next. */
static int lp_part(lua_State *L) {
    size_t first = 0, step = 1;
    if (!tgp_part(&first, &step)) return 0;
    lua_pushinteger(L, (lua_Integer)first + 1);
    lua_pushinteger(L, (lua_Integer)step);
    return 2;
}

/* _HostDangerSettings(featureID): SafetyContour, SafetyDepth, and
 * ShallowWaterDangers of the feature in a danger pass, as encoded values. With
 * no argument: whether the pass is a danger pass. */
static int lp_danger_settings(lua_State *L) {
    double contour = 0, depth = 0;
    int shallow = 0;
    if (lua_isnoneornil(L, 1)) {
        lua_pushboolean(L, tgp_danger_settings(0, &contour, &depth, &shallow));
        return 1;
    }
    if (!tgp_danger_settings(check_fid(L, 1), &contour, &depth, &shallow)) return 0;
    char num[64];
    snprintf(num, sizeof num, "%.10g", contour);
    lua_pushstring(L, num);
    snprintf(num, sizeof num, "%.10g", depth);
    lua_pushstring(L, num);
    lua_pushstring(L, shallow ? "true" : "false");
    return 3;
}
/* HostSpatialGetAssociatedFeatureIDs(spatialID): for a POINT spatial ("<fid>#P"),
 * return the feature IDs co-located with <fid> so LightFlareAndDescription's
 * co-located-light rule (the 45-degree flare — an S-101 portrayal DEFAULT; S-65
 * does not derive flareBearing for this) can run. For an EDGE spatial ("<rcid>#E"),
 * return the features on the edge, so DEPARE03 finds the safety contour. Each other
 * spatial returns an empty list. IDs are the decimal feature indices lp_feature_ids/featureCache use. */
static int lp_spatial_assoc_features(lua_State *L) {
    size_t slen = 0;
    const char *sid = luaL_checklstring(L, 1, &slen);
    lua_newtable(L);
    size_t buf[64];
    size_t n = 0;
    unsigned int rcid = edge_rcid(sid, slen);
    if (rcid != 0) {
        n = tgp_edge_features(rcid, buf, sizeof buf / sizeof buf[0]);
    } else if (slen >= 3 && sid[slen - 2] == '#' && sid[slen - 1] == 'P') {
        size_t i = fid_parse(L, sid, slen - 2); /* the "<fid>" prefix */
        n = tgp_colocated(i, buf, sizeof buf / sizeof buf[0]);
    }
    for (size_t k = 0; k < n; k++) {
        char id[24];
        snprintf(id, sizeof id, "%zu", buf[k]);
        lua_pushstring(L, id);
        lua_rawseti(L, -2, (lua_Integer)(k + 1));
    }
    return 1;
}
/* HostFeatureGetAssociatedFeatureIDs(id, assocCode, roleCode): the feature IDs this
 * feature's S-57 FFPT pointers reference for association `assocCode`, filtered by role
 * (RIND-derived). S-57 FFPT only models the structure<->equipment relationship and carries
 * no association code, so tgp_assoc_features answers StructureEquipment only and returns
 * empty for any other code — notably 'TextAssociation', which S-57 can't represent.
 * (Answering every code from FFPT returned wrong-class features; the framework then read
 * the TextPlacement-only attribute textType on a beacon -> "Invalid attribute code" ->
 * QUESMRK1.) roleCode (nil = any) selects the pointer direction. IDs are decimal adapted
 * indices. */
static int lp_feature_assoc_features(lua_State *L) {
    size_t i = check_fid(L, 1);
    size_t alen = 0, rlen = 0;
    const char *assoc = lua_isnoneornil(L, 2) ? "" : luaL_checklstring(L, 2, &alen);
    const char *role = lua_isnoneornil(L, 3) ? "" : luaL_checklstring(L, 3, &rlen);
    lua_newtable(L);
    size_t buf[64];
    size_t n = tgp_assoc_features(i, assoc, alen, role, rlen, buf, sizeof buf / sizeof buf[0]);
    for (size_t k = 0; k < n; k++) {
        char id[24];
        snprintf(id, sizeof id, "%zu", buf[k]);
        lua_pushstring(L, id);
        lua_rawseti(L, -2, (lua_Integer)(k + 1));
    }
    return 1;
}
static int lp_feature_simple_attr(lua_State *L) { /* (id, path, code) -> {value(s)} */
    size_t i = check_fid(L, 1);
    const char *path = lua_tostring(L, 2); /* the framework attributePath; "" = the feature root */
    const char *code = luaL_checkstring(L, 3);
    size_t len = 0;
    /* Resolve the FULL attributePath through the synthesized tree: an empty path is
     * the feature root (its own simple attributes), a non-empty path
     * ("featureName:1", "sectorCharacteristics:1;lightSector:1", …) the addressed
     * nested node. tgp_simple returns the raw value; the split below turns an S-57
     * list value into the array the framework expects. */
    const char *v = tgp_simple(i, path ? path : "", path ? strlen(path) : 0,
                               code, strlen(code), &len);
    lua_newtable(L);
    if (v) {
        /* enumeration / integer attributes are S-57 comma-separated lists (e.g.
         * COLOUR "1,3", NATSUR "4,6"); the framework expects ONE array element per
         * value, so a rule like hasValue(COLOUR, 3) can match. text / real / date
         * values are single-valued and served verbatim. Mirrors Go splitValue
         * (s101/complex.go:258). */
        size_t vtl = 0;
        const char *vt = tgc_simple_valuetype(code, strlen(code), &vtl);
        int is_list = vt != NULL &&
            ((vtl == 11 && memcmp(vt, "enumeration", 11) == 0) ||
             (vtl == 7 && memcmp(vt, "integer", 7) == 0));
        /* The signalGroup of a rhythm (rhythmOfLight, sectorCharacteristics) is a
         * list: SIGGRP "(6)(1)" of Q(6)+LFl has one group in brackets for each
         * rhythm. Each value keeps its brackets. The signalGroup of a feature (a
         * fog signal, a radar beacon) has one value. */
        int is_groups = path && *path && strcmp(code, "signalGroup") == 0;
        if (is_groups) {
            int idx = 1;
            const char *p = v, *vend = v + len;
            while (p < vend) {
                while (p < vend && (*p == ',' || *p == ' ')) p++;
                const char *s = p;
                while (p < vend && *p != ')') p++;
                if (p < vend) p++; /* the bracket */
                if (p > s) {
                    lua_pushlstring(L, s, (size_t)(p - s));
                    lua_rawseti(L, -2, idx++);
                }
            }
        } else if (is_list) {
            int idx = 1;
            const char *start = v;
            const char *vend = v + len;
            for (const char *p = v; p <= vend; p++) {
                if (p == vend || *p == ',') {
                    const char *s = start, *e = p; /* trim surrounding blanks */
                    while (s < e && (*s == ' ' || *s == '\t')) s++;
                    while (e > s && (e[-1] == ' ' || e[-1] == '\t')) e--;
                    if (e > s) {
                        lua_pushlstring(L, s, (size_t)(e - s));
                        lua_rawseti(L, -2, idx++);
                    }
                    start = p + 1;
                }
            }
        } else if (len == 0 && vt != NULL && vtl == 4 && memcmp(vt, "real", 4) == 0) {
            /* A number that is there with no value is unknown. ConvertEncodedValue
             * reads the marker of the rules for it, and stops at an empty text. */
            lua_getglobal(L, "unknownAttributeValueString");
            lua_rawseti(L, -2, 1);
        } else {
            lua_pushlstring(L, v, len);
            lua_rawseti(L, -2, 1);
        }
    }
    return 1;
}
static int lp_feature_complex_count(lua_State *L) { /* (id, path, code) -> count */
    size_t i = check_fid(L, 1);
    const char *path = lua_tostring(L, 2); /* "" = the feature root */
    const char *code = luaL_checkstring(L, 3);
    size_t c = tgp_complex_count(i, path ? path : "", path ? strlen(path) : 0,
                                 code, strlen(code));
    lua_pushinteger(L, (lua_Integer)c);
    return 1;
}
static int lp_store(lua_State *L) { /* tg_store(index, instr) */
    lua_Integer k = luaL_checkinteger(L, 1);
    if (k < 0 || (lua_Unsigned)k >= (lua_Unsigned)tgp_count()) return luaL_error(L, "feature index out of range");
    size_t i = (size_t)k;
    size_t len = 0;
    const char *s = lua_tolstring(L, 2, &len);
    tgp_emit(i, s ? s : "", len);
    return 0;
}

/* ---- the rule trace ----------------------------------------------------------
 * A Lua call hook, set only while a traced feature is in dispatch. It reports
 * each Lua function of a rule chunk that runs: the chunk source ("@Name.lua"
 * from the embedded searcher, "@DIR/Name.lua" from a rules folder) and the
 * line of its definition. The framework chunks, the C functions, the chunk
 * bodies that `require` runs, and the driver strings are not reported. The
 * hook uses the C debug API; the rules still have no `debug` library. */
static int tg_framework_chunk(const char *base) {
    static const char *const fw[] = {"S100Scripting.lua", "PortrayalModel.lua",
                                     "PortrayalAPI.lua", "main.lua", NULL};
    for (const char *const *f = fw; *f; f++)
        if (strcmp(base, *f) == 0) return 1;
    return 0;
}

static void tg_trace_hook(lua_State *L, lua_Debug *ar) {
    if (!lua_getinfo(L, "nS", ar)) return;
    if (ar->what == NULL || strcmp(ar->what, "Lua") != 0) return;
    const char *src = ar->source;
    if (src == NULL || src[0] != '@') return;
    src++;
    const char *base = src;
    for (const char *p = src; *p; p++)
        if (*p == '/' || *p == '\\') base = p + 1;
    if (tg_framework_chunk(base)) return;
    const char *name = ar->name ? ar->name : "";
    tgp_trace(TG_TRACE_CALL, 0, name, strlen(name), src, strlen(src),
              ar->linedefined > 0 ? ar->linedefined : 0);
}

/* tg_trace_ids() -> a set {id = true} of the traced feature IDs, or nil when
 * the pass has no trace. */
static int lp_trace_ids(lua_State *L) {
    size_t n = tgp_count();
    if (tgp_traced(0) < 0) {
        lua_pushnil(L);
        return 1;
    }
    lua_newtable(L);
    for (size_t i = 0; i < n; i++) {
        if (tgp_traced(i) != 1) continue;
        char id[24];
        snprintf(id, sizeof id, "%zu", i);
        lua_pushboolean(L, 1);
        lua_setfield(L, -2, id);
    }
    return 1;
}
/* tg_trace_begin(id): open the dispatch window of a traced feature and set
 * the call hook. tg_trace_end(): clear the hook and close the window. */
static int lp_trace_begin(lua_State *L) {
    size_t i = check_fid(L, 1);
    tgp_trace(TG_TRACE_BEGIN, i, NULL, 0, NULL, 0, 0);
    tg_trace_active = 1;
    lua_sethook(L, tg_trace_hook, LUA_MASKCALL, 0);
    return 0;
}
static int lp_trace_end(lua_State *L) {
    lua_sethook(L, NULL, 0, 0);
    tg_trace_active = 0;
    tgp_trace(TG_TRACE_END, 0, NULL, 0, NULL, 0, 0);
    return 0;
}

/* Test hook: run one Lua chunk against the bridge accessors over the features
 * in the current portrayal context. Returns 0 when the chunk runs, 1 when it
 * raises a Lua error, and 2 when it does not compile. */
int tg_bridge_probe(const char *chunk, size_t len) {
    lua_State *L = luaL_newstate();
    if (!L) return 2;
    tg_open_libs(L);
    lua_register(L, "HostGetFeatureIDs", lp_feature_ids);
    lua_register(L, "HostFeatureGetCode", lp_feature_code);
    lua_register(L, "_HostFeaturePrimitive", lp_feature_primitive);
    lua_register(L, "_HostFeaturePoints", lp_feature_points);
    lua_register(L, "HostFeatureGetSimpleAttribute", lp_feature_simple_attr);
    lua_register(L, "HostFeatureGetComplexAttributeCount", lp_feature_complex_count);
    lua_register(L, "HostFeatureGetAssociatedFeatureIDs", lp_feature_assoc_features);
    lua_register(L, "HostSpatialGetAssociatedFeatureIDs", lp_spatial_assoc_features);
    lua_register(L, "tg_store", lp_store);
    int rc = 0;
    if (luaL_loadbuffer(L, chunk, len, "=probe") != LUA_OK) rc = 2;
    else if (lua_pcall(L, 0, 0, 0) != LUA_OK) rc = 1;
    lua_close(L);
    return rc;
}

/* Run the S-101 rules over the adapted cell features (tgp_*), storing each
 * feature's instruction stream via tgp_emit. `ctx` carries the S-101 context
 * parameters for the pass (see tg_portray_ctx): the display-variant axes
 * (PlainBoundaries §8.6.1 / SimplifiedSymbols §11.2.2) plus the mariner
 * depth/light/danger parameters. NULL reproduces the fixed bake context
 * unchanged. Returns 0 on success. */
/* One VM per thread, reused across charts.
 *
 * The expensive half of a pass was standing the VM up: a fresh state, the
 * standard libraries, thirty-odd host bindings, and the five framework modules.
 * Only the last of those is cheap now (bytecode cache above), and the rest was
 * still the largest item in an Android bake profile.
 *
 * What makes reuse safe is reloading the FRAMEWORK per pass. PortrayalAPI keeps
 * featureCache / informationCache / spatialCache at module level, keyed by ID,
 * and our IDs are feature indices — they repeat from one chart to the next, so a
 * second chart in a used state reads the first chart's features back out of the
 * cache. That is not theoretical: it changed six golden Part-9 streams.
 * Dropping the modules from package.loaded and requiring them again rebuilds
 * those caches, and costs no compilation.
 *
 * Thread-local: a lua_State is not thread-safe and the bake runs a worker per
 * core. */
static _Thread_local lua_State *tg_cached_L = NULL;
static _Thread_local char tg_cached_dir[4096];

/* Re-executes the framework so its per-dataset caches start empty. */
static const char *tg_reset_chunk =
    "for _,m in ipairs{'S100Scripting','PortrayalModel','PortrayalAPI','Default','main'} do\n"
    "  package.loaded[m] = nil\n"
    "end\n"
    "require 'S100Scripting'; require 'PortrayalModel'; require 'PortrayalAPI';\n"
    "require 'Default'; require 'main'\n";

/* The memory of one run of the rules. A run makes many small objects and frees
 * them, and then ends. Blocks of up to 512 bytes come from chunks, with a list of
 * free blocks for each size. When the run ends, each chunk goes back to the
 * system: in the common heap, the free blocks would stay with the process while
 * the tiles are made. Lua gives the size of a block when it frees it, so a block
 * has no header. */
#define TG_POOL_STEP 16
#define TG_POOL_MAX 512
#define TG_POOL_CHUNK (256 * 1024)

typedef struct tg_pool_chunk {
    struct tg_pool_chunk *next;
    size_t pad; /* the blocks start at a multiple of 16 */
} tg_pool_chunk;

typedef struct {
    tg_pool_chunk *chunks;
    char *at, *end; /* the rest of the first chunk */
    int failed;     /* an allocation failed: a rule can have caught the error */
    void *free[TG_POOL_MAX / TG_POOL_STEP];
} tg_pool;

static void *tg_pool_take(tg_pool *p, size_t size) {
    size_t c = (size - 1) / TG_POOL_STEP;
    void *b = p->free[c];
    if (b) {
        memcpy(&p->free[c], b, sizeof(void *));
        return b;
    }
    size_t n = (c + 1) * TG_POOL_STEP;
    if ((size_t)(p->end - p->at) < n) {
        tg_pool_chunk *k = malloc(TG_POOL_CHUNK);
        if (!k) return NULL;
        k->next = p->chunks;
        p->chunks = k;
        p->at = (char *)(k + 1);
        p->end = (char *)k + TG_POOL_CHUNK;
    }
    b = p->at;
    p->at += n;
    return b;
}

static void tg_pool_give(tg_pool *p, void *b, size_t size) {
    size_t c = (size - 1) / TG_POOL_STEP;
    memcpy(b, &p->free[c], sizeof(void *));
    p->free[c] = b;
}

static void *tg_pool_resize(tg_pool *p, void *ptr, size_t osize, size_t nsize) {
    if (!ptr) { /* osize is the kind of the object */
        if (nsize == 0) return NULL;
        return nsize <= TG_POOL_MAX ? tg_pool_take(p, nsize) : malloc(nsize);
    }
    if (nsize == 0) {
        if (osize <= TG_POOL_MAX) tg_pool_give(p, ptr, osize);
        else free(ptr);
        return NULL;
    }
    if (osize > TG_POOL_MAX && nsize > TG_POOL_MAX) return realloc(ptr, nsize);
    if (osize <= TG_POOL_MAX && nsize <= TG_POOL_MAX &&
        (osize - 1) / TG_POOL_STEP == (nsize - 1) / TG_POOL_STEP)
        return ptr;
    void *b = nsize <= TG_POOL_MAX ? tg_pool_take(p, nsize) : malloc(nsize);
    if (!b) return NULL;
    memcpy(b, ptr, osize < nsize ? osize : nsize);
    if (osize <= TG_POOL_MAX) tg_pool_give(p, ptr, osize);
    else free(ptr);
    return b;
}

/* lua_Alloc */
static void *tg_pool_alloc(void *ud, void *ptr, size_t osize, size_t nsize) {
    tg_pool *p = ud;
    void *b = tg_pool_resize(p, ptr, osize, nsize);
    if (!b && nsize) p->failed = 1;
    return b;
}

/* An error outside of a protected call. Lua ends the program after it. */
static int tg_panic(lua_State *L) {
    const char *msg = lua_tostring(L, -1);
    fprintf(stderr, "PANIC: unprotected error in call to Lua API (%s)\n", msg ? msg : "no message");
    return 0;
}

static int tg_portray_state(lua_State *L, const char *dir, size_t dir_len, const tg_portray_ctx *ctx);

/* portray.zig has the same number. */
#define TG_NO_MEMORY (-101)

typedef struct {
    const char *dir;
    size_t dir_len;
    const tg_portray_ctx *ctx;
    int rc;
} tg_portray_job;

static int tg_portray_protected(lua_State *L) {
    tg_portray_job *job = lua_touserdata(L, 1);
    lua_settop(L, 0);
    job->rc = tg_portray_state(L, job->dir, job->dir_len, job->ctx);
    return 0;
}

/* Returns TG_NO_MEMORY after an allocation that failed, also when the rules went on: a
 * rule that fails draws the sign of an unknown object in place of its own. */
int tg_portray_run(const char *dir, size_t dir_len, const tg_portray_ctx *ctx) {
    tg_pool pool = {0};
    int rc = TG_NO_MEMORY;
    lua_State *L = lua_newstate(tg_pool_alloc, &pool);
    if (L) {
        lua_atpanic(L, tg_panic);
        /* The whole run is in a protected call, so a lack of memory ends the run and not
         * the program. A C function with no upvalue and a pointer need no memory. */
        tg_portray_job job = {dir, dir_len, ctx, -100};
        lua_pushcfunction(L, tg_portray_protected);
        lua_pushlightuserdata(L, &job);
        if (lua_pcall(L, 1, 0, 0) != LUA_OK) {
            /* A number would become a string, which needs memory. */
            const char *why = lua_type(L, -1) == LUA_TSTRING ? lua_tostring(L, -1) : NULL;
            rc = -5;
            if (!pool.failed) fprintf(stderr, "[s101] the rules ended: %s\n", why ? why : "no message");
        } else rc = job.rc;
        if (pool.failed) rc = TG_NO_MEMORY;
        tg_trace_active = 0;
        lua_close(L);
    }
    for (tg_pool_chunk *k = pool.chunks; k;) {
        tg_pool_chunk *next = k->next;
        free(k);
        k = next;
    }
    return rc;
}

static int tg_portray_state(lua_State *L, const char *dir, size_t dir_len, const tg_portray_ctx *ctx) {
    tg_open_libs(L);
    /* Embedded rules are always available (searcher fallback). An explicit rules
     * dir (dir_len > 0) is added to package.path so it takes precedence; with no
     * dir, the rules load straight from the binary — no on-disk catalogue. */
    install_embedded_searcher(L);
    if (dir_len > 0 && set_rules_path_report(L, dir, dir_len) != 0) {
        return -1;
    }

    lua_register(L, "HostGetFeatureTypeCodes", lp_feature_codes);
    lua_register(L, "HostGetSimpleAttributeTypeCodes", lp_simple_codes);
    lua_register(L, "HostGetFeatureTypeInfo", lp_feature_info);
    lua_register(L, "HostGetSimpleAttributeTypeInfo", lp_simple_info);
    lua_register(L, "HostGetFeatureIDs", lp_feature_ids);
    lua_register(L, "HostFeatureGetCode", lp_feature_code);
    lua_register(L, "_HostFeaturePrimitive", lp_feature_primitive);
    lua_register(L, "_HostFeaturePoints", lp_feature_points);
    lua_register(L, "HostFeatureGetSimpleAttribute", lp_feature_simple_attr);
    lua_register(L, "HostFeatureGetComplexAttributeCount", lp_feature_complex_count);
    lua_register(L, "_HostFeatureEdges", lp_feature_edges);
    lua_register(L, "_HostEdgeQuality", lp_edge_quality);
    lua_register(L, "_HostDangerSettings", lp_danger_settings);
    lua_register(L, "_HostPart", lp_part);
    lua_register(L, "HostPortrayalEmit", l_true);
    lua_register(L, "HostDebuggerEntry", l_debug_entry);
    lua_register(L, "tg_store", lp_store);
    lua_register(L, "tg_trace_ids", lp_trace_ids);
    lua_register(L, "tg_trace_begin", lp_trace_begin);
    lua_register(L, "tg_trace_end", lp_trace_end);
    lua_register(L, "HostGetComplexAttributeTypeCodes", lp_complex_codes);
    lua_register(L, "HostGetComplexAttributeTypeInfo", lp_complex_info);
    /* information types (SpatialQuality etc., served from the catalogue); the
     * spatial-quality association functions themselves are Lua glue below. */
    lua_register(L, "HostGetInformationTypeCodes", lp_info_codes);
    lua_register(L, "HostGetInformationTypeInfo", lp_info_info);
    /* role / association type-code lists (from the embedded Feature Catalogue) */
    lua_register(L, "HostGetRoleTypeCodes", lp_role_codes);
    lua_register(L, "HostGetInformationAssociationTypeCodes", lp_info_assoc_codes);
    lua_register(L, "HostGetFeatureAssociationTypeCodes", lp_feature_assoc_codes);
    lua_register(L, "HostFeatureGetAssociatedFeatureIDs", lp_feature_assoc_features);
    /* feature->information: S-57 has no such record pointer (info rides on
     * attributes / the synthesized `information` complex), so there are no IDs to
     * surface — left empty. */
    lua_register(L, "HostFeatureGetAssociatedInformationIDs", l_empty_table);
    lua_register(L, "HostSpatialGetAssociatedFeatureIDs", lp_spatial_assoc_features);
    lua_register(L, "HostSpatialGetAssociatedInformationIDs", l_empty_table);
    lua_register(L, "HostInformationTypeGetCode", l_empty_string);
    lua_register(L, "HostInformationTypeGetSimpleAttribute", l_empty_table);
    lua_register(L, "HostInformationTypeGetComplexAttributeCount", l_zero);

    if (luaL_dostring(L,
            "require 'S100Scripting'; require 'PortrayalModel'; "
            "require 'PortrayalAPI'; require 'Default'; require 'main'") != LUA_OK) {
        fprintf(stderr, "[s101] framework load: %s\n", lua_tostring(L, -1));
        return -2;
    }
    // Spatial glue (installed after the framework loads so it can use the
    // framework constructors). Each feature is one association of its primitive
    // type; HostGetSpatial resolves it. A `#P` point MUST resolve to a real Point
    // (never nil): the framework's GetSpatial does `self.Spatial = sa.Spatial`
    // then re-reads `self.Spatial`, and a nil leaves the field absent so the
    // re-read re-enters GetSpatial forever (the OBSTRN/WRECKS "C stack overflow").
    // Line/area boundary geometry isn't read here — scene attaches it directly.
    // The boundary of a depth area is one curve per edge (`#E`), in the composite
    // curve `#R`: DEPARE03 reads the features on each edge. A line or an area with
    // edges of different position quality has the same form.
    static const char *glue =
        "function HostFeatureGetSpatialAssociations(fid)\n"
        "  local pt=_HostFeaturePrimitive(fid); if pt=='' then return nil end\n"
        "  if pt=='Curve' and _HostFeatureEdges(fid)[1] then\n"
        "    return {Type='array:SpatialAssociation', CreateSpatialAssociation('CompositeCurve', fid..'#R', Orientation.Forward)}\n"
        "  end\n"
        "  local arr={Type='array:SpatialAssociation'}\n"
        "  arr[1]=CreateSpatialAssociation(pt, fid..'#'..string.sub(pt,1,1), Orientation.Forward)\n"
        "  return arr\nend\n"
        "function HostGetSpatial(sid)\n"
        "  local suf=string.sub(sid,-2)\n"
        "  if suf=='#S' then\n"
        "    local fid=string.sub(sid,1,-3)\n"
        "    if _HostFeatureEdges(fid)[1] then\n"
        "      return CreateSurface(CreateSpatialAssociation('CompositeCurve', fid..'#R', Orientation.Forward), {})\n"
        "    end\n"
        "    local ext=CreateSpatialAssociation('Curve', fid..'#exterior', Orientation.Forward)\n"
        "    return CreateSurface(ext, {})\n  end\n"
        "  if suf=='#R' then\n"
        "    local arr={Type='array:SpatialAssociation'}\n"
        "    for i,e in ipairs(_HostFeatureEdges(string.sub(sid,1,-3))) do\n"
        "      arr[i]=CreateSpatialAssociation('Curve', e[1], e[2] and Orientation.Forward or Orientation.Reverse)\n"
        "    end\n"
        "    return CreateCompositeCurve(arr)\n  end\n"
        "  if suf=='#M' then\n"
        "    local fid=string.sub(sid,1,-3)\n"
        "    local pts=_HostFeaturePoints(fid)\n"
        "    local sp={Type='array:Spatial'}\n"
        "    for _,p in ipairs(pts) do sp[#sp+1]=CreatePoint(p[1],p[2],p[3]) end\n"
        "    return CreateMultiPoint(sp)\n  end\n"
        "  if suf=='#P' then\n"
        "    local fid=string.sub(sid,1,-3)\n"
        "    local pts=_HostFeaturePoints(fid)\n"
        "    if pts[1] then return CreatePoint(pts[1][1],pts[1][2],pts[1][3]) end\n"
        "    return CreatePoint('0','0',nil)\n  end\n"
        "  return nil\nend\n"
        /* Spatial Quality on geometry (S-65 §2.2.3, Gap D): S-57 QUAPOS lives on the
         * spatial records; S-101 models it as a SpatialQuality information type
         * associated with each spatial. The adapter already aggregates the feature's
         * edge/node QUAPOS to a remapped qualityOfHorizontalMeasurement on the
         * feature root (s101_adapt s65RemapQuapos), so a feature that carries it
         * exposes ONE SpatialQuality association on every spatial of its geometry —
         * the same per-feature granularity as the scene force_dash approximation.
         * An edge spatial (`#E`) has the quality of its own edge.
         * This lights the real rule branches: QUAPNT02's LOWACC01 mark, QUALIN02's
         * LOWACC21 coastline, DEPCNT03/DEPARE03's dashed low-accuracy contours. */
        "function HostSpatialGetAssociatedInformationIDs(sid, assoc, role)\n"
        "  if assoc~='SpatialAssociation' then return nil end\n"
        "  if string.sub(sid,-2)=='#E' then\n"
        "    return _HostEdgeQuality(sid) and { sid..'#SQ' } or nil\n  end\n"
        "  local fid=string.match(sid,'^(.-)#')\n"
        "  if not fid then return nil end\n"
        "  local v=HostFeatureGetSimpleAttribute(fid,'','qualityOfHorizontalMeasurement')\n"
        "  if v and v[1] then return { fid..'#SQ' } end\n"
        "  return nil\nend\n"
        "function HostInformationTypeGetCode(iid)\n"
        "  if string.sub(iid,-3)=='#SQ' then return 'SpatialQuality' end\n"
        "  return ''\nend\n"
        "function HostInformationTypeGetSimpleAttribute(iid, path, code)\n"
        "  if code=='qualityOfHorizontalMeasurement' then\n"
        "    local fid=string.match(iid,'^(.-)#SQ$')\n"
        "    if fid and string.sub(fid,-2)=='#E' then return { _HostEdgeQuality(fid) } end\n"
        "    if fid then return HostFeatureGetSimpleAttribute(fid,'',code) end\n"
        "  end\n"
        "  return {}\nend\n";
    if (luaL_dostring(L, glue) != LUA_OK) {
        fprintf(stderr, "[s101] glue: %s\n", lua_tostring(L, -1));
        return -3;
    }
    static const char *driver =
        "local cps={Type='array:ContextParameter'}\n"
        "local function cp(n,t,d) table.insert(cps, PortrayalCreateContextParameter(n,t,d)) end\n"
        "local function b(v) return v and 'true' or 'false' end\n"
        /* Context values come from the tg_portray_ctx globals (tg_set_ctx_globals);
         * reals arrive pre-formatted as strings so the default pass hands the rules
         * the exact literals the old static driver did. */
        "cp('RadarOverlay','boolean', b(RADAR_OVERLAY))\n"
        "cp('PlainBoundaries','boolean', b(PLAIN_BOUNDARIES))\n"
        "cp('SimplifiedSymbols','boolean', b(SIMPLIFIED_SYMBOLS))\n"
        "cp('FourShades','boolean', b(FOUR_SHADES))\n"
        "cp('FullLightLines','boolean', b(FULL_LIGHT_LINES)); cp('IgnoreScaleMinimum','boolean', b(IGNORE_SCALE_MINIMUM))\n"
        "cp('ShallowWaterDangers','boolean', b(SHALLOW_WATER_DANGERS)); cp('SafetyContour','real', SAFETY_CONTOUR)\n"
        "cp('SafetyDepth','real', SAFETY_DEPTH); cp('ShallowContour','real', SHALLOW_CONTOUR)\n"
        "cp('DeepContour','real', DEEP_CONTOUR); cp('SafetyHeight','real', SAFETY_HEIGHT)\n"
        "cp('PreferredLanguage','text', PREFERRED_LANGUAGE)\n"
        "PortrayalInitializeContextParameters(cps)\n"
        // Drive portrayal through the reference S-100 Part 9a entry point exactly as
        // the catalogue intends. HostPortrayalEmit is the framework's per-feature
        // emit callback (9A-14.2.1): route each feature's joined instructions into our
        // tgp_emit sink, keyed by FeatureReference (== feature.ID == our feature index),
        // and return true to continue. PortrayalMain() then runs the full
        // ProcessFeaturePortrayalItem wrapper per feature — ProcessFixedAndPeriodicDates,
        // ScaleMinimum/ScaleMaximum, the rule, PortrayFeatureName fallback,
        // ProcessNauticalInformation (info/picture-available indicators),
        // AddDateDependentSymbol, deferred TextPlacement, and Default()-on-error — that
        // our old hand-rolled loop skipped.
        "function HostPortrayalEmit(ref, instr, observed)\n"
        "  tg_store(tonumber(ref), instr or '')\n"
        "  return true\nend\n"
        /* A traced pass runs the same features in the same order, through
         * PortrayalMain(featureIDs): each traced feature alone, inside its trace
         * window, and the runs of untraced features between them. */
        "local tids = tg_trace_ids()\n"
        "if tids then\n"
        "  local run = {}\n"
        "  for _, id in ipairs(HostGetFeatureIDs()) do\n"
        "    if tids[id] then\n"
        "      if #run > 0 then PortrayalMain(run); run = {} end\n"
        "      tg_trace_begin(id); PortrayalMain({id}); tg_trace_end()\n"
        "    else run[#run + 1] = id end\n"
        "  end\n"
        "  if #run > 0 then PortrayalMain(run) end\n"
        /* A danger pass gives each feature its own settings. */
        "elseif _HostDangerSettings() then\n"
        /* Each run is alone, so a state can make a part of them (_HostPart). */
        "  local ids, first, step = HostGetFeatureIDs(), _HostPart()\n"
        "  for i = first or 1, #ids, step or 1 do\n"
        "    local id = ids[i]\n"
        "    local contour, depth, shallow = _HostDangerSettings(id)\n"
        "    PortrayalSetContextParameter('SafetyContour', contour)\n"
        "    PortrayalSetContextParameter('SafetyDepth', depth)\n"
        "    PortrayalSetContextParameter('ShallowWaterDangers', shallow)\n"
        "    PortrayalMain({id})\n"
        "  end\n"
        "else\n"
        "  PortrayalMain()\n"
        "end\n";
    lua_pushboolean(L, g_portray_quiet);
    lua_setglobal(L, "QUIET");
    /* The pass's S-101 context parameters, read by the driver's cp() lines.
     * NULL => the fixed bake context (see tg_default_ctx). */
    tg_set_ctx_globals(L, ctx ? ctx : &tg_default_ctx);
    int rc = 0;
    if (luaL_dostring(L, driver) != LUA_OK) {
        fprintf(stderr, "[s101] dispatch: %s\n", lua_tostring(L, -1));
        rc = -4;
    }
    tg_trace_active = 0; /* a dispatch error can leave the window open */
    return rc;
}

/* Compatibility check: with `dir` as the S-101 Rules directory, set package.path
 * and load the framework (S100Scripting/PortrayalModel/PortrayalAPI/Default/
 * main) in embedded Lua 5.4. Returns 0 on success, negative on error (message to
 * stderr). This exercises the most complex framework files — strong evidence of
 * whether the 5.1-authored rules run under 5.4. */
int tile57_diag_check_rules(const char *dir) {
    lua_State *L = luaL_newstate();
    if (!L) return -100;
    tg_open_libs(L);
    install_embedded_searcher(L); /* embedded rules fall back when `dir` has none */
    int rc = 0;
    if (set_rules_path_report(L, dir, strlen(dir)) != 0) {
        rc = -1;
    } else if (luaL_dostring(L,
                   "require 'S100Scripting'; require 'PortrayalModel'; "
                   "require 'PortrayalAPI'; require 'Default'; require 'main'") != LUA_OK) {
        fprintf(stderr, "[s101] framework load: %s\n", lua_tostring(L, -1));
        rc = -2;
    } else {
        fprintf(stderr, "[s101] framework loaded OK in %s\n", LUA_VERSION);
    }
    lua_close(L);
    return rc;
}
