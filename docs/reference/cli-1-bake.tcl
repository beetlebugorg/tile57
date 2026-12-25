# The commands of the tile57 program that bake and compose charts.
# docs/reference/README.md gives the format.

command {tile57 bake} {
    group cli:Bake and compose
    synopsis {tile57 bake SOURCE -o DIR ?--rules DIR? ?-j N? ?--no-aux? ?--feature-links?}
    summary {Bakes each chart of SOURCE to its own PMTiles archive, and writes the ownership partition.}
    description {
        SOURCE is one S-57 or S-101 chart (`.000`), an ENC_ROOT folder, a `.zip` file of charts, one BSB/KAP sheet (`.KAP`), or a folder of sheets. The command finds the update files of a chart (`.001` and after) next to its `.000` file, or in numbered folders beside that of the `.000` file.

        The command writes this structure:

        - `DIR/STEM/STEM.pmtiles`: one archive for each chart, at the band of its compilation scale. The metadata of the archive has the M_COVR coverage of the chart.
        - `DIR/STEM/STEM.pmtiles.sha`: the hash of the content of the archive.
        - `DIR/partition.tpart`: the ownership partition.

        The text and picture files that a chart names go in the folder of the chart, unless `--no-aux` is given. With `--feature-links`, each feature in the tiles has the property `LNAM` (its long name) and, when it has FFPT links, the property `LNAM_REFS`: the long names it points to, with commas. The tiles hold no feature links by default. There is no merged archive. The compositor (`tile57 compose-tile` or `tile57_compose_tile`) makes each tile on demand.

        The command bakes each chart again on each run. For an incremental bake, use `tile57_bake_tree`: it skips an archive that is at least as new as its full input (the `.000` file and its updates).

        A BSB/KAP sheet bakes to the same structure, with PNG tiles. One bake writes one kind of library: the command stops on a folder that has both `.000` charts and `.KAP` sheets.
    }
    argument SOURCE { summary {A chart (`.000`), an ENC_ROOT, a `.zip` file, a `.KAP` sheet, or a folder of sheets.} }
    option -o {
        synopsis {-o DIR}
        summary {The output folder. It is necessary. `--output DIR` is the same.}
    }
    option --rules {
        synopsis {--rules DIR}
        summary {A folder of S-101 portrayal rules in place of the rules that are in the program.}
    }
    option -j {
        synopsis {-j N}
        summary {The count of bake threads. The default is the smaller of half the cores and 8. `--workers N` is the same.}
        description {Each thread holds the full data of one chart while it bakes. Set N from the memory of the host, not from its cores.}
    }
    option --no-aux {
        summary {Bakes the charts with no text and picture files.}
    }
    option --feature-links {
        summary {Writes `LNAM` and `LNAM_REFS` (the S-57 feature links) into the tiles.}
    }
    example {tile57 bake US5MD1MC.000 -o baked} {
        live structure -> baked/
        1 per-chart directory(s) + partition.tpart
    }
    error {tile57 bake US5MD1MC.000} {error: missing -o/--output <out-dir>}
    error {tile57 bake US5MD1MC.000 -o baked -j 0} {error: -j/--workers must be >= 1}
    see {{tile57 compose-tile} tile57_bake_tree tile57_compose_tree}
}

command {tile57 compose-tile} {
    group cli:Bake and compose
    synopsis {tile57 compose-tile DIR Z X Y ?-o FILE? ?--load-partition FILE? ?--save-partition FILE? ?--bench N?}
    synopsis {tile57 compose-tile DIR --scan Z0?..Z1? ?--load-partition FILE?}
    summary {Makes one composed tile from the output folder of a bake.}
    description {
        The command opens each archive of DIR, builds the ownership partition, and makes the tile Z/X/Y from the charts that own its ground. The tile is MLT, with no compression. The command prints the size of the tile, and whether a chart owns it.

        With `--scan`, the command composes each tile in the bounds of the charts at the zooms Z0 to Z1. It prints each tile where the clip left an open ring. This is a check of the geometry code: the correct count is zero.
    }
    argument DIR { summary {The output folder of `tile57 bake`.} }
    argument {Z X Y} { summary {The address of the tile.} }
    option -o {
        synopsis {-o FILE}
        summary {Writes the tile to FILE. `--output FILE` is the same.}
    }
    option --load-partition {
        synopsis {--load-partition FILE}
        summary {Reads the ownership partition from FILE, such as `DIR/partition.tpart`, and does not build it.}
    }
    option --save-partition {
        synopsis {--save-partition FILE}
        summary {Writes the ownership partition to FILE.}
    }
    option --bench {
        synopsis {--bench N}
        summary {Makes the N×N tiles around X and Y, and prints the time of each tile.}
    }
    option --scan {
        synopsis {--scan Z0?..Z1?}
        summary {Composes each tile at the zooms Z0 to Z1, and prints each tile with an open ring.}
    }
    example {tile57 compose-tile out 14 4711 6263 -o tile.mlt} {
        served z14/4711/6263:
        owned=true
    }
    error {tile57 compose-tile} {error: missing <archive-dir>}
    see {{tile57 bake} {tile57 tiledump} tile57_compose_tile}
}
