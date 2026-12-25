# Bake an ENC_ROOT and update a chart

This guide bakes a full set of charts, then brings one chart up to date when its producer publishes an update. The examples use five NOAA charts of the area of Annapolis.

## Get the charts

NOAA publishes each chart as a `.zip` file of an ENC_ROOT. Download the charts and unzip them into one folder:

```sh
for c in US5MD1MB US5MD1MC US5MD1MD US5MD1LC US4MD1DD; do
    curl -fsSL -o "$c.zip" "https://charts.noaa.gov/ENCs/$c.zip"
    unzip -q -o "$c.zip" -d enc
done
```

If `curl` cannot reach `charts.noaa.gov`, use the sample chart of the repository, `bindings/go/testdata/US5MD1MC.000`. Each step of this page works with it, but one chart does not show how charts join.

The result is `enc/ENC_ROOT/` with a folder for each chart. A folder has the base file `.000` and the update files `.001`, `.002`, and so on.

> [!NOTE]
> Each `.zip` file has its own `CATALOG.031`. The unzip of the next file replaces it, so the folder has the catalogue of the last chart only. `tile57 bake` finds the charts by a walk of the folder, so the bake is correct. `tile57 cells` and `tile57_enc_charts` use the list of the catalogue when it is present, and see only the charts that it lists. Delete `CATALOG.031` from a merged folder.

## Bake the ENC_ROOT

```console
$ tile57 bake enc/ENC_ROOT -o out
  scanned 5 chart(s), 25 file(s)
  [1/5] US5MD1MB
  ...
live structure -> out/
  5 per-chart directory(s) + partition.tpart (serve z 0..16)
```

A producer can withdraw a chart, and its `.zip` file can still be there. The bake then prints `CHART CANCELLED NAME` and leaves the chart out: the count is smaller than your list. Remove the chart, and get the ones that replace it.

The bake applies the updates of each chart in order. It writes one folder for each chart and the partition ([The bake and the compositor](../concepts/bake.md)). The CLI also bakes a `.zip` file with no extraction: `tile57 bake All_ENCs.zip -o out`.

Set the count of bake threads with `-j N`. Each thread holds the data of one chart, so the memory of the host sets the limit. The default is half the count of CPUs, at most 8. [Memory and speed](../concepts/performance.md) gives the time and the memory of this bake.

## Check the result

```console
$ tile57 cells enc/ENC_ROOT/US5MD1MC/US5MD1MC.000
[{"name":"US5MD1MC","scale":12000,"edition":"4","update":"6","issueDate":"20260820",...}]
$ tile57 compose-tile out 12 1177 1565 -o tile.mlt
...
opened 5 cell(s), partition built, in 10.7 ms (serve z 0..16)
served z12/1177/1565: 56678 bytes (raw MLT, owned=true) in 8.594 ms
```

## Update one chart

When NOAA publishes an update, the `.zip` file of the chart has the new update files, or a new edition with a new `.000`.

1. Unzip the new `.zip` file of the chart over the folder: `unzip -o US5MD1MC.zip -d enc`.
2. Bake that one chart into the same output folder:

   ```sh
   tile57 bake enc/ENC_ROOT/US5MD1MC/US5MD1MC.000 -o out
   ```

   The bake finds the updates of the chart. It replaces `out/US5MD1MC/` and leaves the other charts as they are. A line `UPDATE NOT USED` on standard error names an update that is missing or that does not apply: the chart then lacks its changes, and all that come after them.

3. Open the output folder again in your application. The compositor finds that `partition.tpart` does not match the set of charts. It builds the partition again and writes a new `partition.tpart`.

A server that holds a compositor must open a new compositor to see the new archive. Open the new compositor, change to it, then close the old one.

## Updates in folders of their own

Some chart offices give each edition a folder, and in it each update a folder, with the numbers for names:

```text
ENC_ROOT/GB/GB5X01SW/1/0/GB5X01SW.000    edition 1, the base file
ENC_ROOT/GB/GB5X01SW/1/1/GB5X01SW.001    its first update
ENC_ROOT/GB/GB5X01SW/1/2/GB5X01SW.002    its second update
```

tile57 finds these updates too, in a folder and in a `.zip` file. The rule: when the folder of the `.000` file has a number of one to three digits for its name, the numbered folders beside it count. A folder with a `.000` file of another edition does not count: it belongs to that edition. Keep the folders as the chart office made them.

An update in any other place is not in the chart. The bake then writes a line for it:

```text
UPDATE NOT USED week-52/GB/GB5X01SW/1/3/GB5X01SW.003: the base chart (.000) is not in its folder
```

This happens when you unzip a set of updates into a new folder. Unzip it over the folder that has the `.000` files.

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

Delete the folder of the chart from the output folder, for example `out/US5MD1MC/`. A bake does not delete an archive whose source is gone, and the compositor reads each archive of the folder.
