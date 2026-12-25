<h1 align="center">tile57</h1>

<p align="center">
  <b>Nautical charts for any app.</b><br>
  tile57 turns the official charts of NOAA and other hydrographic offices into maps:<br>
  on a web page, in your own program, or on paper.
</p>

<p align="center">
  <a href="https://beetlebug.org/tile57/demo/"><b>Live demo</b></a>
  &nbsp;·&nbsp;
  <a href="https://beetlebug.org/tile57/"><b>Docs</b></a>
  &nbsp;·&nbsp;
  <a href="https://beetlebug.org/tile57/conformance/"><b>Test results</b></a>
</p>

<a href="https://beetlebug.org/tile57/demo/">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/docs/img/annapolis-dusk-wide.webp">
    <img src="docs/docs/img/annapolis-day-wide.webp" alt="A chart of Annapolis Harbor, drawn by tile57" width="100%">
  </picture>
</a>

> [!WARNING]
> tile57 is not a certified navigation product. Do not use it to navigate. Read [Known limitations](docs/docs/limitations.md).

## Draw your first chart

NOAA gives its charts away, and one of them is in this repository. These three commands install tile57, get the chart, and draw it:

```sh
brew install beetlebugorg/tap/tile57
curl -LO https://raw.githubusercontent.com/beetlebugorg/tile57/main/bindings/go/testdata/US5MD1MC.000
tile57 png US5MD1MC.000 --view -76.48,38.974,15 --size 800x600 -o chart.png
```

`--view` is the longitude, the latitude, and the zoom. For Linux and Windows, get the program from the [releases](https://github.com/beetlebugorg/tile57/releases).

No terminal? Open the [live demo](https://beetlebug.org/tile57/demo/), and drop a [free chart of NOAA](https://charts.noaa.gov/ENCs/ENCs.shtml) on it. The chart stays in your browser.

## What you can build

| You want | tile57 gives you |
|---|---|
| **A chart on a web page** | Vector tiles and a style for [MapLibre](https://beetlebug.org/tile57/guides/web-map/) |
| **A chartplotter in your app** | One C library with no dependencies, and a scene that is [ready for the GPU](https://beetlebug.org/tile57/gpu-rendering/) |
| **A chart with no server** | The full engine as [WebAssembly](https://beetlebug.org/tile57/wasm/) |
| **A picture or a printed page** | [PNG and PDF](https://beetlebug.org/tile57/guides/render-images/), with sharp lines at each size |
| **Answers from the chart** | What is at a position: the depth, the light, the note of the chart |

Call it from [Zig](https://beetlebug.org/tile57/zig-api/), [C](https://beetlebug.org/tile57/c-api/), [Go, JavaScript, and Tcl](https://beetlebug.org/tile57/guides/bindings/), or the [command line](https://beetlebug.org/tile57/cli/).

A full folder of charts works like one chart. This bakes a folder one time, and then draws any part of it:

```sh
tile57 bake ENC_ROOT -o out/
tile57 png out/ --view -76.48,38.974,13 --size 1600x1200 -o chart.png
```

Where charts overlap, the most detailed one draws, and the others fill the area around it. So the map goes from the dock to the open sea with no break.

## Why the charts look right

The International Hydrographic Organization publishes the rules for how a chart looks, as a program. tile57 runs that program on each buoy, rock, and depth. It reads S-57 charts, which most offices publish today, and S-101 charts, which replace them.

We test it in public. Thousands of checks compare the result with the standards, and [the results](https://beetlebug.org/tile57/conformance/) show the failures too.

## Build from source

The build needs Zig 0.17.1.

```sh
git submodule update --init --recursive
zig build
zig build test
```

The first command gets the S-101 Portrayal Catalogue of the IHO in `vendor/`.

## AI-first development

This project is built with AI assistance. You can use AI tools for your work. The most useful contribution is a clear set of requirements or a prototype of what you want. A patch is welcome too. Read the [contributing guide](docs/docs/contributing.md).

## License

The code of tile57 is [MIT](LICENSE), © Jeremy Collins. It embeds the IHO S-101 Portrayal Catalogue (© IHO). [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) lists the libraries and the fonts in it, each with its license. NOAA ENC charts are U.S. public domain and are not for navigation.
