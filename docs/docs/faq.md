# FAQ

This page answers the questions of the issues of the repository, and other usual questions. The answers come from the code and from runs on the sample chart.

## Can I use tile57 for navigation?

No. tile57 follows the display rules of S-52 and runs the S-101 Portrayal Catalogue of the IHO, but it is not a certified ECDIS. [Known limitations](limitations.md) gives the gaps.

## Which charts does tile57 read?

S-57 ENC charts with their updates, native S-101 charts, BSB/KAP raster sheets, and MBTiles files. [Charts and cells](concepts/charts.md) and [Raster charts](raster-charts.md) give the details.

## Must I bake a chart before I render it?

No, but a bake makes the renders faster and smaller. `tile57 png` and `tile57 pdf` accept a `.000` file. On the sample chart, a 1600×1200 PNG from the `.000` file needs 1.1 s and 234 MB. The same PNG from the archive needs 0.8 s and 62 MB ([Memory and speed](concepts/performance.md)). A compositor, a MapLibre map, and `tile57 ascii` need the archives.

## Why does a second `tile57 bake` take the same time as the first?

`tile57 bake` bakes each chart on each run. `tile57_bake_tree` of the C API (and `BakeTree` of Go) skips each chart whose archive is up to date ([Bake an ENC_ROOT](guides/enc-root.md)).

## Must I bake again to change the palette or the safety contour?

No. The tiles keep the S-52 color tokens and the depths of the depth areas and the soundings as fields. The style and the renderers apply the palette, the water colors of the contours, and the unit of depth at draw time ([Portrayal and display settings](concepts/portrayal.md)). Bake again for a new edition or a new update of a chart, or for a new version of tile57.

## The soundings are on, but a MapLibre map does not show them at the category Standard. Why?

This is issue [#80](https://github.com/beetlebugorg/tile57/issues/80), open in this version. With `soundings` set to 1 (always on) and the display category Standard, the PNG, PDF, canvas, and GPU outputs draw the soundings. The generated MapLibre style does not: its category filter has no exception for the class SOUNDG. To show the soundings in a MapLibre map, turn on the display category Other.

## Does tile57 show the national names of features (NOBJNM)?

Yes. Issue [#63](https://github.com/beetlebugorg/tile57/issues/63) asked for it, and it is closed. Set `preferred_language` of `tile57_mariner` to an ISO 639-2 code (`--language` on the CLI):

- On an S-57 chart, any code draws the national name (NOBJNM) where a feature has one. S-57 records no language for NOBJNM, so the engine gives it the code `und`.
- On an S-101 chart, a code that the chart states draws the name in that language. `tile57_chart_languages` gives the codes of a chart.
- An empty code draws the name of the portrayal (OBJNAM).

The bake keeps each name in the tiles, so the language changes with no new bake.

## Do I need a server?

No. The `tile57` program and the C library work offline. The JavaScript binding runs the full engine in a browser as WebAssembly, with no server ([Use the bindings](guides/bindings.md)). A web map with MapLibre needs a server for the tiles, or the `pmtiles://` protocol of the PMTiles library over the archives.

## How much disk space does a library use?

About the same as the source charts. The eight NOAA charts of the area of Annapolis (11 MB with their updates) give 8.6 MB of archives. The sample chart (1.5 MB) gives an archive of 1.4 MB.

## Which zoom levels does a bake give?

Each chart gets the zooms of its band at full detail, and the coarser zooms down to 0 ([Scales and zoom levels](concepts/scales.md)). The sample chart, a harbor chart at 1:12,000, gives the zooms 0 to 16. A client can zoom in past the last zoom of a bake.

## Where is the folder `OUT/tiles/`?

There is no such folder. A bake writes `OUT/NAME/NAME.pmtiles` for each chart and `OUT/partition.tpart`. Some files of the repository still name `OUT/tiles/`, such as the README of the Go binding and the scripts of the web example of the JavaScript binding. These files are out of date.

## What is the license?

The code of tile57 has the MIT license. The library has the S-101 Portrayal Catalogue and the Feature Catalogue of the IHO in it, with the copyright of the IHO. `THIRD_PARTY_LICENSES.md` gives each notice. NOAA charts are in the public domain of the U.S.
