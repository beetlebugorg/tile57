# The commands of the tile57 program that write the portrayal assets and
# the style. docs/reference/README.md gives the format.

command {tile57 assets} {
    group cli:Assets and style
    synopsis {tile57 assets ?CATALOG? -o DIR}
    summary {Writes the portrayal assets of a renderer: color tables, line styles, the sprite atlas, and the pattern atlas.}
    description {
        The command writes these files to DIR:

        - `colortables.json`: the Day, Dusk, and Night hex value of each S-52 color token.
        - `linestyles.json`: the complex line styles.
        - `sprite.json` and `sprite.png`: the atlas of the symbols.
        - `patterns.json` and `patterns.png`: the atlas of the area fill patterns.

        With no CATALOG, the command uses the S-101 Portrayal Catalogue in the program.
    }
    argument CATALOG { summary {A folder of an S-101 Portrayal Catalogue.} }
    option -o {
        synopsis {-o DIR}
        summary {The output folder. `--output DIR` is the same.}
    }
    example {tile57 assets -o assets} {
        assets/sprite.png
        assets/patterns.png
    }
    see {{tile57 style} {tile57 sprite-mln} tile57_bake_assets}
}

command {tile57 style} {
    group cli:Assets and style
    synopsis {tile57 style ?CATALOG? -o FILE ?--scheme day|dusk|night? ?--colortables FILE? ?--source-tiles URL? ?--pmtiles-url URL? ?--sprite URL? ?--glyphs URL? ?--minzoom N? ?--maxzoom N? ?MARINER FLAGS?}
    summary {Writes one MapLibre `style.json` for the tiles of a bake.}
    description {
        The colors come from the catalogue, or from `--colortables`. The line styles come from the catalogue. With no CATALOG, the command uses the catalogue in the program.

        The style has the symbol and pattern layers only with `--sprite`, and the text layers only with `--glyphs`. The sprite of the style has two sheets: the symbols at the `--sprite` URL, and the area fill patterns as the sheet `pat` at that URL with `-pat` added. `tile57 sprite-mln` writes both sheets.

        The background layer has the color for no data (`NODTA`), so ground with no depth area and no land shows gray.

        The mariner flags are the flags of `tile57 render`: `--palette`, `--safety`, `--safety-depth`, `--shallow`, `--deep`, `--two-shades`, `--four-shades`, `--shallow-pattern`, `--feet`, `--date`, `--language`, `--no-names`, `--no-light-text`, `--no-other-text`, `--no-other`, `--soundings`, `--no-soundings`, `--plain`, `--symbolized`, `--simplified`, `--shallow-dangers`, `--full-sectors`, and `--official-text`. With one or more of them, the style shows the display of those settings, and the other settings take their defaults. With none, the style is the template, and a client sets the display. `--palette` is the same as `--scheme`.
    }
    argument CATALOG { summary {A folder of an S-101 Portrayal Catalogue.} }
    option -o {
        synopsis {-o FILE}
        summary {The output file. It is necessary. `--output FILE` is the same.}
    }
    option --scheme {
        synopsis {--scheme day|dusk|night}
        summary {The color scheme. The default is `day`.}
    }
    option --colortables {
        synopsis {--colortables FILE}
        summary {A `colortables.json` file in place of the colors of the catalogue.}
    }
    option --source-tiles {
        synopsis {--source-tiles URL}
        summary {A tile URL template for the vector source, in place of the PMTiles URL.}
    }
    option --pmtiles-url {
        synopsis {--pmtiles-url URL}
        summary {The PMTiles URL of the vector source. The default is `pmtiles://tiles/chart.pmtiles`.}
    }
    option --sprite {
        synopsis {--sprite URL}
        summary {The base URL of the sprite. It adds the symbol and pattern layers.}
    }
    option --glyphs {
        synopsis {--glyphs URL}
        summary {The URL template of the glyphs. It adds the text layers.}
    }
    option --minzoom {
        synopsis {--minzoom N}
        summary {The minimum zoom of the source. The default is 9.}
    }
    option --maxzoom {
        synopsis {--maxzoom N}
        summary {The maximum zoom of the source. The default is 16.}
    }
    option --palette {
        synopsis {--palette day|dusk|night}
        summary {The color scheme, as `--scheme`.}
    }
    option --safety {
        synopsis {--safety METERS}
        summary {The safety contour. The default is 30.}
    }
    option --safety-depth {
        synopsis {--safety-depth METERS}
        summary {The safety depth. The default is 30.}
    }
    option --shallow {
        synopsis {--shallow METERS}
        summary {The shallow contour.}
    }
    option --deep {
        synopsis {--deep METERS}
        summary {The deep contour.}
    }
    option --two-shades { summary {Fills the water with two shades. This is the default.} }
    option --four-shades { summary {Fills the water with four shades in place of two.} }
    option --shallow-pattern { summary {Draws the pattern `DIAMOND1` on water that is not deeper than the safety contour.} }
    option --feet { summary {Shows depths in feet.} }
    option --date {
        synopsis {--date YYYYMMDD}
        summary {The day of the display. The objects outside their dates hide, such as a buoy of the summer in January. Without it each object shows.}
    }
    option --language {
        synopsis {--language CODE}
        summary {The preferred language of names, as an ISO 639-2 code.}
    }
    option --no-names { summary {Hides the names.} }
    option --no-light-text { summary {Hides the descriptions of lights.} }
    option --no-other-text { summary {Hides the other text.} }
    option --official-text { summary {Writes the labels as the S-101 rules do: `by` or `bn` before the name of an aid, and the seabed as an abbreviation.} }
    option --no-other { summary {Hides the display category Other.} }
    option --soundings { summary {Shows the soundings.} }
    option --no-soundings { summary {Hides the soundings.} }
    option --plain { summary {Draws plain boundaries. This is the default.} }
    option --symbolized { summary {Draws symbolized boundaries in place of plain boundaries.} }
    option --simplified { summary {Draws simplified point symbols in place of paper chart symbols.} }
    option --shallow-dangers { summary {Shows the isolated dangers in unsafe water. This is the default.} }
    option --no-shallow-dangers { summary {Hides the marks of the isolated dangers in unsafe water.} }
    option --full-sectors { summary {Asks for light sector lines at full length.} }
    example {tile57 style --scheme night -o style.json} {
        wrote style.json (night,
    }
    example {tile57 style -o shades.json --safety 5 --four-shades --symbolized} {
        wrote shades.json (day,
    }
    error {tile57 style} {error: missing -o/--output <out.json>}
    see {{tile57 assets} tile57_style_build tile57_style_template}
}

command {tile57 sprite} {
    group cli:Assets and style
    synopsis {tile57 sprite ?CATALOG? -o DIR ?--css NAME?}
    summary {Writes the atlas of the S-101 symbols: `sprite.json` and `sprite.png`.}
    argument CATALOG { summary {A folder of an S-101 Portrayal Catalogue.} }
    option -o {
        synopsis {-o DIR}
        summary {The output folder. `--output DIR` is the same.}
    }
    option --css {
        synopsis {--css NAME}
        summary {The CSS file of the catalogue that sets the colors of the SVG symbols. The default is `daySvgStyle.css`.}
    }
    example {tile57 sprite -o sprite} {
        sprite/sprite.png
    }
    see {{tile57 pattern} {tile57 sprite-mln} {tile57 assets}}
}

command {tile57 pattern} {
    group cli:Assets and style
    synopsis {tile57 pattern ?CATALOG? -o DIR ?--css NAME?}
    summary {Writes the atlas of the area fill patterns: `patterns.json` and `patterns.png`.}
    argument CATALOG { summary {A folder of an S-101 Portrayal Catalogue.} }
    option -o {
        synopsis {-o DIR}
        summary {The output folder. `--output DIR` is the same.}
    }
    option --css {
        synopsis {--css NAME}
        summary {The CSS file of the catalogue that sets the colors of the SVG patterns. The default is `daySvgStyle.css`.}
    }
    example {tile57 pattern -o pattern} {
        pattern/patterns.png
    }
    see {{tile57 sprite} {tile57 assets}}
}

command {tile57 sprite-mln} {
    group cli:Assets and style
    synopsis {tile57 sprite-mln ?CATALOG? -o DIR ?--css NAME?}
    summary {Writes the two MapLibre sprite sheets: the symbols and the area fill patterns, each in one PNG with its JSON index, at 1x and 2x.}
    description {
        The command writes `sprite-mln.json`, `sprite-mln.png`, `sprite-mln@2x.json`, and `sprite-mln@2x.png`. The center of each cell of the atlas is the pivot of its symbol.

        It also writes the pattern sheet: `sprite-mln-pat.json`, `sprite-mln-pat.png`, and their `@2x` copies. Each cell is a seamless tile of one area fill.

        Each image has the bare S-101 ID as its name. A style from `tile57 style --sprite URL` names the two sheets in its sprite array: the symbols as the default sheet at URL, and the patterns as the sheet `pat` at URL`-pat`. A layer asks for a pattern as `pat:ID`.
    }
    argument CATALOG { summary {A folder of an S-101 Portrayal Catalogue.} }
    option -o {
        synopsis {-o DIR}
        summary {The output folder. `--output DIR` is the same.}
    }
    option --css {
        synopsis {--css NAME}
        summary {The CSS file of the catalogue that sets the colors of the SVG symbols. The default is `daySvgStyle.css`.}
    }
    example {tile57 sprite-mln -o mln} {
        sprite-mln.json
    }
    see {{tile57 sprite} {tile57 style} tile57_bake_sprite_mln tile57_bake_sprite_patterns}
}

command {tile57 emit-glyphs} {
    group cli:Assets and style
    synopsis {tile57 emit-glyphs -o DIR}
    summary {Writes the MapLibre glyph PBF files of the three embedded Noto Sans faces.}
    description {
        The command writes `DIR/FONTSTACK/RANGE.pbf` for the Latin ranges (0 to 511) of the faces Regular, Bold, and Italic. A client that serves `GLYPHS/{fontstack}/{range}.pbf` draws bold place names and italic names of water features.
    }
    option -o {
        synopsis {-o DIR}
        summary {The output folder. It is necessary. `--output DIR` is the same.}
    }
    example {tile57 emit-glyphs -o glyphs} {
        emitted glyph fontstacks -> glyphs
    }
    error {tile57 emit-glyphs} {error: missing -o/--output <out-dir>}
    see {{tile57 style} tile57_bake_glyph_sdf}
}

command {tile57 sheet} {
    group cli:Assets and style
    synopsis {tile57 sheet -o FILE ?--palette day|dusk|night? ?--catalog DIR?}
    summary {Writes a PDF of the portrayal catalogue: the symbols, the area fill patterns, the line styles, and the colors.}
    description {
        The PDF has a title page with the catalogue version and the palette, then four sections:

        - Symbols: each symbol at its true size in millimeters, with a cross at the pivot point, a box at the extent of the drawing, the symbol ID, and the description. The cell holds the drawing and the pivot. A symbol too large for its cell is drawn smaller, and the cell shows the scale.
        - Area fill patterns: each pattern in a square box that starts on its own repeat, with its ID. The box shows at least 2 x 2 repeats. A pattern too large for that is drawn smaller, and the box shows the scale.
        - Line styles: each line style along a line of 60 mm, with its ID.
        - Colors: each color token of the palette, with its sRGB value.

        The pages are white for each palette. Each color swatch has a black border. Each section is sorted by ID, and each page has a number. The same catalogue and palette give the same bytes. With no `--catalog`, the command uses the catalogue in the program.
    }
    option -o {
        synopsis {-o FILE}
        summary {The output PDF file. It is necessary. `--output FILE` is the same.}
    }
    option --palette {
        synopsis {--palette day|dusk|night}
        summary {The palette of the colors. The default is `day`.}
    }
    option --catalog {
        synopsis {--catalog DIR}
        summary {The folder of an S-101 Portrayal Catalogue, with the folders Symbols, AreaFills, LineStyles, and ColorProfiles. A folder that the command cannot read gives an error and exit status 1.}
    }
    example {tile57 sheet -o catalogue.pdf} {
        catalogue.pdf: 37 pages, 725 symbols, 25 area fills, 65 line styles, 67 colors
    }
    error {tile57 sheet} {error: missing -o/--output <file.pdf>}
    see {{tile57 assets} {tile57 pdf}}
}
