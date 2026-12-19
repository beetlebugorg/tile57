# Portrayal assets

`tile57.sprite` rasterizes the S-101 symbols and area fill patterns into atlases. A host loads an atlas one time and draws from it. The callbacks `draw_sprite` and `draw_pattern` of the [host surface](../api/render.md#host-surface-vector-callbacks) and the [GPU scene](../api/render.md#draw-ready-gpu-scenes-batched-buffers) name the cells of these atlases. The inputs are the SVG sources of the symbols and the area fills of the catalogue, and its CSS. The output is a `sprite.Atlas`: a packed PNG and a JSON index of the cells. The colour tables and the line styles are with the [MapLibre style](style.md).

```zig
pub fn sprite.spriteAtlas(a: std.mem.Allocator, srcs: []const sprite.SvgSrc,
                          css_data: []const u8) !sprite.Atlas

pub fn sprite.patternAtlas(a: std.mem.Allocator, fills: []const sprite.AreaFillSrc,
                           symbols: []const sprite.SvgSrc, css_data: []const u8) !sprite.Atlas

pub fn sprite.spriteMln(a: std.mem.Allocator, symbols: []const sprite.SvgSrc,
                        fills: []const sprite.AreaFillSrc, css_data: []const u8,
                        soundings: []const []const u8, ratio: f64) !sprite.Atlas
```

- `sprite.spriteAtlas` packs each S-101 symbol into one sheet.
- `sprite.patternAtlas` packs the area fill patterns and the symbols that they place.
- `sprite.spriteMln` makes the MapLibre sprite atlas: each symbol and each pattern in one sheet, each cell centered on its pivot, at the display density RATIO (1, 2, and up). A GPU host uploads this atlas. Give the same ratio to `renderGpuScene`, or the UVs of the sprites do not index the atlas.

`sprite.glyph.build(a, font, cps, em_px, pad)` makes the SDF atlas of the label glyphs, for a host that draws text as SDF quads.
