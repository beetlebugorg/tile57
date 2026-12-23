# Portrayal and display settings

A chart file says "here is a green can buoy". It does not say how to draw one. Portrayal is the step that decides: the symbol, the color, the line style, and the text of each feature.

A chart engine does not choose its own look. A mariner who steps from one ship to another must find the same symbols, so the IHO publishes the drawing rules together with the format. tile57 runs these rules.

The mariner then has some settings: day or night colors, more or fewer details, and the depth that the ship needs. This page explains the rules first, and then the settings, with pictures of the sample chart.

## The rules

The rules are the S-101 Portrayal Catalogue of the IHO: a set of Lua files, SVG symbols, line styles, area fills, and colors. The release 2.1.0 of the catalogue is in the tile57 library, and its rules run with no change in embedded Lua 5.4. You install nothing for it.

For each feature, a rule writes portrayal instructions. `tile57 explore` shows them:

```console
$ tile57 explore US5MD1MC.000 --object 37
...
  2. S-101 portrayal instructions:
     raw: ScaleMinimum:29999;AlertReference:NavHazard;Hover:true;ViewingGroup:27010;DrawingPriority:24;DisplayPlane:UnderRadar;PointInstruction:BOYCAN11;...
```

Read this line as a small program for a pen:

| Instruction | Meaning |
|---|---|
| `ScaleMinimum:29999` | The coarsest scale of the buoy ([SCAMIN](scales.md#scamin)). |
| `ViewingGroup:27010` | The kind of feature. A host can hide a kind. |
| `DrawingPriority:24` | The order: a higher number draws later, on top. |
| `PointInstruction:BOYCAN11` | Draw this symbol at the position of the buoy. |

The rule also writes the text "by Lake Ogleton Buoy 7". tile57 shows it as "Lake Ogleton Buoy 7", because the readable form is the default (`official_text` below). The engine turns the instructions into draw calls ([Rendering](../rendering.md)).

The settings come from S-52, the older display standard of the IHO: the palettes, the display categories, the viewing groups, and the safety contour. They apply to the S-101 symbols too.

## The palettes

At night, a bright screen makes the eyes of the crew blind for the dark sea. So S-52 has three color schemes: day, dusk, and night. The tiles have color tokens, such as `DEPVS`, not RGB values. `colortables.json` gives the value of each token in each scheme, so one set of tiles shows in each palette.

| Day | Dusk | Night |
|---|---|---|
| ![Day](../img/gen/annapolis-day.png) | ![Dusk](../img/gen/annapolis-dusk.png) | ![Night](../img/gen/annapolis-night.png) |

```sh
tile57 png out --view -76.48,38.974,15 --size 800x600 --palette night -o night.png
```

The field `scheme` of `tile57_mariner` sets the palette in C. `tile57_mariner_image_dim` gives the dim factor for a raster image below the chart in each scheme.

## Display categories

A chart with all of its data is hard to read. S-52 puts each feature in one of three categories, so that a mariner can remove details and never loses the most important ones:

| Category | Content | Default |
|---|---|---|
| Base | The features that always show, such as the coastline, the safety contour, and isolated dangers. | On |
| Standard | The usual content of the chart, such as buoys, lights, and the boundaries of areas. | On |
| Other | The rest, such as spot soundings. | Off |

The fields `display_base`, `display_standard`, and `display_other` of `tile57_mariner` set the categories. `tile57_mariner_defaults` turns on Base and Standard. The CLI renders turn on Other too, and `--no-other` turns it off.

The soundings have their own switch, `soundings`, because a mariner often wants them with the category Standard: 0 follows the category Other, 1 shows them, and 2 hides them. On the CLI, `--soundings` and `--no-soundings` set it.

| Standard with no soundings | Standard and Other |
|---|---|
| ![Standard](../img/gen/annapolis-standard.png) | ![All categories](../img/gen/annapolis-soundings.png) |

## Depths and contours

This is the most important setting. A ship has a draft, the depth of its hull below the surface. Water that is safe for a sailboat is not safe for a tanker, so the chart cannot know which water is safe. The mariner says it: the *safety contour* is the border between the water that the ship can use and the water that it must not use.

| Safety contour 10 m (default) | Safety contour 5 m |
|---|---|
| ![The harbor of Annapolis, with all water in the two shallow colors](../img/gen/annapolis-safety-10.png) | ![The same harbor, with the deeper water in a lighter color inside a thick line](../img/gen/annapolis-safety-5.png) |

The chart and the view are the same. On the left, all of the water of this view is unsafe for a ship that needs 10 m. On the right, the lighter areas inside the thick line are safe for a ship that needs 5 m.

The thick line is not at 5 m. A chart has only the contours that its producer drew, and this one has them at 0, 1.8, 3.6, 5.4, and 9.1 m. tile57 takes the next deeper one, 5.4 m, so the result is on the safe side.

The mariner sets four depths, in meters:

| Field | CLI option | Default | Effect |
|---|---|---|---|
| `shallow_contour` | `--shallow` | 2 | The border between the two colors of unsafe water. |
| `safety_contour` | `--safety` | 10 | The safety contour: a thick line, and the border between the safe and the unsafe colors. |
| `deep_contour` | `--deep` | 30 | The border between the two colors of safe water. |
| `safety_depth` | `--safety-depth` | 10 | A sounding at this depth or less is bold, and a deeper one is faint. It also selects between two symbols of a danger. |

`four_shade_water` (default on) uses these four water colors. With it off, there are two: safe and unsafe. `depth_unit` shows the depths in meters or in feet (`--feet`). The settings stay in meters:

![The sample chart with a safety contour of 5 m and depths in feet](../img/gen/annapolis-safety-5-feet.png)

You do not bake again for these settings. The tiles keep the depths as fields, and the style and the renderers select the colors and the lines when they draw.

### Isolated dangers

A rock in safe water is the worst surprise: all of the water around it looks good. An obstruction, a wreck, or an underwater rock that is not deeper than the safety contour, in water that is safe, has its own symbol, `ISODGR01`. It is in the category Base, so no category setting hides it. The bake keeps each result of this rule, so an archive and the style follow the safety contour of the mariner too ([Dangers](../tile-schema.md#dangers)). `show_isolated_dangers_shallow` also shows the symbol for the dangers in unsafe water, with the category Standard on or off. It is on by default, and `--no-shallow-dangers` turns it off.

## Other settings

The mariner settings are the C type `tile57_mariner`. These are the usual ones:

| Field | CLI option | Effect |
|---|---|---|
| `boundary_style` | `--plain` | Plain or symbolized boundaries of areas. |
| `simplified_points` | `--simplified` | Simplified symbols in place of the symbols of the paper chart. |
| `text_names`, `text_other`, `show_light_descriptions` | `--no-names`, `--no-other-text`, `--no-light-text` | The groups of text. |
| `official_text` | `--official-text` | The labels as the S-101 rules write them (`by Six`, `S`), in place of the readable form (`Six`, `sand`). |
| `shallow_pattern` | `--shallow-pattern` | The pattern `DIAMOND1` on each depth area that is not deeper than the safety contour. The default is off. |
| `data_quality` | `--dq` | The overlay of the quality of the data (the patterns of M_QUAL). |
| `preferred_language` | `--language` | The language of names, as an ISO 639-2 code. |
| `size_scale` | `--scale` | The physical size of symbols and text. |
| `chart_over_image` | `--over-image` | Removes the fills of water and land over a raster image. |

| Data quality | Chart over image |
|---|---|
| ![Data quality overlay](../img/gen/annapolis-dq.png) | ![The chart with no fills of land and water, for use over an image](../img/gen/annapolis-over-image.png) |

The reference of [`tile57_mariner_defaults`](https://beetlebug.org/tile57/reference/tile57_mariner_defaults/) and of [`tile57 png`](https://beetlebug.org/tile57/reference/tile57-png/) give each field and option.
