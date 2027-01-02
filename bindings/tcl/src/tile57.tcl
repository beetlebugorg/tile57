# The Tcl part of the tile57:: package. The native commands tile57::_*
# call the Zig API of tile57 (bindings/tcl/src/binding.zig).
#
#   tile57::version
#   tile57::mariner defaults          ;# dict of the mariner settings
#   tile57::bake chart PATH           ;# the archive bytes of one chart
#   set c [tile57::chart open PATH]   ;# a handle command
#   set c [tile57::chart open -bytes BYTES]
#
#   A source chart (.000), S-57 or native S-101, has each update beside it that
#   applies. -bytes has no folder: it opens the base alone. An open does not fail
#   for an update that does not apply, so ask for the report.
#
#   $c info                           ;# dict: path, kind, features, update,
#                                     ;# complete (0: see report)
#   $c report                         ;# dict: standard, looked, applied, update,
#                                     ;# complete, cancelled, missingRecords, and
#                                     ;# unused, a list of dicts: file, update,
#                                     ;# reason, text. Empty for an archive that
#                                     ;# does not say.
#   $c png -at {LON LAT} -zoom Z -size {W H} ?-mariner DICT?
#   $c ppm -at {LON LAT} -zoom Z -size {W H} ?-mariner DICT?
#                                     ;# the same picture as raw pixels: for
#                                     ;# a photo of Tk, with no PNG to pack
#                                     ;# and unpack
#   $c query -at {LON LAT} ?-zoom Z? ?-mariner DICT?
#                                     ;# pick records: {class C attrs DICT}.
#                                     ;# With -mariner: what such a view shows
#   $c features ?CLASS?               ;# a cell: feature indexes
#   $c feature INDEX                  ;# a cell: dict of class, prim, attrs
#   $c settings ?DICT?                ;# a cell: the portrayal context
#   $c portray -feature INDEX         ;# a cell: {KEY VALUE} pairs
#   $c portray INDEX ?-trace 0|1? ?-mariner DICT?
#                                     ;# a cell: the dict of tile57::portray feature
#   $c at LON LAT ZOOM ?MAP?          ;# a cell: the features at a point. MAP
#                                     ;# is 1 for the zoom of a map with the
#                                     ;# generated style (tiles of 512 px)
#   $c display LON LAT ZOOM ?MAP? ?OFFICIAL?
#                                     ;# a cell: what they draw, in drawing
#                                     ;# order. OFFICIAL is the setting
#                                     ;# official_text of the mariner: dicts of kind, id, color,
#                                     ;# viewing_group, viewing_groups, priority,
#                                     ;# plane, class, feature
#   $c id                             ;# the number of the chart
#   $c close                          ;# an error while a compositor holds it
#
#   tile57::symbology list            ;# each item: a list of dicts
#   tile57::symbology png KIND ID ?-option value ...?
#       -palette day|dusk|night -size {W H} -ratio R -scale S
#       -rotation DEG -pivot 0|1 -bbox 0|1 -curve C -angle DEG
#       -length PX -phase {X Y} -ground TOKEN
#   tile57::enc charts PATH           ;# the charts of a cell or a folder
#   tile57::enc report PATH           ;# dict: complete, charts (each with its
#   tile57::enc report -bytes BYTES   ;# report as source), lost (not opened)
#   tile57::enc features PATH CLASSES ;# GeoJSON as a dict; its report names each
#                                     ;# chart that lacks an update. Empty when
#                                     ;# nothing matched in complete charts.
#   tile57::enc features -bytes BYTES CLASSES
#   tile57::enc objects ?-bytes? PATH|BYTES CLASSES
#                                     ;# the same form, for a search: one point,
#                                     ;# title, subtitle, and notes of each object
#   tile57::enc attributes CLASS      ;# dict: class, name, s101 (the S-101
#                                     ;# classes of the source, or empty),
#                                     ;# attributes (a list of dicts)
#   tile57::enc attribute ACRONYM     ;# dict: acronym, name, type, unit,
#                                     ;# values {CODE NAME ...}, source, s101
#   set m [tile57::compose open ?-partition BYTES? CHART ...]
#   $m meta                           ;# dict: minzoom maxzoom charts bounds
#   $m png -at {LON LAT} -zoom Z -size {W H} ?-mariner DICT?
#   $m ppm -at {LON LAT} -zoom Z -size {W H} ?-mariner DICT?
#   $m query -at {LON LAT} ?-zoom Z? ?-mariner DICT?
#   $m close
#
#   tile57::portray feature -spec JSON ?-mariner DICT? ?-trace 0|1?
#       a dict: features {FEATURE ...} timings {write_ms .. total_ms}
#       a FEATURE: id class prim s101 instructions raw items trace
#   tile57::portray png -spec JSON ?-option value ...?
#       -size {W H} -zoom Z -ratio R -palette day|dusk|night -ground TOKEN
#       -at {LON LAT} -draw {ID ...} -mariner DICT
#   tile57::stats ?-reset?            ;# the last 200 calls, oldest first:
#                                     ;# {cmd C ms MS bytes N ok 0|1}

namespace eval tile57 {
    variable seq 0
}

proc tile57::version {} {
    tile57::_version
}

proc tile57::mariner {op} {
    if {$op ne "defaults"} {
        error "bad op \"$op\": must be defaults"
    }
    tile57::_mariner defaults
}

proc tile57::bake {what path} {
    if {$what ne "chart"} {
        error "bad op \"$what\": must be chart"
    }
    tile57::_bake chart $path
}

# The options of a call as a dict, with the names in `allowed`.
proc tile57::Options {cmd allowed list} {
    if {[llength $list] % 2 != 0} {
        error "wrong # args: options of \"$cmd\" come in pairs"
    }
    set out {}
    foreach {k v} $list {
        if {$k ni $allowed} {
            error "bad option \"$k\": must be [join $allowed {, }]"
        }
        dict set out $k $v
    }
    return $out
}

proc tile57::chart {op args} {
    variable seq
    if {$op ne "open"} {
        error "bad op \"$op\": must be open"
    }
    switch -- [llength $args] {
        1 { set id [tile57::_chart open [lindex $args 0]] }
        2 {
            if {[lindex $args 0] ne "-bytes"} {
                error "wrong # args: should be \"tile57::chart open ?-bytes? path|bytes\""
            }
            set id [tile57::_chart openbytes [lindex $args 1]]
        }
        default { error "wrong # args: should be \"tile57::chart open ?-bytes? path|bytes\"" }
    }
    set cmd ::tile57::chart[incr seq]
    proc $cmd {op args} [string map [list ID $id CMD $cmd] {
        switch -- $op {
            close {
                tile57::_chart close ID
                rename CMD {}
            }
            id { return ID }
            png - ppm { tile57::View _chart $op ID "CMD" $args }
            portray { tile57::Portrayal ID "CMD" $args }
            query {
                set o [tile57::Options "CMD query" {-at -zoom -mariner} $args]
                set zoom 14
                if {[dict exists $o -zoom]} { set zoom [dict get $o -zoom] }
                if {![dict exists $o -at] || [llength [dict get $o -at]] != 2} {
                    error "query needs -at {lon lat}"
                }
                tile57::_chart query ID {*}[dict get $o -at] $zoom {*}[dict values [dict filter $o key -mariner]]
            }
            default { tile57::_chart $op ID {*}$args }
        }
    }]
    return $cmd
}

# The portray of a chart. `-feature INDEX` gives the {KEY VALUE} pairs, and
# INDEX first gives the dict of tile57::portray feature.
proc tile57::Portrayal {id cmd list} {
    if {[llength $list] == 2 && [lindex $list 0] eq "-feature"} {
        return [tile57::_chart portray $id [lindex $list 1]]
    }
    if {[llength $list] % 2 != 1} {
        error "wrong # args: should be \"$cmd portray index ?-trace 0|1? ?-mariner dict?\" or \"$cmd portray -feature index\""
    }
    set o [tile57::Options "$cmd portray" {-trace -mariner} [lrange $list 1 end]]
    set trace 0
    if {[dict exists $o -trace]} { set trace [dict get $o -trace] }
    set call [list tile57::_chart portrayal $id [lindex $list 0] $trace]
    if {[dict exists $o -mariner]} { lappend call [dict get $o -mariner] }
    {*}$call
}

proc tile57::portray {op args} {
    switch -- $op {
        feature { set allowed {-spec -mariner -trace} }
        png { set allowed {-spec -size -zoom -ratio -palette -ground -at -draw -mariner} }
        default { error "bad op \"$op\": must be feature or png" }
    }
    set o [tile57::Options "tile57::portray $op" $allowed $args]
    if {![dict exists $o -spec]} { error "portray $op needs -spec" }
    set mariner {}
    if {[dict exists $o -mariner]} { set mariner [dict get $o -mariner] }
    if {$op eq "feature"} {
        set trace 0
        if {[dict exists $o -trace]} { set trace [dict get $o -trace] }
        return [tile57::_portray feature [dict get $o -spec] $trace $mariner]
    }
    set p {}
    dict for {k v} $o {
        if {$k ni {-spec -mariner}} { dict set p [string range $k 1 end] $v }
    }
    tile57::_portray png [dict get $o -spec] $p $mariner
}

# The last calls of the native commands, the oldest first.
proc tile57::stats {args} {
    if {$args ni {{} -reset}} { error "wrong # args: should be \"tile57::stats ?-reset?\"" }
    tile57::_stats [expr {$args eq "-reset"}]
}

# The picture of a chart or a compositor: `native` is _chart or _compose, and
# `form` is png or ppm.
proc tile57::View {native form id cmd list} {
    set o [tile57::Options "$cmd $form" {-at -zoom -size -mariner} $list]
    foreach k {-at -zoom -size} {
        if {![dict exists $o $k]} { error "$form needs $k" }
    }
    set at [dict get $o -at]
    set size [dict get $o -size]
    if {[llength $at] != 2} { error "$form needs -at {lon lat}" }
    if {[llength $size] != 2} { error "$form needs -size {width height}" }
    set call [list tile57::$native $form $id {*}$at [dict get $o -zoom] {*}$size]
    if {[dict exists $o -mariner]} { lappend call [dict get $o -mariner] }
    {*}$call
}

proc tile57::symbology {op args} {
    switch -- $op {
        list {
            if {[llength $args] != 0} { error "wrong # args: should be \"tile57::symbology list\"" }
            tile57::_symbology list
        }
        png {
            if {[llength $args] < 2} {
                error "wrong # args: should be \"tile57::symbology png kind id ?-option value ...?\""
            }
            lassign $args kind id
            set o [tile57::Options "tile57::symbology png" \
                {-palette -size -ratio -scale -rotation -pivot -bbox -curve -angle -length -phase -ground} \
                [lrange $args 2 end]]
            set p {}
            dict for {k v} $o {
                switch -- $k {
                    -size {
                        if {[llength $v] != 2} { error "-size needs {width height}" }
                        dict set p px_w [lindex $v 0]
                        dict set p px_h [lindex $v 1]
                    }
                    -phase {
                        if {[llength $v] != 2} { error "-phase needs {x y}" }
                        dict set p phase_x [lindex $v 0]
                        dict set p phase_y [lindex $v 1]
                    }
                    -ratio { dict set p pixel_ratio $v }
                    -rotation { dict set p rotation_deg $v }
                    -angle { dict set p angle_deg $v }
                    -length { dict set p length_px $v }
                    default { dict set p [string range $k 1 end] $v }
                }
            }
            tile57::_symbology png $kind $id $p
        }
        default { error "bad op \"$op\": must be list or png" }
    }
}

proc tile57::enc {op args} {
    switch -- $op {
        charts {
            if {[llength $args] != 1} { error "wrong # args: should be \"tile57::enc charts path\"" }
            tile57::_enc charts [lindex $args 0]
        }
        features - objects {
            switch -- [llength $args] {
                2 { tile57::_enc $op {*}$args }
                3 {
                    if {[lindex $args 0] ne "-bytes"} {
                        error "wrong # args: should be \"tile57::enc $op ?-bytes? path|bytes classes\""
                    }
                    tile57::_enc ${op}bytes {*}[lrange $args 1 end]
                }
                default { error "wrong # args: should be \"tile57::enc $op ?-bytes? path|bytes classes\"" }
            }
        }
        report {
            if {[llength $args] == 2 && [lindex $args 0] eq "-bytes"} {
                return [tile57::_enc reportbytes [lindex $args 1]]
            }
            if {[llength $args] != 1} { error "wrong # args: should be \"tile57::enc report ?-bytes? path|bytes\"" }
            tile57::_enc report [lindex $args 0]
        }
        attributes {
            if {[llength $args] != 1} { error "wrong # args: should be \"tile57::enc attributes class\"" }
            tile57::_enc attributes [lindex $args 0]
        }
        attribute {
            if {[llength $args] != 1} { error "wrong # args: should be \"tile57::enc attribute acronym\"" }
            tile57::_enc attribute [lindex $args 0]
        }
        default { error "bad op \"$op\": must be charts, report, features, objects, attributes, or attribute" }
    }
}

proc tile57::compose {op args} {
    variable seq
    if {$op ne "open"} { error "bad op \"$op\": must be open" }
    set call [list tile57::_compose open]
    set part {}
    if {[lindex $args 0] eq "-partition"} {
        set part [lindex $args 1]
        set args [lrange $args 2 end]
    }
    if {[llength $args] == 0} {
        error "wrong # args: should be \"tile57::compose open ?-partition bytes? chart ?chart ...?\""
    }
    set ids {}
    foreach c $args { lappend ids [$c id] }
    lappend call $ids
    if {$part ne ""} { lappend call $part }
    set id [{*}$call]
    set cmd ::tile57::compose[incr seq]
    proc $cmd {op args} [string map [list ID $id CMD $cmd] {
        switch -- $op {
            close {
                tile57::_compose close ID
                rename CMD {}
            }
            meta { tile57::_compose meta ID }
            png - ppm { tile57::View _compose $op ID "CMD" $args }
            query {
                set o [tile57::Options "CMD query" {-at -zoom -mariner} $args]
                set zoom 14
                if {[dict exists $o -zoom]} { set zoom [dict get $o -zoom] }
                if {![dict exists $o -at] || [llength [dict get $o -at]] != 2} {
                    error "query needs -at {lon lat}"
                }
                tile57::_compose query ID {*}[dict get $o -at] $zoom {*}[dict values [dict filter $o key -mariner]]
            }
            default { error "bad op \"$op\": must be close, meta, png, ppm, or query" }
        }
    }]
    return $cmd
}
