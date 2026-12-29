# Where each item is on the NOAA charts: the count of the charts, and one
# number for each square of a small map.
#
#   symbology::places read CHARTS ITEMS   ;# the texts of charts.txt and items.txt
#   symbology::places total               ;# the count of all the charts
#   symbology::places count KIND ID       ;# {CHARTS VARIANT} of an item, or ""
#   symbology::places why KIND ID LOOK    ;# the words for an item with no count
#   symbology::places soundings ID        ;# the words for a digit of a depth, or ""
#   symbology::places chart NAME          ;# {SCALE WEST SOUTH EAST NORTH}, or ""
#   symbology::places file KIND ID        ;# the file of an item, below the cases folder
#   symbology::places rows TEXT           ;# the places of the text of that file
#   symbology::places step ZOOM            ;# how many squares side by side the world has
#   symbology::places squares ROWS N       ;# the squares of the whole world
#   symbology::places groups SQUARES VIEW W H ;# the squares on the map, with their px
#   symbology::places charts ROWS VIEW W H ;# the charts that show, the most places first
#   symbology::places fit ROWS W H        ;# the view that shows each place
#   symbology::places most ROWS           ;# the rows without the few that are far from all others
#   symbology::places px X Y VIEW W H     ;# the px of a place on the map
#   symbology::places at PX PY VIEW W H   ;# the place of a px of the map
#   symbology::places move VIEW DX DY     ;# the view after a move of the map by px
#   symbology::places nearer VIEW W H PX PY STEP ;# STEP zoom levels at a px
#   symbology::places boxes               ;# the squares of the sea with a detailed chart
#   symbology::places coast LEVEL TEXT    ;# reads the coast of a level
#   symbology::places level ZOOM          ;# the coast of a zoom
#   symbology::places shore LEVEL BOX     ;# the lines of the coast in a part of the world
#   symbology::places zoom SCALE          ;# the zoom that shows a chart at its scale
#   symbology::places short N             ;# 1234 -> 1.2k
#
# scripts/catalogue-cases.sh places writes the files. An item has one row for
# each chart and each square of one degree.
#
# A row is a list {NAME COUNT LON LAT X Y}. X and Y are the place on the
# world, 0 to 1 from the west and from the north, as in a web map. The map
# has the Pacific in its middle, because the charts of NOAA go from Guam to
# Puerto Rico: a place west of 0 degrees has an X of 1 more. So X goes from
# 0.5 to 1.5.
#
# A view is a list {X Y ZOOM}: the place in the middle, and the zoom. The world
# has 256 x 2^ZOOM px on a side.
#
# A group is a dict with the keys count (the charts), x0 y0 x1 y1 (its square
# in px), rows (its rows), and box (the X and Y of its places).
#
# This file is pure Tcl 8.6, with no Tk and no file I/O.

namespace eval symbology::places {
    namespace export read total count why soundings chart file rows step squares groups charts fit most px at move nearer boxes coast level shore zoom short bytes
    namespace ensemble create

    variable list {}
    variable items {}
    # The smallest side of a square on the map, in px: room for a number of
    # four characters. The largest side is two times this.
    variable side 26
    variable zoommin 0
    variable zoommax 15
    # The coast: level -> lines {X0 Y0 X1 Y1 X Y X Y...}, the box first, in
    # millionths of the world.
    variable coast {}
}

proc symbology::places::read {charts text} {
    variable list {}
    variable items {}
    foreach line [split $charts \n] {
        if {[llength $line] == 6} {dict set list [lindex $line 0] [lrange $line 1 end]}
    }
    foreach line [split $text \n] {
        if {[llength $line] == 4} {
            lassign $line kind id n variant
            dict set items $kind:$id [list $n $variant]
        }
    }
    return [dict size $items]
}

proc symbology::places::total {} {
    variable list
    return [dict size $list]
}

proc symbology::places::count {kind id} {
    variable items
    if {[dict exists $items $kind:$id] && ![Idle $kind $id]} {return [dict get $items $kind:$id]}
    return {}
}

# 1 when no rule draws the item: the script gives it the setting "norule".
proc symbology::places::Idle {kind id} {
    variable items
    expr {[dict exists $items $kind:$id] && [lindex [dict get $items $kind:$id] 1] eq "norule"}
}

# The list has the depths of dangers only: the engine draws the plain soundings
# after the rules, so no rule makes a place for them.
proc symbology::places::soundings {id} {
    if {![string match {SOUND[SG]*} $id]} {return ""}
    return "The list has the depths of dangers such as rocks and wrecks only. The chart display draws the plain soundings itself, and the list does not count them."
}

# Why the list has no place of an item. LOOK is what symbology::cases look
# gives. The words claim that no chart has the item only when that is known.
proc symbology::places::why {kind id look} {
    set state [dict get $look state]
    if {[dict exists $look in] && ![Idle $kind $id]} {
        lassign [dict get $look in] holder in
        set noun [expr {$holder eq "linestyle" ? "line style" : "pattern"}]
        return "$id is a part of the $noun $in. The page Where of $in shows the places."
    }
    if {[set words [soundings $id]] ne ""} {return "The list has no place for $id. $words"}
    if {$kind eq "pattern" && $id eq "DIAMOND1"} {
        return "$id marks shallow water, and shows only when the mariner setting for the shallow water pattern is on. The list does not count it."
    }
    if {$state eq "display"} {
        return "The chart display draws $id itself, for example a scale bar, a cursor, or an update mark. It has no place on a chart."
    }
    if {[Idle $kind $id]} {
        return "No rule draws $id. The catalogue has it, but no chart can show it."
    }
    return "The rules draw $id on none of the [symbology::cases number [total]] NOAA charts."
}

proc symbology::places::chart {name} {
    variable list
    if {[dict exists $list $name]} {return [dict get $list $name]}
    return {}
}

proc symbology::places::file {kind id} {
    return places/$kind-$id.txt
}

proc symbology::places::World {lon lat} {
    lassign [symbology::inspect px $lon $lat 0] x y
    return [::list [expr {$x / 256 + ($lon < 0)}] [expr {$y / 256}]]
}

proc symbology::places::rows {text} {
    return [lmap line [split $text \n] {
        if {[llength $line] != 4} continue
        lassign $line name n lon lat
        ::list $name $n $lon $lat {*}[World $lon $lat]
    }]
}

# ---- the view -----------------------------------------------------------------

proc symbology::places::px {x y view w h} {
    lassign $view cx cy zoom
    set size [expr {256.0 * pow(2, $zoom)}]
    return [::list [expr {($x - $cx) * $size + $w / 2.0}] [expr {($y - $cy) * $size + $h / 2.0}]]
}

proc symbology::places::at {px py view w h} {
    lassign $view cx cy zoom
    set size [expr {256.0 * pow(2, $zoom)}]
    return [::list [expr {$cx + ($px - $w / 2.0) / $size}] [expr {$cy + ($py - $h / 2.0) / $size}]]
}

# The view with its middle on the map, and its zoom in the limits.
proc symbology::places::Clamp {view} {
    variable zoommin
    variable zoommax
    lassign $view x y zoom
    return [::list [expr {max(0.5, min(1.5, $x))}] [expr {max(0.0, min(1.0, $y))}] \
        [expr {max($zoommin, min($zoommax, $zoom))}]]
}

proc symbology::places::move {view dx dy} {
    lassign $view x y zoom
    set size [expr {256.0 * pow(2, $zoom)}]
    return [Clamp [::list [expr {$x - $dx / $size}] [expr {$y - $dy / $size}] $zoom]]
}

# The place under the px stays there.
proc symbology::places::nearer {view w h px py step} {
    lassign [at $px $py $view $w $h] x y
    set zoom [lindex [Clamp [lreplace $view 2 2 [expr {[lindex $view 2] + $step}]]] 2]
    set size [expr {256.0 * pow(2, $zoom)}]
    return [Clamp [::list [expr {$x - ($px - $w / 2.0) / $size}] [expr {$y - ($py - $h / 2.0) / $size}] $zoom]]
}

proc symbology::places::Box {rows} {
    set x0 9; set y0 9; set x1 -9; set y1 -9
    foreach r $rows {
        set x [lindex $r 4]
        set y [lindex $r 5]
        if {$x < $x0} {set x0 $x}
        if {$x > $x1} {set x1 $x}
        if {$y < $y0} {set y0 $y}
        if {$y > $y1} {set y1 $y}
    }
    return [::list $x0 $y0 $x1 $y1]
}

# One chart far away, such as the one of the Antarctic, makes the map of all
# others small. With 100 or more rows, this gives the rows without the last
# hundredth on each side.
proc symbology::places::most {rows} {
    set n [llength $rows]
    if {$n < 100} {return $rows}
    set cut [expr {$n / 100}]
    foreach {i low high} {4 x0 x1 5 y0 y1} {
        set values [lsort -real [lmap r $rows {lindex $r $i}]]
        set $low [lindex $values $cut]
        set $high [lindex $values end-$cut]
    }
    return [lmap r $rows {
        if {[lindex $r 4] < $x0 || [lindex $r 4] > $x1 || [lindex $r 5] < $y0 || [lindex $r 5] > $y1} continue
        set r
    }]
}

# One place alone has no size: the view shows about 100 km around it.
proc symbology::places::fit {rows w h} {
    if {![llength $rows]} {return {0.95 0.38 2}}
    lassign [Box $rows] x0 y0 x1 y1
    set k [expr {min(max(20, $w - 48) / max($x1 - $x0, 0.0025), max(20, $h - 48) / max($y1 - $y0, 0.0025))}]
    return [Clamp [::list [expr {($x0 + $x1) / 2}] [expr {($y0 + $y1) / 2}] [expr {log($k / 256.0) / log(2)}]]]
}

# ---- the squares ----------------------------------------------------------------

# The squares have fixed places on the world, so a move of the map changes no
# number. A square has 26 to 52 px, so the whole world needs new squares only
# when the zoom passes a step. "squares" gives {N DICT}: the world has N squares
# side by side, and DICT has the count, the rows, and the number I J of each.
proc symbology::places::step {zoom} {
    variable side
    return [expr {1 << max(0, int(floor($zoom + log(256.0 / $side) / log(2))))}]
}

proc symbology::places::squares {rows n} {
    set squares {}
    foreach r $rows {
        dict lappend squares [expr {int([lindex $r 4] * $n)}],[expr {int([lindex $r 5] * $n)}] $r
    }
    set out {}
    dict for {key in} $squares {
        lassign [split $key ,] i j
        set names {}
        foreach r $in {dict set names [lindex $r 0] 1}
        lappend out [dict create count [dict size $names] i $i j $j rows $in]
    }
    return [::list $n $out]
}

# The squares that show in the view, each with its place X0 Y0 X1 Y1 in px.
# One that shows in part has its whole number.
proc symbology::places::groups {squares view w h} {
    lassign $squares n all
    set out {}
    foreach g $all {
        set i [dict get $g i]
        set j [dict get $g j]
        lassign [px [expr {double($i) / $n}] [expr {double($j) / $n}] $view $w $h] x0 y0
        lassign [px [expr {($i + 1.0) / $n}] [expr {($j + 1.0) / $n}] $view $w $h] x1 y1
        if {$x1 <= 0 || $x0 >= $w || $y1 <= 0 || $y0 >= $h} continue
        lappend out [dict merge $g [dict create x0 $x0 y0 $y0 x1 $x1 y1 $y1]]
    }
    return $out
}

# One list {NAME COUNT LON LAT} for each chart with a place on the map. The
# place is the one of the row with the most places.
proc symbology::places::charts {rows view w h} {
    lassign [at 0 0 $view $w $h] x0 y0
    lassign [at $w $h $view $w $h] x1 y1
    set of {}
    foreach r $rows {
        lassign $r name n lon lat x y
        if {$x < $x0 || $x > $x1 || $y < $y0 || $y > $y1} continue
        if {[dict exists $of $name]} {
            lassign [dict get $of $name] sum lon0 lat0 most
            if {$most >= $n} {
                set lon $lon0
                set lat $lat0
            }
            dict set of $name [::list [expr {$sum + $n}] $lon $lat [expr {max($most, $n)}]]
        } else {
            dict set of $name [::list $n $lon $lat $n]
        }
    }
    set out {}
    dict for {name v} $of {lappend out [::list $name {*}[lrange $v 0 2]]}
    return [lsort -integer -decreasing -index 1 [lsort -index 0 $out]]
}

# The back of the map: where a chart of 1:150,000 or larger is. It shows the
# coast, the lakes, and the rivers. Each square is {X0 Y0 X1 Y1} of the
# world. Charts of the same place give one square.
proc symbology::places::boxes {} {
    variable list
    set seen {}
    dict for {name c} $list {
        lassign $c scale w s e n
        if {$scale > 150000} continue
        for {set lon [expr {int(floor($w * 4 + 0.01))}]} {$lon < $e * 4 - 0.01} {incr lon} {
            for {set lat [expr {int(floor($s * 4 + 0.01))}]} {$lat < $n * 4 - 0.01} {incr lat} {
                dict set seen $lat $lon 1
            }
        }
    }
    # The squares side by side are one long one.
    set out {}
    dict for {lat lons} $seen {
        set from {}
        set to {}
        foreach lon [concat [lsort -integer [dict keys $lons]] {{}}] {
            if {$from ne "" && $lon ne $to} {
                lassign [World [expr {$from / 4.0}] [expr {($lat + 1) / 4.0}]] x0 y0
                lassign [World [expr {$from / 4.0}] [expr {$lat / 4.0}]] - y1
                lappend out [::list $x0 $y0 [expr {$x0 + ($to - $from) / 1440.0}] $y1]
                set from {}
            }
            if {$lon eq ""} break
            if {$from eq ""} {set from $lon}
            set to [expr {$lon + 1}]
        }
    }
    return $out
}

# ---- the coast ----------------------------------------------------------------

# Gives the count of the lines.
proc symbology::places::coast {level text} {
    variable coast
    dict set coast $level [lmap line [split $text \n] {if {[llength $line] < 8} continue; set line}]
    return [llength [dict get $coast $level]]
}

# The detail of a level is about a px at the zoom where the next level begins.
# The levels are world, far, middle, and near.
proc symbology::places::level {zoom} {
    return [expr {$zoom < 3.8 ? "world" : $zoom < 6 ? "far" : $zoom < 7.8 ? "middle" : "near"}]
}

# Each line that has a part in the box {X0 Y0 X1 Y1} of the world, as a list
# X Y X Y in millionths of the world.
proc symbology::places::shore {level box} {
    variable coast
    if {![dict exists $coast $level]} {return {}}
    lassign [lmap v $box {expr {$v * 1e6}}] x0 y0 x1 y1
    set out {}
    foreach line [dict get $coast $level] {
        if {[lindex $line 2] < $x0 || [lindex $line 0] > $x1 || [lindex $line 3] < $y0 || [lindex $line 1] > $y1} continue
        lappend out [lrange $line 4 end]
    }
    return $out
}

# The zoom of the Inspector, 9 to 17: a chart of 1:12,000 has 15.5.
proc symbology::places::zoom {scale} {
    return [expr {max(9, min(17, round(log(559082264.0 / $scale) / log(2) * 2) / 2.0))}]
}

# The size of a file in words.
proc symbology::places::bytes {n} {
    if {$n < 999500} {return "[expr {$n > 0 ? max(1, round($n / 1000.0)) : 0}] KB"}
    return "[format %.1f [expr {$n / 1e6}]] MB"
}

proc symbology::places::short {n} {
    if {$n < 1000} {return $n}
    if {$n < 10000} {return [format %.1fk [expr {$n / 1000.0}]]}
    return [expr {round($n / 1000.0)}]k
}
