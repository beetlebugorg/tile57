# Architecture

This page explains how tile57 turns an ENC chart into vector tiles. It also gives the layers of the code and the design of the memory. The S-57 standard calls one chart at one compilation scale a *cell*.

## The pipeline

A chart goes through these stages in the engine. The two source formats give the same S-101 feature and attribute records. A native S-101 dataset gives them directly. The engine converts an S-57 chart into them.

```text
S-101 ENC (.000)          S-57 ENC cell (.000)
   │ decode 8211             │ decode 8211            src/iso8211/  (iso8211)
   ▼                         ▼
S-100 spatial and         S-57 feature and            src/s57/      (s57)
feature records           geometry model
   │ assemble the            │ convert S-57 to         src/s101/ native.zig
   │ S-101 model             │ S-101 features                    / adapter.zig
   └───────────┬─────────────┘
               ▼
S-101 feature and attribute records
   │  apply the S-101 portrayal       src/portray/rules/
   ▼                                  (vendor/S-101_Portrayal-Catalogue)
portrayal instructions
   │  parse the instructions          src/s101/ instructions.zig
   ▼
scene generation                      src/scene/ (project, clip, draw calls)
   ▼
render Surface                        src/render/surface.zig
   ├─► tile surfaces:  MVT or MLT encode, PMTiles      src/tiles/
   │        MapLibre style.json, portrayal assets      src/style/, src/sprite/
   └─► pixel surfaces: PNG, vector PDF, terminal text  (src/render/)
```

1. **Decode ISO 8211.** S-101 and S-57 charts use the binary container format ISO/IEC 8211. The decoder reads its records and fields. The engine finds the format of the chart from the record schema of the file. One function opens a source chart for the bake, the readers, the program, and the bindings: `source.open` (`src/s101/source.zig`). It applies the updates in sequence, and its report names each update that is not in the chart.
2. **Build the S-101 model.** The engine reads a native S-101 dataset (S-100 Part 10a) straight into S-101 feature and attribute records. The code tables of the dataset have the S-101 names of the classes and the attributes, and its complex attributes are explicit, so it needs no conversion. For an S-57 chart, the engine builds the S-57 feature and geometry model (depth areas, buoys, coastlines, and the other classes), and converts it to the same S-101 records. In both cases, the geometry (from the vector topology) and the attributes go into a model in memory that the engine can query.
3. **Apply the S-101 portrayal.** The rules of the IHO S-101 Portrayal Catalogue are in Zig, one for each class of feature (`src/portray/rules/`). They select the symbol, the color, the line style, and the conditional symbology of each feature. The IHO publishes the rules as Lua files, and those run in embedded Lua 5.4 with `zig build -Drule-engine=lua`. `-Drule-engine=compare` runs both engines, and stops at the first difference. A release has no Lua, except with `-Dlua-rules`. The trace of a rule and a folder of your own rules need it.
4. **Convert the instructions.** The engine turns the portrayal output into simple primitives: filled polygons, stroked lines, symbols, patterns, soundings, and text.
5. **Make the scene.** The engine projects each primitive to Web Mercator tile coordinates, and clips it (extent 4096, buffer 64). Then it sends each primitive as a draw call to a Surface.

### The Surface

Each output format implements one interface: `Surface` (`src/render/surface.zig`). The engine sends draw calls with meaning: S-52 color tokens, symbol names, raw depths, and the display metadata of each feature. The surface that gets the calls decides the output:

- The tile surface writes the calls into MVT or MLT tiles for a client renderer.
- The pixel surface resolves the calls (tokens to RGB, symbol names to vector outlines), and paints a PNG or a vector PDF. The PDF is the same for the same input.
- The ASCII surface writes the calls to a grid of Unicode characters for a terminal. It can add ANSI colors, or send pixels through the graphics protocol of kitty.

[Rendering](rendering.md) gives the details.

### Tile formats

A bake encodes MLT ([MapLibre Tile](https://github.com/maplibre/maplibre-tile-spec)) by default. MapLibre GL JS 5.12 and later decodes MLT with the option `encoding` of the vector source. `tile57_style_template` sets that option from its `tile_encoding` argument. The engine can also encode Mapbox Vector Tiles for a client with no MLT decoder. `tile57_info.tile_type` gives the encoding of the tiles of a chart, so that a host can set the option of its renderer.

### The handoff between bands

Charts of different compilation scales can overlap. For each tile, the compositor uses the best band. It clips each chart to the ownership partition. In each tile, the M_COVR coverage of the finer chart owns its ground, and a coarser chart draws only where no finer chart has coverage. The bands meet with no holes and no double draws, and the style needs no handoff field on the features.

### The signs of an area

A bake puts the sign, the number, and the name of an area at the middle of the area in its chart. A finer chart can cover that middle, or cut the area into parts. The compositor then gives each part that stays in view a sign of its own, at the middle of the part. The number of a depth contour and the name of a line follow the same rule. An area with no part covered keeps the sign of the bake, and a part that is less than 1 mm wide on the paper chart gets no sign. The archive of each chart has a list of its areas with a sign for this, and `src/compose/movesigns.zig` has the rules.

### Overscale indication (`oscl`)

S-52 clause 10.1.10.2 asks for a pattern of vertical lines (`OVERSC01`) on the data of the smaller scale, when charts of two scales are on one display and the coarser one is shown at two times its compilation scale or more. A bake sees one chart alone, so the compositor adds the pattern. It covers the ground of the coarser chart in each tile that has a finer chart within 24 tiles, which is a display of 4,000 pixels. Its field `oscl` is half of the denominator of the compilation scale, and the pattern shows from 1:`oscl` on.

Two charts of one band count as one scale when their scales are less than two times apart. A chart that is alone on the display has no pattern: there S-52 asks for a number, which the program that draws the chart shows (`tile57_compose_coarsest_scale` gives the scale for it). The mariner setting `show_overscale` (default on) shows or hides the pattern, and so does the viewing group 21030.

### The line between two charts

S-52 clause 10.1.9.1 asks for a gray line where the navigational purpose of the charts changes, for example from an approach to a harbor. The compositor draws it on the edge where the ground of the two charts meets, so it is never on top of a better chart. The purpose is the third character of the name of an ENC. Two charts of one purpose have no line, even when their scales differ. For two S-101 charts, S-98 clause 11.3.1 counts: a line where the scales are more than three steps apart. For one chart of each kind, no document gives a rule. There the scale stands for the purpose, and either rule is enough.

A bake adds the same line inside a chart, at the limit of an `M_CSCL` area with another compilation scale. The viewing group 21030 shows or hides all of these lines, and a tap finds no object there.

## The Zig modules

Each stage is a Zig module of `build.zig`. Most modules use no libc and build for each target.

| Module | Description |
|--------|------|
| `iso8211` | The reader of the ISO/IEC 8211 container. It is the bottom layer, and uses only the standard library. |
| `s57` | The S-57 chart parser and the geometry model. It reads the records through `iso8211`. |
| `s101` | The S-101 catalogue, the reader of native S-101 datasets, the converter from S-57 to S-101, the open of a source chart with its updates, and the portrayal instructions. |
| `portray` | The S-101 rules in Zig, and the runner of the Lua rules for a build that has them. |
| `tiles` | The MVT and MLT encoders, gzip, the PMTiles container, and the tile math of Web Mercator. |
| `render` | The Surface, the resolver (colors and display gates), and the pixel code: Canvas, PNG, PDF, and ASCII. |
| `geometry` | Integer geometry for the composition: the ownership of each tile. |
| `coverage` | The coverage of each chart in the metadata of its PMTiles archive: M_COVR, the compilation scale, and the identity. |
| `compose` | The runtime compositor: any `(z, x, y)` tile from the baked archives and the ownership partition. |
| `scene` | The scene generation and the banded baker (`bake_enc.zig`). |
| `style` | The S-101 color tables and line styles, the layers of the MapLibre `style.json`, and the model of the S-52 mariner settings (`mariner.zig`). |
| `sprite` | The S-101 sprite atlas and the atlas of area fill patterns, from the symbols and area fills of the catalogue. It rasterizes SVG, and links libc. |
| `raster` | Raster charts: the MBTiles reader (vendored SQLite) and the BSB/KAP decoder. It links libc. |
| `zipsrc` | The reader of charts in a `.zip` file, one entry at a time. |
| `auxfiles` | The text and picture files that a feature names (TXTDSC, NTXTDS, PICREP). |
| `errors` | The errors of the engine. The C ABI maps each error to a `tile57_status`. |
| `engine` | The pure modules in one import. It is the root of the tests. |
| `tile57` | The public API (`src/tile57.zig`). |

The `style` and `sprite` modules make the portrayal assets from the S-101 Portrayal Catalogue: color tables, line styles, sprites, and patterns. They read the bytes of the catalogue as input and do not import `s101`. A caller can use each of them alone.

`portray`, `sprite`, and `raster` are the modules that link libc. The pure test build does not import them. The C ABI (`src/capi.zig`) is a thin layer over the same Zig API as the module `tile57`.

## The layers of the API

The public API joins the modules into these entry points:

- **`Chart`**: one open chart, with no composition. Open a baked PMTiles archive with `openFile` (mapped into memory) or `openBytes`. `openFile` also opens one source chart with its updates. `report` says what is in the chart. Then get its outputs:
  - views: `renderView` (PNG, PDF, or a callback canvas) and `renderSurfaceView` (GPU callbacks in world space),
  - the pick: `queryPoint`, or `queryFeatures` for the feature index of each hit of a source chart, with the settings of the view and the soundings at the point in `queryFeaturesWith`,
  - the metadata getters,
  - for an archive, its stored tiles through `pmtilesReader()`.

  In the C ABI, these are `tile57_chart_tile`, `tile57_chart_png`, `tile57_chart_pdf`, `tile57_chart_canvas`, `tile57_chart_surface`, and `tile57_chart_query`. A streaming open of an ENC_ROOT (`openPath`, `openCharts`, `openChartsStreaming`) gives the metadata and the features of the raw source data, as the C readers `tile57_enc_*` do. It gives no tiles and no renders.
- **Tiles**: bake each chart to its own PMTiles archive at its compilation scale (`tile57_bake_chart_bytes` runs the banded baker `scene/bake_enc.zig` on one chart). Then a runtime compositor joins the overlapping charts through an ownership partition. It gives the same outputs as a chart, composed: `tile57_compose_tile` for any `(z, x, y)`, and `tile57_compose_png`, `_pdf`, `_canvas`, `_surface`, and `_query` for views and the pick. A bake is always one chart to one archive.
- **The style and the assets**: `style.build` (`style/maplibre.zig`), `style`, and `sprite`. They make the MapLibre style and its portrayal assets (`tile57_style_build` and `tile57_bake_assets` in the C ABI).

## The design of the memory

tile57 holds only the data of the current work:

- **Each chart is read when needed.** The open of an ENC_ROOT reads the header of each chart into a small spatial index (the band and the bounding box). The engine reads and parses the bytes of a chart only when a query of metadata or features needs them, and frees them after it.
- **Ownership, not layers.** The ownership partition resolves the charts of different compilation scales that overlap. In each band, one chart owns each part of the ground of a tile, so the composition does not load each chart that overlaps.
- **A streaming open.** `openChartsStreaming` and its driver for files, `openPath`, take the metadata of each chart (bounding box and scale) and a reader. The C readers `tile57_enc_*` use `openPath`. The engine reads the bytes of a chart only on demand, and frees them after each call. A host holds only the bytes of the current work. Use this open for a large ENC_ROOT.
- **One bake for each chart.** Each chart bakes alone at its own compilation scale. A bake holds the parsed data of one chart at a time, so the memory does not grow with the size of the catalogue.
- **A tile cache.** The engine keeps the tiles that it makes or decodes in a cache of each chart, with the key `z<<48 | x<<24 | y`. The cache goes with the chart. A host that runs for a long time closes the charts that it no longer renders.

## The bake

The command `tile57 bake SOURCE -o DIR` writes the structure that the compositor reads: one archive for each chart, and the ownership partition.

```text
out/
  US5MD1MC/US5MD1MC.pmtiles       one archive for each chart, at its compilation scale
  US5MD1MC/US5MD1MC.pmtiles.sha   the hash of the archive
  partition.tpart                 the ownership partition: the chart of each part of the ground
```

There is no merged archive. The compositor makes any `(z, x, y)` tile from the overlapping charts on demand (`tile57_compose_tile`). A new bake of one chart does not write the full ENC_ROOT again. The portrayal assets come from separate commands (`tile57 assets`, `tile57 style`). The tiles have S-52 color tokens, not RGB. The tiles and the assets come from the same S-101 catalogue, so they match. [Tile schema](tile-schema.md) gives the layers and the fields of the tiles, and the version of the schema.
