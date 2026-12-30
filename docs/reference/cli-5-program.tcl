# The commands of the tile57 program about the program itself, and the
# diagnostics of the development of the engine. A diagnostic can change
# with no notice. docs/reference/README.md gives the format.

command {tile57 version} {
    group cli:Program
    synopsis {tile57 version}
    summary {Prints the version of the program.}
    description {`tile57 --version` is the same command. In Tcl, `tile57::version` gives the version of the engine that the interpreter has.}
    example {tile57 version} {
        tile57
    }
    see {tile57_version}
}

command {tile57 help} {
    group cli:Program
    synopsis {tile57 help}
    summary {Prints the usage of the program.}
    description {
        The program prints the usage for `help`, for no command, and for an unknown command. The usage of each other command is in its entry of this reference. A command with missing or wrong arguments prints its own usage line.
    }
    example {tile57 help} {
        usage:
        tile57 bake
    }
}

command {tile57 zoomsizes} {
    group cli:Diagnostics
    synopsis {tile57 zoomsizes ARCHIVE}
    summary {Prints the count of tiles and the compressed bytes of each zoom of a PMTiles archive.}
    description {A diagnostic of the development of the engine. It can change with no notice.}
    error {tile57 zoomsizes} {usage: tile57 zoomsizes}
}

command {tile57 audit-holes} {
    group cli:Diagnostics
    synopsis {tile57 audit-holes ARCHIVE}
    summary {Counts the empty tiles of an archive that have a tile with content one zoom below.}
    description {A diagnostic of the development of the engine. Such a tile is a hole in the fill of the lower zooms. The correct count is zero. It can change with no notice.}
    example {tile57 audit-holes out/US5MD1MC/US5MD1MC.pmtiles} {
        TOTAL holes: 0
    }
    error {tile57 audit-holes} {usage: tile57 audit-holes}
}

command {tile57 audit-ground} {
    group cli:Diagnostics
    synopsis {tile57 audit-ground DIR ?POINTS?}
    summary {Checks that each place of a baked library belongs to the right chart.}
    description {A diagnostic of the development of the engine. It asks at POINTS places of each chart, 200 by default, which chart has the ground, for each map of the ownership. The right chart is the first one, in the order of the map, whose coverage has the place. It prints the first 40 places with a fault, and the counts. The correct count of each fault is zero. It can change with no notice.}
    example {tile57 audit-ground out} {
        0 with no chart, 0 with another chart, 0 with two charts
    }
    error {tile57 audit-ground} {usage: tile57 audit-ground}
}

command {tile57 audit-gaps} {
    group cli:Diagnostics
    synopsis {tile57 audit-gaps ARCHIVE...}
    summary {Counts the thin gaps and overlaps between the areas that cover the ground in archives.}
    description {A diagnostic of the development of the engine. These areas are the depths, the land, dredged and unsurveyed water, and floating docks, pontoons, and hulks. The command cuts them with a line for each display pixel, and measures each place where two of them meet. For each zoom it prints the tiles, the points of all shapes, the places, the gaps and the overlaps, and their mean width in pixels. In the low zooms, an area that is too small to draw leaves a gap that is right. It can change with no notice.}
    error {tile57 audit-gaps} {usage: tile57 audit-gaps}
}

command {tile57 realcheck} {
    group cli:Diagnostics
    synopsis {tile57 realcheck archives PATH...}
    synopsis {tile57 realcheck kaps PATH...}
    synopsis {tile57 realcheck mbtiles PATH... ?--sample N?}
    summary {Decodes real chart files, and prints one line for each file.}
    description {
        A check of the readers on real data. Run it with two builds over the same files, and compare the output. A PATH is a file, or a folder that the command walks for files of the kind. The command exits 1 when a file fails.

        - `archives`: decodes one tile for each directory entry of a `.pmtiles`. The line is `OK TILES PATH` or `FAIL ERROR PATH`.
        - `kaps`: decodes the raster of a `.kap`. The line is `OK WxH HASH PATH`.
        - `mbtiles`: prints the metadata of a `.mbtiles`, then reads N tiles (2000 by default) at fixed places in its bounds.
    }
    argument PATH { summary {A file, or a folder of files of the kind.} }
    option --sample {
        synopsis {--sample N}
        summary {The count of tiles that `mbtiles` reads from each file.}
    }
    error {tile57 realcheck} {error: realcheck needs a kind}
}

command {tile57 audit-pairs} {
    group cli:Diagnostics
    synopsis {tile57 audit-pairs ARCHIVE}
    summary {Counts the pairs of the same point symbol from two charts that can show at the same time.}
    description {A diagnostic of the development of the engine. It reads the layer `point_symbols_scamin` of an older schema. The correct count is zero. It can change with no notice.}
    error {tile57 audit-pairs} {usage: tile57 audit-pairs}
}

command {tile57 partdbg-png} {
    group cli:Diagnostics
    synopsis {tile57 partdbg-png ARCHIVE Z X Y FILE}
    summary {Renders one tile of a debug archive of the partition (`tile57_bake_partition_debug`) to a PNG.}
    description {A diagnostic of the development of the engine. The command fills each feature of the layer `partition` with its `color` property, with the nonzero rule. It can change with no notice.}
    error {tile57 partdbg-png} {usage: tile57 partdbg-png}
    see {tile57_bake_partition_debug}
}

command {tile57 gpudbg} {
    group cli:Diagnostics
    synopsis {tile57 gpudbg DIR LON LAT ZOOM}
    summary {Builds the GPU scene of a view of a baked library, and prints the counts of its vertices, indices, quads, and ranges.}
    description {A diagnostic of the development of the engine. It can change with no notice.}
    example {tile57 gpudbg out -76.48 38.974 15} {
        gpu view -76.48,38.974 z15:
        ranges
    }
    error {tile57 gpudbg} {error: gpudbg <archive-dir> <lon> <lat> <zoom>}
    see {tile57_compose_gpu_scene}
}

command {tile57 fcattrs} {
    group cli:Diagnostics
    synopsis {tile57 fcattrs FEATURECATALOGUE.xml}
    summary {Writes the Zig source of the S-101 attribute tables (`src/s57/catalog_s101.zig`) from the XML of the S-101 Feature Catalogue.}
    description {A tool of the development of the engine. It writes to standard output. It can change with no notice.}
    error {tile57 fcattrs} {usage: tile57 fcattrs}
}
