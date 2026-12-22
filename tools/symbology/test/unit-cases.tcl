# The unit tests of cases.tcl.

namespace eval cases-fixture {
    proc one {chart {variant base}} {
        dict create chart $chart archive $chart.pmtiles lon -71.860947 lat 19.683466 \
            zoom 16 variant $variant source "Source: NOAA ENC $chart"
    }
    variable index [list \
        [dict create kind symbol id BCNGEN01 cases [list [one US5A] [one US5B simplified]]] \
        [dict create kind symbol id BCNGEN60 cases [list [one US5A]]] \
        [dict create kind symbol id BCNGENX cases [list [one US5A]]] \
        [dict create kind symbol id EMACHAR1 in ACHARE51 cases [list [one US5A]]] \
        [dict create kind symbol id AIRARE02P in AIRARE02 cases [list [one US5A]]] \
        [dict create kind linestyle id ACHARE51 cases [list [one US5A]]] \
        [dict create kind pattern id AIRARE02 cases [list [one US5A]]]]
    variable manifest [dict create \
        charts [list [dict create name US5A scale 12000]] \
        uncovered [list \
            [dict create kind s id BCNGEN57 reason variant] \
            [dict create kind s id AISPHY05 reason absent] \
            [dict create kind l id CHCRID01 reason display-drawn] \
            [dict create kind p id CHKSYM01 reason absent]]]
    symbology::cases read $index $manifest
}

test cases-look-cases {
    set d [symbology::cases look symbol BCNGEN01]
    equal [dict get $d state] cases
    equal [llength [dict get $d cases]] 2
    check {![dict exists $d in]}
}

test cases-look-container {
    equal [dict get [symbology::cases look symbol EMACHAR1] in] {linestyle ACHARE51}
    equal [dict get [symbology::cases look symbol AIRARE02P] in] {pattern AIRARE02}
}

test cases-look-reasons {
    equal [symbology::cases look symbol BCNGEN57] {state variant near {BCNGEN60 BCNGEN01}}
    equal [symbology::cases look symbol AISPHY05] {state absent}
    equal [symbology::cases look linestyle CHCRID01] {state display}
    equal [symbology::cases look pattern CHKSYM01] {state absent}
    equal [symbology::cases look symbol NOSUCH01] {state unknown}
}

test cases-look-kind {
    # The ID of a line style is not a symbol.
    equal [symbology::cases look symbol ACHARE51] {state unknown}
}

test cases-read-nothing {
    symbology::cases read {} {}
    equal [symbology::cases look symbol BCNGEN01] {state unknown}
    equal [symbology::cases chart US5A] {}
    symbology::cases read ${cases-fixture::index} ${cases-fixture::manifest}
}

test cases-chart {
    equal [dict get [symbology::cases chart US5A] scale] 12000
    equal [symbology::cases chart US5NONE] {}
}

test cases-scale {
    equal [symbology::cases scale 12000] 1:12,000
    equal [symbology::cases scale 2160000] 1:2,160,000
    equal [symbology::cases scale 500] 1:500
    equal [symbology::cases scale 0] {}
    equal [symbology::cases scale {}] {}
}

test cases-place {
    equal [symbology::cases place -71.860947 19.683466] "19°41.008'N 071°51.657'W"
    equal [symbology::cases place 167.708328 -8.7675] "08°46.050'S 167°42.500'E"
    equal [symbology::cases place 0 0] "00°00.000'N 000°00.000'E"
    equal [symbology::cases place 9.99999999 1] "01°00.000'N 010°00.000'E" "no 60 minutes"
}

test cases-settings {
    set d [symbology::cases settings BOYCAN11 base night]
    equal [dict get $d scheme] night
    equal [dict get $d display_other] 1
    check {![dict exists $d simplified_points]}
    check {![dict exists $d data_quality]}
    check {![dict exists $d safety_contour]}
    equal [dict get [symbology::cases settings SOUNDG15 base day] safety_depth] 30
    equal [dict get [symbology::cases settings DANGER02 base day] safety_contour] 30
    equal [dict get [symbology::cases settings BOYCAN60 simplified day] simplified_points] 1
    equal [dict get [symbology::cases settings ACHRES71 plain day] boundary_style] plain
    equal [dict get [symbology::cases settings INFORM01 base day] show_inform_callouts] 1
    equal [dict get [symbology::cases settings DQUALA11 base day] data_quality] 1
}

test cases-settings-mariner {
    # The mariner settings win over the usual ones, and the case wins over
    # the mariner settings.
    set d [symbology::cases settings BOYCAN60 simplified dusk {safety_contour 5 simplified_points 0 scheme day}]
    equal [dict get $d safety_contour] 5
    equal [dict get $d simplified_points] 1
    equal [dict get $d scheme] dusk
}

proc cases-fixture::near {got want {text {}}} {
    foreach g $got w $want {
        check {abs($g - $w) < 1e-9} "$text got $got, want $want"
    }
}

test cases-view {
    # The picture never goes past the tiles of the case.
    set d [symbology::cases view 900 900 0 1]
    equal [dict get $d size] {512 384}
    equal [dict get $d pixels] {512 384}
    cases-fixture::near [list [dict get $d levels] [dict get $d scale]] {1 1}
    set d [symbology::cases view 901 601 1 1]
    equal [dict get $d size] {902 602}
    cases-fixture::near [list [dict get $d levels] [dict get $d scale]] {2 2}
    equal [dict get [symbology::cases view 3000 3000 2 1] size] {2048 1536}
    equal [dict get [symbology::cases view 0 0 0 1] size] {2 2}
}

test cases-view-density {
    set d [symbology::cases view 900 600 1 2]
    equal [list [dict get $d size] [dict get $d pixels] [dict get $d density]] {{900 600} {1800 1200} 2}
    cases-fixture::near [list [dict get $d levels] [dict get $d scale]] {3 4}
    # A screen of 1.5 gets a picture of 2.
    equal [dict get [symbology::cases view 900 600 0 1.5] density] 2
}

test cases-view-limit {
    # The picture has 3 px in place of 4, so the page enlarges it.
    set d [symbology::cases view 900 600 2 1 3]
    equal [list [dict get $d size] [dict get $d pixels] [dict get $d density]] {{900 600} {676 450} 1}
    # The engine enlarges the symbols by 2^(levels - round(levels)).
    set l [dict get $d levels]
    cases-fixture::near [expr {pow(2, $l - 1)}] 3
    cases-fixture::near [expr {[dict get $d scale] * pow(2, $l - round($l))}] 3
    # Below the limit, the picture is the full one.
    equal [dict get [symbology::cases view 900 600 1 1 3] pixels] {900 600}
}

test cases-center {
    set c [cases-fixture::one US5A]
    set place {-71.860947 19.683466}
    # The view of most cases has the place in its middle.
    equal [symbology::cases center $c {512 384} 0] [list at $place offset {0 0}]
    # A view that is 100 px to the east and 50 px to the north of the place.
    lassign [symbology::cases::World {*}$place 16] x y
    dict set c view [symbology::cases::Unworld [expr {$x + 100}] [expr {$y - 50}] 16]
    # The whole view shows, so the place is beside the middle.
    set d [symbology::cases center $c {512 384} 0]
    cases-fixture::near [dict get $d offset] {-100 50}
    cases-fixture::near [dict get $d at] [dict get $c view]
    # At 4 times, the same view is 4 times as large.
    cases-fixture::near [dict get [symbology::cases center $c {2048 1536} 2] offset] {-400 200}
    # A well with 80 px and 60 px of room for the 100 px and the 50 px.
    cases-fixture::near [dict get [symbology::cases center $c {704 528} 1] offset] {-40 0}
    # A small part of the view has the place in its middle.
    set d [symbology::cases center $c {600 400} 2]
    cases-fixture::near [dict get $d offset] {0 0}
    cases-fixture::near [dict get $d at] $place
}
