# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Shows a region of `tile57 drawing --area` on a canvas. Only the blocks near the
# screen are in memory. The ground of a block is one picture of `ztk::draw`,
# which keeps its triangles while the chart moves and zooms.
#
#   source drawing.tcl
#   source region.tcl
#   region::open .c [drawing::read bay.t57]
#   region::goto .c -76.47 38.97 14
#   region::pan .c $dx $dy
#   region::zoom .c 1.1 $x $y
#   region::palette .c night
#
# Not for navigation.

namespace eval region {
    variable side 512
    variable step 8000 ;# microseconds of a step of a load
}

# The canvas C shows the region R, in the palette NAME.
proc region::open {c r {name day}} {
    variable s
    ::drawing::show $c $r $name {}
    set s($c,r) $r
    set s($c,name) $name
    set s($c,zooms) [lsort -integer -unique [lmap {z x y} [::drawing::blocks $r] {set z}]]
    set s($c,blocks) {}
    set s($c,wait) ""
    goto $c [dict get $r lon] [dict get $r lat] [dict get $r zoom]
    bind $c <Configure> {+region::look %W}
}

# Puts the place LON, LAT into the middle of the canvas.
proc region::goto {c lon lat zoom} {
    variable s
    set k [expr {sin($lat * acos(-1) / 180)}]
    set s($c,x) [expr {$lon / 360.0 + 0.5}]
    set s($c,y) [expr {0.5 - log((1 + $k) / (1 - $k)) / (4 * acos(-1))}]
    set s($c,zoom) [expr {double($zoom)}]
    start $c
}

# Begins with an empty canvas. Its units are pixels from this place. The level is
# the zoom of the blocks.
proc region::start {c} {
    variable s
    $c delete all
    foreach key $s($c,blocks) {forget $c $key}
    set s($c,blocks) {}
    set s($c,level) [nearest $s($c,zooms) $s($c,zoom)]
    set s($c,ox) $s($c,x)
    set s($c,oy) $s($c,y)
    foreach k {turned figures limits colored} {set ::drawing::state($c,$k) {}}
    ::drawing::forget $c
    set ::drawing::state($c,scale) [scale $c $s($c,zoom)]
    set ::drawing::state($c,zoom) 1.0
    $c configure -scrollregion {}
    $c view center 0 0
    look $c
}

# The scale of the chart at the zoom Z.
proc region::scale {c z} {
    variable s
    set lat [expr {atan(sinh(acos(-1) * (1 - 2 * $s($c,y))))}]
    expr {559082264.029 * cos($lat) / 2 ** $z}
}

proc region::nearest {zooms z} {
    set best [lindex $zooms 0]
    foreach q $zooms {if {abs($q - $z) < abs($best - $z)} {set best $q}}
    return $best
}

# Moves the chart by DX, DY pixels.
proc region::pan {c dx dy} {
    variable s
    set world [expr {256.0 * 2 ** $s($c,zoom)}]
    set s($c,x) [expr {$s($c,x) - $dx / $world}]
    set s($c,y) [expr {$s($c,y) - $dy / $world}]
    view $c
    look $c
}

# Zooms by the factor F around the place X, Y of the canvas window.
proc region::zoom {c f x y} {
    variable s
    set z [expr {min(max($s($c,zoom) + log($f) / log(2), [lindex $s($c,zooms) 0] - 0.5), [lindex $s($c,zooms) end] + 1.0)}]
    set f [expr {2 ** ($z - $s($c,zoom))}]
    set world [expr {256.0 * 2 ** $s($c,zoom)}]
    foreach k {x y} at [list $x $y] size [list [winfo width $c] [winfo height $c]] {
        set s($c,$k) [expr {$s($c,$k) + ($at - $size / 2.0) * (1 - 1 / $f) / $world}]
    }
    set s($c,zoom) $z
    set s($c,level) [nearest $s($c,zooms) $z]
    ::drawing::zoom $c $f 0 0
    foreach key $s($c,blocks) {place $c $key}
    view $c
    look $c
}

proc region::palette {c name} {
    variable s
    set s($c,name) $name
    set ::drawing::state($c,palette) [dict get $::drawing::palettes $name]
    ::drawing::palette $c $name
    start $c
}

proc region::view {c} {
    variable s
    set world [expr {256.0 * 2 ** $s($c,zoom)}]
    $c view center [expr {($s($c,x) - $s($c,ox)) * $world}] [expr {($s($c,y) - $s($c,oy)) * $world}]
}

# The middle of a block on the canvas, and its size there.
proc region::where {c key} {
    variable s
    variable side
    lassign $key z x y
    set n [expr {256.0 * 2 ** $z / $side}]
    set world [expr {256.0 * 2 ** $s($c,zoom)}]
    list [expr {(($x + 0.5) / $n - $s($c,ox)) * $world}] [expr {(($y + 0.5) / $n - $s($c,oy)) * $world}] [expr {2 ** ($s($c,zoom) - $z)}]
}

# Finds the blocks for the screen and a margin around it. The screen loads one
# after the other, the middle first, and a block that is far away goes.
proc region::look {c} {
    variable s
    variable side
    set z $s($c,level)
    set n [expr {256.0 * 2 ** $z / $side}]
    set f [expr {$side * 2 ** ($s($c,zoom) - $z)}]
    set w [expr {[winfo width $c] / 2.0 / $f}]
    set h [expr {[winfo height $c] / 2.0 / $f}]
    set mx [expr {$s($c,x) * $n}]
    set my [expr {$s($c,y) * $n}]
    set want {}
    for {set y [expr {int(floor($my - $h - 0.4))}]} {$y <= $my + $h + 0.4} {incr y} {
        for {set x [expr {int(floor($mx - $w - 0.4))}]} {$x <= $mx + $w + 0.4} {incr x} {
            set key [list $z $x $y]
            if {$key ni $s($c,blocks) && [dict exists $s($c,r) block $key]} {
                lappend want [list [expr {hypot($x + 0.5 - $mx, $y + 0.5 - $my)}] $key]
            }
        }
    }
    foreach key $s($c,blocks) {
        lassign $key level x y
        if {$level == $z && (abs($x + 0.5 - $mx) > $w + 1.5 || abs($y + 0.5 - $my) > $h + 1.5)} {forget $c $key}
    }
    set s($c,want) [lsort -real -index 0 $want]
    if {$s($c,wait) eq ""} {set s($c,wait) [after 1 [list region::next $c]]}
}

proc region::next {c} {
    variable s
    variable step
    set s($c,wait) ""
    if {![winfo exists $c]} return
    set began [clock microseconds]
    if {[info exists s($c,job)]} {
        # The chart can move and zoom between two steps of a load.
        while {[llength $s($c,todo)]} {
            set s($c,todo) [lassign $s($c,todo) do]
            {*}$do
            if {[clock microseconds] - $began > $step} break
        }
        if {![llength $s($c,todo)]} {unset s($c,job) s($c,data)}
    } elseif {$s($c,want) ne ""} {
        set key [lindex $s($c,want) 0 1]
        set s($c,want) [lrange $s($c,want) 1 end]
        load $c $key
    } else {
        # The blocks of the level before stay until the new ones are there.
        foreach key $s($c,blocks) {if {[lindex $key 0] != $s($c,level)} {forget $c $key}}
        return
    }
    set s($c,wait) [after 1 [list region::next $c]]
}

# Begins with a block. The rest of the work is a list of short commands.
proc region::load {c key} {
    variable s
    variable side
    set d [::drawing::block $s($c,r) {*}$key]
    lappend s($c,blocks) $key
    set s($c,job) $key
    set s($c,data) $d
    set tag b[join $key ,]
    set picture $c,$tag
    # The ground, cut at the block.
    ztk::draw create $picture
    ztk::draw push $picture -clip [list [expr {-$side / 2}] [expr {-$side / 2}] $side $side]
    set todo {}
    if {[dict exists $d ground]} {
        set ground [dict get $d ground]
        for {set i 0} {$i < [llength $ground]} {incr i 8} {
            lappend todo [list region::ground $c $picture [lrange $ground $i [expr {$i + 7}]]]
        }
    }
    lappend todo [list region::grounded $c $key $picture $tag]
    foreach layer {patterns signs names} {
        if {![dict exists $d $layer]} continue
        foreach runs [bundles $d $layer] {lappend todo [list region::items $c $key $layer $runs]}
    }
    set s($c,todo) $todo
}

proc region::grounded {c key picture tag} {
    ztk::draw pop $picture
    $c create picture 0 0 -picture $picture -tags [list ground $tag]
    place $c $key
    $c lower ground
}

# The signs of each block are under the names of each.
proc region::items {c key layer runs} {
    variable s
    lassign [where $c $key] x y f
    ::drawing::addruns $c $s($c,data) $x $y $runs $f [list $layer b[join $key ,]]
    if {$layer eq "patterns"} {$c lower patterns; $c lower ground}
    if {$layer eq "signs" && [$c find withtag names] ne ""} {$c raise names}
}

# The runs of a layer in lists of some 60 items: the work of one step.
proc region::bundles {d layer} {
    set b [lindex [::drawing::part $d RUNS] 1]
    set out {}
    set runs {}
    set items 0
    foreach run [dict get $d $layer] {
        binary scan $b @[expr {32 * $run + 24}]nu n
        if {$items && $items + $n > 60} {
            lappend out $runs
            set runs {}
            set items 0
        }
        lappend runs $run
        incr items $n
    }
    lappend out $runs
}

# The areas and the lines of the runs RUNS of the block that loads, when they show at its zoom.
proc region::ground {c picture runs} {
    variable s
    set d $s($c,data)
    set scale [scale $c [dict get $d zoom]]
    set data [lindex [::drawing::part $d DATA] 1]
    set b [lindex [::drawing::part $d RUNS] 1]
    foreach i $runs {
        binary scan $b @[expr {32 * $i}]cucux2nu2r3nu2 kind flags ab w count
        lassign $w size on off
        lassign $count n from
        binary scan $data @${from}nu$n limits
        set color [::drawing::color $c [lindex $ab 0]]
        set line ""
        foreach path [::drawing::shapes $data $from $n [expr {$kind ? "" : "Z"}] $flags] limit $limits {
            if {$limit && $scale > $limit} continue
            if {$kind} {append line $path} else {ztk::draw fill $picture $path -color $color}
        }
        if {$line ne ""} {
            ztk::draw stroke $picture $line -color $color -width $size -dash [expr {$on > 0 ? [list $on $off] : ""}]
        }
    }
}

proc region::place {c key} {
    lassign [where $c $key] x y f
    set tag b[join $key ,]
    $c coords ground&&$tag $x $y
    $c itemconfigure ground&&$tag -transform [list $f 0 0 $f [expr {$x * (1 - $f)}] [expr {$y * (1 - $f)}]]
}

proc region::forget {c key} {
    variable s
    set tag b[join $key ,]
    if {[info exists s($c,job)] && $s($c,job) eq $key} {
        unset s($c,job)
        set s($c,todo) {}
    }
    foreach id [$c find withtag $tag] {set gone($id) 1}
    $c delete $tag
    ztk::draw delete $c,$tag
    ::drawing::forget $c [array names gone]
    foreach {k step} {turned 2 figures 3 limits 2} {
        set out {}
        set list $::drawing::state($c,$k)
        for {set i 0} {$i < [llength $list]} {incr i $step} {
            if {![info exists gone([lindex $list $i])]} {lappend out {*}[lrange $list $i [expr {$i + $step - 1}]]}
        }
        set ::drawing::state($c,$k) $out
    }
    set out {}
    foreach {kind a ids} $::drawing::state($c,colored) {
        if {![info exists gone([lindex $ids 0])]} {lappend out $kind $a $ids}
    }
    set ::drawing::state($c,colored) $out
    set s($c,blocks) [lsearch -all -inline -not -exact $s($c,blocks) $key]
}
