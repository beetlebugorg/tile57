# The checks of the grid widget (app/grid.tcl) in its own test window:
# the tab stop, the keys, the type-ahead, the calls of CMD, the pictures
# and their fit, the work times, the palette change, the photos after
# destroy, the patterns, and the names for assistive tools.

app::source grid.tcl

namespace eval gridtest {
    variable calls {}
}

# The app has its own lists, with a grid of 725 tiles. Each widget of the
# program makes a new picture slower, so the lists of the app go away for
# this file. The last test makes the list of the current tab again, and
# the app makes the others at the next show of their tabs.
foreach tab {symbols lines patterns colours} {destroy [symbology::browse::widget $tab]}

# A test window: a button, the grid, and a second button, in the order of
# the focus. Gives the path of the grid.
proc gridtest::window {kind args} {
    variable calls
    set calls {}
    destroy .gt
    toplevel .gt
    wm geometry .gt 1280x800
    ttk::button .gt.before -text Before
    symbology::grid::create .gt.g -kind $kind -command {lappend ::gridtest::calls} {*}$args
    ttk::button .gt.after -text After
    pack .gt.before -side top
    pack .gt.after -side bottom
    pack .gt.g -side top -fill both -expand 1
    update
    return .gt.g
}

# Runs the work of the grid until each tile has its picture.
proc gridtest::drawn {path} {
    for {set i 0} {$i < 1000} {incr i} {
        if {[dict get [symbology::grid::stats $path] all] ne ""} return
        update
    }
    error "the work of $path did not end"
}

# The visible order of the grid.
proc gridtest::order {path} {
    return $symbology::grid::S($path,order)
}

proc gridtest::index {path} {
    return [lsearch -exact [order $path] [symbology::grid::selection $path]]
}

# Sends keys to the window of the grid: each word is a keysym, or
# Primary+KEYSYM.
proc gridtest::keys {path args} {
    set top [winfo toplevel $path]
    foreach k $args {
        if {[string match Primary+* $k]} {
            ztk::inject $top key [string range $k 8 end] -state $harness::primary
        } else {
            ztk::inject $top key $k
        }
    }
    update
}

# Waits for the timers of the delay of "select" (the test clock is
# virtual: vwait goes to the next timer at once).
proc gridtest::settle {} {
    after 400 {set ::gridtest::settled 1}
    vwait ::gridtest::settled
}

# The pause after which the type-ahead buffer starts again, on the stopped
# clock of harness::hold.
proc gridtest::pause {} {
    harness::pause [expr {$symbology::grid::typeahead + 1}]
}

# Puts the focus in the grid with one Tab from the first button.
proc gridtest::enter {path} {
    set top [winfo toplevel $path]
    focus -force $top.before
    update
    ztk::inject $top key Tab
    update
}

# 1 when the photo of the tile of ID shows the neutral well: the pixel
# inside the frame has the fill of the well.
proc gridtest::isBlank {path id} {
    set blank $symbology::grid::S($path,blank)
    set img [$path.t_$id cget -image]
    expr {[$img get 3 3] eq [$blank get 3 3]}
}

# The side in px of the drawn part of the photo IMG on its long side: the
# box of the pixels that differ from the ground colour GROUND, inside the
# frame of the well.
proc gridtest::drawnSide {img ground} {
    scan [string trimleft $ground #] %2x%2x%2x gr gg gb
    set w [image width $img]
    set h [image height $img]
    set x0 $w
    set y0 $h
    set x1 -1
    set y1 -1
    for {set y 2} {$y < $h - 2} {incr y} {
        for {set x 2} {$x < $w - 2} {incr x} {
            lassign [$img get $x $y] r g b
            if {abs($r - $gr) + abs($g - $gg) + abs($b - $gb) > 24} {
                if {$x < $x0} {set x0 $x}
                if {$x > $x1} {set x1 $x}
                if {$y < $y0} {set y0 $y}
                if {$y > $y1} {set y1 $y}
            }
        }
    }
    if {$x1 < 0} {return 0}
    return [expr {max($x1 - $x0, $y1 - $y0) + 1}]
}

testConstraint ground [expr {[dict get [app::config] ground] ne ""}]

test grid-1.1 {create checks its options} -body {
    list [catch {symbology::grid::create .bad -kind line} m1] $m1 \
        [catch {symbology::grid::create .bad -palette noon} m2] $m2 \
        [catch {symbology::grid::create .bad -size 3} m3] $m3 \
        [catch {symbology::grid::create .bad -ratio 9} m4] $m4 \
        [winfo exists .bad]
} -result [list 1 {bad kind "line": must be symbol, linestyle, or pattern} \
    1 {bad palette "noon": must be day, dusk, or night} \
    1 {bad option "-size": must be -command, -kind, -palette, or -ratio} \
    1 {bad ratio "9": must be a number from 1 to 4} 0]

test grid-1.7 {the columns are in the middle of the list, and the last row starts at the left} -body {
    set out {}
    foreach width {1280 900 500 130} {
        set g [gridtest::window pattern]
        symbology::grid::items $g [engine::list pattern]
        wm geometry .gt ${width}x800
        update
        update
        set tiles [winfo children $g]
        set y0 [winfo y [lindex $tiles 0]]
        set row [lmap w $tiles {if {[winfo y $w] != $y0} continue; set w}]
        set left [winfo x [lindex $row 0]]
        set right [expr {[winfo width $g] - [winfo x [lindex $row end]] - [winfo width [lindex $row end]]}]
        set last [lindex [lsort -integer [lmap w $tiles {if {[winfo y $w] != [winfo y [lindex $tiles end]]} continue; winfo x $w}]] 0]
        lappend out [expr {[llength $row] == [llength $tiles] || abs($left - $right) <= 1}] [expr {$last == $left}]
    }
    set out
} -cleanup {destroy .gt} -result {1 1 1 1 1 1 1 1}

test grid-1.2 {the 725 symbols: one tile for each, named PATH.t_ID} -body {
    set g [gridtest::window symbol]
    set items [engine::list symbol]
    symbology::grid::items $g $items
    set first [dict get [lindex $items 0] id]
    list [llength $items] [llength [winfo children $g]] [winfo class $g.t_$first] \
        [$g.t_$first cget -text] [symbology::grid::selection $g]
} -result [list 725 725 TLabel ACHARE02 ACHARE02]

test grid-2.1 {one Tab enters the grid, the next Tab leaves it} -body {
    set g .gt.g
    gridtest::enter $g
    set in [focus]
    ztk::inject .gt key Tab
    update
    set out [focus]
    ztk::inject .gt key Tab -state 1
    update
    list $in $out [focus]
} -result {.gt.g.t_ACHARE02 .gt.after .gt.g.t_ACHARE02}

test grid-2.2 {Right three times selects the fourth item} -body {
    set g .gt.g
    gridtest::keys $g Right Right Right
    set id [lindex [gridtest::order $g] 3]
    list [expr {[symbology::grid::selection $g] eq $id}] [expr {[focus] eq "$g.t_$id"}]
} -result {1 1}

test grid-2.3 {Down and Up move by the column count} -body {
    set g .gt.g
    lassign [symbology::grid::Shape $g] cols rows
    set a [gridtest::index $g]
    gridtest::keys $g Down
    set b [gridtest::index $g]
    gridtest::keys $g Up
    list [expr {$cols > 1}] [expr {$b - $a == $cols}] [expr {[gridtest::index $g] == $a}]
} -result {1 1 1}

test grid-2.4 {Home and End go to the ends of the row, Primary+Home and Primary+End to the ends of the grid} -body {
    set g .gt.g
    lassign [symbology::grid::Shape $g] cols rows
    gridtest::keys $g Down Right
    set i [gridtest::index $g]
    set row [expr {$i - $i % $cols}]
    gridtest::keys $g Home
    set home [gridtest::index $g]
    gridtest::keys $g End
    set end [gridtest::index $g]
    gridtest::keys $g Primary+End
    set last [gridtest::index $g]
    gridtest::keys $g Primary+Home
    set first [gridtest::index $g]
    list [expr {$home == $row}] [expr {$end == $row + $cols - 1}] \
        [expr {$last == 724}] $first
} -result {1 1 1 0}

test grid-2.5 {PageDown and PageUp move by one screen of rows} -body {
    set g .gt.g
    lassign [symbology::grid::Shape $g] cols rows
    gridtest::keys $g Right
    gridtest::keys $g Next
    set down [gridtest::index $g]
    gridtest::keys $g Next
    set down2 [gridtest::index $g]
    gridtest::keys $g Prior
    set up [gridtest::index $g]
    list [expr {$rows > 1}] [expr {$down == 1 + $rows * $cols}] \
        [expr {$down2 == 1 + 2 * $rows * $cols}] [expr {$up == $down}]
} -result {1 1 1 1}

test grid-2.6 {the typed text BOYC selects the first ID that starts with BOYC} -setup {
    harness::hold symbology::grid
} -body {
    set g .gt.g
    set order [gridtest::order $g]
    set want [lsearch -inline -glob $order BOYC*]
    # Run 1 starts from the first tile.
    gridtest::keys $g Primary+Home
    gridtest::keys $g B O Y C
    set run1 [symbology::grid::selection $g]
    # Run 2 starts from the tile after the last BOYC ID, so the search
    # must go past the end of the order to the start.
    gridtest::pause
    set last [lindex [lsearch -all -glob $order BOYC*] end]
    set from [lindex $order [expr {$last + 1}]]
    symbology::grid::select $g $from
    update
    gridtest::keys $g B O Y C
    set run2 [symbology::grid::selection $g]
    list [string match BOYC* $want] [expr {$from ne ""}] \
        [expr {$run1 eq $want}] [expr {$run2 eq $want}]
} -cleanup harness::release -result {1 1 1 1}

test grid-2.7 {a type-ahead letter with no match keeps the selection} -setup {
    harness::hold symbology::grid
} -body {
    set g .gt.g
    set before [symbology::grid::selection $g]
    # The first letter that starts no ID.
    set order [gridtest::order $g]
    set free ""
    foreach c [split ABCDEFGHIJKLMNOPQRSTUVWXYZ ""] {
        if {[lsearch -glob $order $c*] < 0} {
            set free $c
            break
        }
    }
    # The buffer starts again after the pause.
    gridtest::pause
    gridtest::keys $g $free
    list [expr {$free ne ""}] [expr {[symbology::grid::selection $g] eq $before}]
} -cleanup harness::release -result {1 1}

test grid-2.8 {CMD gets one "select ID" after 10 fast arrow keys, then "open ID" at Enter} -body {
    set g .gt.g
    gridtest::keys $g Primary+Home
    gridtest::settle
    set gridtest::calls {}
    gridtest::keys $g Right Right Right Right Right Right Right Right Right Right
    set during $gridtest::calls
    gridtest::settle
    set after $gridtest::calls
    gridtest::keys $g Return
    set id [lindex [gridtest::order $g] 10]
    list $during [expr {$after eq [list select $id]}] \
        [expr {$gridtest::calls eq [list select $id open $id]}]
} -result {{} 1 1}

test grid-2.9 {a click selects the tile} -body {
    set g .gt.g
    set id [lindex [gridtest::order $g] 2]
    set x [expr {[winfo rootx $g.t_$id] - [winfo rootx .gt] + 20}]
    set y [expr {[winfo rooty $g.t_$id] - [winfo rooty .gt] + 20}]
    ztk::inject .gt press 1 $x $y
    ztk::inject .gt release 1 $x $y
    update
    list [expr {[symbology::grid::selection $g] eq $id}] [expr {[focus] eq "$g.t_$id"}]
} -result {1 1}

test grid-3.1 {each of the 725 symbols has a picture when the work ends} -body {
    set g .gt.g
    gridtest::drawn $g
    set none 0
    foreach id [gridtest::order $g] {
        if {[gridtest::isBlank $g $id]} {incr none}
    }
    set s [symbology::grid::stats $g]
    list [dict get $s n] [dict get $s drawn] [dict get $s empty] $none
} -result {725 725 0 0}

test grid-3.2 {a symbol has its size on a chart, and only one larger than its box is smaller} -body {
    set g .gt.g
    set ppm [symbology::grid::PxPerMm]
    set bad {}
    foreach d [engine::list symbol] {
        if {![dict exists $d bounds]} continue
        lassign [dict get $d bounds] x0 y0 x1 y1
        set side [expr {max($x1 - $x0, $y1 - $y0) * $ppm}]
        set s [lindex $symbology::grid::F($g,[dict get $d id]) 0]
        if {$s > 1 || ($side <= 60 && $s != 1) || $side * $s > 60.01} {lappend bad "[dict get $d id]: $side px at $s"}
    }
    set bad
} -result {}

test grid-3.3 {only a symbol smaller than on a chart shows its scale} -body {
    set g .gt.g
    set bad {}
    set badges 0
    foreach id [gridtest::order $g] {
        set want [symbology::thumb badge [lindex $symbology::grid::F($g,$id) 0]]
        set have [expr {[winfo exists $g.t_$id.b] ? [$g.t_$id.b cget -text] : ""}]
        if {$have ne $want} {lappend bad "$id: $have, not $want"}
        if {$have ne ""} {incr badges}
    }
    list [expr {$badges > 0 && $badges < 100}] [winfo exists $g.t_ACHARE03.b] $bad
} -result {1 0 {}}

# The engine time of the 725 pictures at their fit, and the decode of
# each into a photo, with no grid: the least time that the work can take.
proc gridtest::floor {} {
    set ppm [symbology::grid::PxPerMm]
    set box $symbology::grid::box
    set img [image create photo]
    set t0 [clock microseconds]
    foreach d [engine::list symbol] {
        lassign [symbology::grid::Fit symbol $d $ppm] s dx dy
        set cw [expr {$box + 2 * int(ceil(abs($dx)))}]
        set ch [expr {$box + 2 * int(ceil(abs($dy)))}]
        $img put [engine::png symbol [dict get $d id] -size [list $cw $ch] -scale $s]
    }
    image delete $img
    return [expr {([clock microseconds] - $t0) / 1000.0}]
}

# The budgets are 300 ms and 2 s, on a computer with free cores. The floor
# is then 450 to 1000 ms. At any load the first screen needs 0.2 to 0.35 of
# the floor, and all tiles 1.4 to 2.0 of it. So on a slow or busy computer
# the budgets are 0.6 and 3 times the floor. The floor of a run is the
# slower one of before and after it. One good run of 2 is enough, each with
# a new grid and a new cache. The engine makes the pictures of the floor
# too, so this test sees a grid that is slow, and not an engine that is.
#
# The budgets are for the program that people get. A Debug build is 6 to 9
# times slower, and not each part of it by the same factor: the first screen
# needs 0.4 to 0.75 of the floor there. So a land (-Dsymbology-debug) leaves
# this test out, and the check of main runs it. grid-3.10 runs on both.
testConstraint release [expr {![dict get [app::config] debug]}]
test grid-3.4 {the first screen is done in less than 300 ms, and all 725 in less than 2 s} -constraints release -body {
    set first 0
    set all 0
    set before [gridtest::floor]
    for {set run 1} {$run <= 2} {incr run} {
        set g [gridtest::window symbol]
        symbology::grid::items $g [engine::list symbol]
        gridtest::drawn $g
        set s [symbology::grid::stats $g]
        set after [gridtest::floor]
        puts "grid-3.4: run $run: first screen [dict get $s first] ms, all [dict get $s n] [dict get $s all] ms, floor $before ms before and $after ms after"
        set floor [expr {max($before, $after)}]
        if {[dict get $s first] < max(300, 0.6 * $floor)} {set first 1}
        if {[dict get $s all] < max(2000, 3 * $floor)} {set all 1}
        set before $after
    }
    list $first $all
} -result {1 1}

# The count of the work has no clock, so it is the same on a slow or busy
# computer. The first step draws the tiles in view and no other tile, and
# the first screen is done at the second step. At the end, the engine made
# each picture one time, and each tile got its picture one time.
test grid-3.10 {the first step draws only the tiles in view, and each picture is made and drawn one time} -body {
    set made {apply {{cmd op} {dict incr gridtest::made [lindex $cmd 2]}}}
    set drawn {apply {{cmd op} {dict incr gridtest::framed [lindex $cmd 2]}}}
    set step {apply {{cmd code result op} {
        lappend gridtest::steps [list [dict size $gridtest::made] [dict size $gridtest::framed] \
            [expr {[dict get [symbology::grid::stats [lindex $cmd 1]] first] ne ""}]]
    }}}
    set g [gridtest::window symbol]
    set gridtest::made {}
    set gridtest::framed {}
    set gridtest::steps {}
    trace add execution engine::png enter $made
    trace add execution symbology::grid::Frame enter $drawn
    trace add execution symbology::grid::Work leave $step
    try {
        symbology::grid::items $g [engine::list symbol]
        gridtest::drawn $g
    } finally {
        trace remove execution engine::png enter $made
        trace remove execution symbology::grid::Frame enter $drawn
        trace remove execution symbology::grid::Work leave $step
    }
    lassign [symbology::grid::Span $g 0 [winfo height $g]] a b
    set view [expr {$b - $a + 1}]
    lassign $gridtest::steps one two
    list [expr {$view > 0 && $view < 200}] [expr {$one eq [list $view $view 0]}] \
        [expr {[lrange $two 1 2] eq [list $view 1]}] \
        [dict size $gridtest::made] [lsort -unique [dict values $gridtest::made]] \
        [dict size $gridtest::framed] [lsort -unique [dict values $gridtest::framed]]
} -result {1 1 1 725 1 725 1}

test grid-3.5 {a palette change draws each tile again, and no tile is empty between} -body {
    set g .gt.g
    # After each step of the work, the count of the tiles that show the
    # neutral well.
    set gridtest::empties {}
    set trace {apply {{cmd code result op} {
        set g [lindex $cmd 1]
        set n 0
        foreach id [gridtest::order $g] {
            if {[gridtest::isBlank $g $id]} {incr n}
        }
        lappend gridtest::empties $n
    }}}
    trace add execution symbology::grid::Work leave $trace
    try {
        symbology::grid::palette $g night
        gridtest::drawn $g
    } finally {
        trace remove execution symbology::grid::Work leave $trace
    }
    set keys {}
    foreach id [gridtest::order $g] {
        dict set keys [lindex $symbology::grid::W($g,$id) 2] 1
    }
    list [expr {[llength $gridtest::empties] > 2}] [lsort -unique $gridtest::empties] \
        [dict keys $keys] [symbology::grid::palette $g] [dict get [symbology::grid::stats $g] drawn]
} -result {1 0 night night 725}

test grid-3.6 {back to day: the pictures come from the cache, with no call of the engine} -body {
    set g .gt.g
    set before [llength [image names]]
    set gridtest::engine 0
    set trace {apply {args {incr gridtest::engine}}}
    trace add execution engine::png enter $trace
    try {
        symbology::grid::palette $g day
        gridtest::drawn $g
    } finally {
        trace remove execution engine::png enter $trace
    }
    list [expr {[llength [image names]] == $before}] $gridtest::engine \
        [dict get [symbology::grid::stats $g] drawn]
} -result {1 0 725}

test grid-3.7 {destroy frees each photo: 3 cycles of create and destroy} -body {
    destroy .gt
    set before [llength [image names]]
    set counts {}
    # The keys and the photos that stay after a destroy.
    set left {}
    set framed 0
    for {set i 0} {$i < 3} {incr i} {
        set g [gridtest::window symbol]
        symbology::grid::items $g [engine::list symbol]
        gridtest::drawn $g
        symbology::grid::palette $g dusk
        update
        # The photos of the grid: the tiles, the well, the work photo, and
        # the overlays of the frames.
        set photos [list $::symbology::grid::S($g,blank) $::symbology::grid::S($g,tmp)]
        foreach v {T O} {
            foreach {k img} [array get ::symbology::grid::$v $g,*] {lappend photos $img}
        }
        foreach img $photos {
            if {[info exists ::symbology::grid::R($img)]} {incr framed}
        }
        destroy .gt
        lappend counts [expr {[llength [image names]] - $before}]
        foreach v {S I F P H T W B O} {
            set n [llength [array names ::symbology::grid::$v $g,*]]
            if {$n > 0} {lappend left "$v: $n keys"}
        }
        foreach img $photos {
            if {[info exists ::symbology::grid::R($img)]} {lappend left "R($img)"}
        }
    }
    # Each tile photo has an R key before the destroy, so the R check
    # can fail.
    list $counts [expr {$framed >= 3 * 725}] $left
} -result {{0 0 0} 1 {}}

test grid-3.8 {a scheme change gives the frames the colours of the chrome} -body {
    set g [gridtest::window symbol]
    symbology::grid::items $g [lrange [engine::list symbol] 0 9]
    gridtest::drawn $g
    set img [$g.t_ACHARE02 cget -image]
    set light [$img get 0 0]
    app::theme set dark
    update
    set dark [$img get 0 0]
    app::theme set light
    update
    set back [$img get 0 0]
    set want [symbology::theme colors dark]
    scan [string trimleft [dict get $want --line-strong] #] %2x%2x%2x r g b
    list [expr {$light ne $dark}] [expr {$dark eq [list $r $g $b]}] [expr {$back eq $light}]
} -result {1 1 1}

test grid-3.9 {an empty result or an error of the engine keeps the neutral well} -body {
    rename engine::png engine::Png0
    proc engine::png {kind id args} {
        switch -- $id {
            ACHARE03 {return ""}
            ACHARE51 {error "pattern cell over the cap"}
        }
        return [engine::Png0 $kind $id {*}$args]
    }
    try {
        set g [gridtest::window symbol]
        symbology::grid::items $g [lrange [engine::list symbol] 0 9]
        gridtest::drawn $g
    } finally {
        rename engine::png {}
        rename engine::Png0 engine::png
    }
    set s [symbology::grid::stats $g]
    list [gridtest::isBlank $g ACHARE03] [gridtest::isBlank $g ACHARE51] \
        [expr {![gridtest::isBlank $g ACHARE02]}] \
        [dict get $s empty] [dict get $s error] [dict get $s drawn] $symbology::errors
} -result {1 1 1 2 {ACHARE51: pattern cell over the cap} 10 {}}

# The ground of a tile is the pixel in a corner of its well, inside the frame.
test grid-3.10 {each picture has the usual ground of its item, in each palette} -constraints ground -body {
    set g [gridtest::window symbol]
    symbology::grid::items $g [engine::list symbol]
    set bad {}
    foreach p {day night} {
        symbology::grid::palette $g $p
        gridtest::drawn $g
        foreach id {AIRARE02 BOYLAT13 LIGHTS11 VOLCANO01 WRECKS01 TREPNT04} {
            set img [$g.t_$id cget -image]
            set token [symbology::picture::token symbol $id]
            scan [engine::hex $token $p] #%2x%2x%2x r gr b
            if {[lrange [$img get 4 4] 0 2] ne [list $r $gr $b]} {lappend bad "$p $id: [$img get 4 4], not $token"}
            if {$token ne [dict get [symbology::picture::usual symbol $id] token]} {lappend bad "$id: another ground on its page"}
        }
    }
    list $bad [symbology::picture::token symbol AIRARE02] [symbology::picture::token symbol WRECKS01]
} -cleanup {destroy .w} -result {{} LANDA DEPVS}

test grid-4.1 {-kind pattern: the 25 patterns with the same keys} -body {
    set g [gridtest::window pattern]
    set items [engine::list pattern]
    symbology::grid::items $g $items
    gridtest::enter $g
    set in [focus]
    gridtest::keys $g Right Right Right
    set third [symbology::grid::selection $g]
    gridtest::keys $g Primary+End
    set last [symbology::grid::selection $g]
    gridtest::keys $g Primary+Home
    gridtest::drawn $g
    set s [symbology::grid::stats $g]
    list [llength $items] [string match .gt.g.t_* $in] \
        [expr {$third eq [dict get [lindex $items 3] id]}] \
        [expr {$last eq [dict get [lindex $items end] id]}] \
        [dict get $s drawn] [winfo exists $g.t_[dict get [lindex $items 0] id].b] \
        [dict get [ztk::accessible $g] -name]
} -result {25 1 1 1 25 0 Patterns}

test grid-5.1 {the names for assistive tools: one listbox, options with the ID, the description, and "n of m"} -body {
    set g [gridtest::window symbol]
    set items [engine::list symbol]
    symbology::grid::items $g $items
    set a [ztk::accessible $g]
    set bad {}
    set n 0
    foreach d $items {
        incr n
        set id [dict get $d id]
        set t [ztk::accessible $g.t_$id]
        set want [list option "$id, [symbology::text describe [dict get $d description]]" "$n of 725"]
        set have [list [dict get $t -role] [dict get $t -name] [dict get $t -description]]
        if {$have ne $want} {lappend bad $id}
    }
    set boy [ztk::accessible $g.t_BOYCAN01]
    list [dict get $a -role] [dict get $a -name] $bad [dict get $boy -name] \
        [string match {* of 725} [dict get $boy -description]]
} -result {listbox Symbols {} {BOYCAN01, can buoy} 1}

test grid-5.2 {a filter shows the subset, and the keys and "n of m" follow it} -body {
    set g .gt.g
    set boys [lsearch -all -inline -glob [gridtest::order $g] BOY*]
    symbology::grid::filter $g $boys
    update
    set mapped [winfo ismapped $g.t_ACHARE02]
    set focus $symbology::grid::S($g,focus)
    gridtest::enter $g
    gridtest::keys $g Right
    set second [symbology::grid::selection $g]
    # The value of ztk::accessible is read before the next set of the
    # same text: ztk gives the text of the widget with no copy.
    set desc [expr {[dict get [ztk::accessible $g.t_[lindex $boys 1]] -description] eq "2 of [llength $boys]"}]
    symbology::grid::filter $g
    update
    list $mapped [expr {$focus eq [lindex $boys 0]}] [expr {$second eq [lindex $boys 1]}] \
        $desc [llength [gridtest::order $g]] [winfo ismapped $g.t_ACHARE02] \
        [dict get [ztk::accessible $g.t_[lindex $boys 1]] -description]
} -result [list 0 1 1 1 725 1 "[expr {[lsearch [lmap d [engine::list symbol] {dict get $d id}] BOY*] + 2}] of 725"]

test grid-5.4 {a filter in another order moves the tiles, and no filter gives the old order back} -body {
    set g .gt.g
    symbology::grid::filter $g {BOYCAN30 ACHARE03 BOYCAN01}
    update
    set xs [lmap id {BOYCAN30 ACHARE03 BOYCAN01} {winfo x $g.t_$id}]
    symbology::grid::select $g BOYCAN30
    gridtest::enter $g
    gridtest::keys $g Right
    set second [symbology::grid::selection $g]
    symbology::grid::filter $g
    update
    set order [lrange [gridtest::order $g] 0 2]
    set back [lmap id $order {winfo x $g.t_$id}]
    list [expr {$xs eq [lsort -integer -unique $xs]}] $second \
        [expr {$back eq [lsort -integer -unique $back]}] $order
} -result {1 ACHARE03 1 {ACHARE02 ACHARE03 ACHARE51}}

test grid-5.5 {Primary+C gives "copy ID", and Space gives "select ID" with no delay} -body {
    set g .gt.g
    symbology::grid::select $g ACHARE02
    gridtest::enter $g
    set gridtest::calls {}
    gridtest::keys $g Primary+c Right space
    set now $gridtest::calls
    gridtest::settle
    list $now [expr {$gridtest::calls eq $now}]
} -result {{copy ACHARE02 select ACHARE03} 1}

test grid-5.3 {select from a script moves the focus tile and gives no call to CMD} -body {
    set g .gt.g
    set gridtest::calls {}
    symbology::grid::select $g BOYCAN01
    gridtest::settle
    list [symbology::grid::selection $g] [$g.t_BOYCAN01 cget -takefocus] \
        [$g.t_ACHARE02 cget -takefocus] [$g.t_BOYCAN01 instate selected] $gridtest::calls \
        [catch {symbology::grid::select $g NOSUCH} m] $m
} -result {BOYCAN01 1 0 1 {} 1 {no visible item "NOSUCH" in .gt.g}}

test grid-6.1 {the selected tile has the accent border and fill, the focus tile an outline} -body {
    set g .gt.g
    gridtest::enter $g
    update
    set sel [ztk::debug style $g.t_BOYCAN01]
    set other [ztk::debug style $g.t_ACHARE02]
    set accent [dict get $sel border-color]
    list [expr {$accent ne [dict get $other border-color]}] \
        [expr {[dict get $sel background] ne [dict get $other background]}] \
        [lindex [dict get $sel outline] 0] [lindex [dict get $other outline] 0] \
        [lindex [dict get $sel border] 0]
} -result {1 1 2.0 0.0 2.0}

test grid-6.2 {the dark chrome gives the selection its dark fill} -body {
    set g .gt.g
    set light [dict get [ztk::debug style $g.t_BOYCAN01] background]
    app::theme set dark
    update
    set dark [dict get [ztk::debug style $g.t_BOYCAN01] background]
    app::theme set light
    update
    set want [string tolower [dict get [symbology::theme colors dark] --accent-soft]]
    list [expr {$light ne $dark}] [expr {[string range $dark 0 6] eq $want}]
} -result {1 1}

test grid-6.3 {-kind linestyle: the 65 line styles as rows, with one left edge for the pictures} -body {
    set g [gridtest::window linestyle]
    set items [engine::list linestyle]
    symbology::grid::items $g $items
    gridtest::enter $g
    gridtest::keys $g Down Down Down
    set third [symbology::grid::selection $g]
    gridtest::keys $g Primary+End
    set last [symbology::grid::selection $g]
    gridtest::keys $g Primary+Home
    gridtest::drawn $g
    set s [symbology::grid::stats $g]
    set img [$g.t_[dict get [lindex $items 0] id] cget -image]
    list [llength $items] [expr {$third eq [dict get [lindex $items 3] id]}] \
        [expr {$last eq [dict get [lindex $items end] id]}] \
        [dict get $s drawn] [dict get $s empty] [image width $img] [image height $img] \
        [llength [lsort -unique [lmap w [winfo children $g] {winfo x $w}]]] \
        [dict get [ztk::accessible $g] -name] \
        [$g.t_ACHARE51.d cget -text]
} -result {65 1 1 65 0 240 32 1 {Line styles} {boundary of an anchorage area}}

test grid-6.4 {a click on the description of a line style selects its row} -body {
    set g .gt.g
    set id [lindex [gridtest::order $g] 2]
    set w $g.t_$id.d
    set x [expr {[winfo rootx $w] - [winfo rootx .gt] + 10}]
    set y [expr {[winfo rooty $w] - [winfo rooty .gt] + 6}]
    ztk::inject .gt press 1 $x $y
    ztk::inject .gt release 1 $x $y
    update
    expr {[symbology::grid::selection $g] eq $id}
} -result 1

test grid-7.1 {no background error} -body {
    destroy .gt
    symbology::browse::TabChanged tab [symbology::state::get tab]
    update
    set symbology::errors
} -result {}
