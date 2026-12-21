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
    equal $n {scale rotation ratio pivot extent}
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
    equal [list [dict get $p min] [dict get $p max] [dict get $p step] [dict get $p default]] {0.25 8 0.25 4}
    set p [unit::param linestyle length]
    equal [list [dict get $p min] [dict get $p max] [dict get $p step] [dict get $p default]] {80 600 10 300}
    set p [unit::param linestyle curve]
    equal [list [dict get $p min] [dict get $p max] [dict get $p step]] {-1 1 0.05}
    set p [unit::param pattern box]
    equal [list [dict get $p min] [dict get $p max] [dict get $p step] [dict get $p default]] {64 600 8 296}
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
    set d [symbology::params clamp symbol {scale 20 rotation -5 ratio 9}]
    equal [dict get $d scale] 8
    equal [dict get $d rotation] 0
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
    equal [symbology::params clamp pattern {}] {box 296 scale 1.5 phasex 0 phasey 0 ratio 1}
}

test params-clamp-bad-number {
    set d [symbology::params clamp symbol {scale abc rotation NaN}]
    equal [dict get $d scale] 4
    equal [dict get $d rotation] 0
}

test params-clamp-keeps-other-keys {
    equal [dict get [symbology::params clamp symbol {palette night}] palette] night
}

test params-need {
    # The need is the side times the pixel ratio. The scale has no effect.
    equal [symbology::params need pattern {box 600 scale 6 ratio 1}] 600
    equal [symbology::params need pattern {box 600 scale 0.25 ratio 1}] 600
    equal [symbology::params need pattern {box 600 scale 6 ratio 2}] 1200
    equal [symbology::params need linestyle {length 600 scale 6 ratio 1}] 624
    equal [symbology::params need linestyle {length 600 scale 6 ratio 4}] 2496
    equal [symbology::params need symbol {scale 8}] 0
}

test params-fit-under-cap {
    set r [symbology::params fit pattern {box 296 scale 1.5} 4096]
    equal [dict get $r clamped] 0
    equal [dict get $r note] {}
    equal [dict get $r params scale] 1.5
}

test params-fit-pattern-scale-6-box-600 {
    # The engine draws this request at scale 6: the canvas is 2400 px.
    set r [symbology::params fit pattern {box 600 scale 6 ratio 4} 4096]
    equal [symbology::params need pattern {box 600 scale 6 ratio 4}] 2400
    equal [dict get $r clamped] 0
    equal [dict get $r note] {}
    equal [dict get $r params scale] 6
    equal [dict get $r params ratio] 4
}

test params-fit-all-in-range {
    # Each value on the range fits the engine cap of 4096 px.
    foreach kind {pattern linestyle} side {box length} {
        set top [dict get [unit::param $kind $side] max]
        foreach scale {0.25 1.5 6} {
            foreach ratio {1 2 3 4} {
                set r [symbology::params fit $kind [dict create $side $top scale $scale ratio $ratio] 4096]
                equal [dict get $r clamped] 0 "$kind $scale $ratio"
                equal [dict get $r params scale] $scale
            }
        }
    }
}

test params-fit-over-cap-pattern {
    set r [symbology::params fit pattern {box 600 scale 6 ratio 4} 2000]
    equal [dict get $r clamped] 1
    equal [dict get $r params ratio] 3
    equal [dict get $r params scale] 6 "the scale stays"
    check {[symbology::params need pattern [dict get $r params]] <= 2000}
    equal [dict get $r note] {Drawn at pixel ratio 3, the largest that fits 2000 px. Pixel ratio 4 needs 2400 px.}
}

test params-fit-over-cap-line {
    set r [symbology::params fit linestyle {length 600 scale 6 ratio 4} 1300]
    equal [dict get $r clamped] 1
    equal [dict get $r params ratio] 2
    equal [dict get $r params scale] 6
    check {[symbology::params need linestyle [dict get $r params]] <= 1300}
    check {[symbology::params need linestyle [dict replace [dict get $r params] ratio 3]] > 1300} "the largest step"
}

test params-fit-symbol {
    equal [dict get [symbology::params fit symbol {scale 8 ratio 4} 4096] clamped] 0
}

test thumb-scale-small {
    # A 1.5 x 1.5 mm symbol at 3.2 px per mm is 4.8 px: it fits 60 px.
    set s [symbology::thumb scale 1.5 1.5 3.2 72]
    equal [format %.3f [expr {1.5 * 3.2 * $s}]] 60.000
    equal [symbology::thumb badge $s] x12.5
}

test thumb-scale-larger-side {
    set s [symbology::thumb scale 30 10 4 72]
    equal [format %.1f [expr {30 * 4 * $s}]] 60.0
    equal [symbology::thumb badge $s] {}
}

test thumb-scale-no-2x-limit {
    check {[symbology::thumb scale 0.5 0.5 4 72] > 20}
}

test thumb-scale-box {
    set s [symbology::thumb scale 10 10 1 144]
    equal [format %.1f $s] 12.0
}

test thumb-scale-empty {
    equal [symbology::thumb scale 0 0 4 72] 1
}

test thumb-badge {
    equal [symbology::thumb badge 6] x6
    equal [symbology::thumb badge 6.02] x6
    equal [symbology::thumb badge 2.5] x2.5
    equal [symbology::thumb badge 2] {}
    equal [symbology::thumb badge 1] {}
    equal [symbology::thumb badge 0.5] {}
}
