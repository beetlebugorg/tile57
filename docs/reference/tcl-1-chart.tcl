# The Tcl commands: a bake, and the handle of a chart
# (bindings/tcl/src/tile57.tcl and binding.zig).

command {tile57::bake chart} {
    group tcl:Charts
    synopsis {tile57::bake chart PATH}
    summary {Bakes one source chart, and gives the bytes of its archive.}
    description {
        PATH is a chart file (`.000`) of S-57 or of S-101. The bake applies the updates of the chart. An update that does not fit gives no error. To find one, open the archive and use [`$chart report`](../chart-report/). Write the bytes to a file in binary mode, or give them to [`tile57::chart open -bytes`](../tile57-chart-open/).

        A folder of charts needs the program: [`tile57 bake`](../tile57-bake/).
    }
    status {TILE57 OPEN} {The command cannot open PATH.}
    status {TILE57 DENIED} {The program that has the interpreter does not allow a read of PATH.}
    status {TILE57 PARSE} {The file is not a chart that the engine can bake.}
    example {
        set archive [tile57::bake chart US5MD1MC.000]
        set f [open US5MD1MC.pmtiles wb]
        puts -nonewline $f $archive
        close $f
        puts [file exists US5MD1MC.pmtiles]
    } {
        1
    }
    error {tile57::bake chart nope.000} {cannot open "nope.000"}
    see {{tile57::chart open} {tile57 bake} tile57_bake_chart_bytes}
}

command {tile57::chart open} {
    group tcl:Charts
    synopsis {tile57::chart open PATH}
    synopsis {tile57::chart open -bytes BYTES}
    summary {Opens a chart, and gives a command for it.}
    description {
        The chart is a source chart (`.000`) of S-57 or of S-101, or a baked archive (`.pmtiles`). The result is the name of a new command, and the examples keep it in the variable `chart`. The commands `$chart info`, `$chart png`, and the others on this page of the index are its methods.

        A source chart has each update beside it that applies. An update that does not apply is no error: [`$chart report`](../chart-report/) names it. Bytes have no folder, so `-bytes` opens the base alone.

        The first picture or query of a source chart runs the portrayal of the whole chart. A baked archive has that work done, so it is the form for a map that moves.

        Close the chart with [`$chart close`](../chart-close/). Use an interpreter and its charts from one thread.
    }
    status {TILE57 OPEN} {The command cannot open PATH.}
    status {TILE57 DENIED} {The program that has the interpreter does not allow a read of PATH.}
    status {TILE57 PARSE} {The file or the bytes are not a chart.}
    status {TILE57 BADARG} {The bytes are larger than the limit of the program, or they are not bytes: a character is above U+00FF.}
    example {
        set chart [tile57::chart open US5MD1MC.000]
        puts [dict get [$chart info] kind]
        $chart close
    } {
        cell
    }
    error {tile57::chart open nope.000} {cannot open "nope.000"}
    error {tile57::chart open -bytes junk} {cannot open "(bytes)": ISO 8211 record shorter than its leader}
    see {{$chart info} {$chart png} {$chart close} {tile57::compose open} tile57_chart_open}
}

command {$chart info} {
    group tcl:Charts
    synopsis {$chart info}
    summary {Gives a dict with the path, the kind, and the state of the chart.}
    description {
        | Key | Value |
        |---|---|
        | `path` | The full path, or `(bytes)`. |
        | `kind` | `cell` for a source chart, and `archive` for a baked one. |
        | `features` | The number of the features of a source chart. 0 for an archive. |
        | `update` | The number of the last update that is in the chart. |
        | `complete` | 1 when the chart has all of its data and updates. With 0, ask [`$chart report`](../chart-report/). |
    }
    example {
        set chart [tile57::chart open US5MD1MC.000]
        set info [$chart info]
        puts "[dict get $info features] features, complete: [dict get $info complete]"
        $chart close
    } {
        3289 features, complete: 1
    }
    see {{$chart report} tile57_chart_get_info}
}

command {$chart report} {
    group tcl:Charts
    synopsis {$chart report}
    summary {Says which updates are in the chart, and which are not and why.}
    description {
        The result is a dict:

        | Key | Value |
        |---|---|
        | `standard` | `s57` or `s101`. |
        | `looked` | 1 when the engine looked for updates. 0 for a chart from bytes, as bytes have no folder. |
        | `applied` | The count of the updates that the engine applied. |
        | `update` | The number of the last update that is in the chart. |
        | `complete` | 1 when no update and no record is missing. |
        | `cancelled` | 1 when the producer withdrew the chart. |
        | `missingRecords` | The count of the records that the base states and does not have. |
        | `unused` | A list of dicts, one for each update that is not in the chart: `file`, `update`, `reason`, and `text`. [`tile57_enc_report`](../tile57_enc_report/) has the reasons. |

        The result is empty for an archive with no report, such as one of another program.
    }
    example {
        set chart [tile57::chart open US5MD1MC.000]
        set report [$chart report]
        puts "applied: [dict get $report applied], not used: [llength [dict get $report unused]]"
        $chart close
    } {
        applied: 0, not used: 0
    }
    see {{$chart info} {tile57::enc report} tile57_chart_report}
}

command {$chart png} {
    group tcl:Charts
    synopsis {$chart png -at {LON LAT} -zoom ZOOM -size {WIDTH HEIGHT} ?-mariner SETTINGS?}
    summary {Draws a view of the chart, and gives the bytes of a PNG.}
    description {
        The options `-at`, `-zoom`, and `-size` are necessary. North is up.
    }
    option -at {
        synopsis {-at {LON LAT}}
        summary {The middle of the picture, in degrees.}
    }
    option -zoom {
        synopsis {-zoom ZOOM}
        summary {The zoom, with tiles of 256 px. It can have a fraction, and it is at most 24. A map with tiles of 512 px gives its own zoom plus 1.}
    }
    option -size {
        synopsis {-size {WIDTH HEIGHT}}
        summary {The size of the picture, 1 to 8192 px on each side.}
    }
    option -mariner {
        synopsis {-mariner SETTINGS}
        summary {A dict of settings, such as the safety contour and the colors for the night. Each key that is not there has its default. [`tile57::mariner defaults`](../tile57-mariner-defaults/) has the keys.}
    }
    status {TILE57 BADARG} {The size is out of range.}
    status {TILE57 SETTING} {A key of SETTINGS is unknown, or its value is not valid.}
    status {TILE57 RENDER} {The engine cannot draw the view.}
    example {
        set chart [tile57::chart open US5MD1MC.000]
        set png [$chart png -at {-76.475 38.975} -zoom 14 -size {800 600} \
            -mariner {scheme night safety_contour 5}]
        set f [open night.png wb]
        puts -nonewline $f $png
        close $f
        puts [string range $png 1 3]
        $chart close
    } {
        PNG
    }
    error {
        set chart [tile57::chart open US5MD1MC.000]
        $chart png -at {-76.475 38.975} -zoom 14 -size {9000 600}
    } {the size must be 1 to 8192 px on each side}
    see {{$chart ppm} {tile57::mariner defaults} {tile57 png} tile57_chart_png}
}

command {$chart ppm} {
    group tcl:Charts
    synopsis {$chart ppm -at {LON LAT} -zoom ZOOM -size {WIDTH HEIGHT} ?-mariner SETTINGS?}
    summary {Draws a view of the chart, and gives raw pixels in the format PPM.}
    description {
        The options are those of [`$chart png`](../chart-png/), and the picture is the same. A photo image of Tk takes the bytes with `image create photo -data`. It is faster than a PNG, as nothing is packed and unpacked. The bytes are three for each pixel, after a header.
    }
    status {TILE57 BADARG} {The size is out of range.}
    status {TILE57 SETTING} {A key of SETTINGS is unknown, or its value is not valid.}
    status {TILE57 RENDER} {The engine cannot draw the view.}
    example {
        set chart [tile57::chart open US5MD1MC.000]
        set ppm [$chart ppm -at {-76.475 38.975} -zoom 14 -size {400 300}]
        puts [string range $ppm 0 1]
        $chart close
    } {
        P6
    }
    see {{$chart png}}
}

command {$chart query} {
    group tcl:Charts
    synopsis {$chart query -at {LON LAT} ?-zoom ZOOM? ?-mariner SETTINGS?}
    summary {Finds the features at a point, for the cursor pick of S-52 (section 10.8).}
    description {
        The result is a list with one dict for each feature: `class` is the acronym of the object class, and `attrs` is a dict of its attributes. An area that holds the point, a line near the point, and a symbol whose mark covers the point are in it. The list is empty when nothing is there.

        ZOOM is the zoom of the view, and 14 is the default. The result has the features that show at that zoom, and "near" means near on the screen.
    }
    option -mariner {
        synopsis {-mariner SETTINGS}
        summary {A dict of settings, as for a picture. The result then has only the features that such a picture shows. With no `-mariner`, no setting hides a feature: the list also has a note of the producer (`M_NPUB`), which a picture with the defaults does not show.}
    }
    status {TILE57 SETTING} {A key of SETTINGS is unknown, or its value is not valid.}
    status {TILE57 RENDER} {The engine cannot read the chart at that place.}
    example {
        set chart [tile57::chart open US5MD1MC.000]
        foreach feature [$chart query -at {-76.475 38.975}] {
            if {[dict get $feature class] eq "DEPARE"} { puts [dict get $feature attrs] }
        }
        $chart close
    } {
        DRVAL1 5.4 DRVAL2 18.2
    }
    see {{$chart feature} {tile57::enc attributes} tile57_chart_query}
}

command {$chart features} {
    group tcl:Charts
    synopsis {$chart features ?CLASS?}
    summary {Lists the features of a source chart, as numbers.}
    description {
        CLASS is the acronym of an object class of S-57, such as `BOYLAT`. For a chart of S-101, it can be the name of an S-101 class too, such as `LateralBuoy`. With no CLASS, the list has each feature. A class that the chart does not have gives an empty list.

        The numbers are good for [`$chart feature`](../chart-feature/), while the chart is open.
    }
    status {TILE57 BADARG} {The chart is a baked archive: it has no features.}
    example {
        set chart [tile57::chart open US5MD1MC.000]
        puts "[llength [$chart features]] features, [llength [$chart features DEPCNT]] depth contours"
        $chart close
    } {
        3289 features, 289 depth contours
    }
    see {{$chart feature} {tile57::enc features}}
}

command {$chart feature} {
    group tcl:Charts
    synopsis {$chart feature INDEX}
    summary {Gives one feature of a source chart as a dict.}
    description {
        INDEX is a number from [`$chart features`](../chart-features/). The dict has `class`, `prim` (`point`, `line`, `area`, or `none`), and `attrs`, the dict of the attributes. An attribute with the value `""` is in the chart, and its value is unknown: a wreck with an empty `VALSOU` has a depth that nobody knows, and not the depth 0. For the geometry, use [`tile57::enc features`](../tile57-enc-features/).
    }
    status {TILE57 BADARG} {The chart is a baked archive, or it has no feature INDEX.}
    example {
        set chart [tile57::chart open US5MD1MC.000]
        set buoy [$chart feature [lindex [$chart features BOYLAT] 0]]
        puts "[dict get $buoy prim]: [dict get $buoy attrs OBJNAM]"
        $chart close
    } {
        point: Lake Ogleton Buoy 7
    }
    see {{$chart features} {tile57::enc attributes}}
}

command {$chart close} {
    group tcl:Charts
    synopsis {$chart close}
    summary {Closes the chart, and deletes its command.}
    description {
        A compositor borrows its charts, so close it first. A program that ends its interpreter closes the charts that are still open.
    }
    status {TILE57 BADARG} {A compositor holds the chart.}
    example {
        set chart [tile57::chart open US5MD1MC.000]
        $chart close
        puts [llength [info commands $chart]]
    } {
        0
    }
    see {{tile57::chart open} {$compose close}}
}

command {tile57::mariner defaults} {
    group tcl:Charts
    synopsis {tile57::mariner defaults}
    summary {Gives the settings of the mariner and their defaults as a dict.}
    description {
        The option `-mariner` of a picture takes a dict with some of these keys. The names are those of the C struct `tile57_mariner`, and depths are in meters. [`tile57_mariner_defaults`](../tile57_mariner_defaults/) belongs to the same settings.
    }
    example {
        set settings [tile57::mariner defaults]
        puts "[dict get $settings scheme] [dict get $settings safety_contour]"
    } {
        day 10.0
    }
    see {{$chart png} {$compose png} tile57_mariner_defaults}
}
