// The C side of the callbacks of the binding: each function here builds a
// callback table of the engine around an exported Go function. It is in a
// file of its own because a cgo preamble that declares an exported Go
// function breaks the build on Windows with Go 1.25 and older: their
// _cgo_export.h declares it again with dllexport, and the compiler refuses
// the second declaration.

#include <stdlib.h>
#include "tile57.h"
#include "_cgo_export.h"

tile57_bake_progress t57BakeProgress(void) {
	return (tile57_bake_progress)tile57GoBakeProgress;
}

// cgo exports can't carry const, so the table gets a cast of the Go function.
tile57_status t57CoverageGo(tile57_chart *chart, void *handle, tile57_error *err) {
	tile57_coverage_cb cb = {handle, (void (*)(void *, const double *, size_t))tile57GoCoverageRing};
	return tile57_chart_coverage(chart, &cb, err);
}

static void tile57_go_query_thunk(void *ctx, const char *cls, size_t cls_len,
                                  const char *s57, size_t s57_len,
                                  const char *chart, size_t chart_len) {
	tile57GoQueryFeature(ctx, (char *)cls, cls_len, (char *)s57, s57_len,
	                     (char *)chart, chart_len);
}

tile57_status tile57_go_compose_query(tile57_compose *c, double lon, double lat,
                                      double zoom, void *ctx, tile57_error *err) {
	tile57_query_cb cb = { ctx, tile57_go_query_thunk };
	return tile57_compose_query(c, lon, lat, zoom, &cb, err);
}

tile57_status tile57_go_chart_query(tile57_chart *ch, double lon, double lat,
                                    double zoom, void *ctx, tile57_error *err) {
	tile57_query_cb cb = { ctx, tile57_go_query_thunk };
	return tile57_chart_query(ch, lon, lat, zoom, &cb, err);
}

static void surf_fill_thunk(void *ctx, const tile57_feature *f, const tile57_world_rings *r,
                            tile57_color c, int eo) {
	tile57GoSurfFill(ctx, (tile57_feature *)f, (tile57_world_rings *)r, c, eo);
}
static void surf_line_thunk(void *ctx, const tile57_feature *f, const tile57_world_rings *l,
                            float w, float don, float doff, tile57_color c) {
	tile57GoSurfLine(ctx, (tile57_feature *)f, (tile57_world_rings *)l, w, don, doff, c);
}
static void surf_symbol_thunk(void *ctx, const tile57_feature *f, tile57_world_point a,
                              const tile57_local_rings *r, tile57_color c, int eo, float sw,
                              tile57_rot_align al) {
	tile57GoSurfSymbol(ctx, (tile57_feature *)f, a, (tile57_local_rings *)r, c, eo, sw, al);
}
static void surf_text_thunk(void *ctx, const tile57_feature *f, tile57_world_point a,
                            const tile57_local_rings *g, tile57_color c, tile57_color h, float hp,
                            tile57_rot_align al, int32_t tg) {
	tile57GoSurfText(ctx, (tile57_feature *)f, a, (tile57_local_rings *)g, c, h, hp, al, tg);
}

// sprite / pattern / text_str stay NULL: the engine then tessellates symbols and
// text as vector outlines (draw_symbol / draw_text) and flat-tints patterned
// areas, so the whole chart arrives as fillable rings.
tile57_status tile57_go_compose_surface(tile57_compose *c, double lon, double lat,
                                               double zoom, double rot, uint32_t w, uint32_t h,
                                               const tile57_mariner *m, void *ctx,
                                               tile57_error *err) {
	tile57_surface_cb cb = {
	    ctx, surf_fill_thunk, surf_line_thunk, surf_symbol_thunk, surf_text_thunk,
	    NULL, NULL, NULL,
	};
	return tile57_compose_surface(c, lon, lat, zoom, rot, w, h, m, &cb, err);
}
tile57_status tile57_go_chart_surface(tile57_chart *ch, double lon, double lat,
                                             double zoom, double rot, uint32_t w, uint32_t h,
                                             const tile57_mariner *m, void *ctx,
                                             tile57_error *err) {
	tile57_surface_cb cb = {
	    ctx, surf_fill_thunk, surf_line_thunk, surf_symbol_thunk, surf_text_thunk,
	    NULL, NULL, NULL,
	};
	return tile57_chart_surface(ch, lon, lat, zoom, rot, w, h, m, &cb, err);
}
tile57_status tile57_go_chart_tile_surface(tile57_chart *ch, uint8_t z, uint32_t x,
                                                  uint32_t y, const tile57_mariner *m,
                                                  void *ctx, tile57_error *err) {
	tile57_surface_cb cb = {
	    ctx, surf_fill_thunk, surf_line_thunk, surf_symbol_thunk, surf_text_thunk,
	    NULL, NULL, NULL,
	};
	return tile57_chart_tile_surface(ch, z, x, y, m, &cb, err);
}
