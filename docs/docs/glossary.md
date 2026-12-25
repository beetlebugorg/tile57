# Glossary

This page gives the meaning of each term that these docs use. A term in *italics* in a meaning has its own entry.

**Archive**: A PMTiles file that a *bake* writes for one *chart*: `DIR/NAME/NAME.pmtiles`. It has the vector *tiles* of the chart and metadata with its *coverage*, its *compilation scale*, and its identity.

**Bake**: The step that reads a source *chart*, runs the *portrayal*, and writes an *archive*. `tile57 bake` and `tile57_bake_tree` bake. [The bake and the compositor](concepts/bake.md).

**Band**: One of six groups of charts by their *compilation scale*: berthing, harbor, approach, coastal, general, or overview. The names are those of the navigational purposes of ENCs, but the producer decides the purpose, and it can be another one. Each band has a range of *zoom levels*. [Scales and zoom levels](concepts/scales.md).

**BSB/KAP**: The file format of the raster navigational charts (RNC) of NOAA. A `.KAP` file is one sheet. [Raster charts](raster-charts.md).

**Cell**: The term of S-57 for one *chart* at one *compilation scale*. The CLI uses it in some command names, such as `tile57 cells`.

**Chart**: One ENC dataset (`NAME.000` and its *updates*), one raster sheet, or the *archive* of one of them. The C type `tile57_chart` is an open archive.

**Color token**: The name of an S-52 color, such as `DEPVS` (very shallow water). The *tiles* keep tokens, and `colortables.json` gives the RGB value of each token in each *palette*.

**Compilation scale**: The scale at which the producer compiled a chart: the S-57 field CSCL, the N of 1:N.

**Compositor**: The object that joins many *archives* into one chart for each request, through the *ownership partition*. The C type is `tile57_compose`.

**Coverage**: The area of a chart that has data: the S-57 meta object M_COVR. The *ownership partition* uses it.

**Display category**: One of the three S-52 groups of features: Base, Standard, and Other. The *mariner settings* select the categories that show.

**ECDIS**: Electronic Chart Display and Information System: a certified navigation system that shows ENCs. tile57 follows the display rules of ECDIS, but it is not a certified ECDIS.

**ENC**: Electronic Navigational Chart: an official vector chart in S-57 or S-101.

**ENC_ROOT**: A folder of ENC files, at any depth. A NOAA download has one.

**Edition** and **update**: An edition is a full new `.000` file of a chart. An update (`.001`, `.002`, ...) changes one edition. The *bake* applies the updates in order.

**Feature**: One object of a chart, with an object class (such as `BOYLAT`), a geometry (point, line, or area), and attributes.

**Isolated danger**: A wreck, a rock, or an obstruction that is not deeper than the *safety contour*, in water that is safe. It has the symbol `ISODGR01` and the *display category* Base, and it shows at each scale.

**Mariner settings**: The display settings of the user of a chart: the *palette*, the depths of the contours, the *display categories*, and others. The C type is `tile57_mariner`. [Portrayal and display settings](concepts/portrayal.md).

**MLT**: MapLibre Tile, the default encoding of the vector *tiles* of a bake. MapLibre GL JS 5.12 and later decodes it.

**MVT**: Mapbox Vector Tile, the other encoding of vector tiles. `tile57_info.tile_type` tells the encoding of an archive.

**Overscale**: A display at a larger scale than the *compilation scale* of a chart. S-52 asks for a number on the display, which the program around tile57 shows. Beside a finer chart and from two times on, the engine draws the pattern `OVERSC01`.

**Ownership partition**: For each *band*, the division of the ground into parts, with one chart for each part. It is the file `partition.tpart` beside the *archives*.

**Palette**: One of the three S-52 color schemes: day, dusk, and night.

**Pick**: The query of the features at a point of the display, as at a tap or a click. `tile57_compose_query` does it.

**PMTiles**: A file format that holds a full set of map *tiles* in one file, with an index.

**Portrayal**: The step that decides how to draw each *feature*: its symbol, its color, its line style, its text, and its priority. tile57 runs the rules of the S-101 Portrayal Catalogue for it.

**Safety contour**: The depth that the mariner sets as the limit of safe water. The display draws the contour of that depth as a thick line, and colors the water on each side. When the chart has no such contour, the next deeper one counts.

**Safety depth**: The depth that the mariner sets for the soundings. A sounding of this depth or less is bold.

**SCAMIN**: The S-57 attribute that gives the smallest display scale for a feature. At a coarser scale, the feature does not show.

**S-52**: The IHO specification of the display of ENC in an ECDIS: the colors, the palettes, the display categories, and the mariner settings.

**S-57**: The IHO transfer standard of digital hydrographic data, and the format of most ENCs today.

**S-65**: The IHO guidance for the conversion of S-57 ENC data to S-101.

**S-98**: The IHO specification of how an ECDIS shows charts and other data of S-100 together. For S-101 charts it takes the place of S-52.

**S-101**: The ENC product specification of the S-100 framework of the IHO. Its Portrayal Catalogue has the rules that tile57 runs.

**Sounding**: A depth that somebody measured at one point. The number on the chart is for low water, or for the datum that the chart names.

**Tile**: One square of a web map at a *zoom level* Z, with the address Z/X/Y. A tile of tile57 has vector data in *MLT* or *MVT*, or a picture for a raster chart.

**Viewing group**: A number that S-52 gives to each kind of feature. A host can hide a viewing group with `viewing_groups_off`.

**Zoom level**: The scale step of a web map in Web Mercator. At zoom Z, the world is 2^Z × 2^Z *tiles*.
