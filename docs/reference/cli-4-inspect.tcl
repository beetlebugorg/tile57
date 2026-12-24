# The commands of the tile57 program that read and inspect charts,
# archives, and tiles. docs/reference/README.md gives the format.

command {tile57 explore} {
    group cli:Inspect
    synopsis {tile57 explore CHART ?--class ACR,...? ?--object ID? ?--zoom N? ?--json? ?--tui? ?--kitty? ?--no-resolve? ?--meta? ?--rules DIR?}
    synopsis {tile57 explore ENC_ROOT --view LON,LAT,ZOOM ?--viewport WxH? ?OPTION ...?}
    summary {Prints the S-57 attributes, the S-101 portrayal instructions, and the resolved draw calls of each feature.}
    description {
        For each feature, the command prints:

        1. The raw S-57 data: the class and the attributes.
        2. The S-101 portrayal instructions, raw and parsed.
        3. The resolved draw calls of the Surface.

        The source is one chart, or an ENC_ROOT with `--view`. With an ENC_ROOT, the command reads only the charts under the view. `tile57 inspect-s57` is the same command.
    }
    argument CHART { summary {An S-57 or S-101 chart (`.000`).} }
    option --class {
        synopsis {--class ACR,...}
        summary {Only the features of these object classes, such as `BOYLAT,LIGHTS`.}
    }
    option --object {
        synopsis {--object ID}
        summary {Only the feature with this FOID, RCID, or index.}
    }
    option --view {
        synopsis {--view LON,LAT,ZOOM}
        summary {The view, for an ENC_ROOT. A share URL that ends in `#v=LON,LAT,ZOOM` is also accepted.}
    }
    option --viewport {
        synopsis {--viewport WxH}
        summary {The size of the view in pixels.}
    }
    option --zoom {
        synopsis {--zoom N}
        summary {The zoom of the tile that resolves the draw calls.}
    }
    option --json { summary {Prints JSON.} }
    option --no-resolve { summary {Skips the draw calls.} }
    option --meta { summary {Includes the meta objects.} }
    option --tui { summary {Opens an explorer with two panes in the terminal.} }
    option --kitty { summary {Adds pictures of the render and a chart map to the explorer, with the graphics protocol of kitty.} }
    option --rules {
        synopsis {--rules DIR}
        summary {A folder of S-101 portrayal rules.}
    }
    example {tile57 explore US5MD1MC.000 --class BOYLAT --no-resolve} {
        26 feature(s)
        BOYLAT (LateralBuoy)
        OBJNAM = Lake Ogleton Buoy 7
    }
    example {tile57 explore US5MD1MC.000 --object 37 --json} {
        "class":"BOYLAT"
    }
    see {{tile57 features} {tile57 ascii}}
}

command {tile57 query} {
    group cli:Inspect
    synopsis {tile57 query SOURCE --at LON,LAT,ZOOM ?-o FILE?}
    summary {Prints the objects of a baked chart at a place as JSON.}
    description {
        SOURCE is a baked archive (`.pmtiles`), or the output folder of `tile57 bake`.

        The answer is a JSON array with one object for each chart object that a view at ZOOM shows within 17 pixels of the place: `class` is the S-57 class, `chart` is the name of the chart, and `attributes` has the S-57 attributes as strings. A place with no object gives an empty array.
    }
    argument SOURCE { summary {A baked archive (`.pmtiles`), or a folder of baked archives.} }
    option --at {
        synopsis {--at LON,LAT,ZOOM}
        summary {The place and the zoom of the view. It is necessary.}
    }
    option -o {
        synopsis {-o FILE}
        summary {Writes the answer to a file, not to the standard output.}
    }
    example {tile57 query US5MD1MC.pmtiles --at -76.46,38.97,14} {
        {"class":"DEPARE","chart":"US5MD1MC","attributes":{"DRVAL1":"5.4","DRVAL2":"9.1"}}
    }
    see {{tile57 explore} {tile57 drawing}}
}

command {tile57 water} {
    group cli:Inspect
    synopsis {tile57 water SOURCE --at LON,LAT,ZOOM ?--distance PX? ?--bearing DEG? ?--count N? ?-o FILE?}
    summary {Prints how far the water of a baked chart goes from a place, in pixels.}
    description {
        SOURCE is a baked archive (`.pmtiles`), or the output folder of `tile57 bake`.

        The answer is one line with a distance for each direction, in the pixels of a view at ZOOM. The first direction is the bearing, and the others follow clockwise around the whole circle. The water is that of the depth areas and the dredged areas, less the land. A point on land, or with no chart, has only zeros.

        It is for a picture, such as the ripple of a touch, and not for navigation: an area that falls dry counts as water, and rocks, wrecks, and depths do not count.
    }
    argument SOURCE { summary {A baked archive (`.pmtiles`), or a folder of baked archives.} }
    option --at {
        synopsis {--at LON,LAT,ZOOM}
        summary {The place and the zoom of the view. It is necessary.}
    }
    option --distance {
        synopsis {--distance PX}
        summary {The longest distance. The default is 64, and that is also the most.}
    }
    option --bearing {
        synopsis {--bearing DEG}
        summary {The first direction, in degrees from north. The default is 0.}
    }
    option --count {
        synopsis {--count N}
        summary {The number of directions. The default is 48.}
    }
    option -o {
        synopsis {-o FILE}
        summary {Writes the answer to a file, not to the standard output.}
    }
    example {tile57 water US5MD1MC.pmtiles --at -76.4767,38.9763,14 --count 4} {
        64.0 64.0 37.0 64.0
    }
    see {{tile57 query}}
}

command {tile57 cells} {
    group cli:Inspect
    synopsis {tile57 cells SOURCE}
    summary {Prints the metadata of each chart of SOURCE as JSON: name, scale, edition, update, issue date, agency, and bounding box.}
    argument SOURCE { summary {A chart (`.000`) or an ENC_ROOT.} }
    example {tile57 cells US5MD1MC.000} {
        [{"name":"US5MD1MC","scale":12000,"edition":"4","update":"0","issueDate":"20240327","agency":550,"bbox":[-76.5,38.925,-76.425,39]}]
    }
    error {tile57 cells} {usage: tile57 cells}
    see {{tile57 cell} tile57_enc_charts}
}

command {tile57 cell} {
    group cli:Inspect
    synopsis {tile57 cell CHART}
    summary {Decodes one S-57 chart and prints a summary: the records, the bounds, the classes, and the geometry.}
    argument CHART { summary {An S-57 chart (`.000`).} }
    example {tile57 cell US5MD1MC.000} {
        data records: 12063
        cscl=1:12000
        geometry bounds: lon [-76.5000, -76.4250]  lat [38.9250, 39.0000]
    }
    error {tile57 cell} {usage: tile57 cell}
    see {{tile57 cells} {tile57 s101}}
}

command {tile57 features} {
    group cli:Inspect
    synopsis {tile57 features SOURCE ACR,...}
    summary {Prints the features of the named object classes as a GeoJSON FeatureCollection.}
    argument SOURCE { summary {A chart (`.000`) or an ENC_ROOT.} }
    argument ACR { summary {The acronyms of the object classes, such as `DEPARE,DRGARE`.} }
    example {tile57 features US5MD1MC.000 BOYLAT} {
        "type":"FeatureCollection"
        "OBJNAM":"Lake Ogleton Buoy 7"
        "LNAM":
    }
    error {tile57 features US5MD1MC.000} {usage: tile57 features}
    see {{tile57 explore} tile57_enc_features}
}

command {tile57 catalog} {
    group cli:Inspect
    synopsis {tile57 catalog CATALOG.031}
    summary {Decodes the catalogue file of an exchange set, and prints its entries as JSON: the file, the title, and the bounding box.}
    argument CATALOG.031 { summary {The catalogue file of an S-57 exchange set.} }
    error {tile57 catalog} {usage: tile57 catalog}
    see {tile57_enc_catalog}
}

command {tile57 s101} {
    group cli:Inspect
    synopsis {tile57 s101 CHART ?--features N?}
    summary {Inspects a native S-101 chart (S-100 Part 10a), and runs the portrayal rules on it.}
    description {
        The command prints whether the file is a native S-101 dataset. For such a dataset, it prints the coordinate factors, the counts of the records, the sizes of the code tables, a histogram of the feature classes, and a summary of the geometry. Then it runs the portrayal rules, and prints the count of features that drew, that were empty, and that had an error.

        The engine finds the format of each chart, so `tile57 png`, `tile57 bake`, and the C API read a native S-101 `.000` file. Use this command for inspection only.
    }
    argument CHART { summary {A chart (`.000`).} }
    option --features {
        synopsis {--features N}
        summary {Also prints the first N features with their attributes.}
    }
    example {tile57 s101 US5MD1MC.000} {
        detected S-101: false
    }
    see {{tile57 cell}}
}

command {tile57 inspect} {
    group cli:Inspect
    synopsis {tile57 inspect ARCHIVE ?Z X Y? ?-o FILE?}
    summary {Prints the zoom range and the tile counts of a PMTiles archive, or the layers of one stored tile.}
    argument ARCHIVE { summary {A PMTiles archive.} }
    argument {Z X Y} { summary {The address of one stored tile.} }
    option -o {
        synopsis {-o FILE}
        summary {With Z X Y, writes the raw bytes of the tile, after decompression, to FILE.}
    }
    example {tile57 inspect out/US5MD1MC/US5MD1MC.pmtiles} {
        zoom 0..16
    }
    example {tile57 inspect out/US5MD1MC/US5MD1MC.pmtiles 14 4711 6263} {
        tile 14/4711/6263:
        areas:
    }
    error {tile57 inspect} {usage: tile57 inspect}
    see {{tile57 tiledump} tile57_chart_get_info}
}

command {tile57 tiledump} {
    group cli:Inspect
    synopsis {tile57 tiledump TILE ?--prop KEY? ?--geom CLASS ?--coords?? ?--verts?}
    summary {Decodes one raw MLT or MVT tile, and prints its layers and the counts of its portrayal properties.}
    description {
        For each layer, the command prints the count of features of each geometry type, and histograms of the properties `class`, `symbol_name`, and `ls`.
    }
    argument TILE { summary {A raw tile file (MLT or MVT), such as the output of `tile57 compose-tile -o`.} }
    option --prop {
        synopsis {--prop KEY}
        summary {Adds a histogram of the property KEY, such as `cell`, `scamin`, or `band`.}
    }
    option --geom {
        synopsis {--geom CLASS}
        summary {Prints the geometry of each feature of one class.}
    }
    option --coords { summary {With `--geom`, prints the coordinates.} }
    option --verts {
        summary {Prints the features, the parts, and the vertices of each layer and class, sorted by the count of vertices.}
        description {It also prints the count of polygon rings with an area of less than one display pixel squared.}
    }
    example {tile57 compose-tile out 14 4711 6263 -o dump.mlt} {}
    example {tile57 tiledump dump.mlt --prop cell} {
        layer areas:
        cell=US5MD1MC
    }
    example {tile57 tiledump dump.mlt --verts} {
        class        feats   parts     verts   subpx
    }
    error {tile57 tiledump} {usage: tile57 tiledump}
    see {{tile57 inspect} {tile57 compose-tile}}
}

command {tile57 objlcount} {
    group cli:Inspect
    synopsis {tile57 objlcount CHART OBJL ?PRIM?}
    summary {Counts the features of one S-57 object class code in a chart, and prints each feature.}
    description {
        The command parses the chart with no assembly of the topology. Its first line gives the count of each primitive. Use it on each chart of an ENC_ROOT to find the charts that have a class.
    }
    argument CHART { summary {An S-57 chart (`.000`).} }
    argument OBJL { summary {The numeric code of the object class, such as 17 for BOYLAT.} }
    argument PRIM { summary {Only the features of this primitive: 1 (point), 2 (line), or 3 (area).} }
    example {tile57 objlcount US5MD1MC.000 17} {
        US5MD1MC.000 objl=17 point=26 line=0 area=0 none=0
    }
    error {tile57 objlcount US5MD1MC.000 BOYLAT} {error: objl must be an integer}
    see {{tile57 features}}
}

command {tile57 cases} {
    group cli:Inspect
    synopsis {tile57 cases index CHART... ?--instances? ?--max N? ?--rules DIR?}
    synopsis {tile57 cases ground --index FILE ?--manifest FILE? ?-o FILE? CHART...}
    summary {Prints where each item of the portrayal catalogue draws in each chart, and the typical ground of each item.}
    description {
        The command portrays each chart in four passes: the base pass, plain boundaries, simplified symbols, and the full sectors of the lights. It records each symbol of a point instruction, each line style of a line instruction, and each area pattern. The output is tab-separated text. A line `C` gives a chart: its name, edition, update, compilation scale, and bounding box. A line `I` gives an item of a chart and its count: the kind (`s` symbol, `l` line style, `p` pattern) and the ID. With `--instances`, a line `X` gives one place of an item: the longitude, the latitude, the SCAMIN, the primitive, and the pass. A chart that does not parse gives a line `F` with the error, and the run continues.

        The subcommand `ground` reads the case index (`index.json` of `scripts/catalogue-cases.sh build`) and writes JSON: the typical ground of each item, LANDA or one of the depth bands DEPIT, DEPVS, DEPMS, DEPMD, and DEPDW. For each case, it finds the land area or the depth area under the place on the given charts. The depth band uses the shallowest depth of the area and the contours 2 m, 10 m, and 30 m. The most common ground wins. An item with no case, from the list `uncovered` of the manifest, gets the ground of the S-101 rules that name it: land for a class on land, DEPVS for a class at the shore, DEPDW for a class of the open sea, and DEPMD for any other class. Each entry gives its source: `cases` or `rules`. An item with neither has no entry.
    }
    argument CHART { summary {An S-57 chart (`.000`). The updates beside it are applied.} }
    option --instances { summary {Also print the places of each item.} }
    option --index {
        synopsis {--index FILE}
        summary {With `ground`: the case index. It is necessary.}
    }
    option --manifest {
        synopsis {--manifest FILE}
        summary {With `ground`: the manifest, for the items with no case.}
    }
    option -o {
        synopsis {-o FILE}
        summary {With `ground`: the output file. The default is stdout.}
    }
    option --max {
        synopsis {--max N}
        summary {The most places of one item in one chart (default 50), spread over its places.}
    }
    option --rules {
        synopsis {--rules DIR}
        summary {A folder of S-101 portrayal rules in place of the rules that are in the program.}
    }
    example {tile57 cases index US5MD1MC.000} {
        US5MD1MC
        ACHARE51
    }
    error {tile57 cases} {needs the subcommand index or ground}
    error {tile57 cases ground US5MD1MC.000} {needs --index FILE}
    see {{tile57 objlcount} {tile57 sheet}}
}

command {tile57 raster} {
    group cli:Inspect
    synopsis {tile57 raster info CHART}
    summary {Prints what a raster chart declares: the zoom range, the encoding, the tile size, the row origin, the tile count, the bounds, and the scale.}
    description {
        The command also compares the zoom range in the file name of the chart with the zoom range in the file. [Raster charts](../../raster-charts/#inspect-one) gives an example.
    }
    argument CHART { summary {An MBTiles file, or a baked raster archive.} }
    error {tile57 raster} {usage: tile57 raster info}
    error {tile57 raster info absent.mbtiles} {error: absent.mbtiles: could not be opened}
    see {tile57_raster_chart_open tile57_raster_chart_get_info}
}
