# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: MIT
#
# Reads the file of `tile57 drawing` and makes canvas items of it. A canvas unit
# is a pixel of the view of the file, and the center of that view is 0, 0.
#
#   set d [drawing::read annapolis.t57]
#   drawing::show .c $d
#   drawing::palette .c night
#   drawing::zoom .c 1.5 $x $y
#
# It does not draw the halo of a text, and does not turn the chart.
# Not for navigation.

namespace eval drawing {
    variable palettes {day 0 dusk 1 night 2}
}

# The head and the parts of the file, as a dict.
proc drawing::read {path} {
    set f [open $path rb]
    set b [::read $f]
    close $f
    if {[binary scan $b a8q3n2rn magic at size ratio parts] < 5 || $magic ne "T57DRAW1"} {
        error "\"$path\" is no drawing of tile57"
    }
    set d [dict create lon [lindex $at 0] lat [lindex $at 1] zoom [lindex $at 2] size $size ratio $ratio]
    for {set i 0} {$i < $parts} {incr i} {
        binary scan $b @[expr {48 + 16 * $i}]a4n3 name row
        lassign $row n from length
        dict set d part $name [list $n [string range $b $from [expr {$from + $length - 1}]]]
    }
    return $d
}

proc drawing::part {d name} {
    if {[dict exists $d part $name]} {dict get $d part $name} else {list 0 {}}
}

# Shows the drawing D on the canvas C in the palette NAME.
proc drawing::show {c d {name day}} {
    variable state
    variable palettes
    set p [dict get $palettes $name]
    set state($c,d) $d
    set state($c,zoom) 1.0
    set state($c,scale) [expr {559082264.029 * cos([dict get $d lat] * acos(-1) / 180) / 2 ** [dict get $d zoom]}]
    # The rows of the colors, for each palette a list.
    lassign [part $d PALE] n b
    foreach k {0 1 2} {set state($c,colors,$k) {}}
    for {set i 0} {$i < 3 * $n} {incr i} {
        binary scan $b @[expr {4 * $i}]H8 v
        lappend state($c,colors,[expr {$i % 3}]) #$v
    }
    foreach {key names} {sign {SIGN SIG} pattern {PATT PAT}} {
        lassign $names cells png
        lassign [part $d $cells] n b
        binary scan $b tu* state($c,$key,cells)
        set state($c,$key) [image create photo]
        foreach k {0 1 2} {set state($c,$key,png,$k) [lindex [part $d $png$k] 1]}
        if {$n} {$state($c,$key) configure -data $state($c,$key,png,$p)}
    }
    set texts [split [encoding convertfrom utf-8 [lindex [part $d TEXT] 1]] \n]
    set data [lindex [part $d DATA] 1]
    lassign [part $d RUNS] runs b
    set state($c,palette) $p
    set state($c,turned) {}
    set state($c,figures) {}
    set state($c,limits) {}
    set state($c,colored) {}
    $c configure -background [string range [color $c 0] 0 6]
    for {set i 0} {$i < $runs} {incr i} {
        binary scan $b @[expr {32 * $i}]cucux2nu2r3nu2 kind flags ab w count
        lassign $ab a halo
        lassign $w size on off
        lassign $count n from
        set ids [run$kind $c $data $from $n $flags $a $size $on $off $texts]
        binary scan $data @${from}nu$n limits
        # A figure, such as the arc of a light, keeps its size around its place.
        if {$kind < 2 && $flags & 2} {
            foreach id $ids {x y} [places $data $from $n] {
                $c dtag $id chart
                $c move $id $x $y
                lappend state($c,figures) $id $x $y
            }
        }
        foreach id $ids s $limits {if {$s} {lappend state($c,limits) $id $s}}
        if {$kind in {0 1 4}} {lappend state($c,colored) $kind $a $ids}
    }
    limits $c
}

# The places of a run of figures.
proc drawing::places {data from n} {
    binary scan $data @[expr {$from + 4 * $n}]nu$n rings
    binary scan $data @[expr {$from + 8 * $n + 4 * [::tcl::mathop::+ {*}$rings]}]r[expr {2 * $n}] places
    return $places
}

# The path data of each item of a run of shapes.
proc drawing::shapes {data from n close flags} {
    binary scan $data @[expr {$from + 4 * $n}]nu$n rings
    set total [::tcl::mathop::+ {*}$rings]
    set at [expr {$from + 8 * $n}]
    binary scan $data @${at}nu$total counts
    incr at [expr {4 * $total + ($flags & 2 ? 8 * $n : 0)}]
    binary scan $data @${at}r[expr {2 * [::tcl::mathop::+ {*}$counts]}] pts
    set r 0
    set k 0
    set out {}
    foreach m $rings {
        set path ""
        foreach q [lrange $counts $r [expr {$r + $m - 1}]] {
            append path M [lrange $pts $k [expr {$k + 2 * $q - 1}]] $close
            incr k [expr {2 * $q}]
        }
        incr r $m
        lappend out $path
    }
    return $out
}

proc drawing::color {c row} {
    variable state
    lindex $state($c,colors,$state($c,palette)) $row
}

proc drawing::run0 {c data from n flags a args} {
    set rule [expr {$flags & 1 ? "evenodd" : "nonzero"}]
    set color [color $c $a]
    lmap p [shapes $data $from $n Z $flags] {$c create path $p -fill $color -outline "" -fillrule $rule -tags chart}
}

proc drawing::run1 {c data from n flags a size on off args} {
    set color [color $c $a]
    set dash [expr {$on > 0 ? [list [expr {max(1, round($on))}] [expr {max(1, round($off))}]] : ""}]
    lmap p [shapes $data $from $n "" $flags] {$c create path $p -fill "" -outline $color -width $size -dash $dash -strokescale 0 -tags chart}
}

proc drawing::run2 {c data from n flags a args} {
    variable state
    set paint pattern$a
    if {$paint ni [$c paint names]} {
        lassign [lrange $state($c,pattern,cells) [expr {4 * $a}] [expr {4 * $a + 3}]] x y w h
        set state($c,tile,$a) [image create photo -width $w -height $h]
        $state($c,tile,$a) copy $state($c,pattern) -from $x $y [expr {$x + $w}] [expr {$y + $h}]
        $c paint create $paint -type pattern -image $state($c,tile,$a) -units canvas
    }
    lmap p [shapes $data $from $n Z $flags] {$c create path $p -fill "" -outline "" -fills [list [list paint $paint]] -fillrule evenodd -tags chart}
}

proc drawing::run3 {c data from n args} {
    variable state
    binary scan $data @[expr {$from + 4 * $n}]nu${n}nu${n}r${n}r[expr {2 * $n}] cells map rot pts
    set crops [lmap k $cells {
        lassign [lrange $state($c,sign,cells) [expr {4 * $k}] [expr {4 * $k + 3}]] x y w h
        list $x $y $w $h
    }]
    lassign [$c bulk create image $pts -stride 2 -image $state($c,sign) -tags chart] first last
    set ids {}
    for {set i $first} {$i <= $last} {incr i} {lappend ids $i}
    $c bulk configure $ids -crop $crops
    foreach id $ids r $rot {if {$r != 0} {lappend state($c,turned) $id $r}}
    turn $c
    return $ids
}

proc drawing::run4 {c data from n flags a size on off texts} {
    set font [list {Noto Sans} [expr {-round($size)}] {*}[lindex {{} bold italic} $flags]]
    set up [font metrics $font -ascent]
    binary scan $data @[expr {$from + 4 * $n}]nu${n}nu${n}r${n}r[expr {2 * $n}]r[expr {2 * $n}] refs map rot offsets pts
    set color [color $c $a]
    lmap t $refs r $rot {ox oy} $offsets {x y} $pts {
        set u [expr {$r * acos(-1) / 180}]
        set oy [expr {$oy - $up}]
        $c create text [expr {$x + $ox * cos($u) - $oy * sin($u)}] [expr {$y + $ox * sin($u) + $oy * cos($u)}] \
            -text [lindex $texts $t] -font $font -fill $color -anchor nw -angle [expr {-$r}] -tags chart
    }
}

# Turns each sign that has an angle around its own place.
proc drawing::turn {c} {
    variable state
    foreach {id r} $state($c,turned) {
        lassign [$c coords $id] x y
        set u [expr {$r * acos(-1) / 180}]
        set s [expr {sin($u)}]
        set k [expr {cos($u)}]
        $c itemconfigure $id -transform [list $k $s [expr {-$s}] $k [expr {$x - $k * $x + $s * $y}] [expr {$y - $s * $x - $k * $y}]]
    }
}

# Hides what is below its scale limit.
proc drawing::limits {c} {
    variable state
    set scale [expr {$state($c,scale) / $state($c,zoom)}]
    foreach {id s} $state($c,limits) {
        $c itemconfigure $id -state [expr {$scale <= $s ? "normal" : "hidden"}]
    }
}

# Shows the drawing in another palette. No item is made again.
proc drawing::palette {c name} {
    variable state
    variable palettes
    set p [dict get $palettes $name]
    set state($c,palette) $p
    $c configure -background [string range [color $c 0] 0 6]
    foreach key {sign pattern} {
        if {$state($c,$key,png,$p) ne ""} {$state($c,$key) configure -data $state($c,$key,png,$p)}
    }
    foreach {n tile} [array get state $c,tile,*] {
        set a [lindex [split $n ,] end]
        lassign [lrange $state($c,pattern,cells) [expr {4 * $a}] [expr {4 * $a + 3}]] x y w h
        $tile copy $state($c,pattern) -from $x $y [expr {$x + $w}] [expr {$y + $h}] -compositingrule set
    }
    foreach {kind a ids} $state($c,colored) {
        set color [color $c $a]
        set option [expr {$kind == 1 ? "-outline" : "-fill"}]
        foreach id $ids {$c itemconfigure $id $option $color}
    }
}

# Zooms by the factor F around the canvas point X, Y. Signs, texts, figures, and
# the widths of lines keep their size: only their places move apart.
proc drawing::zoom {c f x y} {
    variable state
    set state($c,zoom) [expr {$state($c,zoom) * $f}]
    foreach {id r} $state($c,turned) {$c itemconfigure $id -transform ""}
    $c scale chart $x $y $f $f
    set figures {}
    foreach {id px py} $state($c,figures) {
        set nx [expr {$x + ($px - $x) * $f}]
        set ny [expr {$y + ($py - $y) * $f}]
        $c move $id [expr {$nx - $px}] [expr {$ny - $py}]
        lappend figures $id $nx $ny
    }
    set state($c,figures) $figures
    turn $c
    limits $c
}
