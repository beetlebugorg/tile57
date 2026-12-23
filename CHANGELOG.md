# Changelog

What is new in tile57, for the people who use it. The entries of the next release come from [changes/](https://github.com/beetlebugorg/tile57/tree/main/changes).

## Unreleased

The next release is about one question: does tile57 draw the chart right? A suite of 4,850 checks asks it now, and [the results are public](https://beetlebug.org/tile57/conformance/), with what fails. **Bake your charts again after the update:** many of these fixes are in the tiles.

### Dangers and depths

- **A wreck or a rock of unknown depth has its warning sign.** tile57 gave it the depth of the water around it. Now it gets a careful depth, as the standard asks.
- **A danger on the edge of safe water has its sign.** The deepest water below a danger decides, and not the first one that tile57 found.
- **A danger over water that nobody has surveyed keeps its sign,** also when only a part of it lies there. This differs from the standard on purpose.
- **Dangers in safe water stay on the chart when you zoom out,** and no display category hides them.
- **The sign follows your safety contour at once,** also in tiles that were baked for another one. A contour that a program calculates, such as 1.9 - 0.1, is rounded first, so a danger at 1.8 m is not lost.
- **A shoal keeps its color at the border of a tile.** The hole of a depth area was lost when a tile cut it, so a shoal had the color of deeper water.
- **An approximate position shows its question mark,** for a wreck, a rock, an edge of a pier, or a contour.
- **Water that was not surveyed counts as water** when tile57 decides if a structure can be hit.
- **The quality of the survey shows** where the safety contour is in its range.

### Symbols and rules

- **Bridges, gates, and overhead cables show their clearance.** The lines of one label stay together in a crowded view.
- **Lights are complete.** A red sector shows outside a white one that covers it, a light with two rhythms has the text of both, and a directional light with no direction shows a question mark.
- **Objects with dates have a mark,** so a seasonal buoy does not look as if it is there all year.
- **More objects have their own symbol:** foul ground, wind turbines and wind farms, seagrass, moorings for small craft, archipelagic sea lanes, tank farms at sea, telephone cables, tides and tidal streams, and the buoy that marks a new wreck.
- **You can turn off topmarks alone,** and spot soundings have a switch of their own.
- **The pattern of shallow water** is in the MapLibre style too.

### Chart files

- **tile57 checks each number that it reads from a file.** The readers of S-57, S-101, KAP, MBTiles, PMTiles, PNG, zip, and vector tiles check sizes, counts, names, and checksums, so a damaged or hostile file gives an error and does not stop the program.
- **`tile57.enc` writes S-57 charts,** for tests and tools: a small chart in JSON becomes a `.000` file.
- **Each error names its reason,** and a bake that makes no chart ends with an error. A bake also reports tiles and bands that it lost.
- **The edition of a chart is right after its updates.**

### Maps, pictures, and PDF

- **The colors of missing data are right:** the no-data color shows below the chart in the MapLibre style, and a depth area with a missing depth gets the value of the rules.
- **`tile57 sheet` makes a PDF of all symbols,** line styles, and patterns, in their true size.
- **`--shallow-dangers`** is an option of `png`, `pdf`, and `style`, and `style` takes the same settings of the mariner as the others.
- **`--official-text`** gives labels in the exact form of the standard. The start is a form that is easier to read.
- **Area patterns have a sprite sheet of their own** with plain names.

### The symbology app

- **A new app shows each symbol of S-101,** [in your browser](https://beetlebug.org/tile57/symbology/) or on your desktop: 725 symbols, 65 line styles, 25 patterns, and 67 colors, for day, dusk, and night, with places on real NOAA charts.
- **The Lab:** set the values of a light, a buoy, or a wreck, and watch the symbol change.
- **The Inspector:** open a chart, click an object, and see its values and the rule that draws it.
- **It runs on Windows,** macOS, and Linux.

### Programs that use tile57

- **A Tcl package,** `tile57`: open charts, ask what a place shows, draw pictures, and trace the rules.
- **`tile57.portray` gives the drawing instructions** of a chart or of one described object, with a trace of the rules that made them.
- **`symbology_png` and `symbology_list`** draw and list each symbol, from C, Zig, Go, Tcl, and JavaScript.
- **Each function of the C API has a Zig form,** and the reference shows both.
- **A shared library:** build with `-Dshared`.
- **`tile57_bake_options`** has the options of a bake in one place.
- **Breaking: Zig 0.17** is needed to build tile57.
- **`tile57-spec`** runs checks against tile57 or against another chart engine.

### Speed and memory

- **Less stack for each thread:** the signal stack is 64 KB.

### The website

- **The docs are new:** guides, concepts, a glossary, an FAQ, and a reference of each command and function, with examples that are compiled and run.
- **[The conformance results](https://beetlebug.org/tile57/conformance/)** show what passes and what fails, with pictures of real charts.

## v0.4.0 (2026-09-09)

- **Safer reading of charts:** an update is checked before it is used, an exchange set cannot make tile57 read outside its folder, and each chart is compared with its checksum.
- **A bake or an open reports the charts that it left out.**
- **Names in the national language:** labels and the list of the languages of a chart.
- **`tile57` says what a path holds** by opening the files in it, and reads the scale and the extent of each source chart.
- **Light characters are complete,** and the list of the attributes too.
- **A program can bake the letters of its own font.**

## v0.3.1 (2026-09-02)

- **Soundings draw right where their digits overlap.**
- The library installs its archive on macOS, and the version of a release comes from its tag.

## v0.3.0 (2026-08-24)

- **Native S-101 charts,** the new format of the IHO, open and draw.
- **Charts for iPhone, iPad, and Android,** with scenes that are ready for the graphics chip.
- **Callbacks for your own renderer** in C, and pictures and queries in Go.
- **Much faster:** a chart is read up to 2.9 times as fast, and the plan of all charts of a country takes 5 seconds in place of 39.
- **Depth areas follow the contours of the mariner,** labels give way in the order of the standard, and the chart can turn.
- **Spot soundings have their own switch,** and texts and soundings can be larger.
- **Click a symbol, not only its point:** a click finds what you see.
