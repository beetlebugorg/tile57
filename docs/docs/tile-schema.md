# Tile schema

The vector tiles of tile57 have a fixed set of layers and fields. The generated MapLibre style uses this schema, so the names are a contract. To rename a layer or a field, change the style generator (`src/style/maplibre.zig`) to match, and increase the version of the schema.

The version of the schema is `tile57/4`. A change of a layer name or a field key increases it. The Zig API has the version in `tile57.style.SCHEMA_VERSION`. A tile, an archive, and a style do not have it, so use the tiles and the style of one version of tile57.

Each tile has an extent of 4096 and a buffer of 64.

> [!NOTE]
> A tile has the same schema when it comes from a baked PMTiles archive and when the engine makes it live from a raw S-57 chart. The same schema encodes as MLT or as MVT ([Architecture](architecture.md)).

| Layer | Geometry | Content |
| --- | --- | --- |
| [`areas`](#areas) | polygon | Areas with a color. |
| [`area_patterns`](#area_patterns) | polygon | Areas with a pattern. |
| [`lines`](#lines) | line | Solid lines, and lines with a simple dash. |
| [`lines-ls-NAME`](#lines-ls-name) | line | Lines with the complex line style `NAME`, one layer for each style. |
| [`safety_contour`](#safety_contour) | line | The edges that can be the safety contour. |
| [`point_symbols`](#point_symbols) | point | Symbols, and the labels of the depth contours. |
| [`soundings`](#soundings) | point | Depths. |
| [`text`](#text) | point | Labels. |
| [`pick_areas`](#pick_areas) | polygon | Areas that a tap can find and nobody draws. |
| [`light_figures`](#light_figures) | point | The rings, the arcs, and the legs of the lights. |

A tile has only the layers with a feature in it. The member `vector_layers` in the metadata of an archive has each layer but the layers `lines-ls-NAME`.

## The layers of hidden objects

Each layer of the table also has one with `far-` before its name, for example `far-soundings` and `far-lines-ls-NAME`. It has the same fields.

A tile below the band of its chart has such layers. They hold the objects that their `scamin` hides at each scale of the tile. With the scale minimum on, do not read them: a tile of a harbor chart at zoom 8 has most of its objects there. With `ignore_scamin` on, draw each one with the layer of the same kind.

Such a tile does not have each object of its chart:

- An object is in the tiles of the two zooms after the last one at which its `scamin` shows it, and in no tile farther out. A danger under water (`OBSTRN`, `WRECKS`, `UWTROC`) is in each tile.
- A tile in which the whole chart is less than 90 points wide and less than 90 points high has only the land and the coast (`LNDARE`, `COALNE`), the depth areas (`DEPARE`, `DRGARE`, `UNSARE`), the limit of the chart (`M_COVR`), and the hazards: the dangers under water, bridges, overhead cables and pipes, piles, pylons, platforms, mooring structures, fishing facilities, marine farms, gates, causeways, hulks, pontoons, floating docks, and each shoreline construction that high water covers. The size is that of the chart in the largest view of the tile, in which the tile is 1,024 points wide. In such a tile no line is hidden under another one on a shared edge, as the line above it is often not there.

S-52 does not speak about a chart that is drawn far below its scale. It expects a coarser chart there. So both limits are of tile57 and not of the standard. They apply to a chart of S-57. A native chart of S-101 has each object in each tile.

## A color is a name

The fields `color_token` and `halo_color_token` have S-101 color names, not RGB values. The style finds each name in `colortables.json` and gets the Day, Dusk, or Night color. A renderer changes the palette with no new tiles.

## Zoom levels and navigational bands

A nautical chart has no single scale. NOAA compiles each chart for a navigational purpose, from a wide overview to a berthing plan. The correct chart for a display depends on the zoom. Each chart has a compilation scale (`CSCL`, the denominator N of 1:N). The scale gives the band of the chart, and each band covers the Web Mercator zooms that match its scale:

| Band | Compilation scale (1:N) | Zooms |
| --- | --- | --- |
| Berthing | N ≤ 8,000 | 16 to 18 |
| Harbor | 8,000 < N ≤ 32,000 | 13 to 16 |
| Approach | 32,000 < N ≤ 130,000 | 11 to 13 |
| Coastal | 130,000 < N ≤ 500,000 | 9 to 11 |
| General | 500,000 < N ≤ 2,300,000 | 7 to 9 |
| Overview | N > 2,300,000 | 0 to 7 |

`src/tiles/band.zig` has this table. A chart with no scale goes in the band of 1:50,000. Two bands next to each other share one zoom, and the finer band owns it.

A vector tile scales with no loss, so a renderer overzooms the top level. The bake makes no deeper levels. In a band, a feature can have an S-52 SCAMIN: the scale below which it does not show. The field `scamin` has this value. The style hides the feature when the display is coarser than 1:`scamin`. Small features hide at their own scale, and the chart stays clear.

A chart also bakes the zooms below its band. A region that only harbor charts cover then has data at the zooms of the overview. The bake simplifies these lower tiles to the resolution of the display, not of the source:

- The simplification of each tile uses one display pixel, not half a pixel.
- The bake drops each polygon ring with an area of less than two display pixels squared. A coastline that is compiled for 1:20,000 has thousands of such rings in a tile at 1:35,000,000.

The bake decides one time for each line of the chart which of its points a zoom keeps. All areas and lines on it then have the same points, so two areas that meet in the chart also meet in each tile.

The zooms in the band of a chart keep the full resolution of the source.

## The fields of all layers

The features of each layer can have these fields. The style and the pick report read them. A field can be absent, so a program must test for it: the stripes of a withdrawn chart have no `class`, no `cell`, and no `s57`.

| Field | Type | Description |
| --- | --- | --- |
| `class` | string | The acronym of the S-57 object class. |
| `cell` | string | The stem of the source chart. |
| `s57` | string | The full S-57 attribute set of the feature, as a JSON object, for the pick report. A feature with no attributes does not have it, and `safety_contour` never has it. When NOAA made a chart in whole feet, each depth of a contour or a depth area also has its foot: `"DRVAL1":"3.6","DRVAL1_FT":"12"`. A program that shows feet takes that one. |
| `display_priority` | int | The S-52 draw priority: the order of fills and strokes. A higher number is on top. Each item has the priority of its own drawing instruction, and so the items of one chart feature can have different values. |
| `display_plane` | int | `1` for a mark above the radar picture. It is absent for a mark below it. |
| `display_category` | int | The display category: `0` base, `1` standard, `2` other. |
| `band` | int | The navigational band of the source chart, from `0` for berthing to `5` for overview. `255` is an unknown band. |
| `scamin` | int | The SCAMIN denominator N of 1:N. Only a feature with a SCAMIN has it. An isolated danger in safe water has none. |
| `object` | int | The index of the object in its chart. Only the signs, numbers, and texts at the middle of an area or a line have it, so that the compositor can move those of one object. |
| `fit_scale`, `fit_scale_turned` | int | The N of 1:N from which a sign beside the middle of its area lies in the area (S-52 PresLib 8.5.1): with north up, and in a view with any turn. A renderer hides the sign at a smaller scale. For signs of two times the normal size, use N/2. Only a point symbol of an area has them. |

### The choices of the mariner

A chart has a drawing for each value of some settings. A tile has all of them, and a renderer must draw only those of the current setting. A feature without the field shows for each value.

Some choices compare a depth of the tile with a depth of the mariner. A renderer must make each of these comparisons, or the chart shows deep water where the vessel can go aground:

- [The color of the water](#the-color-of-the-water), and the pattern of the shallow water: the contours of the mariner.
- [The dangers](#dangers): the safety contour and the safety depth.
- [The line of the safety contour](#safety_contour): the safety contour.
- [The digits of a sounding](#soundings): the safety depth.
- [The zones of data quality](#zones-of-data-quality): the safety contour.

| Field | Type | Description |
| --- | --- | --- |
| `vg`, `vg2` | int | The viewing group of the feature. A symbol with a second viewing group has it in `vg2`: a topmark has 27050 there, the label of a contour has 90031, a sign for more information has 90020 or 90021, a mark of low accuracy has 90011, and a mark of dates has 90022. A renderer must draw such a symbol only when both groups are on. |
| `vg_over` | int | A part of a line that lies under a line of higher priority on the same edge has the viewing group of that other line here. A renderer must draw this part only while that group is off (S-52 PresLib 10.3.4.1). |
| `cat_over` | int | The `display_category` of that other line, when a mariner can turn it off and still see this one. A renderer must then also draw the part while that category is off. |
| `radar_over` | int | `1` when that other line is under the radar (`display_plane` 0) and this one is over it. A renderer must then also draw the part while the picture of a radar, or another image, is beneath the chart. |
| `over_lo`, `over_hi`, `over_valdco` | number | A part of a line that lies on an edge of the [safety contour](#safety_contour) has the `safety_lo`, `safety_hi`, and `valdco` of that edge here. A renderer must draw this part only while the edge does not show as the safety contour (S-52 PresLib 10.3.4.1). The label of a depth contour stays. |
| `bnd` | int | The style of the boundaries: `0` plain, `1` symbolized. |
| `pts` | int | The style of the point symbols: `0` paper chart, `1` simplified. |
| `sect` | int | The legs of the light sectors: `0` short legs of 25 mm, `1` legs of the full length. |
| `date_start`, `date_end` | string | The first and the last day of the feature: `YYYYMMDD`, or `MMDD` for a date of each year. One of the two can be absent. |
| `date_recurring` | int | `1` when the dates are of each year, and `0` when not. It is present with a date. A range of each year can go over the new year: from `1001` to `0331`. |
| `masked` | int | `1` on a part of a boundary that the producer hides, because it is on the limit of the chart. Draw it only for the view of the boundaries of the meta objects. |
| `cancelled` | int | `1` on the stripes over a chart that its producer withdrew. A renderer must always draw them. They have no `class`, and a tap does not report them. |

### The values for a style

These fields repeat a value of the feature in the form that a filter or a sort key of MapLibre needs. A renderer can calculate each of them from the other fields and a latitude: the mean of the latitudes of the north edge and the south edge of the tile.

A zoom in these fields is one of MapLibre: the world is 512 pixels wide at zoom 0, and a pixel is 0.2645 mm. The scale of a zoom changes with the latitude, so the same `scamin` gives another `vz` in a tile farther north. The figure of a light, such as its ring, has the `vz` of the tile that has the light, so the two show and go together.

| Field | Type | Description |
| --- | --- | --- |
| `vz` | number | The zoom from which the feature shows, by its `scamin`. |
| `fz`, `fzt` | number | The zoom from which the sign shows, by its `fit_scale` and its `fit_scale_turned`. |
| `oz` | number | The zoom above which the chart is overscale, by its `oscl`. |
| `mq` | int | `1` on an object of the data quality, such as `M_QUAL`. |
| `lt` | int | `1` on a symbol of a light (`LIGHTS`). |
| `ep` | int | The sort key of a symbol or a sounding: `display_priority`, but `19` for a danger, so that it is over the soundings. The sign of an area pattern has `17` at most. |
| `lsk` | int | The sort key of a line: `display_priority` times 1000, minus the width in pixels. A wide outline is then under its line. |

### The links between features

A bake with `--feature-links` also writes the links of the S-57 chart. A bake without it does not.

| Field | Type | Description |
| --- | --- | --- |
| `LNAM` | string | The long name of the feature: its producer, its number, and its subdivision. |
| `LNAM_REFS` | string | The long names of the features that it refers to, with a comma between two. |

### Zones of data quality

A zone of bathymetric data quality (`M_QUAL`) can be for a range of depths. A renderer must draw the zone only when the safety contour of the mariner, rounded up to 0.1 m, is from `zone_lo` to `zone_hi`. A side with no limit has no field.

| Field | Type | Description |
| --- | --- | --- |
| `zone_lo`, `zone_hi` | number | The `DRVAL1` and the `DRVAL2` of the zone in meters. |

### The color of the water

A feature of the layer `areas` with `drval1` gets its color from the settings of the mariner, and not from `color_token`. Its `color_token` is the color for a safety contour of 30 m, which is wrong for most vessels. Take the first row for which both are true: `drval1` is the limit or more, and `drval2` is more than the limit.

| Color | Limit | With two shades |
| --- | --- | --- |
| `DEPDW` | The deep contour, or the safety contour when that is deeper. | The safety contour. |
| `DEPMD` | The safety contour. | Not used. |
| `DEPMS` | The shallow contour, or the safety contour when that is less deep. | Not used. |
| `DEPVS` | 0 m. | 0 m. |
| `DEPIT` | Each other depth area. | Each other depth area. |

The pattern `DIAMOND1` of the shallow water is in no tile, because it changes with the safety contour. When the mariner has it on, a renderer draws it over each feature with `drval1` for which the row of the safety contour is not true.

### Dangers

The S-101 rules of an obstruction, a wreck, and an underwater rock (`OBSTRN`, `WRECKS`, `UWTROC`) compare the depth of the danger, and the depth of the water around it, with the safety contour and the safety depth of the mariner. A bake runs the rules for each result that a setting can give. The tile has the marks of the danger one time for each result, in each layer, with these fields:

| Field | Type | Description |
| --- | --- | --- |
| `danger` | int | The result that the mark belongs to: `0` each setting, `1` a danger below the safety contour or in unsafe water, `2` an isolated danger in safe water, `3` an isolated danger in unsafe water. |
| `danger_lo` | number | The depth of the danger in meters: its sounding, or the depth that the converter derives for it. |
| `danger_hi` | number | The depth of the water around the danger in meters. It is absent when the chart does not give it. The rules then take the water as safe. |
| `danger_deep` | int | `1` for a danger below the safety depth, `0` for each other danger. It is present only when the two have different marks. |

A renderer must select the marks with the safety contour S and the safety depth D of the mariner, and draw no others:

- When `danger_lo` is more than S, the result is 1.
- Otherwise, when `danger_hi` is S or more, or is absent, the result is 2.
- Otherwise the result is 3 when the mariner shows the isolated dangers in unsafe water and `danger_hi` is 0 or more, and it is 1 when not.
- A mark with `danger_deep` shows only when `danger_deep` is 1 and `danger_lo` is more than D, or when `danger_deep` is 0 and `danger_lo` is D or less.

A tile of a version before `tile57/4` has no field `danger`. Its dangers are those of a safety contour of 30 m, and nothing in the tile tells which of them are isolated dangers for another contour. The renderers and the style of tile57 then show each danger that is not known to be deeper than the safety contour in the category Base, at each scale. Bake the chart again to get the correct symbols.

## The layers

### areas

Filled polygons, such as depth areas and land.

| Field | Type | Description |
| --- | --- | --- |
| `color_token` | string | The name of the fill color. For a feature with `drval1`, [the settings of the mariner give the color](#the-color-of-the-water). |
| `drval1`, `drval2` | number | The minimum and the maximum depth of a depth area (DEPARE, DRGARE) in meters, as 32-bit floats. When the chart gives no minimum, `drval1` is -1. A DEPARE with no depth at all has neither. When the chart gives no maximum, as for a dredged area, `drval2` is `drval1` + 0.01. A renderer rounds a contour of the mariner to a 32-bit float before it compares the two. |
| `oscl` | int | The display scale from which the chart is overscale: half of the denominator of its compilation scale. It is present when the chart can show finer than its compilation scale. The pattern `OVERSC01` shows from this scale on. |

### area_patterns

Polygons with a repeated pattern in place of a flat color.

| Field | Type | Description |
| --- | --- | --- |
| `pattern_name` | string | The name of the fill pattern. |
| `oscl` | int | The overscale denominator, as in `areas`. |

### lines

Lines that are solid or have a simple dash, such as depth contours and the coastline. This layer also has the figures of the lights.

| Field | Type | Description |
| --- | --- | --- |
| `color_token` | string | The name of the stroke color. |
| `width_px` | number | The width of the stroke in pixels. |
| `dash` | string | `solid`, `dashed` (3.6 mm of each 5.4 mm), `dotted` (0.6 mm of each 1.8 mm), or `long_dashed` (6 mm of each 8 mm). |
| `valdco` | number | The value of a DEPCNT contour, with the drying line at 0 m, for the labels at the center of the line. |
| `figure` | int | `1` on a ring, an arc, or a leg of a light that has a size on the screen. Its line has the right size only where the tile is 512 pixels wide. A renderer that draws the layer `light_figures` must leave the line out. |

### lines-ls-NAME

Lines with a complex line style of the S-101 catalogue, such as `lines-ls-CBLARE51` for the area of a cable. Each style has a layer of its own. The style has its strokes and its symbols in `linestyles.json`, with the period of the pattern.

A renderer must read each layer with a name that starts with `lines-ls-`. Without them, a chart has no limits of cables, pipelines, anchorages, and restricted areas.

| Field | Type | Description |
| --- | --- | --- |
| `ls_style` | string | The name of the complex line style, the same as in the name of the layer. |
| `ls_arc0` | number | The length of the line before the start of this part, in units of the tile. The pattern goes on from there, so that it has no jump at the edge of a tile. |
| `color_token` | string | The name of the stroke color. |
| `width_px` | number | The width of the stroke in pixels. |

### safety_contour

The edges of depth areas that are the safety contour for some value of the mariner (S-101 rule DEPARE03). A renderer must test each line against the safety contour S of the mariner, and draw only the lines that match:

- `valdco` is S, or
- `safety_lo` is less than S, and `safety_hi` is S or more.

An edge that two areas share is in the layer one time.

| Field | Type | Description |
| --- | --- | --- |
| `color_token` | string | The name of the stroke color, `DEPSC`. |
| `width_px` | number | The width of the stroke in pixels. |
| `dash` | string | `dashed` when the position of the edge is approximate, and `solid` for each other edge. |
| `safety_lo` | number | The `DRVAL1` of the shallow side in meters. It is absent when land is on that side: each depth is more than land. |
| `safety_hi` | number | The `DRVAL1` of the deep side in meters. |
| `valdco` | number | The value of the depth contour on the edge. It is present only when a contour is on the edge. |

### point_symbols

One symbol at a point, such as a buoy or a beacon. The label of a depth contour is in this layer too: the value of the contour in digit glyphs.

| Field | Type | Description |
| --- | --- | --- |
| `symbol_name` | string | The name of the symbol. The label of a contour has the names of its digit glyphs here, with a comma between two, in meters. |
| `rotation_deg` | number | The rotation in degrees. The label of a contour has none. |
| `rot_north` | int | `1` when the rotation is from true north, so that the symbol turns with the chart. Without it, the rotation is from the top of the screen. |
| `scale` | number | The size of the symbol in pixels for each 0.01 mm of the catalogue. The normal size is 0.0378, which is a pixel of 1/96 inch. |
| `danger_depth`, `sym_deep` | number, string | The sounding of a danger, and its symbol for deep water. A renderer must draw `sym_deep` when `danger_depth` is more than the safety depth, and `symbol_name` when not. |
| `safcon`, `safcon_ft` | string | The digit glyphs of the label of a contour, in meters and in feet. |
| `valdco` | number | The value of the contour of the label in meters. |

### soundings

Depth soundings, as strings of digit glyphs (the digits of SNDFRM). A string has the names of the symbols of one number, with a comma between two: `SOUNDG11,SOUNDG04` is 14.

| Field | Type | Description |
| --- | --- | --- |
| `sym_s`, `sym_g` | string | The bold and the faint digit glyph strings, in meters. A renderer must draw `sym_s` when `depth` is the safety depth or less, and `sym_g` when it is more. |
| `sym_s_ft`, `sym_g_ft` | string | The same glyph strings, in feet. The comparison stays in meters. |
| `depth` | number | The depth of the sounding in meters. |
| `scale` | number | The size of the digits, as in `point_symbols`. |

### text

Text labels. The name usually comes from `OBJNAM` through the attribute `featureName`. A feature with names in more languages also gets a field `text_LANG` for each language.

| Field | Type | Description |
| --- | --- | --- |
| `text` | string | The text of the label. |
| `text_LANG` | string | The same label in one language of the chart, with the ISO 639-2 code as LANG. An S-57 national name (`NOBJNM`) has the key `text_und`, because S-57 records no language for it. A client selects the field from the language of the mariner, with no new bake. |
| `text_official` | string | The label as the S-101 rule writes it: `by Six` for the name `Six` of a buoy, `bn` for a beacon, and `S` for `sand`. It is present only when it is not equal to `text`. `text_official_LANG` is the same for `text_LANG`. |
| `text_ft` | string | The label of a depth in feet. It is present only on a label that starts with a depth, such as the one of a dredged area. `text` has the meters. |
| `drval1` | number | The depth of such a label in meters. |
| `font_size_px` | number | The font size in pixels. |
| `font_weight`, `font_slant` | string | `bold`, and `italic`. Absent is a regular, upright font. |
| `color_token` | string | The name of the text color. |
| `halo_color_token` | string | The name of the halo color. Empty is no halo. |
| `halo_width` | number | The width of the halo in pixels. `0` is no halo. |
| `halign`, `valign` | string | The side of the text that is at the point: `left`, `center`, or `right`, and `top`, `middle`, or `bottom`. A text with `left` starts at the point and goes to the right. |
| `loff` | string | The offset `"ux,uy"` from the anchor, in heights of the text, to the right and down. It is present only when it is not zero. |
| `tgrp` | int | The S-52 text viewing group. |

### pick_areas

The outline of an area that the chart does not fill, such as an area with only a note or a limit. A tap anywhere in the area then finds the object. A renderer must not draw this layer. It has no fields of its own.

### light_figures

The figures of a light with a size on the screen: the ring of a major light, the arcs of the sectors, and the short legs. Each one is a point at the light. A renderer draws it around that point at its size in millimeters, times the size of the symbols, and so it does not grow with the zoom. The angles are from true north and clockwise, and the figure turns with the chart. A leg with a length on the ground is only in `lines`.

The point can be outside the tile, up to one tile away: a view then has the arc of a light that is just past its edge. A view of several tiles gets such a figure more than one time.

The generated style does not read this layer. It draws the lines with `figure` of the layer `lines`.

| Field | Type | Description |
| --- | --- | --- |
| `color_token` | string | The name of the stroke color. |
| `width_mm` | number | The width of the stroke in millimeters. |
| `dash` | string | `solid` or `dashed`. |
| `radius_mm`, `start_deg`, `sweep_deg` | number | An arc: its radius, the bearing of its start, and its sweep. A sweep of `0` is a full ring. |
| `bearing_deg`, `length_mm` | number | A leg: its bearing in degrees and its length. The bearing can be more than 360: 605 is 245. |
