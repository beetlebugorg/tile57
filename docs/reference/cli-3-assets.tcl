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
    synopsis {tile57 style ?CATALOG? -o FILE ?--scheme day|dusk|night? ?--colortables FILE? ?--source-tiles URL? ?--pmtiles-url URL? ?--sprite URL? ?--glyphs URL? ?--minzoom N? ?--maxzoom N?}
    summary {Writes one MapLibre `style.json` for the tiles of a bake.}
    description {
        The colors come from the catalogue, or from `--colortables`. The line styles come from the catalogue. With no CATALOG, the command uses the catalogue in the program.

        The style has the symbol and pattern layers only with `--sprite`, and the text layers only with `--glyphs`.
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
    example {tile57 style --scheme night -o style.json} {
        wrote style.json (night,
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
    summary {Writes the MapLibre sprite sheet: each symbol in one PNG, with its JSON index, at 1x and 2x.}
    description {
        The command writes `sprite-mln.json`, `sprite-mln.png`, `sprite-mln@2x.json`, and `sprite-mln@2x.png`. The center of each cell of the atlas is the pivot of its symbol.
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
    see {{tile57 sprite} {tile57 style} tile57_bake_sprite_mln}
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
