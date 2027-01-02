# The Tcl commands: the data of source charts, and the symbols
# (bindings/tcl/src/tile57.tcl).

command {tile57::enc charts} {
    group {tcl:Source data}
    synopsis {tile57::enc charts PATH}
    summary {Lists the charts of a chart file or of a folder.}
    description {
        PATH is a chart file (`.000`) or a folder of charts. The result has one dict for each chart: `name`, `scale` (the N of 1:N), `edition`, `update`, `issueDate`, `agency`, and `bbox` (west, south, east, and north, in degrees).
    }
    status {TILE57 OPEN} {The command cannot open PATH.}
    status {TILE57 DENIED} {The program that has the interpreter does not allow a read of PATH.}
    example {
        foreach chart [tile57::enc charts US5MD1MC.000] {
            puts "[dict get $chart name] 1:[dict get $chart scale]"
        }
    } {
        US5MD1MC 1:12000
    }
    see {{tile57::enc report} {tile57 cells} tile57_enc_charts}
}

command {tile57::enc report} {
    group {tcl:Source data}
    synopsis {tile57::enc report PATH}
    synopsis {tile57::enc report -bytes BYTES}
    summary {Says for each chart which updates are used, and which are not and why.}
    description {
        PATH is a chart file (`.000`) or a folder of charts. The result is a dict:

        | Key | Value |
        |---|---|
        | `complete` | 1 when each chart opened with all of its data and updates. |
        | `charts` | A list of dicts: `file`, `name`, and `source`. `source` is the dict of [`$chart report`](../chart-report/). |
        | `lost` | A list of dicts for the files that did not open: `file` and `text`. |
    }
    status {TILE57 OPEN} {The command cannot open PATH.}
    status {TILE57 DENIED} {The program that has the interpreter does not allow a read of PATH.}
    status {TILE57 PARSE} {The bytes are not a chart.}
    example {
        set report [tile57::enc report US5MD1MC.000]
        puts "complete: [dict get $report complete], lost: [llength [dict get $report lost]]"
    } {
        complete: 1, lost: 0
    }
    see {{$chart report} tile57_enc_report}
}

command {tile57::enc features} {
    group {tcl:Source data}
    synopsis {tile57::enc features PATH CLASSES}
    synopsis {tile57::enc features -bytes BYTES CLASSES}
    summary {Gives the features of some object classes, with their geometry, as GeoJSON in a dict.}
    description {
        PATH is a chart file (`.000`) or a folder of charts. CLASSES are acronyms of S-57 with a comma between them, such as `BOYLAT,LIGHTS`.

        The result is a FeatureCollection as a dict. `features` is a list of dicts with `geometry` and `properties`. `properties` has the class and the attributes. The key `report` is there when a chart lacks an update, and names it. The result is empty when nothing matched and no chart lacks an update.
    }
    status {TILE57 OPEN} {The command cannot open PATH.}
    status {TILE57 DENIED} {The program that has the interpreter does not allow a read of PATH.}
    status {TILE57 PARSE} {The bytes are not a chart.}
    example {
        set found [tile57::enc features US5MD1MC.000 BOYLAT]
        set buoy [lindex [dict get $found features] 0]
        puts [dict get $buoy geometry coordinates]
        puts [dict get $buoy properties OBJNAM]
    } {
        -76.4725278 38.9471111
        Lake Ogleton Buoy 7
    }
    see {{$chart features} {tile57 features} tile57_enc_features}
}

command {tile57::enc objects} {
    group {tcl:Source data}
    synopsis {tile57::enc objects PATH CLASSES}
    synopsis {tile57::enc objects -bytes BYTES CLASSES}
    summary {Gives one place and the words of each object of some object classes, for a search.}
    description {
        PATH is a chart file (`.000`) or a folder of charts. CLASSES are acronyms of S-57 with a comma between them, such as `BOYLAT,LIGHTS`.

        The result has the form of [`tile57::enc features`](../tile57-enc-features/). The geometry of each object is a Point, inside an area or on a line. `properties` has `class`, `name` (when the chart names the object), `title`, `subtitle` (when there is one), and `notes`, a list. Soundings and features with no geometry are left out.
    }
    status {TILE57 OPEN} {The command cannot open PATH.}
    status {TILE57 DENIED} {The program that has the interpreter does not allow a read of PATH.}
    status {TILE57 PARSE} {The bytes are not a chart.}
    example {
        set found [tile57::enc objects US5MD1MC.000 BOYLAT]
        set buoy [lindex [dict get $found features] 0]
        puts [dict get $buoy geometry coordinates]
        puts [dict get $buoy properties title]
    } {
        -76.4725278 38.9471111
        Lake Ogleton Buoy 7
    }
    see {{tile57::enc features} {tile57 objects} tile57_enc_objects}
}

command {tile57::enc attributes} {
    group {tcl:Source data}
    synopsis {tile57::enc attributes CLASS}
    summary {Describes an object class of S-57 and its attributes.}
    description {
        The result is a dict: `class`, `name` (the name in English), `s101` (the S-101 classes that the class becomes, or empty), and `attributes`, a list of dicts with the form of [`tile57::enc attribute`](../tile57-enc-attribute/).
    }
    status {TILE57 UNKNOWN_CLASS} {S-57 has no class with that acronym.}
    example {
        set class [tile57::enc attributes BOYLAT]
        puts "[dict get $class name], in S-101: [dict get $class s101]"
    } {
        Buoy Lateral, in S-101: LateralBuoy
    }
    error {tile57::enc attributes NOPE} {unknown S-57 object class "NOPE"}
    see {{tile57::enc attribute} {$chart feature}}
}

command {tile57::enc attribute} {
    group {tcl:Source data}
    synopsis {tile57::enc attribute ACRONYM}
    summary {Describes one attribute of S-57 and its values.}
    description {
        The result is a dict:

        | Key | Value |
        |---|---|
        | `acronym`, `name` | The acronym, and the name in English. |
        | `type` | The type of the value, one of `enum`, `list`, `integer`, `float`, `string`, and `unknown`. |
        | `unit` | The unit, or empty. |
        | `values` | For an `enum` or a `list`, a dict from each code to its name. |
        | `source` | Where the description comes from. |
        | `s101` | The attribute of S-101, or empty. |
    }
    status {TILE57 UNKNOWN_ATTRIBUTE} {S-57 has no attribute with that acronym.}
    example {
        set category [tile57::enc attribute CATLAM]
        puts [dict get $category values 1]
    } {
        port-hand lateral mark
    }
    error {tile57::enc attribute NOPE} {unknown S-57 attribute "NOPE"}
    see {{tile57::enc attributes}}
}

command {tile57::symbology list} {
    group tcl:Symbols
    synopsis {tile57::symbology list}
    summary {Lists the symbols, line styles, patterns, and colors of the portrayal catalogue.}
    description {
        The result is a dict:

        | Key | Value |
        |---|---|
        | `px_per_mm` | The pixels in one millimeter at the true size. |
        | `symbols` | A list of dicts: `id`, `desc`, and `bounds`, in millimeters from the pivot. |
        | `linestyles` | A list of dicts: `id` and `desc`. |
        | `patterns` | A list of dicts: `id`, `desc`, and `cell`, the size of one repeat in millimeters. |
        | `colors` | A dict with `day`, `dusk`, and `night`. Each has a list of dicts: `token`, `desc`, `hex`, and `rgb`. |
    }
    example {
        set list [tile57::symbology list]
        puts [dict get [lindex [dict get $list linestyles] 0] id]
    } {
        ACHARE51
    }
    see {{tile57::symbology png}}
}

command {tile57::symbology png} {
    group tcl:Symbols
    synopsis {tile57::symbology png KIND ID ?OPTION VALUE ...?}
    summary {Draws one item of the portrayal catalogue, and gives the bytes of a PNG.}
    description {
        KIND is `symbol`, `linestyle`, or `pattern`. ID is an `id` from [`tile57::symbology list`](../tile57-symbology-list/). The result is empty when the catalogue has no such item.
    }
    option -palette {
        synopsis {-palette day|dusk|night}
        summary {The colors. `day` is the default.}
    }
    option -size {
        synopsis {-size {WIDTH HEIGHT}}
        summary {The size of the box in pixels. 256 by 256 is the default.}
    }
    option -ratio {
        synopsis {-ratio RATIO}
        summary {The pixels of the display in one pixel of the box: 2 gives a PNG of twice the size.}
    }
    option -scale {
        synopsis {-scale SCALE}
        summary {The size of the item. 1 is its true size, and 64 is the largest.}
    }
    option -ground {
        synopsis {-ground TOKEN}
        summary {A color token for the ground, such as `DEPDW`. The default is `NODTA`, the color of an area with no data.}
    }
    option -rotation {
        synopsis {-rotation DEGREES}
        summary {A symbol: turns it clockwise about its pivot.}
    }
    option -pivot {
        synopsis {-pivot 0|1}
        summary {A symbol: 1 marks the pivot with a red cross.}
    }
    option -bbox {
        synopsis {-bbox 0|1}
        summary {A symbol: 1 draws a gray box around it.}
    }
    option -curve {
        synopsis {-curve CURVE}
        summary {A line style: the bend of the line, from -1 to 1. 0 is straight.}
    }
    option -angle {
        synopsis {-angle DEGREES}
        summary {A line style: the direction of the line, clockwise from east.}
    }
    option -length {
        synopsis {-length PIXELS}
        summary {A line style: the length from end to end. 0 fills the box.}
    }
    option -phase {
        synopsis {-phase {X Y}}
        summary {A pattern: the place where the pattern starts, in pixels from the corner.}
    }
    status {TILE57 BADARG} {KIND is unknown, or a number is out of range. The message has the name of it.}
    status {TILE57 SETTING} {A value has the wrong type.}
    status {TILE57 RENDER} {The engine cannot draw the item.}
    example {
        set png [tile57::symbology png symbol BOYCAN11 -size {64 64} -scale 2 -ground DEPDW]
        puts [string range $png 1 3]
    } {
        PNG
    }
    see {{tile57::symbology list}}
}
