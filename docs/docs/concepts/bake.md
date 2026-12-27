# The bake and the compositor

The rule of tile57 is "bake, then compose". A bake turns each source chart into an archive one time. The compositor joins the archives into one chart for each request. This page explains the two steps and the file between them: the ownership partition.

A library can also open a chart straight from its file, with `tile57_chart_open_tiles`. Then the compositor asks for a tile, and tile57 makes it at that moment with the code of the bake, so it is the same tile. Nothing goes to the disk. The first tile of such a chart waits for the rules, and the archive is faster for a library that opens each day or goes to a small device.

## The bake

A bake reads one chart, runs the portrayal, and writes the tiles of the chart to a PMTiles archive. Each bake thread does one chart, at the band of its compilation scale ([Scales and zoom levels](scales.md)).

```console
$ tile57 bake US5MD1MC.000 -o out
...
live structure -> out/
  1 per-chart directory(s) + partition.tpart (serve z 0..16)
```

The output folder has this structure:

| Path | Description |
|---|---|
| `out/US5MD1MC/US5MD1MC.pmtiles` | The archive: the tiles of the chart, and metadata with its coverage (M_COVR), its compilation scale, and its identity. |
| `out/US5MD1MC/US5MD1MC.pmtiles.sha` | The hash of the content of the archive. |
| `out/partition.tpart` | The ownership partition of the charts of the folder. |

The archive of the sample chart (1.4 MB) is smaller than its source file (1.5 MB). The tiles have the S-52 color tokens and the names of symbols, not pixels, so a client can change the palette and most of the mariner settings with no new bake.

The C API has these bake functions:

- `tile57_bake_tree` bakes an ENC_ROOT. It is incremental: it skips a chart whose archive is at least as new as its source files.
- `tile57_bake_zip` bakes the charts of a `.zip` file, with no extraction.
- `tile57_bake_chart_bytes` bakes one chart to archive bytes in memory.
- `tile57_bake_charts` and `tile57_bake_files` bake a list of charts in parallel.

## The ownership partition

Charts overlap. A harbor chart lies inside an approach chart, and two charts of the same scale can meet along a border. For each part of the ground in each band, the partition names the one chart that draws it:

1. A finer chart owns the ground of its M_COVR coverage. A coarser chart owns only the ground where no finer chart has coverage.
2. Between two charts of the same scale, the newer edition (the issue date of DSID) owns the overlap. The name of the chart decides between charts of the same date.
3. A chart owns no ground past its reach, which ends at most one zoom after its band. A much finer chart owns its ground from there on, also before its own band begins. The wide chart stays, larger, where no finer chart has coverage.

The compositor builds the partition from the coverage in the metadata of the archives. It saves the partition in `partition.tpart` beside the archives, and reads it again when the set of charts is the same. A host does not manage the file.

## The compositor

The compositor (`tile57_compose`) holds many open archives and gives the outputs of one chart:

| Output | C function |
|---|---|
| A composed tile | `tile57_compose_tile` |
| A PNG or a PDF of a view | `tile57_compose_png`, `tile57_compose_pdf` |
| A canvas or surface stream | `tile57_compose_canvas`, `tile57_compose_surface` |
| A GPU scene | `tile57_compose_gpu_scene` |
| The features under a point | `tile57_compose_query` |

For a tile, the compositor reads the tile of each chart that owns ground in it, clips each tile to the ground of its chart, and joins the results. The figures of light sectors stay whole: a chart adds them to a tile even where it owns no ground in that tile.

```console
$ tile57 compose-tile out 14 4711 6263 -o tile.mlt
...
served z14/4711/6263: 101882 bytes (raw MLT, owned=true) in 7.338 ms
```

A tile with no data is a usual result. `tile57_compose_tile` gives NULL, and the flag `owned` tells the two cases apart:

- `owned` is false: no chart owns the ground. The tile is open sea or land outside the library, and a host can cache it as empty.
- `owned` is true: a chart owns the ground and gave no data. This happens while a bake of that chart runs.

The compositor borrows the charts of `tile57_compose_open`: close the compositor before the charts. `tile57_compose_tree` opens the archives of a folder itself, and the compositor owns them.

## One chart alone

`tile57_chart` opens one archive with no composition. It gives the same outputs as the compositor, for one chart: `tile57_chart_tile`, `tile57_chart_png`, `tile57_chart_query`, and others. `tile57_chart_tile` gives the stored tiles of the archive with no change. A host with its own compositor uses it.
