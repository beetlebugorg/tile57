# The CLI

The `tile57` program is the command line tool of the engine. `zig build` writes it to `zig-out/bin/tile57`. The program bakes charts, makes composed tiles, renders views, inspects charts and tiles, and writes the portrayal assets.

The S-101 Portrayal Catalogue is in the program, with its rules and its assets. No command needs a catalogue on disk. To use another catalogue, give `--rules DIR` to a command that portrays, or a CATALOG argument to an asset command.

The usage lines use the word of S-57 for one chart: a *cell*. A chart file is the base file `.000` of a chart. The program finds its sequential updates (`.001`, `.002`, and after) in the same folder. An ENC_ROOT is a folder of charts.

The [reference](https://beetlebug.org/tile57/reference/) has an entry for each command, with each option and examples that a check runs.

## Bake and compose

| Command | Description |
|---|---|
| `tile57 bake SOURCE -o DIR` | Bakes each chart of SOURCE to `DIR/STEM/STEM.pmtiles`, and writes the ownership partition `DIR/partition.tpart`. SOURCE is a chart, an ENC_ROOT, a `.zip` file, a BSB/KAP sheet, or a folder of sheets. |
| `tile57 compose-tile DIR Z X Y -o FILE` | Makes one composed MLT tile from the output folder of a bake. |

The command bakes each chart again on each run. `tile57_bake_tree` of the C API is incremental ([Bake an ENC_ROOT](guides/enc-root.md)). The `-j N` option sets the count of bake threads. Each thread holds the data of one chart, so set N from the memory of the host. A BSB/KAP sheet bakes to the same structure with PNG tiles ([Raster charts](raster-charts.md)).

## Render

| Command | Description |
|---|---|
| `tile57 png SOURCE Z X Y -o FILE` | Renders one tile to a PNG image. |
| `tile57 png SOURCE --view LON,LAT,ZOOM --size WxH -o FILE` | Renders a view: any center, a fractional zoom, any size. |
| `tile57 pdf SOURCE --view LON,LAT,ZOOM --size WxH -o FILE` | Renders a view to a vector PDF page with text objects. |
| `tile57 ascii SOURCE --view LON,LAT,ZOOM` | Renders a view in the terminal as Unicode characters. `--ansi` adds colors, `--tui` adds pan and zoom, and `--kitty` draws pixels with the graphics protocol of kitty. |

SOURCE is a chart (`.000`), a baked archive (`.pmtiles`), or the output folder of a bake. For a folder, the program renders the composed view of all archives in it. The options of the mariner settings are in the entry of [`tile57 png`](https://beetlebug.org/tile57/reference/tile57-png/): `--palette`, `--safety`, `--safety-depth`, `--shallow`, `--deep`, `--feet`, `--language`, `--no-names`, `--plain`, `--simplified`, `--dq`, `--scale`, `--over-image`, and others.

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

## Inspect

| Command | Description |
|---|---|
| `tile57 explore CHART` | Prints the S-57 attributes, the S-101 portrayal instructions, and the draw calls of each feature. `--class`, `--object`, and `--view` select the features. `--json` prints JSON, and `--tui` opens an explorer. |
| `tile57 cells SOURCE` | Prints the metadata of each chart as JSON: name, scale, edition, update, issue date, agency, and bounding box. |
| `tile57 cell CHART` | Prints a summary of one chart. |
| `tile57 features SOURCE ACR,...` | Prints the features of the named classes as GeoJSON. |
| `tile57 objects SOURCE ACR,...` | Prints one point and the words of each object of the named classes as GeoJSON, for a search. |
| `tile57 catalog CATALOG.031` | Prints the entries of the catalogue file of an exchange set. |
| `tile57 s101 CHART` | Inspects a native S-101 chart, and runs the portrayal rules on it. |
| `tile57 inspect ARCHIVE ?Z X Y?` | Prints the zoom range and the tile counts of an archive, or the layers of one tile. |
| `tile57 tiledump TILE` | Prints the layers and the property counts of one raw MLT or MVT tile. |
| `tile57 objlcount CHART OBJL ?PRIM?` | Counts the features of one S-57 class code in a chart. |
| `tile57 cases index CHART...` | Prints where each symbol, line style, and area pattern of the catalogue draws in each chart, with counts and, with `--instances`, positions. The catalogue page uses it to find real cases. |
| `tile57 cases ground --index FILE CHART...` | Prints the typical ground of each catalogue item as JSON: land, or a depth band. The catalogue page draws each item on its ground. |
| `tile57 cases drawn FILE` | Draws a small picture at each place of FILE with the item and without it, and prints how many pixels differ, where the item stands, and whether the producer withdrew the chart. A line of FILE has the archive, the kind, the ID, the longitude, the latitude, the zoom, and settings as NAME=VALUE, with tabs between them. |
| `tile57 raster info CHART` | Prints what a raster chart declares, beside what its file name says. |

Each command that reads a `.000` file applies its updates, in either format. An update lies beside the `.000` file, or in a [folder of its own](guides/enc-root.md#updates-in-folders-of-their-own). Standard error gets the line `UPDATE NOT USED` for each update that is not in the chart, with the reason, and `CHART CANCELLED` for a chart that its producer withdrew. The output of `features` has the same facts in its member `report`. A chart that does not open, or that has no features, is an error with the exit code 1.

The commands `cells`, `features`, `objects`, and `catalog` give the same data as the C functions `tile57_enc_charts`, `tile57_enc_features`, `tile57_enc_objects`, and `tile57_enc_catalog`.

## The program

| Command | Description |
|---|---|
| `tile57 version` | Prints the version. |
| `tile57 help` | Prints the usage. |

The commands `zoomsizes`, `audit-holes`, `audit-ground`, `audit-pairs`, `partdbg-png`, `gpudbg`, and `fcattrs` are diagnostics of the development of the engine. They can change with no notice. The reference lists them.

A command with missing or wrong arguments prints an error and its usage. In this version, the exit code is 0 in that case.

A `bake` that produces no chart prints one error line and exits 1.
