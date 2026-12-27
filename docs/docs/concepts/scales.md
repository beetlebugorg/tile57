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

tile57 adds two limits that S-52 does not have ([Known limitations](../limitations.md#gaps-of-the-display-and-the-style)).

An isolated danger in safe water shows at each scale. The S-101 rules remove its SCAMIN, so the tiles have no `scamin` for it.

## The scale of a view

A view of the library takes the tiles that a web map takes at the same scale: the tiles of zoom Z − 1 from zoom Z on. The SCAMIN values of a bake count on this. Where a finer chart takes the ground from a coarser one, its own objects show from 0.625 of a zoom before that scale on. A map that rounds its zoom can take the tiles that early, and so no gap opens between the two charts.

`tile57_compose_max_zoom_at` gives the deepest zoom with data at a point. A chartplotter can use it to stop the zoom of the camera. The scale of a view at zoom Z and latitude φ is 591,845,119 × cos φ / 2^Z, for a pixel of 0.2645 mm. The limits of the objects use the same pixel, so a chartplotter that shows this number shows each object at its SCAMIN.
