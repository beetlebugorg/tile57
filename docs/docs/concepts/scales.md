# Scales and zoom levels

A paper chart has one scale, and you cannot stretch it. On a screen, two fingers make a chart as large as you want, and it looks sharp at each size. That is a danger: a rock does not get closer to its true place when you draw it larger. This page tells you how tile57 keeps the scale of a chart, when it shows which chart, and how it warns when a chart is stretched too far.

## Each chart was made for one scale

The office that makes a chart decides how exact it is, and writes that into the file. This is the compilation scale, the field `CSCL` of S-57. The sample chart of the harbor of Annapolis, `US5MD1MC`, has 1:12,000: one centimeter on the screen is 120 meters on the water.

`tile57 cells` tells you the scale of your own chart:

```console
$ tile57 cells US5MD1MC.000
[{"name":"US5MD1MC","scale":12000,"edition":"4","update":"0","issueDate":"20240327","agency":550,"bbox":[-76.5,38.925,-76.425,39]}]
```

## A map thinks in zoom levels

A web map has no scale. It has zoom levels: at zoom 0 the world is one tile, and with each step the tiles are half as large on the ground. So zoom 15 shows a quarter of the width that zoom 13 shows:

| Zoom 13 | Zoom 15 |
|---|---|
| ![The sample chart at zoom 13](../img/gen/annapolis-z13.png) | ![The sample chart at zoom 15](../img/gen/annapolis-day.png) |

Both pictures have the same center. The gray around the left one is where the sample chart ends.

The zoom and the latitude give you the scale. tile57 counts with pixels of 0.2645 mm, as a screen with 96 pixels to the inch has them. This is zoom 15 at Annapolis:

```text
591,845,000 / 2^15 × cos(38.97°) = 14,040      so the scale is 1:14,040
```

> [!NOTE]
> The zoom of `--view` counts with tiles of 256 pixels. MapLibre draws the same tiles with 512 pixels, two times as large. So the same picture has a zoom there that is one less: `--view` 15 is zoom 14 in MapLibre.

## Which chart you see at which zoom

A chart of the whole coast is useless in a harbor, and a harbor chart is a dot on the coast. So tile57 puts each chart into one of six bands by its scale, and each band has its zooms. They are the zooms of the tiles: `--view` 13 and zoom 13 in MapLibre both draw the tiles of zoom 13.

| Band | Compilation scale (1:N) | Zooms |
| --- | --- | --- |
| Berthing | N ≤ 8,000 | 16 to 18 |
| Harbor | 8,000 < N ≤ 32,000 | 13 to 16 |
| Approach | 32,000 < N ≤ 130,000 | 11 to 13 |
| Coastal | 130,000 < N ≤ 500,000 | 9 to 11 |
| General | 500,000 < N ≤ 2,300,000 | 7 to 9 |
| Overview | N > 2,300,000 | 0 to 7 |

The sample chart is in the harbor band, with the zooms 13 to 16. A bake also writes the smaller zooms, down to 0. So your chart does not disappear when you zoom out and have no chart of the coast. After the bake of [Getting started](../getting-started.md), look at the zooms of your own:

```console
$ tile57 inspect out/US5MD1MC/US5MD1MC.pmtiles
out/US5MD1MC/US5MD1MC.pmtiles
  zoom 0..16  addressed=440 entries=433 contents=426  tile_comp=gzip internal=none
```

Where no finer chart has data, a bake adds one zoom at the other end too, up to zoom 15. This closes the gap between a coarse chart and the next finer one. The numbers are in `src/tiles/band.zig`.

## The warning for a chart that is stretched too far

You can zoom in past the last tiles of a chart. The lines stay sharp, and nothing in the picture tells you that the chart was never this exact. It is worst where a harbor chart ends and a coast chart goes on beside it: both look the same, and only one of them is good enough for the harbor.

S-52, the standard for how a chart looks, asks for vertical lines on the stretched part. tile57 draws them when two things are true:

- The chart is shown at two times its scale or more. A chart of 1:45,000 gets the lines from 1:22,500 on.
- A finer chart is so near that a screen of 4,000 pixels can show both.

A chart with no finer one beside it gets no lines, as S-52 asks for a number there, such as "x 2.5". A tile cannot show that number, so your app does. `tile57_compose_max_zoom_at` gives you the deepest zoom with data at a point, to count from or to stop the zoom there.

The lines are the pattern `OVERSC01` in the tiles, with the limit in the field `oscl`. The field `show_overscale` of [`tile57_mariner`](../api/style.md) turns them off.

## Why a small buoy is gone when you zoom out

With each buoy on it, a chart of the whole bay would be one red and green spot. So the office gives many things a smallest scale, the attribute SCAMIN. The buoy `Lake Ogleton Buoy 7` of the sample chart has `SCAMIN = 29999`: it does not need to show when the chart is smaller than 1:29,999.

In a bake it goes later than that. A harbor chart takes over from the coast chart at zoom 13, and its buoys show from that zoom on, whatever their SCAMIN is. Without this rule, the buoys of the coast chart would go at zoom 13, and the ones of the harbor chart would come later, with a stretch of empty water between.

An isolated danger in safe water shows at each scale. It has no field `scamin` in the tiles.

To see everything at each scale, turn on the field `ignore_scamin` of `tile57_mariner`. In a style for MapLibre, `tile57_style_build` makes one layer for each value of SCAMIN, and `tile57_chart_scamin` gives you the values of an archive.
