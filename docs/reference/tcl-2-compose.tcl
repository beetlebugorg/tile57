# The Tcl commands: many charts as one (bindings/tcl/src/tile57.tcl).

command {tile57::compose open} {
    group tcl:Compose
    synopsis {tile57::compose open ?-partition BYTES? CHART ?CHART ...?}
    summary {Joins baked charts into one map, and gives a command for it.}
    description {
        Each CHART is a command from [`tile57::chart open`](../tile57-chart-open/), and its chart is a baked archive. At each place, the chart with the largest scale that covers the ground shows. The result is the name of a new command, and the examples keep it in the variable `compose`.

        BYTES are the contents of the file `partition.tpart` that a bake of a folder writes. With them, the open of many charts is faster. A partition of another set of charts is no error: the command makes the partition again.

        A chart with no coverage is left out, with no error. Compare `charts` of [`$compose meta`](../compose-meta/) with the count of your charts.

        A chart that its producer cancelled is left out too, with each copy of it that is not newer. When each chart is cancelled, the open fails. An archive from an earlier version of tile57 can have no mark of the cancellation, so bake its chart again.

        The compositor borrows the charts: close it before them.
    }
    status {TILE57 BADARG} {A chart is not a baked archive.}
    status {TILE57 OPEN} {No chart has a coverage, or each one is cancelled.}
    example {
        set chart [tile57::chart open -bytes [tile57::bake chart US5MD1MC.000]]
        set compose [tile57::compose open $chart]
        puts [dict get [$compose meta] charts]
        $compose close
        $chart close
    } {
        1
    }
    error {
        set chart [tile57::chart open US5MD1MC.000]
        tile57::compose open $chart
    } {is not a baked archive}
    see {{$compose meta} {$compose png} {tile57::bake chart} tile57_compose_open}
}

command {$compose meta} {
    group tcl:Compose
    synopsis {$compose meta}
    summary {Gives a dict with the zoom range, the count of the charts, and the bounds.}
    description {
        The keys are `minzoom`, `maxzoom`, `charts`, and `bounds`. `bounds` is the list west, south, east, and north, in degrees.
    }
    example {
        set chart [tile57::chart open -bytes [tile57::bake chart US5MD1MC.000]]
        set compose [tile57::compose open $chart]
        puts [dict get [$compose meta] bounds]
        $compose close
        $chart close
    } {
        -76.5 38.925 -76.425 39.0
    }
    see {{tile57::compose open}}
}

command {$compose png} {
    group tcl:Compose
    synopsis {$compose png -at {LON LAT} -zoom ZOOM -size {WIDTH HEIGHT} ?-mariner SETTINGS?}
    summary {Draws a view of all charts, and gives the bytes of a PNG.}
    description {
        The options and the errors are those of [`$chart png`](../chart-png/).
    }
    status {TILE57 BADARG} {The size is out of range.}
    status {TILE57 SETTING} {A key of SETTINGS is unknown, or its value is not valid.}
    status {TILE57 RENDER} {The engine cannot draw the view.}
    example {
        set chart [tile57::chart open -bytes [tile57::bake chart US5MD1MC.000]]
        set compose [tile57::compose open $chart]
        set png [$compose png -at {-76.475 38.975} -zoom 13.5 -size {800 600}]
        puts [string range $png 1 3]
        $compose close
        $chart close
    } {
        PNG
    }
    see {{$chart png} {$compose ppm} {tile57::mariner defaults} tile57_compose_png}
}

command {$compose ppm} {
    group tcl:Compose
    synopsis {$compose ppm -at {LON LAT} -zoom ZOOM -size {WIDTH HEIGHT} ?-mariner SETTINGS?}
    summary {Draws a view of all charts, and gives raw pixels in the format PPM.}
    description {
        The options are those of [`$chart png`](../chart-png/), and the bytes are for a photo image of Tk, as with [`$chart ppm`](../chart-ppm/).
    }
    status {TILE57 BADARG} {The size is out of range.}
    status {TILE57 SETTING} {A key of SETTINGS is unknown, or its value is not valid.}
    status {TILE57 RENDER} {The engine cannot draw the view.}
    see {{$compose png} {$chart ppm}}
}

command {$compose query} {
    group tcl:Compose
    synopsis {$compose query -at {LON LAT} ?-zoom ZOOM? ?-mariner SETTINGS?}
    summary {Finds the features at a point in the chart that shows there.}
    description {
        The result is a list of dicts with `class` and `attrs`, as with [`$chart query`](../chart-query/). ZOOM is the zoom of the view, and 14 is the default.
    }
    option -mariner {
        synopsis {-mariner SETTINGS}
        summary {A dict of settings, as for a picture. The result then has only the features that such a picture shows. With no `-mariner`, no setting hides a feature: the list also has a note of the producer (`M_NPUB`), which a picture with the defaults does not show.}
    }
    status {TILE57 SETTING} {A key of SETTINGS is unknown, or its value is not valid.}
    status {TILE57 RENDER} {The engine cannot read the charts at that place.}
    example {
        set chart [tile57::chart open -bytes [tile57::bake chart US5MD1MC.000]]
        set compose [tile57::compose open $chart]
        set found [$compose query -at {-76.475 38.975} -zoom 14]
        puts [dict get [lindex $found 0] class]
        $compose close
        $chart close
    } {
        DEPARE
    }
    see {{$chart query} tile57_compose_query}
}

command {$compose close} {
    group tcl:Compose
    synopsis {$compose close}
    summary {Closes the compositor, and deletes its command.}
    description {
        The charts stay open. After this call you can close them.
    }
    see {{tile57::compose open} {$chart close}}
}
