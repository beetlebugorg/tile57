# The data of the Inspector: the list of the charts, the place of a point
# on the chart, the order of the features at a place, and their words.
#
#   symbology::inspect charts TEXT         ;# the charts of charts.json, a list of dicts
#   symbology::inspect sample              ;# the chart of the repository
#   symbology::inspect covering CHARTS LON LAT ;# the name of a chart, or ""
#   symbology::inspect px LON LAT ZOOM     ;# {X Y} in px of the world
#   symbology::inspect lonlat X Y ZOOM     ;# {LON LAT} of a px of the world
#   symbology::inspect lines GEOMETRY      ;# the lines of a geometry, lists of {LON LAT}
#   symbology::inspect box GEOMETRY        ;# {WEST SOUTH EAST NORTH}
#   symbology::inspect fit BOX W H         ;# {LON LAT ZOOM} that shows the box
#   symbology::inspect order HITS LON LAT ZOOM ;# the features, the nearest first
#   symbology::inspect title CLASS NAME ATTRS  ;# a name for a feature
#   symbology::inspect depth GEOMETRY LON LAT  ;# the depth of the nearest sounding
#   symbology::inspect words INFO ATTRS    ;# {NAME VALUE} rows of the attributes
#   symbology::inspect header BYTES        ;# the box of a PMTiles archive
#
# A chart is a dict with the keys name, place, scale, lon, lat, zoom, and
# box. The world has 256 x 2^ZOOM px on a side, as in the engine.
#
# A hit is a dict with the keys class, attrs, and geometry (a GeoJSON
# geometry as a dict, or ""). INFO is the dict of engine::attributes.
#
# This file is pure Tcl 8.6, with no Tk and no file I/O.

namespace eval symbology::inspect {
    namespace export charts sample covering px lonlat lines box fit order title depth words header
    namespace ensemble create

    variable pi 3.14159265358979323846
    variable zoommin 6
    variable zoommax 18
    # The attributes about the record of a feature. They come last.
    variable record {SCAMIN SCAMAX SORDAT SORIND RECDAT RECIND TXTDSC PICREP NTXTDS}
    # The attributes that give the date of something.
    variable dates {SORDAT RECDAT DATSTA DATEND PERSTA PEREND SURSTA SUREND CPDATE}
    variable months {January February March April May June July August September October November December}
}

proc symbology::inspect::charts {list} {
    set out {}
    foreach c [dict get $list charts] {
        foreach k {name place scale lon lat zoom box} {
            if {![dict exists $c $k]} {error "a chart of charts.json has no key \"$k\""}
        }
        lappend out $c
    }
    return $out
}

# US5MD1MC of bindings/go/testdata. Each build has it.
proc symbology::inspect::sample {} {
    return {
        name US5MD1MC place {Annapolis, Maryland} scale 12000
        lon -76.4735 lat 38.9720 zoom 14 box {-76.5 38.925 -76.425 39.0}
    }
}

proc symbology::inspect::covering {charts lon lat} {
    foreach c $charts {
        lassign [dict get $c box] w s e n
        if {$lon >= $w && $lon <= $e && $lat >= $s && $lat <= $n} {return [dict get $c name]}
    }
    return {}
}

# ---- the place -------------------------------------------------------------------

proc symbology::inspect::px {lon lat zoom} {
    variable pi
    set size [expr {256.0 * pow(2, $zoom)}]
    set r [expr {max(-85.05, min(85.05, $lat)) * $pi / 180}]
    return [list [expr {($lon + 180) / 360.0 * $size}] \
        [expr {(1 - log(tan($r) + 1 / cos($r)) / $pi) / 2 * $size}]]
}

proc symbology::inspect::lonlat {x y zoom} {
    variable pi
    set size [expr {256.0 * pow(2, $zoom)}]
    return [list [expr {$x / $size * 360 - 180}] \
        [expr {atan(sinh($pi * (1 - 2 * $y / $size))) * 180 / $pi}]]
}

# A point has one line of one point. A sounding has its depth as a third
# number, which is left out.
proc symbology::inspect::lines {g} {
    if {$g eq "" || ![dict exists $g type]} {return {}}
    set c [dict get $g coordinates]
    switch -- [dict get $g type] {
        Point {set all [list [list $c]]}
        MultiPoint {set all [lmap p $c {list $p}]}
        LineString {set all [list $c]}
        MultiLineString - Polygon {set all $c}
        default {return {}}
    }
    return [lmap line $all {lmap p $line {lrange $p 0 1}}]
}

proc symbology::inspect::box {g} {
    set xs {}
    set ys {}
    foreach line [lines $g] {
        foreach p $line {
            lappend xs [lindex $p 0]
            lappend ys [lindex $p 1]
        }
    }
    if {![llength $xs]} {return {}}
    return [list [tcl::mathfunc::min {*}$xs] [tcl::mathfunc::min {*}$ys] \
        [tcl::mathfunc::max {*}$xs] [tcl::mathfunc::max {*}$ys]]
}

proc symbology::inspect::fit {box w h} {
    variable zoommin
    variable zoommax
    lassign $box west south east north
    lassign [px $west $north 0] x0 y0
    lassign [px $east $south 0] x1 y1
    set k [expr {min($w / max($x1 - $x0, 1e-9), $h / max($y1 - $y0, 1e-9))}]
    set zoom [expr {max($zoommin, min($zoommax, floor(log($k) / log(2) * 100) / 100))}]
    return [list {*}[lonlat [expr {($x0 + $x1) / 2}] [expr {($y0 + $y1) / 2}] 0] $zoom]
}

# The header of a PMTiles archive has its box in 1e-7 degrees at byte 102.
proc symbology::inspect::header {bytes} {
    if {[binary scan $bytes @102i4 v] != 1} {return {}}
    return [lmap x $v {expr {$x / 1e7}}]
}

# ---- the order ---------------------------------------------------------------------

# The points and the lines are on top of the areas, and the nearest one is
# first. A small area is on top of a large one. The meta classes (M_*) say
# how good the data is, and they are under each place, so they are last.
proc symbology::inspect::order {hits lon lat zoom} {
    lassign [px $lon $lat $zoom] x y
    set rows {}
    set i 0
    # A light and its beacon have one place: the one with a name is first.
    set named [lmap h $hits {if {![dict exists $h attrs OBJNAM]} continue; set h}]
    foreach h [concat $named [lmap h $hits {if {[dict exists $h attrs OBJNAM]} continue; set h}]] {
        set g [dict get $h geometry]
        set type [expr {$g eq "" ? "" : [dict get $g type]}]
        set key 0.0
        switch -- $type {
            Point - MultiPoint {set rank 0; set key [Near $g $x $y $zoom]}
            LineString - MultiLineString {set rank 1; set key [Near $g $x $y $zoom]}
            Polygon {set rank 2; set key [Area $g]}
            default {set rank 3}
        }
        if {[string match M_* [dict get $h class]]} {incr rank 4}
        lappend rows [list $rank $key [incr i] $h]
    }
    return [lmap r [lsort -integer -index 0 [lsort -real -index 1 $rows]] {lindex $r 3}]
}

# The distance in px from X Y to the nearest line of a geometry.
proc symbology::inspect::Near {g x y zoom} {
    set best 1e12
    foreach line [lines $g] {
        set ax {}
        foreach p $line {
            lassign [px {*}$p $zoom] bx by
            if {$ax eq ""} {
                set d [expr {hypot($bx - $x, $by - $y)}]
            } else {
                set dx [expr {$bx - $ax}]
                set dy [expr {$by - $ay}]
                set len [expr {$dx * $dx + $dy * $dy}]
                set t [expr {$len > 0 ? max(0.0, min(1.0, (($x - $ax) * $dx + ($y - $ay) * $dy) / $len)) : 0.0}]
                set d [expr {hypot($ax + $t * $dx - $x, $ay + $t * $dy - $y)}]
            }
            set best [expr {min($best, $d)}]
            set ax $bx
            set ay $by
        }
    }
    return $best
}

# The area of the outer ring in square degrees.
proc symbology::inspect::Area {g} {
    set ring [lindex [lines $g] 0]
    set sum 0.0
    lassign [lindex $ring end] ax ay
    foreach p $ring {
        lassign $p bx by
        set sum [expr {$sum + $ax * $by - $bx * $ay}]
        set ax $bx
        set ay $by
    }
    return [expr {abs($sum) / 2}]
}

# ---- the words -----------------------------------------------------------------------

# "Dana Point Jetty Light 4", "Depth area, 9.1 to 18.2 m", or the name of
# the class. NAME is that name.
proc symbology::inspect::title {class name attrs} {
    foreach k {OBJNAM NOBJNM} {
        if {[dict exists $attrs $k] && [string trim [dict get $attrs $k]] ni {{} <Null>}} {
            return [string trim [dict get $attrs $k]]
        }
    }
    switch -- $class {
        DEPARE - DRGARE {
            if {[dict exists $attrs DRVAL1]} {
                set a [dict get $attrs DRVAL1]
                if {[dict exists $attrs DRVAL2]} {return "$name, $a to [dict get $attrs DRVAL2] m"}
                return "$name, $a m"
            }
        }
        DEPCNT {if {[dict exists $attrs VALDCO]} {return "$name, [dict get $attrs VALDCO] m"}}
        SOUNDG - WRECKS - OBSTRN - UWTROC {if {[dict exists $attrs VALSOU] && [dict get $attrs VALSOU] ne ""} {return "$name, [dict get $attrs VALSOU] m"}}
    }
    return $name
}

# One SOUNDG feature has many soundings: a point and its depth each.
proc symbology::inspect::depth {g lon lat} {
    if {$g eq "" || [dict get $g type] ne "MultiPoint"} {return {}}
    set best {}
    set least 1e12
    foreach p [dict get $g coordinates] {
        lassign $p x y depth
        set d [expr {hypot($x - $lon, ($y - $lat) * 1.3)}]
        if {$d < $least} {
            set least $d
            set best $depth
        }
    }
    return $best
}

# The rows of the attributes: the name and the value of each, for a person.
# The attributes about the record come last. An attribute that the class
# does not have keeps its acronym.
proc symbology::inspect::words {info attrs} {
    variable record
    set known {}
    foreach a [dict get $info attributes] {dict set known [dict get $a acronym] $a}
    set first {}
    set last {}
    dict for {k v} $attrs {
        set d [expr {[dict exists $known $k] ? [dict get $known $k] : {}}]
        set name [expr {[dict exists $d name] ? [dict get $d name] : $k}]
        set row [list $name [Value $k $d $v]]
        if {$k eq "OBJNAM"} {
            set first [linsert $first 0 $row]
        } elseif {$k in $record} {
            lappend last $row
        } else {
            lappend first $row
        }
    }
    return [concat $first $last]
}

proc symbology::inspect::Value {k d v} {
    variable dates
    set v [string trim $v]
    if {$v eq "" || $v eq "<Null>"} {return "not known"}
    set type [expr {[dict exists $d type] ? [dict get $d type] : ""}]
    if {$k in {SCAMIN SCAMAX}} {
        while {[regsub {^(\d+)(\d{3})} $v {\1,\2} v]} {}
        return "1:$v"
    }
    if {$k in $dates} {return [Date $v]}
    if {$type in {enum list}} {
        set out {}
        foreach code [split $v ,] {
            set code [string trim $code]
            lappend out [expr {[dict exists $d values $code] ? [dict get $d values $code] : $code}]
        }
        # A word has a small letter, and a short form such as IALA A stays.
        set text [join [lmap t $out {expr {[regexp {^[A-Z][a-z]} $t] ? [string tolower $t 0] : $t}}] ", "]
        return [string toupper [string index $text 0]][string range $text 1 end]
    }
    set unit [expr {[dict exists $d unit] ? [dict get $d unit] : ""}]
    if {$unit eq "" || ![string is double -strict $v]} {return $v}
    if {$unit eq "°"} {return "$v°"}
    if {$unit eq "M"} {return "$v nautical mile[expr {$v == 1 ? {} : {s}}]"}
    return "$v $unit"
}

# 20050715, 200507, 2005, and --0401 as a person writes them. Another form
# stays.
proc symbology::inspect::Date {v} {
    variable months
    # A period has no year: --0401.
    if {![regexp {^(\d{4}|--)(\d\d)?(\d\d)?$} $v -> y m d]} {return $v}
    if {$y eq "--"} {set y ""}
    if {$m eq ""} {return $y}
    set month [lindex $months [expr {[scan $m %d] - 1}]]
    if {$month eq ""} {return $v}
    return [string trim "[expr {$d eq {} ? {} : [scan $d %d]}] $month $y"]
}
