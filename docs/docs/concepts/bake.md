# The bake and the compositor

A chart file says what is there, and not how it looks. To draw it, tile57 applies thousands of lines of rules. A map that moves under your finger cannot wait for that.

So tile57 does the slow part one time. This is the **bake**: it reads a chart, applies the rules, and saves the result as tiles in one file, the *archive*. The fast part comes when you ask for a place on the map. This is the **compositor**: it takes the archives of all charts that touch this place and makes one tile.

## The bake

```console
$ tile57 bake US5MD1MC.000 -o out
...
live structure -> out/
  1 per-chart directory(s) + partition.tpart (serve z 0..16)
```

| Path | What it is |
|---|---|
| `out/US5MD1MC/US5MD1MC.pmtiles` | The archive: the tiles of this chart, the ground that it covers, its scale, and its edition |
| `out/US5MD1MC/US5MD1MC.pmtiles.sha` | A hash of the archive, to see whether it changed |
| `out/partition.tpart` | Which chart has which part of the ground |

The texts and pictures that a chart names are in its folder too.

**Each chart has its own archive.** An office changes one chart, and you bake that one. The others stay ([Bake a whole coast and keep it up to date](../guides/enc-root.md)).

**An archive is about as large as its chart.** The sample chart has 1.6 MB, and so has its archive.

**One bake is enough for day and for night.** A tile has the name of a color and the name of a symbol, and no pixels. So you change the palette or the depth of your boat, and the map follows with no new bake.

A chart is not baked for every zoom, but for those at which it is of use. [Scales and zoom levels](scales.md) explains which these are.

From C, take the call that fits what you have:

| You have | Call |
|---|---|
| A folder with charts | `tile57_bake_tree`. It leaves out what is done already |
| A `.zip` file with charts | `tile57_bake_zip`. You unpack nothing |
| A list of files | `tile57_bake_files` |
| One chart in memory | `tile57_bake_chart_bytes` |
| Many charts in memory | `tile57_bake_charts` |

## Which chart shows at a place

Charts overlap. A harbor chart lies in the middle of a coastal chart, and both have the pier, one with more detail. Only one of them may draw it, or you see each buoy twice. Two rules decide:

1. **The chart with the most detail wins.** The coastal chart draws only what is around the harbor chart.
2. **Between two charts of the same scale, the newer one wins.** If both have the same date, their names decide, so the result is always the same.

A chart draws only where its office says that it has data. The gaps in a chart belong to the next one.

A withdrawn chart is not on the map at all. Its archive can still be in the folder, and the compositor leaves it out.

tile57 works this out for all charts together, and calls the result the *partition*. For a large library that takes a moment, so it is saved in `partition.tpart`. When you add, change, or delete a chart, the compositor sees that the file does not fit any more, and makes it again. You never have to touch this file.

## The compositor

The compositor (`tile57_compose`) opens many archives and behaves like one chart:

| You want | Call |
|---|---|
| A tile | `tile57_compose_tile` |
| A picture or a page to print | `tile57_compose_png`, `tile57_compose_pdf` |
| To draw it with your own code | `tile57_compose_canvas`, `tile57_compose_surface` |
| Data for a graphics card | `tile57_compose_gpu_scene` |
| To know what is at a point | `tile57_compose_query` |

For a tile, it reads the tile of each chart that has ground there, cuts each one at its border, and joins them:

```console
$ tile57 compose-tile out 14 4711 6263 -o tile.mlt
...
served z14/4711/6263: 122094 bytes (raw MLT, owned=true) in 8.402 ms
```

One thing is not cut at the border: the colored arcs that show from where you see a light. They stay whole.

### A place with no tile

Often there is no tile, and that is no error. `tile57_compose_tile` then gives NULL, and the flag `owned` says why:

- **`owned` is false:** none of your charts has this place. You can remember it as empty.
- **`owned` is true:** a chart has this place, and its data is not there yet, for example while its bake runs. Ask again later, and do not remember it as empty.

### Who closes what

`tile57_compose_open` uses the charts that you opened, so close the compositor first and then the charts. `tile57_compose_tree` opens the archives of a folder by itself, and closing the compositor closes them too.

## One chart alone

Do you want to see one chart as its office made it, with nothing around it? Open its archive with `tile57_chart_open`. It has the same calls as the compositor, such as `tile57_chart_tile`, `tile57_chart_png`, and `tile57_chart_query`.
