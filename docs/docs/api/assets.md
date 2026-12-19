# Portrayal assets

The portrayal assets are the files that a renderer needs beside the tiles: the colour tables, the line styles, the sprite atlas of the symbols, the pattern atlas of the area fills, and the glyph atlas of the labels. tile57 makes them from the S-101 Portrayal Catalogue in the library, or from a catalogue on the disk.

## All assets

```c
typedef struct {
    uint8_t *colortables;  size_t colortables_len;
    uint8_t *linestyles;   size_t linestyles_len;
    uint8_t *sprite_json;  size_t sprite_json_len;   uint8_t *sprite_png;  size_t sprite_png_len;
    uint8_t *pattern_json; size_t pattern_json_len;  uint8_t *pattern_png; size_t pattern_png_len;
} tile57_assets;

tile57_status tile57_bake_assets(const char *catalog_dir, tile57_assets *out,
                                 tile57_error *err);
void tile57_assets_free(tile57_assets *out);
```

[`tile57_bake_assets`](https://beetlebug.org/tile57/reference/tile57_bake_assets/) fills each field of a `tile57_assets` struct. A CATALOG_DIR of NULL or `""` uses the catalogue in the library. The library owns each buffer of the struct. Release the struct with [`tile57_assets_free`](https://beetlebug.org/tile57/reference/tile57_assets_free/).

## Atlases for a GPU host

```c
tile57_status tile57_bake_sprite_mln(const char *catalog_dir, double pixel_ratio,
                                     tile57_scheme scheme,
                                     tile57_assets *out, tile57_error *err);
tile57_status tile57_bake_glyph_sdf(tile57_assets *out, tile57_error *err);
tile57_status tile57_bake_glyph_sdf_face(tile57_assets *out, int32_t face, tile57_error *err);
tile57_status tile57_bake_glyph_sdf_codepoints(tile57_assets *out,
                                               const uint8_t *font_bytes, size_t font_len,
                                               const uint32_t *codepoints, size_t count,
                                               tile57_error *err);
tile57_status tile57_render_symbol_run(const char *catalog_dir, const char *run,
                                       double pixel_ratio, int scheme,
                                       uint8_t **out_rgba, uint32_t *out_w,
                                       uint32_t *out_h, tile57_error *err);
```

These calls set only `sprite_json` and `sprite_png`. Free the struct with `tile57_assets_free`.

- [`tile57_bake_sprite_mln`](https://beetlebug.org/tile57/reference/tile57_bake_sprite_mln/) makes the MapLibre sprite atlas. Each S-101 symbol is in one PNG, and each cell is centered on the pivot of its symbol. The JSON index is `{name: {x, y, width, height, pixelRatio}}`. PIXEL_RATIO is the density of the display, and SCHEME selects the palette of the artwork. The callbacks `draw_sprite` and `draw_pattern` of the [surface](render.md#host-surface-vector-callbacks) name the cells of this atlas.
- [`tile57_bake_glyph_sdf`](https://beetlebug.org/tile57/reference/tile57_bake_glyph_sdf/) makes an atlas of signed distance fields of the label font, for a host that draws text as SDF quads. `tile57_bake_glyph_sdf_face` makes the atlas of the bold or the italic face.
- [`tile57_bake_glyph_sdf_codepoints`](https://beetlebug.org/tile57/reference/tile57_bake_glyph_sdf_codepoints/) makes a glyph sheet for named codepoints from a font that the host gives, for a script that the bundled font does not cover. [`tile57_font_covers`](https://beetlebug.org/tile57/reference/tile57_font_covers/) and [`tile57_label_font_covers`](https://beetlebug.org/tile57/reference/tile57_label_font_covers/) tell if a font can draw a codepoint.
- [`tile57_render_symbol_run`](https://beetlebug.org/tile57/reference/tile57_render_symbol_run/) renders one run of symbols, such as a stack of sounding digits, to an RGBA image.

The CLI commands `tile57 assets`, `tile57 sprite`, `tile57 pattern`, `tile57 sprite-mln`, and `tile57 emit-glyphs` write the same assets to files.
