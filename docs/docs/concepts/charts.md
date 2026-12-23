# Charts and cells

A road map shows where you can go. A nautical chart shows where you cannot. It gives the depth of the water, the rocks and wrecks below the surface, and the buoys and lights that mark a safe way. A ship that trusts a wrong chart can go aground.

A chart engine must therefore read all of the data, and say so when it cannot. This page tells what is in a chart file, and which files tile57 reads.

## What a chart looks like

![A creek with green and red buoys, depths in meters, and the names of the buoys](../img/gen/lake-ogleton-z16.png)

This is Lake Ogleton, a creek south of Annapolis, from the sample chart of the repository.

| In the picture | Meaning |
|---|---|
| Yellow-brown area | Land. |
| Blue area | Water. This creek is shallow, so it has one blue. Deeper water has a lighter blue. |
| Green area | Ground that is dry at low tide. |
| Small numbers | Soundings: the depth of the water at that point. The small second digit is tenths of a meter. |
| Short dark lines at the shore | Piers and other structures. |
| Brown dots with a bold name | Towns. |
| Thin gray lines in the water | Depth contours, which connect points of the same depth. |
| Green and red marks | Buoys. They mark the two sides of the channel. |

## A chart is a database

The file has no colors and no picture. It has *features*, as a geographic database has rows. Each feature has these parts:

- An object class: what it is. `BOYLAT` is a buoy at the side of a channel, and `DEPARE` is an area of water with a range of depths.
- A geometry: a point, a line, or an area.
- Attributes: its properties, such as a name or a color.

`tile57 explore` shows one feature. This is the buoy `Lake Ogleton Buoy 7` of the picture:

```console
$ tile57 explore US5MD1MC.000 --object 37
...
[US5MD1MC.000 #37] BOYLAT (LateralBuoy)  prim=point objl=17 rcid=37 foid=22652189eee270f
  1. S-57 attributes:
     BOYSHP = 2
     CATLAM = 1
     COLOUR = 4
     OBJNAM = Lake Ogleton Buoy 7
     ...
     SCAMIN = 29999
```

The attribute values are codes of the standard: `BOYSHP = 2` is the shape of a can, and `COLOUR = 4` is green. A separate step decides how the buoy looks ([Portrayal and display settings](portrayal.md)).

`tile57 features` writes the features of a set of classes as GeoJSON, for a program that needs the data and not a map. `tile57_enc_features` does the same in C.

## The kinds of charts

An electronic navigational chart (ENC) is an official chart of a hydrographic office, such as NOAA in the U.S. The International Hydrographic Organization (IHO) defines two formats for it. A raster chart is a third kind, with pictures only.

| Kind | Content | Start here |
|---|---|---|
| S-57 | Features, in the older format. Most ENCs of today have it. | [Bake an ENC_ROOT](../guides/enc-root.md), with the address of the NOAA charts |
| S-101 | Features, in the newer format of the S-100 family. | [Native S-101 charts](../limitations.md#native-s-101-charts). Few offices publish it today. |
| Raster | Pictures: satellite images, or scans of paper charts. | [Raster charts](../raster-charts.md) |

You do not have to tell tile57 the format. It finds the format from the content of the file, so each command and function reads S-57 and S-101 in the same way. The portrayal rules are S-101 rules. An S-101 chart goes straight to them. For an S-57 chart, tile57 converts each feature to S-101 first. [Known limitations](../limitations.md#the-conversion-from-s-57-to-s-101) gives the gaps of this conversion.

The S-57 standard calls one chart at one scale a *cell*. These docs say *chart*. The CLI uses *cell* in its usage lines and in the commands `tile57 cell` and `tile57 cells`.

## Files and updates

The sea floor changes and buoys move, so an office publishes corrections often. It does not send the full chart each time. A chart has a base file and a sequence of small update files:

| File | Description |
|---|---|
| `NAME.000` | The base file of a chart. |
| `NAME.001`, `NAME.002`, ... | The updates, which apply in this order. |
| `CATALOG.031` | The list of the files of an exchange set. |
| `.TXT`, `.TIF` | Text and pictures that features name. |

Keep the update files in the folder of the base file. tile57 finds them and applies them in order.

An update that is missing makes a chart old, and an old chart can lack a new wreck. tile57 opens such a chart with the updates that it can use, and reports each file that it did not use, with the reason. This is the output for a folder that has the second update and not the first:

```text
UPDATE NOT USED US5MD1MC.001: the update is missing
UPDATE NOT USED US5MD1MC.002: an update before it is missing or did not apply
```

A program gets the same report from `tile57_enc_report` for a source chart, and from `tile57_chart_report` for an archive. Show it to the user of the chart.

`tile57 cells` gives the identity of a chart:

```console
$ tile57 cells US5MD1MC.000
[{"name":"US5MD1MC","scale":12000,"edition":"4","update":"0","issueDate":"20240327","agency":550,"bbox":[-76.5,38.925,-76.425,39]}]
```

The sample chart is the harbor of Annapolis at 1:12,000, edition 4, from NOAA (agency 550).

## A folder of charts

One chart covers a small area at one scale. A region needs many charts, and offices publish them as a folder with the name `ENC_ROOT`. tile57 reads such a folder at any depth. `tile57 bake` also reads the `.zip` file of a NOAA download with no extraction:

```sh
tile57 cells ENC_ROOT          # the identity of each chart
tile57 bake ENC_ROOT -o out    # one archive for each chart
tile57 bake All_ENCs.zip -o out
```

[Scales and zoom levels](scales.md) tells why a region has several charts of the same water.
