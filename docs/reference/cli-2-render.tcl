# The commands of the tile57 program that render a chart.
# docs/reference/README.md gives the format.

command {tile57 png} {
    group cli:Render
    synopsis {tile57 png SOURCE Z X Y -o FILE ?--size N? ?OPTION ...?}
    synopsis {tile57 png SOURCE --view LON,LAT,ZOOM --size WxH -o FILE ?OPTION ...?}
    summary {Renders one tile or one view of a chart to a PNG image.}
    description {
        SOURCE is a chart (`.000`), a baked archive (`.pmtiles`), or the output folder of `tile57 bake`.

        - For a chart, the renderer runs the S-101 rules with the mariner settings of the options.
        - For an archive, the renderer replays the baked tiles.
        - For a folder, the compositor opens each `*.pmtiles` file below the folder and renders the composed view of all charts. A folder needs `--view`.

        With Z X Y, the command renders one tile. With `--view`, it renders a view at any center, at a fractional zoom, at any size. The world is 256 × 2^ZOOM pixels wide, for each source and each size of the image. `tile57 renderpng` is the same command.
    }
    argument SOURCE { summary {A chart (`.000`), a baked archive (`.pmtiles`), or a folder of baked archives.} }
    argument {Z X Y} { summary {The address of the tile to render.} }
    option -o {
        synopsis {-o FILE}
        summary {The output file. It is necessary.}
    }
    option --view {
        synopsis {--view LON,LAT,ZOOM}
        summary {The center and the zoom of the view. It is necessary with no Z X Y.}
    }
    option --size {
        synopsis {--size WxH}
        summary {The size of the image in pixels. One number N gives N×N. The default is 256×256.}
    }
    option --palette {
        synopsis {--palette day|dusk|night}
        summary {The color scheme. The default is `day`.}
    }
    option --rules {
        synopsis {--rules DIR}
        summary {A folder of S-101 portrayal rules in place of the rules that are in the program.}
    }
    option --dq { summary {Adds the S-52 data quality overlay (the patterns of M_QUAL).} }
    option --meta { summary {Shows the bounds of the meta objects: coverage, scale, and navigation system.} }
    option --scale {
        synopsis {--scale F}
        summary {Multiplies the physical size of symbols and text by F. The default is 1.}
    }
    option --safety {
        synopsis {--safety METERS}
        summary {The safety contour.}
    }
    option --safety-depth {
        synopsis {--safety-depth METERS}
        summary {The safety depth.}
    }
    option --shallow {
        synopsis {--shallow METERS}
        summary {The shallow contour.}
    }
    option --deep {
        synopsis {--deep METERS}
        summary {The deep contour.}
    }
    option --two-shades { summary {Fills the water with two shades in place of four.} }
    option --shallow-pattern { summary {Draws the pattern `DIAMOND1` on water that is not deeper than the safety contour.} }
    option --feet { summary {Shows depths in feet.} }
    option --language {
        synopsis {--language CODE}
        summary {The preferred language of names, as an ISO 639-2 code.}
    }
    option --no-names { summary {Hides the names.} }
    option --no-light-text { summary {Hides the descriptions of lights.} }
    option --no-other-text { summary {Hides the other text.} }
    option --official-text { summary {Writes the labels as the S-101 rules do: `by` or `bn` before the name of an aid, and the seabed as an abbreviation.} }
    option --no-other { summary {Hides the display category Other. The default shows it.} }
    option --over-image {
        summary {Removes the opaque fills of water and land, for a chart over a raster image.}
        description {The background of the output is transparent. [Raster charts](../../raster-charts/#chart-over-picture) gives the features that stay.}
    }
    option --soundings { summary {Shows the soundings.} }
    option --no-soundings { summary {Hides the soundings.} }
    option --plain { summary {Draws plain boundaries in place of symbolized boundaries.} }
    option --simplified { summary {Draws simplified point symbols in place of paper chart symbols.} }
    option --shallow-dangers { summary {Shows the isolated dangers in unsafe water. This is the default.} }
    option --no-shallow-dangers { summary {Hides the marks of the isolated dangers in unsafe water.} }
    option --full-sectors { summary {Asks for light sector lines at full length.} }
    example {tile57 png US5MD1MC.000 14 4711 6263 -o tile.png --size 512} {
        wrote tile.png: tile 14/4711/6263, 512x512px
    }
    example {tile57 png US5MD1MC.000 --view -76.48,38.974,15.1 --size 800x600 -o view.png} {
        wrote view.png: view -76.4800,38.9740 z15.10, 800x600px
    }
    example {tile57 png out --view -76.48,38.974,15.1 --size 800x600 -o library.png} {
        library.png: 1 chart(s), 800x600
    }
    example {tile57 png US5MD1MC.000 --view -76.48,38.974,15.1 --size 800x600 -o night.png --palette night --safety 5 --feet --no-names} {
        wrote night.png
    }
    error {tile57 png US5MD1MC.000 -o x.png} {error: --view lon,lat,zoom is required without z x y}
    error {tile57 png US5MD1MC.000 --view -76.48,38.974,15 -o x.png --palette noon} {error: palette must be day|dusk|night}
    see {{tile57 pdf} {tile57 ascii} tile57_chart_png tile57_compose_png}
}

command {tile57 pdf} {
    group cli:Render
    synopsis {tile57 pdf SOURCE Z X Y -o FILE ?--size N? ?OPTION ...?}
    synopsis {tile57 pdf SOURCE --view LON,LAT,ZOOM --size WxH -o FILE ?OPTION ...?}
    summary {Renders one tile or one view of a chart to a vector PDF page.}
    description {
        The arguments and the options are those of `tile57 png`. The PDF has the labels as text objects, with the embedded font. The same input gives the same bytes.
    }
    argument SOURCE { summary {A chart (`.000`), a baked archive (`.pmtiles`), or a folder of baked archives.} }
    option -o {
        synopsis {-o FILE}
        summary {The output file. It is necessary.}
    }
    option --view {
        synopsis {--view LON,LAT,ZOOM}
        summary {The center and the zoom of the view.}
    }
    option --size {
        synopsis {--size WxH}
        summary {The size of the page in pixels.}
    }
    example {tile57 pdf US5MD1MC.000 --view -76.48,38.974,15.1 --size 800x600 -o view.pdf} {
        wrote view.pdf: view -76.4800,38.9740 z15.10, 800x600px
    }
    see {{tile57 png} tile57_chart_pdf tile57_compose_pdf}
}

command {tile57 drawing} {
    group cli:Render
    synopsis {tile57 drawing SOURCE --view LON,LAT,ZOOM --size WxH -o FILE ?--tolerance PX? ?--ratio R? ?OPTION ...?}
    synopsis {tile57 drawing SOURCE --area WEST,SOUTH,EAST,NORTH --zooms A-B -o FILE ?OPTION ...?}
    summary {Writes a view or a region of a chart as one file of shapes, signs, and texts, for a program with no chart engine.}
    description {
        SOURCE is a baked archive (`.pmtiles`), or the output folder of `tile57 bake`.

        The file has the areas, lines, signs, and texts of the view in the order of the paint, and the colors of the palettes day, dusk, and night. A program that draws them needs no chart engine and no portrayal rules. The page [The drawing file](https://beetlebug.org/tile57/drawing-file/) gives the form of the file.

        With `--area`, the file has blocks of 512 by 512 pixels for each zoom from A to B. A program loads the few blocks that its screen needs, and can move over the whole region.

        The command also takes the mariner options of `tile57 png`, such as `--safety` and `--feet`. It has no `--palette`, as the file has all three palettes.
    }
    argument SOURCE { summary {A baked archive (`.pmtiles`), or a folder of baked archives.} }
    option -o {
        synopsis {-o FILE}
        summary {The output file. It is necessary.}
    }
    option --view {
        synopsis {--view LON,LAT,ZOOM}
        summary {The center and the zoom of the view. It is necessary without `--area`.}
    }
    option --size {
        synopsis {--size WxH}
        summary {The size of the view in pixels. It is necessary with `--view`. A view larger than the screen gives room to move.}
    }
    option --area {
        synopsis {--area WEST,SOUTH,EAST,NORTH}
        summary {Writes this region, in degrees, in place of a view.}
    }
    option --zooms {
        synopsis {--zooms A-B}
        summary {The whole zooms of the region, such as `11-16`. It is necessary with `--area`.}
    }
    option --tolerance {
        synopsis {--tolerance PX}
        summary {Leaves out each point that is nearer than PX pixels to the line without it. The default is 0.25.}
    }
    option --ratio {
        synopsis {--ratio R}
        summary {The pixels of the screen for each pixel of the view, for the pictures of the signs. The default is 1.}
    }
    example {tile57 drawing out --view -76.47,38.97,14 --size 1600x960 -o annapolis.t57} {
        annapolis.t57
    }
    example {tile57 drawing out --area -76.60,38.85,-76.35,39.05 --zooms 11-16 -o bay.t57} {
        bay.t57
    }
    see {{tile57 png} {tile57 bake}}
}

command {tile57 ascii} {
    group cli:Render
    synopsis {tile57 ascii SOURCE --view LON,LAT,ZOOM ?--size COLSxROWS? ?--palette day|dusk|night? ?--ansi? ?--tui? ?--kitty? ?--language CODE? ?--rules DIR?}
    summary {Renders a view of a chart in the terminal, as a grid of Unicode characters.}
    description {
        The default size is the size of the terminal.

        > [!NOTE]
        > In this version, the command fails with `error: render failed` on a `.000` chart. Bake the chart, and give the `.pmtiles` archive.
    }
    argument SOURCE { summary {A baked archive (`.pmtiles`).} }
    option --view {
        synopsis {--view LON,LAT,ZOOM}
        summary {The center and the zoom of the view. It is necessary.}
    }
    option --size {
        synopsis {--size COLSxROWS}
        summary {The size of the grid in characters.}
    }
    option --palette {
        synopsis {--palette day|dusk|night}
        summary {The color scheme.}
    }
    option --ansi { summary {Adds the 256 colors of xterm.} }
    option --tui { summary {Opens an interactive view: pan and zoom with the keys.} }
    option --kitty { summary {Draws the S-52 pixels with the graphics protocol of kitty, on a terminal that has it, such as Ghostty or Kitty.} }
    option --language {
        synopsis {--language CODE}
        summary {The preferred language of names, as an ISO 639-2 code.}
    }
    option --rules {
        synopsis {--rules DIR}
        summary {A folder of S-101 portrayal rules.}
    }
    example {tile57 ascii out/US5MD1MC/US5MD1MC.pmtiles --view -76.48,38.974,14 --size 60x16} {}
    see {{tile57 png} {tile57 explore}}
}
