# tile57

> [!WARNING]
> tile57 is not a certified or tested navigation product. Do not use it to navigate. [Known limitations](limitations.md) lists the gaps.

tile57 is a nautical chart engine. It reads electronic navigational charts (ENCs) in two formats of the IHO:

- S-101, the format of the S-100 family. Hydrographic offices start to publish charts in this format.
- S-57, the older format. NOAA and other offices publish thousands of S-57 charts. The S-57 standard calls one chart at one compilation scale a *cell*.

tile57 finds the format of a chart from its file. A native S-101 chart goes straight to the portrayal. An S-57 chart goes through a conversion to the S-101 data model first. This conversion is best effort, because S-57 has no exact S-101 equivalent ([Known limitations](limitations.md)). Then tile57 runs the S-101 Portrayal Catalogue of the IHO in embedded Lua. The catalogue decides how to draw each feature, with the S-101 symbology. S-101 symbology replaces S-52.

## The outputs

The main output is vector tiles, which a client gets by `(z, x, y)`:

- [MapLibre Tiles](https://github.com/maplibre/maplibre-tile-spec) (MLT), the default.
- Mapbox Vector Tiles (MVT).

tile57 also writes the MapLibre GL style of the tiles, and the portrayal assets of the style: the color tables, the line styles, the sprite atlas, and the atlas of the area fills. A renderer such as [MapLibre](https://github.com/maplibre/maplibre-native) draws a full chart from these files alone.

The [native renderer](rendering.md) draws the same scene to other outputs, with no browser and no GPU:

- PNG images.
- Vector PDF pages. The same input gives the same bytes.
- A terminal, as a grid of Unicode characters or as kitty graphics.

The renderer applies the display settings of the mariner at the time of the render.

The engine is one Zig library with a C ABI. The repository also has Go bindings. The library builds for Linux, macOS, and Windows, and for WebAssembly.

## The pipeline

```text
S-57 ENC cell (.000)
   │  ISO 8211 decode                    src/iso8211/
   ▼
S-57 feature and geometry model          src/s57/
   │  S-57 to S-101 conversion           src/s101/ (adapter)
   ▼
S-101 feature records
   │  S-101 portrayal (embedded Lua)     src/portray/ and the rules
   ▼
portrayal instructions                   src/s101/ (instructions)
   │  scene generation                   src/scene/ (project, clip, draw calls)
   ▼
render Surface ──► MVT or MLT tiles, PMTiles (src/tiles/), MapLibre style.json, assets
             └───► PNG, vector PDF, terminal text (src/render/)
```

This is the flow of one S-57 chart. A native S-101 chart starts at the S-101 feature records. [Architecture](architecture.md) shows both paths.

The rule of the engine is "bake, then compose". Each source chart bakes one time to its own PMTiles archive. Each output comes from the baked archives: a tile, a PNG, or a query. The [runtime compositor](architecture.md) joins the charts that overlap into one chart when a client asks for a tile.

## The memory model

The engine holds only the data of the current work:

- An ENC_ROOT with many charts gets a small index: the band and the bounding box of each chart. A streaming open reads the bytes of a chart only when a query of metadata or features needs them. It frees the bytes when the chart leaves the cache.
- Each chart bakes to its own PMTiles archive at its compilation scale. A bake holds one chart at a time.
- The compositor maps the archives into memory and joins the charts for each `(z, x, y)` through an ownership partition. A server does not load the full set of charts.
- The format and encoder modules (`iso8211`, `s57`, `s101`, `tiles`, `render`, `scene`, `style`) use no libc. Only the Lua portrayal (`portray`) and the sprite rasterizer (`sprite`) use C.

## Portrayal

tile57 runs the Lua rule files of the IHO S-101 Portrayal Catalogue in embedded Lua 5.4. The tiles have color tokens of S-52, not RGB values. The file `colortables.json` gives the Day, Dusk, and Night value of each token. A renderer changes the palette with no new tiles.

## The next pages

- [Installation](installation.md): install the program, or build it from source.
- [Getting started](getting-started.md): bake a chart, and get a tile from the CLI, C, and Zig.
- [The CLI](cli.md): the commands of the `tile57` program.
- [Zig API](zig-api.md): the module `tile57`.
- [C API](c-api.md): the functions `tile57_*` of `include/tile57.h`.
- [Reference](https://beetlebug.org/tile57/reference/): one entry for each command and each C function.
- [Architecture](architecture.md): the pipeline and the Zig modules.
- [Tile schema](tile-schema.md): the layers and the fields of the tiles.
- [Rendering](rendering.md): the native renderer for PNG and PDF.
- [GPU rendering](gpu-rendering.md): the buffers, the uniform block, the shaders, and the batcher of a GPU host.
- [Known limitations](limitations.md): the parts that do not render yet.
