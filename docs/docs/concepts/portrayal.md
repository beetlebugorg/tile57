# Portrayal and display settings

Portrayal is the step that decides how to draw each feature: its symbol, its color, its line style, and its text. tile57 runs the S-101 Portrayal Catalogue of the IHO for this step. The display settings of the mariner then select what shows. This page explains both, with renders of the sample chart.

## The S-101 Portrayal Catalogue

The catalogue is a set of Lua rule files, SVG symbols, line styles, area fills, and a color profile. The IHO publishes it with S-101. The build of tile57 embeds the release 2.1.0 of the catalogue from `vendor/S-101_Portrayal-Catalogue`, and runs the rules with no change in embedded Lua 5.4.

For each feature, a rule writes portrayal instructions. `tile57 explore` shows them:

```console
$ tile57 explore US5MD1MC.000 --object 37
...
  2. S-101 portrayal instructions:
     raw: ScaleMinimum:29999;AlertReference:NavHazard;Hover:true;ViewingGroup:27010;DrawingPriority:24;DisplayPlane:OverRadar;PointInstruction:BOYCAN11;...
```

For this buoy, the rule draws the symbol `BOYCAN11` and the text "by Lake Ogleton Buoy 7", in viewing group 27010, at draw priority 24. The engine turns the instructions into draw calls ([Rendering](../rendering.md)).

The S-101 rules take the place of the lookup tables and symbols of S-52, for S-57 charts too. What the mariner sets still works as S-52 says: the palettes, the display categories, the viewing groups, and the safety contour.

## The palettes

S-52 has three color schemes for the light on the bridge: day, dusk, and night. The tiles have color tokens, such as `DEPVS`, not RGB values. `colortables.json` gives the value of each token in each scheme, so one set of tiles shows in each palette.

| Day | Dusk | Night |
|---|---|---|
| ![Day](../img/gen/annapolis-day.png) | ![Dusk](../img/gen/annapolis-dusk.png) | ![Night](../img/gen/annapolis-night.png) |

```sh
tile57 png out --view -76.48,38.974,15 --size 800x600 --palette night -o night.png
```

The field `scheme` of `tile57_mariner` sets the palette in C. `tile57_mariner_image_dim` gives the dim factor for a raster image below the chart in each scheme.

## Display categories

S-52 puts each feature in a display category:

| Category | Content | Default |
|---|---|---|
| Base | The features that always show, such as the coastline, the safety contour, and isolated dangers. | On |
| Standard | The usual content of the chart, such as buoys, lights, and the boundaries of areas. | On |
| Other | The rest, such as spot soundings. | Off |

**Not each danger is in Base.** A danger deeper than the safety contour is in the category Other. A danger in water that is unsafe already is in Standard while `show_isolated_dangers_shallow` is on, and in Other when it is off. So a display with Base alone is not enough to navigate, and S-52 says so too.

The fields `display_base`, `display_standard`, and `display_other` of `tile57_mariner` set the categories. In an ECDIS a mariner cannot turn Base off. tile57 has the switch for programs with another purpose, so a chartplotter keeps it on. `tile57_mariner_defaults` turns on Base and Standard. The CLI renders turn on Other too, and `--no-other` turns it off.

The soundings have their own switch, `soundings`, because a mariner often wants them with the category Standard: 0 follows the category Other, 1 shows them, and 2 hides them. On the CLI, `--soundings` and `--no-soundings` set it.

| Standard with no soundings | Standard and Other |
|---|---|
| ![Standard](../img/gen/annapolis-standard.png) | ![All categories](../img/gen/annapolis-soundings.png) |

## Depths and contours

The mariner sets four depths, in meters:

| Field | CLI option | Default | Effect |
|---|---|---|---|
| `shallow_contour` | `--shallow` | 2 | The border between the shallow and the very shallow water colors. |
| `safety_contour` | `--safety` | 10 | The safety contour: a thick line, and the border between the safe and the unsafe water colors. It also decides which dangers are isolated dangers. |
| `deep_contour` | `--deep` | 30 | The border between the medium and the deep water colors. |
| `safety_depth` | `--safety-depth` | 10 | A sounding of this depth or less is bold, and a deeper one is faint. A danger of this depth or less has the symbol DANGER01, and a deeper one has DANGER02. |

> [!WARNING]
> **Ask the mariner for the safety contour.** The default is 10 m, and S-52 (3.2.2) says 30 m for a mariner who sets none. 10 m can be too little for a ship with a deep draft.

**The line on the chart can be deeper than the number.** A chart has only the contours that its producer drew, for example 5.4 m and 9.1 m. With a safety contour of 7 m, the thick line is the next deeper one, at 9.1 m. The water between 5.4 m and 9.1 m has the color of unsafe water, as a part of it can be shallower than 7 m. S-52 asks to tell the mariner when that happens. tile57 does not say it. When the chart has no deeper contour either, there is no thick line, and all the water has a color of unsafe water.

`four_shade_water` (default on) uses four water colors. `depth_unit` sets meters or feet (`--feet`). This render has the safety contour at 5 m and depths in feet:

![The sample chart with a safety contour of 5 m and depths in feet](../img/gen/annapolis-safety-5-feet.png)

A render of a raw chart runs the rules with these values, as an ECDIS does. A baked archive has the results of the rules at the bake. The style and the renderers change the parts that the tiles keep as fields: the water colors from `drval1` and `drval2`, the safety contour from the layer `safety_contour`, and the soundings in meters and in feet.

An obstruction, a wreck, or an underwater rock at or above the safety contour, in water that is safe, shows as an isolated danger (symbol ISODGR01) in the category Base. The bake keeps each result of these rules, so a baked archive and the style select the symbol with the safety contour of the mariner too ([Dangers](../tile-schema.md#dangers)). `show_isolated_dangers_shallow` shows the symbol for the dangers in unsafe water too, with the category Standard on or off. It is on by default, and `--no-shallow-dangers` turns it off.

## Other settings

| Field | CLI option | Effect |
|---|---|---|
| `show_full_sector_lines` | `--full-sectors` | Draws the limits of the sectors of a light to its nominal range, in place of short legs. |
| `boundary_style` | `--plain` | Plain or symbolized boundaries of areas. |
| `simplified_points` | `--simplified` | Simplified symbols in place of the symbols of the paper chart. |
| `text_names`, `text_other`, `show_light_descriptions` | `--no-names`, `--no-other-text`, `--no-light-text` | The groups of text. |
| `official_text` | `--official-text` | The labels as the S-101 rules write them (`by Six`, `S`), in place of the readable form (`Six`, `sand`). |
| `shallow_pattern` | `--shallow-pattern` | The pattern `DIAMOND1` on each depth area that is not deeper than the safety contour. The default is off. |
| `data_quality` | `--dq` | The overlay of the quality of the data (the patterns of M_QUAL). |
| `date_view` | `--date` | The day of the display. The objects outside their dates hide, such as a buoy of the summer in January. With no day, each object shows at each time of the year. |
| `preferred_language` | `--language` | The language of names, as an ISO 639-2 code. |
| `size_scale` | `--scale` | The physical size of symbols and text. |
| `chart_over_image` | `--over-image` | Removes the fills of water and land over a raster image. The water colors go too, and only the safety contour tells safe water from unsafe water. So the display must say that it is on. |

| Data quality | Chart over image |
|---|---|
| ![Data quality overlay](../img/gen/annapolis-dq.png) | ![Chart over image, with a transparent background](../img/gen/annapolis-over-image.png) |

The reference of [`tile57_mariner_defaults`](https://beetlebug.org/tile57/reference/tile57_mariner_defaults/) and of [`tile57 png`](https://beetlebug.org/tile57/reference/tile57-png/) give each field and option.
