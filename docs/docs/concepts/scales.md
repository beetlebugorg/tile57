# Scales and zoom levels

The same harbor is on several charts. A ship on the ocean needs a chart of the full coast, with few details. In the harbor, it needs each buoy and each pier. An office draws a chart for each of these uses, and selects its content for that use.

A web map has one continuous zoom. This page tells how tile57 puts charts of different scales on it.

## The compilation scale

The scale 1:12,000 means that 1 cm on the display is 12,000 cm, or 120 m, on the ground. A large N is a small-scale chart: it covers much ground with few details. These docs say *finer* for a smaller N, and *coarser* for a larger N.

An electronic chart can show at each scale, but its producer made it for one: the compilation scale. The sample chart `US5MD1MC` has 1:12,000. More zoom makes the picture larger. It does not add a rock that the survey left out.

## Zoom levels

A web map uses the zoom levels of Web Mercator. At zoom Z, the world is 2^Z × 2^Z square tiles. One step of zoom shows the ground at two times the size.

The renderers of tile57 draw a tile at 256 pixels. The scale of a view at zoom Z and latitude φ is then about 1:N, where N is 559,082,264 × cos φ / 2^Z, for a display with pixels of 0.28 mm. At Annapolis (39° N), this gives:

| Zoom | Scale | Use |
|---|---|---|
| 11 | 1:212,000 | The bay |
| 13 | 1:53,000 | The approach to the harbor |
| 15 | 1:13,000 | The harbor: near the scale of the sample chart |

| Zoom 13 | Zoom 15 |
|---|---|
| ![The sample chart at zoom 13](../img/gen/annapolis-z13.png) | ![The sample chart at zoom 15](../img/gen/annapolis-day.png) |

A view can have a zoom between two levels, such as 13.5 (`--view LON,LAT,ZOOM`). A tile has a whole zoom (`Z X Y`).

## Bands

A chart is useful only near its own scale. tile57 puts each chart in a band from its compilation scale, and a band has a range of zooms:

| Band | Compilation scale (1:N) | Zooms |
| --- | --- | --- |
| Berthing | N ≤ 8,000 | 16 to 18 |
| Harbor | 8,000 < N ≤ 32,000 | 13 to 16 |
| Approach | 32,000 < N ≤ 130,000 | 11 to 13 |
| Coastal | 130,000 < N ≤ 500,000 | 9 to 11 |
| General | 500,000 < N ≤ 2,300,000 | 7 to 9 |
| Overview | N > 2,300,000 | 0 to 7 |

The sample chart is in the harbor band, with the zooms 13 to 16. Its archive also has the coarser zooms down to 0. A library with a harbor chart only then still shows the coast when a user zooms out:

```console
$ tile57 inspect out/US5MD1MC/US5MD1MC.pmtiles
out/US5MD1MC/US5MD1MC.pmtiles
  zoom 0..16  addressed=420 entries=413 contents=406  tile_comp=gzip internal=none
```

Where two charts cover the same ground, the finer one draws it ([The bake and the compositor](bake.md#the-ownership-partition)).

## SCAMIN

At a coarse scale, 20 buoys on one centimeter hide each other and the water. The producer can give a feature the attribute SCAMIN, the coarsest scale at which it shows. `Lake Ogleton Buoy 7` has `SCAMIN = 29999`, so its producer wants it at 1:29,999 and finer.

| Zoom 12.9 | Zoom 13 |
|---|---|
| ![The creek with no buoys](../img/gen/lake-ogleton-z12.9.png) | ![The creek with its buoys](../img/gen/lake-ogleton-z13.png) |

The buoys show from zoom 13, which is about 1:53,000. That is coarser than SCAMIN asks. The reason is the band: from zoom 13, this chart owns its ground and no coarser chart draws there. A buoy that went away at that zoom would leave a hole, so a feature shows in the full band of its chart. The soundings are the exception and follow their own SCAMIN, because the depth areas below them stay.

The tiles keep the limit in the field `scamin`, and the renderers and the style apply it. `tile57_chart_scamin` gives the values of an archive, and `tile57_style_build` makes one style layer for each of them.

An isolated danger in safe water has no limit. It shows at each scale.

The mariner setting `ignore_scamin` turns the limits off. It does not bring back each feature: below the band of a chart, the bake leaves some features out of the tiles ([Known limitations](../limitations.md#gaps-of-the-display-and-the-style)).

## Past the deepest zoom

A vector tile scales with no loss, so a map client can magnify the last level. The result looks sharp and is not more exact. This is *overscale*: a display at a finer scale than the compilation scale.

A mariner must know about it, and S-52 clause 10.1.10 asks for an indication. tile57 draws a pattern of vertical lines, `OVERSC01`, over the ground of the chart when the display is much finer than the chart. The mariner setting `show_overscale` turns it on and off.

Where no finer chart has data, the bake adds one zoom past the band, up to zoom 15.

`tile57_compose_max_zoom_at` gives the deepest zoom with data at a point. Stop the zoom of your camera there. `tile57 png` draws an empty picture past the deepest zoom of an archive ([Known limitations](../limitations.md#faults-that-can-mislead)).
