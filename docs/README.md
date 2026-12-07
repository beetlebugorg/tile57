# tile57 documentation

This folder is the source of the tile57 documentation site. [Flight Manual](https://beetlebug.org/flight-manual/) builds it from `site.fm` at the top of the repository.

## Build

Build the site into `_site/` from the top of the repository:

```sh
flight-manual build -strict _site
```

Serve `_site/` with a local web server to try the search. `flight-manual serve` builds the site in memory, serves it, and builds it again after each change.

The pages are in `docs/`. The order of the menu is in `site.fm`. The plugins of the site are in `fm/`: `fm/docusaurus.tcl` reads the front matter and the admonitions of the pages, and `fm/tile57.tcl` adds the page of the live demo.

## The live demo

The docs workflow builds the engine as wasm and puts the demo app in `static/demo-app/`, with the sample charts. To try the demo on a local build, run the step "Stage demo" of `.github/workflows/docs.yml` first.
