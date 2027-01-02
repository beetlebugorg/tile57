# Portrayal and display settings

Portrayal is the step that decides how to draw each feature: its symbol, its color, its line style, and its text. tile57 runs the S-101 Portrayal Catalogue of the IHO for this step. The display settings of the mariner then select what shows. This page explains both, with renders of the sample chart.

## The S-101 Portrayal Catalogue

The catalogue is a set of Lua rule files, SVG symbols, line styles, area fills, and a color profile. The IHO publishes it with S-101. The build of tile57 embeds the release 2.1.0 of the catalogue from `vendor/S-101_Portrayal-Catalogue`, and has each of its rules in Zig. The tests run the Lua files of the IHO beside them, and compare each instruction.

For each feature, a rule writes portrayal instructions. `tile57 explore` shows them:

```console
$ tile57 explore US5MD1MC.000 --object 37
...
  2. S-101 portrayal instructions:
     raw: ScaleMinimum:29999;AlertReference:NavHazard;Hover:true;ViewingGroup:27010;DrawingPriority:24;DisplayPlane:UnderRadar;PointInstruction:BOYCAN11;...
```

For this buoy, the rule draws the symbol `BOYCAN11` and the text "by Lake Ogleton Buoy 7", in viewing group 27010, at draw priority 24. The engine turns the instructions into draw calls ([Rendering](../rendering.md)).

The S-101 symbology replaces the S-52 presentation library of S-57. The display rules of S-52 still apply: the palettes, the display categories, the viewing groups, and the safety contour.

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

The fields `display_base`, `display_standard`, and `display_other` of `tile57_mariner` set the categories. `tile57_mariner_defaults` turns on Base and Standard. The CLI renders turn on Other too, and `--no-other` turns it off.

The soundings have their own switch, `soundings`, because a mariner often wants them with the category Standard: 0 follows the category Other, 1 shows them, and 2 hides them. On the CLI, `--soundings` and `--no-soundings` set it.

| Standard with no soundings | Standard and Other |
|---|---|
| ![Standard](../img/gen/annapolis-standard.png) | ![All categories](../img/gen/annapolis-soundings.png) |

## Depths and contours

The mariner sets four depths, in meters:

| Field | CLI option | Default | Effect |
|---|---|---|---|
| `shallow_contour` | `--shallow` | 2 | The border between the shallow and the very shallow water colors. |
| `safety_contour` | `--safety` | 30 | The safety contour: a thick line, and the border between the safe and the unsafe water colors. |
| `deep_contour` | `--deep` | 30 | The border between the medium and the deep water colors. |
| `safety_depth` | `--safety-depth` | 30 | The depth at which a sounding changes from bold (shallower) to faint (deeper), and the symbol of a danger from DANGER01 to DANGER02. |

The defaults are the start values of the S-101 Portrayal Catalogue.

> [!IMPORTANT]
> **Release 0.4.0, which Homebrew installs, has other defaults:** a safety contour and a safety depth of 10 m, four water colors, and symbolized boundaries. It does not know `--four-shades` and `--symbolized`. So set the safety contour of your boat yourself, in each version.

`four_shade_water` (`--four-shades`, default off) uses four water colors in place of two. `depth_unit` sets meters or feet (`--feet`). This render has the safety contour at 5 m and depths in feet:

![The sample chart with a safety contour of 5 m and depths in feet](../img/gen/annapolis-safety-5-feet.png)

A render of a raw chart runs the rules with these values, as an ECDIS does. A baked archive has the results of the rules at the bake. The style and the renderers change the parts that the tiles keep as fields: the water colors from `drval1` and `drval2`, the safety contour from the layer `safety_contour`, and the soundings in meters and in feet.

An obstruction, a wreck, or an underwater rock at or above the safety contour, in water that is safe, shows as an isolated danger (symbol ISODGR01) in the category Base. The bake keeps each result of these rules, so a baked archive and the style select the symbol with the safety contour of the mariner too ([Dangers](../tile-schema.md#dangers)). `show_isolated_dangers_shallow` shows the symbol for the dangers in unsafe water too, with the category Standard on or off. It is on by default, and `--no-shallow-dangers` turns it off.

## Other settings

| Field | CLI option | Effect |
|---|---|---|
| `boundary_style` | `--plain`, `--symbolized` | Plain or symbolized boundaries of areas. The default is plain. |
| `simplified_points` | `--simplified` | Simplified symbols in place of the symbols of the paper chart. |
| `text_names`, `text_other`, `show_light_descriptions` | `--no-names`, `--no-other-text`, `--no-light-text` | The groups of text. |
| `official_text` | `--official-text` | The labels as the S-101 rules write them (`by Six`, `S`), in place of the readable form (`Six`, `sand`). |
| `shallow_pattern` | `--shallow-pattern` | The pattern `DIAMOND1` on each depth area that is not deeper than the safety contour. The default is off. |
| `data_quality` | `--dq` | The overlay of the quality of the data: the patterns of M_QUAL, and the "?" (LOWACC01) at an object whose position has a low accuracy. |
| `date_view` | `--date` | The day of the display. The objects outside their dates hide, such as a buoy of the summer in January. |
| `preferred_language` | `--language` | The language of names, as an ISO 639-2 code. |
| `size_scale` | `--scale` | The physical size of symbols and text. |
| `chart_over_image` | `--over-image` | Removes the fills of water and land over a raster image. |

| Data quality | Chart over image |
|---|---|
| ![Data quality overlay](../img/gen/annapolis-dq.png) | ![Chart over image, with a transparent background](../img/gen/annapolis-over-image.png) |

The reference of [`tile57_mariner_defaults`](https://beetlebug.org/tile57/reference/tile57_mariner_defaults/) and of [`tile57 png`](https://beetlebug.org/tile57/reference/tile57-png/) give each field and option.
