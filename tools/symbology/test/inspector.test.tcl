# The checks of the Inspector (app/inspector.tcl) on the sample chart of
# the repository, US5MD1MC. Run them from the root of the repository.

namespace eval insptest {
    variable C $paths::inspcanvas
    # Annapolis Harbor: the light of Greenbury Point Shoal and its buoys.
    variable home {-76.4735 38.9720 14}
}

proc insptest::shown {key} {dict get [symbology::inspector::shown] $key}

# The sample chart at the first view, with no pick.
proc insptest::start {} {
    variable home
    symbology::shell::tab inspector
    symbology::state::set mariner {}
    symbology::state::set item US5MD1MC
    update
    symbology::inspector::go {*}$home
    settle
}

# The picture of the view that the input asked for: the timers of the
# Inspector run to their end.
proc insptest::settle {} {
    for {set i 0} {$i < 100} {incr i} {
        update
        if {$symbology::inspector::timer eq "" && !$symbology::inspector::dirty} break
        after 20
    }
    update
}

# The text of the first row of the instructions.
proc insptest::draws {} {
    set t $paths::drawer.instructions.tree
    $t item [lindex [$t children {}] 0] -text
}

proc insptest::size {w h} {
    wm geometry . ${w}x$h
    update
    settle
}

# The number of the pick with the title.
proc insptest::row {title} {
    lsearch -exact -index 1 [shown picks] $title
}

wm geometry . 1280x800
update

# ---- the first look ------------------------------------------------------------------

test inspector-1.1 {the tab opens a chart, picks a feature, and the panel shows its rules} -body {
    symbology::shell::tab inspector
    update
    insptest::settle
    list [expr {[insptest::shown chart] ne ""}] [insptest::shown error] \
        [expr {[llength [$insptest::C find withtag picture]] == 1}] \
        [expr {[llength [insptest::shown picks]] > 0}] [insptest::shown current] \
        [expr {[llength [$paths::drawer.instructions.tree children {}]] > 0}]
} -result {1 {} 1 1 0 1}

test inspector-1.2 {the list has the charts by the name of the place, and the open one is selected} -body {
    list {*}[$paths::inspcharts item US5MD1MC -values] \
        [expr {[$paths::inspcharts selection] eq [insptest::shown chart]}]
} -result {{Annapolis, Maryland} 1:12,000 1}

test inspector-1.3 {the head names the chart, and the search has nothing to find} -body {
    insptest::start
    list [$paths::detailid cget -text] [$paths::detaildesc cget -text] [winfo viewable $paths::search]
} -result {{Annapolis, Maryland} {NOAA chart US5MD1MC, scale 1:12,000. Not for navigation.} 0}

test inspector-1.4 {in another tab, the search and the text of the status bar are back} -body {
    symbology::shell::tab symbols
    symbology::state::set status before
    symbology::shell::tab inspector
    symbology::inspector::pick {*}[lrange $insptest::home 0 1]
    set in [regexp {^\d+ features? at this place} [symbology::state::get status]]
    symbology::shell::tab symbols
    update
    list [winfo viewable $paths::search] $in [symbology::state::get status]
} -cleanup {
    symbology::state::set status $harness::status
} -result {1 1 before}

# ---- the pick ------------------------------------------------------------------------------

test inspector-2.1 {a click shows the features there, with the attributes in words} -body {
    insptest::start
    # The middle of the canvas is on the place of a light.
    set geometry [engine::chartgeometry [dict get $symbology::inspector::chart handle] \
        [dict get $symbology::inspector::chart source] LIGHTS]
    set handle [dict get $symbology::inspector::chart handle]
    foreach i [engine::chartfeatures $handle LIGHTS] {
        set attrs [dict get [engine::chartfeature $handle $i] attrs]
        if {[dict exists $attrs OBJNAM] || [dict get $attrs COLOUR] ne "3"} continue
        set at [dict get $geometry $i coordinates]
        break
    }
    symbology::inspector::go {*}$at 15
    insptest::settle
    set x [expr {[winfo width $insptest::C] / 2}]
    set y [expr {[winfo height $insptest::C] / 2}]
    event generate $insptest::C <ButtonPress-1> -x $x -y $y
    event generate $insptest::C <ButtonRelease-1> -x $x -y $y
    update
    set n [lsearch -exact -index 0 [insptest::shown picks] LIGHTS]
    symbology::inspector::select $n
    set words {}
    foreach id [$paths::inspattrs children {}] {
        dict set words {*}[$paths::inspattrs item $id -values]
    }
    list [expr {$n >= 0 && $n < 3}] [dict get $words Colour] [regexp {^\d+(\.\d+)? s$} [dict get $words {Signal period}]] \
        [$paths::inspclass cget -text] [llength [$insptest::C find withtag ring]]
} -result {1 Red 1 {Light (LIGHTS), point} 2}

test inspector-2.2 {the points come before the areas, and the quality of the data is last} -body {
    set classes [lmap p [insptest::shown picks] {lindex $p 0}]
    set depth [lsearch -exact $classes DEPARE]
    set light [lsearch -exact $classes LIGHTS]
    set meta [lsearch -glob $classes M_*]
    expr {$light < $depth && $depth < $meta}
} -result 1

test inspector-2.6 {the name of a beacon is as on the chart, and the line below says what the rule adds} -body {
    set h [dict get $symbology::inspector::chart handle]
    foreach i [engine::chartfeatures $h BCNSPP] {
        if {[dict exists [engine::chartfeature $h $i] attrs OBJNAM]} break
    }
    set name [dict get [engine::chartfeature $h $i] attrs OBJNAM]
    symbology::inspector::pick {*}[dict get [engine::chartgeometry $h [dict get $symbology::inspector::chart source] BCNSPP] $i coordinates]
    symbology::inspector::select [insptest::row $name]
    set t $paths::drawer.instructions.tree
    foreach id [$t children {}] {
        if {[lindex [$t item $id -values] 1] eq "Text"} break
    }
    dbg::select [lindex [$t item $id -values] 0]
    list [expr {[$t item $id -text] eq "“$name”"}] \
        [string match "*The rule writes “bn” before the name, and the chart shows the name only." [$paths::drawer.why.text cget -text]]
} -cleanup {
    symbology::inspector::pick {*}[lrange $symbology::inspector::view 0 1]
} -result {1 1}

test inspector-2.3 {another row changes the attributes, the mark, and the panel} -body {
    set n [lsearch -exact -index 0 [insptest::shown picks] DEPARE]
    $paths::insppicks selection set p$n
    update
    list [string match "Depth Area, * to * m" [$paths::inspname cget -text]] \
        [expr {[llength [$insptest::C find withtag outline]] >= 2}] [llength [$insptest::C find withtag ring]] \
        [string match "DEPARE *" [$paths::drawer.bar.feature get]] \
        [regexp {DEP(VS|MS|MD|DW|IT)} [insptest::draws]]
} -result {1 1 0 1 1}

test inspector-2.4 {a mariner setting changes the drawing of the picked feature and the picture} -body {
    set before [insptest::draws]
    symbology::state::set mariner {safety_contour 2 deep_contour 2 shallow_contour 1 four_shade_water 1}
    insptest::settle
    list [expr {[insptest::draws] ne $before}] [insptest::shown error] \
        [string match {chart *} [lindex $symbology::shell::lastcall 0]]
} -cleanup {
    symbology::state::set mariner {}
    insptest::settle
} -result {1 {} 1}

test inspector-2.7 {a click finds what the picture shows with the minimum scale ignored, and no more after it} -body {
    set h [dict get $symbology::inspector::chart handle]
    # A buoy that shows only from a larger scale than the one of the view
    foreach i [engine::chartfeatures $h BOYLAT] {
        set attrs [dict get [engine::chartfeature $h $i] attrs]
        if {[dict exists $attrs SCAMIN] && [dict get $attrs SCAMIN] < 100000} break
    }
    set at [dict get [engine::chartgeometry $h [dict get $symbology::inspector::chart source] BOYLAT] $i coordinates]
    symbology::inspector::go {*}$at 12
    set out {}
    foreach mariner {{} {ignore_scamin 1} {}} {
        symbology::state::set mariner $mariner
        insptest::settle
        symbology::inspector::pick {*}$at
        lappend out [expr {$i in [lmap p $symbology::inspector::picks {dict get $p index}]}]
    }
    set out
} -cleanup {
    symbology::state::set mariner {}
    symbology::inspector::go {*}$insptest::home
    insptest::settle
} -result {0 1 0}

test inspector-2.5 {a place outside of the chart has no feature, and the panels are empty} -body {
    symbology::inspector::pick -70 30
    update
    list [insptest::shown picks] [$paths::insppicks cget -emptytext] [$paths::drawer.instructions.tree children {}] \
        [winfo viewable $paths::inspattrs]
} -result {{} {The chart has no feature at this place.} {} 0}

# ---- the moves --------------------------------------------------------------------------------

test inspector-3.1 {a drag moves the chart with the pointer and does not pick} -body {
    insptest::start
    set picked [insptest::shown picked]
    set from [symbology::inspector::Place 200 150]
    event generate $insptest::C <ButtonPress-1> -x 200 -y 150
    event generate $insptest::C <B1-Motion> -x 260 -y 190
    event generate $insptest::C <ButtonRelease-1> -x 260 -y 190
    insptest::settle
    set to [symbology::inspector::Place 260 190]
    list [expr {abs([lindex $from 0] - [lindex $to 0]) < 1e-6 && abs([lindex $from 1] - [lindex $to 1]) < 1e-6}] \
        [expr {[insptest::shown picked] eq $picked}] [expr {[insptest::shown view] eq $symbology::inspector::base}]
} -result {1 1 1}

test inspector-3.2 {the wheel zooms, and the place under the pointer stays} -body {
    insptest::start
    set from [symbology::inspector::Place 90 70]
    event generate $insptest::C <MouseWheel> -x 90 -y 70 -delta 120
    set to [symbology::inspector::Place 90 70]
    set scaled [$insptest::C cget -zoom]
    insptest::settle
    list [expr {abs([lindex $from 0] - [lindex $to 0]) < 1e-6}] [lindex [insptest::shown view] 2] \
        [format %.3f $scaled] [expr {[$insptest::C cget -zoom] == 1}]
} -result {1 14.5 1.414 1}

test inspector-3.3 {the keys move, zoom, show the whole chart, and pick the middle} -body {
    insptest::start
    focus -force $insptest::C
    update
    set out {}
    lassign $insptest::home lon lat zoom
    ztk::inject . key Right
    update
    lappend out [expr {[lindex [insptest::shown view] 0] > $lon}]
    ztk::inject . key Up
    update
    lappend out [expr {[lindex [insptest::shown view] 1] > $lat}]
    ztk::inject . key minus
    update
    lappend out [lindex [insptest::shown view] 2]
    ztk::inject . key Return
    insptest::settle
    lappend out [expr {[insptest::shown picked] eq [lrange [insptest::shown view] 0 1]}]
    ztk::inject . key Home
    insptest::settle
    lappend out [expr {[lindex [insptest::shown view] 2] < 13}]
} -result {1 1 13 1 1}

test inspector-3.4 {a pinch zooms by its scale} -body {
    insptest::start
    symbology::inspector::Press 100 100
    symbology::inspector::Pinch 2
    symbology::inspector::Pinch 4
    symbology::inspector::Release 100 100
    insptest::settle
    lindex [insptest::shown view] 2
} -result 16.0

test inspector-3.5 {the zoom has limits} -body {
    symbology::inspector::zoom 40
    set in [lindex [insptest::shown view] 2]
    symbology::inspector::zoom -40
    list $in [lindex [insptest::shown view] 2]
} -cleanup insptest::start -result {18 6}

# The view came from a link, so it has the same numbers as the state. Then
# something else asks for the picture while the zoom waits for its drawing.
test inspector-3.6 {a zoom stays, and gets its picture, when something else changes in the middle of it} -body {
    set out {}
    foreach change {
        {}
        {symbology::inspector::Schedule}
        {symbology::state::set scheme dark}
        {symbology::state::set palette dusk}
        {symbology::shell::tab symbols; update; symbology::shell::tab inspector}
    } {
        insptest::start
        symbology::state::set place {-76.47000 38.97000 14}
        insptest::settle
        for {set i 0} {$i < 6} {incr i} {symbology::inspector::ZoomAt 200 100 -0.3}
        eval $change
        insptest::settle
        lappend out [format %.1f [lindex [insptest::shown view] 2]] [format %.1f [lindex $symbology::inspector::base 2]] \
            [format %.3f [$insptest::C cget -zoom]] [lindex [symbology::state::get place] 2]
        symbology::state::set scheme light
        symbology::state::set palette day
    }
    set out
} -cleanup {
    insptest::start
} -result [lrepeat 5 12.2 12.2 1.000 12.2]

test inspector-3.7 {a link wins over a move that waits for its picture} -body {
    insptest::start
    symbology::inspector::ZoomAt 200 100 -1
    symbology::state::set place {-76.47000 38.97000 15}
    insptest::settle
    list [insptest::shown view] [$insptest::C cget -zoom]
} -cleanup {
    insptest::start
} -result {{-76.47000 38.97000 15} 1}

test inspector-3.8 {a move back to the drawn view shows the picture at its size} -body {
    insptest::start
    set at $symbology::inspector::view
    symbology::inspector::zoom -2
    set small [$insptest::C cget -zoom]
    set symbology::inspector::view $at
    symbology::inspector::Draw
    list $small [$insptest::C cget -zoom]
} -cleanup {
    insptest::start
} -result {0.25 1}

# ---- the links ------------------------------------------------------------------------------------

test inspector-4.1 {a link opens the chart at its place, and the route follows the view} -body {
    symbology::history::open #inspector/US5MD1MC@-76.46123,38.96512,15
    insptest::settle
    set one [app::route]
    symbology::inspector::zoom 1
    insptest::settle
    list $one [app::route]
} -result [list #inspector/US5MD1MC@-76.46123,38.96512,15 #inspector/US5MD1MC@-76.46123,38.96512,16]

test inspector-4.2 {a move is no step of the history} -body {
    set n [llength [lindex [symbology::history::entries] 1]]
    symbology::inspector::zoom -1
    insptest::settle
    expr {[llength [lindex [symbology::history::entries] 1]] - $n}
} -result 0

test inspector-4.3 {a place with no chart opens the chart that covers it} -body {
    symbology::history::open #inspector/@-76.46123,38.96512,15
    insptest::settle
    app::route
} -result {#inspector/US5MD1MC@-76.46123,38.96512,15}

test inspector-4.4 {a chart that the app does not have gives a message and the first chart} -body {
    symbology::history::open #inspector/US5ZZ9ZZ
    insptest::settle
    list [expr {[insptest::shown chart] ne ""}] [string match "This app does not have the chart US5ZZ9ZZ. It shows *" [$paths::notice.text cget -text]]
} -cleanup {
    symbology::history::notice ""
} -result {1 1}

test inspector-4.5 {the palette of the app is the palette of the chart} -body {
    insptest::start
    set day [$insptest::C cget -background]
    symbology::state::set palette night
    insptest::settle
    list [expr {[$insptest::C cget -background] ne $day}] [string match "*?palette=night" [app::route]]
} -cleanup {
    symbology::state::set palette day
    insptest::settle
} -result {1 1}

# ---- a chart of the user -----------------------------------------------------------------------------

test inspector-5.1 {a chart of the user opens, is the first of the list, and shows all of itself} -body {
    set bytes [app::read US5MD1MC.000]
    symbology::inspector::add MINE.000 $bytes
    insptest::settle
    lassign [insptest::shown view] lon lat zoom
    list [insptest::shown chart] [lindex [$paths::inspcharts children {}] 0] [$paths::detailid cget -text] \
        [expr {abs($lon + 76.4625) < 0.01 && abs($lat - 38.9625) < 0.01}] [expr {[llength [insptest::shown picks]] > 0}] \
        [.body.detail.head.desc cget -text]
} -result {MINE MINE MINE.000 1 1 {Your file. It stays on this computer. Without its updates.}}

test inspector-5.2 {a file that is no chart gives a message} -body {
    # A file of each system that is no chart: /etc/hosts is not on Windows.
    symbology::inspector::Dropped [harness::dir]/paths.tcl
    $paths::notice.text cget -text
} -cleanup {
    symbology::history::notice ""
} -result {"paths.tcl" is not a chart: a chart is a .000 or a .pmtiles file.}

test inspector-5.2.1 {a chart of a folder opens by its path, so the engine reads the updates beside it} -body {
    symbology::state::set item US5MD1MC
    update
    set c $symbology::inspector::chart
    list [string match "*/US5MD1MC.000" [dict get $c source]] [dict get $c update] [dict get $c complete]
} -result {1 0 1}

test inspector-5.3 {bytes that do not parse give a message, and another chart opens after it} -body {
    symbology::inspector::add BAD.000 "012345L garbage"
    insptest::settle
    set text [insptest::shown error]
    symbology::state::set item US5MD1MC
    insptest::settle
    list [string match "BAD did not open: *" $text] [insptest::shown error] [insptest::shown chart]
} -result {1 {} US5MD1MC}

# ---- the layout ---------------------------------------------------------------------------------------

test inspector-6.1 {at 390 px the chart is over the lists, and a list box has the charts} -body {
    insptest::start
    insptest::size 390 844
    set c $insptest::C
    list [expr {[winfo width $c] > 340}] [expr {[winfo height $c] > 200}] \
        [expr {[winfo rooty $paths::insppicks] > [winfo rooty $c] + [winfo height $c]}] \
        [winfo viewable $paths::inspbar.chart] [winfo viewable $paths::inspcharts] [winfo viewable $paths::drawer]
} -result {1 1 1 1 0 0}

test inspector-6.2 {another tab has its own layout again} -body {
    symbology::shell::tab symbols
    update
    set phone [list [winfo viewable $paths::detail] [winfo width [paths::list symbols]]]
    insptest::size 1280 800
    lappend phone [expr {[winfo width $paths::detail] > [winfo width $paths::browse]}]
} -result {0 390 1}

test inspector-6.3 {no part of the Inspector is outside of its pane} -body {
    set bad {}
    foreach size {{1400 900} {1000 700} {800 600}} {
        symbology::shell::tab inspector
        insptest::size {*}$size
        foreach w [list $insptest::C $paths::insppicks $paths::inspattrs $paths::inspcharts $paths::inspbar.zoom.all] {
            set pane [expr {[string match .body.browse* $w] ? $paths::browse : $paths::detail}]
            if {[winfo height $w] < 40 && $w ne "$paths::inspbar.zoom.all"} {lappend bad "$size $w [winfo height $w]"}
            if {[winfo rootx $w] + [winfo width $w] > [winfo rootx $pane] + [winfo width $pane]
                    || [winfo rooty $w] + [winfo height $w] > [winfo rooty $pane] + [winfo height $pane]} {
                lappend bad "$size $w is outside"
            }
        }
    }
    set bad
} -cleanup {
    insptest::size 1280 800
} -result {}

test inspector-9.1 {no background error} -body {
    symbology::shell::tab symbols
    harness::restore
    set symbology::errors
} -result {}

test inspector-8.9 {short stops between the steps of the wheel start no draw while a picture is slow} -setup {
    insptest::start
    rename engine::chartpicture insptest::realpicture
    set ::insptest::draws 0
    proc engine::chartpicture {args} {
        incr ::insptest::draws
        set end [expr {[clock milliseconds] + 250}]
        while {[clock milliseconds] < $end} {}
        insptest::realpicture {*}$args
    }
    symbology::inspector::zoom 1
    insptest::settle
} -body {
    set ::insptest::draws 0
    foreach step {0.5 0.5 -0.5 -0.5 -0.5 0.5} {
        symbology::inspector::zoom $step
        after 120 {set ::insptest::go 1}
        vwait ::insptest::go
    }
    set during $::insptest::draws
    insptest::settle
    list $during $::insptest::draws [lindex $symbology::inspector::base 2]
} -cleanup {
    rename engine::chartpicture {}
    rename insptest::realpicture engine::chartpicture
    set symbology::inspector::cost 0
    insptest::start
} -result {0 1 15.0}
