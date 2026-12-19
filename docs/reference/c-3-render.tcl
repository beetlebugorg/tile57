# The C API: the chart handle and its outputs (include/tile57.h,
# section 4).

command tile57_chart_open {
    group c:Render
    synopsis {tile57_status tile57_chart_open(const char *path, tile57_chart **out, tile57_error *err);}
    summary {Opens a baked PMTiles archive from a file, with mmap.}
    description {
        The chart maps the file and does not read it all into memory. The file must stay in place while the chart is open.

        A chart handle has no lock. Do not call it from two threads at the same time. A compositor borrows its charts: close the compositor before its charts.
    }
    argument out { summary {Gets the handle on `TILE57_OK`, and NULL on a failure.} }
    status TILE57_ERR_BADARG {PATH or OUT is NULL.}
    status TILE57_ERR_IO {The call cannot open PATH.}
    status TILE57_ERR_PARSE {The file is not a valid archive.}
    code c {
        tile57_chart *chart = NULL;
        tile57_error err;
        if (tile57_chart_open("out/US5MD1MC/US5MD1MC.pmtiles", &chart, &err) != TILE57_OK) {
            fprintf(stderr, "%s\n", err.message);
            return 1;
        }
        tile57_info info;
        tile57_chart_get_info(chart, &info);
        printf("zoom %u..%u\n", info.min_zoom, info.max_zoom);
        tile57_chart_close(chart);
    }
    see {tile57_chart_open_bytes tile57_chart_close tile57_compose_open}
}

command tile57_chart_open_bytes {
    group c:Render
    synopsis {tile57_status tile57_chart_open_bytes(const uint8_t *pmtiles, size_t len, tile57_chart **out, tile57_error *err);}
    summary {Opens a baked PMTiles archive from bytes in memory.}
    description {
        The call copies the bytes. The caller can free them after the call. Use it for the output of `tile57_bake_chart_bytes` before a file exists.
    }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_PARSE {The bytes are not a valid archive.}
    see {tile57_chart_open tile57_bake_chart_bytes}
}

command tile57_chart_get_info {
    group c:Render
    synopsis {void tile57_chart_get_info(tile57_chart *chart, tile57_info *out);}
    summary {Fills a `tile57_info` with the fixed metadata of a chart.}
    description {
        The fields are:

        | Field | Description |
        |---|---|
        | `min_zoom`, `max_zoom` | The zoom range of the archive. |
        | `bands` | A bit mask of the navigational bands of the chart. |
        | `has_bounds`, `west`, `south`, `east`, `north` | The bounds. The four values are 0 when `has_bounds` is false. |
        | `has_anchor`, `anchor_lat`, `anchor_lon`, `anchor_zoom` | A start view. |
        | `tile_type` | The encoding of the tiles, a `tile57_tile_type`: `TILE57_TILE_TYPE_MVT` (1) or `TILE57_TILE_TYPE_MLT` (2). Give it to `tile57_style_template`. |
        | `native_scale` | The compilation scale (1:N) of the bake, or 0 when the archive does not state it. |
        | `is_raster` | True when the tiles are pictures (a baked RNC or imagery). A vector compositor must skip such an archive. |
        | `skipped_cells` | The count of cells that gave no chart. It is 0 for an archive. |
    }
    see {tile57_chart_scamin tile57_chart_coverage}
}

command tile57_chart_scamin {
    group c:Render
    synopsis {tile57_status tile57_chart_scamin(tile57_chart *chart, int32_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the distinct SCAMIN denominators of a chart, in ascending order.}
    description {
        The values come from the metadata of the archive. Give them to `tile57_style_build`, which makes one layer for each value with a fractional `minzoom`.
    }
    returns {`*out_len` values of `int32_t` in `*out`. Free `*out` with `tile57_free`. NULL and 0 when the chart has no SCAMIN value.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_NOMEM {An allocation failed.}
    see {tile57_style_build}
}

command tile57_chart_languages {
    group c:Render
    synopsis {tile57_status tile57_chart_languages(tile57_chart *chart, const char *const **out, size_t *out_len, tile57_error *err);}
    summary {Gives the label languages that a chart states other than English, as ISO 639-2 codes.}
    description {
        The codes are in ascending order. Offer the mariner these codes for `tile57_mariner.preferred_language`. A code outside the set draws the portrayed name. On an S-57 chart, the one national name has the code `und`, and it answers each language.

        One allocation holds the array of pointers and the codes.
    }
    returns {`*out_len` NUL-terminated codes in `*out`. Free `*out` with `tile57_free`. NULL and 0 when the chart states no language.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_NOMEM {An allocation failed.}
    see {tile57_mariner_defaults}
}

command tile57_chart_coverage {
    group c:Render
    synopsis {tile57_status tile57_chart_coverage(tile57_chart *chart, const tile57_coverage_cb *cb, tile57_error *err);}
    summary {Gives the M_COVR data coverage polygons of a chart through a callback.}
    description {
        The polygons come from the coverage that the bake put in the metadata (M_COVR with CATCOV=1). The callback `ring` runs once for each polygon, with its exterior ring as NPTS pairs of longitude and latitude. The array is valid only during the call. A chart with no coverage in its archive gives `TILE57_OK` and no call.
    }
    status TILE57_ERR_BADARG {An argument is NULL.}
    see {tile57_chart_get_info}
}

command tile57_chart_tile {
    group c:Render
    synopsis {tile57_status tile57_chart_tile(tile57_chart *chart, uint8_t z, uint32_t x, uint32_t y, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the stored tile of a chart at (Z, X, Y), decompressed, with no composition.}
    description {
        The tile is MLT or MVT, as `tile57_info.tile_type` states. Use this call to write your own compositor.
    }
    returns {The tile in `*out` and `*out_len`. Free it with `tile57_free`. NULL and 0 when the archive has no tile there.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_PARSE {The archive has a bad form.}
    see {tile57_compose_tile}
}

command tile57_chart_query {
    group c:Render
    synopsis {tile57_status tile57_chart_query(tile57_chart *chart, double lon, double lat, double zoom, const tile57_query_cb *cb, tile57_error *err);}
    summary {Finds the features at a point, for the cursor pick of S-52 (section 10.8).}
    description {
        The callback `feature` runs once for each feature at (LON, LAT): an area that holds the point, a line near the point, or a symbol whose mark covers the point. The pick follows the drawn mark of a buoy or a beacon. Each call gets the S-57 object class acronym, the attributes as JSON (acronym to value), and the name of the source chart. The pointers are valid only during the call.

        ZOOM is the zoom of the view. The call reads the tile at that zoom, so it gives the features that show at that zoom, and the tolerance follows the distance on the screen.
    }
    status TILE57_ERR_BADARG {An argument is NULL.}
    see {tile57_s57_report tile57_compose_query}
}

command tile57_s57_report {
    group c:Render
    synopsis {tile57_status tile57_s57_report(const char *cls, size_t cls_len, const char *cell, size_t cell_len, const char *attrs, size_t attrs_len, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Makes the pick report of one feature from the class, the cell name, and the attribute JSON of a query callback.}
    description {
        The report is JSON:

        ```json
        {"title":"","subtitle":"","chip":"","notes":[],
         "rows":[{"label":"","value":"","depth":"","file":"","picture":""}],
         "footnote":"","empty":"none"}
        ```

        The title is the main fact of the object, such as the characteristic of a light or the range of a depth area. The call decodes the rows through the S-57 and S-101 catalogues. A value that no catalogue has stays as it is. The field `empty` is present only when the report has nothing to read.
    }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_PARSE {ATTRS is not valid JSON.}
    see {tile57_chart_query tile57_aux_get}
}

command tile57_mariner_defaults {
    group c:Render
    synopsis {void tile57_mariner_defaults(tile57_mariner *m);}
    summary {Fills a `tile57_mariner` with the default display settings.}
    description {
        The `tile57_mariner` struct has the S-52 display settings of the mariner: the colour scheme, the contours and the safety depth, the depth unit, the display categories, the text groups, the boundary and point styles, the date, and the sizes. The view renders read it at each call, and `tile57_style_build` writes it into a style. Start from the defaults and change the fields that your user interface sets. `date_view` is an empty string, which means today.

        A field that a newer release adds goes at the end of the struct, and a value of 0 in it keeps the old behavior.
    }
    code c {
        tile57_mariner m;
        tile57_mariner_defaults(&m);
        m.scheme = TILE57_SCHEME_NIGHT;
        m.safety_contour = 5.0;
        m.depth_unit = TILE57_DEPTH_FEET;
    }
    see {tile57_chart_png tile57_style_build tile57_mariner_image_dim}
}

command tile57_mariner_image_dim {
    group c:Render
    synopsis {float tile57_mariner_image_dim(const tile57_mariner *m);}
    summary {Gives the factor, from 0 to 1, to dim a picture below the chart for the colour scheme of the mariner.}
    description {
        Multiply the RGB of the picture by this factor. A daylight photograph at full brightness removes the dark adaptation that the dusk and night schemes protect.
    }
    returns {The dim factor.}
    see {tile57_raster_chart_tile tile57_mariner_defaults}
}

command tile57_chart_png {
    group c:Render
    synopsis {tile57_status tile57_chart_png(tile57_chart *chart, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Renders a view of one chart as a PNG.}
    description {
        A view is a center (LON, LAT), a fractional ZOOM, and a size in pixels. The call replays the baked tiles through the S-52 pixel path. It makes one scene from each covering tile, and declutters the labels over the whole image. The settings that the mariner can change at run time apply at each call: the colour scheme, the safety contour, the display categories, SCAMIN, the text groups, and the size scale. The bake fixed the other parts of the portrayal.

        M NULL gives the default settings.
    }
    argument width { summary {1 to 16,384.} }
    argument height { summary {1 to 16,384.} }
    argument m { summary {The mariner settings, or NULL for the defaults.} }
    returns {The PNG in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_RENDER {The render failed.}
    code c {
        tile57_mariner m;
        tile57_mariner_defaults(&m);
        uint8_t *png = NULL;
        size_t len = 0;
        if (tile57_chart_png(chart, -76.48, 38.974, 15.0, 1600, 1200, &m, &png, &len, NULL) == TILE57_OK) {
            fwrite(png, 1, len, stdout);
            tile57_free(png);
        }
    }
    see {tile57_chart_pdf tile57_compose_png {tile57 png}}
}

command tile57_chart_pdf {
    group c:Render
    synopsis {tile57_status tile57_chart_pdf(tile57_chart *chart, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Renders a view of one chart as a vector PDF of one page.}
    description {
        One pixel is one point (72 dpi). The PDF has vector fills, strokes, and text as glyph outlines. The same input gives the same bytes. The arguments are those of `tile57_chart_png`.
    }
    returns {The PDF in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_RENDER {The render failed.}
    see {tile57_chart_png tile57_compose_pdf {tile57 pdf}}
}

command tile57_chart_canvas {
    group c:Render
    synopsis {tile57_status tile57_chart_canvas(tile57_chart *chart, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, const tile57_canvas_cb *canvas, tile57_error *err);}
    summary {Renders a view of one chart through a table of callbacks in pixel space.}
    description {
        The call paints the scene of `tile57_chart_png` through the callbacks of `tile57_canvas_cb`: `fill_path`, `stroke_path`, `fill_pattern`, and `draw_glyphs`. The geometry is in the pixels of the canvas, with y down. The colours are resolved for the palette, as `tile57_color` values (0xRRGGBBAA). The calls come in paint order. Each callback gets `ctx` back.

        The pointers that a callback gets are valid only during the call.
    }
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_RENDER {The render failed.}
    see {tile57_chart_surface tile57_compose_canvas}
}

command tile57_chart_surface {
    group c:Render
    synopsis {tile57_status tile57_chart_surface(tile57_chart *chart, double lon, double lat, double zoom, double rotation_rad, uint32_t width, uint32_t height, const tile57_mariner *m, const tile57_surface_cb *surface, tile57_error *err);}
    summary {Renders a view of one chart as a stream of draw calls in world space, with the S-52 tags of each feature.}
    description {
        Area and line geometry is in web mercator, from 0 to 1, with y down. A point symbol and a text have a world anchor and a local outline in reference pixels. Each draw call gets a `tile57_feature`: the S-57 class, SCAMIN, the display priority, the display plane, the display category, and `paint_key`. A GPU host applies its own view transform and culls by SCAMIN at each frame.

        The calls come in S-52 paint order: areas, area patterns, lines, point symbols, soundings, then text, and by draw priority in each class. Draw them in that order. A host that puts the calls in batches must sort each batch by `paint_key` again. `docs/docs/api/render.md` gives the rules of the paint order.

        ROTATION_RAD is the view rotation in radians, clockwise. 0 is north up. The labels declutter in the frame of the screen. The callbacks `draw_sprite`, `draw_pattern`, and `draw_text_str` can be NULL: the engine then uses `draw_symbol`, a flat tint, and `draw_text`.
    }
    argument rotation_rad { summary {The view rotation in radians, clockwise. 0 is north up.} }
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_RENDER {The render failed.}
    see {tile57_chart_gpu_scene tile57_chart_tile_surface tile57_chart_labels tile57_compose_surface}
}

command tile57_chart_gpu_scene {
    group c:Render
    synopsis {tile57_status tile57_chart_gpu_scene(tile57_chart *chart, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, double pixel_ratio, tile57_gpu_scene *out, tile57_error *err);}
    summary {Portrays a view into GPU buffers that are triangulated, in paint order, and split into ranges of one pipeline.}
    description {
        The `tile57_gpu_scene` has `vertices` and `indices` (the triangle buffers), `quads` (the sprite and SDF buffer, 6 vertices for each quad), `ranges`, and `patterns`. Upload the buffers and the two atlas textures (`tile57_bake_sprite_mln` and `tile57_bake_glyph_sdf`). Then draw the ranges in order. `tile57_gpu_batch` turns the ranges into draw calls.

        The whole view makes one scene, so the labels declutter across it. The call has no rotation argument. The geometry stays north up, and the host turns each offset that has `map_align` set by the view rotation.

        PIXEL_RATIO is the density of the display (1, or 2 for HiDPI). The UVs of the sprite quads index a sprite atlas that `tile57_bake_sprite_mln` bakes at the same ratio. 0 means 1.

        On `TILE57_OK` the caller owns the scene. Release it with `tile57_gpu_scene_free`. On a failure the call zeroes `*out`.
    }
    argument pixel_ratio { summary {The density of the display. Give the same value to `tile57_bake_sprite_mln`.} }
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_RENDER {The render failed.}
    see {tile57_gpu_scene_free tile57_gpu_batch tile57_abi_gpu_layout tile57_compose_gpu_scene}
}

command tile57_gpu_scene_free {
    group c:Render
    synopsis {void tile57_gpu_scene_free(tile57_gpu_scene *scene);}
    summary {Releases a GPU scene and zeroes the struct.}
    description {
        Each pointer of the scene is invalid after the call, so finish the upload first. The call accepts NULL and a scene that it already released.
    }
    see {tile57_chart_gpu_scene}
}

command tile57_gpu_batch {
    group c:Render
    synopsis {size_t tile57_gpu_batch(const tile57_gpu_range *ranges, size_t range_count, const tile57_gpu_batch_opts *opts, tile57_gpu_draw *out, size_t out_cap);}
    summary {Turns the ranges of a GPU scene into draw calls.}
    description {
        For each range, the call selects the pipeline (`tile57_gpu_pipeline`), the atlas, and the values of the uniform block, and joins a range to the draw before it where it can. OPTS has the state of the frame: `text_on`, `sound_on`, `exclude_opaque_tris`, `atlas_have`, and `halo`. A struct of zeros is not the default: it turns off text and soundings, and states no atlas.

        Give OUT NULL to get the count only. RANGE_COUNT is always a safe capacity, because draws only join. The call allocates nothing and does no GPU work.
    }
    returns {The count of draws in the batch. A count more than OUT_CAP means that OUT is too small: draw nothing from it.}
    see {tile57_chart_gpu_scene}
}

command tile57_chart_tile_surface {
    group c:Render
    synopsis {tile57_status tile57_chart_tile_surface(tile57_chart *chart, uint8_t z, uint32_t x, uint32_t y, const tile57_mariner *m, const tile57_surface_cb *surface, tile57_error *err);}
    summary {Portrays one tile (Z, X, Y) through the callbacks of `tile57_surface_cb`.}
    description {
        A host can portray and tessellate each tile once, keep the geometry in a cache by chart and tile, and make the view from the cached tiles. The world coordinates and the tags are those of `tile57_chart_surface`. The labels declutter in the tile only. For labels across the tiles of a view, use `tile57_chart_labels`.

        The call has no rotation argument. The geometry stays north up, and the `align` argument of each mark tells the host when to turn it by the view rotation.
    }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_RENDER {The render failed.}
    see {tile57_chart_surface tile57_chart_labels tile57_render_mlt_tile}
}

command tile57_render_mlt_tile {
    group c:Render
    synopsis {tile57_status tile57_render_mlt_tile(const uint8_t *mlt, size_t mlt_len, uint8_t z, uint32_t x, uint32_t y, const tile57_mariner *m, const tile57_surface_cb *surface, tile57_error *err);}
    summary {Portrays one MLT tile from bytes that the caller gives, with no chart open.}
    description {
        MLT is the decompressed bytes of the tile, and (Z, X, Y) places it. The draw calls and the declutter are those of `tile57_chart_tile_surface`. The call uses the colour profile and the symbols of the library. A tile that does not decode paints nothing, and the call gives `TILE57_OK`.
    }
    status TILE57_ERR_BADARG {An argument is NULL.}
    see {tile57_chart_tile_surface tile57_compose_tile}
}

command tile57_chart_labels {
    group c:Render
    synopsis {tile57_status tile57_chart_labels(tile57_chart *chart, double lon, double lat, double zoom, double rotation_rad, uint32_t width, uint32_t height, const tile57_mariner *m, const tile57_surface_cb *surface, tile57_error *err);}
    summary {Gives only the labels of a view, decluttered over the whole view, through the text callbacks of a surface.}
    description {
        Use this call with `tile57_chart_tile_surface`. The host draws the geometry and the symbols from its cache of tiles, then draws the text of this call last. The call uses `draw_text_str`, or `draw_text` when `draw_text_str` is NULL. It calls no other callback.

        The chart keeps the label candidates of each covering tile in a memo of a few hundred tiles. A later call over the same tiles portrays nothing again: it only resolves the candidates for the new center, zoom, and rotation. A change of the palette or of a mariner setting clears the memo. `tile57_chart_close` releases it.
    }
    argument rotation_rad { summary {The view rotation in radians, clockwise. The labels declutter in the frame of the screen.} }
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_UNSUPPORTED {The chart is a streaming ENC_ROOT. Bake it, then compose it.}
    see {tile57_chart_tile_surface tile57_compose_labels}
}

command tile57_chart_close {
    group c:Render
    synopsis {void tile57_chart_close(tile57_chart *chart);}
    summary {Releases a chart and its cached tiles.}
    description {
        Do not call it while a compositor or another thread can read the chart. Close each compositor of the chart first.
    }
    see {tile57_chart_open tile57_compose_close}
}
