# Memory and speed

tile57 holds only the data of the current work, and does the expensive work one time, at the bake. This page explains the model, and gives measurements on the sample chart.

## The model

- **The bake is the expensive step.** It parses the chart, runs the Lua rules for each feature, and encodes the tiles. It runs one time for each chart and edition.
- **A bake holds one chart.** Each bake thread holds the full data of one chart. Set the count of threads (`-j N`, or `workers` in C) from the memory of the host, not from its cores.
- **The compositor maps the archives into memory.** The kernel reads the pages of an archive when the compositor reads its tiles. A library of many charts does not go into memory.
- **A composed tile is cheap.** The compositor clips the stored tiles of the owners, with no portrayal.
- **A streaming open of an ENC_ROOT reads each chart on demand.** It reads the header of each chart for the index, and frees the bytes of a chart when it leaves the cache.
- **The caches go with their handle.** Close a chart or a compositor to free its caches. `tile57_trim_caches` frees the reclaimable caches of the GPU path, for a host that gets a memory warning from its OS.

## Measurements

The measurements below are on a desktop computer with a 4-core, 8-thread x86-64 CPU of 2015 (4.0 GHz), with the `tile57` program of `zig build` (ReleaseFast) on Linux. The input is the sample chart `US5MD1MC.000` (1.5 MB, 3,289 features). Each number is the wall time and the peak resident memory of one run of the program.

| Work | Command | Time | Peak memory |
|---|---|---|---|
| Bake the chart, one thread | `tile57 bake US5MD1MC.000 -o out -j 1` | 1.2 s | 71 MB |
| One composed tile (z14) | `tile57 compose-tile out 14 4711 6263` | 7 ms in the program, 0.01 s for the run | 12 MB |
| 16 composed tiles | `tile57 compose-tile out 14 4711 6263 --bench 4` | 2.5 ms for each tile | 22 MB |
| A view of the baked library, 1600×1200 PNG | `tile57 png out --view -76.48,38.974,15 --size 1600x1200` | 0.8 s | 62 MB |
| The same view from the raw chart | `tile57 png US5MD1MC.000 --view ...` | 1.1 s | 234 MB |
| The same view as a PDF | `tile57 pdf out --view ...` | 0.14 s | 63 MB |

The bake of three runs took 1.18 s to 1.30 s. The archive is 1.4 MB.

The view of the raw chart uses more memory than the view of the archive, because it parses the chart and runs the rules. Bake a chart one time, and render from the archive.

## An ENC_ROOT of eight charts

The second set is the eight NOAA charts of the sample of the live demo: the harbor of Annapolis and its approaches, from 1:12,000 to 1:200,000, with their updates (11 MB). The bake gives eight archives (8.6 MB).

| Work | Command | Time | Peak memory |
|---|---|---|---|
| Bake, one thread | `tile57 bake ENC_ROOT -o out -j 1` | 8.7 s | 240 MB |
| Bake, four threads (the default on this CPU) | `tile57 bake ENC_ROOT -o out` | 6.4 s | 242 MB |
| One composed tile (z12, from eight charts) | `tile57 compose-tile out 12 1177 1565` | 12 ms in the program, 0.03 s for the run | 12 MB |
| 16 composed tiles (z14) | `tile57 compose-tile out 14 4711 6263 --bench 4` | 5 ms for each tile | 31 MB |
| A view, 1600×1200 PNG (z12) | `tile57 png out --view -76.45,38.95,12 --size 1600x1200` | 1.5 s | 136 MB |

The peak memory of the bake comes from the largest chart, the coastal chart US3EC08M. More threads do not add much memory here, because the other charts are small. The default count of threads is half the count of CPUs, at most 8.

## Measure on your host

The commands below give the same numbers on your host. The bake and `compose-tile --bench` print their own times. For the peak memory, use the `time -v` program of GNU, or the equal tool of your OS.

```sh
tile57 bake US5MD1MC.000 -o out -j 1
tile57 compose-tile out 14 4711 6263 --bench 4
```
