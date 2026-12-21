# The Tcl part of the tile57:: package. The native commands tile57::_*
# call the Zig API of tile57 (bindings/tcl/src/binding.zig).
#
#   tile57::version
#   tile57::mariner defaults          ;# dict of the mariner settings
#   tile57::bake chart PATH           ;# the archive bytes of one chart
#   set c [tile57::chart open PATH]   ;# a handle command
#   set c [tile57::chart open -bytes BYTES]
#
#   $c info                           ;# dict: path, kind, features
#   $c png -at {LON LAT} -zoom Z -size {W H} ?-mariner DICT?
#   $c query -at {LON LAT} ?-zoom Z?  ;# pick records: {class C attrs DICT}
#   $c features ?CLASS?               ;# a cell: feature indexes
#   $c feature INDEX                  ;# a cell: dict of class, prim, attrs
#   $c settings ?DICT?                ;# a cell: the portrayal context
#   $c portray -feature INDEX         ;# a cell: {KEY VALUE} pairs
#   $c at LON LAT ZOOM                ;# a cell: the features at a point
#   $c close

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
            png {
                set o [tile57::Options "CMD png" {-at -zoom -size -mariner} $args]
                foreach k {-at -zoom -size} {
                    if {![dict exists $o $k]} { error "png needs $k" }
                }
                set at [dict get $o -at]
                set size [dict get $o -size]
                if {[llength $at] != 2} { error "png needs -at {lon lat}" }
                if {[llength $size] != 2} { error "png needs -size {width height}" }
                set call [list tile57::_chart png ID {*}$at [dict get $o -zoom] {*}$size]
                if {[dict exists $o -mariner]} { lappend call [dict get $o -mariner] }
                {*}$call
            }
            portray {
                if {[llength $args] != 2 || [lindex $args 0] ne "-feature"} {
                    error "wrong # args: should be \"CMD portray -feature id\""
                }
                tile57::_chart portray ID [lindex $args 1]
            }
            query {
                set o [tile57::Options "CMD query" {-at -zoom} $args]
                set zoom 14
                if {[dict exists $o -zoom]} { set zoom [dict get $o -zoom] }
                if {![dict exists $o -at] || [llength [dict get $o -at]] != 2} {
                    error "query needs -at {lon lat}"
                }
                tile57::_chart query ID {*}[dict get $o -at] $zoom
            }
            default { tile57::_chart $op ID {*}$args }
        }
    }]
    return $cmd
}
