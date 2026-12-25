# The docs of tile57

This folder is the source of the docs site of tile57. [Flight Manual](https://beetlebug.org/flight-manual/) builds the site from `site.fm` at the top of the repository.

## The folders

| Folder | Description |
|---|---|
| `docs/` | The pages of the site. `site.fm` gives the order of the menu, the path, and the label of each page. The menu has the groups Start, Concepts, Guides, Reference, Zig API, C API, and More. |
| `reference/` | The reference: one entry for each command of the `tile57` program and each function of the C API. [reference/README.md](reference/README.md) gives the format. |
| `fm/` | The style and the plugins of the site. `fm/tile57.tcl` adds the page of the live demo and keeps the old anchors of the headings. `fm/reference.tcl` makes the pages of the reference. |
| `static/` | The files that the site copies with no change. |
| `dev/` | Notes for the maintainers. The site does not publish them. |

## Build the site

Run these commands from the top of the repository:

```sh
mkdir -p docs/static/demo-app
scripts/docs-check.sh
zig build
scripts/docs-images.sh
flight-manual check
flight-manual build -strict _site
```

The first command makes the folder of the live demo, which `site.fm` needs. The next two commands render the pictures of the pages ([The pictures](#the-pictures)). `flight-manual serve` builds the site in memory, serves it, and builds it again after each change.

## Check the examples

Run this check before you commit a page. It takes some seconds:

```sh
tclsh docs/test/pages.tcl
```

The check compiles each listing in C, and looks up each command, option, name, and path in the source. With `-run`, it also walks a page as a reader does: it runs the commands in an empty folder, and compares what they print. Build the program first:

```sh
zig build
tclsh docs/test/pages.tcl -run docs/docs/getting-started.md
```

A listing with the word `run` after its language takes part in the walk. The text at the top of `docs/test/pages.tcl` gives all the words.

## Check the reference

Build the program, then run the check with the [ztcl](https://beetlebug.org/ztcl/) program:

```sh
zig build
ztcl --allow file,channels,exec --tclsh tools/ref-coverage.tcl -run zig-out/bin/tile57
```

The check fails when a command or a C function has no entry, or when an example of a command entry fails.

## The live demo

The docs workflow builds the engine as wasm, and copies the demo app and the sample charts to `static/demo-app/`. To use the demo on a local build, run the step "Stage demo" of `.github/workflows/docs.yml` first.

## The pictures

`scripts/docs-images.sh` renders the sample chart with the `tile57` program of the build into `docs/docs/img/gen/`: the palettes day, dusk, and night, a PDF, and the views of the display settings. The docs workflow runs it before the build of the site. The folder `img/gen/` is not in git. The pictures in `img/` outside `gen/` are in git: they show the live demo and the raster charts, which the script cannot render.

To add a picture, add a command to the script, and link the file as `img/gen/NAME.png` from the page.

## Write a page

Follow these rules on each page:

- Write short sentences, with one idea in each. Use the active voice and the present tense.
- Give instructions as commands. Use a list for steps and for sets.
- Write placeholders in capitals: FILE, DIR, LON. Write an optional part as `?-o FILE?`.
- Use a `sh` block for commands, and a `console` block for commands with their output.
- Use the alerts `> [!NOTE]` and `> [!WARNING]` for notes.
- Write no number in a heading, such as `## 1. Bake`: the site numbers the headings. `scripts/docs-check.sh` fails on such a heading, and the docs workflow runs it.
- Link a page with its Markdown file, such as `[Installation](installation.md)`. Link a reference page with its full URL, such as `https://beetlebug.org/tile57/reference/tile57-bake/`.
- Check each fact against the code. Run each command on the sample chart `bindings/go/testdata/US5MD1MC.000`.
