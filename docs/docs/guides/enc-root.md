# Bake a whole coast and keep it up to date

Here you turn all charts of the state of Maryland into one map, and then bring one chart up to date. The download is 31 MB, and the bake takes about 20 seconds.

![The Chesapeake Bay Bridge between Annapolis and Kent Island. Many charts meet here, and the picture shows one map](../img/chesapeake-bay-bridge.webp)

## Get the charts

NOAA gives out the charts of each state in one `.zip` file, and tile57 reads that file as it is. You unpack nothing:

```sh
curl -LO https://charts.noaa.gov/ENCs/MD_ENCs.zip
tile57 bake MD_ENCs.zip -o charts
```

For another state, put its two letters in place of `MD`. The file `All_ENCs.zip` in the same folder has every chart of NOAA.

The end of the output looks like this:

```console
CHART CANCELLED US5MD21M: the producer withdrew the chart, and the library leaves it out
...
live structure -> charts/
  119 per-chart directory(s) + partition.tpart (serve z 0..16)
```

**A withdrawn chart is no error.** An office can withdraw a chart, for example when new charts take its place. Its last update says so, and tile57 leaves it out of the map. So you can count more charts in the `.zip` file than in the last line.

Now look at the bridge over the bay:

```sh
tile57 png charts --view -76.43,38.965,12.6 --scale 1.3 --size 1600x1000 --no-other --no-soundings -o bay.png
```

You see one map. Behind it are harbor charts, approach charts, and coastal charts. At each place tile57 takes the most detailed one ([The bake and the compositor](../concepts/bake.md)).

## Bake a folder

Some offices give out a folder, and not a `.zip` file. The usual name of such a folder is `ENC_ROOT`. Give it to the same command:

```sh
tile57 bake ENC_ROOT -o charts
```

The bake looks for charts at any depth. A chart is a base file, `NAME.000`, with its updates beside it: `NAME.001`, `NAME.002`, and so on. The bake applies the updates in order.

> [!NOTE]
> Did you unzip many single charts into one folder? Then the file `CATALOG.031` in it comes from the last one, and it lists only that chart. `tile57 bake` is right all the same, as it looks at the files. `tile57 cells` and `tile57_enc_charts` believe the list, and write `CHART LOST` for each other chart. Delete `CATALOG.031` from such a folder.

## Bring one chart up to date

NOAA changes charts each week. A change comes as an update file or as a new edition, and in both cases the `.zip` file of that one chart has everything. Bake it into the folder that you have:

```sh
curl -LO https://charts.noaa.gov/ENCs/US5MD1MC.zip
tile57 bake US5MD1MC.zip -o charts
```

That takes less than a second. The bake replaces `charts/US5MD1MC/`, and the other charts stay as they are.

> [!NOTE]
> The last lines say `1 per-chart directory(s)`, as this run had one chart. Your other charts are still there. The file `partition.tpart` says which chart has which part of the ground. The next program that opens the folder sees that it does not fit any more, and works it out again.

Which charts have an update? NOAA lists the edition, the update number, and the date of each chart in [ENCProdCat.xml](https://charts.noaa.gov/ENCs/ENCProdCat.xml). `tile57 cells` prints the same three for a chart of yours. It reads a `.000` file or a folder, so unzip the chart first:

```console
$ unzip -q US5MD1MC.zip -d one
$ tile57 cells one/ENC_ROOT
[{"name":"US5MD1MC","scale":12000,"edition":"4","update":"6","issueDate":"20260820","agency":550,"bbox":[-76.5,38.925,-76.425,39]}]
```

### When an update is missing

Each update builds on the one before it. When one is missing, tile57 cannot use those after it, and says so on standard error:

```console
UPDATE NOT USED US5MD1MC.003: the update is missing
UPDATE NOT USED US5MD1MC.004: an update before it is missing or did not apply
```

> [!WARNING]
> The bake goes on, and the chart shows, but it lacks these changes. A new wreck can be one of them. Look for `UPDATE NOT USED` in the output, get the whole `.zip` file of that chart, and bake it again.

### Show the new chart in a running program

A program that has the folder open keeps the old charts. Open the folder a second time, change to the new compositor, and then close the old one.

## Take a chart away

Delete its folder, for example `charts/US5MD1MC/`. The compositor reads each archive that is in the folder, so a chart that is gone from the folder is gone from the map. A bake deletes nothing.

## Do it from your own program

`tile57 bake` bakes every chart that you give it. `tile57_bake_tree` of the C API bakes only what is new, so an app can call it at each start:

```c
uint32_t baked = 0;
tile57_bake_tree("ENC_ROOT", "charts", 2, NULL, NULL, &baked, &err);
```

The first run bakes everything, and a second run bakes nothing. When a new update is in the folder of a chart, the next run bakes that chart. `tile57_bake_zip` does the same for a `.zip` file, but a newer file bakes all of its charts again.

- **One folder in, the same folders out.** `ENC_ROOT/US5MD1MC/US5MD1MC.000` becomes `charts/US5MD1MC/US5MD1MC.pmtiles`.
- **You can stop it.** The call `progress` runs after each chart. When it gives false, the bake ends. The charts that are done stay, and the next run does the others.
- **The number 2 is the number of charts at one time.** Each one needs memory. `tile57 bake` has the option `-j N` for it, and takes half of your CPUs if you say nothing, but never more than 8. [Memory and speed](../concepts/performance.md) has the numbers.

[Use the C API in a C program](c-program.md) has a whole program around this call.
