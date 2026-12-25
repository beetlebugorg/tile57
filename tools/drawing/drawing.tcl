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
# A region is a file of blocks, each 512 pixels wide and high:
#
#   set r [drawing::read bay.t57]
#   foreach {z x y} [drawing::blocks $r] {set d [drawing::block $r $z $x $y]; …}
#
# It does not turn the chart.
# Not for navigation.

namespace eval drawing {
    variable palettes {day 0 dusk 1 night 2}
    # Where the copies of a text in the color of its halo stand, for a halo of 1 pixel.
    # Four are enough for the eye, and eight cost a small board two times as much.
    variable halo {-0.7 -0.7 0.7 -0.7 -0.7 0.7 0.7 0.7}
}

# The head and the parts of the file, as a dict.
proc drawing::read {path} {
    set f [open $path rb]
    set b [::read $f]
    close $f
    if {![string match T57DRAW1* $b] && ![string match T57AREA1* $b]} {
        error "\"$path\" is no drawing of tile57"
    }
    set d [parse $b]
    if {[dict exists $d part LIST]} {
        lassign [part $d LIST] n b
        binary scan $b n* rows
        foreach {z x y from length} $rows {dict set d block [list $z $x $y] [list $from $length]}
    }
    return $d
}

proc drawing::parse {b} {
    binary scan $b x8q3n2rn at size ratio parts
    set d [dict create lon [lindex $at 0] lat [lindex $at 1] zoom [lindex $at 2] size $size ratio $ratio]
    for {set i 0} {$i < $parts} {incr i} {
        binary scan $b @[expr {48 + 16 * $i}]a4n3 name row
        lassign $row n from length
        dict set d part $name [list $n [string range $b $from [expr {$from + $length - 1}]]]
    }
    dict set d texts [split [encoding convertfrom utf-8 [lindex [part $d TEXT] 1]] \n]
    # The runs of each layer.
    lassign [part $d RUNS] runs b
    for {set i 0} {$i < $runs} {incr i} {
        binary scan $b @[expr {32 * $i}]cucu kind flags
        dict lappend d [expr {$kind == 4 ? "names" : $kind == 3 || $flags & 2 ? "signs" : $kind == 2 ? "patterns" : "ground"}] $i
    }
    return $d
}

# The zoom, the column, and the row of each block of the region R.
proc drawing::blocks {r} {
    concat {*}[dict keys [dict get $r block]]
}

# One block as a drawing, with the colors, the signs, and the patterns of the region.
proc drawing::block {r z x y} {
    lassign [dict get $r block [list $z $x $y]] from length
    set d [parse [string range [lindex [part $r BLOK] 1] $from [expr {$from + $length - 1}]]]
    dict for {name value} [dict get $r part] {
        if {$name ni {LIST BLOK}} {dict set d part $name $value}
    }
    return $d
}

proc drawing::part {d name} {
    if {[dict exists $d part $name]} {dict get $d part $name} else {list 0 {}}
}

# Shows the drawing D on the canvas C in the palette NAME, or only the
# LAYERS of it.
proc drawing::show {c d {name day} {layers {ground patterns signs names}}} {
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
    set state($c,palette) $p
    set state($c,turned) {}
    set state($c,figures) {}
    set state($c,limits) {}
    set state($c,colored) {}
    forget $c
    $c configure -background [string range [color $c 0] 0 6]
    add $c $d 0 0 $layers
}

# Adds the drawing D to what the canvas shows, with its center at DX, DY. Blocks
# side by side go on layer by layer: the ground and the patterns of each block,
# cut at its edge, then the signs and the figures of each, and then the names of each.
# F is the size of the block, 1 at its own zoom, and each item gets the TAGS.
proc drawing::add {c d {dx 0} {dy 0} {layers {ground patterns signs names}} {f 1} {tags {}}} {
    set runs {}
    foreach layer $layers {if {[dict exists $d $layer]} {lappend runs {*}[dict get $d $layer]}}
    addruns $c $d $dx $dy [lsort -integer $runs] $f $tags
}

# Adds the RUNS of the drawing D, by their numbers.
proc drawing::addruns {c d dx dy runs f tags} {
    variable state
    set state($c,tags) [list chart new {*}$tags]
    set turned [llength $state($c,turned)]
    set limited [llength $state($c,limits)]
    set texts [dict get $d texts]
    set data [lindex [part $d DATA] 1]
    set b [lindex [part $d RUNS] 1]
    foreach i $runs {
        binary scan $b @[expr {32 * $i}]cucux2nu2r3nu2 kind flags ab w count
        lassign $ab a halo
        lassign $w size on off
        lassign $count n from
        set ids [run$kind $c $data $from $n $flags $a $size $on $off $texts $halo]
        binary scan $data @${from}nu$n limits
        # A figure, such as the arc of a light, keeps its size around its place.
        if {$kind < 2 && $flags & 2} {
            foreach id $ids {x y} [places $data $from $n] {
                $c dtag $id chart
                $c dtag $id new
                set x [expr {$x * $f + $dx}]
                set y [expr {$y * $f + $dy}]
                $c move $id $x $y
                lappend state($c,figures) $id $x $y
            }
        }
        foreach id $ids s $limits {if {$s} {lappend state($c,limits) $id $s}}
        if {$kind < 2} {lappend state($c,colored) $kind $a $ids}
    }
    if {$f != 1} {$c scale new 0 0 $f $f}
    if {$dx || $dy} {$c move new $dx $dy}
    $c dtag new
    turn $c $turned
    limits $c $limited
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
    variable state
    set rule [expr {$flags & 1 ? "evenodd" : "nonzero"}]
    set color [color $c $a]
    lmap p [shapes $data $from $n Z $flags] {$c create path $p -fill $color -outline "" -fillrule $rule -tags $state($c,tags)}
}

proc drawing::run1 {c data from n flags a size on off args} {
    variable state
    set color [color $c $a]
    set dash [expr {$on > 0 ? [list [expr {max(1, round($on))}] [expr {max(1, round($off))}]] : ""}]
    lmap p [shapes $data $from $n "" $flags] {$c create path $p -fill "" -outline $color -width $size -dash $dash -strokescale 0 -tags $state($c,tags)}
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
    lmap p [shapes $data $from $n Z $flags] {$c create path $p -fill "" -outline "" -fills [list [list paint $paint]] -fillrule evenodd -tags $state($c,tags)}
}

proc drawing::run3 {c data from n args} {
    variable state
    binary scan $data @[expr {$from + 4 * $n}]nu${n}nu${n}r${n}r[expr {2 * $n}] cells map rot pts
    set crops [lmap k $cells {
        lassign [lrange $state($c,sign,cells) [expr {4 * $k}] [expr {4 * $k + 3}]] x y w h
        list $x $y $w $h
    }]
    lassign [$c bulk create image $pts -stride 2 -image $state($c,sign) -tags $state($c,tags)] first last
    set ids {}
    for {set i $first} {$i <= $last} {incr i} {lappend ids $i}
    $c bulk configure $ids -crop $crops
    foreach id $ids r $rot {if {$r != 0} {lappend state($c,turned) $id $r}}
    return $ids
}

# Each text is a picture at its place. So the way from the place to the text
# keeps its size when the chart zooms, and the halo moves with the text.
proc drawing::run4 {c data from n flags a size on off texts halo} {
    variable state
    set font [list {Noto Sans} [expr {-round($size)}] {*}[lindex {{} bold italic} $flags]]
    binary scan $data @[expr {$from + 4 * $n}]nu${n}nu${n}r${n}r[expr {2 * $n}]r[expr {2 * $n}] refs map rot offsets pts
    lmap t $refs r $rot {ox oy} $offsets {x y} $pts {
        set name $c,text[incr state($c,count)]
        ztk::draw create $name
        set id [$c create picture $x $y -picture $name -tags $state($c,tags)]
        set state($c,word,$id) [list $name [lindex $texts $t] $font $ox $oy $a $halo [expr {$on > 0 ? $on : 1.25}]]
        word $c $id
        if {$r != 0} {lappend state($c,turned) $id $r}
        set id
    }
}

# Draws the text of the item ID in the colors of the palette, on its halo.
proc drawing::word {c id} {
    variable state
    variable halo
    lassign $state($c,word,$id) name text font x y a b wide
    ztk::draw clear $name
    set color [color $c $b]
    if {[string range $color 7 8] ne "00"} {
        foreach {dx dy} $halo {
            ztk::draw text $name [expr {$x + $dx * $wide}] [expr {$y + $dy * $wide}] $text -font $font -color $color
        }
    }
    ztk::draw text $name $x $y $text -font $font -color [color $c $a]
}

# Deletes the pictures of the texts IDS, or of each text.
proc drawing::forget {c args} {
    variable state
    foreach key [expr {[llength $args] ? [lmap id [lindex $args 0] {set key $c,word,$id}] : [array names state $c,word,*]}] {
        if {![info exists state($key)]} continue
        ztk::draw delete [lindex $state($key) 0]
        unset state($key)
    }
}

# Turns each sign that has an angle around its own place, from the one at FIRST
# of the list.
proc drawing::turn {c {first 0}} {
    variable state
    foreach {id r} [lrange $state($c,turned) $first end] {
        lassign [$c coords $id] x y
        set u [expr {$r * acos(-1) / 180}]
        set s [expr {sin($u)}]
        set k [expr {cos($u)}]
        $c itemconfigure $id -transform [list $k $s [expr {-$s}] $k [expr {$x - $k * $x + $s * $y}] [expr {$y - $s * $x - $k * $y}]]
    }
}

# Hides what is below its scale limit, from the item at FIRST of the list.
proc drawing::limits {c {first 0}} {
    variable state
    set scale [expr {$state($c,scale) / $state($c,zoom)}]
    foreach {id s} [lrange $state($c,limits) $first end] {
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
    foreach key [array names state $c,word,*] {word $c [lindex [split $key ,] end]}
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
