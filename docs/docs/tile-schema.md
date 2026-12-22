# Tile schema

The vector tiles of tile57 have a fixed set of layers and fields. The generated MapLibre style uses this schema, so the names are a contract. To rename a layer or a field, change the style generator (`src/style/maplibre.zig`) to match, and increase the version of the schema.

The version of the schema is `tile57/2`. The tiles and the portrayal assets come from the same S-101 catalogue, and both have this `schema_version`. A renderer can refuse a schema that it does not read. A change of a layer name or a field key increases the version.

Each tile has an extent of 4096 and a buffer of 64.

> [!NOTE]
> A tile has the same schema when it comes from a baked PMTiles archive and when the engine makes it live from a raw S-57 chart. The live path (`src/scene/`) writes the layers `areas`, `area_patterns`, `lines`, `safety_contour`, `point_symbols`, `soundings`, and `text`. A feature with SCAMIN (attribute 133) keeps it in the field `scamin`. Each feature has a `display_priority` for the S-52 order of fills. A DEPCNT line has `valdco`, the value of the contour, for the labels at the center of the line. This includes the drying line at 0 m. The same schema encodes as MLT or as MVT ([Architecture](architecture.md)).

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

The zooms in the band of a chart keep the full resolution of the source.

## The fields of all layers

Each feature has these fields, in each layer. The style and the pick report read them.

| Field | Type | Description |
| --- | --- | --- |
| `class` | string | The acronym of the S-57 object class. |
| `cell` | string | The stem of the source chart. |
| `s57` | string | The full S-57 attribute set of the feature, as a JSON object, for the pick report. |
| `display_priority` | int | The S-52 draw priority of this drawn part: the DrawingPriority of its own instruction. The parts of one chart feature can have different values. A land area has its fill at 3 and its name at 24. |
| `cat` | int | The display category: base, standard, or other. |
| `band` | int | The rank of the navigational band. |
| `scamin` | int | The SCAMIN denominator N of 1:N. Only a feature with a SCAMIN has it. |

The engine writes the gate fields `bnd`, `pts`, `plane`, `vg`, and the `date_*` keys only on the features that use them. The fields of each layer follow.

## The layers

### areas

Filled polygons, such as depth areas and land.

| Field | Type | Description |
| --- | --- | --- |
| `color_token` | string | The name of the fill color. |
| `drval1`, `drval2` | number | The minimum and the maximum depth of a depth area (DEPARE, DRGARE). |
| `oscl` | int | The overscale denominator. It is present when the chart can show finer than its compilation scale. |

### area_patterns

Polygons with a repeated pattern in place of a flat color.

| Field | Type | Description |
| --- | --- | --- |
| `pattern_name` | string | The name of the fill pattern. |
| `oscl` | int | The overscale denominator, as in `areas`. |

### lines

Stroked lines, such as depth contours and the coastline. This layer also has the runs of symbolized lines and the legs of sector lights.

| Field | Type | Description |
| --- | --- | --- |
| `color_token` | string | The name of the stroke color. |
| `width_px` | number | The width of the stroke in pixels. |
| `dash` | string | The dash pattern. Empty is a solid line. |
| `valdco` | number | The value of a DEPCNT contour, with the drying line at 0 m, for the labels at the center of the line. |
| `ls_style` | string | The name of the complex line style of a symbolized line. |
| `ls_arc0` | number | The start bearing of the arc of a sector light leg. |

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

One symbol at a point, such as a buoy or a beacon.

| Field | Type | Description |
| --- | --- | --- |
| `symbol_name` | string | The name of the symbol. |
| `rotation_deg` | number | The rotation in degrees. |
| `rot_north` | int | `1` keeps the symbol north-up, for line-placed and point symbols. |
| `scale` | number | The scale factor. |
| `danger_depth`, `sym_deep` | number, string | The depth of an isolated danger, and the symbol for deep water. The style uses them to select DANGER01 or DANGER02. |

### soundings

Depth soundings, as strings of digit glyphs (the digits of SNDFRM).

| Field | Type | Description |
| --- | --- | --- |
| `sym_s`, `sym_g` | string | The bold and the faint digit glyph strings, in meters. |
| `sym_s_ft`, `sym_g_ft` | string | The same glyph strings, in feet. |
| `depth` | number | The depth of the sounding in meters. |

### text

Text labels. The name usually comes from `OBJNAM` through the attribute `featureName`. A feature with names in more languages also gets a field `text_LANG` for each language.

| Field | Type | Description |
| --- | --- | --- |
| `text` | string | The text of the label. |
| `text_LANG` | string | The same label in one language of the chart, with the ISO 639-2 code as LANG. An S-57 national name (`NOBJNM`) has the key `text_und`, because S-57 records no language for it. A client selects the field from the language of the mariner, with no new bake. |
| `font_size_px` | number | The font size in pixels. |
| `color_token` | string | The name of the text color. |
| `halo_color_token` | string | The name of the halo color. Empty is no halo. |
| `halo_width` | number | The width of the halo in pixels. `0` is no halo. |
| `halign`, `valign` | string | The horizontal and the vertical alignment. |
| `loff` | string | The offset `"ux,uy"` from the anchor in pixels. It is present only when it is not zero. |
| `tgrp` | int | The S-52 text viewing group. |
