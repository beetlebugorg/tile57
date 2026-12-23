# Bake an ENC_ROOT and update a chart

With this guide you turn a folder of charts into one library that renders and serves as one chart. Then you bring one chart of it up to date when its producer publishes an update. The examples use eight NOAA charts of the area of Annapolis.

## Get the charts

NOAA publishes each chart as a `.zip` file of an ENC_ROOT. Download the charts and unzip them into one folder:

```sh
for c in US5MD1MB US5MD1MC US5MD1MD US5MD1LC US5MD13M US5MD12M US4MD1DD US3EC08M; do
    curl -fsSL -o "$c.zip" "https://charts.noaa.gov/ENCs/$c.zip"
    unzip -q -o "$c.zip" -d enc
done
```

The result is `enc/ENC_ROOT/` with a folder for each chart. A folder has the base file `.000` and the update files `.001`, `.002`, and so on.

> [!NOTE]
> Each `.zip` file has its own `CATALOG.031`. The unzip of the next file replaces it, so the folder has the catalogue of the last chart only. `tile57 bake` finds the charts by a walk of the folder, so the bake is correct. `tile57 cells` and `tile57_enc_charts` use the list of the catalogue when it is present, and see only the charts that it lists. Delete `CATALOG.031` from a merged folder.

## Bake the ENC_ROOT

```console
$ tile57 bake enc/ENC_ROOT -o out
  scanned 8 chart(s), 41 file(s)
  [1/8] US5MD1MD
  ...
live structure -> out/
  8 per-chart directory(s) + partition.tpart (serve z 0..16)
```

The bake applies the updates of each chart in order. It writes one folder for each chart and the partition ([The bake and the compositor](../concepts/bake.md)). The CLI also bakes a `.zip` file with no extraction: `tile57 bake All_ENCs.zip -o out`.

Set the count of bake threads with `-j N`. Each thread holds the data of one chart, so the memory of the host sets the limit. The default is half the count of CPUs, at most 8. [Memory and speed](../concepts/performance.md) gives the time and the memory of this bake.

## Check the result

```console
$ tile57 cells enc/ENC_ROOT/US5MD1MC/US5MD1MC.000
[{"name":"US5MD1MC","scale":12000,"edition":"4","update":"6","issueDate":"20260820",...}]
$ tile57 compose-tile out 12 1177 1565 -o tile.mlt
...
opened 8 cell(s), partition built, in 11.7 ms (serve z 0..16)
served z12/1177/1565: 30677 bytes (raw MLT, owned=true) in 10.930 ms
```

## Update one chart

When NOAA publishes an update, the `.zip` file of the chart has the new update files, or a new edition with a new `.000`.

1. Unzip the new `.zip` file of the chart over the folder: `unzip -o US5MD1MC.zip -d enc`.
2. Bake that one chart into the same output folder:

   ```sh
   tile57 bake enc/ENC_ROOT/US5MD1MC/US5MD1MC.000 -o out
   ```

   The bake finds the update files next to the `.000` file. It replaces `out/US5MD1MC/` and leaves the other charts as they are. Look for the line `UPDATE NOT USED` on standard error. It names an update that is missing or that does not apply. The chart then lacks its changes, and all that come after them. This is the output when the folder has `.002` and no `.001`:

   ```text
   UPDATE NOT USED US5MD1MC.001: the update is missing
   UPDATE NOT USED US5MD1MC.002: an update before it is missing or did not apply
     [1/1] US5MD1MC
     ...
   ```

3. Open the output folder again in your application. The bake of one chart wrote a `partition.tpart` with that chart only. `tile57_compose_tree` finds that it does not match the set of charts, builds the partition again, and writes a new `partition.tpart`. The `tile57` program builds the partition on each run and leaves the file as it is.

A server that holds a compositor must open a new compositor to see the new archive. Open the new compositor, change to it, then close the old one.

## Bake again with the C API

`tile57 bake` bakes each chart on each run. `tile57_bake_tree` of the C API is incremental: it skips a chart whose archive is at least as new as its `.000` file and its updates. A host can call it on each start, or when a download completes:

```c
uint32_t baked = 0;
tile57_bake_tree("enc", "baked", 2, NULL, NULL, &baked, &err);
```

The program of [Use the C API in a C program](c-program.md) shows this:

```console
$ cp US5MD1MC.000 enc/US5MD1MC/          # the base file only
$ ./chart enc baked 2>/dev/null | sed -n 2p
baked 1 chart(s)
$ cp US5MD1MC.00[1-6] enc/US5MD1MC/      # the six updates arrive
$ ./chart enc baked 2>/dev/null | sed -n 2p
baked 1 chart(s)
$ ./chart enc baked 2>/dev/null | sed -n 2p
baked 0 chart(s)
```

`tile57_bake_tree` writes each archive at the relative path of its `.000` file: `enc/US5MD1MC/US5MD1MC.000` gives `baked/US5MD1MC/US5MD1MC.pmtiles`. The callback `progress` can stop a bake: return false. The charts that are done stay valid, and the next run continues with the rest.

## Remove a chart

Delete the folder of the chart from the output folder:

```sh
rm -r out/US5MD1MC
```

 A bake does not delete an archive whose source is gone, and the compositor reads each archive of the folder.
