# tile57

> [!WARNING]
> tile57 is not a certified navigation product. Do not use it to navigate. [Known limitations](limitations.md) lists the gaps.

## Draw your first chart

NOAA gives its charts away, and one of them is in our repository: the harbor of Annapolis. These three commands install tile57, get that chart, and draw it. You need no account and no map server.

```sh
brew install beetlebugorg/tap/tile57
curl -LO \
  https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000
tile57 png US5MD1MC.000 --view -76.48,38.974,15 --size 800x600 -o chart.png
```

`--view` is the longitude, the latitude, and the zoom of the middle of the picture. This is `chart.png`:

![Annapolis Harbor: depths, buoys, and the docks of the town](img/gen/annapolis-day.png)

The numbers are depths in meters, and the dark blue water is shallow. Red and green marks are the buoys of the channel. With no Homebrew, take one of the other ways in [Installation](installation.md). [Getting started](getting-started.md) goes on from here.

## What you can build

| You want | tile57 gives you | Start here |
|---|---|---|
| A chart on a web page | Vector tiles and a style for MapLibre | [Serve tiles to a web map](guides/web-map.md) |
| A chartplotter in your app | One C library with no dependencies, and a scene that is ready for the GPU | [Embed tile57 in an app](guides/embed.md) |
| A chart with no server | The full engine as WebAssembly | [WebAssembly](wasm.md) |
| A picture or a printed page | PNG, and PDF with sharp lines at each size | [Render PNG and PDF](guides/render-images.md) |
| Answers from the chart | What is at a position: the depth, the light, the note of the chart | [Ask the chart a question](getting-started.md#ask-the-chart-a-question) |

You can call tile57 from [Zig](zig-api.md), [C](c-api.md), [Go, JavaScript, and Tcl](guides/bindings.md), or from the [command line](cli.md).

## One chart for day, dusk, and night

A bridge is dark at night, and a white screen blinds the eyes. So a chart has three sets of colors. The tiles hold the names of the colors and not the colors, and your app changes from day to night with no new tiles.

| Day | Dusk | Night |
|---|---|---|
| ![The harbor by day](img/gen/annapolis-day.png) | ![The harbor at dusk](img/gen/annapolis-dusk.png) | ![The harbor at night](img/gen/annapolis-night.png) |

## How it works

1. **Read.** tile57 opens a chart in the format S-57, which most offices publish today, or S-101, which replaces it. It applies the updates of the chart, and says when one is missing.
2. **Decide.** The International Hydrographic Organization (IHO) publishes the rules for how a chart looks, as a program. tile57 runs that program on each buoy, rock, and depth. We do not draw our own idea of a chart.
3. **Bake.** The result goes into one archive for each chart. You do this one time.
4. **Compose.** Charts overlap: a harbor in detail, and the coast around it. For each view, tile57 takes the most detailed chart for each place and joins them into one map.

[Architecture](architecture.md) shows the parts and the code. [Charts and cells](concepts/charts.md) explains the words.

## Does it draw the chart right?

We test it in public. Thousands of checks compare what tile57 draws with what the standards ask, and the page shows the failures too: [Conformance results](https://beetlebug.org/tile57/conformance/). In the [Lab](https://beetlebug.org/tile57/symbology-app/#lab/LIGHTS) you change a light, a buoy, or a wreck yourself, and see at once how it is drawn.
