# The checks of the Real charts page. The first part gives the page a small
# index of its own and a stand-in for the pictures, so it needs no chart
# data. The last part reads the real cases of --cases.

namespace eval casetest {
    # The arguments of each engine::chartpng, and the open and closed
    # archives.
    variable calls {}
    variable opened {}
    variable closed {}
}

proc casetest::one {chart lon {variant base}} {
    dict create chart $chart archive $chart.pmtiles lon $lon lat 38.5 zoom 16 \
        variant $variant source "Source: NOAA ENC $chart"
}

# The page with the index of the tests. "real" gives the engine back.
proc casetest::fake {} {
    variable calls {}
    variable opened {}
    variable closed {}
    foreach p {chartopen chartpng chartclose} {
        if {[info commands ::engine::real_$p] eq ""} {rename ::engine::$p ::engine::real_$p}
    }
    if {[info commands ::app::real_read] eq ""} {rename ::app::read ::app::real_read}
    namespace eval ::app {proc read {rel} {return $rel}}
    proc ::engine::chartopen {name} {lappend casetest::opened $name; return $name}
    proc ::engine::chartclose {name} {lappend casetest::closed $name}
    proc ::engine::chartpng {chart at zoom size settings} {
        lappend casetest::calls [dict create chart $chart at $at zoom $zoom size $size settings $settings]
        if {$chart eq "US5BAD.pmtiles"} {error "no archive"}
        lassign $size w h
        set img [image create photo -width $w -height $h]
        $img put #c9edfc -to 0 0 $w $h
        set png [$img data -format png]
        image delete $img
        return $png
    }
    set five {}
    foreach n {A B C D E} lon {-76.1 -76.2 -76.3 -76.4 -76.5} {lappend five [one US5$n $lon]}
    set index [list \
        [dict create kind symbol id BOYCAN11 cases $five] \
        [dict create kind symbol id BOYCAN60 cases [list [one US5F -70 simplified] [one US5G -71]]] \
        [dict create kind symbol id BCNCAR02 cases [list [one US5H -72]]] \
        [dict create kind symbol id ACHARE02 cases [list [one US5BAD -73] [one US5A -76.1]]] \
        [dict create kind symbol id EMACHAR1 in ACHARE51 cases [lrange $five 0 1]] \
        [dict create kind linestyle id ACHARE51 cases [lrange $five 0 1]] \
        [dict create kind pattern id DIAMOND1 cases [lrange $five 0 0]]]
    set manifest [dict create \
        charts [list [dict create name US5A scale 12000]] \
        uncovered [list \
            [dict create kind s id BCNCAR01 reason variant] \
            [dict create kind s id AISPHY05 reason absent] \
            [dict create kind s id SCALEB10 reason display-drawn]]]
    symbology::cases read $index $manifest
    foreach {k v} {index ok open {} pick {} target {} fault {} last {state none}} {
        set symbology::casepage::$k $v
    }
}

proc casetest::real {} {
    foreach p {chartopen chartpng chartclose} {
        if {[info commands ::engine::real_$p] ne ""} {
            rename ::engine::$p {}
            rename ::engine::real_$p ::engine::$p
        }
    }
    if {[info commands ::app::real_read] ne ""} {
        rename ::app::read {}
        rename ::app::real_read ::app::read
    }
    foreach {k v} {index {} open {} pick {} target {} fault {} last {state none}} {
        set symbology::casepage::$k $v
    }
}

# Shows the page with an item, from its first case.
proc casetest::show {tab id} {
    symbology::shell::tab $tab
    symbology::state::set item {}
    symbology::state::set item $id
    .body.detail.pages select [paths::page charts]
    update
    symbology::casepage::shown
}

proc casetest::key {w keysym} {
    focus $w
    update
    ztk::inject . key $keysym
    update
}

proc casetest::case {key} {dict get [symbology::state::get case] $key}

# The middle of the marker and of the picture on the screen, in px.
proc casetest::middles {} {
    set w $paths::casewell
    lassign [$w coords picture] x y
    set img [$w itemcget picture -image]
    lassign [$w bbox ring] x0 y0 x1 y1
    list [symbology::casepage::Middle $w] \
        [list [expr {$x + [image width $img] / 2.0}] [expr {$y + [image height $img] / 2.0}]]
}

proc casetest::parts {} {
    lsort [lmap w [winfo children $paths::cases] {
        if {![winfo ismapped $w]} continue
        winfo name $w
    }]
}

wm geometry . 1280x800
update
casetest::fake

# ---- an item with 5 cases ----------------------------------------------------------

test cases-1.1 {an item with 5 cases shows the first one, its chart, and its scale} -body {
    set d [casetest::show symbols BOYCAN11]
    list [dict get $d state] [dict get $d count] [dict get $d index] [$paths::casecount cget -text] \
        [$paths::cases.head.chart cget -text] [$paths::cases.head.place cget -text] [casetest::parts]
} -result [list cases 5 0 {1 of 5} {NOAA chart US5A, scale 1:12,000} \
    "38°30.000'N 076°06.000'W" {bar facts head well}]

test cases-1.2 {the engine draws the position of the index, and the marker is on the middle of the picture} -body {
    casetest::show symbols BOYCAN11
    lassign [casetest::middles] marker picture
    list [dict get [lindex $casetest::calls end] at] [expr {$marker eq $picture}] \
        [expr {abs([lindex $marker 0] - [winfo width $paths::casewell] / 2.0) <= 1}]
} -result {{-76.1 38.5} 1 1}

test cases-1.3 {the buttons step through the cases and wrap} -body {
    casetest::show symbols BOYCAN11
    set out {}
    foreach b {next next prev prev prev next} {
        [set paths::case$b] invoke
        update
        lappend out [casetest::case index]
    }
    set out
} -result {1 2 1 0 4 0}

test cases-1.4 {the keys [ and ] step from the list tabs, and Left and Right step in the picture} -body {
    casetest::show symbols BOYCAN11
    set out {}
    foreach {w key} [list $paths::tabs bracketright $paths::tabs bracketleft $paths::tabs bracketleft \
            $paths::casewell Right $paths::casewell Right $paths::casewell Left] {
        casetest::key $w $key
        lappend out [casetest::case index]
    }
    lappend out [$paths::casecount cget -text] [casetest::case chart]
} -result {1 0 4 0 1 0 {1 of 5} US5A}

test cases-1.5 {the key [ types in the search and does not step} -body {
    casetest::show symbols BOYCAN11
    casetest::key $paths::search bracketright
    casetest::case index
} -cleanup {
    $paths::search delete 0 end
} -result 0

test cases-1.6 {the case goes into the route, and a new item starts at its first case} -body {
    casetest::show symbols BOYCAN11
    symbology::casepage::step 1
    update
    set out [list [regexp {case=2} [app::route]]]
    set d [casetest::show symbols BOYCAN60]
    lappend out [dict get $d index] [regexp {case=} [app::route]]
} -result {1 0 0}

test cases-1.7 {a case that is set after the item, as a link does, stays} -body {
    casetest::show symbols BOYCAN60
    symbology::state::set item BOYCAN11
    symbology::state::set case [dict replace [symbology::state::get case] index 3]
    update
    dict get [symbology::casepage::shown] chart
} -result US5D

test cases-1.8 {a case number over the count shows the last case} -body {
    casetest::show symbols BOYCAN60
    symbology::state::set case [dict replace [symbology::state::get case] index 40]
    update
    list [casetest::case index] [$paths::casecount cget -text]
} -result {1 {2 of 2}}

# ---- an item with 1 to 4 cases -----------------------------------------------------

test cases-2.1 {an item with 2 cases, with the variant in words and in the settings} -body {
    set d [casetest::show symbols BOYCAN60]
    list [$paths::casecount cget -text] [$paths::cases.head.chart cget -text] \
        [string match "*mariner setting is simplified symbols.*" [$paths::cases.facts cget -text]] \
        [dict get [lindex $casetest::calls end] settings simplified_points]
} -result {{1 of 2} {NOAA chart US5F} 1 1}

test cases-2.2 {an item with one case has no steps} -body {
    casetest::show symbols BCNCAR02
    casetest::key $paths::casewell Right
    list [$paths::casecount cget -text] [$paths::caseprev instate disabled] \
        [$paths::casenext instate disabled] [casetest::case index]
} -result {{1 of 1} 1 1 0}

# ---- an item with no case ------------------------------------------------------------

test cases-3.1 {an item that no chart has says so} -body {
    set d [casetest::show symbols AISPHY05]
    list [dict get $d state] [casetest::parts] [$paths::cases.none.title cget -text] \
        [winfo ismapped $paths::cases.none.near]
} -result {absent none {No NOAA chart of this build shows AISPHY05.} 0}

test cases-3.2 {an item that the display draws says so} -body {
    set d [casetest::show symbols SCALEB10]
    list [dict get $d state] [$paths::cases.none.title cget -text]
} -result {display {SCALEB10 is not a feature of a chart.}}

test cases-3.3 {a variant has a button for the item with a case} -body {
    set d [casetest::show symbols BCNCAR01]
    set b $paths::cases.none.near.b0
    set out [list [dict get $d state] [$b cget -text] [winfo ismapped $b] \
        [winfo ismapped $paths::cases.none.near.b1]]
    $b invoke
    update
    lappend out [symbology::state::get item] [dict get [symbology::casepage::shown] state]
} -result {variant BCNCAR02 1 0 BCNCAR02 cases}

test cases-3.4 {the focus goes to the page tabs when the picture goes away} -body {
    casetest::show symbols BOYCAN11
    focus $paths::casewell
    update
    symbology::state::set item AISPHY05
    update
    focus
} -result $paths::pages

test cases-3.5 {a colour token and an empty selection have a text} -body {
    # Another widget can take the place of the pages in the colours tab, so
    # the test asks for the page itself.
    casetest::show colours DEPDW
    symbology::casepage::Sync
    set out [list [dict get [symbology::casepage::shown] title]]
    lappend out [dict get [casetest::show symbols {}] title]
} -result {{Colours have no real chart case.} {No symbol selected.}}

test cases-3.6 {no cases folder has a text of its own} -body {
    set symbology::casepage::index none
    set d [casetest::show symbols BOYCAN11]
    symbology::casepage::Schedule
    update
    set d [symbology::casepage::shown]
    list [dict get $d state] [dict get $d title] [string match "*--cases DIR*" [dict get $d text]]
} -cleanup {
    casetest::fake
} -result {nobuild {No real chart cases in this build.} 1}

# ---- an item inside a line style or a pattern ------------------------------------------

test cases-4.1 {an item inside a line style shows the line style, with a button to it and a note on its area} -body {
    set d [casetest::show symbols EMACHAR1]
    set out [list [dict get $d in] [casetest::parts] [$paths::cases.inside.text cget -text]]
    $paths::cases.inside.go invoke
    update
    set d [symbology::casepage::shown]
    lappend out [symbology::state::get tab] [symbology::state::get item] [dict get $d in] [casetest::parts] \
        [string match "*middle of the area*" [$paths::cases.facts cget -text]]
} -result {{linestyle ACHARE51} {bar facts head inside well} {EMACHAR1 is a part of the line style ACHARE51. The charts show ACHARE51.} lines ACHARE51 {} {bar facts head well} 1}

# ---- the zoom ----------------------------------------------------------------------------

test cases-5.1 {the keys - and = change the zoom, from 1 to 4 times} -body {
    casetest::show symbols BOYCAN11
    symbology::casepage::zoom 0
    update
    set out {}
    foreach key {equal plus equal minus minus minus} {
        casetest::key $paths::casewell $key
        set d [lindex $casetest::calls end]
        lappend out [casetest::case zoom] [format %.2f [dict get $d zoom]]
    }
    set out
} -result {1 18.00 2 18.57 2 18.57 1 18.00 0 17.00 0 17.00}

test cases-5.2 {the arrow keys on the zoom buttons move the zoom and the focus} -body {
    symbology::casepage::zoom 0
    update
    casetest::key $paths::cases.bar.zoom.z0 Right
    list [casetest::case zoom] [focus]
} -result [list 1 $paths::cases.bar.zoom.z1]

test cases-5.3 {the zoom of the user stays for the next item} -body {
    symbology::casepage::zoom 2
    casetest::show symbols BOYCAN11
    casetest::show symbols BOYCAN60
    casetest::case zoom
} -result 2

test cases-5.4 {with no pick, a symbol under 16 px starts at 2 times} -body {
    casetest::fake
    set out {}
    foreach id {BOYCAN11 BOYCAN60 BCNCAR02} {
        lassign [symbology::casepage::Bounds $id] x0 y0 x1 y1
        set px [expr {max($x1 - $x0, $y1 - $y0) * [symbology::casepage::PxPerMm]}]
        casetest::show symbols $id
        lappend out [expr {[casetest::case zoom] == ($px < 16)}]
    }
    foreach {tab id} {lines ACHARE51 symbols EMACHAR1} {
        casetest::show $tab $id
        lappend out [casetest::case zoom]
    }
    set out
} -result {1 1 1 0 0}

test cases-5.6 {a large page starts at 2 times} -body {
    casetest::fake
    casetest::show lines ACHARE51
    set out [casetest::case zoom]
    symbology::splitter::wide .body.split 1
    set max [wm maxsize .]
    wm maxsize . 2000 2000
    wm geometry . 1280x1100
    update
    lappend out [casetest::case zoom]
} -cleanup {
    symbology::splitter::wide .body.split 0
    wm geometry . 1280x800
    wm maxsize . {*}$max
    update
} -result {0 1}

test cases-5.5 {at 4 times, the picture has each pattern, and it fills the well} -body {
    casetest::show symbols BOYCAN11
    symbology::casepage::zoom 2
    update
    set d [lindex $casetest::calls end]
    set z [dict get $d zoom]
    set drawn [expr {[dict get $d settings size_scale] * pow(2, $z - round($z))}]
    set w [image width [$paths::casewell itemcget picture -image]]
    list [expr {$drawn <= [symbology::casepage::Limit] + 1e-6}] [expr {$w >= [winfo width $paths::casewell]}]
} -cleanup {
    symbology::casepage::zoom 0
} -result {1 1}

# ---- the marker ----------------------------------------------------------------------------

test cases-6.1 {the checkbox takes the marker away and saves it, with no new picture} -body {
    casetest::show symbols BOYCAN11
    set n [llength $casetest::calls]
    set out [list [llength [$paths::casewell find withtag marker]]]
    $paths::casemark invoke
    update
    lappend out [llength [$paths::casewell find withtag marker]] [app::prefs get case.marker] [casetest::case marker]
    $paths::casemark invoke
    update
    lappend out [llength [$paths::casewell find withtag marker]] [app::prefs get case.marker]
    lappend out [expr {[llength $casetest::calls] == $n}]
} -result {10 0 0 0 10 1 1}

test cases-6.2 {the marker stays on the middle of the picture after a new window size} -body {
    casetest::show symbols BOYCAN11
    set out {}
    foreach size {1024x768 1333x907 1280x800} {
        wm geometry . $size
        update
        lassign [casetest::middles] marker picture
        lappend out [expr {$marker eq $picture}]
    }
    set out
} -result {1 1 1}

test cases-6.3 {the marker stays on the place of a case with a moved view, and the picture on the view} -body {
    # The center of the view is 100 px to the east of the place.
    set lon [expr {-76.1 + 100 * 360.0 / (512 << 16)}]
    set c [dict create {*}[casetest::one US5A -76.1] view [list $lon 38.5]]
    symbology::cases read [list [dict create kind symbol id BOYCAN11 cases [list $c]]] {}
    set out {}
    foreach z {0 2} {
        symbology::casepage::zoom $z
        casetest::show symbols BOYCAN11
        update
        set last [symbology::casepage::shown]
        set width [lindex [dict get $last view size] 0]
        set k [expr {1 << $z}]
        # The picture shows no more than the 512 px of the view.
        set at [lindex [dict get [lindex $casetest::calls end] at] 0]
        set right [expr {($at - $lon) * (512 << 16) / 360.0 + $width / 2.0 / $k}]
        lassign [casetest::middles] marker picture
        set moved [expr {[lindex $marker 0] - [lindex $picture 0]}]
        lappend out [expr {$right <= 256.01}] \
            [expr {abs($moved - ($lon - $at) * (512 << 16) / 360.0 * $k + 100 * $k) <= 1}]
    }
    set out
} -cleanup {
    symbology::casepage::zoom 0
    casetest::fake
} -result {1 1 1 1}

# ---- the palette, the files, and the page -----------------------------------------------------

test cases-7.1 {the palette goes to the engine, and night has a note} -body {
    casetest::show symbols BOYCAN11
    symbology::state::set palette night
    update
    list [dict get [lindex $casetest::calls end] settings scheme] [winfo ismapped $paths::cases.night]
} -cleanup {
    symbology::state::set palette day
    update
} -result {night 1}

test cases-7.2 {an archive opens at its first picture, and the oldest one closes} -body {
    casetest::fake
    casetest::show symbols BOYCAN11
    set first $casetest::opened
    for {set i 0} {$i < 5} {incr i} {symbology::casepage::step 1; update}
    casetest::show symbols BOYCAN60
    symbology::casepage::step 1
    update
    list $first $casetest::opened $casetest::closed
} -result {US5A.pmtiles {US5A.pmtiles US5B.pmtiles US5C.pmtiles US5D.pmtiles US5E.pmtiles US5F.pmtiles US5G.pmtiles} US5B.pmtiles}

test cases-7.3 {a picture that fails has a text, and the next case works} -body {
    casetest::show symbols ACHARE02
    set out [list [dict get [symbology::casepage::shown] error] \
        [$paths::casewell itemcget message -text] [llength [$paths::casewell find withtag picture]]]
    symbology::casepage::step 1
    update
    lappend out [dict get [symbology::casepage::shown] error] [llength [$paths::casewell find withtag picture]]
} -result {{no archive} {The picture of US5BAD failed: no archive} 0 {} 1}

test cases-7.4 {a page that does not show draws nothing until its next show} -body {
    casetest::show symbols BOYCAN11
    .body.detail.pages select [paths::page drawing]
    update
    set n [llength $casetest::calls]
    symbology::state::set item BOYCAN60
    update
    set out [expr {[llength $casetest::calls] - $n}]
    .body.detail.pages select [paths::page charts]
    update
    lappend out [expr {[llength $casetest::calls] - $n}] [dict get [symbology::casepage::shown] id]
} -result {0 1 BOYCAN60}

test cases-7.5 {a step is said to the screen reader, and the picture has a name} -body {
    casetest::show symbols BOYCAN11
    symbology::casepage::step 1
    update
    list [lindex [ztk::announce] end] [dict get [ztk::accessible $paths::casewell] -name]
} -result {{Case 2 of 5: US5B.} {BOYCAN11 on the NOAA chart US5B, case 2 of 5, zoom 1x, day palette}}

test cases-7.6 {each part is inside the page at 1280, 1024, and 760 px} -body {
    set bad {}
    foreach size {1280x800 1024x768 760x700} {
        wm geometry . $size
        foreach id {EMACHAR1 BCNCAR01} {
            casetest::show symbols $id
            set right [expr {[winfo rootx $paths::cases] + [winfo width $paths::cases]}]
            foreach w [list {*}[winfo children $paths::cases] {*}[winfo children $paths::cases.bar] \
                    {*}[winfo children $paths::cases.none.near]] {
                if {[winfo ismapped $w] && [winfo rootx $w] + [winfo width $w] > $right} {lappend bad "$size $id $w"}
            }
        }
    }
    set bad
} -cleanup {
    wm geometry . 1280x800
    update
} -result {}

test cases-7.7 {each text keeps 4.5:1 on the page, in light and dark} -body {
    set bad {}
    foreach scheme {light dark} {
        symbology::shell::scheme $scheme
        foreach {id names} {EMACHAR1 {inside.text head.chart head.place bar.step.count facts} AISPHY05 {none.title none.text}} {
            casetest::show symbols $id
            foreach n $names {
                set fg [string range [dict get [ztk::debug style $paths::cases.$n] color] 0 6]
                set p $paths::cases.$n
                while {[string range [set bg [dict get [ztk::debug style $p] background]] 7 8] in {00 ""}} {set p [winfo parent $p]}
                set c [symbology::theme contrast $fg [string range $bg 0 6]]
                if {$c < 4.5} {lappend bad "$scheme $n [format %.2f $c]"}
            }
        }
    }
    set bad
} -cleanup {
    symbology::shell::scheme system
    update
} -result {}

test cases-7.8 {the sheet of the page has no diagnostics} -body {
    ztk::style diagnostics $symbology::casepage::sheet
} -result {}

# ---- the files of --cases -----------------------------------------------------------------------

casetest::real

test cases-8.1 {a cases folder with no index.json says so} -body {
    lassign [app::test::run [harness::dir]/fixtures/cases-start.tcl --cases [harness::dir]/fixtures] code out
    list $code [regexp {state=bad} $out]
} -result {0 1}

# The density of a screen is fixed for a process, so a second one has it.
test cases-8.3 {on a screen of 2 device px, the place is on the middle of the picture} -body {
    lassign [app::test::run [harness::dir]/fixtures/cases-density.tcl --scale 2] code out
    regexp {middle=([^\n]*)} $out -> middle
    list $code $middle
} -result {0 {density 2 picture 1 marker 1 colour 1}}

testConstraint cases [dict get [app::config] cases]
testConstraint nocases [expr {![dict get [app::config] cases]}]
if {![testConstraint cases]} {puts "cases-9.*: skip: no cases folder; give --cases DIR"}

test cases-8.2 {with no --cases the page says so} -constraints nocases -body {
    dict get [casetest::show symbols BOYCAN11] state
} -result nobuild

test cases-9.1 {each item with a case draws its first case} -constraints cases -body {
    set bad {}
    set n 0
    casetest::show symbols BOYCAN11
    foreach e [dict values $symbology::cases::items] {
        set tab [dict get {symbol symbols linestyle lines pattern patterns} [dict get $e kind]]
        set d [casetest::show $tab [dict get $e id]]
        incr n
        if {[dict get $d state] ne "cases" || [dict get $d error] ne ""} {lappend bad [dict get $e id]}
        if {[dict get [symbology::cases chart [dict get $d chart]] scale] <= 0} {lappend bad "scale [dict get $d chart]"}
    }
    list [expr {$n > 500}] $bad [expr {[llength $symbology::casepage::open] <= 6}]
} -result {1 {} 1}

test cases-9.2 {the chart has a buoy at the place of the marker} -constraints cases -body {
    casetest::show symbols BOYCAN11
    set out {}
    foreach c [dict get [symbology::cases look symbol BOYCAN11] cases] {
        set chart [symbology::casepage::Archive [dict get $c archive]]
        set hits [engine::chartquery $chart [list [dict get $c lon] [dict get $c lat]] [expr {[dict get $c zoom] + 2}]]
        lappend out [expr {[lsearch -glob [lmap h $hits {dict get $h class}] BOY*] >= 0}]
    }
    lsort -unique $out
} -result 1

test cases-9.3 {a picture at each zoom has the item at the middle, not an empty ground} -constraints cases -body {
    set out {}
    foreach z {0 1 2} {
        symbology::casepage::zoom $z
        casetest::show symbols BOYCAN11
        set img [$paths::casewell itemcget picture -image]
        set x [expr {[image width $img] / 2}]
        set y [expr {[image height $img] / 2}]
        set seen {}
        for {set i -8} {$i <= 8} {incr i} {
            for {set j -16} {$j <= 2} {incr j} {dict set seen [$img get [expr {$x + $i}] [expr {$y + $j}]] 1}
        }
        lappend out [expr {[dict size $seen] > 3}]
    }
    set out
} -cleanup {
    symbology::casepage::zoom 0
} -result {1 1 1}

test cases-9.4 {no background error} -body {
    update
    set symbology::errors
} -result {}

# The next test file starts with the first state: no item in each tab.
foreach tab {lines patterns colours symbols} {
    symbology::shell::tab $tab
    symbology::state::set item {}
}
.body.detail.pages select [paths::page drawing]
update
