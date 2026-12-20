<h1 align="center">tile57</h1>

<p align="center">
  <b>A nautical chart engine in Zig.</b><br>
  tile57 reads the electronic navigational charts that hydrographic offices
  publish, and draws them with the portrayal rules of the IHO: in your app,
  on your server, or in the browser.
</p>

<p align="center">
  <a href="https://beetlebug.org/tile57/demo/"><b>Live demo</b></a>
  &nbsp;·&nbsp;
  <a href="https://beetlebug.org/tile57/"><b>Docs</b></a>
  &nbsp;·&nbsp;
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="License"></a>
</p>

---

## The live demo

<a href="https://beetlebug.org/tile57/demo/">
  <img src="docs/docs/img/wasm-chartplotter.webp" alt="Annapolis Harbor drawn by tile57" width="100%">
</a>

The [live demo](https://beetlebug.org/tile57/demo/) is an S-57 and S-101 chart viewer in one page. Download a free chart zip file from [NOAA](https://charts.noaa.gov/ENCs/ENCs.shtml), and drop it on the map. The page bakes the charts, keeps them in the browser, and draws them with WebGPU. You can pan, zoom, and rotate a full chart library. The page uploads nothing and uses no server.

> [!WARNING]
> tile57 is not a certified navigation product. Do not use it to navigate. Read [Known limitations](docs/docs/limitations.md).

## Features

- **Chartplotters.** tile57 runs on the desktop, on mobile, on embedded devices, and in the browser. It turns a folder of charts into one map that you can query.
- **A quilt of a full library.** tile57 joins charts of all scales into one chart. In each area, the most detailed chart draws, the general chart fills the area around it, and a newer edition wins an overlap. The map goes from the harbor to the ocean with no break, as in an ECDIS.
- **Tiles for any map client.** Bake the charts one time, and serve standard vector tiles with a matching style. MapLibre draws them with no change.
- **GPU rendering.** tile57 gives the GPU a scene that is ready to draw. A pan, a zoom, or a rotation builds nothing again.
- **Charts on paper.** tile57 writes PNG images and vector PDF pages from the source data.
- **Pictures under the chart.** Satellite photos (MBTiles) and scanned raster charts (BSB/KAP) draw below the vector chart. The vector chart removes its fills over them, and keeps each buoy, light, and depth on top.
- **Queries.** tile57 tells what is under the cursor, what the chart says about it, and the notes and pictures of the chart.

tile57 runs the portrayal rules of the IHO on the records of the chart, so the portrayal is the official one. It reads S-57 charts and S-101 charts. It is one small library with no run-time dependencies.

## Start

```sh
brew install beetlebugorg/tap/tile57
tile57 bake ENC_ROOT -o out/
tile57 png out/ --view -76.48,38.974,15 --size 1600x1200 -o chart.png
```

The first command installs the program. The second bakes each chart of an ENC_ROOT to its own archive. The third renders a view of the baked library.

Each [release](https://github.com/beetlebugorg/tile57/releases) has programs for macOS, Linux, and Windows. Use the engine from [C](https://beetlebug.org/tile57/c-api/), [Zig](https://beetlebug.org/tile57/zig-api/), [JavaScript](https://beetlebug.org/tile57/wasm/), or [Go](https://github.com/beetlebugorg/tile57/tree/main/bindings/go), or with the [CLI](https://beetlebug.org/tile57/cli/). The [docs](https://beetlebug.org/tile57/) have the full guide and a [reference](https://beetlebug.org/tile57/reference/) of each command and function.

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

The code of tile57 is [MIT](LICENSE), © Jeremy Collins. It embeds the IHO S-101 Portrayal Catalogue (© IHO). It vendors nanosvg (zlib) and stb_image_write (public domain). NOAA ENC charts are U.S. public domain and are not for navigation.
