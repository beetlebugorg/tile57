# The adapter contract

The cases in `spec/` name no engine. An adapter connects them to one system under test. A runner loads the DSL (`lib/spec.tcl`), one adapter, and the cases.

## The steps of a case

1. **Build.** The system under test turns the test cell (an S-57 `.000` file) into its output. The format of the output is free: tiles, a style, pictures, or a structure in memory.
2. **Read.** The adapter reads that output.
3. **Check.** The case asks questions, and compares the answers in the terms of the specifications.

## The levels

Each case has one level. Each adapter gives the levels that it answers.

| Level | The question |
|---|---|
| `data` | Does the output keep the feature class, the attributes, and the geometry? |
| `portrayal` | Which symbol, line style, area fill, colour token, and text does the display show, at which scale? |
| `pixels` | Does the picture match the reference picture? |

A case can also need an extra question:

| Question | Meaning |
|---|---|
| `ids` | The features by ID. Only an engine that keeps the feature IDs answers it. |

The result of a case is `pass`, `fail`, `skip` (the case needs data that is not there), or `n/a` (the adapter does not answer the level or the question). `n/a` is not a failure.

## The verbs

An adapter gives these verbs in the Tcl namespace `::adapter`. Each answer is plain data: a list of dicts, with the same names in JSON.

| Verb | Answer |
|---|---|
| `levels` | The list of levels and extra questions that the adapter answers. |
| `fields` | The list of the fields of a display item that the adapter fills. |
| `reset` | Nothing. The adapter forgets the cell and the settings of the last case. |
| `build PATH` | Nothing. The system turns the cell at PATH into its output. |
| `mariner DICT` | Nothing. The mariner settings for the next answers. |
| `display LON LAT SCALE` | The display items at the position, at the scale 1:SCALE, in drawing order. |
| `data LON LAT SCALE` | The features at the position: `{class ACRONYM prim P attrs DICT}`. |
| `features` | `ids` only: each feature as `{id ID class ACRONYM prim P attrs DICT}`. |
| `portray ID` | `ids` only: the S-101 drawing instructions of a feature, as `{KEY VALUE}` pairs in order. |

The mariner settings use the names of the context parameters of the S-101 Portrayal Catalogue: `SafetyContour`, `SafetyDepth`, `ShallowContour`, `DeepContour`, `SafetyHeight`, `FourShades`, `PlainBoundaries`, `SimplifiedSymbols`, `RadarOverlay`, `FullLightLines`, `IgnoreScaleMinimum`, and `ShallowWaterDangers`. A flag is `true` or `false`.

### A display item

| Key | Value |
|---|---|
| `kind` | `fill`, `pattern`, `symbol`, `line`, or `text`. |
| `id` | The symbol, line style, or area fill ID of the catalogue. `simple` for a simple line style. The text for a text item. Empty for a fill. |
| `color` | The colour tokens (for example `DEPVS`) of a fill, a simple line, or a text: a list. An adapter that knows the token gives one. An adapter that sees only the RGB gives each token of the palette with that RGB. |
| `viewingGroup` | The viewing group of the item. |
| `priority` | The drawing priority. Items with a higher priority are drawn later. |
| `plane` | `UnderRadar` or `OverRadar`. |
| `class` | The S-57 class acronym of the feature. |
| `order` | The drawing order of the items at the position, from 0. |

### The fields

An adapter fills only the fields that its output shows, and `fields` names them. The rules for a case:

- A case that reads a field that the adapter does not fill (`dict get ITEM FIELD`) is `n/a`, not a failure.
- In `pick` and `shows`, a key that the adapter does not fill does not filter. The case notes "not checked: KEY". The summary of each suite counts these passes (`not fully checked`, and `unchecked` in JSON), so that a weak pass is visible.
- A `color` key matches when its token is one of the tokens of the item.

### The mariner settings

The settings of the case go to the build of the system. The build runs at the first question after `cell` and `mariner`, once for each cell and settings in a run. A build program gets the settings in the environment variable `SPEC_MARINER`: a JSON object with the names of the context parameters, or `{}` for the defaults. An adapter in another process gets the same object in the `mariner` key of its `build` request. A pipeline that ignores the settings fails the cases that set them, and that result is true: the output does not follow the settings.

## An adapter in another process

An adapter can be a program in another language. The runner starts the program, and sends one JSON request for each line on its standard input. The program writes one JSON response for each line on its standard output.

The first request is the handshake:

```json
{"verb": "levels"}
{"levels": ["data", "portrayal"], "fields": ["kind", "id", "color"]}
```

`fields` is optional: with no `fields`, the program fills each field. The runner sends `build` at the first question after `cell`, with the mariner settings of the case.

The other requests have the verb and its arguments:

```json
{"verb": "build", "path": "/abs/US5MD1MC.000", "out": "/tmp/run1", "mariner": {"SafetyContour": 10, "FourShades": true}}
{"verb": "display", "lon": -76.4607, "lat": 38.9659, "scale": 12000}
{"items": [{"kind": "fill", "id": "", "color": "DEPMS", "viewingGroup": "13030", "priority": "3", "plane": "UnderRadar", "class": "DEPARE"}]}
```

A response with an `error` key is an error of the case:

```json
{"error": "no feature at the position"}
```

When the system needs a separate build program, the runner gets it with `--build CMD`. The runner runs `CMD CELL OUTDIR` once for each cell and settings, with the settings in `SPEC_MARINER`. It gives `OUTDIR` to the adapter in the `out` key.

The runner of tile57 has three adapters:

- `--adapter tile57`: tile57 in the same process.
- `--adapter exec:CMD`: a program in another process. The runner starts CMD with the shell, makes the handshake, and sends each verb to it.
- `--adapter maplibre`: MapLibre output from any pipeline (below).

The test of the adapter in another process is in `tools/spec/test/`: a fake adapter program that answers from fixed data, a fake build program, and the cases. Run it with:

```sh
zig build spec -- --adapter "exec:tclsh tools/spec/test/fake-adapter.tcl" \
    --build tools/spec/test/fake-build.sh tools/spec/test/exec-cases.tcl
```

## The MapLibre profile

The MapLibre adapter tests MapLibre output the way a MapLibre client draws it, whatever the pipeline that made it. The build program writes OUTDIR/style.json and the tile sources that the style names: a PMTiles source (`pmtiles://NAME`, the file NAME in OUTDIR), or a z/x/y source (a `tiles` template, relative to OUTDIR). The adapter reads the style and the tiles, and evaluates the style at the position of the case. It uses no GPU and no window.

The view: a scale 1:SCALE is the zoom log2(559082264.028 / SCALE) - 1, with tiles of 512 px (zoom 0 is one tile of 512 px). A point or a line is at the position when it is within 4 px.

The adapter answers the level `portrayal`, and fills the fields `kind`, `id`, `color`, and `order`. A MapLibre style has no viewing group, plane, or class, and its drawing order is the order of the layers, not a drawing priority.

The one rule of the profile: **sprite names are S-101 IDs.** The `id` of a symbol is its evaluated `icon-image`, and the `id` of a pattern is its evaluated `fill-pattern` or `line-pattern`. A pipeline that names its sprites otherwise fails the cases on those IDs.

The other fields:

- `kind`: a fill layer gives `fill`, or `pattern` with a `fill-pattern`. A line layer gives `line`. A symbol layer gives `symbol` for its `icon-image` and `text` for its `text-field`.
- `color`: the evaluated colour, mapped back to the colour tokens of the day palette of the S-101 Portrayal Catalogue. Tokens with the same RGB all come back.
- `id` of a line: the `line-pattern`, else `simple`. A complex line style that a pipeline draws in other ways (dashes, symbols along the line) shows as `simple` and its symbols.

Run it with:

```sh
zig build spec -Dspec-maplibre -- --adapter maplibre ?--build CMD? ?FILE|DIR...?
```

With no `--build`, the build program is `tools/spec/build/tile57-maplibre.tcl`: it bakes the cell and writes the style with the tile57 CLI.
