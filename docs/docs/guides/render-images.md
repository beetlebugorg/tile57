# Render PNG and PDF of an area

With this guide you get a picture of any area of a chart: a PNG for the screen, and a vector PDF for print. It uses the CLI first, then the C API.

![The sample chart in the day palette](../img/gen/annapolis-day.png)

The commands use the sample chart of the repository, `bindings/go/testdata/US5MD1MC.000`. Copy it into an empty folder, and run the commands there.

## Bake the charts

A render reads a chart (`.000`), an archive (`.pmtiles`), or a folder of archives. A render of an archive is faster and uses less memory than a render of the chart ([Memory and speed](../concepts/performance.md)), so bake first:

```console
$ tile57 bake US5MD1MC.000 -o out
  [1/1] US5MD1MC
  ...
live structure -> out/
  1 per-chart directory(s) + partition.tpart (serve z 0..16)
```

## Find the area

A view has a center (longitude, latitude), a zoom, and a size in pixels. To get the bounds and the scale of a chart:

```console
$ tile57 cells US5MD1MC.000
[{"name":"US5MD1MC","scale":12000,"edition":"4","update":"0","issueDate":"20240327","agency":550,"bbox":[-76.5,38.925,-76.425,39]}]
```

The `bbox` is west, south, east, north. A view outside it gives a picture with no chart, and no error.

## Render a PNG

```console
$ tile57 png out --view -76.48,38.974,15 --size 800x600 -o day.png
  ...
day.png: 1 chart(s), 800x600 at -76.48,38.974 z15 -> 322348 bytes
```

Add options for the display settings ([Portrayal and display settings](../concepts/portrayal.md)):

```console
$ tile57 png out --view -76.48,38.974,15 --size 800x600 --palette night -o night.png
  ...
night.png: 1 chart(s), 800x600 at -76.48,38.974 z15 -> 237904 bytes
$ tile57 png out --view -76.48,38.974,15 --size 800x600 --safety 5 --feet -o feet.png
  ...
feet.png: 1 chart(s), 800x600 at -76.48,38.974 z15 -> 315485 bytes
```

![The sample chart in the night palette](../img/gen/annapolis-night.png)

To render one tile of 512 pixels, give Z X Y in place of `--view`:

```console
$ tile57 png US5MD1MC.000 14 4711 6263 --size 512 -o tile.png
wrote tile.png: tile 14/4711/6263, 512x512px, 2553 draw ops, 205112 bytes
```

![The tile 14/4711/6263 of the sample chart](../img/gen/tile-14-4711-6263.png)

## Render a PDF

```console
$ tile57 pdf out --view -76.48,38.974,15 --size 800x600 -o annapolis.pdf
  ...
annapolis.pdf: 1 chart(s), 800x600 at -76.48,38.974 z15 -> 4915369 bytes
```

The PDF is vector: the lines, the areas, and the symbols are paths, and the text is text with an embedded font. The page has one PDF point (1/72 inch) for each pixel of `--size`. For a landscape page of US Letter, use `--size 792x612`. For A4 landscape, use `--size 842x595`.

The output of this step on the sample chart: [annapolis.pdf](../img/gen/annapolis.pdf).

## Render from C

`tile57_compose_png` and `tile57_compose_pdf` take the same view arguments and a `tile57_mariner`:

```c
tile57_compose *c = NULL;
tile57_error err;
if (tile57_compose_tree("out", &c, NULL, &err) != TILE57_OK) { /* err.message */ }

tile57_mariner m;
tile57_mariner_defaults(&m);
m.scheme = TILE57_SCHEME_DUSK;
m.display_other = true;

uint8_t *pdf = NULL;
size_t len = 0;
if (tile57_compose_pdf(c, -76.48, 38.974, 15, 792, 612, &m, &pdf, &len, &err) == TILE57_OK) {
    /* write pdf[0..len) to a file */
    tile57_free(pdf);
}
tile57_compose_close(c);
```

[Use the C API in a C program](c-program.md) builds a full program. For one chart with no composition, use `tile57_chart_png` and `tile57_chart_pdf`.

## Notes

- The same input gives the same bytes. You can compare two renders with a hash.
- `--scale F` (`size_scale` in C) multiplies the physical size of the symbols and the text by F.
- A PNG of a raster chart uses `tile57 render-raster` ([Raster charts](../raster-charts.md)).
