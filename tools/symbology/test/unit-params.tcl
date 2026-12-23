# The tests of app/params.tcl.

proc unit::param {kind name} {
    foreach p [symbology::params table $kind] {
        if {[dict get $p name] eq $name} {return $p}
    }
    error "no parameter $name"
}

test params-names {
    set n {}
    foreach p [symbology::params table symbol] {lappend n [dict get $p name]}
    equal $n {scale rotation box ratio pivot extent}
    set n {}
    foreach p [symbology::params table linestyle] {lappend n [dict get $p name]}
    equal $n {length angle curve scale ratio}
    set n {}
    foreach p [symbology::params table pattern] {lappend n [dict get $p name]}
    equal $n {box scale phasex phasey ratio}
}

test params-row-keys {
    foreach k {symbol linestyle pattern} {
        foreach p [symbology::params table $k] {
            equal [dict keys $p] {name label unit min max step default}
        }
    }
}

test params-ranges {
    set p [unit::param symbol scale]
    equal [list [dict get $p min] [dict get $p max] [dict get $p step] [dict get $p default]] {0.25 8 0.25 1}
    set p [unit::param linestyle length]
    equal [list [dict get $p min] [dict get $p max] [dict get $p step] [dict get $p default]] {80 600 10 300}
    set p [unit::param linestyle curve]
    equal [list [dict get $p min] [dict get $p max] [dict get $p step]] {-1 1 0.05}
    set p [unit::param pattern box]
    equal [list [dict get $p min] [dict get $p max] [dict get $p step] [dict get $p default]] {64 600 8 344}
}

test params-defaults-on-step {
    foreach k {symbol linestyle pattern} {
        foreach p [symbology::params table $k] {
            dict with p {
                set n [expr {($default - $min) / $step}]
                check {abs($n - round($n)) < 1e-9} "$k $name default $default is on the step"
                check {$default >= $min && $default <= $max} "$k $name default in range"
            }
        }
    }
}

test params-kind-aliases {
    equal [symbology::params defaults lines] [symbology::params defaults linestyle]
    equal [symbology::params defaults patterns] [symbology::params defaults pattern]
    check {[catch {symbology::params table colour}]}
}

test params-clamp-range {
    set d [symbology::params clamp symbol {scale 20 box 9999 ratio 9}]
    equal [dict get $d scale] 8
    equal [dict get $d box] 1024
    equal [dict get $d ratio] 4
    set d [symbology::params clamp pattern {box 10000 scale 0}]
    equal [dict get $d box] 600
    equal [dict get $d scale] 0.25
}

test params-clamp-step {
    set d [symbology::params clamp symbol {scale 1.3 rotation 45.4}]
    equal [dict get $d scale] 1.25
    equal [dict get $d rotation] 45
    set d [symbology::params clamp pattern {box 299}]
    equal [dict get $d box] 296
    set d [symbology::params clamp linestyle {curve 0.33 length 305}]
    equal [dict get $d curve] 0.35
    check {[dict get $d length] in {300 310}}
}

test params-clamp-fills-defaults {
    equal [symbology::params clamp pattern {}] {box 344 scale 1 phasex 0 phasey 0 ratio 1}
}

test params-clamp-bad-number {
    set d [symbology::params clamp symbol {scale abc rotation NaN}]
    equal [dict get $d scale] 1
    equal [dict get $d rotation] 0
}

test params-clamp-keeps-other-keys {
    equal [dict get [symbology::params clamp symbol {palette night}] palette] night
}

test params-clamp-angle-wraps {
    foreach {in out} {720 0 360 0 -5 355 -90 270 361 1 359.6 0 45 45} {
        equal [dict get [symbology::params clamp symbol [list rotation $in]] rotation] $out "rotation $in"
        equal [dict get [symbology::params clamp linestyle [list angle $in]] angle] $out "angle $in"
    }
}

# The items of the tests: the form of engine::item.
namespace eval unit {
    variable buoy {id BUOY bounds {-3 -4 3 1} px_per_mm 3.779575228691101}
    # A drawing far from its pivot, as a topmark.
    variable far {id FAR bounds {-18 -20 -10 -12} px_per_mm 3.779575228691101}
    # The cell of DIAMOND1.
    variable diamond {id DIAMOND1 cell {22.5 43.13} px_per_mm 3.779575228691101}
}

test params-size-pattern {
    # The box. The scale has no effect on the picture.
    equal [symbology::params size pattern {box 600 scale 6}] {600 600}
    equal [symbology::params size pattern {box 600 scale 0.25} $::unit::diamond] {600 600}
    equal [symbology::params need pattern {box 600 scale 6 ratio 2}] 1200
}

test params-size-line-angle {
    # The room at scale 1 is 32 px on each side, and the engine margin is 24.
    equal [symbology::params size linestyle {length 300 angle 0 scale 1}] {388 88}
    equal [symbology::params size linestyle {length 300 angle 90 scale 1}] {88 388}
    equal [symbology::params size linestyle {length 300 angle 180 scale 1}] {388 88}
    # 300 x cos 45 = 212.1, plus 88.
    equal [symbology::params size linestyle {length 300 angle 45 scale 1}] {301 301}
    # 300 x cos 30 = 259.8, 300 x sin 30 = 150.
    equal [symbology::params size linestyle {length 300 angle 30 scale 1}] {348 238}
    equal [symbology::params size linestyle {length 600 angle 0 scale 6}] {1008 408}
}

test params-size-line-curve {
    # The height of the arc is the curvature times the length.
    equal [symbology::params size linestyle {length 300 curve 0.5 scale 1}] {388 238}
    equal [symbology::params size linestyle {length 300 curve -0.5 scale 1}] {388 238}
    equal [symbology::params size linestyle {length 300 curve 0.5 angle 90 scale 1}] {238 388}
}

test params-size-symbol {
    # Without the item, the box. A small drawing keeps the box.
    equal [symbology::params size symbol {box 296 scale 8}] {296 296}
    equal [symbology::params size symbol {box 296 scale 1} $::unit::buoy] {296 296}
    # The drawing has 6 x 5 mm. Its middle is the middle of the picture, so
    # the picture is 6 x 8 x 3.7796 + 2 x 20 px wide.
    equal [symbology::params size symbol {box 64 scale 8} $::unit::buoy] {222 192}
}

test params-extent-rotation {
    # The pivot stays at its place, and the drawing turns about it.
    set px [expr {(18 + 0) / 2.0 * 3.779575228691101}]
    set py [expr {(20 + 0) / 2.0 * 3.779575228691101}]
    lassign [symbology::params extent {scale 1 rotation 0} $::unit::far] x0 y0 x1 y1
    equal [format %.2f $x1] [format %.2f [expr {$px - 10 * 3.779575228691101}]]
    equal [format %.2f $y0] [format %.2f [expr {$py - 20 * 3.779575228691101}]]
    # 180 degrees: the drawing goes to the other side of the pivot.
    lassign [symbology::params extent {scale 1 rotation 180} $::unit::far] x0 y0 x1 y1
    equal [format %.2f $x0] [format %.2f [expr {$px + 10 * 3.779575228691101}]]
    # The picture has room for it.
    set w [lindex [symbology::params size symbol {box 64 scale 1 rotation 180} $::unit::far] 0]
    check {$w / 2.0 >= $x1} "$w / 2 >= $x1"
}

test params-fit-under-cap {
    set r [symbology::params fit pattern {box 296 scale 1.5} $::unit::diamond]
    equal [dict get $r clamped] 0
    equal [dict get $r note] {}
    equal [dict get $r params scale] 1.5
    equal [dict get $r size] {296 296}
}

test params-fit-pattern-scale {
    # 43.13 mm at scale 6 is 734 px. Scale 5 is 611 px.
    set r [symbology::params fit pattern {box 296 scale 6} $::unit::diamond]
    equal [dict get $r clamped] 1
    equal [dict get $r params scale] 5
    equal [dict get $r params ratio] 1
    equal [dict get $r note] {Drawn at scale 5, the largest for this pattern. Scale 6 needs a cell of 510 x 978 px, and the limit is 854 px.}
}

test params-fit-pattern-ratio {
    # 43.13 mm at scale 2 is 245 px: ratio 2 fits, and ratio 3 does not.
    set r [symbology::params fit pattern {box 296 scale 2 ratio 4} $::unit::diamond]
    equal [dict get $r params scale] 2 "the scale stays"
    equal [dict get $r params ratio] 2
    equal [dict get $r note] {Drawn at pixel ratio 2, the largest for this pattern at scale 2. Pixel ratio 4 needs a cell of 1304 px, and the limit is 854 px.}
}

test params-fit-pattern-each {
    # The cell is at the limit or below it for each value on the range, and
    # each lower value has a note.
    foreach item [list $::unit::diamond {id A cell {38.24 76.08} px_per_mm 3.779575228691101}] {
        for {set scale 0.25} {$scale <= 6} {set scale [expr {$scale + 0.25}]} {
            foreach ratio {1 2 3 4} {
                set r [symbology::params fit pattern [dict create scale $scale ratio $ratio] $item]
                set p [dict get $r params]
                set px [expr {[lindex [dict get $item cell] 1] * 3.779575228691101 * [dict get $p scale] * [dict get $p ratio]}]
                check {$px <= 854} "$scale $ratio $px"
                set same [expr {[dict get $p scale] == $scale && [dict get $p ratio] == $ratio}]
                equal [expr {[dict get $r note] eq ""}] $same "note at $scale $ratio"
            }
        }
    }
}

test params-fit-over-cap {
    set r [symbology::params fit linestyle {length 600 scale 6 ratio 4} {} 2100]
    equal [dict get $r clamped] 1
    equal [dict get $r params ratio] 2
    equal [dict get $r params scale] 6
    check {[symbology::params need linestyle [dict get $r params]] <= 2100}
    check {[symbology::params need linestyle [dict replace [dict get $r params] ratio 3]] > 2100} "the largest step"
    equal [dict get $r note] {Drawn at pixel ratio 2, the largest that fits 2100 px. Pixel ratio 4 needs 4032 px.}
}

test params-fit-line-in-range {
    foreach angle {0 30 45 90} {
        foreach scale {0.25 4.75} {
            set r [symbology::params fit linestyle [dict create length 600 angle $angle scale $scale ratio 4 curve 1]]
            equal [dict get $r clamped] 0 "$angle $scale"
        }
        # The longest bent line at the largest scale can lose one step.
        set r [symbology::params fit linestyle [dict create length 600 angle $angle scale 6 ratio 4 curve 1]]
        check {[dict get $r params ratio] >= 3} "$angle 6"
    }
}

test params-fit-symbol-grown {
    set r [symbology::params fit symbol {box 64 scale 8} $::unit::buoy]
    equal [dict get $r clamped] 0
    equal [dict get $r note] {}
    equal [dict get $r grown] {The drawing needs 222 x 192 px at this scale, so the picture is larger than the box of 64 px.}
    equal [dict get [symbology::params fit symbol {box 296 scale 1} $::unit::buoy] grown] {}
}

test thumb-scale-small {
    # A small symbol keeps its size on a chart.
    equal [symbology::thumb scale 1.5 1.5 3.2 72] 1.0
    equal [symbology::thumb badge 1.0] {}
}

test thumb-scale-larger-side {
    set s [symbology::thumb scale 30 10 4 72]
    equal [format %.1f [expr {30 * 4 * $s}]] 60.0
    equal [symbology::thumb badge $s] x0.5
}

test thumb-scale-box {
    equal [symbology::thumb scale 200 10 1 144] 0.6
}

test thumb-scale-empty {
    equal [symbology::thumb scale 0 0 4 72] 1
}

test thumb-badge {
    equal [symbology::thumb badge 1] {}
    equal [symbology::thumb badge 0.98] {}
    equal [symbology::thumb badge 0.5] x0.5
    equal [symbology::thumb badge 0.02] x0.1
}

test params-screen {
    # The default pixel ratio is that of the screen, a whole number.
    symbology::params screen 1.5
    equal [dict get [symbology::params defaults symbol] ratio] 2
    equal [dict get [symbology::params defaults pattern] ratio] 2
    symbology::params screen 1
    equal [dict get [symbology::params defaults symbol] ratio] 1
}
