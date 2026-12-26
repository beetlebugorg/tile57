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
    zig {
        function {tile57.bake.assets}
        errors tile57.bake.assets {AccessDenied AntivirusInterference BadPathName Canceled ConnectionResetByPeer DeviceBusy FileBusy FileLocksUnsupported FileNotFound FileTooBig InputOutput IsDir LockViolation MissingColorProfile MissingCss NameTooLong NetworkNotFound NoDevice NoSpaceLeft NotDir NotOpenForReading OutOfMemory PathAlreadyExists PermissionDenied PipeBusy PngEncode ProcessFdQuotaExceeded ReadOnlyFileSystem SocketUnconnected StreamTooLong SymLinkLoop SystemFdQuotaExceeded SystemResources Unexpected WouldBlock}
        synopsis {pub fn bake.assets(io: std.Io, gpa: Allocator, catalog_dir: []const u8) !Assets}
        description {The call generates the color tables, the line styles, and the sprite and pattern atlases, from the embedded catalogue (an empty CATALOG_DIR) or from a catalogue on disk. Free the result with `Assets.deinit` and the same allocator.}
        code {
            fn assets() !void {
                var a = try tile57.bake.assets(io, gpa, "");
                defer a.deinit(gpa);
                std.debug.print("sprite: {d} bytes\n", .{a.sprite_png.len});
            }
        }
    }
}

command tile57_bake_sprite_mln {
    group {c:Style and assets}
    synopsis {tile57_status tile57_bake_sprite_mln(const char *catalog_dir, double pixel_ratio, tile57_scheme scheme, tile57_assets *out, tile57_error *err);}
    summary {Makes the MapLibre sprite atlas: one PNG of all symbols, each cell centered on the pivot of its symbol, and its JSON index.}
    description {
        Only `sprite_json` and `sprite_png` are set. The JSON is `{name:{x,y,width,height,pixelRatio}}`. Each name is the bare S-101 ID of the symbol. The area fill patterns are a separate sheet: see `tile57_bake_sprite_patterns`.

        PIXEL_RATIO is the density of the display (1, or 2 for HiDPI). The cells have that many device pixels for each reference pixel. The size on the screen does not change. A host of the GPU scene must give the same value to `tile57_chart_gpu_scene`. 0 means 1.

        SCHEME selects the palette of the artwork. A symbol has its own colours, so this texture decides the look of the symbols and of the complex line styles. The size of each cell is the same in the three palettes, so a host can change the texture at a change of scheme with no new scene.
    }
    argument pixel_ratio { summary {The density of the display. 0 means 1.} }
    argument scheme { summary {The palette of the artwork: day, dusk, or night.} }
    returns {The atlas in `*out`. Free it with `tile57_assets_free`.}
    status TILE57_ERR_BADARG {OUT is NULL.}
    status TILE57_ERR_IO {The call cannot read CATALOG_DIR.}
    see {tile57_bake_assets tile57_chart_gpu_scene tile57_render_symbol_run {tile57 sprite-mln}}
    zig {
        function {tile57.sprite.spriteMln}
        errors tile57.sprite.spriteMln {NoSpaceLeft OutOfMemory PngEncode}
        synopsis {pub fn sprite.spriteMln(a: std.mem.Allocator, symbols: []const SvgSrc, css_data: []const u8, soundings: []const []const u8, ratio: f64) !Atlas}
        description {The call makes the MapLibre sprite atlas from the SVG symbols and the CSS of the catalogue, at the display density RATIO. `Atlas` has the fields `png` and `json`. Use an arena for A.}
        code {
            fn sprite(symbols: []const tile57.sprite.SvgSrc, css: []const u8) !void {
                var arena = std.heap.ArenaAllocator.init(gpa);
                defer arena.deinit();
                const atlas = try tile57.sprite.spriteMln(arena.allocator(), symbols, css, &.{}, 2.0);
                std.debug.print("{d}x{d}\n", .{ atlas.width, atlas.height });
            }
        }
    }
}

command tile57_bake_sprite_patterns {
    group {c:Style and assets}
    synopsis {tile57_status tile57_bake_sprite_patterns(const char *catalog_dir, double pixel_ratio, tile57_scheme scheme, tile57_assets *out, tile57_error *err);}
    summary {Makes the pattern sheet of the MapLibre sprite: one PNG of all area fill patterns, each cell a seamless tile, and its JSON index.}
    description {
        Only `pattern_json` and `pattern_png` are set. The JSON is `{name:{x,y,width,height,pixelRatio}}`. Each name is the bare S-101 ID of the area fill.

        A style from `tile57_style_build` names this sheet as the sheet `pat` of its sprite array, so a fill pattern `pat:DIAMOND1` is the image `DIAMOND1` of this sheet. An area fill and a symbol can have the same ID: the two sheets keep them apart.

        The tiles have one density on every display, so a pattern repeats at the same period. PIXEL_RATIO sets the width of the atlas only. SCHEME selects the palette of the artwork.
    }
    argument pixel_ratio { summary {The density of the display. 0 means 1.} }
    argument scheme { summary {The palette of the artwork: day, dusk, or night.} }
    returns {The atlas in `*out`. Free it with `tile57_assets_free`.}
    status TILE57_ERR_BADARG {OUT is NULL.}
    status TILE57_ERR_IO {The call cannot read CATALOG_DIR.}
    see {tile57_bake_sprite_mln {tile57 sprite-mln}}
    zig {
        function {tile57.sprite.spritePatterns}
        errors tile57.sprite.spritePatterns {NoSpaceLeft OutOfMemory PngEncode}
        synopsis {pub fn sprite.spritePatterns(a: std.mem.Allocator, symbols: []const SvgSrc, fills: []const AreaFillSrc, css_data: []const u8, ratio: f64) !Atlas}
        description {The call makes the pattern sheet from the SVG symbols, the area fills, and the CSS of the catalogue. `Atlas` has the fields `png` and `json`. Use an arena for A.}
        code {
            fn patterns(symbols: []const tile57.sprite.SvgSrc, fills: []const tile57.sprite.AreaFillSrc, css: []const u8) !void {
                var arena = std.heap.ArenaAllocator.init(gpa);
                defer arena.deinit();
                const atlas = try tile57.sprite.spritePatterns(arena.allocator(), symbols, fills, css, 1.0);
                std.debug.print("{d}x{d}\n", .{ atlas.width, atlas.height });
            }
        }
    }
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
    zig {
        function {tile57.sprite.symbolRun}
        errors tile57.sprite.symbolRun {AccessDenied AntivirusInterference BadPathName Canceled ConnectionResetByPeer DeviceBusy FileBusy FileLocksUnsupported FileNotFound FileTooBig InputOutput IsDir LockViolation MissingCss NameTooLong NetworkNotFound NoDevice NoSpaceLeft NotDir NotOpenForReading OutOfMemory PathAlreadyExists PermissionDenied PipeBusy ProcessFdQuotaExceeded ReadOnlyFileSystem SocketUnconnected StreamTooLong SymLinkLoop SystemFdQuotaExceeded SystemResources Unexpected WouldBlock}
        synopsis {pub fn sprite.symbolRun(io: std.Io, a: Allocator, catalog_dir: []const u8, css_name: []const u8, run: []const u8, ratio: f64) !?RunImage}
        description {The call draws one comma-joined run of symbols to a pivot-centred RGBA image. CSS_NAME selects the palette: `sprite.day_css`, `sprite.dusk_css`, or `sprite.night_css`. Null means that the run names no known symbol. Free `rgba` with the allocator of the call.}
        code {
            fn drawRun() !void {
                const img = (try tile57.sprite.symbolRun(io, gpa, "", tile57.sprite.day_css, "SOUNDG11,SOUNDG53", 2)) orelse return;
                defer gpa.free(img.rgba);
                std.debug.print("{d}x{d}\n", .{ img.w, img.h });
            }
        }
    }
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
    zig {
        function {tile57.sprite.glyph.defaultCodepoints tile57.sprite.glyph.build}
        errors tile57.sprite.glyph.defaultCodepoints {OutOfMemory}
        errors tile57.sprite.glyph.build {OutOfMemory}
        synopsis {pub fn sprite.glyph.defaultCodepoints(a: Allocator) ![]u21}
        synopsis {pub fn sprite.glyph.build(a: Allocator, font: []const u8, cps: []const u21, em_px: f32, pad: u32) !Atlas}
        description {The call makes the SDF atlas of the glyphs of the labels. `tile57.render.font.notosans` is the regular font of the labels. The C function uses an em of 32 pixels and a pad of 6.}
        code {
            fn glyphs() !void {
                var arena = std.heap.ArenaAllocator.init(gpa);
                defer arena.deinit();
                const a = arena.allocator();
                const cps = try tile57.sprite.glyph.defaultCodepoints(a);
                const atlas = try tile57.sprite.glyph.build(a, tile57.render.font.notosans, cps, 32.0, 6);
                std.debug.print("{d}x{d}\n", .{ atlas.width, atlas.height });
            }
        }
    }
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
    zig {
        function {tile57.sprite.glyph.build}
        errors tile57.sprite.glyph.build {OutOfMemory}
        synopsis {pub fn sprite.glyph.build(a: Allocator, font: []const u8, cps: []const u21, em_px: f32, pad: u32) !Atlas}
        description {Give the font of the face: `tile57.render.font.notosans`, `notosans_bold`, or `notosans_italic`.}
        code {
            fn boldGlyphs() !void {
                var arena = std.heap.ArenaAllocator.init(gpa);
                defer arena.deinit();
                const a = arena.allocator();
                const cps = try tile57.sprite.glyph.defaultCodepoints(a);
                _ = try tile57.sprite.glyph.build(a, tile57.render.font.notosans_bold, cps, 32.0, 6);
            }
        }
    }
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
    zig {
        function {tile57.sprite.glyph.build}
        errors tile57.sprite.glyph.build {OutOfMemory}
        synopsis {pub fn sprite.glyph.build(a: Allocator, font: []const u8, cps: []const u21, em_px: f32, pad: u32) !Atlas}
        description {Give the bytes of the font of the host and the list of code points.}
        code {
            fn hostGlyphs(font: []const u8) !void {
                var arena = std.heap.ArenaAllocator.init(gpa);
                defer arena.deinit();
                const cps = [_]u21{ 'N', 'S', 0x4E2D };
                _ = try tile57.sprite.glyph.build(arena.allocator(), font, &cps, 32.0, 6);
            }
        }
    }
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
    zig {
        function {tile57.style.fontCovers}
        errors tile57.style.fontCovers {InvalidCodepoint InvalidFont OutOfMemory}
        synopsis {pub fn style.fontCovers(gpa: Allocator, font: []const u8, codepoint: u32) !bool}
        description {The call is true when FONT can draw CODEPOINT. A font that fails the checks of the rasterizer gives `InvalidFont`, and a code point above U+10FFFF gives `InvalidCodepoint`.}
        code {
            fn covers(font: []const u8) !bool {
                return tile57.style.fontCovers(gpa, font, 0x00E9);
            }
        }
    }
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
    zig {
        function {tile57.style.labelFontCovers}
        errors tile57.style.labelFontCovers {InvalidCodepoint InvalidFont OutOfMemory}
        synopsis {pub fn style.labelFontCovers(gpa: Allocator, codepoint: u32) !bool}
        description {The call is true when the label face of the library can draw CODEPOINT.}
        code {
            fn labelCovers() !bool {
                return tile57.style.labelFontCovers(gpa, 0x00E9);
            }
        }
    }
}

command tile57_assets_free {
    group {c:Style and assets}
    synopsis {void tile57_assets_free(tile57_assets *out);}
    summary {Releases the buffers of a `tile57_assets` struct.}
    see {tile57_bake_assets}
    zig {
        function {tile57.BakeAssets.deinit}
        errors tile57.BakeAssets.deinit {}
        synopsis {pub fn BakeAssets.deinit(self: *BakeAssets, gpa: Allocator) void}
        description {The method frees each buffer of the assets. `bake.Assets` is the same type.}
        code {
            fn freeAssets(a: *tile57.bake.Assets) void {
                a.deinit(gpa);
            }
        }
    }
}

command tile57_style_build {
    group {c:Style and assets}
    synopsis {tile57_status tile57_style_build(const char *template_json, size_t template_len, const tile57_mariner *m, const char *colortables_json, size_t colortables_len, const int32_t *enabled_bands, size_t enabled_band_count, const int32_t *scamin, size_t scamin_count, double scamin_lat, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Builds a MapLibre style JSON from a template, the mariner settings, and the S-52 colour tables.}
    description {
        The call changes the parts of the template that the mariner controls: the depth shades, the swaps of sounding and danger symbols, the units of the contour labels, and the colours of the scheme. It adds the display filters (category, band, boundary and point style, date, text groups) to each layer with `source:"chart"`.

        ENABLED_BANDS NULL shows all bands. Else only the features whose `band` is in the array show.

        SCAMIN is the list of distinct SCAMIN denominators of the source, such as the output of `tile57_chart_scamin`. With values, the call makes one layer for each value with a fractional `minzoom` at the latitude SCAMIN_LAT. With NULL or a count of 0, the features show with no SCAMIN gate. Give the latitude of the center of the source as SCAMIN_LAT.

        A source with the name `signs` in the `sources` of the template stays in the style, and each layer of signs and of texts is there a second time for it, with `#signs` at the end of its id. It is for the tile of `tile57_compose_signs`.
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
    zig {
        function {tile57.style.buildFromTemplateScamin}
        errors tile57.style.buildFromTemplateScamin {OutOfMemory}
        synopsis {pub fn style.buildFromTemplateScamin(alloc: std.mem.Allocator, template_json: []const u8, m: *const mariner.Settings, colortables_json: []const u8, enabled_bands: ?[]const i32, now_unix: i64, scamin: []const u32, scamin_lat: f64) ![]u8}
        description {The call makes each layer of the style again from the template and the settings. With an empty SCAMIN list, it gives the result of `style.buildFromTemplate`.}
        code {
            fn restyle(template: []const u8, colortables: []const u8) !void {
                const m: tile57.Mariner = .{ .scheme = .dusk };
                const json = try tile57.style.buildFromTemplateScamin(gpa, template, &m, colortables, null, 0, &.{}, 0);
                defer gpa.free(json);
            }
        }
    }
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
    zig {
        function {tile57.style.diff}
        errors tile57.style.diff {OutOfMemory WriteFailed}
        synopsis {pub fn style.diff(alloc: std.mem.Allocator, old_json: []const u8, new_json: []const u8) ![]u8}
        description {The call gives the smallest list of MapLibre changes from OLD_JSON to NEW_JSON. Make the two styles with `buildFromTemplateScamin`.}
        code {
            fn changes(old: []const u8, new: []const u8) !void {
                const json = try tile57.style.diff(gpa, old, new);
                defer gpa.free(json);
            }
        }
    }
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
    zig {
        function {tile57.style.colorTablesJson}
        errors tile57.style.colorTablesJson {OutOfMemory}
        synopsis {pub fn style.colorTablesJson(alloc: std.mem.Allocator, xml: []const u8) ![]u8}
        description {The call reads the bytes of `ColorProfiles/colorProfile.xml` of the catalogue, and gives `colortables.json`. The C function uses the profile in the library.}
        code {
            fn colortables(xml: []const u8) !void {
                const json = try tile57.style.colorTablesJson(gpa, xml);
                defer gpa.free(json);
            }
        }
    }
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
    zig {
        function {tile57.style.json}
        errors tile57.style.json {BadColortables NoSpaceLeft OutOfMemory UnknownScheme WriteFailed}
        synopsis {pub fn style.json(alloc: std.mem.Allocator, opts: Options) ![]u8}
        description {The call makes a style from a full `tile57.style.Options`. The C function fills the options from its arguments and the catalogue in the library.}
        code {
            fn template(opts: tile57.style.Options) !void {
                const json = try tile57.style.json(gpa, opts);
                defer gpa.free(json);
            }
        }
    }
}

command tile57_symbology_params_defaults {
    group {c:Style and assets}
    synopsis {void tile57_symbology_params_defaults(tile57_symbology_params *p);}
    summary {Fills a `tile57_symbology_params` with the defaults: one item at its true size on a 256 x 256 box, in the day palette, on NODTA.}
    description {
        The struct tells `tile57_symbology_png` how to draw one item of the catalogue. Start from the defaults and change the fields that your user interface sets. NULL does nothing.
    }
    code c {
        tile57_symbology_params p;
        tile57_symbology_params_defaults(&p);
        p.palette = TILE57_SCHEME_NIGHT;
        p.pixel_ratio = 2.0;
        p.ground = "DEPDW";
    }
    see {tile57_symbology_png}
    zig {
        synopsis {pub const symbology.Params = struct { palette, px_w, px_h, pixel_ratio, scale, rotation_deg, pivot, bbox, curve, angle_deg, phase_x, phase_y, ground }}
        description {`tile57.symbology.Params{}` has the defaults of `tile57_symbology_params_defaults`. The fields have the names of the fields of `tile57_symbology_params`. `ground` is a `?[]const u8`.}
        code {
            fn nightParams() tile57.symbology.Params {
                return .{ .palette = .night, .pixel_ratio = 2, .ground = "DEPDW" };
            }
        }
    }
}

command tile57_symbology_list {
    group {c:Style and assets}
    synopsis {tile57_status tile57_symbology_list(uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Gives every symbol, line style, area fill pattern, and colour token of the catalogue in the library, as JSON.}
    description {
        The items are sorted by ID. Each symbol, line style, and pattern has its ID and its description. Each symbol also has the extent of its drawing about its pivot, in mm. Each colour token has its description, its hex value, and its RGB value in each palette:

        ```json
        {"px_per_mm": 3.78,
         "symbols": [{"id": "BOYCAN11", "desc": "can buoy green", "bounds": [-3.04, -3.51, 3.44, 0.75]}],
         "linestyles": [{"id": "ACHARE51", "desc": "boundary of an anchorage area"}],
         "patterns": [{"id": "DIAMOND1", "desc": "area of depth less than the safety contour", "cell": [22.5, 43.13]}],
         "colors": {"day": [{"token": "CHBLK", "desc": "Chart black", "hex": "#000000", "rgb": [0, 0, 0]}],
                    "dusk": [], "night": []}}
        ```

        `px_per_mm` is the number of px in one mm of an item at scale 1. `cell` is the lattice cell of a pattern, in mm: the width and the height. A staggered lattice repeats after two rows, so its cell is two rows high. The cell in device px is `cell * px_per_mm * scale * pixel_ratio`. A pattern cell has a cap of 854 px on a side, so this size gives the largest scale of a pattern before a call to `tile57_symbology_png`.
    }
    code c {
        uint8_t *json = NULL;
        size_t n = 0;
        if (tile57_symbology_list(&json, &n, NULL) == TILE57_OK) tile57_free(json);
    }
    returns {The JSON in `*out` and `*out_len`. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL.}
    see {tile57_symbology_png tile57_colortables_default {tile57 sheet}}
    zig {
        function {tile57.symbology.list}
        errors tile57.symbology.list {OutOfMemory}
        synopsis {pub fn symbology.list(alloc: std.mem.Allocator) ![]u8}
        description {The call gives the JSON of the C function.}
        code {
            fn items() !void {
                const json = try tile57.symbology.list(gpa);
                defer gpa.free(json);
            }
        }
    }
}

command tile57_symbology_png {
    group {c:Style and assets}
    synopsis {tile57_status tile57_symbology_png(tile57_symbology_kind kind, const char *id, const tile57_symbology_params *p, uint8_t **out, size_t *out_len, tile57_error *err);}
    summary {Draws one symbol, line style, or area fill pattern of the catalogue in the library as a PNG.}
    description {
        The call draws the item with the pixel path of the chart views, the same code as `tile57 sheet`. The PNG is `px_w * pixel_ratio` by `px_h * pixel_ratio` px. The box has the colour of the token `ground`, or NODTA.

        - A symbol has its pivot so that the drawing and the pivot sit in the middle of the box. `rotation_deg` turns it about the pivot. `pivot` and `bbox` draw the pivot and the extent of the drawing.
        - A line style goes through the middle of the box, in the direction `angle_deg`, to 12 px from the edge. `curve` bends it into an arc.
        - A pattern fills the box. Its lattice starts at `phase_x`, `phase_y`.

        `scale` sets the size relative to the true size. An ID that the catalogue does not have gives `TILE57_OK` with `*out` NULL.
    }
    argument kind { summary {`TILE57_SYMBOLOGY_SYMBOL`, `TILE57_SYMBOLOGY_LINESTYLE`, or `TILE57_SYMBOLOGY_PATTERN`.} }
    argument id { summary {The ID of the item, for example `BOYCAN11`.} }
    argument p { summary {The parameters, or NULL for the defaults of `tile57_symbology_params_defaults`.} }
    code c {
        tile57_symbology_params p;
        tile57_symbology_params_defaults(&p);
        p.scale = 2.0;
        p.pivot = true;
        uint8_t *png = NULL;
        size_t n = 0;
        if (tile57_symbology_png(TILE57_SYMBOLOGY_SYMBOL, "BOYCAN11", &p, &png, &n, NULL) == TILE57_OK && png)
            tile57_free(png);
    }
    returns {The PNG in `*out` and `*out_len`, or NULL and 0 for an unknown ID. Free it with `tile57_free`.}
    status TILE57_ERR_BADARG {An argument is NULL; `kind` or `palette` is not a value of its enum; a number is not finite; `px_w` or `px_h` times `pixel_ratio` is not 1 to 4096; `pixel_ratio` is not above 0 and at most 16; `scale` is not above 0 and at most 64; `curve` is not -1 to 1; `ground` is empty or longer than 16 bytes; or the cell of a pattern is over 854 device px on a side at this scale and pixel ratio. The message of `err` names the field and its limit, or the pattern, its cell in px, and the cap, for example `the cell of pattern DIAMOND1 is 510 x 978 px; the cap is 854 px`.}
    status TILE57_ERR_RENDER {The drawing fails.}
    see {tile57_symbology_params_defaults tile57_symbology_list {tile57 sheet}}
    zig {
        function {tile57.symbology.png}
        errors tile57.symbology.png {InvalidParams OutOfMemory PatternTooLarge RenderFailed}
        synopsis {pub fn symbology.png(alloc: std.mem.Allocator, item: Item, p: Params) !?[]u8}
        description {The call gives the PNG of the C function, or null for an unknown ID. `tile57.symbology.check` checks the parameters with the rules of the C function. `PatternTooLarge`: the cell of the pattern is over `tile57.symbology.MAX_PATTERN_CELL_PX` (854) px on a side at this scale and pixel ratio. `tile57.symbology.fault(buf, item, p)` gives the text of `InvalidParams` and `PatternTooLarge`: the field and its limit, or the pattern, its cell in px, and the cap. `tile57.symbology.patternCell(id)` gives the cell in mm, and `patternCellPx(id, p)` gives it in device px.}
        code {
            fn buoy() !void {
                const png = try tile57.symbology.png(gpa, .{ .kind = .symbol, .id = "BOYCAN11" }, .{ .scale = 2, .pivot = true }) orelse return;
                defer gpa.free(png);
            }
        }
    }
}
