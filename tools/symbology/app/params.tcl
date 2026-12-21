# The drawing parameters of the symbology app.
#
#   symbology::params table KIND           ;# the parameters: a list of dicts
#   symbology::params defaults KIND        ;# name -> default, a dict
#   symbology::params clamp KIND DICT      ;# DICT on the range and the step
#   symbology::params need KIND DICT       ;# the side of the picture, in device px
#   symbology::params fit KIND DICT CAP    ;# {params P clamped 0|1 note N}
#   symbology::thumb scale W_MM H_MM PX_PER_MM BOX
#   symbology::thumb badge SCALE
#
# KIND is symbol, linestyle, or pattern (the tab names symbols, lines, and
# patterns are also accepted). Each parameter has the keys name, label,
# unit, min, max, step, and default. A flag has the range 0 to 1, step 1.
#
# The host draws a line style or a pattern on a canvas of px_w x px_h CSS
# px, and the PNG is px_w x pixel_ratio device px on each side. The side
# px_w is the pattern box, or the line length plus a margin of 24 px. The
# scale sets only the size of the drawing in the canvas: it never grows
# the canvas. So "need" is the side times the pixel ratio, with no scale.
# The engine has a cap of 4096 device px on a side. With the ranges below
# the largest need is 624 x 4 = 2496 px, so "fit" keeps every value on the
# range. For a smaller cap, "fit" lowers the pixel ratio to the largest
# step that keeps the side at the cap or under, and gives a note. It never
# changes the scale.
#
# This file is pure Tcl 8.6, with no Tk and no file I/O.

namespace eval symbology::params {
    namespace export table defaults clamp need fit
    namespace ensemble create

    # name label unit min max step default
    variable tables {
        symbol {
            {scale Scale x 0.25 8 0.25 4}
            {rotation Rotation deg 0 359 1 0}
            {ratio {Pixel ratio} x 1 4 1 1}
            {pivot {Show the pivot point} {} 0 1 1 1}
            {extent {Show the extent of the drawing} {} 0 1 1 0}
        }
        linestyle {
            {length Length px 80 600 10 300}
            {angle Angle deg 0 359 1 0}
            {curve Curvature {} -1 1 0.05 0}
            {scale Scale x 0.25 6 0.25 1.5}
            {ratio {Pixel ratio} x 1 4 1 1}
        }
        pattern {
            {box {Box size} px 64 600 8 296}
            {scale Scale x 0.25 6 0.25 1.5}
            {phasex {Phase x} px 0 100 1 0}
            {phasey {Phase y} px 0 100 1 0}
            {ratio {Pixel ratio} x 1 4 1 1}
        }
    }
    variable kinds {
        symbols symbol lines linestyle line linestyle linestyles linestyle
        patterns pattern
    }
    # The margin around a line, in px.
    variable margin 24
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

proc symbology::params::table {kind} {
    variable tables
    set out {}
    foreach row [dict get $tables [Kind $kind]] {
        lassign $row name label unit min max step def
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

# The side of the canvas in device px, with the parameters on the range:
# the value that the host gives as px_w x pixel_ratio. A symbol picture
# has a fixed size, so its need is 0.
proc symbology::params::need {kind d} {
    variable margin
    set kind [Kind $kind]
    set d [clamp $kind $d]
    set r [dict get $d ratio]
    switch -- $kind {
        linestyle {return [expr {int(ceil(([dict get $d length] + $margin) * $r))}]}
        pattern {return [expr {int(ceil([dict get $d box] * $r))}]}
    }
    return 0
}

proc symbology::params::fit {kind d cap} {
    set kind [Kind $kind]
    set d [clamp $kind $d]
    set need [need $kind $d]
    if {$need <= $cap} {
        return [dict create params $d clamped 0 note {}]
    }
    set want [dict get $d ratio]
    foreach row [table $kind] {
        if {[dict get $row name] eq "ratio"} {set p $row}
    }
    set min [dict get $p min]
    set step [dict get $p step]
    # The largest pixel ratio on the step that keeps the side at the cap
    # or under. The side at ratio 1 is at most 624 px.
    set side [expr {double($need) / $want}]
    set k [expr {floor(($cap / $side - $min) / $step + 1e-9)}]
    set ratio [Num [expr {max($min, $min + $k * $step)}]]
    dict set d ratio $ratio
    set note "Drawn at pixel ratio $ratio, the largest that fits $cap px. Pixel ratio [Num $want] needs $need px."
    return [dict create params $d clamped 1 note $note]
}

# The scale that fits the larger side of a drawing to 60 px of a 72 px box
# (or the same part of another box). Small symbols scale up with no limit.
proc symbology::thumb::scale {w_mm h_mm px_per_mm box} {
    set side [expr {max(double($w_mm), double($h_mm)) * $px_per_mm}]
    if {$side <= 0} {return 1}
    return [expr {($box * 60.0 / 72.0) / $side}]
}

# The badge of a thumbnail: "x6" for a scale above 2, else the empty text.
proc symbology::thumb::badge {scale} {
    if {$scale <= 2} {return {}}
    set r [expr {round($scale * 10) / 10.0}]
    if {$r == round($r)} {
        return x[expr {int(round($r))}]
    }
    return x$r
}
