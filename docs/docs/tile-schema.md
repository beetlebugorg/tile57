# Tile schema

The vector tiles of tile57 have a fixed set of layers and fields. The generated MapLibre style uses this schema, so the names are a contract. To rename a layer or a field, change the style generator (`src/style/maplibre.zig`) to match, and increase the version of the schema.

The version of the schema is `tile57/4`. The tiles and the portrayal assets come from the same S-101 catalogue, and both have this `schema_version`. A renderer can refuse a schema that it does not read. A change of a layer name or a field key increases the version.

Each tile has an extent of 4096 and a buffer of 64.

> [!NOTE]
> A tile has the same schema when it comes from a baked PMTiles archive and when the engine makes it live from a raw S-57 chart. The live path (`src/scene/`) writes the layers `areas`, `area_patterns`, `lines`, `safety_contour`, `point_symbols`, `soundings`, `text`, and `light_figures`. A feature with SCAMIN (attribute 133) keeps it in the field `scamin`. Each feature has a `display_priority` for the S-52 order of fills. A DEPCNT line has `valdco`, the value of the contour, for the labels at the center of the line. This includes the drying line at 0 m. The same schema encodes as MLT or as MVT ([Architecture](architecture.md)).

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

Each feature has these fields, in each layer. The style and the pick report read them.

| Field | Type | Description |
| --- | --- | --- |
| `class` | string | The acronym of the S-57 object class. |
| `cell` | string | The stem of the source chart. |
| `s57` | string | The full S-57 attribute set of the feature, as a JSON object, for the pick report. |
| `display_priority` | int | The S-52 draw priority: the order of fills and strokes. Each item has the priority of its own drawing instruction, and so the items of one chart feature can have different values. |
| `cat` | int | The display category: base, standard, or other. |
| `band` | int | The rank of the navigational band. |
| `scamin` | int | The SCAMIN denominator N of 1:N. Only a feature with a SCAMIN has it. An isolated danger in safe water has none. |
| `object` | int | The index of the object in its chart. Only the signs, numbers, and texts at the middle of an area or a line have it, so that the compositor can move those of one object. |
| `fit_scale`, `fit_scale_turned` | int | The N of 1:N from which a sign beside the middle of its area lies in the area (S-52 PresLib 8.5.1): with north up, and in a view with any turn. A renderer hides the sign at a smaller scale. For signs of two times the normal size, use N/2. Only a point symbol of an area has them. |

The engine writes the gate fields `bnd`, `pts`, `plane`, `vg`, `vg2`, and the `date_*` keys only on the features that use them. `vg` is the viewing group of the feature. A symbol with a second viewing group has it in `vg2`: a topmark has 27050 there, a mark of low accuracy has 90011, and a mark of dates has 90022. A renderer must draw such a symbol only when both groups are on. The fields of each layer follow.

A zone of bathymetric data quality (`M_QUAL`) with a depth range also has `zone_lo` and `zone_hi`, the `DRVAL1` and the `DRVAL2` of the zone in meters. A renderer must draw the zone only when the safety contour of the mariner, rounded up to 0.1 m, is from `zone_lo` to `zone_hi`. A side with no limit has no field.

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

The fields of each layer follow.

## The layers

### areas

Filled polygons, such as depth areas and land.

| Field | Type | Description |
| --- | --- | --- |
| `color_token` | string | The name of the fill color. |
| `drval1`, `drval2` | number | The minimum and the maximum depth of a depth area (DEPARE, DRGARE) in meters, as 32-bit floats. When the chart gives no minimum, `drval1` is -1. A DEPARE with no depth at all has neither. When the chart gives no maximum, as for a dredged area, `drval2` is `drval1` + 0.01. A renderer rounds a contour of the mariner to a 32-bit float before it compares the two. |
| `oscl` | int | The display scale from which the chart is overscale: half of the denominator of its compilation scale. It is present when the chart can show finer than its compilation scale. The pattern `OVERSC01` shows from this scale on. |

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
| `figure` | int | `1` on a ring, an arc, or a leg of a light that has a size on the screen. Its line has the right size only where the tile is 512 pixels wide. A renderer that draws the layer `light_figures` must leave the line out. |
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
| `danger_depth`, `sym_deep` | number, string | The sounding of a danger, and the symbol for a sounding below the safety depth. The style uses them to select DANGER01 or DANGER02. |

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
| `text_official` | string | The label as the S-101 rule writes it: `by Six` for the name `Six` of a buoy, `bn` for a beacon, and `S` for `sand`. It is present only when it is not equal to `text`. `text_official_LANG` is the same for `text_LANG`. |
| `font_size_px` | number | The font size in pixels. |
| `color_token` | string | The name of the text color. |
| `halo_color_token` | string | The name of the halo color. Empty is no halo. |
| `halo_width` | number | The width of the halo in pixels. `0` is no halo. |
| `halign`, `valign` | string | The horizontal and the vertical alignment. |
| `loff` | string | The offset `"ux,uy"` from the anchor in pixels. It is present only when it is not zero. |
| `tgrp` | int | The S-52 text viewing group. |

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
| `bearing_deg`, `length_mm` | number | A leg: its bearing and its length. |
