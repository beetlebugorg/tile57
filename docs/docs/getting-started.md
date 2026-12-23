# Getting started

This page makes a picture, a web map tile, and a map style from one chart file, with the `tile57` program. [Installation](installation.md) gives you the program.

Work in an empty folder. Download the sample chart, the harbor of Annapolis at 1:12,000 from NOAA:

```sh
curl -fsSLO https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000
```

## Bake the chart, and draw it

```console
$ tile57 bake US5MD1MC.000 -o out
...
live structure -> out/
  1 per-chart directory(s) + partition.tpart (serve z 0..16)
$ tile57 png out --view -76.48,38.974,15 --size 800x600 -o chart.png
...
chart.png: 1 chart(s), 800x600 at -76.48,38.974 z15 -> 299267 bytes
```

![The harbor of Annapolis at zoom 15](img/gen/annapolis-day.png)

The first command is the *bake*. It reads the chart one time, applies the portrayal rules of the IHO, and writes an archive of map tiles. Each later step reads the archive, much faster than the chart file ([Memory and speed](concepts/performance.md)).

The second command draws a view of the archive:

- `--view LON,LAT,ZOOM` is the center of the picture and the zoom. West and south are negative. Write the three numbers with commas and no spaces. The zoom is the zoom of a web map: 15 shows a harbor, and 10 shows a bay.
- `--size WxH` is the size in pixels.
- `-o FILE` is the output. `tile57 pdf` has the same options and writes a vector PDF.

Draw the chart again for the night, with a safety contour of 5 meters. Give the chart file here, because the rules use the safety contour:

```sh
tile57 png US5MD1MC.000 --view -76.48,38.974,15 --size 800x600 --palette night --safety 5 -o night.png
```

[Render PNG and PDF](guides/render-images.md) has more options, and [Portrayal and display settings](concepts/portrayal.md) explains what they change.

## Look at the files

The bake writes one folder for each chart:

```text
out/
  US5MD1MC/US5MD1MC.pmtiles        the archive of the chart
  US5MD1MC/US5MD1MC.pmtiles.sha    the hash of the archive
  partition.tpart                  which chart owns each part of the ground
```

`tile57 cells` prints what a chart file is. Its `bbox` is west, south, east, and north: a view outside it shows no chart. `tile57 inspect` prints the zooms and the tiles of an archive:

```console
$ tile57 cells US5MD1MC.000
[{"name":"US5MD1MC","scale":12000,"edition":"4","update":"0","issueDate":"20240327","agency":550,"bbox":[-76.5,38.925,-76.425,39]}]
$ tile57 inspect out/US5MD1MC/US5MD1MC.pmtiles
out/US5MD1MC/US5MD1MC.pmtiles
  zoom 0..16  addressed=420 entries=413 contents=406  tile_comp=gzip internal=none
```

## Get a tile and a style for a web map

A web map asks for tiles by zoom, column, and row. This command makes the tile 14/4711/6263 from all charts of the folder:

```console
$ tile57 compose-tile out 14 4711 6263 -o tile.mlt
...
served z14/4711/6263: 114287 bytes (raw MLT, owned=true) in 7.404 ms
```

`owned=true` means that a chart covers the ground of the tile. A tile outside the chart gives `owned=false` and no file. The tile is a [MapLibre Tile](https://github.com/maplibre/maplibre-tile-spec) (MLT). It has the names of the S-52 colors and no RGB values, so one set of tiles draws in the day, dusk, and night palettes. The style gives the colors:

```console
$ tile57 style --scheme day -o style.json
wrote style.json (day, 234610 bytes)
```

[Serve tiles to a web map](guides/web-map.md) puts the tiles, the style, and the symbols together in a page that you can pan and zoom.

## Look at the chart in the terminal

```sh
tile57 ascii out/US5MD1MC/US5MD1MC.pmtiles --view -76.48,38.974,14 --ansi
```

Add `--tui` to pan and zoom with the keys.

## When it does not work

| Fault | Fix |
|---|---|
| `error: FileNotFound` | The file is not in this folder. `ls` must show `US5MD1MC.000`. |
| The picture is one gray or blue area. | The view is outside the chart, or the longitude has no minus sign. Compare `--view` with the `bbox` of `tile57 cells`. |
| `No *.pmtiles under DIR` | The folder has chart files and no archives. Bake it first, and give the output folder. |
| The program prints its usage text. | A line above it starts with `error:` and names the option. |

[Troubleshoot](guides/troubleshoot.md) has each error text.

## Next steps

| You want to | Read |
|---|---|
| Bake a full folder of charts, and keep it up to date | [Bake an ENC_ROOT](guides/enc-root.md) |
| Show the charts in a browser | [Serve tiles to a web map](guides/web-map.md) |
| Use tile57 in a C, C++, or Swift program | [Use the C API in a C program](guides/c-program.md) |
| Use tile57 in a Zig program | [Use the Zig API](zig-api.md) |
| Use tile57 in a Go or JavaScript program | [Use the bindings](guides/bindings.md) |
| Put charts in an app | [Embed tile57 in an app](guides/embed.md) |
| See each command | [The CLI](cli.md) |
