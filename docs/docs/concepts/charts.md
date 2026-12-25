# Charts and cells

You give tile57 a file, and it finds out by itself what kind of chart that is. This page tells you which files it reads, and what is in them.

| Kind | Files | What you can do with it |
|---|---|---|
| S-57 chart | `.000` and its updates | See it, change its look, and ask what is at a place |
| S-101 chart | `.000` and its updates | The same |
| Raster chart | `.KAP`, `.mbtiles` | See it |

## S-57 charts

Hydrographic offices such as NOAA give out their electronic charts (ENC) in the format S-57 of the International Hydrographic Organization (IHO). One chart is a set of files:

| File | What is in it |
|---|---|
| `NAME.000` | The chart itself |
| `NAME.001`, `NAME.002`, ... | Its updates, in order |
| `CATALOG.031` | A list of the files that came together |
| `.TXT`, `.TIF` | Texts and pictures that the chart names, for example a caution |

A chart file has no picture in it. It has a list of things: here is a buoy, it is green, and this is its place. tile57 reads the list, applies the updates in order, and puts the shapes together.

The sample chart of our repository is `US5MD1MC`, the harbor of Annapolis:

```console
$ tile57 cells US5MD1MC.000
[{"name":"US5MD1MC","scale":12000,"edition":"4","update":"0","issueDate":"20240327","agency":550,"bbox":[-76.5,38.925,-76.425,39]}]
```

`scale` is the scale for which the office made the chart, 1:12,000. `agency` is the number of the office, and 550 is NOAA. An `update` of 0 says that this is the chart with no update.

> [!NOTE]
> The S-57 standard calls one chart at one scale a *cell*. These docs say *chart*. You meet the word *cell* in the commands `tile57 cell` and `tile57 cells`, and in their usage lines.

### See what is in a chart

`tile57 explore` prints the things of a chart. This asks for the buoys at the side of a channel, which S-57 calls `BOYLAT`:

```console
$ tile57 explore US5MD1MC.000 --class BOYLAT --no-resolve
26 feature(s)
...
[US5MD1MC.000 #37] BOYLAT (LateralBuoy)  prim=point objl=17 rcid=37 foid=22652189eee270f
  1. S-57 attributes:
     BOYSHP = 2
     CATLAM = 1
     COLOUR = 4
     OBJNAM = Lake Ogleton Buoy 7
...
```

Each thing in a chart is a *feature*. It has a class, such as `BOYLAT` for a buoy or `DEPARE` for an area of one depth. It is a point, a line, or an area. Its attributes say the rest: `COLOUR = 4` is green. Without `--class` you get all features, and without `--no-resolve` you also see how tile57 draws each of them.

To use the features in another program, write them as GeoJSON with `tile57 features`. `tile57_enc_features` does the same in C.

## S-101 charts

S-101 is the newer format of the IHO for the same purpose. Its files end with `.000` too. tile57 looks into the file, so you use the same commands for both. `tile57 s101` tells you which one you have:

```console
$ tile57 s101 US5MD1MC.000
US5MD1MC.000
  detected S-101: false
  (not a native S-101 dataset)
```

tile57 draws both kinds with the rules of S-101. An S-57 chart becomes an S-101 chart in memory first, as the IHO describes in S-65. A few things have no exact partner in S-101, and [Known limitations](../limitations.md#the-conversion-from-s-57-to-s-101) lists them.

## Raster charts

A raster chart is a picture of a chart, such as a scan of a paper chart. tile57 reads two kinds:

- BSB/KAP sheets, the format of the old raster charts of NOAA
- MBTiles files, for example satellite images

A picture has no buoys to ask for, only pixels. So you cannot tap it for an answer, and the depth of your boat changes nothing in it. [Raster charts](../raster-charts.md) has the details.

## Many charts

An office gives out many charts as one folder, usually with the name `ENC_ROOT`, or as a `.zip` file of such a folder. Each bake takes both:

```sh
tile57 bake ENC_ROOT -o charts
tile57 bake MD_ENCs.zip -o charts
```

[Bake a whole coast and keep it up to date](../guides/enc-root.md) does this with all charts of Maryland.
