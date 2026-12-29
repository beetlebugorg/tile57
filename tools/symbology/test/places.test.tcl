# The checks of the Where page. The page reads a small list of its own, so
# the file needs no chart data and no --cases.

namespace eval placetest {
    variable read {}
    variable files [dict create \
        places/charts.txt "US1AAA 3000000 -130.0 20.0 -120.0 30.0\nUS5CHS 12000 -80.0 32.7 -79.9 32.8\nUS5SAV 12000 -81.0 32.0 -80.9 32.1\nUS5GUM 10000 144.6 13.4 144.7 13.5\nUS5MD1MC 12000 -76.51 38.95 -76.44 39.0\n" \
        places/items.txt "symbol BOYCAN11 4 base\nsymbol BOYLAT13 1 lights\nsymbol BCNCAR01 1 base\nsymbol BCNCAR02 1 base\n" \
        places/symbol-BOYCAN11.txt "US1AAA 2 -125.00000 25.00000\nUS5CHS 40 -79.95000 32.75000\nUS5GUM 1 144.65000 13.45000\nUS5SAV 3 -80.95000 32.05000\n" \
        places/symbol-BOYLAT13.txt "US5MD1MC 7 -76.47350 38.97200\n" \
        places/symbol-BCNCAR02.txt "US5MD1MC 10 -76.50500 38.95500\nUS5MD1MC 1 -76.44500 38.99500\n" \
        places/symbol-BCNCAR01.txt "US5CHS 1 -79.95000 32.75000\n"]
}

proc placetest::fake {} {
    rename ::app::read ::app::places_read
    rename ::app::config ::app::places_config
    namespace eval ::app {proc config {} {return {}}}
    proc ::app::config {} {dict merge [::app::places_config] {cases 1}}
    namespace eval ::app {proc read {rel} {}}
    proc ::app::read {rel} {
        if {![string match places/* $rel]} {return [uplevel 1 [list ::app::places_read $rel]]}
        lappend placetest::read $rel
        if {![dict exists $placetest::files $rel]} {error "no file $rel" "" {TILE57 NOFILE}}
        dict get $placetest::files $rel
    }
    set symbology::placepage::index {}
}
proc placetest::real {} {
    rename ::app::read {}
    rename ::app::places_read ::app::read
    rename ::app::config {}
    rename ::app::places_config ::app::config
    set symbology::placepage::index {}
}

proc placetest::show {tab id} {
    symbology::history::open #$tab/$id
    .body.detail.pages select [paths::page places]
    symbology::placepage::Schedule
    update
    update
    symbology::placepage::shown
}
# What the page shows, when the map rests.
proc placetest::is {key} {
    if {$symbology::placepage::listing ne ""} {after cancel $symbology::placepage::listing; symbology::placepage::List}
    dict get [symbology::placepage::shown] $key
}
proc placetest::counts {} {lsort -integer [lmap s [is squares] {lindex $s 0}]}
# One input of the mouse at a px of the map.
proc placetest::press {what x y} {
    set options [lassign $what kind button]
    if {$kind eq "motion"} {
        set options [lrange $what 1 end]
        set button {}
    }
    set top [winfo toplevel $paths::wheremap]
    ztk::inject $top $kind {*}$button [expr {int($x) + [winfo rootx $paths::wheremap] - [winfo rootx $top]}] \
        [expr {int($y) + [winfo rooty $paths::wheremap] - [winfo rooty $top]}] {*}$options
}
# A click in the middle of the first square with the count.
proc placetest::click {count} {
    foreach s [is squares] {
        if {[lindex $s 0] == $count} {
            lassign $s - x y
            press {press 1} $x $y
            press {release 1} $x $y
            update
            return
        }
    }
    error "no square with $count in [is squares]"
}

wm geometry . 1280x800
update
placetest::fake

test places-1.1 {the page has the count, a map with each chart, and a list} -body {
    set d [placetest::show symbols BOYCAN11]
    list [$paths::wherecount cget -text] [dict get $d state] [expr [join [placetest::counts] +]] \
        [dict get $d lines] [$paths::wherelist item US5CHS -values]
} -result {{On 4 of 5 NOAA charts} places 4 {US5CHS US5SAV US1AAA US5GUM} {US5CHS 1:12,000 40 {32°45.000'N 079°57.000'W}}}

test places-1.2 {two near charts are one number, a click on it goes nearer} -body {
    placetest::show symbols BOYCAN11
    set out [list [placetest::counts]]
    placetest::click 2
    lappend out [placetest::counts] [placetest::is lines]
    symbology::placepage::whole
    lappend out [placetest::counts]
} -result {{1 1 2} {1 1} {US5CHS US5SAV} {1 1 2}}

test places-1.3 {an item that needs a mariner setting says it} -body {
    placetest::show symbols BOYLAT13
    string match "*Only with the mariner setting full light lines.*" [$paths::where.head.note cget -text]
} -result 1

test places-1.4 {an item on no chart says it} -body {
    set out [list [dict get [placetest::show symbols BOYCAR01] text]]
    lappend out [winfo ismapped $paths::wheremap] [winfo ismapped $paths::wherenone]
} -result {{The rules draw BOYCAR01 on none of the 5 NOAA charts.} 0 1}

test places-1.4.1 {a digit of a depth says which depths count, with places and without} -body {
    dict append placetest::files places/items.txt "symbol SOUNDG01 1 base\n"
    dict set placetest::files places/symbol-SOUNDG01.txt "US5CHS 1 -79.95000 32.75000\n"
    set symbology::placepage::index {}
    set out [string match "*rocks and wrecks only*" [dict get [placetest::show symbols SOUNDG56] text]]
    placetest::show symbols SOUNDG01
    lappend out [string match "*rocks and wrecks only*" [$paths::where.head.note cget -text]]
    placetest::show symbols BOYCAN11
    lappend out [string match "*rocks and wrecks only*" [$paths::where.head.note cget -text]]
} -result {1 1 0}

test places-1.5 {a file that does not load says it, and the next item is good} -body {
    dict append placetest::files places/items.txt "symbol BOYCAR02 1 base\n"
    set symbology::placepage::index {}
    set out [list [dict get [placetest::show symbols BOYCAR02] text]]
    lappend out [dict get [placetest::show symbols BOYCAN11] state]
} -result {{The places of BOYCAR02 did not load: no file places/symbol-BOYCAR02.txt} places}

test places-1.6 {a page that does not show reads nothing} -body {
    placetest::show symbols BOYCAN11
    .body.detail.pages select [paths::page drawing]
    update
    set placetest::read {}
    symbology::state::set item BOYLAT13
    update
    set out [list $placetest::read]
    .body.detail.pages select [paths::page places]
    update
    lappend out $placetest::read
} -result {{} places/symbol-BOYLAT13.txt}

# ---- the map ----------------------------------------------------------------------

test places-2.1 {a drag moves the map and opens nothing} -body {
    placetest::show symbols BOYCAN11
    # The square of the two charts, before and after.
    set was [lsearch -inline -index 0 [placetest::is squares] 2]
    foreach {what x y} {{press 1} 300 100 {motion -state 256} 270 100 {motion -state 256} 250 120 {release 1} 250 120} {
        placetest::press $what $x $y
        update
    }
    set now [lsearch -inline -index 0 [placetest::is squares] 2]
    list [symbology::state::get tab] [expr {round([lindex $now 1] - [lindex $was 1])}] \
        [expr {round([lindex $now 2] - [lindex $was 2])}]
} -result {symbols -50 20}

test places-2.2 {the keys: plus, minus, an arrow, and Home} -body {
    placetest::show symbols BOYCAN11
    focus -force $paths::wheremap
    set at [placetest::is view]
    set out {}
    foreach key {plus minus Right Home} {
        ztk::inject $paths::wheremap key $key
        update
        lassign [placetest::is view] x y z
        lappend out [expr {round(100 * ($z - [lindex $at 2]))}] [expr {$x > [lindex $at 0] + 1e-9}]
    }
    set out
} -result {100 0 0 0 0 1 0 0}

test places-2.3 {a new size keeps each chart on the map, and a view of the person stays} -body {
    placetest::show symbols BOYCAN11
    set out {}
    wm geometry . 900x700
    update
    lappend out [placetest::is charts]
    symbology::placepage::zoom 1
    set z [lindex [placetest::is view] 2]
    wm geometry . 1280x800
    update
    lappend out [expr {[lindex [placetest::is view] 2] == $z}]
} -cleanup {
    wm geometry . 1280x800
    update
} -result {4 1}

# ---- a chart opens -------------------------------------------------------------------

test places-3.1 {a click on a square with one chart opens it at the place} -body {
    placetest::show symbols BOYLAT13
    placetest::click 1
    list [symbology::state::get tab] [symbology::state::get item] [symbology::state::get place]
} -cleanup {symbology::state::set tab symbols} -result {inspector US5MD1MC {-76.47350 38.97200 15.5}}

# The list has the busier place of the chart, so the click on the other square
# must not ask the list.
test places-3.1.1 {one chart in two squares: a click opens the place of its square} -body {
    placetest::show symbols BCNCAR02
    set out [lsort -integer [lmap s [placetest::is squares] {lindex $s 0}]]
    foreach s [lsort -real -index 1 [placetest::is squares]] {
        placetest::show symbols BCNCAR02
        lassign $s - x y
        placetest::press {press 1} $x $y
        placetest::press {release 1} $x $y
        update
        lappend out [lrange [symbology::state::get place] 0 1]
        symbology::state::set tab symbols
    }
    set out
} -cleanup {symbology::state::set tab symbols} -result {1 1 {-76.50500 38.95500} {-76.44500 38.99500}}

test places-3.2 {Enter on a line opens the chart} -body {
    placetest::show symbols BOYLAT13
    focus -force $paths::wherelist
    $paths::wherelist focus US5MD1MC
    ztk::inject $paths::wherelist key Return
    update
    list [symbology::state::get tab] [symbology::state::get item]
} -cleanup {symbology::state::set tab symbols} -result {inspector US5MD1MC}

test places-3.3 {a chart that the app does not have says how to get it, and the page stays} -body {
    placetest::show symbols BCNCAR01
    set out [symbology::placepage::open US5CHS]
    lappend out [symbology::state::get tab] [string match "*US5CHS*--enc DIR*" [.notice.text cget -text]]
} -cleanup {symbology::history::notice ""} -result {0 symbols 1}

# The host of the load is a script here: no test asks the network. A load
# copies the sample chart into the folder as US5CHS.
proc placetest::noaa {op args} {
    variable did
    lappend did [list $op {*}$args]
    switch -- $op {
        folder {
            variable folder
            if {$args eq "ask"} {set folder $::placetest::choice}
            if {$folder ne ""} {app::test::folder $folder}
            return $folder
        }
        size - load {
            variable job [list $op $args]
            return ""
        }
        state {
            variable job
            variable answer
            return [dict merge [dict create name US5CHS kind [lindex $job 0] state run total 451022 got 0 error {}] $answer]
        }
    }
    return ""
}
namespace eval placetest {variable did {} folder {} job {} answer {} choice {}}
# Asks for US5CHS with a host that gives ANSWER to the question for the size.
proc placetest::offer {{state {state done}}} {
    variable did {} folder {} job {} answer $state
    show symbols BCNCAR01
    symbology::placepage::open US5CHS
    symbology::placepage::Heard
    update
}
proc placetest::strip {} {
    set f $::paths::where.offer
    return [list [winfo ismapped $f] [$f.text cget -text] [$f.row.load cget -text] [$f.row.load instate disabled]]
}

test places-3.3.1 {a chart that is not here: its size first, and only a press loads it} -setup {
    rename app::noaa app::Noaa0
    interp alias {} app::noaa {} placetest::noaa
    rename symbology::placepage::Loads symbology::placepage::Loads0
    proc symbology::placepage::Loads {} {return 1}
} -body {
    placetest::offer {state run}
    set out [list [lrange [placetest::strip] 0 0] [lindex [placetest::strip] 3]]
    set placetest::answer {state done}
    symbology::placepage::Heard
    update
    lappend out {*}[placetest::strip] [lsearch -all -inline -index 0 $placetest::did load]
} -result {1 1 1 {The chart US5CHS is not on this computer. NOAA has it with its updates: 451 KB. You choose the folder for it first.} {Load the chart…} 0 {}}

test places-3.3.2 {no folder chosen: nothing loads. With one, the load says how much is here} -body {
    placetest::offer
    set placetest::choice {}
    symbology::placepage::LoadOffer
    set out [list [lsearch -all -inline -index 0 $placetest::did load]]
    set placetest::choice [string range [app::file US5MD1MC.000] 0 end-13]
    set placetest::answer {state run got 120000}
    symbology::placepage::LoadOffer
    symbology::placepage::Heard
    lappend out [lsearch -all -inline -index 0 $placetest::did load] [lindex [placetest::strip] 1]
} -cleanup {symbology::placepage::Forget} -result {{} {{load US5CHS}} {The chart US5CHS loads: 120 KB of 451 KB.}}

test places-3.3.3 {a load that fails says why, and a second press tries again} -body {
    placetest::offer
    set placetest::choice [string range [app::file US5MD1MC.000] 0 end-13]
    symbology::placepage::LoadOffer
    set placetest::answer {state fail error {the disk is full}}
    symbology::placepage::Heard
    set out [lrange [placetest::strip] 1 3]
    symbology::placepage::LoadOffer
    lappend out [llength [lsearch -all -index 0 $placetest::did load]]
} -cleanup {symbology::placepage::Forget} -result {{The chart US5CHS did not load: the disk is full.} {Try again} 0 2}

test places-3.3.3.1 {no byte for half a minute: the load stops and says so} -body {
    placetest::offer
    set placetest::choice [string range [app::file US5MD1MC.000] 0 end-13]
    set placetest::answer {state run got 5}
    symbology::placepage::LoadOffer
    symbology::placepage::Heard
    set out [dict get $symbology::placepage::offer step]
    lset symbology::placepage::heard 1 [expr {[clock seconds] - 31}]
    symbology::placepage::Heard
    lappend out [lindex [placetest::strip] 1] [expr {"stop" in $placetest::did}]
} -cleanup {symbology::placepage::Forget} -result {load {The chart US5CHS did not load: NOAA does not answer.} 1}

test places-3.3.4 {Escape and another item stop the load and take the question away} -body {
    set out {}
    foreach how {key item} {
        placetest::offer
        set placetest::did {}
        if {$how eq "key"} {
            focus -force $paths::where.offer.row.stop
            ztk::inject $paths::where.offer.row.stop key Escape
        } else {
            symbology::state::set item BOYCAN11
        }
        update
        lappend out [lindex [placetest::strip] 0] [expr {"stop" in $placetest::did}] $symbology::placepage::offer
    }
    set out
} -result {0 1 {} 0 1 {}}

test places-3.3.4.1 {the keyboard alone: Return on the line, then Return on the button} -body {
    placetest::offer
    set placetest::choice [string range [app::file US5MD1MC.000] 0 end-13]
    set placetest::folder $placetest::choice
    set out {}
    foreach key {Return KP_Enter space} {
        set placetest::did {}
        set placetest::answer {state done}
        symbology::placepage::Forget
        focus -force $paths::where.list.tree
        symbology::placepage::open US5CHS
        symbology::placepage::Heard
        update
        lappend out [string range [focus] end-3 end]
        set placetest::answer {state run got 5}
        ztk::inject [focus] key $key
        update
        lappend out [llength [lsearch -all -index 0 $placetest::did load]]
    }
    set out
} -cleanup {symbology::placepage::Forget; set placetest::folder {}} -result {load 1 load 1 load 1}

test places-3.3.5 {after the load the chart opens at the place} -body {
    placetest::offer
    # The sample chart stands for the new one.
    dict set symbology::placepage::offer name US5MD1MC
    dict set symbology::placepage::offer folder x
    dict set symbology::placepage::offer lon -76.45350
    dict set symbology::placepage::offer lat 38.97220
    symbology::placepage::LoadOffer
    symbology::placepage::Heard
    update
    list [symbology::state::get tab] [symbology::state::get item] $symbology::placepage::offer
} -cleanup {
    symbology::state::set tab symbols
    rename app::noaa {}
    rename app::Noaa0 app::noaa
    rename symbology::placepage::Loads {}
    rename symbology::placepage::Loads0 symbology::placepage::Loads
} -result {inspector US5MD1MC {}}

test places-3.4 {the pick is the feature that draws the item, not the first one} -body {
    set out {}
    foreach id {CTNARE51 CTNARE5} {
        symbology::inspector::arrive US5MD1MC {-76.45350 38.97220 15.5} $id
        update
        update
        set d [symbology::inspector::shown]
        lappend out [lindex [dict get $d picks] [dict get $d current] 0]
    }
    set out
} -cleanup {symbology::state::set tab symbols} -result {CTNARE {}}

test places-3.5 {a chart that does not open leaves no item for the next chart} -body {
    rename engine::chartopen engine::Chartopen0
    proc engine::chartopen {bytes} {error "a bad chart"}
    symbology::inspector::Close
    symbology::inspector::arrive US5MD1MC {-76.45350 38.97220 15.5} CTNARE51
    update
    update
    set out [list $symbology::inspector::target]
    rename engine::chartopen {}
    rename engine::Chartopen0 engine::chartopen
    symbology::state::set place {-76.45350 38.97220 15.5}
    symbology::inspector::Schedule
    update
    update
    lappend out [dict get [symbology::inspector::shown] picks]
} -cleanup {symbology::state::set tab symbols} -result {{} {}}

test places-3.6 {no feature at the place draws the item: none is selected, and the app says so} -body {
    symbology::inspector::arrive US5MD1MC {-76.45350 38.97220 15.5} BOYCAN11
    update
    update
    set d [symbology::inspector::shown]
    list [expr {[llength [dict get $d picks]] > 0}] [dict get $d current] \
        [$symbology::inspector::B.picks.tree selection] [symbology::state::get status]
} -cleanup {symbology::state::set tab symbols} -result {1 -1 {} {No feature at this place draws BOYCAN11.}}

test places-3.7 {the item needs other danger settings: the app names them} -body {
    symbology::inspector::arrive US5MD1MC {-76.49220 38.98600 15.5} OBSTRN01
    update
    update
    list [dict get [symbology::inspector::shown] current] [symbology::state::get status]
} -cleanup {symbology::state::set tab symbols} -result {-1 {No feature at this place draws OBSTRN01. The list was made with the shallow water dangers off, and a safety contour and depth of 30 m.}}

# ---- the look -------------------------------------------------------------------------

test places-4.1 {each part is inside the page at 1280, 1024, and 760 px} -body {
    set bad {}
    foreach size {1280x800 1024x768 760x700} {
        wm geometry . $size
        update
        placetest::show symbols BOYCAN11
        set right [expr {[winfo rootx $paths::where] + [winfo width $paths::where]}]
        set low [expr {[winfo rooty $paths::where] + [winfo height $paths::where]}]
        foreach w [list {*}[winfo children $paths::where] {*}[winfo children $paths::where.bar]] {
            if {[winfo ismapped $w] && ([winfo rootx $w] + [winfo width $w] > $right || [winfo rooty $w] + [winfo height $w] > $low)} {
                lappend bad "$size $w"
            }
        }
        if {[winfo height $paths::wheremap] < 120} {lappend bad "$size map [winfo height $paths::wheremap]"}
    }
    set bad
} -cleanup {
    wm geometry . 1280x800
    update
} -result {}

test places-4.2 {each number keeps 4.5:1 on its square, in light and dark} -body {
    set bad {}
    foreach scheme {light dark} {
        symbology::shell::scheme $scheme
        placetest::show symbols BOYCAN11
        foreach t [$paths::wheremap find withtag number] {
            set tag [lsearch -inline -regexp [$paths::wheremap gettags $t] {^g\d+$}]
            foreach r [$paths::wheremap find withtag $tag] {
                if {$r == $t} continue
                set c [symbology::theme contrast [$paths::wheremap itemcget $t -fill] [$paths::wheremap itemcget $r -fill]]
                if {$c < 4.5} {lappend bad "$scheme [$paths::wheremap itemcget $t -text] [format %.2f $c]"}
            }
        }
    }
    set bad
} -cleanup {
    symbology::shell::scheme system
    update
} -result {}

test places-4.3 {the sheet of the page has no diagnostics} -body {
    ztk::style diagnostics $symbology::placepage::sheet
} -result {}

test places-4.4 {the Real charts page of an item with no case names the Where page} -setup {
    symbology::cases read {} {charts {} uncovered {{kind s id BOYCAN11 reason absent}}}
    set symbology::casepage::index ok
} -body {
    symbology::history::open #symbols/BOYCAN11
    .body.detail.pages select [paths::page charts]
    symbology::casepage::Schedule
    update
    update
    dict get [symbology::casepage::shown] text
} -cleanup {
    set symbology::casepage::index {}
} -result {4 other NOAA charts have it. The page Where shows them.}

# The coast.

test places-5.1 {with no file of the coast the map has none} -body {
    placetest::show symbols BOYCAN11
    $paths::wheremap find withtag coast&&!coastunit
} -result {}

test places-5.2 {the coast is at its place, below the numbers, and stays there on a move} -setup {
    # A line at 0.0010 of the world east and south of Charleston.
    lassign [symbology::places::World -79.95 32.75] x y
    lassign [lmap v [list $x $y] {expr {round($v * 1e6)}}] x y
    set line "$x $y [expr {$x + 1000}] [expr {$y + 1000}]"
    foreach level {world far middle near} {dict set placetest::files places/coast-$level.txt "$line $line\n"}
    set symbology::placepage::coasts {}
    set symbology::placepage::shore {}
} -body {
    placetest::show symbols BOYCAN11
    set m $paths::wheremap
    set far 0
    foreach {dx dy step} {0 0 0 40 20 0 0 0 2 -700 0 0 0 0 5 700 0 0 3 3 0} {
        symbology::placepage::Go [symbology::places move $symbology::placepage::view $dx $dy]
        symbology::placepage::zoom $step
        set view $symbology::placepage::view
        set items [$m find withtag coast&&!coastunit]
        if {![llength $items]} continue
        lassign [symbology::places px [expr {$x / 1e6}] [expr {$y / 1e6}] $view [winfo width $m] [winfo height $m]] px py
        lassign [$m coords [lindex $items 0]] ax ay
        set far [expr {max($far, hypot($ax - $px, $ay - $py))}]
    }
    symbology::placepage::whole
    set all [$m find all]
    set coast [lsearch -exact $all [$m find withtag coast&&!coastunit]]
    list [expr {$far < 0.5 ? "in place" : "$far px off"}] \
        [llength [lmap n [$m find withtag number] {if {[lsearch -exact $all $n] > $coast} continue; set n}]]
} -cleanup {
    foreach level {world far middle near} {dict unset placetest::files places/coast-$level.txt}
    set symbology::placepage::coasts {}
    set symbology::placepage::shore {}
} -result {{in place} 0}

placetest::real
.body.detail.pages select [paths::page drawing]
harness::restore
