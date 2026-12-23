# The tests of app/route.tcl.

set ::unit::ids {
    symbol {BOYCAN11 BOYCON01 LIGHTS11}
    linestyle {ACHARE51 COLREG01}
    pattern {DIAMOND1}
    colour {DEPDW DEPVS}
}

test route-full {
    set d [symbology::route parse {#symbols/BOYCAN11?palette=night&ground=DEPIT&page=charts&case=2}]
    equal [dict get $d tab] symbols
    equal [dict get $d item] BOYCAN11
    equal [dict get $d palette] night
    equal [dict get $d ground] DEPIT
    equal [dict get $d page] charts
    equal [dict get $d case] 2
    equal [dict get $d note] {}
}

test route-keys {
    equal [dict keys [symbology::route parse #lab]] {tab item palette ground page case preset lon lat zoom note}
}

test route-lab {
    set d [symbology::route parse {#lab/LIGHTS?preset=sector%20light}]
    equal [dict get $d tab] lab
    equal [dict get $d item] LIGHTS
    equal [dict get $d preset] {sector light}
}

test route-inspector {
    set d [symbology::route parse {#inspector/US5NY1CM@-73.98,40.70,15}]
    equal [dict get $d tab] inspector
    equal [dict get $d item] US5NY1CM
    equal [dict get $d lon] -73.98
    equal [dict get $d lat] 40.70
    equal [dict get $d zoom] 15
}

test route-inspector-bad-place {
    set d [symbology::route parse {#inspector/US5NY1CM@abc,40}]
    equal [dict get $d item] US5NY1CM
    equal [dict get $d lon] {}
    check {[string match "The link has a bad place: *" [dict get $d note]]}
}

test route-inspector-place-no-chart {
    set d [symbology::route parse {#inspector/@-73,40,15}]
    equal [dict get $d item] {}
    equal [dict get $d lon] -73
    equal [dict get $d lat] 40
    equal [dict get $d zoom] 15
    equal [symbology::route of $d] {#inspector/@-73,40,15}
    equal [symbology::route of {tab inspector lon -73 lat 40}] {#inspector/@-73,40}
    equal [symbology::route of {tab symbols item X lon -73 lat 40}] {#symbols/X}
}

test route-empty {
    set d [symbology::route parse {}]
    equal [dict get $d tab] symbols
    equal [dict get $d item] {}
    equal [dict get $d note] {}
}

test route-bad-percent {
    set d [symbology::route parse {#symbols/%E0%A4%A}]
    equal [dict get $d tab] symbols
    equal [dict get $d item] {}
    check {[string match "The link has a bad part: *" [dict get $d note]]}
}

test route-bad-utf8 {
    set d [symbology::route parse {#symbols/%E0%A4}]
    equal [dict get $d item] {}
    check {[string match "The link has a bad part: *" [dict get $d note]]}
}

test route-good-utf8 {
    set d [symbology::route parse {#lab/LIGHTS?preset=%C3%A9t%C3%A9}]
    equal [dict get $d preset] été
}

test route-ids-case {
    set d [symbology::route parse #symbols/boycan11 $::unit::ids]
    equal [dict get $d item] BOYCAN11
    equal [dict get $d note] {}
    set d [symbology::route parse #lines/colreg01 $::unit::ids]
    equal [dict get $d item] COLREG01
    set d [symbology::route parse #colours/depdw $::unit::ids]
    equal [dict get $d item] DEPDW
}

test route-ids-tab-names {
    set d [symbology::route parse #patterns/diamond1 {patterns DIAMOND1}]
    equal [dict get $d item] DIAMOND1
}

test route-ids-unknown {
    set d [symbology::route parse #symbols/NOPE $::unit::ids]
    equal [dict get $d item] {}
    equal [dict get $d note] {No symbol NOPE}
    check {[string match "No symbol NOPE*" [dict get $d note]]}
    set d [symbology::route parse #lines/NOPE $::unit::ids]
    equal [dict get $d note] {No line style NOPE}
}

test route-no-ids-keeps-item {
    equal [dict get [symbology::route parse #symbols/nope] item] nope
}

test route-unknown-tab {
    set d [symbology::route parse #features/LIGHTS]
    equal [dict get $d tab] symbols
    equal [dict get $d item] {}
    equal [dict get $d note] {No tab features}
}

test route-colors-alias {
    equal [dict get [symbology::route parse #COLORS/DEPDW] tab] colours
}

test route-bad-query {
    set d [symbology::route parse {#symbols/BOYCAN11?palette=pink&case=0&foo=1&page=charts}]
    equal [dict get $d item] BOYCAN11
    equal [dict get $d palette] {}
    equal [dict get $d case] {}
    equal [dict get $d page] charts
    check {[string match "*palette=pink*" [dict get $d note]]}
    check {[string match "*case=0*" [dict get $d note]]}
    check {[string match "*foo=1*" [dict get $d note]]}
}

test route-default-values {
    set d [symbology::route parse {#symbols/X?palette=day&ground=usual}]
    equal [dict get $d palette] {}
    equal [dict get $d ground] {}
    equal [symbology::route of $d] #symbols/X
}

test route-query-case {
    set d [symbology::route parse {#symbols/X?palette=NIGHT&ground=depit&page=Data}]
    equal [dict get $d palette] night
    equal [dict get $d ground] DEPIT
    equal [dict get $d page] data
}

test route-of-forms {
    equal [symbology::route of {tab symbols item BOYCAN11 palette night ground DEPIT page charts case 2}] \
        {#symbols/BOYCAN11?palette=night&ground=DEPIT&page=charts&case=2}
    equal [symbology::route of {tab lab item LIGHTS preset NAME}] {#lab/LIGHTS?preset=NAME}
    equal [symbology::route of {tab inspector item US5NY1CM lon -73.98 lat 40.70 zoom 15}] \
        {#inspector/US5NY1CM@-73.98,40.70,15}
    equal [symbology::route of {tab colours}] #colours
    equal [symbology::route of {tab nope item X}] #symbols/X
}

test route-of-encodes {
    equal [symbology::route of {tab lab item LIGHTS preset {a&b c}}] {#lab/LIGHTS?preset=a%26b%20c}
}

test route-of-state {
    symbology::state::set item BOYCAN11
    symbology::state::set palette night
    symbology::state::set case {chart US5NY1CM index 1 marker 1 zoom 0}
    equal [symbology::route of [symbology::state]] {#symbols/BOYCAN11?palette=night&case=2}
    symbology::state::set case {chart US5NY1CM index 0 marker 1 zoom 0}
    equal [symbology::route of [symbology::state]] {#symbols/BOYCAN11?palette=night}
}

test route-round-trips {
    set texts {
        #symbols
        #symbols/BOYCAN11
        #symbols/BOYCAN11?palette=night
        #symbols/BOYCAN11?palette=dusk&ground=DEPIT
        {#symbols/BOYCAN11?palette=night&ground=DEPIT&page=charts&case=2}
        #symbols/boycan11?PAGE=data
        #lines/ACHARE51?page=grounds
        #lines/COLREG01?ground=LANDA&case=5
        #patterns/DIAMOND1?ground=DEPDW
        #patterns?palette=night
        #colours/DEPDW
        #colours?palette=dusk
        #lab
        #lab/LIGHTS
        #lab/LIGHTS?preset=NAME
        {#lab/LIGHTS?preset=sector%20light}
        #lab/BOYLAT?preset=%C3%A9t%C3%A9&palette=night
        #inspector
        #inspector/US5NY1CM
        #inspector/US5NY1CM@-73.98,40.70,15
        #inspector/US5NY1CM@-73.98,40.70
        #inspector/US5NY1CM@-73.98,40.70,15.5?palette=night
        #inspector/@-73,40,15
        #inspector/@-73,40?palette=night
        {#symbols/A%20B}
        #symbols/X?case=12
        #symbols/%E0%A4%A
        #nope/X
    }
    set n 0
    foreach x $texts {
        set a [symbology::route parse $x]
        dict set a note {}
        set b [symbology::route parse [symbology::route of $a]]
        equal $b $a "round trip of $x"
        incr n
    }
    check {$n >= 20}
}

test route-round-trips-ids {
    foreach x {#symbols/boycan11 #lines/achare51?case=3 #colours/depvs?palette=night} {
        set a [symbology::route parse $x $::unit::ids]
        set b [symbology::route parse [symbology::route of $a] $::unit::ids]
        equal $b $a "round trip of $x"
    }
}

test route-fuzz {
    expr {srand(57)}
    set alphabet [split {#/?&=%@,.-_ abcXYZ019EA4} {}]
    lappend alphabet é 中 \n \{ \} \[ \] \\ \" \$ ;
    set heads {# #symbols/ #lab/ #inspector/ #colours/ {}}
    set n 0
    for {set i 0} {$i < 500} {incr i} {
        set t [lindex $heads [expr {int(rand() * [llength $heads])}]]
        set len [expr {int(rand() * 24)}]
        for {set j 0} {$j < $len} {incr j} {
            append t [lindex $alphabet [expr {int(rand() * [llength $alphabet])}]]
        }
        if {[catch {symbology::route parse $t $::unit::ids} d]} {
            unit::Failure "parse raised an error on \"$t\": $d"
        }
        if {[catch {symbology::route of $d} out]} {
            unit::Failure "of raised an error on \"$t\": $out"
        }
        check {[dict get $d tab] in {symbols lines patterns colours lab inspector}}
        incr n
    }
    equal $n 500
}

test route-utf-8 {
    foreach text {{My chart} {Île d'Yeu 10%} {海図.000} a} {
        set d [symbology::route parse [symbology::route of [dict create tab inspector item $text]]]
        equal [dict get $d item] $text
        equal [dict get $d note] {}
    }
    equal [symbology::route::Encode é€] %C3%A9%E2%82%AC
    # A part of a character, a byte that starts none, and a long form.
    foreach bad {%C3 %80 %C3%41 %C0%80 %E2%82} {
        check {[dict get [symbology::route parse #inspector/$bad] note] ne ""} $bad
    }
}

test route-inspector-view-of-the-state {
    # The state has the view in one key. Another tab leaves it out.
    equal [symbology::route of {tab inspector item US5CA60M place {-117.6965 33.4575 15}}] {#inspector/US5CA60M@-117.6965,33.4575,15}
    equal [symbology::route of {tab inspector item US5CA60M place {}}] {#inspector/US5CA60M}
    equal [symbology::route of {tab symbols item BOYCAN11 place {-117.6965 33.4575 15}}] {#symbols/BOYCAN11}
}
