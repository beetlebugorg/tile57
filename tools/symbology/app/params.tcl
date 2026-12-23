# The drawing parameters of the symbology app.
#
#   symbology::params table KIND            ;# the parameters: a list of dicts
#   symbology::params defaults KIND         ;# name -> default, a dict
#   symbology::params clamp KIND DICT       ;# DICT on the range and the step
#   symbology::params size KIND DICT ?ITEM? ;# {W H}: the picture, in CSS px
#   symbology::params need KIND DICT ?ITEM? ;# the larger side, in device px
#   symbology::params fit KIND DICT ?ITEM? ?CAP? ?CELLCAP?
#                                           ;# {params P size {W H} clamped 0|1 note N grown G}
#   symbology::params extent DICT ITEM      ;# {X0 Y0 X1 Y1}: a symbol in its picture
#   symbology::thumb scale W_MM H_MM PX_PER_MM BOX
#   symbology::thumb badge SCALE
#
# KIND is symbol, linestyle, or pattern (the tab names symbols, lines, and
# patterns are also accepted). Each parameter has the keys name, label,
# unit, min, max, step, and default. A flag has the range 0 to 1, step 1.
# ITEM is the dict of engine::item: the bounds of a symbol about its pivot
# or the cell of a pattern, in mm, and px_per_mm. Without ITEM, the size of
# the drawing has no effect.
#
# The engine draws an item on a canvas of W x H CSS px, and the PNG has W x
# ratio by H x ratio device px. The size of the canvas:
#
#   symbol      the box, or more when the drawing and its pivot need more at
#               this scale and rotation. The drawing is never cut.
#   linestyle   the extent of the line at its length, angle, and curvature,
#               plus the margin of the engine (12 px on each side) and the
#               room of the symbols on the line (32 px for a scale of 1).
#   pattern     the box.
#
# The engine has a cap of 4096 device px on a side of the PNG, and a cap of
# 854 device px on a side of the cell of a pattern. Above a cap, "fit"
# lowers the pixel ratio first, because the size on the screen stays the
# same. A pattern cell over its cap at ratio 1 also lowers the scale. The
# note names the value that is drawn, and what the value of the user needs.
# "grown" is the text for a symbol picture that is larger than the box.
#
# This file is pure Tcl 8.6, with no Tk and no file I/O.

namespace eval symbology::params {
    namespace export table defaults clamp size need fit extent pivot screen
    variable screen 1
    namespace ensemble create

    # name label unit min max step default
    variable tables {
        symbol {
            {scale Scale x 0.25 8 0.25 1}
            {rotation Rotation deg 0 359 1 0}
            {box {Box size} px 64 1024 8 296}
            {ratio {Pixel ratio} x 1 4 1 1}
            {pivot {Show the anchor point} {} 0 1 1 1}
            {extent {Show the extent of the drawing} {} 0 1 1 0}
        }
        linestyle {
            {length Length px 80 600 10 300}
            {angle Angle deg 0 359 1 0}
            {curve Curvature {} -1 1 0.05 0}
            {scale Scale x 0.25 6 0.25 1}
            {ratio {Pixel ratio} x 1 4 1 1}
        }
        pattern {
            {box {Box size} px 64 600 8 344}
            {scale Scale x 0.25 6 0.25 1}
            {phasex {Phase x} px 0 100 1 0}
            {phasey {Phase y} px 0 100 1 0}
            {ratio {Pixel ratio} x 1 4 1 1}
        }
    }
    variable kinds {
        symbols symbol lines linestyle line linestyle linestyles linestyle
        patterns pattern
    }
    # The parameters that wrap: 360 degrees is 0.
    variable angles {rotation angle}
    # The margin of the engine around a line, on both sides together, in px.
    variable margin 24
    # The room of the symbols of a line style on each side of the line, in px
    # at scale 1. A symbol has its anchor on the line, and none goes further
    # than 8.22 mm from its anchor (EMRCRTC1 and EMRCRTC2 of RCRTCL11), which
    # is 31.1 px.
    variable room 32
}

namespace eval symbology::thumb {
    namespace export scale badge
    namespace ensemble create
}

proc symbology::params::Kind {kind} {
    variable kinds
    variable tables
    if {[dict exists $kinds $kind]} {set kind [dict get $kinds $kind]}
    if {![dict exists $tables $kind]} {
        error "bad kind \"$kind\": should be symbol, linestyle, or pattern"
    }
    return $kind
}

# The device px in one px of the screen, 1 to 4: the default pixel ratio, so
# a picture is sharp. With N, it sets the value.
proc symbology::params::screen {args} {
    variable screen
    if {[llength $args]} {set screen [expr {max(1, min(4, int(ceil([lindex $args 0] - 0.01))))}]}
    return $screen
}

proc symbology::params::table {kind} {
    variable tables
    variable screen
    set out {}
    foreach row [dict get $tables [Kind $kind]] {
        lassign $row name label unit min max step def
        if {$name eq "ratio"} {set def $screen}
        lappend out [dict create name $name label $label unit $unit \
            min $min max $max step $step default $def]
    }
    return $out
}

proc symbology::params::defaults {kind} {
    set d {}
    foreach p [table $kind] {
        dict set d [dict get $p name] [dict get $p default]
    }
    return $d
}

# A number in its short form: 4 and not 4.0, 0.25 and not 0.25000000001.
proc symbology::params::Num {v} {
    set v [expr {double($v)}]
    if {$v == round($v)} {
        return [expr {int(round($v))}]
    }
    set s [format %.6f $v]
    return [string trimright [string trimright $s 0] .]
}

# A value on the range and on the step of one parameter.
proc symbology::params::Snap {p v} {
    set min [dict get $p min]
    set max [dict get $p max]
    set step [dict get $p step]
    # A text that is not a number, NaN, or an infinity gives the default.
    if {![string is double -strict $v] || [catch {expr {double($v)}} v]
            || $v != $v || abs($v) == Inf} {
        return [dict get $p default]
    }
    variable angles
    if {[dict get $p name] in $angles} {
        set v [expr {round($v / $step) * $step}]
        set v [expr {$v - floor($v / 360.0) * 360}]
    }
    set v [expr {$min + round(($v - $min) / $step) * $step}]
    if {$v < $min} {set v $min}
    if {$v > $max} {set v [expr {$min + floor(($max - $min) / $step + 1e-9) * $step}]}
    return [Num $v]
}

proc symbology::params::clamp {kind d} {
    set out $d
    foreach p [table $kind] {
        set name [dict get $p name]
        if {[dict exists $d $name]} {
            dict set out $name [Snap $p [dict get $d $name]]
        } else {
            dict set out $name [dict get $p default]
        }
    }
    return $out
}

# The extent of a symbol in its picture, in CSS px from the middle of the
# picture: {X0 Y0 X1 Y1}. The engine puts the middle of the union of the
# drawing and the pivot in the middle of the canvas, then turns the drawing
# about the pivot. With PIVOT 1, the extent has the pivot in it.
proc symbology::params::extent {d item {pivot 0}} {
    if {![dict exists $item bounds] || [llength [dict get $item bounds]] != 4} {
        return {0 0 0 0}
    }
    set d [clamp symbol $d]
    lassign [dict get $item bounds] x0 y0 x1 y1
    set k [expr {[dict get $item px_per_mm] * [dict get $d scale]}]
    set px [expr {-(min($x0, 0) + max($x1, 0)) / 2.0 * $k}]
    set py [expr {-(min($y0, 0) + max($y1, 0)) / 2.0 * $k}]
    set rad [expr {[dict get $d rotation] * acos(-1) / 180}]
    set c [expr {cos($rad)}]
    set s [expr {sin($rad)}]
    set xs {}
    set ys {}
    if {$pivot} {
        lappend xs $px
        lappend ys $py
    }
    foreach {x y} [list $x0 $y0 $x1 $y0 $x1 $y1 $x0 $y1] {
        lappend xs [expr {$px + ($x * $c - $y * $s) * $k}]
        lappend ys [expr {$py + ($x * $s + $y * $c) * $k}]
    }
    return [list [tcl::mathfunc::min {*}$xs] [tcl::mathfunc::min {*}$ys] \
        [tcl::mathfunc::max {*}$xs] [tcl::mathfunc::max {*}$ys]]
}

# The place of the pivot of a symbol in its picture, {X Y} in CSS px from
# the middle of the picture.
proc symbology::params::pivot {d item} {
    if {![dict exists $item bounds] || [llength [dict get $item bounds]] != 4} {return {0 0}}
    set d [clamp symbol $d]
    lassign [dict get $item bounds] x0 y0 x1 y1
    set k [expr {[dict get $item px_per_mm] * [dict get $d scale]}]
    return [list [expr {-(min($x0, 0) + max($x1, 0)) / 2.0 * $k}] \
        [expr {-(min($y0, 0) + max($y1, 0)) / 2.0 * $k}]]
}

# The width and the height of a line with its angle and curvature. The arc
# is a parabola, and its height is the curvature times the length.
proc symbology::params::LineExtent {d} {
    set len [dict get $d length]
    set rad [expr {[dict get $d angle] * acos(-1) / 180}]
    set ux [expr {cos($rad)}]
    set uy [expr {sin($rad)}]
    set sag [expr {[dict get $d curve] * $len}]
    set xs {}
    set ys {}
    for {set i 0} {$i <= 96} {incr i} {
        set t [expr {$i / 48.0 - 1}]
        set along [expr {$t * $len / 2.0}]
        set off [expr {$sag * (1 - $t * $t)}]
        lappend xs [expr {$along * $ux + $off * $uy}]
        lappend ys [expr {$along * $uy - $off * $ux}]
    }
    return [list [expr {[tcl::mathfunc::max {*}$xs] - [tcl::mathfunc::min {*}$xs]}] \
        [expr {[tcl::mathfunc::max {*}$ys] - [tcl::mathfunc::min {*}$ys]}]]
}

# The size of the picture in CSS px, {W H}, with the parameters on the
# range.
proc symbology::params::size {kind d {item {}}} {
    variable margin
    variable room
    set kind [Kind $kind]
    set d [clamp $kind $d]
    switch -- $kind {
        symbol {
            set box [dict get $d box]
            lassign [extent $d $item 1] x0 y0 x1 y1
            # The pen goes past the bounds.
            set pad [expr {4 + 2 * [dict get $d scale]}]
            set w [expr {2 * (max(-$x0, $x1) + $pad)}]
            set h [expr {2 * (max(-$y0, $y1) + $pad)}]
            return [list [expr {int(ceil(max($box, $w)))}] [expr {int(ceil(max($box, $h)))}]]
        }
        linestyle {
            lassign [LineExtent $d] w h
            set pad [expr {$margin + 2 * $room * [dict get $d scale]}]
            # The tolerance keeps the noise of cos and sin out of the ceil.
            return [list [expr {int(ceil($w + $pad - 1e-6))}] [expr {int(ceil($h + $pad - 1e-6))}]]
        }
        pattern {
            return [list [dict get $d box] [dict get $d box]]
        }
    }
}

# The larger side of the picture in device px, with the parameters on the
# range.
proc symbology::params::need {kind d {item {}}} {
    set d [clamp $kind $d]
    return [expr {int(ceil([tcl::mathfunc::max {*}[size $kind $d $item]] * [dict get $d ratio]))}]
}

# The largest value of one parameter on its step, at most V.
proc symbology::params::Below {kind name v} {
    foreach row [table $kind] {
        if {[dict get $row name] ne $name} continue
        set min [dict get $row min]
        set step [dict get $row step]
        set k [expr {floor(($v - $min) / double($step) + 1e-9)}]
        return [Num [expr {max($min, $min + $k * $step)}]]
    }
}

proc symbology::params::fit {kind d {item {}} {cap 4096} {cellcap 854}} {
    set kind [Kind $kind]
    set d [clamp $kind $d]
    set notes {}
    set want [dict get $d ratio]
    set scale [dict get $d scale]

    # The cell of a pattern, in CSS px at the scale of the user.
    if {$kind eq "pattern" && [dict exists $item cell]} {
        set k [expr {[dict get $item px_per_mm] * $scale}]
        lassign [dict get $item cell] cw ch
        set cw [expr {$cw * $k}]
        set ch [expr {$ch * $k}]
        set big [expr {max($cw, $ch)}]
        if {$big > $cellcap} {
            set low [Below $kind scale [expr {$scale * $cellcap / $big}]]
            lappend notes "Drawn at scale $low, the largest for this pattern. Scale $scale needs a cell of [expr {round($cw)}] x [expr {round($ch)}] px, and the limit is $cellcap px."
            dict set d scale $low
            set big [expr {$big * $low / $scale}]
        }
        if {$big * $want > $cellcap} {
            set low [Below $kind ratio [expr {$cellcap / $big}]]
            lappend notes "Drawn at pixel ratio $low, the largest for this pattern at scale [dict get $d scale]. Pixel ratio $want needs a cell of [expr {round($big * $want)}] px, and the limit is $cellcap px."
            dict set d ratio $low
        }
    }

    set size [size $kind $d $item]
    set side [tcl::mathfunc::max {*}$size]
    set ratio [dict get $d ratio]
    if {$side * $ratio > $cap} {
        set low [Below $kind ratio [expr {double($cap) / $side}]]
        lappend notes "Drawn at pixel ratio $low, the largest that fits $cap px. Pixel ratio $ratio needs [expr {int(ceil($side * $ratio))}] px."
        dict set d ratio $low
    }
    set clamped [expr {[llength $notes] > 0}]
    set grown {}
    if {$kind eq "symbol" && $side > [dict get $d box]} {
        set grown "The drawing needs [lindex $size 0] x [lindex $size 1] px at this scale, so the picture is larger than the box of [dict get $d box] px."
    }
    return [dict create params $d size $size clamped $clamped note [join $notes " "] grown $grown]
}

# The scale of a drawing in a box: 1, the size on a chart. A drawing with a
# side over 60 px of a 72 px box (or the same part of another box) is smaller.
proc symbology::thumb::scale {w_mm h_mm px_per_mm box} {
    set side [expr {max(double($w_mm), double($h_mm)) * $px_per_mm}]
    if {$side <= 0} {return 1}
    return [expr {min(1.0, ($box * 60.0 / 72.0) / $side)}]
}

# The badge of a thumbnail: "x0.5" for a drawing smaller than on a chart,
# else the empty text.
proc symbology::thumb::badge {scale} {
    set r [expr {round($scale * 10) / 10.0}]
    if {$r >= 1} {return {}}
    return x[expr {max($r, 0.1)}]
}
