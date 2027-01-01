# Rendering

tile57 has a native S-52 renderer. It draws a finished chart from ENC charts, as a PNG image or a vector PDF, with no MapLibre, no browser, and no GPU. This page explains how the renderer works, how to use it, and how to extend it.

> [!NOTE]
> To draw the chart on a GPU, read [GPU rendering](gpu-rendering.md). That page gives the buffers, the uniform block of the shaders, the shaders, and the batcher.

## Summary

The engine turns charts into draw calls. The scene generator reads the charts and runs the S-101 portrayal rules. Then it calls the methods of a Surface, such as `fillArea("DEPVS", rings)` or `drawSymbol("BOYLAT13", point)`. The Surface that gets the calls decides the output:

- The tile surface writes the calls into MVT or MLT tiles. A MapLibre client draws them later.
- The pixel surface resolves the calls: color tokens to RGB, and symbol names to vector outlines. Then it paints them on a Canvas: a raster canvas for PNG, or a PDF canvas for print.

## The design

```text
             ┌──────────────────────────────────────────────┐
 ENC chart ─►│  scene generator (src/scene/)                │
             │  parse → S-101 portrayal →                   │
             │  project → clip → draw calls, per tile/view  │
             └───────────────────┬──────────────────────────┘
                                 │  the Surface interface (src/render/surface.zig)
                                 │  fillArea · fillPattern · strokeLine ·
                                 │  drawSymbol · drawSounding · drawText
              ┌──────────────────┼─────────────────────┐
              ▼                  ▼                     ▼
        TileSurface         NoopSurface           PixelSurface (src/render/pixel.zig)
        write the           discard (bench)       resolve, lay out, declutter
        calls                                          │
              │                                        │  the Canvas interface
              ▼                                        │  fillPath · strokePath ·
        MVT or MLT tiles                               │  fillPattern · drawGlyphRun
        and MapLibre style                   ┌─────────┴─────────┐
        (the client draws them)              ▼                   ▼
                                       RasterCanvas         PdfCanvas
                                       → PNG                → PDF (real text objects)
```

Two interfaces do the work:

- **Surface** (`src/render/surface.zig`) is the interface of meaning. Its calls have S-52 data: color tokens such as `DEPVS`, symbol names such as `BOYLAT13`, raw sounding depths, and S-52 metadata (draw priority, display category, SCAMIN). Nothing is resolved yet. For this reason, the tile surface writes tiles that a client can style again. A MapLibre client can change the palette or the safety contour with no new bake, because the tiles have the names and not the pixels.
- **Canvas** (`src/render/canvas.zig`) is the interface of drawing. A call to a Canvas has resolved data: RGB colors, flat polygon outlines, and glyphs at their positions. A Canvas has no data about charts. Its shape is that of a usual 2D drawing API, so a new output format is one small file.

The PixelSurface is between the two interfaces. All pixel formats use it. It does the work that needs the chart:

- The resolver (`src/render/resolve.zig`) turns color tokens into RGB for the palette. It evaluates the display gates of the mariner at the time of the render: the display category, the SCAMIN gate, the viewing groups, and the text groups.
- The symbols draw from the SVG files of the catalogue as vector outlines (`src/render/symbols.zig`, and the store of `src/sprite/` with nanosvg). The engine copies no bitmaps, so a symbol stays sharp at each scale.
- The soundings use the digits of the routine SNDFRM04, as the tile path does, with the safety depth and the depth unit of the mariner.
- The text uses a TrueType reader of tile57 (`src/render/font.zig`) with the embedded Noto Sans. The engine removes the labels that collide over the full scene. The label with the higher draw priority stays, as in an ECDIS.
- The PixelSurface keeps the calls in a buffer, and sorts them into the S-52 paint order: areas, patterns, lines, symbols, soundings, and text. Then it paints them through the Canvas.

The PDF canvas writes each label as a PDF text object, with the embedded font and a ToUnicode map. A reader can select and search the text, and a print stays sharp. Both outputs are deterministic: the same scene gives the same file.

### The mariner settings in the pixel path

The tile path must fix the portrayal context at the time of the bake, because a tile archive cannot run the rules again for each user. The style changes some properties at run time to compensate. The pixel path evaluates the display gates of the mariner at the time of the render, for each source: the palette, the display category, SCAMIN, the viewing groups, the text groups, and the size scale.

A render of the CLI on a `.000` file also runs the S-101 rules with the actual safety contour, boundary style, and point symbol style of the mariner. This path is the path of an ECDIS. A render of a baked archive replays its tiles, so the results of the rules are those of the bake. A chart handle on a `.000` file (`Chart.openBytes` in Zig) runs the rules one time, as a bake does. In both, the parts that a style can change are evaluated again: the water colors, the safety contour, the soundings, and the dangers.

## Usage

### From the command line

These commands use the sample chart `US5MD1MC.000` of the repository (`bindings/go/testdata/`):

```sh
# One tile of a chart, as a PNG of 512 px
tile57 png US5MD1MC.000 14 4711 6263 -o tile.png --size 512

# A view of a chart: any center, a fractional zoom, any size
tile57 png US5MD1MC.000 --view -76.48,38.974,15.1 --size 1600x1200 -o annapolis.png

# The same view as a vector PDF with text that a reader can select
tile57 pdf US5MD1MC.000 --view -76.48,38.974,15.1 --size 1600x1200 -o annapolis.pdf

# A view of a baked archive in place of the source chart (tile replay)
tile57 png out/US5MD1MC/US5MD1MC.pmtiles --view -76.48,38.974,15.1 --size 1024x768 -o out.png

# The mariner settings
tile57 png US5MD1MC.000 --view -76.48,38.974,15.1 --size 800x600 -o night.png \
    --safety 5 --safety-depth 5 --feet --palette night --no-names --four-shades --simplified --dq --scale 1.5
```

The [reference of `tile57 png`](https://beetlebug.org/tile57/reference/tile57-png/) gives each option.

### From C

The rule is "bake, then render". Open a baked archive as a chart, and ask it for a view. The output is in `*out`. Free it with `tile57_free`, as with all outputs of the C API.

```c
tile57_chart *c = NULL;
tile57_chart_open("out/US5MD1MC/US5MD1MC.pmtiles", &c, NULL);

tile57_mariner m;
tile57_mariner_defaults(&m);
m.safety_contour = 5.0;
m.scheme = TILE57_SCHEME_NIGHT;

uint8_t *png;
size_t len;
tile57_chart_png(c, -76.48, 38.974, 15.1, 1600, 1200, &m, &png, &len, NULL);
/* Write or show the PNG. */
tile57_free(png);

uint8_t *pdf;
size_t plen;
tile57_chart_pdf(c, -76.48, 38.974, 15.1, 1600, 1200, &m, &pdf, &plen, NULL);
tile57_free(pdf);
tile57_chart_close(c);
```

This renders one chart with no composition. For a view of a full chart library, make the same call on the compositor: `tile57_compose_png` or `tile57_compose_pdf`. The compositor composes each tile of the view through the ownership partition first ([The bake and the compositor](concepts/bake.md)).

`m.size_scale` sets the physical size: with the correct value, 1 S-52 millimeter is 1 millimeter on the display. The renderer evaluates each field of `tile57_mariner` at the time of the render: categories, text groups, contours, and units.

`m.device_scale` is the density of the display: the device pixels for each reference pixel of the framebuffer. `size_scale` is the size preference of the mariner, and `device_scale` is the density of the display. The engine multiplies the two. The pixel outputs ignore `device_scale`, because the engine rasterizes at the width and the height of the call. It is necessary on the surface paths, where the engine sizes the text and the symbols in reference pixels and the host draws them. A host that draws at 2x and sets no `device_scale` gets collision boxes for glyphs of half the size that it paints. The labels then overlap on the screen.

### From Zig

Both interfaces are in the Zig API. Make a `PixelSurface`, and drive it with `scene.generateTile` or `scene.generateView`, or replay a decoded tile with `scene.replayTile`. The entry points of `Chart` are `renderView` (PNG, PDF, or canvas), `renderSurfaceView`, and `renderGpuScene` ([Render surfaces](api/render.md#render-surfaces)).

## Extensions

**A new output format is one Canvas implementation.** Implement the four methods `fillPath`, `strokePath`, `fillPattern`, and `drawGlyphRun` for your target, such as an SVG writer, a framebuffer, or a plotter. Each feature, symbol, and label of the chart comes to it resolved and at its position. Use `src/render/pdf.zig` (about 350 lines) as the model.

**A new tile format is one Surface implementation.** Implement the ten methods of the Surface, and you get the full stream of draw calls with their meaning. MVT and MLT use this interface (`TileSurface` in `src/scene/scene.zig`). A GeoJSON dump or a GPU display list can use it too.

**The C ABI** gives the same engine in three forms, all in S-52 paint order ([Render surfaces](api/render.md#render-surfaces)):

- `tile57_chart_canvas` calls a `tile57_canvas_cb` with resolved flat paths, patterns, and glyph outlines in pixel space: the Canvas.
- `tile57_chart_surface` calls a `tile57_surface_cb` with a stream in world space with meaning: the class and the SCAMIN of each feature, the world anchors, and outlines in reference pixels. A GPU host tessellates the stream one time and transforms it for each frame: the Surface.
- `tile57_chart_gpu_scene` gives GPU buffers that are ready to draw: triangulated, in paint order, and in ranges that each draw with one pipeline. The GPU host does no tessellation and keeps no copy of the S-52 order rules.

The two callback forms send the calls in sorted order: areas, patterns, lines, symbols, soundings, and text, by draw priority in each class. A host that draws in the order of the callbacks draws correctly, and needs no sort of its own. A GPU host that groups the calls by draw type to switch pipelines less often changes the order, and breaks the paint order. To prevent this, group the calls by bands of `display_priority`, and draw the bands in ascending order. Do not group by pipeline, and do not sort each group of one type. [Paint order](api/render.md#paint-order) gives the full rule. The [GPU scene](api/render.md#draw-ready-gpu-scenes-batched-buffers) does not need this rule: its ranges are in paint order, so the host draws them in sequence.

The two text callbacks also give the S-52 text group of the label. A host can draw group 11 (important text) larger or bold, and the other names at normal size. The group belongs to the label, not to the feature. The three forms have composed versions on the compositor: `tile57_compose_canvas`, `tile57_compose_surface`, and `tile57_compose_gpu_scene`. A new output format in Zig is one small file in `src/render/`.

A tile renderer can keep the geometry of each tile in a cache, with `tile57_chart_tile_surface` for each tile. For such a host, `tile57_chart_labels` (`tile57_compose_labels` on the compositor) sends only the text of the view. It resolves the labels against one collision pool for all tiles of the view, so labels do not collide or repeat at the edges of tiles. It uses the text callbacks and the world anchors of `tile57_surface_cb`, and draws no geometry. The host paints the tiles from its cache, then draws this text last. The chart (or the compositor) keeps the label candidates of each tile in a cache. Only the first view of a region runs the portrayal. A pan, a zoom, or a rotation over tiles in the cache resolves the candidates in the cache against the new view.

## The sign of an area in a view

An area has its sign and its name at one point in the tiles, near the middle of the area. A view of another part of a large zone does not have this point. The mariner then sees a border, but not what the zone forbids. S-52 PresLib 6.2.2 asks for the sign in the part that the view shows.

Each call that draws a view puts the sign there: the PNG, the PDF, the canvas, the surface, and the GPU scene. In a pan the sign stays at its place on the ground until this place leaves the view. The tiles do not change. A host that draws the tiles by itself, or with a style, has the sign only at the one point.

## Gaps

- Contour labels are horizontal. They do not turn along the line.
- The text has no kerning.
- A translucent fill prints opaque in a PDF.
- The replay of an archive does not overzoom past the baked range. The compositor gives one zoom more than the range.
- The PDF embeds the full label font (about 600 KB), not a subset.
