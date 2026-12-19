# The C API: the MapLibre style and the portrayal assets
# (include/tile57.h, section 6).

command tile57_bake_assets {
    group {c:Style and assets}
    synopsis {tile57_status tile57_bake_assets(const char *catalog_dir, tile57_assets *out, tile57_error *err);}
    summary {Makes all the portrayal assets in memory: the colour tables, the line styles, the sprite atlas, and the pattern atlas.}
    description {
        CATALOG_DIR NULL or an empty string uses the catalogue in the library. Another value names an S-101 Portrayal Catalogue on the disk. The `tile57_assets` struct gets `colortables`, `linestyles`, `sprite_json`, `sprite_png`, `pattern_json`, and `pattern_png`, each with its length. With `tile57_style_build` and the composed tiles, these assets make a complete chart.
    }
    argument catalog_dir { summary {A catalogue folder, or NULL for the catalogue in the library.} }
    returns {The assets in `*out`. Free them with `tile57_assets_free`.}
    status TILE57_ERR_BADARG {OUT is NULL.}
    status TILE57_ERR_IO {The call cannot read CATALOG_DIR.}
    see {tile57_assets_free tile57_bake_sprite_mln tile57_style_build {tile57 assets}}
}

command tile57_bake_sprite_mln {
    group {c:Style and assets}
    synopsis {tile57_status tile57_bake_sprite_mln(const char *catalog_dir, double pixel_ratio, tile57_scheme scheme, tile57_assets *out, tile57_error *err);}
    summary {Makes the MapLibre sprite atlas: one PNG of all symbols, each cell centered on the pivot of its symbol, and its JSON index.}
    description {
        Only `sprite_json` and `sprite_png` are set. The JSON is `{name:{x,y,width,height,pixelRatio}}`.

        PIXEL_RATIO is the density of the display (1, or 2 for HiDPI). The cells have that many device pixels for each reference pixel. The size on the screen does not change. A host of the GPU scene must give the same value to `tile57_chart_gpu_scene`. 0 means 1.

        SCHEME selects the palette of the artwork. A symbol has its own colours, so this texture decides the look of the symbols and of the complex line styles. The size of each cell is the same in the three palettes, so a host can change the texture at a change of scheme with no new scene.
    }
    argument pixel_ratio { summary {The density of the display. 0 means 1.} }
    argument scheme { summary {The palette of the artwork: day, dusk, or night.} }
    returns {The atlas in `*out`. Free it with `tile57_assets_free`.}
    status TILE57_ERR_BADARG {OUT is NULL.}
    status TILE57_ERR_IO {The call cannot read CATALOG_DIR.}
    see {tile57_bake_assets tile57_chart_gpu_scene tile57_render_symbol_run {tile57 sprite-mln}}
}

command tile57_render_symbol_run {
    group {c:Style and assets}
    synopsis {tile57_status tile57_render_symbol_run(const char *catalog_dir, const char *run, double pixel_ratio, int scheme, uint8_t **out_rgba, uint32_t *out_w, uint32_t *out_h, tile57_error *err);}
    summary {Renders one run of symbols, joined with commas, to an RGBA image centered on its pivot.}
    description {
        A run is a stack of sounding digits, such as `SOUNDG11,SOUNDG53`. A chart library has more runs than a sprite sheet can hold, so a map client renders each run that it needs, for example at a missing-image event.
    }
    argument run { summary {The symbol names, with commas.} }
    returns {The image in `*out_rgba`, `*out_w`, and `*out_h`. Free `*out_rgba` with `tile57_free`. NULL with `TILE57_OK` when the run names no known glyph.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_NOMEM {An allocation failed.}
    see {tile57_bake_sprite_mln}
}

command tile57_bake_glyph_sdf {
    group {c:Style and assets}
    synopsis {tile57_status tile57_bake_glyph_sdf(tile57_assets *out, tile57_error *err);}
    summary {Makes the SDF glyph atlas of the label font, for text on a GPU.}
    description {
        Only `sprite_json` and `sprite_png` are set. `sprite_png` is an RGBA atlas of signed distance fields. `sprite_json` is `{"em_px","pad","glyphs":{codepoint:[u0,v0,u1,v1,off_x,off_y,w,h,advance]}}`, with the geometry in em units: multiply it by the text size in pixels. The atlas has printable ASCII and Latin-1.
    }
    returns {The atlas in `*out`. Free it with `tile57_assets_free`.}
    status TILE57_ERR_BADARG {OUT is NULL.}
    see {tile57_bake_glyph_sdf_face tile57_bake_glyph_sdf_codepoints {tile57 emit-glyphs}}
}

command tile57_bake_glyph_sdf_face {
    group {c:Style and assets}
    synopsis {tile57_status tile57_bake_glyph_sdf_face(tile57_assets *out, int32_t face, tile57_error *err);}
    summary {Makes the SDF glyph atlas of one face of the label font: 0 regular, 1 bold, or 2 italic.}
    description {
        The face is the argument `face` of the callback `draw_text_str`. With an atlas for each face, a host draws bold place names and italic names of water.
    }
    argument face { summary {0 regular, 1 bold, or 2 italic. Another value gives the regular face.} }
    returns {The atlas in `*out`. Free it with `tile57_assets_free`.}
    status TILE57_ERR_BADARG {OUT is NULL.}
    see {tile57_bake_glyph_sdf}
}

command tile57_bake_glyph_sdf_codepoints {
    group {c:Style and assets}
    synopsis {tile57_status tile57_bake_glyph_sdf_codepoints(tile57_assets *out, const uint8_t *font_bytes, size_t font_len, const uint32_t *codepoints, size_t count, tile57_error *err);}
    summary {Makes an SDF glyph sheet for named codepoints, from a font that the host gives.}
    description {
        FONT_BYTES is a TrueType file or a collection. The call reads its first face. The bundled Noto Sans covers Latin, Greek, and Cyrillic. For another script, such as CJK, a host bakes the characters that its labels use, from a face of its platform.

        The output has the em size and the spread of `tile57_bake_glyph_sdf`, so the two sheets can share one atlas. The call leaves out a codepoint that the face has no glyph for.
    }
    returns {The sheet in `*out`. Free it with `tile57_assets_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_UNSUPPORTED {The call cannot read the font.}
    see {tile57_font_covers tile57_label_font_covers}
}

command tile57_font_covers {
    group {c:Style and assets}
    synopsis {tile57_status tile57_font_covers(const uint8_t *font_bytes, size_t font_len, uint32_t codepoint, bool *out, tile57_error *err);}
    summary {Tells if a font can draw a codepoint: the face has a glyph for it, and the rasterizer can read the outlines of that glyph.}
    description {
        Some platform faces cover a script but use outlines that are not `glyf` or CFF, so no glyph comes from them. Ask with one character of the script, and use the first face that gives true.
    }
    returns {The answer in `*out`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    see {tile57_label_font_covers tile57_bake_glyph_sdf_codepoints}
}

command tile57_label_font_covers {
    group {c:Style and assets}
    synopsis {tile57_status tile57_label_font_covers(uint32_t codepoint, bool *out, tile57_error *err);}
    summary {Tells if the bundled label font can draw a codepoint.}
    description {
        Use it to find the scripts of a chart that need a platform font.
    }
    returns {The answer in `*out`.}
    status TILE57_ERR_BADARG {OUT is NULL.}
    see {tile57_font_covers tile57_chart_languages}
}

command tile57_assets_free {
    group {c:Style and assets}
    synopsis {void tile57_assets_free(tile57_assets *out);}
    summary {Releases the buffers of a `tile57_assets` struct.}
    see {tile57_bake_assets}
}

command tile57_style_build {
    group {c:Style and assets}
    synopsis {tile57_status tile57_style_build(const char *template_json, size_t template_len, const tile57_mariner *m, const char *colortables_json, size_t colortables_len, const int32_t *enabled_bands, size_t enabled_band_count, const int32_t *scamin, size_t scamin_count, double scamin_lat, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Builds a MapLibre style JSON from a template, the mariner settings, and the S-52 colour tables.}
    description {
        The call changes the parts of the template that the mariner controls: the depth shades, the swaps of sounding and danger symbols, the units of the contour labels, and the colours of the scheme. It adds the display filters (category, band, boundary and point style, date, text groups) to each layer with `source:"chart"`.

        ENABLED_BANDS NULL shows all bands. Else only the features whose `band` is in the array show.

        SCAMIN is the list of distinct SCAMIN denominators of the source, such as the output of `tile57_chart_scamin`. With values, the call makes one layer for each value with a fractional `minzoom` at the latitude SCAMIN_LAT. With NULL or a count of 0, the features show with no SCAMIN gate. Give the latitude of the center of the source as SCAMIN_LAT.
    }
    code c {
        uint8_t *ct = NULL, *tpl = NULL, *style = NULL;
        size_t ctn = 0, tn = 0, sn = 0;
        tile57_mariner m;
        tile57_mariner_defaults(&m);
        tile57_colortables_default(&ct, &ctn, NULL);
        tile57_style_template(TILE57_SCHEME_DAY, "http://localhost:8080/{z}/{x}/{y}",
                              NULL, NULL, 0, 0, TILE57_TILE_TYPE_MLT, &tpl, &tn, NULL);
        tile57_style_build((const char *)tpl, tn, &m, (const char *)ct, ctn,
                           NULL, 0, NULL, 0, 0.0, &style, &sn, NULL);
        tile57_free(style);
        tile57_free(tpl);
        tile57_free(ct);
    }
    returns {The style JSON in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_PARSE {The template or the colour tables are not valid JSON.}
    see {tile57_style_template tile57_colortables_default tile57_style_diff {tile57 style}}
}

command tile57_style_diff {
    group {c:Style and assets}
    synopsis {tile57_status tile57_style_diff(const char *template_json, size_t template_len, const tile57_mariner *old_m, const tile57_mariner *new_m, const char *colortables_json, size_t colortables_len, const int32_t *enabled_bands, size_t enabled_band_count, const int32_t *scamin, size_t scamin_count, double scamin_lat, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the smallest list of MapLibre style changes from the style of one mariner setting to the style of another.}
    description {
        The inputs are those of `tile57_style_build`. A host applies each change with `map.setFilter`, `setPaintProperty`, or `setLayoutProperty`, so the map does not flicker and the overlays and sources stay. The result is a JSON array:

        ```json
        [{"op":"setFilter","layer":"ID","value":null},
         {"op":"setPaintProperty","layer":"ID","property":"KEY","value":null},
         {"op":"setLayoutProperty","layer":"ID","property":"KEY","value":null}]
        ```

        A change with no effect gives `[]`. When the two settings give a different set of layers, the result is `[{"op":"rebuild"}]`: call `setStyle` with a new style.
    }
    returns {The JSON array in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_PARSE {The template or the colour tables are not valid JSON.}
    see {tile57_style_build}
}

command tile57_colortables_default {
    group {c:Style and assets}
    synopsis {tile57_status tile57_colortables_default(uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the S-52 `colortables.json` from the colour profile in the library.}
    description {
        The JSON maps each colour token to a hex colour for day, dusk, and night.
    }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_INTERNAL {The call cannot read the profile in the library.}
    see {tile57_style_build tile57_bake_assets}
}

command tile57_style_template {
    group {c:Style and assets}
    synopsis {tile57_status tile57_style_template(tile57_scheme scheme, const char *source_tiles, const char *sprite, const char *glyphs, uint32_t minzoom, uint32_t maxzoom, uint8_t tile_encoding, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives the base MapLibre style template from the catalogue in the library: the layers, the chart source, and the URLs of the sprite and the glyphs.}
    description {
        The template has the source. `tile57_style_build` then applies the mariner settings.
    }
    argument scheme { summary {A `tile57_scheme`. It selects the palette.} }
    argument source_tiles { summary {The URL of the chart tiles with `{z}/{x}/{y}`, or NULL for a default `pmtiles://` source.} }
    argument sprite { summary {The base URL of the sprite. NULL leaves out the symbol layers.} }
    argument glyphs { summary {The base URL of the glyphs. NULL leaves out the text layers.} }
    argument minzoom { summary {The tile floor of the source, as it is. Give the real `minzoom` of the archive: MapLibre requests no tile below it.} }
    argument maxzoom { summary {The top zoom of the source. 0 gives the default of the engine.} }
    argument tile_encoding { summary {A `tile57_tile_type`, from `tile57_info.tile_type`. `TILE57_TILE_TYPE_MLT` adds `"encoding":"mlt"` to the source, for MapLibre GL JS 5.12 or later. 0 or `TILE57_TILE_TYPE_MVT` adds nothing.} }
    returns {The template in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    status TILE57_ERR_INTERNAL {The call cannot make the template.}
    see {tile57_style_build tile57_chart_get_info}
}
