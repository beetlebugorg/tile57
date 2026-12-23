# Troubleshoot

Find the message that you got, and see its cause and its fix. The page has the messages of the `tile57` program and of the library.

The program writes `error: TEXT` on standard error. After an error of the command line, it also prints the usage of all commands, so the error is at the top of the output:

```console
$ tile57 bake US5MD1MC.000 2>&1 | head -1
error: missing -o/--output <out-dir>
```

After an error of a file, the line has the name of the file and the reason. This is a chart that is cut in the middle:

```console
$ tile57 cells US5MD1MC.000
error: US5MD1MC.000: ISO 8211 record length is out of range
```

> [!NOTE]
> In this version, the `tile57` program exits with the status 0 after an error of the command line. A script must look for the line `error:` on standard error, or for the output file. An unknown command prints the usage text with no `error:` line.

## Arguments

| Error text | Cause | Fix |
|---|---|---|
| `missing <cell.000 \| ENC_ROOT \| chart.KAP \| BSB_ROOT> input` | `tile57 bake` has no input. | Give a chart, a folder, or a `.zip` file. |
| `missing -o/--output ...` | `tile57 bake` has no output folder. | Add `-o DIR`. |
| `missing value for -o` | An option is the last word of the command line, with no value. | Give the value. |
| `-o <out.png> is required` | `tile57 png` or `tile57 pdf` has no output file. | Add `-o FILE`. |
| `--view lon,lat,zoom is required without z x y` | A render has no tile and no view. | Add `--view LON,LAT,ZOOM`, or give `Z X Y`. |
| `--view needs lon,lat,zoom`, `bad --view lon`, `bad --view lat`, `bad --view zoom` | The value of `--view` is not three numbers with commas. | Write it as `-76.48,38.974,15`, with no spaces. |
| `--view must be LON,LAT,ZOOM or a URL with #v=LON,LAT,ZOOM` | The value of `--view` of `tile57 explore` is not a view or a URL with a view. | Give three numbers, or a URL that ends in `#v=LON,LAT,ZOOM`. |
| `missing z`, `missing x`, `missing y`, `bad z`, `bad x`, `bad y` | A tile address is incomplete or not a number. | Give three whole numbers: `14 4711 6263`. |
| `palette must be day\|dusk\|night`, `UnknownScheme` | The value of `--palette`, or of `--scheme` of `tile57 style`, is not a palette. | Use `day`, `dusk`, or `night`. |
| `bad --safety`, `--safety needs metres`, and the same for `--shallow`, `--deep`, `--safety-depth` | The option has no value, or the value is not a number. | Give a depth in meters: `--safety 5`. |
| `-j/--workers expects a positive integer`, `-j/--workers must be >= 1` | The value of `-j` is not a whole number of 1 or more. | Give `-j 1` or more. |
| `bad --size`, `--size needs a value`, `--size needs COLSxROWS`, `BadBufferSize` | The value of `--size` is not in the form of the command, or is 0. | Use `WxH` for a view (`800x600`), `N` for a tile, and `COLSxROWS` for `tile57 ascii`. |
| `--object must be an integer (FOID/RCID/index; 0x.. for hex FOID)` | The value of `--object` of `tile57 explore` is not a number. | Give the record id (`37`) or the FOID in hexadecimal (`0x22652189eee270f`). |
| `unexpected argument (cell updates are auto-discovered next to the .000)` | `tile57 bake` got a second input, such as an update file. | Give the `.000` file only. The bake reads the updates of the same folder. |
| `unknown flag` | The command has no such option. | See the command in the output of `tile57 help`, or in the [reference](https://beetlebug.org/tile57/reference/). Give an option and its value as two words: `--size 800x600`. |
| `--tui needs a terminal` | `tile57 ascii --tui` or `tile57 explore --tui` runs with its output in a pipe or a file. | Run it in a terminal. |

## Inputs

| Error text | Cause | Fix |
|---|---|---|
| `FILE: file not found` | The file does not exist. | Check the path. |
| `cannot open ENC_ROOT` | The input of the bake is not a `.000`, `.zip`, or `.KAP` file, and it is not a folder that the program can read. An update file (`.001`) also gives this text. | Give the `.000` file or the folder. Check the path and the permissions. |
| `no .000 cells found` | The folder has no `.000` file. A folder with update files only also gives this text. | Give the folder that has the charts. NOAA puts them in `ENC_ROOT/`. |
| `this directory holds both .000 cells and .KAP sheets; bake them separately (a compositor holds one kind of chart)` | The folder has S-57 charts and BSB/KAP sheets. | Put the two kinds in two folders, and bake each to its own output folder. |
| `no cells baked (no .000 with M_COVR found)` | No chart of the input gave an archive. The lines `CHART LOST` before it give the reason for each chart. | See [Library messages](#library-messages). |
| `cannot read archive` | The `.zip` file is damaged, or it is not a `.zip` file. | Download the file again. |
| `FileNotFound` | The input file of the command does not exist, or the folder of the output file does not exist. | Check both paths. Make the output folder first: `tile57 png` and `tile57 style` make no folder. |
| `NotDir` | A part of the path of `-o` is a file. | Give the path of a folder. |
| `IsDir`, `FILE: IsDir` | The command needs one file, and got a folder. | Give the file. `tile57 cells`, `features`, `bake`, `png`, and `pdf` read a folder. |
| `explore takes a single .000 cell, or an ENC_ROOT with --view ...` | `tile57 explore` got a folder with no `--view`, or a file with another ending than `.000`. | Give the `.000` file, or add `--view LON,LAT,ZOOM`. |
| `FILE: the chart has no feature records` | The file has no features. A chart has at least its coverage. The file is not a chart, or it is cut. | Download the chart again. |
| `FILE: the file is an update of a chart: open the base chart, the .000 file` | The file is an update, such as `.001`. | Give the `.000` file. The program reads the updates of the same folder. |
| `FILE: ISO 8211 record length is out of range`, `FILE: ISO 8211 record shorter than its leader` | The file ends in the middle of a record, is empty, or is not a chart. | Download the chart again. |
| `FILE: malformed ASCII integer field` | The file is not an S-57 or S-101 file. A baked archive (`.pmtiles`) gives this text to a command that reads a source chart. | Give the `.000` file. |
| `no matching features` | The chart has no feature of the class, or the acronym is wrong. This is not an error. | Write the acronym in capitals: `BOYLAT`. `tile57 cell CHART` lists the classes. |
| `FILE: no chart in it opened` | `tile57 cells` or `tile57 features` found no chart in the folder, or cannot read one. If a folder has a `CATALOG.031`, the command reads the charts that the catalogue lists. | Check the path. In a folder that you made from many `.zip` files, delete `CATALOG.031` ([Bake an ENC_ROOT](enc-root.md)). |

## Baked archives

| Error text | Cause | Fix |
|---|---|---|
| `no *.pmtiles under DIR — bake first:` | `tile57 png` or `tile57 pdf` got a folder of source charts, not a folder of archives. | Bake the folder first, and give the output folder. The message gives the two commands. |
| `ENC_ROOT live rendering removed — bake first:` | `tile57 ascii` got a folder. | Give one archive: `out/US5MD1MC/US5MD1MC.pmtiles`. |
| `no *.cell.tmp / *.pmtiles archives found` | `tile57 compose-tile` got a folder with no archives. | Give the output folder of a bake. |
| `cannot open archive dir` | The folder of `tile57 compose-tile` does not exist. | Check the path. |
| `BadMagic`, `ShortHeader` | `tile57 inspect` got a file that is not a PMTiles archive. | Give the `.pmtiles` file. |
| `zZ/X/Y: no cell owns this tile` | No chart has ground in the tile. The command writes no file. This is not an error. | Compare the tile with the `bbox` of `tile57 cells`. |
| `no chart in the library carries coverage`, `no coverage-carrying archives (nothing to compose)` | The archives have no M_COVR coverage, so no chart owns ground. | Bake the charts again with this version of tile57. |
| `cannot open the baked library` | The program cannot open the archives of the folder. | Bake again to a new folder. |

## Library messages

The library writes these lines to standard error. A C host gets the same lines. They are not errors of the call: the call continues with the other charts.

This is a bake of a folder where the update `.001` is missing. The chart is baked with no update:

```console
$ tile57 bake charts -o out
  scanned 1 chart(s), 0 file(s)
UPDATE NOT USED US5MD1MC.001: the update is missing
UPDATE NOT USED US5MD1MC.002: an update before it is missing or did not apply
  [1/1] US5MD1MC
  ...
  1 per-chart directory(s) + partition.tpart (serve z 0..16)
```

This is a bake of a cut chart. It exits with 1:

```console
$ tile57 bake US5MD1MC.000 -o out
CHART LOST US5MD1MC.000: ISO 8211 record length is out of range
CHART LOST US5MD1MC.000: bake produced no archive
...
error: no cells baked (no .000 with M_COVR found)
```

| Line | Cause | Fix |
|---|---|---|
| `UPDATE NOT USED FILE: REASON` | The update is not in the chart. The chart stays at the last update before it. The reason names the cause, such as `the update is missing` or `the update is for another edition of the chart`. | Get the file that is missing, or the new edition of the chart. |
| `CHART CANCELLED NAME: the producer withdrew the chart` | An update with edition 0 cancels the chart. The features are the last ones that it had. | Remove the chart, and get the charts that replace it. |
| `CHART CUT NAME: N records are missing` | The file ends before its last record. | Download the chart again. |
| `CHART LOST NAME: the file could not be read` | The program cannot read the file. | Check the file and its permissions. |
| `CHART LOST NAME: catalogue CRC is X, file is Y`, `the file does not match the CRC of the catalogue` | The bytes of the file do not agree with the CRC of `CATALOG.031`. The file is damaged, or it is not the file of the catalogue. | Download the chart again. |
| `CHART LOST NAME: malformed S-57 cell`, `parse produced no cell`, or a reason of [Inputs](#inputs) | The file is not a valid S-57 or S-101 file, or it is incomplete. | Download the chart again. |
| `CHART LOST NAME: the catalogue of the folder does not list the chart` | The folder has a `CATALOG.031`, and the command reads the charts that it lists. | In a folder that you made from many `.zip` files, delete `CATALOG.031`. |
| `CHART LOST NAME: the chart has no coordinates` | The chart has no coverage (M_COVR) and no geometry. | Check the source of the chart. |
| `CHART LOST NAME: bake produced no archive` | The bake of the chart failed. A line before it gives the cause. | Fix the cause of the line before it. |
| `compose: N twin archive(s) of already-present cell editions dropped` | The folder has two archives of the same chart and edition. The compositor uses one of them. | Delete the extra archive. |

The other lines, such as `bake profile:` and `compose: partition`, give progress and timing. They do not show a fault.

## C status codes

Each function of the C API gives a `tile57_status`, and puts a message in `tile57_error.message` ([Errors and lifecycle](../c-api.md#errors)):

| Status | Cause |
|---|---|
| `TILE57_ERR_BADARG` | A NULL or out-of-range argument. |
| `TILE57_ERR_IO` | A file or a folder could not be opened, read, or written. |
| `TILE57_ERR_PARSE` | Input that is not valid: an S-57 chart, a PMTiles archive, a partition, or JSON. |
| `TILE57_ERR_NOMEM` | An allocation failed. |
| `TILE57_ERR_UNSUPPORTED` | Valid input that the call cannot use, such as a folder with no chart with coverage, or a portrayal call on a raster compositor. |
| `TILE57_ERR_RENDER` | The generation of a tile or a render failed. |
| `TILE57_ERR_INTERNAL` | An unexpected failure of the engine. Open an issue with the input. |

## The map is empty

These faults give no error text:

- **A MapLibre map shows no chart, and its `error` event gives `Unable to parse the tile ... Unimplemented type`.** The tiles are MLT, and the source of the style has no `encoding` option. Add `"encoding": "mlt"` to the source, and use MapLibre GL JS 5.12 or later ([Serve tiles to a web map](web-map.md)).
- **A picture has one color and no chart.** The view is outside the charts, or the longitude and the latitude are in the wrong order. Longitude comes first: `--view -76.48,38.974,15`. Compare the view with the `bbox` of `tile57 cells`.
- **A tile request gives no data.** No chart owns the ground of the tile. Compare the tile with the bounds of `tile57 cells`. The flag `owned` of `tile57_compose_tile` is false for such a tile.
- **The view shows no soundings.** The soundings are in the display category Other. Turn on `display_other`, or set `soundings` to 1 ([Portrayal and display settings](../concepts/portrayal.md)).
- **A feature shows only when you zoom in.** The feature has a SCAMIN value ([Scales and zoom levels](../concepts/scales.md#scamin)).
