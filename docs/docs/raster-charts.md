# Raster charts

![An ENC drawn over a satellite raster chart at the Golden Gate](img/raster-over-chart.webp)

Some things that a sailor wants to see are not in an ENC. A satellite image shows the color of a sandbar that moved last winter, or the real shape of a marina. Many people also like the old paper charts, which NOAA published as scans (raster navigational charts, RNC).

Both are *raster charts*: charts of pictures. tile57 reads them, and draws an ENC over them. A picture cannot answer a question, so a raster chart has no features to query and no warning for a danger. Do not use one in place of an ENC.

The picture above shows an ENC over a satellite raster chart. Where the raster chart has coverage, the ENC does not draw its depth and land fills. It keeps the data that a picture cannot show: the depth contours, the traffic separation, the buoys, the lights, the soundings, and the labels ([Chart over picture](#chart-over-picture)).

tile57 reads two kinds of files:

- MBTiles: a file of map tiles, such as satellite images.
- BSB/KAP: one scanned chart sheet, with its position and its scale.

`tile57_raster_chart` is a peer of `tile57_chart`, not a kind of it. It gives tiles and nothing else. It has no features, so it has no portrayal, no pick, and no view.

## Read a raster chart

```c
tile57_raster_chart *rc;
tile57_error err;
if (tile57_raster_chart_open("EU-SI-Full.ArcGIS.mbtiles", &rc, &err) != TILE57_OK)
    return report(err.message);

tile57_raster_chart_info info;
tile57_raster_chart_get_info(rc, &info);   /* zoom range, encoding, bounds */

uint8_t *png;
size_t len;
tile57_raster_chart_tile(rc, 15, 17631, 11711, &png, &len, &err);
if (png) {                                 /* NULL is a usual result: see below */
    draw(png, len);
    tile57_free(png);
}

tile57_raster_chart_close(rc);
```

The file opens in place. tile57 imports and copies nothing. SQLite reads the file with `PRAGMA mmap_size` and no write access. The kernel reads the pages of the chart when they are necessary, so a file of 500 MB does not go into memory.

## The corrections of the reader

SQLite gives the rows. The reader corrects four more things:

- **The y axis.** The rows of MBTiles count from the south (TMS). tile57 and its callers count from the north (XYZ). The reader inverts the row. With no inversion, each tile is upside down.
- **The file name.** The reader ignores it. The two community charts that we measured both declare `minzoom 9, maxzoom 17`, and have `Z10-Z18` in their names. Do not use the name.
- **Missing metadata.** If the file gives no zoom range or no bounds, the reader calculates them from the tile index. `zooms_declared` and `bounds_declared` tell the source of each value.
- **The tile size.** No field records it. The reader reads it from the header of a picture. A set of 512 px tiles drawn as 256 px is wrong by a factor of two.

## A missing tile is a usual result

`tile57_raster_chart_tile` gives NULL with `TILE57_OK` where the chart has no tile. This is not a failure. These tile pyramids follow a coastline: at the deepest zoom, about one third of the ground in their bounds has a tile. Draw the vector chart alone there.

## Scale and the quilt

`info.scale` is the denominator of the compilation scale, or 0.

The scale decides whether a raster chart can quilt. A baked RNC gives a scale and a border polygon. It composes through the ownership partition by scale band and edition date, as a vector chart does. A community MBTiles gives neither. Its scale is 0, it owns no ground, and the compositor skips it. The compositor applies the same rule to a vector chart with no coverage.

## Chart over picture

The area fills of a vector chart are opaque. They hide a raster chart below them. The sample chart shows the difference:

| Usual | Over a picture |
|---|---|
| ![The sample chart with its fills](img/gen/annapolis-day.png) | ![The sample chart with no fills of land and water, on a transparent background](img/gen/annapolis-over-image.png) |

`mariner.chart_over_image` removes the fills of `DEPARE`, `DRGARE`, `UNSARE`, and `LNDARE`. These stay: each depth contour, with the emphasis of the safety contour, each point symbol, the lights and their sectors, the soundings, the text, and each boundary that draws as a line or a pattern. On the command line, the option is `--over-image`:

```sh
tile57 png out --over-image --view -76.4767,38.9763,15 --size 1024x768 -o chart.png
```

The mode removes the color bands that show which water is safe. Then only the safety contour shows that data. Tell the mariner that the mode is on.

The mode also applies the DisplayPlane precedence of S-52 clause 10.3.4.2. The clause applies when an image is below the chart. `radar_overlay` keeps its own meaning. Both meet the same condition.

`tile57_mariner_image_dim` gives the dim factor of the color scheme. A daylight photograph at full brightness removes the dark adaptation that the dusk and night schemes protect.

> [!NOTE]
> A GPU host can do this for each pixel. `tile57_gpu_scene` gives each range a `depth` in (0,1) from its paint order: range *i* of *N* gets `(N-i)/(N+1)`, so a later range is nearer. The opaque area fills paint first, so they are the farthest ranges of the scene.
>
> A host can draw the tiles of the raster chart into the depth buffer at a `depth` between the last opaque area range and the next range, with depth write on. The fills then fail the depth test where a tile covers them, and pass at all other points. The vector chart keeps its shading outside the coverage of the raster chart and around each hole in it, with no new build and no switch for the full scene.
>
> `mariner.chart_over_image` is for the outputs with no depth buffer: `_png`, `_pdf`, and `_canvas`.

## Inspect a raster chart

```sh
tile57 raster info CHART.mbtiles
```

The command prints what the chart declares, beside what its name says. This is the output for one community chart:

```text
  zoom         9..17
  encoding     jpeg
  tile size    256 px
  row origin   tms
  tiles        5114
  bounds       13.359375,45.089036,14.062500,46.073231
  scale        none declared (owns no ground; cannot quilt)

  the NAME claims zoom 10..18. The file says 9..17. Believe the file.
```

## BSB/KAP

`raster.bsb` reads a BSB/KAP sheet: the header, the palette, the run-length raster, and the georeferencing.

Calculate the georeferencing with `fitRefs`, from the `REF` control points of the sheet. Do not use the published `PWY` polynomial for latitude. On the North Pacific sheet at 1:10,000,000, that polynomial misses its own control points by 0.069°, about 7 km. A fit of low order in pixel space cannot follow Mercator across 56° of latitude.

- The fit is ellipsoidal. NOAA sheets use NAD83 and GRS80. The spherical form gives 37 times the residual.
- The fit is bivariate: both pixel axes go into both outputs. NOAA publishes skewed plotting sheets, such as `KNP/SK=31.1461111` on Newport to Bermuda. A fit of x to longitude and of y to latitude misses that sheet by 0.9°.

`Header.dtm_lat` and `dtm_lon` give the datum shift in arc seconds, and `KNP/GD` gives the datum. Apply the shift. Older sheets use NAD27, which is about 40 m from WGS84 on the US east coast. With no shift, the sheet looks like a chart error against a GPS position.

## Bake a sheet

```sh
tile57 bake CHART.KAP -o DIR
tile57 bake BSB_ROOT -o DIR
```

The bake writes the same structure as the ENC bake: one archive for each sheet at `DIR/STEM/STEM.pmtiles`, and the ownership partition at `DIR/partition.tpart`. The tiles are PNG, not MLT. The metadata has the coverage, the compilation scale, and the edition date of the sheet. A baked sheet opens with `tile57_raster_chart_open`, as any other raster chart does.

Each sheet gives three facts that a community MBTiles does not have:

| Source | Fact |
|---|---|
| `PLY` | The border polygon. It has the role of M_COVR. |
| `KNP/SC` | The compilation scale. It puts the sheet in a band. |
| `CED` | The edition date and the revision. They decide between two sheets of the same scale. |

The border cuts off the paper margin. Two sheets of the same area meet at their neat lines, and neither prints over the margin of the other.

The zooms go from z0 to the zoom whose ground resolution matches the pixel of the sheet. An ocean sheet at 1:10,000,000 goes to z7, and a plotting sheet at 1:1,058,400 goes to z10. A deeper bake adds no data that the survey has, so a host that needs a closer view magnifies the top level.

The bake refuses a sheet whose fit cannot reproduce its own control points, and prints the sheet and the reason. The tolerance is in source pixels, so it has the same meaning on a harbor plan and on an ocean sheet.

## Quilt the sheets

```c
tile57_compose *c;
tile57_compose_rasters(charts, n, &c, &err);

uint8_t *png;
size_t len;
bool owned;
tile57_compose_tile(c, 12, 654, 1583, &png, &len, &owned, &err);
```

Ownership resolves as it does for vector charts: the same bands of compilation scale, the same date rule, and the same partition. The compositor skips the sheets that declare no scale or have no coverage, as `tile57_compose_open` does.

A raster compositor gives `tile57_compose_tile`. It returns `TILE57_ERR_UNSUPPORTED` from `_png`, `_pdf`, `_canvas`, `_surface`, `_labels`, `_query`, and `_gpu_scene`, because a chart of pictures has no portrayal.

One compositor holds one kind of chart. A composition of raster charts stacks pictures, and a composition of vector charts clips geometry. The two paths share the ownership partition and nothing more. `tile57_compose_open` gives `TILE57_ERR_UNSUPPORTED` for an archive of pictures. A host that shows an RNC quilt under a vector quilt opens two compositors: the mariner gets two layers, not one mixed chart.
