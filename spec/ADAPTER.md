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
| `color` | The colour token (for example `DEPVS`) of a fill, a simple line, or a text. |
| `viewingGroup` | The viewing group of the item. |
| `priority` | The drawing priority. Items with a higher priority are drawn later. |
| `plane` | `UnderRadar` or `OverRadar`. |
| `class` | The S-57 class acronym of the feature. |

## An adapter in another process

An adapter can be a program in another language. The runner starts the program, and sends one JSON request for each line on its standard input. The program writes one JSON response for each line on its standard output.

The first request is the handshake:

```json
{"verb": "levels"}
{"levels": ["data", "portrayal"]}
```

The other requests have the verb and its arguments:

```json
{"verb": "build", "path": "/abs/US5MD1MC.000", "out": "/tmp/run1"}
{"verb": "mariner", "settings": {"SafetyContour": 10, "FourShades": true}}
{"verb": "display", "lon": -76.4607, "lat": 38.9659, "scale": 12000}
{"items": [{"kind": "fill", "id": "", "color": "DEPMS", "viewingGroup": "13030", "priority": "3", "plane": "UnderRadar", "class": "DEPARE"}]}
```

A response with an `error` key is an error of the case:

```json
{"error": "no feature at the position"}
```

When the system needs a separate build program, the runner gets it with `--build CMD`. The runner runs `CMD CELL OUTDIR` for each `build`, and gives `OUTDIR` to the adapter in the `out` key.

The runner of tile57 has both kinds. `--adapter tile57` is the adapter in its own process. `--adapter exec:CMD` starts CMD with the shell, makes the handshake, and sends each verb to it. The runner answers `levels` from the handshake. The test of this adapter is in `tools/spec/test/`: a fake adapter program that answers from fixed data, a fake build program, and the cases. Run it with:

```sh
zig build spec -- --adapter "exec:tclsh tools/spec/test/fake-adapter.tcl" \
    --build tools/spec/test/fake-build.sh tools/spec/test/exec-cases.tcl
```
