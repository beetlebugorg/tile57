# The CLI

With the `tile57` program you turn a chart file into a picture, a PDF, or map tiles, and you look into charts and tiles. It needs no other file: the portrayal rules, the symbols, and the fonts are in the program.

Start with the sample chart of the repository, `bindings/go/testdata/US5MD1MC.000` (NOAA, Annapolis). Copy it into an empty folder. The first command prints what the chart is, the second bakes it, and the third makes a picture:

```console
$ tile57 cells US5MD1MC.000
[{"name":"US5MD1MC","scale":12000,"edition":"4","update":"0","issueDate":"20240327","agency":550,"bbox":[-76.5,38.925,-76.425,39]}]
$ tile57 bake US5MD1MC.000 -o out
  [1/1] US5MD1MC
  ...
live structure -> out/
  1 per-chart directory(s) + partition.tpart (serve z 0..16)
$ tile57 png out --view -76.48,38.974,15 --size 800x600 -o day.png
  ...
day.png: 1 chart(s), 800x600 at -76.48,38.974 z15 -> 322348 bytes
```

![The sample chart in the day palette](img/gen/annapolis-day.png)

To get the program, download a release or build it ([Installation](installation.md)). `zig build` writes it to `zig-out/bin/tile57`. The commands of this page use the sample chart, and run in the order of the page.

To use another S-101 Portrayal Catalogue than the one in the program, give `--rules DIR` to a command that portrays, or a CATALOG argument to an asset command.

The usage lines use the word of S-57 for one chart: a *cell*. A chart file is the base file `.000` of a chart. The program finds its sequential updates (`.001`, `.002`, and after) in the same folder. An ENC_ROOT is a folder of charts.

The [reference](https://beetlebug.org/tile57/reference/) has an entry for each command, with each option and examples that a check runs.

## Bake and compose

| Command | Description |
|---|---|
| `tile57 bake SOURCE -o DIR` | Bakes each chart of SOURCE to `DIR/STEM/STEM.pmtiles`, and writes the ownership partition `DIR/partition.tpart`. SOURCE is a chart, an ENC_ROOT, a `.zip` file, a BSB/KAP sheet, or a folder of sheets. |
| `tile57 compose-tile DIR Z X Y -o FILE` | Makes one composed MLT tile from the output folder of a bake. |

```console
$ tile57 bake US5MD1MC.000 -o out
  [1/1] US5MD1MC
bake profile: 1 cells, 1287 ms cell-work total
  slow cell: 1287 ms  US5MD1MC.000
compose: 1 archives, 1 distinct cells, 0 with multiple editions, 0 archives starting above z0
compose: partition 0 face slots adopted, 1 swept
live structure -> out/
  1 per-chart directory(s) + partition.tpart (serve z 0..16)
$ tile57 compose-tile out 14 4711 6263 -o tile.mlt
compose: 1 archives, 1 distinct cells, 0 with multiple editions, 0 archives starting above z0
compose: partition 0 face slots adopted, 1 swept
opened 1 cell(s), partition built, in 0.1 ms (serve z 0..16)
served z14/4711/6263: 114287 bytes (raw MLT, owned=true) in 8.992 ms
```

The lines `bake profile:`, `slow cell:`, and `compose:` give progress and timing. The times differ on each computer.

`tile57 bake` bakes each chart again on each run. `tile57_bake_tree` of the C API is incremental ([Bake an ENC_ROOT](guides/enc-root.md)). The `-j N` option sets the count of bake threads. Each thread holds the data of one chart, so set N from the memory of the host. A BSB/KAP sheet bakes to the same structure with PNG tiles ([Raster charts](raster-charts.md)).

## Render

| Command | Description |
|---|---|
| `tile57 png SOURCE Z X Y -o FILE` | Renders one tile to a PNG image. |
| `tile57 png SOURCE --view LON,LAT,ZOOM --size WxH -o FILE` | Renders a view: any center, a fractional zoom, any size. |
| `tile57 pdf SOURCE --view LON,LAT,ZOOM --size WxH -o FILE` | Renders a view to a vector PDF page with text objects. |
| `tile57 ascii SOURCE --view LON,LAT,ZOOM` | Renders a view in the terminal as Unicode characters. `--ansi` adds colors, `--tui` adds pan and zoom, and `--kitty` draws pixels with the graphics protocol of kitty. |

```console
$ tile57 png US5MD1MC.000 14 4711 6263 --size 512 -o tile.png
wrote tile.png: tile 14/4711/6263, 512x512px, 2553 draw ops, 205112 bytes
$ tile57 ascii US5MD1MC.000 --view -76.48,38.974,14 --size 60x8
·░░/░▒▒▒\3▒▒▒---###########--###################\#-\-▒▒▒▒▒▒▒
░░/░░▒▒▒▒\\▒-▒---########--#####################\##|-▒▒▒▒1▒▒
░░░░░--\▒▒▒\▒▒▒▒\#############################---\#--▒-▒-▒▒▒
░░░░░▒\@\\▒▒\\▒--\##################################\/--▒--▒
░░░▒▒\▒\\@\\oo\-###--##############################/-\#--▒--
░░\▒▒▒\▒▒\##\-#----@--##################################--##
░░-\\▒▒▒▒|####\#\@--########################################
\▒\▒▒\▒▒-\-#--@\#\##########################################
```

SOURCE is a chart (`.000`), a baked archive (`.pmtiles`), or the output folder of a bake. For a folder, `png` and `pdf` render the composed view of all archives in it. `ascii` reads a chart or an archive, and no folder. The options of the mariner settings are in the entry of [`tile57 png`](https://beetlebug.org/tile57/reference/tile57-png/): `--palette`, `--safety`, `--safety-depth`, `--shallow`, `--deep`, `--feet`, `--language`, `--no-names`, `--plain`, `--simplified`, `--dq`, `--scale`, `--over-image`, and others.

## Portrayal assets and style

These commands take an optional CATALOG argument: the folder of an S-101 Portrayal Catalogue. With no CATALOG, they use the catalogue in the program.

| Command | Description |
|---|---|
| `tile57 assets ?CATALOG? -o DIR` | Writes `colortables.json`, `linestyles.json`, the sprite atlas, and the pattern atlas. |
| `tile57 style ?CATALOG? -o FILE` | Writes one MapLibre `style.json`. `--scheme` sets the colors, `--sprite` adds the symbol layers, and `--glyphs` adds the text layers. |
| `tile57 sprite ?CATALOG? -o DIR` | Writes the symbol atlas: `sprite.json` and `sprite.png`. |
| `tile57 pattern ?CATALOG? -o DIR` | Writes the atlas of the area fill patterns: `patterns.json` and `patterns.png`. |
| `tile57 sprite-mln ?CATALOG? -o DIR` | Writes the MapLibre sprite sheet, at 1x and 2x. |
| `tile57 emit-glyphs -o DIR` | Writes the MapLibre glyph PBF files of the embedded fonts. |
| `tile57 sheet -o FILE` | Writes a PDF of the catalogue: each symbol at its true size, each area fill pattern, each line style, and each color of the palette. `--palette` sets the palette, and `--catalog DIR` sets the catalogue folder. |

```console
$ tile57 assets -o assets
emitted assets from embedded
  assets/colortables.json (4874 bytes)
  assets/linestyles.json (16599 bytes)
  assets/sprite.json (67297 bytes)
  assets/sprite.png (964149 bytes)
  assets/patterns.json (2348 bytes)
  assets/patterns.png (195010 bytes)
$ tile57 style -o style.json
wrote style.json (day, 234610 bytes)
```

## Inspect

| Command | Description |
|---|---|
| `tile57 explore CHART` | Prints the S-57 attributes, the S-101 portrayal instructions, and the draw calls of each feature. `--class`, `--object`, and `--view` select the features. `--json` prints JSON, and `--tui` opens an explorer. |
| `tile57 cells SOURCE` | Prints the metadata of each chart as JSON: name, scale, edition, update, issue date, agency, and bounding box. |
| `tile57 cell CHART` | Prints a summary of one chart. |
| `tile57 features SOURCE ACR,...` | Prints the features of the named classes as GeoJSON. |
| `tile57 catalog CATALOG.031` | Prints the entries of the catalogue file of an exchange set. |
| `tile57 s101 CHART` | Inspects a native S-101 chart, and runs the portrayal rules on it. |
| `tile57 inspect ARCHIVE ?Z X Y?` | Prints the zoom range and the tile counts of an archive, or the layers of one tile. |
| `tile57 tiledump TILE` | Prints the layers and the property counts of one raw MLT or MVT tile. |
| `tile57 objlcount CHART OBJL ?PRIM?` | Counts the features of one S-57 class code in a chart. |
| `tile57 cases index CHART...` | Prints where each symbol, line style, and area pattern of the catalogue draws in each chart, with counts and, with `--instances`, positions. The catalogue page uses it to find real cases. |
| `tile57 cases ground --index FILE CHART...` | Prints the typical ground of each catalogue item as JSON: land, or a depth band. The catalogue page draws each item on its ground. |
| `tile57 raster info CHART` | Prints what a raster chart declares, beside what its file name says. |

```console
$ tile57 objlcount US5MD1MC.000 17 2>&1 | head -1
US5MD1MC.000 objl=17 point=26 line=0 area=0 none=0
$ tile57 inspect out/US5MD1MC/US5MD1MC.pmtiles
out/US5MD1MC/US5MD1MC.pmtiles
  zoom 0..16  addressed=420 entries=413 contents=406  tile_comp=gzip internal=none
$ tile57 explore US5MD1MC.000 --object 37 --no-resolve
1 feature(s)

────────────────────────────────────────────────────────────────
[US5MD1MC.000 #37] BOYLAT (LateralBuoy)  prim=point objl=17 rcid=37 foid=22652189eee270f
  1. S-57 attributes:
     BOYSHP = 2
     CATLAM = 1
     COLOUR = 4
     OBJNAM = Lake Ogleton Buoy 7
     ...
  2. S-101 portrayal instructions:
     ...
     parsed: prio=24 cat=standard vg=27010
       symbol: SY(BOYCAN11) rot=0 off=0.00,0.00
       text:   TX("by Lake Ogleton Buoy 7") CHBLK size=10 right/bottom grp=21
  ...
```

Each command that reads a `.000` file applies the updates beside it, in either format. Standard error gets the line `UPDATE NOT USED` for each update that is not in the chart, with the reason. In this example, the folder has `.002` and no `.001`:

```console
$ tile57 cells US5MD1MC.000
[{"name":"US5MD1MC","scale":12000,"edition":"4","update":"0","issueDate":"20240327","agency":550,"bbox":[-76.5,38.925,-76.425,39]}]
UPDATE NOT USED US5MD1MC.001: the update is missing
UPDATE NOT USED US5MD1MC.002: an update before it is missing or did not apply
```

Standard error also gets `CHART CANCELLED` for a chart that its producer withdrew. The output of `features` has the same facts in its member `report`. A chart that does not open, or that has no features, is an error with the exit code 1.

The commands `cells`, `features`, and `catalog` give the same data as the C functions `tile57_enc_charts`, `tile57_enc_features`, and `tile57_enc_catalog`.

## The program

```console
$ tile57 version
tile57 0.0.0-dev
```

A build of a checkout prints `0.0.0-dev`.

| Command | Description |
|---|---|
| `tile57 version` | Prints the version. |
| `tile57 help` | Prints the usage. |

The commands `zoomsizes`, `audit-holes`, `audit-pairs`, `partdbg-png`, `gpudbg`, and `fcattrs` are diagnostics of the development of the engine. They can change with no notice. The reference lists them.

## Errors and exit codes

A command writes its result to a file or to standard output, and its messages to standard error. An error is a line that starts with `error:`. [Troubleshoot](guides/troubleshoot.md) has each text with its cause and its fix.

| Exit code | When |
|---|---|
| 0 | The command did its work. In this version, also after an error of the command line, after an unknown command, when `bake` cannot open its folder or `.zip` file or finds no chart in it, and when `png`, `pdf`, `ascii`, or `compose-tile` finds no archive in a folder. |
| 1 | A file did not open, was not a chart, or could not be written. Also a `bake` that produced no archive. |
| 2 | `tile57 explore` got a source that is no `.000` file, and no `--view`. |

In a script, also look for the output file:

```sh
rm -f chart.png
tile57 png US5MD1MC.000 --view -76.48,38.974,15 -o chart.png
test -s chart.png || exit 1
```
