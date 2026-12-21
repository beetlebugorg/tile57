# The Tcl part of the tile57:: package. The native command tile57::_chart
# calls the Zig API of tile57 (tools/spec/main.zig).
#
#   set c [tile57::chart open PATH]  ;# a handle command
#   $c info                          ;# dict: path, features
#   $c features ?CLASS?              ;# feature indexes
#   $c feature INDEX                 ;# dict: class, prim, attrs
#   $c settings ?DICT?               ;# the portrayal context (tile57 names)
#   $c portray -feature INDEX        ;# drawing instructions: {KEY VALUE} pairs
#   $c query -at {LON LAT} ?-zoom Z? ;# pick records: {class C attrs DICT}
#   $c close

namespace eval tile57 {
    variable seq 0
}

proc tile57::chart {op args} {
    variable seq
    if {$op ne "open" || [llength $args] != 1} {
        error "wrong # args: should be \"tile57::chart open path\""
    }
    set id [tile57::_chart open [lindex $args 0]]
    set cmd ::tile57::chart[incr seq]
    proc $cmd {op args} [string map [list ID $id CMD $cmd] {
        switch -- $op {
            close {
                tile57::_chart close ID
                rename CMD {}
            }
            portray {
                if {[llength $args] != 2 || [lindex $args 0] ne "-feature"} {
                    error "wrong # args: should be \"CMD portray -feature id\""
                }
                tile57::_chart portray ID [lindex $args 1]
            }
            query {
                set zoom 14
                set at {}
                foreach {k v} $args {
                    switch -- $k {
                        -at { set at $v }
                        -zoom { set zoom $v }
                        default { error "bad option \"$k\": must be -at or -zoom" }
                    }
                }
                if {[llength $at] != 2} { error "query needs -at {lon lat}" }
                tile57::_chart query ID {*}$at $zoom
            }
            default { tile57::_chart $op ID {*}$args }
        }
    }]
    return $cmd
}
