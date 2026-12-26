# Troubleshoot

This page gives the error texts of the `tile57` program and of the library, with the cause and the fix of each. The CLI writes each error as `error: TEXT` on standard error, then the usage text.

> [!NOTE]
> In this version, the `tile57` program exits with the status 0 after a usage error. A script must look for the line `error:` on standard error, or for the output file. An unknown command prints the usage text with no `error:` line.

## Arguments

| Error text | Cause | Fix |
|---|---|---|
| `missing <cell.000 \| ENC_ROOT \| chart.KAP \| BSB_ROOT> input` | `tile57 bake` has no input. | Give a chart, a folder, or a `.zip` file. |
| `missing -o/--output ...` | `tile57 bake` has no output folder. | Add `-o DIR`. |
| `-o <out.png> is required` | `tile57 png` or `tile57 pdf` has no output file. | Add `-o FILE`. |
| `--view lon,lat,zoom is required without z x y` | A render has no tile and no view. | Add `--view LON,LAT,ZOOM`, or give `Z X Y`. |
| `--view needs lon,lat,zoom`, `bad --view lon`, `bad --view lat`, `bad --view zoom` | The value of `--view` is not three numbers with commas. | Write it as `-76.48,38.974,15`, with no spaces. |
| `--view must be LON,LAT,ZOOM or a URL with #v=LON,LAT,ZOOM` | The value of `--view` of `tile57 explore` is not a view or a URL with a view. | Give three numbers, or a URL that ends in `#v=LON,LAT,ZOOM`. |
| `missing z`, `missing x`, `missing y`, `bad z`, `bad x`, `bad y` | A tile address is incomplete or not a number. | Give three whole numbers: `14 4711 6263`. |
| `palette must be day\|dusk\|night` | The value of `--palette` is not a palette. | Use `day`, `dusk`, or `night`. |
| `bad --safety`, `--safety needs metres`, and the same for `--shallow`, `--deep`, `--safety-depth` | The option has no value, or the value is not a number. | Give a depth in meters: `--safety 5`. |
| `-j/--workers expects a positive integer`, `-j/--workers must be >= 1` | The value of `-j` is not a whole number of 1 or more. | Give `-j 1` or more. |
| `bad --size`, `--size needs a value`, `--size needs COLSxROWS` | The value of `--size` is not in the form of the command. | Use `WxH` for a view (`800x600`), `N` for a tile, and `COLSxROWS` for `tile57 ascii`. |
| `--object must be an integer (FOID/RCID/index; 0x.. for hex FOID)` | The value of `--object` of `tile57 explore` is not a number. | Give the record id (`37`) or the FOID in hexadecimal (`0x22652189eee270f`). |
| `unexpected argument (cell updates are auto-discovered next to the .000)` | `tile57 bake` got a second input, such as an update file. | Give the `.000` file only. The bake reads the updates of the same folder. |
| `unknown flag` | The command has no such option. | Run the command with `--help`, or see the [reference](https://beetlebug.org/tile57/reference/). |
| `--tui needs a terminal` | `tile57 ascii --tui` or `tile57 explore --tui` runs with its output in a pipe or a file. | Run it in a terminal. |

## Inputs

| Error text | Cause | Fix |
|---|---|---|
| `cannot open ENC_ROOT` | The input folder of the bake does not exist, or the program cannot read it. | Check the path and the permissions. |
| `no .000 cells found` | The folder has no `.000` file. | Give the folder that has the charts. NOAA puts them in `ENC_ROOT/`. |
| `this directory holds both .000 cells and .KAP sheets; bake them separately (a compositor holds one kind of chart)` | The folder has S-57 charts and BSB/KAP sheets. | Put the two kinds in two folders, and bake each to its own output folder. |
| `no cells baked (no .000 with M_COVR found)` | No chart of the input gave an archive. The lines `CHART LOST` before it give the reason for each chart. | See [Library messages](#library-messages). |
| `cannot read archive` | The `.zip` file is damaged, or it is not a `.zip` file. | Download the file again. |
| `error: FileNotFound` | The input file of the command does not exist. | Check the path. |
| `FILE: the chart has no feature records` | The file has no features. A chart has at least its coverage. The file is not a chart, or it is cut. | Download the chart again. |
| `FILE: the file is an update of a chart: open the base chart, the .000 file` | The file is an update, such as `.001`. | Give the `.000` file. The program reads the updates of the same folder. |
| `FILE: malformed ASCII integer field`, `FILE: ISO 8211 record length is out of range` | The file is not an S-57 or S-101 file, or it ends in the middle of a record. | Download the chart again. |
| `FILE: no chart in it opened` | `tile57 cells` or `tile57 features` cannot read a chart of the folder. If a folder has a `CATALOG.031`, the command reads the charts that the catalogue lists. | Check the path. In a folder that you made from many `.zip` files, delete `CATALOG.031` ([Bake an ENC_ROOT](enc-root.md)). |

## Baked archives

| Error text | Cause | Fix |
|---|---|---|
| `No *.pmtiles under DIR — bake first:` | `tile57 png` or `tile57 pdf` got a folder of source charts, not a folder of archives. | Bake the folder first, and give the output folder. The message gives the two commands. |
| `no *.cell.tmp / *.pmtiles archives found` | `tile57 compose-tile` got a folder with no archives. | Give the output folder of a bake. |
| `no chart in the library carries coverage`, `no coverage-carrying archives (nothing to compose)` | The archives have no M_COVR coverage, so no chart owns ground. | Bake the charts again with this version of tile57. |
| `cannot open the baked library` | The program cannot open the archives of the folder. | Bake again to a new folder. |

## Library messages

The library writes these lines to standard error. A C host gets the same lines. They are not errors of the call: the call continues with the other charts.

| Line | Cause | Fix |
|---|---|---|
| `UPDATE NOT USED FILE: REASON` | The update is not in the chart. The chart stays at the last update before it. The reason names the cause, such as `the update is missing` or `the update is for another edition of the chart`. | Get the file that is missing, or the new edition of the chart. |
| `UPDATE NOT USED PATH: the base chart (.000) is not in its folder` | No chart of the input gets this update. | Put the update into the folder of its `.000` file. Refer to [Updates in folders of their own](enc-root.md#updates-in-folders-of-their-own). |
| `CHART CANCELLED NAME: the producer withdrew the chart` | An update with edition 0 cancels the chart. The features are the last ones that it had. A library leaves the chart out, and a library with no other chart does not open: `each chart is cancelled`. | Remove the chart, and get the charts that replace it. |
| `FILES MISSING NAME: N of M texts and pictures: FILE, ...` | The chart names files that are not beside it, such as the text of a caution. The chart draws, and a tap on the object finds no text. | Bake the `.zip` file of the producer, or put the files beside the chart. |
| `CHART CUT NAME: N records are missing` | The file ends before its last record. | Download the chart again. |
| `CHART LOST NAME: it has a point far from its coverage` | A point of the chart is wrong, such as a point of a harbor in Maryland at the date line. The line gives the box of the data: west, south, east, north. | Download the chart again. If the line comes again, tell the producer. |
| `CHART LOST NAME: it is too large for its scale` | The chart would need more than 1,048,576 tiles. No real chart does. | Download the chart again. If the line comes again, tell the producer. |
| `CHART LOST NAME: the file could not be read` | The program cannot read the file. | Check the file and its permissions. |
| `CHART LOST NAME: catalogue CRC is X, file is Y`, `the file does not match the CRC of the catalogue` | The bytes of the file do not agree with the CRC of `CATALOG.031`. The file is damaged, or it is not the file of the catalogue. | Download the chart again. |
| `CRC NOT CHECKED: the catalogue gives no CRC for N of M charts` | `CATALOG.031` gives the CRC of other files, but not of these charts. The bake writes them with no check. | Make sure that the catalogue belongs to these charts. If it does, ask the producer for the CRCs. |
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
- **A tile request gives no data.** No chart owns the ground of the tile. Compare the tile with the bounds of `tile57 cells`. The flag `owned` of `tile57_compose_tile` is false for such a tile.
- **MapLibre prints `Image "SOUNDS13,SOUNDS53" could not be loaded`, and the depth numbers are missing.** The name lists one image for each digit, and the page must put them together in its `styleimagemissing` event ([Serve tiles to a web map](web-map.md#write-the-page)).
- **The symbols are too bright at dusk and at night.** The sprite has the day colors. Write one for each palette: `tile57 sprite-mln --css nightSvgStyle.css`.
- **The symbols along an anchorage or a cable stand too far apart on a MapLibre map.** MapLibre draws a tile 512 pixels wide, and tile57 counts with 256. Call `tile57_compose_set_px_per_tile` with 512, or `SetPxPerTile` in Go.
- **The view shows no soundings.** The soundings are in the display category Other. Turn on `display_other`, or set `soundings` to 1 ([Portrayal and display settings](../concepts/portrayal.md)).
- **A feature shows only when you zoom in.** The feature has a SCAMIN value ([Scales and zoom levels](../concepts/scales.md#scamin)).
