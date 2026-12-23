# FAQ

This page answers usual questions. If the words are new to you, start with [Charts and cells](concepts/charts.md) and the [Glossary](glossary.md).

## Can I use tile57 for navigation?

No. tile57 follows the display rules of S-52 and runs the S-101 Portrayal Catalogue of the IHO, but it is not a certified ECDIS. [Known limitations](limitations.md) gives the gaps, and the faults that can mislead.

## Where do I get charts?

NOAA gives its ENCs of U.S. waters for free, in S-57. Other countries often sell theirs, and some encrypt them. tile57 does not read encrypted charts (S-63). For a first test, use the sample chart of the repository, `bindings/go/testdata/US5MD1MC.000`: the harbor of Annapolis.

## Which charts does tile57 read?

S-57 ENC charts with their updates, native S-101 charts, BSB/KAP raster sheets, and MBTiles files. [Charts and cells](concepts/charts.md) and [Raster charts](raster-charts.md) give the details.

## Must I bake a chart before I render it?

No, but a bake makes the renders faster and smaller. `tile57 png` and `tile57 pdf` accept a `.000` file. On the sample chart, a 1600×1200 PNG from the `.000` file needs 1.7 s and 730 MB. The same PNG from the archive needs 0.8 s and 62 MB ([Memory and speed](concepts/performance.md)). A compositor, a MapLibre map, and `tile57 ascii` need the archives.

## Why does a second `tile57 bake` take the same time as the first?

`tile57 bake` bakes each chart on each run. `tile57_bake_tree` of the C API (and `BakeTree` of Go) skips each chart whose archive is up to date ([Bake an ENC_ROOT](guides/enc-root.md)).

## Must I bake again to change the palette or the safety contour?

No. The tiles keep the S-52 color tokens and the depths of the depth areas, the soundings, and the dangers as fields. The style and the renderers apply the palette, the water colors of the contours, the isolated dangers, and the unit of depth at draw time ([Portrayal and display settings](concepts/portrayal.md)). Bake again for a new edition or a new update of a chart, or for a new version of tile57.

## Why is all of the water dark blue?

The safety contour is 10 m by default, and the water of your chart is less deep. The colors tell a ship that needs 10 m to stay out. Set the depth that your ship needs, such as `--safety 5` ([Depths and contours](concepts/portrayal.md#depths-and-contours)).

## Why are there no buoys when I zoom out?

A feature can have a coarsest scale, SCAMIN. Below the zooms of its chart, tile57 hides such a feature. On the sample chart, the buoys show from zoom 13 ([SCAMIN](concepts/scales.md#scamin)).

## Why is my picture gray and empty?

The view is outside the data. Check these three things:

- The order of `--view` is longitude, latitude, zoom. Annapolis is `-76.48,38.974,15`.
- The zoom is not past the deepest zoom of the archive. `tile57 inspect FILE.pmtiles` gives it: 16 for the sample chart.
- The chart covers the point. `tile57 cells` gives the bounding box.

## Does tile57 show the national names of features (NOBJNM)?

Yes. Set `preferred_language` of `tile57_mariner` to an ISO 639-2 code (`--language` on the CLI):

- On an S-57 chart, any code draws the national name (NOBJNM) where a feature has one. S-57 records no language for NOBJNM, so the engine gives it the code `und`.
- On an S-101 chart, a code that the chart states draws the name in that language. `tile57_chart_languages` gives the codes of a chart.
- An empty code draws the name of the portrayal (OBJNAM).

The bake keeps each name in the tiles, so the language changes with no new bake.

## Do I need a server?

No. The `tile57` program and the C library work offline. The JavaScript binding runs the full engine in a browser as WebAssembly, with no server ([Use the bindings](guides/bindings.md)). A web map with MapLibre needs a server for the tiles, or the `pmtiles://` protocol of the PMTiles library over the archives.

## How much disk space does a library use?

About the same as the source charts. The eight NOAA charts of the area of Annapolis (11 MB with their updates) give 8.6 MB of archives. The sample chart (1.56 MB) gives an archive of 1.57 MB.

## Which zoom levels does a bake give?

Each chart gets the zooms of its band at full detail, and the coarser zooms down to 0 ([Scales and zoom levels](concepts/scales.md)). The sample chart, a harbor chart at 1:12,000, gives the zooms 0 to 16. A client can zoom in past the last zoom of a bake.

## Where is the folder `OUT/tiles/`?

There is no such folder. A bake writes `OUT/NAME/NAME.pmtiles` for each chart and `OUT/partition.tpart`. Some files of the repository still name `OUT/tiles/`, such as the README of the Go binding and the scripts of the web example of the JavaScript binding. These files are out of date.

## What is the license?

The code of tile57 has the MIT license. The library has the S-101 Portrayal Catalogue and the Feature Catalogue of the IHO in it, with the copyright of the IHO. `THIRD_PARTY_LICENSES.md` gives each notice. NOAA charts are in the public domain of the U.S.
