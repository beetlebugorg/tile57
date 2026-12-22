# The search of the symbology app.
#
#   symbology::search match KIND QUERY ITEMS  ;# the IDs that match, in rank order
#
# ITEMS is a list of dicts. A symbol, a line style, or a pattern has the
# keys id and desc (or description). A colour has the keys token (or id),
# desc, hex, and rgb (a list of three numbers). KIND is the kind of the
# items: colour (or colours, color, colors) for the colours, any other
# value for the rest.
#
# The rank of a match, best first:
#
#   0  the ID is the query, with no regard to case
#   1  the ID starts with the query
#   2  the ID has the query
#   3  a colour has the hex or the RGB of the query
#   4  the description has the query
#
# The items of one rank keep their order. An empty query matches each item.
# The hex of the query has "#" or no "#". The RGB of the query is "r,g,b"
# or "r g b".
#
# This file is pure Tcl 8.6, with no Tk and no file I/O.

namespace eval symbology::search {
    namespace export match
    namespace ensemble create
}

proc symbology::search::Field {item args} {
    foreach k $args {
        if {[dict exists $item $k]} {return [dict get $item $k]}
    }
    return {}
}

# The query as three numbers, or the empty list.
proc symbology::search::RgbQuery {q} {
    set q [string trim $q]
    if {[regexp -nocase {^rgb\s*\((.*)\)$} $q -> inner]} {set q $inner}
    if {![regexp {^\s*([0-9]{1,3})\s*[, ]\s*([0-9]{1,3})\s*[, ]\s*([0-9]{1,3})\s*$} $q -> r g b]} {
        return {}
    }
    set out {}
    foreach v [list $r $g $b] {
        set v [scan $v %d]
        if {$v > 255} {return {}}
        lappend out $v
    }
    return $out
}

proc symbology::search::match {kind query items} {
    set colour [expr {[string tolower $kind] in {colour colours color colors}}]
    set q [string tolower [string trim $query]]
    set rgb {}
    set hex {}
    if {$colour} {
        set rgb [RgbQuery $q]
        if {[regexp {^#?([0-9a-f]{1,6})$} $q -> h]} {set hex $h}
    }
    set ranked {}
    set n 0
    foreach item $items {
        set id [Field $item id token]
        set lid [string tolower $id]
        set rank -1
        if {$q eq ""} {
            set rank 0
        } elseif {$lid eq $q} {
            set rank 0
        } elseif {[string first $q $lid] == 0} {
            set rank 1
        } elseif {[string first $q $lid] > 0} {
            set rank 2
        } elseif {$colour && [ColourMatch $item $hex $rgb $q]} {
            set rank 3
        } elseif {[string first $q [string tolower [Field $item desc description]]] >= 0} {
            set rank 4
        }
        if {$rank >= 0} {
            lappend ranked [list $rank $n $id]
        }
        incr n
    }
    set out {}
    foreach r [lsort -integer -index 0 [lsort -integer -index 1 $ranked]] {
        lappend out [lindex $r 2]
    }
    return $out
}

proc symbology::search::ColourMatch {item hex rgb q} {
    set h [string tolower [string trimleft [Field $item hex] #]]
    set c [Field $item rgb]
    if {$c eq "" && [regexp {^[0-9a-f]{6}$} $h]} {
        scan $h %2x%2x%2x r g b
        set c [list $r $g $b]
    }
    if {[llength $rgb] == 3 && [llength $c] == 3} {
        set same 1
        foreach a $rgb b $c {
            if {$a != $b} {set same 0}
        }
        if {$same} {return 1}
    }
    if {$hex ne "" && $h ne ""} {
        # The full hex matches; a part of the hex matches only after "#".
        if {$hex eq $h} {return 1}
        if {[string index $q 0] eq "#" && [string first $hex $h] == 0} {return 1}
    }
    return 0
}
