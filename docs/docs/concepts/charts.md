# Charts and cells

tile57 reads three kinds of charts: S-57 charts, S-101 charts, and raster charts. This page tells how the engine finds the kind of a chart, and what it reads from each file.

## S-57 charts

S-57 is the transfer standard of the IHO for digital hydrographic data. An S-57 ENC is a set of files:

| File | Description |
|---|---|
| `NAME.000` | The base file of a chart. |
| `NAME.001`, `NAME.002`, ... | The sequential updates of the chart. |
| `CATALOG.031` | The catalogue of an exchange set: the list of its files. |
| `.TXT`, `.TIF` | Text and pictures that features name (attributes TXTDSC, NTXTDS, and PICREP). |

The S-57 standard calls one chart at one compilation scale a *cell*. These docs say *chart*. The CLI uses *cell* in its usage lines and in the commands `tile57 cell` and `tile57 cells`.

A file of S-57 has records in the ISO/IEC 8211 format. The engine reads the records, applies the updates in order, and builds the features and their geometry from the vector topology.

```console
$ tile57 cells US5MD1MC.000
[{"name":"US5MD1MC","scale":12000,"edition":"4","update":"0","issueDate":"20240327","agency":550,"bbox":[-76.5,38.925,-76.425,39]}]
```

The sample chart of the repository is `US5MD1MC`: the harbor of Annapolis, at 1:12,000, edition 4, from NOAA (agency 550).

## S-101 charts

S-101 is the ENC product specification of the S-100 framework of the IHO. A native S-101 dataset also uses ISO/IEC 8211, with the encoding of S-100 Part 10a. The engine finds the format from the record schema of the file, so each command and function reads both formats. `tile57 s101` tells whether a file is a native S-101 dataset:

```console
$ tile57 s101 US5MD1MC.000
US5MD1MC.000
  detected S-101: false
  (not a native S-101 dataset)
```

The S-101 Portrayal Catalogue draws S-101 features. For an S-57 chart, the engine converts each feature to the S-101 model first, with the guidance of IHO S-65. [Known limitations](../limitations.md#the-conversion-from-s-57-to-s-101) gives the gaps of this conversion.

## Raster charts

A raster chart is a chart of pictures. The engine reads two kinds:

- MBTiles files, such as satellite images.
- BSB/KAP sheets, the raster navigational charts (RNC) of NOAA.

A raster chart has no features, so it has no portrayal and no pick. [Raster charts](../raster-charts.md) gives the details.

## An ENC_ROOT

An ENC_ROOT is a folder of charts, at any depth. NOAA publishes the charts of a region as a `.zip` file of such a folder. The engine reads an ENC_ROOT in place, and also reads a `.zip` file with no extraction:

```sh
tile57 cells ENC_ROOT          # the metadata of each chart
tile57 bake ENC_ROOT -o out    # one archive for each chart
tile57 bake All_ENCs.zip -o out
```

## The features

Each S-57 feature has an object class, such as `BOYLAT` (lateral buoy) or `DEPARE` (depth area), a primitive (point, line, or area), and attributes. `tile57 explore` shows the S-57 data, the S-101 class, and the portrayal of each feature:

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

`tile57 features` writes the features of a set of classes as GeoJSON, and `tile57_enc_features` does the same in C.
