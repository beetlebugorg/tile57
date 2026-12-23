# The bake and the compositor

A chart file is made for exchange between offices, not for a fast display. To draw one view from it, a program must read the full file, join the geometry, and run the drawing rules for each feature. A map does this work again for each movement of the view, on many charts.

tile57 does the slow work one time. The rule is "bake, then compose":

```text
harbor chart    ── bake ──►  archive ──┐
approach chart  ── bake ──►  archive ──┼── compose ──►  a tile, a picture, or a query
coastal chart   ── bake ──►  archive ──┘
   slow, one time for each edition          fast, for each request
```

This page explains the two steps, and the rule that selects a chart where several cover the same water.

## The bake

A bake reads one chart with its updates, runs the portrayal, and writes the map tiles of the chart to one file, an archive in the PMTiles format.

```console
$ tile57 bake US5MD1MC.000 -o out
...
live structure -> out/
  1 per-chart directory(s) + partition.tpart (serve z 0..16)
```

| Path | Description |
|---|---|
| `out/US5MD1MC/US5MD1MC.pmtiles` | The archive: the tiles, and metadata with the coverage of the chart, its scale, its identity, and the report of its updates. |
| `out/US5MD1MC/US5MD1MC.pmtiles.sha` | The hash of the content of the archive. |
| `out/partition.tpart` | The ownership partition of the folder. |

One archive for each chart keeps the work small. When an office updates one chart, only that chart bakes again.

A tile is one square of the map at one zoom. It has shapes and names, not pixels: "this area has the color `DEPVS`", "here is the symbol `BOYCAN11`". A client can therefore change to the night colors, or to another safety contour, with no new bake.

The archive of the sample chart has 1.57 MB, about the size of its source file (1.56 MB).

The C API has these functions:

- `tile57_bake_tree` bakes an ENC_ROOT. It is incremental: it skips a chart whose archive is at least as new as its source files.
- `tile57_bake_zip` bakes the charts of a `.zip` file, with no extraction.
- `tile57_bake_chart_bytes` bakes one chart to archive bytes in memory.
- `tile57_bake_charts` and `tile57_bake_files` bake a list of charts in parallel.

## The ownership partition

Charts overlap. The harbor chart of Annapolis lies on the ground of a chart of the Chesapeake Bay. Two charts drawn on top of each other give two coastlines and each buoy two times.

So for each part of the ground, one chart is the owner, and only the owner draws:

1. The finer chart owns the ground that it covers. The coarser chart owns the ground around it.
2. Between two charts of the same scale, the one with the newer issue date owns the overlap. With the same date, the name of the chart decides, so the result is always the same.

```text
 coastal chart 1:200,000            what the user sees
┌──────────────────────┐          ┌──────────────────────┐
│       ┌────────┐     │          │coastal┌────────┐     │
│       │ harbor │     │   ──►    │       │ harbor │     │
│       │1:12,000│     │          │       │  only  │     │
│       └────────┘     │          │       └────────┘     │
└──────────────────────┘          └──────────────────────┘
```

A chart is seldom a rectangle, and it states the area for which it has data. The compositor calculates the owners from these areas for each band ([Scales and zoom levels](scales.md#bands)). It saves the result in `partition.tpart`, and reads it again when the set of charts is the same. A host does not manage the file.

## The compositor

The compositor (`tile57_compose`) holds many open archives and works as one chart:

| Output | C function |
|---|---|
| A tile | `tile57_compose_tile` |
| A PNG or a PDF of a view | `tile57_compose_png`, `tile57_compose_pdf` |
| A canvas or surface stream | `tile57_compose_canvas`, `tile57_compose_surface` |
| A GPU scene | `tile57_compose_gpu_scene` |
| The features under a point | `tile57_compose_query` |

For a tile, it reads the tile of each chart that owns ground there, cuts each one at the border of its ground, and joins the parts:

```console
$ tile57 compose-tile out 14 4711 6263 -o tile.mlt
...
served z14/4711/6263: 114970 bytes (raw MLT, owned=true) in 6.405 ms
```

The colored arcs around a light are an exception. They stay whole, because half of an arc would show a wrong sector.

The compositor borrows the charts of `tile57_compose_open`, so close the compositor before the charts. `tile57_compose_tree` opens the archives of a folder itself, and then the compositor owns them.

## A tile with no data

An empty tile can mean two things, and a host must not mix them up. `tile57_compose_tile` gives NULL for both, and the flag `owned` tells them apart:

- `owned` is false: no chart covers the ground. A host can keep this tile as empty.
- `owned` is true: a chart covers the ground and gave no data, for example while its bake runs. Ask again later. Do not show it as open water.

## One chart alone

`tile57_chart` opens one archive with no composition. It gives the same outputs, for one chart: `tile57_chart_tile`, `tile57_chart_png`, `tile57_chart_query`, and others. `tile57_chart_tile` gives the stored tiles with no change. A host with its own compositor uses it.
