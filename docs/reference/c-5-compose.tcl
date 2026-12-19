# The C API: the compositor and the auxiliary files (include/tile57.h,
# section 5).

command tile57_compose_open {
    group c:Compose
    synopsis {tile57_status tile57_compose_open(tile57_chart *const *charts, size_t n, tile57_compose **out, tile57_error *err);}
    summary {Opens a compositor over N open charts: many charts in, one chart out.}
    description {
        The compositor builds the ownership partition from the coverage of the charts, or loads it. At each place, the chart with the largest scale that covers the ground owns it. The compositor then gives the outputs of a chart for the whole set.

        The call skips a chart whose archive has no coverage. The partition file `partition.tpart` is found beside the archives. The call uses it when it matches the set of charts, and builds it again and writes it when it does not match.

        The compositor borrows the charts. Each chart must stay open until `tile57_compose_close`. While the compositor serves, do not call the charts from other threads.
    }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_UNSUPPORTED {No chart has coverage, or a chart holds pictures. Open raster charts with `tile57_compose_rasters`.}
    code c {
        tile57_compose *c = NULL;
        if (tile57_compose_open(charts, n, &c, &err) == TILE57_OK) {
            uint8_t *tile = NULL;
            size_t len = 0;
            bool owned = false;
            if (tile57_compose_tile(c, 14, 4711, 6262, &tile, &len, &owned, &err) == TILE57_OK && tile)
                tile57_free(tile);
            tile57_compose_close(c);
        }
    }
    see {tile57_compose_tree tile57_compose_rasters tile57_compose_tile tile57_compose_close}
}

command tile57_compose_rasters {
    group c:Compose
    synopsis {tile57_status tile57_compose_rasters(tile57_raster_chart *const *charts, size_t n, tile57_compose **out, tile57_error *err);}
    summary {Opens a compositor over N open raster charts.}
    description {
        The ownership is the same as for vector charts: the same scale bands, the same tie-break by date, and the same partition. The call skips a chart with a scale of 0 or with no coverage.

        The compositor gives `tile57_compose_tile` as an encoded picture, with the owning sheets on top. Each other output gives `TILE57_ERR_UNSUPPORTED`. One compositor holds one kind of chart. The compositor borrows the charts: close it before them.
    }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_UNSUPPORTED {No chart has a scale and coverage.}
    see {tile57_raster_chart_open tile57_compose_open}
}

command tile57_compose_tree {
    group c:Compose
    synopsis {tile57_status tile57_compose_tree(const char *dir, tile57_compose **out, uint32_t *out_chart_count, tile57_error *err);}
    summary {Opens each `*.pmtiles` archive below a folder and composes them, in one call.}
    description {
        The call walks DIR, opens each archive with mmap, and composes the set. The compositor owns the archives that it opens, so `tile57_compose_close` releases all of them.

        A tree of baked RNCs opens as a raster compositor. The first archive with coverage decides the kind, and the call skips each archive of the other kind.
    }
    argument out_chart_count { summary {Gets the count of composed archives. NULL to ignore.} }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read DIR.}
    status TILE57_ERR_UNSUPPORTED {DIR has no `*.pmtiles` archive with coverage. `*out` is NULL.}
    see {tile57_compose_open tile57_bake_tree}
}

command tile57_compose_tile {
    group c:Compose
    synopsis {tile57_status tile57_compose_tile(tile57_compose *c, uint8_t z, uint32_t x, uint32_t y, uint8_t **out, size_t *out_len, bool *out_owned, tile57_error *err);}
    summary {Composes the tile (Z, X, Y) on demand.}
    description {
        A vector compositor gives the tile as MLT with no compression. Compress it for the HTTP response. A raster compositor gives a PNG.

        NULL and 0 with `TILE57_OK` means that the tile has no bytes. `*out_owned` then tells the two cases apart:

        - False: no chart owns the ground. The tile is empty water, and a cache can keep it.
        - True: a chart owns the ground but gives nothing. This happens while the bake of that chart runs.
    }
    argument out_owned { summary {Tells why a tile is empty. NULL to ignore.} }
    returns {The tile in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_RENDER {The composition failed.}
    see {tile57_chart_tile tile57_compose_set_px_per_tile {tile57 compose-tile}}
}

command tile57_compose_set_px_per_tile {
    group c:Compose
    synopsis {void tile57_compose_set_px_per_tile(tile57_compose *c, uint32_t px_per_tile);}
    summary {Sets the width in pixels at which the host draws a tile: 256 (the default) or 512.}
    description {
        A composed vector tile has its complex line styles changed into plain geometry: each dash a line, and each symbol of the line a point at its place in the period. S-101 states those periods in a space of 256 pixels for each tile. This value changes the spacing only, not the stroke width or the symbol size.

        0 has no effect. A raster compositor ignores the value.
    }
    see {tile57_compose_tile}
}

command tile57_compose_png {
    group c:Compose
    synopsis {tile57_status tile57_compose_png(tile57_compose *c, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Renders a view of the composed set as a PNG.}
    description {
        The call composes each covering tile on demand and replays it through the S-52 pixel path. The arguments, the limits, and the ownership of the output are those of `tile57_chart_png`.
    }
    returns {The PNG in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    status TILE57_ERR_RENDER {The render failed.}
    see {tile57_chart_png tile57_compose_pdf}
}

command tile57_compose_pdf {
    group c:Compose
    synopsis {tile57_status tile57_compose_pdf(tile57_compose *c, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Renders a view of the composed set as a vector PDF.}
    description {
        The arguments are those of `tile57_chart_pdf`.
    }
    returns {The PDF in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    status TILE57_ERR_RENDER {The render failed.}
    see {tile57_chart_pdf tile57_compose_png}
}

command tile57_compose_canvas {
    group c:Compose
    synopsis {tile57_status tile57_compose_canvas(tile57_compose *c, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, const tile57_canvas_cb *canvas, tile57_error *err);}
    summary {Renders a view of the composed set through a table of callbacks in pixel space.}
    description {
        The arguments are those of `tile57_chart_canvas`.
    }
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_chart_canvas}
}

command tile57_compose_surface {
    group c:Compose
    synopsis {tile57_status tile57_compose_surface(tile57_compose *c, double lon, double lat, double zoom, double rotation_rad, uint32_t width, uint32_t height, const tile57_mariner *m, const tile57_surface_cb *surface, tile57_error *err);}
    summary {Renders a view of the composed set as a stream of draw calls in world space.}
    description {
        The arguments are those of `tile57_chart_surface`.
    }
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_chart_surface tile57_compose_gpu_scene}
}

command tile57_compose_gpu_scene {
    group c:Compose
    synopsis {tile57_status tile57_compose_gpu_scene(tile57_compose *compose, double lon, double lat, double zoom, uint32_t width, uint32_t height, const tile57_mariner *m, double pixel_ratio, tile57_gpu_scene *out, tile57_error *err);}
    summary {Portrays a view of the composed set into one draw-ready GPU scene.}
    description {
        The buffers and the rules are those of `tile57_chart_gpu_scene`, and the scene stitches the seams between the charts. Release the scene with `tile57_gpu_scene_free`.
    }
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_chart_gpu_scene tile57_gpu_scene_free}
}

command tile57_compose_labels {
    group c:Compose
    synopsis {tile57_status tile57_compose_labels(tile57_compose *c, double lon, double lat, double zoom, double rotation_rad, uint32_t width, uint32_t height, const tile57_mariner *m, const tile57_surface_cb *surface, tile57_error *err);}
    summary {Gives only the labels of a view of the composed set, decluttered across the seams of tiles and charts.}
    description {
        The rules are those of `tile57_chart_labels`. The compositor keeps the label candidates of each tile, and releases them at `tile57_compose_close`.
    }
    status TILE57_ERR_BADARG {An argument is NULL, or WIDTH or HEIGHT is 0 or more than 16,384.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_chart_labels}
}

command tile57_compose_query {
    group c:Compose
    synopsis {tile57_status tile57_compose_query(tile57_compose *c, double lon, double lat, double zoom, const tile57_query_cb *cb, tile57_error *err);}
    summary {Finds the features at a point across the composed set, for the cursor pick.}
    description {
        The rules are those of `tile57_chart_query`, across the boundaries of the charts.
    }
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_UNSUPPORTED {The compositor holds raster charts.}
    see {tile57_chart_query tile57_s57_report}
}

command tile57_compose_get_meta {
    group c:Compose
    synopsis {void tile57_compose_get_meta(tile57_compose *c, tile57_compose_meta *out);}
    summary {Fills a `tile57_compose_meta` with the zoom range and the union of the coverage bounds.}
    description {
        `max_zoom` is the deepest zoom that the compositor serves: the native zooms and one more zoom. `charts` is the count of charts with coverage. `west`, `south`, `east`, and `north` are in degrees.
    }
    see {tile57_compose_max_zoom_at tile57_compose_skipped}
}

command tile57_compose_skipped {
    group c:Compose
    synopsis {uint32_t tile57_compose_skipped(tile57_compose *c);}
    summary {Gives the count of charts of the open that have no usable coverage.}
    description {
        These charts own no ground and are absent from each composed tile. A value above 0 tells the host that the quilt has holes.
    }
    returns {The count, or 0 for a NULL handle.}
    see {tile57_compose_get_meta}
}

command tile57_compose_max_zoom_at {
    group c:Compose
    synopsis {uint8_t tile57_compose_max_zoom_at(tile57_compose *c, double lon, double lat);}
    summary {Gives the deepest zoom that the chart at a point can serve.}
    description {
        A host limits the zoom of the view to this value, so the view does not go past the chart into an area with no data. `tile57_compose_meta.max_zoom` is the largest value of the whole set.
    }
    returns {The zoom, or the largest zoom of the set where no chart covers the point.}
    see {tile57_compose_get_meta}
}

command tile57_compose_close {
    group c:Compose
    synopsis {void tile57_compose_close(tile57_compose *c);}
    summary {Releases a compositor.}
    description {
        The charts that the caller gave to `tile57_compose_open` stay open, and the caller closes them after this call. A compositor of `tile57_compose_tree` releases its own archives.
    }
    see {tile57_compose_open tile57_chart_close}
}

command tile57_aux_open {
    group c:Compose
    synopsis {tile57_status tile57_aux_open(const char *dir, tile57_aux **out, tile57_error *err);}
    summary {Opens the auxiliary files of a chart folder: the text and pictures that the features name.}
    description {
        TXTDSC and NTXTDS name a text file, and PICREP names a picture. The bake writes those files beside the archive of the chart, with a manifest `index.json`. Read them through these calls and not from the disk.
    }
    returns {The handle in `*out`. NULL with `TILE57_OK` when the chart names no file. Close the handle with `tile57_aux_close`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_PARSE {The manifest has a bad form.}
    see {tile57_aux_get tile57_aux_close tile57_s57_report}
}

command tile57_aux_get {
    group c:Compose
    synopsis {tile57_status tile57_aux_get(tile57_aux *a, const char *name, const uint8_t **bytes, size_t *len, const char **mime, tile57_error *err);}
    summary {Gives the bytes and the MIME type of one auxiliary file, by the name that the feature has.}
    description {
        The match ignores case and the folder part of the name. The handle owns the bytes until `tile57_aux_close`. `*mime` is a static string.
    }
    returns {The bytes in `*bytes` and `*len`. NULL and 0 when the chart has no such file.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_IO {The call cannot read the file.}
    see {tile57_aux_open}
}

command tile57_aux_close {
    group c:Compose
    synopsis {void tile57_aux_close(tile57_aux *a);}
    summary {Releases the handle and each file that it read.}
    see {tile57_aux_open}
}
