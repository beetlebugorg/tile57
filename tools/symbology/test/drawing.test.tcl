# The checks of the Drawing and Grounds pages: each parameter, the limits
# of a pattern cell, the box of a line, the default ground, the choice that
# stays, the colours in each theme, and the keys.

set fixtures [harness::dir]/fixtures

namespace eval drawtest {
    variable scratch [image create photo]
}

# Selects an item, and waits for the picture.
proc drawtest::item {tab id} {
    symbology::shell::tab $tab
    symbology::state::set item $id
    settle
}

# Waits for the timer of the page (the test clock is virtual).
proc drawtest::settle {} {
    update
    after 200 {set ::drawtest::done 1}
    vwait ::drawtest::done
    update
}

proc drawtest::page {name} {
    $paths::pages select [paths::page $name]
    settle
}

# The first state of each test.
proc drawtest::reset {} {
    wm geometry . 1280x800
    symbology::state::set palette day
    symbology::picture::pick usual
    foreach kind {symbol linestyle pattern} {symbology::drawing::reset $kind}
    $paths::pages select 0
    settle
}

# The picture, with the marks of the pivot that the well draws.
proc drawtest::bytes {} {
    set c $symbology::drawing::frame.view.main.well.c
    set bytes [dict get [symbology::drawing::shown] bytes]
    if {$bytes eq ""} {return ""}
    return $bytes[lmap i [$c find withtag pivot] {$c coords $i}]
}

proc drawtest::key {w keysym {state 0}} {
    focus $w
    update
    ztk::inject . key $keysym -state $state
    settle
}

# The box {X0 Y0 X1 Y1} of the px of a photo that do not have the colour
# FILL, or "" for none.
proc drawtest::drawn {photo fill} {
    set y -1
    set box {}
    foreach row [$photo data] {
        incr y
        set xs [lsearch -all -not -exact $row $fill]
        if {![llength $xs]} continue
        set a [lindex $xs 0]
        set b [lindex $xs end]
        if {$box eq ""} {
            set box [list $a $y $b $y]
        } else {
            set box [list [expr {min($a, [lindex $box 0])}] [lindex $box 1] \
                [expr {max($b, [lindex $box 2])}] $y]
        }
    }
    return $box
}

# Draws in the scratch photo, with changes to the default parameters.
proc drawtest::draw {kind id changes {ground DEPDW}} {
    variable scratch
    symbology::picture::draw $scratch $kind $id \
        [dict merge [symbology::params defaults $kind] $changes] day $ground
}

# The keys of the parameters of KIND whose change does not change the
# picture on the page. Each other value is far from the default.
proc drawtest::dead {tab kind id values} {
    item $tab $id
    set dead {}
    set names [lmap p [symbology::params table $kind] {dict get $p name}]
    if {[lsort $names] ne [lsort [dict keys $values]]} {return "names: $names"}
    dict for {name v} $values {
        symbology::drawing::reset $kind
        settle
        set before [bytes]
        # The control: the same value gives the same bytes.
        symbology::drawing::set $kind $name [dict get [symbology::params defaults $kind] $name]
        symbology::drawing::Draw
        if {[bytes] ne $before || $before eq ""} {lappend dead "$name: control"}
        symbology::drawing::set $kind $name $v
        settle
        if {[bytes] eq $before} {lappend dead $name}
    }
    symbology::drawing::reset $kind
    settle
    set before [bytes]
    foreach p {dusk night} {
        symbology::state::set palette $p
        settle
        if {[bytes] eq $before} {lappend dead "palette $p"}
    }
    symbology::state::set palette day
    settle
    foreach g [symbology::ground list] {
        set t [dict get $g token]
        if {$t eq [dict get [symbology::picture::usual $kind $id] token]} continue
        symbology::picture::pick $t
        settle
        if {[bytes] eq $before} {lappend dead "ground $t"}
    }
    symbology::picture::pick usual
    settle
    if {[bytes] ne $before} {lappend dead "usual: control"}
    return $dead
}

drawtest::reset

# ---- the parameters -------------------------------------------------------------

test draw-1.1 {each parameter of a symbol changes the picture} -body {
    drawtest::dead symbols symbol BOYCAN11 {scale 6 rotation 30 box 200 ratio 2 pivot 0 extent 1}
} -cleanup drawtest::reset -result {}

test draw-1.2 {each parameter of a line style changes the picture} -body {
    drawtest::dead lines linestyle ACHARE51 {length 400 angle 45 curve 0.5 scale 3 ratio 2}
} -cleanup drawtest::reset -result {}

test draw-1.3 {each parameter of a pattern changes the picture} -body {
    drawtest::dead patterns pattern DIAMOND1 {box 400 scale 3 phasex 20 phasey 20 ratio 2}
} -cleanup drawtest::reset -result {}

test draw-1.4 {each parameter has a control, with a name for a screen reader} -body {
    set bad {}
    foreach {tab kind id} {symbols symbol BOYCAN11 lines linestyle ACHARE51 patterns pattern DIAMOND1} {
        drawtest::item $tab $id
        foreach p [symbology::params table $kind] {
            set name [dict get $p name]
            set parts [expr {$name in {pivot extent} ? "flag" : "slide box"}]
            foreach part $parts {
                set w [paths::control $name $part]
                if {![winfo ismapped $w]} {lappend bad "$kind $name $part"}
                if {$part ne "flag" && [dict get [ztk::accessible $w] -name] eq ""} {
                    lappend bad "$kind $name $part: no name"
                }
            }
        }
    }
    set bad
} -cleanup drawtest::reset -result {}

test draw-1.5 {the picture is on the page, and the well has the colour of the ground} -body {
    drawtest::item symbols BOYCAN11
    set token [dict get [symbology::picture::usual symbol BOYCAN11] token]
    list [llength [$paths::drawingwell find withtag picture]] \
        [expr {[$paths::drawingwell cget -background] eq [engine::hex $token day]}] \
        [string match "BOYCAN11 at scale 1, day palette, over *" [dict get [ztk::accessible $paths::drawingwell] -name]]
} -cleanup drawtest::reset -result {1 1 1}

test draw-1.6 {the keys of a slider: one step, ten steps, and the limits} -body {
    drawtest::item symbols BOYCAN11
    set out {}
    foreach k {Right Up Left Prior Next Home End} {
        drawtest::key [paths::control scale slide] $k
        lappend out [dict get [symbology::drawing::values symbol] scale]
    }
    # An angle wraps.
    drawtest::key [paths::control rotation slide] Left
    lappend out [dict get [symbology::drawing::values symbol] rotation]
} -cleanup drawtest::reset -result {1.25 1.5 1.25 3.75 1.25 0.25 8 359}

test draw-1.7 {a typed value goes on the range, and a text gives the old value back} -body {
    drawtest::item symbols BOYCAN11
    set w [paths::control scale box]
    set out {}
    foreach text {6.1 99 abc} {
        focus $w
        $w delete 0 end
        ztk::inject . text $text
        drawtest::key $w Return
        lappend out [$w get] [dict get [symbology::drawing::shown] params scale]
    }
    set out
} -cleanup drawtest::reset -result {6 6 8 8 8 8}

test draw-1.8 {Reset gives the defaults, and the other kinds keep their values} -body {
    drawtest::item patterns DIAMOND1
    symbology::drawing::set pattern box 400
    drawtest::item symbols BOYCAN11
    symbology::drawing::set symbol scale 2
    $paths::controls.reset.b invoke
    drawtest::settle
    list [expr {[symbology::drawing::values symbol] eq [symbology::params defaults symbol]}] \
        [dict get [symbology::drawing::values pattern] box]
} -cleanup drawtest::reset -result {1 400}

test draw-1.9 {ten fast changes draw the last value, and not each value} -body {
    drawtest::item symbols BOYCAN11
    set n 0
    trace add execution symbology::drawing::Draw enter {apply {args {incr ::n}}}
    foreach v {1 1.5 2 2.5 3 3.5 4 4.5 5 5.5} {
        symbology::drawing::Slide symbol scale $v
    }
    drawtest::settle
    list [expr {$n <= 2}] [dict get [symbology::drawing::shown] params scale]
} -cleanup {
    trace remove execution symbology::drawing::Draw enter {apply {args {incr ::n}}}
    unset n
    drawtest::reset
} -result {1 5.5}

# ---- the limits -------------------------------------------------------------------

test draw-1.10 {the anchor point can be off, and stays off after a reset} -body {
    drawtest::item symbols BOYCAN11
    set c $symbology::drawing::frame.view.main.well.c
    set out [llength [$c find withtag pivot]]
    foreach on {0 1} {
        set symbology::drawing::B(pivot) $on
        symbology::drawing::Flag symbol pivot
        drawtest::settle
        lappend out [llength [$c find withtag pivot]] [app::prefs get drawing.anchor]
        symbology::drawing::reset symbol
        drawtest::settle
        lappend out [llength [$c find withtag pivot]]
    }
    set out
} -cleanup {app::prefs set drawing.anchor 1; drawtest::reset} -result {9 0 0 0 9 1 9}

test draw-2.1 {each pattern at each scale and ratio is a picture, with a note when a value is lower} -body {
    set bad {}
    set notes 0
    foreach item [engine::list pattern] {
        set id [dict get $item id]
        for {set scale 0.25} {$scale <= 6} {set scale [expr {$scale + 0.25}]} {
            foreach ratio {1 4} {
                set d [drawtest::draw pattern $id [list box 64 scale $scale ratio $ratio]]
                set p [dict get $d params]
                set same [expr {[dict get $p scale] == $scale && [dict get $p ratio] == $ratio}]
                if {![dict get $d ok] || ![string match "\x89PNG*" [dict get $d bytes]]} {
                    lappend bad "$id $scale $ratio: [dict get $d error]"
                } elseif {$same != ([dict get $d note] eq "")} {
                    lappend bad "$id $scale $ratio: note [dict get $d note]"
                }
                if {!$same} {incr notes}
            }
        }
    }
    list $bad [expr {$notes > 0}]
} -result {{} 1}

test draw-2.2 {a pattern picture that is only its ground has a message, and the default box has none} -body {
    set bad {}
    set hints 0
    set fill [engine::hex DEPDW day]
    foreach item [engine::list pattern] {
        set id [dict get $item id]
        foreach scale {0.25 0.5 1 1.5 2 3 4 5 6} {
            set d [drawtest::draw pattern $id [list scale $scale]]
            if {[drawtest::drawn $drawtest::scratch $fill] eq "" || [dict get $d hint] ne ""} {
                lappend bad "$id $scale"
            }
            # The smallest box, at 4 phases.
            foreach phase {0 30 60 90} {
                set d [drawtest::draw pattern $id [list box 64 scale $scale phasex $phase phasey $phase]]
                set empty [expr {[drawtest::drawn $drawtest::scratch $fill] eq ""}]
                if {$empty != ([dict get $d hint] ne "")} {lappend bad "$id $scale at phase $phase"}
                incr hints $empty
            }
        }
    }
    list $bad [expr {$hints > 0}]
} -result {{} 1}

test draw-2.3 {a pattern over the cap shows its note below the well} -body {
    drawtest::item patterns DIAMOND1
    set out [winfo ismapped $paths::drawingnote]
    symbology::drawing::set pattern scale 6
    drawtest::settle
    lappend out [winfo ismapped $paths::drawingnote] [$paths::drawingnote cget -text] \
        [dict get [symbology::drawing::shown] ok] [[paths::control scale box] get]
} -cleanup drawtest::reset -result {0 1 {Drawn at scale 5, the largest for this pattern. Scale 6 needs a cell of 510 x 978 px, and the limit is 854 px.} 1 6}

test draw-2.4 {the picture of a symbol is never cut} -body {
    set bad {}
    set fill [engine::hex DEPDW day]
    set all [engine::list symbol]
    for {set i 0} {$i < [llength $all]} {incr i 9} {
        set id [dict get [lindex $all $i] id]
        foreach rotation {0 45} {
            drawtest::draw symbol $id [list box 64 scale 3 rotation $rotation extent 1]
            set w [image width $drawtest::scratch]
            set h [image height $drawtest::scratch]
            set b [drawtest::drawn $drawtest::scratch $fill]
            if {$b eq ""} {lappend bad "$id: empty"; continue}
            lassign $b x0 y0 x1 y1
            if {$x0 < 1 || $y0 < 1 || $x1 > $w - 2 || $y1 > $h - 2} {lappend bad "$id $rotation: $b of $w x $h"}
        }
    }
    set bad
} -result {}

test draw-2.6 {the dotted line is at the edge of the picture at each pixel ratio} -body {
    set bad {}
    foreach {tab kind id} {patterns pattern AIRARE02 symbols symbol BOYCAN11} {
        drawtest::item $tab $id
        foreach ratio {1 2 3} {
            symbology::drawing::set $kind ratio $ratio
            symbology::drawing::set $kind box 200
            drawtest::settle
            set c $symbology::drawing::frame.view.main.well.c
            lassign [$c coords outline] x0 y0 x1 y1
            set size [list [expr {round($x1 - $x0 - 1)}] [expr {round($y1 - $y0 - 1)}]]
            set img [$c itemcget picture -image]
            if {$size ne [list [image width $img] [image height $img]]} {lappend bad $id $ratio $size}
        }
    }
    set bad
} -cleanup {drawtest::reset} -result {}

test draw-2.7 {the marks of the pivot are around the symbol, and point at the pivot} -body {
    set bad {}
    foreach id {BOYCAN11 ACHARE02 AIRARE02P TOPMAR04} {
        drawtest::item symbols $id
        foreach {scale rotation} {1 0 3 0 2 30} {
            symbology::drawing::set symbol scale $scale
            symbology::drawing::set symbol rotation $rotation
            drawtest::settle
            set c $symbology::drawing::frame.view.main.well.c
            lassign [$c coords picture] px py
            lassign [symbology::params extent [dict get [symbology::drawing::shown] params] [engine::item symbol $id]] x0 y0 x1 y1
            lassign [$c coords dot] a b
            set x [expr {$a + 1.5 - $px}]
            set y [expr {$b + 1.5 - $py}]
            foreach i {0 1 2 3} side {x x y y} {
                lassign [lmap v [$c coords arm$i] o [list $px $py $px $py] {expr {$v - $o}}] ax ay bx by
                # On the axis of the pivot, and outside of the drawing.
                set on [expr {$side eq "x" ? abs($ay - $y) < 0.01 && $ay == $by : abs($ax - $x) < 0.01 && $ax == $bx}]
                set out [expr {max($ax, $bx) <= $x0 - 4 || min($ax, $bx) >= $x1 + 4 || max($ay, $by) <= $y0 - 4 || min($ay, $by) >= $y1 + 4}]
                if {!$on || !$out} {lappend bad $id $scale $rotation $i $on $out}
            }
        }
    }
    set bad
} -cleanup {drawtest::reset} -result {}

test draw-2.8 {the marks of the anchor point can scroll into view for a large symbol} -body {
    set out {}
    foreach {id scale rotation} {DIAMOND1P 4 0 ACHRES51 8 45} {
        drawtest::item symbols $id
        symbology::drawing::set symbol scale $scale
        symbology::drawing::set symbol rotation $rotation
        drawtest::settle
        set c $symbology::drawing::frame.view.main.well.c
        lassign [$c cget -scrollregion] x0 y0 x1 y1
        set in 1
        foreach i {0 1 2 3} {
            foreach {x y} [$c coords halo$i] {
                if {$x < $x0 || $x > $x1 || $y < $y0 || $y > $y1} {set in 0}
            }
        }
        lappend out $in
    }
    set out
} -cleanup {drawtest::reset} -result {1 1}

test draw-2.5 {an unknown item gives a message in the well} -body {
    symbology::shell::tab symbols
    symbology::state::set item NOPE99
    drawtest::settle
    list [dict get [symbology::drawing::shown] ok] \
        [$paths::drawingwell itemcget message -text] \
        [llength [$paths::drawingwell find withtag picture]]
} -cleanup {
    symbology::state::set item BOYCAN11
    drawtest::reset
} -result {0 {No symbol NOPE99.} 0}

# ---- the box of a line -------------------------------------------------------------

# Most line styles have gaps, so the length is measured on SCLBDY51: a solid
# line with no symbols. Its pen and the ends of the line add 4 px.
test draw-3.1 {a line of 300 px is 300 px long at each angle} -body {
    set out {}
    set fill [engine::hex DEPDW day]
    foreach angle {0 30 45 90 135 270} {
        drawtest::draw linestyle SCLBDY51 [list angle $angle length 300 scale 1]
        lassign [drawtest::drawn $drawtest::scratch $fill] x0 y0 x1 y1
        set rad [expr {$angle * acos(-1) / 180}]
        set w [expr {abs(cos($rad)) * 300 + 4}]
        set h [expr {abs(sin($rad)) * 300 + 4}]
        if {abs($x1 - $x0 + 1 - $w) > 1.5 || abs($y1 - $y0 + 1 - $h) > 1.5} {
            lappend out "$angle: [expr {$x1 - $x0 + 1}] x [expr {$y1 - $y0 + 1}]"
        }
    }
    set out
} -result {}

test draw-3.2 {no line style is cut at scale 6} -body {
    set bad {}
    set fill [engine::hex DEPDW day]
    foreach item [engine::list linestyle] {
        set id [dict get $item id]
        # At 130 px, the last arrow of RCRTCL11 goes the furthest past the end.
        foreach {angle curve length} {0 0 300 0 0 130 45 0 300 90 0.5 300} {
            drawtest::draw linestyle $id [list angle $angle curve $curve scale 6 length $length]
            set w [image width $drawtest::scratch]
            set h [image height $drawtest::scratch]
            set b [drawtest::drawn $drawtest::scratch $fill]
            if {$b eq ""} {
                # A style with a long period has no symbol on a line of 130 px.
                if {$length == 300} {lappend bad "$id $angle $length: empty"}
                continue
            }
            lassign $b x0 y0 x1 y1
            if {$x0 < 1 || $y0 < 1 || $x1 > $w - 2 || $y1 > $h - 2} {lappend bad "$id $angle $length: $b of $w x $h"}
        }
    }
    set bad
} -result {}

test draw-3.3 {a picture larger than the well scrolls with the arrow keys} -body {
    drawtest::item lines ACHARE51
    set out [$paths::drawingwell cget -takefocus]
    symbology::drawing::set linestyle length 600
    symbology::drawing::set linestyle scale 6
    drawtest::settle
    lappend out [$paths::drawingwell cget -takefocus]
    set x [lindex [$paths::drawingwell xview] 0]
    drawtest::key $paths::drawingwell Right
    lappend out [expr {[lindex [$paths::drawingwell xview] 0] > $x}]
} -cleanup drawtest::reset -result {0 1 1}

# ---- the ground --------------------------------------------------------------------

testConstraint ground [expr {[dict get [app::config] ground] ne ""}]

test draw-4.1 {the default ground of each item is the ground of ground.json} -constraints ground -body {
    set want {}
    foreach e [dict get [app::json decode [app::read [dict get [app::config] ground]]] items] {
        dict set want [dict get $e kind],[dict get $e id] [dict get $e ground]
    }
    set bad {}
    foreach kind {symbol pattern linestyle} {
        set count($kind) 0
        foreach item [engine::list $kind] {
            set id [dict get $item id]
            set d [symbology::picture::usual $kind $id]
            if {[dict exists $want $kind,$id]} {
                incr count($kind)
                if {[dict get $d token] ne [dict get $want $kind,$id]} {lappend bad "$kind $id"}
            } elseif {[dict get $d token] ne "DEPDW" || [dict get $d text] ne "Usual: deep water (no data)"} {
                lappend bad "$kind $id: no entry"
            }
        }
    }
    list $bad $count(symbol) $count(pattern) $count(linestyle)
} -result {{} 607 24 57}

test draw-4.2 {the picture has the default ground, for each kind} -constraints ground -body {
    set out {}
    foreach {tab kind id} {symbols symbol ACHRES71 lines linestyle ACHARE51 patterns pattern VEGATN03} {
        drawtest::item $tab $id
        set token [dict get [symbology::picture::usual $kind $id] token]
        set photo [$paths::drawingwell itemcget picture -image]
        lassign [$photo get 0 0] r g b
        lappend out $token [expr {[format #%02x%02x%02x $r $g $b] eq [engine::hex $token day]}]
    }
    set out
} -cleanup drawtest::reset -result {DEPMS 1 DEPMS 1 LANDA 1}

test draw-4.3 {the Grounds page has Usual and the six grounds, and a large picture} -constraints ground -body {
    drawtest::item symbols ACHRES71
    drawtest::page grounds
    list [$paths::groundusual cget -text] \
        [lmap w [winfo children $paths::groundtiles] {dict get [ztk::accessible $w] -name}] \
        [dict get [symbology::groundpage::shown] ground] \
        [llength [$paths::groundwell find withtag picture]]
} -cleanup drawtest::reset -result {{Usual: medium shallow water, from all NOAA charts} {{Land (LANDA)} {Intertidal (DEPIT)} {Very shallow water (DEPVS)} {Medium shallow water (DEPMS)} {Medium deep water (DEPMD)} {Deep water (DEPDW)}} DEPMS 1}

test draw-4.9 {a symbol is in the middle of its small ground tile, and a pattern fills it} -constraints ground -body {
    set out {}
    foreach {tab id} {symbols BOYCAN11 patterns DRGARE01} {
        drawtest::item $tab $id
        drawtest::page grounds
        set tile [lindex [winfo children $paths::groundtiles] 0]
        set img [lindex [concat [$tile cget -image] [lmap c [winfo children $tile] {if {[catch {$c cget -image} i] || $i eq ""} continue; set i}]] 0]
        set r [$img cget -density]
        set w [expr {[image width $img] * $r}]
        set h [expr {[image height $img] * $r}]
        lassign [drawtest::drawn $img [engine::hex LANDA day]] x0 y0 x1 y1
        if {$tab eq "symbols"} {
            lappend out [expr {abs(($x0 + $x1) / 2.0 - $w / 2.0) < 0.1 * $w && abs(($y0 + $y1) / 2.0 - $h / 2.0) < 0.1 * $h}]
        } else {
            lappend out [expr {$x1 - $x0 > 0.8 * $w && $y1 - $y0 > 0.7 * $h}]
        }
    }
    set out
} -cleanup drawtest::reset -result {1 1}

test draw-4.4 {each tile has its ground, and the item is on it} -body {
    set bad {}
    foreach {tab id} {symbols BOYCAN11 lines ACHARE51 patterns DIAMOND1} {
        drawtest::item $tab $id
        drawtest::page grounds
        foreach w [winfo children $paths::groundtiles] {
            set token [$w cget -value]
            set fill [engine::hex $token day]
            set img [$w cget -image]
            lassign [$img get 0 0] r g b
            if {[format #%02x%02x%02x $r $g $b] ne $fill} {lappend bad "$id $token fill"}
            if {[drawtest::drawn $img $fill] eq ""} {lappend bad "$id $token empty"}
        }
    }
    set bad
} -cleanup drawtest::reset -result {}

test draw-4.5 {the arrow keys move the choice, and both pages follow} -body {
    drawtest::item symbols BOYCAN11
    drawtest::page grounds
    set out {}
    drawtest::key $paths::groundusual Right
    lappend out [symbology::state::get ground] [winfo name [focus]] \
        [dict get [symbology::groundpage::shown] ground]
    drawtest::key [focus] Left
    drawtest::key [focus] Left
    lappend out [symbology::state::get ground]
    drawtest::page drawing
    lappend out [dict get [symbology::drawing::shown] ground] [$paths::controls.ground.pick get]
} -cleanup drawtest::reset -result {LANDA gLANDA LANDA DEPDW DEPDW {Deep water (DEPDW)}}

test draw-4.6 {F4 and Shift+F4 move the ground} -body {
    drawtest::item symbols BOYCAN11
    set out {}
    drawtest::key $paths::pages F4
    lappend out [symbology::state::get ground]
    drawtest::key $paths::pages F4 1
    lappend out [symbology::state::get ground]
    drawtest::key $paths::pages F4 1
    lappend out [symbology::state::get ground]
} -cleanup drawtest::reset -result {LANDA usual DEPDW}

test draw-4.7 {the choice stays for the next item, the next tab, and the next start} -body {
    drawtest::item symbols BOYCAN11
    symbology::picture::pick DEPIT
    drawtest::item symbols LIGHTS11
    set out [dict get [symbology::drawing::shown] ground]
    drawtest::item patterns VEGATN03
    lappend out [dict get [symbology::drawing::shown] ground]
    lassign [app::test::run $fixtures/ground-start.tcl] code text
    regexp {ground=(\S*)} $text -> start
    lappend out $start
    symbology::picture::pick usual
    lassign [app::test::run $fixtures/ground-start.tcl] code text
    regexp {ground=(\S*)} $text -> start
    lappend out $start [dict get [symbology::picture::ground pattern VEGATN03] usual]
} -cleanup drawtest::reset -result {DEPIT DEPIT DEPIT usual 1}

test draw-4.8 {a ground in the link wins over the saved choice} -body {
    symbology::picture::pick DEPIT
    lassign [app::test::run $fixtures/ground-start.tcl --route "#symbols/BOYCAN11?ground=LANDA"] code text
    regexp {ground=(\S*)} $text -> start
    set start
} -cleanup drawtest::reset -result LANDA

# ---- the colours -------------------------------------------------------------------

test draw-5.1 {the light and the dark theme show the same S-52 picture} -body {
    drawtest::item symbols BOYCAN11
    set out {}
    foreach palette {day dusk night} {
        symbology::state::set palette $palette
        set seen {}
        foreach scheme {light dark} {
            symbology::shell::scheme $scheme
            drawtest::settle
            lappend seen [list [drawtest::bytes] [$paths::drawingwell cget -background]]
        }
        set token [dict get [symbology::drawing::shown] ground]
        lappend out [expr {[lindex $seen 0] eq [lindex $seen 1]}] \
            [expr {[lindex $seen 0 1] eq [engine::hex $token $palette]}]
    }
    set out
} -cleanup {
    symbology::shell::scheme light
    drawtest::reset
} -result {1 1 1 1 1 1}

test draw-5.2 {the frame of the well has a contrast of 3 or more to the page} -body {
    set out {}
    foreach scheme {light dark} {
        set c [symbology::theme colors $scheme]
        lappend out [expr {[symbology::theme contrast [dict get $c --muted] [dict get $c --surface]] >= 3}]
    }
    set out
} -result {1 1}

test draw-5.3 {the night and dusk pictures have a line that says why they are dark} -body {
    drawtest::item symbols BOYCAN11
    set out [string match "*by S-52 design*" [$paths::drawingfacts cget -text]]
    symbology::state::set palette night
    drawtest::settle
    lappend out [string match "*The night colours are dark by S-52 design." [$paths::drawingfacts cget -text]]
} -cleanup drawtest::reset -result {0 1}

# ---- the layout --------------------------------------------------------------------

test draw-6.1 {the controls are below the well, and on its right in a wide detail} -body {
    drawtest::item symbols BOYCAN11
    set below [expr {[winfo rooty $paths::controls] > [winfo rooty $paths::drawingwell]
        + [winfo height $paths::drawingwell] - 2}]
    symbology::shell::Wide
    drawtest::settle
    list $below [expr {[winfo rootx $paths::controls] > [winfo rootx $paths::drawingwell]
        + [winfo width $paths::drawingwell] - 2}] [winfo width $paths::controls]
} -cleanup {
    symbology::shell::Wide
    drawtest::reset
} -result {1 1 320}

test draw-6.2 {with no item, each page shows the line of the shell} -body {
    symbology::shell::tab symbols
    set old [symbology::state::get item]
    symbology::state::set item {}
    set out {}
    foreach page {drawing grounds} {
        drawtest::page $page
        set none [paths::page $page].view.none.note
        lappend out [winfo ismapped $none] \
            [expr {[$none cget -text] ne "" && [$none cget -text] eq [[paths::page $page].empty.note cget -text]}] \
            [winfo ismapped [paths::page $page].view.main]
    }
    symbology::state::set item $old
    set out
} -cleanup drawtest::reset -result {1 1 0 1 1 0}

# The controls, and the parts of their rows, that go past an edge of the
# view. "gone" is a part that does not show.
proc drawtest::past {} {
    set view $paths::drawing
    set left [winfo rootx $view]
    set right [expr {$left + [winfo width $view]}]
    set out {}
    set all [list $paths::controls]
    foreach row [winfo children $paths::controls] {
        lappend all {*}[winfo children $row]
    }
    foreach w $all {
        set x [winfo rootx $w]
        if {![winfo ismapped $w]} {
            lappend out [list gone $w]
        } elseif {$x < $left || $x + [winfo width $w] > $right} {
            lappend out [list $w $x [expr {$x + [winfo width $w]}] $left $right]
        }
    }
    return $out
}

# The page opens in the pane first, so its texts have one long line there.
# The capped pattern has a long note also.
test draw-6.3 {in a wide detail, each control and each number box is in the view} -body {
    set out {}
    foreach width {1280 1100} {
        wm geometry . ${width}x800
        foreach {tab id kind changes} {
            symbols BOYCAN11 symbol {}
            lines ACHARE51 linestyle {}
            patterns DIAMOND1 pattern {}
            patterns DIAMOND1 pattern {scale 6 ratio 4}
        } {
            drawtest::item $tab $id
            foreach {name v} $changes {symbology::drawing::set $kind $name $v}
            drawtest::settle
            symbology::shell::Wide
            drawtest::settle
            set right [expr {[winfo rootx $paths::controls] >= [winfo rootx $paths::drawingwell]
                + [winfo width $paths::drawingwell]}]
            set boxes [llength [lsearch -all [lmap row [winfo children $paths::controls] {
                winfo exists $row.box}] 1]]
            set past [drawtest::past]
            if {!$right || $boxes == 0 || $past ne ""} {
                lappend out [list $width $id $changes right $right boxes $boxes past $past]
            }
            symbology::shell::Wide
            drawtest::settle
        }
        symbology::drawing::reset pattern
    }
    set out
} -cleanup drawtest::reset -result {}

test draw-6.4 {in a wide detail of a low window, the page scrolls and cuts no text} -body {
    wm geometry . 1100x480
    drawtest::item patterns DIAMOND1
    symbology::drawing::set pattern scale 6
    symbology::drawing::set pattern ratio 4
    symbology::shell::Wide
    drawtest::settle
    set main $paths::drawing.main
    set bottom [expr {[winfo rooty $main] + [winfo height $main]}]
    list [winfo ismapped $paths::drawingnote] \
        [expr {[winfo rooty $paths::drawingfacts] + [winfo height $paths::drawingfacts] <= $bottom}]
} -cleanup {
    symbology::shell::Wide
    drawtest::reset
} -result {1 1}

test draw-7.1 {no background error} -body {
    update
    set symbology::errors
} -result {}

# No selected item, as at the start, for the next test file.
unset -nocomplain bad bottom boxes changes count d fill hints id img item kind main name out \
    past right seen tab text v want width
foreach tab {lines patterns symbols} {
    symbology::shell::tab $tab
    symbology::state::set item {}
}
update
image delete $drawtest::scratch
