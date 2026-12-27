# Scales and zoom levels

A paper chart has one scale. A digital chart has a compilation scale, and a display can show it at other scales. This page tells how tile57 maps the scale of a chart to the zoom levels of a web map.

## The compilation scale

Each chart has a compilation scale: the field `CSCL` of S-57, the denominator N of 1:N. The sample chart `US5MD1MC` has a scale of 1:12,000. The producer compiled its data for a display at that scale.

## Zoom levels

A web map uses the zoom levels of Web Mercator. At zoom Z, the world is 2^Z × 2^Z tiles. Each step of zoom halves the ground size of a pixel. The renderers of tile57 accept a fractional zoom for a view (`--view LON,LAT,ZOOM`) and a whole zoom for a tile (`Z X Y`).

| Zoom 13 | Zoom 15 |
|---|---|
| ![The sample chart at zoom 13](../img/gen/annapolis-z13.png) | ![The sample chart at zoom 15](../img/gen/annapolis-day.png) |

## Bands

The engine puts each chart in a navigational band from its compilation scale. Each band has a range of zooms (`src/tiles/band.zig`):

| Band | Compilation scale (1:N) | Zooms |
| --- | --- | --- |
| Berthing | N ≤ 8,000 | 16 to 18 |
| Harbor | 8,000 < N ≤ 32,000 | 13 to 16 |
| Approach | 32,000 < N ≤ 130,000 | 11 to 13 |
| Coastal | 130,000 < N ≤ 500,000 | 9 to 11 |
| General | 500,000 < N ≤ 2,300,000 | 7 to 9 |
| Overview | N > 2,300,000 | 0 to 7 |

The sample chart is in the harbor band, with the zooms 13 to 16. Its archive also has the coarser zooms down to 0, so that the chart shows when a client zooms out:

```console
$ tile57 inspect out/US5MD1MC/US5MD1MC.pmtiles
out/US5MD1MC/US5MD1MC.pmtiles
  zoom 0..16  addressed=420 entries=413 contents=406  tile_comp=gzip internal=none
```

## Overzoom and overscale

A client can zoom in past the last zoom of a bake. A vector tile scales with no loss, so the client magnifies the last level. Where no finer chart has data, the bake adds one zoom past the band of a chart, up to zoom 15 (`FILLUP_DZ` and `FILLUP_CEIL` in `src/tiles/band.zig`). This fills the gap between a coarse chart and the next finer chart.

A display at a larger scale than the compilation scale of a chart is overscale. S-52 clause 10.1.10 asks for an indication. The bake writes the coverage of each chart as an `OVERSC01` pattern of vertical lines, with the field `oscl`. The style shows it when the display is finer than 1:`oscl`. The mariner setting `show_overscale` turns it on and off.

## SCAMIN

A feature can have the S-57 attribute SCAMIN: the smallest display scale for the feature. The tiles keep it in the field `scamin`. The renderers and the style hide the feature when the display is coarser than 1:`scamin`. The scale of the display is the one at the latitude of the view (S-52 PresLib 10.4.2): the same zoom shows an object at a finer scale in the north than at the equator. On the sample chart, the buoy `Lake Ogleton Buoy 7` has `SCAMIN = 29999`: it shows at 1:29,999 and finer.

`tile57_chart_scamin` gives the SCAMIN values of an archive. `tile57_style_build` uses them to make one style layer for each value. The mariner setting `ignore_scamin` shows each feature that the tiles have. Far below the scale of a chart the tiles do not have each one: see [the `far-` layers](../tile-schema.md).

Below the band of its chart, a tile has the hidden features in layers of their own. The name of such a layer starts with `far-`, for example `far-soundings` ([Tile schema](../tile-schema.md#the-layers-of-hidden-objects)). A display with the scale minimum on does not read them, so they cost it no time.

The SCAMIN in a tile is the one of the producer. An object with no SCAMIN has no limit, also a sounding or a light.

An isolated danger in safe water shows at each scale. The S-101 rules remove its SCAMIN, so the tiles have no `scamin` for it.

## Which chart shows

Two charts can cover the same ground. The scale of the display chooses between them:

1. Each chart has a smallest scale. An S-101 chart carries this number, and an S-57 chart does not. So tile57 takes it from the table of S-101 (Data Classification and Encoding Guide 2.0.0, 3.5.1): it is the row after the scale of the chart. A scale that the table lacks counts as the next smaller number, so 1:20,000 counts as 1:12,000.
2. From its smallest scale on, a chart shows. Where two such charts lie over each other, the finer one shows.
3. In a gap between the scales of two charts, the wider chart stays, larger than its own scale, until the finer one begins (S-98 edition 3.0.0, E-1.3).
4. Where no wider chart covers the ground, a chart shows at each smaller scale.

In a gap the wide chart can show deep water where the finer chart has a shoal. `tile57_compose_way` always reads the finest chart, so it finds the shoal.

| Scale of the chart (1:N) | Smallest scale | Scale of the chart (1:N) | Smallest scale |
| --- | --- | --- | --- |
| 1,000 | 2,000 | 45,000 | 90,000 |
| 2,000 | 3,000 | 90,000 | 180,000 |
| 3,000 | 4,000 | 180,000 | 350,000 |
| 4,000 | 8,000 | 350,000 | 700,000 |
| 8,000 | 12,000 | 700,000 | 1,500,000 |
| 12,000 | 22,000 | 1,500,000 | 3,500,000 |
| 22,000 | 45,000 | 3,500,000 | 10,000,000 |

The change is at the scale of the display, at the latitude of the middle of the view. It is not at a whole zoom. An object with a SCAMIN of its own can go at the change, when the finer chart orders it.

A tile alone does not know the scale of the display. So a map that draws tiles by itself asks `tile57_compose_step` for the step of its view, and takes its tiles from `tile57_compose_tile_at_step`. There are 16 steps, one for each part between two scales of the table. `tile57_compose_tile`, `tile57 serve`, and a web map have no step. There the change is at the first zoom whose tiles begin at the scale or at a larger one, for the middle latitude of the library.

## The scale of a view

A view of the library takes the tiles that a web map takes at the same scale: the tiles of zoom Z − 1 from zoom Z on.

`tile57_compose_max_zoom_at` gives the deepest zoom with data at a point. A chartplotter can use it to stop the zoom of the camera. The scale of a view at zoom Z and latitude φ is 591,845,119 × cos φ / 2^Z, for a pixel of 0.2645 mm. The limits of the objects use the same pixel, so a chartplotter that shows this number shows each object at its SCAMIN.
